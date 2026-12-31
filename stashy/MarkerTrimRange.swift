//
//  MarkerTrimRange.swift
//  stashy
//

import Foundation

/// Start and end of a marker on the frame grid of its video: the arithmetic behind the cutting
/// tool in Add / Edit Marker. Foundation only, so it can be tested without a player.
///
/// Times are the start of a frame (`n / frameRate`). The end is the time of the frame shown at
/// the end handle and always lies at least one frame after the start.
nonisolated struct MarkerTrimRange: Equatable {
    private(set) var frameRate: Double
    /// Length of the video; 0 while it is unknown.
    private(set) var duration: Double
    private(set) var start: Double
    private(set) var end: Double

    static let fallbackFrameRate: Double = 30
    static let defaultLength: Double = 30

    init(start: Double, end: Double?, frameRate: Double?, duration: Double?) {
        self.frameRate = Self.exactRate(frameRate) ?? Self.fallbackFrameRate
        self.duration = Self.usable(duration)
        self.start = 0
        self.end = 0
        place(start: start, end: end)
    }

    /// Stash rounds the rate to two decimals: 29.97 stands for 30000/1001. Over an hour the
    /// rounded value would drift away from the real frames.
    static func exactRate(_ rate: Double?) -> Double? {
        guard let rate, rate.isFinite, rate >= 1, rate <= 1000 else { return nil }
        for whole in [24.0, 30, 48, 60, 120, 240] {
            let ntsc = whole * 1000 / 1001
            if abs(rate - ntsc) < 0.006 { return ntsc }
        }
        return rate
    }

    private static func usable(_ duration: Double?) -> Double {
        guard let duration, duration.isFinite, duration > 0 else { return 0 }
        return duration
    }

    var frame: Double { 1 / frameRate }
    var length: Double { end - start }

    private var lastFrame: Double {
        duration > 0 ? max(1, (duration * frameRate + 0.01).rounded(.down)) : .greatestFiniteMagnitude
    }

    private func index(nearest time: Double) -> Double {
        guard time.isFinite else { return 0 }
        return min(max(0, (time * frameRate).rounded()), lastFrame)
    }

    /// The frame time closest to `time`, inside the video.
    func snapped(_ time: Double) -> Double { index(nearest: time) / frameRate }

    /// The time of the frame on screen when the player's clock says `time`.
    func shownFrame(at time: Double) -> Double {
        guard time.isFinite else { return 0 }
        // A clock that sits a hair before a frame's start is already on that frame.
        return min(max(0, (time * frameRate + 0.05).rounded(.down)), lastFrame) / frameRate
    }

    /// Where to seek so that the frame starting at `time` is the one shown. AVPlayer shows the frame
    /// that covers the target: its middle, because the exact border can land on the frame before.
    /// The software decoder and the still extractor show the first frame that starts at or after
    /// the target (`takesNextFrame`): a little before its start, or it would be one frame late.
    func pictureTime(for time: Double, takesNextFrame: Bool) -> Double {
        let shown = min(index(nearest: time), duration > 0 ? max(0, lastFrame - 1) : .greatestFiniteMagnitude)
        return max(0, shown + (takesNextFrame ? -0.25 : 0.5)) / frameRate
    }

    /// Moves the start; it stops one frame before the end.
    mutating func moveStart(to time: Double) {
        let last = (end * frameRate).rounded() - 1
        start = min(index(nearest: time), max(0, last)) / frameRate
    }

    /// Moves the end; it stops one frame after the start.
    mutating func moveEnd(to time: Double) {
        let first = (start * frameRate).rounded() + 1
        end = max(index(nearest: time), first) / frameRate
    }

    /// "Set start here": past the end, the end moves along and the length stays.
    mutating func setStart(here time: Double) {
        let target = snapped(time)
        guard target > end - frame * 0.5 else {
            moveStart(to: target)
            return
        }
        place(start: target, end: target + length)
    }

    /// "Set end here" needs a position after the start.
    func canSetEnd(here time: Double) -> Bool { snapped(time) > start + frame * 0.5 }

    /// The rate or the length became known only after the video was opened.
    mutating func adopt(frameRate: Double?, duration: Double?) {
        let rate = Self.exactRate(frameRate) ?? self.frameRate
        let length = Self.usable(duration) > 0 ? Self.usable(duration) : self.duration
        guard rate != self.frameRate || length != self.duration else { return }
        self.frameRate = rate
        self.duration = length
        place(start: start, end: end)
    }

    private mutating func place(start newStart: Double, end newEnd: Double?) {
        let first = min(index(nearest: newStart), max(0, lastFrame - 1))
        let wanted: Double
        if let newEnd, newEnd.isFinite, newEnd * frameRate > first + 0.5 {
            wanted = newEnd
        } else {
            wanted = first / frameRate + Self.defaultLength
        }
        start = first / frameRate
        end = max(index(nearest: wanted), first + 1) / frameRate
    }
}

/// The stretch of the video the timeline shows.
nonisolated struct MarkerTrimWindow: Equatable {
    private(set) var start: Double = 0
    private(set) var length: Double
    private(set) var total: Double

    /// One minute before the position, two after it.
    static let preferredLength: Double = 180
    private static let leadIn: Double = 60
    private static let steps: [Double] = [7200, 3600, 1800, 600, 180, 60, 20, 6, 2]

    init(range: MarkerTrimRange) {
        total = Self.total(of: range)
        length = min(Self.preferredLength, total)
        // A longer marker is shown whole.
        if range.end > range.start - Self.leadIn + length {
            let needed = range.length * 1.3
            length = min(total, Self.steps.last { $0 >= max(needed, Self.preferredLength) } ?? total)
        }
        move(to: length > Self.preferredLength ? range.start - (length - range.length) / 2 : range.start - Self.leadIn)
    }

    private static func total(of range: MarkerTrimRange) -> Double {
        range.duration > 0 ? range.duration : max(range.end + 120, preferredLength)
    }

    var end: Double { start + length }

    private var levels: [Double] { [total] + Self.steps.filter { $0 < total } }
    var canZoomIn: Bool { length > (levels.last ?? length) }
    var canZoomOut: Bool { length < total }

    mutating func zoomIn(around time: Double) {
        guard let next = levels.first(where: { $0 < length }) else { return }
        zoom(to: next, around: time)
    }

    mutating func zoomOut(around time: Double) {
        guard let next = levels.last(where: { $0 > length }) else { return }
        zoom(to: next, around: time)
    }

    private mutating func zoom(to newLength: Double, around time: Double) {
        length = newLength
        move(to: time - newLength / 2)
    }

    mutating func move(to newStart: Double) {
        start = min(max(0, newStart), max(0, total - length))
    }

    mutating func center(on time: Double) { move(to: time - length / 2) }

    /// Brings a time that left the window, or sits at its very edge, back into view.
    mutating func reveal(_ time: Double) {
        let margin = length * 0.08
        guard time < start + margin || time > end - margin else { return }
        center(on: time)
    }

    mutating func adopt(range: MarkerTrimRange) {
        let newTotal = Self.total(of: range)
        guard newTotal != total else { return }
        total = newTotal
        length = min(length, total)
        move(to: start)
    }

    func fraction(of time: Double) -> Double { length > 0 ? (time - start) / length : 0 }
}
