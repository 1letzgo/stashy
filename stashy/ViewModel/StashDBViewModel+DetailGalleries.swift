//
//  StashDBViewModel+DetailGalleries.swift
//  stashy
//

import Foundation

extension StashDBViewModel {
    // MARK: - Performer

    private var performerGalleryList: PagedList<Gallery> {
        PagedList(items: \.performerGalleries, total: \.totalPerformerGalleries, page: \.currentPerformerGalleryPage,
                  hasMore: \.hasMorePerformerGalleries, isLoading: \.isLoadingPerformerGalleries, isLoadingMore: \.isLoadingMorePerformerGalleries)
    }

    func fetchPerformerGalleries(performerId: String, sortBy: GallerySortOption = .dateDesc, isInitialLoad: Bool = true, filter: SavedFilter? = nil, liveFilter: [String: Any]? = nil) {
        if isInitialLoad {
            currentPerformerGallerySortOption = sortBy
            currentPerformerGalleryFilter = filter
            currentPerformerGalleryLive = liveFilter ?? [:]
            totalPerformerGalleries = 0
            hasMorePerformerGalleries = true
            restartList(performerGalleryList)
        }

        loadDetailGalleries(
            performerGalleryList,
            isInitialLoad: isInitialLoad,
            scope: ["performers": ["value": [performerId], "modifier": "INCLUDES"]],
            saved: currentPerformerGalleryFilter,
            live: currentPerformerGalleryLive,
            sort: currentPerformerGallerySortOption,
            endsListOnFailure: true
        )
    }

    func loadMorePerformerGalleries(performerId: String) {
        fetchPerformerGalleries(performerId: performerId, sortBy: currentPerformerGallerySortOption, isInitialLoad: false)
    }

    // MARK: - Studio

    private var studioGalleryList: PagedList<Gallery> {
        PagedList(items: \.studioGalleries, total: \.totalStudioGalleries, page: \.currentStudioGalleryPage,
                  hasMore: \.hasMoreStudioGalleries, isLoading: \.isLoadingStudioGalleries)
    }

    func fetchStudioGalleries(studioId: String, sortBy: GallerySortOption = .dateDesc, isInitialLoad: Bool = true, filter: SavedFilter? = nil, liveFilter: [String: Any]? = nil) {
        if isInitialLoad {
            currentStudioGallerySortOption = sortBy
            currentStudioGalleryFilter = filter
            currentStudioGalleryLive = liveFilter ?? [:]
            totalStudioGalleries = 0
            hasMoreStudioGalleries = true
            restartList(studioGalleryList)
        }

        loadDetailGalleries(
            studioGalleryList,
            isInitialLoad: isInitialLoad,
            scope: ["studios": ["value": [studioId], "modifier": "INCLUDES", "depth": StudioCountsStore.contentDepth]],
            saved: currentStudioGalleryFilter,
            live: currentStudioGalleryLive,
            sort: currentStudioGallerySortOption
        )
    }

    func loadMoreStudioGalleries(studioId: String) {
        fetchStudioGalleries(studioId: studioId, sortBy: currentStudioGallerySortOption, isInitialLoad: false)
    }

    // MARK: - Group

    private var groupGalleryList: PagedList<Gallery> {
        PagedList(items: \.groupGalleries, total: \.totalGroupGalleries, page: \.currentGroupGalleryPage,
                  hasMore: \.hasMoreGroupGalleries, isLoading: \.isLoadingGroupGalleries, isLoadingMore: \.isLoadingMoreGroupGalleries)
    }

    func fetchGroupGalleries(groupId: String, sortBy: GallerySortOption = .dateDesc, isInitialLoad: Bool = true, filter: SavedFilter? = nil, liveFilter: [String: Any]? = nil) {
        if isInitialLoad {
            currentGroupGallerySortOption = sortBy
            currentGroupGalleryFilter = filter
            currentGroupGalleryLive = liveFilter ?? [:]
            groupGalleries = []
            totalGroupGalleries = 0
            hasMoreGroupGalleries = true
            restartList(groupGalleryList)
        }

        loadDetailGalleries(
            groupGalleryList,
            isInitialLoad: isInitialLoad,
            scope: ["groups": ["value": [groupId], "modifier": "INCLUDES"]],
            saved: currentGroupGalleryFilter,
            live: currentGroupGalleryLive,
            sort: currentGroupGallerySortOption
        )
    }

    func loadMoreGroupGalleries(groupId: String) {
        fetchGroupGalleries(groupId: groupId, sortBy: currentGroupGallerySortOption, isInitialLoad: false)
    }

    // MARK: - Tag

    private var tagGalleryList: PagedList<Gallery> {
        PagedList(items: \.tagGalleries, total: \.totalTagGalleries, page: \.currentTagGalleryPage,
                  hasMore: \.hasMoreTagGalleries, isLoading: \.isLoadingTagGalleries, isLoadingMore: \.isLoadingMoreTagGalleries)
    }

    func fetchTagGalleries(tagId: String, sortBy: GallerySortOption = .dateDesc, isInitialLoad: Bool = true, filter: SavedFilter? = nil, liveFilter: [String: Any]? = nil) {
        if isInitialLoad {
            currentTagGallerySortOption = sortBy
            currentTagGalleryFilter = filter
            currentTagGalleryLive = liveFilter ?? [:]
            totalTagGalleries = 0
            hasMoreTagGalleries = true
            restartList(tagGalleryList)
        }

        loadDetailGalleries(
            tagGalleryList,
            isInitialLoad: isInitialLoad,
            scope: ["tags": ["value": [tagId], "modifier": "INCLUDES", "depth": TagHierarchy.contentDepth]],
            saved: currentTagGalleryFilter,
            live: currentTagGalleryLive,
            sort: currentTagGallerySortOption
        )
    }

    func loadMoreTagGalleries(tagId: String) {
        fetchTagGalleries(tagId: tagId, sortBy: currentTagGallerySortOption, isInitialLoad: false)
    }

    // MARK: - Shared

    /// One page of the galleries of a performer, studio, group or tag.
    private func loadDetailGalleries(
        _ list: PagedList<Gallery>,
        isInitialLoad: Bool,
        scope: [String: Any],
        saved: SavedFilter?,
        live: [String: Any],
        sort: GallerySortOption,
        endsListOnFailure: Bool = false
    ) {
        loadListPage(
            list,
            PagedListRequest(
                query: GraphQLQueries.queryWithFragments("findGalleries"),
                filterKey: "gallery_filter",
                criteria: mergeDetailScopeWithSavedAndLiveFilters(scope: scope, saved: saved, live: live),
                sort: sort,
                randomSeed: .galleries,
                perPage: 20,
                endsListOnFailure: endsListOnFailure
            ),
            isInitialLoad: isInitialLoad,
            answer: { (response: GalleriesResponse) in response.data.map { ($0.findGalleries.galleries, $0.findGalleries.count) } }
        )
    }
}
