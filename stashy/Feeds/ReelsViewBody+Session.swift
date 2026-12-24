#if !os(tvOS)
//
//  ReelsViewBody+Session.swift
//  stashy
//

import SwiftUI
import AVFoundation
import Combine
import AetherEngine

extension ReelsViewBody {
    // MARK: - Session-persisted sort/filter (per server + mode)
    private static func reelsSessionServerID() -> String {
        ServerConfigManager.shared.activeConfig?.id.uuidString ?? "default"
    }

    private static func reelsSessionModeKey() -> String {
        "reels_session_mode_\(reelsSessionServerID())"
    }

    /// Last Feeds sub-mode for this app launch (survives tab remounts).
    static func sessionRestoredReelsMode() -> ReelsMode {
        let enabled = TabManager.shared.enabledReelsModes
        if let raw = ReelsSessionRAM.string(forKey: reelsSessionModeKey()),
           let mode = ReelsMode(rawValue: raw),
           enabled.contains(mode.toModeType) {
            return mode
        }
        return ReelsMode(from: enabled.first ?? .scenes)
    }

    func persistSessionReelsMode(_ mode: ReelsMode? = nil) {
        ReelsSessionRAM.setString((mode ?? reelsMode).rawValue, forKey: Self.reelsSessionModeKey())
    }

    private func reelsSessionSortKey(for mode: ReelsMode) -> String {
        "reels_session_sort_\(Self.reelsSessionServerID())_\(mode.rawValue)"
    }

    func reelsSessionFilterKey(for mode: ReelsMode) -> String {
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

    var hasActiveCriterionOverlay: Bool {
        selectedPerformer != nil || !selectedTags.isEmpty || selectedStudio != nil
    }

    func persistSessionCriteria() {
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
    func restoreSessionCriteria() {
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

    func sessionSortRaw(for mode: ReelsMode) -> String? {
        ReelsSessionRAM.string(forKey: reelsSessionSortKey(for: mode))
    }

    func sessionFilterId(for mode: ReelsMode) -> String? {
        ReelsSessionRAM.string(forKey: reelsSessionFilterKey(for: mode))
    }

    func saveSessionState(for mode: ReelsMode) {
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

    /// Maps a ReelsMode to the VM's per-kind random-seed bucket.
    func seedKind(for mode: ReelsMode) -> StashDBViewModel.RandomSeedKind? {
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
    func restoreSessionRandomSeedIfAvailable() {
        for mode in [ReelsMode.scenes, .markers, .clips, .previews] {
            guard let kind = seedKind(for: mode) else { continue }
            let seed = ReelsSessionRAM.int(forKey: reelsSessionRandomSeedKey(for: mode))
            if seed > 0 {
                viewModel.setRandomSeed(seed, for: kind)
            }
        }
    }

    func persistSessionRandomSeed(for mode: ReelsMode) {
        guard let kind = seedKind(for: mode) else { return }
        ReelsSessionRAM.setInt(viewModel.getRandomSeed(for: kind), forKey: reelsSessionRandomSeedKey(for: mode))
    }

    private func reelsPositionKey(for mode: ReelsMode) -> String {
        let serverID = ServerConfigManager.shared.activeConfig?.id.uuidString ?? "default"
        return "reels_last_visible_\(serverID)_\(mode.rawValue)"
    }

    func expectedPrefix(for mode: ReelsMode) -> String? {
        switch mode {
        case .scenes: return "scene"
        case .markers: return "marker"
        case .clips: return "clip"
        case .previews: return "preview"
        case .pics: return nil
        }
    }

    func savedPosition(for mode: ReelsMode) -> String? {
        ReelsSessionRAM.string(forKey: reelsPositionKey(for: mode))
    }

    private func savePosition(_ id: String, for mode: ReelsMode) {
        ReelsSessionRAM.setString(id, forKey: reelsPositionKey(for: mode))
    }

    func clearSavedPosition(for mode: ReelsMode) {
        ReelsSessionRAM.setString(nil, forKey: reelsPositionKey(for: mode))
    }

    /// Tab-bar reselect: rebuild Feeds from the first item (not mid-timeline restore).
    private static func reelsRestartFromTopKey() -> String {
        "reels_restart_from_top_\(reelsSessionServerID())"
    }

    var shouldRestartFeedFromTop: Bool {
        ReelsSessionRAM.string(forKey: Self.reelsRestartFromTopKey()) != nil
    }

    func markRestartFeedFromTop() {
        ReelsSessionRAM.setString("1", forKey: Self.reelsRestartFromTopKey())
    }

    func clearRestartFeedFromTopFlag() {
        ReelsSessionRAM.setString(nil, forKey: Self.reelsRestartFromTopKey())
    }

    func saveCurrentPositionIfPossible(for mode: ReelsMode) {
        // Tab-bar remount asks for a fresh start — don't re-persist the old index.
        guard !shouldRestartFeedFromTop else { return }
        guard let prefix = expectedPrefix(for: mode) else { return }
        guard let id = currentVisibleSceneId, id.hasPrefix("\(prefix)-") else { return }
        savePosition(id, for: mode)
    }

    func reelsPlaybackCheckpointKey(for mode: ReelsMode) -> String {
        let serverID = ServerConfigManager.shared.activeConfig?.id.uuidString ?? "default"
        return "reels_playback_checkpoint_\(serverID)_\(mode.rawValue)"
    }

    /// Persists `itemId|seconds` so resume can seek only when the same item is still active.
    func savePlaybackCheckpoint(for mode: ReelsMode) {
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
    func applySavedPlaybackCheckpointIfMatching() {
        guard let raw = ReelsSessionRAM.string(forKey: reelsPlaybackCheckpointKey(for: reelsMode)),
              let sep = raw.lastIndex(of: "|") else { return }
        let id = String(raw[..<sep])
        let time = Double(raw[raw.index(after: sep)...]) ?? 0
        guard id == currentVisibleSceneId, time.isFinite, time > 0.25 else { return }
        scrubberState.time = time
        scrubberState.seekTarget = time
    }

    func restorePositionIfAvailable(for mode: ReelsMode, forceIfPrefixMismatch: Bool) {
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

    func beginPagedRestoreIfNeeded() {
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

    func continuePagedRestoreIfNeeded() {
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
}

#endif
