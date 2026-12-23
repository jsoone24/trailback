import Foundation
import JourneyCore

// 책 만들기 as the Mac app's book sheet runs it (`BookExportSheet`): the saved composition read against the
// trip's days, the preview built as a job, and the PDF saved where the owner picks. Off the Mac the book's map
// pictures come from the screen: the core asks it for each one with a `map.snapshot` request, which the screen
// answers with a MapLibre picture of the OpenStreetMap tiles it shows and their credit.

struct BookCompositionParams: Decodable, Sendable {
    let tripID: UUID
    /// The day on screen when the sheet opened, offered as 이날만.
    let day: String?
}

struct BookCaptionValue: Codable, Sendable {
    let journalID: UUID
    let photoID: UUID
    let text: String
}

/// The sheet's settings, sent with book.saveComposition and book.render.
struct BookSettingsParams: Decodable, Sendable {
    let tripID: UUID
    let title: String
    let layout: BookLayout
    let includesMap: Bool
    let includesRetainedPreviews: Bool?
    let order: [UUID]
    let selected: [UUID]
    let captions: [BookCaptionValue]?
    let expectedRevisionID: UUID?
}

struct BookSaveParams: Decodable, Sendable {
    let pdfPath: String
    let to: String
}

struct BookDayChoice: Encodable, Sendable {
    let id: UUID
    /// The day's date, as the sheet's toggle reads it.
    let title: String
    /// The chapter's own title and its photo count ("3일차 · 사진 52장 중 40장").
    let detail: String
    let photoIDs: [UUID]
}

struct BookCompositionResult: Encodable, Sendable {
    let title: String
    let layout: BookLayout
    let includesMap: Bool
    let includesRetainedPreviews: Bool
    let order: [UUID]
    let selected: [UUID]
    let captions: [BookCaptionValue]
    let days: [BookDayChoice]
    let offeredDay: UUID?
    let photoLimit: Int
    let revisionID: UUID?
}

struct BookRevisionResult: Encodable, Sendable { let revisionID: UUID }

struct BookIssueValue: Encodable, Sendable {
    let chapterDay: String
    let filename: String
    let pageNumber: Int
    let message: String
    let recovery: String
}

/// A rendered book, in job.done's `book`.
struct BookRendered: Encodable, Sendable {
    let pdfPath: String
    let pageCount: Int
    let sha256: String
    let issues: [BookIssueValue]
}

struct BookSavedResult: Encodable, Sendable {
    let saved: Bool
    let status: String
}

/// map.snapshot's params and the screen's answer (windows-app/src/map/snapshot.ts).
struct MapSnapshotRequest: Encodable, Sendable {
    struct Frame: Codable, Sendable { let x: Double, y: Double, width: Double, height: Double }
    let frame: Frame
    let width: Int
    let height: Int
    let style: String
    let poi: Bool
}

struct MapSnapshotAnswer: Decodable, Sendable {
    let path: String
    let frame: MapSnapshotRequest.Frame
    let attribution: String?
}

extension TrailbackService {
    // MARK: Composition

    func bookComposition(_ input: BookCompositionParams) async throws -> BookCompositionResult {
        var phases = PhaseTrace("book.composition")
        let session = try openSession()
        let trip = try await loadTrip(input.tripID, reloading: false)
        phases.step("loadTrip")
        let (snapshot, _) = try await currentSnapshot(refreshing: false)
        phases.step("snapshot")
        let tripTitle = snapshot.trips.trips.first { $0.trip.id == input.tripID }?.trip.title ?? ""
        let journals = try await session.bookJournals(tripID: input.tripID, days: trip.days)
        phases.step("bookJournals")
        let saved = try await session.bookCompositionHistory(tripID: input.tripID).last
        phases.step("history")
        let available = journals.days.filter { $0.tripID == input.tripID }.sorted { $0.chronologicalStart < $1.chronologicalStart }.map(\.id)

        var title = tripTitle, layout = BookLayout.journal, includesMap = true
        var order = available, selected = Array(available.prefix(180))
        var captions: [BookPhotoCaption] = []
        if let saved {
            // `BookExportSheet.applyComposition`: days that were drafts keep their place and captions; a day
            // the saved order has never seen is placed by date and left unchosen.
            let value = saved.composition
            title = value.title; layout = value.layout; includesMap = value.includesMap
            let carried = journals.bookCarryOver(value, tripID: input.tripID)
            let retained = carried.ordered.filter { available.contains($0) }
            let start = { (id: UUID) in journals.days.first { $0.id == id }?.chronologicalStart ?? .distantFuture }
            var merged = retained
            for id in available where !retained.contains(id) {
                merged.insert(id, at: merged.firstIndex { start($0) > start(id) } ?? merged.endIndex)
            }
            order = merged
            let chosen = carried.selected.intersection(available)
            selected = merged.filter { chosen.contains($0) }
            captions = carried.captions
        }
        let offered = input.day.flatMap { journals.bookJournalID(tripID: input.tripID, day: $0) }.flatMap { available.contains($0) ? $0 : nil }
        let days = order.compactMap { id -> BookDayChoice? in
            guard let day = journals.days.first(where: { $0.id == id }), let revision = journals.revision(for: id) else { return nil }
            let count = revision.photoIDs.count
            let photos = count > BookChapter.photoLimit
                ? String(localized: "사진 \(String(describing: count))장 중 \(String(describing: BookChapter.photoLimit))장")
                : AppLanguage.photos(count, prefixed: true)
            let chapter = BookChapter.title(revision.title, tripTitle: revision.sources.tripTitle, day: day)
            return BookDayChoice(id: id, title: day.displayDate, detail: [chapter, photos].compactMap { $0 }.joined(separator: " · "),
                                 photoIDs: revision.photoIDs)
        }
        return BookCompositionResult(title: title, layout: layout, includesMap: includesMap, includesRetainedPreviews: false,
            order: order, selected: selected,
            captions: captions.map { BookCaptionValue(journalID: $0.journalID, photoID: $0.photoID, text: $0.text) },
            days: days, offeredDay: offered, photoLimit: BookChapter.photoLimit, revisionID: saved?.id)
    }

    func saveBookComposition(_ input: BookSettingsParams) async throws -> BookRevisionResult {
        let session = try openSession()
        let trip = try await loadTrip(input.tripID, reloading: false)
        let composition = try Self.composition(input)
        let revision = try await session.saveBookComposition(tripID: input.tripID, expectedRevisionID: input.expectedRevisionID,
                                                             composition: composition, days: trip.days)
        return BookRevisionResult(revisionID: revision.id)
    }

    private static func captions(_ input: BookSettingsParams) throws -> [BookPhotoCaption] {
        do {
            return try (input.captions ?? []).filter { !$0.text.isEmpty }
                .map { try BookPhotoCaption(journalID: $0.journalID, photoID: $0.photoID, text: $0.text) }
                .sorted { $0.id < $1.id }
        } catch { throw ServiceError.invalidParams(String(localized: "제목·사진 설명의 길이와 고른 날 수를 확인하고 분량을 줄여주세요.")) }
    }

    private static func composition(_ input: BookSettingsParams) throws -> BookComposition {
        do {
            return try BookComposition(title: input.title, layout: input.layout, includesMap: input.includesMap, orderedJournalIDs: input.order,
                                       selectedJournalIDs: Set(input.selected), captions: try captions(input))
        } catch let error as ServiceError { throw error }
        catch { throw ServiceError.invalidParams(String(localized: "제목·사진 설명의 길이와 고른 날 수를 확인하고 분량을 줄여주세요.")) }
    }

    // MARK: Preview

    /// Builds the book as the Mac's preview does (`BookExportSheet.render`): prepared from the chosen days in the
    /// sheet's order, its maps drawn, then printed. A newer build stops the one running, as on the Mac.
    func startBook(_ input: BookSettingsParams) async throws -> JobStarted {
        let session = try openSession()
        let trip = try await loadTrip(input.tripID, reloading: false)
        let captions = try Self.captions(input)
        let chosen = Set(input.selected)
        let chapters = input.order.filter { chosen.contains($0) }
        guard let fonts = bookFonts, FileManager.default.fileExists(atPath: fonts.appendingPathComponent("PDF").path) else {
            throw ServiceError(kind: "resources", message: String(localized: "책 글꼴을 찾지 못했습니다. Trailback를 다시 설치하세요."))
        }
        if let running = bookJob { running.task.cancel(); await running.task.value }
        let maps = bookMaps[input.tripID] ?? BookMapSnapshots(source: { [weak self] frame in await self?.mapPicture(frame) })
        bookMaps[input.tripID] = maps
        let folder = previewFolder.appendingPathComponent("books", isDirectory: true)
        let id = UUID(), notify = self.notify
        @Sendable func send<P: Encodable & Sendable>(_ method: String, _ params: P) {
            if let data = try? RPC.encoder.encode(RPC.Notification(method: method, params: params)) { notify(data) }
        }
        send("job.progress", JobProgress(jobID: id, activity: String(localized: "책을 만드는 중…"), help: nil, fraction: nil, canCancel: true))
        let task = Task {
            var done: JobDone
            do {
                let book = try await session.prepareBook(tripID: input.tripID, journalIDs: chapters, title: input.title, layout: input.layout,
                                                         includesMap: input.includesMap, captions: captions, days: trip.days, map: nil)
                let pictures = await maps.backgrounds(for: book)
                try Task.checkCancellation()
                let result = try await session.renderBook(book, fontDirectory: fonts,
                                                          includesRetainedPreviews: input.includesRetainedPreviews ?? false, maps: pictures)
                try Task.checkCancellation()
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let file = folder.appendingPathComponent("\(result.sha256).pdf")
                try ReplaceableFile.write(result.data, to: file)
                let path = Self.nativePath(file.path)
                await self.keepBook(result, at: path)
                done = JobDone(jobID: id, outcome: "done", status: nil, failure: nil, report: nil)
                done.book = BookRendered(pdfPath: path, pageCount: result.pageCount, sha256: result.sha256, issues: result.issues.map {
                    BookIssueValue(chapterDay: $0.chapterDay, filename: $0.filename, pageNumber: $0.pageNumber, message: $0.message, recovery: $0.recovery)
                })
            } catch is CancellationError {
                done = JobDone(jobID: id, outcome: "cancelled", status: String(localized: "미리보기 만들기를 멈췄습니다. 파일은 저장하지 않았습니다."),
                               failure: nil, report: nil)
            } catch {
                let text = OwnerErrorText(error)
                let line = [String(localized: "미리보기를 만들지 못했습니다") + " · " + text.message, text.suggestion].filter { !$0.isEmpty }.joined(separator: " ")
                done = JobDone(jobID: id, outcome: "failed", status: line, failure: JobFailure(message: text.message,
                               suggestion: text.suggestion.isEmpty ? nil : text.suggestion,
                               technical: text.technical, recovery: OwnerErrorWords.recovery(text.recovery)), report: nil)
            }
            await self.endBookJob(id)
            send("job.done", done)
        }
        bookJob = (id, task)
        return JobStarted(jobID: id)
    }

    private func endBookJob(_ id: UUID) { if bookJob?.id == id { bookJob = nil } }

    /// Keeps the last few previews for `book.savePDF`; older files are removed.
    private func keepBook(_ result: BookExportResult, at path: String) {
        books[path] = result
        bookOrder.removeAll { $0 == path }; bookOrder.append(path)
        while bookOrder.count > 4 {
            let old = bookOrder.removeFirst()
            books[old] = nil
            try? FileManager.default.removeItem(atPath: old)
        }
    }

    /// PDF로 저장…: the preview's own bytes, written as a new file where the owner picked (`BookExportSheet.save`).
    func saveBookPDF(_ input: BookSaveParams) async throws -> BookSavedResult {
        let session = try openSession()
        guard let result = books[input.pdfPath] else {
            throw ServiceError(kind: "notFound", message: String(localized: "미리보기를 다시 만든 뒤 저장하세요."))
        }
        let target = URL(fileURLWithPath: input.to)
        do {
            try session.validateExternalExportDestination(target)
            try result.writeNew(to: target)
        } catch {
            let text = OwnerErrorText(error)
            let line = [String(localized: "PDF를 저장하지 못했습니다") + " · " + text.message, text.suggestion].filter { !$0.isEmpty }.joined(separator: " ")
            throw ServiceError(kind: "core", message: line)
        }
        return BookSavedResult(saved: true, status: String(localized: "저장했습니다 · \(String(describing: target.lastPathComponent))"))
    }

    // MARK: Map pictures from the screen

    /// One map picture from the screen, as MapKit gives one on the Mac (`BookMapSnapshots.snapshot`): a flat light
    /// map without points of interest, at the Mac's picture size. Nil when the screen cannot draw it (offline, an
    /// older screen) or takes too long; the book then prints the schematic map, as a Mac offline does.
    func mapPicture(_ frame: BookMapFrame) async -> BookMapBackground? {
        guard frame.width > 0, frame.height > 0, frame.width <= 1.000_001, frame.height <= 1.000_001, !Task.isCancelled else { return nil }
        let size = BookMapSnapshots.pictureSize
        let request = MapSnapshotRequest(frame: .init(x: frame.x, y: frame.y, width: frame.width, height: frame.height),
                                         width: Int(size.width), height: Int(size.height), style: "light", poi: false)
        guard case .success(let value) = await ask("map.snapshot", request, timeout: 40),
              let data = try? RPC.encoder.encode(value),
              let answer = try? RPC.decoder.decode(MapSnapshotAnswer.self, from: data) else { return nil }
        let file = URL(fileURLWithPath: answer.path)
        defer { try? FileManager.default.removeItem(at: file) }
        guard let image = try? Data(contentsOf: file), !image.isEmpty else { return nil }
        let shown = BookMapFrame(x: answer.frame.x, y: answer.frame.y, width: answer.frame.width, height: answer.frame.height)
        // A picture that shows clearly less than the asked area would cut the day's lines off (as on the Mac).
        guard shown.width >= frame.width * 0.9, shown.height >= frame.height * 0.9 else { return nil }
        let credit = answer.attribution?.trimmingCharacters(in: .whitespacesAndNewlines)
        return BookMapBackground(image: image, frame: shown, attribution: credit?.isEmpty == false ? credit : "© OpenStreetMap contributors")
    }

    /// Sends the screen a request and waits for its answer, at most `timeout` seconds; cancelling the waiting task
    /// stops the wait.
    func ask<P: Encodable & Sendable>(_ method: String, _ params: P, timeout: Double) async -> Result<JSONValue, ServiceError> {
        askedCount += 1
        let id = "core-\(askedCount)"
        guard let line = try? RPC.encoder.encode(RPC.Outgoing(id: id, method: method, params: params)) else {
            return .failure(ServiceError(kind: "core", message: "The request could not be written."))
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                asked[id] = continuation
                notify(line)
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                    await self?.finishAsk(id, .failure(ServiceError(kind: "timeout", message: "\(method) took too long.")))
                }
            }
        } onCancel: {
            Task { [weak self] in await self?.finishAsk(id, .failure(ServiceError(kind: "cancelled", message: "Cancelled."))) }
        }
    }

    /// The screen's answer to one of `ask`'s requests. An answer nobody waits for (late, or cancelled) is dropped.
    func answered(_ id: String, _ result: JSONValue?, _ error: RPC.ResponseError?) {
        if let error {
            finishAsk(id, .failure(ServiceError(code: error.code ?? -32000, kind: "screen", message: error.message ?? "The screen could not answer.")))
        } else {
            finishAsk(id, .success(result ?? .null))
        }
    }

    private func finishAsk(_ id: String, _ result: Result<JSONValue, ServiceError>) {
        asked.removeValue(forKey: id)?.resume(returning: result)
    }
}
