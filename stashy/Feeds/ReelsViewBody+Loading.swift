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
        switch reelsMode {
        case .scenes:
            applySettings(sortBy: selectedSortOption, sceneFilter: selectedFilter, performer: performer, tags: selectedTags, studio: selectedStudio)
        case .markers:
            applySettings(markerSortBy: selectedMarkerSortOption, markerFilter: selectedMarkerFilter, performer: performer, tags: selectedTags, studio: selectedStudio)
        case .clips:
            applySettings(clipSortBy: reelsClipImageFilters.selectedSortOption, clipFilter: reelsClipImageFilters.selectedFilter, performer: performer, tags: selectedTags, studio: selectedStudio)
        case .previews:
            applySettings(previewSortBy: selectedSortOption, previewFilter: selectedPreviewFilter, performer: performer, tags: selectedTags, studio: selectedStudio)
        case .pics:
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
    }

    func applyTagsChange(_ newTags: [Tag]) {
        switch reelsMode {
        case .scenes:
            applySettings(sortBy: selectedSortOption, sceneFilter: selectedFilter, performer: selectedPerformer, tags: newTags, studio: selectedStudio)
        case .markers:
            applySettings(markerSortBy: selectedMarkerSortOption, markerFilter: selectedMarkerFilter, performer: selectedPerformer, tags: newTags, studio: selectedStudio)
        case .clips:
            applySettings(clipSortBy: reelsClipImageFilters.selectedSortOption, clipFilter: reelsClipImageFilters.selectedFilter, performer: selectedPerformer, tags: newTags, studio: selectedStudio)
        case .previews:
            applySettings(previewSortBy: selectedSortOption, previewFilter: selectedPreviewFilter, performer: selectedPerformer, tags: newTags, studio: selectedStudio)
        case .pics:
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
    }

    func applyClearPerformerOnly() {
        switch reelsMode {
        case .scenes:
            applySettings(sortBy: selectedSortOption, sceneFilter: selectedFilter, performer: nil, tags: selectedTags, studio: selectedStudio)
        case .markers:
            applySettings(markerSortBy: selectedMarkerSortOption, markerFilter: selectedMarkerFilter, performer: nil, tags: selectedTags, studio: selectedStudio)
        case .clips:
            applySettings(clipSortBy: reelsClipImageFilters.selectedSortOption, clipFilter: reelsClipImageFilters.selectedFilter, performer: nil, tags: selectedTags, studio: selectedStudio)
        case .previews:
            applySettings(previewSortBy: selectedSortOption, previewFilter: selectedPreviewFilter, performer: nil, tags: selectedTags, studio: selectedStudio)
        case .pics:
            selectedPerformer = nil
            reelsPicsViewModel.imagePerformerIdFilter = nil
            if selectedTags.isEmpty && selectedStudio == nil {
                reelsPicsRestoreDefaultFilterAfterDeepLinkIfNeeded()
            }
            persistSessionCriteria()
            reelsPicsFilters.refetchImages(viewModel: reelsPicsViewModel, initial: true)
        }
    }

    func applyClearStudioOnly() {
        switch reelsMode {
        case .scenes:
            applySettings(sortBy: selectedSortOption, sceneFilter: selectedFilter, performer: selectedPerformer, tags: selectedTags, studio: nil)
        case .markers:
            applySettings(markerSortBy: selectedMarkerSortOption, markerFilter: selectedMarkerFilter, performer: selectedPerformer, tags: selectedTags, studio: nil)
        case .clips:
            applySettings(clipSortBy: reelsClipImageFilters.selectedSortOption, clipFilter: reelsClipImageFilters.selectedFilter, performer: selectedPerformer, tags: selectedTags, studio: nil)
        case .previews:
            applySettings(previewSortBy: selectedSortOption, previewFilter: selectedPreviewFilter, performer: selectedPerformer, tags: selectedTags, studio: nil)
        case .pics:
            selectedStudio = nil
            reelsPicsFilters.liveFilterStudioIds = []
            if selectedTags.isEmpty && selectedPerformer == nil {
                reelsPicsRestoreDefaultFilterAfterDeepLinkIfNeeded()
            }
            reelsPicsApplyHandedCriteria(onTopOf: reelsPicsFilters.selectedFilter)
            persistSessionCriteria()
            reelsPicsFilters.refetchImages(viewModel: reelsPicsViewModel, initial: true)
        }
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

    /// Criteria identity for the given mode — used to skip a page-1 refetch when the VM list is still valid.
    func reelsFeedSignature(for mode: ReelsMode) -> StashDBViewModel.ReelsFeedSignature? {
        guard let kind = reelsFeedKind(for: mode) else { return nil }
        switch mode {
        case .scenes:
            return viewModel.makeReelsFeedSignature(
                kind: kind,
                // For You sends "random" to the server, but it is a different list: keyed on its
                // own name, or switching Random → For You kept the random feed.
                sortField: selectedSortOption == .forYou ? CatalogQuickSortCatalog.forYouField : selectedSortOption.sortField,
                direction: selectedSortOption.direction,
                filterId: selectedFilter?.id,
                liveFilter: reelsSceneFeedLive(reelsSceneLiveChips.effectiveLiveFilter(for: selectedFilter)),
                performerId: selectedPerformer?.id,
                tagIds: selectedTags.map(\.id),
                studioId: selectedStudio?.id
            )
        case .markers:
            return viewModel.makeReelsFeedSignature(
                kind: kind,
                sortField: selectedMarkerSortOption.sortField,
                direction: selectedMarkerSortOption.direction,
                filterId: selectedMarkerFilter?.id,
                liveFilter: reelsMarkerLive(reelsMarkerLiveChips.effectiveLiveFilter(for: selectedMarkerFilter)),
                performerId: selectedPerformer?.id,
                tagIds: selectedTags.map(\.id),
                studioId: selectedStudio?.id
            )
        case .clips:
            return viewModel.makeReelsFeedSignature(
                kind: kind,
                sortField: reelsClipImageFilters.selectedSortOption.sortField,
                direction: reelsClipImageFilters.selectedSortOption.direction,
                filterId: reelsClipImageFilters.selectedFilter?.id,
                liveFilter: reelsClipImageFilters.imageLiveFragmentForFetch(),
                performerId: selectedPerformer?.id,
                tagIds: selectedTags.map(\.id),
                studioId: selectedStudio?.id
            )
        case .previews:
            return viewModel.makeReelsFeedSignature(
                kind: kind,
                sortField: selectedSortOption.sortField,
                direction: selectedSortOption.direction,
                filterId: selectedPreviewFilter?.id,
                liveFilter: reelsSceneLive(reelsPreviewLiveChips.effectiveLiveFilter(for: selectedPreviewFilter)),
                performerId: selectedPerformer?.id,
                tagIds: selectedTags.map(\.id),
                studioId: selectedStudio?.id
            )
        case .pics:
            return nil
        }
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

    func applySettings(sortBy: StashDBViewModel.SceneSortOption? = nil, markerSortBy: StashDBViewModel.SceneMarkerSortOption? = nil, clipSortBy: StashDBViewModel.ImageSortOption? = nil, previewSortBy: StashDBViewModel.SceneSortOption? = nil, sceneFilter: StashDBViewModel.SavedFilter? = nil, markerFilter: StashDBViewModel.SavedFilter? = nil, clipFilter: StashDBViewModel.SavedFilter? = nil, previewFilter: StashDBViewModel.SavedFilter? = nil, performer: ScenePerformer? = nil, tags: [Tag] = [], studio: SceneStudio? = nil, mode: ReelsMode? = nil, clearClipFilter: Bool = false, clearSceneFilter: Bool = false, clearMarkerFilter: Bool = false, clearPreviewFilter: Bool = false, rerollRandom: Bool = false, sceneLiveRefresh: Bool = false, clipImageLiveRefresh: Bool = false, stripLiveChips: Bool = false) {
        let priorMode = reelsMode
        let currentMode = mode ?? reelsMode
        if let providedMode = mode {
            reelsMode = providedMode
        }
        if let m = mode, m != priorMode {
            viewModel.clearReelsCriterionFrozenSnapshots()
        }

        let resolvedClipFilter: StashDBViewModel.SavedFilter?
        if clearClipFilter {
            resolvedClipFilter = nil
        } else if clipFilter != nil {
            resolvedClipFilter = clipFilter
        } else {
            resolvedClipFilter = reelsClipImageFilters.selectedFilter
        }

        let resolvedSceneFilterEarly: StashDBViewModel.SavedFilter?
        if clearSceneFilter {
            resolvedSceneFilterEarly = nil
        } else if sceneFilter != nil {
            resolvedSceneFilterEarly = sceneFilter
        } else {
            resolvedSceneFilterEarly = selectedFilter
        }

        let resolvedMarkerFilterEarly: StashDBViewModel.SavedFilter?
        if clearMarkerFilter {
            resolvedMarkerFilterEarly = nil
        } else if markerFilter != nil {
            resolvedMarkerFilterEarly = markerFilter
        } else {
            resolvedMarkerFilterEarly = selectedMarkerFilter
        }

        let resolvedPreviewFilterEarly: StashDBViewModel.SavedFilter?
        if clearPreviewFilter {
            resolvedPreviewFilterEarly = nil
        } else if previewFilter != nil {
            resolvedPreviewFilterEarly = previewFilter
        } else {
            resolvedPreviewFilterEarly = selectedPreviewFilter
        }

        // User explicitly changed sort or saved filter → new timeline; drop frozen main feed.
        let sortMutated =
            (sortBy != nil && sortBy != selectedSortOption) ||
            (markerSortBy != nil && markerSortBy != selectedMarkerSortOption) ||
            (clipSortBy != nil && clipSortBy != reelsClipImageFilters.selectedSortOption) ||
            (previewSortBy != nil && previewSortBy != selectedSortOption)
        let sceneSavedFilterMutated = resolvedSceneFilterEarly?.id != selectedFilter?.id
        let markerSavedFilterMutated = resolvedMarkerFilterEarly?.id != selectedMarkerFilter?.id
        let clipSavedFilterMutated = resolvedClipFilter?.id != reelsClipImageFilters.selectedFilter?.id
        let previewSavedFilterMutated = resolvedPreviewFilterEarly?.id != selectedPreviewFilter?.id
        let timelineMutated = sortMutated || sceneSavedFilterMutated || markerSavedFilterMutated || clipSavedFilterMutated || previewSavedFilterMutated || sceneLiveRefresh || clipImageLiveRefresh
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

        let hadCriterionOverlay = selectedPerformer != nil || !selectedTags.isEmpty || selectedStudio != nil
        let willCriterionOverlay = performer != nil || !tags.isEmpty || studio != nil

        var usedFrozenRestore = false
        if hadCriterionOverlay && !willCriterionOverlay && !timelineMutated {
            pendingRestoreId = nil
            switch currentMode {
            case .clips:
                if let vid = viewModel.restoreReelsFrozenClipsIfAvailable() {
                    usedFrozenRestore = true
                    currentVisibleSceneId = vid
                }
            case .scenes:
                if let vid = viewModel.restoreReelsFrozenScenesIfAvailable() {
                    usedFrozenRestore = true
                    currentVisibleSceneId = vid
                }
            case .markers:
                if let vid = viewModel.restoreReelsFrozenMarkersIfAvailable() {
                    usedFrozenRestore = true
                    currentVisibleSceneId = vid
                }
            case .previews:
                if let vid = viewModel.restoreReelsFrozenPreviewsIfAvailable() {
                    usedFrozenRestore = true
                    currentVisibleSceneId = vid
                }
            case .pics: break
            }
        }

        if !hadCriterionOverlay && willCriterionOverlay && !timelineMutated {
            switch currentMode {
            case .clips:
                viewModel.takeReelsFrozenClipsSnapshot(visibleItemId: currentVisibleSceneId)
            case .scenes:
                viewModel.takeReelsFrozenScenesSnapshot(visibleItemId: currentVisibleSceneId)
            case .markers:
                viewModel.takeReelsFrozenMarkersSnapshot(visibleItemId: currentVisibleSceneId)
            case .previews:
                viewModel.takeReelsFrozenPreviewsSnapshot(visibleItemId: currentVisibleSceneId)
            case .pics: break
            }
            // Entering a criterion overlay (performer/tags/studio) should start at the top of the
            // newly filtered timeline. Keep the old position only in the frozen snapshot.
            pendingRestoreId = nil
            currentVisibleSceneId = nil
            shouldScrollToTopAfterCriterionChange = true
        }

        // Update local state and handle random re-roll (only when explicitly requested)
        if let sortBy = sortBy {
            if rerollRandom && sortBy == .random && selectedSortOption == .random && reelsMode == .scenes {
                viewModel.refreshRandomSeed(for: .scenes)
                persistSessionRandomSeed(for: .scenes)
            }
            selectedSortOption = sortBy
            if !usedFrozenRestore { currentVisibleSceneId = nil }
        }

        if let markerSortBy = markerSortBy {
            if rerollRandom && markerSortBy == .random && selectedMarkerSortOption == .random && reelsMode == .markers {
                viewModel.refreshRandomSeed(for: .markers)
                persistSessionRandomSeed(for: .markers)
            }
            selectedMarkerSortOption = markerSortBy
            if !usedFrozenRestore { currentVisibleSceneId = nil }
        }

        if let clipSortBy = clipSortBy {
            if rerollRandom && clipSortBy == .random && reelsClipImageFilters.selectedSortOption == .random && reelsMode == .clips {
                viewModel.refreshRandomSeed(for: .images)
                persistSessionRandomSeed(for: .clips)
            }
            reelsClipImageFilters.selectedSortOption = clipSortBy
            if !usedFrozenRestore { currentVisibleSceneId = nil }
        }

        if let previewSortBy = previewSortBy {
            if rerollRandom && previewSortBy == .random && selectedSortOption == .random && reelsMode == .previews {
                viewModel.refreshRandomSeed(for: .previews)
                persistSessionRandomSeed(for: .previews)
            }
            selectedSortOption = previewSortBy
            if !usedFrozenRestore { currentVisibleSceneId = nil }
        }

        reelsClipImageFilters.selectedFilter = resolvedClipFilter

        let resolvedPreviewFilter: StashDBViewModel.SavedFilter?
        if clearPreviewFilter {
            resolvedPreviewFilter = nil
        } else if previewFilter != nil {
            resolvedPreviewFilter = previewFilter
        } else {
            resolvedPreviewFilter = selectedPreviewFilter
        }
        selectedPreviewFilter = resolvedPreviewFilter

        selectedFilter = resolvedSceneFilterEarly
        selectedMarkerFilter = resolvedMarkerFilterEarly
        selectedPerformer = performer
        selectedTags = tags
        selectedStudio = studio

        // Overlay performer/tags/studio only when the user actually set a criterion overlay.
        // An empty merge used to rewrite `object_filter` via a blank `c` array and drop
        // `ui_options` — Channel fetches then lost tags that Feeds still applied via chips.
        let hasCriterionOverlay = performer != nil || !tags.isEmpty || studio != nil
        let mergedSceneFilter = hasCriterionOverlay
            ? viewModel.mergeFilterWithCriteria(filter: resolvedSceneFilterEarly, performer: performer, tags: tags, studio: studio, mode: .scenes)
            : resolvedSceneFilterEarly
        let mergedMarkerFilter = hasCriterionOverlay
            ? viewModel.mergeFilterWithCriteria(filter: resolvedMarkerFilterEarly, performer: performer, tags: tags, studio: studio, mode: .sceneMarkers)
            : resolvedMarkerFilterEarly
        let mergedClipFilter = hasCriterionOverlay
            ? viewModel.mergeFilterWithCriteria(filter: resolvedClipFilter, performer: performer, tags: tags, studio: studio, mode: .images)
            : resolvedClipFilter
        let mergedPreviewFilter = hasCriterionOverlay
            ? viewModel.mergeFilterWithCriteria(filter: resolvedPreviewFilter, performer: performer, tags: tags, studio: studio, mode: .scenes)
            : resolvedPreviewFilter
        let sceneLiveForScenes = stripLiveChips
            ? (reelsVerticals ? Self.verticalsCriteria : nil)
            : reelsSceneFeedLive(reelsSceneLiveChips.effectiveLiveFilter(for: resolvedSceneFilterEarly))
        let sceneLiveForMarkers = stripLiveChips ? nil : reelsMarkerLive(reelsMarkerLiveChips.effectiveLiveFilter(for: resolvedMarkerFilterEarly))
        let sceneLiveForPreviews = stripLiveChips ? nil : reelsSceneLive(reelsPreviewLiveChips.effectiveLiveFilter(for: resolvedPreviewFilter))

        if usedFrozenRestore {
            saveSessionState(for: currentMode)
            activateFeed()
            return
        }

        if !rerollRandom,
           let kind = reelsFeedKind(for: currentMode),
           let signature = reelsFeedSignature(for: currentMode),
           viewModel.hasWarmReelsFeed(kind, signature: signature) {
            viewModel.setActiveReelsFeed(kind)
            saveSessionState(for: currentMode)
            activateFeed()
            return
        }

        if let kind = reelsFeedKind(for: currentMode) {
            viewModel.abandonInactiveReelsFeeds(keeping: kind)
            if let signature = reelsFeedSignature(for: currentMode) {
                viewModel.rememberReelsFeedSignature(signature)
            }
        }

        // A fresh fetch may well bring items whose files exist now.
        unplayableItemIds.removeAll()
        mediaProbedItemIds.removeAll()
        // New feed session: scene rows get their start position (Random) drawn afresh.
        if currentMode == .scenes { ReelsSceneStartPositions.reset() }

        switch currentMode {
        case .scenes:
            viewModel.fetchScenes(sortBy: selectedSortOption, filter: mergedSceneFilter, liveFilter: sceneLiveForScenes, forFeeds: true)
        case .markers:
            viewModel.fetchSceneMarkers(sortBy: selectedMarkerSortOption, filter: mergedMarkerFilter, liveFilter: sceneLiveForMarkers)
        case .clips:
            viewModel.fetchClips(
                sortBy: reelsClipImageFilters.selectedSortOption,
                filter: mergedClipFilter,
                isInitialLoad: true,
                liveFilter: stripLiveChips ? [:] : reelsClipImageFilters.imageLiveFragmentForFetch()
            )
        case .previews:
            viewModel.fetchPreviews(sortBy: selectedSortOption, isInitialLoad: true, filter: mergedPreviewFilter, liveFilter: sceneLiveForPreviews)
        case .pics: break
        }

        saveSessionState(for: currentMode)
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
        case .scenes:
            applySettings(
                sortBy: selectedSortOption,
                sceneFilter: selectedFilter,
                performer: selectedPerformer,
                tags: selectedTags,
                studio: selectedStudio,
                mode: .scenes,
                rerollRandom: true
            )
        case .markers:
            applySettings(
                markerSortBy: selectedMarkerSortOption,
                markerFilter: selectedMarkerFilter,
                performer: selectedPerformer,
                tags: selectedTags,
                studio: selectedStudio,
                mode: .markers,
                rerollRandom: true
            )
        case .clips:
            ensureReelsClipsLoaded(rerollRandom: true)
        case .previews:
            applySettings(
                previewSortBy: selectedSortOption,
                previewFilter: selectedPreviewFilter,
                performer: selectedPerformer,
                tags: selectedTags,
                studio: selectedStudio,
                mode: .previews,
                rerollRandom: true
            )
        case .pics:
            bootstrapReelsPicsFiltersIfNeeded()
            reelsPicsFilters.refetchImages(viewModel: reelsPicsViewModel, initial: true)
        }
    }

    /// Cold / remount Clips: apply session-or-default sort/filter and fetch.
    func ensureReelsClipsLoaded(rerollRandom: Bool = false) {
        let sortRaw = sessionSortRaw(for: .clips) ?? TabManager.shared.getReelsDefaultSort(for: .clips) ?? ""
        let sort = StashDBViewModel.ImageSortOption(rawValue: sortRaw) ?? reelsClipImageFilters.selectedSortOption
        reelsClipImageFilters.selectedSortOption = sort
        let fid = sessionFilterId(for: .clips) ?? TabManager.shared.getDefaultClipFilterId(for: .reels)
        reelsClipImageFilters.selectedFilter = fid.flatMap { viewModel.savedFilters[$0] }
        if !rerollRandom, isWarmFeed(for: .clips) {
            activateFeed()
            return
        }
        applySettings(
            clipSortBy: sort,
            clipFilter: reelsClipImageFilters.selectedFilter,
            performer: selectedPerformer,
            tags: selectedTags,
            studio: selectedStudio,
            mode: .clips,
            rerollRandom: rerollRandom
        )
    }

    func retryCurrentFeedFetch() {
        switch reelsMode {
        case .scenes:
            applySettings(sortBy: selectedSortOption, sceneFilter: selectedFilter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio)
        case .markers:
            applySettings(markerSortBy: selectedMarkerSortOption, markerFilter: selectedMarkerFilter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio)
        case .clips:
            applySettings(clipSortBy: reelsClipImageFilters.selectedSortOption, clipFilter: reelsClipImageFilters.selectedFilter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio)
        case .previews:
            applySettings(previewSortBy: selectedSortOption, previewFilter: selectedPreviewFilter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio)
        case .pics: break
        }
    }
}

#endif
