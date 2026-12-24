//
//  StashDBViewModel+Tags.swift
//  stashy
//

import Foundation

extension StashDBViewModel {
    func fetchTag(tagId: String, completion: @escaping (Tag?) -> Void) {
        let query = GraphQLQueries.tagQuery("findTag")
        
        let variables: [String: Any] = ["id": tagId]
        
        guard let bodyString = Self.requestBody(query, variables) else {
            completion(nil)
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: SingleTagResponse?) in
            DispatchQueue.main.async {
                completion(response?.data?.findTag)
            }
        }
    }
    
    func fetchTags(sortBy: TagSortOption = .nameAsc, searchQuery: String = "", isInitialLoad: Bool = true, filter: SavedFilter? = nil, liveFilter: [String: Any]? = nil) {
        if isInitialLoad {
            currentTagSortOption = sortBy
            currentTagSearchQuery = searchQuery
            currentTagFilter = filter
            currentTagLiveFilter = liveFilter ?? [:]
            tags = []
            hasMoreTags = true
            restartList(tagCatalogList)
        }

        // Tags are searched by name; a live name criterion wins over the search.
        var tagFilter = savedCriteria(currentTagFilter)
        if !currentTagSearchQuery.isEmpty {
            tagFilter["name"] = ["value": currentTagSearchQuery, "modifier": "INCLUDES"]
        }
        tagFilter.merge(currentTagLiveFilter) { _, live in live }

        // "Include sub-tag content" with the scene count sort: one page, sorted here.
        let sort = currentTagSortOption
        let sortsBySceneCountAll = TagHierarchy.sortsBySceneCountAll(sort.sortField)

        loadListPage(
            tagCatalogList,
            PagedListRequest(
                query: GraphQLQueries.tagQuery("findTags"),
                filterKey: "tag_filter",
                criteria: sanitizeFilter(tagFilter),
                sort: sort,
                randomSeed: .tags,
                perPage: tagsPerPage,
                sortsWholeList: sortsBySceneCountAll ? { TagHierarchy.sortedBySceneCountAll($0, ascending: sort.direction == "ASC") } : nil
            ),
            isInitialLoad: isInitialLoad,
            answer: { (response: TagsResponse) in response.data.map { ($0.findTags.tags, $0.findTags.count) } }
        )
    }

    func loadMoreTags() {
        fetchTags(isInitialLoad: false)
    }
}
