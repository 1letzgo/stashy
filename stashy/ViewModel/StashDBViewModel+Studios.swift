//
//  StashDBViewModel+Studios.swift
//  stashy
//

import Foundation

extension StashDBViewModel {
    func fetchStudio(studioId: String, completion: @escaping (Studio?) -> Void) {
        let query = GraphQLQueries.queryWithFragments("findStudio")
        
        let variables: [String: Any] = ["id": studioId]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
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
            currentStudioPage = 1
            currentStudioSortOption = sortBy
            currentStudioSearchQuery = searchQuery
            currentStudioFilter = filter
            hasMoreStudios = true
            studios = []
            isLoadingStudios = true
            studiosFetchGeneration += 1
            isLoadingMoreStudios = false
            currentStudioLiveFilter = liveFilter ?? [:]
        } else {
            isLoadingStudios = true
        }
        
        loadStudiosPage(page: isInitialLoad ? 1 : currentStudioPage + 1, sortBy: currentStudioSortOption, searchQuery: currentStudioSearchQuery, filter: currentStudioFilter)
    }
    
    func loadMoreStudios() {
        guard !isLoadingMoreStudios && hasMoreStudios else { return }
        currentStudioPage += 1
        loadStudiosPage(page: currentStudioPage, sortBy: currentStudioSortOption, searchQuery: currentStudioSearchQuery, filter: currentStudioFilter)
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

    private func loadStudiosPage(page: Int, sortBy: StudioSortOption, searchQuery: String = "", filter: SavedFilter? = nil) {
        let isInitialLoad = (page == 1)
        if isInitialLoad {
            isLoadingStudios = true
        } else {
            isLoadingMoreStudios = true
        }
        errorMessage = nil
        let generation = studiosFetchGeneration
        
        var studioFilter: [String: Any] = [:]
        
        // Use saved filter if provided
        if let savedFilter = filter {
            if let dict = savedFilter.filterDict {
                studioFilter = sanitizeFilter(dict)
            } else if let obj = savedFilter.object_filter, let objDict = obj.value as? [String: Any] {
                studioFilter = sanitizeFilter(objDict)
            }
        }
        
        // "Include sub-studio content" with the scene count sort: the server only knows a
        // studio's own scenes, so the whole list comes in one page and is sorted here.
        let sortsBySceneCountAll = Self.sortsBySceneCountAll(sortBy.sortField)

        // Variables for GraphQL - search query goes in FindFilterType, not StudioFilterType
        var filterParams: [String: Any] = [
            "page": page,
            "per_page": sortsBySceneCountAll ? -1 : studiosPerPage,
            "sort": sortBy.sortField == "random" ? randomSort(.studios) : sortBy.sortField,
            "direction": sortBy.direction
        ]
        
        // Add search query to FindFilterType (not studio_filter)
        if !searchQuery.isEmpty {
            filterParams["q"] = searchQuery
        }
        
        let variables: [String: Any] = [
            "filter": filterParams,
            "studio_filter": sanitizeFilter(currentStudioLiveFilter.isEmpty ? studioFilter : studioFilter.merging(currentStudioLiveFilter) { _, new in new })
        ]
        
        let query = sortsBySceneCountAll ? GraphQLQueries.findStudiosWithSceneCountAll : GraphQLQueries.queryWithFragments("findStudios")
        
        let body: [String: Any] = [
            "query": query,
            "variables": variables
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            AppLog.error("❌ Error: Could not serialize Studios request body")
            return
        }
        let ascending = sortBy.direction == "ASC"
        
        performGraphQLQuery(query: bodyString) { (response: StudiosResponse?) in
            if let studiosResult = response?.data?.findStudios {
                DispatchQueue.main.async {
                    guard generation == self.studiosFetchGeneration else { return }
                    if isInitialLoad {
                        self.studios = sortsBySceneCountAll
                            ? Self.sortedBySceneCountAll(studiosResult.studios, ascending: ascending)
                            : studiosResult.studios
                        #if DEBUG
                        if UserDefaults.standard.string(forKey: "stashyDebugStudiosSearch") != nil {
                            AppLog.debug("StudiosDebug: " + self.studios.map { "\($0.id)=\($0.name)[\($0.sceneCount)]" }.joined(separator: ", "))
                        }
                        #endif
                        self.totalStudios = studiosResult.count
                    } else {
                        self.studios.append(contentsOf: studiosResult.studios)
                    }
                    
                    // Check if there are more pages
                    self.hasMoreStudios = !sortsBySceneCountAll && studiosResult.studios.count == self.studiosPerPage
                    
                    if isInitialLoad {
                        self.isLoadingStudios = false
                        self.errorMessage = nil // Clear error on success
                    } else {
                        self.isLoadingMoreStudios = false
                    }
                }
            } else {
                DispatchQueue.main.async {
                    guard generation == self.studiosFetchGeneration else { return }
                    if isInitialLoad {
                        self.isLoadingStudios = false
                        self.errorMessage = tr("error_load_studios")
                    } else {
                        if self.currentStudioPage == page { self.currentStudioPage -= 1 }
                        self.isLoadingMoreStudios = false
                    }
                }
            }
        }
    }
}
