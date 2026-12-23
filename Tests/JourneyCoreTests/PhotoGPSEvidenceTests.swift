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
import Testing
@testable import JourneyCore

struct PhotoGPSEvidenceTests {
    func photo(_ fixture: ArchiveFixture, _ name: String, time: String = "2026:06:14 00:00:00",
               offset: String? = "+00:00", coordinate: (Double, Double)? = (0, 0.00002),
               camera: String = "Synthetic camera", horizontalError: Double? = nil) throws -> URL {
        let url = fixture.source.appendingPathComponent(name)
        let context = try #require(CGContext(data: nil, width: 32, height: 24, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.4, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        var exif: [String: Any] = [kCGImagePropertyExifDateTimeOriginal as String: time]
        if let offset { exif["OffsetTimeOriginal"] = offset }
        var metadata: [CFString: Any] = [kCGImagePropertyExifDictionary: exif,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: camera]]
        if let (latitude, longitude) = coordinate {
            var gps: [CFString: Any] = [kCGImagePropertyGPSLatitude: abs(latitude), kCGImagePropertyGPSLatitudeRef: latitude < 0 ? "S" : "N",
                kCGImagePropertyGPSLongitude: abs(longitude), kCGImagePropertyGPSLongitudeRef: longitude < 0 ? "W" : "E"]
            if let horizontalError { gps[kCGImagePropertyGPSHPositioningError] = horizontalError }
            metadata[kCGImagePropertyGPSDictionary] = gps
        }
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), metadata as CFDictionary)
        #expect(CGImageDestinationFinalize(destination)); return url
    }
    /// A trip's photo bundle made with its photos, readings and list worked on side by side is the one
    /// made one at a time, to the byte, and reads back to the same points and corrections.
    @Test func theBundleMadeSideBySideIsTheBundleMadeOneAtATime() throws {
        let start = Date(timeIntervalSince1970: 1_781_395_200) // 2026-06-14 00:00 UTC
        func wall(_ seconds: Int) -> String {
            String(format: "2026:06:14 %02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
        }
        var photos: [PhotoRecord] = []
        func add(_ seconds: Int, _ latitude: Double?, _ longitude: Double, _ camera: String, error: Double? = nil) {
            var metadata = PhotoMetadata(capturedAt: wall(seconds), timezoneOffset: "+00:00", camera: camera, lens: nil, width: 1, height: 1,
                orientation: 1, latitude: latitude, longitude: latitude == nil ? nil : longitude)
            metadata.horizontalPositioningErrorMeters = error
            photos.append(PhotoRecord(id: UUID(), sourceID: UUID(), relativePath: "Generated-\(photos.count).jpg",
                fingerprint: FileFingerprint(bytes: 1, modified: .distantPast), metadata: metadata, previewIssue: nil, contentDigest: nil))
        }
        // A phone walking north with single jumps and rough guesses, a linked camera repeating its first
        // place for an hour, and photos without a position.
        for step in 0..<360 {
            let latitude = 10.00 + Double(step) * 0.0009
            if step % 23 == 11 { add(step * 120, latitude + 0.05, 20.00, "Phone") }
            else if step % 17 == 5 { add(step * 120, latitude + 0.004, 20.00, "Phone", error: 3_000) }
            else if step % 29 == 3 { add(step * 120, nil, 0, "Phone") }
            else { add(step * 120, latitude, 20.00, "Phone", error: 10) }
        }
        for step in 0..<20 { add(600 + step * 180, 10.00, 20.00, "Camera") }
        let trip = TravelTrip(id: UUID(), title: "Generated", start: start, end: start.addingTimeInterval(86_400), timeZoneID: "UTC",
            photoIDs: photos.map(\.id), evidenceSourceIDs: [])
        let temporal = TemporalSnapshot(sources: [], points: [], clockRevisions: [], locationRevisions: [], intervals: [])
        for decisions in [PhotoPlacementDecisions(), PhotoPlacementDecisions(trusted: [photos[11].id], confirmed: [photos[35].id], held: [photos[40].id])] {
            let serial = try #require(try PhotoGPSEvidence.make(trip: trip, photos: photos, temporal: temporal, decisions: decisions, width: 1))
            let parallel = try #require(try PhotoGPSEvidence.make(trip: trip, photos: photos, temporal: temporal, decisions: decisions, width: 4))
            #expect(serial.rawData.count >= 1 << 16)
            #expect(parallel.rawData == serial.rawData && parallel.points == serial.points && parallel.source.id == serial.source.id)
            let corrections = try PhotoGPSEvidence.automaticCorrections(in: serial.rawData)
            #expect(!corrections.isEmpty)
            #expect(try corrections == PhotoGPSEvidence.automaticCorrections(in: parallel.rawData))
            #expect(try PhotoGPSEvidence.parse(serial.rawData, width: 4).points == PhotoGPSEvidence.parse(serial.rawData, width: 1).points)
            #expect(try PhotoGPSEvidence.expectedIdentity(trip: trip, photos: photos, temporal: temporal, decisions: decisions)?.digest
                == FileDigest.sha256(serial.rawData))
        }
        // A photo whose clock cannot be read stops both at that photo, with the same error.
        var broken = photos
        broken[200] = PhotoRecord(id: photos[200].id, sourceID: photos[200].sourceID, relativePath: photos[200].relativePath,
            fingerprint: photos[200].fingerprint, metadata: PhotoMetadata(capturedAt: "2026:06:14 25:61:00", timezoneOffset: "+00:00",
                camera: "Phone", lens: nil, width: 1, height: 1, orientation: 1, latitude: 1, longitude: 1), previewIssue: nil, contentDigest: nil)
        func failure(_ width: Int) -> String {
            do { _ = try PhotoGPSEvidence.make(trip: trip, photos: broken, temporal: temporal, width: width); return "none" }
            catch { return String(describing: error) }
        }
        #expect(failure(4) == failure(1))

        // Bytes one decoder reading them whole refuses are refused by it when read in parts too, with its
        // error: a version JSON does not write as a number, a list that ends in a comma or in spaces, data
        // after the bundle. Bytes it reads are read in parts to the same bundle, and refused the same way.
        let bytes = try #require(try PhotoGPSEvidence.make(trip: trip, photos: photos, temporal: temporal, width: 1)).rawData
        let tail = Data(",\"version\":1}".utf8)
        #expect(bytes.suffix(tail.count) == tail)
        let body = bytes.dropLast(tail.count).dropLast() // without the list's closing bracket
        var variants: [Data] = ["+1", "01", "-01", "+0", "00", "1.0", "1e0", " 1", "1 ", "-0", "2", ""].map {
            body + Data("],\"version\":\($0)}".utf8)
        }
        variants += [body + Data(",],\"version\":1}".utf8), body + Data(", ],\"version\":1}".utf8),
                     body + Data(",  ,{}],\"version\":1}".utf8), bytes + Data(" ".utf8), bytes + Data("}".utf8),
                     body + Data(" ],\"version\":1}".utf8)]
        func outcome(_ data: Data, _ width: Int) -> String {
            do { return "parsed \(try PhotoGPSEvidence.parse(data, width: width).points.count)" }
            catch DecodingError.dataCorrupted(let context) {
                // The underlying error's user info is a dictionary, printed in no fixed order.
                let underlying = context.underlyingError.map { $0 as NSError }
                return "corrupted \(context.codingPath.map(\.stringValue)) \(context.debugDescription) \(underlying?.domain ?? "")"
                    + " \(underlying?.code ?? 0) \(underlying?.userInfo.mapValues { "\($0)" }.sorted { $0.key < $1.key } ?? [])"
            } catch { return String(describing: error) }
        }
        for variant in variants {
            #expect(variant.count >= 1 << 16)
            #expect(outcome(variant, 4) == outcome(variant, 1))
        }
        for version in ["+1", "01", "-01", "+0", "00"] {
            let variant = body + Data("],\"version\":\(version)}".utf8)
            #expect(throws: DecodingError.self) { try PhotoGPSEvidence.parse(variant, width: 4) }
        }
        // The parts are read only where the whole is read the same (the self-check of a debug build reads
        // the whole as well, so the errors above agree there in any case).
        struct Value: Decodable { init(from decoder: Decoder) throws {} }
        struct Whole: Decodable { let version: Int; let entries: [Value] }
        for variant in variants + [bytes] {
            let parts = EvidenceBundleParts.decode(variant, as: Value.self, width: 4)
            let whole = try? JSONDecoder().decode(Whole.self, from: variant)
            if let parts { #expect(parts.version == whole?.version && parts.entries.count == whole?.entries.count) }
        }
        #expect(EvidenceBundleParts.decode(bytes, as: Value.self, width: 4) != nil)
        #expect(EvidenceBundleParts.decode(bytes, as: Value.self, width: 1) == nil)
        for refused in variants.prefix(5) + variants.suffix(6).prefix(5) {
            #expect(EvidenceBundleParts.decode(refused, as: Value.self, width: 4) == nil)
        }
        // An entry nested past any depth a real one reaches is left to the whole decoder, whose depth
        // limit counts the two levels around the list that a part is read without.
        for depth in [10, 98, 99, 100, 101, 200, 509, 510, 511, 512, 513, 1_000] {
            var nested = Data("{\"entries\":[{\"x\":".utf8)
            nested.append(contentsOf: Array(repeating: UInt8(ascii: "["), count: depth) + Array(repeating: UInt8(ascii: "]"), count: depth))
            nested.append(UInt8(ascii: ",")); nested.append(bytes.dropFirst(13))
            let parts = EvidenceBundleParts.decode(nested, as: Value.self, width: 4)
            let whole = try? JSONDecoder().decode(Whole.self, from: nested)
            #expect(parts == nil || whole?.entries.count == parts?.entries.count)
            #expect((parts == nil) == (depth + 1 > EvidenceBundleParts.deepestEntry))
            #expect(outcome(nested, 4) == outcome(nested, 1))
        }
        #expect(EvidenceBundleParts.isJSONInteger("0") && EvidenceBundleParts.isJSONInteger("-0") && EvidenceBundleParts.isJSONInteger("120"))
        #expect(!["+1", "01", "-01", "", "-", " 1", "1 ", "1.0", "1e0", "０"].contains { EvidenceBundleParts.isJSONInteger($0[...]) })
    }
    func trip(_ fixture: ArchiveFixture) async throws -> (LibrarySession, TripRevision) {
        let library = try LibrarySession.create(at: fixture.library, title: "Synthetic photo GPS")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let ids = try await library.snapshot().photos.map(\.id)
        let trip = try await library.saveTrip(title: "Photo-only trip", start: TripTests.start,
            end: TripTests.start.addingTimeInterval(86400), timeZoneID: "UTC", photoIDs: ids, evidenceSourceIDs: [])
        return (library, trip)
    }
    @Test func embeddedHorizontalErrorSurvivesImportAndOfflineReopen() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let first = try photo(f, "Accuracy.jpg", horizontalError: 17.5)
        _ = try photo(f, "Unknown.jpg", time: "2026:06:14 00:01:00", coordinate: (0, 0.002))
        let hash = try FileDigest.sha256(of: first)
        let (s, trip) = try await self.trip(f)
        let analysis = try await s.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        try FileManager.default.moveItem(at: f.source, to: f.root.appendingPathComponent("offline"))
        let reopened = try LibrarySession.open(at: f.library)
        let ws = try await reopened.tripWorkspace(tripID: trip.trip.id)
        #expect(!ws.isAnalysisStale && ws.analysis?.id == analysis.id)
        let points = ws.observations.filter { $0.origin == .photoGPS }.sorted { $0.timestamp < $1.timestamp }
        try #require(points.count == 2)
        #expect(points[0].accuracyMeters == 17.5 && points[1].accuracyMeters == nil)
        #expect(try FileDigest.sha256(of: f.root.appendingPathComponent("offline/Accuracy.jpg")) == hash)
    }
    @Test func verifiedOriginalRestoresOnlyMissingAccuracyAndKeepsHistoricalEvidence() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let url = try photo(f, "Known.jpg", horizontalError: 17.5)
        _ = try photo(f, "Absent.jpg", time: "2026:06:14 00:01:00", coordinate: (0, 0.002))
        let digest = try FileDigest.sha256(of: url)
        let (s, trip) = try await self.trip(f)
        let db = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        let photos = try db.photos()
        let known = try #require(photos.first { $0.filename == "Known.jpg" })
        let absent = try #require(photos.first { $0.filename == "Absent.jpg" })
        var legacy = known.metadata; legacy.horizontalPositioningErrorMeters = nil
        func old(_ digest: String?) -> PhotoRecord {
            PhotoRecord(id: known.id, sourceID: known.sourceID, relativePath: known.relativePath,
                fingerprint: known.fingerprint, metadata: legacy, previewIssue: known.previewIssue, contentDigest: digest)
        }
        for bad in [String(repeating: "0", count: 64), nil] {
            try db.save(old(bad))
            await #expect(throws: (any Error).self) { try await s.recoverPhotoGPSAccuracy(photoID: known.id) }
            #expect(try db.photo(id: known.id) == old(bad))
        }
        try db.save(old(digest))
        let previous = try await s.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        let oldPoints = try await s.tripWorkspace(tripID: trip.trip.id).observations
        #expect(oldPoints.count == 2 && oldPoints.allSatisfy { $0.accuracyMeters == nil })
        #expect(try await s.recoverPhotoGPSAccuracy(photoID: absent.id) == nil)
        #expect(try db.photo(id: absent.id) == absent)
        #expect(try await s.recoverPhotoGPSAccuracy(photoID: known.id) == 17.5)
        #expect(try db.photo(id: known.id) == known)
        #expect(try await s.tripWorkspace(tripID: trip.trip.id).isAnalysisStale)
        let next = try await s.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        let reopened = try LibrarySession.open(at: f.library)
        #expect(next.id != previous.id)
        #expect(try await reopened.tripWorkspace(tripID: trip.trip.id).observations.compactMap(\.accuracyMeters) == [17.5])
        #expect(try await reopened.tripWorkspace(tripID: trip.trip.id, analysisID: previous.id).observations == oldPoints)
        #expect(try FileDigest.sha256(of: url) == digest)
    }
    @Test func photoOnlyAnalysisUsesImmutableMetadataAndPreservesUnknownGaps() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let a = try photo(fixture, "A.jpg"), b = try photo(fixture, "B.jpg", time: "2026:06:14 00:05:00", coordinate: (0, 0.002))
        let c = try photo(fixture, "C.jpg", time: "2026:06:14 00:20:00", coordinate: (0.002, 0.002))
        _ = try photo(fixture, "NoGPS.jpg", coordinate: nil)
        _ = try photo(fixture, "NoZone.jpg", offset: nil)
        let originals = try [a,b,c].map { try Data(contentsOf: $0) }
        let (library, trip) = try await trip(fixture)
        #expect(try await library.tripWorkspace(tripID: trip.trip.id).observations.isEmpty)
        let analysis = try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        let workspace = try await library.tripWorkspace(tripID: trip.trip.id)
        #expect(workspace.observations.count == 3)
        #expect(workspace.observations.allSatisfy { $0.origin == .photoGPS && $0.accuracyMeters == nil })
        #expect(analysis.movements.contains { $0.kind == .gap && $0.modeAlternatives == [.unknown] })
        #expect(try await library.snapshot().temporal.points.isEmpty)
        #expect(try await library.recallMapSnapshot(tripID: trip.trip.id).map.layers.isEmpty)
        let source = try #require(workspace.observations.first?.sourceID)
        let raw = try #require(try await library.rawEvidence(sourceID: source))
        #expect((try JSONSerialization.jsonObject(with: raw) as? [String: Any])?["version"] as? Int == 1)
        let db = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        let counts = try db.rows("SELECT id FROM entities")
        #expect(try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true).id == analysis.id)
        #expect(try db.rows("SELECT id FROM entities") == counts)
        #expect(try [a,b,c].map { try Data(contentsOf: $0) } == originals)
        let reopened = try LibrarySession.open(at: fixture.library)
        #expect(try await reopened.tripWorkspace(tripID: trip.trip.id).observations == workspace.observations)
    }
    @Test func clockCorrectionsInvalidateCurrentPhotoSourceButPreserveHistoricalEvidence() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        _ = try photo(fixture, "A.jpg")
        _ = try photo(fixture, "B.jpg", time: "2026:06:14 00:05:00", coordinate: (0, 0.002))
        let (library, trip) = try await trip(fixture)
        let old = try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        let original = try await library.tripWorkspace(tripID: trip.trip.id)
        let photoID = try #require(original.photos.first?.photoID)
        _ = try await library.correctClock(photoIDs: [photoID], parameters: ClockParameters(offsetSeconds: 60), reason: "Synthetic correction")
        let stale = try await library.tripWorkspace(tripID: trip.trip.id)
        #expect(stale.isAnalysisStale && stale.observations.isEmpty)
        let refreshed = try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        #expect(refreshed.id != old.id)
        #expect(try await library.tripWorkspace(tripID: trip.trip.id).observations.count == 2)
        let historical = try await library.tripWorkspace(tripID: trip.trip.id, analysisID: old.id)
        #expect(historical.isHistorical && historical.observations == original.observations)
        #expect(try await library.rawEvidence(sourceID: try #require(original.observations.first?.sourceID)) != nil)
    }
    @Test func photoAnchorsUseReviewedBentNetworkGeometryWithRetainedSourceDigests() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let a = try photo(fixture, "A.jpg", coordinate: (0, 0.001))
        let b = try photo(fixture, "B.jpg", time: "2026:06:14 00:10:00", coordinate: (0.001, 0.002))
        let before = try [a,b].map { try FileDigest.sha256(of: $0) }
        let (library, trip) = try await trip(fixture)
        let analysis = try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        let movement = try #require(analysis.movements.first)
        let file = fixture.root.appendingPathComponent("Generated-network.osm")
        try Data(RoutingPersistenceTests.xml.utf8).write(to: file)
        let network = try await library.importNetwork(at: file, origin: .synthetic)
        let proposal = try await library.proposeRoadRoute(tripID: trip.trip.id, movementID: movement.id, datasetID: network.id, mode: .walking, maximumSnapDistance: 10)
        let option = try #require(proposal.options.first)
        #expect(option.path.geometry.count == 3 && option.path.feasibleUnderProfile == true)
        #expect(proposal.points.allSatisfy { $0.origin == .photoGPS })
        #expect(try await library.recallMapSnapshot(tripID: trip.trip.id).map.layers.isEmpty)
        let preview = try await library.recallMapSnapshot(tripID: trip.trip.id, includeRoadCandidates: true)
        #expect(preview.map.layers.count == 1 && preview.map.layers.first?.kind == .unreviewedHypothesis)
        #expect(preview.map.layers.first?.geometry == option.path.geometry)
        _ = try await library.reviewRoadRoute(proposalID: proposal.id, pathID: option.id, reason: "Generated bent road hypothesis; not actual travel")
        let map = try await library.recallMapSnapshot(tripID: trip.trip.id)
        #expect(map.map.layers.count == 1 && map.map.layers.first?.kind == .reviewedHypothesis)
        #expect(map.map.layers.first?.geometry == option.path.geometry)
        let workspace = try await library.tripWorkspace(tripID: trip.trip.id)
        let routes = try await library.journalRoutes(workspace: workspace, interval: DateInterval(start: trip.trip.start, end: trip.trip.end))
        let route = try #require(routes.first), photoSource = try #require(proposal.points.first?.sourceID)
        let raw = try #require(try await library.rawEvidence(sourceID: photoSource))
        #expect(route.sourceDigests[photoSource.uuidString] == FileDigest.sha256(raw))
        #expect(route.sourceDigests[network.id.uuidString] == network.contentDigest)
        let exported = try await library.exportReviewedRoadRoute(proposalID: proposal.id, to: fixture.root)
        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: exported)) as? [String: Any])
        let features = try #require(object["features"] as? [[String: Any]])
        #expect((features[0]["properties"] as? [String: Any])?["evidenceState"] as? String == "inferred")
        let properties = try #require(features[0]["properties"] as? [String: Any])
        #expect((properties["sourceSHA256"] as? [String: String])?[photoSource.uuidString] == FileDigest.sha256(raw))
        #expect(properties["analysisInputSHA256"] as? String == analysis.inputSignature)
        let track = try FlightGeometryBuilder.fromTrack(workspace.observations, maximumGap: 1000)
        #expect(track.segments.isEmpty)
        #expect(try [a,b].map { try FileDigest.sha256(of: $0) } == before)
        let reopened = try LibrarySession.open(at: fixture.library)
        #expect(try await reopened.recallMapSnapshot(tripID: trip.trip.id).map.layers.first?.geometry == option.path.geometry)
        _ = try await library.correctClock(photoIDs: [try #require(workspace.photos.first?.photoID)], parameters: ClockParameters(offsetSeconds: 30), reason: "Changed fixture clock")
        #expect(try await library.recallMapSnapshot(tripID: trip.trip.id).map.layers.isEmpty)
        await #expect(throws: (any Error).self) { try await library.exportReviewedRoadRoute(proposalID: proposal.id, to: fixture.root) }
    }
    @Test func missingGPSUnknownTimeAndManualPlacesDoNotBecomeObservedPhotoPositions() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        _ = try photo(fixture, "NoGPS.jpg", coordinate: nil)
        _ = try photo(fixture, "NoZone.jpg", offset: nil)
        let (library, trip) = try await trip(fixture)
        let photos = try await library.snapshot().photos
        let noGPS = try #require(photos.first { $0.filename == "NoGPS.jpg" })
        _ = try await library.setPhotoPlaceAnchor(photoID: noGPS.id, expectedRevisionID: nil, placeName: "Manually named place",
            coordinate: GeoCoordinate(latitude: 1, longitude: 1), radiusMeters: 100, reason: "Authored memory, not GPS")
        let empty = try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        #expect(empty.visits.isEmpty && empty.movements.isEmpty)
        #expect(try await library.tripWorkspace(tripID: trip.trip.id).observations.isEmpty)
        let noZone = try #require(photos.first { $0.filename == "NoZone.jpg" })
        _ = try await library.correctClock(photoIDs: [noZone.id], parameters: ClockParameters(timeZoneID: "UTC"), reason: "Explicit fixture timezone")
        _ = try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        let workspace = try await library.tripWorkspace(tripID: trip.trip.id)
        #expect(workspace.observations.count == 1 && workspace.photos.count == 2)
        let embedded = try GeoCoordinate(latitude: 0, longitude: 0.00002)
        #expect(try GeoMath.distance(#require(workspace.observations.first?.coordinate), embedded) < 1)
        #expect(try await library.snapshot().temporal.points.isEmpty)
    }
    @Test func failedAnalysisRollsBackSourcePointsAndTripRevisionAndTamperingRejects() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        _ = try photo(fixture, "A.jpg")
        _ = try photo(fixture, "B.jpg", time: "2026:06:14 00:05:00", coordinate: (0, 0.002))
        let (library, trip) = try await trip(fixture)
        let db = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        let before = try db.rows("SELECT payload FROM entities ORDER BY rowid")
        try db.execute("CREATE TRIGGER photo_analysis_fail BEFORE INSERT ON entities WHEN NEW.kind='tripAnalysis' BEGIN SELECT RAISE(ABORT, 'generated failure'); END")
        await #expect(throws: (any Error).self) { try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true) }
        #expect(try db.rows("SELECT payload FROM entities ORDER BY rowid") == before)
        #expect(try db.rows("SELECT id FROM track_points").isEmpty && db.rows("SELECT source_id FROM evidence_raw").isEmpty)
        try db.execute("DROP TRIGGER photo_analysis_fail")
        let analysis = try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        let workspace = try await library.tripWorkspace(tripID: trip.trip.id)
        let point = try #require(workspace.observations.first)
        let payload = try #require(db.rows("SELECT payload FROM track_points WHERE id=?", [.text(point.id.uuidString)]).first)
        var object = try #require(JSONSerialization.jsonObject(with: payload) as? [String: Any])
        object["origin"] = "recordedTrack"
        try db.execute("UPDATE track_points SET payload=? WHERE id=?", [.data(JSONSerialization.data(withJSONObject: object)), .text(point.id.uuidString)])
        await #expect(throws: (any Error).self) { try await library.tripWorkspace(tripID: trip.trip.id) }
        await #expect(throws: (any Error).self) { try await library.tripWorkspace(tripID: trip.trip.id, analysisID: analysis.id) }
        try db.execute("UPDATE track_points SET payload=? WHERE id=?", [.data(payload), .text(point.id.uuidString)])
        try db.execute("DELETE FROM track_points WHERE source_id=?", [.text(point.sourceID.uuidString)])
        await #expect(throws: (any Error).self) { try await library.tripWorkspace(tripID: trip.trip.id, analysisID: analysis.id) }
    }
    @Test func managedPhotoPointsDoNotFeedOrdinaryAIAndMissingSourceCannotRemainCurrent() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        _ = try photo(fixture, "A.jpg", coordinate: (0, 0.001))
        _ = try photo(fixture, "B.jpg", time: "2026:06:14 00:10:00", coordinate: (0.001, 0.002))
        let (library, trip) = try await trip(fixture)
        let analysis = try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        let workspace = try await library.tripWorkspace(tripID: trip.trip.id)
        let input = try await library.prepareAIPhotoInput(photoID: try #require(workspace.photos.first?.photoID), tripID: trip.trip.id)
        #expect(input.context.observations.isEmpty)
        #expect(!input.context.nearbyPhotos.isEmpty)
        let file = fixture.root.appendingPathComponent("Network.osm")
        try Data(RoutingPersistenceTests.xml.utf8).write(to: file)
        let network = try await library.importNetwork(at: file, origin: .synthetic)
        let proposal = try await library.proposeRoadRoute(tripID: trip.trip.id, movementID: try #require(analysis.movements.first?.id), datasetID: network.id, mode: .walking, maximumSnapDistance: 10)
        _ = try await library.reviewRoadRoute(proposalID: proposal.id, pathID: try #require(proposal.options.first?.id), reason: "Generated fixture")
        let source = try #require(workspace.observations.first?.sourceID)
        let db = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try db.execute("PRAGMA foreign_keys=OFF")
        defer { try? db.execute("PRAGMA foreign_keys=ON") }
        try db.execute("DELETE FROM entities WHERE id=?", [.text(source.uuidString)])
        #expect(try db.rows("SELECT id FROM track_points").count == 2)
        await #expect(throws: (any Error).self) { try await library.tripWorkspace(tripID: trip.trip.id) }
        await #expect(throws: (any Error).self) { try await library.tripWorkspace(tripID: trip.trip.id, analysisID: analysis.id) }
        await #expect(throws: (any Error).self) { try await library.exportReviewedRoadRoute(proposalID: proposal.id, to: fixture.root) }
    }
    /// Opening a trip again does not parse its photo locations again, but only while the retained bytes
    /// and the stored points are exactly the ones checked before: either one changed is refused again.
    @Test func checkedPhotoEvidenceIsReusedOnlyForTheSameBytesAndPoints() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        _ = try photo(fixture, "A.jpg")
        _ = try photo(fixture, "B.jpg", time: "2026:06:14 00:05:00", coordinate: (0, 0.002))
        let (library, trip) = try await trip(fixture)
        _ = try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        let first = try await library.tripWorkspace(tripID: trip.trip.id)
        let point = try #require(first.observations.first)
        #expect(await library.verifiedPhotoEvidence[point.sourceID] != nil)
        let again = try await library.tripWorkspace(tripID: trip.trip.id)
        #expect(again.observations == first.observations && again.photos == first.photos)

        let db = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        let payload = try #require(db.rows("SELECT payload FROM track_points WHERE id=?", [.text(point.id.uuidString)]).first)
        var object = try #require(JSONSerialization.jsonObject(with: payload) as? [String: Any])
        object["sourcePath"] = "edited outside the app"
        try db.execute("UPDATE track_points SET payload=? WHERE id=?", [.data(JSONSerialization.data(withJSONObject: object)), .text(point.id.uuidString)])
        await #expect(throws: (any Error).self) { try await library.tripWorkspace(tripID: trip.trip.id) }
        try db.execute("UPDATE track_points SET payload=? WHERE id=?", [.data(payload), .text(point.id.uuidString)])
        #expect(try await library.tripWorkspace(tripID: trip.trip.id).observations == first.observations)

        let raw = try #require(db.rows("SELECT bytes FROM evidence_raw WHERE source_id=?", [.text(point.sourceID.uuidString)]).first)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(raw + Data(" ".utf8)), .text(point.sourceID.uuidString)])
        await #expect(throws: (any Error).self) { try await library.tripWorkspace(tripID: trip.trip.id) }
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(raw), .text(point.sourceID.uuidString)])
        #expect(try await library.tripWorkspace(tripID: trip.trip.id).observations == first.observations)
    }
    /// A check is kept between launches: the next session opening the same trip does not parse its photo
    /// locations again, but a changed stored point or a missing or unreadable record is parsed and checked.
    @Test func checkedPhotoEvidenceIsKeptBetweenLaunches() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        _ = try photo(fixture, "A.jpg")
        _ = try photo(fixture, "B.jpg", time: "2026:06:14 00:05:00", coordinate: (0, 0.002))
        let (library, trip) = try await trip(fixture)
        _ = try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        let records = fixture.root.appendingPathComponent("VerifiedPhotoEvidence", isDirectory: true)
        func launch() async throws -> LibrarySession {
            let session = try LibrarySession.open(at: fixture.library)
            await session.useVerifiedEvidenceCache(at: records)
            return session
        }
        let first = try await launch()
        let opened = try await first.tripWorkspace(tripID: trip.trip.id)
        let point = try #require(opened.observations.first)
        #expect(await first.photoEvidenceParses == 1)

        let second = try await launch()
        #expect(try await second.tripWorkspace(tripID: trip.trip.id).observations == opened.observations)
        #expect(await second.photoEvidenceParses == 0)

        let record = records.appendingPathComponent("\(point.sourceID.uuidString).txt")
        try Data("unreadable".utf8).write(to: record)
        let third = try await launch()
        #expect(try await third.tripWorkspace(tripID: trip.trip.id).observations == opened.observations)
        #expect(await third.photoEvidenceParses == 1)

        let db = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        let payload = try #require(db.rows("SELECT payload FROM track_points WHERE id=?", [.text(point.id.uuidString)]).first)
        var object = try #require(JSONSerialization.jsonObject(with: payload) as? [String: Any])
        object["sourcePath"] = "edited outside the app"
        try db.execute("UPDATE track_points SET payload=? WHERE id=?", [.data(JSONSerialization.data(withJSONObject: object)), .text(point.id.uuidString)])
        let fourth = try await launch()
        await #expect(throws: (any Error).self) { try await fourth.tripWorkspace(tripID: trip.trip.id) }
        #expect(await fourth.photoEvidenceParses == 1)
    }
    /// One trip's road proposals are kept for the library state they were read in: a proposal saved by
    /// the app is added to them, and a row removed by another connection reads them again.
    @Test func keptTripRoadProposalsFollowEveryLibraryChange() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        _ = try photo(fixture, "A.jpg", coordinate: (0, 0.001))
        _ = try photo(fixture, "B.jpg", time: "2026:06:14 00:10:00", coordinate: (0.001, 0.002))
        let (library, trip) = try await trip(fixture)
        let analysis = try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        let movement = try #require(analysis.movements.first?.id)
        let file = fixture.root.appendingPathComponent("Network.osm")
        try Data(RoutingPersistenceTests.xml.utf8).write(to: file)
        let network = try await library.importNetwork(at: file, origin: .synthetic)
        let walk = try await library.proposeRoadRoute(tripID: trip.trip.id, movementID: movement, datasetID: network.id, mode: .walking, maximumSnapDistance: 10)
        #expect(try await library.readTripRouting(tripID: trip.trip.id, analysisID: analysis.id) == [walk.id])
        #expect(await library.keepsTripRouting)
        #expect(try await library.readTripRouting(tripID: trip.trip.id, analysisID: analysis.id) == [walk.id])
        let drive = try await library.proposeRoadRoute(tripID: trip.trip.id, movementID: movement, datasetID: network.id, mode: .driving, maximumSnapDistance: 10)
        #expect(try await library.readTripRouting(tripID: trip.trip.id, analysisID: analysis.id) == [walk.id, drive.id])
        let db = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try db.execute("DELETE FROM entities WHERE id=?", [.text(drive.id.uuidString)])
        #expect(try await library.readTripRouting(tripID: trip.trip.id, analysisID: analysis.id) == [walk.id])
        #expect(try await library.readTripRouting(tripID: trip.trip.id, analysisID: nil) == [walk.id])
        #expect(try await library.readTripRouting(tripID: trip.trip.id, analysisID: analysis.id, inRead: false) == [walk.id])
    }
}

extension LibrarySession {
    var keepsTripRouting: Bool { tripRoutingCache != nil || routingMemo.tripRouting != nil }
    /// The ids of the proposals `routingSnapshot(tripID:analysisID:)` gives, read as opening a trip reads them.
    func readTripRouting(tripID: UUID, analysisID: UUID?, inRead: Bool = true) throws -> [UUID] {
        if inRead { try database.execute("BEGIN DEFERRED") }
        defer { if inRead { try? database.execute("COMMIT") } }
        return try routingSnapshot(tripID: tripID, analysisID: analysisID).proposals.map(\.id)
    }
}
