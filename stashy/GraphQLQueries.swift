//
//  GraphQLQueries.swift
//  stashy
//
//  Created for architecture improvement - Phase 2
//

import Foundation

class GraphQLQueries {
    
    // MARK: - Thread Safety
    
    /// Serial queue for thread-safe cache access
    private static let cacheQueue = DispatchQueue(label: "com.stashy.graphql.cache", attributes: .concurrent)
    
    // MARK: - Cache & Diagnostics
    private static var cachedQueries: [String: String] = [:]
    #if DEBUG
    private static var hasLoggedAllResources = false
    #endif
    private static var _composedQueryCache: [String: String] = [:]
    
    // Thread-safe accessors
    private static func getCachedQuery(_ key: String) -> String? {
        cacheQueue.sync { cachedQueries[key] }
    }
    
    private static func setCachedQuery(_ key: String, value: String) {
        cacheQueue.async(flags: .barrier) { cachedQueries[key] = value }
    }
    
    private static func getComposedQuery(_ key: String) -> String? {
        cacheQueue.sync { _composedQueryCache[key] }
    }
    
    private static func setComposedQuery(_ key: String, value: String) {
        cacheQueue.async(flags: .barrier) { _composedQueryCache[key] = value }
    }
    
    // MARK: - Generic Loading (with caching)
    
    /// Loads a GraphQL query from cache or App Bundle
    static func loadQuery(named fileName: String) -> String {
        // Check cache first (thread-safe)
        if let cached = getCachedQuery(fileName) {
            return sceneQueryNames.contains(fileName) ? withScenePart(cached) : cached
        }
        
        #if DEBUG
        // Deep bundle inspection (first load only)
        if !hasLoggedAllResources {
            hasLoggedAllResources = true
            AppLog.debug("📁 --- BUNDLE INSPECTION START ---")
            AppLog.debug("📁 Main Bundle Path: \(Bundle.main.bundlePath)")
            
            // List everything in the root
            if let rootFiles = try? FileManager.default.contentsOfDirectory(atPath: Bundle.main.bundlePath) {
                AppLog.debug("📁 Root files: \(rootFiles.joined(separator: ", "))")
            }
            
            // Specifically list 'graphql' directory if it exists
            let graphqlPath = (Bundle.main.bundlePath as NSString).appendingPathComponent("graphql")
            if let gFiles = try? FileManager.default.contentsOfDirectory(atPath: graphqlPath) {
                AppLog.debug("📁 'graphql' directory exists and contains: \(gFiles.joined(separator: ", "))")
            } else {
                AppLog.error("❌ 'graphql' directory NOT found at \(graphqlPath)")
            }
            
            // Try recursive scan for .graphql files
            let enumerator = FileManager.default.enumerator(atPath: Bundle.main.bundlePath)
            var foundGraphql: [String] = []
            while let file = enumerator?.nextObject() as? String {
                if file.hasSuffix(".graphql") {
                    foundGraphql.append(file)
                }
            }
            AppLog.debug("📁 Recursive scan found: \(foundGraphql.joined(separator: ", "))")
            AppLog.debug("📁 --- BUNDLE INSPECTION END ---")
        }
        #endif

        // Load from bundle
        var content = ""
        
        // Try multiple strategies
        let strategies: [() -> URL?] = [
            { Bundle.main.url(forResource: fileName, withExtension: "graphql", subdirectory: "graphql") },
            { Bundle.main.url(forResource: fileName, withExtension: "graphql") },
            { 
                let path = (Bundle.main.bundlePath as NSString).appendingPathComponent("graphql/\(fileName).graphql")
                return URL(fileURLWithPath: path)
            },
            {
                let path = (Bundle.main.bundlePath as NSString).appendingPathComponent("\(fileName).graphql")
                return URL(fileURLWithPath: path)
            }
        ]
        
        var foundUrl: URL? = nil
        for strategy in strategies {
            if let url = strategy(), FileManager.default.fileExists(atPath: url.path) {
                foundUrl = url
                break
            }
        }
        
        if let url = foundUrl {
            do {
                content = try String(contentsOf: url, encoding: .utf8)
                AppLog.debug("✅ Found and loaded: \(fileName).graphql from \(url.lastPathComponent)")
            } catch {
                AppLog.error("❌ Critical: Failed to load GraphQL file: \(fileName).graphql - \(error)")
            }
        } else {
            AppLog.error("❌ Critical: Could not find GraphQL file: \(fileName).graphql in ANY location")
        }
        
        // Cache the result (even if empty, to avoid repeated lookups)
        setCachedQuery(fileName, value: content)
        return sceneQueryNames.contains(fileName) ? withScenePart(content) : content
    }

    /// The files that select scenes to play. They are shared with Android and go to every server,
    /// so `part` (Stasharr only) is added here instead of there.
    private static let sceneQueryNames: Set<String> = [
        "fragment_SceneFields", "fragment_SceneListFields", "findSceneMarkers", "findScenesCompact"
    ]

    /// Asks for `Scene.part` next to `interactive`, on servers that know it.
    private static func withScenePart(_ query: String) -> String {
        guard ServerAccess.current.hasSceneParts else { return query }
        return query.replacing(#/\binteractive\b/#, with: "interactive part { start end }")
    }
    
    // MARK: - Query Composition (with caching)

    /// A query with exactly the fragments it spreads (cached). They come from the text itself:
    /// a server rejects a missing fragment and an unused one alike.
    static func queryWithFragments(_ queryName: String) -> String {
        let cacheKey = ServerAccess.current.hasSceneParts ? queryName + "+part" : queryName
        if let cached = getComposedQuery(cacheKey) {
            return cached
        }
        var parts = [loadQuery(named: queryName)]
        var added = Set<String>()
        var next = 0
        while next < parts.count {
            for name in spreadFragmentNames(in: parts[next]) where added.insert(name).inserted {
                parts.append(loadQuery(named: "fragment_\(name)"))
            }
            next += 1
        }
        let composed = parts.joined(separator: "\n")
        setComposedQuery(cacheKey, value: composed)
        return composed
    }

    /// The `...Name` spreads of a query, comments and inline fragments (`... on Type`) left out.
    private static func spreadFragmentNames(in text: String) -> [String] {
        text.split(separator: "\n").flatMap { line in
            line.prefix { $0 != "#" }
                .matches(of: #/\.\.\.\s*([A-Za-z_][A-Za-z0-9_]*)/#)
                .map { String($0.output.1) }
        }
        .filter { $0 != "on" }
    }

    // MARK: - Slim picker lists

    /// `findTags` with only the fields a picker shows.
    static func findTagsQuery(fields: String) -> String {
        """
        query FindTagsSlim($filter: FindFilterType, $tag_filter: TagFilterType) {
            findTags(filter: $filter, tag_filter: $tag_filter) { count tags { \(fields) } }
        }
        """
    }

    static let findGroupPickerOptionsQuery = """
        query FindGroupPickerOptions($filter: FindFilterType, $group_filter: GroupFilterType) {
            findGroups(filter: $filter, group_filter: $group_filter) { count groups { id name } }
        }
        """

    // MARK: - Inline Queries/Mutations (extracted from StashDBViewModel)

    static let findSavedFiltersQuery = """
        {
          "query": "query GetAllFilterDefinitions { findSavedFilters { id name mode filter object_filter ui_options find_filter { sort direction } } }"
        }
        """

    static let serverVersionQuery = """
        {
          "query": "{ version { version } }"
        }
        """

    static let serverStatsQuery = """
        {
          "query": "{ stats { scene_count scenes_size scenes_duration image_count images_size gallery_count performer_count studio_count group_count tag_count total_o_count total_play_duration total_play_count scenes_played movie_count } }"
        }
        """

    static let findSceneMarkersCountQuery = """
        {
          "query": "{ findSceneMarkers(filter: { per_page: 1 }) { count } }"
        }
        """

    static let findGroupsForSceneQuery = """
        query FindGroups($filter: FindFilterType) {
            findGroups(filter: $filter) {
                groups { id name updated_at front_image_path }
            }
        }
        """

    static let findGalleriesForSceneQuery = """
        query FindGalleries($filter: FindFilterType, $gallery_filter: GalleryFilterType) {
            findGalleries(filter: $filter, gallery_filter: $gallery_filter) {
                galleries {
                    id
                    title
                    date
                    image_count
                    updated_at
                    cover { id paths { thumbnail } }
                }
            }
        }
        """
    static let saveSceneFilterMutation = """
        mutation SaveSceneFilter($input: SaveFilterInput!) {
          saveFilter(input: $input) {
            id
            name
            mode
            filter
            object_filter
            ui_options
            find_filter { sort direction }
          }
        }
        """

    static let saveCatalogFilterMutation = """
        mutation SaveCatalogFilter($input: SaveFilterInput!) {
          saveFilter(input: $input) {
            id
            name
            mode
            filter
            object_filter
            ui_options
            find_filter { sort direction }
          }
        }
        """

    static let destroySavedFilterMutation = """
        mutation DestroySavedSceneFilter($input: DestroyFilterInput!) {
          destroySavedFilter(input: $input)
        }
        """

    // MARK: - Entity Deletion

    static let performerDestroyMutation = """
        mutation PerformerDestroy($id: ID!) {
          performerDestroy(input: { id: $id })
        }
        """

    static let studioDestroyMutation = """
        mutation StudioDestroy($id: ID!) {
          studioDestroy(input: { id: $id })
        }
        """

    static let tagDestroyMutation = """
        mutation TagDestroy($id: ID!) {
          tagDestroy(input: { id: $id })
        }
        """

    static let groupDestroyMutation = """
        mutation GroupDestroy($id: ID!) {
          groupDestroy(input: { id: $id })
        }
        """

    /// `delete_file` must stay `false` — stashy never removes media from disk.
    static let galleryDestroyMutation = """
        mutation GalleryDestroy($ids: [ID!]!, $deleteFile: Boolean, $deleteGenerated: Boolean) {
          galleryDestroy(input: { ids: $ids, delete_file: $deleteFile, delete_generated: $deleteGenerated })
        }
        """

    static let sceneAddPlayMutation = """
        mutation SceneAddPlay($id: ID!, $times: [Timestamp!]) {
          sceneAddPlay(id: $id, times: $times) {
            count
            history
          }
        }
        """

    static let sceneMarkerDestroyMutation = """
        mutation SceneMarkerDestroy($id: ID!) {
          sceneMarkerDestroy(id: $id)
        }
        """

    static let sceneMarkerCreateMutation = """
        mutation SceneMarkerCreate($input: SceneMarkerCreateInput!) {
            sceneMarkerCreate(input: $input) {
                id
                title
                seconds
                screenshot
            }
        }
        """

    static let sceneUpdateOrganizedMutation = """
        mutation SceneUpdate($input: SceneUpdateInput!) {
            sceneUpdate(input: $input) { id organized }
        }
        """

    static let sceneUpdateRatingMutation = """
        mutation SceneUpdate($input: SceneUpdateInput!) {
            sceneUpdate(input: $input) { id rating100 }
        }
        """

    static let sceneUpdatePerformersMutation = """
        mutation SceneUpdate($input: SceneUpdateInput!) {
            sceneUpdate(input: $input) { id performers { id name updated_at } }
        }
        """

    static let sceneUpdateStudioMutation = """
        mutation SceneUpdate($input: SceneUpdateInput!) {
            sceneUpdate(input: $input) { id studio { id name updated_at } }
        }
        """

    static let sceneUpdateTagsMutation = """
        mutation SceneUpdate($input: SceneUpdateInput!) {
            sceneUpdate(input: $input) { id tags { id name } }
        }
        """

    /// The statistics census of scenes. For You and Similar Scenes keep each row on the device and
    /// show, rank and play from it, so it has what a card and the player read; nothing the server
    /// has to count per performer.
    static var statsScenesQuery: String { withScenePart(statsScenesBaseQuery) }

    private static let statsScenesBaseQuery = """
        query StatsScenes($filter: FindFilterType, $scene_filter: SceneFilterType) {
            findScenes(filter: $filter, scene_filter: $scene_filter) {
                count
                scenes {
                    id title code date organized resume_time play_count play_duration last_played_at o_counter rating100 created_at updated_at interactive
                    studio { id name image_path updated_at }
                    performers { id name birthdate updated_at }
                    tags { id name }
                    files { id path format width height duration video_codec audio_codec bit_rate frame_rate }
                    paths { screenshot preview stream webp vtt sprite funscript interactive_heatmap caption }
                    captions { language_code caption_type }
                    gallery_refs: galleries { id }
                }
            }
        }
        """

    static let statsImagesQuery = """
        query StatsImages($filter: FindFilterType, $image_filter: ImageFilterType) {
            findImages(filter: $filter, image_filter: $image_filter) {
                count
                images { id tags { id name } performers { id } studio { id } galleries { id } }
            }
        }
        """

    /// Id-only lookups for the bulk tag actions.
    static let idsImagesQuery = """
        query BulkImageIds($filter: FindFilterType, $image_filter: ImageFilterType) {
            findImages(filter: $filter, image_filter: $image_filter) { count images { id } }
        }
        """

    static let idsScenesQuery = """
        query BulkSceneIds($filter: FindFilterType, $scene_filter: SceneFilterType) {
            findScenes(filter: $filter, scene_filter: $scene_filter) { count scenes { id } }
        }
        """

    static let bulkImageAddTagsMutation = """
        mutation BulkImageUpdate($input: BulkImageUpdateInput!) {
            bulkImageUpdate(input: $input) { id }
        }
        """

    static let bulkSceneAddTagsMutation = """
        mutation BulkSceneUpdate($input: BulkSceneUpdateInput!) {
            bulkSceneUpdate(input: $input) { id }
        }
        """

    static let sceneMarkerUpdateTimesMutation = """
        mutation SceneMarkerUpdate($input: SceneMarkerUpdateInput!) {
            sceneMarkerUpdate(input: $input) { id seconds end_seconds }
        }
        """

    static let sceneMarkerUpdateTagsMutation = """
        mutation SceneMarkerUpdate($input: SceneMarkerUpdateInput!) {
            sceneMarkerUpdate(input: $input) { id tags { id name } primary_tag { id name } }
        }
        """

    static let imageUpdatePerformersMutation = """
        mutation ImageUpdate($input: ImageUpdateInput!) {
            imageUpdate(input: $input) { id performers { id name } }
        }
        """

    static let imageUpdateTagsMutation = """
        mutation ImageUpdate($input: ImageUpdateInput!) {
            imageUpdate(input: $input) { id tags { id name } }
        }
        """

    static let sceneUpdateGroupsMutation = """
        mutation SceneUpdate($input: SceneUpdateInput!) {
            sceneUpdate(input: $input) { id groups { group { id name updated_at front_image_path } scene_index } }
        }
        """

    static let sceneUpdateGalleriesMutation = """
        mutation SceneUpdate($input: SceneUpdateInput!) {
            sceneUpdate(input: $input) { id galleries { id title date image_count updated_at cover { id paths { thumbnail } } } }
        }
        """

    static let sceneUpdateTitleDetailsMutation = """
        mutation SceneUpdate($input: SceneUpdateInput!) {
            sceneUpdate(input: $input) { id title details }
        }
        """

    static let sceneUpdateLanguageMutation = """
        mutation SceneUpdate($input: SceneUpdateInput!) {
            sceneUpdate(input: $input) { id }
        }
        """

    static let sceneUpdateCoverImageMutation = """
        mutation SceneUpdate($input: SceneUpdateInput!) {
            sceneUpdate(input: $input) { id }
        }
        """

    static let tagUpdateFavoriteMutation = """
        mutation TagUpdate($input: TagUpdateInput!) {
            tagUpdate(input: $input) { id favorite }
        }
        """

    /// `findTags` / `findTag`, with the counts over all sub-tags while "Include sub-tag
    /// content" is on (`TagHierarchy`). The aliases stay out of `TagFields`: scenes use that
    /// fragment for their tags.
    static func tagQuery(_ name: String) -> String {
        let query = queryWithFragments(name)
        guard TagHierarchy.includesSubTagContent else { return query }
        return query.replacingOccurrences(of: "...TagFields", with: """
            ...TagFields
                  scene_count_all: scene_count(depth: -1)
                  image_count_all: image_count(depth: -1)
                  gallery_count_all: gallery_count(depth: -1)
                  scene_marker_count_all: scene_marker_count(depth: -1)
                  performer_count_all: performer_count(depth: -1)
            """)
    }

    static let tagUpdateParentsMutation = """
        mutation TagUpdate($input: TagUpdateInput!) {
            tagUpdate(input: $input) { id }
        }
        """

    static let tagUpdateDetailsMutation = """
        mutation TagUpdate($input: TagUpdateInput!) {
            tagUpdate(input: $input) { id name description aliases }
        }
        """

    static let tagUpdateImageMutation = """
        mutation TagUpdate($input: TagUpdateInput!) {
            tagUpdate(input: $input) { id }
        }
        """

    static let tagCreateMutation = """
        mutation TagCreate($input: TagCreateInput!) {
            tagCreate(input: $input) { id name scene_count }
        }
        """

    static let imageUpdateRatingMutation = """
        mutation ImageUpdate($input: ImageUpdateInput!) {
            imageUpdate(input: $input) { id rating100 }
        }
        """

    static let imageUpdateOCounterMutation = """
        mutation ImageUpdate($input: ImageUpdateInput!) {
            imageUpdate(input: $input) { id o_counter }
        }
        """

    static let performerCreateMutation = """
        mutation PerformerCreate($input: PerformerCreateInput!) {
            performerCreate(input: $input) { id name scene_count gallery_count updated_at }
        }
        """

    static let performerUpdateFavoriteMutation = """
        mutation PerformerUpdate($input: PerformerUpdateInput!) {
            performerUpdate(input: $input) { id favorite }
        }
        """

    static let performerUpdateImageMutation = """
        mutation PerformerUpdate($input: PerformerUpdateInput!) {
            performerUpdate(input: $input) { id image_path }
        }
        """

    static let performerUpdateTagsMutation = """
        mutation PerformerUpdate($input: PerformerUpdateInput!) {
            performerUpdate(input: $input) { id }
        }
        """

    static let performerUpdateDetailsMutation = """
        mutation PerformerUpdate($input: PerformerUpdateInput!) {
            performerUpdate(input: $input) {
                id name disambiguation birthdate country gender ethnicity
                height_cm weight measurements fake_tits penis_length
                career_length tattoos piercings alias_list rating100
            }
        }
        """

    static let studioCreateMutation = """
        mutation StudioCreate($input: StudioCreateInput!) {
            studioCreate(input: $input) { id name scene_count updated_at }
        }
        """

    static let studioUpdateFavoriteMutation = """
        mutation StudioUpdate($input: StudioUpdateInput!) {
            studioUpdate(input: $input) { id favorite }
        }
        """

    /// `findStudios` plus each studio's scene count over all its sub-studios. Stash sorts
    /// `scenes_count` by a studio's own scenes only, so "Include sub-studio content" fetches the
    /// whole list with this and sorts it itself (`StashDBViewModel.sortedBySceneCountAll`).
    static var findStudiosWithSceneCountAll: String {
        queryWithFragments("findStudios").replacingOccurrences(
            of: "...StudioFields",
            with: "...StudioFields\n      scene_count_all: scene_count(depth: -1)"
        )
    }

    static let studioUpdateParentMutation = """
        mutation StudioUpdate($input: StudioUpdateInput!) {
            studioUpdate(input: $input) { id }
        }
        """

    static let studioUpdateDetailsMutation = """
        mutation StudioUpdate($input: StudioUpdateInput!) {
            studioUpdate(input: $input) { id name url details rating100 }
        }
        """

    static let groupCreateMutation = """
        mutation GroupCreate($input: GroupCreateInput!) {
            groupCreate(input: $input) { id name updated_at front_image_path scene_count }
        }
        """

    static let groupUpdateDetailsMutation = """
        mutation GroupUpdate($input: GroupUpdateInput!) {
            groupUpdate(input: $input) { id name date synopsis rating100 }
        }
        """

    static let galleryUpdatePerformersMutation = """
        mutation GalleryUpdatePerformers($input: GalleryUpdateInput!) {
            galleryUpdate(input: $input) { id }
        }
        """

    static let galleryUpdateStudioMutation = """
        mutation GalleryUpdateStudio($input: GalleryUpdateInput!) {
            galleryUpdate(input: $input) { id }
        }
        """

    /// Stash 0.28+. An older server answers with an error and the cover stays as it is.
    static let gallerySetCoverMutation = """
        mutation SetGalleryCover($input: GallerySetCoverInput!) {
            setGalleryCover(input: $input)
        }
        """

    static let galleryUpdateDetailsMutation = """
        mutation GalleryUpdate($input: GalleryUpdateInput!) {
            galleryUpdate(input: $input) { id title date details }
        }
        """

    static let deleteFilesMutation = """
        mutation DeleteFiles($ids: [ID!]!) {
            deleteFiles(ids: $ids)
        }
        """
}

