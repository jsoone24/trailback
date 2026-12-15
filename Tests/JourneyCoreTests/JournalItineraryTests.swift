import Foundation
import Testing
@testable import JourneyCore

struct JournalItineraryTests {
    private func pool(_ ids: [UUID], title: String = "10:00") -> JournalCell {
        JournalCell(kind: .photoGroup, title: title, photoIDs: ids, coverPhotoID: ids.first, origin: .sourceDraft)
    }

    @Test func memosStandInFrontOfTheNextPhotoAndPhotoBlocksAndHiddenAppBlocksStayOutOfTheSlots() throws {
        let a1 = UUID(), a2 = UUID(), b1 = UUID(), b2 = UUID(), o1 = UUID(), c1 = UUID()
        let note = JournalCell(kind: .note, text: "점심 전에 쓴 메모")
        let own = JournalCell(kind: .photoGroup, title: "내가 고른 사진", photoIDs: [o1], coverPhotoID: o1)
        let late = JournalCell(kind: .note, text: "고른 사진 앞 메모")
        let refs = JournalCell(kind: .event, title: "연결한 여행 자료", knowledgeIDs: [UUID()], origin: .sourceDraft)
        let layout = JournalItineraryLayout(cells: [pool([a1, a2]), note, pool([b1, b2]), late, own, pool([c1]), refs])
        // The owner's photo block is a run of photos shown at its own time; its photos are claimed.
        #expect(layout.claimedPhotoIDs == [o1])
        #expect(layout.itineraryPhotoIDs == [a1, a2, b1, b2, o1, c1])
        #expect(layout.slots.flatMap(\.cells).map(\.id) == [note.id, late.id])
        let rows: [UUID: Int] = [a1: 0, a2: 0, b1: 1, b2: 1, o1: 2, c1: 3]
        let placed = layout.placements(rowOf: rows)
        #expect(placed.before[1]?.map(\.id) == [note.id] && placed.before[2]?.map(\.id) == [late.id] && placed.end.isEmpty)
        // A photo no row shows hands its memos on to the next shown photo, and past the last one to the end.
        let shifted = layout.placements(rowOf: [a1: 0, a2: 0, b2: 1])
        #expect(shifted.before[1]?.map(\.id) == [note.id] && shifted.end.map(\.id) == [late.id])
    }

    @Test func aMemoPlacedBeforeAPhotoSplitsTheAppGroupThereAndAPhotoBlockComesAndGoesInTimeOrder() throws {
        let a1 = UUID(), a2 = UUID(), a3 = UUID(), late = UUID()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let times = [a1: start, a2: start.addingTimeInterval(600), a3: start.addingTimeInterval(1200), late: start.addingTimeInterval(900)]
        var notebook = try JournalNotebook(cells: [pool([a1, a2, a3])])
        let memo = JournalCell(kind: .note, text: "두 번째 사진 앞")
        try notebook.insertInItinerary(memo, before: a2, times: times)
        #expect(notebook.cells.map(\.photoIDs) == [[a1], [], [a2, a3]] && notebook.cells[1].id == memo.id)
        #expect(notebook.cells[0].isItineraryPhotos && notebook.cells[2].isItineraryPhotos)
        // A photo the record does not hold stands for the next photo by time.
        let other = JournalCell(kind: .note, text: "기록에 없는 사진 앞")
        try notebook.insertInItinerary(other, before: late, times: times)
        #expect(notebook.cells.map(\.photoIDs) == [[a1], [], [a2], [], [a3]])

        // A block cut out of the photos is the owner's and stands at its photo's time; the app's blocks stay the app's.
        let day = JournalPhotoDay(photoIDs: [a1, a2, a3], groups: [[a1, a2, a3]], times: times)
        try notebook.makeRun(from: a1, to: a1, in: day)
        let group = try #require(notebook.cells.first(where: JournalPhotoRuns.isRun))
        #expect(group.photoIDs == [a1] && group.origin == .human && !group.isItineraryPhotos && notebook.cells.first?.id == group.id)
        #expect(notebook.cells.filter { $0.isItineraryPhotos }.allSatisfy { $0.origin == .sourceDraft })
        #expect(JournalItineraryLayout(cells: notebook.cells).claimedPhotoIDs == [a1])
        try notebook.moveInItinerary(cellID: memo.id, before: nil, times: times)
        #expect(notebook.cells.last?.id == memo.id)
        // Taken apart, the photo shows at its own time again.
        try notebook.unmakeRun(cellID: group.id, times: times)
        #expect(JournalItineraryLayout(cells: notebook.cells).claimedPhotoIDs.isEmpty)
        #expect(Set(notebook.photoIDs) == [a1, a2, a3])
    }

    @Test func movingAndMergingMemosStayAmongTheMemosShownTogetherAndNeverTakePhotos() throws {
        let a1 = UUID(), b1 = UUID(), b2 = UUID()
        let first = JournalCell(kind: .photoGroup, title: "빈 묶음")
        let note = JournalCell(kind: .photoGroup, title: "세 번째")
        let other = JournalCell(kind: .photoGroup, title: "다른 빈 묶음")
        var notebook = try JournalNotebook(cells: [pool([a1]), first, pool([b1, b2], title: "10:00–10:30"), note, other])
        let layout = JournalItineraryLayout(cells: notebook.cells)
        #expect(layout.run(of: first.id)! == (0, 1) && layout.run(of: other.id)! == (1, 2))
        // Alone before the next photos, the memo has nothing after it to merge with or step past.
        #expect(throws: JournalError.self) { try notebook.mergeInItinerary(cellID: first.id) }
        #expect(throws: JournalError.self) { try notebook.moveInItinerary(cellID: first.id, by: 1) }
        try notebook.moveInItinerary(cellID: other.id, by: -1)
        #expect(notebook.cells.map(\.id).suffix(2) == [other.id, note.id])
        // The one right after is merged in, past a hidden app block; no photos come with it.
        try notebook.insert(.init(kind: .event, title: "연결한 여행 자료", knowledgeIDs: [UUID()], origin: .sourceDraft), at: 4)
        try notebook.mergeInItinerary(cellID: other.id)
        let merged = try #require(notebook.cells.first { $0.id == other.id })
        #expect(merged.photoIDs.isEmpty && merged.text == "세 번째" && !notebook.cells.contains { $0.id == note.id })
        #expect(notebook.cells.filter(\.isItineraryPhotos).map(\.photoIDs) == [[a1], [b1, b2]])
        // A photo block of the owner's is a run, not one of these: it neither moves nor merges this way.
        let own = JournalCell(kind: .photoGroup, title: "", photoIDs: [b2], coverPhotoID: b2)
        var runs = try JournalNotebook(cells: [pool([a1, b1]), own])
        #expect(JournalItineraryLayout(cells: runs.cells).run(of: own.id) == nil)
        #expect(throws: JournalError.self) { try runs.moveInItinerary(cellID: own.id, by: -1) }
    }

    @Test func aPhotoBlockSavedBeforeTheItineraryKeptItsOriginIsStillTheItinerarys() throws {
        let a1 = UUID(), a2 = UUID(), b1 = UUID(), o1 = UUID()
        // The old editor marked every block it touched as the owner's, the app's photo groups included.
        var legacyRange = pool([a1, a2], title: "09:00–09:40"); legacyRange.origin = .human
        var legacyUntimed = pool([b1], title: "시각 미확인"); legacyUntimed.origin = .human
        let own = JournalCell(kind: .photoGroup, title: "새 사진 묶음", photoIDs: [o1], coverPhotoID: o1)
        var written = pool([], title: "12:00"); written.origin = .human; written.text = "여기서 점심"
        let layout = JournalItineraryLayout(cells: [legacyRange, own, legacyUntimed, written])
        #expect(legacyRange.isItineraryPhotos && legacyUntimed.isItineraryPhotos && !own.isItineraryPhotos && !written.isItineraryPhotos)
        #expect(layout.itineraryPhotoIDs == [a1, a2, o1, b1] && layout.claimedPhotoIDs == [o1])
        #expect(!JournalCell(kind: .photoGroup, title: "12:3", origin: .human).isItineraryPhotos)
        #expect(!JournalCell(kind: .photoGroup, title: "내 10:00", origin: .human).isItineraryPhotos)
    }

    @Test func resettingRebuildsCaptureOrderAndKeepsTheOwnersWritingInFrontOfItsPhoto() throws {
        let a1 = UUID(), a2 = UUID(), b1 = UUID(), b2 = UUID()
        let note = JournalCell(kind: .note, text: "b2 앞의 메모")
        let written = JournalCell(kind: .photoGroup, title: "골라 둔 사진", text: "이 사진에 쓴 글", photoIDs: [a2], coverPhotoID: a2)
        let empty = JournalCell(kind: .photoGroup, title: "새 사진 묶음")
        let current = [pool([a1]), written, pool([b1]), note, empty, pool([b2])]
        let timeline = [pool([a1, a2], title: "09:00–09:10"), pool([b1, b2], title: "12:00–12:30")]
        let reset = try JournalNotebook.itineraryReset(current, timeline: timeline, photoIDs: [a1, a2, b1, b2])
        #expect(reset.cells.map(\.photoIDs) == [[a1], [], [a2], [b1], [], [b2]])
        #expect(reset.cells[1].kind == .note && reset.cells[1].text == "이 사진에 쓴 글" && reset.cells[4].id == note.id)
        #expect(!reset.cells.contains { $0.id == empty.id })
        #expect(reset.cells.filter { !$0.photoIDs.isEmpty }.allSatisfy { $0.isItineraryPhotos })
        #expect(JournalItineraryLayout(cells: reset.cells).claimedPhotoIDs.isEmpty)
    }

    @Test func removingPhotosDropsEmptiedItineraryBlocksButKeepsTheOwnersBlocks() throws {
        let a = UUID(), b = UUID()
        let own = JournalCell(kind: .photoGroup, title: "내 묶음", photoIDs: [b], coverPhotoID: b)
        let notebook = try JournalNotebook(cells: [pool([a]), own]).removingPhotos([a, b])
        #expect(notebook.cells.map(\.id) == [own.id] && notebook.cells[0].photoIDs.isEmpty && notebook.cells[0].coverPhotoID == nil)
    }

    @Test func photosLeavingATripLeaveItsDayRecordsAndUndoGivesThemBack() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        _ = try f.photo("Airport.jpg"); _ = try f.photo("Meal.jpg"); _ = try f.photo("Gate.jpg")
        let library = try LibrarySession.create(at: f.library, title: "Generated itinerary")
        _ = try await library.reference(folder: f.source)
        let photos = try await library.snapshot().photos
        let trip = try await library.saveTrip(title: "Generated trip", start: TripTests.start, end: TripTests.start.addingTimeInterval(86400),
            timeZoneID: "UTC", photoIDs: photos.map(\.id), evidenceSourceIDs: [])
        let initial = try await library.startJournalDay(tripID: trip.trip.id, day: "2026-06-14")
        let ids = initial.revision.photoIDs
        #expect(ids.count == 3)
        let notebook = try JournalNotebook(cells: [pool(Array(ids.prefix(2))), .init(kind: .note, text: "남길 메모"),
            .init(kind: .photoGroup, title: "내 묶음", photoIDs: [ids[2]], coverPhotoID: ids[2])])
        let saved = try await library.saveJournalNotebook(journalID: initial.day.id, expectedRevisionID: initial.revision.id, title: "하루", notebook: notebook)

        let removals = try await library.removePhotosFromTripJournals(tripID: trip.trip.id, photoIDs: [ids[0], ids[2]])
        #expect(removals.count == 1 && removals[0].replacedRevisionID == saved.id)
        let removed = try await library.journalWorkspace(journalID: initial.day.id).revision
        #expect(removed.photoIDs == [ids[1]] && removed.cells?.map(\.photoIDs) == [[ids[1]], [], []])
        #expect(removed.cells?.contains { $0.text == "남길 메모" } == true && removed.sources == saved.sources)
        #expect(try await library.removePhotosFromTripJournals(tripID: trip.trip.id, photoIDs: [ids[0]]).isEmpty)

        let restored = try await library.restoreTripJournals(removals)
        #expect(restored.count == 1)
        let back = try await library.journalWorkspace(journalID: initial.day.id).revision
        #expect(back.cells == saved.cells && back.photoIDs == saved.photoIDs && back.restoredFromID == saved.id)
        // A record written in since is left as it is.
        #expect(try await library.restoreTripJournals(removals).isEmpty)
    }
}

struct JournalRestorePointTests {
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    private func entry(_ seconds: TimeInterval, edit: Bool = true) -> JournalRestorePoints.Entry {
        .init(id: UUID(), createdAt: t0.addingTimeInterval(seconds), isEdit: edit)
    }

    @Test func firstRecordAndTheRecordBeforeThisWritingSurviveAnyNumberOfAutosaves() {
        let first = entry(0, edit: false)
        let yesterday = (1...5).map { entry(3_600 + Double($0)) }            // an earlier spell of writing
        let autosaves = (1...200).map { entry(90_000 + Double($0)) }          // this spell: a save every second
        let history = [first] + yesterday + autosaves
        let points = JournalRestorePoints.select(history: history, currentID: autosaves.last!.id, sessionStartID: yesterday.last!.id)
        #expect(points.last == .init(id: first.id, createdAt: first.createdAt, role: .first))
        #expect(points.contains { $0.id == yesterday.last!.id && $0.role == .beforeSession })
        #expect(!points.contains { $0.id == autosaves.last!.id })
        // 200 saves within four minutes add nothing between the named points.
        #expect(points.count == 2)
        #expect(points.map(\.createdAt) == points.map(\.createdAt).sorted(by: >))
    }

    @Test func longWritingIsThinnedAndTheEndOfEachSpellIsKept() {
        let first = entry(0, edit: false)
        let spellA = stride(from: 100.0, through: 2_500, by: 30).map { entry($0) }   // 40 minutes, a save every 30 s
        let restored = entry(10_000, edit: false)
        let spellB = [entry(20_000), entry(20_001), entry(20_002)]
        let history = [first] + spellA + [restored] + spellB
        let points = JournalRestorePoints.select(history: history, currentID: spellB.last!.id, sessionStartID: restored.id, spacing: 600, limit: 10)
        let saved = points.filter { $0.role == .saved }
        #expect(saved.first?.id == spellA.last!.id)                                   // the end of the earlier spell
        #expect(saved.count == 5 && saved.count < spellA.count)
        #expect(zip(saved, saved.dropFirst()).allSatisfy { $0.createdAt.timeIntervalSince($1.createdAt) >= 600 })
        #expect(points.first?.role == .beforeSession && points.last?.role == .first)
        // The current record is never offered, and one record is never offered twice.
        #expect(Set(points.map(\.id)).count == points.count)
        let limited = JournalRestorePoints.select(history: history, currentID: spellB.last!.id, sessionStartID: nil, spacing: 600, limit: 2)
        #expect(limited.filter { $0.role == .saved }.count == 2 && limited.last?.role == .first)
    }

    @Test func aDayJustStartedOffersNothingAndTimesReadShort() {
        let only = entry(0, edit: false)
        #expect(JournalRestorePoints.select(history: [only], currentID: only.id, sessionStartID: only.id).isEmpty)
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "Asia/Seoul")!
        let now = calendar.date(from: .init(year: 2026, month: 11, day: 17, hour: 15, minute: 0))!
        func at(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
            calendar.date(from: .init(year: year, month: month, day: day, hour: hour, minute: minute))!
        }
        #expect(JournalRestorePoints.timeText(at(2026, 11, 17, 14, 32), now: now, calendar: calendar) == "오늘 14:32")
        #expect(JournalRestorePoints.timeText(at(2026, 11, 16, 9, 5), now: now, calendar: calendar) == "어제 09:05")
        #expect(JournalRestorePoints.timeText(at(2026, 11, 3, 23, 59), now: now, calendar: calendar) == "11월 3일 23:59")
        #expect(JournalRestorePoints.timeText(at(2025, 12, 31, 8, 0), now: now, calendar: calendar) == "2025년 12월 31일 08:00")
    }
}
