//
//  StashDBViewModel+Tags.swift
//  stashy
//

import Foundation

extension StashDBViewModel {
    func fetchTag(tagId: String, completion: @escaping (Tag?) -> Void) {
        let query = GraphQLQueries.tagQuery("findTag")
        
        let variables: [String: Any] = ["id": tagId]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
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
            currentTagPage = 1
            tags = []
            tagsFetchGeneration += 1
            isLoadingMoreTags = false
            currentTagLiveFilter = liveFilter ?? [:]
        }
        currentTagSortOption = sortBy
        currentTagSearchQuery = searchQuery
        currentTagFilter = filter
        hasMoreTags = true
        
        loadTagsPage(page: currentTagPage, sortBy: sortBy, searchQuery: searchQuery, isInitialLoad: isInitialLoad, filter: filter)
    }
    
    func loadMoreTags() {
        guard !isLoadingMoreTags && hasMoreTags else { return }
        currentTagPage += 1
        loadTagsPage(page: currentTagPage, sortBy: currentTagSortOption, searchQuery: currentTagSearchQuery, isInitialLoad: false, filter: currentTagFilter)
    }
    
    private func loadTagsPage(page: Int, sortBy: TagSortOption, searchQuery: String = "", isInitialLoad: Bool = true, filter: SavedFilter? = nil) {
        if isInitialLoad {
            isLoadingTags = true
        } else {
            isLoadingMoreTags = true
        }
        let generation = tagsFetchGeneration
        
        var tagFilter: [String: Any] = [:]
        
        // Use saved filter if provided
        if let savedFilter = filter {
            if let dict = savedFilter.filterDict {
                tagFilter = sanitizeFilter(dict)
            } else if let obj = savedFilter.object_filter, let objDict = obj.value as? [String: Any] {
                tagFilter = sanitizeFilter(objDict)
            }
        }
        
        // Add search query to the filter
        if !searchQuery.isEmpty {
            tagFilter["name"] = [
                "value": searchQuery,
                "modifier": "INCLUDES"
            ]
        }
        
        // "Include sub-tag content" with the scene count sort: one page, sorted here.
        let sortsBySceneCountAll = TagHierarchy.sortsBySceneCountAll(sortBy.sortField)
        let ascending = sortBy.direction == "ASC"

        // Variables for GraphQL
        let variables: [String: Any] = [
            "filter": [
                "page": page,
                "per_page": sortsBySceneCountAll ? -1 : tagsPerPage,
                "sort": sortBy.sortField == "random" ? randomSort(.tags) : sortBy.sortField,
                "direction": sortBy.direction
            ],
            "tag_filter": sanitizeFilter(currentTagLiveFilter.isEmpty ? tagFilter : tagFilter.merging(currentTagLiveFilter) { _, new in new })
        ]
        
        let query = GraphQLQueries.tagQuery("findTags")
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: TagsResponse?) in
            if let tagsResult = response?.data?.findTags {
                DispatchQueue.main.async {
                    guard generation == self.tagsFetchGeneration else { return }
                    if isInitialLoad {
                        self.tags = sortsBySceneCountAll
                            ? TagHierarchy.sortedBySceneCountAll(tagsResult.tags, ascending: ascending)
                            : tagsResult.tags
                        self.totalTags = tagsResult.count
                    } else {
                        self.tags.append(contentsOf: tagsResult.tags)
                    }
                    
                    self.hasMoreTags = !sortsBySceneCountAll && tagsResult.tags.count == self.tagsPerPage
                    
                    if isInitialLoad {
                        self.isLoadingTags = false
                        self.errorMessage = nil // Clear error on success
                    } else {
                        self.isLoadingMoreTags = false
                    }
                }
            } else {
                DispatchQueue.main.async {
                    guard generation == self.tagsFetchGeneration else { return }
                    if !isInitialLoad && self.currentTagPage == page { self.currentTagPage -= 1 }
                    self.isLoadingTags = false
                    self.isLoadingMoreTags = false
                }
            }
        }
    }
}
