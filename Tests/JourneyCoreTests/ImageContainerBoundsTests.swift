import Testing
import Foundation
@testable import JourneyCore

struct ImageContainerBoundsTests {
    @Test(arguments: [false, true], [false, true])
    func tiffDeclaredPixelsMustFitForBothByteOrdersAndPointerWidths(little: Bool, wide: Bool) throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let file = fixture.source.appendingPathComponent("bounds.tiff")
        let width = wide ? 8 : 4, imageOffset = wide ? 96 : 64
        var bytes = Data(little ? [73,73] : [77,77]) + integer(wide ? 43 : 42, bytes: 2, little: little)
        if wide { bytes += integer(8, bytes: 2, little: little) + integer(0, bytes: 2, little: little) }
        bytes += integer(wide ? 16 : 8, bytes: width, little: little)
        bytes += integer(2, bytes: wide ? 8 : 2, little: little)
        for (tag, value) in [(273, imageOffset), (279, 4)] {
            bytes += integer(UInt64(tag), bytes: 2, little: little) + integer(wide ? 16 : 4, bytes: 2, little: little)
            bytes += integer(1, bytes: width, little: little) + integer(UInt64(value), bytes: width, little: little)
        }
        bytes += integer(0, bytes: width, little: little)
        bytes += Data(repeating: 0, count: imageOffset - bytes.count) + Data([1,2,3,4])
        try bytes.write(to: file)
        try TIFFCompleteness.check(file) // Structural fixture, not a native decoded image.
        try bytes.dropLast(2).write(to: file)
        #expect(throws: ImageContainerCompleteness.ReadError.incomplete("TIFF")) { try TIFFCompleteness.check(file) }
        // An out-of-file IFD pointer must fail safely, including a64-bit all-ones value.
        var outside = bytes
        let pointer = wide ? 8 : 4
        outside.replaceSubrange(pointer..<(pointer + width), with: Data(repeating: 255, count: width))
        try outside.write(to: file)
        #expect(throws: ImageContainerCompleteness.ReadError.incomplete("TIFF")) { try TIFFCompleteness.check(file) }
    }

    @Test func pngEmbeddedEndBytesDoNotCloseAChunkAndTrailerDoesNotHideMissingCRC() throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let file = fixture.source.appendingPathComponent("bounds.png")
        let end = chunk("IEND", Data())
        let partial = Data([137,80,78,71,13,10,26,10]) + chunk("IHDR", Data(repeating: 0, count: 13)) + chunk("IDAT", end)
        try partial.write(to: file)
        #expect(throws: ImageContainerCompleteness.ReadError.incomplete("PNG")) { try ImageContainerCompleteness.png(file) }
        let complete = partial + end
        try (complete + Data("trailer".utf8)).write(to: file)
        try ImageContainerCompleteness.png(file) // Header/extent test only; CRC/pixels are deliberately not validated here.
        try complete.dropLast(2).write(to: file)
        #expect(throws: ImageContainerCompleteness.ReadError.incomplete("PNG")) { try ImageContainerCompleteness.png(file) }
    }

    @Test func heifLargeAndToEndBoxesAreBoundedWithoutIntegerOverflow() throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let file = fixture.source.appendingPathComponent("bounds.heic")
        let type = integer(24, bytes: 4) + Data("ftypheic".utf8) + Data(repeating: 0, count: 4) + Data("mif1heic".utf8)
        let extended = integer(1, bytes: 4) + Data("free".utf8) + integer(20, bytes: 8) + Data([1,2,3,4])
        try (type + extended).write(to: file)
        try ImageContainerCompleteness.heif(file) // Box fixture, not a claim that it contains an image item.
        try (type + extended.dropLast(2)).write(to: file)
        #expect(throws: ImageContainerCompleteness.ReadError.incomplete("HEIF")) { try ImageContainerCompleteness.heif(file) }
        try (type + integer(0, bytes: 4) + Data("free".utf8) + Data([1,2,3])).write(to: file)
        try ImageContainerCompleteness.heif(file)
        try (type + integer(1, bytes: 4) + Data("free".utf8) + integer(UInt64.max, bytes: 8)).write(to: file)
        #expect(throws: ImageContainerCompleteness.ReadError.incomplete("HEIF")) { try ImageContainerCompleteness.heif(file) }
    }

    private func integer(_ value: UInt64, bytes: Int, little: Bool = false) -> Data {
        Data((0..<bytes).map { UInt8(truncatingIfNeeded: value >> ((little ? $0 : bytes - 1 - $0) * 8)) })
    }
    private func chunk(_ type: String, _ payload: Data) -> Data {
        integer(UInt64(payload.count), bytes: 4) + Data(type.utf8) + payload + Data(repeating: 0, count: 4)
    }
}
