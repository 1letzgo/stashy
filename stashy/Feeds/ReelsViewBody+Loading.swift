#if !os(tvOS)
//
//  ReelsViewBody+Loading.swift
//  stashy
//

import SwiftUI
import AVFoundation
import Combine
import AetherEngine

extension ReelsViewBody {
    var currentReelItems: [ReelItemData] {
        switch reelsMode {
        case .scenes: return viewModel.scenes.map { ReelItemData.scene($0) }
        // Markers play their scene's original, so a marker without a generated file of its own
        // plays like any other; only one without a scene has nothing to play.
        case .markers: return viewModel.sceneMarkers
            .filter { $0.scene != nil }
            .map { ReelItemData.marker($0) }
            .filter { !unplayableItemIds.contains($0.id) }
        case .clips: return viewModel.clips.map { ReelItemData.clip($0) }
        case .previews: return viewModel.previews
            .map { ReelItemData.preview($0) }
            .filter { !unplayableItemIds.contains($0.id) }
        case .pics: return []
        }
    }

    func applyPerformerFilter(_ performer: ScenePerformer) {
        guard reelsMode == .pics else {
            var criteria = selectedCriteria
            criteria.performer = performer
            applyFeed(criteria: criteria)
            return
        }
        selectedPerformer = performer
        selectedTags = []
        reelsPicsFilters.liveFilterTagIds = []
        reelsPicsViewModel.imagePerformerIdFilter = performer.id
        reelsPicsFilters.suppressSettingsDefaultFilter = true
        reelsPicsFilters.selectedFilter = nil
        reelsPicsFilters.catalogPresetRowSelection = ""
        reelsPicsViewModel.currentImageFilter = nil
        reelsPicsApplyHandedCriteria(onTopOf: nil)
        persistSessionCriteria()
        reelsPicsFilters.refetchImages(viewModel: reelsPicsViewModel, initial: true)
    }

    func applyTagsChange(_ newTags: [Tag]) {
        guard reelsMode == .pics else {
            var criteria = selectedCriteria
            criteria.tags = newTags
            applyFeed(criteria: criteria)
            return
        }
        selectedTags = newTags
        reelsPicsFilters.liveFilterTagIds = newTags.map(\.id)
        if newTags.isEmpty && selectedPerformer == nil && selectedStudio == nil {
            reelsPicsRestoreDefaultFilterAfterDeepLinkIfNeeded()
        } else {
            reelsPicsFilters.suppressSettingsDefaultFilter = true
            reelsPicsFilters.selectedFilter = nil
            reelsPicsFilters.catalogPresetRowSelection = ""
            reelsPicsViewModel.currentImageFilter = nil
        }
        reelsPicsApplyHandedCriteria(onTopOf: reelsPicsFilters.selectedFilter)
        persistSessionCriteria()
        reelsPicsFilters.refetchImages(viewModel: reelsPicsViewModel, initial: true)
    }

    func applyClearPerformerOnly() {
        guard reelsMode == .pics else {
            var criteria = selectedCriteria
            criteria.performer = nil
            applyFeed(criteria: criteria)
            return
        }
        selectedPerformer = nil
        reelsPicsViewModel.imagePerformerIdFilter = nil
        if selectedTags.isEmpty && selectedStudio == nil {
            reelsPicsRestoreDefaultFilterAfterDeepLinkIfNeeded()
        }
        persistSessionCriteria()
        reelsPicsFilters.refetchImages(viewModel: reelsPicsViewModel, initial: true)
    }

    func applyClearStudioOnly() {
        guard reelsMode == .pics else {
            var criteria = selectedCriteria
            criteria.studio = nil
            applyFeed(criteria: criteria)
            return
        }
        selectedStudio = nil
        reelsPicsFilters.liveFilterStudioIds = []
        if selectedTags.isEmpty && selectedPerformer == nil {
            reelsPicsRestoreDefaultFilterAfterDeepLinkIfNeeded()
        }
        reelsPicsApplyHandedCriteria(onTopOf: reelsPicsFilters.selectedFilter)
        persistSessionCriteria()
        reelsPicsFilters.refetchImages(viewModel: reelsPicsViewModel, initial: true)
    }

    func reelsFeedKind(for mode: ReelsMode) -> StashDBViewModel.ReelsFeedKind? {
        switch mode {
        case .scenes: return .scenes
        case .markers: return .markers
        case .clips: return .clips
        case .previews: return .previews
        case .pics: return nil
        }
    }

    /// Fragment mirrored from the selected saved filter, with the criteria editor on top.
    private func reelsSceneLive(_ base: [String: Any]?) -> [String: Any]? {
        reelsCriteriaDocument.layered(over: base ?? [:])
    }

    /// The Scenes feed's criteria; in Verticals the portrait criterion is always added on top,
    /// whatever filter or criteria the user picked there.
    private func reelsSceneFeedLive(_ base: [String: Any]?) -> [String: Any]? {
        var live = reelsSceneLive(base) ?? [:]
        if reelsVerticals { live.merge(Self.verticalsCriteria) { _, forced in forced } }
        return live.isEmpty ? nil : live
    }

    /// Marker counterpart of ``reelsSceneLive(_:)``. The chips are scene-level criteria and go
    /// under `scene_filter`; the marker criteria editor's entries stay top-level (marker fields).
    private func reelsMarkerLive(_ base: [String: Any]?) -> [String: Any]? {
        let chips = base ?? [:]
        return reelsMarkerCriteriaDocument.layered(over: chips.isEmpty ? [:] : ["scene_filter": chips])
    }

    /// The quick chips and edited criteria a feed sends on top of its saved filter.
    private func feedLiveFilter(for mode: ReelsMode, filter: StashDBViewModel.SavedFilter?) -> [String: Any]? {
        switch mode {
        case .scenes: return reelsSceneFeedLive(reelsSceneLiveChips.effectiveLiveFilter(for: filter))
        case .markers: return reelsMarkerLive(reelsMarkerLiveChips.effectiveLiveFilter(for: filter))
        case .clips: return reelsClipImageFilters.imageLiveFragmentForFetch()
        case .previews: return reelsSceneLive(reelsPreviewLiveChips.effectiveLiveFilter(for: filter))
        case .pics: return nil
        }
    }

    /// Criteria identity for the given mode — used to skip a page-1 refetch when the VM list is still valid.
    func reelsFeedSignature(for mode: ReelsMode) -> StashDBViewModel.ReelsFeedSignature? {
        guard let kind = reelsFeedKind(for: mode) else { return nil }
        let sort: (field: String, direction: String)
        switch mode {
        case .scenes:
            // For You sends "random" to the server, but it is a different list: keyed on its
            // own name, or switching Random → For You kept the random feed.
            sort = (selectedSortOption == .forYou ? CatalogQuickSortCatalog.forYouField : selectedSortOption.sortField, selectedSortOption.direction)
        case .previews:
            sort = (selectedSortOption.sortField, selectedSortOption.direction)
        case .markers:
            sort = (selectedMarkerSortOption.sortField, selectedMarkerSortOption.direction)
        case .clips:
            sort = (reelsClipImageFilters.selectedSortOption.sortField, reelsClipImageFilters.selectedSortOption.direction)
        case .pics:
            return nil
        }
        let filter = selectedSavedFilter(for: mode)
        return viewModel.makeReelsFeedSignature(
            kind: kind,
            sortField: sort.field,
            direction: sort.direction,
            filterId: filter?.id,
            liveFilter: feedLiveFilter(for: mode, filter: filter),
            performerId: selectedPerformer?.id,
            tagIds: selectedTags.map(\.id),
            studioId: selectedStudio?.id
        )
    }

    func isWarmFeed(for mode: ReelsMode) -> Bool {
        guard let kind = reelsFeedKind(for: mode),
              let signature = reelsFeedSignature(for: mode) else { return false }
        return viewModel.hasWarmReelsFeed(kind, signature: signature)
    }

    /// Queue play until GraphQL page-1 is in and `reelsListView` is actually on screen.
    /// Calling this while the loading overlay is up wastes `playTrigger` (no rows exist yet).
    func activateFeed() {
        requestFeedActivation()
    }

    func requestFeedActivation() {
        guard reelsMode != .pics else { return }
        guard coordinator.selectedTab == .reels else { return }
        pendingFeedActivation = true
        guard !isFeedLoading, !isListEmpty else { return }
        autoSelectFirstItem(bumpPlay: false)
        guard reelsListMounted else { return }
        activateFeedAfterListSettles()
    }

    /// First paint of a mode remounts the list; paging emits `.animating` after this frame.
    /// Kick on the next runloop, then again after layout/paging has had time to go idle.
    func activateFeedAfterListSettles() {
        guard reelsMode != .pics else { return }
        guard !isFeedLoading, !isListEmpty else { return }
        feedActivationGeneration += 1
        let generation = feedActivationGeneration
        let kick = {
            guard generation == self.feedActivationGeneration else { return }
            guard self.coordinator.selectedTab == .reels, self.reelsMode != .pics else { return }
            guard !self.isFeedLoading, !self.isListEmpty else { return }
            // Die drei gestaffelten Kicks sind Retries, falls der erste vor dem Layout läuft —
            // nicht drei Aktivierungen. Sie müssen feuern, solange der Feed *nicht* angelaufen
            // ist (sonst bleibt der Tab schwarz); sobald etwas spielt, würden sie nur noch eine
            // frisch getippte User-Pause überschreiben.
            // "Something is already playing" is only a reason to stand down when that
            // something belongs to the mode we are activating. Coming from another feed
            // (pics → previews → clips) a player of the *previous* mode can still report
            // .playing, and taking the shortcut there left the new feed's first item
            // black and unselected.
            let visibleBelongsToMode: Bool = {
                guard let id = self.currentVisibleSceneId,
                      let prefix = self.expectedPrefix(for: self.reelsMode) else { return false }
                return id.hasPrefix(prefix + "-")
            }()
            guard !(ReelsPlayerRegistry.hasPlayingPlayer && visibleBelongsToMode) else {
                self.pendingFeedActivation = false
                return
            }
            self.isUserScrollingReels = false
            self.currentItemIsPlaying = true
            self.reelsWasPlayingBeforeScrollGesture = true
            ReelsPlayerRegistry.resumePlayback()
            self.autoSelectFirstItem(bumpPlay: false)
            self.playTrigger += 1
            self.pendingFeedActivation = false
        }
        DispatchQueue.main.async(execute: kick)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55, execute: kick)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.25, execute: kick)
    }

    /// After clearing a Feeds deep-link, allow Settings default filter again.
    /// Pics fetches its criteria only from the image model's criteria document — the old
    /// `liveFilterTagIds` / `liveFilterStudioIds` chips no longer reach the query, so a tag or
    /// studio handed to Pics was silently dropped. The document is rebuilt from `base` (the
    /// filter Pics starts from) with the handed tags / studio on top; with nothing handed it is
    /// cleared so the fetch falls back to the plain base filter. The performer still travels via
    /// `imagePerformerIdFilter`.
    func reelsPicsApplyHandedCriteria(onTopOf base: StashDBViewModel.SavedFilter?) {
        let document = reelsPicsFilters.criteriaDocument
        guard !selectedTags.isEmpty || selectedStudio != nil else {
            document.clear()
            return
        }
        document.load(base?.criteriaObjectFilter() ?? [:])
        if !selectedTags.isEmpty {
            document.setCriterion(key: "tags", value: ["modifier": "INCLUDES", "value": selectedTags.map(\.id), "depth": 0])
        }
        if let studio = selectedStudio {
            document.setCriterion(key: "studios", value: ["modifier": "INCLUDES", "value": [studio.id], "depth": StudioCountsStore.contentDepth])
        }
    }

    private func reelsPicsRestoreDefaultFilterAfterDeepLinkIfNeeded() {
        guard reelsPicsFilters.suppressSettingsDefaultFilter else { return }
        reelsPicsFilters.suppressSettingsDefaultFilter = false
        if reelsPicsFilters.selectedFilter == nil,
           let defId = TabManager.shared.getDefaultFilterId(for: .images) {
            let filter = viewModel.savedFilters[defId] ?? reelsPicsViewModel.savedFilters[defId]
            reelsPicsFilters.selectedFilter = filter
            if let filter {
                reelsPicsFilters.catalogPresetRowSelection = ListLivePresetTag.serverRow(filter.id)
            }
        }
        saveSessionState(for: .pics)
    }

    /// Sets sort, saved filter and performer / tag / studio criteria of a feed and loads it.
    /// Pics is not one of these feeds; it loads through `reelsPicsFilters`.
    /// - Parameters:
    ///   - mode: Feed to switch to; nil stays on the active one.
    ///   - sortRaw: Raw value of the new sort; nil keeps the current one.
    ///   - filter: New saved filter; nil keeps the current one, unless `clearFilter` is set.
    ///   - criteria: New performer / tags / studio; nil keeps the current ones.
    ///   - rerollRandom: Load again even if the list is still valid, Random in a new order.
    ///   - liveRefresh: The filter sheet changed something: always a new timeline.
    func applyFeed(
        _ mode: ReelsMode? = nil,
        sortRaw: String? = nil,
        filter: StashDBViewModel.SavedFilter? = nil,
        clearFilter: Bool = false,
        criteria: FeedCriteria? = nil,
        rerollRandom: Bool = false,
        liveRefresh: Bool = false
    ) {
        let currentMode = mode ?? reelsMode
        guard let kind = reelsFeedKind(for: currentMode) else { return }
        // Read before anything is set: a later read may or may not see the new value.
        let oldSortRaw = selectedSortRaw(for: currentMode)
        let newSortRaw = sortRaw ?? oldSortRaw
        let oldFilter = selectedSavedFilter(for: currentMode)
        let newFilter = clearFilter ? nil : (filter ?? oldFilter)
        let hadCriteria = selectedCriteria.isActive
        let criteria = criteria ?? selectedCriteria

        if let mode {
            let priorMode = reelsMode
            reelsMode = mode
            if mode != priorMode { viewModel.clearReelsCriterionFrozenSnapshots() }
        }

        // User explicitly changed sort or saved filter → new timeline; drop frozen main feed.
        let timelineMutated = newSortRaw != oldSortRaw || newFilter?.id != oldFilter?.id || liveRefresh
        if timelineMutated {
            viewModel.clearReelsCriterionFrozenSnapshots()
            // A new sort / filter / criteria set is a new timeline: start at its first item.
            // Otherwise the session position (still present in the new results) was restored
            // and the feed looked as if the new criteria had not been applied at all.
            clearSavedPosition(for: currentMode)
            pendingRestoreId = nil
            currentVisibleSceneId = nil
            shouldScrollToTopAfterCriterionChange = true
        }

        var usedFrozenRestore = false
        if hadCriteria && !criteria.isActive && !timelineMutated {
            pendingRestoreId = nil
            if let visibleId = restoreFrozenFeed(kind) {
                usedFrozenRestore = true
                currentVisibleSceneId = visibleId
            }
        }

        if !hadCriteria && criteria.isActive && !timelineMutated {
            freezeFeed(kind)
            // Entering a criterion overlay (performer/tags/studio) should start at the top of the
            // newly filtered timeline. Keep the old position only in the frozen snapshot.
            pendingRestoreId = nil
            currentVisibleSceneId = nil
            shouldScrollToTopAfterCriterionChange = true
        }

        // Random re-roll only when explicitly requested.
        if rerollRandom && newSortRaw == Self.randomSortRaw && oldSortRaw == Self.randomSortRaw {
            rerollRandomSeed(for: currentMode)
        }
        if !usedFrozenRestore { currentVisibleSceneId = nil }

        setSelectedSort(raw: newSortRaw, for: currentMode)
        setSelectedSavedFilter(newFilter, for: currentMode)
        selectedPerformer = criteria.performer
        selectedTags = criteria.tags
        selectedStudio = criteria.studio

        if usedFrozenRestore {
            saveSessionState(for: currentMode)
            activateFeed()
            return
        }

        let signature = reelsFeedSignature(for: currentMode)
        if !rerollRandom, let signature, viewModel.hasWarmReelsFeed(kind, signature: signature) {
            viewModel.setActiveReelsFeed(kind)
            saveSessionState(for: currentMode)
            activateFeed()
            return
        }

        viewModel.abandonInactiveReelsFeeds(keeping: kind)
        if let signature { viewModel.rememberReelsFeedSignature(signature) }

        // A fresh fetch may well bring items whose files exist now.
        unplayableItemIds.removeAll()
        mediaProbedItemIds.removeAll()
        // New feed session: scene rows get their start position (Random) drawn afresh.
        if currentMode == .scenes { ReelsSceneStartPositions.reset() }

        fetchFeed(kind, filter: newFilter, criteria: criteria, liveFilter: feedLiveFilter(for: currentMode, filter: newFilter))
        saveSessionState(for: currentMode)
    }

    /// First page of a feed with its current sort.
    private func fetchFeed(_ kind: StashDBViewModel.ReelsFeedKind, filter: StashDBViewModel.SavedFilter?, criteria: FeedCriteria, liveFilter: [String: Any]?) {
        // Overlay performer/tags/studio only when the user actually set a criterion overlay.
        // An empty merge used to rewrite `object_filter` via a blank `c` array and drop
        // `ui_options` — Channel fetches then lost tags that Feeds still applied via chips.
        func merged(_ mode: StashDBViewModel.FilterMode) -> StashDBViewModel.SavedFilter? {
            guard criteria.isActive else { return filter }
            return viewModel.mergeFilterWithCriteria(filter: filter, performer: criteria.performer, tags: criteria.tags, studio: criteria.studio, mode: mode)
        }
        switch kind {
        case .scenes:
            viewModel.fetchScenes(sortBy: selectedSortOption, filter: merged(.scenes), liveFilter: liveFilter, forFeeds: true)
        case .markers:
            viewModel.fetchSceneMarkers(sortBy: selectedMarkerSortOption, filter: merged(.sceneMarkers), liveFilter: liveFilter)
        case .clips:
            viewModel.fetchClips(sortBy: reelsClipImageFilters.selectedSortOption, filter: merged(.images), isInitialLoad: true, liveFilter: liveFilter)
        case .previews:
            viewModel.fetchPreviews(sortBy: selectedSortOption, isInitialLoad: true, filter: merged(.scenes), liveFilter: liveFilter)
        }
    }

    /// Keeps the main feed as it is while a performer / tag / studio narrows it.
    private func freezeFeed(_ kind: StashDBViewModel.ReelsFeedKind) {
        let visibleId = currentVisibleSceneId
        switch kind {
        case .scenes: viewModel.takeReelsFrozenScenesSnapshot(visibleItemId: visibleId)
        case .markers: viewModel.takeReelsFrozenMarkersSnapshot(visibleItemId: visibleId)
        case .clips: viewModel.takeReelsFrozenClipsSnapshot(visibleItemId: visibleId)
        case .previews: viewModel.takeReelsFrozenPreviewsSnapshot(visibleItemId: visibleId)
        }
    }

    /// Brings the main feed back; returns the item it was on, nil without a kept feed.
    private func restoreFrozenFeed(_ kind: StashDBViewModel.ReelsFeedKind) -> String? {
        switch kind {
        case .scenes: return viewModel.restoreReelsFrozenScenesIfAvailable()
        case .markers: return viewModel.restoreReelsFrozenMarkersIfAvailable()
        case .clips: return viewModel.restoreReelsFrozenClipsIfAvailable()
        case .previews: return viewModel.restoreReelsFrozenPreviewsIfAvailable()
        }
    }

    func autoSelectFirstItem(bumpPlay: Bool = true) {
        guard !currentReelItems.isEmpty else { return }
        let currentPrefix = currentVisibleSceneId?.split(separator: "-").first.map(String.init)
        guard let expectedPrefix = expectedPrefix(for: reelsMode) else { return }

        let currentIdExists: Bool = {
            guard let id = currentVisibleSceneId else { return false }
            return currentReelItems.contains(where: { $0.id == id })
        }()

        if !currentIdExists || currentPrefix != expectedPrefix {
            // If the restore target is already loaded in the current page, use it.
            // Otherwise show first item immediately — snapToPendingRestoreIfLoaded
            // will scroll later when the target arrives via pagination.
            if let target = pendingRestoreId,
               currentReelItems.contains(where: { $0.id == target }) {
                currentVisibleSceneId = target
                pendingRestoreId = nil
                if bumpPlay { playTrigger += 1 }
                return
            }
            // Only fall back to session-RAM savedPosition if NO pending restore
            // target exists. Otherwise a stale session-save (e.g. from browsing
            // a performer's clips) could accidentally match an item in the new
            // page 1 and clear pendingRestoreId — breaking paged restore.
            if pendingRestoreId == nil,
               let saved = savedPosition(for: reelsMode),
               currentReelItems.contains(where: { $0.id == saved }) {
                currentVisibleSceneId = saved
                if bumpPlay { playTrigger += 1 }
                return
            }

            // The *rendered* list, not the view model's raw one: markers and previews drop
            // rows without a file, and after a whole page was dropped the raw list's first
            // entry is exactly such a row. Selecting it picked a row that no longer exists
            // in the stack — nothing played, nothing could report, the feed sat black while
            // the refill paged through the library.
            let newId = currentReelItems.first?.id
            if let id = newId {
                // Show first item while paging walks toward pendingRestoreId in
                // the background. Don't clear pendingRestoreId here — the snap
                // will fire once the target is loaded.
                currentVisibleSceneId = id
                if bumpPlay { playTrigger += 1 }
            }
        }
    }

    /// Tab-bar reselect: page-1 refetch for the active mode, first item selected when data arrives.
    func refetchCurrentReelsModeFromTop() {
        shouldScrollToTopAfterCriterionChange = true
        pendingRestoreId = nil
        currentVisibleSceneId = nil
        switch reelsMode {
        case .scenes, .markers, .previews:
            applyFeed(rerollRandom: true)
        case .clips:
            ensureReelsClipsLoaded(rerollRandom: true)
        case .pics:
            bootstrapReelsPicsFiltersIfNeeded()
            reelsPicsFilters.refetchImages(viewModel: reelsPicsViewModel, initial: true)
        }
    }

    /// Cold / remount Clips: apply session-or-default sort/filter and fetch.
    func ensureReelsClipsLoaded(rerollRandom: Bool = false) {
        restoreSessionSortAndFilter(for: .clips)
        if !rerollRandom, isWarmFeed(for: .clips) {
            activateFeed()
            return
        }
        applyFeed(.clips, rerollRandom: rerollRandom)
    }

    /// Sort and saved filter of this session, else the Settings defaults. With a performer / tag /
    /// studio handed over from a detail page (`withoutFilter`), no saved filter comes back.
    func restoreSessionSortAndFilter(for mode: ReelsMode, withoutFilter: Bool = false) {
        if let raw = sessionSortRaw(for: mode) ?? TabManager.shared.getReelsDefaultSort(for: mode.toModeType) {
            setSelectedSort(raw: raw, for: mode)
        }
        let filterId = withoutFilter ? nil : sessionFilterId(for: mode) ?? defaultSavedFilterId(for: mode)
        setSelectedSavedFilter(filterId.flatMap { viewModel.savedFilters[$0] }, for: mode)
    }

    func retryCurrentFeedFetch() {
        applyFeed()
    }
}

#endif
