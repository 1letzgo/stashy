//
//  StashDBViewModel.swift
//  stashy
//

import SwiftUI
import Combine

@MainActor
class StashDBViewModel: ObservableObject {
    @Published var isLoading = true
    @Published var errorMessage: String?
    /// Letzter Fehler von `findImages` (Katalog/Galerie/Detail). Getrennt von `errorMessage`, damit parallele Requests
    /// (z. B. `fetchSavedFilters`) den Verbindungsfehler der Bildliste nicht per `performGraphQLQuery` zurücksetzen.
    @Published var imageFindListError: String?
    @Published var serverStatus: String = tr("not_connected")
    
    /// Per-kind random seeds. Each content kind (scenes, previews, markers, ...)
    /// maintains an independent stable seed so "Random" sort order is not shared
    /// across types (e.g. Scenes and Previews must not coincide).
    enum RandomSeedKind: String, CaseIterable {
        case scenes, previews, markers, clips, images, galleries, performers, studios, tags, groups
    }

    private var randomSeeds: [RandomSeedKind: Int] = [:]

    func seed(for kind: RandomSeedKind) -> Int {
        if let existing = randomSeeds[kind] { return existing }
        let new = Int.random(in: 1...1_000_000)
        randomSeeds[kind] = new
        return new
    }

    /// Formats a "random_<seed>" sort field for the given kind.
    func randomSort(_ kind: RandomSeedKind) -> String {
        "random_\(seed(for: kind))"
    }

    // MARK: Per-kind API
    func refreshRandomSeed(for kind: RandomSeedKind) {
        randomSeeds[kind] = Int.random(in: 1...1_000_000)
    }

    func setRandomSeed(_ seed: Int, for kind: RandomSeedKind) {
        randomSeeds[kind] = seed
    }

    func getRandomSeed(for kind: RandomSeedKind) -> Int {
        seed(for: kind)
    }

    // MARK: Legacy API (broadcast to all kinds for backwards compatibility)
    func refreshRandomSeed() {
        for kind in RandomSeedKind.allCases {
            randomSeeds[kind] = Int.random(in: 1...1_000_000)
        }
    }

    func setRandomSeed(_ seed: Int) {
        for kind in RandomSeedKind.allCases {
            randomSeeds[kind] = seed
        }
    }

    func getRandomSeed() -> Int {
        seed(for: .scenes)
    }

    private var performerImageUpdatedObserver: NSObjectProtocol?
    private var imageRatingUpdatedObserver: NSObjectProtocol?
    private var imageOCounterUpdatedObserver: NSObjectProtocol?
    private var imageTagsUpdatedObserver: NSObjectProtocol?
    private var imagePerformersUpdatedObserver: NSObjectProtocol?
    private var sceneTagsUpdatedObserver: NSObjectProtocol?
    private var markerTagsUpdatedObserver: NSObjectProtocol?
    private var markerTimesUpdatedObserver: NSObjectProtocol?
    private var bulkTagsAppliedObserver: NSObjectProtocol?
    private var sceneOCounterUpdatedObserver: NSObjectProtocol?
    private var sceneUpdatedObserver: NSObjectProtocol?
    private var tagImageUpdatedObserver: NSObjectProtocol?
    private var sceneCoverUpdatedObserver: NSObjectProtocol?
    /// Tokens für „<Entity>Deleted“ (Performer/Studio/Tag/Group/Gallery) — analog zu `"SceneDeleted"`.
    private var entityDeletedObservers: [NSObjectProtocol] = []

    init() {
        NotificationCenter.default.addObserver(self, selector: #selector(handleServerChange), name: NSNotification.Name("ServerConfigChanged"), object: nil)

        performerImageUpdatedObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name("PerformerImageUpdated"),
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let performerId = notification.userInfo?["performerId"] as? String,
                  let newImagePath = notification.userInfo?["newImagePath"] as? String else { return }
            let viewModel = self
            Task { @MainActor in
                viewModel?.patchPerformerImageInLists(performerId: performerId, newImagePath: newImagePath)
            }
        }

        tagImageUpdatedObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name("TagImageUpdated"),
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let tagId = notification.userInfo?["tagId"] as? String,
                  let newImagePath = notification.userInfo?["newImagePath"] as? String else { return }
            let updatedAt = notification.userInfo?["updatedAt"] as? String
            let viewModel = self
            Task { @MainActor in
                viewModel?.patchTagImageInLists(tagId: tagId, newImagePath: newImagePath, updatedAt: updatedAt)
            }
        }

        sceneCoverUpdatedObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name("SceneCoverUpdated"),
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let sceneId = notification.userInfo?["sceneId"] as? String,
                  let updatedAt = notification.userInfo?["updatedAt"] as? String else { return }
            let viewModel = self
            Task { @MainActor in
                viewModel?.patchSceneCoverInLists(sceneId: sceneId, updatedAt: updatedAt)
            }
        }

        imageRatingUpdatedObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name("ImageRatingUpdated"),
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let imageId = notification.userInfo?["imageId"] as? String else { return }
            let rating100 = notification.userInfo?["rating100"] as? Int
            let viewModel = self
            Task { @MainActor in
                viewModel?.patchImageRatingInLists(imageId: imageId, rating100: rating100)
            }
        }

        imageOCounterUpdatedObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name("ImageOCounterUpdated"),
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let imageId = notification.userInfo?["imageId"] as? String,
                  let oCounter = notification.userInfo?["oCounter"] as? Int else { return }
            let viewModel = self
            Task { @MainActor in
                viewModel?.patchImageOCounterInLists(imageId: imageId, oCounter: oCounter)
            }
        }

        sceneOCounterUpdatedObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name("SceneOCounterUpdated"),
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let sceneId = notification.userInfo?["sceneId"] as? String,
                  let oCounter = notification.userInfo?["oCounter"] as? Int else { return }
            let viewModel = self
            Task { @MainActor in
                viewModel?.patchSceneOCounterInLists(sceneId: sceneId, oCounter: oCounter)
            }
        }

        sceneTagsUpdatedObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name("SceneTagsUpdated"),
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let sceneId = notification.userInfo?["sceneId"] as? String,
                  let tags = notification.userInfo?["tags"] as? [Tag] else { return }
            let viewModel = self
            Task { @MainActor in
                viewModel?.patchSceneTagsInLists(sceneId: sceneId, tags: tags)
            }
        }

        bulkTagsAppliedObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name("BulkTagsApplied"),
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let tag = notification.userInfo?["tag"] as? Tag else { return }
            let imageIds = Set(notification.userInfo?["imageIds"] as? [String] ?? [])
            let sceneIds = Set(notification.userInfo?["sceneIds"] as? [String] ?? [])
            let viewModel = self
            Task { @MainActor in
                viewModel?.patchBulkAppliedTag(tag, imageIds: imageIds, sceneIds: sceneIds)
            }
        }

        markerTagsUpdatedObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name("MarkerTagsUpdated"),
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let markerId = notification.userInfo?["markerId"] as? String,
                  let tags = notification.userInfo?["tags"] as? [Tag] else { return }
            let viewModel = self
            Task { @MainActor in
                viewModel?.patchMarkerTagsInLists(markerId: markerId, tags: tags)
            }
        }

        markerTimesUpdatedObserver = NotificationCenter.default.addObserver(
            forName: .sceneMarkerUpdated,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let change = SceneMarkerTimesChange(notification) else { return }
            let viewModel = self
            Task { @MainActor in
                viewModel?.patchMarkerTimesInLists(change)
            }
        }

        imagePerformersUpdatedObserver = NotificationCenter.default.addObserver(
            forName: StashImage.performersUpdatedNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let imageId = notification.userInfo?["imageId"] as? String,
                  let performers = notification.userInfo?["performers"] as? [GalleryPerformer] else { return }
            let viewModel = self
            Task { @MainActor in
                viewModel?.patchImagePerformersInLists(imageId: imageId, performers: performers)
            }
        }

        imageTagsUpdatedObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name("ImageTagsUpdated"),
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let imageId = notification.userInfo?["imageId"] as? String,
                  let tags = notification.userInfo?["tags"] as? [Tag] else { return }
            let viewModel = self
            Task { @MainActor in
                viewModel?.patchImageTagsInLists(imageId: imageId, tags: tags)
            }
        }

        sceneUpdatedObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name("SceneUpdated"),
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let scene = Scene.fromListMetadataNotification(notification) else { return }
            let viewModel = self
            Task { @MainActor in
                viewModel?.mergeSceneListMetadata(scene)
            }
        }

        // Entity-Löschungen aus den Edit-Sheets — Listen räumen sich selbst auf.
        for (notificationName, key) in StashDBViewModel.entityDeletedNotificationKeys {
            let token = NotificationCenter.default.addObserver(
                forName: NSNotification.Name(notificationName),
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let id = notification.userInfo?[key] as? String else { return }
                let viewModel = self
                Task { @MainActor in
                    viewModel?.applyEntityDeletion(notificationName: notificationName, id: id)
                }
            }
            entityDeletedObservers.append(token)
        }

        entityDeletedObservers.append(NotificationCenter.default.addObserver(
            forName: NSNotification.Name("GalleryCoverUpdated"), object: nil, queue: .main
        ) { [weak self] notification in
            guard let id = notification.userInfo?["galleryId"] as? String,
                  let cover = notification.userInfo?["cover"] as? GalleryCover else { return }
            let viewModel = self
            Task { @MainActor in viewModel?.patchGalleryCoverInLists(galleryId: id, cover: cover) }
        })

        // Edits from the detail pages and edit sheets: Home rows showing the item reload in place.
        for (notificationName, key) in StashDBViewModel.entityUpdatedNotificationKeys {
            let token = NotificationCenter.default.addObserver(
                forName: NSNotification.Name(notificationName),
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let id = notification.userInfo?[key] as? String else { return }
                let viewModel = self
                Task { @MainActor in
                    viewModel?.applyEntityUpdate(notificationName: notificationName, id: id)
                }
            }
            entityDeletedObservers.append(token)
        }

        // Initial connection test if config exists (throttled — many VM instances
        // are created across tabs; the version is stable per session)
        if ServerConfigManager.shared.loadConfig()?.hasValidConfig == true {
             testConnection()
        }
    }
    
    deinit {
        if let performerImageUpdatedObserver {
            NotificationCenter.default.removeObserver(performerImageUpdatedObserver)
        }
        if let imageRatingUpdatedObserver {
            NotificationCenter.default.removeObserver(imageRatingUpdatedObserver)
        }
        if let imageOCounterUpdatedObserver {
            NotificationCenter.default.removeObserver(imageOCounterUpdatedObserver)
        }
        if let sceneOCounterUpdatedObserver {
            NotificationCenter.default.removeObserver(sceneOCounterUpdatedObserver)
        }
        if let sceneUpdatedObserver {
            NotificationCenter.default.removeObserver(sceneUpdatedObserver)
        }
        if let imageTagsUpdatedObserver {
            NotificationCenter.default.removeObserver(imageTagsUpdatedObserver)
        }
        if let imagePerformersUpdatedObserver {
            NotificationCenter.default.removeObserver(imagePerformersUpdatedObserver)
        }
        if let sceneTagsUpdatedObserver {
            NotificationCenter.default.removeObserver(sceneTagsUpdatedObserver)
        }
        if let markerTagsUpdatedObserver {
            NotificationCenter.default.removeObserver(markerTagsUpdatedObserver)
        }
        if let markerTimesUpdatedObserver {
            NotificationCenter.default.removeObserver(markerTimesUpdatedObserver)
        }
        if let bulkTagsAppliedObserver {
            NotificationCenter.default.removeObserver(bulkTagsAppliedObserver)
        }
        // Diese beiden hingen vorher ohne Token in der NotificationCenter —
        // `removeObserver(self)` erwischt block-basierte Observer nicht, sie
        // blieben also pro erzeugtem ViewModel dauerhaft stehen.
        if let tagImageUpdatedObserver {
            NotificationCenter.default.removeObserver(tagImageUpdatedObserver)
        }
        if let sceneCoverUpdatedObserver {
            NotificationCenter.default.removeObserver(sceneCoverUpdatedObserver)
        }
        for token in entityDeletedObservers {
            NotificationCenter.default.removeObserver(token)
        }
        NotificationCenter.default.removeObserver(self)
    }

    @Published var savedFilters: [String: SavedFilter] = [:]
    @Published var isLoadingSavedFilters = false
    /// `true` once a saved-filters request has finished (also a failed one), so Home rows
    /// built on a saved filter know the lookup is final. Reset with the server.
    var savedFiltersSettled = false
    var isInitializing = false
    
    // Home Row Caching - prevents reload on view recreation
    //
    // The dictionaries stay the single source of truth (live updates, deletions and
    // the server reset all write here). Every write is mirrored into the per-row
    // `HomeRowStore`, which is what the dashboard rows observe. Rows therefore only
    // redraw when their own items change, not on every publish of this view model.
    @Published var homeRowScenes: [HomeRowKey: [Scene]] = [:] {
        didSet { syncHomeRowStores(oldValue, homeRowScenes) { $0.scenes = $1 ?? [] } }
    }
    @Published var homeRowPerformers: [HomeRowKey: [Performer]] = [:] {
        didSet { syncHomeRowStores(oldValue, homeRowPerformers) { $0.performers = $1 ?? [] } }
    }
    @Published var homeRowStudios: [HomeRowKey: [Studio]] = [:] {
        didSet { syncHomeRowStores(oldValue, homeRowStudios) { $0.studios = $1 ?? [] } }
    }
    @Published var homeRowGalleries: [HomeRowKey: [Gallery]] = [:] {
        didSet { syncHomeRowStores(oldValue, homeRowGalleries) { $0.galleries = $1 ?? [] } }
    }
    @Published var homeRowLoadingState: [HomeRowKey: Bool] = [:] {
        didSet { syncHomeRowStores(oldValue, homeRowLoadingState) { $0.isLoading = $1 ?? true } }
    }
    var isFetchingHomeRows: Set<HomeRowKey> = []
    /// Home rows waiting for their reload after an edit (`applyEntityUpdate`).
    var pendingHomeRowReloads: Set<HomeRowKey> = []
    var homeRowStores: [HomeRowKey: HomeRowStore] = [:]

    // Connection Status
    @Published var isServerConnected: Bool = false

    // Data properties
    @Published var statistics: Statistics?
    @Published var scenes: [Scene] = []
    // Detailed Content for DetailViews (Tag, Performer, Studio)
    @Published var detailStudios: [Studio] = []
    @Published var detailTags: [Tag] = []
    @Published var detailGroups: [StashGroup] = []
    @Published var detailPerformers: [Performer] = []
    @Published var detailImages: [StashImage] = []
    
    @Published var totalDetailStudios = 0
    @Published var totalDetailTags = 0
    @Published var totalDetailGroups = 0
    @Published var totalDetailPerformers = 0
    @Published var totalDetailImages = 0
    
    @Published var isLoadingDetailStudios = false
    @Published var isLoadingDetailTags = false
    @Published var isLoadingDetailGroups = false
    @Published var isLoadingDetailPerformers = false
    @Published var isLoadingDetailImages = false
    
    var hasMoreDetailStudios = false
    var hasMoreDetailTags = false
    var hasMoreDetailGroups = false
    var hasMoreDetailPerformers = false
    var hasMoreDetailImages = false
    
    var currentDetailStudioPage = 1
    var currentDetailTagPage = 1
    var currentDetailGroupPage = 1
    var currentDetailPerformerPage = 1
    var currentDetailPerformerSortOption: PerformerSortOption = .nameAsc
    var currentDetailTagSortOption: TagSortOption = .nameAsc
    var currentDetailStudioSortOption: StudioSortOption = .nameAsc
    var currentDetailImagePage = 1
    var currentDetailImageSortOption: ImageSortOption = .dateDesc
    /// Saved + live criteria for detail image tabs; reused when `fetchDetailImages` paginates (`isInitialLoad: false`).
    var detailImagesActiveFilter: SavedFilter?
    var detailImagesActiveLive: [String: Any] = [:]
    
    @Published var performers: [Performer] = []
    @Published var studios: [Studio] = []
    
    // Throttling states
    var isFetchingFilters = false

    // Pagination properties for scenes
    @Published var totalScenes: Int = 0
    @Published var isLoadingScenes = false
    @Published var isLoadingMoreScenes = false
    @Published var hasMoreScenes = true
    var currentScenePage = 1
    var currentSceneSortOption: SceneSortOption = .dateDesc
    var scenesNoProgressStreak = 0
    var markersNoProgressStreak = 0
    var previewsNoProgressStreak = 0
    var clipsNoProgressStreak = 0
    var previewsEmptyChaseCount = 0
    /// The "no scenes with previews" hint as shown, so it is cleared by identity, not by matching its (translated) text.
    var previewsEmptyMessage: String?
    var feedFailureStreaks: [String: Int] = [:]

    // Single-flight guard: TabView remounts fire `onAppear` multiple times, each
    // re-triggering an initial fetch that resets arrays while rows/players mount —
    // the root of the black-first-cell startup. Identical in-flight initial
    // requests are deduplicated per feed.
    var scenesInitialInflightKey: String?
    var markersInitialInflightKey: String?
    var previewsInitialInflightKey: String?
    var clipsInitialInflightKey: String?
    /// Same single-flight for the Images list (Feeds › Pics asked for page 1 twice on open).
    var imagesInitialInflightKey: String?
    /// Criteria of the list in `allImages`.
    var imagesLoadedKey: String?

    var activeReelsFeed: ReelsFeedKind?
    var reelsFeedSignatures: [ReelsFeedKind: ReelsFeedSignature] = [:]
    #if os(tvOS)
    // tvOS has many large thumbnails on screen; smaller pages reduce memory spikes and crash risk.
    let scenesPerPage = 12
    #else
    let scenesPerPage = 20
    #endif
    @Published var currentSceneFilter: SavedFilter? = nil
    
    // Groups properties
    @Published var groups: [StashGroup] = []
    @Published var totalGroups: Int = 0
    @Published var isLoadingGroups = false
    @Published var isLoadingMoreGroups = false
    @Published var hasMoreGroups = true
    var currentGroupPage = 1
    var currentGroupSortOption: GroupSortOption = .nameAsc
    let groupsPerPage = 20
    @Published var currentGroupFilter: SavedFilter? = nil
    /// Live criteria applied on top of `currentGroupFilter` (criteria editor).
    var currentGroupLiveFilter: [String: Any]? = nil
    var currentGroupSearchQuery: String = ""

    // Pagination properties for markers
    @Published var sceneMarkers: [SceneMarker] = []
    @Published var totalSceneMarkers: Int = 0
    @Published var isLoadingMarkers = false
    @Published var hasMoreMarkers = true
    var currentMarkerPage = 1
    var currentMarkerSortOption: SceneMarkerSortOption = .createdAtDesc
    let markersPerPage = 20
    @Published var currentMarkerFilter: SavedFilter? = nil
    var currentMarkerSearchQuery: String = ""

    // Previews properties
    @Published var previews: [Scene] = []
    @Published var totalPreviews: Int = 0
    @Published var isLoadingPreviews = false
    @Published var isLoadingMorePreviews = false
    @Published var hasMorePreviews = true
    var currentPreviewPage = 1
    var currentPreviewSortOption: SceneSortOption = .dateDesc
    let previewsPerPage = 20
    @Published var currentPreviewFilter: SavedFilter? = nil
    var currentPreviewSearchQuery: String = ""
    
    // Pagination properties for performers
    @Published var totalPerformers: Int = 0
    @Published var isLoadingPerformers = false
    @Published var isLoadingMorePerformers = false
    @Published var hasMorePerformers = true
    @Published var currentPerformerFilter: SavedFilter? = nil
    var currentPerformerLiveFilter: [String: Any] = [:]
    var currentPerformerPage = 1
    let performersPerPage = 50
    var currentPerformerSortOption: PerformerSortOption = .nameAsc

    // Pagination properties for studios
    @Published var totalStudios: Int = 0
    @Published var isLoadingStudios = false
    @Published var isLoadingMoreStudios = false
    @Published var hasMoreStudios = true
    var currentStudioPage = 1
    let studiosPerPage = 500
    var currentStudioSortOption: StudioSortOption = .nameAsc
    @Published var currentStudioFilter: SavedFilter? = nil
    var currentStudioLiveFilter: [String: Any] = [:]

    // GraphQL Fragments

    // Galleries
    @Published var galleries: [Gallery] = []
    @Published var totalGalleries: Int = 0
    @Published var isLoadingGalleries: Bool = false
    @Published var hasMoreGalleries: Bool = false
    @Published var currentGalleryPage: Int = 1
    
    var currentGallerySortOption: GallerySortOption = .dateDesc
    @Published var currentGalleryFilter: SavedFilter? = nil
    var currentGallerySearchQuery: String = ""
    var currentGalleryLiveFilter: [String: Any] = [:]

    // Gallery Images (Detail)
    @Published var galleryImages: [StashImage] = []
    @Published var totalGalleryImages: Int = 0
    @Published var isLoadingGalleryImages: Bool = false
    @Published var hasMoreGalleryImages: Bool = false
    @Published var currentGalleryImagePage: Int = 1
    var currentGalleryImageSortOption: ImageSortOption = .dateDesc

    // Global Images
    @Published var allImages: [StashImage] = []
    @Published var isLoadingImages: Bool = false
    @Published var hasMoreImages: Bool = false
    @Published var currentImagePage: Int = 1
    @Published var currentImageFilter: SavedFilter? = nil
    var currentImageSortOption: ImageSortOption = .dateDesc
    var imageStaticPathFilter: Bool = false
    /// Too few stills among the loaded pictures: the server filters by file type (slow on large libraries).
    var imagesStillsFilteredByServer = false
    var imagePerformerIdFilter: String? = nil
    var currentImageLiveFilter: [String: Any] = [:]
    /// Free-text find filter (`q`) for catalog Images deep-link / search.
    var currentImageSearchQuery: String = ""

    /// Bumped on initial fetch / server reset so stale completions are ignored.
    var imagesFetchGeneration = 0
    var clipsFetchGeneration = 0
    var scenesFetchGeneration = 0
    var previewsFetchGeneration = 0
    var markersFetchGeneration = 0
    /// Counts the restarts of each paged list (see `StashDBViewModel+PagedLists.swift`).
    var listGenerations: [AnyKeyPath: Int] = [:]

    /// Last filter/live used for `fetchGalleryImages` (pagination keeps same criteria).
    var galleryImagesActiveGalleryId: String = ""
    var galleryImagesActiveFilter: SavedFilter? = nil
    var galleryImagesActiveLive: [String: Any] = [:]

    var stashLineFrozenImages: StashLineFrozenImagesState?

    // Detail View: Group Scenes
    @Published var groupScenes: [Scene] = []
    @Published var totalGroupScenes: Int = 0
    @Published var isLoadingGroupScenes = false
    @Published var hasMoreGroupScenes = true
    var currentGroupScenePage = 1
    let groupDetailPerPage = 20
    var currentGroupDetailFilter: SavedFilter? = nil
    var currentGroupSceneSortOption: SceneSortOption = .dateDesc
    var currentGroupSceneSearchQuery: String = ""
    var currentGroupDetailSceneLiveFilter: [String: Any] = [:]

    // Detail View: Performer Galleries
    @Published var performerGalleries: [Gallery] = []
    @Published var groupGalleries: [Gallery] = []
    @Published var isLoadingPerformerGalleries = false
    @Published var isLoadingGroupGalleries = false
    @Published var isLoadingMorePerformerGalleries = false
    @Published var isLoadingMoreGroupGalleries = false
    @Published var hasMorePerformerGalleries = true
    @Published var hasMoreGroupGalleries = true
    var currentPerformerGalleryPage = 1
    var currentGroupGalleryPage = 1
    var currentPerformerGallerySortOption: GallerySortOption = .dateDesc
    var currentGroupGallerySortOption: GallerySortOption = .dateDesc
    var currentPerformerGalleryFilter: SavedFilter?
    var currentPerformerGalleryLive: [String: Any] = [:]
    var currentGroupGalleryFilter: SavedFilter?
    var currentGroupGalleryLive: [String: Any] = [:]
    @Published var totalPerformerGalleries: Int = 0
    @Published var totalGroupGalleries: Int = 0
    // Detail View: Studio Galleries
    @Published var studioGalleries: [Gallery] = []
    @Published var totalStudioGalleries: Int = 0
    @Published var isLoadingStudioGalleries: Bool = false
    @Published var isLoadingMoreStudioGalleries: Bool = false
    @Published var hasMoreStudioGalleries: Bool = false
    @Published var currentStudioGalleryPage: Int = 1
    var currentStudioGallerySortOption: GallerySortOption = .dateDesc
    var currentStudioGalleryFilter: SavedFilter?
    var currentStudioGalleryLive: [String: Any] = [:]

    // Performer scenes
    @Published var performerScenes: [Scene] = []
    @Published var totalPerformerScenes: Int = 0
    @Published var isLoadingPerformerScenes = false
    @Published var hasMorePerformerScenes = true
    /// Wird nach dem ersten abgeschlossenen `fetchPerformerScenes` (Seite 1) gesetzt — Tab-/Header-Zahlen sollen nicht ewig veraltetes `Performer.sceneCount` aus der Listenkarte mischen, sonst bleibt die leere `ScenesView` aktiv und triggert Endlosschleifen über `onChange(savedFilters)`.
    @Published var performerDetailScenesInitialFetchCompleted = false
    var currentPerformerScenePage = 1
    var currentPerformerSceneSortOption: SceneSortOption = .dateDesc
    var currentPerformerDetailFilter: SavedFilter? = nil
    var currentPerformerSceneSearchQuery: String = ""
    /// Live scene criteria merged into performer-detail fetches; pagination reuses this until the next initial load.
    var currentPerformerDetailSceneLiveFilter: [String: Any] = [:]
    
    // Studio scenes
    @Published var studioScenes: [Scene] = []
    @Published var totalStudioScenes: Int = 0
    @Published var isLoadingStudioScenes = false
    @Published var hasMoreStudioScenes = true
    var currentStudioScenePage = 1
    var currentStudioSceneSortOption: SceneSortOption = .dateDesc
    var currentStudioDetailFilter: SavedFilter? = nil
    var currentStudioSceneSearchQuery: String = ""
    var currentStudioDetailSceneLiveFilter: [String: Any] = [:]
    
    // Tag Scenes
    @Published var tagScenes: [Scene] = []
    @Published var totalTagScenes: Int = 0
    @Published var isLoadingTagScenes = false
    @Published var hasMoreTagScenes = true
    var currentTagScenePage = 1
    var currentTagSceneSortOption: SceneSortOption = .dateDesc
    var currentTagDetailFilter: SavedFilter? = nil
    var currentTagSceneSearchQuery: String = ""
    var currentTagDetailSceneLiveFilter: [String: Any] = [:]
    
    @Published var tagGalleries: [Gallery] = []
    @Published var totalTagGalleries: Int = 0
    @Published var isLoadingTagGalleries = false
    @Published var isLoadingMoreTagGalleries = false
    @Published var hasMoreTagGalleries = true
    var currentTagGalleryPage = 1
    var currentTagGallerySortOption: GallerySortOption = .dateDesc
    var currentTagGalleryFilter: SavedFilter?
    var currentTagGalleryLive: [String: Any] = [:]

    var cancellables = Set<AnyCancellable>()
    
    // Reset all data and pagination states (e.g. on server switch)
    func resetData() {
        scenes = []
        performers = []
        studios = []
        galleries = []
        tags = []
        allImages = []
        clips = []
        previews = []
        sceneMarkers = []
        
        homeRowScenes = [:]
        homeRowPerformers = [:]
        homeRowStudios = [:]
        homeRowGalleries = [:]
        homeRowLoadingState = [:]
        isServerConnected = false
        isInitializing = false // Reset initialization guard
        isLoading = true // Start in loading state
        isLoadingSavedFilters = false // Reset filter loading state
        savedFiltersSettled = false
        errorMessage = nil
        imageFindListError = nil
        isFetchingStats = false
        lastStatsFetch = nil
        isFetchingFilters = false
        isFetchingHomeRows.removeAll()
        
        performerScenes = []
        studioScenes = []
        tagScenes = []
        groupScenes = []
        
        groupGalleries = []
        
        savedFilters = [:]
        statistics = nil
        
        totalScenes = 0
        totalPerformers = 0
        totalStudios = 0
        totalTags = 0
        totalGalleries = 0
        totalTagScenes = 0
        totalGroupScenes = 0
        totalGroupGalleries = 0
        
        currentScenePage = 1
        currentPerformerPage = 1
        currentStudioPage = 1
        currentTagPage = 1
        currentGalleryPage = 1
        currentImagePage = 1
        currentClipsPage = 1
        currentGroupPage = 1
        currentGroupScenePage = 1
        currentGroupGalleryPage = 1
        currentMarkerPage = 1
        currentPreviewPage = 1
        
        hasMoreScenes = true
        hasMorePerformers = true
        hasMoreStudios = true
        hasMoreTags = true
        hasMoreGalleries = true
        hasMoreImages = true
        hasMoreClips = true
        hasMoreGroups = true
        hasMoreGroupScenes = true
        hasMoreGroupGalleries = true
        hasMoreMarkers = true
        hasMorePreviews = true
        
        isLoadingClips = false
        isLoadingImages = false
        isLoadingMoreScenes = false
        clearReelsCriterionFrozenSnapshots()
        
        imagesFetchGeneration += 1
        clipsFetchGeneration += 1
        scenesFetchGeneration += 1
        // The bumped generation drops the in-flight answer before it can clear these,
        // so the next fetch with the same key would be skipped as "already in flight"
        // and the list would stay on its spinner after a server switch.
        scenesInitialInflightKey = nil
        isLoadingScenes = false
        previewsFetchGeneration += 1
        markersFetchGeneration += 1
        invalidateCatalogLists()
        isLoadingPerformers = false
        isLoadingMorePerformers = false
        isLoadingStudios = false
        isLoadingMoreStudios = false
        isLoadingTags = false
        isLoadingMoreTags = false
        isLoadingGroups = false
        isLoadingMoreGroups = false
        isLoadingGalleries = false
        // Same for the other single-flight feeds (markers and previews stayed on their spinner).
        markersInitialInflightKey = nil
        previewsInitialInflightKey = nil
        clipsInitialInflightKey = nil
        imagesInitialInflightKey = nil
        isLoadingMarkers = false
        isLoadingPreviews = false
        isLoadingMorePreviews = false
        reelsFeedSignatures.removeAll()
        activeReelsFeed = nil
        
        currentSceneSortOption = .dateDesc
        currentSceneFilter = nil
        
        currentMarkerSortOption = .createdAtDesc
        
        currentPerformerSortOption = .nameAsc
        currentPerformerFilter = nil
        
        currentStudioSortOption = .nameAsc
        currentStudioFilter = nil
        
        currentGallerySortOption = .dateDesc
        currentGalleryFilter = nil
        currentGalleryLiveFilter = [:]
        
        currentImageSortOption = .dateDesc
        currentImageFilter = nil
        currentImageLiveFilter = [:]
        currentImageSearchQuery = ""
        currentClipSortOption = .dateDesc
        currentClipFilter = nil
        currentClipLiveFilter = [:]
        currentTagSortOption = .nameAsc
        
        currentPerformerGalleryPage = 1
        currentStudioGalleryPage = 1
        hasMorePerformerGalleries = true
        hasMoreStudioGalleries = true
        currentPerformerGalleryFilter = nil
        currentPerformerGalleryLive = [:]
        currentStudioGalleryFilter = nil
        currentStudioGalleryLive = [:]
        currentTagGalleryFilter = nil
        currentTagGalleryLive = [:]
        currentGroupGalleryFilter = nil
        currentGroupGalleryLive = [:]
        detailImagesActiveFilter = nil
        detailImagesActiveLive = [:]
        
        // Detail View Filters
        currentPerformerDetailFilter = nil
        currentStudioDetailFilter = nil
        currentTagDetailFilter = nil
        currentGroupDetailFilter = nil
        currentGroupFilter = nil
        currentGroupLiveFilter = nil
        
        serverStatus = tr("loading_connecting")
        errorMessage = nil
    }

    var lastStatsFetch: Date?
    var isFetchingStats = false
    
    // Search query state for scenes
    var currentSceneSearchQuery: String = ""
    var currentSceneLiveFilter: [String: Any] = [:]
    /// Live scene-style chips merged into Reels previews (`findScenes` previewOnly path).
    var currentPreviewLiveFilter: [String: Any] = [:]
    /// Live scene criteria merged under `scene_marker_filter` → `scene_filter` for markers.
    var currentMarkerLiveFilter: [String: Any] = [:]
    /// Live image chips merged into Reels clips (`findImages` + video path regex).
    var currentClipLiveFilter: [String: Any] = [:]

    /// The scene list was fetched for Feeds (`findScenesFeed`, with marker times).
    var currentScenesForFeeds = false
    
    // Search query state for performers
    var currentPerformerSearchQuery: String = ""
    
    // Search query state for studios
    // Search query state for studios
    var currentStudioSearchQuery: String = ""
    
    // MARK: - Tags Logic
    
    // Tag data
    @Published var tags: [Tag] = []
    @Published var totalTags: Int = 0
    @Published var isLoadingTags = false
    @Published var isLoadingMoreTags = false
    @Published var hasMoreTags = true
    @Published var currentTagFilter: SavedFilter? = nil
    var currentTagLiveFilter: [String: Any] = [:]
    var currentTagPage = 1
    let tagsPerPage = 500
    var currentTagSortOption: TagSortOption = .nameAsc
    var currentTagSearchQuery: String = ""
    
    // MARK: - Clips Logic
    
    @Published var clips: [StashImage] = []
    @Published var totalClips: Int = 0
    @Published var isLoadingClips = false
    @Published var hasMoreClips = true
    var currentClipsPage = 1
    let clipsPerPage = 20
    var currentClipSortOption: ImageSortOption = .dateDesc
    var currentClipFilter: SavedFilter?

    var reelsFrozenClips: ReelsFrozenClipsState?
    var reelsFrozenScenes: ReelsFrozenScenesState?
    var reelsFrozenMarkers: ReelsFrozenMarkersState?
    var reelsFrozenPreviews: ReelsFrozenPreviewsState?
}
