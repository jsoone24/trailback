import Foundation

/// A read-only comparison of recorded camera locations and a printed schedule.
/// The two candidate photos are not takeoff/landing anchors for reconstruction.
public struct FlightTicketAirportComparison: Sendable {
    public static let airportRadiusMeters = 5_000.0

    public struct Photo: Sendable {
        public let photoID: UUID
        public let time: Date
        public let distanceMeters: Double
        public let usesClockCorrection: Bool
    }

    public let scheduledDeparture: Date
    public let departureZoneID: String
    public let destinationZoneID: String
    public let departurePhoto: Photo?
    public let destinationPhoto: Photo?
    public let departureCount: Int
    public let destinationCount: Int
    public var departurePhotoAfterSchedule: Bool {
        departurePhoto.map { $0.time > scheduledDeparture } ?? false
    }
    public var hasReversedOrCoincidentPhotos: Bool {
        guard let departurePhoto, let destinationPhoto else { return false }
        return destinationPhoto.time <= departurePhoto.time
    }
    public var photoIntervalSeconds: TimeInterval? {
        guard let departurePhoto, let destinationPhoto, !hasReversedOrCoincidentPhotos else { return nil }
        return destinationPhoto.time.timeIntervalSince(departurePhoto.time)
    }

    public static func compare(facts: FlightTicketFacts, tripPeriod: DateInterval, photos: [TripPhotoMoment],
        from: AirportPlace, to: AirportPlace, departureZoneID: String, destinationZoneID: String,
        excluding: Set<UUID> = []) throws -> Self {
        guard from.iata == facts.origin, to.iata == facts.destination, from.id != to.id,
              GeoMath.distance(from.coordinate, to.coordinate) > 2 * airportRadiusMeters else {
            throw LibraryError.temporal(String(localized: "두 공항을 서로 다른 사진 위치 범위로 확인할 수 없습니다."))
        }
        guard let wall = facts.scheduledDepartureLocal else {
            throw LibraryError.temporal(String(localized: "탑승권의 예정 출발 날짜와 시각을 먼저 입력하세요."))
        }
        guard let departureZone = TimeZone(identifier: departureZoneID), TimeZone(identifier: destinationZoneID) != nil,
              let scheduledDeparture = resolveCivilTime(wall, in: departureZone) else {
            throw LibraryError.temporal(String(localized: "예정 출발 현지 시각이 존재하지 않거나 두 시각으로 해석됩니다. 공항과 시각을 다시 확인하세요."))
        }
        let originStart = scheduledDeparture.addingTimeInterval(-6 * 3600)
        let originEnd = scheduledDeparture.addingTimeInterval(6 * 3600)
        let destinationEnd = scheduledDeparture.addingTimeInterval(30 * 3600)
        guard tripPeriod.start <= destinationEnd, tripPeriod.end >= originStart else {
            throw LibraryError.temporal(String(localized: "이 탑승권 날짜 주변이 현재 여행 기간에 포함되지 않습니다."))
        }
        var latest: Photo?, earliest: Photo?, originCount = 0, destinationCount = 0
        for moment in photos {
            try Task.checkCancellation()
            guard moment.locationBasis == .embedded, !excluding.contains(moment.photoID),
                  let time = moment.time, let location = moment.coordinate,
                  tripPeriod.contains(time), time >= originStart, time <= destinationEnd else { continue }
            func candidate(at airport: AirportPlace) -> Photo? {
                let distance = GeoMath.distance(airport.coordinate, location)
                guard distance <= airportRadiusMeters else { return nil }
                return Photo(photoID: moment.photoID, time: time, distanceMeters: distance, usesClockCorrection: moment.clockRevisionID != nil)
            }
            if time <= originEnd, let photo = candidate(at: from) {
                originCount += 1
                if latest.map({ photo.time > $0.time || (photo.time == $0.time && photo.distanceMeters < $0.distanceMeters) }) ?? true {
                    latest = photo
                }
            }
            if time >= scheduledDeparture, let photo = candidate(at: to) {
                destinationCount += 1
                if earliest.map({ photo.time < $0.time || (photo.time == $0.time && photo.distanceMeters < $0.distanceMeters) }) ?? true {
                    earliest = photo
                }
            }
        }
        return Self(scheduledDeparture: scheduledDeparture, departureZoneID: departureZoneID, destinationZoneID: destinationZoneID,
            departurePhoto: latest, destinationPhoto: earliest, departureCount: originCount, destinationCount: destinationCount)
    }

    public static func resolveCivilTime(_ wall: String, in zone: TimeZone) -> Date? {
        let fields = wall.split(whereSeparator: { $0 == "-" || $0 == " " || $0 == ":" }).compactMap { Int($0) }
        guard fields.count == 5, wall.utf8.count == 16,
              String(format: "%04d-%02d-%02d %02d:%02d", fields[0], fields[1], fields[2], fields[3], fields[4]) == wall,
              (1...12).contains(fields[1]), (1...31).contains(fields[2]), (0...23).contains(fields[3]), (0...59).contains(fields[4]) else { return nil }
        let components = DateComponents(year: fields[0], month: fields[1], day: fields[2], hour: fields[3], minute: fields[4], second: 0)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        guard let nominal = calendar.date(from: components) else { return nil }
        calendar.timeZone = zone
        let before = nominal.addingTimeInterval(-36 * 3600)
        guard let first = calendar.nextDate(after: before, matching: components, matchingPolicy: .strict, repeatedTimePolicy: .first),
              let last = calendar.nextDate(after: before, matching: components, matchingPolicy: .strict, repeatedTimePolicy: .last),
              first == last else { return nil }
        return first
    }
}
