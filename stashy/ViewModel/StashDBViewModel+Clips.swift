//
//  StashDBViewModel+Clips.swift
//  stashy
//

import SwiftUI
import Combine

extension StashDBViewModel {
    /// One-shot clip page (video images) that does not mutate catalog `clips`.
    func fetchClipPage(
        sortBy: ImageSortOption,
        filter: SavedFilter? = nil,
        page: Int = 1,
        perPage: Int = 20,
        completion: @escaping (_ images: [StashImage], _ total: Int) -> Void
    ) {
        let query = GraphQLQueries.queryWithFragments("findImages")
        let variables: [String: Any] = [
            "filter": findFilter(page: page, perPage: perPage, sort: sortBy, randomSeed: .images),
            "image_filter": Self.clipImageFilter(savedCriteria(filter))
        ]
        guard let bodyString = Self.requestBody(query, variables) else {
            completion([], 0)
            return
        }
        performGraphQLQuery(query: bodyString) { (response: GalleryImagesResponse?) in
            let result = response?.data?.findImages
            let images = result?.images ?? []
            let total = result?.count ?? images.count
            DispatchQueue.main.async {
                completion(images, total)
            }
        }
    }

    /// File extensions the Clips feed treats as video or animation.
    nonisolated static let clipExtensions = ["mp4", "gif", "webp", "mov", "webm", "m4v", "mkv"]

    /// The given image criteria limited to clip files. Each extension is a `path INCLUDES`
    /// criterion (a plain SQL `LIKE`), chained with `OR` and joined to the rest with `AND`.
    /// A `MATCHES_REGEX` on `path` made Stash run its regex on every image row: over two
    /// seconds per page on a large library. The regex stays only when the criteria already
    /// use `AND` / `OR` / `NOT` themselves, since Stash allows one of them per level.
    nonisolated static func clipImageFilter(_ criteria: [String: Any]) -> [String: Any] {
        var result = criteria
        result["path"] = nil
        if result["AND"] != nil || result["OR"] != nil || result["NOT"] != nil {
            result["path"] = [
                "value": "(?i).*\\.(" + clipExtensions.joined(separator: "|") + ")$",
                "modifier": "MATCHES_REGEX"
            ]
            return result
        }
        var chain: [String: Any]?
        for ext in clipExtensions.reversed() {
            var node: [String: Any] = ["path": ["value": "." + ext, "modifier": "INCLUDES"]]
            if let next = chain { node["OR"] = next }
            chain = node
        }
        result["AND"] = chain
        return result
    }

    func fetchClips(sortBy: ImageSortOption = .dateDesc, filter: SavedFilter? = nil, isInitialLoad: Bool = true, liveFilter: [String: Any]? = nil) {
        if isInitialLoad {
            let key = feedCriteriaKey([
                "clips", sortBy.sortField, sortBy.direction,
                filter?.id, liveFilterKey(liveFilter)
            ])
            if clipsInitialInflightKey == key, isLoadingClips {
                AppLog.debug("📥 fetchClips: identical initial fetch already in flight — skipping")
                return
            }
            clipsInitialInflightKey = key

            clipsFetchGeneration += 1
            currentClipsPage = 1
            isLoadingClips = true
            hasMoreClips = true
            currentClipSortOption = sortBy
            currentClipFilter = filter
            currentClipLiveFilter = liveFilter ?? [:]
        } else {
            isLoadingClips = true
        }
        
        let page = isInitialLoad ? 1 : currentClipsPage + 1
        let perPage = clipsPerPage
        let requestGeneration = clipsFetchGeneration

        let query = GraphQLQueries.queryWithFragments("findImages")

        // Saved / live criteria; the video-extension part is added by `clipImageFilter`,
        // which replaces their `path`.
        var imageFilter = savedCriteria(filter)
        if let filter, filter.id != "merged_temp" {
            imageFilter.merge(sanitizeFilter(filter.stashyLiveFragment)) { _, live in live }
        }
        imageFilter.merge(sanitizeFilter(currentClipLiveFilter)) { _, live in live }

        let variables: [String: Any] = [
            "filter": findFilter(page: page, perPage: perPage, sort: currentClipSortOption, randomSeed: .images),
            "image_filter": Self.clipImageFilter(sanitizeFilter(imageFilter))
        ]
        
        AppLog.debug("🔍 fetchClips: Variables = \(variables)")
        
        guard let bodyString = Self.requestBody(query, variables) else {
            isLoadingClips = false
            if errorMessage == nil {
                errorMessage = tr("error_load_clips")
            }
            return
        }

        AppLog.debug("🔍 fetchClips: Raw Body = \(bodyString)")

        performGraphQLQuery(query: bodyString, clearsGlobalErrorMessageOnStart: false) { (response: GalleryImagesResponse?) in
            DispatchQueue.main.async {
                guard requestGeneration == self.clipsFetchGeneration else { return }
                if let result = response?.data?.findImages {
                    var addedCount = 0
                    if isInitialLoad {
                        self.clipsInitialInflightKey = nil
                        self.clips = result.images
                        self.totalClips = result.count
                        self.resetFeedPagingState("clips")
                    } else {
                        let existingIds = Set(self.clips.map { $0.id })
                        let newClips = result.images.filter { !existingIds.contains($0.id) }
                        self.clips.append(contentsOf: newClips)
                        addedCount = newClips.count
                    }

                    self.hasMoreClips = result.images.count == perPage
                    if !isInitialLoad {
                        self.noteFeedProgress(feed: "clips", addedCount: addedCount, isInitialLoad: false) {
                            self.hasMoreClips = $0
                        }
                    }
                    self.currentClipsPage = page
                    self.errorMessage = nil
                } else {
                    if isInitialLoad {
                        self.clipsInitialInflightKey = nil
                    }
                    if isInitialLoad, self.clips.isEmpty {
                        if self.errorMessage == nil {
                            self.errorMessage = tr("error_load_clips")
                        }
                    }
                    self.noteFeedFailure("clips")
                }
                self.isLoadingClips = false
            }
        }
    }
    
    func loadMoreClips() {
        if !isLoadingClips, hasMoreClips, feedAllowsLoadMore("clips") {
            fetchClips(sortBy: currentClipSortOption, filter: currentClipFilter, isInitialLoad: false)
        }
    }
}
