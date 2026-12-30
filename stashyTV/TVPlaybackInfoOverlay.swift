//
//  TVPlaybackInfoOverlay.swift
//  stashyTV
//
//  Settings › Stream Source › "Playback info": what is really playing, for a photo of the TV
//  screen. Stutter cannot be explained from the outside: the picture looks the same whether the
//  decoder drops frames, the processor decodes, or the TV runs at 30 Hz.
//

#if canImport(AetherEngine)

import SwiftUI
import UIKit
import AVFoundation
import Combine
import AetherEngine

enum TVPlaybackInfoSettings {
    static let key = "tv_playback_info_overlay"
}

/// What the engine does not publish: the frame rate AVPlayer really reaches and the refresh rate of
/// the running output. The drop counter alone misleads: on a Mac an 8K HEVC file with 240 frames
/// showed 48 a second while the counter stayed at 0.
@MainActor
final class TVPlaybackInfoProbe: ObservableObject {
    @Published private(set) var shownRate: Double?
    @Published private(set) var refreshInterval: Double?

    private nonisolated static let queue = DispatchQueue(label: "stashy.playback-info", qos: .utility)
    private var isReading = false
    private var link: CADisplayLink?

    /// Once a second, with the engine's own diagnostics.
    func sample(_ engine: AetherEngine) {
        sampleRefresh()
        guard engine.playbackBackend == .native else {
            shownRate = engine.liveTelemetry?.observedFps
            return
        }
        guard let player = engine.currentAVPlayer, player.timeControlStatus == .playing,
              let item = player.currentItem else {
            shownRate = nil
            return
        }
        // The getter can wait seconds for the system while an item comes up: never on the main
        // thread, and only one at a time.
        guard !isReading else { return }
        isReading = true
        let box = ItemBox(item: item)
        Self.queue.async { [weak self] in
            let rate = box.item.tracks.lazy.map(\.currentVideoFrameRate).first { $0 > 0 }
            Task { @MainActor [weak self] in
                self?.isReading = false
                self?.shownRate = rate.map(Double.init)
            }
        }
    }

    private func sampleRefresh() {
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(refreshed))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    /// One callback is enough; the link goes away again, which also lets go of `self`.
    @objc private func refreshed(_ link: CADisplayLink) {
        if link.duration > 0, link.duration != refreshInterval { refreshInterval = link.duration }
        link.invalidate()
        self.link = nil
    }

    /// Reading an item from any thread is documented since tvOS 16; the SDK has not marked it Sendable.
    private struct ItemBox: @unchecked Sendable { let item: AVPlayerItem }
}

struct TVPlaybackInfoOverlay: View {
    @ObservedObject var player: AetherSceneEngine
    @ObservedObject private var engine: AetherEngine
    /// Ticks once a second while playing; the engine keeps it apart from its own changes.
    @ObservedObject private var diagnostics: EngineDiagnostics
    @StateObject private var probe = TVPlaybackInfoProbe()

    init(player: AetherSceneEngine) {
        self.player = player
        engine = player.engine
        diagnostics = player.engine.diagnostics
    }

    private var rows: [(label: String, value: String)] {
        let mode = UIScreen.main.currentMode?.size ?? .zero
        let telemetry = diagnostics.liveTelemetry
        return [
            (tr("playback_source"), TabManager.playerStreamChoiceLabel(player.streamChoice)),
            (tr("resolution"), PlaybackInfoText.size(width: Int(engine.sourceVideoWidth),
                                                     height: Int(engine.sourceVideoHeight))),
            (tr("framerate"), PlaybackInfoText.frameRate(engine.sourceVideoFrameRate)),
            (tr("shown_frame_rate"), PlaybackInfoText.measuredRate(probe.shownRate)),
            // The engine's own label: "VideoToolbox AV1 (HW)" is the chip, "dav1d AV1 (SW)" the processor.
            // With AVPlayer "(HW)" is the engine's assumption, the system decides; so the player is named.
            (tr("video_codec"), (engine.activeVideoDecoder ?? PlaybackInfoText.unknown)
                + (engine.playbackBackend == .native ? " · AVPlayer" : "")),
            (tr("dropped_frames"), PlaybackInfoText.count(telemetry?.droppedFrameCount)),
            (tr("bitrate"), PlaybackInfoText.megabits(telemetry?.instantBitrateMbps)),
            (tr("buffer"), PlaybackInfoText.seconds(telemetry?.forwardBufferSeconds
                                                    ?? telemetry?.displayCushionSeconds)),
            (tr("display"), PlaybackInfoText.size(width: Int(mode.width), height: Int(mode.height))
                + " · " + PlaybackInfoText.refreshRate(interval: probe.refreshInterval))
        ]
    }

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
            ForEach(rows, id: \.label) { row in
                GridRow {
                    Text(row.label).foregroundStyle(.white.opacity(0.7))
                    Text(row.value).monospacedDigit()
                }
            }
        }
        .font(.system(size: 24, weight: .medium))
        .foregroundStyle(.white)
        .padding(24)
        .background(Color.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(60)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .onReceive(diagnostics.$liveTelemetry) { _ in probe.sample(engine) }
    }
}

#endif
