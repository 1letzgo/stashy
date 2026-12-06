//
//  PendingLoadCheckTests.swift
//  stashyTests
//
//  #22, review N7 / N9: a host load back from its head sniff and a rung switch whose task runs
//  late must not start a load once a stop, a newer host load or another load took over.
//  Covers `PendingLoadCheck` and its use with `FallbackSwitchGate` in
//  `stashy/Playback/PlaybackSourcePolicy.swift` (Foundation only). The engine wiring itself
//  (`AetherSceneEngine.load`, `escalateToFallback`, `stop`) is checked on the device.
//

import Foundation
import Testing
@testable import stashy

@Suite("Loads that waited (#22, N7 / N9)")
struct PendingLoadCheckTests {

    // MARK: Host load behind its sniff (N7)

    @Test func hostLoadGoesOnWhileItIsTheNewest() {
        #expect(PendingLoadCheck.hostLoadMayStart(token: 4, currentToken: 4))
    }

    @Test func hostLoadStopsAfterANewerLoadOrAStop() {
        // `load` and `stop()` both count the token up.
        #expect(!PendingLoadCheck.hostLoadMayStart(token: 4, currentToken: 5))
        #expect(!PendingLoadCheck.hostLoadMayStart(token: Int.max, currentToken: Int.max &+ 1))
    }

    // MARK: Rung switch task (N9)

    @Test func switchStartsWhenNothingCameInBetween() {
        var gate = FallbackSwitchGate()
        let id = gate.begin()!
        #expect(PendingLoadCheck.switchMayStart(switchID: id, inFlight: gate.inFlight,
                                                generation: 7, currentGeneration: 7,
                                                isCancelled: false))
    }

    @Test func switchCancelledByStopStartsNothing() {
        var gate = FallbackSwitchGate()
        let id = gate.begin()!
        // stop(): task cancelled, ladder reset, generation counted up.
        gate.reset()
        #expect(!PendingLoadCheck.switchMayStart(switchID: id, inFlight: gate.inFlight,
                                                 generation: 7, currentGeneration: 8,
                                                 isCancelled: true))
        // Each condition alone already holds it back.
        #expect(!PendingLoadCheck.switchMayStart(switchID: id, inFlight: id,
                                                 generation: 7, currentGeneration: 7,
                                                 isCancelled: true))
        #expect(!PendingLoadCheck.switchMayStart(switchID: id, inFlight: nil,
                                                 generation: 7, currentGeneration: 7,
                                                 isCancelled: false))
        // The late task hands back `.superseded`: nothing reported, nothing started.
        #expect(gate.complete(id, outcome: .superseded) == .none)
        #expect(!gate.isInFlight)
    }

    @Test func switchSupersededByANewerSwitchStartsNothing() {
        var gate = FallbackSwitchGate()
        let first = gate.begin()!
        let second = gate.begin(supersedingHang: true)!
        #expect(!PendingLoadCheck.switchMayStart(switchID: first, inFlight: gate.inFlight,
                                                 generation: 7, currentGeneration: 7,
                                                 isCancelled: false))
        // The stale task leaves the newer switch's gate alone.
        #expect(gate.complete(first, outcome: .superseded) == .none)
        #expect(gate.inFlight == second)
    }

    @Test func switchOvertakenByAnotherLoadClosesItsGateQuietly() {
        // A host load of the same URL (no ladder reset), a reload or a seek reload started
        // between the switch and its task: the switch would replace that load.
        var gate = FallbackSwitchGate()
        let id = gate.begin()!
        #expect(!PendingLoadCheck.switchMayStart(switchID: id, inFlight: gate.inFlight,
                                                 generation: 7, currentGeneration: 8,
                                                 isCancelled: false))
        #expect(gate.complete(id, outcome: .superseded) == .none)
        // The ladder is not stuck behind a switch nobody finishes.
        #expect(!gate.isInFlight)
        #expect(gate.begin() != nil)
    }
}
