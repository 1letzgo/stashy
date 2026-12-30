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
import AetherEngine

enum TVPlaybackInfoSettings {
    static let key = "tv_playback_info_overlay"
}

struct TVPlaybackInfoOverlay: View {
    @ObservedObject var player: AetherSceneEngine
    @ObservedObject private var engine: AetherEngine
    /// Ticks once a second while playing; the engine keeps it apart from its own changes.
    @ObservedObject private var diagnostics: EngineDiagnostics

    init(player: AetherSceneEngine) {
        self.player = player
        engine = player.engine
        diagnostics = player.engine.diagnostics
    }

    private var rows: [(label: String, value: String)] {
        let screen = UIScreen.main
        let mode = screen.currentMode?.size ?? .zero
        return [
            (tr("playback_source"), TabManager.playerStreamChoiceLabel(player.streamChoice)),
            (tr("resolution"), PlaybackInfoText.size(width: Int(engine.sourceVideoWidth),
                                                     height: Int(engine.sourceVideoHeight))),
            (tr("framerate"), PlaybackInfoText.frameRate(engine.sourceVideoFrameRate)),
            // The engine's own label: "VideoToolbox AV1 (HW)" is the chip, "dav1d AV1 (SW)" the processor.
            (tr("video_codec"), engine.activeVideoDecoder ?? PlaybackInfoText.unknown),
            (tr("dropped_frames"), PlaybackInfoText.count(diagnostics.liveTelemetry?.droppedFrameCount)),
            (tr("display"), PlaybackInfoText.size(width: Int(mode.width), height: Int(mode.height))
                + " · \(screen.maximumFramesPerSecond) Hz")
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
    }
}

#endif
