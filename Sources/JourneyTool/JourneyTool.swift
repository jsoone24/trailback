import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers
import JourneyCore
import Darwin

/// Local fixture and inspection utility. Never uploads or edits input originals.
@main
struct JourneyTool {
    static func main() async {
        do { try await run() }
        catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(EXIT_FAILURE)
        }
    }
    private static func run() async throws {
        let args = Array(CommandLine.arguments.dropFirst())
        guard args.count >= 2 || args.first == "ai-resources" || args.first == "build-place-search" else { throw ToolError.usage }
        switch args[0] {
        case "make-photo-correlation-demo":
            guard args.count == 2 else { throw ToolError.usage }
            try await DemoPhotoCorrelation.make(at: URL(fileURLWithPath: args[1], isDirectory: true))
        case "verify-transport-workflow":
            guard args.count == 2 || (args.count == 3 && args[2] == "--scale-coverage") else { throw ToolError.usage }
            try await TransportWorkflowAcceptance.verify(root: URL(fileURLWithPath: args[1], isDirectory: true),
                scaleCoverage: args.count == 3)
        case "verify-mac-workflow":
            guard args.count == 3 else { throw ToolError.usage }
            try await MacWorkflowAcceptance.run(at: URL(fileURLWithPath: args[1]), fonts: URL(fileURLWithPath: args[2]))
        case "benchmark-photo-days":
            guard args.count == 2 else { throw ToolError.usage }
            // Opened as the app opens a library: the integrity check beside the first snapshot's reads.
            let opening = ContinuousClock.now
            let photos = try await LibrarySession.openWithSnapshot(at: URL(fileURLWithPath: args[1])).snapshot.photos
            print("Opened with snapshot: \(photos.count) photos; \(opening.duration(to: .now))")
            let start = ContinuousClock.now
            var count = 0
            for _ in 0..<3 { count += Dictionary(grouping: photos, by: { $0.metadata.dayKey ?? "undated" }).count }
            print("Three date groupings: \(photos.count) photos; \(count) total groups; \(start.duration(to: .now))")
        case "export-book":
            guard args.count == 6, let tripID = UUID(uuidString: args[2]), let layout = BookLayout(rawValue: args[3]) else { throw ToolError.usage }
            let library = try LibrarySession.open(at: URL(fileURLWithPath: args[1]))
            let destination = URL(fileURLWithPath: args[4])
            try library.validateExternalExportDestination(destination)
            let state = try await library.journalSnapshot()
            let days = state.days.filter { $0.tripID == tripID }.sorted { $0.day < $1.day }
            guard let first = days.first, let title = state.revision(for: first.id)?.sources.tripTitle else { throw ToolError.usage }
            let book = try await library.prepareBook(tripID: tripID, journalIDs: days.map(\.id), title: title, layout: layout, includesMap: true)
            let result = try await library.renderBook(book, fontDirectory: URL(fileURLWithPath: args[5]),
                maps: await BookMapSnapshots().backgrounds(for: book))
            try result.writeNew(to: destination)
            print("PDF \(result.pageCount) pages · \(result.assets.count) images · \(result.warnings.count) warnings · SHA256 \(result.sha256)")
            for warning in result.warnings { print(warning) }
        case "ai-set-local":
            guard args.count == 4, let feature = AIFeature(rawValue: args[2]) else { throw ToolError.usage }
            let library = try LibrarySession.open(at: URL(fileURLWithPath: args[1]))
            let client = try OllamaClient(), report = try await client.inspect(model: args[3])
            guard report.isOnDeviceCandidate else { throw AIPhotoError.invalidContext }
            _ = try await library.setAIFeaturePolicy(feature: feature, policy: .local, providerID: "ollama", model: report.model.name, maximumOperationMicros: 0, reason: "Explicit local CLI configuration")
            print("Local policy: \(feature.rawValue) · \(report.model.name)")
        case "ai-queue-photo", "ai-queue-preview-scene":
            guard (3...4).contains(args.count), let photoID = UUID(uuidString: args[2]) else { throw ToolError.usage }
            let tripID: UUID?
            if args.count == 4 { guard let id = UUID(uuidString: args[3]) else { throw ToolError.usage }; tripID = id }
            else { tripID = nil }
            let library = try LibrarySession.open(at: URL(fileURLWithPath: args[1]))
            guard let policy = try await library.aiLedgerSnapshot().policy(for: .vision), let model = policy.model else { throw AILedgerError.unconfigured }
            let client = try OllamaClient(), report = try await client.inspect(model: model)
            let input = try await library.prepareAIPhotoInput(photoID: photoID, tripID: tripID, imageSource: args[0] == "ai-queue-preview-scene" ? .storedPreview : .original)
            let prepared = try args[0] == "ai-queue-preview-scene"
                ? OllamaPhotoAnalysis.prepareSceneOnly(input: input, report: report, endpoint: client.endpoint)
                : OllamaPhotoAnalysis.prepareScene(input: input, report: report, endpoint: client.endpoint)
            let job = try await library.enqueueAIPhoto(input: input, prepared: prepared, report: report)
            print(job.id.uuidString)
        case "ai-queue-photo-correlation":
            guard args.count == 3, let sceneID = UUID(uuidString: args[2]) else { throw ToolError.usage }
            let library = try LibrarySession.open(at: URL(fileURLWithPath: args[1]))
            guard let policy = try await library.aiLedgerSnapshot().policy(for: .evidenceCorrelation),
                  policy.policy == .local, let model = policy.model else { throw AILedgerError.unconfigured }
            let client = try OllamaClient(), report = try await client.inspect(model: model)
            let job = try await library.enqueueAIPhotoCorrelation(sceneResultID: sceneID, report: report, endpoint: client.endpoint)
            print(job.id.uuidString)
        case "ai-run-photo":
            guard (3...4).contains(args.count), let id = UUID(uuidString: args[2]),
                  args.count == 3 || args[3] == "--acknowledge-memory-pressure" else { throw ToolError.usage }
            let mode: AIResourceExecutionMode = args.count == 4 ? .userAcknowledgedPressure : .automatic
            let library = try LibrarySession.open(at: URL(fileURLWithPath: args[1]))
            guard let job = try await library.aiPhotoSnapshot().jobs.first(where: { $0.id == id }), var root = URLComponents(url: job.request.endpoint, resolvingAgainstBaseURL: false) else { throw ToolError.usage }
            root.path = ""
            guard let endpoint = root.url else { throw ToolError.usage }
            let result = try await library.executeAIPhotoJob(jobID: id, client: OllamaClient(endpoint: endpoint), executionMode: mode)
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            print(String(decoding: try encoder.encode(result), as: UTF8.self))
        case "ai-photo-jobs":
            guard args.count == 2 else { throw ToolError.usage }
            let library = try LibrarySession.open(at: URL(fileURLWithPath: args[1]))
            let state = try await library.aiPhotoSnapshot()
            for job in state.jobs { print("\(job.id.uuidString) · \(job.stage.rawValue) · \(job.request.model) · \(state.state(for: job.id)?.rawValue ?? "unknown")") }
        case "ai-resources":
            guard args.count == 1 else { throw ToolError.usage }
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            print(String(decoding: try encoder.encode(AIHostResources.current()), as: UTF8.self))
        case "ai-models":
            guard args.count == 2, let endpoint = URL(string: args[1]) else { throw ToolError.usage }
            let client = try OllamaClient(endpoint: endpoint)
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            print(String(decoding: try encoder.encode(await client.models()), as: UTF8.self))
        case "ai-model":
            guard args.count == 3, let endpoint = URL(string: args[1]) else { throw ToolError.usage }
            let client = try OllamaClient(endpoint: endpoint)
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            print(String(decoding: try encoder.encode(await client.inspect(model: args[2])), as: UTF8.self))
        case "inspect-flight":
            guard args.count == 3, let id = UUID(uuidString: args[2]) else { throw ToolError.usage }
            let library = try LibrarySession.open(at: URL(fileURLWithPath: args[1]))
            guard let proposal = try await library.flightRouteSnapshot().proposals.first(where: { $0.id == id }) else { throw ToolError.usage }
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]; encoder.dateEncodingStrategy = .iso8601
            print(String(decoding: try encoder.encode(proposal), as: UTF8.self))
        case "transit-legs":
            guard args.count == 6, let id = UUID(uuidString: args[2]) else { throw ToolError.usage }
            let library = try LibrarySession.open(at: URL(fileURLWithPath: args[1]))
            let feed = try await library.transitFeed(datasetID: id)
            let legs = try feed.scheduledLegs(from: args[3], to: args[4], day: GTFSServiceDay(args[5]))
            let dataset = try await library.transitDatasets().first { $0.id == id }
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]; encoder.dateEncodingStrategy = .iso8601
            print(String(decoding: try encoder.encode(TransitQueryOutput(dataset: dataset, legs: legs, connections: [])), as: UTF8.self))
        case "transit-connections":
            guard args.count == 7, let id = UUID(uuidString: args[2]) else { throw ToolError.usage }
            let library = try LibrarySession.open(at: URL(fileURLWithPath: args[1]))
            let feed = try await library.transitFeed(datasetID: id), day = try GTFSServiceDay(args[6])
            let arriving = try feed.scheduledLegs(from: args[3], to: args[4], day: day)
            let departing = try feed.scheduledLegs(from: args[4], to: args[5], day: day)
            let connections = arriving.flatMap { first in departing.compactMap { feed.connection(arriving: first, departing: $0) } }
            let dataset = try await library.transitDatasets().first { $0.id == id }
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]; encoder.dateEncodingStrategy = .iso8601
            print(String(decoding: try encoder.encode(TransitQueryOutput(dataset: dataset, legs: [], connections: connections)), as: UTF8.self))
        case "compact-storage":
            try await CompactStorageCommand.run(Array(args.dropFirst()))
        case "replay-route-first":
            try await RouteFirstReplayCommand.run(Array(args.dropFirst()))
        case "build-road-store":
            try await BuildRoadStore.run(Array(args.dropFirst()))
        case "export-road-pack":
            try BuildRoadStore.runExportPack(Array(args.dropFirst()))
        case "build-place-store":
            try await BuildPlaceStore.run(Array(args.dropFirst()))
        case "build-place-search":
            try BuildPlaceStore.runSearchList(Array(args.dropFirst()))
        case "export-place-pack":
            try BuildPlaceStore.runExportPack(Array(args.dropFirst()))
        case "check-place-pack":
            try await BuildPlaceStore.runCheckPack(Array(args.dropFirst()))
        case "make-place-store-demo":
            try BuildPlaceStore.runDemoStore(Array(args.dropFirst()))
        case "fill-place-names":
            try BuildPlaceStore.runWikidataNames(Array(args.dropFirst()))
        case "inspect-network":
            let graph = try OSMNetworkParser.parse(Data(contentsOf: URL(fileURLWithPath: args[1])))
            print("\(graph.nodes.count) nodes · \(graph.ways.count) complete highway ways · \(graph.restrictions.count) restrictions")
            for way in graph.ways.prefix(12) {
                print("Way \(way.id): \(way.nodeIDs.first.map(String.init) ?? "?") → \(way.nodeIDs.last.map(String.init) ?? "?") · \(way.tags["highway"] ?? "?")")
            }
            for warning in graph.warnings { print(warning) }
        case "route-network":
            guard args.count >= 5, let mode = RoadMode(rawValue: args[2]) else { throw ToolError.usage }
            let nodes = args.dropFirst(3).compactMap(Int64.init)
            guard nodes.count == args.count - 3 else { throw ToolError.usage }
            let graph = try OSMNetworkParser.parse(Data(contentsOf: URL(fileURLWithPath: args[1])))
            let paths = try RoadRouter.candidates(in: graph, waypoints: nodes, mode: mode)
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            print(String(decoding: try encoder.encode(paths), as: UTF8.self))
        case "inspect":
            let result = try PhotoDecoder.decode(URL(fileURLWithPath: args[1]))
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            print(String(decoding: try encoder.encode(result.metadata), as: UTF8.self))
            print("Preview bytes: \(result.thumbnail?.count ?? 0)")
        case "make-recall-demo", "make-camera-recall-demo":
            guard args.count == 2 else { throw ToolError.usage }
            try await DemoRecall.make(at: URL(fileURLWithPath: args[1]), cameraOnly: args[0] == "make-camera-recall-demo")
        case "make-photo-scale-demo":
            guard args.count == 2 else { throw ToolError.usage }
            try await DemoPhotoScale.make(at: URL(fileURLWithPath: args[1]))
        case "make-stale-planner-demo":
            guard args.count == 2 || (args.count == 3 && args[2] == "--dst-gap") else { throw ToolError.usage }
            try await DemoStalePlanner.make(at: URL(fileURLWithPath: args[1]), dstGap: args.count == 3)
        case "make-planner-conflict-demo":
            guard args.count == 2 else { throw ToolError.usage }
            try await DemoPlannerConflicts.make(at: URL(fileURLWithPath: args[1]))
        case "make-demo", "make-route-demo", "make-transit-demo", "make-flight-demo", "verify-temporal-workflow":
            if args[0] == "verify-temporal-workflow", args.count != 2 { throw ToolError.usage }
            let root = URL(fileURLWithPath: args[1], isDirectory: true)
            guard !FileManager.default.fileExists(atPath: root.path) else { throw ToolError.existingDestination }
            let photos = root.appendingPathComponent("Photos")
            try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
            for index in 0..<4 { try makePhoto(at: photos.appendingPathComponent("Camera-\(index).jpg"), index: index) }
            try makePhoto(at: photos.appendingPathComponent("Phone-GPS.jpg"), index: 0, phone: true)
            try DemoEvidence.write(to: root)
            try DemoNetwork.write(to: root)
            try FileManager.default.copyItem(at: photos.appendingPathComponent("Camera-0.jpg"), to: photos.appendingPathComponent("Identical-copy.jpg"))
            if args.count == 3 { try addPublicRaw(URL(fileURLWithPath: args[2]), to: photos) }
            let library = try LibrarySession.create(at: root.appendingPathComponent("Demo.journeylibrary"), title: "Synthetic Journey")
            let report = try await library.reference(folder: photos, minimumAge: 0)
            if args[0] == "make-route-demo" {
                let evidence = try await library.importEvidence(at: root.appendingPathComponent("Synthetic-network-track.gpx"))
                let trip = try await library.saveTrip(title: "Synthetic network journey", start: Date(timeIntervalSince1970: 1_781_395_200), end: Date(timeIntervalSince1970: 1_781_395_800), timeZoneID: "Asia/Seoul", photoIDs: try await library.snapshot().photos.map(\.id), evidenceSourceIDs: [evidence.id])
                _ = try await library.analyzeTrip(tripID: trip.trip.id)
            }
            if args[0] == "make-transit-demo" {
                let folder = try DemoTransit.write(to: root)
                let dataset = try await library.importTransit(folder: folder, attribution: "Authored synthetic Journey GTFS fixture")
                let evidence = try await library.importEvidence(at: root.appendingPathComponent("Synthetic-transit-track.gpx"))
                let trip = try await library.saveTrip(title: "Synthetic rail and bus journey", start: Date(timeIntervalSince1970: 1_781_395_200), end: Date(timeIntervalSince1970: 1_781_397_000), timeZoneID: "Asia/Seoul", photoIDs: try await library.snapshot().photos.map(\.id), evidenceSourceIDs: [evidence.id])
                _ = try await library.analyzeTrip(tripID: trip.trip.id)
                print("Transit dataset: \(dataset.id.uuidString)")
            }
            if args[0] == "make-flight-demo" { try await DemoFlight.prepare(root: root, library: library) }
            if args[0] == "verify-temporal-workflow" { try await TemporalWorkflowAcceptance.verify(root: root, library: library) }
            print(report.summary)
            print(library.url.path)
        default: throw ToolError.usage
        }
    }

    private struct TransitQueryOutput: Encodable {
        let dataset: TransitDataset?
        let legs: [GTFSScheduledLeg]
        let connections: [GTFSConnection]
    }

    static func makePhoto(at url: URL, index: Int, phone: Bool = false, capture: String? = nil, undated: Bool = false) throws {
        guard let context = CGContext(data: nil, width: 1000, height: 700, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw ToolError.image }
        context.setFillColor(CGColor(red: 0.08 + Double(index) * 0.12, green: 0.4, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1000, height: 700))
        context.setFillColor(CGColor(red: 0.9, green: 0.7, blue: 0.3, alpha: 1))
        context.fill(CGRect(x: 80 + index * 100, y: 140, width: 180, height: 350))
        guard let image = context.makeImage() else { throw ToolError.image }
        var properties: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: capture ?? "2026:06:14 09:0\(phone ? 2 : index):00", "OffsetTimeOriginal": "+09:00"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: phone ? "Synthetic Phone" : "Synthetic Camera"]
        ]
        if undated { properties.removeValue(forKey: kCGImagePropertyExifDictionary) }
        if phone {
            properties[kCGImagePropertyGPSDictionary] = [kCGImagePropertyGPSLatitude: 37.001, kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitude: 127.001, kCGImagePropertyGPSLongitudeRef: "E"]
        }
        try writeJPEG(image, at: url, properties: properties)
    }

    private static func addPublicRaw(_ input: URL, to photos: URL) throws {
        let raw = photos.appendingPathComponent("Public-sample.RAF")
        try FileManager.default.copyItem(at: input, to: raw)
        let decoded = try PhotoDecoder.decode(raw)
        guard let data = decoded.thumbnail,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw ToolError.image }
        var exif: [String: Any] = [:]
        if let capture = decoded.metadata.capturedAt { exif[kCGImagePropertyExifDateTimeOriginal as String] = capture }
        if let offset = decoded.metadata.timezoneOffset { exif["OffsetTimeOriginal"] = offset }
        try writeJPEG(image, at: photos.appendingPathComponent("Public-sample.JPG"), properties: [
            kCGImagePropertyExifDictionary: exif,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: decoded.metadata.camera ?? ""]
        ])
    }

    static func writeJPEG(_ image: CGImage, at url: URL, properties: [CFString: Any]) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { throw ToolError.image }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ToolError.image }
    }

    enum ToolError: LocalizedError {
        case usage, existingDestination, image
        var errorDescription: String? {
            switch self {
            case .usage: "Usage: JourneyTool make-photo-correlation-demo <new directory> | verify-transport-workflow <new directory> [--scale-coverage] | verify-temporal-workflow <new directory> | verify-mac-workflow <new directory> <font directory> | inspect <image> | inspect-network <osm> | \(BuildRoadStore.usage) | \(BuildRoadStore.packUsage) | \(BuildPlaceStore.usage) | \(BuildPlaceStore.searchUsage) | \(BuildPlaceStore.packUsage) | \(BuildPlaceStore.checkPackUsage) | route-network <osm> <walking|cycling|driving> <node IDs…> | transit-legs <library> <dataset UUID> <from stop> <to stop> <YYYYMMDD> | transit-connections <library> <dataset UUID> <from> <via> <to> <YYYYMMDD> | make-demo <new directory> [public RAF sample] | make-recall-demo <new directory> | make-camera-recall-demo <new directory> | make-photo-scale-demo <new directory> | make-stale-planner-demo <new directory> [--dst-gap] | make-planner-conflict-demo <new directory> | benchmark-photo-days <library> | \(CompactStorageCommand.usage) | export-book <library> <trip UUID> journal|photobook <new PDF> <font directory> | make-route-demo <new directory> | make-transit-demo <new directory> | make-flight-demo <new directory> | inspect-flight <library> <proposal UUID> | ai-models <loopback endpoint> | ai-model <loopback endpoint> <model name> | ai-resources | ai-set-local <library> <feature> <model> | ai-queue-photo <library> <photo UUID> [trip UUID] | ai-queue-preview-scene <library> <photo UUID> [trip UUID] | ai-queue-photo-correlation <library> <scene result UUID> | ai-run-photo <library> <job UUID> [--acknowledge-memory-pressure] | ai-photo-jobs <library> | replay-route-first <library copy> <trip number[,number…]|all> [parameter=value…] [--json] [--journeys] [--no-split] [--pictures <directory> <count>] [--pictures-new <count>] [--picture-journeys <n,n…>] [--analyze] [--compute [--window <day> <HH:MM> <HH:MM>]] [--movement-roads [--hop-batch <n>]] [--owner-roads] [--road-store <offline road store>] [--map-areas] [--workers <n>] [--airports <Airports.json>] [--audit-days <TimeZones folder>]"
            case .existingDestination: "Choose a new demo directory. Existing data is never replaced."
            case .image: "Cannot generate or decode the fixture image."
            }
        }
    }
}
