//
//  StashDBViewModel+Groups.swift
//  stashy
//

import Foundation

extension StashDBViewModel {
    // MARK: - Group Fetching
    func fetchGroups(sortBy: GroupSortOption = .nameAsc, searchQuery: String = "", isInitialLoad: Bool = true, filter: SavedFilter? = nil, liveFilter: [String: Any]? = nil) {
        if isInitialLoad {
            currentGroupSortOption = sortBy
            currentGroupSearchQuery = searchQuery
            currentGroupFilter = filter
            currentGroupLiveFilter = liveFilter
            groups = []
            hasMoreGroups = true
            restartList(groupCatalogList)
        }

        // Groups are searched by name.
        var groupFilter = criteria(saved: currentGroupFilter, live: currentGroupLiveFilter)
        if !currentGroupSearchQuery.isEmpty {
            groupFilter["name"] = ["value": currentGroupSearchQuery, "modifier": "INCLUDES"]
        }

        loadListPage(
            groupCatalogList,
            PagedListRequest(
                query: GraphQLQueries.queryWithFragments("findGroups"),
                filterKey: "group_filter",
                criteria: groupFilter,
                sort: currentGroupSortOption,
                randomSeed: .groups,
                perPage: groupsPerPage
            ),
            isInitialLoad: isInitialLoad,
            answer: { (response: GroupsResponse) in response.data.map { ($0.findGroups.groups, $0.findGroups.count) } }
        )
    }

    func loadMoreGroups() {
        fetchGroups(isInitialLoad: false)
    }

    func fetchGroup(groupId: String, completion: @escaping (StashGroup?) -> Void) {
        let variables: [String: Any] = ["id": groupId]
        let query = GraphQLQueries.queryWithFragments("findGroup")
        
        guard let bodyString = Self.requestBody(query, variables) else {
            completion(nil)
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: SingleGroupResponse?) in
            DispatchQueue.main.async {
                completion(response?.data?.findGroup)
            }
        }
    }
}
