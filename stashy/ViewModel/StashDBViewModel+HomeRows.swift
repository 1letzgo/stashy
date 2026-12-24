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
        let rowType = config.storeKey
        
        // Return cached data immediately if available
        if !forceRefresh {
            if let cached = homeRowScenes[rowType], !cached.isEmpty {
                completion(cached)
                return
            }
        }
        
        // Already loading this row? Don't start another request
        if isFetchingHomeRows.contains(rowType) || homeRowLoadingState[rowType] == true {
            return
        }
        
        isFetchingHomeRows.insert(rowType)
        homeRowLoadingState[rowType] = true
        
        var sceneFilter: [String: Any] = [:]
        var sortField = "date"
        var sortDirection = "DESC"
        
        func setSort(_ option: SceneSortOption) {
            sortField = option.sortField
            sortDirection = option.direction
        }
        
        // Check for Default Dashboard Filter
        if let filterId = TabManager.shared.getDefaultFilterId(for: .dashboard),
           let savedFilter = savedFilters[filterId] {
            // Apply saved filter criteria
            if let criteria = savedFilter.filterDict {
                 // Clean up criteria to ensure we don't have conflicting sorts? 
                 // We use sanitizeFilter to handle compatibility (e.g. orientation without modifier)
                 let sanitized = sanitizeFilter(criteria)
                 
                 for (key, value) in sanitized {
                     if key == "sort" || key == "direction" { continue } // Skip sort from filter, use row logic
                     sceneFilter[key] = value
                 }
            }
        }
        
        switch config.type {
        case .lastPlayed:
            setSort(.lastPlayedAtDesc)
        case .lastAdded3Min:
            setSort(.createdAtDesc)
        case .newest3Min:
            setSort(.dateDesc)
        case .mostViewed3Min:
            setSort(.playCountDesc)
        case .topCounter3Min:
            setSort(.oCounterDesc)
        case .topRating3Min:
            setSort(.ratingDesc)
        case .random:
            setSort(.random)
        case .statistics, .channels, .recommendations, .forgottenFavorites, .customFilter, .newPerformers, .performersHighestSceneCount, .performersHighestOCount, .performersHighestRating, .newStudios, .studiosHighestSceneCount, .newGalleries, .recentlyUpdatedGalleries, .galleriesHighestImageCount:
            homeRowLoadingState[rowType] = false
            completion([])
            return
        }
        
        // Construct the query
        let perPage = limit
        
        // Apply stable random seed if sort is random
        let finalSortField = sortField == "random" ? randomSort(.scenes) : sortField
        
        let queryVariables: [String: Any] = [
            "filter": [
                "page": 1,
                "per_page": perPage,
                "sort": finalSortField,
                "direction": sortDirection
            ],
            "scene_filter": sceneFilter
        ]
        let gqlQuery = GraphQLQueries.queryWithFragments("findScenes")
        
        let body: [String: Any] = [
            "query": gqlQuery,
            "variables": queryVariables
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            homeRowLoadingState[rowType] = false
            isFetchingHomeRows.remove(rowType)
            completion([])
            return
        }
        
        performGraphQLQuery(query: bodyString) { [weak self] (response: AltScenesResponse?) in
            DispatchQueue.main.async {
                self?.homeRowLoadingState[rowType] = false
                self?.isFetchingHomeRows.remove(rowType)
                let scenes = response?.data?.findScenes?.scenes ?? []
                // Cache the result
                self?.homeRowScenes[rowType] = scenes
                self?.markHomeRowLoaded(config)
                completion(scenes)
            }
        }
    }
    
    func fetchPerformersForHomeRow(config: HomeRowConfig, limit: Int = 10, forceRefresh: Bool = false, completion: @escaping ([Performer]) -> Void) {
        let rowType = config.storeKey
        
        // Return cached data immediately if available
        if !forceRefresh {
            if let cached = homeRowPerformers[rowType], !cached.isEmpty {
                completion(cached)
                return
            }
        }
        
        // Already loading this row? Don't start another request
        if isFetchingHomeRows.contains(rowType) || homeRowLoadingState[rowType] == true {
            return
        }
        
        isFetchingHomeRows.insert(rowType)
        homeRowLoadingState[rowType] = true
        
        let performerFilter: [String: Any] = [:]
        var sortField = "name"
        var sortDirection = "ASC"
        
        func setSort(_ option: PerformerSortOption) {
            sortField = option.sortField
            sortDirection = option.direction
        }
        
        switch config.type {
        case .newPerformers:
            setSort(.createdAtDesc)
        case .performersHighestSceneCount:
            setSort(.sceneCountDesc)
        case .performersHighestOCount:
            setSort(.oCountDesc)
        case .performersHighestRating:
            setSort(.ratingDesc)
        default:
            homeRowLoadingState[rowType] = false
            completion([])
            return
        }
        
        // Construct the query
        let perPage = limit
        
        let queryVariables: [String: Any] = [
            "filter": [
                "page": 1,
                "per_page": perPage,
                "sort": sortField,
                "direction": sortDirection
            ],
            "performer_filter": performerFilter
        ]
        
        let gqlQuery = GraphQLQueries.queryWithFragments("findPerformers")
        
        let body: [String: Any] = [
            "query": gqlQuery,
            "variables": queryVariables
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            homeRowLoadingState[rowType] = false
            isFetchingHomeRows.remove(rowType)
            completion([])
            return
        }
        
        performGraphQLQuery(query: bodyString) { [weak self] (response: PerformersResponse?) in
            DispatchQueue.main.async {
                self?.homeRowLoadingState[rowType] = false
                self?.isFetchingHomeRows.remove(rowType)
                let performers = response?.data?.findPerformers.performers ?? []
                // Cache the result
                self?.homeRowPerformers[rowType] = performers
                self?.markHomeRowLoaded(config)
                completion(performers)
            }
        }
    }
    
    func fetchStudiosForHomeRow(config: HomeRowConfig, limit: Int = 10, forceRefresh: Bool = false, completion: @escaping ([Studio]) -> Void) {
        let rowType = config.storeKey
        
        // Return cached data immediately if available
        if !forceRefresh {
            if let cached = homeRowStudios[rowType], !cached.isEmpty {
                completion(cached)
                return
            }
        }
        
        // Already loading this row? Don't start another request
        if isFetchingHomeRows.contains(rowType) || homeRowLoadingState[rowType] == true {
            return
        }
        
        isFetchingHomeRows.insert(rowType)
        homeRowLoadingState[rowType] = true
        
        var sortField = "name"
        var sortDirection = "ASC"
        
        func setSort(_ option: StudioSortOption) {
            sortField = option.sortField
            sortDirection = option.direction
        }
        
        switch config.type {
        case .newStudios:
            setSort(.createdAtDesc)
        case .studiosHighestSceneCount:
            setSort(.sceneCountDesc)
        default:
            homeRowLoadingState[rowType] = false
            completion([])
            return
        }
        
        // Construct the query
        let perPage = limit
        
        let queryVariables: [String: Any] = [
            "filter": [
                "page": 1,
                "per_page": perPage,
                "sort": sortField,
                "direction": sortDirection
            ]
        ]
        
        let gqlQuery = GraphQLQueries.queryWithFragments("findStudios")
        
        let body: [String: Any] = [
            "query": gqlQuery,
            "variables": queryVariables
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            homeRowLoadingState[rowType] = false
            isFetchingHomeRows.remove(rowType)
            completion([])
            return
        }
        
        performGraphQLQuery(query: bodyString) { [weak self] (response: StudiosResponse?) in
            DispatchQueue.main.async {
                self?.homeRowLoadingState[rowType] = false
                self?.isFetchingHomeRows.remove(rowType)
                let studios = response?.data?.findStudios.studios ?? []
                // Cache the result
                self?.homeRowStudios[rowType] = studios
                self?.markHomeRowLoaded(config)
                completion(studios)
            }
        }
    }
    
    func fetchGalleriesForHomeRow(config: HomeRowConfig, limit: Int = 10, forceRefresh: Bool = false, completion: @escaping ([Gallery]) -> Void) {
        let rowType = config.storeKey
        
        // Return cached data immediately if available
        if !forceRefresh {
            if let cached = homeRowGalleries[rowType], !cached.isEmpty {
                completion(cached)
                return
            }
        }
        
        // Already loading this row? Don't start another request
        if isFetchingHomeRows.contains(rowType) || homeRowLoadingState[rowType] == true {
            return
        }
        
        isFetchingHomeRows.insert(rowType)
        homeRowLoadingState[rowType] = true
        
        var sortField = "title"
        var sortDirection = "ASC"
        
        func setSort(_ option: GallerySortOption) {
            sortField = option.sortField
            sortDirection = option.direction
        }
        
        switch config.type {
        case .newGalleries:
            setSort(.createdAtDesc)
        case .recentlyUpdatedGalleries:
            setSort(.updatedAtDesc)
        case .galleriesHighestImageCount:
            setSort(.imageCountDesc)
        default:
            homeRowLoadingState[rowType] = false
            completion([])
            return
        }
        
        // Construct the query
        let perPage = limit
        
        let queryVariables: [String: Any] = [
            "filter": [
                "page": 1,
                "per_page": perPage,
                "sort": sortField,
                "direction": sortDirection
            ]
        ]
        
        let gqlQuery = GraphQLQueries.queryWithFragments("findGalleries")
        
        let body: [String: Any] = [
            "query": gqlQuery,
            "variables": queryVariables
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            homeRowLoadingState[rowType] = false
            isFetchingHomeRows.remove(rowType)
            completion([])
            return
        }
        
        performGraphQLQuery(query: bodyString) { [weak self] (response: GalleriesResponse?) in
            DispatchQueue.main.async {
                self?.homeRowLoadingState[rowType] = false
                self?.isFetchingHomeRows.remove(rowType)
                let galleries = response?.data?.findGalleries.galleries ?? []
                // Cache the result
                self?.homeRowGalleries[rowType] = galleries
                self?.markHomeRowLoaded(config)
                completion(galleries)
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
    static func savedFilterSortOption<S: CaseIterable>(
        _ filter: SavedFilter, _ type: S.Type,
        raw: (String) -> S?, field: (S) -> String, direction: (S) -> String
    ) -> S? {
        if let stored = filter.stashySortRaw, let option = raw(stored) { return option }
        guard let pair = filter.encodedSortPair else { return nil }
        var f = pair.field.lowercased()
        if f.hasPrefix("random") { return raw("random") }
        if f == "rating100" { f = "rating" }
        let d = pair.direction.uppercased()
        return S.allCases.first { field($0) == f && direction($0) == d }
    }

    /// Sort field + direction for a custom row. Options that need Stash 0.32 already fall back
    /// through their `sortField`; a field no option knows is only sent to a 0.32+ server.
    private func customHomeRowSort<S: CaseIterable>(
        _ filter: SavedFilter, _ type: S.Type, seed: RandomSeedKind,
        raw: (String) -> S?, field: (S) -> String, direction: (S) -> String,
        fallback: (field: String, direction: String)
    ) -> (field: String, direction: String) {
        var result = fallback
        if let option = Self.savedFilterSortOption(filter, type, raw: raw, field: field, direction: direction) {
            result = (field(option), direction(option))
        } else if StashServerCapabilities.supports032, let pair = filter.encodedSortPair {
            result = (pair.field, pair.direction.uppercased())
        }
        if result.field == "random" { result.field = randomSort(seed) }
        return result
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
        let signature = customHomeRowSignature(config)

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
            finishCustomHomeRow(config, signature: signature)
            return
        }
        store.missingFilter = false

        var sort: (field: String, direction: String) = (sortOnly?.field ?? "", sortOnly?.direction ?? "")
        let queryName: String
        let filterKey: String
        switch mode {
        case .scenes:
            if sort.field == "random" { sort.field = randomSort(.scenes) }
            if let filter { sort = customHomeRowSort(filter, SceneSortOption.self, seed: .scenes,
                                     raw: { SceneSortOption(rawValue: $0) }, field: { $0.sortField }, direction: { $0.direction },
                                     fallback: ("date", "DESC")) }
            queryName = "findScenes"; filterKey = "scene_filter"
        case .performers:
            if sort.field == "random" { sort.field = randomSort(.performers) }
            if let filter { sort = customHomeRowSort(filter, PerformerSortOption.self, seed: .performers,
                                     raw: { PerformerSortOption(rawValue: $0) }, field: { $0.sortField }, direction: { $0.direction },
                                     fallback: ("name", "ASC")) }
            queryName = "findPerformers"; filterKey = "performer_filter"
        case .studios:
            if sort.field == "random" { sort.field = randomSort(.studios) }
            if let filter { sort = customHomeRowSort(filter, StudioSortOption.self, seed: .studios,
                                     raw: { StudioSortOption(rawValue: $0) }, field: { $0.sortField }, direction: { $0.direction },
                                     fallback: ("name", "ASC")) }
            queryName = "findStudios"; filterKey = "studio_filter"
        case .galleries:
            if sort.field == "random" { sort.field = randomSort(.galleries) }
            if let filter { sort = customHomeRowSort(filter, GallerySortOption.self, seed: .galleries,
                                     raw: { GallerySortOption(rawValue: $0) }, field: { $0.sortField }, direction: { $0.direction },
                                     fallback: ("date", "DESC")) }
            queryName = "findGalleries"; filterKey = "gallery_filter"
        default:
            homeRowLoadingState[key] = false
            return
        }

        var variables: [String: Any] = [
            "filter": [
                "page": 1,
                "per_page": limit,
                "sort": sort.field,
                "direction": sort.direction
            ]
        ]
        // `criteriaObjectFilter()` lives in the filter editor, which tvOS does not build
        // (custom rows are not offered there).
        #if os(tvOS)
        let rawCriteria = (filter?.object_filter?.value as? [String: Any]) ?? filter?.filterDict ?? [:]
        #else
        let rawCriteria = filter?.criteriaObjectFilter() ?? [:]
        #endif
        let criteria = sanitizeFilter(rawCriteria)
        if !criteria.isEmpty { variables[filterKey] = criteria }

        let body: [String: Any] = [
            "query": GraphQLQueries.queryWithFragments(queryName),
            "variables": variables
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            homeRowLoadingState[key] = false
            return
        }

        isFetchingHomeRows.insert(key)
        homeRowLoadingState[key] = true

        switch mode {
        case .scenes:
            performGraphQLQuery(query: bodyString) { [weak self] (response: AltScenesResponse?) in
                DispatchQueue.main.async {
                    self?.homeRowScenes[key] = response?.data?.findScenes?.scenes ?? []
                    self?.finishCustomHomeRow(config, signature: signature)
                }
            }
        case .performers:
            performGraphQLQuery(query: bodyString) { [weak self] (response: PerformersResponse?) in
                DispatchQueue.main.async {
                    self?.homeRowPerformers[key] = response?.data?.findPerformers.performers ?? []
                    self?.finishCustomHomeRow(config, signature: signature)
                }
            }
        case .studios:
            performGraphQLQuery(query: bodyString) { [weak self] (response: StudiosResponse?) in
                DispatchQueue.main.async {
                    self?.homeRowStudios[key] = response?.data?.findStudios.studios ?? []
                    self?.finishCustomHomeRow(config, signature: signature)
                }
            }
        default:
            performGraphQLQuery(query: bodyString) { [weak self] (response: GalleriesResponse?) in
                DispatchQueue.main.async {
                    self?.homeRowGalleries[key] = response?.data?.findGalleries.galleries ?? []
                    self?.finishCustomHomeRow(config, signature: signature)
                }
            }
        }
    }
}
