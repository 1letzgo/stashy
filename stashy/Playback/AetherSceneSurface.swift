//
//  AetherSceneSurface.swift
//  stashy
//
//  SwiftUI surface for the optional playback engine in Scene Detail.
//  Deliberately minimal: the engine has no AVKit transport bar, so this
//  draws the few controls the detail screen needs (play/pause, a slim
//  time bar, and PiP where the route actually owns an AVPlayerLayer).
//

#if !os(tvOS) && canImport(AetherEngine)

import SwiftUI
import AVFoundation
import AVKit
import MediaPlayer
import AetherEngine

struct AetherSceneSurface: View {
    @ObservedObject var engine: AetherSceneEngine
    let posterURL: URL?
    @Binding var isMuted: Bool
    var onSeek: (Double) -> Void
    /// On-device live captions (AI Subs). Second source for the same overlay; an embedded or
    /// sidecar subtitle track always wins when one is selected.
    var liveCaptionText: String = ""
    /// Enters or leaves the host's own fullscreen presentation. nil hides the button.
    var onToggleFullscreen: (() -> Void)?
    /// Only drives the button's glyph — the host owns the actual presentation state.
    var isFullscreen: Bool = false
    /// Markers (start + title) drawn on the time bar and used by the marker jumps. Empty hides them.
    var markers: [AetherTimeBarMarker] = []
    private var markerSeconds: [Double] { markers.map(\.seconds) }
    /// Opens the host's add-marker flow at the current time. nil hides the button.
    var onAddMarker: (() -> Void)? = nil
    /// Host-provided rows for the "…" menu (scene tools such as AI Motion or cover capture).
    var extraMenuItems: () -> [PlayerMenuItem] = { [] }
    /// Host menus placed right under the video's Subtitles menu (AI subtitles). Kept separate
    /// on purpose: the video's own tracks and generated captions are different things.
    var subtitleMenuExtras: () -> [PlayerMenuItem] = { [] }
    /// Called when the user picks one of the video's tracks, so the host can end its own
    /// captions — only one subtitle line at a time.
    var onHostSubtitleOff: () -> Void = {}
    /// The "…" menu closed — the host resets transient menu state (an expanded picker).
    var onOptionsMenuClosed: () -> Void = {}
    /// Stash's scrubber sprite sheet for this scene. Read instantly and available from the
    /// first second; frame extraction only runs when a scene has none.
    var scrubSprites: SceneScrubSprites? = nil

    @ObservedObject private var tabManager = TabManager.shared
    @StateObject private var pip = AetherPictureInPictureCoordinator()
    @State private var airPlayTrigger = AetherAirPlayTrigger()
    @State private var systemVolume = AetherSystemVolumeControl()

    @State private var areControlsVisible = true
    /// Fullscreen auto-rotate to landscape ran for this surface.
    @State private var didAutoRotate = false
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var isHingeHalfOpen = false
    @State private var horizontalFold: FoldRegion?
    #endif
    /// Fullscreen only: crop to fill the whole screen instead of letterboxing.
    @State private var fillsScreen = false
    /// Pinch zoom of the picture (`PlayerPinchZoom.swift`). Never read in this body: only the
    /// video wrapper and the gesture modifier observe it, so a pinch does not re-run the surface.
    @State private var zoom = PlayerZoomModel()
    @State private var controlsHideToken = UUID()
    /// True while the UIKit "…" menu is on screen — the auto-hide timer rests until it goes.
    @State private var isOptionsMenuOpen = false
    @State private var isScrubbing = false
    @State private var scrubSeconds: Double = 0
    /// Position a sideways swipe on the picture began at; nil while none is running.
    @State private var swipeScrubStart: Double?
    /// Last good scrub still. A nil result from the engine is transient, so it is never
    /// written back — the previous frame stays up until a better one arrives.
    @State private var scrubPreviewImage: UIImage?
    @State private var scrubPreviewTask: Task<Void, Never>?
    @State private var scrubPreviewPendingSeconds: Double?
    /// Surface height, so the inline card can use the same layout at smaller sizes.
    @State private var surfaceHeight: CGFloat = 0
    @State private var surfaceSize: CGSize = .zero
    /// Hold anywhere on the picture: 2× while pressed (same as Feeds), previous rate after.
    @State private var isFastForwarding = false
    /// Above the engine's native cap (2× for video) the hold speed is made up by stepping the
    /// playhead forward on a timer while the engine plays at its cap.
    @State private var fastForwardBoostTimer: Timer?
    /// The line on screen. Follows `displayedSubtitleText`, but an empty moment between two
    /// cues (or two live-caption updates) is bridged instead of blanking the line — that gap
    /// made the subtitle flash off and fade back in.
    @State private var shownSubtitleText: String?
    @State private var subtitleClearToken = UUID()
    @State private var rateBeforeFastForward: Float = 1
    @State private var fastForwardArmTask: DispatchWorkItem?
    /// Hold left of the play button: 2× backwards. The engine has no negative rate, so this is
    /// a paused scrub — half a second back every quarter second — resumed on release.
    @State private var isRewinding = false
    @State private var wasPlayingBeforeRewind = false
    @State private var rewindTimer: Timer?
    /// Position the rewind has reached. Kept here rather than read back from the engine: a
    /// landed seek reports its time a beat later, and reading it made each step shorter.
    @State private var rewindPosition: Double = 0
    /// Mirrors of engine state that is not observable, so the slider and the speed menu redraw.
    @State private var volumeLevel: Float = 1
    @State private var playbackRate: Float = 1
    #if DEBUG
    @State private var showsDebugStats = false
    #endif

    private var displayedTime: Double {
        isScrubbing ? scrubSeconds : engine.currentTime
    }

    var body: some View {
        ZStack {
            // Picture and backdrop run edge to edge (under the notch and home indicator in
            // fullscreen); the overlays below stay inside the safe area so they remain
            // reachable. Inline the surface has no safe-area inset, so this is a no-op there.
            Color.black
                .ignoresSafeArea()

            PlayerZoomedVideo(model: zoom) {
                AetherPlayerSurface(engine: engine.engine)
            }
                .padding(.bottom, tabletopPictureInset)
                .ignoresSafeArea()

            if !engine.hasPresentedFrame {
                posterPlaceholder
                    .ignoresSafeArea()
            }

            if let message = engine.errorMessage {
                errorLabel(message)
            }

            subtitleOverlay

            fastForwardOverlay

            swipeScrubOverlay

            transportOverlay
                // Fullscreen: keep the controls inside the picture. A 16:9 file in landscape
                // is pillarboxed, and controls hanging into the black bars read as clipped.
                .padding(.horizontal, videoHorizontalInset)
                .padding(.top, tabletopControlsInset)

            #if DEBUG
            if showsDebugStats {
                debugStatsCaption
            }
            #endif
        }
        .contentShape(Rectangle())
        // Keyboard insets (a sheet's text field over this surface) must not resize the surface.
        .ignoresSafeArea(.keyboard)
        // Paused from outside (app background, another tab): bring the controls up so the
        // play button shows instead of a bare still frame. Playing again lets them fade.
        .onChange(of: engine.isPlaying) { _, playing in
            if playing {
                if areControlsVisible { scheduleControlsHide() }
            } else if !isRewinding, !isScrubbing, !isFastForwarding {
                withAnimation(.easeInOut(duration: 0.15)) { areControlsVisible = true }
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            // Rotation reports a new size every animation frame, and each assignment
            // re-evaluates this whole surface even when nothing moved by a visible amount.
            // The device watchdog killed the app mid-rotation over exactly that churn.
            guard abs(size.width - surfaceSize.width) > 0.5
                    || abs(size.height - surfaceSize.height) > 0.5 else { return }
            surfaceHeight = size.height
            surfaceSize = size
            applyFillForGeometry()
        }
        #if os(iOS)
        .onGeometryChange(for: FoldRegion?.self) { proxy in
            proxy.foldRegion.flatMap { $0.isVertical ? nil : $0 }
        } action: { horizontalFold = $0 }
        .observesHalfOpenHinge($isHingeHalfOpen)
        // Folding or unfolding the iPhone Duo mid-fullscreen: the inner display ignores
        // orientation requests, so no narrowed mask may stay behind, and the closed phone gets
        // the same auto-rotate as a fresh fullscreen.
        .onChange(of: horizontalSizeClass == .regular && verticalSizeClass == .regular) { _, isRegularBoth in
            guard isFullscreen else { return }
            didAutoRotate = false
            if isRegularBoth {
                Self.freeOrientationLock()
            } else {
                rotateToLandscapeForWideVideo()
            }
        }
        #endif
        #if os(macOS)
        .modifier(MacPlayerKeyboard(
            onTogglePlay: {
                engine.togglePlayPause()
                revealControls()
            },
            onSkip: { skip(by: $0) },
            onVolume: { delta in setVolume(min(1, max(0, volumeLevel + delta))) },
            onToggleMute: {
                isMuted.toggle()
                ScenePlayerMute.remember(isMuted)
                revealControls()
            },
            onExitFullscreen: isFullscreen ? onToggleFullscreen : nil
        ))
        #endif
        .onReceive(NotificationCenter.default.publisher(for: .stashyHardwareVolumeChanged)) { _ in
            volumeLevel = Self.systemOutputVolume(engine: engine)
        }
        .onAppear {
            HardwareVolumeMonitor.shared.start()
            // This surface draws cues, so it is the one that may auto-pick a track
            // ("Show subtitles automatically"); card previews never set this.
            engine.autoSelectsPreferredSubtitleTrack = true
            // The slider is the system volume, so it follows the hardware buttons. The
            // engine's own level is left alone: writing it here cleared the host's mute
            // (the volume setter un-mutes), so a muted scene started with sound.
            volumeLevel = Self.systemOutputVolume(engine: engine)
            #if os(macOS)
            systemVolume.engine = engine
            #endif
            playbackRate = engine.rate
            pip.update(layer: pipLayerIfEnabled)
            pip.onActiveChange = { [weak engine] active in
                engine?.setPictureInPictureActive(active)
            }
            scheduleControlsHide()
        }
        // Give the transport a few seconds once there is something to look at, so the mute and
        // PiP controls are found before the overlay hides itself.
        .onChange(of: engine.hasFirstFrame) { _, ready in
            if ready { revealControls() }
        }
        // The engine swaps its layer on every load, so the controller has to follow it.
        .onChange(of: engine.pipPlayerLayer.map(ObjectIdentifier.init)) { _, _ in
            pip.update(layer: pipLayerIfEnabled)
        }
        // Setting off → no controller at all, so the system can never start PiP on its own
        // (it did when the app resigned active, e.g. for the share sheet).
        .onChange(of: tabManager.isPiPEnabled) { _, _ in
            pip.update(layer: pipLayerIfEnabled)
        }
        .onAppear {
            // The gravity lives on the engine and outlives this view; every surface starts
            // letterboxed, and the fill mode is opted into per fullscreen session.
            fillsScreen = false
            engine.setVideoGravity(.resizeAspect)
            applyAutoZoomIfNeeded()
        }
        // `sourceSize` is not published; the first frame is, and it is the point the size is
        // settled — Autozoom needs both that and the surface geometry.
        .onChange(of: engine.hasFirstFrame) { _, ready in
            if ready { applyAutoZoomIfNeeded() }
            // The video size is only known now when fullscreen opened before the first frame.
            if ready, isFullscreen { rotateToLandscapeForWideVideo() }
        }
        // The fullscreen surface is created with `isFullscreen: true` (no change to observe).
        .onAppear {
            if isFullscreen { rotateToLandscapeForWideVideo() }
        }
        .onChange(of: isFullscreen) { _, fullscreen in
            applyFillForGeometry()
            if fullscreen { rotateToLandscapeForWideVideo() }
        }
        .onChange(of: fillsScreen) { _, fills in
            engine.setVideoGravity(fills ? .resizeAspectFill : .resizeAspect)
        }
        .onDisappear {
            rewindTimer?.invalidate()
            rewindTimer = nil
            stopFastForwardBoost()
            if isFullscreen {
                engine.setVideoGravity(.resizeAspect)
                // Every fullscreen host (scene detail, downloads) gets the orientation back.
                Self.releaseOrientationOverride()
            }
            pip.update(layer: nil)
            endScrubPreview()
        }
    }

    // MARK: - Poster / error

    @ViewBuilder
    private var posterPlaceholder: some View {
        ZStack {
            if let posterURL {
                CustomAsyncImage(url: posterURL) { @MainActor loader in
                    if let image = loader.image {
                        image
                            .resizable()
                            .scaledToFit()
                    } else {
                        Color.black
                    }
                }
            }
            ProgressView()
                .progressViewStyle(.circular)
                .tint(.white)
                // Below a centred play button instead of behind it.
                .offset(y: tabManager.playerCenterControls ? playButtonSize / 2 + 20 : 0)
        }
        .allowsHitTesting(false)
        .transition(.opacity)
    }

    @ViewBuilder
    private func errorLabel(_ message: String) -> some View {
        VStack {
            Spacer()
            Text(message)
                .font(.caption)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.black.opacity(0.65), in: Capsule())
                .padding(.bottom, 46)
        }
        .allowsHitTesting(false)
    }

    // MARK: - Subtitles

    /// Embedded/sidecar cue first, live ASR second — never both at once.
    private var displayedSubtitleText: String? {
        if let text = engine.currentSubtitleText, !text.isEmpty { return text }
        let live = liveCaptionText.trimmingCharacters(in: .whitespacesAndNewlines)
        return live.isEmpty ? nil : live
    }

    /// Cue size multiplier: the configured point size is meant for the inline card, fullscreen
    /// gets the same step up the rest of the chrome takes.
    private var subtitleScale: CGFloat { isFullscreen ? 1.3 : 1 }

    /// The engine draws nothing itself: the host renders the cue covering the current source time.
    @ViewBuilder
    private var subtitleOverlay: some View {
        ZStack {
            if let bitmap = engine.currentSubtitleImage {
                subtitleImage(bitmap)
            }
            if let text = shownSubtitleText {
                VStack {
                    Spacer()
                    StashySubtitleText(text: text,
                                       scale: subtitleScale,
                                       style: tabManager.subtitleStyle)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 14)
                }
                // Text swaps snap; no fade that would blink on every cue change.
                .transaction { $0.animation = nil }
            }
        }
        .allowsHitTesting(false)
        .onAppear { shownSubtitleText = displayedSubtitleText }
        .onChange(of: displayedSubtitleText) { _, newText in
            if let newText {
                subtitleClearToken = UUID()
                shownSubtitleText = newText
            } else {
                // Only clear once the gap outlasts a cue boundary.
                let token = UUID()
                subtitleClearToken = token
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    guard subtitleClearToken == token else { return }
                    shownSubtitleText = nil
                }
            }
        }
    }

    /// Bitmap cues carry a [0, 1] rect against their own composition canvas, so they are mapped
    /// onto the aspect-fitted video rect. An empty rect falls back to bottom-centre.
    @ViewBuilder
    private func subtitleImage(_ cue: AetherSubtitleImageCue) -> some View {
        GeometryReader { geo in
            let aspect: CGFloat? = (cue.canvasSize.width > 0 && cue.canvasSize.height > 0)
                ? cue.canvasSize.width / cue.canvasSize.height
                : nil
            let rect = Self.videoRect(in: geo.size, aspect: aspect)
            let image = Image(decorative: cue.image, scale: 1)

            if cue.position.width > 0, cue.position.height > 0 {
                image
                    .resizable()
                    .frame(width: max(1, rect.width * cue.position.width),
                           height: max(1, rect.height * cue.position.height))
                    .position(x: rect.minX + rect.width * cue.position.midX,
                              y: rect.minY + rect.height * cue.position.midY)
            } else {
                image
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: rect.width, maxHeight: rect.height * 0.3)
                    .position(x: rect.midX, y: rect.maxY - rect.height * 0.16)
            }
        }
    }

    /// Aspect-fit rect for the video inside the surface; without a known aspect the surface itself is it.
    private static func videoRect(in size: CGSize, aspect: CGFloat?) -> CGRect {
        guard let aspect, aspect > 0, size.width > 0, size.height > 0 else {
            return CGRect(origin: .zero, size: size)
        }
        let containerAspect = size.width / size.height
        if containerAspect > aspect {
            let width = size.height * aspect
            return CGRect(x: (size.width - width) / 2, y: 0, width: width, height: size.height)
        } else {
            let height = size.width / aspect
            return CGRect(x: 0, y: (size.height - height) / 2, width: size.width, height: height)
        }
    }

    // MARK: - Transport

    // MARK: Metrics
    //
    // One layout for both surfaces; the inline card is simply too short for the fullscreen
    // sizes, so the same groups shrink and the volume slider drops out (mute stays).
    /// Compact control sizes for the inline card and for fullscreen — the large set was
    /// out of proportion next to the inline player. The regular set stays for big inline
    /// surfaces (iPad).
    /// Also for a surface that is tall enough but narrow (the scene page's landscape column
    /// on a phone): the regular set needs about 600 pt of width and ran off both edges.
    private var isCompact: Bool {
        isFullscreen
            || (surfaceHeight > 0 && surfaceHeight < 260)
            || (surfaceSize.width > 0 && surfaceSize.width < 600)
    }
    private var skipButtonSize: CGFloat { isCompact ? 44 : 66 }
    private var playButtonSize: CGFloat { isCompact ? 64 : 96 }
    /// Filling only makes sense where the picture is wider than tall on screen; in portrait it
    /// would cut away most of a 16:9 frame.
    private var isLandscape: Bool { surfaceSize.width > surfaceSize.height }
    /// Fullscreen in landscape: everything about zoom lives here — the button, the pinch and
    /// Autozoom.
    private var allowsFillControls: Bool { isFullscreen && isLandscape }

    /// Share of the picture a fill would cut off, 0 when the video matches the screen.
    private var fillCropFraction: Double? {
        guard let source = engine.sourceSize, source.width > 0, source.height > 0,
              surfaceSize.width > 0, surfaceSize.height > 0 else { return nil }
        let video = Double(source.width / source.height)
        let screen = Double(surfaceSize.width / surfaceSize.height)
        guard video > 0, screen > 0 else { return nil }
        return 1 - min(video / screen, screen / video)
    }

    /// Settings › Playback › "Autozoom": fills by itself while the loss stays small, so a 16:9
    /// scene uses the whole phone and a 21:9 film keeps its bars.
    /// Geometry changed: portrait (or inline) drops a fill that landscape had, then Autozoom
    /// decides again. Without the drop a rotation carried the crop into portrait, where it cuts
    /// away most of the frame.
    private func applyFillForGeometry() {
        if !allowsFillControls, fillsScreen { fillsScreen = false }
        applyAutoZoomIfNeeded()
    }

    private func applyAutoZoomIfNeeded() {
        guard tabManager.playerAutoZoom, allowsFillControls, !fillsScreen,
              let crop = fillCropFraction, crop <= TabManager.autoZoomMaximumCrop else { return }
        fillsScreen = true
    }
    private var centerSpacing: CGFloat { isCompact ? 24 : 70 }
    /// Width of the pillarbox on each side in fullscreen (aspect-fit), 0 when the picture
    /// spans the surface, is cropped to fill, or inline.
    private var videoHorizontalInset: CGFloat {
        // Landscape only: in portrait the bars are above and below the picture, and a source
        // whose reported size is off (rotation metadata, odd pixel aspect) squeezed the controls
        // into a sliver. Capped so the controls always keep a usable width.
        guard isFullscreen, !fillsScreen, let source = engine.sourceSize,
              source.width > 0, source.height > 0,
              surfaceSize.width > surfaceSize.height, surfaceSize.height > 0 else { return 0 }
        let videoWidth = min(surfaceSize.width, surfaceSize.height * source.width / source.height)
        let inset = max(0, (surfaceSize.width - videoWidth) / 2)
        let minimumControlsWidth: CGFloat = 520
        let maxInset = max(0, (surfaceSize.width - minimumControlsWidth) / 2)
        return min(inset, maxInset)
    }

    private var chromeButtonSize: CGFloat { isCompact ? 34 : 42 }
    private var showsVolumeSlider: Bool { !isCompact || isFullscreen }

    @ViewBuilder
    private var transportOverlay: some View {
        ZStack {
            // Left / right thirds take a double tap for -10 / +10 s (AVKit's gesture); the
            // middle third keeps a plain single tap so the most common play/pause tap never
            // waits out a double-tap window.
            HStack(spacing: 0) {
                tapRegion(doubleTapSkip: -tabManager.playerSkipSeconds, holdRewinds: true)
                tapRegion(doubleTapSkip: nil, holdRewinds: false)
                tapRegion(doubleTapSkip: tabManager.playerSkipSeconds, holdRewinds: false)
            }
            // A sideways swipe scrubs. Only on the free picture: the time bar and the volume
            // slider above keep their own drags.
            .modifier(PlayerSidewaysDragGesture(drag: swipeScrubDrag))
            // One finger pans a zoomed picture (the pinch itself is on the whole overlay below).
            .modifier(PlayerZoomPanGesture(model: zoom, engine: engine, fillsScreen: fillsScreen))

            // Opacity instead of structural insertion: a conditional `if` plus a transition
            // proved unreliable over the UIKit-hosted player view (the re-inserted controls
            // never became visible), while a plain opacity change always renders.
            // By default no transport over the picture: play/pause and the marker jumps sit in
            // their own pill right of the time bar (`timeBarTransport`), inline and fullscreen
            // alike. Settings › Playback › "Play button in the center" puts them here instead.
            // ±10 s stays on the double-tap regions, hold rewinds / fast-forwards.
            if tabManager.playerCenterControls {
                centerTransport
                    .transaction { $0.animation = nil }
                    // Out of the way of the scrub preview, which is as tall as the inline card.
                    .autoHiding(areControlsVisible && !isScrubbing)
            }

            // Top row: dismiss / expand plus the output-route capsule on the left, the volume
            // capsule on the right.
            // The row must never be wider than the surface: with close, rotate, PiP, AirPlay
            // and options next to a fixed 210 pt capsule it overflowed on a 375–402 pt wide
            // iPhone, and the overlay grew past the screen, so every control on it was cut off
            // at both edges. The volume capsule gives way first: narrower, then mute only.
            VStack {
                ViewThatFits(in: .horizontal) {
                    topRow(volumeWidth: 210)
                    topRow(volumeWidth: 130)
                    topRow(volumeWidth: nil)
                }
                // Hidden MPVolumeView: the only way to set the system volume from the slider.
                // Exactly one, outside `ViewThatFits`: it used to sit in every candidate row, so
                // a rotation in fullscreen (which switches the candidate) built a fresh
                // MPVolumeView mid-layout whose system slider showed up on screen and stayed
                // there until the next scene. Still under `autoHiding`, so the system volume HUD
                // shows / is suppressed exactly as before.
                .background(alignment: .topLeading) {
                    AetherSystemVolumeView(control: systemVolume)
                        .frame(width: 1, height: 1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                Spacer()
            }
            .autoHiding(areControlsVisible)

            // Bottom: the option capsule sits above the full-width time bar.
            VStack {
                Spacer()
                VStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Spacer(minLength: 0)
                        if engine.isUsingTranscodeFallback { transcodeTag }
                        bottomTrailingControls
                    }
                    // Add marker on the left of the time bar.
                    HStack(spacing: 8) {
                        if onAddMarker != nil { addMarkerButton }
                        timeBar
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
            .autoHiding(areControlsVisible)
        }
        // Pinch zooms the picture (up to 4×). Fullscreen landscape: a pinch from fit that lands
        // near the fill scale snaps to fill, a pinch closed while filled fits again — the two
        // states the fill button switches. On the whole overlay, so it also starts over the
        // controls (they are up while paused).
        .modifier(PlayerPinchZoomGestures(
            model: zoom,
            engine: engine,
            fillsScreen: $fillsScreen,
            allowsFill: allowsFillControls,
            isFullscreen: isFullscreen,
            onPinchBegan: {
                disarmHold()
                setFastForwarding(false)
                setRewinding(false)
            },
            onFillChanged: { revealControls() }
        ))
    }

    // MARK: Top leading

    @ViewBuilder
    private var topLeadingControls: some View {
        HStack(spacing: 10) {
            if onToggleFullscreen != nil {
                dismissOrExpandButton
            }
            #if os(iOS)
            if isFullscreen, !ignoresRotateRequests { rotateButton }
            #endif
            routeCapsule
        }
    }

    /// Fullscreen closes with an `xmark`; inline the same slot enters fullscreen.
    @ViewBuilder
    private var dismissOrExpandButton: some View {
        Button {
            HapticManager.light()
            onToggleFullscreen?()
            revealControls()
        } label: {
            glassCircle(systemName: isFullscreen ? "xmark" : "arrow.up.left.and.arrow.down.right",
                        diameter: chromeButtonSize)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isFullscreen ? tr("action_close") : tr("full_screen"))
    }

    /// The layer the PiP controller may bind to — nil while PiP is switched off in Settings.
    private var pipLayerIfEnabled: AVPlayerLayer? {
        tabManager.isPiPEnabled ? engine.pipPlayerLayer : nil
    }

    private var showsPiPButton: Bool {
        pip.isAvailable && tabManager.isPiPEnabled && AVPictureInPictureController.isPictureInPictureSupported()
    }

    /// The route picker only does anything on a route that owns an AVPlayer; the software route
    /// decodes into its own layer and cannot be mirrored.
    private var airPlayIsReady: Bool {
        engine.pipPlayerLayer != nil
    }

    /// Which route a session gets is only known once it has a picture, so waiting for that let
    /// the button pop into the row seconds after the others. It is therefore in place from the
    /// start, greyed out, and only disappears where the settled route cannot mirror at all.
    private var showsAirPlayButton: Bool {
        guard !tabManager.hidesPlayerAirPlayButton else { return false }
        return airPlayIsReady || !engine.hasFirstFrame
    }

    @ViewBuilder
    private var routeCapsule: some View {
        if showsPiPButton {
            HStack(spacing: 2) {
                pipButton
            }
            .padding(.horizontal, 6)
            .frame(height: chromeButtonSize)
            .stashyGlass(shape: Capsule())
        }
    }

    private func topRow(volumeWidth: CGFloat?) -> some View {
        HStack(alignment: .top, spacing: 10) {
            topLeadingControls
            Spacer(minLength: 12)
            optionsMenu
            // AirPlay sits left of the volume/mute capsule, not in the options menu:
            // one tap to the route sheet is what people reach for.
            if showsAirPlayButton { airPlayButton }
            volumeControls(width: volumeWidth)
        }
    }

    // MARK: Volume

    /// `width == nil` drops the slider and keeps the mute button — the fallback when the row
    /// has no room for a capsule.
    @ViewBuilder
    private func volumeControls(width: CGFloat?) -> some View {
        if showsVolumeSlider, let width {
            HStack(spacing: 12) {
                volumeSlider
                muteButton
            }
            .padding(.leading, 16)
            .padding(.trailing, 10)
            .frame(width: width, height: chromeButtonSize)
            .stashyGlass(shape: Capsule())
        } else {
            muteButton
                .frame(width: chromeButtonSize, height: chromeButtonSize)
                .stashyGlass(shape: Circle())
        }
    }

    /// Custom track rather than a `Slider`: the stock control cannot be made this thin, and the
    /// engine's volume is not observable, so the level is mirrored in `volumeLevel`.
    @ViewBuilder
    private var volumeSlider: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let level = CGFloat(isMuted ? 0 : min(max(volumeLevel, 0), 1))
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.3))
                Capsule()
                    .fill(Color.white)
                    .frame(width: width * level)
            }
            .frame(height: 4)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        setVolume(Float(min(max(0, value.location.x), width) / width))
                    }
                    .onEnded { value in
                        setVolume(Float(min(max(0, value.location.x), width) / width))
                    }
            )
        }
        .frame(height: 22)
        .accessibilityLabel(tr("volume"))
    }

    /// iOS: the system output volume (the slider drives it). macOS has no app-settable system
    /// volume, so the slider is the engine's own level there.
    private static func systemOutputVolume(engine: AetherSceneEngine) -> Float {
        #if os(iOS)
        AVAudioSession.sharedInstance().outputVolume
        #else
        engine.volume
        #endif
    }

    /// Dragging the slider is an unmute: the level is what the user asked for. The level is
    /// pushed to the system volume through the hidden MPVolumeView.
    private func setVolume(_ level: Float) {
        volumeLevel = level
        if level > 0, isMuted {
            isMuted = false
            ScenePlayerMute.remember(false)
        }
        systemVolume.set(level)
        revealControls()
    }

    // MARK: Bottom trailing

    // MARK: Markers

    private var showsMarkerJumps: Bool { !markerSeconds.isEmpty && engine.hasPresentedFrame }

    private var sortedMarkerSeconds: [Double] { markerSeconds.sorted() }

    /// Previous = the last marker that starts at least a second before the playhead, so
    /// repeated taps walk backwards instead of re-hitting the current one.
    private var previousMarkerSeconds: Double? {
        sortedMarkerSeconds.last { $0 < displayedTime - 1 }
    }

    private var nextMarkerSeconds: Double? {
        sortedMarkerSeconds.first { $0 > displayedTime + 0.5 }
    }

    @ViewBuilder
    private func markerJumpButton(forward: Bool) -> some View {
        let target = forward ? nextMarkerSeconds : previousMarkerSeconds
        Button {
            guard let target else { return }
            HapticManager.light()
            onSeek(target)
            revealControls()
        } label: {
            glassCircle(systemName: forward ? "forward.end.fill" : "backward.end.fill",
                        diameter: skipButtonSize,
                        glyphSize: isCompact ? 18 : 24)
                .opacity(target == nil ? 0.4 : 1)
                .animation(nil, value: target == nil)
        }
        .buttonStyle(.plain)
        .disabled(target == nil)
        .accessibilityLabel(forward ? tr("next_marker") : tr("previous_marker"))
    }

    /// ±`playerSkipSeconds` as a button, with the configured seconds inside the arrow — the
    /// double-tap regions left and right still do the same, but are invisible to anyone who
    /// does not know about them.
    @ViewBuilder
    private func skipButton(forward: Bool) -> some View {
        let seconds = tabManager.playerSkipSeconds
        Button {
            // `skip(by:)` carries the haptic and the controls reveal.
            skip(by: forward ? seconds : -seconds)
        } label: {
            ZStack {
                Image(systemName: forward ? "arrow.trianglehead.clockwise" : "arrow.trianglehead.counterclockwise")
                    .font(.system(size: isCompact ? 24 : 32, weight: .semibold))
                Text(TabManager.playerSkipShortLabel(seconds))
                    .font(.system(size: isCompact ? 9 : 12, weight: .bold).monospacedDigit())
                    .offset(y: isCompact ? 1 : 1.5)
            }
            .foregroundStyle(.white)
            .frame(width: skipButtonSize, height: skipButtonSize)
            .stashyGlass(shape: Circle())
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(forward ? tr("forward_arg", TabManager.playerSkipLabel(seconds)) : tr("back_arg", TabManager.playerSkipLabel(seconds)))
    }

    @ViewBuilder
    private var addMarkerButton: some View {
        Button {
            HapticManager.light()
            onAddMarker?()
            revealControls()
        } label: {
            glassCircle(systemName: "plus.square.fill.on.square.fill", diameter: chromeButtonSize)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tr("action_add_marker"))
    }

    /// Fullscreen only: flips the interface between portrait and landscape through the window
    /// scene, so it works with the device's orientation lock on — the reason it exists.
    @ViewBuilder
    /// The inner display of an iPhone Duo narrows the allowed orientations on request but never
    /// turns (seen in the simulator): the button would do nothing and leave a lock behind.
    /// Tabletop: an iPhone Duo standing half open with the fold across. Picture on the upright
    /// half, controls on the half lying down. In the book hold (vertical fold) nothing changes.
    private var tabletopFold: FoldRegion? {
        #if os(iOS)
        return isFullscreen && isHingeHalfOpen ? horizontalFold : nil
        #else
        return nil
        #endif
    }

    private var tabletopPictureInset: CGFloat {
        tabletopFold.map { max(0, surfaceSize.height - $0.frame.minY) } ?? 0
    }

    private var tabletopControlsInset: CGFloat {
        tabletopFold?.frame.maxY ?? 0
    }

    private var ignoresRotateRequests: Bool {
        #if os(iOS)
        horizontalSizeClass == .regular && verticalSizeClass == .regular
            && UITraitCollection.current.userInterfaceIdiom == .phone
        #else
        false
        #endif
    }

    private var rotateButton: some View {
        Button {
            HapticManager.light()
            toggleInterfaceOrientation()
            revealControls()
        } label: {
            glassCircle(systemName: "rotate.right", diameter: chromeButtonSize)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tr("rotate"))
    }

    private func toggleInterfaceOrientation() {
        #if os(iOS)
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })
            ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first
        else { return }
        let target: UIInterfaceOrientationMask = Self.isWiderThanTall(scene) ? .portrait : .landscape
        // `rotate` narrows the app's orientations until fullscreen closes; see there. A manual
        // rotate is a choice: the auto-rotate's hand-back to the device no longer applies.
        Self.stopFollowingDeviceAfterAutoRotate()
        Self.didRotateInFullscreen = true
        Self.rotate(scene, to: target)
        #endif
    }

    private static var didRotateInFullscreen = false

    #if os(iOS)
    /// The shape the app actually has; interface orientation doesn't tell it on iPhone Duo.
    private static func isWiderThanTall(_ scene: UIWindowScene) -> Bool {
        guard let bounds = (scene.keyWindow ?? scene.windows.first)?.bounds else { return false }
        return bounds.width > bounds.height
    }

    /// Whether orientation requests make sense here: not on an iPad and not on the inner display
    /// of an iPhone Duo, which are regular in both dimensions. Every phone-sized space has a
    /// compact one (a Pro Max in landscape is regular width, compact height).
    private static func canTurnInterface(_ scene: UIWindowScene) -> Bool {
        let traits = scene.traitCollection
        return !(traits.horizontalSizeClass == .regular && traits.verticalSizeClass == .regular)
    }

    private static func freeOrientationLock() {
        stopFollowingDeviceAfterAutoRotate()
        didRotateInFullscreen = false
        AppDelegate.orientationLock = .all
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .forEach { refreshSupportedOrientations(in: $0) }
    }

    /// A geometry request only takes once the presented controllers re-read their supported
    /// orientations — without this the fullscreen cover often stayed upright.
    private static func refreshSupportedOrientations(in scene: UIWindowScene) {
        var controller = scene.keyWindow?.rootViewController
        while let current = controller {
            current.setNeedsUpdateOfSupportedInterfaceOrientations()
            controller = current.presentedViewController
        }
    }

    /// Observer of the device's orientation while an auto-rotate holds the interface in landscape.
    private static var deviceOrientationObserver: NSObjectProtocol?

    /// The auto-rotate's landscape lock is only a start: once the phone is physically turned to
    /// landscape the device decides again, so turning it back upright brings the player upright
    /// (before, the lock held until fullscreen closed and only the rotate button got out of it).
    /// Freed only on an actual turn: freeing at once would snap a phone held upright straight
    /// back to portrait. With the system's rotation lock on no turn arrives and landscape stays.
    private static func followDeviceAfterAutoRotate() {
        stopFollowingDeviceAfterAutoRotate()
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        deviceOrientationObserver = NotificationCenter.default.addObserver(
            forName: UIDevice.orientationDidChangeNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                guard UIDevice.current.orientation.isLandscape,
                      AppDelegate.orientationLock == .landscape else { return }
                // From here the device decides, also when fullscreen closes: the flag off
                // keeps `releaseOrientationOverride` from forcing portrait then.
                stopFollowingDeviceAfterAutoRotate()
                didRotateInFullscreen = false
                AppDelegate.orientationLock = .all
                UIApplication.shared.connectedScenes
                    .compactMap { $0 as? UIWindowScene }
                    .forEach { refreshSupportedOrientations(in: $0) }
            }
        }
    }

    private static func stopFollowingDeviceAfterAutoRotate() {
        guard let observer = deviceOrientationObserver else { return }
        NotificationCenter.default.removeObserver(observer)
        deviceOrientationObserver = nil
        UIDevice.current.endGeneratingDeviceOrientationNotifications()
    }

    /// Rotates the interface and keeps it there: the app's allowed orientations are narrowed to
    /// the target (SwiftUI's fullscreen cover ignores plain geometry requests, and with `.all`
    /// the device orientation would turn it straight back). Fullscreen holds the lock until it
    /// closes (`releaseOrientationOverride`), like Android's sensorLandscape.
    private static func rotate(_ scene: UIWindowScene, to target: UIInterfaceOrientationMask) {
        AppDelegate.orientationLock = target
        refreshSupportedOrientations(in: scene)
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: target)) { error in
            AppLog.debug("Rotate request failed: \(error)")
        }
    }
    #endif


    /// Entering fullscreen with a landscape video while the phone is upright turns the interface
    /// to landscape (like Android); closing fullscreen turns it back (`releaseOrientationOverride`).
    /// Once per fullscreen session, so a manual rotate back to portrait sticks.
    private func rotateToLandscapeForWideVideo(attempt: Int = 0) {
        #if os(iOS)
        guard !didAutoRotate, TabManager.isFullscreenAutoRotateOn else { return }
        // The video size can still be unknown when fullscreen opens (and may arrive without a
        // new first frame): ask again for up to ~3 s.
        guard let size = engine.sourceSize else {
            if attempt < 12 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    rotateToLandscapeForWideVideo(attempt: attempt + 1)
                }
            }
            return
        }
        guard size.width > size.height else { return }
        didAutoRotate = true
        // Next run loop: the cover is presented without animation, so it is already up.
        DispatchQueue.main.async {
            guard let scene = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive })
                ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
                  Self.canTurnInterface(scene),
                  !Self.isWiderThanTall(scene) else { return }
            Self.didRotateInFullscreen = true
            Self.rotate(scene, to: .landscape)
            Self.followDeviceAfterAutoRotate()
        }
        #endif
    }

    /// Back to portrait on the phone once fullscreen goes away, if the button rotated it.
    static func releaseOrientationOverride() {
        #if os(iOS)
        stopFollowingDeviceAfterAutoRotate()
        guard didRotateInFullscreen || AppDelegate.orientationLock != .all else { return }
        didRotateInFullscreen = false
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { canTurnInterface($0) }
        guard !scenes.isEmpty else {
            freeOrientationLock()
            return
        }
        // Back upright, then free again (after the rotation) so the device decides from here on.
        scenes.forEach { rotate($0, to: .portrait) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            AppDelegate.orientationLock = .all
            scenes.forEach { refreshSupportedOrientations(in: $0) }
        }
        #endif
    }

    /// Fullscreen only: the fill toggle. (Options live next to the volume capsule.)
    @ViewBuilder
    private var bottomTrailingControls: some View {
        if allowsFillControls { fillButton }
    }

    /// Non-interactive marker: this session is not playing the original file.
    @ViewBuilder
    private var transcodeTag: some View {
        Text(tr("transcode"))
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .frame(height: chromeButtonSize)
            .stashyGlass(shape: Capsule())
            .allowsHitTesting(false)
    }

    private var availableSpeedOptions: [Float] {
        let cap = min(engine.engine.maxSupportedRate, 2.0)
        return AetherSceneSurfaceConstants.speedOptions.filter { $0 <= cap + 0.001 }
    }

    /// Every special function of this player in one menu: speed, stream, tracks and whatever the
    /// host hangs in through `extraMenuItems`.
    private var playerMenuItems: [PlayerMenuItem] {
        var items: [PlayerMenuItem] = []

        items.append(.submenu(
            id: "player.speed",
            title: abs(playbackRate - 1) > 0.001
                ? tr("playback_speed_arg", Self.speedLabel(playbackRate))
                : tr("playback_speed"),
            systemImage: "gauge.with.dots.needle.67percent",
            items: availableSpeedOptions.map { option in
                .action(
                    id: "player.speed.\(option)",
                    title: Self.speedLabel(option),
                    isChecked: abs(playbackRate - option) < 0.001
                ) {
                    engine.rate = option
                    playbackRate = engine.rate
                    revealControls()
                }
            }
        ))

        // Original, or the server's transcode at a size, for the running scene (#28).
        if engine.canSwitchStream {
            let current = engine.streamChoice
            items.append(.submenu(
                id: "player.stream",
                title: "\(tr("playback_source")): \(TabManager.playerStreamChoiceLabel(current))",
                systemImage: "antenna.radiowaves.left.and.right",
                items: PlaybackStreamChoice.allCases.map { choice in
                    .action(
                        id: "player.stream.\(choice.rawValue)",
                        title: TabManager.playerStreamChoiceLabel(choice),
                        isChecked: choice == current
                    ) {
                        engine.switchStream(to: choice)
                        revealControls()
                    }
                }
            ))
        }

        if engine.audioTracks.count > 1 {
            items.append(.submenu(
                id: "player.audio",
                title: tr("audio"),
                systemImage: "waveform",
                items: engine.audioTracks.map { track in
                    .action(
                        id: "player.audio.\(track.id)",
                        title: AetherTrackLabel.audio(track),
                        isChecked: engine.activeAudioTrackIndex == track.id
                    ) {
                        engine.selectAudioTrack(index: track.id)
                        revealControls()
                    }
                }
            ))
        }

        // The video's own subtitle tracks. Only shown when the file has any.
        if !engine.subtitleTracks.isEmpty {
            var subtitleItems: [PlayerMenuItem] = [
                .action(
                    id: "player.subtitle.off",
                    title: tr("off"),
                    isChecked: engine.activeSubtitleTrackIndex == nil
                ) {
                    engine.clearSubtitle()
                    revealControls()
                }
            ]
            subtitleItems.append(contentsOf: engine.subtitleTracks.map { track in
                .action(
                    id: "player.subtitle.\(track.id)",
                    title: AetherTrackLabel.subtitle(track),
                    isChecked: engine.activeSubtitleTrackIndex == track.id
                ) {
                    onHostSubtitleOff()
                    engine.selectSubtitleTrack(index: track.id)
                    revealControls()
                }
            })
            let current = engine.activeSubtitleTrackIndex
                .flatMap { index in engine.subtitleTracks.first(where: { $0.id == index }) }
                .map(AetherTrackLabel.subtitle) ?? tr("off")
            items.append(.submenu(
                id: "player.subtitles",
                title: tr("subtitles_arg", current),
                systemImage: "captions.bubble",
                items: subtitleItems
            ))
        }

        // AI subtitles are the host's own menu, next to (not inside) the video's tracks.
        items.append(contentsOf: subtitleMenuExtras())

        // Host rows bring their own section heading.
        items.append(contentsOf: extraMenuItems())
        return items
    }

    /// The glass circle stays pure SwiftUI; the transparent `UIButton` on top owns the menu.
    @ViewBuilder
    private var optionsMenu: some View {
        ZStack {
            glassCircle(systemName: "slider.horizontal.3", diameter: chromeButtonSize)
                .overlay(alignment: .bottom) {
                    if abs(playbackRate - 1) > 0.001 {
                        Text(Self.speedLabel(playbackRate))
                            .font(.system(size: 8, weight: .bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.bottom, 2)
                    }
                }
                .allowsHitTesting(false)

            PlayerMenuButton(
                items: playerMenuItems,
                onWillPresent: {
                    isOptionsMenuOpen = true
                    revealControls()
                },
                onDidDismiss: {
                    isOptionsMenuOpen = false
                    onOptionsMenuClosed()
                    revealControls()
                }
            )
            .frame(width: chromeButtonSize, height: chromeButtonSize)
        }
        .frame(width: chromeButtonSize, height: chromeButtonSize)
        .accessibilityLabel(tr("more_options"))
    }

    private static func speedLabel(_ rate: Float) -> String {
        let rounded = (rate * 100).rounded() / 100
        let text = rounded == rounded.rounded()
            ? String(format: "%.0f", rounded)
            : String(format: "%g", rounded)
        return "\(text)×"
    }

    /// The real `AVRoutePickerView` on a glass circle. The tap goes straight to the system
    /// control: presenting the sheet by poking the picker's button from a menu action
    /// (the previous approach) only worked some of the time.
    private var airPlayButton: some View {
        AetherRoutePickerView(trigger: airPlayTrigger)
            .frame(width: chromeButtonSize - 8, height: chromeButtonSize - 8)
            .frame(width: chromeButtonSize, height: chromeButtonSize)
            .stashyGlass(shape: Circle())
            .opacity(airPlayIsReady ? 1 : 0.45)
            .allowsHitTesting(airPlayIsReady)
            .accessibilityLabel("AirPlay")
            .accessibilityHidden(!airPlayIsReady)
    }

    @ViewBuilder
    private var muteButton: some View {
        Button {
            HapticManager.light()
            isMuted.toggle()
            ScenePlayerMute.remember(isMuted)
            revealControls()
        } label: {
            glyph(isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isMuted ? tr("unmute") : tr("mute"))
    }

    /// One third of the surface. Single tap toggles the controls everywhere; the outer thirds
    /// additionally take a double tap for the ±10 s jump. Holding runs 2× forward, or 2×
    /// backwards on the left third.
    @ViewBuilder
    private func tapRegion(doubleTapSkip: Double?, holdRewinds: Bool) -> some View {
        let region = Color.clear
            .contentShape(Rectangle())
            // `pressing` fires on touch-down, not after the minimum duration, so the hold is
            // armed with a timer: only a finger still down after 0.6 s starts 2×, and a
            // double tap never reaches it.
            .onLongPressGesture(minimumDuration: 0.6, pressing: { pressing in
                if pressing {
                    fastForwardArmTask?.cancel()
                    // Settings › Playback › "Hold to speed up" off.
                    guard TabManager.shared.holdSpeedPlayer > 0 else { return }
                    let task = DispatchWorkItem {
                        if holdRewinds { setRewinding(true) } else { setFastForwarding(true) }
                    }
                    fastForwardArmTask = task
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: task)
                } else {
                    disarmHold()
                    setFastForwarding(false)
                    setRewinding(false)
                }
            }, perform: {})
        if let doubleTapSkip {
            region
                .onTapGesture(count: 2) { skip(by: doubleTapSkip) }
                .onTapGesture { toggleControls() }
        } else {
            region
                .onTapGesture { toggleControls() }
        }
    }

    private func disarmHold() {
        fastForwardArmTask?.cancel()
        fastForwardArmTask = nil
    }

    /// Swiping sideways on the picture scrubs from the current position, with the same steps as
    /// the time bar (`isScrubbing` and the preview first, one seek on release).
    private var swipeScrubDrag: SidewaysDrag {
        SidewaysDrag(
            canBegin: {
                tabManager.playerSwipeScrub && engine.hasFirstFrame && engine.duration > 0
                    && engine.duration.isFinite && !isScrubbing && !isOptionsMenuOpen
                    && !isFastForwarding && !isRewinding && !zoom.isZoomed && !zoom.isPinching
            },
            onBegan: {
                disarmHold()
                HapticManager.selection()
                let start = engine.currentTime
                scrubSprites?.prepare()
                scrubSeconds = start
                isScrubbing = true
                withAnimation(.easeOut(duration: 0.15)) { swipeScrubStart = start }
                revealControls()
            },
            onMoved: { distance in
                guard let start = swipeScrubStart else { return }
                scrubSeconds = FeedSwipeScrub.target(start: start, distance: distance,
                                                     width: surfaceSize.width, duration: engine.duration)
                requestScrubPreview(at: scrubSeconds)
            },
            onEnded: {
                guard swipeScrubStart != nil else { return }
                withAnimation(.easeOut(duration: 0.2)) { swipeScrubStart = nil }
                isScrubbing = false
                endScrubPreview()
                onSeek(scrubSeconds)
                revealControls()
            }
        )
    }

    @ViewBuilder
    private var swipeScrubOverlay: some View {
        if let start = swipeScrubStart {
            VStack {
                SwipeScrubTimes(time: scrubSeconds, start: start, isCompact: isCompact)
                    // Same place as the hold badge.
                    .padding(.top, isFullscreen ? chromeButtonSize + 28 : 12)
                Spacer()
            }
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    /// A tap on free surface never changes the transport: hidden controls come up, visible
    /// controls go away. Play/pause is the glyph's job.
    private func toggleControls() {
        if isOptionsMenuOpen { return }
        if areControlsVisible {
            hideControls()
        } else {
            revealControls()
        }
    }

    private func hideControls() {
        controlsHideToken = UUID()
        withAnimation(.easeInOut(duration: 0.2)) {
            areControlsVisible = false
        }
    }

    /// Press-and-hold fast forward: 2× while the finger is down, the previous rate afterwards.
    private func setFastForwarding(_ active: Bool) {
        guard active != isFastForwarding else { return }
        if active {
            guard engine.isPlaying else { return }
            HapticManager.selection()
            rateBeforeFastForward = engine.rate
            // Settings › Playback › "Hold to speed up — Player".
            let target = Float(TabManager.shared.holdSpeedPlayer)
            let native = min(target, engine.maxNativeRate)
            engine.rate = native
            startFastForwardBoost(extraRate: Double(target - native))
        } else {
            stopFastForwardBoost()
            engine.rate = rateBeforeFastForward
        }
        // The badge shows the effective hold speed (e.g. 3×), not the engine's native 2× cap.
        playbackRate = active ? Float(TabManager.shared.holdSpeedPlayer) : engine.rate
        withAnimation(.easeInOut(duration: 0.15)) { isFastForwarding = active }
    }

    /// Adds `extraRate` seconds of content per second on top of the native rate, in 0.25 s steps.
    private func startFastForwardBoost(extraRate: Double) {
        stopFastForwardBoost()
        guard extraRate > 0.01 else { return }
        let step = 0.25 * extraRate
        let timer = Timer(timeInterval: 0.25, repeats: true) { _ in
            Task { @MainActor in
                guard isFastForwarding else { return }
                let duration = engine.duration
                var target = engine.currentTime + step
                if duration > 0 { target = min(target, max(0, duration - 0.5)) }
                onSeek(target)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        fastForwardBoostTimer = timer
    }

    private func stopFastForwardBoost() {
        fastForwardBoostTimer?.invalidate()
        fastForwardBoostTimer = nil
    }

    /// Press-and-hold rewind: playback pauses and the position steps back every 0.25 s
    /// at the configured hold speed; on release the previous play state comes back.
    private func setRewinding(_ active: Bool) {
        guard active != isRewinding else { return }
        if active {
            guard engine.hasFirstFrame, engine.currentTime > 0 else { return }
            HapticManager.selection()
            wasPlayingBeforeRewind = engine.isPlaying
            engine.pause()
            rewindPosition = engine.currentTime
            // Same rate as the forward hold: a 0.25 s tick times the configured speed.
            let step = 0.25 * TabManager.shared.holdSpeedPlayer
            let timer = Timer(timeInterval: 0.25, repeats: true) { _ in
                Task { @MainActor in
                    let target = max(0, rewindPosition - step)
                    rewindPosition = target
                    // Straight to the engine: `onSeek` is the host's "jump here and play", and
                    // playing between the steps ran forward against the rewind.
                    await engine.seek(to: target)
                    if target <= 0 { setRewinding(false) }
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            rewindTimer = timer
        } else {
            rewindTimer?.invalidate()
            rewindTimer = nil
            // The host hears about the new position once, at the end (activity, device sync),
            // then playback resumes (not every host's seek does that itself).
            if wasPlayingBeforeRewind {
                onSeek(rewindPosition)
                engine.play()
            }
        }
        withAnimation(.easeInOut(duration: 0.15)) { isRewinding = active }
    }

    @ViewBuilder
    private var fastForwardOverlay: some View {
        if isFastForwarding || isRewinding {
            VStack {
                HStack(spacing: 6) {
                    Image(systemName: isRewinding ? "chevron.left.2" : "chevron.right.2")
                        .font(.system(size: isCompact ? 22 : 32, weight: .black))
                    // The configured hold speed, so 3× reads as 3× while it runs.
                    Text(Self.speedLabel(Float(TabManager.shared.holdSpeedPlayer)))
                        .font(.system(size: isCompact ? 15 : 20, weight: .bold).monospacedDigit())
                }
                    .foregroundColor(.white)
                    .padding(.horizontal, isCompact ? 16 : 22)
                    .padding(.vertical, isCompact ? 10 : 14)
                    .stashyGlass(shape: Capsule())
                    // Fullscreen: below the top button row (it overlapped the options and
                    // volume capsule); inline: at the top edge, clear of the play button.
                    .padding(.top, isFullscreen ? chromeButtonSize + 28 : 12)
                Spacer()
            }
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    /// Seeks through the host's `onSeek`, so the coalesced engine seek, the device sync and
    /// the activity tracker all run exactly as they do for a scrub.
    private func skip(by delta: Double) {
        HapticManager.light()
        let duration = engine.duration
        let raw = engine.currentTime + delta
        let target = duration > 0 ? min(max(0, raw), duration) : max(0, raw)
        onSeek(target)
        revealControls()
    }

    /// What the transport shows. Above the engine's native rate the hold steps the playhead with
    /// seeks, and each seek pauses the engine for a moment — the glyph flipped play/pause four
    /// times a second. A running hold always counts as playing.
    private var showsAsPlaying: Bool {
        isFastForwarding || engine.isPlaying
    }

    /// Marker jumps outside, skips inside, play/pause in the middle. A surface too narrow for
    /// all of it drops the skips, which the double tap covers.
    private var centerTransport: some View {
        ViewThatFits(in: .horizontal) {
            centerTransportRow(showsSkips: tabManager.showsPlayerSkipButtons)
            centerTransportRow(showsSkips: false)
        }
        .padding(.horizontal, 12)
    }

    private func centerTransportRow(showsSkips: Bool) -> some View {
        HStack(spacing: showsMarkerJumps ? centerSpacing * 0.6 : centerSpacing) {
            if showsMarkerJumps { markerJumpButton(forward: false) }
            if showsSkips { skipButton(forward: false) }
            playPauseGlyph
            if showsSkips { skipButton(forward: true) }
            if showsMarkerJumps { markerJumpButton(forward: true) }
        }
    }

    private var playPauseGlyph: some View {
        Button {
            HapticManager.light()
            engine.togglePlayPause()
            revealControls()
        } label: {
            glassCircle(systemName: showsAsPlaying ? "pause.fill" : "play.fill",
                        diameter: playButtonSize,
                        glyphSize: isCompact ? 26 : 38)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(showsAsPlaying ? tr("action_pause") : tr("action_play"))
    }

    @ViewBuilder
    private var fillButton: some View {
        Button {
            HapticManager.light()
            fillsScreen.toggle()
            revealControls()
        } label: {
            glassCircle(systemName: fillsScreen
                        ? "rectangle.arrowtriangle.2.inward"
                        : "rectangle.arrowtriangle.2.outward",
                        diameter: chromeButtonSize)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(fillsScreen ? tr("fit_to_screen") : tr("fill_screen"))
    }


    @ViewBuilder
    private var pipButton: some View {
        Button {
            HapticManager.light()
            pip.toggle()
            revealControls()
        } label: {
            glyph(pip.isActive ? "pip.exit" : "pip.enter")
        }
        .buttonStyle(.plain)
        .accessibilityLabel(pip.isActive ? tr("action_stop_picture_in_picture") : tr("action_start_picture_in_picture"))
    }

    /// Full-width glass bar: elapsed on the left, the scrub track in the middle, the remaining
    /// time (`-mm:ss`) on the right.
    @ViewBuilder
    private var timeBar: some View {
        AetherTimeBar(
            currentTime: displayedTime,
            duration: max(engine.duration, 0),
            bufferedTime: engine.bufferedTime,
            isScrubbing: isScrubbing,
            previewImage: scrubPreviewImage,
            previewPlaceholderURL: posterURL,
            markers: markers,
            isCompact: isCompact,
            transport: tabManager.playerCenterControls ? nil : timeBarTransport,
            stacksWhenNarrow: true,
            onScrubChanged: { seconds in
                // Fetches sheet + index once per scene, on the first scrub rather than on load.
                scrubSprites?.prepare()
                isScrubbing = true
                scrubSeconds = seconds
                requestScrubPreview(at: seconds)
                revealControls()
            },
            onScrubEnded: { seconds in
                scrubSeconds = seconds
                isScrubbing = false
                endScrubPreview()
                onSeek(seconds)
                revealControls()
            }
        )
    }

    /// Transport pill next to the time bar (inline and fullscreen).
    private var timeBarTransport: AetherTimeBarTransport {
        let previous = previousMarkerSeconds
        let next = nextMarkerSeconds
        return AetherTimeBarTransport(
            isPlaying: showsAsPlaying,
            toggle: {
                HapticManager.light()
                engine.togglePlayPause()
                revealControls()
            },
            showsMarkerJumps: showsMarkerJumps,
            previousMarker: previous.map { target in { jumpToMarker(target) } },
            nextMarker: next.map { target in { jumpToMarker(target) } }
        )
    }

    private func jumpToMarker(_ seconds: Double) {
        HapticManager.light()
        onSeek(seconds)
        revealControls()
    }

    /// One decode in flight at a time; while it runs, the newest finger position is parked
    /// and requested as soon as the current one lands. Results are applied in order, so the
    /// preview always converges on where the finger is. A nil keeps the last good frame.
    private func requestScrubPreview(at seconds: Double) {
        if scrubPreviewTask != nil {
            scrubPreviewPendingSeconds = seconds
            return
        }
        // The sprite sheet answers without a decode, so it needs no task and no queue.
        if let sprites = scrubSprites, let tile = sprites.thumbnail(at: seconds) {
            scrubPreviewImage = tile
            return
        }
        scrubPreviewPendingSeconds = nil
        scrubPreviewTask = Task { @MainActor in
            let image = await engine.scrubThumbnail(at: seconds, maxWidth: 240)
            // Ended (or superseded) while decoding: a newer task owns the handle now.
            guard !Task.isCancelled else { return }
            scrubPreviewTask = nil
            guard isScrubbing else { return }
            if let image { scrubPreviewImage = image }
            if let next = scrubPreviewPendingSeconds {
                scrubPreviewPendingSeconds = nil
                requestScrubPreview(at: next)
            }
        }
    }

    private func endScrubPreview() {
        scrubPreviewPendingSeconds = nil
        scrubPreviewTask?.cancel()
        scrubPreviewTask = nil
        scrubPreviewImage = nil
    }

    #if DEBUG
    @ViewBuilder
    private var debugStatsCaption: some View {
        VStack {
            HStack {
                Text(debugStatsText)
                    .font(.system(size: 9, weight: .medium).monospaced())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .padding(.leading, 10)
                    .padding(.top, 10)
                Spacer()
            }
            Spacer()
        }
        .allowsHitTesting(false)
    }

    private var debugStatsText: String {
        let underlying = engine.engine
        let route = underlying.videoRoute.rawValue
        let codec = underlying.sourceVideoCodecName ?? "—"
        let decoder = underlying.activeVideoDecoder ?? "—"
        let phase = String(describing: underlying.playbackPhase)
        let source = engine.activeSourceKind.rawValue
        // Debug overlay: plain English on purpose, no catalog key (tools/l10n/tvos_catalog.py).
        return "route \(route)\nsource \(source)\ncodec \(codec)\ndecoder \(decoder)\nphase \(phase)"
    }
    #endif

    // MARK: - Helpers

    /// Icon inside a capsule group — the capsule already carries the glass, so this is bare.
    @ViewBuilder
    private func glyph(_ systemName: String) -> some View {
        Image(systemName: systemName)
            .font(.system(size: isCompact ? 13 : 15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: chromeButtonSize, height: chromeButtonSize)
            .contentShape(Rectangle())
    }

    /// Stand-alone round glass button.
    @ViewBuilder
    private func glassCircle(systemName: String, diameter: CGFloat, glyphSize: CGFloat? = nil) -> some View {
        Image(systemName: systemName)
            .font(.system(size: glyphSize ?? (isCompact ? 13 : 15), weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: diameter, height: diameter)
            .stashyGlass(shape: Circle())
            .contentShape(Circle())
    }

    private func revealControls() {
        withAnimation(.easeInOut(duration: 0.15)) {
            areControlsVisible = true
        }
        scheduleControlsHide()
    }

    private func scheduleControlsHide() {
        let token = UUID()
        controlsHideToken = token
        // While the UIKit menu is up the controls must not fade out from under it — the
        // fresh token also cancels whatever hide was already in flight.
        guard !isOptionsMenuOpen else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            // A paused player keeps its controls up, so the play button is always visible —
            // the same as Feeds' centre play button.
            guard controlsHideToken == token, !isScrubbing, !isOptionsMenuOpen, engine.isPlaying else { return }
            withAnimation(.easeInOut(duration: 0.2)) {
                areControlsVisible = false
            }
        }
    }

}

enum AetherSceneSurfaceConstants {
    static let speedOptions: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 2]
}

// MARK: - Glass and auto-hiding

private extension View {
    /// Every transport group fades and stops taking hits together.
    func autoHiding(_ visible: Bool) -> some View {
        opacity(visible ? 1 : 0).allowsHitTesting(visible)
    }
}

// MARK: - Track labels

/// Shared naming for the engine's audio and subtitle tracks, so the transport overlay and the
/// metadata pill never disagree about what a track is called.
enum AetherTrackLabel {
    static func audio(_ track: TrackInfo) -> String {
        var parts: [String] = []
        if !track.name.isEmpty {
            parts.append(track.name)
        } else if let language = track.language, !language.isEmpty {
            parts.append(language.uppercased())
        }
        if !track.codec.isEmpty { parts.append(track.codec.uppercased()) }
        if track.channels > 0 { parts.append("\(track.channels)ch") }
        return parts.isEmpty ? tr("audio") : parts.joined(separator: " · ")
    }

    static func subtitle(_ track: TrackInfo) -> String {
        var name = track.name
        if name.isEmpty, let language = track.language, !language.isEmpty {
            name = language.uppercased()
        }
        if name.isEmpty { name = tr("subtitles") }
        var suffixes: [String] = []
        if track.isForced { suffixes.append(tr("subtitle_forced")) }
        if track.isHearingImpaired { suffixes.append(tr("subtitle_sdh")) }
        if track.isExternal { suffixes.append(tr("subtitle_external")) }
        return suffixes.isEmpty ? name : "\(name) · \(suffixes.joined(separator: " · "))"
    }

    /// Compact pill caption for the current selection.
    static func short(_ track: TrackInfo) -> String {
        if let language = track.language, !language.isEmpty { return language.uppercased() }
        if !track.name.isEmpty { return track.name }
        return tr("audio")
    }
}

// MARK: - AirPlay

#if os(iOS)
/// System route picker. UIKit-only control, so it is bridged rather than redrawn.
/// Sets the system output volume through MPVolumeView's slider — the supported route
/// for apps; the hardware buttons and other apps see the same value.
final class AetherSystemVolumeControl {
    weak var slider: UISlider?
    func set(_ level: Float) {
        guard let slider else { return }
        DispatchQueue.main.async {
            slider.setValue(level, animated: false)
            slider.sendActions(for: .touchUpInside)
        }
    }
}

private struct AetherSystemVolumeView: UIViewRepresentable {
    var control: AetherSystemVolumeControl
    func makeUIView(context: Context) -> AetherHiddenVolumeContainer {
        let view = AetherHiddenVolumeContainer()
        control.slider = view.slider
        return view
    }
    func updateUIView(_ uiView: AetherHiddenVolumeContainer, context: Context) {
        if control.slider == nil || control.slider !== uiView.slider {
            control.slider = uiView.slider
        }
    }
}

/// Keeps the MPVolumeView invisible whatever layout pass comes along. SwiftUI owns the alpha
/// of a representable's root view (its `.opacity` / `autoHiding` write it), and MPVolumeView
/// lays its slider out at the slider's own width, past a 1 pt frame — so the volume view sits
/// in a clipping 1 pt container and has its own alpha and frame re-pinned on every layout.
final class AetherHiddenVolumeContainer: UIView {
    private let volumeView = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))

    var slider: UISlider? { volumeView.subviews.compactMap { $0 as? UISlider }.first }

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        volumeView.showsVolumeSlider = true
        volumeView.isUserInteractionEnabled = false
        volumeView.clipsToBounds = true
        volumeView.alpha = 0.01
        addSubview(volumeView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: CGSize { CGSize(width: 1, height: 1) }

    override func layoutSubviews() {
        super.layoutSubviews()
        volumeView.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        if volumeView.alpha != 0.01 { volumeView.alpha = 0.01 }
    }
}

/// Lets a menu action open the system AirPlay sheet: the picker's own button is tapped
/// programmatically, which is the only supported way to present it.
final class AetherAirPlayTrigger {
    weak var pickerView: AVRoutePickerView?

    func present() {
        guard let pickerView else { return }
        // The picker still needs the layer to be attached; a detached view presents nothing.
        DispatchQueue.main.async {
            if let button = pickerView.subviews.compactMap({ $0 as? UIButton }).first {
                button.sendActions(for: .touchUpInside)
            }
        }
    }
}

private struct AetherRoutePickerView: UIViewRepresentable {
    var trigger: AetherAirPlayTrigger

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.activeTintColor = .white
        view.tintColor = .white
        view.prioritizesVideoDevices = true
        view.backgroundColor = .clear
        view.delegate = context.coordinator
        trigger.pickerView = view
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}

    /// The system route sheet resigns the app active; without this the privacy blur
    /// would slide over the player behind the sheet.
    final class Coordinator: NSObject, AVRoutePickerViewDelegate {
        func routePickerViewWillBeginPresentingRoutes(_ routePickerView: AVRoutePickerView) {
            SceneDelegate.suppressesPrivacyBlur = true
        }

        func routePickerViewDidEndPresentingRoutes(_ routePickerView: AVRoutePickerView) {
            SceneDelegate.suppressesPrivacyBlur = false
        }
    }
}
#elseif os(macOS)
/// macOS: no app-settable system volume — the slider drives the engine's own level.
@MainActor
final class AetherSystemVolumeControl {
    weak var engine: AetherSceneEngine?
    func set(_ level: Float) { engine?.volume = level }
}

private struct AetherSystemVolumeView: View {
    var control: AetherSystemVolumeControl
    var body: some View { Color.clear }
}

final class AetherAirPlayTrigger {
    weak var pickerView: AVRoutePickerView?

    func present() {
        guard let pickerView else { return }
        DispatchQueue.main.async {
            if let button = pickerView.subviews.compactMap({ $0 as? NSButton }).first {
                button.performClick(nil)
            }
        }
    }
}

private struct AetherRoutePickerView: NSViewRepresentable {
    var trigger: AetherAirPlayTrigger

    func makeNSView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.isRoutePickerButtonBordered = false
        view.setRoutePickerButtonColor(.white, for: .normal)
        view.setRoutePickerButtonColor(.white, for: .active)
        trigger.pickerView = view
        return view
    }

    func updateNSView(_ nsView: AVRoutePickerView, context: Context) {}
}
#endif

// MARK: - Picture in Picture

/// Owns the `AVPictureInPictureController` for whichever layer the engine currently exposes.
/// The engine hands out a new layer per load, so the controller is rebuilt on identity changes.
private final class AetherPictureInPictureCoordinator: NSObject, ObservableObject, AVPictureInPictureControllerDelegate {

    @Published private(set) var isAvailable = false
    @Published private(set) var isActive = false

    var onActiveChange: ((Bool) -> Void)?

    private var controller: AVPictureInPictureController?
    private weak var boundLayer: AVPlayerLayer?

    func update(layer: AVPlayerLayer?) {
        guard let layer else {
            if let controller, controller.isPictureInPictureActive {
                controller.stopPictureInPicture()
            }
            controller = nil
            boundLayer = nil
            if isAvailable { isAvailable = false }
            if isActive { isActive = false }
            return
        }
        if boundLayer === layer, controller != nil { return }
        boundLayer = layer
        let created = AVPictureInPictureController(playerLayer: layer)
        created?.delegate = self
        // PiP starts only from the button, never because the app left the foreground.
        #if os(iOS)
        created?.canStartPictureInPictureAutomaticallyFromInline = false
        #endif
        controller = created
        isAvailable = created != nil
    }

    func toggle() {
        guard let controller else { return }
        if controller.isPictureInPictureActive {
            controller.stopPictureInPicture()
        } else {
            controller.startPictureInPicture()
        }
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        setActive(true)
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        setActive(false)
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        AppLog.error("PiP failed to start: \(error.localizedDescription)")
        setActive(false)
    }

    private func setActive(_ active: Bool) {
        DispatchQueue.main.async {
            self.isActive = active
            self.onActiveChange?(active)
        }
    }
}

#if os(macOS)
/// macOS player keys: space play/pause, ←/→ 10 s, ↑/↓ volume, M mute, esc leaves fullscreen.
/// The surface takes keyboard focus when it appears and whenever it is clicked.
private struct MacPlayerKeyboard: ViewModifier {
    var onTogglePlay: () -> Void
    var onSkip: (Double) -> Void
    var onVolume: (Float) -> Void
    var onToggleMute: () -> Void
    var onExitFullscreen: (() -> Void)?

    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .focusable()
            .focusEffectDisabled()
            .focused($isFocused)
            .onAppear { isFocused = true }
            .simultaneousGesture(TapGesture().onEnded { isFocused = true })
            .onKeyPress(.space) { onTogglePlay(); return .handled }
            .onKeyPress(.leftArrow) { onSkip(-10); return .handled }
            .onKeyPress(.rightArrow) { onSkip(10); return .handled }
            .onKeyPress(.upArrow) { onVolume(0.1); return .handled }
            .onKeyPress(.downArrow) { onVolume(-0.1); return .handled }
            .onKeyPress("m") { onToggleMute(); return .handled }
            .onKeyPress(.escape) {
                guard let onExitFullscreen else { return .ignored }
                onExitFullscreen()
                return .handled
            }
    }
}
#endif

#endif
