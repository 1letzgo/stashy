//
//  StashDBViewModel+Markers.swift
//  stashy
//

import Foundation

extension StashDBViewModel {
    func fetchSceneMarkers(sortBy: SceneMarkerSortOption = .createdAtDesc, searchQuery: String = "", filter: SavedFilter? = nil, liveFilter: [String: Any]? = nil) {
        let key = feedCriteriaKey([
            "markers", sortBy.sortField, sortBy.direction, searchQuery,
            filter?.id, liveFilterKey(liveFilter)
        ])
        if markersInitialInflightKey == key, isLoadingMarkers {
            AppLog.debug("📥 fetchSceneMarkers: identical initial fetch already in flight — skipping")
            return
        }
        markersInitialInflightKey = key

        markersFetchGeneration += 1
        currentMarkerPage = 1
        currentMarkerSortOption = sortBy
        currentMarkerSearchQuery = searchQuery
        currentMarkerFilter = filter
        currentMarkerLiveFilter = liveFilter ?? [:]
        hasMoreMarkers = true
        isLoadingMarkers = true
        isLoading = true // Set global loading for initial markers load

        loadMarkersPage(page: currentMarkerPage, sortBy: sortBy, searchQuery: searchQuery, fetchGeneration: markersFetchGeneration)
    }

    func loadMoreMarkers() {
        guard !isLoadingMarkers, hasMoreMarkers, feedAllowsLoadMore("markers") else { return }
        let page = currentMarkerPage + 1
        loadMarkersPage(page: page, sortBy: currentMarkerSortOption, searchQuery: currentMarkerSearchQuery, fetchGeneration: markersFetchGeneration)
    }

    private func loadMarkersPage(page: Int, sortBy: SceneMarkerSortOption, searchQuery: String = "", fetchGeneration: Int) {
        let isInitialLoad = (page == 1)
        if isInitialLoad {
            isLoading = true
        } else {
            isLoadingMarkers = true // Using isLoadingMarkers for pagination loading state
        }
        errorMessage = nil

        let query = GraphQLQueries.queryWithFragments("findSceneMarkers")
        
        var filterDict: [String: Any] = [
            "page": page,
            "per_page": markersPerPage,
            "sort": sortBy.sortField == "random" ? randomSort(.markers) : sortBy.sortField,
            "direction": sortBy.direction
        ]
        if !searchQuery.isEmpty {
            filterDict["q"] = searchQuery
        }
        
        var variables: [String: Any] = [
            "filter": filterDict
        ]
        
        var markerFilter: [String: Any] = [:]
        if let savedFilter = currentMarkerFilter {
            if let dict = savedFilter.filterDict {
                markerFilter = sanitizeFilter(dict, isMarker: true)
            } else if let obj = savedFilter.object_filter, let objDict = obj.value as? [String: Any] {
                markerFilter = sanitizeFilter(objDict, isMarker: true)
            }
        }
        if !currentMarkerLiveFilter.isEmpty {
            // Live filter layout: scene-level chips arrive under `scene_filter`, everything else
            // is a marker-level criterion from the criteria editor (SceneMarkerFilterType: `tags`
            // = the marker's tags, `scene_tags`, `performers`, `duration`, …). All of it used to be
            // nested into `scene_filter`, so "Tags: Titjob" filtered for scenes carrying the tag
            // and returned nearly every marker.
            var live = currentMarkerLiveFilter
            var sceneNested = (markerFilter["scene_filter"] as? [String: Any]) ?? [:]
            if let chips = live.removeValue(forKey: "scene_filter") as? [String: Any] {
                for (k, v) in sanitizeFilter(chips, isMarker: false) {
                    sceneNested[k] = v
                }
            }
            for (k, v) in sanitizeFilter(live, isMarker: false) {
                markerFilter[k] = v
            }
            if !sceneNested.isEmpty {
                markerFilter["scene_filter"] = sanitizeFilter(sceneNested, isMarker: false)
            }
        }
        if !markerFilter.isEmpty {
            markerFilter = normalizeSceneMarkerFilterForQuery(markerFilter)
            variables["scene_marker_filter"] = markerFilter
        }

        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            return
        }

        performGraphQLQuery(query: bodyString) { (response: MarkersResponse?) in
            if let result = response?.data?.findSceneMarkers {
                DispatchQueue.main.async {
                    guard fetchGeneration == self.markersFetchGeneration else { return }
                    let rawMarkers = result.scene_markers ?? []
                    var addedCount = 0
                    if isInitialLoad {
                        self.markersInitialInflightKey = nil
                        self.sceneMarkers = rawMarkers
                        self.totalSceneMarkers = result.count
                        self.resetFeedPagingState("markers")
                    } else {
                        // Deduplicate: Only add markers that aren't already in the list
                        let existingIds = Set(self.sceneMarkers.map { $0.id })
                        let newMarkers = rawMarkers.filter { !existingIds.contains($0.id) }
                        self.sceneMarkers.append(contentsOf: newMarkers)
                        addedCount = newMarkers.count
                    }

                    self.hasMoreMarkers = rawMarkers.count == self.markersPerPage
                    if !isInitialLoad {
                        self.noteFeedProgress(feed: "markers", addedCount: addedCount, isInitialLoad: false) {
                            self.hasMoreMarkers = $0
                        }
                    }
                    self.currentMarkerPage = page
                    self.isLoadingMarkers = false
                    self.isLoading = false
                }
            } else {
                DispatchQueue.main.async {
                    guard fetchGeneration == self.markersFetchGeneration else { return }
                    self.markersInitialInflightKey = nil
                    self.isLoadingMarkers = false
                    self.isLoading = false
                    self.errorMessage = tr("error_load_markers")
                    self.noteFeedFailure("markers")
                }
            }
        }
    }
}
