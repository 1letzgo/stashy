//
//  PlaybackSourcePolicyTests.swift
//  stashyTests
//
//  #22: fragmented-MP4 sniff, the Settings › Playback source mode and the transcode ladder.
//  Covers `stashy/Playback/PlaybackSourcePolicy.swift`, which depends on Foundation only.
//
//  Real files: set STASHY_FMP4_TESTDATA to a folder with the ffmpeg-made samples
//  (progressive.mp4, progressive-moov-at-end.mp4, test-fmp4.mp4, test-fmp4-nosidx.mp4);
//  without it those tests are skipped.
//

import Foundation
import Testing
@testable import stashy

// MARK: - Box builder

/// Builds ISO BMFF boxes for synthetic heads.
private enum Box {
    static func make(_ type: String, _ body: Data = Data()) -> Data {
        var data = Data()
        let size = UInt32(8 + body.count)
        data.append(contentsOf: withUnsafeBytes(of: size.bigEndian, Array.init))
        data.append(contentsOf: Array(type.utf8))
        data.append(body)
        return data
    }

    /// A box whose header claims `declaredSize` bytes while only the header is present.
    static func header(_ type: String, declaredSize: UInt32) -> Data {
        var data = Data()
        data.append(contentsOf: withUnsafeBytes(of: declaredSize.bigEndian, Array.init))
        data.append(contentsOf: Array(type.utf8))
        return data
    }

    /// A box header with a 64-bit size (`size == 1`), only the 16 header bytes present.
    static func largeHeader(_ type: String, size64: UInt64) -> Data {
        var data = Data([0, 0, 0, 1])
        data.append(contentsOf: Array(type.utf8))
        data.append(contentsOf: withUnsafeBytes(of: size64.bigEndian, Array.init))
        return data
    }

    static func ftyp(major: String, compatible: [String]) -> Data {
        var body = Data(major.utf8)
        body.append(contentsOf: [0, 0, 2, 0])  // minor version
        for brand in compatible { body.append(contentsOf: Array(brand.utf8)) }
        return make("ftyp", body)
    }
}

@Suite("Fragmented MP4 sniff")
struct FragmentedMP4SnifferTests {

    @Test func emptyMoovWithMvexIsFragmented() {
        let moov = Box.make("moov", Box.make("mvhd", Data(count: 100)) + Box.make("trak", Data(count: 400))
                                  + Box.make("mvex", Box.make("trex", Data(count: 24))))
        let head = Box.ftyp(major: "iso5", compatible: ["iso5", "iso6", "mp41"]) + moov
            + Box.header("sidx", declaredSize: 316)
        #expect(FragmentedMP4Sniffer.classify(head) == .fragmented)
        #expect(FragmentedMP4Sniffer.brands(head) == ["iso5", "iso5", "iso6", "mp41"])
    }

    @Test func fragmentBoxesAtTopLevelAreFragmented() {
        // A segment file (`styp` first) and a head whose first box after `ftyp` is a `sidx`.
        let styp = Box.make("styp", Data("msdh".utf8) + Data(count: 4)) + Box.header("sidx", declaredSize: 52)
        #expect(FragmentedMP4Sniffer.classify(styp) == .fragmented)
        let sidx = Box.ftyp(major: "dash", compatible: ["iso6"]) + Box.header("sidx", declaredSize: 52)
        #expect(FragmentedMP4Sniffer.classify(sidx) == .fragmented)
        let moof = Box.ftyp(major: "isom", compatible: ["isom"]) + Box.make("free") + Box.header("moof", declaredSize: 1396)
        #expect(FragmentedMP4Sniffer.classify(moof) == .fragmented)
    }

    @Test func faststartMoovWithSampleTablesIsProgressive() {
        let moov = Box.make("moov", Box.make("mvhd", Data(count: 100)) + Box.make("trak", Data(count: 20_000)))
        let head = Box.ftyp(major: "isom", compatible: ["isom", "iso2", "avc1", "mp41"]) + moov
            + Box.header("mdat", declaredSize: 36_000_000)
        #expect(FragmentedMP4Sniffer.classify(head) == .progressive)
    }

    @Test func largeMoovRunningPastTheHeadIsProgressive() {
        // 64 KB head of a long faststart file: the moov alone is megabytes.
        var head = Box.ftyp(major: "isom", compatible: ["isom"])
        head.append(Box.header("moov", declaredSize: 3_000_000))
        head.append(Box.make("mvhd", Data(count: 100)))
        head.append(Box.header("trak", declaredSize: 1_500_000))
        head.append(Data(count: FragmentedMP4Sniffer.headByteCount - head.count))
        #expect(FragmentedMP4Sniffer.classify(head) == .progressive)
    }

    @Test func mdatBeforeMoovIsProgressive() {
        let head = Box.ftyp(major: "isom", compatible: ["isom"]) + Box.make("free")
            + Box.header("mdat", declaredSize: 36_000_000) + Data(count: 1000)
        #expect(FragmentedMP4Sniffer.classify(head) == .progressive)
    }

    @Test func brandAloneDecidesNothing() {
        // iso5 brand but a regular moov: progressive.
        let moov = Box.make("moov", Box.make("mvhd", Data(count: 100)) + Box.make("trak", Data(count: 4000)))
        let head = Box.ftyp(major: "iso5", compatible: ["iso5"]) + moov
        #expect(FragmentedMP4Sniffer.classify(head) == .progressive)
    }

    @Test func emptyOrTruncatedDataIsUnknown() {
        #expect(FragmentedMP4Sniffer.classify(Data()) == .unknown)
        #expect(FragmentedMP4Sniffer.classify(Data([0, 0, 0])) == .unknown)
        let ftypOnly = Box.ftyp(major: "iso5", compatible: ["iso5"])
        #expect(FragmentedMP4Sniffer.classify(ftypOnly) == .unknown)
        // A small moov cut off in the middle: cannot tell yet.
        let cut = (Box.ftyp(major: "isom", compatible: ["isom"]) + Box.header("moov", declaredSize: 5000)
                   + Box.make("mvhd", Data(count: 100))).prefix(200)
        #expect(FragmentedMP4Sniffer.classify(Data(cut)) == .unknown)
    }

    @Test func otherContainersAreNotMP4() {
        // Matroska / WebM EBML header.
        let mkv = Data([0x1A, 0x45, 0xDF, 0xA3, 0x9F, 0x42, 0x86, 0x81, 0x01, 0x42, 0xF7, 0x81])
        #expect(FragmentedMP4Sniffer.classify(mkv) == .notMP4)
        // MPEG-TS sync bytes.
        var ts = Data(count: 376)
        ts[0] = 0x47
        ts[188] = 0x47
        #expect(FragmentedMP4Sniffer.classify(ts) == .notMP4)
        // An HTML error page.
        #expect(FragmentedMP4Sniffer.classify(Data("<html><body>404</body></html>".utf8)) == .notMP4)
    }

    @Test func smallMoovStartingLateInAFullHeadIsUndecided() {
        // Review N4: a 5 KB `moov` behind a large `free` box, cut off by the end of the head. Its
        // `mvex` may well follow; a full head alone does not make it progressive.
        var head = Box.ftyp(major: "isom", compatible: ["isom"])
        head.append(Box.make("free", Data(count: FragmentedMP4Sniffer.headByteCount - head.count - 300)))
        head.append(Box.header("moov", declaredSize: 5000))
        head.append(Box.make("mvhd", Data(count: 100)))
        head.append(Data(count: FragmentedMP4Sniffer.headByteCount - head.count))
        #expect(head.count == FragmentedMP4Sniffer.headByteCount)
        #expect(FragmentedMP4Sniffer.classify(head) == .unknown)
    }

    @Test func largeMoovStartingLateInAFullHeadIsStillProgressive() {
        var head = Box.ftyp(major: "isom", compatible: ["isom"])
        head.append(Box.make("free", Data(count: 40_000)))
        head.append(Box.header("moov", declaredSize: 2_000_000))
        head.append(Box.make("mvhd", Data(count: 100)))
        head.append(Box.header("trak", declaredSize: 1_000_000))
        head.append(Data(count: FragmentedMP4Sniffer.headByteCount - head.count))
        #expect(FragmentedMP4Sniffer.classify(head) == .progressive)
    }

    @Test func largeSizeBoxHeaderIsRead() {
        // `size == 1`: 64-bit size follows the type.
        var mdat = Data([0, 0, 0, 1])
        mdat.append(contentsOf: Array("mdat".utf8))
        mdat.append(contentsOf: withUnsafeBytes(of: UInt64(5_000_000_000).bigEndian, Array.init))
        let head = Box.ftyp(major: "isom", compatible: ["isom"]) + mdat
        #expect(FragmentedMP4Sniffer.classify(head) == .progressive)
    }
}

// MARK: - Real files (ffmpeg, see the report of #22)

@Suite("Fragmented MP4 sniff on ffmpeg files",
       .enabled(if: ProcessInfo.processInfo.environment["STASHY_FMP4_TESTDATA"] != nil))
struct FragmentedMP4SnifferFileTests {
    private func head(_ name: String) throws -> Data {
        let folder = ProcessInfo.processInfo.environment["STASHY_FMP4_TESTDATA"] ?? ""
        let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: folder).appendingPathComponent(name))
        defer { try? handle.close() }
        return try handle.read(upToCount: FragmentedMP4Sniffer.headByteCount) ?? Data()
    }

    @Test func dashFragmentedFileIsFragmented() throws {
        let data = try head("test-fmp4.mp4")
        #expect(FragmentedMP4Sniffer.brands(data)?.first == "iso5")
        #expect(FragmentedMP4Sniffer.classify(data) == .fragmented)
    }

    @Test func fragmentedFileWithoutSidxIsFragmented() throws {
        #expect(FragmentedMP4Sniffer.classify(try head("test-fmp4-nosidx.mp4")) == .fragmented)
    }

    @Test func faststartFileIsProgressive() throws {
        #expect(FragmentedMP4Sniffer.classify(try head("progressive.mp4")) == .progressive)
    }

    @Test func moovAtEndFileIsProgressive() throws {
        #expect(FragmentedMP4Sniffer.classify(try head("progressive-moov-at-end.mp4")) == .progressive)
    }

    @Test func headsCutShortStayUndecidedOrRight() throws {
        // Every prefix of the fragmented head either says "fragmented" or "unknown", never
        // "progressive"; and the other way round for the progressive file.
        let fragmented = try head("test-fmp4.mp4")
        let progressive = try head("progressive.mp4")
        for length in stride(from: 0, through: 4096, by: 7) {
            let f = FragmentedMP4Sniffer.classify(fragmented.prefix(length))
            #expect(f == .fragmented || f == .unknown, "fragmented prefix \(length) → \(f)")
            let p = FragmentedMP4Sniffer.classify(progressive.prefix(length))
            #expect(p == .progressive || p == .unknown, "progressive prefix \(length) → \(p)")
        }
    }
}

// MARK: - Source mode and ladder

@Suite("Playback source plan")
struct PlaybackSourcePlanTests {
    private let base = "http://stash.local:9999"
    private var ladder: [URL] { PlaybackSourcePlan.transcodeFallbackURLs(baseURL: base, sceneID: "42") }

    @Test func ladderIsHLSThenMP4WithoutResolution() {
        let urls = ladder
        #expect(urls.map(\.absoluteString) == [
            "http://stash.local:9999/scene/42/stream.m3u8",
            "http://stash.local:9999/scene/42/stream.mp4"
        ])
        #expect(PlaybackSourcePlan.isHLS(urls[0]))
        #expect(!PlaybackSourcePlan.isHLS(urls[1]))
        #expect(urls.allSatisfy { !$0.absoluteString.contains("resolution") })
    }

    @Test func trailingSlashInBaseIsDropped() {
        let urls = PlaybackSourcePlan.transcodeFallbackURLs(baseURL: base + "/", sceneID: "7")
        #expect(urls.first?.absoluteString == "http://stash.local:9999/scene/7/stream.m3u8")
    }

    @Test func automaticStartsFragmentedOnHLSAndEverythingElseOnTheOriginal() {
        #expect(PlaybackSourcePlan.startRung(mode: .automatic, layout: .fragmented, fallbackSources: ladder) == 0)
        for layout: MP4ContainerLayout? in [.progressive, .notMP4, .unknown, .unreachable, .rejected, nil] {
            #expect(PlaybackSourcePlan.startRung(mode: .automatic, layout: layout, fallbackSources: ladder) == -1)
        }
        #expect(PlaybackSourcePlan.needsContainerSniff(mode: .automatic))
    }

    @Test func directAlwaysStartsOnTheOriginal() {
        #expect(PlaybackSourcePlan.startRung(mode: .direct, layout: .fragmented, fallbackSources: ladder) == -1)
        #expect(!PlaybackSourcePlan.needsContainerSniff(mode: .direct))
    }

    @Test func hlsAlwaysStartsOnHLS() {
        #expect(PlaybackSourcePlan.startRung(mode: .hls, layout: nil, fallbackSources: ladder) == 0)
        #expect(PlaybackSourcePlan.startRung(mode: .hls, layout: .progressive, fallbackSources: ladder) == 0)
        #expect(!PlaybackSourcePlan.needsContainerSniff(mode: .hls))
    }

    @Test func withoutALadderTheOriginalAlwaysPlays() {
        // Local downloads, markers, clips and previews have no ladder.
        for mode in PlaybackSourceMode.allCases {
            #expect(PlaybackSourcePlan.startRung(mode: mode, layout: .fragmented, fallbackSources: []) == -1)
        }
        // A ladder without HLS never starts on the progressive transcode.
        let mp4Only = [URL(string: "\(base)/scene/42/stream.mp4")!]
        #expect(PlaybackSourcePlan.startRung(mode: .hls, layout: .fragmented, fallbackSources: mp4Only) == -1)
    }

    @Test func startQueryIsAddedReplacedAndKeepsTheApiKey() {
        let signed = URL(string: "\(base)/scene/42/stream.mp4?apikey=secret")!
        let shifted = PlaybackSourcePlan.appendingStartQuery(seconds: 754.5, to: signed)
        let items = URLComponents(url: shifted, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items.first { $0.name == "apikey" }?.value == "secret")
        #expect(items.first { $0.name == "start" }?.value == "754.500")
        #expect(!shifted.absoluteString.contains("resolution"))

        let again = PlaybackSourcePlan.appendingStartQuery(seconds: -3, to: shifted)
        let againItems = URLComponents(url: again, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(againItems.filter { $0.name == "start" }.map(\.value) == ["0.000"])
    }

    @Test func storedModeDefaultsToAutomatic() throws {
        let suite = "PlaybackSourcePlanTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(PlaybackSourceMode.stored(in: defaults) == .automatic)
        defaults.set("hls", forKey: PlaybackSourceMode.storageKey)
        #expect(PlaybackSourceMode.stored(in: defaults) == .hls)
        defaults.set("direct", forKey: PlaybackSourceMode.storageKey)
        #expect(PlaybackSourceMode.stored(in: defaults) == .direct)
        defaults.set("bogus", forKey: PlaybackSourceMode.storageKey)
        #expect(PlaybackSourceMode.stored(in: defaults) == .automatic)
    }
}

// MARK: - Hostile sizes (review M1)

@Suite("Fragmented MP4 sniff: sizes near Int.max")
struct FragmentedMP4SnifferOverflowTests {
    private let ftyp = Box.ftyp(major: "isom", compatible: ["isom"])

    @Test func topLevelBoxOfIntMaxDoesNotOverflow() {
        // A `free` box (skipped, so the walk moves on) whose 64-bit size is Int.max.
        let head = ftyp + Box.largeHeader("free", size64: UInt64(Int.max)) + Data(count: 64)
        #expect(FragmentedMP4Sniffer.classify(head) == .unknown)
    }

    @Test func topLevelBoxJustBelowIntMaxAtAnOffsetDoesNotOverflow() {
        let head = ftyp + Box.make("free", Data(count: 40))
            + Box.largeHeader("skip", size64: UInt64(Int.max) - 3) + Data(count: 64)
        #expect(FragmentedMP4Sniffer.classify(head) == .unknown)
    }

    @Test func sizesAboveIntMaxAreRejected() {
        let head = ftyp + Box.largeHeader("free", size64: UInt64.max) + Data(count: 64)
        #expect(FragmentedMP4Sniffer.classify(head) == .unknown)
    }

    @Test func moovOfIntMaxIsReadAsFarAsTheHeadGoes() {
        let body = Box.make("mvhd", Data(count: 100)) + Box.make("mvex", Box.make("trex", Data(count: 24)))
        let fragmented = ftyp + Box.largeHeader("moov", size64: UInt64(Int.max)) + body
        #expect(FragmentedMP4Sniffer.classify(fragmented) == .fragmented)
        let plain = ftyp + Box.largeHeader("moov", size64: UInt64(Int.max)) + Box.make("mvhd", Data(count: 100))
        #expect(FragmentedMP4Sniffer.classify(plain) == .unknown)
    }

    @Test func moovChildOfIntMaxDoesNotOverflow() {
        let children = Box.make("mvhd", Data(count: 100))
            + Box.largeHeader("trak", size64: UInt64(Int.max))
            + Box.make("mvex", Box.make("trex", Data(count: 24)))
        let moov = Box.make("moov", children)
        // The `mvex` behind a broken child cannot be reached; no crash, no fragmented verdict.
        #expect(FragmentedMP4Sniffer.classify(ftyp + moov) == .progressive)
    }

    @Test func maximal32BitSizesDoNotOverflow() {
        let head = ftyp + Box.header("free", declaredSize: .max) + Data(count: 64)
        #expect(FragmentedMP4Sniffer.classify(head) == .unknown)
        let moov = ftyp + Box.header("moov", declaredSize: .max) + Box.header("trak", declaredSize: .max)
        #expect(FragmentedMP4Sniffer.classify(moov) == .unknown)
    }

    @Test func randomHeadsNeverCrash() {
        var generator = SystemRandomNumberGenerator()
        let types = ["free", "moov", "skip", "trak", "mvex", "uuid"]
        for _ in 0..<2_000 {
            var head = ftyp
            for _ in 0..<Int.random(in: 1...6, using: &generator) {
                let type = types.randomElement(using: &generator)!
                if Bool.random(using: &generator) {
                    head += Box.largeHeader(type, size64: UInt64.random(in: 0...UInt64.max, using: &generator))
                } else {
                    head += Box.header(type, declaredSize: UInt32.random(in: 0...UInt32.max, using: &generator))
                }
                let tail = (0..<Int.random(in: 0...40, using: &generator)).map { _ in
                    UInt8.random(in: 0...255, using: &generator)
                }
                head += Data(tail)
            }
            _ = FragmentedMP4Sniffer.classify(head)
            _ = FragmentedMP4Sniffer.brands(head)
        }
    }
}

// MARK: - Sniff request and response (review M11)

@Suite("Container sniff request")
struct ContainerSniffRequestTests {
    private let url = URL(string: "https://stash.example.com/scene/42/stream?apikey=k")!

    @Test func asksForTheHeadWithTheServerHeaders() {
        let request = ContainerSniffRequest.make(
            url: url,
            headers: ["ApiKey": "secret", "X-Proxy-Auth": "token"],
            timeout: 3
        )
        #expect(request.url == url)
        #expect(request.timeoutInterval == 3)
        #expect(request.value(forHTTPHeaderField: "Range") == "bytes=0-65535")
        #expect(request.value(forHTTPHeaderField: "ApiKey") == "secret")
        #expect(request.value(forHTTPHeaderField: "X-Proxy-Auth") == "token")
    }

    @Test func noConfiguredHeaderWidensTheRange() {
        let request = ContainerSniffRequest.make(url: url, headers: ["Range": "bytes=0-"], timeout: 3)
        #expect(request.value(forHTTPHeaderField: "Range") == "bytes=0-65535")
    }

    @Test func partialAndFullResponsesCarryTheHead() {
        #expect(ContainerSniffRequest.accepts(status: 206))
        #expect(ContainerSniffRequest.accepts(status: 200))  // Range ignored
        #expect(ContainerSniffRequest.accepts(status: nil))
    }

    @Test func errorResponsesAreNotClassified() {
        for status in [301, 401, 403, 404, 416, 500, 502, 503] {
            #expect(!ContainerSniffRequest.accepts(status: status), "status \(status)")
        }
    }

    @Test func aWholeFileIsCutAtTheHead() {
        // A server that ignores Range sends the whole file: only the head is kept.
        var head = HeadAccumulator(limit: FragmentedMP4Sniffer.headByteCount)
        let chunk = [UInt8](repeating: 0xAB, count: 4096)
        var chunks = 0
        while !head.isFull {
            head.append(chunk)
            chunks += 1
        }
        head.append(chunk)  // more after full is ignored
        #expect(head.data.count == FragmentedMP4Sniffer.headByteCount)
        #expect(chunks == FragmentedMP4Sniffer.headByteCount / 4096)
    }

    @Test func aShortResponseIsKeptWhole() {
        var head = HeadAccumulator(limit: 100)
        head.append([1, 2, 3])
        head.append([])
        head.append(Array(repeating: 9, count: 200))
        #expect(head.data.count == 100)
        #expect(Array(head.data.prefix(3)) == [1, 2, 3])
        var small = HeadAccumulator(limit: 100)
        small.append([1, 2, 3])
        #expect(!small.isFull)
        #expect(small.data == Data([1, 2, 3]))
    }

    @Test func aFragmentedHeadInsideAWholeFileIsStillRecognised() {
        let moov = Box.make("moov", Box.make("mvhd", Data(count: 100))
                                  + Box.make("mvex", Box.make("trex", Data(count: 24))))
        let file = Box.ftyp(major: "iso5", compatible: ["iso5"]) + moov + Box.header("moof", declaredSize: 1400)
            + Data(count: 300_000)
        var head = HeadAccumulator(limit: FragmentedMP4Sniffer.headByteCount)
        let bytes = [UInt8](file)
        var offset = 0
        while offset < bytes.count, !head.isFull {
            head.append(Array(bytes[offset..<min(bytes.count, offset + 4096)]))
            offset += 4096
        }
        #expect(FragmentedMP4Sniffer.classify(head.data) == .fragmented)
    }
}

// MARK: - Sniff verdict cache (review M6)

@Suite("Container sniff cache")
struct ContainerSniffCacheTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func conclusiveVerdictsLiveForHours() {
        var cache = ContainerSniffCache<String>(capacity: 8, conclusiveLifetime: 3600, inconclusiveLifetime: 60)
        cache.store(.fragmented, for: "a", now: t0)
        #expect(cache.layout(for: "a", now: t0.addingTimeInterval(3599)) == .fragmented)
        #expect(cache.layout(for: "a", now: t0.addingTimeInterval(3601)) == nil)
        #expect(cache.entries.isEmpty)
    }

    @Test func unknownIsKeptBrieflySoRowsDoNotSniffAgain() {
        var cache = ContainerSniffCache<String>(capacity: 8, conclusiveLifetime: 3600, inconclusiveLifetime: 60)
        cache.store(.unknown, for: "u", now: t0)
        #expect(cache.layout(for: "u", now: t0.addingTimeInterval(59)) == .unknown)
        #expect(cache.layout(for: "u", now: t0.addingTimeInterval(61)) == nil)
    }

    @Test func growthIsBoundedByLeastRecentUse() {
        var cache = ContainerSniffCache<Int>(capacity: 3, conclusiveLifetime: 3600, inconclusiveLifetime: 60)
        cache.store(.progressive, for: 1, now: t0)
        cache.store(.progressive, for: 2, now: t0.addingTimeInterval(1))
        cache.store(.progressive, for: 3, now: t0.addingTimeInterval(2))
        _ = cache.layout(for: 1, now: t0.addingTimeInterval(3))  // 1 used again: 2 is now the oldest
        cache.store(.fragmented, for: 4, now: t0.addingTimeInterval(4))
        #expect(cache.entries.count == 3)
        #expect(cache.entries[2] == nil)
        #expect(cache.layout(for: 1, now: t0.addingTimeInterval(5)) == .progressive)
        #expect(cache.layout(for: 4, now: t0.addingTimeInterval(5)) == .fragmented)
    }

    @Test func expiredEntriesGoFirst() {
        var cache = ContainerSniffCache<Int>(capacity: 2, conclusiveLifetime: 3600, inconclusiveLifetime: 60)
        cache.store(.progressive, for: 1, now: t0)
        cache.store(.unknown, for: 2, now: t0.addingTimeInterval(1))   // expires at +61
        cache.store(.notMP4, for: 3, now: t0.addingTimeInterval(100))  // 2 expired: dropped, 1 stays
        #expect(cache.entries.count == 2)
        #expect(cache.entries[1] != nil)
        #expect(cache.entries[2] == nil)
    }

    // Review N2: a failed read is no verdict about the file.

    @Test func aFailedReadIsKeptForAMinuteOnly() {
        var cache = ContainerSniffCache<String>(capacity: 8, conclusiveLifetime: 3600,
                                                inconclusiveLifetime: 600, failedReadLifetime: 60)
        cache.store(.unreachable, for: "t", now: t0)
        cache.store(.rejected, for: "r", now: t0)
        cache.store(.unknown, for: "u", now: t0)
        #expect(cache.layout(for: "t", now: t0.addingTimeInterval(59)) == .unreachable)
        #expect(cache.layout(for: "r", now: t0.addingTimeInterval(59)) == .rejected)
        #expect(cache.layout(for: "t", now: t0.addingTimeInterval(61)) == nil)
        #expect(cache.layout(for: "r", now: t0.addingTimeInterval(61)) == nil)
        // A head that was read and tells nothing keeps its ten minutes.
        #expect(cache.layout(for: "u", now: t0.addingTimeInterval(61)) == .unknown)
    }

    @Test func theDefaultsKeepAFailedReadFarShorterThanUnknown() {
        let cache = ContainerSniffCache<String>()
        #expect(cache.lifetime(of: .unreachable) == 60)
        #expect(cache.lifetime(of: .rejected) == 60)
        #expect(cache.lifetime(of: .unknown) == 600)
        #expect(cache.lifetime(of: .fragmented) == 6 * 3600)
    }

    @Test func aLateVerdictIsNotOverwrittenByTheFailedRead() {
        // The background read stored the real verdict before the caller's `.unreachable` arrived.
        var cache = ContainerSniffCache<String>(capacity: 8, conclusiveLifetime: 3600, inconclusiveLifetime: 600)
        cache.store(.fragmented, for: "a", now: t0)
        cache.store(.unreachable, for: "a", now: t0.addingTimeInterval(1))
        #expect(cache.layout(for: "a", now: t0.addingTimeInterval(2)) == .fragmented)
        cache.store(.unknown, for: "b", now: t0)
        cache.store(.rejected, for: "b", now: t0.addingTimeInterval(1))
        #expect(cache.layout(for: "b", now: t0.addingTimeInterval(2)) == .unknown)
    }

    @Test func aLateVerdictReplacesTheFailedRead() {
        var cache = ContainerSniffCache<String>(capacity: 8, conclusiveLifetime: 3600, inconclusiveLifetime: 600)
        cache.store(.unreachable, for: "a", now: t0)
        cache.store(.progressive, for: "a", now: t0.addingTimeInterval(5))
        #expect(cache.layout(for: "a", now: t0.addingTimeInterval(120)) == .progressive)
        // A newer failure replaces an older failure, and an expired verdict is no obstacle.
        cache.store(.unreachable, for: "c", now: t0)
        cache.store(.rejected, for: "c", now: t0.addingTimeInterval(1))
        #expect(cache.layout(for: "c", now: t0.addingTimeInterval(2)) == .rejected)
        cache.store(.fragmented, for: "d", now: t0)
        cache.store(.unreachable, for: "d", now: t0.addingTimeInterval(3601))
        #expect(cache.layout(for: "d", now: t0.addingTimeInterval(3602)) == .unreachable)
    }

    @Test func aServerConfigChangeDropsOnlyWhatMayChange() {
        // Review N6: after a corrected API key the head is read again at once.
        var cache = ContainerSniffCache<String>(capacity: 8, conclusiveLifetime: 3600, inconclusiveLifetime: 600)
        cache.store(.rejected, for: "r", now: t0)
        cache.store(.unreachable, for: "t", now: t0)
        cache.store(.unknown, for: "u", now: t0)
        cache.store(.fragmented, for: "f", now: t0)
        cache.store(.progressive, for: "p", now: t0)
        cache.removeInconclusive()
        #expect(Set(cache.entries.keys) == ["f", "p"])
    }

    @Test func verdictClasses() {
        for layout: MP4ContainerLayout in [.fragmented, .progressive, .notMP4] {
            #expect(layout.isConclusive && !layout.isReadFailure)
        }
        #expect(!MP4ContainerLayout.unknown.isConclusive && !MP4ContainerLayout.unknown.isReadFailure)
        for layout: MP4ContainerLayout in [.unreachable, .rejected] {
            #expect(!layout.isConclusive && layout.isReadFailure)
        }
    }

    @Test func readErrorsMapToTheirVerdict() {
        #expect(ContainerSniffRequest.failureLayout(for: ContainerSniffHTTPError(status: 401)) == .rejected)
        #expect(ContainerSniffRequest.failureLayout(for: ContainerSniffHTTPError(status: 503)) == .rejected)
        #expect(ContainerSniffRequest.failureLayout(for: URLError(.timedOut)) == .unreachable)
        #expect(ContainerSniffRequest.failureLayout(for: URLError(.networkConnectionLost)) == .unreachable)
        #expect(ContainerSniffRequest.failureLayout(for: URLError(.cancelled)) == .unreachable)
        #expect(ContainerSniffRequest.failureLayout(for: CancellationError()) == .unreachable)
    }

    @Test func manyFeedsRowsNeverExceedTheCapacity() {
        var cache = ContainerSniffCache<Int>(capacity: 256)
        for i in 0..<5_000 {
            cache.store(i % 3 == 0 ? .unknown : .progressive, for: i, now: t0.addingTimeInterval(Double(i)))
        }
        #expect(cache.entries.count == 256)
    }
}

// MARK: - Load-hang watchdog (review M4) and rung switch gate (review M5)

@Suite("Load-hang watchdog deadline")
struct LoadHangWatchdogPolicyTests {
    @Test func aKnownRegularOriginalGetsTheLongDeadline() {
        #expect(LoadHangWatchdogPolicy.seconds(isOriginal: true, layout: .progressive) == 60)
        #expect(LoadHangWatchdogPolicy.seconds(isOriginal: true, layout: .notMP4) == 60)
    }

    @Test func theHangClassAndUnknownKeepTwentyFiveSeconds() {
        #expect(LoadHangWatchdogPolicy.seconds(isOriginal: true, layout: .fragmented) == 25)
        #expect(LoadHangWatchdogPolicy.seconds(isOriginal: true, layout: .unknown) == 25)
        #expect(LoadHangWatchdogPolicy.seconds(isOriginal: true, layout: nil) == 25)
    }

    @Test func aSniffThatTimedOutGetsTheSlowNetworkDeadline() {
        // Review N2c: the link was too slow for the head read itself.
        #expect(LoadHangWatchdogPolicy.seconds(isOriginal: true, layout: .unreachable) == 60)
    }

    @Test func aSniffTheServerRejectedKeepsTwentyFiveSeconds() {
        #expect(LoadHangWatchdogPolicy.seconds(isOriginal: true, layout: .rejected) == 25)
    }

    @Test func transcodeRungsKeepTwentyFiveSeconds() {
        for layout: MP4ContainerLayout? in [.progressive, .fragmented, .notMP4, .unknown, .unreachable, .rejected, nil] {
            #expect(LoadHangWatchdogPolicy.seconds(isOriginal: false, layout: layout) == 25)
        }
    }

    @Test func theLongDeadlineIsStillBounded() {
        #expect(LoadHangWatchdogPolicy.knownRegularSeconds > LoadHangWatchdogPolicy.standardSeconds)
        #expect(LoadHangWatchdogPolicy.knownRegularSeconds <= 90)
    }
}

@Suite("Rung switch gate")
struct FallbackSwitchGateTests {
    // Results are bound to locals first: `#expect` cannot call a mutating method itself.

    @Test func oneSwitchAtATime() throws {
        var gate = FallbackSwitchGate()
        let begun = gate.begin()
        let first = try #require(begun)
        let second = gate.begin()  // engine error + playback error + load throw of the same rung
        #expect(second == nil)
        let finished = gate.finish(first)
        #expect(finished)
        let open = gate.isInFlight
        #expect(!open)
        let next = gate.begin()
        #expect(next != nil)
    }

    @Test func aHangingSwitchIsSupersededAndCannotReportLate() throws {
        // Original → HLS switch hangs; its watchdog moves on to the MP4 rung.
        var gate = FallbackSwitchGate()
        let hlsSwitch = gate.begin()
        let toHLS = try #require(hlsSwitch)
        let mp4Switch = gate.begin(supersedingHang: true)
        let toMP4 = try #require(mp4Switch)
        #expect(toMP4 != toHLS)
        // The HLS switch returns late: it must neither open the gate nor report HLS.
        let lateHLS = gate.finish(toHLS)
        #expect(!lateHLS)
        let stillRunning = gate.isInFlight
        #expect(stillRunning)
        // So no third switch can start while the MP4 switch runs.
        let third = gate.begin()
        #expect(third == nil)
        let mp4Done = gate.finish(toMP4)
        #expect(mp4Done)
        let open = gate.isInFlight
        #expect(!open)
    }

    @Test func aResetDropsEveryRunningSwitch() throws {
        var gate = FallbackSwitchGate()
        let oldSwitch = gate.begin()
        let old = try #require(oldSwitch)
        gate.reset()  // new host load or stop
        let afterReset = gate.isInFlight
        #expect(!afterReset)
        let newSwitch = gate.begin()
        let new = try #require(newSwitch)
        let oldDone = gate.finish(old)
        #expect(!oldDone)
        let running = gate.isInFlight
        #expect(running)
        let newDone = gate.finish(new)
        #expect(newDone)
    }

    @Test func aHangWatchdogWithoutASwitchStartsOne() throws {
        var gate = FallbackSwitchGate()
        let begun = gate.begin(supersedingHang: true)
        let id = try #require(begun)
        let done = gate.finish(id)
        #expect(done)
    }

    // MARK: Review N3: how a switch ends

    @Test func aSwitchThatLoadedReportsItsRung() throws {
        var gate = FallbackSwitchGate()
        let begun = gate.begin()
        let id = try #require(begun)
        let completion = gate.complete(id, outcome: .loaded)
        #expect(completion == .reportRung)
        let open = gate.isInFlight
        #expect(!open)
    }

    @Test func aSwitchWhoseLoadThrewMovesOnWithoutABadge() throws {
        // Original → HLS; the HLS load throws (Stash 500). Its own `load threw` trigger met the
        // closed gate of this switch, so the switch itself must move on to stream.mp4.
        var gate = FallbackSwitchGate()
        let begun = gate.begin()
        let toHLS = try #require(begun)
        let blockedTrigger = gate.begin()  // the load-threw escalation inside the switch
        #expect(blockedTrigger == nil)
        let completion = gate.complete(toHLS, outcome: .failed)
        #expect(completion == .moveOn)
        // The gate is open, so the next rung can start right away.
        let next = gate.begin()
        #expect(next != nil)
    }

    @Test func aSwitchOvertakenByAnotherLoadReportsNothingButOpensTheGate() throws {
        // A reload of the same source / a host load with the same URL / a loop overtook the
        // switch without resetting the gate: no stale badge, and the ladder is not stuck.
        var gate = FallbackSwitchGate()
        let begun = gate.begin()
        let id = try #require(begun)
        let completion = gate.complete(id, outcome: .superseded)
        #expect(completion == FallbackSwitchGate.Completion.none)
        let open = gate.isInFlight
        #expect(!open)
        let next = gate.begin()
        #expect(next != nil)
    }

    @Test func aSupersededSwitchStaysQuietWhateverItsOutcome() throws {
        // M5 still holds: the watchdog superseded the hanging HLS switch with the MP4 switch.
        for outcome: RungLoadOutcome in [.loaded, .failed, .superseded] {
            var gate = FallbackSwitchGate()
            let hlsSwitch = gate.begin()
            let toHLS = try #require(hlsSwitch)
            let mp4Switch = gate.begin(supersedingHang: true)
            let toMP4 = try #require(mp4Switch)
            let late = gate.complete(toHLS, outcome: outcome)
            #expect(late == FallbackSwitchGate.Completion.none)
            let running = gate.isInFlight
            #expect(running)  // the MP4 switch keeps the gate
            let mp4Done = gate.complete(toMP4, outcome: .loaded)
            #expect(mp4Done == .reportRung)
        }
    }

    @Test func aResetSwitchStaysQuietWhateverItsOutcome() throws {
        for outcome: RungLoadOutcome in [.loaded, .failed, .superseded] {
            var gate = FallbackSwitchGate()
            let begun = gate.begin()
            let id = try #require(begun)
            gate.reset()  // new host load or stop
            let completion = gate.complete(id, outcome: outcome)
            #expect(completion == FallbackSwitchGate.Completion.none)
        }
    }

    @Test func aFailedSwitchDoesNotOpenTheGateOfANewerSwitch() throws {
        var gate = FallbackSwitchGate()
        let firstSwitch = gate.begin()
        let first = try #require(firstSwitch)
        gate.reset()
        let secondSwitch = gate.begin()
        let second = try #require(secondSwitch)
        let late = gate.complete(first, outcome: .failed)
        #expect(late == FallbackSwitchGate.Completion.none)
        let running = gate.isInFlight
        #expect(running)
        let done = gate.complete(second, outcome: .failed)
        #expect(done == .moveOn)
    }

    // MARK: Review N11: the last rung

    @Test func theLastRungLoadedShowsNoBadgeAndKeepsWatching() throws {
        // HLS → stream.mp4; the mp4 load returns. AetherEngine's `load` comes back before the
        // first frame, so a healthy load is left to the first-frame watchdog, without a badge.
        var gate = FallbackSwitchGate()
        let begun = gate.begin()
        let toMP4 = try #require(begun)
        let completion = gate.complete(toMP4, outcome: .loaded, isLastRung: true)
        #expect(completion == .keepWatching)
        let open = gate.isInFlight
        #expect(!open)
    }

    @Test func theLastRungFailedGivesUpAtOnceWithoutABadge() throws {
        var gate = FallbackSwitchGate()
        let begun = gate.begin()
        let toMP4 = try #require(begun)
        let blockedTrigger = gate.begin()  // the mp4 load's own error trigger inside the switch
        #expect(blockedTrigger == nil)
        let completion = gate.complete(toMP4, outcome: .failed, isLastRung: true)
        #expect(completion == .giveUp)
        let open = gate.isInFlight
        #expect(!open)
    }

    @Test func aSupersededOrResetLastRungStaysQuiet() throws {
        var gate = FallbackSwitchGate()
        let begun = gate.begin()
        let id = try #require(begun)
        let superseded = gate.complete(id, outcome: .superseded, isLastRung: true)
        #expect(superseded == FallbackSwitchGate.Completion.none)
        for outcome: RungLoadOutcome in [.loaded, .failed, .superseded] {
            var resetGate = FallbackSwitchGate()
            let started = resetGate.begin()
            let switchID = try #require(started)
            resetGate.reset()
            let late = resetGate.complete(switchID, outcome: outcome, isLastRung: true)
            #expect(late == FallbackSwitchGate.Completion.none)
        }
    }

    @Test func middleRungsKeepTheirBadgeAndMoveOn() throws {
        var gate = FallbackSwitchGate()
        let firstSwitch = gate.begin()
        let first = try #require(firstSwitch)
        let loaded = gate.complete(first, outcome: .loaded, isLastRung: false)
        #expect(loaded == .reportRung)
        let secondSwitch = gate.begin()
        let second = try #require(secondSwitch)
        let failed = gate.complete(second, outcome: .failed, isLastRung: false)
        #expect(failed == .moveOn)
    }
}

// MARK: - Review N1: watchdogs on the last rung

@Suite("Ladder watchdog expiry")
struct LadderWatchdogPolicyTests {
    @Test func theOriginalAndMiddleRungsMoveOn() {
        // Ladder [HLS, stream.mp4]: original = -1, HLS = 0.
        #expect(LadderWatchdogPolicy.expiry(isFileURL: false, rung: -1, rungCount: 2) == .nextRung)
        #expect(LadderWatchdogPolicy.expiry(isFileURL: false, rung: 0, rungCount: 2) == .nextRung)
    }

    @Test func theLastRungGivesUpInsteadOfWaitingForever() {
        #expect(LadderWatchdogPolicy.expiry(isFileURL: false, rung: 1, rungCount: 2) == .giveUp)
        // A one-rung ladder: the original moves on, the only fallback gives up.
        #expect(LadderWatchdogPolicy.expiry(isFileURL: false, rung: -1, rungCount: 1) == .nextRung)
        #expect(LadderWatchdogPolicy.expiry(isFileURL: false, rung: 0, rungCount: 1) == .giveUp)
    }

    @Test func noLadderOrALocalFileArmsNothing() {
        // Downloads, markers, clips, previews: no ladder, unchanged behaviour.
        #expect(LadderWatchdogPolicy.expiry(isFileURL: false, rung: -1, rungCount: 0) == .notArmed)
        #expect(LadderWatchdogPolicy.expiry(isFileURL: true, rung: -1, rungCount: 2) == .notArmed)
        #expect(LadderWatchdogPolicy.expiry(isFileURL: true, rung: 1, rungCount: 2) == .notArmed)
    }

    // MARK: Review N11: a failure on the last rung after its load came back

    @Test func aFailureOnTheLastRungBeforeAPictureGivesUp() {
        #expect(LadderWatchdogPolicy.failureGivesUp(isFileURL: false, rung: 1, rungCount: 2, hasFirstFrame: false))
        #expect(LadderWatchdogPolicy.failureGivesUp(isFileURL: false, rung: 0, rungCount: 1, hasFirstFrame: false))
    }

    @Test func aFailureAfterThePictureKeepsTheEnginesMessage() {
        #expect(!LadderWatchdogPolicy.failureGivesUp(isFileURL: false, rung: 1, rungCount: 2, hasFirstFrame: true))
    }

    @Test func aFailureOnAnEarlierRungOrWithoutALadderDoesNotGiveUp() {
        #expect(!LadderWatchdogPolicy.failureGivesUp(isFileURL: false, rung: -1, rungCount: 2, hasFirstFrame: false))
        #expect(!LadderWatchdogPolicy.failureGivesUp(isFileURL: false, rung: 0, rungCount: 2, hasFirstFrame: false))
        #expect(!LadderWatchdogPolicy.failureGivesUp(isFileURL: false, rung: -1, rungCount: 0, hasFirstFrame: false))
        #expect(!LadderWatchdogPolicy.failureGivesUp(isFileURL: true, rung: 1, rungCount: 2, hasFirstFrame: false))
    }
}

// MARK: - Hardware AV1 without a picture (Apple TV, AE#1144)

@Suite("Hardware AV1 without a picture")
struct HardwareAV1PolicyTests {
    @Test func onlyTheHardwareAV1DecoderIsWatched() {
        #expect(HardwareAV1Policy.isHardwareAV1(decoder: "VideoToolbox AV1 (HW)"))
        #expect(!HardwareAV1Policy.isHardwareAV1(decoder: "dav1d AV1 (SW)"))
        #expect(!HardwareAV1Policy.isHardwareAV1(decoder: "VideoToolbox HEVC (HW)"))
        #expect(!HardwareAV1Policy.isHardwareAV1(decoder: nil))
    }

    @Test func playedSecondsAddUpUntilItGivesUp() {
        var total = 0.0
        var last: Double?
        for step in 0...7 {
            let now = 100 + Double(step) * 0.5
            total = HardwareAV1Policy.played(total, from: last, to: now)
            last = now
        }
        #expect(!HardwareAV1Policy.givesUp(played: total))
        total = HardwareAV1Policy.played(total, from: last, to: 104)
        #expect(HardwareAV1Policy.givesUp(played: total))
    }

    @Test func waitingAndSeekingDoNotCount() {
        #expect(HardwareAV1Policy.played(1, from: 50, to: 50) == 1)
        #expect(HardwareAV1Policy.played(1, from: 50, to: 90) == 1)
        #expect(HardwareAV1Policy.played(1, from: 50, to: 10) == 1)
    }
}

// MARK: - Playback info (Apple TV)

@Suite("Decoder overload")
struct DecoderOverloadPolicyTests {
    @Test func onlyVideoAboveTheListedLimitIsWatched() {
        #expect(DecoderOverloadPolicy.exceedsListed(width: 7680, height: 4320, fps: 60))
        #expect(DecoderOverloadPolicy.exceedsListed(width: 7680, height: 4320, fps: 30))
        #expect(!DecoderOverloadPolicy.exceedsListed(width: 3840, height: 2160, fps: 60))
        #expect(!DecoderOverloadPolicy.exceedsListed(width: 3840, height: 2160, fps: 60.0001))
        #expect(!DecoderOverloadPolicy.exceedsListed(width: 7680, height: 4320, fps: nil))
        #expect(!DecoderOverloadPolicy.exceedsListed(width: 0, height: 0, fps: 60))
    }

    @Test func fallingBehindNeedsAFullBuffer() {
        #expect(DecoderOverloadPolicy.isBehind(shown: 31, file: 60, buffer: 12))
        #expect(!DecoderOverloadPolicy.isBehind(shown: 31, file: 60, buffer: 0.5))
        #expect(!DecoderOverloadPolicy.isBehind(shown: 58.7, file: 60, buffer: 12))
    }

    @Test func unknownValuesKeepTheOriginal() {
        #expect(!DecoderOverloadPolicy.isBehind(shown: nil, file: 60, buffer: 12))
        #expect(!DecoderOverloadPolicy.isBehind(shown: 0, file: 60, buffer: 12))
        #expect(!DecoderOverloadPolicy.isBehind(shown: 31, file: nil, buffer: 12))
        #expect(!DecoderOverloadPolicy.isBehind(shown: 31, file: 60, buffer: nil))
    }

    @Test func thePicksOfTheUserStay() {
        #expect(DecoderOverloadPolicy.mayLeaveOriginal(mode: .automatic, isPicked: false))
        #expect(!DecoderOverloadPolicy.mayLeaveOriginal(mode: .automatic, isPicked: true))
        #expect(!DecoderOverloadPolicy.mayLeaveOriginal(mode: .direct, isPicked: false))
    }
}

@Suite("1080p speed check")
struct TranscodeSpeedCheckTests {
    private let base = URL(string: "https://stash.example/scene/6/stream.m3u8?resolution=FULL_HD")!
    private func playlist(count: Int) -> String {
        (0..<count).reduce("#EXTM3U\n#EXT-X-TARGETDURATION:2\n") {
            $0 + "#EXTINF:2.000000,\n/scene/6/stream.m3u8/\($1).ts?resolution=FULL_HD\n"
        } + "#EXT-X-ENDLIST\n"
    }

    @Test func startsAtThePlayingSegment() {
        let found = TranscodeSpeedCheck.segments(playlist: playlist(count: 20), base: base, from: 11)
        #expect(found.map(\.url.path) == (5...8).map { "/scene/6/stream.m3u8/\($0).ts" })
        #expect(found.first?.url.absoluteString == "https://stash.example/scene/6/stream.m3u8/5.ts?resolution=FULL_HD")
        #expect(found.allSatisfy { $0.seconds == 2 })
    }

    @Test func nothingToCheckKeepsTheOriginal() {
        #expect(TranscodeSpeedCheck.segments(playlist: playlist(count: 20), base: base, from: 36).isEmpty)
        #expect(TranscodeSpeedCheck.segments(playlist: "<html></html>", base: base, from: 0).isEmpty)
        #expect(!TranscodeSpeedCheck.keepsUp(videoSeconds: 0, took: 0))
    }

    @Test func slowerThanTheVideoDoesNotCount() {
        #expect(TranscodeSpeedCheck.keepsUp(videoSeconds: 6, took: 4))
        #expect(!TranscodeSpeedCheck.keepsUp(videoSeconds: 6, took: 7))
    }
}

@Suite("Playback info values")
struct PlaybackInfoTextTests {
    @Test func knownValues() {
        #expect(PlaybackInfoText.size(width: 7680, height: 4320) == "7680 × 4320")
        #expect(PlaybackInfoText.frameRate(60) == "60 fps")
        #expect(PlaybackInfoText.frameRate(60000.0 / 1001) == "59.94 fps")
        #expect(PlaybackInfoText.frameRate(24000.0 / 1001) == "23.976 fps")
        #expect(PlaybackInfoText.count(0) == "0")
    }

    @Test func missingValuesAreNotGuessed() {
        #expect(PlaybackInfoText.size(width: 0, height: 0) == "–")
        #expect(PlaybackInfoText.frameRate(nil) == "–")
        #expect(PlaybackInfoText.frameRate(0) == "–")
        #expect(PlaybackInfoText.frameRate(.nan) == "–")
        #expect(PlaybackInfoText.count(nil) == "–")
    }

    @Test func measuredValues() {
        #expect(PlaybackInfoText.measuredRate(47.926) == "47.9 fps")
        #expect(PlaybackInfoText.megabits(85.25) == "85.2 Mbps")
        #expect(PlaybackInfoText.seconds(12.34) == "12.3 s")
        #expect(PlaybackInfoText.refreshRate(interval: 1.0 / 60) == "60 Hz")
        #expect(PlaybackInfoText.refreshRate(interval: 1001.0 / 60000) == "59.94 Hz")
    }

    /// A rate of 0 means "nothing measured yet", an empty buffer is a finding.
    @Test func zeroIsUnknownOnlyForRates() {
        #expect(PlaybackInfoText.measuredRate(0) == "–")
        #expect(PlaybackInfoText.megabits(0) == "–")
        #expect(PlaybackInfoText.refreshRate(interval: 0) == "–")
        #expect(PlaybackInfoText.seconds(0) == "0.0 s")
        #expect(PlaybackInfoText.seconds(nil) == "–")
        #expect(PlaybackInfoText.measuredRate(.nan) == "–")
    }
}

@Suite("Resolution label")
struct VideoResolutionLabelTests {
    @Test("Follows Stash's steps", arguments: [
        (7680, 4320, "8K"), (8192, 6144, "8K+"), (7168, 3584, "7K"), (6144, 3160, "6K"), (5120, 2880, "5K"),
        (3840, 2160, "4K"), (3840, 1920, "4K"), (2560, 1440, "1440p"), (1920, 1080, "1080p"),
        (1920, 818, "720p"), (854, 480, "480p")
    ])
    func steps(width: Int, height: Int, label: String) {
        #expect(VideoResolutionLabel.text(width: width, height: height) == label)
    }

    @Test("Portrait counts like landscape")
    func portrait() {
        #expect(VideoResolutionLabel.text(width: 1080, height: 1920) == "1080p")
        #expect(VideoResolutionLabel.text(width: 4320, height: 7680) == "8K")
    }

    @Test("Missing sizes")
    func missing() {
        #expect(VideoResolutionLabel.text(width: nil, height: 4320) == "8K")
        #expect(VideoResolutionLabel.text(width: 0, height: 2160) == "4K")
        #expect(VideoResolutionLabel.text(width: 7680, height: nil) == nil)
        #expect(VideoResolutionLabel.text(width: nil, height: 0) == nil)
    }
}

@Suite("Feeds swipe to scrub")
struct FeedSwipeScrubTests {
    @Test("Only clearly sideways swipes scrub; slanted ones page")
    func direction() {
        #expect(FeedSwipeScrub.isSideways(x: 100, y: 10))
        #expect(FeedSwipeScrub.isSideways(x: -100, y: 40))
        #expect(!FeedSwipeScrub.isSideways(x: 100, y: 60))
        #expect(!FeedSwipeScrub.isSideways(x: 10, y: -100))
        #expect(!FeedSwipeScrub.isSideways(x: 0, y: 0))
    }

    @Test("A short video fits one width, a long one moves at most the longest span")
    func span() {
        #expect(FeedSwipeScrub.target(start: 0, distance: 200, width: 400, duration: 60) == 30)
        #expect(FeedSwipeScrub.target(start: 600, distance: 400, width: 400, duration: 1800) == 750)
        #expect(FeedSwipeScrub.target(start: 600, distance: -200, width: 400, duration: 1800) == 525)
    }

    @Test("Stays inside the video and short of its end")
    func bounds() {
        #expect(FeedSwipeScrub.target(start: 5, distance: -400, width: 400, duration: 60) == 0)
        #expect(FeedSwipeScrub.target(start: 50, distance: 400, width: 400, duration: 60) == 59.5)
        #expect(FeedSwipeScrub.target(start: 1, distance: 400, width: 400, duration: 2) == 1.9)
    }

    @Test("Unknown width or length keeps the position")
    func unknown() {
        #expect(FeedSwipeScrub.target(start: 5, distance: 100, width: 0, duration: 60) == 5)
        #expect(FeedSwipeScrub.target(start: 5, distance: 100, width: 400, duration: 0) == 5)
    }
}
