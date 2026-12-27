//
//  CatalogQuickFilters.swift
//  stashy
//
//  Quick sort strip and active-filter chips above every catalog list, plus the quick-filter
//  card at the top of the filter sheets. Everything reads and writes the same
//  `FilterCriteriaDocument`, so a quick chip, the active-filter chip and the advanced editor
//  always show the same criterion.
//

#if !os(tvOS)
import SwiftUI

// MARK: - Sort options

/// Every catalog sort enum already exposes Stash's `sort` field and direction.
protocol CatalogQuickSortable: CaseIterable, Hashable {
    var sortField: String { get }
    var direction: String { get }
    /// The field the quick sort strip keys on; `sortField` unless a sort is stashy's own.
    var quickSortField: String { get }
}

extension CatalogQuickSortable {
    var quickSortField: String { sortField }
}

extension StashDBViewModel.SceneSortOption: CatalogQuickSortable {
    /// For You is sent to the server as nothing (the list answers it); in the strip it is its own field.
    var quickSortField: String { self == .forYou ? CatalogQuickSortCatalog.forYouField : sortField }
}
extension StashDBViewModel.PerformerSortOption: CatalogQuickSortable {}
extension StashDBViewModel.StudioSortOption: CatalogQuickSortable {}
extension StashDBViewModel.TagSortOption: CatalogQuickSortable {}
extension StashDBViewModel.GallerySortOption: CatalogQuickSortable {}
extension StashDBViewModel.ImageSortOption: CatalogQuickSortable {}
extension StashDBViewModel.GroupSortOption: CatalogQuickSortable {}
extension StashDBViewModel.SceneMarkerSortOption: CatalogQuickSortable {}

enum CatalogQuickSortCatalog {
    struct Field: Hashable {
        let field: String
        let label: String
    }

    /// The handful of sorts worth one tap per catalog; everything else stays in the sheet.
    static func fields(for mode: StashDBViewModel.FilterMode) -> [Field] {
        switch mode {
        case .scenes:
            return [.init(field: "date", label: tr("date")), .init(field: "created_at", label: tr("added")),
                    .init(field: "rating", label: tr("rating")), .init(field: "o_counter", label: tr("o_count")),
                    .init(field: "duration", label: tr("duration")), .init(field: "last_played_at", label: tr("last_played")),
                    .init(field: "play_count", label: tr("play_count")), .init(field: "random", label: tr("random"))]
                + (StashDBViewModel.SceneSortOption.isForYouAvailable ? [.init(field: forYouField, label: tr("for_you"))] : [])
        case .performers:
            return [.init(field: "scenes_count", label: tr("scenes")), .init(field: "images_count", label: tr("images")),
                    .init(field: "galleries_count", label: tr("galleries")), .init(field: "name", label: tr("name")),
                    .init(field: "o_counter", label: tr("o_count")), .init(field: "rating", label: tr("rating")),
                    .init(field: "created_at", label: tr("added")), .init(field: "birthdate", label: tr("birthday")),
                    .init(field: "random", label: tr("random"))]
        case .studios:
            return [.init(field: "scenes_count", label: tr("scenes")), .init(field: "images_count", label: tr("images")),
                    .init(field: "galleries_count", label: tr("galleries")), .init(field: "name", label: tr("name")),
                    .init(field: "rating", label: tr("rating")), .init(field: "created_at", label: tr("added")),
                    .init(field: "random", label: tr("random"))]
        case .tags:
            return [.init(field: "scenes_count", label: tr("scenes")), .init(field: "images_count", label: tr("images")),
                    .init(field: "galleries_count", label: tr("galleries")), .init(field: "name", label: tr("name")),
                    .init(field: "created_at", label: tr("added")), .init(field: "random", label: tr("random"))]
        case .galleries:
            return [.init(field: "date", label: tr("date")), .init(field: "created_at", label: tr("added")),
                    .init(field: "rating", label: tr("rating")), .init(field: "images_count", label: tr("images")),
                    .init(field: "title", label: tr("title")), .init(field: "random", label: tr("random"))]
        case .images:
            return [.init(field: "date", label: tr("date")), .init(field: "created_at", label: tr("added")),
                    .init(field: "rating", label: tr("rating")), .init(field: "o_counter", label: tr("o_count")),
                    .init(field: "title", label: tr("title")), .init(field: "random", label: tr("random"))]
        case .groups:
            return [.init(field: "name", label: tr("name")), .init(field: "date", label: tr("date")),
                    .init(field: "rating", label: tr("rating")), .init(field: "scenes_count", label: tr("scenes")),
                    .init(field: "created_at", label: tr("added")), .init(field: "random", label: tr("random"))]
        case .sceneMarkers:
            return [.init(field: "created_at", label: tr("added")), .init(field: "title", label: tr("title")),
                    .init(field: "seconds", label: tr("time")), .init(field: "random", label: tr("random"))]
        case .unknown:
            return []
        }
    }

    static func isRandom(_ field: String) -> Bool { field.hasPrefix("random") }
    static let forYouField = "for_you"
    /// Random and For You: one order, no direction.
    static func hasFixedOrder(_ field: String) -> Bool { isRandom(field) || field == forYouField }
    /// The symbol shown in place of a direction arrow for a fixed-order sort.
    static func fixedOrderIcon(_ field: String) -> String { field == forYouField ? "sparkles" : "shuffle" }

    /// Symbol for a sort field (sort menu and its collapsed label). `oCounterIcon` is the
    /// user's O-counter symbol from Appearance.
    static func icon(for field: String, oCounterIcon: String) -> String {
        if hasFixedOrder(field) { return fixedOrderIcon(field) }
        switch field {
        case "date": return "calendar"
        case "created_at": return "plus.circle"
        case "rating": return "star"
        case "o_counter": return oCounterIcon
        case "duration": return "clock"
        case "last_played_at": return "clock.arrow.circlepath"
        case "play_count": return "play.circle"
        case "scenes_count": return "film"
        case "images_count": return "photo"
        case "galleries_count": return "photo.stack"
        case "name", "title": return "textformat"
        case "birthdate": return "gift"
        case "seconds": return "timer"
        case "group_scene_number": return "number"
        default: return "arrow.up.arrow.down"
        }
    }

    /// Names read A→Z first; counts, dates and ratings read highest/newest first.
    static func defaultAscending(_ field: String) -> Bool {
        field == "name" || field == "title" || field == "group_scene_number"
    }

    static func option<Option: CatalogQuickSortable>(_ type: Option.Type, field: String, ascending: Bool) -> Option? {
        if isRandom(field) { return Option.allCases.first { isRandom($0.quickSortField) } }
        return Option.allCases.first { $0.quickSortField == field && ($0.direction == "ASC") == ascending }
    }

    /// Sort after tapping `field`: the active field flips direction (Random re-rolls), any other
    /// field starts in its natural direction.
    static func next<Option: CatalogQuickSortable>(after current: Option, tapping field: String) -> Option? {
        if hasFixedOrder(field) { return option(Option.self, field: field, ascending: false) }
        if current.quickSortField == field {
            return option(Option.self, field: field, ascending: current.direction != "ASC")
        }
        let natural = defaultAscending(field)
        return option(Option.self, field: field, ascending: natural)
            ?? option(Option.self, field: field, ascending: !natural)
    }
}

// MARK: - Quick filter definitions

struct QuickFilterChoice: Identifiable {
    let id: String
    /// Chip text in the sheet ("3★", "Under 10 min").
    let label: String
    /// Text of the active-filter chip above the list ("Rating 3★+").
    let activeLabel: String
    let value: Any
}

enum QuickFilterSection: Identifiable {
    /// One of a fixed set of values, plus "Any".
    case choices(key: String, title: String, anyLabel: String, choices: [QuickFilterChoice])
    /// Most-used entities (tags) as toggle chips, with a name search.
    case entities(key: String, title: String)

    var id: String { key }

    var key: String {
        switch self {
        case .choices(let key, _, _, _), .entities(let key, _): return key
        }
    }
}

enum QuickFilterCatalog {
    static func sections(for mode: StashDBViewModel.FilterMode) -> [QuickFilterSection] {
        let all: [QuickFilterSection]
        switch mode {
        case .scenes:
            all = [.entities(key: "tags", title: tr("tags")), rating, sceneDuration, resolution, orientation, organized, watched, oCount]
        case .performers:
            all = [gender, favorite(key: "filter_favorites"), rating, age, oCount, .entities(key: "tags", title: tr("tags"))]
        case .studios:
            all = [favorite(key: "favorite"), rating, .entities(key: "tags", title: tr("tags"))]
        case .tags:
            all = [favorite(key: "favorite"), hasScenes]
        case .galleries:
            all = [.entities(key: "tags", title: tr("tags")), rating, organized]
        case .images:
            all = [.entities(key: "tags", title: tr("tags")), rating, organized, oCount]
        case .groups:
            all = [.entities(key: "tags", title: tr("tags")), rating]
        case .sceneMarkers:
            all = [.entities(key: "tags", title: tr("tags"))]
        case .unknown:
            all = []
        }
        // Never offer a key the mode does not know (catalogs differ between Stash versions).
        let known = Set(FilterFieldCatalog.fields(for: mode).map(\.key))
        return all.filter { known.contains($0.key) }
    }

    /// Active-filter label when `value` is exactly one of the quick choices for `key`.
    static func activeLabel(key: String, value: Any, mode: StashDBViewModel.FilterMode) -> String? {
        guard let target = canonical(value) else { return nil }
        for section in sections(for: mode) {
            guard case .choices(let k, _, _, let choices) = section, k == key else { continue }
            return choices.first { canonical($0.value) == target }?.activeLabel
        }
        return nil
    }

    /// Stable text form for comparing criterion payloads regardless of key order or number type.
    static func canonical(_ value: Any?) -> String? {
        guard let value else { return nil }
        let normalized: Any = FilterCriteriaDocument.stringKeyedDict(value)
            .map { FilterCriteriaDocument.deepStringKeyed($0) } ?? value
        guard let data = try? JSONSerialization.data(
            withJSONObject: normalized, options: [.sortedKeys, .fragmentsAllowed]
        ) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // Stash stores ratings as 0–100; n stars = rating100 ≥ n·20.
    private static var rating: QuickFilterSection {
QuickFilterSection.choices(
        key: "rating100", title: tr("minimum_rating"), anyLabel: tr("any"),
        choices: (1...5).map { stars in
            QuickFilterChoice(
                id: "r\(stars)", label: "\(stars)★", activeLabel: "\(stars)★+",
                value: ["modifier": "GREATER_THAN", "value": stars * 20 - 1]
            )
        }
    )
    }

    private static var sceneDuration: QuickFilterSection {
QuickFilterSection.choices(
        key: "duration", title: tr("duration"), anyLabel: tr("any_length"),
        choices: [
            .init(id: "short", label: tr("under_10_min"), activeLabel: "< 10 min",
                  value: ["modifier": "LESS_THAN", "value": 600]),
            .init(id: "mid", label: tr("duration_10_30_min"), activeLabel: tr("duration_10_30_min"),
                  value: ["modifier": "BETWEEN", "value": 600, "value2": 1800]),
            .init(id: "long", label: tr("over_30_min"), activeLabel: "> 30 min",
                  value: ["modifier": "GREATER_THAN", "value": 1800]),
        ]
    )
    }

    // `GREATER_THAN` a resolution class means "above that class", so 720p+ is "> 540p".
    private static var resolution: QuickFilterSection {
QuickFilterSection.choices(
        key: "resolution", title: tr("quality"), anyLabel: tr("any_quality"),
        choices: [
            .init(id: "720", label: "720p+", activeLabel: "720p+",
                  value: ["modifier": "GREATER_THAN", "value": StashResolutionOption.webHD.rawValue]),
            .init(id: "1080", label: "1080p+", activeLabel: "1080p+",
                  value: ["modifier": "GREATER_THAN", "value": StashResolutionOption.standardHD.rawValue]),
            .init(id: "4k", label: "4K+", activeLabel: "4K+",
                  value: ["modifier": "GREATER_THAN", "value": StashResolutionOption.quadHD.rawValue]),
        ]
    )
    }

    private static var orientation: QuickFilterSection {
QuickFilterSection.choices(
        key: "orientation", title: tr("orientation"), anyLabel: tr("any"),
        choices: StashOrientationOption.allCases.map { option in
            QuickFilterChoice(id: option.rawValue, label: option.label, activeLabel: option.label,
                              value: ["value": [option.rawValue]])
        }
    )
    }

    private static var organized: QuickFilterSection {
QuickFilterSection.choices(
        key: "organized", title: tr("organized"), anyLabel: tr("any"),
        choices: [
            .init(id: "yes", label: tr("organized"), activeLabel: tr("organized"), value: true),
            .init(id: "no", label: tr("not_organized"), activeLabel: tr("not_organized"), value: false),
        ]
    )
    }

    private static var watched: QuickFilterSection {
QuickFilterSection.choices(
        key: "play_count", title: tr("watched"), anyLabel: tr("any"),
        choices: [
            .init(id: "unwatched", label: tr("unwatched"), activeLabel: tr("unwatched"),
                  value: ["modifier": "EQUALS", "value": 0]),
            .init(id: "watched", label: tr("watched"), activeLabel: tr("watched"),
                  value: ["modifier": "GREATER_THAN", "value": 0]),
        ]
    )
    }

    private static var oCount: QuickFilterSection {
QuickFilterSection.choices(
        key: "o_counter", title: tr("o_count"), anyLabel: tr("any"),
        choices: [
            .init(id: "o0", label: tr("none"), activeLabel: tr("empty_o"),
                  value: ["modifier": "EQUALS", "value": 0]),
            .init(id: "o1", label: "1+", activeLabel: "O 1+",
                  value: ["modifier": "GREATER_THAN", "value": 0]),
            .init(id: "o5", label: "5+", activeLabel: "O 5+",
                  value: ["modifier": "GREATER_THAN", "value": 4]),
            .init(id: "o10", label: "10+", activeLabel: "O 10+",
                  value: ["modifier": "GREATER_THAN", "value": 9]),
        ]
    )
    }

    private static var gender: QuickFilterSection {
QuickFilterSection.choices(
        key: "gender", title: tr("gender"), anyLabel: tr("any"),
        choices: [
            ("FEMALE", tr("female")), ("MALE", tr("male")), ("TRANSGENDER_FEMALE", tr("trans_female")),
            ("TRANSGENDER_MALE", tr("trans_male")), ("NON_BINARY", tr("non_binary")),
        ].map { raw, label in
            QuickFilterChoice(id: raw, label: label, activeLabel: label,
                              value: ["modifier": "INCLUDES", "value_list": [raw]])
        }
    )
    }

    private static var age: QuickFilterSection {
QuickFilterSection.choices(
        key: "age", title: tr("age"), anyLabel: tr("any_age"),
        choices: [
            .init(id: "18", label: "18–25", activeLabel: tr("age_18_25"),
                  value: ["modifier": "BETWEEN", "value": 18, "value2": 25]),
            .init(id: "26", label: "26–35", activeLabel: tr("age_26_35"),
                  value: ["modifier": "BETWEEN", "value": 26, "value2": 35]),
            .init(id: "36", label: "36+", activeLabel: tr("age_36_plus"),
                  value: ["modifier": "GREATER_THAN", "value": 35]),
        ]
    )
    }

    private static var hasScenes: QuickFilterSection {
QuickFilterSection.choices(
        key: "scene_count", title: tr("scenes"), anyLabel: tr("any"),
        choices: [
            .init(id: "has", label: tr("has_scenes"), activeLabel: tr("has_scenes"),
                  value: ["modifier": "GREATER_THAN", "value": 0]),
            .init(id: "none", label: tr("empty_scenes"), activeLabel: tr("empty_scenes"),
                  value: ["modifier": "EQUALS", "value": 0]),
        ]
    )
    }

    private static func favorite(key: String) -> QuickFilterSection {
        .choices(
            key: key, title: tr("favourite"), anyLabel: tr("any"),
            choices: [
                .init(id: "yes", label: tr("favorites"), activeLabel: tr("favorites"), value: true),
                .init(id: "no", label: tr("not_favorite"), activeLabel: tr("not_favorite"), value: false),
            ]
        )
    }
}

// MARK: - List header: quick sort + active filters

/// Which part of `CatalogListQuickBar` to draw. The Home breadcrumb chrome puts the sort menu
/// into the section bar (`.sortMenu`) and keeps only the active-filter chips above the list
/// (`.chipsOnly`).
enum CatalogQuickBarPart { case all, sortOnly, sortMenu, chipsOnly }

/// Sits at the top of a catalog list and scrolls away with it — not pinned.
struct CatalogListQuickBar<Option: CatalogQuickSortable>: View {
    let mode: StashDBViewModel.FilterMode
    /// List actions shown left of the sort menu in the Home row (`.sortMenu`), e.g. Select.
    var trailingActions: [CatalogChromeSlot] = []
    let sort: Option
    let onSort: (Option) -> Void
    @ObservedObject var document: FilterCriteriaDocument
    /// Name of the selected saved filter / preset, shown as a removable chip.
    var presetName: String? = nil
    var onClearPreset: (() -> Void)? = nil
    /// Called after a chip removed a criterion; the host refetches.
    var onFiltersChanged: () -> Void = {}
    var onOpenFilters: (() -> Void)? = nil
    /// Fields only this list offers, in front of the mode's own (a group's scene number).
    var leadingSortFields: [CatalogQuickSortCatalog.Field] = []
    /// For You is a library-wide pick: only the Scenes list and Feeds offer it, never a
    /// performer, studio or tag page.
    var offersForYou: Bool = true

    @ObservedObject private var appearance = AppearanceManager.shared
    @ObservedObject private var pickerOptions = FilterPickerOptionsStore.shared

    private static var shadowRoom: CGFloat { 12 }

    private var sortFields: [CatalogQuickSortCatalog.Field] {
        let available = Set(Option.allCases.map(\.quickSortField))
        return (leadingSortFields + CatalogQuickSortCatalog.fields(for: mode)).filter { field in
            guard offersForYou || field.field != CatalogQuickSortCatalog.forYouField else { return false }
            return CatalogQuickSortCatalog.isRandom(field.field)
                ? available.contains { CatalogQuickSortCatalog.isRandom($0) }
                : available.contains(field.field)
        }
    }

    private var activeChips: [(key: String, label: String)] {
        let dict = document.sanitizedObjectFilter
        var keys = document.criterionKeys.filter { dict[$0] != nil }
        keys.append(contentsOf: dict.keys.filter { !keys.contains($0) }.sorted())
        return keys.map { ($0, chipLabel(key: $0, value: dict[$0] as Any)) }
    }

    /// Off where the bar scrolls with the content instead of being pinned above the list.
    var collapsesOnScroll = false

    typealias Part = CatalogQuickBarPart
    var part: Part = .all

    /// Settings button + scrolling sort pills, without outer padding.
    private var sortRow: some View {
        HStack(spacing: DesignTokens.Spacing.sm) {
            // Pinned: only the sort pills scroll, the settings button stays put.
            if let onOpenFilters {
                settingsButton(action: onOpenFilters)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: StashyExpandingDock.itemSpacing) {
                    ForEach(sortFields, id: \.self) { field in
                        sortChip(field)
                    }
                }
                // The selected pill's glow (radius 6, y 3) must fit inside the clipped
                // scroll area on every side, or it shows as a hard-edged box.
                .padding(.vertical, Self.shadowRoom)
                .padding(.trailing, part == .sortOnly ? 0 : DesignTokens.Tools.contentPadding)
            }
            .padding(.vertical, -Self.shadowRoom)
        }
    }

    var body: some View {
        switch part {
        case .sortOnly:
            sortRow
        case .sortMenu:
            // Right-aligned: sort menu, then the list's settings button (Feeds' 6 pt gap).
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                ForEach(Array(trailingActions.enumerated()), id: \.offset) { _, slot in
                    DetailTopBarSlotButton(slot: slot)
                }
                sortMenu
                if let onOpenFilters {
                    settingsButton(action: onOpenFilters)
                }
            }
        case .chipsOnly:
            if !activeChips.isEmpty || presetName != nil {
                chipsRow
                    .padding(.vertical, DesignTokens.Tools.menuBottomPadding)
                    .background { Color.appBackground.padding(.top, -DesignTokens.Chrome.contentTopGap) }
                    .modifier(CatalogChromeCollapsible(enabled: collapsesOnScroll))
            }
        case .all:
            fullBar
        }
    }

    private var chipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if let presetName {
                    removableChip(icon: "bookmark.fill", text: presetName) {
                        onClearPreset?()
                    }
                }
                ForEach(activeChips, id: \.key) { chip in
                    removableChip(icon: nil, text: chip.label) {
                        HapticManager.light()
                        document.removeCriterion(key: chip.key)
                        onFiltersChanged()
                    }
                }
            }
            .padding(.horizontal, DesignTokens.Tools.contentPadding)
        }
    }

    private var fullBar: some View {
        // Same pills, sizes and spacing as the Tools section rows (`ToolsPillMenuRow`).
        VStack(alignment: .leading, spacing: DesignTokens.Tools.menuBottomPadding) {
            // Like Merge Scenes' template row: the gap sits outside the scroll area, so pills
            // scrolled under it are cut off with air to the pinned button, not right at it.
            sortRow
                .padding(.leading, DesignTokens.Tools.contentPadding)
            if !activeChips.isEmpty || presetName != nil {
                chipsRow
            }
        }
        .padding(.top, DesignTokens.Tools.menuTopPadding)
        .padding(.bottom, DesignTokens.Tools.menuBottomPadding)
            // The list scrolls underneath. The fill closes the gap up to the section bar and fades with
        // the quick bar; as a plain view it stays out of the safe area.
        .background {
            Color.appBackground.padding(.top, -DesignTokens.Chrome.contentTopGap)
        }
        .modifier(CatalogChromeCollapsible(enabled: collapsesOnScroll))
}

    /// Replaces the chrome's former "Settings" slot; the dot marks an active filter.
    private func settingsButton(action: @escaping () -> Void) -> some View {
        let filtered = presetName != nil || !document.isEmpty
        return Button(action: action) {
            // Built exactly like the Feeds filter/sort pill (`reelsFilterSortPill`).
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: StashyExpandingDock.iconSize, weight: .semibold))
                .foregroundStyle(Color.white.opacity(StashyExpandingDock.inactiveIconOpacity))
                .frame(width: StashyExpandingDock.iconSize, height: StashyExpandingDock.iconSize)
                .modifier(StashyChromePillStyle(height: StashyExpandingDock.activeHeight, iconOnly: true))
                .overlay(alignment: .topTrailing) {
                    if filtered {
                        Circle()
                            .fill(appearance.tintColor)
                            .frame(width: 9, height: 9)
                            .offset(x: -1, y: 1)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tr("action_filter_and_sort_settings"))
    }

    private var sortMenu: some View {
        CatalogQuickSortMenu(mode: mode, sort: sort, onSort: onSort, leadingSortFields: leadingSortFields, offersForYou: offersForYou)
    }

    private func sortChip(_ field: CatalogQuickSortCatalog.Field) -> some View {
        let isActive = CatalogQuickSortCatalog.isRandom(field.field)
            ? CatalogQuickSortCatalog.isRandom(sort.quickSortField)
            : sort.quickSortField == field.field
        let icon: String? = {
            guard isActive else { return nil }
            if CatalogQuickSortCatalog.hasFixedOrder(field.field) { return CatalogQuickSortCatalog.fixedOrderIcon(field.field) }
            return sort.direction == "ASC" ? "arrow.up" : "arrow.down"
        }()
        return Button {
            HapticManager.selection()
            if let next = CatalogQuickSortCatalog.next(after: sort, tapping: field.field) {
                onSort(next)
            }
        } label: {
            HStack(spacing: 4) {
                Text(field.label)
                    .lineLimit(1)
                if let icon {
                    Image(systemName: icon).font(.caption.weight(.bold))
                }
            }
            .font(.subheadline.weight(.semibold))
            // Chrome nav chip look: tinted glass when active, plain glass otherwise, no glow.
            .foregroundStyle(isActive ? Color.onAppTint : Color.white.opacity(StashyExpandingDock.inactiveIconOpacity))
            .padding(.horizontal, StashyExpandingDock.activeHorizontalPadding)
            .frame(height: StashyExpandingDock.activeHeight)
            .stashyChromeFill(
                shape: Capsule(style: .continuous),
                activeColor: isActive ? appearance.tintColor : nil
            )
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tr("action_sort_by_arg", field.label))
    }

    private func removableChip(icon: String?, text: String, onRemove: @escaping () -> Void) -> some View {
        Button(action: onRemove) {
            HStack(spacing: 5) {
                if let icon {
                    Image(systemName: icon).font(.system(size: 10, weight: .semibold))
                }
                Text(text).lineLimit(1)
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 10)
            .frame(height: 26)
            .foregroundColor(appearance.tintColor)
            .background(appearance.tintColor.opacity(0.15))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tr("action_remove_arg", text))
    }

    private func chipLabel(key: String, value: Any) -> String {
        if let quick = QuickFilterCatalog.activeLabel(key: key, value: value, mode: mode) {
            return quick
        }
        if FilterCriteriaDocument.isGroupKey(key) {
            return tr("label_advanced_group_from_server")
        }
        guard let field = FilterFieldCatalog.field(key: key, mode: mode) else {
            return key.replacingOccurrences(of: "_", with: " ").capitalized
        }
        if field.kind == .hierarchicalMulti || field.kind == .multi,
           let dict = FilterCriteriaDocument.stringKeyedDict(value) {
            let names = pickerOptions.knownLabelsAcrossKinds()
            let included = FilterMapper.idStrings(from: dict["value"])
            let excluded = FilterMapper.idStrings(from: dict["excludes"])
            let prefix = key == "tags" ? "#" : ""
            if included.count + excluded.count <= 2 {
                let parts = included.compactMap { names[$0].map { prefix + $0 } }
                    + excluded.compactMap { names[$0].map { "−" + prefix + $0 } }
                if parts.count == included.count + excluded.count, !parts.isEmpty {
                    return parts.joined(separator: ", ")
                }
            }
        }
        return "\(field.label): \(FilterCriterionSummary.text(for: field, value: value))"
    }
}

// MARK: - Sheet body: quick filters + collapsible advanced editor

/// Replaces the bare criteria editor in every filter sheet: quick chips first, the full
/// Stash criteria editor one tap deeper.
struct CatalogFilterCriteriaBody: View {
    @ObservedObject var document: FilterCriteriaDocument
    var onChange: () -> Void

    /// `nil` until the advanced editor opened, by itself or by the user. From then on only the
    /// user's tap changes it.
    @State private var showsAdvanced: Bool?
    @Environment(\.showsSubStudioContentOption) private var showsSubStudioContentOption
    @Environment(\.showsSubTagContentOption) private var showsSubTagContentOption

    private var sections: [QuickFilterSection] { QuickFilterCatalog.sections(for: document.mode) }

    /// Criteria the quick chips cannot show — a reason to open the advanced editor by default.
    private var advancedOnlyCount: Int {
        let dict = document.sanitizedObjectFilter
        return dict.filter { key, value in
            guard let section = sections.first(where: { $0.key == key }) else { return true }
            switch section {
            case .entities: return false
            case .choices: return QuickFilterCatalog.activeLabel(key: key, value: value, mode: document.mode) == nil
            }
        }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if showsSubStudioContentOption {
                SubStudioOptionsCard(showsHide: false)
            }
            if showsSubTagContentOption {
                SubTagOptionsCard(showsHide: false)
            }
            if !sections.isEmpty {
                QuickFiltersCard(document: document, sections: sections, onChange: onChange)
            }
            // Header and editor read as one block, so they sit closer than the quick sections.
            VStack(alignment: .leading, spacing: 4) {
                advancedHeader
                if showsAdvanced ?? (advancedOnlyCount > 0) {
                    FilterCriteriaEditorView(document: document, onChange: onChange)
                }
            }
        }
        // Space after the sort card, and room below the last card instead of ending flush.
        .padding(.top, 8)
        .padding(.bottom, 32)
        // An emptied or half-typed field drops out of the count: without this the editor closed
        // under the keyboard.
        .onChange(of: advancedOnlyCount > 0, initial: true) { _, hasAdvanced in
            if hasAdvanced, showsAdvanced == nil { showsAdvanced = true }
        }
    }

    private var advancedHeader: some View {
        let expanded = showsAdvanced ?? (advancedOnlyCount > 0)
        return Button {
            withAnimation(DesignTokens.Animation.quick) { showsAdvanced = !expanded }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "slider.horizontal.3")
                    .foregroundColor(.secondary)
                Text(tr("advanced_criteria"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.primary)
                if advancedOnlyCount > 0 {
                    Text("\(advancedOnlyCount)")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.2))
                        .clipShape(Capsule())
                }
                Spacer()
                Image(systemName: "chevron.down")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.secondary)
                    .rotationEffect(.degrees(expanded ? 180 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .catalogFilterSortControlCardChrome()
    }
}

struct QuickFiltersCard: View {
    @ObservedObject var document: FilterCriteriaDocument
    let sections: [QuickFilterSection]
    var onChange: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            ForEach(sections) { section in
                switch section {
                case .choices(let key, let title, let anyLabel, let choices):
                    choiceSection(key: key, title: title, anyLabel: anyLabel, choices: choices)
                case .entities(let key, let title):
                    QuickEntityFilterSection(document: document, key: key, title: title, onChange: onChange)
                }
            }
        }
        .padding(.horizontal, 16)
    }

    private func choiceSection(key: String, title: String, anyLabel: String, choices: [QuickFilterChoice]) -> some View {
        let current = QuickFilterCatalog.canonical(document.sanitizedObjectFilter[key])
        let selected = choices.first { QuickFilterCatalog.canonical($0.value) == current }
        return VStack(alignment: .leading, spacing: 10) {
            QuickFilterSectionTitle(title)
            QuickChipRow {
                CatalogFilterChip(title: anyLabel, isActive: current == nil) {
                    guard current != nil else { return }
                    // Same tap feedback as the tag chips above.
                    HapticManager.light()
                    document.removeCriterion(key: key)
                    onChange()
                }
                ForEach(choices) { choice in
                    CatalogFilterChip(title: choice.label, isActive: selected?.id == choice.id) {
                        HapticManager.light()
                        if selected?.id == choice.id {
                            document.removeCriterion(key: key)
                        } else {
                            document.setCriterion(key: key, value: choice.value)
                        }
                        onChange()
                    }
                }
            }
        }
    }
}

/// One horizontally scrolling row of chips (never wrapping onto more lines). It runs edge to
/// edge of the sheet, past the body's 16 pt side padding, and starts aligned with the titles.
private struct QuickChipRow<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) { content }
                .padding(.horizontal, 16)
        }
        .padding(.horizontal, -16)
    }
}

private struct QuickFilterSectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .foregroundColor(.secondary)
    }
}

/// Most-used tags as toggle chips plus a name search; writes the same `value` id list the
/// advanced editor's picker uses, keeping its modifier, depth and exclusions.
private struct QuickEntityFilterSection: View {
    @ObservedObject var document: FilterCriteriaDocument
    let key: String
    let title: String
    var onChange: () -> Void

    @ObservedObject private var store = FilterPickerOptionsStore.shared
    @State private var query = ""

    private static let visibleCount = 12

    private var kind: FilterPickerOptionsStore.Kind? {
        FilterPickerOptionsStore.kind(forCriterionKey: key, mode: document.mode)
    }

    private var currentDict: [String: Any] { document.dictValue(forKey: key) }
    private var selectedIds: [String] { FilterMapper.idStrings(from: currentDict["value"]) }

    private var modifier: String {
        (currentDict["modifier"] as? String) ?? StashCriterionModifier.includesAll.rawValue
    }

    private var visibleOptions: [FilterEntityOption] {
        guard let kind else { return [] }
        let all = store.availableOptions(kind)
        let term = query.trimmingCharacters(in: .whitespaces)
        if !term.isEmpty {
            return Array(all.filter { $0.matches(term) }.prefix(30))
        }
        // Top list keeps its order so a tapped chip never moves under the finger; picked
        // long-tail entries (from a search) go in front.
        let top = Array(store.cached(kind).prefix(Self.visibleCount))
        let topIds = Set(top.map(\.id))
        let selected = Set(selectedIds)
        let pickedExtra = all.filter { selected.contains($0.id) && !topIds.contains($0.id) }
        return pickedExtra + top
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                QuickFilterSectionTitle(title)
                Spacer()
                if selectedIds.count > 1 {
                    Picker(tr("match"), selection: Binding(
                        get: { modifier },
                        set: { newValue in
                            var dict = currentDict
                            dict["modifier"] = newValue
                            document.setCriterion(key: key, value: dict)
                            onChange()
                        }
                    )) {
                        Text(tr("all")).tag(StashCriterionModifier.includesAll.rawValue)
                        Text(tr("any")).tag(StashCriterionModifier.includes.rawValue)
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
            }
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundColor(.secondary)
                TextField(key == "tags" ? tr("placeholder_search_tags") : tr("search_arg", title), text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tr("action_clear_search"))
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            .background(Color.secondaryAppBackground)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            QuickChipRow {
                ForEach(visibleOptions, id: \.id) { option in
                    CatalogFilterChip(
                        title: (key == "tags" ? "#" : "") + option.name,
                        isActive: selectedIds.contains(option.id)
                    ) {
                        toggle(option.id)
                    }
                }
            }
            if let kind, store.isLoading(kind) || store.isSearching(kind) {
                ProgressView().controlSize(.small)
            } else if visibleOptions.isEmpty {
                Text(query.isEmpty ? tr("search_to_find_arg", title.lowercased()) : tr("empty_matches"))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .onAppear {
            if let kind { store.load(kind) }
        }
        .onChange(of: query) { _, newValue in
            if let kind { store.search(kind, query: newValue) }
        }
    }

    private func toggle(_ id: String) {
        HapticManager.light()
        var ids = selectedIds
        if let index = ids.firstIndex(of: id) {
            ids.remove(at: index)
        } else {
            ids.append(id)
        }
        var dict = currentDict
        let excluded = FilterMapper.idStrings(from: dict["excludes"])
        if ids.isEmpty && excluded.isEmpty {
            document.removeCriterion(key: key)
        } else {
            dict["value"] = ids
            dict["modifier"] = modifier
            if FilterFieldCatalog.field(key: key, mode: document.mode)?.kind == .hierarchicalMulti, dict["depth"] == nil {
                dict["depth"] = 0
            }
            document.setCriterion(key: key, value: dict)
        }
        onChange()
    }
}

/// The quick sorts as one native menu: the active sort's icon and direction collapsed, every
/// field with its icon open. Home's breadcrumb and the Feeds bar both use it.
struct CatalogQuickSortMenu<Option: CatalogQuickSortable>: View {
    let mode: StashDBViewModel.FilterMode
    let sort: Option
    let onSort: (Option) -> Void
    /// Fields only this list offers, in front of the mode's own (a group's scene number).
    var leadingSortFields: [CatalogQuickSortCatalog.Field] = []
    /// For You is a library-wide pick: only the Scenes list and Feeds offer it, never a
    /// performer, studio or tag page.
    var offersForYou: Bool = true

    @ObservedObject private var appearance = AppearanceManager.shared

    private var sortFields: [CatalogQuickSortCatalog.Field] {
        let available = Set(Option.allCases.map(\.quickSortField))
        return (leadingSortFields + CatalogQuickSortCatalog.fields(for: mode)).filter { field in
            guard offersForYou || field.field != CatalogQuickSortCatalog.forYouField else { return false }
            return CatalogQuickSortCatalog.isRandom(field.field)
                ? available.contains { CatalogQuickSortCatalog.isRandom($0) }
                : available.contains(field.field)
        }
    }

    private func isActive(_ field: CatalogQuickSortCatalog.Field) -> Bool {
        CatalogQuickSortCatalog.isRandom(field.field)
            ? CatalogQuickSortCatalog.isRandom(sort.quickSortField)
            : sort.quickSortField == field.field
    }

    private func sortIcon(_ field: String) -> String {
        CatalogQuickSortCatalog.icon(for: field, oCounterIcon: appearance.oCounterIcon)
    }

    private var sortDirectionIcon: String {
        if CatalogQuickSortCatalog.hasFixedOrder(sort.quickSortField) { return CatalogQuickSortCatalog.fixedOrderIcon(sort.quickSortField) }
        return sort.direction == "ASC" ? "arrow.up" : "arrow.down"
    }

    /// Native menu with the quick sorts: picking the active one again flips its direction,
    /// and the second section sets the direction explicitly.
    var body: some View {
        let fields = sortFields
        let active = fields.first(where: isActive)
        return Menu {
            Section(tr("action_sort_by")) {
                ForEach(fields, id: \.self) { field in
                    // A toggle so the menu shows the checkmark and the field's icon together.
                    Toggle(isOn: Binding(
                        get: { isActive(field) },
                        set: { _ in
                            HapticManager.selection()
                            if let next = CatalogQuickSortCatalog.next(after: sort, tapping: field.field) {
                                onSort(next)
                            }
                        }
                    )) {
                        Label(field.label, systemImage: sortIcon(field.field))
                    }
                }
            }
            if !CatalogQuickSortCatalog.hasFixedOrder(sort.quickSortField) {
                Section(tr("order")) {
                    ForEach(["ASC", "DESC"], id: \.self) { direction in
                        Toggle(isOn: Binding(
                            get: { sort.direction == direction },
                            set: { _ in
                                guard sort.direction != direction,
                                      let next = CatalogQuickSortCatalog.next(after: sort, tapping: sort.quickSortField)
                                else { return }
                                HapticManager.selection()
                                onSort(next)
                            }
                        )) {
                            Label(direction == "ASC" ? tr("ascending") : tr("descending"),
                                  systemImage: direction == "ASC" ? "arrow.up" : "arrow.down")
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                // The active sort as its icon; the name is in the menu and for VoiceOver.
                Image(systemName: sortIcon(active?.field ?? sort.quickSortField))
                    .font(.system(size: 16, weight: .semibold))
                // Random has no direction; its shuffle icon already says it.
                if !CatalogQuickSortCatalog.hasFixedOrder(sort.quickSortField) {
                    Image(systemName: sortDirectionIcon)
                        .font(.caption.weight(.bold))
                }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 11, weight: .bold))
            }
            .font(.subheadline.weight(.semibold))
            // A control like the settings button beside it, so plain glass, not highlighted.
            .foregroundStyle(Color.white.opacity(StashyExpandingDock.inactiveIconOpacity))
            .padding(.horizontal, StashyExpandingDock.activeHorizontalPadding)
            .frame(height: StashyExpandingDock.activeHeight)
            .stashyChromeFill(shape: Capsule(style: .continuous), activeColor: nil)
            .contentShape(Capsule(style: .continuous))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .stashyNeutralMenuItems()
        .fixedSize()
        .accessibilityLabel(tr("action_sort_arg_arg", active?.label ?? tr("custom"), tr(sort.direction == "ASC" ? "ascending" : "descending")))
    }

}

#endif
