//
//  StashDBViewModel+DetailLinkedLists.swift
//  stashy
//

import Foundation

extension StashDBViewModel {
    private var detailStudiosList: PagedList<Studio> {
        PagedList(items: \.detailStudios, total: \.totalDetailStudios, page: \.currentDetailStudioPage,
                  hasMore: \.hasMoreDetailStudios, isLoading: \.isLoadingDetailStudios)
    }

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
            currentDetailStudioSortOption = sortBy
            detailStudios = []
            hasMoreDetailStudios = true
            restartList(detailStudiosList)
        }

        var scope: [String: Any] = [:]
        if let pid = performerId {
            // StudioFilterType has no `performers`: the performer's studios are those of their scenes.
            scope["scenes_filter"] = ["performers": ["value": [pid], "modifier": "INCLUDES"]]
        }
        if let tid = tagId {
            scope["tags"] = ["value": [tid], "modifier": "INCLUDES", "depth": TagHierarchy.contentDepth]
        }
        if let psid = parentStudioId {
            // `parents` is the criterion; StudioFilterType has no `parent_id`.
            scope["parents"] = ["value": [psid], "modifier": "INCLUDES"]
        }
        if let gid = groupId {
            scope["groups"] = ["value": [gid], "modifier": "INCLUDES"]
        }

        let sort = currentDetailStudioSortOption
        let sortsBySceneCountAll = Self.sortsBySceneCountAll(sort.sortField)
        loadListPage(
            detailStudiosList,
            PagedListRequest(
                query: sortsBySceneCountAll ? GraphQLQueries.findStudiosWithSceneCountAll : GraphQLQueries.queryWithFragments("findStudios"),
                filterKey: "studio_filter",
                criteria: mergeDetailScopeWithSavedAndLiveFilters(scope: scope, saved: filter, live: liveFilter),
                sort: sort,
                randomSeed: .studios,
                perPage: 20,
                sortsWholeList: sortsBySceneCountAll ? { Self.sortedBySceneCountAll($0, ascending: sort.direction == "ASC") } : nil,
                endsListOnFailure: true,
                clearsErrorMessageOnSuccess: false
            ),
            isInitialLoad: isInitialLoad,
            answer: { (response: StudiosResponse) in response.data.map { ($0.findStudios.studios, $0.findStudios.count) } }
        )
    }

    private var detailTagsList: PagedList<Tag> {
        PagedList(items: \.detailTags, total: \.totalDetailTags, page: \.currentDetailTagPage,
                  hasMore: \.hasMoreDetailTags, isLoading: \.isLoadingDetailTags)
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
            currentDetailTagSortOption = sortBy
            detailTags = []
            hasMoreDetailTags = true
            restartList(detailTagsList)
        }

        var scope: [String: Any] = [:]
        if let parentId = parentTagId {
            // The direct sub-tags of a tag (its "Sub-Tags" section).
            scope["parents"] = ["value": [parentId], "modifier": "INCLUDES", "depth": 0]
        }
        if let pid = performerId {
            // TagFilterType has no `performers`: the performer's tags are those of their scenes.
            scope["scenes_filter"] = ["performers": ["value": [pid], "modifier": "INCLUDES"]]
        }
        if let sid = studioId {
            // TagFilterType has no `studios`: the studio's tags are those of its scenes.
            scope["scenes_filter"] = ["studios": ["value": [sid], "modifier": "INCLUDES", "depth": StudioCountsStore.contentDepth]]
        }
        if let gid = groupId {
            scope["groups"] = ["value": [gid], "modifier": "INCLUDES"]
        }

        loadListPage(
            detailTagsList,
            PagedListRequest(
                query: GraphQLQueries.tagQuery("findTags"),
                filterKey: "tag_filter",
                criteria: mergeDetailScopeWithSavedAndLiveFilters(scope: scope, saved: filter, live: liveFilter),
                sort: currentDetailTagSortOption,
                randomSeed: .tags,
                perPage: 40,
                endsListOnFailure: true,
                clearsErrorMessageOnSuccess: false
            ),
            isInitialLoad: isInitialLoad,
            answer: { (response: TagsResponse) in response.data.map { ($0.findTags.tags, $0.findTags.count) } }
        )
    }

    private var detailGroupsList: PagedList<StashGroup> {
        PagedList(items: \.detailGroups, total: \.totalDetailGroups, page: \.currentDetailGroupPage,
                  hasMore: \.hasMoreDetailGroups, isLoading: \.isLoadingDetailGroups)
    }

    func fetchDetailGroups(performerId: String? = nil, tagId: String? = nil, studioId: String? = nil, groupId: String? = nil, isInitialLoad: Bool = true) {
        if isInitialLoad {
            detailGroups = []
            hasMoreDetailGroups = true
            restartList(detailGroupsList)
        }

        var scope: [String: Any] = [:]
        if let pid = performerId {
            scope["performers"] = ["value": [pid], "modifier": "INCLUDES"]
        }
        if let tid = tagId {
            scope["tags"] = ["value": [tid], "modifier": "INCLUDES", "depth": TagHierarchy.contentDepth]
        }
        if let sid = studioId {
            scope["studios"] = ["value": [sid], "modifier": "INCLUDES", "depth": StudioCountsStore.contentDepth]
        }
        if let gid = groupId {
            scope["id"] = ["value": [gid], "modifier": "NOT_EQUALS"] // Don't show self in sub-groups?
        }

        loadListPage(
            detailGroupsList,
            PagedListRequest(
                query: GraphQLQueries.queryWithFragments("findGroups"),
                filterKey: "group_filter",
                criteria: scope,
                sort: GroupSortOption.nameAsc,
                randomSeed: .groups,
                perPage: 20,
                endsListOnFailure: true,
                clearsErrorMessageOnSuccess: false
            ),
            isInitialLoad: isInitialLoad,
            answer: { (response: GroupsResponse) in response.data.map { ($0.findGroups.groups, $0.findGroups.count) } }
        )
    }

    private var detailPerformersList: PagedList<Performer> {
        PagedList(items: \.detailPerformers, total: \.totalDetailPerformers, page: \.currentDetailPerformerPage,
                  hasMore: \.hasMoreDetailPerformers, isLoading: \.isLoadingDetailPerformers)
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
            currentDetailPerformerSortOption = sortBy
            detailPerformers = []
            hasMoreDetailPerformers = true
            restartList(detailPerformersList)
        }

        var scope: [String: Any] = [:]
        if let tid = tagId {
            // A tag's page: with "Include sub-tag content" also the performers of its sub-tags.
            scope["tags"] = ["value": [tid], "modifier": "INCLUDES", "depth": TagHierarchy.contentDepth]
        }
        if let sid = studioId {
            scope["studios"] = ["value": [sid], "modifier": "INCLUDES", "depth": StudioCountsStore.contentDepth]
        }
        if let gid = groupId {
            scope["groups"] = ["value": [gid], "modifier": "INCLUDES"]
        }

        loadListPage(
            detailPerformersList,
            PagedListRequest(
                query: GraphQLQueries.queryWithFragments("findPerformers"),
                filterKey: "performer_filter",
                criteria: mergeDetailScopeWithSavedAndLiveFilters(scope: scope, saved: filter, live: liveFilter),
                sort: currentDetailPerformerSortOption,
                randomSeed: .performers,
                perPage: 20,
                clearsErrorMessageOnSuccess: false
            ),
            isInitialLoad: isInitialLoad,
            answer: { (response: PerformersResponse) in response.data.map { ($0.findPerformers.performers, $0.findPerformers.count) } }
        )
    }

    private var detailImagesList: PagedList<StashImage> {
        PagedList(items: \.detailImages, total: \.totalDetailImages, page: \.currentDetailImagePage,
                  hasMore: \.hasMoreDetailImages, isLoading: \.isLoadingDetailImages)
    }

    func fetchDetailImages(performerId: String? = nil, tagId: String? = nil, studioId: String? = nil, groupId: String? = nil, sortBy: ImageSortOption = .dateDesc, isInitialLoad: Bool = true, filter: SavedFilter? = nil, liveFilter: [String: Any]? = nil) {
        if isInitialLoad {
            currentDetailImageSortOption = sortBy
            detailImagesActiveFilter = filter
            detailImagesActiveLive = liveFilter ?? [:]
            detailImages = []
            hasMoreDetailImages = true
            restartList(detailImagesList)
        }

        var scope: [String: Any] = [:]
        if let pid = performerId {
            scope["performers"] = ["value": [pid], "modifier": "INCLUDES"]
        }
        if let tid = tagId {
            scope["tags"] = ["value": [tid], "modifier": "INCLUDES", "depth": TagHierarchy.contentDepth]
        }
        if let sid = studioId {
            scope["studios"] = ["value": [sid], "modifier": "INCLUDES", "depth": StudioCountsStore.contentDepth]
        }
        if let gid = groupId {
            scope["groups"] = ["value": [gid], "modifier": "INCLUDES"]
        }

        loadImagePage(
            detailImagesList,
            isInitialLoad: isInitialLoad,
            criteria: mergeDetailScopeWithSavedAndLiveFilters(scope: scope, saved: detailImagesActiveFilter, live: detailImagesActiveLive),
            sort: currentDetailImageSortOption,
            endsListOnFailure: true
        )
    }

    /// One page of the images of a gallery, performer, studio, group or tag.
    /// Saved filters load next to it, so it leaves their error alone until its own answer arrives.
    func loadImagePage(
        _ list: PagedList<StashImage>,
        isInitialLoad: Bool,
        criteria: [String: Any],
        sort: ImageSortOption,
        endsListOnFailure: Bool = false
    ) {
        guard isInitialLoad || canLoadMore(of: list) else { return }
        imageFindListError = nil
        loadListPage(
            list,
            PagedListRequest(
                query: GraphQLQueries.queryWithFragments("findImages"),
                filterKey: "image_filter",
                criteria: criteria,
                sort: sort,
                randomSeed: .images,
                perPage: 40,
                endsListOnFailure: endsListOnFailure,
                clearsGlobalErrorMessageOnStart: false
            ),
            isInitialLoad: isInitialLoad,
            answer: { (response: GalleryImagesResponse) in response.data.map { ($0.findImages.images, $0.findImages.count) } }
        ) { success in
            if success {
                self.errorMessage = nil
                self.imageFindListError = nil
            } else {
                let message = self.errorMessage ?? tr("error_load_images")
                self.imageFindListError = message
                self.errorMessage = message
            }
        }
    }
}
