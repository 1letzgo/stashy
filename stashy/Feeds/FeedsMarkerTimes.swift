//
//  FeedsMarkerTimes.swift
//  stashy
//

import Foundation

/// Marker times of the scenes Feeds › Scenes loaded (`findScenesFeed`), for the dots on the
/// Feeds time bar. Kept by scene id rather than on `Scene`: its copy-constructors drop
/// feed-only fields, so a rating or O count would lose them.
nonisolated enum FeedsMarkerTimes {
    static let lock = NSLock()
    nonisolated(unsafe) static var times: [String: [Double]] = [:]

    static func set(_ seconds: [Double], for sceneID: String) {
        lock.lock(); defer { lock.unlock() }
        times[sceneID] = seconds.sorted()
    }

    /// A marker just created in Feeds.
    static func add(_ seconds: Double, for sceneID: String) {
        lock.lock(); defer { lock.unlock() }
        // The sheet reports completion twice (created, then its still is ready).
        let known = times[sceneID] ?? []
        guard !known.contains(where: { abs($0 - seconds) < 0.001 }) else { return }
        times[sceneID] = (known + [seconds]).sorted()
    }

    /// A marker just deleted.
    static func remove(_ seconds: Double, for sceneID: String) {
        lock.lock(); defer { lock.unlock() }
        guard let known = times[sceneID], let index = known.firstIndex(where: { abs($0 - seconds) < 0.001 }) else { return }
        var updated = known
        updated.remove(at: index)
        times[sceneID] = updated
    }

    static func seconds(for sceneID: String) -> [Double] {
        lock.lock(); defer { lock.unlock() }
        return times[sceneID] ?? []
    }
}
