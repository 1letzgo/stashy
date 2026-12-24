//
//  ServerStatisticsView.swift
//  stashy
//
//  Created by Daniel Goletz on 06.02.26.
//

import SwiftUI

struct ServerStatisticsView: View {
    @ObservedObject var viewModel: StashDBViewModel
    @ObservedObject private var configManager = ServerConfigManager.shared
    @ObservedObject private var appearance = AppearanceManager.shared
    @EnvironmentObject private var coordinator: NavigationCoordinator
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var hasAttemptedLoad = false
    @State private var didFailLoad = false

    private var isRegular: Bool { horizontalSizeClass == .regular }

    var body: some View {
        Group {
            if configManager.activeConfig == nil {
                ConnectionErrorView { reload() }
            } else if let stats = viewModel.statistics {
                ScrollView {
                    VStack(spacing: 16) {
                        if isRegular {
                            HStack(alignment: .top, spacing: 16) {
                                heroCard(stats)
                                    .frame(maxWidth: .infinity)
                                storageCard(stats)
                                    .frame(width: 280)
                            }
                            catalogsCard(stats)
                        } else {
                            heroCard(stats)
                            catalogsCard(stats)
                            storageCard(stats)
                        }
                    }
                    .toolsHorizontalPadding(horizontalSizeClass)
                    .padding(.top, DesignTokens.Tools.menuTopPadding)
                    .padding(.bottom, DesignTokens.Tools.menuBottomPadding)
                    .frame(maxWidth: DesignTokens.Tools.regularMaxContentWidth)
                    .frame(maxWidth: .infinity)
                }
            } else if !hasAttemptedLoad || (!didFailLoad && viewModel.errorMessage == nil) {
                StandardLoadingView(message: tr("loading_statistics"))
            } else {
                ConnectionErrorView(title: viewModel.errorMessage ?? tr("server_not_reachable")) { reload() }
            }
        }
        .applyAppBackground()
        .onAppear { reload() }
    }

    // MARK: - Hero

    @ViewBuilder
    private func heroCard(_ stats: Statistics) -> some View {
        let unplayed = max(0, stats.sceneCount - stats.scenesPlayed)
        let avgWatch = stats.totalPlayCount > 0
            ? stats.totalPlayDuration / Double(stats.totalPlayCount)
            : 0

        statsCard(title: tr("playback")) {
            LazyVGrid(
                columns: DesignTokens.Tools.rankedColumns(for: horizontalSizeClass, compact: 2, regular: 4),
                spacing: 16
            ) {
                heroStat(
                    icon: "clock.fill",
                    value: formatDuration(stats.totalPlayDuration),
                    label: tr("watch_time")
                )
                heroStat(
                    icon: appearance.oCounterIconFilled,
                    value: formatCount(stats.totalOCount),
                    label: tr("o_count")
                )
                heroStat(
                    icon: "play.fill",
                    value: formatCount(stats.totalPlayCount),
                    label: tr("play_count")
                )
                heroStat(
                    icon: "chart.pie.fill",
                    value: formatPlayedShare(played: stats.scenesPlayed, total: stats.sceneCount),
                    label: tr("played_share")
                )
            }
            .padding(.horizontal, 12)
            .padding(.top, 4)

            Text(tr("hint_library_arg_arg_play_arg", formatDuration(stats.scenesDuration), formatDuration(avgWatch), formatCount(unplayed)))
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.top, 6)
                .padding(.bottom, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func heroStat(icon: String, value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(appearance.tintColor)
            Text(value)
                .font(.title2.monospacedDigit().weight(.bold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(label.uppercased())
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .tracking(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Catalogs

    @ViewBuilder
    private func catalogsCard(_ stats: Statistics) -> some View {
        statsCard(title: tr("catalogs")) {
            LazyVGrid(
                columns: DesignTokens.Tools.rankedColumns(for: horizontalSizeClass, compact: 2, regular: 4),
                spacing: 8
            ) {
                ForEach(catalogEntries(from: stats)) { entry in
                    Button {
                        entry.navigate(coordinator)
                    } label: {
                        catalogTile(entry)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
    }

    private func catalogTile(_ entry: CatalogStatEntry) -> some View {
        HStack(spacing: 8) {
            Image(systemName: entry.icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(appearance.tintColor)
                .frame(width: 18, alignment: .center)
            Text(entry.title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(formatCount(entry.value))
                .font(.subheadline.monospacedDigit().weight(.bold))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity)
        .frame(height: 36)
        .background(Color.primary.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.small, style: .continuous))
        .contentShape(Rectangle())
    }

    // MARK: - Storage

    @ViewBuilder
    private func storageCard(_ stats: Statistics) -> some View {
        statsCard(title: tr("storage")) {
            VStack(spacing: 0) {
                statRow(tr("scenes"), value: formatBytes(stats.scenesSize))
                Divider().padding(.leading, 12)
                statRow(tr("images"), value: formatBytes(stats.imagesSize))
                Divider().padding(.leading, 12)
                statRow(tr("total"), value: formatBytes(stats.scenesSize + stats.imagesSize), emphasize: true)
            }
        }
    }

    /// Category heading above the card, as in Settings — not a title inside it.
    private func statsCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            StashySectionHeading(title: title)

            VStack(alignment: .leading, spacing: 8) {
                content()
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.secondaryAppBackground(for: appearance.currentTheme))
            .clipShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.card))
            .overlay(
                RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.card)
                    .stroke(Color.primary.opacity(0.1), lineWidth: 0.5)
            )
            .cardShadow()
        }
    }

    // MARK: - Data

    private func catalogEntries(from stats: Statistics) -> [CatalogStatEntry] {
        [
            .init(title: tr("scenes"), value: stats.sceneCount, icon: "film") { $0.navigateToScenes() },
            .init(title: tr("performers"), value: stats.performerCount, icon: "person.2") { $0.navigateToPerformers() },
            .init(title: tr("galleries"), value: stats.galleryCount, icon: "photo.stack") { $0.navigateToGalleries() },
            .init(title: tr("images"), value: stats.imageCount, icon: "photo") { $0.navigateToImages() },
            .init(title: tr("markers"), value: stats.sceneMarkerCount ?? 0, icon: "bookmark.fill") { $0.navigateToMarkers() },
            .init(title: tr("studios"), value: stats.studioCount, icon: "building.2") { $0.navigateToStudios() },
            .init(title: tr("groups"), value: stats.groupCount, icon: "rectangle.stack.fill") { $0.navigateToGroups() },
            .init(title: tr("tags"), value: stats.tagCount, icon: "tag") { $0.navigateToTags() },
        ]
    }

    private func reload() {
        hasAttemptedLoad = true
        didFailLoad = false
        viewModel.fetchStatistics { success in
            DispatchQueue.main.async {
                self.didFailLoad = !success
            }
        }
    }

    private func statRow(_ title: String, value: String, emphasize: Bool = false) -> some View {
        HStack {
            Text(title)
                .font(emphasize ? .subheadline.weight(.semibold) : .subheadline)
            Spacer()
            Text(value)
                .font(emphasize ? .subheadline.weight(.semibold).monospacedDigit() : .subheadline.monospacedDigit())
                .foregroundColor(emphasize ? .primary : .secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func formatBytes(_ bytes: Double) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useGB, .useMB, .useKB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(bytes))
    }

    private func formatDuration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        if hours > 0 {
            return "\(hours)h \(minutes)m"
        }
        return "\(minutes)m"
    }

    private func formatPlayedShare(played: Int, total: Int) -> String {
        guard total > 0 else { return "—" }
        let percent = (Double(played) / Double(total)) * 100
        return String(format: "%.0f%%", percent)
    }

    private func formatCount(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = .current
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }
}

private struct CatalogStatEntry: Identifiable {
    var id: String { title }
    let title: String
    let value: Int
    let icon: String
    let navigate: (NavigationCoordinator) -> Void
}
