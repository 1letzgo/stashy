//
//  DownloadModels.swift
//  stashy
//

import SwiftUI
import Combine
import Synchronization

struct IdentifiableString: Identifiable {
    let id = UUID()
    let value: String
}

// Downloads (scenes, galleries, images) exist on iOS and macOS only. Apple TV has none, so
// `DownloadManager` and its models are not part of the tvOS app; `LocalDownloadStore` answers
// "not downloaded" there.
#if !os(tvOS)
// Model for saved metadata
struct DownloadedScene: Codable, Identifiable {
    let id: String
    let title: String?
    let details: String?
    let date: String?
    let studioName: String?
    let performerNames: [String]
    let downloadDate: Date
    let localVideoPath: String
    let localThumbnailPath: String
    let duration: Double?
    /// Where offline playback stopped, in seconds. Optional so metadata written before this
    /// existed still decodes. Cleared once the file was watched to the end.
    var resumeTime: Double?

    var id_uuid: String { id }
}

/// A downloaded gallery, or a single downloaded image (`isSingleImage`).
///
/// Kept in its own metadata file next to the scene downloads so the existing
/// `downloads_metadata.json` keeps decoding unchanged.
struct DownloadedGallery: Codable, Identifiable {
    let id: String
    var title: String?
    let studioName: String?
    let performerNames: [String]
    var downloadDate: Date
    var localCoverPath: String?
    var images: [DownloadedGalleryImage]
    var isSingleImage: Bool
    /// "gallery" | "image" | "tag". Optional so entries written before tag downloads existed still
    /// decode; `resolvedKind` derives the old behaviour for them.
    var sourceKind: String?
    /// Total image count on the server at download time — lets the UI say "50 of 400".
    var serverImageCount: Int?

    enum Kind: String {
        case gallery, image, tag
    }

    var resolvedKind: Kind {
        if let sourceKind, let kind = Kind(rawValue: sourceKind) { return kind }
        return isSingleImage ? .image : .gallery
    }

    var displayTitle: String {
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty { return trimmed }
        switch resolvedKind {
        case .image: return tr("untitled_image")
        case .tag: return tr("untitled_tag")
        case .gallery: return tr("untitled_gallery")
        }
    }

    /// True when the server holds more images than were downloaded.
    var mayHaveMore: Bool {
        guard let serverImageCount else { return false }
        return serverImageCount > images.count
    }
}

struct DownloadedGalleryImage: Codable, Identifiable, Equatable {
    let id: String
    let localPath: String
    /// Server title, or the file name without extension when the image has none
    /// (`fileTitle`). Entries written before that fallback may still be nil until the
    /// title backfill resolves them.
    var title: String?
    /// Server `created_at`; the sync uses it to spot images added since the last run.
    let createdAt: String?
    let isVideo: Bool
    /// Downscaled preview generated at download time. The grid would otherwise decode full-size
    /// files — several megabytes each — for every cell. Optional so older entries still decode.
    var thumbnailPath: String?
    /// Captions for the offline viewer — the online one shows performer and tags, and without
    /// these the downloaded copy would lose them entirely. Optional so older entries still decode.
    var performerNames: [String]?
    var tagNames: [String]?

    /// Trimmed title, else the file name without its extension (Stash's own UI falls back to
    /// the file name too). Android: `DownloadsMetadataCodec.imageTitle`.
    static func fileTitle(title: String?, basename: String?, path: String?) -> String? {
        if let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            return trimmed
        }
        var name = basename?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if name.isEmpty, let path {
            let clean = path.components(separatedBy: "?").first ?? path
            name = (clean as NSString).lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !name.isEmpty else { return nil }
        let stem = (name as NSString).deletingPathExtension
        return stem.isEmpty ? name : stem
    }

    /// What the downloads grid shows.
    var displayTitle: String {
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? tr("untitled") : trimmed
    }
}

struct ActiveDownload {
    let id: String
    let title: String
    var progress: Double
    var totalSize: Int64
    var downloadedSize: Int64
    /// Bytes per second, sampled between progress callbacks. 0 until the first sample.
    var speed: Double = 0
    /// Image downloads count files rather than bytes: "7 of 50 images".
    var completedUnits: Int = 0
    var totalUnits: Int = 0
}

final class DownloadTaskMap: Sendable {
    let tasks = Mutex<[Int: (String, URL)]>([:])

    nonisolated init() {}

    nonisolated func set(_ taskId: Int, info: (String, URL)) {
        tasks.withLock { $0[taskId] = info }
    }

    nonisolated func get(_ taskId: Int) -> (String, URL)? {
        tasks.withLock { $0[taskId] }
    }

    nonisolated func remove(_ taskId: Int) -> (String, URL)? {
        tasks.withLock { $0.removeValue(forKey: taskId) }
    }

    nonisolated func taskIds(matching id: String) -> [Int] {
        tasks.withLock { map in
            // Gallery/tag downloads register one task per image as `<id>_img_<imageId>`.
            map.filter {
                $0.value.0 == id || $0.value.0 == "\(id)_thumb" || $0.value.0.hasPrefix("\(id)_img_")
            }.map(\.key)
        }
    }
}

/// Lock-guarded id set; see `DownloadManager.downloadedSceneIDs`.
nonisolated final class DownloadedSceneIDIndex: @unchecked Sendable {
    var ids: Set<String> = []
    let lock = NSLock()

    func contains(_ id: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return ids.contains(id)
    }

    func replace(with newIDs: [String]) {
        lock.lock(); defer { lock.unlock() }
        ids = Set(newIDs)
    }

    private var storedRoot: URL?

    /// `Documents/Downloads/<serverID>/` of the active server; nil until `DownloadManager` exists.
    var root: URL? {
        lock.lock(); defer { lock.unlock() }
        return storedRoot
    }

    func setRoot(_ url: URL) {
        lock.lock(); defer { lock.unlock() }
        storedRoot = url
    }

    /// The downloaded thumbnail of a scene of the active server, when the file is there.
    func thumbnailURL(sceneID: String) -> URL? {
        guard contains(sceneID), let root else { return nil }
        let url = root.appendingPathComponent("\(sceneID)/thumbnail.jpg")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}
#endif
