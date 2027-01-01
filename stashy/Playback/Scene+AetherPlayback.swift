//
//  Scene+AetherPlayback.swift
//  stashy
//
//  Source URL for the playback engine. Never a server-side transcode:
//  the engine always plays the original file.
//

import Foundation

/// Stash's server-side captions (`.en.srt` next to the file) as URLs the engine can load —
/// shared by the iOS scene detail and the tvOS player.
enum StashCaptionURL {
    static func url(for caption: VideoCaption, scene: Scene) -> URL? {
        let base = resolveBase(scene.paths?.caption) ?? fallbackBase(sceneID: scene.id)
        guard let base, var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        var items = (components.queryItems ?? []).filter {
            let name = $0.name.lowercased()
            return name != "lang" && name != "type" && name != "apikey"
        }
        items.append(URLQueryItem(name: "lang", value: caption.languageCode))
        items.append(URLQueryItem(name: "type", value: caption.captionType))
        components.queryItems = items
        return signedURL(components.url)
    }

    static func resolveBase(_ path: String?) -> URL? {
        guard let path = path?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty else { return nil }
        if path.hasPrefix("http://") || path.hasPrefix("https://"), let url = URL(string: path) { return url }
        guard let config = ServerConfigManager.shared.activeConfig ?? ServerConfigManager.shared.loadConfig() else {
            return URL(string: path)
        }
        let trimmed = path.hasPrefix("/") ? String(path.dropFirst()) : path
        return URL(string: "\(config.baseURL)/\(trimmed)")
    }

    static func fallbackBase(sceneID: String) -> URL? {
        guard let config = ServerConfigManager.shared.activeConfig ?? ServerConfigManager.shared.loadConfig() else { return nil }
        return URL(string: "\(config.baseURL)/scene/\(sceneID)/caption")
    }
}

#if canImport(AetherEngine)
extension AetherSceneEngine {
    /// Registers the scene's server captions as external subtitle tracks. Call after `load`;
    /// republishes `subtitleTracks`, so the automatic selection can pick one.
    func registerCaptions(for scene: Scene) {
        guard let captions = scene.captions, !captions.isEmpty else { return }
        for caption in captions {
            guard let url = StashCaptionURL.url(for: caption, scene: scene) else { continue }
            let language = caption.languageCode.isEmpty || caption.languageCode == "00" ? nil : caption.languageCode
            let name = language.flatMap { Locale.current.localizedString(forIdentifier: $0) }
                ?? language?.uppercased()
                ?? tr("captions")
            _ = addExternalSubtitleTrack(url: url, name: name, language: language, formatHint: caption.captionType)
        }
    }
}
#endif

/// A Stasharr scene that is one part of a longer file: where it starts and ends in that file, in
/// seconds. Everything else about the scene (length, markers, resume time, sprites) counts from
/// the part's own start. Plain Stash has no parts.
nonisolated struct ScenePart: Codable, Equatable, Sendable {
    let start: Double
    let end: Double

    var length: Double { end - start }

    /// nil for values that describe no stretch of a file.
    var validated: ScenePart? {
        guard start.isFinite, end.isFinite, start >= 0, end > start else { return nil }
        return self
    }

    // The part travels with the source URL as a media fragment (`#t=start,end`), so every player
    // that loads the URL gets it. `AetherSceneEngine` takes it off before the file is opened.

    private static let prefix = "t="

    func attached(to url: URL) -> URL {
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        comps.fragment = "\(Self.prefix)\(start),\(end)"
        return comps.url ?? url
    }

    /// The URL without its part, and the part.
    static func split(_ url: URL) -> (url: URL, part: ScenePart?) {
        guard let fragment = url.fragment, fragment.hasPrefix(prefix),
              var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return (url, nil) }
        let times = fragment.dropFirst(prefix.count).split(separator: ",").compactMap { Double($0) }
        guard times.count == 2, let part = ScenePart(start: times[0], end: times[1]).validated else { return (url, nil) }
        comps.fragment = nil
        return (comps.url ?? url, part)
    }
}

extension Scene {
    /// Original-file URL for the playback engine, or nil when no source is known. Carries the
    /// scene's part of the file, if it is one.
    var aetherVideoURL: URL? {
        guard let url = originalFileURL else { return nil }
        return part?.validated?.attached(to: url) ?? url
    }

    /// The whole original file, without the scene's part.
    var originalFileURL: URL? {
        // 0. A finished local download wins (offline first).
        if let localURL = LocalDownloadStore.videoURL(sceneID: id) {
            return localURL
        }

        // 1. The stream path the server reported.
        if let streamPath = paths?.stream, let url = URL(string: streamPath) {
            return signedURL(url)
        }

        // 2. Constructed direct-stream endpoint.
        guard let config = ServerConfigManager.shared.loadConfig() else { return nil }
        return signedURL(URL(string: "\(config.baseURL)/scene/\(id)/stream"))
    }
}

extension Scene {
    /// Server-side transcodes, in the order the engine should try them when the original
    /// cannot be played. Stash serves both endpoints deterministically, so no `sceneStreams`
    /// query is needed.
    ///
    /// 1. `stream.m3u8` — HLS, segments transcoded on demand (seekable).
    /// 2. `stream.mp4` — progressive transcode from a non-seekable origin; a shifted start is
    ///    requested with `?start=<seconds>`.
    ///
    /// Empty for a local download: the file is already on the device, and a server transcode
    /// would be a step backwards (and unreachable offline).
    var transcodeFallbackURLs: [URL] {
        if LocalDownloadStore.videoURL(sceneID: id) != nil { return [] }
        guard let config = ServerConfigManager.shared.activeConfig
                ?? ServerConfigManager.shared.loadConfig() else { return [] }
        return PlaybackSourcePlan.transcodeFallbackURLs(baseURL: config.baseURL, sceneID: id)
            .compactMap { signedURL($0) }
    }
}

/// Reads the head of an original over HTTP and tells whether it is a fragmented MP4 (#22), so
/// the engine can start such a file on Stash's HLS transcode instead of the direct stream.
/// One small range request with a short timeout, authenticated like the engine's own requests
/// (signed URL plus the server's headers). A head that tells nothing answers `.unknown`, a read
/// that failed `.unreachable` (time limit, transport error) or `.rejected` (error status); the
/// playback start treats all three like before (original first), the watchdog and the caption
/// prefetcher do not (review N2, see `LoadHangWatchdogPolicy`, `TranscodePrefetchSourceGate`).
/// Verdicts are kept per URL in a bounded cache (`ContainerSniffCache`): conclusive ones for
/// hours, `.unknown` for minutes, a failed read for a minute, so Feeds rows and reopened scenes do
/// not pay the read again. Concurrent callers for the same URL share one read.
/// The live caption prefetcher reads the same verdicts (`SceneLiveTranscriptionController`).
@MainActor
enum SourceContainerSniffer {
    private static var cache = ContainerSniffCache<URL>()
    private static var inFlight: [URL: Task<MP4ContainerLayout, Never>] = [:]
    /// How long a caller (the playback start) waits for the verdict.
    private static let timeout: TimeInterval = 3
    /// How long a read that missed `timeout` may go on in the background. Its late verdict
    /// replaces the cached `.unreachable` (a server waking its disk, a slow link), so the caption
    /// prefetcher and the next open get the real answer.
    private static let lateReadLimit: TimeInterval = 15
    private static var configObserver: NSObjectProtocol?

    /// Drops `unknown` and failed-read verdicts on a server config change (API key, headers,
    /// server): a 401 sniff must not outlive the corrected key (review N6). Conclusive verdicts
    /// stay; a file's container does not change with the key.
    private static func observeConfigChangesOnce() {
        guard configObserver == nil else { return }
        configObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name("ServerConfigChanged"), object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { cache.removeInconclusive() }
        }
    }

    /// The cache key of a URL that can be sniffed; nil for local files and other schemes.
    private static func cacheKey(for url: URL) -> URL? {
        guard !url.isFileURL, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return nil
        }
        return urlByRemovingApiKeyQuery(url)
    }

    /// The verdict an earlier sniff of this URL left, without any request.
    static func cachedLayout(of url: URL) -> MP4ContainerLayout? {
        guard let key = cacheKey(for: url) else { return nil }
        return cache.layout(for: key)
    }

    /// nil for a URL that is never sniffed (local file, other scheme); `.unknown` when the head
    /// tells nothing, `.unreachable` / `.rejected` when it could not be read.
    static func layout(of url: URL) async -> MP4ContainerLayout? {
        guard let key = cacheKey(for: url) else { return nil }
        observeConfigChangesOnce()
        if let cached = cache.layout(for: key) { return cached }
        if let running = inFlight[key] { return await running.value }

        let requestURL = signedURL(url) ?? url
        let request = ContainerSniffRequest.make(
            url: requestURL,
            headers: ServerConfigManager.shared.activeConfig?.requestHeaders(for: requestURL) ?? [:],
            timeout: lateReadLimit
        )
        // Shared by every caller of this URL, so it is not cancelled with one of them; it answers
        // at the latest after `timeout`.
        let task = Task<MP4ContainerLayout, Never> { await readLayout(request, key: key) }
        inFlight[key] = task
        let layout = await task.value
        inFlight[key] = nil
        // A late verdict stored meanwhile is kept: the cache never lets a failed read replace it.
        cache.store(layout, for: key)
        return layout
    }

    private static func readLayout(_ request: URLRequest, key: URL) async -> MP4ContainerLayout {
        // `timeoutInterval` is an idle timeout only; a server that trickles is cut off by the
        // background limit too.
        let read = Task.detached(priority: .userInitiated) { () -> MP4ContainerLayout in
            let layout: MP4ContainerLayout
            let detail: String
            do {
                let head = try await readHead(request)
                layout = FragmentedMP4Sniffer.classify(head)
                detail = "brands \(FragmentedMP4Sniffer.brands(head) ?? [])"
            } catch {
                layout = ContainerSniffRequest.failureLayout(for: error)
                detail = error.localizedDescription
            }
            await MainActor.run {
                AppLog.debug("Container sniff \(redactedURLString(key)): \(layout), \(detail)")
            }
            return layout
        }
        let backgroundLimit = UInt64(lateReadLimit * 1_000_000_000)
        let backgroundDeadline = Task.detached {
            try? await Task.sleep(nanoseconds: backgroundLimit)
            read.cancel()
        }

        // Whichever comes first: the verdict, or the caller's time limit. Neither child cancels
        // `read` (an unstructured task), so a late read goes on.
        let callerLimit = UInt64(timeout * 1_000_000_000)
        let first: MP4ContainerLayout? = await withTaskGroup(of: MP4ContainerLayout?.self) { group in
            group.addTask { await read.value }
            group.addTask {
                try? await Task.sleep(nanoseconds: callerLimit)
                return nil
            }
            let result = await group.next() ?? nil
            group.cancelAll()
            return result
        }
        if let first {
            backgroundDeadline.cancel()
            return first
        }

        AppLog.debug("Container sniff \(redactedURLString(key)) unreachable after \(Int(timeout))s, reading on in the background")
        Task { @MainActor in
            let late = await read.value
            backgroundDeadline.cancel()
            // Only an answer from the file; a late failure leaves the `.unreachable` in place.
            guard !late.isReadFailure else { return }
            cache.store(late, for: key)
        }
        return .unreachable
    }

    /// Streams at most `headByteCount` bytes and stops: a server that ignores `Range` answers 200
    /// with the whole file, which must not be downloaded.
    nonisolated private static func readHead(_ request: URLRequest) async throws -> Data {
        let (stream, response) = try await StashNetworking.session.bytes(for: request)
        defer { stream.task.cancel() }
        let status = (response as? HTTPURLResponse)?.statusCode
        guard ContainerSniffRequest.accepts(status: status) else {
            throw ContainerSniffHTTPError(status: status ?? 0)
        }
        var head = HeadAccumulator(limit: FragmentedMP4Sniffer.headByteCount)
        var buffer = [UInt8]()
        buffer.reserveCapacity(4096)
        for try await byte in stream {
            buffer.append(byte)
            if buffer.count == 4096 {
                head.append(buffer)
                buffer.removeAll(keepingCapacity: true)
                if head.isFull { break }
            }
        }
        head.append(buffer)
        return head.data
    }
}

#if !os(tvOS)
extension Scene {
    /// Markers for the player's time bar: start time plus the title, falling back to the
    /// primary tag's name.
    var timeBarMarkers: [AetherTimeBarMarker] {
        (sceneMarkers ?? []).map { marker in
            let title = marker.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return AetherTimeBarMarker(seconds: marker.seconds,
                                       title: title.isEmpty ? marker.primaryTag?.name : title)
        }
    }
}
#endif

// MARK: - Feeds playback window (shared by the iOS Feeds tab and tvOS Feeds)

/// Settings › Playback › "Feeds start position": where a Feeds › Scenes row starts (and loops
/// back to), so the feed does not open on studio intros. Worked out once per scene and feed
/// session and then kept, so a Random start stays put while the row stays and for its loop,
/// and an engine rebuild by the watchdog lands on the same spot.
@MainActor
enum ReelsSceneStartPositions {
    private static var cache: [String: Double] = [:]

    /// Videos shorter than this always start at 0.
    private static let minimumDuration: Double = 120
    /// A start this close to the end starts at 0 instead.
    private static let endMargin: Double = 5
    private static let skipSeconds: Double = 30

    static func reset() { cache.removeAll() }

    static func start(for scene: Scene) -> Double {
        let setting = TabManager.shared.feedsSceneStartPosition
        let key = "\(setting.rawValue)|\(scene.id)"
        if let cached = cache[key] { return cached }
        let value = compute(for: scene, setting: setting)
        cache[key] = value
        return value
    }

    private static func compute(for scene: Scene, setting: TabManager.FeedsSceneStartPosition) -> Double {
        guard let duration = scene.sceneDuration, duration.isFinite, duration >= minimumDuration else { return 0 }
        // Square and vertical videos are mostly short-form content that starts right away.
        if let file = scene.files?.first, let width = file.width, let height = file.height,
           width > 0, height > 0, width <= height {
            return 0
        }
        let start: Double
        switch setting {
        case .beginning:
            return 0
        case .firstMarker:
            let detailMarkers = scene.sceneMarkers?.map(\.seconds).filter { $0.isFinite && $0 >= 0 }.min()
            start = [scene.earliestMarkerSeconds, detailMarkers].compactMap { $0 }.min() ?? skipSeconds
        case .skip30:
            start = skipSeconds
        case .random:
            start = Double.random(in: 0..<(duration * 0.5))
        }
        guard start > 0, start < duration - endMargin else { return 0 }
        return start
    }
}

/// The stretch of a source file a Feeds row plays (marker rows: their part of the scene).
/// The scrubber shows it as 0…`length`; the engine keeps working in file time.
struct ReelPlaybackSegment: Equatable {
    // Markers without an end in Stash play Settings › Playback › "Marker length" (30 s default).

    let start: Double
    let end: Double

    var length: Double { max(0.1, end - start) }

    /// Segment-relative time (the scrubber's) → file time, kept inside the segment.
    func fileTime(forRelative relative: Double) -> Double {
        min(max(start, start + relative), max(start, end - 0.1))
    }

    /// File time → segment-relative time for the scrubber.
    func relativeTime(forFile time: Double) -> Double {
        min(max(0, time - start), length)
    }

    /// A marker's stretch of its scene: `seconds` to `end_seconds` when Stash has an end for
    /// it, otherwise Settings › Playback › "Marker length" from the marker on — clamped to the
    /// file's length when that is known.
    static func marker(_ m: SceneMarker) -> ReelPlaybackSegment {
        let start = max(0, m.seconds)
        var end: Double
        if let explicitEnd = m.endSeconds, explicitEnd > start + 0.1 {
            end = explicitEnd
        } else {
            end = start + TabManager.storedFeedsMarkerDefaultSeconds
        }
        if let fileDuration = m.scene?.files?.first?.duration, fileDuration > start + 0.5 {
            end = min(end, fileDuration)
        }
        return ReelPlaybackSegment(start: start, end: end)
    }

    /// The same segment with its end pulled in to a file length learnt at runtime.
    func clamped(toFileDuration duration: Double?) -> ReelPlaybackSegment {
        guard let duration, duration.isFinite, duration > start + 0.5, duration < end else { return self }
        return ReelPlaybackSegment(start: start, end: duration)
    }
}
