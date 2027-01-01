//
//  MarkerTrimEditor.swift
//  stashy
//
//  The cutting tool of Add Marker ("Custom") and Edit Marker: a second player, a timeline with a
//  handle for the start and one for the end, and single-frame steps.
//

#if !os(tvOS)
import SwiftUI
import AVFoundation

/// What the cutting tool plays: the scene's original, with the server's transcodes behind it.
struct MarkerVideoSource {
    let url: URL?
    let fallbacks: [URL]
    let frameRate: Double?
    let duration: Double?
    let isPortrait: Bool

    init(scene: Scene) {
        let file = scene.files?.first
        url = scene.aetherVideoURL
        fallbacks = scene.transcodeFallbackURLs
        frameRate = file?.frameRate
        duration = file?.duration ?? scene.duration
        isPortrait = (file?.height ?? 0) > (file?.width ?? 0)
    }
}

// MARK: - Model

@MainActor
final class MarkerTrimModel: ObservableObject {
    enum Handle { case start, end }

    /// One picture of the strip behind the timeline: slot `index` at the zoom of `length`.
    struct FilmKey: Hashable {
        let length: Double
        let index: Int
    }

    static let filmSlots = 8

    @Published private(set) var range: MarkerTrimRange
    @Published private(set) var window: MarkerTrimWindow
    /// Time of the frame on screen.
    @Published private(set) var position: Double
    /// What a frame step moves; nil is the playhead.
    @Published private(set) var activeHandle: Handle?
    @Published private(set) var isPlaying = false
    @Published private(set) var isLooping = false
    @Published private(set) var isMuted: Bool
    @Published private(set) var film: [FilmKey: UIImage] = [:]

    let engine: AetherSceneEngine?
    let isPortrait: Bool

    private let source: MarkerVideoSource
    /// The player of the page behind the sheet: it rests while the tool is open.
    private weak var hostEngine: AetherSceneEngine?
    private var resumesHost = false
    private var isClosed = false
    private var isRewinding = false
    private var rewindTask: Task<Void, Never>?
    private var filmTask: Task<Void, Never>?

    init(source: MarkerVideoSource, start: Double, end: Double?, hostEngine: AetherSceneEngine?) {
        let range = MarkerTrimRange(start: start, end: end, frameRate: source.frameRate, duration: source.duration)
        self.source = source
        self.range = range
        self.window = MarkerTrimWindow(range: range)
        self.position = range.start
        self.hostEngine = hostEngine
        self.isMuted = hostEngine?.isMuted ?? ScenePlayerMute.initialValue()
        self.isPortrait = source.isPortrait
        self.engine = source.url == nil ? nil : try? AetherSceneEngine()
        open()
    }

    private func open() {
        if let hostEngine {
            resumesHost = hostEngine.isPlaying
            hostEngine.pause()
        } else {
            // Opened from a list or Feeds: whatever plays in the mini player rests.
            NotificationCenter.default.post(name: .stashyPauseBackgroundPlayers, object: nil)
        }
        guard let engine, let url = source.url else { return }
        engine.prefersOriginalSource = true
        engine.seeksExactly = true
        engine.fallbackSources = source.fallbacks
        engine.fallbackDeclaredDuration = source.duration
        engine.isMuted = isMuted
        engine.onTime = { [weak self] time, _ in self?.tick(time) }
        engine.onFirstFrame = { [weak self] in self?.firstFrame() }
        engine.onPlayingChanged = { [weak self] playing in
            if !playing { self?.checkPlaybackStopped() }
        }
        engine.onReachedEnd = { [weak self] in self?.reachedEnd() }
        let startAt = pictureTime(for: position)
        Task { await engine.load(url: url, startAt: startAt, autoplay: false) }
    }

    /// Must run before the model goes away: it ends the player and lets the page's own go on.
    func close() {
        guard !isClosed else { return }
        isClosed = true
        rewindTask?.cancel()
        filmTask?.cancel()
        isPlaying = false
        isLooping = false
        engine?.stop()
        if resumesHost { hostEngine?.play() }
    }

    private func firstFrame() {
        guard let engine, !isClosed else { return }
        range.adopt(frameRate: source.frameRate ?? engine.sourceFrameRate,
                    duration: source.duration ?? (engine.duration > 0 ? engine.duration : nil))
        window.adopt(range: range)
        // The load may open a little beside the frame asked for.
        if !isPlaying { show(position) }
        loadFilm()
    }

    // MARK: Picture

    /// Before the load the route is unknown; `firstFrame` seeks again once it is.
    private func pictureTime(for time: Double) -> Double {
        range.pictureTime(for: time, takesNextFrame: engine?.showsFrameAfterTarget ?? false)
    }

    /// Seeks are coalesced by the engine, so a drag may call this for every step.
    private func show(_ time: Double) {
        position = range.snapped(time)
        guard let engine, !isClosed else { return }
        let target = pictureTime(for: position)
        Task { [weak self] in
            let hadEnded = engine.didEnd
            await engine.seek(to: target)
            // A player that ran to its end starts playing again when it is sought.
            if hadEnded, let self, !self.isPlaying { engine.pause() }
        }
    }

    // MARK: Handles and playhead

    func time(of handle: Handle) -> Double { handle == .start ? range.start : range.end }

    /// Where a frame step or a zoom applies.
    var focusTime: Double { activeHandle.map { time(of: $0) } ?? position }

    func activate(_ handle: Handle) {
        halt()
        activeHandle = handle
        window.reveal(time(of: handle))
        show(time(of: handle))
        loadFilm()
    }

    func move(_ handle: Handle, to time: Double) {
        halt()
        activeHandle = handle
        switch handle {
        case .start: range.moveStart(to: time)
        case .end: range.moveEnd(to: time)
        }
        let shown = self.time(of: handle)
        if shown != position { show(shown) }
    }

    func movePlayhead(to time: Double) {
        halt()
        activeHandle = nil
        let target = range.snapped(time)
        if target != position { show(target) }
    }

    func step(_ frames: Int) {
        if isPlaying { pause() }
        let target = focusTime + Double(frames) * range.frame
        if let activeHandle {
            move(activeHandle, to: target)
        } else {
            movePlayhead(to: target)
        }
        window.reveal(focusTime)
        loadFilm()
    }

    func setStartHere() {
        if isPlaying { pause() }
        range.setStart(here: position)
        activeHandle = nil
    }

    var canSetEndHere: Bool { range.canSetEnd(here: position) }

    func setEndHere() {
        if isPlaying { pause() }
        guard canSetEndHere else { return }
        range.moveEnd(to: position)
        activeHandle = nil
    }

    // MARK: Window

    func pan(to start: Double) {
        window.move(to: start)
        loadFilm()
    }

    func jump(to time: Double) {
        movePlayhead(to: time)
        window.center(on: time)
        loadFilm()
    }

    func zoomIn() {
        window.zoomIn(around: focusTime)
        loadFilm()
    }

    func zoomOut() {
        window.zoomOut(around: focusTime)
        loadFilm()
    }

    /// A drag is over: what it moved must not stay at the very edge.
    func revealFocus() {
        window.reveal(focusTime)
        loadFilm()
    }

    // MARK: Playback

    func togglePlay() {
        if isPlaying { pause() } else { play() }
    }

    private func play() {
        guard let engine else { return }
        activeHandle = nil
        isLooping = false
        isPlaying = true
        if range.duration > 0, position >= range.duration - range.frame * 1.5 {
            rewind(to: 0)
        } else {
            engine.play()
        }
    }

    func toggleSelectionPlayback() {
        if isLooping {
            pause()
            return
        }
        guard engine != nil else { return }
        activeHandle = nil
        isPlaying = true
        isLooping = true
        window.reveal(range.start)
        rewind(to: range.start)
    }

    /// Stops and lines picture and time up on one frame.
    func pause() {
        guard isPlaying else { return }
        halt()
        show(position)
        window.reveal(position)
        loadFilm()
    }

    /// Stops without a seek; the caller shows its own frame next.
    private func halt() {
        guard isPlaying else { return }
        rewindTask?.cancel()
        rewindTask = nil
        isPlaying = false
        isLooping = false
        engine?.pause()
    }

    func toggleMute() {
        isMuted.toggle()
        engine?.isMuted = isMuted
    }

    private func rewind(to time: Double) {
        guard let engine else { return }
        rewindTask?.cancel()
        rewindTask = nil
        isRewinding = true
        position = range.snapped(time)
        let target = pictureTime(for: time)
        Task { [weak self] in
            await engine.seek(to: target)
            guard let self else { return }
            self.isRewinding = false
            if self.isPlaying, !self.isClosed { engine.play() }
        }
    }

    private func tick(_ time: Double) {
        guard isPlaying, !isRewinding, !isClosed, let engine, engine.isPlaying else { return }
        if isLooping {
            let rest = range.end - time
            if rest <= 0 {
                rewind(to: range.start)
                return
            }
            // The clock ticks too rarely to stop on a frame: the last stretch is timed.
            if rest < 0.6, rewindTask == nil {
                rewindTask = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(rest))
                    guard !Task.isCancelled, let self, self.isLooping else { return }
                    self.rewindTask = nil
                    self.rewind(to: self.range.start)
                }
            }
        }
        let shown = range.shownFrame(at: time)
        if shown != position { position = shown }
        if !isLooping, position > window.end { window.move(to: position) ; loadFilm() }
    }

    private func reachedEnd() {
        guard isPlaying else { return }
        if isLooping {
            rewind(to: range.start)
        } else {
            isPlaying = false
            position = range.snapped(range.duration)
        }
    }

    /// The player stopped by itself (app in the background, lock, another player): the buttons
    /// follow. Buffering and the tool's own seeks are no stop.
    private func checkPlaybackStopped() {
        guard isPlaying else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard let self, let engine = self.engine, self.isPlaying, !self.isClosed, !self.isRewinding,
                  !engine.isPlaying, !engine.isBuffering else { return }
            self.pause()
        }
    }

    // MARK: Pictures behind the timeline

    var filmSlotLength: Double { window.length / Double(Self.filmSlots) }

    var visibleFilmSlots: ClosedRange<Int> {
        let slot = filmSlotLength
        guard slot > 0 else { return 0...0 }
        let first = Int((window.start / slot).rounded(.down))
        let last = Int((min(window.end, window.total) / slot - 0.0001).rounded(.down))
        return first...max(first, last)
    }

    /// One after the other and only once the timeline rests: every picture is a read of its own.
    private func loadFilm() {
        filmTask?.cancel()
        guard let engine, engine.hasFirstFrame, !isClosed else { return }
        let slot = filmSlotLength, length = window.length, total = window.total
        let missing = visibleFilmSlots.filter { film[FilmKey(length: length, index: $0)] == nil }
        guard !missing.isEmpty else { return }
        filmTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            for index in missing {
                guard !Task.isCancelled else { return }
                let time = min((Double(index) + 0.5) * slot, max(0, total - 0.1))
                let image = await engine.scrubThumbnail(at: time, maxWidth: 160)
                guard !Task.isCancelled, let self else { return }
                guard let image else { continue }
                if self.film.count >= 80 { self.film = self.film.filter { $0.key.length == length } }
                if self.film.count >= 80 { self.film.removeAll() }
                self.film[FilmKey(length: length, index: index)] = image
            }
        }
    }

    // MARK: Result

    /// The marker's picture: the frame at the chosen start.
    func startStill() -> MarkerStartStill {
        let engine = engine, url = source.url, time = range.pictureTime(for: range.start, takesNextFrame: true)
        return MarkerStartStill {
            var image = await engine?.captureFrame(at: time, maxSize: kCaptureFrameMaxSize)
            // The tool may be closed by now, and its player with it.
            if image == nil, let url {
                image = await AetherSceneEngine.captureFrame(from: url, at: time, maxSize: kCaptureFrameMaxSize)
            }
            return image?.jpegData(compressionQuality: 0.88)
        }
    }

    /// `6:50.467`, `1:02:03.040`.
    static func timeText(_ seconds: Double) -> String {
        let millis = Int((max(0, seconds.isFinite ? seconds : 0) * 1000).rounded())
        let hours = millis / 3_600_000, minutes = millis / 60_000 % 60
        let secs = millis / 1000 % 60, rest = millis % 1000
        return hours > 0
            ? String(format: "%d:%02d:%02d.%03d", hours, minutes, secs, rest)
            : String(format: "%d:%02d.%03d", minutes, secs, rest)
    }

    static func shortTimeText(_ seconds: Double) -> String {
        let total = Int(max(0, seconds.isFinite ? seconds : 0))
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Start / end row

/// The start or the end with milliseconds. A tap shows its frame and hands it the frame steps.
struct MarkerTrimTimeRow: View {
    @ObservedObject var model: MarkerTrimModel
    let handle: MarkerTrimModel.Handle
    @ObservedObject private var appearance = AppearanceManager.shared

    private var title: String { Self.title(handle == .start ? "action_start_time" : "end_time") }

    /// The time labels carry a colon in every language, which these rows do not need.
    static func title(_ key: String) -> String {
        tr(key).trimmingCharacters(in: CharacterSet(charactersIn: ":： \u{00A0}\u{202F}"))
    }

    var body: some View {
        let isActive = model.activeHandle == handle
        let time = MarkerTrimModel.timeText(model.time(of: handle))
        Button { model.activate(handle) } label: {
            HStack {
                Text(title)
                    .foregroundColor(.primary)
                Spacer()
                Text(time)
                    .monospacedDigit()
                    .fontWeight(isActive ? .semibold : .regular)
                    .foregroundColor(isActive ? appearance.tintColor : .secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(time)
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
        .accessibilityAdjustableAction { direction in
            model.activate(handle)
            model.step(direction == .increment ? 1 : -1)
        }
    }
}

// MARK: - Studio

struct MarkerTrimStudio: View {
    @ObservedObject var model: MarkerTrimModel
    /// A sheet in landscape on an iPhone: the picture leaves room for the timeline.
    var isCompact = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @ObservedObject private var appearance = AppearanceManager.shared

    private var pictureHeight: CGFloat {
        if isCompact { return 140 }
        if model.isPortrait { return 280 }
        #if os(macOS)
        return 260
        #else
        return horizontalSizeClass == .regular ? 260 : 190
        #endif
    }

    var body: some View {
        VStack(spacing: isCompact ? 8 : 12) {
            if let engine = model.engine {
                MarkerTrimPicture(engine: engine)
                    .frame(maxWidth: .infinity)
                    .frame(height: pictureHeight)
                    .overlay(alignment: .topLeading) { positionLabel }
                    .clipShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.small))
                    .contentShape(Rectangle())
                    .onTapGesture { model.togglePlay() }
            } else {
                Text(tr("playback_engine_unavailable"))
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 80)
            }

            transport

            VStack(spacing: 4) {
                MarkerTrimTimeline(model: model)
                    .frame(height: isCompact ? 44 : 54)
                HStack {
                    Text(MarkerTrimModel.shortTimeText(model.window.start))
                    Spacer()
                    Text(MarkerTrimModel.timeText(model.range.length))
                        .fontWeight(.semibold)
                        .foregroundColor(.primary)
                        .accessibilityLabel(tr("duration"))
                        .accessibilityValue(MarkerTrimModel.timeText(model.range.length))
                    Spacer()
                    Text(MarkerTrimModel.shortTimeText(model.window.end))
                }
                .font(.caption.monospacedDigit())
                .foregroundColor(.secondary)
                MarkerTrimOverview(model: model)
                    .frame(height: 24)
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { startHere; endHere; playSelection }
                VStack(spacing: 8) {
                    HStack(spacing: 8) { startHere; endHere }
                    playSelection
                }
            }

            if let engine = model.engine { MarkerTrimConvertedHint(engine: engine) }
        }
        .padding(.vertical, 6)
    }

    private var positionLabel: some View {
        Text(MarkerTrimModel.timeText(model.position))
            .font(.caption.weight(.semibold).monospacedDigit())
            .foregroundColor(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.black.opacity(0.55), in: Capsule())
            .padding(8)
            .allowsHitTesting(false)
    }

    private var transport: some View {
        HStack(spacing: isCompact ? 0 : 4) {
            icon("backward.frame.fill", tr("previous_frame")) { model.step(-1) }
                .buttonRepeatBehavior(.enabled)
            icon(model.isPlaying ? "pause.fill" : "play.fill",
                 model.isPlaying ? tr("action_pause") : tr("action_play")) { model.togglePlay() }
            icon("forward.frame.fill", tr("next_frame")) { model.step(1) }
                .buttonRepeatBehavior(.enabled)
            Spacer(minLength: 0)
            icon(model.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                 model.isMuted ? tr("unmute") : tr("mute")) { model.toggleMute() }
            icon("minus.magnifyingglass", tr("action_zoom_out"), enabled: model.window.canZoomOut) { model.zoomOut() }
            icon("plus.magnifyingglass", tr("action_zoom_in"), enabled: model.window.canZoomIn) { model.zoomIn() }
        }
    }

    private func icon(_ name: String, _ label: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(enabled ? .primary : .secondary.opacity(0.5))
                // Half a short iPhone in landscape has no room for six times 44 pt.
                .frame(minWidth: 28, maxWidth: 44)
                .frame(height: isCompact ? 32 : 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .layoutPriority(1)
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    private var startHere: some View {
        pill(tr("action_start_here"), "arrow.right.to.line") { model.setStartHere() }
    }

    private var endHere: some View {
        pill(tr("action_end_here"), "arrow.left.to.line", enabled: model.canSetEndHere) { model.setEndHere() }
    }

    private var playSelection: some View {
        pill(tr("action_play_selection"), model.isLooping ? "pause.fill" : "repeat", selected: model.isLooping) {
            model.toggleSelectionPlayback()
        }
    }

    private func pill(_ title: String, _ symbol: String, enabled: Bool = true, selected: Bool = false,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            // No Label: in a Form it reports a width it can't keep, and the titles get cut off.
            HStack(spacing: 6) {
                Image(systemName: symbol).accessibilityHidden(true)
                Text(title).lineLimit(1).minimumScaleFactor(0.75)
            }
                .font(.subheadline.weight(.semibold))
                .foregroundColor(selected ? Color.onAppTint : (enabled ? .primary : .secondary.opacity(0.5)))
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
                .background(selected ? appearance.tintColor : Color.appBackground)
                .clipShape(Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

private struct MarkerTrimPicture: View {
    @ObservedObject var engine: AetherSceneEngine

    var body: some View {
        // The hint under the buttons says it in words.
        AetherVideoSurface(engine: engine, showsTranscodeTag: false)
            .overlay {
                if let message = engine.errorMessage {
                    Text(message)
                        .font(.caption)
                        .foregroundColor(.white)
                        .multilineTextAlignment(.center)
                        .padding()
                } else if !engine.hasFirstFrame {
                    ProgressView().tint(.white)
                }
            }
    }
}

private struct MarkerTrimConvertedHint: View {
    @ObservedObject var engine: AetherSceneEngine

    var body: some View {
        if engine.isUsingTranscodeFallback {
            Text(tr("hint_marker_times_may_be_off"))
                .font(.caption)
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Timeline

private struct MarkerTrimTimeline: View {
    @ObservedObject var model: MarkerTrimModel
    @ObservedObject private var appearance = AppearanceManager.shared

    /// The handles sit outside the selection, so they never cover each other, and the strip
    /// keeps room for them at both ends of the video.
    private static let handleWidth: CGFloat = 16

    private enum Grip { case handle(MarkerTrimModel.Handle), playhead, window }
    private struct Drag {
        let origin: CGPoint
        let grip: Grip
        let startTime: Double
    }
    @State private var drag: Drag?

    var body: some View {
        GeometryReader { geometry in
            let plot = max(1, geometry.size.width - Self.handleWidth * 2)
            let height = geometry.size.height
            let startX = x(model.range.start, plot), endX = x(model.range.end, plot)
            ZStack(alignment: .topLeading) {
                Color.black.opacity(0.35)
                filmStrip(plot: plot, height: height)
                // Outside the selection.
                Color.black.opacity(0.55)
                    .frame(width: max(0, min(startX, geometry.size.width)))
                Color.black.opacity(0.55)
                    .frame(width: max(0, geometry.size.width - max(0, endX)))
                    .offset(x: max(0, endX))
                if endX > 0, startX < geometry.size.width {
                    Rectangle()
                        .stroke(appearance.tintColor, lineWidth: 2)
                        .frame(width: max(1, endX - startX), height: height - 2)
                        .offset(x: startX, y: 1)
                }
                handle(.start, height: height).offset(x: startX - Self.handleWidth)
                handle(.end, height: height).offset(x: endX)
                Rectangle()
                    .fill(Color.white)
                    .frame(width: 2, height: height)
                    .shadow(color: .black.opacity(0.6), radius: 1)
                    .offset(x: x(model.position, plot) - 1)
            }
            .frame(width: geometry.size.width, height: height, alignment: .topLeading)
            .clipShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.small))
            .contentShape(Rectangle())
            .highPriorityGesture(gesture(plot: plot))
        }
        .accessibilityHidden(true)
    }

    private func x(_ time: Double, _ plot: CGFloat) -> CGFloat {
        // Far outside is as good as just outside; huge offsets are not drawn anyway.
        let fraction = min(max(-1, model.window.fraction(of: time)), 2)
        return Self.handleWidth + CGFloat(fraction) * plot
    }

    private func handle(_ handle: MarkerTrimModel.Handle, height: CGFloat) -> some View {
        let isActive = model.activeHandle == handle
        return ZStack {
            appearance.tintColor
            Image(systemName: handle == .start ? "chevron.compact.left" : "chevron.compact.right")
                .font(.system(size: 18, weight: .bold))
                .foregroundColor(Color.onAppTint)
        }
        .frame(width: Self.handleWidth, height: height)
        .overlay {
            if isActive { Rectangle().stroke(Color.white, lineWidth: 2) }
        }
    }

    private func filmStrip(plot: CGFloat, height: CGFloat) -> some View {
        let slot = model.filmSlotLength
        let width = plot / CGFloat(MarkerTrimModel.filmSlots)
        return ForEach(Array(model.visibleFilmSlots), id: \.self) { index in
            if let image = model.film[.init(length: model.window.length, index: index)] {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: width, height: height)
                    .clipped()
                    .offset(x: x(Double(index) * slot, plot))
            }
        }
    }

    private func grip(at location: CGFloat, plot: CGFloat) -> Grip {
        let half = Self.handleWidth / 2
        let toStart = abs(location - (x(model.range.start, plot) - half))
        let toEnd = abs(location - (x(model.range.end, plot) + half))
        if min(toStart, toEnd) <= 24 { return .handle(toStart <= toEnd ? .start : .end) }
        if abs(location - x(model.position, plot)) <= 14 { return .playhead }
        return .window
    }

    private func gesture(plot: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                // A drag the form took over for scrolling never ends: a new origin is a new drag.
                if drag?.origin != value.startLocation { begin(value, plot: plot) }
                guard let drag, abs(value.translation.width) >= 2 || moved else { return }
                moved = true
                let delta = Double(value.translation.width / plot) * model.window.length
                switch drag.grip {
                case .handle(let handle): model.move(handle, to: inWindow(drag.startTime + delta))
                case .playhead: model.movePlayhead(to: inWindow(drag.startTime + delta))
                case .window: model.pan(to: drag.startTime - delta)
                }
            }
            .onEnded { value in
                if let drag {
                    if case .window = drag.grip {
                        if !moved {
                            let fraction = Double((value.location.x - Self.handleWidth) / plot)
                            model.movePlayhead(to: model.window.start + min(max(0, fraction), 1) * model.window.length)
                        }
                    } else {
                        model.revealFocus()
                    }
                }
                self.drag = nil
            }
    }

    @State private var moved = false

    private func begin(_ value: DragGesture.Value, plot: CGFloat) {
        moved = false
        let grip = grip(at: value.startLocation.x, plot: plot)
        let time: Double
        switch grip {
        case .handle(let handle):
            HapticManager.light()
            // Not `activate`: the window must stay where it is under the finger.
            model.move(handle, to: model.time(of: handle))
            time = model.time(of: handle)
        case .playhead: time = model.position
        case .window: time = model.window.start
        }
        drag = Drag(origin: value.startLocation, grip: grip, startTime: time)
    }

    private func inWindow(_ time: Double) -> Double {
        min(max(model.window.start, time), model.window.end)
    }
}

/// The whole video: where the timeline is, where the selection is. A tap or drag goes there.
private struct MarkerTrimOverview: View {
    @ObservedObject var model: MarkerTrimModel
    @ObservedObject private var appearance = AppearanceManager.shared

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let total = max(model.window.total, 0.001)
            let scale = { (time: Double) in CGFloat(time / total) * width }
            ZStack(alignment: .leading) {
                Capsule().fill(Color.gray.opacity(0.3)).frame(height: 6)
                Capsule()
                    .fill(Color.gray.opacity(0.55))
                    .frame(width: max(8, scale(model.window.length)), height: 10)
                    .offset(x: min(scale(model.window.start), width - 8))
                Capsule()
                    .fill(appearance.tintColor)
                    .frame(width: max(3, scale(model.range.length)), height: 6)
                    .offset(x: min(scale(model.range.start), width - 3))
                Rectangle()
                    .fill(Color.primary)
                    .frame(width: 2, height: 14)
                    .offset(x: min(scale(model.position), width - 2))
            }
            .frame(width: width, height: geometry.size.height)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 0).onChanged { value in
                    model.jump(to: Double(min(max(0, value.location.x / max(1, width)), 1)) * total)
                }
            )
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Edit an existing marker

/// "Edit Marker": the cutting tool on a marker's start and end. Tag and title stay as they are.
struct EditMarkerSheet: View {
    let marker: SceneMarker
    let sceneId: String
    @ObservedObject var viewModel: StashDBViewModel
    @StateObject private var trim: MarkerTrimModel
    @State private var isSaving = false
    @State private var isCompactHeight = false
    @Environment(\.stashyDismiss) private var dismiss

    init(marker: SceneMarker, scene: Scene, hostEngine: AetherSceneEngine?, viewModel: StashDBViewModel) {
        self.marker = marker
        self.sceneId = scene.id
        self.viewModel = viewModel
        // An autoclosure: SwiftUI builds one model per sheet, not one per render.
        _trim = StateObject(wrappedValue: MarkerTrimModel(source: MarkerVideoSource(scene: scene),
                                                          start: marker.seconds,
                                                          end: marker.endSeconds,
                                                          hostEngine: hostEngine))
    }

    private var name: String {
        let title = marker.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return title.isEmpty ? (marker.primaryTag?.name ?? "") : title
    }

    /// The times to save. One still on the frame it was stored on goes back as it was: the frame
    /// grid must not shift it.
    private var times: (start: Double, end: Double) {
        let range = trim.range
        let keepsStart = range.start == range.snapped(marker.seconds)
        let keptEnd = marker.endSeconds.flatMap { range.end == range.snapped($0) ? $0 : nil }
        return (keepsStart ? marker.seconds : range.start, keptEnd ?? range.end)
    }

    /// A marker without an end gets the one preset here, so saving it unchanged is a change too.
    private var hasChanges: Bool {
        times.start != marker.seconds || times.end != marker.endSeconds
    }

    var body: some View {
        NavigationStack {
            Group {
                if isCompactHeight {
                    HStack(alignment: .top, spacing: DesignTokens.Spacing.lg) {
                        Form { timeRows }.frame(maxWidth: .infinity)
                        Form { studio }
                            .contentMargins(.top, 8, for: .scrollContent)
                            .frame(maxWidth: .infinity)
                    }
                } else {
                    Form {
                        timeRows
                        studio
                    }
                }
            }
            .applyAppBackground()
            .scrollContentBackground(.hidden)
            .stashyModalSheetChrome(tr("action_edit_marker"), onBack: { dismiss() }) {
                StashyChromeTrailingTextButton(title: tr("action_save"), enabled: hasChanges && !isSaving, isBusy: isSaving) {
                    save()
                }
            }
            .background {
                GeometryReader { geometry in
                    let isCompact = geometry.size.height < AddMarkerSheet.compactHeightLimit
                    Color.clear
                        .onAppear { isCompactHeight = isCompact }
                        .onChange(of: isCompact) { _, newValue in isCompactHeight = newValue }
                }
                .ignoresSafeArea(.keyboard)
            }
        }
        // A handle dragged downwards must not close the sheet.
        .interactiveDismissDisabled()
        .onDisappear { trim.close() }
    }

    private var timeRows: some View {
        Section(header: Text(name)) {
            MarkerTrimTimeRow(model: trim, handle: .start)
            MarkerTrimTimeRow(model: trim, handle: .end)
        }
        .listRowBackground(Color.secondaryAppBackground)
    }

    private var studio: some View {
        Section { MarkerTrimStudio(model: trim, isCompact: isCompactHeight) }
            .listRowBackground(Color.secondaryAppBackground)
    }

    private func save() {
        isSaving = true
        if trim.isPlaying { trim.pause() }
        let (start, end) = times
        let still = start == marker.seconds ? nil : trim.startStill()
        viewModel.updateSceneMarkerTimes(marker, sceneId: sceneId, seconds: start, endSeconds: end) { updated in
            Task { @MainActor in
                guard let updated else {
                    isSaving = false
                    ToastManager.shared.show(tr("error_update_marker"), icon: "exclamationmark.triangle", style: .error)
                    return
                }
                var stored = false
                if let still, let frame = await still.jpeg(within: 4) {
                    ImageCache.shared.storeMarkerStill(frame, marker: updated, sceneId: sceneId)
                    AddMarkerSheet.postScreenshotReady(updated, replacing: .ownFrame)
                    stored = true
                }
                HapticManager.light()
                ToastManager.shared.show(tr("marker_updated"), icon: "checkmark.circle", style: .success)
                dismiss()
                // Stash deletes the marker's still and preview when the start or the end changes.
                // The still itself only differs with a new start: without a frame of our own
                // the cards then take the server's new picture.
                AddMarkerSheet.generateServerFiles(for: updated, sceneId: sceneId, viewModel: viewModel,
                                                   replacing: start == marker.seconds || stored ? nil : .server)
            }
        }
    }
}

/// "Edit Marker" for a marker's context menu, above `MarkerDeleteMenuButton`.
/// Nothing for an account that may not edit.
struct MarkerEditMenuButton: View {
    let action: () -> Void
    @ObservedObject private var accessStore = ServerAccessStore.shared

    var body: some View {
        if accessStore.access.canEdit {
            Button(action: action) {
                Label(tr("action_edit_marker"), systemImage: "slider.horizontal.below.rectangle")
            }
        }
    }
}

extension View {
    /// Opens Edit Marker for `marker` (set it to edit). `scene` stands in for a marker that does
    /// not carry its own; `hostEngine` is the page's player, which rests meanwhile.
    func markerEditSheet(_ marker: Binding<SceneMarker?>, scene: Scene? = nil, hostEngine: AetherSceneEngine? = nil,
                         viewModel: StashDBViewModel) -> some View {
        // On its own view: two sheets on one do not present reliably.
        background {
            Color.clear.sheet(item: marker) { item in
                if let scene = scene ?? item.scene?.toScene() {
                    EditMarkerSheet(marker: item, scene: scene, hostEngine: hostEngine, viewModel: viewModel)
                }
            }
        }
    }
}
#endif
