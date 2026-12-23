import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
#if canImport(ImageIO)
import ImageIO
#endif
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif
import Testing
@testable import JourneyCore

struct NativePhotoFeaturePrintTests {
    func picture(variant: Int, quality: Double = 0.9) throws -> Data {
        let context = try #require(CGContext(data:nil,width:320,height:240,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red:0.08,green:variant == 2 ? 0.7 : 0.4,blue:0.55,alpha:1)); context.fill(CGRect(x:0,y:0,width:320,height:240))
        if variant == 2 {
            context.setFillColor(CGColor(red:0.8,green:0.15,blue:0.1,alpha:1))
            for x in stride(from:0,to:320,by:40) { context.fill(CGRect(x:x,y:0,width:20,height:240)) }
        } else {
            context.setFillColor(CGColor(red:0.9,green:0.7,blue:0.2,alpha:1))
            context.fill(CGRect(x:variant == 1 ? 31 : 30,y:60,width:80,height:120))
            context.setFillColor(CGColor(gray:0.95,alpha:1));context.fillEllipse(in:CGRect(x:190,y:50,width:60,height:60))
        }
        let image = try #require(context.makeImage()), data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data,UTType.jpeg.identifier as CFString,1,nil))
        CGImageDestinationAddImage(destination,image,[kCGImageDestinationLossyCompressionQuality:quality] as CFDictionary)
        try #require(CGImageDestinationFinalize(destination)); return data as Data
    }
#if canImport(Vision)
    @Test func realRevisionTwoRanksChangedEncodingAndNearbySceneBeforeUnrelatedPattern() throws {
        let bytes = try picture(variant:0), nearBytes = try picture(variant:1,quality:0.6)
        #expect(bytes != nearBytes)
        let original = try NativePhotoFeaturePrint(cachedJPEG:bytes)
        let near = try NativePhotoFeaturePrint(cachedJPEG:nearBytes), different = try NativePhotoFeaturePrint(cachedJPEG:picture(variant:2))
        let sameDistance = try original.distance(to:original), nearDistance = try original.distance(to:near), unrelatedDistance = try original.distance(to:different)
        #expect(sameDistance == 0 && nearDistance.isFinite && unrelatedDistance.isFinite)
        #expect(nearDistance < unrelatedDistance)
        let archived = try original.archive(), restored = try NativePhotoFeaturePrint(archivedFeature:archived)
        #expect(archived.count <= 65_536)
        #expect(try original.distance(to:restored) == 0)
        #expect(try restored.distance(to:near) == nearDistance)
    }
#endif
    @Test func malformedOversizedAndCancelledInputsNeverReachAUsableFeature() async throws {
        for data in [Data(),Data("not a JPEG".utf8),Data(repeating:0,count:2_097_153)] {
            #expect(throws:(any Error).self) { try NativePhotoFeaturePrint(cachedJPEG:data) }
        }
        for data in [Data(),Data("not a secure feature archive".utf8),Data(repeating:0,count:65_537)] {
            #expect(throws:(any Error).self) { try NativePhotoFeaturePrint(archivedFeature:data) }
        }
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let oversizedRaster = try Data(contentsOf:fixture.photo("Oversized-cache.jpg"))
        #expect(oversizedRaster.count < 2_097_152)
        #expect(throws:(any Error).self) { try NativePhotoFeaturePrint(cachedJPEG:oversizedRaster) }
        let bytes = try picture(variant:0)
        #expect(throws:(any Error).self) { try NativePhotoFeaturePrint(cachedJPEG:Data(bytes.prefix(100))) }
        let foreignArchive = try NSKeyedArchiver.archivedData(withRootObject:"Synthetic string" as NSString,requiringSecureCoding:true)
        #expect(throws:(any Error).self) { try NativePhotoFeaturePrint(archivedFeature:foreignArchive) }
        let operation = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try NativePhotoFeaturePrint(cachedJPEG:bytes).archive()
        }
        await #expect(throws:CancellationError.self) { try await operation.value }
    }
}
