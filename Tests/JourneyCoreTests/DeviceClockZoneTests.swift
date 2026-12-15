import Foundation
import Testing
@testable import JourneyCore

/// Each device's clock zone, read from synthetic photos. Places are 15° bands of longitude, each
/// its own fixed-offset zone, so no real place or zone border is involved.
struct DeviceClockZoneTests {
    static let hour = 3600.0
    /// 2027-01-15 00:00 UTC.
    static let base = 1_800_000_000.0

    static func bands(_ point: GeoCoordinate) -> [String] {
        [DeviceClockZones.fixedZoneID(offset: Int((point.longitude / 15).rounded()) * 3600)]
    }

    /// A photo taken at `utc` hours after `base`, on a clock `clock` hours east of UTC.
    static func photo(_ device: String?, utc: Double, clock: Double, embedded: Bool = false, gps: Double? = nil,
                      at longitude: Double? = nil, latitude: Double? = nil, decides: Bool = true) throws -> DeviceClockZones.Photo {
        // A phone's fixes differ a little from photo to photo; one repeated exactly is a stale fix.
        let latitude = latitude ?? 10 + utc * 0.0001
        return DeviceClockZones.Photo(id: UUID(), device: device, order: String(format: "%08.3f", utc), wall: base + (utc + clock) * hour,
            fixedOffset: embedded ? Int(clock * hour) : nil, gpsUTC: gps.map { base + $0 * hour },
            position: try longitude.map { try GeoCoordinate(latitude: latitude, longitude: $0) }, errorMeters: nil,
            decides: decides && !embedded)
    }

    /// A phone with no offsets flies twice: its clock keeps the zone it left from until it is reset on
    /// the ground. Photos in the air sit between photos whose GPS times settle the zones, and only a
    /// gap of more hours than the zones differ lets the clock move east between two photos.
    @Test func inFlightPhotosKeepTheZoneTheClockLeftWith() throws {
        let phone = "Phone"
        let departure = try [8, 9, 10].map { try Self.photo(phone, utc: $0, clock: -2, gps: $0, at: -30) }
        let firstFlight = try [11.5, 12, 13].map { try Self.photo(phone, utc: $0, clock: -2) }
        let stopover = try [15.5, 16].map { try Self.photo(phone, utc: $0, clock: 1, gps: $0, at: 15) }
        // One photo in the air still carries where the first flight left, its GPS time seven hours old.
        let stale = try Self.photo(phone, utc: 20, clock: 1, gps: 20 - 7.2, at: -30)
        let secondFlight = try [18, 22].map { try Self.photo(phone, utc: $0, clock: 1) } + [stale]
        let arrival = try [26.5, 27].map { try Self.photo(phone, utc: $0, clock: 6, gps: $0, at: 90) }
        let all = departure + firstFlight + stopover + secondFlight + arrival
        let decisions = DeviceClockZones.decide(photos: all, tracks: [], tripZoneID: "Etc/GMT+3", placeZones: Self.bands)
        #expect(firstFlight.allSatisfy { decisions[$0.id]?.offset == -2 * 3600 })
        #expect(secondFlight.allSatisfy { decisions[$0.id]?.offset == 3600 })
        #expect(decisions[stale.id]?.evidence != .place)
        #expect(arrival.allSatisfy { decisions[$0.id]?.offset == 6 * 3600 && decisions[$0.id]?.evidence == .gpsTime })
        #expect(decisions[departure[0].id]?.zoneID == "Etc/GMT+2")
    }

    /// A camera with no offsets or GPS times stays on the zone it was set to at home, which is neither
    /// the trip's zone nor any other photo's. It is not assumed to follow where it is: its positions
    /// stand where the phone stood only at the moments its home zone gives, which makes that zone one
    /// to read and chooses it over the trip's and over the zone of where it was.
    @Test(arguments: ["Etc/GMT", "Etc/GMT-1", "Etc/GMT-9"])
    func aCameraOnHomeTimeIsReadByTheRouteItsPositionsFollow(tripZoneID: String) throws {
        // The phone writes offsets and moves north at 30 m/s within one band.
        let phone = try stride(from: 0.0, through: 12, by: 1.0 / 6).map {
            try Self.photo("Phone", utc: $0, clock: 2, embedded: true, at: 30, latitude: 10 + $0 * 0.97)
        }
        let camera = try stride(from: 0.5, through: 11.5, by: 0.5).map {
            try Self.photo("Camera", utc: $0, clock: 9, at: 30, latitude: 10 + $0 * 0.97)
        }
        let decisions = DeviceClockZones.decide(photos: phone + camera, tracks: [], tripZoneID: tripZoneID, placeZones: Self.bands)
        #expect(camera.allSatisfy { decisions[$0.id]?.offset == 9 * 3600 })
        // At UTC+2 two photos fall an hour or two after the phone's last, where a flight could reach
        // them; with only UTC+2 and UTC+9 to choose from the camera's other photos hold them. Any
        // other trip zone is ruled out by the route for them too.
        let routed = camera.filter { decisions[$0.id]?.evidence == .route }.count
        #expect(routed == (tripZoneID == "Etc/GMT-9" ? camera.count - 2 : camera.count))
        #expect(camera.allSatisfy { [.route, .device].contains(decisions[$0.id]?.evidence) })
        // Nothing is decided for photos that carry their own offset.
        #expect(phone.allSatisfy { decisions[$0.id] == nil })
    }

    /// A phone whose GPS-timed photos match where they were taken follows the network, so the zone of
    /// a fresh position sets its clock; one fix repeated over twenty minutes does not.
    @Test func aPhoneThatFollowsThePlaceIsReadByWhereItIs() throws {
        let phone = "Phone"
        let timed = try [1, 2, 3].map { try Self.photo(phone, utc: $0, clock: 1, gps: $0, at: 15) }
        // Later that day the phone is one band east, with positions but no GPS times.
        let east = try [9, 10, 11].map { try Self.photo(phone, utc: $0, clock: 2, at: 30) }
        // Earlier, three photos repeat one fix from two bands west for twenty minutes.
        let repeated = try [4, 4.15, 4.33].map { try Self.photo(phone, utc: $0, clock: 1, at: -15, latitude: 10) }
        let decisions = DeviceClockZones.decide(photos: timed + repeated + east, tracks: [], tripZoneID: "Etc/GMT", placeZones: Self.bands)
        #expect(east.allSatisfy { decisions[$0.id]?.offset == 2 * 3600 && decisions[$0.id]?.evidence == .place })
        #expect(repeated.allSatisfy { decisions[$0.id]?.offset == 3600 })
    }

    /// A photo with no camera and no position of its own is read at the zone of where the traveller
    /// was at the moment that zone gives, not by any other camera's wall clock.
    @Test func aPhotoWithoutACameraIsReadWhereTheTravellerWas() throws {
        let phone = try stride(from: 0.0, through: 10, by: 1).map { try Self.photo("Phone", utc: $0, clock: -3, embedded: true, at: -45) }
        let saved = try Self.photo(nil, utc: 5.2, clock: -3)
        let decisions = DeviceClockZones.decide(photos: phone + [saved], tracks: [], tripZoneID: "Etc/GMT-9", placeZones: Self.bands)
        #expect(decisions[saved.id]?.offset == -3 * 3600)
        #expect(decisions[saved.id]?.evidence == .route)
    }

    /// With no evidence at all the trip's own zone is the reading, and says so.
    @Test func withoutEvidenceTheTripZoneDecides() throws {
        let camera = try [1, 2, 3].map { try Self.photo("Camera", utc: $0, clock: 9) }
        let decisions = DeviceClockZones.decide(photos: camera, tracks: [], tripZoneID: "Etc/GMT-9", placeZones: Self.bands)
        #expect(camera.allSatisfy { decisions[$0.id] == .init(zoneID: "Etc/GMT-9", offset: 9 * 3600, evidence: .tripZone) })
    }

    /// A clock set back two hours on landing: the photos after it show the same hours as those before,
    /// and in the clock's order the two sides overlap. File names are no better order (they are often
    /// renumbered), so the overlap is read as it stands, and a photo's own GPS time still settles it.
    @Test func aClockSetBackKeepsEveryGPSTimedPhotoOnItsOwnZone() throws {
        let before = try stride(from: 0.0, to: 4, by: 1.0 / 6).enumerated().map { index, utc in
            try Self.photo("Camera", utc: utc, clock: 2, gps: index % 6 == 0 ? utc : nil, at: 30) }
        let after = try stride(from: 4.0, to: 8, by: 1.0 / 6).enumerated().map { index, utc in
            try Self.photo("Camera", utc: utc, clock: 0, gps: index % 6 == 0 ? utc : nil, at: 0) }
        let decisions = DeviceClockZones.decide(photos: before + after, tracks: [], tripZoneID: "Etc/GMT-9", placeZones: Self.bands)
        #expect(before.filter { $0.gpsUTC != nil }.allSatisfy { decisions[$0.id] == .init(zoneID: "Etc/GMT-2", offset: 7200, evidence: .gpsTime) })
        #expect(after.filter { $0.gpsUTC != nil }.allSatisfy { decisions[$0.id] == .init(zoneID: "Etc/GMT", offset: 0, evidence: .gpsTime) })
        // Outside the two overlapping hours each side keeps its zone.
        #expect(before.filter { $0.wall < Self.base + 4 * Self.hour }.allSatisfy { decisions[$0.id]?.offset == 7200 })
        #expect(after.filter { $0.wall >= Self.base + 6 * Self.hour }.allSatisfy { decisions[$0.id]?.offset == 0 })
    }

    /// Photos named and timed in a folder, a quarter hour apart from 09:00 on 2027-07-10 (wall clock).
    static func shots(_ names: [String], device: String = "Camera", from start: Int = 0) -> [DeviceClockZones.Photo] {
        let morning = 1_815_210_000.0
        return names.enumerated().map { index, name in
            DeviceClockZones.Photo(id: UUID(), device: device, order: name, wall: morning + Double(start + index) * 900,
                fixedOffset: nil, gpsUTC: nil, position: nil, errorMeters: nil, decides: true)
        }
    }

    /// A camera's file counter wraps inside one folder: the numbers after the wrap sort first, so the
    /// files run back once in time. That is not a clock set back, and nothing moves; nor do two people's
    /// photos from one camera model, sorted one person after the other.
    @Test func aFileCounterThatWrapsIsNotAClockSetBack() throws {
        let beforeWrap = Self.shots((9990...9999).map { "DCIM/IMG_\($0).JPG" })
        let afterWrap = Self.shots((1...30).map { String(format: "DCIM/IMG_%04d.JPG", $0) }, from: 10)
        let decisions = DeviceClockZones.decide(photos: beforeWrap + afterWrap, tracks: [], tripZoneID: "Etc/GMT-2", placeZones: Self.bands)
        #expect((beforeWrap + afterWrap).allSatisfy { decisions[$0.id] == .init(zoneID: "Etc/GMT-2", offset: 7200, evidence: .tripZone) })

        let first = Self.shots((1...20).map { String(format: "Day/A_%04d.JPG", $0) }, from: 12)
        let second = Self.shots((1...20).map { String(format: "Day/B_%04d.JPG", $0) })
        let shared = DeviceClockZones.decide(photos: first + second, tracks: [], tripZoneID: "Etc/GMT-2", placeZones: Self.bands)
        #expect((first + second).allSatisfy { shared[$0.id]?.offset == 7200 })
    }

    /// With nothing but the trip's zone to go by, its own daylight-saving change is not a clock reset:
    /// the photos on each side are read by the zone's rules on their own day.
    @Test func theTripZonesDaylightSavingChangeIsNotAClockReset() throws {
        // 2027-03-26 and 2027-03-29: the zone changes from UTC+1 to UTC+2 between them, on 2027-03-28.
        let friday = 1_806_051_600.0, monday = friday + 3 * 86_400
        func photos(_ count: Int, from start: Double) -> [DeviceClockZones.Photo] {
            (0..<count).map { DeviceClockZones.Photo(id: UUID(), device: "Camera", order: String(format: "%.0f", start + Double($0) * 60),
                wall: start + Double($0) * 60, fixedOffset: nil, gpsUTC: nil, position: nil, errorMeters: nil, decides: true) }
        }
        let before = photos(100, from: friday), after = photos(200, from: monday)
        let decisions = DeviceClockZones.decide(photos: before + after, tracks: [], tripZoneID: "Europe/Paris", placeZones: Self.bands)
        #expect(before.allSatisfy { decisions[$0.id] == .init(zoneID: "Europe/Paris", offset: 3600, evidence: .tripZone) })
        #expect(after.allSatisfy { decisions[$0.id] == .init(zoneID: "Europe/Paris", offset: 7200, evidence: .tripZone) })
    }

    /// Two points a few metres apart, one on a zone border and one just inside it, each get their own
    /// zones: a lookup made for one point is not reused for its neighbour, whichever comes first.
    @Test func eachPositionIsLookedUpOnItsOwn() throws {
        let border = try GeoCoordinate(latitude: 10.0001, longitude: 20.0001)
        @Sendable func zones(_ point: GeoCoordinate) -> [String] {
            point.latitude == border.latitude && point.longitude == border.longitude ? ["Etc/GMT-1", "Etc/GMT-2"] : ["Etc/GMT-1"]
        }
        func shot(_ minute: Double, _ latitude: Double, longitude: Double = 20.0001, offset: Int?) throws -> DeviceClockZones.Photo {
            DeviceClockZones.Photo(id: UUID(), device: "Phone", order: String(format: "%04.0f", minute), wall: Self.base + minute * 60,
                fixedOffset: offset, gpsUTC: nil, position: try GeoCoordinate(latitude: latitude, longitude: longitude),
                errorMeters: nil, decides: offset == nil)
        }
        // The phone's offsets match where it was, at the border first and then a few blocks away.
        let known = try [shot(0, 10.0001, offset: 3600)] + [1.0, 2, 3].map { try shot($0, 10.01 + $0 / 1000, offset: 3600) }
        // Then a photo of its own with no offset, 20 m from the first, inside the zone.
        let inside = try shot(10, 10.0003, offset: nil)
        let decisions = DeviceClockZones.decide(photos: known + [inside], tracks: [], tripZoneID: "Etc/GMT-2", placeZones: zones)
        #expect(decisions[inside.id] == .init(zoneID: "Etc/GMT-1", offset: 3600, evidence: .place))
    }

    /// A trip of several days with more positions than are asked in turn: the zones of its days and
    /// points asked side by side decide every photo as asking them one at a time does.
    @Test func zonesAskedSideBySideDecideAsAskedInTurn() throws {
        // A phone whose GPS times settle its zone over four days, moving east into the next band on the third.
        let phone = try stride(from: 0.0, through: 96, by: 1).map { utc in
            try Self.photo("Phone", utc: utc, clock: utc < 48 ? 2 : 3, gps: utc.truncatingRemainder(dividingBy: 3) == 0 ? utc : nil,
                           at: utc < 48 ? 30 : 45, latitude: 10 + utc * 0.3)
        }
        // A camera left on home time, its positions where the phone stood.
        let camera = try stride(from: 0.5, through: 95.5, by: 2).map { utc in
            try Self.photo("Camera", utc: utc, clock: 9, at: utc < 48 ? 30 : 45, latitude: 10 + utc * 0.3)
        }
        let tracks = try stride(from: 0.25, through: 96, by: 0.5).map { utc in
            DeviceClockZones.Track(time: Self.base + utc * Self.hour,
                                   position: try GeoCoordinate(latitude: 10 + utc * 0.3, longitude: utc < 48 ? 30 : 45))
        }
        #expect(Set(phone.compactMap(\.position).map(\.latitude)).count >= DeviceClockZones.parallelZonePoints)
        let all = phone + camera
        let plain = DeviceClockZones.decide(photos: all, tracks: tracks, tripZoneID: "Etc/GMT", placeZones: Self.bands, width: 1)
        let sideBySide = DeviceClockZones.decide(photos: all, tracks: tracks, tripZoneID: "Etc/GMT", placeZones: Self.bands, width: 8)
        #expect(!plain.isEmpty)
        #expect(sideBySide == plain)
        #expect(camera.allSatisfy { plain[$0.id] != nil })
    }

    /// A camera on home time over two days, beside a phone that writes its offsets and has no GPS
    /// times: the days its photos stand where the phone stood are asked side by side, and it is read
    /// on its home zone as when they are asked in turn.
    @Test func homeClockVisitsAskedSideBySideDecideAsAskedInTurn() throws {
        let phone = try stride(from: 0.0, through: 48, by: 1.0 / 3).map {
            try Self.photo("Phone", utc: $0, clock: 2, embedded: true, at: 30, latitude: 10 + $0 * 0.97)
        }
        let camera = try stride(from: 0.5, through: 47.5, by: 0.5).map {
            try Self.photo("Camera", utc: $0, clock: 9, at: 30, latitude: 10 + $0 * 0.97)
        }
        #expect(phone.count >= DeviceClockZones.parallelZonePoints)
        let plain = DeviceClockZones.decide(photos: phone + camera, tracks: [], tripZoneID: "Etc/GMT", placeZones: Self.bands, width: 1)
        let sideBySide = DeviceClockZones.decide(photos: phone + camera, tracks: [], tripZoneID: "Etc/GMT", placeZones: Self.bands, width: 8)
        #expect(sideBySide == plain)
        #expect(camera.filter { plain[$0.id]?.offset == 9 * 3600 }.count > camera.count * 9 / 10)
    }

    /// A long recording from several sources, with points of other trips, photo positions, poor fixes
    /// and times outside the trip among them: sorted out in parts side by side, the same positions
    /// are kept, one per source per five minutes, in the same order as one pass keeps them.
    @Test func trackPositionsSortedOutInPartsMatchOnePass() throws {
        let ours = [UUID(), UUID()], other = UUID()
        let start = Date(timeIntervalSince1970: Self.base), end = start.addingTimeInterval(3 * 86_400)
        let origins: [TrackObservation.Origin] = [.recordedTrack, .reportedLocation, .photoGPS, .timelineDerived]
        let points = try (0..<40_000).map { index in
            let seconds = Double(index) * 13 - 2 * 86_400
            return TrackObservation(sourceID: index % 11 == 0 ? other : ours[index % 2], segmentID: "s",
                timestamp: start.addingTimeInterval(seconds),
                coordinate: try GeoCoordinate(latitude: 10 + Double(index) * 0.0001, longitude: 30),
                accuracyMeters: index % 17 == 0 ? 50_000 : (index % 3 == 0 ? nil : 20), origin: origins[index % 7 == 0 ? (index / 7) % 4 : 0],
                sourcePath: "p\(index)")
        }
        #expect(Database.decodingParts(points.count, perPart: 2048).count > 1)
        let plain = LibrarySession.clockZoneTracks(points, sources: Set(ours), start: start, end: end, width: 1)
        let inParts = LibrarySession.clockZoneTracks(points, sources: Set(ours), start: start, end: end, width: 8)
        #expect(plain.count > 100)
        #expect(inParts.map(\.time) == plain.map(\.time))
        #expect(inParts.map(\.position) == plain.map(\.position))
    }
}

/// Patterns that are easy to get wrong, built from synthetic photos: a phone without GPS
/// on most of its photos, files numbered out of the clock's order, runs with no evidence between two
/// zones, readings given before, a border where the clock flips, and photos without a camera.
struct DeviceClockZoneRunTests {
    static let hour = DeviceClockZoneTests.hour, base = DeviceClockZoneTests.base

    /// A photo at `wall` hours after `base` on the device's clock: with a GPS time and a position in the
    /// band of `zone` (hours east of UTC) when given, otherwise with no evidence of its own.
    static func shot(_ device: String?, wall: Double, zone: Double? = nil, previous: Double? = nil,
                     order: String? = nil) throws -> DeviceClockZones.Photo {
        DeviceClockZones.Photo(id: UUID(), device: device, order: order ?? String(format: "%09.4f", wall), wall: base + wall * hour,
            fixedOffset: nil, gpsUTC: zone.map { base + (wall - $0) * hour },
            position: try zone.map { try GeoCoordinate(latitude: 10 + wall * 0.0001, longitude: $0 * 15) }, errorMeters: nil,
            decides: true, previousOffset: previous.map { Int($0 * hour) })
    }
    static func offsets(_ photos: [DeviceClockZones.Photo], _ decisions: [UUID: DeviceClockZones.Decision]) -> [Double?] {
        photos.map { decisions[$0.id].map { Double($0.offset) / hour } }
    }
    static func again(_ photos: [DeviceClockZones.Photo], _ decisions: [UUID: DeviceClockZones.Decision]) -> [DeviceClockZones.Photo] {
        photos.map { DeviceClockZones.Photo(id: $0.id, device: $0.device, order: $0.order, wall: $0.wall, fixedOffset: $0.fixedOffset,
            gpsUTC: $0.gpsUTC, position: $0.position, errorMeters: $0.errorMeters, decides: $0.decides, previousOffset: decisions[$0.id]?.offset) }
    }

    /// A phone flies east to a stopover, spends three days there with a GPS time on one photo in eight and
    /// nothing on the rest, and flies home. Its files were renumbered so that the evening photos of
    /// each day come before the afternoon's: read in file order they ran backwards in UTC, and the
    /// rule moved them by many hours. In the clock's order every stopover photo stays at the
    /// stopover's zone, and no photo is read at a zone nothing in the trip shows.
    @Test func filesNumberedOutOfClockOrderDoNotMoveAPhonesPhotos() throws {
        var walls: [(wall: Double, zone: Double?)] = stride(from: 0.0, through: 2, by: 0.25).map { ($0, -5) }
        walls += stride(from: 3.0, through: 6, by: 0.25).map { ($0, nil) }
        let stopover = Array(stride(from: 14.5, through: 23.5, by: 0.25)) + Array(stride(from: 32.0, through: 47.5, by: 0.25))
            + Array(stride(from: 56.0, through: 71.5, by: 0.25))
        walls += stopover.enumerated().map { index, wall in (wall, index % 8 == 0 ? 0 : nil) }
        walls += stride(from: 74.0, through: 77, by: 0.25).map { ($0, nil) }
        walls += stride(from: 87.0, through: 88, by: 0.25).map { ($0, 8) }
        // Each evening's photos without GPS numbered just before the photo of 19:00.
        var files = walls.indices.map { $0 }
        for (evening, at) in [(22.0...23.5, 19.0), (46.0...47.5, 43.0), (70.0...71.5, 67.0)] {
            let moved = files.filter { evening.contains(walls[$0].wall) && walls[$0].zone == nil }
            files.removeAll { moved.contains($0) }
            files.insert(contentsOf: moved, at: files.firstIndex { walls[$0].wall == at }!)
        }
        let number = Dictionary(uniqueKeysWithValues: files.enumerated().map { ($1, $0) })
        let photos = try walls.indices.map { try Self.shot("Phone", wall: walls[$0].wall, zone: walls[$0].zone,
            order: String(format: "DCIM/%05d.jpg", number[$0]!)) }
        let decisions = DeviceClockZones.decide(photos: photos, tracks: [], tripZoneID: "Etc/GMT-8", placeZones: DeviceClockZoneTests.bands)
        let read = Self.offsets(photos, decisions)
        #expect(read.allSatisfy { [-5, 0, 8].contains($0) })
        #expect(photos.indices.filter { stopover.contains(walls[$0].wall) }.allSatisfy { read[$0] == 0 })
        // The flight out keeps the zone it left with; the flight home keeps the stopover's.
        #expect(photos.indices.filter { (3...6).contains(walls[$0].wall) }.allSatisfy { read[$0] == -5 })
        #expect(photos.indices.filter { (74...77).contains(walls[$0].wall) }.allSatisfy { read[$0] == 0 })
    }

    /// Photos with no evidence of their own between a zone and another: read for the first time, the
    /// clock changed in the longest gap between them, east or west.
    @Test func aRunWithoutEvidenceBetweenTwoZonesChangesInTheLongestGap() throws {
        for (from, to) in [(8.0, 9.0), (9.0, 8.0)] {
            let start = try [0, 0.25, 0.5, 0.75, 1.0].map { try Self.shot("Phone", wall: $0, zone: from) }
            // Gaps of 1.0 h, then 2.4 h, then 1.4 h and 0.5 h.
            let early = try [3.0, 3.1, 3.2, 4.2, 4.3].map { try Self.shot("Phone", wall: $0) }
            let late = try [6.7, 6.8, 8.2, 8.3, 8.8].map { try Self.shot("Phone", wall: $0) }
            let end = try [11.0, 11.25, 11.5, 11.75, 12.0].map { try Self.shot("Phone", wall: $0, zone: to) }
            let decisions = DeviceClockZones.decide(photos: start + early + late + end, tracks: [], tripZoneID: "Etc/GMT",
                placeZones: DeviceClockZoneTests.bands)
            #expect(Self.offsets(early, decisions).allSatisfy { $0 == from })
            #expect(Self.offsets(late, decisions).allSatisfy { $0 == to })
            // Next to the GPS-timed photos the route rules the other zone out; between them only the
            // phone's own clock holds the photos.
            #expect((early + late).allSatisfy { [.device, .route].contains(decisions[$0.id]?.evidence) })
            #expect([early[3], early[4], late[0], late[1]].allSatisfy { decisions[$0.id]?.evidence == .device })
        }
    }

    /// Readings given before stay unless evidence moves them. One put a clock's change east by an hour
    /// in a gap of nine minutes, which runs its photos 51 minutes backwards: the change moves to the
    /// nearest gap long enough, moving as few readings as it can, and two night photos read an hour
    /// off between readings of one zone go back to it. A second reading changes nothing.
    @Test func aReadingGivenBeforeStaysUnlessEvidenceMovesIt() throws {
        let start = try [0, 0.25, 0.5, 0.75, 1.0].map { try Self.shot("Phone", wall: $0, zone: 8) }
        let night = try [2.0, 2.1].map { try Self.shot("Phone", wall: $0, previous: 9) }
        let morning = try stride(from: 4.4, through: 7.0, by: 0.1).map { try Self.shot("Phone", wall: $0, previous: 8) }
        let midday = try stride(from: 7.15, through: 9.0, by: 0.1).map { try Self.shot("Phone", wall: $0, previous: 9) }
        let afternoon = try stride(from: 10.0, through: 12.0, by: 0.1).map { try Self.shot("Phone", wall: $0, previous: 9) }
        let end = try [14.0, 14.25, 14.5, 14.75, 15.0].map { try Self.shot("Phone", wall: $0, zone: 9) }
        let all = start + night + morning + midday + afternoon + end
        let decisions = DeviceClockZones.decide(photos: all, tracks: [], tripZoneID: "Etc/GMT", placeZones: DeviceClockZoneTests.bands)
        #expect(Self.offsets(night + morning + midday, decisions).allSatisfy { $0 == 8 })
        #expect(Self.offsets(afternoon, decisions).allSatisfy { $0 == 9 })
        let second = DeviceClockZones.decide(photos: Self.again(all, decisions), tracks: [], tripZoneID: "Etc/GMT",
            placeZones: DeviceClockZoneTests.bands)
        #expect(second == decisions)
        // Read for the first time, the same photos change in the longest gap, before the morning.
        let fresh = DeviceClockZones.decide(photos: Self.again(all, [:]), tracks: [], tripZoneID: "Etc/GMT",
            placeZones: DeviceClockZoneTests.bands)
        #expect(Self.offsets(night, fresh).allSatisfy { $0 == 8 })
        #expect(Self.offsets(morning + midday + afternoon, fresh).allSatisfy { $0 == 9 })
    }

    /// At a border a phone's clock flips between two zones from one photo to the next, each photo's
    /// GPS time saying which. A GPS time on a quarter hour is the photo's own: the photos seconds
    /// before and after it on the other zone do not outvote it.
    @Test func aGPSTimeOnAQuarterHourFixesThePhotosZone() throws {
        let seconds = 1.0 / 3600
        let before = try (0..<5).map { try Self.shot("Phone", wall: 10 + Double($0) * 6 * seconds, zone: 1) }
        let flipped = try Self.shot("Phone", wall: 10 + 33 * seconds, zone: 0)
        let after = try (0..<5).map { try Self.shot("Phone", wall: 10 + Double(36 + $0 * 6) * seconds, zone: 1) }
        let decisions = DeviceClockZones.decide(photos: before + [flipped] + after, tracks: [], tripZoneID: "Etc/GMT-9",
            placeZones: DeviceClockZoneTests.bands)
        #expect(decisions[flipped.id] == .init(zoneID: "Etc/GMT", offset: 0, evidence: .gpsTime))
        #expect((before + after).allSatisfy { decisions[$0.id]?.offset == 3600 })
    }

    /// A photo without a camera, and without a position: at the moment the trip's zone gives, the
    /// traveller was somewhere else; at the moment UTC+4 gives nothing is known, but the traveller's
    /// last photos before it were at UTC+4. That zone is read, whether or not it was read before, and
    /// not one the route contradicts.
    @Test func aPhotoWithoutACameraIsReadAtTheZoneTheTravellerWasLastIn() throws {
        let phone = try stride(from: 0.0, through: 3, by: 1.0 / 6).map {
            try DeviceClockZoneTests.photo("Phone", utc: $0, clock: 4, embedded: true, at: 60) }
        // Wall 12:00: under UTC+9 it is 03:00 UTC, when the phone was at UTC+4; under UTC+4 it is 08:00,
        // five hours after the phone's last photo.
        for previous in [4.0, 9, nil] {
            let saved = try Self.shot(nil, wall: 12, previous: previous)
            let decisions = DeviceClockZones.decide(photos: phone + [saved], tracks: [], tripZoneID: "Etc/GMT-9",
                placeZones: DeviceClockZoneTests.bands)
            #expect(decisions[saved.id] == .init(zoneID: "Etc/GMT-4", offset: 4 * 3600, evidence: .route))
        }
    }

    /// A photo without a camera, late in the evening, was read earlier at UTC+3 because a second
    /// device on the trip used that zone. At the moment UTC+3 gives, the traveller's photos
    /// were all at UTC−7; at the moment UTC−7 gives it was night and nothing is known, but the
    /// traveller was at UTC−7 that evening. The reading the route contradicts does not stay.
    @Test func aReadingTheRouteContradictsGivesWayToTheZoneTheTravellerWasIn() throws {
        // The traveller's phone, every ten minutes from 08:00 to 21:00 at UTC−7 (15:00 to 04:00 UTC).
        let phone = try stride(from: 15.0, through: 28, by: 1.0 / 6).map {
            try DeviceClockZoneTests.photo("Phone", utc: $0, clock: -7, embedded: true, at: -105) }
        // A second device, one photo at 22:18 at UTC+3 (19:18 UTC), far away.
        let other = try DeviceClockZoneTests.photo("Other", utc: 19.3, clock: 3, embedded: true, at: 45)
        // 23:42 at UTC−7 is 06:42 UTC the next day: 23:42 + 7 h.
        let saved = try (0..<3).map { try Self.shot(nil, wall: 23.7 + Double($0) / 60, previous: 3) }
        let decisions = DeviceClockZones.decide(photos: phone + [other] + saved, tracks: [], tripZoneID: "Etc/GMT-9",
            placeZones: DeviceClockZoneTests.bands)
        #expect(Self.offsets(saved, decisions).allSatisfy { $0 == -7 })
        #expect(saved.allSatisfy { decisions[$0.id]?.evidence == .route })
    }

    /// Where nothing about the traveller is known within half a day of any moment a zone gives, a
    /// photo without a camera keeps the reading it had and says so; read for the first time, the
    /// trip's zone decides.
    @Test func aPhotoWithoutACameraKeepsItsReadingWhereNothingIsKnown() throws {
        let phone = try stride(from: 0.0, through: 3, by: 1.0 / 6).map {
            try DeviceClockZoneTests.photo("Phone", utc: $0, clock: 4, embedded: true, at: 60) }
        let saved = try Self.shot(nil, wall: 40, previous: 4)
        let decisions = DeviceClockZones.decide(photos: phone + [saved], tracks: [], tripZoneID: "Etc/GMT-9",
            placeZones: DeviceClockZoneTests.bands)
        #expect(decisions[saved.id] == .init(zoneID: "Etc/GMT-4", offset: 4 * 3600, evidence: .previous))
        let fresh = DeviceClockZones.decide(photos: phone + Self.again([saved], [:]), tracks: [], tripZoneID: "Etc/GMT-9",
            placeZones: DeviceClockZoneTests.bands)
        #expect(fresh[saved.id] == .init(zoneID: "Etc/GMT-9", offset: 9 * 3600, evidence: .tripZone))
    }
}
