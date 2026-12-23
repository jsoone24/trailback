import Foundation
import Testing
@testable import JourneyCore

struct RawDNGTests {
    /// A little-endian DNG like some phones write: IFD0 a 4 x 2 uncompressed RGB preview,
    /// SubIFD 16 x 8 uncompressed 16-bit RGGB sensor data, no JPEG anywhere.
    static func phoneDNG(neutral: [Double] = [0.5, 1, 0.5]) -> Data {
        var out: [UInt8] = []
        func u16(_ v: Int) { out += [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF)] }
        func u32(_ v: Int) { u16(v & 0xFFFF); u16(v >> 16) }
        // Layout: header 8 | IFD0 at 8 (11 entries) | SubIFD | extra data | pixels.
        let ifd0Entries = 11, subEntries = 13
        let ifd0 = 8, sub = ifd0 + 2 + 12 * ifd0Entries + 4
        let extra = sub + 2 + 12 * subEntries + 4
        let neutralAt = extra, bpsAt = neutralAt + 24
        let previewAt = bpsAt + 8, cfaAt = previewAt + 4 * 2 * 3
        out += [0x49, 0x49, 42, 0]; u32(ifd0)
        func entry(_ tag: Int, _ type: Int, _ count: Int, _ value: Int) { u16(tag); u16(type); u32(count); u32(value) }
        u16(ifd0Entries)
        entry(254, 4, 1, 1); entry(256, 4, 1, 4); entry(257, 4, 1, 2); entry(258, 3, 3, bpsAt); entry(259, 3, 1, 1)
        entry(262, 3, 1, 2); entry(273, 4, 1, previewAt); entry(277, 3, 1, 3); entry(279, 4, 1, 24); entry(330, 4, 1, sub)
        entry(50706, 1, 4, 0x0401)
        u32(0)
        u16(subEntries)
        entry(254, 4, 1, 0); entry(256, 4, 1, 16); entry(257, 4, 1, 8); entry(258, 3, 1, 16); entry(259, 3, 1, 1)
        entry(262, 3, 1, 32803); entry(273, 4, 1, cfaAt); entry(277, 3, 1, 1); entry(279, 4, 1, 16 * 8 * 2)
        entry(33421, 3, 2, 2 | 2 << 16); entry(33422, 1, 4, 0x02010100); entry(50717, 3, 1, 1000); entry(50728, 5, 3, neutralAt)
        u32(0)
        for v in neutral { u32(Int(v * 1000)); u32(1000) }
        u16(8); u16(8); u16(8); u16(0)
        out += [UInt8](repeating: 200, count: 4 * 2 * 3)
        // Grey scene under a light the camera saw as half as strong in red and blue: R and B read 250, G 500.
        for y in 0..<8 { for x in 0..<16 { u16((y % 2 == 0) == (x % 2 == 0) ? 250 : 500) } }
        return Data(out)
    }

    @Test func rendersPhoneSensorDataAtHalfSize() throws {
        let dng = Self.phoneDNG()
        let image = try #require(RawDNG.render(dng, maxPixelSize: 640))
        #expect(image.width == 8 && image.height == 4)
        // White balance makes the grey neutral: R = G = B, at 0.5 linear -> 188 in sRGB.
        let p = Array(image.rgba[0..<4])
        #expect(p[0] == p[1] && p[1] == p[2] && p[3] == 255)
        #expect(abs(Int(p[1]) - 188) <= 1, "\(p)")
    }

    @Test func aSmallRequestTakesTheRGBPreview() throws {
        let image = try #require(RawDNG.render(Self.phoneDNG(), maxPixelSize: 4))
        #expect(image.width == 4 && image.height == 2)
        #expect(Array(image.rgba[0..<4]) == [200, 200, 200, 255])
    }

    @Test func refusesFilesThatAreNotTIFF() {
        #expect(RawDNG.render(Data("not a raw file".utf8), maxPixelSize: 640) == nil)
    }
}
