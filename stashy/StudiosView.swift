//
//  StudiosView.swift
//  stashy
//
//  Created by Daniel Goletz on 29.09.25.
//

#if !os(tvOS)
import SwiftUI

/// Simulator automation: `-stashyDebugStudiosSearch naughty` pre-fills the studios search.
private enum StudiosDebug {
    static var initialSearch: String {
        #if DEBUG
        UserDefaults.standard.string(forKey: "stashyDebugStudiosSearch") ?? ""
        #else
        ""
        #endif
    }
}

private struct StudiosViewContent: View {
    @ObservedObject var viewModel: StashDBViewModel
    @ObservedObject var configManager = ServerConfigManager.shared
    @State private var selectedSortOption: StashDBViewModel.StudioSortOption
    @State private var isChangingSort = false
    @State private var searchText = StudiosDebug.initialSearch
    @State private var isSearchVisible = false
    @State private var selectedFilter: StashDBViewModel.SavedFilter? = nil
    /// Settings default filter applies once per view lifetime; `selectedFilter == nil` alone
    /// also means "user reset to Any", and every `savedFilters` refresh re-applied it.
    @State private var didApplyDefaultFilter = false
    @State private var lastOpenedStudioId: String?
    var hideTitle: Bool = false
    @EnvironmentObject var coordinator: NavigationCoordinator
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    // Filter & sort sheet
    @State private var showFilterSortSheet = false
    @AppStorage(StudioCountsStore.hideSubStudiosKey) private var hidesSubStudios = false
    @AppStorage(StudioCountsStore.includeSubStudiosKey) private var includesSubStudioContent = false
    @StateObject private var criteriaDocument = FilterCriteriaDocument(mode: .studios, pinsDefaults: true)
    @State private var catalogPresetRowSelection = ""
    @State private var localCatalogPresets: [StudioListLiveFilterPreset] = StudioListLiveFilterPresetStore.loadPresets()
    @State private var showSaveAsCatalogPresetAlert = false
    @State private var catalogPresetNameInput = ""
    @State private var showRenameCatalogPresetAlert = false
    @State private var renameCatalogPresetInput = ""
    @State private var showDeleteCatalogPresetAlert = false

    // Live filter (chips)
    @State private var liveFilterFavorite: Bool? = nil
    @State private var liveFilterMinRating: Int = 0
    @State private var liveFilterScenes: String? = nil // nil=any, "has"=has scenes, "none"=no scenes

    private var isLiveFilterActive: Bool { false }

    private var activeLiveFilterDict: [String: Any] { [:] }

    /// Passed to `filter:` only while the advanced editor holds no copy of it. Once the editor has
    /// the criteria, re-sending the server filter would resurrect criteria the user edited away;
    /// while it is empty (e.g. a default filter applied on appear) the filter still has to be sent.
    private var fetchBaseFilter: StashDBViewModel.SavedFilter? {
        criteriaDocument.isEmpty ? selectedFilter : nil
    }

    /// Quick chips plus advanced criteria from the editor — what actually gets fetched.
    private var effectiveLiveFilter: [String: Any]? {
        var merged = criteriaDocument.merged(with: isLiveFilterActive ? activeLiveFilterDict : [:]) ?? [:]
        // "Hide sub-studios": top-level studios only. A search still finds every studio, and a
        // `parents` criterion of the user's own wins.
        if hidesSubStudios, searchText.isEmpty, merged["parents"] == nil {
            merged["parents"] = ["modifier": "IS_NULL"]
        }
        return merged.isEmpty ? nil : merged
    }

    private func applyLiveFilter() {
        viewModel.currentStudioLiveFilter = effectiveLiveFilter ?? [:]
        viewModel.fetchStudios(sortBy: selectedSortOption, searchQuery: searchText, filter: fetchBaseFilter, liveFilter: effectiveLiveFilter)
    }

    private var catalogFilterSortFABActive: Bool {
        selectedFilter != nil || !criteriaDocument.isEmpty || !catalogPresetRowSelection.isEmpty
    }

    private var sortedServerStudioFilters: [StashDBViewModel.SavedFilter] {
        viewModel.savedFilters.values
            .filter { $0.mode == .studios }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }


    private func refreshStudioLocalPresets() {
        localCatalogPresets = StudioListLiveFilterPresetStore.loadPresets()
    }

    private func clearStudioLiveChipsOnly() {
        liveFilterFavorite = nil
        liveFilterMinRating = 0
        liveFilterScenes = nil
    }

    private func mapStudioLiveFragmentToChips(_ frag: [String: Any]) {
        clearStudioLiveChipsOnly()
        if let fav = frag["favorite"] as? Bool {
            liveFilterFavorite = fav
        }
        if let r = frag["rating100"] as? [String: Any] {
            let mod = (r["modifier"] as? String) ?? ""
            if mod == "IS_NULL" {
                liveFilterMinRating = -1
            } else if let raw = r["value"] {
                let v: Int? = {
                    if let i = raw as? Int { return i }
                    if let d = raw as? Double { return Int(d) }
                    if let n = raw as? NSNumber { return n.intValue }
                    return nil
                }()
                if let v {
                    liveFilterMinRating = max(0, min(5, v / 20))
                }
            }
        }
        if let sc = frag["scene_count"] as? [String: Any],
           let mod = sc["modifier"] as? String {
            if mod == "GREATER_THAN" {
                liveFilterScenes = "has"
            } else if mod == "EQUALS" {
                liveFilterScenes = "none"
            }
        }
    }

    private func applyStudioCatalogPreset(_ preset: StudioListLiveFilterPreset) {
        if preset.sort != selectedSortOption {
            if preset.sort == .random && selectedSortOption == .random {
                viewModel.refreshRandomSeed()
            }
            selectedSortOption = preset.sort
            TabManager.shared.setSortOption(for: .studios, option: preset.sort.rawValue)
        }
        if let fid = preset.baseSavedFilterId, let f = viewModel.savedFilters[fid] {
            selectedFilter = f
        } else {
            selectedFilter = nil
        }
        if CatalogLiveChipFilterSupport.studioSavedFilterSupportsLiveEditor(selectedFilter) {
            mapStudioLiveFragmentToChips(preset.liveFragment)
        } else {
            clearStudioLiveChipsOnly()
        }
        // Ein lokales Preset speichert seine Kriterien im `liveFragment` — die legt der Editor
        // über die Kriterien des Basisfilters, damit die Sheet zeigt, was wirklich gefiltert wird.
        var mergedPresetCriteria: [String: Any] = selectedFilter?.criteriaObjectFilter() ?? [:]
        for (key, value) in preset.liveFragment { mergedPresetCriteria[key] = value }
        criteriaDocument.load(mergedPresetCriteria)
        performSearch()
    }


    /// Mirrors a selected server filter into the advanced criteria editor so its criteria stay
    /// editable in the app; fetches then pass `filter: nil` and send the document instead.
    private func loadCriteriaDocument(from filter: StashDBViewModel.SavedFilter) {
        // `object_filter` holds every criterion in the web UI's format (base filter and chips
        // merged when it was saved); the old `ui_options.stashy` copy would override edits
        // made in Stash itself.
        criteriaDocument.load(filter.criteriaObjectFilter())
    }

    private func applyServerStudioSavedFilter(_ f: StashDBViewModel.SavedFilter) {
        if let meta = f.stashyCatalogPresetMetadata {
            if let bid = meta.baseSavedFilterId, let base = viewModel.savedFilters[bid] {
                selectedFilter = base
            } else {
                selectedFilter = nil
            }
            if CatalogLiveChipFilterSupport.studioSavedFilterSupportsLiveEditor(selectedFilter) {
                mapStudioLiveFragmentToChips(meta.liveFragment)
            } else {
                clearStudioLiveChipsOnly()
            }
            if let sr = meta.sortRaw, let parsed = StashDBViewModel.StudioSortOption(rawValue: sr), parsed != selectedSortOption {
                if parsed == .random && selectedSortOption == .random {
                    viewModel.refreshRandomSeed()
                }
                selectedSortOption = parsed
                TabManager.shared.setSortOption(for: .studios, option: parsed.rawValue)
            }
        } else {
            selectedFilter = f
            if CatalogLiveChipFilterSupport.studioSavedFilterSupportsLiveEditor(f), let raw = f.filterDict {
                mapStudioLiveFragmentToChips(raw)
            } else {
                clearStudioLiveChipsOnly()
            }
        }
        loadCriteriaDocument(from: f)
        performSearch()
    }

    private func applyCatalogPresetSelectionFromSheetIfNeeded() {
        let newId = catalogPresetRowSelection
        guard !newId.isEmpty else { return }
        if let sid = ListLivePresetTag.parseServerId(newId), let f = viewModel.savedFilters[sid] {
            applyServerStudioSavedFilter(f)
            return
        }
        if let ls = ListLivePresetTag.parseLocalUUIDString(newId),
           let uuid = UUID(uuidString: ls),
           let preset = localCatalogPresets.first(where: { $0.id == uuid }) {
            applyStudioCatalogPreset(preset)
            return
        }
        if let uuid = UUID(uuidString: newId),
           let preset = localCatalogPresets.first(where: { $0.id == uuid }) {
            catalogPresetRowSelection = ListLivePresetTag.localRow(uuid)
            applyStudioCatalogPreset(preset)
        }
    }

    private var deleteCatalogPresetConfirmationText: String {
        if let sid = ListLivePresetTag.parseServerId(catalogPresetRowSelection),
           let f = viewModel.savedFilters[sid] {
            return tr("hint_remove_arg_from_stash_other", f.name)
        }
        if let ls = ListLivePresetTag.parseLocalUUIDString(catalogPresetRowSelection),
           let uuid = UUID(uuidString: ls),
           let p = localCatalogPresets.first(where: { $0.id == uuid }) {
            return tr("hint_remove_arg_from_this_device", p.name)
        }
        return tr("hint_remove_this_filter_this_cannot")
    }

    private func saveStudioCatalogPresetOverwrite() {
        let sel = catalogPresetRowSelection
        if let sid = ListLivePresetTag.parseServerId(sel) {
            let name = viewModel.savedFilters[sid]?.name ?? tr("filter")
            viewModel.saveCatalogSavedFilter(
                mode: .studios,
                randomSeedKind: .studios,
                existingId: sid,
                name: name,
                sortRaw: selectedSortOption.rawValue,
                sortField: selectedSortOption.sortField,
                sortDirection: selectedSortOption.direction,
                baseFilter: selectedFilter,
                liveFragment: criteriaDocument.merged(with: activeLiveFilterDict) ?? [:]
            ) { _ in }
            return
        }
        guard let ls = ListLivePresetTag.parseLocalUUIDString(sel),
              let uuid = UUID(uuidString: ls),
              let index = localCatalogPresets.firstIndex(where: { $0.id == uuid }) else { return }
        let old = localCatalogPresets[index]
        let updated = StudioListLiveFilterPreset(
            id: old.id,
            name: old.name,
            createdAt: old.createdAt,
            sort: selectedSortOption,
            baseSavedFilterId: selectedFilter?.id,
            liveFragment: criteriaDocument.merged(with: activeLiveFilterDict) ?? [:]
        )
        StudioListLiveFilterPresetStore.upsert(updated)
        refreshStudioLocalPresets()
    }

    private func saveStudioCatalogPresetAs(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        viewModel.saveCatalogSavedFilter(
            mode: .studios,
            randomSeedKind: .studios,
            existingId: nil,
            name: trimmed,
            sortRaw: selectedSortOption.rawValue,
            sortField: selectedSortOption.sortField,
            sortDirection: selectedSortOption.direction,
            baseFilter: selectedFilter,
            liveFragment: criteriaDocument.merged(with: activeLiveFilterDict) ?? [:]
        ) { result in
            if case .success(let saved) = result {
                catalogPresetRowSelection = ListLivePresetTag.serverRow(saved.id)
                showSaveAsCatalogPresetAlert = false
            }
        }
    }

    private func renameStudioCatalogPreset(to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let sel = catalogPresetRowSelection
        if let sid = ListLivePresetTag.parseServerId(sel) {
            viewModel.saveCatalogSavedFilter(
                mode: .studios,
                randomSeedKind: .studios,
                existingId: sid,
                name: trimmed,
                sortRaw: selectedSortOption.rawValue,
                sortField: selectedSortOption.sortField,
                sortDirection: selectedSortOption.direction,
                baseFilter: selectedFilter,
                liveFragment: criteriaDocument.merged(with: activeLiveFilterDict) ?? [:]
            ) { result in
                if case .success = result {
                    showRenameCatalogPresetAlert = false
                }
            }
            return
        }
        guard let ls = ListLivePresetTag.parseLocalUUIDString(sel),
              let uuid = UUID(uuidString: ls),
              let preset = localCatalogPresets.first(where: { $0.id == uuid }) else { return }
        StudioListLiveFilterPresetStore.upsert(preset.renamed(trimmed))
        refreshStudioLocalPresets()
        showRenameCatalogPresetAlert = false
    }

    private func deleteStudioCatalogPreset() {
        let sel = catalogPresetRowSelection
        if let sid = ListLivePresetTag.parseServerId(sel) {
            viewModel.destroySavedSceneFilter(id: sid) { result in
                if case .success = result {
                    if selectedFilter?.id == sid {
                        selectedFilter = nil
                    }
                    catalogPresetRowSelection = ""
                    showDeleteCatalogPresetAlert = false
                    performSearch()
                }
            }
            return
        }
        guard let ls = ListLivePresetTag.parseLocalUUIDString(sel),
              let uuid = UUID(uuidString: ls) else { return }
        StudioListLiveFilterPresetStore.remove(id: uuid)
        refreshStudioLocalPresets()
        catalogPresetRowSelection = ""
        showDeleteCatalogPresetAlert = false
    }

    init(
        viewModel: StashDBViewModel,
        initialSort: StashDBViewModel.StudioSortOption? = nil,
        hideTitle: Bool = false,
        filterMemory: CatalogListFilterMemory<CatalogListFilterSnapshot<StashDBViewModel.StudioSortOption>>? = nil
    ) {
        self.viewModel = viewModel
        self.filterMemory = filterMemory
        let savedSort = StashDBViewModel.StudioSortOption(rawValue: TabManager.shared.getSortOption(for: .studios) ?? "")
        _selectedSortOption = State(initialValue: initialSort ?? savedSort ?? .nameAsc)
        self.hideTitle = hideTitle
        if let filterMemory {
            _criteriaDocument = StateObject(wrappedValue: filterMemory.criteriaDocument)
            // Remount (Home sub-tab switch): restore what the list was fetched with.
            if let snap = filterMemory.snapshot {
                _selectedSortOption = State(initialValue: snap.sortOption)
                _selectedFilter = State(initialValue: snap.selectedFilter)
                _catalogPresetRowSelection = State(initialValue: snap.presetSelection)
                _searchText = State(initialValue: snap.searchText)
                _isSearchVisible = State(initialValue: snap.isSearchVisible)
                _didApplyDefaultFilter = State(initialValue: snap.didApplyDefaultFilter)
            }
        }
    }

    /// Host-owned filter state (Home sub-tab, see `CatalogRootFilterMemories`); `nil` = the
    /// state lives and dies with this view.
    private let filterMemory: CatalogListFilterMemory<CatalogListFilterSnapshot<StashDBViewModel.StudioSortOption>>?

    private var filterMemorySnapshot: CatalogListFilterSnapshot<StashDBViewModel.StudioSortOption> {
        CatalogListFilterSnapshot(
            sortOption: selectedSortOption,
            selectedFilter: selectedFilter,
            presetSelection: catalogPresetRowSelection,
            searchText: searchText,
            isSearchVisible: isSearchVisible,
            didApplyDefaultFilter: didApplyDefaultFilter
        )
    }

    // Safe sort change function
    private func changeSortOption(to newOption: StashDBViewModel.StudioSortOption) {
        if newOption == .random && selectedSortOption == .random {
            viewModel.refreshRandomSeed()
        }
        selectedSortOption = newOption
        
        // Save to TabManager
        TabManager.shared.setSortOption(for: .studios, option: newOption.rawValue)

        // Fetch new data immediately
        viewModel.fetchStudios(sortBy: newOption, searchQuery: searchText, filter: fetchBaseFilter, liveFilter: effectiveLiveFilter)
    }
    
    // Search function with debouncing
    private func performSearch() {
        viewModel.fetchStudios(sortBy: selectedSortOption, searchQuery: searchText, filter: fetchBaseFilter, liveFilter: effectiveLiveFilter)
    }

    /// Setzt den in Settings gewählten Standardfilter, sofern für diese Liste einer
    /// gilt und noch keiner aktiv ist. Gibt zurück, ob etwas gesetzt wurde.
    @discardableResult
    private func applySettingsDefaultFilterIfNeeded() -> Bool {
        guard !hideTitle, !didApplyDefaultFilter, selectedFilter == nil else { return false }
        guard let defaultId = TabManager.shared.getDefaultFilterId(for: .studios),
              let filter = viewModel.savedFilters[defaultId] else { return false }

        selectedFilter = filter

        didApplyDefaultFilter = true
        // Keep the sheet's preset row in sync so the default shows as selected.
        catalogPresetRowSelection = ListLivePresetTag.serverRow(filter.id)
        return true
    }

    var body: some View {
        studiosCoreChrome
            .sheet(isPresented: $showFilterSortSheet, content: studiosFilterSortSheet)
            .onChange(of: hidesSubStudios) { _, _ in applyLiveFilter() }
            // The scene count sort counts sub-studios in while the content switch is on.
            .onChange(of: includesSubStudioContent) { _, _ in
                if selectedSortOption.sortField == "scenes_count" { applyLiveFilter() }
            }
            // A studio got or lost its parent: it joins or leaves the top level, and the cards'
            // "Part of …" and sub-studio counts change.
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("StudioParentChanged"))) { _ in
                applyLiveFilter()
            }
            .onChange(of: catalogPresetRowSelection) { _, newId in
                handleCatalogPresetSelectionChange(newId)
            }
            .alert(tr("action_save_as_new"), isPresented: $showSaveAsCatalogPresetAlert) {
                TextField(tr("name"), text: $catalogPresetNameInput)
                Button(tr("action_save")) { saveStudioCatalogPresetAs(name: catalogPresetNameInput) }
                Button(tr("action_cancel"), role: .cancel) {}
            } message: {
                Text(tr("hint_save_current_sort_filter_and"))
            }
            .alert(tr("action_rename"), isPresented: $showRenameCatalogPresetAlert) {
                TextField(tr("name"), text: $renameCatalogPresetInput)
                Button(tr("action_save")) { renameStudioCatalogPreset(to: renameCatalogPresetInput) }
                Button(tr("action_cancel"), role: .cancel) {}
            } message: {
                Text(tr("hint_rename_this_preset_or_saved"))
            }
            .alert(tr("confirm_delete_filter"), isPresented: $showDeleteCatalogPresetAlert) {
                Button(tr("action_delete"), role: .destructive) { deleteStudioCatalogPreset() }
                Button(tr("action_cancel"), role: .cancel) {}
            } message: {
                Text(deleteCatalogPresetConfirmationText)
            }
            .onAppear {
                onAppearAction()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("DefaultFilterChanged"))) { notification in
                if let tabId = notification.userInfo?["tab"] as? String, tabId == AppTab.studios.rawValue {
                    if let defaultId = TabManager.shared.getDefaultFilterId(for: .studios),
                       let newFilter = viewModel.savedFilters[defaultId] {
                        selectedFilter = newFilter
                        didApplyDefaultFilter = true
                    } else {
                        selectedFilter = nil
                    }
                    performSearch()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("DefaultSortChanged"))) { notification in
                if let tabId = notification.userInfo?["tab"] as? String, tabId == AppTab.studios.rawValue {
                    let newSort = StashDBViewModel.StudioSortOption(rawValue: TabManager.shared.getPersistentSortOption(for: .studios) ?? "") ?? .nameAsc
                    changeSortOption(to: newSort)
                }
            }
            .onDisappear {
                filterMemory?.snapshot = filterMemorySnapshot
            }
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("ServerConfigChanged"))) { _ in
                selectedFilter = nil
                didApplyDefaultFilter = false
                catalogPresetRowSelection = ""
                criteriaDocument.clear()
                refreshStudioLocalPresets()
                performSearch()
            }
            .onChange(of: searchText) { oldValue, newValue in
                onSearchTextChange(newValue)
            }
            .onChange(of: viewModel.savedFilters) { oldValue, newValue in
                onSavedFiltersChange(newValue)
            }
            .onChange(of: viewModel.isLoadingSavedFilters) { oldValue, isLoading in
                if oldValue == true && isLoading == false {
                    if viewModel.studios.isEmpty && !viewModel.isLoadingStudios && selectedFilter == nil {
                        viewModel.fetchStudios(sortBy: selectedSortOption, searchQuery: searchText, filter: nil)
                    }
                }
            }
            .navigationDestination(isPresented: Binding(
                get: { coordinator.studioToOpen != nil },
                set: { if !$0 { coordinator.studioToOpen = nil } }
            )) {
                if let studio = coordinator.studioToOpen {
                    StudioDetailView(studio: studio)
                }
            }
    }

    @ViewBuilder
    /// `ZStack`, nicht `Group`: an einer `Group` hängen die Modifier (`navigationDestination`,
    /// Sheets, `onAppear`) an jedem Zweig einzeln. Wechselt der Zweig (Laden → Liste), wird die
    /// gepushte Detailseite mit abgerissen und neu gepusht — bei leeren Studios eine Endlosschleife
    /// aus Erscheinen, Laden, Verschwinden.
    private var studiosCoreChrome: some View {
        ZStack {
            if configManager.activeConfig == nil {
                ConnectionErrorView { performSearch() }
            } else if viewModel.isLoading && viewModel.studios.isEmpty {
                // Keep the bar while a sort/filter change refetches, so it does not jump away.
                VStack(spacing: 0) {
                    quickBar
                    StandardLoadingView(message: tr("loading_studios"))
                }
            } else if viewModel.studios.isEmpty && viewModel.errorMessage != nil {
                ConnectionErrorView(title: viewModel.errorMessage ?? tr("server_not_reachable")) { performSearch() }
            } else if viewModel.studios.isEmpty {
                VStack(spacing: 0) {
                    if !criteriaDocument.isEmpty || activePresetName != nil { quickBar }
                    emptyStateView
                }
            } else {
                // Pinned above the list so it always shows, also after coming back from a detail page.
                studiosList
                    .catalogPinnedQuickBar { quickBar }
            }
        }
        .applyAppBackground()
        .stashyCatalogChrome(catalogChromeConfig)
        .homeBreadcrumbChrome(homeMenu) { quickBar(part: .sortMenu) }
    }

    private var catalogChromeConfig: CatalogChromeConfig {
        CatalogChromeConfig(
            title: tr("studios"),
            ownsNavigationBar: !hideTitle,
            visibility: CatalogFloatingChromeState(
                hasActiveServerConfig: configManager.activeConfig != nil,
                primaryListIsEmpty: viewModel.studios.isEmpty,
                errorMessage: viewModel.errorMessage
            ),
            isPresented: true,
            search: CatalogSearchChrome(
                text: $searchText,
                isVisible: $isSearchVisible,
                prompt: tr("placeholder_search_studios"),
                onClear: { performSearch() }
            )
        )
    }

    @ViewBuilder
    private func studiosFilterSortSheet() -> some View {
        StudiosCatalogFilterSortSheet(
            serverFilters: sortedServerStudioFilters,
            localPresets: localCatalogPresets,
            selectedPresetRowId: $catalogPresetRowSelection,
            criteriaDocument: criteriaDocument,
            sortOption: selectedSortOption,
            onSortChange: { changeSortOption(to: $0) },
            onApply: { applyLiveFilter() },
            onReset: { resetAllCatalogFilters() },
            onRequestSave: { saveStudioCatalogPresetOverwrite() },
            onRequestSaveAs: {
                catalogPresetNameInput = ""
                showSaveAsCatalogPresetAlert = true
            },
            onRequestRename: {
                if let sid = ListLivePresetTag.parseServerId(catalogPresetRowSelection),
                   let n = viewModel.savedFilters[sid]?.name {
                    renameCatalogPresetInput = n
                } else if let ls = ListLivePresetTag.parseLocalUUIDString(catalogPresetRowSelection),
                          let uuid = UUID(uuidString: ls),
                          let p = localCatalogPresets.first(where: { $0.id == uuid }) {
                    renameCatalogPresetInput = p.name
                }
                showRenameCatalogPresetAlert = true
            },
            onRequestDelete: { showDeleteCatalogPresetAlert = true },
            showsSubStudioOptions: true
        )
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.appBackground)
        .onAppear {
            ListLivePresetTag.migrateLegacySelection(&catalogPresetRowSelection)
            refreshStudioLocalPresets()
            applyCatalogPresetSelectionFromSheetIfNeeded()
        }
    }

    private func handleCatalogPresetSelectionChange(_ newId: String) {
        guard showFilterSortSheet else { return }
        if newId.isEmpty {
            selectedFilter = nil
            clearStudioLiveChipsOnly()
            applyLiveFilter()
            return
        }
        if let sid = ListLivePresetTag.parseServerId(newId), let f = viewModel.savedFilters[sid] {
            applyServerStudioSavedFilter(f)
            return
        }
        if let ls = ListLivePresetTag.parseLocalUUIDString(newId),
           let uuid = UUID(uuidString: ls),
           let preset = localCatalogPresets.first(where: { $0.id == uuid }) {
            applyStudioCatalogPreset(preset)
        }
    }

    private func onSearchTextChange(_ newValue: String) {
        NSObject.cancelPreviousPerformRequests(withTarget: self)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            if newValue == self.searchText {
                self.performSearch()
            }
        }
    }

    private func onAppearAction() {
        var forceRefresh = false
        if let injectedSortStr = coordinator.activeSortOption,
           let injectedSort = StashDBViewModel.StudioSortOption(rawValue: injectedSortStr) {
            selectedSortOption = injectedSort
            coordinator.activeSortOption = nil
            forceRefresh = true
        }

        // A custom Home row hands over its saved filter (`HomeRowView.openCustomFilterList`).
        if let injectedFilter = coordinator.activeFilter, injectedFilter.mode == .studios {
            coordinator.activeFilter = nil
            didApplyDefaultFilter = true
            catalogPresetRowSelection = ListLivePresetTag.serverRow(injectedFilter.id)
            applyServerStudioSavedFilter(injectedFilter)
            viewModel.fetchSavedFilters()
            return
        }
        // Check for search text from navigation
        if !coordinator.activeSearchText.isEmpty {
            searchText = coordinator.activeSearchText
            isSearchVisible = true
            coordinator.activeSearchText = ""
            viewModel.fetchStudios(sortBy: selectedSortOption, searchQuery: searchText, filter: fetchBaseFilter, liveFilter: effectiveLiveFilter)
            viewModel.fetchSavedFilters()
            return
        }
        
        // Waren die Filter schon geladen, feuert `onChange(of: savedFilters)` nie —
        // dann bliebe der Standardfilter ungenutzt. Hier direkt anwenden.
        if applySettingsDefaultFilterIfNeeded() {
            performSearch()
        } else if TabManager.shared.getDefaultFilterId(for: .studios) == nil || !viewModel.savedFilters.isEmpty {
            // Ohne Standardfilter muss nicht darauf gewartet werden.
            if forceRefresh || viewModel.studios.isEmpty {
                performSearch()
            }
        }
        viewModel.fetchSavedFilters()
    }

    private func onSavedFiltersChange(_ newValue: [String: StashDBViewModel.SavedFilter]) {
        if selectedFilter == nil {
            if !didApplyDefaultFilter, let defaultId = TabManager.shared.getDefaultFilterId(for: .studios),
               let filter = newValue[defaultId] {
                selectedFilter = filter
                didApplyDefaultFilter = true
                // Immer nachladen: `CatalogsView` hält ein ViewModel über alle Sub-Tabs
                // warm, die Liste ist beim Öffnen also selten leer. Unter der alten
                // Bedingung stand der Filter nur in der Variable und wirkte nie.
                viewModel.fetchStudios(sortBy: selectedSortOption, searchQuery: searchText, filter: filter)
            } else if !viewModel.isLoadingSavedFilters {
                // Default filter was set but not found, or filters finished loading and none match
                // Only fetch if empty
                if viewModel.studios.isEmpty {
                    viewModel.fetchStudios(sortBy: selectedSortOption, searchQuery: searchText, filter: nil)
                }
            }
        }
    }

    private var emptyStateView: some View {
        SharedEmptyStateView(
            icon: "building.2",
            title: tr("empty_studios_found"),
            buttonText: tr("action_reload"),
            onRetry: { performSearch() }
        )
    }

    @Environment(\.verticalSizeClass) var verticalSizeClass

    @State private var gridWidth: CGFloat = 0

    private var columns: [GridItem] {
        DesignTokens.Grid.adaptiveColumns(
            width: gridWidth,
            ideal: DesignTokens.Grid.idealPosterCardWidth,
            minimum: 2,
            maximum: 8
        )
    }

    /// Sheet "Reset" and the saved-filter chip's ✕: drops the preset and every criterion.
    private func resetAllCatalogFilters() {
        catalogPresetRowSelection = ""
        selectedFilter = nil
        clearStudioLiveChipsOnly()
        criteriaDocument.clear()
        applyLiveFilter()
    }

    /// Name of the active saved filter / local preset for the removable chip above the list.
    private var activePresetName: String? {
        if let ls = ListLivePresetTag.parseLocalUUIDString(catalogPresetRowSelection), let uuid = UUID(uuidString: ls) {
            return localCatalogPresets.first { $0.id == uuid }?.name
        }
        if let sid = ListLivePresetTag.parseServerId(catalogPresetRowSelection) {
            return viewModel.savedFilters[sid]?.name ?? selectedFilter?.name
        }
        return selectedFilter?.name
    }

    @Environment(\.homeBreadcrumbMenu) private var homeMenu

    /// Above the list: the whole quick bar, or on Home (breadcrumb chrome) only the filter chips.
    private var quickBar: some View {
        quickBar(part: homeMenu == nil ? .all : .chipsOnly)
    }

    private func quickBar(part: CatalogQuickBarPart) -> some View {
        CatalogListQuickBar(
            mode: .studios,
            sort: selectedSortOption,
            onSort: { changeSortOption(to: $0) },
            document: criteriaDocument,
            presetName: activePresetName,
            onClearPreset: { resetAllCatalogFilters() },
            onFiltersChanged: { applyLiveFilter() },
            onOpenFilters: { showFilterSortSheet = true },
            collapsesOnScroll: !hideTitle,
            part: part
        )
    }

    private var studiosList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(viewModel.studios) { studio in
                        NavigationLink(destination: StudioDetailView(studio: studio)) {
                            StudioCardView(studio: studio, badge: CatalogCardBadge(sortField: selectedSortOption.sortField))
                        }
                        .buttonStyle(.plain)
                        .id(studio.id)
                        .simultaneousGesture(TapGesture().onEnded {
                            lastOpenedStudioId = studio.id
                        })
                    }

                    // Same sentinel as TagsView — without it the list stopped at the first
                    // page (500 studios) with no way to reach the rest.
                    if viewModel.isLoadingMoreStudios {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding()
                    } else if viewModel.hasMoreStudios && !viewModel.studios.isEmpty {
                        Color.clear
                            .frame(height: 1)
                            .onAppear {
                                viewModel.loadMoreStudios()
                            }
                    }
                }
                .measuresGridWidth($gridWidth)
                .padding([.horizontal, .bottom], 16)
                }
            }
            .collapsesCatalogChrome(enabled: !hideTitle)
            .refreshable { performSearch() }
            .onAppear {
                if let id = lastOpenedStudioId {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                        proxy.scrollTo(id, anchor: .top)
                    }
                }
            }
        }
    }
    
}

/// Studio-Bild (PNG/JPG/SVG) über den gemeinsamen `StudioLogoStore`: einmal
/// gerastert, dann aus dem Cache. Kein WebView, kein eigener Request.
struct StudioImageView: View {
    let studio: Studio
    /// The catalog card prints the name itself, so its placeholder shows only the symbol.
    var showsNameInPlaceholder: Bool = true
    /// Told whether a logo is shown (true) or the placeholder (false) once loading ends.
    var onLogoResolved: ((Bool) -> Void)? = nil
    @State private var imageLoadState: ImageLoadState = .loading

    enum ImageLoadState {
        case loading
        case success(Image)
        case failure
    }

    /// Kachel-/Header-Größe in Punkten; das größte Ziel ist der Studio-Detail-Header.
    private static let rasterHeight: CGFloat = 220
    private static let rasterMaxWidth: CGFloat = 660

    var body: some View {
        Group {
            switch imageLoadState {
            case .loading:
                Rectangle()
                    .fill(Color.gray.opacity(DesignTokens.Opacity.placeholder))
                    .overlay(ProgressView())

            case .success(let image):
                image
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)

            case .failure:
                placeholderView
            }
        }
        .task(id: "\(studio.id)|\(studio.updatedAt ?? "")") {
            await loadImage()
            switch imageLoadState {
            case .success: onLogoResolved?(true)
            case .failure: onLogoResolved?(false)
            case .loading: break
            }
        }
    }

    /// Kein eigener Hintergrund — die Kachel bringt ihren mit; ein zweiter Grauton
    /// darüber sah wie ein Bildfehler aus.
    private var placeholderView: some View {
        Color.clear
            .overlay(
                VStack(spacing: 4) {
                    Image(systemName: "building.2")
                        .font(.largeTitle)
                        .foregroundColor(.secondary)
                    if showsNameInPlaceholder {
                        Text(studio.name)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .padding(.horizontal, 4)
                    }
                }
            )
    }

    private func loadImage() async {
        // Stash liefert für Studios ohne Bild einen generischen Platzhalter
        // (`…&default=true`) — dafür lieber der eigene mit Namen.
        if studio.imagePath?.contains("default=true") == true {
            imageLoadState = .failure
            return
        }
        if let image = await StudioLogoStore.shared.image(
            studioId: studio.id, updatedAt: studio.updatedAt,
            height: Self.rasterHeight, maxWidth: Self.rasterMaxWidth
        ) {
            imageLoadState = .success(Image(uiImage: image))
        } else {
            imageLoadState = .failure
        }
    }
}

// Row-based view for list layout
struct StudioRowView: View {
    let studio: Studio
    @ObservedObject private var appearance = AppearanceManager.shared
    @ObservedObject private var studioCounts = StudioCountsStore.shared
    @AppStorage(StudioCountsStore.includeSubStudiosKey) private var includeSubStudios = false

    var body: some View {
        HStack(spacing: 16) {
            // Logo on the left (square with gray background)
            ZStack {
                Color.studioHeaderGray(for: appearance.currentTheme)
                
                StudioImageView(studio: studio)
                    .frame(width: 50, height: 50)
                    .clipped()
            }
            .frame(width: 60, height: 60)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            
            // Studio info
            VStack(alignment: .leading, spacing: 4) {
                Text(studio.name)
                    .font(.headline)
                    .foregroundColor(.primary)
                    .lineLimit(2)
                
                if let parent = studio.parentStudio?.name, !parent.isEmpty {
                    Text(tr("arg_part_of", parent))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }

                HStack(spacing: 10) {
                    HStack(spacing: 4) {
                        Image(systemName: "film")
                            .font(.caption2)
                        Text(tr("arg_count_scenes", studioCounts.display(for: studio, includeSubStudios: includeSubStudios).scenes))
                            .font(.caption)
                    }
                    if studio.subStudioCount > 0 {
                        HStack(spacing: 4) {
                            Image(systemName: "building.2")
                                .font(.caption2)
                            Text(tr(studio.subStudioCount == 1 ? "arg_count_sub_studio" : "arg_count_sub_studios", studio.subStudioCount))
                                .font(.caption)
                        }
                    }
                }
                .foregroundColor(.appAccent)
            }
            
            Spacer()
            
            // Chevron removed as requested
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color.secondaryAppBackground(for: appearance.currentTheme))
        .contentShape(Rectangle())
        .task(id: studio.id) { studioCounts.request(studio.id) }
    }
}

struct StudioCardView: View {
    let studio: Studio
    /// What the list is sorted by; scenes for every sort that is not a count.
    var badge: CatalogCardBadge = .scenes
    @ObservedObject private var appearance = AppearanceManager.shared
    @ObservedObject private var studioCounts = StudioCountsStore.shared
    @AppStorage(StudioCountsStore.includeSubStudiosKey) private var includeSubStudios = false

    /// Whether the logo is on the card; nil while it loads. The name is printed only without one.
    @State private var showsLogo: Bool?

    /// The badge's count, or the scene count when the card does not know that count.
    private func shownCount(_ counts: StudioDisplayCounts) -> (badge: CatalogCardBadge, count: Int) {
        let known = studioCounts.counts[studio.id]
        let value: Int?
        switch badge {
        case .scenes: value = counts.scenes
        case .images: value = studio.imageCount
        case .galleries: value = counts.galleries
        case .performers: value = counts.performers
        case .performersAll: value = known?.performer_count_all ?? counts.performers
        case .oCount: value = counts.oCount
        case .oCountAll: value = known?.o_count_all ?? counts.oCount
        case .rating: value = studio.rating100
        case .markers: value = nil
        }
        if let value { return (badge, value) }
        return (.scenes, counts.scenes)
    }

    /// Same build as the gallery and performer cards: one surface, one count as a glass pill top
    /// right (what the list is sorted by, scenes otherwise). A logo is never cropped, so it sits
    /// centred on the studio grey; it names the studio, so the name is printed over the bottom
    /// edge only when there is no logo. Where the studio stands: top left a favorite heart and
    /// the number of its sub-studios, bottom left "Part of …" for a sub-studio.
    var body: some View {
        let counts = studioCounts.display(for: studio, includeSubStudios: includeSubStudios)
        let shown = shownCount(counts)
        Color.studioHeaderGray(for: appearance.currentTheme)
            // 16:9 like the scene cards: the lower studio rows no longer tower over the others.
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay(
                StudioImageView(
                    studio: studio,
                    showsNameInPlaceholder: false,
                    onLogoResolved: { showsLogo = $0 }
                )
                // The logo stands in for the printed name, so VoiceOver reads the name here.
                .accessibilityElement()
                .accessibilityLabel(studio.name)
                .accessibilityHidden(showsLogo != true)
                // Without a logo the card is its name; the placeholder symbol would sit under it.
                .opacity(showsLogo == false ? 0 : 1)
                .padding(.horizontal, 24)
                .padding(.top, 36)
                .padding(.bottom, 36)
            )
            .overlay(alignment: .topTrailing) {
                CatalogCardCountPill(icon: shown.badge.icon(oCounterIcon: appearance.oCounterIcon),
                                     count: shown.count, spokenLabel: shown.badge.spokenCount(shown.count))
                    .padding(8)
            }
            .overlay(alignment: .topLeading) {
                HStack(spacing: 4) {
                    if studio.favorite == true {
                        Image(systemName: "heart.fill")
                            .font(.caption2.weight(.bold))
                            .foregroundColor(.red)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 5)
                            .stashyGlass(shape: Capsule())
                            .shadow(color: .black.opacity(0.2), radius: 2)
                            .accessibilityLabel(tr("favourite"))
                    }
                    if studio.subStudioCount > 0 {
                        CatalogCardCountPill(
                            icon: "building.2.fill", count: studio.subStudioCount,
                            spokenLabel: tr(studio.subStudioCount == 1 ? "arg_count_sub_studio" : "arg_count_sub_studios", studio.subStudioCount)
                        )
                    }
                }
                .padding(8)
            }
            .overlay(alignment: .bottomLeading) {
                let parent = studio.parentStudio?.name ?? ""
                if showsLogo == false || !parent.isEmpty {
                    VStack(alignment: .leading, spacing: 1) {
                        if showsLogo == false {
                            Text(studio.name)
                                .font(.headline)
                                .foregroundColor(.white)
                                .lineLimit(1)
                        }
                        if !parent.isEmpty {
                            Text(tr("arg_part_of", parent))
                                .font(.caption.weight(.medium))
                                .foregroundColor(.white.opacity(0.75))
                                .lineLimit(1)
                        }
                    }
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, showsLogo == false ? 12 : 9)
                }
            }

            .clipShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.card))
            .contentShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.card))
            .cardShadow()
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .task(id: studio.id) { studioCounts.request(studio.id) }
    }
}

/// Count badge on a catalog card (studios, tags): glass capsule, white symbol and number,
/// read by VoiceOver as "12 scenes".
struct CatalogCardCountPill: View {
    let icon: String
    let count: Int
    /// VoiceOver text, e.g. "3 scenes" (`PerformerBadgeType.spokenCount`).
    let spokenLabel: String

    var body: some View {
        // Same type and shadow as the performer card's pills.
        HStack(spacing: 3) {
            Image(systemName: icon)
                .font(.caption2.weight(.bold))
            Text("\(count)")
                .font(.caption2.weight(.bold))
        }
        .foregroundColor(.white)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .stashyGlass(shape: Capsule())
        .shadow(color: .black.opacity(0.2), radius: 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenLabel)
    }
}

struct StudiosView: View {
    @StateObject private var ownedViewModel = StashDBViewModel()
    let catalogBrowserViewModel: StashDBViewModel?
    let initialSort: StashDBViewModel.StudioSortOption?
    var hideTitle: Bool = false
    let filterMemory: CatalogListFilterMemory<CatalogListFilterSnapshot<StashDBViewModel.StudioSortOption>>?

    init(
        initialSort: StashDBViewModel.StudioSortOption? = nil,
        hideTitle: Bool = false,
        catalogBrowserViewModel: StashDBViewModel? = nil,
        filterMemory: CatalogListFilterMemory<CatalogListFilterSnapshot<StashDBViewModel.StudioSortOption>>? = nil
    ) {
        self.catalogBrowserViewModel = catalogBrowserViewModel
        self.initialSort = initialSort
        self.hideTitle = hideTitle
        self.filterMemory = filterMemory
    }

    var body: some View {
        var content = StudiosViewContent(
                viewModel: catalogBrowserViewModel ?? ownedViewModel,
                initialSort: initialSort,
                hideTitle: hideTitle,
                filterMemory: filterMemory
            )
        return content
    }
}

#Preview {
    StudiosView()
}
#endif
