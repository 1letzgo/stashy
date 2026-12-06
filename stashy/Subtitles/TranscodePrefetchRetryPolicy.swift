import Foundation

// Failure handling of the live caption prefetcher (`SceneTranscodeAudioPrefetcher`), kept free
// of AVFoundation / app types so it can be unit-tested on its own (issue #22).
//
// Every request to `stream.mp4?start=…&resolution=LOW` starts an ffmpeg process on the Stash
// server. Stash answers 400 when that process does not start (e.g. `-ss` on a fragmented iso5
// source) and v0.32.0 has crashed with a nil-pointer panic on such a request, so the prefetcher
// must never hammer a failing scene: a 4xx stops it for the rest of the app session, server and
// transport errors get a few retries with growing backoff and then a cooldown.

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
    /// again for this scene in this app session; otherwise only for a cooldown.
    case giveUp(permanent: Bool)
}

struct TranscodePrefetchRetryPolicy: Equatable {
    /// Retries after a server error (5xx, 408, 429): the server said it is unhealthy, so fewer.
    var maxServerErrorRetries = 2
    /// Retries after a transport error, a truncated / empty chunk or a decode failure. Three, like
    /// the loop allowed before, because dropped connections happen on healthy servers too.
    var maxTransientRetries = 3
    /// First backoff; doubles per consecutive failure (1 s, 2 s, 4 s …).
    var baseDelay: TimeInterval = 1.0
    var maxDelay: TimeInterval = 8.0
    /// A longer `Retry-After` is not waited for inside a session: give up and cool down instead.
    var maxRetryAfter: TimeInterval = 30.0

    static let `default` = TranscodePrefetchRetryPolicy()

    /// Status codes that will not change on retry: every 4xx except 408 (timeout) and 429 (rate
    /// limit), plus anything else outside 2xx and 5xx.
    static func isPermanent(status: Int) -> Bool {
        if (500...599).contains(status) { return false }
        if status == 408 || status == 429 { return false }
        return !(200...299).contains(status)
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
    static let shared = TranscodePrefetchBlocklist()

    /// How long a scene rests after its retries ran out without a 4xx.
    let cooldown: TimeInterval
    private let lock = NSLock()
    private var blockedUntil: [String: Date] = [:]
    private var inFlight: Set<String> = []

    init(cooldown: TimeInterval = 300) {
        self.cooldown = cooldown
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
