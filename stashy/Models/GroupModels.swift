//
//  GroupModels.swift
//  stashy
//

import Foundation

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
