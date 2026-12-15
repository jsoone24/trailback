import Foundation
import Testing
@testable import JourneyCore

struct RecallPlanComparisonTests {
    private func input(items: [ItineraryItemDraft], photos: [TripPhotoMoment] = [], points: [TrackObservation] = [], zone: String = "UTC",
                       start: Date = TripTests.start, end: Date = TripTests.start.addingTimeInterval(3 * 86400 - 1)) -> (TripWorkspace, ItineraryWorkspace) {
        let trip = TravelTrip(id: UUID(), title: "Synthetic plan comparison", start: start, end: end, timeZoneID: zone, photoIDs: photos.map(\.id), evidenceSourceIDs: Array(Set(points.map(\.sourceID))))
        let revision = TripRevision(id: UUID(), trip: trip, createdAt: start, supersedesID: nil)
        let saved = ItineraryRevision(id: UUID(), tripID: trip.id, tripRevisionID: revision.id, tripTitle: trip.title, tripStart: start, tripEnd: end,
            timeZoneID: zone, items: items.map { ItineraryItem(draft: $0, knowledgeSources: []) }, origin: .humanEdit, createdAt: start, supersedesID: nil, restoredFromID: nil)
        return (TripWorkspace(revision: revision, analysis: nil, isAnalysisStale: false, observations: points, photos: photos, photoNeighborIDs: [:], intervals: [], isHistorical: false),
            ItineraryWorkspace(tripRevision: revision, revision: saved, history: [saved], isTripStale: false, staleResearchIDs: []))
    }
    private func photo(_ time: Date?) -> TripPhotoMoment {
        TripPhotoMoment(photoID: UUID(), time: time, coordinate: nil, locationBasis: .unknown, clockRevisionID: nil, locationRevisionID: nil)
    }
    private func point(_ time: Date, origin: TrackObservation.Origin = .recordedTrack) throws -> TrackObservation {
        TrackObservation(sourceID: UUID(), segmentID: "fixture", timestamp: time, coordinate: try GeoCoordinate(latitude: 10, longitude: 20), accuracyMeters: nil, origin: origin, sourcePath: "synthetic")
    }

    @Test func scheduledComparisonUsesHalfOpenKnownInstantsWithoutGPSAndBoundsEvidenceIDs() throws {
        let start = TripTests.start
        let item = ItineraryItemDraft(day: "2026-06-14", kind: .place, title: "Only a plan", start: start, end: start.addingTimeInterval(600))
        let matching = (0..<8).map { photo(start.addingTimeInterval(Double($0 * 60))) }
        let endPhoto = photo(start.addingTimeInterval(600)), unknown = photo(nil)
        let observed = try point(start), reported = try point(start.addingTimeInterval(599), origin: .reportedLocation)
        let derived = try point(start.addingTimeInterval(60), origin: .timelineDerived), atEnd = try point(start.addingTimeInterval(600))
        let (workspace, plan) = input(items: [item], photos: matching.reversed() + [endPhoto, unknown], points: [reported, derived, atEnd, observed])
        let comparison = try RecallPlanComparison(workspace: workspace, plan: plan, dayKey: "2026-06-14")
        let row = try #require(comparison.rows.first)
        #expect(row.item.id == item.id && row.photoCount == 8 && row.photoIDs == Array(matching.prefix(6)).map(\.id))
        #expect(row.locationCount == 2 && row.locationIDs == [observed.id, reported.id])
        #expect(comparison.dayPhotoCount == 9 && comparison.dayLocationCount == 3)
        #expect(comparison.unknownTimePhotoCount == 1 && comparison.excludedDerivedLocationCount == 1)
        #expect(row.timeWindow?.start == start && row.timeWindow?.end == start.addingTimeInterval(600))
    }

    @Test func overnightMatchesOnlySelectedDayAndUntimedIntentDoesNotAcquireEvidence() throws {
        let start = TripTests.start
        let overnight = ItineraryItemDraft(day: "2026-06-14", kind: .transport, title: "Overnight intent", start: start.addingTimeInterval(23 * 3600), end: start.addingTimeInterval(26 * 3600))
        let midnight = ItineraryItemDraft(day: "2026-06-14", kind: .note, title: "Ends at midnight", start: start.addingTimeInterval(22 * 3600), end: start.addingTimeInterval(86400))
        let untimed = ItineraryItemDraft(day: "2026-06-15", kind: .place, title: "Optional, no time", isOptional: true)
        let late = photo(start.addingTimeInterval(23.5 * 3600)), next = photo(start.addingTimeInterval(25 * 3600)), boundary = photo(start.addingTimeInterval(26 * 3600))
        let (workspace, plan) = input(items: [overnight, midnight, untimed], photos: [late, next, boundary])
        let result = try RecallPlanComparison(workspace: workspace, plan: plan, dayKey: "2026-06-15")
        #expect(result.rows.map(\.item.id) == [untimed.id, overnight.id])
        let carried = try #require(result.rows.first { $0.item.id == overnight.id })
        #expect(carried.isContinuation && carried.photoCount == 1 && carried.photoIDs == [next.id])
        #expect(carried.timeWindow?.start == start.addingTimeInterval(86400) && carried.timeWindow?.end == overnight.end)
        let unqualified = try #require(result.rows.first { $0.item.id == untimed.id })
        #expect(unqualified.timeWindow == nil && unqualified.photoCount == 0 && unqualified.locationCount == 0 && unqualified.photoIDs.isEmpty)
        #expect(try RecallPlanComparison(workspace: workspace, plan: plan, dayKey: "2026-06-16").rows.isEmpty)
    }

    private func copied(_ value: TripWorkspace, revision: TripRevision? = nil, historical: Bool = false) -> TripWorkspace {
        TripWorkspace(revision: revision ?? value.revision, analysis: value.analysis, isAnalysisStale: value.isAnalysisStale,
            observations: value.observations, photos: value.photos, photoNeighborIDs: value.photoNeighborIDs, intervals: value.intervals, isHistorical: historical)
    }

    @Test func mismatchedCalendarsForeignHistoricalAndInvalidInputsRefuseButUnchangedCalendarRemainsUsable() throws {
        let item = ItineraryItemDraft(day: "2026-06-14", kind: .note, title: "Intent")
        let (workspace, plan) = input(items: [item], photos: [photo(TripTests.start)])
        #expect(throws: (any Error).self) { try RecallPlanComparison(workspace: copied(workspace, historical: true), plan: plan, dayKey: item.day) }
        let (_, foreign) = input(items: [])
        let bad = ItineraryWorkspace(tripRevision: workspace.revision, revision: foreign.revision, history: [], isTripStale: false, staleResearchIDs: [])
        #expect(throws: (any Error).self) { try RecallPlanComparison(workspace: workspace, plan: bad, dayKey: item.day) }
        #expect(throws: (any Error).self) { try RecallPlanComparison(workspace: workspace, plan: foreign, dayKey: item.day) }
        #expect(throws: (any Error).self) { try RecallPlanComparison(workspace: workspace, plan: plan, dayKey: "2026-06-17") }
        let original = workspace.revision.trip
        for shift in [false, true] {
            let current = TravelTrip(id: original.id, title: "Changed title", start: original.start.addingTimeInterval(shift ? 86400 : 0),
                end: original.end, timeZoneID: original.timeZoneID, photoIDs: original.photoIDs, evidenceSourceIDs: original.evidenceSourceIDs)
            let revision = TripRevision(id: UUID(), trip: current, createdAt: original.start, supersedesID: workspace.revision.id)
            let newerPlan = ItineraryWorkspace(tripRevision: revision, revision: plan.revision, history: plan.history, isTripStale: true, staleResearchIDs: [])
            if shift {
                #expect(throws: (any Error).self) { try RecallPlanComparison(workspace: copied(workspace, revision: revision), plan: newerPlan, dayKey: item.day) }
            } else {
                #expect(try RecallPlanComparison(workspace: copied(workspace, revision: revision), plan: newerPlan, dayKey: item.day).rows.map(\.id) == [item.id])
                #expect(throws: (any Error).self) { try RecallPlanComparison(workspace: workspace, plan: newerPlan, dayKey: item.day) }
            }
        }
        let noPlan = ItineraryWorkspace(tripRevision: workspace.revision, revision: nil, history: [], isTripStale: false, staleResearchIDs: [])
        let empty = try RecallPlanComparison(workspace: workspace, plan: noPlan, dayKey: item.day)
        #expect(empty.planRevisionID == nil && empty.rows.isEmpty && empty.dayPhotoCount == 1)
        for invalid in [ItineraryItemDraft(day: item.day, kind: .note, title: "Half", start: TripTests.start),
                        ItineraryItemDraft(day: item.day, kind: .note, title: "Reverse", start: TripTests.start.addingTimeInterval(60), end: TripTests.start)] {
            let (badWorkspace, badPlan) = input(items: [invalid])
            #expect(throws: (any Error).self) { try RecallPlanComparison(workspace: badWorkspace, plan: badPlan, dayKey: item.day) }
        }
    }

    @Test func repeatedDSTHourUsesAbsoluteInstantsAndNonfinitePhotoTimeRemainsUnknown() throws {
        let iso = ISO8601DateFormatter()
        let start = try #require(iso.date(from: "2026-11-01T04:00:00Z")), end = try #require(iso.date(from: "2026-11-02T05:00:00Z"))
        let early = photo(start.addingTimeInterval(5400)), late = photo(start.addingTimeInterval(9000))
        let unknown = photo(Date(timeIntervalSince1970: .nan))
        let item = ItineraryItemDraft(day: "2026-11-01", kind: .place, title: "First repeated hour only", start: start.addingTimeInterval(3600), end: start.addingTimeInterval(7200))
        let (workspace, plan) = input(items: [item], photos: [early, late, unknown], zone: "America/New_York", start: start, end: end)
        let result = try RecallPlanComparison(workspace: workspace, plan: plan, dayKey: item.day)
        #expect(result.day.interval.duration == 25 * 3600 && result.dayPhotoCount == 2 && result.unknownTimePhotoCount == 1)
        #expect(result.rows.first?.photoIDs == [early.id] && result.rows.first?.photoCount == 1)
    }

    @Test func largeOverlappingPlanKeepsFullCountsWithOnlySixEvidenceIDsPerRow() throws {
        let photos = (0..<10_000).map { photo(TripTests.start.addingTimeInterval(Double($0))) }
        let items = (0..<2000).map { index in ItineraryItemDraft(day: "2026-06-14", kind: .note, title: "Synthetic \(index)",
            start: TripTests.start, end: TripTests.start.addingTimeInterval(20_000)) }
        let (workspace, plan) = input(items: items, photos: photos)
        let result = try RecallPlanComparison(workspace: workspace, plan: plan, dayKey: "2026-06-14")
        #expect(result.rows.count == 2000 && result.rows.allSatisfy { $0.photoCount == 10_000 && $0.photoIDs == Array(photos.prefix(6)).map(\.id) })
        #expect(result.rows.reduce(0) { $0 + $1.photoIDs.count } == 12_000)
    }

    @Test func cancelledProjectionDoesNotReturnAComparison() async throws {
        let (workspace, plan) = input(items: [])
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try RecallPlanComparison(workspace: workspace, plan: plan, dayKey: "2026-06-14")
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func productionWorkspaceUsesCorrectedNoGPSPhotoAndComparisonNeverWritesLibraryOrOriginals() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let knownURL = try fixture.photo("Known.jpg", includeGPS: false)
        let unknownURL = try fixture.photo("Unknown.jpg", includeGPS: false, includeUTCOffset: false)
        let hashes = try [knownURL, unknownURL].map { try FileDigest.sha256(of: $0) }
        let session = try LibrarySession.create(at: fixture.library, title: "Read-only comparison")
        _ = try await session.reference(folder: fixture.source, minimumAge: 0)
        let snapshot = try await session.snapshot(), photos = snapshot.photos
        let known = try #require(photos.first { $0.filename == "Known.jpg" })
        let track = fixture.root.appendingPathComponent("Synthetic.gpx")
        let bytes = Data("<gpx><trk><trkseg><trkpt lat='10' lon='20'><time>2026-06-14T14:10:00Z</time></trkpt><trkpt lat='10' lon='20.001'><time>2026-06-14T14:20:00Z</time></trkpt></trkseg></trk></gpx>".utf8)
        try bytes.write(to: track)
        let source = try await session.importEvidence(at: track)
        let trip = try await session.saveTrip(title: "Synthetic records", start: TripTests.start, end: TripTests.start.addingTimeInterval(2 * 86400), timeZoneID: "UTC", photoIDs: photos.map(\.id), evidenceSourceIDs: [source.id])
        let item = ItineraryItemDraft(day: "2026-06-14", kind: .place, title: "Time overlap is not a visit", start: TripTests.start.addingTimeInterval(14 * 3600), end: TripTests.start.addingTimeInterval(15 * 3600))
        let saved = try await session.saveItinerary(tripID: trip.trip.id, expectedRevisionID: nil, items: [item])
        let day = try await session.startJournalDay(tripID: trip.trip.id, day: item.day)
        let database = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        let before = try database.rows("SELECT payload FROM entities ORDER BY id"), beforePhotos = try database.rows("SELECT payload FROM photos ORDER BY id")
        let initial = try RecallPlanComparison(workspace: await session.tripWorkspace(tripID: trip.trip.id), plan: await session.itineraryWorkspace(tripID: trip.trip.id), dayKey: item.day)
        #expect(initial.rows.first?.photoIDs == [known.id] && initial.rows.first?.locationCount == 2 && initial.unknownTimePhotoCount == 1)
        #expect(try database.rows("SELECT payload FROM entities ORDER BY id") == before && database.rows("SELECT payload FROM photos ORDER BY id") == beforePhotos)
        _ = try await session.correctClock(photoIDs: [known.id], parameters: ClockParameters(offsetSeconds: 3600), reason: "Explicit synthetic clock correction")
        let afterClock = try database.rows("SELECT payload FROM entities ORDER BY id")
        let reopened = try LibrarySession.open(at: fixture.library)
        let corrected = try RecallPlanComparison(workspace: await reopened.tripWorkspace(tripID: trip.trip.id), plan: await reopened.itineraryWorkspace(tripID: trip.trip.id), dayKey: item.day)
        #expect(corrected.rows.first?.photoCount == 0 && corrected.rows.first?.locationCount == 2)
        #expect(try database.rows("SELECT payload FROM entities ORDER BY id") == afterClock && database.rows("SELECT payload FROM photos ORDER BY id") == beforePhotos)
        #expect(try await reopened.itineraryWorkspace(tripID: trip.trip.id).revision == saved)
        #expect(try await reopened.journalWorkspace(journalID: day.day.id).revision.id == day.revision.id)
        #expect(try [knownURL, unknownURL].map { try FileDigest.sha256(of: $0) } == hashes && Data(contentsOf: track) == bytes)
    }
}
