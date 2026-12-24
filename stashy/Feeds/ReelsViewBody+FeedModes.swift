#if !os(tvOS)
//
//  ReelsViewBody+FeedModes.swift
//  stashy
//

import SwiftUI

/// The one place that knows which stored state belongs to which feed. Scenes, Markers, Clips and
/// Previews do the same things with different fields; everything else goes through these accessors
/// and ``applyFeed(_:sortRaw:filter:clearFilter:criteria:rerollRandom:liveRefresh:)``.
/// Scenes and Previews share `selectedSortOption`.
extension ReelsViewBody {
    /// Performer, tags and studio a feed is narrowed to, on top of its saved filter.
    struct FeedCriteria {
        var performer: ScenePerformer?
        var tags: [Tag] = []
        var studio: SceneStudio?

        var isActive: Bool { performer != nil || !tags.isEmpty || studio != nil }
    }

    var selectedCriteria: FeedCriteria {
        FeedCriteria(performer: selectedPerformer, tags: selectedTags, studio: selectedStudio)
    }

    var hasActiveCriterionOverlay: Bool { selectedCriteria.isActive }

    // MARK: Saved filter

    func selectedSavedFilter(for mode: ReelsMode) -> StashDBViewModel.SavedFilter? {
        switch mode {
        case .scenes: return selectedFilter
        case .markers: return selectedMarkerFilter
        case .clips: return reelsClipImageFilters.selectedFilter
        case .previews: return selectedPreviewFilter
        case .pics: return reelsPicsFilters.selectedFilter
        }
    }

    func setSelectedSavedFilter(_ filter: StashDBViewModel.SavedFilter?, for mode: ReelsMode) {
        switch mode {
        case .scenes: selectedFilter = filter
        case .markers: selectedMarkerFilter = filter
        case .clips: reelsClipImageFilters.selectedFilter = filter
        case .previews: selectedPreviewFilter = filter
        case .pics: reelsPicsFilters.selectedFilter = filter
        }
    }

    /// The default filter from Settings.
    func defaultSavedFilterId(for mode: ReelsMode) -> String? {
        switch mode {
        case .scenes: return TabManager.shared.getDefaultFilterId(for: .reels)
        case .markers: return TabManager.shared.getDefaultMarkerFilterId(for: .reels)
        case .clips: return TabManager.shared.getDefaultClipFilterId(for: .reels)
        case .previews: return TabManager.shared.getDefaultPreviewFilterId(for: .reels)
        case .pics: return TabManager.shared.getDefaultFilterId(for: .images)
        }
    }

    // MARK: Sort (as raw value, the feeds have three sort types)

    /// Same raw value in every sort type.
    static var randomSortRaw: String { StashDBViewModel.SceneSortOption.random.rawValue }

    func selectedSortRaw(for mode: ReelsMode) -> String {
        switch mode {
        case .scenes, .previews: return selectedSortOption.rawValue
        case .markers: return selectedMarkerSortOption.rawValue
        case .clips: return reelsClipImageFilters.selectedSortOption.rawValue
        case .pics: return reelsPicsFilters.selectedSortOption.rawValue
        }
    }

    /// A raw value the feed does not know keeps its current sort.
    func setSelectedSort(raw: String, for mode: ReelsMode) {
        switch mode {
        case .scenes, .previews:
            if let sort = StashDBViewModel.SceneSortOption(rawValue: raw) { selectedSortOption = sort }
        case .markers:
            if let sort = StashDBViewModel.SceneMarkerSortOption(rawValue: raw) { selectedMarkerSortOption = sort }
        case .clips:
            if let sort = StashDBViewModel.ImageSortOption(rawValue: raw) { reelsClipImageFilters.selectedSortOption = sort }
        case .pics:
            if let sort = StashDBViewModel.ImageSortOption(rawValue: raw) { reelsPicsFilters.selectedSortOption = sort }
        }
    }

    /// The default sort from Settings, nil when none is stored or this feed does not know it.
    func defaultSortRaw(for mode: ReelsMode) -> String? {
        guard let raw = TabManager.shared.getReelsDefaultSort(for: mode.toModeType) else { return nil }
        switch mode {
        case .scenes, .previews: return StashDBViewModel.SceneSortOption(rawValue: raw)?.rawValue
        case .markers: return StashDBViewModel.SceneMarkerSortOption(rawValue: raw)?.rawValue
        case .clips, .pics: return StashDBViewModel.ImageSortOption(rawValue: raw)?.rawValue
        }
    }

    // MARK: Loaded list

    /// Nothing fetched yet. Unlike `isListEmpty`, rows the feed drops count as fetched here.
    func isFetchedListEmpty(for mode: ReelsMode) -> Bool {
        switch mode {
        case .scenes: return viewModel.scenes.isEmpty
        case .markers: return viewModel.sceneMarkers.isEmpty
        case .clips: return viewModel.clips.isEmpty
        case .previews: return viewModel.previews.isEmpty
        case .pics: return false
        }
    }

    /// New random order for the feed, kept for the session.
    func rerollRandomSeed(for mode: ReelsMode) {
        guard let kind = seedKind(for: mode) else { return }
        viewModel.refreshRandomSeed(for: kind)
        persistSessionRandomSeed(for: mode)
    }

    // MARK: Filter sheet (Scenes, Markers and Previews; Clips and Pics have their own)

    /// The mode whose sheet state is meant; Clips and Pics fall back to Scenes.
    var sheetMode: ReelsMode {
        switch reelsMode {
        case .scenes, .markers, .previews: return reelsMode
        case .clips, .pics: return .scenes
        }
    }

    var usesSceneStyleSheet: Bool { sheetMode == reelsMode }

    func liveChips(for mode: ReelsMode) -> SceneLiveChipRowState {
        switch mode {
        case .markers: return reelsMarkerLiveChips
        case .previews: return reelsPreviewLiveChips
        case .scenes, .clips, .pics: return reelsSceneLiveChips
        }
    }

    func setLiveChips(_ chips: SceneLiveChipRowState, for mode: ReelsMode) {
        switch mode {
        case .markers: reelsMarkerLiveChips = chips
        case .previews: reelsPreviewLiveChips = chips
        case .scenes, .clips, .pics: reelsSceneLiveChips = chips
        }
    }

    func criteriaDocument(for mode: ReelsMode) -> FilterCriteriaDocument {
        mode == .markers ? reelsMarkerCriteriaDocument : reelsCriteriaDocument
    }

    var activeCriteriaDocument: FilterCriteriaDocument { criteriaDocument(for: reelsMode) }

    /// Selected row of the sheet's preset list.
    var activeSheetPresetSelection: String {
        switch sheetMode {
        case .markers: return reelsMarkerLiveSheetPresetSelection
        case .previews: return reelsPreviewLiveSheetPresetSelection
        case .scenes, .clips, .pics: return reelsSceneLiveSheetPresetSelection
        }
    }

    func setSheetPresetSelection(_ rowId: String, for mode: ReelsMode) {
        switch mode {
        case .markers: reelsMarkerLiveSheetPresetSelection = rowId
        case .previews: reelsPreviewLiveSheetPresetSelection = rowId
        case .scenes, .clips, .pics: reelsSceneLiveSheetPresetSelection = rowId
        }
    }
}

#endif
