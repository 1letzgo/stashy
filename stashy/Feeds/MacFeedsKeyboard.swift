//
//  MacFeedsKeyboard.swift
//  stashy
//

import SwiftUI

#if os(macOS)
/// Feeds keys on macOS: ↑ / ↓ previous / next item, ← / → 10 s, space play / pause, M mute.
/// The feed takes keyboard focus when it appears and whenever it is clicked.
struct MacFeedsKeyboard: ViewModifier {
    var isEnabled: Bool
    var onStep: (Int) -> Void
    var onSeek: (Double) -> Void
    var onTogglePlay: () -> Void
    var onToggleMute: () -> Void

    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .focusable()
            .focusEffectDisabled()
            .focused($isFocused)
            .onAppear { isFocused = true }
            .simultaneousGesture(TapGesture().onEnded { isFocused = true })
            .onKeyPress(.downArrow) { handle { onStep(1) } }
            .onKeyPress(.upArrow) { handle { onStep(-1) } }
            .onKeyPress(.rightArrow) { handle { onSeek(10) } }
            .onKeyPress(.leftArrow) { handle { onSeek(-10) } }
            .onKeyPress(.space) { handle { onTogglePlay() } }
            .onKeyPress("m") { handle { onToggleMute() } }
    }

    func handle(_ action: () -> Void) -> KeyPress.Result {
        guard isEnabled else { return .ignored }
        action()
        return .handled
    }
}
#endif
