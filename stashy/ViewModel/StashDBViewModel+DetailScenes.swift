//
//  StashDBViewModel+DetailScenes.swift
//  stashy
//

import Foundation

extension StashDBViewModel {
    /// True when tag-detail scene fetches include criteria beyond the tag scope (saved filter, live filter, or search).
    var isTagDetailSceneListConstrained: Bool {
        if currentTagDetailFilter != nil { return true }
        if !currentTagDetailSceneLiveFilter.isEmpty { return true }
        if !currentTagSceneSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        return false
    }

    /// True when performer-detail scene fetches include criteria beyond the performer scope.
    var isPerformerDetailSceneListConstrained: Bool {
        if currentPerformerDetailFilter != nil { return true }
        if !currentPerformerDetailSceneLiveFilter.isEmpty { return true }
        if !currentPerformerSceneSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        return false
    }

    /// True when studio-detail scene fetches include criteria beyond the studio scope.
    var isStudioDetailSceneListConstrained: Bool {
        if currentStudioDetailFilter != nil { return true }
        if !currentStudioDetailSceneLiveFilter.isEmpty { return true }
        if !currentStudioSceneSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        return false
    }
    
    func fetchPerformerScenes(
        performerId: String,
        sortBy: SceneSortOption = .dateDesc,
        isInitialLoad: Bool = true,
        filter: SavedFilter? = nil,
        liveFilter: [String: Any]? = nil,
        searchQuery: String? = nil
    ) {
        // Prevent parallel page loads (tvOS detail grids fire onAppear aggressively).
        if !isInitialLoad && isLoadingPerformerScenes { return }

        if isInitialLoad {
            currentPerformerScenePage = 1
            currentPerformerSceneSortOption = sortBy
            currentPerformerDetailFilter = filter
            currentPerformerDetailSceneLiveFilter = liveFilter ?? [:]
            if let sq = searchQuery {
                currentPerformerSceneSearchQuery = sq
            }
            // performerScenes = [] <-- Don't clear to keep navigation stable
            isLoadingPerformerScenes = true
        } else {
            isLoadingPerformerScenes = true
        }
        
        let page = isInitialLoad ? 1 : currentPerformerScenePage + 1
        errorMessage = nil
        
        let query = GraphQLQueries.queryWithFragments("findScenes")
        
        var filterDict: [String: Any] = [
            "page": page,
            "per_page": scenesPerPage,
            "sort": sortBy.sortField == "random" ? randomSort(.scenes) : sortBy.sortField,
            "direction": sortBy.direction
        ]
        if !currentPerformerSceneSearchQuery.isEmpty {
            filterDict["q"] = currentPerformerSceneSearchQuery
        }
        
        var sceneFilter: [String: Any] = [:]
        
        if let savedFilter = currentPerformerDetailFilter {
            if let dict = savedFilter.filterDict {
                sceneFilter = sanitizeFilter(dict)
            } else if let obj = savedFilter.object_filter, let objDict = obj.value as? [String: Any] {
                sceneFilter = sanitizeFilter(objDict)
            }
        }
        
        if !currentPerformerDetailSceneLiveFilter.isEmpty {
            for (key, value) in currentPerformerDetailSceneLiveFilter {
                sceneFilter[key] = value
            }
        }
        
        // Hard bind: always last so saved/live criteria cannot drop the performer scope.
        sceneFilter["performers"] = [
            "modifier": "INCLUDES",
            "value": [performerId]
        ]
        sceneFilter = sanitizeFilter(sceneFilter)
        
        let variables: [String: Any] = [
            "filter": filterDict,
            "scene_filter": sceneFilter
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            DispatchQueue.main.async {
                self.isLoadingPerformerScenes = false
                self.hasMorePerformerScenes = false
                if isInitialLoad { self.performerDetailScenesInitialFetchCompleted = true }
            }
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: AltScenesResponse?) in
            if let scenesResult = response?.data?.findScenes {
                DispatchQueue.main.async {
                    if isInitialLoad {
                        self.performerScenes = scenesResult.scenes
                        self.totalPerformerScenes = scenesResult.count
                    } else {
                        self.performerScenes.append(contentsOf: scenesResult.scenes)
                    }
                    
                    // Check if there are more pages
                    self.hasMorePerformerScenes = scenesResult.scenes.count == self.scenesPerPage
                    self.currentPerformerScenePage = page
                    
                    if isInitialLoad {
                        self.isLoadingPerformerScenes = false
                        self.performerDetailScenesInitialFetchCompleted = true
                        self.errorMessage = nil // Clear error on success
                    } else {
                        self.isLoadingPerformerScenes = false
                    }
                }
            } else {
                DispatchQueue.main.async {
                    if isInitialLoad {
                        self.isLoadingPerformerScenes = false
                    } else {
                        self.isLoadingPerformerScenes = false
                    }
                    self.hasMorePerformerScenes = false
                    if isInitialLoad { self.performerDetailScenesInitialFetchCompleted = true }
                    self.errorMessage = tr("error_load_performer_scenes")
                }
            }
        }
    }
    
    func loadMorePerformerScenes(performerId: String) {
        if !isLoadingPerformerScenes && hasMorePerformerScenes {
            fetchPerformerScenes(performerId: performerId, sortBy: currentPerformerSceneSortOption, isInitialLoad: false)
        }
    }
    
    func fetchStudioScenes(
        studioId: String,
        sortBy: SceneSortOption = .dateDesc,
        isInitialLoad: Bool = true,
        filter: SavedFilter? = nil,
        liveFilter: [String: Any]? = nil,
        searchQuery: String? = nil
    ) {
        if !isInitialLoad && isLoadingStudioScenes { return }

        if isInitialLoad {
            currentStudioScenePage = 1
            currentStudioSceneSortOption = sortBy
            currentStudioDetailFilter = filter
            currentStudioDetailSceneLiveFilter = liveFilter ?? [:]
            if let sq = searchQuery {
                currentStudioSceneSearchQuery = sq
            }
            isLoadingStudioScenes = true
        } else {
            isLoadingStudioScenes = true
        }
        
        let page = isInitialLoad ? 1 : currentStudioScenePage + 1
        errorMessage = nil
        
        let query = GraphQLQueries.queryWithFragments("findScenes")
        
        var filterDict: [String: Any] = [
            "page": page,
            "per_page": scenesPerPage,
            "sort": sortBy.sortField == "random" ? randomSort(.scenes) : sortBy.sortField,
            "direction": sortBy.direction
        ]
        if !currentStudioSceneSearchQuery.isEmpty {
            filterDict["q"] = currentStudioSceneSearchQuery
        }
        
        var sceneFilter: [String: Any] = [:]
        
        if let savedFilter = currentStudioDetailFilter {
            if let dict = savedFilter.filterDict {
                sceneFilter = sanitizeFilter(dict)
            } else if let obj = savedFilter.object_filter, let objDict = obj.value as? [String: Any] {
                sceneFilter = sanitizeFilter(objDict)
            }
        }
        
        if !currentStudioDetailSceneLiveFilter.isEmpty {
            for (key, value) in currentStudioDetailSceneLiveFilter {
                sceneFilter[key] = value
            }
        }
        
        sceneFilter["studios"] = [
            "modifier": "INCLUDES",
            "value": [studioId],
            "depth": StudioCountsStore.contentDepth
        ]
        sceneFilter = sanitizeFilter(sceneFilter)
        
        let variables: [String: Any] = [
            "filter": filterDict,
            "scene_filter": sceneFilter
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: AltScenesResponse?) in
            if let scenesResult = response?.data?.findScenes {
                DispatchQueue.main.async {
                    if isInitialLoad {
                        self.studioScenes = scenesResult.scenes
                        self.totalStudioScenes = scenesResult.count
                    } else {
                        self.studioScenes.append(contentsOf: scenesResult.scenes)
                    }
                    
                    // Check if there are more pages
                    self.hasMoreStudioScenes = scenesResult.scenes.count == self.scenesPerPage
                    self.currentStudioScenePage = page
                    
                    if isInitialLoad {
                        self.isLoadingStudioScenes = false
                        self.errorMessage = nil // Clear error on success
                    } else {
                        self.isLoadingStudioScenes = false
                    }
                }
            } else {
                DispatchQueue.main.async {
                    if isInitialLoad {
                        self.isLoadingStudioScenes = false
                    } else {
                        self.isLoadingStudioScenes = false
                    }
                    self.errorMessage = tr("error_load_studio_scenes")
                }
            }
        }
    }
    
    func loadMoreStudioScenes(studioId: String) {
        if !isLoadingStudioScenes && hasMoreStudioScenes {
            fetchStudioScenes(studioId: studioId, sortBy: currentStudioSceneSortOption, isInitialLoad: false)
        }
    }
    
    func fetchGroupScenes(
        groupId: String,
        sortBy: SceneSortOption = .dateDesc,
        isInitialLoad: Bool = true,
        filter: SavedFilter? = nil,
        liveFilter: [String: Any]? = nil,
        searchQuery: String? = nil
    ) {
        if !isInitialLoad && isLoadingGroupScenes { return }

        if isInitialLoad {
            currentGroupScenePage = 1
            currentGroupSceneSortOption = sortBy
            currentGroupDetailFilter = filter
            currentGroupDetailSceneLiveFilter = liveFilter ?? [:]
            if let sq = searchQuery {
                currentGroupSceneSearchQuery = sq
            }
            groupScenes = []
            hasMoreGroupScenes = true
            isLoadingGroupScenes = true
        } else {
            isLoadingGroupScenes = true
        }
        
        let page = isInitialLoad ? 1 : currentGroupScenePage + 1
        errorMessage = nil
        
        let query = GraphQLQueries.queryWithFragments("findScenes")
        let sortToUse = currentGroupSceneSortOption
        
        var filterDict: [String: Any] = [
            "page": page,
            "per_page": groupDetailPerPage,
            "sort": sortToUse.sortField == "random" ? randomSort(.scenes) : sortToUse.sortField,
            "direction": sortToUse.direction
        ]
        if !currentGroupSceneSearchQuery.isEmpty {
            filterDict["q"] = currentGroupSceneSearchQuery
        }
        
        var sceneFilter: [String: Any] = [:]
        if let savedFilter = currentGroupDetailFilter {
            if let dict = savedFilter.filterDict {
                sceneFilter = sanitizeFilter(dict)
            } else if let obj = savedFilter.object_filter, let objDict = obj.value as? [String: Any] {
                sceneFilter = sanitizeFilter(objDict)
            }
        }
        if !currentGroupDetailSceneLiveFilter.isEmpty {
            for (key, value) in currentGroupDetailSceneLiveFilter {
                sceneFilter[key] = value
            }
        }
        sceneFilter["groups"] = [
            "value": [groupId],
            "modifier": "INCLUDES"
        ]
        sceneFilter = sanitizeFilter(sceneFilter)
        
        let variables: [String: Any] = [
            "filter": filterDict,
            "scene_filter": sceneFilter
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: AltScenesResponse?) in
            if let result = response?.data?.findScenes {
                DispatchQueue.main.async {
                    if isInitialLoad {
                        self.groupScenes = result.scenes
                        self.totalGroupScenes = result.count
                        self.errorMessage = nil
                    } else {
                        self.groupScenes.append(contentsOf: result.scenes)
                    }
                    self.hasMoreGroupScenes = result.scenes.count == self.groupDetailPerPage
                    self.currentGroupScenePage = page
                    self.isLoadingGroupScenes = false
                }
            } else {
                DispatchQueue.main.async {
                    self.isLoadingGroupScenes = false
                    if isInitialLoad {
                        self.errorMessage = tr("error_load_group_scenes")
                    }
                }
            }
        }
    }
    
    func loadMoreGroupScenes(groupId: String) {
        if !isLoadingGroupScenes && hasMoreGroupScenes {
            fetchGroupScenes(groupId: groupId, sortBy: currentGroupSceneSortOption, isInitialLoad: false)
        }
    }
    
    func fetchTagScenes(
        tagId: String,
        sortBy: SceneSortOption = .dateDesc,
        isInitialLoad: Bool = true,
        filter: SavedFilter? = nil,
        liveFilter: [String: Any]? = nil,
        searchQuery: String? = nil
    ) {
        if !isInitialLoad && isLoadingTagScenes { return }

        if isInitialLoad {
            currentTagScenePage = 1
            currentTagSceneSortOption = sortBy
            currentTagDetailFilter = filter
            currentTagDetailSceneLiveFilter = liveFilter ?? [:]
            if let sq = searchQuery {
                currentTagSceneSearchQuery = sq
            }
            isLoadingTagScenes = true
        } else {
            isLoadingTagScenes = true
        }
        
        let page = isInitialLoad ? 1 : currentTagScenePage + 1
        errorMessage = nil
        
        let query = GraphQLQueries.queryWithFragments("findScenes")
        
        var filterDict: [String: Any] = [
            "page": page,
            "per_page": scenesPerPage,
            "sort": sortBy.sortField == "random" ? randomSort(.scenes) : sortBy.sortField,
            "direction": sortBy.direction
        ]
        if !currentTagSceneSearchQuery.isEmpty {
            filterDict["q"] = currentTagSceneSearchQuery
        }
        
        var sceneFilter: [String: Any] = [:]
        
        if let savedFilter = currentTagDetailFilter {
            if let dict = savedFilter.filterDict {
                sceneFilter = sanitizeFilter(dict)
            } else if let obj = savedFilter.object_filter, let objDict = obj.value as? [String: Any] {
                sceneFilter = sanitizeFilter(objDict)
            }
        }
        
        if !currentTagDetailSceneLiveFilter.isEmpty {
            for (key, value) in currentTagDetailSceneLiveFilter {
                sceneFilter[key] = value
            }
        }
        
        sceneFilter["tags"] = [
            "modifier": "INCLUDES",
            "value": [tagId],
            "depth": TagHierarchy.contentDepth
        ]
        sceneFilter = sanitizeFilter(sceneFilter)
        
        let variables: [String: Any] = [
            "filter": filterDict,
            "scene_filter": sceneFilter
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: AltScenesResponse?) in
            if let scenesResult = response?.data?.findScenes {
                DispatchQueue.main.async {
                    if isInitialLoad {
                        self.tagScenes = scenesResult.scenes
                        self.totalTagScenes = scenesResult.count
                    } else {
                        self.tagScenes.append(contentsOf: scenesResult.scenes)
                    }
                    
                    self.hasMoreTagScenes = scenesResult.scenes.count == self.scenesPerPage
                    self.currentTagScenePage = page
                    
                    self.isLoadingTagScenes = false
                    if isInitialLoad {
                        self.errorMessage = nil
                    }
                }
            } else {
                DispatchQueue.main.async {
                    self.isLoadingTagScenes = false
                    self.errorMessage = tr("error_load_tag_scenes")
                }
            }
        }
    }
    
    func loadMoreTagScenes(tagId: String) {
        if !isLoadingTagScenes && hasMoreTagScenes {
            fetchTagScenes(tagId: tagId, sortBy: currentTagSceneSortOption, isInitialLoad: false)
        }
    }
}
