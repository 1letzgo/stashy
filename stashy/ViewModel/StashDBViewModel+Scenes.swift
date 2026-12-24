//
//  StashDBViewModel+Scenes.swift
//  stashy
//

import Foundation

extension StashDBViewModel {
    func fetchScenes(sortBy: SceneSortOption = .dateDesc, searchQuery: String = "", isInitialLoad: Bool = true, filter: SavedFilter? = nil, liveFilter: [String: Any]? = nil, forFeeds: Bool = false) {
        if isInitialLoad {
            // Feeds › Scenes also needs each scene's marker times (start position).
            currentScenesForFeeds = forFeeds
            let key = feedCriteriaKey([
                "scenes", sortBy.rawValue, sortBy.direction, searchQuery,
                filter?.id, liveFilterKey(liveFilter)
            ])
            if scenesInitialInflightKey == key, isLoadingScenes {
                AppLog.debug("📥 fetchScenes: identical initial fetch already in flight — skipping")
                return
            }
            scenesInitialInflightKey = key

            scenesFetchGeneration += 1
            // Reset pagination — keep stale rows until the new page arrives so
            // Reels does not unmount the list (black first cell on remount).
            currentScenePage = 1
            isLoadingScenes = true
            isLoadingMoreScenes = false
            hasMoreScenes = true
            currentSceneSortOption = sortBy
            currentSceneFilter = filter
            currentSceneSearchQuery = searchQuery
            // `nil` means no live chips — must clear, otherwise a previous fetch's criteria (e.g. performer_favorite) sticks forever.
            currentSceneLiveFilter = liveFilter ?? [:]
        } else {
            isLoadingScenes = true
        }

        errorMessage = nil
        let page = isInitialLoad ? 1 : currentScenePage + 1
        loadScenesPage(page: page, sortBy: currentSceneSortOption, searchQuery: currentSceneSearchQuery, fetchGeneration: scenesFetchGeneration)
    }

    #if !os(tvOS)
    /// The For You sort: the current For You list (up to 25), one page, no paging. A search
    /// narrows it by title; filters do not apply.
    private func loadForYouScenes(searchQuery: String, fetchGeneration: Int, isInitialLoad: Bool) {
        guard isInitialLoad else {
            hasMoreScenes = false
            isLoadingMoreScenes = false
            return
        }
        isLoadingScenes = true
        Task { @MainActor in
            var list = await SceneRecommendationEngine.shared.scenesForList()
            guard fetchGeneration == self.scenesFetchGeneration else { return }
            let query = searchQuery.trimmingCharacters(in: .whitespaces)
            if !query.isEmpty {
                list = list.filter { ($0.title ?? "").localizedCaseInsensitiveContains(query) }
            }
            self.scenesInitialInflightKey = nil
            self.scenes = list
            self.totalScenes = list.count
            self.hasMoreScenes = false
            self.isLoadingScenes = false
            self.isLoadingMoreScenes = false
            self.isLoading = false
        }
    }
    #endif

    func loadMoreScenes() {
        guard !isLoadingMoreScenes, hasMoreScenes, feedAllowsLoadMore("scenes") else { return }
        let page = currentScenePage + 1
        loadScenesPage(page: page, sortBy: currentSceneSortOption, searchQuery: currentSceneSearchQuery, fetchGeneration: scenesFetchGeneration)
    }

    /// One-shot scene page that does not mutate catalog `scenes` (tvOS Feeds channels / playlist).
    func fetchScenePage(
        sortBy: SceneSortOption,
        filter: SavedFilter? = nil,
        page: Int = 1,
        perPage: Int = 20,
        completion: @escaping (_ scenes: [Scene], _ total: Int) -> Void
    ) {
        let query = GraphQLQueries.queryWithFragments("findScenes")
        let filterDict: [String: Any] = [
            "page": page,
            "per_page": perPage,
            "sort": sortBy.sortField == "random" ? randomSort(.scenes) : sortBy.sortField,
            "direction": sortBy.direction
        ]
        var variables: [String: Any] = ["filter": filterDict]
        if let savedFilter = filter {
            var sceneFilter: [String: Any] = [:]
            if let dict = savedFilter.filterDict {
                sceneFilter = sanitizeFilter(dict)
            } else if let obj = savedFilter.object_filter, let objDict = obj.value as? [String: Any] {
                sceneFilter = sanitizeFilter(objDict)
            }
            if !sceneFilter.isEmpty {
                variables["scene_filter"] = sceneFilter
            }
        }
        let body: [String: Any] = [
            "query": query,
            "variables": variables
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion([], 0)
            return
        }
        performGraphQLQuery(query: bodyString) { (response: AltScenesResponse?) in
            let result = response?.data?.findScenes
            let scenes = result?.scenes ?? []
            let total = result?.count ?? scenes.count
            DispatchQueue.main.async {
                completion(scenes, total)
            }
        }
    }

    func fetchPreviews(sortBy: SceneSortOption = .dateDesc, searchQuery: String = "", isInitialLoad: Bool = true, filter: SavedFilter? = nil, liveFilter: [String: Any]? = nil) {
        if isInitialLoad {
            let key = feedCriteriaKey([
                "previews", sortBy.sortField, sortBy.direction, searchQuery,
                filter?.id, liveFilterKey(liveFilter)
            ])
            if previewsInitialInflightKey == key, isLoadingPreviews {
                AppLog.debug("📥 fetchPreviews: identical initial fetch already in flight — skipping")
                return
            }
            previewsInitialInflightKey = key

            previewsFetchGeneration += 1
            currentPreviewPage = 1
            isLoadingPreviews = true
            isLoadingMorePreviews = false
            hasMorePreviews = true
            currentPreviewSortOption = sortBy
            currentPreviewFilter = filter
            currentPreviewSearchQuery = searchQuery
            currentPreviewLiveFilter = liveFilter ?? [:]
            isLoading = true
        } else {
            isLoadingPreviews = true
        }

        errorMessage = nil
        let page = isInitialLoad ? 1 : currentPreviewPage + 1
        loadScenesPage(page: page, sortBy: currentPreviewSortOption, searchQuery: currentPreviewSearchQuery, previewOnly: true, fetchGeneration: previewsFetchGeneration)
    }

    func loadMorePreviews() {
        guard !isLoadingMorePreviews, hasMorePreviews, feedAllowsLoadMore("previews") else { return }
        let page = currentPreviewPage + 1
        loadScenesPage(page: page, sortBy: currentPreviewSortOption, searchQuery: currentPreviewSearchQuery, previewOnly: true, fetchGeneration: previewsFetchGeneration)
    }

    func loadScenesPage(page: Int, sortBy: SceneSortOption, searchQuery: String = "", previewOnly: Bool = false, fetchGeneration: Int) {
        let isInitialLoad = (page == 1)
        #if !os(tvOS)
        if sortBy == .forYou, !previewOnly {
            loadForYouScenes(searchQuery: searchQuery, fetchGeneration: fetchGeneration, isInitialLoad: isInitialLoad)
            return
        }
        #endif
        if !previewOnly {
            if isInitialLoad {
                isLoadingScenes = true
            } else {
                isLoadingMoreScenes = true
            }
        }
        errorMessage = nil

        // Query using Variables to support complex filters
        // Matches user provided structure: scene_filter first
        // Query using Variables to support complex filters
        // Matches user provided structure: scene_filter first
        let query = GraphQLQueries.queryWithFragments(currentScenesForFeeds && !previewOnly ? "findScenesFeed" : "findScenes")
        
        var filterDict: [String: Any] = [
            "page": page,
            "per_page": scenesPerPage,
            "sort": sortBy.sortField == "random" ? randomSort(previewOnly ? .previews : .scenes) : sortBy.sortField,
            "direction": sortBy.direction
        ]
        if !searchQuery.isEmpty {
            filterDict["q"] = searchQuery
        }
        
        var variables: [String: Any] = [
            "filter": filterDict
        ]
        
        if let savedFilter = previewOnly ? currentPreviewFilter : currentSceneFilter {
            if let dict = savedFilter.filterDict {
                let sanitized = sanitizeFilter(dict)
                #if DEBUG
                AppLog.debug("🔍 Scene Filter sanitized: \(sanitized)")
                #endif
                variables["scene_filter"] = sanitized
            } else if let obj = savedFilter.object_filter {
                // Also sanitize object_filter content to handle boolean flags and nested structures
                if let objDict = obj.value as? [String: Any] {
                    let sanitized = sanitizeFilter(objDict)
                    #if DEBUG
                    AppLog.debug("🔍 Object Filter sanitized: \(sanitized)")
                    #endif
                    variables["scene_filter"] = sanitized
                } else {
                    variables["scene_filter"] = obj.value
                }
            }
            // `object_filter` already holds the chips merged at save time; the old
            // `ui_options.stashy.liveFragment` copy is not layered on top any more, or it would
            // undo edits made in Stash itself.
        }

        // Merge live filter on top of saved filter (Reels scenes vs previews use separate live dicts).
        let liveForThisQuery: [String: Any] = previewOnly ? currentPreviewLiveFilter : currentSceneLiveFilter
        if !liveForThisQuery.isEmpty {
            var merged = (variables["scene_filter"] as? [String: Any]) ?? [:]
            for (key, value) in liveForThisQuery {
                merged[key] = value
            }
            variables["scene_filter"] = sanitizeFilter(merged)
        }
        
        let body: [String: Any] = [
            "query": query,
            "variables": variables
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            AppLog.error("❌ Error constructing request body in loadScenesPage")
            return
        }
        
        #if DEBUG
        AppLog.debug("🔍 Debug loadScenesPage request body:")
        AppLog.debug(bodyString)
        #endif
        
        // Pass bodyString as the query argument
        performGraphQLQuery(query: bodyString) { (response: AltScenesResponse?) in
            if let scenesResult = response?.data?.findScenes {
                DispatchQueue.main.async {
                    let expectedGen = previewOnly ? self.previewsFetchGeneration : self.scenesFetchGeneration
                    guard fetchGeneration == expectedGen else { return }
                    if previewOnly {
                        // Client-side filter: only keep scenes that actually have a preview path from the server
                        let scenesWithPreview = scenesResult.scenes.filter { scene in
                            guard let preview = scene.paths?.preview else { return false }
                            return !preview.isEmpty
                        }
                        if isInitialLoad {
                            self.previewsInitialInflightKey = nil
                        }
                        let hasMore = scenesResult.scenes.count == self.previewsPerPage
                        var addedCount = 0
                        if isInitialLoad {
                            self.previews = scenesWithPreview
                            self.totalPreviews = scenesResult.count
                            self.resetFeedPagingState("previews")
                        } else {
                            let existingIds = Set(self.previews.map { $0.id })
                            let newScenes = scenesWithPreview.filter { !existingIds.contains($0.id) }
                            self.previews.append(contentsOf: newScenes)
                            addedCount = newScenes.count
                        }
                        if !self.previews.isEmpty, let shown = self.previewsEmptyMessage {
                            if self.errorMessage == shown { self.errorMessage = nil }
                            self.previewsEmptyMessage = nil
                        }
                        self.hasMorePreviews = hasMore
                        self.currentPreviewPage = page

                        // If the filtered result is still empty but there are more pages,
                        // chase a limited number of pages so a sparse library cannot cause
                        // an unbounded request chain.
                        if self.previews.isEmpty && hasMore
                            && self.previewsEmptyChaseCount < Self.maxPreviewsEmptyChasePages {
                            self.previewsEmptyChaseCount += 1
                            AppLog.debug("📥 Previews empty after filter — chasing page \(page + 1) (\(self.previewsEmptyChaseCount)/\(Self.maxPreviewsEmptyChasePages))")
                            let nextPage = page + 1
                            self.loadScenesPage(page: nextPage, sortBy: self.currentPreviewSortOption, searchQuery: self.currentPreviewSearchQuery, previewOnly: true, fetchGeneration: fetchGeneration)
                            return
                        }

                        // Chase exhausted without a single preview — surface it instead
                        // of rendering a silent blank screen.
                        if self.previews.isEmpty {
                            let scanned = page * self.previewsPerPage
                            let message = tr("hint_no_scenes_with_previews_found", scanned)
                            self.errorMessage = message
                            self.previewsEmptyMessage = message
                        }

                        if !isInitialLoad {
                            self.noteFeedProgress(feed: "previews", addedCount: addedCount, isInitialLoad: false) {
                                self.hasMorePreviews = $0
                            }
                        }

                        if isInitialLoad {
                            self.isLoadingPreviews = false
                            self.isLoading = false
                        } else {
                            self.isLoadingMorePreviews = false
                        }
                    } else {
                        var addedCount = 0
                        if isInitialLoad {
                            self.scenesInitialInflightKey = nil
                            self.scenes = scenesResult.scenes
                            self.totalScenes = scenesResult.count
                            self.resetFeedPagingState("scenes")
                        } else {
                            // Deduplicate: Only add scenes that aren't already in the list
                            let existingIds = Set(self.scenes.map { $0.id })
                            let newScenes = scenesResult.scenes.filter { !existingIds.contains($0.id) }
                            self.scenes.append(contentsOf: newScenes)
                            addedCount = newScenes.count
                        }

                        // Check if there are more pages
                        self.hasMoreScenes = scenesResult.scenes.count == self.scenesPerPage
                        if !isInitialLoad {
                            self.noteFeedProgress(feed: "scenes", addedCount: addedCount, isInitialLoad: false) {
                                self.hasMoreScenes = $0
                            }
                        }
                        self.currentScenePage = page

                        if isInitialLoad {
                            self.isLoadingScenes = false
                            self.errorMessage = nil // Success
                        } else {
                            self.isLoadingMoreScenes = false
                        }
                    }
                }
            } else {
                DispatchQueue.main.async {
                    let expectedGen = previewOnly ? self.previewsFetchGeneration : self.scenesFetchGeneration
                    guard fetchGeneration == expectedGen else { return }
                    if previewOnly {
                        if isInitialLoad {
                            self.previewsInitialInflightKey = nil
                            self.isLoadingPreviews = false
                            self.isLoading = false
                        } else {
                            self.isLoadingMorePreviews = false
                        }
                        self.noteFeedFailure("previews")
                    } else {
                        if isInitialLoad {
                            self.scenesInitialInflightKey = nil
                            self.isLoadingScenes = false
                        } else {
                            self.isLoadingMoreScenes = false
                        }
                        self.noteFeedFailure("scenes")
                    }
                    // Keep error message processing if present
                }
            }
        }
    }
    
    func fetchSceneDetails(sceneId: String, completion: @escaping (Scene?) -> Void) {
        let query = GraphQLQueries.queryWithFragments("findScene")
        
        let variables: [String: Any] = ["id": sceneId]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(nil)
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: SingleSceneResponse?) in
            DispatchQueue.main.async {
                completion(response?.data?.findScene)
            }
        }
    }
}
