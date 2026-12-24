//
//  AppColors.swift
//  stashy
//

import SwiftUI
import Combine

// MARK: - App Colors

extension Color {
    static let appAccent = Color(red: 0x64/255.0, green: 0x4C/255.0, blue: 0x3D/255.0)
    /// Default accent on a fresh install (matches the Gray preset).
    static let appDefaultTint = Color.gray

    /// Label colour for anything drawn on a fill of the accent colour. White on the default
    /// gray is only 3.3:1, and people can pick any tint, so it follows the tint's luminance.
    static var onAppTint: Color { AppearanceManager.shared.onTintColor }

    static func appBackground(for theme: AppTheme) -> Color {
        #if os(tvOS)
        switch theme {
        case .dark:
            return Color(hex: "#000000")
        default:
            return Color(hex: "#161E2B")
        }
        #else
        switch theme {
        case .darkBlue:
            return Color(hex: "#1E293B")
        default:
            return Color(UIColor.systemGroupedBackground)
        }
        #endif
    }

    static var appBackground: Color {
        appBackground(for: AppearanceManager.shared.currentTheme)
    }

    static func secondaryAppBackground(for theme: AppTheme) -> Color {
        #if os(tvOS)
        switch theme {
        case .dark:
            return Color(hex: "#1C1C1E")
        default:
            return Color(UIColor.separator).opacity(0.15)
        }
        #else
        switch theme {
        case .darkBlue:
            return Color(hex: "#334155")
        default:
            return Color(UIColor.secondarySystemGroupedBackground)
        }
        #endif
    }

    static var secondaryAppBackground: Color {
        secondaryAppBackground(for: AppearanceManager.shared.currentTheme)
    }

    static func pillAccent(for theme: AppTheme) -> Color {
        #if os(tvOS)
        return .primary
        #else
        switch theme {
        case .darkBlue:
            return .white.opacity(0.9)
        default:
            return AppearanceManager.shared.tintColor
        }
        #endif
    }

    static var pillAccent: Color {
        pillAccent(for: AppearanceManager.shared.currentTheme)
    }

    /// Logo / image block of studio and tag cards — one step lighter than the card body so
    /// the block reads as its own area instead of blending into the background.
    static func studioHeaderGray(for theme: AppTheme) -> Color {
        theme == .darkBlue ? Color(hex: "#2A3A52") : Color(red: 58/255.0, green: 58/255.0, blue: 60/255.0)
    }

    static var studioHeaderGray: Color {
        studioHeaderGray(for: AppearanceManager.shared.currentTheme)
    }

    init(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let a, r, g, b: UInt64
        switch hex.count {
        case 3: // RGB (12-bit)
            (a, r, g, b) = (255, (int >> 8) * 17, (int >> 4 & 0xF) * 17, (int & 0xF) * 17)
        case 6: // RGB (24-bit)
            (a, r, g, b) = (255, int >> 16, int >> 8 & 0xFF, int & 0xFF)
        case 8: // ARGB (32-bit)
            (a, r, g, b) = (int >> 24, int >> 16 & 0xFF, int >> 8 & 0xFF, int & 0xFF)
        default:
            (a, r, g, b) = (1, 1, 1, 0)
        }

        self.init(
            .sRGB,
            red: Double(r) / 255,
            green: Double(g) / 255,
            blue:  Double(b) / 255,
            opacity: Double(a) / 255
        )
    }
}
