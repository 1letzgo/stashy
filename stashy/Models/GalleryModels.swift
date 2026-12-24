//
//  GalleryModels.swift
//  stashy
//

import Foundation

// MARK: - Galleries Models
struct GalleriesResponse: Codable {
    let data: GalleriesData?
}

struct GalleriesData: Codable {
    let findGalleries: FindGalleriesResult
}

struct FindGalleriesResult: Codable {
    let count: Int
    let galleries: [Gallery]
}

struct Gallery: Codable, Identifiable, Equatable {
    let id: String
    var title: String
    var date: String?
    var details: String?
    let imageCount: Int?
    var rating100: Int? = nil
    let organized: Bool?
    let createdAt: String?
    let updatedAt: String?
    var studio: GalleryStudio?
    var performers: [GalleryPerformer]?
    var cover: GalleryCover?
    /// nil = not fetched (a stub, or a gallery from a query without tags).
    var tags: [Tag.TagRef]? = nil

    enum CodingKeys: String, CodingKey {
        case id, title, date, details, imageCount = "image_count", rating100, organized, createdAt = "created_at", updatedAt = "updated_at", studio, performers, cover, tags
    }
    var thumbnailURL: URL? {
        guard let config = ServerConfigManager.shared.loadConfig() else { return nil }
        
        if let thumbnailPath = cover?.paths.thumbnail {
            var path = thumbnailPath
            let separator = path.contains("?") ? "&" : "?"
            path = "\(path)\(separator)width=640"
            
            if let updated = updatedAt {
                path = "\(path)&t=\(updated.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? updated)"
            }
            
            // Check if the path is already an absolute URL
            if path.starts(with: "http://") || path.starts(with: "https://") {
                return signedURL(URL(string: path))
            } else {
                // Relative path, prepend baseURL
                return signedURL(URL(string: config.baseURL + path))
            }
        }
        
        // Fallback when cover wasn't loaded (e.g. stub Gallery from image→gallery navigation).
        var fallbackPath = "\(config.baseURL)/gallery/\(id)/cover"
        if let updated = updatedAt {
            let separator = fallbackPath.contains("?") ? "&" : "?"
            fallbackPath = "\(fallbackPath)\(separator)t=\(updated.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? updated)"
        }
        return signedURL(URL(string: fallbackPath))
    }
    
    var coverURL: URL? {
        thumbnailURL
    }
    
    var displayName: String {
        if !title.isEmpty { return title }
        return tr("untitled_gallery")
    }
}

struct GalleryStudio: Codable, Equatable {
    let id: String
    let name: String
    var image_path: String? = nil
    var updated_at: String? = nil

    /// Same shape the scene detail Studio card consumes.
    func toSceneStudio() -> SceneStudio {
        SceneStudio(id: id, name: name, updatedAt: updated_at, imagePath: image_path)
    }
}

struct GalleryPerformer: Codable, Identifiable, Equatable, Hashable {
    let id: String
    let name: String
    var image_path: String?
    var birthdate: String? = nil
    var updated_at: String? = nil

    /// Same shape the scene detail Performers card consumes.
    func toScenePerformer() -> ScenePerformer {
        ScenePerformer(id: id, name: name, birthdate: birthdate, sceneCount: 0, galleryCount: 0,
                       oCounter: 0, updatedAt: updated_at)
    }

    func toPerformer() -> Performer {
        Performer(id: id, name: name, disambiguation: nil, birthdate: nil, country: nil,
                  imagePath: image_path, sceneCount: 0, galleryCount: nil, gender: nil,
                  ethnicity: nil, height: nil, weight: nil, measurements: nil, fakeTits: nil,
                  penis_length: nil, careerLength: nil, tattoos: nil, piercings: nil, aliasList: nil, favorite: nil,
                  rating100: nil, createdAt: nil, updatedAt: nil, oCounter: nil)
    }

    var thumbnailURL: URL? {
        if let path = image_path, !path.isEmpty,
           let config = ServerConfigManager.shared.loadConfig() {
            let separator = path.contains("?") ? "&" : "?"
            let sized = "\(path)\(separator)width=200"
            if sized.starts(with: "http://") || sized.starts(with: "https://") {
                return signedURL(URL(string: sized))
            }
            return signedURL(URL(string: config.baseURL + sized))
        }
        // Fallback when GraphQL omitted image_path (same endpoint as ScenePerformer).
        guard let config = ServerConfigManager.shared.loadConfig() else { return nil }
        return signedURL(URL(string: "\(config.baseURL)/performer/\(id)/image"))
    }
}

// struct GalleryFile: Codable {
//     let `extension`: String?
// }

struct GalleryCover: Codable, Equatable {
    let id: String
    let paths: GalleryCoverPaths
}

struct GalleryCoverPaths: Codable, Equatable {
    let thumbnail: String?
    let preview: String?
    let image: String?
}
