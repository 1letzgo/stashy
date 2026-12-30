//
//  ServerTaskOptions.swift
//  stashy
//
//  Server tasks (Settings › Server): which options Scan, Generate and Auto Tag offer, the
//  server's own task defaults, the selection remembered per server, and the one input each
//  Start sends. Android: `data/ServerTaskOptions.kt` (same keys, same rules).
//

#if !os(tvOS)

import Foundation

/// The library tasks that have an options page. Identify runs the server's saved setup and
/// has no options of its own here.
enum ServerTaskKind: String, CaseIterable, Identifiable {
    case scan
    case generate
    case autoTag

    var id: String { rawValue }

    /// Key of `configuration.ui.taskDefaults` / `configuration.defaults`.
    var defaultsField: String { rawValue }

    var mutation: String {
        switch self {
        case .scan: return "metadataScan"
        case .generate: return "metadataGenerate"
        case .autoTag: return "metadataAutoTag"
        }
    }

    var title: String {
        switch self {
        case .scan: return tr("action_scan")
        case .generate: return tr("action_generate")
        case .autoTag: return tr("auto_tag")
        }
    }

    /// Scan runs (finds new files) with nothing ticked; the other two would be an empty job.
    var needsSelection: Bool { self != .scan }

    var groups: [ServerTaskOptionGroup] {
        let all: [ServerTaskOptionGroup]
        switch self {
        case .scan:
            all = [
                .init(id: "scenes", titleKey: "scenes", footerKey: "hint_scan_generates_for_found_files", options: [
                    .init(key: "scanGenerateCovers", titleKey: "covers", hintKey: "hint_option_covers", icon: "photo.fill"),
                    .init(key: "scanGeneratePreviews", titleKey: "video_previews", hintKey: "hint_option_video_previews", icon: "play.rectangle.fill"),
                    .init(key: "scanGenerateImagePreviews", titleKey: "animated_image_previews", hintKey: "hint_option_animated_image_previews",
                          icon: "photo.on.rectangle.angled", requires: "scanGeneratePreviews"),
                    .init(key: "scanGenerateSprites", titleKey: "scrubber_sprites", hintKey: "hint_option_scrubber_sprites", icon: "square.grid.3x3.fill"),
                    .init(key: "scanGeneratePhashes", titleKey: "video_perceptual_hashes", hintKey: "hint_option_video_phashes", icon: "number.square.fill"),
                ]),
                .init(id: "images", titleKey: "images", footerKey: nil, options: [
                    .init(key: "scanGenerateThumbnails", titleKey: "image_thumbnails", hintKey: "hint_option_image_thumbnails", icon: "photo.on.rectangle"),
                    .init(key: "scanGenerateClipPreviews", titleKey: "image_clip_previews", hintKey: "hint_option_image_clip_previews", icon: "play.rectangle.on.rectangle.fill"),
                    .init(key: "scanGenerateImagePhashes", titleKey: "image_perceptual_hashes", hintKey: "hint_option_image_phashes",
                          icon: "number.circle.fill", needsStash031: true),
                ]),
                .init(id: "options", titleKey: "options", footerKey: nil, options: [
                    .init(key: "rescan", titleKey: "rescan", hintKey: "hint_option_rescan", icon: "arrow.clockwise", isModifier: true),
                ]),
            ]
        case .generate:
            all = [
                .init(id: "scenes", titleKey: "scenes", footerKey: nil, options: [
                    .init(key: "covers", titleKey: "covers", hintKey: "hint_option_covers", icon: "photo.fill"),
                    .init(key: "previews", titleKey: "video_previews", hintKey: "hint_option_video_previews", icon: "play.rectangle.fill"),
                    // Stash renders these only inside the video preview task: alone they are a job
                    // that does nothing. Turning them on turns the previews on.
                    .init(key: "imagePreviews", titleKey: "animated_image_previews", hintKey: "hint_option_animated_image_previews",
                          icon: "photo.on.rectangle.angled", requires: "previews"),
                    .init(key: "sprites", titleKey: "scrubber_sprites", hintKey: "hint_option_scrubber_sprites", icon: "square.grid.3x3.fill"),
                    .init(key: "phashes", titleKey: "video_perceptual_hashes", hintKey: "hint_option_video_phashes", icon: "number.square.fill"),
                    .init(key: "transcodes", titleKey: "transcodes", hintKey: "hint_option_transcodes", icon: "film.stack"),
                    .init(key: "interactiveHeatmapsSpeeds", titleKey: "interactive_heatmaps_and_speeds", hintKey: "hint_option_heatmaps", icon: "waveform.path.ecg"),
                ]),
                .init(id: "markers", titleKey: "markers", footerKey: nil, options: [
                    .init(key: "markers", titleKey: "marker_previews", hintKey: "hint_option_marker_previews", icon: "mappin.and.ellipse"),
                    .init(key: "markerImagePreviews", titleKey: "marker_animated_image_previews", hintKey: "hint_option_marker_animated_image_previews", icon: "mappin.and.ellipse.circle.fill"),
                    .init(key: "markerScreenshots", titleKey: "marker_screenshots", hintKey: "hint_option_marker_screenshots", icon: "camera.fill"),
                ]),
                .init(id: "images", titleKey: "images", footerKey: nil, options: [
                    .init(key: "imageThumbnails", titleKey: "image_thumbnails", hintKey: "hint_option_image_thumbnails", icon: "photo.on.rectangle"),
                    .init(key: "clipPreviews", titleKey: "image_clip_previews", hintKey: "hint_option_image_clip_previews", icon: "play.rectangle.on.rectangle.fill"),
                    // Image phashes arrived with Stash 0.31; older servers reject the whole job.
                    .init(key: "imagePhashes", titleKey: "image_perceptual_hashes", hintKey: "hint_option_image_phashes",
                          icon: "number.circle.fill", needsStash031: true),
                ]),
                .init(id: "options", titleKey: "options", footerKey: nil, options: [
                    .init(key: "overwrite", titleKey: "overwrite_existing_files", hintKey: "hint_option_overwrite", icon: "arrow.triangle.2.circlepath", isModifier: true),
                ]),
            ]
        case .autoTag:
            all = [
                .init(id: "autoTag", titleKey: "auto_tag", footerKey: "hint_auto_tag_matches_paths", options: [
                    .init(key: "performers", titleKey: "performers", hintKey: "hint_auto_tag_performers", icon: "person.2.fill"),
                    .init(key: "studios", titleKey: "studios", hintKey: "hint_auto_tag_studios", icon: "building.2.fill"),
                    .init(key: "tags", titleKey: "tags", hintKey: "hint_auto_tag_tags", icon: "tag.fill"),
                ]),
            ]
        }
        // Options the server is too old for are left out, so they can never be sent.
        return all.compactMap { group in
            let options = group.options.filter(\.isAvailable)
            return options.isEmpty ? nil : ServerTaskOptionGroup(id: group.id, titleKey: group.titleKey, footerKey: group.footerKey, options: options)
        }
    }

    var options: [ServerTaskOption] { groups.flatMap(\.options) }

    /// The options that do something in `scope`: a scene has no images of its own.
    func groups(in scope: ServerTaskScope) -> [ServerTaskOptionGroup] {
        guard case .scene = scope else { return groups }
        return groups.filter { $0.id != "images" }
    }

    /// `selection` without what `scope` has no use for.
    func selection(_ selection: [String: Bool], in scope: ServerTaskScope) -> [String: Bool] {
        let keys = Set(groups(in: scope).flatMap(\.options).map(\.key))
        return selection.filter { keys.contains($0.key) }
    }

    /// Used when the server has nothing saved for the task: the web UI's own first choice
    /// (`getDefaultScanOptions`, `getDefaultGenerateOptions` and the Auto Tag state in Stash's
    /// `LibraryTasks.tsx`).
    var fallbackSelection: [String: Bool] {
        switch self {
        case .scan: return ["scanGenerateCovers": true]
        case .generate: return ["covers": true, "sprites": true, "phashes": true, "previews": true, "markers": true]
        case .autoTag: return ["performers": true, "studios": true, "tags": true]
        }
    }

    /// Whether `selection` holds something the task can run with.
    func canStart(_ selection: [String: Bool]) -> Bool {
        guard needsSelection else { return true }
        return options.contains { !$0.isModifier && selection[$0.key] == true }
    }

    /// Applies a toggle with its coupling: an option that renders inside another one turns
    /// that one on, and turning the other one off turns it off.
    func toggled(_ selection: [String: Bool], key: String, isOn: Bool) -> [String: Bool] {
        var next = selection
        next[key] = isOn
        let all = options
        if isOn, let parent = all.first(where: { $0.key == key })?.requires {
            next[parent] = true
        }
        if !isOn {
            for dependent in all where dependent.requires == key { next[dependent.key] = false }
        }
        return next
    }

    /// The one mutation input for `selection`: only ticked options the server knows.
    func input(for selection: [String: Bool]) -> [String: Any] {
        var input: [String: Any] = [:]
        for option in options where selection[option.key] == true {
            switch self {
            case .autoTag: input[option.key] = ["*"]
            case .scan, .generate: input[option.key] = true
            }
        }
        // Same rule as the toggles, for a selection stored before the rule existed.
        for option in options where option.requires != nil && input[option.key] != nil {
            input[option.requires!] = true
        }
        return input
    }
}

struct ServerTaskOptionGroup: Identifiable {
    let id: String
    let titleKey: String
    let footerKey: String?
    let options: [ServerTaskOption]
}

struct ServerTaskOption: Identifiable {
    /// The field of the task's GraphQL input.
    let key: String
    let titleKey: String
    let hintKey: String
    let icon: String
    /// Another option this one only renders inside of.
    var requires: String? = nil
    var needsStash031 = false
    /// Changes how the task runs (rescan, overwrite) but is no work of its own.
    var isModifier = false

    var id: String { key }
    var isAvailable: Bool { !needsStash031 || StashServerCapabilities.supports031 }
}

// MARK: - Scope

/// A folder or file path as the server reports it, compared part by part: `/data/movies2` is not
/// inside `/data/movies`. Swift compares Unicode canonically, like Stash's NFC / NFD check.
struct ServerPath: Equatable {
    let raw: String
    private let isAbsolute: Bool
    private let isWindows: Bool
    private let parts: [String]

    init(_ raw: String) {
        self.raw = raw
        let scalars = Array(raw.unicodeScalars.prefix(2))
        // `C:\…` or `\\server\…`. On Linux and macOS a backslash is a legal part of a name.
        isWindows = raw.hasPrefix("\\\\")
            || (scalars.count == 2 && scalars[1] == ":" && scalars[0].properties.isAlphabetic && scalars[0].isASCII)
        let windows = isWindows
        isAbsolute = windows || raw.hasPrefix("/")
        parts = raw
            .split(whereSeparator: { $0 == "/" || (windows && $0 == "\\") })
            .map(String.init)
            .filter { $0 != "." }
    }

    /// Last part, the whole path for a root.
    var name: String { parts.last ?? raw }

    /// `self` is `folder` or lies inside it.
    func isInside(_ folder: ServerPath) -> Bool {
        guard isUsable, folder.isUsable, isWindows == folder.isWindows,
              parts.count >= folder.parts.count else { return false }
        return zip(folder.parts, parts).allSatisfy { a, b in
            // Windows ignores the case of a path.
            isWindows ? a.lowercased() == b.lowercased() : a == b
        }
    }

    private var isUsable: Bool { isAbsolute && !parts.contains("..") }
}

/// What Scan and Generate run on. A chosen scope never turns into the whole library: Stash reads
/// empty `paths` / `sceneIDs` as "everything", and Generate drops folders outside the library and
/// then runs on everything too. So `input(adding:)` checks first and throws instead of sending.
enum ServerTaskScope: Equatable {
    case library
    case folders([String])
    /// One scene: Generate goes by its id, Scan by the paths of its files.
    case scene(id: String, title: String)
    case files([String])
    /// One performer, Auto Tag only (the performer page).
    case performer(id: String)

    enum Failure: Error, Equatable {
        case emptySelection
        case sceneHasNoFile
        case needsStash031
        case outsideLibrary([String])
        /// The scope does not fit the task (nothing in the app asks for that).
        case unsupported
    }

    /// Whether the library folders have to be known before the start.
    var needsLibraryFolders: Bool {
        switch self {
        case .library, .scene, .performer: return false
        case .folders, .files: return true
        }
    }

    /// `base` with this scope. `libraryFolders` are the server's, read right before the start.
    func input(
        adding base: [String: Any], to kind: ServerTaskKind, libraryFolders: [String], supports031: Bool
    ) throws -> [String: Any] {
        var input = base
        switch self {
        case .library:
            break
        case .scene(let id, _):
            guard kind == .generate else { throw Failure.unsupported }
            guard !id.trimmingCharacters(in: .whitespaces).isEmpty else { throw Failure.emptySelection }
            input["sceneIDs"] = [id]
        case .folders(let folders):
            guard kind != .autoTag else { throw Failure.unsupported }
            // `GenerateMetadataInput.paths` came with 0.31; `ScanMetadataInput.paths` is older
            // than every supported server.
            guard kind == .scan || supports031 else { throw Failure.needsStash031 }
            guard !folders.isEmpty else { throw Failure.emptySelection }
            input["paths"] = try Self.checked(folders, libraryFolders: libraryFolders)
        case .files(let files):
            // Generate would take a file path for a folder and find nothing.
            guard kind == .scan else { throw Failure.unsupported }
            guard !files.isEmpty else { throw Failure.sceneHasNoFile }
            input["paths"] = try Self.checked(files, libraryFolders: libraryFolders)
        case .performer(let id):
            guard kind == .autoTag else { throw Failure.unsupported }
            // Stash reads "*" as every performer and an empty list as the whole library, so
            // only a real id goes out, and nothing of `base` with it.
            guard !id.isEmpty, id.utf8.allSatisfy({ (48...57).contains($0) }) else { throw Failure.emptySelection }
            input = ["performers": [id]]
        }
        return input
    }

    private static func checked(_ paths: [String], libraryFolders: [String]) throws -> [String] {
        let roots = libraryFolders.map(ServerPath.init)
        let outside = paths.filter { path in
            let path = ServerPath(path)
            return !roots.contains { path.isInside($0) }
        }
        guard outside.isEmpty else { throw Failure.outsideLibrary(outside) }
        return paths
    }

    /// The selection after a tap on `folder`: a folder replaces the chosen ones inside it.
    static func toggled(_ folders: [String], folder: String) -> [String] {
        if folders.contains(folder) { return folders.filter { $0 != folder } }
        let added = ServerPath(folder)
        return folders.filter { !ServerPath($0).isInside(added) } + [folder]
    }

    /// `folder` runs along because a folder above it is chosen.
    static func isCovered(_ folder: String, by folders: [String]) -> Bool {
        let path = ServerPath(folder)
        return folders.contains { $0 != folder && path.isInside(ServerPath($0)) }
    }
}

// MARK: - Scope: server

/// The server's folders, read through queries every supported server knows.
enum ServerFolders {
    struct Failure: Error { let message: String }

    static func libraryFolders() async throws -> [String] {
        let data = try await object("libraryFolders", variables: [:])
        guard let general = (data["configuration"] as? [String: Any])?["general"] as? [String: Any],
              let stashes = general["stashes"] as? [[String: Any]]
        else { throw Failure(message: tr("unreadable_server_response")) }
        return stashes.compactMap { $0["path"] as? String }.filter { !$0.isEmpty }
    }

    static func subFolders(of folder: String) async throws -> [String] {
        let data = try await object("directory", variables: ["path": folder])
        guard let directory = data["directory"] as? [String: Any] else {
            throw Failure(message: tr("unreadable_server_response"))
        }
        let parent = ServerPath(folder)
        // An unreadable folder is answered with its parent's folders.
        return (directory["directories"] as? [String] ?? []).filter {
            let path = ServerPath($0)
            return path.isInside(parent) && !parent.isInside(path)
        }
    }

    /// The paths of a scene's files, as the server has them now.
    static func filePaths(sceneID: String) async throws -> [String] {
        let data = try await object("findSceneFilePaths", variables: ["id": sceneID])
        let files = (data["findScene"] as? [String: Any])?["files"] as? [[String: Any]] ?? []
        return files.compactMap { $0["path"] as? String }.filter { !$0.isEmpty }
    }

    /// "Ignore auto tag" of a performer, as the server has it now; `nil` when the performer is gone.
    static func ignoresAutoTag(performerID: String) async throws -> Bool? {
        let data = try await object("findPerformerIgnoreAutoTag", variables: ["id": performerID])
        guard let performer = data["findPerformer"] as? [String: Any] else { return nil }
        guard let ignores = performer["ignore_auto_tag"] as? Bool else {
            throw Failure(message: tr("unreadable_server_response"))
        }
        return ignores
    }

    private static func object(_ queryName: String, variables: [String: Any]) async throws -> [String: Any] {
        let query = GraphQLQueries.loadQuery(named: queryName)
        let raw = try await GraphQLClient.shared.executeRaw(query: query, variables: variables)
        guard let json = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else {
            throw Failure(message: tr("unreadable_server_response"))
        }
        if let errors = json["errors"] as? [[String: Any]], !errors.isEmpty {
            let message = errors.compactMap { $0["message"] as? String }.joined(separator: "\n")
            throw Failure(message: message.isEmpty ? tr("unreadable_server_response") : message)
        }
        guard let data = json["data"] as? [String: Any] else {
            throw Failure(message: tr("unreadable_server_response"))
        }
        return data
    }

    static func message(for error: Error) -> String {
        (error as? Failure)?.message ?? error.localizedDescription
    }
}

extension StashDBViewModel {
    /// Starts Scan, Generate or Auto Tag on `scope`. Everything that keeps the scope from being
    /// sent as chosen ends here with a message, and nothing is started.
    @MainActor
    func startServerTask(_ kind: ServerTaskKind, input base: [String: Any], scope: ServerTaskScope) async -> ServerTaskResult {
        let serverID = ServerConfigManager.shared.activeConfig?.id
        let input: [String: Any]
        do {
            let folders = scope.needsLibraryFolders ? try await ServerFolders.libraryFolders() : []
            // The choice belongs to the server it was made on.
            guard ServerConfigManager.shared.activeConfig?.id == serverID else {
                return ServerTaskResult(ok: false, value: nil, error: tr("hint_server_did_not_start_task"))
            }
            input = try scope.input(
                adding: base, to: kind, libraryFolders: folders, supports031: StashServerCapabilities.supports031
            )
        } catch let failure as ServerTaskScope.Failure {
            return ServerTaskResult(ok: false, value: nil, error: failure.message)
        } catch {
            return ServerTaskResult(
                ok: false, value: nil, error: tr("error_check_library_folders_arg", ServerFolders.message(for: error))
            )
        }
        return await runServerTask(kind.mutation, field: kind.mutation, input: input)
    }

    /// Auto Tag for one performer (Stash's own performer page). Stash skips a performer with
    /// "Ignore auto tag" without a word and still reports a job, so that is checked first.
    @MainActor
    func autoTagPerformer(id: String) async -> ServerTaskResult {
        let serverID = ServerConfigManager.shared.activeConfig?.id
        do {
            guard let ignores = try await ServerFolders.ignoresAutoTag(performerID: id),
                  ServerConfigManager.shared.activeConfig?.id == serverID else {
                return ServerTaskResult(ok: false, value: nil, error: tr("hint_server_did_not_start_task"))
            }
            if ignores {
                return ServerTaskResult(ok: false, value: nil, error: tr("error_performer_ignores_auto_tag"))
            }
        } catch {
            return ServerTaskResult(ok: false, value: nil, error: ServerFolders.message(for: error))
        }
        return await startServerTask(.autoTag, input: [:], scope: .performer(id: id))
    }

    /// Reads a scene's files again, also when they have not changed (Stash's own scene Rescan).
    @MainActor
    func rescanScene(id: String) async -> ServerTaskResult {
        let files: [String]
        do {
            files = try await ServerFolders.filePaths(sceneID: id)
        } catch {
            return ServerTaskResult(ok: false, value: nil, error: ServerFolders.message(for: error))
        }
        return await startServerTask(.scan, input: ["rescan": true], scope: .files(files))
    }
}

extension ServerTaskScope.Failure {
    var message: String {
        switch self {
        case .emptySelection: return tr("error_no_folder_selected")
        case .sceneHasNoFile: return tr("error_scene_has_no_file")
        case .needsStash031: return tr("hint_generate_folders_needs_031")
        case .outsideLibrary(let paths): return tr("error_folders_outside_library_arg", paths.joined(separator: "\n"))
        case .unsupported: return tr("hint_server_did_not_start_task")
        }
    }
}

// MARK: - Server defaults and the remembered selection

enum ServerTaskOptionsStore {
    /// `server_task_options_<task>_<serverID>`, a JSON object of booleans. Device-local
    /// (`SettingsTransfer.deviceLocalPrefixes`): what was last started here.
    static let keyPrefix = "server_task_options_"

    private static func key(_ kind: ServerTaskKind) -> String? {
        guard let id = ServerConfigManager.shared.activeConfig?.id else { return nil }
        return "\(keyPrefix)\(kind.rawValue)_\(id.uuidString)"
    }

    static func saved(_ kind: ServerTaskKind) -> [String: Bool]? {
        guard let key = key(kind),
              let text = UserDefaults.standard.string(forKey: key),
              let data = text.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([String: Bool].self, from: data)
        else { return nil }
        return decoded
    }

    static func save(_ selection: [String: Bool], for kind: ServerTaskKind) {
        guard let key = key(kind),
              let data = try? JSONEncoder().encode(selection.filter(\.value)),
              let text = String(data: data, encoding: .utf8)
        else { return }
        UserDefaults.standard.set(text, forKey: key)
    }

    static func clear(_ kind: ServerTaskKind) {
        guard let key = key(kind) else { return }
        UserDefaults.standard.removeObject(forKey: key)
    }

    /// What the server starts each task with: `ui.taskDefaults.<task>` (what the web UI last
    /// used), else `configuration.defaults.<task>`, else the task's fallback. One request for
    /// all three tasks; nil when the server could not be asked.
    static func fetchServerDefaults() async -> [ServerTaskKind: [String: Bool]]? {
        let query = GraphQLQueries.loadQuery(named: "configurationTaskDefaults")
        guard let data = try? await GraphQLClient.shared.executeRaw(query: query, variables: [:]),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let configuration = (json["data"] as? [String: Any])?["configuration"] as? [String: Any]
        else { return nil }
        let fromUI = ((configuration["ui"] as? [String: Any])?["taskDefaults"] as? [String: Any]) ?? [:]
        let fromDefaults = (configuration["defaults"] as? [String: Any]) ?? [:]

        var result: [ServerTaskKind: [String: Bool]] = [:]
        for kind in ServerTaskKind.allCases {
            let keys = Set(kind.options.map(\.key))
            /// nil when the server holds nothing for the task (Stash answers null until it is saved).
            func flags(_ raw: Any?) -> [String: Bool]? {
                guard let dict = raw as? [String: Any] else { return nil }
                var out: [String: Bool] = [:]
                for (key, value) in dict where keys.contains(key) {
                    switch kind {
                    // Auto Tag stores id lists: `["*"]` for all, empty or missing for none.
                    case .autoTag: out[key] = !((value as? [Any]) ?? []).isEmpty
                    case .scan, .generate: if let flag = value as? Bool { out[key] = flag }
                    }
                }
                return out
            }
            // Stash's web UI (`LibraryTasks.tsx`): what it last used, else the system defaults,
            // each taken as saved (all off included); only with neither its own first choice.
            result[kind] = flags(fromUI[kind.defaultsField])
                ?? flags(fromDefaults[kind.defaultsField])
                ?? kind.fallbackSelection
        }
        return result
    }
}

// MARK: - Identify

/// A scene field Identify can set, as Stash's own Identify dialog lists them
/// (`sceneFields` in `IdentifyDialog/constants.ts`). Android: `IdentifyField`.
struct IdentifyField: Identifiable {
    let key: String
    let titleKey: String
    /// Studio, performers and tags: Stash can create what does not exist yet.
    var canCreateMissing = false
    /// `production_date` arrived with Stash 0.32.
    var needsStash032 = false

    var id: String { key }

    static var all: [IdentifyField] {
        [
            IdentifyField(key: "title", titleKey: "title"),
            IdentifyField(key: "code", titleKey: "scene_code"),
            IdentifyField(key: "date", titleKey: "date"),
            IdentifyField(key: "production_date", titleKey: "production_date", needsStash032: true),
            IdentifyField(key: "director", titleKey: "director"),
            IdentifyField(key: "details", titleKey: "details"),
            IdentifyField(key: "url", titleKey: "scene_urls"),
            IdentifyField(key: "studio", titleKey: "studio", canCreateMissing: true),
            IdentifyField(key: "performers", titleKey: "performers", canCreateMissing: true),
            IdentifyField(key: "tags", titleKey: "tags", canCreateMissing: true),
            IdentifyField(key: "stash_ids", titleKey: "stash_ids"),
        ].filter { !$0.needsStash032 || StashServerCapabilities.supports032 }
    }
}

/// Stash's `IdentifyFieldStrategy`.
enum IdentifyStrategy: String, CaseIterable, Codable, Identifiable {
    case ignore = "IGNORE"
    case merge = "MERGE"
    case overwrite = "OVERWRITE"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ignore: return tr("strategy_ignore")
        case .merge: return tr("action_merge")
        case .overwrite: return tr("strategy_overwrite")
        }
    }
}

/// What the Identify page shows and edits, and what the job sends (with the pass-through
/// parts of `IdentifyServerSetup`). Stored per server as JSON, same shape on Android.
struct IdentifySelection: Codable, Equatable {
    struct Source: Codable, Equatable {
        /// `box:<endpoint>` or `scraper:<id>`.
        var id: String
        var on: Bool
    }

    struct Field: Codable, Equatable {
        var strategy: IdentifyStrategy
        var createMissing: Bool
    }

    /// In the order they run; only the first source with a match is used.
    var sources: [Source]
    var fields: [String: Field]
    var setCoverImage: Bool
    var setOrganized: Bool
    var skipMultipleMatches: Bool
    var skipSingleNamePerformers: Bool
    /// Stash 0.31+. nil = every performer, also those without a gender.
    var performerGenders: [String]?
    /// Before 0.31.
    var includeMalePerformers: Bool

    /// A field without its own setting runs in Stash as Merge, creating nothing.
    func field(_ key: String) -> Field {
        fields[key] ?? Field(strategy: .merge, createMissing: false)
    }

    var hasSourceOn: Bool { sources.contains(where: \.on) }

    /// The order of Stash's web UI (`genderList` in `src/utils/gender.ts`).
    static let genderOrder: [StashGenderOption] = [.female, .male, .transgenderFemale, .transgenderMale, .intersex, .nonBinary]
    static let allGenders = genderOrder.map(\.rawValue)
}

/// The server's side of Identify: every source it can run (stash-boxes and fragment
/// scrapers, among them Stash's built-in Auto Tag), its saved setup (or Stash's own
/// defaults) and what goes through unedited.
struct IdentifyServerSetup {
    struct Source: Identifiable {
        let id: String
        let name: String
        let stashBoxEndpoint: String?
        let scraperId: String?
        /// Options the server's setup gives this source. Sent unchanged, never edited.
        let ownOptions: [String: Any]?

        var isStashBox: Bool { stashBoxEndpoint != nil }

        var sourceInput: [String: Any] {
            if let stashBoxEndpoint { return ["stash_box_endpoint": stashBoxEndpoint] }
            return ["scraper_id": scraperId ?? ""]
        }
    }

    let sources: [Source]
    /// The server's saved setup as a selection, or the fallback.
    let defaults: IdentifySelection
    let usesServerSetup: Bool
    /// Tags for skipped scenes, from the server's setup; passed through.
    let skipMultipleMatchTag: String?
    let skipSingleNamePerformerTag: String?

    static func boxID(_ endpoint: String) -> String { "box:\(endpoint)" }
    static func scraperID(_ id: String) -> String { "scraper:\(id)" }

    func source(_ id: String) -> Source? { sources.first { $0.id == id } }

    /// A remembered selection lined up with today's sources: known ones keep their place and
    /// switch, new ones come last and off, vanished ones go.
    func aligned(_ selection: IdentifySelection) -> IdentifySelection {
        var result = selection
        let known = Set(sources.map(\.id))
        result.sources = selection.sources.filter { known.contains($0.id) }
        let listed = Set(result.sources.map(\.id))
        result.sources += sources.filter { !listed.contains($0.id) }.map { .init(id: $0.id, on: false) }
        return result
    }

    /// `IdentifyMetadataInput` for the whole library: exactly the selection, every field
    /// with its strategy, plus the pass-through parts.
    func input(for selection: IdentifySelection) -> [String: Any] {
        let sourcesInput: [[String: Any]] = selection.sources.filter(\.on).compactMap { choice in
            guard let source = source(choice.id) else { return nil }
            var entry: [String: Any] = ["source": source.sourceInput]
            if let own = source.ownOptions { entry["options"] = own }
            return entry
        }
        var options: [String: Any] = [
            "fieldOptions": IdentifyField.all.map { field -> [String: Any] in
                let value = selection.field(field.key)
                var entry: [String: Any] = ["field": field.key, "strategy": value.strategy.rawValue]
                if field.canCreateMissing {
                    entry["createMissing"] = value.strategy != .ignore && value.createMissing
                }
                return entry
            },
            "setCoverImage": selection.setCoverImage,
            "setOrganized": selection.setOrganized,
            "skipMultipleMatches": selection.skipMultipleMatches,
            "skipSingleNamePerformers": selection.skipSingleNamePerformers,
        ]
        if StashServerCapabilities.supports031 {
            if let genders = selection.performerGenders, !genders.isEmpty {
                options["performerGenders"] = genders
            }
        } else {
            options["includeMalePerformers"] = selection.includeMalePerformers
        }
        if selection.skipMultipleMatches, let tag = skipMultipleMatchTag {
            options["skipMultipleMatchTag"] = tag
        }
        if selection.skipSingleNamePerformers, let tag = skipSingleNamePerformerTag {
            options["skipSingleNamePerformerTag"] = tag
        }
        return ["sources": sourcesInput, "options": options, "paths": [String]()]
    }

    /// Names of the sources that run, for the started message.
    func names(for selection: IdentifySelection) -> [String] {
        selection.sources.filter(\.on).compactMap { source($0.id)?.name }
    }

    // MARK: Building from the server's answer

    /// Stash's own Identify dialog when the server has nothing saved (`getDefaultOptions` and
    /// the "default to first stash-box instance only, add auto-tag as well" branch of
    /// `IdentifyDialog.tsx`): the first stash-box and Auto Tag, title overwritten, studio /
    /// performers / tags merged and created, cover set, not organized, both skips on, every
    /// performer gender (before 0.31: male performers included).
    static func fallback(sources: [Source]) -> IdentifySelection {
        let firstBox = sources.first(where: \.isStashBox)?.id
        return IdentifySelection(
            sources: sources.map { .init(id: $0.id, on: $0.id == firstBox || $0.scraperId == StashIdentifyAutoTag.scraperID) },
            fields: [
                "title": .init(strategy: .overwrite, createMissing: false),
                "studio": .init(strategy: .merge, createMissing: true),
                "performers": .init(strategy: .merge, createMissing: true),
                "tags": .init(strategy: .merge, createMissing: true),
            ],
            setCoverImage: true,
            setOrganized: false,
            skipMultipleMatches: true,
            skipSingleNamePerformers: true,
            performerGenders: nil,
            includeMalePerformers: true
        )
    }

    /// `configuration` JSON (`defaults.identify`, `general.stashBoxes`) plus the scene
    /// scrapers (nil when they could not be listed). nil when there is no source at all.
    static func make(configuration: [String: Any], scrapers: [[String: Any]]?) -> IdentifyServerSetup? {
        let boxes = ((configuration["general"] as? [String: Any])?["stashBoxes"] as? [[String: Any]]) ?? []
        let identify = (configuration["defaults"] as? [String: Any])?["identify"] as? [String: Any]
        let savedSources = (identify?["sources"] as? [[String: Any]]) ?? []

        // Everything the server can identify with, in the web UI's order: stash-boxes, then
        // scrapers that scrape by fragment.
        var available: [Source] = boxes.compactMap { box in
            guard let endpoint = box["endpoint"] as? String else { return nil }
            let name = (box["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? endpoint
            return Source(id: boxID(endpoint), name: name, stashBoxEndpoint: endpoint, scraperId: nil, ownOptions: nil)
        }
        for scraper in scrapers ?? [] {
            guard let id = scraper["id"] as? String,
                  let supported = (scraper["scene"] as? [String: Any])?["supported_scrapes"] as? [String],
                  supported.contains("FRAGMENT") else { continue }
            available.append(Source(id: scraperID(id), name: (scraper["name"] as? String) ?? id, stashBoxEndpoint: nil, scraperId: id, ownOptions: nil))
        }

        // The saved sources first, in their order and with their own options.
        var ordered: [Source] = []
        for saved in savedSources {
            let ref = saved["source"] as? [String: Any]
            let own = (saved["options"] as? [String: Any]).map(withoutNulls)
            if let endpoint = ref?["stash_box_endpoint"] as? String,
               let match = available.first(where: { $0.stashBoxEndpoint == endpoint }) {
                ordered.append(Source(id: match.id, name: match.name, stashBoxEndpoint: endpoint, scraperId: nil, ownOptions: own))
            } else if let scraperId = ref?["scraper_id"] as? String {
                // Kept even when the scraper list could not be read: the server set it up.
                let name = available.first(where: { $0.scraperId == scraperId })?.name ?? scraperId
                ordered.append(Source(id: scraperID(scraperId), name: name, stashBoxEndpoint: nil, scraperId: scraperId, ownOptions: own))
            }
        }
        let orderedIDs = Set(ordered.map(\.id))
        var all = ordered + available.filter { !orderedIDs.contains($0.id) }
        guard !all.isEmpty else { return nil }

        // Without saved sources Auto Tag starts with the options Stash's dialog gives it.
        if ordered.isEmpty, let index = all.firstIndex(where: { $0.scraperId == StashIdentifyAutoTag.scraperID }) {
            let autoTag = all[index]
            all[index] = Source(id: autoTag.id, name: autoTag.name, stashBoxEndpoint: nil,
                                scraperId: autoTag.scraperId, ownOptions: StashIdentifyAutoTag.defaultSourceOptions)
        }

        let savedOptions = identify?["options"] as? [String: Any]
        let usesServerSetup = !ordered.isEmpty || savedOptions != nil
        var defaults: IdentifySelection
        if usesServerSetup {
            defaults = savedOptions.map(selection(from:)) ?? fallback(sources: all)
            defaults.sources = all.map { .init(id: $0.id, on: orderedIDs.contains($0.id)) }
            // Options saved without sources (or only sources the server no longer has):
            // Stash's dialog would start empty; stashy starts with Stash's default sources.
            if ordered.isEmpty { defaults.sources = fallback(sources: all).sources }
        } else {
            defaults = fallback(sources: all)
        }
        return IdentifyServerSetup(
            sources: all,
            defaults: defaults,
            usesServerSetup: usesServerSetup,
            skipMultipleMatchTag: (savedOptions?["skipMultipleMatchTag"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            skipSingleNamePerformerTag: (savedOptions?["skipSingleNamePerformerTag"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        )
    }

    /// Saved options as a selection, with Stash's own defaults for what is not set.
    private static func selection(from options: [String: Any]) -> IdentifySelection {
        var fields: [String: IdentifySelection.Field] = [:]
        for entry in (options["fieldOptions"] as? [[String: Any]]) ?? [] {
            guard let key = entry["field"] as? String,
                  let strategy = (entry["strategy"] as? String).flatMap(IdentifyStrategy.init(rawValue:)) else { continue }
            fields[key] = .init(strategy: strategy, createMissing: (entry["createMissing"] as? Bool) ?? false)
        }
        let includeMale = options["includeMalePerformers"] as? Bool
        var genders = (options["performerGenders"] as? [String]).flatMap { $0.isEmpty ? nil : $0 }
        if genders == nil, includeMale == false {
            // Stash reads the legacy switch as "every gender but male".
            genders = IdentifySelection.allGenders.filter { $0 != StashGenderOption.male.rawValue }
        }
        return IdentifySelection(
            sources: [],
            fields: fields,
            setCoverImage: (options["setCoverImage"] as? Bool) ?? true,
            setOrganized: (options["setOrganized"] as? Bool) ?? false,
            skipMultipleMatches: (options["skipMultipleMatches"] as? Bool) ?? true,
            skipSingleNamePerformers: (options["skipSingleNamePerformers"] as? Bool) ?? true,
            performerGenders: genders,
            includeMalePerformers: includeMale ?? true
        )
    }

    /// A source's own options as the server keeps them, minus unset (null) values.
    private static func withoutNulls(_ dict: [String: Any]) -> [String: Any] {
        var out: [String: Any] = [:]
        for (key, value) in dict {
            if value is NSNull { continue }
            if let nested = value as? [String: Any] {
                out[key] = withoutNulls(nested)
            } else if let list = value as? [Any] {
                out[key] = list.map { ($0 as? [String: Any]).map(withoutNulls) ?? $0 }
            } else {
                out[key] = value
            }
        }
        return out
    }
}

/// The server's Identify setup and the selection remembered for it.
enum IdentifySelectionStore {
    /// `server_task_options_identify_<serverID>`: device-local like the other task options.
    private static var key: String? {
        guard let id = ServerConfigManager.shared.activeConfig?.id else { return nil }
        return "\(ServerTaskOptionsStore.keyPrefix)identify_\(id.uuidString)"
    }

    static func saved() -> IdentifySelection? {
        guard let key, let text = UserDefaults.standard.string(forKey: key),
              let data = text.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(IdentifySelection.self, from: data)
    }

    static func save(_ selection: IdentifySelection) {
        guard let key, let data = try? JSONEncoder().encode(selection),
              let text = String(data: data, encoding: .utf8) else { return }
        UserDefaults.standard.set(text, forKey: key)
    }

    static func clear() {
        guard let key else { return }
        UserDefaults.standard.removeObject(forKey: key)
    }

    enum LoadError: Error { case unreachable }

    /// `.success(nil)` when the server has no stash-box; `.failure` when it could not be asked.
    /// On the main actor like its callers (the Identify page): the setup holds plain
    /// `[String: Any]` options and never leaves it.
    @MainActor
    static func fetchSetup() async -> Result<IdentifyServerSetup?, LoadError> {
        let query = GraphQLQueries.loadQuery(named: StashServerCapabilities.configurationQueryName)
        guard let data = try? await GraphQLClient.shared.executeRaw(query: query, variables: [:]),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let configuration = (json["data"] as? [String: Any])?["configuration"] as? [String: Any]
        else { return .failure(.unreachable) }
        // Scrapers are optional: without the list the stash-boxes still work.
        var scrapers: [[String: Any]]?
        if let data = try? await GraphQLClient.shared.executeRaw(query: GraphQLQueries.loadQuery(named: "listSceneScrapers"), variables: [:]),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            scrapers = (json["data"] as? [String: Any])?["listScrapers"] as? [[String: Any]]
        }
        return .success(IdentifyServerSetup.make(configuration: configuration, scrapers: scrapers))
    }
}

#endif
