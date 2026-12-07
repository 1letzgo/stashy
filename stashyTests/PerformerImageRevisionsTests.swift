//
//  PerformerImageRevisionsTests.swift
//  stashyTests
//
//  "Set as performer image": after the change no cache entry, running download or HTTP cache
//  from before it may show the old picture (`PerformerImageRevisions` in ImageCacheManager.swift).
//  Note: wire into the stashyTests target in Xcode if it is not already compiled.

import Foundation
import Testing
@testable import stashy

struct PerformerImageRevisionsTests {

    private let portrait = URL(string: "https://stash.example/performer/42/image?t=1700000000&width=200&apikey=k")!
    private let otherPortrait = URL(string: "https://stash.example/performer/7/image?width=200")!
    private let cacheKey = "https://stash.example/performer/42/image?width=200"

    // MARK: - Performer id

    @Test func readsPerformerIdFromImageAddress() {
        #expect(PerformerImageRevisions.performerId(in: portrait) == "42")
        #expect(PerformerImageRevisions.performerId(in: URL(string: "http://h:9999/base/performer/5/image")!) == "5")
    }

    @Test func ignoresOtherAddresses() {
        #expect(PerformerImageRevisions.performerId(in: URL(string: "https://h/scene/42/screenshot")!) == nil)
        #expect(PerformerImageRevisions.performerId(in: URL(string: "https://h/tag/42/image")!) == nil)
        #expect(PerformerImageRevisions.performerId(in: URL(string: "https://h/image/42/thumbnail")!) == nil)
    }

    // MARK: - Revisions

    @Test func noRevisionBeforeAChange() {
        let store = PerformerImageRevisions()
        #expect(store.revision(for: portrait) == nil)
        #expect(store.busted(portrait) == portrait)
        #expect(store.isCurrent(cacheKey: cacheKey, url: portrait))
    }

    @Test func bumpsStrictlyIncreasing() {
        let store = PerformerImageRevisions()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let first = store.bump(performerId: "42", now: now)
        let second = store.bump(performerId: "42", now: now)
        #expect(second > first)
        #expect(store.revision(for: portrait) == second)
        #expect(store.revision(for: otherPortrait) == nil)
    }

    // MARK: - Cache entries

    @Test func entryFromBeforeTheChangeIsStale() {
        let store = PerformerImageRevisions()
        store.noteStored(cacheKey: cacheKey, url: portrait) // no revision yet: nothing kept
        store.bump(performerId: "42")
        #expect(!store.isCurrent(cacheKey: cacheKey, url: portrait))
        // Any host or width of the same performer is stale too.
        #expect(!store.isCurrent(cacheKey: "https://other/performer/42/image?width=1000",
                                 url: URL(string: "https://other/performer/42/image?width=1000")!))
        // Other performers are untouched.
        #expect(store.isCurrent(cacheKey: "https://stash.example/performer/7/image?width=200", url: otherPortrait))
    }

    @Test func entryStoredAfterTheChangeIsCurrentUntilTheNext() {
        let store = PerformerImageRevisions()
        store.bump(performerId: "42")
        store.noteStored(cacheKey: cacheKey, url: portrait)
        #expect(store.isCurrent(cacheKey: cacheKey, url: portrait))
        store.bump(performerId: "42")
        #expect(!store.isCurrent(cacheKey: cacheKey, url: portrait))
    }

    @Test func removedEntryIsNoLongerCurrent() {
        let store = PerformerImageRevisions()
        store.bump(performerId: "42")
        store.noteStored(cacheKey: cacheKey, url: portrait)
        store.noteRemoved(cacheKey: cacheKey)
        #expect(!store.isCurrent(cacheKey: cacheKey, url: portrait))
    }

    @Test func resetForgetsEverything() {
        let store = PerformerImageRevisions()
        store.bump(performerId: "42")
        store.reset()
        #expect(store.revision(for: portrait) == nil)
        #expect(store.isCurrent(cacheKey: cacheKey, url: portrait))
    }

    // MARK: - Request address

    @Test func bustedAddressKeepsWidthAndKeyAndCarriesTheRevision() throws {
        let store = PerformerImageRevisions()
        let revision = store.bump(performerId: "42")
        let busted = store.busted(portrait)
        let items = try #require(URLComponents(url: busted, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(busted.path == portrait.path)
        #expect(items.first { $0.name == "width" }?.value == "200")
        #expect(items.first { $0.name == "apikey" }?.value == "k")
        #expect(items.first { $0.name == "t" }?.value == "1700000000")
        #expect(items.filter { $0.name == "bust" }.map(\.value) == [String(revision)])
    }

    /// A performer without a picture: Stash's `image_path` is `…/image?t=…&default=true`, and with
    /// `default=true` Stash serves the silhouette whatever is stored. The fullscreen viewer and
    /// Feeds › Pics hold that address in their image's performers; after the change the request
    /// must drop it, or they reload the silhouette.
    @Test func bustedAddressDropsStashPlaceholderSwitch() throws {
        let store = PerformerImageRevisions()
        let placeholder = URL(string: "https://stash.example/performer/42/image?t=1700000000&default=true&width=200&apikey=k")!
        #expect(store.busted(placeholder) == placeholder) // untouched before a change
        let revision = store.bump(performerId: "42")
        let busted = store.busted(placeholder)
        let items = try #require(URLComponents(url: busted, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(!items.contains { $0.name == "default" })
        #expect(items.first { $0.name == "width" }?.value == "200")
        #expect(items.first { $0.name == "apikey" }?.value == "k")
        #expect(items.filter { $0.name == "bust" }.map(\.value) == [String(revision)])
    }

    @Test func placeholderOfOtherPerformersStays() {
        let store = PerformerImageRevisions()
        store.bump(performerId: "42")
        let other = URL(string: "https://stash.example/performer/7/image?t=1&default=true&width=200")!
        #expect(store.busted(other) == other)
    }

    @Test func bustedAddressReplacesAnOlderBust() throws {
        let store = PerformerImageRevisions()
        store.bump(performerId: "42")
        let once = store.busted(portrait)
        let revision = store.bump(performerId: "42")
        let twice = store.busted(once)
        let items = try #require(URLComponents(url: twice, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(items.filter { $0.name == "bust" }.map(\.value) == [String(revision)])
        #expect(twice != once)
    }
}
