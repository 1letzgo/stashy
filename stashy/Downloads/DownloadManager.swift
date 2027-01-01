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
    let downloadsRoot: URL
    /// `Documents/Downloads/<serverID>/` of the active server: folders and both metadata files.
    var downloadsFolder: URL
    private(set) var storeServerKey: String
    private static let perServerMarker = ".per-server"
    private let metadataFile = "downloads_metadata.json"
    private let galleryMetadataFile = "gallery_downloads_metadata.json"
    private let pendingFile = "pending_downloads.json"

    /// Jobs of the active server that are not finished, saved after every change.
    private(set) var pending = PendingDownloads()
    /// Changes with every store that is opened; running work of the store before it stops.
    private(set) var storeGeneration = 0
    /// False until the transfers that outlived the last run are known; nothing starts before.
    private var transfersReconciled = false
    /// The lists could not be read yet (device not unlocked since it started): nothing is
    /// written and nothing starts until the app comes to the front.
    private var storeIsLocked = false

    /// Last UI progress delivery per transfer; keeps the MainActor free of per-chunk Tasks.
    nonisolated let progressThrottle = Mutex<[String: CFAbsoluteTime]>([:])
    /// Image transfers a batch is waiting for, by transfer token.
    var imageWaiters: [String: CheckedContinuation<Bool, Never>] = [:]
    /// The run that may work on an image entry; a cancelled or replaced run stops at its next step.
    var batchRuns: [String: UUID] = [:]
    /// Token of the image an entry is fetching right now.
    var imageTransfers: [String: String] = [:]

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
        #if os(iOS)
        // iOS can start the app in the background before the settings are readable.
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.switchStoreIfNeeded() }
        }
        #endif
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
        storeGeneration += 1
        transfersReconciled = false
        try? FileManager.default.createDirectory(at: downloadsFolder, withIntermediateDirectories: true)
        migrateLegacyStoreIfNeeded()
        Self.downloadedSceneIDs.setRoot(downloadsFolder)
        activeDownloads = [:]
        sceneTransfers = [:]
        sceneAttempts = [:]
        batchRuns = [:]
        imageTransfers = [:]
        loadStore()
        if !storeIsLocked { reconcileTransfers() }
    }

    /// Another server became active: its own downloads replace the list. Files already on their
    /// way keep coming and land in their own server's folder; the rest waits there until that
    /// server is active again.
    private func switchStoreIfNeeded() {
        let key = Self.activeServerKey()
        guard key != storeServerKey || storeIsLocked else { return }
        storeServerKey = key
        downloadsFolder = downloadsRoot.appendingPathComponent(key, isDirectory: true)
        openStore()
    }

    // MARK: - Lists on disk

    private func loadStore() {
        let galleryFile = downloadsFolder.appendingPathComponent(galleryMetadataFile)
        let sceneFile = downloadsFolder.appendingPathComponent(metadataFile)
        let galleries = DownloadListFile.load(DownloadedGallery.self, from: galleryFile)
        let scenes = DownloadListFile.load(DownloadedScene.self, from: sceneFile)
        let jobs = DownloadListFile.load(PendingDownloads.self, from: downloadsFolder.appendingPathComponent(pendingFile))

        storeIsLocked = [galleries.state, scenes.state, jobs.state].contains(.locked)
        guard !storeIsLocked else {
            pending = PendingDownloads()
            galleryDownloads = []
            downloads = []
            return
        }

        let finishedGalleries = Set(galleries.items.map(\.id))
        let finishedScenes = Set(scenes.items.map(\.id))
        var pending = jobs.items.first ?? PendingDownloads()
        pending.scenes.removeAll { finishedScenes.contains($0.id) }

        let found = DownloadFolderRecovery.recover(
            in: downloadsFolder,
            knownScenes: finishedScenes.union(pending.scenes.map(\.id)),
            knownGalleries: finishedGalleries.union(pending.batches.map(\.id)),
            rebuildGalleries: galleries.state != .intact,
            removeIncomplete: jobs.state != .damaged
        )
        self.pending = pending
        galleryDownloads = galleries.items + found.galleries
        downloads = scenes.items + found.scenes

        if galleries.state == .damaged || !found.galleries.isEmpty { saveGalleryMetadata() }
        if scenes.state == .damaged || !found.scenes.isEmpty { saveMetadata() }
    }

    func saveGalleryMetadata() {
        guard !storeIsLocked else { return }
        DownloadListFile.save(galleryDownloads, to: downloadsFolder.appendingPathComponent(galleryMetadataFile))
    }

    private func saveMetadata(updatingBackup: Bool = true) {
        guard !storeIsLocked else { return }
        DownloadListFile.save(downloads, to: downloadsFolder.appendingPathComponent(metadataFile), updatingBackup: updatingBackup)
    }

    private func savePending() {
        guard !storeIsLocked else { return }
        DownloadListFile.save([pending], to: downloadsFolder.appendingPathComponent(pendingFile), updatingBackup: false)
    }

    func setPendingBatch(_ batch: PendingImageBatch) {
        pending.batches.removeAll { $0.id == batch.id }
        pending.batches.append(batch)
        savePending()
    }

    func removePendingBatch(id: String) {
        guard pending.batches.contains(where: { $0.id == id }) else { return }
        pending.batches.removeAll { $0.id == id }
        savePending()
    }

    // MARK: - Picking up after an exit

    /// Asks the system which transfers are still running and continues every saved job: one with
    /// a running transfer keeps it, one whose file is there is filed, the rest starts again.
    private func reconcileTransfers() {
        for job in pending.scenes {
            activeDownloads[job.id] = ActiveDownload(
                id: job.id, title: job.title ?? tr("unknown_scene"), progress: 0, totalSize: 0, downloadedSize: 0, failed: job.failed
            )
        }
        refreshQueuedIds()
        let generation = storeGeneration
        let server = storeServerKey
        session.getAllTasks { tasks in
            var running: [(tag: DownloadTransferTag, task: URLSessionTask)] = []
            for task in tasks {
                // Without a label it belongs to an older version, which kept no job for it.
                guard let tag = DownloadTransferTag(task.taskDescription) else { task.cancel(); continue }
                if tag.server == server, task.state == .running || task.state == .suspended { running.append((tag, task)) }
            }
            Task { @MainActor in
                guard self.storeGeneration == generation else { return }
                self.adopt(running)
            }
        }
    }

    private func adopt(_ running: [(tag: DownloadTransferTag, task: URLSessionTask)]) {
        for (tag, task) in running {
            switch tag.kind {
            case .video:
                if pending.scenes.contains(where: { $0.id == tag.entry && !$0.failed }), sceneTransfers[tag.entry] == nil {
                    sceneTransfers[tag.entry] = tag.token
                    activeDownloads[tag.entry]?.progress = 0.05
                } else {
                    task.cancel()
                }
            case .image:
                // Batches fetch one image after the other and pick up at the first missing file.
                task.cancel()
            case .thumbnail:
                break
            }
        }
        transfersReconciled = true
        for job in pending.scenes where sceneTransfers[job.id] == nil && videoExists(for: job) {
            finishScene(job)
        }
        startNextQueuedScenesIfPossible()
        for batch in pending.batches { runImageBatch(batch) }
    }

    func isDownloaded(id: String) -> Bool {
        return downloads.contains(where: { $0.id == id })
    }

    // MARK: - Scenes

    /// At most this many scene files transfer at once; the rest wait in `sceneQueue`.
    static let maxParallelSceneDownloads = 2
    /// Transfer token of every scene that holds a slot. During the pause before a retry the
    /// token names no transfer yet, but the slot stays taken.
    private var sceneTransfers: [String: String] = [:]
    private var sceneAttempts: [String: Int] = [:]
    private static let maxSceneAttempts = 4
    /// Scene ids waiting for a slot — the UI lists them under their own heading.
    @Published private(set) var queuedSceneIds: Set<String> = []

    private func refreshQueuedIds() {
        let queued = Set(pending.scenes.filter { !$0.failed && sceneTransfers[$0.id] == nil }.map(\.id))
        if queued != queuedSceneIds { queuedSceneIds = queued }
    }

    func downloadScene(_ scene: Scene) {
        downloadScenes([scene])
    }

    /// Queued rather than started: a handful of parallel video transfers starve each other
    /// and the progress bars crawl. Waiting scenes show up as "Queued".
    func downloadScenes(_ scenes: [Scene]) {
        guard !storeIsLocked, requireDownloadEntitlement() else { return }
        for scene in scenes where !isDownloaded(id: scene.id) {
            if activeDownloads[scene.id]?.failed == true {
                retryScene(id: scene.id)
                continue
            }
            guard activeDownloads[scene.id] == nil else { continue }
            // The original file is what gets downloaded, so there is no stream list to fetch.
            guard let videoURL = scene.downloadURL else {
                notifyDownload(tr("error_download"), icon: "exclamationmark.triangle.fill", isError: true)
                continue
            }
            pending.scenes.append(PendingSceneDownload(
                id: scene.id,
                title: scene.title,
                details: scene.details,
                date: scene.date,
                studioName: scene.studio?.name,
                performerNames: scene.performers.map { $0.name },
                duration: scene.sceneDuration,
                videoURL: urlByRemovingApiKeyQuery(videoURL),
                thumbnailURL: scene.thumbnailURL.map(urlByRemovingApiKeyQuery),
                fileExtension: scene.downloadFileExtension,
                part: scene.part
            ))
            activeDownloads[scene.id] = ActiveDownload(
                id: scene.id, title: scene.title ?? tr("unknown_scene"), progress: 0, totalSize: 0, downloadedSize: 0
            )
        }
        savePending()
        startNextQueuedScenesIfPossible()
    }

    /// Fills the free slots from the queue.
    private func startNextQueuedScenesIfPossible() {
        defer { refreshQueuedIds() }
        guard transfersReconciled else { return }
        while sceneTransfers.count < Self.maxParallelSceneDownloads,
              let next = pending.scenes.first(where: { !$0.failed && sceneTransfers[$0.id] == nil }) {
            startTransfer(next)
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

    private func sceneFolder(_ id: String) -> URL {
        downloadsFolder.appendingPathComponent(id, isDirectory: true)
    }

    private func videoExists(for job: PendingSceneDownload) -> Bool {
        FileManager.default.fileExists(atPath: sceneFolder(job.id).appendingPathComponent(job.videoFileName).path)
    }

    private func startTransfer(_ job: PendingSceneDownload) {
        try? FileManager.default.createDirectory(at: sceneFolder(job.id), withIntermediateDirectories: true)
        if let thumbnailURL = job.thumbnailURL,
           !FileManager.default.fileExists(atPath: sceneFolder(job.id).appendingPathComponent("thumbnail.jpg").path) {
            transfer(thumbnailURL, tag: DownloadTransferTag(
                kind: .thumbnail, server: storeServerKey, entry: job.id, path: "\(storeServerKey)/\(job.id)/thumbnail.jpg"
            ))
        }
        // The signed original file, kept in its own container.
        let tag = DownloadTransferTag(
            kind: .video, server: storeServerKey, entry: job.id, path: "\(storeServerKey)/\(job.id)/\(job.videoFileName)"
        )
        sceneTransfers[job.id] = tag.token
        activeDownloads[job.id]?.failed = false
        transfer(job.videoURL, tag: tag)
    }

    func updateSceneProgress(_ tag: DownloadTransferTag, progress: Double, written: Int64, total: Int64) {
        guard sceneTransfers[tag.entry] == tag.token, tag.server == storeServerKey,
              var active = activeDownloads[tag.entry] else { return }
        active.progress = progress
        active.speed = sampleSpeed(id: tag.entry, written: written)
        active.downloadedSize = written
        active.totalSize = total
        activeDownloads[tag.entry] = active
    }

    /// The video of a scene arrived (it lies in place already) or its transfer broke off.
    func sceneTransferEnded(_ tag: DownloadTransferTag, success: Bool, canRetry: Bool) {
        let id = tag.entry
        guard let job = pending.scenes.first(where: { $0.id == id }) else { return }
        if success {
            finishScene(job)
            return
        }
        guard sceneTransfers[id] == tag.token else { return }
        speedSamples.removeValue(forKey: id)
        activeDownloads[id]?.speed = 0
        let attempt = (sceneAttempts[id] ?? 0) + 1
        sceneAttempts[id] = attempt
        guard canRetry, attempt < Self.maxSceneAttempts else {
            sceneTransfers.removeValue(forKey: id)
            if let index = pending.scenes.firstIndex(where: { $0.id == id }) { pending.scenes[index].failed = true }
            savePending()
            activeDownloads[id]?.failed = true
            notifyDownload(tr("error_download"), icon: "exclamationmark.triangle.fill", isError: true)
            startNextQueuedScenesIfPossible()
            return
        }
        Task {
            try? await Task.sleep(for: .seconds(5 * attempt))
            // Cancelled, finished or another server in the meantime.
            guard self.sceneTransfers[id] == tag.token, tag.server == self.storeServerKey else { return }
            self.startTransfer(job)
        }
    }

    private func finishScene(_ job: PendingSceneDownload) {
        if !isDownloaded(id: job.id) {
            downloads.append(DownloadedScene(
                id: job.id,
                title: job.title,
                details: job.details,
                date: job.date,
                studioName: job.studioName,
                performerNames: job.performerNames,
                downloadDate: Date(),
                localVideoPath: "\(job.id)/\(job.videoFileName)",
                localThumbnailPath: "\(job.id)/thumbnail.jpg",
                duration: job.duration,
                part: job.part
            ))
            saveMetadata()
        }
        try? FileManager.default.removeItem(at: Self.resumeDataURL(for: sceneFolder(job.id).appendingPathComponent(job.videoFileName)))
        forgetScene(id: job.id)
    }

    /// The job is over: finished or cancelled. Frees its slot.
    private func forgetScene(id: String) {
        pending.scenes.removeAll { $0.id == id }
        savePending()
        sceneTransfers.removeValue(forKey: id)
        sceneAttempts.removeValue(forKey: id)
        speedSamples.removeValue(forKey: id)
        activeDownloads.removeValue(forKey: id)
        startNextQueuedScenesIfPossible()
    }

    /// "Retry" on a failed row. Continues where the file broke off when the server allows it.
    func retryScene(id: String) {
        guard let index = pending.scenes.firstIndex(where: { $0.id == id && $0.failed }) else { return }
        pending.scenes[index].failed = false
        savePending()
        sceneAttempts.removeValue(forKey: id)
        activeDownloads[id]?.failed = false
        startNextQueuedScenesIfPossible()
    }

    // MARK: - Transfers

    /// Starts one background transfer. Data left by a broken attempt is continued.
    func transfer(_ remoteURL: URL, tag: DownloadTransferTag) {
        let resumeFile = Self.resumeDataURL(for: downloadsRoot.appendingPathComponent(tag.path))
        let task: URLSessionDownloadTask
        if tag.kind == .video, let resumeData = try? Data(contentsOf: resumeFile) {
            // Used once: data the server no longer accepts must not block every retry.
            try? FileManager.default.removeItem(at: resumeFile)
            task = session.downloadTask(withResumeData: resumeData)
        } else {
            let config = ServerConfigManager.shared.loadConfig()
            // Signs the URL and moves it to the address in use right now.
            let url = signedURL(remoteURL) ?? remoteURL
            var request = URLRequest(url: url)
            for (name, value) in config?.requestHeaders(for: url) ?? [:] {
                request.setValue(value, forHTTPHeaderField: name)
            }
            task = session.downloadTask(with: request)
        }
        task.taskDescription = tag.description
        task.resume()
    }

    nonisolated static func resumeDataURL(for destination: URL) -> URL {
        destination.appendingPathExtension("resume")
    }

    /// Cancels one attempt by its token, never by its scene: the same scene may be on its way
    /// again by the time the system answers.
    func cancelTransfer(token: String?) {
        guard let token else { return }
        session.getAllTasks { tasks in
            for task in tasks where DownloadTransferTag(task.taskDescription)?.token == token { task.cancel() }
        }
    }

    /// A late thumbnail: the scene is listed already, so views showing it have to load it.
    func thumbnailArrived(_ tag: DownloadTransferTag) {
        guard tag.server == storeServerKey, isDownloaded(id: tag.entry) else { return }
        NotificationCenter.default.post(
            name: NSNotification.Name("SceneCoverUpdated"), object: nil,
            userInfo: ["sceneId": tag.entry, Self.offlineCoverRefreshedKey: true]
        )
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
        saveMetadata(updatingBackup: false)
    }

    func deleteDownload(id: String) {
        if let index = downloads.firstIndex(where: { $0.id == id }) {
            downloads.remove(at: index)
            saveMetadata()

            let sceneFolder = downloadsFolder.appendingPathComponent(id, isDirectory: true)
            try? FileManager.default.removeItem(at: sceneFolder)
        }
    }

    /// Cancel for whatever the Active / Queued rows show: a scene transfer (running, waiting or
    /// failed) or a gallery / tag / filter image batch.
    func cancelActiveDownload(id: String) {
        if pending.scenes.contains(where: { $0.id == id }) {
            cancelDownload(id: id)
        } else {
            cancelGalleryDownload(id: id)
        }
    }

    func cancelDownload(id: String) {
        guard pending.scenes.contains(where: { $0.id == id }) else { return }
        cancelTransfer(token: sceneTransfers[id])
        forgetScene(id: id)
        try? FileManager.default.removeItem(at: sceneFolder(id))
    }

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
        guard ServerAccess.current.canDownload else {
            notifyDownload(tr("error_account_not_allowed"), icon: "lock.fill", isError: true)
            return false
        }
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
    func requireDownloadEntitlement() -> Bool { ServerAccess.current.canDownload }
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
