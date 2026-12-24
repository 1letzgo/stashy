//
//  StashDBViewModel+Galleries.swift
//  stashy
//

import SwiftUI
import Combine

extension StashDBViewModel {
    // MARK: - Galleries
    
    func fetchGalleries(sortBy: GallerySortOption = .dateDesc, searchQuery: String = "", isInitialLoad: Bool = true, filter: SavedFilter? = nil, liveFilter: [String: Any]? = nil) {
        if isInitialLoad {
            currentGalleryPage = 1
            galleries = []
            totalGalleries = 0
            isLoadingGalleries = true
            galleriesFetchGeneration += 1
            hasMoreGalleries = true
            currentGallerySortOption = sortBy
            currentGalleryFilter = filter
            currentGallerySearchQuery = searchQuery
            currentGalleryLiveFilter = liveFilter ?? [:]
        } else {
            isLoadingGalleries = true
        }
        
        errorMessage = nil
        let page = isInitialLoad ? 1 : currentGalleryPage + 1
        
        loadGalleriesPage(page: page, sortBy: currentGallerySortOption, searchQuery: currentGallerySearchQuery, isInitialLoad: isInitialLoad, filter: currentGalleryFilter)
    }
    
    private func loadGalleriesPage(page: Int, sortBy: GallerySortOption, searchQuery: String = "", isInitialLoad: Bool = true, filter: SavedFilter? = nil) {
        let generation = galleriesFetchGeneration
        var galleryFilter: [String: Any] = [:]
        
        // Use saved filter if provided
        if let savedFilter = filter {
            if let dict = savedFilter.filterDict {
                AppLog.debug("🔍 Gallery filter (filterDict) RAW: \(dict)")
                galleryFilter = sanitizeFilter(dict)
                AppLog.debug("🔍 Gallery filter (filterDict) sanitized: \(galleryFilter)")
            } else if let obj = savedFilter.object_filter, let objDict = obj.value as? [String: Any] {
                AppLog.debug("🔍 Gallery filter (object_filter) RAW: \(objDict)")
                galleryFilter = sanitizeFilter(objDict)
                AppLog.debug("🔍 Gallery filter (object_filter) sanitized: \(galleryFilter)")
            }
        }
        
        let mergedGalleryFilter = sanitizeFilter(
            currentGalleryLiveFilter.isEmpty
                ? galleryFilter
                : galleryFilter.merging(currentGalleryLiveFilter) { _, new in new }
        )
        
        // Variables for GraphQL - search query goes in FindFilterType, not GalleryFilterType
        var filterParams: [String: Any] = [
            "page": page,
            "per_page": 20,
            "sort": sortBy.sortField == "random" ? randomSort(.galleries) : sortBy.sortField,
            "direction": sortBy.direction
        ]
        
        // Add search query to FindFilterType (not gallery_filter)
        if !searchQuery.isEmpty {
            filterParams["q"] = searchQuery
        }
        
        let variables: [String: Any] = [
            "filter": filterParams,
            "gallery_filter": mergedGalleryFilter
        ]
        
        let query = GraphQLQueries.queryWithFragments("findGalleries")
        
        let body: [String: Any] = [
            "query": query,
            "variables": variables
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            AppLog.error("❌ Error: Could not serialize Galleries request body")
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: GalleriesResponse?) in
            if let result = response?.data?.findGalleries {
                DispatchQueue.main.async {
                    guard generation == self.galleriesFetchGeneration else { return }
                    if isInitialLoad {
                        self.galleries = result.galleries
                        self.totalGalleries = result.count
                    } else {
                        self.galleries.append(contentsOf: result.galleries)
                    }
                    
                    self.hasMoreGalleries = result.galleries.count == 20 // Assuming per_page 20
                    self.currentGalleryPage = page
                    self.isLoadingGalleries = false
                    
                    if isInitialLoad {
                        self.errorMessage = nil
                    }
                }
            } else {
                DispatchQueue.main.async {
                    guard generation == self.galleriesFetchGeneration else { return }
                    self.isLoadingGalleries = false
                    self.errorMessage = tr("error_load_galleries")
                }
            }
        }
    }
    
    func loadMoreGalleries(searchQuery: String = "") {
        if !isLoadingGalleries && hasMoreGalleries {
            // Use current state properties
            fetchGalleries(sortBy: currentGallerySortOption, searchQuery: currentGallerySearchQuery, isInitialLoad: false, filter: currentGalleryFilter)
        }
    }
    
    func fetchGalleryImages(galleryId: String, sortBy: ImageSortOption = .dateDesc, isInitialLoad: Bool = true, filter: SavedFilter? = nil, liveFilter: [String: Any]? = nil) {
        AppLog.debug("🖼️ fetchGalleryImages called for gallery: \(galleryId), sortBy: \(sortBy.rawValue), isInitialLoad: \(isInitialLoad)")
        
        if isInitialLoad {
            currentGalleryImagePage = 1
            galleryImages = []
            totalGalleryImages = 0
            isLoadingGalleryImages = true
            galleryImagesActiveGalleryId = galleryId
            galleryImagesActiveFilter = filter
            galleryImagesActiveLive = liveFilter ?? [:]
        } else {
            isLoadingGalleryImages = true
        }

        imageFindListError = nil
        
        currentGalleryImageSortOption = sortBy
        let page = isInitialLoad ? 1 : currentGalleryImagePage + 1
        
        let query = GraphQLQueries.queryWithFragments("findImages")
        let effGalleryId = isInitialLoad ? galleryId : galleryImagesActiveGalleryId
        let effFilter = isInitialLoad ? filter : galleryImagesActiveFilter
        let effLive = isInitialLoad ? (liveFilter ?? [:]) : galleryImagesActiveLive
        let scope: [String: Any] = [
            "galleries": [
                "value": [effGalleryId],
                "modifier": "INCLUDES"
            ]
        ]
        let imageFilterMerged = mergeDetailScopeWithSavedAndLiveFilters(scope: scope, saved: effFilter, live: effLive.isEmpty ? nil : effLive)
        
        let variables: [String: Any] = [
            "filter": [
                "page": page,
                "per_page": 40,
                "sort": sortBy.sortField == "random" ? randomSort(.images) : sortBy.sortField,
                "direction": sortBy.direction
            ],
            "image_filter": imageFilterMerged
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            DispatchQueue.main.async {
                self.isLoadingGalleryImages = false
                let msg = tr("error_load_images")
                self.imageFindListError = msg
                self.errorMessage = msg
            }
            return
        }
        
        performGraphQLQuery(query: bodyString, clearsGlobalErrorMessageOnStart: false) { (response: GalleryImagesResponse?) in
            if let result = response?.data?.findImages {
                DispatchQueue.main.async {
                    if isInitialLoad {
                        self.galleryImages = result.images
                        self.totalGalleryImages = result.count
                    } else {
                        self.galleryImages.append(contentsOf: result.images)
                    }
                    
                    self.hasMoreGalleryImages = result.images.count == 40
                    self.currentGalleryImagePage = page
                    self.isLoadingGalleryImages = false
                    self.errorMessage = nil
                    self.imageFindListError = nil
                }
            } else {
                DispatchQueue.main.async {
                    self.isLoadingGalleryImages = false
                    let msg = self.errorMessage ?? tr("error_load_images")
                    self.imageFindListError = msg
                    if self.errorMessage == nil {
                        self.errorMessage = msg
                    }
                }
            }
        }
    }
    
    func loadMoreGalleryImages(galleryId: String) {
        if !isLoadingGalleryImages && hasMoreGalleryImages {
            fetchGalleryImages(galleryId: galleryId, sortBy: currentGalleryImageSortOption, isInitialLoad: false)
        }
    }

    /// One-shot gallery image preview for scene detail strips (does not touch `galleryImages`).
    func fetchGalleryPreviewImages(galleryId: String, limit: Int = 30, completion: @escaping ([StashImage]) -> Void) {
        let query = GraphQLQueries.queryWithFragments("findImages")
        let variables: [String: Any] = [
            "filter": [
                "page": 1,
                "per_page": limit,
                "sort": "path",
                "direction": "ASC"
            ],
            "image_filter": [
                "galleries": [
                    "value": [galleryId],
                    "modifier": "INCLUDES"
                ]
            ]
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion([])
            return
        }
        performGraphQLQuery(query: bodyString) { (response: GalleryImagesResponse?) in
            completion(response?.data?.findImages.images ?? [])
        }
    }
}
