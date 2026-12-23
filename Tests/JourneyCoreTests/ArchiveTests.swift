import Testing
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
#if canImport(ImageIO)
import ImageIO
#endif
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif
import CSQLite
@testable import JourneyCore

struct ArchiveTests {
    @Test func referenceImportReopenAndBackupPreserveOriginals() async throws {
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        let image = try fixture.photo("a/DSCF0001.jpg")
        let original = try Data(contentsOf: image)
        let library = try LibrarySession.create(at: fixture.library, title: "Summer travel")
        let report = try await library.reference(folder: fixture.source, minimumAge: 0)
        #expect(report.imported == 1, "\(report.issues)")
        let first = try await library.snapshot()
        let photo = try #require(first.photos.first)
        #expect(photo.relativePath == "a/DSCF0001.jpg")
        #expect(photo.metadata.capturedAt == "2026:06:14 23:15:30")
        #expect(photo.metadata.dayKey == "2026-06-14")
        #expect(photo.metadata.timezoneOffset == "+09:00")
        #expect(photo.metadata.latitude == -33.5)
        #expect(photo.metadata.longitude == 151.2)
        #expect(photo.metadata.camera == "FUJIFILM X-T5")
        #expect(photo.metadata.width == 1200)
        let preview = try #require(await library.thumbnailData(for: photo.id))
        let imageSource = try #require(CGImageSourceCreateWithData(preview as CFData, nil))
        let decoded = try #require(CGImageSourceCreateImageAtIndex(imageSource, 0, nil))
        #expect(max(decoded.width, decoded.height) <= 640)
        #expect(try Data(contentsOf: image) == original)
        #expect(!FileManager.default.fileExists(atPath: fixture.library.appendingPathComponent("a/DSCF0001.jpg").path))
        let repeated = try await library.reference(folder: fixture.source, minimumAge: 0)
        #expect(repeated.imported == 0)
        #expect(repeated.unchanged == 1)
        let reopened = try LibrarySession.open(at: fixture.library)
        #expect(try await reopened.snapshot().photos.map(\.id) == [photo.id])
        let backup = fixture.root.appendingPathComponent("Backup.journeylibrary")
        try await library.backup(to: backup)
        let restored = try LibrarySession.open(at: backup)
        #expect(try await restored.snapshot().photos == first.photos)
        #expect(await restored.thumbnailData(for: photo.id) != nil)
        // A backup that is stopped leaves nothing behind at its destination.
        let stopped = fixture.root.appendingPathComponent("Stopped.journeylibrary")
        let attempt = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await library.backup(to: stopped)
        }
        await #expect(throws: CancellationError.self) { try await attempt.value }
        #expect(!FileManager.default.fileExists(atPath: stopped.path))
        // The copy is made under a hidden name and renamed when whole: neither a finished nor a stopped
        // backup leaves that hidden copy behind.
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: fixture.root.path).filter { $0.hasSuffix(".partial") }
        #expect(leftovers.isEmpty)
        #expect(LibrarySession.partialBackupURL(for: stopped).lastPathComponent == ".Stopped.journeylibrary.partial")
    }

    @Test func aBackupCutOffEarlierIsLeftAloneAndTheNextOneUsesAnotherHiddenName() async throws {
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        _ = try fixture.photo("sample.jpg")
        let library = try LibrarySession.create(at: fixture.library, title: "Interrupted")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let destination = fixture.root.appendingPathComponent("Copy.journeylibrary")
        // What a crash in the middle of a backup leaves: a hidden, half-made copy.
        let earlier = fixture.root.appendingPathComponent(".Copy.journeylibrary.partial")
        try FileManager.default.createDirectory(at: earlier, withIntermediateDirectories: false)
        let sentinel = earlier.appendingPathComponent("keep")
        try Data("untouched".utf8).write(to: sentinel)
        #expect(LibrarySession.partialBackupURL(for: destination).lastPathComponent == ".Copy.journeylibrary.2.partial")
        try await library.backup(to: destination)
        #expect(try String(contentsOf: sentinel, encoding: .utf8) == "untouched")
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent(".Copy.journeylibrary.2.partial").path))
        let restored = try LibrarySession.open(at: destination)
        #expect(try await restored.snapshot().photos.count == 1)
    }

    @Test func unavailableSourceKeepsCacheAndReturnsAfterReconnect() async throws {
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        let image = try fixture.photo("sample.jpg")
        let library = try LibrarySession.create(at: fixture.library, title: "Offline")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let photo = try #require(try await library.snapshot().photos.first)
        let stash = fixture.root.appendingPathComponent("stash.jpg")
        try FileManager.default.moveItem(at: image, to: stash)
        try FileManager.default.removeItem(at: fixture.source)
        let reopened = try LibrarySession.open(at: fixture.library)
        let offline = try await reopened.snapshot()
        #expect(offline.photos.count == 1)
        #expect(offline.unavailablePhotoIDs.contains(photo.id))
        #expect(offline.sources.first?.isAvailable == false)
        #expect(await reopened.thumbnailData(for: photo.id) != nil)
        try FileManager.default.createDirectory(at: fixture.source, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: stash, to: image)
        // Coming back to the app checks the folders alone, and reports only a change.
        #expect(try await reopened.refreshingConnections(of: offline)?.sources.first?.isAvailable == true)
        #expect(try await reopened.refreshingConnections(of: offline)?.unavailablePhotoIDs.isEmpty == true)
        let online = try await reopened.snapshot()
        #expect(online.unavailablePhotoIDs.isEmpty)
        #expect(online.sources.first?.isAvailable == true)
        #expect(try await reopened.refreshingConnections(of: online) == nil)
        try FileManager.default.moveItem(at: image, to: stash)
        try FileManager.default.removeItem(at: fixture.source)
        let away = try #require(try await reopened.refreshingConnections(of: online))
        #expect(away.sources.first?.isAvailable == false)
        #expect(away.unavailablePhotoIDs == [photo.id])
        #expect(away.changedPhotoIDs == online.changedPhotoIDs)
    }

    @Test func deferRecentFilesReportCorruptionAndDetectChanges() async throws {
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        let image = try fixture.photo("stable.jpg")
        let recent = try fixture.photo("exporting.jpg")
        let broken = fixture.source.appendingPathComponent("broken.jpg")
        try Data("not a photo".utf8).write(to: broken)
        try Data("movie".utf8).write(to: fixture.source.appendingPathComponent("clip.mov"))
        // Each file's age is set against one fixed moment and the first import counts from that same moment,
        // so how long this machine takes to get there cannot make a young file old: two minutes for the
        // settled photo, five seconds for the two still being written, against a fifteen-second minimum.
        let moment = Date()
        try FileManager.default.setAttributes([.modificationDate: moment.addingTimeInterval(-120)], ofItemAtPath: image.path)
        for young in [recent, broken] {
            try FileManager.default.setAttributes([.modificationDate: moment.addingTimeInterval(-5)], ofItemAtPath: young.path)
        }
        let library = try LibrarySession.create(at: fixture.library, title: "Export")
        let first = try await library.reference(folder: fixture.source, minimumAge: 15, progress: nil, now: { moment })
        #expect(first.imported == 1, "\(first.issues)")
        #expect(first.deferred == 2)
        #expect(first.unsupported == 1)
        let second = try await library.reference(folder: fixture.source, minimumAge: 0)
        #expect(second.failed == 1)
        #expect(second.imported == 1)
        try Data("replacement".utf8).write(to: image)
        let third = try await library.reference(folder: fixture.source, minimumAge: 0)
        #expect(third.changed == 1)
        #expect(try await library.snapshot().changedPhotoIDs.count == 1)
        #expect(third.failed == 1)
        #expect(try await library.snapshot().photos.count == 2)
    }

    @Test func safePathsRejectTraversalAndSymlinkEscape() throws {
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        let image = try fixture.photo("nested/safe.jpg")
        #expect(try SafePath.resolve("nested/safe.jpg", under: fixture.source) == image.resolvingSymlinksInPath())
        for bad in ["../outside.jpg", "/etc/passwd", "nested/../../escape", "", "./safe.jpg"] {
            #expect(throws: (any Error).self) { try SafePath.resolve(bad, under: fixture.source) }
        }
        // Windows lets only an administrator or a developer-mode user make a symbolic link; without that the link check is left out.
        do { try FileManager.default.createSymbolicLink(at: fixture.source.appendingPathComponent("escape"), withDestinationURL: fixture.root) }
        catch {
            #if os(Windows)
            return
            #else
            throw error
            #endif
        }
        #expect(throws: (any Error).self) { try SafePath.resolve("escape/secret.jpg", under: fixture.source) }
    }

    @Test func safePathAnswersFolderAndSiblingNamesLikeAFile() throws {
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        _ = try fixture.photo("nested/safe.jpg")
        // A relative path naming a folder gives the folder's path without a trailing slash, and the root's front stays "/root/".
        let root = fixture.source.resolvingSymlinksInPath()
        let folder = try SafePath.resolve("nested", under: root)
        #expect(folder.path == root.appendingPathComponent("nested").path)
        #expect(SafePath.relative(of: folder, under: root) == "nested")
        // A folder next to the root whose name starts with the root's name is not inside it.
        let sibling = URL(fileURLWithPath: root.path + "x/nested/safe.jpg")
        #expect(SafePath.relative(of: sibling, under: root) == nil)
        #expect(!SafePath.isSameOrInside(sibling, of: root))
    }

    @Test func invalidAndFutureLibrariesAreNeverReset() async throws {
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        try FileManager.default.createDirectory(at: fixture.library, withIntermediateDirectories: true)
        let sentinel = fixture.library.appendingPathComponent("keep.txt")
        try Data("preserve".utf8).write(to: sentinel)
        #expect(throws: (any Error).self) { try LibrarySession.create(at: fixture.library, title: "No") }
        #expect(throws: (any Error).self) { try LibrarySession.open(at: fixture.library) }
        #expect(try String(contentsOf: sentinel, encoding: .utf8) == "preserve")
        let valid = fixture.root.appendingPathComponent("Future.journeylibrary")
        _ = try LibrarySession.create(at: valid, title: "Future")
        let dbURL = valid.appendingPathComponent("Archive.sqlite")
        var db: OpaquePointer?
        #expect(sqlite3_open(dbURL.path, &db) == SQLITE_OK)
        #expect(sqlite3_exec(db, "PRAGMA user_version=999", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)
        let before = try Data(contentsOf: dbURL)
        #expect(throws: (any Error).self) { try LibrarySession.open(at: valid) }
        #expect(try Data(contentsOf: dbURL) == before)
    }

    @Test func missingPreviewRebuildAndDuplicateFilenames() async throws {
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        _ = try fixture.photo("a/same.jpg")
        _ = try fixture.photo("b/same.jpg")
        let library = try LibrarySession.create(at: fixture.library, title: "Duplicates")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let photos = try await library.snapshot().photos
        #expect(Set(photos.map(\.id)).count == 2)
        let photo = try #require(photos.first)
        try FileManager.default.removeItem(at: fixture.library.appendingPathComponent("Thumbnails/\(photo.id.uuidString).jpg"))
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        #expect(await library.thumbnailData(for: photo.id) != nil)
        #expect(try await library.snapshot().photos.count == 2)
    }


    @Test func cancellationKeepsCommittedRowsAndAllowsRetry() async throws {
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        for index in 0..<12 { _ = try fixture.photo("photo-\(index).jpg") }
        let library = try LibrarySession.create(at: fixture.library, title: "Cancel")
        let task = Task {
            try await library.reference(folder: fixture.source, minimumAge: 0) { update in
                if case .reading(let completed, _) = update, completed > 0 {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
        }
        do { _ = try await task.value; Issue.record("Expected cancellation") }
        catch is CancellationError { }
        let partial = try await library.snapshot()
        #expect(!partial.photos.isEmpty)
        // Windows can read all twelve before the cancel is seen; the rows kept and the retry are what this checks.
        #expect(partial.photos.count <= 12)
        let retry = try await library.reference(folder: fixture.source, minimumAge: 0)
        #expect(retry.imported + retry.unchanged == 12)
        #expect(try await library.snapshot().photos.count == 12)
    }

    @Test func orientationAndSeparateSourcesKeepStableIdentity() async throws {
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        let image = try fixture.photo("portrait.jpg", orientation: 6)
        let decoded = try PhotoDecoder.decode(image)
        let data = try #require(decoded.thumbnail)
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let thumbnail = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(thumbnail.height > thumbnail.width)
        #expect(decoded.metadata.orientation == 6)
        let second = fixture.root.appendingPathComponent("Second source")
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: false)
        try FileManager.default.copyItem(at: image, to: second.appendingPathComponent("portrait.jpg"))
        let library = try LibrarySession.create(at: fixture.library, title: "Identity")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        _ = try await library.reference(folder: second, minimumAge: 0)
        let snapshot = try await library.snapshot()
        #expect(snapshot.sources.count == 2)
        #expect(Set(snapshot.photos.map(\.id)).count == 2)
        let nestedBackup = fixture.library.appendingPathComponent("Thumbnails/Nested.journeylibrary")
        do { try await library.backup(to: nestedBackup); Issue.record("Backup must not recurse into its own previews") }
        catch { #expect(!FileManager.default.fileExists(atPath: nestedBackup.path)) }
        let backup = fixture.root.appendingPathComponent("Reserved.journeylibrary")
        try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: false)
        let sentinel = backup.appendingPathComponent("keep")
        try Data("untouched".utf8).write(to: sentinel)
        do { try await library.backup(to: backup); Issue.record("Must reject an existing backup destination") }
        catch { #expect(try String(contentsOf: sentinel, encoding: .utf8) == "untouched") }
    }


    @Test func contentDuplicatesAndRawCompanionsPreserveEveryReference() async throws {
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        let first = try fixture.photo("one/image.jpg")
        let second = fixture.source.appendingPathComponent("two/copy.jpg")
        try FileManager.default.createDirectory(at: second.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: first, to: second)
        let library = try LibrarySession.create(at: fixture.library, title: "Relations")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let snapshot = try await library.snapshot()
        #expect(snapshot.photos.count == 2)
        let photo = try #require(snapshot.photos.first)
        #expect(photo.contentDigest?.count == 64)
        var legacy = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(photo)) as? [String: Any])
        legacy.removeValue(forKey: "contentDigest")
        let oldRecord = try JSONDecoder().decode(PhotoRecord.self, from: JSONSerialization.data(withJSONObject: legacy))
        #expect(oldRecord.id == photo.id)
        #expect(oldRecord.contentDigest == nil)
        #expect(snapshot.relationships.duplicateIDs(for: photo.id).count == 1)
        let raw = PhotoRecord(id: UUID(), sourceID: photo.sourceID, relativePath: "one/image.RAF", fingerprint: photo.fingerprint, metadata: photo.metadata, previewIssue: nil, contentDigest: nil)
        // Synthetic domain records test pairing rules, not RAF decoder support.
        let relations = PhotoRelationships(photos: snapshot.photos + [raw])
        #expect(relations.companionIDs(for: raw.id) == [photo.id])
        #expect(relations.representativeID(for: raw.id) == photo.id)
        let unrelated = PhotoRecord(id: UUID(), sourceID: UUID(), relativePath: "one/image.RAF", fingerprint: photo.fingerprint, metadata: photo.metadata, previewIssue: nil, contentDigest: nil)
        #expect(PhotoRelationships(photos: [photo, unrelated]).companionIDs(for: unrelated.id).isEmpty)
    }

    @Test func photoRelationshipsWorkedOutBesideTheReadsMatchThoseWorkedOutInTurn() async throws {
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        let first = try fixture.photo("one/image.jpg")
        _ = try fixture.photo("one/other.jpg", camera: "X-H2", longitudeEast: 21.1)
        for copy in ["two/copy.jpg", "three/again.jpg"] {
            let target = fixture.source.appendingPathComponent(copy)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: first, to: target)
        }
        let library = try LibrarySession.create(at: fixture.library, title: "Relations")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        await library.useRoutingWorkers(1)
        let inTurn = try await library.snapshot()
        await library.useRoutingWorkers(8)
        let beside = try await library.snapshot()
        #expect(beside.photos.map(\.id) == inTurn.photos.map(\.id))
        #expect(inTurn.photos.contains { inTurn.relationships.duplicateCount(for: $0.id) == 2 })
        for photo in inTurn.photos {
            #expect(beside.relationships.duplicateIDs(for: photo.id) == inTurn.relationships.duplicateIDs(for: photo.id))
            #expect(beside.relationships.duplicateCount(for: photo.id) == inTurn.relationships.duplicateCount(for: photo.id))
            #expect(beside.relationships.companionIDs(for: photo.id) == inTurn.relationships.companionIDs(for: photo.id))
            #expect(beside.relationships.representativeID(for: photo.id) == inTurn.relationships.representativeID(for: photo.id))
        }
    }

    @Test func relinkChecksContentAndPreservesPhotoIdentity() async throws {
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        let image = try fixture.photo("image.jpg")
        let bytes = try Data(contentsOf: image)
        let library = try LibrarySession.create(at: fixture.library, title: "Relink")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let before = try await library.snapshot()
        let source = try #require(before.sources.first)
        let newRoot = fixture.root.appendingPathComponent("Restored source")
        try FileManager.default.createDirectory(at: newRoot, withIntermediateDirectories: true)
        try bytes.write(to: newRoot.appendingPathComponent("image.jpg"))
        try FileManager.default.removeItem(at: fixture.source)
        let matched = try await library.relink(sourceID: source.id, to: newRoot)
        #expect(matched == 1)
        let after = try await library.snapshot()
        #expect(after.photos.map(\.id) == before.photos.map(\.id))
        #expect(after.sources.first?.record.originalPath == newRoot.standardizedFileURL.resolvingSymlinksInPath().path)
        #expect(after.unavailablePhotoIDs.isEmpty)
        #expect(after.changedPhotoIDs.isEmpty)
        let wrongRoot = fixture.root.appendingPathComponent("Wrong source")
        try FileManager.default.createDirectory(at: wrongRoot, withIntermediateDirectories: true)
        try Data(repeating: 0, count: bytes.count).write(to: wrongRoot.appendingPathComponent("image.jpg"))
        do { _ = try await library.relink(sourceID: source.id, to: wrongRoot); Issue.record("Hash mismatch must reject relink") }
        catch { #expect(try await library.snapshot().sources.first?.record.originalPath == newRoot.standardizedFileURL.resolvingSymlinksInPath().path) }
        #expect(try Data(contentsOf: newRoot.appendingPathComponent("image.jpg")) == bytes)
    }

    @Test func largeSyntheticCollectionRetainsAllRowsAndFindsDuplicates() async throws {
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        let prototype = try fixture.photo("prototype.jpg")
        for index in 0..<249 {
            try FileManager.default.copyItem(at: prototype, to: fixture.source.appendingPathComponent("frame-\(index).jpg"))
        }
        let library = try LibrarySession.create(at: fixture.library, title: "Collection")
        let first = try await library.reference(folder: fixture.source, minimumAge: 0)
        #expect(first.imported == 250)
        let snapshot = try await library.snapshot()
        #expect(snapshot.photos.count == 250)
        #expect(Set(first.addedPhotoIDs) == Set(snapshot.photos.map(\.id)))
        #expect(first.withCaptureTime == 250 && first.withCoordinates == 250 && first.withPreview == 250)
        #expect(Set(first.addedPhotoExamples).count == 5)
        #expect(Set(first.addedPhotoExamples).isSubset(of: Set(snapshot.photos.map(\.id))))
        let photo = try #require(snapshot.photos.first)
        #expect(snapshot.relationships.duplicateIDs(for: photo.id).count == 249)
        let repeatScan = try await library.reference(folder: fixture.source, minimumAge: 0)
        #expect(repeatScan.unchanged == 250)
        #expect(repeatScan.imported == 0 && repeatScan.addedPhotoIDs.isEmpty)
        _ = try fixture.photo("late.jpg", includeMetadata: false)
        let late = try await library.reference(folder: fixture.source, minimumAge: 0)
        let latePhoto = try #require(try await library.snapshot().photos.first { $0.filename == "late.jpg" })
        #expect(late.unchanged == 250 && late.addedPhotoIDs == [latePhoto.id])
        #expect(late.withCoordinates == 0 && late.withCaptureTime == 0 && late.withPreview == 1)
    }

    /// A folder large enough to be looked at in parts finds exactly the originals that went away or
    /// changed, on opening and on coming back with the folder reconnected.
    @Test func largeFolderReportsTheSameMissingAndChangedOriginals() async throws {
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        let prototype = try fixture.photo("prototype.jpg")
        for index in 0..<319 {
            try FileManager.default.copyItem(at: prototype, to: fixture.source.appendingPathComponent("frame-\(index).jpg"))
        }
        let library = try LibrarySession.create(at: fixture.library, title: "Large folder")
        #expect(try await library.reference(folder: fixture.source, minimumAge: 0).imported == 320)
        #expect(Database.decodingParts(320, perPart: 64).count > 1)
        let photos = try await library.snapshot().photos
        let byName = Dictionary(uniqueKeysWithValues: photos.map { ($0.filename, $0.id) })
        let gone = ["frame-3.jpg", "frame-77.jpg", "frame-150.jpg", "frame-318.jpg"]
        let edited = ["frame-0.jpg", "frame-64.jpg", "frame-200.jpg", "prototype.jpg"]
        for name in gone { try FileManager.default.removeItem(at: fixture.source.appendingPathComponent(name)) }
        for name in edited {
            let handle = try FileHandle(forWritingTo: fixture.source.appendingPathComponent(name))
            try handle.seekToEnd(); try handle.write(contentsOf: Data("more".utf8)); try handle.close()
        }
        let expectedMissing = Set(gone.compactMap { byName[$0] })
        let expectedChanged = Set(edited.compactMap { byName[$0] })
        let reopened = try LibrarySession.open(at: fixture.library)
        let online = try await reopened.snapshot()
        #expect(online.unavailablePhotoIDs == expectedMissing)
        #expect(online.changedPhotoIDs == expectedChanged)

        let stash = fixture.root.appendingPathComponent("stash")
        try FileManager.default.createDirectory(at: stash, withIntermediateDirectories: false)
        let names = try FileManager.default.contentsOfDirectory(atPath: fixture.source.path)
        for name in names { try FileManager.default.moveItem(at: fixture.source.appendingPathComponent(name), to: stash.appendingPathComponent(name)) }
        try FileManager.default.removeItem(at: fixture.source)
        let away = try #require(try await reopened.refreshingConnections(of: online))
        #expect(away.unavailablePhotoIDs == Set(photos.map(\.id)))
        try FileManager.default.createDirectory(at: fixture.source, withIntermediateDirectories: false)
        for name in names { try FileManager.default.moveItem(at: stash.appendingPathComponent(name), to: fixture.source.appendingPathComponent(name)) }
        let back = try #require(try await reopened.refreshingConnections(of: away))
        #expect(back.unavailablePhotoIDs == expectedMissing)
        #expect(back.changedPhotoIDs == expectedChanged)
    }

    @Test func unknownTimeDoesNotUseFilesystemDateOrMachineTimezone() throws {
        #expect(PhotoMetadata.captureDay("2026:06:14 23:59:59") == "2026-06-14")
        #expect(PhotoMetadata.captureDay("2026:04:31 10:00:00") == nil)
        #expect(PhotoMetadata.captureDay("2026:06:14 99:00:00") == nil)
        #expect(PhotoMetadata.captureDay(nil) == nil)
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        let image = try fixture.photo("unknown.jpg", includeMetadata: false)
        let decoded = try PhotoDecoder.decode(image)
        #expect(decoded.metadata.capturedAt == nil)
        #expect(decoded.metadata.dayKey == nil)
        #expect(decoded.metadata.timezoneOffset == nil)
    }

    /// A folder's photos imported, then a few originals edited and one removed, for the reads in parts.
    private func editedLargeFolder(_ fixture: ArchiveFixture, count: Int) async throws -> (library: LibrarySession, photos: [PhotoRecord]) {
        let prototype = try fixture.photo("prototype.jpg", gpsUTC: "2026:06:14 14:15:30")
        for index in 1..<count {
            try FileManager.default.copyItem(at: prototype, to: fixture.source.appendingPathComponent("frame-\(index).jpg"))
        }
        let library = try LibrarySession.create(at: fixture.library, title: "Parts")
        #expect(try await library.reference(folder: fixture.source, minimumAge: 0).imported == count)
        for name in ["frame-5.jpg", "frame-30.jpg"] {
            let handle = try FileHandle(forWritingTo: fixture.source.appendingPathComponent(name))
            try handle.seekToEnd(); try handle.write(contentsOf: Data("more".utf8)); try handle.close()
        }
        try FileManager.default.removeItem(at: fixture.source.appendingPathComponent("frame-17.jpg"))
        return (library, try await library.snapshot().photos)
    }

    /// The GPS facts a trip's photos gain are read in parts on every core and are those read one at a time.
    @Test func photoGPSFactsReadInPartsAreThoseReadOneAtATime() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (_, photos) = try await editedLargeFolder(fixture, count: 80)
        #expect(Database.decodingParts(photos.count, perPart: 16).count > 1)
        let serial = try LibrarySession.photoGPSFacts(of: photos, under: fixture.source, width: 1)
        let parallel = try LibrarySession.photoGPSFacts(of: photos, under: fixture.source, width: 4)
        #expect(LibrarySession.sameGPSFacts(serial, parallel))
        #expect(serial.compactMap { $0 }.count == 77 && serial.compactMap { $0 }.allSatisfy { !$0.timestamp.isEmpty })
    }

    /// Relinking checks the photos on every core: the same fingerprints, and the error of the first
    /// photo in order whose content contradicts the record, as checking one at a time.
    @Test func relinkChecksOnEveryCoreAreThoseOneAtATime() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (_, photos) = try await editedLargeFolder(fixture, count: 40)
        let ordered = photos.sorted { $0.relativePath < $1.relativePath }
        let outcome = { (width: Int) in Result { try LibrarySession.relinkChecks(ordered, under: fixture.source, width: width) } }
        // The edited originals no longer have their recorded size: the first of them in order fails.
        #expect(ParallelWork.sameOutcome(outcome(1), outcome(4), ==))
        let message = { (result: Result<[FileFingerprint?], any Error>) -> String? in
            guard case .failure(LibraryError.sourceRelink(let text)) = result else { return nil }
            return text
        }
        let firstEdited = try #require(ordered.first { ["frame-5.jpg", "frame-30.jpg"].contains($0.filename) })
        #expect(message(outcome(4))?.hasPrefix(firstEdited.filename) == true)
        // Without the edited ones, every present original is checked; the removed one is not there.
        let kept = ordered.filter { !["frame-5.jpg", "frame-30.jpg"].contains($0.filename) }
        let serial = try LibrarySession.relinkChecks(kept, under: fixture.source, width: 1)
        #expect(try LibrarySession.relinkChecks(kept, under: fixture.source, width: 4) == serial)
        #expect(serial.filter { $0 == nil }.count == 1 && serial.count == kept.count)
    }

    /// A task cancelled before relinking gets from the checks on every core what checking one at a time
    /// gives: an earlier photo's own error before any hashing, else `CancellationError` at the first
    /// photo whose content is hashed, whichever thread checked which photo.
    @Test func cancelledRelinkChecksOnEveryCoreAreThoseOneAtATime() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (_, photos) = try await editedLargeFolder(fixture, count: 40)
        let named = { (name: String) in try #require(photos.first { $0.filename == name }) }
        let resized = try named("frame-5.jpg"), ok = try named("frame-3.jpg"), missing = try named("frame-17.jpg")
        #expect(ok.contentDigest != nil)
        let outcomes = { (photos: [PhotoRecord]) in
            await Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return [1, 4].map { width in Result { try LibrarySession.relinkChecks(photos, under: fixture.source, width: width) } }
            }.value
        }
        let sized = await outcomes([resized, ok])
        #expect(ParallelWork.sameOutcome(sized[0], sized[1], ==))
        guard case .failure(LibraryError.sourceRelink(let text)) = sized[1] else { Issue.record("\(sized[1])"); return }
        #expect(text.hasPrefix(resized.filename))
        let hashed = await outcomes([ok, missing])
        #expect(ParallelWork.sameOutcome(hashed[0], hashed[1], ==))
        guard case .failure(let error) = hashed[1] else { Issue.record("\(hashed[1])"); return }
        #expect(error is CancellationError)
        let longer = await outcomes([ok, try named("frame-4.jpg"), try named("frame-6.jpg"), missing, resized])
        #expect(ParallelWork.sameOutcome(longer[0], longer[1], ==))
        guard case .failure(let first) = longer[1] else { Issue.record("\(longer[1])"); return }
        #expect(first is CancellationError)
    }

    /// The self-check of looks at files compares nothing in a cancelled task, whose serial look throws
    /// where helper threads go on.
    @Test func fileLookSelfCheckSkipsACancelledTask() async {
        let cancelledSerial: Result<Int, any Error> = .failure(CancellationError())
        await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            ParallelWork.checkFileLooks(Result<Int, any Error>.success(1), "would trap", same: { ParallelWork.sameOutcome($0, $1, ==) },
                serial: { cancelledSerial }, parallel: { .success(1) })
        }.value
    }

    /// The digest that asks a stop closure asks it after every block, as the task's cancellation is
    /// looked at, and throws at once when told to stop; never told, it is the plain digest.
    @Test func digestWithStopStopsWithinABlock() throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let file = fixture.root.appendingPathComponent("blocks.bin")
        try Data((0..<(3 * 1_048_576 + 17)).map { UInt8(truncatingIfNeeded: $0 &* 31) }).write(to: file)
        var asked = 0
        #expect(try FileDigest.sha256(of: file) { asked += 1; return false } == FileDigest.sha256(of: file))
        #expect(asked == 4)
        asked = 0
        #expect(throws: CancellationError.self) { try FileDigest.sha256(of: file) { asked += 1; return asked == 2 } }
        #expect(asked == 2)
    }

    /// A library's photo folders are found on every core and resolve to what finding them one at a time gives.
    @Test func photoFoldersFoundOnEveryCoreAreThoseFoundOneAtATime() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Folders")
        var folders: [URL] = []
        for index in 0..<4 {
            let folder = fixture.root.appendingPathComponent("Folder \(index)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: try fixture.photo("seed-\(index).jpg"), to: folder.appendingPathComponent("image.jpg"))
            _ = try await library.reference(folder: folder, minimumAge: 0)
            folders.append(folder)
        }
        try FileManager.default.removeItem(at: folders[2])
        let sources = try await library.snapshot().sources.map(\.record)
        #expect(sources.count == 4)
        let serial = try await library.resolveAll(sources, width: 1).map { $0?.url }
        let parallel = try await library.resolveAll(sources, width: 4).map { $0?.url }
        #expect(parallel == serial && serial.filter { $0 == nil }.count == 1)
        let snapshot = try await library.snapshot()
        #expect(snapshot.sources.map(\.isAvailable) == serial.map { $0 != nil })
    }
}
