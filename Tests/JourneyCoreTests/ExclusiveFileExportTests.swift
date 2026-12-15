import Foundation
import Testing
@testable import JourneyCore

struct ExclusiveFileExportTests {
    private enum Injected: Error { case writeStopped }
    private let bytes = Data(repeating: 0x35, count: 2 * 1024 * 1024 + 17)

    @Test func atomicNameIsPublishedOnlyAfterCompleteBytes() throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let destination = fixture.root.appendingPathComponent("Complete.pdf")
        let before = try FileManager.default.contentsOfDirectory(atPath: fixture.root.path).sorted()
        var observations = 0
        try ExclusiveFileExport.write(bytes, to: destination, strategy: .exclusiveRename) { completed in
            #expect(!FileManager.default.fileExists(atPath: destination.path))
            #expect(completed <= bytes.count)
            observations += 1
        }
        let saved = try Data(contentsOf: destination)
        #expect(observations >= 3 && saved == bytes)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.root.path).sorted() == (before + ["Complete.pdf"]).sorted())
    }

    @Test func interruptedWriteCleansOnlyItsOwnOutputAndRetryWorksInBothStrategies() throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        for strategy in [ExclusiveFileExport.Strategy.exclusiveRename, .directCreate] {
            let destination = fixture.root.appendingPathComponent("Stopped.pdf")
            let sentinel = fixture.root.appendingPathComponent("Keep-\(strategy).txt")
            try Data("unrelated retained bytes".utf8).write(to: sentinel)
            let before = try FileManager.default.contentsOfDirectory(atPath: fixture.root.path).sorted()
            #expect(throws: Injected.self) {
                try ExclusiveFileExport.write(bytes, to: destination, strategy: strategy) { completed in
                    if completed >= 1024 * 1024 { throw Injected.writeStopped }
                }
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.root.path).sorted() == before)
            #expect(try String(contentsOf: sentinel, encoding: .utf8) == "unrelated retained bytes")
            try ExclusiveFileExport.write(bytes, to: destination, strategy: strategy)
            #expect(try Data(contentsOf: destination) == bytes)
            try FileManager.default.removeItem(at: destination)
        }
    }

    @Test func concurrentDestinationWinsWithoutReplacementOrStagingLeak() throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let destination = fixture.root.appendingPathComponent("Competitor.pdf")
        let competingBytes = Data("other writer's complete document".utf8)
        let before = try FileManager.default.contentsOfDirectory(atPath: fixture.root.path).sorted()
        #expect(throws: (any Error).self) {
            try ExclusiveFileExport.write(bytes, to: destination, strategy: .exclusiveRename) { completed in
                if completed == bytes.count { try competingBytes.write(to: destination, options: .withoutOverwriting) }
            }
        }
        #expect(try Data(contentsOf: destination) == competingBytes)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.root.path).sorted() == (before + ["Competitor.pdf"]).sorted())
    }

    @Test func externallyReplacedDirectOutputIsPreservedAndNeverReportedAsOurSuccess() throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        for injectFailure in [false, true] {
            let destination = fixture.root.appendingPathComponent("Replaced-\(injectFailure).pdf")
            let competingBytes = Data("another writer replaced the owned output".utf8)
            #expect(throws: (any Error).self) {
                try ExclusiveFileExport.write(bytes, to: destination, strategy: .directCreate) { completed in
                    if completed == bytes.count {
                        try FileManager.default.removeItem(at: destination)
                        try competingBytes.write(to: destination, options: .withoutOverwriting)
                        if injectFailure { throw Injected.writeStopped }
                    }
                }
            }
            #expect(try Data(contentsOf: destination) == competingBytes)
        }
    }

    @Test func existingFilesDirectoriesAndDanglingLinksRemainUntouched() throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let file = fixture.root.appendingPathComponent("Existing.pdf"), directory = fixture.root.appendingPathComponent("Folder.pdf")
        let link = fixture.root.appendingPathComponent("Link.pdf")
        try Data("retained".utf8).write(to: file)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "missing-owned-fixture.pdf")
        let before = try FileManager.default.contentsOfDirectory(atPath: fixture.root.path).sorted()
        for strategy in [ExclusiveFileExport.Strategy.exclusiveRename, .directCreate] {
            for destination in [file, directory, link] {
                #expect(throws: (any Error).self) { try ExclusiveFileExport.write(bytes, to: destination, strategy: strategy) }
            }
        }
        #expect(try Data(contentsOf: file) == Data("retained".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == "missing-owned-fixture.pdf")
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.root.path).sorted() == before)
    }

    @Test func cancellationBeforeCreationLeavesDirectoryUntouched() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let destination = fixture.root.appendingPathComponent("Cancelled.pdf")
        let before = try FileManager.default.contentsOfDirectory(atPath: fixture.root.path).sorted()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try ExclusiveFileExport.write(bytes, to: destination)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.root.path).sorted() == before)
    }
}
