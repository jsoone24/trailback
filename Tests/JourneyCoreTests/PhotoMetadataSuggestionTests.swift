import Foundation
import Testing
@testable import JourneyCore

struct PhotoMetadataSuggestionTests {
    @Test func sharedPlaceSelectionRollsBackTogetherAndPreservesExcludedPhotosAndClocks() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let names = ["Reference-before.jpg", "Target-a.jpg", "Target-b.jpg", "Target-c.jpg", "Reference-after.jpg"]
        let files = try names.enumerated().map { try fixture.photo($0.element, includeGPS: $0.offset == 0 || $0.offset == 4) }
        let digests = try files.map { try FileDigest.sha256(of: $0) }
        let library = try LibrarySession.create(at: fixture.library, title: "Synthetic group review")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let rows = try await library.snapshot().photos
        let photos = try names.map { name in try #require(rows.first { $0.filename == name }) }
        let start = TripTests.start
        for (i, photo) in photos.enumerated() {
            _ = try await library.correctClock(photoIDs: [photo.id],
                parameters: .init(timeZoneID: "UTC", reportedCaptureTime: start.addingTimeInterval(Double(i) * 60)), reason: "Authored times")
        }
        let trip = try await library.saveTrip(title: "Synthetic same-place group", start: start, end: start.addingTimeInterval(600),
            timeZoneID: "UTC", photoIDs: photos.map(\.id), evidenceSourceIDs: [])
        let suggestions = try await library.photoMetadataSuggestions(tripID: trip.trip.id)
        let groups = PhotoPlaceReviewGroup.form(from: suggestions)
        let group = try #require(groups.first)
        #expect(groups.count == 1 && group.members.map(\.target.photoID) == Array(photos[1...3]).map(\.id))
        let selected: Set<UUID> = [photos[1].id, photos[3].id]
        let db = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try db.execute("""
            CREATE TRIGGER reject_second_group_review BEFORE INSERT ON entities
            WHEN NEW.kind='photoMetadataReview' AND (SELECT count(*) FROM entities WHERE kind='photoMetadataReview') = 1
            BEGIN SELECT RAISE(ABORT,'authored second write failure'); END
            """)
        let before = try db.rows("SELECT payload FROM entities ORDER BY rowid")
        await #expect(throws: (any Error).self) {
            try await library.applyPhotoPlaceReviewGroup(group, selectedPhotoIDs: selected, placeName: "Same hall", reason: "Compared photos")
        }
        #expect(try db.rows("SELECT payload FROM entities ORDER BY rowid") == before)
        try db.execute("DROP TRIGGER reject_second_group_review")
        let clocks = try await library.snapshot().temporal.clockRevisions
        let reviews = try await library.applyPhotoPlaceReviewGroup(group, selectedPhotoIDs: selected, placeName: "Same hall", reason: "Compared photos")
        #expect(reviews.count == 2)
        let reopened = try LibrarySession.open(at: fixture.library)
        let after = try await reopened.snapshot()
        #expect(after.temporal.clockRevisions == clocks && after.photos == rows)
        #expect(after.temporal.locationRevision(for: photos[2].id) == nil)
        for index in [1, 3] {
            let anchor = try #require(after.temporal.locationRevision(for: photos[index].id)?.manualAnchor)
            #expect(anchor.placeName == "Same hall" && anchor.radiusMeters == 250)
        }
        await #expect(throws: AIPhotoError.staleInput) {
            try await reopened.applyPhotoPlaceReviewGroup(group, selectedPhotoIDs: [photos[2].id], placeName: "Old comparison", reason: "Old group")
        }
        _ = try await reopened.restorePhotoMetadataReview(reviewID: reviews[0].id, reason: "Undo one photo")
        #expect(try await reopened.snapshot().temporal.mapPosition(for: photos[1]).coordinate == nil)
        #expect(try await reopened.snapshot().temporal.mapPosition(for: photos[3]).coordinate != nil)
        #expect(try files.map { try FileDigest.sha256(of: $0) } == digests)
    }

    @Test func missingMetadataRequiresACompletePinAndExplicitTimeAndCanBeRestored() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let original = try fixture.photo("Missing.jpg", includeMetadata: false)
        let hash = try FileDigest.sha256(of: original)
        let library = try LibrarySession.create(at: fixture.library, title: "Missing metadata")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let photo = try #require(try await library.snapshot().photos.first)
        let time = TripTests.start.addingTimeInterval(123)
        let trip = try await library.saveTrip(title: "Synthetic review", start: TripTests.start,
            end: TripTests.start.addingTimeInterval(600), timeZoneID: "UTC", photoIDs: [photo.id], evidenceSourceIDs: [])
        let suggestion = try #require(try await library.photoMetadataSuggestions(tripID: trip.trip.id, scope: .undated).first)
        #expect(suggestion.issue == .missingTimeAndLocation && suggestion.proposedCoordinate == nil && suggestion.references.isEmpty)
        let partial = GeoCoordinate(latitudeText: "37.5", longitudeText: "")
        #expect(partial == nil)
        #expect(GeoCoordinate(latitudeText: "NaN", longitudeText: "0") == nil)
        let archive = fixture.library.appendingPathComponent("Archive.sqlite")
        let before = try FileDigest.sha256(of: archive)
        await #expect(throws: AIPhotoError.invalidContext) {
            try await library.reviewPhotoMetadataSuggestion(suggestion, decision: .apply, placeName: "Synthetic marker",
                applyLocation: true, reportedTime: time, displayTimeZoneID: "UTC", reason: "Incomplete coordinate",
                coordinateOverride: partial, radiusMetersOverride: 25)
        }
        #expect(try FileDigest.sha256(of: archive) == before)
        let pin = try #require(GeoCoordinate(latitudeText: "37,5", longitudeText: "0"))
        let reviewed = try await library.reviewPhotoMetadataSuggestion(suggestion, decision: .apply, placeName: "Synthetic marker",
            applyLocation: true, reportedTime: time, displayTimeZoneID: "UTC", reason: "Confirmed both fields and time",
            coordinateOverride: pin, radiusMetersOverride: 25)
        let reopened = try LibrarySession.open(at: fixture.library)
        let moment = try #require(try await reopened.tripWorkspace(tripID: trip.trip.id).photos.first)
        #expect(moment.coordinate == pin && moment.time == time)
        _ = try await reopened.restorePhotoMetadataReview(reviewID: reviewed.id, reason: "Restore missing metadata")
        let final = try LibrarySession.open(at: fixture.library)
        let restored = try #require(try await final.tripWorkspace(tripID: trip.trip.id).photos.first)
        #expect(restored.coordinate == nil && restored.time == nil)
        #expect(try FileDigest.sha256(of: original) == hash)
    }

    func setup(_ fixture: ArchiveFixture, includeUnlocatedNeighbor: Bool = false) async throws -> (LibrarySession, TripRevision, PhotoRecord, [PhotoRecord]) {
        for name in ["Before.jpg", "Wrong-GPS.jpg", "After.jpg"] { _ = try fixture.photo(name) }
        if includeUnlocatedNeighbor { _ = try fixture.photo("Unlocated.jpg", includeGPS: false) }
        let library = try LibrarySession.create(at: fixture.library, title: "Authored metadata review")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let photos = try await library.snapshot().photos
        let before = try #require(photos.first { $0.filename == "Before.jpg" })
        let target = try #require(photos.first { $0.filename == "Wrong-GPS.jpg" })
        let after = try #require(photos.first { $0.filename == "After.jpg" })
        let start = Date(timeIntervalSince1970: 1_781_395_200)
        if let neighbor = photos.first(where: { $0.filename == "Unlocated.jpg" }) {
            _ = try await library.correctClock(photoIDs: [neighbor.id], parameters: .init(timeZoneID: "UTC", reportedCaptureTime: start.addingTimeInterval(90)), reason: "합성 시각 기준")
        }
        for (index, photo) in [before, target, after].enumerated() {
            _ = try await library.correctClock(photoIDs: [photo.id], parameters: .init(timeZoneID: "UTC", reportedCaptureTime: start.addingTimeInterval(Double(index) * 60)), reason: "합성 시각 기준")
        }
        for photo in [before, after] {
            _ = try await library.setPhotoPlaceAnchor(photoID: photo.id, expectedRevisionID: nil, placeName: "합성 공항",
                coordinate: .init(latitude: 0, longitude: 0), radiusMeters: 50, reason: "합성 장소 기준")
        }
        let trip = try await library.saveTrip(title: "Synthetic review trip", start: start.addingTimeInterval(-600),
            end: start.addingTimeInterval(600), timeZoneID: "UTC", photoIDs: photos.map(\.id), evidenceSourceIDs: [])
        return (library, trip, target, [before, after])
    }
    @Test func existingWrongGPSEntersQueueAndExplicitAdoptionPreservesOriginalAndReferenceHistory() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, trip, target, references) = try await setup(fixture, includeUnlocatedNeighbor: true)
        let bytes = try Data(contentsOf: fixture.source.appendingPathComponent(target.filename))
        let originalAnalysis = try await library.analyzeTrip(tripID: trip.trip.id, photoEvidence: .exifGPSAndCorrections)
        let before = try await library.snapshot()
        let suggestion = try #require(try await library.photoMetadataSuggestions(tripID: trip.trip.id).first { $0.target.photoID == target.id })
        let targetTime = try #require(suggestion.target.time)
        let shortDay = TripRecallDay(id: "authored-scope", number: 1,
            interval: DateInterval(start: targetTime, end: targetTime.addingTimeInterval(1)))
        let scoped = try await library.photoMetadataSuggestions(tripID: trip.trip.id, scope: .day(shortDay))
        #expect(scoped == [suggestion])
        #expect(try await library.photoMetadataReviewTarget(tripID: trip.trip.id, photoID: target.id) == suggestion)
        #expect(scoped.first?.references.count == 2)
        #expect(suggestion.issue == .suspectLocation && Set(suggestion.references.map(\.photoID)) == Set(references.map(\.id)))
        #expect(suggestion.proposedCoordinate == (try GeoCoordinate(latitude: 0, longitude: 0)))
        #expect(suggestion.radiusMeters == 250 && suggestion.target.coordinate != suggestion.proposedCoordinate)
        let db = fixture.library.appendingPathComponent("Archive.sqlite")
        let beforeNarrowing = try FileDigest.sha256(of: db)
        await #expect(throws: LibraryError.self) {
            try await library.reviewPhotoMetadataSuggestion(suggestion, decision: .apply, placeName: "합성 공항",
                applyLocation: true, reportedTime: targetTime.addingTimeInterval(1), displayTimeZoneID: "UTC",
                reason: "범위만 바꾼 요청", coordinateOverride: suggestion.proposedCoordinate, radiusMetersOverride: 200)
        }
        #expect(try FileDigest.sha256(of: db) == beforeNarrowing)
        let review = try await library.reviewPhotoMetadataSuggestion(suggestion, decision: .apply, placeName: "합성 공항",
            applyLocation: true, reportedTime: nil, displayTimeZoneID: "UTC", reason: "앞뒤 기준 사진과 장면을 직접 비교")
        let after = try await library.snapshot()
        #expect(after.photos == before.photos)
        #expect(after.temporal.locationRevision(for: target.id)?.id == review.locationRevisionID)
        #expect(after.temporal.mapPosition(for: target).coordinate == suggestion.proposedCoordinate)
        #expect(after.temporal.clockRevisions == before.temporal.clockRevisions)
        #expect(try Data(contentsOf: fixture.source.appendingPathComponent(target.filename)) == bytes)
        let stale = try await library.tripWorkspace(tripID: trip.trip.id)
        #expect(stale.isAnalysisStale && stale.analysis?.id == originalAnalysis.id)
        let updated = try await library.analyzeTrip(tripID: trip.trip.id, photoEvidence: .exifGPSAndCorrections)
        #expect(updated.id != originalAnalysis.id)
        let current = try await library.tripWorkspace(tripID: trip.trip.id)
        let corrected = try #require(current.observations.first { $0.sourcePath.contains(target.id.uuidString) })
        #expect(corrected.coordinate == suggestion.proposedCoordinate && corrected.origin == .humanPhotoPlace)
        #expect(TripAnalyzer.isUncertainPhotoCorrection(corrected))
        #expect(corrected.accuracyMeters == 250)
        let neighboringMovements = updated.movements.filter { $0.pointIDs.contains(corrected.id) }
        #expect(!neighboringMovements.isEmpty && neighboringMovements.allSatisfy { $0.kind == .gap })
        let plan = try RecallRoadRoutingPlan(workspace: current)
        #expect(neighboringMovements.allSatisfy { movement in
            plan.skipped.contains { $0.movementID == movement.id && $0.reason == .uncertainLocation }
        })
        let reopened = try LibrarySession.open(at: fixture.library)
        #expect(try await reopened.photoMetadataReviewHistory(tripID: trip.trip.id) == [review])
        await #expect(throws: AIPhotoError.staleInput) {
            try await reopened.reviewPhotoMetadataSuggestion(suggestion, decision: .apply, placeName: "옛 제안",
                applyLocation: true, reportedTime: nil, displayTimeZoneID: "UTC", reason: "오래된 입력")
        }
        let restored = try await reopened.restorePhotoMetadataReview(reviewID: review.id, reason: "합성 원래 위치 복원")
        #expect(restored.decision == .restore && restored.supersedesID == review.id)
        let restoredState = try await reopened.snapshot()
        #expect(restoredState.temporal.mapPosition(for: target).coordinate == before.temporal.mapPosition(for: target).coordinate)
        #expect(try await reopened.photoMetadataReviewHistory(tripID: trip.trip.id) == [review, restored])
        await #expect(throws: AIPhotoError.staleInput) { try await reopened.restorePhotoMetadataReview(reviewID: review.id, reason: "중복 복원 차단") }
        #expect(try Data(contentsOf: fixture.source.appendingPathComponent(target.filename)) == bytes)
    }
    @Test func changingReferenceRejectsStaleProposalAndFinalWriteFailureRollsBackAllCorrections() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, trip, target, references) = try await setup(fixture)
        let suggestion = try #require(try await library.photoMetadataSuggestions(tripID: trip.trip.id).first { $0.target.photoID == target.id })
        let db = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try db.execute("CREATE TRIGGER reject_metadata_review BEFORE INSERT ON entities WHEN NEW.kind='photoMetadataReview' BEGIN SELECT RAISE(ABORT,'authored final write failure'); END")
        let before = try db.rows("SELECT payload FROM entities ORDER BY rowid")
        await #expect(throws: (any Error).self) {
            try await library.reviewPhotoMetadataSuggestion(suggestion, decision: .apply, placeName: "합성 장소",
                applyLocation: true, reportedTime: Date(timeIntervalSince1970: 1_781_395_260), displayTimeZoneID: "UTC", reason: "두 보정 원자성")
        }
        #expect(try db.rows("SELECT payload FROM entities ORDER BY rowid") == before)
        try db.execute("DROP TRIGGER reject_metadata_review")
        _ = try await library.correctClock(photoIDs: [references[0].id], parameters: .init(timeZoneID: "UTC", reportedCaptureTime: Date(timeIntervalSince1970: 1_781_361_600)), reason: "기준 변경")
        await #expect(throws: AIPhotoError.staleInput) {
            try await library.reviewPhotoMetadataSuggestion(suggestion, decision: .deferReview, placeName: "",
                applyLocation: false, reportedTime: nil, displayTimeZoneID: "UTC", reason: "오래된 기준")
        }
    }
    @Test func reviewDistinguishesNamedAreaFromVerifiedPointAndRestoresEach() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, trip, target, _) = try await setup(fixture)
        let tripID = trip.trip.id
        let analysis = try await library.analyzeTrip(tripID: tripID, photoEvidence: .exifGPSAndCorrections)
        let before = try await library.tripWorkspace(tripID: tripID)
        let original = fixture.source.appendingPathComponent(target.filename)
        let hash = try FileDigest.sha256(of: original)
        let file = fixture.root.appendingPathComponent("Map.osm")
        try Data("""
        <osm><node id="1" lat="0" lon="0.01"><tag k="name" v="Market Square"/><tag k="railway" v="station"/></node>
        <node id="2" lat="0.001" lon="0.01"/><node id="3" lat="0" lon="0.011"/>
        <way id="1"><nd ref="1"/><nd ref="2"/><tag k="highway" v="residential"/></way>
        <way id="2"><nd ref="1"/><nd ref="2"/><nd ref="3"/><nd ref="1"/><tag k="place" v="square"/><tag k="name" v="Market Square"/></way></osm>
        """.utf8).write(to: file)
        let map = try await library.importNetwork(at: file, origin: .synthetic)
        let places = try await library.searchPhotoPlaces(datasetID: map.id, query: "Market Square").matches
        let area = try #require(places.first { $0.isArea })
        let point = try #require(places.first { !$0.isArea })
        let proposal = try #require(try await library.photoMetadataSuggestions(tripID: tripID).first { $0.target.photoID == target.id })
        let named = try await library.reviewPhotoMetadataSuggestion(proposal, decision: .apply, placeName: area.name,
            applyLocation: false, reportedTime: nil, displayTimeZoneID: "UTC", reason: "Reviewed only the area name", mapPlace: area)
        let after = try await library.tripWorkspace(tripID: tripID)
        #expect(after.analysis?.id == analysis.id && !after.isAnalysisStale && before.observations == after.observations)
        #expect(after.photos.first { $0.id == target.id }?.manualAnchor?.mapPlace == area)
        let reopened = try LibrarySession.open(at: fixture.library)
        let restored = try await reopened.restorePhotoMetadataReview(reviewID: named.id, reason: "Undo the area name")
        #expect(restored.supersedesID == named.id)
        #expect(try await reopened.tripWorkspace(tripID: tripID).isAnalysisStale == false)
        let refreshed = try #require(try await reopened.photoMetadataSuggestions(tripID: tripID).first { $0.target.photoID == target.id })
        _ = try await reopened.reviewPhotoMetadataSuggestion(refreshed, decision: .apply, placeName: area.name,
            applyLocation: false, reportedTime: nil, displayTimeZoneID: "UTC", reason: "Keep the area association", mapPlace: area)
        let pending = try #require(try await reopened.photoMetadataSuggestions(tripID: tripID).first { $0.target.photoID == target.id })
        await #expect(throws: AIPhotoError.invalidContext) {
            try await reopened.reviewPhotoMetadataSuggestion(pending, decision: .apply, placeName: point.name,
                applyLocation: true, reportedTime: nil, displayTimeZoneID: "UTC", reason: "Mismatched pin",
                coordinateOverride: GeoCoordinate(latitude: 0, longitude: 0), mapPlace: point)
        }
        let changed = try await reopened.reviewPhotoMetadataSuggestion(pending, decision: .apply, placeName: point.name,
            applyLocation: true, reportedTime: nil, displayTimeZoneID: "UTC", reason: "Reviewed the selected station", mapPlace: point)
        #expect(try await reopened.snapshot().temporal.locationRevision(for: target.id)?.manualAnchor?.mapPlace == point)
        _ = try await reopened.restorePhotoMetadataReview(reviewID: changed.id, reason: "Undo pin but keep the area")
        let final = try await reopened.tripWorkspace(tripID: tripID).photos.first { $0.id == target.id }
        #expect(final?.manualAnchor?.mapPlace == area && final?.coordinate == proposal.target.coordinate)
        #expect(try FileDigest.sha256(of: original) == hash)
    }
    @Test func deferAndDismissDoNotWriteClockOrLocation() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, trip, target, _) = try await setup(fixture)
        let suggestion = try #require(try await library.photoMetadataSuggestions(tripID: trip.trip.id).first { $0.target.photoID == target.id })
        let before = try await library.snapshot().temporal
        for decision in [PhotoMetadataReviewRevision.Decision.deferReview, .dismiss] {
            _ = try await library.reviewPhotoMetadataSuggestion(suggestion, decision: decision, placeName: "", applyLocation: false,
                reportedTime: nil, displayTimeZoneID: "UTC", reason: "직접 비교 후 보류·제외")
        }
        let after = try await library.snapshot().temporal
        #expect(before.clockRevisions == after.clockRevisions && before.locationRevisions == after.locationRevisions)
        #expect(try await library.photoMetadataReviewHistory(tripID: trip.trip.id).count == 2)
    }

    @Test func openReviewNeverReusesMembershipAfterAnotherConnectionEditsTrip() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (reader, revision, target, refs) = try await setup(fixture)
        let trip = revision.trip
        let first = try await reader.photoMetadataReviewTarget(tripID: trip.id, photoID: target.id)
        let writer = try LibrarySession.open(at: fixture.library)
        _ = try await writer.saveTrip(id: trip.id, title: trip.title, start: trip.start, end: trip.end,
            timeZoneID: trip.timeZoneID, photoIDs: refs.map(\.id), evidenceSourceIDs: [])
        await #expect(throws: AIPhotoError.invalidContext) {
            try await reader.photoMetadataReviewTarget(tripID: trip.id, photoID: target.id)
        }
        await #expect(throws: AIPhotoError.staleInput) {
            try await reader.reviewPhotoMetadataSuggestion(first, decision: .dismiss, placeName: "", applyLocation: false,
                reportedTime: nil, displayTimeZoneID: "UTC", reason: "Removed from this trip")
        }
        #expect(try await reader.photoMetadataReviewHistory(tripID: trip.id).isEmpty)
    }

    @Test func selectedPhotoCanBeReviewedWithoutAnAutomaticCandidate() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, trip, _, references) = try await setup(fixture)
        let id = references[0].id
        let automatic = try await library.photoMetadataSuggestions(tripID: trip.trip.id)
        #expect(!automatic.contains { $0.target.photoID == id })
        let selected = try await library.photoMetadataReviewTarget(tripID: trip.trip.id, photoID: id)
        #expect(selected.target.photoID == id && selected.target.coordinate != nil)
        #expect(selected.proposedCoordinate == nil && selected.references.isEmpty)
        #expect(try await library.photoMetadataReviewHistory(tripID: trip.trip.id).isEmpty)
    }
}
