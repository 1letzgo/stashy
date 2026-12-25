#if !os(tvOS)
//
//  ReelsModels.swift
//  stashy
//

import SwiftUI
import AVFoundation
import Combine
import AetherEngine

extension ReelsViewBody {
    enum ReelsMode: String, CaseIterable {
        case scenes = "Scenes"
        case markers = "Markers"
        case clips = "Clips"
        case previews = "Previews"
        case pics = "Pics"
        
        var icon: String {
            switch self {
            case .scenes: return "film"
            case .markers: return "bookmark.fill"
            case .clips: return "photo.on.rectangle.angled"
            case .previews: return "play.rectangle.on.rectangle.fill"
            case .pics: return "camera.fill"
            }
        }
        
        var toModeType: ReelsModeType {
            switch self {
            case .scenes: return .scenes
            case .markers: return .markers
            case .clips: return .clips
            case .previews: return .previews
            case .pics: return .pics
            }
        }
        
        init(from type: ReelsModeType) {
            switch type {
            case .scenes: self = .scenes
            case .markers: self = .markers
            case .clips: self = .clips
            case .previews: self = .previews
            case .pics: self = .pics
            // Verticals is the Scenes feed with its own (portrait) filter; see `reelsVerticals`.
            case .verticals: self = .scenes
            }
        }
    }

    enum ReelItemData: Identifiable {
        case scene(Scene)
        case marker(SceneMarker)
        case clip(StashImage)
        case preview(Scene)
        
        var id: String {
            switch self {
            case .scene(let s): return "scene-\(s.id)"
            case .marker(let m): return "marker-\(m.id)"
            case .clip(let c): return "clip-\(c.id)"
            case .preview(let s): return "preview-\(s.id)"
            }
        }

        var title: String? {
            func nonEmpty(_ s: String?) -> String? {
                guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
                return t
            }
            func fileNameFromPath(_ path: String?) -> String? {
                guard let p = nonEmpty(path) else { return nil }
                let clean = p.components(separatedBy: "?").first ?? p
                return URL(fileURLWithPath: clean).lastPathComponent
            }

            switch self {
            case .scene(let s):
                if let t = nonEmpty(s.title) { return t }
                // Fallback: use filename if title is missing
                if let name = fileNameFromPath(s.files?.first?.path) { return name }
                if let name = fileNameFromPath(s.paths?.stream) { return name }
                return nil
            case .marker(let m):
                if let t = nonEmpty(m.scene?.title) { return t }
                if let name = fileNameFromPath(m.scene?.files?.first?.path) { return name }
                if let name = fileNameFromPath(m.scene?.paths?.stream) { return name }
                return nil
            case .clip(let c):
                if let t = nonEmpty(c.title) { return t }
                // Fallback: show filename when no title is present
                if let name = fileNameFromPath(c.visual_files?.first?.path) { return name }
                if let name = fileNameFromPath(c.paths?.image) { return name }
                return nil
            case .preview(let s):
                if let t = nonEmpty(s.title) { return t }
                if let name = fileNameFromPath(s.files?.first?.path) { return name }
                if let name = fileNameFromPath(s.paths?.stream) { return name }
                return nil
            }
        }
        
        var performers: [ScenePerformer] {
            switch self {
            case .scene(let s): return s.performers
            case .marker(let m): return m.scene?.performers ?? []
            case .clip(let c): return c.performers?.map { ScenePerformer(id: $0.id, name: $0.name, birthdate: nil, sceneCount: nil, galleryCount: nil, oCounter: nil, updatedAt: nil) } ?? []
            case .preview(let s): return s.performers
            }
        }
        
        var isClip: Bool {
            if case .clip = self { return true }
            return false
        }

        /// What AI Tags and the manual "+" act on. Markers are tagged as themselves —
        /// they carry their own tags in Stash — while previews are just scenes.
        var aiTagTarget: AITagTarget {
            switch self {
            case .scene(let s), .preview(let s): return .scene(s)
            case .marker(let m): return .marker(m)
            case .clip(let c): return .image(c)
            }
        }

        var tags: [Tag] {
            switch self {
            case .scene(let s): return s.tags ?? []
            case .marker(let m):
                var allTags = m.tags ?? []
                if let primary = m.primaryTag {
                    allTags.insert(primary, at: 0)
                }
                return allTags
            case .clip(let c): return c.tags ?? []
            case .preview(let s): return s.tags ?? []
            }
        }
        
        var videoURL: URL? {
            switch self {
            case .scene(let s):
                // The engine plays the original file — no transcode / quality pick.
                return s.aetherVideoURL

            case .marker(let m):
                // The marker's stretch of the original scene, not the generated marker clip:
                // with Stash's default generation settings those are low quality and silent.
                // Same source (local download first) as scene playback.
                return m.scene?.toScene().aetherVideoURL

            case .clip(let c):
                // For clips (images that are videos or animations), the imagePath IS the video path
                return c.imageURL
            case .preview(let s):
                return s.previewURL
            }
        }
        
        /// File time the row starts at and loops back to: a marker's segment start, a scene's
        /// Feeds start position (Settings › Playback), 0 for everything else.
        @MainActor var startTime: Double {
            if let segment = playbackSegment { return segment.start }
            if case .scene(let scene) = self { return ReelsSceneStartPositions.start(for: scene) }
            return 0
        }

        /// The scene whose server transcodes can stand in for the original. Markers play their
        /// scene's original; clips and previews are their own file.
        var transcodeScene: Scene? {
            switch self {
            case .scene(let scene): return scene
            case .marker(let marker): return marker.scene?.toScene()
            case .clip, .preview: return nil
            }
        }

        /// What Feeds loads ahead for this item; nil when there is nothing to play.
        @MainActor var preload: FeedPreloadItem? {
            guard !isAnimated, let url = videoURL else { return nil }
            let start = startTime
            return FeedPreloadItem(url: url,
                                   startAt: start > 0.05 ? start : nil,
                                   fallbackSources: transcodeScene?.transcodeFallbackURLs ?? [])
        }

        var duration: Double? {
            switch self {
            case .scene(let s): return s.duration
            case .marker: return playbackSegment?.length
            case .clip(let c): return c.visual_files?.first?.duration
            case .preview(let s): return s.duration
            }
        }

        /// The stretch of the source file a row plays; nil means "the whole file". Markers play
        /// their segment of the original scene: `seconds` to `end_seconds` when Stash has an end
        /// for them, otherwise a fixed window from the marker on — clamped to the file's length
        /// when that is known.
        var playbackSegment: ReelPlaybackSegment? {
            guard case .marker(let m) = self else { return nil }
            return ReelPlaybackSegment.marker(m)
        }

        /// Poster for the scrub preview when no sprite tile is at hand (markers only).
        var scrubPosterURL: URL? {
            if case .marker(let m) = self { return m.thumbnailURL }
            return nil
        }

        var isPortrait: Bool {
            switch self {
            case .scene(let s): return s.isPortrait
            case .marker(let m):
                if let width = m.scene?.files?.first?.width, let height = m.scene?.files?.first?.height {
                    return height > width
                }
                return false
            case .clip(let c):
                // Metadata width/height can ignore container rotation; prefer caller
                // using the engine's decoded source size when available.
                if let file = c.visual_files?.first {
                    return (file.height ?? 0) > (file.width ?? 0)
                }
                return false
            case .preview(let s): return s.isPortrait
            }
        }

        var rating100: Int? {
            switch self {
            case .scene(let s): return s.rating100
            case .marker(let m): return m.scene?.rating100
            case .clip(let c): return c.rating100
            case .preview(let s): return s.rating100
            }
        }
        
        var oCounter: Int? {
            switch self {
            case .scene(let s): return s.oCounter
            case .marker(let m): return m.scene?.oCounter
            case .clip(let c): return c.o_counter
            case .preview(let s): return s.oCounter
            }
        }
        
        var playCount: Int? {
            switch self {
            case .scene(let s): return s.playCount
            case .marker(let m): return m.playCount
            case .clip: return nil  // Images don't track play count
            case .preview(let s): return s.playCount
            }
        }
        
        var dateString: String? {
            switch self {
            case .scene(let s): return s.date
            case .marker(let m): return m.scene?.date
            case .clip(let c): return c.date
            case .preview(let s): return s.date
            }
        }
        
        var sceneID: String? {
            switch self {
            case .scene(let s): return s.id
            case .marker(let m): return m.scene?.id
            case .clip: return nil  // Clips are images, not scenes
            case .preview(let s): return s.id
            }
        }
        
        var isAnimated: Bool {
            switch self {
            case .clip(let c):
                let ext = c.fileExtension?.uppercased()
                return ext == "GIF" || ext == "WEBP"
            case .scene: return false
            case .marker: return false
            case .preview: return false
            }
        }

        var underlyingScene: Scene? {
            switch self {
            case .scene(let s): return s
            case .marker(let m): return m.scene?.toScene()
            case .clip: return nil
            case .preview(let s): return s
            }
        }

        /// The scene the title opens. A marker's scene carries the marker's time as its
        /// resume point and starts right there, the same way `MarkersView` opens it.
        var titleLinkScene: Scene? {
            switch self {
            case .marker(let m): return m.scene?.toScene().withResumeTime(m.seconds)
            default: return underlyingScene
            }
        }

        /// A marker's own time as the page's explicit start (wins over a mini player that runs
        /// the same scene); nil for everything else.
        var titleLinkStartAt: Double? {
            if case .marker(let m) = self { return m.seconds }
            return nil
        }

        var titleLinkAutoPlays: Bool {
            if case .marker = self { return true }
            return false
        }

        /// The scene the title opens, carrying where Feeds stands right now. Feeds writes the
        /// resume point only every 10 s and not before the scene counts as played, so the
        /// saved one lags (or is missing after a seek while paused). A whole scene with a
        /// live position continues exactly there; markers and segments keep their own start.
        func titleLinkScene(livePosition: Double?) -> Scene? {
            guard case .scene = self, playbackSegment == nil,
                  let position = livePosition, position.isFinite, position > 1 else { return titleLinkScene }
            return titleLinkScene?.withResumeTime(position)
        }

        /// With a live position the page continues playback instead of showing the cover.
        func titleLinkAutoPlays(livePosition: Double?) -> Bool {
            if titleLinkAutoPlays { return true }
            guard case .scene = self, playbackSegment == nil,
                  let position = livePosition, position.isFinite, position > 1 else { return false }
            return true
        }

        /// Rows a scrub still can be decoded for: real video with a stream.
        /// Clips are images and animations have no timeline.
        var supportsScrubPreview: Bool {
            // Animated clips (GIF/WebP) have no video track to decode; video clips do.
            guard !isAnimated else { return false }
            return videoURL != nil
        }

    }
}

#endif
