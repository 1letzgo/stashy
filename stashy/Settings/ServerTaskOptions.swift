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

    /// Used when the server has nothing saved for the task: the web UI's own first choice.
    /// Scan has none (`metadataScan(input: {})` generates nothing, as before).
    var fallbackSelection: [String: Bool] {
        switch self {
        case .scan: return [:]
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
            func flags(_ raw: Any?) -> [String: Bool] {
                guard let dict = raw as? [String: Any] else { return [:] }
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
            let ui = flags(fromUI[kind.defaultsField])
            let saved = ui.isEmpty ? flags(fromDefaults[kind.defaultsField]) : ui
            // Nothing ticked on the server = never chosen there: the web UI's first choice.
            result[kind] = kind.canStartWithoutFallback(saved) ? saved : kind.fallbackSelection
        }
        return result
    }

    /// Remembered selection, else the server's defaults, else the fallback.
    static func resolvedSelection(_ kind: ServerTaskKind) async -> [String: Bool] {
        if let saved = saved(kind) { return saved }
        return await fetchServerDefaults()?[kind] ?? kind.fallbackSelection
    }
}

private extension ServerTaskKind {
    /// Scan keeps an all-off server choice (that is a plain scan); the others need one tick.
    func canStartWithoutFallback(_ selection: [String: Bool]) -> Bool {
        self == .scan || options.contains { !$0.isModifier && selection[$0.key] == true }
    }
}

#endif
