import Foundation
import Testing
@testable import JourneyCore

// Bound to Vision feature prints and their distances.
#if canImport(Vision)
struct NativePhotoFeatureCacheTests {
    @Test func reusableFeatureIsBoundToExactPreviewAndConfigurationWithoutMetadataWrites() throws {
        let fixture = try ArchiveFixture();defer { fixture.clean() }
        try FileManager.default.createDirectory(at:fixture.library,withIntermediateDirectories:false)
        let jpeg = try NativePhotoFeaturePrintTests().picture(variant:0), configuration = try NativePhotoSimilarityConfiguration.current()
        let cache = NativePhotoFeatureCache(configuration:configuration,libraryURL:fixture.library)
        let first = try cache.feature(jpeg:jpeg)
        let second = try cache.feature(jpeg:jpeg)
        #expect(!first.cached && first.persisted && second.cached)
        #expect(try first.value.distance(to:second.value) == 0)
        let different = try cache.feature(jpeg:NativePhotoFeaturePrintTests().picture(variant:2))
        #expect(!different.cached && different.persisted)
        #expect(!FileManager.default.fileExists(atPath:fixture.library.appendingPathComponent("Archive.sqlite").path))
    }
    @Test func corruptAndMisboundCacheDoesNotReplaceExistingBytes() throws {
        let fixture = try ArchiveFixture();defer { fixture.clean() }
        try FileManager.default.createDirectory(at:fixture.library,withIntermediateDirectories:false)
        let a = try NativePhotoFeaturePrintTests().picture(variant:0), b = try NativePhotoFeaturePrintTests().picture(variant:2)
        let configuration = try NativePhotoSimilarityConfiguration.current()
        let cache = NativePhotoFeatureCache(configuration:configuration,libraryURL:fixture.library)
        _ = try cache.feature(jpeg:a)
        let folder = fixture.library.appendingPathComponent("PhotoSimilarityCache/v1/"+configuration.fingerprint)
        let aFile = folder.appendingPathComponent(AIContentDigest.sha256(a)+".json"), bFile = folder.appendingPathComponent(AIContentDigest.sha256(b)+".json")
        let record = try Data(contentsOf:aFile);try record.write(to:bFile)
        let misbound = try cache.feature(jpeg:b)
        #expect(!misbound.cached && !misbound.persisted)
        #expect(try Data(contentsOf:bFile) == record)
        try Data("corrupt derived cache".utf8).write(to:aFile)
        let corrupted = try cache.feature(jpeg:a)
        #expect(!corrupted.cached && !corrupted.persisted)
        #expect(try Data(contentsOf:aFile) == Data("corrupt derived cache".utf8))
    }
    @Test func symlinkedCacheDirectoryCannotReadOrWriteOutsideLibrary() throws {
        let fixture = try ArchiveFixture();defer { fixture.clean() }
        try FileManager.default.createDirectory(at:fixture.library,withIntermediateDirectories:false)
        let outside = fixture.root.appendingPathComponent("Outside-feature-cache");try FileManager.default.createDirectory(at:outside,withIntermediateDirectories:false)
        try FileManager.default.createSymbolicLink(at:fixture.library.appendingPathComponent("PhotoSimilarityCache"),withDestinationURL:outside)
        let cache = NativePhotoFeatureCache(configuration:try NativePhotoSimilarityConfiguration.current(),libraryURL:fixture.library)
        let output = try cache.feature(jpeg:NativePhotoFeaturePrintTests().picture(variant:0))
        #expect(!output.cached && !output.persisted)
        #expect(try FileManager.default.contentsOfDirectory(atPath:outside.path).isEmpty)
    }
    @Test func globalEntryCapacityIncludesOtherConfigurationsAndLeavesFullCacheIntact() throws {
        let fixture = try ArchiveFixture();defer { fixture.clean() }
        try FileManager.default.createDirectory(at:fixture.library,withIntermediateDirectories:false)
        let configuration = try NativePhotoSimilarityConfiguration.current(),jpeg = try NativePhotoFeaturePrintTests().picture(variant:0)
        do {
            let cache = NativePhotoFeatureCache(configuration:configuration,libraryURL:fixture.library,maximumEntries:3)
            let first = try cache.feature(jpeg:jpeg)
            #expect(first.persisted)
            let full = try cache.feature(jpeg:NativePhotoFeaturePrintTests().picture(variant:2))
            #expect(!full.persisted && !full.cached)
            let retained = try cache.feature(jpeg:jpeg)
            #expect(retained.cached)
        }
        let other = try NativePhotoSimilarityConfiguration(revision:2,operatingSystem:"Synthetic other OS")
        let second = NativePhotoFeatureCache(configuration:other,libraryURL:fixture.library,maximumEntries:3)
        let otherResult = try second.feature(jpeg:jpeg)
        #expect(!otherResult.persisted)
        let root = fixture.library.appendingPathComponent("PhotoSimilarityCache")
        let files = try #require(FileManager.default.enumerator(at:root,includingPropertiesForKeys:nil)).allObjects as? [URL] ?? []
        #expect(files.filter { $0.lastPathComponent != ".capacity.lock" }.count == 3)
    }
    @Test func byteCapacityAndCompetingWriterDegradeToUsableUncachedFeatures() throws {
        let fixture = try ArchiveFixture();defer { fixture.clean() }
        try FileManager.default.createDirectory(at:fixture.library,withIntermediateDirectories:false)
        let configuration = try NativePhotoSimilarityConfiguration.current(),jpeg = try NativePhotoFeaturePrintTests().picture(variant:0)
        let owner = NativePhotoFeatureCache(configuration:configuration,libraryURL:fixture.library,maximumBytes:1)
        let first = try owner.feature(jpeg:jpeg)
        #expect(!first.persisted && !first.cached)
        let second = try withExtendedLifetime(owner) {
            let competing = NativePhotoFeatureCache(configuration:configuration,libraryURL:fixture.library)
            return try competing.feature(jpeg:jpeg)
        }
        #expect(!second.persisted && !second.cached)
        #expect(try first.value.distance(to:second.value) == 0)
    }

}
#endif
