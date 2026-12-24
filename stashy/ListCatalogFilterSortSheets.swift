//
//  ListCatalogFilterSortSheets.swift
//  stashy
//
//  Unified catalog Settings sheets (filter / sort / playback) for list views.
//

#if !os(tvOS)
import SwiftUI

enum CatalogFilterSortSheetLayout {
    static let labelColumnWidth: CGFloat = 80
    /// Matches Asc/Desc chip row so Filter and Sort cards share the same height.
    static let controlCardMinHeight: CGFloat = 52
}

extension View {
    /// Shared chrome for Filter / Sort control cards in catalog sheets.
    func catalogFilterSortControlCardChrome() -> some View {
        // A fixed-size child (a sort picker with a long name) must not report more width than
        // the card has: that widened the whole sheet past the screen.
        CatalogProposedWidthClamp { self }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: CatalogFilterSortSheetLayout.controlCardMinHeight, alignment: .center)
            .background(Color.secondaryAppBackground)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, 16)
    }
}

/// Reports at most the proposed width and places its content in it, so an oversized child is
/// clipped by the card instead of pushing every row of the sheet sideways.
struct CatalogProposedWidthClamp: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(proposal) }
        let size = CGSize(width: sizes.map(\.width).max() ?? 0, height: sizes.map(\.height).max() ?? 0)
        guard let width = proposal.width, width.isFinite else { return size }
        return CGSize(width: min(size.width, width), height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for child in subviews {
            child.place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
                        proposal: ProposedViewSize(width: bounds.width, height: proposal.height))
        }
    }
}

// MARK: - Sub-studio options

private struct ShowsSubStudioContentOptionKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Set by a studio's page: its filter sheets then offer "Include sub-studio content".
    var showsSubStudioContentOption: Bool {
        get { self[ShowsSubStudioContentOptionKey.self] }
        set { self[ShowsSubStudioContentOptionKey.self] = newValue }
    }
}

/// The sub-studio switches of the Studios settings sheet and of a studio's page. Both are app
/// settings (`StudioCountsStore`), not filter criteria: the lists watch the keys and refetch.
struct SubStudioOptionsCard: View {
    /// "Hide sub-studios" belongs to the Studios list only.
    var showsHide: Bool
    @AppStorage(StudioCountsStore.hideSubStudiosKey) private var hidesSubStudios = false
    @AppStorage(StudioCountsStore.includeSubStudiosKey) private var includesContent = false

    var body: some View {
        VStack(spacing: 8) {
            if showsHide {
                CatalogFilterSortToggleRow(label: tr("hide_sub_studios"), isOn: Binding(
                    get: { hidesSubStudios },
                    set: { isOn in
                        hidesSubStudios = isOn
                        // A hidden sub-studio's scenes would be out of reach otherwise.
                        if isOn { includesContent = true }
                    }
                ))
            }
            CatalogFilterSortToggleRow(label: tr("include_sub_studio_content"), isOn: $includesContent)
        }
    }
}

/// Empty state of a section on a studio's or tag's page. While the page's "Include sub-…
/// content" switch is off and the sub-studios / sub-tags hold something of this kind, it offers
/// the switch as its button: a parent without own scenes otherwise looks empty.
struct SubContentEmptyState: View {
    let icon: String
    let title: String
    var fillsScreen: Bool = true
    /// Offer the switch (nil: the plain empty state).
    let switchLabel: String?
    let onSwitch: () -> Void
    /// Button of the plain empty state ("Load scenes"), nil for none.
    var fallbackButtonText: String? = nil
    var onFallback: (() -> Void)? = nil

    var body: some View {
        if let switchLabel {
            StatusPlaceholderView(
                icon: icon,
                title: title,
                buttonText: switchLabel,
                fillsScreen: fillsScreen,
                onAction: {
                    HapticManager.light()
                    onSwitch()
                }
            )
        } else {
            StatusPlaceholderView(
                icon: icon,
                title: title,
                buttonText: fallbackButtonText,
                fillsScreen: fillsScreen,
                onAction: onFallback
            )
        }
    }
}

/// `SubContentEmptyState` of a studio's section ("Include sub-studio content").
struct SubStudioContentEmptyState: View {
    let studioId: String
    let icon: String
    let title: String
    var fillsScreen: Bool = true
    /// The count with sub-studios of this section's kind.
    let subtreeCount: KeyPath<StudioCounts, Int>
    var fallbackButtonText: String? = nil
    var onFallback: (() -> Void)? = nil

    @ObservedObject private var counts = StudioCountsStore.shared
    @AppStorage(StudioCountsStore.includeSubStudiosKey) private var includesContent = false

    private var offersSwitch: Bool {
        guard !includesContent, let known = counts.counts[studioId] else { return false }
        return known[keyPath: subtreeCount] > 0
    }

    var body: some View {
        SubContentEmptyState(
            icon: icon,
            title: title,
            fillsScreen: fillsScreen,
            switchLabel: offersSwitch ? tr("include_sub_studio_content") : nil,
            onSwitch: { includesContent = true },
            fallbackButtonText: fallbackButtonText,
            onFallback: onFallback
        )
    }
}

/// `SubContentEmptyState` of a tag's section ("Include sub-tag content").
struct SubTagContentEmptyState: View {
    let tagId: String
    let icon: String
    let title: String
    var fillsScreen: Bool = true
    /// The count with sub-tags of this section's kind.
    let subtreeCount: KeyPath<TagSubtreeCounts, Int>
    var fallbackButtonText: String? = nil
    var onFallback: (() -> Void)? = nil

    @ObservedObject private var counts = TagSubtreeCountsStore.shared
    @AppStorage(TagHierarchy.includeSubTagContentKey) private var includesContent = false

    private var offersSwitch: Bool {
        guard !includesContent, let known = counts.counts[tagId] else { return false }
        return known[keyPath: subtreeCount] > 0
    }

    var body: some View {
        SubContentEmptyState(
            icon: icon,
            title: title,
            fillsScreen: fillsScreen,
            switchLabel: offersSwitch ? tr("include_sub_tag_content") : nil,
            onSwitch: { includesContent = true },
            fallbackButtonText: fallbackButtonText,
            onFallback: onFallback
        )
    }
}

private struct ShowsSubTagContentOptionKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Set by a tag's page: its filter sheets then offer "Include sub-tag content".
    var showsSubTagContentOption: Bool {
        get { self[ShowsSubTagContentOptionKey.self] }
        set { self[ShowsSubTagContentOptionKey.self] = newValue }
    }
}

/// The sub-tag switches of the Tags settings sheet and of a tag's page (`TagHierarchy`).
struct SubTagOptionsCard: View {
    /// "Hide sub-tags" belongs to the Tags list only.
    var showsHide: Bool
    @AppStorage(TagHierarchy.hideSubTagsKey) private var hidesSubTags = false
    @AppStorage(TagHierarchy.includeSubTagContentKey) private var includesContent = false

    var body: some View {
        VStack(spacing: 8) {
            if showsHide {
                CatalogFilterSortToggleRow(label: tr("hide_sub_tags"), isOn: Binding(
                    get: { hidesSubTags },
                    set: { isOn in
                        hidesSubTags = isOn
                        // A hidden sub-tag's scenes would be out of reach otherwise.
                        if isOn { includesContent = true }
                    }
                ))
            }
            CatalogFilterSortToggleRow(label: tr("include_sub_tag_content"), isOn: $includesContent)
        }
    }
}

/// Settings of a tag page's Sub-Tags section: they have no filter of their own, so the sheet
/// holds only "Include sub-tag content".
struct SubTagOptionsSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                SubTagOptionsCard(showsHide: false)
                    .padding(.top, 8)
            }
            .background(Color.appBackground.ignoresSafeArea())
            .navigationTitle(tr("settings"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr("action_done")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.appBackground)
    }
}

/// Label + trailing toggle — same typography/chrome as Filter / Sort rows.
struct CatalogFilterSortToggleRow: View {
    let label: String
    @Binding var isOn: Bool
    @ObservedObject private var appearance = AppearanceManager.shared

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            // Only a switch shares the row, so the label takes its full width instead of the
            // 80 pt column ("Immersive" / "Continuous" were cut off at larger text sizes).
            Text(label)
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.secondary)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .frame(minWidth: CatalogFilterSortSheetLayout.labelColumnWidth, maxWidth: .infinity, alignment: .leading)
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .tint(appearance.tintColor)
        }
        .catalogFilterSortControlCardChrome()
    }
}

/// Playback toggles for Feeds Filter & Sort sheets (moved out of Settings → Feeds).
struct FeedsPlaybackSettingsCard: View {
    /// Feeds › Clips shows images: Images' scaling, background and rating options stand in for
    /// the Feeds "Immersive" switch, which clips do not follow.
    var forClips: Bool = false
    @ObservedObject private var tabManager = TabManager.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if forClips {
                ImageViewingOptionsCards(showsGridFit: false, forClips: true)
            } else {
                CatalogFilterSortToggleRow(label: tr("immersive"), isOn: $tabManager.reelsFillHeight)
            }
            CatalogFilterSortToggleRow(label: tr("continuous"), isOn: $tabManager.reelsContinuousPlay)
            // "Delete button" lives in Settings → Feeds (app UI, not a per-feed filter option).
        }
    }
}

/// Image Scaling, Background, Fit Images and Keep Rating Visible (`ImageScalingMode`,
/// `ImageBackdropMode`): the Images settings sheet, and without Fit Images Feeds › Clips.
struct ImageViewingOptionsCards: View {
    /// "Fit Images" is about the cards of a grid; Feeds has none.
    var showsGridFit: Bool
    /// Feeds › Clips keeps its own three values, apart from Images.
    let forClips: Bool
    @AppStorage private var scalingRaw: String
    @AppStorage private var backdropRaw: String
    @AppStorage(ImageBackdropMode.gridFitKey) private var fitsImages = false
    @AppStorage private var keepsRatingVisible: Bool

    init(showsGridFit: Bool, forClips: Bool = false) {
        self.showsGridFit = showsGridFit
        self.forClips = forClips
        _scalingRaw = AppStorage(wrappedValue: "", forClips ? ImageScalingMode.clipsKey : ImageScalingMode.key)
        _backdropRaw = AppStorage(wrappedValue: "", forClips ? ImageBackdropMode.clipsKey : ImageBackdropMode.key)
        _keepsRatingVisible = AppStorage(wrappedValue: false, forClips ? ImageBackdropMode.clipsKeepRatingKey : ImageBackdropMode.keepRatingKey)
    }

    private var scaling: ImageScalingMode {
        forClips ? ImageScalingMode.resolveClips(scalingRaw) : ImageScalingMode.resolve(scalingRaw)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            chipsCard(label: tr("image_scaling")) {
                ForEach(ImageScalingMode.allCases) { mode in
                    CatalogFilterChip(title: mode.title, isActive: scaling == mode) {
                        scalingRaw = mode.rawValue
                    }
                }
            }
            backgroundCard
            if showsGridFit {
                CatalogFilterSortToggleRow(label: tr("fit_images"), isOn: $fitsImages)
            }
            CatalogFilterSortToggleRow(label: tr("keep_rating_visible"), isOn: $keepsRatingVisible)
        }
    }

    private func chipsRow<Chips: View>(label: String, @ViewBuilder chips: () -> Chips) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text(label)
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.secondary)
                .lineLimit(1)
                .fixedSize()
                .frame(minWidth: CatalogFilterSortSheetLayout.labelColumnWidth, alignment: .leading)
            // The chips scroll instead of squeezing the label.
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) { chips() }
            }
        }
    }

    private func chipsCard<Chips: View>(label: String, @ViewBuilder chips: () -> Chips) -> some View {
        chipsRow(label: label, chips: chips)
            .catalogFilterSortControlCardChrome()
    }

    /// What shows around an image that does not cover its space (fullscreen and fitted cards).
    private var backgroundCard: some View {
        chipsCard(label: tr("background")) {
            ForEach(ImageBackdropMode.allCases) { mode in
                CatalogFilterChip(title: mode.title, isActive: ImageBackdropMode.resolve(backdropRaw) == mode) {
                    backdropRaw = mode.rawValue
                }
            }
        }
    }
}

/// Images feed + fullscreen: autoplay (1/row) and fullscreen Immersive / Continuous (separate from Feeds).
struct ImagesFeedAutoplaySettingsCard: View {
    @AppStorage("images_feed_video_autoplay") private var videoAutoplay = true
    @AppStorage("images_fullscreen_continuous") private var fullscreenContinuous = false
    @AppStorage("images_fullscreen_continuous_duration") private var continuousDurationSeconds = 3
    @ObservedObject private var appearance = AppearanceManager.shared

    private let durationOptions = [2, 3, 5, 8, 10]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            CatalogFilterSortToggleRow(label: tr("autoplay"), isOn: $videoAutoplay)
            ImageViewingOptionsCards(showsGridFit: true)
            continuousCard
        }
    }

    private var continuousCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                Text(tr("continuous"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                    .frame(minWidth: CatalogFilterSortSheetLayout.labelColumnWidth, maxWidth: .infinity, alignment: .leading)
                Toggle("", isOn: $fullscreenContinuous)
                    .labelsHidden()
                    .tint(appearance.tintColor)
            }

            if fullscreenContinuous {
                HStack(alignment: .center, spacing: 12) {
                    Text(tr("still_duration"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                        .frame(minWidth: CatalogFilterSortSheetLayout.labelColumnWidth, alignment: .leading)
                    // The chips scroll instead of squeezing the label.
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(durationOptions, id: \.self) { seconds in
                                CatalogFilterChip(
                                    title: "\(seconds)s",
                                    isActive: continuousDurationSeconds == seconds
                                ) {
                                    continuousDurationSeconds = seconds
                                }
                            }
                        }
                    }
                }
            }
        }
        .catalogFilterSortControlCardChrome()
    }
}

// MARK: - Shared chips / rows

struct CatalogFilterChip: View {
    let title: String
    let isActive: Bool
    let action: () -> Void
    @ObservedObject private var appearance = AppearanceManager.shared

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(isActive ? appearance.tintColor : Color.secondaryAppBackground)
                .foregroundColor(isActive ? Color.onAppTint : .primary)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct CatalogFilterRow<Chips: View>: View {
    let label: String
    @ViewBuilder var chips: () -> Chips

    var body: some View {
        HStack(spacing: 12) {
            Text(label)
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.secondary)
                .frame(width: CatalogFilterSortSheetLayout.labelColumnWidth, alignment: .leading)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    chips()
                }
                .padding(.vertical, 12)
            }
        }
        .padding(.horizontal, 16)
    }
}

// MARK: - Name / title regex search

/// Compact "Name or regex" field at the top of every catalog Settings sheet.
///
/// Writes a `MATCHES_REGEX` `StringCriterionInput` (`(?i)<pattern>`) on the entity's name/title
/// key straight into the sheet's `FilterCriteriaDocument` — the live filter state the host keeps
/// (FAB dot, Reset, tab switches, Save / Save as all read it). The editor rows below hide that
/// criterion, so a loaded preset's name regex shows up here instead. Commits on submit, focus
/// loss, sheet dismissal and clear — never per keystroke. Hidden for markers (no title criterion).
struct CatalogNameRegexSearchCard: View {
    @ObservedObject var document: FilterCriteriaDocument
    var onApply: () -> Void

    @State private var text = ""
    @State private var showsInvalidHint = false
    @FocusState private var isFocused: Bool

    /// NSRegularExpression (ICU) as the gate, minus the ICU-only constructs RE2 rejects.
    static func isValidPattern(_ pattern: String) -> Bool {
        guard (try? NSRegularExpression(pattern: pattern)) != nil else { return false }
        let re2Unsupported = ["(?=", "(?!", "(?<=", "(?<!", "(?>"]
        if re2Unsupported.contains(where: { pattern.contains($0) }) { return false }
        // Backreferences (\1 … \9) do not exist in RE2.
        if pattern.range(of: #"\\[1-9]"#, options: .regularExpression) != nil { return false }
        return true
    }

    private var committedPattern: String { document.nameSearchPattern ?? "" }

    var body: some View {
        if document.nameSearchKey != nil {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.secondary)
                    TextField(tr("name_or_regex"), text: $text, prompt: Text(tr("name_or_regex")).foregroundColor(Color.primary.opacity(0.7)))
                        .font(.subheadline)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.none)
                        .submitLabel(.search)
                        .focused($isFocused)
                        .onSubmit { commit() }
                    if !text.isEmpty {
                        Button {
                            clear()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(tr("action_clear_search"))
                    }
                }
                if showsInvalidHint {
                    Text(tr("invalid_regex"))
                        .font(.caption)
                        .foregroundColor(.red)
                }
            }
            .catalogFilterSortControlCardChrome()
            .onAppear { text = committedPattern }
            // Reset or a loaded preset / saved filter changed the criterion: mirror it.
            .onChange(of: committedPattern) { _, newValue in
                guard !isFocused else { return }
                text = newValue
                showsInvalidHint = false
            }
            .onChange(of: text) { _, _ in showsInvalidHint = false }
            .onChange(of: isFocused) { _, focused in
                if !focused { commit() }
            }
            .onDisappear { commit() }
        }
    }

    private func commit() {
        var pattern = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = FilterCriteriaDocument.nameSearchRegexPrefix
        if pattern.hasPrefix(prefix) {
            pattern = String(pattern.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard pattern != committedPattern else { return }
        if !pattern.isEmpty {
            guard Self.isValidPattern(prefix + pattern) else {
                showsInvalidHint = true
                return
            }
        }
        showsInvalidHint = false
        let hadPattern = document.nameSearchPattern != nil
        document.setNameSearchPattern(pattern)
        if !pattern.isEmpty || hadPattern { onApply() }
    }

    private func clear() {
        text = ""
        showsInvalidHint = false
        guard document.nameSearchPattern != nil else { return }
        document.setNameSearchPattern("")
        onApply()
    }
}

/// Single-select studio for live filters (scenes / images / galleries); `nil` = any.
struct CatalogStudioLiveFilterPickerRow: View {
    @Binding var selectedStudioId: String?
    let studios: [Studio]
    let isLoading: Bool
    var onAppearLoad: () -> Void
    /// Called when the user picks a different studio (or Any).
    var onSelectionChange: () -> Void

    @ObservedObject private var appearance = AppearanceManager.shared

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(tr("studio"))
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.secondary)
                .frame(width: CatalogFilterSortSheetLayout.labelColumnWidth, alignment: .leading)
            if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, alignment: .trailing)
            } else {
                Picker(tr("studio"), selection: Binding(
                    get: { selectedStudioId ?? "" },
                    set: { new in
                        let next = new.isEmpty ? nil : new
                        guard next != selectedStudioId else { return }
                        selectedStudioId = next
                        onSelectionChange()
                    }
                )) {
                    Text(tr("any")).tag("")
                    // Counterpart to "Any", same meaning as the multi-picker's None row.
                    Text(tr("none")).tag(CatalogLiveChipFilterSupport.noneChipValue)
                    ForEach(studios) { s in
                        Text(s.name).tag(s.id)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .tint(appearance.tintColor)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .onAppear { onAppearLoad() }
    }
}

/// Single-select tag / group / other named entity for scene live filters (`nil` = any).
struct CatalogNamedEntityLiveFilterPickerRow<Item: Identifiable & Equatable>: View where Item.ID == String {
    let title: String
    @Binding var selectedId: String?
    let items: [Item]
    let displayName: (Item) -> String
    let isLoading: Bool
    var onAppearLoad: () -> Void
    var onSelectionChange: () -> Void

    @ObservedObject private var appearance = AppearanceManager.shared

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.secondary)
                .frame(width: CatalogFilterSortSheetLayout.labelColumnWidth, alignment: .leading)
            if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, alignment: .trailing)
            } else {
                Picker(title, selection: Binding(
                    get: { selectedId ?? "" },
                    set: { new in
                        let next = new.isEmpty ? nil : new
                        guard next != selectedId else { return }
                        selectedId = next
                        onSelectionChange()
                    }
                )) {
                    Text(tr("any")).tag("")
                    Text(tr("none")).tag(CatalogLiveChipFilterSupport.noneChipValue)
                    ForEach(items) { item in
                        Text(displayName(item)).tag(item.id)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .tint(appearance.tintColor)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .onAppear { onAppearLoad() }
    }
}

/// Inline multi-select picker for live filters. It intentionally does not use `Picker(.menu)`,
/// because menus close after every tap; this stays open while the user toggles multiple rows.
struct CatalogNamedEntityLiveFilterMultiPickerRow<Item: Identifiable & Equatable>: View where Item.ID == String {
    let title: String
    @Binding var selectedIds: [String]
    /// When bound, each row cycles none → include → exclude, mirroring the Stash web UI's green
    /// check / red cross. Left `nil` the picker stays a plain include-only list.
    var excludedIds: Binding<[String]>? = nil
    /// When bound, the match mode is offered as the first entry of the expanded list (like the
    /// web UI's "(Any of)") instead of as a separate dropdown next to the criterion.
    var matchMode: Binding<String>? = nil
    var matchModeOptions: [StashCriterionModifier] = []
    let items: [Item]
    let displayName: (Item) -> String
    let isLoading: Bool
    var onAppearLoad: () -> Void
    var onSelectionChange: () -> Void
    /// Set to enable name search. `items` only ever holds the *most used* entries (the pickers fetch
    /// them sorted by usage count), so anything in the long tail is missing. With a kind set, the row
    /// queries the server and appends the hits to its own list.
    var searchKind: FilterPickerOptionsStore.Kind? = nil

    @ObservedObject private var appearance = AppearanceManager.shared
    @ObservedObject private var pickerStore = FilterPickerOptionsStore.shared
    @State private var isExpanded = false
    @State private var searchText = ""
    /// Order of the chosen (included or excluded) ids at the top of the list: what was chosen when
    /// the list opened, then each newly chosen id appended. Cycling include → exclude keeps the
    /// row in place instead of moving it between the two lists.
    @State private var selectionOrder: [String] = []

    /// Flattened id/name pairs — lets server hits (`FilterEntityOption`) sit next to the caller's
    /// own `Item` type without either side knowing about the other.
    fileprivate struct PickerEntry: Identifiable, Equatable {
        let id: String
        let name: String
        var aliases: [String] = []

        func matches(_ term: String) -> Bool {
            name.localizedCaseInsensitiveContains(term)
                || aliases.contains { $0.localizedCaseInsensitiveContains(term) }
        }
    }

    private var entries: [PickerEntry] {
        let hits = searchKind.map { pickerStore.searchHits($0) } ?? []
        // The caller's items know no aliases, a tag found through one needs them from its hit.
        let hitAliases = Dictionary(hits.map { ($0.id, $0.aliases) }, uniquingKeysWith: { first, _ in first })
        var out = items.map { PickerEntry(id: $0.id, name: displayName($0), aliases: hitAliases[$0.id] ?? []) }
        var seen = Set(out.map(\.id))
        for hit in hits where !seen.contains(hit.id) {
            seen.insert(hit.id)
            out.append(PickerEntry(id: hit.id, name: hit.name, aliases: hit.aliases))
        }
        return out
    }

    /// Chosen entries (included and excluded) always come first, whatever the search text says —
    /// then the search results without them. Narrowing only applies to the unchosen rest, so
    /// ticking an entry and typing on never makes it vanish.
    private var visibleEntries: [PickerEntry] {
        let all = entries
        let chosen = selectedIds + excluded.filter { !selectedIds.contains($0) }
        let chosenSet = Set(chosen)
        let ordered = selectionOrder.filter { chosenSet.contains($0) }
            + chosen.filter { !selectionOrder.contains($0) }
        var byId: [String: PickerEntry] = [:]
        for entry in all where byId[entry.id] == nil { byId[entry.id] = entry }
        let labels = pickerStore.knownLabelsAcrossKinds()
        let pinned: [PickerEntry] = ordered.compactMap { id in
            if let entry = byId[id] { return entry }
            if let name = labels[id] { return PickerEntry(id: id, name: name) }
            // Not loaded yet: keep it reachable (it can still be unticked) once loading is done.
            return isLoading ? nil : PickerEntry(id: id, name: "#\(id)")
        }
        let term = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let rest = all.filter { entry in
            !chosenSet.contains(entry.id)
                && (term.isEmpty || entry.matches(term))
        }
        return pinned + rest
    }

    private var isSearching: Bool {
        searchKind.map { pickerStore.isSearching($0) } ?? false
    }

    private var excluded: [String] { excludedIds?.wrappedValue ?? [] }

    /// "None" = the criterion matches items that have no such entity at all (`IS_NULL`).
    private var isNoneSelected: Bool {
        matchMode?.wrappedValue == StashCriterionModifier.isNull.rawValue
    }

    private var selectedSummary: String {
        if isNoneSelected { return tr("none") }
        guard !selectedIds.isEmpty || !excluded.isEmpty else { return tr("any") }
        let names = entries.filter { selectedIds.contains($0.id) }.map(\.name)
        var summary: String
        if names.isEmpty {
            summary = selectedIds.isEmpty ? "" : tr("arg_selected_count", selectedIds.count)
        } else if names.count <= 2 {
            summary = names.joined(separator: ", ")
        } else {
            summary = "\(names[0]), \(names[1]) +\(names.count - 2)"
        }
        if !excluded.isEmpty {
            let excludedNames = entries.filter { excluded.contains($0.id) }.map(\.name)
            let listed = excludedNames.count <= 2
                ? excludedNames.joined(separator: ", ")
                : "\(excludedNames[0]) +\(excludedNames.count - 1)"
            let suffix = "− \(listed.isEmpty ? "\(excluded.count)" : listed)"
            summary = summary.isEmpty ? suffix : "\(summary) · \(suffix)"
        }
        return summary
    }

    var body: some View {
        VStack(spacing: 0) {
            Button {
                if !isExpanded {
                    selectionOrder = selectedIds + excluded.filter { !selectedIds.contains($0) }
                }
                withAnimation(DesignTokens.Animation.quick) {
                    isExpanded.toggle()
                }
                onAppearLoad()
            } label: {
                HStack(alignment: .center, spacing: 12) {
                    if !title.isEmpty {
                        Text(title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.secondary)
                            .frame(width: CatalogFilterSortSheetLayout.labelColumnWidth, alignment: .leading)
                    }
                    Text(selectedSummary)
                        .font(.subheadline)
                        .foregroundColor(selectedIds.isEmpty ? .secondary : .primary)
                        .lineLimit(1)
                    Spacer()
                    if isLoading {
                        ProgressView()
                    } else {
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(appearance.tintColor)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, title.isEmpty ? 0 : 16)
            .padding(.vertical, title.isEmpty ? 4 : 12)

            if isExpanded {
                VStack(spacing: 0) {
                    // With IS_NULL active there is nothing to pick — the criterion is "has none".
                    if searchKind != nil, !isNoneSelected {
                        searchField
                    }
                    if excludedIds != nil, !isNoneSelected {
                        tristateLegend
                    }
                    if let matchMode, !matchModeOptions.isEmpty, !isNoneSelected {
                        matchModeRow(matchMode)
                        Divider().padding(.leading, title.isEmpty ? 4 : CatalogFilterSortSheetLayout.labelColumnWidth + 28)
                    }
                    Button {
                        selectedIds = []
                        excludedIds?.wrappedValue = []
                        if isNoneSelected { matchMode?.wrappedValue = StashCriterionModifier.includes.rawValue }
                        onSelectionChange()
                    } label: {
                        multiPickerOptionRow(
                            title: tr("any"),
                            state: selectedIds.isEmpty && excluded.isEmpty && !isNoneSelected ? .included : .none
                        )
                    }
                    .buttonStyle(.plain)

                    // Counterpart to "Any": IS_NULL was only reachable through the match-mode menu
                    // under the name "Is null", which nobody reads as "has none at all".
                    if matchMode != nil {
                        Divider().padding(.leading, title.isEmpty ? 4 : CatalogFilterSortSheetLayout.labelColumnWidth + 28)
                        Button {
                            selectedIds = []
                            excludedIds?.wrappedValue = []
                            matchMode?.wrappedValue = StashCriterionModifier.isNull.rawValue
                            onSelectionChange()
                        } label: {
                            multiPickerOptionRow(title: tr("none"), state: isNoneSelected ? .included : .none)
                        }
                        .buttonStyle(.plain)
                    }

                    ForEach(isNoneSelected ? [] : visibleEntries) { entry in
                        Divider().padding(.leading, title.isEmpty ? 4 : CatalogFilterSortSheetLayout.labelColumnWidth + 28)
                        Button {
                            cycle(entry.id)
                        } label: {
                            multiPickerOptionRow(title: entry.name, state: state(of: entry.id))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.bottom, 8)
            }
        }
        .onAppear { onAppearLoad() }
    }

    /// Narrows the loaded list as you type and asks the server for anything the cached
    /// "most used" list never contained.
    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundColor(.secondary)
            TextField(tr("search"), text: $searchText)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onChange(of: searchText) { _, newValue in
                    guard let searchKind else { return }
                    pickerStore.search(searchKind, query: newValue)
                }
            if isSearching {
                ProgressView().controlSize(.small)
            } else if !searchText.isEmpty {
                Button {
                    searchText = ""
                    if let searchKind { pickerStore.search(searchKind, query: "") }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("action_clear_search"))
            }
        }
        // Page colour reads as a recess against the card surface the picker sits on.
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.appBackground)
        .clipShape(Capsule(style: .continuous))
        .padding(.vertical, 4)
    }

    /// Without this nobody finds the third state — the rows look like ordinary checkboxes.
    private var tristateLegend: some View {
        HStack(spacing: 10) {
            Label {
                Text(tr("included"))
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundColor(appearance.tintColor)
            }
            Label {
                Text(tr("excluded"))
            } icon: {
                Image(systemName: "xmark.circle.fill").foregroundColor(.red)
            }
            Spacer(minLength: 0)
        }
        .font(.caption2)
        .foregroundColor(.secondary)
        .padding(.horizontal, 4)
        .padding(.bottom, 6)
    }

    /// Match mode as the first list entry, the way the Stash web UI shows "(Any of)".
    private func matchModeRow(_ binding: Binding<String>) -> some View {
        HStack(spacing: 12) {
            if !title.isEmpty {
                Spacer().frame(width: CatalogFilterSortSheetLayout.labelColumnWidth)
            }
            Menu {
                ForEach(matchModeOptions) { option in
                    Button {
                        binding.wrappedValue = option.rawValue
                        onSelectionChange()
                    } label: {
                        if option.rawValue == binding.wrappedValue {
                            Label(option.label, systemImage: "checkmark")
                        } else {
                            Text(option.label)
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text("(\(currentMatchModeLabel(binding.wrappedValue)))")
                        .font(.subheadline)
                        .italic()
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundColor(appearance.tintColor)
            }
            Spacer()
        }
        .padding(.horizontal, title.isEmpty ? 0 : 16)
        .padding(.vertical, 9)
    }

    private func currentMatchModeLabel(_ raw: String) -> String {
        StashCriterionModifier(rawValue: raw)?.label ?? raw
    }

    fileprivate enum PickerEntryState {
        case none, included, excluded
    }

    private func state(of id: String) -> PickerEntryState {
        if selectedIds.contains(id) { return .included }
        if excluded.contains(id) { return .excluded }
        return .none
    }

    private func multiPickerOptionRow(title optionTitle: String, state: PickerEntryState) -> some View {
        HStack(spacing: 12) {
            if !title.isEmpty {
                Spacer().frame(width: CatalogFilterSortSheetLayout.labelColumnWidth)
            }
            Image(systemName: symbol(for: state))
                .foregroundColor(color(for: state))
            Text(optionTitle)
                .font(.subheadline)
                .foregroundColor(.primary)
                .lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, title.isEmpty ? 0 : 16)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
    }

    private func symbol(for state: PickerEntryState) -> String {
        switch state {
        case .none: return "circle"
        case .included: return "checkmark.circle.fill"
        case .excluded: return "xmark.circle.fill"
        }
    }

    private func color(for state: PickerEntryState) -> Color {
        switch state {
        case .none: return .secondary
        case .included: return appearance.tintColor
        case .excluded: return .red
        }
    }

    /// none → include → exclude → none. Without an `excludedIds` binding it stays a plain toggle.
    private func cycle(_ id: String) {
        if !selectionOrder.contains(id) { selectionOrder.append(id) }
        guard let excludedBinding = excludedIds else {
            if selectedIds.contains(id) {
                selectedIds.removeAll { $0 == id }
            } else {
                selectedIds.append(id)
            }
            onSelectionChange()
            return
        }
        switch state(of: id) {
        case .none:
            selectedIds.append(id)
        case .included:
            selectedIds.removeAll { $0 == id }
            excludedBinding.wrappedValue.append(id)
        case .excluded:
            excludedBinding.wrappedValue.removeAll { $0 == id }
        }
        onSelectionChange()
    }
}

// MARK: - Performer sort (picker + asc/desc)

private enum PerformerCatalogSortFieldKind: String, CaseIterable, Identifiable {
    case name
    case scenes_count
    case images_count
    case galleries_count
    case birthdate
    case updated_at
    case created_at
    case o_counter
    case rating
    case random

    var id: String { rawValue }

    var menuLabel: String {
        switch self {
        case .name: return tr("name")
        case .scenes_count: return tr("scene_count")
        case .images_count: return tr("image_count")
        case .galleries_count: return tr("gallery_count")
        case .birthdate: return tr("birthday")
        case .updated_at: return tr("updated")
        case .created_at: return tr("created")
        case .o_counter: return tr("o_count")
        case .rating: return tr("rating")
        case .random: return tr("random")
        }
    }

    static func from(_ option: StashDBViewModel.PerformerSortOption) -> PerformerCatalogSortFieldKind {
        if option.sortField == "random" { return .random }
        return PerformerCatalogSortFieldKind(rawValue: option.sortField) ?? .scenes_count
    }

    func performerSortOption(ascending: Bool) -> StashDBViewModel.PerformerSortOption {
        switch self {
        case .name: return ascending ? .nameAsc : .nameDesc
        case .scenes_count: return ascending ? .sceneCountAsc : .sceneCountDesc
        case .images_count: return ascending ? .imageCountAsc : .imageCountDesc
        case .galleries_count: return ascending ? .galleryCountAsc : .galleryCountDesc
        case .birthdate: return ascending ? .birthdateAsc : .birthdateDesc
        case .updated_at: return ascending ? .updatedAtAsc : .updatedAtDesc
        case .created_at: return ascending ? .createdAtAsc : .createdAtDesc
        case .o_counter: return ascending ? .oCountAsc : .oCountDesc
        case .rating: return ascending ? .ratingAsc : .ratingDesc
        case .random: return .random
        }
    }
}

private enum PerformerCatalogSortPickerValue: Hashable {
    case known(PerformerCatalogSortFieldKind)
    case unmapped(sortField: String)
    /// Performer detail › "Appears with" only: shared-scene count (client-side, fixed order).
    case sharedScenes

    static func from(_ option: StashDBViewModel.PerformerSortOption) -> PerformerCatalogSortPickerValue {
        if option.sortField == "random" { return .known(.random) }
        if let k = PerformerCatalogSortFieldKind(rawValue: option.sortField) { return .known(k) }
        return .unmapped(sortField: option.sortField)
    }

    var isRandom: Bool {
        if case .known(.random) = self { return true }
        return false
    }

    var isUnmapped: Bool {
        if case .unmapped = self { return true }
        return false
    }

    var isSharedScenes: Bool {
        if case .sharedScenes = self { return true }
        return false
    }

    var knownKind: PerformerCatalogSortFieldKind? {
        if case .known(let k) = self { return k }
        return nil
    }
}

// MARK: - Tag sort

private enum TagCatalogSortFieldKind: String, CaseIterable, Identifiable {
    case name
    case scenes_count
    case images_count
    case galleries_count
    case scene_markers_count
    case performers_count
    case updated_at
    case created_at
    case random

    var id: String { rawValue }

    var menuLabel: String {
        switch self {
        case .name: return tr("name")
        case .scenes_count: return tr("scene_count")
        case .images_count: return tr("image_count")
        case .galleries_count: return tr("gallery_count")
        case .scene_markers_count: return tr("marker_count")
        case .performers_count: return tr("performer_count")
        case .updated_at: return tr("updated")
        case .created_at: return tr("created")
        case .random: return tr("random")
        }
    }

    static func from(_ option: StashDBViewModel.TagSortOption) -> TagCatalogSortFieldKind {
        if option.sortField == "random" { return .random }
        return TagCatalogSortFieldKind(rawValue: option.sortField) ?? .scenes_count
    }

    func tagSortOption(ascending: Bool) -> StashDBViewModel.TagSortOption {
        switch self {
        case .name: return ascending ? .nameAsc : .nameDesc
        case .scenes_count: return ascending ? .sceneCountAsc : .sceneCountDesc
        case .images_count: return ascending ? .imageCountAsc : .imageCountDesc
        case .galleries_count: return ascending ? .galleryCountAsc : .galleryCountDesc
        case .scene_markers_count: return ascending ? .markerCountAsc : .markerCountDesc
        case .performers_count: return ascending ? .performerCountAsc : .performerCountDesc
        case .updated_at: return ascending ? .updatedAtAsc : .updatedAtDesc
        case .created_at: return ascending ? .createdAtAsc : .createdAtDesc
        case .random: return .random
        }
    }
}

private enum TagCatalogSortPickerValue: Hashable {
    case known(TagCatalogSortFieldKind)
    case unmapped(sortField: String)

    static func from(_ option: StashDBViewModel.TagSortOption) -> TagCatalogSortPickerValue {
        if option.sortField == "random" { return .known(.random) }
        if let k = TagCatalogSortFieldKind(rawValue: option.sortField) { return .known(k) }
        return .unmapped(sortField: option.sortField)
    }

    var isRandom: Bool {
        if case .known(.random) = self { return true }
        return false
    }

    var isUnmapped: Bool {
        if case .unmapped = self { return true }
        return false
    }

    var knownKind: TagCatalogSortFieldKind? {
        if case .known(let k) = self { return k }
        return nil
    }
}

// MARK: - Group sort

private enum GroupCatalogSortFieldKind: String, CaseIterable, Identifiable {
    case name
    case scenes_count
    case galleries_count
    case performer_count
    case date
    case rating
    case updated_at
    case created_at
    case random

    var id: String { rawValue }

    var menuLabel: String {
        switch self {
        case .name: return tr("name")
        case .scenes_count: return tr("scene_count")
        case .galleries_count: return tr("gallery_count")
        case .performer_count: return tr("performer_count")
        case .date: return tr("date")
        case .rating: return tr("rating")
        case .updated_at: return tr("updated")
        case .created_at: return tr("created")
        case .random: return tr("random")
        }
    }

    /// Every `GroupSortOption` maps to a kind, so unlike tags there is no "Other" row.
    static func from(_ option: StashDBViewModel.GroupSortOption) -> GroupCatalogSortFieldKind {
        GroupCatalogSortFieldKind(rawValue: option.sortField) ?? .name
    }

    func groupSortOption(ascending: Bool) -> StashDBViewModel.GroupSortOption {
        switch self {
        case .name: return ascending ? .nameAsc : .nameDesc
        case .scenes_count: return ascending ? .sceneCountAsc : .sceneCountDesc
        case .galleries_count: return ascending ? .galleryCountAsc : .galleryCountDesc
        case .performer_count: return ascending ? .performerCountAsc : .performerCountDesc
        case .date: return ascending ? .dateAsc : .dateDesc
        case .rating: return ascending ? .ratingAsc : .ratingDesc
        case .updated_at: return ascending ? .updatedAtAsc : .updatedAtDesc
        case .created_at: return ascending ? .createdAtAsc : .createdAtDesc
        case .random: return .random
        }
    }
}

// MARK: - Studio sort

private enum StudioCatalogSortFieldKind: String, CaseIterable, Identifiable {
    case name
    case scenes_count
    case rating
    case performer_count
    case performer_count_all
    case o_counter
    case o_counter_all
    case scene_markers_count
    case galleries_count
    case images_count
    case updated_at
    case created_at
    case random

    var id: String { rawValue }

    var menuLabel: String {
        switch self {
        case .name: return tr("name")
        case .scenes_count: return tr("scene_count")
        case .rating: return tr("rating")
        case .performer_count: return tr("performer_count")
        case .performer_count_all: return tr("performer_count_incl_sub_studios")
        case .o_counter: return tr("o_count")
        case .o_counter_all: return tr("o_count_incl_sub_studios")
        case .scene_markers_count: return tr("marker_count")
        case .galleries_count: return tr("gallery_count")
        case .images_count: return tr("image_count")
        case .updated_at: return tr("updated")
        case .created_at: return tr("created")
        case .random: return tr("random")
        }
    }

    static func from(_ option: StashDBViewModel.StudioSortOption) -> StudioCatalogSortFieldKind {
        if option.sortField == "random" { return .random }
        return StudioCatalogSortFieldKind(rawValue: option.sortField) ?? .name
    }

    func studioSortOption(ascending: Bool) -> StashDBViewModel.StudioSortOption {
        switch self {
        case .name: return ascending ? .nameAsc : .nameDesc
        case .scenes_count: return ascending ? .sceneCountAsc : .sceneCountDesc
        case .rating: return ascending ? .ratingAsc : .ratingDesc
        case .performer_count: return ascending ? .performerCountAsc : .performerCountDesc
        case .performer_count_all: return ascending ? .performerCountAllAsc : .performerCountAllDesc
        case .o_counter: return ascending ? .oCounterAsc : .oCounterDesc
        case .o_counter_all: return ascending ? .oCounterAllAsc : .oCounterAllDesc
        case .scene_markers_count: return ascending ? .markerCountAsc : .markerCountDesc
        case .galleries_count: return ascending ? .galleryCountAsc : .galleryCountDesc
        case .images_count: return ascending ? .imageCountAsc : .imageCountDesc
        case .updated_at: return ascending ? .updatedAtAsc : .updatedAtDesc
        case .created_at: return ascending ? .createdAtAsc : .createdAtDesc
        case .random: return .random
        }
    }
}

private enum StudioCatalogSortPickerValue: Hashable {
    case known(StudioCatalogSortFieldKind)
    case unmapped(sortField: String)

    static func from(_ option: StashDBViewModel.StudioSortOption) -> StudioCatalogSortPickerValue {
        if option.sortField == "random" { return .known(.random) }
        if let k = StudioCatalogSortFieldKind(rawValue: option.sortField) { return .known(k) }
        return .unmapped(sortField: option.sortField)
    }

    var isRandom: Bool {
        if case .known(.random) = self { return true }
        return false
    }

    var isUnmapped: Bool {
        if case .unmapped = self { return true }
        return false
    }

    var knownKind: StudioCatalogSortFieldKind? {
        if case .known(let k) = self { return k }
        return nil
    }
}

// MARK: - Performers sheet

struct PerformersCatalogFilterSortSheet: View {
    var serverFilters: [StashDBViewModel.SavedFilter]
    var localPresets: [PerformerListLiveFilterPreset]
    @Binding var selectedPresetRowId: String
    @ObservedObject var criteriaDocument: FilterCriteriaDocument
    var sortOption: StashDBViewModel.PerformerSortOption
    var onSortChange: (StashDBViewModel.PerformerSortOption) -> Void


    var onApply: () -> Void
    var onReset: () -> Void
    var onRequestSave: () -> Void
    var onRequestSaveAs: () -> Void
    var onRequestRename: () -> Void
    var onRequestDelete: () -> Void
    /// Performer detail › "Appears with": offers a leading "Shared scenes" sort. `nil` = not offered;
    /// `true` = it is the active sort (`sortOption` is then ignored).
    var sharedScenesSortSelected: Bool? = nil
    var onSelectSharedScenesSort: (() -> Void)? = nil

    @ObservedObject private var appearance = AppearanceManager.shared

    private var hasSelectedPreset: Bool { !selectedPresetRowId.isEmpty }
    private var selectedPresetName: String? {
        if let sid = ListLivePresetTag.parseServerId(selectedPresetRowId) {
            return serverFilters.first { $0.id == sid }?.name
        }
        if let ls = ListLivePresetTag.parseLocalUUIDString(selectedPresetRowId), let uuid = UUID(uuidString: ls) {
            return localPresets.first { $0.id == uuid }?.name
        }
        return nil
    }

    private var currentSortPickerValue: PerformerCatalogSortPickerValue {
        sharedScenesSortSelected == true ? .sharedScenes : PerformerCatalogSortPickerValue.from(sortOption)
    }
    /// Chip value for "field is not set" — see `CatalogLiveChipFilterSupport.noneChipValue`.
    private let noneChip = CatalogLiveChipFilterSupport.noneChipValue

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    CatalogNameRegexSearchCard(document: criteriaDocument, onApply: onApply)
                    filterPickerCard
                    performerSortCard
                    CatalogFilterCriteriaBody(document: criteriaDocument, onChange: onApply)
                }
                .padding(.top, 8)
            }
            .background(Color.appBackground.ignoresSafeArea())
            .catalogSettingsSheetChrome(
                hasSelectedPreset: hasSelectedPreset,
                selectedPresetName: selectedPresetName,
                onReset: onReset,
                onRequestSave: onRequestSave,
                onRequestSaveAs: onRequestSaveAs,
                onRequestRename: onRequestRename,
                onRequestDelete: onRequestDelete
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.appBackground)
    }

    private var filterPickerCard: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(tr("filter"))
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.secondary)
                .frame(width: CatalogFilterSortSheetLayout.labelColumnWidth, alignment: .leading)
            Picker(tr("filter"), selection: $selectedPresetRowId) {
                Text(tr("none")).tag("")
                if !serverFilters.isEmpty {
                    Section {
                        ForEach(serverFilters) { f in
                            Text(f.name).tag(ListLivePresetTag.serverRow(f.id))
                        }
                    }
                }
                if !localPresets.isEmpty {
                    Section {
                        ForEach(localPresets) { preset in
                            Text(preset.name).tag(ListLivePresetTag.localRow(preset.id))
                        }
                    }
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .accessibilityLabel(tr("filter"))
            .tint(appearance.tintColor)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .catalogFilterSortControlCardChrome()
    }

    private var performerSortCard: some View {
        let pickerValue = currentSortPickerValue
        let ascending = sortOption.direction == "ASC"
        let randomMode = pickerValue.isRandom
        let unmappedMode = pickerValue.isUnmapped
        let orderDisabled = randomMode || unmappedMode || pickerValue.isSharedScenes

        let label = Text(tr("action_sort"))
            .font(.subheadline.weight(.semibold))
            .foregroundColor(.secondary)
            // Gives way to a long sort name instead of widening the sheet.
            .frame(minWidth: 44, idealWidth: CatalogFilterSortSheetLayout.labelColumnWidth, maxWidth: CatalogFilterSortSheetLayout.labelColumnWidth, alignment: .leading)
            .layoutPriority(1)
        let chips = HStack(spacing: 6) {
            CatalogFilterChip(title: tr("asc"), isActive: ascending && !orderDisabled) {
                guard let k = pickerValue.knownKind, !orderDisabled else { return }
                onSortChange(k.performerSortOption(ascending: true))
            }
            CatalogFilterChip(title: tr("desc"), isActive: !ascending && !orderDisabled) {
                guard let k = pickerValue.knownKind, !orderDisabled else { return }
                onSortChange(k.performerSortOption(ascending: false))
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .opacity(orderDisabled ? 0.4 : 1)
        .allowsHitTesting(!orderDisabled)
        let picker = Picker(tr("action_sort_type"), selection: Binding(
            get: { currentSortPickerValue },
            set: { newVal in
                switch newVal {
                case .known(let newKind):
                    if newKind == .random {
                        onSortChange(.random)
                    } else if currentSortPickerValue.isSharedScenes {
                        // Leaving the fixed "Shared scenes" order: names read A–Z, counts high first.
                        onSortChange(newKind.performerSortOption(ascending: newKind == .name))
                    } else if currentSortPickerValue.isRandom {
                        onSortChange(newKind.performerSortOption(ascending: false))
                    } else {
                        onSortChange(newKind.performerSortOption(ascending: sortOption.direction == "ASC"))
                    }
                case .sharedScenes:
                    onSelectSharedScenesSort?()
                case .unmapped:
                    break
                }
            }
        )) {
            if sharedScenesSortSelected != nil {
                Text(tr("most_shared")).tag(PerformerCatalogSortPickerValue.sharedScenes)
            }
            if case .unmapped(let f) = pickerValue {
                Text(tr("other_arg", StashSortFieldName.label(f))).tag(PerformerCatalogSortPickerValue.unmapped(sortField: f))
            }
            ForEach(PerformerCatalogSortFieldKind.allCases) { k in
                Text(k.menuLabel).tag(PerformerCatalogSortPickerValue.known(k))
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .tint(appearance.tintColor)
        // "Shared scenes" must not wrap to two lines and stretch the card.
        .fixedSize()
        // One row when it fits; a long sort name takes a second row instead of widening the
        // whole sheet past the screen.
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 8) {
                label
                chips
                Spacer(minLength: 0)
                picker
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 12) {
                    label
                    chips
                    Spacer(minLength: 0)
                }
                HStack {
                    Spacer(minLength: 0)
                    picker
                }
            }
        }
        .catalogFilterSortControlCardChrome()
    }

}

// MARK: - Tags sheet

struct TagsCatalogFilterSortSheet: View {
    var serverFilters: [StashDBViewModel.SavedFilter]
    var localPresets: [TagListLiveFilterPreset]
    @Binding var selectedPresetRowId: String
    @ObservedObject var criteriaDocument: FilterCriteriaDocument
    var sortOption: StashDBViewModel.TagSortOption
    var onSortChange: (StashDBViewModel.TagSortOption) -> Void
    var onApply: () -> Void
    var onReset: () -> Void
    var onRequestSave: () -> Void
    var onRequestSaveAs: () -> Void
    var onRequestRename: () -> Void
    var onRequestDelete: () -> Void
    /// The Tags list itself: offers "Hide sub-tags" and "Include sub-tag content".
    var showsSubTagOptions: Bool = false

    @ObservedObject private var appearance = AppearanceManager.shared
    private var hasSelectedPreset: Bool { !selectedPresetRowId.isEmpty }
    private var selectedPresetName: String? {
        if let sid = ListLivePresetTag.parseServerId(selectedPresetRowId) {
            return serverFilters.first { $0.id == sid }?.name
        }
        if let ls = ListLivePresetTag.parseLocalUUIDString(selectedPresetRowId), let uuid = UUID(uuidString: ls) {
            return localPresets.first { $0.id == uuid }?.name
        }
        return nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    CatalogNameRegexSearchCard(document: criteriaDocument, onApply: onApply)
                    filterPickerCard
                    tagSortCard
                    if showsSubTagOptions {
                        SubTagOptionsCard(showsHide: true)
                    }
                    CatalogFilterCriteriaBody(document: criteriaDocument, onChange: onApply)
                }
                .padding(.top, 8)
            }
            .background(Color.appBackground.ignoresSafeArea())
            .catalogSettingsSheetChrome(
                hasSelectedPreset: hasSelectedPreset,
                selectedPresetName: selectedPresetName,
                onReset: onReset,
                onRequestSave: onRequestSave,
                onRequestSaveAs: onRequestSaveAs,
                onRequestRename: onRequestRename,
                onRequestDelete: onRequestDelete
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.appBackground)
    }

    private var filterPickerCard: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(tr("filter"))
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.secondary)
                .frame(width: CatalogFilterSortSheetLayout.labelColumnWidth, alignment: .leading)
            Picker(tr("filter"), selection: $selectedPresetRowId) {
                Text(tr("none")).tag("")
                if !serverFilters.isEmpty {
                    Section {
                        ForEach(serverFilters) { f in
                            Text(f.name).tag(ListLivePresetTag.serverRow(f.id))
                        }
                    }
                }
                if !localPresets.isEmpty {
                    Section {
                        ForEach(localPresets) { preset in
                            Text(preset.name).tag(ListLivePresetTag.localRow(preset.id))
                        }
                    }
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .tint(appearance.tintColor)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .catalogFilterSortControlCardChrome()
    }

    private var tagSortCard: some View {
        let pickerValue = TagCatalogSortPickerValue.from(sortOption)
        let ascending = sortOption.direction == "ASC"
        let orderDisabled = pickerValue.isRandom || pickerValue.isUnmapped
        let label = Text(tr("action_sort"))
            .font(.subheadline.weight(.semibold))
            .foregroundColor(.secondary)
            // Gives way to a long sort name instead of widening the sheet.
            .frame(minWidth: 44, idealWidth: CatalogFilterSortSheetLayout.labelColumnWidth, maxWidth: CatalogFilterSortSheetLayout.labelColumnWidth, alignment: .leading)
            .layoutPriority(1)
        let chips = HStack(spacing: 6) {
            CatalogFilterChip(title: tr("asc"), isActive: ascending && !orderDisabled) {
                guard let k = pickerValue.knownKind, !orderDisabled else { return }
                onSortChange(k.tagSortOption(ascending: true))
            }
            CatalogFilterChip(title: tr("desc"), isActive: !ascending && !orderDisabled) {
                guard let k = pickerValue.knownKind, !orderDisabled else { return }
                onSortChange(k.tagSortOption(ascending: false))
            }
        }
        .opacity(orderDisabled ? 0.4 : 1)
        .allowsHitTesting(!orderDisabled)
        let picker = Picker(tr("action_sort_type"), selection: Binding(
            get: { TagCatalogSortPickerValue.from(sortOption) },
            set: { newVal in
                switch newVal {
                case .known(let newKind):
                    if newKind == .random {
                        onSortChange(.random)
                    } else if TagCatalogSortPickerValue.from(sortOption).isRandom {
                        onSortChange(newKind.tagSortOption(ascending: false))
                    } else {
                        onSortChange(newKind.tagSortOption(ascending: sortOption.direction == "ASC"))
                    }
                case .unmapped:
                    break
                }
            }
        )) {
            if case .unmapped(let f) = pickerValue {
                Text(tr("other_arg", StashSortFieldName.label(f))).tag(TagCatalogSortPickerValue.unmapped(sortField: f))
            }
            ForEach(TagCatalogSortFieldKind.allCases) { k in
                Text(k.menuLabel).tag(TagCatalogSortPickerValue.known(k))
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .tint(appearance.tintColor)
        // One line: a wrapped label ("Image count") stretched the card.
        .fixedSize()
        // One row when it fits; a long sort name takes a second row instead of widening the
        // whole sheet past the screen.
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 8) {
                label
                chips
                Spacer(minLength: 0)
                picker
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 12) {
                    label
                    chips
                    Spacer(minLength: 0)
                }
                HStack {
                    Spacer(minLength: 0)
                    picker
                }
            }
        }
        .catalogFilterSortControlCardChrome()
    }

}

// MARK: - Studios sheet

struct StudiosCatalogFilterSortSheet: View {
    var serverFilters: [StashDBViewModel.SavedFilter]
    var localPresets: [StudioListLiveFilterPreset]
    @Binding var selectedPresetRowId: String
    @ObservedObject var criteriaDocument: FilterCriteriaDocument
    var sortOption: StashDBViewModel.StudioSortOption
    var onSortChange: (StashDBViewModel.StudioSortOption) -> Void
    var onApply: () -> Void
    var onReset: () -> Void
    var onRequestSave: () -> Void
    var onRequestSaveAs: () -> Void
    var onRequestRename: () -> Void
    var onRequestDelete: () -> Void
    /// The Studios list itself: offers "Hide sub-studios" and "Include sub-studio content".
    var showsSubStudioOptions: Bool = false

    @ObservedObject private var appearance = AppearanceManager.shared
    private var hasSelectedPreset: Bool { !selectedPresetRowId.isEmpty }
    private var selectedPresetName: String? {
        if let sid = ListLivePresetTag.parseServerId(selectedPresetRowId) {
            return serverFilters.first { $0.id == sid }?.name
        }
        if let ls = ListLivePresetTag.parseLocalUUIDString(selectedPresetRowId), let uuid = UUID(uuidString: ls) {
            return localPresets.first { $0.id == uuid }?.name
        }
        return nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    CatalogNameRegexSearchCard(document: criteriaDocument, onApply: onApply)
                    filterPickerCard
                    studioSortCard
                    if showsSubStudioOptions {
                        SubStudioOptionsCard(showsHide: true)
                    }
                    CatalogFilterCriteriaBody(document: criteriaDocument, onChange: onApply)
                }
                .padding(.top, 8)
            }
            .background(Color.appBackground.ignoresSafeArea())
            .catalogSettingsSheetChrome(
                hasSelectedPreset: hasSelectedPreset,
                selectedPresetName: selectedPresetName,
                onReset: onReset,
                onRequestSave: onRequestSave,
                onRequestSaveAs: onRequestSaveAs,
                onRequestRename: onRequestRename,
                onRequestDelete: onRequestDelete
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.appBackground)
    }

    private var filterPickerCard: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(tr("filter"))
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.secondary)
                .frame(width: CatalogFilterSortSheetLayout.labelColumnWidth, alignment: .leading)
            Picker(tr("filter"), selection: $selectedPresetRowId) {
                Text(tr("none")).tag("")
                if !serverFilters.isEmpty {
                    Section {
                        ForEach(serverFilters) { f in
                            Text(f.name).tag(ListLivePresetTag.serverRow(f.id))
                        }
                    }
                }
                if !localPresets.isEmpty {
                    Section {
                        ForEach(localPresets) { preset in
                            Text(preset.name).tag(ListLivePresetTag.localRow(preset.id))
                        }
                    }
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .tint(appearance.tintColor)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .catalogFilterSortControlCardChrome()
    }

    private var studioSortCard: some View {
        let pickerValue = StudioCatalogSortPickerValue.from(sortOption)
        let ascending = sortOption.direction == "ASC"
        let orderDisabled = pickerValue.isRandom || pickerValue.isUnmapped
        let label = Text(tr("action_sort"))
            .font(.subheadline.weight(.semibold))
            .foregroundColor(.secondary)
            // Gives way to a long sort name instead of widening the sheet.
            .frame(minWidth: 44, idealWidth: CatalogFilterSortSheetLayout.labelColumnWidth, maxWidth: CatalogFilterSortSheetLayout.labelColumnWidth, alignment: .leading)
            .layoutPriority(1)
        let chips = HStack(spacing: 6) {
            CatalogFilterChip(title: tr("asc"), isActive: ascending && !orderDisabled) {
                guard let k = pickerValue.knownKind, !orderDisabled else { return }
                onSortChange(k.studioSortOption(ascending: true))
            }
            CatalogFilterChip(title: tr("desc"), isActive: !ascending && !orderDisabled) {
                guard let k = pickerValue.knownKind, !orderDisabled else { return }
                onSortChange(k.studioSortOption(ascending: false))
            }
        }
        .opacity(orderDisabled ? 0.4 : 1)
        .allowsHitTesting(!orderDisabled)
        let picker = Picker(tr("action_sort_type"), selection: Binding(
            get: { StudioCatalogSortPickerValue.from(sortOption) },
            set: { newVal in
                switch newVal {
                case .known(let newKind):
                    if newKind == .random {
                        onSortChange(.random)
                    } else if StudioCatalogSortPickerValue.from(sortOption).isRandom {
                        onSortChange(newKind.studioSortOption(ascending: false))
                    } else {
                        onSortChange(newKind.studioSortOption(ascending: sortOption.direction == "ASC"))
                    }
                case .unmapped:
                    break
                }
            }
        )) {
            if case .unmapped(let f) = pickerValue {
                Text(tr("other_arg", StashSortFieldName.label(f))).tag(StudioCatalogSortPickerValue.unmapped(sortField: f))
            }
            ForEach(StudioCatalogSortFieldKind.allCases.filter { $0.studioSortOption(ascending: false).isAvailableOnServer }) { k in
                Text(k.menuLabel).tag(StudioCatalogSortPickerValue.known(k))
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .tint(appearance.tintColor)
        // One line: a wrapped label ("Image count") stretched the card.
        .fixedSize()
        // One row when it fits; a long sort name ("Anzahl Szenen" beside "Absteigend") takes a
        // second row instead of widening the whole sheet past the screen.
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 8) {
                label
                chips
                Spacer(minLength: 0)
                picker
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 12) {
                    label
                    chips
                    Spacer(minLength: 0)
                }
                HStack {
                    Spacer(minLength: 0)
                    picker
                }
            }
        }
        .catalogFilterSortControlCardChrome()
    }

}

// MARK: - Gallery sort

private enum GalleryCatalogSortFieldKind: String, CaseIterable, Identifiable {
    case title
    case date
    case rating
    case created_at
    case updated_at
    case images_count
    case performer_age
    case random

    var id: String { rawValue }

    var menuLabel: String {
        switch self {
        case .title: return tr("title")
        case .date: return tr("date")
        case .rating: return tr("rating")
        case .created_at: return tr("created")
        case .updated_at: return tr("updated")
        case .images_count: return tr("image_count")
        case .performer_age: return tr("performer_age")
        case .random: return tr("random")
        }
    }

    static func from(_ option: StashDBViewModel.GallerySortOption) -> GalleryCatalogSortFieldKind {
        if option.sortField == "random" { return .random }
        return GalleryCatalogSortFieldKind(rawValue: option.sortField) ?? .date
    }

    func gallerySortOption(ascending: Bool) -> StashDBViewModel.GallerySortOption {
        switch self {
        case .title: return ascending ? .titleAsc : .titleDesc
        case .date: return ascending ? .dateAsc : .dateDesc
        case .rating: return ascending ? .ratingAsc : .ratingDesc
        case .created_at: return ascending ? .createdAtAsc : .createdAtDesc
        case .updated_at: return ascending ? .updatedAtAsc : .updatedAtDesc
        case .images_count: return ascending ? .imageCountAsc : .imageCountDesc
        case .performer_age: return ascending ? .performerAgeAsc : .performerAgeDesc
        case .random: return .random
        }
    }
}

private enum GalleryCatalogSortPickerValue: Hashable {
    case known(GalleryCatalogSortFieldKind)
    case unmapped(sortField: String)

    static func from(_ option: StashDBViewModel.GallerySortOption) -> GalleryCatalogSortPickerValue {
        if option.sortField == "random" { return .known(.random) }
        if let k = GalleryCatalogSortFieldKind(rawValue: option.sortField) { return .known(k) }
        return .unmapped(sortField: option.sortField)
    }

    var isRandom: Bool {
        if case .known(.random) = self { return true }
        return false
    }

    var isUnmapped: Bool {
        if case .unmapped = self { return true }
        return false
    }

    var knownKind: GalleryCatalogSortFieldKind? {
        if case .known(let k) = self { return k }
        return nil
    }
}

// MARK: - Galleries sheet

struct GalleriesCatalogFilterSortSheet: View {
    var serverFilters: [StashDBViewModel.SavedFilter]
    var localPresets: [GalleryListLiveFilterPreset]
    @Binding var selectedPresetRowId: String
    @ObservedObject var criteriaDocument: FilterCriteriaDocument
    var sortOption: StashDBViewModel.GallerySortOption
    var onSortChange: (StashDBViewModel.GallerySortOption) -> Void
    var onApply: () -> Void
    var onReset: () -> Void
    var onRequestSave: () -> Void
    var onRequestSaveAs: () -> Void
    var onRequestRename: () -> Void
    var onRequestDelete: () -> Void

    @ObservedObject private var appearance = AppearanceManager.shared
    private var hasSelectedPreset: Bool { !selectedPresetRowId.isEmpty }
    private var selectedPresetName: String? {
        if let sid = ListLivePresetTag.parseServerId(selectedPresetRowId) {
            return serverFilters.first { $0.id == sid }?.name
        }
        if let ls = ListLivePresetTag.parseLocalUUIDString(selectedPresetRowId), let uuid = UUID(uuidString: ls) {
            return localPresets.first { $0.id == uuid }?.name
        }
        return nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    CatalogNameRegexSearchCard(document: criteriaDocument, onApply: onApply)
                    filterPickerCard
                    gallerySortCard
                    CatalogFilterCriteriaBody(document: criteriaDocument, onChange: onApply)
                }
                .padding(.top, 8)
            }
            .background(Color.appBackground.ignoresSafeArea())
            .catalogSettingsSheetChrome(
                hasSelectedPreset: hasSelectedPreset,
                selectedPresetName: selectedPresetName,
                onReset: onReset,
                onRequestSave: onRequestSave,
                onRequestSaveAs: onRequestSaveAs,
                onRequestRename: onRequestRename,
                onRequestDelete: onRequestDelete
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.appBackground)
    }

    private var filterPickerCard: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(tr("filter"))
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.secondary)
                .frame(width: CatalogFilterSortSheetLayout.labelColumnWidth, alignment: .leading)
            Picker(tr("filter"), selection: $selectedPresetRowId) {
                Text(tr("none")).tag("")
                if !serverFilters.isEmpty {
                    Section {
                        ForEach(serverFilters) { f in
                            Text(f.name).tag(ListLivePresetTag.serverRow(f.id))
                        }
                    }
                }
                if !localPresets.isEmpty {
                    Section {
                        ForEach(localPresets) { preset in
                            Text(preset.name).tag(ListLivePresetTag.localRow(preset.id))
                        }
                    }
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .tint(appearance.tintColor)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .catalogFilterSortControlCardChrome()
    }

    private var gallerySortCard: some View {
        let pickerValue = GalleryCatalogSortPickerValue.from(sortOption)
        let ascending = sortOption.direction == "ASC"
        let orderDisabled = pickerValue.isRandom || pickerValue.isUnmapped
        let label = Text(tr("action_sort"))
            .font(.subheadline.weight(.semibold))
            .foregroundColor(.secondary)
            // Gives way to a long sort name instead of widening the sheet.
            .frame(minWidth: 44, idealWidth: CatalogFilterSortSheetLayout.labelColumnWidth, maxWidth: CatalogFilterSortSheetLayout.labelColumnWidth, alignment: .leading)
            .layoutPriority(1)
        let chips = HStack(spacing: 6) {
            CatalogFilterChip(title: tr("asc"), isActive: ascending && !orderDisabled) {
                guard let k = pickerValue.knownKind, !orderDisabled else { return }
                onSortChange(k.gallerySortOption(ascending: true))
            }
            CatalogFilterChip(title: tr("desc"), isActive: !ascending && !orderDisabled) {
                guard let k = pickerValue.knownKind, !orderDisabled else { return }
                onSortChange(k.gallerySortOption(ascending: false))
            }
        }
        .opacity(orderDisabled ? 0.4 : 1)
        .allowsHitTesting(!orderDisabled)
        let picker = Picker(tr("action_sort_type"), selection: Binding(
            get: { GalleryCatalogSortPickerValue.from(sortOption) },
            set: { newVal in
                switch newVal {
                case .known(let newKind):
                    if newKind == .random {
                        onSortChange(.random)
                    } else if GalleryCatalogSortPickerValue.from(sortOption).isRandom {
                        onSortChange(newKind.gallerySortOption(ascending: false))
                    } else {
                        onSortChange(newKind.gallerySortOption(ascending: sortOption.direction == "ASC"))
                    }
                case .unmapped:
                    break
                }
            }
        )) {
            if case .unmapped(let f) = pickerValue {
                Text(tr("other_arg", StashSortFieldName.label(f))).tag(GalleryCatalogSortPickerValue.unmapped(sortField: f))
            }
            ForEach(GalleryCatalogSortFieldKind.allCases.filter { $0.gallerySortOption(ascending: false).isAvailableOnServer }) { k in
                Text(k.menuLabel).tag(GalleryCatalogSortPickerValue.known(k))
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .tint(appearance.tintColor)
        // One line: a wrapped label ("Image count") stretched the card.
        .fixedSize()
        // One row when it fits; a long sort name takes a second row instead of widening the
        // whole sheet past the screen.
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 8) {
                label
                chips
                Spacer(minLength: 0)
                picker
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 12) {
                    label
                    chips
                    Spacer(minLength: 0)
                }
                HStack {
                    Spacer(minLength: 0)
                    picker
                }
            }
        }
        .catalogFilterSortControlCardChrome()
    }

}

// MARK: - Image sort

private enum ImageCatalogSortFieldKind: String, CaseIterable, Identifiable {
    case title
    case date
    case rating
    case created_at
    case updated_at
    case performer_age
    case random

    var id: String { rawValue }

    var menuLabel: String {
        switch self {
        case .title: return tr("title")
        case .date: return tr("date")
        case .rating: return tr("rating")
        case .created_at: return tr("created")
        case .updated_at: return tr("updated")
        case .performer_age: return tr("performer_age")
        case .random: return tr("random")
        }
    }

    static func from(_ option: StashDBViewModel.ImageSortOption) -> ImageCatalogSortFieldKind {
        if option.sortField == "random" { return .random }
        return ImageCatalogSortFieldKind(rawValue: option.sortField) ?? .date
    }

    func imageSortOption(ascending: Bool) -> StashDBViewModel.ImageSortOption {
        switch self {
        case .title: return ascending ? .titleAsc : .titleDesc
        case .date: return ascending ? .dateAsc : .dateDesc
        case .rating: return ascending ? .ratingAsc : .ratingDesc
        case .created_at: return ascending ? .createdAtAsc : .createdAtDesc
        case .updated_at: return ascending ? .updatedAtAsc : .updatedAtDesc
        case .performer_age: return ascending ? .performerAgeAsc : .performerAgeDesc
        case .random: return .random
        }
    }
}

private enum ImageCatalogSortPickerValue: Hashable {
    case known(ImageCatalogSortFieldKind)
    case unmapped(sortField: String)

    static func from(_ option: StashDBViewModel.ImageSortOption) -> ImageCatalogSortPickerValue {
        if option.sortField == "random" { return .known(.random) }
        if let k = ImageCatalogSortFieldKind(rawValue: option.sortField) { return .known(k) }
        return .unmapped(sortField: option.sortField)
    }

    var isRandom: Bool {
        if case .known(.random) = self { return true }
        return false
    }

    var isUnmapped: Bool {
        if case .unmapped = self { return true }
        return false
    }

    var knownKind: ImageCatalogSortFieldKind? {
        if case .known(let k) = self { return k }
        return nil
    }
}

// MARK: - Images sheet

struct ImagesCatalogFilterSortSheet: View {
    var serverFilters: [StashDBViewModel.SavedFilter]
    var localPresets: [ImageListLiveFilterPreset]
    @Binding var selectedPresetRowId: String
    @ObservedObject var criteriaDocument: FilterCriteriaDocument
    var filterMenuTitleFallback: String? = nil
    /// Hidden for Reels clips (`fetchClips` pins `path` and ignores live `path`).
    var showMediaTypeFilter: Bool = true
    var sortOption: StashDBViewModel.ImageSortOption
    var onSortChange: (StashDBViewModel.ImageSortOption) -> Void
    @Binding var liveMediaKind: ImageListMediaKind
    var onApply: () -> Void
    var onReset: () -> Void
    var onRequestSave: () -> Void
    var onRequestSaveAs: () -> Void
    var onRequestRename: () -> Void
    var onRequestDelete: () -> Void
    /// When `true`, shows Immersive Scaling / Continuous Play (Feeds clips sheet).
    var showsFeedsPlaybackSettings: Bool = false
    /// When `true`, shows 1/row Images video autoplay toggle.
    var showsImagesFeedAutoplaySetting: Bool = false
    /// Which stored per-row layout this list uses; `nil` hides the row (Feeds).
    var cardColumnScope: CatalogCardColumnScope? = nil
    /// Shown instead of the stored layout while the list forces one (gallery opened from a feed).
    var forcedCardColumns: CatalogCardColumns? = nil
    /// Extra hook after the layout changed (ImagesView drops its forced 1/row).
    var onCardColumnsChange: ((CatalogCardColumns) -> Void)? = nil
    @ObservedObject private var tabManager = TabManager.shared

    @ObservedObject private var appearance = AppearanceManager.shared
    private var hasSelectedPreset: Bool { !selectedPresetRowId.isEmpty }
    private var selectedPresetName: String? {
        if let sid = ListLivePresetTag.parseServerId(selectedPresetRowId) {
            return serverFilters.first { $0.id == sid }?.name
        }
        if let ls = ListLivePresetTag.parseLocalUUIDString(selectedPresetRowId), let uuid = UUID(uuidString: ls) {
            return localPresets.first { $0.id == uuid }?.name
        }
        return nil
    }

    private var filterMenuCollapsedTitle: String {
        if selectedPresetRowId.isEmpty { return tr("none") }
        if let sid = ListLivePresetTag.parseServerId(selectedPresetRowId),
           let f = serverFilters.first(where: { $0.id == sid }) {
            return f.name
        }
        if let ls = ListLivePresetTag.parseLocalUUIDString(selectedPresetRowId),
           let uuid = UUID(uuidString: ls),
           let p = localPresets.first(where: { $0.id == uuid }) {
            return p.name
        }
        if let fb = filterMenuTitleFallback?.trimmingCharacters(in: .whitespacesAndNewlines), !fb.isEmpty {
            return fb
        }
        return tr("none")
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    CatalogNameRegexSearchCard(document: criteriaDocument, onApply: onApply)
                    filterPickerCard
                    imageSortCard
                    if showMediaTypeFilter {
                        imageMediaTypeCard
                    }
                    if let cardColumnScope {
                        cardColumnsCard(cardColumnScope)
                    }
                    if showsFeedsPlaybackSettings {
                        // The images sheet inside Feeds is the Clips mode.
                        FeedsPlaybackSettingsCard(forClips: true)
                    }
                    if showsImagesFeedAutoplaySetting {
                        ImagesFeedAutoplaySettingsCard()
                    }
                    CatalogFilterCriteriaBody(document: criteriaDocument, onChange: onApply)
                }
                .padding(.top, 8)
            }
            .background(Color.appBackground.ignoresSafeArea())
            .catalogSettingsSheetChrome(
                hasSelectedPreset: hasSelectedPreset,
                selectedPresetName: selectedPresetName,
                onReset: onReset,
                onRequestSave: onRequestSave,
                onRequestSaveAs: onRequestSaveAs,
                onRequestRename: onRequestRename,
                onRequestDelete: onRequestDelete
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.appBackground)
    }

    private var filterPickerCard: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(tr("filter"))
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.secondary)
                .frame(width: CatalogFilterSortSheetLayout.labelColumnWidth, alignment: .leading)
            Picker(tr("filter"), selection: $selectedPresetRowId) {
                Text(tr("none")).tag("")
                if selectedPresetRowId.isEmpty == false,
                   serverFilters.contains(where: { ListLivePresetTag.serverRow($0.id) == selectedPresetRowId }) == false,
                   localPresets.contains(where: { ListLivePresetTag.localRow($0.id) == selectedPresetRowId }) == false {
                    Text(filterMenuCollapsedTitle).tag(selectedPresetRowId)
                }
                if !serverFilters.isEmpty {
                    Section {
                        ForEach(serverFilters) { f in
                            Text(f.name).tag(ListLivePresetTag.serverRow(f.id))
                        }
                    }
                }
                if !localPresets.isEmpty {
                    Section {
                        ForEach(localPresets) { preset in
                            Text(preset.name).tag(ListLivePresetTag.localRow(preset.id))
                        }
                    }
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .accessibilityLabel(tr("filter"))
            .tint(appearance.tintColor)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .catalogFilterSortControlCardChrome()
    }

    private var imageSortCard: some View {
        let pickerValue = ImageCatalogSortPickerValue.from(sortOption)
        let ascending = sortOption.direction == "ASC"
        let orderDisabled = pickerValue.isRandom || pickerValue.isUnmapped
        let label = Text(tr("action_sort"))
            .font(.subheadline.weight(.semibold))
            .foregroundColor(.secondary)
            // Gives way to a long sort name instead of widening the sheet.
            .frame(minWidth: 44, idealWidth: CatalogFilterSortSheetLayout.labelColumnWidth, maxWidth: CatalogFilterSortSheetLayout.labelColumnWidth, alignment: .leading)
            .layoutPriority(1)
        let chips = HStack(spacing: 6) {
            CatalogFilterChip(title: tr("asc"), isActive: ascending && !orderDisabled) {
                guard let k = pickerValue.knownKind, !orderDisabled else { return }
                onSortChange(k.imageSortOption(ascending: true))
            }
            CatalogFilterChip(title: tr("desc"), isActive: !ascending && !orderDisabled) {
                guard let k = pickerValue.knownKind, !orderDisabled else { return }
                onSortChange(k.imageSortOption(ascending: false))
            }
        }
        .opacity(orderDisabled ? 0.4 : 1)
        .allowsHitTesting(!orderDisabled)
        let picker = Picker(tr("action_sort_type"), selection: Binding(
            get: { ImageCatalogSortPickerValue.from(sortOption) },
            set: { newVal in
                switch newVal {
                case .known(let newKind):
                    if newKind == .random {
                        onSortChange(.random)
                    } else if ImageCatalogSortPickerValue.from(sortOption).isRandom {
                        onSortChange(newKind.imageSortOption(ascending: false))
                    } else {
                        onSortChange(newKind.imageSortOption(ascending: sortOption.direction == "ASC"))
                    }
                case .unmapped:
                    break
                }
            }
        )) {
            if case .unmapped(let f) = pickerValue {
                Text(tr("other_arg", StashSortFieldName.label(f))).tag(ImageCatalogSortPickerValue.unmapped(sortField: f))
            }
            ForEach(ImageCatalogSortFieldKind.allCases.filter { $0.imageSortOption(ascending: false).isAvailableOnServer }) { k in
                Text(k.menuLabel).tag(ImageCatalogSortPickerValue.known(k))
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .tint(appearance.tintColor)
        // One line: a wrapped label ("Image count") stretched the card.
        .fixedSize()
        // One row when it fits; a long sort name takes a second row instead of widening the
        // whole sheet past the screen.
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 8) {
                label
                chips
                Spacer(minLength: 0)
                picker
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 12) {
                    label
                    chips
                    Spacer(minLength: 0)
                }
                HStack {
                    Spacer(minLength: 0)
                    picker
                }
            }
        }
        .catalogFilterSortControlCardChrome()
    }

    /// 1 or 2 cards per row for this list (replaces the old in-view columns toggle).
    private func cardColumnsCard(_ scope: CatalogCardColumnScope) -> some View {
        let current = forcedCardColumns ?? tabManager.catalogCardColumns(for: scope)
        func pick(_ columns: CatalogCardColumns) {
            withAnimation(DesignTokens.Animation.quick) {
                tabManager.setCatalogCardColumns(columns, for: scope)
                onCardColumnsChange?(columns)
            }
        }
        return HStack(alignment: .center, spacing: 12) {
            Text(tr("per_row"))
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.secondary)
                .frame(width: CatalogFilterSortSheetLayout.labelColumnWidth, alignment: .leading)
            HStack(spacing: 6) {
                CatalogFilterChip(title: "1", isActive: current == .one) { pick(.one) }
                CatalogFilterChip(title: "2", isActive: current == .two) { pick(.two) }
            }
            Spacer(minLength: 0)
        }
        .catalogFilterSortControlCardChrome()
    }

    private var imageMediaTypeCard: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(tr("type"))
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.secondary)
                .frame(width: CatalogFilterSortSheetLayout.labelColumnWidth, alignment: .leading)
            HStack(spacing: 6) {
                CatalogFilterChip(title: tr("any"), isActive: liveMediaKind == .all) { liveMediaKind = .all; onApply() }
                CatalogFilterChip(title: tr("image"), isActive: liveMediaKind == .stillImage) { liveMediaKind = .stillImage; onApply() }
                CatalogFilterChip(title: tr("video"), isActive: liveMediaKind == .video) { liveMediaKind = .video; onApply() }
            }
            Spacer(minLength: 0)
        }
        .catalogFilterSortControlCardChrome()
    }

}

// MARK: - Scene live chips (shared by Reels + catalog-style callers)

/// Holds the same chip-backed scene criteria as ``ScenesView``’s live filter sheet (subset of `SceneFilterType`).
struct SceneLiveChipRowState: Equatable {
    var minRating: Int = 0
    var organized: Bool? = nil
    var interactive: Bool? = nil
    var orientation: String? = nil
    var performerCount: Int? = nil
    var resolution: String? = nil
    var performerFavorite: Bool? = nil
    var oCounterTag: String? = nil
    /// Studio ids for `studios` `INCLUDES`; empty = any.
    var studioIds: [String] = []
    /// Tag ids for `tags` `INCLUDES`; empty = any.
    var tagIds: [String] = []
    /// Group ids for `groups` `INCLUDES`; empty = any.
    var groupIds: [String] = []

    var isLiveFilterActive: Bool {
        minRating != 0 || organized != nil || interactive != nil || orientation != nil
            || performerCount != nil || resolution != nil || performerFavorite != nil || oCounterTag != nil
            || !studioIds.isEmpty || !tagIds.isEmpty || !groupIds.isEmpty
    }

    func activeLiveFilterDict() -> [String: Any] {
        var dict: [String: Any] = [:]
        if minRating == -1 {
            dict["rating100"] = ["modifier": "IS_NULL"]
        } else if minRating > 0 {
            dict["rating100"] = ["value": (minRating * 20 - 1), "modifier": "GREATER_THAN"]
        }
        if let org = organized { dict["organized"] = org }
        if let interactive { dict["interactive"] = interactive }
        if let orientation {
            dict["orientation"] = ["value": [orientation]]
        }
        if let count = performerCount {
            if count == 3 {
                dict["performer_count"] = ["value": 2, "modifier": "GREATER_THAN"]
            } else {
                dict["performer_count"] = ["value": count, "modifier": "EQUALS"]
            }
        }
        if let resolution {
            dict["resolution"] = ["value": resolution, "modifier": "EQUALS"]
        }
        if let fav = performerFavorite { dict["performer_favorite"] = fav }
        if let tag = oCounterTag, let oc = sceneLiveOCounterCriterion(from: tag) {
            dict["o_counter"] = oc
        }
        if !studioIds.isEmpty {
            dict["studios"] = ["modifier": "INCLUDES", "value": studioIds, "depth": 0]
        }
        if !tagIds.isEmpty {
            dict["tags"] = ["modifier": "INCLUDES", "value": tagIds, "depth": 0]
        }
        if !groupIds.isEmpty {
            dict["groups"] = ["modifier": "INCLUDES", "value": groupIds, "depth": 0]
        }
        return dict
    }

    func effectiveLiveFilter(for selectedFilter: StashDBViewModel.SavedFilter?) -> [String: Any] {
        var dict: [String: Any] = SceneLiveChipFilterSupport.savedFilterSupportsLiveChipEditor(selectedFilter)
            ? activeLiveFilterDict()
            : [:]
        if !studioIds.isEmpty {
            dict["studios"] = ["modifier": "INCLUDES", "value": studioIds, "depth": 0]
        }
        if !tagIds.isEmpty {
            dict["tags"] = ["modifier": "INCLUDES", "value": tagIds, "depth": 0]
        }
        if !groupIds.isEmpty {
            dict["groups"] = ["modifier": "INCLUDES", "value": groupIds, "depth": 0]
        }
        if minRating == -1 {
            dict["rating100"] = ["modifier": "IS_NULL"]
        } else if minRating > 0, dict["rating100"] == nil {
            dict["rating100"] = ["value": (minRating * 20 - 1), "modifier": "GREATER_THAN"]
        }
        return dict
    }

    mutating func clearChipsOnly() {
        minRating = 0
        organized = nil
        interactive = nil
        orientation = nil
        performerCount = nil
        resolution = nil
        performerFavorite = nil
        oCounterTag = nil
        studioIds = []
        tagIds = []
        groupIds = []
    }

    mutating func mapLiveFragmentToChips(_ frag: [String: Any]) {
        let frag = FilterMapper.sanitize(frag, isMarker: false)
        if let rating = frag["rating100"] as? [String: Any] {
            let mod = (rating["modifier"] as? String) ?? ""
            if mod == "IS_NULL" {
                minRating = -1
            } else if let raw = rating["value"], let v = Self.intFromLiveJSON(raw) {
                // GREATER_THAN 79 = "4 stars or more"; EQUALS 80 from older saves = 4 too.
                minRating = max(0, min(5, (mod == "GREATER_THAN" ? v + 1 : v) / 20))
            } else {
                minRating = 0
            }
        } else {
            minRating = 0
        }
        organized = Self.boolFromLiveJSON(frag["organized"])
        interactive = Self.boolFromLiveJSON(frag["interactive"])
        if let orient = frag["orientation"] as? [String: Any], let vals = orient["value"] as? [String], let first = vals.first {
            orientation = first
        } else if let orient = frag["orientation"] as? [String: Any], let vals = orient["value"] as? [Any] {
            orientation = vals.compactMap { $0 as? String }.first
        } else {
            orientation = nil
        }
        if let pc = frag["performer_count"] as? [String: Any], let raw = pc["value"], let v = Self.intFromLiveJSON(raw) {
            let mod = (pc["modifier"] as? String) ?? "EQUALS"
            if mod == "GREATER_THAN", v == 2 {
                performerCount = 3
            } else {
                performerCount = v
            }
        } else {
            performerCount = nil
        }
        if let res = frag["resolution"] as? [String: Any], let s = res["value"] as? String {
            resolution = s
        } else {
            resolution = nil
        }
        performerFavorite = Self.boolFromLiveJSON(frag["performer_favorite"])
        if let oc = frag["o_counter"] as? [String: Any],
           let mod = oc["modifier"] as? String,
           let raw = oc["value"],
           let v = Self.intFromLiveJSON(raw) {
            oCounterTag = "\(mod):\(v)"
        } else {
            oCounterTag = nil
        }
        studioIds = SceneLiveChipFilterSupport.includesIds(fromCriterion: frag["studios"])
        tagIds = SceneLiveChipFilterSupport.includesIds(fromCriterion: frag["tags"])
        groupIds = SceneLiveChipFilterSupport.includesIds(fromCriterion: frag["groups"])
    }

    mutating func syncLiveChipsToMatchSelectedFilter(_ selectedFilter: StashDBViewModel.SavedFilter?, savedFilters: [String: StashDBViewModel.SavedFilter]) {
        guard let f = selectedFilter else {
            clearChipsOnly()
            return
        }
        if let meta = f.stashyScenePresetMetadata {
            let base: StashDBViewModel.SavedFilter?
            if let bid = meta.baseSavedFilterId, let b = savedFilters[bid] {
                base = b
            } else {
                base = nil
            }
            if SceneLiveChipFilterSupport.savedFilterSupportsLiveChipEditor(base) {
                mapLiveFragmentToChips(meta.liveFragment)
            } else {
                clearChipsOnly()
                studioIds = SceneLiveChipFilterSupport.includesIds(fromCriterion: meta.liveFragment["studios"])
                tagIds = SceneLiveChipFilterSupport.includesIds(fromCriterion: meta.liveFragment["tags"])
                groupIds = SceneLiveChipFilterSupport.includesIds(fromCriterion: meta.liveFragment["groups"])
            }
        } else if SceneLiveChipFilterSupport.savedFilterSupportsLiveChipEditor(f) {
            if let raw = f.filterDict {
                mapLiveFragmentToChips(raw)
            } else {
                clearChipsOnly()
            }
        } else {
            clearChipsOnly()
            let flat: [String: Any]? = {
                if let raw = f.filterDict { return FilterMapper.sanitize(raw, isMarker: false) }
                if let obj = f.object_filter, let objDict = obj.value as? [String: Any] {
                    return FilterMapper.sanitize(objDict, isMarker: false)
                }
                return nil
            }()
            if let flat {
                studioIds = SceneLiveChipFilterSupport.includesIds(fromCriterion: flat["studios"])
                tagIds = SceneLiveChipFilterSupport.includesIds(fromCriterion: flat["tags"])
                groupIds = SceneLiveChipFilterSupport.includesIds(fromCriterion: flat["groups"])
            }
        }
    }

    private static func boolFromLiveJSON(_ value: Any?) -> Bool? {
        guard let value else { return nil }
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber { return n.boolValue }
        if let d = value as? [String: Any], let inner = d["value"] { return boolFromLiveJSON(inner) }
        if let s = value as? String {
            let lower = s.lowercased()
            if ["true", "1", "yes"].contains(lower) { return true }
            if ["false", "0", "no"].contains(lower) { return false }
        }
        return nil
    }

    private static func intFromLiveJSON(_ value: Any) -> Int? {
        if let i = value as? Int { return i }
        if let d = value as? Double { return Int(d) }
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String { return Int(s) }
        return nil
    }
}


// MARK: - Groups sheet

struct GroupsCatalogFilterSortSheet: View {
    var serverFilters: [StashDBViewModel.SavedFilter]
    @Binding var selectedPresetRowId: String
    @ObservedObject var criteriaDocument: FilterCriteriaDocument
    var sortOption: StashDBViewModel.GroupSortOption
    var onSortChange: (StashDBViewModel.GroupSortOption) -> Void
    var onApply: () -> Void
    var onReset: () -> Void
    var onRequestSave: () -> Void
    var onRequestSaveAs: () -> Void
    var onRequestRename: () -> Void
    var onRequestDelete: () -> Void

    @ObservedObject private var appearance = AppearanceManager.shared
    private var hasSelectedPreset: Bool { !selectedPresetRowId.isEmpty }
    private var selectedPresetName: String? {
        if let sid = ListLivePresetTag.parseServerId(selectedPresetRowId) {
            return serverFilters.first { $0.id == sid }?.name
        }
        return nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    CatalogNameRegexSearchCard(document: criteriaDocument, onApply: onApply)
                    HStack(alignment: .center, spacing: 12) {
                        Text(tr("filter"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.secondary)
                            .frame(width: CatalogFilterSortSheetLayout.labelColumnWidth, alignment: .leading)
                        Picker(tr("filter"), selection: $selectedPresetRowId) {
                            Text(tr("none")).tag("")
                            ForEach(serverFilters) { f in
                                Text(f.name).tag(ListLivePresetTag.serverRow(f.id))
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .tint(appearance.tintColor)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .catalogFilterSortControlCardChrome()

                    groupSortCard

                    CatalogFilterCriteriaBody(document: criteriaDocument, onChange: onApply)
                }
                .padding(.top, 8)
            }
            .background(Color.appBackground.ignoresSafeArea())
            .catalogSettingsSheetChrome(
                hasSelectedPreset: hasSelectedPreset,
                selectedPresetName: selectedPresetName,
                onReset: onReset,
                onRequestSave: onRequestSave,
                onRequestSaveAs: onRequestSaveAs,
                onRequestRename: onRequestRename,
                onRequestDelete: onRequestDelete
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.appBackground)
    }

    private var groupSortCard: some View {
        let kind = GroupCatalogSortFieldKind.from(sortOption)
        let ascending = sortOption.direction == "ASC"
        let orderDisabled = kind == .random
        let label = Text(tr("action_sort"))
            .font(.subheadline.weight(.semibold))
            .foregroundColor(.secondary)
            // Gives way to a long sort name instead of widening the sheet.
            .frame(minWidth: 44, idealWidth: CatalogFilterSortSheetLayout.labelColumnWidth, maxWidth: CatalogFilterSortSheetLayout.labelColumnWidth, alignment: .leading)
            .layoutPriority(1)
        let chips = HStack(spacing: 6) {
            CatalogFilterChip(title: tr("asc"), isActive: ascending && !orderDisabled) {
                guard !orderDisabled else { return }
                onSortChange(kind.groupSortOption(ascending: true))
            }
            CatalogFilterChip(title: tr("desc"), isActive: !ascending && !orderDisabled) {
                guard !orderDisabled else { return }
                onSortChange(kind.groupSortOption(ascending: false))
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .opacity(orderDisabled ? 0.4 : 1)
        .allowsHitTesting(!orderDisabled)
        let picker = Picker(tr("action_sort_type"), selection: Binding(
            get: { GroupCatalogSortFieldKind.from(sortOption) },
            set: { newKind in
                if newKind == .random {
                    onSortChange(.random)
                } else if GroupCatalogSortFieldKind.from(sortOption) == .random {
                    onSortChange(newKind.groupSortOption(ascending: false))
                } else {
                    onSortChange(newKind.groupSortOption(ascending: sortOption.direction == "ASC"))
                }
            }
        )) {
            ForEach(GroupCatalogSortFieldKind.allCases) { k in
                Text(k.menuLabel).tag(k)
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .tint(appearance.tintColor)
        // One line: a wrapped label ("Image count") stretched the card.
        .fixedSize()
        // One row when it fits; a long sort name takes a second row instead of widening the
        // whole sheet past the screen.
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 8) {
                label
                chips
                Spacer(minLength: 0)
                picker
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 12) {
                    label
                    chips
                    Spacer(minLength: 0)
                }
                HStack {
                    Spacer(minLength: 0)
                    picker
                }
            }
        }
        .catalogFilterSortControlCardChrome()
    }
}


#endif
