//
//  SharedUtilities.swift
//  stashy
//
//  Created by Daniel Goletz on 13.01.26.
//

import Foundation
import AVFoundation
import ImageIO
#if canImport(UIKit)
import UIKit
#endif

/// Protocol for types that provide a user-facing display name (used by tvOS sort picker)
protocol DisplayNameProvider {
    var displayName: String { get }
}
#if !os(tvOS)
import WebKit
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif
#endif
import StoreKit

// MARK: - Logging

/// `nonisolated`, weil das Target mit `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`
/// baut — ohne das wäre Logging aus Actor-/nonisolated-Kontexten in Swift 6 ein Fehler.
nonisolated enum AppLog {
    static func debug(_ message: @autoclosure () -> String) {
        #if DEBUG
        print(message())
        #endif
    }

    static func error(_ message: @autoclosure () -> String) {
        #if DEBUG
        print("❌ " + message())
        #endif
    }

    /// Never log full secrets — only a fixed-length, non-reversible marker.
    static func redacted(_ secret: String?, label: String = "") -> String {
        guard let secret, !secret.isEmpty else { return "\(label)<empty>" }
        return "\(label)<red:\(secret.count) chars>"
    }
}

/// Sleep that reports task cancellation instead of swallowing it.
/// Returns `true` when the enclosing task was cancelled and the caller should unwind.
@discardableResult
func cancellableSleep(nanoseconds: UInt64) async -> Bool {
    do {
        try await Task.sleep(nanoseconds: nanoseconds)
        return false
    } catch {
        return true
    }
}

// MARK: - Shared Enums

/// Builds the Stash `birthdate` filter dict for performer age-range chips.
enum PerformerAgeFilterSupport {
    static func birthdateFilter(for ageRange: String) -> [String: Any]? {
        let cal = Calendar.current
        let now = Date()
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"

        func iso(yearsAgo: Int) -> String {
            fmt.string(from: cal.date(byAdding: .year, value: -yearsAgo, to: now) ?? now)
        }

        switch ageRange {
        case "18-21": return ["value": iso(yearsAgo: 21), "value2": iso(yearsAgo: 18), "modifier": "BETWEEN"]
        case "22-26": return ["value": iso(yearsAgo: 26), "value2": iso(yearsAgo: 22), "modifier": "BETWEEN"]
        case "26-30": return ["value": iso(yearsAgo: 30), "value2": iso(yearsAgo: 26), "modifier": "BETWEEN"]
        case "30+": return ["value": iso(yearsAgo: 30), "modifier": "LESS_THAN"]
        default: return nil
        }
    }
}

enum PerformerBadgeType {
    case sceneCount
    case imageCount
    case galleryCount
    case oCount
    case rating

    /// Count badge driven by the active Performers list sort.
    static func forSort(_ sort: StashDBViewModel.PerformerSortOption) -> PerformerBadgeType {
        switch sort {
        case .sceneCountAsc, .sceneCountDesc: return .sceneCount
        case .imageCountAsc, .imageCountDesc: return .imageCount
        case .galleryCountAsc, .galleryCountDesc: return .galleryCount
        case .oCountAsc, .oCountDesc: return .oCount
        case .ratingAsc, .ratingDesc: return .rating
        default: return .sceneCount
        }
    }

    func icon(oCounterIcon: String) -> String {
        switch self {
        case .sceneCount: return "film"
        case .imageCount: return "photo"
        case .galleryCount: return "photo.stack"
        case .oCount: return oCounterIcon
        case .rating: return "star.fill"
        }
    }

    func value(for performer: Performer) -> Int {
        switch self {
        case .sceneCount: return performer.sceneCount
        case .imageCount: return performer.imageCount ?? 0
        case .galleryCount: return performer.galleryCount ?? 0
        case .oCount: return performer.oCounter ?? 0
        case .rating: return performer.rating100 ?? 0
        }
    }
}

/// The one count a studio, tag or group card shows top right: the count its list is sorted
/// by, the scene count for every other sort. A count the card does not know falls back to scenes.
enum CatalogCardBadge: Equatable {
    case scenes, images, galleries, performers, performersAll, markers, oCount, oCountAll, rating

    /// From a sort option's `sortField`.
    init(sortField: String) {
        switch sortField {
        case "images_count": self = .images
        case "galleries_count": self = .galleries
        case "performer_count", "performers_count": self = .performers
        case "performer_count_all": self = .performersAll
        case "scene_markers_count": self = .markers
        case "o_counter": self = .oCount
        case "o_counter_all": self = .oCountAll
        case "rating": self = .rating
        default: self = .scenes
        }
    }

    func icon(oCounterIcon: String) -> String {
        switch self {
        case .scenes: return "film"
        case .images: return "photo"
        case .galleries: return "photo.stack"
        case .performers, .performersAll: return "person.2"
        case .markers: return "bookmark"
        case .oCount, .oCountAll: return oCounterIcon
        case .rating: return "star.fill"
        }
    }

    /// VoiceOver value of `CatalogCardCountPill`: "3 scenes", "1 gallery", "O Count, 5".
    func spokenCount(_ count: Int) -> String {
        let one = count == 1
        switch self {
        case .scenes: return tr(one ? "arg_count_scene" : "arg_count_scenes", count)
        case .images: return tr(one ? "arg_count_image" : "arg_count_images", count)
        case .galleries: return tr(one ? "arg_count_gallery" : "arg_count_galleries", count)
        case .performers, .performersAll: return tr(one ? "arg_count_performer" : "arg_count_performers", count)
        case .markers: return tr(one ? "arg_count_marker" : "arg_count_markers", count)
        case .oCount, .oCountAll: return tr("o_count_arg", count)
        case .rating: return tr("rating_arg", count)
        }
    }
}

/// User-preferred subtitle / teleprompter target language (Playback settings).
enum SubtitleTargetLanguage {
    static let storageKey = "stashy_subtitle_target_language"

    static let selectableLanguageCodes: [String] = [
        "de", "en", "fr", "es", "it", "nl", "pt", "pl", "ru", "ja", "zh", "ko",
        "ar", "hi", "tr", "sv", "da", "nb", "fi", "cs", "hu", "uk", "el", "he", "vi", "th", "id", "ro",
    ]

    static var defaultLanguageCode: String {
        languageCode(from: Locale.preferredLanguages.first ?? Locale.current.identifier(.bcp47)) ?? "en"
    }

    static func load(from defaults: UserDefaults = .standard) -> String {
        let raw = defaults.string(forKey: storageKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !raw.isEmpty { return normalized(raw) }
        return defaultLanguageCode
    }

    static func normalized(_ code: String) -> String {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return defaultLanguageCode }
        let base = languageCode(from: trimmed) ?? trimmed
        let allowed = Set(selectableLanguageCodes + [defaultLanguageCode])
        return allowed.contains(base) ? base : defaultLanguageCode
    }

    static func persist(_ code: String, to defaults: UserDefaults = .standard) {
        defaults.set(normalized(code), forKey: storageKey)
    }

    static func displayName(for code: String, locale: Locale = .current) -> String {
        let id = code.replacingOccurrences(of: "_", with: "-")
        if id.contains("-"), let name = locale.localizedString(forIdentifier: id), !name.isEmpty {
            return name
        }
        if let name = locale.localizedString(forLanguageCode: id), !name.isEmpty {
            return name
        }
        if let name = locale.localizedString(forIdentifier: id), !name.isEmpty {
            return name
        }
        return id.uppercased()
    }

    static func pickerOptions(locale: Locale = .current) -> [(id: String, label: String)] {
        var codes = Set(selectableLanguageCodes)
        codes.insert(defaultLanguageCode)
        codes.insert(load())
        return codes.sorted { displayName(for: $0, locale: locale) < displayName(for: $1, locale: locale) }
            .map { (id: $0, label: displayName(for: $0, locale: locale)) }
    }

    static func languageCode(from identifier: String) -> String? {
        let id = identifier.lowercased().replacingOccurrences(of: "_", with: "-")
        if let dash = id.firstIndex(of: "-") {
            let base = String(id[..<dash])
            return base.isEmpty ? nil : base
        }
        // ISO 639-1 (`zh`) and ISO 639-3 (`yue` Cantonese) must stay intact.
        // `prefix(2)` turned Cantonese into `yu`, which then failed the picker match.
        if id.count == 2 || id.count == 3 { return id }
        return id.count >= 2 ? String(id.prefix(2)) : (id.isEmpty ? nil : id)
    }

    /// Language names and 3-letter codes that a plain `prefix(2)` would mangle
    /// ("German" would become "ge", "Spanish" "sp", "Czech" "cz" — none of them real codes).
    private static let languageAliases: [String: String] = [
        "german": "de", "deutsch": "de", "ger": "de", "deu": "de",
        "english": "en", "englisch": "en", "eng": "en",
        "french": "fr", "français": "fr", "francais": "fr", "französisch": "fr", "fra": "fr", "fre": "fr",
        "spanish": "es", "español": "es", "espanol": "es", "spanisch": "es", "spa": "es",
        "italian": "it", "italiano": "it", "italienisch": "it", "ita": "it",
        "dutch": "nl", "nederlands": "nl", "niederländisch": "nl", "nld": "nl", "dut": "nl",
        "portuguese": "pt", "português": "pt", "portugues": "pt", "portugiesisch": "pt", "por": "pt",
        "polish": "pl", "polski": "pl", "polnisch": "pl", "pol": "pl",
        "russian": "ru", "russisch": "ru", "rus": "ru",
        "japanese": "ja", "japanisch": "ja", "jpn": "ja",
        "chinese": "zh", "mandarin": "zh", "chinesisch": "zh", "zho": "zh", "chi": "zh",
        "cantonese": "yue", "kantonesisch": "yue", "yue": "yue", "cmn": "zh",
        "korean": "ko", "koreanisch": "ko", "kor": "ko",
        "arabic": "ar", "arabisch": "ar", "ara": "ar",
        "hindi": "hi", "hin": "hi",
        "turkish": "tr", "türkisch": "tr", "türkçe": "tr", "tur": "tr",
        "swedish": "sv", "svenska": "sv", "schwedisch": "sv", "swe": "sv",
        "danish": "da", "dansk": "da", "dänisch": "da", "dan": "da",
        "norwegian": "nb", "norsk": "nb", "norwegisch": "nb", "nor": "nb",
        "finnish": "fi", "suomi": "fi", "finnisch": "fi", "fin": "fi",
        "czech": "cs", "čeština": "cs", "cestina": "cs", "tschechisch": "cs", "ces": "cs", "cze": "cs",
        "hungarian": "hu", "magyar": "hu", "ungarisch": "hu", "hun": "hu",
        "ukrainian": "uk", "ukrainisch": "uk", "ukr": "uk",
        "greek": "el", "griechisch": "el", "ell": "el", "gre": "el",
        "hebrew": "he", "hebräisch": "he", "heb": "he", "iw": "he",
        "vietnamese": "vi", "vietnamesisch": "vi", "vie": "vi",
        "thai": "th", "thailändisch": "th", "tha": "th",
        "indonesian": "id", "bahasa indonesia": "id", "indonesisch": "id", "ind": "id",
        "romanian": "ro", "rumänisch": "ro", "romana": "ro", "ron": "ro", "rum": "ro",
    ]

    /// Turns whatever is stored in Stash (`de`, `de-DE`, `German`, `deu`, …) into an ISO
    /// language code (639-1 or 639-3), or `nil` when the value cannot be resolved.
    static func canonicalCode(from raw: String?) -> String? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !value.isEmpty else { return nil }
        if let alias = languageAliases[value] { return alias }
        guard let base = languageCode(from: value) else { return nil }
        if let alias = languageAliases[base] { return alias }
        guard (base.count == 2 || base.count == 3), isKnownISOCode(base) else { return nil }
        return base
    }

    /// Scene-language tag for SpeechTranscriber: keeps BCP-47 regions so `zh-CN`,
    /// `zh-HK`, `zh-TW`, and `yue-CN` stay distinct instead of collapsing to `zh`.
    static func normalizedSceneLanguageTag(from raw: String?) -> String? {
        guard var value = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        value = value.replacingOccurrences(of: "_", with: "-").lowercased()
        let sceneNames: [String: String] = [
            "cantonese": "yue-CN", "kantonesisch": "yue-CN", "yue": "yue-CN",
            "chinese": "zh-CN", "chinesisch": "zh-CN", "mandarin": "zh-CN", "zh": "zh-CN",
        ]
        if let mapped = sceneNames[value] { return mapped }
        if let alias = languageAliases[value] { return alias }
        let lang = languageCode(from: value) ?? value
        guard (lang.count == 2 || lang.count == 3), isKnownISOCode(lang) else { return nil }
        return value
    }

    private static func isKnownISOCode(_ code: String) -> Bool {
        if code == "yue" || code == "cmn" { return true }
        return Locale.LanguageCode.isoLanguageCodes.contains { $0.identifier == code }
    }

    static func sameLanguage(_ a: String?, _ b: String?) -> Bool {
        guard let a = a.flatMap({ languageCode(from: $0) }),
              let b = b.flatMap({ languageCode(from: $0) }) else { return false }
        return a == b
    }

    /// Exposes the language-name table (`"english"` → `"en"`) so callers can resolve a word
    /// out of a track title without running the `prefix(2)` fallback on it (that turns
    /// "forced" into Faroese).
    static func aliasCode(forName name: String) -> String? {
        languageAliases[name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()]
    }
}

// MARK: - Subtitle defaults and styling (Settings → Playback)

/// Which subtitle track a scene should start with. `any` takes the first available one.
enum SubtitlePreferredLanguage {
    static let anyValue = "any"

    /// Languages most subtitle tracks carry, shown at the top of the picker.
    static let commonCodes: [String] = ["en", "de", "es", "fr", "it", "pt", "nl", "ru", "ja", "zh", "ko"]

    static func normalized(_ raw: String?) -> String {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty else {
            return anyValue
        }
        if raw == anyValue { return anyValue }
        return SubtitleTargetLanguage.canonicalCode(from: raw) ?? anyValue
    }

    /// "Any" first, then the common languages, then everything else by localized name.
    static func pickerOptions(locale: Locale = .current) -> [(id: String, label: String)] {
        var options: [(id: String, label: String)] = [(id: anyValue, label: tr("any"))]
        let common = commonCodes
        options += common.map { (id: $0, label: SubtitleTargetLanguage.displayName(for: $0, locale: locale)) }
        let rest = Set(SubtitleTargetLanguage.selectableLanguageCodes).subtracting(common)
        options += rest
            .map { (id: $0, label: SubtitleTargetLanguage.displayName(for: $0, locale: locale)) }
            .sorted { $0.label < $1.label }
        return options
    }

    /// Does a track (its declared language and its title) speak the preferred language?
    /// Accepts `de`, `de-DE`, `deu`/`ger` and plain names like "German" on either side.
    static func matches(preferred code: String, language: String?, name: String?) -> Bool {
        let normalizedCode = normalized(code)
        guard normalizedCode != anyValue else { return true }
        if let declared = SubtitleTargetLanguage.canonicalCode(from: language), declared == normalizedCode {
            return true
        }
        guard let name, !name.isEmpty else { return false }
        if let whole = SubtitleTargetLanguage.canonicalCode(from: name), whole == normalizedCode { return true }
        // Titles read like "English SDH" or "ger (forced)", so every word is tried — short
        // words as codes, longer ones only against the language-name table.
        for token in name.lowercased().split(whereSeparator: { !$0.isLetter }) {
            let word = String(token)
            if word.count >= 4 {
                if SubtitleTargetLanguage.aliasCode(forName: word) == normalizedCode { return true }
            } else if word.count >= 2,
                      SubtitleTargetLanguage.canonicalCode(from: word) == normalizedCode {
                return true
            }
        }
        return false
    }
}

enum SubtitleFontSize: String, CaseIterable, Identifiable {
    case small, medium, large, extraLarge

    var id: String { rawValue }

    var label: String {
        switch self {
        case .small: return tr("small")
        case .medium: return tr("medium")
        case .large: return tr("large")
        case .extraLarge: return tr("extra_large")
        }
    }

    /// Point size on a compact (inline) surface; fullscreen and tvOS scale it up.
    var pointSize: CGFloat {
        switch self {
        case .small: return 14
        case .medium: return 18
        case .large: return 22
        case .extraLarge: return 28
        }
    }
}

enum SubtitleFontFamily: String, CaseIterable, Identifiable {
    case system, rounded, serif, monospaced

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return tr("system")
        case .rounded: return tr("rounded")
        case .serif: return tr("serif")
        case .monospaced: return tr("monospaced")
        }
    }

    var design: Font.Design {
        switch self {
        case .system: return .default
        case .rounded: return .rounded
        case .serif: return .serif
        case .monospaced: return .monospaced
        }
    }
}

enum SubtitleTextColorChoice: String, CaseIterable, Identifiable {
    case white, yellow, cyan, green, black

    var id: String { rawValue }

    var label: String {
        switch self {
        case .white: return tr("white")
        case .yellow: return tr("yellow")
        case .cyan: return tr("cyan")
        case .green: return tr("green")
        case .black: return tr("black")
        }
    }

    var color: Color {
        switch self {
        case .white: return .white
        case .yellow: return Color(red: 1.0, green: 0.87, blue: 0.25)
        case .cyan: return Color(red: 0.45, green: 0.9, blue: 1.0)
        case .green: return Color(red: 0.45, green: 0.95, blue: 0.5)
        case .black: return .black
        }
    }
}

enum SubtitleBackgroundChoice: String, CaseIterable, Identifiable {
    case black, darkGray, white, none

    var id: String { rawValue }

    var label: String {
        switch self {
        case .black: return tr("black")
        case .darkGray: return tr("dark_grey")
        case .white: return tr("white")
        case .none: return tr("none")
        }
    }

    /// nil means "draw no box at all", same as the box toggle being off.
    var color: Color? {
        switch self {
        case .black: return Color.black.opacity(0.65)
        case .darkGray: return Color(white: 0.25).opacity(0.75)
        case .white: return Color.white.opacity(0.75)
        case .none: return nil
        }
    }
}

/// The subtitle look every player overlay draws with (Settings → Playback → Subtitles).
struct SubtitleOverlayStyle {
    var size: SubtitleFontSize = .medium
    var family: SubtitleFontFamily = .system
    var textColor: SubtitleTextColorChoice = .white
    var background: SubtitleBackgroundChoice = .black
    var isBoxEnabled: Bool = true

    /// Resolved box fill, or nil when the cue is drawn with a shadow only.
    var boxColor: Color? { isBoxEnabled ? background.color : nil }

    func font(scale: CGFloat) -> Font {
        .system(size: max(10, size.pointSize * scale), weight: .semibold, design: family.design)
    }
}

/// A subtitle cue drawn with the user's style. Single place every overlay (scene detail,
/// downloads, tvOS) goes through, so a style change lands everywhere at once.
struct StashySubtitleText: View {
    let text: String
    /// Multiplier on the configured point size: 1 inline, larger in fullscreen / on tvOS.
    var scale: CGFloat = 1
    var lineLimit: Int = 3
    var style: SubtitleOverlayStyle

    var body: some View {
        let content = Text(text)
            .font(style.font(scale: scale))
            .foregroundStyle(style.textColor.color)
            .multilineTextAlignment(.center)
            .lineLimit(lineLimit)

        if let boxColor = style.boxColor {
            content
                .padding(.horizontal, 12 * scale)
                .padding(.vertical, 7 * scale)
                .background(boxColor, in: RoundedRectangle(cornerRadius: 8 * scale, style: .continuous))
        } else {
            // No box: a dark halo keeps the text legible over a bright picture.
            content
                .shadow(color: .black.opacity(0.9), radius: 1, x: 0, y: 0)
                .shadow(color: .black.opacity(0.7), radius: 3 * scale, x: 0, y: 1)
        }
    }
}

// MARK: - Global Helper Functions

/// Adds the API key as a query parameter to the URL for authentication
func signedURL(_ url: URL?) -> URL? {
    guard var url = url else { return nil }
    guard let config = ServerConfigManager.shared.activeConfig else { return url }
    // A URL kept from before a switch between the local and the regular address.
    url = config.activeAddressed(url)
    // Only for the server itself: artwork from a stash-box must not learn the key.
    guard config.acceptsAPIKey(url), let key = config.secureApiKey, !key.isEmpty else { return url }
    
    // Check if apikey is already present (case-insensitive check)
    if url.query?.lowercased().contains("apikey=") == true { return url }
    
    var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
    var items = comps?.queryItems ?? []
    items.append(URLQueryItem(name: "apikey", value: key))
    comps?.queryItems = items
    return comps?.url ?? url
}

/// Strips `apikey` query items so URLs are safe to log or send to third parties.
func urlByRemovingApiKeyQuery(_ url: URL) -> URL {
    guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
          let items = comps.queryItems, !items.isEmpty else { return url }
    let filtered = items.filter { $0.name.lowercased() != "apikey" }
    comps.queryItems = filtered.isEmpty ? nil : filtered
    return comps.url ?? url
}

/// Redacted absolute string for logs (hides `apikey` and signed-URL `signature` values).
func redactedURLString(_ url: URL) -> String {
    guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
          let items = comps.queryItems, !items.isEmpty else {
        return url.absoluteString
    }
    comps.queryItems = items.map { item in
        ["apikey", "signature"].contains(item.name.lowercased())
            ? URLQueryItem(name: item.name, value: "***")
            : item
    }
    return comps.url?.absoluteString ?? url.absoluteString
}

// MARK: - Shared Networking

enum StashNetworking {
    /// Shared session for direct (non-GraphQLClient) requests against the Stash server.
    /// Uses StashTrustDelegate so self-signed local servers behave identically app-wide.
    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60
        return URLSession(configuration: config, delegate: StashTrustDelegate(), delegateQueue: nil)
    }()
}

/// Builds an authenticated POST/JSON URLRequest against an explicit server config
/// (use when testing a not-yet-active config).
func stashRequest(to url: URL, config: ServerConfig?, timeout: TimeInterval = 30) -> URLRequest {
    var request = URLRequest(url: url)
    request.timeoutInterval = timeout
    for (name, value) in config?.requestHeaders(for: url) ?? [:] {
        request.setValue(value, forHTTPHeaderField: name)
    }
    return request
}

/// Funscript / media download request using `ApiKey` header instead of query secrets.
func authenticatedStashRequest(for url: URL) -> URLRequest {
    let config = ServerConfigManager.shared.activeConfig
    let cleanURL = urlByRemovingApiKeyQuery(config?.activeAddressed(url) ?? url)
    var request = URLRequest(url: cleanURL)
    for (name, value) in config?.requestHeaders(for: cleanURL) ?? [:] {
        request.setValue(value, forHTTPHeaderField: name)
    }
    return request
}

/// `dismiss` for views that close themselves. Identical to SwiftUI's `\.dismiss` on iOS / tvOS.
/// On macOS a `dismiss()` from the root of a `NavigationStack` inside a sheet does nothing, so
/// the macOS `NavigationStack` (MacCompat) hands its root the dismiss from outside the stack —
/// the one that actually closes the sheet.
struct StashyDismissAction {
    let action: () -> Void
    func callAsFunction() { action() }
}

private struct StashyScenePlayerOnlyKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// The scene page reduced to its player module (the mini player's full view): no chrome,
    /// no cards, and it hands the engine back to the mini player even when paused.
    var stashyScenePlayerOnly: Bool {
        get { self[StashyScenePlayerOnlyKey.self] }
        set { self[StashyScenePlayerOnlyKey.self] = newValue }
    }
}

private struct StashyPresentedFromMiniPlayerKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// The scene page was reopened from the mini player (a cover, not a pushed page):
    /// its top chrome shows Close instead of Back.
    var stashyPresentedFromMiniPlayer: Bool {
        get { self[StashyPresentedFromMiniPlayerKey.self] }
        set { self[StashyPresentedFromMiniPlayerKey.self] = newValue }
    }
}

extension EnvironmentValues {
    /// The scene page sits in a column beside the list (open iPhone Duo), not on the stack.
    @Entry var stashySceneDetailInColumn = false
}

private struct StashyDismissOverrideKey: EnvironmentKey {
    static let defaultValue: StashyDismissAction? = nil
}

extension EnvironmentValues {
    var stashyDismiss: StashyDismissAction {
        get {
            if let override = self[StashyDismissOverrideKey.self] { return override }
            let system = dismiss
            return StashyDismissAction { system() }
        }
        set { self[StashyDismissOverrideKey.self] = newValue }
    }
}

/// Frame-synced timer. macOS has no `CADisplayLink` initializer; the screen vends one.
func makeDisplayLink(target: Any, selector: Selector) -> CADisplayLink? {
    #if os(macOS)
    return NSScreen.main?.displayLink(target: target, selector: selector)
    #else
    return CADisplayLink(target: target, selector: selector)
    #endif
}

/// Start-up mute state for every player embed: the user's last toggle in this app session,
/// else Settings › Playback › Player › "Start mute". The toggle is deliberately not stored.
enum ScenePlayerMute {
    private static var sessionChoice: Bool?

    static func initialValue() -> Bool {
        sessionChoice ?? TabManager.startsMuted
    }

    /// Call only from an explicit user action. Never from an `onChange`, which also sees
    /// programmatic writes.
    static func remember(_ muted: Bool) {
        sessionChoice = muted
    }

    /// The setting was changed: it decides again.
    static func forgetSessionChoice() {
        sessionChoice = nil
    }
}

// MARK: - Scene live updates (from SceneDetailView)

/// Keeps scene lists in sync with live updates coming from `SceneDetailView`.
///
/// One live change to a scene, as the app's scene notifications report it. Lists that keep
/// their own scenes outside `StashDBViewModel` (For You, Forgotten Favorites) apply it to the
/// cards they already show, without rebuilding or reordering.
enum SceneLiveChange {
    case resumeTime(id: String, time: Double)
    case playAdded(id: String)
    case deleted(id: String)
    case updated(Scene)
    case cover(id: String, updatedAt: String)
    case oCounter(id: String, count: Int)

    static let notificationNames = [
        "SceneResumeTimeUpdated", "ScenePlayAdded", "SceneDeleted",
        "SceneUpdated", "SceneCoverUpdated", "SceneOCounterUpdated"
    ]

    init?(_ notification: Notification) {
        let info = notification.userInfo
        let id = info?["sceneId"] as? String
        switch notification.name.rawValue {
        case "SceneResumeTimeUpdated":
            guard let id, let time = info?["resumeTime"] as? Double else { return nil }
            self = .resumeTime(id: id, time: time)
        case "ScenePlayAdded":
            guard let id else { return nil }
            self = .playAdded(id: id)
        case "SceneDeleted":
            guard let id else { return nil }
            self = .deleted(id: id)
        case "SceneUpdated":
            guard let scene = Scene.fromListMetadataNotification(notification) else { return nil }
            self = .updated(scene)
        case "SceneCoverUpdated":
            guard let id, let updatedAt = info?["updatedAt"] as? String else { return nil }
            self = .cover(id: id, updatedAt: updatedAt)
        case "SceneOCounterUpdated":
            guard let id, let count = info?["oCounter"] as? Int else { return nil }
            self = .oCounter(id: id, count: count)
        default:
            return nil
        }
    }

    var sceneId: String {
        switch self {
        case .resumeTime(let id, _), .playAdded(let id), .deleted(let id), .cover(let id, _), .oCounter(let id, _):
            return id
        case .updated(let scene):
            return scene.id
        }
    }

    /// The scene after this change; `nil` when it was deleted.
    func applied(to scene: Scene) -> Scene? {
        guard scene.id == sceneId else { return scene }
        switch self {
        case .resumeTime(_, let time): return scene.withResumeTime(time)
        case .playAdded: return scene.withPlayCount((scene.playCount ?? 0) + 1)
        case .deleted: return nil
        case .updated(let other): return scene.mergingListMetadata(from: other)
        case .cover(_, let updatedAt): return scene.withUpdatedAt(updatedAt)
        case .oCounter(_, let count): return scene.withOCounter(count)
        }
    }

    /// Calls `handler` on the main actor for every scene change, for the app's lifetime
    /// (used by singletons, which never go away).
    static func observeForever(_ handler: @escaping @MainActor (SceneLiveChange) -> Void) {
        for name in notificationNames {
            NotificationCenter.default.addObserver(
                forName: NSNotification.Name(name), object: nil, queue: .main
            ) { notification in
                guard let change = SceneLiveChange(notification) else { return }
                Task { @MainActor in handler(change) }
            }
        }
    }
}

/// `SceneDetailView` publishes changes (resume time, play count, deletions, metadata)
/// through `NotificationCenter`. Views that display scenes should apply
/// `sceneLiveUpdates(using:)` so they update in-place when navigating back.
///
/// Image FullScreen rating / o_counter use the parallel notifications
/// `ImageRatingUpdated` / `ImageOCounterUpdated`. Scene o_counter uses
/// `SceneOCounterUpdated`. Title / studio / performers / tags / rating use `SceneUpdated`
/// (also observed globally on `StashDBViewModel`). Scene covers use `SceneCoverUpdated`.
struct SceneLiveUpdatesModifier: ViewModifier {
    @ObservedObject var viewModel: StashDBViewModel

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("SceneResumeTimeUpdated"))) { notification in
                if let sceneId = notification.userInfo?["sceneId"] as? String,
                   let resumeTime = notification.userInfo?["resumeTime"] as? Double {
                    viewModel.updateSceneResumeTime(id: sceneId, newResumeTime: resumeTime)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("ScenePlayAdded"))) { notification in
                if let sceneId = notification.userInfo?["sceneId"] as? String {
                    viewModel.incrementScenePlayCount(id: sceneId, by: 1)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("SceneDeleted"))) { notification in
                if let sceneId = notification.userInfo?["sceneId"] as? String {
                    viewModel.removeScene(id: sceneId)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("SceneUpdated"))) { notification in
                if let scene = Scene.fromListMetadataNotification(notification) {
                    viewModel.mergeSceneListMetadata(scene)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("SceneCoverUpdated"))) { notification in
                if let sceneId = notification.userInfo?["sceneId"] as? String,
                   let updatedAt = notification.userInfo?["updatedAt"] as? String {
                    viewModel.patchSceneCoverInLists(sceneId: sceneId, updatedAt: updatedAt)
                }
            }
    }
}

extension View {
    func sceneLiveUpdates(using viewModel: StashDBViewModel) -> some View {
        modifier(SceneLiveUpdatesModifier(viewModel: viewModel))
    }
}

// MARK: - Hidden from Last Played

/// Scenes the user took out of Home's "Last Played" row. Only this app hides them: play count
/// and play history on the server stay as they are. A scene returns once it is played again
/// (a play from this app removes the entry; one from elsewhere shows by its later
/// `last_played_at`). Per server in `last_played_hidden_<serverID>`: scene id → time hidden
/// (seconds since 1970), same on Android.
#if !os(tvOS)
@MainActor
final class LastPlayedHiddenStore: ObservableObject {
    static let shared = LastPlayedHiddenStore()
    static let maxEntries = 500

    @Published private(set) var hiddenAt: [String: Double] = [:]

    var count: Int { hiddenAt.count }

    private var key: String? {
        ServerConfigManager.shared.activeConfig.map { "last_played_hidden_\($0.id.uuidString)" }
    }

    private init() {
        load()
        let center = NotificationCenter.default
        center.addObserver(forName: NSNotification.Name("ServerConfigChanged"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.load() }
        }
        center.addObserver(forName: NSNotification.Name("ScenePlayAdded"), object: nil, queue: .main) { [weak self] notification in
            guard let id = notification.userInfo?["sceneId"] as? String else { return }
            Task { @MainActor in self?.unhide(id) }
        }
    }

    private func load() {
        guard let key, let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode([String: Double].self, from: data) else {
            hiddenAt = [:]
            return
        }
        hiddenAt = decoded
    }

    private func save() {
        guard let key else { return }
        if hiddenAt.isEmpty {
            UserDefaults.standard.removeObject(forKey: key)
        } else if let data = try? JSONEncoder().encode(hiddenAt) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    func isHidden(_ scene: Scene) -> Bool {
        Self.isHidden(hiddenAt: hiddenAt[scene.id], lastPlayedAt: scene.lastPlayedAt)
    }

    /// Hidden until a play later than the hiding.
    nonisolated static func isHidden(hiddenAt: Double?, lastPlayedAt: String?) -> Bool {
        guard let hiddenAt else { return false }
        guard let played = lastPlayedAt.flatMap(StashTimestamp.date(from:)) else { return true }
        return played.timeIntervalSince1970 <= hiddenAt
    }

    func hide(_ sceneId: String) {
        var entries = hiddenAt
        entries[sceneId] = Date().timeIntervalSince1970
        if entries.count > Self.maxEntries {
            let oldest = entries.sorted { $0.value < $1.value }.prefix(entries.count - Self.maxEntries)
            for (id, _) in oldest { entries[id] = nil }
        }
        hiddenAt = entries
        save()
    }

    func unhide(_ sceneId: String) {
        guard hiddenAt[sceneId] != nil else { return }
        hiddenAt[sceneId] = nil
        save()
    }
}
#endif

/// Stash's timestamps (`last_played_at`, …): RFC 3339, with or without fractional seconds.
enum StashTimestamp {
    static func date(from raw: String) -> Date? {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: raw) { return date }
        iso.formatOptions = [.withInternetDateTime]
        return iso.date(from: raw)
    }

    /// "3 days ago", in the app's language.
    static func relative(_ raw: String?) -> String? {
        guard let date = raw.flatMap(date(from:)) else { return nil }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = AppLanguage.locale
        formatter.unitsStyle = .full
        return formatter.localizedString(for: min(date, Date()), relativeTo: Date())
    }
}

/// Builds an `AVURLAsset` for a Stash stream URL with apikey-query + ApiKey-header
/// authentication applied consistently. Single source of truth for asset creation.
func makeAuthenticatedAsset(for url: URL) -> AVURLAsset {
    let authenticatedURL = signedURL(url) ?? url
    let headers = ServerConfigManager.shared.loadConfig()?.requestHeaders(for: url) ?? [:]
    return AVURLAsset(url: authenticatedURL, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
}

/// Single owner of the shared `AVAudioSession`. The session is taken **only while something is
/// audible**; browsing, muted card previews and muted Feeds/players never interrupt other apps
/// (Music, podcasts).
///
/// - Idle (iOS): `.playback` / `.moviePlayback` with `.mixWithOthers`. A muted AVPlayer that
///   activates the session implicitly then mixes instead of interrupting.
/// - Audible (any registered owner playing with sound, or holding PiP): non-mixable `.playback`,
///   activated — background audio, PiP and AirPlay keep working.
/// - Back to idle after a grace period (pause) or almost at once (stop / mute):
///   `setActive(false, .notifyOthersOnDeactivation)` so the interrupted app resumes. Never while
///   AirPlay is the route and a player is still on screen. A player still loaded with no other
///   app to hand back to only drops to the mixable category: deactivating stops its running
///   audio and sends volume presses to the ringer until the session is active again.
///
/// Owners are reference-counted by `ObjectIdentifier`. All state lives on one serial queue, which
/// also keeps the blocking `setCategory` / `setActive` XPC calls off the main thread.
///
/// tvOS keeps a non-mixable category (multichannel / HDMI passthrough) and only activates once
/// something audible plays — no launch-time activation, no deactivation.
final class AudioSessionCoordinator: @unchecked Sendable {
    static let shared = AudioSessionCoordinator()

    /// Paused audible playback keeps the session this long, so a pause/resume or the reload
    /// between two Feeds items does not bounce the other app's audio.
    static let pauseGrace: TimeInterval = 3
    /// Stop / close / mute.
    static let stopGrace: TimeInterval = 0.5

    private let queue = DispatchQueue(label: "de.letzgo.stashy.audio-session", qos: .userInitiated)

    // Queue-confined state.
    private var audibleOwners = Set<ObjectIdentifier>()
    /// Owners with a loaded item (playing muted or paused). A release reactivates the mixable
    /// session for them: the software route's audio clock and the hardware-volume KVO need it.
    private var liveOwners = Set<ObjectIdentifier>()
    private var isExclusive = false
    /// Owners playing on a full surface, muted or not. Volume presses only reach the hardware
    /// volume KVO on an explicitly active session, and a muted player never asks for one.
    private var playingOwners = Set<ObjectIdentifier>()
    private var isMixableActive = false
    /// Another app was playing when the session was taken, so a release has to hand it back.
    private var interruptedOtherAudio = false
    private var pendingRelease: DispatchWorkItem?
    private var pendingReleaseDeadline: DispatchTime?
    private var promptReleaseUntil: DispatchTime?

    private init() {}

    /// Launch: declare the idle category, never activate.
    func prepareIdleSession() {
        #if os(iOS)
        queue.async { self.applyIdleCategory() }
        #endif
    }

    /// Reports an owner's state. `audible` = playing with sound (or PiP holding the session);
    /// `live` = it still has an item loaded. `grace` applies when this drops the last audible owner.
    /// `playing` = it plays on a full surface, with or without sound. `onExclusiveAcquired` runs
    /// on the session queue, only if this update took the session.
    func update(owner: ObjectIdentifier, audible: Bool, live: Bool, playing: Bool, grace: TimeInterval,
                onExclusiveAcquired: (@Sendable () -> Void)? = nil) {
        queue.async {
            if playing { self.playingOwners.insert(owner) } else { self.playingOwners.remove(owner) }
            if live { self.liveOwners.insert(owner) } else { self.liveOwners.remove(owner) }
            if audible { self.audibleOwners.insert(owner) } else { self.audibleOwners.remove(owner) }
            if !self.audibleOwners.isEmpty {
                self.cancelPendingRelease()
                if !self.isExclusive {
                    self.acquireExclusive()
                    if self.isExclusive { onExclusiveAcquired?() }
                }
            } else if self.isExclusive {
                self.scheduleRelease(after: grace)
            } else if !self.playingOwners.isEmpty {
                self.activateMixable()
            } else if self.liveOwners.isEmpty {
                self.deactivateMixable()
            }
        }
    }

    /// Leaving a playback surface wholesale (Feeds tab switch): the players are paused right
    /// after, so the next drop to silence releases almost at once instead of after `pauseGrace`.
    func releaseSoon() {
        queue.async {
            self.promptReleaseUntil = .now() + 2
            if self.audibleOwners.isEmpty, self.isExclusive {
                self.scheduleRelease(after: 0.2)
            }
        }
    }

    /// `AetherEngine.init` declares a non-mixable `.playback` category on a detached task. Waits
    /// for that write to land, then restores the mixable idle category, so a muted load that
    /// follows activates without interrupting other audio. Awaited before an engine's first load.
    func absorbEngineCategoryDeclaration() async {
        #if os(iOS)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                defer { continuation.resume() }
                guard !self.isExclusive else { return }
                let session = AVAudioSession.sharedInstance()
                let started = DispatchTime.now()
                let deadline = started + 0.3
                while session.categoryOptions.contains(.mixWithOthers), DispatchTime.now() < deadline {
                    usleep(5_000)
                }
                guard !self.isExclusive else { return }
                self.applyIdleCategory()
                let waitedMs = (DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1_000_000
                AppLog.debug("🔈 AudioSession: engine category absorbed after \(waitedMs) ms, mixable=\(session.categoryOptions.contains(.mixWithOthers))")
            }
        }
        #endif
    }

    // MARK: Queue-confined

    private func applyIdleCategory() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        guard session.category != .playback
            || session.mode != .moviePlayback
            || !session.categoryOptions.contains(.mixWithOthers) else { return }
        do {
            try session.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
        } catch {
            AppLog.error("🔈 AudioSession: idle category failed: \(error)")
        }
        #endif
    }

    private func activateMixable() {
        #if os(iOS)
        guard !isMixableActive else { return }
        applyIdleCategory()
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            isMixableActive = true
            AppLog.debug("🔈 AudioSession: mixable session active for a muted player")
        } catch {
            AppLog.error("🔈 AudioSession: mixable activation failed: \(error)")
        }
        #endif
    }

    private func deactivateMixable() {
        #if os(iOS)
        guard isMixableActive else { return }
        isMixableActive = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    private func acquireExclusive() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        let otherAudioPlaying = session.isOtherAudioPlaying
        do {
            if session.category != .playback || session.mode != .moviePlayback || !session.categoryOptions.isEmpty {
                try session.setCategory(.playback, mode: .moviePlayback, options: [])
            }
            try session.setActive(true)
            isExclusive = true
            isMixableActive = false
            interruptedOtherAudio = otherAudioPlaying
            AppLog.debug("🔈 AudioSession: exclusive playback acquired")
        } catch {
            AppLog.error("🔈 AudioSession: acquire failed: \(error)")
        }
        #endif
    }

    private func cancelPendingRelease() {
        pendingRelease?.cancel()
        pendingRelease = nil
        pendingReleaseDeadline = nil
    }

    private func scheduleRelease(after grace: TimeInterval) {
        #if os(iOS)
        var delay = grace
        if let until = promptReleaseUntil, DispatchTime.now() < until { delay = min(delay, 0.2) }
        let deadline = DispatchTime.now() + delay
        // Keep an earlier pending release; only a shorter grace moves it forward.
        if let existing = pendingReleaseDeadline, existing <= deadline { return }
        cancelPendingRelease()
        let work = DispatchWorkItem { [weak self] in self?.releaseIfSilent() }
        pendingRelease = work
        pendingReleaseDeadline = deadline
        queue.asyncAfter(deadline: deadline, execute: work)
        #endif
    }

    private func releaseIfSilent() {
        #if os(iOS)
        pendingRelease = nil
        pendingReleaseDeadline = nil
        guard audibleOwners.isEmpty, isExclusive else { return }
        let session = AVAudioSession.sharedInstance()
        // A paused AirPlay video still owns the receiver; give it up only once the player is gone.
        if !liveOwners.isEmpty, session.currentRoute.outputs.contains(where: { $0.portType == .airPlay }) {
            scheduleRelease(after: Self.pauseGrace)
            return
        }
        applyIdleCategory()
        if !liveOwners.isEmpty, !interruptedOtherAudio {
            isExclusive = false
            isMixableActive = true
            AppLog.debug("🔈 AudioSession: mixable without deactivating (live owners: \(liveOwners.count))")
            return
        }
        interruptedOtherAudio = false
        do {
            try session.setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            // `.isBusy` still deactivates (running I/O of a muted player); nothing to retry.
            AppLog.debug("🔈 AudioSession: deactivate: \(error)")
        }
        isExclusive = false
        AppLog.debug("🔈 AudioSession: released (live owners: \(liveOwners.count))")
        if !liveOwners.isEmpty {
            isMixableActive = (try? session.setActive(true)) != nil
        } else {
            isMixableActive = false
        }
        #endif
    }
}

// MARK: - Idle timer (screen dimming / auto-lock / tvOS screensaver)

/// Single owner of `UIApplication.isIdleTimerDisabled`. Keeps the screen on (iOS: no dimming,
/// no auto-lock; tvOS: no screensaver) while at least one owner is active — a full playback
/// surface that is actually playing (muted Feeds included), or a running tvOS slideshow.
/// Muted card previews never register, paused/stopped/closed players and Picture-in-Picture
/// don't count, and the flag is dropped while the app is in the background.
///
/// Owners are reference-counted by key; nobody else writes `isIdleTimerDisabled` directly,
/// so one surface closing can never switch the flag off under another one still playing.
@MainActor
final class IdleTimerCoordinator {
    static let shared = IdleTimerCoordinator()

    private var activeOwners = Set<AnyHashable>()
    private var isInBackground = false
    private var observers: [NSObjectProtocol] = []

    private init() {
        #if canImport(UIKit)
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                            object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                IdleTimerCoordinator.shared.isInBackground = true
                IdleTimerCoordinator.shared.apply()
            }
        })
        observers.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification,
                                            object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                IdleTimerCoordinator.shared.isInBackground = false
                IdleTimerCoordinator.shared.apply()
            }
        })
        #endif
    }

    /// Reports whether `owner` currently needs the screen to stay on. Idempotent.
    func setActive(_ active: Bool, for owner: AnyHashable) {
        let changed = active ? activeOwners.insert(owner).inserted : (activeOwners.remove(owner) != nil)
        guard changed else { return }
        apply()
    }

    private func apply() {
        #if canImport(UIKit)
        let disable = !activeOwners.isEmpty && !isInBackground
        guard UIApplication.shared.isIdleTimerDisabled != disable else { return }
        UIApplication.shared.isIdleTimerDisabled = disable
        AppLog.debug("💡 IdleTimer: \(disable ? "disabled (screen stays on)" : "enabled") — active owners: \(activeOwners.count)")
        #endif
    }
}

// MARK: - Scene playback activity (play_duration / resume_time)

/// Accumulates watched seconds and syncs deltas via `sceneSaveActivity`, matching Stash web `trackActivity`.
/// Only continuous playhead movement counts — seeks/skips do not add the jumped gap as watch time.
@MainActor
final class ScenePlaybackActivityTracker {
    /// Called with `(resumeTime?, playDurationDelta)`. `resumeTime` is `nil` when resume should not be updated.
    var onSave: ((_ resumeTime: Double?, _ playDurationDelta: Double) -> Void)?
    /// When false, only `playDuration` is sent (e.g. marker streams should not overwrite scene resume).
    var updatesResumeTime: Bool = true

    private var timer: Timer?
    private var totalPlayDuration: Double = 0
    private var pendingPlayDuration: Double = 0
    private var currentTime: Double = 0
    private var lastMediaTime: Double?
    private var duration: Double = 0
    private let tickInterval: TimeInterval = 1
    private let sendIntervalSeconds: Double = 10
    /// Stash clears resume when playback is ≥ 98% complete.
    private let completedResumePercent: Double = 98
    /// Larger playhead jumps are seeks (covers 2–3× speed plus timer jitter).
    private let maxContinuousDelta: TimeInterval = 4

    func setPosition(currentTime: Double, duration: Double) {
        if currentTime.isFinite, currentTime >= 0 {
            if let last = lastMediaTime {
                let jump = currentTime - last
                if jump < -0.25 || jump > maxContinuousDelta {
                    lastMediaTime = currentTime
                }
            } else {
                lastMediaTime = currentTime
            }
            self.currentTime = currentTime
        }
        if duration.isFinite, duration > 0 {
            self.duration = duration
        }
    }

    /// Realign after an explicit seek so the skipped range is not counted as watched.
    func noteSeek(to time: Double) {
        guard time.isFinite, time >= 0 else { return }
        currentTime = time
        lastMediaTime = time
    }

    func start() {
        guard timer == nil else { return }
        lastMediaTime = currentTime
        let timer = Timer(timeInterval: tickInterval, repeats: true) { [weak self] _ in
            let tracker = self
            Task { @MainActor in
                tracker?.tick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        flush()
    }

    func reset() {
        stop()
        totalPlayDuration = 0
        pendingPlayDuration = 0
        currentTime = 0
        lastMediaTime = nil
        duration = 0
    }

    /// Force a save (e.g. view disappear) even if the 10s interval has not elapsed.
    func flush() {
        guard totalPlayDuration > 0 else { return }
        let delta = pendingPlayDuration
        pendingPlayDuration = 0

        var resume: Double? = nil
        if updatesResumeTime {
            resume = currentTime
            if duration > 0 {
                let percentCompleted = (100.0 / duration) * currentTime
                if percentCompleted >= completedResumePercent {
                    resume = 0
                }
            }
        }
        onSave?(resume, delta)
    }

    private func tick() {
        let mediaTime = currentTime
        let last = lastMediaTime ?? mediaTime
        lastMediaTime = mediaTime
        let delta = mediaTime - last
        // Seeks, pauses, and stalls produce a jump or zero — don't treat those as watched.
        guard delta > 0, delta <= maxContinuousDelta else { return }

        totalPlayDuration += delta
        pendingPlayDuration += delta
        if pendingPlayDuration >= sendIntervalSeconds {
            flush()
        }
    }
}

#if !os(tvOS)
/// Maximum still size the capture paths hand to Stash (aspect preserved, never upscaled).
let kCaptureFrameMaxSize = CGSize(width: 1920, height: 1920)

/// Encodes a captured still as the Stash-compatible `data:image/jpeg;base64,…` string.
/// Single place both capture paths (AVFoundation and the optional engine) go through, so
/// their output format stays identical.
func videoFrameDataURL(from image: UIImage) -> String? {
    guard let jpeg = image.jpegData(compressionQuality: 0.88) else { return nil }
    return "data:image/jpeg;base64,\(jpeg.base64EncodedString())"
}

extension Notification.Name {
    /// Posted on the main thread whenever the hardware volume buttons change the output volume.
    static let stashyHardwareVolumeChanged = Notification.Name("stashyHardwareVolumeChanged")

    /// Posted when Feeds takes over the screen. Every other player (scene detail, gallery
    /// fullscreen, a downloaded file) pauses on it — without this the player left running on
    /// another tab kept its audio going underneath the feed.
    static let stashyPauseBackgroundPlayers = Notification.Name("stashyPauseBackgroundPlayers")
}

/// Watches `AVAudioSession.outputVolume` (the only signal the hardware volume buttons leave
/// behind) and posts `.stashyHardwareVolumeChanged`. The first sample after `start()` is the
/// baseline and never posts, so opening a player does not count as a button press.
@MainActor
final class HardwareVolumeMonitor {
    static let shared = HardwareVolumeMonitor()

    private var observation: NSKeyValueObservation?
    private var lastVolume: Float?

    private init() {}

    func start() {
        // macOS has no AVAudioSession volume KVO; hardware volume keys don't reach the app.
        #if os(iOS)
        guard observation == nil else { return }
        let session = AVAudioSession.sharedInstance()
        lastVolume = session.outputVolume
        observation = session.observe(\.outputVolume, options: [.new]) { [weak self] _, change in
            guard let volume = change.newValue else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.lastVolume = volume }
                guard let last = self.lastVolume, abs(volume - last) > 0.0005 else { return }
                NotificationCenter.default.post(name: .stashyHardwareVolumeChanged, object: nil)
            }
        }
        #endif
    }
}

/// A volume button press while a player is muted is the user asking for sound: clear the mute
/// and remember it like the on-screen mute button would.
struct UnmuteOnHardwareVolume: ViewModifier {
    @Binding var isMuted: Bool

    func body(content: Content) -> some View {
        content
            .onAppear { HardwareVolumeMonitor.shared.start() }
            .onReceive(NotificationCenter.default.publisher(for: .stashyHardwareVolumeChanged)
                .receive(on: DispatchQueue.main)) { _ in
                guard isMuted else { return }
                isMuted = false
                ScenePlayerMute.remember(false)
            }
    }
}

extension View {
    func unmutesOnHardwareVolume(_ isMuted: Binding<Bool>) -> some View {
        modifier(UnmuteOnHardwareVolume(isMuted: isMuted))
    }
}

#endif

// MARK: - Generic JSON Handling

enum StashJSONValue: Codable, Equatable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case object([String: StashJSONValue])
    case array([StashJSONValue])
    case null
    
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode(Int.self) { self = .int(value) }
        else if let value = try? container.decode(Double.self) { self = .double(value) }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode([String: StashJSONValue].self) { self = .object(value) }
        else if let value = try? container.decode([StashJSONValue].self) { self = .array(value) }
        else if container.decodeNil() { self = .null }
        else { throw DecodingError.typeMismatch(StashJSONValue.self, DecodingError.Context(codingPath: decoder.codingPath, debugDescription: tr("invalid_stashjsonvalue"))) }
    }
    
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }
    
    var value: Any {
        switch self {
        case .string(let s): return s
        case .int(let i): return i
        case .double(let d): return d
        case .bool(let b): return b
        case .object(let o): return o.mapValues { $0.value }
        case .array(let a): return a.map { $0.value }
        case .null: return NSNull()
        }
    }

    var stringValue: String? {
        switch self {
        case .string(let s): return s
        case .int(let i): return String(i)
        case .double(let d): return String(d)
        default: return nil
        }
    }
}

// MARK: - View Extensions

import SwiftUI

// MARK: - Delete actions

/// Settings › Design › Editing › "Show Delete Button": one switch for every Delete of library
/// content (scenes, images, galleries, markers, performers, studios, tags, groups), on pages,
/// in menus, context menus, selection bars and Feeds. Off hides them, not just disables them.
/// Not covered: downloads, servers, saved filters / presets, caches, server maintenance tasks.
/// Same key on Android (`DeleteActions`).
enum DeleteActions {
    static let key = "ShowsDeleteButton"
    /// The former Feeds-only switch (default off, so only stored once someone flipped it).
    private static let legacyFeedsKey = "ReelsShowsDeleteButton"

    /// For code outside a view; views use `@DeleteActionsShown`.
    static var isShown: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    /// Once: starts from the old Feeds value when the user ever set it, otherwise on.
    /// After that the old key is never read again.
    static func migrateLegacyFeedsSetting() {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: key) == nil else { return }
        defaults.set(defaults.object(forKey: legacyFeedsKey) as? Bool ?? true, forKey: key)
    }
}

/// `@DeleteActionsShown private var showsDelete` — live, so a view on screen follows the switch
/// and the account's rights. `deletesFiles` for a Delete that removes the file too (scenes):
/// Stasharr leaves that to admins.
@propertyWrapper
struct DeleteActionsShown: DynamicProperty {
    @AppStorage(DeleteActions.key) private var value = true
    @ObservedObject private var store = ServerAccessStore.shared
    private let deletesFiles: Bool
    init(deletesFiles: Bool = false) { self.deletesFiles = deletesFiles }
    var wrappedValue: Bool {
        value && (deletesFiles ? store.access.canAdminister : store.access.canEdit)
    }
}

#if !os(tvOS)
private struct StashyGroupedBlockBackground: View {
    let index: Int
    let count: Int
    @ObservedObject private var appearance = AppearanceManager.shared

    var body: some View {
        let radius = DesignTokens.CornerRadius.small
        let fill = Color.secondaryAppBackground(for: appearance.currentTheme)
        let page = Color.appBackground(for: appearance.currentTheme)
        ZStack {
            page
            if count <= 1 {
                RoundedRectangle(cornerRadius: radius).fill(fill)
            } else if index == 0 {
                UnevenRoundedRectangle(
                    topLeadingRadius: radius,
                    bottomLeadingRadius: 0,
                    bottomTrailingRadius: 0,
                    topTrailingRadius: radius
                )
                .fill(fill)
            } else if index == count - 1 {
                UnevenRoundedRectangle(
                    topLeadingRadius: 0,
                    bottomLeadingRadius: radius,
                    bottomTrailingRadius: radius,
                    topTrailingRadius: 0
                )
                .fill(fill)
            } else {
                Rectangle().fill(fill)
            }
        }
    }
}

/// Re-reads theme/tint so backgrounds follow AppearanceManager without a full remount.
struct StashyThemeFill: View {
    enum Role { case app, secondary }
    var role: Role = .app
    @ObservedObject private var appearance = AppearanceManager.shared

    var body: some View {
        switch role {
        case .app:
            Color.appBackground(for: appearance.currentTheme)
        case .secondary:
            Color.secondaryAppBackground(for: appearance.currentTheme)
        }
    }
}

private struct StashySettingsCardRowBackground: View {
    @ObservedObject private var appearance = AppearanceManager.shared

    var body: some View {
        let theme = appearance.currentTheme
        ZStack {
            Color.appBackground(for: theme)
            RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.small)
                .fill(Color.secondaryAppBackground(for: theme))
                .padding(.vertical, 4)
        }
    }
}

private struct StashyGroupedSettingsRowBackground: View {
    @ObservedObject private var appearance = AppearanceManager.shared

    var body: some View {
        let theme = appearance.currentTheme
        ZStack {
            Color.appBackground(for: theme)
            RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.small)
                .fill(Color.secondaryAppBackground(for: theme))
        }
    }
}

#if os(iOS)
private struct StashyCardRowHorizontalInsets: ViewModifier {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    func body(content: Content) -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            content.listRowInsets(.horizontal, horizontalSizeClass == .regular ? 20 : 16)
        } else {
            content
        }
    }
}
#endif

private struct StashyAppBackgroundModifier: ViewModifier {
    @ObservedObject private var appearance = AppearanceManager.shared

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            // Also under the keyboard: its rounded top corners show what lies behind it, and
            // in a sheet that was the system's sheet colour instead of the app background.
            .background { Color.appBackground(for: appearance.currentTheme).ignoresSafeArea() }
    }
}
#endif

extension View {
    /// Applies a transformation to the view if a condition is met.
    @ViewBuilder
    func `if`<Content: View>(_ condition: Bool, transform: (Self) -> Content) -> some View {
        if condition {
            transform(self)
        } else {
            self
        }
    }

    /// Applies the .searchable modifier conditionally.
    /// Search field is only visible when isSearchVisible is true.
    #if !os(tvOS)
    private static var alwaysVisibleSearchPlacement: SearchFieldPlacement {
        #if os(macOS)
        .toolbar
        #else
        .navigationBarDrawer(displayMode: .always)
        #endif
    }

    @ViewBuilder
    func conditionalSearchable(isVisible: Bool, text: Binding<String>, prompt: String = tr("search")) -> some View {
        if isVisible {
            self.searchable(text: text, placement: Self.alwaysVisibleSearchPlacement, prompt: Text(prompt))
        } else {
            self
        }
    }
    #endif
    
    /// Shared Settings list chrome: plain (so custom row cards keep a stable
    /// corner radius), Form-matching insets, compact section headers.
    #if !os(tvOS)
    func stashySettingsList() -> some View {
        #if os(macOS)
        // AppKit lists ignore `contentMargins` and default to tight rows, so the card layout
        // is rebuilt with padding and a real minimum row height.
        self
            .listStyle(.plain)
            .alternatingRowBackgrounds(.disabled)
            .environment(\.defaultMinListRowHeight, 40)
            .scrollContentBackground(.hidden)
            .padding(.horizontal, 20)
            .padding(.top, 8)
        #else
        self
            .listStyle(.plain)
            .listRowSpacing(0)
            .listSectionSpacing(24)
            .contentMargins(.horizontal, 20, for: .scrollContent)
            .contentMargins(.top, 20, for: .scrollContent)
            // Luft unter der letzten Card: die schwebende Tabbar (und ihr Glas-Schatten)
            // sitzt sonst direkt auf ihr, auch wenn die Liste ganz unten ist.
            .contentMargins(.bottom, 28, for: .scrollContent)
            .environment(\.defaultMinListRowHeight, 0)
            .scrollContentBackground(.hidden)
        #endif
    }

    /// Same list chrome as `stashySettingsList()`; name kept for reorderable card screens.
    func stashyMovableCardsList() -> some View {
        stashySettingsList()
    }

    func stashySettingsCardRow() -> some View {
        self
            .listRowSeparator(.hidden)
            .listRowBackground(StashySettingsCardRowBackground())
            .stashyMacCardRowInsets()
            .stashyCardRowHorizontalInsets()
    }

    func stashyGroupedSettingsRow() -> some View {
        self
            .listRowBackground(StashyGroupedSettingsRowBackground())
            .stashyMacCardRowInsets()
            .stashyCardRowHorizontalInsets()
    }

    func stashyGroupedBlockRow(index: Int, count: Int) -> some View {
        self.listRowBackground(StashyGroupedBlockBackground(index: index, count: count))
            .stashyMacCardRowInsets()
            .stashyCardRowHorizontalInsets()
    }

    /// iOS: the row content's distance to both card edges, set explicitly. A side safe-area
    /// inset (the iPhone Duo's bars standing on the right) otherwise takes the trailing margin
    /// and switches touch the card's edge. Same values as UIKit's defaults, so iPhone and iPad
    /// look as before. Only from iOS 26 (edge-wise row insets); the Duo runs 27.1.
    @ViewBuilder
    func stashyCardRowHorizontalInsets() -> some View {
        #if os(iOS)
        modifier(StashyCardRowHorizontalInsets())
        #else
        self
        #endif
    }

    /// iOS rows already sit ~16 pt inside their card; AppKit rows start almost at the edge.
    @ViewBuilder
    func stashyMacCardRowInsets() -> some View {
        #if os(macOS)
        self.listRowInsets(EdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 14))
        #else
        self
        #endif
    }

    /// Form/insetGrouped section header look, as a scrolling row (plain lists otherwise pin headers).
    func stashyScrollingSectionHeader(_ title: String, isBeta: Bool = false) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text(title)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            if isBeta {
                StashyBetaBadge()
            }
            Spacer(minLength: 0)
        }
        // macOS has no `listSectionSpacing`; the header row carries the gap instead.
        .listRowInsets(EdgeInsets(top: Self.macSectionGap, leading: 0, bottom: 8, trailing: 0))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .moveDisabled(true)
        .deleteDisabled(true)
    }

    private static var macSectionGap: CGFloat {
        #if os(macOS)
        20
        #else
        0
        #endif
    }

    /// Form-style section footer, as a scrolling row under grouped settings cards.
    func stashyScrollingSectionFooter(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 0, trailing: 0))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .moveDisabled(true)
            .deleteDisabled(true)
    }
    #endif
}

#if !os(tvOS)
/// Compact “Beta” capsule for settings features that are still experimental.
struct StashyBetaBadge: View {
    @ObservedObject private var appearance = AppearanceManager.shared

    var body: some View {
        Text(tr("beta"))
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(appearance.tintColor)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                Capsule(style: .continuous)
                    .fill(appearance.tintColor.opacity(0.16))
            )
            .textCase(nil)
            .accessibilityLabel(tr("beta"))
    }
}
#endif

extension View {
    /// Applies the standard app background color.
    @ViewBuilder
    func applyAppBackground() -> some View {
        #if os(tvOS)
        self.background(Color.appBackground)
        #else
        modifier(StashyAppBackgroundModifier())
        #endif
    }
    
    /// Adds a shimmering effect to the view (usually for loading states)
    func shimmer() -> some View {
        self.modifier(ShimmerModifier())
    }
    
    /// Replaces/Overlays the view with a skeleton loading placeholder
    func skeleton() -> some View {
        self.modifier(SkeletonModifier())
    }
}

// MARK: - GIF / Zoom Components

#if !os(tvOS)
/// Full-screen loading UI shared across catalog-style screens (same idea as `PerformersView`):
/// `Color.appBackground` + centered `ProgressView` with label.
struct StandardLoadingView: View {
    let message: String
    /// When `false`, use inside `ScrollView` / lists (e.g. search) — same colors, no full-screen spacers.
    var fillsScreen: Bool = true

    var body: some View {
        Group {
            if fillsScreen {
                VStack {
                    Spacer()
                    ProgressView(message)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack {
                    Spacer()
                    ProgressView(message)
                    Spacer()
                }
                .padding(.top, 40)
                .frame(maxWidth: .infinity)
            }
        }
        .background(StashyThemeFill(role: .app))
    }
}

/// Plays an animated GIF or WebP natively through ImageIO (`CGAnimateImageDataWithBlock`); a
/// still one shows its only frame. Transparent around the picture, so the Background setting
/// (`ImageBackdrop`) shows where the image does not cover its space — the former WKWebView page
/// painted its own black body over it.
/// `fillMode` covers the space and crops off the bottom, not both edges (matches the Pics feed);
/// otherwise the whole image, centred. `topInset` / `bottomInset` are bands the picture keeps
/// out of; the view's own bounds stay full-size.
struct AnimatedImageView {
    let data: Data
    var fillMode: Bool = false
    var topInset: CGFloat = 0
    var bottomInset: CGFloat = 0
}

#if os(macOS)
extension AnimatedImageView: NSViewRepresentable {
    func makeNSView(context: Context) -> AnimatedImageLayerView { AnimatedImageLayerView() }

    func updateNSView(_ nsView: AnimatedImageLayerView, context: Context) {
        nsView.update(data: data, fill: fillMode, top: max(0, topInset), bottom: max(0, bottomInset))
    }

    static func dismantleNSView(_ nsView: AnimatedImageLayerView, coordinator: ()) {
        nsView.stopAnimating()
    }
}
#else
extension AnimatedImageView: UIViewRepresentable {
    func makeUIView(context: Context) -> AnimatedImageLayerView { AnimatedImageLayerView() }

    func updateUIView(_ uiView: AnimatedImageLayerView, context: Context) {
        uiView.update(data: data, fill: fillMode, top: max(0, topInset), bottom: max(0, bottomInset))
    }

    static func dismantleUIView(_ uiView: AnimatedImageLayerView, coordinator: ()) {
        uiView.stopAnimating()
    }
}
#endif

#if os(macOS)
typealias AnimatedImagePlatformView = NSView
#else
typealias AnimatedImagePlatformView = UIView
#endif

/// The host of `AnimatedImageView`: lays the frames out itself (fit / fill, insets) and runs the
/// animation only while it is in a window.
final class AnimatedImageLayerView: AnimatedImagePlatformView {
    /// The area inside the insets; clips a filled picture.
    private let clipLayer = CALayer()
    private let imageLayer = CALayer()
    private var data: Data?
    private var frameCount = 0
    private var pixelSize: CGSize = .zero
    private var fill = false
    private var top: CGFloat = 0
    private var bottom: CGFloat = 0
    /// Bumped to end a running animation: its block stops at the next frame.
    private var generation = 0
    private var isAnimating = false

    init() {
        super.init(frame: .zero)
        #if os(macOS)
        wantsLayer = true
        #else
        isUserInteractionEnabled = false
        backgroundColor = .clear
        isOpaque = false
        #endif
        clipLayer.masksToBounds = true
        imageLayer.contentsGravity = .resize
        clipLayer.addSublayer(imageLayer)
        #if os(macOS)
        layer?.addSublayer(clipLayer)
        #else
        layer.addSublayer(clipLayer)
        #endif
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// UIKit layers start top left; an AppKit backing layer does only when AppKit flipped it.
    private var originIsTopLeft: Bool {
        #if os(macOS)
        return layer?.isGeometryFlipped ?? false
        #else
        return true
        #endif
    }

    #if os(macOS)
    /// Clicks go to the zoom / paging views around it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        layoutImage()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        windowChanged()
    }
    #else
    override func layoutSubviews() {
        super.layoutSubviews()
        layoutImage()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        windowChanged()
    }
    #endif

    func update(data: Data, fill: Bool, top: CGFloat, bottom: CGFloat) {
        let layoutChanged = fill != self.fill || top != self.top || bottom != self.bottom
        self.fill = fill
        self.top = top
        self.bottom = bottom
        if data != self.data {
            self.data = data
            load(data)
        } else if layoutChanged {
            layoutImage()
        }
    }

    func stopAnimating() {
        generation &+= 1
        isAnimating = false
    }

    private func windowChanged() {
        if window == nil {
            stopAnimating()
        } else {
            startAnimatingIfNeeded()
        }
    }

    /// Shows the first frame at once and starts the animation when there is more than one.
    private func load(_ data: Data) {
        stopAnimating()
        frameCount = 0
        pixelSize = .zero
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let first = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            frameCount = CGImageSourceGetCount(source)
            pixelSize = CGSize(width: first.width, height: first.height)
            show(first)
        } else {
            show(nil)
        }
        layoutImage()
        startAnimatingIfNeeded()
    }

    private func startAnimatingIfNeeded() {
        guard !isAnimating, frameCount > 1, window != nil, let data else { return }
        isAnimating = true
        generation &+= 1
        let current = generation
        // The block runs on the main queue; it ends by itself once this view is gone or a
        // newer animation (other data, back in a window) has started.
        let status = CGAnimateImageDataWithBlock(data as CFData, nil) { [weak self] _, image, stop in
            MainActor.assumeIsolated {
                guard let self, self.generation == current else {
                    stop.pointee = true
                    return
                }
                self.show(image)
            }
        }
        if status != 0 { isAnimating = false }
    }

    private func show(_ image: CGImage?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = image
        CATransaction.commit()
    }

    private func layoutImage() {
        let topLeft = originIsTopLeft
        let area = CGRect(x: 0, y: topLeft ? top : bottom, width: bounds.width, height: max(0, bounds.height - top - bottom))
        var imageFrame = CGRect(origin: .zero, size: area.size)
        if pixelSize.width > 0, pixelSize.height > 0, area.width > 0, area.height > 0 {
            let widthScale = area.width / pixelSize.width
            let heightScale = area.height / pixelSize.height
            let scale = fill ? max(widthScale, heightScale) : min(widthScale, heightScale)
            let size = CGSize(width: pixelSize.width * scale, height: pixelSize.height * scale)
            imageFrame = CGRect(
                x: (area.width - size.width) / 2,
                // Filled: the top edge stays, the bottom is cropped.
                y: fill ? (topLeft ? 0 : area.height - size.height) : (area.height - size.height) / 2,
                width: size.width,
                height: size.height
            )
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        clipLayer.frame = area
        imageLayer.frame = imageFrame
        CATransaction.commit()
    }
}





/// A one-finger drag to the side on a `ZoomableScrollView` at 1x. `onMoved` gets the distance
/// since the drag was recognised, in points; `onEnded` also comes when the system cancels it.
struct SidewaysDrag {
    var canBegin: () -> Bool
    var onBegan: () -> Void
    var onMoved: (CGFloat) -> Void
    var onEnded: () -> Void
}

#if os(macOS)
/// macOS variant of `ZoomableScrollView`: trackpad pinch zooms, drag pans while zoomed,
/// click toggles chrome, double click zooms / hands off to `onDoubleTap`.
struct ZoomableScrollView<Content: View>: View {
    private var content: Content
    private var onTap: ((CGPoint) -> Void)?
    private var onLongPress: ((Bool) -> Void)?
    /// `onLongPress` with the pointer's global location (where the press began).
    private var onLongPressAt: ((Bool, CGPoint) -> Void)?
    private var onDoubleTap: ((CGPoint) -> Bool)?
    private var onContentTap: ((CGPoint, CGSize, CGFloat) -> Bool)?
    private var sidewaysDrag: SidewaysDrag?
    @Binding var isZoomed: Bool

    /// Last pointer position (global): a long press reports no location of its own.
    @State private var pointerLocation: CGPoint = .zero
    /// `pressing` fires on mouse-down: `onLongPressAt` hears of a press only once it was held
    /// 0.6 s (like the iOS recognizer), so a plain click never starts a hold.
    @State private var longPressArm: DispatchWorkItem?
    @State private var longPressReported: CGPoint?
    @State private var scale: CGFloat = 1
    @State private var baseScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var baseOffset: CGSize = .zero
    /// The running drag at 1x: undecided (nil), sideways (true) or something else (false).
    @State private var dragIsSideways: Bool?
    @State private var sidewaysOrigin: CGFloat = 0

    init(isZoomed: Binding<Bool> = .constant(false), onTap: ((CGPoint) -> Void)? = nil, onLongPress: ((Bool) -> Void)? = nil, onLongPressAt: ((Bool, CGPoint) -> Void)? = nil, onDoubleTap: ((CGPoint) -> Bool)? = nil, onContentTap: ((CGPoint, CGSize, CGFloat) -> Bool)? = nil, sidewaysDrag: SidewaysDrag? = nil, @ViewBuilder content: () -> Content) {
        self._isZoomed = isZoomed
        self.onTap = onTap
        self.onLongPress = onLongPress
        self.onLongPressAt = onLongPressAt
        self.onDoubleTap = onDoubleTap
        self.onContentTap = onContentTap
        self.sidewaysDrag = sidewaysDrag
        self.content = content()
    }

    var body: some View {
        GeometryReader { geo in
            content
                .frame(width: geo.size.width, height: geo.size.height)
                .scaleEffect(scale)
                .offset(offset)
                .contentShape(Rectangle())
                .gesture(
                    MagnifyGesture()
                        .onChanged { value in setScale(baseScale * value.magnification) }
                        .onEnded { _ in baseScale = scale }
                )
                .simultaneousGesture(
                    DragGesture(minimumDistance: 4)
                        .onChanged { value in
                            guard scale > 1 else {
                                sidewaysDragChanged(value.translation)
                                return
                            }
                            offset = CGSize(width: baseOffset.width + value.translation.width,
                                            height: baseOffset.height + value.translation.height)
                        }
                        .onEnded { _ in
                            baseOffset = offset
                            if dragIsSideways == true { sidewaysDrag?.onEnded() }
                            dragIsSideways = nil
                        }
                )
                .onTapGesture(count: 2, coordinateSpace: .global) { location in
                    if scale <= 1, let onDoubleTap, onDoubleTap(location) { return }
                    withAnimation(.easeInOut(duration: 0.2)) { setScale(scale > 1 ? 1 : 2.5) }
                    baseScale = scale
                }
                .onTapGesture(count: 1, coordinateSpace: .global) { location in
                    if let onContentTap {
                        // Undo `scaleEffect` (around the centre) and `offset` to get the content's point.
                        let frame = geo.frame(in: .global)
                        let point = CGPoint(
                            x: (location.x - frame.midX - offset.width) / scale + frame.width / 2,
                            y: (location.y - frame.midY - offset.height) / scale + frame.height / 2
                        )
                        let viewportY = frame.height > 0 ? (location.y - frame.minY) / frame.height : 0
                        if onContentTap(point, frame.size, viewportY) { return }
                    }
                    onTap?(location)
                }
                .onLongPressGesture(minimumDuration: 0.6) {
                } onPressingChanged: { pressing in
                    onLongPress?(pressing)
                    reportLocatedLongPress(pressing)
                }
                .onContinuousHover(coordinateSpace: .global) { phase in
                    if case .active(let location) = phase { pointerLocation = location }
                }
                .clipped()
        }
        .onChange(of: isZoomed) { _, zoomed in
            // Parent clears `isZoomed` on page/mode change — reset like the iOS scroll view.
            if !zoomed, scale != 1 { setScale(1); baseScale = 1 }
        }
    }

    private func sidewaysDragChanged(_ translation: CGSize) {
        guard let sidewaysDrag else { return }
        if dragIsSideways == nil {
            guard hypot(translation.width, translation.height) >= 10 else { return }
            let sideways = FeedSwipeScrub.isSideways(x: translation.width, y: translation.height)
                && sidewaysDrag.canBegin()
            dragIsSideways = sideways
            guard sideways else { return }
            sidewaysOrigin = translation.width
            sidewaysDrag.onBegan()
        }
        if dragIsSideways == true { sidewaysDrag.onMoved(translation.width - sidewaysOrigin) }
    }

    private func reportLocatedLongPress(_ pressing: Bool) {
        guard let onLongPressAt else { return }
        longPressArm?.cancel()
        longPressArm = nil
        if pressing {
            let location = pointerLocation
            let arm = DispatchWorkItem {
                longPressReported = location
                onLongPressAt(true, location)
            }
            longPressArm = arm
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: arm)
        } else if let location = longPressReported {
            longPressReported = nil
            onLongPressAt(false, location)
        }
    }

    private func setScale(_ value: CGFloat) {
        scale = min(5, max(1, value))
        if scale <= 1 { offset = .zero; baseOffset = .zero }
        let zoomed = scale > 1
        if isZoomed != zoomed { isZoomed = zoomed }
    }
}
#else
/// A wrapper around UIScrollView that provides pinch-to-zoom and panning for any SwiftUI view.
///
/// Uses a small `UIScrollView` subclass so vertical paging of the parent Feeds `ScrollView`
/// is not swallowed when zoom scale is 1 (pan gesture simply does not begin).
struct ZoomableScrollView<Content: View>: UIViewRepresentable {
    private var content: Content
    private var onTap: ((CGPoint) -> Void)?
    private var onLongPress: ((Bool) -> Void)?
    /// `onLongPress` with the window location where the press began.
    private var onLongPressAt: ((Bool, CGPoint) -> Void)?
    /// Called with the window location first; returning `true` claims the double tap
    /// (e.g. skip), `false` lets it zoom as usual.
    private var onDoubleTap: ((CGPoint) -> Bool)?
    /// Called first with the tap in the content's own coordinates (zoom and scroll taken out),
    /// the content's size and the tap's height in the visible area (0 top … 1 bottom);
    /// returning `true` claims the tap, so `onTap` is not called.
    private var onContentTap: ((CGPoint, CGSize, CGFloat) -> Bool)?
    private var sidewaysDrag: SidewaysDrag?
    @Binding var isZoomed: Bool
    
    init(isZoomed: Binding<Bool> = .constant(false), onTap: ((CGPoint) -> Void)? = nil, onLongPress: ((Bool) -> Void)? = nil, onLongPressAt: ((Bool, CGPoint) -> Void)? = nil, onDoubleTap: ((CGPoint) -> Bool)? = nil, onContentTap: ((CGPoint, CGSize, CGFloat) -> Bool)? = nil, sidewaysDrag: SidewaysDrag? = nil, @ViewBuilder content: () -> Content) {
        self._isZoomed = isZoomed
        self.onTap = onTap
        self.onLongPress = onLongPress
        self.onLongPressAt = onLongPressAt
        self.onDoubleTap = onDoubleTap
        self.onContentTap = onContentTap
        self.sidewaysDrag = sidewaysDrag
        self.content = content()
    }
    
    func makeUIView(context: Context) -> PassThroughZoomScrollView {
        let scrollView = PassThroughZoomScrollView()
        scrollView.delegate = context.coordinator
        scrollView.maximumZoomScale = 5.0
        scrollView.minimumZoomScale = 1.0
        scrollView.bouncesZoom = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        
        let hostedView = context.coordinator.hostingController.view!
        hostedView.translatesAutoresizingMaskIntoConstraints = false
        hostedView.backgroundColor = .clear
        scrollView.addSubview(hostedView)
        
        NSLayoutConstraint.activate([
            hostedView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            hostedView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            hostedView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            hostedView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            
            hostedView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            hostedView.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor)
        ])
        
        // Add double tap to reset
        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)
        
        // Add single tap for UI toggle
        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap) // Ensure double tap takes precedence
        scrollView.addGestureRecognizer(singleTap)
        
        // Add long press
        let longPress = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleLongPress(_:)))
        longPress.minimumPressDuration = 0.6
        scrollView.addGestureRecognizer(longPress)

        // Sideways drag (Feeds: scrub the video). Only where the host asks for it.
        if sidewaysDrag != nil {
            let sideways = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSidewaysPan(_:)))
            sideways.maximumNumberOfTouches = 1
            sideways.delegate = context.coordinator
            scrollView.addGestureRecognizer(sideways)
            context.coordinator.sidewaysPan = sideways
        }
        
        return scrollView
    }
    
    func updateUIView(_ uiView: PassThroughZoomScrollView, context: Context) {
        context.coordinator.hostingController.rootView = content
        context.coordinator.onTap = onTap
        context.coordinator.onLongPress = onLongPress
        context.coordinator.onLongPressAt = onLongPressAt
        context.coordinator.onDoubleTap = onDoubleTap
        context.coordinator.onContentTap = onContentTap
        context.coordinator.sidewaysDrag = sidewaysDrag
        context.coordinator.isZoomed = $isZoomed
        // Parent clears `isZoomed` on page/mode change — reset scale so pan pass-through works again.
        if !isZoomed, uiView.zoomScale != uiView.minimumZoomScale {
            uiView.setZoomScale(uiView.minimumZoomScale, animated: false)
        }
    }
    
    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator(hostingController: UIHostingController(rootView: content), isZoomed: $isZoomed, onTap: onTap, onLongPress: onLongPress, onDoubleTap: onDoubleTap)
        coordinator.onLongPressAt = onLongPressAt
        coordinator.sidewaysDrag = sidewaysDrag
        return coordinator
    }
    
    class Coordinator: NSObject, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        var hostingController: UIHostingController<Content>
        var isZoomed: Binding<Bool>
        var onTap: ((CGPoint) -> Void)?
        var sidewaysDrag: SidewaysDrag?
        weak var sidewaysPan: UIPanGestureRecognizer?
        var onLongPress: ((Bool) -> Void)?
        var onLongPressAt: ((Bool, CGPoint) -> Void)?
        /// Where the running long press began (window coordinates), reported again on its end.
        private var longPressStart: CGPoint = .zero
        var onDoubleTap: ((CGPoint) -> Bool)?
        var onContentTap: ((CGPoint, CGSize, CGFloat) -> Bool)?
        
        init(hostingController: UIHostingController<Content>, isZoomed: Binding<Bool>, onTap: ((CGPoint) -> Void)? = nil, onLongPress: ((Bool) -> Void)? = nil, onDoubleTap: ((CGPoint) -> Bool)? = nil) {
            self.hostingController = hostingController
            self.isZoomed = isZoomed
            self.onTap = onTap
            self.onLongPress = onLongPress
            self.onDoubleTap = onDoubleTap
        }
        
        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            return hostingController.view
        }
        
        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            let zoomed = scrollView.zoomScale > scrollView.minimumZoomScale
            if isZoomed.wrappedValue != zoomed {
                isZoomed.wrappedValue = zoomed
            }
        }
        
        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            let zoomed = scale > scrollView.minimumZoomScale
            if isZoomed.wrappedValue != zoomed {
                isZoomed.wrappedValue = zoomed
            }
        }
        
        @objc func handleSingleTap(_ gesture: UITapGestureRecognizer) {
            if let onContentTap, let hosted = hostingController.view {
                // SwiftUI lays the content out inside the hosting view's safe area.
                let area = hosted.bounds.inset(by: hosted.safeAreaInsets)
                let point = gesture.location(in: hosted)
                let viewportY = gesture.view.map { view in
                    view.bounds.height > 0 ? (gesture.location(in: view).y - view.bounds.minY) / view.bounds.height : 0
                } ?? 0
                if onContentTap(CGPoint(x: point.x - area.minX, y: point.y - area.minY), area.size, viewportY) {
                    return
                }
            }
            let location = gesture.location(in: gesture.view?.window)
            onTap?(location)
        }
        
        @objc func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
            switch gesture.state {
            case .began:
                longPressStart = gesture.location(in: gesture.view?.window)
                onLongPress?(true)
                onLongPressAt?(true, longPressStart)
            case .ended, .cancelled, .failed:
                onLongPress?(false)
                onLongPressAt?(false, longPressStart)
            default:
                break
            }
        }
        
        @objc func handleSidewaysPan(_ gesture: UIPanGestureRecognizer) {
            switch gesture.state {
            case .began:
                // Counted from here: the stretch it took to recognise the drag is no jump.
                gesture.setTranslation(.zero, in: gesture.view)
                sidewaysDrag?.onBegan()
            case .changed:
                sidewaysDrag?.onMoved(gesture.translation(in: gesture.view).x)
            case .ended, .cancelled, .failed:
                sidewaysDrag?.onEnded()
            default:
                break
            }
        }

        /// Clearly sideways at 1x only; everything else stays with the pager and the zoom.
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard gestureRecognizer === sidewaysPan, let pan = sidewaysPan else { return true }
            guard let sidewaysDrag, let scrollView = pan.view as? UIScrollView,
                  scrollView.zoomScale <= scrollView.minimumZoomScale + 0.001 else { return false }
            let velocity = pan.velocity(in: scrollView)
            return FeedSwipeScrub.isSideways(x: velocity.x, y: velocity.y) && sidewaysDrag.canBegin()
        }

        /// The surrounding pager waits for the verdict above, which falls within the first few
        /// points of movement. Without it both could claim a slanted swipe.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            guard gestureRecognizer === sidewaysPan, let own = gestureRecognizer.view,
                  let outer = other.view as? UIScrollView, outer !== own,
                  other === outer.panGestureRecognizer else { return false }
            return own.isDescendant(of: outer)
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard let scrollView = gesture.view as? UIScrollView else { return }
            if scrollView.zoomScale <= scrollView.minimumZoomScale,
               let onDoubleTap, onDoubleTap(gesture.location(in: gesture.view?.window)) {
                return
            }
            
            if scrollView.zoomScale > scrollView.minimumZoomScale {
                scrollView.setZoomScale(scrollView.minimumZoomScale, animated: true)
                isZoomed.wrappedValue = false
            } else {
                // Zoom to localized point
                let pointInView = gesture.location(in: hostingController.view)
                let zoomRect = calculateRectFor(scale: 2.5, center: pointInView, in: scrollView)
                scrollView.zoom(to: zoomRect, animated: true)
                isZoomed.wrappedValue = true
            }
        }
        
        private func calculateRectFor(scale: CGFloat, center: CGPoint, in scrollView: UIScrollView) -> CGRect {
            let width = scrollView.frame.size.width / scale
            let height = scrollView.frame.size.height / scale
            let x = center.x - (width / 2.0)
            let y = center.y - (height / 2.0)
            return CGRect(x: x, y: y, width: width, height: height)
        }
    }
}

/// At zoom == 1, pans do not begin here so Feeds paging + the scrubber own those gestures.
/// Pinch / double-tap zoom and pan-while-zoomed keep working.
final class PassThroughZoomScrollView: UIScrollView {
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer == panGestureRecognizer, zoomScale <= minimumZoomScale + 0.001 {
            // No free pan at 1x — vertical → pager, horizontal → scrubber / other UI.
            return false
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }
}
#endif

func isGIF(_ data: Data) -> Bool {
    return data.count >= 3 && data[0] == 0x47 && data[1] == 0x49 && data[2] == 0x46
}

func isWebP(_ data: Data) -> Bool {
    guard data.count >= 12 else { return false }
    // RIFF....WEBP (bytes 0-3 are "RIFF", bytes 8-11 are "WEBP")
    return data[0] == 0x52 && data[1] == 0x49 && data[2] == 0x46 && data[3] == 0x46 &&
           data[8] == 0x57 && data[9] == 0x45 && data[10] == 0x42 && data[11] == 0x50
}

func isAnimatedData(_ data: Data) -> Bool {
    return isGIF(data) || isWebP(data)
}
#endif // !os(tvOS)

struct ShimmerModifier: ViewModifier {
    @State private var phase: CGFloat = 0
    
    func body(content: Content) -> some View {
        content
            .overlay(
                GeometryReader { geometry in
                    LinearGradient(
                        gradient: Gradient(stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .white.opacity(0.4), location: 0.5),
                            .init(color: .clear, location: 1)
                        ]),
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .scaleEffect(2)
                    .rotationEffect(.degrees(30))
                    .offset(x: -geometry.size.width + (phase * (geometry.size.width * 2.5)))
                }
            )
            .mask(content)
            .onAppear {
                withAnimation(.linear(duration: 1.5).repeatForever(autoreverses: false)) {
                    phase = 1
                }
            }
    }
}


struct SkeletonModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .opacity(0.5)
            .overlay(Color.gray.opacity(0.2))
            .shimmer()
    }
}

// MARK: - Shared UI Components

struct InfoPill: View {
    enum Style {
        /// Light fill + tint label (overlay on thumbnails).
        case outline
        /// Solid tint fill + white label (matches Scene Detail “Resume from …”).
        case filled
    }

    let icon: String?
    let text: String
    var color: Color? = nil
    var style: Style = .outline

    @ObservedObject private var appearanceManager = AppearanceManager.shared

    private var fillColor: Color {
        color ?? appearanceManager.tintColor
    }

    var body: some View {
        HStack(spacing: 4) {
            if let icon = icon, !icon.isEmpty {
                Image(systemName: icon)
                    .font(.caption)
            }
            Text(text)
                .font(.caption)
                .fontWeight(.bold)
        }
        .foregroundStyle(style == .filled ? Color.white : fillColor)
        .padding(.horizontal, style == .filled ? 10 : 8)
        .padding(.vertical, style == .filled ? 5 : 4)
        .background(pillBackground)
        .clipShape(Capsule())
        .overlay {
            if style == .outline {
                Capsule().stroke(fillColor, lineWidth: 0.5)
            }
        }
        .tint(fillColor)
    }

    @ViewBuilder
    private var pillBackground: some View {
        switch style {
        case .filled:
            fillColor
        case .outline:
            ZStack {
                #if os(tvOS)
                Color.black
                #elseif os(macOS)
                Color(nsColor: .windowBackgroundColor)
                #else
                Color(UIColor.systemBackground)
                #endif
                fillColor.opacity(0.1)
            }
        }
    }
}

struct WrappedHStack<Data: RandomAccessCollection, Content: View>: View where Data.Element: Identifiable {
    let items: Data
    let content: (Data.Element) -> Content
    var spacing: CGFloat = 8
    
    @State private var totalHeight: CGFloat = .zero
    
    var body: some View {
        VStack {
            GeometryReader { geometry in
                self.generateContent(in: geometry)
            }
        }
        .frame(height: totalHeight)
    }
    
    private func generateContent(in g: GeometryProxy) -> some View {
        var width = CGFloat.zero
        var height = CGFloat.zero
        
        return ZStack(alignment: .topLeading) {
            ForEach(items) { item in
                self.content(item)
                    .padding([.horizontal, .vertical], 4)
                    .alignmentGuide(.leading, computeValue: { d in
                        if (abs(width - d.width) > g.size.width) {
                            width = 0
                            height -= d.height
                        }
                        let result = width
                        if item.id == self.items.last?.id {
                            width = 0 // last item
                        } else {
                            width -= d.width
                        }
                        return result
                    })
                    .alignmentGuide(.top, computeValue: {d in
                        let result = height
                        if item.id == self.items.last?.id {
                            height = 0 // last item
                        }
                        return result
                    })
            }
        }.background(viewHeightReader($totalHeight))
    }

    private func viewHeightReader(_ binding: Binding<CGFloat>) -> some View {
        return GeometryReader { geometry -> Color in
            let rect = geometry.frame(in: .local)
            DispatchQueue.main.async {
                binding.wrappedValue = rect.size.height
            }
            return .clear
        }
    }
}

// MARK: - Shared Reels Components

struct SidebarButton: View {
    let icon: String
    let label: String
    let count: Int
    var hideCount: Bool = false
    let color: Color
    var action: () -> Void

    var body: some View {
        Button(action: {
            #if !os(tvOS)
            HapticManager.light()
            #endif
            action()
        }) {
            VStack(spacing: 2) {
                Image(systemName: icon)
                    .font(.system(size: 24, weight: .bold))
                    .foregroundColor(color)
                    .shadow(color: .black.opacity(0.8), radius: 2, x: 0, y: 1)
                
                // Fixed height container for the count to prevent shifting
                ZStack {
                    if !hideCount && count > 0 {
                        Text("\(count)")
                            .font(.system(size: 11, weight: .heavy))
                            .foregroundColor(.white)
                            .shadow(color: .black.opacity(0.8), radius: 2, x: 0, y: 1)
                    }
                }
                .frame(height: 12)
            }
            .frame(width: 45, height: 45) // Fixed total height for the button
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct BottomBarButton: View {
    let icon: String
    var count: Int = 0
    var hideCount: Bool = false
    var action: () -> Void

    var body: some View {
        Button(action: {
            #if !os(tvOS)
            HapticManager.light()
            #endif
            action()
        }) {
            Image(systemName: icon)
                #if !os(tvOS)
                .font(.system(size: StashyExpandingDock.iconSize, weight: .semibold))
                #else
                .font(.system(size: 18, weight: .semibold))
                #endif
                .foregroundColor(.white)
                .shadow(color: .black.opacity(0.8), radius: 2, x: 0, y: 1)
                .overlay(alignment: .topTrailing) {
                    if !hideCount && count > 0 {
                        Text("\(count)")
                            .font(.system(size: 11, weight: .black))
                            .foregroundColor(.white)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                            .background(Color.black)
                            .clipShape(Capsule())
                            .overlay(Capsule().stroke(Color.white.opacity(0.5), lineWidth: 0.5))
                            .offset(x: 10, y: -8)
                            .shadow(color: .black.opacity(0.3), radius: 2)
                    }
                }
            #if !os(tvOS)
            .frame(width: StashyExpandingDock.circleSize, height: StashyExpandingDock.circleSize)
            #else
            .frame(width: 40, height: 40)
            #endif
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        #if !os(tvOS)
        .focusEffectDisabled()
        #endif
    }
}

// MARK: - Center Play Button
struct CenterPlayButton: View {
    var action: () -> Void
    
    var body: some View {
        VStack {
            Spacer()
            HStack {
                Spacer()
                Image(systemName: "play.fill")
                    .font(.system(size: 60))
                    .foregroundColor(.white.opacity(0.7))
                    .shadow(radius: 10)
                Spacer()
            }
            Spacer()
        }
        .contentShape(Rectangle())
        .onTapGesture {
            action()
        }
    }
}

// MARK: - Filter Mapper

/// Utility to map and sanitize Stash filters from UI/Saved format to GraphQL-ready Searchable format.
public struct FilterMapper {
    
    /// Main entry point to sanitize a filter dictionary.
    /// - Parameters:
    ///   - dict: The raw filter dictionary (either from saved_filter or UI).
    ///   - isMarker: Whether this is a marker filter (requires nesting some scene criteria).
    /// - Returns: A sanitized dictionary ready for GraphQL.
    public static func sanitize(_ dict: [String: Any], isMarker: Bool = false, entity: Entity? = nil) -> [String: Any] {
        let entity = entity ?? (isMarker ? .markers : nil)
        var newDict = dict
        // Legacy key (Stash renamed movies → groups); the web UI reads it as groups too.
        if let movies = newDict["movies"], newDict["groups"] == nil {
            newDict["groups"] = movies
            newDict.removeValue(forKey: "movies")
        }
        
        // 1. Handle the "c" (criteria) array format used by Stash UI.
        // Build `c` into a side dict first, then overlay remaining GraphQL keys so live-chip
        // fields (e.g. tags) are not overwritten by an empty "any" criterion from `c`.
        if let criteria = newDict["c"] as? [[String: Any]] {
            var fromC: [String: Any] = [:]

            for item in criteria {
                if var key = item["id"] as? String {
                    let outputItem = item

                    // Map "rating" to "rating100" for GraphQL compatibility
                    if key == "rating" { key = "rating100" }

                    // If this is a nested logic node (has its own "c" array), sanitize recursively.
                    // Otherwise, it's a leaf criterion - process it directly using its ID as the field key.
                    let processedItem: Any
                    if outputItem["c"] != nil || outputItem["AND"] != nil || outputItem["OR"] != nil || outputItem["NOT"] != nil {
                        processedItem = sanitize(outputItem, isMarker: false, entity: entity)
                    } else {
                        processedItem = processCriterion(key: key, dict: outputItem, entity: entity)
                    }

                    if isMarker && isSceneSpecificKey(key) {
                        var sceneNested = (fromC["scene_filter"] as? [String: Any]) ?? [:]
                        sceneNested[key] = processedItem
                        fromC["scene_filter"] = sceneNested
                    } else {
                        fromC[key] = processedItem
                    }
                }
            }

            newDict.removeValue(forKey: "c")
            var combined = fromC
            for (k, v) in newDict {
                combined[k] = v
            }
            newDict = combined
        }
        
        // 2. Clean up top-level UI-only keys
        let invalidTopKeys = ["id", "sort", "direction", "mode", "displayMode", "zoomIndex", "sortDirection", "type", "inputType", "criterionOption"]
        for key in invalidTopKeys {
            newDict.removeValue(forKey: key)
        }
        
        // 3. Process all remaining keys recursively
        for (key, value) in newDict {
            // Handle Logic Operators (AND, OR, NOT) which can be Arrays or Dicts
            if ["AND", "OR", "NOT"].contains(key) {
                if let filterArray = value as? [[String: Any]] {
                    newDict[key] = filterArray.map { sanitize($0, isMarker: false, entity: entity) }
                } else if let filterDict = value as? [String: Any] {
                    newDict[key] = sanitize(filterDict, isMarker: false, entity: entity)
                }
                continue
            }
            
            // Handle nested sub-filters (e.g., performers_filter, scene_filter)
            if key.hasSuffix("_filter") || key == "scene_filter" {
                if let subFilter = value as? [String: Any] {
                    // `files_filter` / `folders_filter` are file-level types: their keys are not
                    // the list criteria above, so they pass through untouched.
                    if key == "files_filter" || key == "folders_filter" {
                        newDict[key] = subFilter
                    } else {
                        newDict[key] = sanitize(subFilter, isMarker: false, entity: subFilterEntity(key))
                    }
                }
                continue
            }
            
            // Handle Criterion Input objects (which often have "value", "modifier", etc.)
            if let subDict = value as? [String: Any] {
                newDict[key] = processCriterion(key: key, dict: subDict, entity: entity)
            } else if case .boolean = savedFamily(key, entity: entity), let s = value as? String {
                newDict[key] = castToBool(s)
            }
        }

        omitEmptyMultiIdCriteria(&newDict)
        return newDict
    }

    /// Last step before a query leaves the app. The Folder criterion (scenes, images) lives under
    /// its web UI key `folder` in the app's filters — GraphQL wants it as
    /// `files_filter.parent_folder`. Saved filters (`object_filter`) keep the web UI key.
    public static func queryVariables(_ variables: [String: Any]) -> [String: Any] {
        var out = variables
        for (key, value) in variables
        where key.hasSuffix("_filter") && key != "object_filter" && key != "find_filter" {
            if let filter = value as? [String: Any] { out[key] = performerAgeAsBirthdate(hoistFolder(filter)) }
        }
        return out
    }

    /// Stash ignores `birth_year` and `age` inside a `performers_filter` sub-filter (scenes,
    /// galleries, images…): every scene query with one returns 0, while `birthdate` there and both
    /// keys on `findPerformers` work. Inside every `performers_filter` they are sent as the
    /// `birthdate` range they stand for. Age counts from today (Stash counts from the death
    /// date for a deceased performer).
    static func performerAgeAsBirthdate(_ dict: [String: Any], today: Date = Date(), inSubFilter: Bool = false) -> [String: Any] {
        var out = dict
        for (key, value) in dict {
            guard let nested = value as? [String: Any] else { continue }
            if key == "performers_filter" {
                out[key] = performerAgeAsBirthdate(nested, today: today, inSubFilter: true)
            } else if ["AND", "OR", "NOT"].contains(key) || key.hasSuffix("_filter") {
                out[key] = performerAgeAsBirthdate(nested, today: today, inSubFilter: inSubFilter && ["AND", "OR", "NOT"].contains(key))
            }
        }
        guard inSubFilter else { return out }
        var ranges: [[String: Any]] = []
        if let criterion = out["birth_year"] as? [String: Any], let range = birthdateRange(birthYear: criterion) {
            ranges.append(range)
            out.removeValue(forKey: "birth_year")
        }
        if let criterion = out["age"] as? [String: Any], let range = birthdateRange(age: criterion, today: today) {
            ranges.append(range)
            out.removeValue(forKey: "age")
        }
        for range in ranges {
            if out["birthdate"] == nil {
                out["birthdate"] = range
            } else {
                // One `birthdate` per level: the rest moves one level down, ANDed.
                out = ["birthdate": range, "AND": out]
            }
        }
        return out
    }

    private static let isoDay: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static func intValue(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let d = value as? Double { return Int(d) }
        if let s = value as? String { return Int(s.trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    /// `birth_year` → `birthdate`: a year is the range from 1 January to 31 December.
    static func birthdateRange(birthYear criterion: [String: Any]) -> [String: Any]? {
        let modifier = (criterion["modifier"] as? String) ?? "EQUALS"
        if modifier == "IS_NULL" || modifier == "NOT_NULL" { return ["value": "", "modifier": modifier] }
        guard let year = intValue(criterion["value"]) else { return nil }
        let first = { (y: Int) in String(format: "%04d-01-01", y) }
        let last = { (y: Int) in String(format: "%04d-12-31", y) }
        switch modifier {
        case "EQUALS": return ["value": first(year), "value2": last(year), "modifier": "BETWEEN"]
        case "NOT_EQUALS": return ["value": first(year), "value2": last(year), "modifier": "NOT_BETWEEN"]
        case "GREATER_THAN": return ["value": last(year), "modifier": "GREATER_THAN"]
        case "LESS_THAN": return ["value": first(year), "modifier": "LESS_THAN"]
        case "BETWEEN", "NOT_BETWEEN":
            guard let other = intValue(criterion["value2"]) else { return nil }
            return ["value": first(min(year, other)), "value2": last(max(year, other)), "modifier": modifier]
        default: return nil
        }
    }

    /// `age` → `birthdate`: aged N today means born after today − (N+1) years and on or
    /// before today − N years.
    static func birthdateRange(age criterion: [String: Any], today: Date) -> [String: Any]? {
        let modifier = (criterion["modifier"] as? String) ?? "EQUALS"
        if modifier == "IS_NULL" || modifier == "NOT_NULL" { return ["value": "", "modifier": modifier] }
        guard let age = intValue(criterion["value"]) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let day = calendar.startOfDay(for: today)
        func yearsAgo(_ n: Int) -> Date { calendar.date(byAdding: .year, value: -n, to: day) ?? day }
        func plusDay(_ d: Date) -> Date { calendar.date(byAdding: .day, value: 1, to: d) ?? d }
        let text = { (d: Date) in isoDay.string(from: d) }
        // Born within [earliest, latest] = aged between `young` and `old` today.
        func span(young: Int, old: Int) -> (String, String) { (text(plusDay(yearsAgo(old + 1))), text(yearsAgo(young))) }
        switch modifier {
        case "EQUALS", "NOT_EQUALS":
            let (from, to) = span(young: age, old: age)
            return ["value": from, "value2": to, "modifier": modifier == "EQUALS" ? "BETWEEN" : "NOT_BETWEEN"]
        case "GREATER_THAN":
            // Older than N: born on or before today − (N+1) years.
            return ["value": text(plusDay(yearsAgo(age + 1))), "modifier": "LESS_THAN"]
        case "LESS_THAN":
            // Younger than N: born after today − N years.
            return ["value": text(yearsAgo(age)), "modifier": "GREATER_THAN"]
        case "BETWEEN", "NOT_BETWEEN":
            guard let other = intValue(criterion["value2"]) else { return nil }
            let (from, to) = span(young: min(age, other), old: max(age, other))
            return ["value": from, "value2": to, "modifier": modifier]
        default: return nil
        }
    }

    private static func hoistFolder(_ dict: [String: Any]) -> [String: Any] {
        var out = dict
        for (key, value) in dict {
            if ["AND", "OR", "NOT"].contains(key) || (key.hasSuffix("_filter") && key != "files_filter") {
                if let d = value as? [String: Any] { out[key] = hoistFolder(d) }
            }
        }
        if let folder = out["folder"] as? [String: Any] {
            out.removeValue(forKey: "folder")
            var files = (out["files_filter"] as? [String: Any]) ?? [:]
            files["parent_folder"] = folder
            out["files_filter"] = files
        }
        return out
    }

    /// `INCLUDES` with no ids is Stash UI "Any" — omit the criterion instead of persisting an empty
    /// filter. A criterion that only *excludes* ids is still meaningful ("everything but these"),
    /// so it must survive an empty `value`.
    private static func omitEmptyMultiIdCriteria(_ dict: inout [String: Any]) {
        let keys = ["tags", "studios", "groups", "performers", "galleries", "scenes", "movies"]
        for key in keys {
            guard let criterion = dict[key] as? [String: Any] else { continue }
            // IS_NULL / NOT_NULL ask about the *absence* of any entity — they carry no ids by
            // definition and must not be mistaken for an empty "Any" criterion.
            let modifier = (criterion["modifier"] as? String)?.uppercased() ?? ""
            if modifier == "IS_NULL" || modifier == "NOT_NULL" { continue }
            if idStrings(from: criterion["value"]).isEmpty,
               idStrings(from: criterion["excludes"]).isEmpty {
                dict.removeValue(forKey: key)
            }
        }
        if var nested = dict["scene_filter"] as? [String: Any] {
            omitEmptyMultiIdCriteria(&nested)
            if nested.isEmpty {
                dict.removeValue(forKey: "scene_filter")
            } else {
                dict["scene_filter"] = nested
            }
        }
    }
    
    // MARK: - Private Helpers
    
    private static func isSceneSpecificKey(_ key: String) -> Bool {
        // "tags" is NOT scene-specific for markers — SceneMarkerFilterType has its own
        // top-level "tags" field (the marker's tag). Only truly scene-only fields go here.
        let keys: Set<String> = ["orientation", "duration", "rating100", "organized", "performers", "studios", "movies"]
        return keys.contains(key)
    }
    
    // MARK: - Saved format (Stash web UI) ↔ query format (GraphQL)

    /// The list a filter belongs to. A few keys mean different things per list (`parents` is a
    /// plain studio list on studios but a tag hierarchy on tags).
    public enum Entity: String {
        case scenes, performers, studios, galleries, images, groups, tags, markers
    }

    /// Entity a picked id names, for the `{id, label}` pairs the web UI stores.
    public enum LabelKind: String {
        case tag, studio, performer, group, gallery, scene, folder
    }

    /// How the web UI stores a criterion (`ui/v2.5/src/models/list-filter/criteria`, Stash 0.32+).
    enum SavedFamily {
        case hierarchical(LabelKind)   // {value:{items,excluded,depth}, modifier}
        case performerItems            // {value:{items,excluded}, modifier}
        case labeledIds(LabelKind)     // {value:[{id,label}], modifier}
        case resolution, orientation, gender, circumcised, captions
        case boolean                   // {value:"true"|"false", modifier:EQUALS}  ↔ Bool
        case stringValue               // {value:"…", modifier:EQUALS}  ↔ bare String
        case date, timestamp           // {value:{value,value2}, modifier}
        case stashID                   // {value:{endpoint,stashID}, modifier}
        case phash                     // {value:{value,distance}, modifier}
        case duplicated                // {value:{phash,url,stash_id,title}, modifier:EQUALS}
        case passthrough               // stored as queried (custom_fields, app-only keys)
        case generic                   // numbers → nested range, strings stay flat
    }

    static func savedFamily(_ key: String, entity: Entity?) -> SavedFamily {
        switch key {
        case "tags", "scene_tags", "performer_tags", "children": return .hierarchical(.tag)
        case "parents": return entity == .studios ? .labeledIds(.studio) : .hierarchical(.tag)
        case "studios": return .hierarchical(.studio)
        case "groups", "movies", "containing_groups", "sub_groups": return .hierarchical(.group)
        case "folder", "parent_folder": return .hierarchical(.folder)
        case "performers": return .performerItems
        case "galleries": return .labeledIds(.gallery)
        case "scenes": return .labeledIds(.scene)
        case "resolution", "average_resolution": return .resolution
        case "orientation": return .orientation
        case "gender": return .gender
        case "circumcised": return .circumcised
        case "captions": return .captions
        case "organized", "interactive", "performer_favorite", "filter_favorites", "favorite",
             "ignore_auto_tag", "is_zip", "studio_favorite", "gallery_favorite", "has_image":
            return .boolean
        case "has_markers", "has_chapters", "is_missing": return .stringValue
        case "date", "production_date", "birthdate", "death_date", "career_start", "career_end",
             "scene_date":
            return .date
        case "created_at", "updated_at", "last_played_at", "scene_created_at", "scene_updated_at":
            return .timestamp
        case "stash_id_endpoint": return .stashID
        case "phash_distance": return .phash
        case "duplicated": return .duplicated
        case "custom_fields", "stash_ids_endpoint", "id": return .passthrough
        default: return .generic
        }
    }

    /// `*_filter` sub-filter key → the list it filters.
    static func subFilterEntity(_ key: String) -> Entity? {
        switch key {
        case "scene_filter", "scenes_filter": return .scenes
        case "performers_filter": return .performers
        case "studios_filter": return .studios
        case "galleries_filter": return .galleries
        case "images_filter": return .images
        case "groups_filter", "movies_filter": return .groups
        case "tags_filter": return .tags
        case "markers_filter": return .markers
        default: return nil
        }
    }

    // Value maps, exactly as the web UI writes them (`src/utils/*.ts`).
    static let resolutionLabels: [(label: String, value: String)] = [
        ("144p", "VERY_LOW"), ("240p", "LOW"), ("360p", "R360P"), ("480p", "STANDARD"),
        ("540p", "WEB_HD"), ("720p", "STANDARD_HD"), ("1080p", "FULL_HD"), ("1440p", "QUAD_HD"),
        ("4k", "FOUR_K"), ("5k", "FIVE_K"), ("6k", "SIX_K"), ("7k", "SEVEN_K"), ("8k", "EIGHT_K"),
        ("Huge", "HUGE")
    ]
    static let genderLabels: [(label: String, value: String)] = [
        ("Male", "MALE"), ("Female", "FEMALE"), ("Transgender Male", "TRANSGENDER_MALE"),
        ("Transgender Female", "TRANSGENDER_FEMALE"), ("Intersex", "INTERSEX"),
        ("Non-Binary", "NON_BINARY")
    ]
    static let circumcisedLabels: [(label: String, value: String)] = [("Uncut", "UNCUT"), ("Cut", "CUT")]
    static let orientationLabels: [(label: String, value: String)] = [
        ("Landscape", "LANDSCAPE"), ("Portrait", "PORTRAIT"), ("Square", "SQUARE")
    ]
    static let captionLabels: [(label: String, value: String)] = [
        ("Deutsche", "de"), ("English", "en"), ("Español", "es"), ("Français", "fr"),
        ("Italiano", "it"), ("日本", "ja"), ("한국인", "ko"), ("Holandés", "nl"),
        ("Português", "pt"), ("Русский", "ru"), ("Unknown", "00")
    ]

    /// Saved label or query value (any case, `-`/space/`_` alike) → query value.
    static func queryValue(_ raw: String, in map: [(label: String, value: String)]) -> String? {
        func norm(_ s: String) -> String {
            s.lowercased().replacingOccurrences(of: "-", with: "_").replacingOccurrences(of: " ", with: "_")
        }
        let n = norm(raw)
        return map.first { norm($0.label) == n || norm($0.value) == n }?.value
    }

    /// Query value (or a label already) → the label the web UI saves.
    static func savedLabel(_ raw: String, in map: [(label: String, value: String)]) -> String {
        guard let value = queryValue(raw, in: map) else { return raw }
        return map.first { $0.value == value }?.label ?? raw
    }

    private static func stringList(_ raw: Any?) -> [String] {
        if let s = raw as? String { return [s] }
        return jsonArray(raw).compactMap { item in
            if let s = item as? String { return s }
            if let d = item as? [String: Any] { return (d["id"] as? String) ?? (d["label"] as? String) }
            return nil
        }
    }

    /// "2024-01-31T13:45" / "2024-01-31 13:45:00" → the web UI's "2024-01-31 13:45".
    static func savedTimestamp(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "T", with: " ")
        if t.count >= 16, t.range(of: #"^\d{4}-\d{2}-\d{2} \d{2}:\d{2}"#, options: .regularExpression) != nil {
            return String(t.prefix(16))
        }
        return t
    }

    /// The web UI's "2024-01-31 13:45" → GraphQL "2024-01-31T13:45" (date-only stays as is).
    static func queryTimestamp(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespaces)
        if t.range(of: #"^\d{4}-\d{2}-\d{2} \d{2}:\d{2}"#, options: .regularExpression) != nil {
            return t.replacingOccurrences(of: " ", with: "T")
        }
        return t
    }

    /// Rewrites a query-shaped filter (what the app edits and sends) into the web UI's own
    /// storage format, so a filter saved here opens unchanged in Stash and the other way round.
    ///
    /// The server stores `object_filter` without looking at it; the web UI saves display values
    /// (`"1440p"`, `["Female"]`, `"English"`, ranges nested in `value`) and maps them to GraphQL
    /// only when it queries. `sanitize` is the way back. `label` names an id for the
    /// `{id, label}` pairs (nil → the id, which the web UI re-resolves).
    public static func savedObjectFilter(
        from dict: [String: Any],
        entity: Entity?,
        label: (LabelKind, String) -> String? = { _, _ in nil }
    ) -> [String: Any] {
        var out: [String: Any] = [:]
        for (key, value) in dict {
            if ["AND", "OR", "NOT"].contains(key) {
                if let d = value as? [String: Any] {
                    out[key] = savedObjectFilter(from: d, entity: entity, label: label)
                } else if let arr = value as? [[String: Any]] {
                    out[key] = arr.map { savedObjectFilter(from: $0, entity: entity, label: label) }
                } else {
                    out[key] = value
                }
                continue
            }
            if key == "files_filter", var files = value as? [String: Any] {
                // The web UI's Folder criterion (scenes / images) is `files_filter.parent_folder`.
                if (entity == .scenes || entity == .images), let folder = files["parent_folder"] as? [String: Any] {
                    out["folder"] = savedCriterion(key: "folder", folder, entity: entity, label: label)
                    files.removeValue(forKey: "parent_folder")
                }
                if !files.isEmpty { out[key] = files }
                continue
            }
            if key.hasSuffix("_filter") {
                if let d = value as? [String: Any] {
                    out[key] = savedObjectFilter(from: d, entity: subFilterEntity(key), label: label)
                } else {
                    out[key] = value
                }
                continue
            }
            let savedKey = key == "movies" ? "groups" : key
            out[savedKey] = savedCriterion(key: key, value, entity: entity, label: label)
        }
        return out
    }

    private static func savedCriterion(
        key: String,
        _ value: Any,
        entity: Entity?,
        label: (LabelKind, String) -> String?
    ) -> Any {
        let family = savedFamily(key, entity: entity)
        // Bare scalars (GraphQL `organized: true`, `is_missing: "cover"`).
        guard let criterion = value as? [String: Any] else {
            switch family {
            case .boolean:
                let b = (value as? Bool) ?? ((value as? String)?.lowercased() == "true")
                return ["value": b ? "true" : "false", "modifier": "EQUALS"]
            case .stringValue:
                return ["value": "\(value)", "modifier": "EQUALS"]
            default:
                return value
            }
        }
        var c = criterion
        let modifier = c["modifier"]
        func withModifier(_ v: Any, default def: String? = nil) -> [String: Any] {
            var r: [String: Any] = ["value": v]
            if let modifier { r["modifier"] = modifier } else if let def { r["modifier"] = def }
            return r
        }
        func entries(_ raw: Any?, _ kind: LabelKind) -> [[String: Any]] {
            idStrings(from: raw).map { ["id": $0, "label": label(kind, $0) ?? $0] }
        }
        // Already in the saved shape (a criterion the app never touched): keep it.
        if let v = c["value"] as? [String: Any], v["items"] != nil || v["value"] != nil
            || v["endpoint"] != nil || v["stashID"] != nil {
            return c
        }

        switch family {
        case .hierarchical(let kind):
            var v: [String: Any] = ["items": entries(c["value"], kind), "excluded": entries(c["excludes"], kind)]
            v["depth"] = c["depth"] ?? 0
            return withModifier(v, default: "INCLUDES")
        case .performerItems:
            return withModifier(["items": entries(c["value"], .performer), "excluded": entries(c["excludes"], .performer)],
                                default: "INCLUDES")
        case .labeledIds(let kind):
            let items = entries(c["value"], kind)
            let excluded = entries(c["excludes"], kind)
            // No `excluded` in this shape: an exclude-only criterion becomes EXCLUDES.
            if items.isEmpty, !excluded.isEmpty {
                return ["value": excluded, "modifier": "EXCLUDES"]
            }
            var r = withModifier(items, default: "INCLUDES")
            if !excluded.isEmpty { r["excludes"] = idStrings(from: c["excludes"]) }
            return r
        case .resolution:
            guard let raw = c["value"] as? String else { return c }
            return withModifier(savedLabel(raw, in: resolutionLabels), default: "EQUALS")
        case .orientation:
            return ["value": stringList(c["value"]).map { savedLabel($0, in: orientationLabels) }, "modifier": "EQUALS"]
        case .gender:
            let raw = c["value_list"] ?? c["value"]
            return withModifier(stringList(raw).map { savedLabel($0, in: genderLabels) }, default: "INCLUDES")
        case .circumcised:
            return withModifier(stringList(c["value"]).map { savedLabel($0, in: circumcisedLabels) }, default: "INCLUDES")
        case .captions:
            guard let raw = c["value"] as? String else { return c }
            return withModifier(savedLabel(raw, in: captionLabels), default: "INCLUDES")
        case .boolean, .stringValue:
            if let v = c["value"] {
                let text = (v as? Bool).map { $0 ? "true" : "false" } ?? "\(v)"
                return ["value": text, "modifier": "EQUALS"]
            }
            return c
        case .date, .timestamp:
            let isTime: Bool = { if case .timestamp = family { return true } else { return false } }()
            func fmt(_ x: Any?) -> Any? {
                guard let s = x as? String else { return x }
                return isTime ? savedTimestamp(s) : s
            }
            var inner: [String: Any] = [:]
            if let v = fmt(c["value"]) { inner["value"] = v }
            if let v2 = fmt(c["value2"]) { inner["value2"] = v2 }
            return withModifier(inner, default: isTime ? "GREATER_THAN" : "EQUALS")
        case .stashID:
            var inner: [String: Any] = [:]
            if let e = c["endpoint"] { inner["endpoint"] = e }
            if let id = c["stash_id"] ?? c["value"] { inner["stashID"] = id }
            return withModifier(inner, default: "EQUALS")
        case .phash:
            var inner: [String: Any] = [:]
            if let v = c["value"] { inner["value"] = v }
            inner["distance"] = c["distance"] ?? 0
            return withModifier(inner, default: "EQUALS")
        case .duplicated:
            var inner: [String: Any] = [:]
            for k in ["phash", "url", "stash_id", "title", "distance"] where c[k] != nil { inner[k] = c[k] }
            // App-written `{duplicated: true}` = duplicate phash, as the web UI reads it.
            if inner["phash"] == nil, let d = c["duplicated"] as? Bool { inner["phash"] = d }
            return ["value": inner, "modifier": "EQUALS"]
        case .passthrough:
            return c
        case .generic:
            // Numbers / ratings / durations: the range lives inside `value`.
            let isNumber: (Any?) -> Bool = { $0 is Int || $0 is Double || $0 is NSNumber }
            if isNumber(c["value"]) || isNumber(c["value2"]) {
                var inner: [String: Any] = [:]
                if let v = c["value"] { inner["value"] = v }
                if let v2 = c["value2"] { inner["value2"] = v2 }
                c.removeValue(forKey: "value2")
                c["value"] = inner
                if c["modifier"] == nil { c["modifier"] = "EQUALS" }
                return c
            }
            return c
        }
    }

    private static func processCriterion(key: String, dict: [String: Any], entity: Entity? = nil) -> Any {
        var subDict = dict
        
        // Strip UI-only metadata inside criteria
        for uiKey in ["id", "type", "inputType", "criterionOption"] {
            subDict.removeValue(forKey: uiKey)
        }

        // Shapes whose saved `value` object is not a range or an id list.
        switch savedFamily(key, entity: entity) {
        case .stashID:
            var out: [String: Any] = ["modifier": subDict["modifier"] ?? "EQUALS"]
            if let v = subDict["value"] as? [String: Any] {
                if let e = v["endpoint"] as? String, !e.isEmpty { out["endpoint"] = e }
                if let id = (v["stashID"] ?? v["stash_id"]) as? String, !id.isEmpty { out["stash_id"] = id }
            } else if let id = subDict["value"] as? String, !id.isEmpty {
                out["stash_id"] = id
            }
            if let e = subDict["endpoint"] { out["endpoint"] = e }
            if let id = subDict["stash_id"] { out["stash_id"] = id }
            return out
        case .phash:
            if let v = subDict["value"] as? [String: Any] {
                subDict["value"] = v["value"] ?? ""
                subDict["distance"] = v["distance"] ?? subDict["distance"] ?? 0
            }
            return subDict
        case .duplicated:
            // DuplicationCriterionInput has no modifier.
            if let v = subDict["value"] as? [String: Any] { return v }
            if let s = subDict["value"] as? String { return ["phash": castToBool(s)] }
            subDict.removeValue(forKey: "modifier")
            return subDict
        default:
            break
        }
        
        // Unwrap nested value structures (Stash UI `{ items: [...] }` and Swift `[String]` arrays).
        if let valueDict = subDict["value"] as? [String: Any] {
            if let inner = valueDict["value"] {
                // Ranges (numbers, dates, timestamps) keep both ends inside `value`.
                subDict["value"] = inner
                if let inner2 = valueDict["value2"] { subDict["value2"] = inner2 }
            }
            else if let inner = valueDict["id"] { subDict["value"] = inner }
            else {
                let items = jsonArray(valueDict["items"])
                if !items.isEmpty {
                    subDict["value"] = items
                    if let depth = valueDict["depth"] { subDict["depth"] = depth }
                }
                // The web UI nests its exclusions inside `value` as `excluded`; lift them to the
                // GraphQL-level `excludes` or they are lost on load.
                let excluded = jsonArray(valueDict["excluded"])
                if !excluded.isEmpty {
                    subDict["excludes"] = excluded
                    if subDict["depth"] == nil, let depth = valueDict["depth"] {
                        subDict["depth"] = depth
                    }
                }
            }
        }
        if let vd2 = subDict["value2"] as? [String: Any], let iv2 = vd2["value"] {
            subDict["value2"] = iv2
        }
        if let excludesDict = subDict["excludes"] as? [String: Any] {
            if let inner = excludesDict["value"] { subDict["excludes"] = inner }
            else if let inner = excludesDict["id"] { subDict["excludes"] = inner }
            else {
                let items = jsonArray(excludesDict["items"])
                if !items.isEmpty {
                    subDict["excludes"] = items
                    if subDict["depth"] == nil, let depth = excludesDict["depth"] {
                        subDict["depth"] = depth
                    }
                }
            }
        }
        
        // String extraction fields (Stash API expects simple String for these, not a criterion object)
        // Note: `has_image` is treated as boolean in practice (see booleanFields below).
        let stringExtractionFields: Set<String> = ["is_missing", "has_markers", "has_chapters"]
        if stringExtractionFields.contains(key) {
            if let vd = subDict["value"] as? [String: Any], let inner = vd["value"] as? String { return inner }
            if let valArray = subDict["value"] as? [Any], let first = valArray.first as? String { return first }
            if let s = subDict["value"] as? String { return s }
            if let s = subDict["id"] as? String { return s }
            return ""
        }
        
        // Orientation mapping (must be Uppercased array, no modifier)
        if key == "orientation" {
            if let arr = subDict["value"] as? [Any] {
                subDict["value"] = arr.compactMap { item -> String? in
                    if let s = item as? String { return s.uppercased() }
                    if let obj = item as? [String: Any], let id = obj["id"] as? String { return id.uppercased() }
                    return nil
                }
            } else if let s = subDict["value"] as? String {
                subDict["value"] = [s.uppercased()]
            }
            subDict.removeValue(forKey: "modifier")
        }
        
        // Resolution mapping
        // The web UI saves "1440p" / "4k"; GraphQL wants QUAD_HD / FOUR_K.
        if key == "resolution" || key == "average_resolution" {
            if let s = subDict["value"] as? String {
                subDict["value"] = queryValue(s, in: resolutionLabels) ?? s.uppercased()
            }
        }

        // Saved "Cut" / "Uncut" → CUT / UNCUT.
        if key == "circumcised" {
            subDict["value"] = stringList(subDict["value"]).map { queryValue($0, in: circumcisedLabels) ?? $0.uppercased() }
            if subDict["modifier"] == nil { subDict["modifier"] = "INCLUDES" }
        }

        // Saved ["Female", "Transgender Female"] (or a legacy single value) → value_list enums.
        if key == "gender" {
            let raw = subDict["value_list"] ?? subDict["value"]
            subDict["value_list"] = stringList(raw).map { queryValue($0, in: genderLabels) ?? $0.uppercased() }
            subDict.removeValue(forKey: "value")
            if subDict["modifier"] == nil { subDict["modifier"] = "INCLUDES" }
        }

        // Saved display name ("English") → language code ("en").
        if key == "captions", let s = subDict["value"] as? String {
            subDict["value"] = queryValue(s, in: captionLabels) ?? s
        }

        // Saved "2024-01-31 13:45" → GraphQL "2024-01-31T13:45".
        if case .timestamp = savedFamily(key, entity: entity) {
            if let s = subDict["value"] as? String { subDict["value"] = queryTimestamp(s) }
            if let s = subDict["value2"] as? String { subDict["value2"] = queryTimestamp(s) }
        }
        
        // Integer field casting
        let intFields: Set<String> = ["rating", "rating100", "play_count", "resume_time", "scene_count", "duration", "o_counter", "id"]
        if intFields.contains(key) || key.hasSuffix("_count") {
            if let v = subDict["value"] { subDict["value"] = castToInt(v) }
            if let v = subDict["value2"] { subDict["value2"] = castToInt(v) }
            // GraphQL `IntCriterionInput` requires `value: Int!` (see filters.graphql). Stash’s SQL builder
            // ignores `value` for `IS_NULL` / `NOT_NULL` (pkg/sqlite/sql.go getNumericWhereClause).
            let modStr = subDict["modifier"] as? String
            if modStr == "IS_NULL" || modStr == "NOT_NULL", subDict["value"] == nil {
                subDict["value"] = 0
            }
        }
        
        // Multi-select/ID mapping (`[String]` does not cast to `[Any]` in Swift).
        // Every multi-id field the editor knows (FilterFieldCatalog `.multi` / `.hierarchicalMulti`).
        // `performer_tags` / `scene_tags` were missing: a saved filter's `{id, label}` items then
        // reached the server as maps ("cannot use map as ID") once the criteria document sent them.
        let multiSelectFields: Set<String> = [
            "performers", "studios", "tags", "galleries", "scenes", "groups", "movies",
            "performer_tags", "scene_tags", "parents", "children", "containing_groups", "sub_groups",
            "folder", "parent_folder"
        ]
        if multiSelectFields.contains(key) {
            if subDict["value"] != nil {
                subDict["value"] = idStrings(from: subDict["value"])
            }
            if subDict["excludes"] != nil {
                subDict["excludes"] = idStrings(from: subDict["excludes"])
            }
            // HierarchicalMultiCriterionInput requires optional `depth`; MultiCriterionInput (performers etc.) rejects it.
            // Empty value is "Any" and is dropped later — don't persist `depth` on a blank criterion.
            let hierarchicalFields: Set<String> = [
                "tags", "studios", "groups", "movies",
                "performer_tags", "scene_tags", "containing_groups", "sub_groups",
                "folder", "parent_folder"
            ]
            if hierarchicalFields.contains(key) {
                if subDict["depth"] == nil, !idStrings(from: subDict["value"]).isEmpty {
                    subDict["depth"] = 0
                }
            } else if key == "parents" || key == "children" {
                // Tag parents / children are hierarchical; studio parents are a plain
                // MultiCriterionInput that rejects `depth`.
                if entity == .studios { subDict.removeValue(forKey: "depth") }
            } else {
                subDict.removeValue(forKey: "depth")
            }
        }
        
        
        // Boolean field flattening (Stash API expects simple Bool for these, not a criterion object)
        let booleanFields: Set<String> = ["interactive", "organized", "favorite", "performer_favorite", "studio_favorite", "gallery_favorite", "filter_favorites", "has_image", "ignore_auto_tag", "is_zip"]
        if booleanFields.contains(key) {
            if let v = subDict["value"] {
                return castToBool(v)
            }
        }
        
        return subDict
    }
    
    private static func castToBool(_ val: Any) -> Bool {
        if let b = val as? Bool { return b }
        if let s = val as? String {
            return s.lowercased() == "true" || s == "1" || s.lowercased() == "yes"
        }
        if let i = val as? Int { return i != 0 }
        return false
    }
    
    private static func castToInt(_ val: Any) -> Any {
        if let i = val as? Int { return i }
        if let d = val as? Double { return Int(d) }
        if let s = val as? String, let i = Int(s) { return i }
        return val
    }
    
    
    /// JSON arrays decoded as `[String]` / `[[String: Any]]` do not succeed `as? [Any]`.
    public static func jsonArray(_ value: Any?) -> [Any] {
        guard let value else { return [] }
        if let arr = value as? [Any] { return arr }
        if let arr = value as? [String] { return arr }
        if let arr = value as? [Int] { return arr }
        if let arr = value as? [[String: Any]] { return arr }
        if let ns = value as? NSArray { return ns.map { $0 as Any } }
        return []
    }

    public static func idString(from value: Any) -> String? {
        if let s = value as? String {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        if let i = value as? Int { return String(i) }
        if let n = value as? NSNumber { return String(n.intValue) }
        if let obj = value as? [String: Any] {
            if let id = obj["id"] { return idString(from: id) }
            if let inner = obj["value"] { return idString(from: inner) }
        }
        return nil
    }

    /// IDs from a criterion `value` / `items` / single string or number.
    public static func idStrings(from value: Any?) -> [String] {
        guard let value else { return [] }
        if let d = value as? [String: Any] {
            if d["items"] != nil { return idStrings(from: d["items"]) }
            if d["id"] != nil { return idStrings(from: d["id"]) }
        }
        let arr = jsonArray(value)
        if !arr.isEmpty {
            return arr.compactMap { idString(from: $0) }
        }
        if let s = idString(from: value) { return [s] }
        return []
    }
}


#if !os(tvOS)
struct StashSyncCard: View {
    var showVideoAnalysis: Bool = true
    @ObservedObject var stashSync = StashSyncManager.shared
    @ObservedObject var videoManager = StashVideoSyncManager.shared
    @ObservedObject var appearanceManager = AppearanceManager.shared
    @ObservedObject var handyManager = HandyManager.shared
    @ObservedObject var buttplugManager = ButtplugManager.shared
    @ObservedObject var loveSpouseManager = LoveSpouseManager.shared
    @State private var isChannelsExpanded = false

    private var isSceneSyncActive: Bool {
        handyManager.isStashSyncMode || buttplugManager.isStashSyncMode || loveSpouseManager.isStashSyncMode || stashSync.isActive
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(AIMotionCopy.name)
                .font(.title3)
                .fontWeight(.semibold)
                .padding(.horizontal, 12)
                .padding(.top, 8)

            Group {
                if isSceneSyncActive {
                    VStack(alignment: .leading, spacing: 12) {
                        if showVideoAnalysis {
                            let combined = videoManager.currentIntensity
                            VStack(alignment: .leading, spacing: 8) {
                                Button {
                                    withAnimation(.spring(duration: 0.25)) {
                                        isChannelsExpanded.toggle()
                                    }
                                } label: {
                                    VStack(alignment: .leading, spacing: 8) {
                                        HStack {
                                            Text(tr("combined_output"))
                                                .font(.subheadline.weight(.bold))
                                            Spacer()
                                            Text("\(Int(combined * 100))%")
                                                .font(.subheadline.weight(.bold).monospacedDigit())
                                            Image(systemName: isChannelsExpanded ? "chevron.up" : "chevron.down")
                                                .font(.system(size: 10, weight: .bold))
                                                .foregroundColor(appearanceManager.tintColor)
                                                .padding(6)
                                                .background(appearanceManager.tintColor.opacity(0.12))
                                                .clipShape(Circle())
                                        }
                                        GeometryReader { geo in
                                            ZStack(alignment: .leading) {
                                                Rectangle().fill(Color.gray.opacity(0.15))
                                                Rectangle().fill(appearanceManager.tintColor)
                                                    .frame(width: max(0, geo.size.width * CGFloat(combined)))
                                                    .animation(.linear(duration: 0.1), value: combined)
                                            }.clipShape(Capsule())
                                        }.frame(height: 7)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                if isChannelsExpanded {
                                    VStack(alignment: .leading, spacing: 8) {
                                        compactBar(label: tr("hip_body"), value: videoManager.hipIntensity, color: appearanceManager.tintColor)
                                        compactBar(label: tr("pelvis"), value: videoManager.pelvisIntensity, color: .orange)
                                        compactBar(label: tr("head_neck"), value: videoManager.headIntensity, color: .blue)
                                        compactBar(label: tr("wrist_arm"), value: videoManager.wristIntensity, color: .purple)
                                        compactBar(label: tr("horizontal"), value: videoManager.horzIntensity, color: .green)
                                    }
                                    .transition(.opacity.combined(with: .move(edge: .top)))
                                }
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.appBackground)
                            .clipShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.card, style: .continuous))
                        }

                        VStack(spacing: 4) {
                            HStack {
                                Text(tr("motion_sensitivity"))
                                    .font(.subheadline.weight(.bold))
                                Spacer()
                                Text("\(Int(videoManager.sensitivity * 50))%")
                                    .font(.subheadline.weight(.bold).monospacedDigit())
                            }
                            Slider(value: $videoManager.sensitivity, in: 0.1...2.0)
                                .tint(.orange)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.appBackground)
                        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.card, style: .continuous))

                        let anyDeviceEnabled = handyManager.isEnabled || buttplugManager.isEnabled || loveSpouseManager.isEnabled
                        if anyDeviceEnabled {
                            HStack(spacing: 8) {
                                if handyManager.isEnabled {
                                    deviceTogglePill(
                                        label: tr("handy"),
                                        icon: handyManager.isStashSyncMode ? "hand.tap.fill" : "hand.tap",
                                        isOn: $handyManager.isStashSyncMode
                                    )
                                }
                                if buttplugManager.isEnabled {
                                    deviceTogglePill(
                                        label: tr("intiface"),
                                        icon: buttplugManager.isStashSyncMode ? "cable.connector.fill" : "cable.connector",
                                        isOn: $buttplugManager.isStashSyncMode
                                    )
                                }
                                if loveSpouseManager.isEnabled {
                                    deviceTogglePill(
                                        label: "LoveSpouse",
                                        icon: loveSpouseManager.isStashSyncMode ? "antenna.radiowaves.left.and.right.circle.fill" : "antenna.radiowaves.left.and.right",
                                        isOn: $loveSpouseManager.isStashSyncMode
                                    )
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                } else {
                    Button {
                        HapticManager.medium()
                        StashSyncManager.shared.toggle()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "bolt.horizontal.fill")
                            Text(tr("activate_on_scene"))
                        }
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .foregroundColor(Color.onAppTint)
                        .background(appearanceManager.tintColor)
                        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.button, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
        .background(Color.secondaryAppBackground)
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.card))
        .cardShadow()
        .onChange(of: handyManager.isStashSyncMode) { _, _ in updateSyncState() }
        .onChange(of: buttplugManager.isStashSyncMode) { _, _ in updateSyncState() }
        .onChange(of: loveSpouseManager.isStashSyncMode) { _, _ in updateSyncState() }
    }

    private func updateSyncState() {
        let anyActive = handyManager.isStashSyncMode || buttplugManager.isStashSyncMode || loveSpouseManager.isStashSyncMode
        if anyActive {
            stashSync.start()
        } else {
            stashSync.stop()
        }
    }

    @ViewBuilder
    private func compactBar(label: String, value: Float, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label).font(.caption).foregroundColor(.secondary)
                Spacer()
                Text("\(Int(value * 100))%").font(.caption.monospacedDigit()).foregroundColor(.secondary)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.gray.opacity(0.15))
                    Rectangle().fill(color)
                        .frame(width: max(0, geo.size.width * CGFloat(value)))
                        .animation(.linear(duration: 0.1), value: value)
                }.clipShape(Capsule())
            }.frame(height: 5)
        }
    }

    @ViewBuilder
    private func deviceTogglePill(label: String, icon: String, isOn: Binding<Bool>) -> some View {
        Button {
            HapticManager.medium()
            isOn.wrappedValue.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: icon)
                Text(isOn.wrappedValue ? tr("action_sync_on") : label)
            }
            .font(.caption)
            .fontWeight(.bold)
            .foregroundColor(isOn.wrappedValue ? .white : Color.pillAccent)
            .padding(.horizontal, 8)
            .frame(minWidth: 92, minHeight: 28)
            .background(isOn.wrappedValue ? Color.green : appearanceManager.tintColor.opacity(0.1))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct SyncBadge: View {
    let isVisible: Bool
    let icon: String
    let color: Color
    
    var body: some View {
        Image(systemName: icon)
            .font(.caption2)
            .foregroundColor(isVisible ? color : .secondary.opacity(0.3))
            .padding(6)
            .background(isVisible ? color.opacity(0.1) : Color.clear)
            .clipShape(Circle())
    }
}

private struct DeviceStatusDot: View {
    let isConnected: Bool
    let name: String
    
    var body: some View {
        if isConnected {
            Circle()
                .fill(Color.green)
                .frame(width: 6, height: 6)
        }
    }
}

struct StashSyncSheet: View {
    var showVideoAnalysis: Bool = true
    @ObservedObject var stashSync = StashSyncManager.shared
    @ObservedObject var videoManager = StashVideoSyncManager.shared
    @ObservedObject var appearanceManager = AppearanceManager.shared
    @ObservedObject var handyManager = HandyManager.shared
    @ObservedObject var buttplugManager = ButtplugManager.shared
    @ObservedObject var loveSpouseManager = LoveSpouseManager.shared
    @Environment(\.stashyDismiss) var dismiss
    @State private var isChannelsExpanded = false
    
    var body: some View {
        NavigationView {
            List {
                Section {
                    stashyScrollingSectionHeader(tr("connected_devices"))
                    if handyManager.isEnabled {
                        Toggle(isOn: $handyManager.isStashSyncMode) {
                            HStack(spacing: 12) {
                                Image(systemName: "bolt.horizontal.fill")
                                    .foregroundColor(handyManager.isStashSyncMode ? .orange : .secondary)
                                Text(tr("handy_2"))
                            }
                        }
                        .stashyGroupedSettingsRow()
                    }
                    if buttplugManager.isEnabled {
                        Toggle(isOn: $buttplugManager.isStashSyncMode) {
                            HStack(spacing: 12) {
                                Image(systemName: "bolt.horizontal.fill")
                                    .foregroundColor(buttplugManager.isStashSyncMode ? .orange : .secondary)
                                Text(tr("intiface"))
                            }
                        }
                        .stashyGroupedSettingsRow()
                    }
                    if loveSpouseManager.isEnabled {
                        Toggle(isOn: $loveSpouseManager.isStashSyncMode) {
                            HStack(spacing: 12) {
                                Image(systemName: "bolt.horizontal.fill")
                                    .foregroundColor(loveSpouseManager.isStashSyncMode ? .orange : .secondary)
                                Text("LoveSpouse")
                            }
                        }
                        .stashyGroupedSettingsRow()
                    }
                }
                if showVideoAnalysis {
                Section {
                    stashyScrollingSectionHeader(tr("live_signal_analysis"))
                    VStack(spacing: 10) {
                        // Combined banner
                        let combined = videoManager.currentIntensity
                        Button(action: { withAnimation(.spring(duration: 0.25)) { isChannelsExpanded.toggle() } }) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Label(tr("combined_output"), systemImage: "waveform").font(.caption2)
                                    Spacer()
                                    Text("\(Int(combined * 100))%").font(.caption2).monospacedDigit()
                                    Image(systemName: isChannelsExpanded ? "chevron.up" : "chevron.down")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundColor(appearanceManager.tintColor)
                                        .padding(4)
                                        .background(appearanceManager.tintColor.opacity(0.12))
                                        .clipShape(Circle())
                                }.foregroundColor(.secondary)
                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        Rectangle().fill(Color.gray.opacity(0.1)).frame(height: 12)
                                        Rectangle().fill(appearanceManager.tintColor)
                                            .frame(width: max(0, geo.size.width * CGFloat(combined)), height: 12)
                                            .animation(.linear(duration: 0.1), value: combined)
                                    }.clipShape(Capsule())
                                }.frame(height: 12)
                            }
                        }.buttonStyle(.plain)

                        // Individual channels
                        if isChannelsExpanded {
                            VStack(spacing: 10) {
                                signalBar(label: tr("hip_body"), icon: "figure.walk",         value: videoManager.hipIntensity,    color: appearanceManager.tintColor)
                                signalBar(label: tr("pelvis"),     icon: "figure.stand",         value: videoManager.pelvisIntensity, color: .orange)
                                signalBar(label: tr("head_neck"),icon: "person.bust",          value: videoManager.headIntensity,   color: .blue)
                                signalBar(label: tr("wrist_arm"),icon: "hand.raised",          value: videoManager.wristIntensity,  color: .purple)
                                signalBar(label: tr("horizontal"), icon: "arrow.left.and.right", value: videoManager.horzIntensity,   color: .green)
                            }
                            .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    }
                    .padding(.vertical, 8)
                    .stashyGroupedSettingsRow()
                }
                } // showVideoAnalysis
                Section {
                    stashyScrollingSectionHeader(tr("analysis_sensitivity"))
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(tr("motion_analysis"))
                            Spacer()
                            Text("\(Int(videoManager.sensitivity * 50))%").foregroundColor(.secondary)
                        }
                        Slider(value: $videoManager.sensitivity, in: 0.1...2.0).tint(.orange)
                    }
                    .padding(.vertical, 4)
                    .stashyGroupedSettingsRow()
                }
                Section {
                    stashyScrollingSectionHeader(tr("optical_flow_smoothing"))
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(tr("smoothing"))
                            Spacer()
                            Text("\(Int(videoManager.smoothing * 100))%").foregroundColor(.secondary)
                        }
                        Slider(value: $videoManager.smoothing, in: 0.0...0.9).tint(.orange)
                    }
                    .stashyGroupedSettingsRow()
                }
            }
            .stashySettingsList()
            .stashyModalSheetChrome(AIMotionCopy.name, onBack: {
                if handyManager.isStashSyncMode || buttplugManager.isStashSyncMode || loveSpouseManager.isStashSyncMode {
                    stashSync.isActive = true
                } else {
                    stashSync.isActive = false
                }
                dismiss()
            }) {
                StashyChromeTrailingTextButton(title: tr("action_done")) {
                    if handyManager.isStashSyncMode || buttplugManager.isStashSyncMode || loveSpouseManager.isStashSyncMode {
                        stashSync.isActive = true
                    } else {
                        stashSync.isActive = false
                    }
                    dismiss()
                }
            }
        }
        .applyAppBackground()
        .onChange(of: handyManager.isStashSyncMode) { _, _ in syncSheetState() }
        .onChange(of: buttplugManager.isStashSyncMode) { _, _ in syncSheetState() }
        .onChange(of: loveSpouseManager.isStashSyncMode) { _, _ in syncSheetState() }
    }

    private func syncSheetState() {
        let anyActive = handyManager.isStashSyncMode || buttplugManager.isStashSyncMode || loveSpouseManager.isStashSyncMode
        if anyActive { stashSync.start() } else { stashSync.stop() }
    }

    @ViewBuilder
    private func signalBar(label: String, icon: String, value: Float, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label(label, systemImage: icon).font(.caption2)
                Spacer()
                Text("\(Int(value * 100))%").font(.caption2).monospacedDigit()
            }.foregroundColor(.secondary)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.gray.opacity(0.1)).frame(height: 8)
                    Rectangle().fill(color).frame(width: max(0, geo.size.width * CGFloat(value)), height: 8)
                        .animation(.linear(duration: 0.1), value: value)
                }.clipShape(Capsule())
            }.frame(height: 8)
        }
    }
}
#endif

// MARK: - Lazy navigation destination

/// `NavigationLink(destination:)` baut sein Ziel sofort mit, in einem Grid also für
/// jede sichtbare Zelle beim Scrollen. Für schwere Ziele (Detailseiten mit eigenem
/// `StashDBViewModel`) ist das der Unterschied zwischen flüssig und stockend.
/// `LazyView` hält nur die Closure; das Ziel entsteht erst beim Push.
struct LazyView<Content: View>: View {
    let build: () -> Content

    init(_ build: @escaping () -> Content) {
        self.build = build
    }

    var body: Content {
        build()
    }
}

/// `value / total` for progress bars, scrubbers and marker dots, clamped to 0…1. Any NaN or
/// infinite input (an engine reporting `duration = .nan` before its probe, an infinite live
/// duration) yields 0, never a NaN: a NaN that reaches `frame(width:)` / `offset` / `position`
/// throws in Core Animation (`CALayer setPosition`) and takes the app down.
enum PlaybackFraction {
    static func of(_ value: Double, in total: Double) -> Double {
        guard value.isFinite, total.isFinite, total > 0 else { return 0 }
        let fraction = value / total
        guard fraction.isFinite else { return 0 }
        return min(max(fraction, 0), 1)
    }

    static func cgFloat(_ value: Double, in total: Double) -> CGFloat {
        CGFloat(of(value, in: total))
    }
}

// MARK: - Scene title normalizer

/// Turns a file-name-like scene title ("barbellinaa s pov sex tape.mp4") into a readable one
/// ("Barbellinaa's POV Sex Tape"). Pure and idempotent; used by the "Normalize" button in the
/// scene edit sheet (Android twin: `data/SceneTitleNormalizer.kt`, same rules).
enum SceneTitleNormalizer {
    private static let extensions = "mp4|m4v|mkv|mov|avi|wmv|webm|flv|ts|mpg|mpeg|jpg|jpeg|png|gif|webp"
    private static let noiseTokens: Set<String> = [
        "480p", "720p", "1080p", "2160p", "4k", "uhd", "hd", "hevc", "h264", "h265", "x264", "x265", "webrip"
    ]
    private static let acronyms: Set<String> = ["pov", "bbc", "milf", "dp", "joi", "asmr", "vr", "hd"]
    private static let smallWords: Set<String> = [
        "a", "an", "the", "and", "or", "of", "in", "on", "with", "to", "for", "at", "by", "her", "his"
    ]
    private static let negatable: Set<String> = [
        "don", "can", "won", "isn", "doesn", "didn", "wasn", "aren", "couldn", "wouldn", "shouldn"
    ]

    private static func strippingExtension(_ text: String) -> String {
        text.replacingOccurrences(of: "\\.(\(extensions))$", with: "", options: [.regularExpression, .caseInsensitive])
    }

    private static func hasKnownExtension(_ text: String) -> Bool {
        text.range(of: "\\.(\(extensions))$", options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func collapsed(_ text: String) -> String {
        text.replacingOccurrences(of: "[ \\t\\r\\n]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func normalized(_ input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }

        var text = strippingExtension(trimmed).trimmingCharacters(in: .whitespacesAndNewlines)
        let hadSpaces = text.rangeOfCharacter(from: .whitespacesAndNewlines) != nil
        let separatorCount = text.filter { $0 == "_" || $0 == "-" || $0 == "+" || $0 == "." }.count
        text = text.replacingOccurrences(of: "_", with: " ")
        // Release tags first, before "-" can be taken for a space.
        text = text.replacingOccurrences(of: "(?i)\\bweb[-_. ]?dl\\b", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(
            of: "(?i)[\\[(]\\s*(480p|720p|1080p|2160p|4k|uhd|hd)\\s*[\\])]", with: " ", options: .regularExpression)

        text = text.replacingOccurrences(
            of: "(?<=\\p{L})\\.(?=[\\p{L}\\p{N}])|(?<=\\p{N})\\.(?=\\p{L})", with: " ", options: .regularExpression)
        if !hadSpaces && separatorCount >= 2 {
            text = text.replacingOccurrences(
                of: "(?<=[\\p{L}\\p{N}])[-+](?=[\\p{L}\\p{N}])", with: " ", options: .regularExpression)
        }

        var tokens = collapsed(text).split(separator: " ").map(String.init)
        tokens = tokens.filter { !noiseTokens.contains($0.lowercased()) }

        // Lost apostrophes: "barbellinaa s" -> "barbellinaa's", "don t" -> "don't".
        var merged: [String] = []
        for token in tokens {
            if let last = merged.last, last.last?.isLetter == true {
                if token == "s" { merged[merged.count - 1] = last + "'s"; continue }
                if token == "t", negatable.contains(last.lowercased()) { merged[merged.count - 1] = last + "'t"; continue }
            }
            merged.append(token)
        }

        let cased = merged.enumerated().map { index, token in titleCased(token, isFirst: index == 0) }
        let result = cased.joined(separator: " ")
        return result.isEmpty ? trimmed : result
    }

    private static func titleCased(_ token: String, isFirst: Bool) -> String {
        // Mixed / upper case words (POV, iPhone, Nice) stay as they are.
        if token.contains(where: { $0.isUppercase }) { return token }
        let core = token.trimmingCharacters(in: CharacterSet.letters.inverted).lowercased()
        if acronyms.contains(core) { return token.uppercased() }
        if !isFirst && smallWords.contains(core) { return token }
        guard let start = token.firstIndex(where: { $0.isLetter || $0.isNumber }), token[start].isLetter else { return token }
        return token[..<start] + token[start].uppercased() + token[token.index(after: start)...]
    }

    /// Lighter rule for the description: trim, drop a file extension when the whole text is one
    /// file-name-like line, collapse whitespace runs inside lines. Line breaks and casing stay.
    static func normalizedDescription(_ input: String) -> String {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return text }
        if !text.contains("\n"), hasKnownExtension(text) {
            let stripped = strippingExtension(text).trimmingCharacters(in: .whitespacesAndNewlines)
            if !stripped.isEmpty { text = stripped }
        }
        let lines = text.components(separatedBy: "\n").map { line in
            line.replacingOccurrences(of: "[ \\t\\r]+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Image viewing options

/// How an image fills the space it is shown in: the fullscreen viewer on iOS / macOS, the
/// viewer and the slideshow on Apple TV. Android: `ImageScalingMode` in `data/ImageViewing.kt`.
enum ImageScalingMode: String, CaseIterable, Identifiable {
    /// The whole image, with bars where the shapes differ.
    case fit
    /// Covers the space, cropping what does not fit.
    case fill
    /// Fills when image and space are both upright or both wide, fits otherwise.
    case auto

    static let key = "images_fullscreen_scaling"
    /// The former switch: on = `auto`, off = `fit`.
    static let legacyImmersiveKey = "images_fullscreen_immersive"
    /// Feeds › Clips has its own value, apart from Images.
    static let clipsKey = "feeds_clips_scaling"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fit: return tr("scaling_fit")
        case .fill: return tr("scaling_fill")
        case .auto: return tr("automatic")
        }
    }

    /// The stored mode; nothing stored takes the former Immersive switch (Apple TV: `fit`).
    static func resolve(_ raw: String) -> ImageScalingMode {
        if let mode = ImageScalingMode(rawValue: raw) { return mode }
        #if os(tvOS)
        return .fit
        #else
        if let immersive = UserDefaults.standard.object(forKey: legacyImmersiveKey) as? Bool, !immersive {
            return .fit
        }
        return .auto
        #endif
    }

    /// Feeds › Clips: the stored mode; nothing stored takes the Feeds Immersive switch.
    static func resolveClips(_ raw: String) -> ImageScalingMode {
        if let mode = ImageScalingMode(rawValue: raw) { return mode }
        let immersive = UserDefaults.standard.object(forKey: "ReelsFillHeight") as? Bool ?? true
        return immersive ? .auto : .fit
    }

    func fills(mediaIsPortrait: Bool, spaceIsPortrait: Bool) -> Bool {
        switch self {
        case .fit: return false
        case .fill: return true
        case .auto: return mediaIsPortrait == spaceIsPortrait
        }
    }
}

/// What shows around an image that does not cover its space.
enum ImageBackdropMode: String, CaseIterable, Identifiable {
    case black
    /// The image's own average colour.
    case match

    static let key = "images_background"
    /// Cards that show the whole image instead of a cropped one.
    static let gridFitKey = "images_grid_fit"
    static let keepRatingKey = "images_fullscreen_keep_rating"
    /// Feeds › Clips has its own values, apart from Images.
    static let clipsKey = "feeds_clips_background"
    static let clipsKeepRatingKey = "feeds_clips_keep_rating"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .black: return tr("black")
        case .match: return tr("match_image")
        }
    }

    static func resolve(_ raw: String) -> ImageBackdropMode { ImageBackdropMode(rawValue: raw) ?? .black }
}

/// Average colours of images, worked out once per URL from the cached (small) image.
@MainActor
enum ImageAverageColorStore {
    private static var colors: [URL: Color] = [:]
    private static var order: [URL] = []

    static func cached(_ url: URL) -> Color? { colors[url] }

    static func color(for url: URL) async -> Color? {
        if let color = colors[url] { return color }
        guard let image = await ImageLoader.uiImage(for: url), let cgImage = image.cgImage else { return nil }
        let color = await Task.detached(priority: .utility) { average(of: cgImage) }.value
        guard let color else { return nil }
        colors[url] = color
        order.append(url)
        if order.count > 400 { colors[order.removeFirst()] = nil }
        return color
    }

    /// The image drawn into one pixel.
    nonisolated private static func average(of image: CGImage) -> Color? {
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Color(.sRGB, red: Double(pixel[0]) / 255, green: Double(pixel[1]) / 255, blue: Double(pixel[2]) / 255, opacity: 1)
    }
}

/// The colour behind an image, by the Background setting. `url` is the image's small version.
struct ImageBackdrop: View {
    let url: URL?
    /// Shown for "Black" and until the image's colour is known.
    var fallback: Color = .black

    @AppStorage private var modeRaw: String
    @State private var matched: Color?

    /// `key`: the Background setting to follow (Images, or Feeds › Clips' own).
    init(url: URL?, fallback: Color = .black, key: String = ImageBackdropMode.key) {
        self.url = url
        self.fallback = fallback
        _modeRaw = AppStorage(wrappedValue: "", key)
    }

    private var mode: ImageBackdropMode { ImageBackdropMode.resolve(modeRaw) }

    var body: some View {
        Group {
            switch mode {
            case .black: fallback
            case .match: matched ?? url.flatMap { ImageAverageColorStore.cached($0) } ?? fallback
            }
        }
        .task(id: MatchKey(url: url, on: mode == .match)) {
            guard mode == .match, let url else { matched = nil; return }
            matched = ImageAverageColorStore.cached(url)
            if matched == nil { matched = await ImageAverageColorStore.color(for: url) }
        }
    }

    private struct MatchKey: Equatable {
        let url: URL?
        let on: Bool
    }
}
