#if !os(tvOS)
//
//  GalleriesView.swift
//  stashy
//
//  Created by Daniel Goletz on 13.01.26.
//

import SwiftUI

/// Lets another screen reuse the full gallery list (filter, sort, presets) with its own behaviour.
struct GalleryListHost {
    var title: String
    /// Replaces the push to `ImagesView`.
    var onOpen: (Gallery) -> Void
    /// Replaces `GalleryCardView`.
    var card: (Gallery) -> AnyView
    /// Replaces the Settings card columns; gets the grid width.
    var gridItems: (CGFloat) -> [GridItem]
    var onGalleriesChanged: ([Gallery]) -> Void
    /// The host's own Settings default filter, replacing the Galleries tab's.
    var defaultFilterId: () -> String?
    /// `tab` value of the `DefaultFilterChanged` notification that belongs to `defaultFilterId`.
    var defaultFilterChangeKey: String
}

private struct GalleriesViewContent: View {
    @ObservedObject var viewModel: StashDBViewModel
    @ObservedObject var configManager = ServerConfigManager.shared
    @EnvironmentObject var coordinator: NavigationCoordinator
    @State private var selectedSortOption: StashDBViewModel.GallerySortOption = StashDBViewModel.GallerySortOption(rawValue: TabManager.shared.getSortOption(for: .galleries) ?? "") ?? .dateDesc
    @State private var selectedFilter: StashDBViewModel.SavedFilter? = nil
    /// Settings default filter applies once per view lifetime (force = DefaultFilterChanged
    /// excepted); otherwise every appear re-applied it after the user reset to Any.
    @State private var didApplyDefaultFilter = false
    @State private var searchText = ""
    @State private var isSearchVisible = false
    var hideTitle: Bool = false

    @State private var showFilterSortSheet = false
    @StateObject private var criteriaDocument = FilterCriteriaDocument(mode: .galleries, pinsDefaults: true)
    @State private var catalogPresetRowSelection = ""
    @State private var localCatalogPresets: [GalleryListLiveFilterPreset] = GalleryListLiveFilterPresetStore.loadPresets()
    @State private var showSaveAsCatalogPresetAlert = false
    @State private var catalogPresetNameInput = ""
    @State private var showRenameCatalogPresetAlert = false
    @State private var renameCatalogPresetInput = ""
    @State private var showDeleteCatalogPresetAlert = false
    @State private var liveFilterFavorite: Bool?
    @State private var liveFilterMinRating: Int = 0
    @State private var liveFilterFiles: String?
    @State private var liveFilterStudioId: String?
    @State private var studioPickerOptions: [Studio] = []
    @State private var studioPickerLoading = false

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
        criteriaDocument.merged(with: isLiveFilterActive ? activeLiveFilterDict : [:])
    }

    private var catalogFilterSortFABActive: Bool {
        selectedFilter != nil || !criteriaDocument.isEmpty || !catalogPresetRowSelection.isEmpty
    }

    private var sortedServerGalleryFilters: [StashDBViewModel.SavedFilter] {
        viewModel.savedFilters.values
            .filter { $0.mode == .galleries }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }


    private func refreshGalleryLocalPresets() {
        localCatalogPresets = GalleryListLiveFilterPresetStore.loadPresets()
    }

    private func clearGalleryLiveChipsOnly() {
        liveFilterFavorite = nil
        liveFilterMinRating = 0
        liveFilterFiles = nil
        liveFilterStudioId = nil
    }

    private func loadGalleryStudioPickerOptions() {
        guard !studioPickerLoading else { return }
        studioPickerLoading = true
        viewModel.fetchStudiosForLiveFilterPicker(mode: .galleriesHasGalleries) { list in
            studioPickerOptions = list
            studioPickerLoading = false
        }
    }

    private func mapGalleryLiveFragmentToChips(_ frag: [String: Any]) {
        clearGalleryLiveChipsOnly()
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
        if let fc = frag["file_count"] as? [String: Any], let mod = fc["modifier"] as? String {
            if mod == "GREATER_THAN" {
                liveFilterFiles = "has"
            } else if mod == "EQUALS" {
                liveFilterFiles = "none"
            }
        }
        if CatalogLiveChipFilterSupport.isNullCriterion(frag["studios"]) {
            liveFilterStudioId = CatalogLiveChipFilterSupport.noneChipValue
        } else if let st = frag["studios"] as? [String: Any],
           (st["modifier"] as? String) == "INCLUDES",
           let vals = st["value"] as? [Any] {
            let ids = vals.compactMap { $0 as? String }
            liveFilterStudioId = ids.first
        }
    }

    private func applyLiveFilter() {
        viewModel.currentGalleryLiveFilter = effectiveLiveFilter ?? [:]
        performSearch()
    }

    private func applyGalleryCatalogPreset(_ preset: GalleryListLiveFilterPreset) {
        if preset.sort != selectedSortOption {
            if preset.sort == .random && selectedSortOption == .random {
                viewModel.refreshRandomSeed()
            }
            selectedSortOption = preset.sort
            TabManager.shared.setSortOption(for: .galleries, option: preset.sort.rawValue)
        }
        if let fid = preset.baseSavedFilterId, let f = viewModel.savedFilters[fid] {
            selectedFilter = f
        } else {
            selectedFilter = nil
        }
        if CatalogLiveChipFilterSupport.gallerySavedFilterSupportsLiveEditor(selectedFilter) {
            mapGalleryLiveFragmentToChips(preset.liveFragment)
        } else {
            clearGalleryLiveChipsOnly()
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

    private func applyServerGallerySavedFilter(_ f: StashDBViewModel.SavedFilter) {
        if let meta = f.stashyCatalogPresetMetadata {
            if let bid = meta.baseSavedFilterId, let base = viewModel.savedFilters[bid] {
                selectedFilter = base
            } else {
                selectedFilter = nil
            }
            if CatalogLiveChipFilterSupport.gallerySavedFilterSupportsLiveEditor(selectedFilter) {
                mapGalleryLiveFragmentToChips(meta.liveFragment)
            } else {
                clearGalleryLiveChipsOnly()
            }
            if let sr = meta.sortRaw, let parsed = StashDBViewModel.GallerySortOption(rawValue: sr), parsed != selectedSortOption {
                if parsed == .random && selectedSortOption == .random {
                    viewModel.refreshRandomSeed()
                }
                selectedSortOption = parsed
                TabManager.shared.setSortOption(for: .galleries, option: parsed.rawValue)
            }
        } else {
            selectedFilter = f
            if CatalogLiveChipFilterSupport.gallerySavedFilterSupportsLiveEditor(f), let raw = f.filterDict {
                mapGalleryLiveFragmentToChips(raw)
            } else {
                clearGalleryLiveChipsOnly()
            }
        }
        loadCriteriaDocument(from: f)
        performSearch()
    }

    private func applyCatalogPresetSelectionFromSheetIfNeeded() {
        let newId = catalogPresetRowSelection
        guard !newId.isEmpty else { return }
        if let sid = ListLivePresetTag.parseServerId(newId), let f = viewModel.savedFilters[sid] {
            applyServerGallerySavedFilter(f)
            return
        }
        if let ls = ListLivePresetTag.parseLocalUUIDString(newId),
           let uuid = UUID(uuidString: ls),
           let preset = localCatalogPresets.first(where: { $0.id == uuid }) {
            applyGalleryCatalogPreset(preset)
            return
        }
        if let uuid = UUID(uuidString: newId),
           let preset = localCatalogPresets.first(where: { $0.id == uuid }) {
            catalogPresetRowSelection = ListLivePresetTag.localRow(uuid)
            applyGalleryCatalogPreset(preset)
        }
    }

    private var deleteGalleryCatalogPresetConfirmationText: String {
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

    private func saveGalleryCatalogPresetOverwrite() {
        let sel = catalogPresetRowSelection
        if let sid = ListLivePresetTag.parseServerId(sel) {
            let name = viewModel.savedFilters[sid]?.name ?? tr("filter")
            viewModel.saveCatalogSavedFilter(
                mode: .galleries,
                randomSeedKind: .galleries,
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
        let updated = GalleryListLiveFilterPreset(
            id: old.id,
            name: old.name,
            createdAt: old.createdAt,
            sort: selectedSortOption,
            baseSavedFilterId: selectedFilter?.id,
            liveFragment: criteriaDocument.merged(with: activeLiveFilterDict) ?? [:]
        )
        GalleryListLiveFilterPresetStore.upsert(updated)
        refreshGalleryLocalPresets()
    }

    private func saveGalleryCatalogPresetAs(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        viewModel.saveCatalogSavedFilter(
            mode: .galleries,
            randomSeedKind: .galleries,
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

    private func renameGalleryCatalogPreset(to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let sel = catalogPresetRowSelection
        if let sid = ListLivePresetTag.parseServerId(sel) {
            viewModel.saveCatalogSavedFilter(
                mode: .galleries,
                randomSeedKind: .galleries,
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
        GalleryListLiveFilterPresetStore.upsert(preset.renamed(trimmed))
        refreshGalleryLocalPresets()
        showRenameCatalogPresetAlert = false
    }

    private func deleteGalleryCatalogPreset() {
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
        GalleryListLiveFilterPresetStore.remove(id: uuid)
        refreshGalleryLocalPresets()
        catalogPresetRowSelection = ""
        showDeleteCatalogPresetAlert = false
    }

    private func handleGalleryCatalogPresetSelectionChange(_ newId: String) {
        // Sheet picker and floating-bar filter Menu both drive this.
        if newId.isEmpty {
            selectedFilter = nil
            clearGalleryLiveChipsOnly()
            applyLiveFilter()
            return
        }
        if let sid = ListLivePresetTag.parseServerId(newId), let f = viewModel.savedFilters[sid] {
            applyServerGallerySavedFilter(f)
            return
        }
        if let ls = ListLivePresetTag.parseLocalUUIDString(newId),
           let uuid = UUID(uuidString: ls),
           let preset = localCatalogPresets.first(where: { $0.id == uuid }) {
            applyGalleryCatalogPreset(preset)
        }
    }
    
    init(
        viewModel: StashDBViewModel,
        initialSort: StashDBViewModel.GallerySortOption? = nil,
        hideTitle: Bool = false,
        filterMemory: CatalogListFilterMemory<CatalogListFilterSnapshot<StashDBViewModel.GallerySortOption>>? = nil,
        host: GalleryListHost? = nil
    ) {
        self.viewModel = viewModel
        self.hideTitle = hideTitle
        self.filterMemory = filterMemory
        self.host = host
        let savedSort = StashDBViewModel.GallerySortOption(rawValue: TabManager.shared.getSortOption(for: .galleries) ?? "")
        _selectedSortOption = State(initialValue: initialSort ?? savedSort ?? .dateDesc)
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

    private let host: GalleryListHost?

    /// Host-owned filter state (Home sub-tab, see `CatalogRootFilterMemories`); `nil` = the
    /// state lives and dies with this view.
    private let filterMemory: CatalogListFilterMemory<CatalogListFilterSnapshot<StashDBViewModel.GallerySortOption>>?

    private var filterMemorySnapshot: CatalogListFilterSnapshot<StashDBViewModel.GallerySortOption> {
        CatalogListFilterSnapshot(
            sortOption: selectedSortOption,
            selectedFilter: selectedFilter,
            presetSelection: catalogPresetRowSelection,
            searchText: searchText,
            isSearchVisible: isSearchVisible,
            didApplyDefaultFilter: didApplyDefaultFilter
        )
    }
    
    @ObservedObject private var tabManager = TabManager.shared

    @State private var cardGridWidth: CGFloat = 0


    private var columns: [GridItem] {
        if let host { return host.gridItems(cardGridWidth) }
        return tabManager.catalogCardColumns(for: CatalogCardColumnScope.galleries).gridItems(width: cardGridWidth)
    }

    // Safe sort change function
    private func changeSortOption(to newOption: StashDBViewModel.GallerySortOption) {
        if newOption == .random && selectedSortOption == .random {
            viewModel.refreshRandomSeed()
        }
        selectedSortOption = newOption
        
        // Save to TabManager
        TabManager.shared.setSortOption(for: .galleries, option: newOption.rawValue)
        
        // Fetch new data immediately
        viewModel.fetchGalleries(
            sortBy: newOption,
            searchQuery: searchText,
            isInitialLoad: true,
            filter: fetchBaseFilter,
            liveFilter: effectiveLiveFilter
        )
    }

    private func performSearch(isInitialLoad: Bool = true) {
        viewModel.fetchGalleries(
            sortBy: selectedSortOption,
            searchQuery: searchText,
            isInitialLoad: isInitialLoad,
            filter: fetchBaseFilter,
            liveFilter: effectiveLiveFilter
        )
    }

    var body: some View {
        galleriesCoreChrome
            .sheet(isPresented: $showFilterSortSheet, content: galleriesFilterSortSheet)
            .onChange(of: catalogPresetRowSelection) { _, newId in
                handleGalleryCatalogPresetSelectionChange(newId)
            }
            .alert(tr("action_save_as_new"), isPresented: $showSaveAsCatalogPresetAlert) {
                TextField(tr("name"), text: $catalogPresetNameInput)
                Button(tr("action_save")) { saveGalleryCatalogPresetAs(name: catalogPresetNameInput) }
                Button(tr("action_cancel"), role: .cancel) {}
            } message: {
                Text(tr("hint_save_current_sort_filter_and"))
            }
            .alert(tr("action_rename"), isPresented: $showRenameCatalogPresetAlert) {
                TextField(tr("name"), text: $renameCatalogPresetInput)
                Button(tr("action_save")) { renameGalleryCatalogPreset(to: renameCatalogPresetInput) }
                Button(tr("action_cancel"), role: .cancel) {}
            } message: {
                Text(tr("hint_rename_this_preset_or_saved"))
            }
            .alert(tr("confirm_delete_filter"), isPresented: $showDeleteCatalogPresetAlert) {
                Button(tr("action_delete"), role: .destructive) { deleteGalleryCatalogPreset() }
                Button(tr("action_cancel"), role: .cancel) {}
            } message: {
                Text(deleteGalleryCatalogPresetConfirmationText)
            }
    }

    @ViewBuilder
    private var galleriesPrimaryContent: some View {
        if configManager.activeConfig == nil {
            ConnectionErrorView { performSearch() }
        } else if viewModel.isLoadingGalleries && viewModel.galleries.isEmpty {
            // Keep the bar while a sort/filter change refetches, so it does not jump away.
            VStack(spacing: 0) {
                quickBar
                StandardLoadingView(message: tr("loading_galleries"))
            }
        } else if viewModel.galleries.isEmpty && viewModel.errorMessage != nil {
            ConnectionErrorView(title: viewModel.errorMessage ?? tr("server_not_reachable")) { performSearch() }
        } else if viewModel.galleries.isEmpty {
            VStack(spacing: 0) {
                if !criteriaDocument.isEmpty || activePresetName != nil { quickBar }
                SharedEmptyStateView(
                    icon: "photo.stack",
                    title: tr("empty_galleries_found"),
                    buttonText: tr("action_reload"),
                    onRetry: { performSearch() }
                )
            }
        } else {
            // Pinned above the list so it always shows, also after coming back from a detail page.
            galleriesGridScroll
                .catalogPinnedQuickBar { quickBar }
        }
    }

    /// Sheet "Reset" and the saved-filter chip's ✕: drops the preset and every criterion.
    private func resetAllCatalogFilters() {
        catalogPresetRowSelection = ""
        selectedFilter = nil
        clearGalleryLiveChipsOnly()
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
            mode: .galleries,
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

    private var galleriesGridScroll: some View {
        let cardColumns = tabManager.catalogCardColumns(for: CatalogCardColumnScope.galleries)
        return ScrollView {
            VStack(spacing: 0) {
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(viewModel.galleries) { gallery in
                    if let host {
                        Button {
                            HapticManager.light()
                            host.onOpen(gallery)
                        } label: {
                            host.card(gallery)
                        }
                        .buttonStyle(.plain)
                    } else {
                        NavigationLink(destination: LazyView { ImagesView(gallery: gallery) }) {
                            GalleryCardView(
                                gallery: gallery,
                                aspectRatio: cardColumns.cardAspectRatio
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }

                if viewModel.isLoadingGalleries {
                    ProgressView()
                        .padding()
                } else if viewModel.hasMoreGalleries {
                    Color.clear
                        .frame(height: 1)
                        .onAppear {
                            viewModel.loadMoreGalleries(searchQuery: searchText)
                        }
                }
            }
            .measuresGridWidth($cardGridWidth)
            .id(cardColumns)
            .padding([.horizontal, .bottom], 16)
            }
        }
        .collapsesCatalogChrome(enabled: !hideTitle)
        .background(Color.appBackground)
        .refreshable { performSearch() }
    }

    private var galleriesFloatingBarChrome: CatalogFloatingChromeState {
        CatalogFloatingChromeState(
            hasActiveServerConfig: configManager.activeConfig != nil,
            primaryListIsEmpty: viewModel.galleries.isEmpty,
            errorMessage: viewModel.errorMessage
        )
    }

    /// Single source for nav bar + slot chrome. The legacy/native branch lives in `stashyCatalogChrome`.
    private var catalogChromeConfig: CatalogChromeConfig {
        CatalogChromeConfig(
            title: host?.title ?? tr("galleries"),
            ownsNavigationBar: !hideTitle,
            visibility: galleriesFloatingBarChrome,
            isPresented: true,
            // Embedded in a detail screen the parent owns the nav bar, so no search field here.
            search: hideTitle ? nil : CatalogSearchChrome(
                text: $searchText,
                isVisible: $isSearchVisible,
                prompt: tr("placeholder_search_galleries"),
                onClear: { performSearch() }
            )
        )
    }

    private var galleriesCoreChrome: some View {
        galleriesPrimaryContent
            .applyAppBackground()
            .stashyCatalogChrome(catalogChromeConfig)
            .homeBreadcrumbChrome(homeMenu) { quickBar(part: .sortMenu) }
            .onChange(of: searchText) { _, newValue in
                NSObject.cancelPreviousPerformRequests(withTarget: self)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    if newValue == self.searchText {
                        performSearch()
                    }
                }
            }
            .onAppear(perform: handleGalleriesAppear)
            .onChange(of: viewModel.galleries) { _, galleries in host?.onGalleriesChanged(galleries) }
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("DefaultFilterChanged"))) { notification in
                handleGalleriesDefaultFilterChanged(notification)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("DefaultSortChanged"))) { notification in
                handleGalleriesDefaultSortChanged(notification)
            }
            .onDisappear {
                filterMemory?.snapshot = filterMemorySnapshot
            }
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("ServerConfigChanged"))) { _ in
                selectedFilter = nil
                didApplyDefaultFilter = false
                catalogPresetRowSelection = ""
                criteriaDocument.clear()
                clearGalleryLiveChipsOnly()
                refreshGalleryLocalPresets()
                performSearch()
            }
            .onChange(of: viewModel.savedFilters) { _, newValue in
                handleGalleriesSavedFiltersChanged(newValue)
            }
            .onChange(of: viewModel.isLoadingSavedFilters) { oldValue, isLoading in
                if oldValue == true && isLoading == false, !viewModel.isLoadingGalleries {
                    if applyGalleriesDefaultFilterFromSettingsIfNeeded(force: false) {
                        performSearch()
                    } else if viewModel.galleries.isEmpty, selectedFilter == nil {
                        performSearch()
                    }
                }
            }
    }

    private func syncGalleryLiveChipsFromSelectedFilter() {
        guard let f = selectedFilter else {
            clearGalleryLiveChipsOnly()
            return
        }
        if let meta = f.stashyCatalogPresetMetadata {
            if CatalogLiveChipFilterSupport.gallerySavedFilterSupportsLiveEditor(
                meta.baseSavedFilterId.flatMap { viewModel.savedFilters[$0] }
            ) {
                mapGalleryLiveFragmentToChips(meta.liveFragment)
            } else {
                clearGalleryLiveChipsOnly()
            }
            return
        }
        if CatalogLiveChipFilterSupport.gallerySavedFilterSupportsLiveEditor(f), let raw = f.filterDict {
            mapGalleryLiveFragmentToChips(raw)
        } else {
            clearGalleryLiveChipsOnly()
        }
    }

    private var defaultFilterId: String? {
        if let host { return host.defaultFilterId() }
        return TabManager.shared.getDefaultFilterId(for: .galleries)
    }

    /// Applies Settings → Default Filters for Galleries. Returns `true` if selection changed.
    @discardableResult
    private func applyGalleriesDefaultFilterFromSettingsIfNeeded(force: Bool) -> Bool {
        if !force, didApplyDefaultFilter || selectedFilter != nil { return false }

        if let defaultId = defaultFilterId,
           let filter = viewModel.savedFilters[defaultId] {
            let already =
                selectedFilter?.id == filter.id
                && catalogPresetRowSelection == ListLivePresetTag.serverRow(filter.id)
            selectedFilter = filter
            catalogPresetRowSelection = ListLivePresetTag.serverRow(filter.id)
            syncGalleryLiveChipsFromSelectedFilter()
            didApplyDefaultFilter = true
            return force || !already
        }

        if force {
            let hadSelection = selectedFilter != nil || !catalogPresetRowSelection.isEmpty
            selectedFilter = nil
            catalogPresetRowSelection = ""
            clearGalleryLiveChipsOnly()
            return hadSelection
        }
        return false
    }

    private func handleGalleriesAppear() {
        var forceRefresh = false
        if let injectedSortStr = coordinator.activeSortOption,
           let injectedSort = StashDBViewModel.GallerySortOption(rawValue: injectedSortStr) {
            selectedSortOption = injectedSort
            viewModel.currentGallerySortOption = injectedSort
            coordinator.activeSortOption = nil
            forceRefresh = true
        } else {
            let defaultSortStr = TabManager.shared.getSortOption(for: .galleries) ?? "dateDesc"
            if let defaultSort = StashDBViewModel.GallerySortOption(rawValue: defaultSortStr) {
                selectedSortOption = defaultSort
                viewModel.currentGallerySortOption = defaultSort
            }
        }

        // A custom Home row hands over its saved filter (`HomeRowView.openCustomFilterList`).
        if host == nil, let injectedFilter = coordinator.activeFilter, injectedFilter.mode == .galleries {
            coordinator.activeFilter = nil
            didApplyDefaultFilter = true
            catalogPresetRowSelection = ListLivePresetTag.serverRow(injectedFilter.id)
            applyServerGallerySavedFilter(injectedFilter)
            viewModel.fetchSavedFilters()
            return
        }
        if !coordinator.activeSearchText.isEmpty {
            searchText = coordinator.activeSearchText
            isSearchVisible = true
            coordinator.activeSearchText = ""
            performSearch()
            viewModel.fetchSavedFilters()
            return
        }

        let appliedDefault = applyGalleriesDefaultFilterFromSettingsIfNeeded(force: false)
        let defaultPending = defaultFilterId != nil && viewModel.savedFilters.isEmpty
        if !defaultPending, (forceRefresh || appliedDefault || viewModel.galleries.isEmpty) {
            performSearch()
        }
        viewModel.fetchSavedFilters()
    }

    private func handleGalleriesDefaultFilterChanged(_ notification: Notification) {
        guard let tabId = notification.userInfo?["tab"] as? String,
              tabId == host?.defaultFilterChangeKey ?? AppTab.galleries.rawValue else { return }
        _ = applyGalleriesDefaultFilterFromSettingsIfNeeded(force: true)
        performSearch()
    }

    private func handleGalleriesDefaultSortChanged(_ notification: Notification) {
        guard let tabId = notification.userInfo?["tab"] as? String, tabId == AppTab.galleries.rawValue else { return }
        let newSort = StashDBViewModel.GallerySortOption(rawValue: TabManager.shared.getPersistentSortOption(for: .galleries) ?? "") ?? .dateDesc
        changeSortOption(to: newSort)
    }

    private func handleGalleriesSavedFiltersChanged(_ newValue: [String: StashDBViewModel.SavedFilter]) {
        _ = newValue
        if applyGalleriesDefaultFilterFromSettingsIfNeeded(force: false) {
            performSearch()
        } else if !viewModel.isLoadingSavedFilters, viewModel.galleries.isEmpty, selectedFilter == nil {
            performSearch()
        }
    }

    @ViewBuilder
    private func galleriesFilterSortSheet() -> some View {
        GalleriesCatalogFilterSortSheet(
            serverFilters: sortedServerGalleryFilters,
            localPresets: localCatalogPresets,
            selectedPresetRowId: $catalogPresetRowSelection,
            criteriaDocument: criteriaDocument,
            sortOption: selectedSortOption,
            onSortChange: { changeSortOption(to: $0) },
            onApply: { applyLiveFilter() },
            onReset: { resetAllCatalogFilters() },
            onRequestSave: { saveGalleryCatalogPresetOverwrite() },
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
            onRequestDelete: { showDeleteCatalogPresetAlert = true }
        )
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.appBackground)
        .onAppear {
            ListLivePresetTag.migrateLegacySelection(&catalogPresetRowSelection)
            refreshGalleryLocalPresets()
            applyCatalogPresetSelectionFromSheetIfNeeded()
        }
    }
}

struct GalleriesView: View {
    @StateObject private var ownedViewModel = StashDBViewModel()
    let catalogBrowserViewModel: StashDBViewModel?
    let initialSort: StashDBViewModel.GallerySortOption?
    var hideTitle: Bool = false
    let filterMemory: CatalogListFilterMemory<CatalogListFilterSnapshot<StashDBViewModel.GallerySortOption>>?
    let host: GalleryListHost?

    init(
        initialSort: StashDBViewModel.GallerySortOption? = nil,
        hideTitle: Bool = false,
        catalogBrowserViewModel: StashDBViewModel? = nil,
        filterMemory: CatalogListFilterMemory<CatalogListFilterSnapshot<StashDBViewModel.GallerySortOption>>? = nil,
        host: GalleryListHost? = nil
    ) {
        self.catalogBrowserViewModel = catalogBrowserViewModel
        self.initialSort = initialSort
        self.hideTitle = hideTitle
        self.filterMemory = filterMemory
        self.host = host
    }

    var body: some View {
        var content = GalleriesViewContent(
                viewModel: catalogBrowserViewModel ?? ownedViewModel,
                initialSort: initialSort,
                hideTitle: hideTitle,
                filterMemory: filterMemory,
                host: host
            )
        return content
    }
}

struct GalleryCardView: View {
    let gallery: Gallery
    var aspectRatio: CGFloat = 1
    /// 125 pt cards (Home rows, Search): the title in the Home cards' 12 pt bold.
    var compactTitle: Bool = false
    @ObservedObject var appearanceManager = AppearanceManager.shared
    
    var body: some View {
        Color.clear
            .aspectRatio(aspectRatio, contentMode: .fit)
            .overlay(
                GeometryReader { geometry in
                    ZStack(alignment: .bottomLeading) {
                        // Image (fills the card bounds)
                        ZStack {
                            Color.gray.opacity(0.2)

                            if let url = gallery.coverURL {
                                CustomAsyncImage(url: url) { loader in
                                    if loader.isLoading {
                                        ProgressView()
                                    } else if let image = loader.image {
                                        image
                                            .resizable()
                                            .scaledToFill()
                                    } else {
                                        Image(systemName: "photo.on.rectangle")
                                            .font(.system(size: 40))
                                            .foregroundColor(.secondary)
                                    }
                                }
                            } else {
                                Image(systemName: "photo.on.rectangle")
                                    .font(.system(size: 40))
                                    .foregroundColor(.secondary)
                            }
                        }
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                        
                        // Gradient Overlay
                        LinearGradient(
                            gradient: Gradient(colors: [.clear, .black.opacity(0.8)]),
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: geometry.size.height * 0.4)
                        
                        // Badges Overlay Layer — fixed fonts like SceneCardView / ImageThumbnailCard
                        VStack {
                            HStack(alignment: .top) {
                                // Studio Badge (Top Left)
                                if let studio = gallery.studio {
                                    Text(studio.name)
                                        .font(.caption)
                                        .fontWeight(.medium)
                                        .lineLimit(1)
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .stashyGlass(shape: Capsule())
                                }
                                
                                Spacer()
                                
                                if let count = gallery.imageCount, count > 0 {
                                    HStack(spacing: 4) {
                                        Image(systemName: "photo.stack")
                                            .font(.caption)
                                            .fontWeight(.medium)
                                        Text("\(count)")
                                            .font(.caption)
                                            .fontWeight(.medium)
                                            .monospacedDigit()
                                    }
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .stashyGlass(shape: Capsule())
                                    // The count never wraps; on a narrow card the studio pill shortens.
                                    .fixedSize()
                                    .layoutPriority(1)
                                }
                            }
                            .padding(8)
                            
                            Spacer()
                            
                            HStack(alignment: .bottom) {
                                Text(gallery.displayName)
                                    .font(compactTitle ? .system(size: 12, weight: .bold) : .headline.weight(.medium))
                                    .dynamicTypeSize(...(compactTitle ? DynamicTypeSize.xxLarge : DynamicTypeSize.accessibility5))
                                    .foregroundColor(.white)
                                    .lineLimit(2)
                                    .shadow(color: .black.opacity(compactTitle ? 0.8 : 0), radius: 2, x: 0, y: 1)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(compactTitle ? 8 : 12)
                        }
                    }
                }
            )
            .background(Color.secondaryAppBackground)
            .clipShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.card))
            .contentShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.card)) // Ensure hit testing works on entire card
            .cardShadow()
            .id(aspectRatio)
    }
}

// MARK: - Gallery Item View (Feeds-style per-item view)

struct GalleryItemView: View {
    /// Shape of the space this item has, not of the screen or device.
    @State private var isTallerThanWide = true
    @State private var mediaSizeBox = LiveSizeBox()
    let image: StashImage
    @Binding var isMuted: Bool
    @ObservedObject var viewModel: StashDBViewModel
    @Binding var images: [StashImage]
    @Environment(\.verticalSizeClass) var verticalSizeClass
    @Binding var showUI: Bool
    @Binding var isZoomed: Bool
    /// Live binding (like Feeds `currentVisibleSceneId`) so the time-observer sees the active page.
    @Binding var currentVisibleId: String?
    let fallbackActiveId: String
    @Binding var isPlaying: Bool
    let scrubberState: ScrubberState
    var onInteraction: () -> Void
    /// Continuous play: advance to next fullscreen item (own setting, not Feeds).
    var onAdvanceToNext: () -> Void = {}

    @AppStorage(ImageScalingMode.key) private var scalingRaw = ""
    @AppStorage("images_fullscreen_continuous") private var continuousPlay = false
    @AppStorage("images_fullscreen_continuous_duration") private var continuousDurationSeconds = 3

    // Playback State — one engine per page, reused across item changes.
    @State private var engine: AetherSceneEngine?
    @State private var animationAdvanceTimer: Timer?
    @State private var isFastForwarding = false
    @State private var rateBeforeFastForward: Float = 1

    private var isActiveItem: Bool {
        image.id == (currentVisibleId ?? fallbackActiveId)
    }

    private var isAnimatedImage: Bool {
        let ext = image.fileExtension?.uppercased()
        return ext == "GIF" || ext == "WEBP"
    }

    private var isPortrait: Bool {
        if let file = image.visual_files?.first {
            return (file.height ?? 0) > (file.width ?? 0)
        }
        return false
    }

    private var videoAspectRatio: CGFloat? {
        guard let file = image.visual_files?.first, let w = file.width, let h = file.height, w > 0, h > 0 else { return nil }
        return CGFloat(w) / CGFloat(h)
    }

    /// By the Image Scaling setting; Automatic fills only when the content's orientation matches the space.
    private var shouldFill: Bool {
        ImageScalingMode.resolve(scalingRaw).fills(mediaIsPortrait: isPortrait, spaceIsPortrait: isTallerThanWide)
    }

    private var immersiveBottomInset: CGFloat {
        guard shouldFill, showUI else { return 0 }
        return ReelsImmersiveChromeLayout.videoBottomInset()
    }

    @ViewBuilder
    private var mediaLayer: some View {
        let bottomInset = immersiveBottomInset
        Group {
            if image.isAnimated {
                ZoomableScrollView(isZoomed: $isZoomed, onTap: { _ in
                    withAnimation(.easeInOut(duration: 0.4)) { showUI.toggle() }
                    if showUI { onInteraction() }
                }) {
                    GeometryReader { _ in
                        CustomAsyncImage(url: image.imageURL) { loader in
                            if let data = loader.imageData, isAnimatedData(data) {
                                AnimatedImageView(data: data, fillMode: shouldFill, bottomInset: bottomInset)
                            } else if let img = loader.image {
                                img
                                    .resizable()
                                    .aspectRatio(contentMode: shouldFill ? .fill : .fit)
                                    .padding(.bottom, bottomInset)
                                    .clipped()
                            } else if loader.isLoading {
                                InlineSpinner(tint: .white)
                            } else {
                                Image(systemName: "exclamationmark.triangle").foregroundColor(.white)
                            }
                        }
                    }
                }
            } else if image.isVideo {
                ZoomableScrollView(isZoomed: $isZoomed, onTap: { _ in
                    withAnimation(.easeInOut(duration: 0.4)) { showUI.toggle() }
                    if showUI { onInteraction() }
                }, onLongPress: { pressing in
                    setFastForwarding(pressing)
                }, onDoubleTap: { location in
                    handleDoubleTapSkip(at: location)
                }) {
                    if let engine {
                        AetherVideoSurface(
                            engine: engine,
                            videoGravity: shouldFill ? .resizeAspectFill : .resizeAspect,
                            bottomContentInset: bottomInset
                        )
                        // Fitted: the (black) surface ends where the picture does, so the
                        // Background setting shows around it.
                        .fittedToAspectRatio(shouldFill ? nil : videoAspectRatio)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        if let url = image.thumbnailURL {
                            CustomAsyncImage(url: url) { loader in
                                if let img = loader.image {
                                    img
                                        .resizable()
                                        .aspectRatio(contentMode: shouldFill ? .fill : .fit)
                                        .padding(.bottom, bottomInset)
                                        .clipped()
                                } else {
                                    InlineSpinner(tint: .white)
                                }
                            }
                        }
                    }
                }
            } else {
                // Static image
                ZoomableScrollView(isZoomed: $isZoomed, onTap: { _ in
                    withAnimation(.easeInOut(duration: 0.4)) { showUI.toggle() }
                    if showUI { onInteraction() }
                }) {
                    if let url = image.imageURL {
                        CustomAsyncImage(url: url) { loader in
                            if let img = loader.image {
                                img
                                    .resizable()
                                    .aspectRatio(contentMode: shouldFill ? .fill : .fit)
                                    .padding(.bottom, bottomInset)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .clipped()
                            } else if loader.isLoading {
                                ProgressView()
                                    .tint(.white)
                            } else {
                                VStack(spacing: 12) {
                                    Image(systemName: "exclamationmark.triangle")
                                        .font(.largeTitle)
                                        .foregroundColor(.white)
                                    Text(tr("error_load_image"))
                                        .foregroundColor(.white)
                                }
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
    }


    /// Double tap on the outer thirds skips by the Settings › Playback interval; the middle
    /// third keeps zooming.
    private func handleDoubleTapSkip(at location: CGPoint) -> Bool {
        guard image.isVideo, !isAnimatedImage, let engine else { return false }
        let width = mediaSizeBox.size.width
        let third = width / 3
        let delta: Double
        if location.x < third {
            delta = -TabManager.shared.playerSkipSeconds
        } else if location.x > width - third {
            delta = TabManager.shared.playerSkipSeconds
        } else {
            return false
        }
        HapticManager.light()
        let duration = engine.duration
        let raw = engine.currentTime + delta
        let target = duration > 0 ? min(max(0, raw), duration) : max(0, raw)
        Task { await engine.seek(to: target) }
        onInteraction()
        return true
    }

    /// Same press-and-hold 2× as Feeds: only for videos, previous rate restored on release.
    private func setFastForwarding(_ active: Bool) {
        guard image.isVideo, !isAnimatedImage, let engine, active != isFastForwarding else { return }
        if active {
            guard isPlaying else { return }
            HapticManager.selection()
            rateBeforeFastForward = engine.rate
            engine.rate = 2
        } else {
            engine.rate = rateBeforeFastForward
        }
        withAnimation(.easeInOut(duration: 0.15)) { isFastForwarding = active }
        onInteraction()
    }

    @ViewBuilder
    private var fastForwardOverlay: some View {
        if isFastForwarding {
            VStack {
                Image(systemName: "chevron.right.2")
                    .font(.system(size: 32, weight: .black))
                    .foregroundColor(.white)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 14)
                    .stashyGlass(shape: Capsule())
                    .padding(.top, 130)
                Spacer()
            }
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    var body: some View {
        ZStack {
            mediaLayer
                .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                    mediaSizeBox.size = size
                    let tall = size.height > size.width
                    if tall != isTallerThanWide { isTallerThanWide = tall }
                }

            fastForwardOverlay

            // Center Play Icon (only for videos, not animations)
            if !isAnimatedImage && image.isVideo && !isPlaying && showUI {
                CenterPlayButton {
                    isPlaying = true
                    engine?.play()
                    onInteraction()
                }
            }
        }
        .background(ImageBackdrop(url: image.thumbnailURL))
        .onAppear {
            if image.isVideo {
                setupPlayer()
            }
            applyActivePlaybackState()
        }
        .onChange(of: image.isVideo) { _, isVideo in
            if isVideo { setupPlayer() }
            applyActivePlaybackState()
        }
        .onDisappear {
            cancelAnimationAdvanceTimer()
            teardownPlayer()
        }
        .unmutesOnHardwareVolume($isMuted)
        .onChange(of: isMuted) { _, newValue in
            // Persisting happens in the mute button, not here — this also fires for programmatic
            // writes, which is how the stored choice reaches the engine.
            // The engine claims / releases the audio session itself (AudioSessionCoordinator).
            engine?.isMuted = newValue
        }
        .onChange(of: currentVisibleId) { _, _ in
            applyActivePlaybackState()
        }
        .onChange(of: isPlaying) { _, playing in
            guard isActiveItem else { return }
            if playing {
                engine?.play()
                // Continuous play on a still: pause/play drives the advance timer.
                if !image.isVideo { startStillAdvanceTimer() }
            } else {
                engine?.pause()
                cancelAnimationAdvanceTimer()
            }
        }
        // Only the engine: the play intent stays, so the page autoplays again when it returns.
        // Flipping `isPlaying` here left autoplay off after a trip to Feeds.
        .onReceive(NotificationCenter.default.publisher(for: .stashyPauseBackgroundPlayers)) { _ in
            engine?.pause()
        }
        .onChange(of: continuousPlay) { _, enabled in
            // Looping is the engine's job unless continuous play takes over at the end.
            engine?.loopsAtEnd = !enabled
            guard isActiveItem, !image.isVideo else { return }
            if enabled {
                startStillAdvanceTimer()
            } else {
                cancelAnimationAdvanceTimer()
            }
        }
        .onChange(of: continuousDurationSeconds) { _, _ in
            guard isActiveItem, !image.isVideo, continuousPlay else { return }
            startStillAdvanceTimer()
        }
        .onReceive(scrubberState.$seekTarget) { target in
            guard let t = target, isActiveItem, engine != nil else { return }
            seek(to: t)
            DispatchQueue.main.async {
                if scrubberState.seekTarget != nil {
                    scrubberState.seekTarget = nil
                }
            }
        }
        .onReceive(scrubberState.$seeking) { seeking in
            guard isActiveItem else { return }
            if seeking {
                engine?.pause()
            } else if isPlaying {
                engine?.play()
                onInteraction()
            }
        }
    }

    // MARK: - Player Setup (matches ReelItemView.initPlayer)

    private func applyActivePlaybackState() {
        guard isActiveItem else {
            engine?.pause()
            cancelAnimationAdvanceTimer()
            return
        }
        if image.isVideo {
            // A row can become active without a fresh `onAppear` — e.g. when the image above it
            // is deleted and this one slides into the active slot. Without this the engine stays
            // nil and `mediaLayer` falls back to the still thumbnail.
            if engine == nil { setupPlayer() }
            // Seed duration from metadata so the bar isn't stuck at 0/1 before the first tick.
            if let metaDuration = image.visual_files?.first?.duration, metaDuration > 0 {
                scrubberState.duration = metaDuration
            }
            if isPlaying { engine?.play() }
            else { engine?.pause() }
        } else {
            scrubberState.time = 0
            scrubberState.duration = 1
            scrubberState.setBuffered(0)
            scrubberState.seeking = false
            scrubberState.seekTarget = nil
            if continuousPlay {
                startStillAdvanceTimer()
            } else {
                cancelAnimationAdvanceTimer()
            }
        }
    }

    private func handlePlaybackEnded() {
        guard image.id == (currentVisibleId ?? fallbackActiveId) else { return }
        if continuousPlay {
            onAdvanceToNext()
            return
        }
        if let engine {
            Task { @MainActor in
                await engine.seek(to: 0)
                engine.play()
            }
        }
        isPlaying = true
    }

    /// Continuous: stills use the Dauer setting; animated GIFs/WebP use file duration (fallback: Dauer).
    private func startStillAdvanceTimer() {
        guard continuousPlay, !image.isVideo, isActiveItem, isPlaying else { return }
        cancelAnimationAdvanceTimer()
        let fallback = TimeInterval(max(1, continuousDurationSeconds))
        let duration: TimeInterval
        if isAnimatedImage {
            let meta = image.visual_files?.first?.duration ?? 0
            duration = meta > 0 ? meta : fallback
        } else {
            duration = fallback
        }
        animationAdvanceTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { _ in
            handlePlaybackEnded()
        }
    }

    private func cancelAnimationAdvanceTimer() {
        animationAdvanceTimer?.invalidate()
        animationAdvanceTimer = nil
    }

    /// Loads `streamURL` into this page's engine, building it on first use. A later page
    /// reuses the same engine — `prepareForItemReplacement` keeps the route alive across
    /// the swap instead of tearing it down and back up.
    private func initPlayer(with streamURL: URL) {
        let itemId = image.id
        let autoplay = isActiveItem && isPlaying

        if let existing = engine {
            existing.isMuted = isMuted
            bindEngineCallbacks(on: existing, itemId: itemId)
            existing.prepareForItemReplacement()
            Task { @MainActor in
                await existing.load(url: streamURL, startAt: nil, autoplay: autoplay)
                playIfStillActive(existing, itemId: itemId)
            }
            return
        }

        guard let created = try? AetherSceneEngine() else {
            AppLog.error("GalleryItemView: playback engine could not be created")
            return
        }

        created.isMuted = isMuted
        created.audioSessionPolicy = .playback
        created.setVideoGravity(shouldFill ? .resizeAspectFill : .resizeAspect)
        bindEngineCallbacks(on: created, itemId: itemId)
        engine = created

        if let metaDuration = image.visual_files?.first?.duration, metaDuration > 0, isActiveItem {
            scrubberState.duration = metaDuration
        }

        Task { @MainActor in
            await created.load(url: streamURL, startAt: nil, autoplay: autoplay)
            playIfStillActive(created, itemId: itemId)
        }
    }

    /// `autoplay` is fixed when the load starts. A page preloaded while its neighbour was on
    /// screen loads paused, and a `play()` sent while that load was still running is dropped —
    /// so the page became active but sat still until the user swiped away and back. Once the
    /// load is done, the live state decides.
    private func playIfStillActive(_ engine: AetherSceneEngine, itemId: String) {
        guard self.engine === engine,
              itemId == (currentVisibleId ?? fallbackActiveId),
              isPlaying else { return }
        engine.play()
    }

    /// Time into the scrubber, end-of-item into the continuous-play handler. Both check the
    /// live visible id so a background page never writes the active page's state.
    private func bindEngineCallbacks(on engine: AetherSceneEngine, itemId: String) {
        // Loop in the engine unless continuous play wants the end event.
        engine.loopsAtEnd = !continuousPlay
        let scrubber = scrubberState
        engine.onBufferedTime = { buffered in
            guard itemId == (self.currentVisibleId ?? self.fallbackActiveId) else { return }
            scrubber.setBuffered(buffered)
        }
        engine.onTime = { [weak engine] time, duration in
            guard itemId == (self.currentVisibleId ?? self.fallbackActiveId) else { return }
            if let engine { scrubber.setBuffered(engine.bufferedTime) }
            if !scrubber.seeking {
                scrubber.time = time
            }
            if duration > 0, !duration.isNaN {
                scrubber.duration = duration
            }
        }
        engine.onReachedEnd = {
            guard itemId == (self.currentVisibleId ?? self.fallbackActiveId) else { return }
            self.handlePlaybackEnded()
        }
    }

    private func setupPlayer() {
        guard let url = image.imageURL else { return }
        initPlayer(with: url)
    }

    /// `@State` release is not deterministic — the engine has to be stopped by hand.
    private func teardownPlayer() {
        guard let engine else { return }
        engine.onTime = nil
        engine.onBufferedTime = nil
        engine.onReachedEnd = nil
        engine.stop()
        self.engine = nil
    }

    private func seek(to time: Double) {
        guard let engine else { return }
        Task { @MainActor in
            await engine.seek(to: time)
            if self.isActiveItem, self.isPlaying { engine.play() }
        }
        if isActiveItem {
            scrubberState.time = time
        }
    }
}
// MARK: - Full Screen Image View (Feeds-style vertical paging)

extension View {
    /// A part of the fullscreen chrome that a tap hides: it keeps its place, so what stays does not move.
    func fullScreenChromeHidden(_ hidden: Bool) -> some View {
        opacity(hidden ? 0 : 1).allowsHitTesting(!hidden)
    }

    /// Fits the view to `ratio` (width / height); nil gives it the whole space. A layout, not
    /// an `if`: the view keeps its identity when the ratio comes or goes. A branch rebuilt the
    /// video surface the moment its first frame reported the picture's size.
    func fittedToAspectRatio(_ ratio: CGFloat?) -> some View {
        AspectFitLayout(ratio: ratio) { self }
    }
}

private struct AspectFitLayout: Layout {
    var ratio: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        fitted(in: proposal.replacingUnspecifiedDimensions())
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(
            at: CGPoint(x: bounds.midX, y: bounds.midY),
            anchor: .center,
            proposal: ProposedViewSize(fitted(in: bounds.size))
        )
    }

    private func fitted(in size: CGSize) -> CGSize {
        guard let ratio, ratio > 0, size.width > 0, size.height > 0 else { return size }
        let width = min(size.width, size.height * ratio)
        return CGSize(width: width, height: width / ratio)
    }
}

struct FullScreenImageView: View {
    @Binding var images: [StashImage]
    let selectedImageId: String
    var onLoadMore: (() -> Void)?
    @ObservedObject var appearanceManager = AppearanceManager.shared
    @ObservedObject private var downloadManager = DownloadManager.shared
    @StateObject private var viewModel = StashDBViewModel()
    @Environment(\.stashyDismiss) var dismiss
    @State private var isMediaZoomed = false
    @State private var showingDeleteConfirmation = false
    /// Settings › Design › Editing › Show Delete Button.
    @DeleteActionsShown private var showsDeleteActions
    @State private var isMuted: Bool = ScenePlayerMute.initialValue()
    @State private var currentVisibleId: String?
    @State private var showUI = true
    @State private var shareItems: [Any] = []
    @State private var showingShare = false
    @State private var showingSetPerformerImagePicker = false
    @State private var showingSetGalleryCoverPicker = false
    @State private var galleryCoverTargets: [ImageGallery] = []
    @State private var tagEditorImage: StashImage?
    /// Play state to hand back when the tag editor closes.
    @State private var wasPlayingBeforeTagEditor = false
    /// Image the "+" behind the performer names opens the performer editor for.
    @State private var performerEditorImage: StashImage?
    @State private var wasPlayingBeforePerformerEditor = false
    @State private var performerImageTargetPerformers: [GalleryPerformer] = []
    @State private var currentItemIsPlaying = true
    /// Same setting the item views read; here it decides whether pause applies to stills.
    @AppStorage("images_fullscreen_continuous") private var continuousPlay = false
    /// O Count and rating stay when a tap hides the rest of the chrome.
    @AppStorage("images_fullscreen_keep_rating") private var keepsRatingVisible = false
    @State private var scrubberState = ScrubberState()
    @ObservedObject private var timeBarAccessory = FeedsScrubberAccessory.images
    /// Triggers UIKit pop when `dismiss()` is a no-op under `safeAreaInset` chrome.
    @State private var navigationBackTrigger: UUID?

    init(images: Binding<[StashImage]>, selectedImageId: String, onLoadMore: (() -> Void)? = nil) {
        self._images = images
        self.selectedImageId = selectedImageId
        self.onLoadMore = onLoadMore
        self._isMuted = State(initialValue: ScenePlayerMute.initialValue())
        self._currentVisibleId = State(initialValue: selectedImageId)
    }

    private var activeImageId: String { currentVisibleId ?? selectedImageId }

    private var currentImage: StashImage? {
        images.first(where: { $0.id == activeImageId })
    }

    private var chromePillHeight: CGFloat { StashyExpandingDock.activeHeight }

    private func goBack() {
        navigationBackTrigger = UUID()
    }

    private func advanceFullscreenToNext(from id: String) {
        guard let idx = images.firstIndex(where: { $0.id == id }),
              idx + 1 < images.count else { return }
        let nextId = images[idx + 1].id
        withAnimation(.easeInOut(duration: 0.25)) {
            currentVisibleId = nextId
        }
        if idx + 2 >= images.count {
            onLoadMore?()
        }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ZStack {
                Color.black.ignoresSafeArea()

                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(images.enumerated()), id: \.element.id) { index, image in
                            GalleryItemView(
                                image: image,
                                isMuted: $isMuted,
                                viewModel: viewModel,
                                images: $images,
                                showUI: $showUI,
                                isZoomed: $isMediaZoomed,
                                currentVisibleId: $currentVisibleId,
                                fallbackActiveId: selectedImageId,
                                isPlaying: $currentItemIsPlaying,
                                scrubberState: scrubberState,
                                onInteraction: { },
                                onAdvanceToNext: {
                                    advanceFullscreenToNext(from: image.id)
                                }
                            )
                            .scrollDisabled(isMediaZoomed)
                            .containerRelativeFrame([.horizontal, .vertical])
                            .id(image.id)
                            .onAppear {
                                if image.id == images.last?.id {
                                    onLoadMore?()
                                }
                            }
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollDisabled(isMediaZoomed)
                .scrollTargetBehavior(.paging)
                .scrollPosition(id: $currentVisibleId)
                .scrollContentBackground(.hidden)
                .background(Color.black)
                .ignoresSafeArea()
            }
            .background(Color.black.ignoresSafeArea())
            .ignoresSafeArea()
            .navigationBarHidden(true)
            .navigationBarBackButtonHidden(true)
            .toolbar(.hidden, for: .navigationBar)
            .enableSwipeBackWhenNavBarHidden()
            .background {
                StashyNavigationBackTrigger(trigger: $navigationBackTrigger) {
                    dismiss()
                }
            }
            .miniPlayerAwareTabBar(hidden: !showUI)
            .safeAreaInset(edge: .top, spacing: 0) {
                if showUI, !StashyChromePlacement.prefersBottom {
                    fullScreenImageNavBar
                        .transition(.opacity)
                        // Keep chrome above full-bleed media hit-testing.
                        .zIndex(10)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    if showUI, StashyChromePlacement.prefersBottom {
                        fullScreenImageNavBar
                            .transition(.opacity)
                    }
                    feedsStyleInfoOverlay(currentImage: currentImage)
                    feedsStyleScrubberBar(currentImage: currentImage)
                }
                .allowsHitTesting(showUI || keepsRatingVisible)
                .zIndex(10)
            }
            .animation(.easeInOut(duration: 0.2), value: showUI)
            .onChange(of: activeImageId) { _, _ in
                // A paused continuous run stays paused across swipes; videos otherwise
                // always start playing on a new item.
                if !continuousPlay { currentItemIsPlaying = true }
                scrubberState.time = 0
                scrubberState.duration = 1
                scrubberState.setBuffered(0)
                scrubberState.seeking = false
                scrubberState.seekTarget = nil
            }
            .onDisappear {
                showUI = true
                releaseTimeBarSlot()
            }
            .onAppear { claimTimeBarSlot() }
            // The time bar sits in the tab bar's accessory slot, as in Feeds.
            .onChange(of: timeBarSlotKey, initial: true) { _, key in
                let accessory = FeedsScrubberAccessory.images
                if accessory.showsBar != key.showsBar { accessory.showsBar = key.showsBar }
                if accessory.isUIVisible != key.isUIVisible { accessory.isUIVisible = key.isUIVisible }
                if accessory.isPlaying != key.isPlaying { accessory.isPlaying = key.isPlaying }
                if accessory.isMuted != key.isMuted { accessory.isMuted = key.isMuted }
            }
            .task(id: selectedImageId) {
                currentVisibleId = selectedImageId
                try? await Task.sleep(for: .milliseconds(80))
                currentVisibleId = selectedImageId
                proxy.scrollTo(selectedImageId, anchor: .top)
            }
            .sheet(isPresented: $showingShare) {
                ShareSheet(items: shareItems)
            }
            .sheet(item: $tagEditorImage) { image in
                AddTagsSheet(target: .image(image), viewModel: viewModel) { updated in
                    if let position = images.firstIndex(where: { $0.id == image.id }) {
                        images[position] = images[position].withTags(updated)
                    }
                }
            }
            .onChange(of: tagEditorImage?.id) { _, newValue in
                // Nobody wants a clip looping with sound behind the tag picker.
                if newValue != nil {
                    wasPlayingBeforeTagEditor = currentItemIsPlaying
                    currentItemIsPlaying = false
                } else if wasPlayingBeforeTagEditor {
                    wasPlayingBeforeTagEditor = false
                    currentItemIsPlaying = true
                }
            }
            .sheet(item: $performerEditorImage) { image in
                AddPerformerToSceneSheet(
                    sceneId: "",
                    currentPerformers: (image.performers ?? []).map { $0.toScenePerformer() },
                    viewModel: viewModel,
                    savePerformerIds: { ids, done in
                        viewModel.updateImagePerformers(imageId: image.id, performerIds: ids, completion: done)
                    }
                ) { updated in
                    applyEditedPerformers(updated.map { $0.toGalleryPerformer() }, toImageId: image.id)
                }
            }
            .onChange(of: performerEditorImage?.id) { _, newValue in
                // Same pause/resume as the tag editor; pausing also stops the auto-advance.
                if newValue != nil {
                    wasPlayingBeforePerformerEditor = currentItemIsPlaying
                    currentItemIsPlaying = false
                } else if wasPlayingBeforePerformerEditor {
                    wasPlayingBeforePerformerEditor = false
                    currentItemIsPlaying = true
                }
            }
            .alert(tr("confirm_set_as_gallery_cover"), isPresented: $showingSetGalleryCoverPicker) {
                // One gallery: a plain confirm. Several: one button per gallery to pick from.
                if galleryCoverTargets.count == 1, let gallery = galleryCoverTargets.first {
                    Button(tr("okay")) { setGalleryCover(gallery: gallery) }
                } else {
                    ForEach(galleryCoverTargets) { gallery in
                        Button(gallery.title?.isEmpty == false ? gallery.title! : tr("untitled_gallery")) { setGalleryCover(gallery: gallery) }
                    }
                }
                Button(tr("action_cancel"), role: .cancel) { }
            } message: {
                if galleryCoverTargets.count == 1 {
                    Text(tr("hint_use_this_image_as_cover"))
                } else {
                    Text(tr("hint_choose_which_gallery_gets_this"))
                }
            }
            .alert(tr("confirm_set_as_performer_image"), isPresented: $showingSetPerformerImagePicker) {
                // One performer: a plain confirm. Several: one button per name to pick from.
                if performerImageTargetPerformers.count == 1, let performer = performerImageTargetPerformers.first {
                    Button(tr("okay")) { setPerformerImage(performer: performer) }
                } else {
                    ForEach(performerImageTargetPerformers) { performer in
                        Button(performer.name) { setPerformerImage(performer: performer) }
                    }
                }
                Button(tr("action_cancel"), role: .cancel) { }
            } message: {
                if performerImageTargetPerformers.count == 1, let performer = performerImageTargetPerformers.first {
                    Text(tr("hint_use_this_image_as_profile", performer.name))
                } else {
                    Text(tr("hint_choose_whose_profile_picture_this"))
                }
            }
            .alert(tr("confirm_really_delete_image"), isPresented: $showingDeleteConfirmation) {
                Button(tr("action_cancel"), role: .cancel) { }
                Button(tr("action_delete"), role: .destructive) {
                    deleteCurrentImage()
                }
            } message: {
                Text(tr("hint_this_image_will_be_permanently"))
            }
        }
    }

    /// "Name - Title" on one line, plain text. Name opens the performer detail.
    @ViewBuilder
    /// Performer und Titel untereinander — wie in Feeds.
    private func fullScreenNameTitleLine(image: StashImage) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            let performers = image.performers ?? []
            let showsAddPerformer = appearanceManager.isEditModeEnabled
            if performers.count == 1, !showsAddPerformer, let performer = performers.first {
                fullScreenPerformerName(performer)
            } else if performers.count > 1 || showsAddPerformer {
                // Like Feeds: all names ("A & B"), scrolling when long; the "+" sits at the end.
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(Array(performers.enumerated()), id: \.element.id) { idx, performer in
                            fullScreenPerformerName(performer)
                            if idx < performers.count - 1 {
                                Text("&")
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundColor(.white.opacity(0.75))
                            }
                        }
                        if showsAddPerformer {
                            AddPerformerPlusButton { openPerformerEditor(for: image) }
                                .padding(.leading, performers.isEmpty ? 0 : 4)
                        }
                    }
                    // Room for the 44 pt hit area without moving the title.
                    .padding(.vertical, AddPerformerPlusButton.hitInset)
                }
                .padding(.vertical, -AddPerformerPlusButton.hitInset)
                .id(image.id)
            }
            fullScreenTitleText(image: image)
        }
    }

    private func fullScreenPerformerName(_ performer: GalleryPerformer) -> some View {
        NavigationLink(destination: PerformerDetailView(performer: performer.toPerformer())) {
            Text(performer.name)
                .font(.system(size: 15, weight: .bold))
                .foregroundColor(.white)
                .lineLimit(1)
        }
        .buttonStyle(.plain)
    }

    /// Refuses images whose list was fetched without performers — saving from there
    /// would drop everyone already on the image.
    private func openPerformerEditor(for image: StashImage) {
        guard image.performers != nil else {
            HapticManager.error()
            ToastManager.shared.show(tr("error_load_performers"), icon: "exclamationmark.triangle.fill", style: .error)
            return
        }
        performerEditorImage = image
    }

    /// The editor already saved (`imageUpdate`); the binding carries it back to the source list,
    /// the notification to every other list holding the image.
    private func applyEditedPerformers(_ performers: [GalleryPerformer], toImageId imageId: String) {
        if let position = images.firstIndex(where: { $0.id == imageId }) {
            var image = images[position]
            image.performers = performers
            images[position] = image
        }
        StashImage.postPerformersUpdated(imageId: imageId, performers: performers)
        HapticManager.success()
        ToastManager.shared.show(tr("performers_updated"))
    }

    @ViewBuilder
    private func fullScreenTitleText(image: StashImage) -> some View {
        if let title = image.title, !title.isEmpty {
            Text(title)
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(.white.opacity(0.85))
                .lineLimit(1)
        } else if let gallery = image.galleries?.first {
            let galleryObj = Gallery(
                id: gallery.id,
                title: gallery.title ?? tr("gallery"),
                date: nil, details: nil, imageCount: nil, organized: nil,
                createdAt: nil, updatedAt: nil, studio: nil, performers: nil, cover: nil
            )
            NavigationLink(destination: ImagesView(gallery: galleryObj)) {
                Text(gallery.title ?? tr("unknown_gallery"))
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(.white.opacity(0.85))
                    .lineLimit(1)
            }
            .buttonStyle(.plain)
        }
    }

    /// O-Counter · Rating pills, leading in the mute/play row (mirrors `ReelsView.reelsRateChrome`).
    @ViewBuilder
    private func fullScreenRateChrome(image: StashImage) -> some View {
        let oCounter = image.o_counter ?? 0
        let rating100 = image.rating100 ?? 0
        let stars = max(0, min(5, Int(round(Double(rating100) / 20.0))))

        HStack(spacing: 8) {
            Button {
                incrementCurrentOCounter()
            } label: {
                VStack(spacing: 2) {
                    Image(systemName: oCounter > 0 ? AppearanceManager.shared.oCounterIconFilled : AppearanceManager.shared.oCounterIcon)
                        .font(.system(size: StashyExpandingDock.iconSize, weight: .semibold))
                        // Same fill as Feeds: white when counted, dimmed white when not — the
                        // tint colour here made the identical pill look like a different control.
                        .foregroundColor(.white.opacity(oCounter > 0 ? 1.0 : StashyExpandingDock.inactiveIconOpacity))
                    Text("\(oCounter)")
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(.white.opacity(StashyExpandingDock.inactiveIconOpacity))
                }
                .modifier(StashyChromePillStyle(height: StashyExpandingDock.stackedButtonSize, width: StashyExpandingDock.stackedButtonSize, hashtagColors: true))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(tr("o_count"))
            .oCounterRemovalMenu(
                count: oCounter,
                onRemoveOne: { changeCurrentOCounter(.decrement) },
                onReset: { changeCurrentOCounter(.reset) }
            )

            Menu {
                Button {
                    updateCurrentRating(0)
                } label: {
                    HStack {
                        Text(tr("action_clear_rating"))
                        if stars == 0 { Image(systemName: "checkmark") }
                    }
                }
                Divider()
                ForEach(1...5, id: \.self) { s in
                    Button {
                        updateCurrentRating(s * 20)
                    } label: {
                        HStack {
                            Text(String(repeating: "★", count: s))
                            if stars == s { Image(systemName: "checkmark") }
                        }
                    }
                }
            } label: {
                VStack(spacing: 2) {
                    Image(systemName: "star.fill")
                        .font(.system(size: StashyExpandingDock.iconSize, weight: .semibold))
                        .foregroundColor(.white.opacity(stars > 0 ? 1.0 : StashyExpandingDock.inactiveIconOpacity))
                    Text("\(stars)")
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(.white.opacity(StashyExpandingDock.inactiveIconOpacity))
                }
                .modifier(StashyChromePillStyle(height: StashyExpandingDock.stackedButtonSize, width: StashyExpandingDock.stackedButtonSize, hashtagColors: true))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(tr("rating"))
        }
        .fixedSize()
    }

    /// Matches `ReelsView.reelsInfoOverlay` 1:1 (thumbnail · name - title · tags · mute/play).
    @ViewBuilder
    private func feedsStyleInfoOverlay(currentImage: StashImage?) -> some View {
        let isVideo = currentImage.map { $0.isVideo && !$0.isAnimated } ?? false
        VStack(alignment: .leading, spacing: 0) {
            if let image = currentImage {
                // Own row above the performer line — mirrors `ReelsView.reelsInfoOverlay`.
                // Avatar · (name - title / tags) on the leading side, the control stack trailing.
                HStack(alignment: .bottom, spacing: 8) {
                    HStack(alignment: .center, spacing: 10) {
                        if let performer = image.performers?.first {
                            NavigationLink(destination: PerformerDetailView(performer: performer.toPerformer())) {
                                feedsPerformerThumbnail(performer)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(performer.name)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            fullScreenNameTitleLine(image: image)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .fullScreenChromeHidden(!showUI)
                    Spacer(minLength: 8)

                    // O-Counter · Rating side by side on the trailing edge, as in Feeds. Videos
                    // play, pause and mute from the time bar; a still or an animation keeps a
                    // play button here only while continuous play can pause the auto-advance.
                    VStack(alignment: .trailing, spacing: 8) {
                        if ServerAccess.current.canEdit {
                            fullScreenRateChrome(image: image)
                                .fullScreenChromeHidden(!showUI && !keepsRatingVisible)
                        }

                        if !isVideo && continuousPlay {
                            ChromePillIconButton(
                                systemImage: currentItemIsPlaying ? "pause.fill" : "play.fill",
                                enabled: true,
                                accessibilityLabel: currentItemIsPlaying ? tr("action_pause") : tr("action_play")
                            ) {
                                currentItemIsPlaying.toggle()
                            }
                            .fullScreenChromeHidden(!showUI)
                        }
                    }
                }
                .padding(.horizontal, StashyExpandingDock.edgePadding)

                // Hashtags on their own full-width row under the title/controls row —
                // the trailing button stack no longer squeezes them.
                let tags = image.tags ?? []
                // Tag Suggestion (stashy+, off by default) and the manual "+"
                // share this row, so it also has to exist for an untagged item.
                let showsTagRow = !tags.isEmpty
                    || appearanceManager.isEditModeEnabled
                    || AITagSuggestionManager.shared.isActive
                Group {
                    if showsTagRow {
                        // "+" stays put at the leading edge; only the tags scroll.
                        HStack(spacing: 6) {
                            if appearanceManager.isEditModeEnabled {
                                Button {
                                    tagEditorImage = image
                                } label: {
                                    // A bare symbol is shorter than a line of
                                    // text, which made this pill smaller than
                                    // the tag chips beside it.
                                    Image(systemName: "plus")
                                        .font(.system(size: 12, weight: .bold))
                                        .frame(height: tagChipGlyphHeight)
                                        .foregroundColor(.white.opacity(0.8))
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 4)
                                        .stashyGlass(shape: Capsule())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(tr("action_add_tags"))
                            }
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(tags) { tag in
                                        Text("#\(tag.name)")
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundColor(.white.opacity(0.8))
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 4)
                                            .stashyGlass(shape: Capsule())
                                            .contextMenu {
                                                if appearanceManager.isEditModeEnabled {
                                                    Button(role: .destructive) {
                                                        removeTag(tag, from: image)
                                                    } label: {
                                                        Label(tr("action_remove_tag"), systemImage: "trash")
                                                    }
                                                }
                                            }
                                    }

                                    AITagSuggestionBar(target: .image(image)) { newTags in
                                        if let position = images.firstIndex(where: { $0.id == image.id }) {
                                            images[position] = images[position].withTags(newTags)
                                        }
                                    }
                                }
                            }
                            // Fresh identity per image: without it SwiftUI reuses the
                            // row and the next picture inherits however far the
                            // previous one was scrolled sideways.
                            .id(image.id)
                        }
                    } else {
                        Color.clear.opacity(0)
                    }
                }
                .frame(height: 24)
                .padding(.top, 8)
                .padding(.horizontal, StashyExpandingDock.edgePadding)
                .fullScreenChromeHidden(!showUI)
            }
        }
        // Mit Tab-Bar-Slot: immer 8 pt bis zu dem, was darunter liegt (volle Zeitleiste bei
        // Videos, sonst die Tab-Bar). Vorher saßen die Tags bei Fotos und neben der eingeklappten
        // Tab-Bar ohne Abstand auf, bei Videos mit 8 pt. Ohne Slot liefert die Scrubbar darunter
        // den Abstand; bei Fotos gibt es keine, also hier — wie das Bar-Padding in `IsolatedScrubberBar`.
        .padding(.bottom, FeedsScrubberAccessory.isAvailable ? 8 : (isVideo ? 0 : 8))
        .colorScheme(.dark)
        .animation(.easeInOut(duration: 0.2), value: showUI)
    }

    private func removeTag(_ tag: Tag, from image: StashImage) {
        let remaining = (image.tags ?? []).filter { $0.id != tag.id }
        Task {
            let success = await AITagSuggestionManager.shared.write(tags: remaining, to: .image(image))
            if success {
                if let position = images.firstIndex(where: { $0.id == image.id }) {
                    images[position] = images[position].withTags(remaining)
                }
                HapticManager.success()
                ToastManager.shared.show(tr("removed_arg", tag.name))
            } else {
                HapticManager.error()
                ToastManager.shared.show(tr("error_remove_tag"), icon: "exclamationmark.triangle.fill", style: .error)
            }
        }
    }

    private struct TimeBarSlotKey: Equatable {
        var showsBar: Bool
        var isUIVisible: Bool
        var isPlaying: Bool
        var isMuted: Bool
    }

    private var timeBarSlotKey: TimeBarSlotKey {
        TimeBarSlotKey(
            showsBar: currentImage.map { $0.isVideo && !$0.isAnimated } ?? false,
            isUIVisible: showUI,
            isPlaying: currentItemIsPlaying,
            isMuted: isMuted
        )
    }

    private func claimTimeBarSlot() {
        let accessory = FeedsScrubberAccessory.images
        accessory.state = scrubberState
        accessory.togglePlay = { currentItemIsPlaying.toggle() }
        accessory.toggleMute = {
            isMuted.toggle()
            ScenePlayerMute.remember(isMuted)
        }
        accessory.ownerTab = FeedsScrubberAccessory.selectedTab
    }

    private func releaseTimeBarSlot() {
        let accessory = FeedsScrubberAccessory.images
        guard accessory.state === scrubberState else { return }
        accessory.ownerTab = nil
        accessory.showsBar = false
    }

    /// Matches `ReelsView.reelsScrubberBar` / `IsolatedScrubberBar`. From iOS 26.1 the bar
    /// lives in the tab bar's accessory slot instead, as in Feeds.
    @ViewBuilder
    private func feedsStyleScrubberBar(currentImage: StashImage?) -> some View {
        // Stills and animations have nothing to scrub — no bar, no placeholder. The info
        // row moves down by the bar's height between photo and video; that beats an
        // empty band under every photo.
        if let image = currentImage, image.isVideo, !image.isAnimated, !FeedsScrubberAccessory.isAvailable {
            IsolatedScrubberBar(
                state: scrubberState,
                isUIVisible: showUI,
                playPause: AetherTimeBarPlayPause(isPlaying: currentItemIsPlaying) { currentItemIsPlaying.toggle() },
                mute: AetherTimeBarMute(isMuted: isMuted) {
                    isMuted.toggle()
                    ScenePlayerMute.remember(isMuted)
                }
            )
        }
    }

    @ViewBuilder
    private func feedsPerformerThumbnail(_ performer: GalleryPerformer, size: CGFloat = StashyExpandingDock.circleSize) -> some View {
        Circle()
            .fill(appearanceManager.tintColor.opacity(0.2))
            .frame(width: size, height: size)
            .overlay {
                if let url = performer.thumbnailURL {
                    CustomAsyncImage(url: url) { loader in
                        if let img = loader.image {
                            img.resizable()
                                .scaledToFill()
                                // Head-and-shoulders shots lose the face to a centred crop.
                                .frame(width: size, height: size, alignment: .top)
                        } else {
                            Image(systemName: "person.fill")
                                .foregroundColor(.white.opacity(0.7))
                        }
                    }
                } else {
                    Image(systemName: "person.fill")
                        .foregroundColor(.white.opacity(0.7))
                }
            }
            .clipShape(Circle())
            .overlay(Circle().stroke(appearanceManager.tintColor, lineWidth: 2))
    }

    @ViewBuilder
    private var fullScreenImageNavBar: some View {
        let image = currentImage
        let performers = image?.performers ?? []

        StashySectionChromeBar {
            HStack(spacing: 8) {
                Button {
                    goBack()
                } label: {
                    HStack(spacing: StashyExpandingDock.iconLabelSpacing) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: StashyExpandingDock.iconSize, weight: .semibold))
                        Text(tr("back"))
                            .font(.subheadline.weight(.semibold))
                    }
                    .fixedSize()
                    .foregroundColor(Color.onAppTint)
                    .modifier(StashyChromePillStyle(height: chromePillHeight, accent: true))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("back"))

                Spacer(minLength: 8)

                Button {
                    shareCurrentImage()
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: StashyExpandingDock.iconSize, weight: .semibold))
                        .foregroundColor(.white.opacity(StashyExpandingDock.inactiveIconOpacity))
                        .modifier(StashyChromePillStyle(height: chromePillHeight, iconOnly: true))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("action_share"))

                if let image = currentImage,
                   ServerAccess.current.canDownload || downloadManager.isGalleryDownloaded(id: "image-" + image.id) {
                    let entryId = "image-" + image.id
                    let isDownloaded = downloadManager.isGalleryDownloaded(id: entryId)
                    let isDownloading = downloadManager.activeDownloads[entryId] != nil
                    Button {
                        downloadManager.downloadImage(image)
                    } label: {
                        Image(systemName: isDownloaded ? "checkmark.circle.fill" : (isDownloading ? "arrow.down.circle" : "arrow.down.doc"))
                            .font(.system(size: StashyExpandingDock.iconSize, weight: .semibold))
                            .foregroundColor(isDownloaded ? appearanceManager.tintColor : .white.opacity(StashyExpandingDock.inactiveIconOpacity))
                            .modifier(StashyChromePillStyle(height: chromePillHeight, iconOnly: true))
                    }
                    .buttonStyle(.plain)
                    .disabled(isDownloaded || isDownloading)
                    .accessibilityLabel(isDownloaded ? tr("downloaded") : (isDownloading ? tr("downloading") : tr("action_download")))
                }

                if !performers.isEmpty, ServerAccess.current.canEdit {
                    Button {
                        performerImageTargetPerformers = performers
                        showingSetPerformerImagePicker = true
                    } label: {
                        Image(systemName: "person.crop.circle.badge.plus")
                            .font(.system(size: StashyExpandingDock.iconSize, weight: .semibold))
                            .foregroundColor(.white.opacity(StashyExpandingDock.inactiveIconOpacity))
                            .modifier(StashyChromePillStyle(height: chromePillHeight, iconOnly: true))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tr("action_set_as_performer_image"))
                }

                // Like the performer picture: this image becomes the cover of its gallery.
                if let galleries = currentImage?.galleries, !galleries.isEmpty, ServerAccess.current.canEdit {
                    Button {
                        galleryCoverTargets = galleries
                        showingSetGalleryCoverPicker = true
                    } label: {
                        Image(systemName: "rectangle.stack.badge.plus")
                            .font(.system(size: StashyExpandingDock.iconSize, weight: .semibold))
                            .foregroundColor(.white.opacity(StashyExpandingDock.inactiveIconOpacity))
                            .modifier(StashyChromePillStyle(height: chromePillHeight, iconOnly: true))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tr("action_set_as_gallery_cover"))
                }

                if showsDeleteActions {
                    Button {
                        showingDeleteConfirmation = true
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: StashyExpandingDock.iconSize, weight: .semibold))
                            .foregroundColor(.white.opacity(StashyExpandingDock.inactiveIconOpacity))
                            .modifier(StashyChromePillStyle(height: chromePillHeight, iconOnly: true))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tr("action_delete"))
                }
            }
            .frame(height: chromePillHeight)
            .padding(.horizontal, StashyExpandingDock.edgePadding)
            .padding(.vertical, 6)
        }
    }

    private func updateCurrentRating(_ newRating: Int) {
        let targetId = currentVisibleId ?? selectedImageId
        guard let index = images.firstIndex(where: { $0.id == targetId }) else { return }
        let imageId = images[index].id
        let original = images[index].rating100
        let ratingValue: Int? = newRating > 0 ? newRating : nil
        images[index] = images[index].withRating(ratingValue)
        viewModel.updateImageRating(imageId: imageId, rating100: ratingValue) { success in
            if !success {
                DispatchQueue.main.async {
                    if let revertIndex = images.firstIndex(where: { $0.id == imageId }) {
                        images[revertIndex] = images[revertIndex].withRating(original)
                    }
                    ToastManager.shared.show(tr("error_save_rating"), icon: "exclamationmark.triangle", style: .error)
                }
            }
        }
    }

    /// Long-press menu: remove the last O or reset them all, optimistic with rollback.
    private func changeCurrentOCounter(_ mutation: StashDBViewModel.OCounterMutation) {
        let targetId = currentVisibleId ?? selectedImageId
        guard let index = images.firstIndex(where: { $0.id == targetId }) else { return }
        let imageId = images[index].id
        let originalCount = images[index].o_counter ?? 0
        images[index] = images[index].withOCounter(mutation == .reset ? 0 : max(0, originalCount - 1))
        viewModel.mutateImageOCounter(imageId: imageId, mutation) { returnedCount in
            guard let idx = images.firstIndex(where: { $0.id == imageId }) else { return }
            if let count = returnedCount {
                images[idx] = images[idx].withOCounter(count)
            } else {
                images[idx] = images[idx].withOCounter(originalCount)
                ToastManager.shared.show(tr("error_update_o_count"), icon: "exclamationmark.triangle", style: .error)
            }
        }
    }

    private func incrementCurrentOCounter() {
        let targetId = currentVisibleId ?? selectedImageId
        guard let index = images.firstIndex(where: { $0.id == targetId }) else { return }
        let imageId = images[index].id
        let originalCount = images[index].o_counter ?? 0
        let newCount = originalCount + 1
        images[index] = images[index].withOCounter(newCount)
        viewModel.incrementImageOCounter(imageId: imageId) { returnedCount in
            DispatchQueue.main.async {
                guard let revertIndex = images.firstIndex(where: { $0.id == imageId }) else { return }
                if let count = returnedCount {
                    images[revertIndex] = images[revertIndex].withOCounter(count)
                } else {
                    images[revertIndex] = images[revertIndex].withOCounter(originalCount)
                    ToastManager.shared.show(tr("error_update_o_count"), icon: "exclamationmark.triangle", style: .error)
                }
            }
        }
    }

    private func shareCurrentImage() {
        let targetId = currentVisibleId ?? selectedImageId
        guard let currentImage = images.first(where: { $0.id == targetId }),
              let imageURL = currentImage.imageURL else { return }
        let url = ServerConfigManager.shared.activeConfig?.activeAddressed(imageURL) ?? imageURL

        Task {
            let sessionConfig = URLSessionConfiguration.default
            sessionConfig.timeoutIntervalForRequest = 60
            let session = URLSession(configuration: sessionConfig)
            var request = URLRequest(url: url)
            for (name, value) in ServerConfigManager.shared.activeConfig?.requestHeaders(for: url) ?? [:] {
                request.setValue(value, forHTTPHeaderField: name)
            }

            guard let (data, response) = try? await session.data(for: request) else { return }

            let mimeType = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") ?? ""
            let isVideo = mimeType.contains("video") || url.absoluteString.lowercased().contains(".mp4")

            await MainActor.run {
                if isVideo {
                    // Videos: temp file URL — iOS offers "Save to Photos" and "Save to Files"
                    let tempURL = FileManager.default.temporaryDirectory
                        .appendingPathComponent(UUID().uuidString)
                        .appendingPathExtension("mp4")
                    guard (try? data.write(to: tempURL)) != nil else { return }
                    shareItems = [tempURL]
                } else {
                    // Images: UIImage — iOS offers "Save Image" to Photos
                    guard let uiImage = UIImage(data: data) else { return }
                    shareItems = [uiImage]
                }
                showingShare = true
            }
        }
    }

    private func deleteCurrentImage() {
        let targetId = currentVisibleId ?? selectedImageId
        guard let currentIndex = images.firstIndex(where: { $0.id == targetId }) else { return }
        let imageToDelete = images[currentIndex]

        // Next image, or the previous one when the last entry goes. Resolved *now*: `deleteImage`
        // posts "ImageDeleted" and the list view prunes its array on that notification, so by the
        // time the completion runs the deleted id and its position are already gone.
        let successorId: String? = {
            if currentIndex + 1 < images.count { return images[currentIndex + 1].id }
            if currentIndex > 0 { return images[currentIndex - 1].id }
            return nil
        }()

        // Move before deleting — `scrollPosition` is bound to `currentVisibleId`, which must never
        // point at an id that has left the array.
        if let successorId {
            currentVisibleId = successorId
        }

        viewModel.deleteImage(imageId: imageToDelete.id) { success in
            DispatchQueue.main.async {
                guard success else {
                    self.currentVisibleId = targetId
                    ToastManager.shared.show(tr("error_delete_image"), icon: "exclamationmark.triangle", style: .error)
                    return
                }
                ToastManager.shared.show(tr("image_deleted"), icon: "trash", style: .success)

                // Usually already pruned via "ImageDeleted"; this covers the bindings that don't
                // observe it (detail grids, StashLine).
                if self.images.contains(where: { $0.id == imageToDelete.id }) {
                    self.images.removeAll(where: { $0.id == imageToDelete.id })
                }

                if successorId == nil {
                    // Nothing left to show.
                    self.goBack()
                } else if currentIndex + 1 >= self.images.count {
                    self.onLoadMore?()
                }
            }
        }
    }

    private func setGalleryCover(gallery: ImageGallery) {
        let targetId = currentVisibleId ?? selectedImageId
        guard let currentImage = images.first(where: { $0.id == targetId }) else { return }
        viewModel.setGalleryCover(galleryId: gallery.id, image: currentImage) { success in
            DispatchQueue.main.async {
                if success {
                    ToastManager.shared.show(tr("gallery_cover_updated"), icon: "rectangle.stack.badge.plus", style: .success)
                } else {
                    ToastManager.shared.show(tr("error_update_gallery_cover"), icon: "exclamationmark.triangle", style: .error)
                }
            }
        }
    }

    private func setPerformerImage(performer: GalleryPerformer) {
        let targetId = currentVisibleId ?? selectedImageId
        guard let currentImage = images.first(where: { $0.id == targetId }) else { return }
        
        let url: URL?
        if let ext = currentImage.fileExtension, ["JPG", "JPEG", "PNG", "WEBP"].contains(ext.uppercased()) {
            url = currentImage.imageURL
        } else {
            url = currentImage.thumbnailURL
        }
        
        guard let imageURL = url?.absoluteString else { return }

        viewModel.setPerformerImage(performerId: performer.id, imageURL: imageURL) { success in
            DispatchQueue.main.async {
                if success {
                    ToastManager.shared.show(tr("performer_image_updated"), icon: "person.crop.circle.badge.checkmark", style: .success)
                    // The performer's own image address with a fresh timestamp. The picked
                    // picture's address plus "?bust=" was handed out before: that address is
                    // already signed, so the second "?" broke its api key, and every portrait
                    // on screen (the gallery page's header) swapped to an image that failed.
                    let base = ServerConfigManager.shared.loadConfig()?.baseURL ?? ""
                    let bustedUrl = "\(base)/performer/\(performer.id)/image?t=\(Int(Date().timeIntervalSince1970 * 1000))"
                    // New revision + invalidate first, then notify: every loader of this
                    // performer refetches past every cache (`PerformerImageRevisions`), lists
                    // take the new path.
                    ImageCache.shared.performerImageChanged(
                        performerId: performer.id,
                        newImagePath: bustedUrl
                    )
                    NotificationCenter.default.post(
                        name: NSNotification.Name("PerformerImageUpdated"),
                        object: nil,
                        userInfo: [
                            "performerId": performer.id,
                            "newImagePath": bustedUrl
                        ]
                    )
                } else {
                    ToastManager.shared.show(tr("error_update_performer_image"), icon: "exclamationmark.triangle", style: .error)
                }
            }
        }
    }
}

#if os(macOS)
/// macOS: shows the system share picker anchored to the sheet's own view, then closes the sheet.
struct ShareSheet: NSViewRepresentable {
    let items: [Any]
    @Environment(\.stashyDismiss) private var dismiss

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        let items = items
        let dismiss = dismiss
        DispatchQueue.main.async {
            NSSharingServicePicker(items: items).show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
            dismiss()
        }
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
#else
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
#endif
#endif
