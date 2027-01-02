//
//  PerformerRepository.swift
//  stashy
//
//  Created by Gemini on 16.01.26.
//

import Foundation

// MARK: - Performer Repository Protocol

protocol PerformerRepositoryProtocol {
    /// Fetches a paginated list of performers
    func fetchPerformers(
        page: Int,
        perPage: Int,
        sortBy: StashDBViewModel.PerformerSortOption,
        searchQuery: String,
        filter: StashDBViewModel.SavedFilter?
    ) async throws -> (performers: [Performer], total: Int)
}

// MARK: - Performer Repository Implementation

class PerformerRepository: PerformerRepositoryProtocol {
    
    private let graphQLClient: GraphQLClient
    
    init(graphQLClient: GraphQLClient = .shared) {
        self.graphQLClient = graphQLClient
    }
    
    // MARK: - Fetch Performers List
    
    func fetchPerformers(
        page: Int,
        perPage: Int,
        sortBy: StashDBViewModel.PerformerSortOption,
        searchQuery: String,
        filter: StashDBViewModel.SavedFilter?
    ) async throws -> (performers: [Performer], total: Int) {
        let query = GraphQLQueries.queryWithFragments("findPerformers")
        
        var performerFilter: [String: Any] = [:]
        
        // Add search filter
        if !searchQuery.isEmpty {
            performerFilter["name"] = ["value": searchQuery, "modifier": "INCLUDES"]
        }
        
        // Apply saved filter if present
        if let savedFilter = filter, let filterDict = savedFilter.filterDict {
            performerFilter = filterDict
        }
        
        var variables: [String: Any] = [
            "filter": [
                "page": page,
                "per_page": perPage,
                "sort": sortBy.sortField,
                "direction": sortBy.direction
            ]
        ]
        
        if !performerFilter.isEmpty {
            variables["performer_filter"] = performerFilter
        }
        
        let response: PerformersResponse = try await graphQLClient.execute(query: query, variables: variables)
        let performers = response.data?.findPerformers.performers ?? []
        let total = response.data?.findPerformers.count ?? 0
        return (performers, total)
    }

    // MARK: - Performer tags

    /// The performer's own tags (not the tags of their scenes). Kept out of the shared list
    /// fragment so performer lists stay light; the performer page asks for them separately.
    func fetchPerformerTags(performerId: String) async throws -> [Tag] {
        struct Response: Decodable {
            struct DataNode: Decodable { let findPerformer: PerformerNode? }
            struct PerformerNode: Decodable { let tags: [Tag]? }
            let data: DataNode?
        }
        let response: Response = try await graphQLClient.execute(
            query: GraphQLQueries.loadQuery(named: "findPerformerTags"),
            variables: ["id": performerId]
        )
        return (response.data?.findPerformer?.tags ?? [])
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: - Appears With (co-performers)

    private static let coAppearancePageSize = 1000

    /// Shared scenes, galleries and images per co-performer of `performerId` (the performer
    /// itself excluded). Pages through every scene, gallery and image of the performer, asking
    /// only for the ids it needs. An image inside a gallery both performers already share is not
    /// counted again, so a 20-picture set reads as one gallery, not 21 items.
    func fetchCoAppearanceCounts(performerId: String) async throws -> [String: CoAppearanceCounts] {
        async let scenesTask = fetchCoAppearanceRows(
            queryName: "findPerformerCoAppearances", filterKey: "scene_filter", performerId: performerId
        ) { (r: CoAppearanceScenesResponse) in
            r.data.map { ($0.findScenes.count, $0.findScenes.scenes.map { CoAppearanceRow(performers: $0.performers.map(\.id), galleries: []) }) }
        }
        async let galleriesTask = fetchCoAppearanceRows(
            queryName: "findPerformerGalleryCoAppearances", filterKey: "gallery_filter", performerId: performerId
        ) { (r: CoAppearanceGalleriesResponse) in
            r.data.map { ($0.findGalleries.count, $0.findGalleries.galleries.map { CoAppearanceRow(id: $0.id, performers: $0.performers.map(\.id), galleries: []) }) }
        }
        async let imagesTask = fetchCoAppearanceRows(
            queryName: "findPerformerImageCoAppearances", filterKey: "image_filter", performerId: performerId
        ) { (r: CoAppearanceImagesResponse) in
            r.data.map { ($0.findImages.count, $0.findImages.images.map { CoAppearanceRow(performers: $0.performers.map(\.id), galleries: $0.galleries.map(\.id)) }) }
        }
        let (scenes, galleries, images) = try await (scenesTask, galleriesTask, imagesTask)
        return Self.coAppearanceCounts(performerId: performerId, scenes: scenes, galleries: galleries, images: images)
    }

    /// Pure counting behind `fetchCoAppearanceCounts`.
    static func coAppearanceCounts(
        performerId: String,
        scenes: [CoAppearanceRow],
        galleries: [CoAppearanceRow],
        images: [CoAppearanceRow]
    ) -> [String: CoAppearanceCounts] {
        var counts: [String: CoAppearanceCounts] = [:]
        // A performer listed twice on one item still counts once.
        for scene in scenes {
            for coId in Set(scene.performers) where coId != performerId { counts[coId, default: .init()].scenes += 1 }
        }
        var galleryPerformers: [String: Set<String>] = [:]
        for gallery in galleries {
            let ids = Set(gallery.performers)
            if let gid = gallery.id { galleryPerformers[gid] = ids }
            for coId in ids where coId != performerId { counts[coId, default: .init()].galleries += 1 }
        }
        for image in images {
            for coId in Set(image.performers) where coId != performerId {
                let inSharedGallery = image.galleries.contains { galleryPerformers[$0]?.contains(coId) == true }
                if !inSharedGallery { counts[coId, default: .init()].images += 1 }
            }
        }
        return counts
    }

    private func fetchCoAppearanceRows<R: Decodable>(
        queryName: String,
        filterKey: String,
        performerId: String,
        extract: (R) -> (count: Int, rows: [CoAppearanceRow])?
    ) async throws -> [CoAppearanceRow] {
        let query = GraphQLQueries.loadQuery(named: queryName)
        var rows: [CoAppearanceRow] = []
        var page = 1
        while true {
            try Task.checkCancellation()
            let variables: [String: Any] = [
                filterKey: ["performers": ["value": [performerId], "modifier": "INCLUDES"]],
                "filter": [
                    "page": page,
                    "per_page": Self.coAppearancePageSize,
                    "sort": "id",
                    "direction": "ASC"
                ]
            ]
            let response: R = try await graphQLClient.execute(query: query, variables: variables)
            guard let result = extract(response) else { break }
            rows += result.rows
            if result.rows.isEmpty || rows.count >= result.count { break }
            page += 1
        }
        return rows
    }

    /// Co-performers (from `counts`) matching `performerFilter`, in `sort` order.
    ///
    /// `findPerformers(ids:)` ignores `performer_filter` and `filter` on the server, so the scope
    /// goes through the filter instead: Stash's `performers` criterion ("appears with", which also
    /// counts shared images / galleries) narrows the query, and the result is intersected with the
    /// locally counted `counts`. A user criterion on `performers` wins; the intersection still scopes.
    /// `sort == nil` → "Shared": total desc, then name.
    func fetchCoPerformers(
        performerId: String,
        counts: [String: CoAppearanceCounts],
        performerFilter: [String: Any],
        sort: (field: String, direction: String)?
    ) async throws -> [CoPerformer] {
        guard !counts.isEmpty else { return [] }
        try Task.checkCancellation()
        var filter = performerFilter
        if filter["performers"] == nil {
            filter["performers"] = ["value": [performerId], "modifier": "INCLUDES"]
        }
        let variables: [String: Any] = [
            "performer_filter": filter,
            "filter": [
                "per_page": -1,
                "sort": sort?.field ?? "name",
                "direction": sort?.direction ?? "ASC"
            ]
        ]
        let query = GraphQLQueries.queryWithFragments("findPerformers")
        let response: PerformersResponse = try await graphQLClient.execute(query: query, variables: variables)
        let matched = (response.data?.findPerformers.performers ?? [])
            .filter { $0.id != performerId }
            .compactMap { p in counts[p.id].flatMap { $0.total > 0 ? CoPerformer(performer: p, shared: $0) : nil } }
        guard sort == nil else { return matched }
        return matched.sorted { a, b in
            if a.shared.total != b.shared.total { return a.shared.total > b.shared.total }
            return a.performer.name.localizedCaseInsensitiveCompare(b.performer.name) == .orderedAscending
        }
    }
}

// MARK: - Appears With models

/// How often two performers appear together.
struct CoAppearanceCounts: Equatable {
    var scenes = 0
    var galleries = 0
    /// Images outside the galleries already counted.
    var images = 0
    var total: Int { scenes + galleries + images }

    /// "3 scenes, 1 gallery" — VoiceOver value of an "Appears with" card.
    var accessibilityText: String {
        func part(_ n: Int, _ one: String, _ many: String) -> String? { n > 0 ? tr(n == 1 ? one : many, n) : nil }
        return [part(scenes, "arg_shared_scene", "arg_shared_scenes"), part(galleries, "arg_shared_gallery", "arg_shared_galleries"),
                part(images, "arg_shared_image", "arg_shared_images")]
            .compactMap { $0 }.joined(separator: ", ")
    }
}

/// A performer who shares at least one scene, gallery or image with another performer.
struct CoPerformer: Identifiable {
    let performer: Performer
    let shared: CoAppearanceCounts
    var id: String { performer.id }
}

/// One scene / gallery / image reduced to what the co-appearance count needs.
struct CoAppearanceRow {
    var id: String? = nil
    let performers: [String]
    let galleries: [String]
}

private struct CoAppearanceScenesResponse: Decodable {
    struct Payload: Decodable { let findScenes: Result }
    struct Result: Decodable {
        let count: Int
        let scenes: [SceneRef]
    }
    struct SceneRef: Decodable {
        let id: String
        let performers: [PerformerRef]
    }
    struct PerformerRef: Decodable { let id: String }
    let data: Payload?
}

private struct CoAppearanceGalleriesResponse: Decodable {
    struct Payload: Decodable { let findGalleries: Result }
    struct Result: Decodable {
        let count: Int
        let galleries: [GalleryRef]
    }
    struct GalleryRef: Decodable {
        let id: String
        let performers: [IdRef]
    }
    let data: Payload?
}

private struct CoAppearanceImagesResponse: Decodable {
    struct Payload: Decodable { let findImages: Result }
    struct Result: Decodable {
        let count: Int
        let images: [ImageRef]
    }
    struct ImageRef: Decodable {
        let id: String
        let performers: [IdRef]
        let galleries: [IdRef]
    }
    let data: Payload?
}

private struct IdRef: Decodable { let id: String }

/// Session-only memory cache for "Appears with", keyed by server + performer (+ filter + sort
/// for the resolved lists). Shared-scene counts are cached apart so filter / sort changes only
/// re-run the cheap `findPerformers` query.
@MainActor
final class CoPerformerCache {
    static let shared = CoPerformerCache()
    private var counts: [String: [String: CoAppearanceCounts]] = [:]
    private var lists: [String: [CoPerformer]] = [:]

    private func key(_ performerId: String) -> String {
        let server = ServerConfigManager.shared.activeConfig?.id.uuidString ?? "none"
        return "\(server)_\(performerId)"
    }

    private func key(_ performerId: String, queryKey: String) -> String {
        "\(key(performerId))_\(queryKey)"
    }

    func counts(_ performerId: String) -> [String: CoAppearanceCounts]? { counts[key(performerId)] }
    func setCounts(_ performerId: String, _ value: [String: CoAppearanceCounts]) { counts[key(performerId)] = value }

    func get(_ performerId: String, queryKey: String) -> [CoPerformer]? { lists[key(performerId, queryKey: queryKey)] }
    func set(_ performerId: String, queryKey: String, _ value: [CoPerformer]) { lists[key(performerId, queryKey: queryKey)] = value }

    /// Pull-to-refresh: drops the counts and every filter / sort variant of this performer.
    func invalidate(_ performerId: String) {
        let k = key(performerId)
        counts[k] = nil
        lists = lists.filter { !$0.key.hasPrefix(k + "_") }
    }
}

#if !os(tvOS)
// MARK: - Merge (Tools → Merge Performers, Stash 0.31+)

/// A performer as the merge page needs it: `Performer` has neither `stash_ids` nor the group
/// count. Names are only unique together with the disambiguation, so both are shown.
struct MergePerformer: Decodable, MergeableItem {
    let id: String
    let name: String
    let mergeUsageSummary: String
    let mergeStashIds: [MergePresetStashId]
    /// Left empty on purpose: two people often share an alias, a template must not take the
    /// wrong one.
    let mergeAliases: [String] = []

    private enum CodingKeys: String, CodingKey {
        case id, name, disambiguation
        case sceneCount = "scene_count"
        case imageCount = "image_count"
        case galleryCount = "gallery_count"
        case groupCount = "group_count"
        case stashIds = "stash_ids"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        let plainName = try container.decode(String.self, forKey: .name)
        let disambiguation = try container.decodeIfPresent(String.self, forKey: .disambiguation) ?? ""
        name = disambiguation.isEmpty ? plainName : "\(plainName) (\(disambiguation))"
        mergeStashIds = MergePresetStashId.from(try container.decodeIfPresent([StashID].self, forKey: .stashIds))

        func count(_ key: CodingKeys) throws -> Int? { try container.decodeIfPresent(Int.self, forKey: key) }
        var parts: [String] = []
        MergeUsage.append(&parts, try count(.sceneCount), one: "arg_count_scene", other: "arg_count_scenes")
        MergeUsage.append(&parts, try count(.imageCount), one: "arg_count_image", other: "arg_count_images")
        MergeUsage.append(&parts, try count(.galleryCount), one: "arg_count_gallery", other: "arg_count_galleries")
        MergeUsage.append(&parts, try count(.groupCount), one: "arg_count_group", other: "arg_count_groups")
        mergeUsageSummary = parts.isEmpty ? tr("unused") : parts.joined(separator: " · ")
    }

    /// Same name but another ID at the same stash-box: a different person.
    func isNameMatch(for entry: MergePresetEntry) -> Bool {
        !mergeStashIds.contains { own in
            entry.stashIds.contains { $0.endpoint == own.endpoint }
                && !entry.stashIds.contains(own)
        }
    }
}

enum PerformerMergeError: LocalizedError {
    case noData
    case server(String)
    case image

    var errorDescription: String? {
        switch self {
        case .noData: return tr("server_returned_no_data")
        case .server(let message): return message
        case .image: return tr("error_load_image")
        }
    }
}

/// `performerMerge` moves scenes, galleries, images and tags, then deletes the sources with
/// everything else they know. What the destination should keep goes along as `values`; the
/// same rules as the merge dialog of Stash's web interface. Sources count in the given order.
enum PerformerMergeValues {
    /// Taken from the first source that has one, when the destination has none.
    private static let singleFields = [
        "gender", "birthdate", "death_date", "ethnicity", "country", "hair_color", "eye_color",
        "height_cm", "weight", "penis_length", "circumcised", "measurements", "fake_tits",
        "career_start", "career_end", "tattoos", "piercings", "details", "rating100"
    ]

    /// Only fields that are set: a null would clear the field. Name and disambiguation never go
    /// along, they must be unique while the sources still exist.
    static func build(destination: [String: Any], sources: [[String: Any]]) -> [String: Any] {
        var values: [String: Any] = [:]
        values["id"] = destination["id"]

        for field in singleFields where !isSet(destination[field]) {
            if let value = sources.lazy.compactMap({ $0[field] }).first(where: { isSet($0) }) {
                values[field] = value
            }
        }
        dropImpossibleDates(from: &values, destination: destination)

        if destination["favorite"] as? Bool != true, sources.contains(where: { $0["favorite"] as? Bool == true }) {
            values["favorite"] = true
        }

        let aliases = mergedAliases(destination: destination, sources: sources)
        if aliases != strings(destination["alias_list"]) { values["alias_list"] = aliases }

        let urls = unique(([destination] + sources).flatMap { strings($0["urls"]) }, key: { $0 })
        if urls != strings(destination["urls"]) { values["urls"] = urls }

        // One ID per stash-box, the destination's own first.
        let ownIds = stashIds(destination)
        let allIds = unique(ownIds + sources.flatMap(stashIds), key: { $0["endpoint"] as? String ?? "" })
        if allIds.count > ownIds.count { values["stash_ids"] = allIds }

        let ownFields = destination["custom_fields"] as? [String: Any] ?? [:]
        var addedFields: [String: Any] = [:]
        for source in sources {
            for (key, value) in source["custom_fields"] as? [String: Any] ?? [:]
            where isSet(value) && !isSet(ownFields[key]) && addedFields[key] == nil {
                addedFields[key] = value
            }
        }
        if !addedFields.isEmpty { values["custom_fields"] = ["partial": addedFields] }
        return values
    }

    /// Stash answers with a placeholder (`…/image?default=true`) for a performer without one.
    static func hasOwnImage(_ performer: [String: Any]) -> Bool {
        guard let path = performer["image_path"] as? String, !path.isEmpty else { return false }
        return !path.contains("default=true")
    }

    private static func isSet(_ value: Any?) -> Bool {
        guard let value, !(value is NSNull) else { return false }
        if let text = value as? String { return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return true
    }

    private static func strings(_ value: Any?) -> [String] { value as? [String] ?? [] }

    private static func stashIds(_ performer: [String: Any]) -> [[String: Any]] {
        (performer["stash_ids"] as? [[String: Any]] ?? []).map { $0.filter { isSet($0.value) } }
    }

    private static func unique<T>(_ items: [T], key: (T) -> String) -> [T] {
        var seen: Set<String> = []
        return items.filter { seen.insert(key($0)).inserted }
    }

    /// Stash does not check `performerMerge` for double aliases, so it happens here.
    private static func mergedAliases(destination: [String: Any], sources: [[String: Any]]) -> [String] {
        let ownName = (destination["name"] as? String ?? "").lowercased()
        let all = strings(destination["alias_list"]) + sources.flatMap { source in
            [source["name"] as? String ?? ""] + strings(source["alias_list"])
        }
        return unique(all.filter { isSet($0) && $0.lowercased() != ownName }, key: { $0.lowercased() })
    }

    /// Birth and death can come from different records. A filled in date that contradicts the
    /// other one is left out. Dates may be just a year or year and month.
    private static func dropImpossibleDates(from values: inout [String: Any], destination: [String: Any]) {
        guard let birth = (values["birthdate"] ?? destination["birthdate"]) as? String,
              let death = (values["death_date"] ?? destination["death_date"]) as? String else { return }
        let length = min(birth.count, death.count)
        guard death.prefix(length) < birth.prefix(length) else { return }
        values[values["death_date"] != nil ? "death_date" : "birthdate"] = nil
    }
}

extension PerformerRepository {
    /// Every performer with the fields the merge page needs, paged until exhausted.
    func fetchEveryPerformerForMerge() async throws -> [MergePerformer] {
        struct Response: Decodable {
            struct Payload: Decodable { let findPerformers: Result }
            struct Result: Decodable { let count: Int; let performers: [MergePerformer] }
            let data: Payload?
        }
        let query = GraphQLQueries.loadQuery(named: "findPerformersForMerge")
        let perPage = 500
        var collected: [MergePerformer] = []
        // The cap guards against a backend that always returns full pages.
        for page in 1...200 {
            let response: Response = try await graphQLClient.execute(query: query, variables: [
                "filter": ["page": page, "per_page": perPage, "sort": "name", "direction": "ASC"]
            ])
            guard let result = response.data?.findPerformers else { throw PerformerMergeError.noData }
            collected += result.performers
            if result.performers.count < perPage || collected.count >= result.count { break }
        }
        return collected
    }

    /// Merges on the server in one transaction: either everything moves or nothing changes.
    /// `sourceIds` in list order, the first source with a value fills an empty field.
    func mergePerformers(sourceIds: [String], destinationId: String) async throws {
        let ids = [destinationId] + sourceIds
        let details = try await payload("findPerformersMergeDetails", variables: ["ids": ids])
        let performers = (details["findPerformers"] as? [String: Any])?["performers"] as? [[String: Any]] ?? []
        let byId = Dictionary(performers.compactMap { performer in
            (performer["id"] as? String).map { ($0, performer) }
        }, uniquingKeysWith: { first, _ in first })
        let sources = sourceIds.compactMap { byId[$0] }
        // A source whose record is unknown would be deleted without keeping its data.
        guard let destination = byId[destinationId], !sources.isEmpty, sources.count == sourceIds.count else {
            throw PerformerMergeError.noData
        }

        var values = PerformerMergeValues.build(destination: destination, sources: sources)
        if !PerformerMergeValues.hasOwnImage(destination) {
            for source in sources where PerformerMergeValues.hasOwnImage(source) {
                guard let image = try await imageDataURL(source["image_path"] as? String) else { continue }
                values["image"] = image
                break
            }
        }

        let result = try await payload("performerMerge", variables: [
            "input": ["source": sourceIds, "destination": destinationId, "values": values]
        ])
        guard result["performerMerge"] is [String: Any] else { throw PerformerMergeError.noData }

        let tookImage = values["image"] != nil
        await MainActor.run {
            for id in sourceIds {
                NotificationCenter.default.post(
                    name: NSNotification.Name("PerformerDeleted"), object: nil, userInfo: ["performerId": id]
                )
                CoPerformerCache.shared.invalidate(id)
            }
            CoPerformerCache.shared.invalidate(destinationId)
            if tookImage {
                let base = ServerConfigManager.shared.loadConfig()?.baseURL ?? ""
                let path = "\(base)/performer/\(destinationId)/image?t=\(Int(Date().timeIntervalSince1970 * 1000))"
                // New revision first, then notify, like after "set as performer image".
                ImageCache.shared.performerImageChanged(performerId: destinationId, newImagePath: path)
                NotificationCenter.default.post(
                    name: NSNotification.Name("PerformerImageUpdated"), object: nil,
                    userInfo: ["performerId": destinationId, "newImagePath": path]
                )
            }
            StashDBViewModel.postEntityUpdated("PerformerUpdated", key: "performerId", id: destinationId)
        }
    }

    /// The raw `data` object: custom fields hold any JSON. An error next to `data` counts as well,
    /// a refused merge answers `{"performerMerge": null}`.
    private func payload(_ queryName: String, variables: [String: Any]) async throws -> [String: Any] {
        let raw = try await graphQLClient.executeRaw(
            query: GraphQLQueries.loadQuery(named: queryName), variables: variables
        )
        guard let object = try JSONSerialization.jsonObject(with: raw) as? [String: Any] else {
            throw PerformerMergeError.noData
        }
        if let errors = object["errors"] as? [[String: Any]], let message = errors.first?["message"] as? String {
            throw PerformerMergeError.server(message)
        }
        return object["data"] as? [String: Any] ?? [:]
    }

    /// Loaded in the app: behind a login the server often cannot fetch its own address.
    /// nil when there is no image after all (404). Any other failure throws, the merge would
    /// delete the only copy.
    private func imageDataURL(_ path: String?) async throws -> String? {
        guard let path, let url = URL(string: path) else { throw PerformerMergeError.image }
        let (data, response) = try await StashNetworking.session.data(for: authenticatedStashRequest(for: url))
        guard let http = response as? HTTPURLResponse else { throw PerformerMergeError.image }
        if http.statusCode == 404 { return nil }
        // A login page in front of the server answers 200 with HTML.
        guard http.statusCode == 200, !data.isEmpty, let type = http.mimeType, type.hasPrefix("image/") else {
            throw PerformerMergeError.image
        }
        return "data:\(type);base64,\(data.base64EncodedString())"
    }
}
#endif
