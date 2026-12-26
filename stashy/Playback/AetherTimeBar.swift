//
//  AetherTimeBar.swift
//  stashy
//
//  Die geteilte Scrub-Leiste: Glass-Capsule mit verstrichener Zeit links, Track in der
//  Mitte, Restzeit rechts. Rein wertgetrieben — kein Engine-Bezug —, damit Scene Detail,
//  Feeds/StashTok und der Bild-Vollbildmodus exakt dieselbe Leiste rendern.
//
//  Der Aufrufer besitzt Zustand und Nebenwirkungen (Seek, Vorschau-Decode, Chrome-Timer);
//  diese View zeichnet nur und meldet Scrub-Positionen zurück.
//

#if !os(tvOS)

import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

struct AetherTimeBar: View {
    /// Anzuzeigende Zeit. Während des Scrubbens reicht der Aufrufer die Scrub-Zeit herein.
    var currentTime: Double
    var duration: Double
    /// End of the loaded stretch, drawn between track and progress. 0 draws nothing.
    var bufferedTime: Double = 0
    var isScrubbing: Bool
    /// Scrub-Still. `nil` zeigt den dunklen Platzhalter, damit die Vorschau nicht springt.
    var previewImage: UIImage?
    /// Shown until the first preview frame exists — the scene cover reads better than the
    /// black box the decode used to leave behind for its first second.
    var previewPlaceholderURL: URL?
    /// Marker-Positionen (Sekunden) als Punkte auf dem Track. Leer blendet sie aus.
    var markerSeconds: [Double] = []
    /// Marker positions with titles: the dots take the accent colour and the scrub preview
    /// names the marker the finger is in. Wins over `markerSeconds` when non-empty.
    var markers: [AetherTimeBarMarker] = []
    var isCompact: Bool = false
    /// Off where the host already draws the glass (the tab bar accessory in Feeds).
    var showsGlass: Bool = true
    /// Play / pause at the trailing end (Feeds); nil leaves the bar a pure timeline.
    var playPause: AetherTimeBarPlayPause? = nil
    /// Mute just before play / pause (Feeds); nil leaves it out.
    var mute: AetherTimeBarMute? = nil
    /// Previous marker, play / pause, next marker as a separate pill right of the bar
    /// (the fullscreen player);
    /// nil leaves it out.
    var transport: AetherTimeBarTransport? = nil
    /// Without a transport: move the times below the track where one row leaves it too short.
    var stacksWhenNarrow: Bool = false
    var onScrubChanged: (Double) -> Void
    var onScrubEnded: (Double) -> Void

    private var barHeight: CGFloat { isCompact ? 36 : 44 }

    var body: some View {
        if let transport {
            // Fullscreen: the transport sits apart as its own pill to the right of the bar.
            // Beside that pill a phone in portrait leaves the times and the track too little room
            // for one row, so there the times move below a track that spans the whole bar.
            HStack(spacing: 10) {
                fittingScrubBar
                transportPill(transport)
            }
        } else if stacksWhenNarrow {
            fittingScrubBar
        } else {
            scrubBar(minTrackWidth: nil)
        }
    }

    private var fittingScrubBar: some View {
        ViewThatFits(in: .horizontal) {
            scrubBar(minTrackWidth: Self.minSingleRowTrackWidth)
            stackedScrubBar
        }
    }

    /// Below this the track is too short to aim at, and the stacked layout takes over.
    private static let minSingleRowTrackWidth: CGFloat = 220

    /// Track on top across the bar, elapsed and remaining time underneath. The whole pill takes
    /// the drag, times and rounded ends included.
    private var stackedScrubBar: some View {
        let duration = max(self.duration, 0)
        let displayedTime = max(0, currentTime)
        let inset: CGFloat = isCompact ? 14 : 16
        return track(displayedTime: displayedTime, duration: duration, inset: inset,
                     thickness: 6, centerY: isCompact ? 12 : 15)
            .overlay(alignment: .bottom) {
                HStack(spacing: 0) {
                    timeText(AetherTimeBar.formatTime(displayedTime))
                    Spacer(minLength: 4)
                    timeText("-\(AetherTimeBar.formatTime(max(0, duration - displayedTime)))")
                }
                .padding(.horizontal, inset)
                .padding(.bottom, isCompact ? 4 : 5)
                .allowsHitTesting(false)
            }
            .frame(height: barHeight)
            .modifier(OptionalGlass(isOn: showsGlass))
    }

    /// The draggable track. It fills the space it gets and draws the line `inset` from both
    /// sides, at `centerY` (nil: vertically centred).
    private func track(displayedTime: Double, duration: Double, inset: CGFloat = 0,
                       thickness: CGFloat = 4, centerY: CGFloat? = nil) -> some View {
        GeometryReader { geo in
            let width = max(geo.size.width - inset * 2, 1)
            let progress = PlaybackFraction.of(displayedTime, in: duration)
            let seconds = { (x: CGFloat) in
                Double(min(max(0, x - inset), width) / width) * duration
            }
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.28))
                Capsule()
                    .fill(Color.white.opacity(0.35))
                    .frame(width: width * PlaybackFraction.cgFloat(bufferedTime, in: duration))
                Capsule()
                    .fill(Color.white)
                    .frame(width: width * CGFloat(progress))
                if duration > 0 {
                    markerDots(barWidth: width, duration: duration)
                }
            }
            .frame(width: width, height: thickness)
            .position(x: geo.size.width / 2, y: centerY ?? geo.size.height / 2)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard duration > 0 else { return }
                        onScrubChanged(seconds(value.location.x))
                    }
                    .onEnded { value in
                        guard duration > 0 else { return }
                        onScrubEnded(seconds(value.location.x))
                    }
            )
            .overlay(alignment: .topLeading) {
                if isScrubbing, duration > 0 {
                    scrubPreviewOverlay(barWidth: width,
                                        progress: CGFloat(progress),
                                        time: displayedTime)
                        .offset(x: inset)
                }
            }
        }
    }

    private func scrubBar(minTrackWidth: CGFloat?) -> some View {
        let duration = max(self.duration, 0)
        let displayedTime = max(0, currentTime)
        let remaining = max(0, duration - displayedTime)
        // Labels reserve the width of the longest value the scene can show, so the track does
        // not jump when the elapsed time gains a digit (9:59 → 10:00).
        let template = AetherTimeBar.widestLabel(for: duration)
        return HStack(spacing: 12) {
            timeLabel(AetherTimeBar.formatTime(displayedTime), template: template)

            track(displayedTime: displayedTime, duration: duration)
                .frame(minWidth: minTrackWidth, maxHeight: .infinity)

            timeLabel("-\(AetherTimeBar.formatTime(remaining))", template: "-" + template)
            if let mute {
                Button(action: mute.toggle) {
                    Image(systemName: mute.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: isCompact ? 14 : 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: barHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.leading, -4)
                .accessibilityLabel(mute.isMuted ? tr("unmute") : tr("mute"))
            }
            if let playPause {
                Button(action: playPause.toggle) {
                    Image(systemName: playPause.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: isCompact ? 15 : 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: barHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.leading, -4)
                .accessibilityLabel(playPause.isPlaying ? tr("action_pause") : tr("action_play"))
            }
        }
        .padding(.horizontal, 16)
        .frame(height: barHeight)
        .modifier(OptionalGlass(isOn: showsGlass))
    }

    /// Trailing transport pill: the marker jumps only when the scene has markers, each greyed
    /// out while there is no marker in its direction.
    private func transportPill(_ transport: AetherTimeBarTransport) -> some View {
        HStack(spacing: 2) {
            if transport.showsMarkerJumps {
                transportButton("backward.end.fill", size: isCompact ? 14 : 16,
                                label: tr("previous_marker"), action: transport.previousMarker)
            }
            transportButton(transport.isPlaying ? "pause.fill" : "play.fill", size: isCompact ? 18 : 20,
                            label: transport.isPlaying ? tr("action_pause") : tr("action_play"),
                            action: transport.toggle)
            if transport.showsMarkerJumps {
                transportButton("forward.end.fill", size: isCompact ? 14 : 16,
                                label: tr("next_marker"), action: transport.nextMarker)
            }
        }
        .padding(.horizontal, 6)
        .frame(height: barHeight)
        .modifier(OptionalGlass(isOn: showsGlass))
        .fixedSize(horizontal: true, vertical: false)
        .transaction { $0.animation = nil }
    }

    private func transportButton(_ systemName: String, size: CGFloat, label: String,
                                 action: (() -> Void)?) -> some View {
        Button { action?() } label: {
            Image(systemName: systemName)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: isCompact ? 34 : 38, height: barHeight)
                .contentShape(Rectangle())
                .opacity(action == nil ? 0.4 : 1)
        }
        .buttonStyle(.plain)
        .disabled(action == nil)
        .accessibilityLabel(label)
    }

    /// Ein kleiner Punkt pro Marker; Marker außerhalb der Laufzeit werden übersprungen.
    @ViewBuilder
    private func markerDots(barWidth: CGFloat, duration: Double) -> some View {
        let dot: CGFloat = isCompact ? 6 : 8
        let tint = AppearanceManager.shared.tintColor
        ForEach(Array(allMarkerSeconds.enumerated()), id: \.offset) { _, seconds in
            if seconds >= 0, seconds <= duration {
                Circle()
                    .fill(tint)
                    .overlay(Circle().stroke(Color.white, lineWidth: 1))
                    .shadow(color: .black.opacity(0.4), radius: 1, x: 0, y: 0.5)
                    .frame(width: dot, height: dot)
                    .offset(x: min(max(0, barWidth * PlaybackFraction.cgFloat(seconds, in: duration) - dot / 2), max(0, barWidth - dot)))
            }
        }
        .allowsHitTesting(false)
    }

    private var allMarkerSeconds: [Double] {
        markers.isEmpty ? markerSeconds : markers.map(\.seconds)
    }

    /// The marker the scrub position belongs to: the last one that started at most
    /// `markerLabelWindow` seconds before `time`. Further along, the label goes away.
    private static let markerLabelWindow: Double = 60

    private func marker(at time: Double) -> AetherTimeBarMarker? {
        let sorted = markers.sorted { $0.seconds < $1.seconds }
        guard let last = sorted.last(where: { $0.seconds <= time }) else { return nil }
        return time - last.seconds <= Self.markerLabelWindow ? last : nil
    }

    /// Schwebendes Still über dem Scrub-Daumen, an die Leiste geklemmt, damit es nie
    /// aus der Oberfläche läuft.
    @ViewBuilder
    private func scrubPreviewOverlay(barWidth: CGFloat, progress: CGFloat, time: Double) -> some View {
        let previewWidth: CGFloat = 120
        let previewHeight: CGFloat = previewWidth * 9 / 16
        let half = previewWidth / 2
        let rawCenter = barWidth * progress
        let center = barWidth > previewWidth
            ? min(max(half, rawCenter), barWidth - half)
            : barWidth / 2

        VStack(spacing: 3) {
            ZStack {
                Color.black.opacity(0.7)
                if let previewImage {
                    Image(uiImage: previewImage)
                        .resizable()
                        .scaledToFill()
                } else if let previewPlaceholderURL {
                    CustomAsyncImage(url: previewPlaceholderURL) { @MainActor loader in
                        if let image = loader.image {
                            image
                                .resizable()
                                .scaledToFill()
                                .opacity(0.55)
                        }
                    }
                }
            }
            .frame(width: previewWidth, height: previewHeight)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(Color.white.opacity(0.75), lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(0.55), radius: 6, x: 0, y: 2)

            Text(AetherTimeBar.formatTime(time))
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white)

            // Which marker the finger is in.
            if let marker = marker(at: time), let title = marker.title, !title.isEmpty {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .foregroundStyle(.white)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.black.opacity(0.6), in: Capsule())
                .frame(maxWidth: previewWidth + 40)
            }
        }
        .frame(width: previewWidth)
        .offset(x: center - half, y: -(previewHeight + 24))
        .allowsHitTesting(false)
    }

    /// `h:mm:ss` ab einer Stunde, sonst `m:ss`.
    /// Fixed-width label: the template sits invisibly underneath and defines the frame.
    private func timeLabel(_ text: String, template: String) -> some View {
        Text(template)
            .font(.system(size: isCompact ? 10 : 12, weight: .semibold).monospacedDigit())
            .hidden()
            .overlay(
                timeText(text)
            )
    }

    private func timeText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: isCompact ? 10 : 12, weight: .semibold).monospacedDigit())
            .foregroundStyle(.white.opacity(0.7))
            .lineLimit(1)
            .fixedSize()
    }

    /// `0:00` / `00:00` / `0:00:00` … — the widest string `formatTime` can produce for this duration.
    static func widestLabel(for duration: Double) -> String {
        if duration >= 36000 { return "00:00:00" }
        if duration >= 3600 { return "0:00:00" }
        if duration >= 600 { return "00:00" }
        return "0:00"
    }

    static func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0
            ? String(format: "%d:%02d:%02d", h, m, s)
            : String(format: "%d:%02d", m, s)
    }
}

/// A marker on the time bar: where it starts and what it is called.
struct AetherTimeBarPlayPause {
    var isPlaying: Bool
    var toggle: () -> Void
}

/// Play / pause with the marker jumps either side; a nil jump has no marker in that direction.
struct AetherTimeBarTransport {
    var isPlaying: Bool
    var toggle: () -> Void
    var showsMarkerJumps: Bool
    var previousMarker: (() -> Void)?
    var nextMarker: (() -> Void)?
}

struct AetherTimeBarMute {
    var isMuted: Bool
    var toggle: () -> Void
}

struct AetherTimeBarMarker: Equatable {
    var seconds: Double
    var title: String?
}

private struct OptionalGlass: ViewModifier {
    let isOn: Bool
    @ViewBuilder
    func body(content: Content) -> some View {
        if isOn {
            content.stashyGlass(shape: Capsule())
        } else {
            content
        }
    }
}

#endif
