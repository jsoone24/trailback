import Testing
import Foundation
@testable import JourneyCore

#if !canImport(Darwin)
/// Off the Mac a photo is read once for its completeness check, its decode and its hash. The answers must be those of the
/// three separate reads.
struct ReadOnceTests {
    private func image(_ fixture: ArchiveFixture, type: String, name: String) throws -> URL {
        let url = fixture.source.appendingPathComponent(name)
        let context = try #require(CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.3, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    @Test(arguments: ["public.png", "public.jpeg"])
    func readOnceGivesTheDecodeAndTheDigestOfTheSeparateReads(type: String) throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let file = try image(fixture, type: type, name: type == "public.png" ? "a.png" : "a.jpg")
        let once = try #require(try PhotoDecoder.decodeReadingOnce(file))
        let decoded = try PhotoDecoder.decode(file)
        #expect(once.digest == (try FileDigest.sha256(of: file)))
        #expect(once.result.metadata == decoded.metadata)
        #expect(once.result.thumbnail == decoded.thumbnail)
    }

    @Test func aTruncatedPNGIsRefusedWhenReadOnceAsWhenReadByName() throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let file = try image(fixture, type: "public.png", name: "cut.png")
        let whole = try Data(contentsOf: file)
        try whole.dropLast(20).write(to: file)
        #expect(throws: (any Error).self) { _ = try PhotoDecoder.decode(file) }
        #expect(throws: (any Error).self) { _ = try PhotoDecoder.decodeReadingOnce(file) }
    }

    @Test func theByteChecksAnswerLikeTheFileChecks() throws {
        func box(_ size: UInt64, _ kind: String, _ body: Data) -> Data {
            Data((0..<4).reversed().map { UInt8((size >> (8 * UInt64($0))) & 0xFF) }) + Data(kind.utf8) + body
        }
        let heif = box(24, "ftyp", Data("heic".utf8) + Data(repeating: 0, count: 4) + Data("mif1heic".utf8)) + box(12, "free", Data([1, 2, 3, 4]))
        for data in [heif, heif.dropLast(2), Data()] {
            let fixture = try ArchiveFixture(); defer { fixture.clean() }
            let file = fixture.source.appendingPathComponent("x.heic")
            try data.write(to: file)
            let byName = Result { try ImageContainerCompleteness.heif(file) }
            let byBytes = Result { try ImageContainerCompleteness.heif(Data(data)) }
            #expect(byName.isSuccess == byBytes.isSuccess)
        }
    }
}

private extension Result { var isSuccess: Bool { if case .success = self { return true }; return false } }
#endif
