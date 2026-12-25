#if !os(tvOS)
//
//  ReelsViewBody+List.swift
//  stashy
//

import SwiftUI
import AVFoundation
import Combine
import AetherEngine

extension ReelsViewBody {
    /// Asks the server whether the generated file behind a marker / preview is actually there,
    /// and drops the ones that are not before the feed reaches them.
    ///
    /// Stash answers `findSceneMarkers` / `findScenes` with a stream URL for every item, whether
    /// the file was generated or not, and its filters cannot ask for "has a file". Only the
    /// request itself tells: a one-byte range is answered with 206 where the file exists and 404
    /// where it does not, which costs a single byte per item. HEAD is not allowed on those
    /// routes (405), hence the range. Anything other than 404 leaves the item in place — a
    /// timeout or an auth error must not empty the feed.
    ///
    /// Only the few rows ahead of the current one are asked about. Checking whole pages meant a
    /// library whose markers were never generated lost twenty rows in one go: the list collapsed
    /// under the finger and the feed stalled while it refilled. A rolling window removes them
    /// one or two at a time, ahead of where the user is.
    ///
    /// Previews only: markers play their scene's original file, which needs no generation.
    func probeUpcomingMedia() {
        guard reelsMode == .previews else { return }
        let items = currentReelItems
        guard !items.isEmpty else { return }
        let start = currentVisibleSceneId
            .flatMap { id in items.firstIndex(where: { $0.id == id }) } ?? 0
        let window = items[start..<min(start + Self.mediaProbeLookahead, items.count)]
        let pending = window.filter { !mediaProbedItemIds.contains($0.id) && $0.videoURL != nil }
        guard !pending.isEmpty else { return }
        for item in pending { mediaProbedItemIds.insert(item.id) }

        Task { @MainActor in
            let missing = await withTaskGroup(of: String?.self) { group -> [String] in
                for item in pending {
                    guard let url = item.videoURL else { continue }
                    let id = item.id
                    group.addTask { await Self.generatedFileIsMissing(at: url) ? id : nil }
                }
                var ids: [String] = []
                for await id in group { if let id { ids.append(id) } }
                return ids
            }
            guard !missing.isEmpty else { return }
            let currentId = currentVisibleSceneId
            // The successor has to be read before the rows leave the list: the next surviving
            // row after the current one, not the feed's first row (that threw the user back
            // to the top).
            let successorId: String? = currentId.flatMap { id in
                let all = currentReelItems
                guard let index = all.firstIndex(where: { $0.id == id }) else { return nil }
                return all[(index + 1)...].first { !missing.contains($0.id) }?.id
            }
            unplayableItemIds.formUnion(missing)
            AppLog.debug("🎬 Reels: \(missing.count) item(s) without a generated file removed")
            // The row under the finger is gone: move to whatever took its place.
            if let currentId, missing.contains(currentId) {
                currentVisibleSceneId = successorId ?? currentReelItems.first?.id
                // Auto-advance is a play intent, even when a scroll phase paused the feed.
                currentItemIsPlaying = true
                reelsAutoAdvanceArmed = true
                playTrigger += 1
            }
            refillFeedAfterDrops()
            // The window moved up by whatever was dropped: look at what slid into it.
            probeUpcomingMedia()
        }
    }

    /// Rows ahead of the current one that are checked for a file.
    private static let mediaProbeLookahead = 4

    /// Dropped rows leave the feed short: the last rows of a page carry the paging trigger, and
    /// where a whole page had no files the feed ended up empty and reported "nothing found"
    /// while the server still had pages. Whenever too few rows are left, the next page is asked
    /// for directly.
    private func refillFeedAfterDrops() {
        guard reelsMode == .markers || reelsMode == .previews else { return }
        let items = currentReelItems
        let index = currentVisibleSceneId
            .flatMap { id in items.firstIndex(where: { $0.id == id }) } ?? 0
        // What counts is how much is left *ahead*: with dead rows the list can look long while
        // the playhead already sits on its last live row.
        guard items.count - index < Self.minimumRowsBeforeRefill else { return }
        switch reelsMode {
        case .markers:
            guard viewModel.hasMoreMarkers, !viewModel.isLoadingMarkers else { return }
            viewModel.loadMoreMarkers()
        case .previews:
            guard viewModel.hasMorePreviews, !viewModel.isLoadingMorePreviews else { return }
            viewModel.loadMorePreviews()
        default:
            break
        }
    }

    /// Rows that have to remain for the feed to page on its own again.
    private static let minimumRowsBeforeRefill = 5

    /// True only for a definite "this file does not exist".
    static func generatedFileIsMissing(at url: URL) async -> Bool {
        var request = authenticatedStashRequest(for: url)
        request.timeoutInterval = 12
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        do {
            let (_, response) = try await StashNetworking.session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return false }
            return http.statusCode == 404 || http.statusCode == 410
        } catch {
            return false
        }
    }

    /// Previews are files the server generates on demand; where that never happened the URL
    /// still exists and only playback finds out. Such an item is dropped from the feed and the
    /// next one takes over, instead of leaving a dead row in the rotation. Markers play the
    /// scene's original and only end up here when that failed for real (engine error twice,
    /// no source at all).
    private func handleUnplayableItem(_ item: ReelItemData) {
        guard reelsMode == .markers || reelsMode == .previews else { return }
        guard !unplayableItemIds.contains(item.id) else { return }
        // The successor has to be read before the item leaves the list — afterwards it cannot
        // be found in it any more, and the feed would stay on the dead row.
        let items = currentReelItems
        let successorId: String? = items.firstIndex(where: { $0.id == item.id })
            .map { $0 + 1 }
            .flatMap { $0 < items.count ? items[$0].id : nil }
        unplayableItemIds.insert(item.id)
        AppLog.debug("🎬 Reels: dropping \(item.id) — the server has no file for it")
        if currentVisibleSceneId == item.id {
            currentVisibleSceneId = successorId ?? currentReelItems.first?.id
            // Auto-advance is a play intent: a scroll phase may have cleared it, and the
            // successor's watchdog only kicks a row that wants to play.
            currentItemIsPlaying = true
            reelsAutoAdvanceArmed = true
            playTrigger += 1
        }
        refillFeedAfterDrops()
    }

    #if os(macOS)
    /// ↑ / ↓ on macOS: one item back / forward, animated like a swipe.
    private func stepFeed(by delta: Int) {
        let items = currentReelItems
        guard !items.isEmpty else { return }
        let index = items.firstIndex(where: { $0.id == currentVisibleSceneId }) ?? 0
        let target = min(max(index + delta, 0), items.count - 1)
        guard target != index else { return }
        withAnimation(.easeInOut(duration: 0.25)) {
            currentVisibleSceneId = items[target].id
        }
    }

    /// ← / → on macOS: seek the active row through the scrubber, like dragging it.
    private func seekFeed(by delta: Double) {
        let duration = scrubberState.duration
        guard duration > 1 else { return }
        let target = min(max(0, scrubberState.time + delta), duration)
        scrubberState.time = target
        scrubberState.seekTarget = target
    }
    #endif

    private func advanceToNextItem(from item: ReelItemData) {
        let items = currentReelItems
        guard let currentIndex = items.firstIndex(where: { $0.id == item.id }) else { return }
        let nextIndex = currentIndex + 1
        guard nextIndex < items.count else { return }
        currentVisibleSceneId = items[nextIndex].id
    }

    private func preloadAfter(_ item: ReelItemData) -> FeedPreloadItem? {
        let items = currentReelItems
        guard let index = items.firstIndex(where: { $0.id == item.id }),
              items.indices.contains(index + 1) else { return nil }
        return items[index + 1].preload
    }

    @ViewBuilder
    private func reelItemRow(index: Int, item: ReelItemData, itemCount: Int) -> some View {
        ReelItemView(
            isVerticalsFeed: reelsVerticals,
            item: item,
            currentVisibleSceneId: $currentVisibleSceneId,
            isMuted: $isMuted,
            isUIVisible: $isUIVisible,
            isPlaying: $currentItemIsPlaying,
            isUserScrolling: $isUserScrollingReels,
            showRatingOverlay: $currentItemShowRatingOverlay,
            scrubberState: scrubberState,
            onPerformerTap: { performer in
                applyPerformerFilter(performer)
            },
            onTagTap: { tag in
                // Add tag to existing selection (or toggle off if already selected)
                var newTags = selectedTags
                if newTags.contains(where: { $0.id == tag.id }) {
                    newTags.removeAll { $0.id == tag.id }
                } else {
                    newTags.append(tag)
                }
                applyTagsChange(newTags)
            },
            onRatingChanged: { rating in
                self.handleRatingChange(item: item, newRating: rating)
            },
            onOCounterChanged: { newCount in
                self.handleOCounterChange(item: item, newCount: newCount)
            },
            onPlayCountChanged: { newCount in
                self.handlePlayCountChange(item: item, newCount: newCount)
            },
            onVideoEnded: {
                self.advanceToNextItem(from: item)
            },
            onPlaybackUnavailable: {
                self.handleUnplayableItem(item)
            },
            nextPreload: { self.preloadAfter(item) },
            viewModel: viewModel,
            playTrigger: playTrigger,
            isMenuOpen: $isMenuOpen,
            isZoomed: $isMediaZoomed,
            isRotating: $isRotating,
            revealScrollHiddenChrome: { reelsRevealChromeAfterScroll() },
            onInteraction: { }
        )
        .scrollDisabled(isMediaZoomed)
        .containerRelativeFrame([.horizontal, .vertical])
        .background(Color.black)
        .id(item.id)
        .onAppear {
            // Früher nachladen als nur beim vorletzten Eintrag — weniger Warten am Listenende.
            let prefetchDistance = 5
            if itemCount >= prefetchDistance, index >= itemCount - prefetchDistance {
                switch reelsMode {
                case .scenes: viewModel.loadMoreScenes()
                case .markers: viewModel.loadMoreMarkers()
                case .clips: viewModel.loadMoreClips()
                case .previews: viewModel.loadMorePreviews()
                case .pics: break
                }
            }
        }
    }

    /// Initial (page-1) load of the feed that is on screen.
    private var isActiveFeedLoadingInitial: Bool {
        switch reelsMode {
        case .scenes: return viewModel.isLoadingScenes
        case .markers: return viewModel.isLoadingMarkers
        case .clips: return viewModel.isLoadingClips
        case .previews: return viewModel.isLoadingPreviews
        case .pics: return false
        }
    }

    /// After a criteria change: select and show the new timeline's first item, once.
    private func scrollToTopIfRequested(items: [ReelItemData], proxy: ScrollViewProxy) {
        guard shouldScrollToTopAfterCriterionChange, !isActiveFeedLoadingInitial,
              let first = items.first?.id else { return }
        shouldScrollToTopAfterCriterionChange = false
        pendingRestoreId = nil
        currentVisibleSceneId = first
        DispatchQueue.main.async {
            withAnimation(nil) {
                proxy.scrollTo(first, anchor: .top)
            }
        }
    }

    @ViewBuilder
    func reelsListView() -> some View {
        let items = currentReelItems

        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        reelItemRow(index: index, item: item, itemCount: items.count)
                    }
                }
                .scrollTargetLayout()
            }
            #if os(macOS)
            .modifier(MacFeedsKeyboard(
                isEnabled: !isMenuOpen,
                onStep: { stepFeed(by: $0) },
                onSeek: { seekFeed(by: $0) },
                onTogglePlay: { currentItemIsPlaying.toggle() },
                onToggleMute: {
                    isMuted.toggle()
                    ScenePlayerMute.remember(isMuted)
                }
            ))
            #else
            .focusable(false)
            .focusEffectDisabled()
            #endif
            .scrollTargetBehavior(.paging)
            .scrollDisabled(isMenuOpen)
            .scrollPosition(id: scrollPositionBinding)
            .scrollContentBackground(.hidden)
            .background(Color.black)
            .onScrollPhaseChange { oldPhase, newPhase in
                let wasDriftSuppressed = reelsScrollDelaysPagingIdentityDrift(oldPhase)
                let driftSuppressed = reelsScrollDelaysPagingIdentityDrift(newPhase)
                AppLog.debug("🎬 RS: scroll phase \(oldPhase) → \(newPhase) playing=\(currentItemIsPlaying) current=\(currentVisibleSceneId ?? "nil")")
                if !wasDriftSuppressed && driftSuppressed {
                    reelsWasPlayingBeforeScrollGesture = currentItemIsPlaying
                }
                reelsUpdateChromeAutoHide(for: newPhase)
                if driftSuppressed {
                    isUserScrollingReels = true
                    currentItemIsPlaying = false
                    ReelsPlayerRegistry.pauseAll()
                    NotificationCenter.default.post(name: .reelsPauseAllPlayers, object: nil)
                } else {
                    // Restore play intent before clearing the scroll flag so `ReelItemView` never sees
                    // `!isUserScrolling && !isPlaying` for a frame (play button / thumbnail flash).
                    if reelsWasPlayingBeforeScrollGesture || reelsAutoAdvanceArmed {
                        currentItemIsPlaying = true
                    }
                    reelsAutoAdvanceArmed = false
                    isUserScrollingReels = false
                    if pendingFeedActivation {
                        requestFeedActivation()
                    }
                }
            }
            .onChange(of: items.count) { _, _ in
                continuePagedRestoreIfNeeded()
                snapToPendingRestoreIfLoaded(using: proxy)
                scrollToTopIfRequested(items: items, proxy: proxy)
            }
            // A full first page has the same count as the old one, so `items.count` alone never
            // fired after a criteria change — the jump to the new first item waits for the load.
            .onChange(of: isActiveFeedLoadingInitial) { _, loading in
                guard !loading else { return }
                scrollToTopIfRequested(items: items, proxy: proxy)
            }
            .onAppear {
                reelsListMounted = true
                // When returning from the loading overlay, items.count may already
                // be at N (first page) but no onChange fires. Ensure paged restore
                // resumes and attempt a snap if the target is already loaded.
                continuePagedRestoreIfNeeded()
                snapToPendingRestoreIfLoaded(using: proxy)

                if shouldScrollToTopAfterCriterionChange, let first = items.first?.id {
                    shouldScrollToTopAfterCriterionChange = false
                    pendingRestoreId = nil
                    currentVisibleSceneId = first
                    DispatchQueue.main.async {
                        withAnimation(nil) {
                            proxy.scrollTo(first, anchor: .top)
                        }
                    }
                }

                if pendingFeedActivation || currentVisibleSceneId == nil {
                    requestFeedActivation()
                }
            }
            .onDisappear {
                reelsListMounted = false
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { handleFeedResize(width: $0) }
        }
    }

    /// The feed's width changes when the interface turns and when the iPhone Duo folds or unfolds
    /// (which needs no change of device orientation at all). Height-only changes such as the
    /// keyboard don't count. Playback pauses for the transition, then resumes.
    func handleFeedResize(width: CGFloat) {
        let previous = feedSizeBox.size.width
        feedSizeBox.size.width = width
        guard previous > 0, abs(width - previous) > 1 else { return }
        ReelsTabBarLayout.invalidateCache()
        #if os(iOS)
        feedSizeBox.generation += 1
        let generation = feedSizeBox.generation
        if !isRotating {
            withAnimation(.easeInOut(duration: 0.3)) { isRotating = true }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            guard generation == feedSizeBox.generation else { return }
            withAnimation { isRotating = false }
        }
        #endif
    }

    /// Scrolls to pending restore target once it's present in the list. No overlay,
    /// no blocking — UI already shows first item. Just a single scroll-snap.
    func snapToPendingRestoreIfLoaded(using proxy: ScrollViewProxy) {
        guard let target = pendingRestoreId else { return }
        guard currentReelItems.contains(where: { $0.id == target }) else { return }

        pendingRestoreId = nil
        ReelsPlayerRegistry.pauseAll()
        currentVisibleSceneId = target

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            withAnimation(nil) {
                proxy.scrollTo(target, anchor: .top)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                // The snap's scroll animation emits drift-suppressed phases that can
                // strand the scroll flag; reset it alongside the play intent.
                self.isUserScrollingReels = false
                self.currentItemIsPlaying = true
            }
        }
    }
}

#endif
