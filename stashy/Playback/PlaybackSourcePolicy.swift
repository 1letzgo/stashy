//
//  PlaybackSourcePolicy.swift
//  stashy
//
//  Which source a scene starts on: the original file or Stash's HLS transcode (#22).
//  Pure logic only (Foundation, no app types), so it can be tested outside the app target:
//  the container sniff over the head of a file, the Settings › Playback source mode and the
//  ladder plan built from both, the sniff verdict cache, the load-hang watchdog deadline and the
//  rung switch gate. The network read lives in `Scene+AetherPlayback.swift`, the engine side in
//  `AetherSceneEngine.swift`.
//  `nonisolated`: the stashyTV target defaults to main-actor isolation, and this is plain data.
//

import Foundation

// MARK: - Settings › Playback › Source

/// Settings › Playback › "Source": how a scene with a transcode ladder starts.
nonisolated enum PlaybackSourceMode: String, CaseIterable, Identifiable, Sendable {
    /// The original, unless its container is a fragmented MP4 (then HLS); the ladder falls
    /// back to HLS and the progressive transcode when the original fails anyway.
    case automatic
    /// Always the original first, as before #22. The ladder still catches a failure.
    case direct
    /// Always Stash's HLS transcode (`stream.m3u8`), the progressive transcode behind it.
    case hls

    var id: String { rawValue }

    static let storageKey = "player_source_mode"
    static let defaultMode: PlaybackSourceMode = .automatic

    /// Readable from any thread; nothing stored (or an unknown value) is `automatic`.
    static func stored(in defaults: UserDefaults = .standard) -> PlaybackSourceMode {
        defaults.string(forKey: storageKey).flatMap(PlaybackSourceMode.init(rawValue:)) ?? defaultMode
    }
}

/// Settings › Playback › "Streaming Quality" (#28): the size the server converts to. Anything but
/// `original` streams Stash's transcode at that size. Android `StreamQuality`, same key and values.
nonisolated enum PlaybackStreamQuality: String, CaseIterable, Identifiable, Sendable {
    case original
    case p1080 = "1080p"
    case p720 = "720p"
    case p480 = "480p"
    case p240 = "240p"

    var id: String { rawValue }

    static let storageKey = "player_stream_quality"

    static func stored(in defaults: UserDefaults = .standard) -> PlaybackStreamQuality {
        defaults.string(forKey: storageKey).flatMap(PlaybackStreamQuality.init(rawValue:)) ?? .original
    }

    /// Stash's `StreamingResolutionEnum`, sent as `resolution=`; nil sends none.
    var resolution: String? {
        switch self {
        case .original: return nil
        case .p1080: return "FULL_HD"
        case .p720: return "STANDARD_HD"
        case .p480: return "STANDARD"
        case .p240: return "LOW"
        }
    }
}

/// What the player menu offers for the running scene (#28), for that scene only.
nonisolated enum PlaybackStreamChoice: String, CaseIterable, Identifiable, Sendable {
    case original
    /// Converted at the server's own streaming size.
    case hls
    case p1080, p720, p480, p240

    var id: String { rawValue }

    var mode: PlaybackSourceMode { self == .original ? .direct : .hls }

    var quality: PlaybackStreamQuality {
        switch self {
        case .original, .hls: return .original
        case .p1080: return .p1080
        case .p720: return .p720
        case .p480: return .p480
        case .p240: return .p240
        }
    }

    /// The choice that describes what is playing.
    static func of(isTranscode: Bool, quality: PlaybackStreamQuality) -> PlaybackStreamChoice {
        guard isTranscode else { return .original }
        return allCases.first { $0 != .original && $0.quality == quality } ?? .hls
    }
}

// MARK: - Container sniff

/// Layout of an ISO BMFF (MP4 / MOV) file as far as its first bytes tell.
nonisolated enum MP4ContainerLayout: Equatable, Sendable {
    /// Fragmented MP4: a `moov` with `mvex` (usually empty, `empty_moov`), `sidx` / `styp` /
    /// `moof` at the top level. The samples live in the fragments.
    case fragmented
    /// Regular MP4: a `moov` with sample tables (faststart) or the `mdat` before the `moov`.
    case progressive
    /// Readable, but not an ISO BMFF file (Matroska / WebM, MPEG-TS, AVI, …).
    case notMP4
    /// The head was read, but it tells nothing (too few bytes, an unusual box order).
    case unknown
    /// The head read did not finish: the time limit ran out or the connection failed. Nothing is
    /// known about the file; the network or the server is slow or down (#22, review N2).
    case unreachable
    /// The server answered the head read with an error status (401, 403, 404, 5xx, …). Nothing
    /// is known about the file (review N2).
    case rejected

    /// A verdict that holds as long as the file does; the others may change on the next read.
    var isConclusive: Bool {
        switch self {
        case .fragmented, .progressive, .notMP4: return true
        case .unknown, .unreachable, .rejected: return false
        }
    }

    /// The read itself failed, so not even the head's first bytes were seen. Unlike `unknown`
    /// (the server sent the file's bytes, they are just unusual) this says nothing about the
    /// container, and the next read may well succeed.
    var isReadFailure: Bool { self == .unreachable || self == .rejected }
}

nonisolated enum FragmentedMP4Sniffer {
    /// Bytes read from the start of the file. An `empty_moov` of a fragmented file is a few KB,
    /// so this holds the `ftyp`, the `moov` and the first `sidx` / `moof` headers with room to
    /// spare; a faststart `moov` larger than this is a progressive file by itself.
    static let headByteCount = 64 * 1024

    /// Brands written by DASH / CMAF packagers and by ffmpeg's `+dash` / `+frag_*` movflags.
    /// A hint only: the boxes decide, a brand never does on its own.
    static let fragmentedBrands: Set<String> = ["iso5", "iso6", "iso8", "iso9", "dash", "msdh", "msix", "cmfc", "cmf2"]

    /// Top-level box types of an ISO BMFF file. The first box must be one of these, or the
    /// head is not an MP4 at all.
    private static let knownTopLevelTypes: Set<String> = [
        "ftyp", "styp", "moov", "moof", "mdat", "sidx", "free", "skip", "wide", "pdin",
        "uuid", "meta", "mfra", "emsg", "prft", "ssix", "pnot", "junk"
    ]

    /// Box types that occur only in fragmented files.
    private static let fragmentTopLevelTypes: Set<String> = ["moof", "sidx", "styp", "mfra", "ssix", "emsg"]

    /// Classifies the head of a file. Boxes may run past the end of `head`; only their headers
    /// (and a `moov`'s direct children) are read.
    static func classify(_ head: Data) -> MP4ContainerLayout {
        let bytes = [UInt8](head)
        var offset = 0
        var sawAnyBox = false

        while offset + 8 <= bytes.count {
            guard let header = boxHeader(bytes, at: offset) else {
                // A broken size field: an MP4 head is never like that, unless nothing has been
                // recognised yet (then it is no MP4).
                return sawAnyBox ? .unknown : .notMP4
            }
            if !sawAnyBox {
                guard knownTopLevelTypes.contains(header.type) else { return .notMP4 }
                sawAnyBox = true
            }

            switch header.type {
            case let type where fragmentTopLevelTypes.contains(type):
                return .fragmented
            case "mdat":
                // Samples before any fragment: a regular file (`moov` at the end, or already
                // read and found without `mvex`).
                return .progressive
            case "moov":
                let bodyStart = offset + header.headerSize
                // Sizes come from the server: a 64-bit size near `Int.max` must not overflow.
                // `offset <= bytes.count` here, so the subtraction cannot.
                let remaining = bytes.count - offset
                let end = header.size.map { $0 <= remaining ? offset + $0 : bytes.count } ?? bytes.count
                if containsChild("mvex", bytes, from: bodyStart, to: end) {
                    return .fragmented
                }
                if let size = header.size, size <= remaining {
                    // The whole `moov` is here and has no `mvex`: sample tables, not fragments.
                    return .progressive
                }
                // A `moov` that runs past the head: a fragmented file's `moov` describes no
                // samples and is a few KB, so one this large carries sample tables. The `moov`'s
                // own size decides (review N4): a small one that merely starts late in the head
                // (a large `free` before it) is not read far enough to tell. A full head is
                // required too, so an absurd size in a few bytes of junk decides nothing.
                let moovIsLarge = header.size.map { $0 >= headByteCount / 2 } ?? true
                if moovIsLarge, bytes.count >= headByteCount / 2 { return .progressive }
                return .unknown
            default:
                break
            }

            guard let size = header.size else { return .unknown }  // box runs to the end of file
            // The next box starts past the head (or the size is absurd): nothing more to read.
            guard size <= bytes.count - offset else { return .unknown }
            offset += size
        }
        return .unknown
    }

    /// Major and compatible brands of a leading `ftyp`, or nil without one.
    static func brands(_ head: Data) -> [String]? {
        let bytes = [UInt8](head)
        guard let header = boxHeader(bytes, at: 0), header.type == "ftyp" else { return nil }
        let start = header.headerSize
        let end = min(header.size ?? bytes.count, bytes.count)
        guard end >= start + 8 else { return nil }
        var result = [fourCC(bytes, at: start)]
        var cursor = start + 8  // major brand + minor version
        while cursor + 4 <= end {
            result.append(fourCC(bytes, at: cursor))
            cursor += 4
        }
        return result
    }

    // MARK: Box parsing

    private struct BoxHeader {
        let type: String
        /// Full box size including the header; nil for a box that runs to the end of the file.
        let size: Int?
        let headerSize: Int
    }

    private static func boxHeader(_ bytes: [UInt8], at offset: Int) -> BoxHeader? {
        guard offset >= 0, offset + 8 <= bytes.count else { return nil }
        let size32 = readUInt32(bytes, at: offset)
        let type = fourCC(bytes, at: offset + 4)
        guard type.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value < 0x7F }) else { return nil }
        switch size32 {
        case 0:
            return BoxHeader(type: type, size: nil, headerSize: 8)
        case 1:
            guard offset + 16 <= bytes.count else { return nil }
            let size64 = readUInt64(bytes, at: offset + 8)
            guard size64 >= 16, size64 <= UInt64(Int.max) else { return nil }
            return BoxHeader(type: type, size: Int(size64), headerSize: 16)
        case 2..<8:
            return nil
        default:
            return BoxHeader(type: type, size: Int(size32), headerSize: 8)
        }
    }

    /// Whether a direct child of the box body `[start, end)` has the given type.
    private static func containsChild(_ type: String, _ bytes: [UInt8], from start: Int, to end: Int) -> Bool {
        let end = min(end, bytes.count)
        var cursor = start
        while cursor + 8 <= end {
            guard let child = boxHeader(bytes, at: cursor) else { return false }
            if child.type == type { return true }
            guard let size = child.size, size <= end - cursor else { return false }
            cursor += size
        }
        return false
    }

    private static func readUInt32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24) | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8) | UInt32(bytes[offset + 3])
    }

    private static func readUInt64(_ bytes: [UInt8], at offset: Int) -> UInt64 {
        (UInt64(readUInt32(bytes, at: offset)) << 32) | UInt64(readUInt32(bytes, at: offset + 4))
    }

    private static func fourCC(_ bytes: [UInt8], at offset: Int) -> String {
        String(decoding: bytes[offset..<offset + 4], as: UTF8.self)
    }
}

// MARK: - Sniff request

/// The request and response rules of the head read (the read itself is in
/// `Scene+AetherPlayback.swift`).
nonisolated enum ContainerSniffRequest {
    /// A range request for the head, with the server's headers (API key, custom headers). The
    /// range is set last, so no configured header can widen it.
    static func make(url: URL, headers: [String: String], timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.setValue("bytes=0-\(FragmentedMP4Sniffer.headByteCount - 1)", forHTTPHeaderField: "Range")
        return request
    }

    /// 206 (range honoured) and 200 (range ignored: the whole file follows, of which only the
    /// head is read) carry the head. Anything else (401, 404, 5xx, …) is no answer to classify.
    /// nil (a non-HTTP response) is accepted.
    static func accepts(status: Int?) -> Bool {
        guard let status else { return true }
        return (200..<300).contains(status)
    }

    /// The verdict of a read that threw: an error status of the server is `rejected`, anything
    /// else (time limit, transport error, cancellation by the read's own deadline) `unreachable`.
    static func failureLayout(for error: Error) -> MP4ContainerLayout {
        error is ContainerSniffHTTPError ? .rejected : .unreachable
    }
}

/// The head read got an answer `ContainerSniffRequest.accepts` does not take.
nonisolated struct ContainerSniffHTTPError: Error, Equatable {
    let status: Int
}

/// Collects the head of a response and stops at `limit` bytes, whatever the server sends.
nonisolated struct HeadAccumulator {
    let limit: Int
    private(set) var data = Data()

    init(limit: Int) {
        self.limit = max(0, limit)
        data.reserveCapacity(self.limit)
    }

    var isFull: Bool { data.count >= limit }

    mutating func append(_ bytes: [UInt8]) {
        let room = limit - data.count
        guard room > 0, !bytes.isEmpty else { return }
        data.append(contentsOf: bytes.prefix(room))
    }
}

// MARK: - Ladder plan

nonisolated enum PlaybackSourcePlan {
    /// Stash's transcode endpoints in ladder order: HLS (`stream.m3u8`, seekable, segments
    /// transcoded on demand) first, then the progressive transcode (`stream.mp4`, which seeks
    /// with `?start=`). No `resolution` here: the engine adds it for a chosen quality
    /// (`applying(quality:to:)`), otherwise the server's own streaming default applies.
    static func transcodeFallbackURLs(baseURL: String, sceneID: String) -> [URL] {
        let base = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        return [
            URL(string: "\(base)/scene/\(sceneID)/stream.m3u8"),
            URL(string: "\(base)/scene/\(sceneID)/stream.mp4")
        ].compactMap { $0 }
    }

    /// Whether a ladder URL is Stash's HLS playlist.
    static func isHLS(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "m3u8"
    }

    /// Whether the mode needs the original's container sniffed before the load.
    static func needsContainerSniff(mode: PlaybackSourceMode, quality: PlaybackStreamQuality = .original) -> Bool {
        mode == .automatic && quality == .original
    }

    /// The rung a scene starts on: -1 is the original, 0… an index into `fallbackSources`.
    /// HLS is chosen only when the ladder has an HLS rung; without a ladder (local downloads,
    /// markers, previews) the original always plays. A quality other than the original is always
    /// the server's transcode, whatever the mode says (#28).
    static func startRung(mode: PlaybackSourceMode,
                          quality: PlaybackStreamQuality = .original,
                          layout: MP4ContainerLayout?,
                          fallbackSources: [URL]) -> Int {
        guard let hlsIndex = fallbackSources.firstIndex(where: isHLS) else { return -1 }
        if quality != .original { return hlsIndex }
        switch mode {
        case .direct:
            return -1
        case .hls:
            return hlsIndex
        case .automatic:
            // A failed read (`unreachable`, `rejected`) keeps the original too: a progressive
            // file is the common case, the ladder catches the rest (an error status fails the
            // original's own load at once, a hang meets the watchdog), and the failed verdict is
            // cached for a minute only, so the next open reads the head again (review N2a).
            return layout == .fragmented ? hlsIndex : -1
        }
    }

    /// A ladder URL with the `resolution` of the quality; every other query item (the API key)
    /// is kept, and `original` leaves none.
    static func applying(quality: PlaybackStreamQuality, to url: URL) -> URL {
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        // Percent-encoded as it came: re-encoding would turn a `%2B` in the API key into a space.
        var items = comps.percentEncodedQueryItems ?? []
        let hadResolution = items.contains { $0.name == "resolution" }
        guard quality.resolution != nil || hadResolution else { return url }
        items.removeAll { $0.name == "resolution" }
        if let resolution = quality.resolution {
            items.append(URLQueryItem(name: "resolution", value: resolution))
        }
        comps.percentEncodedQueryItems = items.isEmpty ? nil : items
        return comps.url ?? url
    }

    /// Stash serves a shifted progressive transcode as `?start=<seconds>`; any earlier `start`
    /// is replaced, every other query item (the API key) kept.
    static func appendingStartQuery(seconds: Double, to url: URL) -> URL {
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        var items = (comps.queryItems ?? []).filter { $0.name != "start" }
        items.append(URLQueryItem(name: "start", value: String(format: "%.3f", max(0, seconds))))
        comps.queryItems = items
        return comps.url ?? url
    }
}

// MARK: - Sniff verdict cache

/// Verdicts of the container sniff, per original URL (without its API key). Bounded, because
/// Feeds sniff a new URL per row: past `capacity` the expired entries go first, then the least
/// recently used ones. Conclusive verdicts live for hours (a file replaced under the same URL is
/// read again after that); `unknown` (the head was read and tells nothing, which a second read
/// will not change) for minutes; a failed read (`unreachable`, `rejected`) only for a minute
/// (review N2): long enough that the engine's load, its watchdog and the caption prefetcher of
/// the same open share it, short enough that the next open after a timeout, a network change or
/// a corrected API key reads the head again instead of starting a fragmented MP4 on the
/// original for ten minutes. A failed read never replaces a valid answer from the file.
nonisolated struct ContainerSniffCache<Key: Hashable> {
    struct Entry {
        let layout: MP4ContainerLayout
        let expires: Date
        var lastUse: Date
    }

    let capacity: Int
    let conclusiveLifetime: TimeInterval
    let inconclusiveLifetime: TimeInterval
    let failedReadLifetime: TimeInterval
    private(set) var entries: [Key: Entry] = [:]

    init(capacity: Int = 256,
         conclusiveLifetime: TimeInterval = 6 * 3600,
         inconclusiveLifetime: TimeInterval = 10 * 60,
         failedReadLifetime: TimeInterval = 60) {
        self.capacity = max(1, capacity)
        self.conclusiveLifetime = conclusiveLifetime
        self.inconclusiveLifetime = inconclusiveLifetime
        self.failedReadLifetime = failedReadLifetime
    }

    func lifetime(of layout: MP4ContainerLayout) -> TimeInterval {
        if layout.isConclusive { return conclusiveLifetime }
        return layout.isReadFailure ? failedReadLifetime : inconclusiveLifetime
    }

    /// The verdict still valid at `now`; an expired one is dropped.
    mutating func layout(for key: Key, now: Date = Date()) -> MP4ContainerLayout? {
        guard var entry = entries[key] else { return nil }
        guard entry.expires > now else {
            entries[key] = nil
            return nil
        }
        entry.lastUse = now
        entries[key] = entry
        return entry.layout
    }

    mutating func store(_ layout: MP4ContainerLayout, for key: Key, now: Date = Date()) {
        // A verdict from the file's bytes (stored by a read that finished late, or by another
        // caller) outranks a failed read that arrives after it.
        if layout.isReadFailure, let existing = entries[key], existing.expires > now,
           !existing.layout.isReadFailure {
            return
        }
        entries[key] = Entry(layout: layout, expires: now.addingTimeInterval(lifetime(of: layout)), lastUse: now)
        guard entries.count > capacity else { return }
        entries = entries.filter { $0.value.expires > now }
        while entries.count > capacity,
              let oldest = entries.min(by: { $0.value.lastUse < $1.value.lastUse })?.key {
            entries[oldest] = nil
        }
    }

    mutating func removeAll() { entries.removeAll() }

    /// Drops every verdict that may change on the next read (`unknown`, failed reads) and keeps
    /// the conclusive ones: after a server config change (API key, headers) the head is read
    /// again at once (review N6), while a file's container does not change with the key.
    mutating func removeInconclusive() {
        entries = entries.filter { $0.value.layout.isConclusive }
    }
}

// MARK: - Loads that waited

/// Whether a load that had to wait before reaching the engine is still wanted (#22, review N7 /
/// N9). Two loads wait: a host load behind its container sniff, and a rung switch whose task
/// has not run yet. A stop, a newer host load or any other load in between makes them stale.
nonisolated enum PendingLoadCheck {
    /// A host load back from its sniff. Every host load and every stop counts the token up, so
    /// only the newest host load goes on; a stale one leaves `isLoading` to whoever is current.
    static func hostLoadMayStart(token: Int, currentToken: Int) -> Bool {
        token == currentToken
    }

    /// A host load of another item than the one the ladder holds (`primary`, nil after a stop or
    /// on a fresh engine) takes the outgoing picture down before its head sniff, so the surfaces
    /// show poster and spinner during the up to 3 s (#22, review N7). The same item again keeps
    /// its picture until the new session replaces it.
    static func hostLoadClearsPicture(requested: URL, primary: URL?) -> Bool {
        requested != primary
    }

    /// A rung switch's task before its load: it starts only while its task is not cancelled
    /// (stop), it is still the switch in flight (no stop / host-load reset, no newer switch) and
    /// no other load started since the switch was decided (`generation`: a host load of the same
    /// URL, a reload, a seek reload). A stale switch hands its gate back with `.superseded`.
    static func switchMayStart(switchID: Int,
                               inFlight: Int?,
                               generation: Int,
                               currentGeneration: Int,
                               isCancelled: Bool) -> Bool {
        !isCancelled && inFlight == switchID && generation == currentGeneration
    }
}

// MARK: - Load-hang watchdog

/// How long the engine's `load` of a rung may take before the ladder moves on (#22).
nonisolated enum LoadHangWatchdogPolicy {
    /// The hang class of #22 (a fragmented MP4 on the native route, opened fragment by fragment
    /// with a steady trickle of range requests), a transcode rung, or an original nothing is
    /// known about.
    static let standardSeconds: Double = 25
    /// An original the head sniff read as a regular MP4 (or another container): not the class
    /// that hangs, and a large file with its `moov` at the end can legitimately take this long to
    /// open over a slow WAN. Still bounded, so a real hang reaches the ladder.
    /// Also an original whose head read did not finish in time or lost its connection
    /// (`unreachable`, review N2c): the link is then too slow (or the server's disk still spinning
    /// up) for 25 s to tell a slow open from a hang, and a regular file must not be switched to a
    /// transcode for that. A fragmented MP4 in that state reaches the ladder after this instead of
    /// 25 s, once per open; the failed verdict lives a minute, so the next open reads again.
    static let knownRegularSeconds: Double = 60

    /// Request activity is no signal here: the #22 hang itself keeps issuing 206 range requests,
    /// so a deadline that grew while bytes flow would never fire for it. The container decides.
    /// `rejected` keeps 25 s: the network answered quickly, and the original's own load meets the
    /// same error status and fails on its own long before.
    /// `notMP4` keeps 60 s (review N5, deliberate): Matroska with its Cues and AVI with its `idx1`
    /// at the end need a read at the end of the file like a `moov` at the end, and neither is the
    /// class that hangs.
    static func seconds(isOriginal: Bool, layout: MP4ContainerLayout?) -> Double {
        guard isOriginal else { return standardSeconds }
        switch layout {
        case .progressive?, .notMP4?, .unreachable?:
            return knownRegularSeconds
        case .fragmented?, .unknown?, .rejected?, nil:
            return standardSeconds
        }
    }
}

// MARK: - Rung switch gate

/// One rung switch at a time (#22, review M5). A failing source usually fires several triggers at
/// once (engine error, playback error, load throw); only the first may switch. The exception is
/// the load-hang watchdog of the load an in-flight switch started: that switch is what hangs, so
/// it must not block the next one. Each switch carries an id, and only the switch that is still
/// current may end the in-flight state and report its rung, so a superseded switch that returns
/// late cannot clear a newer one or show a stale badge / toast.
nonisolated struct FallbackSwitchGate: Equatable, Sendable {
    private(set) var inFlight: Int?
    private var lastID = 0

    var isInFlight: Bool { inFlight != nil }

    /// A new switch id, or nil when a switch is in flight and this trigger may not supersede it.
    mutating func begin(supersedingHang: Bool = false) -> Int? {
        if inFlight != nil, !supersedingHang { return nil }
        lastID &+= 1
        inFlight = lastID
        return lastID
    }

    /// The switch's load returned. `true` = it is still the current switch: the gate opens and
    /// the caller reports the rung. `false` = superseded (or reset): report nothing.
    mutating func finish(_ id: Int) -> Bool {
        guard inFlight == id else { return false }
        inFlight = nil
        return true
    }

    /// A new host load or a stop: no switch is current any more. Ids keep counting, so a task of
    /// an earlier switch can never match again.
    mutating func reset() {
        inFlight = nil
    }

    /// What the switch's task does once its load is back (#22, review N3).
    enum Completion: Equatable, Sendable {
        /// The rung loaded: report it (badge / toast).
        case reportRung
        /// The rung's own load failed: the gate is open again and the ladder moves on, if there
        /// is a next rung. Nothing is reported for the failed rung.
        case moveOn
        /// Superseded or reset (a newer switch, a host load, a reload of the same source): report
        /// nothing and start nothing.
        case none
        /// The last rung loaded (#22, review N11): no badge / toast for it. AetherEngine's `load`
        /// returns before the first frame is up, so a healthy load cannot be told from one that
        /// shows nothing yet; the first-frame watchdog stays armed and gives up if no picture comes.
        case keepWatching
        /// The last rung's own load failed (#22, review N11): nothing left to switch to, so the
        /// caller ends it with "Unable to play this scene" now, not after the 20 s watchdog.
        case giveUp
    }

    /// `finish` plus the outcome of the switch's load. Only the current switch may open the gate,
    /// and only a load that really came up on a middle rung reports its rung. A failure inside the
    /// switch would otherwise be swallowed: every trigger it fires meets the closed gate of its own
    /// switch. A load another load overtook (same URL, reload, loop) also closes the gate, quietly,
    /// so the ladder is not stuck behind a switch nobody finishes.
    /// `isLastRung`: the switch loaded the last rung of the ladder; it never reports a badge and a
    /// failure there gives up instead of moving on (#22, review N11).
    mutating func complete(_ id: Int, outcome: RungLoadOutcome, isLastRung: Bool = false) -> Completion {
        guard finish(id) else { return .none }
        switch outcome {
        case .loaded: return isLastRung ? .keepWatching : .reportRung
        case .failed: return isLastRung ? .giveUp : .moveOn
        case .superseded: return .none
        }
    }
}

/// How a rung's load ended, as the engine sees it once `load` is back (#22, review N3).
nonisolated enum RungLoadOutcome: Equatable, Sendable {
    /// `load` returned and the engine is not in its error state.
    case loaded
    /// `load` threw, the engine reports an error, or a watchdog gave up on it.
    case failed
    /// A newer load (or a stop) took over; this load has nothing more to say.
    case superseded
}

// MARK: - Watchdog expiry on the ladder

/// What the load-hang and first-frame watchdogs do when they expire (#22, review N1).
nonisolated enum LadderWatchdogPolicy {
    enum Expiry: Equatable, Sendable {
        /// No watchdog: a local file, or a load without a ladder (downloads, markers, clips,
        /// previews), keeps waiting as before.
        case notArmed
        /// Move on to the next rung.
        case nextRung
        /// The last rung hangs too: end its load and show an error instead of waiting forever.
        case giveUp
    }

    /// `rung` -1 is the original; `rungCount` is the number of fallback sources behind it.
    static func expiry(isFileURL: Bool, rung: Int, rungCount: Int) -> Expiry {
        guard !isFileURL, rungCount > 0 else { return .notArmed }
        return rung + 1 < rungCount ? .nextRung : .giveUp
    }

    /// A failure trigger (engine error, playback error, load throw) that arrives on the last rung
    /// after its load came back (#22, review N11). Before the first frame it is clear no picture
    /// is coming, so the engine gives up at once instead of letting the first-frame watchdog run
    /// out. Once a picture was up it is a mid-playback error and keeps the engine's own message;
    /// without a ladder (downloads, markers, clips, previews) nothing changes either.
    static func failureGivesUp(isFileURL: Bool, rung: Int, rungCount: Int, hasFirstFrame: Bool) -> Bool {
        guard !hasFirstFrame else { return false }
        return expiry(isFileURL: isFileURL, rung: rung, rungCount: rungCount) == .giveUp
    }
}

// MARK: - Hardware AV1 without a picture (Apple TV)

/// When AV1 on the Apple TV's hardware decoder counts as "sound without a picture" (AE#1144).
nonisolated enum HardwareAV1Policy {
    /// Seconds of the video that may play without a picture. Playback time, not waiting time: a
    /// slow server or a paused player does not count.
    static let secondsWithoutPicture = 4.0

    /// `decoder` is the engine's label: "VideoToolbox AV1 (HW)" against "dav1d AV1 (SW)".
    static func isHardwareAV1(decoder: String?) -> Bool {
        guard let decoder else { return false }
        return decoder.contains("AV1") && decoder.contains("(HW)")
    }

    /// Adds the step between two looks at the clock. A seek (a jump, or backwards) adds nothing.
    static func played(_ total: Double, from last: Double?, to now: Double) -> Double {
        guard let last, now > last, now - last < 2 else { return total }
        return total + (now - last)
    }

    static func givesUp(played: Double) -> Bool { played >= secondsWithoutPicture }
}

// MARK: - More video than the Apple TV decodes

/// When an original counts as "stutters because the decoder cannot keep up" (8K at 60 frames, AV1
/// and HEVC alike). AVPlayer reports no error and no dropped frames then, it just shows fewer.
nonisolated enum DecoderOverloadPolicy {
    /// What Apple lists for the Apple TV 4K: up to 3840 × 2160 at 60 frames a second. Only a video
    /// above it is watched at all.
    static let listedPixelsPerSecond = 3840.0 * 2160 * 60
    /// Seconds in a row the picture must fall behind.
    static let secondsBehind = 8
    /// Less in the buffer than this and the network may be the reason, not the decoder.
    static let healthyBufferSeconds = 3.0

    /// Whether the player may leave the original by itself: only in "Automatic", and never when
    /// the user picked the stream in the player.
    static func mayLeaveOriginal(mode: PlaybackSourceMode, isPicked: Bool) -> Bool {
        mode == .automatic && !isPicked
    }

    /// 1 % of slack: a 4K file at "60.0001" is not above the limit.
    static func exceedsListed(width: Int, height: Int, fps: Double?) -> Bool {
        guard let fps, fps.isFinite, fps > 0, width > 0, height > 0 else { return false }
        return Double(width) * Double(height) * fps > listedPixelsPerSecond * 1.01
    }

    /// One look a second. An unknown value never counts against the original.
    static func isBehind(shown: Double?, file: Double?, buffer: Double?) -> Bool {
        guard let shown, let file, let buffer, shown > 0, file > 0 else { return false }
        return buffer >= healthyBufferSeconds && shown < file * 0.75
    }
}

/// Before the player leaves an original by itself it asks the server for a few segments of the
/// 1080p stream: a server that cannot convert 8K (no segment at all) or is slower than the video
/// would turn a stuttering picture into none.
nonisolated enum TranscodeSpeedCheck {
    /// The first segment also pays for starting the conversion, so only the ones after it are timed.
    static let timedSegments = 3
    /// The whole check, start-up included.
    static let limitSeconds = 20.0

    struct Segment: Equatable {
        let url: URL
        let seconds: Double
    }

    /// The segments from `position` on, one more than is timed; empty near the end of the video or
    /// when the text is no segment list.
    static func segments(playlist: String, base: URL, from position: Double) -> [Segment] {
        var result: [Segment] = []
        var start = 0.0
        var duration: Double?
        for line in playlist.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("#EXTINF:") {
                duration = Double(line.dropFirst(8).prefix { $0 != "," })
            } else if !line.hasPrefix("#"), let seconds = duration {
                duration = nil
                start += seconds
                guard start > position else { continue }
                guard let url = URL(string: String(line), relativeTo: base)?.absoluteURL else { return [] }
                result.append(Segment(url: url, seconds: seconds))
                if result.count == timedSegments + 1 { return result }
            }
        }
        return []
    }

    /// Whether `seconds` of video came at least as fast as they play.
    static func keepsUp(videoSeconds: Double, took: Double) -> Bool {
        videoSeconds > 0 && took >= 0 && took <= videoSeconds
    }
}

// MARK: - Playback info (Apple TV)

/// Values of the "Playback info" overlay. Unknown stays "–", never a guessed number.
nonisolated enum PlaybackInfoText {
    static let unknown = "–"

    static func size(width: Int, height: Int) -> String {
        width > 0 && height > 0 ? "\(width) × \(height)" : unknown
    }

    /// 60 → "60 fps", 59.94006 → "59.94 fps", 23.976 → "23.976 fps".
    static func frameRate(_ fps: Double?) -> String {
        guard let fps, fps.isFinite, fps > 0 else { return unknown }
        let rounded = (fps * 1000).rounded() / 1000
        return String(format: "%g fps", rounded)
    }

    static func count(_ value: Int?) -> String { value.map(String.init) ?? unknown }

    /// A measured rate wobbles, so one decimal is all it is worth: 47.926 → "47.9 fps". 0 is what
    /// AVPlayer says before it has shown frames, so it counts as unknown.
    static func measuredRate(_ fps: Double?) -> String { oneDecimal(fps, unit: "fps") }

    static func megabits(_ mbps: Double?) -> String { oneDecimal(mbps, unit: "Mbps") }

    /// Unlike the rates, 0 is a real answer here: an empty buffer.
    static func seconds(_ value: Double?) -> String {
        guard let value, value.isFinite, value >= 0 else { return unknown }
        return String(format: "%.1f s", value)
    }

    /// 1/60 s between two refreshes → "60 Hz", 1/59.94 s → "59.94 Hz".
    static func refreshRate(interval: Double?) -> String {
        guard let interval, interval.isFinite, interval > 0 else { return unknown }
        return String(format: "%g Hz", (100 / interval).rounded() / 100)
    }

    private static func oneDecimal(_ value: Double?, unit: String) -> String {
        guard let value, value.isFinite, value > 0 else { return unknown }
        return String(format: "%.1f ", value) + unit
    }
}

// MARK: - Seeks while a load is running

/// A seek that comes in before the engine can take it: a marker tapped while the scene is still
/// loading, or while its load still waits for the head sniff. The newest target wins and is
/// applied once: handed to the load that has not reached the engine yet as its start, otherwise
/// sought to as soon as the engine reports playing / paused. A new host load and a stop drop it.
/// Before this a seek during the head sniff was parked and then wiped by the load it waited for,
/// so the scene started at the top instead of at the marker.
nonisolated struct PendingStartSeek: Equatable, Sendable {
    private(set) var target: Double?

    /// A seek while loading. A later one replaces an earlier one (last marker tapped wins).
    mutating func record(_ seconds: Double) {
        guard seconds.isFinite else { return }
        target = max(0, seconds)
    }

    /// The start a load hands to the engine: a seek that arrived while the load waited wins over
    /// the start it was asked for (resume point, rung switch position). Consumes the seek.
    mutating func takeStart(requested: Double?) -> Double? {
        defer { target = nil }
        return target ?? requested
    }

    /// The seek to run once the engine is ready; nil when none is waiting. Consumes it.
    mutating func takeForReady() -> Double? {
        defer { target = nil }
        return target
    }

    mutating func clear() { target = nil }

    /// Where a seek goes.
    enum Route: Equatable, Sendable {
        /// Parked until the load can take it (as its start, or once ready).
        case holdForLoad
        /// `.ended` is terminal: reload the current source at the target and play.
        case reloadAfterEnd
        /// The progressive transcode has no byte seeking: reload it with `?start=`.
        case reloadTranscode
        /// Straight to the engine.
        case engineSeek
    }

    /// `hostLoadWaiting`: a host load has not reached the engine yet (head sniff). The source the
    /// engine still names then is the previous one, so neither the ended nor the transcode
    /// reload may run on it: the seek waits for the new load and becomes its start.
    static func route(hostLoadWaiting: Bool,
                      didEnd: Bool,
                      isSequentialTranscode: Bool,
                      isLoading: Bool) -> Route {
        if hostLoadWaiting { return .holdForLoad }
        if didEnd { return .reloadAfterEnd }
        if isSequentialTranscode { return .reloadTranscode }
        if isLoading { return .holdForLoad }
        return .engineSeek
    }
}

// MARK: - Resolution label

/// Short quality label of a file ("8K", "4K", "1080p"). Same steps as Stash (its web UI and its
/// resolution filter): the shorter side counts, so a portrait video gets the label of its
/// landscape twin.
nonisolated enum VideoResolutionLabel {
    static func text(width: Int?, height: Int?) -> String? {
        guard let height, height > 0 else { return nil }
        let side = width.flatMap { $0 > 0 ? min($0, height) : nil } ?? height
        switch side {
        case 6144...: return "8K+"
        case 3840...: return "8K"
        case 3584...: return "7K"
        case 3000...: return "6K"
        case 2560...: return "5K"
        case 1920...: return "4K"
        case 1440...: return "1440p"
        case 1080...: return "1080p"
        case 720...: return "720p"
        default: return "\(side)p"
        }
    }
}

// MARK: - Swipe to scrub

/// Swiping sideways on a video (Feeds, scene player) scrubs it. The feed or the page around it
/// moves up and down, so in doubt a slanted swipe belongs to that.
nonisolated enum FeedSwipeScrub {
    /// Most a swipe across the whole width moves, in seconds. The time bar covers long distances.
    static let longestSpan: Double = 150

    static func isSideways(x: Double, y: Double) -> Bool {
        abs(x) > abs(y) * 2
    }

    /// Where a swipe of `distance` points lands. Shorter videos take the whole width end to end.
    /// Stops just short of the end, so overshooting does not loop the video or move on.
    static func target(start: Double, distance: Double, width: Double, duration: Double) -> Double {
        guard width > 0, duration > 0, duration.isFinite else { return max(0, start) }
        let last = duration - min(0.5, duration * 0.05)
        let moved = distance / width * min(duration, longestSpan)
        return min(max(0, start + moved), last)
    }
}
