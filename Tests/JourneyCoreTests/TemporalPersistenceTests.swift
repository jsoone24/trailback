import Testing
import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
import CSQLite
@testable import JourneyCore

struct TemporalPersistenceTests {
    @Test func evidenceAndReversibleClockRevisionsPersistWithoutChangingOriginals() async throws {
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        let photoURL = try fixture.photo("Camera.jpg")
        let original = try Data(contentsOf: photoURL)
        let library = try LibrarySession.create(at: fixture.library, title: "Temporal fixture")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let photo = try #require(try await library.snapshot().photos.first)
        let gpxURL = fixture.root.appendingPathComponent("Track.gpx")
        let bytes = Data(TemporalTests.gpx.utf8)
        try bytes.write(to: gpxURL)
        let imported = try await library.importEvidence(at: gpxURL)
        let repeated = try await library.importEvidence(at: gpxURL)
        #expect(repeated.id == imported.id)
        #expect(try await library.rawEvidence(sourceID: imported.id) == bytes)
        let revision = try await library.correctClock(photoIDs: [photo.id], parameters: ClockParameters(offsetSeconds: 120), reason: "Paired phone reference")
        #expect(revision.count == 1)
        let corrected = try await library.snapshot()
        let resolution = try CameraClock.resolve(photo.metadata, parameters: corrected.temporal.clockParameters(for: photo.id))
        #expect(resolution.corrected!.timeIntervalSince(resolution.original!) == 120)
        _ = try await library.correctClock(photoIDs: [photo.id], parameters: nil, reason: "Restore embedded time")
        let reopened = try LibrarySession.open(at: fixture.library)
        let snapshot = try await reopened.snapshot()
        #expect(snapshot.temporal.sources.count == 1)
        #expect(snapshot.temporal.points.count == 3)
        #expect(snapshot.temporal.clockRevisions.count == 2)
        #expect(snapshot.temporal.clockParameters(for: photo.id) == nil)
        #expect(snapshot.photos.first?.metadata == photo.metadata)
        #expect(try Data(contentsOf: photoURL) == original)
        #expect(try Data(contentsOf: gpxURL) == bytes)
    }

    @Test func acceptedLocationsAreReversibleAndSidecarsNeverOverwriteOriginals() async throws {
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        let image = try fixture.photo("Camera.jpg")
        let original = try FileDigest.sha256(of: image)
        let library = try LibrarySession.create(at: fixture.library, title: "Locations")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let photo = try #require(try await library.snapshot().photos.first)
        let utc = try #require(try CameraClock.resolve(photo.metadata).original)
        let formatter = ISO8601DateFormatter()
        let gpx = "<gpx><trk><trkseg><trkpt lat='0' lon='0'><time>\(formatter.string(from: utc.addingTimeInterval(-60)))</time></trkpt><trkpt lat='0' lon='0.002'><time>\(formatter.string(from: utc.addingTimeInterval(60)))</time></trkpt></trkseg></trk></gpx>"
        let track = fixture.root.appendingPathComponent("Known.gpx")
        try Data(gpx.utf8).write(to: track)
        let source = try await library.importEvidence(at: track)
        let proposal = try await library.proposeGeotag(photoID: photo.id, sourceID: source.id)
        #expect(abs(proposal.estimate.coordinate.longitude - 0.001) < 0.000001)
        try await library.acceptGeotag(proposal)
        let folder = fixture.root.appendingPathComponent("Sidecars")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let output = try await library.exportSidecar(photoID: photo.id, to: folder)
        let data = try Data(contentsOf: output)
        #expect(XMLParser(data: data).parse())
        let xml = String(decoding: data, as: UTF8.self)
        // The accepted estimate is exported as an estimate, never as an EXIF GPS observation.
        #expect(!xml.contains("exif:GPSLongitude=\"0,0.06000000E\""))
        #expect(xml.contains("journey:estimatedLongitude=\"0.00") && xml.contains("journey:estimatedLocationIsGPSObservation=\"false\""))
        #expect(xml.contains("journey:method="))
        do { _ = try await library.exportSidecar(photoID: photo.id, to: folder); Issue.record("Existing sidecar must not be replaced") }
        catch { #expect(try Data(contentsOf: output) == data) }
        _ = try await library.correctClock(photoIDs: [photo.id], parameters: ClockParameters(offsetSeconds: 5), reason: "Later clock evidence")
        #expect(try await library.snapshot().temporal.locationIsStale(for: photo.id))
        do { try await library.acceptGeotag(proposal); Issue.record("Stale proposal must not be accepted") } catch { }
        do { _ = try await library.exportSidecar(photoID: photo.id, to: fixture.source); Issue.record("Stale location cannot be exported") } catch { }
        try await library.restoreEmbeddedLocation(photoID: photo.id)
        #expect(try await library.snapshot().temporal.locationRevision(for: photo.id)?.estimate == nil)
        #expect(try FileDigest.sha256(of: image) == original)
    }

    @Test func schemaOneMigrationTakesBackupAndPreservesArchive() async throws {
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Legacy")
        _ = try fixture.photo("Original.jpg")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let photoIDs = try await library.snapshot().photos.map(\.id)
        let dbURL = fixture.library.appendingPathComponent("Archive.sqlite")
        var database: OpaquePointer?
        #expect(sqlite3_open(dbURL.path, &database) == SQLITE_OK)
        #expect(sqlite3_exec(database, "DROP TABLE track_points; DROP TABLE evidence_raw; DROP TABLE entities; PRAGMA user_version=1", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(database)
        let migrated = try LibrarySession.open(at: fixture.library)
        #expect(try await migrated.snapshot().photos.map(\.id) == photoIDs)
        let backups = try FileManager.default.contentsOfDirectory(at: fixture.library.appendingPathComponent("MigrationBackups"), includingPropertiesForKeys: nil)
        #expect(backups.count == 1)
        var backupDB: OpaquePointer?
        #expect(sqlite3_open_v2(try #require(backups.first).path, &backupDB, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        var statement: OpaquePointer?
        #expect(sqlite3_prepare_v2(backupDB, "PRAGMA user_version", -1, &statement, nil) == SQLITE_OK)
        #expect(sqlite3_step(statement) == SQLITE_ROW)
        #expect(sqlite3_column_int(statement, 0) == 1)
        sqlite3_finalize(statement)
        sqlite3_close(backupDB)
        // The migration went ahead only because the copy reopened whole, with the same photos and folders.
        let backup = try #require(backups.first)
        #expect(Database.backupIsIntact(at: backup, photos: "1", sources: "1"))
        #expect(!Database.backupIsIntact(at: backup, photos: "2", sources: "1"))
        let cut = fixture.library.appendingPathComponent("cut.sqlite")
        try Data(contentsOf: backup).prefix(2_000).write(to: cut)
        #expect(!Database.backupIsIntact(at: cut, photos: "1", sources: "1"))
    }

    @Test func failedMigrationRollsBackSchemaAndKeepsReadableBackup() async throws {
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        _ = try LibrarySession.create(at: fixture.library, title: "Interrupted upgrade")
        let url = fixture.library.appendingPathComponent("Archive.sqlite")
        var handle: OpaquePointer?
        #expect(sqlite3_open(url.path, &handle) == SQLITE_OK)
        // An unexpected pre-existing table forces failure after entities is created.
        #expect(sqlite3_exec(handle, "DROP TABLE track_points; DROP TABLE entities; PRAGMA user_version=1", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(handle)
        #expect(throws: (any Error).self) { try LibrarySession.open(at: fixture.library) }
        #expect(sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        defer { sqlite3_close(handle) }
        func scalar(_ sql: String) throws -> String {
            var statement: OpaquePointer?
            #expect(sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK)
            defer { sqlite3_finalize(statement) }
            #expect(sqlite3_step(statement) == SQLITE_ROW)
            return String(cString: try #require(sqlite3_column_text(statement, 0)))
        }
        #expect(try scalar("PRAGMA user_version") == "1")
        #expect(try scalar("SELECT count(*) FROM sqlite_master WHERE name='entities'") == "0")
        #expect(try scalar("PRAGMA quick_check") == "ok")
        let backups = try FileManager.default.contentsOfDirectory(at: fixture.library.appendingPathComponent("MigrationBackups"), includingPropertiesForKeys: nil)
        #expect(backups.count == 1)
        var backup: OpaquePointer?
        #expect(sqlite3_open_v2(try #require(backups.first).path, &backup, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        defer { sqlite3_close(backup) }
        var statement: OpaquePointer?
        #expect(sqlite3_prepare_v2(backup, "PRAGMA quick_check", -1, &statement, nil) == SQLITE_OK)
        defer { sqlite3_finalize(statement) }
        #expect(sqlite3_step(statement) == SQLITE_ROW)
        #expect(String(cString: try #require(sqlite3_column_text(statement, 0))) == "ok")
    }

    /// Several retained tracks checked against their originals side by side give what checking them one
    /// at a time gives: every source when all agree, and with one original damaged and another track
    /// short of a point, the same error for the first in order that fails and the same sources before it,
    /// however many originals are read and parsed at a time.
    @Test func trackSourcesCheckedSideBySideMatchOneAtATime() async throws {
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Track support")
        var ids: [UUID] = []
        for index in 0..<6 {
            let url = fixture.root.appendingPathComponent("Track-\(index).gpx")
            let points = (0..<4).map { step in
                "<trkpt lat='\(10 + Double(index))' lon='\(20 + Double(step) / 100)'><time>2026-06-1\(index)T0\(step):00:00Z</time></trkpt>"
            }.joined()
            try Data("<gpx><trk><trkseg>\(points)</trkseg></trk></gpx>".utf8).write(to: url)
            ids.append(try await library.importEvidence(at: url).id)
        }
        let points = try await library.snapshot().temporal.points
        // A set's order differs from one copy to the next, so each check is given its order.
        func check(_ order: [UUID], width: Int, from start: Set<UUID> = []) async -> (verified: Set<UUID>, error: String?) {
            var verified = start
            do { try await library.verifyRoutingTrackSources(order, verified: &verified, width: width) }
            catch { return (verified, "\(error)") }
            return (verified, nil)
        }
        let orders = [ids, ids.reversed(), [ids[3], ids[0], ids[5], ids[2], ids[1], ids[4]]]
        for order in orders {
            let whole = await check(order, width: 8)
            #expect(whole.error == nil && whole.verified == Set(ids))
            #expect(await check(order, width: 1) == whole)
            // Read and parsed a few at a time, the windows are taken in the same order.
            for width in [2, 4] { #expect(await check(order, width: width) == whole) }
        }
        var whole = Set<UUID>()
        try await library.verifyRoutingTrackSupport(points, verified: &whole)
        #expect(whole == Set(ids))

        let db = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(Data("damaged".utf8)), .text(ids[2].uuidString)])
        let shortID = try #require(points.first { $0.sourceID == ids[4] }?.id)
        try db.execute("DELETE FROM track_points WHERE id=?", [.text(shortID.uuidString)])
        var errors = Set<String>()
        for order in orders {
            let damaged = await check(order, width: 8)
            #expect(damaged.error != nil)
            #expect(await check(order, width: 1) == damaged)
            for width in [2, 4] { #expect(await check(order, width: width) == damaged) }
            let partly = await check(order, width: 8, from: [ids[0], ids[2]])
            #expect(await check(order, width: 1, from: [ids[0], ids[2]]) == partly)
            errors.insert(damaged.error ?? "")
        }
        // The damaged original comes first in one order, the track short of a point in another.
        #expect(errors.count == 2)
    }

    /// Photo location proofs that each bring a new track source have those sources checked together, side
    /// by side, and give what checking them proof by proof gives: success when all agree, the damaged
    /// source's error when it comes before a proof whose source changed, and that proof's error otherwise.
    @Test func geotagProofSourcesCheckedTogetherMatchProofByProof() async throws {
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Geotag proofs")
        var ids: [UUID] = []
        for index in 0..<6 {
            let url = fixture.root.appendingPathComponent("Proof-\(index).gpx")
            let points = (0..<4).map { step in
                "<trkpt lat='\(30 + Double(index))' lon='\(40 + Double(step) / 100)'><time>2026-07-1\(index)T0\(step):00:00Z</time></trkpt>"
            }.joined()
            try Data("<gpx><trk><trkseg>\(points)</trkseg></trk></gpx>".utf8).write(to: url)
            ids.append(try await library.importEvidence(at: url).id)
        }
        let temporal = try await library.snapshot().temporal
        let sources = Dictionary(uniqueKeysWithValues: temporal.sources.map { ($0.id, $0) })
        // Proof i cites its own source and the one before it, so each proof brings one new source.
        func proofs(changedDigestAt changed: Int? = nil) throws -> [PhotoGeotagRouteEvidence.Proof] {
            try ids.indices.map { index in
                let source = try #require(sources[ids[index]])
                let cited = Set([ids[index], ids[max(0, index - 1)]])
                return PhotoGeotagRouteEvidence.Proof(sourceID: source.id, sourceDigest: index == changed ? "changed" : source.contentDigest,
                    sourceKind: source.kind, points: temporal.points.filter { cited.contains($0.sourceID) })
            }
        }
        func check(_ proofs: [PhotoGeotagRouteEvidence.Proof], width: Int) async -> String? {
            do { try await library.verifyPhotoGeotagRouteProofs(proofs, temporal: temporal, width: width) }
            catch { return "\(error)" }
            return nil
        }
        let whole = try proofs()
        #expect(await check(whole, width: 1) == nil)
        for width in [4, 8] { #expect(await check(whole, width: width) == nil) }
        let changed = try proofs(changedDigestAt: 4)
        let changedError = await check(changed, width: 1)
        #expect(changedError?.contains("원시 출처") == true)
        #expect(await check(changed, width: 4) == changedError)

        let db = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        // A damaged original cited before the changed proof is met first; cited only after it, never.
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(Data("damaged".utf8)), .text(ids[2].uuidString)])
        let damagedError = await check(changed, width: 1)
        #expect(damagedError != nil && damagedError != changedError)
        for width in [4, 8] { #expect(await check(changed, width: width) == damagedError) }
        let later = try proofs(changedDigestAt: 1)
        #expect(await check(later, width: 1) == changedError)
        #expect(await check(later, width: 4) == changedError)
        #expect(await check(whole, width: 4) == damagedError)
    }
}
