//
//  ImagesView.swift
//  stashy
//
//  Created by Daniel Goletz on 19.01.26.
//

#if !os(tvOS)
import SwiftUI

struct ImagesView: View {
    let initialGallery: Gallery?
    /// Keeps the Instagram/Feeds 1/row card when opening a gallery from that layout
    /// (does not change GalleriesView or the persisted `openedGallery` column pref).
    var forceOneColumnFeed: Bool = false
    /// Feeds → Pics: same 1/row catalog UI, but sort/filter owned by Reels session (not Images-tab defaults).
    var feedsEmbedded: Bool = false
    @StateObject private var ownedViewModel = StashDBViewModel()
    let catalogBrowserViewModel: StashDBViewModel?
    /// Catalog tab: owned by `CatalogsView` so filter/sort survive ImagesView remounts
    /// (e.g. after FullScreenImageView / heavy video memory pressure).
    private let sharedImageListFilters: DetailLinkedImagesFilterModel?
    @StateObject private var ownedImageListFilters: DetailLinkedImagesFilterModel
    /// Search → Show All: seed the chip before first layout so the search drawer does not animate in.
    let initialSearch: String

    init(
        gallery: Gallery? = nil,
        catalogBrowserViewModel: StashDBViewModel? = nil,
        forceOneColumnFeed: Bool = false,
        feedsEmbedded: Bool = false,
        sharedImageListFilters: DetailLinkedImagesFilterModel? = nil,
        initialSearch: String = ""
    ) {
        self.initialGallery = gallery
        self.catalogBrowserViewModel = catalogBrowserViewModel
        self.forceOneColumnFeed = forceOneColumnFeed
        self.feedsEmbedded = feedsEmbedded
        self.sharedImageListFilters = sharedImageListFilters
        self.initialSearch = initialSearch
        let scope: DetailLinkedImagesScope = gallery.map { .gallery($0.id) } ?? .catalogRoot
        _ownedImageListFilters = StateObject(wrappedValue: DetailLinkedImagesFilterModel(scope: scope))
    }

    var body: some View {
        var content = ImagesViewBody(
            initialGallery: initialGallery,
            forceOneColumnFeed: forceOneColumnFeed,
            feedsEmbedded: feedsEmbedded,
            viewModel: initialGallery != nil ? ownedViewModel : (catalogBrowserViewModel ?? ownedViewModel),
            imageListFilters: sharedImageListFilters ?? ownedImageListFilters,
            initialSearch: initialSearch
        )
        return content
    }
}

private struct ImagesViewBody: View {
    @State private var gallery: Gallery?
    var forceOneColumnFeed: Bool = false
    var feedsEmbedded: Bool = false
    @ObservedObject var viewModel: StashDBViewModel
    @ObservedObject var imageListFilters: DetailLinkedImagesFilterModel
    @ObservedObject var appearanceManager = AppearanceManager.shared
    @ObservedObject var configManager = ServerConfigManager.shared
    @EnvironmentObject private var coordinator: NavigationCoordinator
    @Environment(\.stashyDismiss) private var dismiss
    @ObservedObject private var tabManager = TabManager.shared
    @ObservedObject private var downloadManager = DownloadManager.shared
    @State private var showingGalleryDownloadOptions = false
    /// Scenes linked to the opened gallery, shown in its Metadata card.
    @State private var galleryScenes: [Scene] = []

    @State private var lastOpenedImageId: String?
    /// The jump to the last opened image is for a rebuilt list only, once per view lifetime.
    @State private var didRestoreListPosition = false
    @State private var searchText: String
    /// Settings default filter applies once per view lifetime (force = DefaultFilterChanged
    /// excepted); otherwise every appear re-applied it after the user reset to Any.
    @State private var didApplyDefaultFilter = false
    @State private var showingEditGallerySheet = false
    @State private var isHeaderExpanded = false
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    /// After the user picks a per-row layout in the sheet, stop locking `forceOneColumnFeed`.
    @State private var ignoreForcedOneColumnFeed = false
    /// True while the Images feed ScrollView is dragging / decelerating.
    @State private var isFeedScrolling = false
    /// Global frames of visible video cards (for picking the most centered one).
    @State private var videoCardFrames: [String: CGRect] = [:]
    @State private var feedViewportFrame: CGRect = .zero
    /// Only this image id may autoplay (most centered video in the viewport).
    @State private var autoplayVideoImageId: String?

    /// User preference from Filter & Sort (1/row muted autoplay).
    @AppStorage("images_feed_video_autoplay") private var imagesFeedVideoAutoplay = true
    /// 1/row + setting on + feed idle — individual cards still need matching `autoplayVideoImageId`.
    private var feedAutoplayGateOpen: Bool {
        imagesFeedVideoAutoplay && usesOneColumnFeedLayout && !isFeedScrolling
    }
    private var isOpenedGallery: Bool { gallery != nil }

    init(
        initialGallery: Gallery?,
        forceOneColumnFeed: Bool,
        feedsEmbedded: Bool = false,
        viewModel: StashDBViewModel,
        imageListFilters: DetailLinkedImagesFilterModel,
        initialSearch: String = ""
    ) {
        _gallery = State(initialValue: initialGallery)
        self.forceOneColumnFeed = forceOneColumnFeed
        self.feedsEmbedded = feedsEmbedded
        self.viewModel = viewModel
        self.imageListFilters = imageListFilters
        let seeded = initialSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        _searchText = State(initialValue: seeded)
        // A seeded search (deep link, or the catalog list's search kept across a remount) shows its field.
        _isSearchVisible = State(initialValue: !seeded.isEmpty)
        if !seeded.isEmpty {
            viewModel.currentImageSearchQuery = seeded
        }
    }

    /// Same grouping prefs as Feeds → Pics.
    @AppStorage(StashImageGroupingPrefs.modeKey) private var groupModeRaw: String = StashImageGroupingPrefs.resolvedModeRaw()
    @AppStorage(StashImageGroupingPrefs.gapKey) private var groupGapMinutes: Int = StashImageGroupingPrefs.defaultGapMinutes
    @AppStorage(StashImageGroupingPrefs.maxSizeKey) private var groupMaxSize: Int = StashImageGroupingPrefs.defaultMaxSetSize

    private func recomputeAutoplayTarget() {
        guard feedAutoplayGateOpen else {
            if autoplayVideoImageId != nil { autoplayVideoImageId = nil }
            return
        }
        let viewport = feedViewportFrame
        guard viewport.width > 0, viewport.height > 0 else { return }
        let targetY = viewport.midY
        let best = videoCardFrames
            .filter { $0.value.maxY > viewport.minY && $0.value.minY < viewport.maxY }
            .min(by: { abs($0.value.midY - targetY) < abs($1.value.midY - targetY) })
        let newId = best?.key
        if autoplayVideoImageId != newId {
            autoplayVideoImageId = newId
        }
    }

    // Multi-Select State
    @State private var isSelectionMode = false
    /// Selection only exists to delete images, so Select goes with Settings › Design › Editing.
    @DeleteActionsShown private var showsDeleteActions
    /// iOS 18 search drawer toggle for the native chrome path.
    @State private var isSearchVisible = false
    @State private var selectedImageIds: Set<String> = []
    @State private var showDeleteConfirmation = false
    @State private var isDeleting = false

    /// Images catalog vs opened gallery — persisted independently.
    private var cardColumnScope: CatalogCardColumnScope {
        gallery != nil ? .openedGallery : .images
    }

    private var effectiveCardColumns: CatalogCardColumns {
        if forceOneColumnFeed && !ignoreForcedOneColumnFeed {
            return .one
        }
        return tabManager.catalogCardColumns(for: cardColumnScope)
    }

    @State private var cardGridWidth: CGFloat = 0

    /// Drives the fullscreen push. Held by the list, not by a cell, so deleting the open image
    /// from `FullScreenImageView` does not tear the pushed view down with its row.
    @State private var fullscreenImageId: String?

    private var columns: [GridItem] {
        effectiveCardColumns.gridItems(width: cardGridWidth)
    }

    /// Instagram/Feeds-style 1/row layout (header above image; optional set grouping).
    private var usesOneColumnFeedLayout: Bool {
        effectiveCardColumns == .one && !isSelectionMode
    }

    private var oneColumnFeedPosts: [(id: String, images: [StashImage])] {
        StashImageSetGrouping.buildPosts(
            from: displayedImages,
            sort: imageListFilters.selectedSortOption,
            mode: StashImageGroupingPrefs.mode(fromRaw: groupModeRaw),
            gapMinutes: StashImageGroupingPrefs.normalizedGap(groupGapMinutes),
            maxSetSize: StashImageGroupingPrefs.normalizedMaxSize(groupMaxSize)
        )
    }

    
    private func changeSortOption(to newOption: StashDBViewModel.ImageSortOption) {
        if gallery == nil {
            if !feedsEmbedded {
                TabManager.shared.setSortOption(for: .images, option: newOption.rawValue)
            }
        } else {
            TabManager.shared.setDetailSortOption(for: DetailViewContext.gallery.rawValue, option: newOption.rawValue)
        }
        imageListFilters.changeSortOption(to: newOption, viewModel: viewModel)
    }

    private var catalogFilterSortFABActive: Bool {
        imageListFilters.catalogFilterSortFABActive
    }

    /// Search → Show All: apply `q` even after catalog bootstrap / Settings defaults.
    @discardableResult
    private func consumeCoordinatorImageSearchIfNeeded() -> Bool {
        guard gallery == nil, !feedsEmbedded else { return false }
        let incoming = coordinator.activeSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !incoming.isEmpty else { return false }

        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if searchText != incoming {
                searchText = incoming
            }
            viewModel.currentImageSearchQuery = incoming
            coordinator.activeSearchText = ""
            coordinator.noDefaultFilter = false
            imageListFilters.hasCompletedInitialBootstrap = true
            imageListFilters.refetchImages(viewModel: viewModel, initial: true)
        }
        return true
    }

    /// Applies Settings → Default Filters for Images. Returns `true` if selection changed.
    @discardableResult
    private func applyImagesDefaultFilterFromSettingsIfNeeded(force: Bool) -> Bool {
        guard gallery == nil else { return false }
        // Feeds performer/tag handoff: stay on Filter = None until the user picks a filter.
        if imageListFilters.suppressSettingsDefaultFilter { return false }
        if !force, didApplyDefaultFilter || imageListFilters.selectedFilter != nil { return false }

        if let defaultId = TabManager.shared.getDefaultFilterId(for: .images),
           let filter = viewModel.savedFilters[defaultId] {
            let already =
                imageListFilters.selectedFilter?.id == filter.id
                && imageListFilters.catalogPresetRowSelection == ListLivePresetTag.serverRow(filter.id)
            imageListFilters.selectedFilter = filter
            imageListFilters.catalogPresetRowSelection = ListLivePresetTag.serverRow(filter.id)
            imageListFilters.syncLiveChipsFromSelectedFilter(viewModel: viewModel)
            didApplyDefaultFilter = true
            return force || !already
        }

        if force {
            let hadSelection =
                imageListFilters.selectedFilter != nil || !imageListFilters.catalogPresetRowSelection.isEmpty
            imageListFilters.selectedFilter = nil
            imageListFilters.catalogPresetRowSelection = ""
            imageListFilters.clearLiveChipsOnly()
            return hadSelection
        }
        return false
    }

    /// Wie `ScenesView`: nur echte Bildlisten-Ladevorgänge blockieren, nicht `viewModel.isLoading` von anderen Queries.
    private var showsBlockingInitialLoad: Bool {
        if gallery != nil {
            viewModel.isLoadingGalleryImages && viewModel.galleryImages.isEmpty
        } else {
            viewModel.isLoadingImages && viewModel.allImages.isEmpty
        }
    }

    /// Verbindungs- bzw. Ladefehler für die Bildliste (`imageFindListError` ist gegen Races mit `fetchSavedFilters` stabil).
    /// Only the image list's *own* failure counts. `errorMessage` is the view model's global slot —
    /// any unrelated request that failed (saved filters, picker options) used to turn an empty
    /// result into "Server not reachable", so a filter with no hits read as a broken server.
    private var imagesListShowsConnectionError: Bool {
        displayedImages.isEmpty && viewModel.imageFindListError != nil
    }

    var body: some View {
        imagesCoreChrome
            // Owned by the list, so the viewer survives the open image being deleted.
            .navigationDestination(item: $fullscreenImageId) { imageId in
                FullScreenImageView(
                    images: fullScreenFeedBinding(),
                    selectedImageId: imageId,
                    onLoadMore: { loadMoreImagesIfNeeded() }
                )
            }
            .sheet(isPresented: $imageListFilters.showFilterSortSheet, content: imagesFilterSortSheet)
            .onChange(of: imageListFilters.catalogPresetRowSelection) { _, newId in
                imageListFilters.handlePresetSelection(newId, viewModel: viewModel)
            }
            .alert(tr("action_save_as_new"), isPresented: $imageListFilters.showSaveAsCatalogPresetAlert) {
                TextField(tr("name"), text: $imageListFilters.catalogPresetNameInput)
                Button(tr("action_save")) { imageListFilters.savePresetAs(name: imageListFilters.catalogPresetNameInput, viewModel: viewModel) }
                Button(tr("action_cancel"), role: .cancel) {}
            } message: {
                Text(tr("hint_save_current_sort_filter_and"))
            }
            .alert(tr("action_rename"), isPresented: $imageListFilters.showRenameCatalogPresetAlert) {
                TextField(tr("name"), text: $imageListFilters.renameCatalogPresetInput)
                Button(tr("action_save")) { imageListFilters.renamePreset(to: imageListFilters.renameCatalogPresetInput, viewModel: viewModel) }
                Button(tr("action_cancel"), role: .cancel) {}
            } message: {
                Text(tr("hint_rename_this_preset_or_saved"))
            }
            .alert(tr("confirm_delete_filter"), isPresented: $imageListFilters.showDeleteCatalogPresetAlert) {
                Button(tr("action_delete"), role: .destructive) { imageListFilters.deletePreset(viewModel: viewModel) }
                Button(tr("action_cancel"), role: .cancel) {}
            } message: {
                Text(imageListFilters.deletePresetConfirmationText(viewModel: viewModel))
            }
    }

    private var imagesCoreChrome: some View {
        Group {
            if configManager.activeConfig == nil {
                ConnectionErrorView {
                    imageListFilters.refetchImages(viewModel: viewModel, initial: true)
                }
            } else if showsBlockingInitialLoad {
                VStack(spacing: 0) {
                    if let gallery {
                        openedGalleryTop(gallery)
                            .padding(16)
                    }
                    if showsQuickBar { quickBar }
                    StandardLoadingView(message: tr("loading_images"))
                }
            } else if imagesListShowsConnectionError {
                // Show what actually failed — a timeout and a rejected query need different fixes.
                ConnectionErrorView(title: viewModel.imageFindListError ?? tr("server_not_reachable")) {
                    imageListFilters.refetchImages(viewModel: viewModel, initial: true)
                }
            } else if displayedImages.isEmpty {
                VStack(spacing: 0) {
                    if let gallery {
                        openedGalleryTop(gallery)
                            .padding(16)
                    }
                    if showsQuickBar && (!imageListFilters.criteriaDocument.isEmpty || activeImagePresetName != nil) {
                        quickBar
                    }
                    SharedEmptyStateView(
                        icon: "camera.fill",
                        title: tr("empty_images_found"),
                        buttonText: tr("action_reload"),
                        onRetry: {
                            imageListFilters.refetchImages(viewModel: viewModel, initial: true)
                        }
                    )
                }
            } else {
                // Plain lists pin the bar above the grid so it always shows, also after coming back
                // from an image (the return scroll used to push it under the chrome). An opened
                // gallery keeps it in the scroll content below its header.
                GeometryReader { viewport in
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(spacing: 12) {
                                if let gallery {
                                    openedGalleryTop(gallery)
                                }
                                if showsQuickBar && gallery != nil {
                                    // The bar pads itself; undo the column's inset so chips scroll edge to edge.
                                    quickBar.padding(.horizontal, -16)
                                }
                                gridContent
                            }
                            .padding(.horizontal, 16)
                            // Same top inset as SceneDetail under custom chrome (no phantom nav gap);
                            // under the pinned bar its own bottom padding is the gap, like the other lists.
                            .padding(.top, pinsQuickBar ? 0 : 16)
                            .padding(.bottom, 16 + (isSelectionMode ? 80 : 0))
                        }
                        .collapsesCatalogChrome(enabled: gallery == nil)
                        .refreshable {
                            imageListFilters.refetchImages(viewModel: viewModel, initial: true)
                        }
                        // After `.refreshable`: with the refresh action outside the bar, the sort pills
                        // of this list laid out and took taps but were never drawn.
                        .catalogPinnedQuickBar {
                            if pinsQuickBar {
                                quickBar
                            }
                        }
                        .onScrollPhaseChange { _, newPhase in
                            let scrolling = newPhase != .idle
                            isFeedScrolling = scrolling
                            if scrolling {
                                autoplayVideoImageId = nil
                            } else {
                                recomputeAutoplayTarget()
                            }
                        }
                        .onAppear {
                            feedViewportFrame = viewport.frame(in: .global)
                            // Coming back from an image or a pushed page the scroll view still has
                            // its offset; scrolling here moved the feed to another place.
                            let restoresPosition = !didRestoreListPosition
                            didRestoreListPosition = true
                            if restoresPosition, let id = lastOpenedImageId {
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                                    proxy.scrollTo(id, anchor: .top)
                                }
                            }
                            recomputeAutoplayTarget()
                        }
                        .onChange(of: viewport.size) { _, _ in
                            feedViewportFrame = viewport.frame(in: .global)
                            recomputeAutoplayTarget()
                        }
                        .onPreferenceChange(ImagesFeedVideoFrameKey.self) { frames in
                            // Skip during scroll — geometry probes + @State writes cause jank.
                            guard !isFeedScrolling else { return }
                            videoCardFrames = frames
                            recomputeAutoplayTarget()
                        }
                        .onChange(of: imagesFeedVideoAutoplay) { _, _ in
                            recomputeAutoplayTarget()
                        }
                        .onChange(of: effectiveCardColumns) { _, _ in
                            recomputeAutoplayTarget()
                        }
                        .onChange(of: isSelectionMode) { _, _ in
                            recomputeAutoplayTarget()
                        }
                    }
                    .frame(width: viewport.size.width, height: viewport.size.height)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(FeedsEmbeddedNavigationChrome(
            enabled: !isOpenedGallery && feedsEmbedded
        ))
        .applyAppBackground()
        .stashyBottomOverlay {
            if isSelectionMode {
                floatingDeleteBar
            }
        }
        .onChange(of: showsDeleteActions) { _, shown in
            guard !shown, isSelectionMode else { return }
            isSelectionMode = false
            selectedImageIds.removeAll()
        }
        .alert(tr("confirm_delete_arg_images", selectedImageIds.count), isPresented: $showDeleteConfirmation) {
            Button(tr("action_cancel"), role: .cancel) { }
            Button(tr("action_delete"), role: .destructive) {
                deleteSelectedImages()
            }
        } message: {
            Text(tr("hint_these_images_will_be_permanently"))
        }
        .modifier(OpenedGalleryDetailChrome(
            isOpenedGallery: isOpenedGallery,
            config: openedGalleryChromeConfig
        ) {
            openedGalleryNavBar
        })
        .sheet(isPresented: $showingEditGallerySheet) {
            if let gallery {
                EditGallerySheet(gallery: gallery, viewModel: viewModel, onDeleted: { dismiss() }) { updated in
                    self.gallery = updated
                }
            }
        }
        .onAppear {
            // Feeds → Pics: parent already restored session sort/filter — do not clobber with Images-tab defaults.
            if feedsEmbedded, gallery == nil {
                if lastOpenedImageId == nil {
                    lastOpenedImageId = imageListFilters.sessionLastOpenedImageId
                }
                if viewModel.savedFilters.isEmpty {
                    viewModel.fetchSavedFilters()
                }
                if viewModel.allImages.isEmpty && !viewModel.isLoadingImages {
                    imageListFilters.refetchImages(viewModel: viewModel, initial: true)
                }
                imageListFilters.hasCompletedInitialBootstrap = true
                return
            }

            // Search → Show All must win over bootstrap / Settings default filter.
            if consumeCoordinatorImageSearchIfNeeded() {
                if viewModel.savedFilters.isEmpty {
                    viewModel.fetchSavedFilters()
                }
                return
            }

            // Catalog: after the first bootstrap, returning from FullScreenImageView (or a view remount)
            // must keep filter/sort/session — do not re-apply Settings defaults.
            if gallery == nil, imageListFilters.hasCompletedInitialBootstrap {
                imageListFilters.rehydrateFromViewModelSessionIfNeeded(viewModel)
                if lastOpenedImageId == nil {
                    lastOpenedImageId = imageListFilters.sessionLastOpenedImageId
                }
                if viewModel.savedFilters.isEmpty {
                    viewModel.fetchSavedFilters()
                }
                return
            }

            // Apply default sort option
            let defaultSortStr: String
            if gallery != nil {
                defaultSortStr = TabManager.shared.getDetailSortOption(for: DetailViewContext.gallery.rawValue) ?? "dateDesc"
            } else {
                defaultSortStr = TabManager.shared.getSortOption(for: .images) ?? "dateDesc"
            }
            
            if let defaultSort = StashDBViewModel.ImageSortOption(rawValue: defaultSortStr) {
                 imageListFilters.selectedSortOption = defaultSort
                 viewModel.currentImageSortOption = defaultSort
                 if gallery != nil {
                     viewModel.currentGalleryImageSortOption = defaultSort
                 }
            }

            if consumeCoordinatorImageSearchIfNeeded() {
                imageListFilters.hasCompletedInitialBootstrap = true
            } else if gallery != nil, viewModel.galleryImages.isEmpty {
                imageListFilters.refetchImages(viewModel: viewModel, initial: true)
            } else if gallery == nil {
                imageListFilters.rehydrateFromViewModelSessionIfNeeded(viewModel)
                // Settings → Default Filters: apply before first fetch when filters are already loaded.
                let appliedDefault = applyImagesDefaultFilterFromSettingsIfNeeded(force: false)
                let defaultPending = TabManager.shared.getDefaultFilterId(for: .images) != nil && viewModel.savedFilters.isEmpty
                if !defaultPending, (appliedDefault || viewModel.allImages.isEmpty) {
                    imageListFilters.refetchImages(viewModel: viewModel, initial: true)
                }
                // Wait for `savedFilters` when a Settings default is configured but not loaded yet.
                if !defaultPending {
                    imageListFilters.hasCompletedInitialBootstrap = true
                }
            }

            viewModel.fetchSavedFilters()
        }
        .task(id: gallery?.id) {
            await hydrateOpenedGalleryIfNeeded()
        }
        .task(id: gallery?.id) {
            galleryScenes = []
            guard let id = gallery?.id else { return }
            galleryScenes = (try? await SceneRepository().fetchGalleryScenes(galleryId: id)) ?? []
        }
        // Scenes picked in Edit Gallery: the Metadata card shows them at once.
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("GallerySceneLinksChanged"))) { note in
            guard let id = gallery?.id, note.userInfo?["galleryId"] as? String == id else { return }
            Task {
                let fetched = (try? await SceneRepository().fetchGalleryScenes(galleryId: id)) ?? []
                if gallery?.id == id { galleryScenes = fetched }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("DefaultFilterChanged"))) { notification in
            guard gallery == nil, !feedsEmbedded else { return }
            if let tabId = notification.userInfo?["tab"] as? String, tabId == AppTab.images.rawValue {
                _ = applyImagesDefaultFilterFromSettingsIfNeeded(force: true)
                imageListFilters.refetchImages(viewModel: viewModel, initial: true)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("DefaultSortChanged"))) { notification in
            guard gallery == nil, !feedsEmbedded else { return }
            if let tabId = notification.userInfo?["tab"] as? String, tabId == AppTab.images.rawValue {
                let raw = TabManager.shared.getPersistentSortOption(for: .images) ?? "dateDesc"
                let newSort = StashDBViewModel.ImageSortOption(rawValue: raw) ?? .dateDesc
                changeSortOption(to: newSort)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("ServerConfigChanged"))) { _ in
            didApplyDefaultFilter = false
            imageListFilters.catalogPresetRowSelection = ""
            imageListFilters.selectedFilter = nil
            imageListFilters.clearLiveChipsOnly()
            imageListFilters.criteriaDocument.clear()
            imageListFilters.refreshLocalPresets()
            imageListFilters.hasCompletedInitialBootstrap = false
            imageListFilters.sessionLastOpenedImageId = nil
            imageListFilters.refetchImages(viewModel: viewModel, initial: true)
        }
        .onChange(of: coordinator.activeSearchText) { _, _ in
            _ = consumeCoordinatorImageSearchIfNeeded()
        }
        .onChange(of: searchText) { _, newValue in
            guard gallery == nil, !feedsEmbedded else { return }
            guard viewModel.currentImageSearchQuery != newValue else { return }
            viewModel.currentImageSearchQuery = newValue
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                guard newValue == searchText else { return }
                imageListFilters.refetchImages(viewModel: viewModel, initial: true)
            }
        }
        .onChange(of: viewModel.savedFilters) { _, _ in
            guard gallery == nil else { return }
            if consumeCoordinatorImageSearchIfNeeded() { return }
            // After bootstrap, a later `fetchSavedFilters` (e.g. onAppear while returning from
            // fullscreen) must not replace the user's active filter with Settings defaults.
            // `suppressSettingsDefaultFilter` blocks Settings default during Feeds deep-links.
            if !searchText.isEmpty || coordinator.noDefaultFilter {
                coordinator.noDefaultFilter = false
                return
            }
            if imageListFilters.hasCompletedInitialBootstrap,
               imageListFilters.selectedFilter != nil
                || !imageListFilters.catalogPresetRowSelection.isEmpty
                || imageListFilters.catalogFilterSortFABActive
                || imageListFilters.suppressSettingsDefaultFilter {
                imageListFilters.applyResolvedCatalogPresetPickerRowIfNeeded(viewModel: viewModel)
                return
            }
            if applyImagesDefaultFilterFromSettingsIfNeeded(force: false) {
                // Always refetch after applying Settings default — shared VM may already hold unfiltered rows.
                imageListFilters.refetchImages(viewModel: viewModel, initial: true)
                imageListFilters.hasCompletedInitialBootstrap = true
            } else if !viewModel.isLoadingSavedFilters, viewModel.allImages.isEmpty,
                      imageListFilters.selectedFilter == nil {
                imageListFilters.refetchImages(viewModel: viewModel, initial: true)
                imageListFilters.hasCompletedInitialBootstrap = true
            }
        }
        .onChange(of: viewModel.isLoadingSavedFilters) { oldValue, isLoading in
            if oldValue == true && isLoading == false, gallery == nil,
               !viewModel.isLoadingImages {
                if consumeCoordinatorImageSearchIfNeeded() { return }
                if !searchText.isEmpty || coordinator.noDefaultFilter {
                    coordinator.noDefaultFilter = false
                    return
                }
                if imageListFilters.hasCompletedInitialBootstrap,
                   imageListFilters.selectedFilter != nil
                    || !imageListFilters.catalogPresetRowSelection.isEmpty
                    || imageListFilters.catalogFilterSortFABActive
                    || imageListFilters.suppressSettingsDefaultFilter {
                    return
                }
                if applyImagesDefaultFilterFromSettingsIfNeeded(force: false) {
                    imageListFilters.refetchImages(viewModel: viewModel, initial: true)
                    imageListFilters.hasCompletedInitialBootstrap = true
                } else if viewModel.allImages.isEmpty, imageListFilters.selectedFilter == nil {
                    imageListFilters.refetchImages(viewModel: viewModel, initial: true)
                    imageListFilters.hasCompletedInitialBootstrap = true
                }
            }
        }
        .stashyCatalogChrome(imagesChromeConfig)
        .homeBreadcrumbChrome(homeMenu) { quickBar(part: .sortMenu) }
        .modifier(GalleryDownloadOptionsAlert(
            gallery: gallery,
            isPresented: $showingGalleryDownloadOptions
        ))
        // The opened gallery's own header follows a new cover set from the viewer.
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("GalleryCoverUpdated"))) { notification in
            guard let id = notification.userInfo?["galleryId"] as? String, id == gallery?.id,
                  let cover = notification.userInfo?["cover"] as? GalleryCover else { return }
            gallery?.cover = cover
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("ImageDeleted"))) { notification in
            if let imageId = notification.userInfo?["imageId"] as? String {
                viewModel.removeImage(id: imageId)
            }
        }
    }

    /// Shared detail chrome for an opened gallery. The list slots stay with
    /// `stashyCatalogChrome`, so this config carries no `listSlots`.
    private var openedGalleryChromeConfig: StashyDetailChromeConfig {
        StashyDetailChromeConfig(listSlots: nil, insetSpacing: 0)
    }

    /// Opened gallery: Back, and at the right Edit (edit mode), Select, Download, the sort menu and
    /// the filter / sort settings — like the other detail pages, no sort row above the grid. The
    /// floating bar only appears for selection mode's Done.
    private var openedGalleryNavBar: some View {
        StashySectionChromeBar {
            DetailBreadcrumbRow(crumb: openedGalleryCrumb) { quickBar(part: .sortMenu) }
                .padding(.horizontal, StashyExpandingDock.edgePadding)
                .padding(.vertical, 6)
        }
    }

    private var openedGalleryCrumb: DetailBreadcrumb {
        DetailBreadcrumb(
            sections: [.init(id: "images", title: tr("images"), systemImage: "photo")],
            selectionID: "images",
            onSelect: { _ in },
            onBack: { dismiss() }
        )
    }

    private var openedGalleryActions: [CatalogChromeSlot] {
        var actions: [CatalogChromeSlot] = []
        if appearanceManager.isEditModeEnabled {
            actions.append(CatalogChromeSlot(systemImage: "pencil", accessibilityLabel: tr("action_edit_gallery")) {
                HapticManager.light()
                showingEditGallerySheet = true
            })
        }
        if let selectImagesSlot { actions.append(selectImagesSlot) }
        if let gallery, let slot = galleryDownloadSlot(gallery) { actions.append(slot) }
        return actions
    }

    /// Enters selection mode; the floating bar then shows Done. None while Delete is hidden.
    private var selectImagesSlot: CatalogChromeSlot? {
        guard showsDeleteActions else { return nil }
        return CatalogChromeSlot(
            systemImage: "checkmark.circle",
            accessibilityLabel: tr("action_select_images"),
            action: {
                withAnimation(DesignTokens.Animation.quick) { isSelectionMode = true }
            }
        )
    }

    /// Opened-gallery top block, laid out like scene detail: one header card (cover hero
    /// with name and details overlaid), then Metadata. The grid follows below.
    @ViewBuilder
    private func openedGalleryTop(_ gallery: Gallery) -> some View {
        VStack(spacing: 12) {
            openedGalleryHeaderCard(gallery)
            openedGalleryLinkedCards(gallery)
        }
    }

    /// Cover first; without one the first loaded image; nothing -> no hero.
    private func openedGalleryHeroURL(_ gallery: Gallery) -> URL? {
        if gallery.cover != nil, let url = gallery.coverURL {
            return url
        }
        return displayedImages.first?.thumbnailURL
    }

    /// Image to open fullscreen from the hero: the cover when it is in the loaded list,
    /// otherwise the first image.
    private func openedGalleryHeroImageId(_ gallery: Gallery) -> String? {
        if let coverId = gallery.cover?.id, displayedImages.contains(where: { $0.id == coverId }) {
            return coverId
        }
        return displayedImages.first?.id
    }

    /// Single header card for an opened gallery (`DetailHeroCard`): the cover blurred as
    /// the compact band backdrop, the cover centre-cropped in the circle straddling the band
    /// edge, name, details and description in the solid section. Without a cover or loaded image
    /// a tinted band and a gallery placeholder circle. Tap opens the cover (or first image) fullscreen.
    /// Editing stays on the nav-bar pencil.
    private func openedGalleryHeaderCard(_ gallery: Gallery) -> some View {
        let heroURL = openedGalleryHeroURL(gallery)
        let heroImageId = openedGalleryHeroImageId(gallery)
        return DetailHeroCard(
            title: gallery.displayName,
            items: getGalleryHeaderDetails(gallery).map { DetailHeroItem(label: $0.label, value: $0.value) },
            description: gallery.details,
            showsHero: heroURL != nil,
            heroAccessibilityLabel: tr("action_open_cover_image"),
            onHeroTap: heroImageId.map { id in { fullscreenImageId = id } },
            isExpanded: $isHeaderExpanded,
            placeholderSystemImage: AppTab.galleries.icon
        ) {
            if let heroURL {
                CustomAsyncImage(url: heroURL) { loader in
                    if let image = loader.image {
                        image.resizable()
                            .scaledToFill()
                            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .center)
                    } else if loader.isLoading {
                        Rectangle().fill(Color.gray.opacity(DesignTokens.Opacity.placeholder))
                            .overlay(InlineSpinner(scale: .compact))
                    } else {
                        Rectangle().fill(Color.gray.opacity(DesignTokens.Opacity.placeholder))
                            .overlay(
                                Image(systemName: "photo.on.rectangle")
                                    .font(.system(size: 32))
                                    .foregroundColor(.appAccent.opacity(0.5))
                            )
                    }
                }
            }
        }
    }

    /// Scene-detail "Metadata" card for an opened gallery — only when the gallery has a
    /// studio, performers or linked scenes, or always in edit mode so one can be assigned
    /// (like Android). Edits write through `galleryUpdate`.
    @ViewBuilder
    private func openedGalleryLinkedCards(_ gallery: Gallery) -> some View {
        let performers = (gallery.performers ?? []).map { $0.toScenePerformer() }
        let studio = gallery.studio?.toSceneStudio()
        if ScenePerformersStudioCard.isVisible(performers: performers, studio: studio, scenes: galleryScenes, editing: appearanceManager.isEditModeEnabled) {
            ScenePerformersStudioCard(
                sceneId: gallery.id,
                sceneDate: gallery.date,
                performers: performers,
                studio: studio,
                onPerformersUpdated: { updated in
                    guard var current = self.gallery, current.id == gallery.id else { return }
                    current.performers = updated.map { $0.toGalleryPerformer() }
                    self.gallery = current
                },
                onStudioUpdated: { updated in
                    guard var current = self.gallery, current.id == gallery.id else { return }
                    current.studio = updated.map {
                        GalleryStudio(id: $0.id, name: $0.name, image_path: $0.imagePath, updated_at: $0.updatedAt)
                    }
                    self.gallery = current
                },
                savePerformerIds: { ids, done in
                    viewModel.updateGalleryPerformers(galleryId: gallery.id, performerIds: ids, completion: done)
                },
                saveStudioId: { id, done in
                    viewModel.updateGalleryStudio(galleryId: gallery.id, studioId: id, completion: done)
                },
                scenes: galleryScenes,
                viewModel: viewModel
            )
        }
    }

    /// Image 1-row avatar navigation passes a stub Gallery (`cover: nil`). Load full metadata for the header.
    private func hydrateOpenedGalleryIfNeeded() async {
        // Stubs (`cover: nil`) and partial galleries from scene/other queries
        // (`performers` not fetched) both need the full GalleryFields set.
        guard let current = gallery, current.cover == nil || current.performers == nil || current.tags == nil else { return }
        let query = GraphQLQueries.queryWithFragments("findGalleries")
        let variables: [String: Any] = [
            "ids": [current.id],
            "filter": ["per_page": 1]
        ]
        do {
            let response: GalleriesResponse = try await GraphQLClient.shared.execute(
                query: query,
                variables: variables
            )
            if let hydrated = response.data?.findGalleries.galleries.first {
                gallery = hydrated
            }
        } catch {
            // Keep stub + cover URL fallback; images list still works.
        }
    }

    private func getGalleryHeaderDetails(_ gallery: Gallery) -> [(label: String, value: String)] {
        var list: [(label: String, value: String)] = []
        let imageCount = max(viewModel.totalGalleryImages, gallery.imageCount ?? 0)
        if imageCount > 0 {
            list.append((label: tr("images").uppercased(), value: "\(imageCount)"))
        }
        if let date = gallery.date, !date.isEmpty {
            list.append((label: tr("date").uppercased(), value: date))
        }
        if let rating = gallery.rating100 {
            list.append((label: tr("rating").uppercased(), value: "\(rating)%"))
        }
        // Studio and performers live in their own cards below the header.
        if gallery.organized == true {
            list.append((label: tr("organized").uppercased(), value: tr("yes")))
        }
        return list
    }

    /// Download / sync control for the gallery currently being browsed.
    private func galleryDownloadSlot(_ gallery: Gallery) -> CatalogChromeSlot? {
        let isDownloading = downloadManager.activeDownloads[gallery.id] != nil
        let stored = downloadManager.downloadedGallery(id: gallery.id)

        if isDownloading {
            // Tapping while it runs cancels — a long gallery is otherwise unstoppable.
            return CatalogChromeSlot(
                systemImage: "stop.circle",
                isActive: true,
                accessibilityLabel: tr("action_cancel_download"),
                action: {
                    HapticManager.light()
                    downloadManager.cancelGalleryDownload(id: gallery.id)
                }
            )
        }
        guard stored != nil || ServerAccess.current.canDownload else { return nil }
        return CatalogChromeSlot(
            systemImage: stored == nil ? "arrow.down.doc" : "checkmark.circle.fill",
            isActive: stored != nil,
            accessibilityLabel: stored == nil ? tr("action_download_gallery") : tr("downloaded"),
            action: {
                HapticManager.light()
                showingGalleryDownloadOptions = true
            }
        )
    }

    /// Single chrome call site: legacy floating bar or native toolbar, decided by the environment flag.
    private var imagesChromeConfig: CatalogChromeConfig {
        let ownsNavBar = !isOpenedGallery && !feedsEmbedded
        return CatalogChromeConfig(
            title: tr("images"),
            ownsNavigationBar: ownsNavBar,
            visibility: CatalogFloatingChromeState(
                hasActiveServerConfig: configManager.activeConfig != nil,
                primaryListIsEmpty: displayedImages.isEmpty,
                errorMessage: viewModel.errorMessage,
                imageFindListError: viewModel.imageFindListError
            ),
            isPresented: !feedsEmbedded,
            filterSort: showsQuickBar ? nil : CatalogChromeSlot(
                systemImage: "slider.horizontal.3",
                isActive: catalogFilterSortFABActive,
                accessibilityLabel: tr("settings"),
                action: { imageListFilters.showFilterSortSheet = true }
            ),
            // An opened gallery has Select in its top bar, a Home list in the Home row; only the
            // Images tab of its own keeps it here.
            contextual: isOpenedGallery || homeMenu != nil ? nil : selectImagesSlot,
            entityActions: [],
            selection: CatalogSelectionChrome(
                isActive: isSelectionMode,
                count: selectedImageIds.count,
                onDone: {
                    withAnimation(DesignTokens.Animation.quick) { isSelectionMode = false }
                    selectedImageIds.removeAll()
                },
                onSelectAll: { selectedImageIds = Set(displayedImages.map { $0.id }) },
                onDelete: { showDeleteConfirmation = true }
            ),
            search: ownsNavBar ? CatalogSearchChrome(
                text: $searchText,
                isVisible: $isSearchVisible,
                prompt: tr("placeholder_search_images"),
                onClear: {
                    viewModel.currentImageSearchQuery = ""
                    imageListFilters.refetchImages(viewModel: viewModel, initial: true)
                }
            ) : nil
        )
    }

    @ViewBuilder
    private func imagesFilterSortSheet() -> some View {
        ImagesCatalogFilterSortSheet(
            serverFilters: imageListFilters.sortedServerImageFilters(viewModel: viewModel),
            localPresets: imageListFilters.localCatalogPresets,
            selectedPresetRowId: $imageListFilters.catalogPresetRowSelection,
            criteriaDocument: imageListFilters.criteriaDocument,
            filterMenuTitleFallback: imageListFilters.selectedFilter?.name,
            showMediaTypeFilter: imageListFilters.showImageMediaTypeFilter,
            sortOption: imageListFilters.selectedSortOption,
            onSortChange: { changeSortOption(to: $0) },
            liveMediaKind: $imageListFilters.liveFilterMediaKind,
            onApply: { imageListFilters.applyLiveFilter(viewModel: viewModel) },
            onReset: { resetAllImageFilters() },
            onRequestSave: { imageListFilters.savePresetOverwrite(viewModel: viewModel) },
            onRequestSaveAs: {
                imageListFilters.catalogPresetNameInput = ""
                imageListFilters.showSaveAsCatalogPresetAlert = true
            },
            onRequestRename: {
                if let sid = ListLivePresetTag.parseServerId(imageListFilters.catalogPresetRowSelection),
                   let n = viewModel.savedFilters[sid]?.name {
                    imageListFilters.renameCatalogPresetInput = n
                } else if let ls = ListLivePresetTag.parseLocalUUIDString(imageListFilters.catalogPresetRowSelection),
                          let uuid = UUID(uuidString: ls),
                          let p = imageListFilters.localCatalogPresets.first(where: { $0.id == uuid }) {
                    imageListFilters.renameCatalogPresetInput = p.name
                }
                imageListFilters.showRenameCatalogPresetAlert = true
            },
            onRequestDelete: { imageListFilters.showDeleteCatalogPresetAlert = true },
            showsImagesFeedAutoplaySetting: true,
            cardColumnScope: feedsEmbedded ? nil : cardColumnScope,
            forcedCardColumns: forceOneColumnFeed && !ignoreForcedOneColumnFeed ? .one : nil,
            onCardColumnsChange: { _ in ignoreForcedOneColumnFeed = true }
        )
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.appBackground)
        .onAppear {
            // Sync picker chrome only — re-applying the active filter here cleared/refetched the grid.
            imageListFilters.prepareCatalogFilterSortSheetUI(viewModel: viewModel)
        }
    }
    
    /// Sheet "Reset" and the saved-filter chip's ✕: drops the preset and every criterion.
    private func resetAllImageFilters() {
        imageListFilters.catalogPresetRowSelection = ""
        imageListFilters.selectedFilter = nil
        imageListFilters.clearLiveChipsOnly()
        imageListFilters.criteriaDocument.clear()
        imageListFilters.refetchImages(viewModel: viewModel, initial: true)
    }

    private var activeImagePresetName: String? {
        let sel = imageListFilters.catalogPresetRowSelection
        if let ls = ListLivePresetTag.parseLocalUUIDString(sel), let uuid = UUID(uuidString: ls) {
            return imageListFilters.localCatalogPresets.first { $0.id == uuid }?.name
        }
        if let sid = ListLivePresetTag.parseServerId(sel) {
            return viewModel.savedFilters[sid]?.name ?? imageListFilters.selectedFilter?.name
        }
        return imageListFilters.selectedFilter?.name
    }

    /// Feeds embed this list under their own chrome, so the bar stays out of there.
    private var showsQuickBar: Bool { !feedsEmbedded }
    private var pinsQuickBar: Bool { showsQuickBar && gallery == nil }

    @Environment(\.homeBreadcrumbMenu) private var homeMenu

    /// Above the list: the whole quick bar, or on Home (breadcrumb chrome) only the filter chips.
    private var quickBar: some View {
        quickBar(part: homeMenu == nil && gallery == nil ? .all : .chipsOnly)
    }

    private func quickBar(part: CatalogQuickBarPart) -> some View {
        CatalogListQuickBar(
            mode: .images,
            trailingActions: part == .sortMenu ? (gallery != nil ? openedGalleryActions : [selectImagesSlot].compactMap { $0 }) : [],
            sort: imageListFilters.selectedSortOption,
            onSort: { changeSortOption(to: $0) },
            document: imageListFilters.criteriaDocument,
            presetName: activeImagePresetName,
            onClearPreset: { resetAllImageFilters() },
            onFiltersChanged: { imageListFilters.applyLiveFilter(viewModel: viewModel) },
            onOpenFilters: { imageListFilters.showFilterSortSheet = true },
            collapsesOnScroll: gallery == nil,
            part: part
        )
    }

    private var displayedImages: [StashImage] {
        gallery != nil ? viewModel.galleryImages : viewModel.allImages
    }

    
    @ViewBuilder
    private var gridContent: some View {
        LazyVGrid(columns: columns, spacing: 12) {
            if usesOneColumnFeedLayout {
                let posts = oneColumnFeedPosts
                ForEach(posts, id: \.id) { post in
                    imageGroupCell(post.images)
                        .onAppear {
                            if let index = posts.firstIndex(where: { $0.id == post.id }) {
                                // Before the end, so the next page is there when it is reached.
                                if index >= posts.count - 3 { loadMoreImagesIfNeeded() }
                                prefetchThumbnails(posts.dropFirst(index + 1).prefix(4).compactMap(\.images.first))
                            }
                        }
                }
            } else {
                ForEach(displayedImages) { image in
                    imageCell(image)
                        .onAppear {
                            if image.id == displayedImages.last?.id {
                                loadMoreImagesIfNeeded()
                            }
                            let images = displayedImages
                            if let index = images.firstIndex(where: { $0.id == image.id }) {
                                prefetchThumbnails(Array(images.dropFirst(index + 1).prefix(6)))
                            }
                        }
                }
            }
            
            // Loading Indicator
            if viewModel.isLoadingImages || viewModel.isLoadingGalleryImages {
                ProgressView()
                    .padding()
            }
        }
        .measuresGridWidth($cardGridWidth)
        // Force cell rebuild — LazyVGrid otherwise keeps stale square/16:9 sizes.
        .id(effectiveCardColumns)
    }
    
    /// 2-column grid stays square; 1/row uses per-image orientation (see `StashImage.oneColumnFeedAspectRatio`).
    private var imageCardAspectRatio: CGFloat { 1.0 }

    /// Stash makes an image thumbnail on request (0.3–0.9 s each on a large library): fetch the
    /// next ones while the user looks at the current card.
    private func prefetchThumbnails(_ images: [StashImage]) {
        ImageLoader.prefetch(images.compactMap(\.thumbnailURL))
    }

    private func loadMoreImagesIfNeeded() {
        if let gallery = gallery {
            viewModel.loadMoreGalleryImages(galleryId: gallery.id)
        } else {
            viewModel.loadMoreImages()
        }
    }

    /// Same order as the 1/row overview (grouped posts flattened); 2-col uses the raw list.
    private var fullscreenSwipeImages: [StashImage] {
        if usesOneColumnFeedLayout {
            return oneColumnFeedPosts.flatMap(\.images)
        }
        return displayedImages
    }

    private func fullScreenFeedBinding() -> Binding<[StashImage]> {
        Binding(
            get: { fullscreenSwipeImages },
            set: { newImages in
                // Persist deletes/edits onto the source list (API order), not the swipe projection.
                let byId = Dictionary(uniqueKeysWithValues: newImages.map { ($0.id, $0) })
                let remainingIds = Set(byId.keys)
                let updated = displayedImages.compactMap { img -> StashImage? in
                    guard remainingIds.contains(img.id) else { return nil }
                    return byId[img.id] ?? img
                }
                if gallery != nil {
                    viewModel.galleryImages = updated
                } else {
                    viewModel.allImages = updated
                }
            }
        )
    }

    @ViewBuilder
    private func imageGroupCell(_ images: [StashImage]) -> some View {
        ImageGroupCatalogCell(
            images: images,
            currentGalleryId: gallery?.id,
            autoplayVideoImageId: feedAutoplayGateOpen ? autoplayVideoImageId : nil,
            reportsFeedVideoFrame: feedAutoplayGateOpen,
            viewModel: viewModel,
            onLoadMore: { loadMoreImagesIfNeeded() },
            onOpened: { openFullscreen(id: $0) },
            onImageUpdated: { patchFeedImage($0) }
        )
        .id(images[0].id)
    }

    /// Optimistic rating / O-counter edits from a feed post land on the source list.
    private func patchFeedImage(_ image: StashImage) {
        if gallery != nil {
            if let index = viewModel.galleryImages.firstIndex(where: { $0.id == image.id }) {
                viewModel.galleryImages[index] = image
            }
        } else if let index = viewModel.allImages.firstIndex(where: { $0.id == image.id }) {
            viewModel.allImages[index] = image
        }
    }

    @ViewBuilder
    private func imageCell(_ image: StashImage) -> some View {
        Group {
            if isSelectionMode {
                Button {
                    toggleSelection(for: image.id)
                } label: {
                    ImageThumbnailCard(image: image, aspectRatio: imageCardAspectRatio, prefersTitle: gallery != nil)
                        .overlay(
                            ZStack {
                                if selectedImageIds.contains(image.id) {
                                    Color.black.opacity(DesignTokens.Opacity.medium)
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.title)
                                        .foregroundColor(appearanceManager.tintColor)
                                } else {
                                    Color.clear
                                    Image(systemName: "circle")
                                        .font(.title)
                                        .foregroundColor(.white.opacity(0.7))
                                        .shadow(radius: 2)
                                }
                            }
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(image.title ?? tr("image"))
                .accessibilityAddTraits(selectedImageIds.contains(image.id) ? .isSelected : [])
            } else {
                // No per-row `NavigationLink`: it would be torn down when the image is deleted
                // from fullscreen, popping the viewer. The push lives on the list itself.
                Button {
                    openFullscreen(id: image.id)
                } label: {
                    ImageThumbnailCard(image: image, aspectRatio: imageCardAspectRatio, prefersTitle: gallery != nil)
                }
                .buttonStyle(.plain)
                .id(image.id)
            }
        }
    }

    private func rememberOpenedImage(id: String) {
        lastOpenedImageId = id
        if gallery == nil {
            imageListFilters.sessionLastOpenedImageId = id
        }
    }

    private func openFullscreen(id: String) {
        rememberOpenedImage(id: id)
        fullscreenImageId = id
    }
    
    // MARK: - Multi-Select Logic
    
    private func toggleSelection(for id: String) {
        if selectedImageIds.contains(id) {
            selectedImageIds.remove(id)
        } else {
            selectedImageIds.insert(id)
        }
    }
    
    private func deleteSelectedImages() {
        isDeleting = true
        let idsToDelete = Array(selectedImageIds)
        
        // Simple batch delete (could be optimized with a dedicated batch API if available)
        // For now, we'll just iterate. This is not atomic but functional.
        let group = DispatchGroup()
        // Collected on main: the completions report success, which used to be ignored — the
        // toast claimed every image was deleted and the failed ones silently reappeared.
        var failedIds = Set<String>()

        for id in idsToDelete {
            group.enter()
            viewModel.deleteImage(imageId: id) { success in
                DispatchQueue.main.async {
                    if !success { failedIds.insert(id) }
                    group.leave()
                }
            }
        }

        group.notify(queue: .main) {
            let count = idsToDelete.count - failedIds.count
            isDeleting = false
            if failedIds.isEmpty {
                selectedImageIds.removeAll()
                withAnimation(DesignTokens.Animation.quick) { isSelectionMode = false }
                ToastManager.shared.show(count == 1 ? tr("arg_image_deleted", count) : tr("arg_images_deleted", count), icon: "trash", style: .success)
            } else {
                // Keep the failed ones selected so the user can retry.
                selectedImageIds = failedIds
                ToastManager.shared.show(tr("arg_deleted_of_failed", count, idsToDelete.count, failedIds.count), icon: "exclamationmark.triangle.fill", style: .error)
            }

            imageListFilters.refetchImages(viewModel: viewModel, initial: true)
        }
    }
    
    private var floatingDeleteBar: some View {
        HStack(spacing: DesignTokens.Spacing.md) {
            Text(tr("arg_selected_count", selectedImageIds.count))
                .font(.subheadline)
                .fontWeight(.bold)
                .foregroundColor(.primary)

            Button(role: .destructive) {
                showDeleteConfirmation = true
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: DesignTokens.Chrome.fabIconSize, weight: .semibold))
                    .foregroundColor(.red)
            }
            .accessibilityLabel(tr("action_delete"))
            .disabled(selectedImageIds.isEmpty)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, DesignTokens.Chrome.fabInnerPadding)
        .background(
            Capsule()
                .fill(.ultraThinMaterial)
                .floatingShadow()
        )
        .overlay(
            Capsule()
                .stroke(Color.primary.opacity(DesignTokens.Chrome.strokeOpacity), lineWidth: 0.5)
        )
        .frame(height: 44)
        .padding(.horizontal, DesignTokens.Chrome.fabOuterPadding)
        .padding(.bottom, DesignTokens.Chrome.fabBottomPadding)
    }
}
/// Reports visible video card frames (global) so the feed can pick a single centered autoplay target.
struct ImagesFeedVideoFrameKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

/// 1/row Feeds-style post: header overlay on orientation-aware image + optional set thumb strip.
struct ImageGroupCatalogCell: View {
    let images: [StashImage]
    /// When already inside a gallery detail, skip linking back to the same gallery.
    var currentGalleryId: String? = nil
    /// Only the image with this id may autoplay (most centered video).
    var autoplayVideoImageId: String? = nil
    /// Disable while scrolling — PreferenceKey geometry probes cause scroll jank.
    var reportsFeedVideoFrame: Bool = false
    /// Rating + O-counter buttons (same as Feeds › Clips) need a view model for the mutations;
    /// without one the buttons are hidden.
    var viewModel: StashDBViewModel? = nil
    let onLoadMore: () -> Void
    /// Tapped to open fullscreen — the parent owns the push.
    let onOpened: (String) -> Void
    /// Optimistic rating / O-counter edit — the parent writes it back to its source list.
    var onImageUpdated: ((StashImage) -> Void)? = nil

    @State private var visibleImageId: String
    @State private var tagEditorImage: StashImage?
    @State private var performerEditorImage: StashImage?
    @ObservedObject private var appearanceManager = AppearanceManager.shared

    init(
        images: [StashImage],
        currentGalleryId: String? = nil,
        autoplayVideoImageId: String? = nil,
        reportsFeedVideoFrame: Bool = false,
        viewModel: StashDBViewModel? = nil,
        onLoadMore: @escaping () -> Void,
        onOpened: @escaping (String) -> Void,
        onImageUpdated: ((StashImage) -> Void)? = nil
    ) {
        self.images = images
        self.currentGalleryId = currentGalleryId
        self.autoplayVideoImageId = autoplayVideoImageId
        self.reportsFeedVideoFrame = reportsFeedVideoFrame
        self.viewModel = viewModel
        self.onLoadMore = onLoadMore
        self.onOpened = onOpened
        self.onImageUpdated = onImageUpdated
        _visibleImageId = State(initialValue: images[0].id)
    }

    private var visibleImage: StashImage {
        images.first(where: { $0.id == visibleImageId }) ?? images[0]
    }

    private var visibleIndex: Int {
        images.firstIndex(where: { $0.id == visibleImageId }) ?? 0
    }

    /// One frame for the whole set: the tallest image's 1/row ratio (portrait is capped there).
    private var setAspectRatio: CGFloat {
        images.map(\.oneColumnFeedAspectRatio).min() ?? visibleImage.oneColumnFeedAspectRatio
    }

    private var allowsVisibleVideoAutoplay: Bool {
        visibleImage.isVideo && autoplayVideoImageId == visibleImage.id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .top) {
                // The push is owned by the parent's `navigationDestination`, not by this row:
                // a `NavigationLink` here dies with its cell, so deleting the open image from
                // fullscreen would pop the viewer.
                if images.count > 1 {
                    // Grouped set: swipe through the images; the thumb strip below follows.
                    #if os(macOS)
                    // macOS has no paging TabView: a paging scroll view, trackpad-swipeable.
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 0) {
                            ForEach(images) { img in
                                heroButton(for: img)
                                    .containerRelativeFrame(.horizontal)
                                    .id(img.id)
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .scrollTargetBehavior(.paging)
                    .scrollIndicators(.never)
                    .scrollPosition(id: Binding(
                        get: { Optional(visibleImageId) },
                        set: { if let id = $0 { visibleImageId = id } }
                    ))
                    .aspectRatio(setAspectRatio, contentMode: .fit)
                    #else
                    TabView(selection: $visibleImageId) {
                        ForEach(images) { img in
                            heroButton(for: img).tag(img.id)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                    .aspectRatio(setAspectRatio, contentMode: .fit)
                    #endif
                } else {
                    heroButton(for: visibleImage)
                }

                ImageCatalogFeedHeader(
                    image: visibleImage,
                    currentGalleryId: currentGalleryId,
                    onEditPerformers: viewModel == nil ? nil : { openPerformerEditor(for: visibleImage) }
                )

                HStack(alignment: .bottom, spacing: 8) {
                    if images.count > 1 {
                        Text("\(visibleIndex + 1)/\(images.count)")
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(.white)
                            .modifier(StashyChromePillStyle(height: StashyExpandingDock.stackedButtonSize, hashtagColors: true))
                            .allowsHitTesting(false)
                            .accessibilityLabel(tr("image_arg_of_arg", visibleIndex + 1, images.count))
                    }
                    Spacer(minLength: 0)
                    if viewModel != nil, ServerAccess.current.canEdit {
                        rateChrome
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }

            tagRow(for: visibleImage)

            if images.count > 1 {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        // Lazy: a set has up to 100 images, and every thumb is work for the server.
                        LazyHStack(spacing: 8) {
                            ForEach(images) { img in
                                Button {
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        visibleImageId = img.id
                                    }
                                } label: {
                                    ImageGroupThumbView(
                                        image: img,
                                        size: 56,
                                        isSelected: img.id == visibleImageId
                                    )
                                }
                                .buttonStyle(.plain)
                                .id(img.id)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                    }
                    .frame(height: 72)
                    .onChange(of: visibleImageId) { _, newId in
                        withAnimation(.easeInOut(duration: 0.2)) {
                            proxy.scrollTo(newId, anchor: .center)
                        }
                    }
                }
            }
        }
        .background(Color.secondaryAppBackground)
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.card))
        .contentShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.card))
        .cardShadow()
        .onChange(of: images.map(\.id)) { _, ids in
            if !ids.contains(visibleImageId) {
                visibleImageId = images.first?.id ?? visibleImageId
            }
        }
        .sheet(item: $tagEditorImage) { image in
            if let viewModel {
                AddTagsSheet(target: .image(image), viewModel: viewModel) { updated in
                    onImageUpdated?(image.withTags(updated))
                }
            }
        }
        .sheet(item: $performerEditorImage) { image in
            if let viewModel {
                AddPerformerToSceneSheet(
                    sceneId: "",
                    currentPerformers: (image.performers ?? []).map { $0.toScenePerformer() },
                    viewModel: viewModel,
                    savePerformerIds: { ids, done in
                        viewModel.updateImagePerformers(imageId: image.id, performerIds: ids, completion: done)
                    }
                ) { updated in
                    let performers = updated.map { $0.toGalleryPerformer() }
                    var patched = images.first(where: { $0.id == image.id }) ?? image
                    patched.performers = performers
                    onImageUpdated?(patched)
                    StashImage.postPerformersUpdated(imageId: image.id, performers: performers)
                    HapticManager.success()
                    ToastManager.shared.show(tr("performers_updated"))
                }
            }
        }
    }
}

extension ImageGroupCatalogCell {
    /// Refuses images whose list was fetched without performers — saving from there
    /// would drop everyone already on the image.
    fileprivate func openPerformerEditor(for image: StashImage) {
        guard image.performers != nil else {
            HapticManager.error()
            ToastManager.shared.show(tr("error_load_performers"), icon: "exclamationmark.triangle.fill", style: .error)
            return
        }
        performerEditorImage = image
    }

    // MARK: Tags (same row as Feeds: pinned "+", scrolling chips)

    @ViewBuilder
    fileprivate func tagRow(for image: StashImage) -> some View {
        let tags = image.tags ?? []
        let canEdit = appearanceManager.isEditModeEnabled && viewModel != nil
        let showsTagRow = !tags.isEmpty || canEdit || AITagSuggestionManager.shared.isActive
        if showsTagRow {
            HStack(spacing: 6) {
                if canEdit {
                    Button {
                        tagEditorImage = image
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 12, weight: .bold))
                            .frame(height: tagChipGlyphHeight)
                            .foregroundColor(.primary.opacity(0.8))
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
                            Text("#\(tag.name)")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(.primary.opacity(0.8))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .stashyGlass(shape: Capsule())
                                .contextMenu {
                                    if canEdit {
                                        Button(role: .destructive) {
                                            removeTag(tag, from: image)
                                        } label: {
                                            Label(tr("action_remove_tag"), systemImage: "trash")
                                        }
                                    }
                                }
                        }

                        AITagSuggestionBar(target: .image(image)) { newTags in
                            onImageUpdated?(image.withTags(newTags))
                        }
                    }
                }
                // Fresh identity per image, otherwise the next picture inherits the
                // previous horizontal scroll offset.
                .id(image.id)
            }
            .frame(height: 24)
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, images.count > 1 ? 0 : 8)
        }
    }

    private func removeTag(_ tag: Tag, from image: StashImage) {
        let remaining = (image.tags ?? []).filter { $0.id != tag.id }
        Task {
            let success = await AITagSuggestionManager.shared.write(tags: remaining, to: .image(image))
            if success {
                onImageUpdated?(image.withTags(remaining))
                HapticManager.success()
                ToastManager.shared.show(tr("removed_arg", tag.name))
            } else {
                HapticManager.error()
                ToastManager.shared.show(tr("error_remove_tag"), icon: "exclamationmark.triangle.fill", style: .error)
            }
        }
    }

    @ViewBuilder
    fileprivate func heroButton(for image: StashImage) -> some View {
        let isVisible = image.id == visibleImageId
        Button {
            onOpened(image.id)
        } label: {
            ImageThumbnailCard(
                image: image,
                // A set keeps one frame (its tallest image) so the height never jumps on swipe;
                // wider images are letterboxed instead of cropped.
                aspectRatio: setAspectRatio,
                showsOverlayChrome: false,
                allowsVideoAutoplay: isVisible && allowsVisibleVideoAutoplay,
                reportsFeedVideoFrame: reportsFeedVideoFrame && isVisible,
                fitsMedia: images.count > 1 && image.oneColumnFeedAspectRatio > setAspectRatio + 0.01
            )
            .id(image.id)
        }
        .buttonStyle(.plain)
    }

    // MARK: Rating + O-counter (same buttons as Feeds › Clips)

    @ViewBuilder
    fileprivate var rateChrome: some View {
        let image = visibleImage
        let oCounter = image.o_counter ?? 0
        let stars = max(0, min(5, Int(round(Double(image.rating100 ?? 0) / 20.0))))

        // Side by side: rating left, O-counter right.
        HStack(alignment: .bottom, spacing: 8) {
            Menu {
                Button {
                    setRating(of: image, stars: 0)
                } label: {
                    HStack {
                        Text(tr("action_clear_rating"))
                        if stars == 0 { Image(systemName: "checkmark") }
                    }
                }
                Divider()
                ForEach(1...5, id: \.self) { s in
                    Button {
                        setRating(of: image, stars: s)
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
            .accessibilityLabel(tr("rating"))
            Button {
                incrementOCounter(of: image)
            } label: {
                VStack(spacing: 2) {
                    Image(systemName: oCounter > 0 ? AppearanceManager.shared.oCounterIconFilled : AppearanceManager.shared.oCounterIcon)
                        .font(.system(size: StashyExpandingDock.iconSize, weight: .semibold))
                        .foregroundColor(.white.opacity(oCounter > 0 ? 1.0 : StashyExpandingDock.inactiveIconOpacity))
                    Text("\(oCounter)")
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(.white.opacity(StashyExpandingDock.inactiveIconOpacity))
                }
                .modifier(StashyChromePillStyle(height: StashyExpandingDock.stackedButtonSize, width: StashyExpandingDock.stackedButtonSize, hashtagColors: true))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(tr("o_count"))
            .oCounterRemovalMenu(
                count: oCounter,
                onRemoveOne: { changeOCounter(of: image, .decrement) },
                onReset: { changeOCounter(of: image, .reset) }
            )
        }
        .fixedSize()
    }

    /// Long-press menu: remove the last O or reset them all, optimistic with rollback.
    private func changeOCounter(of image: StashImage, _ mutation: StashDBViewModel.OCounterMutation) {
        guard let viewModel else { return }
        let original = image.o_counter ?? 0
        onImageUpdated?(image.withOCounter(mutation == .reset ? 0 : max(0, original - 1)))
        viewModel.mutateImageOCounter(imageId: image.id, mutation) { returnedCount in
            if let count = returnedCount {
                onImageUpdated?(image.withOCounter(count))
            } else {
                onImageUpdated?(image.withOCounter(original))
                ToastManager.shared.show(tr("error_update_o_count"), icon: "exclamationmark.triangle", style: .error)
            }
        }
    }

    private func incrementOCounter(of image: StashImage) {
        guard let viewModel else { return }
        let original = image.o_counter ?? 0
        onImageUpdated?(image.withOCounter(original + 1))
        HapticManager.light()
        viewModel.incrementImageOCounter(imageId: image.id) { returnedCount in
            DispatchQueue.main.async {
                if let count = returnedCount {
                    onImageUpdated?(image.withOCounter(count))
                } else {
                    onImageUpdated?(image.withOCounter(original))
                    ToastManager.shared.show(tr("error_update_o_count"), icon: "exclamationmark.triangle", style: .error)
                }
            }
        }
    }

    private func setRating(of image: StashImage, stars: Int) {
        guard let viewModel else { return }
        let original = image.rating100
        let rating100: Int? = stars > 0 ? stars * 20 : nil
        onImageUpdated?(image.withRating(rating100))
        viewModel.updateImageRating(imageId: image.id, rating100: rating100) { success in
            if !success {
                DispatchQueue.main.async {
                    onImageUpdated?(image.withRating(original))
                    ToastManager.shared.show(tr("error_save_rating"), icon: "exclamationmark.triangle", style: .error)
                }
            }
        }
    }
}

/// Semi-transparent header overlaid on the 1/row thumbnail.
/// Feeds › Pics: a tap on a name filters the feed by that performer, like Clips. Elsewhere it is
/// nil and the name opens the performer.
private struct ImageFeedPerformerTapKey: EnvironmentKey {
    static let defaultValue: ((GalleryPerformer) -> Void)? = nil
}

extension EnvironmentValues {
    var imageFeedPerformerTap: ((GalleryPerformer) -> Void)? {
        get { self[ImageFeedPerformerTapKey.self] }
        set { self[ImageFeedPerformerTapKey.self] = newValue }
    }
}

struct ImageCatalogFeedHeader: View {
    let image: StashImage
    var currentGalleryId: String? = nil
    /// Edit mode "+" behind the names; `nil` hides it (no view model to save with).
    var onEditPerformers: (() -> Void)? = nil
    @ObservedObject private var appearanceManager = AppearanceManager.shared
    @Environment(\.imageFeedPerformerTap) private var onPerformerTap

    private var performers: [GalleryPerformer] {
        image.performers ?? []
    }

    /// Prefer a gallery other than the one currently open (if any).
    private var linkedGallery: ImageGallery? {
        guard let galleries = image.galleries, !galleries.isEmpty else { return nil }
        if let currentGalleryId {
            return galleries.first(where: { $0.id != currentGalleryId })
        }
        return galleries.first
    }

    private var galleryDestination: Gallery? {
        guard let g = linkedGallery else { return nil }
        return Gallery(
            id: g.id,
            title: g.title ?? tr("gallery"),
            date: nil,
            details: nil,
            imageCount: nil,
            organized: nil,
            createdAt: nil,
            updatedAt: nil,
            studio: nil,
            performers: nil,
            cover: nil
        )
    }

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 0) {
                ForEach(Array(performers.enumerated()), id: \.element.id) { idx, performer in
                    // Avatar → performer, like every Feeds mode (the name filters). Only an image
                    // without performers leads to its gallery.
                    NavigationLink(destination: PerformerDetailView(performer: performer.toPerformer(), initialTab: .images)) {
                        performerAvatar(performer, offset: idx)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(performer.name)
                }
                if performers.isEmpty {
                    Group {
                        if let galleryDestination {
                            NavigationLink(
                                destination: ImagesView(gallery: galleryDestination, forceOneColumnFeed: true)
                            ) {
                                emptyPerformerAvatar
                            }
                            .buttonStyle(.plain)
                        } else {
                            emptyPerformerAvatar
                        }
                    }
                }
            }
            .padding(.trailing, performers.count > 1 ? CGFloat(performers.count - 1) * -10 : 0)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 8) {
                    nameLine
                    if let onEditPerformers, appearanceManager.isEditModeEnabled {
                        AddPerformerPlusButton(action: onEditPerformers)
                    }
                }

                if let studio = image.studio {
                    Text(studio.name)
                        .font(.caption2)
                        .foregroundColor(.white.opacity(0.85))
                        .lineLimit(1)
                        .shadow(color: .black.opacity(0.35), radius: 1, y: 1)
                }
            }

            Spacer(minLength: 8)

            if let date = image.date {
                Text(date)
                    .font(.caption2)
                    .foregroundColor(.white.opacity(0.85))
                    .shadow(color: .black.opacity(0.35), radius: 1, y: 1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(
                colors: [
                    Color.black.opacity(0.75),
                    Color.black.opacity(0.35),
                    Color.black.opacity(0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    @ViewBuilder
    private var nameLine: some View {
        if performers.isEmpty {
            Text(image.title ?? tr("unknown"))
                .font(.subheadline).fontWeight(.semibold)
                .foregroundColor(.white)
                .lineLimit(1)
                .shadow(color: .black.opacity(0.35), radius: 1, y: 1)
        } else if performers.count == 1 {
            performerName(performers[0])
        } else {
            HStack(spacing: 4) {
                ForEach(Array(performers.enumerated()), id: \.element.id) { idx, performer in
                    performerName(performer)
                    if idx < performers.count - 1 {
                        Text("&")
                            .font(.subheadline)
                            .foregroundColor(.white.opacity(0.75))
                    }
                }
            }
        }
    }

    /// Filters Feeds › Pics by the performer when the feed provides that, otherwise opens them.
    @ViewBuilder
    private func performerName(_ performer: GalleryPerformer) -> some View {
        let label = Text(performer.name)
            .font(.subheadline).fontWeight(.semibold)
            .foregroundColor(.white)
            .lineLimit(1)
            .shadow(color: .black.opacity(0.35), radius: 1, y: 1)
        if let onPerformerTap {
            Button { onPerformerTap(performer) } label: { label }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("action_filter_by_arg", performer.name))
        } else {
            NavigationLink(destination: PerformerDetailView(performer: performer.toPerformer(), initialTab: .images)) {
                label
            }
            .buttonStyle(.plain)
        }
    }

    private var emptyPerformerAvatar: some View {
        Circle()
            .fill(appearanceManager.tintColor.opacity(0.35))
            .frame(width: 36, height: 36)
            .overlay {
                Image(systemName: "person.fill")
                    .foregroundColor(.white)
                    .font(.system(size: 14))
            }
            .overlay(Circle().stroke(Color.white.opacity(0.9), lineWidth: 2))
    }

    @ViewBuilder
    private func performerAvatar(_ performer: GalleryPerformer, offset: Int) -> some View {
        Circle()
            .fill(appearanceManager.tintColor.opacity(0.35))
            .frame(width: 36, height: 36)
            .overlay {
                if let url = performer.thumbnailURL {
                    CustomAsyncImage(url: url) { loader in
                        if let img = loader.image {
                            img.resizable().scaledToFill()
                        } else {
                            Text(String(performer.name.prefix(1)).uppercased())
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(.white)
                        }
                    }
                } else {
                    Text(String(performer.name.prefix(1)).uppercased())
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(.white)
                }
            }
            .clipShape(Circle())
            .overlay(Circle().stroke(Color.white.opacity(0.9), lineWidth: 2))
            .offset(x: CGFloat(offset) * -10)
    }
}

/// Small square thumb under a grouped catalog image (1/row layout).
struct ImageGroupThumbView: View {
    let image: StashImage
    var size: CGFloat = 56
    var isSelected: Bool = false
    @ObservedObject private var appearanceManager = AppearanceManager.shared

    var body: some View {
        let borderWidth: CGFloat = isSelected ? 2 : 0
        let inner = size - borderWidth * 2

        ZStack {
            Color.studioHeaderGray
            if let url = image.thumbnailURL {
                CustomAsyncImage(url: url, priority: .companion) { loader in
                    if loader.isLoading {
                        InlineSpinner(scale: .compact)
                    } else if let loaded = loader.image {
                        loaded
                            .resizable()
                            .scaledToFill()
                    } else {
                        Image(systemName: "photo")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            } else {
                Image(systemName: "photo")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            if image.isVideo {
                Image(systemName: "play.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(4)
                    .background(Color.black.opacity(DesignTokens.Opacity.medium))
                    .clipShape(Circle())
            }
        }
        .frame(width: inner, height: inner)
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.small))
        .overlay {
            RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.small)
                .stroke(appearanceManager.tintColor, lineWidth: borderWidth)
        }
        .frame(width: size, height: size)
        .contentShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.small))
    }
}

struct ImageThumbnailCard: View {
    let image: StashImage
    var aspectRatio: CGFloat = 1
    /// When false (1/row Feeds layout), chrome lives in the header above the image.
    var showsOverlayChrome: Bool = true
    /// When true and the card is a video, start muted playback after 0.5s of idle settle.
    var allowsVideoAutoplay: Bool = false
    /// Publish this card's global frame for feed-level "most centered video" selection.
    var reportsFeedVideoFrame: Bool = false
    /// Show the whole media letterboxed instead of cropping it to the frame (a wide image in a
    /// set whose frame follows its tallest image).
    var fitsMedia: Bool = false
    /// The "Fit Images" setting: every card shows the whole image over the Background setting.
    @AppStorage(ImageBackdropMode.gridFitKey) private var fitsImages = false
    private var fits: Bool { fitsMedia || fitsImages }
    /// Inside a gallery the performer already stands in the gallery's own card: the image's
    /// title comes first there, the performer only for an untitled image.
    var prefersTitle: Bool = false
    @ObservedObject var appearanceManager = AppearanceManager.shared
    @StateObject private var previewPlayer = AetherPreviewPlayer()
    @State private var isPreviewing = false
    @State private var autoplayTask: Task<Void, Never>?

    private var cardLabel: String {
        let title = image.title.flatMap { $0.isEmpty ? nil : $0 }
        let performer = image.performers?.first?.name
        return (prefersTitle ? title ?? performer : performer ?? title) ?? tr("image")
    }

    /// 1/row Feeds/Images crops from the top; multi-column grids stay centered.
    private var mediaFillAlignment: Alignment {
        showsOverlayChrome ? .center : .top
    }

    /// Original media URL — Stash `paths.preview` is often a still/webp, and the engine plays
    /// the original clip container (mkv/webm included) directly.
    private var videoPlaybackURL: URL? {
        guard image.isVideo else { return nil }
        return image.imageURL
    }
    
    var body: some View {
        ZStack(alignment: .bottomLeading) {
            GeometryReader { geometry in
                ZStack {
                    if fits {
                        ImageBackdrop(
                            url: image.thumbnailURL,
                            fallback: fitsMedia ? .black : Color.gray.opacity(DesignTokens.Opacity.placeholder)
                        )
                    } else {
                        Color.gray.opacity(DesignTokens.Opacity.placeholder)
                    }

                    if let url = image.thumbnailURL {
                        CustomAsyncImage(url: url) { loader in
                            if loader.isLoading {
                                ProgressView()
                            } else if let uiImage = loader.image {
                                uiImage
                                    .resizable()
                                    .aspectRatio(contentMode: fits ? .fit : .fill)
                                    .frame(
                                        width: geometry.size.width,
                                        height: geometry.size.height,
                                        alignment: fits ? .center : mediaFillAlignment
                                    )
                                    .clipped()
                            } else {
                                Image(systemName: "photo")
                                    .foregroundColor(.secondary)
                            }
                        }
                    }

                    if isPreviewing {
                        AetherPreviewSurface(
                            player: previewPlayer,
                            fill: !fits,
                            alignment: fits ? .center : mediaFillAlignment
                        )
                            .frame(
                                width: geometry.size.width,
                                height: geometry.size.height,
                                alignment: mediaFillAlignment
                            )
                            .clipped()
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }

                    if image.isVideo && !isPreviewing {
                        Image(systemName: "play.fill")
                            .font(.title2)
                            .foregroundColor(.white)
                            .padding(12)
                            .background(Color.black.opacity(DesignTokens.Opacity.medium))
                            .clipShape(Circle())
                    }
                }
            }
            .aspectRatio(aspectRatio, contentMode: .fit)
            .id(aspectRatio)
            .background {
                if reportsFeedVideoFrame, image.isVideo {
                    GeometryReader { geo in
                        Color.clear.preference(
                            key: ImagesFeedVideoFrameKey.self,
                            value: [image.id: geo.frame(in: .global)]
                        )
                    }
                }
            }
            .onAppear { scheduleVideoAutoplayIfNeeded() }
            .onDisappear { stopVideoPreview(releasePlayer: true) }
            .onChange(of: allowsVideoAutoplay) { _, _ in
                scheduleVideoAutoplayIfNeeded()
            }
            .onChange(of: image.id) { _, _ in
                stopVideoPreview(releasePlayer: true)
                scheduleVideoAutoplayIfNeeded()
            }

            if showsOverlayChrome {
                // Top Overlay (Studio and Date) — fixed fonts like SceneCardView
                VStack {
                    HStack(alignment: .top) {
                        if let studio = image.studio {
                            Text(studio.name)
                                .font(.caption)
                                .fontWeight(.medium)
                                .foregroundColor(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .stashyGlass(shape: Capsule())
                        }

                        Spacer()

                        if let date = image.date {
                            Text(date)
                                .font(.caption)
                                .fontWeight(.medium)
                                .foregroundColor(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .stashyGlass(shape: Capsule())
                        }
                    }
                    .padding(8)

                    Spacer()
                }

                LinearGradient(
                    gradient: Gradient(colors: [.clear, .black.opacity(0.8)]),
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 100)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .bottom, spacing: 8) {
                        Text(cardLabel)
                            .font(.headline)
                            .fontWeight(.medium)
                            .lineLimit(2)
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        if let ext = image.fileExtension {
                            Text(ext)
                                .font(.caption)
                                .foregroundColor(.white.opacity(0.9))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .stashyGlass(shape: Capsule())
                        }
                    }
                }
                .padding(12)
            }
        }
        .background(Color.secondaryAppBackground)
        .modifier(ImageThumbnailCardChrome(enabled: showsOverlayChrome))
    }

    private func scheduleVideoAutoplayIfNeeded() {
        autoplayTask?.cancel()
        autoplayTask = nil

        guard allowsVideoAutoplay, image.isVideo, videoPlaybackURL != nil else {
            stopVideoPreview(releasePlayer: true)
            return
        }

        autoplayTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled, allowsVideoAutoplay else { return }
            startVideoPreview()
        }
    }

    private func startVideoPreview() {
        guard let url = videoPlaybackURL else { return }
        // The preview player loops on its own (`loopsAtEnd`).
        previewPlayer.start(url: url)
        withAnimation(.easeIn(duration: 0.2)) {
            isPreviewing = true
        }
    }

    private func stopVideoPreview(releasePlayer: Bool) {
        autoplayTask?.cancel()
        autoplayTask = nil
        // No animation — scroll-driven stops must not animate layout.
        isPreviewing = false
        previewPlayer.stop(release: releasePlayer)
    }
}

private struct ImageThumbnailCardChrome: ViewModifier {
    let enabled: Bool
    func body(content: Content) -> some View {
        if enabled {
            content
                .clipShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.card))
                .contentShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.card))
                .cardShadow()
        } else {
            content
                .contentShape(Rectangle())
        }
    }
}

/// Feeds → Pics: only suppress the system title (no swipe-enabler on the embedded root —
/// that raced with pushed FullScreenImageView and killed back/swipe).
private struct FeedsEmbeddedNavigationChrome: ViewModifier {
    let enabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content
                .navigationTitle("")
                .navigationBarTitleDisplayMode(.inline)
                .navigationBarBackButtonHidden(true)
                .toolbar(.hidden, for: .navigationBar)
        } else {
            content
        }
    }
}

/// Download / sync options for the opened gallery (moved off the FAB button when the
/// chrome slots became data instead of views).
private struct GalleryDownloadOptionsAlert: ViewModifier {
    let gallery: Gallery?
    @Binding var isPresented: Bool
    @ObservedObject private var downloadManager = DownloadManager.shared

    func body(content: Content) -> some View {
        let stored = gallery.flatMap { downloadManager.downloadedGallery(id: $0.id) }
        let batch = DownloadManager.galleryNewestBatchSize
        return content.alert(tr("gallery"), isPresented: $isPresented) {
            if let gallery {
                if let stored {
                    if ServerAccess.current.canDownload {
                        Button(tr("action_sync_newest")) {
                            downloadManager.syncGallery(id: gallery.id)
                        }
                    }
                    if ServerAccess.current.canDownload, DownloadManager.showsSyncNewestBatch(count: gallery.imageCount ?? stored.serverImageCount, batch: batch) {
                        Button(tr("action_sync_newest_arg", batch)) {
                            downloadManager.syncGallery(id: gallery.id, limit: batch)
                        }
                    }
                    Button(tr("action_remove_download"), role: .destructive) {
                        downloadManager.deleteGalleryDownload(id: gallery.id)
                    }
                } else {
                    DownloadBatchOptions.buttons(count: gallery.imageCount, batch: batch, singular: "image", plural: "images") { limit in
                        downloadManager.downloadGallery(gallery, limit: limit)
                    }
                }
            }
            Button(tr("action_cancel"), role: .cancel) {}
        } message: {
            if let stored, let total = stored.serverImageCount {
                Text(tr("arg_of_arg_downloaded", stored.images.count, total))
            } else if let count = gallery?.imageCount {
                Text(tr("arg_images_in_this_gallery", count))
            }
        }
    }
}

/// Only attach the shared detail chrome when a gallery is actually opened; the Images
/// catalog root keeps its `stashyCatalogChrome` title and search chip.
private struct OpenedGalleryDetailChrome<Chrome: View>: ViewModifier {
    let isOpenedGallery: Bool
    let config: StashyDetailChromeConfig
    @ViewBuilder var chrome: () -> Chrome

    @ViewBuilder
    func body(content: Content) -> some View {
        if isOpenedGallery {
            content.stashyDetailChrome(config) { chrome() }
        } else {
            content
        }
    }
}

// MARK: - Edit Gallery Sheet

struct EditGallerySheet: View {
    let gallery: Gallery
    @ObservedObject var viewModel: StashDBViewModel
    var onDeleted: (() -> Void)? = nil
    var onComplete: (Gallery) -> Void

    @Environment(\.stashyDismiss) private var dismiss
    @ObservedObject private var appearanceManager = AppearanceManager.shared

    @State private var title: String = ""
    @State private var date: String = ""
    @State private var details: String = ""
    @State private var isSaving = false
    @State private var isDeleting = false
    @State private var showingDeleteConfirmation = false
    /// Settings › Design › Editing › Show Delete Button.
    @DeleteActionsShown private var showsDeleteActions
    /// Studio, performers, tags and scenes are written as soon as they are picked, like a scene's.
    @State private var linked: Gallery?
    @State private var activePicker: LinkPicker?
    /// The gallery's scenes; nil until loaded (the row waits, saving would drop unseen ones).
    @State private var scenes: [Scene]?
    @State private var scenesUnavailable = false

    private enum LinkPicker: String, Identifiable {
        case studio, performers, tags, scenes
        var id: String { rawValue }
    }

    /// The gallery with the links picked in this sheet.
    private var current: Gallery { linked ?? gallery }

    var body: some View {
        NavigationView {
            Form {
                Section(tr("identity")) {
                    TextField(tr("title"), text: $title)
                    StashDateField(placeholder: tr("date_yyyy_mm_dd"), text: $date)
                }
                .listRowBackground(Color.secondaryAppBackground)

                Section(tr("details")) {
                    TextEditor(text: $details)
                        .frame(minHeight: 120)
                }
                .listRowBackground(Color.secondaryAppBackground)

                Section(tr("studio")) {
                    linkRow("building.2", current.studio?.name, picker: .studio)
                }
                .listRowBackground(Color.secondaryAppBackground)

                Section(tr("performers")) {
                    linkRow("person.2", joined((current.performers ?? []).map(\.name)), picker: .performers)
                }
                .listRowBackground(Color.secondaryAppBackground)

                // Unknown tags (a stub gallery) are not offered: saving would drop the ones not seen.
                if let tags = current.tags {
                    Section(tr("tags")) {
                        linkRow("tag", joined(tags.compactMap(\.name)), picker: .tags)
                    }
                    .listRowBackground(Color.secondaryAppBackground)
                }

                if !scenesUnavailable {
                    Section(tr("scenes")) {
                        if let scenes {
                            linkRow("film", joined(scenes.map { $0.displayTitle ?? tr("untitled") }), picker: .scenes)
                        } else {
                            HStack { Spacer(); ProgressView(); Spacer() }
                        }
                    }
                    .listRowBackground(Color.secondaryAppBackground)
                }

                if showsDeleteActions {
                    Section {
                        Button(role: .destructive) {
                            showingDeleteConfirmation = true
                        } label: {
                            HStack {
                                Spacer()
                                if isDeleting {
                                    InlineSpinner(tint: .red)
                                } else {
                                    Label(tr("action_delete_gallery"), systemImage: "trash")
                                        .foregroundStyle(.red)
                                }
                                Spacer()
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .disabled(isSaving || isDeleting)
                    }
                    .listRowBackground(Color.secondaryAppBackground)
                }
            }
            .applyAppBackground()
            .scrollContentBackground(.hidden)
            .stashyModalSheetChrome(tr("action_edit_gallery"), onBack: { dismiss() }) {
                StashyChromeTrailingTextButton(
                    title: tr("action_save"),
                    enabled: !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && StashDateInput.isAcceptable(date),
                    isBusy: isSaving
                ) { save() }
            }
            .onAppear {
                title = gallery.title
                date = gallery.date ?? ""
                details = gallery.details ?? ""
            }
            .task(id: gallery.id) {
                guard scenes == nil else { return }
                do {
                    scenes = try await SceneRepository().fetchGalleryScenes(galleryId: gallery.id, perPage: -1)
                } catch {
                    scenesUnavailable = true
                }
            }
            .sheet(item: $activePicker) { picker in
                switch picker {
                case .studio:
                    AddStudioToSceneSheet(
                        sceneId: gallery.id,
                        currentStudio: current.studio?.toSceneStudio(),
                        viewModel: viewModel,
                        saveStudioId: { id, done in
                            viewModel.updateGalleryStudio(galleryId: gallery.id, studioId: id, completion: done)
                        }
                    ) { picked in
                        applyLink { $0.studio = picked.map { GalleryStudio(id: $0.id, name: $0.name, image_path: $0.imagePath, updated_at: $0.updatedAt) } }
                    }
                case .performers:
                    AddPerformerToSceneSheet(
                        sceneId: gallery.id,
                        currentPerformers: (current.performers ?? []).map { $0.toScenePerformer() },
                        viewModel: viewModel,
                        savePerformerIds: { ids, done in
                            viewModel.updateGalleryPerformers(galleryId: gallery.id, performerIds: ids, completion: done)
                        }
                    ) { picked in
                        applyLink { $0.performers = picked.map { $0.toGalleryPerformer() } }
                    }
                case .tags:
                    AddTagToSceneSheet(
                        sceneId: gallery.id,
                        currentTags: (current.tags ?? []).map { Tag(id: $0.id, name: $0.name ?? "") },
                        viewModel: viewModel,
                        saveTagIds: { ids, done in
                            viewModel.updateGalleryTags(galleryId: gallery.id, tagIds: ids, completion: done)
                        },
                        countContext: .galleries
                    ) { picked in
                        applyLink { $0.tags = picked.map { Tag.TagRef(id: $0.id, name: $0.name) } }
                    }
                case .scenes:
                    AddSceneToGallerySheet(
                        galleryId: gallery.id,
                        currentScenes: scenes ?? [],
                        viewModel: viewModel
                    ) { picked in
                        scenes = picked
                    }
                }
            }
            .alert(tr("action_delete_gallery"), isPresented: $showingDeleteConfirmation) {
                Button(tr("action_cancel"), role: .cancel) { }
                Button(tr("action_delete"), role: .destructive) { performDelete() }
            } message: {
                Text(tr("hint_delete_arg_this_cannot_be", gallery.title))
            }
        }
    }

    private func performDelete() {
        isDeleting = true
        viewModel.deleteGallery(galleryId: gallery.id) { result in
            DispatchQueue.main.async {
                isDeleting = false
                switch result {
                case .success:
                    ToastManager.shared.show(tr("gallery_deleted"), icon: "trash", style: .success)
                    dismiss()
                    // Pop the detail only once the sheet is gone — both in one runloop
                    // leaves the navigation stack inconsistent.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { onDeleted?() }
                case .failure(let error):
                    ToastManager.shared.show(error.localizedDescription, icon: "exclamationmark.triangle", style: .error)
                }
            }
        }
    }

    private func optionalTrimmed(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func joined(_ names: [String]) -> String? {
        names.isEmpty ? nil : names.joined(separator: ", ")
    }

    /// One row per link: what is assigned (or "None"), a tap opens its picker.
    private func linkRow(_ systemImage: String, _ value: String?, picker: LinkPicker) -> some View {
        Button {
            activePicker = picker
        } label: {
            HStack {
                Image(systemName: systemImage)
                    .foregroundColor(appearanceManager.tintColor)
                Text(value ?? tr("none"))
                    .foregroundColor(.primary)
                    .multilineTextAlignment(.leading)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// The pick is on the server already: the page behind shows it at once.
    private func applyLink(_ change: (inout Gallery) -> Void) {
        var updated = current
        change(&updated)
        linked = updated
        onComplete(updated)
    }

    private func save() {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return }

        isSaving = true
        viewModel.updateGalleryDetails(
            galleryId: gallery.id,
            title: trimmedTitle,
            date: optionalTrimmed(date),
            details: optionalTrimmed(details)
        ) { success in
            DispatchQueue.main.async {
                isSaving = false
                if success {
                    var updated = current
                    updated.title = trimmedTitle
                    updated.date = optionalTrimmed(date)
                    updated.details = optionalTrimmed(details)
                    onComplete(updated)
                    ToastManager.shared.show(tr("gallery_updated"), icon: "checkmark.circle", style: .success)
                    dismiss()
                } else {
                    ToastManager.shared.show(tr("error_update_gallery"), icon: "exclamationmark.triangle", style: .error)
                }
            }
        }
    }
}
// MARK: - Scenes of a Gallery

/// Picks the scenes of a gallery (`GalleryUpdateInput.scene_ids`), the reverse of a scene's
/// "Edit Galleries". Searches the server (title, path, studio code) instead of loading every
/// scene; without a search it offers the recently added ones.
struct AddSceneToGallerySheet: View {
    let galleryId: String
    let currentScenes: [Scene]
    @ObservedObject var viewModel: StashDBViewModel
    var onComplete: ([Scene]) -> Void

    @Environment(\.stashyDismiss) private var dismiss
    @ObservedObject private var appearanceManager = AppearanceManager.shared
    @State private var selected: [Scene] = []
    @State private var results: [Scene] = []
    @State private var searchText = ""
    @State private var isLoading = false
    @State private var isSaving = false

    private static let resultLimit = 30

    private var trimmedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var selectedIds: Set<String> { Set(selected.map(\.id)) }

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text(tr("search_scenes"))) {
                    TextField(tr("placeholder_search"), text: $searchText)
                        .autocorrectionDisabled()
                }
                .listRowBackground(Color.secondaryAppBackground)

                if !selected.isEmpty {
                    Section(header: Text(tr("selected"))) {
                        ForEach(selected) { scene in
                            sceneRow(scene)
                        }
                    }
                    .listRowBackground(Color.secondaryAppBackground)
                }

                Section(header: Text(trimmedQuery.isEmpty ? tr("recently_added") : tr("scenes"))) {
                    let shown = results.filter { !selectedIds.contains($0.id) }
                    if isLoading && results.isEmpty {
                        HStack { Spacer(); ProgressView(); Spacer() }
                    } else if shown.isEmpty {
                        Text(tr("empty_matching_scenes"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(shown) { scene in
                            sceneRow(scene)
                        }
                        if results.count >= Self.resultLimit {
                            Text(tr(trimmedQuery.isEmpty ? "type_to_search_menu" : "type_more_to_refine_menu"))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }
                .listRowBackground(Color.secondaryAppBackground)
            }
            .applyAppBackground()
            .scrollContentBackground(.hidden)
            .stashyModalSheetChrome(tr("action_edit_scenes"), onBack: { dismiss() }) {
                StashyChromeTrailingTextButton(title: tr("action_save"), enabled: !isSaving, isBusy: isSaving) { save() }
            }
            .onAppear {
                if selected.isEmpty { selected = currentScenes }
            }
            .task(id: trimmedQuery) {
                let query = trimmedQuery
                if !query.isEmpty {
                    // Debounce: one request per pause in typing.
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    guard !Task.isCancelled else { return }
                }
                isLoading = true
                let fetched = query.isEmpty
                    ? await recentlyAddedScenes()
                    : await viewModel.searchScenesAsync(query: query, limit: Self.resultLimit)
                guard !Task.isCancelled else { return }
                results = fetched
                isLoading = false
            }
        }
    }

    private func sceneRow(_ scene: Scene) -> some View {
        let isSelected = selectedIds.contains(scene.id)
        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 6)
                    .fill(appearanceManager.tintColor.opacity(0.12))
                CustomAsyncImage(url: scene.thumbnailURL) { loader in
                    if let image = loader.image {
                        image.resizable().aspectRatio(contentMode: .fill)
                    } else {
                        Image(systemName: "film")
                            .font(.system(size: 16))
                            .foregroundColor(appearanceManager.tintColor.opacity(0.5))
                    }
                }
            }
            .frame(width: 80, height: 45)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                Text(scene.displayTitle ?? tr("untitled"))
                    .font(.body)
                    .foregroundColor(.primary)
                    .lineLimit(2)
                let subtitle = [scene.studio?.name, scene.date].compactMap { value -> String? in
                    guard let value, !value.isEmpty else { return nil }
                    return value
                }.joined(separator: " · ")
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .foregroundColor(isSelected ? appearanceManager.tintColor : .secondary)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if isSelected {
                selected.removeAll { $0.id == scene.id }
            } else {
                selected.append(scene)
            }
        }
    }

    private func recentlyAddedScenes() async -> [Scene] {
        let variables: [String: Any] = [
            "filter": ["page": 1, "per_page": Self.resultLimit, "sort": "created_at", "direction": "DESC"]
        ]
        do {
            let response: AltScenesResponse = try await GraphQLClient.shared.execute(
                query: GraphQLQueries.queryWithFragments("findScenes"),
                variables: variables
            )
            return response.data?.findScenes?.scenes ?? []
        } catch {
            return []
        }
    }

    private func save() {
        isSaving = true
        let picked = selected
        viewModel.updateGalleryScenes(
            galleryId: galleryId,
            sceneIds: picked.map(\.id),
            previousSceneIds: currentScenes.map(\.id)
        ) { success in
            DispatchQueue.main.async {
                isSaving = false
                if success {
                    onComplete(picked)
                    dismiss()
                } else {
                    ToastManager.shared.show(tr("error_update_scenes"), icon: "exclamationmark.triangle", style: .error)
                }
            }
        }
    }
}
#endif
