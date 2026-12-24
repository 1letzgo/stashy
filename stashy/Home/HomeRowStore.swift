//
//  HomeRowStore.swift
//  stashy
//

import SwiftUI
import Combine

// MARK: - Dashboard row store

/// Observable state of one dashboard row. Rows observe this instead of the whole
/// `StashDBViewModel`: with a dozen or more rows, every publish of the big view model
/// redrew every row (N rows × 3 publishes per load ⇒ O(N²) row bodies while the
/// dashboard was still loading), which showed up as stutter while scrolling.
@MainActor
final class HomeRowStore: ObservableObject {
    @Published var scenes: [Scene] = []
    @Published var performers: [Performer] = []
    @Published var studios: [Studio] = []
    @Published var galleries: [Gallery] = []
    /// `true` until the first load finishes, like the old `homeRowLoadingState[type] ?? true`.
    @Published var isLoading = true
    /// Custom filter rows only: the saved filter is gone from the server.
    @Published var missingFilter = false
    /// Set when a fetch completes; live patches do not touch it.
    var lastLoadedAt: Date?
    /// Custom filter rows only: what the loaded items were fetched for (`customHomeRowSignature`).
    var loadedSignature: String?

    var isEmpty: Bool {
        scenes.isEmpty && performers.isEmpty && studios.isEmpty && galleries.isEmpty
    }
}
