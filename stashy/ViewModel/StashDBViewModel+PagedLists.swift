//
//  StashDBViewModel+PagedLists.swift
//  stashy
//

import Foundation

/// Where a paged list keeps its state in the view model.
struct PagedList<Item> {
    typealias Field<Value> = ReferenceWritableKeyPath<StashDBViewModel, Value>

    let items: Field<[Item]>
    let total: Field<Int>
    /// The last page that arrived.
    let page: Field<Int>
    let hasMore: Field<Bool>
    let isLoading: Field<Bool>
    /// Set while a further page loads. `nil`: the list uses `isLoading` for every page.
    var isLoadingMore: Field<Bool>? = nil
}

/// What a paged list asks the server for.
struct PagedListRequest<Item> {
    let query: String
    /// Name of the criteria variable, for example `scene_filter`.
    let filterKey: String
    let criteria: [String: Any]
    let sort: any ListSortOption
    let randomSeed: StashDBViewModel.RandomSeedKind
    var search = ""
    let perPage: Int
    /// Set when the server cannot sort this way: the whole list comes at once and is sorted here.
    var sortsWholeList: (([Item]) -> [Item])? = nil
    /// A failed page ends the list instead of being asked for again on the next scroll.
    var endsListOnFailure = false
    var clearsGlobalErrorMessageOnStart = true
    /// Shown as `errorMessage` when the page fails and the request itself gave no reason.
    var failureText: String? = nil
    /// The first page clears `errorMessage` when it arrives.
    var clearsErrorMessageOnSuccess = true
}

/// The one way catalog and detail lists load their pages.
///
/// The first page replaces the rows, further pages are appended. Starting a list again (new
/// sort, filter or search) drops the answers still on their way, so an old answer never lands
/// in the new list.
extension StashDBViewModel {
    // MARK: - Request parts

    /// The criteria of a saved filter, sanitized. Empty without a filter.
    func savedCriteria(_ filter: SavedFilter?, isMarker: Bool = false) -> [String: Any] {
        guard let filter else { return [:] }
        if let dict = filter.filterDict { return sanitizeFilter(dict, isMarker: isMarker) }
        if let dict = filter.object_filter?.value as? [String: Any] { return sanitizeFilter(dict, isMarker: isMarker) }
        return [:]
    }

    /// Saved criteria with the live ones on top (a live criterion replaces the saved one).
    func criteria(saved: SavedFilter?, live: [String: Any]?) -> [String: Any] {
        let base = savedCriteria(saved)
        guard let live, !live.isEmpty else { return base }
        return sanitizeFilter(base.merging(live) { _, new in new })
    }

    /// Stash's `FindFilterType`: page, order and search text.
    func findFilter(page: Int, perPage: Int, sort: any ListSortOption, randomSeed: RandomSeedKind, search: String = "") -> [String: Any] {
        var find: [String: Any] = [
            "page": page,
            "per_page": perPage,
            "sort": sort.sortField == "random" ? randomSort(randomSeed) : sort.sortField,
            "direction": sort.direction
        ]
        if !search.isEmpty { find["q"] = search }
        return find
    }

    // MARK: - Loading

    /// Starts a list again at page 1. Rows and total stay until the answer arrives, unless the caller clears them.
    func restartList<Item>(_ list: PagedList<Item>) {
        invalidateList(list)
        self[keyPath: list.page] = 1
        if let isLoadingMore = list.isLoadingMore, self[keyPath: isLoadingMore] {
            self[keyPath: isLoadingMore] = false
        }
    }

    /// Answers still on their way for this list no longer count.
    func invalidateList<Item>(_ list: PagedList<Item>) {
        listGenerations[list.items, default: 0] += 1
    }

    func canLoadMore<Item>(of list: PagedList<Item>) -> Bool {
        let isLoadingMore = list.isLoadingMore.map { self[keyPath: $0] } ?? false
        return self[keyPath: list.hasMore] && !self[keyPath: list.isLoading] && !isLoadingMore
    }

    /// Loads page 1 (`isInitialLoad`, after `restartList`) or the page after the last one.
    /// A further page waits its turn: nothing happens while a page loads or at the end of the list.
    /// `finished` runs once the list is up to date, with `false` when the page failed.
    func loadListPage<Item, Response: Decodable>(
        _ list: PagedList<Item>,
        _ request: PagedListRequest<Item>,
        isInitialLoad: Bool,
        answer: @escaping (Response) -> (items: [Item], count: Int)?,
        finished: @escaping (_ success: Bool) -> Void = { _ in }
    ) {
        guard isInitialLoad || canLoadMore(of: list) else { return }
        let page = isInitialLoad ? 1 : self[keyPath: list.page] + 1
        let generation = listGenerations[list.items]
        self[keyPath: isInitialLoad ? list.isLoading : (list.isLoadingMore ?? list.isLoading)] = true

        let apply: (Response?) -> Void = { response in
            DispatchQueue.main.async {
                guard generation == self.listGenerations[list.items] else { return }
                let result = response.flatMap(answer)
                if let result {
                    if isInitialLoad {
                        self[keyPath: list.items] = request.sortsWholeList?(result.items) ?? result.items
                        self[keyPath: list.total] = result.count
                    } else {
                        self[keyPath: list.items].append(contentsOf: result.items)
                    }
                    self[keyPath: list.hasMore] = request.sortsWholeList == nil && result.items.count == request.perPage
                    self[keyPath: list.page] = page
                    if isInitialLoad, request.clearsErrorMessageOnSuccess { self.errorMessage = nil }
                } else {
                    if request.endsListOnFailure { self[keyPath: list.hasMore] = false }
                    if let failureText = request.failureText { self.errorMessage = self.errorMessage ?? failureText }
                }
                self[keyPath: list.isLoading] = false
                if let isLoadingMore = list.isLoadingMore { self[keyPath: isLoadingMore] = false }
                finished(result != nil)
            }
        }

        let variables: [String: Any] = [
            "filter": findFilter(
                page: page,
                perPage: request.sortsWholeList == nil ? request.perPage : -1,
                sort: request.sort,
                randomSeed: request.randomSeed,
                search: request.search
            ),
            request.filterKey: request.criteria
        ]
        guard let bodyString = Self.requestBody(request.query, variables) else {
            apply(nil)
            return
        }
        performGraphQLQuery(
            query: bodyString,
            clearsGlobalErrorMessageOnStart: request.clearsGlobalErrorMessageOnStart,
            completion: apply
        )
    }

    // MARK: - Catalog lists

    var performerCatalogList: PagedList<Performer> {
        PagedList(items: \.performers, total: \.totalPerformers, page: \.currentPerformerPage,
                  hasMore: \.hasMorePerformers, isLoading: \.isLoadingPerformers, isLoadingMore: \.isLoadingMorePerformers)
    }

    var studioCatalogList: PagedList<Studio> {
        PagedList(items: \.studios, total: \.totalStudios, page: \.currentStudioPage,
                  hasMore: \.hasMoreStudios, isLoading: \.isLoadingStudios, isLoadingMore: \.isLoadingMoreStudios)
    }

    var tagCatalogList: PagedList<Tag> {
        PagedList(items: \.tags, total: \.totalTags, page: \.currentTagPage,
                  hasMore: \.hasMoreTags, isLoading: \.isLoadingTags, isLoadingMore: \.isLoadingMoreTags)
    }

    var groupCatalogList: PagedList<StashGroup> {
        PagedList(items: \.groups, total: \.totalGroups, page: \.currentGroupPage,
                  hasMore: \.hasMoreGroups, isLoading: \.isLoadingGroups, isLoadingMore: \.isLoadingMoreGroups)
    }

    var galleryCatalogList: PagedList<Gallery> {
        PagedList(items: \.galleries, total: \.totalGalleries, page: \.currentGalleryPage,
                  hasMore: \.hasMoreGalleries, isLoading: \.isLoadingGalleries)
    }

    /// Server switch: answers of the old server must not land in the emptied lists.
    func invalidateCatalogLists() {
        invalidateList(performerCatalogList)
        invalidateList(studioCatalogList)
        invalidateList(tagCatalogList)
        invalidateList(groupCatalogList)
        invalidateList(galleryCatalogList)
    }
}
