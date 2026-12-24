//
//  DownloadManager.swift
//  stashy
//

import SwiftUI
import Combine
import AVFoundation
import ImageIO
import UniformTypeIdentifiers
import Synchronization

#if !os(tvOS)
@MainActor
class DownloadManager: NSObject, ObservableObject {
    static let shared = DownloadManager()

    /// Thread-safe mirror of the downloaded scene ids, readable off the main
    /// actor (model computed properties such as `Scene.thumbnailURL`).
    nonisolated static let downloadedSceneIDs = DownloadedSceneIDIndex()

    @Published var downloads: [DownloadedScene] = [] {
        didSet { Self.downloadedSceneIDs.replace(with: downloads.map(\.id)) }
    }
    @Published var galleryDownloads: [DownloadedGallery] = []
    @Published var activeDownloads: [String: ActiveDownload] = [:] // id: info
    
    /// `Documents/Downloads/`. Each server keeps its own tree below it, because Stash ids are
    /// small numbers every server reuses: scene 42 of one server is not scene 42 of another.
    private let downloadsRoot: URL
    /// `Documents/Downloads/<serverID>/` of the active server: folders and both metadata files.
    var downloadsFolder: URL
    private var storeServerKey: String
    private static let perServerMarker = ".per-server"
    private let metadataFile = "downloads_metadata.json"
    private let galleryMetadataFile = "gallery_downloads_metadata.json"
    
    nonisolated let taskMap = DownloadTaskMap()
    /// Last UI progress delivery per download id; keeps the MainActor free of per-chunk Tasks.
    nonisolated let progressThrottle = Mutex<[String: CFAbsoluteTime]>([:])
    var progressHandlers: [String: (Double, Int64, Int64) -> Void] = [:]
    var completionHandlers: [String: (Bool) -> Void] = [:]
    
    lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: "com.stashy.backgroundDownload")
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false // Download immediately
        config.timeoutIntervalForResource = 6 * 60 * 60
        return URLSession(configuration: config, delegate: self, delegateQueue: nil) // Delegate queue nil for background
    }()

    override private init() {
        let fileManager = FileManager.default
        let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first ?? fileManager.temporaryDirectory
        downloadsRoot = documents.appendingPathComponent("Downloads", isDirectory: true)
        let key = Self.activeServerKey()
        storeServerKey = key
        downloadsFolder = downloadsRoot.appendingPathComponent(key, isDirectory: true)

        super.init()
        openStore()
        NotificationCenter.default.addObserver(
            forName: NSNotification.Name("ServerConfigChanged"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.switchStoreIfNeeded() }
        }
        // A downloaded scene shows its offline cover everywhere (`Scene.thumbnailURL`), so a
        // cover change has to renew that copy too.
        NotificationCenter.default.addObserver(
            forName: NSNotification.Name("SceneCoverUpdated"), object: nil, queue: .main
        ) { [weak self] notification in
            guard notification.userInfo?[Self.offlineCoverRefreshedKey] == nil,
                  let sceneId = notification.userInfo?["sceneId"] as? String else { return }
            let updatedAt = notification.userInfo?["updatedAt"] as? String
            MainActor.assumeIsolated { self?.refreshOfflineCover(sceneId: sceneId, updatedAt: updatedAt) }
        }
    }

    /// Marks the second `SceneCoverUpdated`, sent once the offline copy is renewed, so image
    /// loaders showing that file reload it and this manager does not fetch again.
    static let offlineCoverRefreshedKey = "offlineCoverRefreshed"

    /// Fetches the scene's new cover and replaces `<sceneID>/thumbnail.jpg`. A failed request
    /// keeps the old file.
    private func refreshOfflineCover(sceneId: String, updatedAt: String?) {
        guard Self.downloadedSceneIDs.contains(sceneId),
              let config = ServerConfigManager.shared.loadConfig() else { return }
        var address = "\(config.baseURL)/scene/\(sceneId)/screenshot?width=640"
        if let updatedAt {
            address += "&t=\(updatedAt.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? updatedAt)"
        }
        guard let url = URL(string: address) else { return }
        let target = downloadsFolder.appendingPathComponent("\(sceneId)/thumbnail.jpg")
        let request = stashRequest(to: url, config: config)
        Task {
            guard let (data, response) = try? await StashNetworking.session.data(for: request),
                  (response as? HTTPURLResponse).map({ (200...299).contains($0.statusCode) }) ?? false,
                  !data.isEmpty,
                  (try? data.write(to: target, options: .atomic)) != nil else { return }
            await MainActor.run {
                ImageCache.shared.removeObject(forKey: target as NSURL)
                var info: [String: Any] = ["sceneId": sceneId, Self.offlineCoverRefreshedKey: true]
                if let updatedAt { info["updatedAt"] = updatedAt }
                NotificationCenter.default.post(name: NSNotification.Name("SceneCoverUpdated"), object: nil, userInfo: info)
            }
        }
    }

    private static func activeServerKey() -> String {
        ServerConfigManager.shared.loadConfig()?.id.uuidString ?? "no-server"
    }

    /// Downloads made before the per-server layout lie directly in `Downloads/`. They go to the
    /// server that is active on the first launch with a server; the marker file ends that.
    private func migrateLegacyStoreIfNeeded() {
        let fileManager = FileManager.default
        let marker = downloadsRoot.appendingPathComponent(Self.perServerMarker)
        guard storeServerKey != "no-server", !fileManager.fileExists(atPath: marker.path) else { return }
        let legacy = (try? fileManager.contentsOfDirectory(at: downloadsRoot, includingPropertiesForKeys: nil)) ?? []
        for item in legacy where item.lastPathComponent != storeServerKey && item.lastPathComponent != "no-server" {
            let target = downloadsFolder.appendingPathComponent(item.lastPathComponent)
            if fileManager.fileExists(atPath: target.path) { continue }
            try? fileManager.moveItem(at: item, to: target)
        }
        fileManager.createFile(atPath: marker.path, contents: nil)
    }

    private func openStore() {
        try? FileManager.default.createDirectory(at: downloadsFolder, withIntermediateDirectories: true)
        migrateLegacyStoreIfNeeded()
        Self.downloadedSceneIDs.setRoot(downloadsFolder)
        downloads = []
        galleryDownloads = []
        loadMetadata()
    }

    /// Another server became active: its own downloads replace the list. Transfers still running
    /// belong to the server left behind and are cancelled.
    private func switchStoreIfNeeded() {
        let key = Self.activeServerKey()
        guard key != storeServerKey else { return }
        for id in Array(activeDownloads.keys) { cancelActiveDownload(id: id) }
        storeServerKey = key
        downloadsFolder = downloadsRoot.appendingPathComponent(key, isDirectory: true)
        openStore()
    }

    private func loadMetadata() {
        let galleryFile = downloadsFolder.appendingPathComponent(galleryMetadataFile)
        if let data = try? Data(contentsOf: galleryFile),
           let decoded = try? JSONDecoder().decode([DownloadedGallery].self, from: data) {
            self.galleryDownloads = decoded
        }
        let file = downloadsFolder.appendingPathComponent(metadataFile)
        guard let data = try? Data(contentsOf: file) else { return }
        if let decoded = try? JSONDecoder().decode([DownloadedScene].self, from: data) {
            self.downloads = decoded
            cleanupIncompleteDownloads()
        }
    }

    func saveGalleryMetadata() {
        let file = downloadsFolder.appendingPathComponent(galleryMetadataFile)
        if let data = try? JSONEncoder().encode(galleryDownloads) {
            try? data.write(to: file)
        }
    }
    
    private func cleanupIncompleteDownloads() {
        let fileManager = FileManager.default
        guard let contents = try? fileManager.contentsOfDirectory(at: downloadsFolder, includingPropertiesForKeys: nil) else { return }
        
        var completedIds = Set(downloads.map { $0.id })
        completedIds.formUnion(galleryDownloads.map { Self.galleryFolderName(for: $0.id) })
        
        for item in contents {
            let itemName = item.lastPathComponent
            if itemName == metadataFile { continue }
            
            // If it's a folder and not in our metadata, it's garbage (incomplete or orphan)
            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: item.path, isDirectory: &isDir), isDir.boolValue {
                if !completedIds.contains(itemName) {
                    try? fileManager.removeItem(at: item)
                    AppLog.debug("🗑️ Removed incomplete/orphaned download folder: \(itemName)")
                }
            }
        }
    }
    
    private func saveMetadata() {
        let file = downloadsFolder.appendingPathComponent(metadataFile)
        if let data = try? JSONEncoder().encode(downloads) {
            try? data.write(to: file)
        }
    }
    
    func isDownloaded(id: String) -> Bool {
        return downloads.contains(where: { $0.id == id })
    }
    
    /// At most this many scene files transfer at once; the rest wait in `sceneQueue`.
    static let maxParallelSceneDownloads = 2
    /// Scenes waiting for a slot, in the order they were queued.
    private var sceneQueue: [Scene] = []
    /// Scene ids currently transferring (an entry in `activeDownloads` also exists for each).
    private var runningSceneIds: Set<String> = []
    /// Scene ids waiting for a slot — the UI lists them under their own heading.
    @Published private(set) var queuedSceneIds: Set<String> = []

    func downloadScene(_ scene: Scene) {
        let sceneId = scene.id
        guard !isDownloaded(id: sceneId), activeDownloads[sceneId] == nil else { return }
        guard !sceneQueue.contains(where: { $0.id == sceneId }) else { return }
        #if !os(tvOS)
        guard StashyPlusManager.isUnlockedNow else {
            ToastManager.shared.show(
                tr("hint_downloads_are_part_of_stashy"),
                icon: "sparkles",
                style: .error
            )
            return
        }
        #endif

        // The original file is what gets downloaded, so there is no stream list to fetch.
        // Queued rather than started: a handful of parallel video transfers starve each other
        // and the progress bars crawl. Waiting scenes show up as "Queued".
        sceneQueue.append(scene)
        queuedSceneIds.insert(sceneId)
        activeDownloads[sceneId] = ActiveDownload(
            id: sceneId,
            title: scene.title ?? tr("unknown_scene"),
            progress: 0,
            totalSize: 0,
            downloadedSize: 0
        )
        startNextQueuedScenesIfPossible()
    }

    /// Fills the free slots from the queue.
    private func startNextQueuedScenesIfPossible() {
        while runningSceneIds.count < Self.maxParallelSceneDownloads, !sceneQueue.isEmpty {
            let next = sceneQueue.removeFirst()
            queuedSceneIds.remove(next.id)
            runningSceneIds.insert(next.id)
            startDownload(next)
        }
    }

    /// Last speed sample per download: when it was taken and how many bytes had arrived.
    private var speedSamples: [String: (date: Date, bytes: Int64)] = [:]

    /// Bytes per second since the previous callback. Samples at most once a second so the
    /// number does not jitter with every few kilobytes.
    func sampleSpeed(id: String, written: Int64) -> Double {
        let now = Date()
        guard let previous = speedSamples[id] else {
            speedSamples[id] = (now, written)
            return 0
        }
        let elapsed = now.timeIntervalSince(previous.date)
        guard elapsed >= 1 else { return activeDownloads[id]?.speed ?? 0 }
        speedSamples[id] = (now, written)
        let delta = Double(written - previous.bytes)
        return delta > 0 ? delta / elapsed : 0
    }

    /// A slot came free — either the file finished or it failed.
    private func finishSceneDownload(id: String) {
        speedSamples.removeValue(forKey: id)
        runningSceneIds.remove(id)
        queuedSceneIds.remove(id)
        sceneQueue.removeAll { $0.id == id }
        startNextQueuedScenesIfPossible()
    }

    private func startDownload(_ scene: Scene) {
        let sceneId = scene.id
        let title = scene.title ?? tr("unknown_scene")
        
        // Mark as started
        DispatchQueue.main.async {
            self.activeDownloads[sceneId] = ActiveDownload(id: sceneId, title: title, progress: 0.05, totalSize: 0, downloadedSize: 0)
        }
        
        let sceneFolder = downloadsFolder.appendingPathComponent(sceneId, isDirectory: true)
        try? FileManager.default.createDirectory(at: sceneFolder, withIntermediateDirectories: true)
        
        // Use a Group to track multiple downloads
        let dispatchGroup = DispatchGroup()
        var videoSuccess = false
        
        // 1. Download Thumbnail
        if let thumbURL = scene.thumbnailURL {
            dispatchGroup.enter()
            downloadFile(id: sceneId + "_thumb", from: thumbURL, to: sceneFolder.appendingPathComponent("thumbnail.jpg")) { _, _, _ in } completion: { success in
                dispatchGroup.leave()
            }
        }
        
        // 2. Download Video (the signed original file, kept in its own container)
        let videoExtension = scene.downloadFileExtension
        let videoFileName = "video.\(videoExtension)"
        if let videoURL = scene.downloadURL {
            dispatchGroup.enter()
            
            // Initialize with size info
            self.activeDownloads[sceneId] = ActiveDownload(id: sceneId, title: title, progress: 0.1, totalSize: 0, downloadedSize: 0)
            
            downloadFile(id: sceneId, from: videoURL, to: sceneFolder.appendingPathComponent(videoFileName)) { progress, written, total in
                // Update progress
                Task { @MainActor in
                    if var activeDownload = self.activeDownloads[sceneId] {
                        activeDownload.progress = 0.1 + (progress * 0.9)
                        activeDownload.speed = self.sampleSpeed(id: sceneId, written: written)
                        activeDownload.downloadedSize = written
                        activeDownload.totalSize = total
                        self.activeDownloads[sceneId] = activeDownload
                    }
                }
            } completion: { success in
                videoSuccess = success
                dispatchGroup.leave()
            }
        }
        
        // Handle completion
        dispatchGroup.notify(queue: .main) {
            if videoSuccess {
                let downloaded = DownloadedScene(
                    id: scene.id,
                    title: scene.title,
                    details: scene.details,
                    date: scene.date,
                    studioName: scene.studio?.name,
                    performerNames: scene.performers.map { $0.name },
                    downloadDate: Date(),
                    localVideoPath: "\(sceneId)/\(videoFileName)",
                    localThumbnailPath: "\(sceneId)/thumbnail.jpg",
                    duration: scene.sceneDuration
                )
                
                self.downloads.append(downloaded)
                self.activeDownloads.removeValue(forKey: sceneId)
                self.saveMetadata()
            } else {
                try? FileManager.default.removeItem(at: sceneFolder)
                self.activeDownloads.removeValue(forKey: sceneId)
            }
            self.finishSceneDownload(id: sceneId)
        }
    }
    
    func downloadFile(id: String, from remoteURL: URL, to destination: URL, progressHandler: @escaping (Double, Int64, Int64) -> Void, completion: @escaping (Bool) -> Void) {
        let config = ServerConfigManager.shared.loadConfig()
        // The URL may come from a list loaded through the server's other address.
        let url = config?.activeAddressed(remoteURL) ?? remoteURL
        var request = URLRequest(url: url)
        
        for (name, value) in config?.requestHeaders(for: url) ?? [:] {
            request.setValue(value, forHTTPHeaderField: name)
        }
        
        let task = session.downloadTask(with: request)
        taskMap.set(task.taskIdentifier, info: (id, destination))
        progressHandlers[id] = progressHandler
        completionHandlers[id] = completion
        task.resume()
    }
    
    /// Remembers where offline playback stopped, the local counterpart of Stash's `resume_time`.
    /// Past 98 % the position is dropped so the file starts over next time.
    func updateLocalResumeTime(id: String, seconds: Double, duration: Double?) {
        guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
        var resume: Double? = seconds > 1 ? seconds : nil
        if let duration = duration ?? downloads[index].duration, duration > 0,
           (100.0 / duration) * seconds >= 98 {
            resume = nil
        }
        guard downloads[index].resumeTime != resume else { return }
        downloads[index].resumeTime = resume
        saveMetadata()
    }

    func deleteDownload(id: String) {
        if let index = downloads.firstIndex(where: { $0.id == id }) {
            downloads.remove(at: index)
            saveMetadata()

            let sceneFolder = downloadsFolder.appendingPathComponent(id, isDirectory: true)
            try? FileManager.default.removeItem(at: sceneFolder)
        }
    }

    /// Cancels an in-flight download (video + thumbnail tasks) and cleans up partial data.
    /// Cancel for whatever the Active / Queued rows show: a scene transfer (running or still
    /// waiting) or a gallery / tag / filter image batch.
    func cancelActiveDownload(id: String) {
        if runningSceneIds.contains(id) || sceneQueue.contains(where: { $0.id == id }) {
            cancelDownload(id: id)
        } else {
            cancelGalleryDownload(id: id)
        }
    }

    func cancelDownload(id: String) {
        guard activeDownloads[id] != nil else { return }

        // Still waiting for a slot: drop it from the queue, nothing is transferring yet.
        if sceneQueue.contains(where: { $0.id == id }), !runningSceneIds.contains(id) {
            sceneQueue.removeAll { $0.id == id }
            queuedSceneIds.remove(id)
            activeDownloads.removeValue(forKey: id)
            return
        }

        let taskIds = Set(taskMap.taskIds(matching: id))
        guard !taskIds.isEmpty else {
            activeDownloads.removeValue(forKey: id)
            finishSceneDownload(id: id)
            return
        }

        session.getAllTasks { tasks in
            for task in tasks where taskIds.contains(task.taskIdentifier) {
                task.cancel()
            }
        }
        AppLog.debug("📥 DownloadManager: Cancelling download \(id) (\(taskIds.count) task(s))")
    }

    /// Entries the user cancelled. The sequential image loop checks this between files — cancelling
    /// the URLSession tasks alone would not stop it from starting the next one.
    var cancelledEntries: Set<String> = []

    /// Longest edge of a generated preview.
    private static let thumbnailMaxPixel: CGFloat = 400

    /// Writes a downscaled JPEG next to the original. Uses ImageIO / AVAssetImageGenerator so a
    /// full-resolution bitmap never has to be held in memory.
    @discardableResult
    static func makeThumbnail(from source: URL, isVideo: Bool, to destination: URL) async -> Bool {
        let cgImage: CGImage?
        if isVideo {
            let asset = AVURLAsset(url: source)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: thumbnailMaxPixel, height: thumbnailMaxPixel)
            cgImage = try? await generator.image(at: CMTime(seconds: 0.5, preferredTimescale: 600)).image
        } else {
            guard let imageSource = CGImageSourceCreateWithURL(source as CFURL, nil) else { return false }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: thumbnailMaxPixel
            ]
            cgImage = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options as CFDictionary)
        }
        guard let cgImage,
              let out = CGImageDestinationCreateWithURL(destination as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            return false
        }
        CGImageDestinationAddImage(out, cgImage, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(out)
    }

    // MARK: - Title backfill

    var titleBackfillRunning = false
    var titleBackfillDone = false

    /// Toasts are an iOS-only surface; tvOS has no `ToastManager`.
    func notifyDownload(_ message: String, icon: String, isError: Bool = false) {
        #if !os(tvOS)
        ToastManager.shared.show(message, icon: icon, style: isError ? .error : .success)
        #else
        AppLog.debug("📥 \(message)")
        #endif
    }

    #if !os(tvOS)
    func requireDownloadEntitlement() -> Bool {
        guard StashyPlusManager.isUnlockedNow else {
            ToastManager.shared.show(
                tr("hint_downloads_are_part_of_stashy"),
                icon: "sparkles",
                style: .error
            )
            return false
        }
        return true
    }
    #else
    func requireDownloadEntitlement() -> Bool { true }
    #endif

    /// Local file of a finished download. The metadata path wins; the store's `video.*` lookup
    /// covers entries whose container changed underneath them.
    func getLocalVideoURL(for scene: DownloadedScene) -> URL {
        let fromMetadata = downloadsFolder.appendingPathComponent(scene.localVideoPath)
        if FileManager.default.fileExists(atPath: fromMetadata.path) { return fromMetadata }
        return LocalDownloadStore.videoURL(sceneID: scene.id) ?? fromMetadata
    }
    
    func getLocalThumbnailURL(for scene: DownloadedScene) -> URL {
        return downloadsFolder.appendingPathComponent(scene.localThumbnailPath)
    }
}
#endif
