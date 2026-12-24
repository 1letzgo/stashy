//
//  StudioModels.swift
//  stashy
//

import Foundation

// MARK: - Studios Models
struct SingleStudioResponse: Codable {
    let data: SingleStudioData?
}
struct SingleStudioData: Codable {
    let findStudio: Studio?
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
