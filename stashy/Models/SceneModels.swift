//
//  SceneModels.swift
//  stashy
//

import SwiftUI
import Combine

// MARK: - Scenes Models (Simple version for better compatibility)
struct SimpleScenesResponse: Codable {
    let data: SimpleScenesData?
}

struct SimpleScenesData: Codable {
    let scenes: [Scene]
}

// Alternative response structure for older StashDB versions
/// One scene from the studio-code search, with its `code` (not part of `Scene`).
struct SceneCodeSearchHit: Decodable {
    let scene: Scene
    let code: String?

    enum CodingKeys: String, CodingKey { case code }

    init(from decoder: Decoder) throws {
        scene = try Scene(from: decoder)
        code = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(String.self, forKey: .code)
    }
}

struct SceneCodeSearchResponse: Decodable {
    struct DataBox: Decodable { let findScenes: Result? }
    struct Result: Decodable { let scenes: [SceneCodeSearchHit] }
    let data: DataBox?
}

struct AltScenesResponse: Codable {
    let data: AltScenesData?
}

struct AltScenesData: Codable {
    let findScenes: AltFindScenesResult?
}

struct AltFindScenesResult: Codable {
    let count: Int
    let scenes: [Scene]
}

struct ScenesResponse: Codable {
    let data: ScenesData?
}

struct ScenesData: Codable {
    let findScenes: FindScenesResult
}

struct FindScenesResult: Codable {
    let count: Int
    let scenes: [Scene]
}

struct SingleSceneResponse: Codable {
    let data: SingleSceneData?
}

struct SingleSceneData: Codable {
    let findScene: Scene?
}

struct StashID: Codable, Equatable {
    let endpoint: String?
    let stashId: String?

    enum CodingKeys: String, CodingKey {
        case endpoint
        case stashId = "stash_id"
    }
}

/// NSNotification `userInfo` drops nested Swift structs. Keep Scene on the heap.
final class SceneUpdatedPayload {
    let scene: Scene
    init(_ scene: Scene) {
        self.scene = scene
    }
}

struct Scene: Codable, Identifiable, Equatable {
    let id: String
    let title: String?
    /// Stash's "Studio Code" (e.g. `OMG-013`), shown only with `TabManager.sceneShowStudioCode`.
    let code: String?
    let details: String?
    /// Free-text field in Stash — there is no director entity, so it is matched by name.
    let director: String?
    let date: String?
    let duration: Double?
    let studio: SceneStudio?
    let performers: [ScenePerformer]
    let files: [SceneFile]?
    let tags: [Tag]?
    let galleries: [Gallery]?
    let groups: [SceneGroupEntry]?
    let organized: Bool?
    let resumeTime: Double?
    let playCount: Int?
    let playDuration: Double?
    let lastPlayedAt: String?
    let oCounter: Int?
    let rating100: Int?
    let createdAt: String?
    let updatedAt: String?
    let paths: ScenePaths?
    let sceneMarkers: [SceneMarker]?
    let interactive: Bool?
    let stashIds: [StashID]?
    let captions: [VideoCaption]?
    let customFields: [String: StashJSONValue]?
    /// Set when the scene is one part of a longer file (Stasharr).
    let part: ScenePart?
    /// Earliest marker time from `findScenesFeed`'s `feed_marker_seconds` alias (Feeds ›
    /// Scenes start position). Deliberately not `scene_markers`: those would be partial
    /// markers that detail views take for the real list. Decode-only — never encoded, and
    /// copy-constructors drop it (Feeds caches the start per row).
    var earliestMarkerSeconds: Double? = nil

    /// Title, falling back to the file name. Stash leaves `title` empty for anything that was
    /// never tagged, and the file name is then the only label a user recognises.
    /// `nil` only when neither exists, so call sites keep their own placeholder.
    var displayTitle: String? {
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        if let name = Self.fileName(from: files?.first?.path) { return name }
        return Self.fileName(from: paths?.stream)
    }

    /// Last path component without query string — works for local paths and stream URLs alike.
    static func fileName(from path: String?) -> String? {
        guard let path = path?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty else {
            return nil
        }
        let clean = path.components(separatedBy: "?").first ?? path
        let name = URL(fileURLWithPath: clean).lastPathComponent
        return name.isEmpty ? nil : name
    }

    /// True when the scene already has at least one Stash-Box ID.
    var hasStashID: Bool {
        guard let stashIds else { return false }
        return stashIds.contains { id in
            !(id.stashId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
    }

    var hasCaptions: Bool {
        !(captions ?? []).isEmpty
    }

    /// Stash returns `""` rather than `null` for an unset director.
    var normalizedDirector: String? {
        guard let trimmed = director?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }

    /// Spoken language from Stash custom field `language`, accepting codes as well as names
    /// ("de", "de-DE", "yue-CN", "German", "Cantonese"). `nil` when unresolvable.
    var spokenLanguageCode: String? {
        SubtitleTargetLanguage.normalizedSceneLanguageTag(from: customFields?["language"]?.stringValue)
    }

    /// Source for the speech reader: always the original file the engine plays.
    var transcriptionStreamURL: URL? {
        if let path = paths?.stream, let url = URL(string: path) {
            return signedURL(url)
        }
        return originalFileURL
    }
    
    enum CodingKeys: String, CodingKey {
        case id, title, code, details, director, date, duration, studio, performers, files, tags, galleries, groups, organized, rating100, paths, interactive, captions, part
        case resumeTime = "resume_time"
        case playCount = "play_count"
        case playDuration = "play_duration"
        case lastPlayedAt = "last_played_at"
        case oCounter = "o_counter"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case sceneMarkers = "scene_markers"
        case stashIds = "stash_ids"
        case customFields = "custom_fields"
    }

    // Explicit initializer for copy-constructors
    init(id: String, title: String?, details: String?, director: String? = nil, date: String?, duration: Double?, studio: SceneStudio?, performers: [ScenePerformer], files: [SceneFile]?, tags: [Tag]?, galleries: [Gallery]?, groups: [SceneGroupEntry]? = nil, organized: Bool?, resumeTime: Double?, playCount: Int?, oCounter: Int?, rating100: Int?, createdAt: String?, updatedAt: String?, paths: ScenePaths?, sceneMarkers: [SceneMarker]?, interactive: Bool?, stashIds: [StashID]? = nil, captions: [VideoCaption]? = nil, customFields: [String: StashJSONValue]? = nil, playDuration: Double? = nil, lastPlayedAt: String? = nil, code: String? = nil, part: ScenePart? = nil) {
        self.id = id
        self.title = title
        self.code = code
        self.details = details
        self.director = director
        self.date = date
        self.duration = duration
        self.studio = studio
        self.performers = performers
        self.files = files
        self.tags = tags
        self.galleries = galleries
        self.groups = groups
        self.organized = organized
        self.resumeTime = resumeTime
        self.playCount = playCount
        self.playDuration = playDuration
        self.lastPlayedAt = lastPlayedAt
        self.oCounter = oCounter
        self.rating100 = rating100
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.paths = paths
        self.sceneMarkers = sceneMarkers
        self.interactive = interactive
        self.stashIds = stashIds
        self.captions = captions
        self.customFields = customFields
        self.part = part
    }

    // Decodable init
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        code = try container.decodeIfPresent(String.self, forKey: .code)
        details = try container.decodeIfPresent(String.self, forKey: .details)
        director = try container.decodeIfPresent(String.self, forKey: .director)
        date = try container.decodeIfPresent(String.self, forKey: .date)
        duration = try container.decodeIfPresent(Double.self, forKey: .duration)
        studio = try container.decodeIfPresent(SceneStudio.self, forKey: .studio)
        performers = try container.decode([ScenePerformer].self, forKey: .performers)
        files = try container.decodeIfPresent([SceneFile].self, forKey: .files)
        tags = try container.decodeIfPresent([Tag].self, forKey: .tags)
        galleries = try container.decodeIfPresent([Gallery].self, forKey: .galleries)
        groups = try container.decodeIfPresent([SceneGroupEntry].self, forKey: .groups)
        organized = try container.decodeIfPresent(Bool.self, forKey: .organized)
        resumeTime = try container.decodeIfPresent(Double.self, forKey: .resumeTime)
        playCount = try container.decodeIfPresent(Int.self, forKey: .playCount)
        playDuration = try container.decodeIfPresent(Double.self, forKey: .playDuration)
        lastPlayedAt = try container.decodeIfPresent(String.self, forKey: .lastPlayedAt)
        oCounter = try container.decodeIfPresent(Int.self, forKey: .oCounter)
        rating100 = try container.decodeIfPresent(Int.self, forKey: .rating100)
        createdAt = try container.decodeIfPresent(String.self, forKey: .createdAt)
        updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt)
        paths = try container.decodeIfPresent(ScenePaths.self, forKey: .paths)
        sceneMarkers = try container.decodeIfPresent([SceneMarker].self, forKey: .sceneMarkers)
        interactive = try container.decodeIfPresent(Bool.self, forKey: .interactive)
        stashIds = try container.decodeIfPresent([StashID].self, forKey: .stashIds)
        captions = try container.decodeIfPresent([VideoCaption].self, forKey: .captions)
        customFields = try container.decodeIfPresent([String: StashJSONValue].self, forKey: .customFields)
        part = (try? container.decodeIfPresent(ScenePart.self, forKey: .part))?.validated

        // `feed_marker_seconds: scene_markers { seconds }` — tolerant, it is only a start hint.
        if let extra = try? decoder.container(keyedBy: FeedCodingKeys.self),
           let entries = try? extra.decodeIfPresent([FeedMarkerSeconds].self, forKey: .feedMarkerSeconds) {
            let seconds = entries.map(\.seconds).filter { $0.isFinite && $0 >= 0 }
            earliestMarkerSeconds = seconds.min()
            FeedsMarkerTimes.set(seconds, for: id)
        }
    }

    private enum FeedCodingKeys: String, CodingKey {
        case feedMarkerSeconds = "feed_marker_seconds"
    }

    private struct FeedMarkerSeconds: Decodable {
        let seconds: Double
    }

    // Compat for older views
    struct SceneTag: Codable, Identifiable {
        let id: String
        let name: String
    }
    
    // Computed property to determine if the scene is portrait
    var isPortrait: Bool {
        guard let firstFile = files?.first else { return false }
        if let width = firstFile.width, let height = firstFile.height {
            return height > width
        }
        return false
    }

    // Computed property to determine if scene is truly interactive (has funscript)
    var hasInteractive: Bool {
        return paths?.funscript != nil
    }

    // Total duration from files if not at top level
    var sceneDuration: Double? {
        if let d = duration, d > 0 { return d }
        // Fallback to max duration of files
        let fileDuration = files?.compactMap { $0.duration }.max() ?? 0
        return fileDuration > 0 ? fileDuration : nil
    }
    
    // Computed property for thumbnail URL
    var thumbnailURL: URL? {
        // 0. Check local first — but only for downloaded scenes. A `fileExists`
        //    per card per body evaluation is a disk stat on the main thread while
        //    scrolling; the download index answers the same question from memory.
        #if !os(tvOS)
        if let localURL = DownloadManager.downloadedSceneIDs.thumbnailURL(sceneID: id) {
            return localURL
        }
        #endif

        // Helper to sign the URL with apikey
        func signed(_ url: URL?) -> URL? {
            guard let url = url else { return nil }
            guard let config = ServerConfigManager.shared.activeConfig, let key = config.secureApiKey, !key.isEmpty else { return url }
            if url.query?.lowercased().contains("apikey=") == true { return url }
            var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            var items = comps?.queryItems ?? []
            items.append(URLQueryItem(name: "apikey", value: key.trimmingCharacters(in: .whitespacesAndNewlines)))
            comps?.queryItems = items
            return comps?.url ?? url
        }

        // Use path from API if available
        if let screenshotPath = paths?.screenshot {
            var path = screenshotPath
            let separator = path.contains("?") ? "&" : "?"
            path = "\(path)\(separator)width=640"
            
            // Add timestamp for cache busting
            if let updated = updatedAt {
                path = "\(path)&t=\(updated.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? updated)"
            }

            if let url = URL(string: path) {
                 return signed(url)
            }
        }
        
        // Fallback to manual construction
        guard let config = ServerConfigManager.shared.loadConfig() else { return nil }
        var manualPath = "\(config.baseURL)/scene/\(id)/screenshot?width=640"
        if let updated = updatedAt {
            manualPath = "\(manualPath)&t=\(updated.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? updated)"
        }
        return signed(URL(string: manualPath))
    }

    var heatmapURL: URL? {
        guard let path = paths?.interactive_heatmap, let url = URL(string: path) else { return nil }
        guard let config = ServerConfigManager.shared.activeConfig, let key = config.secureApiKey, !key.isEmpty else { return url }
        var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        var items = comps?.queryItems ?? []
        items.append(URLQueryItem(name: "apikey", value: key.trimmingCharacters(in: .whitespacesAndNewlines)))
        comps?.queryItems = items
        return comps?.url ?? url
    }

    var hasFunscript: Bool {
        guard let f = paths?.funscript else { return false }
        return !f.isEmpty && f != "null"
    }

    var funscriptURL: URL? {
        guard let path = paths?.funscript, let url = URL(string: path) else { return nil }
        return signedURL(url) // Stash 0.32+ already puts its key in this path.
    }

    /// Download source: always the signed original file (`paths.stream`).
    /// No MP4-transcode preference and no "incompatible format" bail-out — the local player
    /// plays whatever the server stores, so the download keeps the original container.
    var downloadURL: URL? {
        if let streamPath = paths?.stream, let url = URL(string: streamPath) {
            return signedURL(url)
        }
        if let config = ServerConfigManager.shared.loadConfig(),
           let url = URL(string: "\(config.baseURL)/scene/\(id)/stream") {
            return signedURL(url)
        }
        AppLog.error("⚠️ Download: no stream path for scene \(id)")
        return nil
    }

    /// File extension for a local copy of the original: the file's own format when Stash
    /// reports one, else the extension of `paths.stream`, else `mp4`.
    var downloadFileExtension: String {
        if let fmt = files?.first?.format?.lowercased() {
            let sanitized = String(fmt.filter { $0.isLetter || $0.isNumber }.prefix(5))
            if !sanitized.isEmpty { return sanitized }
        }
        if let streamPath = paths?.stream {
            let clean = streamPath.components(separatedBy: "?").first ?? streamPath
            let ext = (clean as NSString).pathExtension.lowercased()
            let sanitized = String(ext.filter { $0.isLetter || $0.isNumber }.prefix(5))
            if !sanitized.isEmpty { return sanitized }
        }
        return "mp4"
    }

    // Computed property for preview URL (video preview)
    var previewURL: URL? {
        // Helper to sign the URL with apikey
        func signed(_ url: URL?) -> URL? {
            guard let url = url else { return nil }
            guard let config = ServerConfigManager.shared.activeConfig, let key = config.secureApiKey, !key.isEmpty else { return url }
            if url.query?.lowercased().contains("apikey=") == true { return url }
            var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            var items = comps?.queryItems ?? []
            items.append(URLQueryItem(name: "apikey", value: key.trimmingCharacters(in: .whitespacesAndNewlines)))
            comps?.queryItems = items
            return comps?.url ?? url
        }

        // Use path from API if available
        if let previewPath = paths?.preview, let url = URL(string: previewPath) {
             return signed(url)
        }
        
        // Fallback to manual construction
        guard let config = ServerConfigManager.shared.loadConfig() else { return nil }
        return signed(URL(string: "\(config.baseURL)/scene/\(id)/preview"))
    }
    
    /// Creates a copy with updated resume time
    func withResumeTime(_ newResumeTime: Double) -> Scene {
        return Scene(
            id: id, title: title, details: details, director: director, date: date, duration: duration,
            studio: studio, performers: performers, files: files, tags: tags,
            galleries: galleries, groups: groups, organized: organized,
            resumeTime: newResumeTime, playCount: playCount, oCounter: oCounter,
            rating100: rating100, createdAt: createdAt, updatedAt: updatedAt,
            paths: paths, sceneMarkers: sceneMarkers, interactive: interactive, stashIds: stashIds, captions: captions, customFields: customFields,
            playDuration: playDuration, lastPlayedAt: lastPlayedAt, code: code, part: part
        )
    }

    /// Creates a copy with a new marker list
    func withSceneMarkers(_ newMarkers: [SceneMarker]?) -> Scene {
        return Scene(
            id: id, title: title, details: details, director: director, date: date, duration: duration,
            studio: studio, performers: performers, files: files, tags: tags,
            galleries: galleries, groups: groups, organized: organized,
            resumeTime: resumeTime, playCount: playCount, oCounter: oCounter,
            rating100: rating100, createdAt: createdAt, updatedAt: updatedAt,
            paths: paths, sceneMarkers: newMarkers, interactive: interactive, stashIds: stashIds, captions: captions, customFields: customFields,
            playDuration: playDuration, lastPlayedAt: lastPlayedAt, code: code, part: part
        )
    }

    /// Creates a copy with a new performer list
    func withPerformers(_ newPerformers: [ScenePerformer]) -> Scene {
        return Scene(
            id: id, title: title, details: details, director: director, date: date, duration: duration,
            studio: studio, performers: newPerformers, files: files, tags: tags,
            galleries: galleries, groups: groups, organized: organized,
            resumeTime: resumeTime, playCount: playCount, oCounter: oCounter,
            rating100: rating100, createdAt: createdAt, updatedAt: updatedAt,
            paths: paths, sceneMarkers: sceneMarkers, interactive: interactive, stashIds: stashIds, captions: captions, customFields: customFields,
            playDuration: playDuration, lastPlayedAt: lastPlayedAt, code: code, part: part
        )
    }

    /// Creates a copy with a new tag list
    func withTags(_ newTags: [Tag]) -> Scene {
        return Scene(
            id: id, title: title, details: details, director: director, date: date, duration: duration,
            studio: studio, performers: performers, files: files, tags: newTags,
            galleries: galleries, groups: groups, organized: organized,
            resumeTime: resumeTime, playCount: playCount, oCounter: oCounter,
            rating100: rating100, createdAt: createdAt, updatedAt: updatedAt,
            paths: paths, sceneMarkers: sceneMarkers, interactive: interactive, stashIds: stashIds, captions: captions, customFields: customFields,
            playDuration: playDuration, lastPlayedAt: lastPlayedAt, code: code, part: part
        )
    }

    /// Creates a copy with updated rating
    func withRating(_ newRating: Int?) -> Scene {
        return Scene(
            id: id, title: title, details: details, director: director, date: date, duration: duration,
            studio: studio, performers: performers, files: files, tags: tags,
            galleries: galleries, groups: groups, organized: organized,
            resumeTime: resumeTime, playCount: playCount, oCounter: oCounter,
            rating100: newRating, createdAt: createdAt, updatedAt: updatedAt,
            paths: paths, sceneMarkers: sceneMarkers, interactive: interactive, stashIds: stashIds, captions: captions, customFields: customFields,
            playDuration: playDuration, lastPlayedAt: lastPlayedAt, code: code, part: part
        )
    }

    /// Creates a copy with updated play count
    func withPlayCount(_ newPlayCount: Int?) -> Scene {
        return Scene(
            id: id, title: title, details: details, director: director, date: date, duration: duration,
            studio: studio, performers: performers, files: files, tags: tags,
            galleries: galleries, groups: groups, organized: organized,
            resumeTime: resumeTime, playCount: newPlayCount, oCounter: oCounter,
            rating100: rating100, createdAt: createdAt, updatedAt: updatedAt,
            paths: paths, sceneMarkers: sceneMarkers, interactive: interactive, stashIds: stashIds, captions: captions, customFields: customFields,
            playDuration: playDuration, lastPlayedAt: lastPlayedAt, code: code, part: part
        )
    }

    /// Creates a copy with updated o count
    func withOCounter(_ newOCounter: Int?) -> Scene {
        return Scene(
            id: id, title: title, details: details, director: director, date: date, duration: duration,
            studio: studio, performers: performers, files: files, tags: tags,
            galleries: galleries, groups: groups, organized: organized,
            resumeTime: resumeTime, playCount: playCount, oCounter: newOCounter,
            rating100: rating100, createdAt: createdAt, updatedAt: updatedAt,
            paths: paths, sceneMarkers: sceneMarkers, interactive: interactive, stashIds: stashIds, captions: captions, customFields: customFields,
            playDuration: playDuration, lastPlayedAt: lastPlayedAt, code: code, part: part
        )
    }

    /// Copies list-visible metadata from a Scene Detail edit onto this list stub.
    /// Card badges (studio, release date, duration, performer count) prefer the
    /// incoming scene when present and never get wiped by empty notification payloads.
    func mergingListMetadata(from other: Scene) -> Scene {
        let mergedFiles: [SceneFile]? = {
            if let incoming = other.files, incoming.contains(where: { ($0.duration ?? 0) > 0 }) {
                return incoming
            }
            if let existing = files, existing.contains(where: { ($0.duration ?? 0) > 0 }) {
                return existing
            }
            return other.files ?? files
        }()
        let mergedDuration = other.duration
            ?? duration
            ?? mergedFiles?.compactMap(\.duration).max()
        let mergedDate: String? = {
            if let incoming = other.date, !incoming.isEmpty { return incoming }
            return date
        }()
        let mergedStudio = other.studio ?? studio
        let mergedPerformers = other.performers.isEmpty ? performers : other.performers

        return Scene(
            id: id,
            title: other.title ?? title,
            details: other.details ?? details,
            director: other.director ?? director,
            date: mergedDate,
            duration: mergedDuration,
            studio: mergedStudio,
            performers: mergedPerformers,
            files: mergedFiles,
            tags: other.tags ?? tags,
            galleries: other.galleries ?? galleries,
            groups: other.groups ?? groups,
            organized: other.organized ?? organized,
            resumeTime: resumeTime,
            playCount: playCount,
            oCounter: oCounter,
            rating100: other.rating100 ?? rating100,
            createdAt: createdAt,
            updatedAt: Self.newerUpdatedAt(other.updatedAt, updatedAt),
            paths: paths,
            sceneMarkers: sceneMarkers,
            interactive: interactive,
            stashIds: other.stashIds ?? stashIds,
            captions: captions,
            customFields: customFields,
            playDuration: playDuration,
            lastPlayedAt: lastPlayedAt,
            code: other.code ?? code,
            part: other.part ?? part
        )
    }

    /// Broadcasts title / details / studio / date / files / performers / tags / rating
    /// so catalog lists merge the edit when popping Scene Detail.
    func postListMetadataUpdated() {
        NotificationCenter.default.post(
            name: NSNotification.Name("SceneUpdated"),
            object: nil,
            userInfo: ["payload": SceneUpdatedPayload(self)]
        )
    }

    static func fromListMetadataNotification(_ notification: Notification) -> Scene? {
        if let payload = notification.userInfo?["payload"] as? SceneUpdatedPayload {
            return payload.scene
        }
        return notification.userInfo?["scene"] as? Scene
    }

    /// Cover cache-bust timestamps must never go backwards during a metadata merge.
    static func newerUpdatedAt(_ a: String?, _ b: String?) -> String? {
        switch (a, b) {
        case let (a?, b?):
            if let da = parseUpdatedAt(a), let db = parseUpdatedAt(b) {
                return da >= db ? a : b
            }
            return a > b ? a : b
        case let (a?, nil):
            return a
        case let (nil, b?):
            return b
        default:
            return nil
        }
    }

    private static func parseUpdatedAt(_ raw: String) -> Date? {
        if let millis = Int64(raw), (12...14).contains(raw.count) {
            return Date(timeIntervalSince1970: TimeInterval(millis) / 1000)
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: raw) { return date }
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: raw) { return date }
        return nil
    }

    /// Creates a copy with updated `updatedAt` (cache-busts screenshot / cover URLs).
    func withUpdatedAt(_ newUpdatedAt: String?) -> Scene {
        return Scene(
            id: id, title: title, details: details, director: director, date: date, duration: duration,
            studio: studio, performers: performers, files: files, tags: tags,
            galleries: galleries, groups: groups, organized: organized,
            resumeTime: resumeTime, playCount: playCount, oCounter: oCounter,
            rating100: rating100, createdAt: createdAt, updatedAt: newUpdatedAt,
            paths: paths, sceneMarkers: sceneMarkers, interactive: interactive, stashIds: stashIds, captions: captions, customFields: customFields,
            playDuration: playDuration, lastPlayedAt: lastPlayedAt, code: code, part: part
        )
    }

    /// Creates a copy with updated custom fields (e.g. spoken `language`).
    func withCustomFields(_ newFields: [String: StashJSONValue]?) -> Scene {
        return Scene(
            id: id, title: title, details: details, director: director, date: date, duration: duration,
            studio: studio, performers: performers, files: files, tags: tags,
            galleries: galleries, groups: groups, organized: organized,
            resumeTime: resumeTime, playCount: playCount, oCounter: oCounter,
            rating100: rating100, createdAt: createdAt, updatedAt: updatedAt,
            paths: paths, sceneMarkers: sceneMarkers, interactive: interactive, stashIds: stashIds, captions: captions, customFields: newFields,
            playDuration: playDuration, lastPlayedAt: lastPlayedAt, code: code, part: part
        )
    }

    /// Studio code, trimmed; `nil` when empty.
    var studioCode: String? {
        guard let trimmed = code?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    /// Creates a copy with a new studio code (`""` clears it).
    func withCode(_ newCode: String?) -> Scene {
        Scene(
            id: id, title: title, details: details, director: director, date: date, duration: duration,
            studio: studio, performers: performers, files: files, tags: tags,
            galleries: galleries, groups: groups, organized: organized,
            resumeTime: resumeTime, playCount: playCount, oCounter: oCounter,
            rating100: rating100, createdAt: createdAt, updatedAt: updatedAt,
            paths: paths, sceneMarkers: sceneMarkers, interactive: interactive, stashIds: stashIds, captions: captions, customFields: customFields,
            playDuration: playDuration, lastPlayedAt: lastPlayedAt, code: newCode
        )
    }

    func withSpokenLanguage(_ code: String?) -> Scene {
        var fields = customFields ?? [:]
        if let code, !code.isEmpty {
            fields["language"] = .string(code)
        } else {
            fields.removeValue(forKey: "language")
        }
        return withCustomFields(fields.isEmpty ? nil : fields)
    }
    
}

struct VideoCaption: Codable, Equatable, Hashable, Identifiable {
    let languageCode: String
    let captionType: String

    var id: String { "\(languageCode).\(captionType)" }

    enum CodingKeys: String, CodingKey {
        case languageCode = "language_code"
        case captionType = "caption_type"
    }
}

struct ScenePaths: Codable, Equatable {
    let screenshot: String?
    let preview: String?
    let stream: String?
    let webp: String?
    let vtt: String?
    let sprite: String?
    let funscript: String?
    let interactive_heatmap: String?
    let caption: String?
}

struct SceneFile: Codable, Identifiable, Equatable {
    let id: String
    let path: String?
    let format: String?
    let width: Int?
    let height: Int?
    let duration: Double?
    let videoCodec: String?
    let audioCodec: String?
    let bitRate: Int?
    let frameRate: Double?
    
    enum CodingKeys: String, CodingKey {
        case id, path, format, width, height, duration
        case videoCodec = "video_codec"
        case audioCodec = "audio_codec"
        case bitRate = "bit_rate"
        case frameRate = "frame_rate"
    }
}

struct SceneStudio: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let updatedAt: String?
    /// Stash liefert für Studios ohne eigenes Bild einen generischen Platzhalter
    /// (`…&default=true`); daran erkennen Karten, ob es ein Logo zu zeigen gibt.
    var imagePath: String? = nil

    enum CodingKeys: String, CodingKey {
        case id, name
        case updatedAt = "updated_at"
        case imagePath = "image_path"
    }

    var hasCustomImage: Bool {
        guard let imagePath, !imagePath.isEmpty else { return false }
        return !imagePath.contains("default=true")
    }

    var thumbnailURL: URL? {
        guard let config = ServerConfigManager.shared.loadConfig() else { return nil }
        var thumbnailURLString = "\(config.baseURL)/studio/\(id)/image"
        if let updated = updatedAt {
            thumbnailURLString = "\(thumbnailURLString)?t=\(updated.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? updated)"
        }
        return signedURL(URL(string: thumbnailURLString))
    }
}

struct ScenePerformer: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let birthdate: String?
    let sceneCount: Int?
    let galleryCount: Int?
    let oCounter: Int?
    let updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case id, name, birthdate
        case sceneCount = "scene_count"
        case galleryCount = "gallery_count"
        case oCounter = "o_counter"
        case updatedAt = "updated_at"
    }

    var thumbnailURL: URL? {
        guard let config = ServerConfigManager.shared.loadConfig() else { return nil }
        var thumbnailURLString = "\(config.baseURL)/performer/\(id)/image"
        if let updated = updatedAt {
            thumbnailURLString = "\(thumbnailURLString)?t=\(updated.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? updated)"
        }
        return signedURL(URL(string: imageURLWithWidth(thumbnailURLString, performerImageWidth)))
    }

    func toGalleryPerformer() -> GalleryPerformer {
        GalleryPerformer(id: id, name: name, image_path: nil, birthdate: birthdate, updated_at: updatedAt)
    }
}

// MARK: - Scene Group Entry
struct SceneGroupEntry: Codable, Identifiable, Equatable {
    let group: SceneGroupInfo
    let sceneIndex: Int?

    var id: String { group.id }

    enum CodingKeys: String, CodingKey {
        case group
        case sceneIndex = "scene_index"
    }
}

struct SceneGroupInfo: Codable, Equatable {
    let id: String
    let name: String
    let updatedAt: String?
    let frontImagePath: String?

    enum CodingKeys: String, CodingKey {
        case id, name
        case updatedAt = "updated_at"
        case frontImagePath = "front_image_path"
    }

    var thumbnailURL: URL? {
        guard let path = frontImagePath else { return nil }
        var urlString = path
        let separator = urlString.contains("?") ? "&" : "?"
        urlString += "\(separator)width=320"
        if let updated = updatedAt {
            urlString += "&t=\(updated.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? updated)"
        }
        if urlString.starts(with: "http"), let url = URL(string: urlString) {
            return signedURL(url)
        }
        guard let config = ServerConfigManager.shared.loadConfig(),
              let url = URL(string: config.baseURL + urlString) else { return nil }
        return signedURL(url)
    }

    func toStashGroup() -> StashGroup {
        StashGroup(id: id, name: name, synopsis: nil, date: nil, scene_count: nil, gallery_count: nil, rating100: nil, updatedAt: updatedAt, front_image_path: frontImagePath, back_image_path: nil, studio: nil)
    }
}
