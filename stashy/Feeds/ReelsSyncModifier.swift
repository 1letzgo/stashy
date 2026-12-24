#if !os(tvOS)
//
//  ReelsSyncModifier.swift
//  stashy
//

import SwiftUI
import AVFoundation
import Combine
import AetherEngine

struct StashSyncManagerModifier: ViewModifier {
    /// Engine of the row that last started the shared oscillator (identity only, not retained).
    fileprivate static weak var syncOwner: AetherSceneEngine?
    let isActive: Bool
    let isPlaying: Bool
    /// This row's playback engine. Analysis rides the engine's own item.
    var aetherEngine: AetherSceneEngine?

    // Ohne diese `@ObservedObject`s werden die `onChange(of:)` unten nur ausgewertet,
    // wenn die View aus einem anderen Grund neu rendert — Sync-Mode-Toggles kamen
    // dadurch verzögert oder gar nicht an.
    @ObservedObject var stashSyncManager = StashSyncManager.shared
    @ObservedObject var handyManager = HandyManager.shared
    @ObservedObject var buttplugManager = ButtplugManager.shared
    @ObservedObject var loveSpouseManager = LoveSpouseManager.shared

    func body(content: Content) -> some View {
        content
            .onAppear {
                initialSync()
            }
            // Ein einziger `onChange(of: isActive)` — vorher waren das zwei separate Blöcke
            // (initialSync + Play/Pause-Resume), die quasi dasselbe taten und schwer zu lesen waren.
            .onChange(of: isActive) { _, active in
                if active { initialSync() }
                else { applyStashSyncPlaybackState(isActiveOverride: false, isPlayingOverride: false) }
            }
            .onDisappear {
                applyStashSyncPlaybackState(isActiveOverride: false, isPlayingOverride: false)
            }
            .onChange(of: stashSyncManager.isActive) { _, active in
                if active { initialSync() }
            }
            .onChange(of: aetherEngine?.analysisPlayerItem) { _, _ in
                if StashSyncManager.shared.isActive {
                    ensureVideoAnalysis()
                }
            }
            .onChange(of: handyManager.isStashSyncMode) { _, isStash in
                if isStash && isActive {
                    ensureVideoAnalysis()
                    // `isActive = true` alone never starts the pulse oscillator, and the device
                    // managers only ever see `currentIntensityPublisher` — go through `start()`.
                    if !StashSyncManager.shared.isActive { StashSyncManager.shared.start() }
                    if isPlaying { HandyManager.shared.play(at: aetherEngine?.currentTime ?? 0) }
                } else if !isStash {
                    checkAndStopStashSync()
                }
            }
            .onChange(of: buttplugManager.isStashSyncMode) { _, isStash in
                if isStash && isActive {
                    ensureVideoAnalysis()
                    // `isActive = true` alone never starts the pulse oscillator, and the device
                    // managers only ever see `currentIntensityPublisher` — go through `start()`.
                    if !StashSyncManager.shared.isActive { StashSyncManager.shared.start() }
                    if isPlaying { ButtplugManager.shared.play(at: aetherEngine?.currentTime ?? 0) }
                } else if !isStash {
                    checkAndStopStashSync()
                }
            }
            .onChange(of: loveSpouseManager.isStashSyncMode) { _, isStash in
                if isStash && isActive {
                    ensureVideoAnalysis()
                    // `isActive = true` alone never starts the pulse oscillator, and the device
                    // managers only ever see `currentIntensityPublisher` — go through `start()`.
                    if !StashSyncManager.shared.isActive { StashSyncManager.shared.start() }
                    if isPlaying { LoveSpouseManager.shared.play(at: aetherEngine?.currentTime ?? 0) }
                } else if !isStash {
                    checkAndStopStashSync()
                }
            }
            .onChange(of: isPlaying) { _, playing in
                applyStashSyncPlaybackState(isActiveOverride: nil, isPlayingOverride: playing)
            }
    }

    /// Sync-Signale (Handy / Buttplug / LoveSpouse) ans aktuelle Play/Pause-Verhalten ankoppeln.
    /// Wird zentral genutzt von `initialSync` und vom `isPlaying`-onChange, damit Logik nur an einer Stelle lebt.
    private func applyStashSyncPlaybackState(isActiveOverride: Bool?, isPlayingOverride: Bool?) {
        let effActive = isActiveOverride ?? isActive
        let effPlaying = isPlayingOverride ?? isPlaying
        let anySyncMode = HandyManager.shared.isStashSyncMode
            || ButtplugManager.shared.isStashSyncMode
            || LoveSpouseManager.shared.isStashSyncMode
        let currentTime = aetherEngine?.currentTime ?? 0
        if effActive && effPlaying {
            guard anySyncMode else { return }
            // Pausing stops the pulse oscillator (device sinks re-send on every tick), so resume restarts it.
            // The playing row always takes the oscillator over: the row before it may report
            // "inactive" only afterwards and must not stop it then.
            StashSyncManagerModifier.syncOwner = aetherEngine
            if !StashSyncManager.shared.isActive { StashSyncManager.shared.start() }
            if HandyManager.shared.isStashSyncMode { HandyManager.shared.play(at: currentTime) }
            if ButtplugManager.shared.isStashSyncMode { ButtplugManager.shared.play(at: currentTime) }
            if LoveSpouseManager.shared.isStashSyncMode { LoveSpouseManager.shared.play(at: currentTime) }
        } else {
            // Paused, or this row left the screen: silence the oscillator (only if this row owns it,
            // so a row losing focus cannot kill the next row's sync).
            if StashSyncManagerModifier.syncOwner == nil || StashSyncManagerModifier.syncOwner === aetherEngine {
                StashSyncManager.shared.stop()
                StashSyncManagerModifier.syncOwner = nil
            }
            guard effActive else { return }
            if HandyManager.shared.isStashSyncMode { HandyManager.shared.pause() }
            if ButtplugManager.shared.isStashSyncMode { ButtplugManager.shared.pause() }
            if LoveSpouseManager.shared.isStashSyncMode { LoveSpouseManager.shared.pause() }
        }
    }

    private func initialSync() {
        guard isActive && (StashSyncManager.shared.isActive
            || HandyManager.shared.isStashSyncMode
            || ButtplugManager.shared.isStashSyncMode
            || LoveSpouseManager.shared.isStashSyncMode) else { return }
        ensureVideoAnalysis()
        // Sync-Signale auf den aktuellen Play/Pause-Stand bringen — ersetzt den
        // früheren zweiten `onChange(of: isActive)`-Block.
        applyStashSyncPlaybackState(isActiveOverride: nil, isPlayingOverride: nil)
    }
    // MARK: - Helper Methods
    
    

    
    private func ensureVideoAnalysis() {
        // The native routes expose an analysis item, the software route does not —
        // `AetherMotionAnalysis` handles both.
        guard let aether = aetherEngine else { return }
        AetherMotionAnalysis.ensure(engine: aether)
    }
    
    private func checkAndStopStashSync() {
        if !HandyManager.shared.isStashSyncMode && 
           !ButtplugManager.shared.isStashSyncMode && 
           !LoveSpouseManager.shared.isStashSyncMode {
            StashSyncManager.shared.stop()
            checkAndStopVideoAnalysis()
        }
    }
    
    private func checkAndStopVideoAnalysis() {
        if !ButtplugManager.shared.isStashSyncMode && !LoveSpouseManager.shared.isStashSyncMode {
            StashVideoSyncManager.shared.stop()
        }
    }
}

#endif
