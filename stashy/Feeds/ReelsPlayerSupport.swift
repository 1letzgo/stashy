#if !os(tvOS)
//
//  ReelsPlayerSupport.swift
//  stashy
//

import SwiftUI
import AVFoundation
import Combine
import AetherEngine

extension Notification.Name {
    static let reelsPauseAllPlayers = Notification.Name("ReelsPauseAllPlayers")
    /// Hard teardown (pause + release item) — used when leaving video modes for Pics.
    static let reelsTeardownAllPlayers = Notification.Name("ReelsTeardownAllPlayers")
    /// Tab-bar (re)select: persist session then remount Feeds via `reelsTabID`.
    static let reelsWillRemount = Notification.Name("ReelsWillRemount")
}

/// Reads the on-screen tab bar overlap without changing SwiftUI safe-area / paging layout.
@MainActor
enum ReelsTabBarLayout {
    /// Avoid walking the VC hierarchy on every SwiftUI body pass (Feeds fill mode).
    private static var cachedOverlap: CGFloat?
    private static var cacheTimestamp: CFAbsoluteTime = 0
    private static let cacheTTL: CFAbsoluteTime = 0.5

    #if os(iOS)
    private static func keyWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        return scene?.keyWindow
            ?? scene?.windows.first(where: \.isKeyWindow)
            ?? scene?.windows.first
    }

    #endif

    static func invalidateCache() {
        cachedOverlap = nil
        cacheTimestamp = 0
    }

    static func topInset() -> CGFloat {
        #if os(macOS)
        return 0
        #else
        keyWindow()?.safeAreaInsets.top ?? 0
        #endif
    }

    static func overlapFromBottom() -> CGFloat {
        #if os(macOS)
        // The sidebar sits beside the content on macOS; nothing overlaps from below.
        return 0
        #else
        let now = CFAbsoluteTimeGetCurrent()
        if let cachedOverlap, now - cacheTimestamp < cacheTTL {
            return cachedOverlap
        }

        guard let window = keyWindow() else { return 0 }

        func tabBar(from vc: UIViewController?) -> UITabBar? {
            guard let vc else { return nil }
            if let tab = vc as? UITabBarController { return tab.tabBar }
            for child in vc.children {
                if let bar = tabBar(from: child) { return bar }
            }
            return tabBar(from: vc.presentedViewController)
        }

        let value: CGFloat
        if let bar = tabBar(from: window.rootViewController),
           !bar.isHidden,
           bar.alpha > 0.01,
           bar.bounds.height > 1 {
            let frameInWindow = bar.convert(bar.bounds, to: window)
            // iPhone Duo stands its bars up along the side: nothing overlaps from below then.
            value = frameInWindow.height > frameInWindow.width
                ? 0
                : max(0, window.bounds.maxY - frameInWindow.minY)
        } else {
            // Fallback before UITabBar is attached: standard bar + home indicator.
            value = 49 + window.safeAreaInsets.bottom
        }

        cachedOverlap = value
        cacheTimestamp = now
        return value
        #endif
    }
}

/// Latest measured size of a view, kept out of SwiftUI state: a resize reports a new size every
/// animation frame, and storing each one in `@State` re-evaluates the whole feed (the device
/// watchdog killed the app over that churn, see `AetherSceneSurface`). Readers are tap handlers
/// and one-shot checks that don't need an invalidation.
final class LiveSizeBox {
    var size: CGSize = .zero
    /// Left edge in the global (window) space: Feeds' tap locations arrive in window
    /// coordinates, so the left / right half is measured from here.
    var minX: CGFloat = 0
    /// Bumped per resize so a delayed follow-up only runs for the latest one.
    var generation = 0
}

/// Bottom chrome heights for immersive video fill (scrubber + tab bar; no capsule bar).
@MainActor
enum ReelsImmersiveChromeLayout {
    /// Video bottom inset so fill ends flush with the scrubber bottom (above tab bar).
    static func videoBottomInset() -> CGFloat {
        ReelsTabBarLayout.overlapFromBottom()
    }
}

/// Everything Feeds can pause / resume centrally. The playback engine is the only
/// implementation.
protocol ReelsPausable: AnyObject {
    func reelsPause()
    func reelsPlay()
    var reelsIsPlaying: Bool { get }
}

enum ReelsPlayerRegistry {
    static let players = NSHashTable<AnyObject>.weakObjects()
    static let lock = NSLock()
    /// When true, Feeds left the visible tab — block deferred `play()` / stream-upgrade races.
    private static var _isSuspended = false

    static var isPlaybackSuspended: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isSuspended
    }

    /// Feeds instances currently on screen, and those that left the screen while Feeds stayed
    /// the selected tab (a pushed detail / image viewer covers them). Tracked per instance
    /// because a remount shows the new instance before the old one disappears.
    private static var visibleFeedInstances = Set<UUID>()
    private static var coveredFeedInstances = Set<UUID>()

    static func noteFeedAppeared(_ id: UUID) {
        lock.lock()
        visibleFeedInstances.insert(id)
        coveredFeedInstances.remove(id)
        lock.unlock()
    }

    /// `covered`: the instance left the screen while Feeds is still the selected tab.
    static func noteFeedDisappeared(_ id: UUID, covered: Bool) {
        lock.lock()
        visibleFeedInstances.remove(id)
        if covered { coveredFeedInstances.insert(id) } else { coveredFeedInstances.remove(id) }
        lock.unlock()
    }

    /// True while every Feeds instance is hidden behind something pushed on top of it. The
    /// deferred kicks, the row watchdog and the background return would otherwise start an
    /// engine nobody sees — and every such play is a main-thread call into the audio stack.
    /// Fails open: with no bookkeeping at all (never appeared) playback stays allowed.
    static var isFeedCovered: Bool {
        lock.lock()
        defer { lock.unlock() }
        return visibleFeedInstances.isEmpty && !coveredFeedInstances.isEmpty
    }

    /// Snapshot of the live registrations (the table is weak, entries can vanish).
    private static func registered() -> [ReelsPausable] {
        lock.lock()
        let all = players.allObjects
        lock.unlock()
        return all.compactMap { $0 as? ReelsPausable }
    }

    static func register(_ player: ReelsPausable) {
        lock.lock()
        players.add(player as AnyObject)
        lock.unlock()
    }

    static func unregister(_ player: ReelsPausable) {
        lock.lock()
        players.remove(player as AnyObject)
        lock.unlock()
    }

    static func pauseAll() {
        for player in registered() {
            player.reelsPause()
        }
    }

    /// Hard stop for tab leave: pause every registered player and reject further `playIfAllowed` until resume.
    static func suspendPlayback() {
        lock.lock()
        _isSuspended = true
        lock.unlock()
        for player in registered() {
            player.reelsPause()
        }
        Task { @MainActor in
            // Back in Feeds already: keep it.
            guard isPlaybackSuspended else { return }
            FeedPreloader.shared.discard()
        }
    }

    static func resumePlayback() {
        lock.lock()
        _isSuspended = false
        lock.unlock()
    }

    /// True while any registered player is actually running — used to tell "the feed never
    /// started" apart from "the user paused it".
    static var hasPlayingPlayer: Bool {
        registered().contains { $0.reelsIsPlaying }
    }

    /// Safe play entry point for Reel rows — no-op while Feeds is backgrounded/suspended.
    static func playIfAllowed(_ engine: AetherSceneEngine?) {
        guard let engine else { return }
        lock.lock()
        let suspended = _isSuspended
        let covered = visibleFeedInstances.isEmpty && !coveredFeedInstances.isEmpty
        lock.unlock()
        guard !suspended, !covered else { return }
        engine.reelsPlay()
    }
}

/// The engine wrapper is `@MainActor`; the registry is not. These hops keep the
/// conformance honest instead of asserting isolation the registry cannot promise.
extension AetherSceneEngine: ReelsPausable {
    nonisolated func reelsPause() {
        AetherReelsBridge.onMain(self) { $0.pause() }
    }

    nonisolated func reelsPlay() {
        AetherReelsBridge.onMain(self) { $0.play() }
    }

    nonisolated var reelsIsPlaying: Bool {
        AetherReelsBridge.readOnMain(self, fallback: false) { $0.isPlaying }
    }
}

/// Route of the active Feeds row, published for the chrome only. Changes once per row / route,
/// never on a per-frame path.
@MainActor
final class ReelsAetherRouteState: ObservableObject {
    static let shared = ReelsAetherRouteState()
    /// True while the active row plays through the engine's software route — no analysis item,
    /// so AI Motion has nothing to analyse.
    @Published var activeRowUsesSoftwareRoute = false
}

enum AetherReelsBridge {
    static func onMain(_ engine: AetherSceneEngine, _ body: @escaping @MainActor (AetherSceneEngine) -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { body(engine) }
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { body(engine) }
            }
        }
    }

    static func readOnMain<T: Sendable>(_ engine: AetherSceneEngine,
                                        fallback: T,
                                        _ body: @MainActor (AetherSceneEngine) -> T) -> T {
        guard Thread.isMainThread else { return fallback }
        return MainActor.assumeIsolated { body(engine) }
    }
}

/// Reels „Session“ state: **RAM only** — survives tab switches / navigation within one app launch, **not** an app restart.
/// One-time cleanup removes legacy `UserDefaults` keys from older builds so nothing persists across relaunch.
///
enum ReelsSessionRAM {
    static let lock = NSLock()
    private static var strings: [String: String] = [:]
    private static var ints: [String: Int] = [:]
    private static var didClearLegacyUserDefaults = false

    static func clearLegacyUserDefaultsIfNeeded() {
        lock.lock()
        let shouldClear = !didClearLegacyUserDefaults
        if shouldClear { didClearLegacyUserDefaults = true }
        lock.unlock()
        guard shouldClear else { return }
        let ud = UserDefaults.standard
        let keys = Array(ud.dictionaryRepresentation().keys)
        for key in keys {
            if key.hasPrefix("reels_last_visible_")
                || key.hasPrefix("reels_session_sort_")
                || key.hasPrefix("reels_session_filter_")
                || key.hasPrefix("reels_session_random_seed_")
                || key.hasPrefix("reels_session_mode_")
                || key.hasPrefix("reels_playback_checkpoint_") {
                ud.removeObject(forKey: key)
            }
        }
    }

    static func string(forKey key: String) -> String? {
        lock.lock()
        let v = strings[key]
        lock.unlock()
        return v
    }

    static func setString(_ value: String?, forKey key: String) {
        lock.lock()
        defer { lock.unlock() }
        if let value, !value.isEmpty { strings[key] = value }
        else { strings.removeValue(forKey: key) }
    }

    static func int(forKey key: String) -> Int {
        lock.lock()
        let v = ints[key] ?? 0
        lock.unlock()
        return v
    }

    static func setInt(_ value: Int, forKey key: String) {
        lock.lock()
        defer { lock.unlock() }
        if value > 0 { ints[key] = value }
        else { ints.removeValue(forKey: key) }
    }

}

#endif
