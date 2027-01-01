#if !os(tvOS)
//
//  ReelsScrubber.swift
//  stashy
//

import SwiftUI
import AVFoundation
import Combine
import AetherEngine

// MARK: - Scrubber Isolation
/// Feeds' time bar for the tab bar accessory slot (iOS 26.1+): above the tab bar, and beside it
/// once the bar shrinks on scroll, where the mini player sits on other tabs. Feeds publishes its
/// `ScrubberState` here; `MainTabView` shows the bar while `showsBar`.
@MainActor
final class FeedsScrubberAccessory: ObservableObject {
    static let shared = FeedsScrubberAccessory()
    /// The image fullscreen viewer's bar: same slot, same behaviour as Feeds.
    static let images = FeedsScrubberAccessory()
    /// The tab on screen, kept by the tab bar host so a viewer knows which tab it opened in.
    static var selectedTab: AppTab?
    /// Image viewer only: the tab it is open in, nil once it closes.
    @Published var ownerTab: AppTab?
    @Published var state: ScrubberState?
    /// A feed other than Pics with an item that has a timeline (not a GIF).
    @Published var showsBar = false
    /// Feeds' chrome is visible (a tap hides it, and the bar with it).
    @Published var isUIVisible = true
    /// The slot sits inline beside the shrunk tab bar (set by the accessory view).
    @Published var isInline = false
    /// The active item's play state, for the bar's play / pause button.
    @Published var isPlaying = true
    /// Toggles the active item (set by Feeds).
    var togglePlay: (() -> Void)?
    /// Feeds' mute, for the bar's mute button.
    @Published var isMuted = false
    var toggleMute: (() -> Void)?

    /// The slot exists from iOS 26.1; before that the bar stays inside Feeds.
    static var isAvailable: Bool {
        #if os(iOS)
        if #available(iOS 26.1, macOS 26.1, *) { return true }
        #endif
        return false
    }
}

/// Feeds › Scenes "Add Marker": what the sheet is opened for.
struct FeedsMarkerDraft: Identifiable {
    let id = UUID()
    let scene: Scene
    let seconds: Double
}

class ScrubberState: ObservableObject {
    @Published var time: Double = 0.0
    @Published var duration: Double = 1.0
    /// End of the loaded stretch, on the same axis as `time`.
    @Published private(set) var buffered: Double = 0.0
    @Published var seeking: Bool = false
    @Published var seekTarget: Double? = nil
    /// Marker times of the active item, drawn as dots on the bar (Feeds › Scenes).
    @Published var markerSeconds: [Double] = []
    /// Scrub preview still for the active row. The bar renders it; the active `ReelItemView`
    /// is the only writer (it owns the decode). Deliberately parked here rather than passed
    /// down: the bar lives outside the pager, so this object is the only channel between them.
    @Published var previewImage: UIImage? = nil
    /// Shown in the preview box while no still is there (marker rows: the marker's screenshot,
    /// for scenes without scrubber sprites).
    @Published var previewPlaceholderURL: URL? = nil

    /// Written along with every time tick, so an unchanged value must not publish.
    func setBuffered(_ value: Double) {
        if buffered != value { buffered = value }
    }
}

/// Scrub preview stills for the Feeds scrubber.
///
/// Same policy as `AetherSceneSurface`: one decode in flight, the newest finger position
/// parked and requested as soon as the current one lands, results applied in order, and a
/// nil result keeps whatever was last shown (nil is transient, not "no frame here").
///
/// Source: the row's engine when it has one (its still comes from bytes the playing session
/// already produced, so no second connection); otherwise a standalone `FrameExtractor` over
/// the same signed URL, built lazily on the first request and reused until the URL changes.
@MainActor
final class ReelsScrubThumbnailProvider: ObservableObject {
    @Published var image: UIImage?

    /// Where a landed still is delivered (the Feeds bar reads it off `ScrubberState`).
    var onImage: ((UIImage?) -> Void)?

    private static let thumbnailWidth = 240

    private var task: Task<Void, Never>?
    private var pendingSeconds: Double?
    private var extractor: FrameExtractor?
    private var extractorURL: URL?
    /// Bumped by `end()` / `shutdown()` so a decode that lands after the drag ended
    /// cannot repaint the overlay or chain the parked position.
    private var epoch = 0

    func request(at seconds: Double, aether: AetherSceneEngine?, url: URL?) {
        guard aether != nil || url != nil else { return }
        if task != nil {
            pendingSeconds = seconds
            return
        }
        pendingSeconds = nil
        let target = max(0, seconds)
        let startedEpoch = epoch
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            let result: UIImage?
            if let aether {
                result = await aether.scrubThumbnail(at: target, maxWidth: CGFloat(Self.thumbnailWidth))
            } else if let extractor = self.makeExtractor(for: url) {
                result = await extractor.thumbnail(at: target, maxWidth: Self.thumbnailWidth)
                    .map { UIImage(cgImage: $0) }
            } else {
                result = nil
            }
            // Ended while decoding: a newer task may own the handle, leave it alone.
            guard self.epoch == startedEpoch, !Task.isCancelled else { return }
            self.task = nil
            if let result {
                self.image = result
                self.onImage?(result)
            }
            if let next = self.pendingSeconds {
                self.pendingSeconds = nil
                self.request(at: next, aether: aether, url: url)
            }
        }
    }

    /// Drag ended: drop the overlay, keep the extractor warm for the next drag on this row.
    func end() {
        epoch &+= 1
        pendingSeconds = nil
        task?.cancel()
        task = nil
        image = nil
        onImage?(nil)
    }

    /// Row torn down: release the decode context too. The sink is dropped first so a row
    /// that is no longer the active one cannot blank the bar's still on its way out.
    func shutdown() {
        onImage = nil
        end()
        if let extractor {
            Task { await extractor.shutdown() }
        }
        extractor = nil
        extractorURL = nil
    }

    /// Same auth as playback: the signed URL plus the `ApiKey` header, so a server that
    /// honours only one of the two still returns frames. Local files get neither.
    private func makeExtractor(for url: URL?) -> FrameExtractor? {
        guard let url else { return nil }
        let signed = signedURL(url) ?? url
        if let existing = extractor, extractorURL == signed { return existing }
        if let extractor { Task { await extractor.shutdown() } }

        var headers: [String: String] = [:]
        if !url.isFileURL, url.absoluteString.hasPrefix("http") {
            headers = ServerConfigManager.shared.activeConfig?.requestHeaders(for: url) ?? [:]
        }
        let created = FrameExtractor(url: signed, httpHeaders: headers)
        extractor = created
        extractorURL = signed
        return created
    }
}

/// Shown on the video while a sideways swipe scrubs it: the time it lands on and the distance
/// from where it began, plus the preview still when the time bar (which shows it) is hidden.
struct SwipeScrubBadge: View {
    @ObservedObject var state: ScrubberState
    let start: Double
    let showsPreview: Bool

    var body: some View {
        VStack(spacing: 8) {
            if showsPreview, let image = state.previewImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 180, maxHeight: 180)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .shadow(color: .black.opacity(0.55), radius: 6, x: 0, y: 2)
            }
            SwipeScrubTimes(time: state.time, start: start)
        }
    }
}

/// The capsule of a sideways swipe, in Feeds and in the scene player.
struct SwipeScrubTimes: View {
    let time: Double
    let start: Double
    /// Smaller for the inline player, where it sits between the buttons of the top row.
    var isCompact = false

    var body: some View {
        HStack(spacing: 8) {
            Text(AetherTimeBar.formatTime(time))
                .font(.system(size: isCompact ? 15 : 20, weight: .bold).monospacedDigit())
            Text((time < start ? "-" : "+") + AetherTimeBar.formatTime(abs(time - start)))
                .font(.system(size: isCompact ? 12 : 14, weight: .semibold).monospacedDigit())
                .opacity(0.75)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, isCompact ? 12 : 18)
        .padding(.vertical, isCompact ? 8 : 10)
        .stashyGlass(shape: Capsule())
    }
}

/// Die Feeds-/Vollbild-Scrub-Leiste. Rendert dieselbe `AetherTimeBar` wie Scene Detail und
/// übersetzt deren Scrub-Callbacks in den `ScrubberState`-Vertrag: `seeking` zuerst (die
/// aktive Zeile entscheidet daran, ob sie ein Vorschau-Still dekodiert), dann `time` und
/// `seekTarget`. Das Still kommt umgekehrt über `state.previewImage` zurück.
struct IsolatedScrubberBar: View {
    @ObservedObject var state: ScrubberState
    var isUIVisible: Bool
    /// Feeds: play / pause inside the bar instead of a button of its own.
    var playPause: AetherTimeBarPlayPause? = nil
    var mute: AetherTimeBarMute? = nil

    var body: some View {
        AetherTimeBar(
            currentTime: state.time,
            duration: state.duration,
            bufferedTime: state.buffered,
            isScrubbing: state.seeking,
            previewImage: state.previewImage,
            previewPlaceholderURL: state.previewPlaceholderURL,
            markerSeconds: state.markerSeconds,
            isCompact: false,
            playPause: playPause,
            mute: mute,
            onScrubChanged: { seconds in
                state.seeking = true
                state.time = seconds
                state.seekTarget = seconds
            },
            onScrubEnded: { seconds in
                state.time = seconds
                state.seekTarget = seconds
                state.seeking = false
            }
        )
        .padding(.horizontal, 16)
        // Same gap to the tag row as between the trailing chrome buttons (8pt).
        .padding(.top, 8)
        // …and the same 8pt down to the tab bar.
        .padding(.bottom, 8)
        .opacity(isUIVisible ? 1 : 0)
        .allowsHitTesting(isUIVisible)
        .animation(.easeInOut(duration: 0.2), value: isUIVisible)
    }
}

#endif
