//
//  StashDBViewModel+Performers.swift
//  stashy
//

import Foundation

extension StashDBViewModel {
    func fetchPerformer(performerId: String, completion: @escaping (Performer?) -> Void) {
        let performerQuery = GraphQLQueries.queryWithFragments("findPerformers")
        
        let variables: [String: Any] = ["ids": [performerId]]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": performerQuery, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(nil)
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: PerformersByIdsResponse?) in
            DispatchQueue.main.async {
                if let performer = response?.data?.findPerformers.performers.first {
                    completion(performer)
                } else {
                    AppLog.error("❌ Performer mit ID \(performerId) nicht gefunden")
                    completion(nil)
                }
            }
        }
    }
    
    func fetchPerformers(sortBy: PerformerSortOption = .nameAsc, searchQuery: String = "", isInitialLoad: Bool = true, filter: SavedFilter? = nil, liveFilter: [String: Any]? = nil) {
        if isInitialLoad {
            currentPerformerPage = 1
            performers = []
            totalPerformers = 0
            isLoadingPerformers = true
            performersFetchGeneration += 1
            isLoadingMorePerformers = false
            hasMorePerformers = true
            currentPerformerSortOption = sortBy
            currentPerformerFilter = filter
            currentPerformerSearchQuery = searchQuery
            currentPerformerLiveFilter = liveFilter ?? [:]
        } else {
            isLoadingPerformers = true
        }
        
        loadPerformersPage(page: isInitialLoad ? 1 : currentPerformerPage + 1, sortBy: currentPerformerSortOption, searchQuery: currentPerformerSearchQuery)
    }
    
    func loadMorePerformers() {
        guard !isLoadingMorePerformers && hasMorePerformers else { return }
        currentPerformerPage += 1
        loadPerformersPage(page: currentPerformerPage, sortBy: currentPerformerSortOption, searchQuery: currentPerformerSearchQuery)
    }
    
    private func loadPerformersPage(page: Int, sortBy: PerformerSortOption, searchQuery: String = "") {
        let isInitialLoad = (page == 1)
        if isInitialLoad {
            isLoadingPerformers = true
        } else {
            isLoadingMorePerformers = true
        }
        errorMessage = nil
        let generation = performersFetchGeneration
        
        let query = GraphQLQueries.queryWithFragments("findPerformers")
        // Moderate page size keeps initial GraphQL payloads light; pagination loads more via `loadMorePerformers`.
        let effectivePerPage = performersPerPage
        
        var filterDict: [String: Any] = [
            "page": page,
            "per_page": effectivePerPage,
            "sort": sortBy.sortField == "random" ? randomSort(.performers) : sortBy.sortField,
            "direction": sortBy.direction
        ]
        if !searchQuery.isEmpty {
            filterDict["q"] = searchQuery
        }
        
        var variables: [String: Any] = [
            "filter": filterDict
        ]
        
        if let savedFilter = currentPerformerFilter {
            if let dict = savedFilter.filterDict {
                let sanitized = sanitizeFilter(dict)
                AppLog.debug("🔍 PERFORMER filterDict raw: \(dict)")
                AppLog.debug("🔍 PERFORMER filterDict sanitized: \(sanitized)")
                variables["performer_filter"] = sanitized
            } else if let obj = savedFilter.object_filter, let objDict = obj.value as? [String: Any] {
                AppLog.debug("🔍 PERFORMER object_filter raw: \(objDict)")
                let sanitized = sanitizeFilter(objDict)
                AppLog.debug("🔍 PERFORMER object_filter sanitized: \(sanitized)")
                variables["performer_filter"] = sanitized
            }
        }
        
        if !currentPerformerLiveFilter.isEmpty {
            var merged = (variables["performer_filter"] as? [String: Any]) ?? [:]
            for (key, value) in currentPerformerLiveFilter { merged[key] = value }
            variables["performer_filter"] = sanitizeFilter(merged)
        }
        
        let body: [String: Any] = [
            "query": query,
            "variables": variables
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            if isInitialLoad {
                isLoadingPerformers = false
            } else {
                isLoadingMorePerformers = false
            }
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: PerformersResponse?) in
            if let performersResult = response?.data?.findPerformers {
                DispatchQueue.main.async {
                    guard generation == self.performersFetchGeneration else { return }
                    if isInitialLoad {
                        self.performers = performersResult.performers
                        self.totalPerformers = performersResult.count
                        self.errorMessage = nil // Clear error on success
                    } else {
                        self.performers.append(contentsOf: performersResult.performers)
                    }
                    
                    self.hasMorePerformers = performersResult.performers.count == effectivePerPage
                    
                    if isInitialLoad {
                        self.isLoadingPerformers = false
                    } else {
                        self.isLoadingMorePerformers = false
                    }
                }
            } else {
                DispatchQueue.main.async {
                    guard generation == self.performersFetchGeneration else { return }
                    // Give a failed page back so the next loadMore retries it (only when loadMore advanced the counter)
                    if !isInitialLoad && self.currentPerformerPage == page { self.currentPerformerPage -= 1 }
                    self.isLoadingPerformers = false
                    self.isLoadingMorePerformers = false
                }
            }
        }
    }
}
