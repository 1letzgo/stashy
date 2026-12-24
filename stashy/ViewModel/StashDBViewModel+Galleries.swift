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
            currentGallerySortOption = sortBy
            currentGallerySearchQuery = searchQuery
            currentGalleryFilter = filter
            currentGalleryLiveFilter = liveFilter ?? [:]
            galleries = []
            totalGalleries = 0
            hasMoreGalleries = true
            restartList(galleryCatalogList)
        }

        loadListPage(
            galleryCatalogList,
            PagedListRequest(
                query: GraphQLQueries.queryWithFragments("findGalleries"),
                filterKey: "gallery_filter",
                criteria: criteria(saved: currentGalleryFilter, live: currentGalleryLiveFilter),
                sort: currentGallerySortOption,
                randomSeed: .galleries,
                search: currentGallerySearchQuery,
                perPage: 20,
                failureText: tr("error_load_galleries")
            ),
            isInitialLoad: isInitialLoad,
            answer: { (response: GalleriesResponse) in response.data.map { ($0.findGalleries.galleries, $0.findGalleries.count) } }
        )
    }

    func loadMoreGalleries(searchQuery: String = "") {
        // The next page keeps the search the list was started with.
        fetchGalleries(isInitialLoad: false)
    }

    // MARK: - Images of a gallery

    private var galleryImageList: PagedList<StashImage> {
        PagedList(items: \.galleryImages, total: \.totalGalleryImages, page: \.currentGalleryImagePage,
                  hasMore: \.hasMoreGalleryImages, isLoading: \.isLoadingGalleryImages)
    }

    func fetchGalleryImages(galleryId: String, sortBy: ImageSortOption = .dateDesc, isInitialLoad: Bool = true, filter: SavedFilter? = nil, liveFilter: [String: Any]? = nil) {
        AppLog.debug("🖼️ fetchGalleryImages called for gallery: \(galleryId), sortBy: \(sortBy.rawValue), isInitialLoad: \(isInitialLoad)")
        currentGalleryImageSortOption = sortBy
        if isInitialLoad {
            galleryImagesActiveGalleryId = galleryId
            galleryImagesActiveFilter = filter
            galleryImagesActiveLive = liveFilter ?? [:]
            galleryImages = []
            totalGalleryImages = 0
            restartList(galleryImageList)
        }

        loadImagePage(
            galleryImageList,
            isInitialLoad: isInitialLoad,
            criteria: mergeDetailScopeWithSavedAndLiveFilters(
                scope: ["galleries": ["value": [galleryImagesActiveGalleryId], "modifier": "INCLUDES"]],
                saved: galleryImagesActiveFilter,
                live: galleryImagesActiveLive
            ),
            sort: sortBy
        )
    }

    func loadMoreGalleryImages(galleryId: String) {
        fetchGalleryImages(galleryId: galleryId, sortBy: currentGalleryImageSortOption, isInitialLoad: false)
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
        guard let bodyString = Self.requestBody(query, variables) else {
            completion([])
            return
        }
        performGraphQLQuery(query: bodyString) { (response: GalleryImagesResponse?) in
            completion(response?.data?.findImages.images ?? [])
        }
    }
}
