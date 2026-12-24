//
//  StashDBViewModel+SortOptions.swift
//  stashy
//

import SwiftUI
import Combine

/// A sort option as the server understands it.
protocol ListSortOption {
    var sortField: String { get }
    /// `ASC` or `DESC`.
    var direction: String { get }
}

extension StashDBViewModel.SceneSortOption: ListSortOption {}
extension StashDBViewModel.SceneMarkerSortOption: ListSortOption {}
extension StashDBViewModel.PerformerSortOption: ListSortOption {}
extension StashDBViewModel.StudioSortOption: ListSortOption {}
extension StashDBViewModel.TagSortOption: ListSortOption {}
extension StashDBViewModel.GroupSortOption: ListSortOption {}
extension StashDBViewModel.GallerySortOption: ListSortOption {}
extension StashDBViewModel.ImageSortOption: ListSortOption {}

extension StashDBViewModel {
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
}
