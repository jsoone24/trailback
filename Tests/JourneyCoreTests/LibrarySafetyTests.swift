import Foundation
import Testing
@testable import JourneyCore

/// The library keeps copies of its own database, and one damaged record does not keep it closed.
struct LibrarySafetyTests {
    private func count(_ sql: String, in url: URL) throws -> Int {
        let database = try Database(url: url, create: false, readOnly: true)
        return try database.rows("SELECT CAST(count(*) AS BLOB) FROM (\(sql))").first.flatMap { Int(String(decoding: $0, as: UTF8.self)) } ?? -1
    }

    /// A library makes no copies of itself unless a session is told to keep them: neither the daily copy
    /// nor one before an automatic pass is made, and no Snapshots folder appears.
    @Test func aLibraryMakesNoCopyOfItsOwnUnlessToldTo() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        _ = try f.photo("A.jpg")
        let session = try LibrarySession.create(at: f.library, title: "No copies")
        _ = try await session.reference(folder: f.source, minimumAge: 0)
        #expect(await session.takeDailySnapshotIfDue() == nil)
        #expect(await session.snapshotBeforeAutomaticRewrite("trip analysis") == nil)
        #expect(!FileManager.default.fileExists(atPath: session.snapshotsURL.path))
    }

    @Test func dailyCopiesOpenAsLibrariesAndOnlyTheNewestTwoStay() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        _ = try f.photo("A.jpg")
        let session = try LibrarySession.create(at: f.library, title: "Copies")
        await session.setKeepsAutomaticCopies(true)
        _ = try await session.reference(folder: f.source, minimumAge: 0)
        let start = Date(timeIntervalSince1970: 1_781_161_600)
        let first = try #require(await session.takeDailySnapshotIfDue(now: start))
        #expect(first.deletingLastPathComponent().standardizedFileURL == session.snapshotsURL.standardizedFileURL)
        #expect(first.lastPathComponent == ArchiveSnapshots.name(at: start))
        // Within the day nothing more is copied.
        #expect(await session.takeDailySnapshotIfDue(now: start.addingTimeInterval(3_600)) == nil)
        for day in 1...3 { #expect(await session.takeDailySnapshotIfDue(now: start.addingTimeInterval(Double(day) * 90_000)) != nil) }
        let kept = ArchiveSnapshots.copies(in: session.snapshotsURL)
        // The newest two; the newest copy a day old is one of them here.
        #expect(kept.count == 2)
        #expect(!kept.contains { $0.url.lastPathComponent == first.lastPathComponent })
        #expect(try FileManager.default.contentsOfDirectory(atPath: session.snapshotsURL.path).count == 2)
        // Each copy is a whole Journey library database with the photo in it.
        let newest = try #require(kept.last?.url)
        #expect(try count("SELECT 1 FROM photos", in: newest) == 1)
        #expect(try count("SELECT 1 FROM photos", in: f.library.appendingPathComponent("Archive.sqlite")) == 1)
    }

    /// A run of automatic passes, each copying first, cannot push out the last copy from before them.
    @Test func aDayOldCopyOutlastsARunOfAutomaticCopies() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        _ = try f.photo("A.jpg")
        let session = try LibrarySession.create(at: f.library, title: "Copies")
        await session.setKeepsAutomaticCopies(true)
        _ = try await session.reference(folder: f.source, minimumAge: 0)
        let start = Date(timeIntervalSince1970: 1_781_161_600)
        let before = try #require(await session.takeDailySnapshotIfDue(now: start))
        for pass in 0..<5 {
            #expect(await session.snapshotBeforeAutomaticRewrite("pass", now: start.addingTimeInterval(90_000 + Double(pass) * 1_900)) != nil)
        }
        let kept = ArchiveSnapshots.copies(in: session.snapshotsURL).map(\.url.lastPathComponent)
        #expect(kept.count == 3)
        #expect(kept.first == before.lastPathComponent)
    }

    @Test func aCopyCutShortByACrashIsRemovedByTheNextCopy() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let session = try LibrarySession.create(at: f.library, title: "Partial")
        await session.setKeepsAutomaticCopies(true)
        let folder = session.snapshotsURL
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let leftOver = folder.appendingPathComponent(".Archive-20260101-000000.sqlite.partial")
        let other = folder.appendingPathComponent(".notes.partial")
        try Data("x".utf8).write(to: leftOver)
        try Data("x".utf8).write(to: other)
        #expect(await session.takeDailySnapshotIfDue() != nil)
        #expect(!FileManager.default.fileExists(atPath: leftOver.path))
        #expect(FileManager.default.fileExists(atPath: other.path))
    }

    @Test func theClockZonePassKeepsTheDatabaseAsItWasBeforeItWrites() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        for (i, hour) in ["09", "15", "20"].enumerated() {
            _ = try f.photo("unzoned-\(i).jpg", includeUTCOffset: false, camera: "Phone", wallTime: "2026:06:14 \(hour):10:00",
                gpsUTC: "2026:06:14 \(hour):09:58")
        }
        let session = try LibrarySession.create(at: f.library, title: "Before rewrite")
        await session.setKeepsAutomaticCopies(true)
        _ = try await session.reference(folder: f.source, minimumAge: 0)
        let photos = try await session.snapshot().photos
        let trip = try await session.saveTrip(title: "Trip", start: Date(timeIntervalSince1970: 1_781_308_800),
            end: Date(timeIntervalSince1970: 1_781_568_000), timeZoneID: "Asia/Seoul", photoIDs: photos.map(\.id), evidenceSourceIDs: [])
        #expect(ArchiveSnapshots.copies(in: session.snapshotsURL).isEmpty)
        #expect(try await session.assumeTripTimeZoneForUnzonedPhotos(tripID: trip.trip.id) == 3)
        let copy = try #require(ArchiveSnapshots.copies(in: session.snapshotsURL).last?.url)
        let clocks = "SELECT 1 FROM entities WHERE kind='clockRevision'"
        #expect(try count(clocks, in: copy) == 0)
        #expect(try count(clocks, in: f.library.appendingPathComponent("Archive.sqlite")) == 3)
        // A second pass writes nothing and copies nothing.
        #expect(try await session.assumeTripTimeZoneForUnzonedPhotos(tripID: trip.trip.id) == 0)
        #expect(ArchiveSnapshots.copies(in: session.snapshotsURL).count == 1)
    }

    @Test func aCopyThatCannotBeMadeDoesNotStopTheWork() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        _ = try f.photo("A.jpg")
        let session = try LibrarySession.create(at: f.library, title: "Blocked copy")
        _ = try await session.reference(folder: f.source, minimumAge: 0)
        // A file where the folder should be: no copy can be written.
        try Data("x".utf8).write(to: session.snapshotsURL)
        #expect(await session.takeDailySnapshotIfDue() == nil)
        let photos = try await session.snapshot().photos
        let trip = try await session.saveTrip(title: "Trip", start: Date(timeIntervalSince1970: 1_781_308_800),
            end: Date(timeIntervalSince1970: 1_781_568_000), timeZoneID: "Asia/Seoul", photoIDs: photos.map(\.id), evidenceSourceIDs: [])
        _ = try await session.analyzeTrip(tripID: trip.trip.id, photoEvidence: .exifGPSAndCorrections)
    }

    @Test func oneUnreadableRecordOfEachKindIsLeftOutAndCounted() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        _ = try f.photo("A.jpg")
        _ = try f.photo("B.jpg", wallTime: "2026:06:14 23:45:30")
        let track = f.root.appendingPathComponent("track.gpx")
        try Data("<gpx><trk><trkseg><trkpt lat='-10.5' lon='20.2'><time>2026-06-14T14:15:00Z</time></trkpt><trkpt lat='-10.5001' lon='20.2001'><time>2026-06-14T14:16:00Z</time></trkpt></trkseg></trk></gpx>".utf8).write(to: track)
        let session = try LibrarySession.create(at: f.library, title: "Damaged rows")
        _ = try await session.reference(folder: f.source, minimumAge: 0)
        let evidence = try await session.importEvidence(at: track)
        let before = try await session.snapshot()
        let trip = try await session.saveTrip(title: "Trip", start: Date(timeIntervalSince1970: 1_781_308_800),
            end: Date(timeIntervalSince1970: 1_781_568_000), timeZoneID: "Etc/GMT-10", photoIDs: before.photos.map(\.id), evidenceSourceIDs: [evidence.id])
        _ = try await session.analyzeTrip(tripID: trip.trip.id, photoEvidence: .exifGPSAndCorrections)
        let healthy = try await session.snapshot()
        #expect(healthy.unreadableRecordCount == 0)

        let database = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        let garbage = Database.Value.data(Data("not a record".utf8))
        let folder = try #require(before.sources.first?.id)
        try database.execute("INSERT INTO photos(id,source_id,path,payload) VALUES(?,?,?,?)",
            [.text(UUID().uuidString), .text(folder.uuidString), .text("damaged.jpg"), garbage])
        try database.execute("INSERT INTO sources(id,path,payload) VALUES(?,?,?)", [.text(UUID().uuidString), .text("/damaged"), garbage])
        try database.execute("INSERT INTO track_points(id,source_id,time,payload) VALUES(?,?,?,?)",
            [.text(UUID().uuidString), .text(evidence.id.uuidString), .real(1_781_361_600), garbage])
        for kind in Database.kindsReadPerRow.sorted() {
            try database.execute("INSERT INTO entities(id,kind,payload) VALUES(?,?,?)", [.text(UUID().uuidString), .text(kind), garbage])
        }

        let reopened = try LibrarySession.open(at: f.library)
        let snapshot = try await reopened.snapshot()
        #expect(snapshot.unreadableRecordCount == 3 + Database.kindsReadPerRow.count)
        #expect(snapshot.photos.map(\.id) == healthy.photos.map(\.id))
        #expect(snapshot.sources.map(\.id) == healthy.sources.map(\.id))
        #expect(snapshot.temporal.points.map(\.id) == healthy.temporal.points.map(\.id))
        #expect(snapshot.temporal.sources.map(\.id) == healthy.temporal.sources.map(\.id))
        #expect(snapshot.trips.revisions.map(\.id) == healthy.trips.revisions.map(\.id))
        #expect(snapshot.trips.analyses.map(\.id) == healthy.trips.analyses.map(\.id))
        // The trip still opens with its photos.
        #expect(try await reopened.tripWorkspace(tripID: trip.trip.id).photos.count == 2)
        // With a clock record unreadable the automatic clock passes write nothing, and nothing leaves the library.
        let clocks = try database.rows("SELECT id FROM entities WHERE kind='clockRevision'").count
        #expect(try await reopened.assumeTripTimeZoneForUnzonedPhotos(tripID: trip.trip.id) == 0)
        #expect(try database.rows("SELECT id FROM entities WHERE kind='clockRevision'").count == clocks)
        await #expect(throws: (any Error).self) { try await reopened.exportSidecar(photoID: healthy.photos[0].id, to: f.root) }
        // A kind outside the list is still read whole or not at all.
        try database.execute("INSERT INTO entities(id,kind,payload) VALUES(?,?,?)", [.text(UUID().uuidString), .text("tripTravelFacts"), garbage])
        await #expect(throws: (any Error).self) { try await reopened.tripUnusedModes(tripID: trip.trip.id) }
    }

    @Test func aDamagedDatabaseSaysWhereTheAutomaticCopiesAre() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let archive = f.library.appendingPathComponent("Archive.sqlite")
        func damage() throws {
            let handle = try FileHandle(forWritingTo: archive)
            try handle.write(contentsOf: Data(repeating: 0x5A, count: 100))
            try handle.close()
        }
        func message() -> String? {
            do { _ = try LibrarySession.open(at: f.library); return nil }
            catch LibraryError.invalidLibrary(let text) { return text }
            catch { return nil }
        }
        var copy: URL?
        do {
            let session = try LibrarySession.create(at: f.library, title: "Damaged")
            await session.setKeepsAutomaticCopies(true)
            copy = await session.takeDailySnapshotIfDue()
        }
        let name = try #require(copy?.lastPathComponent)
        try damage()
        let withCopy = try #require(message())
        #expect(withCopy.contains("Snapshots") && withCopy.contains(name))
        try FileManager.default.removeItem(at: f.library.appendingPathComponent(ArchiveSnapshots.folderName))
        let withoutCopy = try #require(message())
        #expect(!withoutCopy.contains("Snapshots") && withoutCopy.contains("백업"))
    }

    /// The integrity check run beside the first read (`openWithSnapshot`) answers as the one run before it.
    @Test func theCheckBesideTheFirstReadAnswersAsTheCheckBeforeIt() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        _ = try f.photo("A.jpg")
        _ = try f.photo("B.jpg", wallTime: "2026:06:14 23:45:30")
        let archive = f.library.appendingPathComponent("Archive.sqlite")
        do {
            let session = try LibrarySession.create(at: f.library, title: "Checked")
            await session.setKeepsAutomaticCopies(true)
            _ = try await session.reference(folder: f.source, minimumAge: 0)
            _ = await session.takeDailySnapshotIfDue()
        }
        // Versions 2 and 3 are checked behind; asked for nothing, the check runs before as ever. A check
        // still running when its connection goes is interrupted.
        #expect(try Database(url: archive, create: false, checkingBehind: true).checksBehind)
        #expect(try Database(url: archive, create: false, readOnly: true, checkingBehind: true).checksBehind)
        #expect(try !Database(url: archive, create: false).checksBehind)
        try Database(url: archive, create: false).execute("PRAGMA user_version=\(Database.currentFormat)")
        #expect(try Database(url: archive, create: false, checkingBehind: true).checksBehind)

        // What opening a trip measures for its next opening waits for a held check without holding the session, and is saved after it.
        let held = try await LibrarySession.openWithSnapshotUnconfirmed(at: f.library, holdCheck: true)
        let street = RecallStreetDistances(tripID: UUID(), analysisID: UUID(), areasKey: "areas", movements: ["move": [12, nil]])
        let started = Date()
        await held.session.keepStreetDistances(street)
        #expect(Date().timeIntervalSince(started) < Database.holdCheckSeconds / 2)
        func kept() throws -> [RecallStreetDistances] {
            try Database(url: archive, create: false, readOnly: true)
                .entities(LibrarySession.streetDistancesKind, tripID: street.tripID, as: RecallStreetDistances.self)
        }
        #expect(try kept().isEmpty)
        await held.session.releaseCheck()
        let check = try #require(held.check)
        #expect(await Task.detached { check() }.value)
        await held.session.keepHeldStreetDistances()
        #expect(try kept() == [street])

        let serial = try await LibrarySession.open(at: f.library).snapshot()
        let behind = try await LibrarySession.openWithSnapshot(at: f.library)
        #expect(behind.snapshot.photos == serial.photos && behind.snapshot.photos.count == 2)
        #expect(behind.snapshot.sources.map(\.id) == serial.sources.map(\.id))
        #expect(behind.snapshot.unavailablePhotoIDs == serial.unavailablePhotoIDs && behind.snapshot.changedPhotoIDs == serial.changedPhotoIDs)
        #expect(behind.snapshot.temporal.points.map(\.id) == serial.temporal.points.map(\.id))
        #expect(behind.snapshot.trips.revisions.map(\.id) == serial.trips.revisions.map(\.id))
        #expect(behind.snapshot.unreadableRecordCount == serial.unreadableRecordCount)
        // Writes go ahead once the check found the library intact.
        _ = try await behind.session.saveTrip(title: "Trip", start: Date(timeIntervalSince1970: 1_781_308_800),
            end: Date(timeIntervalSince1970: 1_781_568_000), timeZoneID: "Etc/GMT-10", photoIDs: serial.photos.map(\.id), evidenceSourceIDs: [])

        func message(_ open: () async throws -> Void) async -> String? {
            do { try await open(); return nil }
            catch LibraryError.invalidLibrary(let text) { return text }
            catch { return "\(error)" }
        }
        let reader = try Database(url: archive, create: false, readOnly: true)
        let pageSize = try #require(Int(try reader.scalar("PRAGMA page_size") ?? ""))
        let rawRoot = try #require(Int(try reader.scalar("SELECT rootpage FROM sqlite_schema WHERE name='evidence_raw'") ?? ""))
        func damage(pages: [Int]) throws {
            let handle = try FileHandle(forWritingTo: archive)
            for page in pages {
                try handle.seek(toOffset: UInt64((page - 1) * pageSize))
                try handle.write(contentsOf: Data(repeating: 0x5A, count: 64))
            }
            try handle.close()
        }

        // Damage only where the first snapshot does not read: its reads all succeed, the check does not pass.
        try damage(pages: [rawRoot])
        let before = try #require(await message { _ = try LibrarySession.open(at: f.library) })
        #expect(before.contains("손상") && before.contains("Snapshots"))
        let unchecked = try Database(url: archive, create: false, checkingBehind: true)
        #expect(unchecked.checksBehind)
        #expect(try unchecked.photos().count == 2)
        #expect(await message { try unchecked.confirmIntact() } == before)
        // A read-only reader (the road comparison reader) checks behind as well and refuses alike once confirmed.
        let readerBehind = try Database(url: archive, create: false, readOnly: true, checkingBehind: true)
        #expect(try readerBehind.photos().count == 2)
        #expect(await message { try readerBehind.confirmIntact() } == before)
        #expect(await message { _ = try await LibrarySession.openWithSnapshot(at: f.library) } == before)

        // Damage past the first page throughout: the version and kind of the file still read, the reads fail.
        let size = try #require(try FileManager.default.attributesOfItem(atPath: archive.path)[.size] as? Int)
        try damage(pages: Array(2...(size / pageSize)))
        let damaged = try Data(contentsOf: archive)
        #expect(await message { _ = try LibrarySession.open(at: f.library) } == before)
        #expect(await message { _ = try await LibrarySession.openWithSnapshot(at: f.library) } == before)
        // A write waits for the check, and is refused as opening refuses the library.
        #expect(await message {
            let database = try Database(url: archive, create: false, checkingBehind: true)
            try database.execute("CREATE TABLE written (a)")
        } == before)
        #expect(try Data(contentsOf: archive) == damaged)
    }
}
