//
//  PendingStartSeekTests.swift
//  stashyTests
//
//  Marker tapped while the scene is not loaded yet: the seek must survive the load it waits for
//  and be applied once, the newest tap winning. Covers `PendingStartSeek` in
//  `stashy/Playback/PlaybackSourcePolicy.swift` (Foundation only). The engine wiring itself
//  (`AetherSceneEngine.load` / `performLoad` / `performSeek` / `flushPendingSeekIfNeeded`) and the
//  scene page's `seekTo` are checked on the device.
//

import Foundation
import Testing
@testable import stashy

@Suite("Seeks while a load is running (marker before the scene played)")
struct PendingStartSeekTests {

    // MARK: Start of the waiting load

    @Test("A seek during the head sniff becomes the load's start, not the top")
    func seekDuringSniffIsTheStart() {
        var pending = PendingStartSeek()
        pending.record(754)
        #expect(pending.takeStart(requested: nil) == 754)
    }

    @Test("It wins over the start the load was asked for (resume point)")
    func seekWinsOverResume() {
        var pending = PendingStartSeek()
        pending.record(120)
        #expect(pending.takeStart(requested: 3_000) == 120)
    }

    @Test("Without a seek the requested start stays, nil included")
    func noSeekKeepsRequestedStart() {
        var pending = PendingStartSeek()
        #expect(pending.takeStart(requested: 42) == 42)
        #expect(pending.takeStart(requested: nil) == nil)
    }

    @Test("The last marker tapped while loading wins")
    func lastSeekWins() {
        var pending = PendingStartSeek()
        pending.record(60)
        pending.record(300)
        pending.record(180)
        #expect(pending.takeStart(requested: nil) == 180)
    }

    // MARK: Applied once

    @Test("Taken as the start, it is gone: a later reload or ready does not jump again")
    func startIsUsedOnce() {
        var pending = PendingStartSeek()
        pending.record(90)
        _ = pending.takeStart(requested: nil)
        #expect(pending.takeForReady() == nil)
        #expect(pending.takeStart(requested: 10) == 10)
    }

    @Test("A seek that waited for ready runs once")
    func readySeekRunsOnce() {
        var pending = PendingStartSeek()
        pending.record(512.5)
        #expect(pending.takeForReady() == 512.5)
        #expect(pending.takeForReady() == nil)
    }

    @Test("A new host load or a stop drops it")
    func clearDrops() {
        var pending = PendingStartSeek()
        pending.record(77)
        pending.clear()
        #expect(pending.target == nil)
        #expect(pending.takeStart(requested: 5) == 5)
    }

    @Test("Negative targets clamp to 0, non-finite ones are ignored")
    func sanitizes() {
        var pending = PendingStartSeek()
        pending.record(-3)
        #expect(pending.target == 0)
        pending.record(40)
        pending.record(.nan)
        pending.record(.infinity)
        #expect(pending.target == 40)
    }

    // MARK: Routing

    @Test("During the head sniff every seek waits, even on an ended or transcode session")
    func sniffHoldsEverything() {
        for didEnd in [false, true] {
            for transcode in [false, true] {
                for loading in [false, true] {
                    #expect(PendingStartSeek.route(hostLoadWaiting: true,
                                                   didEnd: didEnd,
                                                   isSequentialTranscode: transcode,
                                                   isLoading: loading) == .holdForLoad)
                }
            }
        }
    }

    @Test("Ended reloads, the progressive transcode reloads, loading waits, ready seeks")
    func routesAfterSniff() {
        #expect(PendingStartSeek.route(hostLoadWaiting: false, didEnd: true,
                                       isSequentialTranscode: true, isLoading: true) == .reloadAfterEnd)
        #expect(PendingStartSeek.route(hostLoadWaiting: false, didEnd: false,
                                       isSequentialTranscode: true, isLoading: true) == .reloadTranscode)
        #expect(PendingStartSeek.route(hostLoadWaiting: false, didEnd: false,
                                       isSequentialTranscode: false, isLoading: true) == .holdForLoad)
        #expect(PendingStartSeek.route(hostLoadWaiting: false, didEnd: false,
                                       isSequentialTranscode: false, isLoading: false) == .engineSeek)
    }

    // MARK: The bug's sequence

    @Test("Marker tapped on the cover, second marker during the sniff: load starts at the second")
    func bugSequence() {
        var pending = PendingStartSeek()
        // Host load begins (page passes the first marker as start, 100 s).
        pending.clear()
        // Second marker during the sniff.
        #expect(PendingStartSeek.route(hostLoadWaiting: true, didEnd: false,
                                       isSequentialTranscode: false, isLoading: true) == .holdForLoad)
        pending.record(400)
        // performLoad: before the fix the parked seek was wiped here and the scene started at 0.
        #expect(pending.takeStart(requested: 100) == 400)
        // Engine ready: nothing left to jump to.
        #expect(pending.takeForReady() == nil)
    }
}
