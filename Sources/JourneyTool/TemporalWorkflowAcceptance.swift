import Foundation
import JourneyCore

/// Uses only the generated fixture, with expected times and held-out location from DemoEvidence.
enum TemporalWorkflowAcceptance {
    static func verify(root: URL, library: LibrarySession) async throws {
        struct Failure: LocalizedError {
            let step: String
            var errorDescription: String? { "Temporal fixture failed: " + step }
        }
        func check(_ ok: Bool, _ step: String) throws {
            guard ok else { throw Failure(step: step) }
        }
        let photos = try await library.snapshot().photos
        func photo(_ name: String) throws -> PhotoRecord {
            guard let result = photos.first(where: { $0.filename == name }) else {
                throw Failure(step: "missing fixture photo " + name)
            }
            return result
        }
        let camera = try photo("Camera-0.jpg")
        let phone = try photo("Phone-GPS.jpg")
        let gap = try photo("Camera-3.jpg")
        let evidenceURL = root.appendingPathComponent("Synthetic-track.gpx")
        let originals = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("Photos"),
            includingPropertiesForKeys: nil) + [evidenceURL]
        let hashes = try originals.map { try FileDigest.sha256(of: $0) }
        let source = try await library.importEvidence(at: evidenceURL)
        let cameraTime = try CameraClock.resolve(camera.metadata)
        let phoneTime = try CameraClock.resolve(phone.metadata)
        guard let start = cameraTime.original, let reference = phoneTime.corrected else {
            throw Failure(step: "camera or phone has no absolute original time")
        }
        let offset = reference.timeIntervalSince(start)
        try check(offset == 120 && start.timeIntervalSince1970 == 1_781_395_200, "fixture clock offset")
        let before = try await library.proposeGeotag(photoID: camera.id, sourceID: source.id)
        try check(before.estimate.kind == .recorded && before.correctedTime == start, "unadjusted match uses the track start")
        _ = try await library.correctClock(photoIDs: [camera.id, gap.id],
            parameters: ClockParameters(offsetSeconds: offset), reason: "Synthetic paired phone reference")
        let proposal = try await library.proposeGeotag(photoID: camera.id, sourceID: source.id)
        let truth = try GeoCoordinate(latitude: 37.001, longitude: 127.001)
        let error = GeoMath.distance(proposal.estimate.coordinate, truth)
        try check(proposal.correctedTime == reference && proposal.estimate.kind == .interpolated
            && error < 1 && proposal.estimate.radiusMeters > error
            && proposal.estimate.sourceID == source.id && proposal.estimate.evidencePointIDs.count == 2,
            "adjusted interpolation, uncertainty and provenance")
        do {
            _ = try await library.proposeGeotag(photoID: gap.id, sourceID: source.id)
            throw Failure(step: "location fabricated across a track gap")
        } catch LibraryError.noSupportingTrack {
            // The recorded track cannot support an estimate at the corrected time.
        }
        try await library.acceptGeotag(proposal)
        let reopened = try LibrarySession.open(at: library.url)
        let snapshot = try await reopened.snapshot()
        let reloaded = snapshot.temporal
        let original = snapshot.photos.first { $0.id == camera.id }
        try check(original?.metadata.capturedAt == camera.metadata.capturedAt
            && reloaded.clockParameters(for: camera.id)?.offsetSeconds == offset
            && reloaded.locationRevision(for: camera.id)?.estimate == proposal.estimate
            && !reloaded.locationIsStale(for: camera.id), "persisted correction and untouched original time")
        let sidecar = try await reopened.exportSidecar(photoID: camera.id, to: root)
        let xml = try String(contentsOf: sidecar, encoding: .utf8)
        try check(xml.contains("2026-06-14T00:02:00Z") && xml.contains(source.id.uuidString)
            && xml.contains("journey:locationKind=\"interpolated\"") && xml.contains("journey:radiusMeters="),
            "exported correction and uncertainty")
        try check(try originals.map { try FileDigest.sha256(of: $0) } == hashes, "unchanged photos and GPX")
        print("PASS: paired clock +120 s, held-out error \(error) m, track gap unknown, correction reopened and exported; \(hashes.count) inputs unchanged")
    }
}
