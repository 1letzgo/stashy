//
//  StashDBViewModel+Groups.swift
//  stashy
//

import Foundation

extension StashDBViewModel {
    // MARK: - Group Fetching
    func fetchGroups(sortBy: GroupSortOption = .nameAsc, searchQuery: String = "", isInitialLoad: Bool = true, filter: SavedFilter? = nil, liveFilter: [String: Any]? = nil) {
        if isInitialLoad {
            currentGroupPage = 1
            groups = []
            groupsFetchGeneration += 1
            isLoadingMoreGroups = false
        }
        currentGroupSortOption = sortBy
        currentGroupSearchQuery = searchQuery
        currentGroupFilter = filter
        currentGroupLiveFilter = liveFilter
        hasMoreGroups = true
        
        loadGroupsPage(page: currentGroupPage, sortBy: sortBy, searchQuery: searchQuery, isInitialLoad: isInitialLoad, filter: filter, liveFilter: liveFilter)
    }
    
    func loadMoreGroups() {
        guard !isLoadingMoreGroups && hasMoreGroups else { return }
        currentGroupPage += 1
        loadGroupsPage(page: currentGroupPage, sortBy: currentGroupSortOption, searchQuery: currentGroupSearchQuery, isInitialLoad: false, filter: currentGroupFilter, liveFilter: currentGroupLiveFilter)
    }
    
    private func loadGroupsPage(page: Int, sortBy: GroupSortOption, searchQuery: String = "", isInitialLoad: Bool = true, filter: SavedFilter? = nil, liveFilter: [String: Any]? = nil) {
        if isInitialLoad {
            isLoadingGroups = true
        } else {
            isLoadingMoreGroups = true
        }
        let generation = groupsFetchGeneration
        
        var groupFilter: [String: Any] = [:]
        
        // Use saved filter if provided
        if let savedFilter = filter {
            if let dict = savedFilter.filterDict {
                groupFilter = sanitizeFilter(dict)
            } else if let obj = savedFilter.object_filter, let objDict = obj.value as? [String: Any] {
                groupFilter = sanitizeFilter(objDict)
            }
        }
        
        // Live criteria (criteria editor) override the saved filter per key.
        if let liveFilter, !liveFilter.isEmpty {
            for (key, value) in sanitizeFilter(liveFilter) {
                groupFilter[key] = value
            }
        }

        // Add search query to the filter
        if !searchQuery.isEmpty {
            groupFilter["name"] = [
                "value": searchQuery,
                "modifier": "INCLUDES"
            ]
        }
        
        // Variables for GraphQL
        let variables: [String: Any] = [
            "filter": [
                "page": page,
                "per_page": groupsPerPage,
                "sort": sortBy.sortField == "random" ? randomSort(.groups) : sortBy.sortField,
                "direction": sortBy.direction
            ],
            "group_filter": groupFilter
        ]
        
        let query = GraphQLQueries.queryWithFragments("findGroups")
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: GroupsResponse?) in
            if let groupsResult = response?.data?.findGroups {
                DispatchQueue.main.async {
                    guard generation == self.groupsFetchGeneration else { return }
                    if isInitialLoad {
                        self.groups = groupsResult.groups
                        self.totalGroups = groupsResult.count
                    } else {
                        self.groups.append(contentsOf: groupsResult.groups)
                    }
                    
                    self.hasMoreGroups = groupsResult.groups.count == self.groupsPerPage
                    
                    if isInitialLoad {
                        self.isLoadingGroups = false
                        self.errorMessage = nil
                    } else {
                        self.isLoadingMoreGroups = false
                    }
                }
            } else {
                DispatchQueue.main.async {
                    guard generation == self.groupsFetchGeneration else { return }
                    if !isInitialLoad && self.currentGroupPage == page { self.currentGroupPage -= 1 }
                    self.isLoadingGroups = false
                    self.isLoadingMoreGroups = false
                }
            }
        }
    }
    
    func fetchGroup(groupId: String, completion: @escaping (StashGroup?) -> Void) {
        let variables: [String: Any] = ["id": groupId]
        let query = GraphQLQueries.queryWithFragments("findGroup")
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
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
