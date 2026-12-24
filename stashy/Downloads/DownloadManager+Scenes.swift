//
//  DownloadManager+Scenes.swift
//  stashy
//

import Foundation

#if !os(tvOS)
extension DownloadManager {
    /// Cap for "newest scenes only" of a performer / studio / tag / group. Separate from the
    /// image batch: one scene is a whole video file.
    static var sceneNewestBatchSize: Int { TabManager.shared.sceneDownloadBatchSize }

    /// True unless the set is known to hold no more than `batch` items — then "Sync newest N"
    /// would do exactly what "Sync newest" does.
    static func showsSyncNewestBatch(count: Int?, batch: Int) -> Bool {
        guard let count, count > 0 else { return true }
        return count > batch
    }

    // MARK: - Bulk scene downloads (performer / studio / tag / group)

    /// Which library object a bulk scene download belongs to.
    enum SceneDownloadScope {
        case performer(id: String)
        case studio(id: String)
        case tag(id: String)
        case group(id: String)
        /// A saved scene filter, already sanitised into a `scene_filter` fragment.
        case savedFilter(sceneFilter: [String: Any])

        /// `scene_filter` fragment selecting that object's scenes.
        var sceneFilter: [String: Any] {
            switch self {
            case .performer(let id):
                return ["performers": ["value": [id], "modifier": "INCLUDES"]]
            case .studio(let id):
                return ["studios": ["value": [id], "modifier": "INCLUDES", "depth": StudioCountsStore.contentDepth]]
            case .tag(let id):
                return ["tags": ["value": [id], "modifier": "INCLUDES", "depth": TagHierarchy.contentDepth]]
            case .group(let id):
                return ["groups": ["value": [id], "modifier": "INCLUDES"]]
            case .savedFilter(let sceneFilter):
                return sceneFilter
            }
        }
    }

    /// Queues every scene of a performer / studio / tag / group for download, newest first.
    /// `limit` nil takes all of them. Scenes already downloaded (or downloading) are skipped,
    /// so running it again after new scenes appeared only fetches the additions.
    func downloadScenes(for scope: SceneDownloadScope, limit: Int?, scopeName: String) {
        guard requireDownloadEntitlement() else { return }
        let generation = storeGeneration
        let sceneFilter = scope.sceneFilter
        Task {
            let query = GraphQLQueries.queryWithFragments("findScenes")
            let listing = await DownloadListWalker.collect(
                limit: limit, pageSize: 100, isCurrent: { self.storeGeneration == generation }
            ) { page, perPage -> (items: [Scene], total: Int) in
                let response: AltScenesResponse = try await GraphQLClient.shared.execute(query: query, variables: [
                    "filter": ["page": page, "per_page": perPage, "sort": "date", "direction": "DESC"],
                    "scene_filter": sceneFilter
                ])
                guard let found = response.data?.findScenes else { throw URLError(.cannotParseResponse) }
                return (found.scenes, found.count)
            }
            guard let listing else { return }
            let fresh = listing.items.filter {
                !self.isDownloaded(id: $0.id) && (self.activeDownloads[$0.id].map(\.failed) ?? true)
            }
            if !fresh.isEmpty { self.downloadScenes(fresh) }
            if !listing.isComplete {
                self.notifyIncompleteList(isEmpty: listing.items.isEmpty)
            } else if fresh.isEmpty {
                self.notifyDownload(
                    listing.items.isEmpty ? tr("empty_scenes_for_arg", scopeName) : tr("all_scenes_already_downloaded"),
                    icon: "checkmark.circle.fill"
                )
            } else {
                self.notifyDownload(tr("downloading_arg_scene_s_from", fresh.count, scopeName), icon: "arrow.down.circle.fill")
            }
        }
    }

    /// A page of the list could not be loaded: say so instead of quietly fetching less.
    func notifyIncompleteList(isEmpty: Bool) {
        notifyDownload(
            isEmpty ? tr("error_download") : tr("error_download_list_incomplete"),
            icon: "exclamationmark.triangle.fill",
            isError: true
        )
    }
}
#endif
