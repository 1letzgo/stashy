//
//  StashDBViewModel+EditGalleries.swift
//  stashy
//

import Foundation

extension StashDBViewModel {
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
