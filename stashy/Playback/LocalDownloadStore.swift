//
//  LocalDownloadStore.swift
//  stashy
//
//  One place that answers "is this scene downloaded, and where is the file".
//  Every playback surface used to carry its own copy of the same path
//  construction; they all call in here now.
//

import Foundation

/// Lookup for finished scene downloads in `Documents/Downloads/<serverID>/<sceneID>/`.
///
/// Downloads keep the original container, so the file is `video.<ext>`. The download
/// metadata is the authoritative answer; the directory scan is the fallback for entries
/// written before the metadata existed (`video.mp4`) or repaired by hand.
///
/// Apple TV has no downloads (`DownloadManager` is iOS / macOS only): there every scene
/// counts as not downloaded and playback always streams.
enum LocalDownloadStore {

    /// Download tree of the active server (`Documents/Downloads/<serverID>/`): ids repeat across
    /// servers, so each server has its own. Nil off the main thread before `DownloadManager` exists.
    static var downloadsDirectory: URL? {
        #if os(tvOS)
        return nil
        #else
        if let root = DownloadManager.downloadedSceneIDs.root { return root }
        guard Thread.isMainThread else { return nil }
        MainActor.assumeIsolated { _ = DownloadManager.shared }
        return DownloadManager.downloadedSceneIDs.root
        #endif
    }

    /// File URL of a finished download, or nil when the scene is not downloaded.
    static func videoURL(sceneID: String) -> URL? {
        guard !sceneID.isEmpty, let root = downloadsDirectory else { return nil }

        if let fromMetadata = metadataVideoURL(sceneID: sceneID, root: root) { return fromMetadata }

        // Fallback glob: any `video.*` in the scene folder (legacy `video.mp4` included).
        let folder = root.appendingPathComponent(sceneID, isDirectory: true)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return nil }

        return entries.first { $0.deletingPathExtension().lastPathComponent == "video" }
    }

    /// True when a finished download exists for this scene.
    static func exists(sceneID: String) -> Bool {
        videoURL(sceneID: sceneID) != nil
    }

    // MARK: - Metadata

    /// The path the download manager recorded, when the file is actually there.
    /// `DownloadManager` is main-actor isolated and this is called from nonisolated
    /// computed properties, so off the main thread the directory scan takes over.
    private static func metadataVideoURL(sceneID: String, root: URL) -> URL? {
        #if os(tvOS)
        return nil
        #else
        guard Thread.isMainThread else { return nil }
        return MainActor.assumeIsolated {
            guard let entry = DownloadManager.shared.downloads.first(where: { $0.id == sceneID }),
                  !entry.localVideoPath.isEmpty else { return nil }
            let candidate = root.appendingPathComponent(entry.localVideoPath)
            return FileManager.default.fileExists(atPath: candidate.path) ? candidate : nil
        }
        #endif
    }
}
