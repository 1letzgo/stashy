//
//  StashDBViewModel+Performers.swift
//  stashy
//

import Foundation

extension StashDBViewModel {
    func fetchPerformer(performerId: String, completion: @escaping (Performer?) -> Void) {
        let performerQuery = GraphQLQueries.queryWithFragments("findPerformers")
        
        let variables: [String: Any] = ["ids": [performerId]]
        
        guard let bodyString = Self.requestBody(performerQuery, variables) else {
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
            currentPerformerSortOption = sortBy
            currentPerformerSearchQuery = searchQuery
            currentPerformerFilter = filter
            currentPerformerLiveFilter = liveFilter ?? [:]
            performers = []
            totalPerformers = 0
            hasMorePerformers = true
            restartList(performerCatalogList)
        }

        loadListPage(
            performerCatalogList,
            PagedListRequest(
                query: GraphQLQueries.queryWithFragments("findPerformers"),
                filterKey: "performer_filter",
                criteria: criteria(saved: currentPerformerFilter, live: currentPerformerLiveFilter),
                sort: currentPerformerSortOption,
                randomSeed: .performers,
                search: currentPerformerSearchQuery,
                perPage: performersPerPage
            ),
            isInitialLoad: isInitialLoad,
            answer: { (response: PerformersResponse) in response.data.map { ($0.findPerformers.performers, $0.findPerformers.count) } }
        )
    }

    func loadMorePerformers() {
        fetchPerformers(isInitialLoad: false)
    }
}
