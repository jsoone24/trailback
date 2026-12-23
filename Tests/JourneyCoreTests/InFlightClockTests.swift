import Foundation
import Testing
@testable import JourneyCore

/// A phone without a fix in flight keeps the departure's zone until it lands, and its photos from the
/// air fall among the arrival's in the order of its clock. Synthetic photos only: places are 15° bands
/// of longitude, each its own fixed-offset zone, so no real place, airport or zone border is involved.
struct InFlightClockTests {
    static let hour = 3600.0
    /// 2027-01-15 08:00 UTC.
    static let base = 1_800_000_000.0

    static func bands(_ point: GeoCoordinate) -> [String] {
        [DeviceClockZones.fixedZoneID(offset: Int((point.longitude / 15).rounded()) * 3600)]
    }

    /// A photo taken `utc` hours after `base` on a clock `clock` hours east of UTC; with `at`, a fresh
    /// fix there and a GPS time that settles its zone.
    static func photo(utc: Double, clock: Double, at longitude: Double? = nil, aboard: Bool = false, ground: Bool = false, screen: [Double] = [],
                      remaining: Double? = nil, owner: Bool = false) throws -> DeviceClockZones.Photo {
        DeviceClockZones.Photo(id: UUID(), device: "Phone", order: String(format: "%08.3f", utc), wall: base + (utc + clock) * hour,
            fixedOffset: owner ? Int(clock * hour) : nil, gpsUTC: longitude.map { _ in base + utc * hour },
            position: try longitude.map { try GeoCoordinate(latitude: 10 + utc * 0.001, longitude: $0) }, errorMeters: nil,
            decides: !owner, aboard: aboard, ground: ground, screenLocalTimes: screen, screenRemaining: remaining)
    }

    /// A flight west from the +4 band to the +1 band, about 4,900 km, that took off near hour 4.5 and
    /// landed near 11.5. The phone has fixes on the ground at both ends; in the air and in the first
    /// hours after landing it has none.
    struct Flight {
        var origin: [DeviceClockZones.Photo] = []
        var gate: [DeviceClockZones.Photo] = []
        var cabin: [DeviceClockZones.Photo] = []
        var arrival: [DeviceClockZones.Photo] = []
        var destination: [DeviceClockZones.Photo] = []
        var all: [DeviceClockZones.Photo] { origin + gate + cabin + arrival + destination }
    }

    static func flight(cabinSeen: Bool = true, owner: Bool = false) throws -> Flight {
        var flight = Flight()
        flight.origin = try [2, 3, 3.5].map { try photo(utc: $0, clock: 4, at: 60) }
        flight.gate = try [3.8, 4.1].map { try photo(utc: $0, clock: 4) }
        flight.cabin = try [5, 5.2, 9.5, 11.1, 11.2].map { try photo(utc: $0, clock: 4, aboard: cabinSeen, owner: owner && $0 == 9.5) }
        flight.arrival = try [12.4, 12.7, 13.0].map { try photo(utc: $0, clock: 1) }
        flight.destination = try [13.5, 14].map { try photo(utc: $0, clock: 1, at: 15) } + (try [14.3, 15].map { try photo(utc: $0, clock: 1) })
        return flight
    }

    /// Read by the clock's order alone, the zone changes in the longest gap of the clock, before the
    /// photos in the air: they read as the arrival's time, after landing. Seen in a cabin, they keep the
    /// departure's zone and stand in the air, and the photos taken after landing read as the arrival's.
    @Test func cabinPhotosKeepTheDepartureZoneUntilLanding() throws {
        let unseen = try Self.flight(cabinSeen: false)
        let before = DeviceClockZones.decide(photos: unseen.all, tracks: [], tripZoneID: "Etc/GMT-4", placeZones: Self.bands)
        #expect(unseen.cabin.filter { before[$0.id]?.offset == 3600 }.count >= 3)

        let seen = try Self.flight()
        let decisions = DeviceClockZones.decide(photos: seen.all, tracks: [], tripZoneID: "Etc/GMT-4", placeZones: Self.bands)
        #expect(seen.cabin.allSatisfy { decisions[$0.id]?.offset == 4 * 3600 })
        #expect(seen.cabin.contains { decisions[$0.id]?.evidence == .aboard })
        #expect(seen.gate.allSatisfy { decisions[$0.id]?.offset == 4 * 3600 })
        #expect(seen.arrival.allSatisfy { decisions[$0.id]?.offset == 3600 })
        #expect(seen.origin.allSatisfy { decisions[$0.id]?.offset == 4 * 3600 })
        #expect(seen.destination.allSatisfy { decisions[$0.id]?.offset == 3600 })
    }

    /// No photo seen in a cabin: the clock rule's reading stands, photo for photo, though the fixes at
    /// both ends make a flight and every photo's scene was read elsewhere.
    @Test func withoutCabinEvidenceNothingChanges() throws {
        let unseen = try Self.flight(cabinSeen: false)
        let first = DeviceClockZones.decide(photos: unseen.all, tracks: [], tripZoneID: "Etc/GMT-4", placeZones: Self.bands)
        #expect(first.count == unseen.all.count)
        #expect(unseen.cabin.filter { first[$0.id]?.offset == 3600 }.count >= 3)
        let grounded = unseen.all.map { photo in
            DeviceClockZones.Photo(id: photo.id, device: photo.device, order: photo.order, wall: photo.wall, fixedOffset: photo.fixedOffset,
                gpsUTC: photo.gpsUTC, position: photo.position, errorMeters: photo.errorMeters, decides: photo.decides, ground: true)
        }
        #expect(grounded.contains { $0.position != nil })
        #expect(DeviceClockZones.decide(photos: grounded, tracks: [], tripZoneID: "Etc/GMT-4", placeZones: Self.bands) == first)
        // The flight's own window without a photo seen in a cabin is no flight to read either.
        let airborne = PhotoFixFusion.airborne(from: Date(timeIntervalSince1970: Self.base), to: Date(timeIntervalSince1970: Self.base + 20 * Self.hour),
            meters: 5_000_000, photoTimes: [], cabin: [])
        #expect(airborne == PhotoFixFusion.airborne(from: Date(timeIntervalSince1970: Self.base), to: Date(timeIntervalSince1970: Self.base + 20 * Self.hour),
            meters: 5_000_000, photoTimes: [], taxiing: (true, true), clock: nil))
    }

    /// One photo of an in-flight screen, with nothing else seen in a cabin: the destination's local
    /// time on it settles that the clock still showed the departure's zone.
    @Test func aScreensLocalTimeAnchorsTheOffset() throws {
        var flight = try Self.flight(cabinSeen: false)
        // At hour 9.5 the destination, an hour east of UTC, showed 08:00 + 9.5 + 1 = 18:30.
        let local = (8 + 9.5 + 1) * Self.hour
        flight.cabin[2] = try Self.photo(utc: 9.5, clock: 4, screen: [local])
        let decisions = DeviceClockZones.decide(photos: flight.all, tracks: [], tripZoneID: "Etc/GMT-4", placeZones: Self.bands)
        #expect(decisions[flight.cabin[2].id]?.offset == 4 * 3600)
        #expect(decisions[flight.cabin[2].id]?.evidence == .screen)
        #expect(flight.arrival.allSatisfy { decisions[$0.id]?.offset == 3600 })

        // A screen that shows the origin's time, which the photo's own clock shows too, says nothing of
        // the destination: the photo stays in the air, on the departure's zone.
        flight.cabin[2] = try Self.photo(utc: 9.5, clock: 4, screen: [(8 + 9.5 + 4) * Self.hour])
        #expect(flight.cabin[2].screenLocalTimes.isEmpty && flight.cabin[2].aboard)
        let other = DeviceClockZones.decide(photos: flight.all, tracks: [], tripZoneID: "Etc/GMT-4", placeZones: Self.bands)
        #expect(other[flight.cabin[2].id]?.offset == 4 * 3600)
        #expect(other[flight.cabin[2].id]?.evidence != .screen)
        #expect(flight.arrival.allSatisfy { other[$0.id]?.offset == 3600 })
    }

    /// A bus photo a few minutes after landing that the model called a cabin, among photos on the same
    /// clock it saw on the ground, stays on the ground: one cabin label alone does not move it into the air.
    @Test func aMislabelledPhotoAfterLandingStaysOnTheGround() throws {
        var flight = try Self.flight()
        flight.arrival = try [12.4, 12.7, 12.95].map { try Self.photo(utc: $0, clock: 1, ground: true) }
            + [try Self.photo(utc: 13.0, clock: 1, aboard: true)]
        let decisions = DeviceClockZones.decide(photos: flight.all, tracks: [], tripZoneID: "Etc/GMT-4", placeZones: Self.bands)
        #expect(flight.arrival.allSatisfy { decisions[$0.id]?.offset == 3600 })
        #expect(decisions[flight.arrival[3].id]?.evidence != .aboard)
        #expect(flight.cabin.allSatisfy { decisions[$0.id]?.offset == 4 * 3600 })
    }

    /// A connection with no fix at its stop: the clock shows a third zone between the two ends, and no
    /// one landing reads the photos, so none is said to have been read after landing or aboard.
    @Test func aConnectionWithoutAFixIsNotReadAsOneFlight() throws {
        var flight = try Self.flight()
        flight.arrival = try [12.4, 12.7, 13.0].map { try Self.photo(utc: $0, clock: 2.5) }
        let decisions = DeviceClockZones.decide(photos: flight.all, tracks: [], tripZoneID: "Etc/GMT-4", placeZones: Self.bands)
        #expect(flight.all.allSatisfy { decisions[$0.id]?.evidence != .landed })
    }

    /// A photo whose time the owner set is the owner's: the rule gives it no zone and reads the others around it.
    @Test func theOwnersClockWins() throws {
        let flight = try Self.flight(owner: true)
        let owned = flight.cabin[2]
        #expect(!owned.decides && owned.fixedOffset == 4 * 3600)
        let decisions = DeviceClockZones.decide(photos: flight.all, tracks: [], tripZoneID: "Etc/GMT-4", placeZones: Self.bands)
        #expect(decisions[owned.id] == nil)
        #expect(flight.cabin.filter { $0.id != owned.id }.allSatisfy { decisions[$0.id]?.offset == 4 * 3600 })
    }

    /// Photos seen in a cabin at the gate hours before landing stay on the ground; the flight takes in
    /// those taken in the air and ends at the landing an in-flight screen gives.
    @Test func gatePhotosStayOnTheGround() {
        let start = Date(timeIntervalSince1970: Self.base)
        func at(_ hours: Double) -> Date { start.addingTimeInterval(hours * Self.hour) }
        let cabin = [1.0, 7, 9, 12, 13].map(at), ground = [1.5].map(at)
        let flight = PhotoFixFusion.airborne(from: start, to: at(20), meters: 5_600_000, photoTimes: (cabin + ground).sorted()[...],
            cabin: cabin, ground: ground, landings: [at(14)])
        #expect(flight?.end == at(14))
        #expect(flight.map { $0.start > at(1.5) && $0.start <= at(7) } == true)
        #expect(flight?.contains(at(1)) == false)
        #expect([7.0, 9, 12, 13].allSatisfy { flight?.contains(at($0)) == true })
    }

    /// A stray cabin label hours after landing does not stretch the flight over the photos seen on the
    /// ground, and a landing a misread screen gives among them does not move it there either.
    @Test func groundPhotosBoundTheLanding() {
        let start = Date(timeIntervalSince1970: Self.base)
        func at(_ hours: Double) -> Date { start.addingTimeInterval(hours * Self.hour) }
        let cabin = [3.0, 5, 8].map(at), ground = [9.5, 10, 11, 12].map(at), stray = at(12.5)
        for landings in [[], [at(11.5)]] {
            let flight = PhotoFixFusion.airborne(from: start, to: at(14), meters: 5_600_000, photoTimes: (cabin + ground + [stray]).sorted()[...],
                cabin: cabin + [stray], ground: ground, landings: landings)
            #expect(cabin.allSatisfy { flight?.contains($0) == true })
            #expect(ground.allSatisfy { flight?.contains($0) == false })
            #expect(flight.map { $0.end <= at(9.5) } == true)
        }
    }

    /// The text of seat-back screens as the recognizer reads it: labels and values on separate lines of
    /// one row, letters misread, a colon lost, and Korean labels.
    @Test func screenTextIsReadIntoTimes() {
        let lines: [FlightScreenText.Line] = [
            .init(text: "Estmated Time of Artial", x: 0.2, y: 0.70, width: 0.2, height: 0.03), .init(text: "7:29 am", x: 0.45, y: 0.70, width: 0.06, height: 0.03),
            .init(text: "Time to Somewhere", x: 0.2, y: 0.66, width: 0.15, height: 0.03), .init(text: "206", x: 0.47, y: 0.66, width: 0.03, height: 0.03),
            .init(text: "Local Time at Somewhere", x: 0.2, y: 0.62, width: 0.2, height: 0.03), .init(text: "5:23 am", x: 0.45, y: 0.62, width: 0.06, height: 0.03),
            .init(text: "Altitude", x: 0.6, y: 0.70, width: 0.1, height: 0.03), .init(text: "40000 feet", x: 0.8, y: 0.70, width: 0.1, height: 0.03),
        ]
        let screen = FlightScreenText.read(lines)
        // The expected list is made first: Swift 6.4.4 stops in release on `#expect(optional?.array == [a * b + c])`.
        let fiveTwentyThree: [Double] = [5 * 3600 + 23 * 60]
        #expect(screen?.localTimes == fiveTwentyThree)
        #expect(screen?.remaining == Double(2 * 3600 + 6 * 60))
        #expect(screen?.arrivalLocalTime == Double(7 * 3600 + 29 * 60))
        #expect(screen?.inFlight == true)
        #expect(screen?.secondsToLanding == Double(2 * 3600 + 6 * 60))

        let korean = FlightScreenText.read([.init(text: "도착지 현지 시각 오후 3:05"), .init(text: "남은 시간 1시간 40분")])
        let threeOFive: [Double] = [15 * 3600 + 5 * 60]
        #expect(korean?.localTimes == threeOFive)
        #expect(korean?.remaining == Double(6000))
        // The origin's clock, and a time with no word of a flight, are no screen of the destination.
        #expect(FlightScreenText.read([.init(text: "Local time at origin 02:23"), .init(text: "Altitude 11000 m")])?.localTimes == [])
        #expect(FlightScreenText.read([.init(text: "Open 10:30 – 18:00")]) == nil)
    }

    /// Screens whose times the preview was too small for are read again from their originals several at
    /// once, and what is kept is what reading them one at a time keeps; the originals are fetched in order.
    @Test func originalsReadSideBySideKeepWhatReadingInTurnKeeps() async {
        @Sendable func reading(_ texts: [String]) -> LibrarySession.ScreenReading {
            let lines = texts.map { FlightScreenText.Line(text: $0) }
            return (lines, FlightScreenText.read(lines))
        }
        let firsts: [LibrarySession.ScreenReading?] = (0..<40).map { index in
            switch index % 5 {
            case 0: nil
            case 1: reading(["Local time at destination 5:\(10 + index) am", "Altitude 11000 m"])
            case 2: reading(["Open 10:30 – 18:00"])
            default: reading(["Local time at origin 02:23", "Altitude 11000 m"])
            }
        }
        #expect(firsts.filter { $0?.screen?.localTimes.isEmpty == true }.count >= 16)
        func run(width: Int) async -> (texts: [[String]?], screens: [FlightScreenText?], fetched: [Int]) {
            var fetched: [Int] = []
            let result = await LibrarySession.readAgainFromOriginals(firsts, width: width, original: { index in
                fetched.append(index)
                return index % 7 == 3 ? nil : Data("\(index)".utf8)
            }, read: { image in
                let index = Int(String(decoding: image, as: UTF8.self))!
                try? await Task.sleep(nanoseconds: UInt64(index * 37 % 5) * 1_000_000)
                switch index % 3 {
                case 0: return nil
                case 1: return reading(["Local time at destination 7:\(10 + index) am", "Altitude 11000 m"])
                default: return reading(["Local time at origin 03:23", "Time to destination 1:\(10 + index)"])
                }
            })
            return (result.map { $0?.lines.map(\.text) }, result.map { $0?.screen }, fetched)
        }
        let plain = await run(width: 1), wide = await run(width: 4)
        #expect(plain.texts == wide.texts && plain.screens == wide.screens && plain.fetched == wide.fetched)
        #expect(plain.fetched == plain.fetched.sorted() && plain.texts != firsts.map { $0?.lines.map(\.text) })
    }

    /// Labels a letter or two from another are read as written: a destination's local time or an
    /// arrival is no time left, and the origin's time is no destination's.
    @Test func labelsAreReadAsWritten() {
        // Each value is made on its own line before it is compared: the release compiler (Swift 6.4.4) stopped while emitting
        // this test with the optional chains, literals and sums inside the #expect expressions.
        let altitude = FlightScreenText.Line(text: "Altitude 11000 m")
        let fiveTwentyThree: Double = 5 * 3600 + 23 * 60
        for label in ["Time at destination 5:23 am", "Local time at destination 5:23 am"] {
            let screen = FlightScreenText.read([.init(text: label), altitude])
            let remaining: Double? = screen?.remaining
            let localTimes: [Double] = screen?.localTimes ?? []
            #expect(remaining == nil)
            #expect(localTimes == [fiveTwentyThree])
        }
        let sevenTwentyNine: Double = 7 * 3600 + 29 * 60
        let arrival = FlightScreenText.read([.init(text: "Arrival time at destination 07:29"), altitude])
        let arrivalRemaining: Double? = arrival?.remaining
        let arrivalTime: Double? = arrival?.arrivalLocalTime
        #expect(arrivalRemaining == nil)
        #expect(arrivalTime == sevenTwentyNine)
        let origin = FlightScreenText.read([.init(text: "Time at origin 14:29"), altitude])
        let originRemaining: Double? = origin?.remaining
        let originTimes: [Double] = origin?.localTimes ?? []
        #expect(originRemaining == nil)
        #expect(originTimes.isEmpty)
        // A misread label still counts, but not one that differs in the word that tells it from another.
        let twoSix: Double = 2 * 3600 + 6 * 60
        let misreadTo: Double? = FlightScreenText.read([.init(text: "Time to destinatlon 2:06"), altitude])?.remaining
        let misreadAt: Double? = FlightScreenText.read([.init(text: "Time at destinatlon 2:06"), altitude])?.remaining
        #expect(misreadTo == twoSix)
        #expect(misreadAt == nil)
    }

    /// A word of a flight inside another word, or one alone, is no in-flight screen.
    @Test func oneSignIsNoScreen() {
        #expect(FlightScreenText.read([.init(text: "천년고도 아덴마을 09:30")]) == nil)
        #expect(FlightScreenText.read([.init(text: "Summit altitude 2,345 m")]) == nil)
        #expect(FlightScreenText.read([.init(text: "Time to shine 2:30")]) == nil)
        #expect(FlightScreenText.read([.init(text: "고도 11,000 m"), .init(text: "대지 속도 900 km/h")])?.inFlight == true)
    }

    /// The origin's time on the screen, which the photo's own clock shows, makes no time left from the arrival.
    @Test func theClocksOwnTimeOnAScreenSaysNothing() throws {
        let screen = try #require(FlightScreenText.read([.init(text: "Estimated time of arrival 7:29 am"), .init(text: "Local time at Ardenvale 14:29")]))
        #expect(screen.secondsToLanding == Double(17 * 3600))
        let wall = Self.base - Self.base.truncatingRemainder(dividingBy: 86_400) + 14 * Self.hour + 29 * 60
        let beside = screen.beside(wall: wall)
        #expect(beside.localTimes.isEmpty)
        #expect(beside.secondsToLanding == nil)
    }
}
