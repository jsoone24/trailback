import Testing
import Foundation
@testable import JourneyCore

struct PhotoImportProgressTests {
    actor Updates {
        var values: [PhotoImportProgress] = []
        func append(_ value: PhotoImportProgress) { values.append(value) }
    }

    @Test func discoveryCanCancelBeforeDecodingAnyOriginal() async throws {
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        _ = try fixture.photo("one.jpg")
        let library = try LibrarySession.create(at: fixture.library, title: "Discovery")
        let updates = Updates()
        let task = Task {
            try await library.reference(folder: fixture.source, minimumAge: 0) { update in
                await updates.append(update)
                if case .discovering = update { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await updates.values.first == .discovering(files: 0, photos: 0))
        #expect(try await library.snapshot().photos.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.library.appendingPathComponent("Thumbnails").path).isEmpty)
        #expect(try await library.reference(folder: fixture.source, minimumAge: 0).imported == 1)
    }

    @Test func unchangedAndDeferredScansKeepReportingReadingProgress() async throws {
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        for index in 0..<20 { _ = try fixture.photo("photo-\(index).jpg") }
        try Data("unsupported".utf8).write(to: fixture.source.appendingPathComponent("clip.mov"))
        let library = try LibrarySession.create(at: fixture.library, title: "Rescan")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let id = try #require(try await library.snapshot().sources.first?.id)
        for minimumAge in [0.0, 86_400.0] {
            let updates = Updates()
            let report = try await library.rescan(sourceID: id, minimumAge: minimumAge) { await updates.append($0) }
            let values = await updates.values
            #expect(values.contains(.discovering(files: 21, photos: 20)))
            let completed = values.compactMap { update -> Int? in
                if case .reading(let count, let total) = update, total == 20 { return count }
                return nil
            }
            #expect(completed.first == 0)
            #expect(completed.contains { $0 > 0 && $0 < 20 })
            #expect(completed.last == 20)
            #expect(completed == completed.sorted())
            #expect(report.unsupported == 1)
            #expect(minimumAge == 0 ? report.unchanged == 20 : report.deferred == 20)
        }
    }

    /// The next slice is decoded and hashed while the one before is saved: every record must still be
    /// what the file gives when it is read by itself, through a stopped rescan and a full one.
    @Test func readingAheadKeepsWhatEachFileGivesByItself() async throws {
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        for index in 0..<300 {
            _ = try fixture.photo(String(format: "day-%d/photo-%03d.jpg", index / 50, index), includeGPS: index % 3 != 0,
                camera: "X-T\(index % 7)", wallTime: String(format: "2026:06:%02d 1%d:%02d:30", 10 + index / 50, index % 10, index % 60),
                longitudeEast: 151 + Double(index) / 1000)
        }
        let broken = fixture.source.appendingPathComponent("day-2/broken.jpg"), empty = fixture.source.appendingPathComponent("day-4/empty.jpg")
        try Data("not a photo".utf8).write(to: broken)
        try Data().write(to: empty)
        for file in [broken, empty] { try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -120)], ofItemAtPath: file.path) }
        let library = try LibrarySession.create(at: fixture.library, title: "Read ahead")

        func expectRecordsMatchFiles() async throws -> [PhotoRecord] {
            let photos = try await library.snapshot().photos
            #expect(photos.count == 300)
            for photo in photos {
                let file = fixture.source.appendingPathComponent(photo.relativePath)
                let decoded = try PhotoDecoder.decode(file)
                #expect(photo.metadata == decoded.metadata)
                #expect(photo.contentDigest == (try FileDigest.sha256(of: file)))
                #expect(photo.fingerprint == (try FileFingerprint.read(file)))
                #expect(photo.previewIssue == nil)
                #expect((try? Data(contentsOf: library.thumbnailURL(photo.id))) == decoded.thumbnail)
            }
            return photos.sorted { $0.relativePath < $1.relativePath }
        }

        let report = try await library.reference(folder: fixture.source, minimumAge: 0)
        #expect(report.imported == 300 && report.failed == 1 && report.deferred == 1)
        let imported = try await expectRecordsMatchFiles()
        #expect(Set(imported.map(\.relativePath)).count == 300)

        // Missing previews across many slices are read again; a rescan stopped part way leaves the rest.
        for photo in imported.enumerated() where photo.offset % 5 == 0 { try FileManager.default.removeItem(at: library.thumbnailURL(photo.element.id)) }
        let id = try #require(try await library.snapshot().sources.first?.id)
        let stopped = Task {
            try await library.rescan(sourceID: id, minimumAge: 0) { update in
                if case .reading(let completed, _) = update, completed >= 120 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await stopped.value }
        let rescan = try await library.rescan(sourceID: id, minimumAge: 0)
        #expect(rescan.unchanged == 300 && rescan.imported == 0 && rescan.failed == 1 && rescan.deferred == 1)
        #expect(try await expectRecordsMatchFiles() == imported)
    }

    /// Top-level folders walked side by side give the one walk's files and errors in its order, with
    /// one worker or four, and the scan imports and counts the same as with one worker.
    @Test(.enabled(if: getuid() != 0, "root reads through mode-0 folders")) func folderWalkSplitByTopLevelFoldersMatchesOneWalk() async throws {
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        let manager = FileManager.default
        for index in 0..<40 { _ = try fixture.photo(String(format: "day-%d/%@photo-%02d.jpg", index % 6, index % 4 == 0 ? "inner/" : "", index)) }
        _ = try fixture.photo("top.jpg")
        for path in ["day-1/clip.mov", "notes.txt", ".hidden/photo.jpg", "bundle.app/inside.jpg", "old.journeylibrary/photo.jpg"] {
            try manager.createDirectory(at: fixture.source.appendingPathComponent(path).deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: fixture.source.appendingPathComponent(path))
        }
        let closed = [fixture.source.appendingPathComponent("day-3/closed"), fixture.source.appendingPathComponent("closed-top")]
        for folder in closed {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: folder.appendingPathComponent("inside.jpg"))
            try manager.setAttributes([.posixPermissions: 0], ofItemAtPath: folder.path)
        }
        defer { for folder in closed { try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) } }
        try manager.createSymbolicLink(at: fixture.source.appendingPathComponent("linked"), withDestinationURL: fixture.source.appendingPathComponent("day-2"))

        let library = fixture.library
        let plain = try #require(try LibrarySession.scanEvents(fixture.source, library: library, splitting: false, cancel: nil, accessValidation: nil)).events
        #expect(LibrarySession.splitFolderCount(fixture.source) == 2)
        #expect(LibrarySession.splitFolderCount(fixture.source, enough: 100) >= 7)
        #expect(plain.filter { if case .error = $0 { true } else { false } }.count == 2)
        for width in [1, 4] {
            #expect(try LibrarySession.splitScanEvents(fixture.source, library: library, width: width, accessValidation: nil) == plain)
        }

        let session = try LibrarySession.create(at: fixture.library, title: "Split walk")
        let updates = Updates()
        let report = try await session.reference(folder: fixture.source, minimumAge: 0) { await updates.append($0) }
        let photos = plain.filter { if case .file(_, true) = $0 { true } else { false } }.count
        let files = plain.filter { if case .file = $0 { true } else { false } }.count
        #expect(photos >= 41 && files >= photos + 2)
        #expect(report.imported == photos && report.unsupported == files - photos && report.failed == 2 && report.requiresRescan)
        #expect(await updates.values.contains(.discovering(files: files, photos: photos)))
        #expect(Set(try await session.snapshot().photos.map(\.relativePath)).count == photos)
    }

    /// What a rescan finds and keeps, apart from the new records' own ids.
    struct ScanOutcome: Equatable {
        struct Row: Equatable { let path: [UInt8]; let fingerprint: FileFingerprint; let metadata: PhotoMetadata; let previewIssue: String?; let digest: String?; let preview: Data? }
        let counts: [Int]
        let issues: [String]
        let retries: [PhotoImportRetry]
        let requiresRescan: Bool
        let rows: [Row]
        let previews: Int
    }

    static func outcome(_ report: ImportReport, _ library: LibrarySession) async throws -> ScanOutcome {
        let photos = try await library.snapshot().photos.sorted { Array($0.relativePath.utf8).lexicographicallyPrecedes(Array($1.relativePath.utf8)) }
        return ScanOutcome(
            counts: [report.imported, report.unchanged, report.changed, report.deferred, report.unsupported, report.failed,
                     report.withCaptureTime, report.withCoordinates, report.withPreview, report.addedPhotoIDs.count],
            issues: report.issues, retries: report.retryPaths, requiresRescan: report.requiresRescan,
            rows: photos.map { ScanOutcome.Row(path: Array($0.relativePath.utf8), fingerprint: $0.fingerprint, metadata: $0.metadata,
                previewIssue: $0.previewIssue, digest: $0.contentDigest, preview: try? Data(contentsOf: library.thumbnailURL($0.id))) },
            previews: try FileManager.default.contentsOfDirectory(atPath: library.thumbnailURL(UUID()).deletingLastPathComponent().path).count)
    }

    /// A rescan that reads decodes and hashes ahead on eight threads finds and keeps what the
    /// one-file-at-a-time loop does: unchanged files, missing previews, missing digests, changed,
    /// new, young, empty and broken files, an empty record, a decomposed file name, a duplicate, a missing
    /// file, a path through a linked folder and one outside the folder.
    @Test func sideBySideRescanKeepsWhatOneFileAtATimeKeeps() async throws {
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        let seed = try fixture.photo("seed.jpg")
        for index in 0..<150 {
            let url = fixture.source.appendingPathComponent(String(format: "day-%d/IMG_%04d.jpg", index / 40, index))
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if index % 9 == 0 {
                _ = try fixture.photo(String(format: "day-%d/IMG_%04d.jpg", index / 40, index), includeGPS: index % 2 == 0, camera: "X-T\(index % 5)")
            } else {
                try FileManager.default.copyItem(at: seed, to: url)
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -120)], ofItemAtPath: url.path)
            }
        }
        _ = try fixture.photo("day-1/cafe\u{301}.jpg", camera: "NFD")
        let one = try LibrarySession.create(at: fixture.root.appendingPathComponent("One.journeylibrary"), title: "One")
        let wide = try LibrarySession.create(at: fixture.root.appendingPathComponent("Wide.journeylibrary"), title: "Wide")
        for library in [one, wide] { _ = try await library.reference(folder: fixture.source, minimumAge: 0) }

        // The same changes to both libraries' records and previews, and to the shared originals.
        var emptied: [PhotoRecord] = []
        for library in [one, wide] {
            for photo in try await library.snapshot().photos {
                let number = Int(photo.relativePath.filter(\.isNumber)) ?? -1
                if number % 11 == 3 { try FileManager.default.removeItem(at: library.thumbnailURL(photo.id)) }
                if number % 13 == 5 { try await library.testSave(photo.withoutDigest) }
                if photo.relativePath.hasSuffix("IMG_0000.jpg") { try await library.testEmptyPayload(photo.id); emptied.append(photo) }
            }
        }
        let other = try fixture.photo("other.jpg", camera: "Other")
        for index in [7, 64, 121] {
            let url = fixture.source.appendingPathComponent(String(format: "day-%d/IMG_%04d.jpg", index / 40, index))
            try FileManager.default.removeItem(at: url)
            try FileManager.default.copyItem(at: other, to: url)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -100)], ofItemAtPath: url.path)
        }
        for index in 150..<170 { _ = try fixture.photo(String(format: "day-%d/IMG_%04d.jpg", index / 40, index), camera: "New\(index % 3)") }
        let empty = fixture.source.appendingPathComponent("day-2/empty.jpg"), broken = fixture.source.appendingPathComponent("day-3/broken.jpg")
        try Data().write(to: empty); try Data("not a photo".utf8).write(to: broken)
        for file in [empty, broken] { try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -120)], ofItemAtPath: file.path) }
        // The young file is dated at one fixed moment and both imports count ages from that same moment, so it
        // stays young however long the first import takes on this machine.
        let moment = Date()
        _ = try fixture.photo("day-0/young.jpg")
        try FileManager.default.setAttributes([.modificationDate: moment], ofItemAtPath: fixture.source.appendingPathComponent("day-0/young.jpg").path)
        try FileManager.default.createSymbolicLink(at: fixture.source.appendingPathComponent("linked"), withDestinationURL: fixture.source.appendingPathComponent("day-0"))

        let root = fixture.source.standardizedFileURL.resolvingSymlinksInPath()
        let found = try FileManager.default.subpathsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".jpg") && !$0.hasPrefix("linked") }
        let candidates = found.map { root.appendingPathComponent($0) } + [
            root.appendingPathComponent("day-4/IMG_0160.jpg"),   // a new file named twice
            root.appendingPathComponent("linked/IMG_0001.jpg"),
            root.appendingPathComponent("day-2/gone.jpg"),
            fixture.root.appendingPathComponent("outside.jpg")
        ]
        var outcomes: [ScanOutcome] = []
        for (offset, (library, width)) in [(one, 1), (wide, 8)].enumerated() {
            let source = try #require(try await library.testSource())
            let report = try await library.ingestPhotos(source: source, root: root, candidates: candidates, minimumAge: 60,
                initialReport: ImportReport(), progress: nil, width: width, now: { moment })
            // The empty record is put back so that the library can be listed again.
            try await library.testSave(emptied[offset])
            outcomes.append(try await Self.outcome(report, library))
        }
        #expect(outcomes[0] == outcomes[1])
        #expect(outcomes[0].counts[0] == 21 && outcomes[0].counts[2] == 3 && outcomes[0].counts[3] == 2 && outcomes[0].counts[5] == 5)
        #expect(outcomes[0].rows.contains { $0.path == Array("day-1/cafe\u{301}.jpg".utf8) })
    }

    /// A record written while the loop waits, by this session or by another connection, is read as it is
    /// then at every width.
    @Test func sideBySideRescanReadsRecordsAgainAfterAWriteInBetween() async throws {
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        let seed = try fixture.photo("seed.jpg")
        for index in 0..<100 {
            let url = fixture.source.appendingPathComponent(String(format: "IMG_%04d.jpg", index))
            try FileManager.default.copyItem(at: seed, to: url)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -120)], ofItemAtPath: url.path)
        }
        let root = fixture.source.standardizedFileURL.resolvingSymlinksInPath()
        var outcomes: [ScanOutcome] = []
        for width in [1, 2, 8] {
            let location = fixture.root.appendingPathComponent("W\(width).journeylibrary")
            let library = try LibrarySession.create(at: location, title: "W\(width)")
            _ = try await library.reference(folder: fixture.source, minimumAge: 0)
            let source = try #require(try await library.testSource())
            let report = try await library.scan(source: source, root: root, minimumAge: 0, progress: { update in
                guard case .reading(let completed, _) = update else { return }
                if completed == 8 { try? await library.testShiftFingerprint("IMG_0020.jpg") }
                if completed == 40 {
                    let database = try? Database(url: location.appendingPathComponent("Archive.sqlite"), create: false)
                    if let database, let photo = try? database.photo(sourceID: source.id, relativePath: "IMG_0050.jpg") { try? database.save(photo.shifted) }
                }
            }, width: width)
            outcomes.append(try await Self.outcome(report, library))
        }
        #expect(outcomes.allSatisfy { $0 == outcomes[0] })
        #expect(outcomes[0].counts[2] == 2 && outcomes[0].counts[1] == 99)
    }

    /// One old time for every fixture below, so that their records compare equal.
    static let old = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - 120).rounded(.down))

    /// A folder of 120 unchanged copies, already in a library, for the tests below; one fixture each,
    /// since they change the originals.
    static func unchangedFolder() async throws -> (ArchiveFixture, LibrarySession, SourceRecord, URL) {
        let fixture = try ArchiveFixture()
        let seed = try fixture.photo("seed.jpg")
        for index in 0..<120 {
            let url = fixture.source.appendingPathComponent(String(format: "IMG_%04d.jpg", index))
            try FileManager.default.copyItem(at: seed, to: url)
            try FileManager.default.setAttributes([.modificationDate: Self.old], ofItemAtPath: url.path)
        }
        try FileManager.default.setAttributes([.modificationDate: Self.old], ofItemAtPath: seed.path)
        let library = try LibrarySession.create(at: fixture.library, title: "Files")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let source = try #require(try await library.testSource())
        return (fixture, library, source, fixture.source.standardizedFileURL.resolvingSymlinksInPath())
    }

    /// Files met after the loop waited are read as they are then, not as they were before: a file overwritten, one touched just now and a preview removed while the loop waits for its
    /// progress at the eighth file are found changed, young and without a preview at every width.
    @Test func sideBySideRescanReadsFilesAfterTheLoopWaited() async throws {
        var outcomes: [ScanOutcome] = []
        for width in [1, 2, 8] {
            let (fixture, library, source, root) = try await Self.unchangedFolder()
            defer { fixture.clean() }
            let photos = try await library.snapshot().photos
            let preview = library.thumbnailURL(try #require(photos.first { $0.relativePath == "IMG_0102.jpg" }).id)
            // The scan counts ages from one fixed moment and the touched file is dated at it, so a slow machine cannot age it.
            let moment = Date()
            let report = try await library.scan(source: source, root: root, minimumAge: 60, progress: { update in
                guard case .reading(8, _) = update else { return }
                let changed = root.appendingPathComponent("IMG_0100.jpg"), young = root.appendingPathComponent("IMG_0101.jpg")
                try? (Data(contentsOf: changed) + Data("trailer".utf8)).write(to: changed)
                try? FileManager.default.setAttributes([.modificationDate: Self.old], ofItemAtPath: changed.path)
                try? FileManager.default.setAttributes([.modificationDate: moment], ofItemAtPath: young.path)
                try? FileManager.default.removeItem(at: preview)
            }, width: width, now: { moment })
            outcomes.append(try await Self.outcome(report, library))
        }
        #expect(outcomes.allSatisfy { $0 == outcomes[0] })
        #expect(outcomes[0].counts[1] == 119 && outcomes[0].counts[2] == 1 && outcomes[0].counts[3] == 1)
        #expect(outcomes[0].retries.map(\.relativePath) == ["IMG_0101.jpg"])
        #expect(outcomes[0].previews == 121)
    }

    /// Catch-up looks at every file a second time after its first look: a file overwritten while the loop
    /// waits is deferred for a retry at every width.
    @Test func sideBySideCatchUpLooksAtEachFileAgain() async throws {
        var outcomes: [ScanOutcome] = []
        for width in [1, 8] {
            let (fixture, library, source, root) = try await Self.unchangedFolder()
            defer { fixture.clean() }
            let report = try await library.scan(source: source, root: root, minimumAge: 15, progress: { update in
                guard case .reading(8, _) = update else { return }
                let changed = root.appendingPathComponent("IMG_0100.jpg")
                try? (Data(contentsOf: changed) + Data("trailer".utf8)).write(to: changed)
                try? FileManager.default.setAttributes([.modificationDate: Self.old], ofItemAtPath: changed.path)
            }, approvedRoot: fixture.source, width: width)
            outcomes.append(try await Self.outcome(report, library))
        }
        #expect(outcomes[0] == outcomes[1])
        #expect(outcomes[0].counts[3] == 1 && outcomes[0].counts[2] == 0)
        #expect(outcomes[0].retries == [PhotoImportRetry(relativePath: "IMG_0100.jpg", reason: .deferred)])
    }

    /// The eight files after each wait are looked up side by side at width 8: a scan of nested folders with
    /// unchanged, changed, young, empty, broken, linked and unreadable entries, missing previews and
    /// digests before changed files in the same stretch, and files changed, removed, touched and stripped
    /// of a preview by the progress callback inside the stretch that follows (after slow work, and in
    /// stretches with none), finds and keeps at width 8
    /// what it does at width 1.
    @Test(.enabled(if: getuid() != 0, "root reads through the mode-0 folder")) func lookingUpAStretchSideBySideKeepsWhatEachFileGivesAtItsTurn() async throws {
        var outcomes: [ScanOutcome] = []
        for width in [1, 8] {
            let fixture = try ArchiveFixture()
            let locked = fixture.source.appendingPathComponent("day-3/locked")
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path); fixture.clean() }
            let seed = try fixture.photo("seed.jpg")
            @Sendable func name(_ index: Int) -> String {
                String(format: index < 80 ? "day-0/IMG_%04d.jpg" : index < 160 ? "day-1/sub/IMG_%04d.jpg" : "day-2/IMG_%04d.jpg", index)
            }
            for index in 0..<240 {
                let url = fixture.source.appendingPathComponent(name(index))
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: seed, to: url)
                try FileManager.default.setAttributes([.modificationDate: Self.old], ofItemAtPath: url.path)
            }
            try FileManager.default.setAttributes([.modificationDate: Self.old], ofItemAtPath: seed.path)
            let hidden = try fixture.photo("day-3/locked/hidden.jpg")
            try FileManager.default.setAttributes([.modificationDate: Self.old], ofItemAtPath: hidden.path)
            let library = try LibrarySession.create(at: fixture.library, title: "Looks")
            _ = try await library.reference(folder: fixture.source, minimumAge: 0)
            let root = fixture.source.standardizedFileURL.resolvingSymlinksInPath()
            @Sendable func url(_ index: Int) -> URL { root.appendingPathComponent(name(index)) }
            @Sendable func change(_ index: Int) {
                try? (Data(contentsOf: url(index)) + Data("trailer".utf8)).write(to: url(index))
                try? FileManager.default.setAttributes([.modificationDate: Self.old], ofItemAtPath: url(index).path)
            }
            let photos = try await library.snapshot().photos
            func record(_ index: Int) throws -> PhotoRecord { try #require(photos.first { $0.relativePath == name(index) }) }
            // Slow work early in a stretch, quick files after it.
            for index in [1, 41, 81, 161] { try FileManager.default.removeItem(at: library.thumbnailURL(try record(index).id)) }
            for index in [2, 50, 130] { try await library.testSave(try record(index).withoutDigest) }
            for index in [5, 45, 87, 170] { change(index) }
            let empty = root.appendingPathComponent("day-1/empty.jpg"), broken = root.appendingPathComponent("day-2/broken.jpg")
            try Data().write(to: empty); try Data("not a photo".utf8).write(to: broken)
            for file in [empty, broken] { try FileManager.default.setAttributes([.modificationDate: Self.old], ofItemAtPath: file.path) }
            // The young and the touched file are dated at one fixed moment and the scan counts ages from it, so a slow machine cannot age them.
            let moment = Date()
            _ = try fixture.photo("day-0/young.jpg")
            try FileManager.default.setAttributes([.modificationDate: moment], ofItemAtPath: root.appendingPathComponent("day-0/young.jpg").path)
            try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("day-2/link.jpg"), withDestinationURL: seed)
            try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("linked"), withDestinationURL: root.appendingPathComponent("day-0"))
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
            let preview = library.thumbnailURL(try record(38).id)

            let source = try #require(try await library.testSource())
            let report = try await library.scan(source: source, root: root, minimumAge: 60, progress: { update in
                guard case .reading(let completed, _) = update else { return }
                if completed == 8 { change(9); change(15) }
                if completed == 24 { change(25); change(31) }
                if completed == 32 {
                    try? FileManager.default.removeItem(at: url(34))
                    try? FileManager.default.setAttributes([.modificationDate: moment], ofItemAtPath: url(36).path)
                    try? FileManager.default.removeItem(at: preview)
                }
            }, width: width, now: { moment })
            let outcome = try await Self.outcome(report, library)
            outcomes.append(ScanOutcome(counts: outcome.counts, issues: outcome.issues.map { $0.replacingOccurrences(of: root.path, with: "<root>") },
                retries: outcome.retries, requiresRescan: outcome.requiresRescan, rows: outcome.rows, previews: outcome.previews))
        }
        #expect(outcomes[0] == outcomes[1])
        // imported, unchanged, changed, deferred, unsupported, failed
        #expect(Array(outcomes[0].counts[0...5]) == [0, 231, 8, 3, 0, 3])
        #expect(outcomes[0].requiresRescan)
    }

    @Test func aFingerprintReadAgainOnTheSameURLSeesTheFileAsItIsNow() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fingerprint-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("photo.jpg")
        try Data(count: 10).write(to: file)
        let first = try FileFingerprint.read(file)
        #expect(first.bytes == 10)
        try Data(count: 99).write(to: file)
        #expect(try FileFingerprint.read(file).bytes == 99)
        // The first read on a worker, the second elsewhere, as the look and the file's turn do.
        let early = try await Task.detached { try FileFingerprint.read(file) }.value
        #expect(early.bytes == 99)
        try Data(count: 7).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: early.modified.addingTimeInterval(-60)], ofItemAtPath: file.path)
        let later = try await Task.detached { try FileFingerprint.read(file) }.value
        #expect(later.bytes == 7)
        #expect(later != early)
        #expect(try FileFingerprint.read(file) == later)
    }
}

extension LibrarySession {
    func testSource() throws -> SourceRecord? { try database.sources().first }
    func testSave(_ photo: PhotoRecord) throws { try database.save(photo) }
    func testEmptyPayload(_ id: UUID) throws { try database.execute("UPDATE photos SET payload=x'' WHERE id=?", [.text(id.uuidString)]) }
    func testShiftFingerprint(_ path: String) throws {
        guard let photo = try database.photos().first(where: { $0.relativePath == path }) else { return }
        try database.save(photo.shifted)
    }
}

extension PhotoRecord {
    var withoutDigest: PhotoRecord {
        PhotoRecord(id: id, sourceID: sourceID, relativePath: relativePath, fingerprint: fingerprint, metadata: metadata, previewIssue: previewIssue, contentDigest: nil)
    }
    var shifted: PhotoRecord {
        PhotoRecord(id: id, sourceID: sourceID, relativePath: relativePath, fingerprint: FileFingerprint(bytes: fingerprint.bytes + 1, modified: fingerprint.modified),
            metadata: metadata, previewIssue: previewIssue, contentDigest: contentDigest)
    }
}
