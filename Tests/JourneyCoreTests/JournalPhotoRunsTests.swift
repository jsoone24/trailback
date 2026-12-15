import Foundation
import Testing
@testable import JourneyCore

/// Photo blocks as runs of the day's photos in capture order. Synthetic photo ids and times only.
struct JournalPhotoRunsTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    /// `count` photos a minute apart, from `minute` on.
    private func photos(_ count: Int) -> [UUID] { (0..<count).map { _ in UUID() } }
    private func times(_ ids: [UUID], from minute: Int = 0) -> [UUID: Date] {
        Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($0.element, start.addingTimeInterval(Double(minute + $0.offset) * 60)) })
    }
    private func pool(_ ids: [UUID], title: String = "10:00") -> JournalCell {
        JournalCell(kind: .photoGroup, title: title, photoIDs: ids, coverPhotoID: ids.first, origin: .sourceDraft)
    }
    private func day(_ groups: [[UUID]], times: [UUID: Date]) -> JournalPhotoDay {
        JournalPhotoDay(photoIDs: groups.flatMap { $0 }, groups: groups, times: times)
    }
    private func shape(_ runs: [JournalPhotoRuns.Run]) -> [String] {
        runs.map { run in
            switch run {
            case .app(let ids, let group): "app\(group):\(ids.count)"
            case .owner(_, let ids): "own:\(ids.count)"
            }
        }
    }

    @Test func anOwnersBlockInTheMiddleOfAGroupCutsItIntoBeforeBlockAndAfter() throws {
        let a = photos(5), clock = times(a)
        let groups = [a]
        var notebook = try JournalNotebook(cells: [pool(a)])
        try notebook.makeRun(from: a[2], to: a[2], in: day(groups, times: clock))
        let runs = notebook.runs(in: day(groups, times: clock))
        #expect(shape(runs) == ["app0:2", "own:1", "app0:2"])
        #expect(runs.map(\.photoIDs) == [[a[0], a[1]], [a[2]], [a[3], a[4]]])
        // The new block is the owner's and has no name the app could take for one of its own.
        let block = try #require(notebook.cells.first { $0.id == runs[1].cellID })
        #expect(block.origin == .human && block.title.isEmpty && !block.isItineraryPhotos && JournalPhotoRuns.isRun(block))
        // The record follows capture order: the block stands between the two parts of the app's group.
        #expect(notebook.cells.map(\.photoIDs) == [[a[0], a[1]], [a[2]], [a[3], a[4]]])
        #expect(JournalItineraryLayout(cells: notebook.cells).claimedPhotoIDs == [a[2]])
    }

    @Test func startingANewBlockAtAPhotoTakesTheRestOfItsRun() throws {
        let a = photos(4), clock = times(a)
        var notebook = try JournalNotebook(cells: [pool(a)])
        let photoDay = day([a], times: clock)
        // Not at the run's first photo: a run already starts there.
        #expect(throws: JournalError.self) { try notebook.cutRun(at: a[0], in: photoDay) }
        try notebook.cutRun(at: a[2], in: photoDay)
        #expect(shape(notebook.runs(in: photoDay)) == ["app0:2", "own:2"])
        // Cutting the owner's block again splits it; its title and text stay with the first part.
        let first = try #require(notebook.runs(in: photoDay)[1].cellID)
        var named = try #require(notebook.cells.first { $0.id == first }); named.text = "점심"
        try notebook.update(named)
        try notebook.cutRun(at: a[3], in: photoDay)
        let runs = notebook.runs(in: photoDay)
        #expect(shape(runs) == ["app0:2", "own:1", "own:1"] && runs[1].cellID == first)
        #expect(notebook.cells.first { $0.id == first }?.text == "점심" && notebook.cells.first { $0.id == runs[2].cellID }?.text == "")
    }

    @Test func mergingJoinsTheAppsRunsAnAppRunAndABlockOrTwoBlocks() throws {
        let a = photos(2), b = photos(3)
        let clock = times(a).merging(times(b, from: 30)) { first, _ in first }
        let groups = [a, b], photoDay = day(groups, times: clock)
        // Two of the app's groups make a new block of the owner's.
        var apps = try JournalNotebook(cells: [pool(a), pool(b, title: "10:30–10:32")])
        try apps.mergeRun(withNext: a[0], in: photoDay)
        #expect(shape(apps.runs(in: photoDay)) == ["own:5"])
        // An owner's block takes in the app run before it and keeps its name.
        let own = JournalCell(kind: .photoGroup, title: "바닷가", photoIDs: [b[1]], coverPhotoID: b[1])
        var mixed = try JournalNotebook(cells: [pool(a), pool([b[0]]), own, pool([b[2]])])
        #expect(shape(mixed.runs(in: photoDay)) == ["app0:2", "app1:1", "own:1", "app1:1"])
        try mixed.mergeRun(withNext: b[0], in: photoDay)
        let runs = mixed.runs(in: photoDay)
        #expect(shape(runs) == ["app0:2", "own:2", "app1:1"] && runs[1].cellID == own.id)
        #expect(mixed.cells.first { $0.id == own.id }?.title == "바닷가")
        // Two blocks of the owner's: the first keeps its title, the second's title and text follow its text.
        let first = JournalCell(kind: .photoGroup, text: "첫 글", photoIDs: [a[1]], coverPhotoID: a[1])
        let second = JournalCell(kind: .photoGroup, title: "둘째", text: "둘째 글", photoIDs: [b[0]], coverPhotoID: b[0])
        var owners = try JournalNotebook(cells: [pool([a[0]]), first, second, pool([b[1], b[2]])])
        try owners.mergeRun(withNext: a[1], in: photoDay)
        let merged = try #require(owners.cells.first { $0.id == first.id })
        #expect(merged.photoIDs == [a[1], b[0]] && merged.text == "첫 글\n\n둘째\n\n둘째 글")
        #expect(!owners.cells.contains { $0.id == second.id })
        #expect(shape(owners.runs(in: photoDay)) == ["app0:1", "own:2", "app1:2"])
        // The day's last run has nothing after it to merge with.
        #expect(throws: JournalError.self) { try owners.mergeRun(withNext: b[2], in: photoDay) }
    }

    @Test func onlyAPhotoAtARunsEdgeMovesAndOnlyToTheRunBesideIt() throws {
        let a = photos(3), b = photos(2)
        let clock = times(a).merging(times(b, from: 30)) { first, _ in first }
        let photoDay = day([a, b], times: clock)
        let own = JournalCell(kind: .photoGroup, title: "", photoIDs: [b[0], b[1]], coverPhotoID: b[0])
        var notebook = try JournalNotebook(cells: [pool(a), own])
        #expect(shape(notebook.runs(in: photoDay)) == ["app0:3", "own:2"])
        // A photo in the middle of its run stays where it is.
        #expect(throws: JournalError.self) { try notebook.shiftEdge([a[1]], toward: .next, in: photoDay) }
        #expect(throws: JournalError.self) { try notebook.shiftEdge([a[2]], toward: .previous, in: photoDay) }
        // The last photo of the app's run goes to the owner's block after it: only the boundary moves.
        try notebook.shiftEdge([a[2]], toward: .next, in: photoDay)
        #expect(notebook.runs(in: photoDay).map(\.photoIDs) == [[a[0], a[1]], [a[2], b[0], b[1]]])
        #expect(notebook.cells.first { $0.id == own.id }?.photoIDs == [a[2], b[0], b[1]])
        // And back: a photo of the app's group goes back to it.
        try notebook.shiftEdge([a[2]], toward: .previous, in: photoDay)
        #expect(notebook.runs(in: photoDay).map(\.photoIDs) == [a, b])
        // Between two of the app's groups, the group that takes a photo of the other becomes a block.
        var apps = try JournalNotebook(cells: [pool(a), pool(b)])
        try apps.shiftEdge([b[0]], toward: .previous, in: photoDay)
        #expect(shape(apps.runs(in: photoDay)) == ["own:4", "app1:1"])
        // Nothing before the day's first run.
        #expect(throws: JournalError.self) { try apps.shiftEdge([a[0]], toward: .previous, in: photoDay) }
    }

    @Test func takingABlockApartGivesItsPhotosBackAndKeepsItsWritingAsAMemo() throws {
        let a = photos(4), clock = times(a), photoDay = day([a], times: clock)
        var notebook = try JournalNotebook(cells: [pool(a)])
        try notebook.makeRun(from: a[1], to: a[2], in: photoDay)
        let id = try #require(notebook.runs(in: photoDay)[1].cellID)
        var block = try #require(notebook.cells.first { $0.id == id }); block.text = "다리 위에서"
        try notebook.update(block)
        try notebook.unmakeRun(cellID: id, times: clock)
        #expect(notebook.runs(in: photoDay).map(\.photoIDs) == [a])
        let memo = try #require(notebook.cells.first { $0.id == id })
        #expect(memo.kind == .note && memo.text == "다리 위에서" && memo.photoIDs.isEmpty)
        // The memo stands in front of the photo the block began with.
        let layout = JournalItineraryLayout(cells: notebook.cells)
        #expect(layout.slots.first?.cells.map(\.id) == [id] && layout.itineraryPhotoIDs[layout.slots[0].photoOffset] == a[1])
        // A block with nothing written in it goes altogether.
        try notebook.makeRun(from: a[0], to: a[0], in: photoDay)
        let empty = try #require(notebook.runs(in: photoDay).first?.cellID)
        try notebook.unmakeRun(cellID: empty, times: clock)
        #expect(!notebook.cells.contains { $0.id == empty })
    }

    @Test func aBlockLeftApartByACorrectedTimeComesApartAndKeepsItsWordsInFront() throws {
        let a = photos(5), clock = times(a)
        let own = JournalCell(kind: .photoGroup, title: "골목", text: "저녁 산책", photoIDs: [a[1], a[2]], coverPhotoID: a[1])
        let notebook = try JournalNotebook(cells: [pool([a[0]]), own, pool([a[3], a[4]])])
        #expect(try notebook.normalizedRuns(times: clock) == notebook)
        // a[2]'s time was corrected to after a[4]: the block's two photos are no longer next to each other.
        var corrected = clock; corrected[a[2]] = start.addingTimeInterval(10 * 60)
        let normalized = try notebook.normalizedRuns(times: corrected)
        let blocks = normalized.cells.filter(JournalPhotoRuns.isRun)
        #expect(blocks.map(\.photoIDs) == [[a[1]], [a[2]]])
        #expect(blocks[0].id == own.id && blocks[0].title == "골목" && blocks[0].text == "저녁 산책" && blocks[1].text.isEmpty && blocks[1].title.isEmpty)
        #expect(normalized.cells.flatMap(\.photoIDs) == [a[0], a[1], a[3], a[4], a[2]])
        // A record without the owner's blocks is left as it is.
        let plain = try JournalNotebook(cells: [pool([a[3]]), pool([a[0]])])
        #expect(try plain.normalizedRuns(times: corrected) == plain)
    }

    @Test func theOwnersBlockSurvivesTheAppGroupingTheDayAgainDifferently() throws {
        let a = photos(5)
        let own = JournalCell(kind: .photoGroup, title: "", photoIDs: [a[1], a[2]], coverPhotoID: a[1])
        let cells = [pool([a[0]]), own, pool([a[3], a[4]])]
        // One group for the whole day, then (after 동선 계산 placed the photos again) two groups.
        let once = JournalPhotoRuns.runs(dayPhotoIDs: a, groups: [a], cells: cells)
        let again = JournalPhotoRuns.runs(dayPhotoIDs: a, groups: [[a[0], a[1]], [a[2], a[3], a[4]]], cells: cells)
        #expect(shape(once) == ["app0:1", "own:2", "app0:2"] && shape(again) == ["app0:1", "own:2", "app1:2"])
        #expect(once[1] == again[1])
        // A photo of the block hidden from the day leaves the block where its other photo is.
        let shown = JournalPhotoRuns.runs(dayPhotoIDs: a.filter { $0 != a[1] }, groups: [a.filter { $0 != a[1] }], cells: cells)
        #expect(shape(shown) == ["app0:1", "own:1", "app0:2"])
    }

    @Test func aMemoPlacedInFrontOfABlocksFirstPhotoStandsBeforeTheBlock() throws {
        let a = photos(4), clock = times(a)
        var notebook = try JournalNotebook(cells: [pool(a)])
        try notebook.makeRun(from: a[2], to: a[3], in: day([a], times: clock))
        let memo = JournalCell(kind: .note, text: "블록 앞")
        try notebook.insertInItinerary(memo, before: a[2], times: clock)
        let index = try #require(notebook.cells.firstIndex { $0.id == memo.id })
        #expect(JournalPhotoRuns.isRun(notebook.cells[index + 1]) && notebook.cells[index + 1].photoIDs.first == a[2])
        // A photo block is never moved like a memo.
        let block = notebook.cells[index + 1]
        #expect(throws: JournalError.self) { try notebook.moveInItinerary(cellID: block.id, before: a[0], times: clock) }
    }

    @Test func theBookAndTheItineraryLayoutTreatTheOwnersBlockAsARunAtItsTime() throws {
        let a = photos(4), clock = times(a)
        // Saved before blocks followed time: the owner's block sits at the end of the record, after a memo
        // written in front of it.
        let own = JournalCell(kind: .photoGroup, title: "내 묶음", photoIDs: [a[1]], coverPhotoID: a[1])
        let note = JournalCell(kind: .note, text: "묶음 앞 메모")
        let notebook = try JournalNotebook(cells: [pool([a[0], a[2], a[3]]), note, own])
        let printed = notebook.cellsInCaptureOrder(times: clock)
        #expect(printed.map(\.photoIDs) == [[a[0]], [], [a[1]], [a[2], a[3]]])
        #expect(printed[1].id == note.id && printed[2].id == own.id)
        let layout = JournalItineraryLayout(cells: notebook.cells)
        #expect(layout.claimedPhotoIDs == [a[1]] && layout.slots.flatMap(\.cells).map(\.id) == [note.id])
    }

    @Test func removingPhotosDropsAnOwnersBlockLeftEmptyWithoutWords() throws {
        let a = photos(3)
        let bare = JournalCell(kind: .photoGroup, title: "", photoIDs: [a[1]], coverPhotoID: a[1])
        let written = JournalCell(kind: .photoGroup, title: "", text: "남길 글", photoIDs: [a[2]], coverPhotoID: a[2])
        let named = JournalCell(kind: .photoGroup, title: "바다", photoIDs: [a[0]], coverPhotoID: a[0], origin: .human)
        let notebook = try JournalNotebook(cells: [pool([a[0]]), bare, written]).removingPhotos([a[1], a[2]])
        #expect(notebook.cells.map(\.id) == [notebook.cells[0].id, written.id] && notebook.cells[1].photoIDs.isEmpty)
        // A block with writing left without photos stays as a memo, never as an empty photo block.
        #expect(notebook.cells[1].kind == .note && notebook.cells[1].coverPhotoID == nil)
        let titled = try JournalNotebook(cells: [named]).removingPhotos([a[0]])
        #expect(titled.cells.map(\.kind) == [.note] && titled.cells[0].title == "바다")
    }

    @Test func movingAPhotoIntoABlockNeverTrapsWhenTheBlockHoldsAPhotoTheDayDoesNotTime() throws {
        let a = photos(2), b = photos(2), elsewhere = UUID()
        let clock = times(a).merging(times(b, from: 30)) { first, _ in first }
        let photoDay = day([a, b], times: clock)
        // The block also holds a photo now shown on another day: it has no time in this day.
        var own = JournalCell(kind: .photoGroup, title: "", photoIDs: a + [elsewhere], coverPhotoID: a[0]); own.ownerRun = true
        var notebook = try JournalNotebook(cells: [own, pool(b)])
        try notebook.shiftEdge([b[0]], toward: .previous, in: photoDay)
        #expect(notebook.runs(in: photoDay).map(\.photoIDs) == [a + [b[0]], [b[1]]])
        // The photo without a time stays in the block; it splits nothing.
        #expect(notebook.cells.first { $0.id == own.id }?.photoIDs.contains(elsewhere) == true)
        #expect(notebook.cells.filter(JournalPhotoRuns.isRun).count == 1)
    }

    @Test func anEditAfterATimeCorrectionStartsFromTheRecordInTimeOrder() throws {
        let a = photos(3), b = photos(2)
        var clock = times(a).merging(times(b, from: 30)) { first, _ in first }
        var notebook = try JournalNotebook(cells: [pool(a), pool(b, title: "10:30")])
        try notebook.mergeRun(withNext: a[0], in: day([a, b], times: clock))
        try notebook.cutRun(at: b[0], in: day([a, b], times: clock))
        // a[2]'s time was corrected to between b[0] and b[1] while the record stayed open.
        clock[a[2]] = start.addingTimeInterval(30.5 * 60)
        let corrected = day([[a[0], a[1]], [b[0], a[2], b[1]]], times: clock)
        try notebook.shiftEdge([b[0]], toward: .previous, in: corrected)
        let runs = notebook.runs(in: corrected)
        #expect(runs.first?.photoIDs == [a[0], a[1], b[0]])
        #expect(runs.flatMap(\.photoIDs) == [a[0], a[1], b[0], a[2], b[1]])
    }

    @Test func aBlockOfTheOwnersStaysOneWhateverItIsNamed() throws {
        let a = photos(5), clock = times(a), photoDay = day([a], times: clock)
        var notebook = try JournalNotebook(cells: [pool(a)])
        try notebook.makeRun(from: a[1], to: a[3], in: photoDay)
        let id = try #require(notebook.runs(in: photoDay)[1].cellID)
        for title in ["사진", "10:05", "10:01–10:03", "시각 미확인"] {
            var block = try #require(notebook.cells.first { $0.id == id }); block.title = title
            var named = notebook; try named.update(block)
            #expect(shape(named.runs(in: photoDay)) == ["app0:1", "own:3", "app0:1"])
            #expect(JournalPhotoRuns.isRun(block) && !block.isItineraryPhotos)
        }
        // A block saved before the marker, named like the app's, is still read as the app's.
        let legacy = JournalCell(kind: .photoGroup, title: "10:05", photoIDs: [a[0]], origin: .human)
        #expect(legacy.isItineraryPhotos)
    }

    @Test func theSameRecordLaidOutTwiceGivesTheSameBlocks() throws {
        let a = photos(5), clock = times(a)
        var own = JournalCell(kind: .photoGroup, title: "골목", photoIDs: [a[1], a[2]], coverPhotoID: a[1]); own.ownerRun = true
        let notebook = try JournalNotebook(cells: [pool([a[0]]), own, pool([a[3], a[4]])])
        var corrected = clock; corrected[a[2]] = start.addingTimeInterval(10 * 60)
        // What the screen shows and what the next edit starts from are the same blocks, ids included.
        let once = try notebook.normalizedRuns(times: corrected), twice = try notebook.normalizedRuns(times: corrected)
        #expect(once == twice && once.cells.filter(JournalPhotoRuns.isRun).count == 2)
        #expect(try once.normalizedRuns(times: corrected) == once)
    }

    @Test func aBlockWhosePhotosTheDayDoesNotShowStandsAmongTheMemos() throws {
        let a = photos(3)
        var own = JournalCell(kind: .photoGroup, title: "숨긴 사진", text: "글", photoIDs: [a[1]], coverPhotoID: a[1]); own.ownerRun = true
        let cells = [pool([a[0]]), own, pool([a[2]])]
        // Every photo of the block hidden: it is no run of the day, yet its writing shows in front of the next photo.
        #expect(JournalPhotoRuns.runs(dayPhotoIDs: [a[0], a[2]], groups: [[a[0], a[2]]], cells: cells).count == 1)
        let layout = JournalItineraryLayout(cells: cells, shownPhotoIDs: [a[0], a[2]])
        #expect(layout.slots.flatMap(\.cells).map(\.id) == [own.id] && layout.claimedPhotoIDs == [a[1]])
        #expect(layout.placements(rowOf: [a[0]: 0, a[2]: 1]).before[1]?.map(\.id) == [own.id])
        // Shown, it is a run as before and no memo.
        #expect(JournalItineraryLayout(cells: cells, shownPhotoIDs: Set(a)).slots.isEmpty)
    }

    @Test func aStretchOfPhotosIsRefusedAsABlockOnlyWhereTheEditWouldRefuseIt() throws {
        let a = photos(6), clock = times(a), photoDay = day([a], times: clock)
        var notebook = try JournalNotebook(cells: [pool(a)])
        try notebook.makeRun(from: a[2], to: a[3], in: photoDay)
        let runs = notebook.runs(in: photoDay)
        #expect(JournalPhotoRuns.makeRunRefusal(Set(a[0...1]), runs: runs) == nil)
        #expect(JournalPhotoRuns.makeRunRefusal(Set(a[1...4]), runs: runs) == nil)
        #expect(JournalPhotoRuns.makeRunRefusal([a[2]], runs: runs) == nil)
        #expect(JournalPhotoRuns.makeRunRefusal(Set(a[2...3]), runs: runs) != nil)
        #expect(JournalPhotoRuns.makeRunRefusal(Set(a[1...2]), runs: runs) != nil)
        #expect(throws: JournalError.self) { try notebook.makeRun(from: a[1], to: a[2], in: photoDay) }
    }

    @Test func theBookKeepsTheOrderOfARecordWithoutTheOwnersBlocks() throws {
        let a = photos(2)
        let untimed = JournalCell(kind: .photoGroup, title: "시각 미확인", photoIDs: [a[0]], coverPhotoID: a[0], origin: .sourceDraft)
        let notebook = try JournalNotebook(cells: [untimed, pool([a[1]])])
        #expect(notebook.cellsInCaptureOrder(times: [a[1]: start]) == notebook.cells)
    }

    @Test func theOwnersBlockSurvivesASourceRefresh() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        _ = try f.photo("Airport.jpg"); _ = try f.photo("Meal.jpg"); _ = try f.photo("Gate.jpg")
        let library = try LibrarySession.create(at: f.library, title: "Generated runs")
        _ = try await library.reference(folder: f.source)
        let photos = try await library.snapshot().photos
        let trip = try await library.saveTrip(title: "Generated trip", start: TripTests.start, end: TripTests.start.addingTimeInterval(86400),
            timeZoneID: "UTC", photoIDs: photos.map(\.id), evidenceSourceIDs: [])
        let initial = try await library.startJournalDay(tripID: trip.trip.id, day: "2026-06-14")
        let ids = initial.revision.photoIDs
        let own = JournalCell(kind: .photoGroup, title: "", text: "직접 묶음", photoIDs: [ids[1]], coverPhotoID: ids[1])
        let notebook = try JournalNotebook(cells: [pool([ids[0]]), own, pool([ids[2]])])
        let saved = try await library.saveJournalNotebook(journalID: initial.day.id, expectedRevisionID: initial.revision.id, title: "하루", notebook: notebook)
        let preview = try await library.previewJournalSourceRefresh(journalID: initial.day.id)
        let refreshed = try await library.refreshJournalSources(journalID: initial.day.id, expectedRevisionID: saved.id, expectedSourceSignature: preview.sourceSignature)
        #expect(refreshed.cells == saved.cells && refreshed.cells?.contains { $0.id == own.id && $0.photoIDs == [ids[1]] && $0.text == "직접 묶음" } == true)
        let reopened = try LibrarySession.open(at: f.library)
        #expect(try await reopened.journalWorkspace(journalID: initial.day.id).revision.cells?.filter(JournalPhotoRuns.isRun).map(\.id) == [own.id])
    }

    @Test func aBlockCutInTwoKeepsHowTheMapShowsItsPhotos() throws {
        let a = photos(6), clock = times(a), photoDay = day([a], times: clock)
        var notebook = try JournalNotebook(cells: [pool(a)])
        try notebook.setMapPlacement(.spread, forRunHolding: a[0], in: photoDay)
        try notebook.cutRun(at: a[3], in: photoDay)
        let runs = notebook.runs(in: photoDay)
        #expect(shape(runs) == ["own:3", "own:3"])
        #expect(runs.compactMap { run in notebook.cells.first { $0.id == run.cellID }?.mapPlacement } == [.spread, .spread])
        // Gathered at one photo's place: only the part holding that photo stays gathered there.
        try notebook.setMapPlacement(.at(photoID: a[4]), forRunHolding: a[3], in: photoDay)
        try notebook.cutRun(at: a[4], in: photoDay)
        let parts = notebook.runs(in: photoDay).compactMap { run in notebook.cells.first { $0.id == run.cellID } }
        #expect(parts.map(\.photoIDs.count) == [3, 1, 2])
        #expect(parts.map(\.mapPlacement) == [.spread, nil, .at(photoID: a[4])])
    }

    @Test func noEmptyBlockIsShownWhenABlockHasNeitherShownPhotosNorWriting() throws {
        let a = photos(3)
        var hidden = JournalCell(kind: .photoGroup, title: "", photoIDs: [a[1]], coverPhotoID: a[1]); hidden.ownerRun = true
        var empty = JournalCell(kind: .photoGroup, title: ""); empty.ownerRun = true
        let memo = JournalCell(kind: .note, text: "메모")
        let cells = [pool([a[0]]), hidden, empty, memo, pool([a[2]])]
        // Every photo of the unwritten block hidden, and a photo block left with nothing: neither shows.
        let layout = JournalItineraryLayout(cells: cells, shownPhotoIDs: [a[0], a[2]])
        #expect(layout.slots.flatMap(\.cells).map(\.id) == [memo.id])
        // The hidden block's photo is still its own, so the app's groups do not take it.
        #expect(layout.claimedPhotoIDs == [a[1]])
        #expect(JournalItineraryLayout(cells: cells).slots.flatMap(\.cells).map(\.id) == [memo.id])
    }

    @Test func aRunEditLeavesNoEmptyPhotoBlockInTheRecord() throws {
        let a = photos(4), clock = times(a), photoDay = day([a], times: clock)
        var bare = JournalCell(kind: .photoGroup, title: ""); bare.ownerRun = true
        var written = JournalCell(kind: .photoGroup, title: "골목", text: "걸었다"); written.ownerRun = true
        var notebook = try JournalNotebook(cells: [pool([a[0], a[1]]), bare, written, pool([a[2], a[3]])])
        try notebook.makeRun(from: a[2], to: a[3], in: photoDay)
        // An owner's photo block already without photos: with writing it is a memo now, without it it is gone.
        #expect(!notebook.cells.contains { $0.id == bare.id })
        let memo = try #require(notebook.cells.first { $0.id == written.id })
        #expect(memo.kind == .note && memo.title == "골목" && memo.text == "걸었다" && memo.photoIDs.isEmpty)
        #expect(!notebook.cells.contains { $0.kind == .photoGroup && $0.photoIDs.isEmpty })
        // Moving every photo out of a block of the owner's (into another) leaves no block behind either.
        try notebook.makeRun(from: a[0], to: a[1], in: photoDay)
        try notebook.mergeRun(withNext: a[0], in: photoDay)
        #expect(notebook.runs(in: photoDay).compactMap(\.cellID).count == 1)
        #expect(!notebook.cells.contains { $0.kind == .photoGroup && $0.photoIDs.isEmpty })
    }

    @Test func anEmptiedBlockWithReferencesStaysAsAMemoThatShows() throws {
        let a = photos(3), clock = times(a), photoDay = day([a], times: clock)
        var cited = JournalCell(kind: .photoGroup, title: "", visitIDs: [UUID()]); cited.ownerRun = true
        var notebook = try JournalNotebook(cells: [pool([a[0]]), cited, pool([a[1], a[2]])])
        try notebook.makeRun(from: a[1], to: a[2], in: photoDay)
        // Its references stay in the record, in a memo the itinerary shows; no empty photo block is left.
        let memo = try #require(notebook.cells.first { $0.id == cited.id })
        #expect(memo.kind == .note && memo.visitIDs == cited.visitIDs && memo.ownerRun == nil)
        #expect(!notebook.cells.contains { $0.kind == .photoGroup && $0.photoIDs.isEmpty })
        #expect(JournalItineraryLayout(cells: notebook.cells, shownPhotoIDs: Set(a)).slots.flatMap(\.cells).map(\.id).contains(cited.id))
        // An older empty photo block that holds references is not left out of the itinerary either.
        let layout = JournalItineraryLayout(cells: [pool([a[0]]), cited, pool([a[1], a[2]])], shownPhotoIDs: Set(a))
        #expect(layout.slots.flatMap(\.cells).map(\.id) == [cited.id])
    }

    @Test func openingARecordRewritesNoBlockAndAWrittenBlockStaysWhileItIsEmptied() throws {
        let a = photos(3), clock = times(a)
        var owned = JournalCell(kind: .photoGroup, title: "", photoIDs: [a[1], a[2]], coverPhotoID: a[1]); owned.ownerRun = true
        var bare = JournalCell(kind: .photoGroup, title: ""); bare.ownerRun = true
        let notebook = try JournalNotebook(cells: [pool([a[0]]), owned, bare])
        // Laid out again (as a record is when it opens or is saved), nothing is turned into a memo or dropped.
        #expect(try notebook.normalizedRuns(times: clock).cells.contains { $0.id == bare.id })
        // A block shown for writing whose photos are all off the day stays while its words are deleted.
        let hidden = JournalItineraryLayout(cells: [pool([a[0]]), owned], shownPhotoIDs: [a[0]])
        #expect(hidden.slots.isEmpty)
        let kept = JournalItineraryLayout(cells: [pool([a[0]]), owned], shownPhotoIDs: [a[0]], keeping: [owned.id])
        #expect(kept.slots.flatMap(\.cells).map(\.id) == [owned.id])
    }

    @Test func choosingHowTheMapShowsAnAppGroupMakesItABlockThatTheResetKeeps() throws {
        let a = photos(4), clock = times(a), photoDay = day([a], times: clock)
        let before = try JournalNotebook(cells: [pool(a)])
        var notebook = before
        // 한 곳으로 모으기 on the app's own group: a block of its photos, gathered at the chosen one.
        try notebook.setMapPlacement(.at(photoID: a[2]), forRunHolding: a[0], in: photoDay)
        #expect(shape(notebook.runs(in: photoDay)) == ["own:4"])
        let cell = try #require(notebook.cells.first { JournalPhotoRuns.isRun($0) && $0.origin == .human })
        #expect(cell.mapPlacement == .at(photoID: a[2]))
        // 앱 판단으로 되돌리기 leaves the choice to the app, and the block stays the owner's (⌘Z, which
        // restores the whole notebook from before, is what undoes the block).
        try notebook.setMapPlacement(nil, forRunHolding: a[1], in: photoDay)
        #expect(shape(notebook.runs(in: photoDay)) == ["own:4"])
        #expect(notebook.cells.first { $0.id == cell.id }?.mapPlacement == nil)
        #expect(notebook != before)
    }
}
