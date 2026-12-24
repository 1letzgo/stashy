//
//  Funscript.swift
//  stashy
//

import Foundation

#if !os(tvOS)
// MARK: - Funscript Models

struct Funscript: Codable {
    let actions: [FunscriptAction]?
    let inverted: Bool?
    let range: Int?
    let version: String?
}

struct FunscriptAction: Codable {
    let at: Int // Time in milliseconds
    let pos: Int // Position 0-100
}
#endif
