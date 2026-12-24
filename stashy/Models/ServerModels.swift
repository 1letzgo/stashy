//
//  ServerModels.swift
//  stashy
//

import SwiftUI
import Combine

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
/// Stash's built-in scraper (`pkg/scraper/autotag.go`: id `builtin_autotag`, name "Auto Tag",
/// scrapes scenes by fragment). Every server registers it, so Identify runs without a
/// stash-box. Outside the view model so the iOS settings model can read it off the main actor.
enum StashIdentifyAutoTag {
    static let scraperID = "builtin_autotag"
    static let name = "Auto Tag"
    /// The options Stash's Identify dialog gives Auto Tag when nothing is saved
    /// ("don't set organised by default", `IdentifyDialog.tsx`).
    static var defaultSourceOptions: [String: Any] {
        ["setOrganized": false, "skipMultipleMatches": true, "skipSingleNamePerformers": true]
    }
}
struct StashIdentifySourceRef: Codable {
    let stash_box_endpoint: String?
    let stash_box_index: Int?
    let scraper_id: String?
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
