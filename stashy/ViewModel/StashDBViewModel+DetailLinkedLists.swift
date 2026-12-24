//
//  StashDBViewModel+DetailLinkedLists.swift
//  stashy
//

import Foundation

extension StashDBViewModel {
    func fetchDetailStudios(
        performerId: String? = nil,
        tagId: String? = nil,
        parentStudioId: String? = nil,
        groupId: String? = nil,
        sortBy: StudioSortOption = .nameAsc,
        isInitialLoad: Bool = true,
        filter: SavedFilter? = nil,
        liveFilter: [String: Any]? = nil
    ) {
        if isInitialLoad {
            currentDetailStudioPage = 1
            currentDetailStudioSortOption = sortBy
            detailStudios = []
            isLoadingDetailStudios = true
            hasMoreDetailStudios = true
        } else {
            isLoadingDetailStudios = true
        }
        
        let page = isInitialLoad ? 1 : currentDetailStudioPage + 1
        let sortsBySceneCountAll = Self.sortsBySceneCountAll((isInitialLoad ? sortBy : currentDetailStudioSortOption).sortField)
        let query = sortsBySceneCountAll ? GraphQLQueries.findStudiosWithSceneCountAll : GraphQLQueries.queryWithFragments("findStudios")
        
        var studioScope: [String: Any] = [:]
        if let pid = performerId {
            // StudioFilterType has no `performers`: the performer's studios are those of their scenes.
            studioScope["scenes_filter"] = ["performers": ["value": [pid], "modifier": "INCLUDES"]]
        }
        if let tid = tagId {
            studioScope["tags"] = ["value": [tid], "modifier": "INCLUDES", "depth": TagHierarchy.contentDepth]
        }
        if let psid = parentStudioId {
            // `parents` is the criterion; StudioFilterType has no `parent_id`.
            studioScope["parents"] = ["value": [psid], "modifier": "INCLUDES"]
        }
        if let gid = groupId {
            studioScope["groups"] = ["value": [gid], "modifier": "INCLUDES"]
        }
        
        let sortToUse = isInitialLoad ? sortBy : currentDetailStudioSortOption
        let sortField = sortToUse.sortField == "random" ? randomSort(.studios) : sortToUse.sortField
        let studioFilterMerged = mergeDetailScopeWithSavedAndLiveFilters(scope: studioScope, saved: filter, live: liveFilter)
        
        let variables: [String: Any] = [
            "filter": ["page": page, "per_page": sortsBySceneCountAll ? -1 : 20, "sort": sortField, "direction": sortToUse.direction],
            "studio_filter": studioFilterMerged
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            DispatchQueue.main.async {
                self.isLoadingDetailStudios = false
                self.hasMoreDetailStudios = false
            }
            return
        }

        performGraphQLQuery(query: bodyString) { (response: StudiosResponse?) in
            DispatchQueue.main.async {
                if let result = response?.data?.findStudios {
                    if isInitialLoad {
                        self.detailStudios = sortsBySceneCountAll
                            ? Self.sortedBySceneCountAll(result.studios, ascending: sortToUse.direction == "ASC")
                            : result.studios
                        self.totalDetailStudios = result.count
                    } else {
                        self.detailStudios.append(contentsOf: result.studios)
                    }
                    self.hasMoreDetailStudios = !sortsBySceneCountAll && result.studios.count == 20
                    self.currentDetailStudioPage = page
                } else {
                    self.hasMoreDetailStudios = false
                }
                self.isLoadingDetailStudios = false
            }
        }
    }
    
    func fetchDetailTags(
        performerId: String? = nil,
        studioId: String? = nil,
        groupId: String? = nil,
        parentTagId: String? = nil,
        sortBy: TagSortOption = .nameAsc,
        isInitialLoad: Bool = true,
        filter: SavedFilter? = nil,
        liveFilter: [String: Any]? = nil
    ) {
        if isInitialLoad {
            currentDetailTagPage = 1
            currentDetailTagSortOption = sortBy
            detailTags = []
            isLoadingDetailTags = true
            hasMoreDetailTags = true
        } else {
            isLoadingDetailTags = true
        }
        
        let page = isInitialLoad ? 1 : currentDetailTagPage + 1
        let query = GraphQLQueries.tagQuery("findTags")
        
        var tagScope: [String: Any] = [:]
        if let parentId = parentTagId {
            // The direct sub-tags of a tag (its "Sub-Tags" section).
            tagScope["parents"] = ["value": [parentId], "modifier": "INCLUDES", "depth": 0]
        }
        if let pid = performerId {
            // TagFilterType has no `performers`: the performer's tags are those of their scenes.
            tagScope["scenes_filter"] = ["performers": ["value": [pid], "modifier": "INCLUDES"]]
        }
        if let sid = studioId {
            // TagFilterType has no `studios`: the studio's tags are those of its scenes.
            tagScope["scenes_filter"] = ["studios": ["value": [sid], "modifier": "INCLUDES", "depth": StudioCountsStore.contentDepth]]
        }
        if let gid = groupId {
            tagScope["groups"] = ["value": [gid], "modifier": "INCLUDES"]
        }
        
        let sortToUse = isInitialLoad ? sortBy : currentDetailTagSortOption
        let sortField = sortToUse.sortField == "random" ? randomSort(.tags) : sortToUse.sortField
        let tagFilterMerged = mergeDetailScopeWithSavedAndLiveFilters(scope: tagScope, saved: filter, live: liveFilter)
        
        let variables: [String: Any] = [
            "filter": ["page": page, "per_page": 40, "sort": sortField, "direction": sortToUse.direction],
            "tag_filter": tagFilterMerged
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            DispatchQueue.main.async {
                self.isLoadingDetailTags = false
                self.hasMoreDetailTags = false
            }
            return
        }

        performGraphQLQuery(query: bodyString) { (response: TagsResponse?) in
            DispatchQueue.main.async {
                if let result = response?.data?.findTags {
                    if isInitialLoad {
                        self.detailTags = result.tags
                        self.totalDetailTags = result.count
                    } else {
                        self.detailTags.append(contentsOf: result.tags)
                    }
                    self.hasMoreDetailTags = result.tags.count == 40
                    self.currentDetailTagPage = page
                } else {
                    self.hasMoreDetailTags = false
                }
                self.isLoadingDetailTags = false
            }
        }
    }
    
    func fetchDetailGroups(performerId: String? = nil, tagId: String? = nil, studioId: String? = nil, groupId: String? = nil, isInitialLoad: Bool = true) {
        if isInitialLoad {
            currentDetailGroupPage = 1
            detailGroups = []
            isLoadingDetailGroups = true
            hasMoreDetailGroups = true
        } else {
            isLoadingDetailGroups = true
        }
        
        let page = isInitialLoad ? 1 : currentDetailGroupPage + 1
        let query = GraphQLQueries.queryWithFragments("findGroups")
        
        var groupFilter: [String: Any] = [:]
        if let pid = performerId {
            groupFilter["performers"] = ["value": [pid], "modifier": "INCLUDES"]
        }
        if let tid = tagId {
            groupFilter["tags"] = ["value": [tid], "modifier": "INCLUDES", "depth": TagHierarchy.contentDepth]
        }
        if let sid = studioId {
            groupFilter["studios"] = ["value": [sid], "modifier": "INCLUDES", "depth": StudioCountsStore.contentDepth]
        }
        if let gid = groupId {
             groupFilter["id"] = ["value": [gid], "modifier": "NOT_EQUALS"] // Don't show self in sub-groups?
        }
        
        let variables: [String: Any] = [
            "filter": ["page": page, "per_page": 20, "sort": "name", "direction": "ASC"],
            "group_filter": groupFilter
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            DispatchQueue.main.async {
                self.isLoadingDetailGroups = false
                self.hasMoreDetailGroups = false
            }
            return
        }

        performGraphQLQuery(query: bodyString) { (response: GroupsResponse?) in
            DispatchQueue.main.async {
                if let result = response?.data?.findGroups {
                    if isInitialLoad {
                        self.detailGroups = result.groups
                        self.totalDetailGroups = result.count
                    } else {
                        self.detailGroups.append(contentsOf: result.groups)
                    }
                    self.hasMoreDetailGroups = result.groups.count == 20
                    self.currentDetailGroupPage = page
                } else {
                    self.hasMoreDetailGroups = false
                }
                self.isLoadingDetailGroups = false
            }
        }
    }
    
    func fetchDetailPerformers(
        tagId: String? = nil,
        studioId: String? = nil,
        groupId: String? = nil,
        sortBy: PerformerSortOption = .nameAsc,
        isInitialLoad: Bool = true,
        filter: SavedFilter? = nil,
        liveFilter: [String: Any]? = nil
    ) {
        if isInitialLoad {
            currentDetailPerformerPage = 1
            currentDetailPerformerSortOption = sortBy
            detailPerformers = []
            isLoadingDetailPerformers = true
            hasMoreDetailPerformers = true
        } else {
            isLoadingDetailPerformers = true
        }
        
        let page = isInitialLoad ? 1 : currentDetailPerformerPage + 1
        let query = GraphQLQueries.queryWithFragments("findPerformers")
        
        var performerScope: [String: Any] = [:]
        if let tid = tagId {
            // A tag's page: with "Include sub-tag content" also the performers of its sub-tags.
            performerScope["tags"] = ["value": [tid], "modifier": "INCLUDES", "depth": TagHierarchy.contentDepth]
        }
        if let sid = studioId {
            performerScope["studios"] = ["value": [sid], "modifier": "INCLUDES", "depth": StudioCountsStore.contentDepth]
        }
        if let gid = groupId {
            performerScope["groups"] = ["value": [gid], "modifier": "INCLUDES"]
        }
        
        let sortByToUse = isInitialLoad ? sortBy : currentDetailPerformerSortOption
        let sortField = sortByToUse.sortField == "random" ? randomSort(.performers) : sortByToUse.sortField
        let performerFilterMerged = mergeDetailScopeWithSavedAndLiveFilters(scope: performerScope, saved: filter, live: liveFilter)
        
        let variables: [String: Any] = [
            "filter": ["page": page, "per_page": 20, "sort": sortField, "direction": sortByToUse.direction],
            "performer_filter": performerFilterMerged
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else { return }
              
        performGraphQLQuery(query: bodyString) { (response: PerformersResponse?) in
            DispatchQueue.main.async {
                if let result = response?.data?.findPerformers {
                    if isInitialLoad {
                        self.detailPerformers = result.performers
                        self.totalDetailPerformers = result.count
                    } else {
                        self.detailPerformers.append(contentsOf: result.performers)
                    }
                    self.hasMoreDetailPerformers = result.performers.count == 20
                    self.currentDetailPerformerPage = page
                }
                self.isLoadingDetailPerformers = false
            }
        }
    }
    
    func fetchDetailImages(performerId: String? = nil, tagId: String? = nil, studioId: String? = nil, groupId: String? = nil, sortBy: ImageSortOption = .dateDesc, isInitialLoad: Bool = true, filter: SavedFilter? = nil, liveFilter: [String: Any]? = nil) {
        if isInitialLoad {
            currentDetailImagePage = 1
            currentDetailImageSortOption = sortBy
            detailImagesActiveFilter = filter
            detailImagesActiveLive = liveFilter ?? [:]
            detailImages = []
            isLoadingDetailImages = true
            hasMoreDetailImages = true
        } else {
            isLoadingDetailImages = true
        }

        imageFindListError = nil
        
        let page = isInitialLoad ? 1 : currentDetailImagePage + 1
        let query = GraphQLQueries.queryWithFragments("findImages")
        
        var imageScope: [String: Any] = [:]
        if let pid = performerId {
            imageScope["performers"] = ["value": [pid], "modifier": "INCLUDES"]
        }
        if let tid = tagId {
            imageScope["tags"] = ["value": [tid], "modifier": "INCLUDES", "depth": TagHierarchy.contentDepth]
        }
        if let sid = studioId {
            imageScope["studios"] = ["value": [sid], "modifier": "INCLUDES", "depth": StudioCountsStore.contentDepth]
        }
        if let gid = groupId {
            imageScope["groups"] = ["value": [gid], "modifier": "INCLUDES"]
        }
        
        let effSaved = isInitialLoad ? filter : detailImagesActiveFilter
        let effLive = isInitialLoad ? (liveFilter ?? [:]) : detailImagesActiveLive
        let imageFilterMerged = mergeDetailScopeWithSavedAndLiveFilters(
            scope: imageScope,
            saved: effSaved,
            live: effLive.isEmpty ? nil : effLive
        )
        
        let sortByToUse = isInitialLoad ? sortBy : currentDetailImageSortOption
        let variables: [String: Any] = [
            "filter": [
                "page": page,
                "per_page": 40,
                "sort": sortByToUse.sortField == "random" ? randomSort(.images) : sortByToUse.sortField,
                "direction": sortByToUse.direction
            ],
            "image_filter": imageFilterMerged
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            DispatchQueue.main.async {
                self.isLoadingDetailImages = false
                let msg = tr("error_load_images")
                self.imageFindListError = msg
                self.errorMessage = msg
            }
            return
        }
              
        performGraphQLQuery(query: bodyString, clearsGlobalErrorMessageOnStart: false) { (response: ImagesResponse?) in
            DispatchQueue.main.async {
                if let result = response?.data?.findImages {
                    if isInitialLoad {
                        self.detailImages = result.images
                        self.totalDetailImages = result.count
                    } else {
                        self.detailImages.append(contentsOf: result.images)
                    }
                    self.hasMoreDetailImages = result.images.count == 40
                    self.currentDetailImagePage = page
                    self.errorMessage = nil
                    self.imageFindListError = nil
                } else {
                    self.hasMoreDetailImages = false
                    let msg = self.errorMessage ?? tr("error_load_images")
                    self.imageFindListError = msg
                    if self.errorMessage == nil {
                        self.errorMessage = msg
                    }
                }
                self.isLoadingDetailImages = false
            }
        }
    }
}
