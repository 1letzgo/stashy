//
//  PerformerDetailView.swift
//  stashy
//
//  Created by Daniel Goletz on 29.09.25.
//

#if !os(tvOS)
import SwiftUI


struct PerformerDetailView: View {
    /// The fold of an open iPhone Duo, when it runs top to bottom through this view.
    @State private var detailFold: FoldRegion?
    @State var performer: Performer
    @ObservedObject var appearanceManager = AppearanceManager.shared
    @ObservedObject var configManager = ServerConfigManager.shared
    @ObservedObject var tabManager = TabManager.shared
    @StateObject private var viewModel = StashDBViewModel()
    @EnvironmentObject var coordinator: NavigationCoordinator
    @Environment(\.stashyDismiss) private var dismiss
    @State private var isHeaderExpanded = false
    /// Header portrait opened full screen.
    @State private var heroFullscreen: HeroImageFullscreenItem?
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var fullPerformer: Performer?
    /// All links of the performer (`urls`, older servers: `url`), listed in the expanded header.
    @State private var profileLinks: [String] = []
    /// The performer's own tags (`findPerformerTags`), shown in a card under the header.
    @State private var performerTags: [Tag] = []
    @State private var isTagsExpanded = false
    @State private var tagsTotalHeight: CGFloat = 0
    @State private var performerLiveFilterSheetPresented = false
    @State private var showingSceneDownloadOptions = false
    @State private var performerSceneFilterActive = false
    @State private var isFavorite: Bool = false
    @State private var isUpdatingFavorite: Bool = false
    /// Verhindert mehrfaches `loadData()` bei wiederholtem SwiftUI-`onAppear` (leere Performer → identische Refetch-Schleife).
    @State private var hasRunPerformerDetailInitialLoad = false
    @State private var hotOrNotBattleLine: String?
    @State private var showingEditPerformerSheet = false
    @State private var showingAutoTagConfirmation = false
    @State private var isStartingAutoTag = false
    @State private var autoTagError: String?
    /// UIKit pop when `dismiss()` is a no-op under custom chrome (Feeds → Clips/Pics).
    @State private var navigationBackTrigger: UUID?
    @StateObject private var linkedStudios: DetailLinkedStudiosFilterModel
    @StateObject private var linkedTags: DetailLinkedTagsFilterModel
    @StateObject private var linkedGalleries: DetailLinkedGalleriesFilterModel
    /// Scenes tab filter / sort, kept here so it survives the tab remounting `ScenesView`.
    @StateObject private var scenesFilterMemory = ScenesListFilterMemory()
    @StateObject private var linkedImages: DetailLinkedImagesFilterModel
    /// "Appears with" filter / sort — own scope, not shared with the other tabs or the catalog.
    @StateObject private var linkedCoPerformers: DetailLinkedPerformersFilterModel
    /// Images 1/row autoplay: parent ScrollView drag/decelerate.
    @State private var imagesFeedScrolling = false
    /// "Appears with": co-performers sorted by shared scenes; `nil` until loaded (session cache in `CoPerformerCache`).
    @State private var coPerformers: [CoPerformer]?
    @State private var isLoadingCoPerformers = false
    @State private var coPerformersError: String?
    /// Filter + sort key `coPerformers` was loaded for; a different key means reload.
    @State private var coPerformersLoadedKey: String?
    /// Latest load request; older in-flight loads drop their result.
    @State private var coPerformersLoadToken = UUID()

    private var showsFeedsNavButton: Bool {
        tabManager.tabs.first(where: { $0.id == .reels })?.isVisible ?? true
    }
    
    enum DetailTab: String, CaseIterable {
        case scenes = "Scenes"
        case galleries = "Galleries"
        case studios = "Studios"
        case tags = "Tags"
        case groups = "Groups"
        case images = "Images"
        case appearsWith = "Appears with"

        /// The name on screen; the raw value is data.
        var title: String {
            switch self {
            case .scenes: return tr("scenes")
            case .galleries: return tr("galleries")
            case .studios: return tr("studios")
            case .tags: return tr("tags")
            case .groups: return tr("groups")
            case .images: return tr("images")
            case .appearsWith: return tr("appears_with")
            }
        }

        var icon: String {
            switch self {
            case .scenes: return "film"
            case .galleries: return "photo.stack"
            case .studios: return "building.2"
            case .tags: return "tag"
            case .groups: return "rectangle.stack.fill"
            case .images: return "photo"
            case .appearsWith: return "person.2"
            }
        }
    }
    @State private var selectedDetailTab: DetailTab = .scenes
    /// When set (e.g. Feeds Pics/Clips → `.images`), keep that tab and skip scenes/galleries auto-switch.
    private let preferredInitialTab: DetailTab?


    init(performer: Performer, initialTab: DetailTab? = nil) {
        _performer = State(initialValue: performer)
        self.preferredInitialTab = initialTab
        let sc = performer.sceneCount
        // Do not open the Scenes stack when we have no scene signal; galleries (or other tabs after load) avoid an empty default.
        let resolvedTab: DetailTab = initialTab ?? (sc > 0 ? .scenes : .galleries)
        _selectedDetailTab = State(initialValue: resolvedTab)
        _linkedStudios = StateObject(wrappedValue: DetailLinkedStudiosFilterModel(scope: .performer(performer.id)))
        _linkedTags = StateObject(wrappedValue: DetailLinkedTagsFilterModel(scope: .performer(performer.id)))
        _linkedGalleries = StateObject(wrappedValue: DetailLinkedGalleriesFilterModel(scope: .performer(performer.id)))
        _linkedImages = StateObject(wrappedValue: DetailLinkedImagesFilterModel(scope: .performer(performer.id)))
        _linkedCoPerformers = StateObject(wrappedValue: DetailLinkedPerformersFilterModel(scope: .coPerformers(performer.id), initialSort: .nameAsc))
    }

    @State private var galleryGridWidth: CGFloat = 0

    private var galleryColumns: [GridItem] {
        DesignTokens.Grid.adaptiveColumns(
            width: galleryGridWidth,
            ideal: DesignTokens.Grid.idealPosterCardWidth,
            minimum: 2,
            maximum: 8
        )
    }

    private var displayPerformer: Performer {
        fullPerformer ?? performer
    }
    
    private var effectiveScenes: Int {
        // A filter / search narrowing the list (even to 0) must not hide the Scenes tab — the
        // user could no longer reach its filter sheet to undo it — nor "Appears with".
        if viewModel.performerDetailScenesInitialFetchCompleted && !viewModel.isPerformerDetailSceneListConstrained {
            return viewModel.totalPerformerScenes
        }
        return max(viewModel.totalPerformerScenes, displayPerformer.sceneCount)
    }
    
    private var effectiveGalleries: Int {
        max(viewModel.totalPerformerGalleries, displayPerformer.galleryCount ?? 0)
    }
    
    /// Like galleries: Stash's own count on the performer also opens the tab, so images linked
    /// later (Clips / Pics) show even when the list fetch reported none.
    private var effectiveImages: Int {
        max(viewModel.totalDetailImages, displayPerformer.imageCount ?? 0)
    }

    private var availableTabs: [DetailTab] {
        var tabs: [DetailTab] = []
        if effectiveScenes > 0 { tabs.append(.scenes) }
        if effectiveGalleries > 0 { tabs.append(.galleries) }
        if effectiveImages > 0 { tabs.append(.images) }
        // A section stays while its own filter hides everything, or the filter could not be undone.
        if viewModel.totalDetailStudios > 0 || linkedStudios.catalogFilterSortFABActive { tabs.append(.studios) }
        if viewModel.totalDetailTags > 0 || linkedTags.catalogFilterSortFABActive { tabs.append(.tags) }
        if viewModel.totalDetailGroups > 0 { tabs.append(.groups) }
        if effectiveScenes > 0 || effectiveGalleries > 0 || effectiveImages > 0 { tabs.append(.appearsWith) }
        return tabs
    }

    private var performerDetailCatalogFloatingChromeForFooter: CatalogFloatingChromeState {
        let primaryEmpty: Bool = {
            switch selectedDetailTab {
            case .scenes: return viewModel.performerScenes.isEmpty
            case .galleries: return viewModel.performerGalleries.isEmpty
            case .studios: return viewModel.detailStudios.isEmpty
            case .tags: return viewModel.detailTags.isEmpty
            case .groups: return viewModel.detailGroups.isEmpty
            case .images: return viewModel.detailImages.isEmpty
            case .appearsWith: return coPerformers?.isEmpty ?? true
            }
        }()
        return CatalogFloatingChromeState(
            hasActiveServerConfig: configManager.activeConfig != nil,
            primaryListIsEmpty: primaryEmpty,
            errorMessage: viewModel.errorMessage,
            imageFindListError: viewModel.imageFindListError
        )
    }

    private var shouldAutoSwitchToPerformerGalleriesForEmptyScenes: Bool {
        viewModel.totalPerformerScenes == 0
            && !viewModel.isLoadingPerformerScenes
            && viewModel.totalPerformerGalleries > 0
            && effectiveScenes == 0
            && !viewModel.isPerformerDetailSceneListConstrained
    }

    @ViewBuilder
    private var performerScenesStack: some View {
        ScenesView(
            hideTitle: true,
            scope: .performer(performerId: performer.id),
            sharedViewModel: viewModel,
            externalLiveFilterSheetBinding: $performerLiveFilterSheetPresented,
            externalLiveFilterActiveBinding: $performerSceneFilterActive,
            showsFloatingFilterButton: false,
            // Open iPhone Duo: the header has its own column left of the fold.
            scrollHeader: detailFold == nil
                ? AnyView(
                    headerView(displayPerformer: displayPerformer, battleLine: hotOrNotBattleLine)
                        .padding(.horizontal, 16)
                )
                : AnyView(EmptyView()),
            filterMemory: scenesFilterMemory
        )
        .environment(\.detailBreadcrumb, detailCrumb)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private var nonScenesScrollContent: some View {
        ScrollView {
            VStack(spacing: 12) {
                if detailFold == nil {
                    headerView(displayPerformer: displayPerformer, battleLine: hotOrNotBattleLine)
                }

                if selectedDetailTab == .galleries {
                    if !viewModel.performerGalleries.isEmpty {
                        galleryGrid
                    } else if viewModel.isLoadingPerformerGalleries {
                        VStack {
                            InlineSpinner()
                            Text(tr("loading_galleries")).font(.caption).foregroundColor(.secondary)
                        }.padding(.top, 40)
                    } else {
                        InlineEmptyStateView(icon: "photo.on.rectangle", title: tr("empty_galleries_found"))
                    }
                } else if selectedDetailTab == .studios {
                    studioGrid
                } else if selectedDetailTab == .tags {
                    tagGrid
                } else if selectedDetailTab == .groups {
                    groupGrid
                } else if selectedDetailTab == .images {
                    imageGrid
                } else if selectedDetailTab == .appearsWith {
                    appearsWithContent
                } else if selectedDetailTab == .scenes {
                    InlineEmptyStateView(icon: "film", title: tr("empty_scenes_found"))
                }
            }
            .padding(16)
        }
        .onScrollPhaseChange { _, newPhase in
            // Only track while Images is visible — avoids extra work on other tabs.
            guard selectedDetailTab == .images else {
                if imagesFeedScrolling { imagesFeedScrolling = false }
                return
            }
            imagesFeedScrolling = newPhase != .idle
        }
        .modifier(OptionalRefreshable(action: appearsWithRefreshAction))
        .onChange(of: selectedDetailTab, initial: true) { _, tab in
            // Unstructured on purpose: switching tabs mid-load must not cancel the fetch.
            guard tab == .appearsWith else { return }
            Task { await loadCoPerformers(force: false) }
        }
    }

    var body: some View {
        performerDetailWithCoPerformersSheets
    }

    private var performerDetailWithCoPerformersSheets: some View {
        performerDetailWithLinkedGalleriesAndImagesSheets
            .sheet(isPresented: $linkedCoPerformers.showFilterSortSheet) {
                performerDetailCoPerformersFilterSheet
            }
            .onChange(of: linkedCoPerformers.catalogPresetRowSelection) { _, newId in
                linkedCoPerformers.handlePresetSelection(newId, viewModel: viewModel)
            }
            .onChange(of: linkedCoPerformers.refetchGeneration) { _, _ in
                // Unstructured on purpose: closing the sheet must not cancel the fetch.
                Task { await loadCoPerformers(force: false) }
            }
            .alert(tr("action_save_as_new"), isPresented: $linkedCoPerformers.showSaveAsCatalogPresetAlert) {
                TextField(tr("name"), text: $linkedCoPerformers.catalogPresetNameInput)
                Button(tr("action_save")) { linkedCoPerformers.savePresetAs(name: linkedCoPerformers.catalogPresetNameInput, viewModel: viewModel) }
                Button(tr("action_cancel"), role: .cancel) {}
            } message: {
                Text(tr("hint_save_current_sort_filter_and"))
            }
            .alert(tr("action_rename"), isPresented: $linkedCoPerformers.showRenameCatalogPresetAlert) {
                TextField(tr("name"), text: $linkedCoPerformers.renameCatalogPresetInput)
                Button(tr("action_save")) { linkedCoPerformers.renamePreset(to: linkedCoPerformers.renameCatalogPresetInput, viewModel: viewModel) }
                Button(tr("action_cancel"), role: .cancel) {}
            } message: {
                Text(tr("hint_rename_this_preset_or_saved"))
            }
            .alert(tr("confirm_delete_filter"), isPresented: $linkedCoPerformers.showDeleteCatalogPresetAlert) {
                Button(tr("action_delete"), role: .destructive) { linkedCoPerformers.deletePreset(viewModel: viewModel) }
                Button(tr("action_cancel"), role: .cancel) {}
            } message: {
                Text(linkedCoPerformers.deletePresetConfirmationText(viewModel: viewModel))
            }
    }

    private var performerDetailWithLinkedStudiosSheets: some View {
        performerDetailCoreChrome
            .sheet(isPresented: $linkedStudios.showFilterSortSheet) {
                performerDetailStudiosFilterSheet
            }
            .onChange(of: linkedStudios.catalogPresetRowSelection) { _, newId in
                linkedStudios.handlePresetSelection(newId, viewModel: viewModel)
            }
            .alert(tr("action_save_as_new"), isPresented: $linkedStudios.showSaveAsCatalogPresetAlert) {
                TextField(tr("name"), text: $linkedStudios.catalogPresetNameInput)
                Button(tr("action_save")) { linkedStudios.savePresetAs(name: linkedStudios.catalogPresetNameInput, viewModel: viewModel) }
                Button(tr("action_cancel"), role: .cancel) {}
            } message: {
                Text(tr("hint_save_current_sort_filter_and"))
            }
            .alert(tr("action_rename"), isPresented: $linkedStudios.showRenameCatalogPresetAlert) {
                TextField(tr("name"), text: $linkedStudios.renameCatalogPresetInput)
                Button(tr("action_save")) { linkedStudios.renamePreset(to: linkedStudios.renameCatalogPresetInput, viewModel: viewModel) }
                Button(tr("action_cancel"), role: .cancel) {}
            } message: {
                Text(tr("hint_rename_this_preset_or_saved"))
            }
            .alert(tr("confirm_delete_filter"), isPresented: $linkedStudios.showDeleteCatalogPresetAlert) {
                Button(tr("action_delete"), role: .destructive) { linkedStudios.deletePreset(viewModel: viewModel) }
                Button(tr("action_cancel"), role: .cancel) {}
            } message: {
                Text(linkedStudios.deletePresetConfirmationText(viewModel: viewModel))
            }
    }

    private var performerDetailWithLinkedTagsSheets: some View {
        performerDetailWithLinkedStudiosSheets
            .sheet(isPresented: $linkedTags.showFilterSortSheet) {
                performerDetailTagsFilterSheet
            }
            .onChange(of: linkedTags.catalogPresetRowSelection) { _, newId in
                linkedTags.handlePresetSelection(newId, viewModel: viewModel)
            }
            .alert(tr("action_save_as_new"), isPresented: $linkedTags.showSaveAsCatalogPresetAlert) {
                TextField(tr("name"), text: $linkedTags.catalogPresetNameInput)
                Button(tr("action_save")) { linkedTags.savePresetAs(name: linkedTags.catalogPresetNameInput, viewModel: viewModel) }
                Button(tr("action_cancel"), role: .cancel) {}
            } message: {
                Text(tr("hint_save_current_sort_filter_and"))
            }
            .alert(tr("action_rename"), isPresented: $linkedTags.showRenameCatalogPresetAlert) {
                TextField(tr("name"), text: $linkedTags.renameCatalogPresetInput)
                Button(tr("action_save")) { linkedTags.renamePreset(to: linkedTags.renameCatalogPresetInput, viewModel: viewModel) }
                Button(tr("action_cancel"), role: .cancel) {}
            } message: {
                Text(tr("hint_rename_this_preset_or_saved"))
            }
            .alert(tr("confirm_delete_filter"), isPresented: $linkedTags.showDeleteCatalogPresetAlert) {
                Button(tr("action_delete"), role: .destructive) { linkedTags.deletePreset(viewModel: viewModel) }
                Button(tr("action_cancel"), role: .cancel) {}
            } message: {
                Text(linkedTags.deletePresetConfirmationText(viewModel: viewModel))
            }
    }

    private var performerDetailWithLinkedGalleriesAndImagesSheets: some View {
        performerDetailWithLinkedTagsSheets
            .sheet(isPresented: $linkedGalleries.showFilterSortSheet) {
                performerDetailGalleriesFilterSheet
            }
            .onChange(of: linkedGalleries.catalogPresetRowSelection) { _, newId in
                linkedGalleries.handlePresetSelection(newId, viewModel: viewModel)
            }
            .alert(tr("action_save_as_new"), isPresented: $linkedGalleries.showSaveAsCatalogPresetAlert) {
                TextField(tr("name"), text: $linkedGalleries.catalogPresetNameInput)
                Button(tr("action_save")) { linkedGalleries.savePresetAs(name: linkedGalleries.catalogPresetNameInput, viewModel: viewModel) }
                Button(tr("action_cancel"), role: .cancel) {}
            } message: {
                Text(tr("hint_save_current_sort_filter_and"))
            }
            .alert(tr("action_rename"), isPresented: $linkedGalleries.showRenameCatalogPresetAlert) {
                TextField(tr("name"), text: $linkedGalleries.renameCatalogPresetInput)
                Button(tr("action_save")) { linkedGalleries.renamePreset(to: linkedGalleries.renameCatalogPresetInput, viewModel: viewModel) }
                Button(tr("action_cancel"), role: .cancel) {}
            } message: {
                Text(tr("hint_rename_this_preset_or_saved"))
            }
            .alert(tr("confirm_delete_filter"), isPresented: $linkedGalleries.showDeleteCatalogPresetAlert) {
                Button(tr("action_delete"), role: .destructive) { linkedGalleries.deletePreset(viewModel: viewModel) }
                Button(tr("action_cancel"), role: .cancel) {}
            } message: {
                Text(linkedGalleries.deletePresetConfirmationText(viewModel: viewModel))
            }
            .sheet(isPresented: $linkedImages.showFilterSortSheet) {
                performerDetailImagesFilterSheet
            }
            .onChange(of: linkedImages.catalogPresetRowSelection) { _, newId in
                linkedImages.handlePresetSelection(newId, viewModel: viewModel)
            }
            .alert(tr("action_save_as_new"), isPresented: $linkedImages.showSaveAsCatalogPresetAlert) {
                TextField(tr("name"), text: $linkedImages.catalogPresetNameInput)
                Button(tr("action_save")) { linkedImages.savePresetAs(name: linkedImages.catalogPresetNameInput, viewModel: viewModel) }
                Button(tr("action_cancel"), role: .cancel) {}
            } message: {
                Text(tr("hint_save_current_sort_filter_and"))
            }
            .alert(tr("action_rename"), isPresented: $linkedImages.showRenameCatalogPresetAlert) {
                TextField(tr("name"), text: $linkedImages.renameCatalogPresetInput)
                Button(tr("action_save")) { linkedImages.renamePreset(to: linkedImages.renameCatalogPresetInput, viewModel: viewModel) }
                Button(tr("action_cancel"), role: .cancel) {}
            } message: {
                Text(tr("hint_rename_this_preset_or_saved"))
            }
            .alert(tr("confirm_delete_filter"), isPresented: $linkedImages.showDeleteCatalogPresetAlert) {
                Button(tr("action_delete"), role: .destructive) { linkedImages.deletePreset(viewModel: viewModel) }
                Button(tr("action_cancel"), role: .cancel) {}
            } message: {
                Text(linkedImages.deletePresetConfirmationText(viewModel: viewModel))
            }
    }

    /// Scenes stack only when we know or assume scenes exist; avoids landing on an empty `ScenesView` when counts are zero.
    private var showsPerformerScenesStack: Bool {
        selectedDetailTab == .scenes && (effectiveScenes > 0 || viewModel.isLoadingPerformerScenes)
    }


    private func goBack() {
        navigationBackTrigger = UUID()
    }

    /// Back · section dropdown, like the overviews' breadcrumb; the shown list's sort menu and
    /// settings sit at its right edge.
    private var detailCrumb: DetailBreadcrumb {
        DetailBreadcrumb(
            sections: availableTabs.map { .init(id: $0.rawValue, title: $0.title, systemImage: $0.icon) },
            selectionID: selectedDetailTab.rawValue,
            onSelect: { id in
                if let tab = DetailTab(rawValue: id) { selectedDetailTab = tab }
            },
            onBack: { goBack() }
        )
    }

    /// Top chrome. The Scenes list draws this row itself (`detailBreadcrumbChrome`), with its own
    /// sort menu and settings; every other section gets it here.
    @ViewBuilder
    private var performerDetailNavBar: some View {
        if !showsPerformerScenesStack {
            StashySectionChromeBar {
                DetailBreadcrumbRow(crumb: detailCrumb) { sectionControls }
                    .padding(.horizontal, StashyExpandingDock.edgePadding)
                    .padding(.vertical, 6)
            }
        }
    }

    /// Sort menu and filter / sort settings of the shown section (the overviews' right edge).
    @ViewBuilder
    private var sectionControls: some View {
        HStack(spacing: 6) {
            switch selectedDetailTab {
            case .galleries:
                CatalogQuickSortMenu(mode: .galleries, sort: linkedGalleries.selectedSortOption) {
                    linkedGalleries.changeSortOption(to: $0, viewModel: viewModel)
                }
            case .images:
                CatalogQuickSortMenu(mode: .images, sort: linkedImages.selectedSortOption) {
                    linkedImages.changeSortOption(to: $0, viewModel: viewModel)
                }
            case .studios:
                CatalogQuickSortMenu(mode: .studios, sort: linkedStudios.selectedSortOption) {
                    linkedStudios.changeSortOption(to: $0, viewModel: viewModel)
                }
            case .tags:
                CatalogQuickSortMenu(mode: .tags, sort: linkedTags.selectedSortOption) {
                    linkedTags.changeSortOption(to: $0, viewModel: viewModel)
                }
            case .appearsWith:
                CatalogQuickSortMenu(mode: .performers, sort: linkedCoPerformers.selectedSortOption) {
                    linkedCoPerformers.changeSortOption(to: $0, viewModel: viewModel)
                }
            case .scenes, .groups:
                EmptyView()
            }
            if let filter = sectionFilterSlot {
                DetailTopBarSlotButton(slot: filter)
            }
        }
    }

    /// The shown section's filter and sort sheet (Groups has none yet).
    private var sectionFilterSlot: CatalogChromeSlot? {
        func slot(active: Bool, open: @escaping () -> Void) -> CatalogChromeSlot {
            CatalogChromeSlot(systemImage: "slider.horizontal.3", isActive: active, accessibilityLabel: tr("action_filter_and_sort_2")) {
                HapticManager.light()
                open()
            }
        }
        switch selectedDetailTab {
        case .scenes:
            return slot(active: performerSceneFilterActive) { performerLiveFilterSheetPresented = true }
        case .galleries:
            return slot(active: linkedGalleries.catalogFilterSortFABActive) { linkedGalleries.showFilterSortSheet = true }
        case .studios:
            return slot(active: linkedStudios.catalogFilterSortFABActive) { linkedStudios.showFilterSortSheet = true }
        case .tags:
            return slot(active: linkedTags.catalogFilterSortFABActive) { linkedTags.showFilterSortSheet = true }
        case .images:
            return slot(active: linkedImages.catalogFilterSortFABActive) { linkedImages.showFilterSortSheet = true }
        case .appearsWith:
            return slot(active: linkedCoPerformers.catalogFilterSortFABActive) { linkedCoPerformers.showFilterSortSheet = true }
        case .groups:
            return nil
        }
    }

    private func toggleFavorite() {
        guard !isUpdatingFavorite else { return }
        HapticManager.light()
        isUpdatingFavorite = true
        let newState = !isFavorite
        withAnimation(DesignTokens.Animation.quick) { isFavorite = newState }

        viewModel.togglePerformerFavorite(performerId: performer.id, favorite: newState) { success in
            DispatchQueue.main.async {
                if !success {
                    isFavorite = !newState
                    ToastManager.shared.show(tr("error_update_favorite"), icon: "exclamationmark.triangle", style: .error)
                }
                isUpdatingFavorite = false
            }
        }
    }

    @ViewBuilder
    private var performerTabContent: some View {
        if showsPerformerScenesStack {
            performerScenesStack
        } else {
            nonScenesScrollContent
        }
    }

    private var performerDetailCoreChrome: some View {
        Group {
            if let fold = detailFold {
                HStack(spacing: fold.frame.width) {
                    ScrollView {
                        headerView(displayPerformer: displayPerformer, battleLine: hotOrNotBattleLine)
                            .padding(16)
                    }
                    .frame(width: max(0, fold.frame.minX))
                    performerTabContent
                }
            } else {
                performerTabContent
            }
        }
        .onGeometryChange(for: FoldRegion?.self) { proxy in
            proxy.foldRegion.flatMap { $0.isVertical ? $0 : nil }
        } action: { detailFold = $0 }
        .applyAppBackground()
        .task(id: displayPerformer.id) {
            hotOrNotBattleLine = nil
            if let line = await HotOrNotBattleDisplay.fetchRankSlashTotal(performerId: displayPerformer.id) {
                hotOrNotBattleLine = line
            }
        }
        .onAppear {
            if !hasRunPerformerDetailInitialLoad {
                hasRunPerformerDetailInitialLoad = true
                loadData()
            }
            isFavorite = performer.favorite ?? false
        }
        .onChange(of: viewModel.totalPerformerGalleries) { oldValue, newValue in
            guard preferredInitialTab == nil else { return }
            if newValue > 0 && shouldAutoSwitchToPerformerGalleriesForEmptyScenes {
                withAnimation(DesignTokens.Animation.quick) { selectedDetailTab = .galleries }
            }
        }
        .onChange(of: viewModel.totalPerformerScenes) { oldValue, newValue in
            guard preferredInitialTab == nil else { return }
            if newValue > 0 {
                withAnimation(DesignTokens.Animation.quick) { selectedDetailTab = .scenes }
            } else if shouldAutoSwitchToPerformerGalleriesForEmptyScenes {
                withAnimation(DesignTokens.Animation.quick) { selectedDetailTab = .galleries }
            } else if newValue == 0, !viewModel.isLoadingPerformerScenes, selectedDetailTab == .scenes, effectiveScenes == 0 {
                if let first = availableTabs.first {
                    withAnimation(DesignTokens.Animation.quick) { selectedDetailTab = first }
                }
            }
        }
        .onChange(of: viewModel.isLoadingPerformerScenes) { _, loading in
            guard preferredInitialTab == nil else { return }
            if !loading, selectedDetailTab == .scenes, effectiveScenes == 0, let first = availableTabs.first {
                withAnimation(DesignTokens.Animation.quick) { selectedDetailTab = first }
            }
        }
        // The selected tab must exist: with a single tab (e.g. images only, no scenes or
        // galleries) the switcher is hidden, and the page stayed on an empty "No galleries".
        .onChange(of: availableTabs) { _, tabs in
            guard let first = tabs.first, !tabs.contains(selectedDetailTab) else { return }
            guard !viewModel.isLoadingPerformerScenes, !viewModel.isLoadingPerformerGalleries else { return }
            withAnimation(DesignTokens.Animation.quick) { selectedDetailTab = first }
        }
        .onChange(of: viewModel.isLoadingPerformerGalleries) { _, loading in
            let tabs = availableTabs
            guard !loading, let first = tabs.first, !tabs.contains(selectedDetailTab),
                  !viewModel.isLoadingPerformerScenes else { return }
            withAnimation(DesignTokens.Animation.quick) { selectedDetailTab = first }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("SceneDeleted"))) { _ in
            AppLog.debug("🔄 SceneDeleted - Refreshing performer metadata")
            loadPerformerMetadata()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("PerformerUpdated"))) { notification in
            guard notification.userInfo?["performerId"] as? String == performer.id else { return }
            loadPerformerTags()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("PerformerImageUpdated"))) { notification in
            guard let targetId = notification.userInfo?["performerId"] as? String,
                  let newPath = notification.userInfo?["newImagePath"] as? String else { return }
            if performer.id == targetId {
                performer.imagePath = newPath
            }
            if fullPerformer?.id == targetId {
                fullPerformer?.imagePath = newPath
            }
        }
        .background {
            StashyNavigationBackTrigger(trigger: $navigationBackTrigger) {
                dismiss()
            }
        }
        .stashyDetailChrome(performerDetailChromeConfig) {
            performerDetailNavBar
        }
        .sceneBulkDownloadDialog(
            isPresented: $showingSceneDownloadOptions,
            scope: .performer(id: displayPerformer.id),
            scopeName: displayPerformer.name,
            sceneCount: displayPerformer.sceneCount,
        )
        .sheet(isPresented: $showingEditPerformerSheet) {
            EditPerformerSheet(
                performer: displayPerformer,
                tags: performerTags,
                viewModel: viewModel,
                onDeleted: { dismiss() },
                onTagsChanged: { performerTags = Self.sortedTags($0) }
            ) { updated in
                applyEditedPerformer(updated)
            }
        }
        .background { autoTagAlerts }
    }

    // MARK: - Auto Tag

    /// On a view of their own: two alerts on one view would shadow each other.
    private var autoTagAlerts: some View {
        Color.clear
            .alert(tr("confirm_auto_tag_performer_arg", displayPerformer.name), isPresented: $showingAutoTagConfirmation) {
                Button(tr("action_cancel"), role: .cancel) {}
                Button(tr("auto_tag"), action: startAutoTag)
            } message: {
                Text(tr("hint_auto_tag_performer_confirm"))
            }
            .background {
                Color.clear
                    .alert(tr("auto_tag"), isPresented: Binding(
                        get: { autoTagError != nil }, set: { if !$0 { autoTagError = nil } }
                    )) {
                        Button(tr("ok"), role: .cancel) {}
                    } message: {
                        Text(autoTagError ?? "")
                    }
            }
    }

    /// Runs the server's Auto Tag for this performer only.
    private func startAutoTag() {
        guard !isStartingAutoTag else { return }
        isStartingAutoTag = true
        let performerID = performer.id
        Task {
            let result = await viewModel.autoTagPerformer(id: performerID)
            isStartingAutoTag = false
            if result.ok {
                ToastManager.shared.show(tr("hint_added_to_servers_job_queue"), icon: "checkmark.circle", style: .success)
            } else {
                autoTagError = result.error ?? tr("hint_server_did_not_start_task")
            }
        }
    }

    // MARK: - Shared detail chrome

    /// Favorite, Auto Tag and Edit sit in the floating bar with the list's actions, not in the top chrome.
    private var entityActionSlots: [CatalogChromeSlot] {
        guard ServerAccess.current.canEdit else { return [] }
        var actions = [CatalogChromeSlot(
            systemImage: isFavorite ? "heart.fill" : "heart",
            accessibilityLabel: isFavorite ? tr("action_remove_favorite") : tr("action_add_favorite"),
            tint: isFavorite ? .red : nil
        ) {
            guard !isUpdatingFavorite else { return }
            toggleFavorite()
        }]
        actions.append(CatalogChromeSlot(
            systemImage: isStartingAutoTag ? "hourglass" : "tag",
            isActive: isStartingAutoTag,
            accessibilityLabel: tr("auto_tag")
        ) {
            guard !isStartingAutoTag else { return }
            HapticManager.light()
            showingAutoTagConfirmation = true
        })
        if appearanceManager.isEditModeEnabled {
            actions.append(CatalogChromeSlot(systemImage: "pencil", accessibilityLabel: tr("action_edit_performer")) {
                HapticManager.light()
                showingEditPerformerSheet = true
            })
        }
        return actions
    }

    /// Per-tab slots for the embedded list, mirroring the previous floating action bar content.
    private var performerDetailListSlots: CatalogSlotSet {
        var slots = CatalogSlotSet(visibility: performerDetailCatalogFloatingChromeForFooter)
        slots.entityActions = entityActionSlots
        // Filter & sort live in the top bar now (breadcrumb row); the bar keeps the actions.
        if selectedDetailTab == .scenes {
            slots.contextual = SceneBulkDownloadChrome.slot {
                showingSceneDownloadOptions = true
            }
        }
        return slots
    }

    private var performerDetailChromeConfig: StashyDetailChromeConfig {
        StashyDetailChromeConfig(listSlots: performerDetailListSlots, insetSpacing: 0)
    }

    @ViewBuilder
    private var performerDetailCoPerformersFilterSheet: some View {
        PerformersCatalogFilterSortSheet(
            serverFilters: linkedCoPerformers.sortedServerPerformerFilters(viewModel: viewModel),
            localPresets: linkedCoPerformers.localCatalogPresets,
            selectedPresetRowId: $linkedCoPerformers.catalogPresetRowSelection,
            criteriaDocument: linkedCoPerformers.criteriaDocument,
            sortOption: linkedCoPerformers.selectedSortOption,
            onSortChange: { linkedCoPerformers.changeSortOption(to: $0, viewModel: viewModel) },
            onApply: { linkedCoPerformers.applyLiveFilter(viewModel: viewModel) },
            onReset: {
                linkedCoPerformers.catalogPresetRowSelection = ""
                linkedCoPerformers.selectedFilter = nil
                linkedCoPerformers.clearLiveChipsOnly()
                linkedCoPerformers.criteriaDocument.clear()
                linkedCoPerformers.applyLiveFilter(viewModel: viewModel)
            },
            onRequestSave: { linkedCoPerformers.savePresetOverwrite(viewModel: viewModel) },
            onRequestSaveAs: {
                linkedCoPerformers.catalogPresetNameInput = ""
                linkedCoPerformers.showSaveAsCatalogPresetAlert = true
            },
            onRequestRename: {
                if let sid = ListLivePresetTag.parseServerId(linkedCoPerformers.catalogPresetRowSelection),
                   let n = viewModel.savedFilters[sid]?.name {
                    linkedCoPerformers.renameCatalogPresetInput = n
                } else if let ls = ListLivePresetTag.parseLocalUUIDString(linkedCoPerformers.catalogPresetRowSelection),
                          let uuid = UUID(uuidString: ls),
                          let p = linkedCoPerformers.localCatalogPresets.first(where: { $0.id == uuid }) {
                    linkedCoPerformers.renameCatalogPresetInput = p.name
                }
                linkedCoPerformers.showRenameCatalogPresetAlert = true
            },
            onRequestDelete: { linkedCoPerformers.showDeleteCatalogPresetAlert = true },
            sharedScenesSortSelected: linkedCoPerformers.sortsBySharedScenes,
            onSelectSharedScenesSort: { linkedCoPerformers.selectSharedScenesSort(viewModel: viewModel) }
        )
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.appBackground)
        .onAppear {
            ListLivePresetTag.migrateLegacySelection(&linkedCoPerformers.catalogPresetRowSelection)
            linkedCoPerformers.refreshLocalPresets()
            linkedCoPerformers.applyCatalogPresetSelectionFromSheetIfNeeded(viewModel: viewModel)
        }
    }

    @ViewBuilder
    private var performerDetailStudiosFilterSheet: some View {
        StudiosCatalogFilterSortSheet(
            serverFilters: linkedStudios.sortedServerStudioFilters(viewModel: viewModel),
            localPresets: linkedStudios.localCatalogPresets,
            selectedPresetRowId: $linkedStudios.catalogPresetRowSelection,
            criteriaDocument: linkedStudios.criteriaDocument,
            sortOption: linkedStudios.selectedSortOption,
            onSortChange: { linkedStudios.changeSortOption(to: $0, viewModel: viewModel) },
            onApply: { linkedStudios.applyLiveFilter(viewModel: viewModel) },
            onReset: {
                linkedStudios.catalogPresetRowSelection = ""
                linkedStudios.selectedFilter = nil
                linkedStudios.clearLiveChipsOnly()
                linkedStudios.criteriaDocument.clear()
                linkedStudios.applyLiveFilter(viewModel: viewModel)
            },
            onRequestSave: { linkedStudios.savePresetOverwrite(viewModel: viewModel) },
            onRequestSaveAs: {
                linkedStudios.catalogPresetNameInput = ""
                linkedStudios.showSaveAsCatalogPresetAlert = true
            },
            onRequestRename: {
                if let sid = ListLivePresetTag.parseServerId(linkedStudios.catalogPresetRowSelection),
                   let n = viewModel.savedFilters[sid]?.name {
                    linkedStudios.renameCatalogPresetInput = n
                } else if let ls = ListLivePresetTag.parseLocalUUIDString(linkedStudios.catalogPresetRowSelection),
                          let uuid = UUID(uuidString: ls),
                          let p = linkedStudios.localCatalogPresets.first(where: { $0.id == uuid }) {
                    linkedStudios.renameCatalogPresetInput = p.name
                }
                linkedStudios.showRenameCatalogPresetAlert = true
            },
            onRequestDelete: { linkedStudios.showDeleteCatalogPresetAlert = true }
        )
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.appBackground)
        .onAppear {
            ListLivePresetTag.migrateLegacySelection(&linkedStudios.catalogPresetRowSelection)
            linkedStudios.refreshLocalPresets()
            linkedStudios.applyCatalogPresetSelectionFromSheetIfNeeded(viewModel: viewModel)
        }
    }

    @ViewBuilder
    private var performerDetailTagsFilterSheet: some View {
        TagsCatalogFilterSortSheet(
            serverFilters: linkedTags.sortedServerTagFilters(viewModel: viewModel),
            localPresets: linkedTags.localCatalogPresets,
            selectedPresetRowId: $linkedTags.catalogPresetRowSelection,
            criteriaDocument: linkedTags.criteriaDocument,
            sortOption: linkedTags.selectedSortOption,
            onSortChange: { linkedTags.changeSortOption(to: $0, viewModel: viewModel) },
            onApply: { linkedTags.applyLiveFilter(viewModel: viewModel) },
            onReset: {
                linkedTags.catalogPresetRowSelection = ""
                linkedTags.selectedFilter = nil
                linkedTags.clearLiveChipsOnly()
                linkedTags.criteriaDocument.clear()
                linkedTags.applyLiveFilter(viewModel: viewModel)
            },
            onRequestSave: { linkedTags.savePresetOverwrite(viewModel: viewModel) },
            onRequestSaveAs: {
                linkedTags.catalogPresetNameInput = ""
                linkedTags.showSaveAsCatalogPresetAlert = true
            },
            onRequestRename: {
                if let sid = ListLivePresetTag.parseServerId(linkedTags.catalogPresetRowSelection),
                   let n = viewModel.savedFilters[sid]?.name {
                    linkedTags.renameCatalogPresetInput = n
                } else if let ls = ListLivePresetTag.parseLocalUUIDString(linkedTags.catalogPresetRowSelection),
                          let uuid = UUID(uuidString: ls),
                          let p = linkedTags.localCatalogPresets.first(where: { $0.id == uuid }) {
                    linkedTags.renameCatalogPresetInput = p.name
                }
                linkedTags.showRenameCatalogPresetAlert = true
            },
            onRequestDelete: { linkedTags.showDeleteCatalogPresetAlert = true }
        )
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.appBackground)
        .onAppear {
            ListLivePresetTag.migrateLegacySelection(&linkedTags.catalogPresetRowSelection)
            linkedTags.refreshLocalPresets()
            linkedTags.applyCatalogPresetSelectionFromSheetIfNeeded(viewModel: viewModel)
        }
    }

    @ViewBuilder
    private var performerDetailGalleriesFilterSheet: some View {
        GalleriesCatalogFilterSortSheet(
            serverFilters: linkedGalleries.sortedServerGalleryFilters(viewModel: viewModel),
            localPresets: linkedGalleries.localCatalogPresets,
            selectedPresetRowId: $linkedGalleries.catalogPresetRowSelection,
            criteriaDocument: linkedGalleries.criteriaDocument,
            sortOption: linkedGalleries.selectedSortOption,
            onSortChange: { linkedGalleries.changeSortOption(to: $0, viewModel: viewModel) },
            onApply: { linkedGalleries.applyLiveFilter(viewModel: viewModel) },
            onReset: {
                linkedGalleries.catalogPresetRowSelection = ""
                linkedGalleries.selectedFilter = nil
                linkedGalleries.clearLiveChipsOnly()
                linkedGalleries.criteriaDocument.clear()
                linkedGalleries.applyLiveFilter(viewModel: viewModel)
            },
            onRequestSave: { linkedGalleries.savePresetOverwrite(viewModel: viewModel) },
            onRequestSaveAs: {
                linkedGalleries.catalogPresetNameInput = ""
                linkedGalleries.showSaveAsCatalogPresetAlert = true
            },
            onRequestRename: {
                if let sid = ListLivePresetTag.parseServerId(linkedGalleries.catalogPresetRowSelection),
                   let n = viewModel.savedFilters[sid]?.name {
                    linkedGalleries.renameCatalogPresetInput = n
                } else if let ls = ListLivePresetTag.parseLocalUUIDString(linkedGalleries.catalogPresetRowSelection),
                          let uuid = UUID(uuidString: ls),
                          let p = linkedGalleries.localCatalogPresets.first(where: { $0.id == uuid }) {
                    linkedGalleries.renameCatalogPresetInput = p.name
                }
                linkedGalleries.showRenameCatalogPresetAlert = true
            },
            onRequestDelete: { linkedGalleries.showDeleteCatalogPresetAlert = true }
        )
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.appBackground)
        .onAppear {
            var sel = linkedGalleries.catalogPresetRowSelection
            ListLivePresetTag.migrateLegacySelection(&sel)
            linkedGalleries.catalogPresetRowSelection = sel
            linkedGalleries.refreshLocalPresets()
            linkedGalleries.applyCatalogPresetSelectionFromSheetIfNeeded(viewModel: viewModel)
        }
    }

    @ViewBuilder
    private var performerDetailImagesFilterSheet: some View {
        ImagesCatalogFilterSortSheet(
            serverFilters: linkedImages.sortedServerImageFilters(viewModel: viewModel),
            localPresets: linkedImages.localCatalogPresets,
            selectedPresetRowId: $linkedImages.catalogPresetRowSelection,
            criteriaDocument: linkedImages.criteriaDocument,
            filterMenuTitleFallback: linkedImages.selectedFilter?.name,
            showMediaTypeFilter: linkedImages.showImageMediaTypeFilter,
            sortOption: linkedImages.selectedSortOption,
            onSortChange: { linkedImages.changeSortOption(to: $0, viewModel: viewModel) },
            liveMediaKind: $linkedImages.liveFilterMediaKind,
            onApply: { linkedImages.applyLiveFilter(viewModel: viewModel) },
            onReset: {
                linkedImages.catalogPresetRowSelection = ""
                linkedImages.selectedFilter = nil
                linkedImages.clearLiveChipsOnly()
                linkedImages.criteriaDocument.clear()
                linkedImages.refetchImages(viewModel: viewModel, initial: true)
            },
            onRequestSave: { linkedImages.savePresetOverwrite(viewModel: viewModel) },
            onRequestSaveAs: {
                linkedImages.catalogPresetNameInput = ""
                linkedImages.showSaveAsCatalogPresetAlert = true
            },
            onRequestRename: {
                if let sid = ListLivePresetTag.parseServerId(linkedImages.catalogPresetRowSelection),
                   let n = viewModel.savedFilters[sid]?.name {
                    linkedImages.renameCatalogPresetInput = n
                } else if let ls = ListLivePresetTag.parseLocalUUIDString(linkedImages.catalogPresetRowSelection),
                          let uuid = UUID(uuidString: ls),
                          let p = linkedImages.localCatalogPresets.first(where: { $0.id == uuid }) {
                    linkedImages.renameCatalogPresetInput = p.name
                }
                linkedImages.showRenameCatalogPresetAlert = true
            },
            onRequestDelete: { linkedImages.showDeleteCatalogPresetAlert = true },
            showsImagesFeedAutoplaySetting: true,
            cardColumnScope: CatalogCardColumnScope.images
        )
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.appBackground)
        .onAppear {
            linkedImages.prepareCatalogFilterSortSheetUI(viewModel: viewModel)
        }
    }
    
    // MARK: - Helper Views & Methods
    
    private func loadData() {
        if viewModel.performerGalleries.isEmpty && !viewModel.isLoadingPerformerGalleries {
            linkedGalleries.refetchGalleries(viewModel: viewModel, initial: true)
        }
        
        if viewModel.detailImages.isEmpty && !viewModel.isLoadingDetailImages {
            linkedImages.refetchImages(viewModel: viewModel, initial: true)
        }
        viewModel.fetchSavedFilters()
        linkedStudios.refetchStudios(viewModel: viewModel, initial: true)
        linkedTags.refetchTags(viewModel: viewModel, initial: true)
        if viewModel.detailGroups.isEmpty && !viewModel.isLoadingDetailGroups {
            viewModel.fetchDetailGroups(performerId: performer.id)
        }
        
        // Always load full metadata to ensure we have counts and details
        loadPerformerMetadata()
    }
    
    private func loadPerformerMetadata() {
        viewModel.fetchPerformer(performerId: performer.id) { fetchedPerformer in
             if let p = fetchedPerformer {
                 self.fullPerformer = p
                 self.isFavorite = p.favorite ?? false
             }
        }
        loadProfileLinks()
        loadPerformerTags()
    }

    private func loadPerformerTags() {
        let performerId = performer.id
        Task {
            do {
                let tags = try await PerformerRepository().fetchPerformerTags(performerId: performerId)
                guard performerId == performer.id else { return }
                performerTags = tags
            } catch {
                AppLog.error("Performer tags: \(error.localizedDescription)")
            }
        }
    }

    private static func sortedTags(_ tags: [Tag]) -> [Tag] {
        tags.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The performer's own tags in the scene page's card; left out while there are none.
    @ViewBuilder
    private var performerTagsCard: some View {
        if !performerTags.isEmpty {
            SceneTagsCard(
                sceneId: performer.id,
                tags: performerTags,
                onTagsUpdated: { performerTags = Self.sortedTags($0) },
                saveTagIds: { [performerId = performer.id, viewModel] ids, done in
                    viewModel.updatePerformerTags(performerId: performerId, tagIds: ids, completion: done)
                },
                countContext: .performers,
                viewModel: viewModel,
                isTagsExpanded: $isTagsExpanded,
                tagsTotalHeight: $tagsTotalHeight
            )
        }
    }

    /// `urls` is not in the shared list fragment, so it comes with its own small query; servers
    /// without it fall back to the singular `url`.
    private func loadProfileLinks() {
        let performerId = performer.id
        Task {
            func fetch(_ field: String) async -> [String]? {
                let query = "query PerformerLinks($id: ID!) { findPerformer(id: $id) { \(field) } }"
                guard let data = try? await GraphQLClient.shared.executeRaw(query: query, variables: ["id": performerId]),
                      let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let dataDict = root["data"] as? [String: Any],
                      let node = dataDict["findPerformer"] as? [String: Any] else { return nil }
                if let list = node["urls"] as? [String] { return list }
                if let single = node["url"] as? String { return [single] }
                return []
            }
            var raw = await fetch("urls")
            if raw == nil { raw = await fetch("url") }
            var seen = Set<String>()
            let cleaned = (raw ?? [])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && seen.insert($0).inserted }
            profileLinks = cleaned
        }
    }

    /// Tappable link list under the stats, only while the header is expanded.
    @ViewBuilder
    private var profileLinksFooter: some View {
        if isHeaderExpanded && !profileLinks.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(tr("links"))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .textCase(.uppercase)
                ForEach(profileLinks, id: \.self) { link in
                    if let destination = Self.linkDestination(link) {
                        Link(destination: destination) {
                            HStack(spacing: 6) {
                                Image(systemName: "link")
                                    .font(.system(size: 11, weight: .bold))
                                Text(Self.linkLabel(link))
                                    .font(.system(size: 11, weight: .bold))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .foregroundColor(appearanceManager.tintColor)
                            .padding(.vertical, 2)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private static func linkDestination(_ link: String) -> URL? {
        let withScheme = link.contains("://") ? link : "https://\(link)"
        return URL(string: withScheme)
    }

    /// Host without `www.` plus the path, e.g. `instagram.com/name`.
    private static func linkLabel(_ link: String) -> String {
        guard let url = linkDestination(link), var host = url.host else { return link }
        if host.lowercased().hasPrefix("www.") { host.removeFirst(4) }
        var path = url.path
        while path.hasSuffix("/") { path.removeLast() }
        return host + path
    }
    
    private var galleryGrid: some View {
        LazyVGrid(columns: galleryColumns, spacing: 12) {
             ForEach(viewModel.performerGalleries) { gallery in
                 NavigationLink(destination: ImagesView(gallery: gallery)) {
                     GalleryCardView(gallery: gallery)
                 }
                 .buttonStyle(.plain)
             }
             if viewModel.isLoadingPerformerGalleries {
                 VStack(spacing: 8) {
                    ProgressView()
                    Text(tr("loading_more_galleries")).font(.caption).foregroundColor(.secondary)
                }.padding(.vertical, 20)
             } else if viewModel.hasMorePerformerGalleries && !viewModel.performerGalleries.isEmpty {
                 Color.clear.frame(height: 1).onAppear { viewModel.loadMorePerformerGalleries(performerId: performer.id) }
             }
        }
        .measuresGridWidth($galleryGridWidth)
    }
    
    private var studioGrid: some View {
        LazyVGrid(columns: galleryColumns, spacing: 12) {
            ForEach(viewModel.detailStudios) { studio in
                NavigationLink(destination: StudioDetailView(studio: studio, filterPerformerId: performer.id)) {
                    StudioCardView(studio: studio, badge: CatalogCardBadge(sortField: linkedStudios.selectedSortOption.sortField))
                }
                .buttonStyle(.plain)
            }
            if viewModel.isLoadingDetailStudios { ProgressView().padding() }
            else if viewModel.hasMoreDetailStudios && !viewModel.detailStudios.isEmpty {
                Color.clear.onAppear { linkedStudios.refetchStudios(viewModel: viewModel, initial: false) }
            }
        }
        .measuresGridWidth($galleryGridWidth)
    }
    
    private var tagGrid: some View {
        LazyVGrid(columns: galleryColumns, spacing: 12) {
            ForEach(viewModel.detailTags) { tag in
                NavigationLink(destination: TagDetailView(selectedTag: tag, filterPerformerId: performer.id)) {
                    TagCardView(tag: tag, badge: CatalogCardBadge(sortField: linkedTags.selectedSortOption.sortField))
                }
                .buttonStyle(.plain)
            }
            if viewModel.isLoadingDetailTags { ProgressView().padding() }
            else if viewModel.hasMoreDetailTags && !viewModel.detailTags.isEmpty {
                Color.clear.onAppear { linkedTags.refetchTags(viewModel: viewModel, initial: false) }
            }
        }
        .measuresGridWidth($galleryGridWidth)
    }
    
    private var groupGrid: some View {
        LazyVGrid(columns: galleryColumns, spacing: 12) {
            ForEach(viewModel.detailGroups) { group in
                NavigationLink(destination: GroupDetailView(selectedGroup: group)) {
                    GroupCardView(group: group)
                }
                .buttonStyle(.plain)
            }
            if viewModel.isLoadingDetailGroups { ProgressView().padding() }
            else if viewModel.hasMoreDetailGroups && !viewModel.detailGroups.isEmpty {
                Color.clear.onAppear { viewModel.fetchDetailGroups(performerId: performer.id, isInitialLoad: false) }
            }
        }
        .measuresGridWidth($galleryGridWidth)
    }
    
    /// Pull-to-refresh only on "Appears with"; other tabs keep their existing (no refresh) behavior.
    private var appearsWithRefreshAction: (() async -> Void)? {
        guard selectedDetailTab == .appearsWith else { return nil }
        return { await loadCoPerformers(force: true) }
    }

    @ViewBuilder
    private var appearsWithContent: some View {
        if let coPerformers, !coPerformers.isEmpty {
            appearsWithGrid(coPerformers)
        } else if isLoadingCoPerformers || coPerformers == nil && coPerformersError == nil {
            VStack {
                InlineSpinner()
                Text(tr("loading_performers")).font(.caption).foregroundColor(.secondary)
            }.padding(.top, 40)
        } else if let coPerformersError {
            InlineEmptyStateView(icon: "exclamationmark.triangle", title: coPerformersError)
        } else {
            InlineEmptyStateView(
                icon: "person.2",
                title: linkedCoPerformers.catalogFilterSortFABActive ? tr("empty_performers_match_this_filter") : tr("empty_shared_scenes_galleries_or_images")
            )
        }
    }

    /// Same cards / columns as the Performers catalog; the badge shows how often both appear
    /// together (scenes + galleries + images outside those galleries).
    /// Tap → what both share; context menu → the co-performer's detail.
    private func appearsWithGrid(_ coPerformers: [CoPerformer]) -> some View {
        LazyVGrid(columns: galleryColumns, spacing: 12) {
            ForEach(coPerformers) { co in
                NavigationLink(destination: LazyView {
                    SharedAppearancesView(first: displayPerformer, second: co.performer, shared: co.shared)
                }) {
                    PerformerCardView(performer: co.performer, sharedCount: co.shared.total)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    NavigationLink(destination: LazyView { PerformerDetailView(performer: co.performer) }) {
                        Label(tr("action_open_performer"), systemImage: "person.crop.circle")
                    }
                }
                .accessibilityLabel(co.performer.name)
                .accessibilityValue(co.shared.accessibilityText)
            }
        }
        .measuresGridWidth($galleryGridWidth)
    }

    /// Loads "Appears with" for the current filter + sort. Session cache per performer + filter +
    /// sort (`CoPerformerCache`); `force` (pull-to-refresh) drops it and recounts shared scenes.
    private func loadCoPerformers(force: Bool) async {
        let performerId = performer.id
        let model = linkedCoPerformers
        let queryKey = model.coPerformersQueryKey(viewModel: viewModel)
        if !force, coPerformers != nil, coPerformersLoadedKey == queryKey { return }
        if force {
            CoPerformerCache.shared.invalidate(performerId)
        } else if let cached = CoPerformerCache.shared.get(performerId, queryKey: queryKey) {
            coPerformersLoadToken = UUID()
            coPerformers = cached
            coPerformersLoadedKey = queryKey
            coPerformersError = nil
            isLoadingCoPerformers = false
            return
        }
        let token = UUID()
        coPerformersLoadToken = token
        isLoadingCoPerformers = true
        coPerformersError = nil
        let performerFilter = model.coPerformersPerformerFilter(viewModel: viewModel)
        let sort = model.coPerformersServerSort(viewModel: viewModel)
        do {
            let repository = PerformerRepository()
            let counts: [String: CoAppearanceCounts]
            if let cachedCounts = CoPerformerCache.shared.counts(performerId) {
                counts = cachedCounts
            } else {
                counts = try await repository.fetchCoAppearanceCounts(performerId: performerId)
                CoPerformerCache.shared.setCounts(performerId, counts)
            }
            let result = try await repository.fetchCoPerformers(
                performerId: performerId,
                counts: counts,
                performerFilter: performerFilter,
                sort: sort
            )
            CoPerformerCache.shared.set(performerId, queryKey: queryKey, result)
            guard coPerformersLoadToken == token else { return }
            coPerformers = result
            coPerformersLoadedKey = queryKey
            isLoadingCoPerformers = false
        } catch {
            AppLog.error("Appears with: \(error.localizedDescription)")
            guard coPerformersLoadToken == token else { return }
            isLoadingCoPerformers = false
            if coPerformers == nil { coPerformersError = tr("error_load_performers_2") }
        }
    }

    private var imageGrid: some View {
        LinkedImagesCatalogGrid(
            images: $viewModel.detailImages,
            sortOption: linkedImages.selectedSortOption,
            isLoading: viewModel.isLoadingDetailImages,
            hasMore: viewModel.hasMoreDetailImages,
            onLoadMore: { linkedImages.refetchImages(viewModel: viewModel, initial: false) },
            multiColumnGridItems: galleryColumns,
            isFeedScrolling: imagesFeedScrolling,
            viewModel: viewModel
        )
    }
    
    /// Header card (`DetailHeroCard`): the performer image blurred as the compact
    /// band backdrop, the portrait top-cropped in the circle straddling the band edge (keeps the
    /// face visible), name, Feeds pill and stats in the solid section. Two full rows of stats (8 at
    /// the grid's 4 columns) show collapsed, the rest behind the chevron pill. Favorite / Edit / image change stay in the nav bar.
    private func headerView(displayPerformer: Performer, battleLine: String?) -> some View {
        VStack(spacing: 12) {
            heroCard(displayPerformer: displayPerformer, battleLine: battleLine)
            performerTagsCard
        }
    }

    private func heroCard(displayPerformer: Performer, battleLine: String?) -> some View {
        let imageURL = displayPerformer.thumbnailURL
        return DetailHeroCard(
            title: displayPerformer.name,
            items: getPerformerDetails(displayPerformer, battleLine: battleLine)
                .map { DetailHeroItem(label: $0.label, value: $0.value) },
            description: nil,
            showsHero: imageURL != nil,
            heroAccessibilityLabel: tr("performer_image"),
            onHeroTap: imageURL.map { url in { heroFullscreen = HeroImageFullscreenItem(url: url) } },
            isExpanded: $isHeaderExpanded,
            collapsedItemLimit: 8,
            placeholderSystemImage: "person.fill",
            footerExpandable: !profileLinks.isEmpty,
            backdrop: { performerHeroImage(imageURL, alignment: .center) },
            avatar: { performerHeroImage(imageURL, alignment: .top) },
            accessory: { onImage in
                if showsFeedsNavButton {
                    DetailHeroFeedsButton(onImage: onImage) {
                        let sp = ScenePerformer(
                            id: displayPerformer.id,
                            name: displayPerformer.name,
                            birthdate: displayPerformer.birthdate,
                            sceneCount: displayPerformer.sceneCount,
                            galleryCount: displayPerformer.galleryCount,
                            oCounter: displayPerformer.oCounter,
                            updatedAt: nil
                        )
                        coordinator.navigateToReels(performer: sp, mode: nil)
                    }
                }
            },
            footer: { profileLinksFooter }
        )
        .fullScreenCover(item: $heroFullscreen) { RemoteHeroImageFullscreen(url: $0.url) }
    }

    /// Performer image filling its frame; `alignment` picks the crop (top for the circle so
    /// the face of a portrait stays visible).
    @ViewBuilder
    private func performerHeroImage(_ url: URL?, alignment: Alignment) -> some View {
        if let url {
            CustomAsyncImage(url: url) { loader in
                if let image = loader.image {
                    image.resizable()
                        .scaledToFill()
                        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: alignment)
                        .clipped()
                } else if loader.isLoading {
                    Rectangle().fill(Color.gray.opacity(DesignTokens.Opacity.placeholder))
                        .overlay(InlineSpinner(scale: .compact))
                } else {
                    Rectangle().fill(Color.gray.opacity(DesignTokens.Opacity.placeholder))
                        .overlay(
                            Image(systemName: "person.fill")
                                .font(.system(size: 28))
                                .foregroundColor(.appAccent.opacity(0.5))
                        )
                }
            }
        }
    }

    private func cardBadge(icon: String, text: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon).font(.system(size: 10))
            Text(text).font(.system(size: 11, weight: .bold))
        }
        .foregroundColor(Color.pillAccent)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(appearanceManager.tintColor.opacity(0.15))
        .clipShape(Capsule())
    }

    private func thumbnailBadge(icon: String, text: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon).font(.system(size: 10))
            Text(text).font(.system(size: 11, weight: .bold))
        }
        .foregroundColor(.white)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .stashyGlass(shape: Capsule())
    }

    private func detailStat(icon: String, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.caption).foregroundColor(Color.pillAccent)
            Text(text).font(.caption).fontWeight(.bold).foregroundColor(.primary)
        }
    }

    private func getPerformerDetails(_ p: Performer, battleLine: String?) -> [(label: String, value: String)] {
        var list: [(label: String, value: String)] = []
        
        // First row: scenes + galleries; third slot is rating (Stash 0–100).
        list.append((label: tr("scenes").uppercased(), value: "\(p.sceneCount)"))
        let galleryDisplay = max(p.galleryCount ?? 0, viewModel.totalPerformerGalleries)
        list.append((label: tr("galleries").uppercased(), value: "\(galleryDisplay)"))
        list.append((label: tr("rating").uppercased(), value: p.rating100.map { String($0) } ?? "—"))
        if let battleLine, !battleLine.isEmpty {
            list.append((label: tr("battle").uppercased(), value: battleLine))
        }
        
        if let val = p.gender, !val.isEmpty { list.append((label: tr("gender").uppercased(), value: val)) }
        
        let gender = p.gender?.uppercased() ?? ""
        if gender.contains("FEMALE") {
            if let val = p.fakeTits, !val.isEmpty { list.append((label: tr("tits"), value: val)) }
        } else if gender.contains("MALE") || gender == "MAN" {
            if let val = p.penis_length, val > 0 { list.append((label: tr("penis"), value: "\(val) cm")) }
        } else {
            // For other genders (Non-binary, etc.), show whatever data is available
            if let val = p.fakeTits, !val.isEmpty { list.append((label: tr("tits"), value: val)) }
            if let val = p.penis_length, val > 0 { list.append((label: tr("penis"), value: "\(val) cm")) }
        }
        if let val = p.birthdate, !val.isEmpty { list.append((label: tr("born").uppercased(), value: val)) }
        if let val = p.country, !val.isEmpty { list.append((label: tr("country").uppercased(), value: val)) }
        if let val = p.ethnicity, !val.isEmpty { list.append((label: tr("ethnicity").uppercased(), value: val)) }
        if let val = p.height, val > 0 { list.append((label: tr("height").uppercased(), value: "\(val) cm")) }
        if let val = p.weight, val > 0 { list.append((label: tr("weight").uppercased(), value: "\(val) kg")) }
        if let val = p.measurements, !val.isEmpty { list.append((label: tr("measurements").uppercased(), value: val)) }
        if let val = p.careerLength, !val.isEmpty { list.append((label: tr("career").uppercased(), value: val)) }
        if let val = p.tattoos, !val.isEmpty { list.append((label: tr("tattoos").uppercased(), value: val)) }
        if let val = p.piercings, !val.isEmpty { list.append((label: tr("piercings").uppercased(), value: val)) }
        
        return list
    }

    private func detailRow(icon: String, text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundColor(.secondary)
                .frame(width: 20)
            Text(text)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func applyEditedPerformer(_ updated: Performer) {
        performer = updated
        if fullPerformer != nil {
            fullPerformer = updated
        }
    }
}

/// `.refreshable` only when an action is provided, so tabs without pull-to-refresh keep their behavior.
private struct OptionalRefreshable: ViewModifier {
    let action: (() async -> Void)?

    func body(content: Content) -> some View {
        if let action {
            content.refreshable { await action() }
        } else {
            content
        }
    }
}

// MARK: - Edit Performer Sheet

struct EditPerformerSheet: View {
    let performer: Performer
    /// The performer's own tags as the page shows them.
    var tags: [Tag] = []
    @ObservedObject var viewModel: StashDBViewModel
    var onDeleted: (() -> Void)? = nil
    /// Called with the saved tags when Save changed them.
    var onTagsChanged: (([Tag]) -> Void)? = nil
    var onComplete: (Performer) -> Void

    @Environment(\.stashyDismiss) private var dismiss
    @ObservedObject private var appearanceManager = AppearanceManager.shared

    @State private var name: String = ""
    @State private var disambiguation: String = ""
    @State private var birthdate: String = ""
    @State private var country: String = ""
    @State private var gender: String = ""
    @State private var ethnicity: String = ""
    @State private var heightText: String = ""
    @State private var weightText: String = ""
    @State private var measurements: String = ""
    @State private var fakeTits: String = ""
    @State private var penisLengthText: String = ""
    @State private var careerLength: String = ""
    @State private var tattoos: String = ""
    @State private var piercings: String = ""
    @State private var aliasesText: String = ""
    @State private var ratingText: String = ""
    @State private var isSaving = false
    @State private var isDeleting = false
    @State private var showingDeleteConfirmation = false
    /// Settings › Design › Editing › Show Delete Button.
    @DeleteActionsShown private var showsDeleteActions
    @State private var editedTags: [Tag] = []
    @State private var showingTagPicker = false

    private var tagsChanged: Bool {
        Set(editedTags.map(\.id)) != Set(tags.map(\.id))
    }

    var body: some View {
        NavigationView {
            Form {
                Section(tr("identity")) {
                    TextField(tr("name"), text: $name)
                    TextField(tr("disambiguation"), text: $disambiguation)
                    TextField(tr("aliases_comma_separated"), text: $aliasesText)
                    TextField(tr("gender"), text: $gender)
                    StashDateField(placeholder: tr("birthdate_yyyy_mm_dd"), text: $birthdate)
                    TextField(tr("country"), text: $country)
                    TextField(tr("ethnicity"), text: $ethnicity)
                }
                .listRowBackground(Color.secondaryAppBackground)

                Section(tr("body")) {
                    TextField(tr("height_cm"), text: $heightText)
                        .keyboardType(.numberPad)
                        .numericKeyboardDoneBar()
                    TextField(tr("weight_kg"), text: $weightText)
                        .keyboardType(.numberPad)
                        .numericKeyboardDoneBar()
                    TextField(tr("measurements"), text: $measurements)
                    TextField(tr("fake_tits"), text: $fakeTits)
                    TextField(tr("penis_length_cm"), text: $penisLengthText)
                        .keyboardType(.decimalPad)
                        .numericKeyboardDoneBar()
                }
                .listRowBackground(Color.secondaryAppBackground)

                Section(tr("tags")) {
                    if editedTags.isEmpty {
                        Text(tr("empty_tags_assigned"))
                            .foregroundColor(.secondary)
                    } else {
                        WrappedHStack(items: editedTags) { tag in
                            HStack(spacing: 4) {
                                Image(systemName: "tag.fill")
                                    .font(.system(size: 10, weight: .bold))
                                Text(tag.name)
                                    .font(.system(size: 11, weight: .bold))
                                Button {
                                    editedTags.removeAll { $0.id == tag.id }
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9, weight: .bold))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(tr("action_remove"))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.pillAccent.opacity(0.1))
                            .foregroundColor(Color.pillAccent)
                            .clipShape(Capsule())
                        }
                        .padding(.vertical, 4)
                    }
                    Button {
                        showingTagPicker = true
                    } label: {
                        Label(tr("action_edit_tags"), systemImage: "tag")
                            .foregroundColor(appearanceManager.tintColor)
                    }
                }
                .listRowBackground(Color.secondaryAppBackground)

                Section(tr("other")) {
                    TextField(tr("career_length"), text: $careerLength)
                    TextField(tr("tattoos"), text: $tattoos)
                    TextField(tr("piercings"), text: $piercings)
                    TextField(tr("rating_0_100"), text: $ratingText)
                        .keyboardType(.numberPad)
                        .numericKeyboardDoneBar()
                }
                .listRowBackground(Color.secondaryAppBackground)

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
                                    Label(tr("action_delete_performer"), systemImage: "trash")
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
            .stashyModalSheetChrome(tr("action_edit_performer"), onBack: { dismiss() }) {
                StashyChromeTrailingTextButton(
                    title: tr("action_save"),
                    enabled: !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && StashDateInput.isAcceptable(birthdate),
                    isBusy: isSaving
                ) { save() }
            }
            .onAppear { hydrate() }
            .sheet(isPresented: $showingTagPicker) {
                // The picker only chooses here; Save of this sheet writes them with the rest.
                AddTagToSceneSheet(
                    sceneId: performer.id,
                    currentTags: editedTags,
                    viewModel: viewModel,
                    saveTagIds: { _, done in done(true) },
                    countContext: .performers
                ) { picked in
                    editedTags = picked.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                }
            }
            .alert(tr("action_delete_performer"), isPresented: $showingDeleteConfirmation) {
                Button(tr("action_cancel"), role: .cancel) { }
                Button(tr("action_delete"), role: .destructive) { performDelete() }
            } message: {
                Text(tr("hint_delete_arg_this_cannot_be", performer.name))
            }
        }
    }

    private func performDelete() {
        isDeleting = true
        viewModel.deletePerformer(performerId: performer.id) { result in
            DispatchQueue.main.async {
                isDeleting = false
                switch result {
                case .success:
                    ToastManager.shared.show(tr("performer_deleted"), icon: "trash", style: .success)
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

    private func hydrate() {
        name = performer.name
        disambiguation = performer.disambiguation ?? ""
        birthdate = performer.birthdate ?? ""
        country = performer.country ?? ""
        gender = performer.gender ?? ""
        ethnicity = performer.ethnicity ?? ""
        heightText = performer.height.map(String.init) ?? ""
        weightText = performer.weight.map(String.init) ?? ""
        measurements = performer.measurements ?? ""
        fakeTits = performer.fakeTits ?? ""
        penisLengthText = performer.penis_length.map { String($0) } ?? ""
        careerLength = performer.careerLength ?? ""
        tattoos = performer.tattoos ?? ""
        piercings = performer.piercings ?? ""
        aliasesText = (performer.aliasList ?? []).joined(separator: ", ")
        ratingText = performer.rating100.map(String.init) ?? ""
        editedTags = tags
    }

    private func optionalTrimmed(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func save() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }

        let aliases = aliasesText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let height = Int(heightText.trimmingCharacters(in: .whitespacesAndNewlines))
        let weight = Int(weightText.trimmingCharacters(in: .whitespacesAndNewlines))
        let penisLength = Double(penisLengthText.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: "."))
        let rating = Int(ratingText.trimmingCharacters(in: .whitespacesAndNewlines)).map { min(100, max(0, $0)) }
        // Unchanged tags are not sent, so a save never touches them.
        let changedTags = tagsChanged ? editedTags : nil

        isSaving = true
        viewModel.updatePerformerDetails(
            performerId: performer.id,
            name: trimmedName,
            disambiguation: optionalTrimmed(disambiguation),
            birthdate: optionalTrimmed(birthdate),
            country: optionalTrimmed(country),
            gender: optionalTrimmed(gender),
            ethnicity: optionalTrimmed(ethnicity),
            height: height,
            weight: weight,
            measurements: optionalTrimmed(measurements),
            fakeTits: optionalTrimmed(fakeTits),
            penisLength: penisLength,
            careerLength: optionalTrimmed(careerLength),
            tattoos: optionalTrimmed(tattoos),
            piercings: optionalTrimmed(piercings),
            aliasList: aliases.isEmpty ? nil : aliases,
            rating100: rating,
            tagIds: changedTags?.map(\.id)
        ) { success in
            DispatchQueue.main.async {
                isSaving = false
                if success {
                    var updated = performer
                    updated.name = trimmedName
                    updated.disambiguation = optionalTrimmed(disambiguation)
                    updated.birthdate = optionalTrimmed(birthdate)
                    updated.country = optionalTrimmed(country)
                    updated.gender = optionalTrimmed(gender)
                    updated.ethnicity = optionalTrimmed(ethnicity)
                    updated.height = height
                    updated.weight = weight
                    updated.measurements = optionalTrimmed(measurements)
                    updated.fakeTits = optionalTrimmed(fakeTits)
                    updated.penis_length = penisLength
                    updated.careerLength = optionalTrimmed(careerLength)
                    updated.tattoos = optionalTrimmed(tattoos)
                    updated.piercings = optionalTrimmed(piercings)
                    updated.aliasList = aliases.isEmpty ? nil : aliases
                    updated.rating100 = rating
                    if let changedTags { onTagsChanged?(changedTags) }
                    onComplete(updated)
                    ToastManager.shared.show(tr("performer_updated"), icon: "checkmark.circle", style: .success)
                    dismiss()
                } else {
                    ToastManager.shared.show(tr("error_update_performer"), icon: "exclamationmark.triangle", style: .error)
                }
            }
        }
    }
}

// MARK: - Shared appearances ("Appears with" → card)

/// What two performers share, pushed from an "Appears with" card: Scenes, Galleries and Images
/// in the detail-page section dropdown. Fixed scope like `DirectorDetailView`: the pair filter is
/// pinned, so sort changes stay local to this page.
struct SharedAppearancesView: View {
    let first: Performer
    let second: Performer
    let shared: CoAppearanceCounts

    enum Section: String, CaseIterable {
        case scenes = "Scenes"
        case galleries = "Galleries"
        case images = "Images"

        /// The name on screen; the raw value is data.
        var title: String {
            switch self {
            case .scenes: return tr("scenes")
            case .galleries: return tr("galleries")
            case .images: return tr("images")
            }
        }

        var icon: String {
            switch self {
            case .scenes: return "film"
            case .galleries: return "photo.stack"
            case .images: return "photo"
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var appearanceManager = AppearanceManager.shared
    @StateObject private var viewModel = StashDBViewModel()
    @StateObject private var linkedGalleries: DetailLinkedGalleriesFilterModel
    @StateObject private var linkedImages: DetailLinkedImagesFilterModel
    @State private var selected: Section
    @State private var isHeaderExpanded = false
    @State private var gridWidth: CGFloat = 0
    @State private var imagesFeedScrolling = false
    /// UIKit pop when `dismiss()` is a no-op under custom chrome.
    @State private var navigationBackTrigger: UUID?

    init(first: Performer, second: Performer, shared: CoAppearanceCounts) {
        self.first = first
        self.second = second
        self.shared = shared
        _linkedGalleries = StateObject(wrappedValue: DetailLinkedGalleriesFilterModel(scope: .sharedPerformers(first.id, second.id)))
        _linkedImages = StateObject(wrappedValue: DetailLinkedImagesFilterModel(scope: .sharedPerformers(first.id, second.id)))
        _selected = State(initialValue: Self.sections(for: shared).first ?? .scenes)
    }

    /// Images show with shared galleries too: their pictures are shared images, just not counted twice.
    static func sections(for shared: CoAppearanceCounts) -> [Section] {
        var result: [Section] = []
        if shared.scenes > 0 { result.append(.scenes) }
        if shared.galleries > 0 { result.append(.galleries) }
        if shared.images > 0 || shared.galleries > 0 { result.append(.images) }
        return result
    }

    private var crumb: DetailBreadcrumb {
        DetailBreadcrumb(
            sections: Self.sections(for: shared).map { .init(id: $0.rawValue, title: $0.title, systemImage: $0.icon) },
            selectionID: selected.rawValue,
            onSelect: { id in if let section = Section(rawValue: id) { selected = section } },
            onBack: { navigationBackTrigger = UUID() }
        )
    }

    private var columns: [GridItem] {
        DesignTokens.Grid.adaptiveColumns(width: gridWidth, ideal: DesignTokens.Grid.idealPosterCardWidth, minimum: 2, maximum: 8)
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .applyAppBackground()
            .background {
                StashyNavigationBackTrigger(trigger: $navigationBackTrigger) {
                    dismiss()
                }
            }
            .stashyDetailChrome(StashyDetailChromeConfig(insetSpacing: 0)) { navBar }
            .onChange(of: selected, initial: true) { _, section in
                switch section {
                case .galleries where viewModel.performerGalleries.isEmpty:
                    linkedGalleries.refetchGalleries(viewModel: viewModel, initial: true)
                case .images where viewModel.detailImages.isEmpty:
                    linkedImages.refetchImages(viewModel: viewModel, initial: true)
                default:
                    break
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        if selected == .scenes {
            ScenesView(
                filter: .scenesShared(by: first, and: second),
                hideTitle: true,
                scope: .catalog,
                sharedViewModel: viewModel,
                showsFloatingFilterButton: false,
                scrollHeader: AnyView(
                    heroHeader
                        .padding(.horizontal, 16)
                )
            )
            .environment(\.detailBreadcrumb, crumb)
        } else {
            ScrollView {
                VStack(spacing: 12) {
                    heroHeader
                    if selected == .galleries {
                        galleryGrid
                    } else {
                        LinkedImagesCatalogGrid(
                            images: $viewModel.detailImages,
                            sortOption: linkedImages.selectedSortOption,
                            isLoading: viewModel.isLoadingDetailImages,
                            hasMore: viewModel.hasMoreDetailImages,
                            onLoadMore: { linkedImages.refetchImages(viewModel: viewModel, initial: false) },
                            multiColumnGridItems: columns,
                            isFeedScrolling: imagesFeedScrolling,
                            viewModel: viewModel
                        )
                        .measuresGridWidth($gridWidth)
                    }
                }
                .padding(16)
            }
            .onScrollPhaseChange { _, phase in
                imagesFeedScrolling = selected == .images && phase != .idle
            }
        }
    }

    @ViewBuilder
    private var galleryGrid: some View {
        if viewModel.performerGalleries.isEmpty {
            if viewModel.isLoadingPerformerGalleries {
                VStack {
                    InlineSpinner()
                    Text(tr("loading_galleries")).font(.caption).foregroundColor(.secondary)
                }.padding(.top, 40)
            } else {
                InlineEmptyStateView(icon: "photo.on.rectangle", title: tr("empty_galleries_found"))
            }
        } else {
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(viewModel.performerGalleries) { gallery in
                    NavigationLink(destination: ImagesView(gallery: gallery)) {
                        GalleryCardView(gallery: gallery)
                    }
                    .buttonStyle(.plain)
                }
                if viewModel.isLoadingPerformerGalleries {
                    ProgressView().padding(.vertical, 20)
                } else if viewModel.hasMorePerformerGalleries {
                    Color.clear.frame(height: 1).onAppear { viewModel.loadMorePerformerGalleries(performerId: first.id) }
                }
            }
            .measuresGridWidth($gridWidth)
        }
    }

    /// Scenes draws this row itself (`detailBreadcrumbChrome` in `ScenesView`); Galleries and
    /// Images get it here with their sort menu.
    @ViewBuilder
    private var navBar: some View {
        if selected != .scenes {
            StashySectionChromeBar {
                DetailBreadcrumbRow(crumb: crumb) {
                    if selected == .galleries {
                        CatalogQuickSortMenu(mode: .galleries, sort: linkedGalleries.selectedSortOption) {
                            linkedGalleries.changeSortOption(to: $0, viewModel: viewModel)
                        }
                    } else {
                        CatalogQuickSortMenu(mode: .images, sort: linkedImages.selectedSortOption) {
                            linkedImages.changeSortOption(to: $0, viewModel: viewModel)
                        }
                    }
                }
                .padding(.horizontal, StashyExpandingDock.edgePadding)
                .padding(.vertical, 6)
            }
        }
    }

    /// Same `DetailHeroCard` as the other detail screens: blurred band from the first performer,
    /// both avatars side by side (slightly overlapping) on the band edge, each opening that
    /// performer's detail.
    private var heroHeader: some View {
        let backdropURL = first.thumbnailURL ?? second.thumbnailURL
        return DetailHeroCard(
            title: "\(first.name) & \(second.name)",
            items: sharedItems,
            description: nil,
            showsHero: backdropURL != nil,
            onHeroTap: nil,
            isExpanded: $isHeaderExpanded,
            placeholderSystemImage: "person.2.fill",
            leadingAvatars: AnyView(avatarPair),
            backdrop: { heroImage(backdropURL, alignment: .center) },
            avatar: { EmptyView() },
            accessory: { _ in EmptyView() },
            footer: { EmptyView() }
        )
    }

    /// Counts from the "Appears with" card; images are those outside the shared galleries.
    private var sharedItems: [DetailHeroItem] {
        var items: [DetailHeroItem] = []
        if shared.scenes > 0 { items.append(DetailHeroItem(label: tr("shared_scenes"), value: "\(shared.scenes)")) }
        if shared.galleries > 0 { items.append(DetailHeroItem(label: tr("shared_galleries"), value: "\(shared.galleries)")) }
        if shared.images > 0 { items.append(DetailHeroItem(label: tr("shared_images"), value: "\(shared.images)")) }
        return items
    }

    private var avatarPair: some View {
        HStack(spacing: -18) {
            performerAvatarLink(first)
            performerAvatarLink(second)
        }
    }

    private func performerAvatarLink(_ performer: Performer) -> some View {
        NavigationLink(destination: LazyView { PerformerDetailView(performer: performer) }) {
            DetailHeroAvatarCircle(showsImage: performer.thumbnailURL != nil, placeholderSystemImage: "person.fill") {
                heroImage(performer.thumbnailURL, alignment: .top)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tr("action_open_arg", performer.name))
    }

    /// Image filling its frame; `alignment` picks the crop (top for the circles so faces stay visible).
    @ViewBuilder
    private func heroImage(_ url: URL?, alignment: Alignment) -> some View {
        if let url {
            CustomAsyncImage(url: url) { loader in
                if let image = loader.image {
                    image.resizable()
                        .scaledToFill()
                        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: alignment)
                        .clipped()
                } else if loader.isLoading {
                    Rectangle().fill(Color.gray.opacity(DesignTokens.Opacity.placeholder))
                        .overlay(InlineSpinner(scale: .compact))
                } else {
                    Rectangle().fill(Color.gray.opacity(DesignTokens.Opacity.placeholder))
                        .overlay(
                            Image(systemName: "person.fill")
                                .font(.system(size: 28))
                                .foregroundColor(.appAccent.opacity(0.5))
                        )
                }
            }
        }
    }

}

extension StashDBViewModel.SavedFilter {
    /// Scenes featuring both performers (`INCLUDES_ALL`), used by the "Appears with" cards.
    static func scenesShared(by first: Performer, and second: Performer) -> StashDBViewModel.SavedFilter {
        StashDBViewModel.SavedFilter(
            id: "stashy_shared_\(first.id)_\(second.id)",
            name: "\(first.name) & \(second.name)",
            mode: .scenes,
            filter: nil,
            object_filter: .object([
                "performers": .object([
                    "value": .array([.string(first.id), .string(second.id)]),
                    "modifier": .string("INCLUDES_ALL")
                ])
            ]),
            ui_options: nil
        )
    }
}

#Preview {
    let samplePerformer = Performer(
        id: "1",
        name: "Sample Performer",
        disambiguation: "Test",
        birthdate: "1990-01-01",
        country: "Germany",
        imagePath: nil,
        sceneCount: 5,
        galleryCount: 1,
        gender: "Female",
        ethnicity: "Caucasian",
        height: 165,
        weight: 55,
        measurements: "34-24-34",
        fakeTits: "No",
        penis_length: nil,
        careerLength: "5 years",
        tattoos: "None",
        piercings: "Navel",
        aliasList: ["Jane Doe", "J.D."],
        favorite: false,
        rating100: nil,
        createdAt: nil,
        updatedAt: nil,
        oCounter: 0
    )
    PerformerDetailView(performer: samplePerformer)
}
#endif
