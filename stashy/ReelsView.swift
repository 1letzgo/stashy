#if !os(tvOS)
//
//  ReelsView.swift
//  stashy
//
//  Created by Daniel Goletz on 13.01.26.
//

import SwiftUI
import AVFoundation
import Combine
import AetherEngine

private extension Notification.Name {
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
    private static let players = NSHashTable<AnyObject>.weakObjects()
    private static let lock = NSLock()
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
    private static let lock = NSLock()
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

struct ReelsViewBody: View {
    /// Images' "Keep Rating Visible" also holds for Feeds › Clips (the same media).
    @AppStorage(ImageBackdropMode.clipsKeepRatingKey) private var keepsClipRatingVisible = false
    @ObservedObject private var appearanceManager = AppearanceManager.shared
    @ObservedObject private var tabManager = TabManager.shared
    @ObservedObject private var configManager = ServerConfigManager.shared
    @ObservedObject var viewModel: StashDBViewModel
    /// Captured at remount time from ``NavigationCoordinator/reelsDeepLink``.
    private let deepLink: ReelsDeepLink
    @EnvironmentObject var coordinator: NavigationCoordinator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(viewModel: StashDBViewModel, deepLink: ReelsDeepLink = .empty) {
        self.viewModel = viewModel
        self.deepLink = deepLink
    }

    @State private var didConsumeDeepLink = false
    /// Deep-link already applied `applySettings` for the new mode; `onChange(reelsMode)` must
    /// not restore the previous Clips session (live chips / default o-counter filter).
    @State private var skipNextReelsModeSessionRestore = false
    @State private var selectedSortOption: StashDBViewModel.SceneSortOption = StashDBViewModel.SceneSortOption(rawValue: TabManager.shared.getReelsDefaultSort(for: .scenes) ?? "") ?? .random
    @State private var selectedFilter: StashDBViewModel.SavedFilter?
    @State private var selectedMarkerFilter: StashDBViewModel.SavedFilter?
    @State private var selectedPerformer: ScenePerformer?
    @State private var selectedTags: [Tag] = []
    @State private var selectedStudio: SceneStudio?
    // Same source as every other embed.
    @State private var isMuted = ScenePlayerMute.initialValue()
    @State private var currentVisibleSceneId: String?
    @State private var showDeleteConfirmation = false
    /// Settings › Design › Editing (formerly a Feeds switch of its own).
    @DeleteActionsShown private var showsDeleteActions
    /// Item behind the optional overlay delete button (scene / preview with files, or clip image).
    @State private var reelsItemToDelete: ReelItemData?
    @State private var reelsMode: ReelsMode = Self.sessionRestoredReelsMode()
    @State private var selectedMarkerSortOption: StashDBViewModel.SceneMarkerSortOption = StashDBViewModel.SceneMarkerSortOption(rawValue: TabManager.shared.getReelsDefaultSort(for: .markers) ?? "") ?? .random
    @StateObject private var reelsClipImageFilters = DetailLinkedImagesFilterModel(
        scope: .reelsClips,
        initialSort: StashDBViewModel.ImageSortOption(rawValue: TabManager.shared.getReelsDefaultSort(for: .clips) ?? "") ?? .random
    )
    /// Same catalog scope as Images 1/row — shared with embedded `ImagesView`.
    @StateObject private var reelsPicsFilters = DetailLinkedImagesFilterModel(
        scope: .catalogRoot,
        initialSort: StashDBViewModel.ImageSortOption(rawValue: TabManager.shared.getReelsDefaultSort(for: .pics) ?? "") ?? .dateDesc
    )
    @StateObject private var reelsPicsViewModel = StashDBViewModel()
    @State private var tagEditorTarget: AITagTarget?
    /// Play state to hand back when the tag editor closes.
    @State private var wasPlayingBeforeTagEditor = false
    /// Item the "+" behind the performer names opens the add-performer picker for.
    @State private var performerPickerItem: ReelItemData?
    @State private var wasPlayingBeforePerformerPicker = false
    @State private var selectedPreviewFilter: StashDBViewModel.SavedFilter?
    @State private var showReelsSceneFilterSheet = false
    /// While the scene-style filter sheet hydrates UI (migration / saved-filter list), ignore preset `onChange` so we do not refetch the Reels timeline.
    @State private var reelsSceneFilterSheetHydrating = false
    /// Same idea for the clips image filter sheet (`catalogPresetRowSelection` updates).
    @State private var reelsClipFilterSheetHydrating = false
    @State private var reelsSceneLiveSheetPresetSelection = ""
    @State private var reelsMarkerLiveSheetPresetSelection = ""
    @State private var reelsPreviewLiveSheetPresetSelection = ""
    @State private var reelsSceneLiveChips = SceneLiveChipRowState()
    @State private var reelsMarkerLiveChips = SceneLiveChipRowState()
    @State private var reelsPreviewLiveChips = SceneLiveChipRowState()
    @State private var reelsStudioPickerOptions: [Studio] = []
    @State private var reelsStudioPickerLoading = false
    @State private var reelsTagPickerOptions: [Tag] = []
    @State private var reelsTagPickerLoading = false
    @State private var reelsGroupPickerOptions: [StashGroup] = []
    @State private var reelsGroupPickerLoading = false
    @State private var reelsSceneLivePresets: [SceneLiveFilterPreset] = SceneLiveFilterPresetStore.loadPresets()
    @State private var reelsScenePresetNameInput = ""
    @State private var showReelsSceneSaveAsAlert = false
    @StateObject private var reelsCriteriaDocument = FilterCriteriaDocument(mode: .scenes, pinsDefaults: true)
    /// stashy+ Verticals: the Scenes feed (`reelsMode == .scenes`) with its own criteria, preset to
    /// portrait. The shared scene document swaps between the two variants; this holds the other one.
    @State private var reelsVerticals = false
    @State private var reelsParkedSceneCriteria: [String: Any] = [:]
    @State private var reelsParkedVerticalCriteria: [String: Any] = [:]
    @State private var reelsParkedSceneFilter: StashDBViewModel.SavedFilter?
    @State private var reelsParkedVerticalFilter: StashDBViewModel.SavedFilter?
    /// Verticals' first visit starts from its own default filter (Settings › Feeds).
    @State private var reelsVerticalsVisited = false
    /// Always sent in Verticals, on top of its filter and criteria.
    private static let verticalsCriteria: [String: Any] = ["orientation": ["value": ["PORTRAIT"]]]
    @StateObject private var reelsMarkerCriteriaDocument = FilterCriteriaDocument(mode: .sceneMarkers, pinsDefaults: true)
    @State private var showReelsSceneRenameAlert = false
    @State private var showReelsSceneDeleteAlert = false
    @State private var isMenuOpen = false
    @State private var menuAutoCloseGeneration = 0
    @State private var isMediaZoomed = false
    @State private var isRotating = false
    /// Width the feed last laid out at; see `handleFeedResize`.
    @State private var feedSizeBox = LiveSizeBox()
    @State private var isUIVisible = true
    /// Section chrome faded out once the user swipes through the feed (on top of `isUIVisible`,
    /// which stays the tap toggle). Stays hidden while watching until a tap; flips only at
    /// gesture start / reveal, never per frame.
    @State private var isChromeScrollHidden = false
    @State private var isUserScrollingReels = false
    /// Snapshot of autoplay when a scroll gesture leaves `.idle` (restore after settle, don't force-play if user had paused).
    @State private var reelsWasPlayingBeforeScrollGesture = true
    @State private var currentItemIsPlaying = true
    @State private var currentItemShowRatingOverlay = false
    @State private var showStashSyncSheet = false
    /// Feeds › Scenes "Add Marker": the scene and the time the button was pressed at.
    @State private var feedsMarkerDraft: FeedsMarkerDraft?
    /// Feeds played when the marker sheet opened and goes on once it closes.
    @State private var resumesAfterMarkerSheet = false
    /// Bumped by a marker created here, so the dots on the time bar follow.
    @State private var feedsMarkerRevision = 0
    /// Bewusst `@State`, **nicht** `@StateObject`: Der Scrubber tickt mit 10 Hz und soll
    /// `ReelsViewBody` nicht neu rendern. Observiert wird nur in ``IsolatedScrubberBar``.
    @State private var scrubberState = ScrubberState()
    /// Where the time bar sits in the tab bar slot (full above it, or inline beside it).
    @ObservedObject private var timeBarAccessory = FeedsScrubberAccessory.shared
    @State private var isInitialized = false
    /// Came back to the foreground under the passcode screen: resume once it is unlocked.
    @State private var resumesAfterUnlock = false
    /// macOS, "Keep playing in background": the feed was playing when its window left the screen
    /// (minimized, hidden, Mac asleep / locked) and goes on once the window is back. Only what
    /// this flag paused is resumed, so a feed that kept playing is never resumed a second time.
    @State private var resumesWhenWindowReturns = false
    /// Set once a remount is announced: this instance is about to be replaced and must not
    /// resume or restart playback in the meantime.
    @State private var isBeingReplaced = false
    /// Items whose file the server never generated — found out by playback failing on them.
    @State private var unplayableItemIds: Set<String> = []
    /// Set when the feed moved on from a dead row by itself. Dropping rows and paging reshuffle
    /// the stack, which runs a programmatic scroll phase; that phase clears the play intent and
    /// only restores what it found *before* — during a skip cascade that is already `false`, so
    /// the surviving row stayed paused. The flag makes the settle resume playback regardless.
    @State private var reelsAutoAdvanceArmed = false
    /// Which saved filter each criteria document was last mirrored from (scenes and previews
    /// share one document). A sync loads the document only when the selection moved on.
    @State private var reelsCriteriaDocumentSourceIds: [ReelsMode: String] = [:]
    /// Items whose file has already been asked about, so the feed asks once per item.
    @State private var mediaProbedItemIds: Set<String> = []
    /// Reentrancy guard: SwiftUI can fire `onAppear` multiple times during tab
    /// remounts before `isInitialized` flips — each pass would re-bootstrap and
    /// reset arrays/players mid-mount (black first cell).
    @State private var isBootstrapping = false
    @State private var playTrigger = 0  // Incremented when first item should autoplay
    /// Identity of this Feeds instance for `ReelsPlayerRegistry`'s on-screen bookkeeping.
    @State private var feedPresenceID = UUID()
    /// Coalesces `activateFeed` delayed play kicks so mode switches don't stack timers.
    @State private var feedActivationGeneration = 0
    /// `reelsListView` is in the hierarchy (not the loading overlay).
    @State private var reelsListMounted = false
    /// Data is ready (or will be) — play only after the list has appeared and settled.
    @State private var pendingFeedActivation = false
    @State private var pendingRestoreId: String? = nil
    @State private var shouldScrollToTopAfterCriterionChange: Bool = false

    // MARK: - Session-persisted sort/filter (per server + mode)
    private static func reelsSessionServerID() -> String {
        ServerConfigManager.shared.activeConfig?.id.uuidString ?? "default"
    }

    private static func reelsSessionModeKey() -> String {
        "reels_session_mode_\(reelsSessionServerID())"
    }

    /// Last Feeds sub-mode for this app launch (survives tab remounts).
    private static func sessionRestoredReelsMode() -> ReelsMode {
        let enabled = TabManager.shared.enabledReelsModes
        if let raw = ReelsSessionRAM.string(forKey: reelsSessionModeKey()),
           let mode = ReelsMode(rawValue: raw),
           enabled.contains(mode.toModeType) {
            return mode
        }
        return ReelsMode(from: enabled.first ?? .scenes)
    }

    private func persistSessionReelsMode(_ mode: ReelsMode? = nil) {
        ReelsSessionRAM.setString((mode ?? reelsMode).rawValue, forKey: Self.reelsSessionModeKey())
    }

    private func reelsSessionSortKey(for mode: ReelsMode) -> String {
        "reels_session_sort_\(Self.reelsSessionServerID())_\(mode.rawValue)"
    }

    private func reelsSessionFilterKey(for mode: ReelsMode) -> String {
        "reels_session_filter_\(Self.reelsSessionServerID())_\(mode.rawValue)"
    }

    private static func reelsSessionPerformerKey() -> String {
        "reels_session_performer_\(reelsSessionServerID())"
    }

    private static func reelsSessionTagsKey() -> String {
        "reels_session_tags_\(reelsSessionServerID())"
    }

    private static func reelsSessionStudioKey() -> String {
        "reels_session_studio_\(reelsSessionServerID())"
    }

    private var hasActiveCriterionOverlay: Bool {
        selectedPerformer != nil || !selectedTags.isEmpty || selectedStudio != nil
    }

    private func persistSessionCriteria() {
        if let performer = selectedPerformer,
           let data = try? JSONEncoder().encode(performer),
           let json = String(data: data, encoding: .utf8) {
            ReelsSessionRAM.setString(json, forKey: Self.reelsSessionPerformerKey())
        } else {
            ReelsSessionRAM.setString(nil, forKey: Self.reelsSessionPerformerKey())
        }
        if selectedTags.isEmpty {
            ReelsSessionRAM.setString(nil, forKey: Self.reelsSessionTagsKey())
        } else if let data = try? JSONEncoder().encode(selectedTags),
                  let json = String(data: data, encoding: .utf8) {
            ReelsSessionRAM.setString(json, forKey: Self.reelsSessionTagsKey())
        }
        if let studio = selectedStudio,
           let data = try? JSONEncoder().encode(studio),
           let json = String(data: data, encoding: .utf8) {
            ReelsSessionRAM.setString(json, forKey: Self.reelsSessionStudioKey())
        } else {
            ReelsSessionRAM.setString(nil, forKey: Self.reelsSessionStudioKey())
        }
    }

    /// Restores performer/tag/studio chips across tab remounts (warm VM keeps lists; criteria live in RAM).
    private func restoreSessionCriteria() {
        if let json = ReelsSessionRAM.string(forKey: Self.reelsSessionPerformerKey()),
           let data = json.data(using: .utf8),
           let performer = try? JSONDecoder().decode(ScenePerformer.self, from: data) {
            selectedPerformer = performer
        } else {
            selectedPerformer = nil
        }
        if let json = ReelsSessionRAM.string(forKey: Self.reelsSessionTagsKey()),
           let data = json.data(using: .utf8),
           let tags = try? JSONDecoder().decode([Tag].self, from: data) {
            selectedTags = tags
        } else {
            selectedTags = []
        }
        if let json = ReelsSessionRAM.string(forKey: Self.reelsSessionStudioKey()),
           let data = json.data(using: .utf8),
           let studio = try? JSONDecoder().decode(SceneStudio.self, from: data) {
            selectedStudio = studio
        } else {
            selectedStudio = nil
        }
    }

    private func sessionSortRaw(for mode: ReelsMode) -> String? {
        ReelsSessionRAM.string(forKey: reelsSessionSortKey(for: mode))
    }

    private func sessionFilterId(for mode: ReelsMode) -> String? {
        ReelsSessionRAM.string(forKey: reelsSessionFilterKey(for: mode))
    }

    private func saveSessionState(for mode: ReelsMode) {
        persistSessionReelsMode(mode)

        // Sort
        let sortRaw: String? = {
            switch mode {
            case .scenes: return selectedSortOption.rawValue
            case .markers: return selectedMarkerSortOption.rawValue
            case .clips: return reelsClipImageFilters.selectedSortOption.rawValue
            case .previews: return selectedSortOption.rawValue
            case .pics: return reelsPicsFilters.selectedSortOption.rawValue
            }
        }()
        if let raw = sortRaw {
            ReelsSessionRAM.setString(raw, forKey: reelsSessionSortKey(for: mode))
        }

        // Filter
        let filterId: String? = {
            switch mode {
            case .scenes:
                return selectedFilter?.id
            case .markers:
                return selectedMarkerFilter?.id
            case .clips:
                return reelsClipImageFilters.selectedFilter?.id
            case .previews:
                return selectedPreviewFilter?.id
            case .pics: return reelsPicsFilters.selectedFilter?.id
            }
        }()
        if let id = filterId, !id.isEmpty {
            ReelsSessionRAM.setString(id, forKey: reelsSessionFilterKey(for: mode))
        } else {
            ReelsSessionRAM.setString(nil, forKey: reelsSessionFilterKey(for: mode))
        }

        persistSessionCriteria()
    }

    /// Re-fetch the active sub-mode with performer/tag overlay and without injecting Settings defaults.
    private func syncFeedToCriterionOverlay(rerollRandom: Bool = false) {
        guard hasActiveCriterionOverlay else { return }
        switch reelsMode {
        case .scenes:
            applySettings(
                sortBy: selectedSortOption,
                sceneFilter: selectedFilter,
                performer: selectedPerformer,
                tags: selectedTags,
                studio: selectedStudio,
                rerollRandom: rerollRandom
            )
        case .markers:
            applySettings(
                markerSortBy: selectedMarkerSortOption,
                markerFilter: selectedMarkerFilter,
                performer: selectedPerformer,
                tags: selectedTags,
                studio: selectedStudio,
                rerollRandom: rerollRandom
            )
        case .clips:
            applySettings(
                clipSortBy: reelsClipImageFilters.selectedSortOption,
                clipFilter: reelsClipImageFilters.selectedFilter,
                performer: selectedPerformer,
                tags: selectedTags,
                studio: selectedStudio,
                rerollRandom: rerollRandom
            )
        case .previews:
            applySettings(
                previewSortBy: selectedSortOption,
                previewFilter: selectedPreviewFilter,
                performer: selectedPerformer,
                tags: selectedTags,
                studio: selectedStudio,
                rerollRandom: rerollRandom
            )
        case .pics:
            applyReelsPicsNavigation(performer: selectedPerformer, tags: selectedTags, studio: selectedStudio)
        }
    }

    /// Saved filter used to decide whether live scene chips may merge into the GraphQL query.
    /// Markers mode saves `SCENE_MARKERS` filters; the sheet is otherwise the same one the
    /// scene and preview modes use.
    private var reelsSheetFilterMode: StashDBViewModel.FilterMode {
        reelsMode == .markers ? .sceneMarkers : .scenes
    }
    private var reelsSheetMarkerSort: StashDBViewModel.SceneMarkerSortOption? {
        reelsMode == .markers ? selectedMarkerSortOption : nil
    }

    private var reelsLiveChipTargetFilter: StashDBViewModel.SavedFilter? {
        switch reelsMode {
        case .scenes: return selectedFilter
        case .markers: return selectedMarkerFilter
        case .previews: return selectedPreviewFilter
        default: return nil
        }
    }

    private var reelsActiveSceneStyleSheetPresetSelection: Binding<String> {
        Binding(
            get: {
                switch reelsMode {
                case .scenes: return reelsSceneLiveSheetPresetSelection
                case .markers: return reelsMarkerLiveSheetPresetSelection
                case .previews: return reelsPreviewLiveSheetPresetSelection
                default: return reelsSceneLiveSheetPresetSelection
                }
            },
            set: { new in
                switch reelsMode {
                case .scenes: reelsSceneLiveSheetPresetSelection = new
                case .markers: reelsMarkerLiveSheetPresetSelection = new
                case .previews: reelsPreviewLiveSheetPresetSelection = new
                default: reelsSceneLiveSheetPresetSelection = new
                }
            }
        )
    }

    private var reelsActiveSheetPresetIdForRead: String {
        switch reelsMode {
        case .scenes: return reelsSceneLiveSheetPresetSelection
        case .markers: return reelsMarkerLiveSheetPresetSelection
        case .previews: return reelsPreviewLiveSheetPresetSelection
        default: return reelsSceneLiveSheetPresetSelection
        }
    }

    private func reelsSetActiveSheetPresetSelection(_ new: String) {
        switch reelsMode {
        case .scenes: reelsSceneLiveSheetPresetSelection = new
        case .markers: reelsMarkerLiveSheetPresetSelection = new
        case .previews: reelsPreviewLiveSheetPresetSelection = new
        default: reelsSceneLiveSheetPresetSelection = new
        }
    }

    /// Performer / Studio / Tag → Feeds: the feed must show exactly the handed criteria.
    /// Quick chips and advanced criteria left over from the session would silently narrow it —
    /// the chips were only reset *after* `applySettings` had already fetched, and the criteria
    /// document was never reset at all. Mirrors `applyReelsPicsNavigation`, which already
    /// enters with Filter = None.
    private func reelsClearSessionFiltersForDeepLink() {
        reelsSceneLiveChips.clearChipsOnly()
        reelsMarkerLiveChips.clearChipsOnly()
        reelsPreviewLiveChips.clearChipsOnly()
        reelsCriteriaDocument.clear()
        reelsMarkerCriteriaDocument.clear()
        reelsClipImageFilters.selectedFilter = nil
        reelsClipImageFilters.catalogPresetRowSelection = ""
        reelsClipImageFilters.clearLiveChipsOnly()
        reelsClipImageFilters.criteriaDocument.clear()
        reelsPicsFilters.selectedFilter = nil
        reelsPicsFilters.catalogPresetRowSelection = ""
        reelsPicsFilters.clearLiveChipsOnly()
        reelsPicsFilters.criteriaDocument.clear()
        // Every mode, not just the one we land on: switching modes later restores
        // `sessionFilterId(for:)`, which would otherwise hand the old filter back.
        for mode in [ReelsMode.scenes, .markers, .clips, .previews, .pics] {
            ReelsSessionRAM.setString(nil, forKey: reelsSessionFilterKey(for: mode))
        }
    }

    private func reelsClearActiveLiveChipsOnly() {
        switch reelsMode {
        case .scenes: reelsSceneLiveChips.clearChipsOnly()
        case .markers: reelsMarkerLiveChips.clearChipsOnly()
        case .previews: reelsPreviewLiveChips.clearChipsOnly()
        default: reelsSceneLiveChips.clearChipsOnly()
        }
    }

    private func reelsLoadStudioPickerOptions() {
        guard !reelsStudioPickerLoading else { return }
        reelsStudioPickerLoading = true
        viewModel.fetchStudiosForLiveFilterPicker(mode: .scenesHasScenes) { list in
            reelsStudioPickerOptions = list
            reelsStudioPickerLoading = false
        }
    }

    private func reelsLoadTagPickerOptions() {
        guard !reelsTagPickerLoading else { return }
        reelsTagPickerLoading = true
        viewModel.fetchTagsForSceneLiveFilterPicker { list in
            reelsTagPickerOptions = list
            reelsTagPickerLoading = false
        }
    }

    private func reelsLoadGroupPickerOptions() {
        guard !reelsGroupPickerLoading else { return }
        reelsGroupPickerLoading = true
        viewModel.fetchGroupsForSceneLiveFilterPicker { list in
            reelsGroupPickerOptions = list
            reelsGroupPickerLoading = false
        }
    }

    /// When the saved filter is not chip-safe, still restore studio / tag / group from the fragment or flat dict.
    private func reelsApplyAuxIdsFromLiveFragment(_ frag: [String: Any]) {
        let f = FilterMapper.sanitize(frag, isMarker: false)
        switch reelsMode {
        case .scenes:
            var c = reelsSceneLiveChips
            c.studioIds = SceneLiveChipFilterSupport.includesIds(fromCriterion: f["studios"])
            c.tagIds = SceneLiveChipFilterSupport.includesIds(fromCriterion: f["tags"])
            c.groupIds = SceneLiveChipFilterSupport.includesIds(fromCriterion: f["groups"])
            reelsSceneLiveChips = c
        case .markers:
            var c = reelsMarkerLiveChips
            c.studioIds = SceneLiveChipFilterSupport.includesIds(fromCriterion: f["studios"])
            c.tagIds = SceneLiveChipFilterSupport.includesIds(fromCriterion: f["tags"])
            c.groupIds = SceneLiveChipFilterSupport.includesIds(fromCriterion: f["groups"])
            reelsMarkerLiveChips = c
        case .previews:
            var c = reelsPreviewLiveChips
            c.studioIds = SceneLiveChipFilterSupport.includesIds(fromCriterion: f["studios"])
            c.tagIds = SceneLiveChipFilterSupport.includesIds(fromCriterion: f["tags"])
            c.groupIds = SceneLiveChipFilterSupport.includesIds(fromCriterion: f["groups"])
            reelsPreviewLiveChips = c
        default:
            break
        }
    }

    /// Keeps only the sheet preset row aligned with the active saved filter.
    /// This is safe on sheet open / saved-filter refresh because it does not overwrite live chips.
    private func reelsSyncFilterSheetPresetRow(for mode: ReelsMode? = nil) {
        let mode = mode ?? reelsMode
        switch mode {
        case .scenes:
            if let f = selectedFilter {
                reelsSceneLiveSheetPresetSelection = SceneLivePresetTag.serverRow(f.id)
            } else {
                reelsSceneLiveSheetPresetSelection = ""
            }
        case .markers:
            if let f = selectedMarkerFilter {
                reelsMarkerLiveSheetPresetSelection = SceneLivePresetTag.serverRow(f.id)
            } else {
                reelsMarkerLiveSheetPresetSelection = ""
            }
        case .previews:
            if let f = selectedPreviewFilter {
                reelsPreviewLiveSheetPresetSelection = SceneLivePresetTag.serverRow(f.id)
            } else {
                reelsPreviewLiveSheetPresetSelection = ""
            }
        case .clips:
            reelsSyncClipCatalogPresetPickerSelection()
        case .pics: break
        }
    }

    private func reelsSyncClipCatalogPresetPickerSelection() {
        reelsClipImageFilters.applyResolvedCatalogPresetPickerRowIfNeeded(viewModel: viewModel)
    }

    /// Keeps filter-sort sheet preset rows and live chips aligned with `@State` selections (e.g. after defaults or session restore).
    /// - Parameter mode: Pass the target sub-mode when syncing from `handleModeChange` so state matches `newValue` even if `reelsMode` lags one tick.
    private func reelsSyncFilterSheetPresetAndLiveChips(for mode: ReelsMode? = nil, savedFilters: [String: StashDBViewModel.SavedFilter]) {
        let mode = mode ?? reelsMode
        reelsSyncFilterSheetPresetRow(for: mode)
        switch mode {
        case .scenes:
            var sceneChips = reelsSceneLiveChips
            sceneChips.syncLiveChipsToMatchSelectedFilter(selectedFilter, savedFilters: savedFilters)
            reelsSceneLiveChips = sceneChips
        case .markers:
            var markerChips = reelsMarkerLiveChips
            markerChips.syncLiveChipsToMatchSelectedFilter(selectedMarkerFilter, savedFilters: savedFilters)
            reelsMarkerLiveChips = markerChips
        case .previews:
            var previewChips = reelsPreviewLiveChips
            previewChips.syncLiveChipsToMatchSelectedFilter(selectedPreviewFilter, savedFilters: savedFilters)
            reelsPreviewLiveChips = previewChips
        case .clips:
            break
        case .pics: break
        }
        reelsLoadCriteriaDocumentIfEmpty(for: mode, savedFilters: savedFilters)
    }

    /// Default and session filters set `selectedFilter` directly, not through the sheet's
    /// selection path, so the mode's criteria document stayed empty: the sheet showed none of
    /// the filter's tags or studios until the filter was picked by hand. Clips never had the
    /// problem because its controller loads the document on every selection. Only an empty
    /// document is filled, so criteria the user edited in this session survive a re-sync.
    private func reelsLoadCriteriaDocumentIfEmpty(for mode: ReelsMode, savedFilters: [String: StashDBViewModel.SavedFilter]) {
        let document: FilterCriteriaDocument
        let filter: StashDBViewModel.SavedFilter?
        switch mode {
        case .scenes: document = reelsCriteriaDocument; filter = selectedFilter
        case .previews: document = reelsCriteriaDocument; filter = selectedPreviewFilter
        case .markers: document = reelsMarkerCriteriaDocument; filter = selectedMarkerFilter
        case .clips, .pics: return
        }
        guard let filter else {
            reelsCriteriaDocumentSourceIds[mode] = nil
            return
        }
        // Reload when the selection changed, or when the document is empty although a filter
        // is selected (a reset or a deep link cleared it after the last mirror).
        guard reelsCriteriaDocumentSourceIds[mode] != filter.id || document.isEmpty else { return }
        // Same rule as the manual pick (`reelsApplyServerSceneSavedFilterForReels`): a filter
        // saved by stashy carries `ui_options.stashy` even when it is a plain server filter
        // (`liveFragment: {}`, no base). Its own criteria are the base then — resolving
        // only `baseSavedFilterId` mirrored nothing for exactly those filters.
        let meta = filter.stashyScenePresetMetadata
        let base = meta?.baseSavedFilterId.flatMap { savedFilters[$0] } ?? filter
        var criteria = base.criteriaObjectFilter()
        for (key, value) in meta?.liveFragment ?? [:] { criteria[key] = value }
        document.load(criteria)
        reelsCriteriaDocumentSourceIds[mode] = filter.id
        AppLog.debug("🎛 Feeds sheet: mirrored filter \(filter.id) (\(filter.name)) mode=\(filter.mode.rawValue) into \(mode) document → raw keys \(document.objectFilter.keys.sorted()) sanitized \(document.sanitizedObjectFilter.keys.sorted()) | filterDict=\(String(describing: filter.filterDict).prefix(300)) | object_filter=\(String(describing: filter.object_filter?.value).prefix(300))")
    }

    /// What a preset stores for the active mode: the criteria document of that mode.
    private func reelsActivePresetLiveFragment() -> [String: Any] {
        switch reelsMode {
        case .markers: return reelsMarkerCriteriaDocument.sanitizedObjectFilter
        default: return reelsCriteriaDocument.sanitizedObjectFilter
        }
    }

    private func reelsMapLiveFragmentToActiveChips(_ frag: [String: Any]) {
        switch reelsMode {
        case .scenes: reelsSceneLiveChips.mapLiveFragmentToChips(frag)
        case .markers: reelsMarkerLiveChips.mapLiveFragmentToChips(frag)
        case .previews: reelsPreviewLiveChips.mapLiveFragmentToChips(frag)
        default: reelsSceneLiveChips.mapLiveFragmentToChips(frag)
        }
    }

    private func reelChipBinding<Value>(_ keyPath: WritableKeyPath<SceneLiveChipRowState, Value>) -> Binding<Value> {
        Binding(
            get: {
                switch reelsMode {
                case .scenes: return reelsSceneLiveChips[keyPath: keyPath]
                case .markers: return reelsMarkerLiveChips[keyPath: keyPath]
                case .previews: return reelsPreviewLiveChips[keyPath: keyPath]
                default: return reelsSceneLiveChips[keyPath: keyPath]
                }
            },
            set: { newValue in
                switch reelsMode {
                case .scenes: reelsSceneLiveChips[keyPath: keyPath] = newValue
                case .markers: reelsMarkerLiveChips[keyPath: keyPath] = newValue
                case .previews: reelsPreviewLiveChips[keyPath: keyPath] = newValue
                default: reelsSceneLiveChips[keyPath: keyPath] = newValue
                }
            }
        )
    }

    private var sortedServerSceneFiltersForReels: [StashDBViewModel.SavedFilter] {
        viewModel.savedFilters.values
            .filter { $0.mode == .scenes }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Reels filter sheet: Szenen- und Vorschau-Modus nutzen Szenenfilter; Marker-Modus `SCENE_MARKERS`.
    private var reelsSceneStyleSheetServerFilters: [StashDBViewModel.SavedFilter] {
        switch reelsMode {
        case .markers:
            return viewModel.savedFilters.values
                .filter { $0.mode == .sceneMarkers }
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .scenes, .previews:
            return sortedServerSceneFiltersForReels
        default:
            return sortedServerSceneFiltersForReels
        }
    }

    private func refetchReelsClipsFromModel(_ vm: StashDBViewModel) {
        let merged = vm.mergeFilterWithCriteria(
            filter: reelsClipImageFilters.selectedFilter,
            performer: selectedPerformer,
            tags: selectedTags,
            studio: selectedStudio,
            mode: .images
        )
        vm.abandonInactiveReelsFeeds(keeping: .clips)
        if let signature = reelsFeedSignature(for: .clips) {
            vm.rememberReelsFeedSignature(signature)
        }
        vm.fetchClips(
            sortBy: reelsClipImageFilters.selectedSortOption,
            filter: merged,
            isInitialLoad: true,
            liveFilter: reelsClipImageFilters.imageLiveFragmentForFetch()
        )
        vm.clearReelsCriterionFrozenSnapshots()
        currentVisibleSceneId = nil
        saveSessionState(for: .clips)
    }

    private func reelsRefreshSceneLivePresets() {
        reelsSceneLivePresets = SceneLiveFilterPresetStore.loadPresets()
    }

    private func changeReelsSceneSortFromSheet(_ new: StashDBViewModel.SceneSortOption) {
        if new == .random && selectedSortOption == .random {
            if reelsMode == .previews {
                viewModel.refreshRandomSeed(for: .previews)
                persistSessionRandomSeed(for: .previews)
            } else {
                viewModel.refreshRandomSeed(for: .scenes)
                persistSessionRandomSeed(for: .scenes)
            }
        }
        selectedSortOption = new
        switch reelsMode {
        case .scenes:
            applySettings(sortBy: new, sceneFilter: selectedFilter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio, sceneLiveRefresh: true)
        case .previews:
            applySettings(previewSortBy: new, previewFilter: selectedPreviewFilter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio, sceneLiveRefresh: true)
        default:
            break
        }
    }

    private func changeReelsMarkerSortFromSheet(_ new: StashDBViewModel.SceneMarkerSortOption) {
        if new == .random && selectedMarkerSortOption == .random {
            viewModel.refreshRandomSeed(for: .markers)
            persistSessionRandomSeed(for: .markers)
        }
        selectedMarkerSortOption = new
        applySettings(markerSortBy: new, markerFilter: selectedMarkerFilter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio, sceneLiveRefresh: true)
    }

    /// Applies what the sheet holds. `appliedFilter` is the filter just picked: the `@State`
    /// assignment made a moment earlier is not readable yet inside the same SwiftUI update, so
    /// reading `selectedFilter` here handed the fetch the *previous* filter — the feed stayed
    /// unfiltered and only came right on the next refetch. The picked value is therefore passed
    /// in rather than read back.
    private func reelsApplySceneLiveFromSheet(appliedFilter: StashDBViewModel.SavedFilter? = nil, filterWasPicked: Bool = false) {
        switch reelsMode {
        case .scenes:
            let filter = filterWasPicked ? appliedFilter : selectedFilter
            applySettings(sortBy: selectedSortOption, sceneFilter: filter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio, clearSceneFilter: filter == nil, sceneLiveRefresh: true)
        case .markers:
            let filter = filterWasPicked ? appliedFilter : selectedMarkerFilter
            applySettings(markerSortBy: selectedMarkerSortOption, markerFilter: filter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio, clearMarkerFilter: filter == nil, sceneLiveRefresh: true)
        case .previews:
            let filter = filterWasPicked ? appliedFilter : selectedPreviewFilter
            applySettings(previewSortBy: selectedSortOption, previewFilter: filter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio, clearPreviewFilter: filter == nil, sceneLiveRefresh: true)
        default:
            break
        }
    }

    private var reelsSceneDeletePresetConfirmationText: String {
        let sel = reelsActiveSheetPresetIdForRead
        if let sid = SceneLivePresetTag.parseServerId(sel),
           let f = viewModel.savedFilters[sid] {
            return tr("hint_remove_arg_from_stash_other", f.name)
        }
        if let ls = SceneLivePresetTag.parseLocalUUIDString(sel),
           let uuid = UUID(uuidString: ls),
           let p = reelsSceneLivePresets.first(where: { $0.id == uuid }) {
            return tr("hint_remove_arg_from_this_device", p.name)
        }
        return tr("hint_remove_this_filter_this_cannot")
    }

    private func reelsSetPrimarySceneishSavedFilter(_ f: StashDBViewModel.SavedFilter?) {
        switch reelsMode {
        case .previews:
            selectedPreviewFilter = f
        case .markers:
            selectedMarkerFilter = f
        default:
            selectedFilter = f
        }
    }

    private func reelsHandleScenePresetSelectionChange(_ newId: String) {
        if newId.isEmpty {
            reelsSetPrimarySceneishSavedFilter(nil)
            reelsClearActiveLiveChipsOnly()
            // "None" must also empty the editor — otherwise the criteria of the filter just
            // deselected keep filtering the feed from the document.
            reelsLoadPresetCriteria([:], base: nil)
            reelsApplySceneLiveFromSheet(appliedFilter: nil, filterWasPicked: true)
            return
        }
        if let sid = SceneLivePresetTag.parseServerId(newId), let f = viewModel.savedFilters[sid] {
            reelsApplyServerSceneSavedFilterForReels(f)
            return
        }
        if let ls = SceneLivePresetTag.parseLocalUUIDString(newId),
           let uuid = UUID(uuidString: ls),
           let preset = reelsSceneLivePresets.first(where: { $0.id == uuid }) {
            reelsApplyLiveScenePresetForReels(preset)
            return
        }
        if let uuid = UUID(uuidString: newId),
           let preset = reelsSceneLivePresets.first(where: { $0.id == uuid }) {
            reelsSetActiveSheetPresetSelection(SceneLivePresetTag.localRow(uuid))
            reelsApplyLiveScenePresetForReels(preset)
        }
    }

    private func reelsApplyLiveScenePresetForReels(_ preset: SceneLiveFilterPreset) {
        let sort = StashDBViewModel.SceneSortOption(rawValue: preset.sortRaw) ?? selectedSortOption
        if sort != selectedSortOption {
            selectedSortOption = sort
        }
        if let fid = preset.baseSavedFilterId, let f = viewModel.savedFilters[fid] {
            reelsSetPrimarySceneishSavedFilter(f)
        } else {
            reelsSetPrimarySceneishSavedFilter(nil)
        }
        if SceneLiveChipFilterSupport.savedFilterSupportsLiveChipEditor(reelsLiveChipTargetFilter) {
            reelsMapLiveFragmentToActiveChips(preset.liveFragment)
        } else {
            reelsClearActiveLiveChipsOnly()
            reelsApplyAuxIdsFromLiveFragment(preset.liveFragment)
        }
        // Preset-Kriterien in das Dokument des aktiven Modus — das ist die einzige Filterfläche.
        let applied = preset.baseSavedFilterId.flatMap { viewModel.savedFilters[$0] }
        reelsLoadPresetCriteria(preset.liveFragment, base: applied)
        reelsApplySceneLiveFromSheet(appliedFilter: applied, filterWasPicked: true)
    }

    /// Spiegelt den gewählten Filter in das Kriterien-Dokument des aktiven Modus: erst die
    /// Kriterien des Server-Filters, darüber das stashy-Fragment des Presets.
    ///
    /// Ohne diese Spiegelung stünde die Sheet leer da, obwohl der Feed gefiltert ist — die
    /// Studios/Tags eines Filters tauchten in ihren Karten nicht auf.
    private func reelsLoadPresetCriteria(_ fragment: [String: Any], base: StashDBViewModel.SavedFilter?) {
        var merged: [String: Any] = base?.criteriaObjectFilter() ?? [:]
        for (key, value) in fragment { merged[key] = value }
        if reelsMode == .markers {
            reelsMarkerCriteriaDocument.load(merged)
        } else {
            reelsCriteriaDocument.load(merged)
        }
        AppLog.debug("🎛 Feeds manual: base \(base?.id ?? "nil") mode=\(base?.mode.rawValue ?? "-") merged keys \(merged.keys.sorted()) docMode=\((reelsMode == .markers ? reelsMarkerCriteriaDocument : reelsCriteriaDocument).mode.rawValue) doc raw keys \((reelsMode == .markers ? reelsMarkerCriteriaDocument : reelsCriteriaDocument).objectFilter.keys.sorted()) | filterDict=\(String(describing: base?.filterDict).prefix(300)) | object_filter=\(String(describing: base?.object_filter?.value).prefix(300))")
    }

    private func reelsApplyServerSceneSavedFilterForReels(_ f: StashDBViewModel.SavedFilter) {
        if let meta = f.stashyScenePresetMetadata {
            if let bid = meta.baseSavedFilterId, let base = viewModel.savedFilters[bid] {
                reelsSetPrimarySceneishSavedFilter(base)
            } else {
                reelsSetPrimarySceneishSavedFilter(nil)
            }
            if SceneLiveChipFilterSupport.savedFilterSupportsLiveChipEditor(reelsLiveChipTargetFilter) {
                reelsMapLiveFragmentToActiveChips(meta.liveFragment)
            } else {
                reelsClearActiveLiveChipsOnly()
                reelsApplyAuxIdsFromLiveFragment(meta.liveFragment)
            }
            if let sr = meta.sortRaw, let parsed = StashDBViewModel.SceneSortOption(rawValue: sr) {
                selectedSortOption = parsed
            }
        } else {
            reelsSetPrimarySceneishSavedFilter(f)
            let sanitizeAsMarker = (f.mode == .sceneMarkers)
            if SceneLiveChipFilterSupport.savedFilterSupportsLiveChipEditor(f), let raw = f.filterDict {
                reelsMapLiveFragmentToActiveChips(raw)
            } else {
                reelsClearActiveLiveChipsOnly()
                let flat: [String: Any]? = {
                    if let raw = f.filterDict { return FilterMapper.sanitize(raw, isMarker: sanitizeAsMarker) }
                    if let obj = f.object_filter, let objDict = obj.value as? [String: Any] {
                        return FilterMapper.sanitize(objDict, isMarker: sanitizeAsMarker)
                    }
                    return nil
                }()
                if let flat { reelsApplyAuxIdsFromLiveFragment(flat) }
            }
        }
        // The picked filter stays the selection, wrapper or not. Resolving it down to its base
        // (nil for a stashy filter without one) made the sheet's row fall back to "None" on the
        // next sync, and that immediately refetched the feed unfiltered. Its criteria are
        // mirrored into the editor on top, so the sheet shows what is filtering.
        reelsLoadPresetCriteria(f.stashyScenePresetMetadata?.liveFragment ?? [:], base: f)
        reelsApplySceneLiveFromSheet(appliedFilter: f, filterWasPicked: true)
    }

    private func reelsSaveSceneLivePresetOverwrite() {
        let sel = reelsActiveSheetPresetIdForRead
        let liveDict = reelsActivePresetLiveFragment()
        if let sid = SceneLivePresetTag.parseServerId(sel) {
            let currentName = viewModel.savedFilters[sid]?.name ?? tr("filter")
            viewModel.saveSceneSavedFilter(
                existingId: sid,
                name: currentName,
                sort: selectedSortOption,
                mode: reelsSheetFilterMode,
                markerSort: reelsSheetMarkerSort,
                baseFilter: reelsLiveChipTargetFilter,
                liveFragment: liveDict
            ) { _ in }
            return
        }
        guard let ls = SceneLivePresetTag.parseLocalUUIDString(sel),
              let uuid = UUID(uuidString: ls),
              let index = reelsSceneLivePresets.firstIndex(where: { $0.id == uuid }) else { return }
        let old = reelsSceneLivePresets[index]
        let updated = SceneLiveFilterPreset(
            id: old.id,
            name: old.name,
            createdAt: old.createdAt,
            sort: selectedSortOption,
            baseSavedFilterId: reelsLiveChipTargetFilter?.id,
            liveFragment: liveDict
        )
        SceneLiveFilterPresetStore.upsert(updated)
        reelsRefreshSceneLivePresets()
    }

    private func reelsSaveSceneLivePresetAs(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        viewModel.saveSceneSavedFilter(
            existingId: nil,
            name: trimmed,
            sort: selectedSortOption,
            mode: reelsSheetFilterMode,
            markerSort: reelsSheetMarkerSort,
            baseFilter: reelsLiveChipTargetFilter,
            liveFragment: reelsActivePresetLiveFragment()
        ) { result in
            if case .success(let saved) = result {
                reelsSetActiveSheetPresetSelection(SceneLivePresetTag.serverRow(saved.id))
                showReelsSceneSaveAsAlert = false
            }
        }
    }

    private func reelsRenameSceneLivePreset(to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let sel = reelsActiveSheetPresetIdForRead
        if let sid = SceneLivePresetTag.parseServerId(sel) {
            viewModel.saveSceneSavedFilter(
                existingId: sid,
                name: trimmed,
                sort: selectedSortOption,
                mode: reelsSheetFilterMode,
                markerSort: reelsSheetMarkerSort,
                baseFilter: reelsLiveChipTargetFilter,
                liveFragment: reelsActivePresetLiveFragment()
            ) { result in
                if case .success = result {
                    showReelsSceneRenameAlert = false
                }
            }
            return
        }
        guard let ls = SceneLivePresetTag.parseLocalUUIDString(sel),
              let uuid = UUID(uuidString: ls),
              let preset = reelsSceneLivePresets.first(where: { $0.id == uuid }) else { return }
        let renamed = preset.renamed(trimmed)
        SceneLiveFilterPresetStore.upsert(renamed)
        reelsRefreshSceneLivePresets()
        showReelsSceneRenameAlert = false
    }

    private func reelsDeleteSceneLivePreset() {
        let sel = reelsActiveSheetPresetIdForRead
        if let sid = SceneLivePresetTag.parseServerId(sel) {
            viewModel.destroySavedSceneFilter(id: sid) { result in
                if case .success = result {
                    if reelsMode == .previews, selectedPreviewFilter?.id == sid {
                        selectedPreviewFilter = nil
                    } else if reelsMode == .markers, selectedMarkerFilter?.id == sid {
                        selectedMarkerFilter = nil
                    } else if selectedFilter?.id == sid {
                        selectedFilter = nil
                    }
                    reelsSetActiveSheetPresetSelection("")
                    showReelsSceneDeleteAlert = false
                    reelsApplySceneLiveFromSheet()
                }
            }
            return
        }
        guard let ls = SceneLivePresetTag.parseLocalUUIDString(sel),
              let uuid = UUID(uuidString: ls) else { return }
        SceneLiveFilterPresetStore.remove(id: uuid)
        reelsRefreshSceneLivePresets()
        reelsSetActiveSheetPresetSelection("")
        showReelsSceneDeleteAlert = false
    }

    /// Maps a ReelsMode to the VM's per-kind random-seed bucket.
    private func seedKind(for mode: ReelsMode) -> StashDBViewModel.RandomSeedKind? {
        switch mode {
        case .scenes: return .scenes
        case .markers: return .markers
        case .clips: return .images   // clips are served via findImages
        case .previews: return .previews
        case .pics: return .images
        }
    }

    private func reelsSessionRandomSeedKey(for mode: ReelsMode) -> String {
        let serverID = ServerConfigManager.shared.activeConfig?.id.uuidString ?? "default"
        return "reels_session_random_seed_\(serverID)_\(mode.rawValue)"
    }

    /// Restore per-mode session seeds so Scenes / Previews / Markers / Clips keep
    /// independent but stable "random" orders across navigation.
    private func restoreSessionRandomSeedIfAvailable() {
        for mode in [ReelsMode.scenes, .markers, .clips, .previews] {
            guard let kind = seedKind(for: mode) else { continue }
            let seed = ReelsSessionRAM.int(forKey: reelsSessionRandomSeedKey(for: mode))
            if seed > 0 {
                viewModel.setRandomSeed(seed, for: kind)
            }
        }
    }

    private func persistSessionRandomSeed(for mode: ReelsMode) {
        guard let kind = seedKind(for: mode) else { return }
        ReelsSessionRAM.setInt(viewModel.getRandomSeed(for: kind), forKey: reelsSessionRandomSeedKey(for: mode))
    }

    private func reelsPositionKey(for mode: ReelsMode) -> String {
        let serverID = ServerConfigManager.shared.activeConfig?.id.uuidString ?? "default"
        return "reels_last_visible_\(serverID)_\(mode.rawValue)"
    }

    private func expectedPrefix(for mode: ReelsMode) -> String? {
        switch mode {
        case .scenes: return "scene"
        case .markers: return "marker"
        case .clips: return "clip"
        case .previews: return "preview"
        case .pics: return nil
        }
    }

    private func savedPosition(for mode: ReelsMode) -> String? {
        ReelsSessionRAM.string(forKey: reelsPositionKey(for: mode))
    }

    private func savePosition(_ id: String, for mode: ReelsMode) {
        ReelsSessionRAM.setString(id, forKey: reelsPositionKey(for: mode))
    }

    private func clearSavedPosition(for mode: ReelsMode) {
        ReelsSessionRAM.setString(nil, forKey: reelsPositionKey(for: mode))
    }

    /// Tab-bar reselect: rebuild Feeds from the first item (not mid-timeline restore).
    private static func reelsRestartFromTopKey() -> String {
        "reels_restart_from_top_\(reelsSessionServerID())"
    }

    private var shouldRestartFeedFromTop: Bool {
        ReelsSessionRAM.string(forKey: Self.reelsRestartFromTopKey()) != nil
    }

    private func markRestartFeedFromTop() {
        ReelsSessionRAM.setString("1", forKey: Self.reelsRestartFromTopKey())
    }

    private func clearRestartFeedFromTopFlag() {
        ReelsSessionRAM.setString(nil, forKey: Self.reelsRestartFromTopKey())
    }

    private func saveCurrentPositionIfPossible(for mode: ReelsMode) {
        // Tab-bar remount asks for a fresh start — don't re-persist the old index.
        guard !shouldRestartFeedFromTop else { return }
        guard let prefix = expectedPrefix(for: mode) else { return }
        guard let id = currentVisibleSceneId, id.hasPrefix("\(prefix)-") else { return }
        savePosition(id, for: mode)
    }

    private func reelsPlaybackCheckpointKey(for mode: ReelsMode) -> String {
        let serverID = ServerConfigManager.shared.activeConfig?.id.uuidString ?? "default"
        return "reels_playback_checkpoint_\(serverID)_\(mode.rawValue)"
    }

    /// Persists `itemId|seconds` so resume can seek only when the same item is still active.
    private func savePlaybackCheckpoint(for mode: ReelsMode) {
        guard !shouldRestartFeedFromTop else {
            ReelsSessionRAM.setString(nil, forKey: reelsPlaybackCheckpointKey(for: mode))
            return
        }
        guard let id = currentVisibleSceneId else {
            ReelsSessionRAM.setString(nil, forKey: reelsPlaybackCheckpointKey(for: mode))
            return
        }
        let time = scrubberState.time
        guard time.isFinite, time > 0.25 else {
            ReelsSessionRAM.setString(nil, forKey: reelsPlaybackCheckpointKey(for: mode))
            return
        }
        ReelsSessionRAM.setString("\(id)|\(time)", forKey: reelsPlaybackCheckpointKey(for: mode))
    }

    /// Applies a matching checkpoint to the scrubber (seek happens via `seekTarget` on the active row).
    private func applySavedPlaybackCheckpointIfMatching() {
        guard let raw = ReelsSessionRAM.string(forKey: reelsPlaybackCheckpointKey(for: reelsMode)),
              let sep = raw.lastIndex(of: "|") else { return }
        let id = String(raw[..<sep])
        let time = Double(raw[raw.index(after: sep)...]) ?? 0
        guard id == currentVisibleSceneId, time.isFinite, time > 0.25 else { return }
        scrubberState.time = time
        scrubberState.seekTarget = time
    }

    private func restorePositionIfAvailable(for mode: ReelsMode, forceIfPrefixMismatch: Bool) {
        let currentPrefix = currentVisibleSceneId?.split(separator: "-").first.map(String.init)
        let expected = expectedPrefix(for: mode)

        if forceIfPrefixMismatch {
            if let expected, currentPrefix == expected { return }
        } else {
            guard currentVisibleSceneId == nil else { return }
        }

        // Keep restore target OUTSIDE of `currentVisibleSceneId`. Setting an ID
        // into `.scrollPosition(id:)` that isn't in the list yet causes SwiftUI
        // to visually stall (black view) until it appears.
        if let saved = savedPosition(for: mode), !saved.isEmpty {
            pendingRestoreId = saved
        }
    }

    private func beginPagedRestoreIfNeeded() {
        guard let targetId = pendingRestoreId ?? currentVisibleSceneId else {
            pendingRestoreId = nil
            return
        }
        // The fallback can hand us the *previous* mode's id (switching markers → clips
        // leaves "marker-…" in `currentVisibleSceneId`). Chasing it pages the new feed
        // forever for something that can never appear in it.
        if let expected = expectedPrefix(for: reelsMode), !targetId.hasPrefix(expected + "-") {
            pendingRestoreId = nil
            return
        }
        // If it's already present, bind selection — clearing `pendingRestoreId` alone
        // left `currentVisibleSceneId` nil after tab remounts (blank Clips feed).
        if currentReelItems.contains(where: { $0.id == targetId }) {
            pendingRestoreId = nil
            currentVisibleSceneId = targetId
            return
        }
        // Restores driven by a *saved* position: all feed types run on seeded random
        // standard filters (`random_<seed>`), so pages stay stable within a session
        // and the target remains findable — a generous chase is safe and correct.
        pendingRestoreId = targetId
        restorePageBudget = Self.maxRestorePages
        continuePagedRestoreIfNeeded()
    }

    /// Pages loaded while chasing a restore target. Prevents an unreachable target
    /// (e.g. saved position without preview/stream after filter change) from paging
    /// through the whole library. Generous: deep saved positions need many pages.
    static let maxRestorePages = 24
    @State private var restorePageBudget: Int = 0

    private func continuePagedRestoreIfNeeded() {
        guard let targetId = pendingRestoreId else { return }

        // Stop when found.
        if currentReelItems.contains(where: { $0.id == targetId }) {
            pendingRestoreId = nil
            return
        }

        // Stop when the chase budget is exhausted — give up on the target so it
        // cannot re-trigger paging on every future items change.
        guard restorePageBudget > 0 else {
            pendingRestoreId = nil
            return
        }

        // Load more until we either find it or run out of pages.
        switch reelsMode {
        case .scenes:
            guard viewModel.hasMoreScenes, !viewModel.isLoadingMoreScenes else { return }
            restorePageBudget -= 1
            viewModel.loadMoreScenes()
        case .markers:
            guard viewModel.hasMoreMarkers, !viewModel.isLoadingMarkers else { return }
            restorePageBudget -= 1
            viewModel.loadMoreMarkers()
        case .clips:
            guard viewModel.hasMoreClips, !viewModel.isLoadingClips else { return }
            restorePageBudget -= 1
            viewModel.loadMoreClips()
        case .previews:
            guard viewModel.hasMorePreviews, !viewModel.isLoadingMorePreviews else { return }
            restorePageBudget -= 1
            viewModel.loadMorePreviews()
        case .pics: break
        }
    }

    // Extracted binding to help the Swift compiler with type-checking
    // Native scroll binding
    private var scrollPositionBinding: Binding<String?> {
        Binding<String?>(
            get: { currentVisibleSceneId },
            set: { newValue in
                if newValue != currentVisibleSceneId {
                    AppLog.debug("🎬 RS: scrollPosition → \(newValue ?? "nil") (was \(currentVisibleSceneId ?? "nil"), scrolling=\(isUserScrollingReels))")
                }
                currentVisibleSceneId = newValue
            }
        )
    }

    /// True while paging may rewrite `scrollPosition` before the snap finishes (defer next row player setup).
    /// Excludes `.tracking` so a touch without drag does not pause the current clip or clear `isPlaybackActive`.
    private func reelsScrollDelaysPagingIdentityDrift(_ phase: ScrollPhase) -> Bool {
        switch phase {
        case .idle, .tracking:
            return false
        case .interacting, .decelerating, .animating:
            return true
        @unknown default:
            return true
        }
    }

    /// Anything that needs the chrome on screen: a menu / overlay in the row, a sheet or an alert.
    private var reelsChromeAutoHideBlocked: Bool {
        isMenuOpen
            || showStashSyncSheet
            || feedsMarkerDraft != nil
            || showReelsSceneFilterSheet
            || reelsClipImageFilters.showFilterSortSheet
            || tagEditorTarget != nil
            || performerPickerItem != nil
            || showDeleteConfirmation
            || showReelsSceneSaveAsAlert
            || showReelsSceneRenameAlert
            || showReelsSceneDeleteAlert
            || reelsClipImageFilters.showSaveAsCatalogPresetAlert
            || reelsClipImageFilters.showRenameCatalogPresetAlert
            || reelsClipImageFilters.showDeleteCatalogPresetAlert
    }

    /// Short-video style: the section chrome fades out when a finger starts paging and stays out
    /// while watching — only a tap on the media (or a menu / sheet / mode switch) brings it back.
    /// Only a user drag (`.interacting`) hides it — auto-advance and the Mac arrow keys animate the
    /// scroll too, and must not hide the chrome. Pics follows `CatalogChromeCollapse` instead.
    /// The tab bar is left alone: toggling it mid-page resizes the feed and drifts `scrollPosition`.
    private func reelsUpdateChromeAutoHide(for phase: ScrollPhase) {
        guard phase == .interacting, reelsMode != .pics, !reelsChromeAutoHideBlocked, !isChromeScrollHidden else { return }
        isChromeScrollHidden = true
    }

    /// Shows the chrome again; returns whether it had been hidden by scrolling.
    @discardableResult
    private func reelsRevealChromeAfterScroll() -> Bool {
        // Pics takes its hidden state from the shared scroll state, which must come back with it.
        if reelsMode == .pics { CatalogChromeCollapse.shared.reveal() }
        guard isChromeScrollHidden else { return false }
        isChromeScrollHidden = false
        return true
    }

    enum ReelsMode: String, CaseIterable {
        case scenes = "Scenes"
        case markers = "Markers"
        case clips = "Clips"
        case previews = "Previews"
        case pics = "Pics"
        
        var icon: String {
            switch self {
            case .scenes: return "film"
            case .markers: return "bookmark.fill"
            case .clips: return "photo.on.rectangle.angled"
            case .previews: return "play.rectangle.on.rectangle.fill"
            case .pics: return "camera.fill"
            }
        }
        
        var toModeType: ReelsModeType {
            switch self {
            case .scenes: return .scenes
            case .markers: return .markers
            case .clips: return .clips
            case .previews: return .previews
            case .pics: return .pics
            }
        }
        
        init(from type: ReelsModeType) {
            switch type {
            case .scenes: self = .scenes
            case .markers: self = .markers
            case .clips: self = .clips
            case .previews: self = .previews
            case .pics: self = .pics
            // Verticals is the Scenes feed with its own (portrait) filter; see `reelsVerticals`.
            case .verticals: self = .scenes
            }
        }
    }

    enum ReelItemData: Identifiable {
        case scene(Scene)
        case marker(SceneMarker)
        case clip(StashImage)
        case preview(Scene)
        
        var id: String {
            switch self {
            case .scene(let s): return "scene-\(s.id)"
            case .marker(let m): return "marker-\(m.id)"
            case .clip(let c): return "clip-\(c.id)"
            case .preview(let s): return "preview-\(s.id)"
            }
        }

        var title: String? {
            func nonEmpty(_ s: String?) -> String? {
                guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
                return t
            }
            func fileNameFromPath(_ path: String?) -> String? {
                guard let p = nonEmpty(path) else { return nil }
                let clean = p.components(separatedBy: "?").first ?? p
                return URL(fileURLWithPath: clean).lastPathComponent
            }

            switch self {
            case .scene(let s):
                if let t = nonEmpty(s.title) { return t }
                // Fallback: use filename if title is missing
                if let name = fileNameFromPath(s.files?.first?.path) { return name }
                if let name = fileNameFromPath(s.paths?.stream) { return name }
                return nil
            case .marker(let m):
                if let t = nonEmpty(m.scene?.title) { return t }
                if let name = fileNameFromPath(m.scene?.files?.first?.path) { return name }
                if let name = fileNameFromPath(m.scene?.paths?.stream) { return name }
                return nil
            case .clip(let c):
                if let t = nonEmpty(c.title) { return t }
                // Fallback: show filename when no title is present
                if let name = fileNameFromPath(c.visual_files?.first?.path) { return name }
                if let name = fileNameFromPath(c.paths?.image) { return name }
                return nil
            case .preview(let s):
                if let t = nonEmpty(s.title) { return t }
                if let name = fileNameFromPath(s.files?.first?.path) { return name }
                if let name = fileNameFromPath(s.paths?.stream) { return name }
                return nil
            }
        }
        
        var performers: [ScenePerformer] {
            switch self {
            case .scene(let s): return s.performers
            case .marker(let m): return m.scene?.performers ?? []
            case .clip(let c): return c.performers?.map { ScenePerformer(id: $0.id, name: $0.name, birthdate: nil, sceneCount: nil, galleryCount: nil, oCounter: nil, updatedAt: nil) } ?? []
            case .preview(let s): return s.performers
            }
        }
        
        var isClip: Bool {
            if case .clip = self { return true }
            return false
        }

        /// What AI Tags and the manual "+" act on. Markers are tagged as themselves —
        /// they carry their own tags in Stash — while previews are just scenes.
        var aiTagTarget: AITagTarget {
            switch self {
            case .scene(let s), .preview(let s): return .scene(s)
            case .marker(let m): return .marker(m)
            case .clip(let c): return .image(c)
            }
        }

        var tags: [Tag] {
            switch self {
            case .scene(let s): return s.tags ?? []
            case .marker(let m):
                var allTags = m.tags ?? []
                if let primary = m.primaryTag {
                    allTags.insert(primary, at: 0)
                }
                return allTags
            case .clip(let c): return c.tags ?? []
            case .preview(let s): return s.tags ?? []
            }
        }
        
        var videoURL: URL? {
            switch self {
            case .scene(let s):
                // The engine plays the original file — no transcode / quality pick.
                return s.aetherVideoURL

            case .marker(let m):
                // The marker's stretch of the original scene, not the generated marker clip:
                // with Stash's default generation settings those are low quality and silent.
                // Same source (local download first) as scene playback.
                return m.scene?.toScene().aetherVideoURL

            case .clip(let c):
                // For clips (images that are videos or animations), the imagePath IS the video path
                return c.imageURL
            case .preview(let s):
                return s.previewURL
            }
        }
        
        var duration: Double? {
            switch self {
            case .scene(let s): return s.duration
            case .marker: return playbackSegment?.length
            case .clip(let c): return c.visual_files?.first?.duration
            case .preview(let s): return s.duration
            }
        }

        /// The stretch of the source file a row plays; nil means "the whole file". Markers play
        /// their segment of the original scene: `seconds` to `end_seconds` when Stash has an end
        /// for them, otherwise a fixed window from the marker on — clamped to the file's length
        /// when that is known.
        var playbackSegment: ReelPlaybackSegment? {
            guard case .marker(let m) = self else { return nil }
            return ReelPlaybackSegment.marker(m)
        }

        /// Poster for the scrub preview when no sprite tile is at hand (markers only).
        var scrubPosterURL: URL? {
            if case .marker(let m) = self { return m.thumbnailURL }
            return nil
        }

        var isPortrait: Bool {
            switch self {
            case .scene(let s): return s.isPortrait
            case .marker(let m):
                if let width = m.scene?.files?.first?.width, let height = m.scene?.files?.first?.height {
                    return height > width
                }
                return false
            case .clip(let c):
                // Metadata width/height can ignore container rotation; prefer caller
                // using the engine's decoded source size when available.
                if let file = c.visual_files?.first {
                    return (file.height ?? 0) > (file.width ?? 0)
                }
                return false
            case .preview(let s): return s.isPortrait
            }
        }

        var rating100: Int? {
            switch self {
            case .scene(let s): return s.rating100
            case .marker(let m): return m.scene?.rating100
            case .clip(let c): return c.rating100
            case .preview(let s): return s.rating100
            }
        }
        
        var oCounter: Int? {
            switch self {
            case .scene(let s): return s.oCounter
            case .marker(let m): return m.scene?.oCounter
            case .clip(let c): return c.o_counter
            case .preview(let s): return s.oCounter
            }
        }
        
        var playCount: Int? {
            switch self {
            case .scene(let s): return s.playCount
            case .marker(let m): return m.playCount
            case .clip: return nil  // Images don't track play count
            case .preview(let s): return s.playCount
            }
        }
        
        var dateString: String? {
            switch self {
            case .scene(let s): return s.date
            case .marker(let m): return m.scene?.date
            case .clip(let c): return c.date
            case .preview(let s): return s.date
            }
        }
        
        var sceneID: String? {
            switch self {
            case .scene(let s): return s.id
            case .marker(let m): return m.scene?.id
            case .clip: return nil  // Clips are images, not scenes
            case .preview(let s): return s.id
            }
        }
        
        var isAnimated: Bool {
            switch self {
            case .clip(let c):
                let ext = c.fileExtension?.uppercased()
                return ext == "GIF" || ext == "WEBP"
            case .scene: return false
            case .marker: return false
            case .preview: return false
            }
        }

        var underlyingScene: Scene? {
            switch self {
            case .scene(let s): return s
            case .marker(let m): return m.scene?.toScene()
            case .clip: return nil
            case .preview(let s): return s
            }
        }

        /// The scene the title opens. A marker's scene carries the marker's time as its
        /// resume point and starts right there, the same way `MarkersView` opens it.
        var titleLinkScene: Scene? {
            switch self {
            case .marker(let m): return m.scene?.toScene().withResumeTime(m.seconds)
            default: return underlyingScene
            }
        }

        /// A marker's own time as the page's explicit start (wins over a mini player that runs
        /// the same scene); nil for everything else.
        var titleLinkStartAt: Double? {
            if case .marker(let m) = self { return m.seconds }
            return nil
        }

        var titleLinkAutoPlays: Bool {
            if case .marker = self { return true }
            return false
        }

        /// The scene the title opens, carrying where Feeds stands right now. Feeds writes the
        /// resume point only every 10 s and not before the scene counts as played, so the
        /// saved one lags (or is missing after a seek while paused). A whole scene with a
        /// live position continues exactly there; markers and segments keep their own start.
        func titleLinkScene(livePosition: Double?) -> Scene? {
            guard case .scene = self, playbackSegment == nil,
                  let position = livePosition, position.isFinite, position > 1 else { return titleLinkScene }
            return titleLinkScene?.withResumeTime(position)
        }

        /// With a live position the page continues playback instead of showing the cover.
        func titleLinkAutoPlays(livePosition: Double?) -> Bool {
            if titleLinkAutoPlays { return true }
            guard case .scene = self, playbackSegment == nil,
                  let position = livePosition, position.isFinite, position > 1 else { return false }
            return true
        }

        /// Rows a scrub still can be decoded for: real video with a stream.
        /// Clips are images and animations have no timeline.
        var supportsScrubPreview: Bool {
            // Animated clips (GIF/WebP) have no video track to decode; video clips do.
            guard !isAnimated else { return false }
            return videoURL != nil
        }

    }

    private var currentReelItems: [ReelItemData] {
        switch reelsMode {
        case .scenes: return viewModel.scenes.map { ReelItemData.scene($0) }
        // Markers play their scene's original, so a marker without a generated file of its own
        // plays like any other; only one without a scene has nothing to play.
        case .markers: return viewModel.sceneMarkers
            .filter { $0.scene != nil }
            .map { ReelItemData.marker($0) }
            .filter { !unplayableItemIds.contains($0.id) }
        case .clips: return viewModel.clips.map { ReelItemData.clip($0) }
        case .previews: return viewModel.previews
            .map { ReelItemData.preview($0) }
            .filter { !unplayableItemIds.contains($0.id) }
        case .pics: return []
        }
    }

    

    private func applyPerformerFilter(_ performer: ScenePerformer) {
        switch reelsMode {
        case .scenes:
            applySettings(sortBy: selectedSortOption, sceneFilter: selectedFilter, performer: performer, tags: selectedTags, studio: selectedStudio)
        case .markers:
            applySettings(markerSortBy: selectedMarkerSortOption, markerFilter: selectedMarkerFilter, performer: performer, tags: selectedTags, studio: selectedStudio)
        case .clips:
            applySettings(clipSortBy: reelsClipImageFilters.selectedSortOption, clipFilter: reelsClipImageFilters.selectedFilter, performer: performer, tags: selectedTags, studio: selectedStudio)
        case .previews:
            applySettings(previewSortBy: selectedSortOption, previewFilter: selectedPreviewFilter, performer: performer, tags: selectedTags, studio: selectedStudio)
        case .pics:
            selectedPerformer = performer
            selectedTags = []
            reelsPicsFilters.liveFilterTagIds = []
            reelsPicsViewModel.imagePerformerIdFilter = performer.id
            reelsPicsFilters.suppressSettingsDefaultFilter = true
            reelsPicsFilters.selectedFilter = nil
            reelsPicsFilters.catalogPresetRowSelection = ""
            reelsPicsViewModel.currentImageFilter = nil
            reelsPicsApplyHandedCriteria(onTopOf: nil)
            persistSessionCriteria()
            reelsPicsFilters.refetchImages(viewModel: reelsPicsViewModel, initial: true)
        }
    }

    /// Takes a tag off the item itself (not off the filter). A marker's primary tag is
    /// a separate field in Stash and is left alone.
    private func removeTag(_ tag: Tag, from target: AITagTarget) {
        guard tag.id != target.primaryTagId else { return }
        let remaining = target.tags.filter { $0.id != tag.id }
        Task {
            let success = await AITagSuggestionManager.shared.write(tags: remaining, to: target)
            if success {
                HapticManager.success()
                ToastManager.shared.show(tr("removed_arg", tag.name))
            } else {
                HapticManager.error()
                ToastManager.shared.show(tr("error_remove_tag"), icon: "exclamationmark.triangle.fill", style: .error)
            }
        }
    }

    /// Performers the item was fetched with, or `nil` when its list didn't load them. A list
    /// fetched without performers must never be written back — that would drop everyone
    /// already on the item.
    private func knownPerformers(of item: ReelItemData) -> [ScenePerformer]? {
        switch item {
        case .scene(let s), .preview(let s): return s.performers
        case .marker(let m): return m.scene?.performers
        case .clip(let c): return c.performers?.map { $0.toScenePerformer() }
        }
    }

    /// Feeds "+" behind the performer names opens the scene-detail performer editor.
    private func openPerformerEditor(for item: ReelItemData) {
        let isClip: Bool = { if case .clip = item { return true }; return false }()
        guard knownPerformers(of: item) != nil, isClip || item.sceneID != nil else {
            HapticManager.error()
            ToastManager.shared.show(tr("error_load_performers"), icon: "exclamationmark.triangle.fill", style: .error)
            return
        }
        performerPickerItem = item
    }

    /// The editor already wrote the server (scene / a marker's parent scene via
    /// `sceneUpdate`, a clip via `imageUpdate`); this mirrors it into every feed copy.
    private func applyEditedPerformers(_ performers: [ScenePerformer], to item: ReelItemData) {
        if case .clip(let image) = item {
            let galleryPerformers = performers.map { $0.toGalleryPerformer() }
            patchClipPerformers(imageId: image.id, performers: galleryPerformers)
            StashImage.postPerformersUpdated(imageId: image.id, performers: galleryPerformers)
        } else if let sceneId = item.sceneID {
            patchScenePerformers(sceneId: sceneId, performers: performers)
        }
        HapticManager.success()
        ToastManager.shared.show(tr("performers_updated"))
    }

    /// Clips are images: their editor writes `imageUpdate` instead of the scene mutation.
    private func clipPerformerSaver(for item: ReelItemData) -> (([String], @escaping (Bool) -> Void) -> Void)? {
        guard case .clip(let image) = item else { return nil }
        let viewModel = viewModel
        return { ids, done in
            viewModel.updateImagePerformers(imageId: image.id, performerIds: ids, completion: done)
        }
    }

    /// Every feed copy of the scene (Scenes, Previews, markers on it) gets the new list.
    private func patchScenePerformers(sceneId: String, performers: [ScenePerformer]) {
        if let idx = viewModel.scenes.firstIndex(where: { $0.id == sceneId }) {
            viewModel.scenes[idx] = viewModel.scenes[idx].withPerformers(performers)
        }
        if let idx = viewModel.previews.firstIndex(where: { $0.id == sceneId }) {
            viewModel.previews[idx] = viewModel.previews[idx].withPerformers(performers)
        }
        for idx in viewModel.sceneMarkers.indices {
            if let markerScene = viewModel.sceneMarkers[idx].scene, markerScene.id == sceneId {
                viewModel.sceneMarkers[idx] = viewModel.sceneMarkers[idx].withScene(markerScene.withPerformers(performers))
            }
        }
    }

    private func patchClipPerformers(imageId: String, performers: [GalleryPerformer]) {
        guard let idx = viewModel.clips.firstIndex(where: { $0.id == imageId }) else { return }
        var image = viewModel.clips[idx]
        image.performers = performers
        viewModel.clips[idx] = image
    }

    private func applyTagsChange(_ newTags: [Tag]) {
        switch reelsMode {
        case .scenes:
            applySettings(sortBy: selectedSortOption, sceneFilter: selectedFilter, performer: selectedPerformer, tags: newTags, studio: selectedStudio)
        case .markers:
            applySettings(markerSortBy: selectedMarkerSortOption, markerFilter: selectedMarkerFilter, performer: selectedPerformer, tags: newTags, studio: selectedStudio)
        case .clips:
            applySettings(clipSortBy: reelsClipImageFilters.selectedSortOption, clipFilter: reelsClipImageFilters.selectedFilter, performer: selectedPerformer, tags: newTags, studio: selectedStudio)
        case .previews:
            applySettings(previewSortBy: selectedSortOption, previewFilter: selectedPreviewFilter, performer: selectedPerformer, tags: newTags, studio: selectedStudio)
        case .pics:
            selectedTags = newTags
            reelsPicsFilters.liveFilterTagIds = newTags.map(\.id)
            if newTags.isEmpty && selectedPerformer == nil && selectedStudio == nil {
                reelsPicsRestoreDefaultFilterAfterDeepLinkIfNeeded()
            } else {
                reelsPicsFilters.suppressSettingsDefaultFilter = true
                reelsPicsFilters.selectedFilter = nil
                reelsPicsFilters.catalogPresetRowSelection = ""
                reelsPicsViewModel.currentImageFilter = nil
            }
            reelsPicsApplyHandedCriteria(onTopOf: reelsPicsFilters.selectedFilter)
            persistSessionCriteria()
            reelsPicsFilters.refetchImages(viewModel: reelsPicsViewModel, initial: true)
        }
    }

    private func applyClearPerformerOnly() {
        switch reelsMode {
        case .scenes:
            applySettings(sortBy: selectedSortOption, sceneFilter: selectedFilter, performer: nil, tags: selectedTags, studio: selectedStudio)
        case .markers:
            applySettings(markerSortBy: selectedMarkerSortOption, markerFilter: selectedMarkerFilter, performer: nil, tags: selectedTags, studio: selectedStudio)
        case .clips:
            applySettings(clipSortBy: reelsClipImageFilters.selectedSortOption, clipFilter: reelsClipImageFilters.selectedFilter, performer: nil, tags: selectedTags, studio: selectedStudio)
        case .previews:
            applySettings(previewSortBy: selectedSortOption, previewFilter: selectedPreviewFilter, performer: nil, tags: selectedTags, studio: selectedStudio)
        case .pics:
            selectedPerformer = nil
            reelsPicsViewModel.imagePerformerIdFilter = nil
            if selectedTags.isEmpty && selectedStudio == nil {
                reelsPicsRestoreDefaultFilterAfterDeepLinkIfNeeded()
            }
            persistSessionCriteria()
            reelsPicsFilters.refetchImages(viewModel: reelsPicsViewModel, initial: true)
        }
    }

    private func applyClearStudioOnly() {
        switch reelsMode {
        case .scenes:
            applySettings(sortBy: selectedSortOption, sceneFilter: selectedFilter, performer: selectedPerformer, tags: selectedTags, studio: nil)
        case .markers:
            applySettings(markerSortBy: selectedMarkerSortOption, markerFilter: selectedMarkerFilter, performer: selectedPerformer, tags: selectedTags, studio: nil)
        case .clips:
            applySettings(clipSortBy: reelsClipImageFilters.selectedSortOption, clipFilter: reelsClipImageFilters.selectedFilter, performer: selectedPerformer, tags: selectedTags, studio: nil)
        case .previews:
            applySettings(previewSortBy: selectedSortOption, previewFilter: selectedPreviewFilter, performer: selectedPerformer, tags: selectedTags, studio: nil)
        case .pics:
            selectedStudio = nil
            reelsPicsFilters.liveFilterStudioIds = []
            if selectedTags.isEmpty && selectedPerformer == nil {
                reelsPicsRestoreDefaultFilterAfterDeepLinkIfNeeded()
            }
            reelsPicsApplyHandedCriteria(onTopOf: reelsPicsFilters.selectedFilter)
            persistSessionCriteria()
            reelsPicsFilters.refetchImages(viewModel: reelsPicsViewModel, initial: true)
        }
    }

    private func reelsFeedKind(for mode: ReelsMode) -> StashDBViewModel.ReelsFeedKind? {
        switch mode {
        case .scenes: return .scenes
        case .markers: return .markers
        case .clips: return .clips
        case .previews: return .previews
        case .pics: return nil
        }
    }

    /// Fragment mirrored from the selected saved filter, with the criteria editor on top.
    private func reelsSceneLive(_ base: [String: Any]?) -> [String: Any]? {
        reelsCriteriaDocument.layered(over: base ?? [:])
    }

    /// The Scenes feed's criteria; in Verticals the portrait criterion is always added on top,
    /// whatever filter or criteria the user picked there.
    private func reelsSceneFeedLive(_ base: [String: Any]?) -> [String: Any]? {
        var live = reelsSceneLive(base) ?? [:]
        if reelsVerticals { live.merge(Self.verticalsCriteria) { _, forced in forced } }
        return live.isEmpty ? nil : live
    }

    /// Marker counterpart of ``reelsSceneLive(_:)``. The chips are scene-level criteria and go
    /// under `scene_filter`; the marker criteria editor's entries stay top-level (marker fields).
    private func reelsMarkerLive(_ base: [String: Any]?) -> [String: Any]? {
        let chips = base ?? [:]
        return reelsMarkerCriteriaDocument.layered(over: chips.isEmpty ? [:] : ["scene_filter": chips])
    }

    /// Criteria identity for the given mode — used to skip a page-1 refetch when the VM list is still valid.
    private func reelsFeedSignature(for mode: ReelsMode) -> StashDBViewModel.ReelsFeedSignature? {
        guard let kind = reelsFeedKind(for: mode) else { return nil }
        switch mode {
        case .scenes:
            return viewModel.makeReelsFeedSignature(
                kind: kind,
                // For You sends "random" to the server, but it is a different list: keyed on its
                // own name, or switching Random → For You kept the random feed.
                sortField: selectedSortOption == .forYou ? CatalogQuickSortCatalog.forYouField : selectedSortOption.sortField,
                direction: selectedSortOption.direction,
                filterId: selectedFilter?.id,
                liveFilter: reelsSceneFeedLive(reelsSceneLiveChips.effectiveLiveFilter(for: selectedFilter)),
                performerId: selectedPerformer?.id,
                tagIds: selectedTags.map(\.id),
                studioId: selectedStudio?.id
            )
        case .markers:
            return viewModel.makeReelsFeedSignature(
                kind: kind,
                sortField: selectedMarkerSortOption.sortField,
                direction: selectedMarkerSortOption.direction,
                filterId: selectedMarkerFilter?.id,
                liveFilter: reelsMarkerLive(reelsMarkerLiveChips.effectiveLiveFilter(for: selectedMarkerFilter)),
                performerId: selectedPerformer?.id,
                tagIds: selectedTags.map(\.id),
                studioId: selectedStudio?.id
            )
        case .clips:
            return viewModel.makeReelsFeedSignature(
                kind: kind,
                sortField: reelsClipImageFilters.selectedSortOption.sortField,
                direction: reelsClipImageFilters.selectedSortOption.direction,
                filterId: reelsClipImageFilters.selectedFilter?.id,
                liveFilter: reelsClipImageFilters.imageLiveFragmentForFetch(),
                performerId: selectedPerformer?.id,
                tagIds: selectedTags.map(\.id),
                studioId: selectedStudio?.id
            )
        case .previews:
            return viewModel.makeReelsFeedSignature(
                kind: kind,
                sortField: selectedSortOption.sortField,
                direction: selectedSortOption.direction,
                filterId: selectedPreviewFilter?.id,
                liveFilter: reelsSceneLive(reelsPreviewLiveChips.effectiveLiveFilter(for: selectedPreviewFilter)),
                performerId: selectedPerformer?.id,
                tagIds: selectedTags.map(\.id),
                studioId: selectedStudio?.id
            )
        case .pics:
            return nil
        }
    }

    private func isWarmFeed(for mode: ReelsMode) -> Bool {
        guard let kind = reelsFeedKind(for: mode),
              let signature = reelsFeedSignature(for: mode) else { return false }
        return viewModel.hasWarmReelsFeed(kind, signature: signature)
    }

    /// Queue play until GraphQL page-1 is in and `reelsListView` is actually on screen.
    /// Calling this while the loading overlay is up wastes `playTrigger` (no rows exist yet).
    private func activateFeed() {
        requestFeedActivation()
    }

    private func requestFeedActivation() {
        guard reelsMode != .pics else { return }
        guard coordinator.selectedTab == .reels else { return }
        pendingFeedActivation = true
        guard !isFeedLoading, !isListEmpty else { return }
        autoSelectFirstItem(bumpPlay: false)
        guard reelsListMounted else { return }
        activateFeedAfterListSettles()
    }

    /// First paint of a mode remounts the list; paging emits `.animating` after this frame.
    /// Kick on the next runloop, then again after layout/paging has had time to go idle.
    private func activateFeedAfterListSettles() {
        guard reelsMode != .pics else { return }
        guard !isFeedLoading, !isListEmpty else { return }
        feedActivationGeneration += 1
        let generation = feedActivationGeneration
        let kick = {
            guard generation == self.feedActivationGeneration else { return }
            guard self.coordinator.selectedTab == .reels, self.reelsMode != .pics else { return }
            guard !self.isFeedLoading, !self.isListEmpty else { return }
            // Die drei gestaffelten Kicks sind Retries, falls der erste vor dem Layout läuft —
            // nicht drei Aktivierungen. Sie müssen feuern, solange der Feed *nicht* angelaufen
            // ist (sonst bleibt der Tab schwarz); sobald etwas spielt, würden sie nur noch eine
            // frisch getippte User-Pause überschreiben.
            // "Something is already playing" is only a reason to stand down when that
            // something belongs to the mode we are activating. Coming from another feed
            // (pics → previews → clips) a player of the *previous* mode can still report
            // .playing, and taking the shortcut there left the new feed's first item
            // black and unselected.
            let visibleBelongsToMode: Bool = {
                guard let id = self.currentVisibleSceneId,
                      let prefix = self.expectedPrefix(for: self.reelsMode) else { return false }
                return id.hasPrefix(prefix + "-")
            }()
            guard !(ReelsPlayerRegistry.hasPlayingPlayer && visibleBelongsToMode) else {
                self.pendingFeedActivation = false
                return
            }
            self.isUserScrollingReels = false
            self.currentItemIsPlaying = true
            self.reelsWasPlayingBeforeScrollGesture = true
            ReelsPlayerRegistry.resumePlayback()
            self.autoSelectFirstItem(bumpPlay: false)
            self.playTrigger += 1
            self.pendingFeedActivation = false
        }
        DispatchQueue.main.async(execute: kick)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55, execute: kick)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.25, execute: kick)
    }

    /// After clearing a Feeds deep-link, allow Settings default filter again.
    /// Pics fetches its criteria only from the image model's criteria document — the old
    /// `liveFilterTagIds` / `liveFilterStudioIds` chips no longer reach the query, so a tag or
    /// studio handed to Pics was silently dropped. The document is rebuilt from `base` (the
    /// filter Pics starts from) with the handed tags / studio on top; with nothing handed it is
    /// cleared so the fetch falls back to the plain base filter. The performer still travels via
    /// `imagePerformerIdFilter`.
    private func reelsPicsApplyHandedCriteria(onTopOf base: StashDBViewModel.SavedFilter?) {
        let document = reelsPicsFilters.criteriaDocument
        guard !selectedTags.isEmpty || selectedStudio != nil else {
            document.clear()
            return
        }
        document.load(base?.criteriaObjectFilter() ?? [:])
        if !selectedTags.isEmpty {
            document.setCriterion(key: "tags", value: ["modifier": "INCLUDES", "value": selectedTags.map(\.id), "depth": 0])
        }
        if let studio = selectedStudio {
            document.setCriterion(key: "studios", value: ["modifier": "INCLUDES", "value": [studio.id], "depth": StudioCountsStore.contentDepth])
        }
    }

    private func reelsPicsRestoreDefaultFilterAfterDeepLinkIfNeeded() {
        guard reelsPicsFilters.suppressSettingsDefaultFilter else { return }
        reelsPicsFilters.suppressSettingsDefaultFilter = false
        if reelsPicsFilters.selectedFilter == nil,
           let defId = TabManager.shared.getDefaultFilterId(for: .images) {
            let filter = viewModel.savedFilters[defId] ?? reelsPicsViewModel.savedFilters[defId]
            reelsPicsFilters.selectedFilter = filter
            if let filter {
                reelsPicsFilters.catalogPresetRowSelection = ListLivePresetTag.serverRow(filter.id)
            }
        }
        saveSessionState(for: .pics)
    }

    private func applySettings(sortBy: StashDBViewModel.SceneSortOption? = nil, markerSortBy: StashDBViewModel.SceneMarkerSortOption? = nil, clipSortBy: StashDBViewModel.ImageSortOption? = nil, previewSortBy: StashDBViewModel.SceneSortOption? = nil, sceneFilter: StashDBViewModel.SavedFilter? = nil, markerFilter: StashDBViewModel.SavedFilter? = nil, clipFilter: StashDBViewModel.SavedFilter? = nil, previewFilter: StashDBViewModel.SavedFilter? = nil, performer: ScenePerformer? = nil, tags: [Tag] = [], studio: SceneStudio? = nil, mode: ReelsMode? = nil, clearClipFilter: Bool = false, clearSceneFilter: Bool = false, clearMarkerFilter: Bool = false, clearPreviewFilter: Bool = false, rerollRandom: Bool = false, sceneLiveRefresh: Bool = false, clipImageLiveRefresh: Bool = false, stripLiveChips: Bool = false) {
        let priorMode = reelsMode
        let currentMode = mode ?? reelsMode
        if let providedMode = mode {
            reelsMode = providedMode
        }
        if let m = mode, m != priorMode {
            viewModel.clearReelsCriterionFrozenSnapshots()
        }

        let resolvedClipFilter: StashDBViewModel.SavedFilter?
        if clearClipFilter {
            resolvedClipFilter = nil
        } else if clipFilter != nil {
            resolvedClipFilter = clipFilter
        } else {
            resolvedClipFilter = reelsClipImageFilters.selectedFilter
        }

        let resolvedSceneFilterEarly: StashDBViewModel.SavedFilter?
        if clearSceneFilter {
            resolvedSceneFilterEarly = nil
        } else if sceneFilter != nil {
            resolvedSceneFilterEarly = sceneFilter
        } else {
            resolvedSceneFilterEarly = selectedFilter
        }

        let resolvedMarkerFilterEarly: StashDBViewModel.SavedFilter?
        if clearMarkerFilter {
            resolvedMarkerFilterEarly = nil
        } else if markerFilter != nil {
            resolvedMarkerFilterEarly = markerFilter
        } else {
            resolvedMarkerFilterEarly = selectedMarkerFilter
        }

        let resolvedPreviewFilterEarly: StashDBViewModel.SavedFilter?
        if clearPreviewFilter {
            resolvedPreviewFilterEarly = nil
        } else if previewFilter != nil {
            resolvedPreviewFilterEarly = previewFilter
        } else {
            resolvedPreviewFilterEarly = selectedPreviewFilter
        }

        // User explicitly changed sort or saved filter → new timeline; drop frozen main feed.
        let sortMutated =
            (sortBy != nil && sortBy != selectedSortOption) ||
            (markerSortBy != nil && markerSortBy != selectedMarkerSortOption) ||
            (clipSortBy != nil && clipSortBy != reelsClipImageFilters.selectedSortOption) ||
            (previewSortBy != nil && previewSortBy != selectedSortOption)
        let sceneSavedFilterMutated = resolvedSceneFilterEarly?.id != selectedFilter?.id
        let markerSavedFilterMutated = resolvedMarkerFilterEarly?.id != selectedMarkerFilter?.id
        let clipSavedFilterMutated = resolvedClipFilter?.id != reelsClipImageFilters.selectedFilter?.id
        let previewSavedFilterMutated = resolvedPreviewFilterEarly?.id != selectedPreviewFilter?.id
        let timelineMutated = sortMutated || sceneSavedFilterMutated || markerSavedFilterMutated || clipSavedFilterMutated || previewSavedFilterMutated || sceneLiveRefresh || clipImageLiveRefresh
        if timelineMutated {
            viewModel.clearReelsCriterionFrozenSnapshots()
            // A new sort / filter / criteria set is a new timeline: start at its first item.
            // Otherwise the session position (still present in the new results) was restored
            // and the feed looked as if the new criteria had not been applied at all.
            clearSavedPosition(for: currentMode)
            pendingRestoreId = nil
            currentVisibleSceneId = nil
            shouldScrollToTopAfterCriterionChange = true
        }

        let hadCriterionOverlay = selectedPerformer != nil || !selectedTags.isEmpty || selectedStudio != nil
        let willCriterionOverlay = performer != nil || !tags.isEmpty || studio != nil

        var usedFrozenRestore = false
        if hadCriterionOverlay && !willCriterionOverlay && !timelineMutated {
            pendingRestoreId = nil
            switch currentMode {
            case .clips:
                if let vid = viewModel.restoreReelsFrozenClipsIfAvailable() {
                    usedFrozenRestore = true
                    currentVisibleSceneId = vid
                }
            case .scenes:
                if let vid = viewModel.restoreReelsFrozenScenesIfAvailable() {
                    usedFrozenRestore = true
                    currentVisibleSceneId = vid
                }
            case .markers:
                if let vid = viewModel.restoreReelsFrozenMarkersIfAvailable() {
                    usedFrozenRestore = true
                    currentVisibleSceneId = vid
                }
            case .previews:
                if let vid = viewModel.restoreReelsFrozenPreviewsIfAvailable() {
                    usedFrozenRestore = true
                    currentVisibleSceneId = vid
                }
            case .pics: break
            }
        }

        if !hadCriterionOverlay && willCriterionOverlay && !timelineMutated {
            switch currentMode {
            case .clips:
                viewModel.takeReelsFrozenClipsSnapshot(visibleItemId: currentVisibleSceneId)
            case .scenes:
                viewModel.takeReelsFrozenScenesSnapshot(visibleItemId: currentVisibleSceneId)
            case .markers:
                viewModel.takeReelsFrozenMarkersSnapshot(visibleItemId: currentVisibleSceneId)
            case .previews:
                viewModel.takeReelsFrozenPreviewsSnapshot(visibleItemId: currentVisibleSceneId)
            case .pics: break
            }
            // Entering a criterion overlay (performer/tags/studio) should start at the top of the
            // newly filtered timeline. Keep the old position only in the frozen snapshot.
            pendingRestoreId = nil
            currentVisibleSceneId = nil
            shouldScrollToTopAfterCriterionChange = true
        }

        // Update local state and handle random re-roll (only when explicitly requested)
        if let sortBy = sortBy {
            if rerollRandom && sortBy == .random && selectedSortOption == .random && reelsMode == .scenes {
                viewModel.refreshRandomSeed(for: .scenes)
                persistSessionRandomSeed(for: .scenes)
            }
            selectedSortOption = sortBy
            if !usedFrozenRestore { currentVisibleSceneId = nil }
        }

        if let markerSortBy = markerSortBy {
            if rerollRandom && markerSortBy == .random && selectedMarkerSortOption == .random && reelsMode == .markers {
                viewModel.refreshRandomSeed(for: .markers)
                persistSessionRandomSeed(for: .markers)
            }
            selectedMarkerSortOption = markerSortBy
            if !usedFrozenRestore { currentVisibleSceneId = nil }
        }

        if let clipSortBy = clipSortBy {
            if rerollRandom && clipSortBy == .random && reelsClipImageFilters.selectedSortOption == .random && reelsMode == .clips {
                viewModel.refreshRandomSeed(for: .images)
                persistSessionRandomSeed(for: .clips)
            }
            reelsClipImageFilters.selectedSortOption = clipSortBy
            if !usedFrozenRestore { currentVisibleSceneId = nil }
        }

        if let previewSortBy = previewSortBy {
            if rerollRandom && previewSortBy == .random && selectedSortOption == .random && reelsMode == .previews {
                viewModel.refreshRandomSeed(for: .previews)
                persistSessionRandomSeed(for: .previews)
            }
            selectedSortOption = previewSortBy
            if !usedFrozenRestore { currentVisibleSceneId = nil }
        }

        reelsClipImageFilters.selectedFilter = resolvedClipFilter

        let resolvedPreviewFilter: StashDBViewModel.SavedFilter?
        if clearPreviewFilter {
            resolvedPreviewFilter = nil
        } else if previewFilter != nil {
            resolvedPreviewFilter = previewFilter
        } else {
            resolvedPreviewFilter = selectedPreviewFilter
        }
        selectedPreviewFilter = resolvedPreviewFilter

        selectedFilter = resolvedSceneFilterEarly
        selectedMarkerFilter = resolvedMarkerFilterEarly
        selectedPerformer = performer
        selectedTags = tags
        selectedStudio = studio

        // Overlay performer/tags/studio only when the user actually set a criterion overlay.
        // An empty merge used to rewrite `object_filter` via a blank `c` array and drop
        // `ui_options` — Channel fetches then lost tags that Feeds still applied via chips.
        let hasCriterionOverlay = performer != nil || !tags.isEmpty || studio != nil
        let mergedSceneFilter = hasCriterionOverlay
            ? viewModel.mergeFilterWithCriteria(filter: resolvedSceneFilterEarly, performer: performer, tags: tags, studio: studio, mode: .scenes)
            : resolvedSceneFilterEarly
        let mergedMarkerFilter = hasCriterionOverlay
            ? viewModel.mergeFilterWithCriteria(filter: resolvedMarkerFilterEarly, performer: performer, tags: tags, studio: studio, mode: .sceneMarkers)
            : resolvedMarkerFilterEarly
        let mergedClipFilter = hasCriterionOverlay
            ? viewModel.mergeFilterWithCriteria(filter: resolvedClipFilter, performer: performer, tags: tags, studio: studio, mode: .images)
            : resolvedClipFilter
        let mergedPreviewFilter = hasCriterionOverlay
            ? viewModel.mergeFilterWithCriteria(filter: resolvedPreviewFilter, performer: performer, tags: tags, studio: studio, mode: .scenes)
            : resolvedPreviewFilter
        let sceneLiveForScenes = stripLiveChips
            ? (reelsVerticals ? Self.verticalsCriteria : nil)
            : reelsSceneFeedLive(reelsSceneLiveChips.effectiveLiveFilter(for: resolvedSceneFilterEarly))
        let sceneLiveForMarkers = stripLiveChips ? nil : reelsMarkerLive(reelsMarkerLiveChips.effectiveLiveFilter(for: resolvedMarkerFilterEarly))
        let sceneLiveForPreviews = stripLiveChips ? nil : reelsSceneLive(reelsPreviewLiveChips.effectiveLiveFilter(for: resolvedPreviewFilter))

        if usedFrozenRestore {
            saveSessionState(for: currentMode)
            activateFeed()
            return
        }

        if !rerollRandom,
           let kind = reelsFeedKind(for: currentMode),
           let signature = reelsFeedSignature(for: currentMode),
           viewModel.hasWarmReelsFeed(kind, signature: signature) {
            viewModel.setActiveReelsFeed(kind)
            saveSessionState(for: currentMode)
            activateFeed()
            return
        }

        if let kind = reelsFeedKind(for: currentMode) {
            viewModel.abandonInactiveReelsFeeds(keeping: kind)
            if let signature = reelsFeedSignature(for: currentMode) {
                viewModel.rememberReelsFeedSignature(signature)
            }
        }

        // A fresh fetch may well bring items whose files exist now.
        unplayableItemIds.removeAll()
        mediaProbedItemIds.removeAll()
        // New feed session: scene rows get their start position (Random) drawn afresh.
        if currentMode == .scenes { ReelsSceneStartPositions.reset() }

        switch currentMode {
        case .scenes:
            viewModel.fetchScenes(sortBy: selectedSortOption, filter: mergedSceneFilter, liveFilter: sceneLiveForScenes, forFeeds: true)
        case .markers:
            viewModel.fetchSceneMarkers(sortBy: selectedMarkerSortOption, filter: mergedMarkerFilter, liveFilter: sceneLiveForMarkers)
        case .clips:
            viewModel.fetchClips(
                sortBy: reelsClipImageFilters.selectedSortOption,
                filter: mergedClipFilter,
                isInitialLoad: true,
                liveFilter: stripLiveChips ? [:] : reelsClipImageFilters.imageLiveFragmentForFetch()
            )
        case .previews:
            viewModel.fetchPreviews(sortBy: selectedSortOption, isInitialLoad: true, filter: mergedPreviewFilter, liveFilter: sceneLiveForPreviews)
        case .pics: break
        }

        saveSessionState(for: currentMode)
    }
    
    private func autoSelectFirstItem(bumpPlay: Bool = true) {
        guard !currentReelItems.isEmpty else { return }
        let currentPrefix = currentVisibleSceneId?.split(separator: "-").first.map(String.init)
        guard let expectedPrefix = expectedPrefix(for: reelsMode) else { return }

        let currentIdExists: Bool = {
            guard let id = currentVisibleSceneId else { return false }
            return currentReelItems.contains(where: { $0.id == id })
        }()

        if !currentIdExists || currentPrefix != expectedPrefix {
            // If the restore target is already loaded in the current page, use it.
            // Otherwise show first item immediately — snapToPendingRestoreIfLoaded
            // will scroll later when the target arrives via pagination.
            if let target = pendingRestoreId,
               currentReelItems.contains(where: { $0.id == target }) {
                currentVisibleSceneId = target
                pendingRestoreId = nil
                if bumpPlay { playTrigger += 1 }
                return
            }
            // Only fall back to session-RAM savedPosition if NO pending restore
            // target exists. Otherwise a stale session-save (e.g. from browsing
            // a performer's clips) could accidentally match an item in the new
            // page 1 and clear pendingRestoreId — breaking paged restore.
            if pendingRestoreId == nil,
               let saved = savedPosition(for: reelsMode),
               currentReelItems.contains(where: { $0.id == saved }) {
                currentVisibleSceneId = saved
                if bumpPlay { playTrigger += 1 }
                return
            }

            // The *rendered* list, not the view model's raw one: markers and previews drop
            // rows without a file, and after a whole page was dropped the raw list's first
            // entry is exactly such a row. Selecting it picked a row that no longer exists
            // in the stack — nothing played, nothing could report, the feed sat black while
            // the refill paged through the library.
            let newId = currentReelItems.first?.id
            if let id = newId {
                // Show first item while paging walks toward pendingRestoreId in
                // the background. Don't clear pendingRestoreId here — the snap
                // will fire once the target is loaded.
                currentVisibleSceneId = id
                if bumpPlay { playTrigger += 1 }
            }
        }
    }



    private func handleRatingChange(item: ReelItemData, newRating: Int?) {
        // Preview items live in viewModel.previews, not viewModel.scenes
        if case .preview(let scene) = item {
            let sceneId = scene.id
            let originalRating = viewModel.previews.first(where: { $0.id == sceneId })?.rating100
            if let index = viewModel.previews.firstIndex(where: { $0.id == sceneId }) {
                viewModel.previews[index] = viewModel.previews[index].withRating(newRating)
            }
            viewModel.updateSceneRating(sceneId: sceneId, rating100: newRating) { success in
                if !success {
                    DispatchQueue.main.async {
                        if let revertIndex = viewModel.previews.firstIndex(where: { $0.id == sceneId }) {
                            viewModel.previews[revertIndex] = viewModel.previews[revertIndex].withRating(originalRating)
                        }
                        ToastManager.shared.show(tr("error_save_rating"), icon: "exclamationmark.triangle", style: .error)
                    }
                }
            }
            return
        }

        var targetSceneId: String?
        if case .scene(let scene) = item { targetSceneId = scene.id }
        else if case .marker(let marker) = item { targetSceneId = marker.scene?.id }

        if let sceneId = targetSceneId {
            let originalSceneRating = viewModel.scenes.first(where: { $0.id == sceneId })?.rating100
            let originalMarkerRatings: [(id: String, rating: Int?)] = viewModel.sceneMarkers.compactMap { marker in
                guard marker.scene?.id == sceneId else { return nil }
                return (marker.id, marker.scene?.rating100)
            }

            if let sceneIndex = viewModel.scenes.firstIndex(where: { $0.id == sceneId }) {
                viewModel.scenes[sceneIndex] = viewModel.scenes[sceneIndex].withRating(newRating)
            }
            for marker in viewModel.sceneMarkers where marker.scene?.id == sceneId {
                if let idx = viewModel.sceneMarkers.firstIndex(where: { $0.id == marker.id }),
                   let markerScene = viewModel.sceneMarkers[idx].scene {
                    viewModel.sceneMarkers[idx] = viewModel.sceneMarkers[idx].withScene(markerScene.withRating(newRating))
                }
            }

            viewModel.updateSceneRating(sceneId: sceneId, rating100: newRating) { success in
                if !success {
                    DispatchQueue.main.async {
                        if let revertIndex = viewModel.scenes.firstIndex(where: { $0.id == sceneId }) {
                            viewModel.scenes[revertIndex] = viewModel.scenes[revertIndex].withRating(originalSceneRating)
                        }
                        for entry in originalMarkerRatings {
                            if let revertIndex = viewModel.sceneMarkers.firstIndex(where: { $0.id == entry.id }),
                               let markerScene = viewModel.sceneMarkers[revertIndex].scene {
                                viewModel.sceneMarkers[revertIndex] = viewModel.sceneMarkers[revertIndex]
                                    .withScene(markerScene.withRating(entry.rating))
                            }
                        }
                        ToastManager.shared.show(tr("error_save_rating"), icon: "exclamationmark.triangle", style: .error)
                    }
                }
            }
        } else if case .clip(let image) = item {
            let imageId = image.id
            let originalRating = viewModel.clips.first(where: { $0.id == imageId })?.rating100
            if let clipIndex = viewModel.clips.firstIndex(where: { $0.id == imageId }) {
                viewModel.clips[clipIndex] = viewModel.clips[clipIndex].withRating(newRating)
            }
            viewModel.updateImageRating(imageId: imageId, rating100: newRating) { success in
                if !success {
                    DispatchQueue.main.async {
                        if let revertIndex = viewModel.clips.firstIndex(where: { $0.id == imageId }) {
                            viewModel.clips[revertIndex] = viewModel.clips[revertIndex].withRating(originalRating)
                        }
                        ToastManager.shared.show(tr("error_save_rating"), icon: "exclamationmark.triangle", style: .error)
                    }
                }
            }
        }
    }

    /// `mutation` defaults to the tap (increment); the long-press menu passes `.decrement` / `.reset`
    /// with the matching optimistic `newCount`.
    private func handleOCounterChange(item: ReelItemData, newCount: Int, mutation: StashDBViewModel.OCounterMutation = .increment) {
        // Preview items live in viewModel.previews, not viewModel.scenes
        if case .preview(let scene) = item {
            let sceneId = scene.id
            let originalCount = viewModel.previews.first(where: { $0.id == sceneId })?.oCounter ?? 0
            if let index = viewModel.previews.firstIndex(where: { $0.id == sceneId }) {
                viewModel.previews[index] = viewModel.previews[index].withOCounter(newCount)
            }
            viewModel.mutateSceneOCounter(sceneId: sceneId, mutation) { returnedCount in
                DispatchQueue.main.async {
                    if let count = returnedCount {
                        if let idx = viewModel.previews.firstIndex(where: { $0.id == sceneId }) {
                            viewModel.previews[idx] = viewModel.previews[idx].withOCounter(count)
                        }
                    } else {
                        // Roll back only while this tap's value is still shown; a newer tap owns it otherwise.
                        if let idx = viewModel.previews.firstIndex(where: { $0.id == sceneId }),
                           viewModel.previews[idx].oCounter == newCount {
                            viewModel.previews[idx] = viewModel.previews[idx].withOCounter(originalCount)
                        }
                        ToastManager.shared.show(tr("error_counter_update"), icon: "exclamationmark.triangle", style: .error)
                    }
                }
            }
            return
        }

        var targetSceneId: String?
        if case .scene(let scene) = item { targetSceneId = scene.id }
        else if case .marker(let marker) = item { targetSceneId = marker.scene?.id }

        if let sceneId = targetSceneId {
            let originalSceneCount = viewModel.scenes.first(where: { $0.id == sceneId })?.oCounter ?? 0
            let originalMarkerCounts: [(id: String, count: Int)] = viewModel.sceneMarkers.compactMap { marker in
                guard marker.scene?.id == sceneId else { return nil }
                return (marker.id, marker.scene?.oCounter ?? 0)
            }

            if let index = viewModel.scenes.firstIndex(where: { $0.id == sceneId }) {
                viewModel.scenes[index] = viewModel.scenes[index].withOCounter(newCount)
            }
            for entry in originalMarkerCounts {
                if let idx = viewModel.sceneMarkers.firstIndex(where: { $0.id == entry.id }),
                   let markerScene = viewModel.sceneMarkers[idx].scene {
                    viewModel.sceneMarkers[idx] = viewModel.sceneMarkers[idx].withScene(markerScene.withOCounter(newCount))
                }
            }

            // One mutation for scene + all related markers
            viewModel.mutateSceneOCounter(sceneId: sceneId, mutation) { returnedCount in
                DispatchQueue.main.async {
                    if let count = returnedCount {
                        if let idx = viewModel.scenes.firstIndex(where: { $0.id == sceneId }) {
                            viewModel.scenes[idx] = viewModel.scenes[idx].withOCounter(count)
                        }
                        for entry in originalMarkerCounts {
                            if let idx = viewModel.sceneMarkers.firstIndex(where: { $0.id == entry.id }),
                               let markerScene = viewModel.sceneMarkers[idx].scene {
                                viewModel.sceneMarkers[idx] = viewModel.sceneMarkers[idx]
                                    .withScene(markerScene.withOCounter(count))
                            }
                        }
                    } else {
                        // Roll back only while this tap's value is still shown; a newer tap owns it otherwise.
                        if let idx = viewModel.scenes.firstIndex(where: { $0.id == sceneId }),
                           viewModel.scenes[idx].oCounter == newCount {
                            viewModel.scenes[idx] = viewModel.scenes[idx].withOCounter(originalSceneCount)
                        }
                        for entry in originalMarkerCounts {
                            if let idx = viewModel.sceneMarkers.firstIndex(where: { $0.id == entry.id }),
                               let markerScene = viewModel.sceneMarkers[idx].scene,
                               markerScene.oCounter == newCount {
                                viewModel.sceneMarkers[idx] = viewModel.sceneMarkers[idx]
                                    .withScene(markerScene.withOCounter(entry.count))
                            }
                        }
                        ToastManager.shared.show(tr("error_counter_update"), icon: "exclamationmark.triangle", style: .error)
                    }
                }
            }
        } else if case .clip(let image) = item {
            let imageId = image.id
            let originalCount = viewModel.clips.first(where: { $0.id == imageId })?.o_counter ?? 0
            if let index = viewModel.clips.firstIndex(where: { $0.id == imageId }) {
                viewModel.clips[index] = viewModel.clips[index].withOCounter(newCount)
            }
            viewModel.mutateImageOCounter(imageId: imageId, mutation) { returnedCount in
                DispatchQueue.main.async {
                    if let count = returnedCount {
                        if let idx = viewModel.clips.firstIndex(where: { $0.id == imageId }) {
                            viewModel.clips[idx] = viewModel.clips[idx].withOCounter(count)
                        }
                    } else {
                        if let revertIndex = viewModel.clips.firstIndex(where: { $0.id == imageId }),
                           viewModel.clips[revertIndex].o_counter == newCount {
                            viewModel.clips[revertIndex] = viewModel.clips[revertIndex].withOCounter(originalCount)
                        }
                        ToastManager.shared.show(tr("error_counter_update"), icon: "exclamationmark.triangle", style: .error)
                    }
                }
            }
        }
    }

    private func handlePlayCountChange(item: ReelItemData, newCount: Int) {
        // Only scenes count plays: Previews by choice, Markers because Stash keeps no
        // play count for a marker (the mutation was rejected on every marker).
        guard case .scene = item else { return }
        
        if case .scene(let scene) = item {
            let sceneId = scene.id
            let originalSceneCount = viewModel.scenes.first(where: { $0.id == sceneId })?.playCount ?? 0
            let originalMarkerCounts: [(id: String, count: Int)] = viewModel.sceneMarkers.compactMap { marker in
                guard marker.scene?.id == sceneId else { return nil }
                return (marker.id, marker.scene?.playCount ?? 0)
            }

            if let index = viewModel.scenes.firstIndex(where: { $0.id == sceneId }) {
                viewModel.scenes[index] = viewModel.scenes[index].withPlayCount(newCount)
            }
            for entry in originalMarkerCounts {
                if let idx = viewModel.sceneMarkers.firstIndex(where: { $0.id == entry.id }),
                   let markerScene = viewModel.sceneMarkers[idx].scene {
                    viewModel.sceneMarkers[idx] = viewModel.sceneMarkers[idx].withScene(markerScene.withPlayCount(newCount))
                }
            }

            viewModel.addScenePlay(sceneId: sceneId) { returnedCount in
                DispatchQueue.main.async {
                    if let count = returnedCount {
                        if let idx = viewModel.scenes.firstIndex(where: { $0.id == sceneId }) {
                            viewModel.scenes[idx] = viewModel.scenes[idx].withPlayCount(count)
                        }
                        for entry in originalMarkerCounts {
                            if let idx = viewModel.sceneMarkers.firstIndex(where: { $0.id == entry.id }),
                               let markerScene = viewModel.sceneMarkers[idx].scene {
                                viewModel.sceneMarkers[idx] = viewModel.sceneMarkers[idx]
                                    .withScene(markerScene.withPlayCount(count))
                            }
                        }
                    } else {
                        if let idx = viewModel.scenes.firstIndex(where: { $0.id == sceneId }) {
                            viewModel.scenes[idx] = viewModel.scenes[idx].withPlayCount(originalSceneCount)
                        }
                        for entry in originalMarkerCounts {
                            if let idx = viewModel.sceneMarkers.firstIndex(where: { $0.id == entry.id }),
                               let markerScene = viewModel.sceneMarkers[idx].scene {
                                viewModel.sceneMarkers[idx] = viewModel.sceneMarkers[idx]
                                    .withScene(markerScene.withPlayCount(entry.count))
                            }
                        }
                        ToastManager.shared.show(tr("error_view_count_update"), icon: "exclamationmark.triangle", style: .error)
                    }
                }
            }
        }
    }

    private var isListEmpty: Bool {
        switch reelsMode {
        case .scenes: return viewModel.scenes.isEmpty
        case .markers, .previews:
            // Rows the feed drops — no stream, or no file behind it on the server — must count
            // as empty here too, otherwise the screen stays black with no spinner and no
            // message.
            return currentReelItems.isEmpty
        case .clips: return viewModel.clips.isEmpty
        case .pics: return false
        }
    }

    /// Mode-specific loading — `viewModel.isLoading` is not set by `fetchScenes` and hid the spinner.
    private var isFeedLoading: Bool {
        switch reelsMode {
        case .scenes: return viewModel.isLoadingScenes
        case .markers: return viewModel.isLoadingMarkers
        case .clips: return viewModel.isLoadingClips
        case .previews: return viewModel.isLoadingPreviews || viewModel.isLoading
        case .pics: return false
        }
    }

    /// Same gate as Pics (`isLoadingImages && allImages.isEmpty`): spinner only while a fetch is in flight.
    private var showsBlockingFeedLoad: Bool {
        isFeedLoading && isListEmpty
    }

    private var showsFeedConnectionError: Bool {
        isListEmpty && !isFeedLoading && viewModel.errorMessage != nil
    }

    /// Lookup without remapping the entire feed list (chrome reads this every body pass).
    private struct TimeBarAccessoryKey: Equatable {
        var showsBar: Bool
        var isUIVisible: Bool
    }

    private var reelsTimeBarAccessoryKey: TimeBarAccessoryKey {
        let item = currentVisibleReelItem
        return TimeBarAccessoryKey(
            showsBar: reelsMode != .pics && item != nil && item?.isAnimated == false,
            isUIVisible: isUIVisible
        )
    }

    private var currentVisibleReelItem: ReelItemData? {
        guard let id = currentVisibleSceneId else { return nil }
        switch reelsMode {
        case .scenes:
            let raw = id.hasPrefix("scene-") ? String(id.dropFirst("scene-".count)) : id
            return viewModel.scenes.first(where: { $0.id == raw }).map { .scene($0) }
        case .markers:
            let raw = id.hasPrefix("marker-") ? String(id.dropFirst("marker-".count)) : id
            return viewModel.sceneMarkers.first(where: { $0.id == raw }).map { .marker($0) }
        case .clips:
            let raw = id.hasPrefix("clip-") ? String(id.dropFirst("clip-".count)) : id
            return viewModel.clips.first(where: { $0.id == raw }).map { .clip($0) }
        case .previews:
            let raw = id.hasPrefix("preview-") ? String(id.dropFirst("preview-".count)) : id
            return viewModel.previews.first(where: { $0.id == raw }).map { .preview($0) }
        case .pics:
            return nil
        }
    }

    /// Kein Server / Verbindungsfehler / Laden: untere Capsule- & Scrubber-Leiste ausblenden (wie Pics).
    private var reelsBottomChromeSuppressed: Bool {
        if reelsMode == .pics { return true }
        if isListEmpty { return true }
        return configManager.activeConfig == nil
    }

    /// Voller Rand-zu-Rand-Modus nur für den eigentlichen Reels-Player. Bei leerer Liste + Laden/Fehler
    /// bleibt die System-Safe-Area aktiv, damit zentrierte States (`ConnectionErrorView`, Loading)
    /// mit der oberen `safeAreaInset`-Nav-Leiste fluchten und nicht „nach oben rutschen“.
    private var reelsPremiumContentSafeAreaRegions: SafeAreaRegions {
        if reelsMode == .pics { return [] }
        if isListEmpty { return [] }
        return .all
    }

    var body: some View {
        premiumContent
    }


    @ViewBuilder
    private var premiumContent: some View {
        premiumContentBase
            .onAppear {
                // Before `handleOnAppear`: its resume path bumps `playTrigger`, and the rows'
                // play must already see this instance on screen.
                ReelsPlayerRegistry.noteFeedAppeared(feedPresenceID)
                handleOnAppear()
            }
            .onChange(of: coordinator.selectedTab) { oldTab, newTab in
                if newTab == .reels {
                    // A remount is already on its way — the fresh instance owns playback.
                    guard !isBeingReplaced else { return }
                    // Prefer pending performer/tag navigation over plain resume.
                    if applyPendingReelsNavigationFromCoordinator() {
                        return
                    }
                    if !isInitialized {
                        handleOnAppear()
                    } else {
                        reelsResumePlaybackAfterReturn()
                    }
                } else if oldTab == .reels {
                    resumesWhenWindowReturns = false
                    reelsStopPlaybackAndAccessories()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                // iOS pauses playback on backgrounding but never tells SwiftUI, so
                // `currentItemIsPlaying` would stay `true` over a paused player. Pausing here
                // keeps the play button and the player in the same state.
                // macOS: this is `NSApplication.willResignActiveNotification`, which fires on every
                // click into another app's window. With "Keep playing in background" the feed
                // plays on; `macWindowPresence` below pauses it once the window leaves the screen.
                #if os(macOS)
                if tabManager.feedsKeepPlayingInBackground { return }
                #endif
                guard coordinator.selectedTab == .reels, reelsMode != .pics else { return }
                reelsPausePlaybackForLocalTeardown()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                // Same path the tab switch uses — re-arms the audio session, restores the
                // checkpoint and plays on. Back from the background the feed continues where it
                // was, like after a tab switch.
                // macOS with "Keep playing in background": nothing paused on resign-active, so
                // nothing resumes here (it would restart a playing feed from its checkpoint, or
                // play one the user paused); `macWindowPresence` resumes what it paused.
                #if os(macOS)
                if tabManager.feedsKeepPlayingInBackground { return }
                #endif
                guard coordinator.selectedTab == .reels else { return }
                guard isInitialized else { return }
                // Under the passcode screen the feed waits; it plays on once the app is unlocked.
                if SecurityManager.shared.isAppLocked {
                    resumesAfterUnlock = true
                    return
                }
                reelsResumePlaybackAfterReturn()
            }
            #if os(macOS)
            .macWindowPresence(
                onLeave: {
                    guard tabManager.feedsKeepPlayingInBackground else { return }
                    guard coordinator.selectedTab == .reels, reelsMode != .pics, !isBeingReplaced else { return }
                    // Hide then sleep: the second event finds the feed paused and keeps the flag.
                    guard currentItemIsPlaying, !resumesWhenWindowReturns else { return }
                    resumesWhenWindowReturns = true
                    reelsPausePlaybackForLocalTeardown()
                },
                onReturn: {
                    guard resumesWhenWindowReturns else { return }
                    resumesWhenWindowReturns = false
                    guard coordinator.selectedTab == .reels, isInitialized else { return }
                    // Under the passcode screen the feed waits; it plays on once the app is unlocked.
                    if SecurityManager.shared.isAppLocked {
                        resumesAfterUnlock = true
                        return
                    }
                    reelsResumePlaybackAfterReturn()
                })
            #endif
            .onReceive(SecurityManager.shared.$isAppLocked.dropFirst().removeDuplicates()) { locked in
                guard !locked, resumesAfterUnlock else { return }
                resumesAfterUnlock = false
                guard coordinator.selectedTab == .reels, isInitialized else { return }
                reelsResumePlaybackAfterReturn()
            }
            .onChange(of: coordinator.reelsNavigationToken) { _, _ in
                // Ignore token updates while Feeds is not visible — otherwise an
                // off-tab / soon-remounted instance clears `reelsPerformer` too early.
                guard coordinator.selectedTab == .reels, !isBeingReplaced else { return }
                applyPendingReelsNavigationFromCoordinator()
            }
            .sceneLiveUpdates(using: viewModel)
            .onChange(of: isMenuOpen) { _, newValue in
                guard newValue else { return }
                menuAutoCloseGeneration &+= 1
                let generation = menuAutoCloseGeneration
                DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) {
                    // A later open owns its own close.
                    guard generation == self.menuAutoCloseGeneration else { return }
                    // Clear both flags — leaving rating overlay true would re-lock menus.
                    self.isMenuOpen = false
                    self.currentItemShowRatingOverlay = false
                }
            }
            .onDisappear {
                // A push on Feeds' own stack covers this instance; a tab switch or a remount
                // does not (the tab switch suspends, the remount's new instance is visible).
                ReelsPlayerRegistry.noteFeedDisappeared(
                    feedPresenceID,
                    covered: coordinator.selectedTab == .reels && !isBeingReplaced)
                // Still on Feeds (push/pop or tab remount): pause only — never `suspendPlayback()`.
                // Remount destroys this view *after* the new instance's `onAppear`; suspending here
                // would leave `playIfAllowed` as a permanent no-op for Clips.
                if coordinator.selectedTab == .reels {
                    reelsPausePlaybackForLocalTeardown()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .reelsWillRemount)) { _ in
                // This instance is on its way out; nothing it does from here may start audio.
                // Opening a channel switches to the Feeds tab in the same pass, and the tab
                // change made this dying instance resume its old item — heard under the new
                // feed until the first swipe tore it down.
                isBeingReplaced = true
                // Tab-bar icon: restart feed from the top (mode/filter stay; position does not).
                markRestartFeedFromTop()
                persistSessionReelsMode()
                saveSessionState(for: reelsMode)
                clearSavedPosition(for: reelsMode)
                ReelsSessionRAM.setString(nil, forKey: reelsPlaybackCheckpointKey(for: reelsMode))
                currentItemIsPlaying = false
                ReelsPlayerRegistry.pauseAll()
                NotificationCenter.default.post(name: .reelsTeardownAllPlayers, object: nil)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("DefaultFilterChanged"))) { notification in
                handleDefaultFilterChanged(notification)
            }
            // Rows ahead of the playhead are checked for files the server never generated —
            // on every new page and every time the feed moves on.
            .onChange(of: viewModel.sceneMarkers.count) { _, _ in
                probeUpcomingMedia()
            }
            .onChange(of: viewModel.previews.count) { _, _ in
                probeUpcomingMedia()
            }
            .onChange(of: currentVisibleSceneId) { _, _ in
                probeUpcomingMedia()
            }
            .onChange(of: viewModel.savedFilters) { _, newValue in
                handleSavedFiltersChanged(newValue)
                if reelsMode == .clips {
                    reelsSyncClipCatalogPresetPickerSelection()
                }
            }
    }

    @ViewBuilder
    private var reelsSceneStyleFilterSheet: some View {
        SceneLiveFilterSheet(
            serverSceneFilters: reelsSceneStyleSheetServerFilters,
            localPresets: reelsSceneLivePresets,
            selectedPresetId: reelsActiveSceneStyleSheetPresetSelection,
            criteriaDocument: reelsMode == .markers ? reelsMarkerCriteriaDocument : reelsCriteriaDocument,
            sortOption: selectedSortOption,
            onSortChange: { changeReelsSceneSortFromSheet($0) },
            onApply: { reelsApplySceneLiveFromSheet() },
            onReset: {
                reelsSetActiveSheetPresetSelection("")
                reelsClearActiveLiveChipsOnly()
                reelsCriteriaDocument.clear()
                reelsMarkerCriteriaDocument.clear()
                switch reelsMode {
                case .scenes:
                    applySettings(sortBy: selectedSortOption, sceneFilter: nil, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio, clearSceneFilter: true, sceneLiveRefresh: true)
                case .markers:
                    applySettings(markerSortBy: selectedMarkerSortOption, markerFilter: nil, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio, clearMarkerFilter: true, sceneLiveRefresh: true)
                case .previews:
                    applySettings(previewSortBy: selectedSortOption, previewFilter: nil, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio, clearPreviewFilter: true, sceneLiveRefresh: true)
                default:
                    break
                }
            },
            onRequestSave: { reelsSaveSceneLivePresetOverwrite() },
            onRequestSaveAs: {
                reelsScenePresetNameInput = ""
                showReelsSceneSaveAsAlert = true
            },
            onRequestRename: {
                let sel = reelsActiveSheetPresetIdForRead
                if let sid = SceneLivePresetTag.parseServerId(sel),
                   let n = viewModel.savedFilters[sid]?.name {
                    reelsScenePresetNameInput = n
                } else if let ls = SceneLivePresetTag.parseLocalUUIDString(sel),
                          let uuid = UUID(uuidString: ls),
                          let p = reelsSceneLivePresets.first(where: { $0.id == uuid }) {
                    reelsScenePresetNameInput = p.name
                }
                showReelsSceneRenameAlert = true
            },
            onRequestDelete: { showReelsSceneDeleteAlert = true },
            showsFeedsPlaybackSettings: true,
            showsSortControls: reelsMode != .markers,
            useMarkerSort: reelsMode == .markers,
            markerSortOption: $selectedMarkerSortOption,
            onMarkerSortChange: { changeReelsMarkerSortFromSheet($0) }
        )
        .environmentObject(viewModel)
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.appBackground)
        .presentationBackgroundInteraction(.disabled)
        .onAppear {
            reelsSceneFilterSheetHydrating = true
            AppLog.debug("🎛 Feeds sheet open: mode \(reelsMode) filter \(reelsLiveChipTargetFilter?.id ?? "nil") doc keys \((reelsMode == .markers ? reelsMarkerCriteriaDocument : reelsCriteriaDocument).sanitizedObjectFilter.keys.sorted()) chips tags \(reelsMode == .markers ? reelsMarkerLiveChips.tagIds : reelsSceneLiveChips.tagIds)")
            SceneLivePresetTag.migrateLegacySelection(&reelsSceneLiveSheetPresetSelection)
            SceneLivePresetTag.migrateLegacySelection(&reelsMarkerLiveSheetPresetSelection)
            SceneLivePresetTag.migrateLegacySelection(&reelsPreviewLiveSheetPresetSelection)
            reelsRefreshSceneLivePresets()
            reelsSyncFilterSheetPresetRow()
            // Whatever set the selection, the document must mirror it when the sheet opens.
            // Only the document: re-syncing the chips here would drop chips added in session.
            reelsLoadCriteriaDocumentIfEmpty(for: reelsMode, savedFilters: viewModel.savedFilters)
            viewModel.fetchSavedFilters { _ in
                reelsSyncFilterSheetPresetRow()
                reelsLoadCriteriaDocumentIfEmpty(for: reelsMode, savedFilters: viewModel.savedFilters)
            }
            Task { @MainActor in
                reelsSceneFilterSheetHydrating = false
            }
        }
        .onChange(of: reelsSceneLiveSheetPresetSelection) { _, newId in
            guard showReelsSceneFilterSheet, !reelsSceneFilterSheetHydrating, reelsMode == .scenes else { return }
            reelsHandleScenePresetSelectionChange(newId)
        }
        .onChange(of: reelsMarkerLiveSheetPresetSelection) { _, newId in
            guard showReelsSceneFilterSheet, !reelsSceneFilterSheetHydrating, reelsMode == .markers else { return }
            reelsHandleScenePresetSelectionChange(newId)
        }
        .onChange(of: reelsPreviewLiveSheetPresetSelection) { _, newId in
            guard showReelsSceneFilterSheet, !reelsSceneFilterSheetHydrating, reelsMode == .previews else { return }
            reelsHandleScenePresetSelectionChange(newId)
        }
    }

    private var premiumContentBase: some View {
        let withClipAlerts = applyPremiumClipAlerts(premiumContentWithSheets)
        let withSceneAlerts = applyPremiumSceneAlerts(withClipAlerts)
        let withModeLifecycle = applyPremiumModeLifecycle(withSceneAlerts)
        return applyPremiumListLifecycle(withModeLifecycle)
    }

    private func applyPremiumClipAlerts<V: View>(_ content: V) -> some View {
        content
            .alert(tr("action_save_as_new"), isPresented: $reelsClipImageFilters.showSaveAsCatalogPresetAlert) {
                TextField(tr("name"), text: $reelsClipImageFilters.catalogPresetNameInput)
                Button(tr("action_save")) {
                    reelsClipImageFilters.savePresetAs(name: reelsClipImageFilters.catalogPresetNameInput, viewModel: viewModel)
                }
                Button(tr("action_cancel"), role: .cancel) {}
            } message: {
                Text(tr("hint_saves_sort_filters_and_live"))
            }
            .alert(tr("action_rename_filter"), isPresented: $reelsClipImageFilters.showRenameCatalogPresetAlert) {
                TextField(tr("name"), text: $reelsClipImageFilters.renameCatalogPresetInput)
                Button(tr("action_save")) {
                    reelsClipImageFilters.renamePreset(to: reelsClipImageFilters.renameCatalogPresetInput, viewModel: viewModel)
                }
                Button(tr("action_cancel"), role: .cancel) {}
            } message: {
                Text(tr("hint_renames_selected_stash_saved_filter"))
            }
            .alert(tr("action_delete_filter"), isPresented: $reelsClipImageFilters.showDeleteCatalogPresetAlert) {
                Button(tr("action_delete"), role: .destructive) {
                    reelsClipImageFilters.deletePreset(viewModel: viewModel)
                    refetchReelsClipsFromModel(viewModel)
                }
                Button(tr("action_cancel"), role: .cancel) {}
            } message: {
                Text(reelsClipImageFilters.deletePresetConfirmationText(viewModel: viewModel))
            }
    }

    private func applyPremiumSceneAlerts<V: View>(_ content: V) -> some View {
        content
            .alert(tr("action_save_as_new"), isPresented: $showReelsSceneSaveAsAlert) {
                TextField(tr("name"), text: $reelsScenePresetNameInput)
                Button(tr("action_save")) { reelsSaveSceneLivePresetAs(name: reelsScenePresetNameInput) }
                Button(tr("action_cancel"), role: .cancel) {}
            } message: {
                Text(reelsMode == .markers
                     ? tr("hint_creates_new_marker_filter_on")
                     : tr("hint_creates_new_scene_filter_on"))
            }
            .alert(tr("action_rename_filter"), isPresented: $showReelsSceneRenameAlert) {
                TextField(tr("name"), text: $reelsScenePresetNameInput)
                Button(tr("action_save")) { reelsRenameSceneLivePreset(to: reelsScenePresetNameInput) }
                Button(tr("action_cancel"), role: .cancel) {}
            } message: {
                Text(tr("hint_renames_selected_stash_saved_filter"))
            }
            .alert(tr("action_delete_filter"), isPresented: $showReelsSceneDeleteAlert) {
                Button(tr("action_delete"), role: .destructive) { reelsDeleteSceneLivePreset() }
                Button(tr("action_cancel"), role: .cancel) {}
            } message: {
                Text(reelsSceneDeletePresetConfirmationText)
            }
            .alert(reelsDeleteConfirmationTitle, isPresented: $showDeleteConfirmation, presenting: reelsItemToDelete) { item in
                Button(tr("action_delete"), role: .destructive) { reelsDeleteItem(item) }
                Button(tr("action_cancel"), role: .cancel) { reelsItemToDelete = nil }
            } message: { item in
                Text(reelsDeleteConfirmationMessage(for: item))
            }
    }

    // MARK: - Overlay delete button

    private var reelsDeleteConfirmationTitle: String {
        if case .clip = reelsItemToDelete { return tr("confirm_delete_image") }
        if case .marker = reelsItemToDelete { return tr("confirm_delete_marker") }
        return tr("confirm_delete_scene")
    }

    private func reelsDeleteConfirmationMessage(for item: ReelItemData) -> String {
        switch item {
        case .clip:
            return tr("hint_image_is_removed_from_server")
        case .scene, .preview:
            return tr("hint_scene_and_its_files_are")
        case .marker:
            return tr("hint_marker_is_removed_scene_stays")
        }
    }

    /// Same flow as the fullscreen image viewer: resolve the successor now, move the
    /// `scrollPosition` binding before the request, prune the array on success.
    private func reelsDeleteItem(_ item: ReelItemData) {
        reelsItemToDelete = nil
        HapticManager.light()

        let items = currentReelItems
        guard let currentIndex = items.firstIndex(where: { $0.id == item.id }) else { return }
        let successorId: String? = {
            if currentIndex + 1 < items.count { return items[currentIndex + 1].id }
            if currentIndex > 0 { return items[currentIndex - 1].id }
            return nil
        }()

        // Move before deleting: the binding must never point at an id that has left the array.
        if let successorId {
            isUserScrollingReels = false
            currentVisibleSceneId = successorId
        }

        let finish: (Bool, String, @escaping () -> Void) -> Void = { success, label, prune in
            DispatchQueue.main.async {
                let errorKey = ["image": "error_delete_image", "marker": "error_delete_marker"][label] ?? "error_delete_scene"
                let doneKey = ["image": "image_deleted", "marker": "marker_deleted"][label] ?? "scene_deleted"
                guard success else {
                    self.currentVisibleSceneId = item.id
                    ToastManager.shared.show(tr(errorKey), icon: "exclamationmark.triangle", style: .error)
                    return
                }
                ToastManager.shared.show(tr(doneKey), icon: "trash", style: .success)
                prune()
                if successorId == nil {
                    self.currentVisibleSceneId = nil
                }
            }
        }

        switch item {
        case .scene(let scene), .preview(let scene):
            viewModel.deleteSceneWithFiles(scene: scene) { success in
                finish(success, "scene") {
                    self.viewModel.scenes.removeAll { $0.id == scene.id }
                    self.viewModel.previews.removeAll { $0.id == scene.id }
                }
            }
        case .clip(let clip):
            viewModel.deleteImage(imageId: clip.id) { success in
                finish(success, "image") {
                    self.viewModel.clips.removeAll { $0.id == clip.id }
                }
            }
        case .marker(let marker):
            // `SceneMarkerDeleted` already drops it from every view model's `sceneMarkers`.
            viewModel.deleteSceneMarker(marker, sceneId: marker.scene?.id) { result in
                if case .success = result {
                    finish(true, "marker") { self.viewModel.sceneMarkers.removeAll { $0.id == marker.id } }
                } else {
                    finish(false, "marker") {}
                }
            }
        }
    }

    private func applyPremiumModeLifecycle<V: View>(_ content: V) -> some View {
        content
            .onChange(of: reelsClipImageFilters.catalogPresetRowSelection) { _, newId in
                guard reelsClipImageFilters.showFilterSortSheet, !reelsClipFilterSheetHydrating else { return }
                reelsClipImageFilters.handlePresetSelection(newId, viewModel: viewModel)
            }
            .onChange(of: reelsMode) { oldValue, newValue in
                _ = reelsRevealChromeAfterScroll()
                handleModeChange(from: oldValue, to: newValue)
            }
            // A menu, sheet or alert always gets the chrome back (and keeps it, see `reelsChromeAutoHideBlocked`).
            // Pics is a plain list, not paged media with a surface to tap: it hides and returns
            // its chrome like Home and the catalog lists, from their shared scroll state.
            .onReceive(CatalogChromeCollapse.shared.$isCollapsed) { collapsed in
                guard reelsMode == .pics, !reelsChromeAutoHideBlocked else { return }
                isChromeScrollHidden = collapsed
            }
            .onChange(of: reelsChromeAutoHideBlocked) { _, blocked in
                if blocked { _ = reelsRevealChromeAfterScroll() }
            }
            // The time bar in the tab bar's accessory slot follows the feed and its chrome.
            .onChange(of: reelsTimeBarAccessoryKey, initial: true) { _, key in
                let accessory = FeedsScrubberAccessory.shared
                if accessory.state !== scrubberState { accessory.state = scrubberState }
                if accessory.showsBar != key.showsBar { accessory.showsBar = key.showsBar }
                if accessory.isUIVisible != key.isUIVisible { accessory.isUIVisible = key.isUIVisible }
                accessory.togglePlay = { currentItemIsPlaying.toggle() }
                accessory.toggleMute = { toggleFeedsMute() }
            }
            // Marker dots of the scene on screen (Feeds › Scenes only; other modes have none).
            .onChange(of: feedsMarkerDotsKey, initial: true) { _, _ in
                let seconds: [Double] = {
                    guard reelsMode == .scenes, case .scene(let scene)? = currentVisibleReelItem else { return [] }
                    return FeedsMarkerTimes.seconds(for: scene.id)
                }()
                if scrubberState.markerSeconds != seconds { scrubberState.markerSeconds = seconds }
            }
            .onChange(of: isMuted, initial: true) { _, muted in
                let accessory = FeedsScrubberAccessory.shared
                if accessory.isMuted != muted { accessory.isMuted = muted }
                accessory.toggleMute = { toggleFeedsMute() }
            }
            .onChange(of: currentItemIsPlaying, initial: true) { _, playing in
                let accessory = FeedsScrubberAccessory.shared
                if accessory.isPlaying != playing { accessory.isPlaying = playing }
                accessory.togglePlay = { currentItemIsPlaying.toggle() }
            }
            .onDisappear { FeedsScrubberAccessory.shared.showsBar = false }
            .onChange(of: reelsPicsFilters.selectedSortOption) { _, _ in
                guard reelsMode == .pics else { return }
                saveSessionState(for: .pics)
            }
            .onChange(of: reelsPicsFilters.selectedFilter?.id) { _, newId in
                guard reelsMode == .pics else { return }
                // User picked a saved filter — allow Settings defaults again later.
                if newId != nil {
                    reelsPicsFilters.suppressSettingsDefaultFilter = false
                }
                saveSessionState(for: .pics)
            }
            .onChange(of: currentVisibleSceneId) { _, _ in
                handleCurrentVisibleSceneIdChanged()
            }
    }

    private func applyPremiumListLifecycle<V: View>(_ content: V) -> some View {
        let firstSceneId = viewModel.scenes.first?.id
        let firstMarkerId = viewModel.sceneMarkers.first?.id
        let firstClipId = viewModel.clips.first?.id
        let firstPreviewId = viewModel.previews.first?.id
        let sceneCount = viewModel.scenes.count
        let markerCount = viewModel.sceneMarkers.count
        let clipCount = viewModel.clips.count
        let previewCount = viewModel.previews.count
        return content
            .onChange(of: firstSceneId) { _, new in
                guard reelsMode == .scenes, new != nil else { return }
                continuePagedRestoreIfNeeded()
                activateFeed()
            }
            .onChange(of: firstMarkerId) { _, new in
                guard reelsMode == .markers, new != nil else { return }
                continuePagedRestoreIfNeeded()
                activateFeed()
            }
            .onChange(of: firstClipId) { _, new in
                guard reelsMode == .clips, new != nil else { return }
                continuePagedRestoreIfNeeded()
                activateFeed()
            }
            .onChange(of: firstPreviewId) { _, new in
                guard reelsMode == .previews, new != nil else { return }
                continuePagedRestoreIfNeeded()
                activateFeed()
            }
            .onChange(of: isFeedLoading) { wasLoading, nowLoading in
                if wasLoading && !nowLoading {
                    continuePagedRestoreIfNeeded()
                    activateFeed()
                }
            }
            .onChange(of: sceneCount) { _, _ in continuePagedRestoreIfNeeded() }
            .onChange(of: markerCount) { _, _ in continuePagedRestoreIfNeeded() }
            .onChange(of: clipCount) { _, _ in continuePagedRestoreIfNeeded() }
            .onChange(of: previewCount) { _, _ in continuePagedRestoreIfNeeded() }
    }

    private func handleCurrentVisibleSceneIdChanged() {
        AppLog.debug("🎬 RS: current → \(currentVisibleSceneId ?? "nil") scrolling=\(isUserScrollingReels) playing=\(currentItemIsPlaying)")
        isMenuOpen = false
        // New page: drop zoom lock so Feeds paging is not stuck disabled.
        isMediaZoomed = false
        if reelsMode == .clips {
            reelsSyncClipCatalogPresetPickerSelection()
        }
        // Avoid turning playback on mid-gesture: `scrollPosition` can update before paging settles,
        // which would briefly attach/play the next row's player (flash). Resume is handled in `onScrollPhaseChange(.idle)`.
        if !isUserScrollingReels {
            currentItemIsPlaying = true
        }
        currentItemShowRatingOverlay = false
        scrubberState.time = 0.0
        scrubberState.duration = 1.0
        scrubberState.seeking = false
        scrubberState.seekTarget = nil
        // Don't overwrite the saved session position while we are still paging
        // towards a restore target (page 2+). Otherwise we would persist item 1.
        if pendingRestoreId == nil {
            saveCurrentPositionIfPossible(for: reelsMode)
        }
    }

    private var premiumContentWithSheets: some View {
        premiumContentLayout
            // `.automatic` (statt `.visible`), damit gepushte Children ihre eigene
            // Tab-Bar-Sichtbarkeit (z. B. `FullScreenImageView`) durchsetzen können.
            .toolbar(isUIVisible ? .automatic : .hidden, for: .tabBar)
            .sheet(isPresented: $showStashSyncSheet) {
                #if !os(tvOS)
                StashSyncSheet()
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                #endif
            }
            .sheet(isPresented: $showReelsSceneFilterSheet) {
                reelsSceneStyleFilterSheet
            }
            .sheet(item: $feedsMarkerDraft, onDismiss: {
                if resumesAfterMarkerSheet { currentItemIsPlaying = true }
                resumesAfterMarkerSheet = false
            }) { draft in
                // No engine handed over: the row owns it. The marker gets its still from the server.
                AddMarkerSheet(
                    sceneId: draft.scene.id,
                    sceneTitle: draft.scene.displayTitle ?? tr("unknown_title"),
                    sceneTagIds: Set((draft.scene.tags ?? []).map(\.id)),
                    seconds: draft.seconds,
                    videoURL: draft.scene.aetherVideoURL,
                    aetherEngine: nil,
                    viewModel: viewModel
                ) {
                    FeedsMarkerTimes.add(draft.seconds, for: draft.scene.id)
                    feedsMarkerRevision += 1
                }
            }
            .sheet(isPresented: $reelsClipImageFilters.showFilterSortSheet) {
                reelsClipFilterSortSheet
            }
            .sheet(item: $tagEditorTarget) { target in
                // Lists patch themselves through the *TagsUpdated broadcasts.
                AddTagsSheet(target: target, viewModel: viewModel) { _ in }
            }
            .onChange(of: tagEditorTarget?.id) { _, newValue in
                // Nobody wants a clip looping with sound behind the tag picker.
                if newValue != nil {
                    wasPlayingBeforeTagEditor = currentItemIsPlaying
                    currentItemIsPlaying = false
                    ReelsPlayerRegistry.pauseAll()
                    NotificationCenter.default.post(name: .reelsPauseAllPlayers, object: nil)
                } else if wasPlayingBeforeTagEditor {
                    wasPlayingBeforeTagEditor = false
                    currentItemIsPlaying = true
                    ReelsPlayerRegistry.resumePlayback()
                    playTrigger += 1
                }
            }
            .sheet(item: $performerPickerItem) { item in
                AddPerformerToSceneSheet(
                    sceneId: item.sceneID ?? "",
                    currentPerformers: knownPerformers(of: item) ?? [],
                    viewModel: viewModel,
                    savePerformerIds: clipPerformerSaver(for: item)
                ) { updated in
                    applyEditedPerformers(updated, to: item)
                }
            }
            .onChange(of: performerPickerItem?.id) { _, newValue in
                // Same pause/resume as the tag picker.
                if newValue != nil {
                    wasPlayingBeforePerformerPicker = currentItemIsPlaying
                    currentItemIsPlaying = false
                    ReelsPlayerRegistry.pauseAll()
                    NotificationCenter.default.post(name: .reelsPauseAllPlayers, object: nil)
                } else if wasPlayingBeforePerformerPicker {
                    wasPlayingBeforePerformerPicker = false
                    currentItemIsPlaying = true
                    ReelsPlayerRegistry.resumePlayback()
                    playTrigger += 1
                }
            }
    }

    private var reelsClipFilterSortSheet: some View {
        ImagesCatalogFilterSortSheet(
            serverFilters: reelsClipImageFilters.sortedServerImageFilters(viewModel: viewModel),
            localPresets: reelsClipImageFilters.localCatalogPresets,
            selectedPresetRowId: $reelsClipImageFilters.catalogPresetRowSelection,
            criteriaDocument: reelsClipImageFilters.criteriaDocument,
            filterMenuTitleFallback: reelsClipImageFilters.selectedFilter?.name,
            showMediaTypeFilter: reelsClipImageFilters.showImageMediaTypeFilter,
            sortOption: reelsClipImageFilters.selectedSortOption,
            onSortChange: { new in
                reelsClipImageFilters.changeSortOption(to: new, viewModel: viewModel)
                refetchReelsClipsFromModel(viewModel)
            },
            liveMediaKind: $reelsClipImageFilters.liveFilterMediaKind,
            onApply: {
                refetchReelsClipsFromModel(viewModel)
            },
            onReset: {
                reelsClipImageFilters.catalogPresetRowSelection = ""
                reelsClipImageFilters.selectedFilter = nil
                reelsClipImageFilters.clearLiveChipsOnly()
                reelsClearActiveLiveChipsOnly()
                reelsClipImageFilters.criteriaDocument.clear()
                refetchReelsClipsFromModel(viewModel)
            },
            onRequestSave: { reelsClipImageFilters.savePresetOverwrite(viewModel: viewModel) },
            onRequestSaveAs: {
                reelsClipImageFilters.catalogPresetNameInput = ""
                reelsClipImageFilters.showSaveAsCatalogPresetAlert = true
            },
            onRequestRename: {
                if let sid = ListLivePresetTag.parseServerId(reelsClipImageFilters.catalogPresetRowSelection),
                   let n = viewModel.savedFilters[sid]?.name {
                    reelsClipImageFilters.renameCatalogPresetInput = n
                } else if let ls = ListLivePresetTag.parseLocalUUIDString(reelsClipImageFilters.catalogPresetRowSelection),
                          let uuid = UUID(uuidString: ls),
                          let p = reelsClipImageFilters.localCatalogPresets.first(where: { $0.id == uuid }) {
                    reelsClipImageFilters.renameCatalogPresetInput = p.name
                }
                reelsClipImageFilters.showRenameCatalogPresetAlert = true
            },
            onRequestDelete: { reelsClipImageFilters.showDeleteCatalogPresetAlert = true },
            showsFeedsPlaybackSettings: true
        )
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.appBackground)
        .presentationBackgroundInteraction(.disabled)
        .onAppear {
            reelsClipFilterSheetHydrating = true
            var sel = reelsClipImageFilters.catalogPresetRowSelection
            ListLivePresetTag.migrateLegacySelection(&sel)
            reelsClipImageFilters.catalogPresetRowSelection = sel
            reelsClipImageFilters.refreshLocalPresets()
            reelsSyncClipCatalogPresetPickerSelection()
            Task { @MainActor in
                reelsClipFilterSheetHydrating = false
            }
        }
    }

    @ViewBuilder
    private var premiumContentLayout: some View {
        ZStack {
            StashyThemeFill(role: .app)
                .ignoresSafeArea()

            if reelsMode == .pics {
                if isInitialized {
                    ImagesView(
                        catalogBrowserViewModel: reelsPicsViewModel,
                        forceOneColumnFeed: true,
                        feedsEmbedded: true,
                        sharedImageListFilters: reelsPicsFilters
                    )
                    // A name filters the feed by that performer, like Clips.
                    .environment(\.imageFeedPerformerTap) { performer in
                        applyPerformerFilter(performer.toScenePerformer())
                    }
                } else {
                    StandardLoadingView(message: tr("loading_feeds"))
                }
            } else if showsBlockingFeedLoad {
                loadingStateView
            } else if showsFeedConnectionError {
                errorStateView
            } else if isListEmpty {
                emptyStateView
            } else {
                reelsListView()
                    .ignoresSafeArea(reelsPremiumContentSafeAreaRegions)
            }
        }
        .navigationBarHidden(true)
        .safeAreaInset(edge: .top, spacing: 0) {
            if !StashyChromePlacement.prefersBottom {
                reelsNavBar(currentItem: currentVisibleReelItem)
                    .allowsHitTesting(isUIVisible && !isChromeScrollHidden)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            let currentItem = currentVisibleReelItem
            VStack(spacing: 0) {
                if StashyChromePlacement.prefersBottom {
                    reelsNavBar(currentItem: currentItem)
                        .allowsHitTesting(isUIVisible && !isChromeScrollHidden)
                }
                if !reelsBottomChromeSuppressed {
                    reelsInfoOverlay(currentItem: currentItem)
                        // The full time bar in the tab bar slot sits right under the tag row; give
                        // it the 8 pt the in-feed bar had. Inline beside the shrunk tab bar the
                        // gap is already there.
                        .padding(.bottom, timeBarAccessory.showsBar && !timeBarAccessory.isInline ? 8 : 0)
                    reelsScrubberBar(currentItem: currentItem)
                }
            }
            // Scrubber / info overlay must stay interactive whenever the chrome is visible.
            .allowsHitTesting(isUIVisible || (keepsClipRatingVisible && reelsMode == .clips))
        }
    }

    private func handleDefaultFilterChanged(_ notification: Notification) {
        guard let tabId = notification.userInfo?["tab"] as? String else { return }
        if tabId == AppTab.images.rawValue, reelsMode == .pics {
            let defaultId = TabManager.shared.getDefaultFilterId(for: .images)
            reelsPicsFilters.selectedFilter = defaultId.flatMap { viewModel.savedFilters[$0] }
            saveSessionState(for: .pics)
            reelsPicsFilters.refetchImages(viewModel: reelsPicsViewModel, initial: true)
            return
        }
        if tabId == AppTab.reels.rawValue {
            switch reelsMode {
            case .scenes:
                let defaultId = TabManager.shared.getDefaultFilterId(for: .reels)
                let newFilter = defaultId != nil ? viewModel.savedFilters[defaultId!] : nil
                applySettings(sortBy: selectedSortOption, sceneFilter: newFilter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio)
            case .markers:
                let defaultId = TabManager.shared.getDefaultMarkerFilterId(for: .reels)
                let newFilter = defaultId != nil ? viewModel.savedFilters[defaultId!] : nil
                applySettings(markerSortBy: selectedMarkerSortOption, markerFilter: newFilter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio)
            case .clips:
                let defaultId = TabManager.shared.getDefaultClipFilterId(for: .reels)
                let newFilter = defaultId != nil ? viewModel.savedFilters[defaultId!] : nil
                reelsClipImageFilters.selectedFilter = newFilter
                applySettings(clipSortBy: reelsClipImageFilters.selectedSortOption, clipFilter: newFilter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio)
            case .previews:
                let defaultId = TabManager.shared.getDefaultPreviewFilterId(for: .reels)
                let newFilter = defaultId != nil ? viewModel.savedFilters[defaultId!] : nil
                selectedPreviewFilter = newFilter
                applySettings(previewSortBy: StashDBViewModel.SceneSortOption(rawValue: TabManager.shared.getReelsDefaultSort(for: .previews) ?? "") ?? selectedSortOption, previewFilter: newFilter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio)
            case .pics:
                break
            }
            reelsSyncFilterSheetPresetAndLiveChips(savedFilters: viewModel.savedFilters)
        }
    }

    private func handleSavedFiltersChanged(_ newValue: [String: StashDBViewModel.SavedFilter]) {
        // Deep-link already chose filter / overlay / fetch. A late saved-filters
        // arrival must not inject Settings defaults and reset that timeline.
        if didConsumeDeepLink {
            reelsSyncFilterSheetPresetRow()
            return
        }

        let isCurrentlyEmpty: Bool = {
            switch reelsMode {
            case .scenes: return viewModel.scenes.isEmpty
            case .markers: return viewModel.sceneMarkers.isEmpty
            case .clips: return viewModel.clips.isEmpty
            case .previews: return viewModel.previews.isEmpty
            case .pics: return false
            }
        }()

        let noSavedSceneStyleFilter: Bool = {
            switch reelsMode {
            case .clips: return reelsClipImageFilters.selectedFilter == nil
            case .scenes: return selectedFilter == nil
            case .markers: return selectedMarkerFilter == nil
            case .previews: return selectedPreviewFilter == nil
            case .pics: return reelsPicsFilters.selectedFilter == nil
            }
        }()
        let noLiveChipCriteria: Bool = {
            switch reelsMode {
            case .clips:
                return !reelsClipImageFilters.catalogFilterSortFABActive
            case .scenes:
                return !reelsSceneLiveChips.isLiveFilterActive && reelsCriteriaDocument.isEmpty
            case .markers:
                return !reelsMarkerLiveChips.isLiveFilterActive && reelsMarkerCriteriaDocument.isEmpty
            case .previews:
                return !reelsPreviewLiveChips.isLiveFilterActive && reelsCriteriaDocument.isEmpty
            case .pics:
                return !reelsPicsFilters.catalogFilterSortFABActive
            }
        }()
        let noCriteriaSet = noSavedSceneStyleFilter && noLiveChipCriteria && selectedPerformer == nil && selectedTags.isEmpty && selectedStudio == nil

        if noCriteriaSet && !newValue.isEmpty {
            let defaultId: String? = {
                switch reelsMode {
                case .scenes: return TabManager.shared.getDefaultFilterId(for: .reels)
                case .markers: return TabManager.shared.getDefaultMarkerFilterId(for: .reels)
                case .clips: return TabManager.shared.getDefaultClipFilterId(for: .reels)
                case .previews: return TabManager.shared.getDefaultPreviewFilterId(for: .reels)
                case .pics: return TabManager.shared.getDefaultFilterId(for: .images)
                }
            }()

            // Only kick an automatic fetch when the timeline is still empty (cold start). If the user is
            // already browsing with "no saved filter", a later `fetchSavedFilters` (e.g. opening the sheet)
            // must not inject the default filter and reset the feed.
            if isCurrentlyEmpty {
                if let defId = defaultId, let filter = newValue[defId] {
                    switch reelsMode {
                    case .scenes:
                        applySettings(sortBy: selectedSortOption, sceneFilter: filter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio)
                    case .markers:
                        applySettings(markerSortBy: selectedMarkerSortOption, markerFilter: filter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio)
                    case .clips:
                        reelsClipImageFilters.selectedFilter = filter
                        applySettings(clipSortBy: reelsClipImageFilters.selectedSortOption, clipFilter: filter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio)
                    case .previews:
                        selectedPreviewFilter = filter
                        applySettings(previewSortBy: StashDBViewModel.SceneSortOption(rawValue: TabManager.shared.getReelsDefaultSort(for: .previews) ?? "") ?? selectedSortOption, previewFilter: filter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio)
                    case .pics:
                        reelsPicsFilters.selectedFilter = filter
                        saveSessionState(for: .pics)
                        reelsPicsFilters.refetchImages(viewModel: reelsPicsViewModel, initial: true)
                    }
                } else {
                    let currentModeType = reelsMode.toModeType
                    let savedSortStr = TabManager.shared.getReelsDefaultSort(for: currentModeType)

                    switch reelsMode {
                    case .scenes:
                        let savedSort = StashDBViewModel.SceneSortOption(rawValue: savedSortStr ?? "") ?? .random
                        applySettings(sortBy: savedSort, sceneFilter: nil, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio, clearSceneFilter: true)
                    case .markers:
                        let savedSort = StashDBViewModel.SceneMarkerSortOption(rawValue: savedSortStr ?? "") ?? .random
                        applySettings(markerSortBy: savedSort, markerFilter: nil, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio, clearMarkerFilter: true)
                    case .clips:
                        let savedSort = StashDBViewModel.ImageSortOption(rawValue: savedSortStr ?? "") ?? .random
                        applySettings(clipSortBy: savedSort, clipFilter: nil, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio, clearClipFilter: true)
                    case .previews:
                        let savedSort = StashDBViewModel.SceneSortOption(rawValue: savedSortStr ?? "") ?? .random
                        applySettings(previewSortBy: savedSort, previewFilter: nil, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio, clearPreviewFilter: true)
                    case .pics:
                        if let savedSort = StashDBViewModel.ImageSortOption(rawValue: savedSortStr ?? "") {
                            reelsPicsFilters.selectedSortOption = savedSort
                        }
                        reelsPicsFilters.selectedFilter = nil
                        saveSessionState(for: .pics)
                    }
                }
                reelsSyncFilterSheetPresetAndLiveChips(savedFilters: newValue)
            } else {
                reelsSyncFilterSheetPresetRow()
            }
        }
    }

    /// Pause players while staying on Feeds (nav push or `reelsTabID` remount). Does **not** suspend
    /// the registry — that would race a remounted instance's autoplay.
    private func reelsPausePlaybackForLocalTeardown() {
        saveCurrentPositionIfPossible(for: reelsMode)
        savePlaybackCheckpoint(for: reelsMode)
        currentItemIsPlaying = false
        ReelsPlayerRegistry.pauseAll()
        NotificationCenter.default.post(name: .reelsPauseAllPlayers, object: nil)
        HandyManager.shared.stop()
        ButtplugManager.shared.stopAllDevices()
        LoveSpouseManager.shared.stop()
    }

    /// Pausiert alle registrierten Reels-Engines, beendet Zubehör-Sync und gibt die Audio-Session frei.
    /// Wichtig beim **Haupttab-Wechsel weg von Feeds**: SwiftUI-`TabView` ruft hier oft kein `onDisappear` auf.
    private func reelsStopPlaybackAndAccessories() {
        reelsPausePlaybackForLocalTeardown()
        ReelsPlayerRegistry.suspendPlayback()
        AudioSessionCoordinator.shared.releaseSoon()
    }

    /// Resume scroll item + mid-clip time and continue autoplay after returning to Feeds — from
    /// another tab or page as well as from the app background.
    private func reelsResumePlaybackAfterReturn() {
        guard coordinator.selectedTab == .reels, !isBeingReplaced else { return }

        ReelsPlayerRegistry.resumePlayback()

        // Tab leave mid-gesture / overlays can leave these stuck and block Feeds interaction.
        _ = reelsRevealChromeAfterScroll()
        isUserScrollingReels = false
        isRotating = false
        isMenuOpen = false
        isMediaZoomed = false
        currentItemShowRatingOverlay = false


        // Pics uses ImagesView muted autoplay and must not resume reel players / steal audio.
        if reelsMode == .pics { return }

        // Ensure the last visible item is still selected (TabView usually keeps @State).
        if currentVisibleSceneId == nil {
            restorePositionIfAvailable(for: reelsMode, forceIfPrefixMismatch: false)
            beginPagedRestoreIfNeeded()
            autoSelectFirstItem()
        }

        // Play first so the layer can decode a frame; seek follows on the next tick.
        currentItemIsPlaying = true
        playTrigger += 1

        DispatchQueue.main.async {
            guard self.coordinator.selectedTab == .reels else { return }
            self.isUserScrollingReels = false
            self.currentItemIsPlaying = true
            self.applySavedPlaybackCheckpointIfMatching()
            self.playTrigger += 1
        }
    }

    private var firstEnabledReelsMode: ReelsMode {
        ReelsMode(from: tabManager.enabledReelsModes.first ?? .scenes)
    }

    /// Clears warm lists / restore targets so a deep-link always rebuilds the timeline.
    private func prepareFreshFeedForDeepLink() {
        markRestartFeedFromTop()
        pendingRestoreId = nil
        currentVisibleSceneId = nil
        shouldScrollToTopAfterCriterionChange = true
        viewModel.clearReelsCriterionFrozenSnapshots()
        viewModel.forgetAllReelsFeedSignatures()
        viewModel.scenes = []
        viewModel.sceneMarkers = []
        viewModel.clips = []
        viewModel.previews = []
        reelsPicsViewModel.allImages = []
        for mode in [ReelsMode.scenes, .markers, .clips, .previews, .pics] {
            clearSavedPosition(for: mode)
        }
    }

    /// Applies a Feeds deep link. Prefer the remount-captured snapshot; if this instance was
    /// created earlier in the session (TabView kept it alive), fall back to the live coordinator.
    @discardableResult
    private func applyPendingReelsNavigationFromCoordinator() -> Bool {
        let link = !deepLink.isEmpty ? deepLink : coordinator.reelsDeepLink
        guard !didConsumeDeepLink, !link.isEmpty else { return false }
        didConsumeDeepLink = true
        // Drop coordinator copy so icon remounts / later appears cannot re-apply stale criteria.
        coordinator.clearReelsDeepLink()
        coordinator.suppressNextFeedsIconRemount = false
        prepareFreshFeedForDeepLink()

        let initialPerformer = link.performer
        let initialTags = link.tags
        let initialStudio = link.studio
        let targetModeStr = link.mode
        let picsPerformer = link.picsPerformer

        let intendedMode: ReelsMode? = {
            if let modeStr = targetModeStr {
                if modeStr == "Pics" { return .pics }
                return ReelsMode(rawValue: modeStr)
            }
            if link.clipFilter != nil { return .clips }
            if link.sceneFilter != nil { return .scenes }
            return nil
        }()
        if let intendedMode, reelsMode != intendedMode {
            skipNextReelsModeSessionRestore = true
        }

        if let modeStr = targetModeStr {
            if modeStr == "Pics" {
                reelsMode = .pics
            } else if let mode = ReelsMode(rawValue: modeStr) {
                reelsMode = mode
            }
        }

        // Legacy: Performer detail → Pics (Images 1/row)
        if let performer = picsPerformer {
            applyReelsPicsNavigation(performer: performer.toScenePerformer(), tags: [])
            return true
        }

        // After applying target mode: if we land on Pics (first enabled mode or explicit),
        // apply performer/tags there — do not drop them (old path skipped refetch / cleared tags).
        if reelsMode == .pics, initialPerformer != nil || !initialTags.isEmpty || initialStudio != nil {
            applyReelsPicsNavigation(performer: initialPerformer, tags: initialTags, studio: initialStudio)
            return true
        }

        // Dashboard image channel: Clips mode scoped to a saved image filter.
        if let clipFilter = link.clipFilter {
            reelsMode = .clips
            let sort = StashDBViewModel.ImageSortOption(rawValue: link.clipSort ?? "")
                ?? StashDBViewModel.ImageSortOption(rawValue: TabManager.shared.getReelsDefaultSort(for: .clips) ?? "")
                ?? .random
            reelsClipImageFilters.clearLiveChipsOnly()
            reelsClipImageFilters.selectedFilter = clipFilter
            reelsClipImageFilters.syncLiveChipsFromSelectedFilter(viewModel: viewModel)
            applySettings(clipSortBy: sort, clipFilter: clipFilter, mode: .clips)
            reelsSyncFilterSheetPresetAndLiveChips(savedFilters: viewModel.savedFilters)
            isInitialized = true
            return true
        }

        // Dashboard channel: Scenes mode scoped to the channel's saved filter. Map that
        // filter's own live chips (tags etc.) — do not keep leftover chips from another session.
        if let channelFilter = link.sceneFilter {
            reelsMode = .scenes
            let sort = StashDBViewModel.SceneSortOption(rawValue: link.sceneSort ?? "")
                ?? StashDBViewModel.SceneSortOption(rawValue: TabManager.shared.getReelsDefaultSort(for: .scenes) ?? "")
                ?? .random
            selectedSortOption = sort
            reelsClearActiveLiveChipsOnly()
            selectedFilter = channelFilter
            if let meta = channelFilter.stashyScenePresetMetadata, !meta.liveFragment.isEmpty {
                reelsMapLiveFragmentToActiveChips(meta.liveFragment)
            } else if let raw = channelFilter.filterDict {
                reelsMapLiveFragmentToActiveChips(raw)
            }
            applySettings(sortBy: sort, sceneFilter: channelFilter, mode: .scenes)
            reelsSyncFilterSheetPresetAndLiveChips(savedFilters: viewModel.savedFilters)
            isInitialized = true
            return true
        }

        if initialPerformer != nil || !initialTags.isEmpty || initialStudio != nil {
            // Before picking the mode: drop everything the session was still carrying, so only
            // the handed performer / tags / studio plus the mode's default sort survive.
            reelsClearSessionFiltersForDeepLink()
            let targetMode: ReelsMode = {
                if let modeStr = targetModeStr {
                    if modeStr == "Pics" { return .pics }
                    if let mode = ReelsMode(rawValue: modeStr) { return mode }
                }
                return firstEnabledReelsMode
            }()
            if reelsMode != targetMode {
                skipNextReelsModeSessionRestore = true
            }
            reelsMode = targetMode

            // A handed performer / tag / studio stands alone: the Settings default filter would
            // narrow it further and hide that performer's videos. Without one, the default applies.
            let handedCriterion = initialPerformer != nil || !initialTags.isEmpty || initialStudio != nil
            switch targetMode {
            case .scenes:
                let savedSortStr = TabManager.shared.getReelsDefaultSort(for: .scenes)
                let savedSort = StashDBViewModel.SceneSortOption(rawValue: savedSortStr ?? "") ?? .random
                let f = handedCriterion ? nil : TabManager.shared.getDefaultFilterId(for: .reels).flatMap { viewModel.savedFilters[$0] }
                selectedFilter = f
                applySettings(sortBy: savedSort, sceneFilter: f, performer: initialPerformer, tags: initialTags, studio: initialStudio, mode: .scenes, clearSceneFilter: f == nil)
            case .markers:
                let savedSortStr = TabManager.shared.getReelsDefaultSort(for: .markers)
                let savedSort = StashDBViewModel.SceneMarkerSortOption(rawValue: savedSortStr ?? "") ?? .random
                let f = handedCriterion ? nil : TabManager.shared.getDefaultMarkerFilterId(for: .reels).flatMap { viewModel.savedFilters[$0] }
                selectedMarkerFilter = f
                applySettings(markerSortBy: savedSort, markerFilter: f, performer: initialPerformer, tags: initialTags, studio: initialStudio, mode: .markers, clearMarkerFilter: f == nil)
            case .previews:
                let savedSortStr = TabManager.shared.getReelsDefaultSort(for: .previews)
                let savedSort = StashDBViewModel.SceneSortOption(rawValue: savedSortStr ?? "") ?? .random
                let f = handedCriterion ? nil : TabManager.shared.getDefaultPreviewFilterId(for: .reels).flatMap { viewModel.savedFilters[$0] }
                selectedPreviewFilter = f
                applySettings(previewSortBy: savedSort, previewFilter: f, performer: initialPerformer, tags: initialTags, studio: initialStudio, mode: .previews, clearPreviewFilter: f == nil)
            case .clips:
                let savedSortStr = TabManager.shared.getReelsDefaultSort(for: .clips)
                let savedSort = StashDBViewModel.ImageSortOption(rawValue: savedSortStr ?? "") ?? .random
                let f = handedCriterion ? nil : TabManager.shared.getDefaultClipFilterId(for: .reels).flatMap { viewModel.savedFilters[$0] }
                reelsClipImageFilters.selectedFilter = f
                applySettings(clipSortBy: savedSort, clipFilter: f, performer: initialPerformer, tags: initialTags, studio: initialStudio, mode: .clips, clearClipFilter: f == nil)
            case .pics:
                applyReelsPicsNavigation(performer: initialPerformer, tags: initialTags, studio: initialStudio)
                return true
            }
            reelsSyncFilterSheetPresetAndLiveChips(savedFilters: viewModel.savedFilters)
            isInitialized = true
            return true
        }

        if targetModeStr != nil {
            if reelsMode == .pics {
                // Mode-only handoff: normal Pics bootstrap (with default filter). Criterion
                // deep-links are handled above via `applyReelsPicsNavigation`.
                if selectedPerformer != nil || !selectedTags.isEmpty || selectedStudio != nil {
                    applyReelsPicsNavigation(performer: selectedPerformer, tags: selectedTags, studio: selectedStudio)
                } else {
                    bootstrapReelsPicsFiltersIfNeeded()
                    reelsPicsFilters.refetchImages(viewModel: reelsPicsViewModel, initial: true)
                    isInitialized = true
                }
            } else {
                isInitialized = true
            }
            return true
        }

        return false
    }

    /// Apply performer/tag/studio criteria to Feeds → Pics and fetch immediately.
    /// Deep-links drop the session's filter and start from the Settings default, like every
    /// other Feeds view; the handed criteria narrow it.
    private func applyReelsPicsNavigation(performer: ScenePerformer?, tags: [Tag], studio: SceneStudio? = nil) {
        reelsMode = .pics
        selectedPerformer = performer
        selectedTags = tags
        selectedStudio = studio

        if let raw = sessionSortRaw(for: .pics),
           let opt = StashDBViewModel.ImageSortOption(rawValue: raw) {
            reelsPicsFilters.selectedSortOption = opt
        } else if let def = TabManager.shared.getReelsDefaultSort(for: .pics),
                  let opt = StashDBViewModel.ImageSortOption(rawValue: def) {
            reelsPicsFilters.selectedSortOption = opt
        }

        // Drop the session's filter. A handed performer / tag / studio stands alone, like in the
        // other Feeds views: the Settings default filter would hide that performer's pictures.
        let handedCriterion = performer != nil || !tags.isEmpty || studio != nil
        reelsPicsFilters.suppressSettingsDefaultFilter = handedCriterion
        reelsPicsFilters.catalogPresetRowSelection = ""
        reelsPicsFilters.clearLiveChipsOnly()
        reelsPicsFilters.selectedFilter = handedCriterion ? nil : TabManager.shared.getDefaultFilterId(for: .images)
            .flatMap { viewModel.savedFilters[$0] ?? reelsPicsViewModel.savedFilters[$0] }
        reelsPicsViewModel.currentImageFilter = nil
        reelsPicsViewModel.imagePerformerIdFilter = performer?.id
        reelsPicsFilters.liveFilterTagIds = tags.map(\.id)
        reelsPicsFilters.liveFilterStudioIds = studio.map { [$0.id] } ?? []
        reelsPicsApplyHandedCriteria(onTopOf: reelsPicsFilters.selectedFilter)
        saveSessionState(for: .pics)

        reelsPicsFilters.refetchImages(viewModel: reelsPicsViewModel, initial: true)
        reelsSyncFilterSheetPresetAndLiveChips(savedFilters: viewModel.savedFilters)
        isInitialized = true
    }

    /// Session / Settings defaults for embedded Images 1/row (Pics).
    private func bootstrapReelsPicsFiltersIfNeeded() {
        // The Settings default applies to a criterion hand-off too — it is the baseline every
        // Feeds view starts from; the performer / tag / studio only narrows it further.
        reelsPicsFilters.suppressSettingsDefaultFilter = false
        if let fid = sessionFilterId(for: .pics) {
            reelsPicsFilters.selectedFilter = viewModel.savedFilters[fid] ?? reelsPicsViewModel.savedFilters[fid]
        } else if let defId = TabManager.shared.getDefaultFilterId(for: .images) {
            reelsPicsFilters.selectedFilter = viewModel.savedFilters[defId] ?? reelsPicsViewModel.savedFilters[defId]
        }
        if let raw = sessionSortRaw(for: .pics),
           let opt = StashDBViewModel.ImageSortOption(rawValue: raw) {
            reelsPicsFilters.selectedSortOption = opt
        } else if let def = TabManager.shared.getReelsDefaultSort(for: .pics),
                  let opt = StashDBViewModel.ImageSortOption(rawValue: def) {
            reelsPicsFilters.selectedSortOption = opt
        }
        reelsPicsViewModel.imagePerformerIdFilter = selectedPerformer?.id
        reelsPicsFilters.liveFilterTagIds = selectedTags.map(\.id)
        reelsPicsFilters.liveFilterStudioIds = selectedStudio.map { [$0.id] } ?? []
        if !selectedTags.isEmpty || selectedStudio != nil {
            reelsPicsApplyHandedCriteria(onTopOf: reelsPicsFilters.selectedFilter)
        }
        saveSessionState(for: .pics)
    }

    private func handleOnAppear() {
        ReelsPlayerRegistry.resumePlayback()
        reelsClipImageFilters.externalRefetchClips = { vm in
            refetchReelsClipsFromModel(vm)
        }

        ReelsSessionRAM.clearLegacyUserDefaultsIfNeeded()
        if let kind = reelsFeedKind(for: reelsMode) {
            viewModel.setActiveReelsFeed(kind)
        }

        // 0. Guard against rotation-triggered onAppear
        if isRotating {
            isRotating = false
            return
        }

        if viewModel.savedFilters.isEmpty {
            viewModel.fetchSavedFilters()
        }

        if applyPendingReelsNavigationFromCoordinator() {
            // Deep-link path runs its own fetch cycle — release the bootstrap guard
            // so the follow-up onAppear can complete normal initialization.
            isBootstrapping = false
            return
        }

        restoreSessionCriteria()
        let restoredCriterionOverlay = hasActiveCriterionOverlay

        // After the first full setup, re-onAppear must NOT re-run session restore /
        // autoSelectFirstItem (that reset scroll). Just resume autoplay + seek.
        if isInitialized {
            reelsResumePlaybackAfterReturn()
            return
        }

        // A bootstrap pass is already running (multi-onAppear remount) — let it finish
        // instead of issuing a duplicate initial fetch that resets the feed mid-mount.
        guard !isBootstrapping else { return }
        isBootstrapping = true

        let restartFromTop = shouldRestartFeedFromTop

        if !restartFromTop {
            restoreSessionRandomSeedIfAvailable()
        }

        // Restore session sort/filter for the current mode (prevents resetting to defaults on tab return)
        switch reelsMode {
        case .scenes:
            if let raw = sessionSortRaw(for: .scenes), let opt = StashDBViewModel.SceneSortOption(rawValue: raw) {
                selectedSortOption = opt
            }
            if let fid = sessionFilterId(for: .scenes) {
                selectedFilter = viewModel.savedFilters[fid]
            }
        case .markers:
            if let raw = sessionSortRaw(for: .markers), let opt = StashDBViewModel.SceneMarkerSortOption(rawValue: raw) {
                selectedMarkerSortOption = opt
            }
            if let fid = sessionFilterId(for: .markers) {
                selectedMarkerFilter = viewModel.savedFilters[fid]
            }
        case .clips:
            if let raw = sessionSortRaw(for: .clips), let opt = StashDBViewModel.ImageSortOption(rawValue: raw) {
                reelsClipImageFilters.selectedSortOption = opt
            }
            if let fid = sessionFilterId(for: .clips) {
                reelsClipImageFilters.selectedFilter = viewModel.savedFilters[fid]
            }
        case .previews:
            if let raw = sessionSortRaw(for: .previews), let opt = StashDBViewModel.SceneSortOption(rawValue: raw) {
                selectedSortOption = opt
            }
            if let fid = sessionFilterId(for: .previews) {
                selectedPreviewFilter = viewModel.savedFilters[fid]
            }
        case .pics:
            bootstrapReelsPicsFiltersIfNeeded()
        }
        // The restored filter has to reach the sheet's criteria document too — this path set
        // the selection without any sheet sync, so the sheet showed the filter's name with
        // every condition on "Any".
        reelsLoadCriteriaDocumentIfEmpty(for: reelsMode, savedFilters: viewModel.savedFilters)

        // Tab-bar icon → start of feed. Normal appear → restore last scroll position.
        if restartFromTop {
            pendingRestoreId = nil
            currentVisibleSceneId = nil
            clearSavedPosition(for: reelsMode)
            ReelsSessionRAM.setString(nil, forKey: reelsPlaybackCheckpointKey(for: reelsMode))
            if let kind = seedKind(for: reelsMode) {
                viewModel.refreshRandomSeed(for: kind)
                persistSessionRandomSeed(for: reelsMode)
            }
        } else {
            // IMPORTANT: Restore sort/filter BEFORE scroll position (Clips Created sorting).
            restorePositionIfAvailable(for: reelsMode, forceIfPrefixMismatch: false)
            beginPagedRestoreIfNeeded()
            autoSelectFirstItem()
        }
        
        // 1. Initialize reelsMode ONLY if current mode is disabled in settings
        let enabledTypes = tabManager.enabledReelsModes
        var currentEffectiveMode = reelsMode
        if !enabledTypes.contains(reelsMode.toModeType) {
            if let first = enabledTypes.first {
                currentEffectiveMode = ReelsMode(from: first)
                reelsMode = currentEffectiveMode
            }
        }

        let isCurrentlyEmpty: Bool = {
                switch reelsMode {
                case .scenes: return viewModel.scenes.isEmpty
                case .markers: return viewModel.sceneMarkers.isEmpty
                case .clips: return viewModel.clips.isEmpty
                case .previews: return viewModel.previews.isEmpty
                case .pics: return false
                }
            }()

            if isCurrentlyEmpty && !restartFromTop && !restoredCriterionOverlay {
                // Priority 2: Try to apply default filter
                let defaultId: String? = {
                    switch reelsMode {
                    case .scenes: return TabManager.shared.getDefaultFilterId(for: .reels)
                    case .markers: return TabManager.shared.getDefaultMarkerFilterId(for: .reels)
                    case .clips: return TabManager.shared.getDefaultClipFilterId(for: .reels)
                    case .previews: return TabManager.shared.getDefaultPreviewFilterId(for: .reels)
                    case .pics: return TabManager.shared.getDefaultFilterId(for: .images)
                    }
                }()
                    
                let hasFiltersArrived = !viewModel.savedFilters.isEmpty
                
                if defaultId != nil, !hasFiltersArrived {
                    // Wait for onChange(of: viewModel.savedFilters) to trigger applySettings.
                } else {
                    // Filters are ready OR no default filter is configured
                    var initialSceneFilter = selectedFilter
                    var initialMarkerFilter = selectedMarkerFilter
                    switch reelsMode {
                    case .scenes:
                        if initialSceneFilter == nil, let defId = defaultId, !restoredCriterionOverlay {
                            initialSceneFilter = viewModel.savedFilters[defId]
                        }
                    case .markers:
                        if initialMarkerFilter == nil, let defId = defaultId, !restoredCriterionOverlay {
                            initialMarkerFilter = viewModel.savedFilters[defId]
                        }
                    default:
                        if initialSceneFilter == nil, let defId = defaultId, !restoredCriterionOverlay {
                            initialSceneFilter = viewModel.savedFilters[defId]
                        }
                    }
                    
                    // Load saved sort for current mode
                    let currentModeType = reelsMode.toModeType
                    let savedSortStr = TabManager.shared.getReelsDefaultSort(for: currentModeType)
                    
                    // Apply based on mode
                    switch reelsMode {
                    case .scenes:
                        let savedSort = StashDBViewModel.SceneSortOption(rawValue: savedSortStr ?? "") ?? .random
                        selectedSortOption = savedSort
                        applySettings(sortBy: savedSort, sceneFilter: initialSceneFilter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio)
                    case .markers:
                        let savedSort = StashDBViewModel.SceneMarkerSortOption(rawValue: savedSortStr ?? "") ?? .random
                        selectedMarkerSortOption = savedSort
                        applySettings(markerSortBy: savedSort, markerFilter: initialMarkerFilter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio)
                    case .clips:
                        // Fetched via `ensureReelsClipsLoaded()` below (also covers warm remounts).
                        break
                    case .previews:
                        let savedSort = StashDBViewModel.SceneSortOption(rawValue: savedSortStr ?? "") ?? .random
                        selectedSortOption = savedSort
                        var prevFilter = selectedPreviewFilter
                        if prevFilter == nil, let defId = defaultId, !restoredCriterionOverlay {
                            prevFilter = viewModel.savedFilters[defId]
                        }
                        selectedPreviewFilter = prevFilter
                        applySettings(previewSortBy: savedSort, previewFilter: prevFilter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio)
                    case .pics:
                        bootstrapReelsPicsFiltersIfNeeded()
                    }
                    reelsSyncFilterSheetPresetAndLiveChips(savedFilters: viewModel.savedFilters)
                }
            } else if reelsMode == .pics, !restartFromTop {
                bootstrapReelsPicsFiltersIfNeeded()
                // Remount recreates the Pics VM — refetch when the warm scene VM has no pics list.
                if reelsPicsViewModel.allImages.isEmpty {
                    reelsPicsFilters.refetchImages(viewModel: reelsPicsViewModel, initial: true)
                }
            }

        if restartFromTop {
            refetchCurrentReelsModeFromTop()
        } else if restoredCriterionOverlay {
            syncFeedToCriterionOverlay()
        } else if reelsMode == .clips, !isWarmFeed(for: .clips) {
            ensureReelsClipsLoaded(rerollRandom: false)
        }

        persistSessionReelsMode()
        isInitialized = true
        clearRestartFeedFromTopFlag()
        if reelsMode != .pics, !isListEmpty {
            activateFeed()
        }
    }

    /// Tab-bar reselect: page-1 refetch for the active mode, first item selected when data arrives.
    private func refetchCurrentReelsModeFromTop() {
        shouldScrollToTopAfterCriterionChange = true
        pendingRestoreId = nil
        currentVisibleSceneId = nil
        switch reelsMode {
        case .scenes:
            applySettings(
                sortBy: selectedSortOption,
                sceneFilter: selectedFilter,
                performer: selectedPerformer,
                tags: selectedTags,
                studio: selectedStudio,
                mode: .scenes,
                rerollRandom: true
            )
        case .markers:
            applySettings(
                markerSortBy: selectedMarkerSortOption,
                markerFilter: selectedMarkerFilter,
                performer: selectedPerformer,
                tags: selectedTags,
                studio: selectedStudio,
                mode: .markers,
                rerollRandom: true
            )
        case .clips:
            ensureReelsClipsLoaded(rerollRandom: true)
        case .previews:
            applySettings(
                previewSortBy: selectedSortOption,
                previewFilter: selectedPreviewFilter,
                performer: selectedPerformer,
                tags: selectedTags,
                studio: selectedStudio,
                mode: .previews,
                rerollRandom: true
            )
        case .pics:
            bootstrapReelsPicsFiltersIfNeeded()
            reelsPicsFilters.refetchImages(viewModel: reelsPicsViewModel, initial: true)
        }
    }

    /// Cold / remount Clips: apply session-or-default sort/filter and fetch.
    private func ensureReelsClipsLoaded(rerollRandom: Bool = false) {
        let sortRaw = sessionSortRaw(for: .clips) ?? TabManager.shared.getReelsDefaultSort(for: .clips) ?? ""
        let sort = StashDBViewModel.ImageSortOption(rawValue: sortRaw) ?? reelsClipImageFilters.selectedSortOption
        reelsClipImageFilters.selectedSortOption = sort
        let fid = sessionFilterId(for: .clips) ?? TabManager.shared.getDefaultClipFilterId(for: .reels)
        reelsClipImageFilters.selectedFilter = fid.flatMap { viewModel.savedFilters[$0] }
        if !rerollRandom, isWarmFeed(for: .clips) {
            activateFeed()
            return
        }
        applySettings(
            clipSortBy: sort,
            clipFilter: reelsClipImageFilters.selectedFilter,
            performer: selectedPerformer,
            tags: selectedTags,
            studio: selectedStudio,
            mode: .clips,
            rerollRandom: rerollRandom
        )
    }

    private func handleModeChange(from oldValue: ReelsMode, to newValue: ReelsMode) {
        // When switching sub-tabs always pause immediately. Autoplay for the new *video*
        // mode is restored below; Pics embeds ImagesView and must not keep clip audio.
        persistSessionReelsMode(newValue)
        currentItemIsPlaying = false
        ReelsPlayerRegistry.pauseAll()
        NotificationCenter.default.post(name: .reelsPauseAllPlayers, object: nil)
        isMediaZoomed = false
        isUserScrollingReels = false
        feedActivationGeneration += 1

        if let kind = reelsFeedKind(for: newValue) {
            viewModel.abandonInactiveReelsFeeds(keeping: kind)
        } else {
            viewModel.setActiveReelsFeed(nil)
        }

        if skipNextReelsModeSessionRestore {
            skipNextReelsModeSessionRestore = false
            if newValue == .pics {
                NotificationCenter.default.post(name: .reelsTeardownAllPlayers, object: nil)
                currentVisibleSceneId = nil
            } else if !isListEmpty {
                activateFeed()
            }
            return
        }

        // Persist old mode position before clearing the active id (Pics teardown).
        saveCurrentPositionIfPossible(for: oldValue)

        if newValue == .pics {
            // Active row's `onDisappear` skips `cleanupPlayer` while still "active", so force
            // teardown and clear identity — otherwise Clips keep playing under Pics.
            NotificationCenter.default.post(name: .reelsTeardownAllPlayers, object: nil)
            currentVisibleSceneId = nil
        }

        restorePositionIfAvailable(for: newValue, forceIfPrefixMismatch: true)

        // An id from the old feed must not survive into the new one: `.scrollPosition(id:)`
        // stalls on a target that is not in the list, which is the black first item that
        // only recovers once the user scrolls. `autoSelectFirstItem` picks the new feed's
        // first item as soon as its data is in.
        if let expected = expectedPrefix(for: newValue),
           let current = currentVisibleSceneId,
           !current.hasPrefix(expected + "-") {
            currentVisibleSceneId = nil
        }

        beginPagedRestoreIfNeeded()

        // Restore session sort/filter (prefer session over defaults). With a performer / tag /
        // studio handed over from a detail page, no saved filter comes back on a mode switch:
        // the default filter would hide that performer's videos.
        let criterionOverlay = selectedPerformer != nil || !selectedTags.isEmpty || selectedStudio != nil
        switch newValue {
        case .scenes:
            let sortRaw = sessionSortRaw(for: .scenes) ?? TabManager.shared.getReelsDefaultSort(for: .scenes) ?? ""
            selectedSortOption = StashDBViewModel.SceneSortOption(rawValue: sortRaw) ?? selectedSortOption
            let defaultId = TabManager.shared.getDefaultFilterId(for: .reels)
            let fid = criterionOverlay ? nil : sessionFilterId(for: .scenes) ?? defaultId
            let f = fid != nil ? viewModel.savedFilters[fid!] : nil
            selectedFilter = f
        case .markers:
            let sortRaw = sessionSortRaw(for: .markers) ?? TabManager.shared.getReelsDefaultSort(for: .markers) ?? ""
            selectedMarkerSortOption = StashDBViewModel.SceneMarkerSortOption(rawValue: sortRaw) ?? selectedMarkerSortOption
            let defaultId = TabManager.shared.getDefaultMarkerFilterId(for: .reels)
            let fid = criterionOverlay ? nil : sessionFilterId(for: .markers) ?? defaultId
            let f = fid != nil ? viewModel.savedFilters[fid!] : nil
            selectedMarkerFilter = f
        case .clips:
            let sortRaw = sessionSortRaw(for: .clips) ?? TabManager.shared.getReelsDefaultSort(for: .clips) ?? ""
            reelsClipImageFilters.selectedSortOption = StashDBViewModel.ImageSortOption(rawValue: sortRaw) ?? reelsClipImageFilters.selectedSortOption
            let defaultId = TabManager.shared.getDefaultClipFilterId(for: .reels)
            let fid = criterionOverlay ? nil : sessionFilterId(for: .clips) ?? defaultId
            reelsClipImageFilters.selectedFilter = (fid != nil ? viewModel.savedFilters[fid!] : nil)
        case .previews:
            let sortRaw = sessionSortRaw(for: .previews) ?? TabManager.shared.getReelsDefaultSort(for: .previews) ?? ""
            selectedSortOption = StashDBViewModel.SceneSortOption(rawValue: sortRaw) ?? selectedSortOption
            let defaultId = TabManager.shared.getDefaultPreviewFilterId(for: .reels)
            let fid = criterionOverlay ? nil : sessionFilterId(for: .previews) ?? defaultId
            selectedPreviewFilter = (fid != nil ? viewModel.savedFilters[fid!] : nil)
        case .pics:
            bootstrapReelsPicsFiltersIfNeeded()
        }

        reelsSyncFilterSheetPresetAndLiveChips(for: newValue, savedFilters: viewModel.savedFilters)

        if newValue == .pics {
            bootstrapReelsPicsFiltersIfNeeded()
            reelsPicsFilters.refetchImages(viewModel: reelsPicsViewModel, initial: true)
            return
        }

        if isWarmFeed(for: newValue) {
            pendingFeedActivation = true
            activateFeed()
            return
        }

        pendingFeedActivation = true

        switch newValue {
        case .markers:
            applySettings(markerSortBy: selectedMarkerSortOption, markerFilter: selectedMarkerFilter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio, mode: newValue, clearMarkerFilter: criterionOverlay)
        case .scenes:
            applySettings(sortBy: selectedSortOption, sceneFilter: selectedFilter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio, mode: newValue, clearSceneFilter: criterionOverlay)
        case .clips:
            applySettings(clipSortBy: reelsClipImageFilters.selectedSortOption, clipFilter: reelsClipImageFilters.selectedFilter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio, mode: newValue, clearClipFilter: criterionOverlay)
        case .previews:
            applySettings(previewSortBy: selectedSortOption, previewFilter: selectedPreviewFilter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio, mode: newValue, clearPreviewFilter: criterionOverlay)
        case .pics:
            break
        }
    }

    @ViewBuilder
    private var loadingStateView: some View {
        StandardLoadingView(message: tr("loading_feeds"))
    }

    @ViewBuilder
    private var emptyStateView: some View {
        SharedEmptyStateView(
            icon: emptyStateIcon,
            title: emptyStateTitle,
            buttonText: tr("action_reload"),
            onRetry: retryCurrentFeedFetch
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyStateIcon: String {
        switch reelsMode {
        case .scenes: return "film"
        case .markers: return "bookmark.fill"
        case .clips: return "photo.on.rectangle.angled"
        case .previews: return "play.rectangle"
        case .pics: return "camera.fill"
        }
    }

    private var emptyStateTitle: String {
        switch reelsMode {
        case .scenes: return tr("empty_scenes_found")
        case .markers: return tr("empty_markers_found")
        case .clips: return tr("empty_clips_found")
        case .previews: return tr("empty_previews_found")
        case .pics: return tr("empty_images_found")
        }
    }

    private func retryCurrentFeedFetch() {
        switch reelsMode {
        case .scenes:
            applySettings(sortBy: selectedSortOption, sceneFilter: selectedFilter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio)
        case .markers:
            applySettings(markerSortBy: selectedMarkerSortOption, markerFilter: selectedMarkerFilter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio)
        case .clips:
            applySettings(clipSortBy: reelsClipImageFilters.selectedSortOption, clipFilter: reelsClipImageFilters.selectedFilter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio)
        case .previews:
            applySettings(previewSortBy: selectedSortOption, previewFilter: selectedPreviewFilter, performer: selectedPerformer, tags: selectedTags, studio: selectedStudio)
        case .pics: break
        }
    }

    @ViewBuilder
    private var errorStateView: some View {
        ConnectionErrorView(onRetry: retryCurrentFeedFetch)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Asks the server whether the generated file behind a marker / preview is actually there,
    /// and drops the ones that are not before the feed reaches them.
    ///
    /// Stash answers `findSceneMarkers` / `findScenes` with a stream URL for every item, whether
    /// the file was generated or not, and its filters cannot ask for "has a file". Only the
    /// request itself tells: a one-byte range is answered with 206 where the file exists and 404
    /// where it does not, which costs a single byte per item. HEAD is not allowed on those
    /// routes (405), hence the range. Anything other than 404 leaves the item in place — a
    /// timeout or an auth error must not empty the feed.
    ///
    /// Only the few rows ahead of the current one are asked about. Checking whole pages meant a
    /// library whose markers were never generated lost twenty rows in one go: the list collapsed
    /// under the finger and the feed stalled while it refilled. A rolling window removes them
    /// one or two at a time, ahead of where the user is.
    ///
    /// Previews only: markers play their scene's original file, which needs no generation.
    private func probeUpcomingMedia() {
        guard reelsMode == .previews else { return }
        let items = currentReelItems
        guard !items.isEmpty else { return }
        let start = currentVisibleSceneId
            .flatMap { id in items.firstIndex(where: { $0.id == id }) } ?? 0
        let window = items[start..<min(start + Self.mediaProbeLookahead, items.count)]
        let pending = window.filter { !mediaProbedItemIds.contains($0.id) && $0.videoURL != nil }
        guard !pending.isEmpty else { return }
        for item in pending { mediaProbedItemIds.insert(item.id) }

        Task { @MainActor in
            let missing = await withTaskGroup(of: String?.self) { group -> [String] in
                for item in pending {
                    guard let url = item.videoURL else { continue }
                    let id = item.id
                    group.addTask { await Self.generatedFileIsMissing(at: url) ? id : nil }
                }
                var ids: [String] = []
                for await id in group { if let id { ids.append(id) } }
                return ids
            }
            guard !missing.isEmpty else { return }
            let currentId = currentVisibleSceneId
            // The successor has to be read before the rows leave the list: the next surviving
            // row after the current one, not the feed's first row (that threw the user back
            // to the top).
            let successorId: String? = currentId.flatMap { id in
                let all = currentReelItems
                guard let index = all.firstIndex(where: { $0.id == id }) else { return nil }
                return all[(index + 1)...].first { !missing.contains($0.id) }?.id
            }
            unplayableItemIds.formUnion(missing)
            AppLog.debug("🎬 Reels: \(missing.count) item(s) without a generated file removed")
            // The row under the finger is gone: move to whatever took its place.
            if let currentId, missing.contains(currentId) {
                currentVisibleSceneId = successorId ?? currentReelItems.first?.id
                // Auto-advance is a play intent, even when a scroll phase paused the feed.
                currentItemIsPlaying = true
                reelsAutoAdvanceArmed = true
                playTrigger += 1
            }
            refillFeedAfterDrops()
            // The window moved up by whatever was dropped: look at what slid into it.
            probeUpcomingMedia()
        }
    }

    /// Rows ahead of the current one that are checked for a file.
    private static let mediaProbeLookahead = 4

    /// Dropped rows leave the feed short: the last rows of a page carry the paging trigger, and
    /// where a whole page had no files the feed ended up empty and reported "nothing found"
    /// while the server still had pages. Whenever too few rows are left, the next page is asked
    /// for directly.
    private func refillFeedAfterDrops() {
        guard reelsMode == .markers || reelsMode == .previews else { return }
        let items = currentReelItems
        let index = currentVisibleSceneId
            .flatMap { id in items.firstIndex(where: { $0.id == id }) } ?? 0
        // What counts is how much is left *ahead*: with dead rows the list can look long while
        // the playhead already sits on its last live row.
        guard items.count - index < Self.minimumRowsBeforeRefill else { return }
        switch reelsMode {
        case .markers:
            guard viewModel.hasMoreMarkers, !viewModel.isLoadingMarkers else { return }
            viewModel.loadMoreMarkers()
        case .previews:
            guard viewModel.hasMorePreviews, !viewModel.isLoadingMorePreviews else { return }
            viewModel.loadMorePreviews()
        default:
            break
        }
    }

    /// Rows that have to remain for the feed to page on its own again.
    private static let minimumRowsBeforeRefill = 5

    /// True only for a definite "this file does not exist".
    static func generatedFileIsMissing(at url: URL) async -> Bool {
        var request = authenticatedStashRequest(for: url)
        request.timeoutInterval = 12
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        do {
            let (_, response) = try await StashNetworking.session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return false }
            return http.statusCode == 404 || http.statusCode == 410
        } catch {
            return false
        }
    }

    /// Previews are files the server generates on demand; where that never happened the URL
    /// still exists and only playback finds out. Such an item is dropped from the feed and the
    /// next one takes over, instead of leaving a dead row in the rotation. Markers play the
    /// scene's original and only end up here when that failed for real (engine error twice,
    /// no source at all).
    private func handleUnplayableItem(_ item: ReelItemData) {
        guard reelsMode == .markers || reelsMode == .previews else { return }
        guard !unplayableItemIds.contains(item.id) else { return }
        // The successor has to be read before the item leaves the list — afterwards it cannot
        // be found in it any more, and the feed would stay on the dead row.
        let items = currentReelItems
        let successorId: String? = items.firstIndex(where: { $0.id == item.id })
            .map { $0 + 1 }
            .flatMap { $0 < items.count ? items[$0].id : nil }
        unplayableItemIds.insert(item.id)
        AppLog.debug("🎬 Reels: dropping \(item.id) — the server has no file for it")
        if currentVisibleSceneId == item.id {
            currentVisibleSceneId = successorId ?? currentReelItems.first?.id
            // Auto-advance is a play intent: a scroll phase may have cleared it, and the
            // successor's watchdog only kicks a row that wants to play.
            currentItemIsPlaying = true
            reelsAutoAdvanceArmed = true
            playTrigger += 1
        }
        refillFeedAfterDrops()
    }

    #if os(macOS)
    /// ↑ / ↓ on macOS: one item back / forward, animated like a swipe.
    private func stepFeed(by delta: Int) {
        let items = currentReelItems
        guard !items.isEmpty else { return }
        let index = items.firstIndex(where: { $0.id == currentVisibleSceneId }) ?? 0
        let target = min(max(index + delta, 0), items.count - 1)
        guard target != index else { return }
        withAnimation(.easeInOut(duration: 0.25)) {
            currentVisibleSceneId = items[target].id
        }
    }

    /// ← / → on macOS: seek the active row through the scrubber, like dragging it.
    private func seekFeed(by delta: Double) {
        let duration = scrubberState.duration
        guard duration > 1 else { return }
        let target = min(max(0, scrubberState.time + delta), duration)
        scrubberState.time = target
        scrubberState.seekTarget = target
    }
    #endif

    private func advanceToNextItem(from item: ReelItemData) {
        let items = currentReelItems
        guard let currentIndex = items.firstIndex(where: { $0.id == item.id }) else { return }
        let nextIndex = currentIndex + 1
        guard nextIndex < items.count else { return }
        currentVisibleSceneId = items[nextIndex].id
    }

    @ViewBuilder
    private func reelItemRow(index: Int, item: ReelItemData, itemCount: Int) -> some View {
        ReelItemView(
            isVerticalsFeed: reelsVerticals,
            item: item,
            currentVisibleSceneId: $currentVisibleSceneId,
            isMuted: $isMuted,
            isUIVisible: $isUIVisible,
            isPlaying: $currentItemIsPlaying,
            isUserScrolling: $isUserScrollingReels,
            showRatingOverlay: $currentItemShowRatingOverlay,
            scrubberState: scrubberState,
            onPerformerTap: { performer in
                applyPerformerFilter(performer)
            },
            onTagTap: { tag in
                // Add tag to existing selection (or toggle off if already selected)
                var newTags = selectedTags
                if newTags.contains(where: { $0.id == tag.id }) {
                    newTags.removeAll { $0.id == tag.id }
                } else {
                    newTags.append(tag)
                }
                applyTagsChange(newTags)
            },
            onRatingChanged: { rating in
                self.handleRatingChange(item: item, newRating: rating)
            },
            onOCounterChanged: { newCount in
                self.handleOCounterChange(item: item, newCount: newCount)
            },
            onPlayCountChanged: { newCount in
                self.handlePlayCountChange(item: item, newCount: newCount)
            },
            onVideoEnded: {
                self.advanceToNextItem(from: item)
            },
            onPlaybackUnavailable: {
                self.handleUnplayableItem(item)
            },
            viewModel: viewModel,
            playTrigger: playTrigger,
            isMenuOpen: $isMenuOpen,
            isZoomed: $isMediaZoomed,
            isRotating: $isRotating,
            revealScrollHiddenChrome: { reelsRevealChromeAfterScroll() },
            onInteraction: { }
        )
        .scrollDisabled(isMediaZoomed)
        .containerRelativeFrame([.horizontal, .vertical])
        .background(Color.black)
        .id(item.id)
        .onAppear {
            // Früher nachladen als nur beim vorletzten Eintrag — weniger Warten am Listenende.
            let prefetchDistance = 5
            if itemCount >= prefetchDistance, index >= itemCount - prefetchDistance {
                switch reelsMode {
                case .scenes: viewModel.loadMoreScenes()
                case .markers: viewModel.loadMoreMarkers()
                case .clips: viewModel.loadMoreClips()
                case .previews: viewModel.loadMorePreviews()
                case .pics: break
                }
            }
        }
    }

    /// Initial (page-1) load of the feed that is on screen.
    private var isActiveFeedLoadingInitial: Bool {
        switch reelsMode {
        case .scenes: return viewModel.isLoadingScenes
        case .markers: return viewModel.isLoadingMarkers
        case .clips: return viewModel.isLoadingClips
        case .previews: return viewModel.isLoadingPreviews
        case .pics: return false
        }
    }

    /// After a criteria change: select and show the new timeline's first item, once.
    private func scrollToTopIfRequested(items: [ReelItemData], proxy: ScrollViewProxy) {
        guard shouldScrollToTopAfterCriterionChange, !isActiveFeedLoadingInitial,
              let first = items.first?.id else { return }
        shouldScrollToTopAfterCriterionChange = false
        pendingRestoreId = nil
        currentVisibleSceneId = first
        DispatchQueue.main.async {
            withAnimation(nil) {
                proxy.scrollTo(first, anchor: .top)
            }
        }
    }

    @ViewBuilder
    private func reelsListView() -> some View {
        let items = currentReelItems

        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        reelItemRow(index: index, item: item, itemCount: items.count)
                    }
                }
                .scrollTargetLayout()
            }
            #if os(macOS)
            .modifier(MacFeedsKeyboard(
                isEnabled: !isMenuOpen,
                onStep: { stepFeed(by: $0) },
                onSeek: { seekFeed(by: $0) },
                onTogglePlay: { currentItemIsPlaying.toggle() },
                onToggleMute: {
                    isMuted.toggle()
                    ScenePlayerMute.remember(isMuted)
                }
            ))
            #else
            .focusable(false)
            .focusEffectDisabled()
            #endif
            .scrollTargetBehavior(.paging)
            .scrollDisabled(isMenuOpen)
            .scrollPosition(id: scrollPositionBinding)
            .scrollContentBackground(.hidden)
            .background(Color.black)
            .onScrollPhaseChange { oldPhase, newPhase in
                let wasDriftSuppressed = reelsScrollDelaysPagingIdentityDrift(oldPhase)
                let driftSuppressed = reelsScrollDelaysPagingIdentityDrift(newPhase)
                AppLog.debug("🎬 RS: scroll phase \(oldPhase) → \(newPhase) playing=\(currentItemIsPlaying) current=\(currentVisibleSceneId ?? "nil")")
                if !wasDriftSuppressed && driftSuppressed {
                    reelsWasPlayingBeforeScrollGesture = currentItemIsPlaying
                }
                reelsUpdateChromeAutoHide(for: newPhase)
                if driftSuppressed {
                    isUserScrollingReels = true
                    currentItemIsPlaying = false
                    ReelsPlayerRegistry.pauseAll()
                    NotificationCenter.default.post(name: .reelsPauseAllPlayers, object: nil)
                } else {
                    // Restore play intent before clearing the scroll flag so `ReelItemView` never sees
                    // `!isUserScrolling && !isPlaying` for a frame (play button / thumbnail flash).
                    if reelsWasPlayingBeforeScrollGesture || reelsAutoAdvanceArmed {
                        currentItemIsPlaying = true
                    }
                    reelsAutoAdvanceArmed = false
                    isUserScrollingReels = false
                    if pendingFeedActivation {
                        requestFeedActivation()
                    }
                }
            }
            .onChange(of: items.count) { _, _ in
                continuePagedRestoreIfNeeded()
                snapToPendingRestoreIfLoaded(using: proxy)
                scrollToTopIfRequested(items: items, proxy: proxy)
            }
            // A full first page has the same count as the old one, so `items.count` alone never
            // fired after a criteria change — the jump to the new first item waits for the load.
            .onChange(of: isActiveFeedLoadingInitial) { _, loading in
                guard !loading else { return }
                scrollToTopIfRequested(items: items, proxy: proxy)
            }
            .onAppear {
                reelsListMounted = true
                // When returning from the loading overlay, items.count may already
                // be at N (first page) but no onChange fires. Ensure paged restore
                // resumes and attempt a snap if the target is already loaded.
                continuePagedRestoreIfNeeded()
                snapToPendingRestoreIfLoaded(using: proxy)

                if shouldScrollToTopAfterCriterionChange, let first = items.first?.id {
                    shouldScrollToTopAfterCriterionChange = false
                    pendingRestoreId = nil
                    currentVisibleSceneId = first
                    DispatchQueue.main.async {
                        withAnimation(nil) {
                            proxy.scrollTo(first, anchor: .top)
                        }
                    }
                }

                if pendingFeedActivation || currentVisibleSceneId == nil {
                    requestFeedActivation()
                }
            }
            .onDisappear {
                reelsListMounted = false
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { handleFeedResize(width: $0) }
        }
    }

    /// The feed's width changes when the interface turns and when the iPhone Duo folds or unfolds
    /// (which needs no change of device orientation at all). Height-only changes such as the
    /// keyboard don't count. Playback pauses for the transition, then resumes.
    private func handleFeedResize(width: CGFloat) {
        let previous = feedSizeBox.size.width
        feedSizeBox.size.width = width
        guard previous > 0, abs(width - previous) > 1 else { return }
        ReelsTabBarLayout.invalidateCache()
        #if os(iOS)
        feedSizeBox.generation += 1
        let generation = feedSizeBox.generation
        if !isRotating {
            withAnimation(.easeInOut(duration: 0.3)) { isRotating = true }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            guard generation == feedSizeBox.generation else { return }
            withAnimation { isRotating = false }
        }
        #endif
    }

    /// Scrolls to pending restore target once it's present in the list. No overlay,
    /// no blocking — UI already shows first item. Just a single scroll-snap.
    private func snapToPendingRestoreIfLoaded(using proxy: ScrollViewProxy) {
        guard let target = pendingRestoreId else { return }
        guard currentReelItems.contains(where: { $0.id == target }) else { return }

        pendingRestoreId = nil
        ReelsPlayerRegistry.pauseAll()
        currentVisibleSceneId = target

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            withAnimation(nil) {
                proxy.scrollTo(target, anchor: .top)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                // The snap's scroll animation emits drift-suppressed phases that can
                // strand the scroll flag; reset it alongside the play intent.
                self.isUserScrollingReels = false
                self.currentItemIsPlaying = true
            }
        }
    }


    /// Match expanding-dock menu chrome.
    private var reelsTopChromePillHeight: CGFloat { StashyExpandingDock.activeHeight }

    /// Section chrome: mode pills · StashSync/Settings trailing.
    /// Criterion chips + O/Rating sit outside the bar (over the feed).
    @ViewBuilder
    private func reelsNavBar(currentItem: ReelItemData?) -> some View {
        // O-Counter / Rating live in the info overlay next to mute/play; this row only carries chips.
        let showsRateChrome = false
        let hasActiveCriterionChips = selectedPerformer != nil || !selectedTags.isEmpty || selectedStudio != nil
        let showsCriterionRow = hasActiveCriterionChips
        let prefersBottom = StashyChromePlacement.prefersBottom

        VStack(spacing: 0) {
            if prefersBottom, showsCriterionRow {
                reelsCriterionAndRateRow(
                    currentItem: currentItem,
                    hasActiveCriterionChips: hasActiveCriterionChips,
                    showsRateChrome: showsRateChrome
                )
            }

            StashySectionChromeBar {
                HStack(spacing: 8) {
                    reelsModeDock
                        .frame(maxWidth: .infinity, alignment: .leading)

                    HStack(spacing: 6) {
                        #if !os(tvOS)
                        ReelsAIMotionPill(pillHeight: reelsTopChromePillHeight,
                                          isPicsMode: reelsMode == .pics)
                        #endif
                        // Delete sits left of the settings, for the item on screen (not in Pics,
                        // which deletes from its own image list). A marker deletes only itself.
                        if reelsMode != .pics, showsDeleteActions, let currentItem {
                            reelsDeletePill(for: currentItem)
                        }
                        reelsSortMenu
                        reelsFilterSortPill
                    }
                    .fixedSize()
                }
                .frame(minHeight: reelsTopChromePillHeight)
                // The same air toward the content that `StashyTopNavNameDropdownRow` and the Home
                // breadcrumb give their rows (else Feeds sat 4 pt shorter). On the whole row, not
                // the mode dock alone: there it pushed the filter pill 2 pt below the dock chips.
                .padding(StashyChromePlacement.prefersBottom ? .top : .bottom, 4)
                .padding(.horizontal, StashyExpandingDock.edgePadding)
                .padding(.vertical, 6)
            }

            if !prefersBottom, showsCriterionRow {
                reelsCriterionAndRateRow(
                    currentItem: currentItem,
                    hasActiveCriterionChips: hasActiveCriterionChips,
                    showsRateChrome: showsRateChrome
                )
            }
        }
        .opacity(isUIVisible && !isChromeScrollHidden ? 1 : 0)
        // Slide towards the screen edge it sits on; Reduce Motion keeps the plain fade.
        .offset(y: isChromeScrollHidden && !reduceMotion
                 ? (prefersBottom ? StashyChromeAutoHide.slideDistance : -StashyChromeAutoHide.slideDistance)
                 : 0)
        .animation(.easeInOut(duration: 0.2), value: isUIVisible)
        .animation(StashyChromeAutoHide.animation(reduceMotion: reduceMotion), value: isChromeScrollHidden)
    }

    @ViewBuilder
    private func reelsCriterionAndRateRow(
        currentItem: ReelItemData?,
        hasActiveCriterionChips: Bool,
        showsRateChrome: Bool
    ) -> some View {
        HStack(spacing: 8) {
            if hasActiveCriterionChips {
                reelsCriterionChipsRow
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Spacer(minLength: 0)
            }

            if showsRateChrome {
                reelsRateChrome(currentItem: currentItem)
            }
        }
        .frame(minHeight: reelsTopChromePillHeight)
        .padding(.horizontal, StashyExpandingDock.edgePadding)
        .padding(.vertical, 6)
        .colorScheme(.dark)
    }

    /// Every enabled feed, as the Home library menu has its views: one native menu named after the
    /// open feed.
    private var reelsModeItems: [StashyNavMenuItem] {
        tabManager.enabledReelsModes.map { type in
            if type == .verticals {
                return StashyNavMenuItem(id: Self.verticalsDockID, title: type.defaultTitle, systemImage: type.icon)
            }
            let mode = ReelsMode(from: type)
            return StashyNavMenuItem(id: mode.rawValue, title: mode.toModeType.defaultTitle, systemImage: mode.icon)
        }
    }

    private var reelsModeSelectionID: String {
        reelsVerticals && reelsMode == .scenes ? Self.verticalsDockID : reelsMode.rawValue
    }

    @ViewBuilder
    private var reelsModeDock: some View {
        let items = reelsModeItems
        let current = items.first { $0.id == reelsModeSelectionID }
        Menu {
            Picker(tr("feed"), selection: Binding(
                get: { reelsModeSelectionID },
                set: { selectReelsDockEntry($0) }
            )) {
                ForEach(items, id: \.id) { item in
                    Label(item.title, systemImage: item.systemImage).tag(item.id)
                }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: current?.systemImage ?? reelsMode.icon)
                    .font(.system(size: 14, weight: .semibold))
                Text(current?.title ?? reelsMode.toModeType.defaultTitle)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 11, weight: .bold))
            }
            .foregroundStyle(Color.onAppTint)
            .padding(.horizontal, StashyExpandingDock.activeHorizontalPadding)
            .frame(height: StashyExpandingDock.activeHeight)
            .stashyChromeFill(shape: Capsule(style: .continuous), activeColor: appearanceManager.tintColor)
            .contentShape(Capsule(style: .continuous))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .stashyNeutralMenuItems()
        .fixedSize()
        .accessibilityLabel("\(tr("feed")), \(current?.title ?? reelsMode.toModeType.defaultTitle)")
        .accessibilityHint(tr("hint_chooses_which_feed_mode_to"))
    }

    private static let verticalsDockID = "Verticals"

    /// Dock tap. Verticals and Scenes share `reelsMode == .scenes`; switching between them swaps
    /// the scene criteria document, so each keeps its own filter (Verticals starts on portrait).
    private func selectReelsDockEntry(_ id: String) {
        if id == Self.verticalsDockID {
            guard !(reelsVerticals && reelsMode == .scenes) else { return }
            if reelsMode == .scenes {
                setReelsVerticals(true)
                reelsApplySceneLiveFromSheet()
            } else {
                reelsMode = .scenes
                // After the mode change has restored the Scenes session.
                DispatchQueue.main.async {
                    setReelsVerticals(true)
                    reelsApplySceneLiveFromSheet()
                }
            }
            return
        }
        guard let mode = ReelsMode(rawValue: id) else { return }
        if reelsVerticals {
            setReelsVerticals(false)
            if mode == .scenes, reelsMode == .scenes {
                reelsApplySceneLiveFromSheet()
                return
            }
        }
        guard mode != reelsMode else { return }
        reelsMode = mode
    }

    private func setReelsVerticals(_ on: Bool) {
        guard on != reelsVerticals else { return }
        let current = reelsCriteriaDocument.objectFilter
        if on {
            reelsParkedSceneCriteria = current
            reelsParkedSceneFilter = selectedFilter
            if !reelsVerticalsVisited {
                reelsVerticalsVisited = true
                reelsParkedVerticalFilter = TabManager.shared.getDefaultVerticalFilterId(for: .reels)
                    .flatMap { viewModel.savedFilters[$0] }
                reelsParkedVerticalCriteria = reelsParkedVerticalFilter?.filterDict ?? [:]
            }
            selectedFilter = reelsParkedVerticalFilter
            reelsCriteriaDocument.load(reelsParkedVerticalCriteria)
        } else {
            reelsParkedVerticalCriteria = current
            reelsParkedVerticalFilter = selectedFilter
            selectedFilter = reelsParkedSceneFilter
            reelsCriteriaDocument.load(reelsParkedSceneCriteria)
        }
        reelsVerticals = on
    }

    @ViewBuilder
    private var reelsCriterionChipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if let performer = selectedPerformer {
                    Button(action: { applyClearPerformerOnly() }) {
                        HStack(spacing: StashyExpandingDock.iconLabelSpacing) {
                            Image(systemName: "xmark")
                                .font(.system(size: 11, weight: .bold))
                            Text(performer.name)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                        }
                        .foregroundColor(.white.opacity(StashyExpandingDock.inactiveIconOpacity))
                        .modifier(StashyChromePillStyle(height: reelsTopChromePillHeight))
                    }
                    .buttonStyle(.plain)
                }

                if let studio = selectedStudio {
                    Button(action: { applyClearStudioOnly() }) {
                        HStack(spacing: StashyExpandingDock.iconLabelSpacing) {
                            Image(systemName: "xmark")
                                .font(.system(size: 11, weight: .bold))
                            Text(studio.name)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                        }
                        .foregroundColor(.white.opacity(StashyExpandingDock.inactiveIconOpacity))
                        .modifier(StashyChromePillStyle(height: reelsTopChromePillHeight))
                    }
                    .buttonStyle(.plain)
                }

                ForEach(selectedTags) { tag in
                    Button(action: {
                        var newTags = selectedTags
                        newTags.removeAll { $0.id == tag.id }
                        applyTagsChange(newTags)
                    }) {
                        HStack(spacing: StashyExpandingDock.iconLabelSpacing) {
                            Image(systemName: "xmark")
                                .font(.system(size: 11, weight: .bold))
                            Text("#\(tag.name)")
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                        }
                        .foregroundColor(.white.opacity(StashyExpandingDock.inactiveIconOpacity))
                        .modifier(StashyChromePillStyle(height: reelsTopChromePillHeight))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    /// "Name - Title" on one line, plain text. Name applies the performer filter.
    @ViewBuilder
    /// Performer und Titel untereinander — nebeneinander mit "-" war der Titel
    /// bei längeren Namen fast immer abgeschnitten.
    private func reelsNameTitleLine(item: ReelItemData) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            let performers = item.performers
            let showsAddPerformer = appearanceManager.isEditModeEnabled
            if performers.count == 1, !showsAddPerformer, let performer = performers.first {
                reelsPerformerNameButton(performer)
            } else if performers.count > 1 || showsAddPerformer {
                // Alle Performer wie in Pics ("A & B"); bei vielen scrollt die Zeile,
                // `.id` setzt den Scroll-Offset pro Item zurück. Das "+" hängt am Ende.
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(Array(performers.enumerated()), id: \.element.id) { idx, performer in
                            reelsPerformerNameButton(performer)
                            if idx < performers.count - 1 {
                                Text("&")
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundColor(.white.opacity(0.75))
                            }
                        }
                        if showsAddPerformer {
                            AddPerformerPlusButton { openPerformerEditor(for: item) }
                                .padding(.leading, performers.isEmpty ? 0 : 4)
                        }
                    }
                    // Room for the 44 pt hit area; the negative padding below gives the
                    // layout height back so the title doesn't move.
                    .padding(.vertical, AddPerformerPlusButton.hitInset)
                }
                .padding(.vertical, -AddPerformerPlusButton.hitInset)
                .id(item.id)
            }
            reelsTitleText(item: item)
        }
    }

    private func reelsPerformerNameButton(_ performer: ScenePerformer) -> some View {
        Button(action: { applyPerformerFilter(performer) }) {
            Text(performer.name)
                .font(.subheadline.weight(.bold))
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .foregroundColor(.white)
                .lineLimit(1)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tr("action_filter_by_arg", performer.name))
    }

    /// Overlapping avatars for every performer (same stacking as the Pics header).
    /// Up to three fit; with more the stack scrolls horizontally, reset per item.
    @ViewBuilder
    private func reelsPerformerAvatarStack(item: ReelItemData) -> some View {
        let performers = item.performers
        let size = StashyExpandingDock.circleSize
        let overlap: CGFloat = 10
        let visibleCount = min(performers.count, 3)
        // +4 leaves room for the 2pt ring the ScrollView would otherwise clip.
        let stackWidth = size + CGFloat(visibleCount - 1) * (size - overlap) + 4
        // Clips (and Pics) are image feeds — open the Images tab, not Galleries/Scenes.
        let initialTab: PerformerDetailView.DetailTab? = (reelsMode == .clips || reelsMode == .pics) ? .images : nil
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: -overlap) {
                ForEach(performers) { performer in
                    NavigationLink(
                        destination: PerformerDetailView(
                            performer: performer.toPerformer(),
                            initialTab: initialTab
                        )
                    ) {
                        performerThumbnail(performer)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(performer.name)
                }
            }
            .padding(2)
        }
        .scrollDisabled(performers.count <= visibleCount)
        .frame(width: stackWidth, height: size + 4)
        .id(item.id)
    }

    @ViewBuilder
    private func reelsTitleText(item: ReelItemData) -> some View {
        if let title = item.title, !title.isEmpty {
            if let scene = item.titleLinkScene {
                // Read when the page opens, not when this row was drawn.
                let scrubber = scrubberState
                let isCurrent = item.id == currentVisibleSceneId
                NavigationLink(destination: LazyView {
                    let live: Double? = isCurrent ? scrubber.time : nil
                    return SceneDetailView(scene: item.titleLinkScene(livePosition: live) ?? scene, autoPlay: item.titleLinkAutoPlays(livePosition: live), autoPlayStartAt: item.titleLinkStartAt)
                }) {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                        .foregroundColor(.white.opacity(0.85))
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
            } else {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .foregroundColor(.white.opacity(0.85))
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private func reelsRateChrome(currentItem: ReelItemData?) -> some View {
        let oCounter = currentItem?.oCounter ?? 0
        let rating100 = currentItem?.rating100 ?? 0
        let stars = max(0, min(5, Int(round(Double(rating100) / 20.0))))

        HStack(spacing: 8) {
            Button {
                if let item = currentItem {
                    handleOCounterChange(item: item, newCount: oCounter + 1)
                }
            } label: {
                VStack(spacing: 2) {
                    Image(systemName: oCounter > 0 ? AppearanceManager.shared.oCounterIconFilled : AppearanceManager.shared.oCounterIcon)
                        .font(.system(size: StashyExpandingDock.iconSize, weight: .semibold))
                        .foregroundColor(.white.opacity(oCounter > 0 ? 1.0 : StashyExpandingDock.inactiveIconOpacity))
                    Text("\(oCounter)")
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(.white.opacity(StashyExpandingDock.inactiveIconOpacity))
                }
                .opacity(currentItem == nil ? 0.35 : 1.0)
                .modifier(StashyChromePillStyle(height: StashyExpandingDock.stackedButtonSize, width: StashyExpandingDock.stackedButtonSize, hashtagColors: true))
            }
            .buttonStyle(.plain)
            .disabled(currentItem == nil)
            .accessibilityLabel(tr("o_count"))
            .oCounterRemovalMenu(
                count: oCounter,
                onRemoveOne: {
                    if let item = currentItem {
                        handleOCounterChange(item: item, newCount: max(0, oCounter - 1), mutation: .decrement)
                    }
                },
                onReset: {
                    if let item = currentItem {
                        handleOCounterChange(item: item, newCount: 0, mutation: .reset)
                    }
                }
            )

            Group {
                if let item = currentItem {
                    Menu {
                        Button {
                            handleRatingChange(item: item, newRating: 0)
                        } label: {
                            HStack {
                                Text(tr("action_clear_rating"))
                                if stars == 0 { Image(systemName: "checkmark") }
                            }
                        }
                        Divider()
                        ForEach(1...5, id: \.self) { s in
                            Button {
                                handleRatingChange(item: item, newRating: s * 20)
                            } label: {
                                HStack {
                                    Text(String(repeating: "★", count: s))
                                    if stars == s { Image(systemName: "checkmark") }
                                }
                            }
                        }
                    } label: {
                        VStack(spacing: 2) {
                            Image(systemName: "star.fill")
                                .font(.system(size: StashyExpandingDock.iconSize, weight: .semibold))
                                .foregroundColor(.white.opacity(stars > 0 ? 1.0 : StashyExpandingDock.inactiveIconOpacity))
                            Text("\(stars)")
                                .font(.caption2.weight(.semibold))
                                .foregroundColor(.white.opacity(StashyExpandingDock.inactiveIconOpacity))
                        }
                        .modifier(StashyChromePillStyle(height: StashyExpandingDock.stackedButtonSize, width: StashyExpandingDock.stackedButtonSize, hashtagColors: true))
                    }
                    .buttonStyle(.plain)
                } else {
                    VStack(spacing: 2) {
                        Image(systemName: "star.fill")
                            .font(.system(size: StashyExpandingDock.iconSize, weight: .semibold))
                        Text("0")
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundColor(.white.opacity(0.35))
                    .modifier(StashyChromePillStyle(height: StashyExpandingDock.stackedButtonSize, width: StashyExpandingDock.stackedButtonSize, hashtagColors: true))
                }
            }
            .accessibilityLabel(tr("rating"))

            // Optional (Settings › Feeds): a marker at the current position of a whole scene.
            if tabManager.feedsAddMarkerButton, reelsMode == .scenes,
               case .scene(let scene)? = currentItem, currentItem?.playbackSegment == nil {
                Button {
                    resumesAfterMarkerSheet = currentItemIsPlaying
                    currentItemIsPlaying = false
                    feedsMarkerDraft = FeedsMarkerDraft(scene: scene, seconds: max(0, scrubberState.time))
                } label: {
                    Image(systemName: "plus.square.fill.on.square.fill")
                        .font(.system(size: StashyExpandingDock.iconSize, weight: .semibold))
                        .foregroundColor(.white.opacity(StashyExpandingDock.inactiveIconOpacity))
                        .modifier(StashyChromePillStyle(height: StashyExpandingDock.stackedButtonSize, width: StashyExpandingDock.stackedButtonSize, hashtagColors: true))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("action_add_marker"))
            }
        }
        .fixedSize()
    }

    /// Changes whenever the marker dots on the time bar have to be read again.
    private var feedsMarkerDotsKey: String {
        "\(reelsMode.rawValue)|\(currentVisibleSceneId ?? "")|\(viewModel.scenes.count)|\(feedsMarkerRevision)"
    }

    private func toggleFeedsMute() {
        isMuted.toggle()
        ScenePlayerMute.remember(isMuted)
    }

    // MARK: - Scrubber bar
    @ViewBuilder
    private func reelsScrubberBar(currentItem: ReelItemData?) -> some View {
        if let item = currentItem {
            if item.isAnimated || FeedsScrubberAccessory.isAvailable {
                // GIFs don't have a scrubber; don't reserve scrubber space (it pushed the overlay too high).
                // From iOS 26.1 the bar lives in the tab bar's accessory slot instead.
                EmptyView()
            } else {
                IsolatedScrubberBar(
                    state: scrubberState,
                    isUIVisible: isUIVisible,
                    playPause: AetherTimeBarPlayPause(isPlaying: currentItemIsPlaying) { currentItemIsPlaying.toggle() },
                    mute: AetherTimeBarMute(isMuted: isMuted) { toggleFeedsMute() }
                )
            }
        }
    }

    /// Info overlay above the scrubber (performer/title + item hashtags + mute/play circles).
    @ViewBuilder
    private func reelsInfoOverlay(currentItem: ReelItemData?) -> some View {
        let isVideo = currentItem.map { $0.videoURL != nil && !$0.isAnimated } ?? false
        // A tap hides every part but, for clips with "Keep Rating Visible", the rate pills.
        let hidesChrome = !isUIVisible
        let hidesRate = hidesChrome && !(keepsClipRatingVisible && reelsMode == .clips)
        VStack(alignment: .leading, spacing: 0) {
            if let item = currentItem {
                // Own row above the performer line — the circles used to sit inside it and
                // squeezed the title/tag column on narrow screens.
                // Avatar · (name - title / tags) on the leading side, the control stack trailing.
                HStack(alignment: .bottom, spacing: 8) {
                    HStack(alignment: .center, spacing: 10) {
                        if !item.performers.isEmpty {
                            reelsPerformerAvatarStack(item: item)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            reelsNameTitleLine(item: item)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .fullScreenChromeHidden(hidesChrome)
                    Spacer(minLength: 8)

                    // O-Counter · Rating side by side on the trailing edge; mute sits in the
                    // time bar beside play / pause.
                    VStack(alignment: .trailing, spacing: 8) {
                        if reelsMode != .pics {
                            reelsRateChrome(currentItem: item)
                                .fullScreenChromeHidden(hidesRate)
                        }

                        // Animated clips (GIF/WebP) have no player, but with continuous play on
                        // the button pauses the auto-advance, like it does for stills in Pics.
                        // Videos play and pause from the time bar; only an animated clip, which has
                        // no time bar, keeps a button here.
                        let pausesAdvance = item.isAnimated && TabManager.shared.reelsContinuousPlay
                        if !isVideo && pausesAdvance {
                            ChromePillIconButton(
                                systemImage: currentItemIsPlaying ? "pause.fill" : "play.fill",
                                enabled: true,
                                accessibilityLabel: currentItemIsPlaying ? tr("action_pause") : tr("action_play")
                            ) {
                                currentItemIsPlaying.toggle()
                            }
                            .fullScreenChromeHidden(hidesChrome)
                        }
                    }
                }
                .padding(.horizontal, StashyExpandingDock.edgePadding)

                // Hashtags on their own full-width row under the title/controls row —
                // the trailing button stack no longer squeezes them.
                let tags = item.tags
                // Tag Suggestion (stashy+, off by default) shares this row, so
                // it also has to exist for an untagged clip.
                let showsTagRow = !tags.isEmpty
                    || appearanceManager.isEditModeEnabled
                    || AITagSuggestionManager.shared.isActive
                Group {
                    if showsTagRow {
                        // "+" stays put at the leading edge; only the tags scroll.
                        HStack(spacing: 6) {
                            if appearanceManager.isEditModeEnabled {
                                Button {
                                    tagEditorTarget = item.aiTagTarget
                                } label: {
                                    // A bare symbol is shorter than a line
                                    // of text, which made this pill smaller
                                    // than the tag chips beside it.
                                    Image(systemName: "plus")
                                        .font(.system(size: 12, weight: .bold))
                                        .frame(height: tagChipGlyphHeight)
                                        .foregroundColor(.white.opacity(0.8))
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 4)
                                        .stashyGlass(shape: Capsule())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(tr("action_add_tags"))
                            }
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(tags) { tag in
                                        Button(action: {
                                            var newTags = selectedTags
                                            if newTags.contains(where: { $0.id == tag.id }) {
                                                newTags.removeAll { $0.id == tag.id }
                                            } else {
                                                newTags.append(tag)
                                            }
                                            applyTagsChange(newTags)
                                        }) {
                                            Text("#\(tag.name)")
                                                .font(.system(size: 12, weight: .semibold))
                                                .foregroundColor(.white.opacity(0.8))
                                                .padding(.horizontal, 9)
                                                .padding(.vertical, 4)
                                                .stashyGlass(shape: Capsule())
                                        }
                                        .buttonStyle(.plain)
                                        .contextMenu {
                                            let target = item.aiTagTarget
                                            if appearanceManager.isEditModeEnabled,
                                               tag.id != target.primaryTagId {
                                                Button(role: .destructive) {
                                                    removeTag(tag, from: target)
                                                } label: {
                                                    Label(tr("action_remove_tag"), systemImage: "trash")
                                                }
                                            }
                                        }
                                    }

                                    // Tag Suggestion (stashy+, off by default).
                                    AITagSuggestionBar(target: item.aiTagTarget) { _ in }
                                }
                            }
                            // Fresh identity per item: without it SwiftUI reuses the
                            // row and the next clip inherits however far the previous
                            // one was scrolled sideways.
                            .id(item.id)
                        }
                    } else {
                        Color.clear.opacity(0)
                    }
                }
                .frame(height: 24)
                .padding(.top, 8)
                .padding(.horizontal, StashyExpandingDock.edgePadding)
                .fullScreenChromeHidden(hidesChrome)
            }
        }
        .padding(.bottom, 0)
        .colorScheme(.dark)
        .animation(.easeInOut(duration: 0.2), value: isUIVisible)
        .allowsHitTesting(!isMenuOpen)
    }

    @ViewBuilder
    private func performerThumbnail(_ performer: ScenePerformer, size: CGFloat = StashyExpandingDock.circleSize) -> some View {
        Circle()
            .fill(appearanceManager.tintColor.opacity(0.2))
            .frame(width: size, height: size)
            .overlay {
                if let url = performer.thumbnailURL {
                    CustomAsyncImage(url: url) { loader in
                        if let img = loader.image {
                            img.resizable()
                                .scaledToFill()
                                // Head-and-shoulders shots lose the face to a centred crop.
                                .frame(width: size, height: size, alignment: .top)
                        } else {
                            Image(systemName: "person.fill")
                                .foregroundColor(.white.opacity(0.7))
                        }
                    }
                } else {
                    Image(systemName: "person.fill")
                        .foregroundColor(.white.opacity(0.7))
                }
            }
            .clipShape(Circle())
            .overlay(Circle().stroke(appearanceManager.tintColor, lineWidth: 2))
    }

    @ViewBuilder
    private var reelsFilterSortFAB: some View {
        reelsFilterSortPill
    }

    private var reelsQuickFilterMenuActive: Bool {
        switch reelsMode {
        case .pics:
            return reelsPicsFilters.selectedFilter != nil || !reelsPicsFilters.catalogPresetRowSelection.isEmpty
        case .clips:
            return reelsClipImageFilters.selectedFilter != nil || !reelsClipImageFilters.catalogPresetRowSelection.isEmpty
        default:
            return false
        }
    }

    @ViewBuilder
    private var reelsQuickFilterPill: some View {
        let filtersModel: DetailLinkedImagesFilterModel = {
            switch reelsMode {
            case .pics: return reelsPicsFilters
            default: return reelsClipImageFilters
            }
        }()
        let filterSourceVM: StashDBViewModel = {
            if reelsMode == .pics {
                return reelsPicsViewModel.savedFilters.isEmpty ? viewModel : reelsPicsViewModel
            }
            return viewModel
        }()
        let serverFilters = filtersModel.sortedServerImageFilters(viewModel: filterSourceVM)
        let selection = filtersModel.catalogPresetRowSelection
        Menu {
            Button {
                applyReelsQuickFilterSelection("")
            } label: {
                HStack {
                    Text(tr("empty_filter"))
                    if selection.isEmpty && filtersModel.selectedFilter == nil {
                        Image(systemName: "checkmark")
                    }
                }
            }

            if !serverFilters.isEmpty {
                Section(tr("saved_filters")) {
                    ForEach(serverFilters) { filter in
                        Button {
                            applyReelsQuickFilterSelection(ListLivePresetTag.serverRow(filter.id))
                        } label: {
                            HStack {
                                Text(filter.name)
                                if selection == ListLivePresetTag.serverRow(filter.id)
                                    || (selection.isEmpty && filtersModel.selectedFilter?.id == filter.id) {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            }

            if !filtersModel.localCatalogPresets.isEmpty {
                Section(tr("presets")) {
                    ForEach(filtersModel.localCatalogPresets) { preset in
                        Button {
                            applyReelsQuickFilterSelection(ListLivePresetTag.localRow(preset.id))
                        } label: {
                            HStack {
                                Text(preset.name)
                                if selection == ListLivePresetTag.localRow(preset.id) {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.system(size: StashyExpandingDock.iconSize, weight: .semibold))
                .foregroundColor(
                    reelsQuickFilterMenuActive
                        ? appearanceManager.tintColor
                        : .white.opacity(StashyExpandingDock.inactiveIconOpacity)
                )
                .frame(width: StashyExpandingDock.iconSize, height: StashyExpandingDock.iconSize)
                .modifier(StashyChromePillStyle(height: reelsTopChromePillHeight, iconOnly: true))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tr("filter"))
        .accessibilityHint(tr("hint_chooses_saved_filter_or_preset"))
    }

    private func applyReelsQuickFilterSelection(_ rowId: String) {
        switch reelsMode {
        case .pics:
            reelsPicsFilters.refreshLocalPresets()
            // Prefer Pics VM; fall back to Reels VM for saved-filter lookup if Pics hasn't loaded yet.
            let filterSource = reelsPicsViewModel.savedFilters.isEmpty ? viewModel : reelsPicsViewModel
            reelsPicsFilters.catalogPresetRowSelection = rowId
            reelsPicsFilters.handlePresetSelection(rowId, viewModel: filterSource)
            // Ensure fetch hits the embedded Images list VM.
            if filterSource !== reelsPicsViewModel {
                reelsPicsFilters.refetchImages(viewModel: reelsPicsViewModel, initial: true)
            }
            saveSessionState(for: .pics)
        case .clips:
            reelsClipImageFilters.refreshLocalPresets()
            reelsClipImageFilters.catalogPresetRowSelection = rowId
            reelsClipImageFilters.handlePresetSelection(rowId, viewModel: viewModel)
            refetchReelsClipsFromModel(viewModel)
        default:
            break
        }
    }

    /// The feed's quick sorts as Home's lists have them: one native menu showing the active sort's
    /// icon and direction. Each feed changes its sort exactly as its filter sheet does.
    @ViewBuilder
    private var reelsSortMenu: some View {
        switch reelsMode {
        case .scenes, .previews:
            CatalogQuickSortMenu(mode: .scenes, sort: selectedSortOption) { changeReelsSceneSortFromSheet($0) }
        case .markers:
            CatalogQuickSortMenu(mode: .sceneMarkers, sort: selectedMarkerSortOption) { changeReelsMarkerSortFromSheet($0) }
        case .clips:
            CatalogQuickSortMenu(mode: .images, sort: reelsClipImageFilters.selectedSortOption) { new in
                reelsClipImageFilters.changeSortOption(to: new, viewModel: viewModel)
                refetchReelsClipsFromModel(viewModel)
            }
        case .pics:
            CatalogQuickSortMenu(mode: .images, sort: reelsPicsFilters.selectedSortOption) { new in
                reelsPicsFilters.changeSortOption(to: new, viewModel: reelsPicsViewModel)
            }
        }
    }

    private func reelsDeletePill(for item: ReelItemData) -> some View {
        Button {
            reelsItemToDelete = item
            showDeleteConfirmation = true
        } label: {
            Image(systemName: "trash")
                .font(.system(size: StashyExpandingDock.iconSize, weight: .semibold))
                .foregroundColor(.white.opacity(StashyExpandingDock.inactiveIconOpacity))
                .frame(width: StashyExpandingDock.iconSize, height: StashyExpandingDock.iconSize)
                .modifier(StashyChromePillStyle(height: reelsTopChromePillHeight, iconOnly: true))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tr("action_delete"))
    }

    private var reelsFilterSortPill: some View {
        Button {
            switch reelsMode {
            case .scenes, .markers, .previews:
                reelsRefreshSceneLivePresets()
                SceneLivePresetTag.migrateLegacySelection(&reelsSceneLiveSheetPresetSelection)
                SceneLivePresetTag.migrateLegacySelection(&reelsMarkerLiveSheetPresetSelection)
                SceneLivePresetTag.migrateLegacySelection(&reelsPreviewLiveSheetPresetSelection)
                reelsSyncFilterSheetPresetRow()
                showReelsSceneFilterSheet = true
            case .clips:
                reelsClipImageFilters.refreshLocalPresets()
                reelsSyncClipCatalogPresetPickerSelection()
                reelsClipImageFilters.showFilterSortSheet = true
            case .pics:
                reelsPicsFilters.refreshLocalPresets()
                reelsPicsFilters.prepareCatalogFilterSortSheetUI(viewModel: reelsPicsViewModel)
                reelsPicsFilters.showFilterSortSheet = true
            }
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: StashyExpandingDock.iconSize, weight: .semibold))
                .foregroundColor(.white.opacity(StashyExpandingDock.inactiveIconOpacity))
                .frame(width: StashyExpandingDock.iconSize, height: StashyExpandingDock.iconSize)
                .modifier(StashyChromePillStyle(height: reelsTopChromePillHeight, iconOnly: true))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tr("action_filter_and_sort_2"))
    }
}

#if !os(tvOS)
/// Isolated from ``ReelsViewBody`` so AI Motion intensity ticks cannot rebuild Feeds
/// (and restack the video layer over the filter-sheet menu).
private struct ReelsAIMotionPill: View {
    let pillHeight: CGFloat
    let isPicsMode: Bool
    @ObservedObject private var aetherRoute = ReelsAetherRouteState.shared
    @ObservedObject private var stashSyncManager = StashSyncManager.shared
    @ObservedObject private var handyManager = HandyManager.shared
    @ObservedObject private var buttplugManager = ButtplugManager.shared
    @ObservedObject private var loveSpouseManager = LoveSpouseManager.shared
    @ObservedObject private var plusManager = StashyPlusManager.shared
    @AppStorage("video_sync_enabled") private var isVideoSyncEnabled = false

    /// AI Motion works on the engine's item-backed routes; only the software route
    /// (nothing to analyse) hides the control.
    private var isBlockedByEngineRoute: Bool {
        aetherRoute.activeRowUsesSoftwareRoute
    }

    private var showsButton: Bool {
        plusManager.isUnlocked && isVideoSyncEnabled && !isPicsMode && !isBlockedByEngineRoute
    }

    private var isActive: Bool {
        stashSyncManager.isSyncing
            || handyManager.isStashSyncMode
            || buttplugManager.isStashSyncMode
            || loveSpouseManager.isStashSyncMode
    }

    var body: some View {
        if showsButton {
            Button {
                HapticManager.selection()
                stashSyncManager.setSyncing(!isActive)
            } label: {
                Image(systemName: isActive ? "bolt.horizontal.fill" : "bolt.horizontal")
                    .font(.system(size: StashyExpandingDock.iconSize, weight: .semibold))
                    .foregroundColor(.white.opacity(isActive ? 1.0 : StashyExpandingDock.inactiveIconOpacity))
                    .frame(width: StashyExpandingDock.iconSize, height: StashyExpandingDock.iconSize)
                    .modifier(StashyChromePillStyle(height: pillHeight, iconOnly: true))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(AIMotionCopy.name)
            .accessibilityValue(isActive ? tr("on") : tr("off"))
            .accessibilityHint(tr("hint_toggles_device_sync_for_current"))
        }
    }
}
#endif

extension ReelsViewBody {
    @ViewBuilder
    private var modeMenu: some View {
        reelsModeDock
    }

}

// MARK: - Reel thumbnail-first video (hide AV layer until first frame is ready)

/// Steuert die Thumbnail→Video-Überblendung: `true`, sobald die Engine ihr **erstes Frame**
/// gemeldet hat (`onFirstFrame`). Vorher bleibt der schwarze Hintergrund stehen.
private final class ReelItemVideoSurfaceReadiness: ObservableObject {
    @Published private(set) var showsDecodedVideo: Bool = false

    /// Neue Session auf dieser Zeile: bis zum ersten Frame gilt wieder „kein Bild“.
    func reset() {
        showsDecodedVideo = false
    }

    /// Die Engine hat ein dekodiertes Frame gemeldet → Überblendung freigeben.
    func markFrameReady() {
        showsDecodedVideo = true
    }
}

struct ReelItemView: View {
    /// Clips are images: they follow Images' scaling instead of the Feeds fill switch.
    @AppStorage(ImageScalingMode.clipsKey) private var imageScalingRaw = ""
    /// Verticals counts plays by its own rule (Settings › Playback › Feeds).
    var isVerticalsFeed: Bool = false
    let item: ReelsViewBody.ReelItemData
    @Binding var currentVisibleSceneId: String?
    
    var isActive: Bool {
        item.id == currentVisibleSceneId
    }

    /// `scrollPosition` can mark the next row active before paging finishes; defer player work until scrolling settles.
    private var isPlaybackActive: Bool {
        isActive && !isUserScrolling
    }

    /// Playback engine for this row — one per row, created lazily by `setupPlayer`.
    @State private var aetherEngine: AetherSceneEngine?
    /// Scrub preview stills for this row. Only the active row ever asks it for a frame,
    /// so only the active row can open a decode context.
    @StateObject private var scrubThumbs = ReelsScrubThumbnailProvider()
    @State private var animationAdvanceTimer: Timer?
    @ObservedObject var tabManager = TabManager.shared
    
    // Playback State
    @Binding var isMuted: Bool
    @Binding var isUIVisible: Bool
    @Binding var isPlaying: Bool
    @Binding var isUserScrolling: Bool
    @Binding var showRatingOverlay: Bool
    let scrubberState: ScrubberState
    var onPerformerTap: (ScenePerformer) -> Void
    var onTagTap: (Tag) -> Void
    var onRatingChanged: (Int?) -> Void
    var onOCounterChanged: (Int) -> Void
    var onPlayCountChanged: (Int) -> Void
    var onVideoEnded: () -> Void = {}
    /// The row gave up on this item: its file is not on the server. The feed drops it.
    var onPlaybackUnavailable: () -> Void = {}
    @ObservedObject var viewModel: StashDBViewModel
    var playTrigger: Int
    @Environment(\.verticalSizeClass) var verticalSizeClass
    /// Bumped on each `setupPlayer` / `cleanupPlayer` so an in-flight engine load
    /// cannot claim this row after the user has scrolled away.
    @State private var playerSetupGeneration: Int = 0
    /// The watchdog rebuilds a failed engine exactly once per row; after that the error stands.
    @State private var didRebuildAfterEngineError = false
    /// Set once the row has given up on playback — surfaced instead of a silent black cell.
    @State private var engineErrorMessage: String?
    @State private var showTagsOverlay = false
    @State private var playbackWatchdogTask: Task<Void, Never>?
    /// Asks the server whether this row's file exists at all once playback produced nothing.
    @State private var mediaProbeTask: Task<Void, Never>?
    @Binding var isMenuOpen: Bool
    @Binding var isZoomed: Bool
    @Binding var isRotating: Bool
    /// Shape of the space this item has, not of the screen or device.
    @State private var isTallerThanWide = true
    @State private var mediaSizeBox = LiveSizeBox()
    @State private var showStashSyncSheet = false
    @State private var isFastForwarding = false
    /// Steps the playhead forward while held when the Feeds hold speed exceeds the engine's
    /// native cap (2× for video).
    @State private var fastForwardBoostTimer: Timer?
    /// Hold on the left half: like `AetherSceneSurface.setRewinding` — paused, the playhead
    /// steps back every 0.25 s at the Feeds hold speed, playback resumes on release.
    @State private var isRewinding = false
    @State private var rewindTimer: Timer?
    @State private var rewindPosition: Double = 0
    /// Where and when the hold began: each tick seeks to start − elapsed × speed, so the rate
    /// holds however long a seek or a late timer tick takes.
    @State private var rewindStart: (position: Double, date: Date) = (0, Date())
    @State private var wasPlayingBeforeRewind = false
    /// Brings back chrome that faded out while swiping; true when it was hidden (the tap is then spent on that).
    var revealScrollHiddenChrome: () -> Bool = { false }
    var onInteraction: () -> Void
    @StateObject private var videoSurfaceReadiness = ReelItemVideoSurfaceReadiness()
    /// Live decoded size (accounts for clip rotation / preferredTransform).
    @State private var playbackPresentationSize: CGSize? = nil
    @State private var playbackActivityTracker = ScenePlaybackActivityTracker()
    /// Skipped Reels must not hit `sceneAddPlay` / `sceneSaveActivity` (those set last_played).
    @State private var didCreditReelsWatch = false
    /// Seconds actually watched on this row — what "Count as played — Feeds" measures. The
    /// row's start position (resume / Feeds start / marker) and seeks add nothing.
    @State private var reelsWatchClock = PlayCountWatchClock()
    @State private var heldReelsPlayDuration: Double = 0
    /// Marker rows: the segment end has been acted on (loop seek / advance) and must not fire
    /// again until the playhead is back inside the segment.
    @State private var segmentEndHandled = false
    /// Marker rows: the scene's scrubber sprites, looked up on the first scrub.
    @State private var scrubSprites: SceneScrubSprites?
    @State private var didResolveScrubSprites = false

    /// The row's segment with its end pulled in to the file length the engine reports.
    private var effectivePlaybackSegment: ReelPlaybackSegment? {
        item.playbackSegment?.clamped(toFileDuration: aetherDuration)
    }

    /// Engine-level loop at end of file: only for rows that play a whole file. A segment row
    /// loops (or advances) at its segment end itself — the engine's loop would restart at 0.
    private var engineLoopsAtEnd: Bool {
        item.playbackSegment == nil && rowStartTime <= 0 && !TabManager.shared.reelsContinuousPlay
    }

    /// File time the row starts at and loops back to: a marker's segment start, a scene's
    /// Feeds start position (Settings › Playback), 0 for everything else.
    private var rowStartTime: Double {
        if let segment = item.playbackSegment { return segment.start }
        if case .scene(let scene) = item { return ReelsSceneStartPositions.start(for: scene) }
        return 0
    }

    /// Settings › Playback › Feeds "Count as played" (Scenes / Verticals each their own rule).
    private var reelsMinWatchSecondsBeforePlayCredit: Double {
        max(0, isVerticalsFeed ? TabManager.shared.playCountVerticalsSeconds : TabManager.shared.playCountFeedsSeconds)
    }

    /// Scenes + markers contribute watch time to the parent scene; previews/clips do not.
    private var tracksPlaybackActivity: Bool {
        switch item {
        case .scene, .marker: return true
        case .preview, .clip: return false
        }
    }

    private var clipImage: StashImage? {
        if case .clip(let image) = item { return image }
        return nil
    }

    /// Width / height of a clip's picture, so a fitted video's surface ends where the picture
    /// does and the Background setting shows around it (the surface itself is black).
    private var clipAspectRatio: CGFloat? {
        guard clipImage != nil else { return nil }
        if let size = playbackPresentationSize, size.width > 1, size.height > 1 {
            return size.width / size.height
        }
        if let file = clipImage?.visual_files?.first, let w = file.width, let h = file.height, w > 0, h > 0 {
            return CGFloat(w) / CGFloat(h)
        }
        return nil
    }

    private var shouldFill: Bool {
        if clipImage != nil {
            return ImageScalingMode.resolveClips(imageScalingRaw)
                .fills(mediaIsPortrait: !effectiveContentIsLandscape, spaceIsPortrait: isTallerThanWide)
        }
        // Only fill if the setting is enabled
        guard tabManager.reelsFillHeight else { return false }

        if isTallerThanWide {
            return !effectiveContentIsLandscape
        } else {
            return effectiveContentIsLandscape
        }
    }

    /// Immersive fill stops at the scrubber bottom (above capsules + tab bar). When chrome is hidden, full height.
    /// Applied only to the video layer / web image — not to page layout (keeps paging intact).
    private var immersiveBottomInset: CGFloat {
        guard shouldFill, isUIVisible else { return 0 }
        return ReelsImmersiveChromeLayout.videoBottomInset()
    }

    /// True when playing pixels are wider than tall (rotation-aware for clips).
    private var effectiveContentIsLandscape: Bool {
        if let size = playbackPresentationSize, size.width > 1, size.height > 1 {
            return size.width > size.height
        }
        return !item.isPortrait
    }

    var body: some View {
        applyModifiers(mainContent)
    }

    @ViewBuilder
    private var mainContent: some View {
        ZStack(alignment: .bottom) {
            mediaLayer
                .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                    mediaSizeBox.size = size
                    let tall = size.height > size.width
                    if tall != isTallerThanWide { isTallerThanWide = tall }
                }
                // Only the x edge: the global frame's y runs with every paging frame.
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minX } action: { minX in
                    mediaSizeBox.minX = minX
                }
            playbackErrorOverlay
            fastForwardOverlay
            playButtonOverlay
            bottomBarOverlay
        }
        // A row that cannot play must not leave the chrome hidden (immersive mode / a tap):
        // the error then covered a black screen with no way to the modes, filter or next item.
        .onChange(of: engineErrorMessage) { _, message in
            if message != nil, !isUIVisible { isUIVisible = true }
        }
    }
}

extension ReelItemView {
    func applyModifiers<V: View>(_ content: V) -> some View {
        let v1 = applyBasicModifiers(content)
        let v2 = applyPlaybackLifecycleModifiers(v1)
        let v4 = applyOverlayModifiers(v2)
        return applyStashSyncModifiers(v4)
    }

    @ViewBuilder
    private func applyBasicModifiers<V: View>(_ content: V) -> some View {
        content
            .buttonStyle(.plain)
            .background(Color.black)
            .focusable(false)
            .focusEffectDisabled()
    }

    @ViewBuilder
    private func applyPlaybackLifecycleModifiers<V: View>(_ content: V) -> some View {
        content
            .onAppear {
                // Critical: do **not** call `setupPlayer()` for off-screen rows. During
                // fast scroll every flashed cell would otherwise open a decode session —
                // that saturates the device and the Stash server.
                if isActive && !isUserScrolling {
                    setupPlayer()
                    onInteraction()
                    if item.isAnimated { startAnimationAdvanceTimer() }
                } else {
                    // Deferred autoplay: after a filter change, onAppear can run before
                    // `currentVisibleSceneId` is set. Retry shortly if this row became active.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        guard !ReelsPlayerRegistry.isPlaybackSuspended else { return }
                        if isActive && isPlaying && !isRotating && !isUserScrolling {
                            if aetherEngine == nil { setupPlayer() }
                            aetherPlayIfAllowed()
                        }
                    }
                }
                armPlaybackWatchdog()
            }
            .onDisappear {
                // LazyVStack can call `onDisappear` briefly while the row is still the centered reel; tearing down
                // the active engine there causes a second flash when paging settles. The watchdog stays
                // armed for the same reason: dropping a dead neighbour reshuffles the stack, and a
                // disarmed active row with a dead file never reported it — the feed sat on a black row.
                guard !isActive else { return }
                disarmPlaybackWatchdog()
                shutdownScrubPreview()
                cleanupPlayer()
                cancelAnimationAdvanceTimer()
            }
            .onReceive(NotificationCenter.default.publisher(for: .reelsPauseAllPlayers)) { _ in
                // Robust pause: when paging/scrolling starts, pause immediately even if
                // `currentVisibleSceneId` (and thus `isActive`) hasn't updated yet.
                if isActive { AppLog.debug("🎬 RS: pauseAll hits active row \(item.id)") }
                aetherPause()
                syncPlaybackActivityPosition()
                playbackActivityTracker.stop()
            }
            .onReceive(NotificationCenter.default.publisher(for: .reelsTeardownAllPlayers)) { _ in
                cleanupPlayer()
                cancelAnimationAdvanceTimer()
            }
            .unmutesOnHardwareVolume($isMuted)
            .onChange(of: isMuted) { _, newValue in
                aetherSetMuted(newValue)
            }
            .onChange(of: isActive) { _, newValue in
                AppLog.debug("🎬 RS: row \(item.id) active=\(newValue) scrolling=\(isUserScrolling) playing=\(isPlaying) engine=\(aetherEngine != nil)")
                if newValue {
                    guard !isUserScrolling else { return }
                    if aetherEngine == nil {
                        setupPlayer()
                    } else {
                        refreshAetherCallbacks()
                    }
                    if isPlaying && !isRotating {
                        aetherPlayIfAllowed()
                    }
                    onInteraction()
                    if item.isAnimated { startAnimationAdvanceTimer() }
                    // Deferred play: ensure player starts even if isPlaying binding
                    // hasn't propagated yet (e.g. after filter change resets state).
                    DispatchQueue.main.async {
                        guard !ReelsPlayerRegistry.isPlaybackSuspended else { return }
                        if self.isActive && self.isPlaying && !self.isRotating && !self.isUserScrolling {
                            self.aetherPlayIfAllowed()
                        }
                    }
                    armPlaybackWatchdog()
                } else {
                    disarmPlaybackWatchdog()
                    if isUserScrolling {
                        aetherPause()
                        cancelAnimationAdvanceTimer()
                    } else {
                        cleanupPlayer()
                        cancelAnimationAdvanceTimer()
                    }
                }
            }
            .onChange(of: isUserScrolling) { _, scrolling in
                if scrolling {
                    // Pause is handled by `ReelsPauseAllPlayers` from `onScrollPhaseChange`; avoid a second
                    // `pause()` here (can flash the current video layer on touch / drag start).
                    if item.isAnimated { cancelAnimationAdvanceTimer() }
                    return
                }
                if !isActive {
                    cleanupPlayer()
                    cancelAnimationAdvanceTimer()
                    return
                }
                if item.isAnimated {
                    if tabManager.reelsContinuousPlay {
                        startAnimationAdvanceTimer()
                    }
                    onInteraction()
                    return
                }
                if aetherEngine == nil {
                    setupPlayer()
                } else {
                    refreshAetherCallbacks()
                }
                if isPlaying && !isRotating {
                    aetherPlayIfAllowed()
                }
                onInteraction()
                DispatchQueue.main.async {
                    guard !ReelsPlayerRegistry.isPlaybackSuspended else { return }
                    if self.isActive && self.isPlaying && !self.isRotating && !self.isUserScrolling {
                        self.aetherPlayIfAllowed()
                    }
                }
                // A row that became active mid-scroll skipped the arming in `onChange(of: isActive)`.
                armPlaybackWatchdog()
            }
            .onChange(of: tabManager.reelsContinuousPlay) { _, enabled in
                aetherSetLoops(continuousPlay: enabled)
                if item.isAnimated {
                    if enabled && isActive {
                        startAnimationAdvanceTimer()
                    } else {
                        cancelAnimationAdvanceTimer()
                    }
                }
            }
            .onChange(of: playTrigger) { _, _ in
                // Fired after `activateFeedAfterListSettles`. Must not require
                // `!isUserScrolling` — that flag is often still true from the
                // first paging layout when this fires.
                guard isActive else { return }
                if aetherEngine == nil { setupPlayer(forcePlay: true) }
                if !isRotating {
                    aetherPlayIfAllowed()
                }
                DispatchQueue.main.async {
                    guard self.isActive, !self.isRotating else { return }
                    self.aetherPlayIfAllowed()
                }
                armPlaybackWatchdog()
            }
            .onChange(of: isRotating) { _, newValue in
                if !newValue && isPlaybackActive && isPlaying {
                    aetherPlayIfAllowed()
                } else if newValue {
                    aetherPause()
                }
            }
    }

    @ViewBuilder
    private func applyOverlayModifiers<V: View>(_ content: V) -> some View {
        content
            .onChange(of: showRatingOverlay) { _, newValue in
                isMenuOpen = newValue || showTagsOverlay
            }
            .onChange(of: showTagsOverlay) { _, newValue in
                isMenuOpen = newValue || showRatingOverlay
            }
            .onChange(of: isPlaying) { _, playing in
                guard isPlaybackActive else { return }
                if item.isAnimated {
                    // Pause on an animated clip holds the feed on it; play resumes the advance.
                    if playing { startAnimationAdvanceTimer() } else { cancelAnimationAdvanceTimer() }
                    return
                }
                if playing {
                    if !isRotating {
                        aetherPlayIfAllowed()
                        startPlaybackActivityTrackingIfNeeded()
                    }
                } else {
                    aetherPause()
                    syncPlaybackActivityPosition()
                    playbackActivityTracker.stop()
                }
            }
            .onReceive(scrubberState.$seekTarget) { target in
                guard let t = target else { return }
                // Scrubber lives outside the pager; allow seek whenever this row is the active item
                // (do not require `!isUserScrolling` — that flag can briefly be true during chrome drags).
                guard isActive, aetherEngine != nil else { return }
                // The bar works in segment time on marker rows; the engine in file time.
                let fileTime = effectivePlaybackSegment?.fileTime(forRelative: t) ?? t
                requestScrubPreviewIfDragging(at: fileTime)
                seek(to: fileTime)
                DispatchQueue.main.async {
                    if scrubberState.seekTarget != nil {
                        scrubberState.seekTarget = nil
                    }
                }
            }
            .onReceive(scrubberState.$seeking) { seeking in
                guard isActive else { return }
                if seeking {
                    aetherPause()
                } else {
                    endScrubPreview()
                    if isPlaying, !isUserScrolling {
                        aetherPlayIfAllowed()
                        onInteraction()
                    }
                }
            }
    }

    // MARK: - Scrub preview

    /// Decoding a still is worth it only while the finger is actually on the bar and this row
    /// owns playback. `seekTarget` is also set by checkpoint restore, hence the `seeking` gate.
    private func requestScrubPreviewIfDragging(at seconds: Double) {
        guard isActive, scrubberState.seeking, item.supportsScrubPreview else { return }
        // Marker rows play the scene's original, often a big file: no frame decode for the
        // preview. The scene's scrubber sprites when it has them, the marker's screenshot else.
        if case .marker(let marker) = item {
            if !didResolveScrubSprites {
                didResolveScrubSprites = true
                scrubSprites = SceneScrubSprites(vttPath: marker.scene?.paths?.vtt, spritePath: marker.scene?.paths?.sprite)
            }
            scrubSprites?.prepare()
            if scrubberState.previewPlaceholderURL != item.scrubPosterURL {
                scrubberState.previewPlaceholderURL = item.scrubPosterURL
            }
            if let tile = scrubSprites?.thumbnail(at: seconds) {
                scrubberState.previewImage = tile
            }
            return
        }
        // The bar lives outside the pager and reads the still off `ScrubberState`, so the
        // decode result is pushed there directly instead of through a view-level binding.
        let state = scrubberState
        scrubThumbs.onImage = { image in state.previewImage = image }
        scrubThumbs.request(at: seconds, aether: aetherEngine, url: item.videoURL)
    }

    private func endScrubPreview() {
        scrubThumbs.end()
        scrubberState.previewImage = nil
        scrubberState.previewPlaceholderURL = nil
    }

    private func shutdownScrubPreview() {
        scrubThumbs.shutdown()
        if isActive {
            scrubberState.previewImage = nil
            scrubberState.previewPlaceholderURL = nil
        }
    }


    @ViewBuilder
    private func applyStashSyncModifiers<V: View>(_ content: V) -> some View {
        content
            .modifier(makeStashSyncModifier())
    }

    private func makeStashSyncModifier() -> StashSyncManagerModifier {
        StashSyncManagerModifier(isActive: isActive, isPlaying: isPlaying, aetherEngine: aetherEngine)
    }

    

    @ViewBuilder
    private var mediaLayer: some View {
        let bottomInset = immersiveBottomInset
        ZoomableScrollView(isZoomed: $isZoomed, onTap: handleMediaTap, onLongPressAt: handleLongPress, onDoubleTap: handleDoubleTap) {
            ZStack {
                if let clipImage {
                    // Asked for with the row, so the colour is there before the video's first frame.
                    ImageBackdrop(url: clipImage.thumbnailURL, key: ImageBackdropMode.clipsKey)
                } else {
                    Color.black
                }
                Group {
                    if item.isAnimated {
                        CustomAsyncImage(url: item.videoURL) { loader in
                            if let data = loader.imageData, isAnimatedData(data) {
                                AnimatedImageView(data: data, fillMode: shouldFill, bottomInset: bottomInset)
                            } else if let img = loader.image {
                                img
                                    .resizable()
                                    .aspectRatio(contentMode: shouldFill ? .fill : .fit)
                                    // Fill crops off the bottom, not both edges (matches Pics).
                                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: shouldFill ? .top : .center)
                                    // Visual-only inset; outer frame stays full-bleed for paging.
                                    .padding(.bottom, bottomInset)
                                    .clipped()
                            } else if loader.isLoading {
                                ProgressView()
                                    .tint(.white)
                            } else {
                                Image(systemName: "exclamationmark.triangle")
                                    .foregroundColor(.white)
                            }
                        }
                    } else {
                        // Bewusst kein Thumbnail mehr vor dem Video — schwarzer Hintergrund bleibt sichtbar,
                        // bis die Engine ihr **erstes echtes Frame** dekodiert hat.
                        // Spart pro Karte einen `CustomAsyncImage`-Request + Render-Pass und vermeidet das Aufblitzen
                        // eines Standbilds vor dem Video.
                        //
                        // WICHTIG: Die Video-Surface bleibt IMMER sichtbar (kein Opacity-Gating).
                        // Eine noch nicht dekodierte Surface ist schwarz auf schwarzem Grund — visuell identisch.
                        if let aether = aetherEngine {
                            AetherVideoSurface(
                                engine: aether,
                                videoGravity: shouldFill ? .resizeAspectFill : .resizeAspect,
                                bottomContentInset: shouldFill ? bottomInset : 0,
                                topAlignAspectFill: shouldFill
                            )
                            // A clip's undecoded surface is black on the Background colour:
                            // the colour covers it until the first frame (the surface stays
                            // visible below, no opacity gating).
                            .overlay {
                                if let clipImage, playbackPresentationSize == nil {
                                    ImageBackdrop(url: clipImage.thumbnailURL, key: ImageBackdropMode.clipsKey)
                                }
                            }
                            .fittedToAspectRatio(shouldFill ? nil : clipAspectRatio)
                            .allowsHitTesting(false)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Top only — do not expand under the bottom scrubber/capsule inset (steals scrubber drags).
        .ignoresSafeArea(edges: .top)
        .focusable(false)
        .focusEffectDisabled()
    }

    private func handleMediaTap(at location: CGPoint) {
        // A paused row: the whole page is the play button (`playButtonOverlay` only draws it
        // and takes no touches, so a hold and a double tap reach this scroll view too).
        if showsCenterPlayButton {
            startPlaybackFromCenterButton()
            return
        }
        let screenHeight = mediaSizeBox.size.height
        // Ignore taps in the top chrome and bottom info/scrubber area
        if location.y > 0 && location.y < 120 { return }
        if location.y > 0 && location.y > screenHeight - 160 { return }
        
        guard !isMenuOpen else { return }
        if revealScrollHiddenChrome() {
            onInteraction()
            return
        }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
            isUIVisible.toggle()
        }
        onInteraction()
    }

    /// True when a window-space location lies on the left half of this row's media.
    private func isOnLeftHalf(_ location: CGPoint) -> Bool {
        location.x - mediaSizeBox.minX < mediaSizeBox.size.width / 2
    }

    /// Double tap on a video skips by Settings › Playback › Feeds › "Skip interval": the left
    /// half back, the right half forward (the hold below splits the same way). Animated
    /// clips keep the double-tap zoom; a zoomed picture zooms back out first.
    private func handleDoubleTap(at location: CGPoint) -> Bool {
        guard !item.isAnimated, item.videoURL != nil, let aether = aetherEngine,
              mediaSizeBox.size.width > 0 else { return false }
        let seconds = TabManager.shared.feedsSkipSeconds
        let delta = isOnLeftHalf(location) ? -seconds : seconds
        HapticManager.light()
        let duration = aether.duration
        // Settings › Feeds "Double tap jumps to markers": a whole scene with markers goes to
        // the next / previous one. Back needs 2 s of distance, so a second tap moves on to
        // the marker before instead of landing on the same one again.
        if TabManager.shared.feedsDoubleTapMarkers, effectivePlaybackSegment == nil, case .scene(let scene) = item {
            let now = aether.currentTime
            let markers = FeedsMarkerTimes.seconds(for: scene.id).filter { duration <= 0 || $0 < duration }
            let marker = delta > 0 ? markers.first(where: { $0 > now + 0.5 }) : markers.last(where: { $0 < now - 2 })
            if let marker {
                Task { await aether.seek(to: marker) }
                onInteraction()
                return true
            }
        }
        let raw = aether.currentTime + delta
        let target: Double
        if let segment = effectivePlaybackSegment {
            // Marker rows skip inside their segment only.
            target = segment.fileTime(forRelative: raw - segment.start)
        } else {
            target = duration > 0 ? min(max(0, raw), duration) : max(0, raw)
        }
        Task { await aether.seek(to: target) }
        onInteraction()
        return true
    }

    private func startFastForwardBoost(on aether: AetherSceneEngine, extraRate: Double) {
        fastForwardBoostTimer?.invalidate()
        fastForwardBoostTimer = nil
        guard extraRate > 0.01 else { return }
        let step = 0.25 * extraRate
        // Marker rows: the boost must not run past the segment end (the row loops / advances there).
        let segmentEnd = effectivePlaybackSegment?.end
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak aether] _ in
            Task { @MainActor in
                guard let aether else { return }
                let duration = aether.duration
                var target = aether.currentTime + step
                if duration > 0 { target = min(target, max(0, duration - 0.5)) }
                if let segmentEnd { target = min(target, max(0, segmentEnd - 0.3)) }
                await aether.seek(to: target)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        fastForwardBoostTimer = timer
    }

    /// Hold on the right half runs the Feeds hold speed forward, on the left half backwards.
    private func handleLongPress(_ isPressed: Bool, at location: CGPoint) {
        guard !item.isAnimated, let aether = aetherEngine else { return }

        if isPressed, mediaSizeBox.size.width > 0, isOnLeftHalf(location) {
            setRewinding(true, on: aether)
        } else if !isPressed, isRewinding {
            setRewinding(false, on: aether)
        } else if isPressed {
            // Like `AetherSceneSurface.setFastForwarding`: on a paused row the boost timer
            // still stepped the playhead, so a hold visibly scrubbed a row shown as paused.
            guard aether.isPlaying else { return }
            HapticManager.selection()
            // Settings › Playback › "Hold to speed up — Feeds". The engine plays video at
            // most 2×; anything above is made up by stepping the playhead forward.
            let target = Float(TabManager.shared.holdSpeedFeeds)
            let native = min(target, aether.maxNativeRate)
            aether.rate = native
            startFastForwardBoost(on: aether, extraRate: Double(target - native))
            withAnimation {
                isFastForwarding = true
            }
        } else {
            fastForwardBoostTimer?.invalidate()
            fastForwardBoostTimer = nil
            aether.rate = 1.0
            withAnimation {
                isFastForwarding = false
            }
        }
        onInteraction()
    }

    /// Like `AetherSceneSurface.setRewinding`: the engine does not play backwards, so it pauses
    /// and the playhead steps back 0.25 s × the Feeds hold speed four times a second (straight
    /// seeks, no play in between); on release the previous play state comes back. Marker rows
    /// stop at their segment start.
    private func setRewinding(_ active: Bool, on aether: AetherSceneEngine) {
        guard active != isRewinding else { return }
        if active {
            guard aether.hasFirstFrame, aether.currentTime > 0 else { return }
            HapticManager.selection()
            wasPlayingBeforeRewind = aether.isPlaying
            aether.pause()
            rewindPosition = aether.currentTime
            rewindStart = (aether.currentTime, Date())
            let lowerBound = effectivePlaybackSegment?.start ?? 0
            let speed = TabManager.shared.holdSpeedFeeds
            let timer = Timer(timeInterval: 0.25, repeats: true) { [weak aether] _ in
                Task { @MainActor in
                    // `cleanupPlayer` stops a hold whose row goes away.
                    guard let aether, isRewinding else { return }
                    let elapsed = Date().timeIntervalSince(rewindStart.date)
                    let target = max(lowerBound, rewindStart.position - elapsed * speed)
                    rewindPosition = target
                    await aether.seek(to: target)
                    if target <= lowerBound { stopRewinding(resume: true, on: aether) }
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            rewindTimer = timer
            withAnimation { isRewinding = true }
        } else {
            stopRewinding(resume: true, on: aether)
        }
        onInteraction()
    }

    private func stopRewinding(resume: Bool, on aether: AetherSceneEngine?) {
        rewindTimer?.invalidate()
        rewindTimer = nil
        guard isRewinding else { return }
        if resume, wasPlayingBeforeRewind, let aether {
            Task {
                await aether.seek(to: rewindPosition)
                aetherPlayIfAllowed()
            }
        }
        wasPlayingBeforeRewind = false
        withAnimation { isRewinding = false }
    }

    /// The engine gave up on this row — say so instead of leaving a black cell.
    @ViewBuilder
    private var playbackErrorOverlay: some View {
        if let message = engineErrorMessage {
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 28, weight: .semibold))
                Text(message)
                    .font(.system(size: 13))
                    .multilineTextAlignment(.center)
            }
            .foregroundColor(.white.opacity(0.85))
            .padding(.horizontal, 32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var fastForwardOverlay: some View {
        if isFastForwarding || isRewinding {
            VStack {
                HStack(spacing: 6) {
                    Image(systemName: isRewinding ? "chevron.left.2" : "chevron.right.2")
                        .font(.system(size: 32, weight: .black))
                    // The configured Feeds hold speed, so 3× reads as 3× while it runs.
                    Text(TabManager.holdSpeedLabel(TabManager.shared.holdSpeedFeeds))
                        .font(.system(size: 20, weight: .bold).monospacedDigit())
                }
                    .foregroundColor(.white)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 14)
                    .stashyGlass(shape: Capsule())
                    // Below the filter chip row: at 130 the badge sat on top of an active
                    // performer / tag chip.
                    .padding(.top, 200)
                Spacer()
            }
            .transition(.opacity)
        }
    }

    private var showsCenterPlayButton: Bool {
        !item.isAnimated && !isPlaying && isUIVisible && !isUserScrolling
    }

    private func startPlaybackFromCenterButton() {
        isPlaying = true
        if !isRotating { aetherPlayIfAllowed() }
        onInteraction()
    }

    /// Drawn only: its tap is `handleMediaTap`. As a full-page tap target it swallowed every
    /// touch of a paused row, so holding the left half could not rewind it.
    @ViewBuilder
    private var playButtonOverlay: some View {
        if showsCenterPlayButton {
            CenterPlayButton(action: startPlaybackFromCenterButton)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var bottomBarOverlay: some View {
        if isUIVisible {
            bottomOverlay
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    @ViewBuilder
    private var bottomOverlay: some View {
        VStack(spacing: 0) {
            // Rating overlay (expands upward)
            if showRatingOverlay {
                    let rating = item.rating100 ?? 0
                    HStack {
                        StarRatingView(
                            rating100: rating,
                            isInteractive: true,
                            size: 28,
                            spacing: 10,
                            isVertical: false
                        ) { newRating in
                            onRatingChanged(newRating)
                            onInteraction()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                                withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                                    showRatingOverlay = false
                                }
                            }
                        }
                    }
                    .padding(.vertical, 10)
                    .padding(Edge.Set.horizontal, 16)
                    .stashyGlass(shape: Capsule())
                    .padding(Edge.Set.bottom, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                

                // 3. Full-width progress bar moved to reelsFloatingBar
            }
        .sheet(isPresented: $showStashSyncSheet) {
            #if !os(tvOS)
            StashSyncSheet()
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            #endif
        }
    }
    

    @ViewBuilder
    private func performerLabel(for item: ReelsViewBody.ReelItemData) -> some View {

        if let performer = item.performers.first {
            Button(action: { onPerformerTap(performer) }) {
                Text(performer.name)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(.white)
                    .shadow(color: .black.opacity(0.5), radius: 2, x: 0, y: 1)
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private func titleLabel(for item: ReelsViewBody.ReelItemData) -> some View {
        if let title = item.title, !title.isEmpty {
            Group {
                if let scene = item.titleLinkScene {
                    // Read when the page opens, not when this row was drawn.
                    NavigationLink(destination: LazyView {
                        let live: Double? = aetherCurrentTime ?? (isActive ? scrubberState.time : nil)
                        return SceneDetailView(scene: item.titleLinkScene(livePosition: live) ?? scene, autoPlay: item.titleLinkAutoPlays(livePosition: live), autoPlayStartAt: item.titleLinkStartAt)
                    }) {
                        titleText(title, item: item)
                    }
                    .buttonStyle(.plain)
                } else {
                    titleText(title, item: item)
                }
            }
        }
    }

    @ViewBuilder
    private func titleText(_ title: String, item: ReelsViewBody.ReelItemData) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .foregroundColor(.white.opacity(0.9))
                .lineLimit(1)
                .shadow(color: .black.opacity(0.5), radius: 2, x: 0, y: 1)
            
            // Download Indicator
            let sceneId: String? = {
                if case .scene(let s) = item { return s.id }
                if case .marker(let m) = item { return m.scene?.id }
                if case .preview(let s) = item { return s.id }
                return nil
            }()
            
            if let sId = sceneId, DownloadManager.shared.isDownloaded(id: sId) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundColor(.white)
                    .padding(3)
                    .background(Color.green)
                    .clipShape(Circle())
                    .shadow(radius: 2)
            }
        }
    }
    
    
    /// Self-healing for the known "first reel stays black on initial load" stall:
    /// if the active row should be playing but the engine is missing or not actually
    /// playing, rebuild it. Covers lost play triggers, audio-session hiccups and
    /// load races that deterministic review could not pin down.
    /// Markers and previews are generated files; a missing one loads without an error and just
    /// never produces anything. Waiting for the watchdog's rebuild cost six seconds on a dead
    /// row, so after one second without media the server is asked whether the file is there at
    /// all — a 404 skips the row at once, anything else keeps waiting (slow link, big file).
    private func armMediaAvailabilityProbe() {
        // Previews only: a marker row plays the scene's original, never a generated file.
        guard case .preview = item else { return }
        mediaProbeTask?.cancel()
        mediaProbeTask = Task { @MainActor in
            if await cancellableSleep(nanoseconds: 1_000_000_000) { return }
            guard self.isActive, !self.hasUsableMedia, let url = self.item.videoURL else { return }
            // Same probe as the feed's lookahead: a one-byte range GET, and only a definite
            // 404/410 means "no file". A HEAD got a 405 from Stash's marker stream route and
            // every 4xx counted, so rows that were loading fine were thrown out after a second.
            guard await ReelsViewBody.generatedFileIsMissing(at: url) else { return }
            guard self.isActive, !self.hasUsableMedia else { return }
            AppLog.error("🎬 Reel: the server has no file for this row's media — skipping it")
            self.engineErrorMessage = tr("empty_playable_source")
            self.onPlaybackUnavailable()
        }
    }

    private func armPlaybackWatchdog() {
        guard !item.isAnimated else { return }
        armMediaAvailabilityProbe()
        playbackWatchdogTask?.cancel()
        playbackWatchdogTask = Task {
            if await cancellableSleep(nanoseconds: 2_500_000_000) { return }
            // NOTE: deliberately not gated on `isUserScrolling` — that flag can strand
            // `true` after initial programmatic scrolling, and this row is active
            // (never an off-screen flasher), so recovery is always safe here.
            // Also NOT gated on `isPlaying`: a missing player renders the row black, and
            // that has to be repaired whether or not the user wants playback running.
            guard self.isActive,
                  !ReelsPlayerRegistry.isPlaybackSuspended else { return }
            AppLog.debug("🎬 RS: watchdog \(self.item.id) engine=\(self.aetherEngine != nil) playing=\(self.isPlaying) moving=\(self.isPlaybackMoving) media=\(self.hasUsableMedia) error=\(self.aetherErrorMessage ?? "-")")

            if self.aetherEngine == nil {
                AppLog.error("🎬 Reel watchdog: active row has no engine — recovering (scrolling=\(self.isUserScrolling) playing=\(self.isPlaying))")
                // Build the engine either way so a frame appears; only start it when the
                // user actually wants playback.
                self.setupPlayer(forcePlay: self.isPlaying)
                if self.isPlaying {
                    self.aetherPlayIfAllowed()
                }
                return
            }

            // A dead engine never recovers on its own — rebuild it once. If the rebuilt
            // engine fails again, the error stands and the row reports it.
            if let message = self.aetherErrorMessage {
                // A preview the server never generated is a missing file, not a flaky engine:
                // a rebuild only kept the error on screen for another round.
                let isPreview: Bool = { if case .preview = self.item { return true }; return false }()
                guard !self.didRebuildAfterEngineError, !isPreview else {
                    AppLog.error("🎬 Reel watchdog: playback engine failed again (\(message))")
                    self.engineErrorMessage = message
                    self.onPlaybackUnavailable()
                    return
                }
                AppLog.error("🎬 Reel watchdog: playback engine failed (\(message)) — rebuilding once")
                self.didRebuildAfterEngineError = true
                self.cleanupPlayer()
                self.setupPlayer(forcePlay: true)
                return
            }

            // From here on the row has an engine. The kick and the rebuild are about *playback*,
            // so they respect a pause the user tapped in the last 2.5s; the "no media at all"
            // backstop below does not — a paused row still has a duration, a dead one never.
            if self.isPlaying {
                guard !self.isPlaybackMoving else {
                    // Playing but no decoded frame surfaced yet — force the readiness fallback.
                    if !self.videoSurfaceReadiness.showsDecodedVideo {
                        AppLog.error("🎬 Reel watchdog: playing without decoded surface — forcing visibility")
                        self.videoSurfaceReadiness.markFrameReady()
                    }
                    return
                }
                self.aetherPlayIfAllowed()

                if await cancellableSleep(nanoseconds: 1_200_000_000) { return }
                guard self.isActive else { return }
                if self.isPlaying, !self.isPlaybackMoving {
                    AppLog.error("🎬 Reel watchdog: playback stalled after kick — rebuilding")
                    self.cleanupPlayer()
                    self.setupPlayer()
                    self.aetherPlayIfAllowed()
                }
                if await cancellableSleep(nanoseconds: 1_500_000_000) { return }
            } else {
                if await cancellableSleep(nanoseconds: 2_700_000_000) { return }
            }

            // Backstop for a file that answers but plays nothing (a 0-byte generation, say):
            // the 404 case is already gone within a second through the availability probe.
            guard self.isActive else { return }
            if !self.isPlaybackMoving, !self.hasUsableMedia {
                // Slow storage (a NAS waking up) can take 5–10 s before the first frame. A file
                // the server does have is still loading, not missing: keep waiting, the engine's
                // own error path reports a real failure.
                if let url = self.item.videoURL, !(await ReelsViewBody.generatedFileIsMissing(at: url)) {
                    AppLog.debug("🎬 Reel watchdog: file is on the server, still loading — waiting")
                    return
                }
                guard self.isActive, !self.isPlaybackMoving, !self.hasUsableMedia else { return }
                AppLog.error("🎬 Reel watchdog: no playable media for this row — skipping it")
                self.engineErrorMessage = tr("empty_playable_source")
                self.onPlaybackUnavailable()
            }
        }
    }

    /// True once the engine knows the item's length or has shown a frame of it. A file the
    /// server never generated satisfies neither.
    private var hasUsableMedia: Bool {
        guard let engine = aetherEngine else { return false }
        if engine.hasFirstFrame { return true }
        let duration = engine.duration
        return duration.isFinite && duration > 0.05
    }

    private func disarmPlaybackWatchdog() {
        playbackWatchdogTask?.cancel()
        playbackWatchdogTask = nil
        mediaProbeTask?.cancel()
        mediaProbeTask = nil
    }

    /// Builds (or refreshes) this row's playback engine. One engine per row, created lazily.
    func setupPlayer(forcePlay: Bool = false) {
        // Animations are images — nothing to play.
        guard !item.isAnimated else { return }
        // Off-tab: do not create engines (loading would re-activate the audio session).
        guard !ReelsPlayerRegistry.isPlaybackSuspended else { return }

        // `onAppear` + scroll settle can both call `setupPlayer` in the same transition;
        // an existing engine only needs its callbacks re-bound (no reload, no flash).
        if let aether = aetherEngine {
            refreshAetherCallbacks()
            if !isRotating && (forcePlay || (isPlaying && isPlaybackActive)) {
                ReelsPlayerRegistry.playIfAllowed(aether)
            }
            return
        }

        playerSetupGeneration &+= 1

        guard let url = item.videoURL else {
            AppLog.error("🎬 Reel: no playable source for this row")
            engineErrorMessage = tr("empty_playable_source")
            onPlaybackUnavailable()
            return
        }

        guard let aether = try? AetherSceneEngine() else {
            AppLog.error("🎬 Reel: playback engine could not be created")
            engineErrorMessage = tr("playback_engine_unavailable")
            return
        }

        engineErrorMessage = nil
        aether.isMuted = isMuted
        // Full scenes — and markers, which play their scene's original — have server
        // transcodes to fall back to; clips and previews are their own file and keep the
        // ladder empty.
        switch item {
        case .scene(let scene):
            aether.fallbackSources = scene.transcodeFallbackURLs
            aether.fallbackDeclaredDuration = scene.sceneDuration
        case .marker(let marker):
            if let scene = marker.scene?.toScene() {
                aether.fallbackSources = scene.transcodeFallbackURLs
                aether.fallbackDeclaredDuration = scene.sceneDuration
            }
        case .clip, .preview:
            break
        }
        aether.loopsAtEnd = engineLoopsAtEnd
        segmentEndHandled = false
        aether.setVideoGravity(shouldFill ? .resizeAspectFill : .resizeAspect)
        bindAetherCallbacks(on: aether)

        videoSurfaceReadiness.reset()
        aetherEngine = aether
        ReelsPlayerRegistry.register(aether)

        let autoplay = !isRotating && isActive && (forcePlay || isPlaying) && !ReelsPlayerRegistry.isFeedCovered
        // Marker rows open the original right at the marker, scene rows at their Feeds start
        // position — part of the load itself, so no seek races the first frame / autoplay.
        let start = rowStartTime
        let startAt: Double? = start > 0.05 ? start : nil
        Task { await aether.load(url: url, startAt: startAt, autoplay: autoplay) }

        // Initial duration guess from model.
        if let d = item.duration, d > 0 {
            if isActive { scrubberState.duration = d }
        }

        if isPlaying && isPlaybackActive && !isRotating {
            startPlaybackActivityTrackingIfNeeded()
        }
    }

    func incrementPlayCount() {
        guard TabManager.tracksActivity(for: item.sceneID ?? "") else { return }
        switch item {
        case .scene, .marker:
            onPlayCountChanged((item.playCount ?? 0) + 1)
        case .preview, .clip:
            break
        }
    }

    /// Count real playback only: time that elapsed while the row played and its playhead moved
    /// with it. Skipping away before the threshold must not call `sceneAddPlay`, and neither
    /// the start position nor a seek counts as watched.
    private func noteReelsWatchProgress(playhead: Double) {
        switch item {
        case .scene, .marker: break
        case .preview, .clip: return
        }
        let watching = isPlaying && isPlaybackActive && !isRotating
            && !ReelsPlayerRegistry.isPlaybackSuspended
            && !scrubberState.seeking
            && aetherEngine?.isPlaying == true
        reelsWatchClock.sample(playhead: playhead, isPlaying: watching)
        guard watching else { return }
        guard !didCreditReelsWatch,
              reelsWatchClock.watchedSeconds >= reelsMinWatchSecondsBeforePlayCredit else { return }
        didCreditReelsWatch = true
        incrementPlayCount()
        playbackActivityTracker.flush()
    }

    private func configurePlaybackActivityTracker() {
        guard tracksPlaybackActivity, let sceneId = item.sceneID else { return }
        let vm = viewModel
        playbackActivityTracker.updatesResumeTime = {
            if case .scene = item { return true }
            return false
        }()
        playbackActivityTracker.onSave = { resumeTime, playDuration in
            guard playDuration > 0 || resumeTime != nil else { return }
            // Don't write last_played / resume until this reel has been watched 30s.
            guard self.didCreditReelsWatch else {
                self.heldReelsPlayDuration += max(0, playDuration)
                return
            }
            let durationToSave = playDuration + self.heldReelsPlayDuration
            self.heldReelsPlayDuration = 0
            vm.updateSceneResumeTime(
                sceneId: sceneId,
                resumeTime: resumeTime,
                playDuration: durationToSave
            ) { success in
                guard success, let resumeTime else { return }
                DispatchQueue.main.async {
                    NotificationCenter.default.post(
                        name: NSNotification.Name("SceneResumeTimeUpdated"),
                        object: nil,
                        userInfo: ["sceneId": sceneId, "resumeTime": resumeTime]
                    )
                }
            }
        }
    }

    private func startPlaybackActivityTrackingIfNeeded() {
        guard tracksPlaybackActivity, item.sceneID != nil else { return }
        guard !ReelsPlayerRegistry.isPlaybackSuspended else { return }
        configurePlaybackActivityTracker()
        syncPlaybackActivityPosition()
        playbackActivityTracker.start()
    }

    private func syncPlaybackActivityPosition() {
        guard tracksPlaybackActivity else { return }
        let current = aetherCurrentTime ?? scrubberState.time
        let duration = aetherDuration ?? scrubberState.duration
        playbackActivityTracker.setPosition(currentTime: current, duration: duration)
    }

    /// Tears the row's engine down and resets everything derived from it.
    func cleanupPlayer() {
        shutdownScrubPreview()
        stopRewinding(resume: false, on: nil)
        playerSetupGeneration &+= 1
        syncPlaybackActivityPosition()
        playbackActivityTracker.stop()
        didCreditReelsWatch = false
        reelsWatchClock.reset()
        heldReelsPlayDuration = 0
        cleanupAetherEngine()
        videoSurfaceReadiness.reset()
        playbackPresentationSize = nil
    }

    func seek(to time: Double) {
        guard let aether = aetherEngine else { return }
        reelsWatchClock.breakInterval()
        Task {
            await aether.seek(to: time)
            if self.isPlaying && self.isPlaybackActive && !self.isRotating {
                ReelsPlayerRegistry.playIfAllowed(aether)
            }
        }
    }

    private func startAnimationAdvanceTimer() {
        // Only advance if continuous play is enabled
        guard tabManager.reelsContinuousPlay else { return }
        cancelAnimationAdvanceTimer()
        let duration = item.duration ?? 5.0
        animationAdvanceTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { _ in
            onVideoEnded()
        }
    }

    private func cancelAnimationAdvanceTimer() {
        animationAdvanceTimer?.invalidate()
        animationAdvanceTimer = nil
    }
}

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
    private func bindAetherCallbacks(on aether: AetherSceneEngine) {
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

        aether.onTime = { time, duration in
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
            if self.isPlaying && self.isPlaybackActive && !self.isRotating {
                self.startPlaybackActivityTrackingIfNeeded()
            }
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
    @ObservedObject private var stashSyncManager = StashSyncManager.shared
    @ObservedObject private var handyManager = HandyManager.shared
    @ObservedObject private var buttplugManager = ButtplugManager.shared
    @ObservedObject private var loveSpouseManager = LoveSpouseManager.shared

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

/// Feeds-Tab: optionales externes ViewModel (z. B. von ``MainTabView``), damit Listen beim Tab-Wechsel warm bleiben; Session-Position weiter in ``ReelsSessionRAM``.
struct ReelsView: View {
    @StateObject private var ownedViewModel = StashDBViewModel()
    private let externalViewModel: StashDBViewModel?
    private let deepLink: ReelsDeepLink

    init(viewModel: StashDBViewModel? = nil, deepLink: ReelsDeepLink = .empty) {
        self.externalViewModel = viewModel
        self.deepLink = deepLink
    }

    var body: some View {
        ReelsViewBody(viewModel: externalViewModel ?? ownedViewModel, deepLink: deepLink)
    }
}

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
        if #available(iOS 26.1, *) { return true }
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

#if os(macOS)
/// Feeds keys on macOS: ↑ / ↓ previous / next item, ← / → 10 s, space play / pause, M mute.
/// The feed takes keyboard focus when it appears and whenever it is clicked.
private struct MacFeedsKeyboard: ViewModifier {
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

    private func handle(_ action: () -> Void) -> KeyPress.Result {
        guard isEnabled else { return .ignored }
        action()
        return .handled
    }
}
#endif
