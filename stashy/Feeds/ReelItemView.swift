#if !os(tvOS)
//
//  ReelItemView.swift
//  stashy
//

import SwiftUI
import AVFoundation
import Combine
import AetherEngine

// MARK: - Reel thumbnail-first video (hide AV layer until first frame is ready)

/// Steuert die Thumbnail→Video-Überblendung: `true`, sobald die Engine ihr **erstes Frame**
/// gemeldet hat (`onFirstFrame`). Vorher bleibt der schwarze Hintergrund stehen.
final class ReelItemVideoSurfaceReadiness: ObservableObject {
    @Published private(set) var showsDecodedVideo: Bool = false

    /// Neue Session auf dieser Zeile: bis zum ersten Frame gilt wieder „kein Bild“.
    func reset() {
        showsDecodedVideo = false
    }

    /// Die Engine hat ein dekodiertes Frame gemeldet → Überblendung freigeben.
    func markFrameReady() {
        showsDecodedVideo = true
    }
}

struct ReelItemView: View {
    /// Clips are images: they follow Images' scaling instead of the Feeds fill switch.
    @AppStorage(ImageScalingMode.clipsKey) private var imageScalingRaw = ""
    /// Verticals counts plays by its own rule (Settings › Playback › Feeds).
    var isVerticalsFeed: Bool = false
    let item: ReelsViewBody.ReelItemData
    @Binding var currentVisibleSceneId: String?
    
    var isActive: Bool {
        item.id == currentVisibleSceneId
    }

    /// `scrollPosition` can mark the next row active before paging finishes; defer player work until scrolling settles.
    var isPlaybackActive: Bool {
        isActive && !isUserScrolling
    }

    /// Playback engine for this row — one per row, created lazily by `setupPlayer`.
    @State var aetherEngine: AetherSceneEngine?
    /// Scrub preview stills for this row. Only the active row ever asks it for a frame,
    /// so only the active row can open a decode context.
    @StateObject private var scrubThumbs = ReelsScrubThumbnailProvider()
    @State private var animationAdvanceTimer: Timer?
    @ObservedObject var tabManager = TabManager.shared
    
    // Playback State
    @Binding var isMuted: Bool
    @Binding var isUIVisible: Bool
    @Binding var isPlaying: Bool
    @Binding var isUserScrolling: Bool
    @Binding var showRatingOverlay: Bool
    let scrubberState: ScrubberState
    var onPerformerTap: (ScenePerformer) -> Void
    var onTagTap: (Tag) -> Void
    var onRatingChanged: (Int?) -> Void
    var onOCounterChanged: (Int) -> Void
    var onPlayCountChanged: (Int) -> Void
    var onVideoEnded: () -> Void = {}
    /// The row gave up on this item: its file is not on the server. The feed drops it.
    var onPlaybackUnavailable: () -> Void = {}
    /// What to load ahead while this row plays; nil when no row follows yet.
    var nextPreload: () -> FeedPreloadItem? = { nil }
    @ObservedObject var viewModel: StashDBViewModel
    var playTrigger: Int
    @Environment(\.verticalSizeClass) var verticalSizeClass
    /// Bumped on each `setupPlayer` / `cleanupPlayer` so an in-flight engine load
    /// cannot claim this row after the user has scrolled away.
    @State private var playerSetupGeneration: Int = 0
    /// The watchdog rebuilds a failed engine exactly once per row; after that the error stands.
    @State private var didRebuildAfterEngineError = false
    /// Set once the row has given up on playback — surfaced instead of a silent black cell.
    @State var engineErrorMessage: String?
    @State private var showTagsOverlay = false
    @State private var playbackWatchdogTask: Task<Void, Never>?
    /// Asks the server whether this row's file exists at all once playback produced nothing.
    @State private var mediaProbeTask: Task<Void, Never>?
    @Binding var isMenuOpen: Bool
    @Binding var isZoomed: Bool
    @Binding var isRotating: Bool
    /// Shape of the space this item has, not of the screen or device.
    @State private var isTallerThanWide = true
    @State private var mediaSizeBox = LiveSizeBox()
    @State var showStashSyncSheet = false
    @State private var isFastForwarding = false
    /// Steps the playhead forward while held when the Feeds hold speed exceeds the engine's
    /// native cap (2× for video).
    @State private var fastForwardBoostTimer: Timer?
    /// Hold on the left half: like `AetherSceneSurface.setRewinding` — paused, the playhead
    /// steps back every 0.25 s at the Feeds hold speed, playback resumes on release.
    @State private var isRewinding = false
    @State private var rewindTimer: Timer?
    @State private var rewindPosition: Double = 0
    /// Where and when the hold began: each tick seeks to start − elapsed × speed, so the rate
    /// holds however long a seek or a late timer tick takes.
    @State private var rewindStart: (position: Double, date: Date) = (0, Date())
    @State private var wasPlayingBeforeRewind = false
    /// Swipe to the side on the video: the bar's time where the swipe began, nil while none runs.
    @State private var swipeScrubStart: Double?
    /// Brings back chrome that faded out while swiping; true when it was hidden (the tap is then spent on that).
    var revealScrollHiddenChrome: () -> Bool = { false }
    var onInteraction: () -> Void
    @StateObject var videoSurfaceReadiness = ReelItemVideoSurfaceReadiness()
    /// Live decoded size (accounts for clip rotation / preferredTransform).
    @State var playbackPresentationSize: CGSize? = nil
    @State var playbackActivityTracker = ScenePlaybackActivityTracker()
    /// Skipped Reels must not hit `sceneAddPlay` / `sceneSaveActivity` (those set last_played).
    @State private var didCreditReelsWatch = false
    /// Seconds actually watched on this row — what "Count as played — Feeds" measures. The
    /// row's start position (resume / Feeds start / marker) and seeks add nothing.
    @State private var reelsWatchClock = PlayCountWatchClock()
    @State private var heldReelsPlayDuration: Double = 0
    /// Marker rows: the segment end has been acted on (loop seek / advance) and must not fire
    /// again until the playhead is back inside the segment.
    @State var segmentEndHandled = false
    /// Marker rows: the scene's scrubber sprites, looked up on the first scrub.
    @State private var scrubSprites: SceneScrubSprites?
    @State private var didResolveScrubSprites = false

    /// The row's segment with its end pulled in to the file length the engine reports.
    private var effectivePlaybackSegment: ReelPlaybackSegment? {
        item.playbackSegment?.clamped(toFileDuration: aetherDuration)
    }

    /// Engine-level loop at end of file: only for rows that play a whole file. A segment row
    /// loops (or advances) at its segment end itself — the engine's loop would restart at 0.
    var engineLoopsAtEnd: Bool {
        item.playbackSegment == nil && rowStartTime <= 0 && !TabManager.shared.reelsContinuousPlay
    }

    /// File time the row starts at and loops back to: a marker's segment start, a scene's
    /// Feeds start position (Settings › Playback), 0 for everything else.
    var rowStartTime: Double { item.startTime }

    /// Settings › Playback › Feeds "Count as played" (Scenes / Verticals each their own rule).
    private var reelsMinWatchSecondsBeforePlayCredit: Double {
        max(0, isVerticalsFeed ? TabManager.shared.playCountVerticalsSeconds : TabManager.shared.playCountFeedsSeconds)
    }

    /// Scenes + markers contribute watch time to the parent scene; previews/clips do not.
    private var tracksPlaybackActivity: Bool {
        switch item {
        case .scene, .marker: return true
        case .preview, .clip: return false
        }
    }

    private var clipImage: StashImage? {
        if case .clip(let image) = item { return image }
        return nil
    }

    /// Width / height of a clip's picture, so a fitted video's surface ends where the picture
    /// does and the Background setting shows around it (the surface itself is black).
    private var clipAspectRatio: CGFloat? {
        guard clipImage != nil else { return nil }
        if let size = playbackPresentationSize, size.width > 1, size.height > 1 {
            return size.width / size.height
        }
        if let file = clipImage?.visual_files?.first, let w = file.width, let h = file.height, w > 0, h > 0 {
            return CGFloat(w) / CGFloat(h)
        }
        return nil
    }

    private var shouldFill: Bool {
        if clipImage != nil {
            return ImageScalingMode.resolveClips(imageScalingRaw)
                .fills(mediaIsPortrait: !effectiveContentIsLandscape, spaceIsPortrait: isTallerThanWide)
        }
        // Only fill if the setting is enabled
        guard tabManager.reelsFillHeight else { return false }

        if isTallerThanWide {
            return !effectiveContentIsLandscape
        } else {
            return effectiveContentIsLandscape
        }
    }

    /// Immersive fill stops at the scrubber bottom (above capsules + tab bar). When chrome is hidden, full height.
    /// Applied only to the video layer / web image — not to page layout (keeps paging intact).
    private var immersiveBottomInset: CGFloat {
        guard shouldFill, isUIVisible else { return 0 }
        return ReelsImmersiveChromeLayout.videoBottomInset()
    }

    /// True when playing pixels are wider than tall (rotation-aware for clips).
    private var effectiveContentIsLandscape: Bool {
        if let size = playbackPresentationSize, size.width > 1, size.height > 1 {
            return size.width > size.height
        }
        return !item.isPortrait
    }

    var body: some View {
        applyModifiers(mainContent)
    }

    @ViewBuilder
    private var mainContent: some View {
        ZStack(alignment: .bottom) {
            mediaLayer
                .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                    mediaSizeBox.size = size
                    let tall = size.height > size.width
                    if tall != isTallerThanWide { isTallerThanWide = tall }
                }
                // Only the x edge: the global frame's y runs with every paging frame.
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minX } action: { minX in
                    mediaSizeBox.minX = minX
                }
            playbackErrorOverlay
            fastForwardOverlay
            swipeScrubOverlay
            playButtonOverlay
            bottomBarOverlay
        }
        // A row that cannot play must not leave the chrome hidden (immersive mode / a tap):
        // the error then covered a black screen with no way to the modes, filter or next item.
        .onChange(of: engineErrorMessage) { _, message in
            if message != nil, !isUIVisible { isUIVisible = true }
        }
    }
}

extension ReelItemView {
    func applyModifiers<V: View>(_ content: V) -> some View {
        let v1 = applyBasicModifiers(content)
        let v2 = applyPlaybackLifecycleModifiers(v1)
        let v4 = applyOverlayModifiers(v2)
        return applyStashSyncModifiers(v4)
    }

    @ViewBuilder
    private func applyBasicModifiers<V: View>(_ content: V) -> some View {
        content
            .buttonStyle(.plain)
            .background(Color.black)
            .focusable(false)
            .focusEffectDisabled()
    }

    @ViewBuilder
    private func applyPlaybackLifecycleModifiers<V: View>(_ content: V) -> some View {
        content
            .onAppear {
                // Critical: do **not** call `setupPlayer()` for off-screen rows. During
                // fast scroll every flashed cell would otherwise open a decode session —
                // that saturates the device and the Stash server.
                if isActive && !isUserScrolling {
                    setupPlayer()
                    onInteraction()
                    if item.isAnimated { startAnimationAdvanceTimer() }
                } else {
                    // Deferred autoplay: after a filter change, onAppear can run before
                    // `currentVisibleSceneId` is set. Retry shortly if this row became active.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        guard !ReelsPlayerRegistry.isPlaybackSuspended else { return }
                        if isActive && isPlaying && !isRotating && !isUserScrolling {
                            if aetherEngine == nil { setupPlayer() }
                            aetherPlayIfAllowed()
                        }
                    }
                }
                armPlaybackWatchdog()
            }
            .onDisappear {
                // LazyVStack can call `onDisappear` briefly while the row is still the centered reel; tearing down
                // the active engine there causes a second flash when paging settles. The watchdog stays
                // armed for the same reason: dropping a dead neighbour reshuffles the stack, and a
                // disarmed active row with a dead file never reported it — the feed sat on a black row.
                guard !isActive else { return }
                disarmPlaybackWatchdog()
                shutdownScrubPreview()
                cleanupPlayer()
                cancelAnimationAdvanceTimer()
            }
            .onReceive(NotificationCenter.default.publisher(for: .reelsPauseAllPlayers)) { _ in
                // Robust pause: when paging/scrolling starts, pause immediately even if
                // `currentVisibleSceneId` (and thus `isActive`) hasn't updated yet.
                if isActive { AppLog.debug("🎬 RS: pauseAll hits active row \(item.id)") }
                aetherPause()
                syncPlaybackActivityPosition()
                playbackActivityTracker.stop()
            }
            .onReceive(NotificationCenter.default.publisher(for: .reelsTeardownAllPlayers)) { _ in
                cleanupPlayer()
                cancelAnimationAdvanceTimer()
            }
            .unmutesOnHardwareVolume($isMuted)
            .onChange(of: isMuted) { _, newValue in
                aetherSetMuted(newValue)
            }
            .onChange(of: isActive) { _, newValue in
                AppLog.debug("🎬 RS: row \(item.id) active=\(newValue) scrolling=\(isUserScrolling) playing=\(isPlaying) engine=\(aetherEngine != nil)")
                if newValue {
                    guard !isUserScrolling else { return }
                    if aetherEngine == nil {
                        setupPlayer()
                    } else {
                        refreshAetherCallbacks()
                    }
                    if isPlaying && !isRotating {
                        aetherPlayIfAllowed()
                    }
                    onInteraction()
                    if item.isAnimated { startAnimationAdvanceTimer() }
                    // Deferred play: ensure player starts even if isPlaying binding
                    // hasn't propagated yet (e.g. after filter change resets state).
                    DispatchQueue.main.async {
                        guard !ReelsPlayerRegistry.isPlaybackSuspended else { return }
                        if self.isActive && self.isPlaying && !self.isRotating && !self.isUserScrolling {
                            self.aetherPlayIfAllowed()
                        }
                    }
                    armPlaybackWatchdog()
                } else {
                    disarmPlaybackWatchdog()
                    if isUserScrolling {
                        aetherPause()
                        cancelAnimationAdvanceTimer()
                    } else {
                        cleanupPlayer()
                        cancelAnimationAdvanceTimer()
                    }
                }
            }
            .onChange(of: isUserScrolling) { _, scrolling in
                if scrolling {
                    // Pause is handled by `ReelsPauseAllPlayers` from `onScrollPhaseChange`; avoid a second
                    // `pause()` here (can flash the current video layer on touch / drag start).
                    if item.isAnimated { cancelAnimationAdvanceTimer() }
                    return
                }
                if !isActive {
                    cleanupPlayer()
                    cancelAnimationAdvanceTimer()
                    return
                }
                if item.isAnimated {
                    if tabManager.reelsContinuousPlay {
                        startAnimationAdvanceTimer()
                    }
                    onInteraction()
                    return
                }
                if aetherEngine == nil {
                    setupPlayer()
                } else {
                    refreshAetherCallbacks()
                }
                if isPlaying && !isRotating {
                    aetherPlayIfAllowed()
                }
                onInteraction()
                DispatchQueue.main.async {
                    guard !ReelsPlayerRegistry.isPlaybackSuspended else { return }
                    if self.isActive && self.isPlaying && !self.isRotating && !self.isUserScrolling {
                        self.aetherPlayIfAllowed()
                    }
                }
                // A row that became active mid-scroll skipped the arming in `onChange(of: isActive)`.
                armPlaybackWatchdog()
            }
            .onChange(of: tabManager.reelsContinuousPlay) { _, enabled in
                aetherSetLoops(continuousPlay: enabled)
                if item.isAnimated {
                    if enabled && isActive {
                        startAnimationAdvanceTimer()
                    } else {
                        cancelAnimationAdvanceTimer()
                    }
                }
            }
            .onChange(of: playTrigger) { _, _ in
                // Fired after `activateFeedAfterListSettles`. Must not require
                // `!isUserScrolling` — that flag is often still true from the
                // first paging layout when this fires.
                guard isActive else { return }
                if aetherEngine == nil { setupPlayer(forcePlay: true) }
                if !isRotating {
                    aetherPlayIfAllowed()
                }
                DispatchQueue.main.async {
                    guard self.isActive, !self.isRotating else { return }
                    self.aetherPlayIfAllowed()
                }
                armPlaybackWatchdog()
            }
            .onChange(of: isRotating) { _, newValue in
                if !newValue && isPlaybackActive && isPlaying {
                    aetherPlayIfAllowed()
                } else if newValue {
                    aetherPause()
                }
            }
    }

    @ViewBuilder
    private func applyOverlayModifiers<V: View>(_ content: V) -> some View {
        content
            .onChange(of: showRatingOverlay) { _, newValue in
                isMenuOpen = newValue || showTagsOverlay
            }
            .onChange(of: showTagsOverlay) { _, newValue in
                isMenuOpen = newValue || showRatingOverlay
            }
            .onChange(of: isPlaying) { _, playing in
                guard isPlaybackActive else { return }
                if item.isAnimated {
                    // Pause on an animated clip holds the feed on it; play resumes the advance.
                    if playing { startAnimationAdvanceTimer() } else { cancelAnimationAdvanceTimer() }
                    return
                }
                if playing {
                    if !isRotating {
                        aetherPlayIfAllowed()
                        startPlaybackActivityTrackingIfNeeded()
                    }
                } else {
                    aetherPause()
                    syncPlaybackActivityPosition()
                    playbackActivityTracker.stop()
                }
            }
            .onReceive(scrubberState.$seekTarget) { target in
                guard let t = target else { return }
                // Scrubber lives outside the pager; allow seek whenever this row is the active item
                // (do not require `!isUserScrolling` — that flag can briefly be true during chrome drags).
                guard isActive, aetherEngine != nil else { return }
                // The bar works in segment time on marker rows; the engine in file time.
                let fileTime = effectivePlaybackSegment?.fileTime(forRelative: t) ?? t
                requestScrubPreviewIfDragging(at: fileTime)
                seek(to: fileTime)
                DispatchQueue.main.async {
                    if scrubberState.seekTarget != nil {
                        scrubberState.seekTarget = nil
                    }
                }
            }
            .onReceive(scrubberState.$seeking) { seeking in
                guard isActive else { return }
                if seeking {
                    aetherPause()
                } else {
                    endScrubPreview()
                    if isPlaying, !isUserScrolling {
                        aetherPlayIfAllowed()
                        onInteraction()
                    }
                }
            }
    }

    // MARK: - Scrub preview

    /// Decoding a still is worth it only while the finger is actually on the bar and this row
    /// owns playback. `seekTarget` is also set by checkpoint restore, hence the `seeking` gate.
    private func requestScrubPreviewIfDragging(at seconds: Double) {
        guard isActive, scrubberState.seeking, item.supportsScrubPreview else { return }
        // Marker rows play the scene's original, often a big file: no frame decode for the
        // preview. The scene's scrubber sprites when it has them, the marker's screenshot else.
        if case .marker(let marker) = item {
            if !didResolveScrubSprites {
                didResolveScrubSprites = true
                scrubSprites = SceneScrubSprites(vttPath: marker.scene?.paths?.vtt, spritePath: marker.scene?.paths?.sprite)
            }
            scrubSprites?.prepare()
            if scrubberState.previewPlaceholderURL != item.scrubPosterURL {
                scrubberState.previewPlaceholderURL = item.scrubPosterURL
            }
            if let tile = scrubSprites?.thumbnail(at: seconds) {
                scrubberState.previewImage = tile
            }
            return
        }
        // The bar lives outside the pager and reads the still off `ScrubberState`, so the
        // decode result is pushed there directly instead of through a view-level binding.
        let state = scrubberState
        scrubThumbs.onImage = { image in state.previewImage = image }
        scrubThumbs.request(at: seconds, aether: aetherEngine, url: item.videoURL)
    }

    private func endScrubPreview() {
        scrubThumbs.end()
        scrubberState.previewImage = nil
        scrubberState.previewPlaceholderURL = nil
    }

    func shutdownScrubPreview() {
        scrubThumbs.shutdown()
        if isActive {
            scrubberState.previewImage = nil
            scrubberState.previewPlaceholderURL = nil
        }
    }


    @ViewBuilder
    private func applyStashSyncModifiers<V: View>(_ content: V) -> some View {
        content
            .modifier(makeStashSyncModifier())
    }

    private func makeStashSyncModifier() -> StashSyncManagerModifier {
        StashSyncManagerModifier(isActive: isActive, isPlaying: isPlaying, aetherEngine: aetherEngine)
    }

    

    @ViewBuilder
    private var mediaLayer: some View {
        let bottomInset = immersiveBottomInset
        ZoomableScrollView(isZoomed: $isZoomed, onTap: handleMediaTap, onLongPressAt: handleLongPress, onDoubleTap: handleDoubleTap, sidewaysDrag: swipeScrubDrag) {
            ZStack {
                if let clipImage {
                    // Asked for with the row, so the colour is there before the video's first frame.
                    ImageBackdrop(url: clipImage.thumbnailURL, key: ImageBackdropMode.clipsKey)
                } else {
                    Color.black
                }
                Group {
                    if item.isAnimated {
                        CustomAsyncImage(url: item.videoURL) { loader in
                            if let data = loader.imageData, isAnimatedData(data) {
                                AnimatedImageView(data: data, fillMode: shouldFill, bottomInset: bottomInset)
                            } else if let img = loader.image {
                                img
                                    .resizable()
                                    .aspectRatio(contentMode: shouldFill ? .fill : .fit)
                                    // Fill crops off the bottom, not both edges (matches Pics).
                                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: shouldFill ? .top : .center)
                                    // Visual-only inset; outer frame stays full-bleed for paging.
                                    .padding(.bottom, bottomInset)
                                    .clipped()
                            } else if loader.isLoading {
                                ProgressView()
                                    .tint(.white)
                            } else {
                                Image(systemName: "exclamationmark.triangle")
                                    .foregroundColor(.white)
                            }
                        }
                    } else {
                        // Bewusst kein Thumbnail mehr vor dem Video — schwarzer Hintergrund bleibt sichtbar,
                        // bis die Engine ihr **erstes echtes Frame** dekodiert hat.
                        // Spart pro Karte einen `CustomAsyncImage`-Request + Render-Pass und vermeidet das Aufblitzen
                        // eines Standbilds vor dem Video.
                        //
                        // WICHTIG: Die Video-Surface bleibt IMMER sichtbar (kein Opacity-Gating).
                        // Eine noch nicht dekodierte Surface ist schwarz auf schwarzem Grund — visuell identisch.
                        if let aether = aetherEngine {
                            AetherVideoSurface(
                                engine: aether,
                                videoGravity: shouldFill ? .resizeAspectFill : .resizeAspect,
                                bottomContentInset: shouldFill ? bottomInset : 0,
                                topAlignAspectFill: shouldFill
                            )
                            // A clip's undecoded surface is black on the Background colour:
                            // the colour covers it until the first frame (the surface stays
                            // visible below, no opacity gating).
                            .overlay {
                                if let clipImage, playbackPresentationSize == nil {
                                    ImageBackdrop(url: clipImage.thumbnailURL, key: ImageBackdropMode.clipsKey)
                                }
                            }
                            .fittedToAspectRatio(shouldFill ? nil : clipAspectRatio)
                            .allowsHitTesting(false)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Top only — do not expand under the bottom scrubber/capsule inset (steals scrubber drags).
        .ignoresSafeArea(edges: .top)
        .focusable(false)
        .focusEffectDisabled()
    }

    private func handleMediaTap(at location: CGPoint) {
        // A paused row: the whole page is the play button (`playButtonOverlay` only draws it
        // and takes no touches, so a hold and a double tap reach this scroll view too).
        if showsCenterPlayButton {
            _ = revealScrollHiddenChrome()
            startPlaybackFromCenterButton()
            return
        }
        guard !isMenuOpen else { return }
        // Anything hidden, by a tap or by paging: one tap anywhere brings all of it back. The
        // two states are separate, and undoing them one per tap took two taps.
        if !isUIVisible {
            _ = revealScrollHiddenChrome()
            withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { isUIVisible = true }
            onInteraction()
            return
        }
        let screenHeight = mediaSizeBox.size.height
        // The bottom info / scrubber area is on screen here and keeps its own taps.
        if location.y > 0 && location.y > screenHeight - 160 { return }
        if revealScrollHiddenChrome() {
            onInteraction()
            return
        }
        // Same for the top chrome.
        if location.y > 0 && location.y < 120 { return }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
            isUIVisible = false
        }
        onInteraction()
    }

    /// True when a window-space location lies on the left half of this row's media.
    private func isOnLeftHalf(_ location: CGPoint) -> Bool {
        location.x - mediaSizeBox.minX < mediaSizeBox.size.width / 2
    }

    /// Double tap on a video skips by Settings › Playback › Feeds › "Skip interval": the left
    /// half back, the right half forward (the hold below splits the same way). Animated
    /// clips keep the double-tap zoom; a zoomed picture zooms back out first.
    private func handleDoubleTap(at location: CGPoint) -> Bool {
        guard !item.isAnimated, item.videoURL != nil, let aether = aetherEngine,
              mediaSizeBox.size.width > 0 else { return false }
        let seconds = TabManager.shared.feedsSkipSeconds
        let delta = isOnLeftHalf(location) ? -seconds : seconds
        HapticManager.light()
        let duration = aether.duration
        // Settings › Feeds "Double tap jumps to markers": a whole scene with markers goes to
        // the next / previous one. Back needs 2 s of distance, so a second tap moves on to
        // the marker before instead of landing on the same one again.
        if TabManager.shared.feedsDoubleTapMarkers, effectivePlaybackSegment == nil, case .scene(let scene) = item {
            let now = aether.currentTime
            let markers = FeedsMarkerTimes.seconds(for: scene.id).filter { duration <= 0 || $0 < duration }
            let marker = delta > 0 ? markers.first(where: { $0 > now + 0.5 }) : markers.last(where: { $0 < now - 2 })
            if let marker {
                Task { await aether.seek(to: marker) }
                onInteraction()
                return true
            }
        }
        let raw = aether.currentTime + delta
        let target: Double
        if let segment = effectivePlaybackSegment {
            // Marker rows skip inside their segment only.
            target = segment.fileTime(forRelative: raw - segment.start)
        } else {
            target = duration > 0 ? min(max(0, raw), duration) : max(0, raw)
        }
        Task { await aether.seek(to: target) }
        onInteraction()
        return true
    }

    // MARK: Swipe to scrub

    /// Length of the time bar's axis: the marker's segment or the whole file.
    private var scrubbableDuration: Double {
        let length = effectivePlaybackSegment?.length ?? aetherEngine?.duration ?? 0
        return length.isFinite ? length : 0
    }

    /// Swiping sideways on the video scrubs from the current position, through the same
    /// `ScrubberState` contract as the time bar (`seeking` first, then `time` and `seekTarget`).
    private var swipeScrubDrag: SidewaysDrag {
        SidewaysDrag(
            canBegin: {
                TabManager.shared.feedsSwipeScrub
                    && isPlaybackActive && !isMenuOpen && !item.isAnimated && !isFastForwarding && !isRewinding
                    && !scrubberState.seeking && aetherEngine?.hasFirstFrame == true && scrubbableDuration > 0
            },
            onBegan: {
                HapticManager.selection()
                scrubberState.seeking = true
                withAnimation(.easeOut(duration: 0.15)) { swipeScrubStart = scrubberState.time }
            },
            onMoved: { distance in
                guard let start = swipeScrubStart, isActive else { return }
                let target = FeedSwipeScrub.target(start: start, distance: distance,
                                                   width: mediaSizeBox.size.width, duration: scrubbableDuration)
                scrubberState.time = target
                scrubberState.seekTarget = target
            },
            onEnded: {
                guard swipeScrubStart != nil else { return }
                withAnimation(.easeOut(duration: 0.2)) { swipeScrubStart = nil }
                // Paged away meanwhile: the bar already belongs to the next row.
                guard isActive else { return }
                scrubberState.seekTarget = scrubberState.time
                scrubberState.seeking = false
                onInteraction()
            }
        )
    }

    private func startFastForwardBoost(on aether: AetherSceneEngine, extraRate: Double) {
        fastForwardBoostTimer?.invalidate()
        fastForwardBoostTimer = nil
        guard extraRate > 0.01 else { return }
        let step = 0.25 * extraRate
        // Marker rows: the boost must not run past the segment end (the row loops / advances there).
        let segmentEnd = effectivePlaybackSegment?.end
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak aether] _ in
            Task { @MainActor in
                guard let aether else { return }
                let duration = aether.duration
                var target = aether.currentTime + step
                if duration > 0 { target = min(target, max(0, duration - 0.5)) }
                if let segmentEnd { target = min(target, max(0, segmentEnd - 0.3)) }
                await aether.seek(to: target)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        fastForwardBoostTimer = timer
    }

    /// Hold on the right half runs the Feeds hold speed forward, on the left half backwards.
    private func handleLongPress(_ isPressed: Bool, at location: CGPoint) {
        guard !item.isAnimated, let aether = aetherEngine else { return }
        // "Hold to speed up" off: no new hold, but one that is running still ends.
        guard TabManager.shared.holdSpeedFeeds > 0 || isFastForwarding || isRewinding else { return }

        if isPressed, mediaSizeBox.size.width > 0, isOnLeftHalf(location) {
            setRewinding(true, on: aether)
        } else if !isPressed, isRewinding {
            setRewinding(false, on: aether)
        } else if isPressed {
            // Like `AetherSceneSurface.setFastForwarding`: on a paused row the boost timer
            // still stepped the playhead, so a hold visibly scrubbed a row shown as paused.
            guard aether.isPlaying else { return }
            HapticManager.selection()
            // Settings › Playback › "Hold to speed up — Feeds". The engine plays video at
            // most 2×; anything above is made up by stepping the playhead forward.
            let target = Float(TabManager.shared.holdSpeedFeeds)
            let native = min(target, aether.maxNativeRate)
            aether.rate = native
            startFastForwardBoost(on: aether, extraRate: Double(target - native))
            withAnimation {
                isFastForwarding = true
            }
        } else {
            fastForwardBoostTimer?.invalidate()
            fastForwardBoostTimer = nil
            aether.rate = 1.0
            withAnimation {
                isFastForwarding = false
            }
        }
        onInteraction()
    }

    /// Like `AetherSceneSurface.setRewinding`: the engine does not play backwards, so it pauses
    /// and the playhead steps back 0.25 s × the Feeds hold speed four times a second (straight
    /// seeks, no play in between); on release the previous play state comes back. Marker rows
    /// stop at their segment start.
    private func setRewinding(_ active: Bool, on aether: AetherSceneEngine) {
        guard active != isRewinding else { return }
        if active {
            guard aether.hasFirstFrame, aether.currentTime > 0 else { return }
            HapticManager.selection()
            wasPlayingBeforeRewind = aether.isPlaying
            aether.pause()
            rewindPosition = aether.currentTime
            rewindStart = (aether.currentTime, Date())
            let lowerBound = effectivePlaybackSegment?.start ?? 0
            let speed = TabManager.shared.holdSpeedFeeds
            let timer = Timer(timeInterval: 0.25, repeats: true) { [weak aether] _ in
                Task { @MainActor in
                    // `cleanupPlayer` stops a hold whose row goes away.
                    guard let aether, isRewinding else { return }
                    let elapsed = Date().timeIntervalSince(rewindStart.date)
                    let target = max(lowerBound, rewindStart.position - elapsed * speed)
                    rewindPosition = target
                    await aether.seek(to: target)
                    if target <= lowerBound { stopRewinding(resume: true, on: aether) }
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            rewindTimer = timer
            withAnimation { isRewinding = true }
        } else {
            stopRewinding(resume: true, on: aether)
        }
        onInteraction()
    }

    private func stopRewinding(resume: Bool, on aether: AetherSceneEngine?) {
        rewindTimer?.invalidate()
        rewindTimer = nil
        guard isRewinding else { return }
        if resume, wasPlayingBeforeRewind, let aether {
            Task {
                await aether.seek(to: rewindPosition)
                aetherPlayIfAllowed()
            }
        }
        wasPlayingBeforeRewind = false
        withAnimation { isRewinding = false }
    }

    /// The engine gave up on this row — say so instead of leaving a black cell.
    @ViewBuilder
    private var playbackErrorOverlay: some View {
        if let message = engineErrorMessage {
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 28, weight: .semibold))
                Text(message)
                    .font(.system(size: 13))
                    .multilineTextAlignment(.center)
            }
            .foregroundColor(.white.opacity(0.85))
            .padding(.horizontal, 32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var fastForwardOverlay: some View {
        if isFastForwarding || isRewinding {
            VStack {
                HStack(spacing: 6) {
                    Image(systemName: isRewinding ? "chevron.left.2" : "chevron.right.2")
                        .font(.system(size: 32, weight: .black))
                    // The configured Feeds hold speed, so 3× reads as 3× while it runs.
                    Text(TabManager.holdSpeedLabel(TabManager.shared.holdSpeedFeeds))
                        .font(.system(size: 20, weight: .bold).monospacedDigit())
                }
                    .foregroundColor(.white)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 14)
                    .stashyGlass(shape: Capsule())
                    // Below the filter chip row: at 130 the badge sat on top of an active
                    // performer / tag chip.
                    .padding(.top, 200)
                Spacer()
            }
            .transition(.opacity)
        }
    }

    @ViewBuilder
    private var swipeScrubOverlay: some View {
        if let start = swipeScrubStart {
            // With the time bar on screen the preview still sits above the bar.
            SwipeScrubBadge(state: scrubberState, start: start, showsPreview: !isUIVisible)
                .padding(.top, 200)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .allowsHitTesting(false)
                .transition(.opacity)
        }
    }

    private var showsCenterPlayButton: Bool {
        !item.isAnimated && !isPlaying && isUIVisible && !isUserScrolling
    }

    private func startPlaybackFromCenterButton() {
        isPlaying = true
        if !isRotating { aetherPlayIfAllowed() }
        onInteraction()
    }

    /// Drawn only: its tap is `handleMediaTap`. As a full-page tap target it swallowed every
    /// touch of a paused row, so holding the left half could not rewind it.
    @ViewBuilder
    private var playButtonOverlay: some View {
        if showsCenterPlayButton {
            CenterPlayButton(action: startPlaybackFromCenterButton)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var bottomBarOverlay: some View {
        if isUIVisible {
            bottomOverlay
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    @ViewBuilder
    private var bottomOverlay: some View {
        VStack(spacing: 0) {
            // Rating overlay (expands upward)
            if showRatingOverlay {
                    let rating = item.rating100 ?? 0
                    HStack {
                        StarRatingView(
                            rating100: rating,
                            isInteractive: true,
                            size: 28,
                            spacing: 10,
                            isVertical: false
                        ) { newRating in
                            onRatingChanged(newRating)
                            onInteraction()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                                withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                                    showRatingOverlay = false
                                }
                            }
                        }
                    }
                    .padding(.vertical, 10)
                    .padding(Edge.Set.horizontal, 16)
                    .stashyGlass(shape: Capsule())
                    .padding(Edge.Set.bottom, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                

                // 3. Full-width progress bar moved to reelsFloatingBar
            }
        .sheet(isPresented: $showStashSyncSheet) {
            #if !os(tvOS)
            StashSyncSheet()
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            #endif
        }
    }
    

    @ViewBuilder
    private func performerLabel(for item: ReelsViewBody.ReelItemData) -> some View {

        if let performer = item.performers.first {
            Button(action: { onPerformerTap(performer) }) {
                Text(performer.name)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(.white)
                    .shadow(color: .black.opacity(0.5), radius: 2, x: 0, y: 1)
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private func titleLabel(for item: ReelsViewBody.ReelItemData) -> some View {
        if let title = item.title, !title.isEmpty {
            Group {
                if let scene = item.titleLinkScene {
                    // Read when the page opens, not when this row was drawn.
                    NavigationLink(destination: LazyView {
                        let live: Double? = aetherCurrentTime ?? (isActive ? scrubberState.time : nil)
                        return SceneDetailView(scene: item.titleLinkScene(livePosition: live) ?? scene, autoPlay: item.titleLinkAutoPlays(livePosition: live), autoPlayStartAt: item.titleLinkStartAt)
                    }) {
                        titleText(title, item: item)
                    }
                    .buttonStyle(.plain)
                } else {
                    titleText(title, item: item)
                }
            }
        }
    }

    @ViewBuilder
    private func titleText(_ title: String, item: ReelsViewBody.ReelItemData) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .foregroundColor(.white.opacity(0.9))
                .lineLimit(1)
                .shadow(color: .black.opacity(0.5), radius: 2, x: 0, y: 1)
            
            // Download Indicator
            let sceneId: String? = {
                if case .scene(let s) = item { return s.id }
                if case .marker(let m) = item { return m.scene?.id }
                if case .preview(let s) = item { return s.id }
                return nil
            }()
            
            if let sId = sceneId, DownloadManager.shared.isDownloaded(id: sId) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundColor(.white)
                    .padding(3)
                    .background(Color.green)
                    .clipShape(Circle())
                    .shadow(radius: 2)
            }
        }
    }
    
    
    /// Self-healing for the known "first reel stays black on initial load" stall:
    /// if the active row should be playing but the engine is missing or not actually
    /// playing, rebuild it. Covers lost play triggers, audio-session hiccups and
    /// load races that deterministic review could not pin down.
    /// Markers and previews are generated files; a missing one loads without an error and just
    /// never produces anything. Waiting for the watchdog's rebuild cost six seconds on a dead
    /// row, so after one second without media the server is asked whether the file is there at
    /// all — a 404 skips the row at once, anything else keeps waiting (slow link, big file).
    private func armMediaAvailabilityProbe() {
        // Previews only: a marker row plays the scene's original, never a generated file.
        guard case .preview = item else { return }
        mediaProbeTask?.cancel()
        mediaProbeTask = Task { @MainActor in
            if await cancellableSleep(nanoseconds: 1_000_000_000) { return }
            guard self.isActive, !self.hasUsableMedia, let url = self.item.videoURL else { return }
            // Same probe as the feed's lookahead: a one-byte range GET, and only a definite
            // 404/410 means "no file". A HEAD got a 405 from Stash's marker stream route and
            // every 4xx counted, so rows that were loading fine were thrown out after a second.
            guard await ReelsViewBody.generatedFileIsMissing(at: url) else { return }
            guard self.isActive, !self.hasUsableMedia else { return }
            AppLog.error("🎬 Reel: the server has no file for this row's media — skipping it")
            self.engineErrorMessage = tr("empty_playable_source")
            self.onPlaybackUnavailable()
        }
    }

    private func armPlaybackWatchdog() {
        guard !item.isAnimated else { return }
        armMediaAvailabilityProbe()
        playbackWatchdogTask?.cancel()
        playbackWatchdogTask = Task {
            if await cancellableSleep(nanoseconds: 2_500_000_000) { return }
            // NOTE: deliberately not gated on `isUserScrolling` — that flag can strand
            // `true` after initial programmatic scrolling, and this row is active
            // (never an off-screen flasher), so recovery is always safe here.
            // Also NOT gated on `isPlaying`: a missing player renders the row black, and
            // that has to be repaired whether or not the user wants playback running.
            guard self.isActive,
                  !ReelsPlayerRegistry.isPlaybackSuspended else { return }
            AppLog.debug("🎬 RS: watchdog \(self.item.id) engine=\(self.aetherEngine != nil) playing=\(self.isPlaying) moving=\(self.isPlaybackMoving) media=\(self.hasUsableMedia) error=\(self.aetherErrorMessage ?? "-")")

            if self.aetherEngine == nil {
                AppLog.error("🎬 Reel watchdog: active row has no engine — recovering (scrolling=\(self.isUserScrolling) playing=\(self.isPlaying))")
                // Build the engine either way so a frame appears; only start it when the
                // user actually wants playback.
                self.setupPlayer(forcePlay: self.isPlaying)
                if self.isPlaying {
                    self.aetherPlayIfAllowed()
                }
                return
            }

            // A dead engine never recovers on its own — rebuild it once. If the rebuilt
            // engine fails again, the error stands and the row reports it.
            if let message = self.aetherErrorMessage {
                // A preview the server never generated is a missing file, not a flaky engine:
                // a rebuild only kept the error on screen for another round.
                let isPreview: Bool = { if case .preview = self.item { return true }; return false }()
                guard !self.didRebuildAfterEngineError, !isPreview else {
                    AppLog.error("🎬 Reel watchdog: playback engine failed again (\(message))")
                    self.engineErrorMessage = message
                    self.onPlaybackUnavailable()
                    return
                }
                AppLog.error("🎬 Reel watchdog: playback engine failed (\(message)) — rebuilding once")
                self.didRebuildAfterEngineError = true
                self.cleanupPlayer()
                self.setupPlayer(forcePlay: true)
                return
            }

            // From here on the row has an engine. The kick and the rebuild are about *playback*,
            // so they respect a pause the user tapped in the last 2.5s; the "no media at all"
            // backstop below does not — a paused row still has a duration, a dead one never.
            if self.isPlaying {
                guard !self.isPlaybackMoving else {
                    // Playing but no decoded frame surfaced yet — force the readiness fallback.
                    if !self.videoSurfaceReadiness.showsDecodedVideo {
                        AppLog.error("🎬 Reel watchdog: playing without decoded surface — forcing visibility")
                        self.videoSurfaceReadiness.markFrameReady()
                    }
                    return
                }
                self.aetherPlayIfAllowed()

                if await cancellableSleep(nanoseconds: 1_200_000_000) { return }
                guard self.isActive else { return }
                if self.isPlaying, !self.isPlaybackMoving {
                    AppLog.error("🎬 Reel watchdog: playback stalled after kick — rebuilding")
                    self.cleanupPlayer()
                    self.setupPlayer()
                    self.aetherPlayIfAllowed()
                }
                if await cancellableSleep(nanoseconds: 1_500_000_000) { return }
            } else {
                if await cancellableSleep(nanoseconds: 2_700_000_000) { return }
            }

            // Backstop for a file that answers but plays nothing (a 0-byte generation, say):
            // the 404 case is already gone within a second through the availability probe.
            guard self.isActive else { return }
            if !self.isPlaybackMoving, !self.hasUsableMedia {
                // Slow storage (a NAS waking up) can take 5–10 s before the first frame. A file
                // the server does have is still loading, not missing: keep waiting, the engine's
                // own error path reports a real failure.
                if let url = self.item.videoURL, !(await ReelsViewBody.generatedFileIsMissing(at: url)) {
                    AppLog.debug("🎬 Reel watchdog: file is on the server, still loading — waiting")
                    return
                }
                guard self.isActive, !self.isPlaybackMoving, !self.hasUsableMedia else { return }
                AppLog.error("🎬 Reel watchdog: no playable media for this row — skipping it")
                self.engineErrorMessage = tr("empty_playable_source")
                self.onPlaybackUnavailable()
            }
        }
    }

    /// True once the engine knows the item's length or has shown a frame of it. A file the
    /// server never generated satisfies neither.
    private var hasUsableMedia: Bool {
        guard let engine = aetherEngine else { return false }
        if engine.hasFirstFrame { return true }
        let duration = engine.duration
        return duration.isFinite && duration > 0.05
    }

    private func disarmPlaybackWatchdog() {
        playbackWatchdogTask?.cancel()
        playbackWatchdogTask = nil
        mediaProbeTask?.cancel()
        mediaProbeTask = nil
    }

    /// Builds (or refreshes) this row's playback engine. One engine per row, created lazily.
    func setupPlayer(forcePlay: Bool = false) {
        // Animations are images — nothing to play.
        guard !item.isAnimated else { return }
        // Off-tab: do not create engines (loading would re-activate the audio session).
        guard !ReelsPlayerRegistry.isPlaybackSuspended else { return }

        // `onAppear` + scroll settle can both call `setupPlayer` in the same transition;
        // an existing engine only needs its callbacks re-bound (no reload, no flash).
        if let aether = aetherEngine {
            refreshAetherCallbacks()
            if !isRotating && (forcePlay || (isPlaying && isPlaybackActive)) {
                ReelsPlayerRegistry.playIfAllowed(aether)
            }
            return
        }

        playerSetupGeneration &+= 1

        guard let url = item.videoURL else {
            AppLog.error("🎬 Reel: no playable source for this row")
            engineErrorMessage = tr("empty_playable_source")
            onPlaybackUnavailable()
            return
        }

        guard let aether = try? AetherSceneEngine() else {
            AppLog.error("🎬 Reel: playback engine could not be created")
            engineErrorMessage = tr("playback_engine_unavailable")
            return
        }

        engineErrorMessage = nil
        aether.isMuted = isMuted
        // Full scenes — and markers, which play their scene's original — have server
        // transcodes to fall back to; clips and previews are their own file and keep the
        // ladder empty.
        if let scene = item.transcodeScene {
            aether.fallbackSources = scene.transcodeFallbackURLs
            aether.fallbackDeclaredDuration = scene.sceneDuration
        }
        aether.loopsAtEnd = engineLoopsAtEnd
        segmentEndHandled = false
        aether.setVideoGravity(shouldFill ? .resizeAspectFill : .resizeAspect)
        bindAetherCallbacks(on: aether)

        videoSurfaceReadiness.reset()
        aetherEngine = aether
        ReelsPlayerRegistry.register(aether)

        let autoplay = !isRotating && isActive && (forcePlay || isPlaying) && !ReelsPlayerRegistry.isFeedCovered
        // Marker rows open the original right at the marker, scene rows at their Feeds start
        // position — part of the load itself, so no seek races the first frame / autoplay.
        let start = rowStartTime
        let startAt: Double? = start > 0.05 ? start : nil
        FeedPreloader.shared.willLoad(url)
        Task { await aether.load(url: url, startAt: startAt, autoplay: autoplay) }

        // Initial duration guess from model.
        if let d = item.duration, d > 0 {
            if isActive { scrubberState.duration = d }
        }

        if isPlaying && isPlaybackActive && !isRotating {
            startPlaybackActivityTrackingIfNeeded()
        }
    }

    func incrementPlayCount() {
        guard TabManager.tracksActivity(for: item.sceneID ?? "") else { return }
        switch item {
        case .scene, .marker:
            onPlayCountChanged((item.playCount ?? 0) + 1)
        case .preview, .clip:
            break
        }
    }

    /// Count real playback only: time that elapsed while the row played and its playhead moved
    /// with it. Skipping away before the threshold must not call `sceneAddPlay`, and neither
    /// the start position nor a seek counts as watched.
    func noteReelsWatchProgress(playhead: Double) {
        switch item {
        case .scene, .marker: break
        case .preview, .clip: return
        }
        let watching = isPlaying && isPlaybackActive && !isRotating
            && !ReelsPlayerRegistry.isPlaybackSuspended
            && !scrubberState.seeking
            && aetherEngine?.isPlaying == true
        reelsWatchClock.sample(playhead: playhead, isPlaying: watching)
        guard watching else { return }
        guard !didCreditReelsWatch,
              reelsWatchClock.watchedSeconds >= reelsMinWatchSecondsBeforePlayCredit else { return }
        didCreditReelsWatch = true
        incrementPlayCount()
        playbackActivityTracker.flush()
    }

    private func configurePlaybackActivityTracker() {
        guard tracksPlaybackActivity, let sceneId = item.sceneID else { return }
        let vm = viewModel
        playbackActivityTracker.updatesResumeTime = {
            if case .scene = item { return true }
            return false
        }()
        playbackActivityTracker.onSave = { resumeTime, playDuration in
            guard playDuration > 0 || resumeTime != nil else { return }
            // Don't write last_played / resume until this reel has been watched 30s.
            guard self.didCreditReelsWatch else {
                self.heldReelsPlayDuration += max(0, playDuration)
                return
            }
            let durationToSave = playDuration + self.heldReelsPlayDuration
            self.heldReelsPlayDuration = 0
            vm.updateSceneResumeTime(
                sceneId: sceneId,
                resumeTime: resumeTime,
                playDuration: durationToSave
            ) { success in
                guard success, let resumeTime else { return }
                DispatchQueue.main.async {
                    NotificationCenter.default.post(
                        name: NSNotification.Name("SceneResumeTimeUpdated"),
                        object: nil,
                        userInfo: ["sceneId": sceneId, "resumeTime": resumeTime]
                    )
                }
            }
        }
    }

    func startPlaybackActivityTrackingIfNeeded() {
        guard tracksPlaybackActivity, item.sceneID != nil else { return }
        guard !ReelsPlayerRegistry.isPlaybackSuspended else { return }
        configurePlaybackActivityTracker()
        syncPlaybackActivityPosition()
        playbackActivityTracker.start()
    }

    func syncPlaybackActivityPosition() {
        guard tracksPlaybackActivity else { return }
        let current = aetherCurrentTime ?? scrubberState.time
        let duration = aetherDuration ?? scrubberState.duration
        playbackActivityTracker.setPosition(currentTime: current, duration: duration)
    }

    /// Tears the row's engine down and resets everything derived from it.
    func cleanupPlayer() {
        shutdownScrubPreview()
        stopRewinding(resume: false, on: nil)
        playerSetupGeneration &+= 1
        syncPlaybackActivityPosition()
        playbackActivityTracker.stop()
        didCreditReelsWatch = false
        reelsWatchClock.reset()
        heldReelsPlayDuration = 0
        cleanupAetherEngine()
        videoSurfaceReadiness.reset()
        playbackPresentationSize = nil
    }

    func seek(to time: Double) {
        guard let aether = aetherEngine else { return }
        reelsWatchClock.breakInterval()
        Task {
            await aether.seek(to: time)
            // While a finger scrubs, the video stays paused; the seek on release resumes it.
            if self.isPlaying && self.isPlaybackActive && !self.isRotating && !self.scrubberState.seeking {
                ReelsPlayerRegistry.playIfAllowed(aether)
            }
        }
    }

    private func startAnimationAdvanceTimer() {
        // Only advance if continuous play is enabled
        guard tabManager.reelsContinuousPlay else { return }
        cancelAnimationAdvanceTimer()
        let duration = item.duration ?? 5.0
        animationAdvanceTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { _ in
            onVideoEnded()
        }
    }

    private func cancelAnimationAdvanceTimer() {
        animationAdvanceTimer?.invalidate()
        animationAdvanceTimer = nil
    }
}

#endif
