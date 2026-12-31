//
//  ImageCacheManager.swift
//  stashy
//
//  Created by Daniel Goletz on 13.01.26.
//

import SwiftUI
import Combine
import CryptoKit
import ImageIO
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif

extension UIImage {
    /// Eager decode where UIKit offers it (macOS draws `NSImage` lazily anyway).
    nonisolated func preparingForDisplayIfAvailable() -> UIImage {
        #if os(macOS)
        return self
        #else
        return preparingForDisplay() ?? self
        #endif
    }
}

// MARK: - Performer image revisions

/// A performer picture changed on the server while its address stayed the same
/// (`/performer/<id>/image`, the `t` stamp is not part of the cache key). Each change gets a new
/// revision for that performer (`bump`), and from then on:
/// - a cache entry stored before the change no longer counts (`isCurrent`), whatever host or
///   `width` its key has, so a loader that switches to the patched address cannot pick the old
///   picture back up from memory or disk;
/// - a download started before the change is not written to the cache (`revision(for:)` is
///   compared again when it ends) and is not shared with loaders that start after it;
/// - every request carries `bust=<revision>` (`busted`), so no HTTP cache or proxy between the
///   app and Stash can answer with the old picture. Stash ignores the parameter; the cache key
///   drops it;
/// - the request drops Stash's `default=true` (`busted`). Stash puts it on `image_path` of a
///   performer without a picture, and with it serves the generated silhouette whatever is stored.
///   Views holding such an address in a snapshot (an image's or gallery's performers: the
///   fullscreen viewer, Feeds › Pics, the gallery header) would otherwise reload the silhouette.
/// Kept in memory for the session, cleared on a server change.
nonisolated final class PerformerImageRevisions: @unchecked Sendable {
    static let shared = PerformerImageRevisions()

    static let bustParameter = "bust"
    /// Stash's "serve the silhouette" switch on a performer image address.
    static let placeholderParameter = "default"

    private let lock = NSLock()
    /// performer id → revision of its picture (milliseconds, strictly increasing).
    private var revisions: [String: Int64] = [:]
    /// stable cache key → revision of the picture stored under it.
    private var storedRevisions: [String: Int64] = [:]
    private var lastRevision: Int64 = 0

    init() {}

    /// The performer id of a Stash performer image address (`…/performer/<id>/image`), else nil.
    static func performerId(in url: URL) -> String? {
        let parts = url.path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 3, parts[parts.count - 1] == "image",
              parts[parts.count - 3] == "performer" else { return nil }
        let id = String(parts[parts.count - 2])
        return id.isEmpty ? nil : id
    }

    /// A new revision for this performer's picture; returns it.
    @discardableResult
    func bump(performerId: String, now: Date = Date()) -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        let millis = Int64(now.timeIntervalSince1970 * 1000)
        lastRevision = millis > lastRevision ? millis : lastRevision + 1
        revisions[performerId] = lastRevision
        return lastRevision
    }

    /// The revision of the picture at `url`; nil when it is no performer image or never changed.
    func revision(for url: URL) -> Int64? {
        guard let id = Self.performerId(in: url) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return revisions[id]
    }

    /// `url` with `bust=<revision>` (an older `bust` replaced) and without `default`: the picture
    /// was just set, so the silhouette switch from an older `image_path` is wrong. Unchanged
    /// without a revision.
    func busted(_ url: URL) -> URL {
        guard let revision = revision(for: url),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        var items = (components.queryItems ?? []).filter {
            $0.name != Self.bustParameter && $0.name != Self.placeholderParameter
        }
        items.append(URLQueryItem(name: Self.bustParameter, value: String(revision)))
        components.queryItems = items
        return components.url ?? url
    }

    /// False when the picture at `url` changed after the entry under `cacheKey` was stored.
    func isCurrent(cacheKey: String, url: URL) -> Bool {
        guard let revision = revision(for: url) else { return true }
        lock.lock()
        defer { lock.unlock() }
        return storedRevisions[cacheKey] == revision
    }

    /// An entry for `url` was just stored under `cacheKey` with the current picture.
    func noteStored(cacheKey: String, url: URL) {
        guard let revision = revision(for: url) else { return }
        lock.lock()
        storedRevisions[cacheKey] = revision
        lock.unlock()
    }

    /// An entry under `cacheKey` was removed.
    func noteRemoved(cacheKey: String) {
        lock.lock()
        storedRevisions[cacheKey] = nil
        lock.unlock()
    }

    func reset() {
        lock.lock()
        revisions.removeAll()
        storedRevisions.removeAll()
        lock.unlock()
    }
}

// MARK: - Image Cache (Memory + Disk)

class ImageCache {
    static let shared = ImageCache()
    
    private let memoryCache = NSCache<NSURL, UIImage>()
    private let fileManager = FileManager.default
    private let baseDiskCacheDirectory: URL
    /// Protects `_cachedServerCacheDirectory` / `lastCleanupDate` — `loadObject` runs off-main.
    private let stateLock = NSLock()
    private var _cachedServerCacheDirectory: URL?
    private var lastCleanupDate: Date?
    private var performerImageObserver: NSObjectProtocol?
    private var tagImageObserver: NSObjectProtocol?
    private var sceneCoverObserver: NSObjectProtocol?
    
    private init() {
        // Memory Cache Config
        //
        // Apple TV hat ein deutlich engeres Speicherbudget als ein iPhone, und
        // die tvOS-Grids zeigen viele große Karten gleichzeitig. Ein 300-MB-
        // Bildcache allein reicht dort, um beim Tiefer-Navigieren in den Jetsam
        // zu laufen.
        #if os(tvOS)
        memoryCache.countLimit = 150
        memoryCache.totalCostLimit = 1024 * 1024 * 120 // 120 MB
        #else
        memoryCache.countLimit = 300
        memoryCache.totalCostLimit = 1024 * 1024 * 300 // 300 MB
        #endif
        
        // Disk Cache Config
        let paths = fileManager.urls(for: .cachesDirectory, in: .userDomainMask)
        baseDiskCacheDirectory = paths[0].appendingPathComponent("StashyImageCache")
        
        createBaseDiskCacheDirectory()
        
        // Listen for server changes
        NotificationCenter.default.addObserver(self, selector: #selector(handleServerChange), name: NSNotification.Name("ServerConfigChanged"), object: nil)

        performerImageObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name("PerformerImageUpdated"),
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self,
                  let performerId = notification.userInfo?["performerId"] as? String else { return }
            let newPath = notification.userInfo?["newImagePath"] as? String
            self.invalidatePerformerProfileImage(performerId: performerId, newImagePath: newPath)
        }

        tagImageObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name("TagImageUpdated"),
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self,
                  let tagId = notification.userInfo?["tagId"] as? String else { return }
            let newPath = notification.userInfo?["newImagePath"] as? String
            self.invalidateTagImage(tagId: tagId, newImagePath: newPath)
        }

        sceneCoverObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name("SceneCoverUpdated"),
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self,
                  let sceneId = notification.userInfo?["sceneId"] as? String else { return }
            let screenshotPath = notification.userInfo?["screenshotPath"] as? String
            self.invalidateSceneCoverImage(sceneId: sceneId, screenshotPath: screenshotPath)
        }
    }
    
    @objc private func handleServerChange() {
        memoryCache.removeAllObjects()
        PerformerImageRevisions.shared.reset()
        resetServerCachePath()
    }
    
    private func createBaseDiskCacheDirectory() {
        if !fileManager.fileExists(atPath: baseDiskCacheDirectory.path) {
            try? fileManager.createDirectory(at: baseDiskCacheDirectory, withIntermediateDirectories: true)
        }
    }
    
    private var currentServerCacheDirectory: URL {
        stateLock.lock()
        if let cached = _cachedServerCacheDirectory {
            stateLock.unlock()
            return cached
        }
        stateLock.unlock()

        // Resolve / mkdir outside the lock (may touch ServerConfigManager + disk).
        let serverId = ServerConfigManager.shared.activeConfig?.id.uuidString ?? "default"
        let dir = baseDiskCacheDirectory.appendingPathComponent(serverId)
        if !fileManager.fileExists(atPath: dir.path) {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        stateLock.lock()
        if let cached = _cachedServerCacheDirectory {
            stateLock.unlock()
            return cached
        }
        _cachedServerCacheDirectory = dir
        stateLock.unlock()
        return dir
    }
    
    func resetServerCachePath() {
        stateLock.lock()
        _cachedServerCacheDirectory = nil
        stateLock.unlock()
    }
    
    /// Creates a stable cache key by stripping variable query parameters (like ?t=timestamp)
    /// But KEEPS size parameters (width, height) to allow caching different sizes
    private func stableCacheKey(for rawURL: NSURL) -> String {
        // One entry per image, whichever of the server's two addresses delivered it.
        let url = (ServerConfigManager.shared.activeConfig?.addressed(rawURL as URL, toLocal: false) ?? rawURL as URL) as NSURL
        let absString = url.absoluteString ?? ""
        // Fast path: if no query params, return as is
        if !absString.contains("?") {
            return absString
        }
        
        guard let urlComponents = URLComponents(url: url as URL, resolvingAgainstBaseURL: false) else {
            return absString
        }
        
        var stable = urlComponents
        // Filter query items to keep only size-related ones.
        // Important: do NOT keep volatile params like `t` (timestamp cache buster),
        // otherwise the cache key explodes and memory/disk churn causes missing
        // thumbnails and crashes after loading many pages.
        if let queryItems = stable.queryItems {
            var allowedParams = Set(["width", "height", "size", "v"])
            // Scene covers keep their timestamp: it only changes when the scene does, and with
            // it a cover replaced outside the app (web UI, another device, a server task) shows
            // on the next list load instead of after the 7-day cleanup. Old entries age out.
            // Only `/scene/<id>/screenshot`: marker stills (`…/scene_marker/<id>/screenshot`)
            // are stored by the app itself (`storeMarkerStill`) and must stay timestamp-free.
            let parts = urlComponents.path.split(separator: "/")
            if parts.count >= 3, parts.last == "screenshot", parts[parts.count - 3] == "scene" {
                allowedParams.insert("t")
            }
            let filteredItems = queryItems.filter { allowedParams.contains($0.name) }
            
            if filteredItems.isEmpty {
                stable.query = nil
            } else {
                stable.queryItems = filteredItems
            }
        } else {
            stable.query = nil
        }
        
        stable.fragment = nil
        return stable.url?.absoluteString ?? absString
    }
    
    private func cacheFileURL(for key: NSURL) -> URL {
        let keyString = stableCacheKey(for: key)
        let filename = SHA256.hash(data: Data(keyString.utf8)).compactMap { String(format: "%02x", $0) }.joined()
        return currentServerCacheDirectory.appendingPathComponent(filename)
    }
    
    private func stableMemoryCacheKey(for url: NSURL) -> NSURL {
        let keyString = stableCacheKey(for: url)
        return (URL(string: keyString) ?? url as URL) as NSURL
    }
    
    /// False when the entry for `key` holds a performer picture from before its last change
    /// (`PerformerImageRevisions`): a lookup then misses, so the loader downloads again.
    private func isEntryCurrent(_ stableKey: NSURL, for key: NSURL) -> Bool {
        PerformerImageRevisions.shared.isCurrent(cacheKey: stableKey.absoluteString ?? "", url: key as URL)
    }

    /// Memory-only lookup — synchronous, no disk I/O
    func memoryObject(forKey key: NSURL) -> UIImage? {
        let stableKey = stableMemoryCacheKey(for: key)
        guard isEntryCurrent(stableKey, for: key) else { return nil }
        return memoryCache.object(forKey: stableKey)
    }

    func object(forKey key: NSURL) -> UIImage? {
        let stableKey = stableMemoryCacheKey(for: key)
        guard isEntryCurrent(stableKey, for: key) else { return nil }

        // 1. Memory Cache
        if let image = memoryCache.object(forKey: stableKey) {
            return image
        }
        
        // 2. Disk Cache (prefer `loadObject` from async contexts to avoid main-thread I/O)
        let fileURL = cacheFileURL(for: key)
        if fileManager.fileExists(atPath: fileURL.path) {
            if let data = try? Data(contentsOf: fileURL),
               !Self.isMarkerPlaceholder(data, url: key as URL),
               let image = UIImage(data: data) {
                memoryCache.setObject(image, forKey: stableKey, cost: imageCost(image))
                return image
            }
        }
        return nil
    }

    /// Memory + disk lookup with disk I/O off the calling thread.
    func loadObject(forKey key: NSURL) async -> UIImage? {
        let stableKey = stableMemoryCacheKey(for: key)
        guard isEntryCurrent(stableKey, for: key) else { return nil }
        if let image = memoryCache.object(forKey: stableKey) {
            return image
        }
        let fileURL = cacheFileURL(for: key)
        // Decode off the main thread too: `UIImage(data:)` is lazy, the actual
        // decode would otherwise happen during the first draw while scrolling.
        let image = await Task.detached(priority: .utility) { () -> UIImage? in
            guard let data = try? Data(contentsOf: fileURL) else { return nil }
            // Cached by an older version; a miss, so the real still is asked for again.
            if ImageCache.isMarkerPlaceholder(data, url: key as URL) { return nil }
            // Entries cached before downsampling: shrink once and write the small copy back.
            if let small = ImageCache.downsampledForCache(data, url: key as URL) {
                try? small.data.write(to: fileURL)
                return small.image.preparingForDisplayIfAvailable()
            }
            return ImageCache.decodedForDisplay(data)
        }.value
        guard let image else { return nil }
        memoryCache.setObject(image, forKey: stableKey, cost: imageCost(image))
        return image
    }

    /// A downloaded still image requested with `width=` (cards, thumbnails) shrunk to twice
    /// that width and re-encoded. Stash ignores `width` for scene screenshots and sends the
    /// original (often 4K, 2–3 MB, ~33 MB decoded); cached as is, a Home page held a few dozen
    /// of them and the memory cache kept evicting and re-decoding. GIF / WebP / SVG and images
    /// already small enough come back unchanged (nil).
    nonisolated static func downsampledForCache(_ data: Data, url: URL) -> (data: Data, image: UIImage)? {
        guard let widthString = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name.lowercased() == "width" })?.value,
              let width = Int(widthString), width > 0 else { return nil }
        // Stills only: animations and vectors must keep their bytes.
        let bytes = [UInt8](data.prefix(12))
        let isJPEG = bytes.starts(with: [0xFF, 0xD8, 0xFF])
        let isPNG = bytes.starts(with: [0x89, 0x50, 0x4E, 0x47])
        guard isJPEG || isPNG else { return nil }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let pixelWidth = props[kCGImagePropertyPixelWidth] as? Int,
              let pixelHeight = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let maxPixel = width * 2
        guard max(pixelWidth, pixelHeight) > maxPixel else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let image = UIImage(cgImage: cgImage)
        let hasAlpha: Bool = {
            switch cgImage.alphaInfo {
            case .none, .noneSkipFirst, .noneSkipLast: return false
            default: return true
            }
        }()
        guard let encoded = hasAlpha ? image.pngData() : image.jpegData(compressionQuality: 0.85) else { return nil }
        return (encoded, image)
    }

    /// Until a marker's still is generated, Stash answers its address with a "Pending" picture
    /// and status 200. That one is a PNG, the real files are JPEG (screenshot) and WebP
    /// (preview). It must never be cached: it would stay for days after the still is there.
    nonisolated static func isMarkerPlaceholder(_ data: Data, url: URL) -> Bool {
        let parts = url.path.split(separator: "/")
        guard parts.count >= 3, let last = parts.last, last == "screenshot" || last == "preview",
              ["scene_marker", "scenemarker"].contains(parts[parts.count - 3]) else { return false }
        return data.starts(with: [0x89, 0x50, 0x4E, 0x47])
    }

    /// `UIImage(data:)` plus an eager decode (`preparingForDisplay`), so the
    /// bitmap is ready before SwiftUI draws it. Call off the main thread.
    nonisolated static func decodedForDisplay(_ data: Data) -> UIImage? {
        guard let image = UIImage(data: data) else { return nil }
        #if os(macOS)
        return image
        #else
        return image.preparingForDisplay() ?? image
        #endif
    }

    func loadData(forKey key: NSURL) async -> Data? {
        let fileURL = cacheFileURL(for: key)
        return await Task.detached(priority: .utility) {
            try? Data(contentsOf: fileURL)
        }.value
    }
    
    /// Raw bytes for entries whose consumers need them (GIF / WebP animation, SVG text); `nil`
    /// for ordinary stills. Only the file header is read to tell, so a still never has its
    /// bytes read a second time or kept next to the decoded image.
    func loadDataIfNeededForDisplay(forKey key: NSURL) async -> Data? {
        let fileURL = cacheFileURL(for: key)
        return await Task.detached(priority: .utility) { () -> Data? in
            guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return nil }
            let head = (try? handle.read(upToCount: 512)) ?? Data()
            try? handle.close()
            let bytes = [UInt8](head.prefix(12))
            let isGIF = bytes.starts(with: [0x47, 0x49, 0x46])
            let isWebP = bytes.count >= 12 && bytes.starts(with: [0x52, 0x49, 0x46, 0x46])
                && Array(bytes[8..<12]) == [0x57, 0x45, 0x42, 0x50]
            let isSVG = String(decoding: head, as: UTF8.self).lowercased().contains("<svg")
            guard isGIF || isWebP || isSVG else { return nil }
            return try? Data(contentsOf: fileURL)
        }.value
    }

    func setData(_ data: Data, forKey key: NSURL, decoded: UIImage? = nil) {
        let stableKey = stableMemoryCacheKey(for: key)
        
        // Store in Memory — the already decoded bitmap when the caller has one, so the
        // first draw does not decode on the main thread.
        if let image = decoded ?? UIImage(data: data) {
            memoryCache.setObject(image, forKey: stableKey, cost: imageCost(image))
        }
        PerformerImageRevisions.shared.noteStored(cacheKey: stableKey.absoluteString ?? "", url: key as URL)

        // Compute file URL on the current context (before detaching)
        let fileURL = cacheFileURL(for: key)
        let shouldCleanup: Bool
        stateLock.lock()
        if let lastCleanup = lastCleanupDate {
            shouldCleanup = Date().timeIntervalSince(lastCleanup) > 60 * 60 * 4
        } else {
            shouldCleanup = true
        }
        if shouldCleanup {
            lastCleanupDate = Date()
        }
        stateLock.unlock()
        
        let serverDir = currentServerCacheDirectory
        
        // Store on Disk
        Task.detached(priority: .background) {
            try? data.write(to: fileURL)
            
            if shouldCleanup {
                Self.performCleanup(at: serverDir)
            }
        }
    }
    
    nonisolated private static func performCleanup(at serverDir: URL) {
        let fileManager = FileManager.default
        let sevenDays: TimeInterval = 60 * 60 * 24 * 7

        guard let files = try? fileManager.contentsOfDirectory(at: serverDir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }

        for file in files {
            if let attrs = try? file.resourceValues(forKeys: [.contentModificationDateKey]),
               let date = attrs.contentModificationDate,
               Date().timeIntervalSince(date) > sevenDays {
                try? fileManager.removeItem(at: file)
            }
        }
        AppLog.debug("清理: Disk cleanup completed for \(serverDir.lastPathComponent)")
    }
    
    func data(forKey key: NSURL) -> Data? {
        let fileURL = cacheFileURL(for: key)
        if fileManager.fileExists(atPath: fileURL.path) {
            return try? Data(contentsOf: fileURL)
        }
        return nil
    }
    
    
    func clearCache() {
        memoryCache.removeAllObjects()
        resetServerCachePath()
        try? fileManager.removeItem(at: baseDiskCacheDirectory)
        createBaseDiskCacheDirectory()
    }
    
    func clearCurrentServerCache() {
        let dir = currentServerCacheDirectory
        memoryCache.removeAllObjects()
        try? fileManager.removeItem(at: dir)
        resetServerCachePath()
    }

    func clearCache(forServerID serverID: UUID) {
        let dir = baseDiskCacheDirectory.appendingPathComponent(serverID.uuidString)
        try? fileManager.removeItem(at: dir)
        stateLock.lock()
        let matches = _cachedServerCacheDirectory?.lastPathComponent == serverID.uuidString
        if matches {
            _cachedServerCacheDirectory = nil
        }
        stateLock.unlock()
        if matches {
            memoryCache.removeAllObjects()
        }
    }

    /// Drops memory and disk entries for this URL’s **stable** cache key (volatile query params stripped).
    func removeObject(forKey key: NSURL) {
        let stableKey = stableMemoryCacheKey(for: key)
        memoryCache.removeObject(forKey: stableKey)
        PerformerImageRevisions.shared.noteRemoved(cacheKey: stableKey.absoluteString ?? "")
        let fileURL = cacheFileURL(for: key)
        if fileManager.fileExists(atPath: fileURL.path) {
            try? fileManager.removeItem(at: fileURL)
        }
    }

    /// Every `width` query value the app asks for; an invalidation must drop each of them.
    /// `performerImageWidth` belongs here: without it a changed profile picture kept coming
    /// from the cache wherever the portrait is shown (Home rows, lists, the performer page),
    /// because the key ignores the `t` timestamp and the stale entry lived on for days.
    private static let performerThumbnailWidths = [200, 320, 640, performerImageWidth]

    private func invalidateURLStrings(_ urlStrings: [String]) {
        for urlString in urlStrings {
            guard let url = URL(string: urlString) else { continue }
            removeObject(forKey: url as NSURL)
        }
    }

    private func performerImageCacheURLVariants(for baseURLString: String) -> [String] {
        var variants = [baseURLString]
        for width in Self.performerThumbnailWidths {
            let separator = baseURLString.contains("?") ? "&" : "?"
            variants.append("\(baseURLString)\(separator)width=\(width)")
        }
        return variants
    }

    /// A performer's picture was replaced on the server (call once, before posting
    /// `PerformerImageUpdated`): a new revision for it, so no cache entry, running download or
    /// HTTP cache from before the change can show the old picture, then the cache entries dropped.
    func performerImageChanged(performerId: String, newImagePath: String?) {
        PerformerImageRevisions.shared.bump(performerId: performerId)
        invalidatePerformerProfileImage(performerId: performerId, newImagePath: newImagePath)
    }

    /// After a performer profile image mutation, drop cached `/performer/{id}/image` and the new image URL
    /// (including common `width=` variants) so views refetch instead of reusing stale or empty cache entries.
    func invalidatePerformerProfileImage(performerId: String, newImagePath: String?) {
        let config = ServerConfigManager.shared.activeConfig ?? ServerConfigManager.shared.loadConfig()
        guard let config, config.hasValidConfig else { return }
        let defaultURLString = "\(config.baseURL)/performer/\(performerId)/image"
        var toInvalidate = performerImageCacheURLVariants(for: defaultURLString)
        if let newImagePath {
            toInvalidate.append(contentsOf: performerImageCacheURLVariants(for: newImagePath))
        }
        invalidateURLStrings(toInvalidate)
    }

    /// After a tag image mutation, drop cached `/tag/{id}/image` variants.
    func invalidateTagImage(tagId: String, newImagePath: String? = nil) {
        let config = ServerConfigManager.shared.activeConfig ?? ServerConfigManager.shared.loadConfig()
        guard let config, config.hasValidConfig else { return }
        let defaultURLString = "\(config.baseURL)/tag/\(tagId)/image"
        var toInvalidate = performerImageCacheURLVariants(for: defaultURLString)
        if let newImagePath {
            toInvalidate.append(contentsOf: performerImageCacheURLVariants(for: newImagePath))
        }
        invalidateURLStrings(toInvalidate)
    }

    /// After a scene cover mutation, drop cached `/scene/{id}/screenshot` variants.
    func invalidateSceneCoverImage(sceneId: String, screenshotPath: String? = nil) {
        let config = ServerConfigManager.shared.activeConfig ?? ServerConfigManager.shared.loadConfig()
        guard let config, config.hasValidConfig else { return }
        var toInvalidate = performerImageCacheURLVariants(
            for: "\(config.baseURL)/scene/\(sceneId)/screenshot"
        )
        if let screenshotPath, !screenshotPath.isEmpty {
            toInvalidate.append(contentsOf: performerImageCacheURLVariants(for: screenshotPath))
        }
        invalidateURLStrings(toInvalidate)
    }

    /// Puts the app's own frame in place of a marker still the server has yet to generate,
    /// under every address the marker cards ask for. The width is part of the cache key, so
    /// `marker.thumbnailURL` (what the cards load) has to be among them.
    func storeMarkerStill(_ jpeg: Data, marker: SceneMarker, sceneId: String) {
        var urls: [URL] = []
        if let url = marker.thumbnailURL, !url.isFileURL { urls.append(url) }
        var paths = [marker.screenshot].compactMap { $0 }.filter { $0.hasPrefix("http") }
        if let config = ServerConfigManager.shared.activeConfig ?? ServerConfigManager.shared.loadConfig(),
           config.hasValidConfig {
            paths.append("\(config.baseURL)/scene/\(sceneId)/scene_marker/\(marker.id)/screenshot")
        }
        for path in paths {
            urls.append(contentsOf: [path, imageURLWithWidth(path, 640)].compactMap { URL(string: $0) })
        }
        var stored = Set<NSURL>()
        for url in urls where stored.insert(stableMemoryCacheKey(for: url as NSURL)).inserted {
            if let small = Self.downsampledForCache(jpeg, url: url) {
                setData(small.data, forKey: url as NSURL, decoded: small.image)
            } else {
                setData(jpeg, forKey: url as NSURL)
            }
        }
    }

    private func imageCost(_ image: UIImage) -> Int {
        if let cg = image.cgImage {
            return cg.bytesPerRow * cg.height
        }
        let scale = image.scale
        return Int(image.size.width * scale * image.size.height * scale * 4)
    }
}

// MARK: - Thumbnail download order

/// How urgent a picture is for the person looking at the screen.
enum ImageLoadPriority: Int {
    /// A small extra next to the main picture (the thumb strip under a set).
    case companion = 1
    /// The picture itself.
    case main = 2
}

/// Decides which image thumbnail is requested next. Stash makes them on request (up to a second
/// each on a large library), so with plain first-come-first-served the card on screen waited
/// behind the thumb strips of other sets and everything already scrolled past.
/// - What is on screen goes first, then the next pictures (`prefetch`), then the thumb strip,
///   then everything scrolled past. Stash only makes a few thumbnails at a time (cores / 4 + 1),
///   so a request already sent for a small thumb holds up a picture; hence the low limits.
/// - Of those, the newest are loaded first and only `backgroundLimit` are kept; the rest is
///   dropped (`CancellationError`) and asked for again when its card comes back.
@MainActor
final class ThumbnailDownloadQueue {
    static let shared = ThumbnailDownloadQueue()

    /// Requests at the same time, by rank (off screen, companion, upcoming, main): the less
    /// urgent ones leave slots free, so a card that scrolls in never finds all of them busy.
    private static let maxRunning = [1, 2, 3, 6]
    private static let upcomingRank = 2
    private static let mainRank = 3
    private static let backgroundLimit = 12

    private struct Waiter {
        let url: URL
        let continuation: CheckedContinuation<Void, Error>
    }

    private var waiting: [Waiter] = []
    private var running = 0
    private var startScheduled = false
    /// Who has the picture on screen right now, by URL.
    private var viewers: [URL: [ObjectIdentifier: ImageLoadPriority]] = [:]
    /// The pictures that scroll in next, nearest first.
    private var upcoming: [URL] = []

    /// Only `/image/<id>/thumbnail`: covers and portraits are stored files and answer at once.
    static func handles(_ url: URL) -> Bool {
        let parts = url.path.split(separator: "/")
        return parts.count >= 3 && parts.last == "thumbnail" && parts[parts.count - 3] == "image"
    }

    /// Returns when the request may start; every return needs one `release()`.
    func acquire(_ url: URL) async throws {
        try await withCheckedThrowingContinuation { continuation in
            waiting.append(Waiter(url: url, continuation: continuation))
            scheduleStart()
        }
    }

    /// A moment later: a new card asks for its thumb strip and its picture in any order and
    /// reports being on screen last, so starting at once would let the strip go first.
    private func scheduleStart() {
        guard !startScheduled else { return }
        startScheduled = true
        Task {
            try? await Task.sleep(for: .milliseconds(30))
            startScheduled = false
            startNext()
        }
    }

    func release() {
        running -= 1
        startNext()
    }

    func setViewer(_ viewer: ObjectIdentifier, of url: URL, priority: ImageLoadPriority?) {
        viewers[url, default: [:]][viewer] = priority
        if viewers[url]?.isEmpty == true { viewers[url] = nil }
        if !waiting.isEmpty { scheduleStart() }
    }

    func setUpcoming(_ urls: [URL]) {
        upcoming = urls
        if !waiting.isEmpty { scheduleStart() }
    }

    private func rank(_ url: URL) -> Int {
        let viewer = viewers[url]?.values.max { $0.rawValue < $1.rawValue }
        if viewer == .main { return Self.mainRank }
        if upcoming.contains(url) { return Self.upcomingRank }
        return viewer?.rawValue ?? 0
    }

    /// On screen: top to bottom as asked. Upcoming: the nearest. Off screen: the newest.
    private func nextIndex(of best: Int, in ranks: [Int]) -> Int? {
        switch best {
        case 0: return ranks.indices.last
        case Self.upcomingRank:
            for url in upcoming {
                if let index = ranks.indices.first(where: { ranks[$0] == best && waiting[$0].url == url }) { return index }
            }
            return ranks.firstIndex(of: best)
        default: return ranks.firstIndex(of: best)
        }
    }

    private func startNext() {
        while !waiting.isEmpty {
            let ranks = waiting.map { rank($0.url) }
            let best = ranks.max() ?? 0
            guard running < Self.maxRunning[best] else { break }
            guard let index = nextIndex(of: best, in: ranks) else { break }
            running += 1
            waiting.remove(at: index).continuation.resume()
        }
        let background = waiting.indices.filter { rank(waiting[$0].url) == 0 }
        for index in background.dropLast(Self.backgroundLimit).reversed() {
            waiting.remove(at: index).continuation.resume(throwing: CancellationError())
        }
    }
}

// MARK: - Image Loader

@MainActor
class ImageLoader: ObservableObject {
    @Published var image: Image?
    @Published var imageData: Data?
    @Published var isLoading = true
    @Published var error: Error?

    private var url: URL?
    private var fetchTask: Task<Void, Never>?
    private var imageRefreshObservers: [NSObjectProtocol] = []
    private let priority: ImageLoadPriority
    /// Counted: SwiftUI may report the new branch's appear before the old one's disappear.
    private var appearances = 0
    /// The queue dropped the request while the card was off screen; load again when it is back.
    private var wasDropped = false
    /// The picture is Stash's "Pending" one; `MarkerScreenshotReady` replaces it.
    private var showsMarkerPlaceholder = false

    /// One session for every loader. Each loader used to build its own, so every card opened
    /// a new connection (TLS handshake included) instead of reusing the server's.
    private static let sharedSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: config, delegate: StashTrustDelegate(), delegateQueue: nil)
    }()

    /// Downloads in flight by URL: two cards with the same scene (it is in two Home rows)
    /// share one request instead of loading the same original twice.
    private static var inFlight: [URL: Task<(data: Data, image: UIImage?), Error>] = [:]

    deinit {
        for observer in imageRefreshObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        fetchTask?.cancel()
    }

    init(url: URL?, priority: ImageLoadPriority = .main) {
        self.url = url
        self.priority = priority

        imageRefreshObservers = [
            NotificationCenter.default.addObserver(
                forName: NSNotification.Name("PerformerImageUpdated"),
                object: nil,
                queue: .main
            ) { [weak self] note in
                guard let self,
                      let performerId = note.userInfo?["performerId"] as? String else { return }
                let newImagePath = note.userInfo?["newImagePath"] as? String
                Task { @MainActor in
                    guard let u = self.url,
                          Self.shouldRefreshForPerformerImageUpdate(
                            currentURL: u,
                            performerId: performerId,
                            newImagePath: newImagePath
                          ) else { return }
                    // Reload this loader's own address past the cache. Swapping in the notified
                    // path dropped its width and signing, and a bad path left the image broken.
                    self.updateURL(u, force: true, bypassCache: true)
                }
            },
            NotificationCenter.default.addObserver(
                forName: NSNotification.Name("TagImageUpdated"),
                object: nil,
                queue: .main
            ) { [weak self] note in
                guard let self,
                      let tagId = note.userInfo?["tagId"] as? String else { return }
                let newImagePath = note.userInfo?["newImagePath"] as? String
                Task { @MainActor in
                    guard let u = self.url,
                          Self.shouldRefreshForTagImageUpdate(
                            currentURL: u,
                            tagId: tagId,
                            newImagePath: newImagePath
                          ) else { return }
                    if let newImagePath, let newURL = URL(string: newImagePath) {
                        self.updateURL(newURL, force: true, bypassCache: true)
                    } else {
                        self.updateURL(u, force: true, bypassCache: true)
                    }
                }
            },
            NotificationCenter.default.addObserver(
                forName: NSNotification.Name("SceneCoverUpdated"),
                object: nil,
                queue: .main
            ) { [weak self] note in
                guard let self,
                      let sceneId = note.userInfo?["sceneId"] as? String else { return }
                Task { @MainActor in
                    guard let u = self.url,
                          Self.shouldRefreshForSceneCoverUpdate(currentURL: u, sceneId: sceneId) else { return }
                    self.updateURL(u, force: true, bypassCache: true)
                }
            },
            NotificationCenter.default.addObserver(
                forName: NSNotification.Name("MarkerScreenshotReady"),
                object: nil,
                queue: .main
            ) { [weak self] note in
                guard let self,
                      let markerId = note.userInfo?["markerId"] as? String else { return }
                // Set when the marker got a new start: a picture of the old one goes too.
                let replacing = note.userInfo?["replacing"] as? MarkerPictureOrigin
                Task { @MainActor in
                    // Keeps the current picture until the still is there, and takes it from
                    // the cache when the app stored its own frame.
                    guard self.showsMarkerPlaceholder || replacing != nil,
                          let parts = self.url?.path.split(separator: "/"),
                          parts.count >= 2, parts[parts.count - 2] == markerId else { return }
                    self.loadImage(bypassCache: replacing == .server)
                }
            }
        ]

        // Synchronous memory cache check — avoids any loading flash for warm-cache hits
        if let url, let cachedUIImage = ImageCache.shared.memoryObject(forKey: url as NSURL) {
            self.image = Image(uiImage: cachedUIImage)
            self.isLoading = false
            // The raw bytes only tell GIFs and SVGs apart; read them off the main thread
            // (this used to be a synchronous disk read per card).
            Task { [weak self] in
                let data = await ImageCache.shared.loadDataIfNeededForDisplay(forKey: url as NSURL)
                if self?.url == url { self?.imageData = data }
            }
        } else {
            loadImage(bypassCache: false)
        }
    }

    /// True when this URL loads the Stash performer portrait for `performerId` (default path
    /// or query-suffixed variants), or a custom `image_path` that was just assigned to that performer.
    nonisolated private static func shouldRefreshForPerformerImageUpdate(
        currentURL: URL,
        performerId: String,
        newImagePath: String?
    ) -> Bool {
        if currentURL.path.contains("/performer/\(performerId)/") {
            return true
        }
        guard let newImagePath, let newURL = URL(string: newImagePath) else { return false }
        return currentURL.path == newURL.path
    }

    nonisolated private static func shouldRefreshForTagImageUpdate(
        currentURL: URL,
        tagId: String,
        newImagePath: String?
    ) -> Bool {
        if currentURL.path.contains("/tag/\(tagId)/") {
            return true
        }
        guard let newImagePath, let newURL = URL(string: newImagePath) else { return false }
        return currentURL.path == newURL.path
    }

    nonisolated private static func shouldRefreshForSceneCoverUpdate(
        currentURL: URL,
        sceneId: String
    ) -> Bool {
        let path = currentURL.path
        // The offline cover of a downloaded scene (`Downloads/<server>/<sceneID>/thumbnail.jpg`).
        if currentURL.isFileURL { return path.hasSuffix("/\(sceneId)/thumbnail.jpg") }
        if path.contains("/scene/\(sceneId)/screenshot") { return true }
        if path.contains("/scene/\(sceneId)/") && path.lowercased().contains("screenshot") { return true }
        return currentURL.absoluteString.contains(sceneId) && path.lowercased().contains("screenshot")
    }

    func viewAppeared() {
        appearances += 1
        guard appearances == 1 else { return }
        reportViewer(onScreen: true)
        if wasDropped { loadImage() }
    }

    func viewDisappeared() {
        appearances = max(0, appearances - 1)
        if appearances == 0 { reportViewer(onScreen: false) }
    }

    /// Tells the download queue whether this loader's picture is being looked at.
    private func reportViewer(onScreen: Bool) {
        guard let url, ThumbnailDownloadQueue.handles(url) else { return }
        ThumbnailDownloadQueue.shared.setViewer(ObjectIdentifier(self), of: url, priority: onScreen ? priority : nil)
    }

    func updateURL(_ newURL: URL?, force: Bool = false, bypassCache: Bool = false) {
        if !force {
            guard newURL != self.url else { return }
        }
        
        fetchTask?.cancel()
        reportViewer(onScreen: false)
        self.url = newURL
        if appearances > 0 { reportViewer(onScreen: true) }
        self.image = nil
        self.error = nil
        self.isLoading = true
        loadImage(bypassCache: bypassCache || force)
    }

    private func loadImage(bypassCache: Bool = false) {
        guard let url = url else {
            self.error = CustomAsyncImageError.noURL
            self.isLoading = false
            return
        }

        wasDropped = false
        showsMarkerPlaceholder = false
        fetchTask?.cancel()
        fetchTask = Task {
            // Check cancellation
            if Task.isCancelled { return }

            // After profile/tag/cover mutations, skip stale memory/disk entries even if
            // invalidation raced or missed a signed-URL variant.
            if !bypassCache,
               let cachedUIImage = await ImageCache.shared.loadObject(forKey: url as NSURL) {
                if Task.isCancelled { return }
                self.imageData = await ImageCache.shared.loadDataIfNeededForDisplay(forKey: url as NSURL)
                self.image = Image(uiImage: cachedUIImage)
                self.isLoading = false
                return
            }
            
            do {
                let loaded = try await Self.sharedDownload(url)
                if Task.isCancelled { return }

                self.imageData = loaded.data
                self.showsMarkerPlaceholder = ImageCache.isMarkerPlaceholder(loaded.data, url: url)
                if let uiImage = loaded.image {
                    self.image = Image(uiImage: uiImage)
                } else {
                    self.error = CustomAsyncImageError.invalidImageData
                }
                self.isLoading = false
            } catch {
                if Task.isCancelled { return }
                if error is CancellationError {
                    // Dropped from the queue, not failed: stays "loading" until it is asked again.
                    self.wasDropped = true
                    if self.appearances > 0 { self.loadImage() }
                    return
                }
                self.error = error
                self.isLoading = false
            }
        }
    }

    /// The image for `url` from the cache, else downloaded (shared with any card loading it).
    static func uiImage(for url: URL) async -> UIImage? {
        if let cached = await ImageCache.shared.loadObject(forKey: url as NSURL) { return cached }
        // The caller waits for it, so the queue must not drop it.
        let caller = NSObject()
        let queued = ThumbnailDownloadQueue.handles(url)
        if queued { ThumbnailDownloadQueue.shared.setViewer(ObjectIdentifier(caller), of: url, priority: .companion) }
        defer {
            if queued { ThumbnailDownloadQueue.shared.setViewer(ObjectIdentifier(caller), of: url, priority: nil) }
        }
        return try? await sharedDownload(url).image
    }

    /// Loads images that are about to scroll in into the cache, so the server's time for a
    /// thumbnail is spent before the card shows. Skips what is cached or already loading.
    /// Pass the nearest first; each call replaces what counts as upcoming.
    static func prefetch(_ urls: [URL]) {
        ThumbnailDownloadQueue.shared.setUpcoming(urls.filter(ThumbnailDownloadQueue.handles))
        for url in urls.reversed() where inFlight[PerformerImageRevisions.shared.busted(url)] == nil
            && ImageCache.shared.memoryObject(forKey: url as NSURL) == nil {
            Task {
                if await ImageCache.shared.loadObject(forKey: url as NSURL) != nil { return }
                _ = try? await sharedDownload(url)
            }
        }
    }

    /// Download, shrink (`downsampledForCache`), decode and cache — once per URL even when
    /// several loaders ask at the same time.
    private static func sharedDownload(_ url: URL) async throws -> (data: Data, image: UIImage?) {
        // A changed performer picture: the request carries its revision (`bust=`), so loaders
        // starting after the change neither join a download of the old picture nor get it from
        // an HTTP cache on the way. Keyed by that request, a download from before the change
        // keeps running for whoever waits on it, but never lands in the cache.
        let revisions = PerformerImageRevisions.shared
        let revision = revisions.revision(for: url)
        let requestURL = revisions.busted(url)
        if let running = Self.inFlight[requestURL] {
            return try await running.value
        }
        let raw = Task { () throws -> Data in
            guard ThumbnailDownloadQueue.handles(url) else { return try await Self.loadImage(from: requestURL) }
            try await ThumbnailDownloadQueue.shared.acquire(url)
            defer { ThumbnailDownloadQueue.shared.release() }
            return try await Self.loadImage(from: requestURL)
        }
        let task = Task { () throws -> (data: Data, image: UIImage?) in
            let data = try await raw.value
            let prepared = await Task.detached(priority: .userInitiated) { () -> (data: Data, image: UIImage?) in
                if let small = ImageCache.downsampledForCache(data, url: url) {
                    return (small.data, small.image.preparingForDisplayIfAvailable())
                }
                return (data, ImageCache.decodedForDisplay(data))
            }.value
            if let image = prepared.image, revisions.revision(for: url) == revision,
               !ImageCache.isMarkerPlaceholder(data, url: url) {
                ImageCache.shared.setData(prepared.data, forKey: url as NSURL, decoded: image)
            }
            return prepared
        }
        Self.inFlight[requestURL] = task
        defer { Self.inFlight[requestURL] = nil }
        return try await task.value
    }

    private static func loadImage(from url: URL) async throws -> Data {
        let authenticatedURL = signedURL(url) ?? url
        var request = URLRequest(url: authenticatedURL)
        // Short for a fast failure; a thumbnail Stash still has to make may take longer, and
        // giving up makes it start over.
        request.timeoutInterval = ThumbnailDownloadQueue.handles(url) ? 25 : 10
        request.cachePolicy = .reloadIgnoringLocalCacheData // Force check with server if not in own cache

        // ApiKey plus the server's custom headers (SSO / reverse proxy).
        for (name, value) in ServerConfigManager.shared.activeConfig?.requestHeaders(for: authenticatedURL) ?? [:] {
            request.setValue(value, forHTTPHeaderField: name)
        }

        do {
            let (data, response) = try await sharedSession.data(for: request)
            
            if let httpResponse = response as? HTTPURLResponse,
               !(200...299).contains(httpResponse.statusCode) {
                AppLog.error("❌ ImageLoader Error: HTTP \(httpResponse.statusCode) for \(url)")
                // Check for specific server errors
                if httpResponse.statusCode == 401 || httpResponse.statusCode == 403 {
                     // Auth error?
                }
                throw CustomAsyncImageError.serverError(statusCode: httpResponse.statusCode)
            }
            
            return data
        } catch {
            AppLog.error("❌ ImageLoader Network Error: \(error.localizedDescription) for \(url)")
            // Re-throw NSURLErrorDomain errors (like cannotConnectToHost)
            // so they can be identified as connection issues
            throw error
        }
    }
}

// MARK: - Custom Async Image View

enum CustomAsyncImageError: LocalizedError {
    case noURL
    case invalidImageData
    case serverError(statusCode: Int)
    
    var errorDescription: String? {
        switch self {
        case .noURL: return tr("empty_url_provided")
        case .invalidImageData: return tr("invalid_image_data")
        case .serverError(let statusCode): return tr("server_returned_error_arg", statusCode)
        }
    }
}

struct CustomAsyncImage<Content: View>: View {
    let url: URL?
    @ViewBuilder let content: (ImageLoader) -> Content

    @StateObject private var loader: ImageLoader
    @ObservedObject private var configManager = ServerConfigManager.shared

    init(url: URL?, priority: ImageLoadPriority = .main, @ViewBuilder content: @escaping (ImageLoader) -> Content) {
        self.url = url
        self.content = content
        self._loader = StateObject(wrappedValue: ImageLoader(url: url, priority: priority))
    }

    var body: some View {
        content(loader)
            .onAppear { loader.viewAppeared() }
            .onDisappear { loader.viewDisappeared() }
            .onChange(of: url) { _, newValue in
                loader.updateURL(newValue)
            }
            .onChange(of: configManager.activeConfig?.id) { _, _ in
                loader.updateURL(url, force: true)
            }
    }
}
