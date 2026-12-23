import Foundation
import Testing
@testable import JourneyCore

struct RawPreviewTests {
    /// `jpeg` with its frame header saying `width` and SOF `marker`.
    static func patched(_ jpeg: Data, width: Int, marker: UInt8 = 0xC0) -> Data {
        var bytes = [UInt8](jpeg)
        var index = 2
        while index + 4 < bytes.count {
            let found = bytes[index + 1], length = Int(bytes[index + 2]) << 8 | Int(bytes[index + 3])
            if (0xC0...0xC2).contains(found) {
                bytes[index + 1] = marker
                bytes[index + 7] = UInt8(width >> 8); bytes[index + 8] = UInt8(width & 0xFF)
                break
            }
            index += 2 + length
        }
        return Data(bytes)
    }

    @Test func picksTheLargestPreviewAndSkipsSensorData() throws {
        let small = ImageMetadataReaderTests.tinyJPEG
        let large = Self.patched(small, width: 300)
        let lossless = Self.patched(small, width: 9000, marker: 0xC3)
        var file = Data("II*\0".utf8) + Data(repeating: 0x55, count: 100)
        file += small + Data([0xFF, 0xD8, 0x00, 0x12]) + large + Data(repeating: 0xFF, count: 7) + lossless + Data(repeating: 0, count: 50)
        let candidates = RawPreview.candidates(file)
        #expect(candidates.map(\.width) == [8, 300])
        #expect(RawPreview.largestJPEG(file) == large)
        #expect(RawPreview.largestJPEG(Data(repeating: 0xFF, count: 64)) == nil)
        #expect(RawPreview.isRaw("com.adobe.raw-image") && RawPreview.isRaw("com.fuji.raw-image") && !RawPreview.isRaw("public.jpeg"))
    }

    #if !canImport(ImageIO) && canImport(CStbImage)
    @Test func aRawThumbnailComesFromItsPreview() throws {
        let file = Data("II*\0".utf8) + Data(repeating: 0, count: 40) + ImageMetadataReaderTests.tinyJPEG + Data(repeating: 0, count: 40)
        let image = try #require(RawPreviewBackend().decode(file, typeIdentifier: "com.adobe.raw-image", maxPixelSize: 640))
        #expect(image.width == 8 && image.height == 6)
    }
    #endif
}
