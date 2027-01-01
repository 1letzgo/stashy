//
//  DownloadsView.swift
//  stashy
//
//  Created by Daniel Goletz on 13.01.26.
//

#if !os(tvOS)
import SwiftUI

struct DownloadsView: View {
    @ObservedObject var appearanceManager = AppearanceManager.shared
    @StateObject private var downloadManager = DownloadManager.shared
    @ObservedObject private var jobStore = DownloadSyncJobStore.shared
    /// Own view model: the sync jobs need the server's saved filters.
    @StateObject private var viewModel = StashDBViewModel()

    @State private var gridWidth: CGFloat = 0
    @State private var searchText = ""
    @State private var showingJobSheet = false
    @State private var showingRunAllConfirmation = false
    @State private var jobToDelete: DownloadSyncJob?
    @State private var sceneToDelete: DownloadedScene?
    @State private var galleryToDelete: DownloadedGallery?

    private var columns: [GridItem] {
        DesignTokens.Grid.adaptiveColumns(
            width: gridWidth,
            ideal: 360,
            minimum: 1,
            maximum: 6
        )
    }
    
    var body: some View {
        ZStack {
            Color.appBackground.ignoresSafeArea()

            VStack(spacing: 0) {
            searchChrome
            if !jobStore.jobs.isEmpty, ServerAccess.current.canDownload {
                syncJobRow
            }

            if downloadManager.downloads.isEmpty && downloadManager.galleryDownloads.isEmpty && downloadManager.activeDownloads.isEmpty {
                VStack(spacing: 20) {
                    Spacer()
                    Image(systemName: "square.and.arrow.down")
                        .font(.system(size: 64))
                        .foregroundColor(appearanceManager.tintColor)
                    
                    Text(tr("empty_downloads_yet"))
                        .font(.title3)
                        .fontWeight(.bold)
                    
                    Text(tr("hint_downloaded_scenes_will_appear_here"))
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, DesignTokens.Tools.contentPadding)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        // Running transfers first, then what waits for a slot — both full width.
                        let active = downloadManager.activeDownloads.values
                            .filter { !downloadManager.queuedSceneIds.contains($0.id) }
                            .sorted { $0.title < $1.title }
                        let queued = downloadManager.activeDownloads.values
                            .filter { downloadManager.queuedSceneIds.contains($0.id) }
                            .sorted { $0.title < $1.title }

                        if !active.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                downloadsSectionHeading(tr("active_downloads"))
                                VStack(spacing: 12) {
                                    ForEach(active, id: \.id) { download in
                                        if download.failed {
                                            failedDownloadRow(download)
                                        } else {
                                            activeDownloadRow(download)
                                        }
                                    }
                                }
                                .padding(.horizontal, DesignTokens.Tools.contentPadding)
                            }
                        }

                        if !queued.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                downloadsSectionHeading(tr("queued"))
                                VStack(spacing: 12) {
                                    ForEach(queued, id: \.id) { download in
                                        queuedDownloadRow(download)
                                    }
                                }
                                .padding(.horizontal, DesignTokens.Tools.contentPadding)
                            }
                        }

                        // Completed Downloads Section
                        if !filteredSceneDownloads.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                downloadsSectionHeading(tr("scenes"))
                                
                                LazyVGrid(columns: columns, spacing: 12) {
                                    ForEach(filteredSceneDownloads) { downloaded in
                                        NavigationLink(destination: DownloadDetailView(downloaded: downloaded)) {
                                            DownloadedSceneCard(downloaded: downloaded)
                                        }
                                        .buttonStyle(.plain)
                                        .stashySwipeActions([
                                            StashySwipeAction(title: tr("action_delete"), systemImage: "trash", tint: AppearanceManager.shared.tintColor, isDestructive: true) {
                                                sceneToDelete = downloaded
                                            }
                                        ])
                                    }
                                }
                                .measuresGridWidth($gridWidth)
                                .padding(.horizontal, DesignTokens.Tools.contentPadding)
                            }
                        }

                        let galleryEntries = filteredGalleryDownloads.filter { $0.resolvedKind != .tag }
                        let tagEntries = filteredGalleryDownloads.filter { $0.resolvedKind == .tag }

                        if !galleryEntries.isEmpty {
                            downloadSection(tr("galleries_and_images"), entries: galleryEntries)
                        }
                        if !tagEntries.isEmpty {
                            downloadSection(tr("tags"), entries: tagEntries)
                        }
                        if !trimmedSearch.isEmpty, filteredSceneDownloads.isEmpty, filteredGalleryDownloads.isEmpty {
                            ContentUnavailableView.search(text: trimmedSearch)
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .padding(.top, DesignTokens.Tools.menuTopPadding)
                    .padding(.bottom, DesignTokens.Tools.menuBottomPadding)
                }
            }
            }
        }
        .onAppear {
            jobStore.load()
            if viewModel.savedFilters.isEmpty { viewModel.fetchSavedFilters() }
            DownloadManager.shared.backfillMissingImageTitles()
        }
        .sheet(isPresented: $showingJobSheet) {
            DownloadSyncJobSheet(savedFilters: viewModel.savedFilters) { job in
                jobStore.add(job)
            }
        }
        .alert(tr("confirm_run_all_jobs"), isPresented: $showingRunAllConfirmation) {
            Button(tr("action_run_all")) {
                DownloadSyncJobRunner.runAll(jobStore.jobs, filters: viewModel.savedFilters, viewModel: viewModel)
            }
            Button(tr("action_cancel"), role: .cancel) {}
        } message: {
            Text(tr("hint_each_job_downloads_its_configured"))
        }
        .alert(tr("confirm_delete_job"), isPresented: Binding(get: { jobToDelete != nil }, set: { if !$0 { jobToDelete = nil } })) {
            Button(tr("action_delete"), role: .destructive) {
                if let job = jobToDelete { jobStore.remove(job) }
                jobToDelete = nil
            }
            Button(tr("action_cancel"), role: .cancel) { jobToDelete = nil }
        } message: {
            Text(jobToDelete.map { tr("arg_stays_on_server_only_job_goes", $0.filterName) } ?? "")
        }
        .alert(
            tr("confirm_delete_this_download"),
            isPresented: Binding(get: { sceneToDelete != nil }, set: { if !$0 { sceneToDelete = nil } }),
            presenting: sceneToDelete
        ) { scene in
            Button(tr("action_delete"), role: .destructive) { downloadManager.deleteDownload(id: scene.id) }
            Button(tr("action_cancel"), role: .cancel) {}
        } message: { _ in
            Text(tr("hint_video_file_is_removed_from"))
        }
        .alert(
            tr("confirm_delete_this_download"),
            isPresented: Binding(get: { galleryToDelete != nil }, set: { if !$0 { galleryToDelete = nil } }),
            presenting: galleryToDelete
        ) { entry in
            Button(tr("action_delete"), role: .destructive) { downloadManager.deleteGalleryDownload(id: entry.id) }
            Button(tr("action_cancel"), role: .cancel) {}
        } message: { _ in
            Text(tr("hint_downloaded_images_are_removed_from"))
        }
    }

    /// A transfer in flight: title, progress bar, percentage.
    @ViewBuilder
    private func activeDownloadRow(_ download: ActiveDownload) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: DesignTokens.Spacing.sm) {
                Text(download.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
                cancelButton(for: download)
            }
            // Images count files, scene files count bytes — both report a fraction.
            ProgressView(value: min(max(download.progress, 0), 1))
                .tint(appearanceManager.tintColor)
            Text(progressCaption(for: download))
                .font(.caption2)
                .foregroundColor(.secondary)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondaryAppBackground)
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.card))
    }

    /// "42% · 12,3 MB of 280 MB · 4,1 MB/s", or "7 of 50 images" for an image download.
    private func progressCaption(for download: ActiveDownload) -> String {
        var parts: [String] = ["\(Int(min(max(download.progress, 0), 1) * 100))%"]
        if download.totalUnits > 0 {
            parts.append(tr("arg_of_arg_images", download.completedUnits, download.totalUnits))
        } else if download.totalSize > 0 {
            parts.append(tr("arg_of_arg", ByteCountFormatter.string(fromByteCount: download.downloadedSize, countStyle: .file), ByteCountFormatter.string(fromByteCount: download.totalSize, countStyle: .file)))
        } else if download.downloadedSize > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: download.downloadedSize, countStyle: .file))
        }
        if download.speed > 0 {
            parts.append("\(ByteCountFormatter.string(fromByteCount: Int64(download.speed), countStyle: .file))/s")
        }
        return parts.joined(separator: " · ")
    }

    private func cancelButton(for download: ActiveDownload) -> some View {
        Button {
            HapticManager.light()
            downloadManager.cancelActiveDownload(id: download.id)
        } label: {
            Image(systemName: "xmark.circle.fill")
                .font(.title3)
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tr("action_cancel_download"))
    }

    /// Gave up after the automatic retries. Stays until the user retries or removes it.
    private func failedDownloadRow(_ download: ActiveDownload) -> some View {
        HStack(spacing: DesignTokens.Spacing.sm) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(download.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Text(tr("error_download"))
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            Spacer(minLength: 0)
            Button(tr("action_retry")) {
                HapticManager.light()
                downloadManager.retryScene(id: download.id)
            }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.plain)
            .foregroundColor(appearanceManager.tintColor)
            cancelButton(for: download)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondaryAppBackground)
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.card))
    }

    /// Waiting for one of the two transfer slots.
    @ViewBuilder
    private func queuedDownloadRow(_ download: ActiveDownload) -> some View {
        HStack(spacing: DesignTokens.Spacing.sm) {
            Image(systemName: "clock")
                .foregroundStyle(.secondary)
            Text(download.title)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
            Spacer(minLength: 0)
            Text(tr("queued"))
                .font(.caption2)
                .foregroundColor(.secondary)
            cancelButton(for: download)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondaryAppBackground)
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.card))
    }

    // MARK: - Search chrome

    private var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredSceneDownloads: [DownloadedScene] {
        guard !trimmedSearch.isEmpty else { return downloadManager.downloads }
        return downloadManager.downloads.filter {
            ($0.title ?? "").localizedCaseInsensitiveContains(trimmedSearch)
                || ($0.studioName ?? "").localizedCaseInsensitiveContains(trimmedSearch)
                || $0.performerNames.contains { $0.localizedCaseInsensitiveContains(trimmedSearch) }
        }
    }

    private var filteredGalleryDownloads: [DownloadedGallery] {
        guard !trimmedSearch.isEmpty else { return downloadManager.galleryDownloads }
        return downloadManager.galleryDownloads.filter {
            $0.displayTitle.localizedCaseInsensitiveContains(trimmedSearch)
        }
    }

    /// Search field plus the round "+" for a new sync job — the chrome Tools › Filters has.
    private var searchChrome: some View {
        HStack(spacing: DesignTokens.Spacing.sm) {
            ToolsSearchField(prompt: tr("search_downloads"), text: $searchText)
            if ServerAccess.current.canDownload {
                Button {
                    showingJobSheet = true
                } label: {
                    ToolsAddButtonLabel()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("new_sync_job"))
            }
        }
        .padding(.horizontal, DesignTokens.Tools.contentPadding)
        .padding(.top, DesignTokens.Tools.menuTopPadding)
        .padding(.bottom, DesignTokens.Spacing.xs + 2)
    }

    // MARK: - Sync jobs

    /// Heading, run-all button and one pill per job — the same shape the merge templates use.
    @ViewBuilder
    private var syncJobRow: some View {
        VStack(alignment: .leading, spacing: 12) {
        downloadsSectionHeading(tr("action_sync_jobs"))
        HStack(spacing: DesignTokens.Spacing.xs) {
            Button {
                showingRunAllConfirmation = true
            } label: {
                Image(systemName: "play.square.stack.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(jobStore.jobs.isEmpty ? .secondary : appearanceManager.tintColor)
                    .frame(width: 40, height: 44)
                    .background(Color.secondaryAppBackground)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(jobStore.jobs.isEmpty)
            .accessibilityLabel(tr("action_run_all_sync_jobs"))

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    ForEach(jobStore.jobs) { job in
                        Button {
                            HapticManager.light()
                            DownloadSyncJobRunner.run(job, filters: viewModel.savedFilters, viewModel: viewModel)
                        } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 4) {
                                    Image(systemName: job.kind.icon)
                                        .font(.caption2)
                                    Text(job.filterName)
                                        .font(.footnote.weight(.medium))
                                        .lineLimit(1)
                                }
                                Text(job.amountLabel)
                                    .font(.caption2)
                                    .lineLimit(1)
                                    .opacity(0.75)
                            }
                            .foregroundColor(.primary)
                            .padding(.horizontal, DesignTokens.Spacing.sm)
                            .frame(height: 44)
                            .background(Color.secondaryAppBackground)
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        // Long press deletes, as on the merge template pills.
                        .simultaneousGesture(
                            LongPressGesture(minimumDuration: 0.5).onEnded { _ in
                                HapticManager.light()
                                jobToDelete = job
                            }
                        )
                    }

                }
            }
        }
        .padding(.horizontal, DesignTokens.Tools.contentPadding)
        }
        .padding(.top, DesignTokens.Spacing.sm)
        .padding(.bottom, DesignTokens.Spacing.md)
    }
}

/// Picks a saved filter and the number of newest items one run should fetch.
private struct DownloadSyncJobSheet: View {
    let savedFilters: [String: StashDBViewModel.SavedFilter]
    let onSave: (DownloadSyncJob) -> Void

    @Environment(\.stashyDismiss) private var dismiss
    @ObservedObject private var appearance = AppearanceManager.shared
    @State private var selectedFilterId: String?
    @State private var amount: Int = 5
    @State private var downloadsEverything = false
    @State private var search = ""

    private var usableFilters: [StashDBViewModel.SavedFilter] {
        savedFilters.values
            .filter { $0.mode == .scenes || $0.mode == .images }
            .filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        NavigationView {
            List {
                Section {
                    ToolsSearchField(prompt: tr("search_filters"), text: $search)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                } header: {
                    sectionHeader(tr("search"))
                }

                Section {
                    ForEach(usableFilters) { filter in
                        // Plain row with a tap gesture: a `Button` inside a themed list row
                        // did not reliably register the tap.
                        HStack(spacing: DesignTokens.Spacing.sm) {
                                Image(systemName: filter.mode == .scenes ? "film" : "photo")
                                    .foregroundStyle(.secondary)
                                Text(filter.name)
                                    .font(.body.weight(.medium))
                                    .foregroundColor(.primary)
                                Spacer()
                            if selectedFilterId == filter.id {
                                Image(systemName: "checkmark")
                                    .foregroundColor(appearance.tintColor)
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { selectedFilterId = filter.id }
                        .listRowBackground(Color.secondaryAppBackground(for: appearance.currentTheme))
                        .listRowSeparatorTint(Color.primary.opacity(0.15))
                    }
                    if usableFilters.isEmpty {
                        Text(tr("hint_no_scene_or_image_filters"))
                            .foregroundStyle(.secondary)
                            .listRowBackground(Color.secondaryAppBackground(for: appearance.currentTheme))
                    }
                } header: {
                    sectionHeader(tr("filter"))
                }

                Section {
                    Toggle(isOn: $downloadsEverything) {
                        Text(tr("all_matching_items"))
                    }
                    .tint(appearance.tintColor)
                    .listRowBackground(Color.secondaryAppBackground(for: appearance.currentTheme))

                    if !downloadsEverything {
                        Stepper(tr("newest_arg", amount), value: $amount, in: 1...500, step: amount < 20 ? 1 : 10)
                            .listRowBackground(Color.secondaryAppBackground(for: appearance.currentTheme))
                    }
                } header: {
                    sectionHeader(tr("amount_per_run"))
                }
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(DesignTokens.Spacing.md)
            .contentMargins(.horizontal, DesignTokens.Tools.contentPadding, for: .scrollContent)
            .scrollContentBackground(.hidden)
            .background(Color.appBackground(for: appearance.currentTheme))
            // Room for the pinned save button below the form.
            .contentMargins(.bottom, 12, for: .scrollContent)
            .stashyModalSheetChrome(tr("new_sync_job"), onBack: { dismiss() })
            .safeAreaInset(edge: .bottom) {
                Button {
                    guard let id = selectedFilterId, let filter = savedFilters[id] else { return }
                    onSave(DownloadSyncJob(
                        filterId: id,
                        filterName: filter.name,
                        kind: filter.mode == .images ? .images : .scenes,
                        amount: downloadsEverything ? 0 : amount
                    ))
                    dismiss()
                } label: {
                    Text(tr("action_save_job"))
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color.secondaryAppBackground)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(selectedFilterId == nil)
                .padding(.horizontal, DesignTokens.Tools.contentPadding)
                // Just enough air above so the button does not touch the last row.
                .padding(.top, 6)
                .padding(.bottom, 12)
                .background(Color.appBackground(for: appearance.currentTheme))
            }
        }
    }

    /// Small caps header, as in Tools › Filters.
    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
    }
}

struct DownloadedSceneCard: View {
    let downloaded: DownloadedScene
    @ObservedObject var appearanceManager = AppearanceManager.shared
    @StateObject private var downloadManager = DownloadManager.shared
    
    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            // Thumbnail on the left
            ZStack(alignment: .bottomLeading) {
                let thumbURL = downloadManager.getLocalThumbnailURL(for: downloaded)
                if let data = try? Data(contentsOf: thumbURL), let uiImage = UIImage(data: data) {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 130, height: 100)
                        .clipped()
                } else {
                    Rectangle()
                        .fill(Color.gray.opacity(0.1))
                        .frame(width: 130, height: 100)
                        .overlay(Image(systemName: "film").foregroundColor(.secondary))
                }
                
                Image(systemName: "checkmark.circle.fill")
                    .font(.caption2)
                    .foregroundColor(.white)
                    .padding(4)
                    .background(Color.green)
                    .clipShape(Circle())
                    .padding(4)

                // Watched progress, as on the online scene cards.
                if let resume = downloaded.resumeTime, resume > 0,
                   let duration = downloaded.duration, duration > 0 {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(Color.white.opacity(0.25))
                            Rectangle()
                                .fill(appearanceManager.tintColor)
                                .frame(width: geo.size.width * min(1, resume / duration))
                        }
                    }
                    .frame(width: 130, height: 3)
                    .frame(width: 130, height: 100, alignment: .bottom)
                }

                // Duration Badge (Bottom Right)
                if let duration = downloaded.duration, duration > 0 {
                    Text(formatDuration(duration))
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .stashyGlass(shape: Capsule())
                        .padding(4)
                        .frame(maxWidth: 130, maxHeight: 100, alignment: .bottomTrailing)
                }
            }
            
            // Content on the right
            VStack(alignment: .leading, spacing: 4) {
                Text(downloaded.title ?? tr("unknown_title"))
                    .font(.subheadline)
                    .fontWeight(.bold)
                    .lineLimit(2)
                    .foregroundColor(.primary)
                
                Spacer()
                
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        if let studio = downloaded.studioName {
                            HStack(spacing: 4) {
                                Image(systemName: "building.2.fill")
                                    .font(.system(size: 8))
                                Text(studio)
                                    .font(.caption2)
                                    .fontWeight(.medium)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(appearanceManager.tintColor.opacity(0.1))
                            .foregroundColor(appearanceManager.tintColor)
                            .clipShape(Capsule())
                        }
                        
                        ForEach(downloaded.performerNames.prefix(3), id: \.self) { name in
                            HStack(spacing: 3) {
                                Image(systemName: "person.fill")
                                    .font(.system(size: 8))
                                Text(name)
                                    .font(.caption2)
                                    .fontWeight(.medium)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(appearanceManager.tintColor.opacity(0.1))
                            .foregroundColor(appearanceManager.tintColor)
                            .clipShape(Capsule())
                        }
                        
                        if downloaded.performerNames.count > 3 {
                            Text("+\(downloaded.performerNames.count - 3)")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                                .padding(.leading, 2)
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            
            Spacer()
        }
        .frame(height: 100)
        .background(Color.secondaryAppBackground)
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.card))
        .subtleShadow()
    }
    
    private func formatDuration(_ seconds: Double) -> String {
        let hours = Int(seconds) / 3600
        let minutes = (Int(seconds) % 3600) / 60
        let secs = Int(seconds) % 60
        
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        } else {
            return String(format: "%d:%02d", minutes, secs)
        }
    }
}

struct DownloadDetailView: View {
    let downloaded: DownloadedScene
    @ObservedObject var appearanceManager = AppearanceManager.shared
    @StateObject private var downloadManager = DownloadManager.shared
    @State private var engine: AetherSceneEngine?
    @State private var isPlaybackStarted = false
    @State private var confirmingDelete = false
    /// Latest playhead, written back to the download metadata every few seconds.
    @State private var localPlayhead: Double = 0
    @State private var lastResumeWrite: Date = .distantPast
    @State private var isFullScreen = false
    @State private var isHeaderExpanded = false
    @State private var isMuted = ScenePlayerMute.initialValue()
    @Environment(\.stashyDismiss) var dismiss


    /// Custom top chrome: Back · Share.
    @ViewBuilder
    private var downloadDetailNavBar: some View {
        StashyDetailTopBar(onBack: { dismiss() })
    }

    /// Share sits in the floating bar like every page action.
    private var downloadDetailChromeConfig: StashyDetailChromeConfig {
        var slots = CatalogSlotSet(visibility: CatalogFloatingChromeState(
            hasActiveServerConfig: true, primaryListIsEmpty: false, errorMessage: nil, imageFindListError: nil
        ))
        slots.entityActions = [CatalogChromeSlot(systemImage: "square.and.arrow.up", accessibilityLabel: tr("action_share")) {
            HapticManager.light()
            shareVideo(url: downloadManager.getLocalVideoURL(for: downloaded))
        }]
        return StashyDetailChromeConfig(listSlots: slots, insetSpacing: 0)
    }
    
    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                // Video Player
                VStack(spacing: 0) {
                    if isPlaybackStarted, let engine, !isFullScreen {
                        AetherSceneSurface(
                            engine: engine,
                            posterURL: nil,
                            isMuted: $isMuted,
                            onSeek: { seconds in seekTo(seconds) },
                            onToggleFullscreen: {
                                var transaction = Transaction()
                                transaction.disablesAnimations = true
                                withTransaction(transaction) { isFullScreen = true }
                            },
                            isFullscreen: false
                        )
                        .aspectRatio(16/9, contentMode: .fit) // Keep 16:9 for consistency or use nil for 9:16
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.card))
                    } else if isPlaybackStarted, isFullScreen {
                        // The fullscreen cover owns the engine's layer while it is up.
                        Color.black
                            .aspectRatio(16/9, contentMode: .fit)
                            .frame(maxWidth: .infinity)
                            .clipShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.card))
                    } else {
                        ZStack {
                            let thumbURL = downloadManager.getLocalThumbnailURL(for: downloaded)
                            if let data = try? Data(contentsOf: thumbURL), let uiImage = UIImage(data: data) {
                                GeometryReader { geo in
                                    Image(uiImage: uiImage)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: geo.size.width, height: geo.size.height)
                                        .clipped()
                                }
                            } else {
                                Color.black
                            }
                            
                            // Resume / play, the same pair the online scene page shows.
                            if let resume = storedResumeTime, resume > 0 {
                                VStack(spacing: 16) {
                                    Button {
                                        startPlayback(resume: true)
                                    } label: {
                                        HStack(spacing: 8) {
                                            Image(systemName: "clock.arrow.circlepath")
                                            Text(tr("action_resume_from_arg", formatDuration(resume)))
                                                .fontWeight(.bold)
                                        }
                                        .padding(.horizontal, 20)
                                        .padding(.vertical, 12)
                                        .background(appearanceManager.tintColor)
                                        .foregroundColor(Color.onAppTint)
                                        .clipShape(Capsule())
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        startPlayback(resume: false)
                                    } label: {
                                        Text(tr("action_start_from_beginning"))
                                            .font(.caption)
                                            .fontWeight(.medium)
                                            .foregroundColor(Color.onAppTint)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 6)
                                            .background(appearanceManager.tintColor)
                                            .clipShape(Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            } else {
                                ZStack {
                                    Circle()
                                        .fill(Color.black.opacity(DesignTokens.Opacity.medium))
                                        .frame(width: 70, height: 70)
                                        .blur(radius: 1)

                                    Image(systemName: "play.fill")
                                        .font(.system(size: 30, weight: .bold))
                                        .foregroundColor(.white)
                                        .offset(x: 2)
                                }
                            }
                        }
                        .aspectRatio(16/9, contentMode: .fit)
                        .frame(maxWidth: .infinity)
                        .background(Color.black)
                        .overlay(alignment: .bottom) {
                            if let resume = storedResumeTime, resume > 0,
                               let duration = downloaded.duration, duration > 0 {
                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        Rectangle().fill(Color.white.opacity(0.25))
                                        Rectangle()
                                            .fill(appearanceManager.tintColor)
                                            .frame(width: geo.size.width * min(1, resume / duration))
                                    }
                                }
                                .frame(height: 4)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.card))
                        .contentShape(Rectangle())
                        .onTapGesture {
                            guard storedResumeTime == nil else { return }
                            startPlayback()
                        }
                    }
                }
                .cardShadow()
                
                // Info Card
                VStack(alignment: .leading, spacing: 10) {
                    // Title
                    Text(downloaded.title ?? tr("unknown_title"))
                        .font(.title2)
                        .fontWeight(.bold)
                        .foregroundColor(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    
                    // Metadata Row
                    HStack(spacing: 16) {
                        if let date = downloaded.date {
                            HStack(spacing: 6) {
                                Image(systemName: "calendar")
                                    .font(.caption)
                                    .foregroundColor(appearanceManager.tintColor)
                                Text(date)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        
                        if let duration = downloaded.duration, duration > 0 {
                            HStack(spacing: 6) {
                                Image(systemName: "clock")
                                    .font(.caption)
                                    .foregroundColor(appearanceManager.tintColor)
                                Text(formatDuration(duration))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                    
                    if let details = downloaded.details, !details.isEmpty {
                        Text(details)
                            .font(.body)
                            .foregroundColor(.secondary)
                            .lineLimit(isHeaderExpanded ? nil : 2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 4)
                    }
                }
                .padding(12)
                .padding(.bottom, (downloaded.details?.isEmpty ?? true) ? 0 : 20)
                .background(Color.secondaryAppBackground)
                .clipShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.card))
                .cardShadow()
                .overlay(
                    Group {
                        if let details = downloaded.details, !details.isEmpty {
                            Button(action: {
                                withAnimation(.spring()) {
                                    isHeaderExpanded.toggle()
                                }
                            }) {
                                Image(systemName: isHeaderExpanded ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundColor(appearanceManager.tintColor)
                                    .padding(6)
                                    .background(appearanceManager.tintColor.opacity(0.1))
                                    .clipShape(Circle())
                            }
                            .padding(8)
                        }
                    },
                    alignment: .bottomTrailing
                )

                // Combined Metadata Card (Studio & Performers)
                if !downloaded.performerNames.isEmpty || downloaded.studioName != nil {
                    VStack(alignment: .leading, spacing: 12) {
                        if let studio = downloaded.studioName {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(tr("studio"))
                                    .font(.subheadline)
                                    .fontWeight(.bold)
                                    .foregroundColor(.secondary)
                                
                                HStack(spacing: 8) {
                                    Image(systemName: "building.2.fill")
                                        .font(.caption)
                                    Text(studio)
                                        .font(.subheadline)
                                        .fontWeight(.medium)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(appearanceManager.tintColor.opacity(0.1))
                                .foregroundColor(appearanceManager.tintColor)
                                .clipShape(Capsule())
                            }
                        }
                        
                        if !downloaded.performerNames.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(tr("performers"))
                                    .font(.subheadline)
                                    .fontWeight(.bold)
                                    .foregroundColor(.secondary)
                                
                                OfflineWrappedHStack(items: downloaded.performerNames.map { IdentifiableString(value: $0) }) { item in
                                    HStack(spacing: 6) {
                                        Image(systemName: "person.circle.fill")
                                            .font(.caption)
                                        
                                        Text(item.value)
                                            .font(.subheadline)
                                            .fontWeight(.medium)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(appearanceManager.tintColor.opacity(0.1))
                                    .foregroundColor(appearanceManager.tintColor)
                                    .clipShape(Capsule())
                                }
                            }
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondaryAppBackground)
                    .clipShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.card))
                    .cardShadow()
                }
                
                // Delete Button
                Button(role: .destructive) {
                    // Big full-width button, irreversible, and it deletes a whole video: confirm first.
                    confirmingDelete = true
                } label: {
                    HStack {
                        Image(systemName: "trash")
                        Text(tr("action_delete_download"))
                    }
                    .frame(maxWidth: .infinity)
                    .padding()
                    .background(appearanceManager.tintColor.opacity(0.1))
                    .foregroundColor(appearanceManager.tintColor)
                    .clipShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.card))
                }
                .padding(.top, 10)
            }
            .padding(16)
        }
        .applyAppBackground()
        .alert(tr("confirm_delete_this_download"), isPresented: $confirmingDelete) {
            Button(tr("action_delete_download"), role: .destructive) {
                downloadManager.deleteDownload(id: downloaded.id)
                dismiss()
            }
            Button(tr("action_cancel"), role: .cancel) {}
        } message: {
            Text(tr("hint_video_file_is_removed_from"))
        }
        .stashyDetailChrome(downloadDetailChromeConfig) {
            downloadDetailNavBar
        }
        .dismissOnAppLock { isFullScreen = false }
        .fullScreenCover(isPresented: $isFullScreen) {
            fullscreenPlayer
        }
        .unmutesOnHardwareVolume($isMuted)
        .onChange(of: isMuted) { _, muted in
            engine?.isMuted = muted
        }
        .onDisappear {
            teardownPlayer()
        }
    }

    /// Own fullscreen presentation: the same engine, rebound to a full-bleed surface.
    @ViewBuilder
    private var fullscreenPlayer: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let engine {
                AetherSceneSurface(
                    engine: engine,
                    posterURL: nil,
                    isMuted: $isMuted,
                    onSeek: { seconds in seekTo(seconds) },
                    onToggleFullscreen: { isFullScreen = false },
                    isFullscreen: true
                )
                // As on the scene page: only the backdrop and the picture run edge to edge
                // (the surface does that itself), the controls stay inside the safe area.
            }
        }
        .ignoresSafeArea(.keyboard)
        .statusBarHidden(true)
    }

    /// Position stored for this file, kept live so it shows right after playback ends.
    private var storedResumeTime: Double? {
        downloadManager.downloads.first(where: { $0.id == downloaded.id })?.resumeTime
    }

    /// Local file URL — the engine skips auth headers for `file://`.
    private func startPlayback(resume: Bool = true) {
        // The mini player and any other page player stop here: the download plays offline on
        // its own engine, and both soundtracks ran on top of each other.
        NotificationCenter.default.post(name: .stashyPauseBackgroundPlayers, object: nil)
        let fileURL = downloadManager.getLocalVideoURL(for: downloaded)
        let videoURL = downloaded.part?.validated?.attached(to: fileURL) ?? fileURL
        let storedResume = downloadManager.downloads.first(where: { $0.id == downloaded.id })?.resumeTime
        let startAt: Double? = resume ? storedResume : nil

        if engine == nil {
            guard let created = try? AetherSceneEngine() else {
                AppLog.error("DownloadDetailView: playback engine could not be created")
                ToastManager.shared.show(
                    tr("playback_engine_unavailable"),
                    icon: "exclamationmark.triangle",
                    style: .error
                )
                return
            }
            created.isMuted = isMuted
            created.audioSessionPolicy = .playback
            engine = created
            created.onTime = { time, duration in
                guard time >= 0 else { return }
                localPlayhead = time
                // Same cadence as the online tracker: every 10 s, plus once on teardown.
                if Date().timeIntervalSince(lastResumeWrite) >= 10 {
                    lastResumeWrite = Date()
                    downloadManager.updateLocalResumeTime(id: downloaded.id, seconds: time, duration: duration)
                }
            }
            Task { @MainActor in
                await created.load(url: videoURL, startAt: (startAt ?? 0) > 1 ? startAt : nil, autoplay: true)
            }
        }

        withAnimation {
            isPlaybackStarted = true
        }
        engine?.play()
    }

    private func seekTo(_ seconds: Double) {
        guard let engine else { return }
        Task { @MainActor in
            await engine.seek(to: seconds)
        }
    }

    /// `@State` release is not deterministic — the engine has to be stopped by hand.
    private func teardownPlayer() {
        guard !isFullScreen, let engine else { return }
        if localPlayhead > 0 {
            downloadManager.updateLocalResumeTime(
                id: downloaded.id,
                seconds: localPlayhead,
                duration: engine.duration > 0 ? engine.duration : downloaded.duration
            )
        }
        engine.onTime = nil
        engine.stop()
        self.engine = nil
        isPlaybackStarted = false
    }

    private func shareVideo(url: URL) {
        #if os(macOS)
        guard let view = NSApp.keyWindow?.contentView else { return }
        NSSharingServicePicker(items: [url])
            .show(relativeTo: CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1), of: view, preferredEdge: .minY)
        #else
        let activityVC = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        
        // For iPad support
        if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
           let rootVC = scene.windows.first?.rootViewController {
            activityVC.popoverPresentationController?.sourceView = rootVC.view
            activityVC.popoverPresentationController?.sourceRect = CGRect(x: rootVC.view.bounds.midX, y: rootVC.view.bounds.midY, width: 0, height: 0)
            activityVC.popoverPresentationController?.permittedArrowDirections = []
            
            rootVC.present(activityVC, animated: true)
        }
        #endif
    }
    
    private func formatDuration(_ seconds: Double) -> String {
        let hours = Int(seconds) / 3600
        let minutes = (Int(seconds) % 3600) / 60
        let secs = Int(seconds) % 60
        
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        } else {
            return String(format: "%d:%02d", minutes, secs)
        }
    }
}

// Simple WrappedHStack for Flow Layout
struct OfflineWrappedHStack<Data: RandomAccessCollection, Content: View>: View where Data.Element: Identifiable {
    let items: Data
    let content: (Data.Element) -> Content
    let spacing: CGFloat = 8
    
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

extension DownloadsView {
    @ViewBuilder
    func downloadSection(_ title: String, entries: [DownloadedGallery]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            downloadsSectionHeading(title)

            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(entries) { entry in
                    NavigationLink(destination: DownloadedGalleryDetailView(entryId: entry.id)) {
                        DownloadedGalleryCard(entry: entry)
                    }
                    .buttonStyle(.plain)
                    .stashySwipeActions(swipeActions(for: entry))
                }
            }
            .padding(.horizontal, DesignTokens.Tools.contentPadding)
        }
    }

    /// Sync and delete for a downloaded gallery / tag — behind a swipe to the left on the row.
    private func swipeActions(for entry: DownloadedGallery) -> [StashySwipeAction] {
        var actions: [StashySwipeAction] = []
        if !entry.isSingleImage, ServerAccess.current.canDownload {
            actions.append(StashySwipeAction(title: tr("action_sync"), systemImage: "arrow.triangle.2.circlepath", tint: .gray) {
                if entry.resolvedKind == .tag {
                    downloadManager.syncTagImages(entryId: entry.id, limit: nil)
                } else {
                    downloadManager.syncGallery(id: entry.id, limit: nil)
                }
            })
        }
        actions.append(StashySwipeAction(title: tr("action_delete"), systemImage: "trash", tint: AppearanceManager.shared.tintColor, isDestructive: true) {
            galleryToDelete = entry
        })
        return actions
    }

    /// Small caps footnote, flush with the content edge — same header look as the other Tools.
    @ViewBuilder
    func downloadsSectionHeading(_ title: String) -> some View {
        StashySectionHeading(title: title)
            .padding(.horizontal, DesignTokens.Tools.contentPadding)
    }
}

/// Row for a downloaded gallery or single image, with sync / delete actions.
struct DownloadedGalleryCard: View {
    let entry: DownloadedGallery
    @ObservedObject private var downloadManager = DownloadManager.shared
    @ObservedObject private var appearance = AppearanceManager.shared

    private var isSyncing: Bool { downloadManager.activeDownloads[entry.id] != nil }

    var body: some View {
        // Cover flush with the card's leading edge, straight on the right — the scene cards
        // are built the same way.
        HStack(spacing: 0) {
            cover
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.displayTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.primary)
                    .lineLimit(2)
                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, DesignTokens.Spacing.sm)
            .padding(.vertical, DesignTokens.Spacing.sm)
            Spacer(minLength: 0)
            if isSyncing {
                Button {
                    downloadManager.cancelGalleryDownload(id: entry.id)
                } label: {
                    Image(systemName: "stop.circle")
                        .font(.title3)
                        .foregroundColor(.red)
                }
                .buttonStyle(.plain)
                .padding(.trailing, DesignTokens.Spacing.sm)
                .accessibilityLabel(tr("action_cancel_download"))
            }
            // No "more" button: the row's actions live behind a swipe to the left.
        }
        .frame(height: 72)
        .background(Color.secondaryAppBackground)
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.card))
    }

    private func sync(limit: Int?) {
        if entry.resolvedKind == .tag {
            downloadManager.syncTagImages(entryId: entry.id, limit: limit)
        } else {
            downloadManager.syncGallery(id: entry.id, limit: limit)
        }
    }

    private var subtitle: String {
        var parts: [String] = []
        if entry.isSingleImage {
            parts.append(tr("single_image"))
        } else if let total = entry.serverImageCount, total > entry.images.count {
            parts.append(tr("arg_of_arg_images", entry.images.count, total))
        } else {
            parts.append(tr("arg_image_s", entry.images.count))
        }
        if let studio = entry.studioName, !studio.isEmpty { parts.append(studio) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var cover: some View {
        Group {
            if let url = downloadManager.localCoverURL(for: entry),
               let data = try? Data(contentsOf: url),
               let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Rectangle()
                    .fill(Color.gray.opacity(DesignTokens.Opacity.placeholder))
                    .overlay {
                        Image(systemName: {
                            switch entry.resolvedKind {
                            case .image: return "photo"
                            case .tag: return "tag"
                            case .gallery: return "photo.stack"
                            }
                        }())
                            .foregroundColor(.secondary)
                    }
            }
        }
        .frame(width: 96, height: 72)
        .clipped()
    }
}


/// Offline viewer for a downloaded gallery (or single image). Reads straight from disk, so it
/// works with no server connection.
struct DownloadedGalleryDetailView: View {
    let entryId: String
    @ObservedObject private var downloadManager = DownloadManager.shared
    @ObservedObject private var appearance = AppearanceManager.shared
    private var entry: DownloadedGallery? {
        downloadManager.downloadedGallery(id: entryId)
    }

    @State private var gridWidth: CGFloat = 0
    @State private var showingDeleteConfirmation = false
    @Environment(\.stashyDismiss) private var dismiss

    private var isSyncing: Bool { downloadManager.activeDownloads[entryId] != nil }

    /// Square cells; same 12pt spacing and width-based column count as `ImagesView`.
    private var columns: [GridItem] {
        DesignTokens.Grid.adaptiveColumns(
            width: gridWidth,
            ideal: 180,
            minimum: 2,
            maximum: 6
        )
    }

    var body: some View {
        Group {
            if let entry {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(Array(entry.images.enumerated()), id: \.element.id) { index, image in
                            NavigationLink {
                                DownloadedGalleryFullScreenView(images: entry.images, startIndex: index)
                            } label: {
                                thumbnail(image)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .measuresGridWidth($gridWidth)
                    .padding(DesignTokens.Tools.contentPadding)
                }
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 40))
                        .foregroundColor(.secondary)
                    Text(tr("action_download_no_longer_available"))
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color.appBackground.ignoresSafeArea())
        .stashyDetailChrome(galleryDetailChromeConfig) {
            galleryDetailNavBar
        }
        .onAppear { downloadManager.backfillMissingImageTitles() }
        .alert(tr("confirm_delete_this_download"), isPresented: $showingDeleteConfirmation) {
            Button(tr("action_delete"), role: .destructive) {
                downloadManager.deleteGalleryDownload(id: entryId)
                dismiss()
            }
            Button(tr("action_cancel"), role: .cancel) {}
        } message: {
            Text(tr("hint_downloaded_images_are_removed_from"))
        }
    }

    /// Custom top chrome: Back · title · Sync newest / Sync newest 50 / Delete.
    @ViewBuilder
    private var galleryDetailNavBar: some View {
        StashyDetailTopBar(title: entry?.displayTitle ?? tr("action_download"), onBack: { dismiss() })
    }

    /// Sync / Cancel / Delete sit in the floating bar like every page action.
    private var galleryDetailChromeConfig: StashyDetailChromeConfig {
        var slots = CatalogSlotSet(visibility: CatalogFloatingChromeState(
            hasActiveServerConfig: true, primaryListIsEmpty: false, errorMessage: nil, imageFindListError: nil
        ))
        var actions: [CatalogChromeSlot] = []
        if isSyncing {
            actions.append(CatalogChromeSlot(systemImage: "stop.circle", accessibilityLabel: tr("action_cancel_download"), tint: .red) {
                HapticManager.light()
                downloadManager.cancelGalleryDownload(id: entryId)
            })
        } else {
            if entry?.isSingleImage == false, ServerAccess.current.canDownload {
                actions.append(CatalogChromeSlot(systemImage: "arrow.triangle.2.circlepath", accessibilityLabel: tr("action_sync_newest")) {
                    HapticManager.light()
                    sync(limit: nil)
                })
                if DownloadManager.showsSyncNewestBatch(
                    count: entry?.serverImageCount,
                    batch: DownloadManager.galleryNewestBatchSize
                ) {
                    actions.append(CatalogChromeSlot(
                        systemImage: "arrow.down.to.line",
                        accessibilityLabel: tr("action_sync_newest_arg", DownloadManager.galleryNewestBatchSize)
                    ) {
                        HapticManager.light()
                        sync(limit: DownloadManager.galleryNewestBatchSize)
                    })
                }
            }
            actions.append(CatalogChromeSlot(systemImage: "trash", accessibilityLabel: tr("action_delete"), tint: .red) {
                HapticManager.light()
                showingDeleteConfirmation = true
            })
        }
        slots.entityActions = actions
        return StashyDetailChromeConfig(listSlots: slots, insetSpacing: 0)
    }


    private func sync(limit: Int?) {
        guard let entry else { return }
        if entry.resolvedKind == .tag {
            downloadManager.syncTagImages(entryId: entryId, limit: limit)
        } else {
            downloadManager.syncGallery(id: entryId, limit: limit)
        }
    }

    /// Same construction as `GalleryCardView`: image, 40%-height gradient, title in `.headline`.
    @ViewBuilder
    private func thumbnail(_ image: DownloadedGalleryImage) -> some View {
        let url = downloadManager.thumbnailURL(for: image)
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay(
                GeometryReader { geometry in
                    ZStack(alignment: .bottomLeading) {
                        ZStack {
                            Color.gray.opacity(0.2)
                            if let data = try? Data(contentsOf: url), let ui = UIImage(data: data) {
                                Image(uiImage: ui)
                                    .resizable()
                                    .scaledToFill()
                            } else {
                                Image(systemName: image.isVideo ? "film" : "photo.on.rectangle")
                                    .font(.system(size: 40))
                                    .foregroundColor(.secondary)
                            }
                        }
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()

                        LinearGradient(
                            gradient: Gradient(colors: [.clear, .black.opacity(0.8)]),
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: geometry.size.height * 0.4)

                        VStack {
                            HStack {
                                Spacer()
                                if image.isVideo {
                                    Image(systemName: "play.circle.fill")
                                        .font(.caption)
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .stashyGlass(shape: Capsule())
                                }
                            }
                            .padding(8)

                            Spacer()

                            HStack(alignment: .bottom) {
                                Text(image.displayTitle)
                                    .font(.headline)
                                    .fontWeight(.medium)
                                    .foregroundColor(.white)
                                    .lineLimit(2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(12)
                        }
                    }
                }
            )
            .background(Color.secondaryAppBackground)
            .clipShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.card))
            .contentShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.card))
            .cardShadow()
    }
}

/// Offline counterpart to `FullScreenImageView`. Mirrors it deliberately: vertical paging,
/// zoom, tap-to-hide chrome, top nav bar and a bottom info row — only the data comes from disk.
struct DownloadedGalleryFullScreenView: View {
    let images: [DownloadedGalleryImage]
    let startIndex: Int

    @Environment(\.stashyDismiss) private var dismiss
    @State private var navigationBackTrigger: UUID?
    @ObservedObject private var downloadManager = DownloadManager.shared
    @ObservedObject private var appearance = AppearanceManager.shared
    @State private var currentVisibleId: String?
    @State private var showUI = true
    @State private var isZoomed = false
    @State private var isMuted: Bool = ScenePlayerMute.initialValue()
    @State private var isPlaying = true
    @State private var scrubberState = ScrubberState()

    private var activeId: String {
        currentVisibleId ?? (images.indices.contains(startIndex) ? images[startIndex].id : (images.first?.id ?? ""))
    }

    private var currentImage: DownloadedGalleryImage? {
        images.first { $0.id == activeId }
    }

    private var currentIndex: Int {
        images.firstIndex { $0.id == activeId } ?? 0
    }


    var body: some View {
        ScrollViewReader { proxy in
            ZStack {
                Color.black.ignoresSafeArea()

                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 0) {
                        ForEach(images) { image in
                            page(image)
                                .scrollDisabled(isZoomed)
                                .containerRelativeFrame([.horizontal, .vertical])
                                .background(Color.black)
                                .id(image.id)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollDisabled(isZoomed)
                .scrollTargetBehavior(.paging)
                .scrollPosition(id: $currentVisibleId)
                .scrollContentBackground(.hidden)
                .background(Color.black)
                .ignoresSafeArea()
            }
            .background(Color.black.ignoresSafeArea())
            .ignoresSafeArea()
            .statusBarHidden(!showUI)
            .navigationBarHidden(true)
            .navigationBarBackButtonHidden(true)
            .toolbar(.hidden, for: .navigationBar)
            // Custom chrome hides the nav bar, which also kills the edge swipe — restore it.
            .enableSwipeBackWhenNavBarHidden()
            .background {
                StashyNavigationBackTrigger(trigger: $navigationBackTrigger) {
                    dismiss()
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if showUI, !StashyChromePlacement.prefersBottom {
                    navBar.transition(.opacity)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    if showUI, StashyChromePlacement.prefersBottom {
                        navBar.transition(.opacity)
                    }
                    infoOverlay
                    scrubberBar
                }
                .allowsHitTesting(showUI)
            }
            .onChange(of: currentVisibleId) { _, _ in
                // New page starts playing and resets the scrubber, like the online viewer.
                isPlaying = true
                scrubberState.time = 0
                scrubberState.duration = 1
                scrubberState.seeking = false
                scrubberState.seekTarget = nil
            }
            .animation(.easeInOut(duration: 0.2), value: showUI)
            .task {
                guard currentVisibleId == nil else { return }
                currentVisibleId = activeId
                try? await Task.sleep(for: .milliseconds(50))
                proxy.scrollTo(activeId, anchor: .top)
            }
        }
    }

    private var navBar: some View {
        StashyDetailTopBar(title: "\(currentIndex + 1) / \(images.count)", onBack: { navigationBackTrigger = UUID() })
    }

    private static func initials(for name: String) -> String {
        let parts = name.split(separator: " ").prefix(2)
        let letters = parts.compactMap { $0.first.map(String.init) }
        return letters.isEmpty ? "?" : letters.joined().uppercased()
    }

    /// Only videos have something to scrub. A still shows no bar at all — an invisible one
    /// still took up its height under the caption.
    @ViewBuilder
    private var scrubberBar: some View {
        if currentImage?.isVideo == true {
            IsolatedScrubberBar(
                state: scrubberState,
                isUIVisible: showUI,
                playPause: AetherTimeBarPlayPause(isPlaying: isPlaying) { isPlaying.toggle() },
                mute: AetherTimeBarMute(isMuted: isMuted) {
                    isMuted.toggle()
                    ScenePlayerMute.remember(isMuted)
                }
            )
        }
    }

    /// Performer · title line, the trailing control stack and the tag row — the same three
    /// pieces the online viewer's `feedsStyleInfoOverlay` shows, fed from the metadata stored
    /// at download time.
    @ViewBuilder
    private var infoOverlay: some View {
        if let image = currentImage {
            let performers = image.performerNames ?? []
            let tags = image.tagNames ?? []
            let title = image.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let isVideo = image.isVideo

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .bottom, spacing: 8) {
                    HStack(alignment: .center, spacing: 10) {
                        if let performer = performers.first {
                            // No cached profile picture offline — initials stand in for the
                            // round thumbnail the online viewer shows.
                            Circle()
                                .fill(appearance.tintColor.opacity(0.2))
                                .frame(width: StashyExpandingDock.circleSize, height: StashyExpandingDock.circleSize)
                                .overlay {
                                    Text(Self.initials(for: performer))
                                        .font(.system(size: 14, weight: .bold))
                                        .foregroundColor(.white.opacity(0.9))
                                }
                                .overlay(Circle().stroke(appearance.tintColor, lineWidth: 2))
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                if let performer = performers.first {
                                    Text(performer)
                                        .font(.system(size: 15, weight: .bold))
                                        .foregroundColor(.white)
                                    if !title.isEmpty {
                                        Text("-")
                                            .font(.system(size: 15, weight: .medium))
                                            .foregroundColor(.white.opacity(0.6))
                                    }
                                }
                                if !title.isEmpty {
                                    Text(title)
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundColor(.white.opacity(0.85))
                                        .lineLimit(1)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    // Mute and play / pause sit in the time bar, as in Feeds. Rating and the
                    // O-counter are server state, so the offline viewer has no use for them.
                    Spacer(minLength: 8)
                }
                .padding(.horizontal, StashyExpandingDock.edgePadding)

                // Hashtags on their own full-width row under the title / controls row.
                if !tags.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(tags, id: \.self) { tag in
                                Text("#\(tag)")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(.white.opacity(0.8))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.black.opacity(0.3))
                                    .clipShape(Capsule())
                                    .overlay(Capsule().stroke(Color.white.opacity(0.15), lineWidth: 0.5))
                            }
                        }
                        .padding(.horizontal, StashyExpandingDock.edgePadding)
                    }
                    .frame(height: 24)
                    .padding(.top, 6)
                }
            }
            .padding(.bottom, 2)
            .colorScheme(.dark)
            .opacity(showUI ? 1 : 0)
            .animation(.easeInOut(duration: 0.2), value: showUI)
        }
    }

    @ViewBuilder
    private func page(_ image: DownloadedGalleryImage) -> some View {
        DownloadedGalleryItemView(
            image: image,
            currentVisibleId: $currentVisibleId,
            fallbackActiveId: activeId,
            showUI: $showUI,
            isZoomed: $isZoomed,
            isMuted: $isMuted,
            isPlaying: $isPlaying,
            scrubberState: scrubberState
        )
    }
}

/// Offline counterpart to `GalleryItemView`: same engine embedding, same autoplay rule —
/// only the active page plays. The source is a local file, so `load` skips the auth headers.
struct DownloadedGalleryItemView: View {
    let image: DownloadedGalleryImage
    @Binding var currentVisibleId: String?
    let fallbackActiveId: String
    @Binding var showUI: Bool
    @Binding var isZoomed: Bool
    @Binding var isMuted: Bool
    @Binding var isPlaying: Bool
    let scrubberState: ScrubberState

    @ObservedObject private var downloadManager = DownloadManager.shared
    /// One engine per page, reused across item changes.
    @State private var engine: AetherSceneEngine?

    private var isActiveItem: Bool {
        image.id == (currentVisibleId ?? fallbackActiveId)
    }

    /// Local file extension — the metadata only flags video, animation has to come from the path.
    private var isAnimated: Bool {
        let ext = (image.localPath as NSString).pathExtension.uppercased()
        return ext == "GIF" || ext == "WEBP"
    }

    private var url: URL { downloadManager.localURL(for: image) }

    var body: some View {
        ZoomableScrollView(isZoomed: $isZoomed, onTap: { _ in
            withAnimation(.easeInOut(duration: 0.4)) { showUI.toggle() }
        }) {
            content
        }
        .onAppear {
            if image.isVideo, isActiveItem { setupPlayer() }
        }
        .onDisappear {
            teardownPlayer()
        }
        .onChange(of: currentVisibleId) { _, _ in
            guard image.isVideo else { return }
            if isActiveItem {
                if engine == nil { setupPlayer() }
                if isPlaying { engine?.play() }
            } else {
                engine?.pause()
            }
        }
        .unmutesOnHardwareVolume($isMuted)
        .onChange(of: isMuted) { _, muted in
            engine?.isMuted = muted
        }
        .onChange(of: isPlaying) { _, playing in
            guard isActiveItem else { return }
            if playing { engine?.play() } else { engine?.pause() }
        }
        // Only the engine: the play intent stays, so the page autoplays again when it returns.
        .onReceive(NotificationCenter.default.publisher(for: .stashyPauseBackgroundPlayers)) { _ in
            engine?.pause()
        }
        .onChange(of: scrubberState.seekTarget) { _, target in
            guard isActiveItem, let target, let engine else { return }
            Task { @MainActor in
                await engine.seek(to: target)
                if self.isPlaying { engine.play() }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if isAnimated, let data = try? Data(contentsOf: url) {
            AnimatedImageView(data: data, fillMode: false)
        } else if image.isVideo {
            if let engine {
                AetherVideoSurface(engine: engine, videoGravity: .resizeAspect)
            } else {
                Color.black
            }
        } else if let data = try? Data(contentsOf: url), let ui = UIImage(data: data) {
            Image(uiImage: ui)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle")
                Text(tr("file_missing"))
            }
            .foregroundColor(.white)
        }
    }

    private func setupPlayer() {
        let fileURL = url
        let autoplay = isActiveItem && isPlaying

        if let existing = engine {
            existing.isMuted = isMuted
            bindEngineCallbacks(on: existing)
            existing.prepareForItemReplacement()
            Task { @MainActor in
                await existing.load(url: fileURL, startAt: nil, autoplay: autoplay)
            }
            return
        }

        guard let created = try? AetherSceneEngine() else {
            AppLog.error("DownloadedGalleryItemView: playback engine could not be created")
            return
        }
        created.isMuted = isMuted
        created.audioSessionPolicy = .playback
        created.setVideoGravity(.resizeAspect)
        bindEngineCallbacks(on: created)
        engine = created
        Task { @MainActor in
            await created.load(url: fileURL, startAt: nil, autoplay: autoplay)
        }
    }

    /// Time into the scrubber; the loop is the engine's own, matching the online viewer.
    private func bindEngineCallbacks(on engine: AetherSceneEngine) {
        engine.loopsAtEnd = true
        let scrubber = scrubberState
        engine.onTime = { time, duration in
            guard self.isActiveItem else { return }
            if !scrubber.seeking {
                scrubber.time = time
            }
            if duration > 0, !duration.isNaN {
                scrubber.duration = duration
            }
        }
    }

    /// `@State` release is not deterministic — the engine has to be stopped by hand.
    private func teardownPlayer() {
        guard let engine else { return }
        engine.onTime = nil
        engine.stop()
        self.engine = nil
    }
}

#endif
