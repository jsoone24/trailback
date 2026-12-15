import Foundation
import Testing
@testable import JourneyCore

/// Photos with no time zone, read through their own GPS time (UTC). A synthetic arrival: a phone
/// lands in a UTC+0 country after a zoned cabin photo, and its later photos carry no zone. Reading
/// each photo by the nearest zoned photo would split one evening in two and turn the order of the
/// walk around.
struct GPSClockZoneTests {
  @Test func eachUnzonedPhotoIsReadWithTheOffsetItsGPSTimeShows() async throws {
    let f = try ArchiveFixture(); defer { f.clean() }
    _ = try f.photo("cabin.jpg", camera: "Phone", wallTime: "2026:06:14 06:28:00")  // zoned (+09:00 in the fixture)
    for (i, hour) in ["09", "15", "20", "21", "22"].enumerated() {
      _ = try f.photo("arrival-\(i).jpg", includeUTCOffset: false, camera: "Phone", wallTime: "2026:06:14 \(hour):10:00",
        gpsUTC: "2026:06:14 \(hour):09:58")
    }
    // The same phone, a photo with no GPS at all: it follows the phone's measured offset.
    _ = try f.photo("arrival-plain.jpg", includeGPS: false, includeUTCOffset: false, camera: "Phone", wallTime: "2026:06:14 21:40:00")
    let session = try LibrarySession.create(at: f.library, title: "GPS clocks")
    _ = try await session.reference(folder: f.source, minimumAge: 0)
    let photos = try await session.snapshot().photos
    let trip = try await session.saveTrip(title: "Arrival", start: Date(timeIntervalSince1970: 1781308800),
      end: Date(timeIntervalSince1970: 1781568000), timeZoneID: "Asia/Seoul", photoIDs: photos.map(\.id), evidenceSourceIDs: [])
    _ = try await session.assumeTripTimeZoneForUnzonedPhotos(tripID: trip.trip.id)
    let moments = try await session.tripWorkspace(tripID: trip.trip.id).photos
    let byName = Dictionary(uniqueKeysWithValues: photos.map { ($0.filename, $0.id) })
    let utc = DateFormatter(); utc.locale = Locale(identifier: "en_US_POSIX"); utc.timeZone = .gmt; utc.dateFormat = "HH:mm"
    func time(_ name: String) throws -> String { utc.string(from: try #require(moments.first { $0.id == byName[name] }?.time)) }
    // Wall clock equals UTC here, so each photo keeps its own hour and the evening stays in order.
    #expect(try time("arrival-2.jpg") == "20:10" && time("arrival-3.jpg") == "21:10" && time("arrival-4.jpg") == "22:10")
    #expect(try time("arrival-plain.jpg") == "21:40")
  }
}

struct LocationTimeZoneTests {
  @Test func thePlaceOfAPhotoNamesItsZoneFromTheSystemTable() throws {
    #expect(LocationTimeZone.identifier(near: try GeoCoordinate(latitude: 64.9, longitude: -19.0)) == "Atlantic/Reykjavik")
    #expect(LocationTimeZone.identifier(near: try GeoCoordinate(latitude: 53.4, longitude: -8.0)) == "Europe/Dublin")
    #expect(LocationTimeZone.identifier(near: try GeoCoordinate(latitude: 36.2, longitude: 138.2)) == "Asia/Tokyo")
    #expect(LocationTimeZone.parse("+415100-0873900").map { abs($0.latitude - 41.85) < 0.001 && abs($0.longitude + 87.65) < 0.001 } == true)
    // Far out at sea there is no answer.
    #expect(LocationTimeZone.identifier(near: try GeoCoordinate(latitude: -40, longitude: -120)) == nil)
  }
}

/// The rule as a trip runs it: rule-owned clock revisions that say which evidence chose each zone,
/// an owner's correction that stays, and a second run that writes nothing.
struct DeviceClockZoneSessionTests {
    @Test func eachPhotoSaysWhichEvidenceChoseItsZoneAndTheOwnersChoiceStays() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        for (i, hour) in ["10", "11", "12"].enumerated() {
            _ = try f.photo("timed-\(i).jpg", includeUTCOffset: false, camera: "Phone", wallTime: "2026:06:14 \(hour):00:00",
                longitudeEast: 15 + Double(i) / 100, gpsUTC: "2026:06:14 \(String(format: "%02d", Int(hour)! - 1)):00:00")
        }
        _ = try f.photo("plain.jpg", includeGPS: false, includeUTCOffset: false, camera: "Phone", wallTime: "2026:06:14 11:30:00")
        for (i, hour) in ["20", "21"].enumerated() {
            _ = try f.photo("east-\(i).jpg", includeUTCOffset: false, camera: "Phone", wallTime: "2026:06:14 \(hour):00:00",
                longitudeEast: 30 + Double(i) / 100)
        }
        let session = try LibrarySession.create(at: f.library, title: "Clock zones")
        await session.usePlaceTimeZones { DeviceClockZoneTests.bands($0) }
        _ = try await session.reference(folder: f.source, minimumAge: 0)
        let photos = try await session.snapshot().photos
        let byName = Dictionary(uniqueKeysWithValues: photos.map { ($0.filename, $0.id) })
        let trip = try await session.saveTrip(title: "Synthetic", start: Date(timeIntervalSince1970: 1781308800),
            end: Date(timeIntervalSince1970: 1781568000), timeZoneID: "Asia/Seoul", photoIDs: photos.map(\.id), evidenceSourceIDs: []).trip.id
        #expect(try await session.assumeTripTimeZoneForUnzonedPhotos(tripID: trip) == 6)
        func revision(_ name: String) async throws -> ClockRevision? { try await session.snapshot().temporal.clockRevision(for: byName[name]!) }
        let prefix = LibrarySession.assumedZoneReason + " "
        #expect(try await revision("timed-0.jpg")?.reason == prefix + "GPS 시각(UTC)에 맞춰 UTC+1의 시각으로 읽었습니다.")
        // No position of its own: where the phone's GPS-timed photos were at that moment.
        #expect(try await revision("plain.jpg")?.reason == prefix + "앞뒤 경로가 이어지는 UTC+1의 시각으로 읽었습니다.")
        #expect(try await revision("east-1.jpg")?.reason == prefix + "촬영 위치의 시간대 UTC+2의 시각으로 읽었습니다.")
        #expect(try await revision("east-1.jpg")?.parameters?.timeZoneID == "Etc/GMT-2")
        #expect(try await session.assumeTripTimeZoneForUnzonedPhotos(tripID: trip) == 0)
        // The owner says the phone's clock showed UTC+5 for the first east photo. That stays, and is
        // evidence: the photo an hour later, on the same clock, follows it.
        _ = try await session.correctClock(photoIDs: [byName["east-0.jpg"]!], parameters: ClockParameters(timeZoneID: "Etc/GMT-5"), reason: "직접 확인")
        #expect(try await session.assumeTripTimeZoneForUnzonedPhotos(tripID: trip) > 0)
        #expect(try await revision("east-0.jpg")?.reason == "직접 확인")
        #expect(try await revision("east-1.jpg")?.parameters?.timeZoneID == "Etc/GMT-5")
        #expect(try await revision("plain.jpg")?.parameters?.timeZoneID == "Etc/GMT-1")
        #expect(try await session.assumeTripTimeZoneForUnzonedPhotos(tripID: trip) == 0)
    }

    /// Photos with no evidence of their own take the trip's zone. When the owner changes the trip's
    /// zone they take the new one: the old reading was the trip's zone, not the clock's, even though
    /// other photos of the trip (from home) show that offset too.
    @Test func photosReadByTheTripsZoneFollowTheOwnersChangeOfIt() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        for i in 0..<3 {
            _ = try f.photo("camera-\(i).jpg", includeGPS: false, includeUTCOffset: false, camera: "Camera",
                wallTime: "2026:06:14 1\(i):00:00")
        }
        // Two photos sent from home, each with an embedded +09:00.
        for i in 0..<2 { _ = try f.photo("home-\(i).jpg", includeGPS: false, camera: "Phone", wallTime: "2026:06:14 0\(i + 5):00:00") }
        let session = try LibrarySession.create(at: f.library, title: "Trip zone")
        await session.usePlaceTimeZones { DeviceClockZoneTests.bands($0) }
        _ = try await session.reference(folder: f.source, minimumAge: 0)
        let photos = try await session.snapshot().photos
        let camera = photos.filter { $0.filename.hasPrefix("camera") }.map(\.id)
        func save(_ zone: String, id: UUID? = nil) async throws -> UUID {
            try await session.saveTrip(id: id, title: "Synthetic", start: Date(timeIntervalSince1970: 1781308800),
                end: Date(timeIntervalSince1970: 1781568000), timeZoneID: zone, photoIDs: photos.map(\.id), evidenceSourceIDs: []).trip.id
        }
        let trip = try await save("Asia/Tokyo")
        #expect(try await session.assumeTripTimeZoneForUnzonedPhotos(tripID: trip) == 3)
        func zones() async throws -> [String?] {
            let temporal = try await session.snapshot().temporal
            return camera.map { temporal.clockRevision(for: $0)?.parameters?.timeZoneID }
        }
        #expect(try await zones() == ["Asia/Tokyo", "Asia/Tokyo", "Asia/Tokyo"])
        _ = try await save("Africa/Johannesburg", id: trip)
        #expect(try await session.assumeTripTimeZoneForUnzonedPhotos(tripID: trip) == 3)
        #expect(try await zones() == ["Africa/Johannesburg", "Africa/Johannesburg", "Africa/Johannesburg"])
        let reason = try await session.snapshot().temporal.clockRevision(for: camera[0])?.reason
        #expect(reason?.contains("다른 근거를 찾지 못해 여행 시간대") == true)
        #expect(try await session.assumeTripTimeZoneForUnzonedPhotos(tripID: trip) == 0)
    }

    /// When the zone boundaries cannot be read, a photo's place still has a zone: the nearest city's.
    @Test func withoutTheZoneBoundariesThePlaceIsReadByTheNearestCity() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        _ = try f.photo("plain.jpg", includeUTCOffset: false, camera: "Phone", wallTime: "2026:06:14 12:00:00")
        let session = try LibrarySession.create(at: f.library, title: "No boundaries")
        await session.usePlaceTimeZones { _ in nil }
        _ = try await session.reference(folder: f.source, minimumAge: 0)
        let photo = try #require(try await session.snapshot().photos.first)
        let nearest = try #require(LocationTimeZone.identifier(near: try GeoCoordinate(latitude: -33.5, longitude: 151.2)))
        let trip = try await session.saveTrip(title: "Synthetic", start: Date(timeIntervalSince1970: 1781308800),
            end: Date(timeIntervalSince1970: 1781568000), timeZoneID: "Etc/GMT+5", photoIDs: [photo.id], evidenceSourceIDs: []).trip.id
        #expect(try await session.assumeTripTimeZoneForUnzonedPhotos(tripID: trip) == 1)
        let revision = try await session.snapshot().temporal.clockRevision(for: photo.id)
        #expect(revision?.parameters?.timeZoneID == nearest)
        #expect(revision?.reason.contains("촬영 위치의 시간대") == true)
    }
}
