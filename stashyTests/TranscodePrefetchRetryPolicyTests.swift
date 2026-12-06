//
//  TranscodePrefetchRetryPolicyTests.swift
//  stashyTests
//
//  Failure handling of the live caption prefetcher (`TranscodePrefetchRetryPolicy`,
//  `TranscodePrefetchFailureCounter`, `TranscodePrefetchBlocklist`), issue #22: a 400 on
//  `stream.mp4?…&resolution=LOW` must stop the prefetcher for the scene, server errors get a
//  bounded backoff.
//  Note: wire into the stashyTests target in Xcode if it is not already compiled.

import Foundation
import Testing
@testable import stashy

struct TranscodePrefetchRetryPolicyTests {

    private let policy = TranscodePrefetchRetryPolicy.default

    // MARK: - Permanent 4xx

    @Test func badRequestGivesUpPermanentlyOnFirstFailure() {
        let decision = policy.decide(.http(status: 400, retryAfter: nil), priorFailures: 0)
        #expect(decision == .giveUp(permanent: true))
    }

    @Test func badRequestNeverGetsASecondAttempt() {
        var counter = TranscodePrefetchFailureCounter()
        #expect(counter.record(.http(status: 400, retryAfter: nil)) == .giveUp(permanent: true))
        #expect(counter.consecutive == 1)
    }

    @Test func other4xxArePermanentExcept408And429() {
        for status in [401, 403, 404, 410, 415, 422] {
            #expect(TranscodePrefetchRetryPolicy.isPermanent(status: status), "status \(status)")
        }
        #expect(!TranscodePrefetchRetryPolicy.isPermanent(status: 408))
        #expect(!TranscodePrefetchRetryPolicy.isPermanent(status: 429))
        #expect(!TranscodePrefetchRetryPolicy.isPermanent(status: 500))
        #expect(!TranscodePrefetchRetryPolicy.isPermanent(status: 503))
    }

    // MARK: - 5xx / transport: bounded, growing backoff

    @Test func serverErrorRetriesTwiceWithGrowingBackoffThenStops() {
        var counter = TranscodePrefetchFailureCounter()
        let failure = TranscodePrefetchFailure.http(status: 500, retryAfter: nil)
        #expect(counter.record(failure) == .retry(after: 1))
        #expect(counter.record(failure) == .retry(after: 2))
        #expect(counter.record(failure) == .giveUp(permanent: false))
    }

    @Test func timeoutRetriesThreeTimesWithGrowingBackoffThenStops() {
        var counter = TranscodePrefetchFailureCounter()
        #expect(counter.record(.network) == .retry(after: 1))
        #expect(counter.record(.network) == .retry(after: 2))
        #expect(counter.record(.network) == .retry(after: 4))
        #expect(counter.record(.network) == .giveUp(permanent: false))
    }

    @Test func backoffIsCappedAndJittered() {
        let custom = TranscodePrefetchRetryPolicy(maxTransientRetries: 10, baseDelay: 1, maxDelay: 8)
        #expect(custom.decide(.network, priorFailures: 6) == .retry(after: 8))
        #expect(custom.decide(.network, priorFailures: 0, jitter: 1.2) == .retry(after: 1.2))
        #expect(custom.decide(.network, priorFailures: 0, jitter: 0.8) == .retry(after: 0.8))
    }

    @Test func classifiesErrors() {
        #expect(TranscodePrefetchFailure.classify(URLError(.timedOut)) == .network)
        #expect(TranscodePrefetchFailure.classify(URLError(.networkConnectionLost)) == .network)
        #expect(TranscodePrefetchFailure.classify(URLError(.cancelled)) == nil)
        #expect(TranscodePrefetchFailure.classify(CancellationError()) == nil)
        #expect(
            TranscodePrefetchFailure.classify(TranscodePrefetchHTTPError(status: 400, retryAfter: nil))
                == .http(status: 400, retryAfter: nil)
        )
        #expect(TranscodePrefetchFailure.classify(NSError(domain: "AVFoundationErrorDomain", code: -11800)) == .decodeFailed)
    }

    // MARK: - 429 / 503 with Retry-After

    @Test func tooManyRequestsWaitsForRetryAfter() {
        let decision = policy.decide(.http(status: 429, retryAfter: 7), priorFailures: 0)
        #expect(decision == .retry(after: 7))
    }

    @Test func serviceUnavailableWaitsForRetryAfter() {
        let decision = policy.decide(.http(status: 503, retryAfter: 5), priorFailures: 0)
        #expect(decision == .retry(after: 5))
    }

    @Test func retryAfterBeyondCapGivesUp() {
        let decision = policy.decide(.http(status: 429, retryAfter: 120), priorFailures: 0)
        #expect(decision == .giveUp(permanent: false))
    }

    @Test func retryAfterIsNeverShortenedByJitter() {
        let decision = policy.decide(.http(status: 503, retryAfter: 1), priorFailures: 0, jitter: 0.8)
        #expect(decision == .retry(after: 1))
    }

    @Test func parsesRetryAfterHeader() {
        #expect(TranscodePrefetchRetryPolicy.parseRetryAfter("12") == 12)
        #expect(TranscodePrefetchRetryPolicy.parseRetryAfter(" 3 ") == 3)
        #expect(TranscodePrefetchRetryPolicy.parseRetryAfter(nil) == nil)
        #expect(TranscodePrefetchRetryPolicy.parseRetryAfter("soon") == nil)
        #expect(TranscodePrefetchRetryPolicy.parseRetryAfter("-1") == nil)
        // 2026-12-06 17:00:00 UTC
        let now = Date(timeIntervalSince1970: 1_796_576_400)
        #expect(TranscodePrefetchRetryPolicy.parseRetryAfter("Sun, 06 Dec 2026 17:00:30 GMT", now: now) == 30)
        #expect(TranscodePrefetchRetryPolicy.parseRetryAfter("Sun, 06 Dec 2026 16:59:00 GMT", now: now) == 0)
    }

    // MARK: - Success resets

    @Test func successResetsTheCounter() {
        var counter = TranscodePrefetchFailureCounter()
        _ = counter.record(.network)
        _ = counter.record(.network)
        counter.recordSuccess()
        #expect(counter.consecutive == 0)
        #expect(counter.record(.network) == .retry(after: 1))
    }

    // MARK: - Negative cache per scene

    @Test func permanentBlockAppliesToThatSceneOnly() {
        let list = TranscodePrefetchBlocklist(cooldown: 300)
        let scene = TranscodePrefetchBlocklist.key(serverID: "server-a", sceneID: "42")
        let otherScene = TranscodePrefetchBlocklist.key(serverID: "server-a", sceneID: "43")
        let otherServer = TranscodePrefetchBlocklist.key(serverID: "server-b", sceneID: "42")
        list.block(scene, permanent: true)
        #expect(list.isBlocked(scene))
        #expect(list.isBlocked(scene, now: Date().addingTimeInterval(86_400 * 30)))
        #expect(!list.isBlocked(otherScene))
        #expect(!list.isBlocked(otherServer))
    }

    @Test func cooldownBlockExpires() {
        let list = TranscodePrefetchBlocklist(cooldown: 300)
        let key = TranscodePrefetchBlocklist.key(serverID: "s", sceneID: "1")
        let now = Date()
        list.block(key, permanent: false, now: now)
        #expect(list.isBlocked(key, now: now.addingTimeInterval(299)))
        #expect(!list.isBlocked(key, now: now.addingTimeInterval(301)))
    }

    @Test func cooldownNeverShortensAPermanentBlock() {
        let list = TranscodePrefetchBlocklist(cooldown: 300)
        let key = TranscodePrefetchBlocklist.key(serverID: "s", sceneID: "1")
        list.block(key, permanent: true)
        list.block(key, permanent: false)
        #expect(list.isBlocked(key, now: Date().addingTimeInterval(3_600)))
    }

    @Test func oneRequestInFlightPerScene() {
        let list = TranscodePrefetchBlocklist()
        let key = TranscodePrefetchBlocklist.key(serverID: "s", sceneID: "1")
        let other = TranscodePrefetchBlocklist.key(serverID: "s", sceneID: "2")
        #expect(list.beginRequest(key))
        #expect(!list.beginRequest(key))
        #expect(list.beginRequest(other))
        list.endRequest(key)
        #expect(list.beginRequest(key))
    }
}
