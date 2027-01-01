//
//  DownloadJobs.swift
//  stashy
//
//  What a download needs to survive an app exit: the jobs still to be done (saved next to the
//  metadata), the label every transfer carries, and list files that cannot be lost to one bad write.
//

import Foundation

#if !os(tvOS)

// MARK: - Jobs

/// A scene asked for but not finished. Holds what the finished entry needs, so the file can be
/// filed even when the app was started again in between.
struct PendingSceneDownload: Codable, Identifiable {
    let id: String
    let title: String?
    let details: String?
    let date: String?
    let studioName: String?
    let performerNames: [String]
    let duration: Double?
    /// Without the API key; it is added again when the request is made.
    let videoURL: URL
    let thumbnailURL: URL?
    let fileExtension: String
    var part: ScenePart?
    /// Gave up after the automatic retries; waits for the user.
    var failed: Bool = false

    var videoFileName: String { "video.\(fileExtension)" }
}

/// Images of a gallery / tag / filter (or one single image) still being fetched.
struct PendingImageBatch: Codable, Identifiable {
    struct Item: Codable {
        let id: String
        let url: URL
        let fileExtension: String
        let title: String?
        let createdAt: String?
        let isVideo: Bool
        let performerNames: [String]
        let tagNames: [String]

        var fileName: String { "\(id).\(fileExtension)" }
    }

    /// Entry id in `galleryDownloads`.
    let id: String
    let title: String?
    let studioName: String?
    let performerNames: [String]
    let kind: DownloadedGallery.Kind
    let serverImageCount: Int?
    let items: [Item]
}

/// `pending_downloads.json` of one server.
struct PendingDownloads: Codable {
    var scenes: [PendingSceneDownload] = []
    var batches: [PendingImageBatch] = []
}

// MARK: - Transfer label

/// Stored in `URLSessionTask.taskDescription`. The system keeps it with the transfer, so a file
/// that arrives after an app exit still finds its place.
struct DownloadTransferTag: Equatable, Sendable {
    enum Kind: String, Sendable { case video, thumbnail, image }

    let kind: Kind
    let server: String
    /// Scene id, or the entry id of an image batch.
    let entry: String
    /// One transfer attempt. A late event of a cancelled attempt must not touch the next one.
    let token: String
    /// Below `Documents/Downloads/`: the app's container path changes with every update.
    let path: String

    init(kind: Kind, server: String, entry: String, token: String = UUID().uuidString, path: String) {
        self.kind = kind
        self.server = server
        self.entry = entry
        self.token = token
        self.path = path
    }

    init?(_ description: String?) {
        guard let parts = description?.split(separator: "\n", maxSplits: 5, omittingEmptySubsequences: false).map(String.init),
              parts.count == 6, parts[0] == "stashy-1", let kind = Kind(rawValue: parts[1]) else { return nil }
        self.init(kind: kind, server: parts[2], entry: parts[3], token: parts[4], path: parts[5])
    }

    var description: String { ["stashy-1", kind.rawValue, server, entry, token, path].joined(separator: "\n") }
}

// MARK: - List files

/// The JSON lists of a download store. Written whole or not at all, with a second copy; a file
/// that cannot be read is set aside, never taken for an empty list.
enum DownloadListFile {
    /// `locked`: there, but the device was not unlocked since it started. Hands off until it is.
    enum State { case missing, intact, damaged, locked }

    static func backupURL(_ file: URL) -> URL { file.appendingPathExtension("bak") }

    static func load<T: Codable>(_ type: T.Type, from file: URL) -> (items: [T], state: State) {
        let manager = FileManager.default
        let exists = manager.fileExists(atPath: file.path)
        if exists {
            do {
                let data = try Data(contentsOf: file)
                if let items = try? JSONDecoder().decode([T].self, from: data) { return (items, .intact) }
            } catch CocoaError.fileReadNoPermission {
                return ([], .locked)
            } catch {}
        }
        let backup = backupURL(file)
        guard exists || manager.fileExists(atPath: backup.path) else { return ([], .missing) }

        var items = salvage(T.self, from: file)
        if let spare = try? Data(contentsOf: backup), let decoded = try? JSONDecoder().decode([T].self, from: spare),
           decoded.count >= items.count {
            items = decoded
        }
        if exists {
            let aside = file.appendingPathExtension("damaged")
            try? manager.removeItem(at: aside)
            try? manager.moveItem(at: file, to: aside)
        }
        return (items, .damaged)
    }

    /// Entry by entry, so one unreadable entry does not cost the others.
    private static func salvage<T: Codable>(_ type: T.Type, from file: URL) -> [T] {
        guard let data = try? Data(contentsOf: file),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return [] }
        return raw.compactMap { element in
            guard JSONSerialization.isValidJSONObject(element),
                  let data = try? JSONSerialization.data(withJSONObject: element) else { return nil }
            return try? JSONDecoder().decode(T.self, from: data)
        }
    }

    @discardableResult
    static func save<T: Encodable>(_ items: [T], to file: URL, updatingBackup: Bool = true) -> Bool {
        guard let data = try? JSONEncoder().encode(items) else { return false }
        do {
            try data.write(to: file, options: .atomic)
            if updatingBackup { try data.write(to: backupURL(file), options: .atomic) }
            return true
        } catch {
            AppLog.error("❌ Downloads: could not save \(file.lastPathComponent): \(error)")
            return false
        }
    }
}

// MARK: - Folders without an entry

/// Compares the folders of a store with its lists. A finished file nobody lists gets an entry
/// again; only folders without anything finished are thrown away.
enum DownloadFolderRecovery {
    private static let videoExtensions: Set<String> = ["mp4", "m4v", "mov", "webm", "mkv", "avi", "wmv", "ts", "flv"]

    /// - Parameter rebuildGalleries: the gallery list was damaged or missing. Otherwise an unlisted
    ///   gallery folder is what an aborted download left behind.
    static func recover(
        in store: URL,
        knownScenes: Set<String>,
        knownGalleries: Set<String>,
        rebuildGalleries: Bool,
        removeIncomplete: Bool
    ) -> (scenes: [DownloadedScene], galleries: [DownloadedGallery]) {
        let manager = FileManager.default
        let folders = ((try? manager.contentsOfDirectory(at: store, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        var scenes: [DownloadedScene] = []
        var galleries: [DownloadedGallery] = []
        let galleryPrefix = "gallery-"
        for folder in folders.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let name = folder.lastPathComponent
            if name.hasPrefix(galleryPrefix) {
                let id = String(name.dropFirst(galleryPrefix.count))
                guard !knownGalleries.contains(id) else { continue }
                if rebuildGalleries, let gallery = gallery(id: id, in: folder) {
                    galleries.append(gallery)
                    continue
                }
            } else {
                guard !knownScenes.contains(name) else { continue }
                if let scene = scene(id: name, in: folder) {
                    scenes.append(scene)
                    continue
                }
            }
            guard removeIncomplete else { continue }
            try? manager.removeItem(at: folder)
            AppLog.debug("🗑️ Removed incomplete download folder: \(name)")
        }
        return (scenes, galleries)
    }

    private static func files(in folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]
        )) ?? []).sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private static func date(of file: URL) -> Date {
        (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
    }

    /// Transfers are moved into place whole, so a `video.*` is a finished one.
    private static func scene(id: String, in folder: URL) -> DownloadedScene? {
        guard let video = files(in: folder).first(where: { $0.deletingPathExtension().lastPathComponent == "video" }) else { return nil }
        return DownloadedScene(
            id: id, title: nil, details: nil, date: nil, studioName: nil, performerNames: [],
            downloadDate: date(of: video),
            localVideoPath: "\(id)/\(video.lastPathComponent)",
            localThumbnailPath: "\(id)/thumbnail.jpg",
            duration: nil
        )
    }

    private static func gallery(id: String, in folder: URL) -> DownloadedGallery? {
        let all = files(in: folder)
        let previews = Set(all.map(\.lastPathComponent).filter { $0.hasSuffix("_thumb.jpg") })
        let images = all.filter { !previews.contains($0.lastPathComponent) }.map { file -> DownloadedGalleryImage in
            let imageID = file.deletingPathExtension().lastPathComponent
            let preview = "\(imageID)_thumb.jpg"
            return DownloadedGalleryImage(
                id: imageID,
                localPath: "\(folder.lastPathComponent)/\(file.lastPathComponent)",
                title: nil,
                createdAt: nil,
                isVideo: videoExtensions.contains(file.pathExtension.lowercased()),
                thumbnailPath: previews.contains(preview) ? "\(folder.lastPathComponent)/\(preview)" : nil
            )
        }
        guard let first = images.first else { return nil }
        let isSingle = id.hasPrefix("image-")
        let kind: DownloadedGallery.Kind = isSingle ? .image : id.hasPrefix("tag-") || id.hasPrefix("filter-") ? .tag : .gallery
        return DownloadedGallery(
            id: id, title: nil, studioName: nil, performerNames: [],
            downloadDate: all.map(date).max() ?? Date(),
            localCoverPath: first.thumbnailPath ?? first.localPath,
            images: images, isSingleImage: isSingle, sourceKind: kind.rawValue, serverImageCount: nil
        )
    }
}

// MARK: - Paged lists

/// What a bulk download found. `isComplete` is false when a page could not be loaded, so the
/// user can be told instead of getting the first part only.
struct DownloadListing<Item> {
    var items: [Item] = []
    var total = 0
    var isComplete = true
}

enum DownloadListWalker {
    /// Walks all pages, newest first. A failed page is tried three times. `isCurrent` turning
    /// false (cancelled, other server) ends the walk with nil.
    @MainActor
    static func collect<Item: Identifiable>(
        limit: Int?,
        pageSize: Int,
        retryDelay: Duration = .seconds(1),
        isCurrent: () -> Bool,
        page load: (_ page: Int, _ perPage: Int) async throws -> (items: [Item], total: Int)
    ) async -> DownloadListing<Item>? {
        var listing = DownloadListing<Item>()
        var seen = Set<Item.ID>()
        var walked = 0
        var page = 1
        let perPage = min(limit ?? pageSize, pageSize)
        while true {
            var result: (items: [Item], total: Int)?
            for attempt in 1...3 {
                result = try? await load(page, perPage)
                guard isCurrent() else { return nil }
                if result != nil { break }
                if attempt < 3 { try? await Task.sleep(for: retryDelay * attempt) }
                guard isCurrent() else { return nil }
            }
            guard let result else {
                AppLog.error("📥 Download list: page \(page) could not be loaded")
                listing.isComplete = false
                return listing
            }
            listing.total = result.total
            walked += result.items.count
            // Items can move to the next page while the walk runs.
            listing.items.append(contentsOf: result.items.filter { seen.insert($0.id).inserted })
            if let limit, listing.items.count >= limit {
                listing.items = Array(listing.items.prefix(limit))
                return listing
            }
            if result.items.count < perPage || walked >= result.total { return listing }
            page += 1
        }
    }
}
#endif
