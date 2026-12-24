//
//  StashDBViewModel+HomeRows.swift
//  stashy
//

import Foundation

extension StashDBViewModel {
    /// A Home row request is on its way (pull to refresh keeps its spinner while this is true).
    var isFetchingAnyHomeRow: Bool { !isFetchingHomeRows.isEmpty }

    /// The observable state of one dashboard row. Created on first use and kept for
    /// the lifetime of the view model, so a row keeps its store across remounts.
    func homeRowStore(for config: HomeRowConfig) -> HomeRowStore {
        let key = config.storeKey
        if let store = homeRowStores[key] { return store }
        let store = HomeRowStore()
        store.scenes = homeRowScenes[key] ?? []
        store.performers = homeRowPerformers[key] ?? []
        store.studios = homeRowStudios[key] ?? []
        store.galleries = homeRowGalleries[key] ?? []
        store.isLoading = homeRowLoadingState[key] ?? true
        homeRowStores[key] = store
        return store
    }

    /// Pushes changed entries of a home-row dictionary into the matching stores.
    /// Only keys whose value actually changed publish, and only stores that exist.
    func syncHomeRowStores<Value: Equatable>(
        _ old: [HomeRowKey: Value],
        _ new: [HomeRowKey: Value],
        apply: (HomeRowStore, Value?) -> Void
    ) {
        for key in Set(old.keys).union(new.keys) where old[key] != new[key] {
            guard let store = homeRowStores[key] else { continue }
            apply(store, new[key])
        }
    }

    /// How long a loaded row counts as fresh for `loadHomeRowIfNeeded`: the whole session.
    /// Home reloads only on pull to refresh, a server switch or a new default filter — those
    /// clear the rows, and an empty row always loads.
    static let homeRowFreshness: TimeInterval = .infinity

    /// Loads a row unless it was loaded recently. Replaces the old “refresh every row on
    /// every appear”, which refetched the whole dashboard after each detail page.
    /// Honors the default dashboard filter: while saved filters are still loading and
    /// the filter is not known yet, the row waits (the caller re-runs on filter changes).
    func loadHomeRowIfNeeded(config: HomeRowConfig, maxAge: TimeInterval = StashDBViewModel.homeRowFreshness) {
        // A custom row brings its own saved filter; the default dashboard filter is not its business.
        if config.type == .customFilter {
            loadCustomFilterHomeRowIfNeeded(config: config, maxAge: maxAge)
            return
        }
        if let filterId = TabManager.shared.getDefaultFilterId(for: .dashboard),
           savedFilters[filterId] == nil, isLoadingSavedFilters {
            return
        }
        let store = homeRowStore(for: config)
        if !store.isEmpty, let loadedAt = store.lastLoadedAt,
           Date().timeIntervalSince(loadedAt) < maxAge {
            return
        }
        refreshHomeRow(config: config, limit: 10)
    }

    private func markHomeRowLoaded(_ config: HomeRowConfig) {
        homeRowStore(for: config).lastLoadedAt = Date()
    }
    
    // MARK: - Home Tab Support
    
    /// Convenience: dispatch to the correct fetch method based on row content type.
    func refreshHomeRow(config: HomeRowConfig, limit: Int = 10) {
        // Last Played leaves out the scenes hidden on this device: fetch that many more, so
        // the row still shows its ten.
        #if !os(tvOS)
        let limit = config.type == .lastPlayed ? limit + min(LastPlayedHiddenStore.shared.count, 40) : limit
        #endif
        switch config.type {
        case .customFilter:
            fetchCustomFilterHomeRow(config: config, limit: limit)
        case .newPerformers, .performersHighestSceneCount, .performersHighestOCount, .performersHighestRating:
            fetchPerformersForHomeRow(config: config, limit: limit, forceRefresh: true) { _ in }
        case .newStudios, .studiosHighestSceneCount:
            fetchStudiosForHomeRow(config: config, limit: limit, forceRefresh: true) { _ in }
        case .newGalleries, .recentlyUpdatedGalleries, .galleriesHighestImageCount:
            fetchGalleriesForHomeRow(config: config, limit: limit, forceRefresh: true) { _ in }
        default:
            fetchScenesForHomeRow(config: config, limit: limit, forceRefresh: true) { _ in }
        }
    }

    func fetchScenesForHomeRow(config: HomeRowConfig, limit: Int = 10, forceRefresh: Bool = false, completion: @escaping ([Scene]) -> Void) {
        let sort: SceneSortOption?
        switch config.type {
        case .lastPlayed: sort = .lastPlayedAtDesc
        case .lastAdded3Min: sort = .createdAtDesc
        case .newest3Min: sort = .dateDesc
        case .mostViewed3Min: sort = .playCountDesc
        case .topCounter3Min: sort = .oCounterDesc
        case .topRating3Min: sort = .ratingDesc
        case .random: sort = .random
        default: sort = nil
        }

        // The default dashboard filter, without its own order: the row brings one.
        var criteria: [String: Any] = [:]
        if let filterId = TabManager.shared.getDefaultFilterId(for: .dashboard),
           let filterDict = savedFilters[filterId]?.filterDict {
            criteria = sanitizeFilter(filterDict)
            criteria["sort"] = nil
            criteria["direction"] = nil
        }

        loadHomeRow(
            config, limit: limit, forceRefresh: forceRefresh,
            rows: \.homeRowScenes, query: "findScenes", filterKey: "scene_filter", criteria: criteria, sort: sort, randomSeed: .scenes,
            answer: { (response: AltScenesResponse) in response.data?.findScenes?.scenes },
            completion: completion
        )
    }

    func fetchPerformersForHomeRow(config: HomeRowConfig, limit: Int = 10, forceRefresh: Bool = false, completion: @escaping ([Performer]) -> Void) {
        let sort: PerformerSortOption?
        switch config.type {
        case .newPerformers: sort = .createdAtDesc
        case .performersHighestSceneCount: sort = .sceneCountDesc
        case .performersHighestOCount: sort = .oCountDesc
        case .performersHighestRating: sort = .ratingDesc
        default: sort = nil
        }
        loadHomeRow(
            config, limit: limit, forceRefresh: forceRefresh,
            rows: \.homeRowPerformers, query: "findPerformers", filterKey: "performer_filter", sort: sort, randomSeed: .performers,
            answer: { (response: PerformersResponse) in response.data?.findPerformers.performers },
            completion: completion
        )
    }

    func fetchStudiosForHomeRow(config: HomeRowConfig, limit: Int = 10, forceRefresh: Bool = false, completion: @escaping ([Studio]) -> Void) {
        let sort: StudioSortOption?
        switch config.type {
        case .newStudios: sort = .createdAtDesc
        case .studiosHighestSceneCount: sort = .sceneCountDesc
        default: sort = nil
        }
        loadHomeRow(
            config, limit: limit, forceRefresh: forceRefresh,
            rows: \.homeRowStudios, query: "findStudios", filterKey: "studio_filter", sort: sort, randomSeed: .studios,
            answer: { (response: StudiosResponse) in response.data?.findStudios.studios },
            completion: completion
        )
    }

    func fetchGalleriesForHomeRow(config: HomeRowConfig, limit: Int = 10, forceRefresh: Bool = false, completion: @escaping ([Gallery]) -> Void) {
        let sort: GallerySortOption?
        switch config.type {
        case .newGalleries: sort = .createdAtDesc
        case .recentlyUpdatedGalleries: sort = .updatedAtDesc
        case .galleriesHighestImageCount: sort = .imageCountDesc
        default: sort = nil
        }
        loadHomeRow(
            config, limit: limit, forceRefresh: forceRefresh,
            rows: \.homeRowGalleries, query: "findGalleries", filterKey: "gallery_filter", sort: sort, randomSeed: .galleries,
            answer: { (response: GalleriesResponse) in response.data?.findGalleries.galleries },
            completion: completion
        )
    }

    /// Loads one built-in row, unless it is cached (without `forceRefresh`) or already on its way.
    /// `sort` is `nil` when the row's type belongs to another kind: the row stays empty.
    private func loadHomeRow<Item, Response: Decodable>(
        _ config: HomeRowConfig,
        limit: Int,
        forceRefresh: Bool,
        rows: ReferenceWritableKeyPath<StashDBViewModel, [HomeRowKey: [Item]]>,
        query: String,
        filterKey: String,
        criteria: [String: Any] = [:],
        sort: (any ListSortOption)?,
        randomSeed: RandomSeedKind,
        answer: @escaping (Response) -> [Item]?,
        completion: @escaping ([Item]) -> Void
    ) {
        let key = config.storeKey
        if !forceRefresh, let cached = self[keyPath: rows][key], !cached.isEmpty {
            completion(cached)
            return
        }
        if isFetchingHomeRows.contains(key) || homeRowLoadingState[key] == true { return }

        guard let sort else {
            homeRowLoadingState[key] = false
            completion([])
            return
        }
        var variables: [String: Any] = ["filter": findFilter(page: 1, perPage: limit, sort: sort, randomSeed: randomSeed)]
        if !criteria.isEmpty { variables[filterKey] = criteria }
        guard let bodyString = Self.requestBody(GraphQLQueries.queryWithFragments(query), variables) else {
            homeRowLoadingState[key] = false
            completion([])
            return
        }

        isFetchingHomeRows.insert(key)
        homeRowLoadingState[key] = true
        performGraphQLQuery(query: bodyString) { [weak self] (response: Response?) in
            DispatchQueue.main.async {
                let items = response.flatMap(answer) ?? []
                if let self {
                    self.homeRowLoadingState[key] = false
                    self.isFetchingHomeRows.remove(key)
                    self[keyPath: rows][key] = items
                    self.markHomeRowLoaded(config)
                }
                completion(items)
            }
        }
    }

    // MARK: - Custom filter rows (Home)

    /// What a custom row shows: kind, filter id and the filter's definition (a changed filter reloads it).
    func customHomeRowSignature(_ config: HomeRowConfig) -> String {
        let hash = config.filterId.flatMap { savedFilters[$0] }?.hashValue ?? 0
        return "\(config.filterMode?.rawValue ?? "")|\(config.filterId ?? "")|\(hash)|\(config.sortRaw ?? "")"
    }

    /// Field, direction and display name of a kind's sort option, for a custom row built from a
    /// sort (`HomeRowConfig.sortRaw`). `nil` when the raw value is not one of the kind's options.
    static func customRowSortOption(mode: FilterMode?, raw: String?) -> (field: String, direction: String, name: String)? {
        guard let raw else { return nil }
        switch mode {
        case .scenes: return SceneSortOption(rawValue: raw).map { ($0.sortField, $0.direction, $0.displayName) }
        case .performers: return PerformerSortOption(rawValue: raw).map { ($0.sortField, $0.direction, $0.displayName) }
        case .studios: return StudioSortOption(rawValue: raw).map { ($0.sortField, $0.direction, $0.displayName) }
        case .galleries: return GallerySortOption(rawValue: raw).map { ($0.sortField, $0.direction, $0.displayName) }
        default: return nil
        }
    }

    private func loadCustomFilterHomeRowIfNeeded(config: HomeRowConfig, maxAge: TimeInterval) {
        // A sort row needs no saved filter.
        let filterKnown = config.filterId == nil && config.sortRaw != nil
            || config.filterId.flatMap { savedFilters[$0] } != nil
        // Saved filters are still on their way: the row waits (Home re-runs once they are in).
        if !filterKnown && !savedFiltersSettled { return }
        let key = config.storeKey
        let store = homeRowStore(for: config)
        let hasResult = homeRowScenes[key] != nil || homeRowPerformers[key] != nil
            || homeRowStudios[key] != nil || homeRowGalleries[key] != nil
        if hasResult, store.loadedSignature == customHomeRowSignature(config),
           let loadedAt = store.lastLoadedAt, Date().timeIntervalSince(loadedAt) < maxAge {
            return
        }
        fetchCustomFilterHomeRow(config: config, limit: 10)
    }

    /// The sort option a saved filter encodes for one list kind: the stashy `sortRaw`, then the
    /// filter's own `sortby` / direction matched against the kind's options. `nil` when none fits.
    static func savedFilterSortOption<S>(_ filter: SavedFilter, _ type: S.Type) -> S?
    where S: ListSortOption & CaseIterable & RawRepresentable, S.RawValue == String {
        if let stored = filter.stashySortRaw, let option = S(rawValue: stored) { return option }
        guard let pair = filter.encodedSortPair else { return nil }
        var field = pair.field.lowercased()
        if field.hasPrefix("random") { return S(rawValue: "random") }
        if field == "rating100" { field = "rating" }
        let direction = pair.direction.uppercased()
        return S.allCases.first { $0.sortField == field && $0.direction == direction }
    }

    /// Sort field + direction for a custom row: the sort the row was built from, else the one of
    /// its saved filter. Options that need Stash 0.32 already fall back through their
    /// `sortField`; a field no option knows is only sent to a 0.32+ server.
    private func customHomeRowSort<S>(
        _ config: HomeRowConfig, _ filter: SavedFilter?, _ type: S.Type, seed: RandomSeedKind, fallback: S
    ) -> [String: Any]
    where S: ListSortOption & CaseIterable & RawRepresentable, S.RawValue == String {
        var field = fallback.sortField
        var direction = fallback.direction
        let option = config.filterId == nil
            ? config.sortRaw.flatMap(S.init(rawValue:))
            : filter.flatMap { Self.savedFilterSortOption($0, type) }
        if let option {
            field = option.sortField
            direction = option.direction
        } else if StashServerCapabilities.supports032, let pair = filter?.encodedSortPair {
            field = pair.field
            direction = pair.direction.uppercased()
        }
        return ["sort": field == "random" ? randomSort(seed) : field, "direction": direction]
    }

    private func finishCustomHomeRow(_ config: HomeRowConfig, signature: String) {
        let key = config.storeKey
        homeRowLoadingState[key] = false
        isFetchingHomeRows.remove(key)
        let store = homeRowStore(for: config)
        store.loadedSignature = signature
        store.lastLoadedAt = Date()
    }

    /// First page of a custom row: the saved filter's criteria and its own sort, for scenes,
    /// performers, studios or galleries. Stored under the row id, not under a row type.
    func fetchCustomFilterHomeRow(config: HomeRowConfig, limit: Int = 10) {
        let key = config.storeKey
        guard !isFetchingHomeRows.contains(key) else { return }
        let store = homeRowStore(for: config)

        // Built from a sort: no saved filter, the whole library in that order.
        let sortOnly = config.filterId == nil
            ? Self.customRowSortOption(mode: config.filterMode, raw: config.sortRaw) : nil
        let filter = config.filterId.flatMap { savedFilters[$0] }
        guard let mode = config.filterMode,
              sortOnly != nil || (filter != nil && filter?.mode == mode) else {
            // The filter is gone (deleted on the server): normal empty state with a hint.
            homeRowScenes[key] = []
            homeRowPerformers[key] = []
            homeRowStudios[key] = []
            homeRowGalleries[key] = []
            store.missingFilter = true
            finishCustomHomeRow(config, signature: customHomeRowSignature(config))
            return
        }
        store.missingFilter = false

        // `criteriaObjectFilter()` lives in the filter editor, which tvOS does not build
        // (custom rows are not offered there).
        #if os(tvOS)
        let rawCriteria = (filter?.object_filter?.value as? [String: Any]) ?? filter?.filterDict ?? [:]
        #else
        let rawCriteria = filter?.criteriaObjectFilter() ?? [:]
        #endif
        let criteria = sanitizeFilter(rawCriteria)

        switch mode {
        case .scenes:
            loadCustomHomeRow(
                config, limit: limit, criteria: criteria, rows: \.homeRowScenes,
                query: "findScenes", filterKey: "scene_filter",
                order: customHomeRowSort(config, filter, SceneSortOption.self, seed: .scenes, fallback: .dateDesc)
            ) { (response: AltScenesResponse) in response.data?.findScenes?.scenes }
        case .performers:
            loadCustomHomeRow(
                config, limit: limit, criteria: criteria, rows: \.homeRowPerformers,
                query: "findPerformers", filterKey: "performer_filter",
                order: customHomeRowSort(config, filter, PerformerSortOption.self, seed: .performers, fallback: .nameAsc)
            ) { (response: PerformersResponse) in response.data?.findPerformers.performers }
        case .studios:
            loadCustomHomeRow(
                config, limit: limit, criteria: criteria, rows: \.homeRowStudios,
                query: "findStudios", filterKey: "studio_filter",
                order: customHomeRowSort(config, filter, StudioSortOption.self, seed: .studios, fallback: .nameAsc)
            ) { (response: StudiosResponse) in response.data?.findStudios.studios }
        case .galleries:
            loadCustomHomeRow(
                config, limit: limit, criteria: criteria, rows: \.homeRowGalleries,
                query: "findGalleries", filterKey: "gallery_filter",
                order: customHomeRowSort(config, filter, GallerySortOption.self, seed: .galleries, fallback: .dateDesc)
            ) { (response: GalleriesResponse) in response.data?.findGalleries.galleries }
        default:
            homeRowLoadingState[key] = false
        }
    }

    private func loadCustomHomeRow<Item, Response: Decodable>(
        _ config: HomeRowConfig,
        limit: Int,
        criteria: [String: Any],
        rows: ReferenceWritableKeyPath<StashDBViewModel, [HomeRowKey: [Item]]>,
        query: String,
        filterKey: String,
        order: [String: Any],
        answer: @escaping (Response) -> [Item]?
    ) {
        let key = config.storeKey
        let signature = customHomeRowSignature(config)
        var variables: [String: Any] = ["filter": order.merging(["page": 1, "per_page": limit]) { order, _ in order }]
        if !criteria.isEmpty { variables[filterKey] = criteria }
        guard let bodyString = Self.requestBody(GraphQLQueries.queryWithFragments(query), variables) else {
            homeRowLoadingState[key] = false
            return
        }

        isFetchingHomeRows.insert(key)
        homeRowLoadingState[key] = true
        performGraphQLQuery(query: bodyString) { [weak self] (response: Response?) in
            DispatchQueue.main.async {
                guard let self else { return }
                self[keyPath: rows][key] = response.flatMap(answer) ?? []
                self.finishCustomHomeRow(config, signature: signature)
            }
        }
    }
}
