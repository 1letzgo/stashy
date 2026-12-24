//
//  StashDBViewModel+Studios.swift
//  stashy
//

import Foundation

extension StashDBViewModel {
    func fetchStudio(studioId: String, completion: @escaping (Studio?) -> Void) {
        let query = GraphQLQueries.queryWithFragments("findStudio")
        
        let variables: [String: Any] = ["id": studioId]
        
        guard let bodyString = Self.requestBody(query, variables) else {
            completion(nil)
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: SingleStudioResponse?) in
            DispatchQueue.main.async {
                completion(response?.data?.findStudio)
            }
        }
    }
    
    func fetchStudios(sortBy: StudioSortOption = .nameAsc, searchQuery: String = "", isInitialLoad: Bool = true, filter: SavedFilter? = nil, liveFilter: [String: Any]? = nil) {
        if isInitialLoad {
            currentStudioSortOption = sortBy
            currentStudioSearchQuery = searchQuery
            currentStudioFilter = filter
            currentStudioLiveFilter = liveFilter ?? [:]
            studios = []
            hasMoreStudios = true
            restartList(studioCatalogList)
        }

        // "Include sub-studio content" with the scene count sort: the server only knows a
        // studio's own scenes, so the whole list comes in one page and is sorted here.
        let sort = currentStudioSortOption
        let sortsBySceneCountAll = Self.sortsBySceneCountAll(sort.sortField)

        loadListPage(
            studioCatalogList,
            PagedListRequest(
                query: sortsBySceneCountAll ? GraphQLQueries.findStudiosWithSceneCountAll : GraphQLQueries.queryWithFragments("findStudios"),
                filterKey: "studio_filter",
                criteria: criteria(saved: currentStudioFilter, live: currentStudioLiveFilter),
                sort: sort,
                randomSeed: .studios,
                search: currentStudioSearchQuery,
                perPage: studiosPerPage,
                sortsWholeList: sortsBySceneCountAll ? { Self.sortedBySceneCountAll($0, ascending: sort.direction == "ASC") } : nil,
                failureText: isInitialLoad ? tr("error_load_studios") : nil
            ),
            isInitialLoad: isInitialLoad,
            answer: { (response: StudiosResponse) in response.data.map { ($0.findStudios.studios, $0.findStudios.count) } }
        ) { _ in
            #if DEBUG
            if isInitialLoad, UserDefaults.standard.string(forKey: "stashyDebugStudiosSearch") != nil {
                AppLog.debug("StudiosDebug: " + self.studios.map { "\($0.id)=\($0.name)[\($0.sceneCount)]" }.joined(separator: ", "))
            }
            #endif
        }
    }

    func loadMoreStudios() {
        fetchStudios(isInitialLoad: false)
    }

    /// Scene count sort while "Include sub-studio content" is on: sorted here, over all levels.
    static func sortsBySceneCountAll(_ sortField: String) -> Bool {
        sortField == "scenes_count" && StudioCountsStore.includesSubStudioContent
    }

    /// By scenes including sub-studios, the name as tie-breaker.
    static func sortedBySceneCountAll(_ studios: [Studio], ascending: Bool) -> [Studio] {
        studios.sorted { a, b in
            let x = a.sceneCountAll ?? a.sceneCount, y = b.sceneCountAll ?? b.sceneCount
            if x != y { return ascending ? x < y : x > y }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }
}
