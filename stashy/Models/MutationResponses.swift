//
//  MutationResponses.swift
//  stashy
//

import Foundation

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

struct SceneMarkerTimesResponse: Codable {
    let data: SceneMarkerTimesData?
}
struct SceneMarkerTimesData: Codable {
    let sceneMarkerUpdate: SceneMarkerTimesItem?
}
struct SceneMarkerTimesItem: Codable {
    let id: String
    let seconds: Double
    let end_seconds: Double?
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

// MARK: - Generic Updated Item
struct UpdatedItem: Codable {
    let id: String
    let favorite: Bool?
    let organized: Bool?
}
