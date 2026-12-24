//
//  StashDBViewModel+DetailGalleries.swift
//  stashy
//

import Foundation

extension StashDBViewModel {
    func fetchPerformerGalleries(performerId: String, sortBy: GallerySortOption = .dateDesc, isInitialLoad: Bool = true, filter: SavedFilter? = nil, liveFilter: [String: Any]? = nil) {
        if isInitialLoad {
            currentPerformerGalleryPage = 1
            currentPerformerGallerySortOption = sortBy
            currentPerformerGalleryFilter = filter
            currentPerformerGalleryLive = liveFilter ?? [:]
            // performerGalleries = []
            totalPerformerGalleries = 0
            isLoadingPerformerGalleries = true
            hasMorePerformerGalleries = true
            errorMessage = nil
        } else {
            isLoadingMorePerformerGalleries = true
        }
        
        let page = isInitialLoad ? 1 : currentPerformerGalleryPage + 1
        
        // Sort Logic
        let sortByToUse = isInitialLoad ? sortBy : currentPerformerGallerySortOption
        let sortField = sortByToUse.sortField == "random" ? randomSort(.galleries) : sortByToUse.sortField
        let sortDirection = sortByToUse.direction
        
        // Find galleries with performer filter
        let query = GraphQLQueries.queryWithFragments("findGalleries")
        let scope: [String: Any] = [
            "performers": [
                "value": [performerId],
                "modifier": "INCLUDES"
            ]
        ]
        let effSaved = isInitialLoad ? filter : currentPerformerGalleryFilter
        let effLive = isInitialLoad ? (liveFilter ?? [:]) : currentPerformerGalleryLive
        let galleryFilterMerged = mergeDetailScopeWithSavedAndLiveFilters(
            scope: scope,
            saved: effSaved,
            live: effLive.isEmpty ? nil : effLive
        )
        
        let variables: [String: Any] = [
            "filter": [
                "page": page,
                "per_page": 20,
                "sort": sortField,
                "direction": sortDirection
            ],
            "gallery_filter": galleryFilterMerged
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            DispatchQueue.main.async {
                self.isLoadingPerformerGalleries = false
                self.isLoadingMorePerformerGalleries = false
                self.hasMorePerformerGalleries = false
            }
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: GalleriesResponse?) in
            if let result = response?.data?.findGalleries {
                DispatchQueue.main.async {
                    if isInitialLoad {
                        self.performerGalleries = result.galleries
                        self.totalPerformerGalleries = result.count
                        self.errorMessage = nil // Clear error on success
                    } else {
                        self.performerGalleries.append(contentsOf: result.galleries)
                    }
                    
                    self.hasMorePerformerGalleries = result.galleries.count == 20
                    self.currentPerformerGalleryPage = page
                    self.isLoadingPerformerGalleries = false
                    self.isLoadingMorePerformerGalleries = false
                }
            } else {
                DispatchQueue.main.async {
                    self.isLoadingPerformerGalleries = false
                    self.isLoadingMorePerformerGalleries = false
                    self.hasMorePerformerGalleries = false
                }
            }
        }
    }
    
    func loadMorePerformerGalleries(performerId: String) {
        if !isLoadingPerformerGalleries && hasMorePerformerGalleries {
            fetchPerformerGalleries(performerId: performerId, sortBy: currentPerformerGallerySortOption, isInitialLoad: false)
        }
    }
    
    func fetchStudioGalleries(studioId: String, sortBy: GallerySortOption = .dateDesc, isInitialLoad: Bool = true, filter: SavedFilter? = nil, liveFilter: [String: Any]? = nil) {
        if isInitialLoad {
            currentStudioGalleryPage = 1
            currentStudioGallerySortOption = sortBy
            currentStudioGalleryFilter = filter
            currentStudioGalleryLive = liveFilter ?? [:]
            totalStudioGalleries = 0
            isLoadingStudioGalleries = true
            hasMoreStudioGalleries = true
        } else {
            isLoadingStudioGalleries = true
        }
        errorMessage = nil
        
        let page = isInitialLoad ? 1 : currentStudioGalleryPage + 1
        
        // Sort Logic
        let sortByToUse = isInitialLoad ? sortBy : currentStudioGallerySortOption
        let sortField = sortByToUse.sortField == "random" ? randomSort(.galleries) : sortByToUse.sortField
        let sortDirection = sortByToUse.direction
        
        // Find galleries with studio filter
        let query = GraphQLQueries.queryWithFragments("findGalleries")
        let scope: [String: Any] = [
            "studios": [
                "value": [studioId],
                "modifier": "INCLUDES",
                "depth": StudioCountsStore.contentDepth
            ]
        ]
        let effSaved = isInitialLoad ? filter : currentStudioGalleryFilter
        let effLive = isInitialLoad ? (liveFilter ?? [:]) : currentStudioGalleryLive
        let galleryFilterMerged = mergeDetailScopeWithSavedAndLiveFilters(
            scope: scope,
            saved: effSaved,
            live: effLive.isEmpty ? nil : effLive
        )
        
        let variables: [String: Any] = [
            "filter": [
                "page": page,
                "per_page": 20,
                "sort": sortField,
                "direction": sortDirection
            ],
            "gallery_filter": galleryFilterMerged
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            return
        }
        performGraphQLQuery(query: bodyString) { (response: GalleriesResponse?) in
            if let result = response?.data?.findGalleries {
    
                DispatchQueue.main.async {
                    if isInitialLoad {
                        self.studioGalleries = result.galleries
                        self.totalStudioGalleries = result.count
                        self.errorMessage = nil // Clear error on success
                    } else {
                        self.studioGalleries.append(contentsOf: result.galleries)
                    }
                    
                    self.hasMoreStudioGalleries = result.galleries.count == 20
                    self.currentStudioGalleryPage = page
                    self.isLoadingStudioGalleries = false
                }
            } else {
                DispatchQueue.main.async {
                    self.isLoadingStudioGalleries = false
                }
            }
        }
    }
    
    func loadMoreStudioGalleries(studioId: String) {
        if !isLoadingStudioGalleries && hasMoreStudioGalleries {
            fetchStudioGalleries(studioId: studioId, sortBy: currentStudioGallerySortOption, isInitialLoad: false)
        }
    }
    
    func fetchGroupGalleries(groupId: String, sortBy: GallerySortOption = .dateDesc, isInitialLoad: Bool = true, filter: SavedFilter? = nil, liveFilter: [String: Any]? = nil) {
        if isInitialLoad {
            currentGroupGalleryPage = 1
            currentGroupGallerySortOption = sortBy
            currentGroupGalleryFilter = filter
            currentGroupGalleryLive = liveFilter ?? [:]
            groupGalleries = []
            totalGroupGalleries = 0
            isLoadingGroupGalleries = true
            hasMoreGroupGalleries = true
        } else {
            isLoadingMoreGroupGalleries = true
        }
        
        let page = isInitialLoad ? 1 : currentGroupGalleryPage + 1
        
        let sortByToUse = isInitialLoad ? sortBy : currentGroupGallerySortOption
        let scope: [String: Any] = [
            "groups": [
                "value": [groupId],
                "modifier": "INCLUDES"
            ]
        ]
        let effSaved = isInitialLoad ? filter : currentGroupGalleryFilter
        let effLive = isInitialLoad ? (liveFilter ?? [:]) : currentGroupGalleryLive
        let galleryFilterMerged = mergeDetailScopeWithSavedAndLiveFilters(
            scope: scope,
            saved: effSaved,
            live: effLive.isEmpty ? nil : effLive
        )
        let variables: [String: Any] = [
            "filter": [
                "page": page,
                "per_page": 20,
                "sort": sortByToUse.sortField == "random" ? randomSort(.galleries) : sortByToUse.sortField,
                "direction": sortByToUse.direction
            ],
            "gallery_filter": galleryFilterMerged
        ]
        
        let query = GraphQLQueries.queryWithFragments("findGalleries")
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: GalleriesResponse?) in
            if let result = response?.data?.findGalleries {
                DispatchQueue.main.async {
                    if isInitialLoad {
                        self.groupGalleries = result.galleries
                        self.totalGroupGalleries = result.count
                        self.isLoadingGroupGalleries = false
                    } else {
                        self.groupGalleries.append(contentsOf: result.galleries)
                        self.isLoadingMoreGroupGalleries = false
                    }
                    self.hasMoreGroupGalleries = result.galleries.count == 20
                    self.currentGroupGalleryPage = page
                }
            } else {
                DispatchQueue.main.async {
                    self.isLoadingGroupGalleries = false
                    self.isLoadingMoreGroupGalleries = false
                }
            }
        }
    }
    
    func loadMoreGroupGalleries(groupId: String) {
        guard !isLoadingMoreGroupGalleries && hasMoreGroupGalleries else { return }
        fetchGroupGalleries(groupId: groupId, sortBy: currentGroupGallerySortOption, isInitialLoad: false)
    }
    
    func fetchTagGalleries(tagId: String, sortBy: GallerySortOption = .dateDesc, isInitialLoad: Bool = true, filter: SavedFilter? = nil, liveFilter: [String: Any]? = nil) {
        if isInitialLoad {
            currentTagGalleryPage = 1
            currentTagGallerySortOption = sortBy
            currentTagGalleryFilter = filter
            currentTagGalleryLive = liveFilter ?? [:]
            // tagGalleries = []
            totalTagGalleries = 0
            isLoadingTagGalleries = true
            hasMoreTagGalleries = true
            errorMessage = nil
        } else {
            isLoadingMoreTagGalleries = true
        }
        
        let page = isInitialLoad ? 1 : currentTagGalleryPage + 1
        let sortByToUse = isInitialLoad ? sortBy : currentTagGallerySortOption
        let sortField = sortByToUse.sortField == "random" ? randomSort(.galleries) : sortByToUse.sortField
        let sortDirection = sortByToUse.direction
        let query = GraphQLQueries.queryWithFragments("findGalleries")
        let scope: [String: Any] = [
            "tags": [
                "value": [tagId],
                "modifier": "INCLUDES",
                "depth": TagHierarchy.contentDepth
            ]
        ]
        let effSaved = isInitialLoad ? filter : currentTagGalleryFilter
        let effLive = isInitialLoad ? (liveFilter ?? [:]) : currentTagGalleryLive
        let galleryFilterMerged = mergeDetailScopeWithSavedAndLiveFilters(
            scope: scope,
            saved: effSaved,
            live: effLive.isEmpty ? nil : effLive
        )
        
        let variables: [String: Any] = [
            "filter": [
                "page": page,
                "per_page": 20,
                "sort": sortField,
                "direction": sortDirection
            ],
            "gallery_filter": galleryFilterMerged
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: GalleriesResponse?) in
            if let result = response?.data?.findGalleries {
                DispatchQueue.main.async {
                    if isInitialLoad {
                        self.tagGalleries = result.galleries
                        self.totalTagGalleries = result.count
                        self.errorMessage = nil // Clear error on success
                    } else {
                        self.tagGalleries.append(contentsOf: result.galleries)
                    }
                    
                    self.hasMoreTagGalleries = result.galleries.count == 20
                    self.currentTagGalleryPage = page
                    self.isLoadingTagGalleries = false
                    self.isLoadingMoreTagGalleries = false
                }
            } else {
                DispatchQueue.main.async {
                    self.isLoadingTagGalleries = false
                    self.isLoadingMoreTagGalleries = false
                }
            }
        }
    }
    
    func loadMoreTagGalleries(tagId: String) {
        if !isLoadingTagGalleries && !isLoadingMoreTagGalleries && hasMoreTagGalleries {
            fetchTagGalleries(tagId: tagId, sortBy: currentTagGallerySortOption, isInitialLoad: false)
        }
    }
}
