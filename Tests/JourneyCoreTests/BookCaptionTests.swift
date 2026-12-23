#if canImport(PDFKit) && canImport(CoreText)
import Foundation
#if canImport(PDFKit)
import PDFKit
#endif
import Testing
@testable import JourneyCore

@Suite struct BookCaptionTests {
    @Test func samePhotoKeepsDifferentCaptionsAcrossSavedDays() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        _ = try fixture.photo("Same-photo.jpg")
        let session = try LibrarySession.create(at: fixture.library, title: "Synthetic captions")
        _ = try await session.reference(folder: fixture.source, minimumAge: 0)
        let photo = try #require(try await session.snapshot().photos.first)
        let iso = ISO8601DateFormatter()
        let trip = try await session.saveTrip(title: "Synthetic two days", start: iso.date(from: "2026-06-13T15:00:00Z")!,
            end: iso.date(from: "2026-06-15T14:59:59Z")!, timeZoneID: "Asia/Seoul", photoIDs: [photo.id], evidenceSourceIDs: [])
        let first = try await session.startJournalDay(tripID: trip.trip.id, day: "2026-06-14")
        _ = try await session.correctClock(photoIDs: [photo.id], parameters: ClockParameters(offsetSeconds: 86400), reason: "Synthetic test changes current day; old journal is retained")
        let second = try await session.startJournalDay(tripID: trip.trip.id, day: "2026-06-15")
        #expect(first.revision.photoIDs == [photo.id] && second.revision.photoIDs == [photo.id])
        let captions = [try BookPhotoCaption(journalID: first.day.id, photoID: photo.id, text: "첫 장의 직접 쓴 설명"),
            try BookPhotoCaption(journalID: second.day.id, photoID: photo.id, text: "두 번째 장의 다른 설명")]
        let book = try await session.prepareBook(tripID: trip.trip.id, journalIDs: [first.day.id, second.day.id],
            title: "같은 사진의 두 설명", layout: .journal, includesMap: false, captions: captions)
        #expect(book.chapters[0].captions[photo.id] == captions[0].text && book.chapters[1].captions[photo.id] == captions[1].text)
        let pdf = try await session.renderBook(book, fontDirectory: BookExportTests().fonts)
        let text = try #require(PDFDocument(data: pdf.data)?.string)
        #expect(text.contains(captions[0].text) && text.contains(captions[1].text))
    }
    @Test func captionsPersistAndFreezeIndependentlyOfJournalAndOriginal() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (session, trip, _, photo, _, day) = try await JournalTests().setup(fixture)
        let journal = try await session.startJournalDay(tripID: trip, day: day)
        let original = try await session.originalURL(for: photo), digest = try FileDigest.sha256(of: original)
        let text = "책에만 남긴 한국어 사진 설명 & © 2026\n직접 쓴 두 번째 문장."
        let caption = try BookPhotoCaption(journalID: journal.day.id, photoID: photo, text: text)
        let composition = try BookComposition(title: "사진 설명 검증", layout: .photobook, includesMap: false,
            orderedJournalIDs: [journal.day.id], selectedJournalIDs: [journal.day.id], captions: [caption])
        let saved = try await session.saveBookComposition(tripID: trip, expectedRevisionID: nil, composition: composition)
        let book = try await session.prepareBook(tripID: trip, journalIDs: composition.chapterIDs, title: composition.title,
            layout: composition.layout, includesMap: false, captions: composition.captions)
        let changed = try BookPhotoCaption(journalID: journal.day.id, photoID: photo, text: "나중에 바꾼 설명")
        _ = try await session.saveBookComposition(tripID: trip, expectedRevisionID: saved.id,
            composition: BookComposition(title: composition.title, layout: .photobook, includesMap: false,
                orderedJournalIDs: [journal.day.id], selectedJournalIDs: [journal.day.id], captions: [changed]))
        let reopened = try LibrarySession.open(at: fixture.library)
        #expect(try await reopened.bookCompositionHistory(tripID: trip).first?.composition.captions == [caption])
        #expect(try await reopened.bookCompositionHistory(tripID: trip).last?.composition.captions == [changed])
        let result = try await reopened.renderBook(book, fontDirectory: BookExportTests().fonts)
        let rendered = try #require(PDFDocument(data: result.data)?.string)
        #expect(rendered.contains("책에만 남긴 한국어 사진 설명 & © 2026") && rendered.contains("직접 쓴 두 번째 문장."))
        #expect(!rendered.contains("나중에 바꾼 설명"))
        #expect(try await reopened.journalWorkspace(journalID: journal.day.id).revision.id == journal.revision.id)
        #expect(try FileDigest.sha256(of: original) == digest)
        let backupURL = fixture.root.appendingPathComponent("CaptionBackup.journeylibrary")
        try await reopened.backup(to: backupURL)
        let backup = try LibrarySession.open(at: backupURL)
        #expect(try await backup.bookCompositionHistory(tripID: trip).last?.composition.captions == [changed])
        try FileManager.default.removeItem(at: original) // Disposable authored fixture only.
        let missing = try await reopened.renderBook(book, fontDirectory: BookExportTests().fonts)
        #expect(missing.assets.isEmpty && missing.issues.contains { $0.kind == .omitted })
        #expect(try #require(PDFDocument(data: missing.data)?.string).contains("책에만 남긴 한국어 사진 설명 & © 2026"))
    }

    @Test func legacyCompositionForeignPhotoAndLongCaptionPagination() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (session, trip, _, photo, _, day) = try await JournalTests().setup(fixture)
        let journal = try await session.startJournalDay(tripID: trip, day: day)
        let old = try BookComposition(title: "Legacy", layout: .journal, includesMap: false,
            orderedJournalIDs: [journal.day.id], selectedJournalIDs: [journal.day.id])
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
        object.removeValue(forKey: "captions")
        #expect(try JSONDecoder().decode(BookComposition.self, from: JSONSerialization.data(withJSONObject: object)).captions.isEmpty)
        let foreign = try BookPhotoCaption(journalID: journal.day.id, photoID: UUID(), text: "Unrelated")
        let wrong = try BookComposition(title: old.title, layout: .journal, includesMap: false,
            orderedJournalIDs: old.orderedJournalIDs, selectedJournalIDs: old.selectedJournalIDs, captions: [foreign])
        await #expect(throws: (any Error).self) { try await session.saveBookComposition(tripID: trip, expectedRevisionID: nil, composition: wrong) }
        #expect(throws: (any Error).self) { try BookPhotoCaption(journalID: journal.day.id, photoID: photo, text: String(repeating: "가", count: 534)) }
        #expect(throws: (any Error).self) { try BookPhotoCaption(journalID: journal.day.id, photoID: photo, text: "잘못된\u{01}문자") }
        let text = String(repeating: "직접 쓴 긴 사진 설명입니다.\n", count: 25) + "마지막사진설명확인 & ©"
        let caption = try BookPhotoCaption(journalID: journal.day.id, photoID: photo, text: text)
        for layout in BookLayout.allCases {
            let book = try await session.prepareBook(tripID: trip, journalIDs: [journal.day.id], title: "긴 설명 검증", layout: layout, includesMap: false, captions: [caption])
            let pdf = try await session.renderBook(book, fontDirectory: BookExportTests().fonts)
            let document = try #require(PDFDocument(data: pdf.data))
            #expect(document.pageCount >= 3 && document.string?.contains("마지막사진설명확인 & ©") == true)
        }
        _ = try await session.saveJournalDay(journalID: journal.day.id, expectedRevisionID: journal.revision.id,
            title: "사진 제외", narrative: "사진은 현재 선택하지 않았습니다.", photoIDs: [], knowledgeIDs: [], visitIDs: [])
        let current = try await session.prepareBook(tripID: trip, journalIDs: [journal.day.id], title: "선택 확인", layout: .journal, includesMap: false, captions: [caption])
        #expect(current.chapters[0].captions.isEmpty)
        let pdf = try await session.renderBook(current, fontDirectory: BookExportTests().fonts)
        #expect(PDFDocument(data: pdf.data)?.string?.contains("마지막사진설명확인") == false)
    }
}

#endif
