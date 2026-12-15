import Foundation
import Testing
@testable import JourneyCore

/// 일정에서 옮기기: photos given new times land in a block of the owner's, make one with the app's group
/// they were let go in, or go back between blocks, and no block is left empty. Synthetic ids and times only.
struct JournalLandingTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private func photos(_ count: Int) -> [UUID] { (0..<count).map { _ in UUID() } }
    private func times(_ ids: [UUID], from minute: Int = 0) -> [UUID: Date] {
        Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($0.element, start.addingTimeInterval(Double(minute + $0.offset) * 60)) })
    }
    private func minute(_ value: Double) -> Date { start.addingTimeInterval(value * 60) }
    private func pool(_ ids: [UUID]) -> JournalCell {
        JournalCell(kind: .photoGroup, title: "사진", photoIDs: ids, coverPhotoID: ids.first, origin: .sourceDraft)
    }
    private func owner(_ ids: [UUID], title: String = "", text: String = "") -> JournalCell {
        var cell = JournalCell(kind: .photoGroup, title: title, text: text, photoIDs: ids, coverPhotoID: ids.first, origin: .human)
        cell.ownerRun = true
        return cell
    }

    @Test func retimingPutsMovedPhotosAtTheirNewPlaceOutsideTheAppsGroups() {
        let a = photos(4), clock = times(a)
        let day = JournalPhotoDay(photoIDs: a, groups: [[a[0], a[1]], [a[2], a[3]]], times: clock)
        let other = UUID()
        let moved = day.retimed([a[3]: minute(0.5), other: minute(1.5)])
        #expect(moved.photoIDs == [a[0], a[3], a[1], other, a[2]])
        #expect(moved.groups == [[a[0], a[1]], [a[2]]])
        #expect(moved.times[a[3]] == minute(0.5) && moved.times[other] == minute(1.5))
    }

    @Test func aPhotoLetGoInsideAnOwnersBlockJoinsIt() throws {
        let a = photos(3), b = photos(2)
        let clock = times(a).merging(times(b, from: 30)) { first, _ in first }
        let block = owner(a, title: "바닷가")
        var notebook = try JournalNotebook(cells: [block, pool(b)])
        let shown = JournalPhotoDay(photoIDs: a + b, groups: [a, b], times: clock), moved = [b[1]: minute(0.5)]
        try notebook.land([b[1]], at: .owner(block.id), in: shown, moved: moved)
        let day = shown.retimed(moved)
        let runs = notebook.runs(in: day)
        #expect(runs.map(\.photoIDs) == [[a[0], b[1], a[1], a[2]], [b[0]]])
        #expect(runs[0].cellID == block.id)
        #expect(notebook.cells.first { $0.id == block.id }?.title == "바닷가")
    }

    @Test func aPhotoLetGoInsideAnAppGroupMakesItABlockOfTheOwnersAndItsOldBlockKeepsItsWriting() throws {
        let a = photos(2), b = photos(3)
        let clock = times(a).merging(times(b, from: 30)) { first, _ in first }
        let block = owner(a, title: "점심", text: "국수")
        var notebook = try JournalNotebook(cells: [block, pool(b)])
        let shown = JournalPhotoDay(photoIDs: a + b, groups: [a, b], times: clock), moved = [a[1]: minute(30.5)]
        try notebook.land([a[1]], at: .app(photoIDs: b), in: shown, moved: moved)
        let day = shown.retimed(moved)
        let runs = notebook.runs(in: day)
        #expect(runs.map(\.photoIDs) == [[a[0]], [b[0], a[1], b[1], b[2]]])
        #expect(runs.allSatisfy { $0.cellID != nil })
        #expect(runs[0].cellID == block.id && notebook.cells.first { $0.id == block.id }?.text == "국수")
        let made = try #require(notebook.cells.first { $0.id == runs[1].cellID })
        #expect(made.origin == .human && made.title.isEmpty)
    }

    @Test func aBlockLeftWithoutPhotosBecomesAMemoWithWritingAndGoesWithout() throws {
        let a = photos(2), b = photos(2)
        let clock = times(a).merging(times(b, from: 30)) { first, _ in first }
        let written = owner([a[0]], title: "아침", text: "빵")
        let bare = owner([b[0]])
        var notebook = try JournalNotebook(cells: [written, pool([a[1]]), bare, pool([b[1]])])
        let day = JournalPhotoDay(photoIDs: a + b, groups: [[a[1]], [b[1]]], times: clock)
        try notebook.land([a[0], b[0]], at: .between, in: day, moved: [a[0]: minute(40), b[0]: minute(41)])
        #expect(!notebook.cells.contains { $0.id == bare.id })
        let memo = try #require(notebook.cells.first { $0.id == written.id })
        #expect(memo.kind == .note && memo.photoIDs.isEmpty && memo.text == "빵")
        // No block of photos is empty, and every photo is still the record's.
        #expect(notebook.cells.filter { $0.kind == .photoGroup }.allSatisfy { !$0.photoIDs.isEmpty })
        #expect(Set(notebook.photoIDs) == Set(a + b))
    }

    @Test func theLandedOrderIsWhatTheRecordReadsBackWithTheSavedTimes() throws {
        let a = photos(3), b = photos(2)
        let clock = times(a).merging(times(b, from: 30)) { first, _ in first }
        let block = owner(a)
        var notebook = try JournalNotebook(cells: [block, pool(b)])
        let shown = JournalPhotoDay(photoIDs: a + b, groups: [a, b], times: clock), moved = [b[0]: minute(1.5)]
        try notebook.land([b[0]], at: .owner(block.id), in: shown, moved: moved)
        let day = shown.retimed(moved)
        // After a relaunch the record is read with the times saved for the photos: nothing moves.
        let reopened = try JournalNotebook(cells: notebook.cells).normalizedRuns(times: day.times)
        #expect(reopened.cells == notebook.cells)
        #expect(reopened.runs(in: day).first?.photoIDs == [a[0], a[1], b[0], a[2]])
    }

    @Test func aRecordHoldingNoneOfThePhotosOrNoSuchBlockRefusesAndStaysAsItWas() throws {
        let a = photos(2), stranger = UUID()
        var notebook = try JournalNotebook(cells: [pool(a)])
        let before = notebook.cells
        let day = JournalPhotoDay(photoIDs: a, groups: [a], times: times(a))
        #expect(throws: JournalError.self) { try notebook.land([stranger], at: .app(photoIDs: a), in: day, moved: [stranger: minute(0.5)]) }
        #expect(throws: JournalError.self) { try notebook.land([a[0]], at: .owner(UUID()), in: day, moved: [a[0]: minute(0.5)]) }
        #expect(notebook.cells == before)
        // One of its own among them: the stranger is placed by its time alone.
        try notebook.land([stranger, a[1]], at: .between, in: day, moved: [stranger: minute(0.5), a[1]: minute(0.6)])
        #expect(Set(notebook.photoIDs) == Set(a))
    }

    @Test func aBlockShownSplitByACorrectedTimeTakesPhotosInTheSplitOffPart() throws {
        let a = photos(3), b = photos(2)
        // a[2] was corrected to after b[0]: the itinerary shows the block in two parts around b[0].
        var clock = times(a).merging(times(b, from: 30)) { first, _ in first }
        clock[a[2]] = minute(31)
        let block = owner(a, title: "시장")
        var notebook = try JournalNotebook(cells: [block, pool(b)])
        let day = JournalPhotoDay(photoIDs: [a[0], a[1], b[0], a[2], b[1]], groups: [a, b], times: clock)
        let shown = try notebook.normalizedRuns(times: clock)
        let part = try #require(shown.runs(in: day).first { $0.cellID != block.id && $0.cellID != nil }?.cellID)
        try notebook.land([b[1]], at: .owner(part), in: day, moved: [b[1]: minute(31.5)])
        let runs = notebook.runs(in: day.retimed([b[1]: minute(31.5)]))
        #expect(runs.first { $0.cellID == part }?.photoIDs == [a[2], b[1]])
        #expect(runs.first { $0.cellID == block.id }?.photoIDs == [a[0], a[1]])
    }

    /// Memo M stands in front of photo P, the day's first. Photo X (from later in the day) let go in the
    /// gap under M lands after it; let go in the gap above M, before it. Either way the record read back
    /// with the saved times keeps that order, and the itinerary shows M in front of the row it stands before.
    @Test func aPhotoLetGoAfterAMemoStandsAfterItAndOneLetGoBeforeItBefore() throws {
        let p = UUID(), later = photos(3), x = later[1]
        let clock = times([p]).merging(times(later, from: 60)) { first, _ in first }
        let memo = JournalCell(kind: .note, text: "메모", origin: .human)
        let shown = JournalPhotoDay(photoIDs: [p] + later, groups: [[p], later], times: clock)
        // Midway between the day's start and P.
        let moved = [x: minute(-0.5)]
        let day = shown.retimed(moved)
        func order(_ notebook: JournalNotebook) -> [UUID] {
            notebook.cells.flatMap { $0.photoIDs.isEmpty ? [$0.id] : $0.photoIDs.sorted { day.times[$0]! < day.times[$1]! } }
        }
        func memoRowPhoto(_ notebook: JournalNotebook) -> UUID? {
            let layout = JournalItineraryLayout(cells: notebook.cells, shownPhotoIDs: Set(day.photoIDs))
            return layout.slots.first { $0.cells.contains { $0.id == memo.id } }.map { layout.itineraryPhotoIDs[$0.photoOffset] }
        }

        var after = try JournalNotebook(cells: [memo, pool([p]), pool(later)])
        try after.land([x], at: .between, in: shown, moved: moved, following: [memo.id])
        #expect(Array(order(after).prefix(3)) == [memo.id, x, p])
        #expect(memoRowPhoto(after) == x)
        let reopenedAfter = try JournalNotebook(cells: after.cells).normalizedRuns(times: day.times)
        #expect(Array(order(reopenedAfter).prefix(3)) == [memo.id, x, p])

        var before = try JournalNotebook(cells: [memo, pool([p]), pool(later)])
        try before.land([x], at: .between, in: shown, moved: moved)
        #expect(Array(order(before).prefix(3)) == [x, memo.id, p])
        #expect(memoRowPhoto(before) == p)
        let reopenedBefore = try JournalNotebook(cells: before.cells).normalizedRuns(times: day.times)
        #expect(Array(order(reopenedBefore).prefix(3)) == [x, memo.id, p])
    }

    /// A photo moved across a memo next to it while keeping its time: from just above the memo to the line
    /// under it, and from just under it to the line above it.
    @Test func aPhotoBesideAMemoCrossesItWhenLetGoOnTheLineOnItsOtherSide() throws {
        let x = UUID(), later = photos(2), p = later[0]
        let clock = times([x]).merging(times(later, from: 30)) { first, _ in first }
        let memo = JournalCell(kind: .note, text: "메모", origin: .human)
        let day = JournalPhotoDay(photoIDs: [x] + later, groups: [[x], later], times: clock)
        func order(_ notebook: JournalNotebook) -> [UUID] {
            Array(notebook.cells.flatMap { $0.photoIDs.isEmpty ? [$0.id] : $0.photoIDs.sorted { clock[$0]! < clock[$1]! } }.prefix(3))
        }
        var down = try JournalNotebook(cells: [pool([x]), memo, pool(later)])
        try down.land([x], at: .between, in: day, moved: [:], following: [memo.id], next: p)
        #expect(order(down) == [memo.id, x, p])
        var up = try JournalNotebook(cells: [memo, pool([x]), pool(later)])
        try up.land([x], at: .between, in: day, moved: [:], preceding: [memo.id], next: p)
        #expect(order(up) == [x, memo.id, p])
    }
}
