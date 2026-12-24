//
//  StashDBViewModel+Images.swift
//  stashy
//

import SwiftUI
import Combine

extension StashDBViewModel {
    func fetchImages(sortBy: ImageSortOption = .dateDesc, isInitialLoad: Bool = true, filter: SavedFilter? = nil, staticPathFilter: Bool = false, performerId: String? = nil, liveFilter: [String: Any]? = nil) {
        AppLog.debug("🖼️ fetchImages called, sortBy: \(sortBy.rawValue), isInitialLoad: \(isInitialLoad)")

        if isInitialLoad {
            let key = feedCriteriaKey([
                "images", sortBy.sortField, sortBy.direction, filter?.id,
                staticPathFilter ? "static" : nil, performerId,
                currentImageSearchQuery, liveFilterKey(liveFilter)
            ])
            if imagesInitialInflightKey == key, isLoadingImages {
                AppLog.debug("📥 fetchImages: identical initial fetch already in flight — skipping")
                return
            }
            imagesInitialInflightKey = key
            imagesFetchGeneration += 1
            currentImagePage = 1
            allImages = []
            totalImages = 0
            isLoadingImages = true
            currentImageFilter = filter
            imageStaticPathFilter = staticPathFilter
            imagePerformerIdFilter = performerId
            currentImageLiveFilter = liveFilter ?? [:]
        } else {
            isLoadingImages = true
        }

        // Nur Bildlisten-spezifischen Fehler zurücksetzen — `errorMessage` nicht anfassen (paralleles `fetchSavedFilters`).
        imageFindListError = nil

        currentImageSortOption = sortBy
        let page = isInitialLoad ? 1 : currentImagePage + 1
        let requestGeneration = imagesFetchGeneration

        let query = GraphQLQueries.queryWithFragments("findImages")

        let perPage = 100
        var filterDict: [String: Any] = [
            "page": page,
            "per_page": perPage,
            "sort": sortBy.sortField == "random" ? randomSort(.images) : sortBy.sortField,
            "direction": sortBy.direction
        ]
        if !currentImageSearchQuery.isEmpty {
            filterDict["q"] = currentImageSearchQuery
        }

        var variables: [String: Any] = [
            "filter": filterDict
        ]

        // Static path filter: exclude animated/video types (for StashLine mode)
        let includeGifs = UserDefaults.standard.object(forKey: "stashline_include_gifs") as? Bool ?? false
        let staticExtensions = includeGifs ? "jpg|jpeg|png|webp|gif" : "jpg|jpeg|png|webp"
        let staticFilter: [String: Any] = [
            "path": [
                "value": "(?i)\\.(\(staticExtensions))$",
                "modifier": "MATCHES_REGEX"
            ]
        ]

        // Performer filter (StashLine performer tap)
        var performerFilter: [String: Any] = [:]
        if let pid = imagePerformerIdFilter {
            performerFilter["performers"] = ["value": [pid], "modifier": "INCLUDES"]
        }

        if let savedFilter = currentImageFilter {
            if let dict = savedFilter.filterDict {
                var sanitized = sanitizeFilter(dict)
                if imageStaticPathFilter { sanitized.merge(staticFilter) { _, new in new } }
                sanitized.merge(performerFilter) { _, new in new }
                AppLog.debug("🔍 Image Filter sanitized: \(sanitized)")
                variables["image_filter"] = sanitized
            } else if let obj = savedFilter.object_filter {
                if let objDict = obj.value as? [String: Any] {
                    var sanitized = sanitizeFilter(objDict)
                    if imageStaticPathFilter { sanitized.merge(staticFilter) { _, new in new } }
                    sanitized.merge(performerFilter) { _, new in new }
                    AppLog.debug("🔍 Image Object Filter sanitized: \(sanitized)")
                    variables["image_filter"] = sanitized
                } else {
                    variables["image_filter"] = obj.value
                }
            }
        } else {
            var combined: [String: Any] = performerFilter
            if imageStaticPathFilter { combined.merge(staticFilter) { _, new in new } }
            if !combined.isEmpty { variables["image_filter"] = combined }
        }

        if !currentImageLiveFilter.isEmpty {
            if var imgf = variables["image_filter"] as? [String: Any] {
                imgf.merge(currentImageLiveFilter) { _, new in new }
                variables["image_filter"] = sanitizeFilter(imgf)
            } else {
                variables["image_filter"] = sanitizeFilter(currentImageLiveFilter)
            }
        }
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            DispatchQueue.main.async {
                self.isLoadingImages = false
                let msg = tr("error_load_images")
                self.imageFindListError = msg
                self.errorMessage = msg
            }
            return
        }
        
        performGraphQLQuery(query: bodyString, clearsGlobalErrorMessageOnStart: false) { (response: GalleryImagesResponse?) in
            if let result = response?.data?.findImages {
                DispatchQueue.main.async {
                    guard requestGeneration == self.imagesFetchGeneration else { return }
                    if isInitialLoad {
                        self.imagesInitialInflightKey = nil
                        self.allImages = result.images
                        self.totalImages = result.count
                    } else {
                        let existingIds = Set(self.allImages.map(\.id))
                        let newImages = result.images.filter { !existingIds.contains($0.id) }
                        self.allImages.append(contentsOf: newImages)
                    }
                    
                    self.hasMoreImages = result.images.count == perPage
                    self.currentImagePage = page
                    self.isLoadingImages = false
                    self.errorMessage = nil
                    self.imageFindListError = nil
                }
            } else {
                DispatchQueue.main.async {
                    guard requestGeneration == self.imagesFetchGeneration else { return }
                    if isInitialLoad { self.imagesInitialInflightKey = nil }
                    self.isLoadingImages = false
                    let msg = self.errorMessage ?? tr("error_load_images")
                    self.imageFindListError = msg
                    if self.errorMessage == nil {
                        self.errorMessage = msg
                    }
                }
            }
        }
    }
    
    func loadMoreImages() {
        if !isLoadingImages && hasMoreImages {
            fetchImages(sortBy: currentImageSortOption, isInitialLoad: false, filter: currentImageFilter, staticPathFilter: imageStaticPathFilter, performerId: imagePerformerIdFilter)
        }
    }

    func deleteImage(imageId: String, completion: @escaping (Bool) -> Void) {
        guard let config = ServerConfigManager.shared.loadConfig(),
              config.hasValidConfig else {
            completion(false)
            return
        }

        // 1) Fetch file IDs for the image (so we can delete files like scenes do).
        //    Stash rescans will re-import the file if we only destroy the DB entity.
        let fileIdsQuery = """
        {
          "query": "query { findImage(id: \\"\(imageId)\\") { visual_files { ... on BaseFile { id } } } }"
        }
        """

        // 2) Destroy the image record
        let destroyMutation = """
        {
          "query": "mutation { imageDestroy(input: { id: \\"\(imageId)\\" }) }"
        }
        """

        AppLog.debug("🗑️ IMAGE DELETE: Deleting image + files \(imageId)")
        performGraphQLMutationSilent(query: fileIdsQuery) { [weak self] preResult in
            let fileIds: [String] = {
                guard
                    let preResult,
                    let data = preResult["data"]?.value as? [String: Any],
                    let findImage = data["findImage"] as? [String: Any],
                    let visualFiles = findImage["visual_files"] as? [[String: Any]]
                else { return [] }

                return visualFiles.compactMap { $0["id"] as? String }
            }()

            self?.performGraphQLMutationSilent(query: destroyMutation) { [weak self] result in
                guard
                    let result,
                    let data = result["data"]?.value as? [String: Any],
                    data["imageDestroy"] != nil
                else {
                    AppLog.error("❌ IMAGE DELETE: Failed for image \(imageId)")
                    completion(false)
                    return
                }

                self?.removeImage(id: imageId)

                // Post notification so other views can update
                NotificationCenter.default.post(
                    name: NSNotification.Name("ImageDeleted"),
                    object: nil,
                    userInfo: ["imageId": imageId]
                )

                // 3) Delete the underlying files (best-effort; DB entity is already gone)
                guard let self, !fileIds.isEmpty else {
                    AppLog.debug("✅ IMAGE DELETE: Success for image \(imageId) (no files to delete)")
                    completion(true)
                    return
                }

                self.deleteSceneFiles(fileIds: fileIds, config: config) { success in
                    if success {
                        AppLog.debug("✅ IMAGE DELETE: Deleted files for image \(imageId)")
                    } else {
                        AppLog.error("⚠️ IMAGE DELETE: Image destroyed but file deletion failed for \(imageId)")
                    }
                    completion(true)
                }
            }
        }
    }
}
