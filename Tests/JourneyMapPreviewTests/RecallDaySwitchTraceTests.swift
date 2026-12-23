import Foundation
#if canImport(MapKit)
import MapKit
#endif
import SwiftUI
import Testing
@testable import Journey

/// A day switch's timing (`RecallDaySwitchTrace`): its stages in the order they ran, the lines MapKit
/// makes anew, and one log line once the day map has its links and marks.
@MainActor
struct RecallDaySwitchTraceTests {
    private func line(_ id: String, color: Color = .red, to longitude: Double = 2) -> RecallMapLineContent.Line {
        .init(id: id, points: [.init(latitude: 1, longitude: 1), .init(latitude: 1, longitude: longitude)], color: color, style: StrokeStyle(lineWidth: 2))
    }

    @Test func anUntracedAppTimesAndKeepsNothing() {
        let trace = RecallDaySwitchTrace(enabled: { false })
        #expect(!trace.wantsCount("day map"))
        trace.begin(dayNumber: 4, photos: 512)
        #expect(!trace.isActive && !trace.wantsCount("day map"))
    }

    @Test func aSwitchTimesItsStagesCountsNewLinesAndEndsOnceTheDayIsDrawn() async throws {
        let trace = RecallDaySwitchTrace(enabled: { true })
        let a = line("a"), b = line("b")
        // Before any switch a map reports what it draws once, for the first switch to compare with.
        #expect(trace.wantsCount("day map"))
        trace.count("day map", .init(), lines: [a, b])
        #expect(!trace.wantsCount("day map"))
        // Outside a switch nothing is timed or kept.
        #expect(trace.measure("not timed") { 3 } == 3)
        trace.add("not timed", .milliseconds(5))
        #expect(!trace.isActive)

        trace.begin(dayNumber: 4, photos: 512)
        #expect(trace.wantsCount("day map"))
        _ = trace.measure("day map · body") { trace.measure("day map · routes") { 1 } }
        trace.add("links build", .milliseconds(5)); trace.add("links build", .milliseconds(5))
        var counts = RecallDaySwitchTrace.Counts()
        counts.lines = 3
        // "b" is drawn in another colour and "c" is new: MapKit makes both anew, "a" stays.
        trace.count("day map", counts, lines: [a, line("b", color: .blue), line("c")])
        let running = try #require(trace.active)
        #expect(running.stages.map(\.name) == ["day map · routes", "day map · body", "links build"])
        #expect(abs((running.stages.last?.ms ?? 0) - 10) < 0.001)
        #expect(running.counts["day map"]?.newLines == 1)
        #expect(running.counts["day map"]?.changedLines == 1)
        let text = RecallDaySwitchTrace.line(running, reason: "drawn", total: 12)
        #expect(text.hasPrefix("day 4 · 512 photos · drawn in 12.0 ms"))
        #expect(text.contains("links build=10.0"))
        #expect(text.contains("day map: lines 3 (new 1, changed 1)"))

        // Links alone do not end it; the marks do, once the main thread is free.
        trace.linksReady()
        #expect(trace.isActive)
        trace.marksShown()
        #expect(trace.isActive)
        try await Task.sleep(for: .milliseconds(50))
        #expect(!trace.isActive)

        // The next switch compares with the lines the last one ended with.
        trace.begin(dayNumber: 5, photos: 10)
        trace.count("day map", .init(), lines: [a, line("b", color: .blue), line("c")])
        #expect(trace.active?.counts["day map"]?.newLines == 0)
        #expect(trace.active?.counts["day map"]?.changedLines == 0)
        // A day chosen before the last was drawn ends that one.
        trace.begin(dayNumber: 6, photos: 10)
        #expect(trace.active?.dayNumber == 6)
        #expect(trace.active?.stages.isEmpty == true)
        trace.linksReady(); trace.marksShown()
        try await Task.sleep(for: .milliseconds(50))
        #expect(!trace.isActive)
    }
}
