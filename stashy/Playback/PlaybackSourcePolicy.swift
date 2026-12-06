//
//  PlaybackSourcePolicy.swift
//  stashy
//
//  Which source a scene starts on: the original file or Stash's HLS transcode (#22).
//  Pure logic only (Foundation, no app types), so it can be tested outside the app target:
//  the container sniff over the head of a file, the Settings › Playback source mode and the
//  ladder plan built from both. The network read lives in `Scene+AetherPlayback.swift`.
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
    /// Too few bytes to tell.
    case unknown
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
                let end = header.size.map { offset + $0 } ?? bytes.count
                if containsChild("mvex", bytes, from: bodyStart, to: min(end, bytes.count)) {
                    return .fragmented
                }
                if let size = header.size, offset + size <= bytes.count {
                    // The whole `moov` is here and has no `mvex`: sample tables, not fragments.
                    return .progressive
                }
                // A `moov` that runs past the head: a fragmented file's `moov` describes no
                // samples and is a few KB, so one this large carries sample tables.
                if bytes.count >= headByteCount / 2 { return .progressive }
                return .unknown
            default:
                break
            }

            guard let size = header.size else { return .unknown }  // box runs to the end of file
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
        var cursor = start
        while cursor + 8 <= end {
            guard let child = boxHeader(bytes, at: cursor) else { return false }
            if child.type == type { return true }
            guard let size = child.size else { return false }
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

// MARK: - Ladder plan

nonisolated enum PlaybackSourcePlan {
    /// Stash's transcode endpoints in ladder order: HLS (`stream.m3u8`, seekable, segments
    /// transcoded on demand) first, then the progressive transcode (`stream.mp4`, which seeks
    /// with `?start=`). Never a `resolution`: the server's own streaming default applies.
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
    static func needsContainerSniff(mode: PlaybackSourceMode) -> Bool {
        mode == .automatic
    }

    /// The rung a scene starts on: -1 is the original, 0… an index into `fallbackSources`.
    /// HLS is chosen only when the ladder has an HLS rung; without a ladder (local downloads,
    /// markers, previews) the original always plays.
    static func startRung(mode: PlaybackSourceMode,
                          layout: MP4ContainerLayout?,
                          fallbackSources: [URL]) -> Int {
        guard let hlsIndex = fallbackSources.firstIndex(where: isHLS) else { return -1 }
        switch mode {
        case .direct:
            return -1
        case .hls:
            return hlsIndex
        case .automatic:
            return layout == .fragmented ? hlsIndex : -1
        }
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
