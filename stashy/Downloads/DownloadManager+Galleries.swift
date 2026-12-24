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
        stopImageBatch(id: id)
        notifyDownload(tr("action_download_cancelled"), icon: "xmark.circle")
    }

    private func stopImageBatch(id: String) {
        batchRuns.removeValue(forKey: id)
        cancelTransfer(token: imageTransfers.removeValue(forKey: id))
        activeDownloads.removeValue(forKey: id)
        let batch = pending.batches.first { $0.id == id }
        removePendingBatch(id: id)

        let folder = batchFolder(id)
        guard let entry = downloadedGallery(id: id) else {
            // Nothing was committed to metadata yet, so the partial folder is throwaway.
            try? FileManager.default.removeItem(at: folder)
            return
        }
        // A sync was stopped: the images of the entry stay, only the new ones go.
        let kept = Set(entry.images.map(\.id))
        for item in batch?.items ?? [] where !kept.contains(item.id) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(item.fileName))
            try? FileManager.default.removeItem(at: folder.appendingPathComponent("\(item.id)_thumb.jpg"))
        }
    }

    private func batchFolder(_ id: String) -> URL {
        downloadsFolder.appendingPathComponent(Self.galleryFolderName(for: id), isDirectory: true)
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
        if activeDownloads[id] != nil { stopImageBatch(id: id) }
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
        guard let item = pendingItem(for: image) else {
            notifyDownload(tr("error_download"), icon: "exclamationmark.triangle.fill", isError: true)
            return
        }
        runNewBatch(PendingImageBatch(
            id: entryId,
            title: image.downloadTitle,
            studioName: image.studio?.name,
            performerNames: (image.performers ?? []).map(\.name),
            kind: .image,
            serverImageCount: 1,
            items: [item]
        ))
    }

    /// Downloads a gallery. `limit` caps it to the newest N images; `nil` fetches everything.
    func downloadGallery(_ gallery: Gallery, limit: Int?) {
        guard !isGalleryDownloaded(id: gallery.id) else { return }
        let source = ImageBatchSource(
            id: gallery.id,
            title: gallery.title,
            studioName: gallery.studio?.name,
            performerNames: (gallery.performers ?? []).map(\.name),
            kind: .gallery,
            emptyMessage: tr("gallery_has_no_images")
        )
        downloadListedImages(source, limit: limit, page: Self.galleryPage(id: gallery.id))
    }

    /// Fetches the newest images of an already downloaded gallery and stores the ones that are new.
    func syncGallery(id: String, limit: Int? = nil) {
        guard let existing = downloadedGallery(id: id), !existing.isSingleImage else { return }
        let source = ImageBatchSource(
            id: id, title: existing.title, studioName: existing.studioName, performerNames: existing.performerNames,
            kind: existing.resolvedKind, emptyMessage: tr("gallery_has_no_images")
        )
        downloadListedImages(source, limit: limit, page: Self.galleryPage(id: id))
    }

    /// Downloads the newest images carrying a tag. Stored like a gallery, but flagged as `.tag`
    /// so Downloads can list it separately.
    func downloadTagImages(tagId: String, tagName: String, limit: Int?) {
        guard !isGalleryDownloaded(id: "tag-" + tagId) else { return }
        downloadTag(id: tagId, name: tagName, limit: limit)
    }

    /// Sync for a downloaded tag — same "only what is new" rule as galleries.
    func syncTagImages(entryId: String, limit: Int? = nil) {
        guard let existing = downloadedGallery(id: entryId), existing.resolvedKind == .tag else { return }
        downloadTag(id: String(entryId.dropFirst("tag-".count)), name: existing.title, limit: limit)
    }

    private func downloadTag(id: String, name: String?, limit: Int?) {
        let source = ImageBatchSource(id: "tag-" + id, title: name, kind: .tag, emptyMessage: tr("empty_images_for_this_tag"))
        downloadListedImages(source, limit: limit, page: Self.filterPage(["tags": ["value": [id], "modifier": "INCLUDES", "depth": 0]]))
    }

    /// Downloads (or tops up) the newest images matching a saved image filter. The entry id is
    /// derived from the filter, so running the same job again only adds what is new.
    func downloadFilterImages(filterId: String, filterName: String, imageFilter: [String: Any], limit: Int?) {
        let source = ImageBatchSource(id: "filter-" + filterId, title: filterName, kind: .tag, emptyMessage: tr("empty_images_for_this_filter"))
        downloadListedImages(source, limit: limit, page: Self.filterPage(imageFilter))
    }

    // MARK: - Lists

    /// What an image entry is made of, before its images are known.
    private struct ImageBatchSource {
        let id: String
        let title: String?
        var studioName: String?
        var performerNames: [String] = []
        let kind: DownloadedGallery.Kind
        let emptyMessage: String
    }

    private typealias ImagePageLoader = (_ page: Int, _ perPage: Int) async throws -> (items: [StashImage], total: Int)

    private static func galleryPage(id: String) -> ImagePageLoader {
        { page, perPage in
            let result = try await GalleryRepository().fetchGalleryImages(galleryId: id, page: page, perPage: perPage, sortBy: .dateDesc)
            return (result.images, result.total)
        }
    }

    private static func filterPage(_ imageFilter: [String: Any]) -> ImagePageLoader {
        let query = GraphQLQueries.queryWithFragments("findImages")
        return { page, perPage in
            var variables: [String: Any] = ["filter": ["page": page, "per_page": perPage, "sort": "date", "direction": "DESC"]]
            if !imageFilter.isEmpty { variables["image_filter"] = imageFilter }
            let response: GalleryImagesResponse = try await GraphQLClient.shared.execute(query: query, variables: variables)
            guard let found = response.data?.findImages else { throw URLError(.cannotParseResponse) }
            return (found.images, found.count)
        }
    }

    /// Loads the list, then fetches what the entry does not hold yet.
    private func downloadListedImages(_ source: ImageBatchSource, limit: Int?, page: @escaping ImagePageLoader) {
        guard requireDownloadEntitlement(), activeDownloads[source.id] == nil else { return }
        activeDownloads[source.id] = ActiveDownload(
            id: source.id, title: activeTitle(source.title, kind: source.kind), progress: 0.02, totalSize: 0, downloadedSize: 0
        )
        let run = UUID()
        batchRuns[source.id] = run
        Task {
            // Cancelled, or another server became active: the walk ends without a result.
            guard let listing = await DownloadListWalker.collect(
                limit: limit, pageSize: 200, isCurrent: { self.batchRuns[source.id] == run }, page: page
            ) else { return }
            let existing = self.galleryDownloads.firstIndex { $0.id == source.id }
            let known = Set(existing.map { self.galleryDownloads[$0].images.map(\.id) } ?? [])
            let fresh = listing.items.filter { !known.contains($0.id) }.compactMap(self.pendingItem(for:))
            if !listing.isComplete { self.notifyIncompleteList(isEmpty: fresh.isEmpty) }
            guard !fresh.isEmpty else {
                self.batchRuns.removeValue(forKey: source.id)
                self.activeDownloads.removeValue(forKey: source.id)
                guard listing.isComplete else { return }
                if let existing {
                    self.galleryDownloads[existing].serverImageCount = listing.total
                    self.saveGalleryMetadata()
                    self.notifyDownload(tr("already_up_to_date"), icon: "checkmark.circle")
                } else {
                    self.notifyDownload(source.emptyMessage, icon: "exclamationmark.triangle.fill", isError: true)
                }
                return
            }
            self.runNewBatch(PendingImageBatch(
                id: source.id,
                title: source.title,
                studioName: source.studioName,
                performerNames: source.performerNames,
                kind: source.kind,
                serverImageCount: listing.total,
                items: fresh
            ))
        }
    }

    private func activeTitle(_ title: String?, kind: DownloadedGallery.Kind) -> String {
        if let title, !title.isEmpty { return title }
        return kind == .image ? tr("image") : tr("gallery")
    }

    private func pendingItem(for image: StashImage) -> PendingImageBatch.Item? {
        guard let url = image.imageURL else { return nil }
        let ext = String((image.fileExtension ?? "").lowercased().filter { $0.isLetter || $0.isNumber }.prefix(5))
        return PendingImageBatch.Item(
            id: image.id,
            url: urlByRemovingApiKeyQuery(url),
            fileExtension: ext.isEmpty ? "jpg" : ext,
            title: image.downloadTitle,
            createdAt: image.createdAt,
            isVideo: image.isVideo,
            performerNames: (image.performers ?? []).map(\.name),
            tagNames: (image.tags ?? []).map(\.name)
        )
    }

    // MARK: - Fetching the images

    private func runNewBatch(_ batch: PendingImageBatch) {
        setPendingBatch(batch)
        runImageBatch(batch)
    }

    /// Downloads each image sequentially. Sequential on purpose: a gallery can hold hundreds of
    /// files and parallel requests would swamp the Stash server. Files already there are kept,
    /// so a batch continues where the last run of the app ended.
    func runImageBatch(_ batch: PendingImageBatch) {
        let run = UUID()
        batchRuns[batch.id] = run
        var active = activeDownloads[batch.id] ?? ActiveDownload(
            id: batch.id, title: activeTitle(batch.title, kind: batch.kind), progress: 0.02, totalSize: 0, downloadedSize: 0
        )
        active.totalUnits = batch.items.count
        activeDownloads[batch.id] = active
        let folder = batchFolder(batch.id)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        Task {
            var stored: [DownloadedGalleryImage] = []
            for (index, item) in batch.items.enumerated() {
                let arrived = await self.fetchImage(item, of: batch, run: run, into: folder)
                guard self.batchRuns[batch.id] == run else { return }
                if arrived {
                    stored.append(await self.storedImage(item, of: batch, in: folder))
                    guard self.batchRuns[batch.id] == run else { return }
                }
                if var active = self.activeDownloads[batch.id] {
                    active.progress = max(0.02, Double(index + 1) / Double(batch.items.count))
                    active.completedUnits = index + 1
                    let file = folder.appendingPathComponent(item.fileName)
                    active.downloadedSize += (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int64) ?? 0
                    self.activeDownloads[batch.id] = active
                }
            }
            self.finishBatch(batch, stored: stored)
        }
    }

    /// True once the file lies in the folder. A broken transfer is tried a second time.
    private func fetchImage(_ item: PendingImageBatch.Item, of batch: PendingImageBatch, run: UUID, into folder: URL) async -> Bool {
        if FileManager.default.fileExists(atPath: folder.appendingPathComponent(item.fileName).path) { return true }
        for attempt in 1...2 {
            if attempt > 1 { try? await Task.sleep(for: .seconds(2)) }
            guard batchRuns[batch.id] == run else { return false }
            let tag = DownloadTransferTag(
                kind: .image, server: storeServerKey, entry: batch.id,
                path: "\(storeServerKey)/\(folder.lastPathComponent)/\(item.fileName)"
            )
            imageTransfers[batch.id] = tag.token
            let arrived = await withCheckedContinuation { continuation in
                imageWaiters[tag.token] = continuation
                transfer(item.url, tag: tag)
            }
            if arrived { return true }
        }
        return false
    }

    private func storedImage(_ item: PendingImageBatch.Item, of batch: PendingImageBatch, in folder: URL) async -> DownloadedGalleryImage {
        let thumbName = "\(item.id)_thumb.jpg"
        let thumbnail = folder.appendingPathComponent(thumbName)
        var hasThumbnail = FileManager.default.fileExists(atPath: thumbnail.path)
        if !hasThumbnail {
            hasThumbnail = await Self.makeThumbnail(from: folder.appendingPathComponent(item.fileName), isVideo: item.isVideo, to: thumbnail)
        }
        return DownloadedGalleryImage(
            id: item.id,
            localPath: "\(folder.lastPathComponent)/\(item.fileName)",
            title: item.title,
            createdAt: item.createdAt,
            isVideo: item.isVideo,
            thumbnailPath: hasThumbnail ? "\(folder.lastPathComponent)/\(thumbName)" : nil,
            performerNames: item.performerNames,
            tagNames: item.tagNames
        )
    }

    private func finishBatch(_ batch: PendingImageBatch, stored: [DownloadedGalleryImage]) {
        batchRuns.removeValue(forKey: batch.id)
        imageTransfers.removeValue(forKey: batch.id)
        activeDownloads.removeValue(forKey: batch.id)
        let existing = galleryDownloads.firstIndex { $0.id == batch.id }
        guard !stored.isEmpty else {
            removePendingBatch(id: batch.id)
            if existing == nil { try? FileManager.default.removeItem(at: batchFolder(batch.id)) }
            notifyDownload(tr("error_download"), icon: "exclamationmark.triangle.fill", isError: true)
            return
        }
        if let existing {
            // Newest first, matching the fetch order.
            let known = Set(galleryDownloads[existing].images.map(\.id))
            galleryDownloads[existing].images.insert(contentsOf: stored.filter { !known.contains($0.id) }, at: 0)
            galleryDownloads[existing].downloadDate = Date()
            galleryDownloads[existing].serverImageCount = batch.serverImageCount
        } else {
            let entry = DownloadedGallery(
                id: batch.id,
                title: batch.title,
                studioName: batch.studioName,
                performerNames: batch.performerNames,
                downloadDate: Date(),
                localCoverPath: stored.first?.thumbnailPath ?? stored.first?.localPath,
                images: stored,
                isSingleImage: batch.kind == .image,
                sourceKind: batch.kind.rawValue,
                serverImageCount: batch.serverImageCount
            )
            galleryDownloads.insert(entry, at: batch.id.hasPrefix("filter-") ? 0 : galleryDownloads.count)
        }
        // The entry first: an exit in between then only repeats finished work.
        saveGalleryMetadata()
        removePendingBatch(id: batch.id)

        if stored.count < batch.items.count {
            notifyDownload(
                tr("downloaded_arg_of_arg_images_sync_rest", stored.count, batch.items.count),
                icon: "exclamationmark.triangle.fill", isError: true
            )
        } else if batch.kind == .image {
            notifyDownload(tr("image_downloaded"), icon: "checkmark.circle.fill")
        } else if batch.id.hasPrefix("filter-") {
            notifyDownload(tr("added_arg_image_s_from", stored.count, batch.title ?? ""), icon: "checkmark.circle.fill")
        } else {
            let key = existing == nil ? "downloaded_arg_image_s" : "added_arg_new_image_s"
            notifyDownload(tr(key, stored.count), icon: "checkmark.circle.fill")
        }
    }

    func updateImageSpeed(_ tag: DownloadTransferTag, written: Int64) {
        guard imageTransfers[tag.entry] == tag.token, var active = activeDownloads[tag.entry] else { return }
        active.speed = sampleSpeed(id: tag.entry, written: active.downloadedSize + written)
        activeDownloads[tag.entry] = active
    }

    // MARK: - Titles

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

        let generation = storeGeneration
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
                guard self.storeGeneration == generation else { return }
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
}
#endif
