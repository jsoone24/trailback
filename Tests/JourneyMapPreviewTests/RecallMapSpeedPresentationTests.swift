import Foundation
#if canImport(MapKit)
import MapKit
#endif
import Testing
@testable import JourneyCore
@testable import Journey

/// The day map keeps what it made: lines simplified and cut per projection step, the links of each
/// day by the routes they were made against, and the photo estimates across changes of the map's
/// other data. Synthetic coordinates only.
@MainActor
struct RecallMapSpeedPresentationTests {
    private func road(_ count: Int, kilometres: Double) -> [GeoCoordinate] {
        let degrees = kilometres / 111.32 / cos(10 * .pi / 180)
        return (0..<count).map { index in
            try! GeoCoordinate(latitude: 10 + 0.002 * sin(Double(index) * 0.02), longitude: 20 + degrees * Double(index) / Double(count - 1))
        }
    }

    /// A presentation showing `region` at 640 × 480 points.
    private func presentation(showing region: MKCoordinateRegion, in presentation: RecallMapPresentation = RecallMapPresentation()) -> RecallMapPresentation {
        presentation.viewportSize = CGSize(width: 640, height: 480)
        presentation.fit([try! GeoCoordinate(latitude: region.center.latitude - region.span.latitudeDelta / 2, longitude: region.center.longitude - region.span.longitudeDelta / 2),
                          try! GeoCoordinate(latitude: region.center.latitude + region.span.latitudeDelta / 2, longitude: region.center.longitude + region.span.longitudeDelta / 2)], force: true)
        return presentation
    }

    @Test func aFitPublishesTheRegionMapKitShowsForItsRectangleSoItsMarksAreLaidOutOnce() throws {
        let size = CGSize(width: 960, height: 448)
        let shown = RecallMapPresentation()
        shown.viewportSize = size
        // A tall day in a wide map: MapKit shows the fitted rectangle at the map's proportions.
        let day = [try GeoCoordinate(latitude: 30.00, longitude: -20.00), try GeoCoordinate(latitude: 30.06, longitude: -19.92)]
        #expect(!shown.showsOwnFit)
        shown.fit(day, force: true)
        let rect = try #require(RecallMapStyle.fittedCamera(day, viewport: size, margin: RecallMapStyle.fitMargin).rect)
        // What MapKit itself shows for that rectangle in a map of that size, read back from a map view.
        let map = MKMapView(frame: CGRect(origin: .zero, size: size))
        map.setVisibleMapRect(rect, animated: false)
        let published = try #require(shown.projection)
        #expect(shown.projection(for: map.region) == published)
        // Until MapKit reports it, the camera is the app's own fit: its marks need not wait.
        #expect(shown.showsOwnFit)
    }

    @Test func otherMovesAndAFitAcrossHalfTheGlobeWaitForMapKitsReport() throws {
        let shown = RecallMapPresentation()
        shown.viewportSize = CGSize(width: 960, height: 448)
        // Two far points across the antimeridian: with the margin, wider than
        // half the globe, so it is framed by a camera MapKit fits by its own field of view.
        let wide = [try GeoCoordinate(latitude: 10.0, longitude: 125.0), try GeoCoordinate(latitude: -10.0, longitude: -75.0)]
        #expect(RecallMapStyle.fittedCamera(wide, viewport: shown.viewportSize, margin: RecallMapStyle.fitMargin).rect == nil)
        shown.fit(wide, force: true)
        #expect(!shown.showsOwnFit)
        // A framed area is published square, which MapKit shows at the map's proportions.
        shown.fit([try GeoCoordinate(latitude: 30.00, longitude: -20.00), try GeoCoordinate(latitude: 30.06, longitude: -19.92)], force: true)
        #expect(shown.showsOwnFit)
        shown.fitArea(around: try GeoCoordinate(latitude: 30.01, longitude: -19.99), radius: 500)
        #expect(!shown.showsOwnFit)
    }

    @Test func aDayLineKeepsItsPointsAndPartsWithinAProjectionStep() throws {
        let line = road(10_000, kilometres: 300)
        // Up close on the first third of the line.
        let shown = presentation(showing: MKCoordinateRegion(center: .init(latitude: line[3_333].latitude, longitude: line[3_333].longitude),
            span: .init(latitudeDelta: 0.03, longitudeDelta: 0.04)))
        let step = try #require(shown.projection?.step)
        let tolerance = RecallLineSimplifier.dayTolerance(step: step)
        let points = shown.mapLine(key: "road", geometry: line, generation: 1, tolerance: tolerance)
        let parts = shown.clippedLine(id: "route:road", points: points)
        #expect(parts.count == 1)
        #expect(parts.reduce(0) { $0 + $1.count } * 5 < line.count)
        // A redraw hands MapKit the very same arrays.
        let again = shown.mapLine(key: "road", geometry: line, generation: 1, tolerance: tolerance)
        #expect(RecallMapLineContent.same(again, points))
        let partsAgain = shown.clippedLine(id: "route:road", points: again)
        #expect(partsAgain.count == parts.count)
        #expect(zip(partsAgain, parts).allSatisfy { a, b in a.withUnsafeBufferPointer { a in b.withUnsafeBufferPointer { a.baseAddress == $0.baseAddress } } })
        // Seen whole, nothing is cut and the line hands over its points as they are.
        let whole = RecallMapPresentation.clipped(points, window: nil)
        #expect(whole.count == 1 && RecallMapLineContent.same(whole[0], points))
    }

    private func cover(_ day: Int, from: Double, to: Double) throws -> RecallConnectorBuilder.Cover {
        let start = Date(timeIntervalSince1970: 1_800_000_000 + Double(day) * 86_400)
        return .init(start: start, end: start + 600, first: try GeoCoordinate(latitude: 1, longitude: from), last: try GeoCoordinate(latitude: 1, longitude: to))
    }

    /// The links' key as the map builds it, for one day's covers.
    private func linkKey(day: String, covers: [RecallConnectorBuilder.Cover], points: String = "points") -> String {
        RecallMapKeys.connectors(points: points, day: day, covers: covers, flights: [], unconfirmed: [], infersFlights: true, grounded: [])
    }

    @Test func linkSetsOfTwoDaysWithAsManyRoutesAreBuiltApart() async throws {
        let a = [try cover(0, from: 1, to: 2)], b = [try cover(1, from: 1, to: 2)]
        // As many routes, other routes: other links, whichever day they are asked for.
        #expect(linkKey(day: "d1", covers: a) != linkKey(day: "d1", covers: b))
        #expect(linkKey(day: "d1", covers: a) != linkKey(day: "d2", covers: a))
        #expect(linkKey(day: "d1", covers: a) == linkKey(day: "d1", covers: [try cover(0, from: 1, to: 2)]))
        // A point the links pass through changed: other links.
        #expect(linkKey(day: "d1", covers: a) != linkKey(day: "d1", covers: a, points: "moved"))

        let shown = RecallMapPresentation()
        var builds = 0
        func links(_ day: String, _ covers: [RecallConnectorBuilder.Cover]) -> (key: String, lines: [RecallConnector])? {
            shown.connectors(key: linkKey(day: day, covers: covers), family: "trip", generation: 1) {
                builds += 1
                return { [] }
            }
        }
        // The first look at the trip draws no links until they land; they are made away from the main actor.
        #expect(links("d1", a) == nil)
        await shown.connectorsLanded()
        #expect(links("d1", a)?.key == linkKey(day: "d1", covers: a))
        // Another day draws the links drawn last, under a key of their own, until its own land.
        let standIn = try #require(links("d2", b))
        #expect(standIn.key != linkKey(day: "d1", covers: a) && standIn.key != linkKey(day: "d2", covers: b))
        await shown.connectorsLanded()
        #expect(links("d2", b)?.key == linkKey(day: "d2", covers: b))
        // Back on the first day its links are still there.
        #expect(links("d1", a)?.key == linkKey(day: "d1", covers: a))
        #expect(builds == 2)
        // A neighbouring day made ahead is there when it is asked for.
        let c = [try cover(2, from: 3, to: 4)]
        shown.prefetchConnectors(key: linkKey(day: "d3", covers: c), generation: 1) { builds += 1; return { [] } }
        await shown.connectorsLanded()
        #expect(links("d3", c)?.key == linkKey(day: "d3", covers: c))
        #expect(builds == 3)
    }

    @Test func linksAMapWaitsForAreNeverLetGoForOthersAskedLater() async throws {
        let shown = RecallMapPresentation()
        var builds: [String: Int] = [:]
        func ask(_ key: String, family: String) -> (key: String, lines: [RecallConnector])? {
            shown.connectors(key: key, family: family, generation: 1) { builds[key, default: 0] += 1; return { [] } }
        }
        // The day map waits for its links; its neighbours are made ahead; then the whole-trip map and another
        // ask of the day map come while all of them run.
        #expect(ask("day", family: "day") == nil)
        shown.prefetchConnectors(key: "before", generation: 1) { builds["before", default: 0] += 1; return { [] } }
        shown.prefetchConnectors(key: "after", generation: 1) { builds["after", default: 0] += 1; return { [] } }
        _ = ask("all", family: "all")
        _ = ask("day again", family: "day")
        await shown.connectorsLanded()
        // Every link set a map waits for lands, each made once: none is left for a map to ask again.
        #expect(ask("day", family: "day")?.key == "day")
        #expect(ask("all", family: "all")?.key == "all")
        #expect(ask("day again", family: "day")?.key == "day again")
        #expect(builds["day"] == 1 && builds["all"] == 1 && builds["day again"] == 1)
    }

    @Test func theEstimateKeysNameThePhotosAndTrackAndNothingElse() throws {
        let revision = UUID(), id = UUID(), source = UUID(), time = Date(timeIntervalSince1970: 1_800_000_000)
        let photos = [TripPhotoMoment(photoID: id, time: time, coordinate: try GeoCoordinate(latitude: 1, longitude: 1), locationBasis: .embedded,
            clockRevisionID: nil, locationRevisionID: nil)]
        func record(_ minute: Double, _ longitude: Double, id: UUID = UUID(), origin: TrackObservation.Origin = .recordedTrack) throws -> TrackObservation {
            TrackObservation(sourceID: source, segmentID: "s", timestamp: time + minute * 60, coordinate: try GeoCoordinate(latitude: 1, longitude: longitude),
                accuracyMeters: 5, origin: origin, sourcePath: "track", id: id)
        }
        let ids = (0..<3).map { _ in UUID() }
        let track = [try record(0, 1, id: ids[0]), try record(5, 1.01, id: ids[1]), try record(10, 1.02, id: ids[2])]
        let trusted: Set<UUID> = [id], away: Set<UUID> = []
        func keys(photos: [TripPhotoMoment] = photos, track: [TrackObservation] = track, trusted: Set<UUID> = trusted, lines: Int = 7,
                  modes: PhotoFixFusion.FlightModes = .init()) -> [String] {
            let signature = RecallMapPresentation.photoSignature(photos, revision: revision, recorded: photos.count)
            let placed = RecallMapKeys.placedEstimates(photos: signature, trusted: trusted, away: away, moves: 0, lines: lines, modes: modes)
            return [RecallMapKeys.placements(photos: signature, trusted: trusted, away: away, modes: modes),
                    RecallMapKeys.estimates(photos: signature, trusted: trusted, away: away, modes: modes), placed,
                    RecallMapKeys.connectorPoints(photos: signature, moves: 0, trusted: trusted, confirmed: [], placed: placed, away: away,
                        track: RecallMapKeys.trackSignature(track))]
        }
        let base = keys()
        // A new map generation for bus names, landmarks, airports or Apple's lines: none of them is
        // an input, the same photos and track give the same keys, and the estimates are kept.
        #expect(keys() == base)
        // A photo record that is no track (a photo's own reading) does not shape the links either.
        #expect(keys(track: track + [try record(7, 5, origin: .photoGPS)]) == base)
        // The lines the estimates stand on (saved routes, train rides) are an input of the placed ones only.
        let otherLines = keys(lines: 8)
        #expect(otherLines[0] == base[0] && otherLines[1] == base[1] && otherLines[2] != base[2] && otherLines[3] != base[3])
        // The flights the photos put in the air follow (cabin photos, in-flight screens, tickets) arrive after the
        // map is first drawn: the points the links pass through, which leave out the photos on a flight's line, are
        // made again for them, never kept from before they came.
        var withCabin = PhotoFixFusion.FlightModes(); withCabin.cabin = [id]
        #expect(zip(keys(modes: withCabin), base).allSatisfy { $0 != $1 })
        var withLanding = PhotoFixFusion.FlightModes(); withLanding.landings = [time]
        #expect(keys(modes: withLanding)[3] != base[3])
        // A photo moved, another trusted set, or a track record corrected in the middle with the same
        // count and last time: every key that reads it changes.
        let moved = [TripPhotoMoment(photoID: id, time: time, coordinate: try GeoCoordinate(latitude: 1, longitude: 1.5), locationBasis: .embedded,
            clockRevisionID: nil, locationRevisionID: nil)]
        #expect(zip(keys(photos: moved), base).allSatisfy { $0 != $1 })
        #expect(zip(keys(trusted: []), base).allSatisfy { $0 != $1 })
        let corrected = [track[0], try record(5, 1.015, id: ids[1]), track[2]]
        let afterCorrection = keys(track: corrected)
        #expect(Array(afterCorrection.prefix(3)) == Array(base.prefix(3)) && afterCorrection[3] != base[3])
        let replaced = [track[0], try record(5, 1.01), track[2]]
        #expect(keys(track: replaced)[3] != base[3])
    }

    @Test func aChangeOfTheMapsOtherDataKeepsThePhotoEstimates() throws {
        let shown = RecallMapPresentation()
        let photos = [TripPhotoMoment(photoID: UUID(), time: Date(timeIntervalSince1970: 1_800_000_000), coordinate: try GeoCoordinate(latitude: 1, longitude: 1),
            locationBasis: .embedded, clockRevisionID: nil, locationRevisionID: nil)]
        let revision = UUID()
        var placements = 0, values = 0
        for generation in UInt64(1)...3 {
            // A new generation: train rides, bus names or landmarks arrived; the photos did not change.
            let key = RecallMapKeys.placements(photos: RecallMapPresentation.photoSignature(photos, revision: revision, recorded: 1), trusted: [], away: [])
            _ = shown.estimates(key: key, generation: generation) { placements += 1; return 1 }
            _ = shown.cached("layers:day", generation: generation) { values += 1; return 1 }
        }
        #expect(placements == 1)
        #expect(values == 3)
    }

    @Test func steppingThroughDaysKeepsTheWholeTripsValues() {
        let shown = RecallMapPresentation()
        var tripWide = 0
        // About ten values per day map, of which one is the whole trip's.
        for day in 0..<12 {
            _ = shown.cached("estimate-lines:trip", generation: 1) { tripWide += 1; return 0 }
            for key in 0..<9 { _ = shown.cached("day:\(day):\(key)", generation: 1) { 0 } }
        }
        #expect(tripWide == 1)
    }

    @Test func aCacheLetsGoOfTheValueReadLongestAgo() {
        var cache = RecallMapCache<Int>(capacity: 2)
        cache.insert(1, for: "a"); cache.insert(2, for: "b")
        #expect(cache.value("a") == 1)
        cache.insert(3, for: "c")
        #expect(cache.contains("a") && cache.contains("c") && !cache.contains("b"))
        #expect(cache.count == 2)
    }

    @Test func thePhotoSignatureFollowsWhatTheEstimatesAreMadeFrom() throws {
        let revision = UUID(), id = UUID(), time = Date(timeIntervalSince1970: 1_800_000_000)
        func photo(_ longitude: Double) throws -> TripPhotoMoment {
            TripPhotoMoment(photoID: id, time: time, coordinate: try GeoCoordinate(latitude: 1, longitude: longitude), locationBasis: .embedded,
                clockRevisionID: nil, locationRevisionID: nil)
        }
        let a = RecallMapPresentation.photoSignature([try photo(1)], revision: revision, recorded: 1)
        #expect(a == RecallMapPresentation.photoSignature([try photo(1)], revision: revision, recorded: 1))
        #expect(a != RecallMapPresentation.photoSignature([try photo(1.001)], revision: revision, recorded: 1))
        #expect(a != RecallMapPresentation.photoSignature([try photo(1)], revision: UUID(), recorded: 1))
    }

    /// Not a timing check: prints how many points a dense day line hands MapKit at three zooms,
    /// before (every point) and after (simplified and cut), and how long the cut takes.
    @Test func denseDayLineVertexCounts() throws {
        let line = road(10_000, kilometres: 300)
        var report: [String] = []
        for (label, span) in [("whole day", 3.0), ("town", 0.3), ("street", 0.03)] {
            let shown = presentation(showing: MKCoordinateRegion(center: .init(latitude: line[3_333].latitude, longitude: line[3_333].longitude),
                span: .init(latitudeDelta: span * 0.75, longitudeDelta: span)))
            let tolerance = RecallLineSimplifier.dayTolerance(step: shown.projection?.step)
            let began = Date()
            let points = shown.mapLine(key: "road:\(label)", geometry: line, generation: 1, tolerance: tolerance)
            let parts = shown.clippedLine(id: "route:\(label)", points: points)
            let elapsed = Date().timeIntervalSince(began) * 1_000
            let drawn = parts.reduce(0) { $0 + $1.count }
            report.append("\(label): \(line.count) -> \(drawn) points in \(parts.count) part(s), tolerance \(Int(tolerance)) m, \(String(format: "%.1f", elapsed)) ms")
            #expect(drawn <= line.count)
        }
        print("RecallMapSpeed " + report.joined(separator: "; "))
    }

    /// Where the trip's link points were made, and how often.
    private final class Made: @unchecked Sendable {
        private let lock = NSLock()
        private var runs = 0, onMain = false
        func record() { lock.lock(); runs += 1; if Thread.isMainThread { onMain = true }; lock.unlock() }
        var snapshot: (runs: Int, onMain: Bool) { lock.lock(); defer { lock.unlock() }; return (runs, onMain) }
    }

    /// The wiring the map uses (`RecallSharedWork.tripPoints` handed to `RecallDayLinks.work`): building them
    /// on the main actor makes none of the trip's points. They are made when a day's links run away from it, once
    /// for every day made at the same time, and the work is let go once made.
    @Test func theTripsLinkPointsAreMadeInsideTheDaysLinkWorkOnceAndAwayFromTheMainActor() async throws {
        let shown = RecallMapPresentation()
        let made = Made()
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        let here = try GeoCoordinate(latitude: 10, longitude: 20)
        let point = RecallConnectorBuilder.Point(time: at, coordinate: here)
        let build = { @Sendable (_: [RecallTripPoints.Photo], _: [PhotoFixFusion.Fix], _: [RecallConnectorBuilder.Point],
            _: [RecallConnectorBuilder.TrackSample]) -> [RecallConnectorBuilder.Point] in made.record(); return [point] }
        // The map's own cache hands every day the one work built first.
        let first = shown.estimates(key: "points", generation: 1) { RecallSharedWork<[RecallConnectorBuilder.Point]>.tripPoints(photos: [], fixes: [], stops: [], track: [], make: build) }
        let second = shown.estimates(key: "points", generation: 1) { RecallSharedWork<[RecallConnectorBuilder.Point]>.tripPoints(photos: [], fixes: [], stops: [], track: [], make: build) }
        #expect(first === second)
        for day in ["d1", "d2"] {
            _ = shown.connectors(key: day, family: "f", generation: 1) {
                RecallDayLinks.work(points: first, flights: [], unconfirmed: [], covers: [], infersFlights: true, grounded: [], airports: nil, days: [], photoTimes: [])
            }
        }
        // Built and handed over on the main actor: not a point made yet.
        #expect(made.snapshot.runs == 0)
        await shown.connectorsLanded()
        #expect(made.snapshot.runs == 1)
        #expect(!made.snapshot.onMain)
        #expect(first.result() == [point])
        #expect(made.snapshot.runs == 1)
    }

    @Test func linkPointsDropAPhotoWhoseReadingWasSetAsideUnlessOwnerOrMapPlacedIt() throws {
        let time = Date(timeIntervalSince1970: 1_800_000_000)
        func point(_ minute: Double, _ longitude: Double) throws -> GeoCoordinate { try GeoCoordinate(latitude: 1, longitude: longitude) }
        let ids = (0..<4).map { _ in UUID() }
        let rough = PhotoFixFusion.coarseAccuracyMeters + 1
        let photos = [
            RecallTripPoints.Photo(id: ids[0], time: time, coordinate: try point(0, 1.000), pinned: false, estimated: false),
            RecallTripPoints.Photo(id: ids[1], time: time + 60, coordinate: try point(1, 1.001), pinned: false, estimated: false),
            RecallTripPoints.Photo(id: ids[2], time: time + 120, coordinate: try point(2, 1.002), pinned: true, estimated: false),
            RecallTripPoints.Photo(id: ids[3], time: time + 180, coordinate: try point(3, 1.003), pinned: false, estimated: true)]
        let fixes = photos.enumerated().map { index, photo in
            PhotoFixFusion.Fix(id: photo.id, time: photo.time, coordinate: photo.coordinate, camera: "a", accuracyMeters: index == 0 ? nil : rough)
        }
        let kept = RecallTripPoints.make(photos: photos, fixes: fixes, stops: [], track: [])
        // The first reading stands; the rough guess of photo 1 is set aside; the owner's and the map's own placement stay.
        #expect(kept.map(\.time) == [photos[0].time, photos[2].time, photos[3].time])
        #expect(kept.map(\.pinned) == [false, true, false])
        let stop = RecallConnectorBuilder.Point(time: time + 30, coordinate: try point(0, 1.0005), pinned: true)
        #expect(RecallTripPoints.make(photos: photos, fixes: fixes, stops: [stop], track: []).count == 4)
    }

    @Test func manyMapLinesAreTheSameOnOneWorkerAndOnFourAsOneAtATime() throws {
        func lines(_ shift: Double) throws -> [(key: String, geometry: [GeoCoordinate])] {
            try (0..<60).map { index in
                // Every fourth line moves when `shift` changes; every seventh is a straight line that
                // simplifies to its two ends whatever it holds.
                let moved = index % 4 == 0 ? shift : 0
                let geometry = try (0..<(40 + index * 7)).map { step in
                    try GeoCoordinate(latitude: 10 + Double(index) * 0.01 + (index % 7 == 0 ? 0 : sin(Double(step) * 0.3 + moved) * 0.002),
                                      longitude: 20 + Double(step) * 0.0005)
                }
                return ("line:\(index)", geometry)
            }
        }
        let one = RecallMapPresentation(), four = RecallMapPresentation(), plain = RecallMapPresentation()
        // Two generations, the second with some lines changed, at two tolerances: kept lines, lines
        // kept from the generation before, lines made anew and lines of the same shown shape.
        for (generation, shift, tolerance) in [(UInt64(1), 0.0, 0.0), (1, 0, 30), (2, 0.7, 30), (2, 0.7, 0), (3, 0.7, 30)] {
            let batch = try lines(shift)
            let a = one.mapLines(batch, generation: generation, tolerance: tolerance, width: 1)
            let b = four.mapLines(batch, generation: generation, tolerance: tolerance, width: 4, minimum: 2)
            let c = batch.map { plain.mapLine(key: $0.key, geometry: $0.geometry, generation: generation, tolerance: tolerance) }
            #expect(a.count == batch.count)
            #expect(zip(a, b).allSatisfy { RecallMapLineContent.same($0, $1) } && zip(a, c).allSatisfy { RecallMapLineContent.same($0, $1) })
            // A redraw within the generation hands over the very same arrays.
            let again = four.mapLines(batch, generation: generation, tolerance: tolerance, width: 4, minimum: 2)
            #expect(zip(again, b).allSatisfy { a, b in a.withUnsafeBufferPointer { a in b.withUnsafeBufferPointer { a.baseAddress == $0.baseAddress } } })
        }
    }

    @Test func manyClippedLinesAreTheSameOnOneWorkerAndOnFourAsOneAtATime() throws {
        let line = road(4_000, kilometres: 300)
        let center = CLLocationCoordinate2D(latitude: line[1_333].latitude, longitude: line[1_333].longitude)
        let near = MKCoordinateRegion(center: center, span: .init(latitudeDelta: 0.03, longitudeDelta: 0.04))
        let far = MKCoordinateRegion(center: center, span: .init(latitudeDelta: 3, longitudeDelta: 4))
        // Forty lines along the road, each a stretch of it, some of them repeated as the same array.
        let stretches = (0..<40).map { index -> [CLLocationCoordinate2D] in
            RecallMapPresentation.mapLine(Array(line[(index * 80)..<min(line.count, index * 80 + 900)]))
        }
        let one = presentation(showing: near), four = presentation(showing: near), plain = presentation(showing: near)
        func same(_ a: [[[CLLocationCoordinate2D]]], _ b: [[[CLLocationCoordinate2D]]]) -> Bool {
            a.count == b.count && zip(a, b).allSatisfy { $0.count == $1.count && zip($0, $1).allSatisfy { RecallMapLineContent.same($0, $1) } }
        }
        for (round, region) in [near, near, far, near].enumerated() {
            for shown in [one, four, plain] { _ = presentation(showing: region, in: shown) }
            // The third round hands a few lines over with changed points.
            let lines = stretches.enumerated().map { index, points in
                (id: "route:\(index)", points: round == 3 && index % 5 == 0 ? Array(points.dropFirst()) : points)
            }
            let a = one.clippedLines(lines, width: 1)
            let b = four.clippedLines(lines, width: 4, minimum: 2)
            let c = lines.map { plain.clippedLine(id: $0.id, points: $0.points) }
            #expect(same(a, b) && same(a, c))
            #expect(round == 2 || zip(a, lines).contains { cut, line in cut.reduce(0) { $0 + $1.count } < line.points.count })
        }
    }
}
