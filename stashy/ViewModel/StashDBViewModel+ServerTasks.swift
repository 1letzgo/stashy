//
//  StashDBViewModel+ServerTasks.swift
//  stashy
//

import SwiftUI
import Combine

extension StashDBViewModel {
    // MARK: - Library Actions

    static func identifyOptionsDict(_ opts: StashIdentifyOptions) -> [String: Any] {
        var dict: [String: Any] = [:]
        if let fieldOptions = opts.fieldOptions {
            dict["fieldOptions"] = fieldOptions.map { f -> [String: Any] in
                var entry: [String: Any] = ["field": f.field, "strategy": f.strategy]
                if let c = f.createMissing { entry["createMissing"] = c }
                return entry
            }
        }
        if let v = opts.setCoverImage { dict["setCoverImage"] = v }
        if let v = opts.setOrganized { dict["setOrganized"] = v }
        // performerGenders (Stash 0.31) takes precedence over includeMalePerformers (legacy).
        // Only what is set: an unset value means Stash's default (every performer), so it
        // must not turn into `false`.
        if let genders = opts.performerGenders, !genders.isEmpty {
            dict["performerGenders"] = genders
        } else if let includeMale = opts.includeMalePerformers {
            dict["includeMalePerformers"] = includeMale
        }
        if let v = opts.skipMultipleMatches { dict["skipMultipleMatches"] = v }
        if let v = opts.skipMultipleMatchTag { dict["skipMultipleMatchTag"] = v }
        if let v = opts.skipSingleNamePerformers { dict["skipSingleNamePerformers"] = v }
        if let v = opts.skipSingleNamePerformerTag { dict["skipSingleNamePerformerTag"] = v }
        return dict
    }

    /// What Identify runs with: the server's saved sources and options (Settings › Tasks ›
    /// Identify on the web UI), else Stash's own dialog defaults (first stash-box plus the
    /// built-in Auto Tag scraper, `IdentifyServerSetup.fallback`).
    struct IdentifyPlan {
        struct Source {
            let name: String
            let endpoint: String
            /// The source carries options of its own, which win over `options`.
            let hasOwnOptions: Bool
        }
        let sources: [Source]
        let options: StashIdentifyOptions
        /// False when the server has no saved Identify setup and the fallback runs.
        let usesServerDefaults: Bool
        let sourcesInput: [[String: Any]]
        let optionsInput: [String: Any]
    }

    private static let fallbackIdentifyOptions = StashIdentifyOptions(
        fieldOptions: [
            StashIdentifyFieldOption(field: "title", strategy: "OVERWRITE", createMissing: nil),
            StashIdentifyFieldOption(field: "studio", strategy: "MERGE", createMissing: true),
            StashIdentifyFieldOption(field: "performers", strategy: "MERGE", createMissing: true),
            StashIdentifyFieldOption(field: "tags", strategy: "MERGE", createMissing: true),
        ],
        setCoverImage: true,
        setOrganized: false,
        // Unset = every performer gender, as in Stash's dialog.
        includeMalePerformers: nil,
        performerGenders: nil,
        skipMultipleMatches: true,
        skipMultipleMatchTag: nil,
        skipSingleNamePerformers: true,
        skipSingleNamePerformerTag: nil
    )

    /// Display name of a scraper source; Stash names its built-in one "Auto Tag".
    private static func identifyScraperName(_ id: String) -> String {
        id == StashIdentifyAutoTag.scraperID ? StashIdentifyAutoTag.name : id
    }

    /// Never empty: without a saved setup Stash's built-in Auto Tag scraper runs, also on a
    /// server without stash-box.
    static func identifyPlan(from config: StashConfigurationResult?) -> IdentifyPlan {
        let boxes = config?.general?.stashBoxes ?? []
        let boxName: (String) -> String = { endpoint in
            boxes.first { $0.endpoint == endpoint }.flatMap { $0.name } ?? endpoint
        }
        let identifyDefaults = config?.defaults?.identify
        var sources: [IdentifyPlan.Source] = []
        var sourcesInput: [[String: Any]] = []
        if let defaultSources = identifyDefaults?.sources, !defaultSources.isEmpty {
            for src in defaultSources {
                // A stash-box or a scraper (the web UI's Identify can use both).
                let ref: [String: Any]
                let name: String
                if let endpoint = src.source?.stash_box_endpoint {
                    ref = ["stash_box_endpoint": endpoint]
                    name = boxName(endpoint)
                } else if let scraperId = src.source?.scraper_id {
                    ref = ["scraper_id": scraperId]
                    name = identifyScraperName(scraperId)
                } else {
                    continue
                }
                var entry: [String: Any] = ["source": ref]
                if let opts = src.options {
                    entry["options"] = identifyOptionsDict(opts)
                }
                sourcesInput.append(entry)
                sources.append(.init(name: name, endpoint: ref["stash_box_endpoint"] as? String ?? "", hasOwnOptions: src.options != nil))
            }
        }
        if sourcesInput.isEmpty {
            // Stash's defaults: the first stash-box, then Auto Tag with its own options.
            if let box = boxes.first {
                sourcesInput.append(["source": ["stash_box_endpoint": box.endpoint]])
                sources.append(.init(name: box.name ?? box.endpoint, endpoint: box.endpoint, hasOwnOptions: false))
            }
            let autoTag = StashIdentifyAutoTag.scraperID
            sourcesInput.append([
                "source": ["scraper_id": autoTag],
                "options": StashIdentifyAutoTag.defaultSourceOptions,
            ])
            sources.append(.init(name: identifyScraperName(autoTag), endpoint: "", hasOwnOptions: true))
        }
        let options = identifyDefaults?.options ?? fallbackIdentifyOptions
        return IdentifyPlan(
            sources: sources,
            options: options,
            usesServerDefaults: identifyDefaults?.options != nil || !(identifyDefaults?.sources ?? []).isEmpty,
            sourcesInput: sourcesInput,
            optionsInput: identifyOptionsDict(options)
        )
    }

    /// Starts Identify with server defaults. Pass `sceneIDs` to scope to those scenes; omit for library-wide.
    /// Completion: `(success, message, jobId)` — `jobId` can be polled via ``waitForJob``.
    func triggerIdentify(sceneIDs: [String]? = nil, completion: @escaping (Bool, String, String?) -> Void) {
        // Step 1: fetch configured stash-box endpoints from server
        let configQuery = GraphQLQueries.loadQuery(named: StashServerCapabilities.configurationQueryName)
        let configBody: [String: Any] = ["query": configQuery]
        guard let configData = try? JSONSerialization.data(withJSONObject: configBody),
              let configString = String(data: configData, encoding: .utf8) else {
            completion(false, tr("error_build_configuration_request"), nil)
            return
        }

        performGraphQLQuery(query: configString) { (response: StashConfigurationResponse?) in
            // Step 2: sources and options — server defaults if present, otherwise all boxes
            // with the fallback options.
            guard let configuration = response?.data?.configuration else {
                completion(false, tr("error_start_identify_please_check_your"), nil)
                return
            }
            let plan = Self.identifyPlan(from: configuration)
            let sources = plan.sourcesInput
            let options = plan.optionsInput
            let boxes = plan.sources.map(\.name)

            var input: [String: Any] = ["sources": sources, "options": options]
            if let sceneIDs, !sceneIDs.isEmpty {
                input["sceneIDs"] = sceneIDs
            } else {
                input["paths"] = []
            }

            let identifyQuery = GraphQLQueries.loadQuery(named: "metadataIdentify")
            let body: [String: Any] = ["query": identifyQuery, "variables": ["input": input]]
            guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
                  let bodyString = String(data: bodyData, encoding: .utf8) else {
                completion(false, tr("error_build_identify_request"), nil)
                return
            }

            self.performGraphQLQuery(query: bodyString) { (response: GenericMutationResponse?) in
                if let jobId = response?.data?["metadataIdentify"], !jobId.isEmpty {
                    let names = boxes.joined(separator: ", ")
                    if let sceneIDs, sceneIDs.count == 1 {
                        completion(true, tr("hint_identify_started_for_this_scene", names), jobId)
                    } else if let sceneIDs, !sceneIDs.isEmpty {
                        completion(true, tr("hint_identify_started_for_arg_scenes", sceneIDs.count, names), jobId)
                    } else {
                        completion(true, tr("action_identify_started_using_arg", names), jobId)
                    }
                } else if response != nil {
                    // Older servers may omit / null the job id; treat as started without tracking.
                    let names = boxes.joined(separator: ", ")
                    completion(true, tr("action_identify_started_using_arg", names), nil)
                } else {
                    completion(false, tr("error_start_identify_please_check_your"), nil)
                }
            }
        }
    }

    /// Polls `findJob` until the job finishes, fails, or `timeout` elapses.
    func waitForJob(
        id jobId: String,
        pollInterval: TimeInterval = 1.0,
        timeout: TimeInterval = 180,
        completion: @escaping (Bool, String) -> Void
    ) {
        let deadline = Date().addingTimeInterval(timeout)
        var sawJob = false

        func poll() {
            self.fetchJob(id: jobId) { job in
                if let job {
                    sawJob = true
                    switch job.status.uppercased() {
                    case "FINISHED":
                        completion(true, job.description ?? tr("action_identify_finished"))
                    case "FAILED":
                        completion(false, job.error ?? tr("error_identify"))
                    case "CANCELLED":
                        completion(false, tr("action_identify_was_cancelled"))
                    default:
                        // READY / RUNNING / STOPPING
                        guard Date() < deadline else {
                            completion(false, tr("action_identify_timed_out"))
                            return
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + pollInterval) {
                            poll()
                        }
                    }
                    return
                }

                // Job missing from queue: finished jobs are often purged quickly.
                if sawJob {
                    completion(true, tr("action_identify_finished"))
                    return
                }
                guard Date() < deadline else {
                    completion(false, tr("action_identify_job_not_found"))
                    return
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + pollInterval) {
                    poll()
                }
            }
        }

        poll()
    }

    /// Die komplette Job-Queue des Servers, laufende zuerst, dann wartende.
    func fetchJobQueue() async -> [StashQueuedJob]? {
        struct Response: Codable {
            struct Data: Codable { let jobQueue: [StashQueuedJob]? }
            let data: Data?
        }
        let query = GraphQLQueries.loadQuery(named: "jobQueue")
        guard let data = try? await GraphQLClient.shared.executeRaw(query: query, variables: [:]),
              let response = try? JSONDecoder().decode(Response.self, from: data)
        else { return nil }
        let rank: (StashQueuedJob) -> Int = { $0.isRunning ? 0 : ($0.status == "STOPPING" ? 1 : ($0.isQueued ? 2 : 3)) }
        return (response.data?.jobQueue ?? []).sorted {
            let (a, b) = (rank($0), rank($1))
            return a != b ? a < b : (Int($0.id) ?? 0) < (Int($1.id) ?? 0)
        }
    }

    /// Bricht einen laufenden oder wartenden Job ab.
    func stopJob(id jobId: String) async -> Bool {
        let query = GraphQLQueries.loadQuery(named: "stopJob")
        guard let data = try? await GraphQLClient.shared.executeRaw(query: query, variables: ["id": jobId]),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return false }
        return ((json["data"] as? [String: Any])?["stopJob"] as? Bool) ?? false
    }

    private func fetchJob(id jobId: String, completion: @escaping (StashJob?) -> Void) {
        let query = GraphQLQueries.loadQuery(named: "findJob")
        let body: [String: Any] = ["query": query, "variables": ["input": ["id": jobId]]]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(nil)
            return
        }

        // Avoid toggling global `isLoading` while polling.
        GraphQLClient.shared.execute(query: bodyString) { (result: Result<FindJobResponse, GraphQLNetworkError>) in
            DispatchQueue.main.async {
                switch result {
                case .success(let response):
                    completion(response.data?.findJob)
                case .failure:
                    completion(nil)
                }
            }
        }
    }

    /// Starts a scoped generate job. Completion: `(success, message, jobId)`.
    func triggerGenerateReturningJobId(
        covers: Bool = false,
        previews: Bool = false,
        imagePreviews: Bool = false,
        sprites: Bool = false,
        markers: Bool = false,
        markerImagePreviews: Bool = false,
        markerScreenshots: Bool = false,
        transcodes: Bool = false,
        phashes: Bool = false,
        interactiveHeatmapsSpeeds: Bool = false,
        clipPreviews: Bool = false,
        imageThumbnails: Bool = false,
        imagePhashes: Bool = false,
        overwrite: Bool = false,
        sceneIDs: [String]? = nil,
        markerIDs: [String]? = nil,
        completion: @escaping (Bool, String, String?) -> Void
    ) {
        // Only send enabled flags + scope — matches Stash web and avoids odd no-op jobs.
        var input: [String: Any] = [:]
        if covers { input["covers"] = true }
        // Stash renders animated image previews only inside the video preview task, so
        // `imagePreviews` alone is a job that does nothing (the web UI greys it out without
        // Previews). Existing video previews are skipped unless `overwrite` is set.
        if previews || imagePreviews { input["previews"] = true }
        if imagePreviews { input["imagePreviews"] = true }
        if sprites { input["sprites"] = true }
        if markers { input["markers"] = true }
        if markerImagePreviews { input["markerImagePreviews"] = true }
        if markerScreenshots { input["markerScreenshots"] = true }
        if transcodes { input["transcodes"] = true }
        if phashes { input["phashes"] = true }
        if interactiveHeatmapsSpeeds { input["interactiveHeatmapsSpeeds"] = true }
        if clipPreviews { input["clipPreviews"] = true }
        if imageThumbnails { input["imageThumbnails"] = true }
        if imagePhashes { input["imagePhashes"] = true }
        if overwrite { input["overwrite"] = true }
        if let sceneIDs, !sceneIDs.isEmpty {
            input["sceneIDs"] = sceneIDs
        }
        if let markerIDs, !markerIDs.isEmpty {
            input["markerIDs"] = markerIDs
        }
        let query = GraphQLQueries.loadQuery(named: "metadataGenerate")
        let body: [String: Any] = ["query": query, "variables": ["input": input]]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            completion(false, tr("error_build_generate_request"), nil)
            return
        }
        performGraphQLQuery(query: bodyString) { (response: GenericMutationResponse?) in
            if let jobId = response?.data?["metadataGenerate"], !jobId.isEmpty {
                completion(true, tr("action_generate_started_successfully"), jobId)
            } else if response != nil {
                completion(true, tr("action_generate_started_successfully"), nil)
            } else {
                completion(false, tr("error_start_generate_please_check_your"), nil)
            }
        }
    }

    // MARK: - Server tasks (Settings › Server, as on the web UI's Tasks page)

    /// Result of a server task: whether the server took it, and its job id or returned text.
    struct ServerTaskResult {
        let ok: Bool
        let value: String?
        let error: String?
    }

    /// Runs one task mutation and reads `data.<field>`. GraphQL errors come back as the
    /// server's own message instead of a generic failure.
    func runServerTask(_ queryName: String, field: String, input: [String: Any]?) async -> ServerTaskResult {
        let query = GraphQLQueries.loadQuery(named: queryName)
        let variables: [String: Any] = input.map { ["input": $0] } ?? [:]
        do {
            let data = try await GraphQLClient.shared.executeRaw(query: query, variables: variables)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return ServerTaskResult(ok: false, value: nil, error: tr("unreadable_server_response"))
            }
            if let errors = json["errors"] as? [[String: Any]], !errors.isEmpty {
                let message = errors.compactMap { $0["message"] as? String }.joined(separator: "\n")
                return ServerTaskResult(ok: false, value: nil, error: message.isEmpty ? tr("server_rejected_task") : message)
            }
            let value = (json["data"] as? [String: Any])?[field]
            let text = value as? String ?? (value as? NSNumber)?.stringValue
            return ServerTaskResult(ok: true, value: text, error: nil)
        } catch {
            AppLog.error("❌ \(queryName) failed: \(error.localizedDescription)")
            return ServerTaskResult(ok: false, value: nil, error: error.localizedDescription)
        }
    }

    /// Removes database entries whose files are gone. `dryRun` only logs what it would remove.
    func triggerClean(dryRun: Bool) async -> ServerTaskResult {
        await runServerTask("metadataClean", field: "metadataClean", input: ["dryRun": dryRun])
    }

    /// Deletes generated files without a database entry (the web UI's defaults: everything).
    func triggerCleanGenerated() async -> ServerTaskResult {
        await runServerTask("metadataCleanGenerated", field: "metadataCleanGenerated", input: [
            "blobFiles": true, "sprites": true, "screenshots": true, "transcodes": true,
            "markers": true, "imageThumbnails": true, "dryRun": false
        ])
    }

    func triggerOptimiseDatabase() async -> ServerTaskResult {
        await runServerTask("optimiseDatabase", field: "optimiseDatabase", input: nil)
    }

    /// Writes a database backup into the server's backup directory. Runs synchronously on the
    /// server; `value` is empty because nothing is downloaded.
    func triggerBackupDatabase() async -> ServerTaskResult {
        await runServerTask("backupDatabase", field: "backupDatabase", input: ["download": false])
    }

    /// Generates still thumbnails for markers on a scene (frame at each marker's start time).
    ///
    /// Important: scope via `sceneIDs`, not only `markerIDs`. Stash's per-marker generate path
    /// does not create `generated/markers/<hash>/`, so screenshot writes fail for new scenes.
    func generateMarkerScreenshots(sceneId: String, completion: @escaping (Bool, String?) -> Void) {
        guard !sceneId.isEmpty else {
            completion(false, nil)
            return
        }
        triggerGenerateReturningJobId(
            markerScreenshots: true,
            overwrite: true,
            sceneIDs: [sceneId]
        ) { success, _, jobId in
            completion(success, jobId)
        }
    }

    /// Generates the video preview (`markers`) and animated image preview (`markerImagePreviews`)
    /// for a scene's markers — what Feeds and the marker cards play. Without this a new marker
    /// had no preview until someone ran Generate on the server.
    ///
    /// No `overwrite`: Stash skips markers that already have their files, so only the new one
    /// is rendered. Scoped by `sceneIDs` for the same directory reason as the screenshots.
    func generateMarkerPreviews(sceneId: String, completion: ((Bool) -> Void)? = nil) {
        guard !sceneId.isEmpty else {
            completion?(false)
            return
        }
        triggerGenerateReturningJobId(
            markers: true,
            markerImagePreviews: true,
            sceneIDs: [sceneId]
        ) { success, _, _ in
            if !success {
                AppLog.error("⚠️ Marker preview generate failed to start for scene \(sceneId)")
            }
            completion?(success)
        }
    }

    struct GenerateData: Codable {
        let metadataGenerate: Int?
    }
}
