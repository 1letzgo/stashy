//
//  ServerTaskPages.swift
//  stashy
//
//  Settings › Server: the task entries of the overview (`ToolsServerView`) and one page per
//  task. Scan, Generate and Auto Tag show their options grouped, each with a line of
//  explanation, and start ONE job with everything ticked; Identify shows the server's saved
//  setup and runs it; Maintenance holds Clean, Clean generated files, Optimize and Backup.
//  Android: `ui/settings/ServerTaskPages.kt`.
//

#if !os(tvOS)

import SwiftUI

// MARK: - Overview entries

enum ServerTaskEntry: String, CaseIterable, Identifiable {
    case scan, generate, autoTag, identify, maintenance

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
        case .identify: return tr("hint_task_identify")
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

    @ObservedObject private var appearance = AppearanceManager.shared
    @ObservedObject private var configManager = ServerConfigManager.shared
    @Environment(\.dismiss) private var dismiss

    @State private var selection: [String: Bool] = [:]
    /// What the server starts the task with; nil until asked (or when it could not be asked).
    @State private var serverDefaults: [String: Bool]?
    @State private var hasSavedSelection = false
    @State private var isLoaded = false
    @State private var isStarting = false
    @State private var showAutoTagConfirmation = false
    @State private var errorMessage: String?

    private var canStart: Bool { isLoaded && kind.canStart(selection) }

    var body: some View {
        List {
            ForEach(kind.groups) { group in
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
                note: isLoaded && !canStart ? tr("hint_turn_on_one_option_to_start") : nil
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
        .task(id: configManager.activeConfig?.id) { await load() }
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
        let input = kind.input(for: selection)
        Task {
            let result = await viewModel.runServerTask(kind.mutation, field: kind.mutation, input: input)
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

// MARK: - Identify

struct ServerIdentifyTaskView: View {
    @ObservedObject var viewModel: StashDBViewModel

    @ObservedObject private var appearance = AppearanceManager.shared
    @ObservedObject private var configManager = ServerConfigManager.shared
    @Environment(\.dismiss) private var dismiss

    private enum LoadState {
        case loading
        case failed
        case noStashBox
        case loaded(StashDBViewModel.IdentifyPlan)
    }

    @State private var state: LoadState = .loading
    @State private var isStarting = false
    @State private var errorMessage: String?

    private var plan: StashDBViewModel.IdentifyPlan? {
        if case .loaded(let plan) = state { return plan }
        return nil
    }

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
            case .noStashBox:
                Section {
                    Label(tr("empty_stash_box_endpoints_configured_on"), systemImage: "info.circle")
                        .foregroundColor(.secondary)
                        .stashyGroupedSettingsRow()
                }
            case .loaded(let plan):
                planSections(plan)
            }
        }
        .stashySettingsList()
        .applyAppBackground()
        .stashySettingsDetailChrome(tr("action_identify"))
        .safeAreaInset(edge: .bottom) {
            ServerTaskStartBar(canStart: plan != nil, isStarting: isStarting, note: nil) { start() }
        }
        .alert(tr("action_identify"), isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button(tr("ok"), role: .cancel) { }
        } message: {
            Text(errorMessage ?? "")
        }
        .task(id: configManager.activeConfig?.id) { await load() }
    }

    @ViewBuilder
    private func planSections(_ plan: StashDBViewModel.IdentifyPlan) -> some View {
        Section {
            stashyScrollingSectionHeader(tr("identify_sources"))
            ForEach(Array(plan.sources.enumerated()), id: \.offset) { index, source in
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(source.name).foregroundColor(.primary)
                        if source.hasOwnOptions {
                            Text(tr("hint_source_has_own_options"))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                } icon: {
                    Image(systemName: "server.rack")
                        .foregroundColor(appearance.tintColor)
                        .frame(width: 24, alignment: .center)
                }
                .stashyGroupedBlockRow(index: index, count: plan.sources.count)
            }
        }

        let fields = plan.options.fieldOptions ?? []
        if !fields.isEmpty {
            Section {
                stashyScrollingSectionHeader(tr("identify_fields"))
                ForEach(Array(fields.enumerated()), id: \.offset) { index, field in
                    HStack(alignment: .firstTextBaseline) {
                        Text(Self.fieldTitle(field.field)).foregroundColor(.primary)
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(Self.strategyTitle(field.strategy)).foregroundColor(.secondary)
                            if field.createMissing == true {
                                Text(tr("hint_creates_missing_entries"))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                    .stashyGroupedBlockRow(index: index, count: fields.count)
                }
            }
        }

        let flags = optionRows(plan.options)
        Section {
            stashyScrollingSectionHeader(tr("options"))
            ForEach(Array(flags.enumerated()), id: \.offset) { index, row in
                HStack(alignment: .firstTextBaseline) {
                    Text(row.title).foregroundColor(.primary)
                    Spacer()
                    Text(row.value)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.trailing)
                }
                .stashyGroupedBlockRow(index: index, count: flags.count)
            }
            stashyScrollingSectionFooter(plan.usesServerDefaults
                ? tr("hint_identify_uses_server_setup")
                : tr("hint_identify_uses_fallback_setup"))
        }
    }

    private func optionRows(_ options: StashIdentifyOptions) -> [(title: String, value: String)] {
        func onOff(_ value: Bool?) -> String { value == true ? tr("on") : tr("off") }
        var rows: [(title: String, value: String)] = [
            (tr("set_cover_image"), onOff(options.setCoverImage)),
            (tr("set_organized_flag"), onOff(options.setOrganized)),
            (tr("skip_multiple_matches"), onOff(options.skipMultipleMatches)),
            (tr("skip_single_name_performers"), onOff(options.skipSingleNamePerformers)),
        ]
        if let genders = options.performerGenders, !genders.isEmpty {
            let names = genders.map { StashGenderOption(rawValue: $0)?.label ?? $0 }
            rows.append((title: tr("performer_genders"), value: names.joined(separator: ", ")))
        } else {
            rows.append((title: tr("include_male_performers"), value: onOff(options.includeMalePerformers)))
        }
        return rows
    }

    /// Stash field names with a key of their own; others are shown as the server names them.
    private static func fieldTitle(_ field: String) -> String {
        switch field {
        case "title": return tr("title")
        case "date": return tr("date")
        case "details": return tr("details")
        case "code": return tr("code")
        case "director": return tr("director")
        case "studio": return tr("studio")
        case "performers": return tr("performers")
        case "tags": return tr("tags")
        case "url", "urls": return tr("scene_urls")
        default: return field.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    private static func strategyTitle(_ strategy: String) -> String {
        switch strategy.uppercased() {
        case "IGNORE": return tr("strategy_ignore")
        case "MERGE": return tr("action_merge")
        case "OVERWRITE": return tr("strategy_overwrite")
        default: return strategy
        }
    }

    private func load() async {
        state = .loading
        switch await viewModel.fetchIdentifyPlan() {
        case .success(let plan?): state = .loaded(plan)
        case .success(nil): state = .noStashBox
        case .failure: state = .failed
        }
    }

    private func start() {
        guard plan != nil, !isStarting else { return }
        isStarting = true
        viewModel.triggerIdentify { success, message, _ in
            isStarting = false
            if success {
                ToastManager.shared.show(message)
                dismiss()
            } else {
                errorMessage = message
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
