//
//  StashDBViewModel+EditTags.swift
//  stashy
//

import SwiftUI
import Combine

extension StashDBViewModel {
    // MARK: - Statistics
    // fetchStatistics already exists in file
    
    // MARK: - Mutations
    
    func toggleTagFavorite(tagId: String, favorite: Bool, completion: @escaping (Bool) -> Void) {
        let mutation = GraphQLQueries.tagUpdateFavoriteMutation
        
        let variables: [String: Any] = [
            "input": [
                "id": tagId,
                "favorite": favorite
            ]
        ]
        
        guard let bodyString = Self.requestBody(mutation, variables) else {
            completion(false)
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: TagUpdateResponse?) in
            if let _ = response?.data?.tagUpdate {
                completion(true)
            } else {
                completion(false)
            }
        }
    }

    /// Updates tag metadata shown on the detail screen (edit mode).
    /// `aliases` nil leaves them untouched (a tag loaded without them must not lose its aliases).
    /// Sets the tags a tag belongs to (empty = top level).
    func updateTagParents(tagId: String, parentIds: [String], completion: @escaping (Bool) -> Void) {
        let input: [String: Any] = ["id": tagId, "parent_ids": parentIds]
        guard let bodyString = Self.requestBody(GraphQLQueries.tagUpdateParentsMutation, ["input": input]) else {
            completion(false)
            return
        }
        performGraphQLQuery(query: bodyString) { (response: TagUpdateResponse?) in
            let ok = response?.data?.tagUpdate != nil
            // The tag moved in the hierarchy: the Tags list ("Hide sub-tags") and the sub-tag
            // sections of open tag pages reload.
            if ok { Self.postEntityUpdated("TagParentsChanged", key: "tagId", id: tagId) }
            completion(ok)
        }
    }

    /// Every tag in name order (the parent tag picker).
    func fetchAllTagsByName(completion: @escaping ([Tag]) -> Void) {
        let variables: [String: Any] = ["filter": ["per_page": -1, "sort": "name", "direction": "ASC"], "tag_filter": [:]]
        guard let bodyString = Self.requestBody(GraphQLQueries.findTagsQuery(fields: "id name child_count"), variables) else {
            completion([]); return
        }
        performGraphQLQuery(query: bodyString) { (response: TagsResponse?) in
            DispatchQueue.main.async { completion(response?.data?.findTags.tags ?? []) }
        }
    }

    func updateTagDetails(
        tagId: String,
        name: String,
        description: String?,
        aliases: [String]? = nil,
        completion: @escaping (Bool) -> Void
    ) {
        let mutation = GraphQLQueries.tagUpdateDetailsMutation
        var input: [String: Any] = [
            "id": tagId,
            "name": name
        ]
        input["description"] = description ?? NSNull()
        if let aliases { input["aliases"] = aliases }

        let variables: [String: Any] = ["input": input]
        guard let bodyString = Self.requestBody(mutation, variables) else {
            completion(false)
            return
        }
        performGraphQLQuery(query: bodyString) { (response: TagUpdateResponse?) in
            completion(response?.data?.tagUpdate != nil)
        }
    }

    /// Sets a tag's image from a URL or `data:image/...;base64,…` payload (same as Stash web / performer image).
    func setTagImage(tagId: String, image: String, completion: @escaping (Bool) -> Void) {
        let mutation = GraphQLQueries.tagUpdateImageMutation
        let variables: [String: Any] = [
            "input": [
                "id": tagId,
                "image": image
            ]
        ]
        guard let bodyString = Self.requestBody(mutation, variables) else {
            completion(false)
            return
        }
        performGraphQLQuery(query: bodyString) { (response: TagUpdateResponse?) in
            completion(response?.data?.tagUpdate != nil)
        }
    }
}
