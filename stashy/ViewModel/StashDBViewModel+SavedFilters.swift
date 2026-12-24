//
//  StashDBViewModel+SavedFilters.swift
//  stashy
//

import Foundation

extension StashDBViewModel {
    enum FilterMode: String, Codable {
        case scenes = "SCENES"
        case performers = "PERFORMERS"
        case studios = "STUDIOS"
        case galleries = "GALLERIES"
        case images = "IMAGES"
        case tags = "TAGS"
        case groups = "GROUPS"
        case sceneMarkers = "SCENE_MARKERS"
        case unknown = "UNKNOWN"

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self).uppercased()
            self = FilterMode(rawValue: string) ?? .unknown
        }

        /// The list `FilterMapper` encodes and decodes saved criteria for.
        var filterEntity: FilterMapper.Entity? {
            switch self {
            case .scenes: return .scenes
            case .performers: return .performers
            case .studios: return .studios
            case .galleries: return .galleries
            case .images: return .images
            case .tags: return .tags
            case .groups: return .groups
            case .sceneMarkers: return .markers
            case .unknown: return nil
            }
        }
    }

    struct SavedFilter: Codable, Identifiable, Hashable {
        let id: String
        let name: String
        let mode: FilterMode
        let filter: String?
        let object_filter: StashJSONValue?
        /// Stash UI / plugin metadata; stashy uses `stashy` key for live-preset round-trip (see ScenesView).
        let ui_options: StashJSONValue?
        /// Server-side list sort (`findScenes` / `findImages` `FindFilterType`).
        var find_filter: SavedFindFilter? = nil
        
        var filterDict: [String: Any]? {
            if let obj = object_filter {
                return obj.value as? [String: Any]
            }
            return uiFilterJSON
        }

        /// Raw Stash UI filter JSON (`sortby` / `sortdir` live here, not in `object_filter`).
        var uiFilterJSON: [String: Any]? {
            guard let str = filter, let data = str.data(using: .utf8) else { return nil }
            return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        }

        /// Sort encoded on the filter: stashy `sortRaw`, then `find_filter`, then the UI JSON.
        var encodedSortPair: (field: String, direction: String)? {
            if let field = find_filter?.sort?.trimmingCharacters(in: .whitespacesAndNewlines), !field.isEmpty {
                let dir = find_filter?.direction?.trimmingCharacters(in: .whitespacesAndNewlines)
                return (field, (dir?.isEmpty == false ? dir! : "DESC"))
            }
            if let dict = uiFilterJSON {
                let field = (dict["sort"] as? String)
                    ?? (dict["sortby"] as? String)
                    ?? (dict["sortBy"] as? String)
                let dir = (dict["direction"] as? String)
                    ?? (dict["sortdir"] as? String)
                    ?? (dict["sortDirection"] as? String)
                    ?? (dict["dir"] as? String)
                if let field, !field.isEmpty {
                    return (field, (dir?.isEmpty == false ? dir! : "DESC"))
                }
            }
            return nil
        }

        var stashySortRaw: String? {
            guard let ui = Self.stringKeyed(ui_options?.value),
                  let stashy = Self.stringKeyed(ui["stashy"]) else { return nil }
            if let raw = stashy["sortRaw"] as? String {
                let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                return t.isEmpty ? nil : t
            }
            return nil
        }

        /// Live-chip fragment written by stashy (`ui_options.stashy.liveFragment`).
        var stashyLiveFragment: [String: Any] {
            guard let ui = Self.stringKeyed(ui_options?.value),
                  let stashy = Self.stringKeyed(ui["stashy"]),
                  let live = Self.stringKeyed(stashy["liveFragment"]) else { return [:] }
            return live
        }

        var resolvedSceneSort: SceneSortOption? {
            if let raw = stashySortRaw, let opt = SceneSortOption(rawValue: raw) { return opt }
            if let pair = encodedSortPair { return SceneSortOption(graphqlField: pair.field, direction: pair.direction) }
            return nil
        }

        var resolvedImageSort: ImageSortOption? {
            if let raw = stashySortRaw, let opt = ImageSortOption(rawValue: raw) { return opt }
            if let pair = encodedSortPair { return ImageSortOption(graphqlField: pair.field, direction: pair.direction) }
            return nil
        }

        private static func stringKeyed(_ value: Any?) -> [String: Any]? {
            if let dict = value as? [String: Any] { return dict }
            if let dict = value as? [AnyHashable: Any] {
                var out: [String: Any] = [:]
                for (k, v) in dict {
                    if let s = k as? String { out[s] = v }
                }
                return out.isEmpty ? nil : out
            }
            return nil
        }
        
        static func == (lhs: SavedFilter, rhs: SavedFilter) -> Bool {
            return lhs.id == rhs.id
        }
        
        func hash(into hasher: inout Hasher) {
            hasher.combine(id)
        }
    }

    struct SavedFindFilter: Codable, Equatable {
        let sort: String?
        let direction: String?
    }

    struct SavedFiltersData: Codable {
        let findSavedFilters: [SavedFilter]
    }

    struct SavedFiltersResponse: Codable {
        let data: SavedFiltersData?
    }

    private struct SaveFilterGraphQLData: Codable {
        let saveFilter: SavedFilter
    }

    private struct SaveFilterGraphQLEnvelope: Codable {
        let data: SaveFilterGraphQLData?
        let errors: [GraphQLSavedFilterError]?
    }

    private struct DestroyFilterGraphQLData: Codable {
        let destroySavedFilter: Bool
    }

    private struct DestroyFilterGraphQLEnvelope: Codable {
        let data: DestroyFilterGraphQLData?
        let errors: [GraphQLSavedFilterError]?
    }

    private struct GraphQLSavedFilterError: Codable {
        let message: String
    }

    /// Fetch all saved filters
    func fetchSavedFilters(completion: ((Bool) -> Void)? = nil) {
        if isFetchingFilters { 
            completion?(false)
            return 
        }
        isFetchingFilters = true
        isLoadingSavedFilters = true
        
        let query = GraphQLQueries.findSavedFiltersQuery
        
        // Use execute with variables: nil to send the raw JSON body, same as performGraphQLQuery does
        GraphQLClient.shared.execute(query: query, variables: nil) { [weak self] (result: Result<SavedFiltersResponse, GraphQLNetworkError>) in
            guard let self = self else { return }
            Task { @MainActor in
                self.isLoadingSavedFilters = false
                self.isFetchingFilters = false
                switch result {
                case .success(let response):
                    self.savedFiltersSettled = true
                    if let findResult = response.data?.findSavedFilters {
                        self.savedFilters = Dictionary(findResult.map { ($0.id, $0) }, uniquingKeysWith: { (first, second) in second })
                        AppLog.debug("✅ Fetched \(findResult.count) saved filters")
                        completion?(true)
                    } else {
                        AppLog.error("⚠️ Saved filters query successful but data is missing")
                        completion?(false)
                    }
                case .failure(let error):
                    if self.isCancellation(error) {
                        completion?(false)
                        return
                    }
                    self.savedFiltersSettled = true
                    AppLog.error("❌ Error fetching saved filters: \(error.localizedDescription)")
                    self.errorMessage = tr("error_load_filters_arg", error.localizedDescription)
                    completion?(false)
                }
            }
        }
    }

    /// Merges a base scene saved filter with live chip criteria (same rules as `findScenes`).
    /// Sanitize the base first so an empty UI `c` tags-criterion cannot overwrite live tags.
    /// - Parameter previousLive: the chip fragment stored on the filter being overwritten. Keys that
    ///   were chips last time but are absent now are the ones the user set back to "Any"; anything
    ///   else in the base filter came from the advanced editor and must survive.
    func mergedSceneObjectFilterForSave(
        base: SavedFilter?,
        live: [String: Any],
        previousLive: [String: Any] = [:],
        isMarker: Bool = false
    ) -> [String: Any] {
        var merged: [String: Any] = [:]
        if let base {
            if let dict = base.filterDict, !dict.isEmpty {
                merged = sanitizeFilter(dict, isMarker: isMarker)
            } else if let obj = base.object_filter, let objDict = obj.value as? [String: Any], !objDict.isEmpty {
                merged = sanitizeFilter(objDict, isMarker: isMarker)
            }
        }
        let liveSan = sanitizeFilter(live, isMarker: isMarker)
        for (k, v) in liveSan {
            merged[k] = v
        }
        // "Any" means omit the criterion — but only for keys the chips actually owned before.
        // Clearing every chip-capable key would also wipe criteria the user set in the advanced
        // editor (an `o_counter NOT_NULL` filter emptied itself that way).
        for key in previousLive.keys where liveSan[key] == nil {
            merged.removeValue(forKey: key)
        }
        // NOTE: there used to be an unconditional wipe of tags/studios/groups whenever no chip
        // supplied them. That destroyed criteria that only ever lived in the saved filter itself —
        // saving such a filter from the popup silently dropped its tags. `previousLive` above
        // already covers the case it was meant for: a chip that the user set back to "Any".
        return merged
    }

    /// Merges a base marker saved filter with **scene-style** live chips by nesting live criteria under
    /// `scene_filter` (``SceneMarkerFilterType``). Plain `mergedSceneObjectFilterForSave` flattens like `SceneFilterType`
    /// and yields invalid marker filters—Stash then returns no markers.
    func mergedMarkerObjectFilterForSave(base: SavedFilter?, live: [String: Any]) -> [String: Any] {
        var marker: [String: Any] = [:]
        if let base = base {
            if let dict = base.filterDict {
                marker = dict
            } else if let obj = base.object_filter, let objDict = obj.value as? [String: Any] {
                marker = objDict
            }
        }
        marker = sanitizeFilter(marker, isMarker: true)
        guard !live.isEmpty else { return marker }
        var sceneNested = (marker["scene_filter"] as? [String: Any]) ?? [:]
        let liveSan = sanitizeFilter(live, isMarker: false)
        for (k, v) in liveSan {
            sceneNested[k] = v
        }
        for key in ["tags", "studios", "groups"] where liveSan[key] == nil {
            sceneNested.removeValue(forKey: key)
        }
        marker["scene_filter"] = sanitizeFilter(sceneNested, isMarker: false)
        return sanitizeFilter(marker, isMarker: true)
    }

    /// Hoists scene-only keys mistakenly stored at the root of a marker filter (e.g. older stashy saves)
    /// into `scene_filter` before `findSceneMarkers`.
    func normalizeSceneMarkerFilterForQuery(_ markerFilter: [String: Any]) -> [String: Any] {
        let hoistFromRoot: Set<String> = [
            "rating100", "organized", "interactive", "orientation", "performer_count",
            "resolution", "performer_favorite", "o_counter", "studios", "groups", "movies"
        ]
        var out = markerFilter
        var sceneNested = (out["scene_filter"] as? [String: Any]) ?? [:]
        for key in hoistFromRoot {
            if let v = out.removeValue(forKey: key) {
                sceneNested[key] = v
            }
        }
        if !sceneNested.isEmpty {
            out["scene_filter"] = sanitizeFilter(sceneNested, isMarker: false)
        }
        return sanitizeFilter(out, isMarker: true)
    }

    /// Creates or updates a **scene** saved filter on the Stash server (`saveFilter`).
    /// Stores stashy metadata in `ui_options` so the live-filter sheet can restore base filter, chips, and sort.
    /// `mode` decides which list the filter shows up in. Feeds saves from the same sheet in
    /// Scenes, Previews and Markers mode, and a marker filter written as `SCENES` never appeared
    /// in the marker list again. `markerSort` carries the marker sheet's own sort.
    func saveSceneSavedFilter(
        existingId: String?,
        name: String,
        sort: SceneSortOption,
        mode: FilterMode = .scenes,
        markerSort: SceneMarkerSortOption? = nil,
        baseFilter: SavedFilter?,
        liveFragment: [String: Any],
        completion: @escaping (Result<SavedFilter, Error>) -> Void
    ) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            completion(.failure(NSError(domain: "stashy", code: -2, userInfo: [NSLocalizedDescriptionKey: tr("name_is_empty")])))
            return
        }
        let previousLive = existingId.flatMap { savedFilters[$0]?.stashyLiveFragment } ?? [:]
        let isMarker = mode == .sceneMarkers
        let merged = mergedSceneObjectFilterForSave(
            base: baseFilter,
            live: liveFragment,
            previousLive: previousLive,
            isMarker: isMarker
        )
        var stashy: [String: Any] = [
            "liveFragment": liveFragment,
            "sortRaw": (isMarker ? markerSort?.rawValue : nil) ?? sort.rawValue
        ]
        if let bid = baseFilter?.id {
            stashy["baseSavedFilterId"] = bid
        }
        let uiOptions: [String: Any] = ["stashy": stashy]
        let sortField = (isMarker ? markerSort?.sortField : nil) ?? sort.sortField
        let findFilter: [String: Any] = [
            "sort": sortField,
            "direction": (isMarker ? markerSort?.direction : nil) ?? sort.direction
        ]
        var input: [String: Any] = [
            "mode": mode.rawValue,
            "name": trimmedName,
            "find_filter": findFilter,
            // Web UI storage shape, same as the other save paths.
            "object_filter": FilterMapper.savedObjectFilter(
                from: merged,
                entity: mode.filterEntity,
                label: filterPickerLabel
            ),
            "ui_options": uiOptions
        ]
        if let existingId = existingId {
            input["id"] = existingId
        }
        let variables: [String: Any] = ["input": input]
        let mutation = GraphQLQueries.saveSceneFilterMutation
        GraphQLClient.shared.execute(query: mutation, variables: variables) { [weak self] (result: Result<SaveFilterGraphQLEnvelope, GraphQLNetworkError>) in
            guard let self = self else { return }
            Task { @MainActor in
                switch result {
                case .success(let env):
                    if let err = env.errors?.first?.message {
                        self.reportFilterFailure(tr("action_save_failed_arg", err))
                        completion(.failure(NSError(domain: "graphql", code: -1, userInfo: [NSLocalizedDescriptionKey: err])))
                        return
                    }
                    guard let saved = env.data?.saveFilter else {
                        let msg = tr("action_save_filter_response_missing_data")
                        self.reportFilterFailure(tr("action_save_failed_arg", msg))
                        completion(.failure(NSError(domain: "graphql", code: -1, userInfo: [NSLocalizedDescriptionKey: msg])))
                        return
                    }
                    self.savedFilters[saved.id] = saved
                    self.fetchSavedFilters()
                    completion(.success(saved))
                case .failure(let error):
                    self.reportFilterFailure(tr("action_save_failed_arg", error.localizedDescription))
                    completion(.failure(error))
                }
            }
        }
    }

    /// Creates or updates a **catalog list** saved filter on the server (`saveFilter`) for performers, tags, or studios.
    /// `sortRaw` is persisted in `ui_options.stashy` for stashy round-trip; `sortField` / `sortDirection` drive `find_filter`.
    func saveCatalogSavedFilter(
        mode: FilterMode,
        randomSeedKind: RandomSeedKind,
        existingId: String?,
        name: String,
        sortRaw: String,
        sortField: String,
        sortDirection: String,
        baseFilter: SavedFilter?,
        liveFragment: [String: Any],
        completion: @escaping (Result<SavedFilter, Error>) -> Void
    ) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            completion(.failure(NSError(domain: "stashy", code: -2, userInfo: [NSLocalizedDescriptionKey: tr("name_is_empty")])))
            return
        }
        let previousLive = existingId.flatMap { savedFilters[$0]?.stashyLiveFragment } ?? [:]
        let merged = (mode == .sceneMarkers)
            ? mergedMarkerObjectFilterForSave(base: baseFilter, live: liveFragment)
            : mergedSceneObjectFilterForSave(base: baseFilter, live: liveFragment, previousLive: previousLive)
        var stashy: [String: Any] = [
            "liveFragment": liveFragment,
            "sortRaw": sortRaw
        ]
        if let bid = baseFilter?.id {
            stashy["baseSavedFilterId"] = bid
        }
        let uiOptions: [String: Any] = ["stashy": stashy]
        let sortResolved = sortField == "random" ? randomSort(randomSeedKind) : sortField
        let findFilter: [String: Any] = [
            "sort": sortResolved,
            "direction": sortDirection
        ]
        var input: [String: Any] = [
            "mode": mode.rawValue,
            "name": trimmedName,
            "find_filter": findFilter,
            // Same storage shape as `saveFullObjectFilter` — the web UI cannot read our query format.
            "object_filter": FilterMapper.savedObjectFilter(
                from: merged,
                entity: mode.filterEntity,
                label: filterPickerLabel
            ),
            "ui_options": uiOptions
        ]
        if let existingId = existingId {
            input["id"] = existingId
        }
        let variables: [String: Any] = ["input": input]
        let mutation = GraphQLQueries.saveCatalogFilterMutation
        GraphQLClient.shared.execute(query: mutation, variables: variables) { [weak self] (result: Result<SaveFilterGraphQLEnvelope, GraphQLNetworkError>) in
            guard let self = self else { return }
            Task { @MainActor in
                switch result {
                case .success(let env):
                    if let err = env.errors?.first?.message {
                        self.reportFilterFailure(tr("action_save_failed_arg", err))
                        completion(.failure(NSError(domain: "graphql", code: -1, userInfo: [NSLocalizedDescriptionKey: err])))
                        return
                    }
                    guard let saved = env.data?.saveFilter else {
                        let msg = tr("action_save_filter_response_missing_data")
                        self.reportFilterFailure(tr("action_save_failed_arg", msg))
                        completion(.failure(NSError(domain: "graphql", code: -1, userInfo: [NSLocalizedDescriptionKey: msg])))
                        return
                    }
                    self.savedFilters[saved.id] = saved
                    self.fetchSavedFilters()
                    completion(.success(saved))
                case .failure(let error):
                    self.reportFilterFailure(tr("action_save_failed_arg", error.localizedDescription))
                    completion(.failure(error))
                }
            }
        }
    }

    /// Name of a picked id for `FilterMapper.savedObjectFilter`'s `{id, label}` pairs.
    ///
    /// `FilterPickerOptionsStore` lebt hinter `#if !os(tvOS)` — tvOS speichert keine Filter, es
    /// wählt nur gespeicherte aus; ohne Namen fällt das Label auf die ID zurück.
    private var filterPickerLabel: (FilterMapper.LabelKind, String) -> String? {
        #if os(tvOS)
        return { _, _ in nil }
        #else
        let labels = FilterPickerOptionsStore.shared.knownLabels()
        return { kind, id in labels[kind]?[id] }
        #endif
    }

    /// Saves a full `object_filter` (full criteria editor / Tools → Filters).
    ///
    /// `liveFragment` defaults to the fragment already stored on `existingId`, so editing a filter in the
    /// criteria editor never destroys the chip metadata a filter was created with.
    func saveFullObjectFilter(
        mode: FilterMode,
        existingId: String?,
        name: String,
        sortField: String?,
        sortDirection: String?,
        sortRaw: String?,
        objectFilter: [String: Any],
        liveFragment: [String: Any]? = nil,
        randomSeedKind: RandomSeedKind? = nil,
        isRename: Bool = false,
        completion: @escaping (Result<SavedFilter, Error>) -> Void
    ) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            completion(.failure(NSError(domain: "stashy", code: -2, userInfo: [NSLocalizedDescriptionKey: tr("name_is_empty")])))
            return
        }
        let existing = existingId.flatMap { savedFilters[$0] }
        let sanitized = sanitizeFilter(objectFilter, isMarker: mode == .sceneMarkers)
        let resolvedFragment = liveFragment ?? existing?.stashyLiveFragment ?? [:]
        var stashy: [String: Any] = ["liveFragment": resolvedFragment]
        // Only a real `*SortOption` raw value belongs here. The old "date_desc" style fallback
        // matched no enum case, so `resolvedSceneSort` silently fell through to `find_filter`.
        if let sortRaw, !sortRaw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            stashy["sortRaw"] = sortRaw
        }
        let uiOptions: [String: Any] = ["stashy": stashy]
        // No stored sort (rename of a filter without one): send none rather than invent "date".
        var findFilter: [String: Any] = [:]
        if let sortField {
            if sortField == "random", let kind = randomSeedKind {
                findFilter["sort"] = randomSort(kind)
            } else {
                findFilter["sort"] = sortField
            }
            if let sortDirection { findFilter["direction"] = sortDirection }
        }
        var input: [String: Any] = [
            "mode": mode.rawValue,
            "name": trimmedName,
            "find_filter": findFilter,
            // Persist in the web UI's storage shape, not our query shape — see `savedObjectFilter`.
            "object_filter": FilterMapper.savedObjectFilter(
                from: sanitized,
                entity: mode.filterEntity,
                label: filterPickerLabel
            ),
            "ui_options": uiOptions
        ]
        if let existingId {
            input["id"] = existingId
        }
        let variables: [String: Any] = ["input": input]
        let mutation = (mode == .scenes)
            ? GraphQLQueries.saveSceneFilterMutation
            : GraphQLQueries.saveCatalogFilterMutation
        GraphQLClient.shared.execute(query: mutation, variables: variables) { [weak self] (result: Result<SaveFilterGraphQLEnvelope, GraphQLNetworkError>) in
            guard let self = self else { return }
            Task { @MainActor in
                switch result {
                case .success(let env):
                    if let err = env.errors?.first?.message {
                        self.reportFilterFailure(isRename ? tr("action_rename_failed_arg", err) : tr("action_save_failed_arg", err))
                        completion(.failure(NSError(domain: "graphql", code: -1, userInfo: [NSLocalizedDescriptionKey: err])))
                        return
                    }
                    guard let saved = env.data?.saveFilter else {
                        let msg = tr("action_save_filter_response_missing_data")
                        self.reportFilterFailure(isRename ? tr("action_rename_failed_arg", msg) : tr("action_save_failed_arg", msg))
                        completion(.failure(NSError(domain: "graphql", code: -1, userInfo: [NSLocalizedDescriptionKey: msg])))
                        return
                    }
                    self.savedFilters[saved.id] = saved
                    completion(.success(saved))
                case .failure(let error):
                    self.reportFilterFailure(isRename ? tr("action_rename_failed_arg", error.localizedDescription) : tr("action_save_failed_arg", error.localizedDescription))
                    completion(.failure(error))
                }
            }
        }
    }

    /// Renames a saved filter without touching its criteria, sort or stashy metadata.
    func renameSavedFilter(
        _ filter: SavedFilter,
        to name: String,
        completion: @escaping (Result<SavedFilter, Error>) -> Void
    ) {
        let pair = filter.encodedSortPair
        saveFullObjectFilter(
            mode: filter.mode,
            existingId: filter.id,
            name: name,
            sortField: pair?.field,
            sortDirection: pair?.direction,
            sortRaw: filter.stashySortRaw,
            objectFilter: filter.filterDict ?? [:],
            liveFragment: filter.stashyLiveFragment,
            randomSeedKind: Self.randomSeedKind(for: filter.mode),
            isRename: true,
            completion: completion
        )
    }

    /// Random-sort seed bucket matching a filter mode.
    static func randomSeedKind(for mode: FilterMode) -> RandomSeedKind? {
        switch mode {
        case .scenes: return .scenes
        case .performers: return .performers
        case .studios: return .studios
        case .tags: return .tags
        case .galleries: return .galleries
        case .images: return .images
        case .groups: return .groups
        case .sceneMarkers: return .markers
        case .unknown: return nil
        }
    }

    /// A filter that could not be saved, renamed or deleted: said in a toast. `errorMessage` stays
    /// untouched, it belongs to the lists and would turn an empty one into an error screen.
    private func reportFilterFailure(_ message: String) {
        #if !os(tvOS)
        ToastManager.shared.show(message, icon: "exclamationmark.triangle.fill", style: .error, duration: 4)
        #endif
    }

    func destroySavedSceneFilter(id: String, completion: @escaping (Result<Void, Error>) -> Void) {
        let mutation = GraphQLQueries.destroySavedFilterMutation
        let variables: [String: Any] = ["input": ["id": id]]
        GraphQLClient.shared.execute(query: mutation, variables: variables) { [weak self] (result: Result<DestroyFilterGraphQLEnvelope, GraphQLNetworkError>) in
            guard let self = self else { return }
            Task { @MainActor in
                switch result {
                case .success(let env):
                    if let err = env.errors?.first?.message {
                        self.reportFilterFailure(tr("action_delete_failed_arg", err))
                        completion(.failure(NSError(domain: "graphql", code: -1, userInfo: [NSLocalizedDescriptionKey: err])))
                        return
                    }
                    guard env.data?.destroySavedFilter == true else {
                        let msg = tr("error_delete_saved_filter")
                        self.reportFilterFailure(tr("action_delete_failed_arg", msg))
                        completion(.failure(NSError(domain: "graphql", code: -1, userInfo: [NSLocalizedDescriptionKey: msg])))
                        return
                    }
                    self.savedFilters.removeValue(forKey: id)
                    self.fetchSavedFilters()
                    completion(.success(()))
                case .failure(let error):
                    self.reportFilterFailure(tr("action_delete_failed_arg", error.localizedDescription))
                    completion(.failure(error))
                }
            }
        }
    }

    func mergeFilterWithCriteria(filter: SavedFilter?, performer: ScenePerformer? = nil, tags: [Tag] = [], studio: SceneStudio? = nil, mode: FilterMode = .scenes) -> SavedFilter {
        var baseDict: [String: Any] = [:]

        if let filter {
            if let dict = filter.filterDict {
                baseDict = dict
            } else if let obj = filter.object_filter, let objDict = obj.value as? [String: Any] {
                baseDict = objDict
            }
        }

        if let performer {
            AppLog.debug("🔍 mergeFilterWithCriteria: Forcing Performer \(performer.name) (\(performer.id))")
            // MultiCriterionInput — no `depth` (that field is only on HierarchicalMultiCriterionInput).
            baseDict["performers"] = ["modifier": "INCLUDES", "value": [performer.id]]
        }

        if !tags.isEmpty {
            AppLog.debug("🔍 mergeFilterWithCriteria: Forcing Tags \(tags.map { $0.name })")
            baseDict["tags"] = ["modifier": "INCLUDES", "value": tags.map(\.id), "depth": TagHierarchy.contentDepth]
        }

        if let studio {
            AppLog.debug("🔍 mergeFilterWithCriteria: Forcing Studio \(studio.name) (\(studio.id))")
            baseDict["studios"] = ["modifier": "INCLUDES", "value": [studio.id], "depth": StudioCountsStore.contentDepth]
        }

        let jsonValue: StashJSONValue? = {
            if JSONSerialization.isValidJSONObject(baseDict),
               let data = try? JSONSerialization.data(withJSONObject: baseDict),
               let decoded = try? JSONDecoder().decode(StashJSONValue.self, from: data) {
                return decoded
            }
            return filter?.object_filter
        }()

        return SavedFilter(
            id: filter?.id ?? "merged_temp",
            name: filter?.name ?? tr("merged_filter"),
            mode: mode,
            filter: filter?.filter,
            object_filter: jsonValue,
            ui_options: filter?.ui_options,
            find_filter: filter?.find_filter
        )
    }
    
    func sanitizeFilter(_ dict: [String: Any], isMarker: Bool = false) -> [String: Any] {
        return FilterMapper.sanitize(dict, isMarker: isMarker)
    }
    
    // MARK: - Detail Content Fetching
    
    /// Merges optional saved filter with `scope` (parent-entity constraint wins on key collision), then applies `live`.
    func mergeDetailScopeWithSavedAndLiveFilters(scope: [String: Any], saved: SavedFilter?, live: [String: Any]?) -> [String: Any] {
        var merged = savedCriteria(saved)
        // A root OR would be ORed with the page scope set next to it. Same as
        // `FilterCriteriaDocument.isolatingRootOr`, inlined: that type is not in the tvOS target.
        if merged["OR"] != nil { merged = ["AND": merged] }
        for (k, v) in scope {
            merged[k] = v
        }
        if let live {
            for (k, v) in live {
                merged[k] = v
            }
        }
        return sanitizeFilter(merged)
    }
}
