#if os(Linux)
import Foundation
import JourneyCore
import LinuxImaging
import XCTest

final class HeifImageBackendTests: XCTestCase {
    /// 64x16 HEIC made with heif-enc from a PNG (left half red, right half blue). Its coded picture is
    /// 64x64 with a crop ('clap') to 64x16, as encoders pad pictures to whole coding blocks.
    private let sample = Data(base64Encoded: "AAAAHGZ0eXBoZWljAAAAAG1pZjFoZWljbWlhZgAAAX1tZXRhAAAAAAAAACFoZGxyAAAAAAAAAABwaWN0AAAAAAAAAAAAAAAAAAAAAA5waXRtAAAAAAABAAAAImlsb2MAAAAAREAAAQABAAAAAAGhAAEAAAAAAAACEwAAACNpaW5mAAAAAAABAAAAFWluZmUCAAAAAAEAAGh2YzEAAAAA/WlwcnAAAADdaXBjbwAAAHZodmNDAQNwAAAAAAAAAAAA//AA/P34+AAADwMgAAEAGEABDAH//wNwAAADAJAAAAMAAAMA/7oCQCEAAQAqQgEBA3AAAAMAkAAAAwAAAwD/oCCBBZbqrprm4CGgwIAAAAMAgAAAAwCEIgABAAZEAcFxixIAAAAUaXNwZQAAAAAAAABAAAAAQAAAAChjbGFwAAAAQAAAAAEAAAAQAAAAAQAAAAAAAAAC////0AAAAAIAAAATY29scm5jbHgAAQANAAaAAAAAEHBpeGkAAAAAAwgICAAAABhpcG1hAAAAAAAAAAEAAQWBAoMEBQAAAhttZGF0AAACDygBrwWyCOZhXoAu7ZHP//n/zvyvhcXFxcXHx8fHx8fHx/87X//yJ2v//1bCniPnixYsWMlSpUqVKk0T/9j3QA/7r/c/2v635353535357575757575757550VsSxCyXGtfVh5f//OTmrky79+/fv/fv379+/fevP//lSr6deXUsyrbxOfQ8PRH/amIAs9mt7MBsZldkUlFJRSUUlFMFTBUwVMFTBUwVMFSX3+a/f//xs/jSWLPQ7XaXaXaXaXeLeLeLeLeLeLeLcfJ2ul///neyzkgEn/Jzaisxr4WBo//9IG9Cxwir5phnEP0pGsbYt4pf39sgRcGyAZ0Nnk663p1vuxNxtdkWzgEdXH//XgAfeAZ7MUMWsvrNn7Rzf/81uDJdImJ5A4K+RZ6AzTvLFf/+GSAyS6pPpgqqnr/y+iWH//nQyHdZgGDt5BEJv1/H67oswFVPlHGQAAbDpWZxceBY8fK90tyHnQFW3v/+eXMmgNbjzfCdH5KbTxHH//zhYtrJdyEI/TyzXAC9Dg99///LdalXXAxHVAdcpF5dSXH//wBNr5gVTNKY8KC5hvkxagOAWwAHuAAAwpyR+MlGbKNpX1Cm2EACGk//+/Mz/JnDFG56Kt/evZcHP//zTYBkC5QItE6UQVKJvUDpF//8VUdJB8Hscd1QVRJRtY6f/+Zi9cD835X49sn2h5pEmblg")!

    func testDecodesHEICPixels() throws {
        let backend = HeifImageBackend()
        XCTAssertTrue(backend.canDecode(typeIdentifier: "public.heic"))
        XCTAssertFalse(backend.canDecode(typeIdentifier: "public.jpeg"))
        let image = try XCTUnwrap(backend.decode(sample, typeIdentifier: "public.heic", maxPixelSize: nil))
        XCTAssertEqual(image.width, 64)
        XCTAssertEqual(image.height, 16)
        func pixel(_ x: Int, _ y: Int) -> [UInt8] { let i = (y * image.width + x) * 4; return Array(image.rgba[i..<i + 4]) }
        let left = pixel(8, 8), right = pixel(56, 8)
        XCTAssertGreaterThan(left[0], 200); XCTAssertLessThan(left[2], 60); XCTAssertEqual(left[3], 255)
        XCTAssertGreaterThan(right[2], 200); XCTAssertLessThan(right[0], 60)
    }

    /// The same picture with an `auxC` depth property on its item and an `auxl` reference to item 7,
    /// which the file does not have: what a portrait photo looks like after an editor strips its depth.
    /// libheif refuses it as read; the backend reads it without its auxiliary links.
    private let brokenDepth = Data(base64Encoded: "AAAAHGZ0eXBoZWljAAAAAG1pZjFoZWljbWlhZgAAAb9tZXRhAAAAAAAAACFoZGxyAAAAAAAAAABwaWN0AAAAAAAAAAAAAAAAAAAAAA5waXRtAAAAAAABAAAAImlsb2MAAAAAREAAAQABAAAAAAHjAAEAAAAAAAACEwAAACNpaW5mAAAAAAABAAAAFWluZmUCAAAAAAEAAGh2YzEAAAAAGmlyZWYAAAAAAAAADmF1eGwAAQABAAcAAAElaXBycAAAAQRpcGNvAAAAdmh2Y0MBA3AAAAAAAAAAAAD/8AD8/fj4AAAPAyAAAQAYQAEMAf//A3AAAAMAkAAAAwAAAwD/ugJAIQABACpCAQEDcAAAAwCQAAADAAADAP+gIIEFluqumubgIaDAgAAAAwCAAAADAIQiAAEABkQBwXGLEgAAABRpc3BlAAAAAAAAAEAAAABAAAAAKGNsYXAAAABAAAAAAQAAABAAAAABAAAAAAAAAAL////QAAAAAgAAABNjb2xybmNseAABAA0ABoAAAAAQcGl4aQAAAAADCAgIAAAAJ2F1eEMAAAAAdXJuOm1wZWc6aGV2YzoyMDE1OmF1eGlkOjIAAAAAGWlwbWEAAAAAAAAAAQABBoECgwQFBgAAAhttZGF0AAACDygBrwWyCOZhXoAu7ZHP//n/zvyvhcXFxcXHx8fHx8fHx/87X//yJ2v//1bCniPnixYsWMlSpUqVKk0T/9j3QA/7r/c/2v635353535357575757575757550VsSxCyXGtfVh5f//OTmrky79+/fv/fv379+/fevP//lSr6deXUsyrbxOfQ8PRH/amIAs9mt7MBsZldkUlFJRSUUlFMFTBUwVMFTBUwVMFSX3+a/f//xs/jSWLPQ7XaXaXaXaXeLeLeLeLeLeLeLcfJ2ul///neyzkgEn/Jzaisxr4WBo//9IG9Cxwir5phnEP0pGsbYt4pf39sgRcGyAZ0Nnk663p1vuxNxtdkWzgEdXH//XgAfeAZ7MUMWsvrNn7Rzf/81uDJdImJ5A4K+RZ6AzTvLFf/+GSAyS6pPpgqqnr/y+iWH//nQyHdZgGDt5BEJv1/H67oswFVPlHGQAAbDpWZxceBY8fK90tyHnQFW3v/+eXMmgNbjzfCdH5KbTxHH//zhYtrJdyEI/TyzXAC9Dg99///LdalXXAxHVAdcpF5dSXH//wBNr5gVTNKY8KC5hvkxagOAWwAHuAAAwpyR+MlGbKNpX1Cm2EACGk//+/Mz/JnDFG56Kt/evZcHP//zTYBkC5QItE6UQVKJvUDpF//8VUdJB8Hscd1QVRJRtY6f/+Zi9cD835X49sn2h5pEmblg")!

    func testReadsAPhotoWhoseDepthMapPointsAtAMissingItem() throws {
        let image = try XCTUnwrap(HeifImageBackend().decode(brokenDepth, typeIdentifier: "public.heic", maxPixelSize: nil))
        XCTAssertEqual(image.width, 64)
        XCTAssertEqual(image.height, 16)
        let mended = try XCTUnwrap(HeifReferences.droppingAuxiliaryLinks(brokenDepth))
        XCTAssertEqual(mended.count, brokenDepth.count)
        XCTAssertNil(HeifReferences.droppingAuxiliaryLinks(sample))
    }

    /// The Windows fallback (libheif loaded at run time) gives the same pixels as the linked backend,
    /// also for the photo whose depth map points at a missing item.
    func testRuntimeLoadedLibheifMatchesTheLinkedBackend() throws {
        var error = ""
        let runtime = try XCTUnwrap(HeifRuntimeBackend.load(nil, error: &error), error)
        XCTAssertTrue(runtime.canDecode(typeIdentifier: "public.heif"))
        for bytes in [sample, brokenDepth] {
            let loaded = try XCTUnwrap(runtime.decode(bytes, typeIdentifier: "public.heic", maxPixelSize: nil))
            let linked = try XCTUnwrap(HeifImageBackend().decode(bytes, typeIdentifier: "public.heic", maxPixelSize: nil))
            XCTAssertEqual(loaded.width, 64); XCTAssertEqual(loaded.height, 16)
            XCTAssertEqual(loaded.rgba, linked.rgba)
        }
        XCTAssertNil(runtime.decode(Data("not an image".utf8), typeIdentifier: "public.heic", maxPixelSize: nil))
        var missing = ""
        // Already loaded: a second load keeps the first library.
        XCTAssertNotNil(HeifRuntimeBackend.load(nil, error: &missing))
    }

    func testRejectsBytesThatAreNotHEIF() {
        XCTAssertNil(HeifImageBackend().decode(Data("not an image".utf8), typeIdentifier: "public.heic", maxPixelSize: nil))
    }
}
#endif
