import Foundation
import Testing
@testable import JourneyCore

struct TripChapterTests {
    let trip = UUID()

    /// One sample per day, each day's photos all in `region`, named `name`.
    func samples(_ plan: [(region: String, name: String?)]) -> [TripChapterDaySample] {
        plan.enumerated().map { offset, item in
            TripChapterDaySample(day: offset + 1, regions: Array(repeating: item.region, count: 5),
                                 names: item.name.map { Array(repeating: $0, count: 5) } ?? [])
        }
    }
    func ranges(_ chapters: [TripChapter]) -> [ClosedRange<Int>] { chapters.map(\.days) }
    func assertNoOverlap(_ chapters: [TripChapter]) {
        let sorted = chapters.sorted { $0.firstDay < $1.firstDay }
        #expect(zip(sorted, sorted.dropFirst()).allSatisfy { $0.lastDay < $1.firstDay })
    }

    @Test func splitsWhereTheDominantRegionChangesAndNamesByArea() {
        let plan: [(String, String?)] = [("Z/A", "Ardenvale"), ("Z/A", "Ardenvale"), ("Z/A", nil),
                                         ("Z/B", "Harrowmere"), ("Z/B", "Harrowmere"), ("Z/B", "Eastwick Port"), ("Z/B", "Harrowmere"),
                                         ("Z/C", nil), ("Z/C", nil)]
        let chapters = TripChapterSuggester.suggest(tripID: trip, samples: samples(plan), dayCount: 9)
        #expect(ranges(chapters) == [1...3, 4...7, 8...9])
        // Without a known area name the chapter stays unnamed and shows its days, never the region key.
        #expect(chapters.map(\.title) == ["Ardenvale", "Harrowmere", ""])
        #expect(chapters.map(\.displayTitle) == ["Ardenvale", "Harrowmere", "8–9일차"])
        #expect(chapters.allSatisfy { $0.origin == .suggested && $0.tripID == trip })
        #expect(Set(chapters.map(\.colorIndex)).count == 3)
        assertNoOverlap(chapters)
    }

    @Test func shortRunsJoinTheLongerNeighbourAndSameRegionsRejoin() {
        // A one-day trip to B inside a long stay in A disappears; a one-day C joins the longer A side.
        let plan: [(String, String?)] = [("A", nil), ("A", nil), ("A", nil), ("B", nil), ("A", nil), ("A", nil),
                                         ("C", nil), ("D", nil), ("D", nil), ("D", nil), ("D", nil)]
        let chapters = TripChapterSuggester.suggest(tripID: trip, samples: samples(plan), dayCount: 11)
        #expect(ranges(chapters) == [1...7, 8...11])
        #expect(chapters.map(\.displayTitle) == ["1–7일차", "8–11일차"])
    }

    @Test func anAreaNameNamesAChapterOnlyWhenItCoversAClearShare() {
        // Days 1–4: 40 located photos, a landmark on 6 of them (15%), so no name; days 5–8: 40 photos,
        // "Brightwater" on 14 (35%) and "Millbrook" on 4.
        let samples = (1...8).map { day in
            TripChapterDaySample(day: day, regions: Array(repeating: day <= 4 ? "A" : "B", count: 10),
                                 names: day <= 4 ? (day <= 2 ? ["Landmark", "Landmark", "Landmark"] : [])
                                     : Array(repeating: "Brightwater", count: day == 5 ? 5 : 3) + (day == 6 ? ["Millbrook", "Millbrook", "Millbrook", "Millbrook"] : []),
                                 photoCount: 10)
        }
        let chapters = TripChapterSuggester.suggest(tripID: trip, samples: samples, dayCount: 8)
        #expect(ranges(chapters) == [1...4, 5...8])
        #expect(chapters.map(\.displayTitle) == ["1–4일차", "Brightwater"])
        // The day range follows the chapter's days after an edit.
        let merged = TripChapterEdits.mergeWithPrevious(day: 6, in: chapters, dayCount: 8)
        #expect(merged.map(\.displayTitle) == ["1–8일차"])
    }

    @Test func daysWithoutPhotosFollowTheDayBeforeAndOneRegionGivesNothing() {
        let sparse = [TripChapterDaySample(day: 2, regions: ["A", "A"]), TripChapterDaySample(day: 5, regions: ["B", "B", "A"])]
        let chapters = TripChapterSuggester.suggest(tripID: trip, samples: sparse, dayCount: 7)
        #expect(ranges(chapters) == [1...4, 5...7])
        #expect(TripChapterSuggester.suggest(tripID: trip, samples: samples([("A", nil), ("A", nil), ("A", nil)]), dayCount: 3).isEmpty)
        #expect(TripChapterSuggester.suggest(tripID: trip, samples: [], dayCount: 10).isEmpty)
    }

    @Test func suggestionIsDeterministic() {
        let plan: [(String, String?)] = (1...40).map { ($0 <= 13 ? "X" : $0 <= 27 ? "Y" : "Z", $0 % 3 == 0 ? "a" : "b") }
        let now = Date(timeIntervalSince1970: 0)
        let first = TripChapterSuggester.suggest(tripID: trip, samples: samples(plan), dayCount: 40, now: now)
        let second = TripChapterSuggester.suggest(tripID: trip, samples: samples(plan), dayCount: 40, now: now)
        #expect(first.map { [$0.title, "\($0.firstDay)", "\($0.lastDay)", "\($0.colorIndex)"] } == second.map { [$0.title, "\($0.firstDay)", "\($0.lastDay)", "\($0.colorIndex)"] })
        #expect(ranges(first) == [1...13, 14...27, 28...40])
    }

    @Test func normalizedNeverOverlapsAndOwnerChaptersWin() {
        let owner = TripChapter(tripID: trip, title: "Mine", firstDay: 4, lastDay: 6, colorIndex: 0, origin: .owner)
        let proposals = [TripChapter(tripID: trip, title: "P1", firstDay: 1, lastDay: 5, colorIndex: 1, origin: .suggested),
                         TripChapter(tripID: trip, title: "P2", firstDay: 5, lastDay: 12, colorIndex: 2, origin: .suggested)]
        let result = TripChapterEdits.applySuggestions(proposals, to: [owner], dayCount: 10)
        #expect(result.map(\.title) == ["P1", "Mine", "P2"])
        #expect(ranges(result) == [1...3, 4...6, 7...10])
        assertNoOverlap(result)
    }

    @Test func startMergeRemoveRenameAndAccept() {
        var chapters: [TripChapter] = []
        let first = TripChapterEdits.startChapter(at: 3, in: chapters, dayCount: 10, tripID: trip, title: "새 구간")
        chapters = first.chapters
        #expect(ranges(chapters) == [3...10] && first.started?.origin == .owner)
        // Inside a chapter: it ends the day before.
        let split = TripChapterEdits.startChapter(at: 7, in: chapters, dayCount: 10, tripID: trip, title: "둘째")
        chapters = split.chapters
        #expect(ranges(chapters) == [3...6, 7...10])
        #expect(chapters[0].colorIndex != chapters[1].colorIndex)
        // On a chapter's first day nothing changes.
        #expect(TripChapterEdits.startChapter(at: 7, in: chapters, dayCount: 10, tripID: trip, title: "x").started == nil)
        // A free day runs until the next chapter.
        let early = TripChapterEdits.startChapter(at: 1, in: chapters, dayCount: 10, tripID: trip, title: "앞")
        #expect(ranges(early.chapters) == [1...2, 3...6, 7...10])
        assertNoOverlap(early.chapters)

        #expect(!TripChapterEdits.canMergeWithPrevious(day: 4, in: chapters))
        #expect(TripChapterEdits.canMergeWithPrevious(day: 8, in: chapters))
        let merged = TripChapterEdits.mergeWithPrevious(day: 8, in: chapters, dayCount: 10)
        #expect(ranges(merged) == [3...10] && merged[0].title == "새 구간")
        #expect(ranges(TripChapterEdits.remove(day: 5, from: chapters, dayCount: 10)) == [7...10])

        let suggested = TripChapter(tripID: trip, title: "제안", firstDay: 1, lastDay: 2, colorIndex: 3, origin: .suggested)
        let renamed = TripChapterEdits.rename(suggested.id, to: "  가상섬  ", in: [suggested])
        #expect(renamed[0].title == "가상섬" && renamed[0].origin == .owner)
        #expect(TripChapterEdits.rename(suggested.id, to: "   ", in: [suggested])[0].title == "제안")
        #expect(TripChapterEdits.recolor(suggested.id, to: 11, in: [suggested])[0].colorIndex == 3)
        #expect(TripChapterEdits.acceptSuggestions([suggested]).allSatisfy { $0.origin == .owner })
    }

    @Test func chaptersAreSavedAndReplacedPerTrip() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Synthetic chapters")
        let other = UUID()
        let a = TripChapter(tripID: trip, title: "A", firstDay: 1, lastDay: 3, colorIndex: 0, origin: .owner)
        let b = TripChapter(tripID: trip, title: "B", firstDay: 4, lastDay: 9, colorIndex: 1, origin: .suggested)
        let c = TripChapter(tripID: other, title: "C", firstDay: 1, lastDay: 2, colorIndex: 2, origin: .owner)
        try await library.replaceTripChapters(tripID: trip, with: [b, a])
        try await library.replaceTripChapters(tripID: other, with: [c])
        #expect(try await library.tripChapters(tripID: trip).map(\.title) == ["A", "B"])
        try await library.replaceTripChapters(tripID: trip, with: [a])
        #expect(try await library.tripChapters(tripID: trip) == [a])
        #expect(try await library.tripChapters(tripID: other) == [c])
        var overlapping = b; overlapping.firstDay = 3
        await #expect(throws: LibraryError.self) { try await library.replaceTripChapters(tripID: trip, with: [a, overlapping]) }
        #expect(try await library.tripChapters(tripID: trip) == [a])
    }
}
