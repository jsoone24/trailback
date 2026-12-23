#if canImport(PDFKit) && canImport(CoreText)
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
#if canImport(ImageIO)
import ImageIO
#endif
#if canImport(PDFKit)
import PDFKit
#endif
import Testing
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif
@testable import JourneyCore

struct BookMapTests {
    private func place(_ latitude: Double, _ longitude: Double) throws -> GeoCoordinate {
        try GeoCoordinate(latitude: latitude, longitude: longitude)
    }
    private func inside(_ frame: BookMapFrame, _ coordinate: GeoCoordinate) -> Bool {
        let position = frame.position(coordinate)
        return (0.05...0.95).contains(position.x) && (0.05...0.95).contains(position.y)
    }

    @Test func theFrameHoldsTheDayWithAMarginInTheFiguresShape() throws {
        let walk = [try place(10.00, 20.00), try place(10.02, 20.05), try place(10.01, 20.09)]
        let frame = try #require(BookMapFrame.fit(walk))
        #expect(walk.allSatisfy { inside(frame, $0) })
        #expect(abs(frame.width / frame.height - BookMapFrame.aspect) < 1e-9)
        // North is up and east is right.
        #expect(frame.position(walk[1]).y < frame.position(walk[0]).y && frame.position(walk[2]).x > frame.position(walk[0]).x)
        // A tall day is widened to the figure's shape, not cropped.
        let tall = [try place(-30, 5), try place(40, 6)]
        let tallFrame = try #require(BookMapFrame.fit(tall))
        #expect(tall.allSatisfy { inside(tallFrame, $0) })
        let nowhere = [try place(0, 0)]
        #expect(BookMapFrame.fit([]) == nil && BookMapFrame.fit(nowhere) == nil)
    }

    @Test func aDayAcrossTheAntimeridianIsOneNarrowFrame() throws {
        let crossing = [try place(-40, 178), try place(-41.5, -178.5), try place(-40.5, 179.9)]
        let frame = try #require(BookMapFrame.fit(crossing))
        #expect(frame.width < 0.03 && frame.x < 1 && frame.x + frame.width > 1)
        #expect(crossing.allSatisfy { inside(frame, $0) })
        // West of the line is left of east of it, although its longitude is the larger number.
        #expect(frame.position(crossing[0]).x < frame.position(crossing[1]).x)
        // The same crossing found from the other side gives the same frame.
        #expect(BookMapFrame.fit(Array(crossing.reversed())) == frame)
    }

    @Test func oneSpotGetsANeighbourhoodAndTheWholeGlobeGetsTheWorld() throws {
        let here = try place(48, 11)
        let spot = try #require(BookMapFrame.fit([here]))
        let metres = spot.width * 40_075_016.686 * cos(48 * Double.pi / 180)
        #expect((2500...3500).contains(metres) && inside(spot, here))
        // Two photos at the same spot are still one spot.
        #expect(BookMapFrame.fit([here, here]) == spot)
        let globe = try #require(BookMapFrame.fit([try place(10, -170), try place(40, 0), try place(-30, 120), try place(20, -60)]))
        #expect(globe.width <= 1 && globe.y >= 0 && globe.y + globe.height <= 1)
        #expect(spot.width < BookMapSnapshots.widestPicture && globe.width > BookMapSnapshots.widestPicture)
    }

    @Test func linesKeepTheThreeStylesAndTheDaysColour() throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        func moment(_ minutes: Double, _ latitude: Double, _ longitude: Double) throws -> TripPhotoMoment {
            TripPhotoMoment(photoID: UUID(), time: start.addingTimeInterval(minutes * 60), coordinate: try place(latitude, longitude),
                locationBasis: .embedded, clockRevisionID: nil, locationRevisionID: nil)
        }
        let a = try moment(0, 10.000, 20.000), b = try moment(30, 10.010, 20.010)
        let road = [a.coordinate!, try place(10.004, 20.008), b.coordinate!]
        func stored(confirmed: Bool) -> BookRouteFigure.Recorded.Stored {
            .init(start: a.time!, end: b.time!, parts: [road], confirmed: confirmed, attribution: "© OpenStreetMap contributors")
        }
        // A route matched to roads on this Mac is an inference: dashed, never the solid line.
        let matched = BookRouteFigure.lines(routes: [], photos: [a, b], recorded: .init(stored: [stored(confirmed: false)]))
        #expect(matched == [.init(stroke: .inferred, points: road)])
        // One the owner reviewed is drawn as confirmed and stands in place of the automatic line.
        let reviewed = BookRouteFigure.lines(routes: [], photos: [a, b], recorded: .init(stored: [stored(confirmed: true)]))
        #expect(reviewed == [.init(stroke: .confirmed, points: road)])
        // Without any stored line the two photos are joined as an inference in photo order.
        #expect(BookRouteFigure.lines(routes: [], photos: [a, b]).map(\.stroke) == [.inferred])

        #expect(BookRouteFigure.Stroke.confirmed.dash.isEmpty && !BookRouteFigure.Stroke.inferred.dash.isEmpty && !BookRouteFigure.Stroke.unknown.dash.isEmpty)
        #expect(BookRouteFigure.Stroke.inferred.dash != BookRouteFigure.Stroke.unknown.dash)
        let first = BookMapPlan.rgba(.confirmed, day: 1), second = BookMapPlan.rgba(.inferred, day: 2), unknown = BookMapPlan.rgba(.unknown, day: 1)
        // Solid and dashed lines of one day share its colour; days differ; unknown is a faint gray whatever the day.
        #expect(first == BookMapPlan.rgba(.inferred, day: 1) && first != second)
        #expect(unknown.red == unknown.green && unknown.green == unknown.blue && unknown.alpha < 1 && unknown == BookMapPlan.rgba(.unknown, day: 7))
        #expect(BookMapPlan.legend.map(\.stroke) == [.confirmed, .inferred, .unknown])
        // The book prints the standard map's light tone: neighbours differ, none is green (it vanishes
        // on a park) and no colour comes round again within forty days.
        for day in 1...30 {
            #expect(BookMapPlan.dayRGB(day, background: .light) != BookMapPlan.dayRGB(day + 1, background: .light))
            #expect(BookMapPlan.rgba(.confirmed, day: day) != BookMapPlan.rgba(.confirmed, day: day + 1))
        }
        for day in 1...14 {
            let c = BookMapPlan.dayRGB(day, background: .light)
            #expect(!(c.green > c.red + 0.2 && c.green > c.blue + 0.2))
            let printed = BookMapPlan.rgba(.inferred, day: day)
            #expect(Double(printed.red) == c.red && Double(printed.green) == c.green && Double(printed.blue) == c.blue)
        }
        for day in 2...40 { #expect(BookMapPlan.dayRGB(day, background: .light) != BookMapPlan.dayRGB(1, background: .light)) }
        // The page gets the palette's sRGB values unchanged, not reinterpreted as Generic RGB.
        for (stroke, day) in [(BookRouteFigure.Stroke.confirmed, 1), (.inferred, 7), (.unknown, 3)] {
            let color = BookMapPlan.cgColor(stroke, day: day), expected = BookMapPlan.rgba(stroke, day: day)
            #expect(color.colorSpace?.name == CGColorSpace.sRGB)
            #expect(color.components == [expected.red, expected.green, expected.blue, expected.alpha])
        }
    }

    private var fonts: URL { BookExportTests().fonts }
    private func picture() throws -> Data {
        let context = try #require(CGContext(data: nil, width: 80, height: 45, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.7, green: 0.85, blue: 0.7, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 80, height: 45))
        let data = NSMutableData()
        let target = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(target, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(target))
        return data as Data
    }
    private func book(osm: Bool) throws -> BookSnapshot {
        let id = UUID()
        let points = [try place(10, 20), try place(10.02, 20.05)]
        let plan = BookMapPlan(id: id, frame: try #require(BookMapFrame.fit(points)),
            lines: [.init(stroke: .inferred, day: 1, points: points), .init(stroke: .unknown, day: 2, points: points)],
            dots: points.map { .init(day: 1, coordinate: $0) }, usesOpenStreetMap: osm)
        return BookSnapshot(id: id, title: "합성 지도 책", layout: .journal, includesMap: true, createdAt: Date(), chapters: [], maps: [plan])
    }
    private func text(_ book: BookSnapshot, maps: [UUID: BookMapBackground]) throws -> (text: String, pages: Int) {
        let renderer = try BookPDFRenderer(book: book, fontDirectory: fonts, photoNames: [:], includesRetainedPreviews: false, maps: maps)
        let result = try renderer.render { _ in throw BookExportError.unavailable }
        let document = try #require(PDFDocument(data: result.data))
        return (try #require(document.string), document.pageCount)
    }

    /// A long flight is the trip map's great circle, bending toward the pole whichever way it flies,
    /// never a curve that leans south on a westbound flight.
    @Test func aLongFlightBendsTowardThePoleBothWays() throws {
        let east = try GeoCoordinate(latitude: 45, longitude: 10), west = try GeoCoordinate(latitude: 40, longitude: -70)
        for (from, to) in [(east, west), (west, east)] {
            let line = BookRouteFigure.arc(from: from, to: to)
            #expect(line.first == from && line.last == to)
            #expect((line.map(\.latitude).max() ?? 0) > max(from.latitude, to.latitude) + 3)
            #expect(line == RecallConnectorBuilder.path(from, to))
        }
        // A short hop, nearly straight on the great circle, still bends toward the pole both ways.
        let a = try GeoCoordinate(latitude: 35, longitude: 20), b = try GeoCoordinate(latitude: 35.5, longitude: 30)
        for (from, to) in [(a, b), (b, a)] {
            let line = BookRouteFigure.arc(from: from, to: to)
            #expect(line[line.count / 2].latitude > (from.latitude + to.latitude) / 2 + 0.5)
        }
    }

    @Test func aMapPagePrintsItsCreditsAndLegend() throws {
        let book = try book(osm: true)
        let plan = try #require(book.mapPlans.first)
        let page = try text(book, maps: [plan.id: BookMapBackground(image: try picture(), frame: plan.frame)])
        #expect(page.pages == 1 && page.text.contains("여행 전체 지도"))
        #expect(page.text.contains("Apple 지도 © Apple") && page.text.contains("경로 자료 © OpenStreetMap contributors"))
        #expect(page.text.contains("확인한 경로") && page.text.contains("추정한 경로") && page.text.contains("미확인 구간") && page.text.contains("사진"))
        #expect(!page.text.contains("위쪽이 북쪽") && !page.text.contains("확정") && !page.text.contains("일차입니다"))
        // Without road data from OpenStreetMap its credit is not claimed.
        let plain = try self.book(osm: false), plainPlan = try #require(plain.mapPlans.first)
        let plainPage = try text(plain, maps: [plainPlan.id: BookMapBackground(image: try picture(), frame: plainPlan.frame)])
        #expect(plainPage.text.contains("© Apple") && !plainPage.text.contains("OpenStreetMap"))
    }

    @Test func aPictureFromAnotherMapNamesItsOwnSource() throws {
        // Off the Mac the screen draws the picture from OpenStreetMap tiles and says so.
        let plain = try book(osm: false), plan = try #require(plain.mapPlans.first)
        let osm = BookMapBackground(image: try picture(), frame: plan.frame, attribution: "OpenFreeMap © OpenMapTiles © OpenStreetMap contributors")
        let page = try text(plain, maps: [plan.id: osm])
        #expect(page.text.contains("지도: OpenFreeMap © OpenMapTiles © OpenStreetMap contributors"))
        #expect(!page.text.contains("Apple"))
    }

    @Test func aMapWithoutItsPictureFallsBackToASchematicThatSaysSo() throws {
        let book = try book(osm: true)
        // No picture at all, and one that cannot be read: both still make the book.
        for maps in [[:], [book.id: BookMapBackground(image: Data([1, 2, 3]), frame: try #require(book.mapPlans.first).frame)]] {
            let page = try text(book, maps: maps)
            #expect(page.text.contains("여행 전체 지도") && page.text.contains("위쪽이 북쪽"))
            // A schematic is not Apple's map; the road data it draws keeps its credit.
            #expect(!page.text.contains("Apple") && page.text.contains("© OpenStreetMap contributors") && page.text.contains("미확인 구간"))
        }
        // A book without maps prints neither.
        let none = BookSnapshot(id: book.id, title: "합성", layout: .journal, includesMap: false, createdAt: Date(), chapters: [], maps: book.mapPlans)
        let bare = try text(none, maps: [:])
        #expect(!bare.text.contains("지도"))
    }

    private actor Counter {
        var calls = 0, running = 0, most = 0
        func enter() { calls += 1; running += 1; most = max(most, running) }
        func leave() { running -= 1 }
    }
    private func manyMaps(_ count: Int) throws -> BookSnapshot {
        let plans = try (0..<count).map { index -> BookMapPlan in
            let points = [try place(Double(index), 20), try place(Double(index) + 0.02, 20.05)]
            return BookMapPlan(id: UUID(), frame: try #require(BookMapFrame.fit(points)), lines: [], dots: [], usesOpenStreetMap: false)
        }
        return BookSnapshot(id: UUID(), title: "합성", layout: .journal, includesMap: true, createdAt: Date(), chapters: [], maps: plans)
    }

    @Test func picturesAreMadeAFewAtATimeAndKeptForTheNextPreview() async throws {
        let book = try manyMaps(12), counter = Counter(), image = try picture()
        let snapshots = BookMapSnapshots { frame in
            await counter.enter()
            try? await Task.sleep(for: .milliseconds(15))
            await counter.leave()
            return BookMapBackground(image: image, frame: frame)
        }
        let first = await snapshots.backgrounds(for: book, concurrency: 2)
        #expect(first.count == 12 && Set(first.keys) == Set(book.mapPlans.map(\.id)))
        #expect(await counter.calls == 12)
        #expect(await counter.most == 2)
        // Saving after the preview, or previewing again, makes nothing a second time.
        #expect(await snapshots.backgrounds(for: book).count == 12)
        #expect(await counter.calls == 12)
        // Only as many as the limit are kept.
        let small = BookMapSnapshots(limit: 4) { BookMapBackground(image: image, frame: $0) }
        #expect(await small.backgrounds(for: book).count == 12)
        let smallCounter = Counter()
        let refill = BookMapSnapshots(limit: 4) { frame in await smallCounter.enter(); await smallCounter.leave(); return BookMapBackground(image: image, frame: frame) }
        _ = await refill.backgrounds(for: book); _ = await refill.backgrounds(for: book)
        #expect(await smallCounter.calls == 12 + 8)
    }

    @Test func offlineStopsAskingAndCancellingStopsTheWork() async throws {
        let book = try manyMaps(20), counter = Counter(), image = try picture()
        let offline = BookMapSnapshots { _ in await counter.enter(); await counter.leave(); return nil }
        #expect(await offline.backgrounds(for: book, concurrency: 1).isEmpty)
        // Three failures with no picture: the other seventeen are not asked for.
        #expect(await counter.calls == 3)

        let slowCounter = Counter()
        let slow = BookMapSnapshots { frame in
            await slowCounter.enter()
            try? await Task.sleep(for: .seconds(30))
            await slowCounter.leave()
            return Task.isCancelled ? nil : BookMapBackground(image: image, frame: frame)
        }
        let task = Task { await slow.backgrounds(for: book, concurrency: 2) }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        // No stopwatch: a source gives a picture unless it was cancelled, and a third source is asked only when one
        // of the first two is done, so no picture and at most two sources asked is the cancel's doing.
        #expect(await task.value.isEmpty)
        #expect(await slowCounter.calls <= 2)
        // An already cancelled request to MapKit itself answers at once, without a picture.
        let cancelled = Task { () -> BookMapBackground? in
            withUnsafeCurrentTask { $0?.cancel() }
            return await BookMapSnapshots.snapshot(try #require(book.mapPlans.first).frame)
        }
        #expect(try await cancelled.value == nil)
    }

    private func covers(_ tiles: [BookMapFrame], _ frame: BookMapFrame) -> Bool {
        // Every point of a fine grid over the frame falls inside some part.
        (0...40).allSatisfy { column in (0...40).allSatisfy { row in
            let x = frame.x + frame.width * Double(column) / 40, y = frame.y + frame.height * Double(row) / 40
            return tiles.contains { tile in
                var dx = x - tile.x; dx -= floor(dx)
                return dx <= tile.width + 1e-9 && y >= tile.y - 1e-9 && y <= tile.y + tile.height + 1e-9
            }
        } }
    }

    @Test func aMapWiderThanOnePictureIsAskedForInOverlappingParts() throws {
        let aspect = BookMapFrame.aspect
        let day = BookMapFrame(x: 0.4, y: 0.3, width: 0.2, height: 0.2 / aspect)
        #expect(BookMapSnapshots.tiles(of: day) == [day])
        // An ocean crossing across the antimeridian: two parts side by side, each within one picture.
        let ocean = BookMapFrame(x: 0.75, y: 0.22, width: 0.6, height: 0.6 / aspect)
        let two = BookMapSnapshots.tiles(of: ocean)
        #expect(two.count == 2 && covers(two, ocean))
        // The whole world: a grid, because a picture is limited in height as well.
        let world = try #require(BookMapFrame.fit([try place(10, -170), try place(40, 0), try place(-30, 120), try place(20, -60)]))
        let grid = BookMapSnapshots.tiles(of: world)
        #expect(grid.count == 6 && covers(grid, world))
        for tile in two + grid {
            #expect(tile.width <= BookMapSnapshots.widestPicture && tile.height <= BookMapSnapshots.widestPicture)
            #expect(tile.x >= 0 && tile.x < 1 && tile.y >= 0 && tile.y + tile.height <= 1)
        }
        // Neighbours overlap, so a picture that comes back a little small leaves no gap.
        #expect(two[0].x + two[0].width - 1 > two[1].x)
        #expect(BookMapSnapshots.tiles(of: BookMapFrame(x: 0, y: 0, width: 1.2, height: 0.5)).isEmpty)
    }

    private func pixel(_ data: Data, _ u: Double, _ v: Double) throws -> (red: Int, green: Int, blue: Int) {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = try #require(CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        // Draw the picture so that the asked spot (from its top-left corner) lands on the one pixel.
        let width = Double(image.width), height = Double(image.height)
        context.draw(image, in: CGRect(x: -(u * width).rounded(.down), y: -((1 - v) * height).rounded(.down), width: width, height: height))
        return (Int(bytes[0]), Int(bytes[1]), Int(bytes[2]))
    }
    private func plain(red: CGFloat, green: CGFloat, blue: CGFloat) throws -> Data {
        let context = try #require(CGContext(data: nil, width: 120, height: 90, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: red, green: green, blue: blue, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 120, height: 90))
        let data = NSMutableData()
        let target = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(target, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(target))
        return data as Data
    }

    @Test func thePartsAreJoinedWhereTheirOwnAreasFall() throws {
        // West part red, east part blue, across the antimeridian; the east one came back a little south.
        let asked = BookMapFrame(x: 0.75, y: 0.2, width: 0.6, height: 0.3)
        let west = BookMapBackground(image: try plain(red: 1, green: 0, blue: 0), frame: BookMapFrame(x: 0.73, y: 0.18, width: 0.34, height: 0.34))
        let east = BookMapBackground(image: try plain(red: 0, green: 0, blue: 1), frame: BookMapFrame(x: 0.03, y: 0.23, width: 0.34, height: 0.34))
        let whole = try #require(BookMapSnapshots.joined([west, east], asked: asked))
        #expect(whole.frame == asked)
        let left = try pixel(whole.image, 0.2, 0.5), right = try pixel(whole.image, 0.8, 0.5), uncovered = try pixel(whole.image, 0.9, 0.03)
        #expect(left.red > 200 && left.blue < 60)
        #expect(right.blue > 200 && right.red < 60)
        // Where no part reached, the paper-gray of the schematic shows, not a stretched picture.
        #expect(uncovered.red > 220 && uncovered.green > 220 && uncovered.blue > 220)
        // A part that cannot be read makes no picture; the map then prints as a schematic.
        #expect(BookMapSnapshots.joined([west, BookMapBackground(image: Data([1, 2, 3]), frame: east.frame)], asked: asked) == nil)
    }

    @Test func daysMapsMadeSideBySideAreTheSameAsOneAtATime() throws {
        let start = Date(timeIntervalSince1970: 1_780_360_620)
        func chapter(_ day: Int) throws -> BookChapter {
            // Day 3 has no position and prints no map.
            var moments: [TripPhotoMoment] = []
            for index in 0..<8 {
                let time = start.addingTimeInterval(Double(day * 86_400 + index * 1_200))
                let latitude = 10 + Double(day) * 0.3 + Double(index) * 0.01
                let longitude = 20 + Double(index) * 0.02
                let coordinate: GeoCoordinate? = day == 3 ? nil : try place(latitude, longitude)
                moments.append(TripPhotoMoment(photoID: UUID(), time: time, coordinate: coordinate,
                    locationBasis: day == 3 ? .unknown : .embedded, clockRevisionID: nil, locationRevisionID: nil))
            }
            let journal = UUID()
            let sources = JournalSources(version: "test", tripRevisionID: UUID(), tripTitle: "합성 여행", photos: moments,
                knowledge: [], visits: [], routes: nil)
            let revision = JournalRevision(id: UUID(), journalID: journal, title: "합성 여행", narrative: "", photoIDs: moments.map(\.photoID),
                knowledgeIDs: [], visitIDs: [], routeIDs: nil, sources: sources, sourceSignature: nil, aiReferences: nil, cells: nil,
                origin: .starter, createdAt: start, supersedesID: nil, restoredFromID: nil)
            let journalDay = JournalDay(id: journal, tripID: UUID(), day: "2026-06-0\(day + 1)", timeZoneID: "Etc/GMT-9", createdAt: start)
            var chapter = BookChapter(day: journalDay, revision: revision, captions: [:])
            chapter.dayNumber = day + 1
            return chapter
        }
        let chapters = try (0..<6).map(chapter)
        let id = UUID()
        func described(_ plans: [BookMapPlan]) -> [String] {
            plans.map { "\($0.id) \($0.frame) \($0.lines) \($0.dots) \($0.usesOpenStreetMap) \($0.rides)" }
        }
        let plain = BookSnapshot.plans(id: id, chapters: chapters, width: 1)
        #expect(plain.count == 6 && plain.first?.id == id)
        #expect(described(BookSnapshot.plans(id: id, chapters: chapters, width: 4)) == described(plain))
        // A book of one day still has the whole trip's map, drawn from every day of the trip.
        let one = BookSnapshot.plans(id: id, chapters: [chapters[1]], trip: chapters, width: 4)
        let whole = try #require(one.first)
        #expect(one.count == 2 && whole.id == id && one[1].id == chapters[1].id)
        #expect(Set(whole.dots.compactMap(\.day)) == [1, 2, 3, 5, 6])
        #expect(BookSnapshot.plans(id: id, chapters: [chapters[1]], width: 1).count == 1)
        // The day opens with its map: in a photo book the map is on the day's first page, before its photos.
        let book = BookSnapshot(id: id, title: "합성 책", layout: .photobook, includesMap: true, createdAt: start, chapters: [chapters[1]], maps: one)
        let renderer = try BookPDFRenderer(book: book, fontDirectory: fonts, photoNames: [:], includesRetainedPreviews: false, maps: [:])
        let image = try picture()
        let result = try renderer.render { _ in .init(data: image, originalAsset: nil) }
        let document = try #require(PDFDocument(data: result.data))
        #expect(document.page(at: 0)?.string?.contains("여행 전체 지도") == true)
        #expect(document.page(at: 1)?.string?.contains("미확인 구간") == true)
        #expect(result.pageCount == 2 + chapters[1].photoIDs.count)
    }

    @Test func aLongTripsMapsAreThinnedNeverRefused() throws {
        // A day with far more recorded points than a figure can show.
        let long = try (0..<40_000).map { try place(10 + Double($0) * 1e-5, 20 + Double($0) * 1e-5) }
        let short = [try place(10, 20), try place(10.4, 20.4)]
        let lines: [BookMapPlan.Line] = [.init(stroke: .confirmed, day: 3, points: long), .init(stroke: .unknown, day: 3, points: short),
            .init(stroke: .inferred, day: 3, points: Array(long.prefix(9000)))]
        let kept = BookMapPlan.budgeted(lines, limit: BookMapPlan.dayPoints)
        #expect(kept.reduce(0) { $0 + $1.points.count } <= BookMapPlan.dayPoints)
        #expect(kept.map(\.stroke) == lines.map(\.stroke) && kept.map(\.day) == lines.map(\.day))
        for (line, original) in zip(kept, lines) {
            #expect(line.points.first == original.points.first && line.points.last == original.points.last && line.points.count >= 2)
        }
        #expect(kept[1].points == short)
        // Lines within the budget are left as they are.
        #expect(BookMapPlan.budgeted([lines[1]], limit: BookMapPlan.dayPoints) == [lines[1]])
    }
}

#endif
