//
//  StashDBViewModel+EditImages.swift
//  stashy
//

import Foundation

extension StashDBViewModel {
    func updateImageRating(imageId: String, rating100: Int?, completion: @escaping (Bool) -> Void) {
        let mutation = GraphQLQueries.imageUpdateRatingMutation
        
        let variables: [String: Any] = [
            "input": [
                "id": imageId,
                "rating100": rating100 as Any
            ]
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(false)
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: ImageUpdateResponse?) in
            if let _ = response?.data?.imageUpdate {
                DispatchQueue.main.async {
                    self.patchImageRatingInLists(imageId: imageId, rating100: rating100)
                    var userInfo: [String: Any] = ["imageId": imageId]
                    if let rating100 {
                        userInfo["rating100"] = rating100
                    }
                    if let image = self.imageInLists(id: imageId) {
                        let title = image.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        if !title.isEmpty {
                            userInfo["title"] = title
                        }
                        if let thumb = image.paths?.thumbnail ?? image.paths?.preview ?? image.paths?.image {
                            userInfo["thumbnailPath"] = thumb
                        }
                    }
                    NotificationCenter.default.post(
                        name: NSNotification.Name("ImageRatingUpdated"),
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

    func incrementImageOCounter(imageId: String, completion: ((Int?) -> Void)? = nil) {
        let mutation = """
        {
          "query": "mutation ImageIncrementO($id: ID!) { imageIncrementO(id: $id) }",
          "variables": { "id": "\(imageId)" }
        }
        """
        
        AppLog.debug("📷 IMAGE O: Sending increment mutation for image \(imageId)")
        performGraphQLMutationSilent(query: mutation) { result in
            if let result = result,
               let data = result["data"]?.value as? [String: Any],
               let count = data["imageIncrementO"] as? Int {
                AppLog.debug("✅ IMAGE O: Success for image \(imageId). New count: \(count)")
                DispatchQueue.main.async {
                    self.patchImageOCounterInLists(imageId: imageId, oCounter: count)
                    NotificationCenter.default.post(
                        name: NSNotification.Name("ImageOCounterUpdated"),
                        object: nil,
                        userInfo: ["imageId": imageId, "oCounter": count]
                    )
                    completion?(count)
                }
            } else {
                AppLog.error("❌ IMAGE O: Failed for image \(imageId)")
                DispatchQueue.main.async {
                    completion?(nil)
                }
            }
        }
    }
    
    func updateImageOCounter(imageId: String, oCounter: Int?, completion: @escaping (Bool) -> Void) {
        let mutation = GraphQLQueries.imageUpdateOCounterMutation
        
        let variables: [String: Any] = [
            "input": [
                "id": imageId,
                "o_counter": oCounter as Any
            ]
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(false)
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: ImageUpdateResponse?) in
            if let _ = response?.data?.imageUpdate {
                DispatchQueue.main.async {
                    if let oCounter {
                        self.patchImageOCounterInLists(imageId: imageId, oCounter: oCounter)
                        NotificationCenter.default.post(
                            name: NSNotification.Name("ImageOCounterUpdated"),
                            object: nil,
                            userInfo: ["imageId": imageId, "oCounter": oCounter]
                        )
                    }
                }
                completion(true)
            } else {
                completion(false)
            }
        }
    }

    /// Sends only `id` + `performer_ids`; every other image field stays untouched.
    func updateImagePerformers(imageId: String, performerIds: [String], completion: @escaping (Bool) -> Void) {
        let mutation = GraphQLQueries.imageUpdatePerformersMutation
        let variables: [String: Any] = ["input": ["id": imageId, "performer_ids": performerIds]]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(false); return
        }
        performGraphQLQuery(query: bodyString) { (response: ImageUpdateResponse?) in
            completion(response?.data?.imageUpdate != nil)
        }
    }
}
