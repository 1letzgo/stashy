//
//  StashDBViewModel+FeedPaging.swift
//  stashy
//

import Foundation

extension StashDBViewModel {
    // Feed-paging safety valves. Client-side filtering (previews without a preview path,
    // markers without streams) and dedup against random-sort pages can otherwise page
    // through an entire library and hammer the server with unbounded requests.
    // Caps are deliberately generous: sparse libraries NEED many-page chases to
    // surface their first playable items.
    static let maxFeedNoProgressPages = 6
    static let maxFeedConsecutiveFailures = 3
    static let maxPreviewsEmptyChasePages = 30

    /// Visible Reels sub-feed. Prefetch / stale completions for other modes are dropped.
    enum ReelsFeedKind: String {
        case scenes, markers, clips, previews
    }

    /// Stable identity of a Reels page-1 query (sort + saved filter + live chips + overlay).
    struct ReelsFeedSignature: Equatable {
        let kind: ReelsFeedKind
        let sortField: String
        let direction: String
        let filterId: String?
        let liveKey: String
        let performerId: String?
        let tagIds: String
        let studioId: String?
    }

    func makeReelsFeedSignature(
        kind: ReelsFeedKind,
        sortField: String,
        direction: String,
        filterId: String?,
        liveFilter: [String: Any]?,
        performerId: String?,
        tagIds: [String],
        studioId: String?
    ) -> ReelsFeedSignature {
        ReelsFeedSignature(
            kind: kind,
            sortField: sortField,
            direction: direction,
            filterId: filterId,
            liveKey: liveFilterKey(liveFilter),
            performerId: performerId,
            tagIds: tagIds.sorted().joined(separator: ","),
            studioId: studioId
        )
    }

    func rememberReelsFeedSignature(_ signature: ReelsFeedSignature) {
        reelsFeedSignatures[signature.kind] = signature
    }

    /// True when this mode already has rows that match `signature` — skip a page-1 refetch.
    func hasWarmReelsFeed(_ kind: ReelsFeedKind, signature: ReelsFeedSignature) -> Bool {
        guard reelsFeedSignatures[kind] == signature else { return false }
        switch kind {
        case .scenes: return !scenes.isEmpty && !isLoadingScenes
        case .markers: return !sceneMarkers.isEmpty && !isLoadingMarkers
        case .clips: return !clips.isEmpty && !isLoadingClips
        case .previews: return !previews.isEmpty && !isLoadingPreviews
        }
    }

    /// Drop in-flight work for every Reels feed except `kind` so a mode switch
    /// does not keep hammering Stash (old find* + stream prefetch).
    func abandonInactiveReelsFeeds(keeping kind: ReelsFeedKind) {
        activeReelsFeed = kind
        if kind != .scenes {
            scenesFetchGeneration += 1
            scenesInitialInflightKey = nil
            isLoadingScenes = false
            isLoadingMoreScenes = false
        }
        if kind != .markers {
            markersFetchGeneration += 1
            markersInitialInflightKey = nil
            isLoadingMarkers = false
            isLoading = false
        }
        if kind != .clips {
            clipsFetchGeneration += 1
            clipsInitialInflightKey = nil
            isLoadingClips = false
        }
        if kind != .previews {
            previewsFetchGeneration += 1
            previewsInitialInflightKey = nil
            isLoadingPreviews = false
            isLoadingMorePreviews = false
        }
    }

    func setActiveReelsFeed(_ kind: ReelsFeedKind?) {
        if activeReelsFeed != kind {
            }
        activeReelsFeed = kind
    }

    func forgetAllReelsFeedSignatures() {
        reelsFeedSignatures.removeAll()
        activeReelsFeed = nil
    }

    func feedCriteriaKey(_ parts: [String?]) -> String {
        parts.map { $0 ?? "-" }.joined(separator: "|")
    }

    /// Identity of a live filter for the feed signature and the initial-fetch single-flight.
    /// Must include the values: keys alone made "no tag" (an empty `tags` criterion) and
    /// "tag X" — or tag A and tag B — the same key, so Feeds treated the new timeline as
    /// already loaded and never refetched it.
    func liveFilterKey(_ liveFilter: [String: Any]?) -> String {
        guard let liveFilter else { return "none" }
        if JSONSerialization.isValidJSONObject(liveFilter),
           let data = try? JSONSerialization.data(withJSONObject: liveFilter, options: [.sortedKeys]),
           let json = String(data: data, encoding: .utf8) {
            return json
        }
        return liveFilter.keys.sorted().joined(separator: ",") + "#\(liveFilter.count)"
    }

    func feedAllowsLoadMore(_ feed: String) -> Bool {
        (feedFailureStreaks[feed] ?? 0) < Self.maxFeedConsecutiveFailures
    }

    func noteFeedFailure(_ feed: String) {
        feedFailureStreaks[feed] = (feedFailureStreaks[feed] ?? 0) + 1
        if feedFailureStreaks[feed] == Self.maxFeedConsecutiveFailures {
            AppLog.error("⚠️ Feed \(feed): \(Self.maxFeedConsecutiveFailures) consecutive page failures — pausing auto-paging")
            errorMessage = tr("hint_feed_paused_after_repeated_loading")
        }
    }

    func resetFeedPagingState(_ feed: String) {
        feedFailureStreaks[feed] = 0
        switch feed {
        case "scenes": scenesNoProgressStreak = 0
        case "markers": markersNoProgressStreak = 0
        case "previews":
            previewsNoProgressStreak = 0
            previewsEmptyChaseCount = 0
        case "clips": clipsNoProgressStreak = 0
        default: break
        }
    }

    /// Returns true when paging should stop because the last pages added nothing new.
    func noteFeedProgress(feed: String, addedCount: Int, isInitialLoad: Bool, markHasMore: (Bool) -> Void) {
        if isInitialLoad || addedCount > 0 {
            switch feed {
            case "scenes": scenesNoProgressStreak = 0
            case "markers": markersNoProgressStreak = 0
            case "previews": previewsNoProgressStreak = 0
            case "clips": clipsNoProgressStreak = 0
            default: break
            }
            return
        }
        let streak: Int
        switch feed {
        case "scenes": scenesNoProgressStreak += 1; streak = scenesNoProgressStreak
        case "markers": markersNoProgressStreak += 1; streak = markersNoProgressStreak
        case "previews": previewsNoProgressStreak += 1; streak = previewsNoProgressStreak
        case "clips": clipsNoProgressStreak += 1; streak = clipsNoProgressStreak
        default: streak = 0
        }
        if streak >= Self.maxFeedNoProgressPages {
            AppLog.debug("📥 Feed \(feed): \(streak) pages without new items — stopping pagination")
            markHasMore(false)
        }
    }
}
