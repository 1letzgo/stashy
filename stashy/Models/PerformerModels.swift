//
//  PerformerModels.swift
//  stashy
//

import Foundation

// MARK: - Performers Models
struct PerformersResponse: Codable {
    let data: PerformersData?
}

struct PerformersData: Codable {
    let findPerformers: FindPerformersResult
}

struct FindPerformersResult: Codable {
    let count: Int
    let performers: [Performer]
}

struct FindPerformersByIdsResult: Codable {
    let performers: [Performer]
}

struct PerformersByIdsResponse: Codable {
    let data: PerformersByIdsData?
}

struct PerformersByIdsData: Codable {
    let findPerformers: FindPerformersByIdsResult
}

struct Performer: Codable, Identifiable, Equatable {
    var sceneCountDisplay: Int { sceneCount }
    var details: String? { nil } // Performers don't have a large details text in the same way
    let id: String
    var name: String
    var disambiguation: String?
    var birthdate: String?
    var country: String?
    var imagePath: String?
    let sceneCount: Int
    var imageCount: Int? = nil
    let galleryCount: Int?
    var gender: String?
    var ethnicity: String?
    var height: Int? // height_cm
    var weight: Int?
    var measurements: String?
    var fakeTits: String?
    var penis_length: Double?
    var careerLength: String?
    var tattoos: String?
    var piercings: String?
    var aliasList: [String]?
    let favorite: Bool?
    var rating100: Int?
    let createdAt: String?
    let updatedAt: String?
    let oCounter: Int?
    
    enum CodingKeys: String, CodingKey {
        case id, name, disambiguation, birthdate, country, gender, ethnicity, weight, measurements, tattoos, piercings, favorite, rating100
        case oCounter = "o_counter"
        case imagePath = "image_path"
        case sceneCount = "scene_count"
        case imageCount = "image_count"
        case galleryCount = "gallery_count"
        case height = "height_cm"
        case fakeTits = "fake_tits"
        case penis_length
        case careerLength = "career_length"
        case aliasList = "alias_list"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
    
    // Computed property for thumbnail URL
    var thumbnailURL: URL? {
        if let path = imagePath, (path.starts(with: "http://") || path.starts(with: "https://")) {
            return signedURL(URL(string: imageURLWithWidth(path, performerImageWidth)))
        }

        guard let config = ServerConfigManager.shared.loadConfig() else {
            return nil
        }

        let thumbnailURLString = "\(config.baseURL)/performer/\(id)/image"
        return signedURL(URL(string: imageURLWithWidth(thumbnailURLString, performerImageWidth)))
    }

    func withOCounter(_ newOCounter: Int?) -> Performer {
        Performer(
            id: id,
            name: name,
            disambiguation: disambiguation,
            birthdate: birthdate,
            country: country,
            imagePath: imagePath,
            sceneCount: sceneCount,
            imageCount: imageCount,
            galleryCount: galleryCount,
            gender: gender,
            ethnicity: ethnicity,
            height: height,
            weight: weight,
            measurements: measurements,
            fakeTits: fakeTits,
            penis_length: penis_length,
            careerLength: careerLength,
            tattoos: tattoos,
            piercings: piercings,
            aliasList: aliasList,
            favorite: favorite,
            rating100: rating100,
            createdAt: createdAt,
            updatedAt: updatedAt,
            oCounter: newOCounter
        )
    }
}

nonisolated func imageURLWithWidth(_ urlString: String, _ width: Int) -> String {
    if urlString.range(of: "[?&]width=", options: .regularExpression) != nil { return urlString }
    let separator = urlString.contains("?") ? "&" : "?"
    return "\(urlString)\(separator)width=\(width)"
}

/// Performer portraits double as the performer page's header, so they keep more pixels.
let performerImageWidth = 1000
