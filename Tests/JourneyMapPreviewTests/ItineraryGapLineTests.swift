#if canImport(AppKit)
import AppKit
#endif
#if canImport(CoreGraphics)
import CoreGraphics
#endif
#if canImport(ImageIO)
import ImageIO
#endif
import SwiftUI
import Testing
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif
@testable import Journey
@testable import JourneyCore

/// Every gap of a day's itinerary is seen at rest: a quiet line in front of the first row, between
/// rows and at the day's end, drawn in the hosted day view, and placed after the memos in front of a
/// row so the row following a memo has its line. Synthetic photos only.
@Suite(.serialized) @MainActor struct ItineraryGapLineTests {
    private static let start = Date(timeIntervalSince1970: 1_781_395_200)
    private func photo(_ folder: URL, _ name: String, hour: Int, minute: Int) throws {
        let context = try #require(CGContext(data: nil, width: 16, height: 12, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 16, height: 12))
        let destination = try #require(CGImageDestinationCreateWithURL(folder.appendingPathComponent(name) as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let metadata: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal as String: String(format: "2026:06:14 %02d:%02d:00", hour, minute),
                                             "OffsetTimeOriginal": "+00:00"],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 10.0 + Double(hour) / 10, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 20 + Double(hour) / 10, kCGImagePropertyGPSLongitudeRef: "E"]]
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), metadata as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
    }

    /// The vertical runs (in points, top down) of the rendered rows that draw anything at all.
    private func inkBands(_ host: NSView) throws -> [ClosedRange<Int>] {
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let scale = rep.pixelsHigh / Int(host.bounds.height)
        var inked: [Bool] = []
        for y in 0..<Int(host.bounds.height) {
            let py = y * scale
            inked.append(stride(from: 0, to: rep.pixelsWide, by: 2).contains { (rep.colorAt(x: $0, y: py)?.alphaComponent ?? 0) > 0.03 })
        }
        var bands: [ClosedRange<Int>] = [], open: Int?
        for (y, ink) in inked.enumerated() {
            if ink, open == nil { open = y }
            if !ink, let first = open { bands.append(first...(y - 1)); open = nil }
        }
        if let open { bands.append(open...(inked.count - 1)) }
        return bands
    }

    @Test func eachGapOfTheDayDrawsAQuietLineAtRest() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-gap-lines-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Photos")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, hour, minute) in [("A", 1, 0), ("B", 1, 5), ("C", 11, 20)] { try photo(folder, name + ".jpg", hour: hour, minute: minute) }
        let session = try LibrarySession.create(at: root.appendingPathComponent("Test.journeylibrary"), title: "기록")
        _ = try await session.reference(folder: folder, minimumAge: 0)
        let photos = try await session.snapshot().photos
        let trip = try await session.saveTrip(title: "여행", start: Self.start, end: Self.start.addingTimeInterval(86_400 - 1), timeZoneID: "UTC",
            photoIDs: photos.map(\.id), evidenceSourceIDs: [])
        let store = ArchiveStore()
        store.session = session
        store.snapshot = try await session.snapshot()
        store.navigation = "trips"
        store.selectedTripID = trip.trip.id
        store.tripWorkspace = try await session.tripWorkspace(tripID: trip.trip.id)
        let workspace = try #require(store.tripWorkspace)
        let day = try #require(try store.recallDays(for: workspace).first)
        let host = NSHostingView(rootView: ScrollView {
            RecallDayTimelineView(workspace: workspace, day: day, store: store, showsHeader: false).padding(16)
        }.frame(width: 420, height: 1400))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 1400), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.orderOut(nil) }
        // Until the hosted day has laid out its rows and stays the same from one look to the next, at most 5 s.
        var bands: [ClosedRange<Int>] = [], previous: [ClosedRange<Int>]?
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            previous = bands
            try await Task.sleep(for: .milliseconds(30)); host.layoutSubtreeIfNeeded()
            bands = try inkBands(host)
        } while (bands.count < 3 || bands != previous) && ContinuousClock.now < deadline
        // The invitation is the first ink, and the first row's time follows it. The gap line stands
        // between them, one 24-point spacing from each: no blank run between the invitation and the
        // next ink is as tall as the two spacings and the line's 22 points.
        #expect(bands.count >= 3)
        guard bands.count >= 2 else { return }
        let firstBlank = bands[1].lowerBound - bands[0].upperBound
        #expect(firstBlank < 40, "nothing drawn for \(firstBlank) points between the invitation and the first row")
        // Every blank run in the day stays shorter than the empty gap was: no gap is left unseen.
        let blanks = zip(bands, bands.dropFirst()).map { $1.lowerBound - $0.upperBound }
        #expect(blanks.allSatisfy { $0 < 70 }, "blank runs: \(blanks)")
    }

    @Test func theLineStandsAfterTheMemosInFrontOfEveryPhotoRowAndAtTheEnd() {
        #expect(RecallGapLines.pieces(row: 0, hasPhotos: true, invites: true) == [.invitation, .memos, .line])
        #expect(RecallGapLines.pieces(row: 3, hasPhotos: true, invites: false) == [.memos, .line])
        // Only the first row has the invitation.
        #expect(RecallGapLines.pieces(row: 3, hasPhotos: true, invites: true) == [.memos, .line])
        // A time zone change opening the day has the day's first line; one later has none.
        #expect(RecallGapLines.pieces(row: 0, hasPhotos: false, invites: false) == [.memos, .line])
        #expect(RecallGapLines.pieces(row: 2, hasPhotos: false, invites: false) == [.memos])
        #expect(RecallGapLines.pieces(row: nil, hasPhotos: false, invites: false) == [.memos, .line])
        // Never two lines side by side in one slot.
        for row in [nil, 0, 1] as [Int?] { for photos in [true, false] { for invites in [true, false] {
            let pieces = RecallGapLines.pieces(row: row, hasPhotos: photos, invites: invites)
            #expect(pieces.filter { $0 == .line }.count <= 1)
            #expect(pieces.last == .line || pieces.last == .memos)
        } } }
    }

    /// At rest a button is its icon alone, with no room held for a title; open, the title sits beside it.
    @Test func aLineAtRestHoldsNoRoomForTitles() {
        for (title, image) in [("글", "text.alignleft"), ("사진", "photo"), ("장소", "mappin.and.ellipse")] {
            func width(_ open: Bool, _ label: Bool = true) -> CGFloat {
                NSHostingView(rootView: Label(title, systemImage: image).labelStyle(RecallGapLabelStyle(showsTitle: open))
                    .font(ArchiveFont.caption).fixedSize()).fittingSize.width
            }
            let icon = NSHostingView(rootView: Image(systemName: image).font(ArchiveFont.caption).fixedSize()).fittingSize.width
            #expect(abs(width(false) - icon) < 1, "\(title) is \(width(false)) wide at rest, its icon \(icon)")
            #expect(width(true) > width(false) + 8, "\(title) is \(width(false)) at rest and \(width(true)) open")
        }
    }

    @Test func aLineAtRestIsQuietButNeverTransparent() {
        let rest = RecallGapLines.Look()
        #expect(!rest.isOpen && rest.ruleOpacity > 0)
        #expect(RecallGapLines.Look(hovered: true).isOpen)
        #expect(RecallGapLines.Look(focused: true).isOpen)
        #expect(RecallGapLines.Look(photosOpen: true).isOpen)
        #expect(RecallGapLines.Look(targeted: true).ruleOpacity > RecallGapLines.Look(hovered: true).ruleOpacity)
        #expect(RecallGapLines.Look(hovered: true).ruleOpacity > rest.ruleOpacity)
    }

    /// A line that shows its titles has their ink where the same line without them has only its icons, the
    /// icon colour held equal; a named line is stronger at rest but never shows titles before it is open.
    @Test func titlesShowOnlyWhileTheLineIsOpen() throws {
        func ink(titles: Bool) throws -> Int {
            let host = NSHostingView(rootView: HStack(spacing: 6) {
                ForEach([("글", "text.alignleft"), ("사진", "photo"), ("장소", "mappin.and.ellipse")], id: \.0) { Label($0.0, systemImage: $0.1) }
            }.labelStyle(RecallGapLabelStyle(showsTitle: titles)).font(ArchiveFont.caption).foregroundStyle(.primary)
                .frame(width: 360, height: 24).environment(\.colorScheme, .light))
            host.frame = CGRect(x: 0, y: 0, width: 360, height: 24)
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            var count = 0
            for y in 0..<rep.pixelsHigh { for x in 0..<rep.pixelsWide where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.1 { count += 1 } }
            return count
        }
        let bare = try ink(titles: false), titled = try ink(titles: true)
        #expect(titled > bare, "titles add ink: \(bare) icons only, \(titled) titled")
        #expect(!RecallGapLines.Look(named: true).showsTitles && !RecallGapLines.Look().showsTitles && RecallGapLines.Look(hovered: true).showsTitles)
        #expect(RecallGapLines.Look(named: true).ruleOpacity < RecallGapLines.Look(hovered: true).ruleOpacity)
    }

    /// The lines that name their buttons at rest: the day's opening one, and the one before and the one
    /// after the run holding the selected photo, wherever in the run it stands; none for a photo the day
    /// does not hold.
    @Test func aSelectedPhotoNamesTheLinesAroundItsRun() {
        let ids = (0..<7).map { _ in UUID() }
        let day = JournalPhotoDay(photoIDs: ids, groups: [Array(ids[0..<3]), Array(ids[3..<5]), Array(ids[5..<7])], times: [:])
        let runs = RecallDayRuns(day: day, runs: JournalPhotoRuns.runs(dayPhotoIDs: ids, groups: day.groups, cells: []))
        func named(_ anchor: UUID?, selected: UUID?, strip: String? = nil) -> Bool { runs.namesButtons(before: anchor, strip: strip, selected: selected) }
        // The middle photo of the middle run: the lines in front of it and after it, no other.
        #expect(named(ids[3], selected: ids[4]) && named(ids[5], selected: ids[4]))
        #expect(!named(ids[1], selected: ids[4]) && !named(nil, selected: ids[4]))
        // The middle of the first run: the day's opening line and the one after the run.
        #expect(named(ids[0], selected: ids[1]) && named(ids[3], selected: ids[1]) && !named(ids[5], selected: ids[1]))
        // The last run: the line in front of it and the day's end.
        #expect(named(ids[5], selected: ids[6]) && named(nil, selected: ids[6]) && !named(ids[3], selected: ids[6]))
        // Nothing selected: only the opening line. The extra opening line of a day that starts with something
        // other than photos, and a photo of another day, name nothing more.
        #expect(named(ids[0], selected: nil) && !named(ids[3], selected: nil) && !named(nil, selected: nil))
        #expect(!named(ids[3], selected: ids[4], strip: "start"))
        #expect(!named(UUID(), selected: ids[4]) && !named(ids[3], selected: UUID()))
    }
}
