//
//  StashDBViewModel+Images.swift
//  stashy
//

import SwiftUI
import Combine

extension StashDBViewModel {
    private func imagesCriteriaKey(sortBy: ImageSortOption, filter: SavedFilter?, staticPathFilter: Bool, performerId: String?, liveFilter: [String: Any]?) -> String {
        feedCriteriaKey([
            "images", sortBy.sortField, sortBy.direction, filter?.id,
            staticPathFilter ? "static" : nil, performerId,
            currentImageSearchQuery, liveFilterKey(liveFilter)
        ])
    }

    /// The loaded list already answers these criteria (switching back to Feeds › Pics).
    func hasImagesLoaded(sortBy: ImageSortOption, filter: SavedFilter?, staticPathFilter: Bool, performerId: String?, liveFilter: [String: Any]?) -> Bool {
        !allImages.isEmpty && imagesLoadedKey == imagesCriteriaKey(
            sortBy: sortBy, filter: filter, staticPathFilter: staticPathFilter, performerId: performerId, liveFilter: liveFilter
        )
    }

    func fetchImages(sortBy: ImageSortOption = .dateDesc, isInitialLoad: Bool = true, filter: SavedFilter? = nil, staticPathFilter: Bool = false, performerId: String? = nil, liveFilter: [String: Any]? = nil) {
        AppLog.debug("🖼️ fetchImages called, sortBy: \(sortBy.rawValue), isInitialLoad: \(isInitialLoad)")

        if isInitialLoad {
            let key = imagesCriteriaKey(sortBy: sortBy, filter: filter, staticPathFilter: staticPathFilter, performerId: performerId, liveFilter: liveFilter)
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
        var variables: [String: Any] = [
            "filter": findFilter(page: page, perPage: perPage, sort: sortBy, randomSeed: .images, search: currentImageSearchQuery)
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

        var imageFilter = savedCriteria(currentImageFilter)
        if imageStaticPathFilter { imageFilter.merge(staticFilter) { _, new in new } }
        // StashLine: a tapped performer.
        if let performerId = imagePerformerIdFilter {
            imageFilter["performers"] = ["value": [performerId], "modifier": "INCLUDES"]
        }
        if !currentImageLiveFilter.isEmpty {
            imageFilter = sanitizeFilter(imageFilter.merging(currentImageLiveFilter) { _, live in live })
        }
        if !imageFilter.isEmpty { variables["image_filter"] = imageFilter }

        guard let bodyString = Self.requestBody(query, variables) else {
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
                        self.imagesLoadedKey = self.imagesInitialInflightKey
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
