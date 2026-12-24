//
//  StashDBViewModel+EditGroups.swift
//  stashy
//

import Foundation

extension StashDBViewModel {
    /// Fields the group edit sheet needs beyond the list model (aliases, duration, director,
    /// URLs, studio, tags).
    func fetchGroupEditFields(groupId: String, completion: @escaping (GroupEditFields?) -> Void) {
        let query = """
            query GroupEditFields($id: ID!) {
                findGroup(id: $id) {
                    aliases duration director urls studio { id name } tags { id name }
                    containing_groups { group { id name } description }
                }
            }
            """
        let variables: [String: Any] = ["id": groupId]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(nil)
            return
        }
        performGraphQLQuery(query: bodyString) { (response: GroupEditFieldsResponse?) in
            completion(response?.data?.findGroup)
        }
    }

    /// Every group by name with its sub-group count, for the "Containing Groups" picker of the
    /// group edit sheet. The shared filter picker list leaves out groups without scenes, and
    /// folder-like parent groups often have none.
    func fetchAllGroupsByName(completion: @escaping ([GroupPickerRow]) -> Void) {
        let query = """
            query GroupsByName {
                findGroups(filter: { per_page: -1, sort: "name", direction: ASC }) { groups { id name sub_group_count } }
            }
            """
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion([])
            return
        }
        performGraphQLQuery(query: bodyString) { (response: GroupPickerRowsResponse?) in
            completion(response?.data?.findGroups.groups ?? [])
        }
    }

    /// Ids of every group below `groupId` (sub-groups at any depth). A group may not sit in
    /// itself or in one of its own descendants, so the containing-groups picker leaves them out.
    /// Nil when the request failed.
    func fetchGroupDescendantIds(groupId: String, completion: @escaping (Set<String>?) -> Void) {
        let query = """
            query GroupDescendants($group_filter: GroupFilterType) {
                findGroups(filter: { per_page: -1 }, group_filter: $group_filter) { groups { id name } }
            }
            """
        let variables: [String: Any] = [
            "group_filter": ["containing_groups": ["value": [groupId], "modifier": "INCLUDES", "depth": -1]]
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(nil)
            return
        }
        performGraphQLQuery(query: bodyString) { (response: GroupPickerRowsResponse?) in
            guard let groups = response?.data?.findGroups.groups else { return completion(nil) }
            completion(Set(groups.map(\.id)))
        }
    }

    /// Updates group metadata shown on the detail screen (edit mode). `extra` carries further
    /// `GroupUpdateInput` keys (aliases, duration, director, studio_id, tag_ids, urls,
    /// front_image, back_image); `NSNull()` clears a field.
    func updateGroupDetails(
        groupId: String,
        name: String,
        date: String?,
        synopsis: String?,
        rating100: Int?,
        extra: [String: Any] = [:],
        completion: @escaping (Bool) -> Void
    ) {
        let mutation = GraphQLQueries.groupUpdateDetailsMutation
        var input: [String: Any] = [
            "id": groupId,
            "name": name
        ]
        input["date"] = date ?? NSNull()
        input["synopsis"] = synopsis ?? NSNull()
        input["rating100"] = rating100 ?? NSNull()
        input.merge(extra) { _, new in new }

        let variables: [String: Any] = ["input": input]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": mutation, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(false)
            return
        }
        performGraphQLQuery(query: bodyString) { (response: GroupUpdateResponse?) in
            completion(response?.data?.groupUpdate != nil)
        }
    }
}
