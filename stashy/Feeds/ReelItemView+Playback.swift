#if !os(tvOS)
//
//  ReelItemView+Playback.swift
//  stashy
//

import SwiftUI
import AVFoundation
import Combine
import AetherEngine

// MARK: - Playback engine (Feeds)

/// Every engine touch point of ``ReelItemView`` lives here.
extension ReelItemView {

    var aetherErrorMessage: String? {
        aetherEngine?.errorMessage
    }

    /// "Playback really moves" — the watchdog's stall check.
    var isPlaybackMoving: Bool {
        aetherEngine?.isPlaying ?? false
    }

    var aetherCurrentTime: Double? {
        aetherEngine?.currentTime
    }

    var aetherDuration: Double? {
        guard let d = aetherEngine?.duration, d > 0, !d.isNaN else { return nil }
        return d
    }

    func aetherPause() {
        aetherEngine?.pause()
    }

    func aetherPlayIfAllowed() {
        // Only the current item ever plays. Several deferred kicks (activation retries, the
        // `playTrigger` follow-up, the watchdog) re-check `isActive` themselves, but not all of
        // them — and a play on a row that is not the current one starts audio nobody sees.
        guard isActive else { return }
        ReelsPlayerRegistry.playIfAllowed(aetherEngine)
    }

    func aetherSetMuted(_ muted: Bool) {
        aetherEngine?.isMuted = muted
    }

    func aetherSetLoops(continuousPlay: Bool) {
        // Segment rows loop at their segment end themselves, rows with a start position back
        // to that start — the engine's own loop would restart at 0.
        aetherEngine?.loopsAtEnd = item.playbackSegment == nil && rowStartTime <= 0 && !continuousPlay
    }

    /// Back to the row's start position (marker segment start / scene Feeds start) and on.
    private func loopToRowStart(on aether: AetherSceneEngine) {
        let start = rowStartTime
        Task { @MainActor in
            await aether.seek(to: start)
            self.playbackActivityTracker.noteSeek(to: start)
            if self.isPlaying && self.isPlaybackActive && !self.isRotating {
                ReelsPlayerRegistry.playIfAllowed(aether)
            }
        }
    }

    /// Scene rows with a start position: the file end loops back to that start (unless
    /// continuous play hands over to the next row, which `onReachedEnd` does as before).
    func handleSceneLoopPoint(force: Bool = false) {
        guard item.playbackSegment == nil, rowStartTime > 0, let aether = aetherEngine else { return }
        guard !TabManager.shared.reelsContinuousPlay else { return }
        guard force || !segmentEndHandled else { return }
        guard !ReelsPlayerRegistry.isPlaybackSuspended, isPlaybackActive, !scrubberState.seeking else { return }
        segmentEndHandled = true
        loopToRowStart(on: aether)
    }

    /// Marker rows: the playhead reached the segment end. Continuous play hands over to the
    /// next row like the end of a file does; otherwise (or on the last row) the segment loops.
    func handlePlaybackSegmentEnd(force: Bool = false) {
        guard item.playbackSegment != nil, let aether = aetherEngine else { return }
        guard force || !segmentEndHandled else { return }
        // Tab leave can race with the end; never restart audio off-Feeds.
        guard !ReelsPlayerRegistry.isPlaybackSuspended, isPlaybackActive, !scrubberState.seeking else { return }
        segmentEndHandled = true

        guard TabManager.shared.reelsContinuousPlay, isPlaying else {
            loopToRowStart(on: aether)
            return
        }
        onVideoEnded()
        // Still the active row on the next pass: there was no next row to move to — loop
        // instead of running on into the rest of the scene.
        DispatchQueue.main.async {
            guard self.isActive, self.aetherEngine === aether else { return }
            self.loopToRowStart(on: aether)
        }
    }

    /// Re-binds the engine callbacks so they capture the current view struct.
    func refreshAetherCallbacks() {
        guard let aether = aetherEngine else { return }
        bindAetherCallbacks(on: aether)
    }

    func cleanupAetherEngine() {
        shutdownScrubPreview()
        guard let aether = aetherEngine else { return }
        if isActive { ReelsAetherRouteState.shared.activeRowUsesSoftwareRoute = false }
        AetherMotionAnalysis.teardown(engine: aether)
        ReelsPlayerRegistry.unregister(aether)
        aether.stop()
        aetherEngine = nil
    }

    /// The engine's time / end-of-item / first-frame callbacks, bound to the current view struct.
    func bindAetherCallbacks(on aether: AetherSceneEngine) {
        aether.loopsAtEnd = engineLoopsAtEnd

        // A (re)load swaps the analysis item in place; re-attach AI Motion and publish the route
        // so the chrome pill can hide itself on the software route.
        aether.onAnalysisItemChanged = { [weak aether] item in
            guard let aether else { return }
            if self.isActive {
                ReelsAetherRouteState.shared.activeRowUsesSoftwareRoute = (item == nil)
            }
            guard item != nil else { return }
            AetherMotionAnalysis.ensure(engine: aether)
        }

        aether.onFirstFrame = {
            self.videoSurfaceReadiness.markFrameReady()
            // It plays after all (slow source): no error over a running video.
            if self.engineErrorMessage != nil { self.engineErrorMessage = nil }
        }

        aether.onReachedEnd = {
            // Tab leave can race with end-of-item; never restart audio off-Feeds.
            // A marker segment that runs to the end of the file ends here instead.
            if self.item.playbackSegment != nil {
                self.handlePlaybackSegmentEnd(force: true)
                return
            }
            // A scene with a Feeds start position loops back to it, not to 0.
            if !TabManager.shared.reelsContinuousPlay, self.rowStartTime > 0 {
                self.handleSceneLoopPoint(force: true)
                return
            }
            guard !ReelsPlayerRegistry.isPlaybackSuspended, self.isPlaying, self.isPlaybackActive else { return }
            self.onVideoEnded()
        }

        aether.onBufferedTime = { self.publishBufferedTime($0) }
        aether.onTime = { [weak aether] time, duration in
            guard let aether else { return }
            // A row that becomes active may have loaded its buffer long before.
            self.publishBufferedTime(aether.bufferedTime)
            if let segment = self.item.playbackSegment?.clamped(toFileDuration: duration > 0 && !duration.isNaN ? duration : nil) {
                // Marker rows: the bar shows the segment (0…length), the engine runs in file time.
                if self.isActive && !self.scrubberState.seeking {
                    self.scrubberState.time = segment.relativeTime(forFile: time)
                }
                if self.isActive, abs(self.scrubberState.duration - segment.length) > 0.01 {
                    self.scrubberState.duration = segment.length
                }
                if time < segment.end - 0.5 {
                    self.segmentEndHandled = false
                } else if time >= segment.end - 0.15 {
                    self.handlePlaybackSegmentEnd()
                }
            } else {
                if self.isActive && !self.scrubberState.seeking {
                    self.scrubberState.time = time
                }

                if self.isActive, duration > 0, !duration.isNaN {
                    self.scrubberState.duration = duration
                }

                // Near-end loop back to the start position, like the engine's own loop does
                // to 0 — avoids passing through the terminal `.ended` state.
                if duration > 1, !duration.isNaN, self.rowStartTime > 0, !TabManager.shared.reelsContinuousPlay {
                    if time < duration - 1 {
                        self.segmentEndHandled = false
                    } else if time >= duration - 0.25 {
                        self.handleSceneLoopPoint()
                    }
                }
            }

            self.syncPlaybackPresentationSize(aether)
            self.syncPlaybackActivityPosition()
            self.noteReelsWatchProgress(playhead: time)
            if self.isPlaybackActive {
                FeedPreloader.shared.currentItemAdvanced(id: self.item.id, engine: aether, next: self.nextPreload)
            }
            if self.isPlaying && self.isPlaybackActive && !self.isRotating {
                self.startPlaybackActivityTrackingIfNeeded()
            }
        }
    }

    /// The loaded stretch for the bar; marker rows show it on their own 0…length axis.
    private func publishBufferedTime(_ buffered: Double) {
        guard isActive else { return }
        if let segment = item.playbackSegment {
            scrubberState.setBuffered(buffered > 0 ? segment.relativeTime(forFile: buffered) : 0)
        } else {
            scrubberState.setBuffered(buffered)
        }
    }

    /// `presentationSize` equivalent: the decoded source size once a frame exists.
    private func syncPlaybackPresentationSize(_ aether: AetherSceneEngine) {
        guard aether.hasFirstFrame, let size = aether.sourceSize else { return }
        guard size.width > 1, size.height > 1 else { return }
        if playbackPresentationSize != size {
            playbackPresentationSize = size
        }
    }
}

#endif
