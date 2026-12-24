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
    
    // MARK: - Performer

    private var performerSceneList: PagedList<Scene> {
        PagedList(items: \.performerScenes, total: \.totalPerformerScenes, page: \.currentPerformerScenePage,
                  hasMore: \.hasMorePerformerScenes, isLoading: \.isLoadingPerformerScenes)
    }

    func fetchPerformerScenes(
        performerId: String,
        sortBy: SceneSortOption = .dateDesc,
        isInitialLoad: Bool = true,
        filter: SavedFilter? = nil,
        liveFilter: [String: Any]? = nil,
        searchQuery: String? = nil
    ) {
        if isInitialLoad {
            currentPerformerSceneSortOption = sortBy
            currentPerformerDetailFilter = filter
            currentPerformerDetailSceneLiveFilter = liveFilter ?? [:]
            if let searchQuery { currentPerformerSceneSearchQuery = searchQuery }
            // The rows stay until the new ones arrive, to keep the navigation stable.
            restartList(performerSceneList)
        }

        loadDetailScenes(
            performerSceneList,
            isInitialLoad: isInitialLoad,
            scope: ["performers": ["value": [performerId], "modifier": "INCLUDES"]],
            saved: currentPerformerDetailFilter,
            live: currentPerformerDetailSceneLiveFilter,
            search: currentPerformerSceneSearchQuery,
            sort: currentPerformerSceneSortOption,
            perPage: scenesPerPage,
            endsListOnFailure: true,
            failureText: tr("error_load_performer_scenes")
        ) { _ in
            if isInitialLoad { self.performerDetailScenesInitialFetchCompleted = true }
        }
    }

    func loadMorePerformerScenes(performerId: String) {
        fetchPerformerScenes(performerId: performerId, sortBy: currentPerformerSceneSortOption, isInitialLoad: false)
    }

    // MARK: - Studio

    private var studioSceneList: PagedList<Scene> {
        PagedList(items: \.studioScenes, total: \.totalStudioScenes, page: \.currentStudioScenePage,
                  hasMore: \.hasMoreStudioScenes, isLoading: \.isLoadingStudioScenes)
    }

    func fetchStudioScenes(
        studioId: String,
        sortBy: SceneSortOption = .dateDesc,
        isInitialLoad: Bool = true,
        filter: SavedFilter? = nil,
        liveFilter: [String: Any]? = nil,
        searchQuery: String? = nil
    ) {
        if isInitialLoad {
            currentStudioSceneSortOption = sortBy
            currentStudioDetailFilter = filter
            currentStudioDetailSceneLiveFilter = liveFilter ?? [:]
            if let searchQuery { currentStudioSceneSearchQuery = searchQuery }
            restartList(studioSceneList)
        }

        loadDetailScenes(
            studioSceneList,
            isInitialLoad: isInitialLoad,
            scope: ["studios": ["value": [studioId], "modifier": "INCLUDES", "depth": StudioCountsStore.contentDepth]],
            saved: currentStudioDetailFilter,
            live: currentStudioDetailSceneLiveFilter,
            search: currentStudioSceneSearchQuery,
            sort: currentStudioSceneSortOption,
            perPage: scenesPerPage,
            failureText: tr("error_load_studio_scenes")
        )
    }

    func loadMoreStudioScenes(studioId: String) {
        fetchStudioScenes(studioId: studioId, sortBy: currentStudioSceneSortOption, isInitialLoad: false)
    }

    // MARK: - Group

    private var groupSceneList: PagedList<Scene> {
        PagedList(items: \.groupScenes, total: \.totalGroupScenes, page: \.currentGroupScenePage,
                  hasMore: \.hasMoreGroupScenes, isLoading: \.isLoadingGroupScenes)
    }

    func fetchGroupScenes(
        groupId: String,
        sortBy: SceneSortOption = .dateDesc,
        isInitialLoad: Bool = true,
        filter: SavedFilter? = nil,
        liveFilter: [String: Any]? = nil,
        searchQuery: String? = nil
    ) {
        if isInitialLoad {
            currentGroupSceneSortOption = sortBy
            currentGroupDetailFilter = filter
            currentGroupDetailSceneLiveFilter = liveFilter ?? [:]
            if let searchQuery { currentGroupSceneSearchQuery = searchQuery }
            groupScenes = []
            hasMoreGroupScenes = true
            restartList(groupSceneList)
        }

        loadDetailScenes(
            groupSceneList,
            isInitialLoad: isInitialLoad,
            scope: ["groups": ["value": [groupId], "modifier": "INCLUDES"]],
            saved: currentGroupDetailFilter,
            live: currentGroupDetailSceneLiveFilter,
            search: currentGroupSceneSearchQuery,
            sort: currentGroupSceneSortOption,
            perPage: groupDetailPerPage,
            failureText: isInitialLoad ? tr("error_load_group_scenes") : nil
        )
    }

    func loadMoreGroupScenes(groupId: String) {
        fetchGroupScenes(groupId: groupId, sortBy: currentGroupSceneSortOption, isInitialLoad: false)
    }

    // MARK: - Tag

    private var tagSceneList: PagedList<Scene> {
        PagedList(items: \.tagScenes, total: \.totalTagScenes, page: \.currentTagScenePage,
                  hasMore: \.hasMoreTagScenes, isLoading: \.isLoadingTagScenes)
    }

    func fetchTagScenes(
        tagId: String,
        sortBy: SceneSortOption = .dateDesc,
        isInitialLoad: Bool = true,
        filter: SavedFilter? = nil,
        liveFilter: [String: Any]? = nil,
        searchQuery: String? = nil
    ) {
        if isInitialLoad {
            currentTagSceneSortOption = sortBy
            currentTagDetailFilter = filter
            currentTagDetailSceneLiveFilter = liveFilter ?? [:]
            if let searchQuery { currentTagSceneSearchQuery = searchQuery }
            restartList(tagSceneList)
        }

        loadDetailScenes(
            tagSceneList,
            isInitialLoad: isInitialLoad,
            scope: ["tags": ["value": [tagId], "modifier": "INCLUDES", "depth": TagHierarchy.contentDepth]],
            saved: currentTagDetailFilter,
            live: currentTagDetailSceneLiveFilter,
            search: currentTagSceneSearchQuery,
            sort: currentTagSceneSortOption,
            perPage: scenesPerPage,
            failureText: tr("error_load_tag_scenes")
        )
    }

    func loadMoreTagScenes(tagId: String) {
        fetchTagScenes(tagId: tagId, sortBy: currentTagSceneSortOption, isInitialLoad: false)
    }

    // MARK: - Shared

    /// One page of the scenes of a performer, studio, group or tag.
    private func loadDetailScenes(
        _ list: PagedList<Scene>,
        isInitialLoad: Bool,
        scope: [String: Any],
        saved: SavedFilter?,
        live: [String: Any],
        search: String,
        sort: SceneSortOption,
        perPage: Int,
        endsListOnFailure: Bool = false,
        failureText: String?,
        finished: @escaping (_ success: Bool) -> Void = { _ in }
    ) {
        // The scope goes on last, so saved or live criteria cannot drop it. A filter that starts
        // with "OR" moves into its own group first: next to the scope, Stash would read
        // "in this scope OR …" and list scenes of the whole library.
        var filter = criteria(saved: saved, live: live)
        if filter["OR"] != nil { filter = ["AND": filter] }
        let sceneFilter = filter.merging(scope) { _, scope in scope }
        loadListPage(
            list,
            PagedListRequest(
                query: GraphQLQueries.queryWithFragments("findScenes"),
                filterKey: "scene_filter",
                criteria: sanitizeFilter(sceneFilter),
                sort: sort,
                randomSeed: .scenes,
                search: search,
                perPage: perPage,
                endsListOnFailure: endsListOnFailure,
                failureText: failureText
            ),
            isInitialLoad: isInitialLoad,
            answer: { (response: AltScenesResponse) in response.data?.findScenes.map { ($0.scenes, $0.count) } },
            finished: finished
        )
    }
}
