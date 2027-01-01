//
//  AITagSuggestionManager.swift
//  stashy
//
//  Tag Suggestion (stashy+): tags proposed from the library's own statistics.
//
//  The whole library is counted once into a local statistics model:
//
//  * how often each performer is tagged with each tag, and the same for studios and for the
//    library as a whole, scenes and images apart
//  * how often each gallery is tagged with each tag
//  * which tags occur *together* on the same item more often than chance
//
//  A tag is scored against its base rate in the library (`AITagStatsMath.suggest`): what a
//  performer, gallery, studio or the item's own tags say counts by how far it lies from that
//  rate. Shown is what is likely or clearly more likely here than usual, so the list can be
//  shorter than configured.
//
//  Suggestions are then plain lookups — no network round trip while browsing, no
//  image analysis, nothing that leaves the device. Co-occurrence is what makes a
//  suggestion specific to the item rather than to its performer: statistics about a
//  performer answer the same for every clip they are in, while the tags an item
//  already carries say something about this item alone.
//

#if !os(tvOS)

import Foundation
import Combine
import SwiftUI

// MARK: - Model

struct AITagSuggestion: Identifiable, Equatable {
    enum Source: String, Codable {
        case performer   // how often this performer carries the tag
        case gallery     // how often this gallery carries the tag
        case studio      // how often this studio carries the tag
        case related     // co-occurrence with the tags the item already has
        case title       // the tag's name or an alias stands in the item's title
        case marker      // a marker of the scene carries the tag
        case similar     // the scenes closest to this one carry the tag
    }

    let tag: Tag
    let confidence: Double
    let source: Source

    var id: String { tag.id }
}

/// What a suggestion is made for. Scenes, markers, clips and pictures all reach the
/// same statistics; only the write path and the metadata they can offer differ.
struct AITagTarget: Identifiable, Equatable {
    enum Kind: String, Equatable {
        case image
        case scene
        case marker
    }

    let kind: Kind
    let entityId: String
    /// Everything the item carries, primary tag included — used for co-occurrence and
    /// to keep a tag from being suggested twice.
    let tags: [Tag]
    /// A marker's primary tag is set separately in Stash and must stay out of `tag_ids`.
    let primaryTagId: String?
    let performerIds: [String]
    let studioId: String?
    let galleryIds: [String]
    var title: String? = nil
    /// Scenes: the tags of the scene's markers, when the scene was loaded with them.
    var markerTagIds: [String] = []
    /// Scenes: the scene's date, to recognise scenes of one shoot.
    var date: String? = nil

    var id: String { "\(kind.rawValue)-\(entityId)" }

    static func image(_ image: StashImage) -> AITagTarget {
        AITagTarget(
            kind: .image,
            entityId: image.id,
            tags: image.tags ?? [],
            primaryTagId: nil,
            performerIds: (image.performers ?? []).map(\.id),
            studioId: image.studio?.id,
            galleryIds: (image.galleries ?? []).map(\.id),
            title: image.title
        )
    }

    static func scene(_ scene: Scene) -> AITagTarget {
        AITagTarget(
            kind: .scene,
            entityId: scene.id,
            tags: scene.tags ?? [],
            primaryTagId: nil,
            performerIds: scene.performers.map(\.id),
            studioId: scene.studio?.id,
            galleryIds: (scene.galleries ?? []).map(\.id),
            title: scene.title,
            markerTagIds: markerTagIds(of: scene),
            date: scene.date
        )
    }

    private static func markerTagIds(of scene: Scene) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for marker in scene.sceneMarkers ?? [] {
            for id in [marker.primaryTag?.id].compactMap({ $0 }) + (marker.tags ?? []).map(\.id) where seen.insert(id).inserted {
                out.append(id)
            }
        }
        return out
    }

    /// Markers carry their own tags, so they are tagged as themselves — not as their
    /// scene. Their scene still supplies the performers the statistics need.
    static func marker(_ marker: SceneMarker) -> AITagTarget {
        var tags = marker.tags ?? []
        if let primary = marker.primaryTag, !tags.contains(where: { $0.id == primary.id }) {
            tags.insert(primary, at: 0)
        }
        return AITagTarget(
            kind: .marker,
            entityId: marker.id,
            tags: tags,
            primaryTagId: marker.primaryTag?.id,
            performerIds: (marker.scene?.performers ?? []).map(\.id),
            studioId: nil,
            galleryIds: []
        )
    }
}

/// Every scene of the library (tagged or not), persisted beside the statistics: a few ids and numbers for scoring, plus
/// the scene as the lists load it (`SceneListFields`) for its card. For You and Similar Scenes
/// work from it alone, without asking the server.
struct LocalSceneIndex: Codable {
    struct Entry: Codable {
        let id: String
        let title: String?
        /// Tag, performer and studio ids.
        let t: [String]
        let p: [String]
        let s: String?
        /// Play count, O count, rating (0–100), last played, watched seconds, file duration.
        let pc: Int
        let oc: Int
        let r: Int?
        let lp: Date?
        let pd: Double?
        let d: Double?
        /// The scene for its card.
        var scene: Scene?

        /// Played from this app: counts at once, not only after the next statistics build.
        func playedNow(at date: Date) -> Entry {
            let stamp = ISO8601DateFormatter().string(from: date)
            return Entry(id: id, title: title, t: t, p: p, s: s, pc: pc + 1, oc: oc, r: r, lp: date, pd: pd, d: d,
                         scene: scene?.withPlay(count: pc + 1, at: stamp))
        }
    }
    var builtAt: Date
    var scenes: [Entry]
    var performerNames: [String: String]
    var studioNames: [String: String]
    var tagNames: [String: String]?
}

/// The counts of one kind of item (scenes or images). Scenes and images are counted apart: an
/// image library is usually far larger and tagged with another vocabulary, and mixed in it
/// would decide what a scene is offered.
struct AITagKindStats: Codable, Equatable {
    /// Items counted here. Images beyond `AITagStatsMath.galleryImageCap` of a gallery are not.
    var itemCount = 0
    /// performer id → tag id → number of that performer's items carrying the tag
    var performerCounts: [String: [String: Int]] = [:]
    var performerTotals: [String: Int] = [:]
    var studioCounts: [String: [String: Int]] = [:]
    var studioTotals: [String: Int] = [:]
    /// tag id → co-occurring tag id → number of items carrying both (strongest associations only)
    var pairCounts: [String: [String: Int]] = [:]
    var tagTotals: [String: Int] = [:]
    /// tag id → tags that should meet it by chance but (almost) never do: they rule each other out
    var excludes: [String: [String]] = [:]

    /// One more item with these tags (the statistics build).
    mutating func absorb(tagIds: [String], performerIds: [String], studioId: String?) {
        itemCount += 1
        for tagId in tagIds {
            tagTotals[tagId, default: 0] += 1
        }
        for tagId in tagIds {
            for other in tagIds where other != tagId {
                pairCounts[tagId, default: [:]][other, default: 0] += 1
            }
        }
        for performerId in performerIds {
            performerTotals[performerId, default: 0] += 1
            for tagId in tagIds {
                performerCounts[performerId, default: [:]][tagId, default: 0] += 1
            }
        }
        if let studioId {
            studioTotals[studioId, default: 0] += 1
            for tagId in tagIds {
                studioCounts[studioId, default: [:]][tagId, default: 0] += 1
            }
        }
    }
}

/// Everything counted from the library, persisted per server.
struct AITagStatsModel: Codable {
    var version: Int
    var builtAt: Date
    /// Every tagged scene and image the build read.
    var itemCount: Int
    var tags: [Tag]
    var scenes = AITagKindStats()
    var images = AITagKindStats()
    /// gallery id → tag id → number of that gallery's items carrying the tag (every item, no cap)
    var galleryCounts: [String: [String: Int]] = [:]
    var galleryTotals: [String: Int] = [:]
    /// tag id → its aliases, for finding a tag in a title
    var aliases: [String: [String]] = [:]
}

/// One scene of the device's index as the neighbour signal sees it.
struct AITagNeighbor {
    let id: String
    let tagIds: [String]
    let performerIds: [String]
    let studioId: String?
    let date: String?
}

/// Scoring and local updates of the statistics as pure functions. Android: `AITagStatsMath`
/// (`AITagSuggestions.kt`), where they are unit-tested and measured (`AITagEvaluationTest`);
/// keep both in step, number for number.
enum AITagStatsMath {
    /// 5: scenes and images are counted apart (`AITagKindStats`), a gallery counts with at most
    /// `galleryImageCap` images, and co-occurrence keeps the strongest associations instead of
    /// the most frequent partners. 6: tags that rule each other out and tag aliases.
    static let modelVersion = 6
    /// One "Ignore Tag" is the answer, not a vote — the tag is out until it is
    /// accepted somewhere.
    static let dismissStrikes = 1
    /// Co-occurrence is only kept for the strongest partners of a tag — the full matrix
    /// is mostly noise and would bloat the file for nothing.
    static let partnersPerTag = 40
    /// Images of one gallery that count as observations of their own. A gallery is usually one
    /// shoot whose images repeat the same tags; uncapped, one large gallery would decide what a
    /// performer, a studio or a pair of tags stands for.
    static let galleryImageCap = 25

    // Scoring. A tag starts at its base rate in the library; every signal moves it by how far
    // its own rate lies from that base rate, in log-odds. The numbers are first settings, to
    // be tuned with the leave-one-out measurement on Android.

    /// What the other kind's counts are worth: a scene is scored on scenes, images help a little.
    static let otherKindWeight = 0.25
    /// Half an imaginary item with and without the tag: no base rate is 0 or 1.
    static let priorSmoothing = 0.5
    /// Imaginary items at the base rate added to a scope: one of one item is not a certainty.
    static let performerStrength = 4.0
    static let galleryStrength = 2.0
    static let studioStrength = 6.0
    static let relatedStrength = 4.0
    /// Items a scope's count must lie from the count chance alone would give before its rate
    /// counts in full: two scenes with a tag where one was to be expected say little, and so do
    /// none where one was to be expected.
    static let surpriseScale = 1.5
    /// Within a group the strongest signal counts fully, each further one half of the one before.
    static let furtherSignal = 0.5
    /// Across groups: what a further group adds to the strongest one, each a quarter of the one before.
    static let furtherGroup = 0.25
    /// One group cannot rule a tag out or in on its own.
    static let minGroupShift = -2.0
    static let maxGroupShift = 5.0
    /// A tag's name or alias in the item's title, and a tag on one of the scene's markers.
    static let titleShift = 4.0
    static let markerShift = 3.0
    /// A tag the item carries rules this one out (`exclusions`).
    static let excludedShift = -3.0
    /// Two tags rule each other out when chance would bring them together this often …
    static let exclusionMinExpected = 10.0
    /// … and they meet at most this share of it.
    static let exclusionMaxShare = 0.05
    /// The scenes closest to the item that vote on its tags, and what they count against the base rate.
    static let neighbors = 12
    static let neighborStrength = 3.0
    /// A scene must be at least this close: one shared performer, or as much in studio, date and tags.
    static let neighborMinSimilarity = 2.0
    /// Below this a tag is not shown.
    static let minConfidence = 0.03
    /// From here a tag is shown even when nothing about the item raises it over its base rate.
    static let likely = 0.5
    /// Below `likely` a tag must be this much more likely here than in the library.
    static let minLift = 1.25

    /// Keeps the partners a tag is associated with, not the ones it merely meets often: seen
    /// together at least twice and more often than chance (lift over 1), ranked by
    /// `count · ln(lift)`, at most `limit` per tag. A tag on most of the library is every tag's
    /// most frequent partner and says nothing about it.
    static func trimPairs(
        _ pairs: [String: [String: Int]],
        tagTotals: [String: Int],
        itemCount: Int,
        limit: Int = partnersPerTag
    ) -> [String: [String: Int]] {
        guard itemCount > 0 else { return [:] }
        var out: [String: [String: Int]] = [:]
        for (tagId, partners) in pairs {
            guard let own = tagTotals[tagId], own > 0 else { continue }
            var kept: [(partner: String, count: Int, score: Double)] = []
            for (partner, count) in partners where count >= 2 {
                guard let other = tagTotals[partner], other > 0 else { continue }
                let together = count * itemCount
                let byChance = own * other
                guard together > byChance else { continue }
                kept.append((partner, count, Double(count) * log(Double(together) / Double(byChance))))
            }
            guard !kept.isEmpty else { continue }
            kept.sort { $0.score == $1.score ? $0.partner < $1.partner : $0.score > $1.score }
            out[tagId] = Dictionary(uniqueKeysWithValues: kept.prefix(limit).map { ($0.partner, $0.count) })
        }
        return out
    }

    /// Tags that rule each other out: both frequent enough that chance alone would put them on
    /// `exclusionMinExpected` items together, yet they meet on at most `exclusionMaxShare` of
    /// that ("Solo" and "Threesome", two hair colours). `pairs` is the untrimmed matrix.
    static func exclusions(
        _ pairs: [String: [String: Int]],
        tagTotals: [String: Int],
        itemCount: Int,
        limit: Int = partnersPerTag
    ) -> [String: [String]] {
        guard itemCount > 0 else { return [:] }
        let byFrequency = tagTotals.filter { $0.value > 0 }
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
        let needed = exclusionMinExpected * Double(itemCount)
        var out: [String: [String]] = [:]
        for (tagId, own) in byFrequency {
            let partners = pairs[tagId]
            var found: [String] = []
            for (other, total) in byFrequency {
                // Sorted by frequency: no later tag reaches the expected count either.
                if Double(own) * Double(total) < needed { break }
                if other == tagId { continue }
                let expected = Double(own) * Double(total) / Double(itemCount)
                if Double(partners?[other] ?? 0) <= expected * exclusionMaxShare { found.append(other) }
                if found.count >= limit { break }
            }
            if !found.isEmpty { out[tagId] = found }
        }
        return out
    }

    /// Lower-case words of a text: letters and digits, everything else separates.
    static func words(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init)
    }

    /// Every tag name and alias as its words joined by a space → tag id, for `titleMatches`.
    /// A single character is no name to look for, and a phrase two tags share belongs to neither.
    static func phraseIndex(tags: [Tag], aliases: [String: [String]]) -> [String: String] {
        var out: [String: String] = [:]
        var shared = Set<String>()
        for tag in tags {
            for name in [tag.name] + (aliases[tag.id] ?? []) {
                let phrase = words(name).joined(separator: " ")
                guard phrase.count >= 2 else { continue }
                if let owner = out[phrase] {
                    if owner != tag.id { shared.insert(phrase) }
                } else {
                    out[phrase] = tag.id
                }
            }
        }
        for phrase in shared { out[phrase] = nil }
        return out
    }

    /// The tags whose name or alias stands in `title` as whole words.
    static func titleMatches(_ title: String?, phrases: [String: String]) -> Set<String> {
        guard let title, !phrases.isEmpty else { return [] }
        let w = words(title)
        var out = Set<String>()
        for start in w.indices {
            var phrase = ""
            for end in start..<min(w.count, start + 5) {
                if end > start { phrase += " " }
                phrase += w[end]
                if let tagId = phrases[phrase] { out.insert(tagId) }
            }
        }
        return out
    }

    /// What the scenes closest to the item carry, as one scope: the `neighbors` nearest by shared
    /// performers, studio, date (one shoot) and rare tags in common, each counting by how close it
    /// is. Returns tag id → weighted count and the weighted number of neighbours, or nil without
    /// any scene close enough.
    static func neighborVotes(
        _ scenes: [AITagNeighbor],
        target: AITagTarget,
        tagTotals: [String: Int],
        itemCount: Int
    ) -> (counts: [String: Double], total: Double)? {
        guard target.kind == .scene, !scenes.isEmpty else { return nil }
        let performers = Set(target.performerIds)
        let tags = Set(target.tags.map(\.id))
        guard !performers.isEmpty || !tags.isEmpty || target.studioId != nil else { return nil }
        let logItems = log(Double(max(2, itemCount)))
        var rarityById: [String: Double] = [:]
        for tagId in tags {
            let carried = max(1, tagTotals[tagId] ?? 1)
            rarityById[tagId] = carried >= itemCount ? 0.15 : min(1.0, max(0.15, log(Double(itemCount) / Double(carried)) / logItems))
        }
        let date = target.date.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }

        var close: [(scene: AITagNeighbor, similarity: Double)] = []
        for scene in scenes {
            if scene.id == target.entityId || scene.tagIds.isEmpty { continue }
            let shared = scene.performerIds.reduce(0) { $0 + (performers.contains($1) ? 1 : 0) }
            let sameStudio = target.studioId != nil && scene.studioId == target.studioId
            var similarity = 2.0 * Double(min(shared, 2)) + (sameStudio ? 1.0 : 0.0)
            for tagId in scene.tagIds { similarity += 1.5 * (rarityById[tagId] ?? 0) }
            // Same day with a performer or the studio in common: most likely one shoot.
            if let date, scene.date == date, shared > 0 || sameStudio { similarity += 2.0 }
            if similarity >= neighborMinSimilarity { close.append((scene, similarity)) }
        }
        guard !close.isEmpty else { return nil }
        let nearest = close
            .sorted { $0.similarity == $1.similarity ? $0.scene.id < $1.scene.id : $0.similarity > $1.similarity }
            .prefix(neighbors)
        let top = nearest[nearest.startIndex].similarity
        var counts: [String: Double] = [:]
        var total = 0.0
        for (scene, similarity) in nearest {
            let weight = similarity / top
            total += weight
            for tagId in scene.tagIds { counts[tagId, default: 0] += weight }
        }
        return (counts, total)
    }

    private static func logit(_ p: Double) -> Double {
        let q = min(max(p, 1e-6), 1 - 1e-6)
        return log(q / (1 - q))
    }

    private static func sigmoid(_ x: Double) -> Double { 1 / (1 + exp(-x)) }

    /// One scope of the item (a performer, a gallery, the studio, a tag it carries).
    private struct Scope {
        let counts: [String: Double]
        let total: Double
    }

    /// Ranked suggestions for one item, excluding tags it already has and dismissed ones.
    ///
    /// Each tag starts at its base rate in the library (the item's own kind, the other kind
    /// counting `otherKindWeight`). Four groups of signals move it: the item's performers, its
    /// galleries, its studio and the tags it carries. A signal is the tag's rate in that scope,
    /// pulled toward the base rate while the scope is small, and it moves the tag by the distance
    /// between the two in log-odds, counted in full only when the scope's count is clearly off
    /// what chance would give (`surpriseScale`): a tag as frequent for this performer as
    /// everywhere says nothing, a rare tag the performer often has says a lot, and a tag a
    /// performer with many items never has is held back. Groups that agree are damped
    /// (`furtherGroup`). The result is a probability; shown is what is likely (`likely`) or
    /// clearly more likely here than usual (`minLift`), most likely first, at most
    /// `maxSuggestions`. The list can be shorter, or empty.
    static func suggest(
        model: AITagStatsModel,
        target: AITagTarget,
        dismissals: [String: Int],
        maxSuggestions: Int,
        tagsById: [String: Tag],
        /// Scenes of the device's index, for the neighbour signal (scene targets only).
        neighbors: [AITagNeighbor] = [],
        /// `phraseIndex` of the model; nil builds it here.
        phrases: [String: String]? = nil
    ) -> [AITagSuggestion] {
        let existing = Set(target.tags.map(\.id))
        let isImage = target.kind == .image
        let own = isImage ? model.images : model.scenes
        let other = isImage ? model.scenes : model.images
        let items = Double(own.itemCount) + otherKindWeight * Double(other.itemCount)

        func scope(_ ownCounts: [String: Int]?, _ ownTotal: Int?, _ otherCounts: [String: Int]?, _ otherTotal: Int?) -> Scope? {
            let total = Double(ownTotal ?? 0) + otherKindWeight * Double(otherTotal ?? 0)
            guard total > 0 else { return nil }
            var counts: [String: Double] = [:]
            for (tagId, count) in ownCounts ?? [:] { counts[tagId] = Double(count) }
            for (tagId, count) in otherCounts ?? [:] { counts[tagId, default: 0] += otherKindWeight * Double(count) }
            return Scope(counts: counts, total: total)
        }

        func unique(_ ids: [String]) -> [String] {
            var seen = Set<String>()
            return ids.filter { seen.insert($0).inserted }
        }

        let performers = unique(target.performerIds).compactMap { p in
            scope(own.performerCounts[p], own.performerTotals[p], other.performerCounts[p], other.performerTotals[p])
        }
        // The gallery — usually one shoot, counted with every item.
        let galleries = unique(target.galleryIds).compactMap { g in
            scope(model.galleryCounts[g], model.galleryTotals[g], nil, nil)
        }
        let studio = [target.studioId.flatMap { s in
            scope(own.studioCounts[s], own.studioTotals[s], other.studioCounts[s], other.studioTotals[s])
        }].compactMap { $0 }
        // Tags that go with the ones this item already has: the only signal about the item itself.
        let related = existing.compactMap { t in
            scope(own.pairCounts[t], own.tagTotals[t], other.pairCounts[t], other.tagTotals[t])
        }

        /// The group's shift in log-odds. A tag is right for the item when any scope of the group
        /// speaks for it (one of two performers), so the strongest counts fully and further
        /// supporting ones add less; scopes that speak against it only count when none supports
        /// it. `knownOnly`: a scope without the tag knows nothing about it (trimmed co-occurrence).
        func shift(_ scopes: [Scope], strength: Double, tagId: String, base: Double, baseLogit: Double, knownOnly: Bool = false) -> Double {
            let deltas = scopes.compactMap { s -> Double? in
                guard let count = s.counts[tagId] ?? (knownOnly ? nil : 0) else { return nil }
                // A count close to what chance alone would give says little, whatever the rate.
                let surprise = 1 - exp(-abs(count - s.total * base) / surpriseScale)
                return (logit((count + strength * base) / (s.total + strength)) - baseLogit) * surprise
            }.sorted(by: >)
            guard let best = deltas.first else { return 0 }
            if best <= 0 { return max(best, minGroupShift) }
            var sum = 0.0
            var factor = 1.0
            for delta in deltas {
                if delta <= 0 { break }
                sum += delta * factor
                factor *= furtherSignal
            }
            return min(sum, maxGroupShift)
        }

        // The groups often say the same thing twice (a performer's tags also go together), so
        // they do not simply add up: the strongest counts fully, each further one less.
        func damped(_ values: [Double]) -> Double {
            var sum = 0.0
            var factor = 1.0
            for value in values {
                sum += value * factor
                factor *= furtherGroup
            }
            return sum
        }

        // What the item says about itself.
        let inTitle = titleMatches(target.title, phrases: phrases ?? phraseIndex(tags: model.tags, aliases: model.aliases))
        let onMarkers: Set<String> = target.kind == .scene ? Set(target.markerTagIds) : []
        let similar = [neighborVotes(neighbors, target: target, tagTotals: own.tagTotals, itemCount: own.itemCount)
            .map { Scope(counts: $0.counts, total: $0.total) }].compactMap { $0 }
        var excluded = Set<String>()
        for t in existing { excluded.formUnion(own.excludes[t] ?? []) }

        var candidates = Set<String>()
        candidates.formUnion(inTitle)
        candidates.formUnion(onMarkers)
        for s in similar { candidates.formUnion(s.counts.keys) }
        for s in performers { candidates.formUnion(s.counts.keys) }
        for s in galleries { candidates.formUnion(s.counts.keys) }
        for s in studio { candidates.formUnion(s.counts.keys) }
        for s in related { candidates.formUnion(s.counts.keys) }

        var out: [AITagSuggestion] = []
        for tagId in candidates {
            guard !existing.contains(tagId) else { continue }
            guard (dismissals[tagId] ?? 0) < dismissStrikes else { continue }
            guard let tag = tagsById[tagId] else { continue }
            let carried = Double(own.tagTotals[tagId] ?? 0) + otherKindWeight * Double(other.tagTotals[tagId] ?? 0)
            let base = min(max((carried + priorSmoothing) / (items + 2 * priorSmoothing), 1e-6), 1 - 1e-6)
            let baseLogit = logit(base)

            var shifts: [(source: AITagSuggestion.Source, value: Double)] = []
            if !performers.isEmpty {
                shifts.append((.performer, shift(performers, strength: performerStrength, tagId: tagId, base: base, baseLogit: baseLogit)))
            }
            if !galleries.isEmpty {
                shifts.append((.gallery, shift(galleries, strength: galleryStrength, tagId: tagId, base: base, baseLogit: baseLogit)))
            }
            if !studio.isEmpty {
                shifts.append((.studio, shift(studio, strength: studioStrength, tagId: tagId, base: base, baseLogit: baseLogit)))
            }
            if !related.isEmpty {
                shifts.append((.related, shift(related, strength: relatedStrength, tagId: tagId, base: base, baseLogit: baseLogit, knownOnly: true)))
            }
            if !similar.isEmpty {
                shifts.append((.similar, shift(similar, strength: neighborStrength, tagId: tagId, base: base, baseLogit: baseLogit)))
            }
            if inTitle.contains(tagId) { shifts.append((.title, titleShift)) }
            if onMarkers.contains(tagId) { shifts.append((.marker, markerShift)) }
            let ruledOut = excluded.contains(tagId) ? excludedShift : 0.0

            let total = damped(shifts.map(\.value).filter { $0 > 0 }.sorted(by: >))
                + damped((shifts.map(\.value) + [ruledOut]).filter { $0 < 0 }.sorted(by: <))
            let confidence = sigmoid(baseLogit + total)
            guard confidence >= minConfidence else { continue }
            guard confidence >= likely || confidence >= base * minLift else { continue }
            // The group that speaks most for the tag names the source (first one on a tie).
            var source = shifts.first
            for entry in shifts.dropFirst() where entry.value > (source?.value ?? -.infinity) { source = entry }
            guard let source else { continue }
            out.append(AITagSuggestion(tag: tag, confidence: confidence, source: source.source))
        }
        return Array(out
            .sorted { $0.confidence == $1.confidence ? $0.tag.id < $1.tag.id : $0.confidence > $1.confidence }
            .prefix(max(1, maxSuggestions)))
    }

    /// Adds and removes tags in the counts of the scopes `ids`; `itemDelta` moves their totals.
    private static func bump(
        _ counts: inout [String: [String: Int]],
        _ totals: inout [String: Int],
        ids: [String],
        added: Set<String>,
        removed: Set<String>,
        itemDelta: Int
    ) {
        for id in ids {
            if itemDelta != 0 {
                totals[id] = max(0, (totals[id] ?? 0) + itemDelta)
            }
            var scope = counts[id] ?? [:]
            for tagId in added { scope[tagId, default: 0] += 1 }
            for tagId in removed { scope[tagId] = max(0, (scope[tagId] ?? 0) - 1) }
            counts[id] = scope.filter { $0.value > 0 }
        }
    }

    /// One item's tag change in the counts of its kind.
    private static func update(_ kind: inout AITagKindStats, target: AITagTarget, oldIds: Set<String>, newIds: Set<String>, itemDelta: Int) {
        let added = newIds.subtracting(oldIds)
        let removed = oldIds.subtracting(newIds)
        bump(&kind.performerCounts, &kind.performerTotals, ids: target.performerIds, added: added, removed: removed, itemDelta: itemDelta)
        if let studioId = target.studioId {
            bump(&kind.studioCounts, &kind.studioTotals, ids: [studioId], added: added, removed: removed, itemDelta: itemDelta)
        }
        for tagId in added { kind.tagTotals[tagId, default: 0] += 1 }
        for tagId in removed { kind.tagTotals[tagId] = max(0, (kind.tagTotals[tagId] ?? 0) - 1) }

        // Co-occurrence: a pair counts while the item carries both tags.
        let all = oldIds.union(newIds)
        for lhs in all {
            var partners = kind.pairCounts[lhs] ?? [:]
            var changed = false
            for rhs in all where rhs != lhs {
                let was = oldIds.contains(lhs) && oldIds.contains(rhs)
                let now = newIds.contains(lhs) && newIds.contains(rhs)
                guard was != now else { continue }
                let value = max(0, (partners[rhs] ?? 0) + (now ? 1 : -1))
                partners[rhs] = value == 0 ? nil : value
                changed = true
            }
            if changed { kind.pairCounts[lhs] = partners.isEmpty ? nil : partners }
        }
        kind.itemCount = max(0, kind.itemCount + itemDelta)
    }

    /// Folds one tag change into the model. Returns false when nothing changed.
    ///
    /// Whether an image is one of those counted in the image statistics is known to the build
    /// only (one beyond its gallery's cap is not); here the gallery's size is taken as the
    /// answer, which is close enough until the next build.
    static func applyLocalUpdate(_ model: inout AITagStatsModel, target: AITagTarget, newTags: [Tag]) -> Bool {
        let oldIds = Set(target.tags.map(\.id))
        let newIds = Set(newTags.map(\.id))
        let added = newIds.subtracting(oldIds)
        let removed = oldIds.subtracting(newIds)
        guard !added.isEmpty || !removed.isEmpty else { return false }

        // Markers are counted as part of no scope in the build (they are not items), so
        // they only affect the tag vocabulary.
        if target.kind != .marker {
            // The build only counts items that carry at least one tag.
            let itemDelta = (newIds.isEmpty ? 0 : 1) - (oldIds.isEmpty ? 0 : 1)
            let isImage = target.kind == .image
            let inKind = !isImage || target.galleryIds.first.map { (model.galleryTotals[$0] ?? 0) <= galleryImageCap } ?? true
            bump(&model.galleryCounts, &model.galleryTotals, ids: target.galleryIds, added: added, removed: removed, itemDelta: itemDelta)
            model.itemCount = max(0, model.itemCount + itemDelta)
            if inKind {
                if isImage {
                    update(&model.images, target: target, oldIds: oldIds, newIds: newIds, itemDelta: itemDelta)
                } else {
                    update(&model.scenes, target: target, oldIds: oldIds, newIds: newIds, itemDelta: itemDelta)
                }
            }
        }

        // A tag created from the picker is not in the captured vocabulary yet.
        var known = Set(model.tags.map(\.id))
        for tag in newTags where known.insert(tag.id).inserted {
            model.tags.append(tag)
        }
        return true
    }

    /// After a bulk apply every item of that scope carries the tag, so its count is its
    /// total. The library-wide totals can only be approximated until the next build.
    static func applyBulk(_ model: inout AITagStatsModel, tag: Tag, performerScope: Bool, imageCount: Int, sceneCount: Int, target: AITagTarget) {
        let tagId = tag.id
        if performerScope {
            for performerId in target.performerIds {
                if let total = model.scenes.performerTotals[performerId] {
                    model.scenes.performerCounts[performerId, default: [:]][tagId] = total
                }
                if let total = model.images.performerTotals[performerId] {
                    model.images.performerCounts[performerId, default: [:]][tagId] = total
                }
            }
        } else {
            for galleryId in target.galleryIds {
                guard let total = model.galleryTotals[galleryId] else { continue }
                model.galleryCounts[galleryId, default: [:]][tagId] = total
            }
        }
        func atLeast(_ kind: inout AITagKindStats, _ count: Int) {
            guard count > 0 else { return }
            let current = kind.tagTotals[tagId] ?? 0
            kind.tagTotals[tagId] = min(max(current, count), max(kind.itemCount, current))
        }
        atLeast(&model.scenes, sceneCount)
        atLeast(&model.images, imageCount)
        if !model.tags.contains(where: { $0.id == tagId }) {
            model.tags.append(tag)
        }
    }
}

extension Scene {
    /// The same scene after one more play at `stamp` (ISO 8601).
    func withPlay(count: Int, at stamp: String) -> Scene {
        Scene(
            id: id, title: title, details: details, director: director, date: date, duration: duration,
            studio: studio, performers: performers, files: files, tags: tags,
            galleries: galleries, groups: groups, organized: organized,
            resumeTime: resumeTime, playCount: count, oCounter: oCounter,
            rating100: rating100, createdAt: createdAt, updatedAt: updatedAt,
            paths: paths, sceneMarkers: sceneMarkers, interactive: interactive, stashIds: stashIds, captions: captions, customFields: customFields,
            playDuration: playDuration, lastPlayedAt: stamp, code: code
        )
    }
}

// MARK: - Manager

@MainActor
final class AITagSuggestionManager: ObservableObject {

    static let shared = AITagSuggestionManager()

    enum ModelState: Equatable {
        case idle
        case loading
        case building(processed: Int, total: Int)
        case ready(items: Int)
        case failed(String)
    }

    // MARK: Settings (kill-switch first — default OFF)

    /// Master kill switch. While false nothing here touches Reels or the fullscreen viewer.
    @Published var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Keys.enabled)
            statisticsConsumerChanged()
        }
    }

    /// How many suggestions the chip row shows at most.
    @Published var maxSuggestions: Int {
        didSet { UserDefaults.standard.set(maxSuggestions, forKey: Keys.maxSuggestions) }
    }

    // MARK: Published state

    @Published private(set) var state: ModelState = .idle
    @Published private(set) var lastBuiltAt: Date?
    @Published private(set) var itemCount: Int = 0

    /// Available and allowed to run right now.
    var isActive: Bool { isEnabled && StashyPlusManager.isUnlockedNow && ServerAccess.current.canEdit }

    /// Someone consumes the statistics: tag suggestions or Similar Scenes. Building is allowed
    /// (and happens automatically) as long as either switch is on.
    var needsStatistics: Bool {
        StashyPlusManager.isUnlockedNow && (isEnabled || SimilarScenesFinder.shared.isEnabled)
    }

    /// Statistics older than this are rebuilt on app start.
    static let staleAfter: TimeInterval = 12 * 60 * 60

    var hasModel: Bool {
        if case .ready = state { return true }
        return false
    }

    /// How strongly other tags co-occur with `tagIds` on this library's scenes, 0…1 per tag.
    /// Both readers (Similar Scenes, For You) rank scenes, so the scene counts are used.
    ///
    /// Lets Similar Scenes rank a candidate that merely shares a *related* tag above one that
    /// shares nothing. Empty while no statistics are built — the caller then falls back to plain
    /// overlap, so the feature works either way.
    func relatedTagWeights(for tagIds: [String]) -> [String: Double] {
        guard let model else { return [:] }
        var weights: [String: Double] = [:]
        for tagId in tagIds {
            guard let partners = model.scenes.pairCounts[tagId] else { continue }
            let total = Double(model.scenes.tagTotals[tagId] ?? 0)
            guard total > 0 else { continue }
            for (partner, count) in partners where !tagIds.contains(partner) {
                let share = min(1.0, Double(count) / total)
                weights[partner] = max(weights[partner] ?? 0, share)
            }
        }
        return weights
    }

    /// The co-occurrence counts behind `relatedTagWeights`, for scoring off the main actor.
    var relatedTagStatistics: (pairs: [String: [String: Int]], totals: [String: Int]) {
        (model?.scenes.pairCounts ?? [:], model?.scenes.tagTotals ?? [:])
    }

    var buildProgress: Double {
        if case .building(let processed, let total) = state, total > 0 {
            return min(1, Double(processed) / Double(total))
        }
        return 0
    }

    // MARK: Private state

    private var model: AITagStatsModel?
    private var tagsById: [String: Tag] = [:]
    /// Tag names and aliases for the title signal (`AITagStatsMath.phraseIndex`).
    private var phrases: [String: String] = [:]
    /// The scene index as the neighbour signal reads it, per index build.
    private var neighborCache: (builtAt: Date, scenes: [AITagNeighbor])?
    /// Every tag of the library as of the last build (names for For You's reasons).
    var knownTags: [Tag] { model?.tags ?? [] }
    private var buildTask: Task<Void, Never>?
    private var persistTask: Task<Void, Never>?
    private var didLoadFromDisk = false
    private var serverObserver: NSObjectProtocol?
    private var serverReadyObserver: NSObjectProtocol?
    private var foregroundObserver: NSObjectProtocol?

    /// Tags the user waved away. Ignoring one takes it out of the suggestions until it
    /// is accepted somewhere — the alternative is being wrong about the same tag on
    /// every single clip.
    @Published private(set) var dismissals: [String: Int] = [:]

    private enum Keys {
        static let enabled = "ai_tags_enabled"
        static let maxSuggestions = "ai_tags_max_suggestions"
        static let dismissed = "ai_tags_dismissed"
    }

    /// Fewer, larger pages: the build is dominated by round trips, not by the rows
    /// themselves — each item is only ids and tag names.
    private static let pageSize = 500

    private init() {
        let defaults = UserDefaults.standard
        isEnabled = defaults.bool(forKey: Keys.enabled)
        maxSuggestions = defaults.object(forKey: Keys.maxSuggestions) as? Int ?? 8
        dismissals = defaults.dictionary(forKey: Keys.dismissed) as? [String: Int] ?? [:]

        serverObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name("ServerConfigChanged"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleServerChange() }
        }
        // App start (and every server switch that finishes initialising): keep the
        // statistics fresh without a visit to Settings.
        serverReadyObserver = NotificationCenter.default.addObserver(
            forName: .stashServerInitializationFinished,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.ensureStatistics() }
        }
        // An app that stays in memory for days never sees another server start; the
        // 12-hour check has to run when it comes back to the foreground as well.
        #if !os(tvOS)
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.ensureStatistics() }
        }
        #endif
    }

    deinit {
        if let serverObserver {
            NotificationCenter.default.removeObserver(serverObserver)
        }
        if let serverReadyObserver {
            NotificationCenter.default.removeObserver(serverReadyObserver)
        }
        if let foregroundObserver {
            NotificationCenter.default.removeObserver(foregroundObserver)
        }
    }

    // MARK: - Lifecycle

    /// Each server keeps its own model on the device — tag IDs are server-specific, so
    /// switching servers loads that server's model instead of deleting anything.
    private func handleServerChange() {
        cancelWork()
        model = nil
        tagsById = [:]
        phrases = [:]
        neighborCache = nil
        suggestionCache = [:]
        didLoadFromDisk = false
        lastBuiltAt = nil
        itemCount = 0
        state = .idle
        Task { await loadIfNeeded() }
    }

    func cancelWork() {
        persistTask?.cancel()
        persistTask = nil
        buildTask?.cancel()
        buildTask = nil
        if case .building = state { state = restingState() }
    }

    private func restingState() -> ModelState {
        guard let model else { return .idle }
        return .ready(items: model.itemCount)
    }

    /// Reads the cached statistics. Gated on stashy+ only, not on `isActive`: Similar Scenes
    /// uses the same numbers for its ranking and has its own switch, so the file must be
    /// readable even when tag suggestions are off.
    func loadIfNeeded() async {
        guard !didLoadFromDisk, StashyPlusManager.isUnlockedNow else { return }
        guard let url = Self.modelURL() else { return }
        didLoadFromDisk = true
        state = .loading

        let loaded: AITagStatsModel? = await Task.detached(priority: .utility) {
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(AITagStatsModel.self, from: data)
        }.value

        guard let loaded, loaded.version == AITagStatsMath.modelVersion else {
            if loaded != nil { try? FileManager.default.removeItem(at: url) }
            state = .idle
            return
        }
        apply(loaded)
    }

    private func apply(_ loaded: AITagStatsModel) {
        model = loaded
        tagsById = Dictionary(loaded.tags.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        phrases = AITagStatsMath.phraseIndex(tags: loaded.tags, aliases: loaded.aliases)
        lastBuiltAt = loaded.builtAt
        itemCount = loaded.itemCount
        suggestionCache = [:]
        state = .ready(items: loaded.itemCount)
    }

    // MARK: - Building

    /// Called when either consumer switch flips: switching one on builds missing or stale
    /// statistics, switching the last one off deletes them from the device.
    func statisticsConsumerChanged() {
        if needsStatistics {
            Task { await ensureStatistics() }
        } else {
            deleteModel()
        }
    }

    /// Builds the statistics when a consumer is on and there is no model yet or the model is
    /// older than `staleAfter`. No-op while a build is running.
    func ensureStatistics() async {
        guard needsStatistics else { return }
        await loadIfNeeded()
        if case .building = state { return }
        if let builtAt = lastBuiltAt, hasModel, Date().timeIntervalSince(builtAt) < Self.staleAfter {
            return
        }
        rebuild()
    }

    func rebuild() {
        guard needsStatistics, buildTask == nil else { return }
        buildTask = Task { [weak self] in
            await self?.performBuild()
            await MainActor.run { self?.buildTask = nil }
        }
    }

    func deleteModel() {
        cancelWork()
        model = nil
        tagsById = [:]
        phrases = [:]
        neighborCache = nil
        suggestionCache = [:]
        lastBuiltAt = nil
        itemCount = 0
        state = .idle
        if let url = Self.modelURL() {
            try? FileManager.default.removeItem(at: url)
        }
        if let url = Self.sceneIndexURL() {
            try? FileManager.default.removeItem(at: url)
        }
        sceneIndexCache = nil
        sceneIndexLoadedFor = nil
    }

    private func performBuild() async {
        state = .building(processed: 0, total: 0)

        let tags: [Tag]
        do {
            tags = try await fetchAllTags()
        } catch {
            AppLog.error("AITags: tag list failed — \(error.localizedDescription)")
            state = .failed(tr("error_read_tag_list"))
            return
        }

        // Aliases let a tag be found in a title; without them the names alone are used.
        let aliases = (try? await fetchAliases()) ?? [:]

        var scenes = AITagKindStats()
        var images = AITagKindStats()
        /// Items that went into the statistics; an untagged scene is only indexed.
        var counted = 0
        var galleryCounts: [String: [String: Int]] = [:]
        var galleryTotals: [String: Int] = [:]
        /// Images of each gallery that went into `images` so far.
        var galleryImagesCounted: [String: Int] = [:]
        var processed = 0
        var expected = 0
        var indexEntries: [LocalSceneIndex.Entry] = []
        var performerNames: [String: String] = [:]
        var studioNames: [String: String] = [:]
        var tagNames: [String: String] = [:]

        func index(_ item: StatsItem, scene: Scene?) {
            for tag in item.tags ?? [] { tagNames[tag.id] = tag.name }
            for performer in item.performers ?? [] {
                if let name = performer.name { performerNames[performer.id] = name }
            }
            if let studio = item.studio, let name = studio.name { studioNames[studio.id] = name }
            indexEntries.append(LocalSceneIndex.Entry(
                id: item.id,
                title: item.title,
                t: (item.tags ?? []).map(\.id),
                p: (item.performers ?? []).map(\.id),
                s: item.studio?.id,
                pc: item.play_count ?? 0,
                oc: item.o_counter ?? 0,
                r: item.rating100,
                lp: item.last_played_at.flatMap(OCountHeatmapLoader.parseTimestamp),
                pd: item.play_duration,
                d: item.files?.first?.duration,
                scene: scene
            ))
        }

        func absorb(_ item: StatsItem, isImage: Bool) {
            let tagIds = (item.tags ?? []).map(\.id)
            guard !tagIds.isEmpty else { return }
            counted += 1
            let galleryIds = (item.galleries ?? item.gallery_refs ?? []).map(\.id)
            let performerIds = (item.performers ?? []).map(\.id)

            // The gallery's own counts take every item.
            for galleryId in galleryIds {
                galleryTotals[galleryId, default: 0] += 1
                for tagId in tagIds {
                    galleryCounts[galleryId, default: [:]][tagId, default: 0] += 1
                }
            }
            guard isImage else {
                scenes.absorb(tagIds: tagIds, performerIds: performerIds, studioId: item.studio?.id)
                return
            }
            // Only a gallery's first images count as observations about a performer, a studio
            // or tags that go together (`AITagStatsMath.galleryImageCap`).
            if let galleryId = galleryIds.first {
                let counted = galleryImagesCounted[galleryId] ?? 0
                guard counted < AITagStatsMath.galleryImageCap else { return }
                galleryImagesCounted[galleryId] = counted + 1
            }
            images.absorb(tagIds: tagIds, performerIds: performerIds, studioId: item.studio?.id)
        }

        // Scenes first: in most libraries they carry the richer vocabulary.
        for source in [StatsSource.scenes, StatsSource.images] {
            var page = 1
            while true {
                if Task.isCancelled { break }
                do {
                    let batch = try await fetchStatsPage(source: source, page: page)
                    if page == 1 { expected += batch.count }
                    guard !batch.items.isEmpty else { break }
                    batch.items.forEach { absorb($0, isImage: source == .images) }
                    if source == .scenes {
                        for (offset, item) in batch.items.enumerated() {
                            index(item, scene: offset < batch.scenes.count ? batch.scenes[offset] : nil)
                        }
                    }
                    processed += batch.items.count
                    state = .building(processed: processed, total: max(expected, processed))
                    if batch.items.count < Self.pageSize { break }
                    page += 1
                } catch {
                    AppLog.error("AITags: \(source.rawValue) page \(page) failed — \(error.localizedDescription)")
                    break
                }
            }
        }

        guard !Task.isCancelled else {
            state = restingState()
            return
        }
        guard processed > 0 else {
            state = .failed(tr("empty_tagged_scenes_or_images_found"))
            return
        }

        // Before the trim, from the full matrices: which tags rule each other out.
        scenes.excludes = AITagStatsMath.exclusions(scenes.pairCounts, tagTotals: scenes.tagTotals, itemCount: scenes.itemCount)
        images.excludes = AITagStatsMath.exclusions(images.pairCounts, tagTotals: images.tagTotals, itemCount: images.itemCount)
        // Trim the co-occurrence matrices: only the strongest associations survive.
        scenes.pairCounts = AITagStatsMath.trimPairs(scenes.pairCounts, tagTotals: scenes.tagTotals, itemCount: scenes.itemCount)
        images.pairCounts = AITagStatsMath.trimPairs(images.pairCounts, tagTotals: images.tagTotals, itemCount: images.itemCount)

        let built = AITagStatsModel(
            version: AITagStatsMath.modelVersion,
            builtAt: Date(),
            itemCount: counted,
            tags: tags,
            scenes: scenes,
            images: images,
            galleryCounts: galleryCounts,
            galleryTotals: galleryTotals,
            aliases: aliases
        )
        apply(built)
        persist(built)
        let sceneIndex = LocalSceneIndex(builtAt: built.builtAt, scenes: indexEntries,
                                         performerNames: performerNames, studioNames: studioNames,
                                         tagNames: tagNames)
        self.sceneIndexCache = sceneIndex
        self.sceneIndexLoadedFor = Self.sceneIndexURL()
        enqueueSceneIndexWrite(after: .zero)
        AppLog.debug("AITags: statistics model built from \(processed) items")
    }

    private func persist(_ built: AITagStatsModel) {
        guard let url = Self.modelURL() else { return }
        Task.detached(priority: .utility) {
            do {
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                let data = try JSONEncoder().encode(built)
                try data.write(to: url, options: .atomic)
            } catch {
                AppLog.error("AITags: could not persist model — \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Suggestions

    private var suggestionCache: [String: [AITagSuggestion]] = [:]

    /// Cached suggestions for a target. Tags it meanwhile carries are dropped — a tag
    /// is never suggested twice.
    func cachedSuggestions(for target: AITagTarget) -> [AITagSuggestion]? {
        guard let cached = suggestionCache[target.id] else { return nil }
        let existing = Set(target.tags.map(\.id))
        return cached.filter { !existing.contains($0.tag.id) }
    }

    /// Ranked suggestions for one item, excluding tags it already has. Pure lookups in
    /// the local model — no request while browsing.
    @discardableResult
    func suggestions(for target: AITagTarget, forceRefresh: Bool = false) async -> [AITagSuggestion] {
        guard isActive else { return [] }
        if !forceRefresh, let cached = cachedSuggestions(for: target) { return cached }
        await loadIfNeeded()
        guard let model else { return [] }

        let neighbors = target.kind == .scene ? await neighborScenes() : []
        let dismissals = dismissals
        let maxSuggestions = maxSuggestions
        let tagsById = tagsById
        let phrases = phrases
        // With the neighbour signal a scene is compared with the whole index: off the main thread.
        let suggestions = await Task.detached(priority: .userInitiated) {
            AITagStatsMath.suggest(
                model: model,
                target: target,
                dismissals: dismissals,
                maxSuggestions: maxSuggestions,
                tagsById: tagsById,
                neighbors: neighbors,
                phrases: phrases
            )
        }.value
        suggestionCache[target.id] = suggestions
        return suggestions
    }

    private func neighborScenes() async -> [AITagNeighbor] {
        guard let index = await sceneIndex() else { return [] }
        if let neighborCache, neighborCache.builtAt == index.builtAt { return neighborCache.scenes }
        let entries = index.scenes
        let scenes = await Task.detached(priority: .userInitiated) {
            entries.map { AITagNeighbor(id: $0.id, tagIds: $0.t, performerIds: $0.p, studioId: $0.s, date: $0.scene?.date) }
        }.value
        neighborCache = (index.builtAt, scenes)
        return scenes
    }

    /// The server's tag list as captured by the last statistics build. Reusing it saves
    /// the picker a 1000-tag round trip on every open.
    var vocabulary: [Tag] { model?.tags ?? [] }

    /// How often each tag appears on this item's performers (scenes and images), from the
    /// statistics model. Several performers: the strongest count wins. Empty when no model is built.
    func performerTagCounts(for target: AITagTarget) -> [String: Int] {
        guard let model else { return [:] }
        var counts: [String: Int] = [:]
        for performerId in target.performerIds {
            var own = model.scenes.performerCounts[performerId] ?? [:]
            for (tagId, count) in model.images.performerCounts[performerId] ?? [:] {
                own[tagId, default: 0] += count
            }
            for (tagId, count) in own {
                counts[tagId] = max(counts[tagId] ?? 0, count)
            }
        }
        return counts
    }

    // MARK: - Dismissing

    /// Records that the user rejected this tag. Accepting it anywhere clears the record,
    /// so a single misfire never buries a tag for good.
    func dismiss(_ suggestion: AITagSuggestion, on target: AITagTarget) {
        dismissals[suggestion.tag.id, default: 0] += 1
        UserDefaults.standard.set(dismissals, forKey: Keys.dismissed)
        if var cached = suggestionCache[target.id] {
            cached.removeAll { $0.tag.id == suggestion.tag.id }
            suggestionCache[target.id] = cached
        }
    }

    var dismissedTagCount: Int {
        dismissals.filter { $0.value >= AITagStatsMath.dismissStrikes }.count
    }

    /// Ids of every ignored tag (Settings › Recommendations › Ignored Tags).
    var ignoredTagIds: [String] {
        dismissals.filter { $0.value >= AITagStatsMath.dismissStrikes }.map(\.key)
    }

    /// Takes one tag off the ignore list; it can be suggested again at once.
    func undismiss(tagId: String) {
        guard dismissals[tagId] != nil else { return }
        dismissals[tagId] = nil
        if dismissals.isEmpty {
            UserDefaults.standard.removeObject(forKey: Keys.dismissed)
        } else {
            UserDefaults.standard.set(dismissals, forKey: Keys.dismissed)
        }
        suggestionCache = [:]
    }

    /// A tag's name from the last statistics build, nil for a tag it never saw.
    func knownTagName(_ tagId: String) -> String? {
        tagsById[tagId]?.name
    }

    func resetDismissals() {
        dismissals = [:]
        UserDefaults.standard.removeObject(forKey: Keys.dismissed)
        suggestionCache = [:]
    }

    // MARK: - Accepting

    func accept(_ suggestion: AITagSuggestion, on target: AITagTarget) async -> [Tag]? {
        await accept([suggestion], on: target)
    }

    /// Adds tags in one mutation — auto-accept would otherwise fire a request per tag.
    func accept(_ accepted: [AITagSuggestion], on target: AITagTarget) async -> [Tag]? {
        let existingIds = Set(target.tags.map(\.id))
        let additions = accepted.map(\.tag).filter { !existingIds.contains($0.id) }
        guard !additions.isEmpty else { return target.tags }
        let newTags = target.tags + additions

        guard await write(tags: newTags, to: target) else { return nil }

        let acceptedIds = Set(additions.map(\.id))
        for tagId in acceptedIds where dismissals[tagId] != nil {
            dismissals[tagId] = nil
        }
        UserDefaults.standard.set(dismissals, forKey: Keys.dismissed)

        if var cached = suggestionCache[target.id] {
            cached.removeAll { acceptedIds.contains($0.tag.id) }
            suggestionCache[target.id] = cached
        }
        return newTags
    }

    /// Writes a tag list to whichever entity the target stands for, folds the change
    /// into the local statistics and broadcasts it so open lists patch themselves
    /// without a refetch.
    @discardableResult
    func write(tags: [Tag], to target: AITagTarget) async -> Bool {
        var input: [String: Any] = ["id": target.entityId]
        let mutation: String
        let notification: String
        let idKey: String

        switch target.kind {
        case .image:
            mutation = GraphQLQueries.imageUpdateTagsMutation
            notification = "ImageTagsUpdated"
            idKey = "imageId"
            input["tag_ids"] = tags.map(\.id)
        case .scene:
            mutation = GraphQLQueries.sceneUpdateTagsMutation
            notification = "SceneTagsUpdated"
            idKey = "sceneId"
            input["tag_ids"] = tags.map(\.id)
        case .marker:
            mutation = GraphQLQueries.sceneMarkerUpdateTagsMutation
            notification = "MarkerTagsUpdated"
            idKey = "markerId"
            // The primary tag lives in its own field; repeating it in tag_ids would
            // duplicate it on the marker.
            input["tag_ids"] = tags.map(\.id).filter { $0 != target.primaryTagId }
        }

        do {
            _ = try await GraphQLClient.shared.performMutation(
                mutation: mutation,
                variables: ["input": input]
            )
        } catch {
            AppLog.error("AITags: tag update failed — \(error.localizedDescription)")
            return false
        }

        // Tagging is how the library grows; the statistics have to grow with it or a
        // performer you just tagged 25 more images for stays at their old numbers until
        // the next full rebuild.
        applyLocalUpdate(target: target, newTags: tags)

        NotificationCenter.default.post(
            name: NSNotification.Name(notification),
            object: nil,
            userInfo: [idKey: target.entityId, "tags": tags]
        )
        return true
    }

    /// Folds one tag change into the in-memory model and schedules a save.
    private func applyLocalUpdate(target: AITagTarget, newTags: [Tag]) {
        guard var model, AITagStatsMath.applyLocalUpdate(&model, target: target, newTags: newTags) else { return }
        var grew = false
        for tag in model.tags where tagsById[tag.id] == nil {
            tagsById[tag.id] = tag
            grew = true
        }
        if grew { phrases = AITagStatsMath.phraseIndex(tags: model.tags, aliases: model.aliases) }
        self.model = model
        itemCount = model.itemCount
        // Every other item's cached suggestions were scored against the old numbers.
        // Recomputing is a handful of dictionary lookups now, so drop the lot rather
        // than serve stale scores for the rest of the session.
        suggestionCache = [:]
        schedulePersist()
    }

    /// Writing the whole model on every accepted tag would burn battery for nothing;
    /// a short idle window collapses a tagging spree into one save.
    private func schedulePersist() {
        persistTask?.cancel()
        persistTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled, let self, let model = self.model else { return }
            self.persist(model)
        }
    }

    // MARK: - Bulk actions

    /// What a bulk tag action covers.
    enum BulkScope: Equatable {
        case gallery
        case performer
    }

    struct BulkPlan: Equatable, Identifiable {
        var id: String { "\(scope)-\(tag.id)" }
        let scope: BulkScope
        let tag: Tag
        let imageIds: [String]
        let sceneIds: [String]
        var total: Int { imageIds.count + sceneIds.count }
    }

    /// Collects everything a bulk action would touch, so the user can be asked with a
    /// real number instead of a blind "apply to all".
    func planBulkApply(_ tag: Tag, scope: BulkScope, target: AITagTarget) async -> BulkPlan? {
        let ids: [String]
        switch scope {
        case .gallery: ids = target.galleryIds
        case .performer: ids = target.performerIds
        }
        guard !ids.isEmpty else { return nil }

        let key = scope == .gallery ? "galleries" : "performers"
        let filter: [String: Any] = ["per_page": -1, "sort": "id", "direction": "ASC"]
        let itemFilter: [String: Any] = [key: ["value": ids, "modifier": "INCLUDES"]]

        async let images = fetchIds(
            query: GraphQLQueries.idsImagesQuery,
            variables: ["filter": filter, "image_filter": itemFilter],
            source: .images
        )
        // A gallery holds images; scenes only ever match the performer scope.
        async let scenes: [String] = scope == .performer
            ? fetchIds(
                query: GraphQLQueries.idsScenesQuery,
                variables: ["filter": filter, "scene_filter": itemFilter],
                source: .scenes
              )
            : []

        let plan = BulkPlan(scope: scope, tag: tag, imageIds: await images, sceneIds: await scenes)
        return plan.total > 0 ? plan : nil
    }

    /// Adds the tag to everything the plan covers. Stash's bulk mutations take an ADD
    /// mode, so existing tags on those items are kept.
    @discardableResult
    func applyBulk(_ plan: BulkPlan, target: AITagTarget) async -> Bool {
        var ok = true
        if !plan.imageIds.isEmpty {
            ok = await bulkAdd(
                tagId: plan.tag.id,
                ids: plan.imageIds,
                mutation: GraphQLQueries.bulkImageAddTagsMutation
            ) && ok
        }
        if !plan.sceneIds.isEmpty {
            ok = await bulkAdd(
                tagId: plan.tag.id,
                ids: plan.sceneIds,
                mutation: GraphQLQueries.bulkSceneAddTagsMutation
            ) && ok
        }
        guard ok else { return false }

        applyBulkToModel(plan, target: target)
        // The ids are the only thing that lets open lists patch themselves — without
        // them a feed would keep showing the old tags until it is refetched.
        NotificationCenter.default.post(
            name: NSNotification.Name("BulkTagsApplied"),
            object: nil,
            userInfo: [
                "tag": plan.tag,
                "imageIds": plan.imageIds,
                "sceneIds": plan.sceneIds
            ]
        )
        return true
    }

    private func bulkAdd(tagId: String, ids: [String], mutation: String) async -> Bool {
        // Chunked so a large gallery does not go out as one enormous request.
        for chunk in stride(from: 0, to: ids.count, by: 200).map({ Array(ids[$0..<min($0 + 200, ids.count)]) }) {
            let input: [String: Any] = [
                "ids": chunk,
                "tag_ids": ["ids": [tagId], "mode": "ADD"]
            ]
            do {
                _ = try await GraphQLClient.shared.performMutation(mutation: mutation, variables: ["input": input])
            } catch {
                AppLog.error("AITags: bulk tag update failed — \(error.localizedDescription)")
                return false
            }
        }
        return true
    }

    /// After a bulk apply every item of that scope carries the tag (`AITagStatsMath.applyBulk`).
    private func applyBulkToModel(_ plan: BulkPlan, target: AITagTarget) {
        guard var model else { return }
        AITagStatsMath.applyBulk(&model, tag: plan.tag, performerScope: plan.scope == .performer,
                                 imageCount: plan.imageIds.count, sceneCount: plan.sceneIds.count, target: target)
        tagsById[plan.tag.id] = tagsById[plan.tag.id] ?? plan.tag
        self.model = model
        suggestionCache = [:]
        schedulePersist()
    }

    private func fetchIds(query: String, variables: [String: Any], source: StatsSource) async -> [String] {
        do {
            switch source {
            case .images:
                let response: PerformerImagesResponse = try await GraphQLClient.shared.execute(
                    query: query, variables: variables
                )
                return (response.data?.findImages.images ?? []).map(\.id)
            case .scenes:
                let response: PerformerScenesResponse = try await GraphQLClient.shared.execute(
                    query: query, variables: variables
                )
                return (response.data?.findScenes.scenes ?? []).map(\.id)
            }
        } catch {
            AppLog.error("AITags: bulk id lookup failed — \(error.localizedDescription)")
            return []
        }
    }

    private struct IdOnly: Decodable { let id: String }

    private struct PerformerImagesResponse: Decodable {
        struct DataBlock: Decodable {
            struct FindImages: Decodable { let count: Int; let images: [IdOnly] }
            let findImages: FindImages
        }
        let data: DataBlock?
    }

    private struct PerformerScenesResponse: Decodable {
        struct DataBlock: Decodable {
            struct FindScenes: Decodable { let count: Int; let scenes: [IdOnly] }
            let findScenes: FindScenes
        }
        let data: DataBlock?
    }

    // MARK: - GraphQL

    private enum StatsSource: String {
        case scenes
        case images
    }

    private struct StatsItem: Decodable {
        struct Reference: Decodable {
            let id: String
            let name: String?
        }
        struct File: Decodable { let duration: Double? }
        let id: String
        let title: String?
        let tags: [Tag]?
        let performers: [Reference]?
        let studio: Reference?
        let galleries: [Reference]?
        /// Scenes send their galleries under this alias, so `Scene` does not try to read them.
        let gallery_refs: [Reference]?
        // Scenes only: For You's local index.
        let play_count: Int?
        let o_counter: Int?
        let rating100: Int?
        let last_played_at: String?
        let play_duration: Double?
        let files: [File]?
    }

    private struct StatsBatch {
        let items: [StatsItem]
        let count: Int
        /// Scenes only: the same rows decoded as `Scene`, for the local index (aligned with `items`).
        var scenes: [Scene?] = []
    }

    /// One scene row read twice: as counts for the statistics and as the card for the index.
    private struct StatsSceneRow: Decodable {
        let item: StatsItem
        let scene: Scene?
        init(from decoder: Decoder) throws {
            item = try StatsItem(from: decoder)
            scene = try? Scene(from: decoder)
        }
    }

    private struct StatsScenesResponse: Decodable {
        struct DataBlock: Decodable {
            struct FindScenes: Decodable {
                let count: Int
                let scenes: [StatsSceneRow]
            }
            let findScenes: FindScenes
        }
        let data: DataBlock?
    }

    private struct StatsImagesResponse: Decodable {
        struct DataBlock: Decodable {
            struct FindImages: Decodable {
                let count: Int
                let images: [StatsItem]
            }
            let findImages: FindImages
        }
        let data: DataBlock?
    }

    private struct TagsResponse: Decodable {
        struct DataBlock: Decodable {
            struct FindTags: Decodable { let tags: [Tag] }
            let findTags: FindTags
        }
        let data: DataBlock?
    }

    private func fetchAllTags() async throws -> [Tag] {
        // The counts feed the tag picker, which shows this list instead of asking again.
        let query = GraphQLQueries.findTagsQuery(
            fields: "id name scene_count image_count gallery_count scene_marker_count performer_count"
        )
        let variables: [String: Any] = [
            "filter": ["per_page": -1, "sort": "name", "direction": "ASC"]
        ]
        let response: TagsResponse = try await GraphQLClient.shared.execute(query: query, variables: variables)
        return response.data?.findTags.tags ?? []
    }

    private struct AliasesResponse: Decodable {
        struct DataBlock: Decodable {
            struct Row: Decodable { let id: String; let aliases: [String]? }
            struct FindTags: Decodable { let tags: [Row] }
            let findTags: FindTags
        }
        let data: DataBlock?
    }

    private func fetchAliases() async throws -> [String: [String]] {
        let response: AliasesResponse = try await GraphQLClient.shared.execute(
            query: "query TagAliases($filter: FindFilterType) { findTags(filter: $filter) { tags { id aliases } } }",
            variables: ["filter": ["per_page": -1]]
        )
        var out: [String: [String]] = [:]
        for row in response.data?.findTags.tags ?? [] {
            if let names = row.aliases, !names.isEmpty { out[row.id] = names }
        }
        return out
    }

    /// One page of the census. Scenes come all, tagged or not: the scene index (For You, Similar
    /// Scenes, Forgotten Favorites) covers the whole library, and the statistics skip an untagged
    /// one by themselves. Images are only read when tagged.
    private func fetchStatsPage(source: StatsSource, page: Int) async throws -> StatsBatch {
        let filter: [String: Any] = [
            "page": page,
            "per_page": Self.pageSize,
            "sort": "id",
            "direction": "ASC"
        ]
        let scope: [String: Any] = ["tag_count": ["value": 0, "modifier": "GREATER_THAN"]]

        switch source {
        case .scenes:
            let response: StatsScenesResponse = try await GraphQLClient.shared.execute(
                query: GraphQLQueries.statsScenesQuery,
                variables: ["filter": filter]
            )
            let rows = response.data?.findScenes.scenes ?? []
            return StatsBatch(
                items: rows.map(\.item),
                count: response.data?.findScenes.count ?? 0,
                scenes: rows.map(\.scene)
            )
        case .images:
            let response: StatsImagesResponse = try await GraphQLClient.shared.execute(
                query: GraphQLQueries.statsImagesQuery,
                variables: ["filter": filter, "image_filter": scope]
            )
            return StatsBatch(
                items: response.data?.findImages.images ?? [],
                count: response.data?.findImages.count ?? 0
            )
        }
    }

    // MARK: - Local scene index (For You)

    private var sceneIndexCache: LocalSceneIndex?
    private var sceneIndexLoadedFor: URL?

    /// The per-scene index written by the last statistics build, or nil before the first one.
    func sceneIndex() async -> LocalSceneIndex? {
        guard let url = Self.sceneIndexURL() else { return nil }
        if let sceneIndexCache, sceneIndexLoadedFor == url { return sceneIndexCache }
        let loaded: LocalSceneIndex? = await Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(LocalSceneIndex.self, from: data)
        }.value
        sceneIndexCache = loaded
        sceneIndexLoadedFor = url
        return loaded
    }

    /// The scene index, waiting for a statistics build that is running (or starting one when
    /// none exists yet) — right after an update the first build takes a minute or two.
    func waitForSceneIndex(timeout: TimeInterval = 300) async -> LocalSceneIndex? {
        if let index = await sceneIndex(), !index.scenes.isEmpty { return index }
        await ensureStatistics()
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, !Task.isCancelled {
            guard case .building = state else { break }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return await sceneIndex()
    }

    /// A play from this app goes into the index at once, so For You does not suggest the scene
    /// again before the next statistics build.
    func noteLocalPlay(sceneId: String) {
        guard var index = sceneIndexCache,
              let position = index.scenes.firstIndex(where: { $0.id == sceneId }) else { return }
        index.scenes[position] = index.scenes[position].playedNow(at: Date())
        sceneIndexCache = index
        enqueueSceneIndexWrite(after: .seconds(2))
    }

    /// Index writes run one after another; a new request replaces a pending one (latest state
    /// wins) and a play's debounced write is dropped when a statistics build replaced the index
    /// meanwhile (the build queues its own write).
    private var sceneIndexWriteTask: Task<Void, Never>?

    private func enqueueSceneIndexWrite(after delay: Duration) {
        guard let index = sceneIndexCache, let url = Self.sceneIndexURL() else { return }
        let notedBuild = index.builtAt
        let previous = sceneIndexWriteTask
        previous?.cancel()
        sceneIndexWriteTask = Task { [weak self] in
            await previous?.value
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self,
                  let latest = self.sceneIndexCache,
                  self.sceneIndexLoadedFor == url,
                  latest.builtAt == notedBuild else { return }
            await Self.persistSceneIndex(latest, to: url)
        }
    }

    private static func sceneIndexURL() -> URL? {
        modelURL().map { $0.deletingPathExtension().appendingPathExtension("scenes.json") }
    }

    private static func persistSceneIndex(_ index: LocalSceneIndex, to url: URL) async {
        await Task.detached(priority: .utility) {
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(index).write(to: url, options: .atomic)
            } catch {
                AppLog.error("AITags: could not save the scene index — \(error.localizedDescription)")
            }
        }.value
    }

    // MARK: - Storage

    /// Keyed by host and port rather than the config's UUID: re-adding or re-editing a
    /// server keeps its model instead of silently starting from zero.
    private static func modelURL() -> URL? {
        guard let config = ServerConfigManager.shared.activeConfig else { return nil }
        let host = config.serverAddress.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return nil }
        let port = config.port ?? config.serverProtocol.defaultPort
        let key = "\(host):\(port)"
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: "_")

        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return base
            .appendingPathComponent("AITagStats", isDirectory: true)
            .appendingPathComponent("\(key).json")
    }
}

#endif
