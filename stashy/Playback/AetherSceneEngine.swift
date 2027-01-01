//
//  AetherSceneEngine.swift
//  stashy
//
//  Adapter around AetherEngine so the app's playback surfaces can talk to
//  it with the small vocabulary they already use for AVPlayer
//  (time, playing, seek, rate, mute, loop). The engine itself stays
//  reachable via `engine` for the SwiftUI surface.
//

#if canImport(AetherEngine)

import Foundation
import Combine
import AVFoundation
import CoreGraphics
import Network
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif
// Diagnostics: `usesHardwareAV1OnTVOS`, see `AetherPlaybackBootstrap`.
@_spi(Diagnostics) import AetherEngine

/// Whether a playback surface may claim the shared audio session. `.playback` claims it through
/// `AudioSessionCoordinator` only while it actually plays with sound; muted card previews ask
/// for `.ambient` and never claim it; a surface that manages the session itself asks for `.none`.
enum AetherAudioSessionPolicy {
    case playback
    case ambient
    case none
}

/// A bitmap subtitle cue resolved for the current playhead. Deliberately a local value type:
/// the app already owns a `SubtitleCue` (the AVPlayer caption path), so the engine's cue type
/// never leaves this file.
struct AetherSubtitleImageCue {
    let image: CGImage
    /// Normalized [0, 1] rect against the subtitle canvas.
    let position: CGRect
    /// Coded canvas the position is normalized against; `.zero` when unknown.
    let canvasSize: CGSize
}

extension AetherSubtitleImageCue: Equatable {
    static func == (lhs: AetherSubtitleImageCue, rhs: AetherSubtitleImageCue) -> Bool {
        lhs.image === rhs.image && lhs.position == rhs.position && lhs.canvasSize == rhs.canvasSize
    }
}

@MainActor
final class AetherSceneEngine: ObservableObject {

    /// The underlying engine; the SwiftUI surface binds to this directly.
    let engine: AetherEngine

    /// Which source the session is playing: the original file, or one of the server's
    /// transcodes the ladder fell back to.
    enum SourceKind: String {
        case original
        case hlsTranscode
        case mp4Transcode

        var isTranscode: Bool { self != .original }
    }

    // MARK: - Published state

    @Published private(set) var currentTime: Double = 0
    @Published private(set) var duration: Double = 0
    /// End of the loaded stretch ahead of the playhead, for the time bars' buffer fill. 0 while
    /// nothing is known, and for local files (all of it is there). Moves in coarse steps, so it
    /// does not re-render the player surfaces on every engine update.
    @Published private(set) var bufferedTime: Double = 0
    /// True only while playback really moves (engine phase `.playing`).
    @Published private(set) var isPlaying: Bool = false
    @Published private(set) var isBuffering: Bool = false
    @Published private(set) var hasFirstFrame: Bool = false
    /// Latched once a frame of the current item has been shown; survives the reloads a session
    /// makes on its own (track switch, ended-loop, background rebuild) so a poster is only ever
    /// drawn before the very first picture of a title, never over a reload's brief gap.
    @Published private(set) var hasPresentedFrame: Bool = false
    @Published private(set) var didEnd: Bool = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var audioTracks: [TrackInfo] = []
    @Published private(set) var activeAudioTrackIndex: Int?
    /// Embedded text/bitmap streams, sidecar files and live renditions in one list.
    @Published private(set) var subtitleTracks: [TrackInfo] = []
    @Published private(set) var activeSubtitleTrackIndex: Int?
    @Published private(set) var isSubtitleActive: Bool = false
    /// The text of the cue covering the current source time, already flattened from rich text.
    @Published private(set) var currentSubtitleText: String?
    /// The bitmap cue covering the current source time (PGS / DVB / DVD tracks).
    @Published private(set) var currentSubtitleImage: AetherSubtitleImageCue?
    /// Non-nil only on a route that actually owns an AVPlayerLayer (PiP).
    @Published private(set) var pipPlayerLayer: AVPlayerLayer?
    /// The item AI Motion's frame analysis can attach an `AVPlayerItemVideoOutput` to.
    /// Non-nil only on the AVPlayer-backed routes (`.loopback`, `.remoteBypass`) — the software
    /// route decodes into its own layer and never produces an `AVPlayerItem`.
    /// Re-emitted on every (re)load, because items are swapped in place under the same player.
    @Published private(set) var analysisPlayerItem: AVPlayerItem?

    /// Which rung of the source ladder is playing.
    @Published private(set) var activeSourceKind: SourceKind = .original
    /// Convenience mirror of `activeSourceKind != .original`, for the badge every surface draws.
    @Published private(set) var isUsingTranscodeFallback: Bool = false
    /// What is playing, as the player menu's "Stream Source" names it (#28).
    @Published private(set) var streamChoice: PlaybackStreamChoice = .original

    // MARK: - Callbacks

    var onTime: ((Double, Double) -> Void)?
    /// `bufferedTime` moved; also while paused, when `onTime` is silent.
    var onBufferedTime: ((Double) -> Void)?
    var onPlayingChanged: ((Bool) -> Void)?
    var onReachedEnd: (() -> Void)?
    var onFirstFrame: (() -> Void)?
    /// Fires whenever `analysisPlayerItem` changes, including to nil (software route, teardown).
    /// Hosts re-run their AI Motion setup from here — a reload swaps the item without any
    /// other signal.
    var onAnalysisItemChanged: ((AVPlayerItem?) -> Void)?

    // MARK: - Host-controlled knobs

    /// Loop the current item shortly before its end instead of ending.
    var loopsAtEnd: Bool = false

    /// Server transcodes to fall back to, in order, when the original cannot be played
    /// (`Scene.transcodeFallbackURLs`). Set before `load`; empty disables the ladder, which is
    /// what markers, clips, previews and local downloads want.
    var fallbackSources: [URL] = []

    /// Duration of the item, handed to the engine for the progressive-transcode rung: that
    /// origin is sequential, so the demuxer cannot measure a duration of its own.
    var fallbackDeclaredDuration: Double?

    /// Plays the original whatever Settings › Playback says about source and quality (the marker
    /// cutting tool needs its frames); the ladder still catches a file that cannot be played.
    /// Set before `load`.
    var prefersOriginalSource: Bool = false

    /// Seeks land on the exact frame on every route. Costs AV1 in software the decode from the
    /// keyframe before the target, so only where the frame matters.
    var seeksExactly: Bool = false

    /// An exact seek shows the first frame that starts at or after the target (software route)
    /// instead of the one that covers it (AVPlayer).
    var showsFrameAfterTarget: Bool { engine.videoRoute == .software }

    /// Frame rate the engine measured for the running source.
    var sourceFrameRate: Double? { engine.sourceVideoFrameRate }

    /// Fires once per switch, with the rung the ladder moved to. Hosts use it for a toast.
    var onTranscodeFallback: ((SourceKind) -> Void)?

    /// Whether this engine may claim the audio session while audible. Previews use `.ambient`
    /// so they never steal the session from a playing scene or another app.
    var audioSessionPolicy: AetherAudioSessionPolicy = .playback {
        didSet { updateAudioSessionClaim() }
    }

    /// Surfaces that actually draw subtitles switch this on, so "Show subtitles automatically"
    /// (Settings → Playback) picks the preferred track once a load's tracks are known. Muted
    /// card previews leave it off — they render no cues at all.
    var autoSelectsPreferredSubtitleTrack: Bool = false {
        didSet {
            guard autoSelectsPreferredSubtitleTrack, !oldValue else { return }
            // The tracks of the running load may already be published, so the switch itself
            // has to make the attempt; the sink alone would never fire again.
            autoSelectPreferredSubtitleIfNeeded()
        }
    }

    /// Whether the engine owns the system Now-Playing session for the native video path.
    /// Must be set before the first `load` — the native host is built with this value.
    #if os(iOS) || os(tvOS)
    var ownsNowPlaying: Bool {
        get { engine.ownsVideoNowPlayingSession }
        set { engine.ownsVideoNowPlayingSession = newValue }
    }

    /// Stages Now-Playing metadata. Ignored unless `ownsNowPlaying` is set.
    func setNowPlayingInfo(_ info: [String: Any]) {
        engine.setVideoNowPlayingInfo(info)
    }
    #else
    // The engine has no MPNowPlayingSession on macOS.
    var ownsNowPlaying: Bool {
        get { false }
        set {}
    }

    func setNowPlayingInfo(_ info: [String: Any]) {}
    #endif

    /// Presentation size of the current source, in pixels, or nil while unknown.
    /// The software route reports the settled picture size directly; the AVPlayer-backed routes
    /// only have coded dimensions, so the pixel aspect is applied to the width.
    var sourceSize: CGSize? {
        if let size = engine.softwareDisplaySize, size.width > 0, size.height > 0 { return size }
        let width = Double(engine.sourceVideoWidth)
        let height = Double(engine.sourceVideoHeight)
        guard width > 0, height > 0 else { return nil }
        let aspect = engine.sourceVideoPixelAspectRatio
        let scale = (aspect.isFinite && aspect > 0) ? aspect : 1
        return CGSize(width: width * scale, height: height)
    }

    private(set) var currentURL: URL?

    private var _rate: Float = 1.0
    /// Playback speed. Never forwarded as 0 (that would be a pause on the engine).
    /// Fastest rate the current route plays natively — 2× for video on the native route,
    /// 3× on the software route and for audio-only sessions.
    var maxNativeRate: Float { engine.maxSupportedRate }

    var rate: Float {
        get { _rate }
        set {
            let clamped = max(0.1, min(newValue, engine.maxSupportedRate))
            _rate = clamped
            // Always forwarded, never short-circuited on equality: the engine drops the speed
            // back to 1.0 on a load (the ended-reload, a quality switch) while `_rate` still
            // holds the old pick, so a re-select of the same value must reach the engine.
            engine.setRate(clamped)
        }
    }

    /// Re-asserts the picked speed on the running session. `setRate` before a session is
    /// ready is a no-op on the engine, so the pick is replayed once the transport moves.
    private func applyRateState() {
        guard abs(_rate - 1.0) > 0.001 else { return }
        engine.setRate(_rate)
    }

    private var unmutedVolume: Float = 1.0
    private var _isMuted: Bool = false
    /// The engine has no mute flag; this drives `volume` and remembers the level.
    var isMuted: Bool {
        get { _isMuted }
        set {
            // No early-out on an unchanged value: the software route builds its audio output
            // only after `load` returns, so a re-assert has to write through to be effective.
            if newValue, !_isMuted {
                let current = engine.volume
                if current > 0 { unmutedVolume = current }
            }
            let unmuting = _isMuted && !newValue
            _isMuted = newValue
            applyVolumeState()
            updateAudioSessionClaim(grace: AudioSessionCoordinator.stopGrace, restartsAudioOutput: unmuting)
        }
    }

    /// Output level in 0…1. Reads the engine directly; writing remembers the level as the
    /// unmuted one, so a later unmute restores it. Setting a level above zero while muted is
    /// treated as an unmute — that is what dragging the volume slider means.
    var volume: Float {
        get { engine.volume }
        set {
            let clamped = max(0, min(newValue, 1))
            guard clamped > 0 else {
                // Zero is a level, not a mute: `unmutedVolume` keeps the remembered value so a
                // later unmute does not resurrect silence.
                engine.volume = 0
                updateAudioSessionClaim(grace: AudioSessionCoordinator.stopGrace)
                return
            }
            unmutedVolume = clamped
            let unmuting = _isMuted
            _isMuted = false
            applyVolumeState()
            updateAudioSessionClaim(restartsAudioOutput: unmuting)
        }
    }

    /// Writes the current mute state onto the engine. Idempotent, so it can be re-applied at
    /// every point where the audio output may have been (re)created.
    private func applyVolumeState() {
        engine.volume = _isMuted ? 0 : (unmutedVolume > 0 ? unmutedVolume : 1.0)
    }

    // MARK: - Audio session claim

    /// Last state handed to the coordinator, so phase ticks do not flood its queue.
    private var lastAudioClaim: (audible: Bool, live: Bool, playing: Bool)?
    /// The engine's init declares a non-mixable category off-main; the first load waits until
    /// the coordinator has turned it back into the mixable idle one (iOS).
    private var engineCategoryAbsorption: Task<Void, Never>?

    /// Audible = playing (or holding a PiP window) with sound on a surface allowed to claim
    /// the session. Only then does the app interrupt other audio.
    private func updateAudioSessionClaim(grace: TimeInterval = AudioSessionCoordinator.pauseGrace,
                                         restartsAudioOutput: Bool = false) {
        updateIdleTimerClaim()
        let hasSound = !_isMuted && engine.volume > 0
        let audible = audioSessionPolicy == .playback
            && hasSound
            && currentURL != nil
            && (isPlaying || engine.pictureInPictureActive)
        let live = currentURL != nil
        let playing = audioSessionPolicy == .playback && currentURL != nil && isPlaying
        if let last = lastAudioClaim, last.audible == audible, last.live == live, last.playing == playing { return }
        lastAudioClaim = (audible, live, playing)
        var onExclusiveAcquired: (@Sendable () -> Void)?
        if restartsAudioOutput {
            onExclusiveAcquired = { [weak self] in
                DispatchQueue.main.async { [weak self] in self?.restartAudioOutput() }
            }
        }
        AudioSessionCoordinator.shared.update(owner: ObjectIdentifier(self),
                                              audible: audible,
                                              live: live,
                                              playing: playing,
                                              grace: grace,
                                              onExclusiveAcquired: onExclusiveAcquired)
    }

    // MARK: - Audio output restart

    /// How long the transport rests while the audio output restarts: short enough to pass as a
    /// hiccup, long enough for the stop to reach the audio pipeline.
    private static let audioOutputRestartGap: Duration = .milliseconds(100)
    private var audioOutputRestart: Task<Void, Never>?

    /// A player that kept running while muted does not pick up the session taken for the unmute
    /// (nor one given up and reactivated under it after an earlier mute): the volume is right,
    /// the output stays silent until the transport changes. So the unmute changes it, without
    /// reporting a pause: `handlePhase` ignores it and `isPlaying` holds.
    private func restartAudioOutput() {
        guard !_isMuted, isPlaying, audioOutputRestart == nil else { return }
        engine.pause()
        audioOutputRestart = Task { [weak self] in
            try? await Task.sleep(for: Self.audioOutputRestartGap)
            guard let self, !Task.isCancelled else { return }
            self.audioOutputRestart = nil
            self.engine.play()
        }
    }

    /// The transport is about to be decided by someone else: the restart must not resume over it.
    private func cancelAudioOutputRestart() {
        guard let restart = audioOutputRestart else { return }
        restart.cancel()
        audioOutputRestart = nil
        handlePhase(engine.playbackPhase)
    }

    // MARK: - Idle timer claim

    /// Last state handed to `IdleTimerCoordinator`.
    private var lastIdleTimerClaim = false

    /// Keeps the screen on while this engine actually plays on screen. Muted card previews
    /// (`.ambient`) never claim it; a Picture-in-Picture window doesn't need it. Runs on every
    /// phase / PiP / policy change and on `stop()` (all funnel through `updateAudioSessionClaim`).
    private func updateIdleTimerClaim() {
        let claim = audioSessionPolicy != .ambient
            && currentURL != nil
            && isPlaying
            && !engine.pictureInPictureActive
        guard claim != lastIdleTimerClaim else { return }
        lastIdleTimerClaim = claim
        IdleTimerCoordinator.shared.setActive(claim, for: ObjectIdentifier(self))
    }

    // MARK: - Internals

    private var cancellables = Set<AnyCancellable>()
    /// Guards against a superseded load's completion touching newer state.
    private var loadGeneration: Int = 0
    /// The load whose subtitle selection is already settled — either by the auto-pick or by the
    /// user. Compared against `loadGeneration`, so every new load starts undecided again and a
    /// manual pick (including "Off") is never overridden within the same playback.
    private var subtitleDecisionGeneration: Int?
    /// A seek that came in while a load was running (marker tapped before the scene played):
    /// the start of a load still waiting for the engine, else applied once on ready.
    private var pendingStartSeek = PendingStartSeek()
    /// A host load is between `load(url:)` and its `performLoad` (the head sniff): the source the
    /// engine names is still the previous one.
    private var hostLoadWaiting = false
    /// `seek(to:)` coalescing: the newest target waiting behind the running seek.
    private var queuedSeekTarget: Double?
    private var isSeekRunning = false
    private var loopSeekInFlight = false
    private var isLoading = false
    /// Fallback still extractor for the software route (no SegmentCache, so no cache-backed
    /// stills). Kept for the session and torn down on `stop()` / a load of a different URL.
    private var scrubExtractor: FrameExtractor?
    private var scrubExtractorURL: URL?

    // MARK: Source ladder

    /// The URL the host asked for. A `load` of a different one resets the ladder.
    private var primarySourceURL: URL?
    /// The URL the current rung loads from, before any `?start=` shift.
    private var activeSourceBaseURL: URL?
    /// The player menu's pick for the running item (#28); nil follows Settings › Playback.
    /// Another item starts without one.
    private var streamOverride: PlaybackStreamChoice?
    /// Quality the current item's ladder is on, read when its load starts.
    private var itemQuality: PlaybackStreamQuality = .original
    /// `fallbackSources` at the item's quality, index for index.
    private var ladderSources: [URL] {
        fallbackSources.map { PlaybackSourcePlan.applying(quality: itemQuality, to: $0) }
    }
    /// Start and intent of a host load that still waits for its head sniff.
    private var waitingLoadStart: Double?
    private var waitingLoadAutoplay = true
    /// Rung the session is on: -1 is the original, 0… index into `fallbackSources`.
    private var fallbackRung: Int = -1
    /// One escalation at a time; a failing source usually fires several triggers at once. Ids per
    /// switch, so a superseded switch never clears a newer one or reports its rung (#22, M5).
    private var fallbackSwitchGate = FallbackSwitchGate()
    /// Playback intent the current source was loaded with, replayed on the next rung.
    private var lastAutoplayIntent = true
    /// `customizeOptions` of the host's load, replayed on every rung and internal reload.
    private var hostCustomizeOptions: ((inout LoadOptions) -> Void)?
    /// Seconds the sequential transcode was started at (`?start=`); the engine's clock is
    /// zero-based there, so this is added back on the way out.
    private var sourceTimeOffset: Double = 0

    // MARK: Part of a longer file (Stasharr)

    /// The stretch of the file the loaded item plays. Outside this class all times (playhead,
    /// length, buffer, seeks, stills) count from its start; only the calls into the engine use the
    /// file's own time. nil plays the whole file.
    private var part: ScenePart?
    /// The part of the item a host load asked for; becomes `part` when that load starts.
    private var requestedPart: ScenePart?
    /// Playback stopped at the part's end while the file goes on: `didEnd` without the engine's
    /// own, terminal `.ended`.
    private var endedAtPartEnd = false
    /// How close to the part's end counts as the end.
    private static let partEndSlack = 0.08

    private func fileTime(_ seconds: Double) -> Double { seconds + (part?.start ?? 0) }

    /// The file's time as this class publishes it.
    private func itemTime(_ fileTime: Double) -> Double {
        guard let part else { return fileTime }
        return min(max(0, fileTime - part.start), part.length)
    }

    /// The file goes on after a part's end, so the stop (or loop) has to come from here.
    private func handlePartEndIfNeeded(fileTime: Double) {
        guard let part, fileTime >= part.end - Self.partEndSlack, !endedAtPartEnd, !didEnd,
              isPlaying, !isLoading, !isSeekRunning, !loopSeekInFlight else { return }
        if loopsAtEnd {
            loopToStart()
            return
        }
        endedAtPartEnd = true
        engine.pause()
        handleEnded()
    }
    /// Fires when a load never shows a frame.
    private var firstFrameWatchdog: Task<Void, Never>?
    private static let firstFrameWatchdogSeconds: UInt64 = 20
    /// Fires when the engine's `load` itself never returns (#22: an original whose open / probe
    /// hangs over HTTP, e.g. a fragmented MP4 read fragment by fragment). The first-frame
    /// watchdog is armed only once `load` has returned, so without this a hanging open never
    /// reached the ladder.
    /// Its deadline comes from `LoadHangWatchdogPolicy`: 25 s, 60 s for an original the head
    /// sniff found to be a regular MP4.
    private var loadHangWatchdog: Task<Void, Never>?
    #if os(tvOS)
    /// Watches an original for AV1 that plays its sound without a picture on the hardware decoder.
    private var hardwareAV1Watch: Task<Void, Never>?
    /// Watches an original above what the Apple TV decodes for a picture that falls behind.
    private var decoderOverloadWatch: Task<Void, Never>?
    #endif
    /// The task running the engine's `load` of the current rung. Cancelling it is AetherEngine's
    /// own way to end a load that is still in flight (Sodalite#173: the generation ends, a
    /// blocking open is aborted, the native host is kept), used before the watchdog moves on.
    private var engineLoadTask: Task<Void, Error>?
    /// Load generation a watchdog gave up on (the last rung hung or never showed a frame, #22 N1).
    /// Its error stays up unless that load still presents a frame.
    private var gaveUpGeneration: Int?
    /// Counts host loads, so a host load that waits for the container sniff can tell that a
    /// newer one took over meanwhile.
    private var hostLoadToken: Int = 0
    /// The task of the latest rung switch. `stop()` cancels it, so a switch that has not run yet
    /// starts no load after the stop (#22, review N9).
    private var fallbackSwitchTask: Task<Void, Never>?
    /// A host load is waiting for its head sniff (#22, review N7 / N9). The session still running
    /// is the outgoing one: its frames, errors and end are not the new item's.
    private var isAwaitingHostLoad = false
    /// Start position the current rung was loaded with (file time), handed on by a fallback
    /// that happens before any playhead exists.
    private var lastRequestedStart: Double?

    // MARK: - Lifecycle

    init() throws {
        engine = AetherEngine()
        engine.deactivatesAudioSessionOnStop = false
        #if os(iOS)
        engine.backgroundPlaybackEnabled = TabManager.shared.isPiPEnabled
        engineCategoryAbsorption = Task { await AudioSessionCoordinator.shared.absorbEngineCategoryDeclaration() }
        #endif
        bind()
    }

    deinit {
        // `stop()` is the contract; this only keeps a forgotten wrapper from pinning the session.
        AudioSessionCoordinator.shared.update(owner: ObjectIdentifier(self),
                                              audible: false,
                                              live: false,
                                              playing: false,
                                              grace: AudioSessionCoordinator.stopGrace)
        if lastIdleTimerClaim {
            let owner = ObjectIdentifier(self)
            Task { @MainActor in IdleTimerCoordinator.shared.setActive(false, for: owner) }
        }
    }

    private func bind() {
        // tvOS too: the engine tears the video pipeline down on every background there (no
        // grace window, PiP aside), and nothing rebuilt it on the way back — the surface stayed
        // black with the transport showing paused, and Play/Select hit a session with no host.
        #if os(iOS) || os(tvOS)
        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.pauseForBackgroundUnlessPictureInPicture() }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.resumeFromBackgroundIfNeeded() }
            .store(in: &cancellables)
        #endif
        #if os(macOS)
        // A Mac app keeps playing when hidden, so nothing above pauses there. Under the passcode
        // screen nothing plays (a PiP window aside); the video goes on once the code is in.
        SecurityManager.shared.$isAppLocked
            .dropFirst()
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] locked in self?.handleAppLockChange(locked: locked) }
            .store(in: &cancellables)
        #endif

        engine.clock.$currentTime
            .receive(on: RunLoop.main)
            .sink { [weak self] time in
                guard let self else { return }
                // Never publish NaN / inf: every progress bar and scrubber multiplies this into a
                // frame width, and a NaN geometry throws in Core Animation.
                let raw = time + self.sourceTimeOffset
                let adjusted = raw.isFinite ? self.itemTime(raw) : 0
                self.currentTime = adjusted
                let dur = self.duration
                self.onTime?(adjusted, dur)
                self.handleLoopIfNeeded(time: adjusted, duration: dur)
                if raw.isFinite { self.handlePartEndIfNeeded(fileTime: raw) }
            }
            .store(in: &cancellables)

        engine.clock.$bufferedPosition
            .receive(on: RunLoop.main)
            .sink { [weak self] position in self?.updateBufferedTime(enginePosition: position) }
            .store(in: &cancellables)

        engine.$duration
            .receive(on: RunLoop.main)
            .sink { [weak self] value in
                guard let self else { return }
                self.duration = self.itemDuration(fileDuration: value)
                self.updateBufferedTime(enginePosition: self.engine.clock.bufferedPosition)
            }
            .store(in: &cancellables)

        engine.$playbackPhase
            .receive(on: RunLoop.main)
            .sink { [weak self] phase in self?.handlePhase(phase) }
            .store(in: &cancellables)

        engine.$isBuffering
            .receive(on: RunLoop.main)
            .sink { [weak self] value in self?.isBuffering = value }
            .store(in: &cancellables)

        engine.$hasFirstFrameReadyForDisplay
            .receive(on: RunLoop.main)
            .sink { [weak self] ready in
                guard let self else { return }
                // A frame of the outgoing item while the next one waits for its sniff: the
                // poster and spinner stay up (#22, review N7).
                if ready && self.isAwaitingHostLoad { return }
                let wasReady = self.hasFirstFrame
                self.hasFirstFrame = ready
                if ready {
                    self.hasPresentedFrame = true
                    self.cancelFirstFrameWatchdog()
                    // The first-frame watchdog gave up on the last rung, and the picture came
                    // after all: the error was premature.
                    if self.gaveUpGeneration == self.loadGeneration {
                        self.gaveUpGeneration = nil
                        self.errorMessage = nil
                    }
                }
                if ready && !wasReady {
                    self.applyVolumeState()
                    self.onFirstFrame?()
                }
            }
            .store(in: &cancellables)

        engine.$audioTracks
            .receive(on: RunLoop.main)
            .sink { [weak self] tracks in self?.audioTracks = tracks }
            .store(in: &cancellables)

        engine.$activeAudioTrackIndex
            .receive(on: RunLoop.main)
            .sink { [weak self] index in self?.activeAudioTrackIndex = index }
            .store(in: &cancellables)

        engine.$subtitleTracks
            .receive(on: RunLoop.main)
            .sink { [weak self] tracks in
                guard let self else { return }
                self.subtitleTracks = tracks
                // Embedded tracks arrive with the probe, sidecars are registered afterwards —
                // both land here, which is the only reliable "tracks are known now" signal.
                self.autoSelectPreferredSubtitleIfNeeded()
            }
            .store(in: &cancellables)

        engine.$activeSubtitleTrackIndex
            .receive(on: RunLoop.main)
            .sink { [weak self] index in
                guard let self else { return }
                self.activeSubtitleTrackIndex = index
                if index == nil {
                    self.currentSubtitleText = nil
                    self.currentSubtitleImage = nil
                }
            }
            .store(in: &cancellables)

        engine.$isSubtitleActive
            .receive(on: RunLoop.main)
            .sink { [weak self] active in
                guard let self else { return }
                self.isSubtitleActive = active
                if !active {
                    self.currentSubtitleText = nil
                    self.currentSubtitleImage = nil
                }
            }
            .store(in: &cancellables)

        // `subtitleCues` is a rolling window of decoded cues, not the visible ones, and the cues
        // carry raw source PTS — so they are resolved against `clock.sourceTime`, never `currentTime`.
        engine.$subtitleCues
            .combineLatest(engine.clock.$sourceTime)
            .receive(on: RunLoop.main)
            .sink { [weak self] cues, sourceTime in
                guard let self else { return }
                guard self.isSubtitleActive, !cues.isEmpty else {
                    if self.currentSubtitleText != nil { self.currentSubtitleText = nil }
                    if self.currentSubtitleImage != nil { self.currentSubtitleImage = nil }
                    return
                }

                var text: String?
                var image: AetherSubtitleImageCue?
                for cue in cues where cue.startTime <= sourceTime && sourceTime < cue.endTime {
                    if case .image(let bitmap) = cue.body {
                        image = AetherSubtitleImageCue(image: bitmap.cgImage,
                                                       position: bitmap.position,
                                                       canvasSize: bitmap.canvasSize)
                    } else if let cueText = cue.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                              !cueText.isEmpty {
                        // Overlapping text cues stack; join instead of letting the last one win.
                        text = text.map { "\($0)\n\(cueText)" } ?? cueText
                    }
                }

                if self.currentSubtitleText != text { self.currentSubtitleText = text }
                if self.currentSubtitleImage != image { self.currentSubtitleImage = image }
            }
            .store(in: &cancellables)

        engine.$errorInfo
            .receive(on: RunLoop.main)
            .sink { [weak self] info in
                guard let self else { return }
                // The outgoing item's error while the next one sniffs is not shown.
                if let info, !self.isAwaitingHostLoad {
                    self.errorMessage = info.message
                    self.escalateToFallback(reason: "engine error: \(info.message)")
                }
            }
            .store(in: &cancellables)

        // A source whose audio no pipeline could deliver plays silently; that is exactly the
        // case a server transcode fixes, so it is a ladder trigger like a hard failure.
        engine.$audioDelivery
            .receive(on: RunLoop.main)
            .sink { [weak self] delivery in
                guard let self, delivery == .droppedNoPipeline else { return }
                self.escalateToFallback(reason: "audio dropped, no pipeline", isFailure: false)
            }
            .store(in: &cancellables)

        // AirPlay rides the same AVPlayer the native routes build, and the engine creates a new
        // one per session — so the flag is (re)asserted on every emission rather than once.
        #if os(iOS)
        engine.$currentAVPlayer
            .receive(on: RunLoop.main)
            .sink { player in player?.allowsExternalPlayback = true }
            .store(in: &cancellables)
        #endif

        // PiP is only meaningful where an AVPlayerLayer actually exists.
        engine.$videoRoute
            .combineLatest(engine.$currentAVPlayer)
            .receive(on: RunLoop.main)
            .sink { [weak self] route, player in
                guard let self else { return }
                let routeSupportsPiP = (route == .loopback || route == .remoteBypass)
                self.pipPlayerLayer = (routeSupportsPiP && player != nil) ? self.engine.nativePlayerLayer : nil
            }
            .store(in: &cancellables)

        // Frame analysis (AI Motion) needs a real `AVPlayerItem`; only the AVPlayer-backed
        // routes have one. Items are swapped in place across reloads, so this follows
        // `$currentAVPlayerItem` rather than `$currentAVPlayer`.
        engine.$videoRoute
            .combineLatest(engine.$currentAVPlayerItem)
            .receive(on: RunLoop.main)
            .sink { [weak self] route, item in
                guard let self else { return }
                let routeHasItem = (route == .loopback || route == .remoteBypass)
                let next = routeHasItem ? item : nil
                guard self.analysisPlayerItem !== next else { return }
                self.analysisPlayerItem = next
                self.onAnalysisItemChanged?(next)
            }
            .store(in: &cancellables)
    }

    private func itemDuration(fileDuration: Double) -> Double {
        guard fileDuration.isFinite, fileDuration > 0 else { return 0 }
        guard let part else { return fileDuration }
        return max(0, min(part.end, fileDuration) - part.start)
    }

    private func handlePhase(_ phase: PlaybackPhase) {
        if audioOutputRestart != nil, phase == .paused { return }
        let playing: Bool
        switch phase {
        case .playing: playing = true
        default: playing = false
        }
        if playing != isPlaying {
            isPlaying = playing
            onPlayingChanged?(playing)
        }
        defer { updateAudioSessionClaim() }
        // The outgoing session while a host load sniffs: its end, error or start does not touch
        // the new load's state (`isLoading`, error, pending seek) and does not end the new item
        // (#22, review N7 / N9).
        if isAwaitingHostLoad { return }

        switch phase {
        case .loading:
            isLoading = true
        case .playing, .paused:
            isLoading = false
            // The pause at a part's end is the end, not a pause.
            if endedAtPartEnd, phase == .paused { return }
            endedAtPartEnd = false
            didEnd = false
            applyVolumeState()
            applyRateState()
            flushPendingSeekIfNeeded()
        case .ended:
            isLoading = false
            handleEnded()
        case .error(let message):
            isLoading = false
            errorMessage = message
            escalateToFallback(reason: "playback error: \(message)")
        default:
            break
        }
    }

    private func handleEnded() {
        guard !didEnd else { return }
        if loopsAtEnd, currentURL != nil {
            // `.ended` is terminal: loop by reloading at zero. Reloads the rung that is
            // playing, so a fallback source keeps its options instead of restarting the ladder.
            Task { await self.reloadCurrentSource(startAt: nil, autoplay: true) }
            return
        }
        didEnd = true
        onReachedEnd?()
    }

    /// Near-end loop seek, so looping does not have to pass through the terminal `.ended` state.
    private func handleLoopIfNeeded(time: Double, duration: Double) {
        guard loopsAtEnd, duration > 0.5, !loopSeekInFlight else { return }
        // Before a part's seek has landed the playhead still counts from the file's start.
        guard duration - time < 0.25, part == nil || (isPlaying && !isLoading) else { return }
        loopToStart()
    }

    private func loopToStart() {
        loopSeekInFlight = true
        Task { [weak self] in
            guard let self else { return }
            if self.part != nil, self.activeSourceKind == .mp4Transcode {
                // Sequential origin: back to the part's start is a new request.
                await self.reloadCurrentSource(startAt: nil, autoplay: true)
            } else {
                await self.engine.seek(to: self.fileTime(0))
            }
            self.loopSeekInFlight = false
        }
    }

    // MARK: - Loading

    /// Loads a URL. Never throws: a failure lands in `errorMessage`.
    /// `customizeOptions` runs after the defaults are filled in, so a caller can tune the
    /// `LoadOptions` (buffer window, display-criteria suppression, …) without a new parameter
    /// per knob.
    func load(url: URL,
              startAt: Double?,
              autoplay: Bool,
              customizeOptions: ((inout LoadOptions) -> Void)? = nil) async {
        await loadItem(url: url, startAt: startAt, autoplay: autoplay,
                       customizeOptions: customizeOptions, preservesPresentedFrame: false)
    }

    /// Whether the running item can switch its stream: a scene with the server's transcodes, not
    /// a download, marker, clip or preview.
    var canSwitchStream: Bool {
        !fallbackSources.isEmpty && primarySourceURL?.isFileURL == false
    }

    /// The player menu's "Stream Source" (#28): plays the running item from another source or at
    /// another quality, from the same position and with the same play / pause state.
    func switchStream(to choice: PlaybackStreamChoice) {
        guard canSwitchStream, let url = primarySourceURL else { return }
        guard choice != streamChoice || errorMessage != nil || isAwaitingHostLoad else { return }
        let start: Double?
        let autoplay: Bool
        if isAwaitingHostLoad {
            start = pendingStartSeek.target ?? waitingLoadStart
            autoplay = waitingLoadAutoplay
        } else if didEnd {
            start = nil
            autoplay = false
        } else if hasFirstFrame {
            start = queuedSeekTarget ?? currentTime
            autoplay = isPlaying || isBuffering
        } else {
            start = pendingStartSeek.target ?? lastRequestedStart
            autoplay = lastAutoplayIntent
        }
        streamOverride = choice
        AppLog.debug("Aether stream switched to \(choice.rawValue)")
        // A fallback switch still running belongs to the source being replaced.
        fallbackSwitchGate.reset()
        let token = hostLoadToken
        let options = hostCustomizeOptions
        Task { [weak self] in
            // A stop or another item came first: this pick was for the one before.
            guard let self, self.hostLoadToken == token else { return }
            await self.loadItem(url: url,
                                startAt: (start ?? 0) > 0.25 ? start : nil,
                                autoplay: autoplay,
                                customizeOptions: options,
                                preservesPresentedFrame: true)
        }
    }

    private func loadItem(url: URL,
                          startAt: Double?,
                          autoplay: Bool,
                          customizeOptions: ((inout LoadOptions) -> Void)?,
                          preservesPresentedFrame: Bool) async {
        // A rung switch of the outgoing load starts nothing any more, and one whose load is
        // already running is superseded: the generation bump makes it return `.superseded`, so it
        // neither reports, moves on nor gives up, and it leaves `isLoading` alone (#22, review N9).
        fallbackSwitchTask?.cancel()
        fallbackSwitchTask = nil
        loadGeneration &+= 1
        // Another item: take the outgoing picture (and its error) down now, not after the head
        // sniff below, so the surfaces show the poster and spinner meanwhile (#22, review N7).
        // The same item again keeps its picture; `performLoad` decides that as before.
        if PendingLoadCheck.hostLoadClearsPicture(requested: url, primary: primarySourceURL) {
            hasFirstFrame = false
            hasPresentedFrame = false
            errorMessage = nil
            gaveUpGeneration = nil
        }
        // A host load always starts at the top of the ladder: it names the original.
        if url != primarySourceURL {
            resetSourceLadder()
            streamOverride = nil
        }
        primarySourceURL = url
        let (url, part) = ScenePart.split(url)
        requestedPart = part
        itemQuality = streamOverride?.quality ?? (prefersOriginalSource ? .original : PlaybackStreamQuality.stored())
        waitingLoadStart = startAt
        waitingLoadAutoplay = autoplay
        hostCustomizeOptions = customizeOptions
        hostLoadToken &+= 1
        let token = hostLoadToken
        // A seek parked for an earlier load is not this one's start.
        pendingStartSeek.clear()
        hostLoadWaiting = true
        // The load starts here, not in `performLoad`: the head sniff below can take up to 3 s
        // (#22, review N7). A newer host load sets it again, a stop clears it, and every path
        // past the guard ends in `performLoad`, which clears it for its generation.
        isLoading = true
        // Until the load below starts, the outgoing session's signals belong to the item being
        // replaced: no frame of it counts, and no error or end of it starts a switch or a reload.
        isAwaitingHostLoad = true

        // Settings › Playback › Source, and a fragmented MP4 in "Automatic", start on Stash's
        // HLS transcode instead (#22). Only where the host gave a ladder: local downloads,
        // markers, clips and previews always play the original.
        let rung = await startRung(forOriginal: url)
        // A newer host load or a stop took over meanwhile; `isLoading` is theirs now.
        guard PendingLoadCheck.hostLoadMayStart(token: token, currentToken: hostLoadToken) else { return }
        isAwaitingHostLoad = false
        // From here the load names its own source; a seek that came in meanwhile is its start.
        hostLoadWaiting = false
        if rung >= 0, rung < fallbackSources.count {
            let source = ladderSources[rung]
            AppLog.debug("Aether starts on \(Self.sourceKind(for: source).rawValue) (\(streamOverride == nil ? "settings" : "picked"), quality \(itemQuality.rawValue))")
            await performLoad(url: source,
                              startAt: startAt,
                              autoplay: autoplay,
                              kind: Self.sourceKind(for: source),
                              rung: rung,
                              preservesPresentedFrame: preservesPresentedFrame)
            return
        }
        await performLoad(url: url,
                          startAt: startAt,
                          autoplay: autoplay,
                          kind: .original,
                          rung: -1,
                          preservesPresentedFrame: preservesPresentedFrame)
    }

    /// Reloads the rung that is playing (loop, ended-seek), keeping its `LoadOptions` and its
    /// place on the ladder.
    private func reloadCurrentSource(startAt: Double?, autoplay: Bool) async {
        // The host load waiting for its sniff replaces this source anyway.
        guard !isAwaitingHostLoad else { return }
        guard let url = activeSourceBaseURL ?? currentURL else { return }
        await performLoad(url: url,
                          startAt: startAt,
                          autoplay: autoplay,
                          kind: activeSourceKind,
                          rung: fallbackRung,
                          preservesPresentedFrame: false)
    }

    private func updateBufferedTime(enginePosition: Double) {
        let total = duration
        var value = 0.0
        if enginePosition.isFinite, enginePosition > 0, total > 0, currentURL?.isFileURL == false {
            let end = enginePosition + sourceTimeOffset - (part?.start ?? 0)
            let step = max(0.25, total / 200)
            value = end >= total - step ? total : max(0, (end / step).rounded(.down) * step)
        }
        guard value != bufferedTime else { return }
        bufferedTime = value
        onBufferedTime?(value)
    }

    private static let fastStartSegmentDuration: Double = 1

    /// Fetches the opening of a remote original into memory, so that the next `load` of the same
    /// URL and start starts from it. Opens no player. Does nothing for a source that would start
    /// on the server's transcode. URL, headers and segment length must match `performLoad`,
    /// otherwise the engine does not use the bytes.
    static func prewarm(url: URL, startAt: Double?, fallbackSources: [URL]) async {
        let (url, part) = ScenePart.split(url)
        let startAt = part.map { $0.start + (startAt ?? 0) } ?? startAt
        guard !url.isFileURL else { return }
        if !fallbackSources.isEmpty {
            let mode = PlaybackSourceMode.stored()
            let quality = PlaybackStreamQuality.stored()
            var layout: MP4ContainerLayout?
            if PlaybackSourcePlan.needsContainerSniff(mode: mode, quality: quality) {
                // Cached, so the load does not wait for it again.
                layout = await SourceContainerSniffer.layout(of: url)
            }
            guard PlaybackSourcePlan.startRung(mode: mode, quality: quality, layout: layout,
                                               fallbackSources: fallbackSources) < 0 else { return }
        }
        let loadURL = signedURL(url) ?? url
        guard !Task.isCancelled, !AetherEngine.isPrewarmed(url: loadURL) else { return }
        let report = await AetherEngine.prewarm(
            url: loadURL,
            httpHeaders: ServerConfigManager.shared.activeConfig?.requestHeaders(for: url) ?? [:],
            startPosition: startAt,
            vodSegmentDuration: fastStartSegmentDuration
        )
        AppLog.debug("Feeds preload: \(report.retainedBytes / 1024) KB, \(report.startPositionBytes / 1024) KB at the start position\(report.declined.map { ", declined: \($0)" } ?? "")")
    }

    /// Seconds loaded ahead of the playhead; infinite when the rest of the file is there.
    var secondsBufferedAhead: Double {
        if currentURL?.isFileURL == true { return .infinity }
        if duration > 0, bufferedTime >= duration { return .infinity }
        return max(0, bufferedTime - currentTime)
    }

    /// Lets a remote original start and seek on less data. Server transcodes keep the engine's
    /// defaults: their segments and pace are the server's.
    private static func applyFastStart(to options: inout LoadOptions) {
        // Play once enough is loaded instead of waiting for AVPlayer's cautious estimate.
        options.vodStartsPromptly = true
        // The first segment is complete sooner; the engine keeps its ~40 s read-ahead.
        options.vodSegmentDuration = fastStartSegmentDuration
        // Fewer bytes before the first picture on a resumed start.
        options.boundsResumedHeadFetch = true
        options.sourceTailPrefetchBytes = 512 * 1024
    }

    /// The single load path. `kind` decides the `LoadOptions` the rung needs; the host's
    /// `customizeOptions` still runs last, so it can override anything set here.
    /// Returns how the load ended, which a rung switch needs to decide between reporting its rung
    /// and moving on (#22, review N3).
    @discardableResult
    private func performLoad(url: URL,
                             startAt: Double?,
                             autoplay: Bool,
                             kind: SourceKind,
                             rung: Int,
                             preservesPresentedFrame: Bool) async -> RungLoadOutcome {
        loadGeneration &+= 1
        let generation = loadGeneration
        gaveUpGeneration = nil

        // No session work here: loading (and muted playback) must not interrupt other audio.
        // The claim follows `isPlaying` + mute (`updateAudioSessionClaim`).

        cancelFirstFrameWatchdog()

        // A seek that came in before this load reached the engine (a marker tapped during the
        // head sniff, or before a rung switch ran) is where it starts; used once.
        let startAt = pendingStartSeek.takeStart(requested: startAt)
        part = requestedPart
        endedAtPartEnd = false
        // Where that is in the file: a part without a start of its own begins at the part.
        let fileStart = part.map { $0.start + max(0, startAt ?? 0) } ?? startAt

        // The sequential transcode has no byte seeking: a shifted start is a different URL,
        // and its clock is zero-based, so the offset is carried here.
        var requestURL = url
        var startPosition = fileStart
        if kind == .mp4Transcode, let target = fileStart, target > 0.25 {
            requestURL = PlaybackSourcePlan.appendingStartQuery(seconds: target, to: url)
            startPosition = nil
            sourceTimeOffset = target
        } else {
            sourceTimeOffset = 0
        }

        if preservesPresentedFrame {
            // Switching rung under a picture that is already up: keep it until the new session
            // replaces it, instead of flashing the poster.
            if hasPresentedFrame { engine.prepareForItemReplacement() }
        } else if currentURL != requestURL {
            shutdownScrubExtractor()
            hasPresentedFrame = false
        } else if hasPresentedFrame {
            // Same item again: keep the outgoing picture up until the new session replaces it.
            engine.prepareForItemReplacement()
        }
        currentURL = requestURL
        activeSourceBaseURL = url
        fallbackRung = rung
        lastAutoplayIntent = autoplay
        lastRequestedStart = startAt
        if activeSourceKind != kind {
            activeSourceKind = kind
            isUsingTranscodeFallback = kind.isTranscode
        }
        let choice = PlaybackStreamChoice.of(isTranscode: kind.isTranscode, quality: itemQuality)
        if streamChoice != choice { streamChoice = choice }
        didEnd = false
        hasFirstFrame = false
        errorMessage = nil
        currentSubtitleText = nil
        currentSubtitleImage = nil
        queuedSeekTarget = nil
        loopSeekInFlight = false
        updateBufferedTime(enginePosition: 0)
        isLoading = true

        var options = LoadOptions()
        options.autoplay = autoplay
        // Settings › Playback › Dolby Vision off: present the HDR10 / HLG base layer instead.
        // A genuine Profile 5 has no base layer; the engine keeps its Dolby Vision route then.
        options.dolbyVisionHandling = TabManager.shared.playerDolbyVisionEnabled ? .automatic : .baseLayerOnly
        if requestURL.isFileURL == false {
            for (name, value) in ServerConfigManager.shared.activeConfig?.requestHeaders(for: requestURL) ?? [:] {
                options.httpHeaders[name] = value
            }
        }
        switch kind {
        case .original:
            if !requestURL.isFileURL { Self.applyFastStart(to: &options) }
        case .hlsTranscode:
            // Hand the playlist to AVPlayer directly (route `.remoteBypass`): VOD honours the
            // resume anchor there, and PiP / AirPlay / seeking keep working.
            options.nativeRemoteHLS = true
        case .mp4Transcode:
            // Stash streams the progressive transcode forward-only; the tail read is gone with
            // it, so the duration has to be declared or the load fails with `zeroDuration`.
            options.sequentialOrigin = true
            // For a part that is as far as the file has to reach; the scene's own length counts
            // from the part's start.
            options.declaredDurationSeconds = part?.end ?? fallbackDeclaredDuration
        }
        hostCustomizeOptions?(&options)
        // A host that caps the read-ahead by segment count (previews) counts default segments.
        if options.forwardBufferSegments != nil { options.vodSegmentDuration = nil }

        if let absorption = engineCategoryAbsorption {
            await absorption.value
            engineCategoryAbsorption = nil
            guard generation == loadGeneration else { return .superseded }
        }

        armLoadHangWatchdog(generation: generation, url: requestURL, kind: kind)
        defer { if generation == loadGeneration { cancelLoadHangWatchdog() } }
        let engine = self.engine
        let loadURL = signedURL(requestURL) ?? requestURL
        let loadStart = startPosition
        let loadOptions = options
        // Its own task, so the watchdog can end exactly this load; a cancelled caller still
        // cancels it, as when the engine's `load` was awaited directly.
        let engineLoad = Task { @MainActor in
            _ = try await engine.load(url: loadURL, startPosition: loadStart, options: loadOptions)
        }
        engineLoadTask = engineLoad
        defer { if engineLoadTask == engineLoad { engineLoadTask = nil } }
        var outcome: RungLoadOutcome
        do {
            try await withTaskCancellationHandler {
                try await engineLoad.value
            } onCancel: {
                engineLoad.cancel()
            }
            guard generation == loadGeneration else { return .superseded }
            cancelLoadHangWatchdog()
            applyRateState()
            applyVolumeState()
            armFirstFrameWatchdog(generation: generation, url: requestURL)
            #if os(tvOS)
            decoderOverloadWatch?.cancel()
            if kind == .original {
                watchHardwareAV1(generation: generation)
                watchDecoderOverload(generation: generation)
            }
            #endif
            // The engine may have reported the failure while `load` was still running; its
            // trigger then met the gate of the switch that started this load (#22, N3).
            // `errorInfo` is cleared whenever the engine leaves its error state, so it is this
            // load's own.
            outcome = engine.errorInfo != nil ? .failed : .loaded
            if case .error = engine.playbackPhase { outcome = .failed }
        } catch is CancellationError {
            // A newer load superseded this one, or the load-hang watchdog gave up on it.
            guard generation == loadGeneration else { return .superseded }
            outcome = gaveUpGeneration == generation ? .failed : .superseded
        } catch {
            guard generation == loadGeneration else { return .superseded }
            if gaveUpGeneration != generation {
                // A load the watchdog gave up on keeps the watchdog's message.
                errorMessage = error.localizedDescription
                AppLog.error("AetherSceneEngine load failed: \(error.localizedDescription)")
                escalateToFallback(reason: "load threw: \(error.localizedDescription)")
            }
            outcome = .failed
        }
        if generation == loadGeneration { isLoading = false }
        return outcome
    }

    // MARK: - Transcode fallback ladder

    /// Moves to the next rung, once per rung and only while the current source is the one that
    /// failed. Remembers the playhead and the transport intent.
    /// `supersedingHang`: the trigger is the load-hang watchdog of the current load; when a switch
    /// started that load, the switch itself hangs and must not block the next rung.
    /// `isFailure`: the trigger says the source cannot play (error, throw); false for a source that
    /// plays without its audio, which on the last rung keeps playing silently.
    private func escalateToFallback(reason: String, supersedingHang: Bool = false, isFailure: Bool = true) {
        // A trigger of the outgoing session while a host load sniffs: that load replaces it, so
        // no switch (and no give-up) of the old ladder starts (#22, review N9).
        guard !isAwaitingHostLoad else { return }
        guard !fallbackSwitchGate.isInFlight || supersedingHang else { return }
        let next = fallbackRung + 1
        guard next < fallbackSources.count else {
            // The last rung failed after its load came back and before any picture (#22, N11):
            // no picture is coming, so say so now instead of when the first-frame watchdog runs out.
            if isFailure,
               LadderWatchdogPolicy.failureGivesUp(isFileURL: currentURL?.isFileURL ?? false,
                                                   rung: fallbackRung,
                                                   rungCount: fallbackSources.count,
                                                   hasFirstFrame: hasFirstFrame) {
                giveUpOnLastRung(generation: loadGeneration, reason: reason, cancelsLoad: false)
            }
            return
        }
        guard let switchID = fallbackSwitchGate.begin(supersedingHang: supersedingHang) else { return }
        let url = ladderSources[next]
        let kind = Self.sourceKind(for: url)
        // A source that never played has no playhead yet: keep the start it was asked for
        // (the resume point), instead of restarting the transcode at zero.
        let position = currentTime > 0.25 ? currentTime : (lastRequestedStart ?? 0)
        let autoplay = lastAutoplayIntent
        // The load the switch replaces. Any load started before the task runs makes it stale.
        let generation = loadGeneration

        cancelFirstFrameWatchdog()
        cancelLoadHangWatchdog()
        AppLog.error("Aether fallback → \(kind.rawValue): \(reason)")

        fallbackSwitchTask = Task { [weak self] in
            guard let self else { return }
            // A stop, a host load or another load came in between creating this task and running
            // it: start nothing and only hand the gate back if it is still this switch's (#22, N9).
            guard PendingLoadCheck.switchMayStart(switchID: switchID,
                                                  inFlight: self.fallbackSwitchGate.inFlight,
                                                  generation: generation,
                                                  currentGeneration: self.loadGeneration,
                                                  isCancelled: Task.isCancelled) else {
                _ = self.fallbackSwitchGate.complete(switchID, outcome: .superseded)
                return
            }
            let outcome = await self.performLoad(url: url,
                                                 startAt: position > 0.25 ? position : nil,
                                                 autoplay: autoplay,
                                                 kind: kind,
                                                 rung: next,
                                                 preservesPresentedFrame: true)
            // A switch the watchdog superseded (or a new host load / stop reset, or another load
            // that overtook it) returns here late: it neither reopens the gate under the newer
            // switch nor reports its rung. A switch whose own load failed reports nothing and
            // moves on: the failure's triggers all met this switch's closed gate (#22, N3).
            // The last rung reports no badge; its failure gives up at once, and a load that came
            // back healthy is left to the first-frame watchdog, since AetherEngine's `load` returns
            // before the picture is up (#22, N11).
            let isLastRung = next == self.fallbackSources.count - 1
            switch self.fallbackSwitchGate.complete(switchID, outcome: outcome, isLastRung: isLastRung) {
            case .reportRung:
                self.onTranscodeFallback?(kind)
            case .moveOn:
                self.escalateToFallback(reason: "\(kind.rawValue) rung failed")
            case .giveUp:
                self.giveUpOnLastRung(generation: self.loadGeneration,
                                      reason: "\(kind.rawValue) rung failed",
                                      cancelsLoad: false)
            case .keepWatching, .none:
                break
            }
        }
    }

    /// The last rung hung in its load or never showed a frame (#22, N1): there is nothing left to
    /// switch to, so end the load the AetherEngine way and say so, instead of waiting forever.
    private func giveUpOnLastRung(generation: Int, reason: String, cancelsLoad: Bool) {
        guard generation == loadGeneration else { return }
        // Several triggers of one failure (engine error, playback error) arrive one after the
        // other, and each sets the engine's own message first: keep the give-up's text.
        if gaveUpGeneration == generation {
            errorMessage = tr("error_play_this_scene")
            return
        }
        AppLog.error("Aether gives up on the last source: \(reason)")
        gaveUpGeneration = generation
        cancelLoadHangWatchdog()
        cancelFirstFrameWatchdog()
        if cancelsLoad { engineLoadTask?.cancel() }
        errorMessage = tr("error_play_this_scene")
        isLoading = false
    }

    private func resetSourceLadder() {
        cancelFirstFrameWatchdog()
        cancelLoadHangWatchdog()
        fallbackRung = -1
        fallbackSwitchGate.reset()
        sourceTimeOffset = 0
        activeSourceBaseURL = nil
        if activeSourceKind != .original {
            activeSourceKind = .original
            isUsingTranscodeFallback = false
        }
        if streamChoice != .original { streamChoice = .original }
    }

    /// A load that reached the engine but never shows a picture is the silent failure mode the
    /// ladder exists for. Local files are excluded: nothing to fall back to.
    /// On the last rung it gives up with an error instead (#22, N1).
    private func armFirstFrameWatchdog(generation: Int, url: URL) {
        cancelFirstFrameWatchdog()
        let expiry = LadderWatchdogPolicy.expiry(isFileURL: url.isFileURL,
                                                 rung: fallbackRung,
                                                 rungCount: fallbackSources.count)
        guard expiry != .notArmed else { return }
        switch engine.playbackPhase {
        case .ended, .error:
            return
        default:
            break
        }
        firstFrameWatchdog = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.firstFrameWatchdogSeconds * 1_000_000_000)
            guard !Task.isCancelled, let self else { return }
            guard generation == self.loadGeneration, !self.hasFirstFrame else { return }
            let reason = "no first frame within \(Self.firstFrameWatchdogSeconds)s"
            if expiry == .giveUp {
                // The load is back and the engine may still bring the picture; it is not
                // cancelled, and a late frame clears the error again.
                self.giveUpOnLastRung(generation: generation, reason: reason, cancelsLoad: false)
            } else {
                self.escalateToFallback(reason: reason)
            }
        }
    }

    #if os(tvOS)
    /// The Apple TV 4K (4th generation) was reported to play hardware AV1 as sound over a black
    /// picture, without any error (AE#1144). When that happens, AV1 goes back to the software
    /// decoder until the next app start and the same source is loaded again where it began. This
    /// comes well before the first-frame watchdog, which would ask the server to convert.
    private func watchHardwareAV1(generation: Int) {
        // First the switch: the reload below runs inside the old watch and must not cancel itself.
        guard AetherEngine.usesHardwareAV1OnTVOS else { return }
        hardwareAV1Watch?.cancel()
        hardwareAV1Watch = Task { [weak self] in
            var last: Double?
            var played = 0.0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled, let self,
                      generation == self.loadGeneration, !self.hasFirstFrame, !self.isAwaitingHostLoad,
                      HardwareAV1Policy.isHardwareAV1(decoder: self.engine.activeVideoDecoder)
                else { return }
                let now = self.currentTime
                played = HardwareAV1Policy.played(played, from: last, to: now)
                last = now
                guard HardwareAV1Policy.givesUp(played: played) else { continue }
                guard !self.fallbackSwitchGate.isInFlight, let url = self.activeSourceBaseURL else { return }

                AppLog.error("Hardware AV1 plays without a picture, back to the software decoder")
                AetherEngine.usesHardwareAV1OnTVOS = false
                let start = max(0, now - played)
                _ = await self.performLoad(url: url,
                                           startAt: start > 0.25 ? start : nil,
                                           // A preloaded item was loaded paused and plays by now.
                                           autoplay: self.isPlaying,
                                           kind: .original,
                                           rung: self.fallbackRung,
                                           preservesPresentedFrame: false)
                return
            }
        }
    }

    /// 8K at 60 frames is more than Apple lists for any Apple TV: the picture then runs at about
    /// half the frames, without an error the ladder could react to. After `secondsBehind` of that
    /// the scene goes on as the server's 1080p, as if picked under "Stream Source", provided the
    /// server converts fast enough. Picking the original there again keeps it.
    private func watchDecoderOverload(generation: Int) {
        guard canSwitchStream,
              DecoderOverloadPolicy.mayLeaveOriginal(mode: PlaybackSourceMode.stored(),
                                                     isPicked: streamOverride != nil),
              DecoderOverloadPolicy.exceedsListed(width: Int(engine.sourceVideoWidth),
                                                  height: Int(engine.sourceVideoHeight),
                                                  fps: engine.sourceVideoFrameRate)
        else { return }
        decoderOverloadWatch = Task { [weak self] in
            var behind = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self, generation == self.loadGeneration else { return }
                // Paused, stalled, slowed down or sped up says nothing about the decoder.
                guard self.hasFirstFrame, let player = self.engine.currentAVPlayer,
                      player.timeControlStatus == .playing, player.rate == 1,
                      let item = player.currentItem else {
                    behind = 0
                    continue
                }
                let shown = await Self.shownFrameRate(of: item)
                guard !Task.isCancelled, generation == self.loadGeneration else { return }
                let file = self.engine.sourceVideoFrameRate
                let isBehind = DecoderOverloadPolicy.isBehind(
                    shown: shown, file: file, buffer: self.engine.liveTelemetry?.forwardBufferSeconds)
                behind = isBehind ? behind + 1 : 0
                guard behind >= DecoderOverloadPolicy.secondsBehind else { continue }
                let serverKeepsUp = await self.serverConverts1080pInTime(from: self.fileTime(self.currentTime))
                guard !Task.isCancelled, generation == self.loadGeneration else { return }
                guard serverKeepsUp else {
                    AppLog.error("The decoder is behind, but the server's 1080p is too slow: staying on the original")
                    return
                }
                AppLog.error("The decoder shows \(shown ?? 0) of \(file ?? 0) fps, on to the server's 1080p")
                self.switchStream(to: .p1080)
                return
            }
        }
    }

    /// Loads a few 1080p segments while the original plays on. Asked once per load, one request
    /// after the other: a server at its limit must not get more work from this.
    private func serverConverts1080pInTime(from position: Double) async -> Bool {
        guard let hls = fallbackSources.first(where: PlaybackSourcePlan.isHLS) else { return false }
        let playlistURL = PlaybackSourcePlan.applying(quality: .p1080, to: hls)
        let config = ServerConfigManager.shared.activeConfig
        func load(_ url: URL) async throws -> Data {
            let signed = signedURL(url) ?? url
            var request = URLRequest(url: signed)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            for (name, value) in config?.requestHeaders(for: signed) ?? [:] {
                request.setValue(value, forHTTPHeaderField: name)
            }
            let (data, response) = try await StashNetworking.session.data(for: request)
            guard ContainerSniffRequest.accepts(status: (response as? HTTPURLResponse)?.statusCode) else {
                throw URLError(.badServerResponse)
            }
            return data
        }
        let check = Task { () -> Bool in
            do {
                let playlist = String(decoding: try await load(playlistURL), as: UTF8.self)
                let segments = TranscodeSpeedCheck.segments(playlist: playlist, base: playlistURL, from: position)
                guard let first = segments.first else { return false }
                _ = try await load(first.url)
                let started = ContinuousClock.now
                for segment in segments.dropFirst() { _ = try await load(segment.url) }
                let took = started.duration(to: .now) / .seconds(1)
                return TranscodeSpeedCheck.keepsUp(
                    videoSeconds: segments.dropFirst().reduce(0) { $0 + $1.seconds }, took: took)
            } catch {
                return false
            }
        }
        let deadline = Task {
            try? await Task.sleep(nanoseconds: UInt64(TranscodeSpeedCheck.limitSeconds * 1_000_000_000))
            check.cancel()
        }
        defer { deadline.cancel() }
        return await withTaskCancellationHandler { await check.value } onCancel: { check.cancel() }
    }

    private nonisolated static let frameRateQueue = DispatchQueue(label: "stashy.shown-frame-rate", qos: .utility)

    /// The frames per second AVPlayer really shows, nil while it cannot say. The getter can wait
    /// seconds for the system while an item comes up, so it never runs on the main thread. Reading
    /// from any thread is documented since tvOS 16; the SDK has not marked the item Sendable.
    nonisolated static func shownFrameRate(of item: AVPlayerItem) async -> Double? {
        struct Box: @unchecked Sendable { let item: AVPlayerItem }
        let box = Box(item: item)
        return await withCheckedContinuation { continuation in
            frameRateQueue.async {
                let rate = box.item.tracks.lazy.map(\.currentVideoFrameRate).first { $0 > 0 }
                continuation.resume(returning: rate.map(Double.init))
            }
        }
    }
    #endif

    private func cancelFirstFrameWatchdog() {
        firstFrameWatchdog?.cancel()
        firstFrameWatchdog = nil
    }

    /// Armed before the engine's `load` and cancelled when it returns: a load that hangs in its
    /// open / probe never reports an error and never arms the first-frame watchdog (#22).
    /// The deadline depends on what the head sniff knows about an original
    /// (`LoadHangWatchdogPolicy`): a regular MP4 may open slowly over WAN, a fragmented one is
    /// the case that hangs.
    /// On the last rung it ends the hanging load and shows an error instead (#22, N1).
    private func armLoadHangWatchdog(generation: Int, url: URL, kind: SourceKind) {
        cancelLoadHangWatchdog()
        let expiry = LadderWatchdogPolicy.expiry(isFileURL: url.isFileURL,
                                                 rung: fallbackRung,
                                                 rungCount: fallbackSources.count)
        guard expiry != .notArmed else { return }
        let isOriginal = kind == .original
        let seconds = LoadHangWatchdogPolicy.seconds(
            isOriginal: isOriginal,
            layout: isOriginal ? SourceContainerSniffer.cachedLayout(of: url) : nil
        )
        loadHangWatchdog = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            guard generation == self.loadGeneration, !self.hasFirstFrame else { return }
            let reason = "load did not return within \(Int(seconds))s"
            if expiry == .giveUp {
                // Nothing left to switch to: end the hanging load and show the error. The
                // switch that started it (if any) then reports nothing.
                self.giveUpOnLastRung(generation: generation, reason: reason, cancelsLoad: true)
                return
            }
            // End the hanging load first (AetherEngine's cancel path), so the next rung does not
            // start beside it; then move on even if a switch started this load.
            self.engineLoadTask?.cancel()
            self.escalateToFallback(reason: reason, supersedingHang: true)
        }
    }

    private func cancelLoadHangWatchdog() {
        loadHangWatchdog?.cancel()
        loadHangWatchdog = nil
    }

    /// The ladder rung a fallback URL stands for.
    private static func sourceKind(for url: URL) -> SourceKind {
        PlaybackSourcePlan.isHLS(url) ? .hlsTranscode : .mp4Transcode
    }

    /// The rung a host load starts on (the player menu's pick, else Settings › Playback): -1 is
    /// the original.
    /// "Automatic" reads the head of the original first, and only a fragmented MP4 starts on
    /// HLS; a failed or inconclusive read keeps the original.
    private func startRung(forOriginal url: URL) async -> Int {
        guard !fallbackSources.isEmpty, !url.isFileURL else { return -1 }
        let mode = streamOverride?.mode ?? (prefersOriginalSource ? .automatic : PlaybackSourceMode.stored())
        var layout: MP4ContainerLayout?
        if PlaybackSourcePlan.needsContainerSniff(mode: mode, quality: itemQuality) {
            layout = await SourceContainerSniffer.layout(of: url)
        }
        return PlaybackSourcePlan.startRung(mode: mode, quality: itemQuality, layout: layout, fallbackSources: ladderSources)
    }

    // MARK: - Transport

    func play() {
        // At a part's end: again from its start, like a video that ended.
        if endedAtPartEnd {
            let token = hostLoadToken
            Task { [weak self] in
                // The next item may have taken over; its start is not ours to change.
                guard let self, self.hostLoadToken == token, !self.isAwaitingHostLoad else { return }
                await self.seek(to: 0)
            }
            return
        }
        // A session the engine tore down while backgrounded (#127) has no transport left;
        // `engine.play()` would flip the state and play nothing. Rebuild it first.
        if isSessionTornDown {
            Task { [weak self] in
                guard let self else { return }
                await self.rebuildTornDownSession()
                self.engine.play()
            }
            return
        }
        engine.play()
    }

    /// True when a loaded session lost its pipeline (background teardown) and only a reload can
    /// bring it back: the route drops to `.none` on teardown while `currentURL` still names the item.
    /// `needsForegroundVideoRestore` is the engine's own word for the same state (it may keep the
    /// native host, and with it the route, while the video item is gone).
    private var isSessionTornDown: Bool {
        guard currentURL != nil, !didEnd, !isLoading else { return false }
        return isSessionLost
    }

    private var isSessionLost: Bool {
        engine.needsForegroundVideoRestore || engine.videoRoute == .none
    }

    /// `reloadAtCurrentPosition` replays the mount's autoplay flag on a torn-down session, so a
    /// caller that wants to come back paused pauses right after.
    private func rebuildTornDownSession() async {
        let generation = loadGeneration
        isLoading = true
        defer { if generation == loadGeneration { isLoading = false } }
        do {
            try await engine.reloadAtCurrentPosition()
        } catch is CancellationError {
        } catch {
            AppLog.error("AetherSceneEngine background rebuild failed: \(error.localizedDescription)")
            errorMessage = error.localizedDescription
        }
    }

    /// Playing when the app went to the background — it plays on when the app comes back.
    private var resumesAfterBackground = false

    #if os(iOS)
    private var unlockResume: AnyCancellable?

    /// Plays once the passcode screen is gone; a pause or stop meanwhile cancels it.
    private func resumeAfterUnlock() {
        unlockResume = SecurityManager.shared.$isAppLocked
            .dropFirst()
            .filter { !$0 }
            .first()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.unlockResume = nil
                self.play()
            }
    }
    #endif

    #if os(macOS)
    private var resumesAfterLock = false

    private func handleAppLockChange(locked: Bool) {
        if locked {
            guard isPlaying, !engine.pictureInPictureActive else { return }
            pause()
            resumesAfterLock = true
        } else if resumesAfterLock {
            resumesAfterLock = false
            play()
        }
    }
    #endif

    /// Going to the background without a live Picture-in-Picture window pauses. The engine would
    /// otherwise keep playing audio in the background (background playback follows the PiP
    /// setting). Whether it was playing is remembered for the return.
    private func pauseForBackgroundUnlessPictureInPicture() {
        guard !engine.pictureInPictureActive else { return }
        resumesAfterBackground = isPlaying
        cancelAudioOutputRestart()
        engine.pause()
    }

    /// Back from the background: a video that was playing plays on at its spot. A session the
    /// engine tore down meanwhile is rebuilt first; a paused one stays paused.
    private func resumeFromBackgroundIfNeeded() {
        #if os(iOS)
        // Back under the passcode screen: nothing plays before the code is in. The video picks
        // up where it was once the app is unlocked.
        if SecurityManager.shared.isAppLocked {
            if resumesAfterBackground { resumeAfterUnlock() }
            resumesAfterBackground = false
            if isSessionTornDown {
                Task { [weak self] in
                    guard let self else { return }
                    await self.rebuildTornDownSession()
                    self.engine.pause()
                }
            }
            return
        }
        #endif
        let shouldPlay = resumesAfterBackground
        resumesAfterBackground = false
        if isSessionTornDown {
            Task { [weak self] in
                guard let self else { return }
                await self.rebuildTornDownSession()
                if shouldPlay { self.engine.play() } else { self.engine.pause() }
            }
            return
        }
        if shouldPlay { engine.play() }
    }

    func pause() {
        #if os(iOS)
        unlockResume = nil
        #endif
        cancelAudioOutputRestart()
        // Already paused: nothing to do, and a repeat is not free — on the software route every
        // pause re-sets the synchronizer rate, a synchronous main-thread call into CoreAudio.
        // Feeds pauses every mounted row on each swipe, so the repeats add up. That path is
        // exactly where the main thread got stuck behind a wedged audio device (AudioQueue
        // SetProperty waiting on the mix engine's device lock).
        if engine.state == .paused { return }
        engine.pause()
    }

    func togglePlayPause() {
        // Mid-restart the engine reads paused while the user sees it playing: this tap means pause.
        if audioOutputRestart != nil {
            pause()
            return
        }
        // A torn-down session (background teardown) has no transport for the engine's toggle
        // to act on; `play()` rebuilds it first.
        if isSessionTornDown || endedAtPartEnd {
            play()
            return
        }
        engine.togglePlayPause()
    }

    /// Seeks. Calls are coalesced: one runs at a time and only the newest waiting target
    /// follows it. tvOS fired one seek per remote click, and overlapping seeks (or transcode
    /// reloads) left the player glitching with the remote no longer getting through.
    func seek(to seconds: Double) async {
        queuedSeekTarget = min(max(0, seconds), part?.length ?? .infinity)
        // Shown at once; the running seek picks the newest target up when it finishes.
        currentTime = queuedSeekTarget ?? currentTime
        guard !isSeekRunning else { return }
        isSeekRunning = true
        defer { isSeekRunning = false }
        while let target = queuedSeekTarget {
            queuedSeekTarget = nil
            await performSeek(to: target)
        }
    }

    /// `.ended` is terminal on the engine, so that case reloads instead.
    private func performSeek(to target: Double) async {
        if endedAtPartEnd, activeSourceKind != .mp4Transcode, !isSessionLost, !isAwaitingHostLoad, !isLoading {
            // The session is still there, only paused at the part's end: no reload needed.
            await engine.seek(to: fileTime(target), exact: seeksExactly)
            endedAtPartEnd = false
            didEnd = false
            engine.play()
            return
        }
        switch PendingStartSeek.route(hostLoadWaiting: hostLoadWaiting,
                                      didEnd: didEnd,
                                      isSequentialTranscode: activeSourceKind == .mp4Transcode,
                                      isLoading: isLoading) {
        case .holdForLoad:
            // Not loaded yet (marker tapped before the scene played): the newest target becomes
            // the start of the waiting load, or runs once the engine is ready.
            pendingStartSeek.record(target)
        case .reloadAfterEnd:
            await reloadCurrentSource(startAt: target, autoplay: true)
        case .reloadTranscode:
            // The progressive transcode comes off a sequential origin: there is no byte seeking,
            // so a seek is a reload of `stream.mp4?start=<seconds>`.
            let wantsPlay = isPlaying || lastAutoplayIntent
            await reloadCurrentSource(startAt: target, autoplay: wantsPlay)
        case .engineSeek:
            currentTime = target
            await engine.seek(to: fileTime(target), exact: seeksExactly)
        }
    }

    /// The engine is ready: run the seek that waited for it, once. Through `seek(to:)`, so it
    /// queues behind a running seek and a transcode rung reloads instead of byte-seeking.
    private func flushPendingSeekIfNeeded() {
        guard let target = pendingStartSeek.takeForReady() else { return }
        Task { [weak self] in
            guard let self else { return }
            await self.seek(to: target)
        }
    }

    // MARK: - Scrub stills

    /// A still's time in the running source. A part on the sequential transcode counts from where
    /// that stream was started.
    private func stillTime(_ seconds: Double) -> Double {
        guard part != nil else { return max(0, seconds) }
        return max(0, fileTime(max(0, seconds)) - sourceTimeOffset)
    }

    /// A still for the scrub preview. Prefers the engine's cache-backed still (decoded from
    /// bytes the active native session already produced — no second connection); on the
    /// software route it falls back to a session-coupled `FrameExtractor` over the same
    /// signed URL playback uses. A nil result is expected and transient ("time only, no
    /// image"), so callers should keep whatever they last showed.
    func scrubThumbnail(at seconds: Double, maxWidth: CGFloat) async -> UIImage? {
        let width = Int(max(1, maxWidth.rounded()))
        let target = stillTime(seconds)

        // The cache-backed still only covers bytes the session already produced (around the
        // playhead), so a nil there is the normal case when scrubbing far away: fall through
        // to the extractor, which opens its own demuxer and can reach any position.
        if engine.supportsCacheBackedStills,
           let image = await engine.scrubThumbnail(atSeconds: target, maxWidth: width) {
            return UIImage(cgImage: image)
        }

        guard let extractor = scrubExtractorForCurrentURL() else { return nil }
        guard let image = await extractor.thumbnail(at: target, maxWidth: width) else { return nil }
        return UIImage(cgImage: image)
    }

    /// A full-quality still for "Set Image" (tag image / scene cover).
    ///
    /// `FrameExtractor.snapshot` is the only Aether API that returns the frame at native
    /// resolution (capped to `maxSize`, aspect preserved, never upscaled) *and* decodes
    /// forward to the requested pts. `scrubThumbnail` is deliberately the fallback: it is
    /// keyframe-granular and its `maxWidth` is a thumbnail width, so it is only used when the
    /// extractor cannot open a second connection (single-connection sources).
    func captureFrame(at seconds: Double, maxSize: CGSize) async -> UIImage? {
        let target = stillTime(seconds)

        if let extractor = scrubExtractorForCurrentURL(),
           let image = await extractor.snapshot(at: target, maxSize: maxSize) {
            return UIImage(cgImage: image)
        }

        if engine.supportsCacheBackedStills {
            let width = Int(max(1, maxSize.width.rounded()))
            if let image = await engine.scrubThumbnail(atSeconds: target, maxWidth: width) {
                return UIImage(cgImage: image)
            }
        }
        return nil
    }

    /// The same still for a video no engine is at hand for (a marker set in Feeds, where the row
    /// owns its engine): a one-off extractor, closed again right after.
    static func captureFrame(from url: URL, at seconds: Double, maxSize: CGSize) async -> UIImage? {
        let (url, part) = ScenePart.split(url)
        let seconds = max(0, seconds) + (part?.start ?? 0)
        let headers = url.isFileURL
            ? [:]
            : (ServerConfigManager.shared.activeConfig?.requestHeaders(for: url) ?? [:])
        let extractor = FrameExtractor(url: signedURL(url) ?? url, httpHeaders: headers)
        let image = await extractor.snapshot(at: max(0, seconds), maxSize: maxSize)
        await extractor.shutdown()
        return image.map { UIImage(cgImage: $0) }
    }

    /// Lazily builds (and reuses) the fallback extractor. Same auth as `load`: the signed URL
    /// plus the ApiKey header, so a server that only honours one of the two still works.
    private func scrubExtractorForCurrentURL() -> FrameExtractor? {
        guard let url = currentURL else { return nil }
        let signed = signedURL(url) ?? url
        if let existing = scrubExtractor, scrubExtractorURL == signed { return existing }
        shutdownScrubExtractor()

        let headers = url.isFileURL
            ? [:]
            : (ServerConfigManager.shared.activeConfig?.requestHeaders(for: url) ?? [:])
        let created = engine.makeFrameExtractor(url: signed, httpHeaders: headers)
        scrubExtractor = created
        scrubExtractorURL = signed
        return created
    }

    private func shutdownScrubExtractor() {
        if let extractor = scrubExtractor {
            Task { await extractor.shutdown() }
        }
        scrubExtractor = nil
        scrubExtractorURL = nil
    }

    // MARK: - Tracks and presentation

    func selectAudioTrack(index: Int) {
        engine.selectAudioTrack(index: index)
    }

    func selectSubtitleTrack(index: Int) {
        subtitleDecisionGeneration = loadGeneration
        engine.selectSubtitleTrack(index: index)
    }

    func clearSubtitle() {
        subtitleDecisionGeneration = loadGeneration
        engine.clearSubtitle()
        currentSubtitleText = nil
        currentSubtitleImage = nil
    }

    /// Turns "Show subtitles automatically" into a real selection, once per load.
    private func autoSelectPreferredSubtitleIfNeeded() {
        guard autoSelectsPreferredSubtitleTrack,
              TabManager.shared.subtitlesAutoEnabled,
              subtitleDecisionGeneration != loadGeneration,
              activeSubtitleTrackIndex == nil,
              !subtitleTracks.isEmpty,
              let track = Self.preferredSubtitleTrack(in: subtitleTracks,
                                                      preferredLanguage: TabManager.shared.subtitlePreferredLanguage)
        else { return }

        AppLog.debug("🔤 Auto-selecting subtitle track \(track.id) (\(track.language ?? "?") / \(track.name))")
        selectSubtitleTrack(index: track.id)
    }

    /// The track the preferred language asks for: a language match (plain dialogue before
    /// forced / SDH / commentary variants), the first ordinary track for "Any", nil when the
    /// preferred language is not in the file.
    static func preferredSubtitleTrack(in tracks: [TrackInfo], preferredLanguage: String) -> TrackInfo? {
        let code = SubtitlePreferredLanguage.normalized(preferredLanguage)
        let ordinary: (TrackInfo) -> Bool = { !$0.isForced && !$0.isCommentary && !$0.isHearingImpaired }

        guard code != SubtitlePreferredLanguage.anyValue else {
            return tracks.first(where: ordinary) ?? tracks.first
        }

        let matches = tracks.filter {
            SubtitlePreferredLanguage.matches(preferred: code, language: $0.language, name: $0.name)
        }
        return matches.first(where: ordinary) ?? matches.first
    }

    /// Registers a sidecar file (Stash's server captions) as a selectable track. Overlay-only —
    /// tracks added after `load` never become native WebVTT renditions. Nothing is auto-selected.
    @discardableResult
    func addExternalSubtitleTrack(url: URL, name: String?, language: String?, formatHint: String? = nil) -> Int? {
        var headers: [String: String]?
        if url.isFileURL == false,
           let resolved = ServerConfigManager.shared.activeConfig?.requestHeaders(for: url),
           !resolved.isEmpty {
            headers = resolved
        }
        let track = ExternalSubtitleTrack(url: url,
                                          name: name,
                                          language: language,
                                          httpHeaders: headers,
                                          formatHint: formatHint)
        return engine.addExternalSubtitleTrack(track).id
    }

    // MARK: - Decoded audio tap

    /// Installs the engine's PCM tap and returns its buffer stream (mono Float32 48 kHz).
    /// Returns nil when the install found no delivery source (no session yet, video-only
    /// source, or a backend without a tap path) so callers fail fast instead of awaiting a
    /// stream that finishes immediately.
    ///
    /// The stream also finishes on every `load`, `stop` and session-preserving reload
    /// (audio/subtitle track switch), so consumers must re-install when it ends.
    func installAudioTap() -> AsyncStream<AudioTapBuffer>? {
        let stream = engine.installAudioTap()
        guard engine.audioTapHasDeliverySource else {
            engine.removeAudioTap()
            return nil
        }
        return stream
    }

    /// Removes the tap and finishes its stream. Safe when none is installed.
    func removeAudioTap() {
        engine.removeAudioTap()
    }

    func setVideoGravity(_ gravity: AVLayerVideoGravity) {
        engine.videoGravity = gravity
    }

    /// Tells the engine a different item is coming, so the next `load` reuses the session
    /// instead of tearing the whole route down (paging between gallery items).
    func prepareForItemReplacement() {
        engine.prepareForItemReplacement()
    }

    func setPictureInPictureActive(_ active: Bool) {
        engine.pictureInPictureActive = active
        #if os(macOS)
        // Auto-lock leaves a running PiP window alone (`lockIfAutoLockOnBackground`).
        SecurityManager.shared.isPiPActive = active
        #endif
        updateAudioSessionClaim()
    }

    /// Callers must invoke this before releasing the wrapper: `@State` release is not deterministic.
    func stop() {
        #if os(iOS)
        unlockResume = nil
        #endif
        #if os(macOS)
        resumesAfterLock = false
        if engine.pictureInPictureActive { SecurityManager.shared.isPiPActive = false }
        #endif
        audioOutputRestart?.cancel()
        audioOutputRestart = nil
        cancellables.removeAll()
        loadGeneration &+= 1
        // A host load still waiting for its container sniff must not start after the stop.
        hostLoadToken &+= 1
        // `engine.stop()` below ends its generation anyway; this lets the awaiting caller go.
        engineLoadTask?.cancel()
        engineLoadTask = nil
        // A rung switch whose task has not run yet starts nothing after the stop (#22, N9).
        fallbackSwitchTask?.cancel()
        fallbackSwitchTask = nil
        // No load is running any more; the generation bump keeps a cancelled load from clearing
        // it itself (#22, N7: also a host load stopped during its head sniff).
        isLoading = false
        isAwaitingHostLoad = false
        pendingStartSeek.clear()
        hostLoadWaiting = false
        queuedSeekTarget = nil
        resetSourceLadder()
        primarySourceURL = nil
        part = nil
        requestedPart = nil
        endedAtPartEnd = false
        hostCustomizeOptions = nil
        shutdownScrubExtractor()
        engine.removeAudioTap()
        engine.stop()
        currentURL = nil
        updateBufferedTime(enginePosition: 0)
        analysisPlayerItem = nil
        isPlaying = false
        hasFirstFrame = false
        hasPresentedFrame = false
        currentSubtitleText = nil
        currentSubtitleImage = nil
        updateAudioSessionClaim(grace: AudioSessionCoordinator.stopGrace)
    }
}

// MARK: - Feeds preload

/// What a Feeds row hands over about the item after it.
struct FeedPreloadItem {
    let url: URL
    let startAt: Double?
    let fallbackSources: [URL]
}

/// Loads the opening of the one next Feeds item while the current one plays. It waits until the
/// current item has a comfortable buffer and gives way when that buffer runs low, so the running
/// video and fast swiping never compete with it.
@MainActor
final class FeedPreloader {
    static let shared = FeedPreloader()

    private static let startsAbove: Double = 10
    private static let yieldsBelow: Double = 5
    /// The next item may still be missing (end of the loaded page): asked again after this.
    private static let retryInterval: TimeInterval = 3

    private let pathMonitor = NWPathMonitor()
    /// The playing item whose successor has been handled.
    private var handledItemID: String?
    private var task: Task<Void, Never>?
    private var isLoading = false
    private var loadingURL: URL?
    private var generation = 0
    private var nextAttempt = Date.distantPast

    private init() {
        pathMonitor.start(queue: DispatchQueue(label: "stashy.feedpreload.path"))
    }

    /// Called with every time update of the current item. `next` is asked only when a preload
    /// may start.
    func currentItemAdvanced(id: String, engine: AetherSceneEngine, next: () -> FeedPreloadItem?) {
        let ahead = engine.secondsBufferedAhead
        if handledItemID == id {
            // One try per item: starting over would only cost data on a slow connection.
            if isLoading, ahead < Self.yieldsBelow { cancelLoading() }
            return
        }
        guard engine.isPlaying, engine.hasFirstFrame, ahead >= Self.startsAbove else { return }
        // Low Data Mode.
        guard !pathMonitor.currentPath.isConstrained else { return }
        let now = Date()
        guard now >= nextAttempt else { return }
        guard let item = next() else {
            nextAttempt = now.addingTimeInterval(Self.retryInterval)
            return
        }
        // Only ever one item: what was loaded for a skipped one goes.
        discard()
        handledItemID = id
        generation &+= 1
        let current = generation
        isLoading = true
        loadingURL = item.url
        task = Task { [weak self] in
            await AetherSceneEngine.prewarm(url: item.url, startAt: item.startAt, fallbackSources: item.fallbackSources)
            guard let self, self.generation == current else { return }
            self.isLoading = false
        }
    }

    /// An item is about to load. Bytes still arriving for this one go to its load; a preload for
    /// any other item stops, so it takes nothing from this load.
    func willLoad(_ url: URL) {
        if isLoading, loadingURL != url { cancelLoading() }
    }

    /// Feeds left the screen: stop loading and free the memory.
    func discard() {
        cancelLoading()
        handledItemID = nil
        nextAttempt = .distantPast
        AetherEngine.discardPrewarmedSources()
    }

    private func cancelLoading() {
        task?.cancel()
        task = nil
        isLoading = false
    }
}

// MARK: - Process-wide bootstrap

enum AetherPlaybackBootstrap {
    private static var installed = false

    /// Wires the engine into the app's TLS policy and logging. Safe to call more than once.
    static func installOnce() {
        guard !installed else { return }
        installed = true

        EngineTLS.serverTrustEvaluator = { space in
            StashTrustDelegate.acceptsSelfSigned(host: space.host)
        }

        #if os(tvOS)
        // The engine keeps AV1 on the processor on every Apple TV (AE#1144), probably too slow for
        // very large videos. Use the decoder of the Apple TV 4K (4th generation); older models have
        // none and stay on the processor. `watchHardwareAV1` turns it off again when no picture comes.
        AetherEngine.usesHardwareAV1OnTVOS = true
        #endif

        #if DEBUG
        // The engine mirrors only its `.info` lines to this handler.
        EngineLog.handler = { message in
            AppLog.debug(AetherPlaybackBootstrap.redactingAPIKeys(message))
        }
        #endif
    }

    /// Strips `apikey=` query values so no key ever reaches the log.
    static func redactingAPIKeys(_ message: String) -> String {
        guard message.lowercased().contains("apikey=") else { return message }
        let pattern = "(?i)(apikey=)[^&\\s\"']+"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return message }
        let range = NSRange(message.startIndex..<message.endIndex, in: message)
        return regex.stringByReplacingMatches(in: message, range: range, withTemplate: "$1<redacted>")
    }
}

#endif
