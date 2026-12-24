#if !os(tvOS)
//
//  ReelsViewBody+Filters.swift
//  stashy
//

import SwiftUI
import AVFoundation
import Combine
import AetherEngine

extension ReelsViewBody {
    /// Re-fetch the active sub-mode with performer/tag overlay and without injecting Settings defaults.
    func syncFeedToCriterionOverlay(rerollRandom: Bool = false) {
        guard hasActiveCriterionOverlay else { return }
        if reelsMode == .pics {
            applyReelsPicsNavigation(performer: selectedPerformer, tags: selectedTags, studio: selectedStudio)
        } else {
            applyFeed(rerollRandom: rerollRandom)
        }
    }

    /// Saved filter used to decide whether live scene chips may merge into the GraphQL query.
    /// Markers mode saves `SCENE_MARKERS` filters; the sheet is otherwise the same one the
    /// scene and preview modes use.
    private var reelsSheetFilterMode: StashDBViewModel.FilterMode {
        reelsMode == .markers ? .sceneMarkers : .scenes
    }
    private var reelsSheetMarkerSort: StashDBViewModel.SceneMarkerSortOption? {
        reelsMode == .markers ? selectedMarkerSortOption : nil
    }

    private var reelsLiveChipTargetFilter: StashDBViewModel.SavedFilter? {
        usesSceneStyleSheet ? selectedSavedFilter(for: reelsMode) : nil
    }

    /// Performer / Studio / Tag → Feeds: the feed must show exactly the handed criteria.
    /// Quick chips and advanced criteria left over from the session would silently narrow it —
    /// the chips were only reset *after* `applyFeed` had already fetched, and the criteria
    /// document was never reset at all. Mirrors `applyReelsPicsNavigation`, which already
    /// enters with Filter = None.
    func reelsClearSessionFiltersForDeepLink() {
        reelsSceneLiveChips.clearChipsOnly()
        reelsMarkerLiveChips.clearChipsOnly()
        reelsPreviewLiveChips.clearChipsOnly()
        reelsCriteriaDocument.clear()
        reelsMarkerCriteriaDocument.clear()
        reelsClipImageFilters.selectedFilter = nil
        reelsClipImageFilters.catalogPresetRowSelection = ""
        reelsClipImageFilters.clearLiveChipsOnly()
        reelsClipImageFilters.criteriaDocument.clear()
        reelsPicsFilters.selectedFilter = nil
        reelsPicsFilters.catalogPresetRowSelection = ""
        reelsPicsFilters.clearLiveChipsOnly()
        reelsPicsFilters.criteriaDocument.clear()
        // Every mode, not just the one we land on: switching modes later restores
        // `sessionFilterId(for:)`, which would otherwise hand the old filter back.
        for mode in [ReelsMode.scenes, .markers, .clips, .previews, .pics] {
            ReelsSessionRAM.setString(nil, forKey: reelsSessionFilterKey(for: mode))
        }
    }

    func reelsClearActiveLiveChipsOnly() {
        var chips = liveChips(for: sheetMode)
        chips.clearChipsOnly()
        setLiveChips(chips, for: sheetMode)
    }

    /// When the saved filter is not chip-safe, still restore studio / tag / group from the fragment or flat dict.
    private func reelsApplyAuxIdsFromLiveFragment(_ frag: [String: Any]) {
        guard usesSceneStyleSheet else { return }
        let f = FilterMapper.sanitize(frag, isMarker: false)
        var chips = liveChips(for: reelsMode)
        chips.studioIds = SceneLiveChipFilterSupport.includesIds(fromCriterion: f["studios"])
        chips.tagIds = SceneLiveChipFilterSupport.includesIds(fromCriterion: f["tags"])
        chips.groupIds = SceneLiveChipFilterSupport.includesIds(fromCriterion: f["groups"])
        setLiveChips(chips, for: reelsMode)
    }

    /// Keeps only the sheet preset row aligned with the active saved filter.
    /// This is safe on sheet open / saved-filter refresh because it does not overwrite live chips.
    func reelsSyncFilterSheetPresetRow(for mode: ReelsMode? = nil) {
        let mode = mode ?? reelsMode
        switch mode {
        case .scenes, .markers, .previews:
            setSheetPresetSelection(selectedSavedFilter(for: mode).map { SceneLivePresetTag.serverRow($0.id) } ?? "", for: mode)
        case .clips:
            reelsSyncClipCatalogPresetPickerSelection()
        case .pics: break
        }
    }

    func reelsSyncClipCatalogPresetPickerSelection() {
        reelsClipImageFilters.applyResolvedCatalogPresetPickerRowIfNeeded(viewModel: viewModel)
    }

    /// Keeps filter-sort sheet preset rows and live chips aligned with `@State` selections (e.g. after defaults or session restore).
    /// - Parameter mode: Pass the target sub-mode when syncing from `handleModeChange` so state matches `newValue` even if `reelsMode` lags one tick.
    func reelsSyncFilterSheetPresetAndLiveChips(for mode: ReelsMode? = nil, savedFilters: [String: StashDBViewModel.SavedFilter]) {
        let mode = mode ?? reelsMode
        reelsSyncFilterSheetPresetRow(for: mode)
        switch mode {
        case .scenes, .markers, .previews:
            var chips = liveChips(for: mode)
            chips.syncLiveChipsToMatchSelectedFilter(selectedSavedFilter(for: mode), savedFilters: savedFilters)
            setLiveChips(chips, for: mode)
        case .clips, .pics: break
        }
        reelsLoadCriteriaDocumentIfEmpty(for: mode, savedFilters: savedFilters)
    }

    /// Default and session filters set `selectedFilter` directly, not through the sheet's
    /// selection path, so the mode's criteria document stayed empty: the sheet showed none of
    /// the filter's tags or studios until the filter was picked by hand. Clips never had the
    /// problem because its controller loads the document on every selection. Only an empty
    /// document is filled, so criteria the user edited in this session survive a re-sync.
    func reelsLoadCriteriaDocumentIfEmpty(for mode: ReelsMode, savedFilters: [String: StashDBViewModel.SavedFilter]) {
        guard mode != .clips, mode != .pics else { return }
        let document = criteriaDocument(for: mode)
        guard let filter = selectedSavedFilter(for: mode) else {
            reelsCriteriaDocumentSourceIds[mode] = nil
            return
        }
        // Reload when the selection changed, or when the document is empty although a filter
        // is selected (a reset or a deep link cleared it after the last mirror).
        guard reelsCriteriaDocumentSourceIds[mode] != filter.id || document.isEmpty else { return }
        // Same rule as the manual pick (`reelsApplyServerSceneSavedFilterForReels`): a filter
        // saved by stashy carries `ui_options.stashy` even when it is a plain server filter
        // (`liveFragment: {}`, no base). Its own criteria are the base then — resolving
        // only `baseSavedFilterId` mirrored nothing for exactly those filters.
        let meta = filter.stashyScenePresetMetadata
        let base = meta?.baseSavedFilterId.flatMap { savedFilters[$0] } ?? filter
        var criteria = base.criteriaObjectFilter()
        for (key, value) in meta?.liveFragment ?? [:] { criteria[key] = value }
        document.load(criteria)
        reelsCriteriaDocumentSourceIds[mode] = filter.id
        AppLog.debug("🎛 Feeds sheet: mirrored filter \(filter.id) (\(filter.name)) mode=\(filter.mode.rawValue) into \(mode) document → raw keys \(document.objectFilter.keys.sorted()) sanitized \(document.sanitizedObjectFilter.keys.sorted()) | filterDict=\(String(describing: filter.filterDict).prefix(300)) | object_filter=\(String(describing: filter.object_filter?.value).prefix(300))")
    }

    /// What a preset stores for the active mode: the criteria document of that mode.
    private func reelsActivePresetLiveFragment() -> [String: Any] {
        activeCriteriaDocument.sanitizedObjectFilter
    }

    func reelsMapLiveFragmentToActiveChips(_ frag: [String: Any]) {
        var chips = liveChips(for: sheetMode)
        chips.mapLiveFragmentToChips(frag)
        setLiveChips(chips, for: sheetMode)
    }

    /// Reels filter sheet: Szenen- und Vorschau-Modus nutzen Szenenfilter; Marker-Modus `SCENE_MARKERS`.
    private var reelsSceneStyleSheetServerFilters: [StashDBViewModel.SavedFilter] {
        viewModel.savedFilters.values
            .filter { $0.mode == reelsSheetFilterMode }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func refetchReelsClipsFromModel(_ vm: StashDBViewModel) {
        let merged = vm.mergeFilterWithCriteria(
            filter: reelsClipImageFilters.selectedFilter,
            performer: selectedPerformer,
            tags: selectedTags,
            studio: selectedStudio,
            mode: .images
        )
        vm.abandonInactiveReelsFeeds(keeping: .clips)
        if let signature = reelsFeedSignature(for: .clips) {
            vm.rememberReelsFeedSignature(signature)
        }
        vm.fetchClips(
            sortBy: reelsClipImageFilters.selectedSortOption,
            filter: merged,
            isInitialLoad: true,
            liveFilter: reelsClipImageFilters.imageLiveFragmentForFetch()
        )
        vm.clearReelsCriterionFrozenSnapshots()
        currentVisibleSceneId = nil
        saveSessionState(for: .clips)
    }

    func reelsRefreshSceneLivePresets() {
        reelsSceneLivePresets = SceneLiveFilterPresetStore.loadPresets()
    }

    func changeReelsSceneSortFromSheet(_ new: StashDBViewModel.SceneSortOption) {
        if new == .random && selectedSortOption == .random {
            rerollRandomSeed(for: sheetMode == .previews ? .previews : .scenes)
        }
        selectedSortOption = new
        guard reelsMode == .scenes || reelsMode == .previews else { return }
        applyFeed(sortRaw: new.rawValue, liveRefresh: true)
    }

    func changeReelsMarkerSortFromSheet(_ new: StashDBViewModel.SceneMarkerSortOption) {
        if new == .random && selectedMarkerSortOption == .random {
            rerollRandomSeed(for: .markers)
        }
        selectedMarkerSortOption = new
        guard reelsMode == .markers else { return }
        applyFeed(sortRaw: new.rawValue, liveRefresh: true)
    }

    /// Applies what the sheet holds. `appliedFilter` is the filter just picked: the `@State`
    /// assignment made a moment earlier is not readable yet inside the same SwiftUI update, so
    /// reading `selectedFilter` here handed the fetch the *previous* filter — the feed stayed
    /// unfiltered and only came right on the next refetch. The picked value is therefore passed
    /// in rather than read back.
    func reelsApplySceneLiveFromSheet(appliedFilter: StashDBViewModel.SavedFilter? = nil, filterWasPicked: Bool = false) {
        guard usesSceneStyleSheet else { return }
        let filter = filterWasPicked ? appliedFilter : selectedSavedFilter(for: reelsMode)
        applyFeed(filter: filter, clearFilter: filter == nil, liveRefresh: true)
    }

    var reelsSceneDeletePresetConfirmationText: String {
        let sel = activeSheetPresetSelection
        if let sid = SceneLivePresetTag.parseServerId(sel),
           let f = viewModel.savedFilters[sid] {
            return tr("hint_remove_arg_from_stash_other", f.name)
        }
        if let ls = SceneLivePresetTag.parseLocalUUIDString(sel),
           let uuid = UUID(uuidString: ls),
           let p = reelsSceneLivePresets.first(where: { $0.id == uuid }) {
            return tr("hint_remove_arg_from_this_device", p.name)
        }
        return tr("hint_remove_this_filter_this_cannot")
    }

    private func reelsHandleScenePresetSelectionChange(_ newId: String) {
        if newId.isEmpty {
            setSelectedSavedFilter(nil, for: sheetMode)
            reelsClearActiveLiveChipsOnly()
            // "None" must also empty the editor — otherwise the criteria of the filter just
            // deselected keep filtering the feed from the document.
            reelsLoadPresetCriteria([:], base: nil)
            reelsApplySceneLiveFromSheet(appliedFilter: nil, filterWasPicked: true)
            return
        }
        if let sid = SceneLivePresetTag.parseServerId(newId), let f = viewModel.savedFilters[sid] {
            reelsApplyServerSceneSavedFilterForReels(f)
            return
        }
        if let ls = SceneLivePresetTag.parseLocalUUIDString(newId),
           let uuid = UUID(uuidString: ls),
           let preset = reelsSceneLivePresets.first(where: { $0.id == uuid }) {
            reelsApplyLiveScenePresetForReels(preset)
            return
        }
        if let uuid = UUID(uuidString: newId),
           let preset = reelsSceneLivePresets.first(where: { $0.id == uuid }) {
            setSheetPresetSelection(SceneLivePresetTag.localRow(uuid), for: sheetMode)
            reelsApplyLiveScenePresetForReels(preset)
        }
    }

    private func reelsApplyLiveScenePresetForReels(_ preset: SceneLiveFilterPreset) {
        let sort = StashDBViewModel.SceneSortOption(rawValue: preset.sortRaw) ?? selectedSortOption
        if sort != selectedSortOption {
            selectedSortOption = sort
        }
        if let fid = preset.baseSavedFilterId, let f = viewModel.savedFilters[fid] {
            setSelectedSavedFilter(f, for: sheetMode)
        } else {
            setSelectedSavedFilter(nil, for: sheetMode)
        }
        if SceneLiveChipFilterSupport.savedFilterSupportsLiveChipEditor(reelsLiveChipTargetFilter) {
            reelsMapLiveFragmentToActiveChips(preset.liveFragment)
        } else {
            reelsClearActiveLiveChipsOnly()
            reelsApplyAuxIdsFromLiveFragment(preset.liveFragment)
        }
        // Preset-Kriterien in das Dokument des aktiven Modus — das ist die einzige Filterfläche.
        let applied = preset.baseSavedFilterId.flatMap { viewModel.savedFilters[$0] }
        reelsLoadPresetCriteria(preset.liveFragment, base: applied)
        reelsApplySceneLiveFromSheet(appliedFilter: applied, filterWasPicked: true)
    }

    /// Spiegelt den gewählten Filter in das Kriterien-Dokument des aktiven Modus: erst die
    /// Kriterien des Server-Filters, darüber das stashy-Fragment des Presets.
    ///
    /// Ohne diese Spiegelung stünde die Sheet leer da, obwohl der Feed gefiltert ist — die
    /// Studios/Tags eines Filters tauchten in ihren Karten nicht auf.
    private func reelsLoadPresetCriteria(_ fragment: [String: Any], base: StashDBViewModel.SavedFilter?) {
        var merged: [String: Any] = base?.criteriaObjectFilter() ?? [:]
        for (key, value) in fragment { merged[key] = value }
        activeCriteriaDocument.load(merged)
        AppLog.debug("🎛 Feeds manual: base \(base?.id ?? "nil") mode=\(base?.mode.rawValue ?? "-") merged keys \(merged.keys.sorted()) docMode=\(activeCriteriaDocument.mode.rawValue) doc raw keys \(activeCriteriaDocument.objectFilter.keys.sorted()) | filterDict=\(String(describing: base?.filterDict).prefix(300)) | object_filter=\(String(describing: base?.object_filter?.value).prefix(300))")
    }

    private func reelsApplyServerSceneSavedFilterForReels(_ f: StashDBViewModel.SavedFilter) {
        if let meta = f.stashyScenePresetMetadata {
            if let bid = meta.baseSavedFilterId, let base = viewModel.savedFilters[bid] {
                setSelectedSavedFilter(base, for: sheetMode)
            } else {
                setSelectedSavedFilter(nil, for: sheetMode)
            }
            if SceneLiveChipFilterSupport.savedFilterSupportsLiveChipEditor(reelsLiveChipTargetFilter) {
                reelsMapLiveFragmentToActiveChips(meta.liveFragment)
            } else {
                reelsClearActiveLiveChipsOnly()
                reelsApplyAuxIdsFromLiveFragment(meta.liveFragment)
            }
            if let sr = meta.sortRaw, let parsed = StashDBViewModel.SceneSortOption(rawValue: sr) {
                selectedSortOption = parsed
            }
        } else {
            setSelectedSavedFilter(f, for: sheetMode)
            let sanitizeAsMarker = (f.mode == .sceneMarkers)
            if SceneLiveChipFilterSupport.savedFilterSupportsLiveChipEditor(f), let raw = f.filterDict {
                reelsMapLiveFragmentToActiveChips(raw)
            } else {
                reelsClearActiveLiveChipsOnly()
                let flat: [String: Any]? = {
                    if let raw = f.filterDict { return FilterMapper.sanitize(raw, isMarker: sanitizeAsMarker) }
                    if let obj = f.object_filter, let objDict = obj.value as? [String: Any] {
                        return FilterMapper.sanitize(objDict, isMarker: sanitizeAsMarker)
                    }
                    return nil
                }()
                if let flat { reelsApplyAuxIdsFromLiveFragment(flat) }
            }
        }
        // The picked filter stays the selection, wrapper or not. Resolving it down to its base
        // (nil for a stashy filter without one) made the sheet's row fall back to "None" on the
        // next sync, and that immediately refetched the feed unfiltered. Its criteria are
        // mirrored into the editor on top, so the sheet shows what is filtering.
        reelsLoadPresetCriteria(f.stashyScenePresetMetadata?.liveFragment ?? [:], base: f)
        reelsApplySceneLiveFromSheet(appliedFilter: f, filterWasPicked: true)
    }

    private func reelsSaveSceneLivePresetOverwrite() {
        let sel = activeSheetPresetSelection
        let liveDict = reelsActivePresetLiveFragment()
        if let sid = SceneLivePresetTag.parseServerId(sel) {
            let currentName = viewModel.savedFilters[sid]?.name ?? tr("filter")
            viewModel.saveSceneSavedFilter(
                existingId: sid,
                name: currentName,
                sort: selectedSortOption,
                mode: reelsSheetFilterMode,
                markerSort: reelsSheetMarkerSort,
                baseFilter: reelsLiveChipTargetFilter,
                liveFragment: liveDict
            ) { _ in }
            return
        }
        guard let ls = SceneLivePresetTag.parseLocalUUIDString(sel),
              let uuid = UUID(uuidString: ls),
              let index = reelsSceneLivePresets.firstIndex(where: { $0.id == uuid }) else { return }
        let old = reelsSceneLivePresets[index]
        let updated = SceneLiveFilterPreset(
            id: old.id,
            name: old.name,
            createdAt: old.createdAt,
            sort: selectedSortOption,
            baseSavedFilterId: reelsLiveChipTargetFilter?.id,
            liveFragment: liveDict
        )
        SceneLiveFilterPresetStore.upsert(updated)
        reelsRefreshSceneLivePresets()
    }

    func reelsSaveSceneLivePresetAs(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        viewModel.saveSceneSavedFilter(
            existingId: nil,
            name: trimmed,
            sort: selectedSortOption,
            mode: reelsSheetFilterMode,
            markerSort: reelsSheetMarkerSort,
            baseFilter: reelsLiveChipTargetFilter,
            liveFragment: reelsActivePresetLiveFragment()
        ) { result in
            if case .success(let saved) = result {
                setSheetPresetSelection(SceneLivePresetTag.serverRow(saved.id), for: sheetMode)
                showReelsSceneSaveAsAlert = false
            }
        }
    }

    func reelsRenameSceneLivePreset(to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let sel = activeSheetPresetSelection
        if let sid = SceneLivePresetTag.parseServerId(sel) {
            viewModel.saveSceneSavedFilter(
                existingId: sid,
                name: trimmed,
                sort: selectedSortOption,
                mode: reelsSheetFilterMode,
                markerSort: reelsSheetMarkerSort,
                baseFilter: reelsLiveChipTargetFilter,
                liveFragment: reelsActivePresetLiveFragment()
            ) { result in
                if case .success = result {
                    showReelsSceneRenameAlert = false
                }
            }
            return
        }
        guard let ls = SceneLivePresetTag.parseLocalUUIDString(sel),
              let uuid = UUID(uuidString: ls),
              let preset = reelsSceneLivePresets.first(where: { $0.id == uuid }) else { return }
        let renamed = preset.renamed(trimmed)
        SceneLiveFilterPresetStore.upsert(renamed)
        reelsRefreshSceneLivePresets()
        showReelsSceneRenameAlert = false
    }

    func reelsDeleteSceneLivePreset() {
        let sel = activeSheetPresetSelection
        if let sid = SceneLivePresetTag.parseServerId(sel) {
            viewModel.destroySavedSceneFilter(id: sid) { result in
                if case .success = result {
                    if reelsMode == .previews, selectedPreviewFilter?.id == sid {
                        selectedPreviewFilter = nil
                    } else if reelsMode == .markers, selectedMarkerFilter?.id == sid {
                        selectedMarkerFilter = nil
                    } else if selectedFilter?.id == sid {
                        selectedFilter = nil
                    }
                    setSheetPresetSelection("", for: sheetMode)
                    showReelsSceneDeleteAlert = false
                    reelsApplySceneLiveFromSheet()
                }
            }
            return
        }
        guard let ls = SceneLivePresetTag.parseLocalUUIDString(sel),
              let uuid = UUID(uuidString: ls) else { return }
        SceneLiveFilterPresetStore.remove(id: uuid)
        reelsRefreshSceneLivePresets()
        setSheetPresetSelection("", for: sheetMode)
        showReelsSceneDeleteAlert = false
    }

    @ViewBuilder
    var reelsSceneStyleFilterSheet: some View {
        SceneLiveFilterSheet(
            serverSceneFilters: reelsSceneStyleSheetServerFilters,
            localPresets: reelsSceneLivePresets,
            selectedPresetId: Binding(
                get: { activeSheetPresetSelection },
                set: { setSheetPresetSelection($0, for: sheetMode) }
            ),
            criteriaDocument: activeCriteriaDocument,
            sortOption: selectedSortOption,
            onSortChange: { changeReelsSceneSortFromSheet($0) },
            onApply: { reelsApplySceneLiveFromSheet() },
            onReset: {
                setSheetPresetSelection("", for: sheetMode)
                reelsClearActiveLiveChipsOnly()
                reelsCriteriaDocument.clear()
                reelsMarkerCriteriaDocument.clear()
                reelsApplySceneLiveFromSheet(appliedFilter: nil, filterWasPicked: true)
            },
            onRequestSave: { reelsSaveSceneLivePresetOverwrite() },
            onRequestSaveAs: {
                reelsScenePresetNameInput = ""
                showReelsSceneSaveAsAlert = true
            },
            onRequestRename: {
                let sel = activeSheetPresetSelection
                if let sid = SceneLivePresetTag.parseServerId(sel),
                   let n = viewModel.savedFilters[sid]?.name {
                    reelsScenePresetNameInput = n
                } else if let ls = SceneLivePresetTag.parseLocalUUIDString(sel),
                          let uuid = UUID(uuidString: ls),
                          let p = reelsSceneLivePresets.first(where: { $0.id == uuid }) {
                    reelsScenePresetNameInput = p.name
                }
                showReelsSceneRenameAlert = true
            },
            onRequestDelete: { showReelsSceneDeleteAlert = true },
            showsFeedsPlaybackSettings: true,
            showsSortControls: reelsMode != .markers,
            useMarkerSort: reelsMode == .markers,
            markerSortOption: $selectedMarkerSortOption,
            onMarkerSortChange: { changeReelsMarkerSortFromSheet($0) }
        )
        .environmentObject(viewModel)
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.appBackground)
        .presentationBackgroundInteraction(.disabled)
        .onAppear {
            reelsSceneFilterSheetHydrating = true
            AppLog.debug("🎛 Feeds sheet open: mode \(reelsMode) filter \(reelsLiveChipTargetFilter?.id ?? "nil") doc keys \(activeCriteriaDocument.sanitizedObjectFilter.keys.sorted()) chips tags \(reelsMode == .markers ? reelsMarkerLiveChips.tagIds : reelsSceneLiveChips.tagIds)")
            SceneLivePresetTag.migrateLegacySelection(&reelsSceneLiveSheetPresetSelection)
            SceneLivePresetTag.migrateLegacySelection(&reelsMarkerLiveSheetPresetSelection)
            SceneLivePresetTag.migrateLegacySelection(&reelsPreviewLiveSheetPresetSelection)
            reelsRefreshSceneLivePresets()
            reelsSyncFilterSheetPresetRow()
            // Whatever set the selection, the document must mirror it when the sheet opens.
            // Only the document: re-syncing the chips here would drop chips added in session.
            reelsLoadCriteriaDocumentIfEmpty(for: reelsMode, savedFilters: viewModel.savedFilters)
            viewModel.fetchSavedFilters { _ in
                reelsSyncFilterSheetPresetRow()
                reelsLoadCriteriaDocumentIfEmpty(for: reelsMode, savedFilters: viewModel.savedFilters)
            }
            Task { @MainActor in
                reelsSceneFilterSheetHydrating = false
            }
        }
        .onChange(of: reelsSceneLiveSheetPresetSelection) { _, newId in
            guard showReelsSceneFilterSheet, !reelsSceneFilterSheetHydrating, reelsMode == .scenes else { return }
            reelsHandleScenePresetSelectionChange(newId)
        }
        .onChange(of: reelsMarkerLiveSheetPresetSelection) { _, newId in
            guard showReelsSceneFilterSheet, !reelsSceneFilterSheetHydrating, reelsMode == .markers else { return }
            reelsHandleScenePresetSelectionChange(newId)
        }
        .onChange(of: reelsPreviewLiveSheetPresetSelection) { _, newId in
            guard showReelsSceneFilterSheet, !reelsSceneFilterSheetHydrating, reelsMode == .previews else { return }
            reelsHandleScenePresetSelectionChange(newId)
        }
    }

    var reelsClipFilterSortSheet: some View {
        ImagesCatalogFilterSortSheet(
            serverFilters: reelsClipImageFilters.sortedServerImageFilters(viewModel: viewModel),
            localPresets: reelsClipImageFilters.localCatalogPresets,
            selectedPresetRowId: $reelsClipImageFilters.catalogPresetRowSelection,
            criteriaDocument: reelsClipImageFilters.criteriaDocument,
            filterMenuTitleFallback: reelsClipImageFilters.selectedFilter?.name,
            showMediaTypeFilter: reelsClipImageFilters.showImageMediaTypeFilter,
            sortOption: reelsClipImageFilters.selectedSortOption,
            onSortChange: { new in
                reelsClipImageFilters.changeSortOption(to: new, viewModel: viewModel)
                refetchReelsClipsFromModel(viewModel)
            },
            liveMediaKind: $reelsClipImageFilters.liveFilterMediaKind,
            onApply: {
                refetchReelsClipsFromModel(viewModel)
            },
            onReset: {
                reelsClipImageFilters.catalogPresetRowSelection = ""
                reelsClipImageFilters.selectedFilter = nil
                reelsClipImageFilters.clearLiveChipsOnly()
                reelsClearActiveLiveChipsOnly()
                reelsClipImageFilters.criteriaDocument.clear()
                refetchReelsClipsFromModel(viewModel)
            },
            onRequestSave: { reelsClipImageFilters.savePresetOverwrite(viewModel: viewModel) },
            onRequestSaveAs: {
                reelsClipImageFilters.catalogPresetNameInput = ""
                reelsClipImageFilters.showSaveAsCatalogPresetAlert = true
            },
            onRequestRename: {
                if let sid = ListLivePresetTag.parseServerId(reelsClipImageFilters.catalogPresetRowSelection),
                   let n = viewModel.savedFilters[sid]?.name {
                    reelsClipImageFilters.renameCatalogPresetInput = n
                } else if let ls = ListLivePresetTag.parseLocalUUIDString(reelsClipImageFilters.catalogPresetRowSelection),
                          let uuid = UUID(uuidString: ls),
                          let p = reelsClipImageFilters.localCatalogPresets.first(where: { $0.id == uuid }) {
                    reelsClipImageFilters.renameCatalogPresetInput = p.name
                }
                reelsClipImageFilters.showRenameCatalogPresetAlert = true
            },
            onRequestDelete: { reelsClipImageFilters.showDeleteCatalogPresetAlert = true },
            showsFeedsPlaybackSettings: true
        )
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.appBackground)
        .presentationBackgroundInteraction(.disabled)
        .onAppear {
            reelsClipFilterSheetHydrating = true
            var sel = reelsClipImageFilters.catalogPresetRowSelection
            ListLivePresetTag.migrateLegacySelection(&sel)
            reelsClipImageFilters.catalogPresetRowSelection = sel
            reelsClipImageFilters.refreshLocalPresets()
            reelsSyncClipCatalogPresetPickerSelection()
            Task { @MainActor in
                reelsClipFilterSheetHydrating = false
            }
        }
    }
}

#endif
