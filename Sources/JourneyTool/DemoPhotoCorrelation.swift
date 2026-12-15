import Foundation
import CoreGraphics
import CoreText
import ImageIO
import JourneyCore

enum DemoPhotoCorrelation {
    static func make(at root: URL) async throws {
        guard !FileManager.default.fileExists(atPath: root.path) else { throw CocoaError(.fileWriteFileExists) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let photos = root.appendingPathComponent("Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: false)
        let image = photos.appendingPathComponent("Synthetic-gate.jpg")
        try makeSign(at: image)
        let track = root.appendingPathComponent("Synthetic-gate.gpx")
        try Data("""
        <gpx creator="Journey authored synthetic"><trk><trkseg>
        <trkpt lat="10.001" lon="135.001"><time>2026-06-14T00:01:50Z</time></trkpt>
        <trkpt lat="10.00101" lon="135.00101"><time>2026-06-14T00:02:00Z</time></trkpt>
        <trkpt lat="10.00102" lon="135.00102"><time>2026-06-14T00:02:10Z</time></trkpt>
        </trkseg></trk></gpx>
        """.utf8).write(to: track, options: .withoutOverwriting)
        let library = try LibrarySession.create(at: root.appendingPathComponent("Demo.journeylibrary"), title: "Synthetic Gate Evidence")
        _ = try await library.reference(folder: photos, minimumAge: 0)
        guard let photo = try await library.snapshot().photos.first else { throw AIPhotoError.invalidContext }
        let source = try await library.importEvidence(at: track)
        let start = Date(timeIntervalSince1970: 1_781_395_200)
        let trip = try await library.saveTrip(title: "합성 Pine Gate B12 여행", start: start,
            end: start.addingTimeInterval(600), timeZoneID: "Asia/Seoul", photoIDs: [photo.id], evidenceSourceIDs: [source.id])
        _ = try await library.analyzeTrip(tripID: trip.trip.id)
        let input = try await library.prepareAIPhotoInput(photoID: photo.id, tripID: trip.trip.id)
        guard input.context.locationBasis == .embedded, input.context.observations.count == 3 else {
            throw AIPhotoError.invalidContext
        }
        let manifest = ["photoID": photo.id.uuidString, "tripID": trip.trip.id.uuidString,
                        "photoSHA256": try FileDigest.sha256(of: image), "trackSHA256": try FileDigest.sha256(of: track)]
        try JSONEncoder().encode(manifest).write(to: root.appendingPathComponent("Fixture.json"), options: .withoutOverwriting)
        print(library.url.path)
    }

    private static func makeSign(at url: URL) throws {
        guard let canvas = CGContext(data: nil, width: 1000, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw AIPhotoError.invalidImage
        }
        canvas.setFillColor(CGColor(red: 0.04, green: 0.13, blue: 0.22, alpha: 1))
        canvas.fill(CGRect(x: 0, y: 0, width: 1000, height: 600))
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 96, nil)
        let text = NSAttributedString(string: "PINE GATE B12", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)])
        canvas.textPosition = CGPoint(x: 104, y: 255)
        CTLineDraw(CTLineCreateWithAttributedString(text), canvas)
        guard let image = canvas.makeImage() else { throw AIPhotoError.invalidImage }
        try JourneyTool.writeJPEG(image, at: url, properties: [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:06:14 09:02:00", "OffsetTimeOriginal": "+09:00"],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 10.001, kCGImagePropertyGPSLatitudeRef: "N",
                                           kCGImagePropertyGPSLongitude: 135.001, kCGImagePropertyGPSLongitudeRef: "E"]
        ])
    }
}
