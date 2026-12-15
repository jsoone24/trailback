import Foundation
import JourneyCore

/// Makes a library smaller, only when asked to: removes the road guesses of older route calculations
/// (`LibrarySession.pruneRoadProposals`) and packs the road cache's fetched areas
/// (`LibrarySession.packRoadCache`). With neither step named it runs both. `--dry-run` opens the
/// library read-only and only counts. Run it with the app closed. After packing, a version of the app
/// older than the one that reads packed areas behaves as if the road cache had lost them.
enum CompactStorageCommand {
    static let usage = "compact-storage <library> [--prune-proposals] [--pack-roads] [--dry-run] [--json]"

    struct Report: Encodable {
        var dryRun: Bool
        var proposals: RoadProposalPruning?
        var roads: RoadCachePacking?
        var archiveBytesBefore: Int64
        var archiveBytesAfter: Int64
        var roadCacheBytesBefore: Int64
        var roadCacheBytesAfter: Int64
        var seconds: Double
    }

    static func run(_ arguments: [String]) async throws {
        guard let path = arguments.first else { throw JourneyTool.ToolError.usage }
        var prune = false, pack = false, dryRun = false, json = false
        for argument in arguments.dropFirst() {
            switch argument {
            case "--prune-proposals": prune = true
            case "--pack-roads": pack = true
            case "--dry-run": dryRun = true
            case "--json": json = true
            default: throw JourneyTool.ToolError.usage
            }
        }
        if !prune && !pack { prune = true; pack = true }
        let library = URL(fileURLWithPath: path, isDirectory: true)
        let archive = library.appendingPathComponent("Archive.sqlite"), cache = library.appendingPathComponent("RoadCache.sqlite")
        // A journal left beside either database means a write did not finish: SQLite rolls it back on
        // the next opening, which belongs to the app, not to this command.
        for file in [archive, cache] where FileManager.default.fileExists(atPath: file.path + "-journal") {
            throw CompactStorageError.unfinishedWrite(file.lastPathComponent)
        }
        func size(_ url: URL) -> Int64 {
            (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        }
        let start = ContinuousClock.now
        var report = Report(dryRun: dryRun, archiveBytesBefore: size(archive), archiveBytesAfter: 0,
                            roadCacheBytesBefore: size(cache), roadCacheBytesAfter: 0, seconds: 0)
        let session = dryRun ? try LibrarySession.openReadingOnly(at: library) : try LibrarySession.open(at: library)
        if prune { report.proposals = try await session.pruneRoadProposals(dryRun: dryRun) }
        if pack { report.roads = try await session.packRoadCache(dryRun: dryRun) }
        report.archiveBytesAfter = size(archive)
        report.roadCacheBytesAfter = size(cache)
        let elapsed = start.duration(to: .now).components
        report.seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18

        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            print(String(decoding: try encoder.encode(report), as: UTF8.self))
            return
        }
        print(dryRun ? "Dry run: nothing written." : "Done.")
        if let proposals = report.proposals {
            print("Road guesses: \(proposals.proposalsBefore) (\(proposals.proposalBytesBefore) bytes); older calculations \(proposals.olderAnalyses); "
                + "\(dryRun ? "would remove" : "removed") \(dryRun ? proposals.removable : proposals.removed) (\(proposals.removableBytes) bytes); "
                + "kept because named \(proposals.keptNamed); vacuum \(proposals.vacuumed)")
        }
        if let roads = report.roads {
            print("Road areas: raw \(roads.rawAreasBefore) (\(roads.rawBytesBefore) bytes), packed before \(roads.packedAreasBefore); "
                + "packed now \(roads.packedAreas) (\(roads.packedRawBytes) -> \(roads.packedBytes) bytes); left raw \(roads.keptRaw); "
                + "digest not matching \(roads.notMatching)\(roads.shortOfRoom ? "; stopped: disk short of room" : ""); vacuum \(roads.vacuumed)")
        }
        print("Archive.sqlite: \(report.archiveBytesBefore) -> \(report.archiveBytesAfter) bytes")
        print("RoadCache.sqlite: \(report.roadCacheBytesBefore) -> \(report.roadCacheBytesAfter) bytes")
        print(String(format: "Elapsed: %.1f s", report.seconds))
    }
}

enum CompactStorageError: LocalizedError {
    case unfinishedWrite(String)
    var errorDescription: String? {
        switch self {
        case .unfinishedWrite(let name): "\(name) has an unfinished write beside it (\(name)-journal). Open the library in the app once, close it, and run this again."
        }
    }
}
