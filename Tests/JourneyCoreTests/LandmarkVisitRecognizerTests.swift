import Foundation
import Testing
@testable import JourneyCore

/// Landmark visits worked out from synthetic positions and footprints written in the test: no osmium,
/// no planet, no owner data. Distances are metres north and east of a point at 10° N, 20° E.
struct LandmarkVisitRecognizerTests {
    typealias R = LandmarkVisitRecognizer
    static let start = Date(timeIntervalSince1970: 1_781_434_800)
    static let latitude = 10.0, longitude = 20.0

    static func point(_ north: Double, _ east: Double) -> E7Point {
        E7Point(latitude: latitude + north / 111_195,
                longitude: longitude + east / (111_195 * cos(latitude * .pi / 180)))
    }
    /// A square footprint `half` metres each way around (north, east).
    static func landmark(_ key: Int64, _ name: String, _ kind: OfflinePlaceClass, rank: Int, at north: Double, _ east: Double,
                         half: Double) -> RecallLandmarkCandidate {
        let ring = [point(north - half, east - half), point(north - half, east + half), point(north + half, east + half),
                    point(north + half, east - half), point(north - half, east - half)]
        return RecallLandmarkCandidate(key: key, names: OfflineNames(name: name, ko: name), placeClass: kind, rank: rank,
            point: point(north, east), areaSquareMetres: Int(4 * half * half), footprint: [E7Part(points: ring)])
    }
    static func time(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }
    static func photo(_ minutes: Double, _ north: Double, _ east: Double, error: Double? = nil, heading: Double? = nil,
                      id: UUID = UUID()) -> R.Sample {
        R.Sample(time: time(minutes), point: point(north, east), error: error, kind: .photo(id), heading: heading)
    }
    static func fix(_ minutes: Double, _ north: Double, _ east: Double, accuracy: Double = 10) -> R.Sample {
        R.Sample(time: time(minutes), point: point(north, east), error: accuracy, kind: .fix)
    }
    static func ids(_ samples: [R.Sample]) -> [UUID] { samples.compactMap(\.photoID) }
    static func day() -> [DateInterval] { [DateInterval(start: time(-600), duration: 86_400)] }
    static func visits(_ candidates: [RecallLandmarkCandidate], _ samples: [R.Sample], fast: [DateInterval] = [],
                       vision: R.Vision? = nil) -> [R.Visit] {
        R.recognize(.init(candidates: candidates, samples: samples, fast: fast, days: day()), vision: vision)
    }

    @Test func landmarksMeasuredSideBySideGiveTheVisitsMeasuredInTurn() {
        // Forty blocks 3 km apart, each a park with a museum and a minor statue in it, a famous square with
        // a small statue, a point-only monument and a church; stays at some, walks past others, over three days.
        var candidates: [RecallLandmarkCandidate] = [], samples: [R.Sample] = []
        var key: Int64 = 1
        func add(_ kind: OfflinePlaceClass, rank: Int, _ north: Double, _ east: Double, half: Double) {
            candidates.append(Self.landmark(key, "곳 \(key)", kind, rank: rank, at: north, east, half: half)); key += 1
        }
        for block in 0..<40 {
            let north = Double(block / 8) * 3_000, east = Double(block % 8) * 3_000
            add(.park, rank: 50 + block % 30, north, east, half: 300)
            add(.museum, rank: 70, north + 100, east + 100, half: 40)
            add(.artwork, rank: 30 + block % 50, north - 150, east - 150, half: 3)
            add(.square, rank: 75, north + 1_000, east, half: 60)
            add(.memorial, rank: 40 + block % 60, north + 1_010, east + 5, half: 2)
            candidates.append(RecallLandmarkCandidate(key: key, names: OfflineNames(name: "점 \(key)"), placeClass: .monument,
                rank: 60 + block % 40, point: Self.point(north - 1_000, east), areaSquareMetres: 0, footprint: nil)); key += 1
            add(.church, rank: 55, north - 1_000, east + 500, half: 25)
            let at = Double(block) * 90 + Double(block / 14) * 600
            switch block % 4 {
            case 0: samples += (0..<8).map { Self.photo(at + Double($0) * 4, 100 + north + Double($0), 100 + east, error: 10) }
                samples += (0..<4).map { Self.photo(at + 40 + Double($0) * 5, north - 200, east + Double($0) * 30) }
            case 1: samples += (0..<6).map { Self.photo(at + Double($0) * 3, north + 1_000 + Double($0), east + 4) }
                samples += (0..<20).map { Self.fix(at + Double($0), north + 1_002, east + 2) }
            case 2: samples += (0..<5).map { Self.photo(at + Double($0) * 6, north - 1_000 + Double($0) * 5, east) }
                samples += (0..<3).map { Self.photo(at + 35 + Double($0) * 2, north - 1_000, east + 500) }
            default: samples += (0..<6).map { Self.photo(at + Double($0) * 2, north + Double($0) * 200, east + 600) }
            }
        }
        candidates.reverse()
        let days = (0..<3).map { DateInterval(start: Self.time(-600 + Double($0) * 1_440), duration: 86_400) }
        let input = R.Input(candidates: candidates, samples: samples.reversed(), days: days)
        let touched = R.touched(input, width: 1)
        #expect(touched.count >= 50)
        #expect(R.touched(input, width: 8) == touched)
        let vision: R.Vision = { candidate, members in candidate.key % 3 == 0 ? nil : members.count % 2 == 0 }
        for asked in [nil, vision] {
            let inTurn = R.recognize(input, vision: asked, width: 1)
            #expect(inTurn.count >= 30)
            #expect(R.recognize(input, vision: asked, width: 8) == inTurn)
        }
    }

    @Test func aMonumentWalkWithADeckJumpAndIndoorDriftIsOneVisitAndTheWalkStaysOut() {
        let monument = Self.landmark(1, "기념탑", .monument, rank: 80, at: 0, 0, half: 10)
        let approach = [Self.photo(0, -600, 0), Self.photo(4, -400, 0), Self.photo(8, -200, 0)]
        let at = [Self.photo(10, 2, 1), Self.photo(14, -3, 2), Self.photo(18, 1, -4), Self.photo(25, 0, 3), Self.photo(32, 4, 0)]
        // From the deck the camera reads 900 m off; indoors the fixes drift 300 m. Each jumps out and back.
        let deck = Self.photo(27, 900, 0)
        var fixes = stride(from: 10.0, through: 35, by: 1).filter { $0 != 20 && $0 != 27 }.map { Self.fix($0, 1, 1) }
        fixes.append(Self.fix(20, 300, 0, accuracy: 50))
        let leave = [Self.photo(40, 300, 0), Self.photo(45, 700, 0)]
        let samples = approach + at + [deck] + fixes + leave
        let found = Self.visits([monument], samples)
        #expect(found.count == 1)
        let visit = try! #require(found.first)
        #expect(visit.key == 1)
        #expect(Set(visit.memberPhotoIDs) == Set(Self.ids(at + [deck])))
        #expect(visit.start == Self.time(10) && visit.end == Self.time(35))
        #expect(visit.score >= R.acceptScore)
        // The way there and away is no part of it, and no photo moved.
        #expect(Set(visit.memberPhotoIDs).isDisjoint(with: Self.ids(approach + leave)))
        #expect(samples.first { $0.photoID == deck.photoID }?.point == Self.point(900, 0))
    }

    @Test func aWalkBetweenTwoLandmarksStaysItsOwnGroupInTheItinerary() throws {
        let a = Self.landmark(1, "서쪽 기념관", .memorial, rank: 80, at: 0, 0, half: 15)
        let b = Self.landmark(2, "동쪽 기념탑", .monument, rank: 80, at: 0, 1_500, half: 15)
        let first = (0..<5).map { Self.photo(Double($0) * 4, 0, Double($0)) }
        let walk = (1...4).map { Self.photo(20 + Double($0) * 4, 0, Double($0) * 300) }
        let second = (0..<5).map { Self.photo(40 + Double($0) * 4, 0, 1_500 + Double($0)) }
        let found = Self.visits([a, b], first + walk + second)
        #expect(found.map(\.key) == [1, 2])
        #expect(Set(found[0].memberPhotoIDs) == Set(Self.ids(first)) && Set(found[1].memberPhotoIDs) == Set(Self.ids(second)))

        // In the itinerary the walk's photos are their own group between the two, so its hop stays.
        let set = RecallLandmarkVisitSet(tripID: UUID(), analysisID: nil, storeBuildID: "test", visits: found.map { visit in
            let landmark = visit.key == 1 ? a : b
            return RecallLandmarkVisit(landmarkKey: visit.key, names: landmark.names, placeClass: landmark.placeClass,
                latitude: landmark.latitude, longitude: landmark.longitude, memberPhotoIDs: visit.memberPhotoIDs, start: visit.start,
                end: visit.end, score: Int(visit.score), evidence: visit.evidence, alternatives: visit.alternatives, isConfirmed: false)
        })
        let moments = (first + walk + second).map { sample in
            TripPhotoMoment(photoID: sample.photoID!, time: sample.time,
                coordinate: try! GeoCoordinate(latitude: sample.point.latitude, longitude: sample.point.longitude),
                locationBasis: .embedded, clockRevisionID: nil, locationRevisionID: nil)
        }
        let episodes = try RecallPhotoEpisodes.groups(moments, timeZoneID: "UTC", contexts: set.contexts)
        #expect(episodes.first?.context?.title == "서쪽 기념관" && episodes.last?.context?.title == "동쪽 기념탑")
        let middle = episodes.dropFirst().dropLast()
        #expect(!middle.isEmpty && middle.allSatisfy { $0.context == nil })
        #expect(Set(middle.flatMap(\.photos).map(\.id)) == Set(Self.ids(walk)))
    }

    @Test func drivingPastACathedralIsNoVisit() {
        let cathedral = Self.landmark(1, "대성당", .cathedral, rank: 90, at: 0, 0, half: 30)
        // 13 m/s, a photo every 10 s, from 600 m before to 600 m after.
        let drive = (0...9).map { Self.photo(Double($0) / 6, 0, -600 + Double($0) * 130) }
        let fixes = (0...90).map { Self.fix(Double($0) / 60, 0, -600 + Double($0) * 13) }
        #expect(Self.visits([cathedral], drive + fixes).isEmpty)
    }

    @Test func twoStaysAtOneLandmarkAQuarterHourApartAreOneVisitUnlessTheTripWentFar() {
        let station = Self.landmark(1, "중앙역", .attraction, rank: 80, at: 0, 0, half: 40)
        let first = (0..<5).map { Self.photo(Double($0) * 2, 0, Double($0)) }
        let second = (0..<5).map { Self.photo(25 + Double($0) * 2, 0, Double($0)) }
        // Fifteen minutes on the square outside, 250 m away: still the one visit, those photos outside it.
        let outside = [Self.photo(12, 250, 0), Self.photo(17, 260, 0), Self.photo(22, 250, 10)]
        let one = Self.visits([station], first + outside + second)
        #expect(one.count == 1 && Set(one[0].memberPhotoIDs) == Set(Self.ids(first + second)))
        // A walk 800 m off and back in the same time is a trip of its own between two visits.
        let away = [Self.photo(12, 800, 0), Self.photo(17, 820, 0), Self.photo(22, 800, 10)]
        #expect(Self.visits([station], first + away + second).count == 2)
    }

    @Test func aLandmarkOnTheDailyWayIsVisitedOnlyOnTheFirstDay() {
        let castle = Self.landmark(1, "성", .castle, rank: 90, at: 0, 0, half: 50)
        let days = (0..<6).map { DateInterval(start: Self.time(Double($0) * 1440 - 600), duration: 86_400) }
        let photos = (0..<6).flatMap { day in (0..<5).map { Self.photo(Double(day) * 1440 + Double($0) * 4, 0, Double($0)) } }
        let found = R.recognize(.init(candidates: [castle], samples: photos, days: days))
        #expect(found.count == 1 && found.first?.start == Self.time(0))
        // Three days is a place the trip went back to.
        let three = photos.filter { $0.time < Self.time(3 * 1440 - 600) }
        #expect(R.recognize(.init(candidates: [castle], samples: three, days: days)).count == 3)
    }

    @Test func hoursBesideAStatueWithHardlyAPhotoAreNotAVisit() {
        let statue = RecallLandmarkCandidate(key: 1, names: OfflineNames(name: "기념비"), placeClass: .monument, rank: 80,
                                             point: Self.point(0, 0), areaSquareMetres: 0, footprint: nil)
        let fixes = stride(from: 0.0, through: 120, by: 2).map { Self.fix($0, 10, 10) }
        let few = [Self.photo(5, 5, 5), Self.photo(60, 5, 5), Self.photo(110, 5, 5)]
        #expect(Self.visits([statue], fixes + few).isEmpty)
        let many = (0..<14).map { Self.photo(Double($0) * 8, 5, 5) }
        #expect(Self.visits([statue], fixes + many).count == 1)
    }

    @Test func photosTakenDuringATrainRideAreNoVisit() {
        let monument = Self.landmark(1, "역 앞 기념탑", .monument, rank: 90, at: 0, 0, half: 10)
        let photos = (0..<6).map { Self.photo(Double($0) * 2, 0, 0) }
        let ride = DateInterval(start: Self.time(-5), end: Self.time(15))
        #expect(Self.visits([monument], photos, fast: [ride]).isEmpty)
        #expect(Self.visits([monument], photos).count == 1)
    }

    @Test func aTowerPhotographedFromTwoKilometresIsNoVisit() {
        let tower = Self.landmark(1, "전망탑", .tower, rank: 95, at: 0, 0, half: 10)
        let photos = (0..<6).map { Self.photo(Double($0) * 3, -2_000, 0, heading: 0) }
        #expect(Self.visits([tower], photos).isEmpty)
    }

    @Test func aMuseumInAParkIsTheVisitAndTheParkOnlyWhenTheRestStandsOnItsOwn() {
        let park = Self.landmark(1, "큰 공원", .park, rank: 50, at: 0, 0, half: 400)
        let museum = Self.landmark(2, "공원 박물관", .museum, rank: 70, at: 100, 100, half: 40)
        let inside = (0..<5).map { Self.photo(Double($0) * 8, 100, 100 + Double($0)) }
        let insideFixes = stride(from: 0.0, through: 40, by: 2).map { Self.fix($0, 100, 100) }
        // Ten minutes outside by the door, then no more: the park is no visit, those photos go with the museum.
        let door = [Self.photo(43, 200, 100), Self.photo(48, 210, 110)]
        let short = Self.visits([park, museum], inside + insideFixes + door)
        #expect(short.map(\.key) == [2])
        #expect(Set(short[0].memberPhotoIDs) == Set(Self.ids(inside + door)))

        // Half an hour across the park afterwards is a park visit of its own.
        let stroll = (0..<6).map { Self.photo(60 + Double($0) * 6, -250, -250 + Double($0) * 10) }
        let strollFixes = stride(from: 58.0, through: 92, by: 2).map { Self.fix($0, -250, -250 + ($0 - 58)) }
        let walkOver = [Self.fix(45, 0, 0), Self.fix(50, -100, -100), Self.fix(55, -200, -200)]
        let long = Self.visits([park, museum], inside + insideFixes + walkOver + stroll + strollFixes)
        #expect(long.map(\.key) == [2, 1])
        #expect(Set(long[1].memberPhotoIDs) == Set(Self.ids(stroll)))
    }

    @Test func aTallMonumentIsVisitedFromAroundItsSmallFootprint() {
        let obelisk = Self.landmark(1, "오벨리스크", .obelisk, rank: 90, at: 0, 0, half: 8)
        let around = (0..<6).map { Self.photo(Double($0) * 4, 75 * cos(Double($0)), 75 * sin(Double($0))) }
        #expect(Self.visits([obelisk], around).map(\.key) == [1])
        // The same photos 75 m from a small museum's centre are outside it, and too far from it.
        let museum = Self.landmark(2, "작은 박물관", .museum, rank: 90, at: 0, 0, half: 8)
        #expect(Self.visits([museum], around).isEmpty)
    }

    @Test func aMinorStatueInAFamousSquareGivesTheSquare() {
        let square = Self.landmark(1, "큰 광장", .square, rank: 90, at: 0, 0, half: 60)
        let statue = RecallLandmarkCandidate(key: 2, names: OfflineNames(name: "기마상"), placeClass: .artwork, rank: 40,
                                             point: Self.point(0, 0), areaSquareMetres: 0, footprint: nil)
        let photos = (0..<8).map { Self.photo(Double($0) * 3, Double($0 % 3) * 15 - 15, Double($0 % 4) * 10 - 15) }
        let found = Self.visits([square, statue], photos)
        #expect(found.map(\.key) == [1])
        #expect(found.first?.alternatives.map(\.key) == [2])
    }

    /// Another landmark offered instead reads as the visit's own name does: in the reader's language,
    /// else by its own name, never by an English stand-in; an alternative kept before its names were
    /// recorded reads by the name it was kept by.
    @Test func anAlternativeReadsInTheReadersLanguageElseByItsOwnName() throws {
        let square = Self.landmark(1, "큰 광장", .square, rank: 90, at: 0, 0, half: 60)
        let statue = RecallLandmarkCandidate(key: 2, names: OfflineNames(name: "Statua Equestre", en: "Equestrian Statue"), placeClass: .artwork, rank: 40,
                                             point: Self.point(0, 0), areaSquareMetres: 0, footprint: nil)
        let photos = (0..<8).map { Self.photo(Double($0) * 3, Double($0 % 3) * 15 - 15, Double($0 % 4) * 10 - 15) }
        let other = try #require(Self.visits([square, statue], photos).first?.alternatives.first)
        #expect(other.key == 2 && other.names == statue.names)
        #expect(other.shownName == statue.names.shown)
        #expect(OfflineNames(name: "Statua Equestre", en: "Equestrian Statue").preferred(AppLanguage.placeNameLanguages(english: false)) == "Statua Equestre")
        let kept = try JSONDecoder().decode(LandmarkVisitRecognizer.Alternative.self,
                                            from: Data(#"{"key":3,"name":"옛 이름","latitude":10,"longitude":20,"score":5}"#.utf8))
        #expect(kept.names == nil && kept.shownName == "옛 이름")
    }

    @Test func aStatueLessKnownThanItsParkNamesNothing() {
        let park = Self.landmark(1, "광장 공원", .park, rank: 60, at: 0, 0, half: 200)
        let statue = RecallLandmarkCandidate(key: 2, names: OfflineNames(name: "작은 동상"), placeClass: .artwork, rank: 45,
                                             point: Self.point(0, 0), areaSquareMetres: 0, footprint: nil)
        // Fourteen minutes: too short for the park, and the statue is not what the stay was.
        let photos = (0..<8).map { Self.photo(Double($0) * 2, Double($0 % 3) * 10, Double($0 % 2) * 10) }
        #expect(Self.visits([park, statue], photos).isEmpty)
        // Alone, a statue that well known is the stay.
        #expect(Self.visits([statue], photos).map(\.key) == [2])
    }

    @Test func aPlaceMappedOnlyAsAPointMustBeWellKnown() {
        func spot(_ rank: Int) -> RecallLandmarkCandidate {
            RecallLandmarkCandidate(key: 1, names: OfflineNames(name: "명물"), placeClass: .attraction, rank: rank,
                                    point: Self.point(0, 0), areaSquareMetres: 0, footprint: nil)
        }
        let photos = (0..<8).map { Self.photo(Double($0) * 4, Double($0 % 3) * 5, 0) }
        #expect(Self.visits([spot(30)], photos).isEmpty)
        #expect(Self.visits([spot(60)], photos).map(\.key) == [1])
    }

    @Test func aShortStopInTheBuildingNextToAParkIsNotPartOfThePark() {
        let park = Self.landmark(1, "강변 공원", .park, rank: 60, at: 0, 0, half: 300)
        let hall = Self.landmark(2, "전시관", .attraction, rank: 70, at: 0, 345, half: 30)
        let before = (0..<6).map { Self.photo(Double($0) * 5, 0, 200 + Double($0)) }
        let inside = (0..<4).map { Self.photo(28 + Double($0) * 2, 0, 345 + Double($0)) }
        let after = (0..<6).map { Self.photo(38 + Double($0) * 5, 0, 200 + Double($0)) }
        let found = Self.visits([park, hall], before + inside + after)
        #expect(found.map(\.key) == [1, 2, 1])
        #expect(Set(found[1].memberPhotoIDs) == Set(Self.ids(inside)))
    }

    @Test func photosInsideABuildingAreNotAtTheFountainOutsideIt() {
        let museum = Self.landmark(1, "미술관", .museum, rank: 60, at: 0, 0, half: 30)
        let fountain = RecallLandmarkCandidate(key: 2, names: OfflineNames(name: "분수"), placeClass: .artwork, rank: 80,
                                               point: Self.point(0, 50), areaSquareMetres: 0, footprint: nil)
        let photos = (0..<8).map { Self.photo(Double($0) * 5, Double($0 % 3) * 5, 15 + Double($0 % 2) * 5) }
        #expect(Self.visits([museum, fountain], photos).map(\.key) == [1])
    }

    @Test func aMinorChurchWithOnePhotoIsNoVisit() {
        let church = Self.landmark(1, "작은 교회", .church, rank: 30, at: 0, 0, half: 15)
        let photo = [Self.photo(5, 0, 0)]
        let fixes = stride(from: 0.0, through: 20, by: 1).map { Self.fix($0, 0, 0) }
        #expect(Self.visits([church], photo + fixes).isEmpty)
    }

    @Test func whereTheCameraPointedSettlesTwoEqualNeighbours() {
        let south = Self.landmark(1, "남쪽 동상", .monument, rank: 100, at: -40, 0, half: 10)
        let north = Self.landmark(2, "북쪽 동상", .monument, rank: 100, at: 40, 0, half: 10)
        let photos = (0..<8).map { Self.photo(Double($0) * 3, 0, 0, error: 40, heading: 2) }
        let found = Self.visits([south, north], photos)
        #expect(found.map(\.key) == [2])
        #expect(found.first?.evidence.headingHits == 8)
        #expect(found.first?.alternatives.map(\.key) == [1])
    }

    @Test func aGuessInTheGrayBandShowsOnlyWhenTheLocalModelSaysYes() {
        let statue = Self.landmark(1, "동상", .monument, rank: 40, at: 0, 0, half: 10)
        let photos = [Self.photo(0, 0, 0), Self.photo(3, 0, 1), Self.photo(6, 1, 0)]
        #expect(Self.visits([statue], photos).isEmpty)
        let yes = Self.visits([statue], photos) { candidate, asked in candidate.key == 1 && asked.count == 3 }
        #expect(yes.count == 1 && yes.first?.evidence.vision == true)
        #expect(Self.visits([statue], photos) { _, _ in false }.isEmpty)
    }

    @Test func manyLandmarksGiveTheSameVisitsAndAskTheSameQuestionsAtEveryWidth() {
        // Twenty-four scenes 3 km apart, half an hour each: a museum in a park, a minor statue in a square,
        // a gray-band statue, a one-photo stay by a well-known tower, two equal neighbours, a plain monument.
        var candidates: [RecallLandmarkCandidate] = [], samples: [R.Sample] = []
        for scene in 0..<24 {
            let east = Double(scene) * 3_000, begin = Double(scene) * 35, key = Int64(scene) * 10
            switch scene % 6 {
            case 0:
                candidates += [Self.landmark(key + 1, "공원 \(scene)", .park, rank: 50, at: 0, east, half: 400),
                               Self.landmark(key + 2, "박물관 \(scene)", .museum, rank: 70, at: 100, east + 100, half: 40)]
                samples += (0..<5).map { Self.photo(begin + Double($0) * 6, 100, east + 100 + Double($0)) }
                samples += stride(from: 0.0, through: 30, by: 2).map { Self.fix(begin + $0, 100, east + 100) }
            case 1:
                candidates += [Self.landmark(key + 1, "광장 \(scene)", .square, rank: 90, at: 0, east, half: 60),
                               RecallLandmarkCandidate(key: key + 2, names: OfflineNames(name: "기마상 \(scene)"), placeClass: .artwork,
                                   rank: 40, point: Self.point(0, east), areaSquareMetres: 0, footprint: nil)]
                samples += (0..<8).map { Self.photo(begin + Double($0) * 3, Double($0 % 3) * 15 - 15, east + Double($0 % 4) * 10 - 15) }
            case 2:
                candidates.append(Self.landmark(key + 1, "동상 \(scene)", .monument, rank: 40, at: 0, east, half: 10))
                samples += [Self.photo(begin, 0, east), Self.photo(begin + 3, 0, east + 1), Self.photo(begin + 6, 1, east)]
            case 3:
                candidates.append(Self.landmark(key + 1, "탑 \(scene)", .tower, rank: 80, at: 0, east, half: 10))
                samples.append(Self.photo(begin + 5, 0, east, heading: 0))
                samples += stride(from: 0.0, through: 20, by: 1).map { Self.fix(begin + $0, 0, east) }
            case 4:
                candidates += [Self.landmark(key + 1, "남쪽 \(scene)", .monument, rank: 100, at: -40, east, half: 10),
                               Self.landmark(key + 2, "북쪽 \(scene)", .monument, rank: 100, at: 40, east, half: 10)]
                samples += (0..<8).map { Self.photo(begin + Double($0) * 3, 0, east, error: 40) }
            default:
                candidates.append(Self.landmark(key + 1, "기념탑 \(scene)", .monument, rank: 80, at: 0, east, half: 10))
                samples += (0..<6).map { Self.photo(begin + Double($0) * 4, Double($0 % 2) * 3, east + Double($0 % 3) * 2) }
            }
        }
        let input = R.Input(candidates: candidates, samples: samples, days: Self.day())
        func run(_ width: Int) -> ([R.Visit], [Int64]) {
            let asked = AskedKeys()
            let found = R.recognize(input, width: width) { candidate, members in
                asked.add(candidate.key)
                return candidate.key % 20 == 1 ? true : (candidate.key % 3 == 0 ? false : nil)
            }
            return (found, asked.keys)
        }
        let (plain, plainAsked) = run(1)
        #expect(plain.count >= 12 && plainAsked.count >= 8)
        for width in [4, 8] {
            let (found, asked) = run(width)
            #expect(found == plain)
            #expect(asked == plainAsked)
        }
    }

    // MARK: Owner answers

    static func visit(_ key: Int64, _ name: String, _ members: [UUID], confirmed: Bool = false) -> RecallLandmarkVisit {
        RecallLandmarkVisit(landmarkKey: key, names: OfflineNames(name: name), placeClass: .monument, latitude: 10, longitude: 20,
            memberPhotoIDs: members, start: time(0), end: time(20), score: 70,
            evidence: .init(dwellSeconds: 1200, photos: members.count, insideFraction: 1, headingHits: 0, vision: nil),
            alternatives: [.init(key: 9, name: "옆 성당", latitude: 10.001, longitude: 20, score: 50)], isConfirmed: confirmed)
    }

    @Test func aRejectedLandmarkStaysRejectedWhenTheTripIsWorkedOutAgain() {
        let photos = (0..<6).map { _ in UUID() }
        let visit = Self.visit(1, "기념탑", Array(photos[0..<4]))
        let answer = LandmarkVisitAnswer(tripID: UUID(), visit: visit, decision: .rejected)
        #expect(LandmarkVisitAnswer.apply([answer], to: [visit], photoTimes: [:]).isEmpty)
        // Worked out again with a photo more: still the same photos (Jaccard 0.8), still rejected.
        let again = Self.visit(1, "기념탑", Array(photos[0..<5]))
        #expect(LandmarkVisitAnswer.apply([answer], to: [again], photoTimes: [:]).isEmpty)
        // Another landmark for those photos is not what was rejected.
        let other = Self.visit(2, "다른 탑", Array(photos[0..<4]))
        #expect(LandmarkVisitAnswer.apply([answer], to: [other], photoTimes: [:]).map(\.landmarkKey) == [2])
    }

    @Test func aConfirmedVisitStaysWhenTheThresholdsWouldDropIt() {
        let photos = (0..<4).map { _ in UUID() }
        let times = Dictionary(uniqueKeysWithValues: photos.enumerated().map { ($0.element, Self.time(Double($0.offset))) })
        let visit = Self.visit(1, "기념탑", photos)
        let answer = LandmarkVisitAnswer(tripID: UUID(), visit: visit, decision: .confirmed)
        #expect(LandmarkVisitAnswer.apply([answer], to: [visit], photoTimes: times).first?.isConfirmed == true)
        // Recalculated with stricter rules, the recogniser finds nothing; the owner's answer brings it back.
        let kept = LandmarkVisitAnswer.apply([answer], to: [], photoTimes: times)
        #expect(kept.count == 1 && kept[0].isConfirmed && kept[0].title == "기념탑" && kept[0].memberPhotoIDs == photos)
        #expect(kept[0].start == Self.time(0) && kept[0].end == Self.time(3))
    }

    @Test func anAnswerCoversTheVisitSharingHalfItsPhotosAndTheLatestWins() {
        let photos = (0..<8).map { _ in UUID() }
        let answered = Self.visit(1, "기념탑", Array(photos[0..<4]))
        let rejected = LandmarkVisitAnswer(tripID: UUID(), visit: answered, decision: .rejected, decidedAt: Self.time(0))
        // 2 of 8 photos in common: another visit, untouched.
        let apart = Self.visit(1, "기념탑", Array(photos[2..<8]))
        #expect(LandmarkVisitAnswer.apply([rejected], to: [apart], photoTimes: [:]).count == 1)
        // 3 of 5: the same visit.
        let close = Self.visit(1, "기념탑", [photos[0], photos[1], photos[2], photos[5]])
        #expect(LandmarkVisitAnswer.apply([rejected], to: [close], photoTimes: [:]).isEmpty)
        // A later 대신 replaces the rejection and names the other landmark, as confirmed.
        let chose = LandmarkVisitAnswer(tripID: UUID(), visit: answered,
            decision: .chose(key: 9, name: "옆 성당", latitude: 10.001, longitude: 20), decidedAt: Self.time(10))
        let named = LandmarkVisitAnswer.apply([rejected, chose], to: [close], photoTimes: [:])
        #expect(named.count == 1 && named[0].landmarkKey == 9 && named[0].title == "옆 성당" && named[0].isConfirmed)
        #expect(named[0].latitude == 10.001 && named[0].alternatives.isEmpty)
        #expect(LandmarkVisitAnswer.effective([rejected, chose]) == [chose])
    }

    @Test func aLandmarkReplacedAndThenTheReplacementRejectedBothStayDown() {
        let photos = (0..<4).map { _ in UUID() }
        let first = Self.visit(1, "기념탑", photos)
        let chose = LandmarkVisitAnswer(tripID: UUID(), visit: first, decision: .chose(key: 9, name: "옆 성당", latitude: 10.001, longitude: 20),
            decidedAt: Self.time(0), chosen: (OfflineNames(name: "Side Church", ko: "옆 성당", en: "Side Church"), .church))
        let named = LandmarkVisitAnswer.apply([chose], to: [first], photoTimes: [:])
        #expect(named.map(\.landmarkKey) == [9] && named[0].names.en == "Side Church" && named[0].placeClass == .church)
        // Then 여기가 아니에요 on the chosen one.
        let rejected = LandmarkVisitAnswer(tripID: UUID(), visit: named[0], decision: .rejected, decidedAt: Self.time(10))
        #expect(LandmarkVisitAnswer.apply([chose, rejected], to: named, photoTimes: [:]).isEmpty)
        // Recalculated, the recogniser names the photos as the first landmark again, with a photo more:
        // the owner already turned it down by choosing another.
        let again = Self.visit(1, "기념탑", photos + [UUID()])
        #expect(LandmarkVisitAnswer.apply([chose, rejected], to: [again], photoTimes: [:]).isEmpty)
        // A visit that holds the photos better than the rejected one does not shield it.
        let bigger = Self.visit(2, "광장", photos + (0..<4).map { _ in UUID() })
        let both = LandmarkVisitAnswer.apply([chose, rejected], to: [again, bigger], photoTimes: [:])
        #expect(both.map(\.landmarkKey) == [2])
        // 맞아요 on it later takes the rejection back.
        let confirmed = LandmarkVisitAnswer(tripID: UUID(), visit: again, decision: .confirmed, decidedAt: Self.time(20))
        #expect(LandmarkVisitAnswer.apply([chose, rejected, confirmed], to: [again], photoTimes: [:]).map(\.landmarkKey) == [1])
    }

    @Test func aConfirmedVisitTheRecalculationGaveAnotherLandmarkKeepsItsOwnNamesAndKind() {
        let photos = (0..<4).map { _ in UUID() }
        let visit = RecallLandmarkVisit(landmarkKey: 1, names: OfflineNames(name: "Monument", ko: "기념탑", en: "Monument"), placeClass: .monument,
            latitude: 10, longitude: 20, memberPhotoIDs: photos, start: Self.time(0), end: Self.time(20), score: 70,
            evidence: .init(dwellSeconds: 1200, photos: 4, insideFraction: 1, headingHits: 0, vision: nil), alternatives: [], isConfirmed: false)
        let answer = LandmarkVisitAnswer(tripID: UUID(), visit: visit, decision: .confirmed)
        let other = Self.visit(2, "공원", photos)
        let kept = LandmarkVisitAnswer.apply([answer], to: [other], photoTimes: [:])
        #expect(kept.count == 1 && kept[0].landmarkKey == 1 && kept[0].names.en == "Monument" && kept[0].placeClass == .monument)
    }

    @Test func aHotelBesideACathedralForThreeNightsIsNoVisit() {
        // A famous cathedral 100 m square; the hotel 40 m east of its east wall.
        let cathedral = Self.landmark(1, "대성당", .cathedral, rank: 100, at: 0, 0, half: 50)
        var samples: [R.Sample] = [], nights: [DateInterval] = [], days: [DateInterval] = []
        for night in 0..<3 {
            let evening = Double(night) * 24 * 60 + 18 * 60
            // In at 18:00, out at 09:00: fixes every 10 minutes and six photos from the room.
            nights.append(DateInterval(start: Self.time(evening), end: Self.time(evening + 15 * 60)))
            samples += stride(from: evening, through: evening + 15 * 60, by: 10).map { Self.fix($0, Double(Int($0) % 7) - 3, 90, accuracy: 25) }
            samples += (0..<6).map { Self.photo(evening + 30 + Double($0) * 120, Double($0) - 3, 90) }
        }
        for day in 0..<4 { days.append(DateInterval(start: Self.time(Double(day) * 24 * 60 - 6 * 60), duration: 86_400)) }
        #expect(R.recognize(.init(candidates: [cathedral], samples: samples, days: days, nights: nights)).isEmpty)
        // Without the night stays known, fifteen hours beside it with a handful of photos still name nothing.
        #expect(R.recognize(.init(candidates: [cathedral], samples: samples, days: days)).isEmpty)

        // An evening hour in the room with eight photos: only the night stay tells it from a visit.
        let evening: Double = 18 * 60
        let room: [R.Sample] = stride(from: evening, through: evening + 60, by: 5).map { Self.fix($0, 0, 90, accuracy: 25) }
            + (0..<8).map { (index: Int) -> R.Sample in Self.photo(evening + Double(index) * 8, 0, 90) }
        let stay = [DateInterval(start: Self.time(evening), end: Self.time(evening + 15 * 60))]
        #expect(R.recognize(.init(candidates: [cathedral], samples: room, days: days, nights: stay)).isEmpty)
        #expect(R.recognize(.init(candidates: [cathedral], samples: room, days: days)).count == 1)

        // An hour inside the cathedral on one of those days is a visit.
        let morning: Double = 3 * 24 * 60 + 11 * 60
        let insidePhotos: [R.Sample] = (0..<6).map { (index: Int) -> R.Sample in
            Self.photo(morning + Double(index) * 8, Double(index) * 5 - 10, -10)
        }
        let insideFixes: [R.Sample] = stride(from: morning, through: morning + 60, by: 2).map { Self.fix($0, 0, -10) }
        let inside = insidePhotos + insideFixes
        let visited = R.recognize(.init(candidates: [cathedral], samples: samples + inside, days: days, nights: nights))
        #expect(visited.count == 1 && Set(visited[0].memberPhotoIDs) == Set(Self.ids(inside)))
    }
}

/// Landmark visits through a real library, with a tiny place store built from GeoJSON in the test.
struct LandmarkVisitLibraryTests {
    @Test func visitsAreFoundAtRecalculationAnsweredAndKeptWithoutTheStore() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        for (index, wall) in ["23:15:30", "23:18:30", "23:21:30", "23:24:30", "23:27:30"].enumerated() {
            _ = try fixture.photo("Visit\(index).jpg", wallTime: "2026:06:14 \(wall)")
        }
        let library = try LibrarySession.create(at: fixture.library, title: "Landmarks")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let photos = try await library.snapshot().photos
        let trip = try await library.saveTrip(title: "Landmarks", start: OfflinePlaceNameTests.start,
            end: OfflinePlaceNameTests.start.addingTimeInterval(86_400), timeZoneID: "UTC", photoIDs: photos.map(\.id), evidenceSourceIDs: [])
        let tripID = trip.trip.id
        let spot = try #require(try await library.tripWorkspace(tripID: tripID).photos.first?.coordinate)
        let s = spot.latitude - 0.0002, w = spot.longitude - 0.0002, n = spot.latitude + 0.0002, e = spot.longitude + 0.0002
        let tags = ["historic": "monument", "name": "Test Monument", "name:ko": "시험 기념탑", "wikidata": "Q1", "wikipedia": "en:Test",
                    "name:fr": "Monument", "name:de": "Denkmal", "name:ja": "記念塔", "name:es": "Monumento"]
        let folder = try OfflinePlaceStoreTests.folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let (store, _) = try OfflinePlaceStoreTests.build(places: [
            OfflinePlaceStoreTests.feature("way", 21, tags, rings: [[(s, w), (s, e), (n, e), (n, w), (s, w)]]),
        ], in: folder)

        // No store and nothing kept: nothing, and no throw.
        #expect(try await library.recognizeLandmarkVisits(tripID: tripID, places: nil) == nil)
        let set = try #require(try await library.recognizeLandmarkVisits(tripID: tripID, places: store))
        #expect(set.visits.count == 1)
        let visit = try #require(set.visits.first)
        #expect(visit.title == "시험 기념탑" && Set(visit.memberPhotoIDs) == Set(photos.map(\.id)) && !visit.isConfirmed)
        #expect(set.storeBuildID == store.buildID && set.recognizerVersion == LandmarkVisitRecognizer.version)
        #expect(try await library.landmarkVisitIntervals(tripID: tripID) == [DateInterval(start: visit.start, end: visit.end)])

        // The itinerary groups those photos under the landmark.
        let workspace = try await library.tripWorkspace(tripID: tripID)
        let contexts = try RecallPhotoEpisodeContext.sources(in: workspace, reviews: [], landmarks: set)
        let episodes = try RecallPhotoEpisodes.groups(workspace.photos, timeZoneID: "UTC", contexts: contexts)
        #expect(episodes.count == 1 && episodes.first?.context?.title == "시험 기념탑" && episodes.first?.context?.basis == .landmarkVisit)

        // Without the store, or with it unplugged, the kept landmarks give the same visits and nothing throws.
        #expect(try await library.recognizeLandmarkVisits(tripID: tripID, places: nil)?.visits == set.visits)
        try FileManager.default.removeItem(at: store.url)
        #expect(try await library.recognizeLandmarkVisits(tripID: tripID, places: store)?.visits == set.visits)

        // 맞아요 shows it as the owner's, and stays through a recalculation.
        let confirmed = try #require(try await library.answerLandmarkVisit(tripID: tripID, visitID: visit.id, decision: .confirmed))
        #expect(confirmed.visits.first?.isConfirmed == true)
        #expect(try await library.recognizeLandmarkVisits(tripID: tripID, places: nil)?.visits.first?.isConfirmed == true)
        // 여기가 아니에요: gone, and still gone after the next recalculation.
        let rejected = try #require(try await library.answerLandmarkVisit(tripID: tripID, visitID: visit.id, decision: .rejected))
        #expect(rejected.visits.isEmpty)
        #expect(try await library.recognizeLandmarkVisits(tripID: tripID, places: nil)?.visits.isEmpty == true)
        #expect(try await library.recallLandmarkVisits(tripID: tripID)?.visits.isEmpty == true)
    }

    /// A store built again with a name it lacked: the kept landmark and its visit take it, by key, and the
    /// owner's answer stays.
    /// A camera tagging through a phone link keeps writing the last place it had a position (inside one
    /// monument) every minute for forty minutes, while the phone, moving on, records its photos at another
    /// monument 250 m away. Read as evidence, the repeated reading made a stay at the first monument that
    /// took in the phone's photos as brief jumps out and back. It is set aside on the map, so it makes no
    /// visit: the camera's photos join, and count for, the visit where the phone's own readings are.
    @Test func aCameraRepeatingAnOldPositionMakesNoVisitThereAndJoinsTheVisitWhereTheOtherReadingsAre() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let h = PhotoGPSEvidenceTests()
        let here = (0.001, 0.001), there = (0.00325, 0.001)
        for step in 0...7 {
            _ = try h.photo(f, "P\(step).jpg", time: String(format: "2026:06:14 10:%02d:00", 6 * step),
                coordinate: (here.0, here.1 - 0.0002 + Double(step) * 0.00005), camera: "Phone", horizontalError: 10)
        }
        for minute in 1...41 {
            _ = try h.photo(f, "C\(minute).jpg", time: String(format: "2026:06:14 10:%02d:30", minute), coordinate: there, camera: "Camera")
        }
        let (library, trip) = try await h.trip(f), tripID = trip.trip.id
        func ring(_ center: (Double, Double)) -> [[(Double, Double)]] {
            let (s, w, n, e) = (center.0 - 0.0003, center.1 - 0.0003, center.0 + 0.0003, center.1 + 0.0003)
            return [[(s, w), (s, e), (n, e), (n, w), (s, w)]]
        }
        func tags(_ name: String, _ q: String) -> [String: String] {
            ["historic": "monument", "name": name, "wikidata": q, "wikipedia": "en:\(name)"]
        }
        let folder = try OfflinePlaceStoreTests.folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let (store, _) = try OfflinePlaceStoreTests.build(places: [
            OfflinePlaceStoreTests.feature("way", 31, tags("Here Monument", "Q31"), rings: ring(here)),
            OfflinePlaceStoreTests.feature("way", 32, tags("There Monument", "Q32"), rings: ring(there)),
        ], in: folder)
        let set = try #require(try await library.recognizeLandmarkVisits(tripID: tripID, places: store))
        #expect(!set.visits.contains { $0.title == "There Monument" })
        let visit = try #require(set.visits.first { $0.title == "Here Monument" })
        let photos = try await library.tripWorkspace(tripID: tripID).photos
        #expect(photos.count == 8 + 41)
        #expect(Set(visit.memberPhotoIDs) == Set(photos.map(\.id)), "\(photos.filter { !visit.memberPhotoIDs.contains($0.id) }.compactMap(\.time))")
        // The camera's photos count as photos of the stay, as they would with a fresh reading there.
        #expect(visit.evidence.photos == photos.count)
    }

    @Test func landmarksTakeTheNamesOfAStoreBuiltAgain() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        for (index, wall) in ["23:15:30", "23:18:30", "23:21:30", "23:24:30", "23:27:30"].enumerated() {
            _ = try fixture.photo("Visit\(index).jpg", wallTime: "2026:06:14 \(wall)")
        }
        let library = try LibrarySession.create(at: fixture.library, title: "Landmarks")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let photos = try await library.snapshot().photos
        let trip = try await library.saveTrip(title: "Landmarks", start: OfflinePlaceNameTests.start,
            end: OfflinePlaceNameTests.start.addingTimeInterval(86_400), timeZoneID: "UTC", photoIDs: photos.map(\.id), evidenceSourceIDs: [])
        let tripID = trip.trip.id
        let spot = try #require(try await library.tripWorkspace(tripID: tripID).photos.first?.coordinate)
        let s = spot.latitude - 0.0002, w = spot.longitude - 0.0002, n = spot.latitude + 0.0002, e = spot.longitude + 0.0002
        func store(_ tags: [String: String], in name: String) throws -> OfflinePlaceStore {
            let folder = try OfflinePlaceStoreTests.folder().appending(path: name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return try OfflinePlaceStoreTests.build(places: [
                OfflinePlaceStoreTests.feature("way", 21, tags, rings: [[(s, w), (s, e), (n, e), (n, w), (s, w)]]),
            ], in: folder, meta: ["source_md5": name]).0
        }
        let tags = ["historic": "monument", "name": "Test Monument", "wikidata": "Q1", "wikipedia": "en:Test"]
        let old = try store(tags, in: "old")
        let new = try store(tags.merging(["name:ko": "시험 기념탑"]) { $1 }, in: "new")
        defer { for url in [old.url, new.url] { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) } }
        #expect(old.buildID != new.buildID)
        let set = try #require(try await library.recognizeLandmarkVisits(tripID: tripID, places: old))
        let visit = try #require(set.visits.first)
        #expect(visit.title == "Test Monument")
        _ = try await library.answerLandmarkVisit(tripID: tripID, visitID: visit.id, decision: .confirmed)

        #expect(try await library.tripsWithUnlocalizedPlaceNames(buildID: new.buildID).contains(tripID))
        #expect(try await library.renameLandmarks(tripID: tripID, places: new) == 1)
        let renamed = try #require(try await library.recallLandmarkVisits(tripID: tripID)?.visits.first)
        #expect(renamed.title == "시험 기념탑" && renamed.id == visit.id && renamed.isConfirmed)
        // Kept, it stays through a recalculation without the store, and it is not asked again.
        #expect(try await library.recognizeLandmarkVisits(tripID: tripID, places: nil)?.visits.first?.title == "시험 기념탑")
        #expect(try await library.renameLandmarks(tripID: tripID, places: new) == 0)
        #expect(try await !library.tripsWithUnlocalizedPlaceNames(buildID: new.buildID).contains(tripID))
    }

    /// Positions over more than one chunk of boxes: the chunks are asked together (and in turn by the
    /// self-check, which must agree) and the visit is found as with one chunk.
    @Test func aTripOverManyBoxesFindsItsVisitAsOneChunkWould() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        var visitFiles: [String] = []
        for (index, wall) in ["23:15:30", "23:18:30", "23:21:30", "23:24:30", "23:27:30"].enumerated() {
            visitFiles.append("Visit\(index).jpg")
            _ = try fixture.photo("Visit\(index).jpg", wallTime: "2026:06:14 \(wall)", longitudeEast: 20.2)
        }
        // 60 photos 0.011° apart going east, each in a 0.01° cell of its own.
        for index in 1...60 {
            _ = try fixture.photo("Along\(index).jpg", wallTime: String(format: "2026:06:14 10:%02d:00", index - 1), longitudeEast: 20.2 + Double(index) * 0.011)
        }
        let library = try LibrarySession.create(at: fixture.library, title: "Landmarks")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let photos = try await library.snapshot().photos
        let trip = try await library.saveTrip(title: "Landmarks", start: OfflinePlaceNameTests.start,
            end: OfflinePlaceNameTests.start.addingTimeInterval(86_400), timeZoneID: "UTC", photoIDs: photos.map(\.id), evidenceSourceIDs: [])
        let tripID = trip.trip.id
        let workspace = try await library.tripWorkspace(tripID: tripID)
        let positions = workspace.photos.compactMap(\.coordinate).map { E7Point(latitude: $0.latitude, longitude: $0.longitude) }
        #expect(LibrarySession.landmarkBoxes(around: positions).count > 50)
        let spot = try #require(workspace.photos.compactMap(\.coordinate).min { abs($0.longitude - 20.2) < abs($1.longitude - 20.2) })
        let s = spot.latitude - 0.0002, w = spot.longitude - 0.0002, n = spot.latitude + 0.0002, e = spot.longitude + 0.0002
        let folder = try OfflinePlaceStoreTests.folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let (store, _) = try OfflinePlaceStoreTests.build(places: [
            OfflinePlaceStoreTests.feature("way", 21, ["historic": "monument", "name": "Test Monument", "name:ko": "시험 기념탑", "wikidata": "Q1"],
                rings: [[(s, w), (s, e), (n, e), (n, w), (s, w)]]),
        ], in: folder)
        let set = try #require(try await library.recognizeLandmarkVisits(tripID: tripID, places: store))
        let visitIDs = Set(photos.filter { visitFiles.contains($0.filename) }.map(\.id))
        #expect(visitIDs.count == 5)
        #expect(set.visits.count == 1 && set.visits.first?.title == "시험 기념탑" && Set(set.visits.first?.memberPhotoIDs ?? []) == visitIDs)
        #expect(set.storeBuildID == store.buildID)
    }

    @Test func aStoreBuiltForAnotherAreaKeepsTheVisits() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        for (index, wall) in ["23:15:30", "23:18:30", "23:21:30", "23:24:30", "23:27:30"].enumerated() {
            _ = try fixture.photo("Visit\(index).jpg", wallTime: "2026:06:14 \(wall)")
        }
        let library = try LibrarySession.create(at: fixture.library, title: "Landmarks")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let photos = try await library.snapshot().photos
        let trip = try await library.saveTrip(title: "Landmarks", start: OfflinePlaceNameTests.start,
            end: OfflinePlaceNameTests.start.addingTimeInterval(86_400), timeZoneID: "UTC", photoIDs: photos.map(\.id), evidenceSourceIDs: [])
        let tripID = trip.trip.id
        let spot = try #require(try await library.tripWorkspace(tripID: tripID).photos.first?.coordinate)
        let s = spot.latitude - 0.0002, w = spot.longitude - 0.0002, n = spot.latitude + 0.0002, e = spot.longitude + 0.0002
        let folder = try OfflinePlaceStoreTests.folder(), other = try OfflinePlaceStoreTests.folder()
        defer { try? FileManager.default.removeItem(at: folder); try? FileManager.default.removeItem(at: other) }
        let (store, _) = try OfflinePlaceStoreTests.build(places: [
            OfflinePlaceStoreTests.feature("way", 21, ["historic": "monument", "name": "Test Monument", "wikidata": "Q1", "wikipedia": "en:Test"],
                rings: [[(s, w), (s, e), (n, e), (n, w), (s, w)]]),
        ], in: folder)
        let set = try #require(try await library.recognizeLandmarkVisits(tripID: tripID, places: store))
        #expect(set.visits.count == 1)
        // A regional store that does not reach the trip was not asked: the visits and their landmarks stay.
        func e7(_ degrees: Double) -> String { String(Int64((degrees * 1e7).rounded())) }
        let away = [spot.latitude + 5, spot.longitude + 5, spot.latitude + 6, spot.longitude + 6].map(e7).joined(separator: ",")
        let (regional, _) = try OfflinePlaceStoreTests.build(places: [], in: other, meta: ["coverage": away, "osm_base": "2026-12-01T00:00:00Z"])
        #expect(try await library.recognizeLandmarkVisits(tripID: tripID, places: regional)?.visits == set.visits)
        #expect(try await library.recognizeLandmarkVisits(tripID: tripID, places: nil)?.visits == set.visits)
    }
}

/// A trip with no visits kept gets them once, behind the screen, without waiting for a route search.
struct LandmarkVisitMissingSetTests {
    @Test func aTripWithNoVisitsKeptIsWorkedOutOnceAndAKeptSetIsLeftAlone() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        for (index, wall) in ["23:15:30", "23:18:30", "23:21:30", "23:24:30", "23:27:30"].enumerated() {
            _ = try fixture.photo("Visit\(index).jpg", wallTime: "2026:06:14 \(wall)")
        }
        let library = try LibrarySession.create(at: fixture.library, title: "Landmarks")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let photos = try await library.snapshot().photos
        let trip = try await library.saveTrip(title: "Landmarks", start: OfflinePlaceNameTests.start,
            end: OfflinePlaceNameTests.start.addingTimeInterval(86_400), timeZoneID: "UTC", photoIDs: photos.map(\.id), evidenceSourceIDs: [])
        let tripID = trip.trip.id
        let spot = try #require(try await library.tripWorkspace(tripID: tripID).photos.first?.coordinate)
        let s = spot.latitude - 0.0002, w = spot.longitude - 0.0002, n = spot.latitude + 0.0002, e = spot.longitude + 0.0002
        let tags = ["historic": "monument", "name": "Test Monument", "name:ko": "시험 기념탑", "wikidata": "Q1", "wikipedia": "en:Test",
                    "name:fr": "Monument", "name:de": "Denkmal", "name:ja": "記念塔", "name:es": "Monumento"]
        let folder = try OfflinePlaceStoreTests.folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let (store, _) = try OfflinePlaceStoreTests.build(places: [
            OfflinePlaceStoreTests.feature("way", 21, tags, rings: [[(s, w), (s, e), (n, e), (n, w), (s, w)]]),
        ], in: folder)

        // No store to ask: nothing is kept, and a later run still finds the trip without visits.
        #expect(try await library.recognizeMissingLandmarkVisits(tripID: tripID) { nil } == nil)
        #expect(try await library.recallLandmarkVisits(tripID: tripID) == nil)
        // With the store: the visits are kept.
        let set = try #require(try await library.recognizeMissingLandmarkVisits(tripID: tripID) { store })
        #expect(set.visits.count == 1)
        #expect(try await library.recallLandmarkVisits(tripID: tripID)?.visits == set.visits)
        // Visits kept: the store is not even asked.
        let asked = AskedCount()
        #expect(try await library.recognizeMissingLandmarkVisits(tripID: tripID) { asked.add(); return store } == nil)
        #expect(asked.value == 0)
        // Visits kept by an older recognizer are worked out again once, from the landmarks kept with them.
        let older = RecallLandmarkVisitSet(id: UUID(), tripID: tripID, analysisID: set.analysisID, storeBuildID: set.storeBuildID,
            recognizerVersion: LandmarkVisitRecognizer.version - 1, visits: [])
        try await library.replace(kind: "recallLandmarkVisits", tripID: tripID, with: older, id: older.id)
        let again = try #require(try await library.recognizeMissingLandmarkVisits(tripID: tripID) { asked.add(); return store })
        #expect(again.visits == set.visits && again.recognizerVersion == LandmarkVisitRecognizer.version && asked.value == 0)
        #expect(try await library.recognizeMissingLandmarkVisits(tripID: tripID) { asked.add(); return store } == nil)
        // Visits kept by an older recognizer with no landmarks kept beside them are worked out with the store, once.
        try await library.replace(kind: "recallLandmarkVisits", tripID: tripID, with: older, id: older.id)
        let database = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try database.execute("DELETE FROM entities WHERE kind='recallLandmarkCandidates'")
        let fresh = try #require(try await library.recognizeMissingLandmarkVisits(tripID: tripID) { asked.add(); return store })
        #expect(fresh.visits == set.visits && fresh.recognizerVersion == LandmarkVisitRecognizer.version && asked.value == 1)
        #expect(try await library.recognizeMissingLandmarkVisits(tripID: tripID) { asked.add(); return store } == nil)
        #expect(asked.value == 1)
        // Worked out again without the store, a kept landmark no photo comes near stays kept for a later change.
        let kept = try #require(try await library.landmarkCandidates(tripID: tripID))
        let monument = try #require(kept.candidates.first)
        let elsewhere = RecallLandmarkCandidate(key: monument.key + 4, names: monument.names, placeClass: monument.placeClass,
            rank: monument.rank, point: E7Point(latitude: spot.latitude + 0.5, longitude: spot.longitude), areaSquareMetres: 100, footprint: nil)
        let wider = RecallLandmarkCandidateSet(id: UUID(), tripID: tripID, storeBuildID: kept.storeBuildID, candidates: kept.candidates + [elsewhere])
        try await library.replace(kind: "recallLandmarkCandidates", tripID: tripID, with: wider, id: wider.id)
        try await library.replace(kind: "recallLandmarkVisits", tripID: tripID, with: older, id: older.id)
        let narrowed = try #require(try await library.recognizeLandmarkVisits(tripID: tripID, places: nil))
        #expect(narrowed.visits == set.visits)
        #expect(try await library.landmarkCandidates(tripID: tripID)?.candidates == wider.candidates)
    }
}

private final class AskedCount: @unchecked Sendable {
    private let lock = NSLock(); private var count = 0
    func add() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

private final class AskedKeys: @unchecked Sendable {
    private let lock = NSLock(); private var all: [Int64] = []
    func add(_ key: Int64) { lock.withLock { all.append(key) } }
    var keys: [Int64] { lock.withLock { all } }
}
