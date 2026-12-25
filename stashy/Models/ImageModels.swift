//
//  ImageModels.swift
//  stashy
//

import SwiftUI
import Combine

struct ImageFile: Codable, Equatable {
    let path: String
    let height: Int?
    let width: Int?
    let duration: Double?
    let basename: String?
}

struct ImageGallery: Codable, Identifiable, Equatable {
    let id: String
    let title: String?
}

// MARK: - Images Models
struct GalleryImagesResponse: Codable {
    let data: GalleryImagesData?
}

struct GalleryImagesData: Codable {
    let findImages: FindImagesResult
}

struct FindImagesResult: Codable {
    let count: Int
    let images: [StashImage]
}

/// `findImagesList`: asks for no total, which Stash would have to count over the whole library.
struct ImagesListResponse: Codable {
    let data: ListData?

    struct ListData: Codable {
        let findImages: Page
    }

    struct Page: Codable {
        let images: [StashImage]
    }
}

extension StashImage {
    /// File types of Feeds › Pics.
    static func stillExtensions(includeGifs: Bool) -> [String] {
        ["jpg", "jpeg", "png", "webp"] + (includeGifs ? ["gif"] : [])
    }

    /// One of the files has such an extension (same rule as the server's path filter).
    func hasFile(withExtensions extensions: [String]) -> Bool {
        (visual_files ?? []).contains { extensions.contains(($0.path as NSString).pathExtension.lowercased()) }
    }

    /// Posted after the performer editor saved an image; every `StashDBViewModel` patches
    /// its image lists (`patchImagePerformersInLists`).
    static let performersUpdatedNotification = Notification.Name("ImagePerformersUpdated")

    static func postPerformersUpdated(imageId: String, performers: [GalleryPerformer]) {
        NotificationCenter.default.post(
            name: performersUpdatedNotification,
            object: nil,
            userInfo: ["imageId": imageId, "performers": performers]
        )
    }
}

struct StashImage: Codable, Identifiable, Equatable {
    let id: String
    let title: String?
    let rating100: Int?
    let o_counter: Int?
    let organized: Bool?
    let date: String?
    let createdAt: String?
    let updatedAt: String?
    let paths: ImagePaths?
    // let files: [ImageFile]?
    let visual_files: [ImageFile]?
    var performers: [GalleryPerformer]?
    let studio: GalleryStudio?
    let galleries: [ImageGallery]?
    let tags: [Tag]?
    
    enum CodingKeys: String, CodingKey {
        case id, title, rating100, o_counter, organized, date, paths, performers, studio, galleries, visual_files, tags
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
    
    var isVideo: Bool {
        let videoExtensions = ["MP4", "MOV", "M4V", "WEBM", "MKV"]
        if let ext = fileExtension?.uppercased() {
             return videoExtensions.contains(ext)
        }
        return false
    }

    /// Pixel size from the primary visual file, when known.
    var pixelSize: CGSize? {
        guard let w = visual_files?.first?.width, let h = visual_files?.first?.height,
              w > 0, h > 0 else { return nil }
        return CGSize(width: w, height: h)
    }

    /// 1/row Images feed card aspect (width ÷ height):
    /// square → 1:1, portrait (incl. portrait video) → 9:12, landscape → native ratio.
    var oneColumnFeedAspectRatio: CGFloat {
        guard let size = pixelSize else { return 1 }
        if size.width > size.height {
            return size.width / size.height
        }
        if size.height > size.width {
            return 9.0 / 12.0
        }
        return 1
    }

    var isAnimated: Bool {
        if let ext = fileExtension?.uppercased() {
            return ext == "GIF" || ext == "WEBP"
        }
        return false
    }
    
    @available(*, deprecated, message: "Use isAnimated instead to support both GIF and WebP")
    var isGIF: Bool {
        return isAnimated
    }

    var fileExtension: String? {
        if let basename = visual_files?.first?.basename, !basename.isEmpty {
            let ext = (basename as NSString).pathExtension
            if !ext.isEmpty { return ext.uppercased() }
        }

        // Primary: Use 'visual_files' array if available
        if let path = visual_files?.first?.path {
            let ext = URL(fileURLWithPath: path).pathExtension
            if !ext.isEmpty { return ext.uppercased() }
        }
        
        // Fallback: Use 'paths.image'
        if let imagePath = paths?.image {
            let cleanPath = imagePath.components(separatedBy: "?").first ?? imagePath
            let ext = URL(fileURLWithPath: cleanPath).pathExtension
            if !ext.isEmpty { return ext.uppercased() }
        }
        
        return nil
    }

    #if !os(tvOS)
    /// Title stored for a downloaded image: the title, else the file name without extension.
    var downloadTitle: String? {
        DownloadedGalleryImage.fileTitle(
            title: title,
            basename: visual_files?.first?.basename,
            path: visual_files?.first?.path
        )
    }
    #endif

    var isGifFile: Bool {
        if fileExtension?.uppercased() == "GIF" { return true }
        let candidates = [
            visual_files?.first?.basename,
            visual_files?.first?.path,
            paths?.image,
            paths?.preview,
            paths?.thumbnail,
            title
        ].compactMap { $0 }
        return candidates.contains { candidate in
            let base = (candidate.components(separatedBy: "?").first ?? candidate).lowercased()
            return base.hasSuffix(".gif")
        }
    }
    
    var formattedDate: String {
        guard let dateString = date else { return "" }
        return dateString
    }
    
    func withRating(_ rating: Int?) -> StashImage {
        return StashImage(
            id: id,
            title: title,
            rating100: rating,
            o_counter: o_counter,
            organized: organized,
            date: date,
            createdAt: createdAt,
            updatedAt: updatedAt,
            paths: paths,
            visual_files: visual_files,
            performers: performers,
            studio: studio,
            galleries: galleries,
            tags: tags
        )
    }

    func withTags(_ newTags: [Tag]) -> StashImage {
        return StashImage(
            id: id,
            title: title,
            rating100: rating100,
            o_counter: o_counter,
            organized: organized,
            date: date,
            createdAt: createdAt,
            updatedAt: updatedAt,
            paths: paths,
            visual_files: visual_files,
            performers: performers,
            studio: studio,
            galleries: galleries,
            tags: newTags
        )
    }

    func withOCounter(_ count: Int?) -> StashImage {
        return StashImage(
            id: id,
            title: title,
            rating100: rating100,
            o_counter: count,
            organized: organized,
            date: date,
            createdAt: createdAt,
            updatedAt: updatedAt,
            paths: paths,
            visual_files: visual_files,
            performers: performers,
            studio: studio,
            galleries: galleries,
            tags: tags
        )
    }

    var thumbnailURL: URL? {
        guard let config = ServerConfigManager.shared.loadConfig() else { return nil }
        guard let thumbnailPath = paths?.thumbnail else { return nil }
        
        let separator = thumbnailPath.contains("?") ? "&" : "?"
        let optimizedPath = "\(thumbnailPath)\(separator)width=640"
        
        if optimizedPath.starts(with: "http://") || optimizedPath.starts(with: "https://") {
            return signedURL(URL(string: optimizedPath))
        } else {
            return signedURL(URL(string: config.baseURL + optimizedPath))
        }
    }
    
    var previewURL: URL? {
        guard let config = ServerConfigManager.shared.loadConfig() else { return nil }
        guard let previewPath = paths?.preview else { return nil }
        
        if previewPath.starts(with: "http://") || previewPath.starts(with: "https://") {
            return signedURL(URL(string: previewPath))
        } else {
            return signedURL(URL(string: config.baseURL + previewPath))
        }
    }
    
    var imageURL: URL? {
        guard let config = ServerConfigManager.shared.loadConfig() else { return nil }
        guard let imagePath = paths?.image else { return nil }
        
        if imagePath.starts(with: "http://") || imagePath.starts(with: "https://") {
            return signedURL(URL(string: imagePath))
        } else {
            return signedURL(URL(string: config.baseURL + imagePath)!)
        }
    }
    
    var displayFilename: String {
        // Try title first
        if let title = title, !title.isEmpty {
            return title
        }
        // Fallback to filename from image path
        if let imagePath = paths?.image {
            // Strip query parameters for display (e.g. image?t=timestamp -> image)
            let cleanPath = imagePath.components(separatedBy: "?").first ?? imagePath
            return URL(fileURLWithPath: cleanPath).lastPathComponent
        }
        // Last resort: use ID
        return tr("image_arg", id.prefix(8))
    }
}

extension StashImage {
    /// Titel für die Anzeige — fällt auf den Dateinamen zurück, analog zu
    /// `Scene.displayTitle`. Viele Bilder in Stash haben keinen gesetzten Titel.
    var displayTitle: String? {
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        if let basename = visual_files?.first?.basename?.trimmingCharacters(in: .whitespacesAndNewlines),
           !basename.isEmpty {
            return basename
        }
        guard let path = visual_files?.first?.path ?? paths?.image else { return nil }
        let clean = path.components(separatedBy: "?").first ?? path
        let name = URL(fileURLWithPath: clean).lastPathComponent
        return name.isEmpty ? nil : name
    }

    /// Bis zu drei Performer-Namen, kommagetrennt.
    var performerSummary: String? {
        guard let performers, !performers.isEmpty else { return nil }
        return performers.prefix(3).map(\.name).joined(separator: ", ")
    }

    /// Kurzform für eine Karten-Pille: erster Name, weitere als „+N".
    /// Eine kommagetrennte Liste würde auf einer 300pt-Karte mitten im zweiten
    /// Namen abgeschnitten.
    var performerPillText: String? {
        guard let performers, let first = performers.first else { return nil }
        let extra = performers.count - 1
        return extra > 0 ? "\(first.name) +\(extra)" : first.name
    }
}

struct ImagePaths: Codable, Equatable {
    let thumbnail: String?
    let preview: String?
    let image: String?
}
