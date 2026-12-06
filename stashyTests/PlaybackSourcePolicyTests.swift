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
        for layout: MP4ContainerLayout? in [.progressive, .notMP4, .unknown, nil] {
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
