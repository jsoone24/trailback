import Foundation
import Testing
@testable import Journey
@testable import JourneyCore

/// Writing asked for in the itinerary while other work runs waits for it instead of being dropped, and a
/// memo added and left without a word goes again.
@Suite(.serialized) @MainActor struct InlineJournalOpeningTests {
    private struct Fixture { let store: ArchiveStore; let days: [TripRecallDay]; let root: URL }
    private func fixture() async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-inline-open-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let session = try LibrarySession.create(at: root.appendingPathComponent("Test.journeylibrary"), title: "기록")
        let start = Date(timeIntervalSince1970: 1_781_395_200)
        let trip = try await session.saveTrip(title: "여행", start: start, end: start.addingTimeInterval(2 * 86400 - 1), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        let store = ArchiveStore()
        store.session = session
        store.snapshot = try await session.snapshot()
        store.navigation = "trips"
        store.selectedTripID = trip.trip.id
        store.tripWorkspace = try await session.tripWorkspace(tripID: trip.trip.id)
        let days = try TripRecallDay.days(for: trip.trip)
        #expect(days.count == 2)
        return Fixture(store: store, days: days, root: root)
    }
    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(25)) }
    }
    private func notes(_ draft: JournalEditorDraft?) -> Int { draft?.notebookEditingCells.filter { $0.kind == .note }.count ?? 0 }

    @Test func writingAskedForWhileWorkRunsOpensWhenTheWorkEnds() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store
        // Work that leaves the window usable, as the days recalculated after a photo leaves the trip.
        store.perform(blocksWindow: false) { try await Task.sleep(for: .milliseconds(300)) }
        store.startInlineJournal(f.days[0], insert: .note, before: nil)
        #expect(store.isBusy && store.journalEditorDraft == nil && store.status == "진행 중인 작업이 끝나면 하루 기록을 엽니다…")
        try await waitUntil { store.journalEditorDraft != nil }
        let draft = try #require(store.inlineJournalDraft(for: f.days[0]))
        #expect(notes(draft) == 1 && store.status.isEmpty)

        // Another day asked for while work runs: the open record is saved and steps aside, and the
        // other day's record opens once the work ends.
        store.perform(blocksWindow: false) { try await Task.sleep(for: .milliseconds(300)) }
        store.startInlineJournal(f.days[1], insert: .note, before: nil)
        try await waitUntil { store.inlineJournalDraft(for: f.days[1]) != nil }
        #expect(notes(store.inlineJournalDraft(for: f.days[1])) == 1)
        // The memo added on the first day and left empty did not go into its saved record.
        let saved = try #require(store.journalState?.days.first { $0.day == f.days[0].id })
        #expect(store.journalState?.revision(for: saved.id)?.cells?.contains { $0.kind == .note } != true)
    }

    @Test func aSecondDropWhileTheRecordOpensLandsToo() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store
        var landed = 0
        store.startInlineJournal(f.days[0], insert: nil, before: nil) { _ in landed += 1 }
        #expect(store.journalOpening)
        store.startInlineJournal(f.days[0], insert: nil, before: nil) { _ in landed += 1 }
        try await waitUntil { landed == 2 }
        #expect(landed == 2 && !store.journalOpening)
    }

    /// The record never shows half open: once it is there it has its blocks, so a memo asked for the
    /// moment it appears lands, and so does one asked for while it opens, with no error for the owner.
    @Test func aRecordShowsOnlyWithItsBlocksAndASecondMemoWaitsForIt() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store
        store.startInlineJournal(f.days[0], insert: .note, before: nil)
        #expect(store.journalOpening)
        store.startInlineJournal(f.days[0], insert: .note, before: nil)
        var halfOpen = false, asked = false
        for _ in 0..<20_000 where store.journalOpening || !asked {
            if let draft = store.inlineJournalDraft(for: f.days[0]) {
                if draft.notebook == nil { halfOpen = true }
                if !asked { asked = true; store.startInlineJournal(f.days[0], insert: .note, before: nil) }
            }
            await Task.yield()
        }
        try await waitUntil { notes(store.inlineJournalDraft(for: f.days[0])) == 3 }
        #expect(!halfOpen && asked && notes(store.inlineJournalDraft(for: f.days[0])) == 3)
        #expect(store.journalError.isEmpty && store.currentStatusFailure == nil && !store.journalOpening)
    }

    /// Opening another library with a day record's writing unsaved saves it first, as quitting does,
    /// and then asks again instead of stopping with a message.
    @Test func anotherLibraryWaitsOnlyForTheOpenRecordToSave() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store
        let first = try #require(store.session)
        store.startInlineJournal(f.days[0], insert: nil, before: nil)
        try await waitUntil { store.journalEditorDraft != nil }
        let draft = try #require(store.journalEditorDraft)
        let note = JournalCell(kind: .note)
        draft.edit("글 추가", store: store, undoManager: nil) { try $0.insert(note, at: $0.cells.count) }
        var cell = try #require(draft.notebookEditingCells.first { $0.id == note.id })
        cell.text = "바다"
        try draft.updateNotebookCell(cell, undoManager: nil)
        #expect(store.hasUnsavedEdits)
        // What opening, creating or closing a library asks first (`open` itself needs the app's windows).
        var retried = 0
        #expect(store.savingJournalFirst { retried += 1 })
        try await waitUntil { retried > 0 }
        #expect(retried == 1 && !store.hasUnsavedJournalEdits && !store.protectLibraryEdits())
        // Nothing left to save: the request goes ahead at once.
        #expect(!store.savingJournalFirst { retried += 1 })
        let saved = try await first.journalSnapshot()
        #expect(saved.revision(for: draft.day.id)?.cells?.contains { $0.text == "바다" } == true)
    }

    @Test func aMemoLeftEmptyGoesWithItsUndoStep() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = f.store
        store.startInlineJournal(f.days[0], insert: nil, before: nil)
        try await waitUntil { store.journalEditorDraft != nil }
        let draft = try #require(store.journalEditorDraft)
        let before = draft.notebookEditingCells
        let undo = UndoManager()
        undo.groupsByEvent = false
        let note = JournalCell(kind: .note)
        undo.beginUndoGrouping()
        draft.edit("글 추가", store: store, undoManager: undo) { try $0.insert(note, at: $0.cells.count) }
        undo.endUndoGrouping()
        draft.markNewNote(note.id, holdsSaves: true)
        // Nothing the owner wrote yet: the record is not saved for the memo alone.
        #expect(draft.waitsOnNewNote)
        draft.dropNewNoteIfEmpty(undoManager: undo)
        #expect(draft.notebookEditingCells == before && !undo.canUndo && !draft.waitsOnNewNote)

        // A memo written in stays, and the record saves as usual.
        let kept = JournalCell(kind: .note)
        draft.edit("글 추가", store: store, undoManager: nil) { try $0.insert(kept, at: $0.cells.count) }
        draft.markNewNote(kept.id, holdsSaves: true)
        var cell = try #require(draft.notebookEditingCells.first { $0.id == kept.id })
        cell.text = "바다"
        try draft.updateNotebookCell(cell, undoManager: nil)
        #expect(!draft.waitsOnNewNote)
        draft.dropNewNoteIfEmpty(undoManager: nil)
        #expect(draft.notebookEditingCells.contains { $0.id == kept.id })
        // In a record holding other unsaved writing, a new memo does not hold that writing back.
        draft.markNewNote(UUID(), holdsSaves: false)
        #expect(!draft.waitsOnNewNote)
    }

    /// Area names and a day's town come from the place data's names kept in the library: the name in the
    /// app's language, with the local name beside it where the two differ; the local name alone where the
    /// data has none in that language; nothing for a spot it did not name.
    @Test func areaNamesComeFromThePlaceDataAlone() throws {
        let names = RecallAreaNames()
        let korean = try GeoCoordinate(latitude: 10, longitude: 20), latin = try GeoCoordinate(latitude: 12, longitude: 20)
        let local = try GeoCoordinate(latitude: 13, longitude: 20), old = try GeoCoordinate(latitude: 14, longitude: 20)
        let unnamed = try GeoCoordinate(latitude: 15, longitude: 20)
        names.offline = [
            RecallAreaNames.key(korean): .init(name: "토르미에 광장", settlement: "시험시", storeBuildID: "b", names: OfflineNames(name: "Plaza Tormié", ko: "토르미에 광장"),
                                               settlementNames: OfflineNames(name: "Testville", ko: "시험시")),
            RecallAreaNames.key(latin): .init(name: "Зорвамик", settlement: "Зорвамск", storeBuildID: "b", names: OfflineNames(name: "Зорвамик", en: "Zorvamik Hollow"),
                                              settlementNames: OfflineNames(name: "Зорвамск", en: "Zorvamsk")),
            RecallAreaNames.key(local): .init(name: "Нувелан", settlement: "Нувеланск", storeBuildID: "b", names: OfflineNames(name: "Нувелан"),
                                              settlementNames: OfflineNames(name: "Нувеланск")),
            RecallAreaNames.key(old): .init(name: "누벨란 다리", settlement: nil, storeBuildID: "old"),
        ]
        // Tests read in Korean.
        #expect(names.name(at: korean) == "토르미에 광장" && names.original(at: korean) == "Plaza Tormié")
        let noon = Date(timeIntervalSince1970: 1_000_000)
        #expect(names.settlement(at: korean) == "시험시" && names.dayTown([(noon, korean)]) == "시험시")
        // No Korean name: the local name alone, never the English one standing in for it.
        #expect(names.name(at: latin) == "Зорвамик" && names.original(at: latin) == nil)
        #expect(names.dayTown([(noon, latin)]) == "Зорвамск")
        // Neither: the local name alone, never a translation.
        #expect(names.name(at: local) == "Нувелан" && names.original(at: local) == nil && names.dayTown([(noon, local)]) == "Нувеланск")
        // A name kept before every language was recorded: one name.
        #expect(names.name(at: old) == "누벨란 다리" && names.original(at: old) == nil)
        // A spot the place data did not name, or no spot: no area name.
        #expect(names.name(at: unnamed) == nil && names.original(at: unnamed) == nil && names.settlement(at: unnamed) == nil)
        #expect(names.name(at: nil) == nil && names.original(at: nil) == nil)
        // Another library starts without the first one's names.
        names.offline = [:]
        #expect(names.name(at: korean) == nil)
    }

    /// A day's town reads as the day's own spots have it, even when another trip kept a town by the same
    /// name with other names in other languages (two towns that share a local name).
    @Test func aDaysTownReadsAsTheDaysOwnSpotsHaveIt() throws {
        let names = RecallAreaNames()
        let here = try GeoCoordinate(latitude: 10, longitude: 20), elsewhere = try GeoCoordinate(latitude: 30, longitude: 40)
        let start = Date(timeIntervalSince1970: 1_000_000)
        for spare in 0..<40 {
            names.offline = [
                RecallAreaNames.key(here): .init(name: "Зорвамик", settlement: "Зорвамск", storeBuildID: "b",
                                                 settlementNames: OfflineNames(name: "Зорвамск", en: "Zorvamsk")),
                RecallAreaNames.key(elsewhere): .init(name: "Нувелан", settlement: "Зорвамск", storeBuildID: "b",
                                                      settlementNames: OfflineNames(name: "Зорвамск", ko: "조르밤스크 \(spare)")),
            ]
            // Tests read in Korean: the day spent here has no Korean name for its town, so its own name.
            #expect(names.dayTown([(start, here), (start.addingTimeInterval(600), here)]) == "Зорвамск")
            #expect(names.dayTown([(start, elsewhere)]) == "조르밤스크 \(spare)")
        }
        // Too little of the day in one town, or no named spot: no town.
        #expect(names.dayTown([]) == nil)
    }

    /// No area name is asked of Apple: the app holds no Apple geocoder at all.
    @Test func theAppAsksNoAppleGeocoder() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(!files.isEmpty)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for geocoder in ["CLGeocoder", "MKReverseGeocodingRequest", "MKGeocodingRequest", "reverseGeocodeLocation"] {
                #expect(!text.contains(geocoder), "\(file.lastPathComponent) uses \(geocoder)")
            }
        }
    }
}
