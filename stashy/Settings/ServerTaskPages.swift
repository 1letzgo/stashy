//
//  ServerTaskPages.swift
//  stashy
//
//  Settings › Server: the task entries of the overview (`ToolsServerView`) and one page per
//  task. Scan, Generate and Auto Tag show their options grouped, each with a line of
//  explanation, and start ONE job with everything ticked, Scan and Generate on the whole library
//  or on chosen folders (Generate also on one scene, from the scene page); Identify shows the server's saved
//  setup and runs it; Maintenance holds Clean, Clean generated files, Optimize and Backup.
//  Android: `ui/settings/ServerTaskPages.kt`.
//

#if !os(tvOS)

import SwiftUI

// MARK: - Overview entries

enum ServerTaskEntry: String, CaseIterable, Identifiable {
    case scan, generate, autoTag, identify, maintenance

    /// Cleaning, backup and database optimisation are for admins.
    static var available: [ServerTaskEntry] {
        ServerAccess.current.canAdminister ? allCases : allCases.filter { $0 != .maintenance }
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .scan: return tr("action_scan")
        case .generate: return tr("action_generate")
        case .autoTag: return tr("auto_tag")
        case .identify: return tr("action_identify")
        case .maintenance: return tr("maintenance")
        }
    }

    var hint: String {
        switch self {
        case .scan: return tr("hint_task_scan")
        case .generate: return tr("hint_task_generate")
        case .autoTag: return tr("hint_task_auto_tag")
        case .identify: return tr("hint_task_identify_sources")
        case .maintenance: return tr("hint_task_maintenance")
        }
    }

    var icon: String {
        switch self {
        case .scan: return "arrow.triangle.2.circlepath"
        case .generate: return "wand.and.stars"
        case .autoTag: return "tag"
        case .identify: return "person.crop.square.filled.and.at.rectangle"
        case .maintenance: return "wrench.and.screwdriver"
        }
    }
}

// MARK: - Direct start from the overview

extension ServerTaskEntry {
    /// Scan and Identify also start from their row in the overview.
    var runsDirectly: Bool { self == .scan || self == .identify }

    enum DirectRunResult {
        case started(String)
        case failed(String)
        /// The server was switched while its setup was loading: nothing was started.
        case cancelled
    }

    /// The same job as Start on the task's page without changing anything there: the whole
    /// library, with the remembered options or else the server's.
    @MainActor
    func runDirectly(viewModel: StashDBViewModel) async -> DirectRunResult {
        let serverID = ServerConfigManager.shared.activeConfig?.id
        switch self {
        case .scan:
            let kind = ServerTaskKind.scan
            var selection = ServerTaskOptionsStore.saved(kind)
            if selection == nil {
                selection = await ServerTaskOptionsStore.fetchServerDefaults()?[kind]
            }
            guard ServerConfigManager.shared.activeConfig?.id == serverID else { return .cancelled }
            let options = kind.selection(selection ?? kind.fallbackSelection, in: .library)
            guard kind.canStart(options) else { return .failed(tr("hint_turn_on_one_option_to_start")) }
            let result = await viewModel.startServerTask(kind, input: kind.input(for: options), scope: .library)
            return result.ok
                ? .started(tr("hint_added_to_servers_job_queue"))
                : .failed(result.error ?? tr("hint_server_did_not_start_task"))

        case .identify:
            let loaded = await IdentifySelectionStore.fetchSetup()
            guard ServerConfigManager.shared.activeConfig?.id == serverID else { return .cancelled }
            guard case .success(let found) = loaded else { return .failed(tr("hint_server_did_not_start_task")) }
            guard let setup = found else { return .failed(tr("empty_identify_sources")) }
            let selection = IdentifySelectionStore.saved().map(setup.aligned) ?? setup.defaults
            guard selection.hasSourceOn else { return .failed(tr("hint_turn_on_one_source")) }
            let result = await viewModel.runServerTask(
                "metadataIdentify", field: "metadataIdentify", input: setup.input(for: selection)
            )
            return result.ok
                ? .started(tr("action_identify_started_using_arg", setup.names(for: selection).joined(separator: ", ")))
                : .failed(result.error ?? tr("error_start_identify_please_check_your"))

        case .generate, .autoTag, .maintenance:
            return .cancelled
        }
    }
}

/// One row of the overview: icon, task name, one line on what it does.
struct ServerTaskEntryRow: View {
    let entry: ServerTaskEntry
    @ObservedObject private var appearance = AppearanceManager.shared

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title)
                    .foregroundColor(.primary)
                Text(entry.hint)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } icon: {
            Image(systemName: entry.icon)
                .foregroundColor(appearance.tintColor)
                .frame(width: 24, alignment: .center)
        }
        .padding(.vertical, 2)
    }
}

struct ServerTaskDestination: View {
    let entry: ServerTaskEntry
    @ObservedObject var viewModel: StashDBViewModel

    var body: some View {
        switch entry {
        case .scan: ServerTaskOptionsView(kind: .scan, viewModel: viewModel)
        case .generate: ServerTaskOptionsView(kind: .generate, viewModel: viewModel)
        case .autoTag: ServerTaskOptionsView(kind: .autoTag, viewModel: viewModel)
        case .identify: ServerIdentifyTaskView(viewModel: viewModel)
        case .maintenance: ServerMaintenanceView(viewModel: viewModel)
        }
    }
}

// MARK: - Start bar

/// The one Start button under a task page, above the bottom edge.
private struct ServerTaskStartBar: View {
    let canStart: Bool
    let isStarting: Bool
    let note: String?
    let action: () -> Void
    @ObservedObject private var appearance = AppearanceManager.shared

    var body: some View {
        VStack(spacing: DesignTokens.Spacing.xs) {
            if let note {
                Text(note)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
            Button(action: action) {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    if isStarting { InlineSpinner(tint: Color.onAppTint) }
                    Text(tr("action_start"))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(PrimaryFilledButtonStyle())
            .disabled(!canStart || isStarting)
            .opacity(canStart ? 1 : 0.5)
        }
        // A readable width on iPad, the iPhone Duo's inner screen and macOS.
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, DesignTokens.Tools.contentPadding)
        .padding(.vertical, DesignTokens.Spacing.sm)
        .background(Color.appBackground(for: appearance.currentTheme))
    }
}

// MARK: - Scan / Generate / Auto Tag

struct ServerTaskOptionsView: View {
    let kind: ServerTaskKind
    @ObservedObject var viewModel: StashDBViewModel
    /// Set on the scene page: the task runs on this one scene. The remembered selection is only
    /// read then, so a choice for one scene never becomes the one for the whole library.
    var scene: (id: String, title: String)? = nil

    @ObservedObject private var appearance = AppearanceManager.shared
    @ObservedObject private var configManager = ServerConfigManager.shared
    @Environment(\.stashyDismiss) private var dismiss

    /// The chosen folders; none = the whole library. Not remembered: each visit starts there.
    @State private var folders: [String] = []
    @State private var showFolderPicker = false

    @State private var selection: [String: Bool] = [:]
    /// What the server starts the task with; nil until asked (or when it could not be asked).
    @State private var serverDefaults: [String: Bool]?
    @State private var hasSavedSelection = false
    @State private var isLoaded = false
    @State private var isStarting = false
    @State private var showAutoTagConfirmation = false
    @State private var errorMessage: String?

    private var scope: ServerTaskScope {
        if let scene { return .scene(id: scene.id, title: scene.title) }
        return folders.isEmpty ? .library : .folders(folders)
    }

    private var canStart: Bool { isLoaded && kind.canStart(kind.selection(selection, in: scope)) }

    /// What Start runs on, right above the button.
    private var scopeNote: String? {
        guard kind != .autoTag else { return nil }
        switch scope {
        case .library: return tr("hint_scope_whole_library")
        case .scene, .files: return tr("hint_scope_this_scene")
        case .performer: return nil
        case .folders(let folders):
            return folders.count == 1
                ? tr("hint_scope_folder_arg", folders[0])
                : tr("hint_scope_arg_folders", folders.count)
        }
    }

    var body: some View {
        List {
            if kind != .autoTag { scopeSection }

            ForEach(kind.groups(in: scope)) { group in
                Section {
                    stashyScrollingSectionHeader(tr(group.titleKey))
                    ForEach(Array(group.options.enumerated()), id: \.element.id) { index, option in
                        optionRow(option)
                            .stashyGroupedBlockRow(index: index, count: group.options.count)
                    }
                    if let footerKey = group.footerKey {
                        stashyScrollingSectionFooter(tr(footerKey))
                    }
                }
            }

            if scene == nil {
                Section {
                    Button {
                        resetToServerDefaults()
                    } label: {
                        Label(tr("action_reset_to_server_defaults"), systemImage: "arrow.uturn.backward")
                            .foregroundColor(hasSavedSelection ? appearance.tintColor : .secondary)
                    }
                    .buttonStyle(.borderless)
                    .disabled(!hasSavedSelection)
                    .stashyGroupedSettingsRow()
                    stashyScrollingSectionFooter(tr("hint_task_options_remembered"))
                }
            }
        }
        .stashySettingsList()
        .applyAppBackground()
        .disabled(!isLoaded)
        .stashySettingsDetailChrome(kind.title) {
            if !isLoaded { InlineSpinner() }
        }
        .safeAreaInset(edge: .bottom) {
            ServerTaskStartBar(
                canStart: canStart,
                isStarting: isStarting,
                note: isLoaded && !canStart ? tr("hint_turn_on_one_option_to_start") : scopeNote
            ) {
                if kind == .autoTag {
                    showAutoTagConfirmation = true
                } else {
                    start()
                }
            }
        }
        .alert(tr("confirm_auto_tag_whole_library"), isPresented: $showAutoTagConfirmation) {
            Button(tr("auto_tag")) { start() }
            Button(tr("action_cancel"), role: .cancel) { }
        } message: {
            Text(tr("hint_auto_tag_confirm_arg", autoTagTargetList))
        }
        .alert(kind.title, isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button(tr("ok"), role: .cancel) { }
        } message: {
            Text(errorMessage ?? "")
        }
        .sheet(isPresented: $showFolderPicker) {
            ServerFolderPickerSheet(selection: folders) { folders = $0 }
        }
        .onChange(of: configManager.activeConfig?.id) { _, _ in
            // Folders of another server.
            folders = []
            showFolderPicker = false
        }
        .task(id: configManager.activeConfig?.id) { await load() }
    }

    // MARK: Scope

    @ViewBuilder
    private var scopeSection: some View {
        if let scene {
            Section {
                stashyScrollingSectionHeader(tr("scene"))
                scopeLabel(scene.title, icon: "film")
                    .stashyGroupedSettingsRow()
            }
        } else if kind == .generate && !StashServerCapabilities.supports031 {
            Section {
                stashyScrollingSectionHeader(tr("library"))
                scopeLabel(tr("whole_library"), icon: "externaldrive")
                    .stashyGroupedSettingsRow()
                stashyScrollingSectionFooter(tr("hint_generate_folders_needs_031"))
            }
        } else {
            Section {
                let count = max(folders.count, 1) + 1
                stashyScrollingSectionHeader(tr("library"))
                if folders.isEmpty {
                    scopeLabel(tr("whole_library"), icon: "externaldrive")
                        .stashyGroupedBlockRow(index: 0, count: count)
                } else {
                    ForEach(Array(folders.enumerated()), id: \.element) { index, folder in
                        HStack(spacing: DesignTokens.Spacing.xs) {
                            scopeLabel(folder, icon: "folder.fill")
                            Spacer(minLength: 0)
                            Button {
                                folders.removeAll { $0 == folder }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundColor(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(tr("action_remove_arg", folder))
                        }
                        .stashyGroupedBlockRow(index: index, count: count)
                    }
                }
                Button {
                    showFolderPicker = true
                } label: {
                    Label(tr("action_choose_folders"), systemImage: "folder.badge.plus")
                        .foregroundColor(appearance.tintColor)
                }
                .buttonStyle(.borderless)
                .stashyGroupedBlockRow(index: count - 1, count: count)
                stashyScrollingSectionFooter(tr("hint_task_folders"))
            }
        }
    }

    private func scopeLabel(_ text: String, icon: String) -> some View {
        Label {
            Text(text)
                .foregroundColor(.primary)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: icon)
                .foregroundColor(appearance.tintColor)
                .frame(width: 24, alignment: .center)
        }
        .padding(.vertical, 2)
    }

    /// The ticked Auto Tag targets, one per line, for the confirmation (a list, not a sentence
    /// built from keys, so every language reads it the same way).
    private var autoTagTargetList: String {
        kind.options
            .filter { selection[$0.key] == true }
            .map { "• " + tr($0.titleKey) }
            .joined(separator: "\n")
    }

    private func optionRow(_ option: ServerTaskOption) -> some View {
        Toggle(isOn: Binding(
            get: { selection[option.key] == true },
            set: { setOption(option, isOn: $0) }
        )) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(tr(option.titleKey))
                        .foregroundColor(.primary)
                    Text(tr(option.hintKey))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } icon: {
                Image(systemName: option.icon)
                    .foregroundColor(appearance.tintColor)
                    .frame(width: 24, alignment: .center)
            }
        }
        .toggleStyle(.switch)
        .tint(appearance.tintColor)
        .padding(.vertical, 2)
    }

    private func load() async {
        isLoaded = false
        let saved = ServerTaskOptionsStore.saved(kind)
        if let saved {
            selection = saved
            hasSavedSelection = true
            isLoaded = true
        } else {
            hasSavedSelection = false
        }
        let defaults = await ServerTaskOptionsStore.fetchServerDefaults()?[kind]
        serverDefaults = defaults
        if saved == nil {
            selection = defaults ?? kind.fallbackSelection
        }
        isLoaded = true
    }

    private func setOption(_ option: ServerTaskOption, isOn: Bool) {
        selection = kind.toggled(selection, key: option.key, isOn: isOn)
        guard scene == nil else { return }
        ServerTaskOptionsStore.save(selection, for: kind)
        hasSavedSelection = true
    }

    private func resetToServerDefaults() {
        ServerTaskOptionsStore.clear(kind)
        hasSavedSelection = false
        selection = serverDefaults ?? kind.fallbackSelection
        // Not asked yet or the server was away: ask again, the list follows.
        if serverDefaults == nil {
            Task { await load() }
        }
    }

    private func start() {
        guard canStart, !isStarting else { return }
        isStarting = true
        let scope = scope
        let input = kind.input(for: kind.selection(selection, in: scope))
        Task {
            let result = await viewModel.startServerTask(kind, input: input, scope: scope)
            isStarting = false
            if result.ok {
                ToastManager.shared.show(tr("hint_added_to_servers_job_queue"))
                // Back to the overview, where the job now shows in the list.
                dismiss()
            } else {
                errorMessage = result.error ?? tr("hint_server_did_not_start_task")
            }
        }
    }
}

// MARK: - Folder picker

/// Folders of the server's library for Scan and Generate: starts at the library folders, a tap on
/// a row opens it, the circle selects it. A selected folder includes everything below it.
struct ServerFolderPickerSheet: View {
    @State var selection: [String]
    let onDone: ([String]) -> Void

    private enum LoadState {
        case loading
        case failed(String)
        case loaded([String])
    }

    @ObservedObject private var appearance = AppearanceManager.shared
    @Environment(\.dismiss) private var dismiss
    /// The opened folders, outermost first; empty = the library folders.
    @State private var trail: [String] = []
    @State private var state: LoadState = .loading
    @State private var attempt = 0

    private struct LoadKey: Equatable {
        let folder: String?
        let attempt: Int
    }

    var body: some View {
        NavigationStack {
            List {
                if let current = trail.last {
                    Section {
                        Button {
                            trail.removeLast()
                        } label: {
                            Label {
                                Text(current)
                                    .foregroundColor(.primary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            } icon: {
                                Image(systemName: "arrow.up")
                                    .foregroundColor(appearance.tintColor)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(tr("back"))
                        .accessibilityValue(current)
                        .stashyGroupedSettingsRow()
                    }
                }
                Section {
                    switch state {
                    case .loading:
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .stashyGroupedSettingsRow()
                    case .failed(let message):
                        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                            Text(tr("error_load_folders"))
                            Text(message)
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Button(tr("action_try_again")) { attempt += 1 }
                                .buttonStyle(.borderless)
                                .foregroundColor(appearance.tintColor)
                        }
                        .stashyGroupedSettingsRow()
                    case .loaded(let folders) where folders.isEmpty:
                        Text(trail.isEmpty ? tr("empty_library_folders") : tr("empty_sub_folders"))
                            .foregroundColor(.secondary)
                            .stashyGroupedSettingsRow()
                    case .loaded(let folders):
                        ForEach(Array(folders.enumerated()), id: \.element) { index, folder in
                            row(folder)
                                .stashyGroupedBlockRow(index: index, count: folders.count)
                        }
                    }
                    stashyScrollingSectionFooter(
                        selection.isEmpty ? tr("hint_task_folders") : tr("hint_scope_folders_selected_arg", selection.joined(separator: "\n"))
                    )
                }
            }
            .stashySettingsList()
            .applyAppBackground()
            .stashyModalSheetChrome(tr("action_choose_folders"), onBack: { dismiss() }) {
                StashyChromeTrailingTextButton(title: tr("action_done")) {
                    onDone(selection)
                    dismiss()
                }
            }
        }
        .task(id: LoadKey(folder: trail.last, attempt: attempt)) { await load() }
    }

    private func row(_ folder: String) -> some View {
        let isCovered = ServerTaskScope.isCovered(folder, by: selection)
        let isSelected = isCovered || selection.contains(folder)
        // Library folders with their whole path: two of them may share a name.
        let title = trail.isEmpty ? folder : ServerPath(folder).name
        return HStack(spacing: DesignTokens.Spacing.sm) {
            Button {
                HapticManager.light()
                selection = ServerTaskScope.toggled(selection, folder: folder)
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundColor(isSelected ? appearance.tintColor : .secondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            // Runs along with the folder above it.
            .disabled(isCovered)
            .opacity(isCovered ? 0.5 : 1)
            .accessibilityLabel(title)
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            Button {
                trail.append(folder)
            } label: {
                HStack {
                    Text(title)
                        .foregroundColor(.primary)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: DesignTokens.Spacing.xs)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundColor(.secondary)
                }
                .frame(minHeight: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(tr("action_open_arg", title))
        }
    }

    private func load() async {
        state = .loading
        do {
            let folders: [String]
            if let current = trail.last {
                folders = try await ServerFolders.subFolders(of: current)
            } else {
                folders = try await ServerFolders.libraryFolders()
            }
            guard !Task.isCancelled else { return }
            state = .loaded(folders)
        } catch {
            guard !Task.isCancelled else { return }
            state = .failed(ServerFolders.message(for: error))
        }
    }
}

// MARK: - Identify

/// Identify: the sources, field strategies and options it runs with, prefilled from the
/// server's saved setup (or stashy's fallback), editable, remembered per server on this device
/// and sent with the job only — the server's saved setup is never changed.
struct ServerIdentifyTaskView: View {
    @ObservedObject var viewModel: StashDBViewModel

    @ObservedObject private var appearance = AppearanceManager.shared
    @ObservedObject private var configManager = ServerConfigManager.shared
    @Environment(\.dismiss) private var dismiss

    private enum LoadState {
        case loading
        case failed
        case noSources
        case loaded(IdentifyServerSetup)
    }

    @State private var state: LoadState = .loading
    @State private var selection: IdentifySelection?
    @State private var hasSavedSelection = false
    @State private var isStarting = false
    @State private var errorMessage: String?

    private var setup: IdentifyServerSetup? {
        if case .loaded(let setup) = state { return setup }
        return nil
    }

    private var canStart: Bool { setup != nil && selection?.hasSourceOn == true }

    var body: some View {
        List {
            switch state {
            case .loading:
                Section {
                    HStack(spacing: 12) {
                        InlineSpinner()
                        Text(tr("loading")).foregroundColor(.secondary)
                    }
                    .stashyGroupedSettingsRow()
                }
            case .failed:
                Section {
                    Label(tr("hint_server_did_not_start_task"), systemImage: "exclamationmark.triangle")
                        .foregroundColor(.secondary)
                        .stashyGroupedSettingsRow()
                }
            case .noSources:
                Section {
                    Label(tr("empty_identify_sources"), systemImage: "info.circle")
                        .foregroundColor(.secondary)
                        .stashyGroupedSettingsRow()
                }
            case .loaded(let setup):
                if let selection {
                    sourceSection(setup, selection)
                    fieldSection(selection)
                    optionSection(setup, selection)
                    if StashServerCapabilities.supports031 {
                        genderSection(selection)
                    }
                    resetSection(setup)
                }
            }
        }
        .stashySettingsList()
        .applyAppBackground()
        .stashySettingsDetailChrome(tr("action_identify"))
        .safeAreaInset(edge: .bottom) {
            ServerTaskStartBar(
                canStart: canStart,
                isStarting: isStarting,
                note: setup != nil && !canStart ? tr("hint_turn_on_one_source") : nil
            ) { start() }
        }
        .alert(tr("action_identify"), isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button(tr("ok"), role: .cancel) { }
        } message: {
            Text(errorMessage ?? "")
        }
        .task(id: configManager.activeConfig?.id) { await load() }
    }

    // MARK: Sections

    @ViewBuilder
    private func sourceSection(_ setup: IdentifyServerSetup, _ selection: IdentifySelection) -> some View {
        Section {
            stashyScrollingSectionHeader(tr("identify_sources"))
            ForEach(Array(selection.sources.enumerated()), id: \.element.id) { index, choice in
                if let source = setup.source(choice.id) {
                    Toggle(isOn: Binding(
                        get: { choice.on },
                        set: { isOn in update { $0.sources[index].on = isOn } }
                    )) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(source.name).foregroundColor(.primary)
                                Text(source.isStashBox ? tr("identify_source_stash_box") : tr("identify_source_scraper"))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                if source.ownOptions != nil {
                                    Text(tr("hint_source_has_own_options"))
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                            }
                        } icon: {
                            Image(systemName: source.isStashBox ? "server.rack" : "doc.text.magnifyingglass")
                                .foregroundColor(appearance.tintColor)
                                .frame(width: 24, alignment: .center)
                        }
                    }
                    .toggleStyle(.switch)
                    .tint(appearance.tintColor)
                    .padding(.vertical, 2)
                    .stashyGroupedBlockRow(index: index, count: selection.sources.count)
                }
            }
            stashyScrollingSectionFooter(tr("hint_identify_sources_order"))
        }
    }

    @ViewBuilder
    private func fieldSection(_ selection: IdentifySelection) -> some View {
        let fields = IdentifyField.all
        Section {
            stashyScrollingSectionHeader(tr("identify_fields"))
            ForEach(Array(fields.enumerated()), id: \.element.id) { index, field in
                let value = selection.field(field.key)
                VStack(alignment: .leading, spacing: 8) {
                    Picker(selection: Binding(
                        get: { value.strategy },
                        set: { strategy in
                            update { current in
                                let createMissing = current.field(field.key).createMissing
                                current.fields[field.key] = .init(strategy: strategy, createMissing: createMissing)
                            }
                        }
                    )) {
                        ForEach(IdentifyStrategy.allCases) { strategy in
                            Text(strategy.title).tag(strategy)
                        }
                    } label: {
                        Text(tr(field.titleKey)).foregroundColor(.primary)
                    }
                    .pickerStyle(.menu)
                    .tint(appearance.tintColor)
                    if field.canCreateMissing && value.strategy != .ignore {
                        Toggle(tr("create_missing"), isOn: Binding(
                            get: { value.createMissing },
                            set: { isOn in
                                update { current in
                                    let strategy = current.field(field.key).strategy
                                    current.fields[field.key] = .init(strategy: strategy, createMissing: isOn)
                                }
                            }
                        ))
                        .toggleStyle(.switch)
                        .tint(appearance.tintColor)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    }
                }
                .padding(.vertical, 2)
                .stashyGroupedBlockRow(index: index, count: fields.count)
            }
            stashyScrollingSectionFooter(tr("hint_identify_fields_default"))
        }
    }

    @ViewBuilder
    private func optionSection(_ setup: IdentifyServerSetup, _ selection: IdentifySelection) -> some View {
        let rows: [(key: String, path: WritableKeyPath<IdentifySelection, Bool>)] = {
            var rows: [(key: String, path: WritableKeyPath<IdentifySelection, Bool>)] = [
                ("set_cover_image", \.setCoverImage),
                ("set_organized_flag", \.setOrganized),
                ("skip_multiple_matches", \.skipMultipleMatches),
                ("skip_single_name_performers", \.skipSingleNamePerformers),
            ]
            if !StashServerCapabilities.supports031 {
                rows.append(("include_male_performers", \.includeMalePerformers))
            }
            return rows
        }()
        Section {
            stashyScrollingSectionHeader(tr("options"))
            ForEach(Array(rows.enumerated()), id: \.element.key) { index, row in
                Toggle(tr(row.key), isOn: Binding(
                    get: { selection[keyPath: row.path] },
                    set: { isOn in update { $0[keyPath: row.path] = isOn } }
                ))
                .toggleStyle(.switch)
                .tint(appearance.tintColor)
                .stashyGroupedBlockRow(index: index, count: rows.count)
            }
            if setup.skipMultipleMatchTag != nil || setup.skipSingleNamePerformerTag != nil {
                stashyScrollingSectionFooter(tr("hint_identify_skip_tags_from_server"))
            }
        }
    }

    @ViewBuilder
    private func genderSection(_ selection: IdentifySelection) -> some View {
        let genders = IdentifySelection.genderOrder
        let ticked = selection.performerGenders ?? IdentifySelection.allGenders
        Section {
            stashyScrollingSectionHeader(tr("performer_genders"))
            ForEach(Array(genders.enumerated()), id: \.element.id) { index, gender in
                let isOn = ticked.contains(gender.rawValue)
                Toggle(gender.label, isOn: Binding(
                    get: { isOn },
                    set: { on in update { $0.performerGenders = Self.genders(ticked, gender.rawValue, on: on) } }
                ))
                .toggleStyle(.switch)
                .tint(appearance.tintColor)
                // Stash reads an empty list as "everyone": the last one stays on.
                .disabled(isOn && ticked.count == 1)
                .stashyGroupedBlockRow(index: index, count: genders.count)
            }
            stashyScrollingSectionFooter(tr("hint_identify_genders"))
        }
    }

    @ViewBuilder
    private func resetSection(_ setup: IdentifyServerSetup) -> some View {
        Section {
            Button {
                IdentifySelectionStore.clear()
                hasSavedSelection = false
                selection = setup.defaults
            } label: {
                Label(tr("action_reset_to_server_defaults"), systemImage: "arrow.uturn.backward")
                    .foregroundColor(hasSavedSelection ? appearance.tintColor : .secondary)
            }
            .buttonStyle(.borderless)
            .disabled(!hasSavedSelection)
            .stashyGroupedSettingsRow()
            stashyScrollingSectionFooter(setup.usesServerSetup
                ? tr("hint_identify_prefilled_from_server")
                : tr("hint_identify_prefilled_fallback"))
        }
    }

    // MARK: Actions

    /// All genders ticked = nil: Stash then also adds performers without a gender.
    private static func genders(_ ticked: [String], _ gender: String, on: Bool) -> [String]? {
        var next = ticked.filter { $0 != gender }
        if on { next.append(gender) }
        let ordered = IdentifySelection.allGenders.filter(next.contains)
        return ordered.count == IdentifySelection.allGenders.count ? nil : ordered
    }

    private func update(_ change: (inout IdentifySelection) -> Void) {
        guard var next = selection else { return }
        change(&next)
        selection = next
        IdentifySelectionStore.save(next)
        hasSavedSelection = true
    }

    private func load() async {
        state = .loading
        switch await IdentifySelectionStore.fetchSetup() {
        case .failure:
            state = .failed
        case .success(nil):
            state = .noSources
        case .success(let setup?):
            if let saved = IdentifySelectionStore.saved() {
                selection = setup.aligned(saved)
                hasSavedSelection = true
            } else {
                selection = setup.defaults
                hasSavedSelection = false
            }
            state = .loaded(setup)
        }
    }

    private func start() {
        guard let setup, let selection, canStart, !isStarting else { return }
        isStarting = true
        let input = setup.input(for: selection)
        let names = setup.names(for: selection).joined(separator: ", ")
        Task {
            let result = await viewModel.runServerTask("metadataIdentify", field: "metadataIdentify", input: input)
            isStarting = false
            if result.ok {
                ToastManager.shared.show(tr("action_identify_started_using_arg", names))
                dismiss()
            } else {
                errorMessage = result.error ?? tr("error_start_identify_please_check_your")
            }
        }
    }
}

// MARK: - Maintenance

struct ServerMaintenanceView: View {
    @ObservedObject var viewModel: StashDBViewModel

    @ObservedObject private var appearance = AppearanceManager.shared
    @State private var runningTask: String?
    @State private var alertTitle = ""
    @State private var alertMessage = ""
    @State private var showAlert = false
    @State private var showCleanConfirmation = false
    @State private var showCleanGeneratedConfirmation = false
    @State private var showOptimizeConfirmation = false
    @State private var showBackupConfirmation = false

    var body: some View {
        List {
            Section {
                stashyScrollingSectionHeader(tr("library"))
                row(tr("clean"), icon: "trash.slash", taskId: "clean", index: 0, count: 2) {
                    showCleanConfirmation = true
                }
                row(tr("clean_generated_files"), icon: "folder.badge.minus", taskId: "clean_generated", index: 1, count: 2) {
                    showCleanGeneratedConfirmation = true
                }
            }
            Section {
                stashyScrollingSectionHeader(tr("database"))
                row(tr("optimize_database"), icon: "cylinder.split.1x2", taskId: "optimise", index: 0, count: 2) {
                    showOptimizeConfirmation = true
                }
                row(tr("backup_database"), icon: "externaldrive.badge.timemachine", taskId: "backup", index: 1, count: 2) {
                    showBackupConfirmation = true
                }
            }
        }
        .stashySettingsList()
        .applyAppBackground()
        .stashySettingsDetailChrome(tr("maintenance"))
        .alert(alertTitle, isPresented: $showAlert) {
            Button(tr("ok"), role: .cancel) { }
        } message: {
            Text(alertMessage)
        }
        .alert(tr("confirm_clean_library"), isPresented: $showCleanConfirmation) {
            Button(tr("dry_run")) {
                run(tr("clean_dry_run"), taskId: "clean", success: tr("hint_dry_run_queued")) {
                    await viewModel.triggerClean(dryRun: true)
                }
            }
            Button(tr("clean"), role: .destructive) {
                run(tr("clean"), taskId: "clean") { await viewModel.triggerClean(dryRun: false) }
            }
            Button(tr("action_cancel"), role: .cancel) { }
        } message: {
            Text(tr("hint_removes_scenes_images_and_galleries"))
        }
        .alert(tr("confirm_clean_generated_files"), isPresented: $showCleanGeneratedConfirmation) {
            Button(tr("clean"), role: .destructive) {
                run(tr("clean_generated_files"), taskId: "clean_generated") { await viewModel.triggerCleanGenerated() }
            }
            Button(tr("action_cancel"), role: .cancel) { }
        } message: {
            Text(tr("hint_deletes_covers_previews_sprites_transcodes"))
        }
        .alert(tr("confirm_optimize_database"), isPresented: $showOptimizeConfirmation) {
            Button(tr("action_optimize")) {
                run(tr("optimize_database"), taskId: "optimise") { await viewModel.triggerOptimiseDatabase() }
            }
            Button(tr("action_cancel"), role: .cancel) { }
        } message: {
            Text(tr("hint_optimize_database_locks"))
        }
        .alert(tr("confirm_backup_database"), isPresented: $showBackupConfirmation) {
            Button(tr("action_back_up")) {
                run(tr("backup_database"), taskId: "backup", success: tr("hint_backup_is_in_servers_backup")) {
                    await viewModel.triggerBackupDatabase()
                }
            }
            Button(tr("action_cancel"), role: .cancel) { }
        } message: {
            Text(tr("hint_backup_creates_file"))
        }
    }

    private func row(_ label: String, icon: String, taskId: String, index: Int, count: Int, action: @escaping () -> Void) -> some View {
        HStack {
            Label {
                Text(label).foregroundColor(.primary)
            } icon: {
                Image(systemName: icon)
                    .foregroundColor(appearance.tintColor)
                    .frame(width: 24, alignment: .center)
            }
            Spacer()
            if runningTask == taskId {
                ProgressView()
                    .padding(.trailing, 4)
            } else {
                Button(action: action) {
                    Image(systemName: "play.circle.fill")
                        .foregroundColor(appearance.tintColor)
                        .font(.title2)
                }
                .buttonStyle(.borderless)
                .disabled(runningTask != nil)
                .accessibilityLabel(tr("action_run_arg", label))
            }
        }
        .stashyGroupedBlockRow(index: index, count: count)
    }

    /// Starts a task through `work` and reports what the server answered: the task's name as
    /// the alert title, ONE text as its message (`success`, by default the job queue line).
    private func run(
        _ title: String,
        taskId: String,
        success: String? = nil,
        work: @escaping () async -> StashDBViewModel.ServerTaskResult
    ) {
        runningTask = taskId
        Task {
            let result = await work()
            runningTask = nil
            if result.ok {
                alertMessage = success ?? tr("hint_added_to_servers_job_queue")
            } else {
                alertMessage = result.error ?? tr("hint_server_did_not_start_task")
            }
            alertTitle = title
            showAlert = true
        }
    }
}

#endif
