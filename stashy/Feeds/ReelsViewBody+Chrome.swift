#if !os(tvOS)
//
//  ReelsViewBody+Chrome.swift
//  stashy
//

import SwiftUI
import AVFoundation
import Combine
import AetherEngine

extension ReelsViewBody {
    // Extracted binding to help the Swift compiler with type-checking
    // Native scroll binding
    var scrollPositionBinding: Binding<String?> {
        Binding<String?>(
            get: { currentVisibleSceneId },
            set: { newValue in
                if newValue != currentVisibleSceneId {
                    AppLog.debug("🎬 RS: scrollPosition → \(newValue ?? "nil") (was \(currentVisibleSceneId ?? "nil"), scrolling=\(isUserScrollingReels))")
                }
                currentVisibleSceneId = newValue
            }
        )
    }

    /// True while paging may rewrite `scrollPosition` before the snap finishes (defer next row player setup).
    /// Excludes `.tracking` so a touch without drag does not pause the current clip or clear `isPlaybackActive`.
    func reelsScrollDelaysPagingIdentityDrift(_ phase: ScrollPhase) -> Bool {
        switch phase {
        case .idle, .tracking:
            return false
        case .interacting, .decelerating, .animating:
            return true
        @unknown default:
            return true
        }
    }

    /// Anything that needs the chrome on screen: a menu / overlay in the row, a sheet or an alert.
    var reelsChromeAutoHideBlocked: Bool {
        isMenuOpen
            || showStashSyncSheet
            || feedsMarkerDraft != nil
            || showReelsSceneFilterSheet
            || reelsClipImageFilters.showFilterSortSheet
            || tagEditorTarget != nil
            || performerPickerItem != nil
            || showDeleteConfirmation
            || showReelsSceneSaveAsAlert
            || showReelsSceneRenameAlert
            || showReelsSceneDeleteAlert
            || reelsClipImageFilters.showSaveAsCatalogPresetAlert
            || reelsClipImageFilters.showRenameCatalogPresetAlert
            || reelsClipImageFilters.showDeleteCatalogPresetAlert
    }

    /// Short-video style: the section chrome fades out when a finger starts paging and stays out
    /// while watching — only a tap on the media (or a menu / sheet / mode switch) brings it back.
    /// Only a user drag (`.interacting`) hides it — auto-advance and the Mac arrow keys animate the
    /// scroll too, and must not hide the chrome. Pics follows `CatalogChromeCollapse` instead.
    /// The tab bar is left alone: toggling it mid-page resizes the feed and drifts `scrollPosition`.
    func reelsUpdateChromeAutoHide(for phase: ScrollPhase) {
        guard phase == .interacting, reelsMode != .pics, !reelsChromeAutoHideBlocked, !isChromeScrollHidden else { return }
        isChromeScrollHidden = true
    }

    /// Shows the chrome again; returns whether it had been hidden by scrolling.
    @discardableResult
    func reelsRevealChromeAfterScroll() -> Bool {
        // Pics takes its hidden state from the shared scroll state, which must come back with it.
        if reelsMode == .pics { CatalogChromeCollapse.shared.reveal() }
        guard isChromeScrollHidden else { return false }
        isChromeScrollHidden = false
        return true
    }

    /// Lookup without remapping the entire feed list (chrome reads this every body pass).
    struct TimeBarAccessoryKey: Equatable {
        var showsBar: Bool
        var isUIVisible: Bool
    }

    var reelsTimeBarAccessoryKey: TimeBarAccessoryKey {
        let item = currentVisibleReelItem
        return TimeBarAccessoryKey(
            showsBar: reelsMode != .pics && item != nil && item?.isAnimated == false,
            isUIVisible: isUIVisible
        )
    }

    var currentVisibleReelItem: ReelItemData? {
        guard let id = currentVisibleSceneId else { return nil }
        switch reelsMode {
        case .scenes:
            let raw = id.hasPrefix("scene-") ? String(id.dropFirst("scene-".count)) : id
            return viewModel.scenes.first(where: { $0.id == raw }).map { .scene($0) }
        case .markers:
            let raw = id.hasPrefix("marker-") ? String(id.dropFirst("marker-".count)) : id
            return viewModel.sceneMarkers.first(where: { $0.id == raw }).map { .marker($0) }
        case .clips:
            let raw = id.hasPrefix("clip-") ? String(id.dropFirst("clip-".count)) : id
            return viewModel.clips.first(where: { $0.id == raw }).map { .clip($0) }
        case .previews:
            let raw = id.hasPrefix("preview-") ? String(id.dropFirst("preview-".count)) : id
            return viewModel.previews.first(where: { $0.id == raw }).map { .preview($0) }
        case .pics:
            return nil
        }
    }

    /// Kein Server / Verbindungsfehler / Laden: untere Capsule- & Scrubber-Leiste ausblenden (wie Pics).
    var reelsBottomChromeSuppressed: Bool {
        if reelsMode == .pics { return true }
        if isListEmpty { return true }
        return configManager.activeConfig == nil
    }

    /// Voller Rand-zu-Rand-Modus nur für den eigentlichen Reels-Player. Bei leerer Liste + Laden/Fehler
    /// bleibt die System-Safe-Area aktiv, damit zentrierte States (`ConnectionErrorView`, Loading)
    /// mit der oberen `safeAreaInset`-Nav-Leiste fluchten und nicht „nach oben rutschen“.
    var reelsPremiumContentSafeAreaRegions: SafeAreaRegions {
        if reelsMode == .pics { return [] }
        if isListEmpty { return [] }
        return .all
    }


    /// Match expanding-dock menu chrome.
    private var reelsTopChromePillHeight: CGFloat { StashyExpandingDock.activeHeight }

    /// Section chrome: mode pills · StashSync/Settings trailing.
    /// Criterion chips + O/Rating sit outside the bar (over the feed).
    @ViewBuilder
    func reelsNavBar(currentItem: ReelItemData?) -> some View {
        // O-Counter / Rating live in the info overlay next to mute/play; this row only carries chips.
        let showsRateChrome = false
        let hasActiveCriterionChips = selectedPerformer != nil || !selectedTags.isEmpty || selectedStudio != nil
        let showsCriterionRow = hasActiveCriterionChips
        let prefersBottom = StashyChromePlacement.prefersBottom

        VStack(spacing: 0) {
            if prefersBottom, showsCriterionRow {
                reelsCriterionAndRateRow(
                    currentItem: currentItem,
                    hasActiveCriterionChips: hasActiveCriterionChips,
                    showsRateChrome: showsRateChrome
                )
            }

            StashySectionChromeBar {
                HStack(spacing: 8) {
                    reelsModeDock
                        .frame(maxWidth: .infinity, alignment: .leading)

                    HStack(spacing: 6) {
                        #if !os(tvOS)
                        ReelsAIMotionPill(pillHeight: reelsTopChromePillHeight,
                                          isPicsMode: reelsMode == .pics)
                        #endif
                        // Delete sits left of the settings, for the item on screen (not in Pics,
                        // which deletes from its own image list). A marker deletes only itself.
                        if reelsMode != .pics, let currentItem, showsDelete(for: currentItem) {
                            reelsDeletePill(for: currentItem)
                        }
                        reelsSortMenu
                        reelsFilterSortPill
                    }
                    .fixedSize()
                }
                .frame(minHeight: reelsTopChromePillHeight)
                // The same air toward the content that `StashyTopNavNameDropdownRow` and the Home
                // breadcrumb give their rows (else Feeds sat 4 pt shorter). On the whole row, not
                // the mode dock alone: there it pushed the filter pill 2 pt below the dock chips.
                .padding(StashyChromePlacement.prefersBottom ? .top : .bottom, 4)
                .padding(.horizontal, StashyExpandingDock.edgePadding)
                .padding(.vertical, 6)
            }

            if !prefersBottom, showsCriterionRow {
                reelsCriterionAndRateRow(
                    currentItem: currentItem,
                    hasActiveCriterionChips: hasActiveCriterionChips,
                    showsRateChrome: showsRateChrome
                )
            }
        }
        .opacity(isUIVisible && !isChromeScrollHidden ? 1 : 0)
        // Slide towards the screen edge it sits on; Reduce Motion keeps the plain fade.
        .offset(y: isChromeScrollHidden && !reduceMotion
                 ? (prefersBottom ? StashyChromeAutoHide.slideDistance : -StashyChromeAutoHide.slideDistance)
                 : 0)
        .animation(.easeInOut(duration: 0.2), value: isUIVisible)
        .animation(StashyChromeAutoHide.animation(reduceMotion: reduceMotion), value: isChromeScrollHidden)
    }

    @ViewBuilder
    private func reelsCriterionAndRateRow(
        currentItem: ReelItemData?,
        hasActiveCriterionChips: Bool,
        showsRateChrome: Bool
    ) -> some View {
        HStack(spacing: 8) {
            if hasActiveCriterionChips {
                reelsCriterionChipsRow
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Spacer(minLength: 0)
            }

            if showsRateChrome {
                reelsRateChrome(currentItem: currentItem)
            }
        }
        .frame(minHeight: reelsTopChromePillHeight)
        .padding(.horizontal, StashyExpandingDock.edgePadding)
        .padding(.vertical, 6)
        .colorScheme(.dark)
    }

    /// Every enabled feed, as the Home library menu has its views: one native menu named after the
    /// open feed.
    private var reelsModeItems: [StashyNavMenuItem] {
        tabManager.enabledReelsModes.map { type in
            if type == .verticals {
                return StashyNavMenuItem(id: Self.verticalsDockID, title: type.defaultTitle, systemImage: type.icon)
            }
            let mode = ReelsMode(from: type)
            return StashyNavMenuItem(id: mode.rawValue, title: mode.toModeType.defaultTitle, systemImage: mode.icon)
        }
    }

    private var reelsModeSelectionID: String {
        reelsVerticals && reelsMode == .scenes ? Self.verticalsDockID : reelsMode.rawValue
    }

    @ViewBuilder
    private var reelsModeDock: some View {
        let items = reelsModeItems
        let current = items.first { $0.id == reelsModeSelectionID }
        Menu {
            Picker(tr("feed"), selection: Binding(
                get: { reelsModeSelectionID },
                set: { selectReelsDockEntry($0) }
            )) {
                ForEach(items, id: \.id) { item in
                    Label(item.title, systemImage: item.systemImage).tag(item.id)
                }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: current?.systemImage ?? reelsMode.icon)
                    .font(.system(size: 14, weight: .semibold))
                Text(current?.title ?? reelsMode.toModeType.defaultTitle)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 11, weight: .bold))
            }
            .foregroundStyle(Color.onAppTint)
            .padding(.horizontal, StashyExpandingDock.activeHorizontalPadding)
            .frame(height: StashyExpandingDock.activeHeight)
            .stashyChromeFill(shape: Capsule(style: .continuous), activeColor: appearanceManager.tintColor)
            .contentShape(Capsule(style: .continuous))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .stashyNeutralMenuItems()
        .fixedSize()
        .accessibilityLabel("\(tr("feed")), \(current?.title ?? reelsMode.toModeType.defaultTitle)")
        .accessibilityHint(tr("hint_chooses_which_feed_mode_to"))
    }

    private static let verticalsDockID = "Verticals"

    /// Dock tap. Verticals and Scenes share `reelsMode == .scenes`; switching between them swaps
    /// the scene criteria document, so each keeps its own filter (Verticals starts on portrait).
    private func selectReelsDockEntry(_ id: String) {
        if id == Self.verticalsDockID {
            guard !(reelsVerticals && reelsMode == .scenes) else { return }
            if reelsMode == .scenes {
                setReelsVerticals(true)
                reelsApplySceneLiveFromSheet()
            } else {
                reelsMode = .scenes
                // After the mode change has restored the Scenes session.
                DispatchQueue.main.async {
                    setReelsVerticals(true)
                    reelsApplySceneLiveFromSheet()
                }
            }
            return
        }
        guard let mode = ReelsMode(rawValue: id) else { return }
        if reelsVerticals {
            setReelsVerticals(false)
            if mode == .scenes, reelsMode == .scenes {
                reelsApplySceneLiveFromSheet()
                return
            }
        }
        guard mode != reelsMode else { return }
        reelsMode = mode
    }

    private func setReelsVerticals(_ on: Bool) {
        guard on != reelsVerticals else { return }
        let current = reelsCriteriaDocument.objectFilter
        if on {
            reelsParkedSceneCriteria = current
            reelsParkedSceneFilter = selectedFilter
            if !reelsVerticalsVisited {
                reelsVerticalsVisited = true
                reelsParkedVerticalFilter = TabManager.shared.getDefaultVerticalFilterId(for: .reels)
                    .flatMap { viewModel.savedFilters[$0] }
                reelsParkedVerticalCriteria = reelsParkedVerticalFilter?.filterDict ?? [:]
            }
            selectedFilter = reelsParkedVerticalFilter
            reelsCriteriaDocument.load(reelsParkedVerticalCriteria)
        } else {
            reelsParkedVerticalCriteria = current
            reelsParkedVerticalFilter = selectedFilter
            selectedFilter = reelsParkedSceneFilter
            reelsCriteriaDocument.load(reelsParkedSceneCriteria)
        }
        reelsVerticals = on
    }

    @ViewBuilder
    private var reelsCriterionChipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if let performer = selectedPerformer {
                    Button(action: { applyClearPerformerOnly() }) {
                        HStack(spacing: StashyExpandingDock.iconLabelSpacing) {
                            Image(systemName: "xmark")
                                .font(.system(size: 11, weight: .bold))
                            Text(performer.name)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                        }
                        .foregroundColor(.white.opacity(StashyExpandingDock.inactiveIconOpacity))
                        .modifier(StashyChromePillStyle(height: reelsTopChromePillHeight))
                    }
                    .buttonStyle(.plain)
                }

                if let studio = selectedStudio {
                    Button(action: { applyClearStudioOnly() }) {
                        HStack(spacing: StashyExpandingDock.iconLabelSpacing) {
                            Image(systemName: "xmark")
                                .font(.system(size: 11, weight: .bold))
                            Text(studio.name)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                        }
                        .foregroundColor(.white.opacity(StashyExpandingDock.inactiveIconOpacity))
                        .modifier(StashyChromePillStyle(height: reelsTopChromePillHeight))
                    }
                    .buttonStyle(.plain)
                }

                ForEach(selectedTags) { tag in
                    Button(action: {
                        var newTags = selectedTags
                        newTags.removeAll { $0.id == tag.id }
                        applyTagsChange(newTags)
                    }) {
                        HStack(spacing: StashyExpandingDock.iconLabelSpacing) {
                            Image(systemName: "xmark")
                                .font(.system(size: 11, weight: .bold))
                            Text("#\(tag.name)")
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                        }
                        .foregroundColor(.white.opacity(StashyExpandingDock.inactiveIconOpacity))
                        .modifier(StashyChromePillStyle(height: reelsTopChromePillHeight))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    /// "Name - Title" on one line, plain text. Name applies the performer filter.
    @ViewBuilder
    /// Performer und Titel untereinander — nebeneinander mit "-" war der Titel
    /// bei längeren Namen fast immer abgeschnitten.
    private func reelsNameTitleLine(item: ReelItemData) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            let performers = item.performers
            let showsAddPerformer = appearanceManager.isEditModeEnabled
            if performers.count == 1, !showsAddPerformer, let performer = performers.first {
                reelsPerformerNameButton(performer)
            } else if performers.count > 1 || showsAddPerformer {
                // Alle Performer wie in Pics ("A & B"); bei vielen scrollt die Zeile,
                // `.id` setzt den Scroll-Offset pro Item zurück. Das "+" hängt am Ende.
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(Array(performers.enumerated()), id: \.element.id) { idx, performer in
                            reelsPerformerNameButton(performer)
                            if idx < performers.count - 1 {
                                Text("&")
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundColor(.white.opacity(0.75))
                            }
                        }
                        if showsAddPerformer {
                            AddPerformerPlusButton { openPerformerEditor(for: item) }
                                .padding(.leading, performers.isEmpty ? 0 : 4)
                        }
                    }
                    // Room for the 44 pt hit area; the negative padding below gives the
                    // layout height back so the title doesn't move.
                    .padding(.vertical, AddPerformerPlusButton.hitInset)
                }
                .padding(.vertical, -AddPerformerPlusButton.hitInset)
                .id(item.id)
            }
            reelsTitleText(item: item)
        }
    }

    private func reelsPerformerNameButton(_ performer: ScenePerformer) -> some View {
        Button(action: { applyPerformerFilter(performer) }) {
            Text(performer.name)
                .font(.subheadline.weight(.bold))
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .foregroundColor(.white)
                .lineLimit(1)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tr("action_filter_by_arg", performer.name))
    }

    /// Overlapping avatars for every performer (same stacking as the Pics header).
    /// Up to three fit; with more the stack scrolls horizontally, reset per item.
    @ViewBuilder
    private func reelsPerformerAvatarStack(item: ReelItemData) -> some View {
        let performers = item.performers
        let size = StashyExpandingDock.circleSize
        let overlap: CGFloat = 10
        let visibleCount = min(performers.count, 3)
        // +4 leaves room for the 2pt ring the ScrollView would otherwise clip.
        let stackWidth = size + CGFloat(visibleCount - 1) * (size - overlap) + 4
        // Clips (and Pics) are image feeds — open the Images tab, not Galleries/Scenes.
        let initialTab: PerformerDetailView.DetailTab? = (reelsMode == .clips || reelsMode == .pics) ? .images : nil
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: -overlap) {
                ForEach(performers) { performer in
                    NavigationLink(
                        destination: PerformerDetailView(
                            performer: performer.toPerformer(),
                            initialTab: initialTab
                        )
                    ) {
                        performerThumbnail(performer)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(performer.name)
                }
            }
            .padding(2)
        }
        .scrollDisabled(performers.count <= visibleCount)
        .frame(width: stackWidth, height: size + 4)
        .id(item.id)
    }

    @ViewBuilder
    private func reelsTitleText(item: ReelItemData) -> some View {
        if let title = item.title, !title.isEmpty {
            if let scene = item.titleLinkScene {
                // Read when the page opens, not when this row was drawn.
                let scrubber = scrubberState
                let isCurrent = item.id == currentVisibleSceneId
                NavigationLink(destination: LazyView {
                    let live: Double? = isCurrent ? scrubber.time : nil
                    return SceneDetailView(scene: item.titleLinkScene(livePosition: live) ?? scene, autoPlay: item.titleLinkAutoPlays(livePosition: live), autoPlayStartAt: item.titleLinkStartAt)
                }) {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                        .foregroundColor(.white.opacity(0.85))
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
            } else {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .foregroundColor(.white.opacity(0.85))
                    .lineLimit(1)
            }
        }
    }

    private func showsDelete(for item: ReelItemData) -> Bool {
        switch item {
        case .scene, .preview: return showsSceneDeleteActions
        case .marker, .clip: return showsDeleteActions
        }
    }

    /// O count and rating. Scenes may be rated by every account, images only by editors.
    @ViewBuilder
    private func reelsRateChrome(currentItem: ReelItemData?) -> some View {
        if case .clip? = currentItem, !ServerAccess.current.canEdit {
            EmptyView()
        } else {
            reelsRateButtons(currentItem: currentItem)
        }
    }

    private func reelsRateButtons(currentItem: ReelItemData?) -> some View {
        let oCounter = currentItem?.oCounter ?? 0
        let rating100 = currentItem?.rating100 ?? 0
        let stars = max(0, min(5, Int(round(Double(rating100) / 20.0))))

        return HStack(spacing: 8) {
            Button {
                if let item = currentItem {
                    handleOCounterChange(item: item, newCount: oCounter + 1)
                }
            } label: {
                VStack(spacing: 2) {
                    Image(systemName: oCounter > 0 ? AppearanceManager.shared.oCounterIconFilled : AppearanceManager.shared.oCounterIcon)
                        .font(.system(size: StashyExpandingDock.iconSize, weight: .semibold))
                        .foregroundColor(.white.opacity(oCounter > 0 ? 1.0 : StashyExpandingDock.inactiveIconOpacity))
                    Text("\(oCounter)")
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(.white.opacity(StashyExpandingDock.inactiveIconOpacity))
                }
                .opacity(currentItem == nil ? 0.35 : 1.0)
                .modifier(StashyChromePillStyle(height: StashyExpandingDock.stackedButtonSize, width: StashyExpandingDock.stackedButtonSize, hashtagColors: true))
            }
            .buttonStyle(.plain)
            .disabled(currentItem == nil)
            .accessibilityLabel(tr("o_count"))
            .oCounterRemovalMenu(
                count: oCounter,
                onRemoveOne: {
                    if let item = currentItem {
                        handleOCounterChange(item: item, newCount: max(0, oCounter - 1), mutation: .decrement)
                    }
                },
                onReset: {
                    if let item = currentItem {
                        handleOCounterChange(item: item, newCount: 0, mutation: .reset)
                    }
                }
            )

            Group {
                if let item = currentItem {
                    Menu {
                        Button {
                            handleRatingChange(item: item, newRating: 0)
                        } label: {
                            HStack {
                                Text(tr("action_clear_rating"))
                                if stars == 0 { Image(systemName: "checkmark") }
                            }
                        }
                        Divider()
                        ForEach(1...5, id: \.self) { s in
                            Button {
                                handleRatingChange(item: item, newRating: s * 20)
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
                } else {
                    VStack(spacing: 2) {
                        Image(systemName: "star.fill")
                            .font(.system(size: StashyExpandingDock.iconSize, weight: .semibold))
                        Text("0")
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundColor(.white.opacity(0.35))
                    .modifier(StashyChromePillStyle(height: StashyExpandingDock.stackedButtonSize, width: StashyExpandingDock.stackedButtonSize, hashtagColors: true))
                }
            }
            .accessibilityLabel(tr("rating"))

            // Optional (Settings › Feeds): a marker at the current position of a whole scene.
            if tabManager.feedsAddMarkerButton, ServerAccess.current.canEdit, reelsMode == .scenes,
               case .scene(let scene)? = currentItem, currentItem?.playbackSegment == nil {
                Button {
                    resumesAfterMarkerSheet = currentItemIsPlaying
                    currentItemIsPlaying = false
                    feedsMarkerDraft = FeedsMarkerDraft(scene: scene, seconds: max(0, scrubberState.time))
                } label: {
                    Image(systemName: "plus.square.fill.on.square.fill")
                        .font(.system(size: StashyExpandingDock.iconSize, weight: .semibold))
                        .foregroundColor(.white.opacity(StashyExpandingDock.inactiveIconOpacity))
                        .modifier(StashyChromePillStyle(height: StashyExpandingDock.stackedButtonSize, width: StashyExpandingDock.stackedButtonSize, hashtagColors: true))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("action_add_marker"))
            }
        }
        .fixedSize()
    }

    /// Changes whenever the marker dots on the time bar have to be read again.
    var feedsMarkerDotsKey: String {
        "\(reelsMode.rawValue)|\(currentVisibleSceneId ?? "")|\(viewModel.scenes.count)|\(feedsMarkerRevision)"
    }

    func toggleFeedsMute() {
        isMuted.toggle()
        ScenePlayerMute.remember(isMuted)
    }

    // MARK: - Scrubber bar
    @ViewBuilder
    func reelsScrubberBar(currentItem: ReelItemData?) -> some View {
        if let item = currentItem {
            if item.isAnimated || FeedsScrubberAccessory.isAvailable {
                // GIFs don't have a scrubber; don't reserve scrubber space (it pushed the overlay too high).
                // From iOS 26.1 the bar lives in the tab bar's accessory slot instead.
                EmptyView()
            } else {
                IsolatedScrubberBar(
                    state: scrubberState,
                    isUIVisible: isUIVisible,
                    playPause: AetherTimeBarPlayPause(isPlaying: currentItemIsPlaying) { currentItemIsPlaying.toggle() },
                    mute: AetherTimeBarMute(isMuted: isMuted) { toggleFeedsMute() }
                )
            }
        }
    }

    /// Info overlay above the scrubber (performer/title + item hashtags + mute/play circles).
    @ViewBuilder
    func reelsInfoOverlay(currentItem: ReelItemData?) -> some View {
        let isVideo = currentItem.map { $0.videoURL != nil && !$0.isAnimated } ?? false
        // A tap hides every part but, for clips with "Keep Rating Visible", the rate pills.
        let hidesChrome = !isUIVisible
        let hidesRate = hidesChrome && !(keepsClipRatingVisible && reelsMode == .clips)
        VStack(alignment: .leading, spacing: 0) {
            if let item = currentItem {
                // Own row above the performer line — the circles used to sit inside it and
                // squeezed the title/tag column on narrow screens.
                // Avatar · (name - title / tags) on the leading side, the control stack trailing.
                HStack(alignment: .bottom, spacing: 8) {
                    HStack(alignment: .center, spacing: 10) {
                        if !item.performers.isEmpty {
                            reelsPerformerAvatarStack(item: item)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            reelsNameTitleLine(item: item)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .fullScreenChromeHidden(hidesChrome)
                    Spacer(minLength: 8)

                    // O-Counter · Rating side by side on the trailing edge; mute sits in the
                    // time bar beside play / pause.
                    VStack(alignment: .trailing, spacing: 8) {
                        if reelsMode != .pics {
                            reelsRateChrome(currentItem: item)
                                .fullScreenChromeHidden(hidesRate)
                        }

                        // Animated clips (GIF/WebP) have no player, but with continuous play on
                        // the button pauses the auto-advance, like it does for stills in Pics.
                        // Videos play and pause from the time bar; only an animated clip, which has
                        // no time bar, keeps a button here.
                        let pausesAdvance = item.isAnimated && TabManager.shared.reelsContinuousPlay
                        if !isVideo && pausesAdvance {
                            ChromePillIconButton(
                                systemImage: currentItemIsPlaying ? "pause.fill" : "play.fill",
                                enabled: true,
                                accessibilityLabel: currentItemIsPlaying ? tr("action_pause") : tr("action_play")
                            ) {
                                currentItemIsPlaying.toggle()
                            }
                            .fullScreenChromeHidden(hidesChrome)
                        }
                    }
                }
                .padding(.horizontal, StashyExpandingDock.edgePadding)

                // Hashtags on their own full-width row under the title/controls row —
                // the trailing button stack no longer squeezes them.
                let tags = item.tags
                // Tag Suggestion (stashy+, off by default) shares this row, so
                // it also has to exist for an untagged clip.
                let showsTagRow = !tags.isEmpty
                    || appearanceManager.isEditModeEnabled
                    || AITagSuggestionManager.shared.isActive
                Group {
                    if showsTagRow {
                        // "+" stays put at the leading edge; only the tags scroll.
                        HStack(spacing: 6) {
                            if appearanceManager.isEditModeEnabled {
                                Button {
                                    tagEditorTarget = item.aiTagTarget
                                } label: {
                                    // A bare symbol is shorter than a line
                                    // of text, which made this pill smaller
                                    // than the tag chips beside it.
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
                                        Button(action: {
                                            var newTags = selectedTags
                                            if newTags.contains(where: { $0.id == tag.id }) {
                                                newTags.removeAll { $0.id == tag.id }
                                            } else {
                                                newTags.append(tag)
                                            }
                                            applyTagsChange(newTags)
                                        }) {
                                            Text("#\(tag.name)")
                                                .font(.system(size: 12, weight: .semibold))
                                                .foregroundColor(.white.opacity(0.8))
                                                .padding(.horizontal, 9)
                                                .padding(.vertical, 4)
                                                .stashyGlass(shape: Capsule())
                                        }
                                        .buttonStyle(.plain)
                                        .contextMenu {
                                            let target = item.aiTagTarget
                                            if appearanceManager.isEditModeEnabled,
                                               tag.id != target.primaryTagId {
                                                Button(role: .destructive) {
                                                    removeTag(tag, from: target)
                                                } label: {
                                                    Label(tr("action_remove_tag"), systemImage: "trash")
                                                }
                                            }
                                        }
                                    }

                                    // Tag Suggestion (stashy+, off by default).
                                    AITagSuggestionBar(target: item.aiTagTarget) { _ in }
                                }
                            }
                            // Fresh identity per item: without it SwiftUI reuses the
                            // row and the next clip inherits however far the previous
                            // one was scrolled sideways.
                            .id(item.id)
                        }
                    } else {
                        Color.clear.opacity(0)
                    }
                }
                .frame(height: 24)
                .padding(.top, 8)
                .padding(.horizontal, StashyExpandingDock.edgePadding)
                .fullScreenChromeHidden(hidesChrome)
            }
        }
        .padding(.bottom, 0)
        .colorScheme(.dark)
        .animation(.easeInOut(duration: 0.2), value: isUIVisible)
        .allowsHitTesting(!isMenuOpen)
    }

    @ViewBuilder
    private func performerThumbnail(_ performer: ScenePerformer, size: CGFloat = StashyExpandingDock.circleSize) -> some View {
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
    private var reelsFilterSortFAB: some View {
        reelsFilterSortPill
    }

    private var reelsQuickFilterMenuActive: Bool {
        switch reelsMode {
        case .pics:
            return reelsPicsFilters.selectedFilter != nil || !reelsPicsFilters.catalogPresetRowSelection.isEmpty
        case .clips:
            return reelsClipImageFilters.selectedFilter != nil || !reelsClipImageFilters.catalogPresetRowSelection.isEmpty
        default:
            return false
        }
    }

    @ViewBuilder
    private var reelsQuickFilterPill: some View {
        let filtersModel: DetailLinkedImagesFilterModel = {
            switch reelsMode {
            case .pics: return reelsPicsFilters
            default: return reelsClipImageFilters
            }
        }()
        let filterSourceVM: StashDBViewModel = {
            if reelsMode == .pics {
                return reelsPicsViewModel.savedFilters.isEmpty ? viewModel : reelsPicsViewModel
            }
            return viewModel
        }()
        let serverFilters = filtersModel.sortedServerImageFilters(viewModel: filterSourceVM)
        let selection = filtersModel.catalogPresetRowSelection
        Menu {
            Button {
                applyReelsQuickFilterSelection("")
            } label: {
                HStack {
                    Text(tr("empty_filter"))
                    if selection.isEmpty && filtersModel.selectedFilter == nil {
                        Image(systemName: "checkmark")
                    }
                }
            }

            if !serverFilters.isEmpty {
                Section(tr("saved_filters")) {
                    ForEach(serverFilters) { filter in
                        Button {
                            applyReelsQuickFilterSelection(ListLivePresetTag.serverRow(filter.id))
                        } label: {
                            HStack {
                                Text(filter.name)
                                if selection == ListLivePresetTag.serverRow(filter.id)
                                    || (selection.isEmpty && filtersModel.selectedFilter?.id == filter.id) {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            }

            if !filtersModel.localCatalogPresets.isEmpty {
                Section(tr("presets")) {
                    ForEach(filtersModel.localCatalogPresets) { preset in
                        Button {
                            applyReelsQuickFilterSelection(ListLivePresetTag.localRow(preset.id))
                        } label: {
                            HStack {
                                Text(preset.name)
                                if selection == ListLivePresetTag.localRow(preset.id) {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.system(size: StashyExpandingDock.iconSize, weight: .semibold))
                .foregroundColor(
                    reelsQuickFilterMenuActive
                        ? appearanceManager.tintColor
                        : .white.opacity(StashyExpandingDock.inactiveIconOpacity)
                )
                .frame(width: StashyExpandingDock.iconSize, height: StashyExpandingDock.iconSize)
                .modifier(StashyChromePillStyle(height: reelsTopChromePillHeight, iconOnly: true))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tr("filter"))
        .accessibilityHint(tr("hint_chooses_saved_filter_or_preset"))
    }

    private func applyReelsQuickFilterSelection(_ rowId: String) {
        switch reelsMode {
        case .pics:
            reelsPicsFilters.refreshLocalPresets()
            // Prefer Pics VM; fall back to Reels VM for saved-filter lookup if Pics hasn't loaded yet.
            let filterSource = reelsPicsViewModel.savedFilters.isEmpty ? viewModel : reelsPicsViewModel
            reelsPicsFilters.catalogPresetRowSelection = rowId
            reelsPicsFilters.handlePresetSelection(rowId, viewModel: filterSource)
            // Ensure fetch hits the embedded Images list VM.
            if filterSource !== reelsPicsViewModel {
                reelsPicsFilters.refetchImages(viewModel: reelsPicsViewModel, initial: true)
            }
            saveSessionState(for: .pics)
        case .clips:
            reelsClipImageFilters.refreshLocalPresets()
            reelsClipImageFilters.catalogPresetRowSelection = rowId
            reelsClipImageFilters.handlePresetSelection(rowId, viewModel: viewModel)
            refetchReelsClipsFromModel(viewModel)
        default:
            break
        }
    }

    /// The feed's quick sorts as Home's lists have them: one native menu showing the active sort's
    /// icon and direction. Each feed changes its sort exactly as its filter sheet does.
    @ViewBuilder
    private var reelsSortMenu: some View {
        switch reelsMode {
        case .scenes, .previews:
            CatalogQuickSortMenu(mode: .scenes, sort: selectedSortOption) { changeReelsSceneSortFromSheet($0) }
        case .markers:
            CatalogQuickSortMenu(mode: .sceneMarkers, sort: selectedMarkerSortOption) { changeReelsMarkerSortFromSheet($0) }
        case .clips:
            CatalogQuickSortMenu(mode: .images, sort: reelsClipImageFilters.selectedSortOption) { new in
                reelsClipImageFilters.changeSortOption(to: new, viewModel: viewModel)
                refetchReelsClipsFromModel(viewModel)
            }
        case .pics:
            CatalogQuickSortMenu(mode: .images, sort: reelsPicsFilters.selectedSortOption) { new in
                reelsPicsFilters.changeSortOption(to: new, viewModel: reelsPicsViewModel)
            }
        }
    }

    private func reelsDeletePill(for item: ReelItemData) -> some View {
        Button {
            reelsItemToDelete = item
            showDeleteConfirmation = true
        } label: {
            Image(systemName: "trash")
                .font(.system(size: StashyExpandingDock.iconSize, weight: .semibold))
                .foregroundColor(.white.opacity(StashyExpandingDock.inactiveIconOpacity))
                .frame(width: StashyExpandingDock.iconSize, height: StashyExpandingDock.iconSize)
                .modifier(StashyChromePillStyle(height: reelsTopChromePillHeight, iconOnly: true))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tr("action_delete"))
    }

    private var reelsFilterSortPill: some View {
        Button {
            switch reelsMode {
            case .scenes, .markers, .previews:
                reelsRefreshSceneLivePresets()
                SceneLivePresetTag.migrateLegacySelection(&reelsSceneLiveSheetPresetSelection)
                SceneLivePresetTag.migrateLegacySelection(&reelsMarkerLiveSheetPresetSelection)
                SceneLivePresetTag.migrateLegacySelection(&reelsPreviewLiveSheetPresetSelection)
                reelsSyncFilterSheetPresetRow()
                showReelsSceneFilterSheet = true
            case .clips:
                reelsClipImageFilters.refreshLocalPresets()
                reelsSyncClipCatalogPresetPickerSelection()
                reelsClipImageFilters.showFilterSortSheet = true
            case .pics:
                reelsPicsFilters.refreshLocalPresets()
                reelsPicsFilters.prepareCatalogFilterSortSheetUI(viewModel: reelsPicsViewModel)
                reelsPicsFilters.showFilterSortSheet = true
            }
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: StashyExpandingDock.iconSize, weight: .semibold))
                .foregroundColor(.white.opacity(StashyExpandingDock.inactiveIconOpacity))
                .frame(width: StashyExpandingDock.iconSize, height: StashyExpandingDock.iconSize)
                .modifier(StashyChromePillStyle(height: reelsTopChromePillHeight, iconOnly: true))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tr("action_filter_and_sort_2"))
    }
}

#if !os(tvOS)
/// Isolated from ``ReelsViewBody`` so AI Motion intensity ticks cannot rebuild Feeds
/// (and restack the video layer over the filter-sheet menu).
private struct ReelsAIMotionPill: View {
    let pillHeight: CGFloat
    let isPicsMode: Bool
    @ObservedObject private var aetherRoute = ReelsAetherRouteState.shared
    @ObservedObject var stashSyncManager = StashSyncManager.shared
    @ObservedObject var handyManager = HandyManager.shared
    @ObservedObject var buttplugManager = ButtplugManager.shared
    @ObservedObject var loveSpouseManager = LoveSpouseManager.shared
    @ObservedObject private var plusManager = StashyPlusManager.shared
    @AppStorage("video_sync_enabled") private var isVideoSyncEnabled = false

    /// AI Motion works on the engine's item-backed routes; only the software route
    /// (nothing to analyse) hides the control.
    private var isBlockedByEngineRoute: Bool {
        aetherRoute.activeRowUsesSoftwareRoute
    }

    private var showsButton: Bool {
        plusManager.isUnlocked && isVideoSyncEnabled && !isPicsMode && !isBlockedByEngineRoute
    }

    var isActive: Bool {
        stashSyncManager.isSyncing
            || handyManager.isStashSyncMode
            || buttplugManager.isStashSyncMode
            || loveSpouseManager.isStashSyncMode
    }

    var body: some View {
        if showsButton {
            Button {
                HapticManager.selection()
                stashSyncManager.setSyncing(!isActive)
            } label: {
                Image(systemName: isActive ? "bolt.horizontal.fill" : "bolt.horizontal")
                    .font(.system(size: StashyExpandingDock.iconSize, weight: .semibold))
                    .foregroundColor(.white.opacity(isActive ? 1.0 : StashyExpandingDock.inactiveIconOpacity))
                    .frame(width: StashyExpandingDock.iconSize, height: StashyExpandingDock.iconSize)
                    .modifier(StashyChromePillStyle(height: pillHeight, iconOnly: true))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(AIMotionCopy.name)
            .accessibilityValue(isActive ? tr("on") : tr("off"))
            .accessibilityHint(tr("hint_toggles_device_sync_for_current"))
        }
    }
}
#endif

extension ReelsViewBody {
    @ViewBuilder
    private var modeMenu: some View {
        reelsModeDock
    }

}

#endif
