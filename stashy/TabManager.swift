//
//  TabManager.swift
//  stashy
//
import SwiftUI
import Combine

/// Catalog grid density for Galleries / Images (1 or 2 cards per row).
enum CatalogCardColumns: Int, CaseIterable, Codable, Hashable {
    case one = 1
    case two = 2

    var next: CatalogCardColumns { self == .one ? .two : .one }

    /// Icon for the *current* layout (tap toggles to the other).
    var toggleIcon: String {
        switch self {
        case .one: return "rectangle.grid.1x2"
        case .two: return "square.grid.2x2"
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .one: return tr("one_card_per_row")
        case .two: return tr("two_cards_per_row")
        }
    }

    var settingsLabel: String {
        switch self {
        case .one: return tr("per_row_one")
        case .two: return tr("per_row_two")
        }
    }

    /// 1/row → 16:9 · 2/row → 1:1
    var cardAspectRatio: CGFloat {
        switch self {
        case .one: return 16.0 / 9.0
        case .two: return 1.0
        }
    }

    /// Ideale Kartenbreite je Modus — 1/Reihe zeigt 16:9-Karten, 2/Reihe quadratische.
    /// Bewusst hier und nicht in `DesignTokens`: die Datei gehört nur zum iOS-Target.
    var idealCardWidth: CGFloat {
        switch self {
        case .one: return 480
        case .two: return 260
        }
    }

    /// Der Toggle wählt die Kartengröße; die Spaltenzahl ergibt sich aus der Breite.
    /// Auf dem iPhone bleibt es bei 1 bzw. 2, auf iPad/Querformat füllen die Karten die Fläche.
    /// `width == 0` (noch nicht gemessen) fällt auf den Toggle-Wert zurück.
    func gridItems(width: CGFloat, spacing: CGFloat = 12) -> [GridItem] {
        let count: Int
        if width > 0 {
            count = max(rawValue, min(rawValue * 3, Int((width / idealCardWidth).rounded())))
        } else {
            count = rawValue
        }
        return Array(repeating: GridItem(.flexible(), spacing: spacing), count: count)
    }
}

/// Independent persistence scopes for the 1/2-per-row toggle.
enum CatalogCardColumnScope: String, CaseIterable, Codable {
    case galleries
    case images
    /// Image grid inside an opened gallery (`ImagesView(gallery:)`).
    case openedGallery

    static func from(appTab: AppTab) -> CatalogCardColumnScope? {
        switch appTab {
        case .galleries: return .galleries
        case .images: return .images
        default: return nil
        }
    }
}

enum AppTab: String, CaseIterable, Codable, Identifiable {
    case dashboard
    case studios
    case performers
    case scenes
    case galleries
    case tags
    case media
    case catalogue
    case downloads
    case tools
    /// Paywall tab shown in place of Tools while stashy+ is locked (iOS).
    case stashyPlus
    case reels
    case search
    case settings
    case images
    case groups
    case markers
    case stashline
    case magazine

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dashboard: return tr("dashboard")
        case .studios: return tr("studios")
        case .performers: return tr("performers")
        case .scenes: return tr("scenes")
        case .galleries: return tr("galleries")
        case .images: return tr("images")
        case .tags: return tr("tags")
        case .media: return tr("media")
        case .catalogue: return tr("home")
        case .downloads: return tr("downloads")
        case .tools: return tr("tools")
        case .stashyPlus: return "stashy+"
        case .reels: return tr("feeds")
        case .search: return tr("search")
        case .settings: return tr("settings")
        case .groups: return tr("groups")
        case .markers: return tr("markers")
        case .stashline: return "StashLine"
        case .magazine: return tr("magazin")
        }
    }

    var icon: String {
        switch self {
        case .dashboard: return "house.fill"
        case .studios: return "building.2"
        case .performers: return "person.fill"
        case .scenes: return "film"
        case .galleries: return "photo.stack"
        case .images: return "photo"
        case .tags: return "tag"
        case .media: return "play.square.stack"
        case .catalogue: return "square.grid.2x2.fill"
        case .downloads: return "square.and.arrow.down"
        case .tools: return "cube.box"
        case .stashyPlus: return "sparkles"
        case .reels: return "play.rectangle.on.rectangle"
        case .search: return "magnifyingglass"
        case .settings: return "gear"
        case .groups: return "rectangle.stack.fill"
        case .markers: return "bookmark.fill"
        case .stashline: return "camera.fill"
        case .magazine: return "magazine.fill"
        }
    }
}

// MARK: - Detail View Configuration
enum DetailViewContext: String, CaseIterable, Codable, Identifiable {
    case performer = "performer_detail"
    case studio = "studio_detail"
    case tag = "tag_detail"
    case gallery = "gallery_detail"
    case group = "group_detail"
    
    var id: String { rawValue }

    /// Sort when none is stored: a group's scenes by their number in the group (as Stash does),
    /// every other page newest first.
    var defaultSceneSortRaw: String {
        self == .group
            ? StashDBViewModel.SceneSortOption.sceneNumberAsc.rawValue
            : StashDBViewModel.SceneSortOption.dateDesc.rawValue
    }
    
    var title: String {
        switch self {
        case .performer: return tr("performer_scenes")
        case .studio: return tr("studio_scenes")
        case .tag: return tr("tag_scenes")
        case .gallery: return tr("gallery_images")
        case .group: return tr("group_scenes")
        }
    }
    
    var icon: String {
        switch self {
        case .performer: return "person.fill"
        case .studio: return "building.fill"
        case .tag: return "tag.fill"
        case .gallery: return "photo.on.rectangle.angled"
        case .group: return "rectangle.stack.fill"
        }
    }

    /// Label used inside a catalog-tab settings card (e.g. Performers → Scenes Sort).
    var settingsRowTitle: String {
        switch self {
        case .gallery: return tr("images_sort")
        default: return tr("scenes_sort")
        }
    }
}

struct DetailViewConfig: Codable, Identifiable, Equatable {
    let id: DetailViewContext
    var defaultSortOption: String
    
    enum CodingKeys: String, CodingKey {
        case id
        case defaultSortOption = "sortOption"
    }
}

struct TabConfig: Codable, Identifiable, Equatable {
    let id: AppTab
    var isVisible: Bool
    var sortOrder: Int
    var defaultSortOption: String?
    var defaultFilterId: String?
    var defaultFilterName: String?
    var defaultMarkerFilterId: String?
    var defaultMarkerFilterName: String?
    var defaultClipFilterId: String?
    var defaultClipFilterName: String?
    var defaultPreviewFilterId: String?
    var defaultPreviewFilterName: String?
    /// Feeds › Verticals (stashy+): its own default scene filter; portrait is always added.
    var defaultVerticalFilterId: String?
    var defaultVerticalFilterName: String?

    enum CodingKeys: String, CodingKey {
        case id, isVisible, sortOrder, defaultFilterId, defaultFilterName, defaultMarkerFilterId, defaultMarkerFilterName, defaultClipFilterId, defaultClipFilterName, defaultPreviewFilterId, defaultPreviewFilterName, defaultVerticalFilterId, defaultVerticalFilterName
        case defaultSortOption = "sortOption"
    }
}

// MARK: - Home Row Configuration
struct HomeRowConfig: Codable, Identifiable, Equatable {
    let id: UUID
    var title: String
    var isEnabled: Bool
    var sortOrder: Int
    var type: HomeRowType
    /// Only for `.customFilter`: the entity kind (scenes / performers / studios / galleries)
    /// and the id of the saved Stash filter (per server, like the rows themselves).
    var filterMode: StashDBViewModel.FilterMode? = nil
    var filterId: String? = nil
    /// A custom row built from a sort instead of a saved filter: the raw value of the kind's
    /// sort option (`SceneSortOption`, `PerformerSortOption`, …). `filterId` is nil then.
    var sortRaw: String? = nil
    
    static func == (lhs: HomeRowConfig, rhs: HomeRowConfig) -> Bool {
        return lhs.id == rhs.id && 
               lhs.title == rhs.title && 
               lhs.isEnabled == rhs.isEnabled && 
               lhs.sortOrder == rhs.sortOrder && 
               lhs.type == rhs.type &&
               lhs.filterMode == rhs.filterMode &&
               lhs.filterId == rhs.filterId &&
               lhs.sortRaw == rhs.sortRaw
    }
}

/// Key of one Home row in the view model's row caches: custom rows are one per row id
/// (several can coexist), every other type exists once.
typealias HomeRowKey = String

/// What a Home row shows, which decides its cards.
enum HomeRowContentKind {
    case scenes, performers, studios, galleries, other
}

extension HomeRowConfig {
    var storeKey: HomeRowKey { type == .customFilter ? id.uuidString : type.rawValue }

    var contentKind: HomeRowContentKind {
        switch type {
        case .newPerformers, .performersHighestSceneCount, .performersHighestOCount, .performersHighestRating:
            return .performers
        case .newStudios, .studiosHighestSceneCount:
            return .studios
        case .newGalleries, .recentlyUpdatedGalleries, .galleriesHighestImageCount:
            return .galleries
        case .statistics, .channels:
            return .other
        case .customFilter:
            switch filterMode {
            case .performers: return .performers
            case .studios: return .studios
            case .galleries: return .galleries
            case .scenes: return .scenes
            default: return .other
            }
        default:
            return .scenes
        }
    }
}

enum HomeRowType: String, Codable {
    case lastPlayed
    case lastAdded3Min
    case newest3Min
    case mostViewed3Min
    case topCounter3Min
    case topRating3Min
    case random
    case statistics
    case newPerformers
    case performersHighestSceneCount
    case newStudios
    case studiosHighestSceneCount
    case newGalleries
    case recentlyUpdatedGalleries
    case performersHighestOCount
    case performersHighestRating
    case galleriesHighestImageCount
    case channels
    /// stashy+: "For You" — scenes picked from the user's own watch history.
    case recommendations
    /// stashy+: top played / O-Counted scenes not played for a while.
    case forgottenFavorites
    /// A row the user added from a saved Stash filter (`HomeRowConfig.filterMode` / `filterId`).
    case customFilter

    /// Shipped rows that a saved filter plus its sort can express. Stored configs keep
    /// decoding and an enabled one keeps working; once switched off it is dropped for good.
    var isRetired: Bool {
        switch self {
        case .newest3Min, .mostViewed3Min, .topCounter3Min, .topRating3Min,
             .performersHighestSceneCount, .studiosHighestSceneCount, .recentlyUpdatedGalleries,
             .performersHighestOCount, .performersHighestRating, .galleriesHighestImageCount:
            return true
        default:
            return false
        }
    }

    /// Rows that exist only with stashy+ (hidden from Home and Settings while locked).
    var requiresStashyPlus: Bool { self == .channels || self == .recommendations || self == .forgottenFavorites }
    
    /// Localization key of the default title (also used to recognise a stored default title).
    var defaultTitleKey: String {
        switch self {
        case .lastPlayed: return "scenes_last_played"
        case .lastAdded3Min: return "scenes_recently_added"
        case .newest3Min: return "scenes_new"
        case .mostViewed3Min: return "scenes_most_viewed"
        case .topCounter3Min: return "scenes_top_counter"
        case .topRating3Min: return "scenes_top_rated"
        case .random: return "scenes_random"
        case .statistics: return "statistics"
        case .newPerformers: return "performers_new"
        case .performersHighestSceneCount: return "performers_top"
        case .newStudios: return "studios_new"
        case .studiosHighestSceneCount: return "studios_top"
        case .newGalleries: return "galleries_new"
        case .recentlyUpdatedGalleries: return "galleries_recently_updated"
        case .performersHighestOCount: return "performers_counter"
        case .performersHighestRating: return "performers_rating"
        case .galleriesHighestImageCount: return "galleries_image_count"
        case .channels: return "channels"
        case .recommendations: return "scenes_for_you"
        case .forgottenFavorites: return "scenes_forgotten_favorites"
        case .customFilter: return "custom_filter"
        }
    }

    var defaultTitle: String { tr(defaultTitleKey) }
}

extension HomeRowConfig {
    /// The title to show: a built-in row's stored title is its default from the day it was created
    /// (in that day's language), so it follows the app language; a renamed or custom row keeps its own.
    var displayTitle: String {
        guard type != .customFilter, AppLanguage.isTranslation(title, ofKey: type.defaultTitleKey) else { return title }
        return type.defaultTitle
    }
}

enum HomeChannelSourceKind: String, Codable, CaseIterable, Identifiable {
    case scenes
    case clips

    var id: String { rawValue }

    var title: String {
        switch self {
        case .scenes: return tr("scenes")
        case .clips: return tr("clips")
        }
    }
}

/// One saved filter in the Dashboard Channels row.
struct HomeChannelItemConfig: Codable, Identifiable, Equatable {
    let filterId: String
    var destination: HomeChannelSourceKind
    var isEnabled: Bool
    var sortOrder: Int
    /// SF Symbol picked by long-pressing the channel on Home; nil = the category logo.
    var icon: String? = nil

    var id: String { "\(destination.rawValue).\(filterId)" }
}

enum DashboardHeroSize: String, Codable, CaseIterable {
    case big
    case small
    
    var title: String {
        switch self {
        case .big: return tr("big_hero")
        case .small: return tr("small_hero")
        }
    }
}

// MARK: - Reels Mode Configuration
enum ReelsModeType: String, Codable, CaseIterable {
    case scenes
    case markers
    case clips
    case previews
    case pics
    /// stashy+: the Scenes feed with its filter preset to portrait videos.
    case verticals

    /// Feed modes behind stashy+.
    var requiresStashyPlus: Bool { self == .verticals }
    
    var defaultTitle: String {
        switch self {
        case .scenes: return tr("scenes")
        case .markers: return tr("markers")
        case .clips: return tr("clips")
        case .previews: return tr("previews")
        case .pics: return tr("pics")
        case .verticals: return tr("verticals")
        }
    }
    
    var icon: String {
        switch self {
        case .scenes: return "film"
        case .markers: return "bookmark.fill"
        case .clips: return "photo.on.rectangle.angled"
        case .previews: return "play.rectangle.on.rectangle.fill"
        case .pics: return "camera.fill"
        case .verticals: return "rectangle.portrait.fill"
        }
    }
}

struct ReelsModeConfig: Codable, Identifiable, Equatable {
    let id: UUID
    var type: ReelsModeType
    var isEnabled: Bool
    var sortOrder: Int
    var defaultSortOption: String?
}

// MARK: - Tools Configuration

enum ToolsItem: String, Codable, CaseIterable, Identifiable {
    case server
    case downloads
    case statistics
    case oCount
    case timeline
    case topLists
    case filters
    case hotOrNot
    case rateMe
    
    var id: String { rawValue }
    
    var title: String {
        switch self {
        case .server: return tr("server")
        case .downloads: return tr("downloads")
        case .statistics: return tr("overview")
        case .oCount: return tr("o_count")
        case .timeline: return tr("timeline")
        case .topLists: return tr("charts")
        case .filters: return tr("filters")
        case .hotOrNot: return tr("match")
        case .rateMe: return "RateMe"
        }
    }

    /// Name used in stashy+ settings / paywall lists.
    var plusFeatureTitle: String {
        switch self {
        case .hotOrNot: return tr("performer_match")
        default: return title
        }
    }
    
    var icon: String {
        switch self {
        case .server: return "server.rack"
        case .downloads: return "square.and.arrow.down"
        case .statistics: return "chart.bar.fill"
        case .oCount: return "calendar"
        case .timeline: return "calendar.day.timeline.left"
        case .topLists: return "list.number"
        case .filters: return "line.3.horizontal.decrease.circle"
        case .hotOrNot: return "flame.fill"
        case .rateMe: return "star.fill"
        }
    }
}

struct ToolsItemConfig: Codable, Identifiable, Equatable {
    let id: ToolsItem
    var isEnabled: Bool
    var sortOrder: Int
}


class TabManager: ObservableObject {
    static let shared = TabManager()
    
    @Published var tabs: [TabConfig] = []
    @Published var detailViews: [DetailViewConfig] = []
    @Published var homeRows: [HomeRowConfig] = []
    @Published var homeChannelItems: [HomeChannelItemConfig] = []
    @Published var reelsModes: [ReelsModeConfig] = []
    @Published var tools: [ToolsItemConfig] = []
    @Published var reelsFillHeight: Bool = true {
        didSet {
            UserDefaults.standard.set(reelsFillHeight, forKey: reelsFillHeightKey)
        }
    }
    @Published var reelsContinuousPlay: Bool = false {
        didSet {
            UserDefaults.standard.set(reelsContinuousPlay, forKey: reelsContinuousPlayKey)
        }
    }
    /// Feeds › Scenes: a double tap on the left / right half jumps to the previous / next marker
    /// of a scene that has markers, instead of skipping seconds (Settings › Feeds).
    @Published var feedsDoubleTapMarkers: Bool = false {
        didSet {
            UserDefaults.standard.set(feedsDoubleTapMarkers, forKey: feedsDoubleTapMarkersKey)
        }
    }
    /// macOS only: Feeds go on playing when the stashy window stops being the active one (another
    /// app or window in front, e.g. on a second display). Minimized, closed, hidden or a sleeping /
    /// locked Mac still pause. Off = Feeds pause on every app deactivation (Settings › Feeds).
    @Published var feedsKeepPlayingInBackground: Bool = false {
        didSet {
            UserDefaults.standard.set(feedsKeepPlayingInBackground, forKey: feedsKeepPlayingInBackgroundKey)
        }
    }
    /// Feeds › Scenes: an "Add Marker" button beside the rating (Settings › Feeds).
    @Published var feedsAddMarkerButton: Bool = false {
        didSet {
            UserDefaults.standard.set(feedsAddMarkerButton, forKey: feedsAddMarkerButtonKey)
        }
    }
    /// Seconds one skip covers — the skip buttons and a double tap on the player's outer
    /// thirds (Settings › Playback › "Skip interval").
    @Published var playerSkipSeconds: Double = 10 {
        didSet {
            UserDefaults.standard.set(playerSkipSeconds, forKey: playerSkipSecondsKey)
        }
    }
    static let playerSkipOptions: [Double] = [5, 10, 15, 30, 60, 180, 300]

    /// Feeds' own skip interval (Settings › Playback › Feeds › "Skip interval"): a double tap
    /// on the left / right half of a Feeds video. Nothing stored = the player's interval,
    /// so it follows that one until the user picks a value here.
    @Published private var feedsSkipSecondsStored: Double? = nil
    var feedsSkipSeconds: Double {
        get { feedsSkipSecondsStored ?? playerSkipSeconds }
        set {
            feedsSkipSecondsStored = newValue
            UserDefaults.standard.set(newValue, forKey: feedsSkipSecondsKey)
        }
    }

    /// "10 s", "3 min" — the picker's wording.
    static func playerSkipLabel(_ seconds: Double) -> String {
        let value = Int(seconds.rounded())
        return value >= 60 && value % 60 == 0 ? tr("arg_minutes_short", value / 60) : tr("arg_seconds_short", value)
    }

    /// "10", "3m" — what fits inside the skip button's arrow.
    static func playerSkipShortLabel(_ seconds: Double) -> String {
        let value = Int(seconds.rounded())
        return value >= 60 && value % 60 == 0 ? "\(value / 60)m" : "\(value)"
    }

    /// Settings › Playback › "Autozoom". Landscape fullscreen fills the screen by itself when
    /// filling costs little of the picture — a 16:9 video on a 19.5:9 phone, not a 21:9 film.
    @Published var playerAutoZoom: Bool = false {
        didSet {
            UserDefaults.standard.set(playerAutoZoom, forKey: playerAutoZoomKey)
        }
    }
    /// Settings › Playback › "Playback activity" (Stash web `trackActivity`). Off: no play count,
    /// play history, resume time or play duration is sent to the server.
    @Published var tracksPlaybackActivity: Bool = true {
        didSet {
            UserDefaults.standard.set(tracksPlaybackActivity, forKey: Self.tracksPlaybackActivityKey)
        }
    }
    static let tracksPlaybackActivityKey = "playbackTrackActivity"
    /// Readable off the main actor (network helpers).
    nonisolated static var isPlaybackActivityTracked: Bool {
        UserDefaults.standard.object(forKey: tracksPlaybackActivityKey) as? Bool ?? true
    }
    /// Scenes whose activity the player menu paused ("Count this playback" off) — in memory
    /// only, so it lasts until the app restarts.
    static var activityPausedSceneIds: Set<String> = []
    /// The global switch and the per-scene pause from the player menu.
    static func tracksActivity(for sceneId: String) -> Bool {
        isPlaybackActivityTracked && !activityPausedSceneIds.contains(sceneId)
    }

    /// Settings › Playback › Player › "Auto-rotate fullscreen": fullscreen turns to landscape
    /// for landscape videos while the phone is upright.
    @Published var playerAutoRotateFullscreen: Bool = true {
        didSet { UserDefaults.standard.set(playerAutoRotateFullscreen, forKey: Self.playerAutoRotateFullscreenKey) }
    }
    static let playerAutoRotateFullscreenKey = "playerAutoRotateFullscreen"
    nonisolated static var isFullscreenAutoRotateOn: Bool {
        UserDefaults.standard.object(forKey: playerAutoRotateFullscreenKey) as? Bool ?? true
    }

    /// Settings › Playback › Player › "Start mute". On (default): every video starts muted,
    /// off: with sound. Read at every video start.
    @Published var playbackStartMuted: Bool = true {
        didSet {
            UserDefaults.standard.set(playbackStartMuted, forKey: Self.playbackStartMutedKey)
            ScenePlayerMute.forgetSessionChoice()
        }
    }
    /// The setting's former name, kept so an existing choice survives.
    static let playbackStartMutedKey = "playbackMuteWithoutHeadphones"
    nonisolated static var startsMuted: Bool {
        UserDefaults.standard.object(forKey: playbackStartMutedKey) as? Bool ?? true
    }

    /// Share of the picture the fill may cut off before Autozoom leaves it letterboxed.
    static let autoZoomMaximumCrop: Double = 0.15

    /// Settings › Playback › "Play button in the center". On puts play/pause, the skips and the
    /// marker jumps in the middle of the picture; off keeps them in the pill beside the time bar.
    @Published var playerCenterControls: Bool = false {
        didSet {
            UserDefaults.standard.set(playerCenterControls, forKey: playerCenterControlsKey)
        }
    }

    /// Settings › Playback › "Skip buttons", beside a centred play button only. Off leaves the
    /// skip on the double tap alone.
    @Published var showsPlayerSkipButtons: Bool = true {
        didSet {
            UserDefaults.standard.set(showsPlayerSkipButtons, forKey: showsPlayerSkipButtonsKey)
        }
    }

    /// Settings › Playback › "Hide AirPlay button". On takes the AirPlay button out of the
    /// player's top row.
    @Published var hidesPlayerAirPlayButton: Bool = false {
        didSet {
            UserDefaults.standard.set(hidesPlayerAirPlayButton, forKey: hidesPlayerAirPlayButtonKey)
        }
    }

    /// Settings › Playback › "Count as played after". Seconds of playback before a scene gets a
    /// play count and its progress is written back. 0 counts as soon as playback starts.
    /// Kept separate for the full player and for Feeds, where users skip through quickly.
    @Published var playCountPlayerSeconds: Double = 1 {
        didSet { UserDefaults.standard.set(playCountPlayerSeconds, forKey: playCountPlayerSecondsKey) }
    }
    @Published var playCountFeedsSeconds: Double = 30 {
        didSet { UserDefaults.standard.set(playCountFeedsSeconds, forKey: playCountFeedsSecondsKey) }
    }
    /// Feeds › Verticals (stashy+) has its own rule; short portrait clips often count earlier.
    @Published var playCountVerticalsSeconds: Double = 30 {
        didSet { UserDefaults.standard.set(playCountVerticalsSeconds, forKey: playCountVerticalsSecondsKey) }
    }
    static let playCountThresholdOptions: [Double] = [0, 1, 5, 10, 30, 60, 120]

    /// Settings › Playback › "Hold to speed up". Rate while a finger rests on the picture —
    /// separate for the full player and for Feeds.
    @Published var holdSpeedPlayer: Double = 2 {
        didSet { UserDefaults.standard.set(holdSpeedPlayer, forKey: holdSpeedPlayerKey) }
    }
    @Published var holdSpeedFeeds: Double = 2 {
        didSet { UserDefaults.standard.set(holdSpeedFeeds, forKey: holdSpeedFeedsKey) }
    }
    /// 0 = off: holding neither speeds up nor rewinds.
    static let holdSpeedOptions: [Double] = [0, 1.25, 1.5, 2, 2.5, 3, 4]

    /// Settings › Playback › "Swipe to seek": a sideways swipe on the picture moves through the
    /// video — separate for the full player and for Feeds.
    @Published var playerSwipeScrub: Bool = true {
        didSet { UserDefaults.standard.set(playerSwipeScrub, forKey: playerSwipeScrubKey) }
    }
    @Published var feedsSwipeScrub: Bool = true {
        didSet { UserDefaults.standard.set(feedsSwipeScrub, forKey: feedsSwipeScrubKey) }
    }

    /// Settings › Playback › "Feeds start position": where a Feeds › Scenes row starts, so the
    /// feed does not open on studio intros.
    enum FeedsSceneStartPosition: String, CaseIterable, Identifiable {
        case beginning
        case firstMarker
        case skip30
        case random

        var id: String { rawValue }

        var label: String {
            switch self {
            case .beginning: return tr("beginning")
            case .firstMarker: return tr("first_marker")
            case .skip30: return tr("action_skip_30s")
            case .random: return tr("random")
            }
        }
    }
    /// Settings › Playback › "Marker length": how long a Feeds › Markers row plays when the
    /// marker has no end time.
    static let feedsMarkerLengthOptions: [Double] = [15, 30, 45, 60, 90, 120]
    static let feedsMarkerDefaultSecondsKey = "feedsMarkerDefaultSeconds"
    @Published var feedsMarkerDefaultSeconds: Double = 30 {
        didSet { UserDefaults.standard.set(feedsMarkerDefaultSeconds, forKey: Self.feedsMarkerDefaultSecondsKey) }
    }
    /// Readable without the main actor (feed row models).
    nonisolated static var storedFeedsMarkerDefaultSeconds: Double {
        let v = UserDefaults.standard.double(forKey: feedsMarkerDefaultSecondsKey)
        return feedsMarkerLengthOptions.contains(v) ? v : 30
    }

    @Published var feedsSceneStartPosition: FeedsSceneStartPosition = .beginning {
        didSet { UserDefaults.standard.set(feedsSceneStartPosition.rawValue, forKey: feedsSceneStartPositionKey) }
    }

    /// Settings › Downloads: how many items a "newest" download grabs. Images (a gallery or a
    /// tag) and scenes (a performer / studio / tag / group) have their own size — a scene is a
    /// whole video file, so its sensible batch is far smaller than an image batch.
    @Published var downloadBatchSize: Int = 50 {
        didSet { UserDefaults.standard.set(downloadBatchSize, forKey: downloadBatchSizeKey) }
    }
    @Published var sceneDownloadBatchSize: Int = 5 {
        didSet { UserDefaults.standard.set(sceneDownloadBatchSize, forKey: sceneDownloadBatchSizeKey) }
    }
    static let downloadBatchSizeOptions: [Int] = [5, 10, 25, 50, 100, 200]

    static func holdSpeedLabel(_ rate: Double) -> String {
        if rate == 0 { return tr("off") }
        return rate == rate.rounded() ? "\(Int(rate))×" : String(format: "%g×", rate)
    }

    static func playCountThresholdLabel(_ seconds: Double) -> String {
        switch seconds {
        case 0: return tr("immediately")
        case ..<60: return tr("arg_seconds_short", Int(seconds))
        default: return tr("arg_minutes_short", Int(seconds / 60))
        }
    }

    /// Settings › Playback › Dolby Vision. Off plays the HDR10 / HLG base layer of a Dolby Vision
    /// file instead (AetherEngine `LoadOptions.dolbyVisionHandling = .baseLayerOnly`, 6.81) — for
    /// remuxes whose Dolby Vision is broken (green / purple picture) while the base layer is fine.
    @Published var playerDolbyVisionEnabled: Bool = true {
        didSet { UserDefaults.standard.set(playerDolbyVisionEnabled, forKey: playerDolbyVisionEnabledKey) }
    }

    /// Settings › Playback › Source (#22): the original first ("Automatic" sends fragmented MP4s
    /// to HLS), always the original, or always Stash's HLS transcode. Read by `AetherSceneEngine`
    /// at every host load that has a transcode ladder (`PlaybackSourceMode.stored()`).
    @Published var playerSourceMode: PlaybackSourceMode = PlaybackSourceMode.stored() {
        didSet { UserDefaults.standard.set(playerSourceMode.rawValue, forKey: PlaybackSourceMode.storageKey) }
    }
    static func playerSourceModeLabel(_ mode: PlaybackSourceMode) -> String {
        switch mode {
        case .automatic: return tr("automatic")
        case .direct: return tr("playback_source_direct")
        case .hls: return tr("playback_source_hls")
        }
    }

    /// Settings › Playback › Streaming Quality (#28): the size the server converts scenes to, for
    /// slow connections. Read by `AetherSceneEngine` at every host load, like the source mode.
    @Published var playerStreamQuality: PlaybackStreamQuality = PlaybackStreamQuality.stored() {
        didSet { UserDefaults.standard.set(playerStreamQuality.rawValue, forKey: PlaybackStreamQuality.storageKey) }
    }
    static func playerStreamQualityLabel(_ quality: PlaybackStreamQuality) -> String {
        quality == .original ? tr("original") : quality.rawValue
    }
    static func playerStreamChoiceLabel(_ choice: PlaybackStreamChoice) -> String {
        choice == .hls ? "HLS" : playerStreamQualityLabel(choice.quality)
    }

    // MARK: Subtitles (Settings → Playback → Subtitles)

    /// Pick the preferred subtitle track as soon as a scene's tracks are known.
    @Published var subtitlesAutoEnabled: Bool = false {
        didSet { UserDefaults.standard.set(subtitlesAutoEnabled, forKey: subtitlesAutoEnabledKey) }
    }
    /// ISO 639-1 code, or `SubtitlePreferredLanguage.anyValue` for "first available track".
    @Published var subtitlePreferredLanguage: String = SubtitlePreferredLanguage.anyValue {
        didSet { UserDefaults.standard.set(subtitlePreferredLanguage, forKey: subtitlePreferredLanguageKey) }
    }
    @Published var subtitleFontSize: SubtitleFontSize = .medium {
        didSet { UserDefaults.standard.set(subtitleFontSize.rawValue, forKey: subtitleFontSizeKey) }
    }
    @Published var subtitleFontFamily: SubtitleFontFamily = .system {
        didSet { UserDefaults.standard.set(subtitleFontFamily.rawValue, forKey: subtitleFontFamilyKey) }
    }
    @Published var subtitleTextColor: SubtitleTextColorChoice = .white {
        didSet { UserDefaults.standard.set(subtitleTextColor.rawValue, forKey: subtitleTextColorKey) }
    }
    @Published var subtitleBackgroundColor: SubtitleBackgroundChoice = .black {
        didSet { UserDefaults.standard.set(subtitleBackgroundColor.rawValue, forKey: subtitleBackgroundColorKey) }
    }
    @Published var subtitleBoxEnabled: Bool = true {
        didSet { UserDefaults.standard.set(subtitleBoxEnabled, forKey: subtitleBoxEnabledKey) }
    }

    /// What the player overlays draw with. Read on every cue, so it stays a cheap value.
    var subtitleStyle: SubtitleOverlayStyle {
        SubtitleOverlayStyle(size: subtitleFontSize,
                             family: subtitleFontFamily,
                             textColor: subtitleTextColor,
                             background: subtitleBackgroundColor,
                             isBoxEnabled: subtitleBoxEnabled)
    }

    @Published var isPiPEnabled: Bool = true {
        didSet {
            UserDefaults.standard.set(isPiPEnabled, forKey: isPiPEnabledKey)
        }
    }
    /// Leaving a playing scene keeps it running in the mini bar above the tab bar.
    @Published var isMiniPlayerEnabled: Bool = true {
        didSet {
            UserDefaults.standard.set(isMiniPlayerEnabled, forKey: isMiniPlayerEnabledKey)
        }
    }
    /// Scene cards: studio logo instead of the studio name (Settings → Dashboard → Scenes).
    @Published var sceneCardsShowStudioLogo: Bool = true {
        didSet {
            UserDefaults.standard.set(sceneCardsShowStudioLogo, forKey: sceneCardsShowStudioLogoKey)
        }
    }
    /// Scenes: show Stash's studio code (`OMG-013`) on cards, the scene page and the edit
    /// sheet (Settings → Home Tabs → Scenes). Off by default; global, synced.
    @Published var sceneShowStudioCode: Bool = false {
        didSet {
            UserDefaults.standard.set(sceneShowStudioCode, forKey: Self.sceneShowStudioCodeKey)
        }
    }
    @Published var dashboardHeroSize: DashboardHeroSize = .big {
        didSet {
            UserDefaults.standard.set(dashboardHeroSize.rawValue, forKey: dashboardHeroSizeKey)
        }
    }
    @Published var useCompactStatistics: Bool = false {
        didSet {
            UserDefaults.standard.set(useCompactStatistics, forKey: useCompactStatisticsKey)
        }
    }
    @Published var showDashboardHeroBackground: Bool = true {
        didSet {
            UserDefaults.standard.set(showDashboardHeroBackground, forKey: showDashboardHeroBackgroundKey)
        }
    }
    /// Home: the hero row's focused card plays its muted preview on its own.
    @Published var dashboardHeroAutoplay: Bool = true {
        didSet {
            UserDefaults.standard.set(dashboardHeroAutoplay, forKey: dashboardHeroAutoplayKey)
        }
    }
    @Published var useColoredStatistics: Bool = true {
        didSet {
            UserDefaults.standard.set(useColoredStatistics, forKey: useColoredStatisticsKey)
        }
    }
    /// Per-scope catalog card density (Galleries / Images / opened gallery). Published for SwiftUI refresh.
    @Published private(set) var catalogCardColumnsByScope: [CatalogCardColumnScope: CatalogCardColumns] = [:]

    // Session-only sort options (not persisted)
    private var sessionSortOptions: [AppTab: String] = [:]
    private var sessionDetailSortOptions: [String: String] = [:]

    private let userDefaultsKey = "AppTabsConfig"
    private let detailSortKey = "DetailViewsSortConfig"
    private let homeRowsKey = "HomeRowsConfig"
    private let homeChannelItemsKey = "HomeChannelItemsConfig"
    private let homeChannelSourcesKey = "HomeChannelSourcesConfig"
    private let lastPlayedOnTopMigrationKey = "HomeRowsLastPlayedOnTop_v1"
    #if os(tvOS)
    private let tvHomeRowsDefaultsKey = "HomeRowsTVDefaults_v1"
    #endif
    private let reelsModesKey = "ReelsModesConfig"
    private let toolsKey = "ToolsConfig"
    private let reelsFillHeightKey = "ReelsFillHeight"
    private let reelsContinuousPlayKey = "ReelsContinuousPlay"
    private let feedsAddMarkerButtonKey = "FeedsAddMarkerButton"
    private let feedsDoubleTapMarkersKey = "FeedsDoubleTapMarkers"
    private let feedsKeepPlayingInBackgroundKey = "FeedsKeepPlayingInBackground"
    private let isPiPEnabledKey = "isPiPEnabled"
    private let isMiniPlayerEnabledKey = "isMiniPlayerEnabled"
    private let playerSkipSecondsKey = "playerSkipSeconds"
    private let feedsSkipSecondsKey = "feedsSkipSeconds"
    private let showsPlayerSkipButtonsKey = "showsPlayerSkipButtons"
    private let playerCenterControlsKey = "playerCenterControls"
    private let hidesPlayerAirPlayButtonKey = "hidesPlayerAirPlayButton"
    private let playerAutoZoomKey = "playerAutoZoom"
    private let playerDolbyVisionEnabledKey = "player_dolby_vision_enabled"
    private let downloadBatchSizeKey = "download_batch_size"
    private let sceneDownloadBatchSizeKey = "scene_download_batch_size"
    private let holdSpeedPlayerKey = "hold_speed_player"
    private let holdSpeedFeedsKey = "hold_speed_feeds"
    private let playerSwipeScrubKey = "swipe_scrub_player"
    private let feedsSwipeScrubKey = "swipe_scrub_feeds"
    private let feedsSceneStartPositionKey = "feedsSceneStartPosition"
    private let playCountPlayerSecondsKey = "play_count_player_seconds"
    private let playCountFeedsSecondsKey = "play_count_feeds_seconds"
    private let playCountVerticalsSecondsKey = "play_count_verticals_seconds"
    private let subtitlesAutoEnabledKey = "subtitle_auto_enabled"
    private let subtitlePreferredLanguageKey = "subtitle_preferred_language"
    private let subtitleFontSizeKey = "subtitle_font_size"
    private let subtitleFontFamilyKey = "subtitle_font_family"
    private let subtitleTextColorKey = "subtitle_text_color"
    private let subtitleBackgroundColorKey = "subtitle_background_color"
    private let subtitleBoxEnabledKey = "subtitle_box_enabled"
    private let dashboardHeroSizeKey = "DashboardHeroSize"
    private let sceneCardsShowStudioLogoKey = "SceneCardsShowStudioLogo"
    static let sceneShowStudioCodeKey = "SceneShowStudioCode"
    private let useCompactStatisticsKey = "useCompactStatistics"
    private let showDashboardHeroBackgroundKey = "showDashboardHeroBackground"
    private let dashboardHeroAutoplayKey = "dashboardHeroAutoplay"
    private let useColoredStatisticsKey = "useColoredStatistics"
    private let catalogCardColumnsKey = "CatalogCardColumns"
    
    init() {
        // Initial load based on currently active server
        loadAllConfigs()
        
        // Listen for server changes to reload server-specific configuration
        NotificationCenter.default.addObserver(self, selector: #selector(handleServerChange), name: NSNotification.Name("ServerConfigChanged"), object: nil)
        #if !os(tvOS)
        NotificationCenter.default.addObserver(self, selector: #selector(handleStashyPlusChange), name: .stashyPlusUnlocked, object: nil)
        #endif
    }
    
    @objc private func handleServerChange() {
        AppLog.debug("🔄 TabManager: Server changed, reloading configurations")
        loadAllConfigs()
    }

    #if !os(tvOS)
    @objc private func handleStashyPlusChange() {
        objectWillChange.send()
    }
    #endif
    
    /// Re-reads the stored settings without resetting anything (a settings sync from iCloud).
    func reloadSettings() {
        loadAllConfigs()
    }

    private func loadAllConfigs() {
        loadConfig()
        loadDetailConfigs()
        loadHomeRows()
        loadHomeChannelItems()
        loadReelsModes()
        loadTools()
        self.reelsFillHeight = UserDefaults.standard.object(forKey: reelsFillHeightKey) as? Bool ?? true
        self.reelsContinuousPlay = UserDefaults.standard.bool(forKey: reelsContinuousPlayKey)
        self.feedsAddMarkerButton = UserDefaults.standard.bool(forKey: feedsAddMarkerButtonKey)
        self.feedsDoubleTapMarkers = UserDefaults.standard.bool(forKey: feedsDoubleTapMarkersKey)
        self.feedsKeepPlayingInBackground = UserDefaults.standard.bool(forKey: feedsKeepPlayingInBackgroundKey)
        self.isPiPEnabled = UserDefaults.standard.object(forKey: isPiPEnabledKey) as? Bool ?? true
        self.isMiniPlayerEnabled = UserDefaults.standard.object(forKey: isMiniPlayerEnabledKey) as? Bool ?? true
        let storedSkip = UserDefaults.standard.object(forKey: playerSkipSecondsKey) as? Double ?? 10
        self.playerSkipSeconds = Self.playerSkipOptions.contains(storedSkip) ? storedSkip : 10
        self.feedsSkipSecondsStored = (UserDefaults.standard.object(forKey: feedsSkipSecondsKey) as? Double)
            .flatMap { Self.playerSkipOptions.contains($0) ? $0 : nil }
        self.playerCenterControls = UserDefaults.standard.object(forKey: playerCenterControlsKey) as? Bool ?? false
        self.showsPlayerSkipButtons = UserDefaults.standard.object(forKey: showsPlayerSkipButtonsKey) as? Bool ?? true
        self.hidesPlayerAirPlayButton = UserDefaults.standard.bool(forKey: hidesPlayerAirPlayButtonKey)
        self.playerAutoZoom = UserDefaults.standard.object(forKey: playerAutoZoomKey) as? Bool ?? false
        self.tracksPlaybackActivity = Self.isPlaybackActivityTracked
        self.playerAutoRotateFullscreen = Self.isFullscreenAutoRotateOn
        self.playbackStartMuted = Self.startsMuted
        self.playerDolbyVisionEnabled = UserDefaults.standard.object(forKey: playerDolbyVisionEnabledKey) as? Bool ?? true
        let storedBatch = UserDefaults.standard.object(forKey: downloadBatchSizeKey) as? Int ?? 50
        self.downloadBatchSize = Self.downloadBatchSizeOptions.contains(storedBatch) ? storedBatch : 50
        let storedSceneBatch = UserDefaults.standard.object(forKey: sceneDownloadBatchSizeKey) as? Int ?? 5
        self.sceneDownloadBatchSize = Self.downloadBatchSizeOptions.contains(storedSceneBatch) ? storedSceneBatch : 5
        let storedHoldPlayer = UserDefaults.standard.object(forKey: holdSpeedPlayerKey) as? Double ?? 2
        self.holdSpeedPlayer = Self.holdSpeedOptions.contains(storedHoldPlayer) ? storedHoldPlayer : 2
        let storedHoldFeeds = UserDefaults.standard.object(forKey: holdSpeedFeedsKey) as? Double ?? 2
        self.holdSpeedFeeds = Self.holdSpeedOptions.contains(storedHoldFeeds) ? storedHoldFeeds : 2
        self.playerSwipeScrub = UserDefaults.standard.object(forKey: playerSwipeScrubKey) as? Bool ?? true
        self.feedsSwipeScrub = UserDefaults.standard.object(forKey: feedsSwipeScrubKey) as? Bool ?? true
        self.feedsSceneStartPosition = UserDefaults.standard.string(forKey: feedsSceneStartPositionKey)
            .flatMap(FeedsSceneStartPosition.init(rawValue:)) ?? .beginning
        self.feedsMarkerDefaultSeconds = Self.storedFeedsMarkerDefaultSeconds
        let storedPlayerThreshold = UserDefaults.standard.object(forKey: playCountPlayerSecondsKey) as? Double ?? 1
        self.playCountPlayerSeconds = Self.playCountThresholdOptions.contains(storedPlayerThreshold) ? storedPlayerThreshold : 1
        let storedFeedsThreshold = UserDefaults.standard.object(forKey: playCountFeedsSecondsKey) as? Double ?? 30
        self.playCountFeedsSeconds = Self.playCountThresholdOptions.contains(storedFeedsThreshold) ? storedFeedsThreshold : 30
        // Until set, Verticals follows the Scenes rule.
        let storedVerticalsThreshold = UserDefaults.standard.object(forKey: playCountVerticalsSecondsKey) as? Double ?? self.playCountFeedsSeconds
        self.playCountVerticalsSeconds = Self.playCountThresholdOptions.contains(storedVerticalsThreshold) ? storedVerticalsThreshold : 30
        loadSubtitleSettings()
        self.sceneCardsShowStudioLogo = UserDefaults.standard.object(forKey: sceneCardsShowStudioLogoKey) as? Bool ?? true
        self.sceneShowStudioCode = UserDefaults.standard.bool(forKey: Self.sceneShowStudioCodeKey)
        if let heroSizeRaw = UserDefaults.standard.string(forKey: dashboardHeroSizeKey),
           let heroSize = DashboardHeroSize(rawValue: heroSizeRaw) {
            self.dashboardHeroSize = heroSize
        } else {
            self.dashboardHeroSize = .big
        }
        self.useCompactStatistics = UserDefaults.standard.bool(forKey: useCompactStatisticsKey)
        self.showDashboardHeroBackground = UserDefaults.standard.object(forKey: showDashboardHeroBackgroundKey) as? Bool ?? true
        self.dashboardHeroAutoplay = UserDefaults.standard.object(forKey: dashboardHeroAutoplayKey) as? Bool ?? true
        self.useColoredStatistics = UserDefaults.standard.object(forKey: useColoredStatisticsKey) as? Bool ?? true
        loadCatalogCardColumns()
    }

    // MARK: - Subtitle settings

    private func loadSubtitleSettings() {
        let defaults = UserDefaults.standard
        self.subtitlesAutoEnabled = defaults.bool(forKey: subtitlesAutoEnabledKey)
        self.subtitlePreferredLanguage = SubtitlePreferredLanguage.normalized(defaults.string(forKey: subtitlePreferredLanguageKey))
        self.subtitleFontSize = defaults.string(forKey: subtitleFontSizeKey)
            .flatMap(SubtitleFontSize.init(rawValue:)) ?? .medium
        self.subtitleFontFamily = defaults.string(forKey: subtitleFontFamilyKey)
            .flatMap(SubtitleFontFamily.init(rawValue:)) ?? .system
        self.subtitleTextColor = defaults.string(forKey: subtitleTextColorKey)
            .flatMap(SubtitleTextColorChoice.init(rawValue:)) ?? .white
        self.subtitleBackgroundColor = defaults.string(forKey: subtitleBackgroundColorKey)
            .flatMap(SubtitleBackgroundChoice.init(rawValue:)) ?? .black
        self.subtitleBoxEnabled = defaults.object(forKey: subtitleBoxEnabledKey) as? Bool ?? true
    }

    // MARK: - Catalog card columns (1 / 2 per row)

    private func defaultCatalogCardColumns(for scope: CatalogCardColumnScope) -> CatalogCardColumns {
        switch scope {
        case .galleries, .images, .openedGallery: return .two
        }
    }

    private func loadCatalogCardColumns() {
        var loaded: [CatalogCardColumnScope: CatalogCardColumns] = [:]
        if let data = UserDefaults.standard.data(forKey: catalogCardColumnsKey),
           let raw = try? JSONDecoder().decode([String: Int].self, from: data) {
            for scope in CatalogCardColumnScope.allCases {
                if let value = raw[scope.rawValue], let columns = CatalogCardColumns(rawValue: value) {
                    loaded[scope] = columns
                }
            }
            // First launch after split: seed opened-gallery from the shared Images preference.
            if loaded[.openedGallery] == nil, let images = loaded[.images] {
                loaded[.openedGallery] = images
            }
        }
        for scope in CatalogCardColumnScope.allCases where loaded[scope] == nil {
            loaded[scope] = defaultCatalogCardColumns(for: scope)
        }
        catalogCardColumnsByScope = loaded
    }

    private func saveCatalogCardColumns() {
        var raw: [String: Int] = [:]
        for (scope, columns) in catalogCardColumnsByScope {
            raw[scope.rawValue] = columns.rawValue
        }
        if let data = try? JSONEncoder().encode(raw) {
            UserDefaults.standard.set(data, forKey: catalogCardColumnsKey)
        }
    }

    func catalogCardColumns(for scope: CatalogCardColumnScope) -> CatalogCardColumns {
        catalogCardColumnsByScope[scope] ?? defaultCatalogCardColumns(for: scope)
    }

    func catalogCardColumns(for tab: AppTab) -> CatalogCardColumns {
        guard let scope = CatalogCardColumnScope.from(appTab: tab) else {
            return .two
        }
        return catalogCardColumns(for: scope)
    }

    func setCatalogCardColumns(_ columns: CatalogCardColumns, for scope: CatalogCardColumnScope) {
        var next = catalogCardColumnsByScope
        next[scope] = columns
        catalogCardColumnsByScope = next
        saveCatalogCardColumns()
    }

    func setCatalogCardColumns(_ columns: CatalogCardColumns, for tab: AppTab) {
        guard let scope = CatalogCardColumnScope.from(appTab: tab) else { return }
        setCatalogCardColumns(columns, for: scope)
    }

    func toggleCatalogCardColumns(for scope: CatalogCardColumnScope) {
        setCatalogCardColumns(catalogCardColumns(for: scope).next, for: scope)
    }

    func toggleCatalogCardColumns(for tab: AppTab) {
        guard let scope = CatalogCardColumnScope.from(appTab: tab) else { return }
        toggleCatalogCardColumns(for: scope)
    }
    
    private var currentServerSuffix: String {
        if let activeConfig = ServerConfigManager.shared.activeConfig {
            return "_\(activeConfig.id.uuidString)"
        }
        return ""
    }
    
    var visibleTabs: [AppTab] {
        // Fixed order: Home, Feeds (optional), Tools or stashy+ (iOS), Settings
        // Dashboard, Studios, Tags, Performers, Scenes, Galleries are now sub-tabs of Home
        // Server tasks live under Settings (not in the Tools tab)
        let reelsVisible = tabs.first(where: { $0.id == .reels })?.isVisible ?? true
        let toolsVisible = tabs.first(where: { $0.id == .tools })?.isVisible ?? true
        var result: [AppTab] = [.catalogue]
        if reelsVisible { result.append(.reels) }
        #if !os(tvOS)
        if StashyPlusManager.isUnlockedNow {
            if toolsVisible { result.append(.tools) }
        } else {
            result.append(.stashyPlus)
        }
        #else
        if toolsVisible { result.append(.tools) }
        #endif
        result.append(.settings)
        return result
    }

    
    // Settings is always available, technically, but we render it manually at the end or manage it
    // The user wants to toggle visibility of Studios, Performers, Scenes, Tags.
    
    func loadConfig() {
        let suffix = currentServerSuffix
        let serverSpecificKey = "\(userDefaultsKey)\(suffix)"
        
        var data = UserDefaults.standard.data(forKey: serverSpecificKey)
        
        // Migration: If no server-specific config exists, try to load legacy global config
        if data == nil && !suffix.isEmpty {
            data = UserDefaults.standard.data(forKey: userDefaultsKey)
            if let legacyData = data {
                // CLEAR filter IDs during migration to prevent cross-server filter inheritance
                if var decoded = try? JSONDecoder().decode([TabConfig].self, from: legacyData) {
                    for i in 0..<decoded.count {
                        decoded[i].defaultFilterId = nil
                        decoded[i].defaultFilterName = nil
                    }
                    if let modifiedData = try? JSONEncoder().encode(decoded) {
                        data = modifiedData
                        AppLog.debug("💾 TabManager: Migrated legacy config (filters cleared) for server \(suffix)")
                        // Save it immediately for the new server suffix
                        UserDefaults.standard.set(modifiedData, forKey: serverSpecificKey)
                    }
                }
            }
        }

        if let data = data,
           let decoded = try? JSONDecoder().decode([TabConfig].self, from: data) {
            
            // Migration: rename home to dashboard if needed
            // This is harder in Swift with enums, but we'll try to handle it during decoding or just rely on defaults if rawValue changes
            // If a TabConfig was saved with a rawValue "home", it would fail to decode into AppTab.dashboard directly.
            // The current AppTab enum does not have a 'home' case, so any old 'home' entries would be dropped on decode.
            // We ensure .dashboard is present below.
            
            // Ensure the decoded tabs are sorted
            var decodedTabs = decoded.sorted { $0.sortOrder < $1.sortOrder }
            decodedTabs.removeAll { $0.id == .stashyPlus }
            
            var needsSave = false
            
            // Migration: Downloads is no longer a top-level tab (moved under Tools)
            if let idx = decodedTabs.firstIndex(where: { $0.id == .downloads }) {
                if decodedTabs[idx].isVisible {
                    decodedTabs[idx].isVisible = false
                    decodedTabs[idx].sortOrder = max(decodedTabs.map(\.sortOrder).max() ?? 0, 100)
                    needsSave = true
                }
            }

            // Migration: Fix legacy sort option values that don't match enum rawValues
            let sortOptionMigrations: [String: String] = [
                "scenes_count": "sceneCountDesc",
                "name": "nameAsc",
                "date": "dateDesc"
            ]
            for i in 0..<decodedTabs.count {
                if let currentOption = decodedTabs[i].defaultSortOption,
                   let newOption = sortOptionMigrations[currentOption] {
                    decodedTabs[i].defaultSortOption = newOption
                    needsSave = true
                }
            }
            
            // Ensure dashboard is always at index 0 and visible
            if let dashIdx = decodedTabs.firstIndex(where: { $0.id == .dashboard }) {
                decodedTabs[dashIdx].sortOrder = 0
                decodedTabs[dashIdx].isVisible = true
            }
            
            self.tabs = decodedTabs
            
            // Re-check for dashboard if it was home or missing
            if !tabs.contains(where: { $0.id == .dashboard }) {
                tabs.append(TabConfig(id: .dashboard, isVisible: true, sortOrder: 0, defaultSortOption: nil))
                saveConfig()
            }
            
            // Migration: Check if new tabs are missing and add them
            let allTabs = [
                TabConfig(id: .dashboard, isVisible: true, sortOrder: 0, defaultSortOption: nil),
                TabConfig(id: .studios, isVisible: true, sortOrder: 1, defaultSortOption: "sceneCountDesc"),
                TabConfig(id: .performers, isVisible: true, sortOrder: 2, defaultSortOption: "sceneCountDesc", defaultFilterId: nil, defaultFilterName: nil),
                TabConfig(id: .scenes, isVisible: true, sortOrder: 3, defaultSortOption: "dateDesc", defaultFilterId: nil, defaultFilterName: nil),
                TabConfig(id: .galleries, isVisible: true, sortOrder: 4, defaultSortOption: "dateDesc"),
                TabConfig(id: .images, isVisible: true, sortOrder: 5, defaultSortOption: "dateDesc"),
                TabConfig(id: .tags, isVisible: true, sortOrder: 6, defaultSortOption: "sceneCountDesc"),
                TabConfig(id: .media, isVisible: true, sortOrder: 6, defaultSortOption: nil),
                TabConfig(id: .catalogue, isVisible: true, sortOrder: 7, defaultSortOption: nil),
                TabConfig(id: .downloads, isVisible: false, sortOrder: 100, defaultSortOption: nil),
                TabConfig(id: .tools, isVisible: true, sortOrder: 8, defaultSortOption: nil),
                TabConfig(id: .reels, isVisible: true, sortOrder: 10, defaultSortOption: "random"),
                TabConfig(id: .settings, isVisible: true, sortOrder: 9, defaultSortOption: nil),
                TabConfig(id: .groups, isVisible: true, sortOrder: 11, defaultSortOption: "nameAsc", defaultFilterId: nil, defaultFilterName: nil),
                TabConfig(id: .markers, isVisible: true, sortOrder: 12, defaultSortOption: "createdAtDesc", defaultFilterId: nil, defaultFilterName: nil),
                TabConfig(id: .stashline, isVisible: true, sortOrder: 13, defaultSortOption: "dateDesc", defaultFilterId: nil, defaultFilterName: nil),
                TabConfig(id: .magazine, isVisible: true, sortOrder: 14, defaultSortOption: nil)
            ]

            var hasChanges = false
            for tab in allTabs {
                if !decodedTabs.contains(where: { $0.id == tab.id }) {
                    decodedTabs.append(tab)
                    hasChanges = true
                }
            }
            
            // Save config if migrations were applied or tabs were added
            self.tabs = decodedTabs
            if hasChanges || needsSave {
                saveConfig()
            }
        } else {
            // Default config
            self.tabs = [
                TabConfig(id: .dashboard, isVisible: true, sortOrder: 0, defaultSortOption: nil),
                TabConfig(id: .studios, isVisible: true, sortOrder: 1, defaultSortOption: "sceneCountDesc"),
                TabConfig(id: .performers, isVisible: true, sortOrder: 2, defaultSortOption: "sceneCountDesc", defaultFilterId: nil, defaultFilterName: nil),
                TabConfig(id: .scenes, isVisible: true, sortOrder: 3, defaultSortOption: "dateDesc", defaultFilterId: nil, defaultFilterName: nil),
                TabConfig(id: .galleries, isVisible: true, sortOrder: 4, defaultSortOption: "dateDesc"),
                TabConfig(id: .images, isVisible: true, sortOrder: 5, defaultSortOption: "dateDesc"),
                TabConfig(id: .tags, isVisible: true, sortOrder: 6, defaultSortOption: "sceneCountDesc"),
                TabConfig(id: .media, isVisible: true, sortOrder: 6, defaultSortOption: nil),
                TabConfig(id: .catalogue, isVisible: true, sortOrder: 7, defaultSortOption: nil),
                TabConfig(id: .downloads, isVisible: false, sortOrder: 100, defaultSortOption: nil),
                TabConfig(id: .tools, isVisible: true, sortOrder: 8, defaultSortOption: nil),
                TabConfig(id: .reels, isVisible: true, sortOrder: 10, defaultSortOption: "random"),
                TabConfig(id: .settings, isVisible: true, sortOrder: 9, defaultSortOption: nil),
                TabConfig(id: .groups, isVisible: true, sortOrder: 11, defaultSortOption: "nameAsc", defaultFilterId: nil, defaultFilterName: nil),
                TabConfig(id: .markers, isVisible: true, sortOrder: 12, defaultSortOption: "createdAtDesc", defaultFilterId: nil, defaultFilterName: nil),
                TabConfig(id: .stashline, isVisible: true, sortOrder: 13, defaultSortOption: "dateDesc", defaultFilterId: nil, defaultFilterName: nil),
                TabConfig(id: .magazine, isVisible: true, sortOrder: 14, defaultSortOption: nil)
            ]
            saveConfig()
        }
    }
    
    func loadHomeRows() {
        let suffix = currentServerSuffix
        let serverSpecificKey = "\(homeRowsKey)\(suffix)"
        
        var data = UserDefaults.standard.data(forKey: serverSpecificKey)
        
        // Migration
        if data == nil && !suffix.isEmpty {
            data = UserDefaults.standard.data(forKey: homeRowsKey)
            if let legacyData = data {
                UserDefaults.standard.set(legacyData, forKey: serverSpecificKey)
            }
        }
        
        if let data = data,
           let decoded = try? JSONDecoder().decode([HomeRowConfig].self, from: data) {
            // Retired rows that are switched off are dropped; enabled ones stay until the user
            // switches them off. Deduplicate by type (keep the first occurrence of each type) —
            // custom filter rows are exempt, several of them can coexist.
            var seenTypes = Set<HomeRowType>()
            let unique = decoded.sorted { $0.sortOrder < $1.sortOrder }.filter { row in
                if row.type.isRetired && !row.isEnabled { return false }
                if row.type == .customFilter { return true }
                if seenTypes.contains(row.type) { return false }
                seenTypes.insert(row.type)
                return true
            }
            self.homeRows = unique

            // Re-assign sort orders after dedup
            for i in 0..<self.homeRows.count {
                self.homeRows[i].sortOrder = i
                if self.homeRows[i].type != .customFilter {
                    self.homeRows[i].title = self.homeRows[i].type.defaultTitle
                }
            }
            if unique.count != decoded.count { saveHomeRows() }
            ensureStatisticsRow()
            ensureLastPlayedRow()
            ensureRandomRow()
            ensureNewPerformersRow()
            ensureNewStudiosRow()
            ensureChannelsRow()
            ensureRecommendationsRow()
            ensureForgottenFavoritesRow()
            promoteLastPlayedRowToTopIfNeeded()
        } else {
            // Default Home Rows
            self.homeRows = [
                HomeRowConfig(id: UUID(), title: HomeRowType.lastPlayed.defaultTitle, isEnabled: true, sortOrder: 0, type: .lastPlayed),
                HomeRowConfig(id: UUID(), title: HomeRowType.statistics.defaultTitle, isEnabled: true, sortOrder: 1, type: .statistics),
                HomeRowConfig(id: UUID(), title: HomeRowType.lastAdded3Min.defaultTitle, isEnabled: true, sortOrder: 2, type: .lastAdded3Min),
                HomeRowConfig(id: UUID(), title: HomeRowType.newPerformers.defaultTitle, isEnabled: true, sortOrder: 3, type: .newPerformers),
                HomeRowConfig(id: UUID(), title: HomeRowType.newStudios.defaultTitle, isEnabled: true, sortOrder: 4, type: .newStudios),
                HomeRowConfig(id: UUID(), title: HomeRowType.newGalleries.defaultTitle, isEnabled: true, sortOrder: 5, type: .newGalleries),
                HomeRowConfig(id: UUID(), title: HomeRowType.random.defaultTitle, isEnabled: false, sortOrder: 6, type: .random),
                HomeRowConfig(id: UUID(), title: HomeRowType.channels.defaultTitle, isEnabled: true, sortOrder: 7, type: .channels)
            ]
            ensureRecommendationsRow()
            ensureForgottenFavoritesRow()
            saveHomeRows()
        }
        #if os(tvOS)
        applyTVHomeRowDefaultsIfNeeded()
        #endif
    }

    #if os(tvOS)
    /// One-shot per server: the Apple TV Home gets its own starting set. Until rows became
    /// configurable on tvOS the stored list was the untouched iOS default (the TV never read
    /// it), so replacing it loses no user choice. Order follows the old fixed TV dashboard
    /// (Continue Watching, Channels, New, Recently Added, Top Rated, Random) plus top
    /// performers and studios for discovery; everything else starts off.
    private func applyTVHomeRowDefaultsIfNeeded() {
        let key = "\(tvHomeRowsDefaultsKey)\(currentServerSuffix)"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)

        let enabled: [HomeRowType] = [
            .lastPlayed, .channels, .newest3Min, .lastAdded3Min,
            .performersHighestSceneCount, .topRating3Min, .studiosHighestSceneCount, .random
        ]
        let disabled: [HomeRowType] = [
            .mostViewed3Min, .topCounter3Min, .newPerformers, .performersHighestRating,
            .performersHighestOCount, .newStudios, .newGalleries, .recentlyUpdatedGalleries,
            .galleriesHighestImageCount, .statistics, .recommendations, .forgottenFavorites
        ]
        var rows: [HomeRowConfig] = []
        for (type, isEnabled) in enabled.map({ ($0, true) }) + disabled.map({ ($0, false) }) {
            let existingId = homeRows.first(where: { $0.type == type })?.id ?? UUID()
            rows.append(HomeRowConfig(id: existingId, title: type.defaultTitle, isEnabled: isEnabled,
                                      sortOrder: rows.count, type: type))
        }
        homeRows = rows
        saveHomeRows()
    }
    #endif
    
    func saveHomeRows() {
        // A retired row that is switched off is gone for good (it cannot come back).
        if homeRows.contains(where: { $0.type.isRetired && !$0.isEnabled }) {
            homeRows.removeAll { $0.type.isRetired && !$0.isEnabled }
            for i in homeRows.indices { homeRows[i].sortOrder = i }
        }
        if let encoded = try? JSONEncoder().encode(homeRows) {
            let key = "\(homeRowsKey)\(currentServerSuffix)"
            UserDefaults.standard.set(encoded, forKey: key)
        }
    }
    
    private func ensureStatisticsRow() {
         if !homeRows.contains(where: { $0.type == .statistics }) {
             let statsRow = HomeRowConfig(id: UUID(), title: HomeRowType.statistics.defaultTitle, isEnabled: true, sortOrder: homeRows.count, type: .statistics)
             homeRows.append(statsRow)
             saveHomeRows()
         }
    }

    private func ensureLastPlayedRow() {
        if !homeRows.contains(where: { $0.type == .lastPlayed }) {
            let row = HomeRowConfig(id: UUID(), title: HomeRowType.lastPlayed.defaultTitle, isEnabled: true, sortOrder: homeRows.count, type: .lastPlayed)
            homeRows.append(row)
            saveHomeRows()
        }
    }

    /// One-shot: Scenes – Last Played becomes the first dashboard row (hero).
    private func promoteLastPlayedRowToTopIfNeeded() {
        let key = "\(lastPlayedOnTopMigrationKey)\(currentServerSuffix)"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)

        guard let index = homeRows.firstIndex(where: { $0.type == .lastPlayed }) else { return }
        if index != 0 {
            let row = homeRows.remove(at: index)
            homeRows.insert(row, at: 0)
        }
        homeRows[0].isEnabled = true
        for i in 0..<homeRows.count {
            homeRows[i].sortOrder = i
        }
        saveHomeRows()
    }
    
    private func ensureRandomRow() {
         if !homeRows.contains(where: { $0.type == .random }) {
             let newRow = HomeRowConfig(id: UUID(), title: HomeRowType.random.defaultTitle, isEnabled: true, sortOrder: homeRows.count, type: .random)
             homeRows.append(newRow)
             saveHomeRows()
         }
    }
    
    
    
    
    private func ensureNewPerformersRow() {
         if !homeRows.contains(where: { $0.type == .newPerformers }) {
             let newRow = HomeRowConfig(id: UUID(), title: HomeRowType.newPerformers.defaultTitle, isEnabled: true, sortOrder: homeRows.count, type: .newPerformers)
             homeRows.append(newRow)
             saveHomeRows()
         }
    }
    
    private func ensureNewStudiosRow() {
         if !homeRows.contains(where: { $0.type == .newStudios }) {
             let newRow = HomeRowConfig(id: UUID(), title: HomeRowType.newStudios.defaultTitle, isEnabled: true, sortOrder: homeRows.count, type: .newStudios)
             homeRows.append(newRow)
             saveHomeRows()
         }
    }
    
    
    private func ensureNewGalleriesRow() {
         if !homeRows.contains(where: { $0.type == .newGalleries }) {
             let newRow = HomeRowConfig(id: UUID(), title: HomeRowType.newGalleries.defaultTitle, isEnabled: true, sortOrder: homeRows.count, type: .newGalleries)
             homeRows.append(newRow)
             saveHomeRows()
         }
    }
    
    
    /// New rows land at the end; For You goes right below Last Played instead, where it is
    /// seen — it is hidden anyway without stashy+.
    private func ensureRecommendationsRow() {
        guard !homeRows.contains(where: { $0.type == .recommendations }) else { return }
        let anchor = homeRows.firstIndex(where: { $0.type == .lastPlayed }).map { $0 + 1 } ?? 0
        let row = HomeRowConfig(id: UUID(), title: HomeRowType.recommendations.defaultTitle,
                                isEnabled: true, sortOrder: anchor, type: .recommendations)
        homeRows.insert(row, at: min(anchor, homeRows.count))
        for i in homeRows.indices { homeRows[i].sortOrder = i }
        saveHomeRows()
    }

    /// Right below For You (or Last Played), hidden anyway without stashy+.
    private func ensureForgottenFavoritesRow() {
        guard !homeRows.contains(where: { $0.type == .forgottenFavorites }) else { return }
        let anchor = (homeRows.firstIndex(where: { $0.type == .recommendations })
            ?? homeRows.firstIndex(where: { $0.type == .lastPlayed })).map { $0 + 1 } ?? 0
        let row = HomeRowConfig(id: UUID(), title: HomeRowType.forgottenFavorites.defaultTitle,
                                isEnabled: true, sortOrder: anchor, type: .forgottenFavorites)
        homeRows.insert(row, at: min(anchor, homeRows.count))
        for i in homeRows.indices { homeRows[i].sortOrder = i }
        saveHomeRows()
    }

    private func ensureChannelsRow() {
         if !homeRows.contains(where: { $0.type == .channels }) {
             let newRow = HomeRowConfig(id: UUID(), title: HomeRowType.channels.defaultTitle, isEnabled: true, sortOrder: homeRows.count, type: .channels)
             homeRows.append(newRow)
             saveHomeRows()
         }
    }
    
    func toggleHomeRow(_ id: UUID) {
        if let index = homeRows.firstIndex(where: { $0.id == id }) {
            homeRows[index].isEnabled.toggle()
            saveHomeRows()
        }
    }
    
    /// Appends an enabled row for a saved filter of the active server.
    func addCustomHomeRow(title: String, mode: StashDBViewModel.FilterMode, filterId: String?, sortRaw: String? = nil) {
        let row = HomeRowConfig(id: UUID(), title: title, isEnabled: true, sortOrder: homeRows.count,
                                type: .customFilter, filterMode: mode, filterId: filterId, sortRaw: sortRaw)
        homeRows.append(row)
        saveHomeRows()
    }

    /// Only custom rows can be deleted; built-in rows are toggled.
    func removeCustomHomeRows(ids: Set<UUID>) {
        homeRows.removeAll { ids.contains($0.id) && $0.type == .customFilter }
        for i in homeRows.indices { homeRows[i].sortOrder = i }
        saveHomeRows()
    }

    func moveHomeRow(from source: IndexSet, to destination: Int) {
        homeRows.move(fromOffsets: source, toOffset: destination)
        for i in 0..<homeRows.count {
            homeRows[i].sortOrder = i
        }
        saveHomeRows()
    }

    // MARK: - Channel filters (per saved filter)

    func loadHomeChannelItems() {
        let key = "\(homeChannelItemsKey)\(currentServerSuffix)"
        if let data = UserDefaults.standard.data(forKey: key),
           let decoded = try? JSONDecoder().decode([HomeChannelItemConfig].self, from: data) {
            homeChannelItems = decoded.sorted { $0.sortOrder < $1.sortOrder }
            for i in 0..<homeChannelItems.count {
                homeChannelItems[i].sortOrder = i
            }
            return
        }
        homeChannelItems = []
    }

    func saveHomeChannelItems() {
        let key = "\(homeChannelItemsKey)\(currentServerSuffix)"
        if let encoded = try? JSONEncoder().encode(homeChannelItems) {
            UserDefaults.standard.set(encoded, forKey: key)
        }
    }

    /// Keep the dashboard channel list in sync with the server's scene + image saved filters.
    /// Existing enable/order are preserved; new filters append enabled at the end.
    func syncHomeChannelItems(with filters: [StashDBViewModel.SavedFilter]) {
        let eligible = filters.filter { $0.mode == .scenes || $0.mode == .images }
        guard !eligible.isEmpty else { return }

        let kindEnabled = legacyChannelKindEnabled()
        let existingById = Dictionary(uniqueKeysWithValues: homeChannelItems.map { ($0.id, $0) })
        var result: [HomeChannelItemConfig] = []

        for item in homeChannelItems.sorted(by: { $0.sortOrder < $1.sortOrder }) {
            guard eligible.contains(where: { $0.id == item.filterId }) else { continue }
            result.append(item)
        }

        let newFilters = eligible.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        for filter in newFilters {
            let destination: HomeChannelSourceKind = filter.mode == .images ? .clips : .scenes
            let id = "\(destination.rawValue).\(filter.id)"
            if existingById[id] == nil {
                result.append(HomeChannelItemConfig(
                    filterId: filter.id,
                    destination: destination,
                    isEnabled: kindEnabled[destination] ?? true,
                    sortOrder: result.count
                ))
            }
        }

        for i in 0..<result.count {
            result[i].sortOrder = i
        }
        if result != homeChannelItems {
            homeChannelItems = result
            saveHomeChannelItems()
        }
    }

    /// First launch after per-filter channels: honour the old Scenes/Clips master toggles once.
    private func legacyChannelKindEnabled() -> [HomeChannelSourceKind: Bool] {
        let key = "\(homeChannelSourcesKey)\(currentServerSuffix)"
        guard let data = UserDefaults.standard.data(forKey: key) else { return [:] }
        struct Legacy: Codable {
            var kind: HomeChannelSourceKind
            var isEnabled: Bool
        }
        guard let decoded = try? JSONDecoder().decode([Legacy].self, from: data) else { return [:] }
        return Dictionary(uniqueKeysWithValues: decoded.map { ($0.kind, $0.isEnabled) })
    }

    func toggleHomeChannelItem(_ id: String) {
        guard let index = homeChannelItems.firstIndex(where: { $0.id == id }) else { return }
        homeChannelItems[index].isEnabled.toggle()
        saveHomeChannelItems()
    }

    /// nil restores the category logo (scenes / clips).
    func setHomeChannelIcon(_ id: String, icon: String?) {
        guard let index = homeChannelItems.firstIndex(where: { $0.id == id }) else { return }
        homeChannelItems[index].icon = icon
        saveHomeChannelItems()
    }

    func moveHomeChannelItem(from source: IndexSet, to destination: Int) {
        homeChannelItems.move(fromOffsets: source, toOffset: destination)
        for i in 0..<homeChannelItems.count {
            homeChannelItems[i].sortOrder = i
        }
        saveHomeChannelItems()
    }
    
    func addCustomHomeRow(title: String, filterId: String) {
        // Deprecated: Custom rows are no longer supported
    }
    
    func removeHomeRow(_ id: UUID) {
        // Deprecated
    }
    
    // MARK: - Reels Mode Configuration
    
    func loadReelsModes() {
        let suffix = currentServerSuffix
        let serverSpecificKey = "\(reelsModesKey)\(suffix)"
        
        var data = UserDefaults.standard.data(forKey: serverSpecificKey)
        
        // Migration
        if data == nil && !suffix.isEmpty {
            data = UserDefaults.standard.data(forKey: reelsModesKey)
            if let legacyData = data {
                UserDefaults.standard.set(legacyData, forKey: serverSpecificKey)
            }
        }
        
        if let data = data,
           let decoded = try? JSONDecoder().decode([ReelsModeConfig].self, from: data) {
            self.reelsModes = decoded.sorted { $0.sortOrder < $1.sortOrder }
            
            // Ensure all modes exist (incl. Pics / StashLine 1-per-row).
            var hasChanges = false
            for modeType in ReelsModeType.allCases {
                if !reelsModes.contains(where: { $0.type == modeType }) {
                    let newMode = ReelsModeConfig(
                        id: UUID(),
                        type: modeType,
                        isEnabled: true,
                        sortOrder: reelsModes.count,
                        defaultSortOption: modeType == .pics ? "dateDesc" : nil
                    )
                    reelsModes.append(newMode)
                    hasChanges = true
                }
            }
            if hasChanges {
                for i in 0..<reelsModes.count { reelsModes[i].sortOrder = i }
                saveReelsModes()
            }
        } else {
            // Default Reels Modes
            self.reelsModes = [
                ReelsModeConfig(id: UUID(), type: .scenes, isEnabled: true, sortOrder: 0),
                ReelsModeConfig(id: UUID(), type: .markers, isEnabled: true, sortOrder: 1),
                ReelsModeConfig(id: UUID(), type: .clips, isEnabled: true, sortOrder: 2),
                ReelsModeConfig(id: UUID(), type: .previews, isEnabled: true, sortOrder: 3),
                ReelsModeConfig(id: UUID(), type: .pics, isEnabled: true, sortOrder: 4, defaultSortOption: "dateDesc")
            ]
            saveReelsModes()
        }
    }
    
    // MARK: - Tools

    func loadTools() {
        let suffix = currentServerSuffix
        let serverSpecificKey = "\(toolsKey)\(suffix)"
        
        var data = UserDefaults.standard.data(forKey: serverSpecificKey)
        
        // Migration
        if data == nil && !suffix.isEmpty {
            data = UserDefaults.standard.data(forKey: toolsKey)
            if let legacyData = data {
                UserDefaults.standard.set(legacyData, forKey: serverSpecificKey)
            }
        }
        
        if let data = data,
           let decoded = try? JSONDecoder().decode([ToolsItemConfig].self, from: data) {
            var result = decoded.sorted { $0.sortOrder < $1.sortOrder }
            var hasChanges = false

            func ensureTool(_ item: ToolsItem, after: ToolsItem?, enabled: Bool) {
                guard !result.contains(where: { $0.id == item }) else { return }
                let config = ToolsItemConfig(id: item, isEnabled: enabled, sortOrder: 0)
                if let after, let idx = result.firstIndex(where: { $0.id == after }) {
                    result.insert(config, at: idx + 1)
                } else {
                    result.append(config)
                }
                hasChanges = true
            }

            ensureTool(.statistics, after: .downloads, enabled: true)
            let statsEnabled = result.first(where: { $0.id == .statistics })?.isEnabled ?? true
            ensureTool(.oCount, after: .statistics, enabled: statsEnabled)
            ensureTool(.timeline, after: .oCount, enabled: statsEnabled)
            ensureTool(.topLists, after: .timeline, enabled: statsEnabled)
            ensureTool(.filters, after: .topLists, enabled: true)
            for item in ToolsItem.allCases {
                ensureTool(item, after: nil, enabled: true)
            }

            result = result.enumerated().map { idx, item in
                ToolsItemConfig(id: item.id, isEnabled: item.isEnabled, sortOrder: idx)
            }
            self.tools = result

            enforceFixedTools()
            if hasChanges { saveTools() }
        } else {
            // Default tools
            self.tools = [
                ToolsItemConfig(id: .downloads, isEnabled: true, sortOrder: 0),
                ToolsItemConfig(id: .server, isEnabled: true, sortOrder: 1),
                ToolsItemConfig(id: .statistics, isEnabled: true, sortOrder: 2),
                ToolsItemConfig(id: .oCount, isEnabled: true, sortOrder: 3),
                ToolsItemConfig(id: .timeline, isEnabled: true, sortOrder: 4),
                ToolsItemConfig(id: .topLists, isEnabled: true, sortOrder: 5),
                ToolsItemConfig(id: .filters, isEnabled: true, sortOrder: 6),
                ToolsItemConfig(id: .hotOrNot, isEnabled: true, sortOrder: 7),
                ToolsItemConfig(id: .rateMe, isEnabled: true, sortOrder: 8)
            ]
            enforceFixedTools()
            saveTools()
        }
    }
    
    func saveTools() {
        enforceFixedTools()
        if let encoded = try? JSONEncoder().encode(tools) {
            let key = "\(toolsKey)\(currentServerSuffix)"
            UserDefaults.standard.set(encoded, forKey: key)
        }
    }
    
    var enabledTools: [ToolsItem] {
        let sorted = tools.sorted { $0.sortOrder < $1.sortOrder }
        // Server tasks live under Settings.
        // Downloads / Overview / O-Count / Charts / Match / RateMe require stashy+ on iOS.
        // `isEnabled` is still persisted (legacy show/hide toggles) but no longer honoured for
        // visibility — Tools are a fixed set now, so an old "off" must not hide a tool forever.
        return sorted.compactMap { item -> ToolsItem? in
            guard item.id != .server else { return nil }
            #if !os(tvOS)
            if Self.isStashyPlusTool(item.id), !StashyPlusManager.isUnlockedNow {
                return nil
            }
            #endif
            return item.id
        }
    }

    /// Re-adds O-Count if an older Tools settings pass removed it from persistence.
    func repairMissingToolsIfNeeded() {
        let before = tools.map(\.id)
        enforceFixedTools()
        guard tools.map(\.id) != before else { return }
        saveTools()
        objectWillChange.send()
    }

    /// Tools managed / gated under stashy+.
    static func isStashyPlusTool(_ item: ToolsItem) -> Bool {
        item == .downloads || item == .statistics || item == .oCount || item == .timeline || item == .topLists || item == .filters || item == .hotOrNot || item == .rateMe
    }
    
    func toggleTool(_ item: ToolsItem) {
        guard item != .server else { return }
        if let index = tools.firstIndex(where: { $0.id == item }) {
            tools[index].isEnabled.toggle()
            saveTools()
            objectWillChange.send()
        }
    }
    
    /// Reorder tools.
    func moveTools(from source: IndexSet, to destination: Int) {
        var reordered = tools.sorted { $0.sortOrder < $1.sortOrder }
        reordered.move(fromOffsets: source, toOffset: destination)
        tools = reordered.enumerated().map { idx, item in
            ToolsItemConfig(id: item.id, isEnabled: item.isEnabled, sortOrder: idx)
        }
        saveTools()
        objectWillChange.send()
    }
    
    private func enforceFixedTools() {
        // Ensure downloads exists (stashy+ tool — visibility gated separately).
        if !tools.contains(where: { $0.id == .downloads }) {
            tools.append(ToolsItemConfig(id: .downloads, isEnabled: true, sortOrder: (tools.map(\.sortOrder).max() ?? 0) + 1))
        }
        // Re-insert O-Count if an older Tools reorder wiped it from persistence.
        if !tools.contains(where: { $0.id == .oCount }) {
            let statsEnabled = tools.first(where: { $0.id == .statistics })?.isEnabled ?? true
            let config = ToolsItemConfig(id: .oCount, isEnabled: statsEnabled, sortOrder: 0)
            if let idx = tools.firstIndex(where: { $0.id == .statistics }) {
                tools.insert(config, at: idx + 1)
            } else {
                tools.append(config)
            }
            tools = tools.enumerated().map { idx, item in
                ToolsItemConfig(id: item.id, isEnabled: item.isEnabled, sortOrder: idx)
            }
        }
    }

    func saveReelsModes() {
        if let encoded = try? JSONEncoder().encode(reelsModes) {
            let key = "\(reelsModesKey)\(currentServerSuffix)"
            UserDefaults.standard.set(encoded, forKey: key)
        }
    }
    
    func toggleReelsMode(_ type: ReelsModeType) {
        // Don't allow disabling all modes
        let enabledCount = reelsModes.filter { $0.isEnabled }.count
        if let index = reelsModes.firstIndex(where: { $0.type == type }) {
            if reelsModes[index].isEnabled && enabledCount <= 1 {
                return // Can't disable the last mode
            }
            reelsModes[index].isEnabled.toggle()
            saveReelsModes()
        }
    }
    
    func moveReelsMode(from source: IndexSet, to destination: Int) {
        var editable = reelsModes.sorted { $0.sortOrder < $1.sortOrder }
        editable.move(fromOffsets: source, toOffset: destination)
        for i in 0..<editable.count { editable[i].sortOrder = i }
        reelsModes = editable
        saveReelsModes()
    }
    
    var enabledReelsModes: [ReelsModeType] {
        reelsModes
            .filter { $0.isEnabled && (!$0.type.requiresStashyPlus || StashyPlusManager.isUnlockedNow) }
            .sorted { $0.sortOrder < $1.sortOrder }
            .map { $0.type }
    }

    /// Modes shown in Feeds settings.
    var configurableReelsModes: [ReelsModeConfig] {
        reelsModes
            .filter { !$0.type.requiresStashyPlus || StashyPlusManager.isUnlockedNow }
            .sorted { $0.sortOrder < $1.sortOrder }
    }
    
    func getReelsDefaultSort(for type: ReelsModeType) -> String? {
        return reelsModes.first(where: { $0.type == type })?.defaultSortOption
    }
    
    func setReelsDefaultSort(for type: ReelsModeType, option: String) {
        if let index = reelsModes.firstIndex(where: { $0.type == type }) {
            reelsModes[index].defaultSortOption = option
            saveReelsModes()
        }
    }

    func loadDetailConfigs() {
        let suffix = currentServerSuffix
        // Initialize default configs
        var configs: [DetailViewConfig] = []
        for context in DetailViewContext.allCases {
            let key = "\(detailSortKey)_\(context.rawValue)\(suffix)"
            var savedOption = UserDefaults.standard.string(forKey: key)
            
            // Migration
            if savedOption == nil && !suffix.isEmpty {
                savedOption = UserDefaults.standard.string(forKey: "\(detailSortKey)_\(context.rawValue)")
                if let legacyOption = savedOption {
                    UserDefaults.standard.set(legacyOption, forKey: key)
                }
            }
            
            configs.append(DetailViewConfig(id: context, defaultSortOption: savedOption ?? context.defaultSceneSortRaw))
        }
        self.detailViews = configs
    }
    
    func saveConfig() {
        if let encoded = try? JSONEncoder().encode(tabs) {
            let key = "\(userDefaultsKey)\(currentServerSuffix)"
            UserDefaults.standard.set(encoded, forKey: key)
        }
    }
    
    // MARK: - Detail Views Sort Persistence
    
    // We need to fix the missing methods first if they are expected.
    // But let's focus on the user request: Detail View Sort Order.
    
    // Helper to get sort option for a tab (checks session first, then default)
    func getSortOption(for tab: AppTab) -> String? {
        if let sessionOption = sessionSortOptions[tab] {
            return sessionOption
        }
        return getPersistentSortOption(for: tab)
    }
    
    // Helper to get ONLY the persistent default sort option
    func getPersistentSortOption(for tab: AppTab) -> String? {
        return tabs.first(where: { $0.id == tab })?.defaultSortOption
    }

    /// Scenes: value shown in Settings › Default Sorting, then current session sort if persistent is missing/invalid.
    /// Used when a saved filter / preset has no usable embedded `sortRaw`.
    func resolvedScenesSortFallbackFromTabConfig() -> StashDBViewModel.SceneSortOption {
        if let raw = getPersistentSortOption(for: .scenes),
           !raw.isEmpty,
           let o = StashDBViewModel.SceneSortOption(rawValue: raw) {
            return o
        }
        if let raw = getSortOption(for: .scenes),
           !raw.isEmpty,
           let o = StashDBViewModel.SceneSortOption(rawValue: raw) {
            return o
        }
        return .dateDesc
    }

    /// Detail views that list scenes (performer, studio, …): persistent detail sort, then session detail sort, then global scenes default.
    func resolvedDetailSceneSortFallback(for context: String) -> StashDBViewModel.SceneSortOption {
        if let raw = getPersistentDetailSortOption(for: context),
           !raw.isEmpty,
           let o = StashDBViewModel.SceneSortOption(rawValue: raw) {
            return o
        }
        if let raw = getDetailSortOption(for: context),
           !raw.isEmpty,
           let o = StashDBViewModel.SceneSortOption(rawValue: raw) {
            return o
        }
        return resolvedScenesSortFallbackFromTabConfig()
    }
    
    // Helper to set sort option for a tab (session only)
    func setSortOption(for tab: AppTab, option: String) {
        sessionSortOptions[tab] = option
        objectWillChange.send()
    }
    
    // Helper to set persistent default sort option (from Settings)
    func setPersistentSortOption(for tab: AppTab, option: String) {
        if let index = tabs.firstIndex(where: { $0.id == tab }) {
            tabs[index].defaultSortOption = option
            sessionSortOptions[tab] = option
            saveConfig()
            NotificationCenter.default.post(
                name: NSNotification.Name("DefaultSortChanged"),
                object: nil,
                userInfo: ["tab": tab.rawValue]
            )
        }
    }
    
    // Helper to get default filter for a tab
    func getDefaultFilterId(for tab: AppTab) -> String? {
        return tabs.first(where: { $0.id == tab })?.defaultFilterId
    }

    func getDefaultFilterName(for tab: AppTab) -> String? {
        return tabs.first(where: { $0.id == tab })?.defaultFilterName
    }

    // Helper to set default filter for a tab
    func setDefaultFilter(for tab: AppTab, filterId: String?, filterName: String?) {
        if let index = tabs.firstIndex(where: { $0.id == tab }) {
            tabs[index].defaultFilterId = filterId
            tabs[index].defaultFilterName = filterName
            saveConfig()
            
            // Notify listeners that the default filter has changed
            NotificationCenter.default.post(
                name: NSNotification.Name("DefaultFilterChanged"),
                object: nil,
                userInfo: ["tab": tab.id]
            )
        }
    }
    
    // Helper to get default marker filter for a tab
    func getDefaultMarkerFilterId(for tab: AppTab) -> String? {
        return tabs.first(where: { $0.id == tab })?.defaultMarkerFilterId
    }

    func getDefaultMarkerFilterName(for tab: AppTab) -> String? {
        return tabs.first(where: { $0.id == tab })?.defaultMarkerFilterName
    }

    // Helper to set default marker filter for a tab
    func setDefaultMarkerFilter(for tab: AppTab, filterId: String?, filterName: String?) {
        if let index = tabs.firstIndex(where: { $0.id == tab }) {
            tabs[index].defaultMarkerFilterId = filterId
            tabs[index].defaultMarkerFilterName = filterName
            saveConfig()
            
            // Notify listeners that the default filter has changed
            NotificationCenter.default.post(
                name: NSNotification.Name("DefaultFilterChanged"),
                object: nil,
                userInfo: ["tab": tab.id]
            )
        }
    }
    
    // Helper to get default clip filter for a tab
    func getDefaultClipFilterId(for tab: AppTab) -> String? {
        return tabs.first(where: { $0.id == tab })?.defaultClipFilterId
    }

    func getDefaultClipFilterName(for tab: AppTab) -> String? {
        return tabs.first(where: { $0.id == tab })?.defaultClipFilterName
    }

    // Helper to set default clip filter for a tab
    func setDefaultClipFilter(for tab: AppTab, filterId: String?, filterName: String?) {
        if let index = tabs.firstIndex(where: { $0.id == tab }) {
            tabs[index].defaultClipFilterId = filterId
            tabs[index].defaultClipFilterName = filterName
            saveConfig()

            NotificationCenter.default.post(
                name: NSNotification.Name("DefaultFilterChanged"),
                object: nil,
                userInfo: ["tab": tab.id]
            )
        }
    }

    func getDefaultVerticalFilterId(for tab: AppTab) -> String? {
        tabs.first(where: { $0.id == tab })?.defaultVerticalFilterId
    }

    func setDefaultVerticalFilter(for tab: AppTab, filterId: String?, filterName: String?) {
        guard let index = tabs.firstIndex(where: { $0.id == tab }) else { return }
        tabs[index].defaultVerticalFilterId = filterId
        tabs[index].defaultVerticalFilterName = filterName
        saveConfig()
        NotificationCenter.default.post(name: NSNotification.Name("DefaultFilterChanged"), object: nil, userInfo: ["tab": tab.id])
    }

    // Helper to get default preview filter for a tab
    func getDefaultPreviewFilterId(for tab: AppTab) -> String? {
        return tabs.first(where: { $0.id == tab })?.defaultPreviewFilterId
    }

    func getDefaultPreviewFilterName(for tab: AppTab) -> String? {
        return tabs.first(where: { $0.id == tab })?.defaultPreviewFilterName
    }

    // Helper to set default preview filter for a tab
    func setDefaultPreviewFilter(for tab: AppTab, filterId: String?, filterName: String?) {
        if let index = tabs.firstIndex(where: { $0.id == tab }) {
            tabs[index].defaultPreviewFilterId = filterId
            tabs[index].defaultPreviewFilterName = filterName
            saveConfig()

            NotificationCenter.default.post(
                name: NSNotification.Name("DefaultFilterChanged"),
                object: nil,
                userInfo: ["tab": tab.id]
            )
        }
    }

    func getDetailSortOption(for context: String) -> String? {
        if let sessionOption = sessionDetailSortOptions[context] {
            return sessionOption
        }
        return getPersistentDetailSortOption(for: context)
    }

    // Helper to get ONLY the persistent default detail sort option
    func getPersistentDetailSortOption(for context: String) -> String? {
        return detailViews.first(where: { $0.id.rawValue == context })?.defaultSortOption
    }

    func setDetailSortOption(for context: String, option: String) {
        sessionDetailSortOptions[context] = option
        objectWillChange.send()
    }
    
    func setPersistentDetailSortOption(for context: String, option: String) {
        if let index = detailViews.firstIndex(where: { $0.id.rawValue == context }) {
            objectWillChange.send()
            detailViews[index].defaultSortOption = option
            sessionDetailSortOptions[context] = option
            let key = "\(detailSortKey)_\(context)\(currentServerSuffix)"
            UserDefaults.standard.set(option, forKey: key)
        }
    }
    
    func move(from source: IndexSet, to destination: Int) {
        // We only allow reordering of the top-level content tabs (excluding settings and sub-tabs)
        var configurableTabs = tabs.filter { $0.id != .settings && $0.id != .studios && $0.id != .tags && $0.id != .scenes && $0.id != .galleries && $0.id != .performers && $0.id != .dashboard && $0.id != .media && $0.id != .catalogue && $0.id != .images && $0.id != .groups && $0.id != .markers && $0.id != .magazine }
            .sorted { $0.sortOrder < $1.sortOrder }
            
        configurableTabs.move(fromOffsets: source, toOffset: destination)
        
        // Re-assign sort orders
        for (index, tab) in configurableTabs.enumerated() {
            if let originalIndex = tabs.firstIndex(where: { $0.id == tab.id }) {
                tabs[originalIndex].sortOrder = index
            }
        }
        
        saveConfig()
    }
    
    /// Magazin is stashy+ only; while locked it is no row in Settings › Home Tabs either.
    private var listsMagazineTab: Bool {
        #if os(tvOS)
        false
        #else
        StashyPlusManager.isUnlockedNow
        #endif
    }

    func moveSubTab(from source: IndexSet, to destination: Int, within parent: AppTab) {
        let filter: (TabConfig) -> Bool = {
            switch parent {
            case .catalogue:
                return $0.id == .performers || $0.id == .studios || $0.id == .tags || $0.id == .scenes || $0.id == .galleries || $0.id == .images || $0.id == .dashboard || $0.id == .groups || $0.id == .markers || ($0.id == .magazine && self.listsMagazineTab)
            case .media:
                return false
            default:
                return false
            }
        }
        
        var subTabs = tabs.filter(filter).sorted { $0.sortOrder < $1.sortOrder }
        subTabs.move(fromOffsets: source, toOffset: destination)
        
        // Ensure dashboard stays at index 0 for Statistic Card & Menu
        if parent == .catalogue {
            if let dashIdx = subTabs.firstIndex(where: { $0.id == .dashboard }) {
                let dash = subTabs.remove(at: dashIdx)
                subTabs.insert(dash, at: 0)
            }
        }
        
        for (index, tab) in subTabs.enumerated() {
            if let originalIndex = tabs.firstIndex(where: { $0.id == tab.id }) {
                tabs[originalIndex].sortOrder = index
            }
        }
        
        saveConfig()
    }
    
    func toggle(_ tab: AppTab) {
        // Prevent hiding the dashboard
        guard tab != .dashboard else { return }
        
        if let index = tabs.firstIndex(where: { $0.id == tab }) {
            tabs[index].isVisible.toggle()
            saveConfig()
        }
    }
}

/// "Count as played" clock: seconds actually watched in this playback session.
///
/// Only time that elapsed while the video was playing *and* the playhead moved forward with it
/// counts. Where playback starts (resume position, Feeds start, marker) is irrelevant, a seek
/// or skip — a playhead jump the wall clock cannot account for — adds nothing, and neither do
/// stalls (playhead not moving) or paused time. Feed it every playhead tick.
struct PlayCountWatchClock {
    /// Seconds watched so far.
    private(set) var watchedSeconds: Double = 0
    private var lastPlayhead: Double?
    private var lastUptime: TimeInterval?

    /// Highest playback rate a tick may account for (hold-to-speed-up, scrub boosts).
    private static let maxRate: Double = 4
    /// Tick jitter / decoder catch-up the playhead may run ahead of the wall clock.
    private static let jitterTolerance: Double = 0.35
    /// A gap longer than this between ticks (backgrounding, hitch) only counts this much.
    private static let maxStep: Double = 1.5

    /// Records one playhead sample. Not playing (or scrubbing) breaks the chain, so the next
    /// sample starts a fresh interval instead of crediting the gap.
    mutating func sample(playhead: Double, isPlaying: Bool,
                         now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard isPlaying, playhead.isFinite else {
            lastPlayhead = nil
            lastUptime = nil
            return
        }
        defer {
            lastPlayhead = playhead
            lastUptime = now
        }
        guard let previousPlayhead = lastPlayhead, let previousUptime = lastUptime else { return }
        let wallDelta = now - previousUptime
        let mediaDelta = playhead - previousPlayhead
        guard wallDelta > 0, mediaDelta > 0 else { return }
        // A forward jump beyond what playback could cover in that time is a seek, not watching.
        guard mediaDelta <= wallDelta * Self.maxRate + Self.jitterTolerance else { return }
        // Wall time, so slow-motion and 2x both count what the user really spent watching.
        watchedSeconds += min(wallDelta, Self.maxStep)
    }

    /// Ends the current interval (pause, seek, scrub) without resetting the total.
    mutating func breakInterval() {
        lastPlayhead = nil
        lastUptime = nil
    }

    mutating func reset() {
        self = PlayCountWatchClock()
    }
}
