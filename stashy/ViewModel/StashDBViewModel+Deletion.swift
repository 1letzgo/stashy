//
//  StashDBViewModel+Deletion.swift
//  stashy
//

import SwiftUI
import Combine

// MARK: - Entity Deletion (Performer / Studio / Tag / Group / Gallery)

extension StashDBViewModel {

    /// Notification-Name → userInfo-Key für die „<Entity>Deleted“-Benachrichtigungen.
    /// Spiegelt `"SceneDeleted"` / `userInfo["sceneId"]`.
    static let entityDeletedNotificationKeys: [(String, String)] = [
        ("PerformerDeleted", "performerId"),
        ("StudioDeleted", "studioId"),
        ("TagDeleted", "tagId"),
        ("GroupDeleted", "groupId"),
        ("GalleryDeleted", "galleryId"),
        ("SceneMarkerDeleted", "markerId")
    ]

    private struct GallerySetCoverResponse: Decodable {
        struct Payload: Decodable { let setGalleryCover: Bool? }
        let data: Payload?
    }

    /// Makes `image` the cover of one of its galleries. On success every list showing the
    /// gallery takes the new cover (`GalleryCoverUpdated`) and Home rows reload it.
    func setGalleryCover(galleryId: String, image: StashImage, completion: @escaping (Bool) -> Void) {
        let variables: [String: Any] = ["input": ["gallery_id": galleryId, "cover_image_id": image.id]]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": GraphQLQueries.gallerySetCoverMutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(false)
            return
        }
        performGraphQLQuery(query: bodyString) { (response: GallerySetCoverResponse?) in
            let ok = response?.data?.setGalleryCover == true
            if ok {
                let cover = GalleryCover(id: image.id, paths: GalleryCoverPaths(
                    thumbnail: image.paths?.thumbnail, preview: image.paths?.preview, image: image.paths?.image))
                DispatchQueue.main.async {
                    NotificationCenter.default.post(
                        name: NSNotification.Name("GalleryCoverUpdated"), object: nil,
                        userInfo: ["galleryId": galleryId, "cover": cover])
                }
                Self.postEntityUpdated("GalleryUpdated", key: "galleryId", id: galleryId)
            }
            completion(ok)
        }
    }

    /// A gallery got a new cover: every gallery list of this view model shows it at once.
    func patchGalleryCoverInLists(galleryId: String, cover: GalleryCover) {
        func patch(_ list: inout [Gallery]) {
            guard let index = list.firstIndex(where: { $0.id == galleryId }), list[index].cover != cover else { return }
            list[index].cover = cover
        }
        patch(&galleries)
        patch(&performerGalleries)
        patch(&studioGalleries)
        patch(&tagGalleries)
        patch(&groupGalleries)
        for key in homeRowGalleries.keys {
            guard var row = homeRowGalleries[key] else { continue }
            patch(&row)
            if row != homeRowGalleries[key] { homeRowGalleries[key] = row }
        }
    }

    /// `<Entity>Updated` notifications: an edit (details, favorite, image) went through.
    /// Mirrors the `<Entity>Deleted` ones; posted by the mutation functions below.
    static let entityUpdatedNotificationKeys: [(String, String)] = [
        ("PerformerUpdated", "performerId"),
        ("StudioUpdated", "studioId"),
        ("GalleryUpdated", "galleryId")
    ]

    static func postEntityUpdated(_ name: String, key: String, id: String) {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: NSNotification.Name(name), object: nil, userInfo: [key: id])
        }
    }

    /// An item was edited: every Home row of this view model that shows it reloads in place
    /// (cards stay, like pull to refresh), a little later so a burst of edits is one request.
    func applyEntityUpdate(notificationName: String, id: String) {
        let kind: HomeRowContentKind
        let shows: (HomeRowKey) -> Bool
        switch notificationName {
        case "PerformerUpdated":
            kind = .performers
            shows = { [homeRowPerformers] in homeRowPerformers[$0]?.contains { $0.id == id } == true }
        case "StudioUpdated":
            kind = .studios
            shows = { [homeRowStudios] in homeRowStudios[$0]?.contains { $0.id == id } == true }
        case "GalleryUpdated":
            kind = .galleries
            shows = { [homeRowGalleries] in homeRowGalleries[$0]?.contains { $0.id == id } == true }
        default:
            return
        }
        let rows = TabManager.shared.homeRows.filter { $0.isEnabled && $0.contentKind == kind && shows($0.storeKey) }
        for row in rows where pendingHomeRowReloads.insert(row.storeKey).inserted {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                guard let self else { return }
                self.pendingHomeRowReloads.remove(row.storeKey)
                self.loadHomeRowIfNeeded(config: row, maxAge: 0)
            }
        }
    }

    /// Entfernt eine gelöschte Entity aus allen Listen dieses ViewModels.
    func applyEntityDeletion(notificationName: String, id: String) {
        switch notificationName {
        case "PerformerDeleted":
            performers.removeAll { $0.id == id }
            detailPerformers.removeAll { $0.id == id }
            totalPerformers = max(0, totalPerformers - 1)
            for rowType in homeRowPerformers.keys {
                homeRowPerformers[rowType]?.removeAll { $0.id == id }
            }
        case "StudioDeleted":
            studios.removeAll { $0.id == id }
            detailStudios.removeAll { $0.id == id }
            totalStudios = max(0, totalStudios - 1)
            for rowType in homeRowStudios.keys {
                homeRowStudios[rowType]?.removeAll { $0.id == id }
            }
        case "TagDeleted":
            tags.removeAll { $0.id == id }
            detailTags.removeAll { $0.id == id }
            totalTags = max(0, totalTags - 1)
        case "GroupDeleted":
            groups.removeAll { $0.id == id }
            detailGroups.removeAll { $0.id == id }
            totalGroups = max(0, totalGroups - 1)
        case "GalleryDeleted":
            galleries.removeAll { $0.id == id }
            totalGalleries = max(0, totalGalleries - 1)
            performerGalleries.removeAll { $0.id == id }
            studioGalleries.removeAll { $0.id == id }
            tagGalleries.removeAll { $0.id == id }
            groupGalleries.removeAll { $0.id == id }
            for rowType in homeRowGalleries.keys {
                homeRowGalleries[rowType]?.removeAll { $0.id == id }
            }
        case "SceneMarkerDeleted":
            if sceneMarkers.contains(where: { $0.id == id }) {
                sceneMarkers.removeAll { $0.id == id }
                totalSceneMarkers = max(0, totalSceneMarkers - 1)
            }
        default:
            break
        }
    }

    /// Führt eine `*Destroy`-Mutation aus und meldet Erfolg/Fehler zurück.
    /// Der Fehlertext ist bereits benutzerlesbar (für den Error-Toast).
    private func performEntityDestroy(
        mutation: String,
        variables: [String: Any],
        resultField: String,
        notificationName: String,
        userInfoKey: String,
        entityId: String,
        extraUserInfo: [String: Any] = [:],
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        Task { @MainActor in
            do {
                let data = try await GraphQLClient.shared.executeRaw(query: mutation, variables: variables)
                let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]

                if let errors = json?["errors"] as? [[String: Any]],
                   let message = errors.compactMap({ $0["message"] as? String }).first {
                    completion(.failure(GraphQLNetworkError.graphQLError(message: message)))
                    return
                }

                guard let payload = json?["data"] as? [String: Any],
                      let value = payload[resultField],
                      !(value is NSNull) else {
                    completion(.failure(GraphQLNetworkError.graphQLError(message: tr("error_delete"))))
                    return
                }

                if let ok = value as? Bool, ok == false {
                    completion(.failure(GraphQLNetworkError.graphQLError(message: tr("error_delete"))))
                    return
                }

                NotificationCenter.default.post(
                    name: NSNotification.Name(notificationName),
                    object: nil,
                    userInfo: extraUserInfo.merging([userInfoKey: entityId]) { _, new in new }
                )
                completion(.success(()))
            } catch {
                AppLog.error("Entity delete failed (\(resultField)): \(error.localizedDescription)")
                completion(.failure(error))
            }
        }
    }

    func deletePerformer(performerId: String, completion: @escaping (Result<Void, Error>) -> Void) {
        performEntityDestroy(
            mutation: GraphQLQueries.performerDestroyMutation,
            variables: ["id": performerId],
            resultField: "performerDestroy",
            notificationName: "PerformerDeleted",
            userInfoKey: "performerId",
            entityId: performerId,
            completion: completion
        )
    }

    func deleteStudio(studioId: String, completion: @escaping (Result<Void, Error>) -> Void) {
        performEntityDestroy(
            mutation: GraphQLQueries.studioDestroyMutation,
            variables: ["id": studioId],
            resultField: "studioDestroy",
            notificationName: "StudioDeleted",
            userInfoKey: "studioId",
            entityId: studioId,
            completion: completion
        )
    }

    func deleteTag(tagId: String, completion: @escaping (Result<Void, Error>) -> Void) {
        performEntityDestroy(
            mutation: GraphQLQueries.tagDestroyMutation,
            variables: ["id": tagId],
            resultField: "tagDestroy",
            notificationName: "TagDeleted",
            userInfoKey: "tagId",
            entityId: tagId,
            completion: completion
        )
    }

    func deleteGroup(groupId: String, completion: @escaping (Result<Void, Error>) -> Void) {
        performEntityDestroy(
            mutation: GraphQLQueries.groupDestroyMutation,
            variables: ["id": groupId],
            resultField: "groupDestroy",
            notificationName: "GroupDeleted",
            userInfoKey: "groupId",
            entityId: groupId,
            completion: completion
        )
    }

    /// Deletes one scene marker (the scene and its files stay). On success `SceneMarkerDeleted`
    /// (`markerId`, `sceneId`) goes out: marker lists and Feeds › Markers drop it (every view
    /// model, `applyEntityDeletion`), an open scene page drops it from its strip and time bar.
    func deleteSceneMarker(_ marker: SceneMarker, sceneId: String?, completion: @escaping (Result<Void, Error>) -> Void) {
        let sceneId = sceneId ?? marker.scene?.id
        performEntityDestroy(
            mutation: GraphQLQueries.sceneMarkerDestroyMutation,
            variables: ["id": marker.id],
            resultField: "sceneMarkerDestroy",
            notificationName: "SceneMarkerDeleted",
            userInfoKey: "markerId",
            entityId: marker.id,
            extraUserInfo: sceneId.map { ["sceneId": $0] } ?? [:],
            completion: { result in
                // Feeds › Scenes draws its time-bar dots from this cache, not from the scene.
                if case .success = result, let sceneId {
                    FeedsMarkerTimes.remove(marker.seconds, for: sceneId)
                }
                completion(result)
            }
        )
    }

    /// Löscht nur den Gallery-Datensatz: `delete_file` bleibt bewusst `false`,
    /// generierte Artefakte werden aufgeräumt.
    func deleteGallery(galleryId: String, completion: @escaping (Result<Void, Error>) -> Void) {
        performEntityDestroy(
            mutation: GraphQLQueries.galleryDestroyMutation,
            variables: [
                "ids": [galleryId],
                "deleteFile": false,
                "deleteGenerated": true
            ],
            resultField: "galleryDestroy",
            notificationName: "GalleryDeleted",
            userInfoKey: "galleryId",
            entityId: galleryId,
            completion: completion
        )
    }
}

// MARK: - Scene Deletion
extension StashDBViewModel {
    func deleteSceneWithFiles(scene: Scene, completion: @escaping (Bool) -> Void) {
        guard let config = ServerConfigManager.shared.loadConfig(),
              config.hasValidConfig else {
            completion(false)
            return
        }

        let fileIds = scene.files?.compactMap { $0.id } ?? []
        let sceneId = scene.id
        let sceneMutation = """
        mutation {
            sceneDestroy(input: { id: "\(sceneId)" })
        }
        """

        let sceneRequestBody: [String: Any] = ["query": sceneMutation]

        guard let url = URL(string: "\(config.baseURL)/graphql"),
              let sceneJsonData = try? JSONSerialization.data(withJSONObject: sceneRequestBody) else {
            completion(false)
            return
        }

        var request = stashRequest(to: url, config: config)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = sceneJsonData

        StashNetworking.session.dataTask(with: request) { [weak self] data, response, error in
            if let error = error {
                AppLog.error("Network error during scene deletion: \(error.localizedDescription)")
                DispatchQueue.main.async { completion(false) }
                return
            }

            guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200,
                  let data = data,
                  let jsonResponse = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any],
                  let dataDict = jsonResponse["data"] as? [String: Any],
                  dataDict["sceneDestroy"] != nil else {
                DispatchQueue.main.async { completion(false) }
                return
            }

            if !fileIds.isEmpty {
                Task { @MainActor [weak self] in
                    self?.deleteSceneFiles(fileIds: fileIds, config: config) { success in
                        DispatchQueue.main.async {
                            if success {
                                NotificationCenter.default.post(name: NSNotification.Name("SceneDeleted"), object: nil, userInfo: ["sceneId": sceneId])
                            }
                            completion(success)
                        }
                    }
                }
            } else {
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: NSNotification.Name("SceneDeleted"), object: nil, userInfo: ["sceneId": sceneId])
                    completion(true)
                }
            }
        }.resume()
    }

    func deleteSceneFiles(fileIds: [String], config: ServerConfig, completion: @escaping (Bool) -> Void) {
        let filesMutation = GraphQLQueries.deleteFilesMutation

        let variables: [String: Any] = ["ids": fileIds]
        let requestBody: [String: Any] = ["query": filesMutation, "variables": variables]

        guard let url = URL(string: "\(config.baseURL)/graphql"),
              let jsonData = try? JSONSerialization.data(withJSONObject: requestBody) else {
            completion(false)
            return
        }

        var request = stashRequest(to: url, config: config)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = jsonData

        StashNetworking.session.dataTask(with: request) { data, response, error in
            if let error = error {
                AppLog.error("Network error during file deletion: \(error.localizedDescription)")
                DispatchQueue.main.async { completion(false) }
                return
            }

            DispatchQueue.main.async {
                completion((response as? HTTPURLResponse)?.statusCode == 200)
            }
        }.resume()
    }
}
