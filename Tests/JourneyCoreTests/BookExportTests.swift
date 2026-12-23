#if canImport(PDFKit) && canImport(CoreText)
import Foundation
#if canImport(ImageIO)
import ImageIO
#endif
#if canImport(PDFKit)
import PDFKit
#endif
import Testing
@testable import JourneyCore

struct BookExportTests {
    var fonts: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Journey/Resources/Fonts")
    }
    @Test func koreanPaginationFrozenSourcesAndOriginalPreservation() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (session, trip, item, photo, visit, day) = try await JournalTests().setup(fixture)
        let journal = try await session.startJournalDay(tripID: trip, day: day)
        let narrative = String(repeating: "직접 쓴 한국어 여행 기록입니다. 사진 속 느낌은 글쓴이의 말입니다.\n", count: 170) + "마지막문장확인"
        let saved = try await session.saveJournalDay(journalID: journal.day.id, expectedRevisionID: journal.revision.id,
            title: "합성 여행의 하루", narrative: narrative, photoIDs: [photo], knowledgeIDs: [item], visitIDs: [visit])
        let book = try await session.prepareBook(tripID: trip, journalIDs: [journal.day.id], title: "기억을 담은 여행", layout: .journal, includesMap: true)
        _ = try await session.saveJournalDay(journalID: journal.day.id, expectedRevisionID: saved.id,
            title: "나중에 바꾼 제목", narrative: "바뀐 글", photoIDs: [], knowledgeIDs: [], visitIDs: [])
        let before = try await session.journalSnapshot().revisions.count
        let original = try await session.originalURL(for: photo)
        let hash = try FileDigest.sha256(of: original)
        let result = try await session.renderBook(book, fontDirectory: fonts)
        let document = try #require(PDFDocument(data: result.data))
        let text = try #require(document.string)
        #expect(document.pageCount > 3 && document.pageCount == result.pageCount)
        #expect(text.contains("마지막문장확인") && text.contains("합성 여행의 하루") && !text.contains("나중에 바꾼 제목"))
        // The book is for reading: identifiers and digests stay in the export result, not on the page.
        #expect(!text.contains("확정") && !text.contains("근거") && !text.contains(saved.id.uuidString))
        #expect(result.assets.count == 1 && result.assets[0].originalSHA256 == hash)
        #expect(try FileDigest.sha256(of: original) == hash)
        #expect(try await session.journalSnapshot().revisions.count == before)
        let target = fixture.root.appendingPathComponent("Book.pdf")
        try result.writeNew(to: target)
        #expect(try Data(contentsOf: target) == result.data)
        #expect(throws: (any Error).self) { try result.writeNew(to: target) }
        #expect(try Data(contentsOf: target) == result.data)
        // The save panel is offered a name the refusal above will not meet.
        #expect(BookExportResult.freeFileName("Book", in: fixture.root) == "Book 2.pdf")
        #expect(BookExportResult.freeFileName("Other", in: fixture.root) == "Other.pdf")
    }
    @Test func missingChangedImagesAndCancelAreExplicit() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (session, trip, _, photo, _, day) = try await JournalTests().setup(fixture)
        let journal = try await session.startJournalDay(tripID: trip, day: day)
        let book = try await session.prepareBook(tripID: trip, journalIDs: [journal.day.id], title: "사진 중심 기록", layout: .photobook, includesMap: false)
        let original = try await session.originalURL(for: photo)
        try Data("changed synthetic bytes".utf8).write(to: original)
        let changed = try await session.renderBook(book, fontDirectory: fonts, includesRetainedPreviews: true)
        #expect(changed.assets.isEmpty && changed.warnings.count == 1)
        let issue = try #require(changed.issues.first)
        #expect(issue.filename == original.lastPathComponent && issue.chapterDay == day && issue.kind == .omitted)
        #expect(issue.pageNumber > 0 && issue.pageNumber <= changed.pageCount && issue.recovery.contains("원본"))
        #expect(issue.message.contains("원본이 바뀌어") && PDFDocument(data: changed.data)?.string?.contains("원본이 바뀌어") == false)
        try FileManager.default.removeItem(at: original)
        let missing = try await session.renderBook(book, fontDirectory: fonts)
        #expect(missing.assets.isEmpty && missing.warnings.count == 1)
        #expect(missing.issues.first?.message.contains("원본을 읽을 수 없어") == true)
        #expect(PDFDocument(data: missing.data)?.string?.contains("원본을 읽을 수 없어") == false)
        let cached = try #require(await session.thumbnailData(for: photo))
        let preview = try await session.renderBook(book, fontDirectory: fonts, includesRetainedPreviews: true)
        let previewIssue = try #require(preview.issues.first)
        #expect(preview.assets.isEmpty && preview.issues.count == 1 && previewIssue.kind == .retainedPreview)
        let previewText = try #require(PDFDocument(data: preview.data)?.string)
        #expect(!previewText.contains("미리보기") && previewIssue.message.contains("저해상도 미리보기"))
        #expect(!previewText.contains(AIContentDigest.sha256(cached)) && !previewText.contains("SHA-256"))
        #expect(!previewText.contains("원본 SHA-256:"))
        let thumbnail = fixture.library.appendingPathComponent("Thumbnails/\(photo.uuidString).jpg")
        try Data("invalid retained preview".utf8).write(to: thumbnail)
        let invalid = try await session.renderBook(book, fontDirectory: fonts, includesRetainedPreviews: true)
        #expect(invalid.issues.first?.kind == .omitted && invalid.assets.isEmpty)
        let task = Task { try Task.checkCancellation(); return try await session.renderBook(book, fontDirectory: fonts) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        await #expect(throws: (any Error).self) {
            try await session.prepareBook(tripID: trip, journalIDs: [journal.day.id, journal.day.id], title: "중복", layout: .journal, includesMap: false)
        }
    }
    @Test func everyTripDayWithPhotosIsInTheBookWithoutWritingARecord() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (session, trip, _, photo, _, day) = try await JournalTests().setup(fixture)
        let workspace = try await session.tripWorkspace(tripID: trip)
        let days = try TripRecallDay.days(for: workspace.revision.trip)
        // No record was written for the day: the book still offers it, built from the itinerary groups.
        let offered = try await session.bookJournals(tripID: trip, days: days)
        let draft = try #require(offered.days.first { $0.tripID == trip && $0.day == day })
        let revision = try #require(offered.revision(for: draft.id))
        #expect(revision.photoIDs == [photo] && revision.cells?.first?.photoIDs == [photo] && revision.narrative.isEmpty)
        #expect(offered.days.filter { $0.tripID == trip }.count == 1)
        #expect(try await session.journalSnapshot().days.isEmpty)
        // The draft keeps its identity across reads, so a saved composition can keep choosing it.
        #expect(try await session.bookJournals(tripID: trip, days: days).days.map(\.id) == offered.days.map(\.id))
        let composition = try BookComposition(title: "모든 날", layout: .journal, includesMap: false,
            orderedJournalIDs: [draft.id], selectedJournalIDs: [draft.id])
        let saved = try await session.saveBookComposition(tripID: trip, expectedRevisionID: nil, composition: composition, days: days)
        #expect(saved.composition.chapterIDs == [draft.id])
        await #expect(throws: (any Error).self) {
            try await session.saveBookComposition(tripID: trip, expectedRevisionID: saved.id,
                composition: try BookComposition(title: "x", layout: .journal, includesMap: false, orderedJournalIDs: [draft.id], selectedJournalIDs: []))
        }
        let book = try await session.prepareBook(tripID: trip, journalIDs: [draft.id], title: "모든 날", layout: .journal, includesMap: true, days: days)
        let result = try await session.renderBook(book, fontDirectory: fonts)
        #expect(result.assets.map(\.photoID) == [photo])
        #expect(try await session.journalSnapshot().days.isEmpty)
        // Once the day has a saved record, that record is used and the draft disappears.
        let written = try await session.startJournalDay(tripID: trip, day: day)
        let after = try await session.bookJournals(tripID: trip, days: days)
        #expect(after.days.filter { $0.tripID == trip }.map(\.id) == [written.day.id])
    }
    @Test func aRecordSpanningLaterDaysKeepsItsPhotosOutOfTheirDrafts() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (session, trip, _, photo, _, day) = try await JournalTests().setup(fixture)
        let days = try TripRecallDay.days(for: try await session.tripWorkspace(tripID: trip).revision.trip)
        let written = try await session.startJournalDay(tripID: trip, day: day)
        // A later rule cuts the record's span into another day as well: that day's draft would hold the same photo.
        let covered = try #require(days.first { $0.id == day })
        let split = TripRecallDay(id: "travel:\(Int(covered.interval.start.timeIntervalSince1970))", number: 2, interval: covered.interval,
                                  localTimeZoneID: covered.localTimeZoneID ?? TimeZone.current.identifier, civilDay: day)
        let journals = try await session.bookJournals(tripID: trip, days: days + [split])
        #expect(journals.days.filter { $0.tripID == trip }.map(\.id) == [written.day.id])
        #expect(journals.revision(for: written.day.id)?.photoIDs == [photo])
        // Left out of the book, the record no longer holds the photo back: the chosen day prints it.
        let draft = try JournalSnapshot.bookDraftJournalID(tripID: trip, day: split.id)
        let book = try await session.prepareBook(tripID: trip, journalIDs: [draft], title: "그날만", layout: .journal, includesMap: false, days: days + [split])
        #expect(book.chapters.map(\.revision.photoIDs) == [[photo]])
    }
    @Test func theDayOnScreenFindsItsChapterWhetherDraftOrRecord() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (session, trip, _, _, _, day) = try await JournalTests().setup(fixture)
        let days = try TripRecallDay.days(for: try await session.tripWorkspace(tripID: trip).revision.trip)
        let drafts = try await session.bookJournals(tripID: trip, days: days)
        // Before a record exists the day is offered as its stable draft.
        #expect(drafts.bookJournalID(tripID: trip, day: day) == (try JournalSnapshot.bookDraftJournalID(tripID: trip, day: day)))
        #expect(drafts.bookJournalID(tripID: trip, day: "not-a-day") == nil)
        #expect(drafts.bookJournalID(tripID: UUID(), day: day) == nil)
        // Once a record is written the same day finds the record instead.
        let written = try await session.startJournalDay(tripID: trip, day: day)
        let recorded = try await session.bookJournals(tripID: trip, days: days)
        #expect(recorded.bookJournalID(tripID: trip, day: day) == written.day.id)
    }
    @Test func savingAfterEachEditKeepsEveryEarlierCompositionReadable() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (session, trip, _, _, _, day) = try await JournalTests().setup(fixture)
        let days = try TripRecallDay.days(for: try await session.tripWorkspace(tripID: trip).revision.trip)
        let draft = try #require(try await session.bookJournals(tripID: trip, days: days).bookJournalID(tripID: trip, day: day))
        // The book saves itself after each settled edit, each save building on the one before.
        var expected: UUID?
        var written: [BookComposition] = []
        for title in ["첫 제목", "둘째 제목", "셋째 제목"] {
            let composition = try BookComposition(title: title, layout: .journal, includesMap: true,
                orderedJournalIDs: [draft], selectedJournalIDs: [draft])
            expected = try await session.saveBookComposition(tripID: trip, expectedRevisionID: expected, composition: composition, days: days).id
            written.append(composition)
        }
        // The same composition saved again adds nothing.
        let repeated = try await session.saveBookComposition(tripID: trip, expectedRevisionID: expected, composition: written[2], days: days)
        #expect(repeated.id == expected)
        let history = try await LibrarySession.open(at: fixture.library).bookCompositionHistory(tripID: trip)
        #expect(history.map(\.composition) == written && history.last?.id == expected)
        // A writer that missed a save is still refused, so an older window cannot overwrite a newer book.
        await #expect(throws: (any Error).self) {
            try await session.saveBookComposition(tripID: trip, expectedRevisionID: history[0].id, composition: written[0], days: days)
        }
    }
    @Test func aCaptionOnADraftDayFollowsTheRecordWrittenLater() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (session, trip, _, photo, _, day) = try await JournalTests().setup(fixture)
        let days = try TripRecallDay.days(for: try await session.tripWorkspace(tripID: trip).revision.trip)
        let draft = try #require(try await session.bookJournals(tripID: trip, days: days).days.first { $0.tripID == trip && $0.day == day })
        let composition = try BookComposition(title: "설명", layout: .journal, includesMap: false, orderedJournalIDs: [draft.id],
            selectedJournalIDs: [draft.id], captions: [try BookPhotoCaption(journalID: draft.id, photoID: photo, text: "바닷가 아침")])
        _ = try await session.saveBookComposition(tripID: trip, expectedRevisionID: nil, composition: composition, days: days)
        // The owner writes a record for that day; the draft ID is gone when the book opens again.
        let written = try await session.startJournalDay(tripID: trip, day: day)
        let journals = try await session.bookJournals(tripID: trip, days: days)
        let saved = try #require(try await session.bookCompositionHistory(tripID: trip).last)
        let carried = journals.bookCarryOver(saved.composition, tripID: trip)
        #expect(carried.ordered == [written.day.id] && carried.selected == [written.day.id])
        #expect(carried.captions.map(\.journalID) == [written.day.id] && carried.captions.map(\.text) == ["바닷가 아침"])
        // Save and render both accept the carried composition.
        let next = try BookComposition(title: "설명", layout: .journal, includesMap: false, orderedJournalIDs: carried.ordered,
            selectedJournalIDs: carried.selected, captions: carried.captions)
        _ = try await session.saveBookComposition(tripID: trip, expectedRevisionID: saved.id, composition: next, days: days)
        let book = try await session.prepareBook(tripID: trip, journalIDs: carried.ordered, title: "설명", layout: .journal,
            includesMap: false, captions: carried.captions, days: days)
        _ = try await session.renderBook(book, fontDirectory: fonts)
        // A caption whose day no longer exists is dropped instead of blocking the book.
        let orphan = try BookComposition(title: "x", layout: .journal, includesMap: false, orderedJournalIDs: [UUID()], selectedJournalIDs: [],
            captions: [])
        #expect(journals.bookCarryOver(orphan, tripID: trip).ordered.isEmpty)
    }
    /// The order the book's originals are read ahead in is the order the renderer asks for them.
    @Test func theReadAheadOrderIsTheOrderThePhotosArePrinted() throws {
        let thinned = syntheticDay(50, cells: { photos in
            photos.enumerated().reversed().map { JournalCell(kind: .photoGroup, title: "묶음 \($0.offset + 1)", photoIDs: [$0.element], origin: .sourceDraft) }
        })
        for day in [try unreadableDay(), thinned, syntheticDay(6, cells: { _ in nil })] {
            var asked: [UUID] = []
            _ = try render(day.book, names: day.names, previews: false) { asked.append($0); return try readable($0) }
            #expect(BookPDFRenderer.photoOrder(of: day.book) == asked)
        }
    }

    /// Originals read ahead on helper threads are the bytes and assets read in turn; a photo read under
    /// another folder, asked out of order or changed is read in turn or fails as it does in turn.
    @Test func originalsReadAheadAreThoseReadInTurn() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        for index in 0..<6 { _ = try fixture.photo("book-\(index).jpg", wallTime: "2026:06:14 1\(index):15:30") }
        let session = try LibrarySession.create(at: fixture.library, title: "Book ahead")
        _ = try await session.reference(folder: fixture.source, minimumAge: 0)
        let snapshot = try await session.snapshot()
        let photos = snapshot.photos.sorted { $0.relativePath < $1.relativePath }
        let source = try #require(snapshot.sources.first?.record)
        let root = try #require(LibrarySession.locate(source, libraryURL: fixture.library)).access.url
        try Data("changed synthetic bytes".utf8).write(to: fixture.source.appendingPathComponent("book-4.jpg"))
        let byID = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, $0) })
        let ahead = try #require(BookOriginalsAhead(order: photos.map(\.id), width: 4, libraryURL: fixture.library) { id in
            byID[id].map { ($0, source) }
        })
        defer { ahead.finish() }
        let same = { (a: Result<(Data, BookPhotoAsset), any Error>, b: Result<(Data, BookPhotoAsset), any Error>) in
            ParallelWork.sameOutcome(a, b) { $0.0 == $1.0 && LibrarySession.sameAsset($0.1, $1.1) }
        }
        let inTurn = { (photo: PhotoRecord) in Result { try LibrarySession.bookOriginal(photo, under: root) } }
        #expect(ahead.take(photos[0].id, root: fixture.root) == nil)
        // Photo 1 is passed over; 2 to 5 are read ahead, the changed one failing as it fails in turn.
        for photo in photos[2...] {
            let early = try #require(ahead.take(photo.id, root: root))
            #expect(same(early, inTurn(photo)))
        }
        if case .success = inTurn(photos[4]) { Issue.record("A changed original must not be printed") }
        #expect(ahead.take(photos[1].id, root: root) == nil)
        // A helper's stop is asked between the steps and while hashing; told to stop, it throws at once.
        let kept = photos[2]
        #expect(same(Result { try LibrarySession.bookOriginal(kept, under: root) { false } }, inTurn(kept)))
        for stopAt in 1...4 {
            var asked = 0
            let stopped = Result { try LibrarySession.bookOriginal(kept, under: root) { asked += 1; return asked == stopAt } }
            guard case .failure(let error) = stopped else { Issue.record("stop \(stopAt) was not obeyed"); continue }
            #expect(error is CancellationError && asked == stopAt)
        }

        // The whole book prints the same with its originals read ahead as read in turn.
        let day = syntheticDay(photos.count, cells: { ids in [
            JournalCell(kind: .photoGroup, title: "오전", photoIDs: Array(ids[3...]), origin: .sourceDraft),
            JournalCell(kind: .photoGroup, title: "오후", photoIDs: Array(ids[..<3]), origin: .sourceDraft)
        ] }, photos: photos.map(\.id))
        let books = [
            try await session.renderBook(day.book, fontDirectory: fonts, includesRetainedPreviews: false, maps: [:], readAheadWidth: 1),
            try await session.renderBook(day.book, fontDirectory: fonts, includesRetainedPreviews: false, maps: [:], readAheadWidth: 4)
        ]
        #expect(books[0].assets.count == 5 && books[1].assets.count == 5 && books[0].pageCount == books[1].pageCount)
        #expect(zip(books[0].assets, books[1].assets).allSatisfy { LibrarySession.sameAsset($0, $1) })
        #expect(books[0].issues.map { "\($0.photoID) \($0.kind) \($0.pageNumber) \($0.message)" }
            == books[1].issues.map { "\($0.photoID) \($0.kind) \($0.pageNumber) \($0.message)" })
        #expect(PDFDocument(data: books[0].data)?.string == PDFDocument(data: books[1].data)?.string)
    }

    @Test func aLongDayWithBlocksIsThinnedToThePhotoLimit() {
        let ids = (0..<100).map { _ in UUID() }
        let kept = BookChapter.spread(ids, limit: BookChapter.photoLimit)
        #expect(kept.count == BookChapter.photoLimit && kept.first == ids.first && kept.last == ids.last)
    }

    /// One synthetic day of `count` photos, 20 minutes apart from 09:37 in the trip's zone, named IMG_0001.JPG onwards.
    private func syntheticDay(_ count: Int, cells: ([UUID]) -> [JournalCell]?, narrative: String = "",
                              captions: ([UUID]) -> [UUID: String] = { _ in [:] }, photos given: [UUID]? = nil) -> (book: BookSnapshot, photos: [UUID], names: [UUID: String]) {
        let photos = given ?? (0..<count).map { _ in UUID() }
        let start = Date(timeIntervalSince1970: 1_780_360_620)
        let moments = photos.enumerated().map { index, id in
            TripPhotoMoment(photoID: id, time: start.addingTimeInterval(Double(index) * 1_200), coordinate: nil,
                locationBasis: .unknown, clockRevisionID: nil, locationRevisionID: nil)
        }
        let trip = UUID(), journal = UUID()
        let sources = JournalSources(version: "test", tripRevisionID: UUID(), tripTitle: "합성 여행", photos: moments,
            knowledge: [], visits: [], routes: nil)
        let revision = JournalRevision(id: UUID(), journalID: journal, title: "합성 여행 · 2일차", narrative: narrative, photoIDs: photos,
            knowledgeIDs: [], visitIDs: [], routeIDs: nil, sources: sources, sourceSignature: nil, aiReferences: nil, cells: cells(photos),
            origin: .starter, createdAt: start, supersedesID: nil, restoredFromID: nil)
        let day = JournalDay(id: journal, tripID: trip, day: "2026-06-02", timeZoneID: "Asia/Seoul", createdAt: start)
        let chapter = BookChapter(day: day, revision: revision, captions: captions(photos))
        let book = BookSnapshot(id: UUID(), title: "합성 책", layout: .journal, includesMap: false, createdAt: start, chapters: [chapter])
        let names = Dictionary(uniqueKeysWithValues: photos.enumerated().map { ($1, String(format: "IMG_%04d.JPG", $0 + 1)) })
        return (book, photos, names)
    }
    /// The time of day the `index`-th photo of `syntheticDay` prints under: 09:37, 09:57, ...
    private func clock(_ index: Int) -> String {
        let minutes = 9 * 60 + 37 + 20 * index
        return String(format: "%02d:%02d", minutes / 60 % 24, minutes % 60)
    }
    /// Two photo groups the app titled by time, one block the owner wrote, and a caption the owner
    /// wrote on the last photo.
    private func unreadableDay() throws -> (book: BookSnapshot, photos: [UUID], names: [UUID: String]) {
        syntheticDay(4, cells: { photos in [
            JournalCell(kind: .photoGroup, title: "09:37", photoIDs: [photos[0], photos[1]], origin: .sourceDraft),
            JournalCell(kind: .event, title: "내가 쓴 제목", text: "직접 쓴 글입니다.", photoIDs: [photos[2]]),
            JournalCell(kind: .photoGroup, title: "11:05–11:40", photoIDs: [photos[3]], origin: .sourceDraft)
        ] }, captions: { [$0[3]: "바닷가에서 쓴 설명"] })
    }
    private func render(_ book: BookSnapshot, names: [UUID: String], previews: Bool,
                        photo: @escaping (UUID) throws -> BookPDFRenderer.Photo) throws -> (result: BookExportResult, text: String, document: PDFDocument) {
        let renderer = try BookPDFRenderer(book: book, fontDirectory: fonts, photoNames: names, includesRetainedPreviews: previews)
        let result = try renderer.render(photo: photo)
        let document = try #require(PDFDocument(data: result.data))
        return (result, try #require(document.string), document)
    }
    private func readable(_ id: UUID) throws -> BookPDFRenderer.Photo {
        let context = try #require(CGContext(data: nil, width: 80, height: 60, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.6, green: 0.7, blue: 0.9, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 80, height: 60))
        let data = NSMutableData()
        let target = try #require(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(target, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(target))
        return .init(data: data as Data, originalAsset: BookPhotoAsset(photoID: id, originalSHA256: "a", jpegSHA256: "b",
            width: 4000, height: 3000, matchedCatalogDigest: true))
    }
    private let note = "원본을 읽을 수 없어 사진"
    private let recovery = "원본 드라이브를 연결하거나 ‘원본이 없으면 저해상도 미리보기 사용’을 켜고 다시 만드세요."

    @Test func aDayWhoseOriginalsCannotBeReadLeavesTheCheckListToSaySo() throws {
        let day = try unreadableDay()
        let all = try render(day.book, names: day.names, previews: false) { _ in throw BookExportError.unavailable }
        // The pages carry no note about the export: no count, no instruction, no file name, and no time
        // heading left with nothing under it.
        #expect(!all.text.contains(note) && !all.text.contains("다시 만드세요") && !all.text.contains("뺐습니다"))
        #expect(!all.text.contains("사진 1") && !all.text.contains("IMG_") && !all.text.contains("09:37"))
        #expect(!all.text.contains("제외했습니다"))
        // What the owner wrote stays: the block, and the caption with its group's heading.
        #expect(all.text.contains("내가 쓴 제목") && all.text.contains("직접 쓴 글입니다.") && all.text.contains("바닷가에서 쓴 설명"))
        #expect(all.text.contains("11:05–11:40"))
        // The export's check list names every photo left out, in photo order, on the day's last page.
        #expect(all.result.issues.count == 4 && all.result.issues.allSatisfy { $0.kind == .omitted })
        #expect(all.result.issues.map(\.photoID) == day.photos && all.result.assets.isEmpty)
        let page = try #require(all.result.issues.first?.pageNumber)
        #expect(all.result.issues.allSatisfy { $0.pageNumber == page && $0.recovery == recovery })
        #expect(page >= 2 && page <= all.result.pageCount)
    }

    @Test func aDayWithSomeUnreadableOriginalsKeepsTheReadableOnesAndCountsTheRest() throws {
        let day = try unreadableDay()
        let some = try render(day.book, names: day.names, previews: false) { id in
            guard id == day.photos[0] else { throw BookExportError.unavailable }
            return try readable(id)
        }
        // The readable photo prints under its time of day alone; the chapter names the date.
        #expect(some.text.contains("09:37") && !some.text.contains("2026.06.02 09:37"))
        #expect(!some.text.contains(note) && !some.text.contains("IMG_"))
        #expect(!some.text.contains("사진 2") && some.text.contains("내가 쓴 제목") && some.text.contains("바닷가에서 쓴 설명"))
        #expect(some.result.assets.map(\.photoID) == [day.photos[0]])
        #expect(some.result.issues.map(\.photoID) == Array(day.photos.dropFirst()) && some.result.issues.allSatisfy { $0.kind == .omitted })
    }

    @Test func thePreviewOptionAndReadableOriginalsKeepTheirPages() throws {
        let day = try unreadableDay()
        // With previews allowed, a photo with no usable preview is named in the check list, not on the page.
        let fallback = try render(day.book, names: day.names, previews: true) { _ in throw BookExportError.unavailable }
        #expect(!fallback.text.contains("IMG_") && !fallback.text.contains(BookExportError.unavailable.localizedDescription))
        #expect(fallback.text.contains("바닷가에서 쓴 설명") && !fallback.text.contains("뺐습니다"))
        #expect(fallback.result.issues.count == 4 && fallback.result.issues.map(\.filename) == day.photos.compactMap { day.names[$0] })
        let previews = try render(day.book, names: day.names, previews: true) { id in
            let original = try readable(id); return .init(data: original.data, originalAsset: nil)
        }
        // A photo printed from its preview is listed for the owner; the page shows the photo alone.
        #expect(!previews.text.contains("미리보기") && !previews.text.contains("px") && !previews.text.contains("뺐습니다"))
        #expect(previews.result.issues.count == 4 && previews.result.issues.allSatisfy { $0.kind == .retainedPreview })
        // Every original readable: every photo, heading and caption prints, and there is no note.
        let allRead = try render(day.book, names: day.names, previews: false) { try readable($0) }
        #expect(!allRead.text.contains("사진 1") && !allRead.text.contains("2026.06.02 09"))
        #expect(allRead.text.contains("09:37") && allRead.text.contains("11:05–11:40") && allRead.text.contains("바닷가에서 쓴 설명"))
        #expect(!allRead.text.contains("원본을 읽을 수 없어") && allRead.result.issues.isEmpty && allRead.result.assets.count == 4)
    }

    @Test func aLongDayWhoseOriginalsCannotBeReadDoesNotSayItsPhotosWereIn() throws {
        let day = syntheticDay(50, cells: { [JournalCell(kind: .photoGroup, title: "09:37", photoIDs: $0, origin: .sourceDraft)] })
        let all = try render(day.book, names: day.names, previews: false) { _ in throw BookExportError.unavailable }
        let flat = all.text.replacingOccurrences(of: "\n", with: "")
        // A thinned day says nothing about the thinning or the unreadable originals on its pages.
        #expect(!flat.contains("담았습니다") && !flat.contains("골랐습니다") && !flat.contains(note))
        #expect(!flat.contains("09:37") && all.result.issues.count == 40)
        let allRead = try render(day.book, names: day.names, previews: false) { try readable($0) }
        #expect(!allRead.text.contains("담았습니다") && !allRead.text.contains(note) && allRead.result.assets.count == BookChapter.photoLimit)
    }

    @Test func aGroupThinnedOutOfALongDayLeavesNoHeading() throws {
        // 50 one-photo groups the app made; the book keeps 40 photos, so 10 groups have nothing to show.
        let day = syntheticDay(50, cells: { photos in
            photos.enumerated().map { JournalCell(kind: .photoGroup, title: "묶음 \($0.offset + 1)", photoIDs: [$0.element], origin: .sourceDraft) }
                + [JournalCell(kind: .event, title: "내가 쓴 제목", text: "직접 쓴 글입니다.", photoIDs: [])]
        })
        let headings = { (text: String) in text.split(separator: "\n").filter { $0.hasPrefix("묶음 ") }.count }
        let allRead = try render(day.book, names: day.names, previews: false) { try readable($0) }
        #expect(headings(allRead.text) == BookChapter.photoLimit && allRead.text.contains("직접 쓴 글입니다."))
        let unreadable = try render(day.book, names: day.names, previews: false) { _ in throw BookExportError.unavailable }
        #expect(headings(unreadable.text) == 0 && unreadable.text.contains("내가 쓴 제목"))
    }

    @Test func anOlderRecordsTimeGroupLeavesNoEmptyHeading() throws {
        // Records saved before the itinerary kept its origin marked the app's photo groups as written by hand.
        let day = syntheticDay(4, cells: { [JournalCell(kind: .photoGroup, title: "09:37", photoIDs: $0, origin: .human)] })
        let all = try render(day.book, names: day.names, previews: false) { _ in throw BookExportError.unavailable }
        #expect(!all.text.contains("09:37") && all.result.issues.count == 4)
        let one = try render(day.book, names: day.names, previews: false) { id in
            guard id == day.photos[1] else { throw BookExportError.unavailable }
            return try readable(id)
        }
        #expect(one.text.contains("09:37") && one.result.issues.count == 3)
    }

    @Test func printedPhotosAreNumberedWithoutGapsAndTheCheckListStaysInPhotoOrder() throws {
        let day = syntheticDay(4, cells: { photos in [
            JournalCell(kind: .photoGroup, title: "09:37", photoIDs: [photos[0], photos[1]], origin: .sourceDraft),
            JournalCell(kind: .photoGroup, title: "10:15", photoIDs: [photos[2], photos[3]], origin: .sourceDraft)
        ] })
        let mixed = try render(day.book, names: day.names, previews: false) { id in
            if id == day.photos[1] { return try readable(id) }
            if id == day.photos[2] { throw BookExportError.changed }
            throw BookExportError.unavailable
        }
        // The readable photo prints under its time; the changed and unreadable ones leave the page alone.
        #expect(mixed.text.contains("09:57") && !mixed.text.contains("IMG_") && !mixed.text.contains("뺐습니다"))
        #expect(mixed.result.issues.map(\.photoID) == [day.photos[0], day.photos[2], day.photos[3]])
        #expect(mixed.result.issues.map(\.filename) == ["IMG_0001.JPG", "IMG_0003.JPG", "IMG_0004.JPG"])
    }

    /// A book reads like a book: the day's title the app made shows only its day number, the app's
    /// working marks and placeholder headings stay off the page, and a block that only links sources
    /// prints nothing.
    @Test func theBookPrintsNoWorkingLabels() throws {
        let day = syntheticDay(3, cells: { photos in [
            JournalCell(kind: .photoGroup, title: "아든미술관 · 추정", photoIDs: [photos[0]], origin: .sourceDraft),
            JournalCell(kind: .photoGroup, title: "카페 · Timeline 단서", photoIDs: [photos[1]], origin: .sourceDraft),
            JournalCell(kind: .photoGroup, title: "새 사진 묶음", photoIDs: [photos[2]], origin: .sourceDraft),
            JournalCell(kind: .event, title: "연결한 여행 자료", photoIDs: [], origin: .sourceDraft)
        ] })
        let printed = try render(day.book, names: day.names, previews: false) { try readable($0) }
        #expect(printed.text.contains("2일차") && !printed.text.contains("합성 여행 · 2일차"))
        #expect(printed.text.contains("아든미술관") && printed.text.contains("카페"))
        for label in ["추정", "단서", "Timeline", "새 사진 묶음", "연결한 여행 자료", "UTC", "Asia/Seoul"] {
            #expect(!printed.text.contains(label), "\(label)")
        }
        let record = day.book.chapters[0].day
        #expect(BookChapter.title("합성 여행 · 2일차 · 2026-06-02", tripTitle: "합성 여행", day: record) == "2일차")
        #expect(BookChapter.title("합성 여행 · 2026-06-02", tripTitle: "합성 여행", day: record) == nil)
        #expect(BookChapter.title("바다를 처음 본 날", tripTitle: "합성 여행", day: record) == "바다를 처음 본 날")
        #expect(BookPDFRenderer.appHeading("09:37–10:15") == "09:37–10:15" && BookPDFRenderer.appHeading("시각 미확인") == nil)
        // A lone photo under the app's time heading does not print its time a second time.
        let lone = syntheticDay(1, cells: { [JournalCell(kind: .photoGroup, title: "09:37", photoIDs: $0, origin: .sourceDraft)] })
        let once = try render(lone.book, names: lone.names, previews: false) { try readable($0) }
        #expect(once.text.components(separatedBy: "09:37").count == 2)
    }

    @Test func aLeftOutPhotosCaptionSaysWhatItIs() throws {
        let day = syntheticDay(2, cells: { _ in nil }, narrative: "직접 쓴 하루 이야기", captions: { [$0[1]: "바닷가에서 쓴 설명"] })
        let all = try render(day.book, names: day.names, previews: false) { _ in throw BookExportError.unavailable }
        let flat = all.text.replacingOccurrences(of: "\n", with: "")
        // The caption keeps its place, under its photo's time, with nothing said about the photo.
        #expect(flat.contains("직접 쓴 하루 이야기09:57 바닷가에서 쓴 설명") && !flat.contains("Journey"))
        #expect(!flat.contains("IMG_") && !flat.contains("사진") && !flat.contains("뺐습니다"))
    }

    /// A full day of camera-sized photos prints each one at the size the page needs, as a JPEG, so a
    /// long trip stays far under the export limit.
    @Test func largePhotosPrintAtPageSizeAsJPEG() throws {
        let day = syntheticDay(BookChapter.photoLimit, cells: { _ in nil })
        let noise = try noise(width: 4000, height: 3000)
        var made: [UUID: Data] = [:]
        for (index, id) in day.photos.enumerated() { made[id] = try syntheticJPEG(noise, seed: index) }
        let originals = made.values.reduce(0) { $0 + $1.count }
        let book = try render(day.book, names: day.names, previews: false) { id in
            .init(data: made[id]!, originalAsset: BookPhotoAsset(photoID: id, originalSHA256: "a", jpegSHA256: "b",
                width: 4000, height: 3000, matchedCatalogDigest: true))
        }
        let images = pdfImages(book.result.data)
        print("book of \(made.count) 4000×3000 photos: PDF \(book.result.data.count) bytes, originals \(originals) bytes")
        #expect(images.count == made.count && images.allSatisfy { $0.filter == "DCTDecode" })
        // A journal photo fills at most a third of the text width: under 700 px at 300 dpi, nowhere near the original's 4000.
        #expect(images.allSatisfy { max($0.width, $0.height) <= 700 && $0.length < 1_500_000 })
        #expect(book.result.data.count < originals && book.result.data.count < BookPDFRenderer.byteLimit / 20)
        // The low-resolution check still reads the original's size, not the printed one.
        #expect(book.result.issues.isEmpty && book.result.assets.count == made.count)
    }

    /// A whole trip of 35 days with a full day of photos each is one journal book; a photo book that
    /// would run past the page limit stops before anything is read.
    @Test func aLongTripFitsTheBookAndAnOverlongPhotoBookStopsAtOnce() throws {
        func days(_ count: Int) -> [BookChapter] { (0..<count).map { _ in syntheticDay(BookChapter.photoLimit, cells: { _ in nil }).book.chapters[0] } }
        let trip = days(35)
        #expect(trip.reduce(0) { $0 + $1.photoIDs.count } == 1_400)
        try BookSnapshot.checkSize(layout: .journal, chapters: trip)
        try BookSnapshot.checkSize(layout: .photobook, chapters: trip)
        let longer = days(37)
        #expect(BookPDFRenderer.estimatedPages(layout: .photobook, chapters: longer) > BookPDFRenderer.pageLimit)
        try BookSnapshot.checkSize(layout: .journal, chapters: longer)
        #expect { try BookSnapshot.checkSize(layout: .photobook, chapters: longer) } throws: { error in
            if case BookExportError.limit = error { return true } else { return false }
        }
        #expect { try BookSnapshot.checkSize(layout: .journal, chapters: days(51)) } throws: { error in
            if case BookExportError.limit = error { return true } else { return false }
        }
    }

    /// The photo book's page estimate never asks for more pages than the book prints.
    @Test func thePhotoBookPageEstimateIsNoMoreThanItsPages() throws {
        let day = syntheticDay(3, cells: { _ in nil }, narrative: "직접 쓴 하루 이야기")
        let book = BookSnapshot(id: UUID(), title: "사진 책", layout: .photobook, includesMap: false, createdAt: day.book.createdAt,
            chapters: day.book.chapters)
        let printed = try render(book, names: day.names, previews: false, photo: readable)
        #expect(BookPDFRenderer.estimatedPages(layout: .photobook, chapters: book.chapters) <= printed.result.pageCount)
        #expect(BookPDFRenderer.estimatedPages(layout: .photobook, chapters: book.chapters) == 1 + 1 + 3)
    }

    /// A full day of photos prints three to a row instead of one photo per row, so a 40-photo day
    /// takes a few pages; every photo keeps its time line and a long caption prints in full under it.
    @Test func aDaysPhotosPrintInAGrid() throws {
        let caption = String(repeating: "바닷가 언덕에서 해가 질 때까지 오래 앉아 있었다. ", count: 12) + "설명끝"
        let day = syntheticDay(BookChapter.photoLimit, cells: { _ in nil }, captions: { [$0[4]: caption] })
        let landscape = try syntheticJPEG(noise(width: 400, height: 300), seed: 1)
        let printed = try render(day.book, names: day.names, previews: false) { id in
            .init(data: landscape, originalAsset: BookPhotoAsset(photoID: id, originalSHA256: "a", jpegSHA256: "b",
                width: 4000, height: 3000, matchedCatalogDigest: true))
        }
        print("journal day of \(BookChapter.photoLimit) landscape photos: \(printed.result.pageCount) pages")
        #expect(printed.result.pageCount <= 8)
        for index in 0..<BookChapter.photoLimit { #expect(printed.text.contains(clock(index))) }
        #expect(!printed.text.contains("사진 1") && !printed.text.contains("2026.06.02 09"))
        let flat = { (text: String) in text.filter { !$0.isWhitespace } }
        #expect(flat(printed.text).contains(flat(clock(4) + caption)))
        // The photo book still gives each photo its own page.
        let photobook = BookSnapshot(id: UUID(), title: "사진 책", layout: .photobook, includesMap: false, createdAt: day.book.createdAt,
            chapters: day.book.chapters)
        let pages = try render(photobook, names: day.names, previews: false) { id in
            .init(data: landscape, originalAsset: BookPhotoAsset(photoID: id, originalSHA256: "a", jpegSHA256: "b",
                width: 4000, height: 3000, matchedCatalogDigest: true))
        }
        #expect(pages.result.pageCount == 1 + 1 + BookChapter.photoLimit)
    }

    /// A photo group's heading always prints on the page of its first row of photos: however the day's
    /// groups fall, no page ends with a heading whose photos start the next page.
    @Test func aGroupHeadingStaysWithItsFirstRowOfPhotos() throws {
        let landscape = try syntheticJPEG(noise(width: 400, height: 300), seed: 1)
        // A memo of 0 to 11 lines in front moves every heading down a little, so some land at a page's foot.
        for lines in 0..<12 {
            let sizes = [1, 4, 2, 3, 1, 5, 2, 1, 3, 4, 2, 1, 3]
            let day = syntheticDay(sizes.reduce(0, +), cells: { photos in
                var cells = [JournalCell(kind: .event, title: "", text: Array(repeating: "앞에 쓴 글", count: lines).joined(separator: "\n"), photoIDs: [])]
                var start = 0
                for (group, size) in sizes.enumerated() {
                    cells.append(JournalCell(kind: .photoGroup, title: "묶음 \(group + 1)번", photoIDs: Array(photos[start..<start + size]),
                                             origin: .sourceDraft))
                    start += size
                }
                return cells
            })
            let printed = try render(day.book, names: day.names, previews: false) { id in
                .init(data: landscape, originalAsset: BookPhotoAsset(photoID: id, originalSHA256: "a", jpegSHA256: "b",
                    width: 4000, height: 3000, matchedCatalogDigest: true))
            }
            // PDFKit's page text does not keep line order, so each line is found with its place on the page.
            func found(_ line: String) -> [(page: Int, y: CGFloat)] {
                printed.document.findString(line, withOptions: []).compactMap { selection in
                    selection.pages.first.map { (printed.document.index(for: $0), selection.bounds(for: $0).minY) }
                }
            }
            // Each photo's line is its time of day, the only text with a colon on these pages.
            let labels = found(":")
            var first = 0
            for (group, size) in sizes.enumerated() {
                let heading = found("묶음 \(group + 1)번")
                let photo = found(clock(first))
                #expect(heading.count == 1 && heading.first?.page == photo.first?.page,
                        "lines \(lines): 묶음 \(group + 1)번 on \(heading), \(clock(first)) on \(photo)")
                // The heading is not the last line of its page: a photo's line prints under it.
                if let heading = heading.first {
                    #expect(labels.contains { $0.page == heading.page && $0.y < heading.y }, "lines \(lines): 묶음 \(group + 1)번 ends its page")
                }
                first += size
            }
        }
    }

    /// A title the owner wrote over a memo prints on the page where the memo starts, whether the memo
    /// starts with plain lines, a Markdown heading or a pasted image: never alone at a page's foot.
    @Test func anOwnersTitleStaysWithTheStartOfItsMemo() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let picture = folder.appendingPathComponent("그림.jpg")
        try syntheticJPEG(noise(width: 400, height: 300), seed: 2).write(to: picture)
        let id = UUID().uuidString + ".jpg"
        for (start, memo) in [("본문 첫 줄", "본문 첫 줄\n둘째 줄"), ("큰 제목", "# 큰 제목\n본문"), ("", "![그림](journey-attachment:\(id))\n그림 아래 글")] {
            // 0 to 39 lines in front move the title down a line at a time, across a whole page.
            for lines in 0..<40 {
                let day = syntheticDay(0, cells: { _ in [
                    JournalCell(kind: .event, title: "", text: Array(repeating: "앞에 쓴 글", count: lines).joined(separator: "\n"), photoIDs: []),
                    JournalCell(kind: .event, title: "내가 쓴 제목", text: memo, photoIDs: [])
                ] })
                let renderer = try BookPDFRenderer(book: day.book, fontDirectory: fonts, photoNames: day.names,
                    includesRetainedPreviews: false, attachment: { $0 == id ? picture : nil })
                let result = try renderer.render { _ in throw BookExportError.unavailable }
                let document = try #require(PDFDocument(data: result.data))
                func found(_ line: String) -> [(page: Int, y: CGFloat)] {
                    document.findString(line, withOptions: []).compactMap { selection in
                        selection.pages.first.map { (document.index(for: $0), selection.bounds(for: $0).minY) }
                    }
                }
                let title = try #require(found("내가 쓴 제목").first)
                if start.isEmpty {
                    // The pasted image is the only image the book draws.
                    let pages = pagesWithImages(result.data)
                    #expect(pages == [title.page], "lines \(lines): 내가 쓴 제목 on \(title.page), image on \(pages)")
                } else {
                    let first = try #require(found(start).first)
                    #expect(first.page == title.page && first.y < title.y, "lines \(lines): 내가 쓴 제목 on \(title), \(start) on \(first)")
                }
            }
        }
    }

    /// The zero-based indexes of the pages that draw an image.
    private func pagesWithImages(_ data: Data) -> [Int] {
        guard let provider = CGDataProvider(data: data as CFData), let document = CGPDFDocument(provider) else { return [] }
        return (1...max(document.numberOfPages, 1)).compactMap { index in
            var resources: CGPDFDictionaryRef?, objects: CGPDFDictionaryRef?
            guard let page = document.page(at: index)?.dictionary,
                  CGPDFDictionaryGetDictionary(page, "Resources", &resources), let resources,
                  CGPDFDictionaryGetDictionary(resources, "XObject", &objects), let objects,
                  CGPDFDictionaryGetCount(objects) > 0 else { return nil }
            return index - 1
        }
    }

    /// A grid photo is flagged low-resolution only when its original falls short of 300 dpi of its
    /// cell: a 1200 × 900 original prints sharp in the grid, a 400 × 300 one is flagged.
    @Test func aGridPhotoIsLowResolutionOnlyBelowItsCellsPrintSize() throws {
        let day = syntheticDay(2, cells: { _ in nil })
        let landscape = try syntheticJPEG(noise(width: 400, height: 300), seed: 1)
        let sizes = [day.photos[0]: (1200, 900), day.photos[1]: (400, 300)]
        let printed = try render(day.book, names: day.names, previews: false) { id in
            .init(data: landscape, originalAsset: BookPhotoAsset(photoID: id, originalSHA256: "a", jpegSHA256: "b",
                width: sizes[id]!.0, height: sizes[id]!.1, matchedCatalogDigest: true))
        }
        let flagged = printed.result.issues.filter { $0.kind == .lowResolution }
        #expect(flagged.map(\.photoID) == [day.photos[1]])
        // The check list names it; the page shows the photo alone.
        #expect(!printed.text.contains("낮은 해상도") && !printed.text.contains("px"))
    }

    /// Portrait, landscape and sideways-stored photos share rows without overlapping, inside the page's
    /// margins, and each preview's check-list row points at the page its photo is on.
    @Test func mixedPhotosInTheGridDoNotOverlap() throws {
        let day = syntheticDay(23, cells: { photos in [
            JournalCell(kind: .photoGroup, title: "09:37", photoIDs: Array(photos[0..<4]), origin: .sourceDraft),
            JournalCell(kind: .event, title: "내가 쓴 제목", text: "직접 쓴 글입니다.", photoIDs: Array(photos[4..<6])),
            JournalCell(kind: .photoGroup, title: "11:05", photoIDs: Array(photos[6...]), origin: .sourceDraft)
        ] })
        let shapes = [try syntheticJPEG(noise(width: 300, height: 400), seed: 1), try syntheticJPEG(noise(width: 400, height: 300), seed: 2),
                      try syntheticJPEG(noise(width: 400, height: 300), seed: 3, orientation: 6), try syntheticJPEG(noise(width: 900, height: 200), seed: 4)]
        let index = Dictionary(uniqueKeysWithValues: day.photos.enumerated().map { ($1, $0) })
        let renderer = try BookPDFRenderer(book: day.book, fontDirectory: fonts, photoNames: day.names, includesRetainedPreviews: true)
        let result = try renderer.render { id in .init(data: shapes[index[id]! % shapes.count], originalAsset: nil) }
        let document = try #require(PDFDocument(data: result.data))
        let placements = renderer.placements
        #expect(placements.count == day.photos.count && result.issues.count == day.photos.count)
        let page = CGRect(x: 48, y: 55, width: 595.28 - 96, height: 841.89 - 110)
        for (number, placement) in placements.enumerated() {
            #expect(page.contains(placement.rect.insetBy(dx: 0.5, dy: 0.5)))
            for other in placements[(number + 1)...] where other.page == placement.page {
                #expect(!placement.rect.insetBy(dx: 0.5, dy: 0.5).intersects(other.rect.insetBy(dx: 0.5, dy: 0.5)))
            }
            // The photo's check-list row names the page its photo and its line are printed on.
            #expect(result.issues[number].photoID == day.photos[number] && result.issues[number].pageNumber == placement.page)
            let text = document.page(at: placement.page - 1)?.string ?? ""
            #expect(text.contains(clock(number)), "label \(number) p\(placement.page)")
            #expect(!text.contains("미리보기"), "note \(number) p\(placement.page)")
        }
        // A sideways-stored photo still fits its cell upright: taller than wide.
        #expect(placements[2].rect.height > placements[2].rect.width)
        #expect(document.string?.contains("직접 쓴 글입니다.") == true)
    }

    /// A photo the camera stored sideways with an EXIF orientation prints upright.
    @Test func aRotatedPhotoPrintsUpright() throws {
        let day = syntheticDay(1, cells: { _ in nil })
        let sideways = try syntheticJPEG(noise(width: 400, height: 300), seed: 1, orientation: 6)
        let book = try render(day.book, names: day.names, previews: true) { _ in .init(data: sideways, originalAsset: nil) }
        let image = try #require(pdfImages(book.result.data).first)
        #expect(image.height > image.width)
        // The check list still tells the stored pixel size; the page does not.
        #expect(book.result.issues.first?.message.contains("400×300") == true && !book.text.contains("px"))
    }

    /// A noisy synthetic JPEG, which compresses about as badly as a real photo. Each seed paints its own
    /// band over the noise so no two photos are the same.
    private func syntheticJPEG(_ noise: CGImage, seed: Int, orientation: Int = 1) throws -> Data {
        let width = noise.width, height = noise.height
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(noise, in: CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: CGFloat(seed % 7) / 7, green: 0.5, blue: CGFloat(seed % 5) / 5, alpha: 0.5))
        context.fill(CGRect(x: 0, y: (seed * 97) % height, width: width, height: height / 8))
        let data = NSMutableData()
        let target = try #require(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(target, try #require(context.makeImage()),
            [kCGImagePropertyOrientation: orientation, kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        #expect(CGImageDestinationFinalize(target))
        return data as Data
    }
    private func noise(width: Int, height: Int) throws -> CGImage {
        var pixels = [UInt32](repeating: 0, count: width * height)
        var generator: UInt64 = 0x9E37_79B9_7F4A_7C15
        pixels.withUnsafeMutableBufferPointer { buffer in
            for index in buffer.indices {
                generator ^= generator << 13; generator ^= generator >> 7; generator ^= generator << 17
                buffer[index] = UInt32(truncatingIfNeeded: generator) & 0x3F3F_3F3F | 0x4040_4040
            }
        }
        let image = try pixels.withUnsafeMutableBytes { buffer -> CGImage in
            let context = try #require(CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            return try #require(context.makeImage())
        }
        return image
    }

    /// Every image the PDF's pages draw: its pixel size, compression filter and stored length.
    private func pdfImages(_ data: Data) -> [(width: Int, height: Int, filter: String, length: Int)] {
        guard let provider = CGDataProvider(data: data as CFData), let document = CGPDFDocument(provider) else { return [] }
        var found: [(width: Int, height: Int, filter: String, length: Int)] = []
        for index in 1...max(document.numberOfPages, 1) {
            guard let page = document.page(at: index)?.dictionary else { continue }
            var resources: CGPDFDictionaryRef?, objects: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(page, "Resources", &resources), let resources,
                  CGPDFDictionaryGetDictionary(resources, "XObject", &objects), let objects else { continue }
            var images: [CGPDFStreamRef] = []
            withUnsafeMutablePointer(to: &images) { pointer in
                CGPDFDictionaryApplyFunction(objects, { _, object, info in
                    var stream: CGPDFStreamRef?
                    guard CGPDFObjectGetValue(object, .stream, &stream), let stream, let info else { return }
                    info.assumingMemoryBound(to: [CGPDFStreamRef].self).pointee.append(stream)
                }, pointer)
            }
            for stream in images {
                guard let dictionary = CGPDFStreamGetDictionary(stream) else { continue }
                var subtype: UnsafePointer<CChar>?
                guard CGPDFDictionaryGetName(dictionary, "Subtype", &subtype), let subtype, String(cString: subtype) == "Image" else { continue }
                var width: CGPDFInteger = 0, height: CGPDFInteger = 0, length: CGPDFInteger = 0
                CGPDFDictionaryGetInteger(dictionary, "Width", &width); CGPDFDictionaryGetInteger(dictionary, "Height", &height)
                CGPDFDictionaryGetInteger(dictionary, "Length", &length)
                var filter: UnsafePointer<CChar>?
                let name = CGPDFDictionaryGetName(dictionary, "Filter", &filter) ? filter.map { String(cString: $0) } ?? "" : ""
                found.append((width, height, name, length))
            }
        }
        return found
    }
}

#endif
