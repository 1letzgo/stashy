//
//  TVAetherPlayerView.swift
//  stashyTV
//
//  The tvOS transport for `AetherSceneEngine`. `AetherPlayerSurface` is a plain
//  `UIViewRepresentable` and cannot take focus, so the whole player is one
//  focusable container that translates the Siri Remote into engine calls.
//

#if canImport(AetherEngine)

import SwiftUI
import UIKit
import AetherEngine

struct TVAetherPlayerView<Panel: View>: View {

    @ObservedObject var model: TVAetherPlaybackModel

    var title: String = ""
    var subtitle: String = ""
    var posterURL: URL? = nil

    // Channel mode
    var canGoPrevious: Bool = false
    var canGoNext: Bool = false
    var onPrevious: (() -> Void)? = nil
    var onNext: (() -> Void)? = nil
    /// Marker starts of the playing scene (seconds). Non-empty adds ticks on the time bar and
    /// a Previous / Next Marker row as the panel's first row.
    var markerTimes: [Double] = []
    /// Extra content for the "down" panel — the channel's Up Next rail.
    @ViewBuilder var panelExtra: () -> Panel

    /// Menu button on the bare player. Defaults to dismissing the scene-detail cover.
    var onExit: (() -> Void)? = nil
    var onDisappear: (() -> Void)? = nil

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let engine = model.engine {
                TVAetherPlayerContent(
                    engine: engine,
                    title: title,
                    subtitle: subtitle,
                    posterURL: posterURL,
                    canGoPrevious: canGoPrevious,
                    canGoNext: canGoNext,
                    onPrevious: onPrevious,
                    onNext: onNext,
                    markerTimes: markerTimes.filter(\.isFinite).sorted(),
                    panelExtra: panelExtra,
                    onExit: exit
                )
            } else {
                TVPlayerErrorView(error: model.error, onDismiss: exit)
            }
        }
        .ignoresSafeArea()
        // Sonst schließt tvOS das Cover bei Menu selbst, bevor `onExitCommand` dran ist.
        .interactiveDismissDisabled()
        .onDisappear { onDisappear?() }
    }

    private func exit() {
        if let onExit {
            onExit()
        } else {
            model.isShowingPlayer = false
        }
    }
}

// MARK: - Panel environment

/// Lets `panelExtra` content (e.g. `TVMarkerRailView`) dismiss the down panel without the
/// host having to thread a closure through both the player and the extra's own API.
private struct TVPlayerClosePanelKey: EnvironmentKey {
    static let defaultValue: () -> Void = {}
}

/// A marker picked in the rail: the player remembers it as the last jump, so Previous / Next
/// count from it (see `TVMarkerNavigation.targets`).
private struct TVPlayerMarkerPickedKey: EnvironmentKey {
    static let defaultValue: (Double) -> Void = { _ in }
}

/// The player's current marker (`TVMarkerNavigation.currentIndex`, last-jump rule included),
/// so the rail highlights and scrolls to the same marker the Previous / Next labels count from.
struct TVPlayerCurrentMarker: Equatable {
    /// Start of the current marker; nil while the playhead lies before every marker.
    let start: Double?
}

private struct TVPlayerCurrentMarkerKey: EnvironmentKey {
    static let defaultValue: TVPlayerCurrentMarker? = nil
}

extension EnvironmentValues {
    var tvPlayerClosePanel: () -> Void {
        get { self[TVPlayerClosePanelKey.self] }
        set { self[TVPlayerClosePanelKey.self] = newValue }
    }

    var tvPlayerMarkerPicked: (Double) -> Void {
        get { self[TVPlayerMarkerPickedKey.self] }
        set { self[TVPlayerMarkerPickedKey.self] = newValue }
    }

    /// nil outside the player: the rail then follows its own `currentTime`.
    var tvPlayerCurrentMarker: TVPlayerCurrentMarker? {
        get { self[TVPlayerCurrentMarkerKey.self] }
        set { self[TVPlayerCurrentMarkerKey.self] = newValue }
    }
}

extension TVAetherPlayerView {
    /// Single-scene player with a panel extra but no channel Prev/Next row.
    init(model: TVAetherPlaybackModel,
         title: String = "",
         subtitle: String = "",
         posterURL: URL? = nil,
         onExit: (() -> Void)? = nil,
         onDisappear: (() -> Void)? = nil,
         markerTimes: [Double] = [],
         @ViewBuilder panelExtra: @escaping () -> Panel) {
        self.init(model: model,
                  title: title,
                  subtitle: subtitle,
                  posterURL: posterURL,
                  canGoPrevious: false,
                  canGoNext: false,
                  onPrevious: nil,
                  onNext: nil,
                  markerTimes: markerTimes,
                  panelExtra: panelExtra,
                  onExit: onExit,
                  onDisappear: onDisappear)
    }
}

extension TVAetherPlayerView where Panel == EmptyView {
    init(model: TVAetherPlaybackModel,
         title: String = "",
         subtitle: String = "",
         posterURL: URL? = nil,
         onExit: (() -> Void)? = nil,
         onDisappear: (() -> Void)? = nil) {
        self.init(model: model,
                  title: title,
                  subtitle: subtitle,
                  posterURL: posterURL,
                  canGoPrevious: false,
                  canGoNext: false,
                  onPrevious: nil,
                  onNext: nil,
                  panelExtra: { EmptyView() },
                  onExit: onExit,
                  onDisappear: onDisappear)
    }
}

// MARK: - Content

private struct TVAetherPlayerContent<Panel: View>: View {

    @ObservedObject var engine: AetherSceneEngine

    let title: String
    let subtitle: String
    let posterURL: URL?
    let canGoPrevious: Bool
    let canGoNext: Bool
    let onPrevious: (() -> Void)?
    let onNext: (() -> Void)?
    /// Sorted, finite marker starts (seconds).
    let markerTimes: [Double]
    @ViewBuilder var panelExtra: () -> Panel
    let onExit: () -> Void

    @AppStorage(TVPlaybackInfoSettings.key) private var showsPlaybackInfo = false
    @FocusState private var isPlayerFocused: Bool
    /// Fokus-Einstieg fürs ausgeklappte Panel. Ohne ihn lässt der Fokus-Engine den
    /// Fokus beim Öffnen ins Leere laufen — der Container gibt ihn ab, das Panel
    /// nimmt ihn nicht, und die Fernbedienung tut gar nichts mehr.
    @FocusState private var panelFocus: PanelFocusTarget?
    @Namespace private var panelScope
    @State private var isPanelOpen = false
    @State private var panelOpenedAt = Date.distantPast
    @State private var showTransport = true
    @State private var hideWork: DispatchWorkItem?

    // Scrub mode
    @State private var isScrubbing = false
    @State private var scrubTarget: Double = 0
    @State private var scrubImage: UIImage?
    @State private var scrubCommitWork: DispatchWorkItem?
    @State private var scrubThumbGeneration = 0
    @State private var isScrubThumbInFlight = false
    /// Touch-surface scrub: where the pan started, and when it last moved — the swipe's own
    /// move command arrives too and must not add a 10 s step on top.
    @State private var panStartTarget: Double = 0
    @State private var isPanning = false
    @State private var lastPanAt = Date.distantPast
    @State private var lastMove = Date.distantPast
    @State private var moveStreak = 0
    /// When a held direction just switched the scene. The release of that same press
    /// still arrives as a move command and must not open the panel or reveal anything.
    @State private var lastHoldAt = Date.distantPast
    /// Which Up/Down click is down right now (fed by `TVRemoteHoldRecognizer`). Clicks are
    /// handled on release by the recognizer; swipes still arrive only as move commands.
    @State private var remotePresses = TVRemotePressTracker()
    /// ◀ / ▶ clicks (fed by `TVRemoteSeekHoldRecognizer`): a tap steps, a hold scans through
    /// the scrub preview until released.
    @State private var sidePresses = TVRemoteSidePressTracker()
    @State private var holdSeekTask: Task<Void, Never>?
    /// Mirror of `engine.rate`: the engine does not publish its speed, so the speed row
    /// and the transport badge would not redraw after a pick without it.
    @State private var playbackRate: Float = 1
    /// Der zuletzt angesprungene Marker (Index in `markerTimes`). Solange der Playhead noch
    /// dort steht, gehen Previous / Next von diesem Index aus und nicht vom Playhead — der
    /// landet nach einem Seek auf einem Keyframe oft Sekunden hinter dem Markerstart.
    /// Jeder manuelle Seek löscht ihn.
    @State private var lastMarkerJump: TVMarkerNavigation.Jump?

    private static var autoHideDelay: Double { 4 }
    /// Same choices as the phone player's speed menu.
    private static var speedOptions: [Float] { [0.5, 0.75, 1, 1.25, 1.5, 2] }

    var body: some View {
        ZStack {
            AetherVideoSurface(engine: engine)
                .ignoresSafeArea()

            if !engine.hasPresentedFrame {
                posterOverlay
            }

            subtitleOverlay

            if let message = engine.errorMessage {
                errorLabel(message)
            }

            if showTransport && !isPanelOpen {
                transportOverlay
                    .transition(.opacity)
            }

            if showsPlaybackInfo && !isPanelOpen {
                TVPlaybackInfoOverlay(player: engine)
            }

            // Der Fernbedienungs-Layer ist bewusst ein **Geschwister** des Panels und
            // existiert nur, solange das Panel zu ist. Lagen `onTapGesture`,
            // `onMoveCommand` & Co. am gemeinsamen Container, hingen ihre
            // Gesten-Recognizer über den Buttons des Panels und schluckten Select
            // und die Richtungstasten — auch dann, wenn der Closure-Körper wegen
            // `guard !isPanelOpen` gar nichts tat. Genau daran scheiterte die
            // Navigation im ausgeklappten Panel.
            if !isPanelOpen {
                remoteInputLayer
            }

            if isPanelOpen {
                panelOverlay
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            // Free scrubbing on the touch surface (the move commands only give 10 s steps).
            TVRemoteScrubRecognizer(
                isEnabled: !isPanelOpen,
                onBegan: { beginPanScrub() },
                onChanged: { panScrub(translation: $0) },
                onEnded: { endPanScrub() }
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            // ◀ / ▶: tap steps (10 → 30 → 60 s when repeated), hold scans continuously.
            TVRemoteSeekHoldRecognizer(
                isEnabled: !isPanelOpen,
                tracker: sidePresses,
                onTap: { direction in
                    guard !isPanelOpen else { return }
                    step(by: Double(direction) * stepSeconds())
                },
                onHoldBegan: { beginHoldSeek($0) },
                onHoldEnded: { endHoldSeek() }
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            // Channel shortcut: hold Down for the next scene, hold Up for the previous one.
            // Remotes without dedicated skip buttons otherwise have to open the panel.
            if canGoPrevious || canGoNext {
                TVRemoteHoldRecognizer(
                    tracker: remotePresses,
                    onHoldUp: canGoPrevious ? { holdSwitch(onPrevious) } : nil,
                    onHoldDown: canGoNext ? { holdSwitch(onNext) } : nil,
                    // Up/Down clicks act on release here, not on press-down in `handleMove`:
                    // opening the panel on press-down cancelled the press and no hold completed.
                    onTapUp: { handleVerticalTap(.up) },
                    onTapDown: { handleVerticalTap(.down) }
                )
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .onAppear {
            isPlayerFocused = true
            scheduleAutoHide()
            // Diese Oberfläche zeichnet die Cues, also darf sie auch automatisch eine Spur wählen.
            engine.autoSelectsPreferredSubtitleTrack = true
            playbackRate = engine.rate
        }
        .onChange(of: engine.hasFirstFrame) { _, ready in
            if ready && !isPanelOpen { isPlayerFocused = true }
            // A channel hand-over resets the speed to 1× in the model (like a new scene on
            // iOS); the mirror follows once the new item is up.
            if ready { playbackRate = engine.rate }
        }
        .onChange(of: panelFocus) { _, new in
            guard new == .closer, isPanelOpen else { return }
            // Direkt nach dem Öffnen kann der Fokus-Engine zuerst auf der Schließ-Zeile
            // landen — dann nicht schließen, sondern auf die Einstiegsreihe schieben.
            if Date().timeIntervalSince(panelOpenedAt) < 0.6 {
                if let target = firstPanelTarget { panelFocus = target }
                return
            }
            closePanel()
        }
        .onChange(of: isPanelOpen) { _, open in
            if open {
                focusPanelEntry()
            } else {
                panelFocus = nil
                restorePlayerFocus()
                reveal()
            }
        }
        .animation(.easeInOut(duration: 0.2), value: showTransport)
        .animation(.easeInOut(duration: 0.2), value: isPanelOpen)
        // Menu einmal an der Wurzel: gilt für den Input-Layer wie für die Panel-Buttons
        // (alle sind Nachfahren). Bei offenem Panel schließt `handleExit` nur das Panel.
        .onExitCommand { handleExit() }
        // Ebenfalls an der Wurzel: sonst ist Play/Pause bei offenem Panel tot (der
        // Input-Layer ist dann nicht im Baum).
        .onPlayPauseCommand { handlePlayPause() }
    }

    /// Das einzige Fokus-Ziel bei geschlossenem Panel: `AetherPlayerSurface` kann
    /// selbst keinen Fokus nehmen, und ein zweites fokussierbares Element würde ihm
    /// die Transport-Kommandos wegnehmen.
    private var remoteInputLayer: some View {
        Color.clear
            .contentShape(Rectangle())
            .focusable(true)
            .focused($isPlayerFocused)
            .onTapGesture { handleSelect() }
            .onMoveCommand { handleMove($0) }
            .ignoresSafeArea()
    }

    // MARK: - Panel focus

    /// Die Reihe, die den Fokus bekommt, wenn das Panel aufgeht. `nil` heißt: es gibt
    /// weder Prev/Next noch Spuren, also übernimmt `panelExtra` per
    /// `prefersDefaultFocus`.
    private var firstPanelTarget: PanelFocusTarget? {
        if canGoPrevious || canGoNext { return .nav }
        // Marker-Szenen öffnen auf „Nächster Marker“: Down, Select springt.
        if !markerTimes.isEmpty { return .marker }
        if !engine.audioTracks.isEmpty { return .audio }
        if !engine.subtitleTracks.isEmpty { return .subtitles }
        // Speed is always there, so the panel never opens without a focus target.
        return .speed
    }

    /// Erst nach der Einblend-Animation: vorher existieren die Buttons noch nicht und
    /// die `@FocusState`-Zuweisung verpufft.
    private func focusPanelEntry() {
        guard let target = firstPanelTarget else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            guard isPanelOpen else { return }
            panelFocus = target
        }
    }

    /// Gegenstück: der Input-Layer wird beim Schließen neu eingesetzt, die Zuweisung
    /// muss also warten, bis er wieder im Baum ist.
    private func restorePlayerFocus() {
        isPlayerFocused = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            guard !isPanelOpen else { return }
            isPlayerFocused = true
        }
    }

    // MARK: - Poster / error

    @ViewBuilder
    private var posterOverlay: some View {
        ZStack {
            Color.black
            if let posterURL {
                CustomAsyncImage(url: posterURL) { loader in
                    if let image = loader.image {
                        image
                            .resizable()
                            .scaledToFit()
                            .opacity(0.35)
                    } else {
                        Color.clear
                    }
                }
            }
            ProgressView()
                .scaleEffect(1.8)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func errorLabel(_ message: String) -> some View {
        VStack {
            Spacer()
            Text(message)
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .padding(.horizontal, 24)
                .padding(.vertical, 14)
                .background(Color.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .padding(.bottom, 220)
        }
        .allowsHitTesting(false)
    }

    // MARK: - Subtitles

    @ViewBuilder
    private var subtitleOverlay: some View {
        ZStack {
            if let bitmap = engine.currentSubtitleImage {
                Image(decorative: bitmap.image, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 260)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, showTransport ? 260 : 90)
            }
            if let text = engine.currentSubtitleText, !text.isEmpty {
                VStack {
                    Spacer()
                    // Look comes from Settings → Playback → Subtitles (tvOS: Settings › Subtitles).
                    StashySubtitleText(text: text,
                                       scale: TVSubtitleMetrics.playerScale,
                                       style: TabManager.shared.subtitleStyle)
                        .padding(.horizontal, 80)
                        .padding(.bottom, showTransport ? 260 : 90)
                }
            }
        }
        .allowsHitTesting(false)
    }

    // MARK: - Transport

    private var displayedTime: Double {
        isScrubbing ? scrubTarget : engine.currentTime
    }

    @ViewBuilder
    private var transportOverlay: some View {
        VStack(spacing: 0) {
            Spacer()

            VStack(alignment: .leading, spacing: 18) {
                if isScrubbing, let scrubImage {
                    Image(uiImage: scrubImage)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 320)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(Color.white.opacity(0.6), lineWidth: 2)
                        )
                        .frame(maxWidth: .infinity, alignment: .center)
                }

                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    Text(title.isEmpty ? tr("untitled_scene") : title)
                        .font(.system(size: 34, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 24))
                            .foregroundStyle(.white.opacity(0.82))
                            .lineLimit(1)
                    }
                    Spacer()
                    if engine.isUsingTranscodeFallback {
                        Text(tr("transcode"))
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.8))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(Color.white.opacity(0.15), in: Capsule())
                    }
                    if abs(playbackRate - 1) > 0.001 {
                        Text(Self.speedLabel(playbackRate))
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.8))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(Color.white.opacity(0.15), in: Capsule())
                    }
                    Image(systemName: engine.isPlaying ? "play.fill" : "pause.fill")
                        .font(.system(size: 24))
                        .foregroundStyle(.white.opacity(0.8))
                }

                GeometryReader { geo in
                    // NaN-safe: `max(.nan, 0.001)` is NaN, and a NaN width crashes Core Animation.
                    let progress = PlaybackFraction.cgFloat(displayedTime, in: engine.duration)
                    let buffered = PlaybackFraction.cgFloat(engine.bufferedTime, in: engine.duration)
                    ZStack(alignment: .leading) {
                        // Über hellem Bild verschwand ein Weiß-25%-Track fast ganz:
                        // dunkle Unterlage plus helleres Weiß hebt sich auf jedem Bild ab.
                        Capsule().fill(Color.black.opacity(0.35))
                        Capsule().fill(Color.white.opacity(0.4))
                        // Geladener Bereich, zwischen Spur und Fortschritt.
                        Capsule().fill(Color.white.opacity(0.45))
                            .frame(width: geo.size.width * buffered)
                        Capsule()
                            .fill(isScrubbing ? Color.white : AppearanceManager.shared.tintColor)
                            .frame(width: geo.size.width * progress)
                    }
                    // Marker-Striche (wie die Punkte der iOS-Feeds), höher als die Leiste,
                    // damit sie auch über dem gefüllten Teil zu sehen sind. Als Overlay,
                    // sonst würde die Leiste mit den Strichen mitwachsen und verrutschen.
                    .overlay(alignment: .leading) {
                        ZStack(alignment: .leading) {
                            if engine.duration.isFinite, engine.duration > 0 {
                                ForEach(Array(markerTimes.enumerated()), id: \.offset) { _, seconds in
                                    let fraction = PlaybackFraction.cgFloat(seconds, in: engine.duration)
                                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                        .fill(Color.white.opacity(0.95))
                                        .frame(width: 4, height: 18)
                                        .shadow(color: .black.opacity(0.6), radius: 2)
                                        .offset(x: max(0, geo.size.width * fraction - 2))
                                }
                            }
                        }
                    }
                }
                .frame(height: 8)

                HStack {
                    Text(timeLabel(displayedTime))
                    Spacer()
                    // Mit Markern zeigt der Hinweis, dass Down die Marker-Sprünge öffnet.
                    if canGoPrevious || canGoNext || !markerTimes.isEmpty {
                        HStack(spacing: 20) {
                            if canGoPrevious {
                                Label(tr("hold_prev"), systemImage: "backward.end.fill")
                            }
                            if canGoNext {
                                Label(tr("hold_next"), systemImage: "forward.end.fill")
                            }
                            if canGoPrevious || canGoNext {
                                Label(("▼ " + tr("options")), systemImage: "chevron.down")
                            } else {
                                Label(("▼ " + tr("markers")), systemImage: "chevron.down")
                            }
                        }
                        .font(.system(size: 20))
                        .foregroundStyle(.white.opacity(0.7))
                    }
                    Spacer()
                    Text(timeLabel(engine.duration))
                }
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(.white.opacity(0.9))
            }
            // Leichter Schatten als Reserve für Text auf sehr hellen Stellen.
            .shadow(color: .black.opacity(0.45), radius: 6, x: 0, y: 1)
            .padding(.horizontal, 80)
            .padding(.bottom, 70)
            .padding(.top, 40)
            .background(
                // Der Verlauf beginnt deutlich über dem Titel und ist auf Titelhöhe
                // schon dunkel genug; vorher stand die Titelzeile über hellem Bild
                // (Himmel) auf kaum 40 % Schwarz. Nach oben läuft er weich aus,
                // damit nicht mehr vom Bild abgedunkelt wird als nötig.
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black.opacity(0.35), location: 0.3),
                        .init(color: .black.opacity(0.7), location: 0.55),
                        .init(color: .black.opacity(0.85), location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .padding(.top, -160)
            )
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private func timeLabel(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "--:--" }
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    // MARK: - Panel (audio / subtitles / speed / up next)

    @ViewBuilder
    private var panelOverlay: some View {
        VStack {
            Spacer()
            VStack(alignment: .leading, spacing: 26) {
                // „Nach oben" aus der obersten Reihe: der Fokus wandert hierher und
                // `onChange(of: panelFocus)` schließt das Panel. Ein `onMoveCommand`
                // am Panel würde stattdessen alle Richtungstasten schlucken.
                Color.clear
                    .frame(maxWidth: .infinity)
                    .frame(height: 1)
                    .focusable(true)
                    .focused($panelFocus, equals: .closer)

                if canGoPrevious || canGoNext {
                    HStack(spacing: 24) {
                        if canGoPrevious {
                            panelButton(title: tr("previous"),
                                        icon: "backward.end.fill",
                                        focusTarget: .nav) {
                                closePanel()
                                onPrevious?()
                            }
                        }
                        if canGoNext {
                            panelButton(title: tr("next"),
                                        icon: "forward.end.fill",
                                        focusTarget: canGoPrevious ? nil : .nav) {
                                closePanel()
                                onNext?()
                            }
                        }
                    }
                    // Volle Breite: „Hoch“ aus der rechten Hälfte der Spuren-Reihen fand
                    // über den zwei Buttons sonst kein Ziel.
                    .tvFocusRow()
                }

                if !markerTimes.isEmpty {
                    markerJumpRow
                }

                if !engine.audioTracks.isEmpty {
                    trackRow(heading: "Audio",
                             tracks: engine.audioTracks,
                             activeIndex: engine.activeAudioTrackIndex,
                             allowsOff: false,
                             focusTarget: firstPanelTarget == .audio ? .audio : nil) { index in
                        if let index { engine.selectAudioTrack(index: index) }
                    }
                }

                if !engine.subtitleTracks.isEmpty {
                    trackRow(heading: tr("subtitles"),
                             tracks: engine.subtitleTracks,
                             activeIndex: engine.activeSubtitleTrackIndex,
                             allowsOff: true,
                             focusTarget: firstPanelTarget == .subtitles ? .subtitles : nil) { index in
                        if let index {
                            engine.selectSubtitleTrack(index: index)
                        } else {
                            engine.clearSubtitle()
                        }
                    }
                }

                speedRow

                if engine.canSwitchStream {
                    streamRow
                }

                panelExtra()
                    .focusSection()
                    // Gibt es weder Prev/Next noch Spuren, ist der Extra-Inhalt die
                    // einzige Reihe — dann muss der Fokus-Engine ihn als Einstieg
                    // nehmen, denn `@FocusState` erreicht fremden Inhalt nicht.
                    .prefersDefaultFocus(firstPanelTarget == nil, in: panelScope)
                    .environment(\.tvPlayerClosePanel, { closePanel() })
                    .environment(\.tvPlayerMarkerPicked, { noteMarkerPicked(seconds: $0) })
                    .environment(\.tvPlayerCurrentMarker, currentMarker)
            }
            .padding(.horizontal, 60)
            .padding(.vertical, 40)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.black.opacity(0.9))
            .focusScope(panelScope)
        }
        .ignoresSafeArea()
        // Kein `onMoveCommand`/`onExitCommand` hier: die Recognizer lägen über den
        // Buttons. Menu wird am Wurzel-Container behandelt (`handleExit`).
    }

    /// Fokus-Anker des Panels. `nil` als `equals`-Wert gibt es bei `@FocusState` nicht,
    /// also wird der Modifier nur auf dem Einstiegs-Button gesetzt.
    fileprivate enum PanelFocusTarget: Hashable {
        case nav, marker, audio, subtitles, speed
        /// Unsichtbare Zeile über der obersten Reihe: landet der Fokus dort, hat der
        /// Nutzer „nach oben" aus dem Panel gedrückt — das Panel geht zu.
        case closer
    }

    @ViewBuilder
    private func panelButton(title: String,
                             icon: String,
                             focusTarget: PanelFocusTarget? = nil,
                             action: @escaping () -> Void) -> some View {
        let button = Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                Text(title)
            }
            .font(.system(size: 24, weight: .semibold))
            .padding(.horizontal, 26)
            .padding(.vertical, 14)
        }
        .buttonStyle(.card)

        if let focusTarget {
            button.focused($panelFocus, equals: focusTarget)
        } else {
            button
        }
    }

    @ViewBuilder
    private func trackRow(heading: String,
                          tracks: [TrackInfo],
                          activeIndex: Int?,
                          allowsOff: Bool,
                          focusTarget: PanelFocusTarget? = nil,
                          select: @escaping (Int?) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(heading)
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(.white.opacity(0.6))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 18) {
                    if allowsOff {
                        panelButton(title: activeIndex == nil ? ("✓ " + tr("off")) : tr("off"),
                                    icon: "captions.bubble",
                                    focusTarget: focusTarget) {
                            select(nil)
                        }
                    }
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { offset, track in
                        panelButton(title: label(for: track, isActive: track.id == activeIndex),
                                    icon: heading == "Audio" ? "speaker.wave.2.fill" : "captions.bubble.fill",
                                    focusTarget: (!allowsOff && offset == 0) ? focusTarget : nil) {
                            select(track.id)
                        }
                    }
                }
                .padding(.vertical, 6)
            }
        }
        .focusSection()
    }

    /// Previous / Next Marker. Springt, ohne das Panel zu schließen: der Fokus bleibt auf
    /// dem Button, jedes weitere Select springt einen Marker weiter.
    private var markerJumpRow: some View {
        // Ein Ergebnis für Beschriftung und Aktion — sie können nicht auseinanderlaufen.
        let targets = TVMarkerNavigation.targets(starts: markerTimes,
                                                 playhead: engine.currentTime,
                                                 jump: lastMarkerJump)
        let previous = targets.previous
        let next = targets.next
        return HStack(spacing: 24) {
            panelButton(title: markerJumpTitle(tr("previous_marker"), target: previous),
                        icon: "backward.end.fill") {
                jumpToMarker(previous)
            }
            .opacity(previous == nil ? 0.45 : 1)
            panelButton(title: markerJumpTitle(tr("next_marker"), target: next),
                        icon: "forward.end.fill",
                        focusTarget: firstPanelTarget == .marker ? .marker : nil) {
                jumpToMarker(next)
            }
            .opacity(next == nil ? 0.45 : 1)
        }
        .tvFocusRow()
    }

    /// Derselbe aktuelle Marker, von dem Previous / Next zählen — die Leiste markiert ihn
    /// und scrollt zu ihm.
    private var currentMarker: TVPlayerCurrentMarker {
        let index = TVMarkerNavigation.currentIndex(starts: markerTimes,
                                                    playhead: engine.currentTime,
                                                    jump: lastMarkerJump)
        return TVPlayerCurrentMarker(start: index.map { markerTimes[$0] })
    }

    private func markerJumpTitle(_ title: String, target index: Int?) -> String {
        guard let index, markerTimes.indices.contains(index) else { return title }
        return "\(title)  \(timeLabel(markerTimes[index]))"
    }

    /// Kein `disabled`: ein deaktivierter Button gibt den Fokus ab, und der Fokus spränge
    /// mitten in der Sprungfolge in eine andere Reihe. Die Aktion nimmt genau den Index,
    /// den die Beschriftung zeigt.
    private func jumpToMarker(_ index: Int?) {
        guard let index, markerTimes.indices.contains(index) else { return }
        let target = markerTimes[index]
        lastMarkerJump = TVMarkerNavigation.Jump(index: index, at: Date())
        Task {
            await engine.seek(to: target)
            engine.play()
        }
    }

    /// Ein Marker aus der Leiste (`TVMarkerRailView`) zählt als Sprung wie Previous / Next.
    private func noteMarkerPicked(seconds: Double) {
        guard let index = markerTimes.firstIndex(where: { abs($0 - seconds) < 0.01 }) else { return }
        lastMarkerJump = TVMarkerNavigation.Jump(index: index, at: Date())
    }

    /// 0.5×–2× like the phone player's speed menu, capped at what the route plays natively.
    private var speedRow: some View {
        let cap = engine.maxNativeRate
        let options = Self.speedOptions.filter { $0 <= cap + 0.001 }
        return VStack(alignment: .leading, spacing: 12) {
            Text(tr("speed"))
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(.white.opacity(0.6))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 18) {
                    ForEach(options, id: \.self) { option in
                        let isActive = abs(playbackRate - option) < 0.001
                        // Entry on the active speed, so Down → Select does not change it by accident.
                        panelButton(title: isActive ? "✓ \(Self.speedLabel(option))" : Self.speedLabel(option),
                                    icon: "speedometer",
                                    focusTarget: (firstPanelTarget == .speed && isActive) ? .speed : nil) {
                            engine.rate = option
                            playbackRate = engine.rate
                        }
                    }
                }
                .padding(.vertical, 6)
            }
        }
        .focusSection()
    }

    /// Original, or the server's transcode at a size, for the running scene (#28).
    private var streamRow: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(tr("playback_source"))
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(.white.opacity(0.6))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 18) {
                    ForEach(PlaybackStreamChoice.allCases) { choice in
                        let label = TabManager.playerStreamChoiceLabel(choice)
                        panelButton(title: choice == engine.streamChoice ? "✓ \(label)" : label,
                                    icon: "antenna.radiowaves.left.and.right") {
                            engine.switchStream(to: choice)
                        }
                    }
                }
                .padding(.vertical, 6)
            }
        }
        .focusSection()
    }

    private static func speedLabel(_ rate: Float) -> String {
        let rounded = (rate * 100).rounded() / 100
        let text = rounded == rounded.rounded()
            ? String(format: "%.0f", rounded)
            : String(format: "%g", rounded)
        return "\(text)×"
    }

    private func label(for track: TrackInfo, isActive: Bool) -> String {
        var name = track.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { name = track.language ?? track.codec.uppercased() }
        return isActive ? "✓ \(name)" : name
    }

    // MARK: - Remote handling

    private func handleSelect() {
        if isScrubbing {
            commitScrub()
            return
        }
        engine.togglePlayPause()
        reveal()
    }

    private func handlePlayPause() {
        if isScrubbing {
            commitScrub()
            return
        }
        engine.togglePlayPause()
        reveal()
    }

    /// A held Up/Down switched the scene. With the panel open (focus engine moved on
    /// press-down) close it again, then hand over to the channel.
    private func holdSwitch(_ action: (() -> Void)?) {
        guard let action else { return }
        lastHoldAt = Date()
        cancelScrub()
        if isPanelOpen { closePanel() }
        action()
    }

    private func handleMove(_ direction: MoveCommandDirection) {
        // With the panel up, every move belongs to the focus engine. The ones that reach us
        // are the moves no button could take (an edge of a row, the rail's last card), and
        // treating those as seeks or as "close" made the panel feel broken.
        guard !isPanelOpen else { return }
        // The release of a held Up/Down is not a tap.
        guard Date().timeIntervalSince(lastHoldAt) > 1 else { return }
        switch direction {
        case .down, .up:
            // A click the hold recognizer is tracking: it reports tap or hold on its own.
            // Only swipes (no press) are handled here.
            if (canGoPrevious || canGoNext), remotePresses.isPressing(direction) { return }
            handleVerticalTap(direction)
        case .left, .right:
            // A click is the seek-hold recognizer's (tap on release, hold scans); a swipe also
            // arrives here, and the pan already scrubbed it freely.
            guard !sidePresses.isPressing(direction), holdSeekTask == nil else { return }
            guard !isPanning, Date().timeIntervalSince(lastPanAt) > 0.4 else { return }
            step(by: direction == .left ? -stepSeconds() : stepSeconds())
        @unknown default:
            break
        }
    }

    /// Down opens the panel, Up reveals the transport. From a swipe (`handleMove`) or from a
    /// click released before the hold threshold (`TVRemoteHoldRecognizer`).
    private func handleVerticalTap(_ direction: MoveCommandDirection) {
        guard !isPanelOpen else { return }
        guard Date().timeIntervalSince(lastHoldAt) > 1 else { return }
        switch direction {
        case .down:
            cancelScrub()
            panelOpenedAt = Date()
            isPanelOpen = true
            cancelAutoHide()
        case .up:
            reveal()
        default:
            break
        }
    }

    /// Repeated presses within 0.5 s accelerate 10 → 30 → 60 s; three quick presses also
    /// switch to a preview-first scrub that only commits on Select or after 1 s of idle.
    private func stepSeconds() -> Double {
        let now = Date()
        if now.timeIntervalSince(lastMove) < 0.5 {
            moveStreak += 1
        } else {
            moveStreak = 1
        }
        lastMove = now
        if moveStreak >= 6 { return 60 }
        if moveStreak >= 3 { return 30 }
        return 10
    }

    private func step(by delta: Double) {
        lastMarkerJump = nil
        reveal()
        let duration = engine.duration
        let upperBound = duration.isFinite && duration > 0 ? duration - 0.5 : Double.greatestFiniteMagnitude

        if !isScrubbing && moveStreak >= 3 {
            isScrubbing = true
            scrubTarget = engine.currentTime
            scrubImage = nil
        }

        if isScrubbing {
            scrubTarget = min(max(0, scrubTarget + delta), upperBound)
            requestScrubThumbnail()
            scheduleScrubCommit()
        } else {
            let target = min(max(0, engine.currentTime + delta), upperBound)
            Task { await engine.seek(to: target) }
        }
    }

    /// One still request at a time: each click used to start its own decode, and a burst of
    /// them kept the engine busy long after the scrub. The running one fetches the newest
    /// target again when it finishes.
    // MARK: - ◀ / ▶ hold

    /// Held ◀ / ▶: the scrub preview runs (20 → 60 → 180 s per second); releasing keeps the
    /// preview, which commits on Select or after 1 s idle like every other scrub.
    private func beginHoldSeek(_ direction: Int) {
        guard !isPanelOpen else { return }
        lastMarkerJump = nil
        holdSeekTask?.cancel()
        scrubCommitWork?.cancel()
        if !isScrubbing {
            isScrubbing = true
            scrubTarget = engine.currentTime
            scrubImage = nil
        }
        reveal()
        holdSeekTask = Task { @MainActor in
            var elapsed: Double = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(TVHoldSeekSpeed.tick * 1_000_000_000))
                guard !Task.isCancelled else { break }
                elapsed += TVHoldSeekSpeed.tick
                let duration = engine.duration
                let upper = duration.isFinite && duration > 0 ? duration - 0.5 : Double.greatestFiniteMagnitude
                let delta = Double(direction) * TVHoldSeekSpeed.secondsPerSecond(heldFor: elapsed) * TVHoldSeekSpeed.tick
                scrubTarget = min(max(0, scrubTarget + delta), upper)
                requestScrubThumbnail()
                reveal()
            }
        }
    }

    private func endHoldSeek() {
        guard let task = holdSeekTask else { return }
        task.cancel()
        holdSeekTask = nil
        scheduleScrubCommit()
    }

    // MARK: - Touch-surface scrub

    private func beginPanScrub() {
        guard !isPanelOpen else { return }
        lastMarkerJump = nil
        isPanning = true
        lastPanAt = Date()
        scrubCommitWork?.cancel()
        if !isScrubbing {
            isScrubbing = true
            scrubTarget = engine.currentTime
            scrubImage = nil
        }
        panStartTarget = scrubTarget
        reveal()
    }

    /// One swipe across the whole surface covers about 40 % of the scene (at least 1 min),
    /// so long scenes stay quick to cross and short ones fine-grained.
    private func panScrub(translation: CGFloat) {
        guard isPanning else { return }
        lastPanAt = Date()
        let duration = engine.duration
        guard duration.isFinite, duration > 0 else { return }
        let secondsPerPoint = max(60, duration * 0.4) / 1920
        scrubTarget = min(max(0, panStartTarget + Double(translation) * secondsPerPoint), duration - 0.5)
        requestScrubThumbnail()
        reveal()
    }

    /// Lifting the finger keeps the preview: Select commits at once, otherwise after 1 s idle.
    private func endPanScrub() {
        guard isPanning else { return }
        isPanning = false
        lastPanAt = Date()
        scheduleScrubCommit()
    }

    private func requestScrubThumbnail() {
        scrubThumbGeneration &+= 1
        guard !isScrubThumbInFlight else { return }
        isScrubThumbInFlight = true
        Task {
            var fetched = -1
            while fetched != scrubThumbGeneration, isScrubbing {
                fetched = scrubThumbGeneration
                let image = await engine.scrubThumbnail(at: scrubTarget, maxWidth: 320)
                if isScrubbing, let image { scrubImage = image }
            }
            isScrubThumbInFlight = false
        }
    }

    private func scheduleScrubCommit() {
        scrubCommitWork?.cancel()
        let work = DispatchWorkItem { commitScrub() }
        scrubCommitWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    private func commitScrub() {
        guard isScrubbing else { return }
        scrubCommitWork?.cancel()
        scrubCommitWork = nil
        let target = scrubTarget
        isScrubbing = false
        scrubImage = nil
        moveStreak = 0
        Task { await engine.seek(to: target) }
        reveal()
    }

    private func cancelScrub() {
        holdSeekTask?.cancel()
        holdSeekTask = nil
        scrubCommitWork?.cancel()
        scrubCommitWork = nil
        isScrubbing = false
        scrubImage = nil
        moveStreak = 0
    }

    private func closePanel() {
        isPanelOpen = false
    }

    private func handleExit() {
        if isPanelOpen {
            closePanel()
            return
        }
        if isScrubbing {
            cancelScrub()
            return
        }
        if showTransport {
            cancelAutoHide()
            showTransport = false
            return
        }
        onExit()
    }

    // MARK: - Auto hide

    private func reveal() {
        showTransport = true
        scheduleAutoHide()
    }

    private func scheduleAutoHide() {
        hideWork?.cancel()
        let work = DispatchWorkItem {
            // Pausiert bleibt die Zeitleiste stehen (wie im Apple-Player); Play ruft
            // `reveal()` und plant das Ausblenden neu.
            guard !isScrubbing, !isPanelOpen, engine.isPlaying else { return }
            showTransport = false
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.autoHideDelay, execute: work)
    }

    private func cancelAutoHide() {
        hideWork?.cancel()
        hideWork = nil
    }
}

// MARK: - Player error fallback

/// Shown when the engine could not be created at all — without it the cover would be
/// empty and offer no way back.
struct TVPlayerErrorView: View {
    let error: Error?
    let onDismiss: () -> Void

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 24) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 80))
                    .foregroundStyle(.secondary)
                Text(tr("error_play_this_scene"))
                    .font(.title2)
                    .foregroundColor(.white.opacity(0.7))
                if let error {
                    Text(error.localizedDescription)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 80)
                }
                Button(tr("action_close"), action: onDismiss)
                    .font(.title3)
            }
        }
        .onExitCommand { onDismiss() }
    }
}

#endif
