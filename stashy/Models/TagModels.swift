//
//  TagModels.swift
//  stashy
//

import Foundation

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

    /// The `Tag` count the picker's query asks for.
    var countField: String {
        switch self {
        case .scenes: return "scene_count"
        case .performers: return "performer_count"
        case .galleries: return "gallery_count"
        case .images: return "image_count"
        case .groups: return "group_count"
        case .markers: return "scene_marker_count"
        }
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
