//
//  StashDBViewModel+EditPerformersStudios.swift
//  stashy
//

import SwiftUI
import Combine

extension StashDBViewModel {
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
}
