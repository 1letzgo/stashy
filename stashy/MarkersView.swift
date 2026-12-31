//
//  MarkersView.swift
//  stashy
//

#if !os(tvOS)
import SwiftUI

private struct MarkersViewContent: View {
    @ObservedObject var viewModel: StashDBViewModel
    @ObservedObject var appearanceManager = AppearanceManager.shared
    @ObservedObject var configManager = ServerConfigManager.shared
    @EnvironmentObject var coordinator: NavigationCoordinator
    
    @State private var selectedSortOption: StashDBViewModel.SceneMarkerSortOption = StashDBViewModel.SceneMarkerSortOption(rawValue: TabManager.shared.getSortOption(for: .markers) ?? "") ?? .createdAtDesc
    @State private var selectedFilter: StashDBViewModel.SavedFilter? = nil
    @State private var searchText = ""
    @State private var isSearchVisible = false
    @State private var showFilterSortSheet = false
    @State private var markerLiveChips = SceneLiveChipRowState()
    @State private var liveSheetPresetSelection = ""
    @StateObject private var criteriaDocument = FilterCriteriaDocument(mode: .sceneMarkers, pinsDefaults: true)
    @State private var markerLocalPresets: [MarkerLiveFilterPreset] = MarkerLiveFilterPresetStore.loadPresets()
    @State private var showSaveAsPresetAlert = false
    @State private var presetNameInput = ""
    @State private var showRenamePresetAlert = false
    @State private var showDeletePresetAlert = false
    /// The marker whose Delete was picked in a card's context menu (confirmation open).
    @State private var markerToDelete: SceneMarker?
    /// The marker whose Edit was picked there (its sheet is open).
    @State private var markerToEdit: SceneMarker?
    @State private var studioPickerOptions: [Studio] = []
    @State private var studioPickerLoading = false
    @State private var tagPickerOptions: [Tag] = []
    @State private var tagPickerLoading = false
    @State private var groupPickerOptions: [StashGroup] = []
    @State private var groupPickerLoading = false
    var hideTitle: Bool = false

    init(viewModel: StashDBViewModel, hideTitle: Bool = false, filterMemory: CatalogListFilterMemory<MarkersListFilterSnapshot>? = nil) {
        self.viewModel = viewModel
        self.hideTitle = hideTitle
        self.filterMemory = filterMemory
        if let filterMemory {
            _criteriaDocument = StateObject(wrappedValue: filterMemory.criteriaDocument)
            // Remount (Home sub-tab switch): restore what the list was fetched with.
            if let snap = filterMemory.snapshot {
                _selectedSortOption = State(initialValue: snap.base.sortOption)
                _selectedFilter = State(initialValue: snap.base.selectedFilter)
                _liveSheetPresetSelection = State(initialValue: snap.base.presetSelection)
                _searchText = State(initialValue: snap.base.searchText)
                _isSearchVisible = State(initialValue: snap.base.isSearchVisible)
                _markerLiveChips = State(initialValue: snap.chips)
            }
        }
    }

    /// Host-owned filter state (Home sub-tab, see `CatalogRootFilterMemories`); `nil` = the
    /// state lives and dies with this view.
    private let filterMemory: CatalogListFilterMemory<MarkersListFilterSnapshot>?

    private var filterMemorySnapshot: MarkersListFilterSnapshot {
        MarkersListFilterSnapshot(
            base: CatalogListFilterSnapshot(
                sortOption: selectedSortOption,
                selectedFilter: selectedFilter,
                presetSelection: liveSheetPresetSelection,
                searchText: searchText,
                isSearchVisible: isSearchVisible,
                didApplyDefaultFilter: false
            ),
            chips: markerLiveChips
        )
    }
    
    @Environment(\.verticalSizeClass) var verticalSizeClass
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var gridWidth: CGFloat = 0

    private var columns: [GridItem] {
        DesignTokens.Grid.adaptiveColumns(
            width: gridWidth,
            ideal: DesignTokens.Grid.idealPosterCardWidth,
            minimum: 2,
            maximum: 8
        )
    }

    private func performSearch(isInitialLoad: Bool = true) {
        let chips = markerLiveChips.effectiveLiveFilter(for: selectedFilter)
        // The selected filter's criteria live in `criteriaDocument`, so the fetch sends those —
        // unless the editor is still empty (default filter on appear), then send the filter itself.
        // Chips are scene-level criteria (`scene_filter`); the editor's entries are marker fields.
        let live = criteriaDocument.layered(over: chips.isEmpty ? [:] : ["scene_filter": chips])
        let base = criteriaDocument.isEmpty ? selectedFilter : nil
        viewModel.fetchSceneMarkers(sortBy: selectedSortOption, searchQuery: searchText, filter: base, liveFilter: live)
    }

    /// Mirrors a selected server filter into the advanced criteria editor so it stays editable.
    private func loadCriteriaDocument(from filter: StashDBViewModel.SavedFilter) {
        // `object_filter` holds every criterion in the web UI's format (base filter and chips
        // merged when it was saved); the old `ui_options.stashy` copy would override edits
        // made in Stash itself.
        criteriaDocument.load(filter.criteriaObjectFilter())
    }

    private var sortedServerMarkerFilters: [StashDBViewModel.SavedFilter] {
        viewModel.savedFilters.values
            .filter { $0.mode == .sceneMarkers }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }


    private var catalogFilterSortFABActive: Bool {
        selectedFilter != nil || !criteriaDocument.isEmpty || !liveSheetPresetSelection.isEmpty
    }

    private func loadStudiosForMarkerLivePicker() {
        guard !studioPickerLoading else { return }
        studioPickerLoading = true
        viewModel.fetchStudiosForLiveFilterPicker(mode: .scenesHasScenes) { list in
            studioPickerOptions = list
            studioPickerLoading = false
        }
    }

    private func loadTagsForMarkerLivePicker() {
        guard !tagPickerLoading else { return }
        tagPickerLoading = true
        viewModel.fetchTagsForSceneLiveFilterPicker { list in
            tagPickerOptions = list
            tagPickerLoading = false
        }
    }

    private func loadGroupsForMarkerLivePicker() {
        guard !groupPickerLoading else { return }
        groupPickerLoading = true
        viewModel.fetchGroupsForSceneLiveFilterPicker { list in
            groupPickerOptions = list
            groupPickerLoading = false
        }
    }

    private func refreshMarkerLocalPresets() {
        markerLocalPresets = MarkerLiveFilterPresetStore.loadPresets()
    }

    private func applyLiveFilterFromSheet() {
        performSearch()
    }

    private func clearMarkerLiveChipsOnly() {
        markerLiveChips.clearChipsOnly()
    }

    private func mapMarkerLiveFragmentToChips(_ frag: [String: Any]) {
        markerLiveChips.mapLiveFragmentToChips(frag)
    }

    private func applyServerMarkerSavedFilter(_ f: StashDBViewModel.SavedFilter) {
        if let meta = f.stashyScenePresetMetadata {
            if let bid = meta.baseSavedFilterId, let base = viewModel.savedFilters[bid] {
                selectedFilter = base
            } else {
                selectedFilter = nil
            }
            if SceneLiveChipFilterSupport.savedFilterSupportsLiveChipEditor(selectedFilter) {
                mapMarkerLiveFragmentToChips(meta.liveFragment)
            } else {
                clearMarkerLiveChipsOnly()
                applyAuxIdsFromMarkerFragment(meta.liveFragment)
            }
            if let sr = meta.sortRaw, let parsed = StashDBViewModel.SceneMarkerSortOption(rawValue: sr), parsed != selectedSortOption {
                if parsed == .random && selectedSortOption == .random {
                    viewModel.refreshRandomSeed()
                }
                selectedSortOption = parsed
                TabManager.shared.setSortOption(for: .markers, option: parsed.rawValue)
            }
        } else {
            selectedFilter = f
            let sanitizeAsMarker = (f.mode == .sceneMarkers)
            if SceneLiveChipFilterSupport.savedFilterSupportsLiveChipEditor(f), let raw = f.filterDict {
                mapMarkerLiveFragmentToChips(raw)
            } else {
                clearMarkerLiveChipsOnly()
                let flat: [String: Any]? = {
                    if let raw = f.filterDict { return FilterMapper.sanitize(raw, isMarker: sanitizeAsMarker) }
                    if let obj = f.object_filter, let objDict = obj.value as? [String: Any] {
                        return FilterMapper.sanitize(objDict, isMarker: sanitizeAsMarker)
                    }
                    return nil
                }()
                if let flat { applyAuxIdsFromMarkerFragment(flat) }
            }
        }
        loadCriteriaDocument(from: f)
        applyLiveFilterFromSheet()
    }

    private func applyAuxIdsFromMarkerFragment(_ frag: [String: Any]) {
        let f = FilterMapper.sanitize(frag, isMarker: false)
        markerLiveChips.studioIds = SceneLiveChipFilterSupport.includesIds(fromCriterion: f["studios"])
        markerLiveChips.tagIds = SceneLiveChipFilterSupport.includesIds(fromCriterion: f["tags"])
        markerLiveChips.groupIds = SceneLiveChipFilterSupport.includesIds(fromCriterion: f["groups"])
    }

    private func applyMarkerCatalogPreset(_ preset: MarkerLiveFilterPreset) {
        let sort = preset.sort
        if sort != selectedSortOption {
            if sort == .random && selectedSortOption == .random {
                viewModel.refreshRandomSeed()
            }
            selectedSortOption = sort
            TabManager.shared.setSortOption(for: .markers, option: sort.rawValue)
        }
        if let fid = preset.baseSavedFilterId, let f = viewModel.savedFilters[fid] {
            selectedFilter = f
        } else {
            selectedFilter = nil
        }
        if SceneLiveChipFilterSupport.savedFilterSupportsLiveChipEditor(selectedFilter) {
            mapMarkerLiveFragmentToChips(preset.liveFragment)
        } else {
            clearMarkerLiveChipsOnly()
            applyAuxIdsFromMarkerFragment(preset.liveFragment)
        }
        // Ein lokales Preset speichert seine Kriterien im `liveFragment` — die legt der Editor
        // über die Kriterien des Basisfilters, damit die Sheet zeigt, was wirklich gefiltert wird.
        var mergedPresetCriteria: [String: Any] = selectedFilter?.criteriaObjectFilter() ?? [:]
        for (key, value) in preset.liveFragment { mergedPresetCriteria[key] = value }
        criteriaDocument.load(mergedPresetCriteria)
        applyLiveFilterFromSheet()
    }

    private func applyMarkerPresetFromSelectionIfNeeded() {
        let newId = liveSheetPresetSelection
        guard !newId.isEmpty else { return }
        if let sid = SceneLivePresetTag.parseServerId(newId), let f = viewModel.savedFilters[sid] {
            applyServerMarkerSavedFilter(f)
            return
        }
        if let ls = SceneLivePresetTag.parseLocalUUIDString(newId),
           let uuid = UUID(uuidString: ls),
           let preset = markerLocalPresets.first(where: { $0.id == uuid }) {
            applyMarkerCatalogPreset(preset)
            return
        }
        if let uuid = UUID(uuidString: newId),
           let preset = markerLocalPresets.first(where: { $0.id == uuid }) {
            liveSheetPresetSelection = SceneLivePresetTag.localRow(uuid)
            applyMarkerCatalogPreset(preset)
        }
    }

    private var deleteMarkerPresetConfirmationText: String {
        if let sid = SceneLivePresetTag.parseServerId(liveSheetPresetSelection),
           let f = viewModel.savedFilters[sid] {
            return tr("hint_remove_arg_from_stash_other", f.name)
        }
        if let ls = SceneLivePresetTag.parseLocalUUIDString(liveSheetPresetSelection),
           let uuid = UUID(uuidString: ls),
           let p = markerLocalPresets.first(where: { $0.id == uuid }) {
            return tr("hint_remove_arg_from_this_device", p.name)
        }
        return tr("hint_remove_this_filter_this_cannot")
    }

    private func saveMarkerPresetOverwrite() {
        let sel = liveSheetPresetSelection
        let liveDict = (criteriaDocument.merged(with: [:]) ?? [:])
        if let sid = SceneLivePresetTag.parseServerId(sel) {
            let currentName = viewModel.savedFilters[sid]?.name ?? tr("filter")
            viewModel.saveCatalogSavedFilter(
                mode: .sceneMarkers,
                randomSeedKind: .markers,
                existingId: sid,
                name: currentName,
                sortRaw: selectedSortOption.rawValue,
                sortField: selectedSortOption.sortField,
                sortDirection: selectedSortOption.direction,
                baseFilter: selectedFilter,
                liveFragment: liveDict
            ) { _ in }
            return
        }
        guard let ls = SceneLivePresetTag.parseLocalUUIDString(sel),
              let uuid = UUID(uuidString: ls),
              let index = markerLocalPresets.firstIndex(where: { $0.id == uuid }) else { return }
        let old = markerLocalPresets[index]
        let updated = MarkerLiveFilterPreset(
            id: old.id,
            name: old.name,
            createdAt: old.createdAt,
            sort: selectedSortOption,
            baseSavedFilterId: selectedFilter?.id,
            liveFragment: liveDict
        )
        MarkerLiveFilterPresetStore.upsert(updated)
        refreshMarkerLocalPresets()
    }

    private func saveMarkerPresetAs(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        viewModel.saveCatalogSavedFilter(
            mode: .sceneMarkers,
            randomSeedKind: .markers,
            existingId: nil,
            name: trimmed,
            sortRaw: selectedSortOption.rawValue,
            sortField: selectedSortOption.sortField,
            sortDirection: selectedSortOption.direction,
            baseFilter: selectedFilter,
            liveFragment: (criteriaDocument.merged(with: [:]) ?? [:])
        ) { result in
            if case .success(let saved) = result {
                liveSheetPresetSelection = SceneLivePresetTag.serverRow(saved.id)
                showSaveAsPresetAlert = false
            }
        }
    }

    private func renameMarkerPreset(to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let sel = liveSheetPresetSelection
        if let sid = SceneLivePresetTag.parseServerId(sel) {
            viewModel.saveCatalogSavedFilter(
                mode: .sceneMarkers,
                randomSeedKind: .markers,
                existingId: sid,
                name: trimmed,
                sortRaw: selectedSortOption.rawValue,
                sortField: selectedSortOption.sortField,
                sortDirection: selectedSortOption.direction,
                baseFilter: selectedFilter,
                liveFragment: (criteriaDocument.merged(with: [:]) ?? [:])
            ) { result in
                if case .success = result { showRenamePresetAlert = false }
            }
            return
        }
        guard let ls = SceneLivePresetTag.parseLocalUUIDString(sel),
              let uuid = UUID(uuidString: ls),
              let preset = markerLocalPresets.first(where: { $0.id == uuid }) else { return }
        MarkerLiveFilterPresetStore.upsert(preset.renamed(trimmed))
        refreshMarkerLocalPresets()
        showRenamePresetAlert = false
    }

    private func deleteMarkerPreset() {
        let sel = liveSheetPresetSelection
        if let sid = SceneLivePresetTag.parseServerId(sel) {
            viewModel.destroySavedSceneFilter(id: sid) { result in
                if case .success = result {
                    liveSheetPresetSelection = ""
                    selectedFilter = nil
                    clearMarkerLiveChipsOnly()
                    applyLiveFilterFromSheet()
                    showDeletePresetAlert = false
                }
            }
            return
        }
        guard let ls = SceneLivePresetTag.parseLocalUUIDString(sel),
              let uuid = UUID(uuidString: ls) else { return }
        MarkerLiveFilterPresetStore.remove(id: uuid)
        refreshMarkerLocalPresets()
        liveSheetPresetSelection = ""
        selectedFilter = nil
        clearMarkerLiveChipsOnly()
        applyLiveFilterFromSheet()
        showDeletePresetAlert = false
    }

    private func syncMarkerChipsFromSelectedFilter() {
        var m = markerLiveChips
        m.syncLiveChipsToMatchSelectedFilter(selectedFilter, savedFilters: viewModel.savedFilters)
        markerLiveChips = m
    }

    /// Sets the Settings-configured default filter for this tab, if one is configured and no
    /// filter is active yet. Mirrors the state assignments of the manual server-filter selection
    /// path (minus the fetch) so the preset row and chips stay in sync. Returns whether it applied one.
    @discardableResult
    private func applySettingsDefaultFilterIfNeeded() -> Bool {
        guard selectedFilter == nil else { return false }
        guard let defaultId = TabManager.shared.getDefaultMarkerFilterId(for: .markers),
              let filter = viewModel.savedFilters[defaultId] else { return false }

        selectedFilter = filter
        liveSheetPresetSelection = SceneLivePresetTag.serverRow(filter.id)
        syncMarkerChipsFromSelectedFilter()
        return true
    }

    private var markerLiveMinRating: Binding<Int> {
        Binding(get: { markerLiveChips.minRating }, set: { markerLiveChips.minRating = $0 })
    }
    private var markerLiveOrganized: Binding<Bool?> {
        Binding(get: { markerLiveChips.organized }, set: { markerLiveChips.organized = $0 })
    }
    private var markerLiveInteractive: Binding<Bool?> {
        Binding(get: { markerLiveChips.interactive }, set: { markerLiveChips.interactive = $0 })
    }
    private var markerLiveOrientation: Binding<String?> {
        Binding(get: { markerLiveChips.orientation }, set: { markerLiveChips.orientation = $0 })
    }
    private var markerLivePerformerCount: Binding<Int?> {
        Binding(get: { markerLiveChips.performerCount }, set: { markerLiveChips.performerCount = $0 })
    }
    private var markerLiveResolution: Binding<String?> {
        Binding(get: { markerLiveChips.resolution }, set: { markerLiveChips.resolution = $0 })
    }
    private var markerLivePerformerFavorite: Binding<Bool?> {
        Binding(get: { markerLiveChips.performerFavorite }, set: { markerLiveChips.performerFavorite = $0 })
    }
    private var markerLiveOCounterTag: Binding<String?> {
        Binding(get: { markerLiveChips.oCounterTag }, set: { markerLiveChips.oCounterTag = $0 })
    }
    private var markerLiveStudioIds: Binding<[String]> {
        Binding(get: { markerLiveChips.studioIds }, set: { markerLiveChips.studioIds = $0 })
    }
    private var markerLiveTagIds: Binding<[String]> {
        Binding(get: { markerLiveChips.tagIds }, set: { markerLiveChips.tagIds = $0 })
    }
    private var markerLiveGroupIds: Binding<[String]> {
        Binding(get: { markerLiveChips.groupIds }, set: { markerLiveChips.groupIds = $0 })
    }

    @ViewBuilder
    private var markersFilterSortSheet: some View {
        SceneLiveFilterSheet(
            serverSceneFilters: sortedServerMarkerFilters,
            localPresets: [],
            markerLocalPresets: markerLocalPresets,
            selectedPresetId: $liveSheetPresetSelection,
            criteriaDocument: criteriaDocument,
            sortOption: .dateDesc,
            onSortChange: { _ in },
            onApply: { applyLiveFilterFromSheet() },
            onReset: { resetAllCatalogFilters() },
            onRequestSave: { saveMarkerPresetOverwrite() },
            onRequestSaveAs: {
                presetNameInput = ""
                showSaveAsPresetAlert = true
            },
            onRequestRename: {
                if let sid = SceneLivePresetTag.parseServerId(liveSheetPresetSelection),
                   let f = viewModel.savedFilters[sid] {
                    presetNameInput = f.name
                    showRenamePresetAlert = true
                } else if let ls = SceneLivePresetTag.parseLocalUUIDString(liveSheetPresetSelection),
                          let uuid = UUID(uuidString: ls),
                          let p = markerLocalPresets.first(where: { $0.id == uuid }) {
                    presetNameInput = p.name
                    showRenamePresetAlert = true
                }
            },
            onRequestDelete: { showDeletePresetAlert = true },
            showsSortControls: false,
            useMarkerSort: true,
            markerSortOption: $selectedSortOption,
            onMarkerSortChange: { changeSortOption(to: $0) }
        )
        .environmentObject(viewModel)
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.appBackground)
        .onAppear {
            SceneLivePresetTag.migrateLegacySelection(&liveSheetPresetSelection)
            refreshMarkerLocalPresets()
            applyMarkerPresetFromSelectionIfNeeded()
            viewModel.fetchSavedFilters { _ in
                applyMarkerPresetFromSelectionIfNeeded()
            }
        }
        .onChange(of: liveSheetPresetSelection) { _, newId in
            guard showFilterSortSheet else { return }
            if newId.isEmpty {
                selectedFilter = nil
                clearMarkerLiveChipsOnly()
                applyLiveFilterFromSheet()
                return
            }
            if let sid = SceneLivePresetTag.parseServerId(newId), let f = viewModel.savedFilters[sid] {
                applyServerMarkerSavedFilter(f)
                return
            }
            if let ls = SceneLivePresetTag.parseLocalUUIDString(newId),
               let uuid = UUID(uuidString: ls),
               let preset = markerLocalPresets.first(where: { $0.id == uuid }) {
                applyMarkerCatalogPreset(preset)
                return
            }
            if let uuid = UUID(uuidString: newId),
               let preset = markerLocalPresets.first(where: { $0.id == uuid }) {
                liveSheetPresetSelection = SceneLivePresetTag.localRow(uuid)
                applyMarkerCatalogPreset(preset)
            }
        }
    }

    private var markersMainStack: some View {
        Group {
            if configManager.activeConfig == nil {
                ConnectionErrorView { performSearch() }
            } else if (viewModel.isLoadingMarkers && viewModel.sceneMarkers.isEmpty) || (viewModel.isLoadingSavedFilters && viewModel.savedFilters.isEmpty) {
                // Keep the bar while a sort/filter change refetches, so it does not jump away.
                VStack(spacing: 0) {
                    quickBar
                    StandardLoadingView(message: tr("loading_markers"))
                }
            } else if viewModel.sceneMarkers.isEmpty && viewModel.errorMessage != nil {
                ConnectionErrorView(title: viewModel.errorMessage ?? tr("server_not_reachable")) { performSearch() }
            } else if viewModel.sceneMarkers.isEmpty {
                VStack(spacing: 0) {
                    if !criteriaDocument.isEmpty || activePresetName != nil { quickBar }
                    emptyStateView
                }
            } else {
                // Pinned above the list so it always shows, also after coming back from a detail page.
                markersList
                    .catalogPinnedQuickBar { quickBar }
            }
        }
        .applyAppBackground()
        .onChange(of: searchText) { oldValue, newValue in
            NSObject.cancelPreviousPerformRequests(withTarget: self)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                if newValue == self.searchText {
                    self.performSearch()
                }
            }
        }
        .stashyCatalogChrome(catalogChromeConfig)
        .homeBreadcrumbChrome(homeMenu) { quickBar(part: .sortMenu) }
    }

    private var catalogChromeConfig: CatalogChromeConfig {
        CatalogChromeConfig(
            title: tr("markers"),
            ownsNavigationBar: !hideTitle,
            visibility: CatalogFloatingChromeState(
                hasActiveServerConfig: configManager.activeConfig != nil,
                primaryListIsEmpty: viewModel.sceneMarkers.isEmpty,
                errorMessage: viewModel.errorMessage
            ),
            isPresented: true,
            search: CatalogSearchChrome(
                text: $searchText,
                isVisible: $isSearchVisible,
                prompt: tr("placeholder_search_markers"),
                onClear: { performSearch() }
            )
        )
    }

    var body: some View {
        markersMainStack
        .sheet(isPresented: $showFilterSortSheet) {
            markersFilterSortSheet
        }
        .alert(tr("action_save_as_new"), isPresented: $showSaveAsPresetAlert) {
            TextField(tr("name"), text: $presetNameInput)
            Button(tr("action_save")) { saveMarkerPresetAs(name: presetNameInput) }
            Button(tr("action_cancel"), role: .cancel) { }
        } message: {
            Text(tr("hint_creates_new_saved_marker_filter"))
        }
        .alert(tr("action_rename_filter"), isPresented: $showRenamePresetAlert) {
            TextField(tr("name"), text: $presetNameInput)
            Button(tr("action_rename")) { renameMarkerPreset(to: presetNameInput) }
            Button(tr("action_cancel"), role: .cancel) { }
        } message: {
            Text(tr("hint_renames_selected_stash_saved_filter"))
        }
        .alert(tr("action_delete_filter"), isPresented: $showDeletePresetAlert) {
            Button(tr("action_delete"), role: .destructive) { deleteMarkerPreset() }
            Button(tr("action_cancel"), role: .cancel) { }
        } message: {
            Text(deleteMarkerPresetConfirmationText)
        }
        .onAppear {
            if !coordinator.activeSearchText.isEmpty {
                searchText = coordinator.activeSearchText
                isSearchVisible = true
                coordinator.activeSearchText = ""
                performSearch()
                viewModel.fetchSavedFilters()
                refreshMarkerLocalPresets()
                return
            }
            
            // Were saved filters already loaded (warm view model from another catalog sub-tab),
            // `onChange(of: savedFilters)` below never fires - apply the default here instead.
            if applySettingsDefaultFilterIfNeeded() {
                performSearch()
            } else if TabManager.shared.getDefaultMarkerFilterId(for: .markers) == nil || !viewModel.savedFilters.isEmpty {
                if viewModel.sceneMarkers.isEmpty {
                    performSearch()
                }
            }
            viewModel.fetchSavedFilters()
            refreshMarkerLocalPresets()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("DefaultFilterChanged"))) { notification in
            if let tabId = notification.userInfo?["tab"] as? String, tabId == AppTab.markers.rawValue {
                if let defaultId = TabManager.shared.getDefaultMarkerFilterId(for: .markers),
                   let newFilter = viewModel.savedFilters[defaultId] {
                    selectedFilter = newFilter
                } else {
                    selectedFilter = nil
                }
                syncMarkerChipsFromSelectedFilter()
                performSearch()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("DefaultSortChanged"))) { notification in
            if let tabId = notification.userInfo?["tab"] as? String, tabId == AppTab.markers.rawValue {
                let newSort = StashDBViewModel.SceneMarkerSortOption(rawValue: TabManager.shared.getPersistentSortOption(for: .markers) ?? "") ?? .createdAtDesc
                changeSortOption(to: newSort)
            }
        }
        .onDisappear {
            filterMemory?.snapshot = filterMemorySnapshot
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("ServerConfigChanged"))) { _ in
            selectedFilter = nil
            liveSheetPresetSelection = ""
            criteriaDocument.clear()
            clearMarkerLiveChipsOnly()
            refreshMarkerLocalPresets()
            performSearch()
        }
        .sceneLiveUpdates(using: viewModel)
        .onChange(of: viewModel.savedFilters) { _, _ in
            if selectedFilter == nil {
                if applySettingsDefaultFilterIfNeeded() {
                    performSearch()
                } else if !viewModel.isLoadingSavedFilters {
                    performSearch()
                }
            }
        }
        .onChange(of: viewModel.isLoadingSavedFilters) { oldValue, isLoading in
            if oldValue == true && isLoading == false {
                if viewModel.sceneMarkers.isEmpty && !viewModel.isLoadingMarkers && selectedFilter == nil {
                    performSearch()
                }
            }
        }
    }
    
    private func changeSortOption(to newOption: StashDBViewModel.SceneMarkerSortOption) {
        if newOption == .random && selectedSortOption == .random {
            viewModel.refreshRandomSeed()
        }
        selectedSortOption = newOption
        TabManager.shared.setSortOption(for: .markers, option: newOption.rawValue)
        performSearch()
    }

    private var emptyStateView: some View {
        SharedEmptyStateView(
            icon: "bookmark.fill",
            title: tr("empty_markers_found"),
            buttonText: tr("action_reload"),
            onRetry: { performSearch() }
        )
    }

    /// Sheet "Reset" and the saved-filter chip's ✕: drops the preset and every criterion.
    private func resetAllCatalogFilters() {
        liveSheetPresetSelection = ""
        selectedFilter = nil
        criteriaDocument.clear()
        clearMarkerLiveChipsOnly()
        applyLiveFilterFromSheet()
    }

    /// Name of the active saved filter / local preset for the removable chip above the list.
    private var activePresetName: String? {
        if let ls = SceneLivePresetTag.parseLocalUUIDString(liveSheetPresetSelection), let uuid = UUID(uuidString: ls) {
            return markerLocalPresets.first { $0.id == uuid }?.name
        }
        if let sid = SceneLivePresetTag.parseServerId(liveSheetPresetSelection) {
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
            mode: .sceneMarkers,
            sort: selectedSortOption,
            onSort: { changeSortOption(to: $0) },
            document: criteriaDocument,
            presetName: activePresetName,
            onClearPreset: { resetAllCatalogFilters() },
            onFiltersChanged: { applyLiveFilterFromSheet() },
            onOpenFilters: { showFilterSortSheet = true },
            collapsesOnScroll: !hideTitle,
            part: part
        )
    }

    private var markersList: some View {
        ScrollView {
            VStack(spacing: 0) {
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(viewModel.sceneMarkers) { marker in
                    if let markerScene = marker.scene {
                        let mappedScene = markerScene.toScene().withResumeTime(marker.seconds)
                        // The marker's time is the page's explicit start: it wins over the resume
                        // point and over a mini player that still runs this scene elsewhere.
                        NavigationLink(destination: LazyView { SceneDetailView(scene: mappedScene, autoPlay: true, autoPlayStartAt: marker.seconds) }) {
                            MarkerCardView(marker: marker)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            MarkerEditMenuButton { markerToEdit = marker }
                            MarkerDeleteMenuButton { markerToDelete = marker }
                        }
                    } else {
                        MarkerCardView(marker: marker)
                            .contextMenu { MarkerDeleteMenuButton { markerToDelete = marker } }
                    }
                }
                
                if viewModel.isLoadingMarkers {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding()
                } else if viewModel.hasMoreMarkers && !viewModel.sceneMarkers.isEmpty {
                    Color.clear
                        .frame(height: 1)
                        .onAppear {
                            viewModel.loadMoreMarkers()
                        }
                }
            }
            .measuresGridWidth($gridWidth)
            .padding([.horizontal, .bottom], 16)
            }
        }
        .collapsesCatalogChrome(enabled: !hideTitle)
        .refreshable { performSearch() }
        .markerDeleteAlert($markerToDelete, viewModel: viewModel)
        .markerEditSheet($markerToEdit, viewModel: viewModel)
    }
}

struct MarkersView: View {
    @StateObject private var ownedViewModel = StashDBViewModel()
    let catalogBrowserViewModel: StashDBViewModel?
    var hideTitle: Bool = false
    let filterMemory: CatalogListFilterMemory<MarkersListFilterSnapshot>?

    init(hideTitle: Bool = false, catalogBrowserViewModel: StashDBViewModel? = nil, filterMemory: CatalogListFilterMemory<MarkersListFilterSnapshot>? = nil) {
        self.hideTitle = hideTitle
        self.catalogBrowserViewModel = catalogBrowserViewModel
        self.filterMemory = filterMemory
    }

    var body: some View {
        var content = MarkersViewContent(viewModel: catalogBrowserViewModel ?? ownedViewModel, hideTitle: hideTitle, filterMemory: filterMemory)
        return content
    }
}

/// "Delete Marker" for a marker's context menu; the confirmation is `markerDeleteAlert`.
/// Nothing while Settings › Design › Editing hides Delete (an empty context menu never opens).
struct MarkerDeleteMenuButton: View {
    let action: () -> Void
    @DeleteActionsShown private var showsDelete

    var body: some View {
        if showsDelete {
            Button(role: .destructive, action: action) {
                Label(tr("action_delete_marker"), systemImage: "trash")
            }
        }
    }
}

extension View {
    /// The confirmation for deleting `marker` (set it to ask). Deletes through
    /// `StashDBViewModel.deleteSceneMarker`, whose `SceneMarkerDeleted` lets every list, the
    /// scene page and Feeds drop the marker; `onDeleted` runs after that.
    func markerDeleteAlert(_ marker: Binding<SceneMarker?>, viewModel: StashDBViewModel, sceneId: String? = nil, onDeleted: @escaping (SceneMarker) -> Void = { _ in }) -> some View {
        alert(
            tr("confirm_delete_marker"),
            isPresented: Binding(get: { marker.wrappedValue != nil }, set: { if !$0 { marker.wrappedValue = nil } }),
            presenting: marker.wrappedValue
        ) { item in
            Button(tr("action_delete"), role: .destructive) {
                viewModel.deleteSceneMarker(item, sceneId: sceneId) { result in
                    switch result {
                    case .success:
                        HapticManager.light()
                        ToastManager.shared.show(tr("marker_deleted"), icon: "trash", style: .success)
                        onDeleted(item)
                    case .failure(let error):
                        AppLog.error("Marker delete failed: \(error.localizedDescription)")
                        ToastManager.shared.show(tr("error_delete_marker"), icon: "exclamationmark.triangle", style: .error)
                    }
                }
            }
            Button(tr("action_cancel"), role: .cancel) {}
        } message: { _ in
            Text(tr("hint_marker_is_removed_scene_stays"))
        }
    }
}

struct MarkerCardView: View {
    let marker: SceneMarker
    @ObservedObject var appearanceManager = AppearanceManager.shared

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .bottomLeading) {
                // Background Image
                ZStack {
                    Color.studioHeaderGray
                    
                    if let thumbURL = marker.thumbnailURL {
                        CustomAsyncImage(url: thumbURL) { loader in
                            if loader.isLoading {
                                ProgressView()
                            } else if let image = loader.image {
                                image
                                    .resizable()
                                    .scaledToFill()
                            } else {
                                Image(systemName: "bookmark.fill")
                                    .font(.largeTitle)
                                    .foregroundColor(appearanceManager.tintColor)
                            }
                        }
                    } else {
                        Image(systemName: "bookmark.fill")
                            .font(.largeTitle)
                            .foregroundColor(appearanceManager.tintColor)
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
                .clipped()
                
                // Bottom Gradient for contrast
                LinearGradient(colors: [.black.opacity(0.8), .clear], startPoint: .bottom, endPoint: .top)
                    .frame(height: 60)
                
                // Overlay Info
                VStack {
                    HStack(alignment: .top) {
                        // Marker Name (Top Left)
                        Text(marker.title ?? tr("marker"))
                            .font(.caption2.weight(.bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .stashyGlass(shape: Capsule())
                            .lineLimit(1)
                        
                        Spacer()
                        
                        // Play count pill (Top Right)
                        if let playCount = marker.playCount, playCount > 0 {
                            HStack(spacing: 3) {
                                Image(systemName: "play.circle.fill")
                                    .font(.caption2)
                                Text("\(playCount)")
                                    .font(.caption2.weight(.bold))
                            }
                            .foregroundColor(.white)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .stashyGlass(shape: Capsule())
                        }
                    }
                    
                    Spacer()
                    
                    // Scene Name (Bottom Left)
                    Text(marker.scene?.title ?? tr("unknown_scene"))
                        .font(.caption)
                        .fontWeight(.bold)
                        .foregroundColor(.white)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .bottomLeading)
                        .shadow(color: .black.opacity(0.8), radius: 2, x: 0, y: 1)
                }
                .padding(8)
            }
        }
        .aspectRatio(16/9, contentMode: .fit)
        .background(Color.secondaryAppBackground)
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.card))
        .cardShadow()
    }
}
#endif
