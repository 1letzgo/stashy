import Foundation

// Failure handling of the live caption prefetcher (`SceneTranscodeAudioPrefetcher`), kept free
// of AVFoundation / app types so it can be unit-tested on its own (issue #22).
//
// Every request to `stream.mp4?start=…&resolution=LOW` starts an ffmpeg process on the Stash
// server. Stash answers 400 when that process does not start (e.g. `-ss` on a fragmented iso5
// source) and v0.32.0 has crashed with a nil-pointer panic on such a request, so the prefetcher
// must never hammer a failing scene: a scene whose original is a fragmented MP4, or whose head
// could not be read, is not asked at all (`TranscodePrefetchSourceGate`), a 4xx stops it for the
// rest of the app session (401 / 403
// only for a cooldown or until the server config changes), server, timeout and transport errors
// get two retries with growing backoff and then a cooldown.

/// Whether the prefetcher may ask Stash for a transcode of a scene at all, from what the head
/// sniff of the player (`SourceContainerSniffer`) knows about its original(s). A fragmented MP4
/// is exactly the source Stash's `-ss` transcode fails on (400, and a panic in v0.32.0), so it is
/// never asked.
///
/// The request needs at least one verdict read from the file's own bytes (review N2b): a
/// progressive / other container, or `unknown` (the server sent the head, it is just unusual;
/// the sniffer recognises a fragmented MP4 from its first boxes, so this is almost always a
/// regular file, and a wrong guess still costs one request per app session through the 4xx
/// block below). A failed read (`unreachable`, `rejected`) or no original at all says nothing
/// about the container, so it closes the gate: the captions then run on the engine's audio tap,
/// which works for every scene, instead of risking the panic request. The sniffer re-reads a
/// failed head after a minute (or finishes it in the background), and the next caption start
/// asks again.
enum TranscodePrefetchSourceGate {
    static func allowsPrefetch(originalLayouts: [MP4ContainerLayout]) -> Bool {
        if originalLayouts.contains(.fragmented) { return false }
        return originalLayouts.contains { !$0.isReadFailure }
    }
}

/// A non-2xx answer to a transcode chunk request.
struct TranscodePrefetchHTTPError: Error, Equatable {
    let status: Int
    /// Seconds from a `Retry-After` header, when the server sent a usable one.
    let retryAfter: TimeInterval?
}

/// What went wrong with one chunk.
enum TranscodePrefetchFailure: Equatable {
    /// The server answered with a non-2xx status.
    case http(status: Int, retryAfter: TimeInterval?)
    /// Transport failure: timeout, connection lost or refused (a crashed server looks like this).
    case network
    /// 2xx, but the chunk held no decodable audio past the frontier (truncated response).
    case emptyChunk
    /// The downloaded chunk could not be decoded.
    case decodeFailed

    /// Maps an error of one chunk attempt. `nil` = the attempt was cancelled, not a failure.
    static func classify(_ error: Error) -> TranscodePrefetchFailure? {
        if error is CancellationError { return nil }
        if let http = error as? TranscodePrefetchHTTPError {
            return .http(status: http.status, retryAfter: http.retryAfter)
        }
        if let url = error as? URLError {
            return url.code == .cancelled ? nil : .network
        }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            return ns.code == NSURLErrorCancelled ? nil : .network
        }
        return .decodeFailed
    }
}

enum TranscodePrefetchDecision: Equatable {
    /// Try the same chunk again after this many seconds.
    case retry(after: TimeInterval)
    /// Stop prefetching. `permanent` = the server rejected the request itself (4xx): never ask
    /// again for this scene in this app session; otherwise only for a cooldown (or until the
    /// server config changes).
    case giveUp(permanent: Bool)
}

struct TranscodePrefetchRetryPolicy: Equatable {
    /// Retries after a server error (5xx, 408, 429).
    var maxServerErrorRetries = 2
    /// Retries after a timeout, another transport error, a truncated / empty chunk or a decode
    /// failure: two, like a server error (#22). A panicking server shows up as a dropped
    /// connection, so this is what limits the requests it gets.
    var maxTransientRetries = 2
    /// First backoff; doubles per consecutive failure (1 s, 2 s, 4 s …).
    var baseDelay: TimeInterval = 1.0
    var maxDelay: TimeInterval = 8.0
    /// A longer `Retry-After` is not waited for inside a session: give up and cool down instead.
    var maxRetryAfter: TimeInterval = 30.0

    static let `default` = TranscodePrefetchRetryPolicy()

    /// Status codes that will not change on retry or later in the session: every 4xx except
    /// 408 (timeout), 429 (rate limit) and 401 / 403, plus anything else outside 2xx and 5xx.
    /// 404 stays permanent: the scene or its file is gone on the server, and a rescan that
    /// brings it back is rare enough to cost an app restart.
    static func isPermanent(status: Int) -> Bool {
        if (500...599).contains(status) { return false }
        if status == 408 || status == 429 { return false }
        if isAuthFailure(status: status) { return false }
        return !(200...299).contains(status)
    }

    /// 401 / 403: wrong or missing API key. Not retried (the same key fails again), but blocked
    /// only for the cooldown, and lifted at once when the server config (API key, headers)
    /// changes (`TranscodePrefetchBlocklist.removeTemporaryBlocks`).
    static func isAuthFailure(status: Int) -> Bool {
        status == 401 || status == 403
    }

    /// `priorFailures` = consecutive failures before this one; `jitter` scales the backoff
    /// (callers pass a random value in 0.8...1.2, tests a fixed one).
    func decide(
        _ failure: TranscodePrefetchFailure,
        priorFailures: Int,
        jitter: Double = 1.0
    ) -> TranscodePrefetchDecision {
        let attempt = max(0, priorFailures) + 1
        let retryLimit: Int
        var retryAfter: TimeInterval?

        switch failure {
        case .http(let status, let after):
            if Self.isPermanent(status: status) { return .giveUp(permanent: true) }
            if Self.isAuthFailure(status: status) { return .giveUp(permanent: false) }
            retryLimit = maxServerErrorRetries
            if status == 429 || status == 503 { retryAfter = after }
        case .network, .emptyChunk, .decodeFailed:
            retryLimit = maxTransientRetries
        }

        guard attempt <= retryLimit else { return .giveUp(permanent: false) }

        if let retryAfter, retryAfter > maxRetryAfter { return .giveUp(permanent: false) }
        let backoff = min(maxDelay, baseDelay * pow(2.0, Double(attempt - 1)))
        let jittered = backoff * min(1.5, max(0.5, jitter))
        return .retry(after: max(jittered, retryAfter ?? 0))
    }

    /// Seconds from a `Retry-After` value: delta-seconds or an HTTP date.
    static func parseRetryAfter(_ value: String?, now: Date = Date()) -> TimeInterval? {
        guard let raw = value?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        if let seconds = Int(raw) { return seconds >= 0 ? TimeInterval(seconds) : nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date = formatter.date(from: raw) else { return nil }
        return max(0, date.timeIntervalSince(now))
    }
}

/// Consecutive failures of one prefetch run; a decoded chunk resets it.
struct TranscodePrefetchFailureCounter {
    private(set) var consecutive = 0
    let policy: TranscodePrefetchRetryPolicy

    init(policy: TranscodePrefetchRetryPolicy = .default) {
        self.policy = policy
    }

    mutating func recordSuccess() {
        consecutive = 0
    }

    mutating func record(_ failure: TranscodePrefetchFailure, jitter: Double = 1.0) -> TranscodePrefetchDecision {
        let decision = policy.decide(failure, priorFailures: consecutive, jitter: jitter)
        consecutive += 1
        return decision
    }
}

/// App-session memory of scenes whose transcode failed, plus the "one request per scene" gate.
/// Keyed by server and scene, since Stash ids repeat across servers. Not persisted: a server
/// update may fix the source, and a relaunch is cheap to retry once.
final class TranscodePrefetchBlocklist: @unchecked Sendable {
    /// Posted by `ServerConfigManager` when the server, its API key or its headers change.
    static let serverConfigChanged = Notification.Name("ServerConfigChanged")

    static let shared = TranscodePrefetchBlocklist(observing: .default)

    /// How long a scene rests after its retries ran out, or after a 401 / 403.
    let cooldown: TimeInterval
    private let lock = NSLock()
    private var blockedUntil: [String: Date] = [:]
    private var inFlight: Set<String> = []
    private let observedCenter: NotificationCenter?
    private var configObserver: NSObjectProtocol?

    /// `observing`: lift the temporary blocks when that center posts a server config change
    /// (a corrected API key must not wait for the cooldown).
    init(cooldown: TimeInterval = 300, observing center: NotificationCenter? = nil) {
        self.cooldown = cooldown
        observedCenter = center
        configObserver = center?.addObserver(forName: Self.serverConfigChanged, object: nil, queue: nil) { [weak self] _ in
            self?.removeTemporaryBlocks()
        }
    }

    deinit {
        if let configObserver { observedCenter?.removeObserver(configObserver) }
    }

    /// Drops every cooldown, keeps the session-long (permanent) blocks.
    func removeTemporaryBlocks() {
        lock.lock()
        defer { lock.unlock() }
        blockedUntil = blockedUntil.filter { $0.value == .distantFuture }
    }

    static func key(serverID: String, sceneID: String) -> String {
        "\(serverID)|\(sceneID)"
    }

    func isBlocked(_ key: String, now: Date = Date()) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let until = blockedUntil[key] else { return false }
        if until > now { return true }
        blockedUntil[key] = nil
        return false
    }

    func block(_ key: String, permanent: Bool, now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        let until = permanent ? Date.distantFuture : now.addingTimeInterval(cooldown)
        if let existing = blockedUntil[key], existing >= until { return }
        blockedUntil[key] = until
    }

    /// `false` while another request for the same scene is still running.
    func beginRequest(_ key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return inFlight.insert(key).inserted
    }

    func endRequest(_ key: String) {
        lock.lock()
        defer { lock.unlock() }
        inFlight.remove(key)
    }

    func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        blockedUntil.removeAll()
        inFlight.removeAll()
    }
}
