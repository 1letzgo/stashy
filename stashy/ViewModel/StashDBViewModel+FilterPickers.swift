//
//  StashDBViewModel+FilterPickers.swift
//  stashy
//

import Foundation

extension StashDBViewModel {
    /// Which studios to list in live-filter dropdowns (`findStudios` + count filter + client sort).
    enum LiveFilterStudioPickerMode {
        /// Studios with at least one scene; sorted by scene count (desc).
        case scenesHasScenes
        /// Studios with at least one image; sorted by image count (desc).
        case imagesHasImages
        /// Studios with at least one gallery; sorted by gallery count (desc).
        case galleriesHasGalleries
    }
    
    func fetchAllPerformers(completion: @escaping ([Performer]) -> Void) {
        let query = GraphQLQueries.queryWithFragments("findPerformers")
        let variables: [String: Any] = [
            "filter": ["per_page": 1000, "sort": "scenes_count", "direction": "DESC"],
            "performer_filter": [:]
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion([]); return
        }
        performGraphQLQuery(query: bodyString) { (response: PerformersResponse?) in
            completion(response?.data?.findPerformers.performers ?? [])
        }
    }

    /// `allByName`: every studio in name order (the parent studio picker) instead of the
    /// 1000 with the most scenes.
    func fetchAllStudios(allByName: Bool = false, completion: @escaping ([Studio]) -> Void) {
        let query = GraphQLQueries.queryWithFragments("findStudios")
        let variables: [String: Any] = [
            "filter": allByName
                ? ["per_page": -1, "sort": "name", "direction": "ASC"]
                : ["per_page": 1000, "sort": "scenes_count", "direction": "DESC"],
            "studio_filter": [:]
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion([]); return
        }
        performGraphQLQuery(query: bodyString) { (response: StudiosResponse?) in
            completion(response?.data?.findStudios.studios ?? [])
        }
    }

    /// Max rows returned for studio/tag live-filter dropdown queries — top N by the relevant count on the server (groups use a separate larger page size).
    private static let sceneLiveFilterPickerMaxResults = 50

    /// Studios suitable for live-filter dropdowns (has scenes / images / galleries); top ``sceneLiveFilterPickerMaxResults`` by the relevant count.
    func fetchStudiosForLiveFilterPicker(mode: LiveFilterStudioPickerMode, completion: @escaping ([Studio]) -> Void) {
        let query = GraphQLQueries.queryWithFragments("findStudios")
        let studioFilter: [String: Any]
        let sortField: String
        switch mode {
        case .scenesHasScenes:
            studioFilter = ["scene_count": ["value": 0, "modifier": "GREATER_THAN"]]
            sortField = "scenes_count"
        case .imagesHasImages:
            studioFilter = ["image_count": ["value": 0, "modifier": "GREATER_THAN"]]
            sortField = "images_count"
        case .galleriesHasGalleries:
            studioFilter = ["gallery_count": ["value": 0, "modifier": "GREATER_THAN"]]
            sortField = "galleries_count"
        }
        let variables: [String: Any] = [
            "filter": [
                "page": 1,
                "per_page": Self.sceneLiveFilterPickerMaxResults,
                "sort": sortField,
                "direction": "DESC"
            ],
            "studio_filter": sanitizeFilter(studioFilter)
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            Task { @MainActor in completion([]) }
            return
        }
        performGraphQLQuery(query: bodyString) { (response: StudiosResponse?) in
            var list = response?.data?.findStudios.studios ?? []
            switch mode {
            case .scenesHasScenes:
                list.sort { $0.sceneCount > $1.sceneCount }
            case .imagesHasImages:
                list.sort { ($0.imageCount ?? 0) > ($1.imageCount ?? 0) }
            case .galleriesHasGalleries:
                list.sort { ($0.galleryCount ?? 0) > ($1.galleryCount ?? 0) }
            }
            Task { @MainActor in completion(list) }
        }
    }

    /// Tags that appear on at least one scene — for scene live-filter pickers; sorted by `scene_count` desc.
    func fetchTagsForSceneLiveFilterPicker(completion: @escaping ([Tag]) -> Void) {
        let query = GraphQLQueries.queryWithFragments("findTags")
        let variables: [String: Any] = [
            "filter": [
                "page": 1,
                "per_page": Self.sceneLiveFilterPickerMaxResults,
                "sort": "scenes_count",
                "direction": "DESC"
            ],
            "tag_filter": sanitizeFilter([
                "scene_count": ["value": 0, "modifier": "GREATER_THAN"]
            ])
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            Task { @MainActor in completion([]) }
            return
        }
        performGraphQLQuery(query: bodyString) { (response: TagsResponse?) in
            let list = response?.data?.findTags.tags ?? []
            Task { @MainActor in completion(list) }
        }
    }

    /// Tags that appear on at least one image — for image live-filter pickers; sorted by `image_count` desc.
    func fetchTagsForImageLiveFilterPicker(completion: @escaping ([Tag]) -> Void) {
        let query = GraphQLQueries.queryWithFragments("findTags")
        let variables: [String: Any] = [
            "filter": [
                "page": 1,
                "per_page": Self.sceneLiveFilterPickerMaxResults,
                "sort": "images_count",
                "direction": "DESC"
            ],
            "tag_filter": sanitizeFilter([
                "image_count": ["value": 0, "modifier": "GREATER_THAN"]
            ])
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            Task { @MainActor in completion([]) }
            return
        }
        performGraphQLQuery(query: bodyString) { (response: TagsResponse?) in
            var list = response?.data?.findTags.tags ?? []
            list.sort { ($0.imageCount ?? 0) > ($1.imageCount ?? 0) }
            Task { @MainActor in completion(list) }
        }
    }

    /// Tags hanging off at least one entity of a given kind — for the criteria-editor pickers.
    /// `countField` is a `TagFilterType` count (`performer_count`, …); `nil` fetches every tag.
    private func fetchTagsForFilterPicker(
        countField: String?,
        sortField: String,
        direction: String = "DESC",
        completion: @escaping ([Tag]) -> Void
    ) {
        let query = GraphQLQueries.queryWithFragments("findTags")
        var variables: [String: Any] = [
            "filter": [
                "page": 1,
                "per_page": Self.sceneLiveFilterPickerMaxResults,
                "sort": sortField,
                "direction": direction
            ]
        ]
        if let countField {
            variables["tag_filter"] = sanitizeFilter([
                countField: ["value": 0, "modifier": "GREATER_THAN"]
            ])
        }
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            Task { @MainActor in completion([]) }
            return
        }
        performGraphQLQuery(query: bodyString) { (response: TagsResponse?) in
            let list = response?.data?.findTags.tags ?? []
            Task { @MainActor in completion(list) }
        }
    }

    /// Tags that appear on at least one performer — for `performer_tags` and the performers catalog.
    func fetchTagsForPerformerFilterPicker(completion: @escaping ([Tag]) -> Void) {
        fetchTagsForFilterPicker(
            countField: "performer_count",
            sortField: "performers_count",
            completion: completion
        )
    }

    /// Tags that appear on at least one gallery.
    func fetchTagsForGalleryFilterPicker(completion: @escaping ([Tag]) -> Void) {
        fetchTagsForFilterPicker(
            countField: "gallery_count",
            sortField: "galleries_count",
            completion: completion
        )
    }

    /// Tags that appear on at least one scene marker.
    func fetchTagsForMarkerFilterPicker(completion: @escaping ([Tag]) -> Void) {
        fetchTagsForFilterPicker(
            countField: "marker_count",
            sortField: "scene_markers_count",
            completion: completion
        )
    }

    /// Tags that appear on at least one group, the most used first.
    func fetchTagsForGroupFilterPicker(completion: @escaping ([Tag]) -> Void) {
        fetchTagsForFilterPicker(
            countField: "group_count",
            sortField: "groups_count",
            completion: completion
        )
    }

    /// Tags that appear on at least one studio. Sorted by name — `findTags` has no
    /// `studios_count` sort key, and `studio_count` is not in `TagFields`.
    func fetchTagsForStudioFilterPicker(completion: @escaping ([Tag]) -> Void) {
        fetchTagsForFilterPicker(
            countField: "studio_count",
            sortField: "name",
            direction: "ASC",
            completion: completion
        )
    }

    /// Every tag, name-sorted — for the tag hierarchy pickers (`parents` / `children`), where a
    /// parent tag may well be attached to nothing itself.
    func fetchAllTagsForFilterPicker(completion: @escaping ([Tag]) -> Void) {
        fetchTagsForFilterPicker(
            countField: nil,
            sortField: "name",
            direction: "ASC",
            completion: completion
        )
    }

    #if !os(tvOS)
    /// Top performers for the criteria-editor multi-ID pickers (iOS only — `FilterEntityOption`
    /// lives in the iOS-only Filters module).
    /// Server-side name search for the criteria-editor pickers.
    ///
    /// The cached option lists are the *most used* entries (sorted by usage count, capped per_page),
    /// so anything in the long tail is simply absent. This queries Stash by name instead, letting the
    /// picker reach entries the cached list never contained.
    func searchFilterPickerOptions(
        kind: FilterPickerOptionsStore.Kind,
        query rawQuery: String,
        limit: Int = 60,
        completion: @escaping ([FilterEntityOption]) -> Void
    ) {
        let term = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else {
            Task { @MainActor in completion([]) }
            return
        }

        let findFilter: [String: Any] = ["page": 1, "per_page": limit, "q": term]

        func run<R: Decodable>(_ queryName: String, _ extract: @escaping (R) -> [FilterEntityOption]) {
            let query = GraphQLQueries.queryWithFragments(queryName)
            guard let bodyData = try? JSONSerialization.data(
                    withJSONObject: ["query": query, "variables": ["filter": findFilter]]),
                  let bodyString = String(data: bodyData, encoding: .utf8) else {
                Task { @MainActor in completion([]) }
                return
            }
            performGraphQLQuery(
                query: bodyString,
                clearsGlobalErrorMessageOnStart: false,
                setsGlobalLoading: false
            ) { (response: R?) in
                let list = response.map(extract) ?? []
                Task { @MainActor in completion(list) }
            }
        }

        switch kind {
        // Every tag picker searches the full tag list: the cached lists are per-entity "most used"
        // slices, and re-applying that filter here would hide exactly the long-tail hits the
        // search exists for.
        case .tags, .imageTags, .performerTags, .studioTags, .galleryTags, .markerTags, .groupTags, .allTags:
            // Stash's `q` also matches tag aliases, so the hits need them for the local filter.
            run("findTagPickerOptions") { (r: TagsResponse) in
                (r.data?.findTags.tags ?? []).map {
                    FilterEntityOption(id: $0.id, name: $0.name, aliases: $0.aliases ?? [])
                }
            }
        case .studios, .imageStudios, .galleryStudios:
            run("findStudios") { (r: StudiosResponse) in
                (r.data?.findStudios.studios ?? []).map { FilterEntityOption(id: $0.id, name: $0.name) }
            }
        case .groups:
            run("findGroups") { (r: GroupsResponse) in
                (r.data?.findGroups.groups ?? []).map { FilterEntityOption(id: $0.id, name: $0.name) }
            }
        case .performers:
            run("findPerformers") { (r: PerformersResponse) in
                (r.data?.findPerformers.performers ?? []).map { FilterEntityOption(id: $0.id, name: $0.name) }
            }
        case .folders:
            fetchFolderPickerOptions(pathContains: term, limit: limit, completion: completion)
        }
    }

    /// Folders for the Folder criterion (Stash 0.32+), named by their full path like the web UI.
    /// Without a search term: the first folders by path.
    func fetchFolderPickerOptions(
        pathContains term: String? = nil,
        limit: Int = 300,
        completion: @escaping ([FilterEntityOption]) -> Void
    ) {
        guard StashServerCapabilities.supports032 else {
            Task { @MainActor in completion([]) }
            return
        }
        var variables: [String: Any] = [
            "filter": ["page": 1, "per_page": limit, "sort": "path", "direction": "ASC"]
        ]
        if let term, !term.isEmpty {
            variables["folder_filter"] = ["path": ["value": term, "modifier": "INCLUDES"]]
        }
        let query = GraphQLQueries.loadQuery(named: "findFolderPickerOptions")
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            Task { @MainActor in completion([]) }
            return
        }
        performGraphQLQuery(
            query: bodyString,
            clearsGlobalErrorMessageOnStart: false,
            setsGlobalLoading: false
        ) { (response: FolderPickerResponse?) in
            let list = (response?.data?.findFolders.folders ?? []).map { FilterEntityOption(id: $0.id, name: $0.path) }
            Task { @MainActor in completion(list) }
        }
    }

    func fetchPerformersForFilterPicker(completion: @escaping ([FilterEntityOption]) -> Void) {
        fetchAllPerformers { list in
            let options = list.map { FilterEntityOption(id: $0.id, name: $0.name) }
            Task { @MainActor in completion(options) }
        }
    }
    #endif

    /// Groups with at least one scene — for scene live-filter pickers (no 50-cap; large `per_page` like catalog).
    func fetchGroupsForSceneLiveFilterPicker(completion: @escaping ([StashGroup]) -> Void) {
        let query = GraphQLQueries.queryWithFragments("findGroups")
        let variables: [String: Any] = [
            "filter": [
                "page": 1,
                "per_page": 1000,
                "sort": "scenes_count",
                "direction": "DESC"
            ],
            "group_filter": sanitizeFilter([
                "scene_count": ["value": 0, "modifier": "GREATER_THAN"]
            ])
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            Task { @MainActor in completion([]) }
            return
        }
        performGraphQLQuery(query: bodyString) { (response: GroupsResponse?) in
            var list = response?.data?.findGroups.groups ?? []
            list.sort { ($0.scene_count ?? 0) > ($1.scene_count ?? 0) }
            Task { @MainActor in completion(list) }
        }
    }

    func fetchAllGroupsForScene(completion: @escaping ([StashGroup]) -> Void) {
        let query = GraphQLQueries.findGroupsForSceneQuery
        let variables: [String: Any] = ["filter": ["per_page": -1, "sort": "name", "direction": "ASC"]]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else { completion([]); return }
        struct Resp: Codable { let data: RData? }
        struct RData: Codable { let findGroups: RGroups }
        struct RGroups: Codable { let groups: [StashGroup] }
        performGraphQLQuery(query: bodyString) { (response: Resp?) in
            completion(response?.data?.findGroups.groups ?? [])
        }
    }

    func fetchAllGalleriesForScene(completion: @escaping ([Gallery]) -> Void) {
        fetchGalleriesForSceneEdit(performerIds: [], completion: completion)
    }

    /// Galleries for the scene-edit sheet. When `performerIds` is non-empty, only galleries
    /// that include at least one of those performers are returned (with cover thumbnails).
    func fetchGalleriesForSceneEdit(performerIds: [String], completion: @escaping ([Gallery]) -> Void) {
        let query = GraphQLQueries.findGalleriesForSceneQuery
        var variables: [String: Any] = ["filter": ["per_page": -1, "sort": "title", "direction": "ASC"]]
        if !performerIds.isEmpty {
            variables["gallery_filter"] = [
                "performers": [
                    "value": performerIds,
                    "modifier": "INCLUDES"
                ]
            ]
        }
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else { completion([]); return }
        struct Resp: Codable { let data: RData? }
        struct RData: Codable { let findGalleries: RGalleries }
        struct RGalleries: Codable { let galleries: [Gallery] }
        performGraphQLQuery(query: bodyString) { (response: Resp?) in
            completion(response?.data?.findGalleries.galleries ?? [])
        }
    }

    /// The tag picker's list: the 1000 tags used most on the kind being edited (`context`), with
    /// that kind's count. The sort decides what the cut keeps — a tag heavy on images but absent
    /// from scenes would fall outside a scene-sorted page. A server that rejects the group count
    /// or sort gets the tags by name without a count instead of an empty picker.
    func fetchAllTags(for context: TagCountContext, completion: @escaping ([Tag]) -> Void) {
        var query = GraphQLQueries.queryWithFragments("findTags")
        if let extra = context.extraCountField {
            query = query.replacingOccurrences(of: "...TagFields", with: "...TagFields\n      \(extra)")
        }
        let variables: [String: Any] = [
            "filter": [
                "per_page": 1000,
                "sort": context.sortField,
                "direction": "DESC"
            ],
            "tag_filter": [:]
        ]
        
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion([])
            return
        }
        
        performGraphQLQuery(query: bodyString) { (response: TagsResponse?) in
            if let tags = response?.data?.findTags.tags {
                completion(tags)
            } else if context.extraCountField != nil {
                self.fetchAllTagsByName { completion($0) }
            } else {
                completion([])
            }
        }
    }
}
