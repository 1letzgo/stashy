//
//  MarkerModels.swift
//  stashy
//

import Foundation

struct MarkersResponse: Codable {
    let data: MarkersData?
}

struct MarkersData: Codable {
    let findSceneMarkers: FindMarkersResult
}

struct FindMarkersResult: Codable {
    let count: Int
    let scene_markers: [SceneMarker]?
}

struct MarkerScene: Codable, Identifiable, Equatable {
    let id: String
    let title: String?
    let date: String?
    let files: [SceneFile]?
    let performers: [ScenePerformer]?
    let rating100: Int?
    let playCount: Int?
    let oCounter: Int?
    let interactive: Bool?
    let paths: ScenePaths?
    /// See `Scene.part`; the marker's times count from the part's start.
    var part: ScenePart? = nil

    enum CodingKeys: String, CodingKey {
        case id, title, date, files, performers, rating100, interactive, paths, part
        case playCount = "play_count"
        case oCounter = "o_counter"
    }

    func withRating(_ rating: Int?) -> MarkerScene {
        MarkerScene(id: id, title: title, date: date, files: files, performers: performers, rating100: rating, playCount: playCount, oCounter: oCounter, interactive: interactive, paths: paths, part: part)
    }
    func withOCounter(_ count: Int?) -> MarkerScene {
        MarkerScene(id: id, title: title, date: date, files: files, performers: performers, rating100: rating100, playCount: playCount, oCounter: count, interactive: interactive, paths: paths, part: part)
    }
    func withPlayCount(_ count: Int?) -> MarkerScene {
        MarkerScene(id: id, title: title, date: date, files: files, performers: performers, rating100: rating100, playCount: count, oCounter: oCounter, interactive: interactive, paths: paths, part: part)
    }
    func withPerformers(_ newPerformers: [ScenePerformer]?) -> MarkerScene {
        MarkerScene(id: id, title: title, date: date, files: files, performers: newPerformers, rating100: rating100, playCount: playCount, oCounter: oCounter, interactive: interactive, paths: paths, part: part)
    }

    func toScene() -> Scene {
        Scene(
            id: id,
            title: title,
            details: nil,
            date: date,
            duration: files?.first?.duration,
            studio: nil,
            performers: performers ?? [],
            files: files,
            tags: nil,
            galleries: nil,
            organized: nil,
            resumeTime: nil,
            playCount: playCount,
            oCounter: oCounter,
            rating100: rating100,
            createdAt: nil,
            updatedAt: nil,
            paths: paths,
            sceneMarkers: nil,
            interactive: interactive,
            part: part
        )
    }

    // Computed property to determine if scene is truly interactive (has funscript)
    var hasInteractive: Bool {
        return paths?.funscript != nil
    }

    var thumbnailURL: URL? {
        // 0. Check local first — but only for downloaded scenes. A `fileExists`
        //    per card per body evaluation is a disk stat on the main thread while
        //    scrolling; the download index answers the same question from memory.
        #if !os(tvOS)
        if let localURL = DownloadManager.downloadedSceneIDs.thumbnailURL(sceneID: id) {
            return localURL
        }
        #endif
        
        guard let config = ServerConfigManager.shared.loadConfig() else { return nil }
        return signedURL(URL(string: imageURLWithWidth("\(config.baseURL)/scene/\(id)/screenshot", 640)))
    }
}

/// Width hint for card images. Stash ignores it for most images, but `ImageLoader` shrinks
/// what it downloads to twice this width before caching (`ImageCache.downsampledForCache`),
/// so a 4K original is never kept or decoded at full size. Full-screen viewers use URLs
/// without it and keep the original.

extension Notification.Name {
    /// A marker got a new start or end; `object` is the `SceneMarkerTimesChange`.
    static let sceneMarkerUpdated = Notification.Name("SceneMarkerUpdated")
}

nonisolated struct SceneMarkerTimesChange: Sendable {
    let markerId: String
    let seconds: Double
    let endSeconds: Double?

    /// The list with the new times, or nil when the marker is not in it.
    @MainActor func applied(to markers: [SceneMarker]) -> [SceneMarker]? {
        guard let index = markers.firstIndex(where: { $0.id == markerId }) else { return nil }
        var updated = markers
        updated[index] = markers[index].withTimes(seconds: seconds, endSeconds: endSeconds)
        return updated
    }
}

extension SceneMarkerTimesChange {
    init?(_ note: Notification) {
        guard let change = note.object as? SceneMarkerTimesChange else { return nil }
        self = change
    }
}

/// Where the new picture of a marker with a new start comes from.
nonisolated enum MarkerPictureOrigin: Sendable {
    /// The app stored its own frame.
    case ownFrame
    /// The server has generated it.
    case server
}

struct SceneMarker: Codable, Identifiable, Equatable {
    let id: String
    let title: String?
    let seconds: Double
    let endSeconds: Double?
    let primaryTag: Tag?
    let tags: [Tag]?
    let screenshot: String?
    let preview: String?
    let stream: String?
    let playCount: Int?
    let scene: MarkerScene?

    enum CodingKeys: String, CodingKey {
        case id, title, seconds, tags, screenshot, preview, stream, scene
        case endSeconds = "end_seconds"
        case primaryTag = "primary_tag"
        case playCount = "play_count"
    }

    func withScene(_ newScene: MarkerScene?) -> SceneMarker {
        SceneMarker(id: id, title: title, seconds: seconds, endSeconds: endSeconds, primaryTag: primaryTag, tags: tags, screenshot: screenshot, preview: preview, stream: stream, playCount: playCount, scene: newScene)
    }

    func withTags(_ newTags: [Tag]) -> SceneMarker {
        SceneMarker(id: id, title: title, seconds: seconds, endSeconds: endSeconds, primaryTag: primaryTag, tags: newTags, screenshot: screenshot, preview: preview, stream: stream, playCount: playCount, scene: scene)
    }

    func withTimes(seconds newSeconds: Double, endSeconds newEnd: Double?) -> SceneMarker {
        SceneMarker(id: id, title: title, seconds: newSeconds, endSeconds: newEnd, primaryTag: primaryTag, tags: tags, screenshot: screenshot, preview: preview, stream: stream, playCount: playCount, scene: scene)
    }

    func withPlayCount(_ newCount: Int?) -> SceneMarker {
        SceneMarker(id: id, title: title, seconds: seconds, endSeconds: endSeconds, primaryTag: primaryTag, tags: tags, screenshot: screenshot, preview: preview, stream: stream, playCount: newCount, scene: scene)
    }
    
    // Computed property for thumbnail URL
    var thumbnailURL: URL? {
        // 0. Check local first
        #if !os(tvOS)
        if let sceneId = scene?.id,
           let localURL = DownloadManager.downloadedSceneIDs.thumbnailURL(sceneID: sceneId) {
            return localURL
        }
        #endif

        // Use path from API if available
        if let screenshotPath = screenshot, URL(string: screenshotPath) != nil {
             if screenshotPath.hasPrefix("http") {
                 return signedURL(URL(string: imageURLWithWidth(screenshotPath, 640)))
             } else if let config = ServerConfigManager.shared.loadConfig() {
                 let path = screenshotPath.hasPrefix("/") ? String(screenshotPath.dropFirst()) : screenshotPath
                 return signedURL(URL(string: imageURLWithWidth("\(config.baseURL)/\(path)", 640)))
             }
        }
        
        // Fallback to manual construction
        guard let config = ServerConfigManager.shared.loadConfig() else { return nil }
        return signedURL(URL(string: imageURLWithWidth("\(config.baseURL)/scenemarker/\(id)/screenshot", 640)))
    }
    
    /// Server-generated marker clip. Markers are their own file, never a transcode of the
    /// scene, so this is unrelated to the scene's playback source. Up to 0.31 it stopped at
    /// 20 s; from 0.32 it runs to the marker's end, so it can be long.
    var videoURL: URL? {
        let potentialURL: URL?
        if let streamPath = stream, let url = URL(string: streamPath) {
            potentialURL = url
        } else if let config = ServerConfigManager.shared.loadConfig() {
            potentialURL = URL(string: "\(config.baseURL)/scenemarker/\(id)/stream")
        } else {
            potentialURL = nil
        }
        return signedURL(potentialURL)
    }
    
    // Computed property for preview URL
    var previewURL: URL? {
        if let previewPath = preview, let url = URL(string: previewPath) {
             return signedURL(url)
        }
        guard let config = ServerConfigManager.shared.loadConfig() else { return nil }
        return signedURL(URL(string: "\(config.baseURL)/scenemarker/\(id)/preview"))
    }
}
