//
//  StashDBViewModel+EditScenes.swift
//  stashy
//

import SwiftUI
import Combine

extension StashDBViewModel {
    func showScene(sceneId: String) {
        // Implement logic to show scene details or play it
        AppLog.debug("Show scene not implemented")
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
    func updateSceneGalleries(sceneId: String, galleryIds: [String], completion: @escaping (Bool) -> Void) {
        let mutation = GraphQLQueries.sceneUpdateGalleriesMutation
        let variables: [String: Any] = ["input": ["id": sceneId, "gallery_ids": galleryIds]]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else { completion(false); return }
        performGraphQLQuery(query: bodyString) { (response: SceneUpdateResponse?) in
            completion(response?.data?.sceneUpdate != nil)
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
}
