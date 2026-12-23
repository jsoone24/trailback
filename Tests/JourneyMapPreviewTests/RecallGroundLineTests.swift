#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
#if canImport(ImageIO)
import ImageIO
#endif
import Testing
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif
@testable import Journey
@testable import JourneyCore

/// A ride or a run the owner joined shows as one line over several moves: a mode or a 기타 name chosen for
/// one of its moves outside that line (a map's "?", 여행 > 선택한 이동) is the line's, and 기타… opens the
/// field in the row of the move heading it. Synthetic photos only.
@Suite(.serialized) @MainActor struct RecallGroundLineTests {
    private static let start = Date(timeIntervalSince1970: 1_781_395_200)

    @Test func aMoveOfALineFindsTheWholeLine() {
        let moves = (0..<6).map { _ in UUID() }
        let line = RecallGroundLine(span: DateInterval(start: Self.start, duration: 360), head: moves[0],
                                    members: moves.enumerated().map { .init(movementID: $1, requestID: $0 == 2 ? "third" : nil) })
        let other = RecallGroundLine(span: DateInterval(start: Self.start + 3_600, duration: 60), head: UUID(), members: [])
        // The third leg, shown by its request, is the line's, with all six moves and the head.
        let found = RecallGroundLine.line(holding: moves[2], requestID: "third", in: [other, line])
        #expect(found?.head == moves[0] && found?.members.count == 6)
        // The same move shown by no request, or by another one, is not that leg.
        #expect(RecallGroundLine.line(holding: moves[2], requestID: nil, in: [other, line]) == nil)
        #expect(RecallGroundLine.line(holding: UUID(), requestID: nil, in: [other, line]) == nil)
        // The board finds it on whichever day published it, and keeps the same lines without a change.
        let board = RecallGroundLineBoard()
        board.publish([other], day: "d1")
        board.publish([line], day: "d2")
        #expect(board.line(holding: moves[4], requestID: nil)?.head == moves[0])
        board.publish([], day: "d2")
        #expect(board.line(holding: moves[4], requestID: nil) == nil)
    }

    @Test func aModeChosenForOneMoveOfARideIsTheRides() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-ground-line-" + UUID().uuidString)
        let folder = root.appendingPathComponent("Photos")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // Four places 3 km apart, an hour from one to the next, each with three photos ten minutes apart.
        for place in 0..<4 {
            for shot in 0..<3 {
                try photo(folder, "P\(place)\(shot).jpg", time: String(format: "2026:06:14 %02d:%02d:00", 10 + place, shot * 10),
                          longitude: Double(place) * 0.027)
            }
        }
        let session = try LibrarySession.create(at: root.appendingPathComponent("Test.journeylibrary"), title: "합성")
        _ = try await session.reference(folder: folder, minimumAge: 0)
        let trip = try await session.saveTrip(title: "하루", start: Self.start, end: Self.start.addingTimeInterval(86_399),
            timeZoneID: "UTC", photoIDs: try await session.snapshot().photos.map(\.id), evidenceSourceIDs: [])
        _ = try await session.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        let store = ArchiveStore()
        store.session = session
        store.snapshot = try await session.snapshot()
        store.selectedTripID = trip.trip.id
        store.tripWorkspace = try await session.tripWorkspace(tripID: trip.trip.id)
        let moves = try #require(store.tripWorkspace?.analysis?.movements.map(\.id))
        try #require(moves.count >= 2)
        // The day's itinerary shows the moves as one line headed by the first.
        store.groundLines.publish([RecallGroundLine(span: DateInterval(start: Self.start, duration: 86_399), head: moves[0],
                                                    members: moves.map { .init(movementID: $0, requestID: nil) })], day: "d")
        let last = try #require(moves.last)
        // 기타… on the last move opens the field in the head's row, and 기타 is offered: every move takes it.
        #expect(store.otherFieldMove(movementID: last, request: nil) == moves[0])
        #expect(store.lineTakesOther(movementID: last, request: nil))
        // The last move chosen on the map: 여행 > 선택한 이동 > 이동 수단 saves the mode for every move of the line at once.
        store.itinerary.selectedHop = RecallSelectedHop(row: "hop:open:\(last.uuidString)@d", requests: [])
        #expect(store.selectedHopTarget?.movementID == last && store.selectedHopTakesOther)
        store.chooseSelectedHopMode(.road)
        #expect(moves.allSatisfy { store.ownerHopMode(movementID: $0, request: nil) == .road })
        #expect(store.lineHopMode(movementID: moves[0], request: nil) == .road && store.selectedHopMode == .road)
        for _ in 0..<400 where moves.contains(where: { store.hopModeHistory(movementID: $0)?.current != .road }) {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(moves.allSatisfy { store.hopModeHistory(movementID: $0)?.current == .road })
        // The head's mode taken back alone: the legs disagree, so no mode is checked, and 모름으로 두기 still
        // takes back what the others keep.
        store.chooseHopMode(nil, movementID: moves[0], request: nil)
        #expect(store.selectedHopMode == nil && store.selectedHopLeavesUnknown)
        store.chooseSelectedHopMode(nil)
        #expect(moves.allSatisfy { store.ownerHopMode(movementID: $0, request: nil) == nil } && !store.selectedHopLeavesUnknown)
        for _ in 0..<400 where moves.contains(where: { store.hopModeHistory(movementID: $0)?.current != nil }) {
            try await Task.sleep(for: .milliseconds(25))
        }
        // A move of no line keeps its choice its own.
        #expect(store.otherFieldMove(movementID: UUID(), request: nil) != moves[0])
        store.backgroundMatching.running?.cancel()
    }

    private func photo(_ folder: URL, _ name: String, time: String, longitude: Double) throws {
        let context = try #require(CGContext(data: nil, width: 32, height: 24, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.3, green: 0.4, blue: 0.6, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
        let url = folder.appendingPathComponent(name)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let metadata: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal as String: time, "OffsetTimeOriginal": "+00:00"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Synthetic camera"],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 0.0, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: longitude, kCGImagePropertyGPSLongitudeRef: "E"]]
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), metadata as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
    }
}
