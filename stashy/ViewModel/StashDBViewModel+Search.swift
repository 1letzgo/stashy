//
//  StashDBViewModel+Search.swift
//  stashy
//

import SwiftUI
import Combine

extension StashDBViewModel {
    func clearSearchResults() {
        scenes = []
        performers = []
        studios = []
        tags = []
        groups = []
        galleries = []
    }
}

// MARK: - Universal Search Async Methods

extension StashDBViewModel {
    
    func searchPerformersAsync(query: String, limit: Int = 5) async -> [Performer] {
        await withCheckedContinuation { continuation in
            let graphqlQuery = GraphQLQueries.queryWithFragments("findPerformers")
            
            let body: [String: Any] = [
                "query": graphqlQuery,
                "variables": [
                    "filter": [
                        "q": query,
                        "per_page": limit,
                        "page": 1,
                        "sort": "name",
                        "direction": "ASC"
                    ]
                ]
            ]
            
            guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
                  let bodyString = String(data: bodyData, encoding: .utf8) else {
                continuation.resume(returning: [])
                return
            }
            
            performGraphQLQuery(query: bodyString) { (response: PerformersResponse?) in
                continuation.resume(returning: response?.data?.findPerformers.performers ?? [])
            }
        }
    }
    
    func searchStudiosAsync(query: String, limit: Int = 5) async -> [Studio] {
        await withCheckedContinuation { continuation in
            let graphqlQuery = GraphQLQueries.queryWithFragments("findStudios")
            
            let body: [String: Any] = [
                "query": graphqlQuery,
                "variables": [
                    "filter": [
                        "q": query,
                        "per_page": limit,
                        "page": 1,
                        "sort": "name",
                        "direction": "ASC"
                    ]
                ]
            ]
            
            guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
                  let bodyString = String(data: bodyData, encoding: .utf8) else {
                continuation.resume(returning: [])
                return
            }
            
            performGraphQLQuery(query: bodyString) { (response: StudiosResponse?) in
                continuation.resume(returning: response?.data?.findStudios.studios ?? [])
            }
        }
    }
    
    func searchGroupsAsync(query: String, limit: Int = 5) async -> [StashGroup] {
        await withCheckedContinuation { continuation in
            let graphqlQuery = GraphQLQueries.queryWithFragments("findGroups")
            
            let body: [String: Any] = [
                "query": graphqlQuery,
                "variables": [
                    "filter": [
                        "q": query,
                        "per_page": limit,
                        "page": 1,
                        "sort": "name",
                        "direction": "ASC"
                    ]
                ]
            ]
            
            guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
                  let bodyString = String(data: bodyData, encoding: .utf8) else {
                continuation.resume(returning: [])
                return
            }
            
            performGraphQLQuery(query: bodyString) { (response: GroupsResponse?) in
                continuation.resume(returning: response?.data?.findGroups.groups ?? [])
            }
        }
    }
    
    func searchTagsAsync(query: String, limit: Int = 5) async -> [Tag] {
        await withCheckedContinuation { continuation in
            let graphqlQuery = GraphQLQueries.queryWithFragments("findTags")

            let body: [String: Any] = [
                "query": graphqlQuery,
                "variables": [
                    "filter": [
                        "q": query,
                        "per_page": limit,
                        "page": 1,
                        // Most-used first (same field as Tags catalog scene-count sort).
                        "sort": TagSortOption.sceneCountDesc.sortField,
                        "direction": TagSortOption.sceneCountDesc.direction
                    ]
                ]
            ]
            
            guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
                  let bodyString = String(data: bodyData, encoding: .utf8) else {
                continuation.resume(returning: [])
                return
            }
            
            performGraphQLQuery(query: bodyString) { (response: TagsResponse?) in
                continuation.resume(returning: response?.data?.findTags.tags ?? [])
            }
        }
    }
    
    /// Main search for scenes: Stash's `q` (title, details, path, …) plus a match on the studio
    /// code, which `q` does not cover. Exact code hits lead, then the `q` hits, then partial code hits.
    func searchScenesAsync(query: String, limit: Int = 5) async -> [Scene] {
        async let textHits = searchScenesByTextAsync(query: query, limit: limit)
        async let codeHits = searchScenesByCodeAsync(query: query, limit: limit)
        return Self.mergeSceneSearchResults(textHits: await textHits, codeHits: await codeHits, query: query, limit: limit)
    }

    /// Merges the `q` results with the studio-code results, without duplicates.
    nonisolated static func mergeSceneSearchResults(textHits: [Scene], codeHits: [SceneCodeSearchHit], query: String, limit: Int) -> [Scene] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let isExact: (SceneCodeSearchHit) -> Bool = {
            ($0.code ?? "").trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(needle) == .orderedSame
        }
        var seen = Set<String>()
        var merged: [Scene] = []
        let ordered = codeHits.filter(isExact).map(\.scene) + textHits + codeHits.filter { !isExact($0) }.map(\.scene)
        for scene in ordered where seen.insert(scene.id).inserted {
            merged.append(scene)
        }
        return Array(merged.prefix(limit))
    }

    /// Scenes whose studio code contains the query (`code` criterion, INCLUDES — Stash ≥ 0.18).
    func searchScenesByCodeAsync(query: String, limit: Int = 5) async -> [SceneCodeSearchHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return await withCheckedContinuation { continuation in
            let body: [String: Any] = [
                "query": GraphQLQueries.queryWithFragments("findScenesByCode"),
                "variables": [
                    "scene_filter": ["code": ["value": trimmed, "modifier": "INCLUDES"]],
                    "filter": [
                        "per_page": limit,
                        "page": 1,
                        "sort": "date",
                        "direction": "DESC"
                    ]
                ]
            ]
            guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
                  let bodyString = String(data: bodyData, encoding: .utf8) else {
                continuation.resume(returning: [])
                return
            }
            performGraphQLQuery(query: bodyString) { (response: SceneCodeSearchResponse?) in
                continuation.resume(returning: response?.data?.findScenes?.scenes ?? [])
            }
        }
    }

    private func searchScenesByTextAsync(query: String, limit: Int) async -> [Scene] {
        await withCheckedContinuation { continuation in
            let graphqlQuery = GraphQLQueries.queryWithFragments("findScenes")
            
            let body: [String: Any] = [
                "query": graphqlQuery,
                "variables": [
                    "filter": [
                        "q": query,
                        "per_page": limit,
                        "page": 1,
                        "sort": "date",
                        "direction": "DESC"
                    ]
                ]
            ]
            
            guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
                  let bodyString = String(data: bodyData, encoding: .utf8) else {
                continuation.resume(returning: [])
                return
            }
            
            performGraphQLQuery(query: bodyString) { (response: AltScenesResponse?) in
                continuation.resume(returning: response?.data?.findScenes?.scenes ?? [])
            }
        }
    }

    func searchImagesAsync(query: String, limit: Int = 5) async -> [StashImage] {
        await withCheckedContinuation { continuation in
            let graphqlQuery = GraphQLQueries.queryWithFragments("findImages")

            let body: [String: Any] = [
                "query": graphqlQuery,
                "variables": [
                    "filter": [
                        "q": query,
                        "per_page": limit,
                        "page": 1,
                        "sort": "date",
                        "direction": "DESC"
                    ]
                ]
            ]

            guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
                  let bodyString = String(data: bodyData, encoding: .utf8) else {
                continuation.resume(returning: [])
                return
            }

            performGraphQLQuery(query: bodyString) { (response: GalleryImagesResponse?) in
                continuation.resume(returning: response?.data?.findImages.images ?? [])
            }
        }
    }
    
    func searchGalleriesAsync(query: String, limit: Int = 5) async -> [Gallery] {
        await withCheckedContinuation { continuation in
            let graphqlQuery = GraphQLQueries.queryWithFragments("findGalleries")
            
            let body: [String: Any] = [
                "query": graphqlQuery,
                "variables": [
                    "filter": [
                        "q": query,
                        "per_page": limit,
                        "page": 1,
                        "sort": "date",
                        "direction": "DESC"
                    ]
                ]
            ]
            
            guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
                  let bodyString = String(data: bodyData, encoding: .utf8) else {
                continuation.resume(returning: [])
                return
            }
            
            performGraphQLQuery(query: bodyString) { (response: GalleriesResponse?) in
                continuation.resume(returning: response?.data?.findGalleries.galleries ?? [])
            }
        }
    }

    func searchMarkersAsync(query: String, limit: Int = 5) async -> [SceneMarker] {
        await withCheckedContinuation { continuation in
            let graphqlQuery = GraphQLQueries.queryWithFragments("findSceneMarkers")
            
            let body: [String: Any] = [
                "query": graphqlQuery,
                "variables": [
                    "filter": [
                        "q": query,
                        "per_page": limit,
                        "page": 1,
                        "sort": "title",
                        "direction": "ASC"
                    ]
                ]
            ]
            
            guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
                  let bodyString = String(data: bodyData, encoding: .utf8) else {
                continuation.resume(returning: [])
                return
            }
            
            performGraphQLQuery(query: bodyString) { (response: MarkersResponse?) in
                continuation.resume(returning: response?.data?.findSceneMarkers.scene_markers ?? [])
            }
        }
    }
    
}
