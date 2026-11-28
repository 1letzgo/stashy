//
//  StashDBViewModel.swift
//  stashy
//
//  Created by Daniel Goletz on 29.09.25.
//

import SwiftUI
import Combine
import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers
import CoreBluetooth
import Synchronization

// MARK: - App Colors

extension Color {
    static let appAccent = Color(red: 0x64/255.0, green: 0x4C/255.0, blue: 0x3D/255.0)
    /// Default accent on a fresh install (matches the Gray preset).
    static let appDefaultTint = Color.gray

    /// Label colour for anything drawn on a fill of the accent colour. White on the default
    /// gray is only 3.3:1, and people can pick any tint, so it follows the tint's luminance.
    static var onAppTint: Color { AppearanceManager.shared.onTintColor }

    static func appBackground(for theme: AppTheme) -> Color {
        #if os(tvOS)
        switch theme {
        case .dark:
            return Color(hex: "#000000")
        default:
            return Color(hex: "#161E2B")
        }
        #else
        switch theme {
        case .darkBlue:
            return Color(hex: "#1E293B")
        default:
            return Color(UIColor.systemGroupedBackground)
        }
        #endif
    }

    static var appBackground: Color {
        appBackground(for: AppearanceManager.shared.currentTheme)
    }

    static func secondaryAppBackground(for theme: AppTheme) -> Color {
        #if os(tvOS)
        switch theme {
        case .dark:
            return Color(hex: "#1C1C1E")
        default:
            return Color(UIColor.separator).opacity(0.15)
        }
        #else
        switch theme {
        case .darkBlue:
            return Color(hex: "#334155")
        default:
            return Color(UIColor.secondarySystemGroupedBackground)
        }
        #endif
    }

    static var secondaryAppBackground: Color {
        secondaryAppBackground(for: AppearanceManager.shared.currentTheme)
    }

    static func pillAccent(for theme: AppTheme) -> Color {
        #if os(tvOS)
        return .primary
        #else
        switch theme {
        case .darkBlue:
            return .white.opacity(0.9)
        default:
            return AppearanceManager.shared.tintColor
        }
        #endif
    }

    static var pillAccent: Color {
        pillAccent(for: AppearanceManager.shared.currentTheme)
    }

    /// Logo / image block of studio and tag cards — one step lighter than the card body so
    /// the block reads as its own area instead of blending into the background.
    static func studioHeaderGray(for theme: AppTheme) -> Color {
        theme == .darkBlue ? Color(hex: "#2A3A52") : Color(red: 58/255.0, green: 58/255.0, blue: 60/255.0)
    }

    static var studioHeaderGray: Color {
        studioHeaderGray(for: AppearanceManager.shared.currentTheme)
    }

    init(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let a, r, g, b: UInt64
        switch hex.count {
        case 3: // RGB (12-bit)
            (a, r, g, b) = (255, (int >> 8) * 17, (int >> 4 & 0xF) * 17, (int & 0xF) * 17)
        case 6: // RGB (24-bit)
            (a, r, g, b) = (255, int >> 16, int >> 8 & 0xFF, int & 0xFF)
        case 8: // ARGB (32-bit)
            (a, r, g, b) = (int >> 24, int >> 16 & 0xFF, int >> 8 & 0xFF, int & 0xFF)
        default:
            (a, r, g, b) = (1, 1, 1, 0)
        }

        self.init(
            .sRGB,
            red: Double(r) / 255,
            green: Double(g) / 255,
            blue:  Double(b) / 255,
            opacity: Double(a) / 255
        )
    }
}

// MARK: - Network Errors

enum NetworkError: Error {
    case invalidURL
    case noData
    case decodingError
    case serverError(String)
    case networkError(Error)

    var localizedDescription: String {
        switch self {
        case .invalidURL: return tr("invalid_server_url")
        case .noData: return tr("empty_data_received_from_server")
        case .decodingError: return tr("error_processing_server_response")
        case .serverError(let message): return tr("server_error_arg", message)
        case .networkError(let error): return tr("network_error_arg", error.localizedDescription)
        }
    }
}

@MainActor
class StashDBViewModel: ObservableObject {
    /// Which studios to list in live-filter dropdowns (`findStudios` + count filter + client sort).
    enum LiveFilterStudioPickerMode {
        /// Studios with at least one scene; sorted by scene count (desc).
        case scenesHasScenes
        /// Studios with at least one image; sorted by image count (desc).
        case imagesHasImages
        /// Studios with at least one gallery; sorted by gallery count (desc).
        case galleriesHasGalleries
    }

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

    private func seed(for kind: RandomSeedKind) -> Int {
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

    enum FilterMode: String, Codable {
        case scenes = "SCENES"
        case performers = "PERFORMERS"
        case studios = "STUDIOS"
        case galleries = "GALLERIES"
        case images = "IMAGES"
        case tags = "TAGS"
        case groups = "GROUPS"
        case sceneMarkers = "SCENE_MARKERS"
        case unknown = "UNKNOWN"

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self).uppercased()
            self = FilterMode(rawValue: string) ?? .unknown
        }

        /// The list `FilterMapper` encodes and decodes saved criteria for.
        var filterEntity: FilterMapper.Entity? {
            switch self {
            case .scenes: return .scenes
            case .performers: return .performers
            case .studios: return .studios
            case .galleries: return .galleries
            case .images: return .images
            case .tags: return .tags
            case .groups: return .groups
            case .sceneMarkers: return .markers
            case .unknown: return nil
            }
        }
    }

    struct SavedFilter: Codable, Identifiable, Hashable {
        let id: String
        let name: String
        let mode: FilterMode
        let filter: String?
        let object_filter: StashJSONValue?
        /// Stash UI / plugin metadata; stashy uses `stashy` key for live-preset round-trip (see ScenesView).
        let ui_options: StashJSONValue?
        /// Server-side list sort (`findScenes` / `findImages` `FindFilterType`).
        var find_filter: SavedFindFilter? = nil
        
        var filterDict: [String: Any]? {
            if let obj = object_filter {
                return obj.value as? [String: Any]
            }
            return uiFilterJSON
        }

        /// Raw Stash UI filter JSON (`sortby` / `sortdir` live here, not in `object_filter`).
        var uiFilterJSON: [String: Any]? {
            guard let str = filter, let data = str.data(using: .utf8) else { return nil }
            return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        }

        /// Sort encoded on the filter: stashy `sortRaw`, then `find_filter`, then the UI JSON.
        var encodedSortPair: (field: String, direction: String)? {
            if let field = find_filter?.sort?.trimmingCharacters(in: .whitespacesAndNewlines), !field.isEmpty {
                let dir = find_filter?.direction?.trimmingCharacters(in: .whitespacesAndNewlines)
                return (field, (dir?.isEmpty == false ? dir! : "DESC"))
            }
            if let dict = uiFilterJSON {
                let field = (dict["sort"] as? String)
                    ?? (dict["sortby"] as? String)
                    ?? (dict["sortBy"] as? String)
                let dir = (dict["direction"] as? String)
                    ?? (dict["sortdir"] as? String)
                    ?? (dict["sortDirection"] as? String)
                    ?? (dict["dir"] as? String)
                if let field, !field.isEmpty {
                    return (field, (dir?.isEmpty == false ? dir! : "DESC"))
                }
            }
            return nil
        }

        var stashySortRaw: String? {
            guard let ui = Self.stringKeyed(ui_options?.value),
                  let stashy = Self.stringKeyed(ui["stashy"]) else { return nil }
            if let raw = stashy["sortRaw"] as? String {
                let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                return t.isEmpty ? nil : t
            }
            return nil
        }

        /// Live-chip fragment written by stashy (`ui_options.stashy.liveFragment`).
        var stashyLiveFragment: [String: Any] {
            guard let ui = Self.stringKeyed(ui_options?.value),
                  let stashy = Self.stringKeyed(ui["stashy"]),
                  let live = Self.stringKeyed(stashy["liveFragment"]) else { return [:] }
            return live
        }

        var resolvedSceneSort: SceneSortOption? {
            if let raw = stashySortRaw, let opt = SceneSortOption(rawValue: raw) { return opt }
            if let pair = encodedSortPair { return SceneSortOption(graphqlField: pair.field, direction: pair.direction) }
            return nil
        }

        var resolvedImageSort: ImageSortOption? {
            if let raw = stashySortRaw, let opt = ImageSortOption(rawValue: raw) { return opt }
            if let pair = encodedSortPair { return ImageSortOption(graphqlField: pair.field, direction: pair.direction) }
            return nil
        }

        private static func stringKeyed(_ value: Any?) -> [String: Any]? {
            if let dict = value as? [String: Any] { return dict }
            if let dict = value as? [AnyHashable: Any] {
                var out: [String: Any] = [:]
                for (k, v) in dict {
                    if let s = k as? String { out[s] = v }
                }
                return out.isEmpty ? nil : out
            }
            return nil
        }
        
        static func == (lhs: SavedFilter, rhs: SavedFilter) -> Bool {
            return lhs.id == rhs.id
        }
        
        func hash(into hasher: inout Hasher) {
            hasher.combine(id)
        }
    }

    struct SavedFindFilter: Codable, Equatable {
        let sort: String?
        let direction: String?
    }

    struct SavedFiltersData: Codable {
        let findSavedFilters: [SavedFilter]
    }

    struct SavedFiltersResponse: Codable {
        let data: SavedFiltersData?
    }

    private struct SaveFilterGraphQLData: Codable {
        let saveFilter: SavedFilter
    }

    private struct SaveFilterGraphQLEnvelope: Codable {
        let data: SaveFilterGraphQLData?
        let errors: [GraphQLSavedFilterError]?
    }

    private struct DestroyFilterGraphQLData: Codable {
        let destroySavedFilter: Bool
    }

    private struct DestroyFilterGraphQLEnvelope: Codable {
        let data: DestroyFilterGraphQLData?
        let errors: [GraphQLSavedFilterError]?
    }

    private struct GraphQLSavedFilterError: Codable {
        let message: String
    }

    private var performerImageUpdatedObserver: NSObjectProtocol?
    private var imageRatingUpdatedObserver: NSObjectProtocol?
    private var imageOCounterUpdatedObserver: NSObjectProtocol?
    private var imageTagsUpdatedObserver: NSObjectProtocol?
    private var imagePerformersUpdatedObserver: NSObjectProtocol?
    private var sceneTagsUpdatedObserver: NSObjectProtocol?
    private var markerTagsUpdatedObserver: NSObjectProtocol?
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
    private(set) var savedFiltersSettled = false
    private var isInitializing = false
    
    /// Main entry point for starting/refreshing a server connection
    func initializeServerConnection() {
        guard !isInitializing else { return }
        isInitializing = true
        
        AppLog.debug("🚀 Starting staggered server initialization...")
        Task { await StashServerCapabilities.refresh() }
        
        // 1. First, fetch saved filters as they are needed for dashboard row queries
        fetchSavedFilters { [weak self] success in
            guard let self = self else { return }
            
            // 2. Once filters are done (or failed), fetch statistics
            self.fetchStatistics { [weak self] success in
                guard let self = self else { return }
                
                // 3. Mark initialization as done so rows can start loading
                // Fetching rows will happen automatically via HomeRowView's .onChange(of: savedFilters)
                // but we can also trigger a broad reload if needed.
                DispatchQueue.main.async {
                    self.isLoading = false
                    self.isInitializing = false
                    AppLog.debug("✅ Staggered initialization sequence completed")
                    NotificationCenter.default.post(name: .stashServerInitializationFinished, object: nil)
                }
            }
        }
    }
    
    @objc private func handleServerChange() {
        Task { @MainActor in
            await GraphQLClient.shared.cancelAllRequests()
            self.isLoading = true
            self.resetData()
            AppLog.debug("🔄 StashDBViewModel reset due to server change")
            self.initializeServerConnection()
        }
    }
    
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
    private var isFetchingHomeRows: Set<HomeRowKey> = []
    /// Home rows waiting for their reload after an edit (`applyEntityUpdate`).
    private var pendingHomeRowReloads: Set<HomeRowKey> = []
    /// A Home row request is on its way (pull to refresh keeps its spinner while this is true).
    var isFetchingAnyHomeRow: Bool { !isFetchingHomeRows.isEmpty }
    private var homeRowStores: [HomeRowKey: HomeRowStore] = [:]

    /// The observable state of one dashboard row. Created on first use and kept for
    /// the lifetime of the view model, so a row keeps its store across remounts.
    func homeRowStore(for config: HomeRowConfig) -> HomeRowStore {
        let key = config.storeKey
        if let store = homeRowStores[key] { return store }
        let store = HomeRowStore()
        store.scenes = homeRowScenes[key] ?? []
        store.performers = homeRowPerformers[key] ?? []
        store.studios = homeRowStudios[key] ?? []
        store.galleries = homeRowGalleries[key] ?? []
        store.isLoading = homeRowLoadingState[key] ?? true
        homeRowStores[key] = store
        return store
    }

    /// Pushes changed entries of a home-row dictionary into the matching stores.
    /// Only keys whose value actually changed publish, and only stores that exist.
    private func syncHomeRowStores<Value: Equatable>(
        _ old: [HomeRowKey: Value],
        _ new: [HomeRowKey: Value],
        apply: (HomeRowStore, Value?) -> Void
    ) {
        for key in Set(old.keys).union(new.keys) where old[key] != new[key] {
            guard let store = homeRowStores[key] else { continue }
            apply(store, new[key])
        }
    }

    /// How long a loaded row counts as fresh for `loadHomeRowIfNeeded`: the whole session.
    /// Home reloads only on pull to refresh, a server switch or a new default filter — those
    /// clear the rows, and an empty row always loads.
    static let homeRowFreshness: TimeInterval = .infinity

    /// Loads a row unless it was loaded recently. Replaces the old “refresh every row on
    /// every appear”, which refetched the whole dashboard after each detail page.
    /// Honors the default dashboard filter: while saved filters are still loading and
    /// the filter is not known yet, the row waits (the caller re-runs on filter changes).
    func loadHomeRowIfNeeded(config: HomeRowConfig, maxAge: TimeInterval = StashDBViewModel.homeRowFreshness) {
        // A custom row brings its own saved filter; the default dashboard filter is not its business.
        if config.type == .customFilter {
            loadCustomFilterHomeRowIfNeeded(config: config, maxAge: maxAge)
            return
        }
        if let filterId = TabManager.shared.getDefaultFilterId(for: .dashboard),
           savedFilters[filterId] == nil, isLoadingSavedFilters {
            return
        }
        let store = homeRowStore(for: config)
        if !store.isEmpty, let loadedAt = store.lastLoadedAt,
           Date().timeIntervalSince(loadedAt) < maxAge {
            return
        }
        refreshHomeRow(config: config, limit: 10)
    }

    private func markHomeRowLoaded(_ config: HomeRowConfig) {
        homeRowStore(for: config).lastLoadedAt = Date()
    }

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
    private var currentDetailTagSortOption: TagSortOption = .nameAsc
    private var currentDetailStudioSortOption: StudioSortOption = .nameAsc
    var currentDetailImagePage = 1
    private var currentDetailImageSortOption: ImageSortOption = .dateDesc
    /// Saved + live criteria for detail image tabs; reused when `fetchDetailImages` paginates (`isInitialLoad: false`).
    private var detailImagesActiveFilter: SavedFilter?
    private var detailImagesActiveLive: [String: Any] = [:]
    
    @Published var performers: [Performer] = []
    @Published var studios: [Studio] = []
    
    // Throttling states
    private var isFetchingFilters = false

    // Pagination properties for scenes
    @Published var totalScenes: Int = 0
    @Published var isLoadingScenes = false
    @Published var isLoadingMoreScenes = false
    @Published var hasMoreScenes = true
    private var currentScenePage = 1
    private var currentSceneSortOption: SceneSortOption = .dateDesc

    // Feed-paging safety valves. Client-side filtering (previews without a preview path,
    // markers without streams) and dedup against random-sort pages can otherwise page
    // through an entire library and hammer the server with unbounded requests.
    // Caps are deliberately generous: sparse libraries NEED many-page chases to
    // surface their first playable items.
    static let maxFeedNoProgressPages = 6
    static let maxFeedConsecutiveFailures = 3
    static let maxPreviewsEmptyChasePages = 30
    private var scenesNoProgressStreak = 0
    private var markersNoProgressStreak = 0
    private var previewsNoProgressStreak = 0
    private var clipsNoProgressStreak = 0
    private var previewsEmptyChaseCount = 0
    /// The "no scenes with previews" hint as shown, so it is cleared by identity, not by matching its (translated) text.
    private var previewsEmptyMessage: String?
    private var feedFailureStreaks: [String: Int] = [:]

    // Single-flight guard: TabView remounts fire `onAppear` multiple times, each
    // re-triggering an initial fetch that resets arrays while rows/players mount —
    // the root of the black-first-cell startup. Identical in-flight initial
    // requests are deduplicated per feed.
    private var scenesInitialInflightKey: String?
    private var markersInitialInflightKey: String?
    private var previewsInitialInflightKey: String?
    private var clipsInitialInflightKey: String?
    /// Same single-flight for the Images list (Feeds › Pics asked for page 1 twice on open).
    private var imagesInitialInflightKey: String?

    /// Visible Reels sub-feed. Prefetch / stale completions for other modes are dropped.
    enum ReelsFeedKind: String {
        case scenes, markers, clips, previews
    }

    /// Stable identity of a Reels page-1 query (sort + saved filter + live chips + overlay).
    struct ReelsFeedSignature: Equatable {
        let kind: ReelsFeedKind
        let sortField: String
        let direction: String
        let filterId: String?
        let liveKey: String
        let performerId: String?
        let tagIds: String
        let studioId: String?
    }

    private var activeReelsFeed: ReelsFeedKind?
    private var reelsFeedSignatures: [ReelsFeedKind: ReelsFeedSignature] = [:]

    func makeReelsFeedSignature(
        kind: ReelsFeedKind,
        sortField: String,
        direction: String,
        filterId: String?,
        liveFilter: [String: Any]?,
        performerId: String?,
        tagIds: [String],
        studioId: String?
    ) -> ReelsFeedSignature {
        ReelsFeedSignature(
            kind: kind,
            sortField: sortField,
            direction: direction,
            filterId: filterId,
            liveKey: liveFilterKey(liveFilter),
            performerId: performerId,
            tagIds: tagIds.sorted().joined(separator: ","),
            studioId: studioId
        )
    }

    func rememberReelsFeedSignature(_ signature: ReelsFeedSignature) {
        reelsFeedSignatures[signature.kind] = signature
    }

    /// True when this mode already has rows that match `signature` — skip a page-1 refetch.
    func hasWarmReelsFeed(_ kind: ReelsFeedKind, signature: ReelsFeedSignature) -> Bool {
        guard reelsFeedSignatures[kind] == signature else { return false }
        switch kind {
        case .scenes: return !scenes.isEmpty && !isLoadingScenes
        case .markers: return !sceneMarkers.isEmpty && !isLoadingMarkers
        case .clips: return !clips.isEmpty && !isLoadingClips
        case .previews: return !previews.isEmpty && !isLoadingPreviews
        }
    }

    /// Drop in-flight work for every Reels feed except `kind` so a mode switch
    /// does not keep hammering Stash (old find* + stream prefetch).
    func abandonInactiveReelsFeeds(keeping kind: ReelsFeedKind) {
        activeReelsFeed = kind
        if kind != .scenes {
            scenesFetchGeneration += 1
            scenesInitialInflightKey = nil
            isLoadingScenes = false
            isLoadingMoreScenes = false
        }
        if kind != .markers {
            markersFetchGeneration += 1
            markersInitialInflightKey = nil
            isLoadingMarkers = false
            isLoading = false
        }
        if kind != .clips {
            clipsFetchGeneration += 1
            clipsInitialInflightKey = nil
            isLoadingClips = false
        }
        if kind != .previews {
            previewsFetchGeneration += 1
            previewsInitialInflightKey = nil
            isLoadingPreviews = false
            isLoadingMorePreviews = false
        }
    }

    func setActiveReelsFeed(_ kind: ReelsFeedKind?) {
        if activeReelsFeed != kind {
            }
        activeReelsFeed = kind
    }

    func forgetAllReelsFeedSignatures() {
        reelsFeedSignatures.removeAll()
        activeReelsFeed = nil
    }

    private func feedCriteriaKey(_ parts: [String?]) -> String {
        parts.map { $0 ?? "-" }.joined(separator: "|")
    }

    /// Identity of a live filter for the feed signature and the initial-fetch single-flight.
    /// Must include the values: keys alone made "no tag" (an empty `tags` criterion) and
    /// "tag X" — or tag A and tag B — the same key, so Feeds treated the new timeline as
    /// already loaded and never refetched it.
    private func liveFilterKey(_ liveFilter: [String: Any]?) -> String {
        guard let liveFilter else { return "none" }
        if JSONSerialization.isValidJSONObject(liveFilter),
           let data = try? JSONSerialization.data(withJSONObject: liveFilter, options: [.sortedKeys]),
           let json = String(data: data, encoding: .utf8) {
            return json
        }
        return liveFilter.keys.sorted().joined(separator: ",") + "#\(liveFilter.count)"
    }

    private func feedAllowsLoadMore(_ feed: String) -> Bool {
        (feedFailureStreaks[feed] ?? 0) < Self.maxFeedConsecutiveFailures
    }

    private func noteFeedFailure(_ feed: String) {
        feedFailureStreaks[feed] = (feedFailureStreaks[feed] ?? 0) + 1
        if feedFailureStreaks[feed] == Self.maxFeedConsecutiveFailures {
            AppLog.error("⚠️ Feed \(feed): \(Self.maxFeedConsecutiveFailures) consecutive page failures — pausing auto-paging")
            errorMessage = tr("hint_feed_paused_after_repeated_loading")
        }
    }

    private func resetFeedPagingState(_ feed: String) {
        feedFailureStreaks[feed] = 0
        switch feed {
        case "scenes": scenesNoProgressStreak = 0
        case "markers": markersNoProgressStreak = 0
        case "previews":
            previewsNoProgressStreak = 0
            previewsEmptyChaseCount = 0
        case "clips": clipsNoProgressStreak = 0
        default: break
        }
    }

    /// Returns true when paging should stop because the last pages added nothing new.
    private func noteFeedProgress(feed: String, addedCount: Int, isInitialLoad: Bool, markHasMore: (Bool) -> Void) {
        if isInitialLoad || addedCount > 0 {
            switch feed {
            case "scenes": scenesNoProgressStreak = 0
            case "markers": markersNoProgressStreak = 0
            case "previews": previewsNoProgressStreak = 0
            case "clips": clipsNoProgressStreak = 0
            default: break
            }
            return
        }
        let streak: Int
        switch feed {
        case "scenes": scenesNoProgressStreak += 1; streak = scenesNoProgressStreak
        case "markers": markersNoProgressStreak += 1; streak = markersNoProgressStreak
        case "previews": previewsNoProgressStreak += 1; streak = previewsNoProgressStreak
        case "clips": clipsNoProgressStreak += 1; streak = clipsNoProgressStreak
        default: streak = 0
        }
        if streak >= Self.maxFeedNoProgressPages {
            AppLog.debug("📥 Feed \(feed): \(streak) pages without new items — stopping pagination")
            markHasMore(false)
        }
    }
    #if os(tvOS)
    // tvOS has many large thumbnails on screen; smaller pages reduce memory spikes and crash risk.
    private let scenesPerPage = 12
    #else
    private let scenesPerPage = 20
    #endif
    @Published var currentSceneFilter: SavedFilter? = nil
    
    // Groups properties
    @Published var groups: [StashGroup] = []
    @Published var totalGroups: Int = 0
    @Published var isLoadingGroups = false
    @Published var isLoadingMoreGroups = false
    @Published var hasMoreGroups = true
    private var currentGroupPage = 1
    private var currentGroupSortOption: GroupSortOption = .nameAsc
    private let groupsPerPage = 20
    @Published var currentGroupFilter: SavedFilter? = nil
    /// Live criteria applied on top of `currentGroupFilter` (criteria editor).
    var currentGroupLiveFilter: [String: Any]? = nil
    private var currentGroupSearchQuery: String = ""

    // Pagination properties for markers
    @Published var sceneMarkers: [SceneMarker] = []
    @Published var totalSceneMarkers: Int = 0
    @Published var isLoadingMarkers = false
    @Published var hasMoreMarkers = true
    private var currentMarkerPage = 1
    private var currentMarkerSortOption: SceneMarkerSortOption = .createdAtDesc
    private let markersPerPage = 20
    @Published var currentMarkerFilter: SavedFilter? = nil
    private var currentMarkerSearchQuery: String = ""

    // Previews properties
    @Published var previews: [Scene] = []
    @Published var totalPreviews: Int = 0
    @Published var isLoadingPreviews = false
    @Published var isLoadingMorePreviews = false
    @Published var hasMorePreviews = true
    private var currentPreviewPage = 1
    private var currentPreviewSortOption: SceneSortOption = .dateDesc
    private let previewsPerPage = 20
    @Published var currentPreviewFilter: SavedFilter? = nil
    private var currentPreviewSearchQuery: String = ""

    func clearSearchResults() {
        scenes = []
        performers = []
        studios = []
        tags = []
        groups = []
        galleries = []
    }
    
    // Pagination properties for performers
    @Published var totalPerformers: Int = 0
    @Published var isLoadingPerformers = false
    @Published var isLoadingMorePerformers = false
    @Published var hasMorePerformers = true
    @Published var currentPerformerFilter: SavedFilter? = nil
    var currentPerformerLiveFilter: [String: Any] = [:]
    private var currentPerformerPage = 1
    private let performersPerPage = 50
    private var currentPerformerSortOption: PerformerSortOption = .nameAsc

    // Pagination properties for studios
    @Published var totalStudios: Int = 0
    @Published var isLoadingStudios = false
    @Published var isLoadingMoreStudios = false
    @Published var hasMoreStudios = true
    private var currentStudioPage = 1
    private let studiosPerPage = 500
    private var currentStudioSortOption: StudioSortOption = .nameAsc
    @Published var currentStudioFilter: SavedFilter? = nil
    var currentStudioLiveFilter: [String: Any] = [:]

    // GraphQL Fragments


    // Galleries
    @Published var galleries: [Gallery] = []
    @Published var totalGalleries: Int = 0
    @Published var isLoadingGalleries: Bool = false
    @Published var hasMoreGalleries: Bool = false
    @Published var currentGalleryPage: Int = 1
    
    // Gallery Sort Options
    enum GallerySortOption: String, CaseIterable, StashVersionedSortOption {
        case titleAsc
        case titleDesc
        case dateDesc
        case dateAsc
        case ratingDesc
        case ratingAsc
        case createdAtDesc
        case createdAtAsc
        case updatedAtDesc
        case updatedAtAsc
        case imageCountDesc
        case imageCountAsc
        case performerAgeDesc
        case performerAgeAsc
        case random

        var requiresStash032: Bool { self == .performerAgeDesc || self == .performerAgeAsc }

        var displayName: String {
            switch self {
            case .titleAsc: return tr("name_z")
            case .titleDesc: return tr("name_z_2")
            case .dateDesc: return tr("date_newest")
            case .dateAsc: return tr("date_oldest")
            case .ratingDesc: return tr("rating_high_low")
            case .ratingAsc: return tr("rating_low_high")
            case .createdAtDesc: return tr("created_newest")
            case .createdAtAsc: return tr("created_oldest")
            case .updatedAtDesc: return tr("updated_newest")
            case .updatedAtAsc: return tr("updated_oldest")
            case .imageCountDesc: return tr("image_count_high_low")
            case .imageCountAsc: return tr("image_count_low_high")
            case .performerAgeDesc: return tr("performer_age_oldest_first")
            case .performerAgeAsc: return tr("performer_age_youngest_first")
            case .random: return tr("random")
            }
        }

        var direction: String {
            switch self {
            case .titleAsc, .dateAsc, .ratingAsc, .createdAtAsc, .updatedAtAsc, .imageCountAsc, .performerAgeAsc: return "ASC"
            case .titleDesc, .dateDesc, .ratingDesc, .createdAtDesc, .updatedAtDesc, .imageCountDesc, .performerAgeDesc, .random: return "DESC"
            }
        }

        var sortField: String {
            if !isAvailableOnServer { return "date" }
            switch self {
            case .titleAsc, .titleDesc: return "title"
            case .dateDesc, .dateAsc: return "date"
            case .ratingDesc, .ratingAsc: return "rating"
            case .createdAtDesc, .createdAtAsc: return "created_at"
            case .updatedAtDesc, .updatedAtAsc: return "updated_at"
            case .imageCountDesc, .imageCountAsc: return "images_count"
            case .performerAgeDesc, .performerAgeAsc: return "performer_age"
            case .random: return "random"
            }
        }
    }
    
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
    @Published var totalImages: Int = 0
    @Published var isLoadingImages: Bool = false
    @Published var hasMoreImages: Bool = false
    @Published var currentImagePage: Int = 1
    @Published var currentImageFilter: SavedFilter? = nil
    var currentImageSortOption: ImageSortOption = .dateDesc
    var imageStaticPathFilter: Bool = false
    var imagePerformerIdFilter: String? = nil
    var currentImageLiveFilter: [String: Any] = [:]
    /// Free-text find filter (`q`) for catalog Images deep-link / search.
    var currentImageSearchQuery: String = ""

    /// Bumped on initial fetch / server reset so stale completions are ignored.
    private var imagesFetchGeneration = 0
    private var clipsFetchGeneration = 0
    private var scenesFetchGeneration = 0
    private var previewsFetchGeneration = 0
    private var markersFetchGeneration = 0
    private var performersFetchGeneration = 0
    private var studiosFetchGeneration = 0
    private var tagsFetchGeneration = 0
    private var groupsFetchGeneration = 0
    private var galleriesFetchGeneration = 0

    /// Last filter/live used for `fetchGalleryImages` (pagination keeps same criteria).
    private var galleryImagesActiveGalleryId: String = ""
    private var galleryImagesActiveFilter: SavedFilter? = nil
    private var galleryImagesActiveLive: [String: Any] = [:]

    // MARK: - StashLine: criterion overlay snapshot (performer/tags)

    private struct StashLineFrozenImagesState {
        let allImages: [StashImage]
        let currentImagePage: Int
        let totalImages: Int
        let hasMoreImages: Bool
        let currentImageSortOption: ImageSortOption
        let currentImageFilter: SavedFilter?
        let imageStaticPathFilter: Bool
        let imagePerformerIdFilter: String?
        let visiblePostId: String?
    }

    private var stashLineFrozenImages: StashLineFrozenImagesState?

    func clearStashLineFrozenSnapshot() {
        stashLineFrozenImages = nil
    }

    func takeStashLineFrozenImagesSnapshot(visiblePostId: String?) {
        stashLineFrozenImages = StashLineFrozenImagesState(
            allImages: allImages,
            currentImagePage: currentImagePage,
            totalImages: totalImages,
            hasMoreImages: hasMoreImages,
            currentImageSortOption: currentImageSortOption,
            currentImageFilter: currentImageFilter,
            imageStaticPathFilter: imageStaticPathFilter,
            imagePerformerIdFilter: imagePerformerIdFilter,
            visiblePostId: visiblePostId
        )
    }

    @discardableResult
    func restoreStashLineFrozenImagesIfAvailable() -> String? {
        guard let s = stashLineFrozenImages else { return nil }
        allImages = s.allImages
        currentImagePage = s.currentImagePage
        totalImages = s.totalImages
        hasMoreImages = s.hasMoreImages
        currentImageSortOption = s.currentImageSortOption
        currentImageFilter = s.currentImageFilter
        imageStaticPathFilter = s.imageStaticPathFilter
        imagePerformerIdFilter = s.imagePerformerIdFilter
        isLoadingImages = false
        isLoading = false
        stashLineFrozenImages = nil
        return s.visiblePostId
    }

    // Image Sort Options
    enum ImageSortOption: String, CaseIterable, StashVersionedSortOption {
        case titleAsc
        case titleDesc
        case dateDesc
        case dateAsc
        case ratingDesc
        case ratingAsc
        case createdAtDesc
        case createdAtAsc
        case updatedAtDesc
        case updatedAtAsc
        case performerAgeDesc
        case performerAgeAsc
        case random

        var requiresStash032: Bool { self == .performerAgeDesc || self == .performerAgeAsc }
        
        var displayName: String {
            switch self {
            case .titleAsc: return tr("title_z")
            case .titleDesc: return tr("title_z_2")
            case .dateDesc: return tr("date_newest")
            case .dateAsc: return tr("date_oldest")
            case .ratingDesc: return tr("rating_high_low")
            case .ratingAsc: return tr("rating_low_high")
            case .createdAtDesc: return tr("created_newest")
            case .createdAtAsc: return tr("created_oldest")
            case .updatedAtDesc: return tr("updated_newest")
            case .updatedAtAsc: return tr("updated_oldest")
            case .performerAgeDesc: return tr("performer_age_oldest_first")
            case .performerAgeAsc: return tr("performer_age_youngest_first")
            case .random: return tr("random")
            }
        }
        
        var direction: String {
            switch self {
            case .titleAsc, .dateAsc, .ratingAsc, .createdAtAsc, .updatedAtAsc, .performerAgeAsc: return "ASC"
            case .titleDesc, .dateDesc, .ratingDesc, .createdAtDesc, .updatedAtDesc, .performerAgeDesc, .random: return "DESC"
            }
        }
        
        var sortField: String {
            if !isAvailableOnServer { return "date" }
            switch self {
            case .titleAsc, .titleDesc: return "title"
            case .dateDesc, .dateAsc: return "date"
            case .ratingDesc, .ratingAsc: return "rating"
            case .createdAtDesc, .createdAtAsc: return "created_at"
            case .updatedAtDesc, .updatedAtAsc: return "updated_at"
            case .performerAgeDesc, .performerAgeAsc: return "performer_age"
            case .random: return "random"
            }
        }

        init?(graphqlField field: String, direction: String) {
            let f = field.lowercased()
            if f.hasPrefix("random") {
                self = .random
                return
            }
            let isAsc = direction.uppercased() == "ASC"
            switch f {
            case "title": self = isAsc ? .titleAsc : .titleDesc
            case "date": self = isAsc ? .dateAsc : .dateDesc
            case "performer_age": self = isAsc ? .performerAgeAsc : .performerAgeDesc
            case "rating", "rating100": self = isAsc ? .ratingAsc : .ratingDesc
            case "created_at": self = isAsc ? .createdAtAsc : .createdAtDesc
            case "updated_at": self = isAsc ? .updatedAtAsc : .updatedAtDesc
            default: return nil
            }
        }
    }

    // Performer sort options
    enum PerformerSortOption: String, CaseIterable, DisplayNameProvider {
        case random
        case nameAsc
        case nameDesc
        case sceneCountDesc
        case sceneCountAsc
        case imageCountDesc
        case imageCountAsc
        case galleryCountDesc
        case galleryCountAsc
        case birthdateDesc
        case birthdateAsc
        case updatedAtDesc
        case updatedAtAsc
        case createdAtDesc
        case createdAtAsc
        case oCountDesc
        case oCountAsc
        case ratingDesc
        case ratingAsc

        var displayName: String {
            switch self {
            case .nameAsc: return tr("name_z")
            case .nameDesc: return tr("name_z_2")
            case .sceneCountDesc: return tr("scene_count_high_low")
            case .sceneCountAsc: return tr("scene_count_low_high")
            case .imageCountDesc: return tr("image_count_high_low")
            case .imageCountAsc: return tr("image_count_low_high")
            case .galleryCountDesc: return tr("gallery_count_high_low")
            case .galleryCountAsc: return tr("gallery_count_low_high")
            case .birthdateDesc: return tr("birthday_youngest_first")
            case .birthdateAsc: return tr("birthday_oldest_first")
            case .updatedAtDesc: return tr("updated_newest_first")
            case .updatedAtAsc: return tr("updated_oldest_first")
            case .createdAtDesc: return tr("created_newest_first")
            case .createdAtAsc: return tr("created_oldest_first")
            case .oCountDesc: return tr("o_count_high_low")
            case .oCountAsc: return tr("o_count_low_high")
            case .ratingDesc: return tr("rating_high_low")
            case .ratingAsc: return tr("rating_low_high")
            case .random: return tr("random")
            }
        }

        var direction: String {
            switch self {
            case .nameAsc, .sceneCountAsc, .imageCountAsc, .galleryCountAsc, .birthdateAsc, .updatedAtAsc, .createdAtAsc, .oCountAsc, .ratingAsc: return "ASC"
            case .nameDesc, .sceneCountDesc, .imageCountDesc, .galleryCountDesc, .birthdateDesc, .updatedAtDesc, .createdAtDesc, .oCountDesc, .ratingDesc, .random: return "DESC"
            }
        }

        var sortField: String {
            switch self {
            case .nameAsc, .nameDesc: return "name"
            case .sceneCountAsc, .sceneCountDesc: return "scenes_count"
            case .imageCountAsc, .imageCountDesc: return "images_count"
            case .galleryCountAsc, .galleryCountDesc: return "galleries_count"
            case .birthdateAsc, .birthdateDesc: return "birthdate"
            case .updatedAtAsc, .updatedAtDesc: return "updated_at"
            case .createdAtAsc, .createdAtDesc: return "created_at"
            case .oCountAsc, .oCountDesc: return "o_counter"
            case .ratingAsc, .ratingDesc: return "rating"
            case .random: return "random"
            }
        }
    }

    // Studio sort options
    enum StudioSortOption: String, CaseIterable, DisplayNameProvider, StashVersionedSortOption {
        case random
        case nameAsc
        case nameDesc
        case sceneCountDesc
        case sceneCountAsc
        case updatedAtDesc
        case updatedAtAsc
        case createdAtDesc
        case createdAtAsc
        case ratingDesc
        case ratingAsc
        case performerCountDesc
        case performerCountAsc
        case galleryCountDesc
        case galleryCountAsc
        case imageCountDesc
        case imageCountAsc
        case oCounterDesc
        case oCounterAsc
        case oCounterAllDesc
        case oCounterAllAsc
        case performerCountAllDesc
        case performerCountAllAsc
        case markerCountDesc
        case markerCountAsc

        var requiresStash032: Bool {
            switch self {
            case .performerCountDesc, .performerCountAsc, .oCounterDesc, .oCounterAsc, .oCounterAllDesc, .oCounterAllAsc,
                 .performerCountAllDesc, .performerCountAllAsc, .markerCountDesc, .markerCountAsc:
                return true
            default:
                return false
            }
        }

        var displayName: String {
            switch self {
            case .nameAsc: return tr("name_z")
            case .nameDesc: return tr("name_z_2")
            case .sceneCountDesc: return tr("scene_count_high_low")
            case .sceneCountAsc: return tr("scene_count_low_high")
            case .updatedAtDesc: return tr("updated_newest_first")
            case .updatedAtAsc: return tr("updated_oldest_first")
            case .createdAtDesc: return tr("created_newest_first")
            case .createdAtAsc: return tr("created_oldest_first")
            case .ratingDesc: return tr("rating_high_low")
            case .ratingAsc: return tr("rating_low_high")
            case .performerCountDesc: return tr("performer_count_high_low")
            case .performerCountAsc: return tr("performer_count_low_high")
            case .galleryCountDesc: return tr("gallery_count_high_low")
            case .galleryCountAsc: return tr("gallery_count_low_high")
            case .imageCountDesc: return tr("image_count_high_low")
            case .imageCountAsc: return tr("image_count_low_high")
            case .oCounterDesc: return tr("o_count_high_low")
            case .oCounterAsc: return tr("o_count_low_high")
            case .oCounterAllDesc: return tr("o_count_incl_sub_studios_high")
            case .oCounterAllAsc: return tr("o_count_incl_sub_studios_low")
            case .performerCountAllDesc: return tr("performer_count_incl_sub_studios_high")
            case .performerCountAllAsc: return tr("performer_count_incl_sub_studios_low")
            case .markerCountDesc: return tr("marker_count_high_low")
            case .markerCountAsc: return tr("marker_count_low_high")
            case .random: return tr("random")
            }
        }

        var direction: String {
            switch self {
            case .nameAsc, .sceneCountAsc, .updatedAtAsc, .createdAtAsc, .ratingAsc, .performerCountAsc, .galleryCountAsc, .imageCountAsc, .oCounterAsc, .oCounterAllAsc, .performerCountAllAsc, .markerCountAsc: return "ASC"
            case .nameDesc, .sceneCountDesc, .updatedAtDesc, .createdAtDesc, .ratingDesc, .performerCountDesc, .galleryCountDesc, .imageCountDesc, .oCounterDesc, .oCounterAllDesc, .performerCountAllDesc, .markerCountDesc, .random: return "DESC"
            }
        }

        var sortField: String {
            if !isAvailableOnServer { return "name" }
            switch self {
            case .nameAsc, .nameDesc: return "name"
            case .sceneCountAsc, .sceneCountDesc: return "scenes_count"
            case .updatedAtAsc, .updatedAtDesc: return "updated_at"
            case .createdAtAsc, .createdAtDesc: return "created_at"
            case .ratingAsc, .ratingDesc: return "rating"
            case .performerCountAsc, .performerCountDesc: return "performer_count"
            case .galleryCountAsc, .galleryCountDesc: return "galleries_count"
            case .imageCountAsc, .imageCountDesc: return "images_count"
            case .oCounterDesc, .oCounterAsc: return "o_counter"
            case .oCounterAllDesc, .oCounterAllAsc: return "o_counter_all"
            case .performerCountAllDesc, .performerCountAllAsc: return "performer_count_all"
            case .markerCountDesc, .markerCountAsc: return "scene_markers_count"
            case .random: return "random"
            }
        }
    }

    // Scene sort options
    enum SceneSortOption: String, CaseIterable, DisplayNameProvider, StashVersionedSortOption {
        // ... (existing cases)
        case random
        /// stashy+ For You picks (`SceneRecommendationEngine`), up to 25; reads like any other sort.
        case forYou
        case dateDesc
        case dateAsc
        case productionDateDesc
        case productionDateAsc
        case createdAtDesc
        case createdAtAsc
        case titleAsc
        case titleDesc
        case durationDesc
        case durationAsc
        case lastPlayedAtDesc
        case lastPlayedAtAsc
        case playCountDesc
        case playCountAsc
        case playDurationDesc
        case playDurationAsc
        case oCounterDesc
        case oCounterAsc
        case ratingDesc
        case ratingAsc
        /// Position inside a group (Stash `group_scene_number`); only offered on a group's scenes.
        case sceneNumberAsc
        case sceneNumberDesc

        /// Every option that works on any scene list — not the group-only scene number, and not For
        /// You, which only the Scenes list answers (Home rows and Feeds fetch on their own).
        static var generalCases: [SceneSortOption] { availableCases.filter { !$0.isGroupOnly && $0 != .forYou } }
        /// For You only while stashy+ and the For You switch are on.
        static var availableCases: [SceneSortOption] {
            allCases.filter { $0.isAvailableOnServer && ($0 != .forYou || isForYouAvailable) }
        }
        static var isForYouAvailable: Bool {
            #if os(tvOS)
            return false
            #else
            return StashyPlusManager.isUnlockedNow && SceneRecommendationEngine.isFeatureOnNow
            #endif
        }
        var requiresStash032: Bool { self == .productionDateDesc || self == .productionDateAsc }
        var isGroupOnly: Bool { self == .sceneNumberAsc || self == .sceneNumberDesc }

        var displayName: String {
            switch self {
            case .dateDesc: return tr("date_newest_first")
            case .dateAsc: return tr("date_oldest_first")
            case .productionDateDesc: return tr("production_date_newest_first")
            case .productionDateAsc: return tr("production_date_oldest_first")
            case .createdAtDesc: return tr("created_newest_first")
            case .createdAtAsc: return tr("created_oldest_first")
            case .titleAsc: return tr("title_z")
            case .titleDesc: return tr("title_z_2")
            case .durationDesc: return tr("duration_longest_first")
            case .durationAsc: return tr("duration_shortest_first")
            case .lastPlayedAtDesc: return tr("last_played_newest_first")
            case .lastPlayedAtAsc: return tr("last_played_oldest_first")
            case .playCountDesc: return tr("most_viewed")
            case .playCountAsc: return tr("least_viewed")
            case .playDurationDesc: return tr("watch_time_high_low")
            case .playDurationAsc: return tr("watch_time_low_high")
            case .oCounterDesc: return tr("counter_high_low")
            case .oCounterAsc: return tr("counter_low_high")
            case .ratingDesc: return tr("rating_high_low")
            case .ratingAsc: return tr("rating_low_high")
            case .random: return tr("random")
            case .forYou: return tr("for_you")
            case .sceneNumberAsc: return tr("scene_no_ascending")
            case .sceneNumberDesc: return tr("scene_no_descending")
            }
        }

        var direction: String {
            switch self {
            case .productionDateDesc: return "DESC"
            case .productionDateAsc: return "ASC"
            case .dateDesc, .createdAtDesc, .durationDesc, .lastPlayedAtDesc, .playCountDesc, .playDurationDesc, .oCounterDesc, .ratingDesc, .random, .forYou: return "DESC"
            case .dateAsc, .createdAtAsc, .titleAsc, .durationAsc, .lastPlayedAtAsc, .playCountAsc, .playDurationAsc, .oCounterAsc, .ratingAsc: return "ASC"
            case .titleDesc, .sceneNumberDesc: return "DESC"
            case .sceneNumberAsc: return "ASC"
            }
        }

        var sortField: String {
            if !isAvailableOnServer { return "date" }
            switch self {
            case .dateDesc, .dateAsc: return "date"
            case .productionDateDesc, .productionDateAsc: return "production_date"
            case .createdAtDesc, .createdAtAsc: return "created_at"
            case .titleAsc, .titleDesc: return "title"
            case .durationDesc, .durationAsc: return "duration"
            case .lastPlayedAtDesc, .lastPlayedAtAsc: return "last_played_at"
            case .playCountDesc, .playCountAsc: return "play_count"
            case .playDurationDesc, .playDurationAsc: return "play_duration"
            case .oCounterDesc, .oCounterAsc: return "o_counter"
            case .ratingDesc, .ratingAsc: return "rating"
            case .random: return "random"
            // Never reaches the server from the Scenes list (`loadScenesPage` answers it); any
            // other place that sends it gets random order.
            case .forYou: return "random"
            case .sceneNumberAsc, .sceneNumberDesc: return "group_scene_number"
            }
        }

        init?(graphqlField field: String, direction: String) {
            let f = field.lowercased()
            if f.hasPrefix("random") {
                self = .random
                return
            }
            let isAsc = direction.uppercased() == "ASC"
            switch f {
            case "date": self = isAsc ? .dateAsc : .dateDesc
            case "production_date": self = isAsc ? .productionDateAsc : .productionDateDesc
            case "created_at": self = isAsc ? .createdAtAsc : .createdAtDesc
            case "title": self = isAsc ? .titleAsc : .titleDesc
            case "duration": self = isAsc ? .durationAsc : .durationDesc
            case "last_played_at": self = isAsc ? .lastPlayedAtAsc : .lastPlayedAtDesc
            case "play_count": self = isAsc ? .playCountAsc : .playCountDesc
            case "play_duration": self = isAsc ? .playDurationAsc : .playDurationDesc
            case "o_counter": self = isAsc ? .oCounterAsc : .oCounterDesc
            case "rating", "rating100": self = isAsc ? .ratingAsc : .ratingDesc
            case "group_scene_number", "movie_scene_number": self = isAsc ? .sceneNumberAsc : .sceneNumberDesc
            default: return nil
            }
        }
    }

    // Marker sort options
    enum SceneMarkerSortOption: String, CaseIterable {
        case random
        case createdAtDesc
        case createdAtAsc
        case updatedAtDesc
        case updatedAtAsc
        case titleAsc
        case titleDesc
        case secondsAsc
        case secondsDesc

        var displayName: String {
            switch self {
            case .createdAtDesc: return tr("created_newest_first")
            case .createdAtAsc: return tr("created_oldest_first")
            case .updatedAtDesc: return tr("updated_newest_first")
            case .updatedAtAsc: return tr("updated_oldest_first")
            case .titleAsc: return tr("title_z")
            case .titleDesc: return tr("title_z_2")
            case .secondsAsc: return tr("time_start")
            case .secondsDesc: return tr("time_end")
            case .random: return tr("random")
            }
        }

        var direction: String {
            switch self {
            case .createdAtDesc, .updatedAtDesc, .titleDesc, .secondsDesc, .random: return "DESC"
            case .createdAtAsc, .updatedAtAsc, .titleAsc, .secondsAsc: return "ASC"
            }
        }

        var sortField: String {
            switch self {
            case .createdAtDesc, .createdAtAsc: return "created_at"
            case .updatedAtDesc, .updatedAtAsc: return "updated_at"
            case .titleAsc, .titleDesc: return "title"
            case .secondsAsc, .secondsDesc: return "seconds"
            case .random: return "random"
            }
        }
    }

    // Tag sort options
    enum TagSortOption: String, CaseIterable, DisplayNameProvider {
        case random
        case nameAsc
        case nameDesc
        case sceneCountDesc
        case sceneCountAsc
        case imageCountDesc
        case imageCountAsc
        case galleryCountDesc
        case galleryCountAsc
        case markerCountDesc
        case markerCountAsc
        case performerCountDesc
        case performerCountAsc
        case updatedAtDesc
        case updatedAtAsc
        case createdAtDesc
        case createdAtAsc

        var displayName: String {
            switch self {
            case .nameAsc: return tr("name_z")
            case .nameDesc: return tr("name_z_2")
            case .sceneCountDesc: return tr("scene_count_high_low")
            case .sceneCountAsc: return tr("scene_count_low_high")
            case .imageCountDesc: return tr("image_count_high_low")
            case .imageCountAsc: return tr("image_count_low_high")
            case .galleryCountDesc: return tr("gallery_count_high_low")
            case .galleryCountAsc: return tr("gallery_count_low_high")
            case .markerCountDesc: return tr("marker_count_high_low")
            case .markerCountAsc: return tr("marker_count_low_high")
            case .performerCountDesc: return tr("performer_count_high_low")
            case .performerCountAsc: return tr("performer_count_low_high")
            case .updatedAtDesc: return tr("updated_newest_first")
            case .updatedAtAsc: return tr("updated_oldest_first")
            case .createdAtDesc: return tr("created_newest_first")
            case .createdAtAsc: return tr("created_oldest_first")
            case .random: return tr("random")
            }
        }

        var direction: String {
            switch self {
            case .nameAsc, .sceneCountAsc, .imageCountAsc, .galleryCountAsc, .markerCountAsc, .performerCountAsc, .updatedAtAsc, .createdAtAsc: return "ASC"
            case .nameDesc, .sceneCountDesc, .imageCountDesc, .galleryCountDesc, .markerCountDesc, .performerCountDesc, .updatedAtDesc, .createdAtDesc, .random: return "DESC"
            }
        }

        var sortField: String {
            switch self {
            case .nameAsc, .nameDesc: return "name"
            case .sceneCountAsc, .sceneCountDesc: return "scenes_count"
            case .imageCountAsc, .imageCountDesc: return "images_count"
            case .galleryCountAsc, .galleryCountDesc: return "galleries_count"
            case .markerCountAsc, .markerCountDesc: return "scene_markers_count"
            case .performerCountAsc, .performerCountDesc: return "performers_count"
            case .updatedAtAsc, .updatedAtDesc: return "updated_at"
            case .createdAtAsc, .createdAtDesc: return "created_at"
            case .random: return "random"
            }
        }
    }

    enum GroupSortOption: String, CaseIterable, DisplayNameProvider {
        case random
        case nameAsc
        case nameDesc
        case sceneCountDesc
        case sceneCountAsc
        case galleryCountDesc
        case galleryCountAsc
        case performerCountDesc
        case performerCountAsc
        case dateDesc
        case dateAsc
        case ratingDesc
        case ratingAsc
        case updatedAtDesc
        case updatedAtAsc
        case createdAtDesc
        case createdAtAsc

        var displayName: String {
            switch self {
            case .nameAsc: return tr("name_z")
            case .nameDesc: return tr("name_z_2")
            case .sceneCountDesc: return tr("scene_count_high_low")
            case .sceneCountAsc: return tr("scene_count_low_high")
            case .galleryCountDesc: return tr("gallery_count_high_low")
            case .galleryCountAsc: return tr("gallery_count_low_high")
            case .performerCountDesc: return tr("performer_count_high_low")
            case .performerCountAsc: return tr("performer_count_low_high")
            case .dateDesc: return tr("date_newest_first")
            case .dateAsc: return tr("date_oldest_first")
            case .ratingDesc: return tr("rating_high_low")
            case .ratingAsc: return tr("rating_low_high")
            case .updatedAtDesc: return tr("updated_newest_first")
            case .updatedAtAsc: return tr("updated_oldest_first")
            case .createdAtDesc: return tr("created_newest_first")
            case .createdAtAsc: return tr("created_oldest_first")
            case .random: return tr("random")
            }
        }

        var direction: String {
            switch self {
            case .nameAsc, .sceneCountAsc, .galleryCountAsc, .performerCountAsc, .dateAsc, .ratingAsc, .updatedAtAsc, .createdAtAsc: return "ASC"
            case .nameDesc, .sceneCountDesc, .galleryCountDesc, .performerCountDesc, .dateDesc, .ratingDesc, .updatedAtDesc, .createdAtDesc, .random: return "DESC"
            }
        }

        var sortField: String {
            switch self {
            case .nameAsc, .nameDesc: return "name"
            case .sceneCountAsc, .sceneCountDesc: return "scenes_count"
            case .galleryCountAsc, .galleryCountDesc: return "galleries_count"
            case .performerCountAsc, .performerCountDesc: return "performer_count"
            case .dateAsc, .dateDesc: return "date"
            case .ratingAsc, .ratingDesc: return "rating"
            case .updatedAtAsc, .updatedAtDesc: return "updated_at"
            case .createdAtAsc, .createdAtDesc: return "created_at"
            case .random: return "random"
            }
        }
    }

    // Detail View: Group Scenes
    @Published var groupScenes: [Scene] = []
    @Published var totalGroupScenes: Int = 0
    @Published var isLoadingGroupScenes = false
    @Published var hasMoreGroupScenes = true
    private var currentGroupScenePage = 1
    private let groupDetailPerPage = 20
    private var currentGroupDetailFilter: SavedFilter? = nil
    private var currentGroupSceneSortOption: SceneSortOption = .dateDesc
    private var currentGroupSceneSearchQuery: String = ""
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
    private var currentPerformerGalleryPage = 1
    private var currentGroupGalleryPage = 1
    private var currentPerformerGallerySortOption: GallerySortOption = .dateDesc
    private var currentGroupGallerySortOption: GallerySortOption = .dateDesc
    private var currentPerformerGalleryFilter: SavedFilter?
    private var currentPerformerGalleryLive: [String: Any] = [:]
    private var currentGroupGalleryFilter: SavedFilter?
    private var currentGroupGalleryLive: [String: Any] = [:]
    @Published var totalPerformerGalleries: Int = 0
    @Published var totalGroupGalleries: Int = 0
    // Detail View: Studio Galleries
    @Published var studioGalleries: [Gallery] = []
    @Published var totalStudioGalleries: Int = 0
    @Published var isLoadingStudioGalleries: Bool = false
    @Published var isLoadingMoreStudioGalleries: Bool = false
    @Published var hasMoreStudioGalleries: Bool = false
    @Published var currentStudioGalleryPage: Int = 1
    private var currentStudioGallerySortOption: GallerySortOption = .dateDesc
    private var currentStudioGalleryFilter: SavedFilter?
    private var currentStudioGalleryLive: [String: Any] = [:]

    // Performer scenes
    @Published var performerScenes: [Scene] = []
    @Published var totalPerformerScenes: Int = 0
    @Published var isLoadingPerformerScenes = false
    @Published var hasMorePerformerScenes = true
    /// Wird nach dem ersten abgeschlossenen `fetchPerformerScenes` (Seite 1) gesetzt — Tab-/Header-Zahlen sollen nicht ewig veraltetes `Performer.sceneCount` aus der Listenkarte mischen, sonst bleibt die leere `ScenesView` aktiv und triggert Endlosschleifen über `onChange(savedFilters)`.
    @Published var performerDetailScenesInitialFetchCompleted = false
    private var currentPerformerScenePage = 1
    private var currentPerformerSceneSortOption: SceneSortOption = .dateDesc
    private var currentPerformerDetailFilter: SavedFilter? = nil
    private var currentPerformerSceneSearchQuery: String = ""
    /// Live scene criteria merged into performer-detail fetches; pagination reuses this until the next initial load.
    var currentPerformerDetailSceneLiveFilter: [String: Any] = [:]
    

    // Studio scenes
    @Published var studioScenes: [Scene] = []
    @Published var totalStudioScenes: Int = 0
    @Published var isLoadingStudioScenes = false
    @Published var hasMoreStudioScenes = true
    private var currentStudioScenePage = 1
    private var currentStudioSceneSortOption: SceneSortOption = .dateDesc
    private var currentStudioDetailFilter: SavedFilter? = nil
    private var currentStudioSceneSearchQuery: String = ""
    var currentStudioDetailSceneLiveFilter: [String: Any] = [:]
    
    // Tag Scenes
    @Published var tagScenes: [Scene] = []
    @Published var totalTagScenes: Int = 0
    @Published var isLoadingTagScenes = false
    @Published var hasMoreTagScenes = true
    private var currentTagScenePage = 1
    private var currentTagSceneSortOption: SceneSortOption = .dateDesc
    private var currentTagDetailFilter: SavedFilter? = nil
    private var currentTagSceneSearchQuery: String = ""
    var currentTagDetailSceneLiveFilter: [String: Any] = [:]

    /// True when tag-detail scene fetches include criteria beyond the tag scope (saved filter, live filter, or search).
    var isTagDetailSceneListConstrained: Bool {
        if currentTagDetailFilter != nil { return true }
        if !currentTagDetailSceneLiveFilter.isEmpty { return true }
        if !currentTagSceneSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        return false
    }

    /// True when performer-detail scene fetches include criteria beyond the performer scope.
    var isPerformerDetailSceneListConstrained: Bool {
        if currentPerformerDetailFilter != nil { return true }
        if !currentPerformerDetailSceneLiveFilter.isEmpty { return true }
        if !currentPerformerSceneSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        return false
    }

    /// True when studio-detail scene fetches include criteria beyond the studio scope.
    var isStudioDetailSceneListConstrained: Bool {
        if currentStudioDetailFilter != nil { return true }
        if !currentStudioDetailSceneLiveFilter.isEmpty { return true }
        if !currentStudioSceneSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        return false
    }
    
    @Published var tagGalleries: [Gallery] = []
    @Published var totalTagGalleries: Int = 0
    @Published var isLoadingTagGalleries = false
    @Published var isLoadingMoreTagGalleries = false
    @Published var hasMoreTagGalleries = true
    private var currentTagGalleryPage = 1
    private var currentTagGallerySortOption: GallerySortOption = .dateDesc
    private var currentTagGalleryFilter: SavedFilter?
    private var currentTagGalleryLive: [String: Any] = [:]

    private var cancellables = Set<AnyCancellable>()
    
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
        totalImages = 0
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
        performersFetchGeneration += 1
        studiosFetchGeneration += 1
        tagsFetchGeneration += 1
        groupsFetchGeneration += 1
        galleriesFetchGeneration += 1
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
    
    // MARK: - In-Place Scene Updates (without full reload)
    
    /// Updates a scene in all lists (scenes, homeRowScenes) without reloading
    func updateSceneInPlace(_ updatedScene: Scene) {
        // Update main scenes list
        if let index = scenes.firstIndex(where: { $0.id == updatedScene.id }) {
            scenes[index] = updatedScene
        }
        
        // Update home row caches
        for (rowType, rowScenes) in homeRowScenes {
            if let index = rowScenes.firstIndex(where: { $0.id == updatedScene.id }) {
                homeRowScenes[rowType]?[index] = updatedScene
            }
        }
    }
    
    /// Removes a scene from all lists without reloading
    func removeScene(id: String) {
        scenes.removeAll { $0.id == id }
        totalScenes = max(0, totalScenes - 1)

        // Remove from performer/studio scenes
        if performerScenes.contains(where: { $0.id == id }) {
            performerScenes.removeAll { $0.id == id }
            totalPerformerScenes = max(0, totalPerformerScenes - 1)
        }
        if studioScenes.contains(where: { $0.id == id }) {
            studioScenes.removeAll { $0.id == id }
            totalStudioScenes = max(0, totalStudioScenes - 1)
        }
        if tagScenes.contains(where: { $0.id == id }) {
            tagScenes.removeAll { $0.id == id }
            totalTagScenes = max(0, totalTagScenes - 1)
        }
        if groupScenes.contains(where: { $0.id == id }) {
            groupScenes.removeAll { $0.id == id }
            totalGroupScenes = max(0, totalGroupScenes - 1)
        }

        // Remove from home row caches
        for rowType in homeRowScenes.keys {
            homeRowScenes[rowType]?.removeAll { $0.id == id }
        }
    }

    /// Updates tag image path / updatedAt in the catalog tag list after a tag image mutation.
    func patchTagImageInLists(tagId: String, newImagePath: String, updatedAt: String?) {
        guard let idx = tags.firstIndex(where: { $0.id == tagId }) else { return }
        tags[idx].imagePath = newImagePath
        if let updatedAt { tags[idx].updatedAt = updatedAt }
    }

    /// Busts scene cover URLs in catalog lists after a cover mutation.
    func patchSceneCoverInLists(sceneId: String, updatedAt: String) {
        func patched(_ list: [Scene]) -> [Scene] {
            guard let idx = list.firstIndex(where: { $0.id == sceneId }) else { return list }
            guard list[idx].updatedAt != updatedAt else { return list }
            var copy = list
            copy[idx] = copy[idx].withUpdatedAt(updatedAt)
            return copy
        }
        let nextScenes = patched(scenes)
        if nextScenes != scenes { scenes = nextScenes }
        let nextPerformer = patched(performerScenes)
        if nextPerformer != performerScenes { performerScenes = nextPerformer }
        let nextStudio = patched(studioScenes)
        if nextStudio != studioScenes { studioScenes = nextStudio }
        let nextTag = patched(tagScenes)
        if nextTag != tagScenes { tagScenes = nextTag }
        let nextGroup = patched(groupScenes)
        if nextGroup != groupScenes { groupScenes = nextGroup }
        for key in homeRowScenes.keys {
            let current = homeRowScenes[key] ?? []
            let next = patched(current)
            if next != current { homeRowScenes[key] = next }
        }
    }

    /// Updates performer profile image path across in-memory lists after a gallery/image mutation.
    func patchPerformerImageInLists(performerId: String, newImagePath: String) {
        for key in homeRowPerformers.keys {
            guard var row = homeRowPerformers[key] else { continue }
            if let idx = row.firstIndex(where: { $0.id == performerId }) {
                var p = row[idx]
                p.imagePath = newImagePath
                row[idx] = p
                homeRowPerformers[key] = row
            }
        }
        if let idx = performers.firstIndex(where: { $0.id == performerId }) {
            var p = performers[idx]
            p.imagePath = newImagePath
            performers[idx] = p
        }

        var images = allImages
        var didChangeImages = false
        for i in images.indices {
            guard var mutablePerformers = images[i].performers,
                  let pIndex = mutablePerformers.firstIndex(where: { $0.id == performerId }) else { continue }
            mutablePerformers[pIndex].image_path = newImagePath
            images[i].performers = mutablePerformers
            didChangeImages = true
        }
        if didChangeImages {
            allImages = images
        }

        var updatedGalleries = galleries
        var didChangeGalleries = false
        for i in updatedGalleries.indices {
            guard var mutablePerformers = updatedGalleries[i].performers,
                  let pIndex = mutablePerformers.firstIndex(where: { $0.id == performerId }) else { continue }
            mutablePerformers[pIndex].image_path = newImagePath
            updatedGalleries[i].performers = mutablePerformers
            didChangeGalleries = true
        }
        if didChangeGalleries {
            galleries = updatedGalleries
        }
    }

    /// Removes an image from all lists without reloading
    func removeImage(id: String) {
        allImages.removeAll { $0.id == id }
        totalImages = max(0, totalImages - 1)

        // Remove from gallery images
        galleryImages.removeAll { $0.id == id }
        totalGalleryImages = max(0, totalGalleryImages - 1)

        clips.removeAll { $0.id == id }
        totalClips = max(0, totalClips - 1)
    }

    func imageInLists(id: String) -> StashImage? {
        allImages.first(where: { $0.id == id })
            ?? galleryImages.first(where: { $0.id == id })
            ?? detailImages.first(where: { $0.id == id })
            ?? clips.first(where: { $0.id == id })
    }

    /// Live-listener: patch `rating100` across in-memory image lists (FullScreen / feed sync).
    func patchImageRatingInLists(imageId: String, rating100: Int?) {
        func patch(_ list: inout [StashImage]) -> Bool {
            guard let idx = list.firstIndex(where: { $0.id == imageId }) else { return false }
            guard list[idx].rating100 != rating100 else { return false }
            list[idx] = list[idx].withRating(rating100)
            return true
        }
        _ = patch(&allImages)
        _ = patch(&galleryImages)
        _ = patch(&detailImages)
        _ = patch(&clips)
    }

    /// Live-listener: patch `o_counter` across in-memory image lists (FullScreen / feed sync).
    func patchImageOCounterInLists(imageId: String, oCounter: Int) {
        func patch(_ list: inout [StashImage]) -> Bool {
            guard let idx = list.firstIndex(where: { $0.id == imageId }) else { return false }
            guard list[idx].o_counter != oCounter else { return false }
            list[idx] = list[idx].withOCounter(oCounter)
            return true
        }
        _ = patch(&allImages)
        _ = patch(&galleryImages)
        _ = patch(&detailImages)
        _ = patch(&clips)
    }

    /// Live-listener: patch `o_counter` across in-memory scene lists.
    /// A bulk tag action touched many items at once; add the tag to every one of them
    /// that is currently in memory.
    func patchBulkAppliedTag(_ tag: Tag, imageIds: Set<String>, sceneIds: Set<String>) {
        guard !imageIds.isEmpty || !sceneIds.isEmpty else { return }

        func patchImages(_ list: inout [StashImage]) {
            for index in list.indices where imageIds.contains(list[index].id) {
                let tags = list[index].tags ?? []
                guard !tags.contains(where: { $0.id == tag.id }) else { continue }
                list[index] = list[index].withTags(tags + [tag])
            }
        }
        func patchScenes(_ list: inout [Scene]) {
            for index in list.indices where sceneIds.contains(list[index].id) {
                let tags = list[index].tags ?? []
                guard !tags.contains(where: { $0.id == tag.id }) else { continue }
                list[index] = list[index].withTags(tags + [tag])
            }
        }

        patchImages(&clips)
        patchImages(&allImages)
        patchImages(&detailImages)
        patchScenes(&scenes)
        patchScenes(&previews)
    }

    /// Same for scene lists — Feeds (Scenes/Previews) and any pushed scene list.
    func patchSceneTagsInLists(sceneId: String, tags: [Tag]) {
        func patch(_ list: inout [Scene]) {
            guard let index = list.firstIndex(where: { $0.id == sceneId }) else { return }
            list[index] = list[index].withTags(tags)
        }
        patch(&scenes)
        patch(&previews)
    }

    /// Markers carry their own tags; the primary tag is untouched by this path.
    func patchMarkerTagsInLists(markerId: String, tags: [Tag]) {
        guard let index = sceneMarkers.firstIndex(where: { $0.id == markerId }) else { return }
        let marker = sceneMarkers[index]
        let primaryId = marker.primaryTag?.id
        sceneMarkers[index] = marker.withTags(tags.filter { $0.id != primaryId })
    }

    /// Keeps image lists in sync after a tag change (AI Tags accept, tag editor, …)
    /// without refetching a whole feed.
    func patchImageTagsInLists(imageId: String, tags: [Tag]) {
        func patch(_ list: inout [StashImage]) {
            guard let index = list.firstIndex(where: { $0.id == imageId }) else { return }
            list[index] = list[index].withTags(tags)
        }
        patch(&clips)
        patch(&allImages)
        patch(&detailImages)
    }

    /// Keeps every image list in sync after the performer editor saved an image.
    func patchImagePerformersInLists(imageId: String, performers: [GalleryPerformer]) {
        func patch(_ list: inout [StashImage]) {
            guard let index = list.firstIndex(where: { $0.id == imageId }),
                  list[index].performers != performers else { return }
            list[index].performers = performers
        }
        patch(&clips)
        patch(&allImages)
        patch(&detailImages)
        patch(&galleryImages)
    }

    func patchSceneOCounterInLists(sceneId: String, oCounter: Int) {
        func patch(_ list: inout [Scene]) {
            guard let idx = list.firstIndex(where: { $0.id == sceneId }) else { return }
            guard list[idx].oCounter != oCounter else { return }
            list[idx] = list[idx].withOCounter(oCounter)
        }
        patch(&scenes)
        patch(&performerScenes)
        patch(&studioScenes)
        patch(&tagScenes)
        patch(&groupScenes)
        for (rowType, rowScenes) in homeRowScenes {
            var copy = rowScenes
            patch(&copy)
            homeRowScenes[rowType] = copy
        }
    }

    /// Live-listener: merge title / details / studio / performers / tags / groups / rating
    /// from Scene Detail onto list stubs without replacing files, paths, or play stats.
    func mergeSceneListMetadata(_ updatedScene: Scene) {
        func patched(_ list: [Scene]) -> [Scene] {
            guard let idx = list.firstIndex(where: { $0.id == updatedScene.id }) else { return list }
            let merged = list[idx].mergingListMetadata(from: updatedScene)
            guard merged != list[idx] else { return list }
            var copy = list
            copy[idx] = merged
            return copy
        }
        let nextScenes = patched(scenes)
        if nextScenes != scenes { scenes = nextScenes }
        let nextPerformer = patched(performerScenes)
        if nextPerformer != performerScenes { performerScenes = nextPerformer }
        let nextStudio = patched(studioScenes)
        if nextStudio != studioScenes { studioScenes = nextStudio }
        let nextTag = patched(tagScenes)
        if nextTag != tagScenes { tagScenes = nextTag }
        let nextGroup = patched(groupScenes)
        if nextGroup != groupScenes { groupScenes = nextGroup }
        for rowType in homeRowScenes.keys {
            let current = homeRowScenes[rowType] ?? []
            let next = patched(current)
            if next != current { homeRowScenes[rowType] = next }
        }
    }

    /// Updates just the resume time of a scene in place
    func updateSceneResumeTime(id: String, newResumeTime: Double) {
        // Update main scenes list
        if let index = scenes.firstIndex(where: { $0.id == id }) {
            var updated = scenes[index]
            updated = updated.withResumeTime(newResumeTime)
            scenes[index] = updated
        }
        
        // Update performer scenes
        if let index = performerScenes.firstIndex(where: { $0.id == id }) {
            var updated = performerScenes[index]
            updated = updated.withResumeTime(newResumeTime)
            performerScenes[index] = updated
        }
        
        // Update studio scenes
        if let index = studioScenes.firstIndex(where: { $0.id == id }) {
            var updated = studioScenes[index]
            updated = updated.withResumeTime(newResumeTime)
            studioScenes[index] = updated
        }

        // Update tag scenes
        if let index = tagScenes.firstIndex(where: { $0.id == id }) {
            var updated = tagScenes[index]
            updated = updated.withResumeTime(newResumeTime)
            tagScenes[index] = updated
        }

        // Update group scenes
        if let index = groupScenes.firstIndex(where: { $0.id == id }) {
            var updated = groupScenes[index]
            updated = updated.withResumeTime(newResumeTime)
            groupScenes[index] = updated
        }
        
        // Update home row caches
        for (rowType, rowScenes) in homeRowScenes {
            if let index = rowScenes.firstIndex(where: { $0.id == id }) {
                // Safe access using local copy 'rowScenes' instead of force unwrapping dictionary again
                var updated = rowScenes[index]
                updated = updated.withResumeTime(newResumeTime)
                homeRowScenes[rowType]?[index] = updated
            }
        }
    }

    /// Increments playCount of a scene in place (used by SceneDetailView playback).
    func incrementScenePlayCount(id: String, by delta: Int = 1) {
        // Positive bumps are playback credit; no credit while activity tracking is off.
        if delta > 0, !TabManager.tracksActivity(for: id) { return }
        func bumped(_ current: Int?) -> Int {
            max(0, (current ?? 0) + delta)
        }

        if let index = scenes.firstIndex(where: { $0.id == id }) {
            let s = scenes[index]
            scenes[index] = s.withPlayCount(bumped(s.playCount))
        }
        if let index = performerScenes.firstIndex(where: { $0.id == id }) {
            let s = performerScenes[index]
            performerScenes[index] = s.withPlayCount(bumped(s.playCount))
        }
        if let index = studioScenes.firstIndex(where: { $0.id == id }) {
            let s = studioScenes[index]
            studioScenes[index] = s.withPlayCount(bumped(s.playCount))
        }
        if let index = tagScenes.firstIndex(where: { $0.id == id }) {
            let s = tagScenes[index]
            tagScenes[index] = s.withPlayCount(bumped(s.playCount))
        }
        if let index = groupScenes.firstIndex(where: { $0.id == id }) {
            let s = groupScenes[index]
            groupScenes[index] = s.withPlayCount(bumped(s.playCount))
        }
        for (rowType, rowScenes) in homeRowScenes {
            if let index = rowScenes.firstIndex(where: { $0.id == id }) {
                let s = rowScenes[index]
                homeRowScenes[rowType]?[index] = s.withPlayCount(bumped(s.playCount))
            }
        }
    }

    /// Fetch all saved filters
    func fetchSavedFilters(completion: ((Bool) -> Void)? = nil) {
        if isFetchingFilters { 
            completion?(false)
            return 
        }
        isFetchingFilters = true
        isLoadingSavedFilters = true
        
        let query = GraphQLQueries.findSavedFiltersQuery
        
        // Use execute with variables: nil to send the raw JSON body, same as performGraphQLQuery does
        GraphQLClient.shared.execute(query: query, variables: nil) { [weak self] (result: Result<SavedFiltersResponse, GraphQLNetworkError>) in
            guard let self = self else { return }
            Task { @MainActor in
                self.isLoadingSavedFilters = false
                self.isFetchingFilters = false
                switch result {
                case .success(let response):
                    self.savedFiltersSettled = true
                    if let findResult = response.data?.findSavedFilters {
                        self.savedFilters = Dictionary(findResult.map { ($0.id, $0) }, uniquingKeysWith: { (first, second) in second })
                        AppLog.debug("✅ Fetched \(findResult.count) saved filters")
                        completion?(true)
                    } else {
                        AppLog.error("⚠️ Saved filters query successful but data is missing")
                        completion?(false)
                    }
                case .failure(let error):
                    if self.isCancellation(error) {
                        completion?(false)
                        return
                    }
                    self.savedFiltersSettled = true
                    AppLog.error("❌ Error fetching saved filters: \(error.localizedDescription)")
                    self.errorMessage = tr("error_load_filters_arg", error.localizedDescription)
                    completion?(false)
                }
            }
        }
    }

    /// Merges a base scene saved filter with live chip criteria (same rules as `findScenes`).
    /// Sanitize the base first so an empty UI `c` tags-criterion cannot overwrite live tags.
    /// - Parameter previousLive: the chip fragment stored on the filter being overwritten. Keys that
    ///   were chips last time but are absent now are the ones the user set back to "Any"; anything
    ///   else in the base filter came from the advanced editor and must survive.
    func mergedSceneObjectFilterForSave(
        base: SavedFilter?,
        live: [String: Any],
        previousLive: [String: Any] = [:],
        isMarker: Bool = false
    ) -> [String: Any] {
        var merged: [String: Any] = [:]
        if let base {
            if let dict = base.filterDict, !dict.isEmpty {
                merged = sanitizeFilter(dict, isMarker: isMarker)
            } else if let obj = base.object_filter, let objDict = obj.value as? [String: Any], !objDict.isEmpty {
                merged = sanitizeFilter(objDict, isMarker: isMarker)
            }
        }
        let liveSan = sanitizeFilter(live, isMarker: isMarker)
        for (k, v) in liveSan {
            merged[k] = v
        }
        // "Any" means omit the criterion — but only for keys the chips actually owned before.
        // Clearing every chip-capable key would also wipe criteria the user set in the advanced
        // editor (an `o_counter NOT_NULL` filter emptied itself that way).
        for key in previousLive.keys where liveSan[key] == nil {
            merged.removeValue(forKey: key)
        }
        // NOTE: there used to be an unconditional wipe of tags/studios/groups whenever no chip
        // supplied them. That destroyed criteria that only ever lived in the saved filter itself —
        // saving such a filter from the popup silently dropped its tags. `previousLive` above
        // already covers the case it was meant for: a chip that the user set back to "Any".
        return merged
    }

    /// Merges a base marker saved filter with **scene-style** live chips by nesting live criteria under
    /// `scene_filter` (``SceneMarkerFilterType``). Plain `mergedSceneObjectFilterForSave` flattens like `SceneFilterType`
    /// and yields invalid marker filters—Stash then returns no markers.
    func mergedMarkerObjectFilterForSave(base: SavedFilter?, live: [String: Any]) -> [String: Any] {
        var marker: [String: Any] = [:]
        if let base = base {
            if let dict = base.filterDict {
                marker = dict
            } else if let obj = base.object_filter, let objDict = obj.value as? [String: Any] {
                marker = objDict
            }
        }
        marker = sanitizeFilter(marker, isMarker: true)
        guard !live.isEmpty else { return marker }
        var sceneNested = (marker["scene_filter"] as? [String: Any]) ?? [:]
        let liveSan = sanitizeFilter(live, isMarker: false)
        for (k, v) in liveSan {
            sceneNested[k] = v
        }
        for key in ["tags", "studios", "groups"] where liveSan[key] == nil {
            sceneNested.removeValue(forKey: key)
        }
        marker["scene_filter"] = sanitizeFilter(sceneNested, isMarker: false)
        return sanitizeFilter(marker, isMarker: true)
    }

    /// Hoists scene-only keys mistakenly stored at the root of a marker filter (e.g. older stashy saves)
    /// into `scene_filter` before `findSceneMarkers`.
    private func normalizeSceneMarkerFilterForQuery(_ markerFilter: [String: Any]) -> [String: Any] {
        let hoistFromRoot: Set<String> = [
            "rating100", "organized", "interactive", "orientation", "performer_count",
            "resolution", "performer_favorite", "o_counter", "studios", "groups", "movies"
        ]
        var out = markerFilter
        var sceneNested = (out["scene_filter"] as? [String: Any]) ?? [:]
        for key in hoistFromRoot {
            if let v = out.removeValue(forKey: key) {
                sceneNested[key] = v
            }
        }
        if !sceneNested.isEmpty {
            out["scene_filter"] = sanitizeFilter(sceneNested, isMarker: false)
        }
        return sanitizeFilter(out, isMarker: true)
    }

    /// Creates or updates a **scene** saved filter on the Stash server (`saveFilter`).
    /// Stores stashy metadata in `ui_options` so the live-filter sheet can restore base filter, chips, and sort.
    /// `mode` decides which list the filter shows up in. Feeds saves from the same sheet in
    /// Scenes, Previews and Markers mode, and a marker filter written as `SCENES` never appeared
    /// in the marker list again. `markerSort` carries the marker sheet's own sort.
    func saveSceneSavedFilter(
        existingId: String?,
        name: String,
        sort: SceneSortOption,
        mode: FilterMode = .scenes,
        markerSort: SceneMarkerSortOption? = nil,
        baseFilter: SavedFilter?,
        liveFragment: [String: Any],
        completion: @escaping (Result<SavedFilter, Error>) -> Void
    ) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            completion(.failure(NSError(domain: "stashy", code: -2, userInfo: [NSLocalizedDescriptionKey: tr("name_is_empty")])))
            return
        }
        let previousLive = existingId.flatMap { savedFilters[$0]?.stashyLiveFragment } ?? [:]
        let isMarker = mode == .sceneMarkers
        let merged = mergedSceneObjectFilterForSave(
            base: baseFilter,
            live: liveFragment,
            previousLive: previousLive,
            isMarker: isMarker
        )
        var stashy: [String: Any] = [
            "liveFragment": liveFragment,
            "sortRaw": (isMarker ? markerSort?.rawValue : nil) ?? sort.rawValue
        ]
        if let bid = baseFilter?.id {
            stashy["baseSavedFilterId"] = bid
        }
        let uiOptions: [String: Any] = ["stashy": stashy]
        let sortField = (isMarker ? markerSort?.sortField : nil) ?? sort.sortField
        let findFilter: [String: Any] = [
            "sort": sortField,
            "direction": (isMarker ? markerSort?.direction : nil) ?? sort.direction
        ]
        var input: [String: Any] = [
            "mode": mode.rawValue,
            "name": trimmedName,
            "find_filter": findFilter,
            // Web UI storage shape, same as the other save paths.
            "object_filter": FilterMapper.savedObjectFilter(
                from: merged,
                entity: mode.filterEntity,
                label: filterPickerLabel
            ),
            "ui_options": uiOptions
        ]
        if let existingId = existingId {
            input["id"] = existingId
        }
        let variables: [String: Any] = ["input": input]
        let mutation = GraphQLQueries.saveSceneFilterMutation
        GraphQLClient.shared.execute(query: mutation, variables: variables) { [weak self] (result: Result<SaveFilterGraphQLEnvelope, GraphQLNetworkError>) in
            guard let self = self else { return }
            Task { @MainActor in
                switch result {
                case .success(let env):
                    if let err = env.errors?.first?.message {
                        self.errorMessage = err
                        completion(.failure(NSError(domain: "graphql", code: -1, userInfo: [NSLocalizedDescriptionKey: err])))
                        return
                    }
                    guard let saved = env.data?.saveFilter else {
                        let msg = tr("action_save_filter_response_missing_data")
                        self.errorMessage = msg
                        completion(.failure(NSError(domain: "graphql", code: -1, userInfo: [NSLocalizedDescriptionKey: msg])))
                        return
                    }
                    self.savedFilters[saved.id] = saved
                    self.fetchSavedFilters()
                    completion(.success(saved))
                case .failure(let error):
                    self.handleNetworkError(error)
                    completion(.failure(error))
                }
            }
        }
    }

    /// Creates or updates a **catalog list** saved filter on the server (`saveFilter`) for performers, tags, or studios.
    /// `sortRaw` is persisted in `ui_options.stashy` for stashy round-trip; `sortField` / `sortDirection` drive `find_filter`.
    func saveCatalogSavedFilter(
        mode: FilterMode,
        randomSeedKind: RandomSeedKind,
        existingId: String?,
        name: String,
        sortRaw: String,
        sortField: String,
        sortDirection: String,
        baseFilter: SavedFilter?,
        liveFragment: [String: Any],
        completion: @escaping (Result<SavedFilter, Error>) -> Void
    ) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            completion(.failure(NSError(domain: "stashy", code: -2, userInfo: [NSLocalizedDescriptionKey: tr("name_is_empty")])))
            return
        }
        let previousLive = existingId.flatMap { savedFilters[$0]?.stashyLiveFragment } ?? [:]
        let merged = (mode == .sceneMarkers)
            ? mergedMarkerObjectFilterForSave(base: baseFilter, live: liveFragment)
            : mergedSceneObjectFilterForSave(base: baseFilter, live: liveFragment, previousLive: previousLive)
        var stashy: [String: Any] = [
            "liveFragment": liveFragment,
            "sortRaw": sortRaw
        ]
        if let bid = baseFilter?.id {
            stashy["baseSavedFilterId"] = bid
        }
        let uiOptions: [String: Any] = ["stashy": stashy]
        let sortResolved = sortField == "random" ? randomSort(randomSeedKind) : sortField
        let findFilter: [String: Any] = [
            "sort": sortResolved,
            "direction": sortDirection
        ]
        var input: [String: Any] = [
            "mode": mode.rawValue,
            "name": trimmedName,
            "find_filter": findFilter,
            // Same storage shape as `saveFullObjectFilter` — the web UI cannot read our query format.
            "object_filter": FilterMapper.savedObjectFilter(
                from: merged,
                entity: mode.filterEntity,
                label: filterPickerLabel
            ),
            "ui_options": uiOptions
        ]
        if let existingId = existingId {
            input["id"] = existingId
        }
        let variables: [String: Any] = ["input": input]
        let mutation = GraphQLQueries.saveCatalogFilterMutation
        GraphQLClient.shared.execute(query: mutation, variables: variables) { [weak self] (result: Result<SaveFilterGraphQLEnvelope, GraphQLNetworkError>) in
            guard let self = self else { return }
            Task { @MainActor in
                switch result {
                case .success(let env):
                    if let err = env.errors?.first?.message {
                        self.errorMessage = err
                        completion(.failure(NSError(domain: "graphql", code: -1, userInfo: [NSLocalizedDescriptionKey: err])))
                        return
                    }
                    guard let saved = env.data?.saveFilter else {
                        let msg = tr("action_save_filter_response_missing_data")
                        self.errorMessage = msg
                        completion(.failure(NSError(domain: "graphql", code: -1, userInfo: [NSLocalizedDescriptionKey: msg])))
                        return
                    }
                    self.savedFilters[saved.id] = saved
                    self.fetchSavedFilters()
                    completion(.success(saved))
                case .failure(let error):
                    self.handleNetworkError(error)
                    completion(.failure(error))
                }
            }
        }
    }

    /// Name of a picked id for `FilterMapper.savedObjectFilter`'s `{id, label}` pairs.
    ///
    /// `FilterPickerOptionsStore` lebt hinter `#if !os(tvOS)` — tvOS speichert keine Filter, es
    /// wählt nur gespeicherte aus; ohne Namen fällt das Label auf die ID zurück.
    private var filterPickerLabel: (FilterMapper.LabelKind, String) -> String? {
        #if os(tvOS)
        return { _, _ in nil }
        #else
        let labels = FilterPickerOptionsStore.shared.knownLabels()
        return { kind, id in labels[kind]?[id] }
        #endif
    }

    /// Saves a full `object_filter` (full criteria editor / Tools → Filters).
    ///
    /// `liveFragment` defaults to the fragment already stored on `existingId`, so editing a filter in the
    /// criteria editor never destroys the chip metadata a filter was created with.
    func saveFullObjectFilter(
        mode: FilterMode,
        existingId: String?,
        name: String,
        sortField: String?,
        sortDirection: String?,
        sortRaw: String?,
        objectFilter: [String: Any],
        liveFragment: [String: Any]? = nil,
        randomSeedKind: RandomSeedKind? = nil,
        completion: @escaping (Result<SavedFilter, Error>) -> Void
    ) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            completion(.failure(NSError(domain: "stashy", code: -2, userInfo: [NSLocalizedDescriptionKey: tr("name_is_empty")])))
            return
        }
        let existing = existingId.flatMap { savedFilters[$0] }
        let sanitized = sanitizeFilter(objectFilter, isMarker: mode == .sceneMarkers)
        let resolvedFragment = liveFragment ?? existing?.stashyLiveFragment ?? [:]
        var stashy: [String: Any] = ["liveFragment": resolvedFragment]
        // Only a real `*SortOption` raw value belongs here. The old "date_desc" style fallback
        // matched no enum case, so `resolvedSceneSort` silently fell through to `find_filter`.
        if let sortRaw, !sortRaw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            stashy["sortRaw"] = sortRaw
        }
        let uiOptions: [String: Any] = ["stashy": stashy]
        // No stored sort (rename of a filter without one): send none rather than invent "date".
        var findFilter: [String: Any] = [:]
        if let sortField {
            if sortField == "random", let kind = randomSeedKind {
                findFilter["sort"] = randomSort(kind)
            } else {
                findFilter["sort"] = sortField
            }
            if let sortDirection { findFilter["direction"] = sortDirection }
        }
        var input: [String: Any] = [
            "mode": mode.rawValue,
            "name": trimmedName,
            "find_filter": findFilter,
            // Persist in the web UI's storage shape, not our query shape — see `savedObjectFilter`.
            "object_filter": FilterMapper.savedObjectFilter(
                from: sanitized,
                entity: mode.filterEntity,
                label: filterPickerLabel
            ),
            "ui_options": uiOptions
        ]
        if let existingId {
            input["id"] = existingId
        }
        let variables: [String: Any] = ["input": input]
        let mutation = (mode == .scenes)
            ? GraphQLQueries.saveSceneFilterMutation
            : GraphQLQueries.saveCatalogFilterMutation
        GraphQLClient.shared.execute(query: mutation, variables: variables) { [weak self] (result: Result<SaveFilterGraphQLEnvelope, GraphQLNetworkError>) in
            guard let self = self else { return }
            Task { @MainActor in
                switch result {
                case .success(let env):
                    if let err = env.errors?.first?.message {
                        self.errorMessage = err
                        completion(.failure(NSError(domain: "graphql", code: -1, userInfo: [NSLocalizedDescriptionKey: err])))
                        return
                    }
                    guard let saved = env.data?.saveFilter else {
                        let msg = tr("action_save_filter_response_missing_data")
                        self.errorMessage = msg
                        completion(.failure(NSError(domain: "graphql", code: -1, userInfo: [NSLocalizedDescriptionKey: msg])))
                        return
                    }
                    self.savedFilters[saved.id] = saved
                    completion(.success(saved))
                case .failure(let error):
                    self.handleNetworkError(error)
                    completion(.failure(error))
                }
            }
        }
    }

    /// Renames a saved filter without touching its criteria, sort or stashy metadata.
    func renameSavedFilter(
        _ filter: SavedFilter,
        to name: String,
        completion: @escaping (Result<SavedFilter, Error>) -> Void
    ) {
        let pair = filter.encodedSortPair
        saveFullObjectFilter(
            mode: filter.mode,
            existingId: filter.id,
            name: name,
            sortField: pair?.field,
            sortDirection: pair?.direction,
            sortRaw: filter.stashySortRaw,
            objectFilter: filter.filterDict ?? [:],
            liveFragment: filter.stashyLiveFragment,
            randomSeedKind: Self.randomSeedKind(for: filter.mode),
            completion: completion
        )
    }

    /// Random-sort seed bucket matching a filter mode.
    static func randomSeedKind(for mode: FilterMode) -> RandomSeedKind? {
        switch mode {
        case .scenes: return .scenes
        case .performers: return .performers
        case .studios: return .studios
        case .tags: return .tags
        case .galleries: return .galleries
        case .images: return .images
        case .groups: return .groups
        case .sceneMarkers: return .markers
        case .unknown: return nil
        }
    }

    func destroySavedSceneFilter(id: String, completion: @escaping (Result<Void, Error>) -> Void) {
        let mutation = GraphQLQueries.destroySavedFilterMutation
        let variables: [String: Any] = ["input": ["id": id]]
        GraphQLClient.shared.execute(query: mutation, variables: variables) { [weak self] (result: Result<DestroyFilterGraphQLEnvelope, GraphQLNetworkError>) in
            guard let self = self else { return }
            Task { @MainActor in
                switch result {
                case .success(let env):
                    if let err = env.errors?.first?.message {
                        self.errorMessage = err
                        completion(.failure(NSError(domain: "graphql", code: -1, userInfo: [NSLocalizedDescriptionKey: err])))
                        return
                    }
                    guard env.data?.destroySavedFilter == true else {
                        let msg = tr("error_delete_saved_filter")
                        self.errorMessage = msg
                        completion(.failure(NSError(domain: "graphql", code: -1, userInfo: [NSLocalizedDescriptionKey: msg])))
                        return
                    }
                    self.savedFilters.removeValue(forKey: id)
                    self.fetchSavedFilters()
                    completion(.success(()))
                case .failure(let error):
                    self.handleNetworkError(error)
                    completion(.failure(error))
                }
            }
        }
    }
    
    func testConnection(force: Bool = false) {
        guard let config = ServerConfigManager.shared.loadConfig(),
              config.hasValidConfig else {
            errorMessage = tr("hint_server_configuration_is_missing_or")
            AppLog.error("❌ Test connection: No valid server configuration found")
            return
        }

        // Passive checks (onAppear / init across many VM instances) are throttled
        // per server — the version does not change within a session.
        if !force {
            if let last = Self.lastConnectionCheckByServer[config.id],
               Date().timeIntervalSince(last) < Self.connectionCheckInterval {
                AppLog.debug("📱 Skipping throttled connection check (\(Int(Date().timeIntervalSince(last)))s ago)")
                return
            }
            Self.lastConnectionCheckByServer[config.id] = Date()
        }

        testConnection(with: config)
    }

    nonisolated private static let connectionCheckInterval: TimeInterval = 300
    nonisolated private static let lastConnectionCheckStore = Mutex<[UUID: Date]>([:])
    nonisolated private static var lastConnectionCheckByServer: [UUID: Date] {
        get { lastConnectionCheckStore.withLock { $0 } }
        set { lastConnectionCheckStore.withLock { $0 = newValue } }
    }

    func testConnection(with customConfig: ServerConfig) {
        isLoading = true // Show loading state during connection test
        errorMessage = nil

        // GraphQL query for version
        let versionQuery = GraphQLQueries.serverVersionQuery

        let urlString = "\(customConfig.baseURL)/graphql"
        // AppLog.debug("📱 Testing connection with custom config to: \(urlString)")
        // AppLog.debug("📱 Server config: Type=\(customConfig.connectionType), Domain=\(customConfig.domain), IP=\(customConfig.ipAddress), Port=\(customConfig.port)")

        guard let url = URL(string: urlString) else {
            errorMessage = tr("invalid_url_arg", urlString)
            // isLoading = false
            return
        }

        var request = stashRequest(to: url, config: customConfig)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        // Add API Key if available
        if let apiKey = customConfig.secureApiKey, !apiKey.isEmpty {
            AppLog.debug("📱 Test connection using \(AppLog.redacted(apiKey, label: "ApiKey"))")
        }

        request.httpBody = versionQuery.data(using: .utf8)
        AppLog.debug("📱 Testing version query against \(urlString)")

        StashNetworking.session.dataTaskPublisher(for: request)
            .tryMap { data, response in
                // Debug: Show server response
                if let httpResponse = response as? HTTPURLResponse {
                    AppLog.debug("📱 Test Status Code: \(httpResponse.statusCode)")
                }
                #if DEBUG
                if let responseString = String(data: data, encoding: .utf8) {
                    AppLog.debug("📱 Server response: \(responseString.prefix(500))")
                }
                #endif
                // A reachable host is not a connection: only Stash's version answer passes.
                if case .failure(let message) = StashConnectionProbe.evaluate(data: data, response: response, error: nil) {
                    throw StashConnectionProbeError(message: message)
                }
                return data
            }
            .decode(type: VersionResponse.self, decoder: JSONDecoder())
            .receive(on: DispatchQueue.main)
            .sink { [weak self] completion in
                self?.isLoading = false
                switch completion {
                case .finished:
                    break
                case .failure(let error):
                    // Handle Timeout specifically
                    if let urlError = error as? URLError, urlError.code == .timedOut {
                         self?.serverStatus = tr("not_connected_timeout")
                         self?.isServerConnected = false
                         self?.errorMessage = tr("hint_connection_timed_out_after_30")
                    } else {
                        AppLog.error("❌ Connection Error: \(error.localizedDescription)")
                        self?.isServerConnected = false
                        self?.handleError(error)
                    }
                }
            } receiveValue: { [weak self] response in
                self?.isLoading = false
                let version = response.data?.version.version ?? tr("unknown")
                AppLog.debug("📱 Version erhalten: \(version)")
                self?.serverStatus = tr("connected_version_arg", version)
                StashServerCapabilities.record(version: version, serverID: customConfig.id)
                self?.isServerConnected = true
                self?.errorMessage = nil // Clear error on success
            }
            .store(in: &cancellables)
    }

    private var lastStatsFetch: Date?
    private var isFetchingStats = false

    func fetchStatistics(completion: ((Bool) -> Void)? = nil) {
        // Prevent redundant fetches within 3 seconds
        if isFetchingStats { 
            completion?(false)
            return 
        }
        if let last = lastStatsFetch, Date().timeIntervalSince(last) < 3.0 {
            completion?(true)
            return
        }
        
        isFetchingStats = true
        errorMessage = nil // Clear error when starting
        let statisticsQuery = GraphQLQueries.serverStatsQuery

        performGraphQLQuery(query: statisticsQuery) { [weak self] (response: StashStatisticsResponse?) in
            guard let self = self else { return }
            self.isFetchingStats = false
            self.lastStatsFetch = Date()

            if let stats = response?.data?.stats {
                DispatchQueue.main.async {
                    self.statistics = stats
                    self.errorMessage = nil
                    self.fetchMarkerCountStandalone()
                    completion?(true)
                }
            } else {
                DispatchQueue.main.async {
                    self.errorMessage = tr("statistics_could_not_be_loaded")
                    completion?(false)
                }
            }
        }
    }


    private var cachedMarkerCountKey: String {
        let serverID = ServerConfigManager.shared.activeConfig?.id.uuidString ?? "default"
        return "cachedMarkerCount_\(serverID)"
    }

    private func fetchMarkerCountStandalone() {
        // Apply cached value immediately so the card never shows 0
        let cached = UserDefaults.standard.integer(forKey: cachedMarkerCountKey)
        if cached > 0 {
            DispatchQueue.main.async {
                guard let current = self.statistics, current.sceneMarkerCount == nil else { return }
                self.statistics = Statistics(
                    sceneCount: current.sceneCount,
                    scenesSize: current.scenesSize,
                    scenesDuration: current.scenesDuration,
                    imageCount: current.imageCount,
                    imagesSize: current.imagesSize,
                    galleryCount: current.galleryCount,
                    performerCount: current.performerCount,
                    studioCount: current.studioCount,
                    groupCount: current.groupCount,
                    movieCount: current.movieCount,
                    tagCount: current.tagCount,
                    totalOCount: current.totalOCount,
                    totalPlayDuration: current.totalPlayDuration,
                    totalPlayCount: current.totalPlayCount,
                    scenesPlayed: current.scenesPlayed,
                    sceneMarkerCount: cached
                )
            }
        }

        let markersCountQuery = GraphQLQueries.findSceneMarkersCountQuery
        performGraphQLQuery(query: markersCountQuery) { [weak self] (response: MarkersResponse?) in
            guard let self = self, let count = response?.data?.findSceneMarkers.count else { return }
            UserDefaults.standard.set(count, forKey: self.cachedMarkerCountKey)
            DispatchQueue.main.async {
                guard let current = self.statistics else { return }
                self.statistics = Statistics(
                    sceneCount: current.sceneCount,
                    scenesSize: current.scenesSize,
                    scenesDuration: current.scenesDuration,
                    imageCount: current.imageCount,
                    imagesSize: current.imagesSize,
                    galleryCount: current.galleryCount,
                    performerCount: current.performerCount,
                    studioCount: current.studioCount,
                    groupCount: current.groupCount,
                    movieCount: current.movieCount,
                    tagCount: current.tagCount,
                    totalOCount: current.totalOCount,
                    totalPlayDuration: current.totalPlayDuration,
                    totalPlayCount: current.totalPlayCount,
                    scenesPlayed: current.scenesPlayed,
                    sceneMarkerCount: count
                )
            }
        }
    }
    
    // Search query state for scenes
    private var currentSceneSearchQuery: String = ""
    var currentSceneLiveFilter: [String: Any] = [:]
    /// Live scene-style chips merged into Reels previews (`findScenes` previewOnly path).
    private var currentPreviewLiveFilter: [String: Any] = [:]
    /// Live scene criteria merged under `scene_marker_filter` → `scene_filter` for markers.
    private var currentMarkerLiveFilter: [String: Any] = [:]
    /// Live image chips merged into Reels clips (`findImages` + video path regex).
    private var currentClipLiveFilter: [String: Any] = [:]
    
    func fetchScenes(sortBy: SceneSortOption = .dateDesc, searchQuery: String = "", isInitialLoad: Bool = true, filter: SavedFilter? = nil, liveFilter: [String: Any]? = nil, forFeeds: Bool = false) {
        if isInitialLoad {
            // Feeds › Scenes also needs each scene's marker times (start position).
            currentScenesForFeeds = forFeeds
            let key = feedCriteriaKey([
                "scenes", sortBy.rawValue, sortBy.direction, searchQuery,
                filter?.id, liveFilterKey(liveFilter)
            ])
            if scenesInitialInflightKey == key, isLoadingScenes {
                AppLog.debug("📥 fetchScenes: identical initial fetch already in flight — skipping")
                return
            }
            scenesInitialInflightKey = key

            scenesFetchGeneration += 1
            // Reset pagination — keep stale rows until the new page arrives so
            // Reels does not unmount the list (black first cell on remount).
            currentScenePage = 1
            isLoadingScenes = true
            isLoadingMoreScenes = false
            hasMoreScenes = true
            currentSceneSortOption = sortBy
            currentSceneFilter = filter
            currentSceneSearchQuery = searchQuery
            // `nil` means no live chips — must clear, otherwise a previous fetch's criteria (e.g. performer_favorite) sticks forever.
            currentSceneLiveFilter = liveFilter ?? [:]
        } else {
            isLoadingScenes = true
        }

        errorMessage = nil
        let page = isInitialLoad ? 1 : currentScenePage + 1
        loadScenesPage(page: page, sortBy: currentSceneSortOption, searchQuery: currentSceneSearchQuery, fetchGeneration: scenesFetchGeneration)
    }

    #if !os(tvOS)
    /// The For You sort: the current For You list (up to 25), one page, no paging. A search
    /// narrows it by title; filters do not apply.
    private func loadForYouScenes(searchQuery: String, fetchGeneration: Int, isInitialLoad: Bool) {
        guard isInitialLoad else {
            hasMoreScenes = false
            isLoadingMoreScenes = false
            return
        }
        isLoadingScenes = true
        Task { @MainActor in
            var list = await SceneRecommendationEngine.shared.scenesForList()
            guard fetchGeneration == self.scenesFetchGeneration else { return }
            let query = searchQuery.trimmingCharacters(in: .whitespaces)
            if !query.isEmpty {
                list = list.filter { ($0.title ?? "").localizedCaseInsensitiveContains(query) }
            }
            self.scenesInitialInflightKey = nil
            self.scenes = list
            self.totalScenes = list.count
            self.hasMoreScenes = false
            self.isLoadingScenes = false
            self.isLoadingMoreScenes = false
            self.isLoading = false
        }
    }
    #endif

    /// The scene list was fetched for Feeds (`findScenesFeed`, with marker times).
    private var currentScenesForFeeds = false

    func loadMoreScenes() {
        guard !isLoadingMoreScenes, hasMoreScenes, feedAllowsLoadMore("scenes") else { return }
        let page = currentScenePage + 1
        loadScenesPage(page: page, sortBy: currentSceneSortOption, searchQuery: currentSceneSearchQuery, fetchGeneration: scenesFetchGeneration)
    }

    /// One-shot scene page that does not mutate catalog `scenes` (tvOS Feeds channels / playlist).
    func fetchScenePage(
        sortBy: SceneSortOption,
        filter: SavedFilter? = nil,
        page: Int = 1,
        perPage: Int = 20,
        completion: @escaping (_ scenes: [Scene], _ total: Int) -> Void
    ) {
        let query = GraphQLQueries.queryWithFragments("findScenes")
        let filterDict: [String: Any] = [
            "page": page,
            "per_page": perPage,
            "sort": sortBy.sortField == "random" ? randomSort(.scenes) : sortBy.sortField,
            "direction": sortBy.direction
        ]
        var variables: [String: Any] = ["filter": filterDict]
        if let savedFilter = filter {
            var sceneFilter: [String: Any] = [:]
            if let dict = savedFilter.filterDict {
                sceneFilter = sanitizeFilter(dict)
            } else if let obj = savedFilter.object_filter, let objDict = obj.value as? [String: Any] {
                sceneFilter = sanitizeFilter(objDict)
            }
            if !sceneFilter.isEmpty {
                variables["scene_filter"] = sceneFilter
            }
        }
        let body: [String: Any] = [
            "query": query,
            "variables": variables
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion([], 0)
            return
        }
        performGraphQLQuery(query: bodyString) { (response: AltScenesResponse?) in
            let result = response?.data?.findScenes
            let scenes = result?.scenes ?? []
            let total = result?.count ?? scenes.count
            DispatchQueue.main.async {
                completion(scenes, total)
            }
        }
    }

    /// One-shot clip page (video images) that does not mutate catalog `clips`.
    func fetchClipPage(
        sortBy: ImageSortOption,
        filter: SavedFilter? = nil,
        page: Int = 1,
        perPage: Int = 20,
        completion: @escaping (_ images: [StashImage], _ total: Int) -> Void
    ) {
        let query = GraphQLQueries.queryWithFragments("findImages")
        var imageFilter: [String: Any] = [:]
        if let savedFilter = filter {
            if let dict = savedFilter.filterDict {
                for (key, value) in sanitizeFilter(dict) where key != "path" {
                    imageFilter[key] = value
                }
            } else if let obj = savedFilter.object_filter, let objDict = obj.value as? [String: Any] {
                for (key, value) in sanitizeFilter(objDict) where key != "path" {
                    imageFilter[key] = value
                }
            }
        }
        let variables: [String: Any] = [
            "filter": [
                "page": page,
                "per_page": perPage,
                "sort": sortBy.sortField == "random" ? randomSort(.images) : sortBy.sortField,
                "direction": sortBy.direction
            ],
            "image_filter": Self.clipImageFilter(sanitizeFilter(imageFilter))
        ]
        let body: [String: Any] = [
            "query": query,
            "variables": variables
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion([], 0)
            return
        }
        performGraphQLQuery(query: bodyString) { (response: GalleryImagesResponse?) in
            let result = response?.data?.findImages
            let images = result?.images ?? []
            let total = result?.count ?? images.count
            DispatchQueue.main.async {
                completion(images, total)
            }
        }
    }

    func fetchPreviews(sortBy: SceneSortOption = .dateDesc, searchQuery: String = "", isInitialLoad: Bool = true, filter: SavedFilter? = nil, liveFilter: [String: Any]? = nil) {
        if isInitialLoad {
            let key = feedCriteriaKey([
                "previews", sortBy.sortField, sortBy.direction, searchQuery,
                filter?.id, liveFilterKey(liveFilter)
            ])
            if previewsInitialInflightKey == key, isLoadingPreviews {
                AppLog.debug("📥 fetchPreviews: identical initial fetch already in flight — skipping")
                return
            }
            previewsInitialInflightKey = key

            previewsFetchGeneration += 1
            currentPreviewPage = 1
            isLoadingPreviews = true
            isLoadingMorePreviews = false
            hasMorePreviews = true
            currentPreviewSortOption = sortBy
            currentPreviewFilter = filter
            currentPreviewSearchQuery = searchQuery
            currentPreviewLiveFilter = liveFilter ?? [:]
            isLoading = true
        } else {
            isLoadingPreviews = true
        }

        errorMessage = nil
        let page = isInitialLoad ? 1 : currentPreviewPage + 1
        loadScenesPage(page: page, sortBy: currentPreviewSortOption, searchQuery: currentPreviewSearchQuery, previewOnly: true, fetchGeneration: previewsFetchGeneration)
    }

    func loadMorePreviews() {
        guard !isLoadingMorePreviews, hasMorePreviews, feedAllowsLoadMore("previews") else { return }
        let page = currentPreviewPage + 1
        loadScenesPage(page: page, sortBy: currentPreviewSortOption, searchQuery: currentPreviewSearchQuery, previewOnly: true, fetchGeneration: previewsFetchGeneration)
    }

    func fetchSceneMarkers(sortBy: SceneMarkerSortOption = .createdAtDesc, searchQuery: String = "", filter: SavedFilter? = nil, liveFilter: [String: Any]? = nil) {
        let key = feedCriteriaKey([
            "markers", sortBy.sortField, sortBy.direction, searchQuery,
            filter?.id, liveFilterKey(liveFilter)
        ])
        if markersInitialInflightKey == key, isLoadingMarkers {
            AppLog.debug("📥 fetchSceneMarkers: identical initial fetch already in flight — skipping")
            return
        }
        markersInitialInflightKey = key

        markersFetchGeneration += 1
        currentMarkerPage = 1
        currentMarkerSortOption = sortBy
        currentMarkerSearchQuery = searchQuery
        currentMarkerFilter = filter
        currentMarkerLiveFilter = liveFilter ?? [:]
        hasMoreMarkers = true
        isLoadingMarkers = true
        isLoading = true // Set global loading for initial markers load

        loadMarkersPage(page: currentMarkerPage, sortBy: sortBy, searchQuery: searchQuery, fetchGeneration: markersFetchGeneration)
    }

    func loadMoreMarkers() {
        guard !isLoadingMarkers, hasMoreMarkers, feedAllowsLoadMore("markers") else { return }
        let page = currentMarkerPage + 1
        loadMarkersPage(page: page, sortBy: currentMarkerSortOption, searchQuery: currentMarkerSearchQuery, fetchGeneration: markersFetchGeneration)
    }

    private func loadMarkersPage(page: Int, sortBy: SceneMarkerSortOption, searchQuery: String = "", fetchGeneration: Int) {
        let isInitialLoad = (page == 1)
        if isInitialLoad {
            isLoading = true
        } else {
            isLoadingMarkers = true // Using isLoadingMarkers for pagination loading state
        }
        errorMessage = nil

        let query = GraphQLQueries.queryWithFragments("findSceneMarkers")
        
        var filterDict: [String: Any] = [
            "page": page,
            "per_page": markersPerPage,
            "sort": sortBy.sortField == "random" ? randomSort(.markers) : sortBy.sortField,
            "direction": sortBy.direction
        ]
        if !searchQuery.isEmpty {
            filterDict["q"] = searchQuery
        }
        
        var variables: [String: Any] = [
            "filter": filterDict
        ]
        
        var markerFilter: [String: Any] = [:]
        if let savedFilter = currentMarkerFilter {
            if let dict = savedFilter.filterDict {
                markerFilter = sanitizeFilter(dict, isMarker: true)
            } else if let obj = savedFilter.object_filter, let objDict = obj.value as? [String: Any] {
                markerFilter = sanitizeFilter(objDict, isMarker: true)
            }
        }
        if !currentMarkerLiveFilter.isEmpty {
            // Live filter layout: scene-level chips arrive under `scene_filter`, everything else
            // is a marker-level criterion from the criteria editor (SceneMarkerFilterType: `tags`
            // = the marker's tags, `scene_tags`, `performers`, `duration`, …). All of it used to be
            // nested into `scene_filter`, so "Tags: Titjob" filtered for scenes carrying the tag
            // and returned nearly every marker.
            var live = currentMarkerLiveFilter
            var sceneNested = (markerFilter["scene_filter"] as? [String: Any]) ?? [:]
            if let chips = live.removeValue(forKey: "scene_filter") as? [String: Any] {
                for (k, v) in sanitizeFilter(chips, isMarker: false) {
                    sceneNested[k] = v
                }
            }
            for (k, v) in sanitizeFilter(live, isMarker: false) {
                markerFilter[k] = v
            }
            if !sceneNested.isEmpty {
                markerFilter["scene_filter"] = sanitizeFilter(sceneNested, isMarker: false)
            }
        }
        if !markerFilter.isEmpty {
            markerFilter = normalizeSceneMarkerFilterForQuery(markerFilter)
            variables["scene_marker_filter"] = markerFilter
        }

        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            return
        }

        performGraphQLQuery(query: bodyString) { (response: MarkersResponse?) in
            if let result = response?.data?.findSceneMarkers {
                DispatchQueue.main.async {
                    guard fetchGeneration == self.markersFetchGeneration else { return }
                    let rawMarkers = result.scene_markers ?? []
                    var addedCount = 0
                    if isInitialLoad {
                        self.markersInitialInflightKey = nil
                        self.sceneMarkers = rawMarkers
                        self.totalSceneMarkers = result.count
                        self.resetFeedPagingState("markers")
                    } else {
                        // Deduplicate: Only add markers that aren't already in the list
                        let existingIds = Set(self.sceneMarkers.map { $0.id })
                        let newMarkers = rawMarkers.filter { !existingIds.contains($0.id) }
                        self.sceneMarkers.append(contentsOf: newMarkers)
                        addedCount = newMarkers.count
                    }

                    self.hasMoreMarkers = rawMarkers.count == self.markersPerPage
                    if !isInitialLoad {
                        self.noteFeedProgress(feed: "markers", addedCount: addedCount, isInitialLoad: false) {
                            self.hasMoreMarkers = $0
                        }
                    }
                    self.currentMarkerPage = page
                    self.isLoadingMarkers = false
                    self.isLoading = false
                }
            } else {
                DispatchQueue.main.async {
                    guard fetchGeneration == self.markersFetchGeneration else { return }
                    self.markersInitialInflightKey = nil
                    self.isLoadingMarkers = false
                    self.isLoading = false
                    self.errorMessage = tr("error_load_markers")
                    self.noteFeedFailure("markers")
                }
            }
        }
    }

    private func loadScenesPage(page: Int, sortBy: SceneSortOption, searchQuery: String = "", previewOnly: Bool = false, fetchGeneration: Int) {
        let isInitialLoad = (page == 1)
        #if !os(tvOS)
        if sortBy == .forYou, !previewOnly {
            loadForYouScenes(searchQuery: searchQuery, fetchGeneration: fetchGeneration, isInitialLoad: isInitialLoad)
            return
        }
        #endif
        if !previewOnly {
            if isInitialLoad {
                isLoadingScenes = true
            } else {
                isLoadingMoreScenes = true
            }
        }
        errorMessage = nil

        // Query using Variables to support complex filters
        // Matches user provided structure: scene_filter first
        // Query using Variables to support complex filters
        // Matches user provided structure: scene_filter first
        let query = GraphQLQueries.queryWithFragments(currentScenesForFeeds && !previewOnly ? "findScenesFeed" : "findScenes")
        
        var filterDict: [String: Any] = [
            "page": page,
            "per_page": scenesPerPage,
            "sort": sortBy.sortField == "random" ? randomSort(previewOnly ? .previews : .scenes) : sortBy.sortField,
            "direction": sortBy.direction
        ]
        if !searchQuery.isEmpty {
            filterDict["q"] = searchQuery
        }
        
        var variables: [String: Any] = [
            "filter": filterDict
        ]
        
        if let savedFilter = previewOnly ? currentPreviewFilter : currentSceneFilter {
            if let dict = savedFilter.filterDict {
                let sanitized = sanitizeFilter(dict)
                #if DEBUG
                AppLog.debug("🔍 Scene Filter sanitized: \(sanitized)")
                #endif
                variables["scene_filter"] = sanitized
            } else if let obj = savedFilter.object_filter {
                // Also sanitize object_filter content to handle boolean flags and nested structures
                if let objDict = obj.value as? [String: Any] {
                    let sanitized = sanitizeFilter(objDict)
                    #if DEBUG
                    AppLog.debug("🔍 Object Filter sanitized: \(sanitized)")
                    #endif
                    variables["scene_filter"] = sanitized
                } else {
                    variables["scene_filter"] = obj.value
                }
            }
            // `object_filter` already holds the chips merged at save time; the old
            // `ui_options.stashy.liveFragment` copy is not layered on top any more, or it would
            // undo edits made in Stash itself.
        }

        // Merge live filter on top of saved filter (Reels scenes vs previews use separate live dicts).
        let liveForThisQuery: [String: Any] = previewOnly ? currentPreviewLiveFilter : currentSceneLiveFilter
        if !liveForThisQuery.isEmpty {
            var merged = (variables["scene_filter"] as? [String: Any]) ?? [:]
            for (key, value) in liveForThisQuery {
                merged[key] = value
            }
            variables["scene_filter"] = sanitizeFilter(merged)
        }
        
        let body: [String: Any] = [
            "query": query,
            "variables": variables
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            AppLog.error("❌ Error constructing request body in loadScenesPage")
            return
        }
        
        #if DEBUG
        AppLog.debug("🔍 Debug loadScenesPage request body:")
        AppLog.debug(bodyString)
        #endif
        
        // Pass bodyString as the query argument
        performGraphQLQuery(query: bodyString) { (response: AltScenesResponse?) in
            if let scenesResult = response?.data?.findScenes {
                DispatchQueue.main.async {
                    let expectedGen = previewOnly ? self.previewsFetchGeneration : self.scenesFetchGeneration
                    guard fetchGeneration == expectedGen else { return }
                    if previewOnly {
                        // Client-side filter: only keep scenes that actually have a preview path from the server
                        let scenesWithPreview = scenesResult.scenes.filter { scene in
                            guard let preview = scene.paths?.preview else { return false }
                            return !preview.isEmpty
                        }
                        if isInitialLoad {
                            self.previewsInitialInflightKey = nil
                        }
                        let hasMore = scenesResult.scenes.count == self.previewsPerPage
                        var addedCount = 0
                        if isInitialLoad {
                            self.previews = scenesWithPreview
                            self.totalPreviews = scenesResult.count
                            self.resetFeedPagingState("previews")
                        } else {
                            let existingIds = Set(self.previews.map { $0.id })
                            let newScenes = scenesWithPreview.filter { !existingIds.contains($0.id) }
                            self.previews.append(contentsOf: newScenes)
                            addedCount = newScenes.count
                        }
                        if !self.previews.isEmpty, let shown = self.previewsEmptyMessage {
                            if self.errorMessage == shown { self.errorMessage = nil }
                            self.previewsEmptyMessage = nil
                        }
                        self.hasMorePreviews = hasMore
                        self.currentPreviewPage = page

                        // If the filtered result is still empty but there are more pages,
                        // chase a limited number of pages so a sparse library cannot cause
                        // an unbounded request chain.
                        if self.previews.isEmpty && hasMore
                            && self.previewsEmptyChaseCount < Self.maxPreviewsEmptyChasePages {
                            self.previewsEmptyChaseCount += 1
                            AppLog.debug("📥 Previews empty after filter — chasing page \(page + 1) (\(self.previewsEmptyChaseCount)/\(Self.maxPreviewsEmptyChasePages))")
                            let nextPage = page + 1
                            self.loadScenesPage(page: nextPage, sortBy: self.currentPreviewSortOption, searchQuery: self.currentPreviewSearchQuery, previewOnly: true, fetchGeneration: fetchGeneration)
                            return
                        }

                        // Chase exhausted without a single preview — surface it instead
                        // of rendering a silent blank screen.
                        if self.previews.isEmpty {
                            let scanned = page * self.previewsPerPage
                            let message = tr("hint_no_scenes_with_previews_found", scanned)
                            self.errorMessage = message
                            self.previewsEmptyMessage = message
                        }

                        if !isInitialLoad {
                            self.noteFeedProgress(feed: "previews", addedCount: addedCount, isInitialLoad: false) {
                                self.hasMorePreviews = $0
                            }
                        }

                        if isInitialLoad {
                            self.isLoadingPreviews = false
                            self.isLoading = false
                        } else {
                            self.isLoadingMorePreviews = false
                        }
                    } else {
                        var addedCount = 0
                        if isInitialLoad {
                            self.scenesInitialInflightKey = nil
                            self.scenes = scenesResult.scenes
                            self.totalScenes = scenesResult.count
                            self.resetFeedPagingState("scenes")
                        } else {
                            // Deduplicate: Only add scenes that aren't already in the list
                            let existingIds = Set(self.scenes.map { $0.id })
                            let newScenes = scenesResult.scenes.filter { !existingIds.contains($0.id) }
                            self.scenes.append(contentsOf: newScenes)
                            addedCount = newScenes.count
                        }

                        // Check if there are more pages
                        self.hasMoreScenes = scenesResult.scenes.count == self.scenesPerPage
                        if !isInitialLoad {
                            self.noteFeedProgress(feed: "scenes", addedCount: addedCount, isInitialLoad: false) {
                                self.hasMoreScenes = $0
                            }
                        }
                        self.currentScenePage = page

                        if isInitialLoad {
                            self.isLoadingScenes = false
                            self.errorMessage = nil // Success
                        } else {
                            self.isLoadingMoreScenes = false
                        }
                    }
                }
            } else {
                DispatchQueue.main.async {
                    let expectedGen = previewOnly ? self.previewsFetchGeneration : self.scenesFetchGeneration
                    guard fetchGeneration == expectedGen else { return }
                    if previewOnly {
                        if isInitialLoad {
                            self.previewsInitialInflightKey = nil
                            self.isLoadingPreviews = false
                            self.isLoading = false
                        } else {
                            self.isLoadingMorePreviews = false
                        }
                        self.noteFeedFailure("previews")
                    } else {
                        if isInitialLoad {
                            self.scenesInitialInflightKey = nil
                            self.isLoadingScenes = false
                        } else {
                            self.isLoadingMoreScenes = false
                        }
                        self.noteFeedFailure("scenes")
                    }
                    // Keep error message processing if present
                }
            }
        }
    }
    
    
    
    // MARK: - Home Tab Support
    
    /// Convenience: dispatch to the correct fetch method based on row content type.
    func refreshHomeRow(config: HomeRowConfig, limit: Int = 10) {
        // Last Played leaves out the scenes hidden on this device: fetch that many more, so
        // the row still shows its ten.
        #if !os(tvOS)
        let limit = config.type == .lastPlayed ? limit + min(LastPlayedHiddenStore.shared.count, 40) : limit
        #endif
        switch config.type {
        case .customFilter:
            fetchCustomFilterHomeRow(config: config, limit: limit)
        case .newPerformers, .performersHighestSceneCount, .performersHighestOCount, .performersHighestRating:
            fetchPerformersForHomeRow(config: config, limit: limit, forceRefresh: true) { _ in }
        case .newStudios, .studiosHighestSceneCount:
            fetchStudiosForHomeRow(config: config, limit: limit, forceRefresh: true) { _ in }
        case .newGalleries, .recentlyUpdatedGalleries, .galleriesHighestImageCount:
            fetchGalleriesForHomeRow(config: config, limit: limit, forceRefresh: true) { _ in }
        default:
            fetchScenesForHomeRow(config: config, limit: limit, forceRefresh: true) { _ in }
        }
    }

    func fetchScenesForHomeRow(config: HomeRowConfig, limit: Int = 10, forceRefresh: Bool = false, completion: @escaping ([Scene]) -> Void) {
        let rowType = config.storeKey
        
        // Return cached data immediately if available
        if !forceRefresh {
            if let cached = homeRowScenes[rowType], !cached.isEmpty {
                completion(cached)
                return
            }
        }
        
        // Already loading this row? Don't start another request
        if isFetchingHomeRows.contains(rowType) || homeRowLoadingState[rowType] == true {
            return
        }
        
        isFetchingHomeRows.insert(rowType)
        homeRowLoadingState[rowType] = true
        
        var sceneFilter: [String: Any] = [:]
        var sortField = "date"
        var sortDirection = "DESC"
        
        func setSort(_ option: SceneSortOption) {
            sortField = option.sortField
            sortDirection = option.direction
        }
        
        // Check for Default Dashboard Filter
        if let filterId = TabManager.shared.getDefaultFilterId(for: .dashboard),
           let savedFilter = savedFilters[filterId] {
            // Apply saved filter criteria
            if let criteria = savedFilter.filterDict {
                 // Clean up criteria to ensure we don't have conflicting sorts? 
                 // We use sanitizeFilter to handle compatibility (e.g. orientation without modifier)
                 let sanitized = sanitizeFilter(criteria)
                 
                 for (key, value) in sanitized {
                     if key == "sort" || key == "direction" { continue } // Skip sort from filter, use row logic
                     sceneFilter[key] = value
                 }
            }
        }
        
        switch config.type {
        case .lastPlayed:
            setSort(.lastPlayedAtDesc)
        case .lastAdded3Min:
            setSort(.createdAtDesc)
        case .newest3Min:
            setSort(.dateDesc)
        case .mostViewed3Min:
            setSort(.playCountDesc)
        case .topCounter3Min:
            setSort(.oCounterDesc)
        case .topRating3Min:
            setSort(.ratingDesc)
        case .random:
            setSort(.random)
        case .statistics, .channels, .recommendations, .forgottenFavorites, .customFilter, .newPerformers, .performersHighestSceneCount, .performersHighestOCount, .performersHighestRating, .newStudios, .studiosHighestSceneCount, .newGalleries, .recentlyUpdatedGalleries, .galleriesHighestImageCount:
            homeRowLoadingState[rowType] = false
            completion([])
            return
        }
        
        // Construct the query
        let perPage = limit
        
        // Apply stable random seed if sort is random
        let finalSortField = sortField == "random" ? randomSort(.scenes) : sortField
        
        let queryVariables: [String: Any] = [
            "filter": [
                "page": 1,
                "per_page": perPage,
                "sort": finalSortField,
                "direction": sortDirection
            ],
            "scene_filter": sceneFilter
        ]
        let gqlQuery = GraphQLQueries.queryWithFragments("findScenes")
        
        let body: [String: Any] = [
            "query": gqlQuery,
            "variables": queryVariables
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            homeRowLoadingState[rowType] = false
            isFetchingHomeRows.remove(rowType)
            completion([])
            return
        }
        
        performGraphQLQuery(query: bodyString) { [weak self] (response: AltScenesResponse?) in
            DispatchQueue.main.async {
                self?.homeRowLoadingState[rowType] = false
                self?.isFetchingHomeRows.remove(rowType)
                let scenes = response?.data?.findScenes?.scenes ?? []
                // Cache the result
                self?.homeRowScenes[rowType] = scenes
                self?.markHomeRowLoaded(config)
                completion(scenes)
            }
        }
    }
    
    func fetchPerformersForHomeRow(config: HomeRowConfig, limit: Int = 10, forceRefresh: Bool = false, completion: @escaping ([Performer]) -> Void) {
        let rowType = config.storeKey
        
        // Return cached data immediately if available
        if !forceRefresh {
            if let cached = homeRowPerformers[rowType], !cached.isEmpty {
                completion(cached)
                return
            }
        }
        
        // Already loading this row? Don't start another request
        if isFetchingHomeRows.contains(rowType) || homeRowLoadingState[rowType] == true {
            return
        }
        
        isFetchingHomeRows.insert(rowType)
        homeRowLoadingState[rowType] = true
        
        let performerFilter: [String: Any] = [:]
        var sortField = "name"
        var sortDirection = "ASC"
        
        func setSort(_ option: PerformerSortOption) {
            sortField = option.sortField
            sortDirection = option.direction
        }
        
        switch config.type {
        case .newPerformers:
            setSort(.createdAtDesc)
        case .performersHighestSceneCount:
            setSort(.sceneCountDesc)
        case .performersHighestOCount:
            setSort(.oCountDesc)
        case .performersHighestRating:
            setSort(.ratingDesc)
        default:
            homeRowLoadingState[rowType] = false
            completion([])
            return
        }
        
        // Construct the query
        let perPage = limit
        
        let queryVariables: [String: Any] = [
            "filter": [
                "page": 1,
                "per_page": perPage,
                "sort": sortField,
                "direction": sortDirection
            ],
            "performer_filter": performerFilter
        ]
        
        let gqlQuery = GraphQLQueries.queryWithFragments("findPerformers")
        
        let body: [String: Any] = [
            "query": gqlQuery,
            "variables": queryVariables
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            homeRowLoadingState[rowType] = false
            isFetchingHomeRows.remove(rowType)
            completion([])
            return
        }
        
        performGraphQLQuery(query: bodyString) { [weak self] (response: PerformersResponse?) in
            DispatchQueue.main.async {
                self?.homeRowLoadingState[rowType] = false
                self?.isFetchingHomeRows.remove(rowType)
                let performers = response?.data?.findPerformers.performers ?? []
                // Cache the result
                self?.homeRowPerformers[rowType] = performers
                self?.markHomeRowLoaded(config)
                completion(performers)
            }
        }
    }
    
    func fetchStudiosForHomeRow(config: HomeRowConfig, limit: Int = 10, forceRefresh: Bool = false, completion: @escaping ([Studio]) -> Void) {
        let rowType = config.storeKey
        
        // Return cached data immediately if available
        if !forceRefresh {
            if let cached = homeRowStudios[rowType], !cached.isEmpty {
                completion(cached)
                return
            }
        }
        
        // Already loading this row? Don't start another request
        if isFetchingHomeRows.contains(rowType) || homeRowLoadingState[rowType] == true {
            return
        }
        
        isFetchingHomeRows.insert(rowType)
        homeRowLoadingState[rowType] = true
        
        var sortField = "name"
        var sortDirection = "ASC"
        
        func setSort(_ option: StudioSortOption) {
            sortField = option.sortField
            sortDirection = option.direction
        }
        
        switch config.type {
        case .newStudios:
            setSort(.createdAtDesc)
        case .studiosHighestSceneCount:
            setSort(.sceneCountDesc)
        default:
            homeRowLoadingState[rowType] = false
            completion([])
            return
        }
        
        // Construct the query
        let perPage = limit
        
        let queryVariables: [String: Any] = [
            "filter": [
                "page": 1,
                "per_page": perPage,
                "sort": sortField,
                "direction": sortDirection
            ]
        ]
        
        let gqlQuery = GraphQLQueries.queryWithFragments("findStudios")
        
        let body: [String: Any] = [
            "query": gqlQuery,
            "variables": queryVariables
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            homeRowLoadingState[rowType] = false
            isFetchingHomeRows.remove(rowType)
            completion([])
            return
        }
        
        performGraphQLQuery(query: bodyString) { [weak self] (response: StudiosResponse?) in
            DispatchQueue.main.async {
                self?.homeRowLoadingState[rowType] = false
                self?.isFetchingHomeRows.remove(rowType)
                let studios = response?.data?.findStudios.studios ?? []
                // Cache the result
                self?.homeRowStudios[rowType] = studios
                self?.markHomeRowLoaded(config)
                completion(studios)
            }
        }
    }
    
    func fetchGalleriesForHomeRow(config: HomeRowConfig, limit: Int = 10, forceRefresh: Bool = false, completion: @escaping ([Gallery]) -> Void) {
        let rowType = config.storeKey
        
        // Return cached data immediately if available
        if !forceRefresh {
            if let cached = homeRowGalleries[rowType], !cached.isEmpty {
                completion(cached)
                return
            }
        }
        
        // Already loading this row? Don't start another request
        if isFetchingHomeRows.contains(rowType) || homeRowLoadingState[rowType] == true {
            return
        }
        
        isFetchingHomeRows.insert(rowType)
        homeRowLoadingState[rowType] = true
        
        var sortField = "title"
        var sortDirection = "ASC"
        
        func setSort(_ option: GallerySortOption) {
            sortField = option.sortField
            sortDirection = option.direction
        }
        
        switch config.type {
        case .newGalleries:
            setSort(.createdAtDesc)
        case .recentlyUpdatedGalleries:
            setSort(.updatedAtDesc)
        case .galleriesHighestImageCount:
            setSort(.imageCountDesc)
        default:
            homeRowLoadingState[rowType] = false
            completion([])
            return
        }
        
        // Construct the query
        let perPage = limit
        
        let queryVariables: [String: Any] = [
            "filter": [
                "page": 1,
                "per_page": perPage,
                "sort": sortField,
                "direction": sortDirection
            ]
        ]
        
        let gqlQuery = GraphQLQueries.queryWithFragments("findGalleries")
        
        let body: [String: Any] = [
            "query": gqlQuery,
            "variables": queryVariables
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            homeRowLoadingState[rowType] = false
            isFetchingHomeRows.remove(rowType)
            completion([])
            return
        }
        
        performGraphQLQuery(query: bodyString) { [weak self] (response: GalleriesResponse?) in
            DispatchQueue.main.async {
                self?.homeRowLoadingState[rowType] = false
                self?.isFetchingHomeRows.remove(rowType)
                let galleries = response?.data?.findGalleries.galleries ?? []
                // Cache the result
                self?.homeRowGalleries[rowType] = galleries
                self?.markHomeRowLoaded(config)
                completion(galleries)
            }
        }
    }
    
    // MARK: - Custom filter rows (Home)

    /// What a custom row shows: kind, filter id and the filter's definition (a changed filter reloads it).
    private func customHomeRowSignature(_ config: HomeRowConfig) -> String {
        let hash = config.filterId.flatMap { savedFilters[$0] }?.hashValue ?? 0
        return "\(config.filterMode?.rawValue ?? "")|\(config.filterId ?? "")|\(hash)|\(config.sortRaw ?? "")"
    }

    /// Field, direction and display name of a kind's sort option, for a custom row built from a
    /// sort (`HomeRowConfig.sortRaw`). `nil` when the raw value is not one of the kind's options.
    static func customRowSortOption(mode: FilterMode?, raw: String?) -> (field: String, direction: String, name: String)? {
        guard let raw else { return nil }
        switch mode {
        case .scenes: return SceneSortOption(rawValue: raw).map { ($0.sortField, $0.direction, $0.displayName) }
        case .performers: return PerformerSortOption(rawValue: raw).map { ($0.sortField, $0.direction, $0.displayName) }
        case .studios: return StudioSortOption(rawValue: raw).map { ($0.sortField, $0.direction, $0.displayName) }
        case .galleries: return GallerySortOption(rawValue: raw).map { ($0.sortField, $0.direction, $0.displayName) }
        default: return nil
        }
    }

    private func loadCustomFilterHomeRowIfNeeded(config: HomeRowConfig, maxAge: TimeInterval) {
        // A sort row needs no saved filter.
        let filterKnown = config.filterId == nil && config.sortRaw != nil
            || config.filterId.flatMap { savedFilters[$0] } != nil
        // Saved filters are still on their way: the row waits (Home re-runs once they are in).
        if !filterKnown && !savedFiltersSettled { return }
        let key = config.storeKey
        let store = homeRowStore(for: config)
        let hasResult = homeRowScenes[key] != nil || homeRowPerformers[key] != nil
            || homeRowStudios[key] != nil || homeRowGalleries[key] != nil
        if hasResult, store.loadedSignature == customHomeRowSignature(config),
           let loadedAt = store.lastLoadedAt, Date().timeIntervalSince(loadedAt) < maxAge {
            return
        }
        fetchCustomFilterHomeRow(config: config, limit: 10)
    }

    /// The sort option a saved filter encodes for one list kind: the stashy `sortRaw`, then the
    /// filter's own `sortby` / direction matched against the kind's options. `nil` when none fits.
    static func savedFilterSortOption<S: CaseIterable>(
        _ filter: SavedFilter, _ type: S.Type,
        raw: (String) -> S?, field: (S) -> String, direction: (S) -> String
    ) -> S? {
        if let stored = filter.stashySortRaw, let option = raw(stored) { return option }
        guard let pair = filter.encodedSortPair else { return nil }
        var f = pair.field.lowercased()
        if f.hasPrefix("random") { return raw("random") }
        if f == "rating100" { f = "rating" }
        let d = pair.direction.uppercased()
        return S.allCases.first { field($0) == f && direction($0) == d }
    }

    /// Sort field + direction for a custom row. Options that need Stash 0.32 already fall back
    /// through their `sortField`; a field no option knows is only sent to a 0.32+ server.
    private func customHomeRowSort<S: CaseIterable>(
        _ filter: SavedFilter, _ type: S.Type, seed: RandomSeedKind,
        raw: (String) -> S?, field: (S) -> String, direction: (S) -> String,
        fallback: (field: String, direction: String)
    ) -> (field: String, direction: String) {
        var result = fallback
        if let option = Self.savedFilterSortOption(filter, type, raw: raw, field: field, direction: direction) {
            result = (field(option), direction(option))
        } else if StashServerCapabilities.supports032, let pair = filter.encodedSortPair {
            result = (pair.field, pair.direction.uppercased())
        }
        if result.field == "random" { result.field = randomSort(seed) }
        return result
    }

    private func finishCustomHomeRow(_ config: HomeRowConfig, signature: String) {
        let key = config.storeKey
        homeRowLoadingState[key] = false
        isFetchingHomeRows.remove(key)
        let store = homeRowStore(for: config)
        store.loadedSignature = signature
        store.lastLoadedAt = Date()
    }

    /// First page of a custom row: the saved filter's criteria and its own sort, for scenes,
    /// performers, studios or galleries. Stored under the row id, not under a row type.
    func fetchCustomFilterHomeRow(config: HomeRowConfig, limit: Int = 10) {
        let key = config.storeKey
        guard !isFetchingHomeRows.contains(key) else { return }
        let store = homeRowStore(for: config)
        let signature = customHomeRowSignature(config)

        // Built from a sort: no saved filter, the whole library in that order.
        let sortOnly = config.filterId == nil
            ? Self.customRowSortOption(mode: config.filterMode, raw: config.sortRaw) : nil
        let filter = config.filterId.flatMap { savedFilters[$0] }
        guard let mode = config.filterMode,
              sortOnly != nil || (filter != nil && filter?.mode == mode) else {
            // The filter is gone (deleted on the server): normal empty state with a hint.
            homeRowScenes[key] = []
            homeRowPerformers[key] = []
            homeRowStudios[key] = []
            homeRowGalleries[key] = []
            store.missingFilter = true
            finishCustomHomeRow(config, signature: signature)
            return
        }
        store.missingFilter = false

        var sort: (field: String, direction: String) = (sortOnly?.field ?? "", sortOnly?.direction ?? "")
        let queryName: String
        let filterKey: String
        switch mode {
        case .scenes:
            if sort.field == "random" { sort.field = randomSort(.scenes) }
            if let filter { sort = customHomeRowSort(filter, SceneSortOption.self, seed: .scenes,
                                     raw: { SceneSortOption(rawValue: $0) }, field: { $0.sortField }, direction: { $0.direction },
                                     fallback: ("date", "DESC")) }
            queryName = "findScenes"; filterKey = "scene_filter"
        case .performers:
            if sort.field == "random" { sort.field = randomSort(.performers) }
            if let filter { sort = customHomeRowSort(filter, PerformerSortOption.self, seed: .performers,
                                     raw: { PerformerSortOption(rawValue: $0) }, field: { $0.sortField }, direction: { $0.direction },
                                     fallback: ("name", "ASC")) }
            queryName = "findPerformers"; filterKey = "performer_filter"
        case .studios:
            if sort.field == "random" { sort.field = randomSort(.studios) }
            if let filter { sort = customHomeRowSort(filter, StudioSortOption.self, seed: .studios,
                                     raw: { StudioSortOption(rawValue: $0) }, field: { $0.sortField }, direction: { $0.direction },
                                     fallback: ("name", "ASC")) }
            queryName = "findStudios"; filterKey = "studio_filter"
        case .galleries:
            if sort.field == "random" { sort.field = randomSort(.galleries) }
            if let filter { sort = customHomeRowSort(filter, GallerySortOption.self, seed: .galleries,
                                     raw: { GallerySortOption(rawValue: $0) }, field: { $0.sortField }, direction: { $0.direction },
                                     fallback: ("date", "DESC")) }
            queryName = "findGalleries"; filterKey = "gallery_filter"
        default:
            homeRowLoadingState[key] = false
            return
        }

        var variables: [String: Any] = [
            "filter": [
                "page": 1,
                "per_page": limit,
                "sort": sort.field,
                "direction": sort.direction
            ]
        ]
        // `criteriaObjectFilter()` lives in the filter editor, which tvOS does not build
        // (custom rows are not offered there).
        #if os(tvOS)
        let rawCriteria = (filter?.object_filter?.value as? [String: Any]) ?? filter?.filterDict ?? [:]
        #else
        let rawCriteria = filter?.criteriaObjectFilter() ?? [:]
        #endif
        let criteria = sanitizeFilter(rawCriteria)
        if !criteria.isEmpty { variables[filterKey] = criteria }

        let body: [String: Any] = [
            "query": GraphQLQueries.queryWithFragments(queryName),
            "variables": variables
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            homeRowLoadingState[key] = false
            return
        }

        isFetchingHomeRows.insert(key)
        homeRowLoadingState[key] = true

        switch mode {
        case .scenes:
            performGraphQLQuery(query: bodyString) { [weak self] (response: AltScenesResponse?) in
                DispatchQueue.main.async {
                    self?.homeRowScenes[key] = response?.data?.findScenes?.scenes ?? []
                    self?.finishCustomHomeRow(config, signature: signature)
                }
            }
        case .performers:
            performGraphQLQuery(query: bodyString) { [weak self] (response: PerformersResponse?) in
                DispatchQueue.main.async {
                    self?.homeRowPerformers[key] = response?.data?.findPerformers.performers ?? []
                    self?.finishCustomHomeRow(config, signature: signature)
                }
            }
        case .studios:
            performGraphQLQuery(query: bodyString) { [weak self] (response: StudiosResponse?) in
                DispatchQueue.main.async {
                    self?.homeRowStudios[key] = response?.data?.findStudios.studios ?? []
                    self?.finishCustomHomeRow(config, signature: signature)
                }
            }
        default:
            performGraphQLQuery(query: bodyString) { [weak self] (response: GalleriesResponse?) in
                DispatchQueue.main.async {
                    self?.homeRowGalleries[key] = response?.data?.findGalleries.galleries ?? []
                    self?.finishCustomHomeRow(config, signature: signature)
                }
            }
        }
    }

    func mergeFilterWithCriteria(filter: SavedFilter?, performer: ScenePerformer? = nil, tags: [Tag] = [], studio: SceneStudio? = nil, mode: FilterMode = .scenes) -> SavedFilter {
        var baseDict: [String: Any] = [:]

        if let filter {
            if let dict = filter.filterDict {
                baseDict = dict
            } else if let obj = filter.object_filter, let objDict = obj.value as? [String: Any] {
                baseDict = objDict
            }
        }

        if let performer {
            AppLog.debug("🔍 mergeFilterWithCriteria: Forcing Performer \(performer.name) (\(performer.id))")
            // MultiCriterionInput — no `depth` (that field is only on HierarchicalMultiCriterionInput).
            baseDict["performers"] = ["modifier": "INCLUDES", "value": [performer.id]]
        }

        if !tags.isEmpty {
            AppLog.debug("🔍 mergeFilterWithCriteria: Forcing Tags \(tags.map { $0.name })")
            baseDict["tags"] = ["modifier": "INCLUDES", "value": tags.map(\.id), "depth": TagHierarchy.contentDepth]
        }

        if let studio {
            AppLog.debug("🔍 mergeFilterWithCriteria: Forcing Studio \(studio.name) (\(studio.id))")
            baseDict["studios"] = ["modifier": "INCLUDES", "value": [studio.id], "depth": StudioCountsStore.contentDepth]
        }

        let jsonValue: StashJSONValue? = {
            if JSONSerialization.isValidJSONObject(baseDict),
               let data = try? JSONSerialization.data(withJSONObject: baseDict),
               let decoded = try? JSONDecoder().decode(StashJSONValue.self, from: data) {
                return decoded
            }
            return filter?.object_filter
        }()

        return SavedFilter(
            id: filter?.id ?? "merged_temp",
            name: filter?.name ?? tr("merged_filter"),
            mode: mode,
            filter: filter?.filter,
            object_filter: jsonValue,
            ui_options: filter?.ui_options,
            find_filter: filter?.find_filter
        )
    }
    
    func sanitizeFilter(_ dict: [String: Any], isMarker: Bool = false) -> [String: Any] {
        return FilterMapper.sanitize(dict, isMarker: isMarker)
    }


    func fetchPerformerGalleries(performerId: String, sortBy: GallerySortOption = .dateDesc, isInitialLoad: Bool = true, filter: SavedFilter? = nil, liveFilter: [String: Any]? = nil) {
        if isInitialLoad {
            currentPerformerGalleryPage = 1
            currentPerformerGallerySortOption = sortBy
            currentPerformerGalleryFilter = filter
            currentPerformerGalleryLive = liveFilter ?? [:]
            // performerGalleries = []
            totalPerformerGalleries = 0
            isLoadingPerformerGalleries = true
            hasMorePerformerGalleries = true
            errorMessage = nil
        } else {
            isLoadingMorePerformerGalleries = true
        }
        
        let page = isInitialLoad ? 1 : currentPerformerGalleryPage + 1
        
        // Sort Logic
        let sortByToUse = isInitialLoad ? sortBy : currentPerformerGallerySortOption
        let sortField = sortByToUse.sortField == "random" ? randomSort(.galleries) : sortByToUse.sortField
        let sortDirection = sortByToUse.direction
        
        // Find galleries with performer filter
        let query = GraphQLQueries.queryWithFragments("findGalleries")
        let scope: [String: Any] = [
            "performers": [
                "value": [performerId],
                "modifier": "INCLUDES"
            ]
        ]
        let effSaved = isInitialLoad ? filter : currentPerformerGalleryFilter
        let effLive = isInitialLoad ? (liveFilter ?? [:]) : currentPerformerGalleryLive
        let galleryFilterMerged = mergeDetailScopeWithSavedAndLiveFilters(
            scope: scope,
            saved: effSaved,
            live: effLive.isEmpty ? nil : effLive
        )
        
        let variables: [String: Any] = [
            "filter": [
                "page": page,
                "per_page": 20,
                "sort": sortField,
                "direction": sortDirection
            ],
            "gallery_filter": galleryFilterMerged
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            DispatchQueue.main.async {
                self.isLoadingPerformerGalleries = false
                self.isLoadingMorePerformerGalleries = false
                self.hasMorePerformerGalleries = false
            }
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: GalleriesResponse?) in
            if let result = response?.data?.findGalleries {
                DispatchQueue.main.async {
                    if isInitialLoad {
                        self.performerGalleries = result.galleries
                        self.totalPerformerGalleries = result.count
                        self.errorMessage = nil // Clear error on success
                    } else {
                        self.performerGalleries.append(contentsOf: result.galleries)
                    }
                    
                    self.hasMorePerformerGalleries = result.galleries.count == 20
                    self.currentPerformerGalleryPage = page
                    self.isLoadingPerformerGalleries = false
                    self.isLoadingMorePerformerGalleries = false
                }
            } else {
                DispatchQueue.main.async {
                    self.isLoadingPerformerGalleries = false
                    self.isLoadingMorePerformerGalleries = false
                    self.hasMorePerformerGalleries = false
                }
            }
        }
    }
    
    func loadMorePerformerGalleries(performerId: String) {
        if !isLoadingPerformerGalleries && hasMorePerformerGalleries {
            fetchPerformerGalleries(performerId: performerId, sortBy: currentPerformerGallerySortOption, isInitialLoad: false)
        }
    }
    
    
    func fetchStudioGalleries(studioId: String, sortBy: GallerySortOption = .dateDesc, isInitialLoad: Bool = true, filter: SavedFilter? = nil, liveFilter: [String: Any]? = nil) {
        if isInitialLoad {
            currentStudioGalleryPage = 1
            currentStudioGallerySortOption = sortBy
            currentStudioGalleryFilter = filter
            currentStudioGalleryLive = liveFilter ?? [:]
            totalStudioGalleries = 0
            isLoadingStudioGalleries = true
            hasMoreStudioGalleries = true
        } else {
            isLoadingStudioGalleries = true
        }
        errorMessage = nil
        
        let page = isInitialLoad ? 1 : currentStudioGalleryPage + 1
        
        // Sort Logic
        let sortByToUse = isInitialLoad ? sortBy : currentStudioGallerySortOption
        let sortField = sortByToUse.sortField == "random" ? randomSort(.galleries) : sortByToUse.sortField
        let sortDirection = sortByToUse.direction
        
        // Find galleries with studio filter
        let query = GraphQLQueries.queryWithFragments("findGalleries")
        let scope: [String: Any] = [
            "studios": [
                "value": [studioId],
                "modifier": "INCLUDES",
                "depth": StudioCountsStore.contentDepth
            ]
        ]
        let effSaved = isInitialLoad ? filter : currentStudioGalleryFilter
        let effLive = isInitialLoad ? (liveFilter ?? [:]) : currentStudioGalleryLive
        let galleryFilterMerged = mergeDetailScopeWithSavedAndLiveFilters(
            scope: scope,
            saved: effSaved,
            live: effLive.isEmpty ? nil : effLive
        )
        
        let variables: [String: Any] = [
            "filter": [
                "page": page,
                "per_page": 20,
                "sort": sortField,
                "direction": sortDirection
            ],
            "gallery_filter": galleryFilterMerged
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            return
        }
        performGraphQLQuery(query: bodyString) { (response: GalleriesResponse?) in
            if let result = response?.data?.findGalleries {
    
                DispatchQueue.main.async {
                    if isInitialLoad {
                        self.studioGalleries = result.galleries
                        self.totalStudioGalleries = result.count
                        self.errorMessage = nil // Clear error on success
                    } else {
                        self.studioGalleries.append(contentsOf: result.galleries)
                    }
                    
                    self.hasMoreStudioGalleries = result.galleries.count == 20
                    self.currentStudioGalleryPage = page
                    self.isLoadingStudioGalleries = false
                }
            } else {
                DispatchQueue.main.async {
                    self.isLoadingStudioGalleries = false
                }
            }
        }
    }
    
    func loadMoreStudioGalleries(studioId: String) {
        if !isLoadingStudioGalleries && hasMoreStudioGalleries {
            fetchStudioGalleries(studioId: studioId, sortBy: currentStudioGallerySortOption, isInitialLoad: false)
        }
    }
    
    func fetchPerformerScenes(
        performerId: String,
        sortBy: SceneSortOption = .dateDesc,
        isInitialLoad: Bool = true,
        filter: SavedFilter? = nil,
        liveFilter: [String: Any]? = nil,
        searchQuery: String? = nil
    ) {
        // Prevent parallel page loads (tvOS detail grids fire onAppear aggressively).
        if !isInitialLoad && isLoadingPerformerScenes { return }

        if isInitialLoad {
            currentPerformerScenePage = 1
            currentPerformerSceneSortOption = sortBy
            currentPerformerDetailFilter = filter
            currentPerformerDetailSceneLiveFilter = liveFilter ?? [:]
            if let sq = searchQuery {
                currentPerformerSceneSearchQuery = sq
            }
            // performerScenes = [] <-- Don't clear to keep navigation stable
            isLoadingPerformerScenes = true
        } else {
            isLoadingPerformerScenes = true
        }
        
        let page = isInitialLoad ? 1 : currentPerformerScenePage + 1
        errorMessage = nil
        
        let query = GraphQLQueries.queryWithFragments("findScenes")
        
        var filterDict: [String: Any] = [
            "page": page,
            "per_page": scenesPerPage,
            "sort": sortBy.sortField == "random" ? randomSort(.scenes) : sortBy.sortField,
            "direction": sortBy.direction
        ]
        if !currentPerformerSceneSearchQuery.isEmpty {
            filterDict["q"] = currentPerformerSceneSearchQuery
        }
        
        var sceneFilter: [String: Any] = [:]
        
        if let savedFilter = currentPerformerDetailFilter {
            if let dict = savedFilter.filterDict {
                sceneFilter = sanitizeFilter(dict)
            } else if let obj = savedFilter.object_filter, let objDict = obj.value as? [String: Any] {
                sceneFilter = sanitizeFilter(objDict)
            }
        }
        
        if !currentPerformerDetailSceneLiveFilter.isEmpty {
            for (key, value) in currentPerformerDetailSceneLiveFilter {
                sceneFilter[key] = value
            }
        }
        
        // Hard bind: always last so saved/live criteria cannot drop the performer scope.
        sceneFilter["performers"] = [
            "modifier": "INCLUDES",
            "value": [performerId]
        ]
        sceneFilter = sanitizeFilter(sceneFilter)
        
        let variables: [String: Any] = [
            "filter": filterDict,
            "scene_filter": sceneFilter
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            DispatchQueue.main.async {
                self.isLoadingPerformerScenes = false
                self.hasMorePerformerScenes = false
                if isInitialLoad { self.performerDetailScenesInitialFetchCompleted = true }
            }
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: AltScenesResponse?) in
            if let scenesResult = response?.data?.findScenes {
                DispatchQueue.main.async {
                    if isInitialLoad {
                        self.performerScenes = scenesResult.scenes
                        self.totalPerformerScenes = scenesResult.count
                    } else {
                        self.performerScenes.append(contentsOf: scenesResult.scenes)
                    }
                    
                    // Check if there are more pages
                    self.hasMorePerformerScenes = scenesResult.scenes.count == self.scenesPerPage
                    self.currentPerformerScenePage = page
                    
                    if isInitialLoad {
                        self.isLoadingPerformerScenes = false
                        self.performerDetailScenesInitialFetchCompleted = true
                        self.errorMessage = nil // Clear error on success
                    } else {
                        self.isLoadingPerformerScenes = false
                    }
                }
            } else {
                DispatchQueue.main.async {
                    if isInitialLoad {
                        self.isLoadingPerformerScenes = false
                    } else {
                        self.isLoadingPerformerScenes = false
                    }
                    self.hasMorePerformerScenes = false
                    if isInitialLoad { self.performerDetailScenesInitialFetchCompleted = true }
                    self.errorMessage = tr("error_load_performer_scenes")
                }
            }
        }
    }
    
    func loadMorePerformerScenes(performerId: String) {
        if !isLoadingPerformerScenes && hasMorePerformerScenes {
            fetchPerformerScenes(performerId: performerId, sortBy: currentPerformerSceneSortOption, isInitialLoad: false)
        }
    }
    
    // MARK: - Detail Content Fetching
    
    /// Merges optional saved filter with `scope` (parent-entity constraint wins on key collision), then applies `live`.
    func mergeDetailScopeWithSavedAndLiveFilters(scope: [String: Any], saved: SavedFilter?, live: [String: Any]?) -> [String: Any] {
        var merged: [String: Any] = [:]
        if let saved {
            if let dict = saved.filterDict {
                merged = sanitizeFilter(dict)
            } else if let obj = saved.object_filter, let d = obj.value as? [String: Any] {
                merged = sanitizeFilter(d)
            }
            // A root OR would be ORed with the page scope set next to it. Same as
            // `FilterCriteriaDocument.isolatingRootOr`, inlined: that type is not in the tvOS target.
            if merged["OR"] != nil { merged = ["AND": merged] }
        }
        for (k, v) in scope {
            merged[k] = v
        }
        if let live {
            for (k, v) in live {
                merged[k] = v
            }
        }
        return sanitizeFilter(merged)
    }
    
    func fetchDetailStudios(
        performerId: String? = nil,
        tagId: String? = nil,
        parentStudioId: String? = nil,
        groupId: String? = nil,
        sortBy: StudioSortOption = .nameAsc,
        isInitialLoad: Bool = true,
        filter: SavedFilter? = nil,
        liveFilter: [String: Any]? = nil
    ) {
        if isInitialLoad {
            currentDetailStudioPage = 1
            currentDetailStudioSortOption = sortBy
            detailStudios = []
            isLoadingDetailStudios = true
            hasMoreDetailStudios = true
        } else {
            isLoadingDetailStudios = true
        }
        
        let page = isInitialLoad ? 1 : currentDetailStudioPage + 1
        let sortsBySceneCountAll = Self.sortsBySceneCountAll((isInitialLoad ? sortBy : currentDetailStudioSortOption).sortField)
        let query = sortsBySceneCountAll ? GraphQLQueries.findStudiosWithSceneCountAll : GraphQLQueries.queryWithFragments("findStudios")
        
        var studioScope: [String: Any] = [:]
        if let pid = performerId {
            // StudioFilterType has no `performers`: the performer's studios are those of their scenes.
            studioScope["scenes_filter"] = ["performers": ["value": [pid], "modifier": "INCLUDES"]]
        }
        if let tid = tagId {
            studioScope["tags"] = ["value": [tid], "modifier": "INCLUDES", "depth": TagHierarchy.contentDepth]
        }
        if let psid = parentStudioId {
            // `parents` is the criterion; StudioFilterType has no `parent_id`.
            studioScope["parents"] = ["value": [psid], "modifier": "INCLUDES"]
        }
        if let gid = groupId {
            studioScope["groups"] = ["value": [gid], "modifier": "INCLUDES"]
        }
        
        let sortToUse = isInitialLoad ? sortBy : currentDetailStudioSortOption
        let sortField = sortToUse.sortField == "random" ? randomSort(.studios) : sortToUse.sortField
        let studioFilterMerged = mergeDetailScopeWithSavedAndLiveFilters(scope: studioScope, saved: filter, live: liveFilter)
        
        let variables: [String: Any] = [
            "filter": ["page": page, "per_page": sortsBySceneCountAll ? -1 : 20, "sort": sortField, "direction": sortToUse.direction],
            "studio_filter": studioFilterMerged
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            DispatchQueue.main.async {
                self.isLoadingDetailStudios = false
                self.hasMoreDetailStudios = false
            }
            return
        }

        performGraphQLQuery(query: bodyString) { (response: StudiosResponse?) in
            DispatchQueue.main.async {
                if let result = response?.data?.findStudios {
                    if isInitialLoad {
                        self.detailStudios = sortsBySceneCountAll
                            ? Self.sortedBySceneCountAll(result.studios, ascending: sortToUse.direction == "ASC")
                            : result.studios
                        self.totalDetailStudios = result.count
                    } else {
                        self.detailStudios.append(contentsOf: result.studios)
                    }
                    self.hasMoreDetailStudios = !sortsBySceneCountAll && result.studios.count == 20
                    self.currentDetailStudioPage = page
                } else {
                    self.hasMoreDetailStudios = false
                }
                self.isLoadingDetailStudios = false
            }
        }
    }
    
    func fetchDetailTags(
        performerId: String? = nil,
        studioId: String? = nil,
        groupId: String? = nil,
        parentTagId: String? = nil,
        sortBy: TagSortOption = .nameAsc,
        isInitialLoad: Bool = true,
        filter: SavedFilter? = nil,
        liveFilter: [String: Any]? = nil
    ) {
        if isInitialLoad {
            currentDetailTagPage = 1
            currentDetailTagSortOption = sortBy
            detailTags = []
            isLoadingDetailTags = true
            hasMoreDetailTags = true
        } else {
            isLoadingDetailTags = true
        }
        
        let page = isInitialLoad ? 1 : currentDetailTagPage + 1
        let query = GraphQLQueries.tagQuery("findTags")
        
        var tagScope: [String: Any] = [:]
        if let parentId = parentTagId {
            // The direct sub-tags of a tag (its "Sub-Tags" section).
            tagScope["parents"] = ["value": [parentId], "modifier": "INCLUDES", "depth": 0]
        }
        if let pid = performerId {
            // TagFilterType has no `performers`: the performer's tags are those of their scenes.
            tagScope["scenes_filter"] = ["performers": ["value": [pid], "modifier": "INCLUDES"]]
        }
        if let sid = studioId {
            // TagFilterType has no `studios`: the studio's tags are those of its scenes.
            tagScope["scenes_filter"] = ["studios": ["value": [sid], "modifier": "INCLUDES", "depth": StudioCountsStore.contentDepth]]
        }
        if let gid = groupId {
            tagScope["groups"] = ["value": [gid], "modifier": "INCLUDES"]
        }
        
        let sortToUse = isInitialLoad ? sortBy : currentDetailTagSortOption
        let sortField = sortToUse.sortField == "random" ? randomSort(.tags) : sortToUse.sortField
        let tagFilterMerged = mergeDetailScopeWithSavedAndLiveFilters(scope: tagScope, saved: filter, live: liveFilter)
        
        let variables: [String: Any] = [
            "filter": ["page": page, "per_page": 40, "sort": sortField, "direction": sortToUse.direction],
            "tag_filter": tagFilterMerged
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            DispatchQueue.main.async {
                self.isLoadingDetailTags = false
                self.hasMoreDetailTags = false
            }
            return
        }

        performGraphQLQuery(query: bodyString) { (response: TagsResponse?) in
            DispatchQueue.main.async {
                if let result = response?.data?.findTags {
                    if isInitialLoad {
                        self.detailTags = result.tags
                        self.totalDetailTags = result.count
                    } else {
                        self.detailTags.append(contentsOf: result.tags)
                    }
                    self.hasMoreDetailTags = result.tags.count == 40
                    self.currentDetailTagPage = page
                } else {
                    self.hasMoreDetailTags = false
                }
                self.isLoadingDetailTags = false
            }
        }
    }
    
    func fetchDetailGroups(performerId: String? = nil, tagId: String? = nil, studioId: String? = nil, groupId: String? = nil, isInitialLoad: Bool = true) {
        if isInitialLoad {
            currentDetailGroupPage = 1
            detailGroups = []
            isLoadingDetailGroups = true
            hasMoreDetailGroups = true
        } else {
            isLoadingDetailGroups = true
        }
        
        let page = isInitialLoad ? 1 : currentDetailGroupPage + 1
        let query = GraphQLQueries.queryWithFragments("findGroups")
        
        var groupFilter: [String: Any] = [:]
        if let pid = performerId {
            groupFilter["performers"] = ["value": [pid], "modifier": "INCLUDES"]
        }
        if let tid = tagId {
            groupFilter["tags"] = ["value": [tid], "modifier": "INCLUDES", "depth": TagHierarchy.contentDepth]
        }
        if let sid = studioId {
            groupFilter["studios"] = ["value": [sid], "modifier": "INCLUDES", "depth": StudioCountsStore.contentDepth]
        }
        if let gid = groupId {
             groupFilter["id"] = ["value": [gid], "modifier": "NOT_EQUALS"] // Don't show self in sub-groups?
        }
        
        let variables: [String: Any] = [
            "filter": ["page": page, "per_page": 20, "sort": "name", "direction": "ASC"],
            "group_filter": groupFilter
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            DispatchQueue.main.async {
                self.isLoadingDetailGroups = false
                self.hasMoreDetailGroups = false
            }
            return
        }

        performGraphQLQuery(query: bodyString) { (response: GroupsResponse?) in
            DispatchQueue.main.async {
                if let result = response?.data?.findGroups {
                    if isInitialLoad {
                        self.detailGroups = result.groups
                        self.totalDetailGroups = result.count
                    } else {
                        self.detailGroups.append(contentsOf: result.groups)
                    }
                    self.hasMoreDetailGroups = result.groups.count == 20
                    self.currentDetailGroupPage = page
                } else {
                    self.hasMoreDetailGroups = false
                }
                self.isLoadingDetailGroups = false
            }
        }
    }
    
    func fetchDetailPerformers(
        tagId: String? = nil,
        studioId: String? = nil,
        groupId: String? = nil,
        sortBy: PerformerSortOption = .nameAsc,
        isInitialLoad: Bool = true,
        filter: SavedFilter? = nil,
        liveFilter: [String: Any]? = nil
    ) {
        if isInitialLoad {
            currentDetailPerformerPage = 1
            currentDetailPerformerSortOption = sortBy
            detailPerformers = []
            isLoadingDetailPerformers = true
            hasMoreDetailPerformers = true
        } else {
            isLoadingDetailPerformers = true
        }
        
        let page = isInitialLoad ? 1 : currentDetailPerformerPage + 1
        let query = GraphQLQueries.queryWithFragments("findPerformers")
        
        var performerScope: [String: Any] = [:]
        if let tid = tagId {
            // A tag's page: with "Include sub-tag content" also the performers of its sub-tags.
            performerScope["tags"] = ["value": [tid], "modifier": "INCLUDES", "depth": TagHierarchy.contentDepth]
        }
        if let sid = studioId {
            performerScope["studios"] = ["value": [sid], "modifier": "INCLUDES", "depth": StudioCountsStore.contentDepth]
        }
        if let gid = groupId {
            performerScope["groups"] = ["value": [gid], "modifier": "INCLUDES"]
        }
        
        let sortByToUse = isInitialLoad ? sortBy : currentDetailPerformerSortOption
        let sortField = sortByToUse.sortField == "random" ? randomSort(.performers) : sortByToUse.sortField
        let performerFilterMerged = mergeDetailScopeWithSavedAndLiveFilters(scope: performerScope, saved: filter, live: liveFilter)
        
        let variables: [String: Any] = [
            "filter": ["page": page, "per_page": 20, "sort": sortField, "direction": sortByToUse.direction],
            "performer_filter": performerFilterMerged
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else { return }
              
        performGraphQLQuery(query: bodyString) { (response: PerformersResponse?) in
            DispatchQueue.main.async {
                if let result = response?.data?.findPerformers {
                    if isInitialLoad {
                        self.detailPerformers = result.performers
                        self.totalDetailPerformers = result.count
                    } else {
                        self.detailPerformers.append(contentsOf: result.performers)
                    }
                    self.hasMoreDetailPerformers = result.performers.count == 20
                    self.currentDetailPerformerPage = page
                }
                self.isLoadingDetailPerformers = false
            }
        }
    }
    
    func fetchDetailImages(performerId: String? = nil, tagId: String? = nil, studioId: String? = nil, groupId: String? = nil, sortBy: ImageSortOption = .dateDesc, isInitialLoad: Bool = true, filter: SavedFilter? = nil, liveFilter: [String: Any]? = nil) {
        if isInitialLoad {
            currentDetailImagePage = 1
            currentDetailImageSortOption = sortBy
            detailImagesActiveFilter = filter
            detailImagesActiveLive = liveFilter ?? [:]
            detailImages = []
            isLoadingDetailImages = true
            hasMoreDetailImages = true
        } else {
            isLoadingDetailImages = true
        }

        imageFindListError = nil
        
        let page = isInitialLoad ? 1 : currentDetailImagePage + 1
        let query = GraphQLQueries.queryWithFragments("findImages")
        
        var imageScope: [String: Any] = [:]
        if let pid = performerId {
            imageScope["performers"] = ["value": [pid], "modifier": "INCLUDES"]
        }
        if let tid = tagId {
            imageScope["tags"] = ["value": [tid], "modifier": "INCLUDES", "depth": TagHierarchy.contentDepth]
        }
        if let sid = studioId {
            imageScope["studios"] = ["value": [sid], "modifier": "INCLUDES", "depth": StudioCountsStore.contentDepth]
        }
        if let gid = groupId {
            imageScope["groups"] = ["value": [gid], "modifier": "INCLUDES"]
        }
        
        let effSaved = isInitialLoad ? filter : detailImagesActiveFilter
        let effLive = isInitialLoad ? (liveFilter ?? [:]) : detailImagesActiveLive
        let imageFilterMerged = mergeDetailScopeWithSavedAndLiveFilters(
            scope: imageScope,
            saved: effSaved,
            live: effLive.isEmpty ? nil : effLive
        )
        
        let sortByToUse = isInitialLoad ? sortBy : currentDetailImageSortOption
        let variables: [String: Any] = [
            "filter": [
                "page": page,
                "per_page": 40,
                "sort": sortByToUse.sortField == "random" ? randomSort(.images) : sortByToUse.sortField,
                "direction": sortByToUse.direction
            ],
            "image_filter": imageFilterMerged
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            DispatchQueue.main.async {
                self.isLoadingDetailImages = false
                let msg = tr("error_load_images")
                self.imageFindListError = msg
                self.errorMessage = msg
            }
            return
        }
              
        performGraphQLQuery(query: bodyString, clearsGlobalErrorMessageOnStart: false) { (response: ImagesResponse?) in
            DispatchQueue.main.async {
                if let result = response?.data?.findImages {
                    if isInitialLoad {
                        self.detailImages = result.images
                        self.totalDetailImages = result.count
                    } else {
                        self.detailImages.append(contentsOf: result.images)
                    }
                    self.hasMoreDetailImages = result.images.count == 40
                    self.currentDetailImagePage = page
                    self.errorMessage = nil
                    self.imageFindListError = nil
                } else {
                    self.hasMoreDetailImages = false
                    let msg = self.errorMessage ?? tr("error_load_images")
                    self.imageFindListError = msg
                    if self.errorMessage == nil {
                        self.errorMessage = msg
                    }
                }
                self.isLoadingDetailImages = false
            }
        }
    }
    
    func fetchPerformer(performerId: String, completion: @escaping (Performer?) -> Void) {
        let performerQuery = GraphQLQueries.queryWithFragments("findPerformers")
        
        let variables: [String: Any] = ["ids": [performerId]]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": performerQuery, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(nil)
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: PerformersByIdsResponse?) in
            DispatchQueue.main.async {
                if let performer = response?.data?.findPerformers.performers.first {
                    completion(performer)
                } else {
                    AppLog.error("❌ Performer mit ID \(performerId) nicht gefunden")
                    completion(nil)
                }
            }
        }
    }
    
    func fetchStudioScenes(
        studioId: String,
        sortBy: SceneSortOption = .dateDesc,
        isInitialLoad: Bool = true,
        filter: SavedFilter? = nil,
        liveFilter: [String: Any]? = nil,
        searchQuery: String? = nil
    ) {
        if !isInitialLoad && isLoadingStudioScenes { return }

        if isInitialLoad {
            currentStudioScenePage = 1
            currentStudioSceneSortOption = sortBy
            currentStudioDetailFilter = filter
            currentStudioDetailSceneLiveFilter = liveFilter ?? [:]
            if let sq = searchQuery {
                currentStudioSceneSearchQuery = sq
            }
            isLoadingStudioScenes = true
        } else {
            isLoadingStudioScenes = true
        }
        
        let page = isInitialLoad ? 1 : currentStudioScenePage + 1
        errorMessage = nil
        
        let query = GraphQLQueries.queryWithFragments("findScenes")
        
        var filterDict: [String: Any] = [
            "page": page,
            "per_page": scenesPerPage,
            "sort": sortBy.sortField == "random" ? randomSort(.scenes) : sortBy.sortField,
            "direction": sortBy.direction
        ]
        if !currentStudioSceneSearchQuery.isEmpty {
            filterDict["q"] = currentStudioSceneSearchQuery
        }
        
        var sceneFilter: [String: Any] = [:]
        
        if let savedFilter = currentStudioDetailFilter {
            if let dict = savedFilter.filterDict {
                sceneFilter = sanitizeFilter(dict)
            } else if let obj = savedFilter.object_filter, let objDict = obj.value as? [String: Any] {
                sceneFilter = sanitizeFilter(objDict)
            }
        }
        
        if !currentStudioDetailSceneLiveFilter.isEmpty {
            for (key, value) in currentStudioDetailSceneLiveFilter {
                sceneFilter[key] = value
            }
        }
        
        sceneFilter["studios"] = [
            "modifier": "INCLUDES",
            "value": [studioId],
            "depth": StudioCountsStore.contentDepth
        ]
        sceneFilter = sanitizeFilter(sceneFilter)
        
        let variables: [String: Any] = [
            "filter": filterDict,
            "scene_filter": sceneFilter
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: AltScenesResponse?) in
            if let scenesResult = response?.data?.findScenes {
                DispatchQueue.main.async {
                    if isInitialLoad {
                        self.studioScenes = scenesResult.scenes
                        self.totalStudioScenes = scenesResult.count
                    } else {
                        self.studioScenes.append(contentsOf: scenesResult.scenes)
                    }
                    
                    // Check if there are more pages
                    self.hasMoreStudioScenes = scenesResult.scenes.count == self.scenesPerPage
                    self.currentStudioScenePage = page
                    
                    if isInitialLoad {
                        self.isLoadingStudioScenes = false
                        self.errorMessage = nil // Clear error on success
                    } else {
                        self.isLoadingStudioScenes = false
                    }
                }
            } else {
                DispatchQueue.main.async {
                    if isInitialLoad {
                        self.isLoadingStudioScenes = false
                    } else {
                        self.isLoadingStudioScenes = false
                    }
                    self.errorMessage = tr("error_load_studio_scenes")
                }
            }
        }
    }
    
    func loadMoreStudioScenes(studioId: String) {
        if !isLoadingStudioScenes && hasMoreStudioScenes {
            fetchStudioScenes(studioId: studioId, sortBy: currentStudioSceneSortOption, isInitialLoad: false)
        }
    }
    
    // Search query state for performers
    private var currentPerformerSearchQuery: String = ""
    
    func fetchPerformers(sortBy: PerformerSortOption = .nameAsc, searchQuery: String = "", isInitialLoad: Bool = true, filter: SavedFilter? = nil, liveFilter: [String: Any]? = nil) {
        if isInitialLoad {
            currentPerformerPage = 1
            performers = []
            totalPerformers = 0
            isLoadingPerformers = true
            performersFetchGeneration += 1
            isLoadingMorePerformers = false
            hasMorePerformers = true
            currentPerformerSortOption = sortBy
            currentPerformerFilter = filter
            currentPerformerSearchQuery = searchQuery
            currentPerformerLiveFilter = liveFilter ?? [:]
        } else {
            isLoadingPerformers = true
        }
        
        loadPerformersPage(page: isInitialLoad ? 1 : currentPerformerPage + 1, sortBy: currentPerformerSortOption, searchQuery: currentPerformerSearchQuery)
    }
    
    func loadMorePerformers() {
        guard !isLoadingMorePerformers && hasMorePerformers else { return }
        currentPerformerPage += 1
        loadPerformersPage(page: currentPerformerPage, sortBy: currentPerformerSortOption, searchQuery: currentPerformerSearchQuery)
    }
    
    private func loadPerformersPage(page: Int, sortBy: PerformerSortOption, searchQuery: String = "") {
        let isInitialLoad = (page == 1)
        if isInitialLoad {
            isLoadingPerformers = true
        } else {
            isLoadingMorePerformers = true
        }
        errorMessage = nil
        let generation = performersFetchGeneration
        
        let query = GraphQLQueries.queryWithFragments("findPerformers")
        // Moderate page size keeps initial GraphQL payloads light; pagination loads more via `loadMorePerformers`.
        let effectivePerPage = performersPerPage
        
        var filterDict: [String: Any] = [
            "page": page,
            "per_page": effectivePerPage,
            "sort": sortBy.sortField == "random" ? randomSort(.performers) : sortBy.sortField,
            "direction": sortBy.direction
        ]
        if !searchQuery.isEmpty {
            filterDict["q"] = searchQuery
        }
        
        var variables: [String: Any] = [
            "filter": filterDict
        ]
        
        if let savedFilter = currentPerformerFilter {
            if let dict = savedFilter.filterDict {
                let sanitized = sanitizeFilter(dict)
                AppLog.debug("🔍 PERFORMER filterDict raw: \(dict)")
                AppLog.debug("🔍 PERFORMER filterDict sanitized: \(sanitized)")
                variables["performer_filter"] = sanitized
            } else if let obj = savedFilter.object_filter, let objDict = obj.value as? [String: Any] {
                AppLog.debug("🔍 PERFORMER object_filter raw: \(objDict)")
                let sanitized = sanitizeFilter(objDict)
                AppLog.debug("🔍 PERFORMER object_filter sanitized: \(sanitized)")
                variables["performer_filter"] = sanitized
            }
        }
        
        if !currentPerformerLiveFilter.isEmpty {
            var merged = (variables["performer_filter"] as? [String: Any]) ?? [:]
            for (key, value) in currentPerformerLiveFilter { merged[key] = value }
            variables["performer_filter"] = sanitizeFilter(merged)
        }
        
        let body: [String: Any] = [
            "query": query,
            "variables": variables
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            if isInitialLoad {
                isLoadingPerformers = false
            } else {
                isLoadingMorePerformers = false
            }
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: PerformersResponse?) in
            if let performersResult = response?.data?.findPerformers {
                DispatchQueue.main.async {
                    guard generation == self.performersFetchGeneration else { return }
                    if isInitialLoad {
                        self.performers = performersResult.performers
                        self.totalPerformers = performersResult.count
                        self.errorMessage = nil // Clear error on success
                    } else {
                        self.performers.append(contentsOf: performersResult.performers)
                    }
                    
                    self.hasMorePerformers = performersResult.performers.count == effectivePerPage
                    
                    if isInitialLoad {
                        self.isLoadingPerformers = false
                    } else {
                        self.isLoadingMorePerformers = false
                    }
                }
            } else {
                DispatchQueue.main.async {
                    guard generation == self.performersFetchGeneration else { return }
                    // Give a failed page back so the next loadMore retries it (only when loadMore advanced the counter)
                    if !isInitialLoad && self.currentPerformerPage == page { self.currentPerformerPage -= 1 }
                    self.isLoadingPerformers = false
                    self.isLoadingMorePerformers = false
                }
            }
        }
    }
    
    // Search query state for studios
    // Search query state for studios
    private var currentStudioSearchQuery: String = ""
    
    func fetchStudio(studioId: String, completion: @escaping (Studio?) -> Void) {
        let query = GraphQLQueries.queryWithFragments("findStudio")
        
        let variables: [String: Any] = ["id": studioId]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(nil)
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: SingleStudioResponse?) in
            DispatchQueue.main.async {
                completion(response?.data?.findStudio)
            }
        }
    }
    
    func fetchTag(tagId: String, completion: @escaping (Tag?) -> Void) {
        let query = GraphQLQueries.tagQuery("findTag")
        
        let variables: [String: Any] = ["id": tagId]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(nil)
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: SingleTagResponse?) in
            DispatchQueue.main.async {
                completion(response?.data?.findTag)
            }
        }
    }
    
    func fetchStudios(sortBy: StudioSortOption = .nameAsc, searchQuery: String = "", isInitialLoad: Bool = true, filter: SavedFilter? = nil, liveFilter: [String: Any]? = nil) {
        if isInitialLoad {
            currentStudioPage = 1
            currentStudioSortOption = sortBy
            currentStudioSearchQuery = searchQuery
            currentStudioFilter = filter
            hasMoreStudios = true
            studios = []
            isLoadingStudios = true
            studiosFetchGeneration += 1
            isLoadingMoreStudios = false
            currentStudioLiveFilter = liveFilter ?? [:]
        } else {
            isLoadingStudios = true
        }
        
        loadStudiosPage(page: isInitialLoad ? 1 : currentStudioPage + 1, sortBy: currentStudioSortOption, searchQuery: currentStudioSearchQuery, filter: currentStudioFilter)
    }
    
    func loadMoreStudios() {
        guard !isLoadingMoreStudios && hasMoreStudios else { return }
        currentStudioPage += 1
        loadStudiosPage(page: currentStudioPage, sortBy: currentStudioSortOption, searchQuery: currentStudioSearchQuery, filter: currentStudioFilter)
    }
    
    /// Scene count sort while "Include sub-studio content" is on: sorted here, over all levels.
    static func sortsBySceneCountAll(_ sortField: String) -> Bool {
        sortField == "scenes_count" && StudioCountsStore.includesSubStudioContent
    }

    /// By scenes including sub-studios, the name as tie-breaker.
    static func sortedBySceneCountAll(_ studios: [Studio], ascending: Bool) -> [Studio] {
        studios.sorted { a, b in
            let x = a.sceneCountAll ?? a.sceneCount, y = b.sceneCountAll ?? b.sceneCount
            if x != y { return ascending ? x < y : x > y }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    private func loadStudiosPage(page: Int, sortBy: StudioSortOption, searchQuery: String = "", filter: SavedFilter? = nil) {
        let isInitialLoad = (page == 1)
        if isInitialLoad {
            isLoadingStudios = true
        } else {
            isLoadingMoreStudios = true
        }
        errorMessage = nil
        let generation = studiosFetchGeneration
        
        var studioFilter: [String: Any] = [:]
        
        // Use saved filter if provided
        if let savedFilter = filter {
            if let dict = savedFilter.filterDict {
                studioFilter = sanitizeFilter(dict)
            } else if let obj = savedFilter.object_filter, let objDict = obj.value as? [String: Any] {
                studioFilter = sanitizeFilter(objDict)
            }
        }
        
        // "Include sub-studio content" with the scene count sort: the server only knows a
        // studio's own scenes, so the whole list comes in one page and is sorted here.
        let sortsBySceneCountAll = Self.sortsBySceneCountAll(sortBy.sortField)

        // Variables for GraphQL - search query goes in FindFilterType, not StudioFilterType
        var filterParams: [String: Any] = [
            "page": page,
            "per_page": sortsBySceneCountAll ? -1 : studiosPerPage,
            "sort": sortBy.sortField == "random" ? randomSort(.studios) : sortBy.sortField,
            "direction": sortBy.direction
        ]
        
        // Add search query to FindFilterType (not studio_filter)
        if !searchQuery.isEmpty {
            filterParams["q"] = searchQuery
        }
        
        let variables: [String: Any] = [
            "filter": filterParams,
            "studio_filter": sanitizeFilter(currentStudioLiveFilter.isEmpty ? studioFilter : studioFilter.merging(currentStudioLiveFilter) { _, new in new })
        ]
        
        let query = sortsBySceneCountAll ? GraphQLQueries.findStudiosWithSceneCountAll : GraphQLQueries.queryWithFragments("findStudios")
        
        let body: [String: Any] = [
            "query": query,
            "variables": variables
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            AppLog.error("❌ Error: Could not serialize Studios request body")
            return
        }
        let ascending = sortBy.direction == "ASC"
        
        performGraphQLQuery(query: bodyString) { (response: StudiosResponse?) in
            if let studiosResult = response?.data?.findStudios {
                DispatchQueue.main.async {
                    guard generation == self.studiosFetchGeneration else { return }
                    if isInitialLoad {
                        self.studios = sortsBySceneCountAll
                            ? Self.sortedBySceneCountAll(studiosResult.studios, ascending: ascending)
                            : studiosResult.studios
                        #if DEBUG
                        if UserDefaults.standard.string(forKey: "stashyDebugStudiosSearch") != nil {
                            AppLog.debug("StudiosDebug: " + self.studios.map { "\($0.id)=\($0.name)[\($0.sceneCount)]" }.joined(separator: ", "))
                        }
                        #endif
                        self.totalStudios = studiosResult.count
                    } else {
                        self.studios.append(contentsOf: studiosResult.studios)
                    }
                    
                    // Check if there are more pages
                    self.hasMoreStudios = !sortsBySceneCountAll && studiosResult.studios.count == self.studiosPerPage
                    
                    if isInitialLoad {
                        self.isLoadingStudios = false
                        self.errorMessage = nil // Clear error on success
                    } else {
                        self.isLoadingMoreStudios = false
                    }
                }
            } else {
                DispatchQueue.main.async {
                    guard generation == self.studiosFetchGeneration else { return }
                    if isInitialLoad {
                        self.isLoadingStudios = false
                        self.errorMessage = tr("error_load_studios")
                    } else {
                        if self.currentStudioPage == page { self.currentStudioPage -= 1 }
                        self.isLoadingMoreStudios = false
                    }
                }
            }
        }
    }
    
    // MARK: - Tags Logic
    
    
    
    // Tag data
    @Published var tags: [Tag] = []
    @Published var totalTags: Int = 0
    @Published var isLoadingTags = false
    @Published var isLoadingMoreTags = false
    @Published var hasMoreTags = true
    @Published var currentTagFilter: SavedFilter? = nil
    var currentTagLiveFilter: [String: Any] = [:]
    private var currentTagPage = 1
    private let tagsPerPage = 500
    private var currentTagSortOption: TagSortOption = .nameAsc
    private var currentTagSearchQuery: String = ""
    
    
    func fetchTags(sortBy: TagSortOption = .nameAsc, searchQuery: String = "", isInitialLoad: Bool = true, filter: SavedFilter? = nil, liveFilter: [String: Any]? = nil) {
        if isInitialLoad {
            currentTagPage = 1
            tags = []
            tagsFetchGeneration += 1
            isLoadingMoreTags = false
            currentTagLiveFilter = liveFilter ?? [:]
        }
        currentTagSortOption = sortBy
        currentTagSearchQuery = searchQuery
        currentTagFilter = filter
        hasMoreTags = true
        
        loadTagsPage(page: currentTagPage, sortBy: sortBy, searchQuery: searchQuery, isInitialLoad: isInitialLoad, filter: filter)
    }
    
    func loadMoreTags() {
        guard !isLoadingMoreTags && hasMoreTags else { return }
        currentTagPage += 1
        loadTagsPage(page: currentTagPage, sortBy: currentTagSortOption, searchQuery: currentTagSearchQuery, isInitialLoad: false, filter: currentTagFilter)
    }
    
    private func loadTagsPage(page: Int, sortBy: TagSortOption, searchQuery: String = "", isInitialLoad: Bool = true, filter: SavedFilter? = nil) {
        if isInitialLoad {
            isLoadingTags = true
        } else {
            isLoadingMoreTags = true
        }
        let generation = tagsFetchGeneration
        
        var tagFilter: [String: Any] = [:]
        
        // Use saved filter if provided
        if let savedFilter = filter {
            if let dict = savedFilter.filterDict {
                tagFilter = sanitizeFilter(dict)
            } else if let obj = savedFilter.object_filter, let objDict = obj.value as? [String: Any] {
                tagFilter = sanitizeFilter(objDict)
            }
        }
        
        // Add search query to the filter
        if !searchQuery.isEmpty {
            tagFilter["name"] = [
                "value": searchQuery,
                "modifier": "INCLUDES"
            ]
        }
        
        // "Include sub-tag content" with the scene count sort: one page, sorted here.
        let sortsBySceneCountAll = TagHierarchy.sortsBySceneCountAll(sortBy.sortField)
        let ascending = sortBy.direction == "ASC"

        // Variables for GraphQL
        let variables: [String: Any] = [
            "filter": [
                "page": page,
                "per_page": sortsBySceneCountAll ? -1 : tagsPerPage,
                "sort": sortBy.sortField == "random" ? randomSort(.tags) : sortBy.sortField,
                "direction": sortBy.direction
            ],
            "tag_filter": sanitizeFilter(currentTagLiveFilter.isEmpty ? tagFilter : tagFilter.merging(currentTagLiveFilter) { _, new in new })
        ]
        
        let query = GraphQLQueries.tagQuery("findTags")
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: TagsResponse?) in
            if let tagsResult = response?.data?.findTags {
                DispatchQueue.main.async {
                    guard generation == self.tagsFetchGeneration else { return }
                    if isInitialLoad {
                        self.tags = sortsBySceneCountAll
                            ? TagHierarchy.sortedBySceneCountAll(tagsResult.tags, ascending: ascending)
                            : tagsResult.tags
                        self.totalTags = tagsResult.count
                    } else {
                        self.tags.append(contentsOf: tagsResult.tags)
                    }
                    
                    self.hasMoreTags = !sortsBySceneCountAll && tagsResult.tags.count == self.tagsPerPage
                    
                    if isInitialLoad {
                        self.isLoadingTags = false
                        self.errorMessage = nil // Clear error on success
                    } else {
                        self.isLoadingMoreTags = false
                    }
                }
            } else {
                DispatchQueue.main.async {
                    guard generation == self.tagsFetchGeneration else { return }
                    if !isInitialLoad && self.currentTagPage == page { self.currentTagPage -= 1 }
                    self.isLoadingTags = false
                    self.isLoadingMoreTags = false
                }
            }
        }
    }

    // MARK: - Group Fetching
    func fetchGroups(sortBy: GroupSortOption = .nameAsc, searchQuery: String = "", isInitialLoad: Bool = true, filter: SavedFilter? = nil, liveFilter: [String: Any]? = nil) {
        if isInitialLoad {
            currentGroupPage = 1
            groups = []
            groupsFetchGeneration += 1
            isLoadingMoreGroups = false
        }
        currentGroupSortOption = sortBy
        currentGroupSearchQuery = searchQuery
        currentGroupFilter = filter
        currentGroupLiveFilter = liveFilter
        hasMoreGroups = true
        
        loadGroupsPage(page: currentGroupPage, sortBy: sortBy, searchQuery: searchQuery, isInitialLoad: isInitialLoad, filter: filter, liveFilter: liveFilter)
    }
    
    func loadMoreGroups() {
        guard !isLoadingMoreGroups && hasMoreGroups else { return }
        currentGroupPage += 1
        loadGroupsPage(page: currentGroupPage, sortBy: currentGroupSortOption, searchQuery: currentGroupSearchQuery, isInitialLoad: false, filter: currentGroupFilter, liveFilter: currentGroupLiveFilter)
    }
    
    private func loadGroupsPage(page: Int, sortBy: GroupSortOption, searchQuery: String = "", isInitialLoad: Bool = true, filter: SavedFilter? = nil, liveFilter: [String: Any]? = nil) {
        if isInitialLoad {
            isLoadingGroups = true
        } else {
            isLoadingMoreGroups = true
        }
        let generation = groupsFetchGeneration
        
        var groupFilter: [String: Any] = [:]
        
        // Use saved filter if provided
        if let savedFilter = filter {
            if let dict = savedFilter.filterDict {
                groupFilter = sanitizeFilter(dict)
            } else if let obj = savedFilter.object_filter, let objDict = obj.value as? [String: Any] {
                groupFilter = sanitizeFilter(objDict)
            }
        }
        
        // Live criteria (criteria editor) override the saved filter per key.
        if let liveFilter, !liveFilter.isEmpty {
            for (key, value) in sanitizeFilter(liveFilter) {
                groupFilter[key] = value
            }
        }

        // Add search query to the filter
        if !searchQuery.isEmpty {
            groupFilter["name"] = [
                "value": searchQuery,
                "modifier": "INCLUDES"
            ]
        }
        
        // Variables for GraphQL
        let variables: [String: Any] = [
            "filter": [
                "page": page,
                "per_page": groupsPerPage,
                "sort": sortBy.sortField == "random" ? randomSort(.groups) : sortBy.sortField,
                "direction": sortBy.direction
            ],
            "group_filter": groupFilter
        ]
        
        let query = GraphQLQueries.queryWithFragments("findGroups")
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: GroupsResponse?) in
            if let groupsResult = response?.data?.findGroups {
                DispatchQueue.main.async {
                    guard generation == self.groupsFetchGeneration else { return }
                    if isInitialLoad {
                        self.groups = groupsResult.groups
                        self.totalGroups = groupsResult.count
                    } else {
                        self.groups.append(contentsOf: groupsResult.groups)
                    }
                    
                    self.hasMoreGroups = groupsResult.groups.count == self.groupsPerPage
                    
                    if isInitialLoad {
                        self.isLoadingGroups = false
                        self.errorMessage = nil
                    } else {
                        self.isLoadingMoreGroups = false
                    }
                }
            } else {
                DispatchQueue.main.async {
                    guard generation == self.groupsFetchGeneration else { return }
                    if !isInitialLoad && self.currentGroupPage == page { self.currentGroupPage -= 1 }
                    self.isLoadingGroups = false
                    self.isLoadingMoreGroups = false
                }
            }
        }
    }
    
    func fetchGroupScenes(
        groupId: String,
        sortBy: SceneSortOption = .dateDesc,
        isInitialLoad: Bool = true,
        filter: SavedFilter? = nil,
        liveFilter: [String: Any]? = nil,
        searchQuery: String? = nil
    ) {
        if !isInitialLoad && isLoadingGroupScenes { return }

        if isInitialLoad {
            currentGroupScenePage = 1
            currentGroupSceneSortOption = sortBy
            currentGroupDetailFilter = filter
            currentGroupDetailSceneLiveFilter = liveFilter ?? [:]
            if let sq = searchQuery {
                currentGroupSceneSearchQuery = sq
            }
            groupScenes = []
            hasMoreGroupScenes = true
            isLoadingGroupScenes = true
        } else {
            isLoadingGroupScenes = true
        }
        
        let page = isInitialLoad ? 1 : currentGroupScenePage + 1
        errorMessage = nil
        
        let query = GraphQLQueries.queryWithFragments("findScenes")
        let sortToUse = currentGroupSceneSortOption
        
        var filterDict: [String: Any] = [
            "page": page,
            "per_page": groupDetailPerPage,
            "sort": sortToUse.sortField == "random" ? randomSort(.scenes) : sortToUse.sortField,
            "direction": sortToUse.direction
        ]
        if !currentGroupSceneSearchQuery.isEmpty {
            filterDict["q"] = currentGroupSceneSearchQuery
        }
        
        var sceneFilter: [String: Any] = [:]
        if let savedFilter = currentGroupDetailFilter {
            if let dict = savedFilter.filterDict {
                sceneFilter = sanitizeFilter(dict)
            } else if let obj = savedFilter.object_filter, let objDict = obj.value as? [String: Any] {
                sceneFilter = sanitizeFilter(objDict)
            }
        }
        if !currentGroupDetailSceneLiveFilter.isEmpty {
            for (key, value) in currentGroupDetailSceneLiveFilter {
                sceneFilter[key] = value
            }
        }
        sceneFilter["groups"] = [
            "value": [groupId],
            "modifier": "INCLUDES"
        ]
        sceneFilter = sanitizeFilter(sceneFilter)
        
        let variables: [String: Any] = [
            "filter": filterDict,
            "scene_filter": sceneFilter
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: AltScenesResponse?) in
            if let result = response?.data?.findScenes {
                DispatchQueue.main.async {
                    if isInitialLoad {
                        self.groupScenes = result.scenes
                        self.totalGroupScenes = result.count
                        self.errorMessage = nil
                    } else {
                        self.groupScenes.append(contentsOf: result.scenes)
                    }
                    self.hasMoreGroupScenes = result.scenes.count == self.groupDetailPerPage
                    self.currentGroupScenePage = page
                    self.isLoadingGroupScenes = false
                }
            } else {
                DispatchQueue.main.async {
                    self.isLoadingGroupScenes = false
                    if isInitialLoad {
                        self.errorMessage = tr("error_load_group_scenes")
                    }
                }
            }
        }
    }
    
    func loadMoreGroupScenes(groupId: String) {
        if !isLoadingGroupScenes && hasMoreGroupScenes {
            fetchGroupScenes(groupId: groupId, sortBy: currentGroupSceneSortOption, isInitialLoad: false)
        }
    }
    
    func fetchGroupGalleries(groupId: String, sortBy: GallerySortOption = .dateDesc, isInitialLoad: Bool = true, filter: SavedFilter? = nil, liveFilter: [String: Any]? = nil) {
        if isInitialLoad {
            currentGroupGalleryPage = 1
            currentGroupGallerySortOption = sortBy
            currentGroupGalleryFilter = filter
            currentGroupGalleryLive = liveFilter ?? [:]
            groupGalleries = []
            totalGroupGalleries = 0
            isLoadingGroupGalleries = true
            hasMoreGroupGalleries = true
        } else {
            isLoadingMoreGroupGalleries = true
        }
        
        let page = isInitialLoad ? 1 : currentGroupGalleryPage + 1
        
        let sortByToUse = isInitialLoad ? sortBy : currentGroupGallerySortOption
        let scope: [String: Any] = [
            "groups": [
                "value": [groupId],
                "modifier": "INCLUDES"
            ]
        ]
        let effSaved = isInitialLoad ? filter : currentGroupGalleryFilter
        let effLive = isInitialLoad ? (liveFilter ?? [:]) : currentGroupGalleryLive
        let galleryFilterMerged = mergeDetailScopeWithSavedAndLiveFilters(
            scope: scope,
            saved: effSaved,
            live: effLive.isEmpty ? nil : effLive
        )
        let variables: [String: Any] = [
            "filter": [
                "page": page,
                "per_page": 20,
                "sort": sortByToUse.sortField == "random" ? randomSort(.galleries) : sortByToUse.sortField,
                "direction": sortByToUse.direction
            ],
            "gallery_filter": galleryFilterMerged
        ]
        
        let query = GraphQLQueries.queryWithFragments("findGalleries")
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: GalleriesResponse?) in
            if let result = response?.data?.findGalleries {
                DispatchQueue.main.async {
                    if isInitialLoad {
                        self.groupGalleries = result.galleries
                        self.totalGroupGalleries = result.count
                        self.isLoadingGroupGalleries = false
                    } else {
                        self.groupGalleries.append(contentsOf: result.galleries)
                        self.isLoadingMoreGroupGalleries = false
                    }
                    self.hasMoreGroupGalleries = result.galleries.count == 20
                    self.currentGroupGalleryPage = page
                }
            } else {
                DispatchQueue.main.async {
                    self.isLoadingGroupGalleries = false
                    self.isLoadingMoreGroupGalleries = false
                }
            }
        }
    }
    
    func loadMoreGroupGalleries(groupId: String) {
        guard !isLoadingMoreGroupGalleries && hasMoreGroupGalleries else { return }
        fetchGroupGalleries(groupId: groupId, sortBy: currentGroupGallerySortOption, isInitialLoad: false)
    }
    
    func fetchGroup(groupId: String, completion: @escaping (StashGroup?) -> Void) {
        let variables: [String: Any] = ["id": groupId]
        let query = GraphQLQueries.queryWithFragments("findGroup")
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(nil)
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: SingleGroupResponse?) in
            DispatchQueue.main.async {
                completion(response?.data?.findGroup)
            }
        }
    }
    
    func fetchTagScenes(
        tagId: String,
        sortBy: SceneSortOption = .dateDesc,
        isInitialLoad: Bool = true,
        filter: SavedFilter? = nil,
        liveFilter: [String: Any]? = nil,
        searchQuery: String? = nil
    ) {
        if !isInitialLoad && isLoadingTagScenes { return }

        if isInitialLoad {
            currentTagScenePage = 1
            currentTagSceneSortOption = sortBy
            currentTagDetailFilter = filter
            currentTagDetailSceneLiveFilter = liveFilter ?? [:]
            if let sq = searchQuery {
                currentTagSceneSearchQuery = sq
            }
            isLoadingTagScenes = true
        } else {
            isLoadingTagScenes = true
        }
        
        let page = isInitialLoad ? 1 : currentTagScenePage + 1
        errorMessage = nil
        
        let query = GraphQLQueries.queryWithFragments("findScenes")
        
        var filterDict: [String: Any] = [
            "page": page,
            "per_page": scenesPerPage,
            "sort": sortBy.sortField == "random" ? randomSort(.scenes) : sortBy.sortField,
            "direction": sortBy.direction
        ]
        if !currentTagSceneSearchQuery.isEmpty {
            filterDict["q"] = currentTagSceneSearchQuery
        }
        
        var sceneFilter: [String: Any] = [:]
        
        if let savedFilter = currentTagDetailFilter {
            if let dict = savedFilter.filterDict {
                sceneFilter = sanitizeFilter(dict)
            } else if let obj = savedFilter.object_filter, let objDict = obj.value as? [String: Any] {
                sceneFilter = sanitizeFilter(objDict)
            }
        }
        
        if !currentTagDetailSceneLiveFilter.isEmpty {
            for (key, value) in currentTagDetailSceneLiveFilter {
                sceneFilter[key] = value
            }
        }
        
        sceneFilter["tags"] = [
            "modifier": "INCLUDES",
            "value": [tagId],
            "depth": TagHierarchy.contentDepth
        ]
        sceneFilter = sanitizeFilter(sceneFilter)
        
        let variables: [String: Any] = [
            "filter": filterDict,
            "scene_filter": sceneFilter
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: AltScenesResponse?) in
            if let scenesResult = response?.data?.findScenes {
                DispatchQueue.main.async {
                    if isInitialLoad {
                        self.tagScenes = scenesResult.scenes
                        self.totalTagScenes = scenesResult.count
                    } else {
                        self.tagScenes.append(contentsOf: scenesResult.scenes)
                    }
                    
                    self.hasMoreTagScenes = scenesResult.scenes.count == self.scenesPerPage
                    self.currentTagScenePage = page
                    
                    self.isLoadingTagScenes = false
                    if isInitialLoad {
                        self.errorMessage = nil
                    }
                }
            } else {
                DispatchQueue.main.async {
                    self.isLoadingTagScenes = false
                    self.errorMessage = tr("error_load_tag_scenes")
                }
            }
        }
    }
    
    func fetchTagGalleries(tagId: String, sortBy: GallerySortOption = .dateDesc, isInitialLoad: Bool = true, filter: SavedFilter? = nil, liveFilter: [String: Any]? = nil) {
        if isInitialLoad {
            currentTagGalleryPage = 1
            currentTagGallerySortOption = sortBy
            currentTagGalleryFilter = filter
            currentTagGalleryLive = liveFilter ?? [:]
            // tagGalleries = []
            totalTagGalleries = 0
            isLoadingTagGalleries = true
            hasMoreTagGalleries = true
            errorMessage = nil
        } else {
            isLoadingMoreTagGalleries = true
        }
        
        let page = isInitialLoad ? 1 : currentTagGalleryPage + 1
        let sortByToUse = isInitialLoad ? sortBy : currentTagGallerySortOption
        let sortField = sortByToUse.sortField == "random" ? randomSort(.galleries) : sortByToUse.sortField
        let sortDirection = sortByToUse.direction
        let query = GraphQLQueries.queryWithFragments("findGalleries")
        let scope: [String: Any] = [
            "tags": [
                "value": [tagId],
                "modifier": "INCLUDES",
                "depth": TagHierarchy.contentDepth
            ]
        ]
        let effSaved = isInitialLoad ? filter : currentTagGalleryFilter
        let effLive = isInitialLoad ? (liveFilter ?? [:]) : currentTagGalleryLive
        let galleryFilterMerged = mergeDetailScopeWithSavedAndLiveFilters(
            scope: scope,
            saved: effSaved,
            live: effLive.isEmpty ? nil : effLive
        )
        
        let variables: [String: Any] = [
            "filter": [
                "page": page,
                "per_page": 20,
                "sort": sortField,
                "direction": sortDirection
            ],
            "gallery_filter": galleryFilterMerged
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: GalleriesResponse?) in
            if let result = response?.data?.findGalleries {
                DispatchQueue.main.async {
                    if isInitialLoad {
                        self.tagGalleries = result.galleries
                        self.totalTagGalleries = result.count
                        self.errorMessage = nil // Clear error on success
                    } else {
                        self.tagGalleries.append(contentsOf: result.galleries)
                    }
                    
                    self.hasMoreTagGalleries = result.galleries.count == 20
                    self.currentTagGalleryPage = page
                    self.isLoadingTagGalleries = false
                    self.isLoadingMoreTagGalleries = false
                }
            } else {
                DispatchQueue.main.async {
                    self.isLoadingTagGalleries = false
                    self.isLoadingMoreTagGalleries = false
                }
            }
        }
    }
    
    func loadMoreTagGalleries(tagId: String) {
        if !isLoadingTagGalleries && !isLoadingMoreTagGalleries && hasMoreTagGalleries {
            fetchTagGalleries(tagId: tagId, sortBy: currentTagGallerySortOption, isInitialLoad: false)
        }
    }
    
    func loadMoreTagScenes(tagId: String) {
        if !isLoadingTagScenes && hasMoreTagScenes {
            fetchTagScenes(tagId: tagId, sortBy: currentTagSceneSortOption, isInitialLoad: false)
        }
    }
    
    // MARK: - Galleries
    
    func fetchGalleries(sortBy: GallerySortOption = .dateDesc, searchQuery: String = "", isInitialLoad: Bool = true, filter: SavedFilter? = nil, liveFilter: [String: Any]? = nil) {
        if isInitialLoad {
            currentGalleryPage = 1
            galleries = []
            totalGalleries = 0
            isLoadingGalleries = true
            galleriesFetchGeneration += 1
            hasMoreGalleries = true
            currentGallerySortOption = sortBy
            currentGalleryFilter = filter
            currentGallerySearchQuery = searchQuery
            currentGalleryLiveFilter = liveFilter ?? [:]
        } else {
            isLoadingGalleries = true
        }
        
        errorMessage = nil
        let page = isInitialLoad ? 1 : currentGalleryPage + 1
        
        loadGalleriesPage(page: page, sortBy: currentGallerySortOption, searchQuery: currentGallerySearchQuery, isInitialLoad: isInitialLoad, filter: currentGalleryFilter)
    }
    
    private func loadGalleriesPage(page: Int, sortBy: GallerySortOption, searchQuery: String = "", isInitialLoad: Bool = true, filter: SavedFilter? = nil) {
        let generation = galleriesFetchGeneration
        var galleryFilter: [String: Any] = [:]
        
        // Use saved filter if provided
        if let savedFilter = filter {
            if let dict = savedFilter.filterDict {
                AppLog.debug("🔍 Gallery filter (filterDict) RAW: \(dict)")
                galleryFilter = sanitizeFilter(dict)
                AppLog.debug("🔍 Gallery filter (filterDict) sanitized: \(galleryFilter)")
            } else if let obj = savedFilter.object_filter, let objDict = obj.value as? [String: Any] {
                AppLog.debug("🔍 Gallery filter (object_filter) RAW: \(objDict)")
                galleryFilter = sanitizeFilter(objDict)
                AppLog.debug("🔍 Gallery filter (object_filter) sanitized: \(galleryFilter)")
            }
        }
        
        let mergedGalleryFilter = sanitizeFilter(
            currentGalleryLiveFilter.isEmpty
                ? galleryFilter
                : galleryFilter.merging(currentGalleryLiveFilter) { _, new in new }
        )
        
        // Variables for GraphQL - search query goes in FindFilterType, not GalleryFilterType
        var filterParams: [String: Any] = [
            "page": page,
            "per_page": 20,
            "sort": sortBy.sortField == "random" ? randomSort(.galleries) : sortBy.sortField,
            "direction": sortBy.direction
        ]
        
        // Add search query to FindFilterType (not gallery_filter)
        if !searchQuery.isEmpty {
            filterParams["q"] = searchQuery
        }
        
        let variables: [String: Any] = [
            "filter": filterParams,
            "gallery_filter": mergedGalleryFilter
        ]
        
        let query = GraphQLQueries.queryWithFragments("findGalleries")
        
        let body: [String: Any] = [
            "query": query,
            "variables": variables
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            AppLog.error("❌ Error: Could not serialize Galleries request body")
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: GalleriesResponse?) in
            if let result = response?.data?.findGalleries {
                DispatchQueue.main.async {
                    guard generation == self.galleriesFetchGeneration else { return }
                    if isInitialLoad {
                        self.galleries = result.galleries
                        self.totalGalleries = result.count
                    } else {
                        self.galleries.append(contentsOf: result.galleries)
                    }
                    
                    self.hasMoreGalleries = result.galleries.count == 20 // Assuming per_page 20
                    self.currentGalleryPage = page
                    self.isLoadingGalleries = false
                    
                    if isInitialLoad {
                        self.errorMessage = nil
                    }
                }
            } else {
                DispatchQueue.main.async {
                    guard generation == self.galleriesFetchGeneration else { return }
                    self.isLoadingGalleries = false
                    self.errorMessage = tr("error_load_galleries")
                }
            }
        }
    }
    
    func loadMoreGalleries(searchQuery: String = "") {
        if !isLoadingGalleries && hasMoreGalleries {
            // Use current state properties
            fetchGalleries(sortBy: currentGallerySortOption, searchQuery: currentGallerySearchQuery, isInitialLoad: false, filter: currentGalleryFilter)
        }
    }
    
    func fetchGalleryImages(galleryId: String, sortBy: ImageSortOption = .dateDesc, isInitialLoad: Bool = true, filter: SavedFilter? = nil, liveFilter: [String: Any]? = nil) {
        AppLog.debug("🖼️ fetchGalleryImages called for gallery: \(galleryId), sortBy: \(sortBy.rawValue), isInitialLoad: \(isInitialLoad)")
        
        if isInitialLoad {
            currentGalleryImagePage = 1
            galleryImages = []
            totalGalleryImages = 0
            isLoadingGalleryImages = true
            galleryImagesActiveGalleryId = galleryId
            galleryImagesActiveFilter = filter
            galleryImagesActiveLive = liveFilter ?? [:]
        } else {
            isLoadingGalleryImages = true
        }

        imageFindListError = nil
        
        currentGalleryImageSortOption = sortBy
        let page = isInitialLoad ? 1 : currentGalleryImagePage + 1
        
        let query = GraphQLQueries.queryWithFragments("findImages")
        let effGalleryId = isInitialLoad ? galleryId : galleryImagesActiveGalleryId
        let effFilter = isInitialLoad ? filter : galleryImagesActiveFilter
        let effLive = isInitialLoad ? (liveFilter ?? [:]) : galleryImagesActiveLive
        let scope: [String: Any] = [
            "galleries": [
                "value": [effGalleryId],
                "modifier": "INCLUDES"
            ]
        ]
        let imageFilterMerged = mergeDetailScopeWithSavedAndLiveFilters(scope: scope, saved: effFilter, live: effLive.isEmpty ? nil : effLive)
        
        let variables: [String: Any] = [
            "filter": [
                "page": page,
                "per_page": 40,
                "sort": sortBy.sortField == "random" ? randomSort(.images) : sortBy.sortField,
                "direction": sortBy.direction
            ],
            "image_filter": imageFilterMerged
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            DispatchQueue.main.async {
                self.isLoadingGalleryImages = false
                let msg = tr("error_load_images")
                self.imageFindListError = msg
                self.errorMessage = msg
            }
            return
        }
        
        performGraphQLQuery(query: bodyString, clearsGlobalErrorMessageOnStart: false) { (response: GalleryImagesResponse?) in
            if let result = response?.data?.findImages {
                DispatchQueue.main.async {
                    if isInitialLoad {
                        self.galleryImages = result.images
                        self.totalGalleryImages = result.count
                    } else {
                        self.galleryImages.append(contentsOf: result.images)
                    }
                    
                    self.hasMoreGalleryImages = result.images.count == 40
                    self.currentGalleryImagePage = page
                    self.isLoadingGalleryImages = false
                    self.errorMessage = nil
                    self.imageFindListError = nil
                }
            } else {
                DispatchQueue.main.async {
                    self.isLoadingGalleryImages = false
                    let msg = self.errorMessage ?? tr("error_load_images")
                    self.imageFindListError = msg
                    if self.errorMessage == nil {
                        self.errorMessage = msg
                    }
                }
            }
        }
    }
    
    func loadMoreGalleryImages(galleryId: String) {
        if !isLoadingGalleryImages && hasMoreGalleryImages {
            fetchGalleryImages(galleryId: galleryId, sortBy: currentGalleryImageSortOption, isInitialLoad: false)
        }
    }
    
    func fetchImages(sortBy: ImageSortOption = .dateDesc, isInitialLoad: Bool = true, filter: SavedFilter? = nil, staticPathFilter: Bool = false, performerId: String? = nil, liveFilter: [String: Any]? = nil) {
        AppLog.debug("🖼️ fetchImages called, sortBy: \(sortBy.rawValue), isInitialLoad: \(isInitialLoad)")

        if isInitialLoad {
            let key = feedCriteriaKey([
                "images", sortBy.sortField, sortBy.direction, filter?.id,
                staticPathFilter ? "static" : nil, performerId,
                currentImageSearchQuery, liveFilterKey(liveFilter)
            ])
            if imagesInitialInflightKey == key, isLoadingImages {
                AppLog.debug("📥 fetchImages: identical initial fetch already in flight — skipping")
                return
            }
            imagesInitialInflightKey = key
            imagesFetchGeneration += 1
            currentImagePage = 1
            allImages = []
            totalImages = 0
            isLoadingImages = true
            currentImageFilter = filter
            imageStaticPathFilter = staticPathFilter
            imagePerformerIdFilter = performerId
            currentImageLiveFilter = liveFilter ?? [:]
        } else {
            isLoadingImages = true
        }

        // Nur Bildlisten-spezifischen Fehler zurücksetzen — `errorMessage` nicht anfassen (paralleles `fetchSavedFilters`).
        imageFindListError = nil

        currentImageSortOption = sortBy
        let page = isInitialLoad ? 1 : currentImagePage + 1
        let requestGeneration = imagesFetchGeneration

        let query = GraphQLQueries.queryWithFragments("findImages")

        let perPage = 100
        var filterDict: [String: Any] = [
            "page": page,
            "per_page": perPage,
            "sort": sortBy.sortField == "random" ? randomSort(.images) : sortBy.sortField,
            "direction": sortBy.direction
        ]
        if !currentImageSearchQuery.isEmpty {
            filterDict["q"] = currentImageSearchQuery
        }

        var variables: [String: Any] = [
            "filter": filterDict
        ]

        // Static path filter: exclude animated/video types (for StashLine mode)
        let includeGifs = UserDefaults.standard.object(forKey: "stashline_include_gifs") as? Bool ?? false
        let staticExtensions = includeGifs ? "jpg|jpeg|png|webp|gif" : "jpg|jpeg|png|webp"
        let staticFilter: [String: Any] = [
            "path": [
                "value": "(?i)\\.(\(staticExtensions))$",
                "modifier": "MATCHES_REGEX"
            ]
        ]

        // Performer filter (StashLine performer tap)
        var performerFilter: [String: Any] = [:]
        if let pid = imagePerformerIdFilter {
            performerFilter["performers"] = ["value": [pid], "modifier": "INCLUDES"]
        }

        if let savedFilter = currentImageFilter {
            if let dict = savedFilter.filterDict {
                var sanitized = sanitizeFilter(dict)
                if imageStaticPathFilter { sanitized.merge(staticFilter) { _, new in new } }
                sanitized.merge(performerFilter) { _, new in new }
                AppLog.debug("🔍 Image Filter sanitized: \(sanitized)")
                variables["image_filter"] = sanitized
            } else if let obj = savedFilter.object_filter {
                if let objDict = obj.value as? [String: Any] {
                    var sanitized = sanitizeFilter(objDict)
                    if imageStaticPathFilter { sanitized.merge(staticFilter) { _, new in new } }
                    sanitized.merge(performerFilter) { _, new in new }
                    AppLog.debug("🔍 Image Object Filter sanitized: \(sanitized)")
                    variables["image_filter"] = sanitized
                } else {
                    variables["image_filter"] = obj.value
                }
            }
        } else {
            var combined: [String: Any] = performerFilter
            if imageStaticPathFilter { combined.merge(staticFilter) { _, new in new } }
            if !combined.isEmpty { variables["image_filter"] = combined }
        }

        if !currentImageLiveFilter.isEmpty {
            if var imgf = variables["image_filter"] as? [String: Any] {
                imgf.merge(currentImageLiveFilter) { _, new in new }
                variables["image_filter"] = sanitizeFilter(imgf)
            } else {
                variables["image_filter"] = sanitizeFilter(currentImageLiveFilter)
            }
        }
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            DispatchQueue.main.async {
                self.isLoadingImages = false
                let msg = tr("error_load_images")
                self.imageFindListError = msg
                self.errorMessage = msg
            }
            return
        }
        
        performGraphQLQuery(query: bodyString, clearsGlobalErrorMessageOnStart: false) { (response: GalleryImagesResponse?) in
            if let result = response?.data?.findImages {
                DispatchQueue.main.async {
                    guard requestGeneration == self.imagesFetchGeneration else { return }
                    if isInitialLoad {
                        self.imagesInitialInflightKey = nil
                        self.allImages = result.images
                        self.totalImages = result.count
                    } else {
                        let existingIds = Set(self.allImages.map(\.id))
                        let newImages = result.images.filter { !existingIds.contains($0.id) }
                        self.allImages.append(contentsOf: newImages)
                    }
                    
                    self.hasMoreImages = result.images.count == perPage
                    self.currentImagePage = page
                    self.isLoadingImages = false
                    self.errorMessage = nil
                    self.imageFindListError = nil
                }
            } else {
                DispatchQueue.main.async {
                    guard requestGeneration == self.imagesFetchGeneration else { return }
                    if isInitialLoad { self.imagesInitialInflightKey = nil }
                    self.isLoadingImages = false
                    let msg = self.errorMessage ?? tr("error_load_images")
                    self.imageFindListError = msg
                    if self.errorMessage == nil {
                        self.errorMessage = msg
                    }
                }
            }
        }
    }
    
    func loadMoreImages() {
        if !isLoadingImages && hasMoreImages {
            fetchImages(sortBy: currentImageSortOption, isInitialLoad: false, filter: currentImageFilter, staticPathFilter: imageStaticPathFilter, performerId: imagePerformerIdFilter)
        }
    }
    
    // MARK: - Clips Logic
    
    @Published var clips: [StashImage] = []
    @Published var totalClips: Int = 0
    @Published var isLoadingClips = false
    @Published var hasMoreClips = true
    private var currentClipsPage = 1
    private let clipsPerPage = 20
    private var currentClipSortOption: ImageSortOption = .dateDesc
    private var currentClipFilter: SavedFilter?

    // MARK: - Reels: freeze main feed when applying performer/tag overlay
    // Restoring avoids refetch + pagination loss when clearing overlay back to main.

    private struct ReelsFrozenClipsState {
        let clips: [StashImage]
        let currentClipsPage: Int
        let totalClips: Int
        let hasMoreClips: Bool
        let currentClipSortOption: ImageSortOption
        let currentClipFilter: SavedFilter?
        let visibleItemId: String?
    }

    private struct ReelsFrozenScenesState {
        let scenes: [Scene]
        let currentScenePage: Int
        let totalScenes: Int
        let hasMoreScenes: Bool
        let currentSceneSortOption: SceneSortOption
        let currentSceneFilter: SavedFilter?
        let currentSceneSearchQuery: String
        let visibleItemId: String?
    }

    private struct ReelsFrozenMarkersState {
        let sceneMarkers: [SceneMarker]
        let currentMarkerPage: Int
        let totalSceneMarkers: Int
        let hasMoreMarkers: Bool
        let currentMarkerSortOption: SceneMarkerSortOption
        let currentMarkerFilter: SavedFilter?
        let currentMarkerSearchQuery: String
        let visibleItemId: String?
    }

    private struct ReelsFrozenPreviewsState {
        let previews: [Scene]
        let currentPreviewPage: Int
        let totalPreviews: Int
        let hasMorePreviews: Bool
        let currentPreviewSortOption: SceneSortOption
        let currentPreviewFilter: SavedFilter?
        let currentPreviewSearchQuery: String
        let visibleItemId: String?
    }

    private var reelsFrozenClips: ReelsFrozenClipsState?
    private var reelsFrozenScenes: ReelsFrozenScenesState?
    private var reelsFrozenMarkers: ReelsFrozenMarkersState?
    private var reelsFrozenPreviews: ReelsFrozenPreviewsState?

    func clearReelsCriterionFrozenSnapshots() {
        reelsFrozenClips = nil
        reelsFrozenScenes = nil
        reelsFrozenMarkers = nil
        reelsFrozenPreviews = nil
    }

    func takeReelsFrozenClipsSnapshot(visibleItemId: String?) {
        reelsFrozenClips = ReelsFrozenClipsState(
            clips: clips,
            currentClipsPage: currentClipsPage,
            totalClips: totalClips,
            hasMoreClips: hasMoreClips,
            currentClipSortOption: currentClipSortOption,
            currentClipFilter: currentClipFilter,
            visibleItemId: visibleItemId
        )
    }

    @discardableResult
    func restoreReelsFrozenClipsIfAvailable() -> String? {
        guard let s = reelsFrozenClips else { return nil }
        clips = s.clips
        currentClipsPage = s.currentClipsPage
        totalClips = s.totalClips
        hasMoreClips = s.hasMoreClips
        currentClipSortOption = s.currentClipSortOption
        currentClipFilter = s.currentClipFilter
        isLoadingClips = false
        isLoading = false
        reelsFrozenClips = nil
        return s.visibleItemId
    }

    func takeReelsFrozenScenesSnapshot(visibleItemId: String?) {
        reelsFrozenScenes = ReelsFrozenScenesState(
            scenes: scenes,
            currentScenePage: currentScenePage,
            totalScenes: totalScenes,
            hasMoreScenes: hasMoreScenes,
            currentSceneSortOption: currentSceneSortOption,
            currentSceneFilter: currentSceneFilter,
            currentSceneSearchQuery: currentSceneSearchQuery,
            visibleItemId: visibleItemId
        )
    }

    @discardableResult
    func restoreReelsFrozenScenesIfAvailable() -> String? {
        guard let s = reelsFrozenScenes else { return nil }
        scenes = s.scenes
        currentScenePage = s.currentScenePage
        totalScenes = s.totalScenes
        hasMoreScenes = s.hasMoreScenes
        currentSceneSortOption = s.currentSceneSortOption
        currentSceneFilter = s.currentSceneFilter
        currentSceneSearchQuery = s.currentSceneSearchQuery
        isLoadingScenes = false
        isLoadingMoreScenes = false
        isLoading = false
        reelsFrozenScenes = nil
        return s.visibleItemId
    }

    func takeReelsFrozenMarkersSnapshot(visibleItemId: String?) {
        reelsFrozenMarkers = ReelsFrozenMarkersState(
            sceneMarkers: sceneMarkers,
            currentMarkerPage: currentMarkerPage,
            totalSceneMarkers: totalSceneMarkers,
            hasMoreMarkers: hasMoreMarkers,
            currentMarkerSortOption: currentMarkerSortOption,
            currentMarkerFilter: currentMarkerFilter,
            currentMarkerSearchQuery: currentMarkerSearchQuery,
            visibleItemId: visibleItemId
        )
    }

    @discardableResult
    func restoreReelsFrozenMarkersIfAvailable() -> String? {
        guard let s = reelsFrozenMarkers else { return nil }
        sceneMarkers = s.sceneMarkers
        currentMarkerPage = s.currentMarkerPage
        totalSceneMarkers = s.totalSceneMarkers
        hasMoreMarkers = s.hasMoreMarkers
        currentMarkerSortOption = s.currentMarkerSortOption
        currentMarkerFilter = s.currentMarkerFilter
        currentMarkerSearchQuery = s.currentMarkerSearchQuery
        isLoadingMarkers = false
        isLoading = false
        reelsFrozenMarkers = nil
        return s.visibleItemId
    }

    func takeReelsFrozenPreviewsSnapshot(visibleItemId: String?) {
        reelsFrozenPreviews = ReelsFrozenPreviewsState(
            previews: previews,
            currentPreviewPage: currentPreviewPage,
            totalPreviews: totalPreviews,
            hasMorePreviews: hasMorePreviews,
            currentPreviewSortOption: currentPreviewSortOption,
            currentPreviewFilter: currentPreviewFilter,
            currentPreviewSearchQuery: currentPreviewSearchQuery,
            visibleItemId: visibleItemId
        )
    }

    @discardableResult
    func restoreReelsFrozenPreviewsIfAvailable() -> String? {
        guard let s = reelsFrozenPreviews else { return nil }
        previews = s.previews
        currentPreviewPage = s.currentPreviewPage
        totalPreviews = s.totalPreviews
        hasMorePreviews = s.hasMorePreviews
        currentPreviewSortOption = s.currentPreviewSortOption
        currentPreviewFilter = s.currentPreviewFilter
        currentPreviewSearchQuery = s.currentPreviewSearchQuery
        isLoadingPreviews = false
        isLoadingMorePreviews = false
        isLoading = false
        reelsFrozenPreviews = nil
        return s.visibleItemId
    }

    /// File extensions the Clips feed treats as video or animation.
    nonisolated static let clipExtensions = ["mp4", "gif", "webp", "mov", "webm", "m4v", "mkv"]

    /// The given image criteria limited to clip files. Each extension is a `path INCLUDES`
    /// criterion (a plain SQL `LIKE`), chained with `OR` and joined to the rest with `AND`.
    /// A `MATCHES_REGEX` on `path` made Stash run its regex on every image row: over two
    /// seconds per page on a large library. The regex stays only when the criteria already
    /// use `AND` / `OR` / `NOT` themselves, since Stash allows one of them per level.
    nonisolated static func clipImageFilter(_ criteria: [String: Any]) -> [String: Any] {
        var result = criteria
        result["path"] = nil
        if result["AND"] != nil || result["OR"] != nil || result["NOT"] != nil {
            result["path"] = [
                "value": "(?i).*\\.(" + clipExtensions.joined(separator: "|") + ")$",
                "modifier": "MATCHES_REGEX"
            ]
            return result
        }
        var chain: [String: Any]?
        for ext in clipExtensions.reversed() {
            var node: [String: Any] = ["path": ["value": "." + ext, "modifier": "INCLUDES"]]
            if let next = chain { node["OR"] = next }
            chain = node
        }
        result["AND"] = chain
        return result
    }

    func fetchClips(sortBy: ImageSortOption = .dateDesc, filter: SavedFilter? = nil, isInitialLoad: Bool = true, liveFilter: [String: Any]? = nil) {
        if isInitialLoad {
            let key = feedCriteriaKey([
                "clips", sortBy.sortField, sortBy.direction,
                filter?.id, liveFilterKey(liveFilter)
            ])
            if clipsInitialInflightKey == key, isLoadingClips {
                AppLog.debug("📥 fetchClips: identical initial fetch already in flight — skipping")
                return
            }
            clipsInitialInflightKey = key

            clipsFetchGeneration += 1
            currentClipsPage = 1
            isLoadingClips = true
            hasMoreClips = true
            currentClipSortOption = sortBy
            currentClipFilter = filter
            currentClipLiveFilter = liveFilter ?? [:]
        } else {
            isLoadingClips = true
        }
        
        let page = isInitialLoad ? 1 : currentClipsPage + 1
        let perPage = clipsPerPage
        let requestGeneration = clipsFetchGeneration

        let query = GraphQLQueries.queryWithFragments("findImages")

        // Saved / live criteria; the video-extension part is added by `clipImageFilter`.
        var imageFilter: [String: Any] = [:]
        
        // Merge with saved filter if provided
        if let savedFilter = filter {
            if let dict = savedFilter.filterDict {
                let sanitized = sanitizeFilter(dict)
                for (key, value) in sanitized {
                    if key != "path" { // Don't override our video filter
                        imageFilter[key] = value
                    }
                }
            } else if let obj = savedFilter.object_filter, let objDict = obj.value as? [String: Any] {
                AppLog.debug("🔍 fetchClips: Using object_filter = \(objDict)")
                let sanitized = sanitizeFilter(objDict)
                AppLog.debug("🔍 fetchClips: Sanitized filter = \(sanitized)")
                for (key, value) in sanitized {
                    if key != "path" {
                        imageFilter[key] = value
                    }
                }
            }
            if savedFilter.id != "merged_temp" {
                for (key, value) in sanitizeFilter(savedFilter.stashyLiveFragment) where key != "path" {
                    imageFilter[key] = value
                }
            }
        }
        
        if !currentClipLiveFilter.isEmpty {
            let liveSan = sanitizeFilter(currentClipLiveFilter)
            for (key, value) in liveSan where key != "path" {
                imageFilter[key] = value
            }
        }

        let variables: [String: Any] = [
            "filter": [
                "page": page,
                "per_page": perPage,
                "sort": currentClipSortOption.sortField == "random" ? randomSort(.images) : currentClipSortOption.sortField,
                "direction": currentClipSortOption.direction
            ],
            "image_filter": Self.clipImageFilter(sanitizeFilter(imageFilter))
        ]
        
        AppLog.debug("🔍 fetchClips: Variables = \(variables)")
        
        guard let dataRequest = ["query": query, "variables": variables] as [String: Any]?,
              let bodyData = try? JSONSerialization.data(withJSONObject: dataRequest),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            isLoadingClips = false
            if errorMessage == nil {
                errorMessage = tr("error_load_clips")
            }
            return
        }

        AppLog.debug("🔍 fetchClips: Raw Body = \(bodyString)")

        performGraphQLQuery(query: bodyString, clearsGlobalErrorMessageOnStart: false) { (response: GalleryImagesResponse?) in
            DispatchQueue.main.async {
                guard requestGeneration == self.clipsFetchGeneration else { return }
                if let result = response?.data?.findImages {
                    var addedCount = 0
                    if isInitialLoad {
                        self.clipsInitialInflightKey = nil
                        self.clips = result.images
                        self.totalClips = result.count
                        self.resetFeedPagingState("clips")
                    } else {
                        let existingIds = Set(self.clips.map { $0.id })
                        let newClips = result.images.filter { !existingIds.contains($0.id) }
                        self.clips.append(contentsOf: newClips)
                        addedCount = newClips.count
                    }

                    self.hasMoreClips = result.images.count == perPage
                    if !isInitialLoad {
                        self.noteFeedProgress(feed: "clips", addedCount: addedCount, isInitialLoad: false) {
                            self.hasMoreClips = $0
                        }
                    }
                    self.currentClipsPage = page
                    self.errorMessage = nil
                } else {
                    if isInitialLoad {
                        self.clipsInitialInflightKey = nil
                    }
                    if isInitialLoad, self.clips.isEmpty {
                        if self.errorMessage == nil {
                            self.errorMessage = tr("error_load_clips")
                        }
                    }
                    self.noteFeedFailure("clips")
                }
                self.isLoadingClips = false
            }
        }
    }
    
    func loadMoreClips() {
        if !isLoadingClips, hasMoreClips, feedAllowsLoadMore("clips") {
            fetchClips(sortBy: currentClipSortOption, filter: currentClipFilter, isInitialLoad: false)
        }
    }

    func deleteImage(imageId: String, completion: @escaping (Bool) -> Void) {
        guard let config = ServerConfigManager.shared.loadConfig(),
              config.hasValidConfig else {
            completion(false)
            return
        }

        // 1) Fetch file IDs for the image (so we can delete files like scenes do).
        //    Stash rescans will re-import the file if we only destroy the DB entity.
        let fileIdsQuery = """
        {
          "query": "query { findImage(id: \\"\(imageId)\\") { visual_files { ... on BaseFile { id } } } }"
        }
        """

        // 2) Destroy the image record
        let destroyMutation = """
        {
          "query": "mutation { imageDestroy(input: { id: \\"\(imageId)\\" }) }"
        }
        """

        AppLog.debug("🗑️ IMAGE DELETE: Deleting image + files \(imageId)")
        performGraphQLMutationSilent(query: fileIdsQuery) { [weak self] preResult in
            let fileIds: [String] = {
                guard
                    let preResult,
                    let data = preResult["data"]?.value as? [String: Any],
                    let findImage = data["findImage"] as? [String: Any],
                    let visualFiles = findImage["visual_files"] as? [[String: Any]]
                else { return [] }

                return visualFiles.compactMap { $0["id"] as? String }
            }()

            self?.performGraphQLMutationSilent(query: destroyMutation) { [weak self] result in
                guard
                    let result,
                    let data = result["data"]?.value as? [String: Any],
                    data["imageDestroy"] != nil
                else {
                    AppLog.error("❌ IMAGE DELETE: Failed for image \(imageId)")
                    completion(false)
                    return
                }

                self?.removeImage(id: imageId)

                // Post notification so other views can update
                NotificationCenter.default.post(
                    name: NSNotification.Name("ImageDeleted"),
                    object: nil,
                    userInfo: ["imageId": imageId]
                )

                // 3) Delete the underlying files (best-effort; DB entity is already gone)
                guard let self, !fileIds.isEmpty else {
                    AppLog.debug("✅ IMAGE DELETE: Success for image \(imageId) (no files to delete)")
                    completion(true)
                    return
                }

                self.deleteSceneFiles(fileIds: fileIds, config: config) { success in
                    if success {
                        AppLog.debug("✅ IMAGE DELETE: Deleted files for image \(imageId)")
                    } else {
                        AppLog.error("⚠️ IMAGE DELETE: Image destroyed but file deletion failed for \(imageId)")
                    }
                    completion(true)
                }
            }
        }
    }
    func addScenePlay(sceneId: String, completion: ((Int?) -> Void)? = nil) {
        // Settings › Playback › Track activity off: no play count / history on the server.
        guard TabManager.tracksActivity(for: sceneId) else { completion?(nil); return }
        let mutation = GraphQLQueries.sceneAddPlayMutation

        let variables: [String: Any] = [
            "id": sceneId,
            "times": []
        ]

        AppLog.debug("🎬 SCENE PLAY: Sending mutation for scene \(sceneId)")
        Task {
            do {
                let result = try await GraphQLClient.shared.performMutation(mutation: mutation, variables: variables)
                if let data = result["data"]?.value as? [String: Any],
                   let payload = data["sceneAddPlay"] as? [String: Any] {
                    #if !os(tvOS)
                    // For You and Similar Scenes read the device's scene index: the play counts now.
                    await MainActor.run { AITagSuggestionManager.shared.noteLocalPlay(sceneId: sceneId) }
                    #endif
                    if let newCount = payload["count"] as? Int {
                        AppLog.debug("✅ SCENE PLAY: Success for scene \(sceneId). New count: \(newCount)")
                        await MainActor.run { completion?(newCount) }
                        return
                    } else if let newCount = payload["count"] as? Double {
                        let count = Int(newCount)
                        AppLog.debug("✅ SCENE PLAY: Success for scene \(sceneId). New count: \(count)")
                        await MainActor.run { completion?(count) }
                        return
                    }
                }

                if let errors = result["errors"]?.value {
                    AppLog.error("❌ SCENE PLAY: Failed for scene \(sceneId). Errors: \(errors)")
                } else {
                    AppLog.error("❌ SCENE PLAY: Failed for scene \(sceneId)")
                }
                await MainActor.run { completion?(nil) }
            } catch {
                AppLog.error("❌ SCENE PLAY: Failed for scene \(sceneId). Error: \(error)")
                await MainActor.run { completion?(nil) }
            }
        }
    }
    
    func incrementOCounter(sceneId: String, completion: ((Int?) -> Void)? = nil) {
        let mutation = """
        {
          "query": "mutation SceneIncrementO($id: ID!) { sceneIncrementO(id: $id) }",
          "variables": { "id": "\(sceneId)" }
        }
        """
        
        AppLog.debug("🎬 SCENE O: Sending increment mutation for scene \(sceneId)")
        performGraphQLMutationSilent(query: mutation) { result in
            if let result = result,
               let data = result["data"]?.value as? [String: Any],
               let count = data["sceneIncrementO"] as? Int {
                AppLog.debug("✅ SCENE O: Success for scene \(sceneId). New count: \(count)")
                DispatchQueue.main.async {
                    completion?(count)
                    NotificationCenter.default.post(
                        name: NSNotification.Name("SceneOCounterUpdated"),
                        object: nil,
                        userInfo: ["sceneId": sceneId, "oCounter": count, "delta": 1]
                    )
                }
            } else {
                AppLog.error("❌ SCENE O: Failed for scene \(sceneId)")
                DispatchQueue.main.async {
                    completion?(nil)
                }
            }
        }
    }
    
    /// What a tap / the long-press menu on an O-Counter pill asks for.
    enum OCounterMutation {
        case increment
        /// Removes the most recent O entry.
        case decrement
        /// Removes every O entry.
        case reset
    }

    /// Single entry point for all O-Counter changes on a scene. `.increment` keeps the existing path.
    func mutateSceneOCounter(sceneId: String, _ mutation: OCounterMutation, completion: ((Int?) -> Void)? = nil) {
        let field: String
        switch mutation {
        case .increment:
            incrementOCounter(sceneId: sceneId, completion: completion)
            return
        case .decrement: field = "sceneDecrementO"
        case .reset: field = "sceneResetO"
        }
        performOCounterMutation(field: field, id: sceneId) { count in
            if let count {
                self.patchSceneOCounterInLists(sceneId: sceneId, oCounter: count)
                NotificationCenter.default.post(
                    name: NSNotification.Name("SceneOCounterUpdated"),
                    object: nil,
                    userInfo: ["sceneId": sceneId, "oCounter": count, "delta": mutation == .decrement ? -1 : 0]
                )
            }
            completion?(count)
        }
    }

    /// Image counterpart of `mutateSceneOCounter`.
    func mutateImageOCounter(imageId: String, _ mutation: OCounterMutation, completion: ((Int?) -> Void)? = nil) {
        let field: String
        switch mutation {
        case .increment:
            incrementImageOCounter(imageId: imageId, completion: completion)
            return
        case .decrement: field = "imageDecrementO"
        case .reset: field = "imageResetO"
        }
        performOCounterMutation(field: field, id: imageId) { count in
            if let count {
                self.patchImageOCounterInLists(imageId: imageId, oCounter: count)
                NotificationCenter.default.post(
                    name: NSNotification.Name("ImageOCounterUpdated"),
                    object: nil,
                    userInfo: ["imageId": imageId, "oCounter": count]
                )
            }
            completion?(count)
        }
    }

    /// `sceneDecrementO` / `sceneResetO` / `imageDecrementO` / `imageResetO` all take an `id`
    /// and return the new count. Completion runs on main.
    private func performOCounterMutation(field: String, id: String, completion: @escaping (Int?) -> Void) {
        let mutation = """
        {
          "query": "mutation OCounterChange($id: ID!) { \(field)(id: $id) }",
          "variables": { "id": "\(id)" }
        }
        """
        AppLog.debug("🎬 O: \(field) for \(id)")
        performGraphQLMutationSilent(query: mutation) { result in
            let count = (result?["data"]?.value as? [String: Any])?[field] as? Int
            if count == nil { AppLog.error("❌ O: \(field) failed for \(id)") }
            DispatchQueue.main.async { completion(count) }
        }
    }

    /// Syncs playback activity to Stash. `playDuration` is **added** to the scene's total watch time.
    /// Pass `resumeTime: nil` to update only play duration (e.g. marker streams).
    func updateSceneResumeTime(
        sceneId: String,
        resumeTime: Double?,
        playDuration: Double = 0,
        completion: ((Bool) -> Void)? = nil
    ) {
        guard TabManager.tracksActivity(for: sceneId) else { completion?(false); return }
        let formattedDuration = String(format: "%.2f", max(0, playDuration))
        let mutation: String
        if let resumeTime {
            let formattedTime = String(format: "%.2f", resumeTime)
            mutation = """
            {
              "query": "mutation SceneSaveActivity($id: ID!, $resume_time: Float, $playDuration: Float) { sceneSaveActivity(id: $id, resume_time: $resume_time, playDuration: $playDuration) }",
              "variables": {
                "id": "\(sceneId)",
                "resume_time": \(formattedTime),
                "playDuration": \(formattedDuration)
              }
            }
            """
        } else {
            mutation = """
            {
              "query": "mutation SceneSaveActivity($id: ID!, $playDuration: Float) { sceneSaveActivity(id: $id, playDuration: $playDuration) }",
              "variables": {
                "id": "\(sceneId)",
                "playDuration": \(formattedDuration)
              }
            }
            """
        }

        performGraphQLMutationSilent(query: mutation) { result in
            if let result = result {
                if let data = result["data"]?.value as? [String: Any],
                   let _ = data["sceneSaveActivity"] {
                    if let resumeTime {
                        DispatchQueue.main.async {
                            self.updateSceneResumeTime(id: sceneId, newResumeTime: resumeTime)
                            completion?(true)
                        }
                    } else {
                        DispatchQueue.main.async {
                            completion?(true)
                        }
                    }
                } else if let errors = result["errors"] {
                    AppLog.error("❌ ACTIVITY SAVE ERROR for scene \(sceneId): \(errors)")
                    DispatchQueue.main.async {
                        completion?(false)
                    }
                }
            } else {
                AppLog.error("❌ ACTIVITY SAVE FAILED for scene \(sceneId)")
                DispatchQueue.main.async {
                    completion?(false)
                }
            }
        }
    }

    /// Convenience: resume-only save (play duration delta 0).
    func updateSceneResumeTime(sceneId: String, resumeTime: Double, completion: ((Bool) -> Void)? = nil) {
        updateSceneResumeTime(sceneId: sceneId, resumeTime: resumeTime, playDuration: 0, completion: completion)
    }

    /// "Mark as Finished": drops the scene's resume point, so it no longer counts as started.
    /// Never adds a play: plays are credited from watched time, not from reaching the end.
    /// The lists follow at once (`SceneResumeTimeUpdated`); a failed request puts the old
    /// position back. An explicit command, so it also runs with "Track activity" off.
    func markSceneFinished(sceneId: String, previousResumeTime: Double?, completion: ((Bool) -> Void)? = nil) {
        func publish(_ time: Double) {
            updateSceneResumeTime(id: sceneId, newResumeTime: time)
            NotificationCenter.default.post(
                name: NSNotification.Name("SceneResumeTimeUpdated"),
                object: nil,
                userInfo: ["sceneId": sceneId, "resumeTime": time]
            )
        }
        publish(0)
        #if !os(tvOS)
        DownloadManager.shared.updateLocalResumeTime(id: sceneId, seconds: 0, duration: nil)
        #endif
        let mutation = """
        {
          "query": "mutation SceneSaveActivity($id: ID!, $resume_time: Float, $playDuration: Float) { sceneSaveActivity(id: $id, resume_time: $resume_time, playDuration: $playDuration) }",
          "variables": { "id": "\(sceneId)", "resume_time": 0, "playDuration": 0 }
        }
        """
        performGraphQLMutationSilent(query: mutation) { result in
            let saved = (result?["data"]?.value as? [String: Any])?["sceneSaveActivity"] != nil
            DispatchQueue.main.async {
                if !saved {
                    AppLog.error("❌ MARK FINISHED failed for scene \(sceneId)")
                    if let previousResumeTime, previousResumeTime > 0 { publish(previousResumeTime) }
                    #if !os(tvOS)
                    ToastManager.shared.show(tr("error_mark_as_finished"), icon: "exclamationmark.triangle", style: .error)
                    #endif
                }
                completion?(saved)
            }
        }
    }
    
    func fetchSceneDetails(sceneId: String, completion: @escaping (Scene?) -> Void) {
        let query = GraphQLQueries.queryWithFragments("findScene")
        
        let variables: [String: Any] = ["id": sceneId]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(nil)
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: SingleSceneResponse?) in
            DispatchQueue.main.async {
                completion(response?.data?.findScene)
            }
        }
    }
    
    private func performGraphQLMutationSilent(query: String, completion: @escaping ([String: StashJSONValue]?) -> Void) {
        // Route through GraphQLClient so server-switch cancelAllRequests() covers mutations.
        GraphQLClient.shared.execute(query: query) { (result: Result<[String: StashJSONValue], GraphQLNetworkError>) in
            switch result {
            case .success(let decoded):
                completion(decoded)
            case .failure:
                completion(nil)
            }
        }
    }
    
    private func performGraphQLQuery<T: Decodable>(
        query: String,
        clearsGlobalErrorMessageOnStart: Bool = true,
        setsGlobalLoading: Bool = true,
        completion: @escaping (T?) -> Void
    ) {
        guard ServerConfigManager.shared.loadConfig()?.hasValidConfig == true else {
            errorMessage = tr("hint_server_configuration_is_missing_or")
            AppLog.error("❌ No valid server configuration found")
            completion(nil)
            return
        }

        if setsGlobalLoading {
            isLoading = true
        }
        if clearsGlobalErrorMessageOnStart {
            errorMessage = nil
        }

        // Delegate to new GraphQLClient
        GraphQLClient.shared.execute(query: query) { [weak self] (result: Result<T, GraphQLNetworkError>) in
            DispatchQueue.main.async {
                if setsGlobalLoading {
                    self?.isLoading = false
                }
                switch result {
                case .success(let response):
                    completion(response)
                case .failure(let error):
                    AppLog.debug("📱 GraphQL Error: \(error)")
                    self?.handleNetworkError(error)
                    completion(nil)
                }
            }
        }
    }
    
    /// Requests cancelled by a server switch (`cancelAllRequests`) answer after `resetData`; they are not failures.
    private func isCancellation(_ error: GraphQLNetworkError) -> Bool {
        guard case .networkError(let underlying) = error else { return false }
        if underlying is CancellationError { return true }
        return (underlying as? URLError)?.code == .cancelled
    }

    private func handleNetworkError(_ error: GraphQLNetworkError) {
        if isCancellation(error) { return }
        errorMessage = error.errorDescription
        serverStatus = tr("error_connection")
        // "AuthError401" is posted once by GraphQLClient.validateResponse.
    }

    
    private func handleError(_ error: Error) {
        AppLog.debug("📱 StashDB Error: \(error)")
        
        if let probeError = error as? StashConnectionProbeError {
            errorMessage = probeError.message
            serverStatus = tr("error_connection")
            return
        }
        if let urlError = error as? URLError {
            let urlContext = ServerConfigManager.shared.loadConfig()?.baseURL ?? tr("unknown_url")
            switch urlError.code {
            case .notConnectedToInternet:
                errorMessage = tr("empty_internet_connection")
            case .cannotConnectToHost:
                errorMessage = tr("hint_server_not_reachable_arg_check", urlContext)
            case .timedOut:
                errorMessage = tr("confirm_connection_timed_out_arg_is", urlContext)
            default:
                errorMessage = tr("network_error_arg_arg", urlError.localizedDescription, urlContext)
            }
        } else if let decodingError = error as? DecodingError {
            AppLog.debug("📱 Decoding Error: \(decodingError)")
            errorMessage = tr("error_process_server_response")
        } else {
            errorMessage = tr("error_arg", error.localizedDescription)
        }
        serverStatus = tr("error_connection")
    }
    
    // MARK: - Library Actions
    
    /// Felder von `ScanMetadataInput`, die aus den Server-Defaults übernommen werden.
    private static let scanOptionKeys: Set<String> = [
        "rescan", "scanGenerateCovers", "scanGeneratePreviews", "scanGenerateImagePreviews",
        "scanGenerateSprites", "scanGeneratePhashes", "scanGenerateImagePhashes",
        "scanGenerateThumbnails", "scanGenerateClipPreviews"
    ]

    /// Scan-Optionen, wie sie der Server unter Settings › Library › Scan gespeichert
    /// hat. Neuere Stash-Versionen legen sie in `configuration.ui.taskDefaults.scan`
    /// ab, ältere in `configuration.defaults.scan`. Ohne sie würde
    /// `metadataScan(input: {})` mit den Stash-Defaults laufen und alles ignorieren,
    /// was der Nutzer dort ein- oder ausgeschaltet hat.
    private func fetchServerScanOptions() async -> [String: Bool] {
        let query = GraphQLQueries.loadQuery(named: "configurationScanDefaults")
        guard let data = try? await GraphQLClient.shared.executeRaw(query: query, variables: [:]),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let configuration = (json["data"] as? [String: Any])?["configuration"] as? [String: Any]
        else { return [:] }

        func bools(_ dict: Any?) -> [String: Bool] {
            guard let dict = dict as? [String: Any] else { return [:] }
            var out: [String: Bool] = [:]
            for (key, value) in dict where Self.scanOptionKeys.contains(key) {
                if let flag = value as? Bool { out[key] = flag }
            }
            return out
        }

        let ui = configuration["ui"] as? [String: Any]
        let fromUI = bools((ui?["taskDefaults"] as? [String: Any])?["scan"])
        if !fromUI.isEmpty { return fromUI }
        return bools((configuration["defaults"] as? [String: Any])?["scan"])
    }

    /// Startet den Library-Scan mit den Scan-Optionen des Servers (Settings › Library
    /// › Scan). Sind keine gespeichert, läuft der Scan mit `{}` wie bisher.
    func triggerLibraryScan(completion: @escaping (Bool, String) -> Void) {
        Task { @MainActor in
            let options = await fetchServerScanOptions()
            let scanQuery = GraphQLQueries.loadQuery(named: "metadataScan")
            let body: [String: Any] = ["query": scanQuery, "variables": ["input": options]]
            guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
                  let bodyString = String(data: bodyData, encoding: .utf8) else {
                completion(false, tr("error_build_scan_request"))
                return
            }

            self.performGraphQLQuery(query: bodyString) { (response: GenericMutationResponse?) in
                if let jobId = response?.data?["metadataScan"], !jobId.isEmpty {
                    let enabled = options.values.filter { $0 }.count
                    let suffix = options.isEmpty ? "" : " (" + tr("arg_server_options_applied", enabled) + ")"
                    completion(true, tr("library_scan_started_successfully") + suffix)
                } else {
                    completion(false, tr("error_start_library_scan_please_check"))
                }
            }
        }
    }

    private static func identifyOptionsDict(_ opts: StashIdentifyOptions) -> [String: Any] {
        var dict: [String: Any] = [:]
        if let fieldOptions = opts.fieldOptions {
            dict["fieldOptions"] = fieldOptions.map { f -> [String: Any] in
                var entry: [String: Any] = ["field": f.field, "strategy": f.strategy]
                if let c = f.createMissing { entry["createMissing"] = c }
                return entry
            }
        }
        if let v = opts.setCoverImage { dict["setCoverImage"] = v }
        if let v = opts.setOrganized { dict["setOrganized"] = v }
        // performerGenders (newer API) takes precedence over includeMalePerformers (legacy)
        if let genders = opts.performerGenders, !genders.isEmpty {
            dict["performerGenders"] = genders
        } else {
            dict["includeMalePerformers"] = opts.includeMalePerformers ?? false
        }
        if let v = opts.skipMultipleMatches { dict["skipMultipleMatches"] = v }
        if let v = opts.skipMultipleMatchTag { dict["skipMultipleMatchTag"] = v }
        if let v = opts.skipSingleNamePerformers { dict["skipSingleNamePerformers"] = v }
        if let v = opts.skipSingleNamePerformerTag { dict["skipSingleNamePerformerTag"] = v }
        return dict
    }

    /// Starts Identify with server defaults. Pass `sceneIDs` to scope to those scenes; omit for library-wide.
    /// Completion: `(success, message, jobId)` — `jobId` can be polled via ``waitForJob``.
    func triggerIdentify(sceneIDs: [String]? = nil, completion: @escaping (Bool, String, String?) -> Void) {
        // Step 1: fetch configured stash-box endpoints from server
        let configQuery = GraphQLQueries.loadQuery(named: "configuration")
        let configBody: [String: Any] = ["query": configQuery]
        guard let configData = try? JSONSerialization.data(withJSONObject: configBody),
              let configString = String(data: configData, encoding: .utf8) else {
            completion(false, tr("error_build_configuration_request"), nil)
            return
        }

        performGraphQLQuery(query: configString) { (response: StashConfigurationResponse?) in
            let config = response?.data?.configuration
            let boxes = config?.general?.stashBoxes ?? []
            if boxes.isEmpty {
                completion(false, tr("empty_stash_box_endpoints_configured_on"), nil)
                return
            }

            // Step 2: build sources — use server defaults if present, otherwise all boxes with no per-source options
            let identifyDefaults = config?.defaults?.identify
            let sources: [[String: Any]]
            if let defaultSources = identifyDefaults?.sources, !defaultSources.isEmpty {
                sources = defaultSources.compactMap { src -> [String: Any]? in
                    guard let endpoint = src.source?.stash_box_endpoint else { return nil }
                    var entry: [String: Any] = ["source": ["stash_box_endpoint": endpoint]]
                    if let opts = src.options {
                        entry["options"] = Self.identifyOptionsDict(opts)
                    }
                    return entry
                }
            } else {
                sources = boxes.map { ["source": ["stash_box_endpoint": $0.endpoint]] }
            }

            // Step 3: build global options — use server defaults if present, otherwise sensible fallback
            let options: [String: Any]
            if let defaultOptions = identifyDefaults?.options {
                options = Self.identifyOptionsDict(defaultOptions)
            } else {
                options = [
                    "fieldOptions": [
                        ["field": "title", "strategy": "OVERWRITE"],
                        ["field": "studio", "strategy": "MERGE", "createMissing": true],
                        ["field": "performers", "strategy": "MERGE", "createMissing": true],
                        ["field": "tags", "strategy": "MERGE", "createMissing": true]
                    ],
                    "setCoverImage": true,
                    "setOrganized": false,
                    "includeMalePerformers": false,
                    "skipMultipleMatches": true,
                    "skipSingleNamePerformers": true
                ]
            }

            var input: [String: Any] = ["sources": sources, "options": options]
            if let sceneIDs, !sceneIDs.isEmpty {
                input["sceneIDs"] = sceneIDs
            } else {
                input["paths"] = []
            }

            let identifyQuery = GraphQLQueries.loadQuery(named: "metadataIdentify")
            let body: [String: Any] = ["query": identifyQuery, "variables": ["input": input]]
            guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
                  let bodyString = String(data: bodyData, encoding: .utf8) else {
                completion(false, tr("error_build_identify_request"), nil)
                return
            }

            self.performGraphQLQuery(query: bodyString) { (response: GenericMutationResponse?) in
                if let jobId = response?.data?["metadataIdentify"], !jobId.isEmpty {
                    let names = boxes.map { $0.name ?? $0.endpoint }.joined(separator: ", ")
                    if let sceneIDs, sceneIDs.count == 1 {
                        completion(true, tr("hint_identify_started_for_this_scene", names), jobId)
                    } else if let sceneIDs, !sceneIDs.isEmpty {
                        completion(true, tr("hint_identify_started_for_arg_scenes", sceneIDs.count, names), jobId)
                    } else {
                        completion(true, tr("action_identify_started_using_arg", names), jobId)
                    }
                } else if response != nil {
                    // Older servers may omit / null the job id; treat as started without tracking.
                    let names = boxes.map { $0.name ?? $0.endpoint }.joined(separator: ", ")
                    completion(true, tr("action_identify_started_using_arg", names), nil)
                } else {
                    completion(false, tr("error_start_identify_please_check_your"), nil)
                }
            }
        }
    }

    /// Polls `findJob` until the job finishes, fails, or `timeout` elapses.
    func waitForJob(
        id jobId: String,
        pollInterval: TimeInterval = 1.0,
        timeout: TimeInterval = 180,
        completion: @escaping (Bool, String) -> Void
    ) {
        let deadline = Date().addingTimeInterval(timeout)
        var sawJob = false

        func poll() {
            self.fetchJob(id: jobId) { job in
                if let job {
                    sawJob = true
                    switch job.status.uppercased() {
                    case "FINISHED":
                        completion(true, job.description ?? tr("action_identify_finished"))
                    case "FAILED":
                        completion(false, job.error ?? tr("error_identify"))
                    case "CANCELLED":
                        completion(false, tr("action_identify_was_cancelled"))
                    default:
                        // READY / RUNNING / STOPPING
                        guard Date() < deadline else {
                            completion(false, tr("action_identify_timed_out"))
                            return
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + pollInterval) {
                            poll()
                        }
                    }
                    return
                }

                // Job missing from queue: finished jobs are often purged quickly.
                if sawJob {
                    completion(true, tr("action_identify_finished"))
                    return
                }
                guard Date() < deadline else {
                    completion(false, tr("action_identify_job_not_found"))
                    return
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + pollInterval) {
                    poll()
                }
            }
        }

        poll()
    }

    /// Die komplette Job-Queue des Servers, laufende zuerst, dann wartende.
    func fetchJobQueue() async -> [StashQueuedJob]? {
        struct Response: Codable {
            struct Data: Codable { let jobQueue: [StashQueuedJob]? }
            let data: Data?
        }
        let query = GraphQLQueries.loadQuery(named: "jobQueue")
        guard let data = try? await GraphQLClient.shared.executeRaw(query: query, variables: [:]),
              let response = try? JSONDecoder().decode(Response.self, from: data)
        else { return nil }
        let rank: (StashQueuedJob) -> Int = { $0.isRunning ? 0 : ($0.status == "STOPPING" ? 1 : ($0.isQueued ? 2 : 3)) }
        return (response.data?.jobQueue ?? []).sorted {
            let (a, b) = (rank($0), rank($1))
            return a != b ? a < b : (Int($0.id) ?? 0) < (Int($1.id) ?? 0)
        }
    }

    /// Bricht einen laufenden oder wartenden Job ab.
    func stopJob(id jobId: String) async -> Bool {
        let query = GraphQLQueries.loadQuery(named: "stopJob")
        guard let data = try? await GraphQLClient.shared.executeRaw(query: query, variables: ["id": jobId]),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return false }
        return ((json["data"] as? [String: Any])?["stopJob"] as? Bool) ?? false
    }

    private func fetchJob(id jobId: String, completion: @escaping (StashJob?) -> Void) {
        let query = GraphQLQueries.loadQuery(named: "findJob")
        let body: [String: Any] = ["query": query, "variables": ["input": ["id": jobId]]]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(nil)
            return
        }

        // Avoid toggling global `isLoading` while polling.
        GraphQLClient.shared.execute(query: bodyString) { (result: Result<FindJobResponse, GraphQLNetworkError>) in
            DispatchQueue.main.async {
                switch result {
                case .success(let response):
                    completion(response.data?.findJob)
                case .failure:
                    completion(nil)
                }
            }
        }
    }

    func triggerGenerate(
        covers: Bool = false,
        previews: Bool = false,
        imagePreviews: Bool = false,
        sprites: Bool = false,
        markers: Bool = false,
        markerImagePreviews: Bool = false,
        markerScreenshots: Bool = false,
        transcodes: Bool = false,
        phashes: Bool = false,
        interactiveHeatmapsSpeeds: Bool = false,
        clipPreviews: Bool = false,
        imageThumbnails: Bool = false,
        imagePhashes: Bool = false,
        sceneIDs: [String]? = nil,
        markerIDs: [String]? = nil,
        completion: @escaping (Bool, String) -> Void
    ) {
        triggerGenerateReturningJobId(
            covers: covers,
            previews: previews,
            imagePreviews: imagePreviews,
            sprites: sprites,
            markers: markers,
            markerImagePreviews: markerImagePreviews,
            markerScreenshots: markerScreenshots,
            transcodes: transcodes,
            phashes: phashes,
            interactiveHeatmapsSpeeds: interactiveHeatmapsSpeeds,
            clipPreviews: clipPreviews,
            imageThumbnails: imageThumbnails,
            imagePhashes: imagePhashes,
            sceneIDs: sceneIDs,
            markerIDs: markerIDs
        ) { success, message, _ in
            completion(success, message)
        }
    }

    /// Starts a scoped generate job. Completion: `(success, message, jobId)`.
    func triggerGenerateReturningJobId(
        covers: Bool = false,
        previews: Bool = false,
        imagePreviews: Bool = false,
        sprites: Bool = false,
        markers: Bool = false,
        markerImagePreviews: Bool = false,
        markerScreenshots: Bool = false,
        transcodes: Bool = false,
        phashes: Bool = false,
        interactiveHeatmapsSpeeds: Bool = false,
        clipPreviews: Bool = false,
        imageThumbnails: Bool = false,
        imagePhashes: Bool = false,
        overwrite: Bool = false,
        sceneIDs: [String]? = nil,
        markerIDs: [String]? = nil,
        completion: @escaping (Bool, String, String?) -> Void
    ) {
        // Only send enabled flags + scope — matches Stash web and avoids odd no-op jobs.
        var input: [String: Any] = [:]
        if covers { input["covers"] = true }
        // Stash renders animated image previews only inside the video preview task, so
        // `imagePreviews` alone is a job that does nothing (the web UI greys it out without
        // Previews). Existing video previews are skipped unless `overwrite` is set.
        if previews || imagePreviews { input["previews"] = true }
        if imagePreviews { input["imagePreviews"] = true }
        if sprites { input["sprites"] = true }
        if markers { input["markers"] = true }
        if markerImagePreviews { input["markerImagePreviews"] = true }
        if markerScreenshots { input["markerScreenshots"] = true }
        if transcodes { input["transcodes"] = true }
        if phashes { input["phashes"] = true }
        if interactiveHeatmapsSpeeds { input["interactiveHeatmapsSpeeds"] = true }
        if clipPreviews { input["clipPreviews"] = true }
        if imageThumbnails { input["imageThumbnails"] = true }
        if imagePhashes { input["imagePhashes"] = true }
        if overwrite { input["overwrite"] = true }
        if let sceneIDs, !sceneIDs.isEmpty {
            input["sceneIDs"] = sceneIDs
        }
        if let markerIDs, !markerIDs.isEmpty {
            input["markerIDs"] = markerIDs
        }
        let query = GraphQLQueries.loadQuery(named: "metadataGenerate")
        let body: [String: Any] = ["query": query, "variables": ["input": input]]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(false, tr("error_build_generate_request"), nil)
            return
        }
        performGraphQLQuery(query: bodyString) { (response: GenericMutationResponse?) in
            if let jobId = response?.data?["metadataGenerate"], !jobId.isEmpty {
                completion(true, tr("action_generate_started_successfully"), jobId)
            } else if response != nil {
                completion(true, tr("action_generate_started_successfully"), nil)
            } else {
                completion(false, tr("error_start_generate_please_check_your"), nil)
            }
        }
    }

    // MARK: - Server tasks (Settings › Server, as on the web UI's Tasks page)

    /// Result of a server task: whether the server took it, and its job id or returned text.
    struct ServerTaskResult {
        let ok: Bool
        let value: String?
        let error: String?
    }

    /// Runs one task mutation and reads `data.<field>`. GraphQL errors come back as the
    /// server's own message instead of a generic failure.
    func runServerTask(_ queryName: String, field: String, input: [String: Any]?) async -> ServerTaskResult {
        let query = GraphQLQueries.loadQuery(named: queryName)
        let variables: [String: Any] = input.map { ["input": $0] } ?? [:]
        do {
            let data = try await GraphQLClient.shared.executeRaw(query: query, variables: variables)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return ServerTaskResult(ok: false, value: nil, error: tr("unreadable_server_response"))
            }
            if let errors = json["errors"] as? [[String: Any]], !errors.isEmpty {
                let message = errors.compactMap { $0["message"] as? String }.joined(separator: "\n")
                return ServerTaskResult(ok: false, value: nil, error: message.isEmpty ? tr("server_rejected_task") : message)
            }
            let value = (json["data"] as? [String: Any])?[field]
            let text = value as? String ?? (value as? NSNumber)?.stringValue
            return ServerTaskResult(ok: true, value: text, error: nil)
        } catch {
            AppLog.error("❌ \(queryName) failed: \(error.localizedDescription)")
            return ServerTaskResult(ok: false, value: nil, error: error.localizedDescription)
        }
    }

    /// What the web UI's Tasks page starts `task` ("autoTag" / "generate") with:
    /// `ui.taskDefaults.<task>`, else `configuration.defaults.<task>`. Empty when neither is set.
    private func fetchServerTaskDefaults(_ task: String) async -> [String: Any] {
        let query = GraphQLQueries.loadQuery(named: "configurationTaskDefaults")
        guard let data = try? await GraphQLClient.shared.executeRaw(query: query, variables: [:]),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let configuration = (json["data"] as? [String: Any])?["configuration"] as? [String: Any]
        else { return [:] }
        let ui = configuration["ui"] as? [String: Any]
        if let fromUI = (ui?["taskDefaults"] as? [String: Any])?[task] as? [String: Any], !fromUI.isEmpty {
            return fromUI
        }
        return ((configuration["defaults"] as? [String: Any])?[task] as? [String: Any]) ?? [:]
    }

    private static let generateFlagKeys: Set<String> = [
        "covers", "sprites", "previews", "imagePreviews", "markers", "markerImagePreviews",
        "markerScreenshots", "transcodes", "forceTranscodes", "phashes", "interactiveHeatmapsSpeeds",
        "imageThumbnails", "clipPreviews", "imagePhashes", "overwrite"
    ]

    /// Generate with the server's saved choices, like the web UI's Generate button. Without
    /// saved choices it uses the web UI's own defaults (covers, sprites, phashes, previews, markers).
    func triggerGenerateWithServerDefaults() async -> ServerTaskResult {
        let defaults = await fetchServerTaskDefaults("generate")
        var input: [String: Any] = [:]
        for (key, value) in defaults where Self.generateFlagKeys.contains(key) {
            if let flag = value as? Bool, flag { input[key] = true }
        }
        // Newer than the oldest supported server: dropped rather than failing the whole job.
        if !StashServerCapabilities.supports031 { input["imagePhashes"] = nil }
        if input.isEmpty {
            input = ["covers": true, "sprites": true, "phashes": true, "previews": true, "markers": true]
        }
        if input["imagePreviews"] != nil { input["previews"] = true }
        return await runServerTask("metadataGenerate", field: "metadataGenerate", input: input)
    }

    /// Auto Tag over the whole library with the server's saved choices; all performers,
    /// studios and tags when none are saved (the web UI's default).
    func triggerAutoTag() async -> ServerTaskResult {
        let defaults = await fetchServerTaskDefaults("autoTag")
        var input: [String: Any] = [:]
        for key in ["performers", "studios", "tags"] {
            if let ids = defaults[key] as? [String], !ids.isEmpty { input[key] = ids }
        }
        if input.isEmpty {
            input = ["performers": ["*"], "studios": ["*"], "tags": ["*"]]
        }
        return await runServerTask("metadataAutoTag", field: "metadataAutoTag", input: input)
    }

    /// Removes database entries whose files are gone. `dryRun` only logs what it would remove.
    func triggerClean(dryRun: Bool) async -> ServerTaskResult {
        await runServerTask("metadataClean", field: "metadataClean", input: ["dryRun": dryRun])
    }

    /// Deletes generated files without a database entry (the web UI's defaults: everything).
    func triggerCleanGenerated() async -> ServerTaskResult {
        await runServerTask("metadataCleanGenerated", field: "metadataCleanGenerated", input: [
            "blobFiles": true, "sprites": true, "screenshots": true, "transcodes": true,
            "markers": true, "imageThumbnails": true, "dryRun": false
        ])
    }

    func triggerOptimiseDatabase() async -> ServerTaskResult {
        await runServerTask("optimiseDatabase", field: "optimiseDatabase", input: nil)
    }

    /// Writes a database backup into the server's backup directory. Runs synchronously on the
    /// server; `value` is empty because nothing is downloaded.
    func triggerBackupDatabase() async -> ServerTaskResult {
        await runServerTask("backupDatabase", field: "backupDatabase", input: ["download": false])
    }

    /// Generates still thumbnails for markers on a scene (frame at each marker's start time).
    ///
    /// Important: scope via `sceneIDs`, not only `markerIDs`. Stash's per-marker generate path
    /// does not create `generated/markers/<hash>/`, so screenshot writes fail for new scenes.
    func generateMarkerScreenshots(sceneId: String, completion: @escaping (Bool, String?) -> Void) {
        guard !sceneId.isEmpty else {
            completion(false, nil)
            return
        }
        triggerGenerateReturningJobId(
            markerScreenshots: true,
            overwrite: true,
            sceneIDs: [sceneId]
        ) { success, _, jobId in
            completion(success, jobId)
        }
    }

    /// Generates the video preview (`markers`) and animated image preview (`markerImagePreviews`)
    /// for a scene's markers — what Feeds and the marker cards play. Without this a new marker
    /// had no preview until someone ran Generate on the server.
    ///
    /// No `overwrite`: Stash skips markers that already have their files, so only the new one
    /// is rendered. Scoped by `sceneIDs` for the same directory reason as the screenshots.
    func generateMarkerPreviews(sceneId: String, completion: ((Bool) -> Void)? = nil) {
        guard !sceneId.isEmpty else {
            completion?(false)
            return
        }
        triggerGenerateReturningJobId(
            markers: true,
            markerImagePreviews: true,
            sceneIDs: [sceneId]
        ) { success, _, _ in
            if !success {
                AppLog.error("⚠️ Marker preview generate failed to start for scene \(sceneId)")
            }
            completion?(success)
        }
    }



struct GenerateData: Codable {
    let metadataGenerate: Int?
}
    
    // MARK: - Statistics
    // fetchStatistics already exists in file
    
    // MARK: - Mutations
    
    func toggleTagFavorite(tagId: String, favorite: Bool, completion: @escaping (Bool) -> Void) {
        let mutation = GraphQLQueries.tagUpdateFavoriteMutation
        
        let variables: [String: Any] = [
            "input": [
                "id": tagId,
                "favorite": favorite
            ]
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(false)
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: TagUpdateResponse?) in
            if let _ = response?.data?.tagUpdate {
                completion(true)
            } else {
                completion(false)
            }
        }
    }

    /// Updates tag metadata shown on the detail screen (edit mode).
    /// `aliases` nil leaves them untouched (a tag loaded without them must not lose its aliases).
    /// Sets the tags a tag belongs to (empty = top level).
    func updateTagParents(tagId: String, parentIds: [String], completion: @escaping (Bool) -> Void) {
        let input: [String: Any] = ["id": tagId, "parent_ids": parentIds]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": GraphQLQueries.tagUpdateParentsMutation, "variables": ["input": input]]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(false)
            return
        }
        performGraphQLQuery(query: bodyString) { (response: TagUpdateResponse?) in
            let ok = response?.data?.tagUpdate != nil
            // The tag moved in the hierarchy: the Tags list ("Hide sub-tags") and the sub-tag
            // sections of open tag pages reload.
            if ok { Self.postEntityUpdated("TagParentsChanged", key: "tagId", id: tagId) }
            completion(ok)
        }
    }

    /// Every tag in name order (the parent tag picker).
    func fetchAllTagsByName(completion: @escaping ([Tag]) -> Void) {
        let variables: [String: Any] = ["filter": ["per_page": -1, "sort": "name", "direction": "ASC"], "tag_filter": [:]]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": GraphQLQueries.queryWithFragments("findTags"), "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion([]); return
        }
        performGraphQLQuery(query: bodyString) { (response: TagsResponse?) in
            DispatchQueue.main.async { completion(response?.data?.findTags.tags ?? []) }
        }
    }

    func updateTagDetails(
        tagId: String,
        name: String,
        description: String?,
        aliases: [String]? = nil,
        completion: @escaping (Bool) -> Void
    ) {
        let mutation = GraphQLQueries.tagUpdateDetailsMutation
        var input: [String: Any] = [
            "id": tagId,
            "name": name
        ]
        input["description"] = description ?? NSNull()
        if let aliases { input["aliases"] = aliases }

        let variables: [String: Any] = ["input": input]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(false)
            return
        }
        performGraphQLQuery(query: bodyString) { (response: TagUpdateResponse?) in
            completion(response?.data?.tagUpdate != nil)
        }
    }
    
    func showScene(sceneId: String) {
        // Implement logic to show scene details or play it
        AppLog.debug("Show scene not implemented")
    }

    func updateImageRating(imageId: String, rating100: Int?, completion: @escaping (Bool) -> Void) {
        let mutation = GraphQLQueries.imageUpdateRatingMutation
        
        let variables: [String: Any] = [
            "input": [
                "id": imageId,
                "rating100": rating100 as Any
            ]
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(false)
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: ImageUpdateResponse?) in
            if let _ = response?.data?.imageUpdate {
                DispatchQueue.main.async {
                    self.patchImageRatingInLists(imageId: imageId, rating100: rating100)
                    var userInfo: [String: Any] = ["imageId": imageId]
                    if let rating100 {
                        userInfo["rating100"] = rating100
                    }
                    if let image = self.imageInLists(id: imageId) {
                        let title = image.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        if !title.isEmpty {
                            userInfo["title"] = title
                        }
                        if let thumb = image.paths?.thumbnail ?? image.paths?.preview ?? image.paths?.image {
                            userInfo["thumbnailPath"] = thumb
                        }
                    }
                    NotificationCenter.default.post(
                        name: NSNotification.Name("ImageRatingUpdated"),
                        object: nil,
                        userInfo: userInfo
                    )
                }
                completion(true)
            } else {
                completion(false)
            }
        }
    }

    func incrementImageOCounter(imageId: String, completion: ((Int?) -> Void)? = nil) {
        let mutation = """
        {
          "query": "mutation ImageIncrementO($id: ID!) { imageIncrementO(id: $id) }",
          "variables": { "id": "\(imageId)" }
        }
        """
        
        AppLog.debug("📷 IMAGE O: Sending increment mutation for image \(imageId)")
        performGraphQLMutationSilent(query: mutation) { result in
            if let result = result,
               let data = result["data"]?.value as? [String: Any],
               let count = data["imageIncrementO"] as? Int {
                AppLog.debug("✅ IMAGE O: Success for image \(imageId). New count: \(count)")
                DispatchQueue.main.async {
                    self.patchImageOCounterInLists(imageId: imageId, oCounter: count)
                    NotificationCenter.default.post(
                        name: NSNotification.Name("ImageOCounterUpdated"),
                        object: nil,
                        userInfo: ["imageId": imageId, "oCounter": count]
                    )
                    completion?(count)
                }
            } else {
                AppLog.error("❌ IMAGE O: Failed for image \(imageId)")
                DispatchQueue.main.async {
                    completion?(nil)
                }
            }
        }
    }
    
    func updateImageOCounter(imageId: String, oCounter: Int?, completion: @escaping (Bool) -> Void) {
        let mutation = GraphQLQueries.imageUpdateOCounterMutation
        
        let variables: [String: Any] = [
            "input": [
                "id": imageId,
                "o_counter": oCounter as Any
            ]
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(false)
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: ImageUpdateResponse?) in
            if let _ = response?.data?.imageUpdate {
                DispatchQueue.main.async {
                    if let oCounter {
                        self.patchImageOCounterInLists(imageId: imageId, oCounter: oCounter)
                        NotificationCenter.default.post(
                            name: NSNotification.Name("ImageOCounterUpdated"),
                            object: nil,
                            userInfo: ["imageId": imageId, "oCounter": oCounter]
                        )
                    }
                }
                completion(true)
            } else {
                completion(false)
            }
        }
    }
    
    func toggleSceneOrganized(sceneId: String, organized: Bool, completion: @escaping (Bool) -> Void) {
        let mutation = GraphQLQueries.sceneUpdateOrganizedMutation
        
        let variables: [String: Any] = [
            "input": [
                "id": sceneId,
                "organized": organized
            ]
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(false)
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: SceneUpdateResponse?) in
            if let _ = response?.data?.sceneUpdate {
                completion(true)
            } else {
                completion(false)
            }
        }
    }
    
    func updateSceneRating(sceneId: String, rating100: Int?, completion: @escaping (Bool) -> Void) {
        let mutation = GraphQLQueries.sceneUpdateRatingMutation
        
        let variables: [String: Any] = [
            "input": [
                "id": sceneId,
                "rating100": rating100 as Any
            ]
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(false)
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: SceneUpdateResponse?) in
            if let _ = response?.data?.sceneUpdate {
                // Notify observers that the rating changed
                DispatchQueue.main.async {
                    var userInfo: [String: Any] = ["sceneId": sceneId]
                    if let rating100 {
                        userInfo["rating100"] = rating100
                    }
                    NotificationCenter.default.post(
                        name: NSNotification.Name("SceneRatingUpdated"),
                        object: nil,
                        userInfo: userInfo
                    )
                }
                completion(true)
            } else {
                completion(false)
            }
        }
    }
    
    /// Creates a scene marker. Completion receives `(success, createdMarker)`.
    func createSceneMarker(sceneId: String, title: String, seconds: Double, endSeconds: Double? = nil, primaryTagId: String, completion: @escaping (Bool, SceneMarker?) -> Void) {
        let mutation = GraphQLQueries.sceneMarkerCreateMutation
        
        var input: [String: Any] = [
            "scene_id": sceneId,
            "title": title,
            "seconds": seconds,
            "primary_tag_id": primaryTagId
        ]
        
        if let endSeconds = endSeconds {
            input["end_seconds"] = endSeconds
        }
        
        let variables: [String: Any] = [
            "input": input
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(false, nil)
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: SceneMarkerCreateResponse?) in
            if let marker = response?.data?.sceneMarkerCreate {
                completion(true, marker)
            } else {
                completion(false, nil)
            }
        }
    }
    
    func fetchAllPerformers(completion: @escaping ([Performer]) -> Void) {
        let query = GraphQLQueries.queryWithFragments("findPerformers")
        let variables: [String: Any] = [
            "filter": ["per_page": 1000, "sort": "scenes_count", "direction": "DESC"],
            "performer_filter": [:]
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion([]); return
        }
        performGraphQLQuery(query: bodyString) { (response: PerformersResponse?) in
            completion(response?.data?.findPerformers.performers ?? [])
        }
    }

    /// `allByName`: every studio in name order (the parent studio picker) instead of the
    /// 1000 with the most scenes.
    func fetchAllStudios(allByName: Bool = false, completion: @escaping ([Studio]) -> Void) {
        let query = GraphQLQueries.queryWithFragments("findStudios")
        let variables: [String: Any] = [
            "filter": allByName
                ? ["per_page": -1, "sort": "name", "direction": "ASC"]
                : ["per_page": 1000, "sort": "scenes_count", "direction": "DESC"],
            "studio_filter": [:]
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion([]); return
        }
        performGraphQLQuery(query: bodyString) { (response: StudiosResponse?) in
            completion(response?.data?.findStudios.studios ?? [])
        }
    }

    /// Max rows returned for studio/tag live-filter dropdown queries — top N by the relevant count on the server (groups use a separate larger page size).
    private static let sceneLiveFilterPickerMaxResults = 50

    /// Studios suitable for live-filter dropdowns (has scenes / images / galleries); top ``sceneLiveFilterPickerMaxResults`` by the relevant count.
    func fetchStudiosForLiveFilterPicker(mode: LiveFilterStudioPickerMode, completion: @escaping ([Studio]) -> Void) {
        let query = GraphQLQueries.queryWithFragments("findStudios")
        let studioFilter: [String: Any]
        let sortField: String
        switch mode {
        case .scenesHasScenes:
            studioFilter = ["scene_count": ["value": 0, "modifier": "GREATER_THAN"]]
            sortField = "scenes_count"
        case .imagesHasImages:
            studioFilter = ["image_count": ["value": 0, "modifier": "GREATER_THAN"]]
            sortField = "images_count"
        case .galleriesHasGalleries:
            studioFilter = ["gallery_count": ["value": 0, "modifier": "GREATER_THAN"]]
            sortField = "galleries_count"
        }
        let variables: [String: Any] = [
            "filter": [
                "page": 1,
                "per_page": Self.sceneLiveFilterPickerMaxResults,
                "sort": sortField,
                "direction": "DESC"
            ],
            "studio_filter": sanitizeFilter(studioFilter)
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            Task { @MainActor in completion([]) }
            return
        }
        performGraphQLQuery(query: bodyString) { (response: StudiosResponse?) in
            var list = response?.data?.findStudios.studios ?? []
            switch mode {
            case .scenesHasScenes:
                list.sort { $0.sceneCount > $1.sceneCount }
            case .imagesHasImages:
                list.sort { ($0.imageCount ?? 0) > ($1.imageCount ?? 0) }
            case .galleriesHasGalleries:
                list.sort { ($0.galleryCount ?? 0) > ($1.galleryCount ?? 0) }
            }
            Task { @MainActor in completion(list) }
        }
    }

    /// Tags that appear on at least one scene — for scene live-filter pickers; sorted by `scene_count` desc.
    func fetchTagsForSceneLiveFilterPicker(completion: @escaping ([Tag]) -> Void) {
        let query = GraphQLQueries.queryWithFragments("findTags")
        let variables: [String: Any] = [
            "filter": [
                "page": 1,
                "per_page": Self.sceneLiveFilterPickerMaxResults,
                "sort": "scenes_count",
                "direction": "DESC"
            ],
            "tag_filter": sanitizeFilter([
                "scene_count": ["value": 0, "modifier": "GREATER_THAN"]
            ])
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            Task { @MainActor in completion([]) }
            return
        }
        performGraphQLQuery(query: bodyString) { (response: TagsResponse?) in
            let list = response?.data?.findTags.tags ?? []
            Task { @MainActor in completion(list) }
        }
    }

    /// Tags that appear on at least one image — for image live-filter pickers; sorted by `image_count` desc.
    func fetchTagsForImageLiveFilterPicker(completion: @escaping ([Tag]) -> Void) {
        let query = GraphQLQueries.queryWithFragments("findTags")
        let variables: [String: Any] = [
            "filter": [
                "page": 1,
                "per_page": Self.sceneLiveFilterPickerMaxResults,
                "sort": "images_count",
                "direction": "DESC"
            ],
            "tag_filter": sanitizeFilter([
                "image_count": ["value": 0, "modifier": "GREATER_THAN"]
            ])
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            Task { @MainActor in completion([]) }
            return
        }
        performGraphQLQuery(query: bodyString) { (response: TagsResponse?) in
            var list = response?.data?.findTags.tags ?? []
            list.sort { ($0.imageCount ?? 0) > ($1.imageCount ?? 0) }
            Task { @MainActor in completion(list) }
        }
    }

    /// Tags hanging off at least one entity of a given kind — for the criteria-editor pickers.
    /// `countField` is a `TagFilterType` count (`performer_count`, …); `nil` fetches every tag.
    private func fetchTagsForFilterPicker(
        countField: String?,
        sortField: String,
        direction: String = "DESC",
        completion: @escaping ([Tag]) -> Void
    ) {
        let query = GraphQLQueries.queryWithFragments("findTags")
        var variables: [String: Any] = [
            "filter": [
                "page": 1,
                "per_page": Self.sceneLiveFilterPickerMaxResults,
                "sort": sortField,
                "direction": direction
            ]
        ]
        if let countField {
            variables["tag_filter"] = sanitizeFilter([
                countField: ["value": 0, "modifier": "GREATER_THAN"]
            ])
        }
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            Task { @MainActor in completion([]) }
            return
        }
        performGraphQLQuery(query: bodyString) { (response: TagsResponse?) in
            let list = response?.data?.findTags.tags ?? []
            Task { @MainActor in completion(list) }
        }
    }

    /// Tags that appear on at least one performer — for `performer_tags` and the performers catalog.
    func fetchTagsForPerformerFilterPicker(completion: @escaping ([Tag]) -> Void) {
        fetchTagsForFilterPicker(
            countField: "performer_count",
            sortField: "performers_count",
            completion: completion
        )
    }

    /// Tags that appear on at least one gallery.
    func fetchTagsForGalleryFilterPicker(completion: @escaping ([Tag]) -> Void) {
        fetchTagsForFilterPicker(
            countField: "gallery_count",
            sortField: "galleries_count",
            completion: completion
        )
    }

    /// Tags that appear on at least one scene marker.
    func fetchTagsForMarkerFilterPicker(completion: @escaping ([Tag]) -> Void) {
        fetchTagsForFilterPicker(
            countField: "marker_count",
            sortField: "scene_markers_count",
            completion: completion
        )
    }

    /// Tags that appear on at least one group, the most used first.
    func fetchTagsForGroupFilterPicker(completion: @escaping ([Tag]) -> Void) {
        fetchTagsForFilterPicker(
            countField: "group_count",
            sortField: "groups_count",
            completion: completion
        )
    }

    /// Tags that appear on at least one studio. Sorted by name — `findTags` has no
    /// `studios_count` sort key, and `studio_count` is not in `TagFields`.
    func fetchTagsForStudioFilterPicker(completion: @escaping ([Tag]) -> Void) {
        fetchTagsForFilterPicker(
            countField: "studio_count",
            sortField: "name",
            direction: "ASC",
            completion: completion
        )
    }

    /// Every tag, name-sorted — for the tag hierarchy pickers (`parents` / `children`), where a
    /// parent tag may well be attached to nothing itself.
    func fetchAllTagsForFilterPicker(completion: @escaping ([Tag]) -> Void) {
        fetchTagsForFilterPicker(
            countField: nil,
            sortField: "name",
            direction: "ASC",
            completion: completion
        )
    }

    #if !os(tvOS)
    /// Top performers for the criteria-editor multi-ID pickers (iOS only — `FilterEntityOption`
    /// lives in the iOS-only Filters module).
    /// Server-side name search for the criteria-editor pickers.
    ///
    /// The cached option lists are the *most used* entries (sorted by usage count, capped per_page),
    /// so anything in the long tail is simply absent. This queries Stash by name instead, letting the
    /// picker reach entries the cached list never contained.
    func searchFilterPickerOptions(
        kind: FilterPickerOptionsStore.Kind,
        query rawQuery: String,
        limit: Int = 60,
        completion: @escaping ([FilterEntityOption]) -> Void
    ) {
        let term = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else {
            Task { @MainActor in completion([]) }
            return
        }

        let findFilter: [String: Any] = ["page": 1, "per_page": limit, "q": term]

        func run<R: Decodable>(_ queryName: String, _ extract: @escaping (R) -> [FilterEntityOption]) {
            let query = GraphQLQueries.queryWithFragments(queryName)
            guard let bodyData = try? JSONSerialization.data(
                    withJSONObject: ["query": query, "variables": ["filter": findFilter]]),
                  let bodyString = String(data: bodyData, encoding: .utf8) else {
                Task { @MainActor in completion([]) }
                return
            }
            performGraphQLQuery(
                query: bodyString,
                clearsGlobalErrorMessageOnStart: false,
                setsGlobalLoading: false
            ) { (response: R?) in
                let list = response.map(extract) ?? []
                Task { @MainActor in completion(list) }
            }
        }

        switch kind {
        // Every tag picker searches the full tag list: the cached lists are per-entity "most used"
        // slices, and re-applying that filter here would hide exactly the long-tail hits the
        // search exists for.
        case .tags, .imageTags, .performerTags, .studioTags, .galleryTags, .markerTags, .groupTags, .allTags:
            // Stash's `q` also matches tag aliases, so the hits need them for the local filter.
            run("findTagPickerOptions") { (r: TagsResponse) in
                (r.data?.findTags.tags ?? []).map {
                    FilterEntityOption(id: $0.id, name: $0.name, aliases: $0.aliases ?? [])
                }
            }
        case .studios, .imageStudios, .galleryStudios:
            run("findStudios") { (r: StudiosResponse) in
                (r.data?.findStudios.studios ?? []).map { FilterEntityOption(id: $0.id, name: $0.name) }
            }
        case .groups:
            run("findGroups") { (r: GroupsResponse) in
                (r.data?.findGroups.groups ?? []).map { FilterEntityOption(id: $0.id, name: $0.name) }
            }
        case .performers:
            run("findPerformers") { (r: PerformersResponse) in
                (r.data?.findPerformers.performers ?? []).map { FilterEntityOption(id: $0.id, name: $0.name) }
            }
        case .folders:
            fetchFolderPickerOptions(pathContains: term, limit: limit, completion: completion)
        }
    }

    /// Folders for the Folder criterion (Stash 0.32+), named by their full path like the web UI.
    /// Without a search term: the first folders by path.
    func fetchFolderPickerOptions(
        pathContains term: String? = nil,
        limit: Int = 300,
        completion: @escaping ([FilterEntityOption]) -> Void
    ) {
        guard StashServerCapabilities.supports032 else {
            Task { @MainActor in completion([]) }
            return
        }
        var variables: [String: Any] = [
            "filter": ["page": 1, "per_page": limit, "sort": "path", "direction": "ASC"]
        ]
        if let term, !term.isEmpty {
            variables["folder_filter"] = ["path": ["value": term, "modifier": "INCLUDES"]]
        }
        let query = GraphQLQueries.loadQuery(named: "findFolderPickerOptions")
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            Task { @MainActor in completion([]) }
            return
        }
        performGraphQLQuery(
            query: bodyString,
            clearsGlobalErrorMessageOnStart: false,
            setsGlobalLoading: false
        ) { (response: FolderPickerResponse?) in
            let list = (response?.data?.findFolders.folders ?? []).map { FilterEntityOption(id: $0.id, name: $0.path) }
            Task { @MainActor in completion(list) }
        }
    }

    func fetchPerformersForFilterPicker(completion: @escaping ([FilterEntityOption]) -> Void) {
        fetchAllPerformers { list in
            let options = list.map { FilterEntityOption(id: $0.id, name: $0.name) }
            Task { @MainActor in completion(options) }
        }
    }
    #endif

    /// Groups with at least one scene — for scene live-filter pickers (no 50-cap; large `per_page` like catalog).
    func fetchGroupsForSceneLiveFilterPicker(completion: @escaping ([StashGroup]) -> Void) {
        let query = GraphQLQueries.queryWithFragments("findGroups")
        let variables: [String: Any] = [
            "filter": [
                "page": 1,
                "per_page": 1000,
                "sort": "scenes_count",
                "direction": "DESC"
            ],
            "group_filter": sanitizeFilter([
                "scene_count": ["value": 0, "modifier": "GREATER_THAN"]
            ])
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            Task { @MainActor in completion([]) }
            return
        }
        performGraphQLQuery(query: bodyString) { (response: GroupsResponse?) in
            var list = response?.data?.findGroups.groups ?? []
            list.sort { ($0.scene_count ?? 0) > ($1.scene_count ?? 0) }
            Task { @MainActor in completion(list) }
        }
    }

    func updateScenePerformers(sceneId: String, performerIds: [String], completion: @escaping (Bool) -> Void) {
        let mutation = GraphQLQueries.sceneUpdatePerformersMutation
        let variables: [String: Any] = ["input": ["id": sceneId, "performer_ids": performerIds]]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(false); return
        }
        performGraphQLQuery(query: bodyString) { (response: SceneUpdateResponse?) in
            completion(response?.data?.sceneUpdate != nil)
        }
    }

    func updateSceneStudio(sceneId: String, studioId: String?, completion: @escaping (Bool) -> Void) {
        let mutation = GraphQLQueries.sceneUpdateStudioMutation
        var input: [String: Any] = ["id": sceneId]
        if let sid = studioId { input["studio_id"] = sid } else { input["studio_id"] = NSNull() }
        let variables: [String: Any] = ["input": input]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(false); return
        }
        performGraphQLQuery(query: bodyString) { (response: SceneUpdateResponse?) in
            completion(response?.data?.sceneUpdate != nil)
        }
    }

    func updateSceneTags(sceneId: String, tagIds: [String], completion: @escaping (Bool) -> Void) {
        let mutation = GraphQLQueries.sceneUpdateTagsMutation
        let variables: [String: Any] = ["input": ["id": sceneId, "tag_ids": tagIds]]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(false); return
        }
        performGraphQLQuery(query: bodyString) { (response: SceneUpdateResponse?) in
            completion(response?.data?.sceneUpdate != nil)
        }
    }

    func fetchAllGroupsForScene(completion: @escaping ([StashGroup]) -> Void) {
        let query = GraphQLQueries.findGroupsForSceneQuery
        let variables: [String: Any] = ["filter": ["per_page": -1, "sort": "name", "direction": "ASC"]]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else { completion([]); return }
        struct Resp: Codable { let data: RData? }
        struct RData: Codable { let findGroups: RGroups }
        struct RGroups: Codable { let groups: [StashGroup] }
        performGraphQLQuery(query: bodyString) { (response: Resp?) in
            completion(response?.data?.findGroups.groups ?? [])
        }
    }

    func updateSceneGroups(sceneId: String, groupIds: [String], completion: @escaping (Bool) -> Void) {
        let mutation = GraphQLQueries.sceneUpdateGroupsMutation
        let groupsInput = groupIds.map { ["group_id": $0] }
        let variables: [String: Any] = ["input": ["id": sceneId, "groups": groupsInput]]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else { completion(false); return }
        performGraphQLQuery(query: bodyString) { (response: SceneUpdateResponse?) in
            completion(response?.data?.sceneUpdate != nil)
        }
    }

    func fetchAllGalleriesForScene(completion: @escaping ([Gallery]) -> Void) {
        fetchGalleriesForSceneEdit(performerIds: [], completion: completion)
    }

    /// Galleries for the scene-edit sheet. When `performerIds` is non-empty, only galleries
    /// that include at least one of those performers are returned (with cover thumbnails).
    func fetchGalleriesForSceneEdit(performerIds: [String], completion: @escaping ([Gallery]) -> Void) {
        let query = GraphQLQueries.findGalleriesForSceneQuery
        var variables: [String: Any] = ["filter": ["per_page": -1, "sort": "title", "direction": "ASC"]]
        if !performerIds.isEmpty {
            variables["gallery_filter"] = [
                "performers": [
                    "value": performerIds,
                    "modifier": "INCLUDES"
                ]
            ]
        }
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else { completion([]); return }
        struct Resp: Codable { let data: RData? }
        struct RData: Codable { let findGalleries: RGalleries }
        struct RGalleries: Codable { let galleries: [Gallery] }
        performGraphQLQuery(query: bodyString) { (response: Resp?) in
            completion(response?.data?.findGalleries.galleries ?? [])
        }
    }
    func updateSceneGalleries(sceneId: String, galleryIds: [String], completion: @escaping (Bool) -> Void) {
        let mutation = GraphQLQueries.sceneUpdateGalleriesMutation
        let variables: [String: Any] = ["input": ["id": sceneId, "gallery_ids": galleryIds]]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else { completion(false); return }
        performGraphQLQuery(query: bodyString) { (response: SceneUpdateResponse?) in
            completion(response?.data?.sceneUpdate != nil)
        }
    }

    /// One-shot gallery image preview for scene detail strips (does not touch `galleryImages`).
    func fetchGalleryPreviewImages(galleryId: String, limit: Int = 30, completion: @escaping ([StashImage]) -> Void) {
        let query = GraphQLQueries.queryWithFragments("findImages")
        let variables: [String: Any] = [
            "filter": [
                "page": 1,
                "per_page": limit,
                "sort": "path",
                "direction": "ASC"
            ],
            "image_filter": [
                "galleries": [
                    "value": [galleryId],
                    "modifier": "INCLUDES"
                ]
            ]
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion([])
            return
        }
        performGraphQLQuery(query: bodyString) { (response: GalleryImagesResponse?) in
            completion(response?.data?.findImages.images ?? [])
        }
    }

    /// `code`: the new studio code (`""` clears it); `nil` leaves it untouched.
    func updateSceneTitleAndDetails(sceneId: String, title: String?, details: String?, code: String? = nil, completion: @escaping (Bool) -> Void) {
        let mutation = GraphQLQueries.sceneUpdateTitleDetailsMutation
        var input: [String: Any] = ["id": sceneId]
        if let t = title { input["title"] = t } else { input["title"] = NSNull() }
        if let d = details { input["details"] = d } else { input["details"] = NSNull() }
        if let code { input["code"] = code }
        let variables: [String: Any] = ["input": input]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(false); return
        }
        performGraphQLQuery(query: bodyString) { (response: SceneUpdateResponse?) in
            completion(response?.data?.sceneUpdate != nil)
        }
    }

    /// Writes spoken language into Stash scene `custom_fields.language`.
    func updateSceneLanguage(sceneId: String, languageCode: String?, completion: @escaping (Bool) -> Void) {
        let mutation = GraphQLQueries.sceneUpdateLanguageMutation
        var partial: [String: Any] = [:]
        if let languageCode, !languageCode.isEmpty {
            partial["language"] = languageCode
        } else {
            partial["language"] = NSNull()
        }
        let input: [String: Any] = [
            "id": sceneId,
            "custom_fields": ["partial": partial]
        ]
        let variables: [String: Any] = ["input": input]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(false); return
        }
        performGraphQLQuery(query: bodyString) { (response: SceneUpdateResponse?) in
            completion(response?.data?.sceneUpdate != nil)
        }
    }

    func createPerformer(name: String, completion: @escaping (Performer?) -> Void) {
        let mutation = GraphQLQueries.performerCreateMutation
        let variables: [String: Any] = ["input": ["name": name]]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else { completion(nil); return }
        performGraphQLQuery(query: bodyString) { (response: PerformerCreateResponse?) in
            completion(response?.data?.performerCreate)
        }
    }

    func createStudio(name: String, completion: @escaping (Studio?) -> Void) {
        let mutation = GraphQLQueries.studioCreateMutation
        let variables: [String: Any] = ["input": ["name": name]]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else { completion(nil); return }
        performGraphQLQuery(query: bodyString) { (response: StudioCreateResponse?) in
            completion(response?.data?.studioCreate)
        }
    }

    func createGroup(name: String, completion: @escaping (StashGroup?) -> Void) {
        let mutation = GraphQLQueries.groupCreateMutation
        let variables: [String: Any] = ["input": ["name": name]]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else { completion(nil); return }
        performGraphQLQuery(query: bodyString) { (response: GroupCreateResponse?) in
            completion(response?.data?.groupCreate)
        }
    }

    func createTag(name: String, completion: @escaping (Tag?) -> Void) {
        let mutation = GraphQLQueries.tagCreateMutation
        let variables: [String: Any] = ["input": ["name": name]]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else { completion(nil); return }
        performGraphQLQuery(query: bodyString) { (response: TagCreateResponse?) in
            completion(response?.data?.tagCreate)
        }
    }

    /// The tag picker's list: the 1000 tags used most on the kind being edited (`context`), with
    /// that kind's count. The sort decides what the cut keeps — a tag heavy on images but absent
    /// from scenes would fall outside a scene-sorted page. A server that rejects the group count
    /// or sort gets the tags by name without a count instead of an empty picker.
    func fetchAllTags(for context: TagCountContext, completion: @escaping ([Tag]) -> Void) {
        var query = GraphQLQueries.queryWithFragments("findTags")
        if let extra = context.extraCountField {
            query = query.replacingOccurrences(of: "...TagFields", with: "...TagFields\n      \(extra)")
        }
        let variables: [String: Any] = [
            "filter": [
                "per_page": 1000,
                "sort": context.sortField,
                "direction": "DESC"
            ],
            "tag_filter": [:]
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion([])
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: TagsResponse?) in
            if let tags = response?.data?.findTags.tags {
                completion(tags)
            } else if context.extraCountField != nil {
                self.fetchAllTagsByName { completion($0) }
            } else {
                completion([])
            }
        }
    }
    
    func togglePerformerFavorite(performerId: String, favorite: Bool, completion: @escaping (Bool) -> Void) {
        let mutation = GraphQLQueries.performerUpdateFavoriteMutation
        
        let variables: [String: Any] = [
            "input": [
                "id": performerId,
                "favorite": favorite
            ]
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(false)
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: PerformerUpdateResponse?) in
            if let _ = response?.data?.performerUpdate {
                Self.postEntityUpdated("PerformerUpdated", key: "performerId", id: performerId)
                completion(true)
            } else {
                completion(false)
            }
        }
    }
    
    func setPerformerImage(performerId: String, imageURL: String, completion: @escaping (Bool) -> Void) {
        let mutation = GraphQLQueries.performerUpdateImageMutation
        let variables: [String: Any] = [
            "input": [
                "id": performerId,
                "image": imageURL
            ]
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(false)
            return
        }
        performGraphQLQuery(query: bodyString) { (response: PerformerUpdateResponse?) in
            let ok = response?.data?.performerUpdate != nil
            if ok { Self.postEntityUpdated("PerformerUpdated", key: "performerId", id: performerId) }
            completion(ok)
        }
    }

    /// Sets a tag's image from a URL or `data:image/...;base64,…` payload (same as Stash web / performer image).
    func setTagImage(tagId: String, image: String, completion: @escaping (Bool) -> Void) {
        let mutation = GraphQLQueries.tagUpdateImageMutation
        let variables: [String: Any] = [
            "input": [
                "id": tagId,
                "image": image
            ]
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(false)
            return
        }
        performGraphQLQuery(query: bodyString) { (response: TagUpdateResponse?) in
            completion(response?.data?.tagUpdate != nil)
        }
    }

    /// Sets a scene cover / thumbnail from a URL or `data:image/...;base64,…` payload.
    func setSceneCoverImage(sceneId: String, image: String, completion: @escaping (Bool) -> Void) {
        let mutation = GraphQLQueries.sceneUpdateCoverImageMutation
        let variables: [String: Any] = [
            "input": [
                "id": sceneId,
                "cover_image": image
            ]
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(false)
            return
        }
        performGraphQLQuery(query: bodyString) { (response: SceneUpdateResponse?) in
            completion(response?.data?.sceneUpdate != nil)
        }
    }

    /// Replaces the performer's own tags (the pencil of the Tags card on the performer page).
    func updatePerformerTags(performerId: String, tagIds: [String], completion: @escaping (Bool) -> Void) {
        let variables: [String: Any] = ["input": ["id": performerId, "tag_ids": tagIds]]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": GraphQLQueries.performerUpdateTagsMutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(false)
            return
        }
        performGraphQLQuery(query: bodyString) { (response: PerformerUpdateResponse?) in
            let ok = response?.data?.performerUpdate != nil
            if ok { Self.postEntityUpdated("PerformerUpdated", key: "performerId", id: performerId) }
            completion(ok)
        }
    }

    /// Updates performer metadata shown on the detail screen (edit mode).
    func updatePerformerDetails(
        performerId: String,
        name: String,
        disambiguation: String?,
        birthdate: String?,
        country: String?,
        gender: String?,
        ethnicity: String?,
        height: Int?,
        weight: Int?,
        measurements: String?,
        fakeTits: String?,
        penisLength: Double?,
        careerLength: String?,
        tattoos: String?,
        piercings: String?,
        aliasList: [String]?,
        rating100: Int?,
        /// nil leaves the performer's tags untouched (the key is not sent).
        tagIds: [String]? = nil,
        completion: @escaping (Bool) -> Void
    ) {
        let mutation = GraphQLQueries.performerUpdateDetailsMutation
        var input: [String: Any] = [
            "id": performerId,
            "name": name
        ]
        input["disambiguation"] = disambiguation ?? NSNull()
        input["birthdate"] = birthdate ?? NSNull()
        input["country"] = country ?? NSNull()
        input["gender"] = gender ?? NSNull()
        input["ethnicity"] = ethnicity ?? NSNull()
        input["height_cm"] = height ?? NSNull()
        input["weight"] = weight ?? NSNull()
        input["measurements"] = measurements ?? NSNull()
        input["fake_tits"] = fakeTits ?? NSNull()
        input["penis_length"] = penisLength ?? NSNull()
        input["career_length"] = careerLength ?? NSNull()
        input["tattoos"] = tattoos ?? NSNull()
        input["piercings"] = piercings ?? NSNull()
        input["alias_list"] = aliasList ?? NSNull()
        input["rating100"] = rating100 ?? NSNull()
        if let tagIds { input["tag_ids"] = tagIds }

        let variables: [String: Any] = ["input": input]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(false)
            return
        }
        performGraphQLQuery(query: bodyString) { (response: PerformerUpdateResponse?) in
            let ok = response?.data?.performerUpdate != nil
            if ok { Self.postEntityUpdated("PerformerUpdated", key: "performerId", id: performerId) }
            completion(ok)
        }
    }

    func toggleStudioFavorite(studioId: String, favorite: Bool, completion: @escaping (Bool) -> Void) {
        let mutation = GraphQLQueries.studioUpdateFavoriteMutation
        
        let variables: [String: Any] = [
            "input": [
                "id": studioId,
                "favorite": favorite
            ]
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(false)
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: StudioUpdateResponse?) in
            if let _ = response?.data?.studioUpdate {
                Self.postEntityUpdated("StudioUpdated", key: "studioId", id: studioId)
                completion(true)
            } else {
                completion(false)
            }
        }
    }

    /// Sets or clears (nil) the studio a studio belongs to.
    func updateStudioParent(studioId: String, parentId: String?, completion: @escaping (Bool) -> Void) {
        let input: [String: Any] = ["id": studioId, "parent_id": parentId ?? NSNull()]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": GraphQLQueries.studioUpdateParentMutation, "variables": ["input": input]]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(false)
            return
        }
        performGraphQLQuery(query: bodyString) { (response: StudioUpdateResponse?) in
            let ok = response?.data?.studioUpdate != nil
            if ok {
                Self.postEntityUpdated("StudioUpdated", key: "studioId", id: studioId)
                // The studio moved in the hierarchy: the Studios list ("Hide sub-studios") and
                // the sub-studio tabs of open studio pages reload.
                Self.postEntityUpdated("StudioParentChanged", key: "studioId", id: studioId)
            }
            completion(ok)
        }
    }

    /// Updates studio metadata shown on the detail screen (edit mode).
    func updateStudioDetails(
        studioId: String,
        name: String,
        url: String?,
        details: String?,
        rating100: Int?,
        completion: @escaping (Bool) -> Void
    ) {
        let mutation = GraphQLQueries.studioUpdateDetailsMutation
        var input: [String: Any] = [
            "id": studioId,
            "name": name
        ]
        input["url"] = url ?? NSNull()
        input["details"] = details ?? NSNull()
        input["rating100"] = rating100 ?? NSNull()

        let variables: [String: Any] = ["input": input]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(false)
            return
        }
        performGraphQLQuery(query: bodyString) { (response: StudioUpdateResponse?) in
            let ok = response?.data?.studioUpdate != nil
            if ok { Self.postEntityUpdated("StudioUpdated", key: "studioId", id: studioId) }
            completion(ok)
        }
    }

    /// Fields the group edit sheet needs beyond the list model (aliases, duration, director,
    /// URLs, studio, tags).
    func fetchGroupEditFields(groupId: String, completion: @escaping (GroupEditFields?) -> Void) {
        let query = """
            query GroupEditFields($id: ID!) {
                findGroup(id: $id) {
                    aliases duration director urls studio { id name } tags { id name }
                    containing_groups { group { id name } description }
                }
            }
            """
        let variables: [String: Any] = ["id": groupId]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(nil)
            return
        }
        performGraphQLQuery(query: bodyString) { (response: GroupEditFieldsResponse?) in
            completion(response?.data?.findGroup)
        }
    }

    /// Every group by name with its sub-group count, for the "Containing Groups" picker of the
    /// group edit sheet. The shared filter picker list leaves out groups without scenes, and
    /// folder-like parent groups often have none.
    func fetchAllGroupsByName(completion: @escaping ([GroupPickerRow]) -> Void) {
        let query = """
            query GroupsByName {
                findGroups(filter: { per_page: -1, sort: "name", direction: ASC }) { groups { id name sub_group_count } }
            }
            """
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion([])
            return
        }
        performGraphQLQuery(query: bodyString) { (response: GroupPickerRowsResponse?) in
            completion(response?.data?.findGroups.groups ?? [])
        }
    }

    /// Ids of every group below `groupId` (sub-groups at any depth). A group may not sit in
    /// itself or in one of its own descendants, so the containing-groups picker leaves them out.
    /// Nil when the request failed.
    func fetchGroupDescendantIds(groupId: String, completion: @escaping (Set<String>?) -> Void) {
        let query = """
            query GroupDescendants($group_filter: GroupFilterType) {
                findGroups(filter: { per_page: -1 }, group_filter: $group_filter) { groups { id name } }
            }
            """
        let variables: [String: Any] = [
            "group_filter": ["containing_groups": ["value": [groupId], "modifier": "INCLUDES", "depth": -1]]
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(nil)
            return
        }
        performGraphQLQuery(query: bodyString) { (response: GroupPickerRowsResponse?) in
            guard let groups = response?.data?.findGroups.groups else { return completion(nil) }
            completion(Set(groups.map(\.id)))
        }
    }

    /// Updates group metadata shown on the detail screen (edit mode). `extra` carries further
    /// `GroupUpdateInput` keys (aliases, duration, director, studio_id, tag_ids, urls,
    /// front_image, back_image); `NSNull()` clears a field.
    func updateGroupDetails(
        groupId: String,
        name: String,
        date: String?,
        synopsis: String?,
        rating100: Int?,
        extra: [String: Any] = [:],
        completion: @escaping (Bool) -> Void
    ) {
        let mutation = GraphQLQueries.groupUpdateDetailsMutation
        var input: [String: Any] = [
            "id": groupId,
            "name": name
        ]
        input["date"] = date ?? NSNull()
        input["synopsis"] = synopsis ?? NSNull()
        input["rating100"] = rating100 ?? NSNull()
        input.merge(extra) { _, new in new }

        let variables: [String: Any] = ["input": input]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(false)
            return
        }
        performGraphQLQuery(query: bodyString) { (response: GroupUpdateResponse?) in
            completion(response?.data?.groupUpdate != nil)
        }
    }

    /// Sends only `id` + `performer_ids`; every other image field stays untouched.
    func updateImagePerformers(imageId: String, performerIds: [String], completion: @escaping (Bool) -> Void) {
        let mutation = GraphQLQueries.imageUpdatePerformersMutation
        let variables: [String: Any] = ["input": ["id": imageId, "performer_ids": performerIds]]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(false); return
        }
        performGraphQLQuery(query: bodyString) { (response: ImageUpdateResponse?) in
            completion(response?.data?.imageUpdate != nil)
        }
    }

    func updateGalleryPerformers(galleryId: String, performerIds: [String], completion: @escaping (Bool) -> Void) {
        let mutation = GraphQLQueries.galleryUpdatePerformersMutation
        let variables: [String: Any] = ["input": ["id": galleryId, "performer_ids": performerIds]]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(false); return
        }
        performGraphQLQuery(query: bodyString) { (response: GalleryUpdateResponse?) in
            let ok = response?.data?.galleryUpdate != nil
            if ok { Self.postEntityUpdated("GalleryUpdated", key: "galleryId", id: galleryId) }
            completion(ok)
        }
    }

    func updateGalleryStudio(galleryId: String, studioId: String?, completion: @escaping (Bool) -> Void) {
        let mutation = GraphQLQueries.galleryUpdateStudioMutation
        let input: [String: Any] = ["id": galleryId, "studio_id": studioId ?? NSNull()]
        let variables: [String: Any] = ["input": input]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(false); return
        }
        performGraphQLQuery(query: bodyString) { (response: GalleryUpdateResponse?) in
            let ok = response?.data?.galleryUpdate != nil
            if ok { Self.postEntityUpdated("GalleryUpdated", key: "galleryId", id: galleryId) }
            completion(ok)
        }
    }

    func updateGalleryTags(galleryId: String, tagIds: [String], completion: @escaping (Bool) -> Void) {
        let variables: [String: Any] = ["input": ["id": galleryId, "tag_ids": tagIds]]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": GraphQLQueries.galleryUpdatePerformersMutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(false); return
        }
        performGraphQLQuery(query: bodyString) { (response: GalleryUpdateResponse?) in
            let ok = response?.data?.galleryUpdate != nil
            if ok { Self.postEntityUpdated("GalleryUpdated", key: "galleryId", id: galleryId) }
            completion(ok)
        }
    }

    /// Writes the scenes of a gallery (`scene_ids`). On success the gallery page and every open
    /// scene page whose link changed reload (`GallerySceneLinksChanged`: `galleryId`, `sceneIds`).
    func updateGalleryScenes(galleryId: String, sceneIds: [String], previousSceneIds: [String], completion: @escaping (Bool) -> Void) {
        let variables: [String: Any] = ["input": ["id": galleryId, "scene_ids": sceneIds]]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": GraphQLQueries.galleryUpdatePerformersMutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(false); return
        }
        let changed = Array(Set(sceneIds).symmetricDifference(previousSceneIds))
        performGraphQLQuery(query: bodyString) { (response: GalleryUpdateResponse?) in
            let ok = response?.data?.galleryUpdate != nil
            if ok {
                Self.postEntityUpdated("GalleryUpdated", key: "galleryId", id: galleryId)
                DispatchQueue.main.async {
                    NotificationCenter.default.post(
                        name: NSNotification.Name("GallerySceneLinksChanged"), object: nil,
                        userInfo: ["galleryId": galleryId, "sceneIds": changed])
                }
            }
            completion(ok)
        }
    }

    /// Updates gallery metadata shown on the opened-gallery screen (edit mode).
    func updateGalleryDetails(
        galleryId: String,
        title: String,
        date: String?,
        details: String?,
        completion: @escaping (Bool) -> Void
    ) {
        let mutation = GraphQLQueries.galleryUpdateDetailsMutation
        var input: [String: Any] = [
            "id": galleryId,
            "title": title
        ]
        input["date"] = date ?? NSNull()
        input["details"] = details ?? NSNull()

        let variables: [String: Any] = ["input": input]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(false)
            return
        }
        performGraphQLQuery(query: bodyString) { (response: GalleryUpdateResponse?) in
            let ok = response?.data?.galleryUpdate != nil
            if ok { Self.postEntityUpdated("GalleryUpdated", key: "galleryId", id: galleryId) }
            completion(ok)
        }
    }
}

// MARK: - Entity Deletion (Performer / Studio / Tag / Group / Gallery)

extension StashDBViewModel {

    /// Notification-Name → userInfo-Key für die „<Entity>Deleted“-Benachrichtigungen.
    /// Spiegelt `"SceneDeleted"` / `userInfo["sceneId"]`.
    static let entityDeletedNotificationKeys: [(String, String)] = [
        ("PerformerDeleted", "performerId"),
        ("StudioDeleted", "studioId"),
        ("TagDeleted", "tagId"),
        ("GroupDeleted", "groupId"),
        ("GalleryDeleted", "galleryId"),
        ("SceneMarkerDeleted", "markerId")
    ]

    private struct GallerySetCoverResponse: Decodable {
        struct Payload: Decodable { let setGalleryCover: Bool? }
        let data: Payload?
    }

    /// Makes `image` the cover of one of its galleries. On success every list showing the
    /// gallery takes the new cover (`GalleryCoverUpdated`) and Home rows reload it.
    func setGalleryCover(galleryId: String, image: StashImage, completion: @escaping (Bool) -> Void) {
        let variables: [String: Any] = ["input": ["gallery_id": galleryId, "cover_image_id": image.id]]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": GraphQLQueries.gallerySetCoverMutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(false)
            return
        }
        performGraphQLQuery(query: bodyString) { (response: GallerySetCoverResponse?) in
            let ok = response?.data?.setGalleryCover == true
            if ok {
                let cover = GalleryCover(id: image.id, paths: GalleryCoverPaths(
                    thumbnail: image.paths?.thumbnail, preview: image.paths?.preview, image: image.paths?.image))
                DispatchQueue.main.async {
                    NotificationCenter.default.post(
                        name: NSNotification.Name("GalleryCoverUpdated"), object: nil,
                        userInfo: ["galleryId": galleryId, "cover": cover])
                }
                Self.postEntityUpdated("GalleryUpdated", key: "galleryId", id: galleryId)
            }
            completion(ok)
        }
    }

    /// A gallery got a new cover: every gallery list of this view model shows it at once.
    func patchGalleryCoverInLists(galleryId: String, cover: GalleryCover) {
        func patch(_ list: inout [Gallery]) {
            guard let index = list.firstIndex(where: { $0.id == galleryId }), list[index].cover != cover else { return }
            list[index].cover = cover
        }
        patch(&galleries)
        patch(&performerGalleries)
        patch(&studioGalleries)
        patch(&tagGalleries)
        patch(&groupGalleries)
        for key in homeRowGalleries.keys {
            guard var row = homeRowGalleries[key] else { continue }
            patch(&row)
            if row != homeRowGalleries[key] { homeRowGalleries[key] = row }
        }
    }

    /// `<Entity>Updated` notifications: an edit (details, favorite, image) went through.
    /// Mirrors the `<Entity>Deleted` ones; posted by the mutation functions below.
    static let entityUpdatedNotificationKeys: [(String, String)] = [
        ("PerformerUpdated", "performerId"),
        ("StudioUpdated", "studioId"),
        ("GalleryUpdated", "galleryId")
    ]

    static func postEntityUpdated(_ name: String, key: String, id: String) {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: NSNotification.Name(name), object: nil, userInfo: [key: id])
        }
    }

    /// An item was edited: every Home row of this view model that shows it reloads in place
    /// (cards stay, like pull to refresh), a little later so a burst of edits is one request.
    func applyEntityUpdate(notificationName: String, id: String) {
        let kind: HomeRowContentKind
        let shows: (HomeRowKey) -> Bool
        switch notificationName {
        case "PerformerUpdated":
            kind = .performers
            shows = { [homeRowPerformers] in homeRowPerformers[$0]?.contains { $0.id == id } == true }
        case "StudioUpdated":
            kind = .studios
            shows = { [homeRowStudios] in homeRowStudios[$0]?.contains { $0.id == id } == true }
        case "GalleryUpdated":
            kind = .galleries
            shows = { [homeRowGalleries] in homeRowGalleries[$0]?.contains { $0.id == id } == true }
        default:
            return
        }
        let rows = TabManager.shared.homeRows.filter { $0.isEnabled && $0.contentKind == kind && shows($0.storeKey) }
        for row in rows where pendingHomeRowReloads.insert(row.storeKey).inserted {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                guard let self else { return }
                self.pendingHomeRowReloads.remove(row.storeKey)
                self.loadHomeRowIfNeeded(config: row, maxAge: 0)
            }
        }
    }

    /// Entfernt eine gelöschte Entity aus allen Listen dieses ViewModels.
    func applyEntityDeletion(notificationName: String, id: String) {
        switch notificationName {
        case "PerformerDeleted":
            performers.removeAll { $0.id == id }
            detailPerformers.removeAll { $0.id == id }
            totalPerformers = max(0, totalPerformers - 1)
            for rowType in homeRowPerformers.keys {
                homeRowPerformers[rowType]?.removeAll { $0.id == id }
            }
        case "StudioDeleted":
            studios.removeAll { $0.id == id }
            detailStudios.removeAll { $0.id == id }
            totalStudios = max(0, totalStudios - 1)
            for rowType in homeRowStudios.keys {
                homeRowStudios[rowType]?.removeAll { $0.id == id }
            }
        case "TagDeleted":
            tags.removeAll { $0.id == id }
            detailTags.removeAll { $0.id == id }
            totalTags = max(0, totalTags - 1)
        case "GroupDeleted":
            groups.removeAll { $0.id == id }
            detailGroups.removeAll { $0.id == id }
            totalGroups = max(0, totalGroups - 1)
        case "GalleryDeleted":
            galleries.removeAll { $0.id == id }
            totalGalleries = max(0, totalGalleries - 1)
            performerGalleries.removeAll { $0.id == id }
            studioGalleries.removeAll { $0.id == id }
            tagGalleries.removeAll { $0.id == id }
            groupGalleries.removeAll { $0.id == id }
            for rowType in homeRowGalleries.keys {
                homeRowGalleries[rowType]?.removeAll { $0.id == id }
            }
        case "SceneMarkerDeleted":
            if sceneMarkers.contains(where: { $0.id == id }) {
                sceneMarkers.removeAll { $0.id == id }
                totalSceneMarkers = max(0, totalSceneMarkers - 1)
            }
        default:
            break
        }
    }

    /// Führt eine `*Destroy`-Mutation aus und meldet Erfolg/Fehler zurück.
    /// Der Fehlertext ist bereits benutzerlesbar (für den Error-Toast).
    private func performEntityDestroy(
        mutation: String,
        variables: [String: Any],
        resultField: String,
        notificationName: String,
        userInfoKey: String,
        entityId: String,
        extraUserInfo: [String: Any] = [:],
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        Task { @MainActor in
            do {
                let data = try await GraphQLClient.shared.executeRaw(query: mutation, variables: variables)
                let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]

                if let errors = json?["errors"] as? [[String: Any]],
                   let message = errors.compactMap({ $0["message"] as? String }).first {
                    completion(.failure(GraphQLNetworkError.graphQLError(message: message)))
                    return
                }

                guard let payload = json?["data"] as? [String: Any],
                      let value = payload[resultField],
                      !(value is NSNull) else {
                    completion(.failure(GraphQLNetworkError.graphQLError(message: tr("error_delete"))))
                    return
                }

                if let ok = value as? Bool, ok == false {
                    completion(.failure(GraphQLNetworkError.graphQLError(message: tr("error_delete"))))
                    return
                }

                NotificationCenter.default.post(
                    name: NSNotification.Name(notificationName),
                    object: nil,
                    userInfo: extraUserInfo.merging([userInfoKey: entityId]) { _, new in new }
                )
                completion(.success(()))
            } catch {
                AppLog.error("Entity delete failed (\(resultField)): \(error.localizedDescription)")
                completion(.failure(error))
            }
        }
    }

    func deletePerformer(performerId: String, completion: @escaping (Result<Void, Error>) -> Void) {
        performEntityDestroy(
            mutation: GraphQLQueries.performerDestroyMutation,
            variables: ["id": performerId],
            resultField: "performerDestroy",
            notificationName: "PerformerDeleted",
            userInfoKey: "performerId",
            entityId: performerId,
            completion: completion
        )
    }

    func deleteStudio(studioId: String, completion: @escaping (Result<Void, Error>) -> Void) {
        performEntityDestroy(
            mutation: GraphQLQueries.studioDestroyMutation,
            variables: ["id": studioId],
            resultField: "studioDestroy",
            notificationName: "StudioDeleted",
            userInfoKey: "studioId",
            entityId: studioId,
            completion: completion
        )
    }

    func deleteTag(tagId: String, completion: @escaping (Result<Void, Error>) -> Void) {
        performEntityDestroy(
            mutation: GraphQLQueries.tagDestroyMutation,
            variables: ["id": tagId],
            resultField: "tagDestroy",
            notificationName: "TagDeleted",
            userInfoKey: "tagId",
            entityId: tagId,
            completion: completion
        )
    }

    func deleteGroup(groupId: String, completion: @escaping (Result<Void, Error>) -> Void) {
        performEntityDestroy(
            mutation: GraphQLQueries.groupDestroyMutation,
            variables: ["id": groupId],
            resultField: "groupDestroy",
            notificationName: "GroupDeleted",
            userInfoKey: "groupId",
            entityId: groupId,
            completion: completion
        )
    }

    /// Deletes one scene marker (the scene and its files stay). On success `SceneMarkerDeleted`
    /// (`markerId`, `sceneId`) goes out: marker lists and Feeds › Markers drop it (every view
    /// model, `applyEntityDeletion`), an open scene page drops it from its strip and time bar.
    func deleteSceneMarker(_ marker: SceneMarker, sceneId: String?, completion: @escaping (Result<Void, Error>) -> Void) {
        let sceneId = sceneId ?? marker.scene?.id
        performEntityDestroy(
            mutation: GraphQLQueries.sceneMarkerDestroyMutation,
            variables: ["id": marker.id],
            resultField: "sceneMarkerDestroy",
            notificationName: "SceneMarkerDeleted",
            userInfoKey: "markerId",
            entityId: marker.id,
            extraUserInfo: sceneId.map { ["sceneId": $0] } ?? [:],
            completion: { result in
                // Feeds › Scenes draws its time-bar dots from this cache, not from the scene.
                if case .success = result, let sceneId {
                    FeedsMarkerTimes.remove(marker.seconds, for: sceneId)
                }
                completion(result)
            }
        )
    }

    /// Löscht nur den Gallery-Datensatz: `delete_file` bleibt bewusst `false`,
    /// generierte Artefakte werden aufgeräumt.
    func deleteGallery(galleryId: String, completion: @escaping (Result<Void, Error>) -> Void) {
        performEntityDestroy(
            mutation: GraphQLQueries.galleryDestroyMutation,
            variables: [
                "ids": [galleryId],
                "deleteFile": false,
                "deleteGenerated": true
            ],
            resultField: "galleryDestroy",
            notificationName: "GalleryDeleted",
            userInfoKey: "galleryId",
            entityId: galleryId,
            completion: completion
        )
    }
}


// MARK: - Scene Deletion
extension StashDBViewModel {
    func deleteSceneWithFiles(scene: Scene, completion: @escaping (Bool) -> Void) {
        guard let config = ServerConfigManager.shared.loadConfig(),
              config.hasValidConfig else {
            completion(false)
            return
        }

        let fileIds = scene.files?.compactMap { $0.id } ?? []
        let sceneId = scene.id
        let sceneMutation = """
        mutation {
            sceneDestroy(input: { id: "\(sceneId)" })
        }
        """

        let sceneRequestBody: [String: Any] = ["query": sceneMutation]

        guard let url = URL(string: "\(config.baseURL)/graphql"),
              let sceneJsonData = try? JSONSerialization.data(withJSONObject: sceneRequestBody) else {
            completion(false)
            return
        }

        var request = stashRequest(to: url, config: config)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = sceneJsonData

        StashNetworking.session.dataTask(with: request) { [weak self] data, response, error in
            if let error = error {
                AppLog.error("Network error during scene deletion: \(error.localizedDescription)")
                DispatchQueue.main.async { completion(false) }
                return
            }

            guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200,
                  let data = data,
                  let jsonResponse = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any],
                  let dataDict = jsonResponse["data"] as? [String: Any],
                  dataDict["sceneDestroy"] != nil else {
                DispatchQueue.main.async { completion(false) }
                return
            }

            if !fileIds.isEmpty {
                Task { @MainActor [weak self] in
                    self?.deleteSceneFiles(fileIds: fileIds, config: config) { success in
                        DispatchQueue.main.async {
                            if success {
                                NotificationCenter.default.post(name: NSNotification.Name("SceneDeleted"), object: nil, userInfo: ["sceneId": sceneId])
                            }
                            completion(success)
                        }
                    }
                }
            } else {
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: NSNotification.Name("SceneDeleted"), object: nil, userInfo: ["sceneId": sceneId])
                    completion(true)
                }
            }
        }.resume()
    }

    private func deleteSceneFiles(fileIds: [String], config: ServerConfig, completion: @escaping (Bool) -> Void) {
        let filesMutation = GraphQLQueries.deleteFilesMutation

        let variables: [String: Any] = ["ids": fileIds]
        let requestBody: [String: Any] = ["query": filesMutation, "variables": variables]

        guard let url = URL(string: "\(config.baseURL)/graphql"),
              let jsonData = try? JSONSerialization.data(withJSONObject: requestBody) else {
            completion(false)
            return
        }

        var request = stashRequest(to: url, config: config)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = jsonData

        StashNetworking.session.dataTask(with: request) { data, response, error in
            if let error = error {
                AppLog.error("Network error during file deletion: \(error.localizedDescription)")
                DispatchQueue.main.async { completion(false) }
                return
            }

            DispatchQueue.main.async {
                completion((response as? HTTPURLResponse)?.statusCode == 200)
            }
        }.resume()
    }
}

// Generic mutation response for simple mutations
struct GenericMutationResponse: Codable {
    let data: [String: String]?
}

struct FindJobResponse: Codable {
    let data: FindJobData?
}

struct FindJobData: Codable {
    let findJob: StashJob?
}

struct StashJob: Codable {
    let id: String
    let status: String
    let description: String?
    let progress: Double?
    let error: String?
}

/// Eintrag der Server-Job-Queue (`jobQueue`): laufende, wartende und gerade
/// beendete Tasks, wie sie das Web-UI oben rechts anzeigt.
struct StashQueuedJob: Codable, Identifiable, Equatable {
    let id: String
    let status: String
    let subTasks: [String]?
    let description: String?
    let progress: Double?
    let startTime: String?
    let endTime: String?
    let addTime: String?
    let error: String?

    var isRunning: Bool { status == "RUNNING" }
    var isQueued: Bool { status == "READY" }
    /// Läuft oder wartet — kann noch abgebrochen werden.
    var isActive: Bool { isRunning || isQueued || status == "STOPPING" }
}

struct StashConfigurationResponse: Codable {
    let data: StashConfigurationData?
}
struct StashConfigurationData: Codable {
    let configuration: StashConfigurationResult?
}
struct StashConfigurationResult: Codable {
    let general: StashGeneralConfig?
    let defaults: StashDefaultsConfig?
}
struct StashGeneralConfig: Codable {
    let stashBoxes: [StashBoxConfig]?
}
struct StashBoxConfig: Codable {
    let endpoint: String
    let name: String?
}
struct StashDefaultsConfig: Codable {
    let identify: StashIdentifyDefaults?
}
struct StashIdentifyDefaults: Codable {
    let sources: [StashIdentifySource]?
    let options: StashIdentifyOptions?
}
struct StashIdentifySource: Codable {
    let source: StashIdentifySourceRef?
    let options: StashIdentifyOptions?
}
struct StashIdentifySourceRef: Codable {
    let stash_box_endpoint: String?
    let stash_box_index: Int?
}
struct StashIdentifyOptions: Codable {
    let fieldOptions: [StashIdentifyFieldOption]?
    let setCoverImage: Bool?
    let setOrganized: Bool?
    let includeMalePerformers: Bool?
    let performerGenders: [String]?
    let skipMultipleMatches: Bool?
    let skipMultipleMatchTag: String?
    let skipSingleNamePerformers: Bool?
    let skipSingleNamePerformerTag: String?
}
struct StashIdentifyFieldOption: Codable {
    let field: String
    let strategy: String
    let createMissing: Bool?
}



// MARK: - Response Models
struct ImageDestroyResponse: Codable {
    let data: ImageDestroyData?
}

struct ImageDestroyData: Codable {
    let imageDestroy: Bool
}

struct SceneMarkerCreateResponse: Codable {
    let data: SceneMarkerCreateData?
}
struct SceneMarkerCreateData: Codable {
    let sceneMarkerCreate: SceneMarker?
}

struct SceneUpdateResponse: Codable {
    let data: SceneUpdateData?
}
struct SceneUpdateData: Codable {
    let sceneUpdate: UpdatedItem?
}

struct ImageUpdateResponse: Codable {
    let data: ImageUpdateData?
}
struct ImageUpdateData: Codable {
    let imageUpdate: ImageRatingUpdateItem?
}

struct PerformerCreateResponse: Codable {
    let data: PerformerCreateData?
}
struct PerformerCreateData: Codable {
    let performerCreate: Performer?
}

struct StudioCreateResponse: Codable {
    let data: StudioCreateData?
}
struct StudioCreateData: Codable {
    let studioCreate: Studio?
}

struct TagCreateResponse: Codable {
    let data: TagCreateData?
}
struct TagCreateData: Codable {
    let tagCreate: Tag?
}
struct GroupCreateResponse: Codable {
    let data: GroupCreateData?
}
struct GroupCreateData: Codable {
    let groupCreate: StashGroup?
}
struct ImageRatingUpdateItem: Codable {
    let id: String
    let rating100: Int?
    let o_counter: Int?
}

struct PerformerUpdateResponse: Codable {
    let data: PerformerUpdateData?
}
struct PerformerUpdateData: Codable {
    let performerUpdate: UpdatedItem?
}

struct StudioUpdateResponse: Codable {
    let data: StudioUpdateData?
}
struct StudioUpdateData: Codable {
    let studioUpdate: UpdatedItem?
}

struct GroupUpdateResponse: Codable {
    let data: GroupUpdateData?
}
struct GroupUpdateData: Codable {
    let groupUpdate: UpdatedItem?
}

struct GalleryUpdateResponse: Codable {
    let data: GalleryUpdateData?
}
struct GalleryUpdateData: Codable {
    let galleryUpdate: UpdatedItem?
}

struct VersionResponse: Codable {
    let data: VersionData?
}

struct VersionData: Codable {
    let version: VersionInfo
}

struct VersionInfo: Codable {
    let version: String
}

struct StashStatisticsResponse: Codable {
    let data: StatisticsData?
}

struct StatisticsData: Codable {
    let stats: Statistics
}

struct Statistics: Codable {
    let sceneCount: Int
    let scenesSize: Double
    let scenesDuration: Double
    let imageCount: Int
    let imagesSize: Double
    let galleryCount: Int
    let performerCount: Int
    let studioCount: Int
    let groupCount: Int
    let movieCount: Int
    let tagCount: Int
    let totalOCount: Int
    let totalPlayDuration: Double
    let totalPlayCount: Int
    let scenesPlayed: Int
    let sceneMarkerCount: Int?
    
    enum CodingKeys: String, CodingKey {
        case sceneCount = "scene_count"
        case scenesSize = "scenes_size"
        case scenesDuration = "scenes_duration"
        case imageCount = "image_count"
        case imagesSize = "images_size"
        case galleryCount = "gallery_count"
        case performerCount = "performer_count"
        case studioCount = "studio_count"
        case groupCount = "group_count"
        case movieCount = "movie_count"
        case tagCount = "tag_count"
        case totalOCount = "total_o_count"
        case totalPlayDuration = "total_play_duration"
        case totalPlayCount = "total_play_count"
        case scenesPlayed = "scenes_played"
        case sceneMarkerCount = "scene_marker_count"
    }
}

// MARK: - Scenes Models (Simple version for better compatibility)
struct SimpleScenesResponse: Codable {
    let data: SimpleScenesData?
}

struct SimpleScenesData: Codable {
    let scenes: [Scene]
}

// Alternative response structure for older StashDB versions
/// One scene from the studio-code search, with its `code` (not part of `Scene`).
struct SceneCodeSearchHit: Decodable {
    let scene: Scene
    let code: String?

    private enum CodingKeys: String, CodingKey { case code }

    init(from decoder: Decoder) throws {
        scene = try Scene(from: decoder)
        code = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(String.self, forKey: .code)
    }
}

struct SceneCodeSearchResponse: Decodable {
    struct DataBox: Decodable { let findScenes: Result? }
    struct Result: Decodable { let scenes: [SceneCodeSearchHit] }
    let data: DataBox?
}

struct AltScenesResponse: Codable {
    let data: AltScenesData?
}

struct AltScenesData: Codable {
    let findScenes: AltFindScenesResult?
}

struct AltFindScenesResult: Codable {
    let count: Int
    let scenes: [Scene]
}

struct ScenesResponse: Codable {
    let data: ScenesData?
}

struct ScenesData: Codable {
    let findScenes: FindScenesResult
}

struct FindScenesResult: Codable {
    let count: Int
    let scenes: [Scene]
}

struct MarkersResponse: Codable {
    let data: MarkersData?
}

struct MarkersData: Codable {
    let findSceneMarkers: FindMarkersResult
}

struct FindMarkersResult: Codable {
    let count: Int
    let scene_markers: [SceneMarker]?
}

struct SingleSceneResponse: Codable {
    let data: SingleSceneData?
}

struct SingleSceneData: Codable {
    let findScene: Scene?
}

struct StashID: Codable, Equatable {
    let endpoint: String?
    let stashId: String?

    enum CodingKeys: String, CodingKey {
        case endpoint
        case stashId = "stash_id"
    }
}

/// NSNotification `userInfo` drops nested Swift structs. Keep Scene on the heap.
final class SceneUpdatedPayload {
    let scene: Scene
    init(_ scene: Scene) {
        self.scene = scene
    }
}

struct Scene: Codable, Identifiable, Equatable {
    let id: String
    let title: String?
    /// Stash's "Studio Code" (e.g. `OMG-013`), shown only with `TabManager.sceneShowStudioCode`.
    let code: String?
    let details: String?
    /// Free-text field in Stash — there is no director entity, so it is matched by name.
    let director: String?
    let date: String?
    let duration: Double?
    let studio: SceneStudio?
    let performers: [ScenePerformer]
    let files: [SceneFile]?
    let tags: [Tag]?
    let galleries: [Gallery]?
    let groups: [SceneGroupEntry]?
    let organized: Bool?
    let resumeTime: Double?
    let playCount: Int?
    let playDuration: Double?
    let lastPlayedAt: String?
    let oCounter: Int?
    let rating100: Int?
    let createdAt: String?
    let updatedAt: String?
    let paths: ScenePaths?
    let sceneMarkers: [SceneMarker]?
    let interactive: Bool?
    let stashIds: [StashID]?
    let captions: [VideoCaption]?
    let customFields: [String: StashJSONValue]?
    /// Earliest marker time from `findScenesFeed`'s `feed_marker_seconds` alias (Feeds ›
    /// Scenes start position). Deliberately not `scene_markers`: those would be partial
    /// markers that detail views take for the real list. Decode-only — never encoded, and
    /// copy-constructors drop it (Feeds caches the start per row).
    var earliestMarkerSeconds: Double? = nil

    /// Title, falling back to the file name. Stash leaves `title` empty for anything that was
    /// never tagged, and the file name is then the only label a user recognises.
    /// `nil` only when neither exists, so call sites keep their own placeholder.
    var displayTitle: String? {
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        if let name = Self.fileName(from: files?.first?.path) { return name }
        return Self.fileName(from: paths?.stream)
    }

    /// Last path component without query string — works for local paths and stream URLs alike.
    private static func fileName(from path: String?) -> String? {
        guard let path = path?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty else {
            return nil
        }
        let clean = path.components(separatedBy: "?").first ?? path
        let name = URL(fileURLWithPath: clean).lastPathComponent
        return name.isEmpty ? nil : name
    }

    /// True when the scene already has at least one Stash-Box ID.
    var hasStashID: Bool {
        guard let stashIds else { return false }
        return stashIds.contains { id in
            !(id.stashId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
    }

    var hasCaptions: Bool {
        !(captions ?? []).isEmpty
    }

    /// Stash returns `""` rather than `null` for an unset director.
    var normalizedDirector: String? {
        guard let trimmed = director?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }

    /// Spoken language from Stash custom field `language`, accepting codes as well as names
    /// ("de", "de-DE", "yue-CN", "German", "Cantonese"). `nil` when unresolvable.
    var spokenLanguageCode: String? {
        SubtitleTargetLanguage.normalizedSceneLanguageTag(from: customFields?["language"]?.stringValue)
    }

    /// Source for the speech reader: always the original file the engine plays.
    var transcriptionStreamURL: URL? {
        if let path = paths?.stream, let url = URL(string: path) {
            return signedURL(url)
        }
        return aetherVideoURL
    }
    
    
    enum CodingKeys: String, CodingKey {
        case id, title, code, details, director, date, duration, studio, performers, files, tags, galleries, groups, organized, rating100, paths, interactive, captions
        case resumeTime = "resume_time"
        case playCount = "play_count"
        case playDuration = "play_duration"
        case lastPlayedAt = "last_played_at"
        case oCounter = "o_counter"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case sceneMarkers = "scene_markers"
        case stashIds = "stash_ids"
        case customFields = "custom_fields"
    }

    // Explicit initializer for copy-constructors
    init(id: String, title: String?, details: String?, director: String? = nil, date: String?, duration: Double?, studio: SceneStudio?, performers: [ScenePerformer], files: [SceneFile]?, tags: [Tag]?, galleries: [Gallery]?, groups: [SceneGroupEntry]? = nil, organized: Bool?, resumeTime: Double?, playCount: Int?, oCounter: Int?, rating100: Int?, createdAt: String?, updatedAt: String?, paths: ScenePaths?, sceneMarkers: [SceneMarker]?, interactive: Bool?, stashIds: [StashID]? = nil, captions: [VideoCaption]? = nil, customFields: [String: StashJSONValue]? = nil, playDuration: Double? = nil, lastPlayedAt: String? = nil, code: String? = nil) {
        self.id = id
        self.title = title
        self.code = code
        self.details = details
        self.director = director
        self.date = date
        self.duration = duration
        self.studio = studio
        self.performers = performers
        self.files = files
        self.tags = tags
        self.galleries = galleries
        self.groups = groups
        self.organized = organized
        self.resumeTime = resumeTime
        self.playCount = playCount
        self.playDuration = playDuration
        self.lastPlayedAt = lastPlayedAt
        self.oCounter = oCounter
        self.rating100 = rating100
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.paths = paths
        self.sceneMarkers = sceneMarkers
        self.interactive = interactive
        self.stashIds = stashIds
        self.captions = captions
        self.customFields = customFields
    }

    // Decodable init
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        code = try container.decodeIfPresent(String.self, forKey: .code)
        details = try container.decodeIfPresent(String.self, forKey: .details)
        director = try container.decodeIfPresent(String.self, forKey: .director)
        date = try container.decodeIfPresent(String.self, forKey: .date)
        duration = try container.decodeIfPresent(Double.self, forKey: .duration)
        studio = try container.decodeIfPresent(SceneStudio.self, forKey: .studio)
        performers = try container.decode([ScenePerformer].self, forKey: .performers)
        files = try container.decodeIfPresent([SceneFile].self, forKey: .files)
        tags = try container.decodeIfPresent([Tag].self, forKey: .tags)
        galleries = try container.decodeIfPresent([Gallery].self, forKey: .galleries)
        groups = try container.decodeIfPresent([SceneGroupEntry].self, forKey: .groups)
        organized = try container.decodeIfPresent(Bool.self, forKey: .organized)
        resumeTime = try container.decodeIfPresent(Double.self, forKey: .resumeTime)
        playCount = try container.decodeIfPresent(Int.self, forKey: .playCount)
        playDuration = try container.decodeIfPresent(Double.self, forKey: .playDuration)
        lastPlayedAt = try container.decodeIfPresent(String.self, forKey: .lastPlayedAt)
        oCounter = try container.decodeIfPresent(Int.self, forKey: .oCounter)
        rating100 = try container.decodeIfPresent(Int.self, forKey: .rating100)
        createdAt = try container.decodeIfPresent(String.self, forKey: .createdAt)
        updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt)
        paths = try container.decodeIfPresent(ScenePaths.self, forKey: .paths)
        sceneMarkers = try container.decodeIfPresent([SceneMarker].self, forKey: .sceneMarkers)
        interactive = try container.decodeIfPresent(Bool.self, forKey: .interactive)
        stashIds = try container.decodeIfPresent([StashID].self, forKey: .stashIds)
        captions = try container.decodeIfPresent([VideoCaption].self, forKey: .captions)
        customFields = try container.decodeIfPresent([String: StashJSONValue].self, forKey: .customFields)

        // `feed_marker_seconds: scene_markers { seconds }` — tolerant, it is only a start hint.
        if let extra = try? decoder.container(keyedBy: FeedCodingKeys.self),
           let entries = try? extra.decodeIfPresent([FeedMarkerSeconds].self, forKey: .feedMarkerSeconds) {
            let seconds = entries.map(\.seconds).filter { $0.isFinite && $0 >= 0 }
            earliestMarkerSeconds = seconds.min()
            FeedsMarkerTimes.set(seconds, for: id)
        }
    }

    private enum FeedCodingKeys: String, CodingKey {
        case feedMarkerSeconds = "feed_marker_seconds"
    }

    private struct FeedMarkerSeconds: Decodable {
        let seconds: Double
    }

    
    // Compat for older views
    struct SceneTag: Codable, Identifiable {
        let id: String
        let name: String
    }
    
    // Computed property to determine if the scene is portrait
    var isPortrait: Bool {
        guard let firstFile = files?.first else { return false }
        if let width = firstFile.width, let height = firstFile.height {
            return height > width
        }
        return false
    }

    // Computed property to determine if scene is truly interactive (has funscript)
    var hasInteractive: Bool {
        return paths?.funscript != nil
    }

    // Total duration from files if not at top level
    var sceneDuration: Double? {
        if let d = duration, d > 0 { return d }
        // Fallback to max duration of files
        let fileDuration = files?.compactMap { $0.duration }.max() ?? 0
        return fileDuration > 0 ? fileDuration : nil
    }
    
    // Computed property for thumbnail URL
    var thumbnailURL: URL? {
        // 0. Check local first — but only for downloaded scenes. A `fileExists`
        //    per card per body evaluation is a disk stat on the main thread while
        //    scrolling; the download index answers the same question from memory.
        #if !os(tvOS)
        if let localURL = DownloadManager.downloadedSceneIDs.thumbnailURL(sceneID: id) {
            return localURL
        }
        #endif

        // Helper to sign the URL with apikey
        func signed(_ url: URL?) -> URL? {
            guard let url = url else { return nil }
            guard let config = ServerConfigManager.shared.activeConfig, let key = config.secureApiKey, !key.isEmpty else { return url }
            if url.query?.lowercased().contains("apikey=") == true { return url }
            var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            var items = comps?.queryItems ?? []
            items.append(URLQueryItem(name: "apikey", value: key.trimmingCharacters(in: .whitespacesAndNewlines)))
            comps?.queryItems = items
            return comps?.url ?? url
        }

        // Use path from API if available
        if let screenshotPath = paths?.screenshot {
            var path = screenshotPath
            let separator = path.contains("?") ? "&" : "?"
            path = "\(path)\(separator)width=640"
            
            // Add timestamp for cache busting
            if let updated = updatedAt {
                path = "\(path)&t=\(updated.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? updated)"
            }

            if let url = URL(string: path) {
                 return signed(url)
            }
        }
        
        // Fallback to manual construction
        guard let config = ServerConfigManager.shared.loadConfig() else { return nil }
        var manualPath = "\(config.baseURL)/scene/\(id)/screenshot?width=640"
        if let updated = updatedAt {
            manualPath = "\(manualPath)&t=\(updated.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? updated)"
        }
        return signed(URL(string: manualPath))
    }

    var heatmapURL: URL? {
        guard let path = paths?.interactive_heatmap, let url = URL(string: path) else { return nil }
        guard let config = ServerConfigManager.shared.activeConfig, let key = config.secureApiKey, !key.isEmpty else { return url }
        var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        var items = comps?.queryItems ?? []
        items.append(URLQueryItem(name: "apikey", value: key.trimmingCharacters(in: .whitespacesAndNewlines)))
        comps?.queryItems = items
        return comps?.url ?? url
    }

    var hasFunscript: Bool {
        guard let f = paths?.funscript else { return false }
        return !f.isEmpty && f != "null"
    }

    var funscriptURL: URL? {
        guard let path = paths?.funscript, let url = URL(string: path) else { return nil }
        return signedURL(url) // Stash 0.32+ already puts its key in this path.
    }

    /// Download source: always the signed original file (`paths.stream`).
    /// No MP4-transcode preference and no "incompatible format" bail-out — the local player
    /// plays whatever the server stores, so the download keeps the original container.
    var downloadURL: URL? {
        if let streamPath = paths?.stream, let url = URL(string: streamPath) {
            return signedURL(url)
        }
        if let config = ServerConfigManager.shared.loadConfig(),
           let url = URL(string: "\(config.baseURL)/scene/\(id)/stream") {
            return signedURL(url)
        }
        AppLog.error("⚠️ Download: no stream path for scene \(id)")
        return nil
    }

    /// File extension for a local copy of the original: the file's own format when Stash
    /// reports one, else the extension of `paths.stream`, else `mp4`.
    var downloadFileExtension: String {
        if let fmt = files?.first?.format?.lowercased() {
            let sanitized = String(fmt.filter { $0.isLetter || $0.isNumber }.prefix(5))
            if !sanitized.isEmpty { return sanitized }
        }
        if let streamPath = paths?.stream {
            let clean = streamPath.components(separatedBy: "?").first ?? streamPath
            let ext = (clean as NSString).pathExtension.lowercased()
            let sanitized = String(ext.filter { $0.isLetter || $0.isNumber }.prefix(5))
            if !sanitized.isEmpty { return sanitized }
        }
        return "mp4"
    }


    // Computed property for preview URL (video preview)
    var previewURL: URL? {
        // Helper to sign the URL with apikey
        func signed(_ url: URL?) -> URL? {
            guard let url = url else { return nil }
            guard let config = ServerConfigManager.shared.activeConfig, let key = config.secureApiKey, !key.isEmpty else { return url }
            if url.query?.lowercased().contains("apikey=") == true { return url }
            var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            var items = comps?.queryItems ?? []
            items.append(URLQueryItem(name: "apikey", value: key.trimmingCharacters(in: .whitespacesAndNewlines)))
            comps?.queryItems = items
            return comps?.url ?? url
        }

        // Use path from API if available
        if let previewPath = paths?.preview, let url = URL(string: previewPath) {
             return signed(url)
        }
        
        // Fallback to manual construction
        guard let config = ServerConfigManager.shared.loadConfig() else { return nil }
        return signed(URL(string: "\(config.baseURL)/scene/\(id)/preview"))
    }
    
    /// Creates a copy with updated resume time
    func withResumeTime(_ newResumeTime: Double) -> Scene {
        return Scene(
            id: id, title: title, details: details, director: director, date: date, duration: duration,
            studio: studio, performers: performers, files: files, tags: tags,
            galleries: galleries, groups: groups, organized: organized,
            resumeTime: newResumeTime, playCount: playCount, oCounter: oCounter,
            rating100: rating100, createdAt: createdAt, updatedAt: updatedAt,
            paths: paths, sceneMarkers: sceneMarkers, interactive: interactive, stashIds: stashIds, captions: captions, customFields: customFields,
            playDuration: playDuration, lastPlayedAt: lastPlayedAt, code: code
        )
    }

    /// Creates a copy with a new marker list
    func withSceneMarkers(_ newMarkers: [SceneMarker]?) -> Scene {
        return Scene(
            id: id, title: title, details: details, director: director, date: date, duration: duration,
            studio: studio, performers: performers, files: files, tags: tags,
            galleries: galleries, groups: groups, organized: organized,
            resumeTime: resumeTime, playCount: playCount, oCounter: oCounter,
            rating100: rating100, createdAt: createdAt, updatedAt: updatedAt,
            paths: paths, sceneMarkers: newMarkers, interactive: interactive, stashIds: stashIds, captions: captions, customFields: customFields,
            playDuration: playDuration, lastPlayedAt: lastPlayedAt, code: code
        )
    }

    /// Creates a copy with a new performer list
    func withPerformers(_ newPerformers: [ScenePerformer]) -> Scene {
        return Scene(
            id: id, title: title, details: details, director: director, date: date, duration: duration,
            studio: studio, performers: newPerformers, files: files, tags: tags,
            galleries: galleries, groups: groups, organized: organized,
            resumeTime: resumeTime, playCount: playCount, oCounter: oCounter,
            rating100: rating100, createdAt: createdAt, updatedAt: updatedAt,
            paths: paths, sceneMarkers: sceneMarkers, interactive: interactive, stashIds: stashIds, captions: captions, customFields: customFields,
            playDuration: playDuration, lastPlayedAt: lastPlayedAt, code: code
        )
    }

    /// Creates a copy with a new tag list
    func withTags(_ newTags: [Tag]) -> Scene {
        return Scene(
            id: id, title: title, details: details, director: director, date: date, duration: duration,
            studio: studio, performers: performers, files: files, tags: newTags,
            galleries: galleries, groups: groups, organized: organized,
            resumeTime: resumeTime, playCount: playCount, oCounter: oCounter,
            rating100: rating100, createdAt: createdAt, updatedAt: updatedAt,
            paths: paths, sceneMarkers: sceneMarkers, interactive: interactive, stashIds: stashIds, captions: captions, customFields: customFields,
            playDuration: playDuration, lastPlayedAt: lastPlayedAt, code: code
        )
    }

    /// Creates a copy with updated rating
    func withRating(_ newRating: Int?) -> Scene {
        return Scene(
            id: id, title: title, details: details, director: director, date: date, duration: duration,
            studio: studio, performers: performers, files: files, tags: tags,
            galleries: galleries, groups: groups, organized: organized,
            resumeTime: resumeTime, playCount: playCount, oCounter: oCounter,
            rating100: newRating, createdAt: createdAt, updatedAt: updatedAt,
            paths: paths, sceneMarkers: sceneMarkers, interactive: interactive, stashIds: stashIds, captions: captions, customFields: customFields,
            playDuration: playDuration, lastPlayedAt: lastPlayedAt, code: code
        )
    }

    /// Creates a copy with updated play count
    func withPlayCount(_ newPlayCount: Int?) -> Scene {
        return Scene(
            id: id, title: title, details: details, director: director, date: date, duration: duration,
            studio: studio, performers: performers, files: files, tags: tags,
            galleries: galleries, groups: groups, organized: organized,
            resumeTime: resumeTime, playCount: newPlayCount, oCounter: oCounter,
            rating100: rating100, createdAt: createdAt, updatedAt: updatedAt,
            paths: paths, sceneMarkers: sceneMarkers, interactive: interactive, stashIds: stashIds, captions: captions, customFields: customFields,
            playDuration: playDuration, lastPlayedAt: lastPlayedAt, code: code
        )
    }

    /// Creates a copy with updated o count
    func withOCounter(_ newOCounter: Int?) -> Scene {
        return Scene(
            id: id, title: title, details: details, director: director, date: date, duration: duration,
            studio: studio, performers: performers, files: files, tags: tags,
            galleries: galleries, groups: groups, organized: organized,
            resumeTime: resumeTime, playCount: playCount, oCounter: newOCounter,
            rating100: rating100, createdAt: createdAt, updatedAt: updatedAt,
            paths: paths, sceneMarkers: sceneMarkers, interactive: interactive, stashIds: stashIds, captions: captions, customFields: customFields,
            playDuration: playDuration, lastPlayedAt: lastPlayedAt, code: code
        )
    }

    /// Copies list-visible metadata from a Scene Detail edit onto this list stub.
    /// Card badges (studio, release date, duration, performer count) prefer the
    /// incoming scene when present and never get wiped by empty notification payloads.
    func mergingListMetadata(from other: Scene) -> Scene {
        let mergedFiles: [SceneFile]? = {
            if let incoming = other.files, incoming.contains(where: { ($0.duration ?? 0) > 0 }) {
                return incoming
            }
            if let existing = files, existing.contains(where: { ($0.duration ?? 0) > 0 }) {
                return existing
            }
            return other.files ?? files
        }()
        let mergedDuration = other.duration
            ?? duration
            ?? mergedFiles?.compactMap(\.duration).max()
        let mergedDate: String? = {
            if let incoming = other.date, !incoming.isEmpty { return incoming }
            return date
        }()
        let mergedStudio = other.studio ?? studio
        let mergedPerformers = other.performers.isEmpty ? performers : other.performers

        return Scene(
            id: id,
            title: other.title ?? title,
            details: other.details ?? details,
            director: other.director ?? director,
            date: mergedDate,
            duration: mergedDuration,
            studio: mergedStudio,
            performers: mergedPerformers,
            files: mergedFiles,
            tags: other.tags ?? tags,
            galleries: other.galleries ?? galleries,
            groups: other.groups ?? groups,
            organized: other.organized ?? organized,
            resumeTime: resumeTime,
            playCount: playCount,
            oCounter: oCounter,
            rating100: other.rating100 ?? rating100,
            createdAt: createdAt,
            updatedAt: Self.newerUpdatedAt(other.updatedAt, updatedAt),
            paths: paths,
            sceneMarkers: sceneMarkers,
            interactive: interactive,
            stashIds: other.stashIds ?? stashIds,
            captions: captions,
            customFields: customFields,
            playDuration: playDuration,
            lastPlayedAt: lastPlayedAt,
            code: other.code ?? code
        )
    }

    /// Broadcasts title / details / studio / date / files / performers / tags / rating
    /// so catalog lists merge the edit when popping Scene Detail.
    func postListMetadataUpdated() {
        NotificationCenter.default.post(
            name: NSNotification.Name("SceneUpdated"),
            object: nil,
            userInfo: ["payload": SceneUpdatedPayload(self)]
        )
    }

    static func fromListMetadataNotification(_ notification: Notification) -> Scene? {
        if let payload = notification.userInfo?["payload"] as? SceneUpdatedPayload {
            return payload.scene
        }
        return notification.userInfo?["scene"] as? Scene
    }

    /// Cover cache-bust timestamps must never go backwards during a metadata merge.
    static func newerUpdatedAt(_ a: String?, _ b: String?) -> String? {
        switch (a, b) {
        case let (a?, b?):
            if let da = parseUpdatedAt(a), let db = parseUpdatedAt(b) {
                return da >= db ? a : b
            }
            return a > b ? a : b
        case let (a?, nil):
            return a
        case let (nil, b?):
            return b
        default:
            return nil
        }
    }

    private static func parseUpdatedAt(_ raw: String) -> Date? {
        if let millis = Int64(raw), (12...14).contains(raw.count) {
            return Date(timeIntervalSince1970: TimeInterval(millis) / 1000)
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: raw) { return date }
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: raw) { return date }
        return nil
    }

    /// Creates a copy with updated `updatedAt` (cache-busts screenshot / cover URLs).
    func withUpdatedAt(_ newUpdatedAt: String?) -> Scene {
        return Scene(
            id: id, title: title, details: details, director: director, date: date, duration: duration,
            studio: studio, performers: performers, files: files, tags: tags,
            galleries: galleries, groups: groups, organized: organized,
            resumeTime: resumeTime, playCount: playCount, oCounter: oCounter,
            rating100: rating100, createdAt: createdAt, updatedAt: newUpdatedAt,
            paths: paths, sceneMarkers: sceneMarkers, interactive: interactive, stashIds: stashIds, captions: captions, customFields: customFields,
            playDuration: playDuration, lastPlayedAt: lastPlayedAt, code: code
        )
    }

    /// Creates a copy with updated custom fields (e.g. spoken `language`).
    func withCustomFields(_ newFields: [String: StashJSONValue]?) -> Scene {
        return Scene(
            id: id, title: title, details: details, director: director, date: date, duration: duration,
            studio: studio, performers: performers, files: files, tags: tags,
            galleries: galleries, groups: groups, organized: organized,
            resumeTime: resumeTime, playCount: playCount, oCounter: oCounter,
            rating100: rating100, createdAt: createdAt, updatedAt: updatedAt,
            paths: paths, sceneMarkers: sceneMarkers, interactive: interactive, stashIds: stashIds, captions: captions, customFields: newFields,
            playDuration: playDuration, lastPlayedAt: lastPlayedAt, code: code
        )
    }

    /// Studio code, trimmed; `nil` when empty.
    var studioCode: String? {
        guard let trimmed = code?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    /// Creates a copy with a new studio code (`""` clears it).
    func withCode(_ newCode: String?) -> Scene {
        Scene(
            id: id, title: title, details: details, director: director, date: date, duration: duration,
            studio: studio, performers: performers, files: files, tags: tags,
            galleries: galleries, groups: groups, organized: organized,
            resumeTime: resumeTime, playCount: playCount, oCounter: oCounter,
            rating100: rating100, createdAt: createdAt, updatedAt: updatedAt,
            paths: paths, sceneMarkers: sceneMarkers, interactive: interactive, stashIds: stashIds, captions: captions, customFields: customFields,
            playDuration: playDuration, lastPlayedAt: lastPlayedAt, code: newCode
        )
    }

    func withSpokenLanguage(_ code: String?) -> Scene {
        var fields = customFields ?? [:]
        if let code, !code.isEmpty {
            fields["language"] = .string(code)
        } else {
            fields.removeValue(forKey: "language")
        }
        return withCustomFields(fields.isEmpty ? nil : fields)
    }
    
}

struct VideoCaption: Codable, Equatable, Hashable, Identifiable {
    let languageCode: String
    let captionType: String

    var id: String { "\(languageCode).\(captionType)" }

    enum CodingKeys: String, CodingKey {
        case languageCode = "language_code"
        case captionType = "caption_type"
    }
}

struct ScenePaths: Codable, Equatable {
    let screenshot: String?
    let preview: String?
    let stream: String?
    let webp: String?
    let vtt: String?
    let sprite: String?
    let funscript: String?
    let interactive_heatmap: String?
    let caption: String?
}

struct MarkerScene: Codable, Identifiable, Equatable {
    let id: String
    let title: String?
    let date: String?
    let files: [SceneFile]?
    let performers: [ScenePerformer]?
    let rating100: Int?
    let playCount: Int?
    let oCounter: Int?
    let interactive: Bool?
    let paths: ScenePaths?

    enum CodingKeys: String, CodingKey {
        case id, title, date, files, performers, rating100, interactive, paths
        case playCount = "play_count"
        case oCounter = "o_counter"
    }

    func withRating(_ rating: Int?) -> MarkerScene {
        MarkerScene(id: id, title: title, date: date, files: files, performers: performers, rating100: rating, playCount: playCount, oCounter: oCounter, interactive: interactive, paths: paths)
    }
    func withOCounter(_ count: Int?) -> MarkerScene {
        MarkerScene(id: id, title: title, date: date, files: files, performers: performers, rating100: rating100, playCount: playCount, oCounter: count, interactive: interactive, paths: paths)
    }
    func withPlayCount(_ count: Int?) -> MarkerScene {
        MarkerScene(id: id, title: title, date: date, files: files, performers: performers, rating100: rating100, playCount: count, oCounter: oCounter, interactive: interactive, paths: paths)
    }
    func withPerformers(_ newPerformers: [ScenePerformer]?) -> MarkerScene {
        MarkerScene(id: id, title: title, date: date, files: files, performers: newPerformers, rating100: rating100, playCount: playCount, oCounter: oCounter, interactive: interactive, paths: paths)
    }

    func toScene() -> Scene {
        Scene(
            id: id,
            title: title,
            details: nil,
            date: date,
            duration: files?.first?.duration,
            studio: nil,
            performers: performers ?? [],
            files: files,
            tags: nil,
            galleries: nil,
            organized: nil,
            resumeTime: nil,
            playCount: playCount,
            oCounter: oCounter,
            rating100: rating100,
            createdAt: nil,
            updatedAt: nil,
            paths: paths,
            sceneMarkers: nil,
            interactive: interactive
        )
    }

    // Computed property to determine if scene is truly interactive (has funscript)
    var hasInteractive: Bool {
        return paths?.funscript != nil
    }

    var thumbnailURL: URL? {
        // 0. Check local first — but only for downloaded scenes. A `fileExists`
        //    per card per body evaluation is a disk stat on the main thread while
        //    scrolling; the download index answers the same question from memory.
        #if !os(tvOS)
        if let localURL = DownloadManager.downloadedSceneIDs.thumbnailURL(sceneID: id) {
            return localURL
        }
        #endif
        
        guard let config = ServerConfigManager.shared.loadConfig() else { return nil }
        return signedURL(URL(string: imageURLWithWidth("\(config.baseURL)/scene/\(id)/screenshot", 640)))
    }
}

/// Width hint for card images. Stash ignores it for most images, but `ImageLoader` shrinks
/// what it downloads to twice this width before caching (`ImageCache.downsampledForCache`),
/// so a 4K original is never kept or decoded at full size. Full-screen viewers use URLs
/// without it and keep the original.
nonisolated func imageURLWithWidth(_ urlString: String, _ width: Int) -> String {
    if urlString.range(of: "[?&]width=", options: .regularExpression) != nil { return urlString }
    let separator = urlString.contains("?") ? "&" : "?"
    return "\(urlString)\(separator)width=\(width)"
}

/// Performer portraits double as the performer page's header, so they keep more pixels.
let performerImageWidth = 1000

struct SceneMarker: Codable, Identifiable, Equatable {
    let id: String
    let title: String?
    let seconds: Double
    let endSeconds: Double?
    let primaryTag: Tag?
    let tags: [Tag]?
    let screenshot: String?
    let preview: String?
    let stream: String?
    let playCount: Int?
    let scene: MarkerScene?

    enum CodingKeys: String, CodingKey {
        case id, title, seconds, tags, screenshot, preview, stream, scene
        case endSeconds = "end_seconds"
        case primaryTag = "primary_tag"
        case playCount = "play_count"
    }

    func withScene(_ newScene: MarkerScene?) -> SceneMarker {
        SceneMarker(id: id, title: title, seconds: seconds, endSeconds: endSeconds, primaryTag: primaryTag, tags: tags, screenshot: screenshot, preview: preview, stream: stream, playCount: playCount, scene: newScene)
    }

    func withTags(_ newTags: [Tag]) -> SceneMarker {
        SceneMarker(id: id, title: title, seconds: seconds, endSeconds: endSeconds, primaryTag: primaryTag, tags: newTags, screenshot: screenshot, preview: preview, stream: stream, playCount: playCount, scene: scene)
    }

    func withPlayCount(_ newCount: Int?) -> SceneMarker {
        SceneMarker(id: id, title: title, seconds: seconds, endSeconds: endSeconds, primaryTag: primaryTag, tags: tags, screenshot: screenshot, preview: preview, stream: stream, playCount: newCount, scene: scene)
    }
    
    // Computed property for thumbnail URL
    var thumbnailURL: URL? {
        // 0. Check local first
        #if !os(tvOS)
        if let sceneId = scene?.id,
           let localURL = DownloadManager.downloadedSceneIDs.thumbnailURL(sceneID: sceneId) {
            return localURL
        }
        #endif

        // Use path from API if available
        if let screenshotPath = screenshot, URL(string: screenshotPath) != nil {
             if screenshotPath.hasPrefix("http") {
                 return signedURL(URL(string: imageURLWithWidth(screenshotPath, 640)))
             } else if let config = ServerConfigManager.shared.loadConfig() {
                 let path = screenshotPath.hasPrefix("/") ? String(screenshotPath.dropFirst()) : screenshotPath
                 return signedURL(URL(string: imageURLWithWidth("\(config.baseURL)/\(path)", 640)))
             }
        }
        
        // Fallback to manual construction
        guard let config = ServerConfigManager.shared.loadConfig() else { return nil }
        return signedURL(URL(string: imageURLWithWidth("\(config.baseURL)/scenemarker/\(id)/screenshot", 640)))
    }
    
    /// Server-generated marker clip. Markers are their own file, never a transcode of the
    /// scene, so this is unrelated to the scene's playback source. Up to 0.31 it stopped at
    /// 20 s; from 0.32 it runs to the marker's end, so it can be long.
    var videoURL: URL? {
        let potentialURL: URL?
        if let streamPath = stream, let url = URL(string: streamPath) {
            potentialURL = url
        } else if let config = ServerConfigManager.shared.loadConfig() {
            potentialURL = URL(string: "\(config.baseURL)/scenemarker/\(id)/stream")
        } else {
            potentialURL = nil
        }
        return signedURL(potentialURL)
    }
    
    // Computed property for preview URL
    var previewURL: URL? {
        if let previewPath = preview, let url = URL(string: previewPath) {
             return signedURL(url)
        }
        guard let config = ServerConfigManager.shared.loadConfig() else { return nil }
        return signedURL(URL(string: "\(config.baseURL)/scenemarker/\(id)/preview"))
    }
}

struct SceneFile: Codable, Identifiable, Equatable {
    let id: String
    let path: String?
    let format: String?
    let width: Int?
    let height: Int?
    let duration: Double?
    let videoCodec: String?
    let audioCodec: String?
    let bitRate: Int?
    let frameRate: Double?
    
    enum CodingKeys: String, CodingKey {
        case id, path, format, width, height, duration
        case videoCodec = "video_codec"
        case audioCodec = "audio_codec"
        case bitRate = "bit_rate"
        case frameRate = "frame_rate"
    }
}

struct SceneStudio: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let updatedAt: String?
    /// Stash liefert für Studios ohne eigenes Bild einen generischen Platzhalter
    /// (`…&default=true`); daran erkennen Karten, ob es ein Logo zu zeigen gibt.
    var imagePath: String? = nil

    enum CodingKeys: String, CodingKey {
        case id, name
        case updatedAt = "updated_at"
        case imagePath = "image_path"
    }

    var hasCustomImage: Bool {
        guard let imagePath, !imagePath.isEmpty else { return false }
        return !imagePath.contains("default=true")
    }

    var thumbnailURL: URL? {
        guard let config = ServerConfigManager.shared.loadConfig() else { return nil }
        var thumbnailURLString = "\(config.baseURL)/studio/\(id)/image"
        if let updated = updatedAt {
            thumbnailURLString = "\(thumbnailURLString)?t=\(updated.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? updated)"
        }
        return signedURL(URL(string: thumbnailURLString))
    }
}

struct ScenePerformer: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let birthdate: String?
    let sceneCount: Int?
    let galleryCount: Int?
    let oCounter: Int?
    let updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case id, name, birthdate
        case sceneCount = "scene_count"
        case galleryCount = "gallery_count"
        case oCounter = "o_counter"
        case updatedAt = "updated_at"
    }

    var thumbnailURL: URL? {
        guard let config = ServerConfigManager.shared.loadConfig() else { return nil }
        var thumbnailURLString = "\(config.baseURL)/performer/\(id)/image"
        if let updated = updatedAt {
            thumbnailURLString = "\(thumbnailURLString)?t=\(updated.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? updated)"
        }
        return signedURL(URL(string: imageURLWithWidth(thumbnailURLString, performerImageWidth)))
    }

    func toGalleryPerformer() -> GalleryPerformer {
        GalleryPerformer(id: id, name: name, image_path: nil, birthdate: birthdate, updated_at: updatedAt)
    }
}

// MARK: - Scene Group Entry
struct SceneGroupEntry: Codable, Identifiable, Equatable {
    let group: SceneGroupInfo
    let sceneIndex: Int?

    var id: String { group.id }

    enum CodingKeys: String, CodingKey {
        case group
        case sceneIndex = "scene_index"
    }
}

struct SceneGroupInfo: Codable, Equatable {
    let id: String
    let name: String
    let updatedAt: String?
    let frontImagePath: String?

    enum CodingKeys: String, CodingKey {
        case id, name
        case updatedAt = "updated_at"
        case frontImagePath = "front_image_path"
    }

    var thumbnailURL: URL? {
        guard let path = frontImagePath else { return nil }
        var urlString = path
        let separator = urlString.contains("?") ? "&" : "?"
        urlString += "\(separator)width=320"
        if let updated = updatedAt {
            urlString += "&t=\(updated.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? updated)"
        }
        if urlString.starts(with: "http"), let url = URL(string: urlString) {
            return signedURL(url)
        }
        guard let config = ServerConfigManager.shared.loadConfig(),
              let url = URL(string: config.baseURL + urlString) else { return nil }
        return signedURL(url)
    }

    func toStashGroup() -> StashGroup {
        StashGroup(id: id, name: name, synopsis: nil, date: nil, scene_count: nil, gallery_count: nil, rating100: nil, updatedAt: updatedAt, front_image_path: frontImagePath, back_image_path: nil, studio: nil)
    }
}

// MARK: - Performers Models
struct PerformersResponse: Codable {
    let data: PerformersData?
}

struct PerformersData: Codable {
    let findPerformers: FindPerformersResult
}

struct FindPerformersResult: Codable {
    let count: Int
    let performers: [Performer]
}

struct FindPerformersByIdsResult: Codable {
    let performers: [Performer]
}

struct PerformersByIdsResponse: Codable {
    let data: PerformersByIdsData?
}

struct PerformersByIdsData: Codable {
    let findPerformers: FindPerformersByIdsResult
}

struct Performer: Codable, Identifiable, Equatable {
    var sceneCountDisplay: Int { sceneCount }
    var details: String? { nil } // Performers don't have a large details text in the same way
    let id: String
    var name: String
    var disambiguation: String?
    var birthdate: String?
    var country: String?
    var imagePath: String?
    let sceneCount: Int
    var imageCount: Int? = nil
    let galleryCount: Int?
    var gender: String?
    var ethnicity: String?
    var height: Int? // height_cm
    var weight: Int?
    var measurements: String?
    var fakeTits: String?
    var penis_length: Double?
    var careerLength: String?
    var tattoos: String?
    var piercings: String?
    var aliasList: [String]?
    let favorite: Bool?
    var rating100: Int?
    let createdAt: String?
    let updatedAt: String?
    let oCounter: Int?
    
    enum CodingKeys: String, CodingKey {
        case id, name, disambiguation, birthdate, country, gender, ethnicity, weight, measurements, tattoos, piercings, favorite, rating100
        case oCounter = "o_counter"
        case imagePath = "image_path"
        case sceneCount = "scene_count"
        case imageCount = "image_count"
        case galleryCount = "gallery_count"
        case height = "height_cm"
        case fakeTits = "fake_tits"
        case penis_length
        case careerLength = "career_length"
        case aliasList = "alias_list"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
    
    // Computed property for thumbnail URL
    var thumbnailURL: URL? {
        if let path = imagePath, (path.starts(with: "http://") || path.starts(with: "https://")) {
            return signedURL(URL(string: imageURLWithWidth(path, performerImageWidth)))
        }

        guard let config = ServerConfigManager.shared.loadConfig() else {
            return nil
        }

        let thumbnailURLString = "\(config.baseURL)/performer/\(id)/image"
        return signedURL(URL(string: imageURLWithWidth(thumbnailURLString, performerImageWidth)))
    }

    func withOCounter(_ newOCounter: Int?) -> Performer {
        Performer(
            id: id,
            name: name,
            disambiguation: disambiguation,
            birthdate: birthdate,
            country: country,
            imagePath: imagePath,
            sceneCount: sceneCount,
            imageCount: imageCount,
            galleryCount: galleryCount,
            gender: gender,
            ethnicity: ethnicity,
            height: height,
            weight: weight,
            measurements: measurements,
            fakeTits: fakeTits,
            penis_length: penis_length,
            careerLength: careerLength,
            tattoos: tattoos,
            piercings: piercings,
            aliasList: aliasList,
            favorite: favorite,
            rating100: rating100,
            createdAt: createdAt,
            updatedAt: updatedAt,
            oCounter: newOCounter
        )
    }
}

// MARK: - Studios Models
struct SingleStudioResponse: Codable {
    let data: SingleStudioData?
}
struct SingleStudioData: Codable {
    let findStudio: Studio?
}


// MARK: - Tag Models

struct SingleTagResponse: Codable {
    let data: SingleTagData?
}
struct SingleTagData: Codable {
    let findTag: Tag?
}

struct TagUpdateResponse: Codable {
    let data: TagUpdateData?
}

struct TagUpdateData: Codable {
    let tagUpdate: UpdatedItem?
}

// MARK: - Generic Updated Item
struct UpdatedItem: Codable {
    let id: String
    let favorite: Bool?
    let organized: Bool?
}

struct StudiosResponse: Codable {
    let data: StudiosData?
}

struct StudiosData: Codable {
    let findStudios: FindStudiosResult
}

struct FindStudiosResult: Codable {
    let count: Int
    let studios: [Studio]
}

struct Studio: Codable, Identifiable, Equatable {
    var sceneCountDisplay: Int { sceneCount }
    let id: String
    var name: String
    var url: String?
    let sceneCount: Int
    let performerCount: Int?
    let galleryCount: Int?
    /// From `image_count` on `Studio` (GraphQL); used for studio picker ordering and display.
    let imageCount: Int?
    var details: String?
    let imagePath: String?
    var favorite: Bool?
    var rating100: Int?
    let createdAt: String?
    let updatedAt: String?
    /// Nur von Abfragen gefüllt, die sie anfordern (Merge-Tools) — sonst nil.
    var aliases: [String]?
    var stashIds: [StashID]?
    /// The studio this one belongs to, and its direct sub-studios (ids only).
    var parentStudio: StudioRef?
    var childStudios: [StudioRef]?
    var subStudioCount: Int { childStudios?.count ?? 0 }
    /// Scenes of this studio and all its sub-studios; only from `findStudiosWithSceneCountAll`.
    var sceneCountAll: Int?

    struct StudioRef: Codable, Equatable {
        let id: String
        var name: String?
    }
    
    enum CodingKeys: String, CodingKey {
        case id, name, url, details, favorite, rating100, aliases
        case parentStudio = "parent_studio"
        case childStudios = "child_studios"
        case sceneCountAll = "scene_count_all"
        case stashIds = "stash_ids"
        case sceneCount = "scene_count"
        case performerCount = "performer_count"
        case galleryCount = "gallery_count"
        case imageCount = "image_count"
        case imagePath = "image_path"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
    
    init(id: String, name: String, url: String? = nil, sceneCount: Int = 0, performerCount: Int? = nil, galleryCount: Int? = nil, imageCount: Int? = nil, details: String? = nil, imagePath: String? = nil, favorite: Bool? = nil, rating100: Int? = nil, createdAt: String? = nil, updatedAt: String? = nil, aliases: [String]? = nil, stashIds: [StashID]? = nil) {
        self.id = id
        self.name = name
        self.url = url
        self.sceneCount = sceneCount
        self.performerCount = performerCount
        self.galleryCount = galleryCount
        self.imageCount = imageCount
        self.details = details
        self.imagePath = imagePath
        self.favorite = favorite
        self.rating100 = rating100
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.aliases = aliases
        self.stashIds = stashIds
    }
    
    init(from galleryStudio: GalleryStudio) {
        self.init(id: galleryStudio.id, name: galleryStudio.name)
    }
    
    // Computed property for thumbnail URL
    var thumbnailURL: URL? {
        guard let config = ServerConfigManager.shared.loadConfig() else { return nil }
        var thumbnailURLString = "\(config.baseURL)/studio/\(id)/image"
        if let updated = updatedAt {
            thumbnailURLString = "\(thumbnailURLString)?t=\(updated.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? updated)"
        }
        return signedURL(URL(string: thumbnailURLString))
    }
}

// MARK: - Tag Models
struct TagsResponse: Codable {
    let data: TagsData?
}

/// `findFolders` for the Folder filter picker.
struct FolderPickerResponse: Decodable {
    struct Folder: Decodable { let id: String; let path: String }
    struct Result: Decodable { let folders: [Folder] }
    struct DataField: Decodable { let findFolders: Result }
    let data: DataField?
}

extension Tag {
    /// A tag known by id and name only (a parent link); its page loads the rest. In an
    /// extension, so the memberwise initializer stays.
    init(id: String, name: String) {
        self.init(id: id, name: name, description: nil, imagePath: nil, sceneCount: nil, imageCount: nil,
                  galleryCount: nil, sceneMarkerCount: nil, performerCount: nil, favorite: nil, createdAt: nil, updatedAt: nil)
    }
}

struct TagsData: Codable {
    let findTags: FindTagsResult
}

struct FindTagsResult: Codable {
    let count: Int
    let tags: [Tag]
}

struct Tag: Codable, Identifiable, Equatable {
    var sceneCountDisplay: Int { sceneCount ?? 0 }
    var details: String? { description }
    var rating100: Int? { nil }
    let id: String
    var name: String
    var description: String?
    var imagePath: String?
    let sceneCount: Int?
    let imageCount: Int?
    let galleryCount: Int?
    let sceneMarkerCount: Int?
    let performerCount: Int?
    var favorite: Bool?
    let createdAt: String?
    var updatedAt: String?
    /// Nur von Abfragen gefüllt, die sie anfordern (Merge-Tools) — sonst nil.
    var aliases: [String]?
    var stashIds: [StashID]?
    /// The tags this one belongs to (a tag can have several) and the number of its direct
    /// sub-tags; only from `findTags` / `findTag`.
    var parents: [TagRef]?
    var childCount: Int?
    /// Counts over all sub-tags; only while "Include sub-tag content" is on (`GraphQLQueries.tagQuery`).
    var sceneCountAll: Int?
    var imageCountAll: Int?
    var galleryCountAll: Int?
    var sceneMarkerCountAll: Int?
    var performerCountAll: Int?
    /// Not in `TagFields`; only the group tag picker asks for it (`TagCountContext.groups`).
    var groupCount: Int?

    struct TagRef: Codable, Equatable, Identifiable {
        let id: String
        var name: String?
    }

    /// "Part of X" / "Part of X +2" for a sub-tag, nil for a top-level tag.
    var partOfText: String? {
        guard let parents, let first = parents.first else { return nil }
        let name = first.name ?? ""
        return parents.count == 1 ? tr("arg_part_of", name) : tr("arg_part_of_and_more", name, parents.count - 1)
    }
    
    enum CodingKeys: String, CodingKey {
        case id, name, favorite, description, aliases, parents
        case childCount = "child_count"
        case sceneCountAll = "scene_count_all"
        case imageCountAll = "image_count_all"
        case galleryCountAll = "gallery_count_all"
        case sceneMarkerCountAll = "scene_marker_count_all"
        case performerCountAll = "performer_count_all"
        case stashIds = "stash_ids"
        case imagePath = "image_path"
        case sceneCount = "scene_count"
        case imageCount = "image_count"
        case galleryCount = "gallery_count"
        case sceneMarkerCount = "scene_marker_count"
        case performerCount = "performer_count"
        case groupCount = "group_count"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
    
    // Computed property for thumbnail URL
    var thumbnailURL: URL? {
        guard let config = ServerConfigManager.shared.loadConfig() else { return nil }
        var manualPath = "\(config.baseURL)/tag/\(id)/image"
        if let updated = updatedAt {
            manualPath = "\(manualPath)?t=\(updated.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? updated)"
        }
        return signedURL(URL(string: imageURLWithWidth(manualPath, 640)))
    }
}

/// What a tag picker edits, and so which of a tag's counts each row shows and the list is
/// ordered by: picking tags for a performer counts performers, for a gallery galleries, …
/// Studios have no tag editing in the app; Android has no group tag editing (Android
/// `TagCountContext` in `SceneEditing.kt`).
enum TagCountContext {
    case scenes, performers, galleries, images, groups, markers

    /// `findTags` sort key.
    var sortField: String {
        switch self {
        case .scenes: return "scenes_count"
        case .performers: return "performers_count"
        case .galleries: return "galleries_count"
        case .images: return "images_count"
        case .groups: return "groups_count"
        case .markers: return "scene_markers_count"
        }
    }

    /// `group_count` stays out of `TagFields`; the group picker's query adds it.
    var extraCountField: String? {
        self == .groups ? "group_count" : nil
    }

    func count(of tag: Tag) -> Int? {
        switch self {
        case .scenes: return tag.sceneCount
        case .performers: return tag.performerCount
        case .galleries: return tag.galleryCount
        case .images: return tag.imageCount
        case .groups: return tag.groupCount
        case .markers: return tag.sceneMarkerCount
        }
    }

    /// "3 performers", "1 gallery" …
    func label(_ count: Int) -> String {
        let one = count == 1
        switch self {
        case .scenes: return tr(one ? "arg_count_scene" : "arg_count_scenes", count)
        case .performers: return tr(one ? "arg_count_performer" : "arg_count_performers", count)
        case .galleries: return tr(one ? "arg_count_gallery" : "arg_count_galleries", count)
        case .images: return tr(one ? "arg_count_image" : "arg_count_images", count)
        case .groups: return tr(one ? "arg_count_group" : "arg_count_groups", count)
        case .markers: return tr(one ? "arg_count_marker" : "arg_count_markers", count)
        }
    }

    /// The row's text, nil when the server did not send the count.
    func label(for tag: Tag) -> String? { count(of: tag).map { label($0) } }
}

// MARK: - Group Models
struct GroupsResponse: Codable {
    let data: GroupsData?
}

struct GroupsData: Codable {
    let findGroups: FindGroupsResult
}

struct FindGroupsResult: Codable {
    let count: Int
    let groups: [StashGroup]
}

struct SingleGroupResponse: Codable {
    let data: SingleGroupData?
}

struct SingleGroupData: Codable {
    let findGroup: StashGroup?
}

struct ImagesResponse: Codable {
    let data: ImagesData?
}

struct ImagesData: Codable {
    let findImages: FindImagesResult
}

struct StashGroup: Codable, Identifiable, Equatable {
    let id: String
    var name: String
    var synopsis: String?
    var date: String?
    let scene_count: Int?
    let gallery_count: Int?
    var rating100: Int?
    let updatedAt: String?
    let front_image_path: String?
    let back_image_path: String?
    let studio: GroupStudio?
    /// Direct sub-groups (list and detail query) and the groups this one sits in (detail query only).
    var sub_group_count: Int? = nil
    var containing_groups: [GroupRelation]? = nil
    /// List query only; shown on the card when the list is sorted by it.
    var performer_count: Int? = nil

    struct GroupRelation: Codable, Equatable {
        struct Ref: Codable, Equatable {
            let id: String
            let name: String
        }
        let group: Ref
        let description: String?
    }
    
    var details: String? { synopsis }
    var favorite: Bool? { nil }
    var sceneCountDisplay: Int { scene_count ?? 0 }

    enum CodingKeys: String, CodingKey {
        case id, name, synopsis, date, scene_count, gallery_count, rating100, front_image_path, back_image_path, studio
        case sub_group_count, containing_groups, performer_count
        case updatedAt = "updated_at"
    }
    
    // Computed property for thumbnail URL (using front image)
    var thumbnailURL: URL? {
        if var path = front_image_path {
            let separator = path.contains("?") ? "&" : "?"
            path = "\(path)\(separator)width=640"
            
            if let updated = updatedAt {
                path = "\(path)&t=\(updated.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? updated)"
            }
            
            if let url = URL(string: path) {
                if path.starts(with: "http") {
                    return signedURL(url)
                }
                guard let config = ServerConfigManager.shared.loadConfig() else { return nil }
                return signedURL(URL(string: config.baseURL + path))
            }
        }
        
        guard let config = ServerConfigManager.shared.loadConfig() else { return nil }
        var fallbackPath = "\(config.baseURL)/group/\(id)/frontimage"
        if let updated = updatedAt {
            fallbackPath = "\(fallbackPath)?t=\(updated.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? updated)"
        }
        return signedURL(URL(string: fallbackPath))
    }

    /// Back cover, only when the group has one (Stash leaves `back_image_path` empty otherwise).
    var backImageURL: URL? {
        guard var path = back_image_path, !path.isEmpty else { return nil }
        let separator = path.contains("?") ? "&" : "?"
        path = "\(path)\(separator)width=640"
        if let updated = updatedAt {
            path = "\(path)&t=\(updated.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? updated)"
        }
        guard let url = URL(string: path) else { return nil }
        if path.starts(with: "http") { return signedURL(url) }
        guard let config = ServerConfigManager.shared.loadConfig() else { return nil }
        return signedURL(URL(string: config.baseURL + path))
    }
}

/// What the group edit sheet loads on top of `StashGroup`.
struct GroupEditFields: Decodable {
    let aliases: String?
    let duration: Int?
    let director: String?
    let urls: [String]?
    let studio: GroupStudio?
    let tags: [GroupStudio]?
    /// The groups this one sits in, each with its optional description.
    let containing_groups: [StashGroup.GroupRelation]?
}

struct GroupEditFieldsResponse: Decodable {
    struct Payload: Decodable { let findGroup: GroupEditFields? }
    let data: Payload?
}

/// One group in the containing-groups picker (and the descendant lookup, which only needs ids).
struct GroupPickerRow: Decodable, Identifiable, Equatable {
    let id: String
    let name: String
    var sub_group_count: Int? = nil
}

struct GroupPickerRowsResponse: Decodable {
    struct Groups: Decodable { let groups: [GroupPickerRow] }
    struct Payload: Decodable { let findGroups: Groups }
    let data: Payload?
}

struct GroupStudio: Codable, Identifiable, Equatable {
    let id: String
    let name: String
}

#if os(tvOS)
extension Performer: TVDetailItem {}
extension Studio: TVDetailItem {}
extension Tag: TVDetailItem {}
extension StashGroup: TVDetailItem {}
#endif

// MARK: - Galleries Models
struct GalleriesResponse: Codable {
    let data: GalleriesData?
}

struct GalleriesData: Codable {
    let findGalleries: FindGalleriesResult
}

struct FindGalleriesResult: Codable {
    let count: Int
    let galleries: [Gallery]
}

struct Gallery: Codable, Identifiable, Equatable {
    let id: String
    var title: String
    var date: String?
    var details: String?
    let imageCount: Int?
    var rating100: Int? = nil
    let organized: Bool?
    let createdAt: String?
    let updatedAt: String?
    var studio: GalleryStudio?
    var performers: [GalleryPerformer]?
    var cover: GalleryCover?
    /// nil = not fetched (a stub, or a gallery from a query without tags).
    var tags: [Tag.TagRef]? = nil

    enum CodingKeys: String, CodingKey {
        case id, title, date, details, imageCount = "image_count", rating100, organized, createdAt = "created_at", updatedAt = "updated_at", studio, performers, cover, tags
    }
    var thumbnailURL: URL? {
        guard let config = ServerConfigManager.shared.loadConfig() else { return nil }
        
        if let thumbnailPath = cover?.paths.thumbnail {
            var path = thumbnailPath
            let separator = path.contains("?") ? "&" : "?"
            path = "\(path)\(separator)width=640"
            
            if let updated = updatedAt {
                path = "\(path)&t=\(updated.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? updated)"
            }
            
            // Check if the path is already an absolute URL
            if path.starts(with: "http://") || path.starts(with: "https://") {
                return signedURL(URL(string: path))
            } else {
                // Relative path, prepend baseURL
                return signedURL(URL(string: config.baseURL + path))
            }
        }
        
        // Fallback when cover wasn't loaded (e.g. stub Gallery from image→gallery navigation).
        var fallbackPath = "\(config.baseURL)/gallery/\(id)/cover"
        if let updated = updatedAt {
            let separator = fallbackPath.contains("?") ? "&" : "?"
            fallbackPath = "\(fallbackPath)\(separator)t=\(updated.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? updated)"
        }
        return signedURL(URL(string: fallbackPath))
    }
    
    var coverURL: URL? {
        thumbnailURL
    }
    
    var displayName: String {
        if !title.isEmpty { return title }
        return tr("untitled_gallery")
    }
}

struct GalleryStudio: Codable, Equatable {
    let id: String
    let name: String
    var image_path: String? = nil
    var updated_at: String? = nil

    /// Same shape the scene detail Studio card consumes.
    func toSceneStudio() -> SceneStudio {
        SceneStudio(id: id, name: name, updatedAt: updated_at, imagePath: image_path)
    }
}

struct GalleryPerformer: Codable, Identifiable, Equatable, Hashable {
    let id: String
    let name: String
    var image_path: String?
    var birthdate: String? = nil
    var updated_at: String? = nil

    /// Same shape the scene detail Performers card consumes.
    func toScenePerformer() -> ScenePerformer {
        ScenePerformer(id: id, name: name, birthdate: birthdate, sceneCount: 0, galleryCount: 0,
                       oCounter: 0, updatedAt: updated_at)
    }

    func toPerformer() -> Performer {
        Performer(id: id, name: name, disambiguation: nil, birthdate: nil, country: nil,
                  imagePath: image_path, sceneCount: 0, galleryCount: nil, gender: nil,
                  ethnicity: nil, height: nil, weight: nil, measurements: nil, fakeTits: nil,
                  penis_length: nil, careerLength: nil, tattoos: nil, piercings: nil, aliasList: nil, favorite: nil,
                  rating100: nil, createdAt: nil, updatedAt: nil, oCounter: nil)
    }

    var thumbnailURL: URL? {
        if let path = image_path, !path.isEmpty,
           let config = ServerConfigManager.shared.loadConfig() {
            let separator = path.contains("?") ? "&" : "?"
            let sized = "\(path)\(separator)width=200"
            if sized.starts(with: "http://") || sized.starts(with: "https://") {
                return signedURL(URL(string: sized))
            }
            return signedURL(URL(string: config.baseURL + sized))
        }
        // Fallback when GraphQL omitted image_path (same endpoint as ScenePerformer).
        guard let config = ServerConfigManager.shared.loadConfig() else { return nil }
        return signedURL(URL(string: "\(config.baseURL)/performer/\(id)/image"))
    }
}

// struct GalleryFile: Codable {
//     let `extension`: String?
// }

struct ImageFile: Codable, Equatable {
    let path: String
    let height: Int?
    let width: Int?
    let duration: Double?
    let basename: String?
}

struct ImageGallery: Codable, Identifiable, Equatable {
    let id: String
    let title: String?
}

struct GalleryCover: Codable, Equatable {
    let id: String
    let paths: GalleryCoverPaths
}

struct GalleryCoverPaths: Codable, Equatable {
    let thumbnail: String?
    let preview: String?
    let image: String?
}

// MARK: - Images Models
struct GalleryImagesResponse: Codable {
    let data: GalleryImagesData?
}

struct GalleryImagesData: Codable {
    let findImages: FindImagesResult
}

struct FindImagesResult: Codable {
    let count: Int
    let images: [StashImage]
}

extension StashImage {
    /// Posted after the performer editor saved an image; every `StashDBViewModel` patches
    /// its image lists (`patchImagePerformersInLists`).
    static let performersUpdatedNotification = Notification.Name("ImagePerformersUpdated")

    static func postPerformersUpdated(imageId: String, performers: [GalleryPerformer]) {
        NotificationCenter.default.post(
            name: performersUpdatedNotification,
            object: nil,
            userInfo: ["imageId": imageId, "performers": performers]
        )
    }
}

struct StashImage: Codable, Identifiable, Equatable {
    let id: String
    let title: String?
    let rating100: Int?
    let o_counter: Int?
    let organized: Bool?
    let date: String?
    let createdAt: String?
    let updatedAt: String?
    let paths: ImagePaths?
    // let files: [ImageFile]?
    let visual_files: [ImageFile]?
    var performers: [GalleryPerformer]?
    let studio: GalleryStudio?
    let galleries: [ImageGallery]?
    let tags: [Tag]?
    
    enum CodingKeys: String, CodingKey {
        case id, title, rating100, o_counter, organized, date, paths, performers, studio, galleries, visual_files, tags
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
    
    var isVideo: Bool {
        let videoExtensions = ["MP4", "MOV", "M4V", "WEBM", "MKV"]
        if let ext = fileExtension?.uppercased() {
             return videoExtensions.contains(ext)
        }
        return false
    }

    /// Pixel size from the primary visual file, when known.
    var pixelSize: CGSize? {
        guard let w = visual_files?.first?.width, let h = visual_files?.first?.height,
              w > 0, h > 0 else { return nil }
        return CGSize(width: w, height: h)
    }

    /// 1/row Images feed card aspect (width ÷ height):
    /// square → 1:1, portrait (incl. portrait video) → 9:12, landscape → native ratio.
    var oneColumnFeedAspectRatio: CGFloat {
        guard let size = pixelSize else { return 1 }
        if size.width > size.height {
            return size.width / size.height
        }
        if size.height > size.width {
            return 9.0 / 12.0
        }
        return 1
    }

    var isAnimated: Bool {
        if let ext = fileExtension?.uppercased() {
            return ext == "GIF" || ext == "WEBP"
        }
        return false
    }
    
    @available(*, deprecated, message: "Use isAnimated instead to support both GIF and WebP")
    var isGIF: Bool {
        return isAnimated
    }

    var fileExtension: String? {
        if let basename = visual_files?.first?.basename, !basename.isEmpty {
            let ext = (basename as NSString).pathExtension
            if !ext.isEmpty { return ext.uppercased() }
        }

        // Primary: Use 'visual_files' array if available
        if let path = visual_files?.first?.path {
            let ext = URL(fileURLWithPath: path).pathExtension
            if !ext.isEmpty { return ext.uppercased() }
        }
        
        // Fallback: Use 'paths.image'
        if let imagePath = paths?.image {
            let cleanPath = imagePath.components(separatedBy: "?").first ?? imagePath
            let ext = URL(fileURLWithPath: cleanPath).pathExtension
            if !ext.isEmpty { return ext.uppercased() }
        }
        
        return nil
    }

    #if !os(tvOS)
    /// Title stored for a downloaded image: the title, else the file name without extension.
    var downloadTitle: String? {
        DownloadedGalleryImage.fileTitle(
            title: title,
            basename: visual_files?.first?.basename,
            path: visual_files?.first?.path
        )
    }
    #endif

    var isGifFile: Bool {
        if fileExtension?.uppercased() == "GIF" { return true }
        let candidates = [
            visual_files?.first?.basename,
            visual_files?.first?.path,
            paths?.image,
            paths?.preview,
            paths?.thumbnail,
            title
        ].compactMap { $0 }
        return candidates.contains { candidate in
            let base = (candidate.components(separatedBy: "?").first ?? candidate).lowercased()
            return base.hasSuffix(".gif")
        }
    }
    
    var formattedDate: String {
        guard let dateString = date else { return "" }
        return dateString
    }
    
    func withRating(_ rating: Int?) -> StashImage {
        return StashImage(
            id: id,
            title: title,
            rating100: rating,
            o_counter: o_counter,
            organized: organized,
            date: date,
            createdAt: createdAt,
            updatedAt: updatedAt,
            paths: paths,
            visual_files: visual_files,
            performers: performers,
            studio: studio,
            galleries: galleries,
            tags: tags
        )
    }

    func withTags(_ newTags: [Tag]) -> StashImage {
        return StashImage(
            id: id,
            title: title,
            rating100: rating100,
            o_counter: o_counter,
            organized: organized,
            date: date,
            createdAt: createdAt,
            updatedAt: updatedAt,
            paths: paths,
            visual_files: visual_files,
            performers: performers,
            studio: studio,
            galleries: galleries,
            tags: newTags
        )
    }

    func withOCounter(_ count: Int?) -> StashImage {
        return StashImage(
            id: id,
            title: title,
            rating100: rating100,
            o_counter: count,
            organized: organized,
            date: date,
            createdAt: createdAt,
            updatedAt: updatedAt,
            paths: paths,
            visual_files: visual_files,
            performers: performers,
            studio: studio,
            galleries: galleries,
            tags: tags
        )
    }

    
    var thumbnailURL: URL? {
        guard let config = ServerConfigManager.shared.loadConfig() else { return nil }
        guard let thumbnailPath = paths?.thumbnail else { return nil }
        
        let separator = thumbnailPath.contains("?") ? "&" : "?"
        let optimizedPath = "\(thumbnailPath)\(separator)width=640"
        
        if optimizedPath.starts(with: "http://") || optimizedPath.starts(with: "https://") {
            return signedURL(URL(string: optimizedPath))
        } else {
            return signedURL(URL(string: config.baseURL + optimizedPath))
        }
    }
    
    var previewURL: URL? {
        guard let config = ServerConfigManager.shared.loadConfig() else { return nil }
        guard let previewPath = paths?.preview else { return nil }
        
        if previewPath.starts(with: "http://") || previewPath.starts(with: "https://") {
            return signedURL(URL(string: previewPath))
        } else {
            return signedURL(URL(string: config.baseURL + previewPath))
        }
    }
    
    var imageURL: URL? {
        guard let config = ServerConfigManager.shared.loadConfig() else { return nil }
        guard let imagePath = paths?.image else { return nil }
        
        if imagePath.starts(with: "http://") || imagePath.starts(with: "https://") {
            return signedURL(URL(string: imagePath))
        } else {
            return signedURL(URL(string: config.baseURL + imagePath)!)
        }
    }
    
    var displayFilename: String {
        // Try title first
        if let title = title, !title.isEmpty {
            return title
        }
        // Fallback to filename from image path
        if let imagePath = paths?.image {
            // Strip query parameters for display (e.g. image?t=timestamp -> image)
            let cleanPath = imagePath.components(separatedBy: "?").first ?? imagePath
            return URL(fileURLWithPath: cleanPath).lastPathComponent
        }
        // Last resort: use ID
        return tr("image_arg", id.prefix(8))
    }
}



extension StashImage {
    /// Titel für die Anzeige — fällt auf den Dateinamen zurück, analog zu
    /// `Scene.displayTitle`. Viele Bilder in Stash haben keinen gesetzten Titel.
    var displayTitle: String? {
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        if let basename = visual_files?.first?.basename?.trimmingCharacters(in: .whitespacesAndNewlines),
           !basename.isEmpty {
            return basename
        }
        guard let path = visual_files?.first?.path ?? paths?.image else { return nil }
        let clean = path.components(separatedBy: "?").first ?? path
        let name = URL(fileURLWithPath: clean).lastPathComponent
        return name.isEmpty ? nil : name
    }

    /// Bis zu drei Performer-Namen, kommagetrennt.
    var performerSummary: String? {
        guard let performers, !performers.isEmpty else { return nil }
        return performers.prefix(3).map(\.name).joined(separator: ", ")
    }

    /// Kurzform für eine Karten-Pille: erster Name, weitere als „+N".
    /// Eine kommagetrennte Liste würde auf einer 300pt-Karte mitten im zweiten
    /// Namen abgeschnitten.
    var performerPillText: String? {
        guard let performers, let first = performers.first else { return nil }
        let extra = performers.count - 1
        return extra > 0 ? "\(first.name) +\(extra)" : first.name
    }
}

struct ImagePaths: Codable, Equatable {
    let thumbnail: String?
    let preview: String?
    let image: String?
}

// MARK: - Filter Models


// MARK - Navigation

//
//  ViewExtension_Search.swift
//  Added here to ensure visibility
//





// MARK: - Download Manager

struct IdentifiableString: Identifiable {
    let id = UUID()
    let value: String
}

// Downloads (scenes, galleries, images) exist on iOS and macOS only. Apple TV has none, so
// `DownloadManager` and its models are not part of the tvOS app; `LocalDownloadStore` answers
// "not downloaded" there.
#if !os(tvOS)
// Model for saved metadata
struct DownloadedScene: Codable, Identifiable {
    let id: String
    let title: String?
    let details: String?
    let date: String?
    let studioName: String?
    let performerNames: [String]
    let downloadDate: Date
    let localVideoPath: String
    let localThumbnailPath: String
    let duration: Double?
    /// Where offline playback stopped, in seconds. Optional so metadata written before this
    /// existed still decodes. Cleared once the file was watched to the end.
    var resumeTime: Double?

    var id_uuid: String { id }
}

/// A downloaded gallery, or a single downloaded image (`isSingleImage`).
///
/// Kept in its own metadata file next to the scene downloads so the existing
/// `downloads_metadata.json` keeps decoding unchanged.
struct DownloadedGallery: Codable, Identifiable {
    let id: String
    var title: String?
    let studioName: String?
    let performerNames: [String]
    var downloadDate: Date
    var localCoverPath: String?
    var images: [DownloadedGalleryImage]
    var isSingleImage: Bool
    /// "gallery" | "image" | "tag". Optional so entries written before tag downloads existed still
    /// decode; `resolvedKind` derives the old behaviour for them.
    var sourceKind: String?
    /// Total image count on the server at download time — lets the UI say "50 of 400".
    var serverImageCount: Int?

    enum Kind: String {
        case gallery, image, tag
    }

    var resolvedKind: Kind {
        if let sourceKind, let kind = Kind(rawValue: sourceKind) { return kind }
        return isSingleImage ? .image : .gallery
    }

    var displayTitle: String {
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty { return trimmed }
        switch resolvedKind {
        case .image: return tr("untitled_image")
        case .tag: return tr("untitled_tag")
        case .gallery: return tr("untitled_gallery")
        }
    }

    /// True when the server holds more images than were downloaded.
    var mayHaveMore: Bool {
        guard let serverImageCount else { return false }
        return serverImageCount > images.count
    }
}

struct DownloadedGalleryImage: Codable, Identifiable, Equatable {
    let id: String
    let localPath: String
    /// Server title, or the file name without extension when the image has none
    /// (`fileTitle`). Entries written before that fallback may still be nil until the
    /// title backfill resolves them.
    var title: String?
    /// Server `created_at`; the sync uses it to spot images added since the last run.
    let createdAt: String?
    let isVideo: Bool
    /// Downscaled preview generated at download time. The grid would otherwise decode full-size
    /// files — several megabytes each — for every cell. Optional so older entries still decode.
    var thumbnailPath: String?
    /// Captions for the offline viewer — the online one shows performer and tags, and without
    /// these the downloaded copy would lose them entirely. Optional so older entries still decode.
    var performerNames: [String]?
    var tagNames: [String]?

    /// Trimmed title, else the file name without its extension (Stash's own UI falls back to
    /// the file name too). Android: `DownloadsMetadataCodec.imageTitle`.
    static func fileTitle(title: String?, basename: String?, path: String?) -> String? {
        if let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            return trimmed
        }
        var name = basename?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if name.isEmpty, let path {
            let clean = path.components(separatedBy: "?").first ?? path
            name = (clean as NSString).lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !name.isEmpty else { return nil }
        let stem = (name as NSString).deletingPathExtension
        return stem.isEmpty ? name : stem
    }

    /// What the downloads grid shows.
    var displayTitle: String {
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? tr("untitled") : trimmed
    }
}

struct ActiveDownload {
    let id: String
    let title: String
    var progress: Double
    var totalSize: Int64
    var downloadedSize: Int64
    /// Bytes per second, sampled between progress callbacks. 0 until the first sample.
    var speed: Double = 0
    /// Image downloads count files rather than bytes: "7 of 50 images".
    var completedUnits: Int = 0
    var totalUnits: Int = 0
}

final class DownloadTaskMap: Sendable {
    private let tasks = Mutex<[Int: (String, URL)]>([:])

    nonisolated init() {}

    nonisolated func set(_ taskId: Int, info: (String, URL)) {
        tasks.withLock { $0[taskId] = info }
    }

    nonisolated func get(_ taskId: Int) -> (String, URL)? {
        tasks.withLock { $0[taskId] }
    }

    nonisolated func remove(_ taskId: Int) -> (String, URL)? {
        tasks.withLock { $0.removeValue(forKey: taskId) }
    }

    nonisolated func taskIds(matching id: String) -> [Int] {
        tasks.withLock { map in
            // Gallery/tag downloads register one task per image as `<id>_img_<imageId>`.
            map.filter {
                $0.value.0 == id || $0.value.0 == "\(id)_thumb" || $0.value.0.hasPrefix("\(id)_img_")
            }.map(\.key)
        }
    }
}

/// Lock-guarded id set; see `DownloadManager.downloadedSceneIDs`.
nonisolated final class DownloadedSceneIDIndex: @unchecked Sendable {
    private var ids: Set<String> = []
    private let lock = NSLock()

    func contains(_ id: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return ids.contains(id)
    }

    func replace(with newIDs: [String]) {
        lock.lock(); defer { lock.unlock() }
        ids = Set(newIDs)
    }

    private var storedRoot: URL?

    /// `Documents/Downloads/<serverID>/` of the active server; nil until `DownloadManager` exists.
    var root: URL? {
        lock.lock(); defer { lock.unlock() }
        return storedRoot
    }

    func setRoot(_ url: URL) {
        lock.lock(); defer { lock.unlock() }
        storedRoot = url
    }

    /// The downloaded thumbnail of a scene of the active server, when the file is there.
    func thumbnailURL(sceneID: String) -> URL? {
        guard contains(sceneID), let root else { return nil }
        let url = root.appendingPathComponent("\(sceneID)/thumbnail.jpg")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}

@MainActor
class DownloadManager: NSObject, ObservableObject {
    static let shared = DownloadManager()

    /// Thread-safe mirror of the downloaded scene ids, readable off the main
    /// actor (model computed properties such as `Scene.thumbnailURL`).
    nonisolated static let downloadedSceneIDs = DownloadedSceneIDIndex()

    @Published var downloads: [DownloadedScene] = [] {
        didSet { Self.downloadedSceneIDs.replace(with: downloads.map(\.id)) }
    }
    @Published var galleryDownloads: [DownloadedGallery] = []
    @Published var activeDownloads: [String: ActiveDownload] = [:] // id: info
    
    /// `Documents/Downloads/`. Each server keeps its own tree below it, because Stash ids are
    /// small numbers every server reuses: scene 42 of one server is not scene 42 of another.
    private let downloadsRoot: URL
    /// `Documents/Downloads/<serverID>/` of the active server: folders and both metadata files.
    private var downloadsFolder: URL
    private var storeServerKey: String
    private static let perServerMarker = ".per-server"
    private let metadataFile = "downloads_metadata.json"
    private let galleryMetadataFile = "gallery_downloads_metadata.json"
    
    nonisolated private let taskMap = DownloadTaskMap()
    /// Last UI progress delivery per download id; keeps the MainActor free of per-chunk Tasks.
    nonisolated private let progressThrottle = Mutex<[String: CFAbsoluteTime]>([:])
    private var progressHandlers: [String: (Double, Int64, Int64) -> Void] = [:]
    private var completionHandlers: [String: (Bool) -> Void] = [:]
    
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: "com.stashy.backgroundDownload")
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false // Download immediately
        config.timeoutIntervalForResource = 6 * 60 * 60
        return URLSession(configuration: config, delegate: self, delegateQueue: nil) // Delegate queue nil for background
    }()

    override private init() {
        let fileManager = FileManager.default
        let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first ?? fileManager.temporaryDirectory
        downloadsRoot = documents.appendingPathComponent("Downloads", isDirectory: true)
        let key = Self.activeServerKey()
        storeServerKey = key
        downloadsFolder = downloadsRoot.appendingPathComponent(key, isDirectory: true)

        super.init()
        openStore()
        NotificationCenter.default.addObserver(
            forName: NSNotification.Name("ServerConfigChanged"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.switchStoreIfNeeded() }
        }
        // A downloaded scene shows its offline cover everywhere (`Scene.thumbnailURL`), so a
        // cover change has to renew that copy too.
        NotificationCenter.default.addObserver(
            forName: NSNotification.Name("SceneCoverUpdated"), object: nil, queue: .main
        ) { [weak self] notification in
            guard notification.userInfo?[Self.offlineCoverRefreshedKey] == nil,
                  let sceneId = notification.userInfo?["sceneId"] as? String else { return }
            let updatedAt = notification.userInfo?["updatedAt"] as? String
            MainActor.assumeIsolated { self?.refreshOfflineCover(sceneId: sceneId, updatedAt: updatedAt) }
        }
    }

    /// Marks the second `SceneCoverUpdated`, sent once the offline copy is renewed, so image
    /// loaders showing that file reload it and this manager does not fetch again.
    static let offlineCoverRefreshedKey = "offlineCoverRefreshed"

    /// Fetches the scene's new cover and replaces `<sceneID>/thumbnail.jpg`. A failed request
    /// keeps the old file.
    private func refreshOfflineCover(sceneId: String, updatedAt: String?) {
        guard Self.downloadedSceneIDs.contains(sceneId),
              let config = ServerConfigManager.shared.loadConfig() else { return }
        var address = "\(config.baseURL)/scene/\(sceneId)/screenshot?width=640"
        if let updatedAt {
            address += "&t=\(updatedAt.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? updatedAt)"
        }
        guard let url = URL(string: address) else { return }
        let target = downloadsFolder.appendingPathComponent("\(sceneId)/thumbnail.jpg")
        let request = stashRequest(to: url, config: config)
        Task {
            guard let (data, response) = try? await StashNetworking.session.data(for: request),
                  (response as? HTTPURLResponse).map({ (200...299).contains($0.statusCode) }) ?? false,
                  !data.isEmpty,
                  (try? data.write(to: target, options: .atomic)) != nil else { return }
            await MainActor.run {
                ImageCache.shared.removeObject(forKey: target as NSURL)
                var info: [String: Any] = ["sceneId": sceneId, Self.offlineCoverRefreshedKey: true]
                if let updatedAt { info["updatedAt"] = updatedAt }
                NotificationCenter.default.post(name: NSNotification.Name("SceneCoverUpdated"), object: nil, userInfo: info)
            }
        }
    }

    private static func activeServerKey() -> String {
        ServerConfigManager.shared.loadConfig()?.id.uuidString ?? "no-server"
    }

    /// Downloads made before the per-server layout lie directly in `Downloads/`. They go to the
    /// server that is active on the first launch with a server; the marker file ends that.
    private func migrateLegacyStoreIfNeeded() {
        let fileManager = FileManager.default
        let marker = downloadsRoot.appendingPathComponent(Self.perServerMarker)
        guard storeServerKey != "no-server", !fileManager.fileExists(atPath: marker.path) else { return }
        let legacy = (try? fileManager.contentsOfDirectory(at: downloadsRoot, includingPropertiesForKeys: nil)) ?? []
        for item in legacy where item.lastPathComponent != storeServerKey && item.lastPathComponent != "no-server" {
            let target = downloadsFolder.appendingPathComponent(item.lastPathComponent)
            if fileManager.fileExists(atPath: target.path) { continue }
            try? fileManager.moveItem(at: item, to: target)
        }
        fileManager.createFile(atPath: marker.path, contents: nil)
    }

    private func openStore() {
        try? FileManager.default.createDirectory(at: downloadsFolder, withIntermediateDirectories: true)
        migrateLegacyStoreIfNeeded()
        Self.downloadedSceneIDs.setRoot(downloadsFolder)
        downloads = []
        galleryDownloads = []
        loadMetadata()
    }

    /// Another server became active: its own downloads replace the list. Transfers still running
    /// belong to the server left behind and are cancelled.
    private func switchStoreIfNeeded() {
        let key = Self.activeServerKey()
        guard key != storeServerKey else { return }
        for id in Array(activeDownloads.keys) { cancelActiveDownload(id: id) }
        storeServerKey = key
        downloadsFolder = downloadsRoot.appendingPathComponent(key, isDirectory: true)
        openStore()
    }

    private func loadMetadata() {
        let galleryFile = downloadsFolder.appendingPathComponent(galleryMetadataFile)
        if let data = try? Data(contentsOf: galleryFile),
           let decoded = try? JSONDecoder().decode([DownloadedGallery].self, from: data) {
            self.galleryDownloads = decoded
        }
        let file = downloadsFolder.appendingPathComponent(metadataFile)
        guard let data = try? Data(contentsOf: file) else { return }
        if let decoded = try? JSONDecoder().decode([DownloadedScene].self, from: data) {
            self.downloads = decoded
            cleanupIncompleteDownloads()
        }
    }

    private func saveGalleryMetadata() {
        let file = downloadsFolder.appendingPathComponent(galleryMetadataFile)
        if let data = try? JSONEncoder().encode(galleryDownloads) {
            try? data.write(to: file)
        }
    }
    
    private func cleanupIncompleteDownloads() {
        let fileManager = FileManager.default
        guard let contents = try? fileManager.contentsOfDirectory(at: downloadsFolder, includingPropertiesForKeys: nil) else { return }
        
        var completedIds = Set(downloads.map { $0.id })
        completedIds.formUnion(galleryDownloads.map { Self.galleryFolderName(for: $0.id) })
        
        for item in contents {
            let itemName = item.lastPathComponent
            if itemName == metadataFile { continue }
            
            // If it's a folder and not in our metadata, it's garbage (incomplete or orphan)
            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: item.path, isDirectory: &isDir), isDir.boolValue {
                if !completedIds.contains(itemName) {
                    try? fileManager.removeItem(at: item)
                    AppLog.debug("🗑️ Removed incomplete/orphaned download folder: \(itemName)")
                }
            }
        }
    }
    
    private func saveMetadata() {
        let file = downloadsFolder.appendingPathComponent(metadataFile)
        if let data = try? JSONEncoder().encode(downloads) {
            try? data.write(to: file)
        }
    }
    
    func isDownloaded(id: String) -> Bool {
        return downloads.contains(where: { $0.id == id })
    }
    
    /// At most this many scene files transfer at once; the rest wait in `sceneQueue`.
    static let maxParallelSceneDownloads = 2
    /// Scenes waiting for a slot, in the order they were queued.
    private var sceneQueue: [Scene] = []
    /// Scene ids currently transferring (an entry in `activeDownloads` also exists for each).
    private var runningSceneIds: Set<String> = []
    /// Scene ids waiting for a slot — the UI lists them under their own heading.
    @Published private(set) var queuedSceneIds: Set<String> = []

    func downloadScene(_ scene: Scene) {
        let sceneId = scene.id
        guard !isDownloaded(id: sceneId), activeDownloads[sceneId] == nil else { return }
        guard !sceneQueue.contains(where: { $0.id == sceneId }) else { return }
        #if !os(tvOS)
        guard StashyPlusManager.isUnlockedNow else {
            ToastManager.shared.show(
                tr("hint_downloads_are_part_of_stashy"),
                icon: "sparkles",
                style: .error
            )
            return
        }
        #endif

        // The original file is what gets downloaded, so there is no stream list to fetch.
        // Queued rather than started: a handful of parallel video transfers starve each other
        // and the progress bars crawl. Waiting scenes show up as "Queued".
        sceneQueue.append(scene)
        queuedSceneIds.insert(sceneId)
        activeDownloads[sceneId] = ActiveDownload(
            id: sceneId,
            title: scene.title ?? tr("unknown_scene"),
            progress: 0,
            totalSize: 0,
            downloadedSize: 0
        )
        startNextQueuedScenesIfPossible()
    }

    /// Fills the free slots from the queue.
    private func startNextQueuedScenesIfPossible() {
        while runningSceneIds.count < Self.maxParallelSceneDownloads, !sceneQueue.isEmpty {
            let next = sceneQueue.removeFirst()
            queuedSceneIds.remove(next.id)
            runningSceneIds.insert(next.id)
            startDownload(next)
        }
    }

    /// Last speed sample per download: when it was taken and how many bytes had arrived.
    private var speedSamples: [String: (date: Date, bytes: Int64)] = [:]

    /// Bytes per second since the previous callback. Samples at most once a second so the
    /// number does not jitter with every few kilobytes.
    private func sampleSpeed(id: String, written: Int64) -> Double {
        let now = Date()
        guard let previous = speedSamples[id] else {
            speedSamples[id] = (now, written)
            return 0
        }
        let elapsed = now.timeIntervalSince(previous.date)
        guard elapsed >= 1 else { return activeDownloads[id]?.speed ?? 0 }
        speedSamples[id] = (now, written)
        let delta = Double(written - previous.bytes)
        return delta > 0 ? delta / elapsed : 0
    }

    /// A slot came free — either the file finished or it failed.
    private func finishSceneDownload(id: String) {
        speedSamples.removeValue(forKey: id)
        runningSceneIds.remove(id)
        queuedSceneIds.remove(id)
        sceneQueue.removeAll { $0.id == id }
        startNextQueuedScenesIfPossible()
    }

    private func startDownload(_ scene: Scene) {
        let sceneId = scene.id
        let title = scene.title ?? tr("unknown_scene")
        
        // Mark as started
        DispatchQueue.main.async {
            self.activeDownloads[sceneId] = ActiveDownload(id: sceneId, title: title, progress: 0.05, totalSize: 0, downloadedSize: 0)
        }
        
        let sceneFolder = downloadsFolder.appendingPathComponent(sceneId, isDirectory: true)
        try? FileManager.default.createDirectory(at: sceneFolder, withIntermediateDirectories: true)
        
        // Use a Group to track multiple downloads
        let dispatchGroup = DispatchGroup()
        var videoSuccess = false
        
        // 1. Download Thumbnail
        if let thumbURL = scene.thumbnailURL {
            dispatchGroup.enter()
            downloadFile(id: sceneId + "_thumb", from: thumbURL, to: sceneFolder.appendingPathComponent("thumbnail.jpg")) { _, _, _ in } completion: { success in
                dispatchGroup.leave()
            }
        }
        
        // 2. Download Video (the signed original file, kept in its own container)
        let videoExtension = scene.downloadFileExtension
        let videoFileName = "video.\(videoExtension)"
        if let videoURL = scene.downloadURL {
            dispatchGroup.enter()
            
            // Initialize with size info
            self.activeDownloads[sceneId] = ActiveDownload(id: sceneId, title: title, progress: 0.1, totalSize: 0, downloadedSize: 0)
            
            downloadFile(id: sceneId, from: videoURL, to: sceneFolder.appendingPathComponent(videoFileName)) { progress, written, total in
                // Update progress
                Task { @MainActor in
                    if var activeDownload = self.activeDownloads[sceneId] {
                        activeDownload.progress = 0.1 + (progress * 0.9)
                        activeDownload.speed = self.sampleSpeed(id: sceneId, written: written)
                        activeDownload.downloadedSize = written
                        activeDownload.totalSize = total
                        self.activeDownloads[sceneId] = activeDownload
                    }
                }
            } completion: { success in
                videoSuccess = success
                dispatchGroup.leave()
            }
        }
        
        // Handle completion
        dispatchGroup.notify(queue: .main) {
            if videoSuccess {
                let downloaded = DownloadedScene(
                    id: scene.id,
                    title: scene.title,
                    details: scene.details,
                    date: scene.date,
                    studioName: scene.studio?.name,
                    performerNames: scene.performers.map { $0.name },
                    downloadDate: Date(),
                    localVideoPath: "\(sceneId)/\(videoFileName)",
                    localThumbnailPath: "\(sceneId)/thumbnail.jpg",
                    duration: scene.sceneDuration
                )
                
                self.downloads.append(downloaded)
                self.activeDownloads.removeValue(forKey: sceneId)
                self.saveMetadata()
            } else {
                try? FileManager.default.removeItem(at: sceneFolder)
                self.activeDownloads.removeValue(forKey: sceneId)
            }
            self.finishSceneDownload(id: sceneId)
        }
    }
    
    private func downloadFile(id: String, from remoteURL: URL, to destination: URL, progressHandler: @escaping (Double, Int64, Int64) -> Void, completion: @escaping (Bool) -> Void) {
        let config = ServerConfigManager.shared.loadConfig()
        // The URL may come from a list loaded through the server's other address.
        let url = config?.activeAddressed(remoteURL) ?? remoteURL
        var request = URLRequest(url: url)
        
        for (name, value) in config?.requestHeaders(for: url) ?? [:] {
            request.setValue(value, forHTTPHeaderField: name)
        }
        
        let task = session.downloadTask(with: request)
        taskMap.set(task.taskIdentifier, info: (id, destination))
        progressHandlers[id] = progressHandler
        completionHandlers[id] = completion
        task.resume()
    }
    
    /// Remembers where offline playback stopped, the local counterpart of Stash's `resume_time`.
    /// Past 98 % the position is dropped so the file starts over next time.
    func updateLocalResumeTime(id: String, seconds: Double, duration: Double?) {
        guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
        var resume: Double? = seconds > 1 ? seconds : nil
        if let duration = duration ?? downloads[index].duration, duration > 0,
           (100.0 / duration) * seconds >= 98 {
            resume = nil
        }
        guard downloads[index].resumeTime != resume else { return }
        downloads[index].resumeTime = resume
        saveMetadata()
    }

    func deleteDownload(id: String) {
        if let index = downloads.firstIndex(where: { $0.id == id }) {
            downloads.remove(at: index)
            saveMetadata()

            let sceneFolder = downloadsFolder.appendingPathComponent(id, isDirectory: true)
            try? FileManager.default.removeItem(at: sceneFolder)
        }
    }

    /// Cancels an in-flight download (video + thumbnail tasks) and cleans up partial data.
    /// Cancel for whatever the Active / Queued rows show: a scene transfer (running or still
    /// waiting) or a gallery / tag / filter image batch.
    func cancelActiveDownload(id: String) {
        if runningSceneIds.contains(id) || sceneQueue.contains(where: { $0.id == id }) {
            cancelDownload(id: id)
        } else {
            cancelGalleryDownload(id: id)
        }
    }

    func cancelDownload(id: String) {
        guard activeDownloads[id] != nil else { return }

        // Still waiting for a slot: drop it from the queue, nothing is transferring yet.
        if sceneQueue.contains(where: { $0.id == id }), !runningSceneIds.contains(id) {
            sceneQueue.removeAll { $0.id == id }
            queuedSceneIds.remove(id)
            activeDownloads.removeValue(forKey: id)
            return
        }

        let taskIds = Set(taskMap.taskIds(matching: id))
        guard !taskIds.isEmpty else {
            activeDownloads.removeValue(forKey: id)
            finishSceneDownload(id: id)
            return
        }

        session.getAllTasks { tasks in
            for task in tasks where taskIds.contains(task.taskIdentifier) {
                task.cancel()
            }
        }
        AppLog.debug("📥 DownloadManager: Cancelling download \(id) (\(taskIds.count) task(s))")
    }
    
    // MARK: - Gallery & image downloads

    /// Folder name for a gallery download. Prefixed so it can never collide with a scene id.
    static func galleryFolderName(for id: String) -> String { "gallery-" + id }

    /// Cap for a "newest only" download — images of a gallery / tag, scenes of a performer,
    /// studio, tag or group. Settings › Downloads.
    static var galleryNewestBatchSize: Int { TabManager.shared.downloadBatchSize }

    /// Cap for "newest scenes only" of a performer / studio / tag / group. Separate from the
    /// image batch: one scene is a whole video file.
    static var sceneNewestBatchSize: Int { TabManager.shared.sceneDownloadBatchSize }

    /// True unless the set is known to hold no more than `batch` items — then "Sync newest N"
    /// would do exactly what "Sync newest" does.
    static func showsSyncNewestBatch(count: Int?, batch: Int) -> Bool {
        guard let count, count > 0 else { return true }
        return count > batch
    }

    // MARK: - Bulk scene downloads (performer / studio / tag / group)

    /// Which library object a bulk scene download belongs to.
    enum SceneDownloadScope {
        case performer(id: String)
        case studio(id: String)
        case tag(id: String)
        case group(id: String)
        /// A saved scene filter, already sanitised into a `scene_filter` fragment.
        case savedFilter(sceneFilter: [String: Any])

        /// `scene_filter` fragment selecting that object's scenes.
        var sceneFilter: [String: Any] {
            switch self {
            case .performer(let id):
                return ["performers": ["value": [id], "modifier": "INCLUDES"]]
            case .studio(let id):
                return ["studios": ["value": [id], "modifier": "INCLUDES", "depth": StudioCountsStore.contentDepth]]
            case .tag(let id):
                return ["tags": ["value": [id], "modifier": "INCLUDES", "depth": TagHierarchy.contentDepth]]
            case .group(let id):
                return ["groups": ["value": [id], "modifier": "INCLUDES"]]
            case .savedFilter(let sceneFilter):
                return sceneFilter
            }
        }
    }

    /// Queues every scene of a performer / studio / tag / group for download, newest first.
    /// `limit` nil takes all of them. Scenes already downloaded (or downloading) are skipped,
    /// so running it again after new scenes appeared only fetches the additions.
    func downloadScenes(for scope: SceneDownloadScope, limit: Int?, scopeName: String) {
        guard requireDownloadEntitlement() else { return }
        fetchScenesForDownload(scope: scope, limit: limit) { [weak self] scenes in
            guard let self else { return }
            Task { @MainActor in
                let pending = scenes.filter { !self.isDownloaded(id: $0.id) && self.activeDownloads[$0.id] == nil }
                guard !pending.isEmpty else {
                    self.notifyDownload(
                        scenes.isEmpty ? tr("empty_scenes_for_arg", scopeName) : tr("all_scenes_already_downloaded"),
                        icon: "checkmark.circle.fill",
                        isError: false
                    )
                    return
                }
                self.notifyDownload(
                    tr("downloading_arg_scene_s_from", pending.count, scopeName),
                    icon: "arrow.down.circle.fill",
                    isError: false
                )
                for scene in pending {
                    self.downloadScene(scene)
                }
            }
        }
    }

    /// Newest-first scene page walk for a bulk download. Mirrors `fetchTagImagesForDownload`.
    private func fetchScenesForDownload(
        scope: SceneDownloadScope,
        limit: Int?,
        completion: @escaping ([Scene]) -> Void
    ) {
        Task {
            let query = GraphQLQueries.queryWithFragments("findScenes")
            var collected: [Scene] = []
            var total = 0
            var page = 1
            let perPage = min(limit ?? 100, 100)
            while true {
                let variables: [String: Any] = [
                    "filter": ["page": page, "per_page": perPage, "sort": "date", "direction": "DESC"],
                    "scene_filter": scope.sceneFilter
                ]
                do {
                    let response: AltScenesResponse = try await GraphQLClient.shared.execute(
                        query: query,
                        variables: variables
                    )
                    let scenes = response.data?.findScenes?.scenes ?? []
                    total = response.data?.findScenes?.count ?? total
                    collected.append(contentsOf: scenes)
                    if let limit, collected.count >= limit {
                        collected = Array(collected.prefix(limit))
                        break
                    }
                    if scenes.count < perPage || collected.count >= total { break }
                    page += 1
                    if page > 50 { break }
                } catch {
                    AppLog.error("📥 Scene fetch for bulk download failed: \(error)")
                    break
                }
            }
            completion(collected)
        }
    }

    /// Entries the user cancelled. The sequential image loop checks this between files — cancelling
    /// the URLSession tasks alone would not stop it from starting the next one.
    private var cancelledEntries: Set<String> = []

    /// Stops a running gallery / tag / image download and discards what was fetched so far.
    func cancelGalleryDownload(id: String) {
        guard activeDownloads[id] != nil else { return }
        cancelledEntries.insert(id)

        let taskIds = Set(taskMap.taskIds(matching: id))
        if !taskIds.isEmpty {
            session.getAllTasks { tasks in
                for task in tasks where taskIds.contains(task.taskIdentifier) {
                    task.cancel()
                }
            }
        }
        activeDownloads.removeValue(forKey: id)
        // Nothing was committed to metadata yet, so the partial folder is throwaway.
        if !isGalleryDownloaded(id: id) {
            let folder = downloadsFolder.appendingPathComponent(Self.galleryFolderName(for: id), isDirectory: true)
            try? FileManager.default.removeItem(at: folder)
        }
        notifyDownload(tr("action_download_cancelled"), icon: "xmark.circle")
    }

    func isGalleryDownloaded(id: String) -> Bool {
        galleryDownloads.contains { $0.id == id }
    }

    func downloadedGallery(id: String) -> DownloadedGallery? {
        galleryDownloads.first { $0.id == id }
    }

    func localURL(for image: DownloadedGalleryImage) -> URL {
        downloadsFolder.appendingPathComponent(image.localPath)
    }

    /// Grid-sized preview, falling back to the full file for entries downloaded before thumbnails
    /// existed.
    func thumbnailURL(for image: DownloadedGalleryImage) -> URL {
        if let path = image.thumbnailPath {
            let url = downloadsFolder.appendingPathComponent(path)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return localURL(for: image)
    }

    /// Longest edge of a generated preview.
    private static let thumbnailMaxPixel: CGFloat = 400

    /// Writes a downscaled JPEG next to the original. Uses ImageIO / AVAssetImageGenerator so a
    /// full-resolution bitmap never has to be held in memory.
    @discardableResult
    private static func makeThumbnail(from source: URL, isVideo: Bool, to destination: URL) async -> Bool {
        let cgImage: CGImage?
        if isVideo {
            let asset = AVURLAsset(url: source)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: thumbnailMaxPixel, height: thumbnailMaxPixel)
            cgImage = try? await generator.image(at: CMTime(seconds: 0.5, preferredTimescale: 600)).image
        } else {
            guard let imageSource = CGImageSourceCreateWithURL(source as CFURL, nil) else { return false }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: thumbnailMaxPixel
            ]
            cgImage = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options as CFDictionary)
        }
        guard let cgImage,
              let out = CGImageDestinationCreateWithURL(destination as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            return false
        }
        CGImageDestinationAddImage(out, cgImage, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(out)
    }

    func localCoverURL(for gallery: DownloadedGallery) -> URL? {
        gallery.localCoverPath.map { downloadsFolder.appendingPathComponent($0) }
    }

    func deleteGalleryDownload(id: String) {
        guard let index = galleryDownloads.firstIndex(where: { $0.id == id }) else { return }
        galleryDownloads.remove(at: index)
        saveGalleryMetadata()
        let folder = downloadsFolder.appendingPathComponent(Self.galleryFolderName(for: id), isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
    }

    /// Downloads a single image as its own entry.
    func downloadImage(_ image: StashImage) {
        guard requireDownloadEntitlement() else { return }
        let entryId = "image-" + image.id
        guard !isGalleryDownloaded(id: entryId), activeDownloads[entryId] == nil else { return }

        let fileTitle = image.downloadTitle
        let title = fileTitle ?? tr("image")
        activeDownloads[entryId] = ActiveDownload(id: entryId, title: title, progress: 0.05, totalSize: 0, downloadedSize: 0)

        let folder = downloadsFolder.appendingPathComponent(Self.galleryFolderName(for: entryId), isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        downloadImages([image], into: folder, entryId: entryId, existing: []) { [weak self] stored in
            guard let self else { return }
            Task { @MainActor in
                self.activeDownloads.removeValue(forKey: entryId)
                guard !stored.isEmpty else {
                    try? FileManager.default.removeItem(at: folder)
                    self.notifyDownload(tr("error_download"), icon: "exclamationmark.triangle.fill", isError: true)
                    return
                }
                let entry = DownloadedGallery(
                    id: entryId,
                    title: fileTitle,
                    studioName: image.studio?.name,
                    performerNames: (image.performers ?? []).map(\.name),
                    downloadDate: Date(),
                    localCoverPath: stored.first?.thumbnailPath ?? stored.first?.localPath,
                    images: stored,
                    isSingleImage: true,
                    sourceKind: DownloadedGallery.Kind.image.rawValue,
                    serverImageCount: 1
                )
                self.galleryDownloads.append(entry)
                self.saveGalleryMetadata()
                self.notifyDownload(tr("image_downloaded"), icon: "checkmark.circle.fill")
            }
        }
    }

    /// Downloads a gallery. `limit` caps it to the newest N images; `nil` fetches everything.
    func downloadGallery(_ gallery: Gallery, limit: Int?) {
        guard requireDownloadEntitlement() else { return }
        let galleryId = gallery.id
        guard !isGalleryDownloaded(id: galleryId), activeDownloads[galleryId] == nil else { return }

        let title = gallery.title.isEmpty ? tr("gallery") : gallery.title
        activeDownloads[galleryId] = ActiveDownload(id: galleryId, title: title, progress: 0.02, totalSize: 0, downloadedSize: 0)

        fetchGalleryImagesForDownload(galleryId: galleryId, limit: limit) { [weak self] images, total in
            guard let self else { return }
            guard !images.isEmpty else {
                Task { @MainActor in
                    self.activeDownloads.removeValue(forKey: galleryId)
                    self.notifyDownload(tr("gallery_has_no_images"), icon: "exclamationmark.triangle.fill", isError: true)
                }
                return
            }
            let folder = self.downloadsFolder.appendingPathComponent(Self.galleryFolderName(for: galleryId), isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

            self.downloadImages(images, into: folder, entryId: galleryId, existing: []) { stored in
                Task { @MainActor in
                    self.activeDownloads.removeValue(forKey: galleryId)
                    guard !stored.isEmpty else {
                        try? FileManager.default.removeItem(at: folder)
                        self.notifyDownload(tr("error_download"), icon: "exclamationmark.triangle.fill", isError: true)
                        return
                    }
                    let entry = DownloadedGallery(
                        id: galleryId,
                        title: gallery.title,
                        studioName: gallery.studio?.name,
                        performerNames: (gallery.performers ?? []).map(\.name),
                        downloadDate: Date(),
                        localCoverPath: stored.first?.thumbnailPath ?? stored.first?.localPath,
                        images: stored,
                        isSingleImage: false,
                        sourceKind: DownloadedGallery.Kind.gallery.rawValue,
                        serverImageCount: total
                    )
                    self.galleryDownloads.append(entry)
                    self.saveGalleryMetadata()
                    self.notifyDownload(tr("downloaded_arg_image_s", stored.count), icon: "checkmark.circle.fill")
                }
            }
        }
    }

    /// Downloads the newest images carrying a tag. Stored like a gallery, but flagged as `.tag`
    /// so Downloads can list it separately.
    func downloadTagImages(tagId: String, tagName: String, limit: Int?) {
        guard requireDownloadEntitlement() else { return }
        let entryId = "tag-" + tagId
        guard !isGalleryDownloaded(id: entryId), activeDownloads[entryId] == nil else { return }

        activeDownloads[entryId] = ActiveDownload(id: entryId, title: tagName, progress: 0.02, totalSize: 0, downloadedSize: 0)

        fetchTagImagesForDownload(tagId: tagId, limit: limit) { [weak self] images, total in
            guard let self else { return }
            guard !images.isEmpty else {
                Task { @MainActor in
                    self.activeDownloads.removeValue(forKey: entryId)
                    self.notifyDownload(tr("empty_images_for_this_tag"), icon: "exclamationmark.triangle.fill", isError: true)
                }
                return
            }
            let folder = self.downloadsFolder.appendingPathComponent(Self.galleryFolderName(for: entryId), isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

            self.downloadImages(images, into: folder, entryId: entryId, existing: []) { stored in
                Task { @MainActor in
                    self.activeDownloads.removeValue(forKey: entryId)
                    guard !stored.isEmpty else {
                        try? FileManager.default.removeItem(at: folder)
                        self.notifyDownload(tr("error_download"), icon: "exclamationmark.triangle.fill", isError: true)
                        return
                    }
                    let entry = DownloadedGallery(
                        id: entryId,
                        title: tagName,
                        studioName: nil,
                        performerNames: [],
                        downloadDate: Date(),
                        localCoverPath: stored.first?.thumbnailPath ?? stored.first?.localPath,
                        images: stored,
                        isSingleImage: false,
                        sourceKind: DownloadedGallery.Kind.tag.rawValue,
                        serverImageCount: total
                    )
                    self.galleryDownloads.append(entry)
                    self.saveGalleryMetadata()
                    self.notifyDownload(tr("downloaded_arg_image_s", stored.count), icon: "checkmark.circle.fill")
                }
            }
        }
    }

    /// Sync for a downloaded tag — same "only what is new" rule as galleries.
    func syncTagImages(entryId: String, limit: Int? = nil) {
        guard requireDownloadEntitlement() else { return }
        guard let existing = downloadedGallery(id: entryId), existing.resolvedKind == .tag else { return }
        guard activeDownloads[entryId] == nil else { return }
        let tagId = String(entryId.dropFirst("tag-".count))

        activeDownloads[entryId] = ActiveDownload(id: entryId, title: existing.displayTitle, progress: 0.02, totalSize: 0, downloadedSize: 0)
        let knownIds = Set(existing.images.map(\.id))

        fetchTagImagesForDownload(tagId: tagId, limit: limit) { [weak self] images, total in
            guard let self else { return }
            let fresh = images.filter { !knownIds.contains($0.id) }
            guard !fresh.isEmpty else {
                Task { @MainActor in
                    self.activeDownloads.removeValue(forKey: entryId)
                    if let index = self.galleryDownloads.firstIndex(where: { $0.id == entryId }) {
                        self.galleryDownloads[index].serverImageCount = total
                        self.saveGalleryMetadata()
                    }
                    self.notifyDownload(tr("already_up_to_date"), icon: "checkmark.circle")
                }
                return
            }
            let folder = self.downloadsFolder.appendingPathComponent(Self.galleryFolderName(for: entryId), isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

            self.downloadImages(fresh, into: folder, entryId: entryId, existing: existing.images) { stored in
                Task { @MainActor in
                    self.activeDownloads.removeValue(forKey: entryId)
                    guard let index = self.galleryDownloads.firstIndex(where: { $0.id == entryId }) else { return }
                    self.galleryDownloads[index].images = stored + self.galleryDownloads[index].images
                    self.galleryDownloads[index].downloadDate = Date()
                    self.galleryDownloads[index].serverImageCount = total
                    self.saveGalleryMetadata()
                    self.notifyDownload(tr("added_arg_new_image_s", stored.count), icon: "checkmark.circle.fill")
                }
            }
        }
    }

    /// Downloads (or tops up) the newest images matching a saved image filter. The entry id is
    /// derived from the filter, so running the same job again only adds what is new.
    func downloadFilterImages(filterId: String, filterName: String, imageFilter: [String: Any], limit: Int?) {
        guard requireDownloadEntitlement() else { return }
        let entryId = "filter-" + filterId
        guard activeDownloads[entryId] == nil else { return }
        let existing = downloadedGallery(id: entryId)
        let knownIds = Set(existing?.images.map(\.id) ?? [])

        activeDownloads[entryId] = ActiveDownload(id: entryId, title: filterName, progress: 0.02, totalSize: 0, downloadedSize: 0)

        fetchImagesForDownload(imageFilter: imageFilter, limit: limit) { [weak self] images, total in
            guard let self else { return }
            let fresh = images.filter { !knownIds.contains($0.id) }
            guard !fresh.isEmpty else {
                Task { @MainActor in
                    self.activeDownloads.removeValue(forKey: entryId)
                    self.notifyDownload(images.isEmpty ? tr("empty_images_for_this_filter") : tr("already_up_to_date"), icon: "checkmark.circle")
                }
                return
            }
            let folder = self.downloadsFolder.appendingPathComponent(Self.galleryFolderName(for: entryId), isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

            self.downloadImages(fresh, into: folder, entryId: entryId, existing: existing?.images ?? []) { stored in
                Task { @MainActor in
                    self.activeDownloads.removeValue(forKey: entryId)
                    guard !stored.isEmpty else {
                        if existing == nil { try? FileManager.default.removeItem(at: folder) }
                        self.notifyDownload(tr("error_download"), icon: "exclamationmark.triangle.fill", isError: true)
                        return
                    }
                    if let index = self.galleryDownloads.firstIndex(where: { $0.id == entryId }) {
                        self.galleryDownloads[index].images = stored + self.galleryDownloads[index].images
                        self.galleryDownloads[index].downloadDate = Date()
                        self.galleryDownloads[index].serverImageCount = total
                    } else {
                        self.galleryDownloads.insert(
                            DownloadedGallery(
                                id: entryId,
                                title: filterName,
                                studioName: nil,
                                performerNames: [],
                                downloadDate: Date(),
                                localCoverPath: stored.first?.localPath,
                                images: stored,
                                isSingleImage: false,
                                sourceKind: DownloadedGallery.Kind.tag.rawValue,
                                serverImageCount: total
                            ),
                            at: 0
                        )
                    }
                    self.saveGalleryMetadata()
                    self.notifyDownload(tr("added_arg_image_s_from", stored.count, filterName), icon: "checkmark.circle.fill")
                }
            }
        }
    }

    /// Newest-first images for any `image_filter`, paged like the tag variant.
    private func fetchImagesForDownload(
        imageFilter: [String: Any],
        limit: Int?,
        completion: @escaping ([StashImage], Int) -> Void
    ) {
        Task {
            let query = GraphQLQueries.queryWithFragments("findImages")
            var collected: [StashImage] = []
            var total = 0
            var page = 1
            let perPage = min(limit ?? 200, 200)
            while true {
                var variables: [String: Any] = [
                    "filter": ["page": page, "per_page": perPage, "sort": "date", "direction": "DESC"]
                ]
                if !imageFilter.isEmpty { variables["image_filter"] = imageFilter }
                do {
                    let response: GalleryImagesResponse = try await GraphQLClient.shared.execute(
                        query: query,
                        variables: variables
                    )
                    let images = response.data?.findImages.images ?? []
                    total = response.data?.findImages.count ?? total
                    collected.append(contentsOf: images)
                    if let limit, collected.count >= limit {
                        collected = Array(collected.prefix(limit))
                        break
                    }
                    if images.count < perPage || collected.count >= total { break }
                    page += 1
                    if page > 50 { break }
                } catch {
                    AppLog.error("📥 Filter image fetch failed: \(error)")
                    break
                }
            }
            completion(collected, total)
        }
    }

    /// Newest-first images for a tag, paged like the gallery variant.
    private func fetchTagImagesForDownload(
        tagId: String,
        limit: Int?,
        completion: @escaping ([StashImage], Int) -> Void
    ) {
        Task {
            let query = GraphQLQueries.queryWithFragments("findImages")
            var collected: [StashImage] = []
            var total = 0
            var page = 1
            let perPage = min(limit ?? 200, 200)
            while true {
                let variables: [String: Any] = [
                    "filter": ["page": page, "per_page": perPage, "sort": "date", "direction": "DESC"],
                    "image_filter": ["tags": ["value": [tagId], "modifier": "INCLUDES", "depth": 0]]
                ]
                do {
                    let response: GalleryImagesResponse = try await GraphQLClient.shared.execute(
                        query: query,
                        variables: variables
                    )
                    let images = response.data?.findImages.images ?? []
                    total = response.data?.findImages.count ?? total
                    collected.append(contentsOf: images)
                    if let limit, collected.count >= limit {
                        collected = Array(collected.prefix(limit))
                        break
                    }
                    if images.count < perPage || collected.count >= total { break }
                    page += 1
                    if page > 50 { break }
                } catch {
                    AppLog.error("📥 Tag image fetch failed: \(error)")
                    break
                }
            }
            completion(collected, total)
        }
    }

    /// Fetches the newest images of an already downloaded gallery and stores the ones that are new.
    func syncGallery(id: String, limit: Int? = nil) {
        guard requireDownloadEntitlement() else { return }
        guard let existing = downloadedGallery(id: id), !existing.isSingleImage else { return }
        guard activeDownloads[id] == nil else { return }

        activeDownloads[id] = ActiveDownload(id: id, title: existing.displayTitle, progress: 0.02, totalSize: 0, downloadedSize: 0)
        let knownIds = Set(existing.images.map(\.id))

        fetchGalleryImagesForDownload(galleryId: id, limit: limit) { [weak self] images, total in
            guard let self else { return }
            let fresh = images.filter { !knownIds.contains($0.id) }
            guard !fresh.isEmpty else {
                Task { @MainActor in
                    self.activeDownloads.removeValue(forKey: id)
                    if let index = self.galleryDownloads.firstIndex(where: { $0.id == id }) {
                        self.galleryDownloads[index].serverImageCount = total
                        self.saveGalleryMetadata()
                    }
                    self.notifyDownload(tr("already_up_to_date"), icon: "checkmark.circle")
                }
                return
            }
            let folder = self.downloadsFolder.appendingPathComponent(Self.galleryFolderName(for: id), isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

            self.downloadImages(fresh, into: folder, entryId: id, existing: existing.images) { stored in
                Task { @MainActor in
                    self.activeDownloads.removeValue(forKey: id)
                    guard let index = self.galleryDownloads.firstIndex(where: { $0.id == id }) else { return }
                    // Newest first, matching the fetch order.
                    self.galleryDownloads[index].images = stored + self.galleryDownloads[index].images
                    self.galleryDownloads[index].downloadDate = Date()
                    self.galleryDownloads[index].serverImageCount = total
                    self.saveGalleryMetadata()
                    self.notifyDownload(tr("added_arg_new_image_s", stored.count), icon: "checkmark.circle.fill")
                }
            }
        }
    }

    // MARK: - Title backfill

    private var titleBackfillRunning = false
    private var titleBackfillDone = false

    private struct ImageTitlesResponse: Decodable {
        struct Payload: Decodable { let findImages: Images }
        struct Images: Decodable { let images: [Item] }
        struct File: Decodable { let path: String?; let basename: String? }
        struct Item: Decodable {
            let id: String
            let title: String?
            let created_at: String?
            let visual_files: [File]?
        }
        let data: Payload?
    }

    private static let imageTitlesQuery = """
    query DownloadImageTitles($ids: [ID!], $filter: FindFilterType) {
      findImages(ids: $ids, filter: $filter) {
        images { id title created_at visual_files { ... on BaseFile { path basename } } }
      }
    }
    """

    /// Images downloaded before the file-name fallback were stored with `title == nil` and showed
    /// "Untitled". Looks them up once per launch — matched by id AND `created_at`, so another
    /// active server can never rename them — and stores the file-name title. Offline it simply
    /// retries the next time a downloads screen appears.
    func backfillMissingImageTitles() {
        guard !titleBackfillDone, !titleBackfillRunning else { return }
        let missing = galleryDownloads.flatMap { entry in
            entry.images.filter {
                ($0.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty && $0.createdAt != nil
            }
        }
        guard !missing.isEmpty else {
            titleBackfillDone = true
            return
        }
        titleBackfillRunning = true
        var seen = Set<String>()
        let ids = missing.map(\.id).filter { seen.insert($0).inserted }

        Task { @MainActor in
            defer { self.titleBackfillRunning = false }
            var found: [String: (createdAt: String?, title: String)] = [:]
            var start = 0
            while start < ids.count {
                let chunk = Array(ids[start..<min(start + 200, ids.count)])
                start += 200
                do {
                    let response: ImageTitlesResponse = try await GraphQLClient.shared.execute(
                        query: Self.imageTitlesQuery,
                        variables: ["ids": chunk, "filter": ["per_page": -1]]
                    )
                    for item in response.data?.findImages.images ?? [] {
                        let file = item.visual_files?.first
                        if let title = DownloadedGalleryImage.fileTitle(title: item.title, basename: file?.basename, path: file?.path) {
                            found[item.id] = (item.created_at, title)
                        }
                    }
                } catch {
                    AppLog.debug("📥 Download title backfill failed: \(error)")
                    return
                }
            }
            // Done once every candidate resolved; a miss (e.g. another server active) retries later.
            self.titleBackfillDone = missing.allSatisfy { found[$0.id]?.createdAt == $0.createdAt }

            var changed = false
            for entryIndex in self.galleryDownloads.indices {
                var entry = self.galleryDownloads[entryIndex]
                var entryChanged = false
                for imageIndex in entry.images.indices {
                    let image = entry.images[imageIndex]
                    guard (image.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty,
                          let hit = found[image.id], hit.createdAt == image.createdAt else { continue }
                    entry.images[imageIndex].title = hit.title
                    entryChanged = true
                }
                guard entryChanged else { continue }
                if entry.isSingleImage, (entry.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty {
                    entry.title = entry.images.first?.title
                }
                self.galleryDownloads[entryIndex] = entry
                changed = true
            }
            if changed { self.saveGalleryMetadata() }
        }
    }

    /// Toasts are an iOS-only surface; tvOS has no `ToastManager`.
    private func notifyDownload(_ message: String, icon: String, isError: Bool = false) {
        #if !os(tvOS)
        ToastManager.shared.show(message, icon: icon, style: isError ? .error : .success)
        #else
        AppLog.debug("📥 \(message)")
        #endif
    }

    #if !os(tvOS)
    private func requireDownloadEntitlement() -> Bool {
        guard StashyPlusManager.isUnlockedNow else {
            ToastManager.shared.show(
                tr("hint_downloads_are_part_of_stashy"),
                icon: "sparkles",
                style: .error
            )
            return false
        }
        return true
    }
    #else
    private func requireDownloadEntitlement() -> Bool { true }
    #endif

    /// Newest-first page(s) of gallery images. `limit` nil = everything.
    private func fetchGalleryImagesForDownload(
        galleryId: String,
        limit: Int?,
        completion: @escaping ([StashImage], Int) -> Void
    ) {
        Task {
            let repo = GalleryRepository()
            var collected: [StashImage] = []
            var total = 0
            var page = 1
            let perPage = min(limit ?? 200, 200)
            while true {
                do {
                    let result = try await repo.fetchGalleryImages(
                        galleryId: galleryId,
                        page: page,
                        perPage: perPage,
                        sortBy: .dateDesc
                    )
                    total = result.total
                    collected.append(contentsOf: result.images)
                    if let limit, collected.count >= limit {
                        collected = Array(collected.prefix(limit))
                        break
                    }
                    if result.images.count < perPage || collected.count >= total { break }
                    page += 1
                    // Safety valve for very large galleries.
                    if page > 50 { break }
                } catch {
                    AppLog.error("📥 Gallery image fetch failed: \(error)")
                    break
                }
            }
            completion(collected, total)
        }
    }

    /// Downloads each image sequentially into `folder`. Sequential on purpose: a gallery can hold
    /// hundreds of files and parallel requests would swamp the Stash server.
    private func downloadImages(
        _ images: [StashImage],
        into folder: URL,
        entryId: String,
        existing: [DownloadedGalleryImage],
        completion: @escaping ([DownloadedGalleryImage]) -> Void
    ) {
        var stored: [DownloadedGalleryImage] = []
        let total = images.count

        func next(_ index: Int) {
            if cancelledEntries.contains(entryId) {
                cancelledEntries.remove(entryId)
                completion([])
                return
            }
            guard index < images.count else {
                completion(stored)
                return
            }
            let image = images[index]
            guard let remote = image.imageURL else {
                next(index + 1)
                return
            }
            let ext = (image.fileExtension?.lowercased()).flatMap { $0.isEmpty ? nil : $0 } ?? "jpg"
            let fileName = "\(image.id).\(ext)"
            let destination = folder.appendingPathComponent(fileName)
            let relativePath = Self.galleryFolderName(for: entryId) + "/" + fileName

            downloadFile(id: entryId + "_img_" + image.id, from: remote, to: destination) { _, written, _ in
                Task { @MainActor in
                    guard var active = self.activeDownloads[entryId] else { return }
                    active.speed = self.sampleSpeed(id: entryId, written: active.downloadedSize + written)
                    self.activeDownloads[entryId] = active
                }
            } completion: { success in
                // Thumbnail generation is async (AVAssetImageGenerator); the chain continues
                // once it is written so `stored` keeps its order.
                Task { @MainActor in
                    if success {
                        let thumbName = "\(image.id)_thumb.jpg"
                        let thumbDestination = folder.appendingPathComponent(thumbName)
                        let thumbRelative = await Self.makeThumbnail(
                            from: destination,
                            isVideo: image.isVideo,
                            to: thumbDestination
                        ) ? Self.galleryFolderName(for: entryId) + "/" + thumbName : nil

                        stored.append(DownloadedGalleryImage(
                            id: image.id,
                            localPath: relativePath,
                            title: image.downloadTitle,
                            createdAt: image.createdAt,
                            isVideo: image.isVideo,
                            thumbnailPath: thumbRelative,
                            performerNames: (image.performers ?? []).map(\.name),
                            tagNames: (image.tags ?? []).map(\.name)
                        ))
                    }
                    if var active = self.activeDownloads[entryId] {
                        active.progress = max(0.02, Double(index + 1) / Double(max(total, 1)))
                        active.completedUnits = index + 1
                        active.totalUnits = total
                        active.downloadedSize += (try? FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? Int64 ?? 0) ?? 0
                        self.activeDownloads[entryId] = active
                    }
                    next(index + 1)
                }
            }
        }
        next(0)
    }

    /// Local file of a finished download. The metadata path wins; the store's `video.*` lookup
    /// covers entries whose container changed underneath them.
    func getLocalVideoURL(for scene: DownloadedScene) -> URL {
        let fromMetadata = downloadsFolder.appendingPathComponent(scene.localVideoPath)
        if FileManager.default.fileExists(atPath: fromMetadata.path) { return fromMetadata }
        return LocalDownloadStore.videoURL(sceneID: scene.id) ?? fromMetadata
    }
    
    func getLocalThumbnailURL(for scene: DownloadedScene) -> URL {
        return downloadsFolder.appendingPathComponent(scene.localThumbnailPath)
    }
}

extension DownloadManager: URLSessionDownloadDelegate {
    /// Same certificate rule as browsing and playback (`StashTrustDelegate`): a self-signed
    /// certificate is accepted for local / private servers, everything else validates normally.
    /// Without it an HTTPS download from e.g. 192.168.x.x failed although the scene played.
    nonisolated func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        Self.handleServerTrust(challenge, completionHandler: completionHandler)
    }

    /// Background sessions can deliver the challenge per task instead of per session.
    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        Self.handleServerTrust(challenge, completionHandler: completionHandler)
    }

    nonisolated private static func handleServerTrust(
        _ challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              StashTrustDelegate.acceptsSelfSigned(host: challenge.protectionSpace.host) else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let (id, destination) = taskMap.get(downloadTask.taskIdentifier) else { return }

        // A 401 / 404 / 500 also "finishes" with a file: the error body. Stored as the video it
        // would count as downloaded and win over the server from then on.
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            AppLog.error("❌ DownloadManager: HTTP \(http.statusCode) for download \(id)")
            try? FileManager.default.removeItem(at: location)
            _ = taskMap.remove(downloadTask.taskIdentifier)
            Task { @MainActor in
                self.completionHandlers[id]?(false)
                self.progressHandlers.removeValue(forKey: id)
                self.completionHandlers.removeValue(forKey: id)
            }
            return
        }

        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try? FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: location, to: destination)
            
            // Success: Remove task from map and notify
            _ = taskMap.remove(downloadTask.taskIdentifier)
            
            Task { @MainActor in
                self.completionHandlers[id]?(true)
                self.progressHandlers.removeValue(forKey: id)
                self.completionHandlers.removeValue(forKey: id)
            }
        } catch {
            AppLog.error("❌ DownloadManager: Failed to move file: \(error)")
            // Failure: Remove task from map and notify
            _ = taskMap.remove(downloadTask.taskIdentifier)
            
            Task { @MainActor in
                self.completionHandlers[id]?(false)
                self.progressHandlers.removeValue(forKey: id)
                self.completionHandlers.removeValue(forKey: id)
            }
        }
    }
    
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let progress: Double
        if totalBytesExpectedToWrite > 0 {
            progress = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        } else {
            progress = 0.0
        }
        
        // Debug log moved to check if needed, but keeping logic clean first
        // AppLog.debug("📥 Download Progress: \(totalBytesWritten) / \(totalBytesExpectedToWrite) (...)")
        
        if let (id, _) = taskMap.get(downloadTask.taskIdentifier) {
            let isFinal = totalBytesExpectedToWrite > 0 && totalBytesWritten >= totalBytesExpectedToWrite
            let now = CFAbsoluteTimeGetCurrent()
            let deliver = progressThrottle.withLock { last -> Bool in
                if isFinal {
                    last.removeValue(forKey: id)
                    return true
                }
                if let t = last[id], now - t < 0.25 { return false }
                last[id] = now
                return true
            }
            guard deliver else { return }
            Task { @MainActor in
                self.progressHandlers[id]?(progress, totalBytesWritten, totalBytesExpectedToWrite)
            }
        }
    }
    
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let capturedError = error {
            AppLog.error("❌ DownloadManager: Task \(task.taskIdentifier) completed with error: \(capturedError)")
            
            if let (id, _) = taskMap.remove(task.taskIdentifier) {
                Task { @MainActor in
                    self.completionHandlers[id]?(false)
                    self.progressHandlers.removeValue(forKey: id)
                    self.completionHandlers.removeValue(forKey: id)
                }
            }
        }
    }
    
    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        #if os(iOS)
        Task { @MainActor in
            if let appDelegate = UIApplication.shared.delegate as? AppDelegate,
               let completionHandler = appDelegate.backgroundSessionCompletionHandler {
                appDelegate.backgroundSessionCompletionHandler = nil
                completionHandler()
            }
        }
        #endif
    }
}
#endif


// MARK: - Universal Search Async Methods

extension StashDBViewModel {
    
    func searchPerformersAsync(query: String, limit: Int = 5) async -> [Performer] {
        await withCheckedContinuation { continuation in
            let graphqlQuery = GraphQLQueries.queryWithFragments("findPerformers")
            
            let body: [String: Any] = [
                "query": graphqlQuery,
                "variables": [
                    "filter": [
                        "q": query,
                        "per_page": limit,
                        "page": 1,
                        "sort": "name",
                        "direction": "ASC"
                    ]
                ]
            ]
            
            guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
                  let bodyString = String(data: bodyData, encoding: .utf8) else {
                continuation.resume(returning: [])
                return
            }
            
            performGraphQLQuery(query: bodyString) { (response: PerformersResponse?) in
                continuation.resume(returning: response?.data?.findPerformers.performers ?? [])
            }
        }
    }
    
    func searchStudiosAsync(query: String, limit: Int = 5) async -> [Studio] {
        await withCheckedContinuation { continuation in
            let graphqlQuery = GraphQLQueries.queryWithFragments("findStudios")
            
            let body: [String: Any] = [
                "query": graphqlQuery,
                "variables": [
                    "filter": [
                        "q": query,
                        "per_page": limit,
                        "page": 1,
                        "sort": "name",
                        "direction": "ASC"
                    ]
                ]
            ]
            
            guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
                  let bodyString = String(data: bodyData, encoding: .utf8) else {
                continuation.resume(returning: [])
                return
            }
            
            performGraphQLQuery(query: bodyString) { (response: StudiosResponse?) in
                continuation.resume(returning: response?.data?.findStudios.studios ?? [])
            }
        }
    }
    
    func searchGroupsAsync(query: String, limit: Int = 5) async -> [StashGroup] {
        await withCheckedContinuation { continuation in
            let graphqlQuery = GraphQLQueries.queryWithFragments("findGroups")
            
            let body: [String: Any] = [
                "query": graphqlQuery,
                "variables": [
                    "filter": [
                        "q": query,
                        "per_page": limit,
                        "page": 1,
                        "sort": "name",
                        "direction": "ASC"
                    ]
                ]
            ]
            
            guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
                  let bodyString = String(data: bodyData, encoding: .utf8) else {
                continuation.resume(returning: [])
                return
            }
            
            performGraphQLQuery(query: bodyString) { (response: GroupsResponse?) in
                continuation.resume(returning: response?.data?.findGroups.groups ?? [])
            }
        }
    }
    
    func searchTagsAsync(query: String, limit: Int = 5) async -> [Tag] {
        await withCheckedContinuation { continuation in
            let graphqlQuery = GraphQLQueries.queryWithFragments("findTags")

            let body: [String: Any] = [
                "query": graphqlQuery,
                "variables": [
                    "filter": [
                        "q": query,
                        "per_page": limit,
                        "page": 1,
                        // Most-used first (same field as Tags catalog scene-count sort).
                        "sort": TagSortOption.sceneCountDesc.sortField,
                        "direction": TagSortOption.sceneCountDesc.direction
                    ]
                ]
            ]
            
            guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
                  let bodyString = String(data: bodyData, encoding: .utf8) else {
                continuation.resume(returning: [])
                return
            }
            
            performGraphQLQuery(query: bodyString) { (response: TagsResponse?) in
                continuation.resume(returning: response?.data?.findTags.tags ?? [])
            }
        }
    }
    
    /// Main search for scenes: Stash's `q` (title, details, path, …) plus a match on the studio
    /// code, which `q` does not cover. Exact code hits lead, then the `q` hits, then partial code hits.
    func searchScenesAsync(query: String, limit: Int = 5) async -> [Scene] {
        async let textHits = searchScenesByTextAsync(query: query, limit: limit)
        async let codeHits = searchScenesByCodeAsync(query: query, limit: limit)
        return Self.mergeSceneSearchResults(textHits: await textHits, codeHits: await codeHits, query: query, limit: limit)
    }

    /// Merges the `q` results with the studio-code results, without duplicates.
    nonisolated static func mergeSceneSearchResults(textHits: [Scene], codeHits: [SceneCodeSearchHit], query: String, limit: Int) -> [Scene] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let isExact: (SceneCodeSearchHit) -> Bool = {
            ($0.code ?? "").trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(needle) == .orderedSame
        }
        var seen = Set<String>()
        var merged: [Scene] = []
        let ordered = codeHits.filter(isExact).map(\.scene) + textHits + codeHits.filter { !isExact($0) }.map(\.scene)
        for scene in ordered where seen.insert(scene.id).inserted {
            merged.append(scene)
        }
        return Array(merged.prefix(limit))
    }

    /// Scenes whose studio code contains the query (`code` criterion, INCLUDES — Stash ≥ 0.18).
    func searchScenesByCodeAsync(query: String, limit: Int = 5) async -> [SceneCodeSearchHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return await withCheckedContinuation { continuation in
            let body: [String: Any] = [
                "query": GraphQLQueries.queryWithFragments("findScenesByCode"),
                "variables": [
                    "scene_filter": ["code": ["value": trimmed, "modifier": "INCLUDES"]],
                    "filter": [
                        "per_page": limit,
                        "page": 1,
                        "sort": "date",
                        "direction": "DESC"
                    ]
                ]
            ]
            guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
                  let bodyString = String(data: bodyData, encoding: .utf8) else {
                continuation.resume(returning: [])
                return
            }
            performGraphQLQuery(query: bodyString) { (response: SceneCodeSearchResponse?) in
                continuation.resume(returning: response?.data?.findScenes?.scenes ?? [])
            }
        }
    }

    private func searchScenesByTextAsync(query: String, limit: Int) async -> [Scene] {
        await withCheckedContinuation { continuation in
            let graphqlQuery = GraphQLQueries.queryWithFragments("findScenes")
            
            let body: [String: Any] = [
                "query": graphqlQuery,
                "variables": [
                    "filter": [
                        "q": query,
                        "per_page": limit,
                        "page": 1,
                        "sort": "date",
                        "direction": "DESC"
                    ]
                ]
            ]
            
            guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
                  let bodyString = String(data: bodyData, encoding: .utf8) else {
                continuation.resume(returning: [])
                return
            }
            
            performGraphQLQuery(query: bodyString) { (response: AltScenesResponse?) in
                continuation.resume(returning: response?.data?.findScenes?.scenes ?? [])
            }
        }
    }

    func searchImagesAsync(query: String, limit: Int = 5) async -> [StashImage] {
        await withCheckedContinuation { continuation in
            let graphqlQuery = GraphQLQueries.queryWithFragments("findImages")

            let body: [String: Any] = [
                "query": graphqlQuery,
                "variables": [
                    "filter": [
                        "q": query,
                        "per_page": limit,
                        "page": 1,
                        "sort": "date",
                        "direction": "DESC"
                    ]
                ]
            ]

            guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
                  let bodyString = String(data: bodyData, encoding: .utf8) else {
                continuation.resume(returning: [])
                return
            }

            performGraphQLQuery(query: bodyString) { (response: GalleryImagesResponse?) in
                continuation.resume(returning: response?.data?.findImages.images ?? [])
            }
        }
    }
    
    func searchGalleriesAsync(query: String, limit: Int = 5) async -> [Gallery] {
        await withCheckedContinuation { continuation in
            let graphqlQuery = GraphQLQueries.queryWithFragments("findGalleries")
            
            let body: [String: Any] = [
                "query": graphqlQuery,
                "variables": [
                    "filter": [
                        "q": query,
                        "per_page": limit,
                        "page": 1,
                        "sort": "date",
                        "direction": "DESC"
                    ]
                ]
            ]
            
            guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
                  let bodyString = String(data: bodyData, encoding: .utf8) else {
                continuation.resume(returning: [])
                return
            }
            
            performGraphQLQuery(query: bodyString) { (response: GalleriesResponse?) in
                continuation.resume(returning: response?.data?.findGalleries.galleries ?? [])
            }
        }
    }

    func searchMarkersAsync(query: String, limit: Int = 5) async -> [SceneMarker] {
        await withCheckedContinuation { continuation in
            let graphqlQuery = GraphQLQueries.queryWithFragments("findSceneMarkers")
            
            let body: [String: Any] = [
                "query": graphqlQuery,
                "variables": [
                    "filter": [
                        "q": query,
                        "per_page": limit,
                        "page": 1,
                        "sort": "title",
                        "direction": "ASC"
                    ]
                ]
            ]
            
            guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
                  let bodyString = String(data: bodyData, encoding: .utf8) else {
                continuation.resume(returning: [])
                return
            }
            
            performGraphQLQuery(query: bodyString) { (response: MarkersResponse?) in
                continuation.resume(returning: response?.data?.findSceneMarkers.scene_markers ?? [])
            }
        }
    }
    
}

#if !os(tvOS)
class HandyManager: ObservableObject {
    static let shared = HandyManager()

    @AppStorage("handy_connection_key") var connectionKey: String = ""
    @AppStorage("handy_public_url") var publicUrl: String = ""
    @AppStorage("handy_device_type") var deviceType: String = "The Handy" // "The Handy" or "Oh."
    /// HAMP: stroke range 0–100 (min position and max position, symmetric around 50)
    @AppStorage("handy_stroke_length") var strokeLength: Double = 100.0  // 0–100%
    /// HAMP: max velocity cap 0–100%
    @AppStorage("handy_max_velocity") var maxVelocity: Double = 100.0    // 0–100%
    /// HVP (Oh.): max amplitude cap 0–1
    @AppStorage("handy_max_amplitude") var maxAmplitude: Double = 1.0    // 0–1
    @AppStorage("handy_enabled") var isEnabled: Bool = false {
        didSet {
            if !isEnabled && isConnected {
                pause()
                isConnected = false
            }
        }
    }

    @Published var isConnected: Bool = false
    @Published var isStashSyncMode: Bool = false {
        didSet {
            if isStashSyncMode {
                isSyncing = false
                setupStashSync()
            } else {
                stashCancellable = nil
                // Send explicit stop before clearing state
                if isConnected {
                    if deviceType == "Oh." {
                        sendRequest(path: "/hvp/stop", method: "PUT") { _ in }
                    } else {
                        sendRequest(path: "/hamp/stop", method: "PUT") { _ in }
                    }
                }
                hampIsRunning = false
                if !isSyncing { stop() }
            }
        }
    }
    @Published var isSyncing: Bool = false
    @Published var isPlayingScript: Bool = false
    @Published var statusMessage: String = tr("not_configured")

    // API v3
    private let baseURL = "https://www.handyfeeling.com/api/handy-rest/v3"
    private let handyApiKey = "Wu8AA1nDwSJl_P_pQiCdQkOnjNQjLVBL"

    private var cancellables = Set<AnyCancellable>()
    private var stashCancellable: AnyCancellable?
    private var currentTask: URLSessionDataTask?
    private var lastAudioCommandTime: Date = .distantPast

    private init() {
        if !connectionKey.isEmpty { checkConnection() }
    }

    // MARK: - StashSync (video-reactive mode)

    private func setupStashSync() {
        let modeStr = deviceType == "Oh." ? "HVP" : "HAMP"
        AppLog.debug("📲 Handy v3: setupStashSync() — starting \(modeStr)")
        // Put device in HAMP/HVP mode (mode2 = 0) then start motion
        sendRequest(path: "/mode2", method: "PUT", params: ["mode": 0]) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let data):
                let body = String(data: data, encoding: .utf8) ?? "(empty)"
                AppLog.debug("📲 Handy /mode2 response: \(body)")
            case .failure(let e):
                AppLog.error("❌ Handy /mode2 failed: \(e.localizedDescription)")
            }
            if self.deviceType == "Oh." {
                self.sendRequest(path: "/hvp/start", method: "PUT") { r in
                    if case .success(let d) = r { AppLog.debug("📲 Handy /hvp/start: \(String(data: d, encoding: .utf8) ?? "")") }
                    else if case .failure(let e) = r { AppLog.error("❌ Handy /hvp/start failed: \(e)") }
                }
            } else {
                // Set stroke range before starting
                let halfStroke = self.strokeLength / 2.0
                let slideMin = max(0, 50.0 - halfStroke)
                let slideMax = min(100, 50.0 + halfStroke)
                self.sendRequest(path: "/hamp/slide", method: "PUT", params: ["min": slideMin, "max": slideMax]) { _ in }
                self.sendRequest(path: "/hamp/start", method: "PUT") { r in
                    if case .success(let d) = r { AppLog.debug("📲 Handy /hamp/start: \(String(data: d, encoding: .utf8) ?? "")") }
                    else if case .failure(let e) = r { AppLog.error("❌ Handy /hamp/start failed: \(e)") }
                }
            }
        }

        #if !os(tvOS)
        stashCancellable = StashSyncManager.shared.currentIntensityPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] intensity in
                guard let self = self else { return }
                if !self.isStashSyncMode || !self.isConnected || !self.isEnabled {
                    if intensity > 0.05 {
                        AppLog.debug("📲 Handy StashSync BLOCKED — isStashSyncMode:\(self.isStashSyncMode) isConnected:\(self.isConnected) isEnabled:\(self.isEnabled) intensity:\(intensity)")
                    }
                    return
                }
                if Date().timeIntervalSince(self.lastAudioCommandTime) < 0.05 { return }
                self.setStashSyncVelocity(intensity)
                self.lastAudioCommandTime = Date()
            }
        #endif
    }

    private var hampIsRunning: Bool = false

    private func setStashSyncVelocity(_ intensity: Float) {
        if deviceType == "Oh." {
            if intensity <= 0.05 {
                sendRequest(path: "/hvp/stop", method: "PUT") { _ in }
            } else {
                let amplitude = Double(max(0.0, min(maxAmplitude, Double(intensity) * maxAmplitude)))
                sendRequest(path: "/hvp/state", method: "PUT", params: [
                    "amplitude": amplitude,
                    "frequency": 75,
                    "position": 50
                ]) { _ in }
            }
        } else {
            // HAMP: velocity scaled by maxVelocity cap
            let rawVelocity = Double(intensity) * (maxVelocity / 100.0)
            if intensity <= 0.05 {
                if hampIsRunning {
                    sendRequest(path: "/hamp/velocity", method: "PUT", params: ["velocity": 0.0]) { _ in }
                    sendRequest(path: "/hamp/stop", method: "PUT") { _ in }
                    hampIsRunning = false
                }
            } else {
                let velocity = max(0.01, min(maxVelocity / 100.0, rawVelocity))
                sendRequest(path: "/hamp/velocity", method: "PUT", params: ["velocity": velocity]) { _ in }
                if !hampIsRunning {
                    self.sendRequest(path: "/hamp/start", method: "PUT") { _ in }
                    self.hampIsRunning = true
                }
            }
        }
    }

    // MARK: - Connection

    func checkConnection(completion: ((Bool) -> Void)? = nil) {
        guard !connectionKey.isEmpty else {
            statusMessage = tr("empty_connection_key")
            isConnected = false
            completion?(false)
            return
        }

        sendRequest(path: "/connected") { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .success(let data):
                    if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let resultObj = json["result"] as? [String: Any],
                       let connected = resultObj["connected"] as? Bool {
                        self.isConnected = connected
                        self.statusMessage = connected ? tr("connected") : tr("device_offline")
                        AppLog.debug("📲 Handy v3: connected=\(connected)")
                        completion?(connected)
                    } else {
                        self.isConnected = false
                        self.statusMessage = tr("offline")
                        completion?(false)
                    }
                case .failure(let error):
                    self.isConnected = false
                    self.statusMessage = tr("offline")
                    AppLog.error("❌ Handy v3: checkConnection failed: \(error.localizedDescription)")
                    completion?(false)
                }
            }
        }
    }

    // MARK: - Funscript / HSSP

    func setupScene(funscriptURL: URL, at seconds: Double? = nil) {
        #if DEBUG
        AppLog.debug("📲 Handy v3: setupScene \(redactedURLString(funscriptURL))")
        #endif
        isStashSyncMode = false

        guard isConnected else {
            checkConnection { [weak self] connected in
                if connected { self?.setupScene(funscriptURL: funscriptURL, at: seconds) }
                else { DispatchQueue.main.async { self?.statusMessage = tr("action_connect_device_first") } }
            }
            return
        }

        isSyncing = false
        // Always download with ApiKey header and upload to Handy Cloud.
        // Never send Stash URLs (especially with ?apikey=) to handyfeeling.com.
        statusMessage = tr("uploading_script_menu")
        uploadToHandyCloud(sourceUrl: funscriptURL) { [weak self] publicUrl in
            if let publicUrl = publicUrl {
                self?.executeHSSPSetup(url: publicUrl, at: seconds)
            } else {
                DispatchQueue.main.async { self?.statusMessage = tr("error_upload") }
            }
        }
    }

    private func executeHSSPSetup(url: URL, at seconds: Double?) {
        #if DEBUG
        AppLog.debug("📲 Handy v3: HSSP setup → \(redactedURLString(url))")
        #endif
        sendRequest(path: "/mode2", method: "PUT", params: ["mode": 1]) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .failure:
                DispatchQueue.main.async { self.statusMessage = tr("mode_error") }
                return
            case .success:
                self.sendRequest(path: "/hssp/setup", method: "PUT", params: ["url": url.absoluteString, "timeout": 5000]) { [weak self] result in
                    guard let self = self else { return }
                    DispatchQueue.main.async {
                        switch result {
                        case .success(let data):
                            #if DEBUG
                            if let str = String(data: data, encoding: .utf8) {
                                AppLog.debug("📲 Handy v3: HSSP setup response: \(str)")
                            }
                            #endif
                            self.isSyncing = true
                            self.statusMessage = tr("synced_and_ready")
                            #if DEBUG
                            AppLog.debug("✅ Handy v3: HSSP setup successful")
                            #endif
                            if let seconds = seconds { self.play(at: seconds) }
                        case .failure(let error):
                            self.statusMessage = tr("error_sync")
                            #if DEBUG
                            AppLog.error("❌ Handy v3: HSSP setup failed: \(error.localizedDescription)")
                            #endif
                        }
                    }
                }
            }
        }
    }

    /// Downloads funscript with ApiKey header (never relies on query secrets for third-party handoff).
    private func authenticatedFunscriptRequest(from url: URL) -> URLRequest {
        authenticatedStashRequest(for: url)
    }

    private func uploadToHandyCloud(sourceUrl: URL, completion: @escaping (URL?) -> Void) {
        #if DEBUG
        AppLog.debug("📲 Handy v3 Bridge: downloading \(redactedURLString(sourceUrl))...")
        #endif
        let request = authenticatedFunscriptRequest(from: sourceUrl)
        URLSession.shared.dataTask(with: request) { data, response, error in
            guard let data = data, error == nil else {
                #if DEBUG
                let errMsg = error?.localizedDescription ?? "no data"
                AppLog.error("❌ Handy v3 Bridge: download failed: \(errMsg)")
                #endif
                completion(nil)
                return
            }
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                #if DEBUG
                AppLog.error("❌ Handy v3 Bridge: download HTTP \(http.statusCode)")
                #endif
                completion(nil)
                return
            }
            let boundary = "Boundary-\(UUID().uuidString)"
            var uploadRequest = URLRequest(url: URL(string: "https://www.handyfeeling.com/api/sync/upload")!)
            uploadRequest.httpMethod = "POST"
            uploadRequest.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            var body = Data()
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"syncFile\"; filename=\"script.funscript\"\r\n".data(using: .utf8)!)
            body.append("Content-Type: application/json\r\n\r\n".data(using: .utf8)!)
            body.append(data)
            body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
            uploadRequest.httpBody = body
            URLSession.shared.dataTask(with: uploadRequest) { data, response, _ in
                guard let data = data,
                      (response as? HTTPURLResponse)?.statusCode == 200,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let urlStr = json["url"] as? String,
                      let remoteUrl = URL(string: urlStr) else {
                    #if DEBUG
                    AppLog.error("❌ Handy v3 Bridge: upload failed")
                    #endif
                    completion(nil)
                    return
                }
                completion(remoteUrl)
            }.resume()
        }.resume()
    }

    // MARK: - Playback Control

    func play(at seconds: Double) {
        isPlayingScript = true
        guard isConnected, isSyncing else { return }

        sendRequest(path: "/hssp/play", method: "PUT", params: [
            "startTime": Int(seconds * 1000),
            "serverTime": Int64(Date().timeIntervalSince1970 * 1000)
        ]) { result in
            switch result {
            case .success: AppLog.debug("✅ Handy v3: play acknowledged")
            case .failure(let e): AppLog.error("❌ Handy v3: play failed: \(e.localizedDescription)")
            }
        }
    }

    func pause() {
        isPlayingScript = false

        if isStashSyncMode {
            setStashSyncVelocity(0)
        }

        guard isConnected && isSyncing else { return }
        sendRequest(path: "/hssp/stop", method: "PUT") { result in
            if case .failure(let e) = result { AppLog.error("❌ Handy v3: pause failed: \(e.localizedDescription)") }
            else { AppLog.debug("✅ Handy v3: pause acknowledged") }
        }
    }

    func stop() {
        pause()
        isSyncing = false
    }

    // MARK: - Generic v3 Request

    private func sendRequest(path: String, method: String = "GET", params: [String: Any] = [:], completion: @escaping (Result<Data, Error>) -> Void = { _ in }) {
        guard !connectionKey.isEmpty else { return }

        if path == "/hvp/state" || path == "/hamp/velocity" {
            currentTask?.cancel()
        }

        var urlString = baseURL + path
        if method == "GET", !params.isEmpty, var comps = URLComponents(string: urlString) {
            comps.queryItems = params.map { URLQueryItem(name: $0.key, value: "\($0.value)") }
            urlString = comps.url?.absoluteString ?? urlString
        }

        guard let url = URL(string: urlString) else { return }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 7.0
        request.addValue(connectionKey, forHTTPHeaderField: "X-Connection-Key")
        request.addValue(handyApiKey, forHTTPHeaderField: "X-Api-Key")

        if method != "GET", !params.isEmpty {
            request.httpBody = try? JSONSerialization.data(withJSONObject: params)
            request.addValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let task = URLSession.shared.dataTask(with: request) { data, response, error in
            if let error = error {
                if (error as NSError).code == NSURLErrorCancelled { return }
                AppLog.error("❌ Handy v3: \(method) \(path) error: \(error.localizedDescription)")
                completion(.failure(error))
                return
            }
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                let msg = data.flatMap { String(data: $0, encoding: .utf8) } ?? "unknown"
                if path != "/hvp/state" && path != "/hamp/velocity" {
                    AppLog.error("❌ Handy v3: \(method) \(path) [\(http.statusCode)] \(msg)")
                }
                completion(.failure(NSError(domain: "HandyManager", code: http.statusCode,
                    userInfo: [NSLocalizedDescriptionKey: msg])))
                return
            }
            completion(.success(data ?? Data()))
        }

        if path == "/hvp/state" || path == "/hamp/velocity" { currentTask = task }
        task.resume()
    }
}

class ButtplugManager: ObservableObject {
    static let shared = ButtplugManager()
    
    @AppStorage("intiface_server_address") var serverAddress: String = "ws://127.0.0.1:12345"
    @AppStorage("intiface_enabled") var isEnabled: Bool = false {
        didSet {
            if !isEnabled && isConnected {
                disconnect()
            }
        }
    }
    @Published var isConnected: Bool = false
    @Published var isScanning: Bool = false
    @Published var statusMessage: String = tr("not_connected")
    @Published var devices: [ButtplugDevice] = []
    
    private var webSocket: URLSessionWebSocketTask?
    private var messageId: Int = 1
    
    @Published var isStashSyncMode: Bool = false {
        didSet {
            if isStashSyncMode {
                isSyncing = false
                setupStashSync()
            } else {
                stashCancellable = nil
                // Only stop if we are not switching to Funscript (isSyncing) mode
                if !isSyncing {
                    stopAllDevices()
                }
            }
        }
    }
    private var stashCancellable: AnyCancellable?
    private var lastAudioCommandTime: Date = .distantPast
    
    // Funscript Sync
    private var currentScript: Funscript?
    private var syncTimer: CADisplayLink?
    private var lastPlaybackTime: Double = 0
    private var playStartUptime: TimeInterval = 0
    private var playStartPosition: Double = 0
    private var lastCommandSentAt: Double = 0
    @Published var isPlayingScript: Bool = false
    @Published var isSyncing: Bool = false
    
    private init() {
        // Optional: Auto-connect if desirable
    }
    
    
    private func setupStashSync() {
        AppLog.debug("📱 Buttplug: setupStashSync() initiated")
        #if !os(tvOS)
        stashCancellable = StashSyncManager.shared.currentIntensityPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] intensity in
                guard let self = self, self.isStashSyncMode, self.isConnected, self.isEnabled, !self.devices.isEmpty else { return }
                
                if Date().timeIntervalSince(self.lastAudioCommandTime) < 0.05 { return }
                
                if intensity > 0.05 {
                    self.sendMovement(position: Double(intensity * 100), duration: 50)
                    self.lastAudioCommandTime = Date()
                } else if Date().timeIntervalSince(self.lastAudioCommandTime) > 0.3 {
                    self.stopAllDevices()
                    self.lastAudioCommandTime = Date()
                }
            }
        #endif
    }
    
    func connect() {
        guard let url = URL(string: serverAddress) else {
            statusMessage = tr("invalid_url")
            return
        }
        
        // Reset state
        DispatchQueue.main.async {
            self.isConnected = false
            self.devices.removeAll()
            self.statusMessage = tr("loading_connecting")
        }
        
        // Cancel a previous socket so its callbacks don't pile up on the new one
        webSocket?.cancel(with: .goingAway, reason: nil)
        
        let request = URLRequest(url: url)
        let task = URLSession.shared.webSocketTask(with: request)
        webSocket = task
        task.resume()
        
        sendHandshake()
        receiveMessage(on: task)
    }
    
    func disconnect() {
        webSocket?.cancel(with: .goingAway, reason: "User request".data(using: .utf8))
        webSocket = nil
        DispatchQueue.main.async {
            self.isConnected = false
            self.statusMessage = tr("disconnected")
            self.devices.removeAll()
        }
    }
    
    private func sendHandshake() {
        let handshake: [[String: Any]] = [
            ["RequestServerInfo": [
                "Id": getNextMessageId(),
                "ClientName": "Stashy",
                "MessageVersion": 3
            ]]
        ]
        sendMessage(handshake)
    }
    
    func startScanning() {
        sendMessage([["StartScanning": ["Id": getNextMessageId()]]])
        isScanning = true
    }
    
    private func getNextMessageId() -> Int {
        let id = messageId
        messageId += 1
        return id
    }
    
    private func sendMessage(_ message: [[String: Any]]) {
        guard let data = try? JSONSerialization.data(withJSONObject: message),
              let string = String(data: data, encoding: .utf8) else { return }
        
        webSocket?.send(.string(string)) { error in
            if let error = error {
                AppLog.error("❌ Buttplug: Send failed: \(error)")
                // Do not disconnect immediately on send failure to avoid UI flickering during sync
            }
        }
    }
    
    // MARK: - Funscript Sync Logic
    
    func setupScene(funscriptURL: URL, at seconds: Double? = nil) {
        isStashSyncMode = false // EXCLUSIVITY
        
        if !isConnected {
            connect()
            // We'll return and wait for connection, user can tap again or we could improve this later
            return
        }
        
        statusMessage = tr("loading_script")
        URLSession.shared.dataTask(with: authenticatedStashRequest(for: funscriptURL)) { [weak self] data, response, error in
            guard let self = self, let data = data else { return }
            
            do {
                let script = try JSONDecoder().decode(Funscript.self, from: data)
                DispatchQueue.main.async {
                    self.currentScript = script
                    self.isSyncing = true
                    self.isStashSyncMode = false // EXCLUSIVITY
                    self.statusMessage = tr("script_loaded")
                    AppLog.debug("✅ Buttplug: Loaded script with \(script.actions?.count ?? 0) actions")
                    if let seconds = seconds {
                        self.play(at: seconds)
                    }
                }
            } catch {
                AppLog.error("❌ Buttplug: Failed to parse Funscript: \(error)")
                DispatchQueue.main.async {
                    self.statusMessage = tr("error_script")
                }
            }
        }.resume()
    }
    
    func play(at seconds: Double) {
        isPlayingScript = true
        guard isConnected, (isSyncing || isStashSyncMode) else {
            AppLog.debug("📱 Buttplug: Play ignored - Connected: \(isConnected), Mode: \(isSyncing ? "Sync" : "Stash")")
            return
        }
        
        if isSyncing, currentScript != nil {
            lastPlaybackTime = seconds
            playStartPosition = seconds
            playStartUptime = ProcessInfo.processInfo.systemUptime
            lastCommandSentAt = 0
            
            syncTimer?.invalidate()
            syncTimer = makeDisplayLink(target: self, selector: #selector(updateSync))
            syncTimer?.add(to: .main, forMode: .common)
        }
    }
    
    func pause() {
        isPlayingScript = false
        syncTimer?.invalidate()
        syncTimer = nil
        stopAllDevices()
    }
    
    func stopAllDevices() {
        guard isConnected else { return }
        sendMessage([["StopAllDevices": ["Id": getNextMessageId()]]])
    }
    
    func stop() {
        pause()
        isSyncing = false
        currentScript = nil
    }
    
    @objc private func updateSync() {
        guard isPlayingScript, let script = currentScript, let actions = script.actions, !actions.isEmpty else { return }
        
        // Playback time follows real elapsed time since play(at:), independent of the display refresh rate.
        lastPlaybackTime = playStartPosition + (ProcessInfo.processInfo.systemUptime - playStartUptime)
        
        let currentMs = Int(lastPlaybackTime * 1000)
        
        // Find the index of the next action after currentMs
        // Simplified search:
        guard let nextIndex = actions.firstIndex(where: { $0.at > currentMs }) else {
            // End of script reached
            pause()
            return
        }
        
        // Only send a new command if we haven't sent one for this segment yet
        // A segment is defined by its target time 'at'
        let nextAction = actions[nextIndex]
        if Double(nextAction.at) != lastCommandSentAt {
            
            // Calculate duration from NOW to the next point
            let duration = nextAction.at - currentMs
            if duration > 0 {
                AppLog.debug("🎬 Buttplug Sync: Target \(nextAction.pos)% in \(duration)ms (Index: \(nextIndex))")
                sendMovement(position: Double(nextAction.pos), duration: duration)
                lastCommandSentAt = Double(nextAction.at)
            }
        }
    }
    
    private func sendMovement(position: Double, duration: Int) {
        guard isConnected else { return }
        if devices.isEmpty { return }
        
        var messages: [[String: Any]] = []
        for device in devices {
            // Filter LoveSpouse devices from Buttplug if native is handling them or they are deactivated
            if device.name.lowercased().contains("lovespouse") {
                if isStashSyncMode {
                    // In StashSync mode, check if LoveSpouse card button is ON
                    if !LoveSpouseManager.shared.isStashSyncMode { continue }
                } else {
                    // In Funscript mode, check if LoveSpouse global toggle is ON
                    if !LoveSpouseManager.shared.isEnabled { continue }
                }
            }
            
            if device.supportsLinear {
                messages.append([
                    "LinearCmd": [
                        "Id": getNextMessageId(),
                        "DeviceIndex": device.id,
                        "Vectors": [["Index": 0, "Duration": duration, "Position": position / 100.0]]
                    ]
                ])
            }
            if device.supportsScalar {
                messages.append([
                    "ScalarCmd": [
                        "Id": getNextMessageId(),
                        "DeviceIndex": device.id,
                        "Scalars": [["Index": 0, "Scalar": position / 100.0, "ActuatorType": "Vibrate"]]
                    ]
                ])
            }
        }
        
        if !messages.isEmpty {
            sendMessage(messages)
        }
    }
    
    private func receiveMessage(on task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self = self, self.webSocket === task else { return }
            switch result {
            case .success(let message):
                switch message {
                case .string(let text):
                    self.handleMessage(text)
                default: break
                }
                self.receiveMessage(on: task)
            case .failure(let error):
                AppLog.error("❌ Buttplug: Receive failed: \(error)")
                DispatchQueue.main.async {
                    self.isConnected = false
                    self.statusMessage = tr("offline")
                }
            }
        }
    }
    
    private func handleMessage(_ text: String) {
        guard let data = text.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return }
        
        for dict in array {
            if let _ = dict["ServerInfo"] as? [String: Any] {
                DispatchQueue.main.async {
                    self.isConnected = true
                    self.statusMessage = tr("connected")
                    self.startScanning()
                    self.requestDeviceList()
                }
            } else if let deviceAdded = dict["DeviceAdded"] as? [String: Any] {
                DispatchQueue.main.async {
                    if let id = deviceAdded["DeviceIndex"] as? Int,
                       let name = deviceAdded["DeviceName"] as? String,
                       let messages = deviceAdded["DeviceMessages"] as? [String: Any] {
                        if !self.devices.contains(where: { $0.id == id }) {
                            let supportsLinear = messages["LinearCmd"] != nil
                            let supportsScalar = messages["ScalarCmd"] != nil || messages["VibrateCmd"] != nil
                            self.devices.append(ButtplugDevice(id: id, name: name, supportsScalar: supportsScalar, supportsLinear: supportsLinear))
                            AppLog.debug("📱 Buttplug: Device Added: \(name) (Scalar: \(supportsScalar), Linear: \(supportsLinear))")
                        }
                    }
                }
            } else if let deviceRemoved = dict["DeviceRemoved"] as? [String: Any] {
                DispatchQueue.main.async {
                    if let id = deviceRemoved["DeviceIndex"] as? Int {
                        self.devices.removeAll(where: { $0.id == id })
                        AppLog.debug("📱 Buttplug: Device Removed (ID: \(id))")
                    }
                }
            } else if let deviceList = dict["DeviceList"] as? [String: Any],
                      let list = deviceList["Devices"] as? [[String: Any]] {
                DispatchQueue.main.async {
                    self.devices = list.compactMap { d -> ButtplugDevice? in
                        guard let id = d["DeviceIndex"] as? Int,
                              let name = d["DeviceName"] as? String,
                              let messages = d["DeviceMessages"] as? [String: Any] else { return nil }
                        let supportsLinear = messages["LinearCmd"] != nil
                        let supportsScalar = messages["ScalarCmd"] != nil || messages["VibrateCmd"] != nil
                        return ButtplugDevice(id: id, name: name, supportsScalar: supportsScalar, supportsLinear: supportsLinear)
                    }
                    AppLog.debug("📱 Buttplug: Found \(self.devices.count) devices")
                }
            } else if let _ = dict["Ok"] as? [String: Any] {
                // Acknowledgement
            } else if let error = dict["Error"] as? [String: Any] {
                AppLog.error("⚠️ Buttplug Error: \(error["ErrorMessage"] ?? "Unknown")")
            }
        }
    }
    
    func requestDeviceList() {
        sendMessage([["RequestDeviceList": ["Id": getNextMessageId()]]])
    }
    
    // Command sending logic will be added here
}

struct ButtplugDevice: Identifiable, Equatable {
    let id: Int
    let name: String
    let supportsScalar: Bool
    let supportsLinear: Bool
}

class LoveSpouseManager: NSObject, ObservableObject {
    static let shared = LoveSpouseManager()

    // MARK: - Published State
    @Published var isConnected: Bool = false
    @AppStorage("lovespouse_enabled") var isEnabled: Bool = false {
        didSet {
            if !isEnabled {
                stop()
            }
        }
    }
    /// Currently active program (0 = stopped, 1–3 = speeds, 4–9 = patterns)
    @Published var activeProgram: Int = 0 {
        didSet {
            // Ensure we never have an active program if disabled
            if !isEnabled && activeProgram != 0 {
                activeProgram = 0
            }
        }
    }
    @Published var isSyncing: Bool = false {
        didSet {
            if isSyncing {
                isConnected = true
            }
        }
    }
    @Published var statusMessage: String = tr("not_connected")
    @Published var isAdvertising: Bool = false
    
    @Published var isStashSyncMode: Bool = false {
        didSet {
            if isStashSyncMode {
                isSyncing = false
                setupStashSync()
            } else {
                stashCancellable = nil
                // Only stop if we are not switching to Funscript (isSyncing) mode
                if !isSyncing {
                    selectProgram(0)
                }
            }
        }
    }
    private var stashCancellable: AnyCancellable?
    private var lastAudioCommandTime: Date = .distantPast

    // MARK: - Funscript Sync
    private var currentScript: Funscript?
    private var syncTimer: CADisplayLink?
    private var lastPlaybackTime: Double = 0
    private var playStartUptime: TimeInterval = 0
    private var playStartPosition: Double = 0
    private var lastCommandSentAt: Double = 0
    @Published var isPlayingScript: Bool = false

    // MARK: - Private
    private var peripheralManager: CBPeripheralManager!
    private var burstTimer: Timer?
    private let bleQueue = DispatchQueue(label: "com.stashy.lovespouse", qos: .userInitiated)
    private var isAdvertisingActive = false
    
    
    private func setupStashSync() {
        AppLog.debug("📱 LoveSpouse: setupStashSync() initiated")
        #if !os(tvOS)
        stashCancellable = StashSyncManager.shared.currentIntensityPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] intensity in
                guard let self = self, self.isStashSyncMode, self.isConnected, self.isEnabled else { return }

                if Date().timeIntervalSince(self.lastAudioCommandTime) < 0.4 { return }
                
                if intensity > 0.05 {
                    self.setLevel(Double(intensity * 100))
                    self.lastAudioCommandTime = Date()
                } else if Date().timeIntervalSince(self.lastAudioCommandTime) > 0.8 {
                    self.selectProgram(0)
                    self.lastAudioCommandTime = Date()
                }
            }
        #endif
    }
    
    // Extracted UUID pairs [UUID5, UUID6] mapped to 0-9
    // Order based on binary sequence 0x6E down to 0x66 observed in PacketLogger
    private let commandUUIDs: [Int: (String, String)] = [
        0: ("9C6E", "0B3D"), // Stop
        1: ("156F", "0B2C"), // Speed 1
        2: ("8E6C", "0B1E"), // Speed 2
        3: ("076D", "0B0F"), // Speed 3
        4: ("B86A", "0B7B"), // Pattern 1 (Button 4)
        5: ("316B", "0B6A"), // Pattern 2 (Button 5)
        6: ("AA68", "0B58"), // Pattern 3 (Button 6)
        7: ("2369", "0B49"), // Pattern 4 (Button 7)
        8: ("D466", "0BB1"), // Pattern 5 (Button 8)
        9: ("5D67", "0BA0")  // Pattern 6 (Button 9)
    ]

    private override init() {
        super.init()
        peripheralManager = CBPeripheralManager(delegate: self, queue: bleQueue)
    }

    // MARK: - Funscript Integration

    func setupScene(funscriptURL: URL, at seconds: Double? = nil) {
        isStashSyncMode = false // EXCLUSIVITY
        guard isEnabled else { return }
        statusMessage = tr("loading_script")
        URLSession.shared.dataTask(with: authenticatedStashRequest(for: funscriptURL)) { [weak self] data, response, error in
            guard let self = self else { return }

            if let error = error {
                AppLog.error("❌ LoveSpouse: Network error fetching funscript: \(error)")
                DispatchQueue.main.async { self.statusMessage = tr("network_error") }
                return
            }

            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                AppLog.error("❌ LoveSpouse: Funscript fetch returned HTTP \(http.statusCode) for \(redactedURLString(funscriptURL))")
                DispatchQueue.main.async { self.statusMessage = tr("script_error_arg", http.statusCode) }
                return
            }

            guard let data = data, !data.isEmpty else {
                AppLog.error("❌ LoveSpouse: Funscript data empty for \(redactedURLString(funscriptURL))")
                DispatchQueue.main.async { self.statusMessage = tr("script_empty") }
                return
            }

            do {
                let script = try JSONDecoder().decode(Funscript.self, from: data)
                DispatchQueue.main.async {
                    self.currentScript = script
                    self.isSyncing = true
                    self.statusMessage = tr("script_loaded")
                    AppLog.debug("✅ LoveSpouse: Loaded script with \(script.actions?.count ?? 0) actions")
                    if let seconds = seconds {
                        self.play(at: seconds)
                    }
                }
            } catch {
                AppLog.error("❌ LoveSpouse: Failed to parse Funscript: \(error)")
                if let raw = String(data: data, encoding: .utf8)?.prefix(200) {
                    AppLog.error("❌ LoveSpouse: Raw response: \(raw)")
                }
                DispatchQueue.main.async { self.statusMessage = tr("error_script") }
            }
        }.resume()
    }

    func play(at seconds: Double) {
        isPlayingScript = true
        guard isConnected, (isSyncing || isStashSyncMode) else {
            AppLog.debug("📱 LoveSpouse: Play ignored - Connected: \(isConnected), Mode: \(isSyncing ? "Sync" : "Stash")")
            return
        }
        
        if isSyncing, currentScript != nil {
            lastPlaybackTime = seconds
            playStartPosition = seconds
            playStartUptime = ProcessInfo.processInfo.systemUptime
            lastCommandSentAt = 0
            
            syncTimer?.invalidate()
            syncTimer = makeDisplayLink(target: self, selector: #selector(updateSync))
            syncTimer?.add(to: .main, forMode: .common)
        }
    }
    
    func pause() {
        isPlayingScript = false
        syncTimer?.invalidate()
        syncTimer = nil
        selectProgram(0) // RESTORED: Ensure device stops physically when video pauses
    }
    
    func stop() {
        isPlayingScript = false
        syncTimer?.invalidate()
        syncTimer = nil
        isSyncing = false
        currentScript = nil
        stopAll()
    }

    @objc private func updateSync() {
        guard isEnabled, isPlayingScript, let script = currentScript, let actions = script.actions, !actions.isEmpty else { return }
        
        // Real elapsed time since play(at:), independent of the display refresh rate
        lastPlaybackTime = playStartPosition + (ProcessInfo.processInfo.systemUptime - playStartUptime)
        
        let currentMs = Int(lastPlaybackTime * 1000)
        
        // Find the index of the next action after currentMs
        guard let nextIndex = actions.firstIndex(where: { $0.at > currentMs }) else {
            // End of script reached
            pause()
            return
        }
        
        // Only send a new command if we haven't sent one for this segment yet
        let nextAction = actions[nextIndex]
        if Double(nextAction.at) != lastCommandSentAt {
            // Map 0-100 position to speed bucket
            setLevel(Double(nextAction.pos))
            lastCommandSentAt = Double(nextAction.at)
        }
    }

    // MARK: - Public API

    /// Direct program selection. Sends a 500ms burst.
    func selectProgram(_ index: Int, force: Bool = false) {
        guard isEnabled else { return }
        if !force && activeProgram == index && isAdvertisingActive {
            return
        }

        guard let uuids = commandUUIDs[index] else { return }
        
        DispatchQueue.main.async {
            self.activeProgram = index
            self.isConnected = true
        }
        
        NSLog("🔵 LoveSpouseManager: Selecting program \(index)")
        startBurst(u5: uuids.0, u6: uuids.1)
    }

    /// Helper for legacy level control (0-100)
    func setLevel(_ level: Double) {
        guard isEnabled else { return }
        let clamped = max(0, min(100, level))
        let targetProgram: Int
        
        if clamped == 0 {
            targetProgram = 0
        } else if clamped < 34 {
            targetProgram = 1
        } else if clamped < 67 {
            targetProgram = 2
        } else {
            targetProgram = 3
        }
        
        // Only send if the program bucket changed
        if targetProgram != activeProgram {
            selectProgram(targetProgram)
        }
    }

    func stopAll() {
        NSLog("🔵 LoveSpouseManager: Ultra-Aggressive Stop Sequence Start")
        isPlayingScript = false
        syncTimer?.invalidate()
        syncTimer = nil
        
        selectProgram(0, force: true) 
        
        // Repeated bursts over a longer period to ensure delivery
        // The toy might be busy or in a state where it missed the first pulse
        let delays = [0.2, 0.5, 1.0, 2.0, 4.0, 6.0, 8.0]
        for delay in delays {
            bleQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self = self, !self.isPlayingScript else { return }
                self.selectProgram(0, force: true)
            }
        }
    }

    func checkConnection(completion: @escaping (Bool) -> Void) {
        completion(peripheralManager.state == .poweredOn)
    }

    // MARK: - Private Burst Logic

    private var pendingBurst: DispatchWorkItem?

    private func startBurst(u5: String, u6: String) {
        bleQueue.async { [weak self] in
            guard let self = self, self.isEnabled else { return }
            
            self.pendingBurst?.cancel()

            DispatchQueue.main.async {
                self.burstTimer?.invalidate()
                self.burstTimer = nil
            }

            if self.isAdvertisingActive {
                self.peripheralManager.stopAdvertising()
                self.isAdvertisingActive = false
                DispatchQueue.main.async { self.isAdvertising = false }
            }

            let workItem = DispatchWorkItem { [weak self] in
                guard let self = self, !(self.pendingBurst?.isCancelled ?? true) else { return }

                let services: [CBUUID] = [
                    CBUUID(string: "08F9"),
                    CBUUID(string: "2349"),
                    CBUUID(string: "CBAE"),
                    CBUUID(string: "D1C1"),
                    CBUUID(string: u5),
                    CBUUID(string: u6),
                    // Constant Padding
                    CBUUID(string: "0D0C"), CBUUID(string: "0F0E"), CBUUID(string: "1110"),
                    CBUUID(string: "1312"), CBUUID(string: "1514"), CBUUID(string: "1716"),
                    CBUUID(string: "1918")
                ]

                self.peripheralManager.startAdvertising([CBAdvertisementDataServiceUUIDsKey: services])
                self.isAdvertisingActive = true
                DispatchQueue.main.async { self.isAdvertising = true }

                if self.activeProgram == 0 {
                    // For "Stop", we advertise for a much longer period (10s) to be safe
                    DispatchQueue.main.async {
                        self.burstTimer = Timer.scheduledTimer(withTimeInterval: 10.0, repeats: false) { [weak self] _ in
                            self?.bleQueue.async {
                                guard let self = self else { return }
                                if self.isAdvertisingActive && self.activeProgram == 0 {
                                    self.peripheralManager.stopAdvertising()
                                    self.isAdvertisingActive = false
                                    DispatchQueue.main.async { self.isAdvertising = false }
                                    NSLog("🔵 LoveSpouseManager: Ultra stop burst finished, radio off")
                                }
                            }
                        }
                    }
                } else {
                    NSLog("🔵 LoveSpouseManager: Continuous advertising on (Keep-Alive)")
                }
            }

            self.pendingBurst = workItem
            self.bleQueue.asyncAfter(deadline: .now() + 0.05, execute: workItem)
        }
    }
}

// MARK: - CBPeripheralManagerDelegate

extension LoveSpouseManager: CBPeripheralManagerDelegate {
    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        let isPoweredOn = (peripheral.state == .poweredOn)
        NSLog("🔵 LoveSpouseManager: BLE State – \(peripheral.state.rawValue)")
        
        DispatchQueue.main.async {
            self.isConnected = isPoweredOn
            self.statusMessage = isPoweredOn ? tr("ready") : tr("radio_off")
            
            if isPoweredOn && self.isEnabled {
                self.selectProgram(self.activeProgram)
            }
        }
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        if let error = error {
            NSLog("🔵 LoveSpouseManager: ADV Failed – \(error.localizedDescription)")
        }
    }
}

// MARK: - Funscript Models

struct Funscript: Codable {
    let actions: [FunscriptAction]?
    let inverted: Bool?
    let range: Int?
    let version: String?
}

struct FunscriptAction: Codable {
    let at: Int // Time in milliseconds
    let pos: Int // Position 0-100
}
#endif


// MARK: - Dashboard row store

/// Observable state of one dashboard row. Rows observe this instead of the whole
/// `StashDBViewModel`: with a dozen or more rows, every publish of the big view model
/// redrew every row (N rows × 3 publishes per load ⇒ O(N²) row bodies while the
/// dashboard was still loading), which showed up as stutter while scrolling.
@MainActor
final class HomeRowStore: ObservableObject {
    @Published var scenes: [Scene] = []
    @Published var performers: [Performer] = []
    @Published var studios: [Studio] = []
    @Published var galleries: [Gallery] = []
    /// `true` until the first load finishes, like the old `homeRowLoadingState[type] ?? true`.
    @Published var isLoading = true
    /// Custom filter rows only: the saved filter is gone from the server.
    @Published var missingFilter = false
    /// Set when a fetch completes; live patches do not touch it.
    var lastLoadedAt: Date?
    /// Custom filter rows only: what the loaded items were fetched for (`customHomeRowSignature`).
    var loadedSignature: String?

    var isEmpty: Bool {
        scenes.isEmpty && performers.isEmpty && studios.isEmpty && galleries.isEmpty
    }
}

/// Marker times of the scenes Feeds › Scenes loaded (`findScenesFeed`), for the dots on the
/// Feeds time bar. Kept by scene id rather than on `Scene`: its copy-constructors drop
/// feed-only fields, so a rating or O count would lose them.
nonisolated enum FeedsMarkerTimes {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var times: [String: [Double]] = [:]

    static func set(_ seconds: [Double], for sceneID: String) {
        lock.lock(); defer { lock.unlock() }
        times[sceneID] = seconds.sorted()
    }

    /// A marker just created in Feeds.
    static func add(_ seconds: Double, for sceneID: String) {
        lock.lock(); defer { lock.unlock() }
        // The sheet reports completion twice (created, then its still is ready).
        let known = times[sceneID] ?? []
        guard !known.contains(where: { abs($0 - seconds) < 0.001 }) else { return }
        times[sceneID] = (known + [seconds]).sorted()
    }

    /// A marker just deleted.
    static func remove(_ seconds: Double, for sceneID: String) {
        lock.lock(); defer { lock.unlock() }
        guard let known = times[sceneID], let index = known.firstIndex(where: { abs($0 - seconds) < 0.001 }) else { return }
        var updated = known
        updated.remove(at: index)
        times[sceneID] = updated
    }

    static func seconds(for sceneID: String) -> [Double] {
        lock.lock(); defer { lock.unlock() }
        return times[sceneID] ?? []
    }
}
