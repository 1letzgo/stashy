//
//  DownloadManager+Galleries.swift
//  stashy
//

import SwiftUI
import Combine
import AVFoundation

#if !os(tvOS)
extension DownloadManager {
    // MARK: - Gallery & image downloads

    /// Folder name for a gallery download. Prefixed so it can never collide with a scene id.
    static func galleryFolderName(for id: String) -> String { "gallery-" + id }

    /// Cap for a "newest only" download — images of a gallery / tag, scenes of a performer,
    /// studio, tag or group. Settings › Downloads.
    static var galleryNewestBatchSize: Int { TabManager.shared.downloadBatchSize }

    /// Stops a running gallery / tag / image download and discards what was fetched so far.
    func cancelGalleryDownload(id: String) {
        guard activeDownloads[id] != nil else { return }
        cancelledEntries.insert(id)

        let taskIds = Set(taskMap.taskIds(matching: id))
        if !taskIds.isEmpty {
            session.getAllTasks { tasks in
                for task in tasks where taskIds.contains(task.taskIdentifier) {
                    task.cancel()
                }
            }
        }
        activeDownloads.removeValue(forKey: id)
        // Nothing was committed to metadata yet, so the partial folder is throwaway.
        if !isGalleryDownloaded(id: id) {
            let folder = downloadsFolder.appendingPathComponent(Self.galleryFolderName(for: id), isDirectory: true)
            try? FileManager.default.removeItem(at: folder)
        }
        notifyDownload(tr("action_download_cancelled"), icon: "xmark.circle")
    }

    func isGalleryDownloaded(id: String) -> Bool {
        galleryDownloads.contains { $0.id == id }
    }

    func downloadedGallery(id: String) -> DownloadedGallery? {
        galleryDownloads.first { $0.id == id }
    }

    func localURL(for image: DownloadedGalleryImage) -> URL {
        downloadsFolder.appendingPathComponent(image.localPath)
    }

    /// Grid-sized preview, falling back to the full file for entries downloaded before thumbnails
    /// existed.
    func thumbnailURL(for image: DownloadedGalleryImage) -> URL {
        if let path = image.thumbnailPath {
            let url = downloadsFolder.appendingPathComponent(path)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return localURL(for: image)
    }

    func localCoverURL(for gallery: DownloadedGallery) -> URL? {
        gallery.localCoverPath.map { downloadsFolder.appendingPathComponent($0) }
    }

    func deleteGalleryDownload(id: String) {
        guard let index = galleryDownloads.firstIndex(where: { $0.id == id }) else { return }
        galleryDownloads.remove(at: index)
        saveGalleryMetadata()
        let folder = downloadsFolder.appendingPathComponent(Self.galleryFolderName(for: id), isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
    }

    /// Downloads a single image as its own entry.
    func downloadImage(_ image: StashImage) {
        guard requireDownloadEntitlement() else { return }
        let entryId = "image-" + image.id
        guard !isGalleryDownloaded(id: entryId), activeDownloads[entryId] == nil else { return }

        let fileTitle = image.downloadTitle
        let title = fileTitle ?? tr("image")
        activeDownloads[entryId] = ActiveDownload(id: entryId, title: title, progress: 0.05, totalSize: 0, downloadedSize: 0)

        let folder = downloadsFolder.appendingPathComponent(Self.galleryFolderName(for: entryId), isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        downloadImages([image], into: folder, entryId: entryId, existing: []) { [weak self] stored in
            guard let self else { return }
            Task { @MainActor in
                self.activeDownloads.removeValue(forKey: entryId)
                guard !stored.isEmpty else {
                    try? FileManager.default.removeItem(at: folder)
                    self.notifyDownload(tr("error_download"), icon: "exclamationmark.triangle.fill", isError: true)
                    return
                }
                let entry = DownloadedGallery(
                    id: entryId,
                    title: fileTitle,
                    studioName: image.studio?.name,
                    performerNames: (image.performers ?? []).map(\.name),
                    downloadDate: Date(),
                    localCoverPath: stored.first?.thumbnailPath ?? stored.first?.localPath,
                    images: stored,
                    isSingleImage: true,
                    sourceKind: DownloadedGallery.Kind.image.rawValue,
                    serverImageCount: 1
                )
                self.galleryDownloads.append(entry)
                self.saveGalleryMetadata()
                self.notifyDownload(tr("image_downloaded"), icon: "checkmark.circle.fill")
            }
        }
    }

    /// Downloads a gallery. `limit` caps it to the newest N images; `nil` fetches everything.
    func downloadGallery(_ gallery: Gallery, limit: Int?) {
        guard requireDownloadEntitlement() else { return }
        let galleryId = gallery.id
        guard !isGalleryDownloaded(id: galleryId), activeDownloads[galleryId] == nil else { return }

        let title = gallery.title.isEmpty ? tr("gallery") : gallery.title
        activeDownloads[galleryId] = ActiveDownload(id: galleryId, title: title, progress: 0.02, totalSize: 0, downloadedSize: 0)

        fetchGalleryImagesForDownload(galleryId: galleryId, limit: limit) { [weak self] images, total in
            guard let self else { return }
            guard !images.isEmpty else {
                Task { @MainActor in
                    self.activeDownloads.removeValue(forKey: galleryId)
                    self.notifyDownload(tr("gallery_has_no_images"), icon: "exclamationmark.triangle.fill", isError: true)
                }
                return
            }
            let folder = self.downloadsFolder.appendingPathComponent(Self.galleryFolderName(for: galleryId), isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

            self.downloadImages(images, into: folder, entryId: galleryId, existing: []) { stored in
                Task { @MainActor in
                    self.activeDownloads.removeValue(forKey: galleryId)
                    guard !stored.isEmpty else {
                        try? FileManager.default.removeItem(at: folder)
                        self.notifyDownload(tr("error_download"), icon: "exclamationmark.triangle.fill", isError: true)
                        return
                    }
                    let entry = DownloadedGallery(
                        id: galleryId,
                        title: gallery.title,
                        studioName: gallery.studio?.name,
                        performerNames: (gallery.performers ?? []).map(\.name),
                        downloadDate: Date(),
                        localCoverPath: stored.first?.thumbnailPath ?? stored.first?.localPath,
                        images: stored,
                        isSingleImage: false,
                        sourceKind: DownloadedGallery.Kind.gallery.rawValue,
                        serverImageCount: total
                    )
                    self.galleryDownloads.append(entry)
                    self.saveGalleryMetadata()
                    self.notifyDownload(tr("downloaded_arg_image_s", stored.count), icon: "checkmark.circle.fill")
                }
            }
        }
    }

    /// Downloads the newest images carrying a tag. Stored like a gallery, but flagged as `.tag`
    /// so Downloads can list it separately.
    func downloadTagImages(tagId: String, tagName: String, limit: Int?) {
        guard requireDownloadEntitlement() else { return }
        let entryId = "tag-" + tagId
        guard !isGalleryDownloaded(id: entryId), activeDownloads[entryId] == nil else { return }

        activeDownloads[entryId] = ActiveDownload(id: entryId, title: tagName, progress: 0.02, totalSize: 0, downloadedSize: 0)

        fetchTagImagesForDownload(tagId: tagId, limit: limit) { [weak self] images, total in
            guard let self else { return }
            guard !images.isEmpty else {
                Task { @MainActor in
                    self.activeDownloads.removeValue(forKey: entryId)
                    self.notifyDownload(tr("empty_images_for_this_tag"), icon: "exclamationmark.triangle.fill", isError: true)
                }
                return
            }
            let folder = self.downloadsFolder.appendingPathComponent(Self.galleryFolderName(for: entryId), isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

            self.downloadImages(images, into: folder, entryId: entryId, existing: []) { stored in
                Task { @MainActor in
                    self.activeDownloads.removeValue(forKey: entryId)
                    guard !stored.isEmpty else {
                        try? FileManager.default.removeItem(at: folder)
                        self.notifyDownload(tr("error_download"), icon: "exclamationmark.triangle.fill", isError: true)
                        return
                    }
                    let entry = DownloadedGallery(
                        id: entryId,
                        title: tagName,
                        studioName: nil,
                        performerNames: [],
                        downloadDate: Date(),
                        localCoverPath: stored.first?.thumbnailPath ?? stored.first?.localPath,
                        images: stored,
                        isSingleImage: false,
                        sourceKind: DownloadedGallery.Kind.tag.rawValue,
                        serverImageCount: total
                    )
                    self.galleryDownloads.append(entry)
                    self.saveGalleryMetadata()
                    self.notifyDownload(tr("downloaded_arg_image_s", stored.count), icon: "checkmark.circle.fill")
                }
            }
        }
    }

    /// Sync for a downloaded tag — same "only what is new" rule as galleries.
    func syncTagImages(entryId: String, limit: Int? = nil) {
        guard requireDownloadEntitlement() else { return }
        guard let existing = downloadedGallery(id: entryId), existing.resolvedKind == .tag else { return }
        guard activeDownloads[entryId] == nil else { return }
        let tagId = String(entryId.dropFirst("tag-".count))

        activeDownloads[entryId] = ActiveDownload(id: entryId, title: existing.displayTitle, progress: 0.02, totalSize: 0, downloadedSize: 0)
        let knownIds = Set(existing.images.map(\.id))

        fetchTagImagesForDownload(tagId: tagId, limit: limit) { [weak self] images, total in
            guard let self else { return }
            let fresh = images.filter { !knownIds.contains($0.id) }
            guard !fresh.isEmpty else {
                Task { @MainActor in
                    self.activeDownloads.removeValue(forKey: entryId)
                    if let index = self.galleryDownloads.firstIndex(where: { $0.id == entryId }) {
                        self.galleryDownloads[index].serverImageCount = total
                        self.saveGalleryMetadata()
                    }
                    self.notifyDownload(tr("already_up_to_date"), icon: "checkmark.circle")
                }
                return
            }
            let folder = self.downloadsFolder.appendingPathComponent(Self.galleryFolderName(for: entryId), isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

            self.downloadImages(fresh, into: folder, entryId: entryId, existing: existing.images) { stored in
                Task { @MainActor in
                    self.activeDownloads.removeValue(forKey: entryId)
                    guard let index = self.galleryDownloads.firstIndex(where: { $0.id == entryId }) else { return }
                    self.galleryDownloads[index].images = stored + self.galleryDownloads[index].images
                    self.galleryDownloads[index].downloadDate = Date()
                    self.galleryDownloads[index].serverImageCount = total
                    self.saveGalleryMetadata()
                    self.notifyDownload(tr("added_arg_new_image_s", stored.count), icon: "checkmark.circle.fill")
                }
            }
        }
    }

    /// Downloads (or tops up) the newest images matching a saved image filter. The entry id is
    /// derived from the filter, so running the same job again only adds what is new.
    func downloadFilterImages(filterId: String, filterName: String, imageFilter: [String: Any], limit: Int?) {
        guard requireDownloadEntitlement() else { return }
        let entryId = "filter-" + filterId
        guard activeDownloads[entryId] == nil else { return }
        let existing = downloadedGallery(id: entryId)
        let knownIds = Set(existing?.images.map(\.id) ?? [])

        activeDownloads[entryId] = ActiveDownload(id: entryId, title: filterName, progress: 0.02, totalSize: 0, downloadedSize: 0)

        fetchImagesForDownload(imageFilter: imageFilter, limit: limit) { [weak self] images, total in
            guard let self else { return }
            let fresh = images.filter { !knownIds.contains($0.id) }
            guard !fresh.isEmpty else {
                Task { @MainActor in
                    self.activeDownloads.removeValue(forKey: entryId)
                    self.notifyDownload(images.isEmpty ? tr("empty_images_for_this_filter") : tr("already_up_to_date"), icon: "checkmark.circle")
                }
                return
            }
            let folder = self.downloadsFolder.appendingPathComponent(Self.galleryFolderName(for: entryId), isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

            self.downloadImages(fresh, into: folder, entryId: entryId, existing: existing?.images ?? []) { stored in
                Task { @MainActor in
                    self.activeDownloads.removeValue(forKey: entryId)
                    guard !stored.isEmpty else {
                        if existing == nil { try? FileManager.default.removeItem(at: folder) }
                        self.notifyDownload(tr("error_download"), icon: "exclamationmark.triangle.fill", isError: true)
                        return
                    }
                    if let index = self.galleryDownloads.firstIndex(where: { $0.id == entryId }) {
                        self.galleryDownloads[index].images = stored + self.galleryDownloads[index].images
                        self.galleryDownloads[index].downloadDate = Date()
                        self.galleryDownloads[index].serverImageCount = total
                    } else {
                        self.galleryDownloads.insert(
                            DownloadedGallery(
                                id: entryId,
                                title: filterName,
                                studioName: nil,
                                performerNames: [],
                                downloadDate: Date(),
                                localCoverPath: stored.first?.localPath,
                                images: stored,
                                isSingleImage: false,
                                sourceKind: DownloadedGallery.Kind.tag.rawValue,
                                serverImageCount: total
                            ),
                            at: 0
                        )
                    }
                    self.saveGalleryMetadata()
                    self.notifyDownload(tr("added_arg_image_s_from", stored.count, filterName), icon: "checkmark.circle.fill")
                }
            }
        }
    }

    /// Newest-first images for any `image_filter`, paged like the tag variant.
    private func fetchImagesForDownload(
        imageFilter: [String: Any],
        limit: Int?,
        completion: @escaping ([StashImage], Int) -> Void
    ) {
        Task {
            let query = GraphQLQueries.queryWithFragments("findImages")
            var collected: [StashImage] = []
            var total = 0
            var page = 1
            let perPage = min(limit ?? 200, 200)
            while true {
                var variables: [String: Any] = [
                    "filter": ["page": page, "per_page": perPage, "sort": "date", "direction": "DESC"]
                ]
                if !imageFilter.isEmpty { variables["image_filter"] = imageFilter }
                do {
                    let response: GalleryImagesResponse = try await GraphQLClient.shared.execute(
                        query: query,
                        variables: variables
                    )
                    let images = response.data?.findImages.images ?? []
                    total = response.data?.findImages.count ?? total
                    collected.append(contentsOf: images)
                    if let limit, collected.count >= limit {
                        collected = Array(collected.prefix(limit))
                        break
                    }
                    if images.count < perPage || collected.count >= total { break }
                    page += 1
                    if page > 50 { break }
                } catch {
                    AppLog.error("📥 Filter image fetch failed: \(error)")
                    break
                }
            }
            completion(collected, total)
        }
    }

    /// Newest-first images for a tag, paged like the gallery variant.
    func fetchTagImagesForDownload(
        tagId: String,
        limit: Int?,
        completion: @escaping ([StashImage], Int) -> Void
    ) {
        Task {
            let query = GraphQLQueries.queryWithFragments("findImages")
            var collected: [StashImage] = []
            var total = 0
            var page = 1
            let perPage = min(limit ?? 200, 200)
            while true {
                let variables: [String: Any] = [
                    "filter": ["page": page, "per_page": perPage, "sort": "date", "direction": "DESC"],
                    "image_filter": ["tags": ["value": [tagId], "modifier": "INCLUDES", "depth": 0]]
                ]
                do {
                    let response: GalleryImagesResponse = try await GraphQLClient.shared.execute(
                        query: query,
                        variables: variables
                    )
                    let images = response.data?.findImages.images ?? []
                    total = response.data?.findImages.count ?? total
                    collected.append(contentsOf: images)
                    if let limit, collected.count >= limit {
                        collected = Array(collected.prefix(limit))
                        break
                    }
                    if images.count < perPage || collected.count >= total { break }
                    page += 1
                    if page > 50 { break }
                } catch {
                    AppLog.error("📥 Tag image fetch failed: \(error)")
                    break
                }
            }
            completion(collected, total)
        }
    }

    /// Fetches the newest images of an already downloaded gallery and stores the ones that are new.
    func syncGallery(id: String, limit: Int? = nil) {
        guard requireDownloadEntitlement() else { return }
        guard let existing = downloadedGallery(id: id), !existing.isSingleImage else { return }
        guard activeDownloads[id] == nil else { return }

        activeDownloads[id] = ActiveDownload(id: id, title: existing.displayTitle, progress: 0.02, totalSize: 0, downloadedSize: 0)
        let knownIds = Set(existing.images.map(\.id))

        fetchGalleryImagesForDownload(galleryId: id, limit: limit) { [weak self] images, total in
            guard let self else { return }
            let fresh = images.filter { !knownIds.contains($0.id) }
            guard !fresh.isEmpty else {
                Task { @MainActor in
                    self.activeDownloads.removeValue(forKey: id)
                    if let index = self.galleryDownloads.firstIndex(where: { $0.id == id }) {
                        self.galleryDownloads[index].serverImageCount = total
                        self.saveGalleryMetadata()
                    }
                    self.notifyDownload(tr("already_up_to_date"), icon: "checkmark.circle")
                }
                return
            }
            let folder = self.downloadsFolder.appendingPathComponent(Self.galleryFolderName(for: id), isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

            self.downloadImages(fresh, into: folder, entryId: id, existing: existing.images) { stored in
                Task { @MainActor in
                    self.activeDownloads.removeValue(forKey: id)
                    guard let index = self.galleryDownloads.firstIndex(where: { $0.id == id }) else { return }
                    // Newest first, matching the fetch order.
                    self.galleryDownloads[index].images = stored + self.galleryDownloads[index].images
                    self.galleryDownloads[index].downloadDate = Date()
                    self.galleryDownloads[index].serverImageCount = total
                    self.saveGalleryMetadata()
                    self.notifyDownload(tr("added_arg_new_image_s", stored.count), icon: "checkmark.circle.fill")
                }
            }
        }
    }

    private struct ImageTitlesResponse: Decodable {
        struct Payload: Decodable { let findImages: Images }
        struct Images: Decodable { let images: [Item] }
        struct File: Decodable { let path: String?; let basename: String? }
        struct Item: Decodable {
            let id: String
            let title: String?
            let created_at: String?
            let visual_files: [File]?
        }
        let data: Payload?
    }

    private static let imageTitlesQuery = """
    query DownloadImageTitles($ids: [ID!], $filter: FindFilterType) {
      findImages(ids: $ids, filter: $filter) {
        images { id title created_at visual_files { ... on BaseFile { path basename } } }
      }
    }
    """

    /// Images downloaded before the file-name fallback were stored with `title == nil` and showed
    /// "Untitled". Looks them up once per launch — matched by id AND `created_at`, so another
    /// active server can never rename them — and stores the file-name title. Offline it simply
    /// retries the next time a downloads screen appears.
    func backfillMissingImageTitles() {
        guard !titleBackfillDone, !titleBackfillRunning else { return }
        let missing = galleryDownloads.flatMap { entry in
            entry.images.filter {
                ($0.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty && $0.createdAt != nil
            }
        }
        guard !missing.isEmpty else {
            titleBackfillDone = true
            return
        }
        titleBackfillRunning = true
        var seen = Set<String>()
        let ids = missing.map(\.id).filter { seen.insert($0).inserted }

        Task { @MainActor in
            defer { self.titleBackfillRunning = false }
            var found: [String: (createdAt: String?, title: String)] = [:]
            var start = 0
            while start < ids.count {
                let chunk = Array(ids[start..<min(start + 200, ids.count)])
                start += 200
                do {
                    let response: ImageTitlesResponse = try await GraphQLClient.shared.execute(
                        query: Self.imageTitlesQuery,
                        variables: ["ids": chunk, "filter": ["per_page": -1]]
                    )
                    for item in response.data?.findImages.images ?? [] {
                        let file = item.visual_files?.first
                        if let title = DownloadedGalleryImage.fileTitle(title: item.title, basename: file?.basename, path: file?.path) {
                            found[item.id] = (item.created_at, title)
                        }
                    }
                } catch {
                    AppLog.debug("📥 Download title backfill failed: \(error)")
                    return
                }
            }
            // Done once every candidate resolved; a miss (e.g. another server active) retries later.
            self.titleBackfillDone = missing.allSatisfy { found[$0.id]?.createdAt == $0.createdAt }

            var changed = false
            for entryIndex in self.galleryDownloads.indices {
                var entry = self.galleryDownloads[entryIndex]
                var entryChanged = false
                for imageIndex in entry.images.indices {
                    let image = entry.images[imageIndex]
                    guard (image.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty,
                          let hit = found[image.id], hit.createdAt == image.createdAt else { continue }
                    entry.images[imageIndex].title = hit.title
                    entryChanged = true
                }
                guard entryChanged else { continue }
                if entry.isSingleImage, (entry.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty {
                    entry.title = entry.images.first?.title
                }
                self.galleryDownloads[entryIndex] = entry
                changed = true
            }
            if changed { self.saveGalleryMetadata() }
        }
    }

    /// Newest-first page(s) of gallery images. `limit` nil = everything.
    private func fetchGalleryImagesForDownload(
        galleryId: String,
        limit: Int?,
        completion: @escaping ([StashImage], Int) -> Void
    ) {
        Task {
            let repo = GalleryRepository()
            var collected: [StashImage] = []
            var total = 0
            var page = 1
            let perPage = min(limit ?? 200, 200)
            while true {
                do {
                    let result = try await repo.fetchGalleryImages(
                        galleryId: galleryId,
                        page: page,
                        perPage: perPage,
                        sortBy: .dateDesc
                    )
                    total = result.total
                    collected.append(contentsOf: result.images)
                    if let limit, collected.count >= limit {
                        collected = Array(collected.prefix(limit))
                        break
                    }
                    if result.images.count < perPage || collected.count >= total { break }
                    page += 1
                    // Safety valve for very large galleries.
                    if page > 50 { break }
                } catch {
                    AppLog.error("📥 Gallery image fetch failed: \(error)")
                    break
                }
            }
            completion(collected, total)
        }
    }

    /// Downloads each image sequentially into `folder`. Sequential on purpose: a gallery can hold
    /// hundreds of files and parallel requests would swamp the Stash server.
    private func downloadImages(
        _ images: [StashImage],
        into folder: URL,
        entryId: String,
        existing: [DownloadedGalleryImage],
        completion: @escaping ([DownloadedGalleryImage]) -> Void
    ) {
        var stored: [DownloadedGalleryImage] = []
        let total = images.count

        func next(_ index: Int) {
            if cancelledEntries.contains(entryId) {
                cancelledEntries.remove(entryId)
                completion([])
                return
            }
            guard index < images.count else {
                completion(stored)
                return
            }
            let image = images[index]
            guard let remote = image.imageURL else {
                next(index + 1)
                return
            }
            let ext = (image.fileExtension?.lowercased()).flatMap { $0.isEmpty ? nil : $0 } ?? "jpg"
            let fileName = "\(image.id).\(ext)"
            let destination = folder.appendingPathComponent(fileName)
            let relativePath = Self.galleryFolderName(for: entryId) + "/" + fileName

            downloadFile(id: entryId + "_img_" + image.id, from: remote, to: destination) { _, written, _ in
                Task { @MainActor in
                    guard var active = self.activeDownloads[entryId] else { return }
                    active.speed = self.sampleSpeed(id: entryId, written: active.downloadedSize + written)
                    self.activeDownloads[entryId] = active
                }
            } completion: { success in
                // Thumbnail generation is async (AVAssetImageGenerator); the chain continues
                // once it is written so `stored` keeps its order.
                Task { @MainActor in
                    if success {
                        let thumbName = "\(image.id)_thumb.jpg"
                        let thumbDestination = folder.appendingPathComponent(thumbName)
                        let thumbRelative = await Self.makeThumbnail(
                            from: destination,
                            isVideo: image.isVideo,
                            to: thumbDestination
                        ) ? Self.galleryFolderName(for: entryId) + "/" + thumbName : nil

                        stored.append(DownloadedGalleryImage(
                            id: image.id,
                            localPath: relativePath,
                            title: image.downloadTitle,
                            createdAt: image.createdAt,
                            isVideo: image.isVideo,
                            thumbnailPath: thumbRelative,
                            performerNames: (image.performers ?? []).map(\.name),
                            tagNames: (image.tags ?? []).map(\.name)
                        ))
                    }
                    if var active = self.activeDownloads[entryId] {
                        active.progress = max(0.02, Double(index + 1) / Double(max(total, 1)))
                        active.completedUnits = index + 1
                        active.totalUnits = total
                        active.downloadedSize += (try? FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? Int64 ?? 0) ?? 0
                        self.activeDownloads[entryId] = active
                    }
                    next(index + 1)
                }
            }
        }
        next(0)
    }
}
#endif
