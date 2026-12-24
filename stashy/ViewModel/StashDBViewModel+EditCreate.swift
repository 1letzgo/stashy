//
//  StashDBViewModel+EditCreate.swift
//  stashy
//

import Foundation

extension StashDBViewModel {
    func createPerformer(name: String, completion: @escaping (Performer?) -> Void) {
        let mutation = GraphQLQueries.performerCreateMutation
        let variables: [String: Any] = ["input": ["name": name]]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else { completion(nil); return }
        performGraphQLQuery(query: bodyString) { (response: PerformerCreateResponse?) in
            completion(response?.data?.performerCreate)
        }
    }

    func createStudio(name: String, completion: @escaping (Studio?) -> Void) {
        let mutation = GraphQLQueries.studioCreateMutation
        let variables: [String: Any] = ["input": ["name": name]]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else { completion(nil); return }
        performGraphQLQuery(query: bodyString) { (response: StudioCreateResponse?) in
            completion(response?.data?.studioCreate)
        }
    }

    func createGroup(name: String, completion: @escaping (StashGroup?) -> Void) {
        let mutation = GraphQLQueries.groupCreateMutation
        let variables: [String: Any] = ["input": ["name": name]]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else { completion(nil); return }
        performGraphQLQuery(query: bodyString) { (response: GroupCreateResponse?) in
            completion(response?.data?.groupCreate)
        }
    }

    func createTag(name: String, completion: @escaping (Tag?) -> Void) {
        let mutation = GraphQLQueries.tagCreateMutation
        let variables: [String: Any] = ["input": ["name": name]]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else { completion(nil); return }
        performGraphQLQuery(query: bodyString) { (response: TagCreateResponse?) in
            completion(response?.data?.tagCreate)
        }
    }
}
