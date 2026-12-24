#if !os(tvOS)
//
//  ReelsViewBody+Lifecycle.swift
//  stashy
//

import SwiftUI
import AVFoundation
import Combine
import AetherEngine

extension ReelsViewBody {
    func applyPremiumModeLifecycle<V: View>(_ content: V) -> some View {
        content
            .onChange(of: reelsClipImageFilters.catalogPresetRowSelection) { _, newId in
                guard reelsClipImageFilters.showFilterSortSheet, !reelsClipFilterSheetHydrating else { return }
                reelsClipImageFilters.handlePresetSelection(newId, viewModel: viewModel)
            }
            .onChange(of: reelsMode) { oldValue, newValue in
                _ = reelsRevealChromeAfterScroll()
                handleModeChange(from: oldValue, to: newValue)
            }
            // A menu, sheet or alert always gets the chrome back (and keeps it, see `reelsChromeAutoHideBlocked`).
            // Pics is a plain list, not paged media with a surface to tap: it hides and returns
            // its chrome like Home and the catalog lists, from their shared scroll state.
            .onReceive(CatalogChromeCollapse.shared.$isCollapsed) { collapsed in
                guard reelsMode == .pics, !reelsChromeAutoHideBlocked else { return }
                isChromeScrollHidden = collapsed
            }
            .onChange(of: reelsChromeAutoHideBlocked) { _, blocked in
                if blocked { _ = reelsRevealChromeAfterScroll() }
            }
            // The time bar in the tab bar's accessory slot follows the feed and its chrome.
            .onChange(of: reelsTimeBarAccessoryKey, initial: true) { _, key in
                let accessory = FeedsScrubberAccessory.shared
                if accessory.state !== scrubberState { accessory.state = scrubberState }
                if accessory.showsBar != key.showsBar { accessory.showsBar = key.showsBar }
                if accessory.isUIVisible != key.isUIVisible { accessory.isUIVisible = key.isUIVisible }
                accessory.togglePlay = { currentItemIsPlaying.toggle() }
                accessory.toggleMute = { toggleFeedsMute() }
            }
            // Marker dots of the scene on screen (Feeds › Scenes only; other modes have none).
            .onChange(of: feedsMarkerDotsKey, initial: true) { _, _ in
                let seconds: [Double] = {
                    guard reelsMode == .scenes, case .scene(let scene)? = currentVisibleReelItem else { return [] }
                    return FeedsMarkerTimes.seconds(for: scene.id)
                }()
                if scrubberState.markerSeconds != seconds { scrubberState.markerSeconds = seconds }
            }
            .onChange(of: isMuted, initial: true) { _, muted in
                let accessory = FeedsScrubberAccessory.shared
                if accessory.isMuted != muted { accessory.isMuted = muted }
                accessory.toggleMute = { toggleFeedsMute() }
            }
            .onChange(of: currentItemIsPlaying, initial: true) { _, playing in
                let accessory = FeedsScrubberAccessory.shared
                if accessory.isPlaying != playing { accessory.isPlaying = playing }
                accessory.togglePlay = { currentItemIsPlaying.toggle() }
            }
            .onDisappear { FeedsScrubberAccessory.shared.showsBar = false }
            .onChange(of: reelsPicsFilters.selectedSortOption) { _, _ in
                guard reelsMode == .pics else { return }
                saveSessionState(for: .pics)
            }
            .onChange(of: reelsPicsFilters.selectedFilter?.id) { _, newId in
                guard reelsMode == .pics else { return }
                // User picked a saved filter — allow Settings defaults again later.
                if newId != nil {
                    reelsPicsFilters.suppressSettingsDefaultFilter = false
                }
                saveSessionState(for: .pics)
            }
            .onChange(of: currentVisibleSceneId) { _, _ in
                handleCurrentVisibleSceneIdChanged()
            }
    }

    func applyPremiumListLifecycle<V: View>(_ content: V) -> some View {
        let firstSceneId = viewModel.scenes.first?.id
        let firstMarkerId = viewModel.sceneMarkers.first?.id
        let firstClipId = viewModel.clips.first?.id
        let firstPreviewId = viewModel.previews.first?.id
        let sceneCount = viewModel.scenes.count
        let markerCount = viewModel.sceneMarkers.count
        let clipCount = viewModel.clips.count
        let previewCount = viewModel.previews.count
        return content
            .onChange(of: firstSceneId) { _, new in
                guard reelsMode == .scenes, new != nil else { return }
                continuePagedRestoreIfNeeded()
                activateFeed()
            }
            .onChange(of: firstMarkerId) { _, new in
                guard reelsMode == .markers, new != nil else { return }
                continuePagedRestoreIfNeeded()
                activateFeed()
            }
            .onChange(of: firstClipId) { _, new in
                guard reelsMode == .clips, new != nil else { return }
                continuePagedRestoreIfNeeded()
                activateFeed()
            }
            .onChange(of: firstPreviewId) { _, new in
                guard reelsMode == .previews, new != nil else { return }
                continuePagedRestoreIfNeeded()
                activateFeed()
            }
            .onChange(of: isFeedLoading) { wasLoading, nowLoading in
                if wasLoading && !nowLoading {
                    continuePagedRestoreIfNeeded()
                    activateFeed()
                }
            }
            .onChange(of: sceneCount) { _, _ in continuePagedRestoreIfNeeded() }
            .onChange(of: markerCount) { _, _ in continuePagedRestoreIfNeeded() }
            .onChange(of: clipCount) { _, _ in continuePagedRestoreIfNeeded() }
            .onChange(of: previewCount) { _, _ in continuePagedRestoreIfNeeded() }
    }

    private func handleCurrentVisibleSceneIdChanged() {
        AppLog.debug("🎬 RS: current → \(currentVisibleSceneId ?? "nil") scrolling=\(isUserScrollingReels) playing=\(currentItemIsPlaying)")
        isMenuOpen = false
        // New page: drop zoom lock so Feeds paging is not stuck disabled.
        isMediaZoomed = false
        if reelsMode == .clips {
            reelsSyncClipCatalogPresetPickerSelection()
        }
        // Avoid turning playback on mid-gesture: `scrollPosition` can update before paging settles,
        // which would briefly attach/play the next row's player (flash). Resume is handled in `onScrollPhaseChange(.idle)`.
        if !isUserScrollingReels {
            currentItemIsPlaying = true
        }
        currentItemShowRatingOverlay = false
        scrubberState.time = 0.0
        scrubberState.duration = 1.0
        scrubberState.seeking = false
        scrubberState.seekTarget = nil
        // Don't overwrite the saved session position while we are still paging
        // towards a restore target (page 2+). Otherwise we would persist item 1.
        if pendingRestoreId == nil {
            saveCurrentPositionIfPossible(for: reelsMode)
        }
    }

    func handleDefaultFilterChanged(_ notification: Notification) {
        guard let tabId = notification.userInfo?["tab"] as? String else { return }
        if tabId == AppTab.images.rawValue, reelsMode == .pics {
            let defaultId = TabManager.shared.getDefaultFilterId(for: .images)
            reelsPicsFilters.selectedFilter = defaultId.flatMap { viewModel.savedFilters[$0] }
            saveSessionState(for: .pics)
            reelsPicsFilters.refetchImages(viewModel: reelsPicsViewModel, initial: true)
            return
        }
        if tabId == AppTab.reels.rawValue {
            switch reelsMode {
            case .scenes:
                let defaultId = TabManager.shared.getDefaultFilterId(for: .reels)
                let newFilter = defaultId != nil ? viewModel.savedFilters[defaultId!] : nil
                applySettings(sortBy: selectedSortOption, sceneFilter: newFilter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio)
            case .markers:
                let defaultId = TabManager.shared.getDefaultMarkerFilterId(for: .reels)
                let newFilter = defaultId != nil ? viewModel.savedFilters[defaultId!] : nil
                applySettings(markerSortBy: selectedMarkerSortOption, markerFilter: newFilter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio)
            case .clips:
                let defaultId = TabManager.shared.getDefaultClipFilterId(for: .reels)
                let newFilter = defaultId != nil ? viewModel.savedFilters[defaultId!] : nil
                reelsClipImageFilters.selectedFilter = newFilter
                applySettings(clipSortBy: reelsClipImageFilters.selectedSortOption, clipFilter: newFilter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio)
            case .previews:
                let defaultId = TabManager.shared.getDefaultPreviewFilterId(for: .reels)
                let newFilter = defaultId != nil ? viewModel.savedFilters[defaultId!] : nil
                selectedPreviewFilter = newFilter
                applySettings(previewSortBy: StashDBViewModel.SceneSortOption(rawValue: TabManager.shared.getReelsDefaultSort(for: .previews) ?? "") ?? selectedSortOption, previewFilter: newFilter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio)
            case .pics:
                break
            }
            reelsSyncFilterSheetPresetAndLiveChips(savedFilters: viewModel.savedFilters)
        }
    }

    func handleSavedFiltersChanged(_ newValue: [String: StashDBViewModel.SavedFilter]) {
        // Deep-link already chose filter / overlay / fetch. A late saved-filters
        // arrival must not inject Settings defaults and reset that timeline.
        if didConsumeDeepLink {
            reelsSyncFilterSheetPresetRow()
            return
        }

        let isCurrentlyEmpty: Bool = {
            switch reelsMode {
            case .scenes: return viewModel.scenes.isEmpty
            case .markers: return viewModel.sceneMarkers.isEmpty
            case .clips: return viewModel.clips.isEmpty
            case .previews: return viewModel.previews.isEmpty
            case .pics: return false
            }
        }()

        let noSavedSceneStyleFilter: Bool = {
            switch reelsMode {
            case .clips: return reelsClipImageFilters.selectedFilter == nil
            case .scenes: return selectedFilter == nil
            case .markers: return selectedMarkerFilter == nil
            case .previews: return selectedPreviewFilter == nil
            case .pics: return reelsPicsFilters.selectedFilter == nil
            }
        }()
        let noLiveChipCriteria: Bool = {
            switch reelsMode {
            case .clips:
                return !reelsClipImageFilters.catalogFilterSortFABActive
            case .scenes:
                return !reelsSceneLiveChips.isLiveFilterActive && reelsCriteriaDocument.isEmpty
            case .markers:
                return !reelsMarkerLiveChips.isLiveFilterActive && reelsMarkerCriteriaDocument.isEmpty
            case .previews:
                return !reelsPreviewLiveChips.isLiveFilterActive && reelsCriteriaDocument.isEmpty
            case .pics:
                return !reelsPicsFilters.catalogFilterSortFABActive
            }
        }()
        let noCriteriaSet = noSavedSceneStyleFilter && noLiveChipCriteria && selectedPerformer == nil && selectedTags.isEmpty && selectedStudio == nil

        if noCriteriaSet && !newValue.isEmpty {
            let defaultId: String? = {
                switch reelsMode {
                case .scenes: return TabManager.shared.getDefaultFilterId(for: .reels)
                case .markers: return TabManager.shared.getDefaultMarkerFilterId(for: .reels)
                case .clips: return TabManager.shared.getDefaultClipFilterId(for: .reels)
                case .previews: return TabManager.shared.getDefaultPreviewFilterId(for: .reels)
                case .pics: return TabManager.shared.getDefaultFilterId(for: .images)
                }
            }()

            // Only kick an automatic fetch when the timeline is still empty (cold start). If the user is
            // already browsing with "no saved filter", a later `fetchSavedFilters` (e.g. opening the sheet)
            // must not inject the default filter and reset the feed.
            if isCurrentlyEmpty {
                if let defId = defaultId, let filter = newValue[defId] {
                    switch reelsMode {
                    case .scenes:
                        applySettings(sortBy: selectedSortOption, sceneFilter: filter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio)
                    case .markers:
                        applySettings(markerSortBy: selectedMarkerSortOption, markerFilter: filter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio)
                    case .clips:
                        reelsClipImageFilters.selectedFilter = filter
                        applySettings(clipSortBy: reelsClipImageFilters.selectedSortOption, clipFilter: filter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio)
                    case .previews:
                        selectedPreviewFilter = filter
                        applySettings(previewSortBy: StashDBViewModel.SceneSortOption(rawValue: TabManager.shared.getReelsDefaultSort(for: .previews) ?? "") ?? selectedSortOption, previewFilter: filter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio)
                    case .pics:
                        reelsPicsFilters.selectedFilter = filter
                        saveSessionState(for: .pics)
                        reelsPicsFilters.refetchImages(viewModel: reelsPicsViewModel, initial: true)
                    }
                } else {
                    let currentModeType = reelsMode.toModeType
                    let savedSortStr = TabManager.shared.getReelsDefaultSort(for: currentModeType)

                    switch reelsMode {
                    case .scenes:
                        let savedSort = StashDBViewModel.SceneSortOption(rawValue: savedSortStr ?? "") ?? .random
                        applySettings(sortBy: savedSort, sceneFilter: nil, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio, clearSceneFilter: true)
                    case .markers:
                        let savedSort = StashDBViewModel.SceneMarkerSortOption(rawValue: savedSortStr ?? "") ?? .random
                        applySettings(markerSortBy: savedSort, markerFilter: nil, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio, clearMarkerFilter: true)
                    case .clips:
                        let savedSort = StashDBViewModel.ImageSortOption(rawValue: savedSortStr ?? "") ?? .random
                        applySettings(clipSortBy: savedSort, clipFilter: nil, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio, clearClipFilter: true)
                    case .previews:
                        let savedSort = StashDBViewModel.SceneSortOption(rawValue: savedSortStr ?? "") ?? .random
                        applySettings(previewSortBy: savedSort, previewFilter: nil, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio, clearPreviewFilter: true)
                    case .pics:
                        if let savedSort = StashDBViewModel.ImageSortOption(rawValue: savedSortStr ?? "") {
                            reelsPicsFilters.selectedSortOption = savedSort
                        }
                        reelsPicsFilters.selectedFilter = nil
                        saveSessionState(for: .pics)
                    }
                }
                reelsSyncFilterSheetPresetAndLiveChips(savedFilters: newValue)
            } else {
                reelsSyncFilterSheetPresetRow()
            }
        }
    }

    /// Pause players while staying on Feeds (nav push or `reelsTabID` remount). Does **not** suspend
    /// the registry — that would race a remounted instance's autoplay.
    func reelsPausePlaybackForLocalTeardown() {
        saveCurrentPositionIfPossible(for: reelsMode)
        savePlaybackCheckpoint(for: reelsMode)
        currentItemIsPlaying = false
        ReelsPlayerRegistry.pauseAll()
        NotificationCenter.default.post(name: .reelsPauseAllPlayers, object: nil)
        HandyManager.shared.stop()
        ButtplugManager.shared.stopAllDevices()
        LoveSpouseManager.shared.stop()
    }

    /// Pausiert alle registrierten Reels-Engines, beendet Zubehör-Sync und gibt die Audio-Session frei.
    /// Wichtig beim **Haupttab-Wechsel weg von Feeds**: SwiftUI-`TabView` ruft hier oft kein `onDisappear` auf.
    func reelsStopPlaybackAndAccessories() {
        reelsPausePlaybackForLocalTeardown()
        ReelsPlayerRegistry.suspendPlayback()
        AudioSessionCoordinator.shared.releaseSoon()
    }

    /// Resume scroll item + mid-clip time and continue autoplay after returning to Feeds — from
    /// another tab or page as well as from the app background.
    func reelsResumePlaybackAfterReturn() {
        guard coordinator.selectedTab == .reels, !isBeingReplaced else { return }

        ReelsPlayerRegistry.resumePlayback()

        // Tab leave mid-gesture / overlays can leave these stuck and block Feeds interaction.
        _ = reelsRevealChromeAfterScroll()
        isUserScrollingReels = false
        isRotating = false
        isMenuOpen = false
        isMediaZoomed = false
        currentItemShowRatingOverlay = false


        // Pics uses ImagesView muted autoplay and must not resume reel players / steal audio.
        if reelsMode == .pics { return }

        // Ensure the last visible item is still selected (TabView usually keeps @State).
        if currentVisibleSceneId == nil {
            restorePositionIfAvailable(for: reelsMode, forceIfPrefixMismatch: false)
            beginPagedRestoreIfNeeded()
            autoSelectFirstItem()
        }

        // Play first so the layer can decode a frame; seek follows on the next tick.
        currentItemIsPlaying = true
        playTrigger += 1

        DispatchQueue.main.async {
            guard self.coordinator.selectedTab == .reels else { return }
            self.isUserScrollingReels = false
            self.currentItemIsPlaying = true
            self.applySavedPlaybackCheckpointIfMatching()
            self.playTrigger += 1
        }
    }

    private var firstEnabledReelsMode: ReelsMode {
        ReelsMode(from: tabManager.enabledReelsModes.first ?? .scenes)
    }

    /// Clears warm lists / restore targets so a deep-link always rebuilds the timeline.
    private func prepareFreshFeedForDeepLink() {
        markRestartFeedFromTop()
        pendingRestoreId = nil
        currentVisibleSceneId = nil
        shouldScrollToTopAfterCriterionChange = true
        viewModel.clearReelsCriterionFrozenSnapshots()
        viewModel.forgetAllReelsFeedSignatures()
        viewModel.scenes = []
        viewModel.sceneMarkers = []
        viewModel.clips = []
        viewModel.previews = []
        reelsPicsViewModel.allImages = []
        for mode in [ReelsMode.scenes, .markers, .clips, .previews, .pics] {
            clearSavedPosition(for: mode)
        }
    }

    /// Applies a Feeds deep link. Prefer the remount-captured snapshot; if this instance was
    /// created earlier in the session (TabView kept it alive), fall back to the live coordinator.
    @discardableResult
    func applyPendingReelsNavigationFromCoordinator() -> Bool {
        let link = !deepLink.isEmpty ? deepLink : coordinator.reelsDeepLink
        guard !didConsumeDeepLink, !link.isEmpty else { return false }
        didConsumeDeepLink = true
        // Drop coordinator copy so icon remounts / later appears cannot re-apply stale criteria.
        coordinator.clearReelsDeepLink()
        coordinator.suppressNextFeedsIconRemount = false
        prepareFreshFeedForDeepLink()

        let initialPerformer = link.performer
        let initialTags = link.tags
        let initialStudio = link.studio
        let targetModeStr = link.mode
        let picsPerformer = link.picsPerformer

        let intendedMode: ReelsMode? = {
            if let modeStr = targetModeStr {
                if modeStr == "Pics" { return .pics }
                return ReelsMode(rawValue: modeStr)
            }
            if link.clipFilter != nil { return .clips }
            if link.sceneFilter != nil { return .scenes }
            return nil
        }()
        if let intendedMode, reelsMode != intendedMode {
            skipNextReelsModeSessionRestore = true
        }

        if let modeStr = targetModeStr {
            if modeStr == "Pics" {
                reelsMode = .pics
            } else if let mode = ReelsMode(rawValue: modeStr) {
                reelsMode = mode
            }
        }

        // Legacy: Performer detail → Pics (Images 1/row)
        if let performer = picsPerformer {
            applyReelsPicsNavigation(performer: performer.toScenePerformer(), tags: [])
            return true
        }

        // After applying target mode: if we land on Pics (first enabled mode or explicit),
        // apply performer/tags there — do not drop them (old path skipped refetch / cleared tags).
        if reelsMode == .pics, initialPerformer != nil || !initialTags.isEmpty || initialStudio != nil {
            applyReelsPicsNavigation(performer: initialPerformer, tags: initialTags, studio: initialStudio)
            return true
        }

        // Dashboard image channel: Clips mode scoped to a saved image filter.
        if let clipFilter = link.clipFilter {
            reelsMode = .clips
            let sort = StashDBViewModel.ImageSortOption(rawValue: link.clipSort ?? "")
                ?? StashDBViewModel.ImageSortOption(rawValue: TabManager.shared.getReelsDefaultSort(for: .clips) ?? "")
                ?? .random
            reelsClipImageFilters.clearLiveChipsOnly()
            reelsClipImageFilters.selectedFilter = clipFilter
            reelsClipImageFilters.syncLiveChipsFromSelectedFilter(viewModel: viewModel)
            applySettings(clipSortBy: sort, clipFilter: clipFilter, mode: .clips)
            reelsSyncFilterSheetPresetAndLiveChips(savedFilters: viewModel.savedFilters)
            isInitialized = true
            return true
        }

        // Dashboard channel: Scenes mode scoped to the channel's saved filter. Map that
        // filter's own live chips (tags etc.) — do not keep leftover chips from another session.
        if let channelFilter = link.sceneFilter {
            reelsMode = .scenes
            let sort = StashDBViewModel.SceneSortOption(rawValue: link.sceneSort ?? "")
                ?? StashDBViewModel.SceneSortOption(rawValue: TabManager.shared.getReelsDefaultSort(for: .scenes) ?? "")
                ?? .random
            selectedSortOption = sort
            reelsClearActiveLiveChipsOnly()
            selectedFilter = channelFilter
            if let meta = channelFilter.stashyScenePresetMetadata, !meta.liveFragment.isEmpty {
                reelsMapLiveFragmentToActiveChips(meta.liveFragment)
            } else if let raw = channelFilter.filterDict {
                reelsMapLiveFragmentToActiveChips(raw)
            }
            applySettings(sortBy: sort, sceneFilter: channelFilter, mode: .scenes)
            reelsSyncFilterSheetPresetAndLiveChips(savedFilters: viewModel.savedFilters)
            isInitialized = true
            return true
        }

        if initialPerformer != nil || !initialTags.isEmpty || initialStudio != nil {
            // Before picking the mode: drop everything the session was still carrying, so only
            // the handed performer / tags / studio plus the mode's default sort survive.
            reelsClearSessionFiltersForDeepLink()
            let targetMode: ReelsMode = {
                if let modeStr = targetModeStr {
                    if modeStr == "Pics" { return .pics }
                    if let mode = ReelsMode(rawValue: modeStr) { return mode }
                }
                return firstEnabledReelsMode
            }()
            if reelsMode != targetMode {
                skipNextReelsModeSessionRestore = true
            }
            reelsMode = targetMode

            // A handed performer / tag / studio stands alone: the Settings default filter would
            // narrow it further and hide that performer's videos. Without one, the default applies.
            let handedCriterion = initialPerformer != nil || !initialTags.isEmpty || initialStudio != nil
            switch targetMode {
            case .scenes:
                let savedSortStr = TabManager.shared.getReelsDefaultSort(for: .scenes)
                let savedSort = StashDBViewModel.SceneSortOption(rawValue: savedSortStr ?? "") ?? .random
                let f = handedCriterion ? nil : TabManager.shared.getDefaultFilterId(for: .reels).flatMap { viewModel.savedFilters[$0] }
                selectedFilter = f
                applySettings(sortBy: savedSort, sceneFilter: f, performer: initialPerformer, tags: initialTags, studio: initialStudio, mode: .scenes, clearSceneFilter: f == nil)
            case .markers:
                let savedSortStr = TabManager.shared.getReelsDefaultSort(for: .markers)
                let savedSort = StashDBViewModel.SceneMarkerSortOption(rawValue: savedSortStr ?? "") ?? .random
                let f = handedCriterion ? nil : TabManager.shared.getDefaultMarkerFilterId(for: .reels).flatMap { viewModel.savedFilters[$0] }
                selectedMarkerFilter = f
                applySettings(markerSortBy: savedSort, markerFilter: f, performer: initialPerformer, tags: initialTags, studio: initialStudio, mode: .markers, clearMarkerFilter: f == nil)
            case .previews:
                let savedSortStr = TabManager.shared.getReelsDefaultSort(for: .previews)
                let savedSort = StashDBViewModel.SceneSortOption(rawValue: savedSortStr ?? "") ?? .random
                let f = handedCriterion ? nil : TabManager.shared.getDefaultPreviewFilterId(for: .reels).flatMap { viewModel.savedFilters[$0] }
                selectedPreviewFilter = f
                applySettings(previewSortBy: savedSort, previewFilter: f, performer: initialPerformer, tags: initialTags, studio: initialStudio, mode: .previews, clearPreviewFilter: f == nil)
            case .clips:
                let savedSortStr = TabManager.shared.getReelsDefaultSort(for: .clips)
                let savedSort = StashDBViewModel.ImageSortOption(rawValue: savedSortStr ?? "") ?? .random
                let f = handedCriterion ? nil : TabManager.shared.getDefaultClipFilterId(for: .reels).flatMap { viewModel.savedFilters[$0] }
                reelsClipImageFilters.selectedFilter = f
                applySettings(clipSortBy: savedSort, clipFilter: f, performer: initialPerformer, tags: initialTags, studio: initialStudio, mode: .clips, clearClipFilter: f == nil)
            case .pics:
                applyReelsPicsNavigation(performer: initialPerformer, tags: initialTags, studio: initialStudio)
                return true
            }
            reelsSyncFilterSheetPresetAndLiveChips(savedFilters: viewModel.savedFilters)
            isInitialized = true
            return true
        }

        if targetModeStr != nil {
            if reelsMode == .pics {
                // Mode-only handoff: normal Pics bootstrap (with default filter). Criterion
                // deep-links are handled above via `applyReelsPicsNavigation`.
                if selectedPerformer != nil || !selectedTags.isEmpty || selectedStudio != nil {
                    applyReelsPicsNavigation(performer: selectedPerformer, tags: selectedTags, studio: selectedStudio)
                } else {
                    bootstrapReelsPicsFiltersIfNeeded()
                    reelsPicsFilters.refetchImages(viewModel: reelsPicsViewModel, initial: true)
                    isInitialized = true
                }
            } else {
                isInitialized = true
            }
            return true
        }

        return false
    }

    /// Apply performer/tag/studio criteria to Feeds → Pics and fetch immediately.
    /// Deep-links drop the session's filter and start from the Settings default, like every
    /// other Feeds view; the handed criteria narrow it.
    func applyReelsPicsNavigation(performer: ScenePerformer?, tags: [Tag], studio: SceneStudio? = nil) {
        reelsMode = .pics
        selectedPerformer = performer
        selectedTags = tags
        selectedStudio = studio

        if let raw = sessionSortRaw(for: .pics),
           let opt = StashDBViewModel.ImageSortOption(rawValue: raw) {
            reelsPicsFilters.selectedSortOption = opt
        } else if let def = TabManager.shared.getReelsDefaultSort(for: .pics),
                  let opt = StashDBViewModel.ImageSortOption(rawValue: def) {
            reelsPicsFilters.selectedSortOption = opt
        }

        // Drop the session's filter. A handed performer / tag / studio stands alone, like in the
        // other Feeds views: the Settings default filter would hide that performer's pictures.
        let handedCriterion = performer != nil || !tags.isEmpty || studio != nil
        reelsPicsFilters.suppressSettingsDefaultFilter = handedCriterion
        reelsPicsFilters.catalogPresetRowSelection = ""
        reelsPicsFilters.clearLiveChipsOnly()
        reelsPicsFilters.selectedFilter = handedCriterion ? nil : TabManager.shared.getDefaultFilterId(for: .images)
            .flatMap { viewModel.savedFilters[$0] ?? reelsPicsViewModel.savedFilters[$0] }
        reelsPicsViewModel.currentImageFilter = nil
        reelsPicsViewModel.imagePerformerIdFilter = performer?.id
        reelsPicsFilters.liveFilterTagIds = tags.map(\.id)
        reelsPicsFilters.liveFilterStudioIds = studio.map { [$0.id] } ?? []
        reelsPicsApplyHandedCriteria(onTopOf: reelsPicsFilters.selectedFilter)
        saveSessionState(for: .pics)

        reelsPicsFilters.refetchImages(viewModel: reelsPicsViewModel, initial: true)
        reelsSyncFilterSheetPresetAndLiveChips(savedFilters: viewModel.savedFilters)
        isInitialized = true
    }

    /// Session / Settings defaults for embedded Images 1/row (Pics).
    func bootstrapReelsPicsFiltersIfNeeded() {
        // The Settings default applies to a criterion hand-off too — it is the baseline every
        // Feeds view starts from; the performer / tag / studio only narrows it further.
        reelsPicsFilters.suppressSettingsDefaultFilter = false
        if let fid = sessionFilterId(for: .pics) {
            reelsPicsFilters.selectedFilter = viewModel.savedFilters[fid] ?? reelsPicsViewModel.savedFilters[fid]
        } else if let defId = TabManager.shared.getDefaultFilterId(for: .images) {
            reelsPicsFilters.selectedFilter = viewModel.savedFilters[defId] ?? reelsPicsViewModel.savedFilters[defId]
        }
        if let raw = sessionSortRaw(for: .pics),
           let opt = StashDBViewModel.ImageSortOption(rawValue: raw) {
            reelsPicsFilters.selectedSortOption = opt
        } else if let def = TabManager.shared.getReelsDefaultSort(for: .pics),
                  let opt = StashDBViewModel.ImageSortOption(rawValue: def) {
            reelsPicsFilters.selectedSortOption = opt
        }
        reelsPicsViewModel.imagePerformerIdFilter = selectedPerformer?.id
        reelsPicsFilters.liveFilterTagIds = selectedTags.map(\.id)
        reelsPicsFilters.liveFilterStudioIds = selectedStudio.map { [$0.id] } ?? []
        if !selectedTags.isEmpty || selectedStudio != nil {
            reelsPicsApplyHandedCriteria(onTopOf: reelsPicsFilters.selectedFilter)
        }
        saveSessionState(for: .pics)
    }

    func handleOnAppear() {
        ReelsPlayerRegistry.resumePlayback()
        reelsClipImageFilters.externalRefetchClips = { vm in
            refetchReelsClipsFromModel(vm)
        }

        ReelsSessionRAM.clearLegacyUserDefaultsIfNeeded()
        if let kind = reelsFeedKind(for: reelsMode) {
            viewModel.setActiveReelsFeed(kind)
        }

        // 0. Guard against rotation-triggered onAppear
        if isRotating {
            isRotating = false
            return
        }

        if viewModel.savedFilters.isEmpty {
            viewModel.fetchSavedFilters()
        }

        if applyPendingReelsNavigationFromCoordinator() {
            // Deep-link path runs its own fetch cycle — release the bootstrap guard
            // so the follow-up onAppear can complete normal initialization.
            isBootstrapping = false
            return
        }

        restoreSessionCriteria()
        let restoredCriterionOverlay = hasActiveCriterionOverlay

        // After the first full setup, re-onAppear must NOT re-run session restore /
        // autoSelectFirstItem (that reset scroll). Just resume autoplay + seek.
        if isInitialized {
            reelsResumePlaybackAfterReturn()
            return
        }

        // A bootstrap pass is already running (multi-onAppear remount) — let it finish
        // instead of issuing a duplicate initial fetch that resets the feed mid-mount.
        guard !isBootstrapping else { return }
        isBootstrapping = true

        let restartFromTop = shouldRestartFeedFromTop

        if !restartFromTop {
            restoreSessionRandomSeedIfAvailable()
        }

        // Restore session sort/filter for the current mode (prevents resetting to defaults on tab return)
        switch reelsMode {
        case .scenes:
            if let raw = sessionSortRaw(for: .scenes), let opt = StashDBViewModel.SceneSortOption(rawValue: raw) {
                selectedSortOption = opt
            }
            if let fid = sessionFilterId(for: .scenes) {
                selectedFilter = viewModel.savedFilters[fid]
            }
        case .markers:
            if let raw = sessionSortRaw(for: .markers), let opt = StashDBViewModel.SceneMarkerSortOption(rawValue: raw) {
                selectedMarkerSortOption = opt
            }
            if let fid = sessionFilterId(for: .markers) {
                selectedMarkerFilter = viewModel.savedFilters[fid]
            }
        case .clips:
            if let raw = sessionSortRaw(for: .clips), let opt = StashDBViewModel.ImageSortOption(rawValue: raw) {
                reelsClipImageFilters.selectedSortOption = opt
            }
            if let fid = sessionFilterId(for: .clips) {
                reelsClipImageFilters.selectedFilter = viewModel.savedFilters[fid]
            }
        case .previews:
            if let raw = sessionSortRaw(for: .previews), let opt = StashDBViewModel.SceneSortOption(rawValue: raw) {
                selectedSortOption = opt
            }
            if let fid = sessionFilterId(for: .previews) {
                selectedPreviewFilter = viewModel.savedFilters[fid]
            }
        case .pics:
            bootstrapReelsPicsFiltersIfNeeded()
        }
        // The restored filter has to reach the sheet's criteria document too — this path set
        // the selection without any sheet sync, so the sheet showed the filter's name with
        // every condition on "Any".
        reelsLoadCriteriaDocumentIfEmpty(for: reelsMode, savedFilters: viewModel.savedFilters)

        // Tab-bar icon → start of feed. Normal appear → restore last scroll position.
        if restartFromTop {
            pendingRestoreId = nil
            currentVisibleSceneId = nil
            clearSavedPosition(for: reelsMode)
            ReelsSessionRAM.setString(nil, forKey: reelsPlaybackCheckpointKey(for: reelsMode))
            if let kind = seedKind(for: reelsMode) {
                viewModel.refreshRandomSeed(for: kind)
                persistSessionRandomSeed(for: reelsMode)
            }
        } else {
            // IMPORTANT: Restore sort/filter BEFORE scroll position (Clips Created sorting).
            restorePositionIfAvailable(for: reelsMode, forceIfPrefixMismatch: false)
            beginPagedRestoreIfNeeded()
            autoSelectFirstItem()
        }
        
        // 1. Initialize reelsMode ONLY if current mode is disabled in settings
        let enabledTypes = tabManager.enabledReelsModes
        var currentEffectiveMode = reelsMode
        if !enabledTypes.contains(reelsMode.toModeType) {
            if let first = enabledTypes.first {
                currentEffectiveMode = ReelsMode(from: first)
                reelsMode = currentEffectiveMode
            }
        }

        let isCurrentlyEmpty: Bool = {
                switch reelsMode {
                case .scenes: return viewModel.scenes.isEmpty
                case .markers: return viewModel.sceneMarkers.isEmpty
                case .clips: return viewModel.clips.isEmpty
                case .previews: return viewModel.previews.isEmpty
                case .pics: return false
                }
            }()

            if isCurrentlyEmpty && !restartFromTop && !restoredCriterionOverlay {
                // Priority 2: Try to apply default filter
                let defaultId: String? = {
                    switch reelsMode {
                    case .scenes: return TabManager.shared.getDefaultFilterId(for: .reels)
                    case .markers: return TabManager.shared.getDefaultMarkerFilterId(for: .reels)
                    case .clips: return TabManager.shared.getDefaultClipFilterId(for: .reels)
                    case .previews: return TabManager.shared.getDefaultPreviewFilterId(for: .reels)
                    case .pics: return TabManager.shared.getDefaultFilterId(for: .images)
                    }
                }()
                    
                let hasFiltersArrived = !viewModel.savedFilters.isEmpty
                
                if defaultId != nil, !hasFiltersArrived {
                    // Wait for onChange(of: viewModel.savedFilters) to trigger applySettings.
                } else {
                    // Filters are ready OR no default filter is configured
                    var initialSceneFilter = selectedFilter
                    var initialMarkerFilter = selectedMarkerFilter
                    switch reelsMode {
                    case .scenes:
                        if initialSceneFilter == nil, let defId = defaultId, !restoredCriterionOverlay {
                            initialSceneFilter = viewModel.savedFilters[defId]
                        }
                    case .markers:
                        if initialMarkerFilter == nil, let defId = defaultId, !restoredCriterionOverlay {
                            initialMarkerFilter = viewModel.savedFilters[defId]
                        }
                    default:
                        if initialSceneFilter == nil, let defId = defaultId, !restoredCriterionOverlay {
                            initialSceneFilter = viewModel.savedFilters[defId]
                        }
                    }
                    
                    // Load saved sort for current mode
                    let currentModeType = reelsMode.toModeType
                    let savedSortStr = TabManager.shared.getReelsDefaultSort(for: currentModeType)
                    
                    // Apply based on mode
                    switch reelsMode {
                    case .scenes:
                        let savedSort = StashDBViewModel.SceneSortOption(rawValue: savedSortStr ?? "") ?? .random
                        selectedSortOption = savedSort
                        applySettings(sortBy: savedSort, sceneFilter: initialSceneFilter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio)
                    case .markers:
                        let savedSort = StashDBViewModel.SceneMarkerSortOption(rawValue: savedSortStr ?? "") ?? .random
                        selectedMarkerSortOption = savedSort
                        applySettings(markerSortBy: savedSort, markerFilter: initialMarkerFilter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio)
                    case .clips:
                        // Fetched via `ensureReelsClipsLoaded()` below (also covers warm remounts).
                        break
                    case .previews:
                        let savedSort = StashDBViewModel.SceneSortOption(rawValue: savedSortStr ?? "") ?? .random
                        selectedSortOption = savedSort
                        var prevFilter = selectedPreviewFilter
                        if prevFilter == nil, let defId = defaultId, !restoredCriterionOverlay {
                            prevFilter = viewModel.savedFilters[defId]
                        }
                        selectedPreviewFilter = prevFilter
                        applySettings(previewSortBy: savedSort, previewFilter: prevFilter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio)
                    case .pics:
                        bootstrapReelsPicsFiltersIfNeeded()
                    }
                    reelsSyncFilterSheetPresetAndLiveChips(savedFilters: viewModel.savedFilters)
                }
            } else if reelsMode == .pics, !restartFromTop {
                bootstrapReelsPicsFiltersIfNeeded()
                // Remount recreates the Pics VM — refetch when the warm scene VM has no pics list.
                if reelsPicsViewModel.allImages.isEmpty {
                    reelsPicsFilters.refetchImages(viewModel: reelsPicsViewModel, initial: true)
                }
            }

        if restartFromTop {
            refetchCurrentReelsModeFromTop()
        } else if restoredCriterionOverlay {
            syncFeedToCriterionOverlay()
        } else if reelsMode == .clips, !isWarmFeed(for: .clips) {
            ensureReelsClipsLoaded(rerollRandom: false)
        }

        persistSessionReelsMode()
        isInitialized = true
        clearRestartFeedFromTopFlag()
        if reelsMode != .pics, !isListEmpty {
            activateFeed()
        }
    }

    func handleModeChange(from oldValue: ReelsMode, to newValue: ReelsMode) {
        // When switching sub-tabs always pause immediately. Autoplay for the new *video*
        // mode is restored below; Pics embeds ImagesView and must not keep clip audio.
        persistSessionReelsMode(newValue)
        currentItemIsPlaying = false
        ReelsPlayerRegistry.pauseAll()
        NotificationCenter.default.post(name: .reelsPauseAllPlayers, object: nil)
        isMediaZoomed = false
        isUserScrollingReels = false
        feedActivationGeneration += 1

        if let kind = reelsFeedKind(for: newValue) {
            viewModel.abandonInactiveReelsFeeds(keeping: kind)
        } else {
            viewModel.setActiveReelsFeed(nil)
        }

        if skipNextReelsModeSessionRestore {
            skipNextReelsModeSessionRestore = false
            if newValue == .pics {
                NotificationCenter.default.post(name: .reelsTeardownAllPlayers, object: nil)
                currentVisibleSceneId = nil
            } else if !isListEmpty {
                activateFeed()
            }
            return
        }

        // Persist old mode position before clearing the active id (Pics teardown).
        saveCurrentPositionIfPossible(for: oldValue)

        if newValue == .pics {
            // Active row's `onDisappear` skips `cleanupPlayer` while still "active", so force
            // teardown and clear identity — otherwise Clips keep playing under Pics.
            NotificationCenter.default.post(name: .reelsTeardownAllPlayers, object: nil)
            currentVisibleSceneId = nil
        }

        restorePositionIfAvailable(for: newValue, forceIfPrefixMismatch: true)

        // An id from the old feed must not survive into the new one: `.scrollPosition(id:)`
        // stalls on a target that is not in the list, which is the black first item that
        // only recovers once the user scrolls. `autoSelectFirstItem` picks the new feed's
        // first item as soon as its data is in.
        if let expected = expectedPrefix(for: newValue),
           let current = currentVisibleSceneId,
           !current.hasPrefix(expected + "-") {
            currentVisibleSceneId = nil
        }

        beginPagedRestoreIfNeeded()

        // Restore session sort/filter (prefer session over defaults). With a performer / tag /
        // studio handed over from a detail page, no saved filter comes back on a mode switch:
        // the default filter would hide that performer's videos.
        let criterionOverlay = selectedPerformer != nil || !selectedTags.isEmpty || selectedStudio != nil
        switch newValue {
        case .scenes:
            let sortRaw = sessionSortRaw(for: .scenes) ?? TabManager.shared.getReelsDefaultSort(for: .scenes) ?? ""
            selectedSortOption = StashDBViewModel.SceneSortOption(rawValue: sortRaw) ?? selectedSortOption
            let defaultId = TabManager.shared.getDefaultFilterId(for: .reels)
            let fid = criterionOverlay ? nil : sessionFilterId(for: .scenes) ?? defaultId
            let f = fid != nil ? viewModel.savedFilters[fid!] : nil
            selectedFilter = f
        case .markers:
            let sortRaw = sessionSortRaw(for: .markers) ?? TabManager.shared.getReelsDefaultSort(for: .markers) ?? ""
            selectedMarkerSortOption = StashDBViewModel.SceneMarkerSortOption(rawValue: sortRaw) ?? selectedMarkerSortOption
            let defaultId = TabManager.shared.getDefaultMarkerFilterId(for: .reels)
            let fid = criterionOverlay ? nil : sessionFilterId(for: .markers) ?? defaultId
            let f = fid != nil ? viewModel.savedFilters[fid!] : nil
            selectedMarkerFilter = f
        case .clips:
            let sortRaw = sessionSortRaw(for: .clips) ?? TabManager.shared.getReelsDefaultSort(for: .clips) ?? ""
            reelsClipImageFilters.selectedSortOption = StashDBViewModel.ImageSortOption(rawValue: sortRaw) ?? reelsClipImageFilters.selectedSortOption
            let defaultId = TabManager.shared.getDefaultClipFilterId(for: .reels)
            let fid = criterionOverlay ? nil : sessionFilterId(for: .clips) ?? defaultId
            reelsClipImageFilters.selectedFilter = (fid != nil ? viewModel.savedFilters[fid!] : nil)
        case .previews:
            let sortRaw = sessionSortRaw(for: .previews) ?? TabManager.shared.getReelsDefaultSort(for: .previews) ?? ""
            selectedSortOption = StashDBViewModel.SceneSortOption(rawValue: sortRaw) ?? selectedSortOption
            let defaultId = TabManager.shared.getDefaultPreviewFilterId(for: .reels)
            let fid = criterionOverlay ? nil : sessionFilterId(for: .previews) ?? defaultId
            selectedPreviewFilter = (fid != nil ? viewModel.savedFilters[fid!] : nil)
        case .pics:
            bootstrapReelsPicsFiltersIfNeeded()
        }

        reelsSyncFilterSheetPresetAndLiveChips(for: newValue, savedFilters: viewModel.savedFilters)

        if newValue == .pics {
            bootstrapReelsPicsFiltersIfNeeded()
            reelsPicsFilters.refetchImages(viewModel: reelsPicsViewModel, initial: true)
            return
        }

        if isWarmFeed(for: newValue) {
            pendingFeedActivation = true
            activateFeed()
            return
        }

        pendingFeedActivation = true

        switch newValue {
        case .markers:
            applySettings(markerSortBy: selectedMarkerSortOption, markerFilter: selectedMarkerFilter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio, mode: newValue, clearMarkerFilter: criterionOverlay)
        case .scenes:
            applySettings(sortBy: selectedSortOption, sceneFilter: selectedFilter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio, mode: newValue, clearSceneFilter: criterionOverlay)
        case .clips:
            applySettings(clipSortBy: reelsClipImageFilters.selectedSortOption, clipFilter: reelsClipImageFilters.selectedFilter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio, mode: newValue, clearClipFilter: criterionOverlay)
        case .previews:
            applySettings(previewSortBy: selectedSortOption, previewFilter: selectedPreviewFilter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio, mode: newValue, clearPreviewFilter: criterionOverlay)
        case .pics:
            break
        }
    }
}

#endif
