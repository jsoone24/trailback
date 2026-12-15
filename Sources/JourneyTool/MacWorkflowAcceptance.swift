import Foundation
import PDFKit
import JourneyCore

/// Connected production APIs on exclusively new synthetic data. No model/network/UI automation.
enum MacWorkflowAcceptance {
    struct Report: Codable {
        let status: String
        let library: String
        let tripID: UUID
        let checks: [String]
        let originalHashes: [String: String]
        let pdfSHA256: [String: String]
        let unverified: [String]
    }
    enum Failure: LocalizedError {
        case check(String)
        var errorDescription: String? { switch self { case .check(let message): "Mac workflow check failed: \(message)" } }
    }
    static func run(at root: URL, fonts: URL) async throws {
        guard !FileManager.default.fileExists(atPath: root.path) else { throw JourneyTool.ToolError.existingDestination }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var checks: [String] = []
        func require(_ condition: Bool, _ name: String) throws {
            guard condition else { throw Failure.check(name) }
            checks.append(name)
        }
        // The fixture constructor owns this new subfolder and produces procedural JPEGs only.
        let fixture = root.appendingPathComponent("Fixture")
        try await DemoRecall.make(at: fixture, cameraOnly: true)
        let libraryURL = fixture.appendingPathComponent("Demo.journeylibrary")
        let photosFolder = fixture.appendingPathComponent("Photos")
        let session = try LibrarySession.open(at: libraryURL)
        let initial = try await session.snapshot()
        try require(initial.photos.count == 9 && initial.unavailablePhotoIDs.isEmpty, "reference_import_nine_originals")
        let originals = try Dictionary(uniqueKeysWithValues: initial.photos.map { photo in
            (photo.relativePath, try FileDigest.sha256(of: photosFolder.appendingPathComponent(photo.relativePath)))
        })
        try require(initial.photos.allSatisfy { $0.contentDigest == originals[$0.relativePath] }, "catalog_sha256_matches_original_bytes")
        let trip = try initial.trips.trips.first.unwrap("Missing synthetic trip")
        let journals = try await session.journalSnapshot()
        let days = journals.days.filter { $0.tripID == trip.trip.id }.sorted { $0.day < $1.day }
        let firstDay = try days.first.unwrap("Missing first journal day")
        let firstRevision = try journals.revision(for: firstDay.id).unwrap("Missing first journal revision")
        let photoID = try firstRevision.photoIDs.first.unwrap("Missing journal photograph")
        try require(initial.photos.allSatisfy { $0.metadata.latitude == nil && $0.metadata.longitude == nil } && initial.temporal.points.isEmpty,
            "camera_only_no_embedded_gps_or_track_observations")
        _ = try await session.setPhotoPlaceAnchor(photoID: photoID, expectedRevisionID: nil, placeName: "합성 기억 속 장소",
            coordinate: nil, radiusMeters: nil, reason: "연결 검증용 직접 입력이며 실제 방문 진술이 아닙니다.")
        let capture = try await session.captureKnowledge(title: "합성 여행 조사", text: "연결 흐름을 검증하는 직접 작성 자료입니다.", sourceURL: "https://example.org/journey-fixture")
        let knowledge = try await session.knowledgeSnapshot().items().first.unwrap("Missing captured research")
        _ = try await session.reviseKnowledge(itemID: capture.id, expectedRevisionID: knowledge.revision.id, title: knowledge.revision.title,
            notes: "아직 방문하지 않은 계획 자료", classification: .planned, tripID: trip.trip.id, day: firstDay.day, reason: "합성 계획 연결")
        let intention = ItineraryItemDraft(day: firstDay.day, kind: .place, title: "합성 계획 후보", notes: "시간 미정 · 실제 방문·예약을 뜻하지 않습니다.", knowledgeIDs: [capture.id])
        let interval = try TripRecallDay.days(for: trip.trip).first { $0.id == firstDay.day }
            .unwrap("Missing first comparison day").interval
        let timedIntention = ItineraryItemDraft(day: firstDay.day, kind: .note, title: "합성 첫날의 시간대 비교",
            start: interval.start, end: interval.end, notes: "기록과 시간이 겹쳐도 일정 완료를 뜻하지 않습니다.")
        let initialPlan = try await session.saveItinerary(tripID: trip.trip.id, expectedRevisionID: nil, items: [intention, timedIntention])
        var revisedIntention = intention
        revisedIntention.title = "합성 계획 수정"
        let plan = try await session.saveItinerary(tripID: trip.trip.id, expectedRevisionID: initialPlan.id,
            items: [revisedIntention, timedIntention])
        try require(plan.id != initialPlan.id && plan.items.contains(where: { $0.id == intention.id && $0.draft.title == revisedIntention.title }),
            "plan_revision_keeps_item_identity_and_edits_title")
        let comparison = try RecallPlanComparison(workspace: await session.tripWorkspace(tripID: trip.trip.id),
            plan: await session.itineraryWorkspace(tripID: trip.trip.id), dayKey: firstDay.day)
        let timedRecords = try comparison.rows.first { $0.id == timedIntention.id }.unwrap("Missing scheduled comparison")
        let untimedRecords = try comparison.rows.first { $0.id == intention.id }.unwrap("Missing untimed comparison")
        try require(comparison.planRevisionID == plan.id && comparison.dayPhotoCount == 6 && comparison.dayLocationCount == 0 &&
            comparison.unknownTimePhotoCount == 1 && timedRecords.photoCount == 6 && timedRecords.photoIDs.count == 6 &&
            timedRecords.locationCount == 0 && untimedRecords.timeWindow == nil && untimedRecords.photoIDs.isEmpty,
            "recall_compares_six_known_no_gps_photos_without_assigning_unknown_time_or_untimed_intent")
        let afterPlan = try await session.snapshot().temporal
        let afterJournal = try await session.journalSnapshot()
        try require(afterPlan.points.isEmpty && afterJournal.revisions.map(\.id) == journals.revisions.map(\.id), "plan_research_and_human_anchor_do_not_rewrite_observations_or_journals")
        let editedJournal = try await session.saveJournalDay(journalID: firstDay.id, expectedRevisionID: firstRevision.id,
            title: "합성 첫날 기록 수정", narrative: firstRevision.narrative, photoIDs: firstRevision.photoIDs,
            knowledgeIDs: firstRevision.knowledgeIDs, visitIDs: firstRevision.visitIDs)
        try require(editedJournal.id != firstRevision.id && editedJournal.title == "합성 첫날 기록 수정",
            "daily_journal_edit_creates_new_revision")
        let editedJournals = try await session.journalSnapshot()
        let captionText = "합성 책 설명 & © 2026\n개인 사진을 사용하지 않은 검증입니다."
        let caption = try BookPhotoCaption(journalID: firstDay.id, photoID: photoID, text: captionText)
        let composition = try BookComposition(title: "합성 연결 검증 & ©", layout: .journal, includesMap: true,
            orderedJournalIDs: days.map(\.id), selectedJournalIDs: Set(days.map(\.id)), captions: [caption])
        let savedBook = try await session.saveBookComposition(tripID: trip.trip.id, expectedRevisionID: nil, composition: composition)
        let book = try await session.prepareBook(tripID: trip.trip.id, journalIDs: composition.chapterIDs,
            title: composition.title, layout: composition.layout, includesMap: composition.includesMap, captions: composition.captions)
        let online = try await session.renderBook(book, fontDirectory: fonts)
        let onlinePDF = root.appendingPathComponent("Synthetic-online.pdf")
        try online.writeNew(to: onlinePDF)
        let text = PDFDocument(data: online.data)?.string ?? ""
        try require(text.contains("합성 책 설명 & © 2026") && text.contains("개인 사진을 사용하지 않은 검증입니다."), "pdf_kit_extracts_korean_symbols_and_human_caption")
        let photoBook = try await session.prepareBook(tripID: trip.trip.id, journalIDs: composition.chapterIDs,
            title: composition.title, layout: .photobook, includesMap: false, captions: composition.captions)
        let photoBookPDF = try await session.renderBook(photoBook, fontDirectory: fonts)
        try photoBookPDF.writeNew(to: root.appendingPathComponent("Synthetic-photobook.pdf"))
        try require(photoBookPDF.pageCount > 0 && !photoBookPDF.assets.isEmpty && photoBookPDF.sha256 != online.sha256
            && PDFDocument(data: photoBookPDF.data)?.string?.contains("합성 책 설명 & © 2026") == true,
            "photobook_layout_exports_verified_originals_and_caption")
        let imageCount = book.chapters.reduce(0) { $0 + $1.revision.photoIDs.count }
        try require(online.pageCount > 0 && online.assets.count == imageCount && !online.assets.isEmpty,
            "online_pdf_uses_verified_originals")

        // Only constructor-owned files are moved. Removing the known-empty directory prevents
        // a directory bookmark from following a simple rename and faking a disconnect.
        let parked = root.appendingPathComponent("Parked-photos")
        try FileManager.default.createDirectory(at: parked, withIntermediateDirectories: false)
        let names = try FileManager.default.contentsOfDirectory(atPath: photosFolder.path).sorted()
        guard Set(names) == Set(originals.keys) else { throw Failure.check("Unexpected generated source contents") }
        func reconnect() throws {
            if !FileManager.default.fileExists(atPath: photosFolder.path) {
                try FileManager.default.createDirectory(at: photosFolder, withIntermediateDirectories: false)
            }
            for name in names where FileManager.default.fileExists(atPath: parked.appendingPathComponent(name).path) {
                try FileManager.default.moveItem(at: parked.appendingPathComponent(name), to: photosFolder.appendingPathComponent(name))
            }
        }
        let offline: BookExportResult
        let offlinePreviews: BookExportResult
        do {
            for name in names { try FileManager.default.moveItem(at: photosFolder.appendingPathComponent(name), to: parked.appendingPathComponent(name)) }
            guard try FileManager.default.contentsOfDirectory(atPath: photosFolder.path).isEmpty else { throw Failure.check("Generated source is not empty") }
            try FileManager.default.removeItem(at: photosFolder)
            let disconnected = try LibrarySession.open(at: libraryURL)
            let state = try await disconnected.snapshot()
            try require(state.photos.count == 9 && state.unavailablePhotoIDs.count == 9, "disconnected_source_keeps_catalog_and_marks_all_originals_unavailable")
            var thumbnails = 0
            for photo in state.photos { if await disconnected.thumbnailData(for: photo.id) != nil { thumbnails += 1 } }
            try require(thumbnails == 9, "disconnected_source_retains_nine_cached_previews")
            let disconnectedComparison = try RecallPlanComparison(workspace: await disconnected.tripWorkspace(tripID: trip.trip.id),
                plan: await disconnected.itineraryWorkspace(tripID: trip.trip.id), dayKey: firstDay.day)
            try require(disconnectedComparison.planRevisionID == plan.id && disconnectedComparison.dayPhotoCount == 6 &&
                disconnectedComparison.rows.first { $0.id == timedIntention.id }?.photoIDs == timedRecords.photoIDs &&
                disconnectedComparison.unknownTimePhotoCount == 1, "disconnected_recall_comparison_retains_catalog_timing_and_same_photo_ids")
            offline = try await disconnected.renderBook(book, fontDirectory: fonts)
            let omissions = offline.issues.filter { if case .omitted = $0.kind { return true }; return false }
            try require(offline.assets.isEmpty && omissions.count == imageCount, "offline_pdf_reports_every_omitted_original_without_cached_image_substitution")
            try offline.writeNew(to: root.appendingPathComponent("Synthetic-offline.pdf"))
            offlinePreviews = try await disconnected.renderBook(book, fontDirectory: fonts, includesRetainedPreviews: true)
            let previews = offlinePreviews.issues.filter { $0.kind == .retainedPreview }
            let previewText = PDFDocument(data: offlinePreviews.data)?.string ?? ""
            try require(offlinePreviews.assets.isEmpty && previews.map(\.photoID) == book.chapters.flatMap(\.revision.photoIDs)
                && previewText.contains("저해상도 미리보기 · 원본 미확인") && !previewText.contains("미리보기 SHA-256:")
                && !previewText.contains("원본 SHA-256:") && previewText.contains("합성 책 설명 & © 2026"),
                "offline_opt_in_keeps_photo_order_and_marks_previews_without_claiming_original_hashes")
            try offlinePreviews.writeNew(to: root.appendingPathComponent("Synthetic-offline-previews.pdf"))
            try reconnect()
        } catch { try reconnect(); throw error }
        let reopened = try LibrarySession.open(at: libraryURL)
        let restored = try await reopened.snapshot()
        try require(restored.unavailablePhotoIDs.isEmpty && restored.photos.map(\.id) == initial.photos.map(\.id), "reconnect_restores_same_photo_identities")
        var restoredHashes: [String: String] = [:]
        for photo in restored.photos { restoredHashes[photo.relativePath] = try FileDigest.sha256(of: await reopened.originalURL(for: photo.id)) }
        try require(restoredHashes == originals, "all_nine_original_sha256_unchanged_after_connected_workflow")
        let restoredBook = try await reopened.renderBook(book, fontDirectory: fonts, includesRetainedPreviews: true)
        try require(restoredBook.assets.map(\.photoID) == online.assets.map(\.photoID) && !restoredBook.issues.contains { $0.kind == .retainedPreview },
            "reconnected_export_prefers_verified_originals_even_with_preview_option")
        let backupURL = root.appendingPathComponent("Backup.journeylibrary")
        try await reopened.backup(to: backupURL)
        let backup = try LibrarySession.open(at: backupURL)
        try require(try await backup.itineraryWorkspace(tripID: trip.trip.id).revision == plan, "backup_reopens_exact_plan_and_frozen_research")
        let backupComparison = try RecallPlanComparison(workspace: await backup.tripWorkspace(tripID: trip.trip.id),
            plan: await backup.itineraryWorkspace(tripID: trip.trip.id), dayKey: firstDay.day)
        try require(backupComparison.planRevisionID == plan.id && backupComparison.rows.map(\.id) == [intention.id, timedIntention.id] &&
            backupComparison.dayPhotoCount == 6 && backupComparison.dayLocationCount == 0 && backupComparison.unknownTimePhotoCount == 1 &&
            backupComparison.rows.first { $0.id == timedIntention.id }?.photoIDs == timedRecords.photoIDs,
            "backup_reopens_same_plan_comparison_and_timed_photo_identities")
        try require(try await backup.bookCompositionHistory(tripID: trip.trip.id).last == savedBook, "backup_reopens_exact_book_composition_and_caption")
        let copiedJournals = try await backup.journalSnapshot()
        try require(copiedJournals.revisions.map(\.id) == editedJournals.revisions.map(\.id) && copiedJournals.revisions.map(\.narrative) == editedJournals.revisions.map(\.narrative) && copiedJournals.revision(for: firstDay.id)?.title == editedJournal.title, "backup_retains_exact_journal_history_and_text")
        let report = Report(status: "passed_bounded_synthetic_mac_workflow", library: libraryURL.path, tripID: trip.trip.id, checks: checks,
            originalHashes: originals, pdfSHA256: ["Synthetic-online.pdf": online.sha256, "Synthetic-offline.pdf": offline.sha256,
                "Synthetic-offline-previews.pdf": offlinePreviews.sha256, "Synthetic-photobook.pdf": photoBookPDF.sha256],
            unverified: ["Native Mac GUI and keyboard acceptance is separate", "Physical external-drive eject/reconnect and real large RAW/HEIC collections", "Actual Gemma inference and AI result review", "Whole-product final acceptance remains open"])
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(report).write(to: root.appendingPathComponent("Report.json"), options: .withoutOverwriting)
        print("PASS: \(checks.count) connected synthetic Mac workflow checks; \(originals.count) original hashes unchanged")
        print(root.appendingPathComponent("Report.json").path)
    }
}

private extension Optional {
    func unwrap(_ message: String) throws -> Wrapped {
        guard let value = self else { throw MacWorkflowAcceptance.Failure.check(message) }
        return value
    }
}
