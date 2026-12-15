import Foundation
import Testing
@testable import Journey
@testable import JourneyCore

struct TripRoadFileComparisonTests {
    @Test @MainActor func oneSelectionChecksSeparateDaysAndLocalFilesWithoutJoiningOrSaving() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-trip-files-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        func file(_ name: String, _ value: String) throws -> URL {
            let url = root.appendingPathComponent(name); try Data(value.utf8).write(to: url); return url
        }
        let archive = root.appendingPathComponent("Test.journeylibrary")
        let s = try LibrarySession.create(at: archive, title: "도로 비교")
        let base = Date(timeIntervalSince1970: 1_750_000_000)
        let iso = ISO8601DateFormatter()
        let samples = [1,2,1].enumerated().map { day, latitude in
            "<trkseg>" + [0,1,2].map { i in
                let date = base.addingTimeInterval(Double(day * 86400 + i * 180))
                return "<trkpt lat='\(latitude)' lon='\(Double(i)/1000)'><time>\(iso.string(from: date))</time></trkpt>"
            }.joined() + "</trkseg>"
        }.joined()
        let e = try await s.importEvidence(at: file("Travel.gpx", "<gpx><trk>"+samples+"</trk></gpx>"))
        let trip = try await s.saveTrip(title: "다시 찾은 지역", start: base, end: base.addingTimeInterval(2*86400 + 400), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [e.id])
        let analysis = try await s.analyzeTrip(tripID: trip.trip.id), days = try TripRecallDay.days(for: trip.trip)
        let hash = try FileDigest.sha256(of: archive.appendingPathComponent("Archive.sqlite"))
        var picks: [RoadFileMapSelection] = []
        for lat in [1,2] {
            let nodes = (0..<3).map { "<node id='\($0+1)' lat='\(lat)' lon='\(Double($0)/1000)'/>" }.joined()
            let u = try file("region-\(lat).osm", "<osm>"+nodes+"<way id='1'><nd ref='1'/><nd ref='2'/><nd ref='3'/><tag k='highway' v='residential'/></way></osm>")
            let batch = try await s.previewTripRoadFile(at: u, tripID: trip.trip.id, analysisID: analysis.id, mode: .walking)
            #expect(batch.intervalCount == (lat == 1 ? 2 : 1) && batch.outsideRegionIntervals == (lat == 1 ? 1 : 2))
            let chosen = try #require(RoadFileMapSelection(preview: batch, movements: analysis.movements, mode: .walking, revision: analysis.tripRevisionID))
            picks.append(chosen)
        }
        let selection = try #require(RoadFileMapSelection(combining: picks + [picks[0]], generation: 3))
        let all = selection.visible(in: .init(days: days, included: nil), through: nil)
        #expect(all.count == 3 && all.map(\.source) == ["region-1.osm","region-2.osm","region-1.osm"])
        #expect(all.allSatisfy { $0.geometry.count == 3 && $0.anchors.count == 3 })
        for (i, day) in days.enumerated() {
            #expect(selection.visible(in: .init(days: days, included: [day.id]), through: nil).map(\.id) == [all[i].id])
        }
        #expect(try await s.networkDatasets().isEmpty)
        #expect(try FileDigest.sha256(of: archive.appendingPathComponent("Archive.sqlite")) == hash)
        let previous = try await s.prepareTripRoadFileComparison(tripID: trip.trip.id)
        let dataset = try await s.importNetwork(at: root.appendingPathComponent("region-1.osm"), origin: .synthetic)
        await #expect(throws: LibraryError.self) { try await s.verifyRoadFileContext(previous) }
        let reopened = try LibrarySession.open(at: archive)
        let context = try await reopened.prepareTripRoadFileComparison(tripID: trip.trip.id)
        let stored = try await reopened.compareTripRoadMap(.retained(dataset.id), context: context, analysisID: analysis.id, mode: .walking)
        let external = try await reopened.compareTripRoadMap(.file(root.appendingPathComponent("region-1.osm")), context: context, analysisID: analysis.id, mode: .walking)
        #expect(stored.sourceDigest == external.sourceDigest && stored.candidateGeometry == external.candidateGeometry)
        await #expect(throws: LibraryError.self) { try await s.verifyRoadFileContext(context) }

        let suite = "JourneyTests-RoadPreferences-" + #function
        let prefs = try #require(UserDefaults(suiteName: suite))
        prefs.removePersistentDomain(forName: suite)
        defer { prefs.removePersistentDomain(forName: suite) }
        let choice = RetainedRoadChoice(dataset: dataset.id, digest: stored.sourceDigest, mode: .walking)
        let library = reopened.manifest.id, id = trip.trip.id
        let memory = RememberedRoadMaps(defaults: prefs)
        memory.save([choice, choice], library: library, trip: id)
        let restored = RememberedRoadMaps(defaults: prefs)
        #expect(restored.choices(library: library, trip: id) == [choice])
        #expect(restored.choices(library: UUID(), trip: id).isEmpty && restored.choices(library: library, trip: UUID()).isEmpty)
        let store = ArchiveStore()
        store.session = reopened
        store.recallMapState = try await reopened.recallMapSnapshot(tripID: id)
        let workspace = try await reopened.tripWorkspace(tripID: id)
        let scope = try #require(RecallRoadPreviewStore.Scope(store: store, workspace: workspace))
        let beforeRestore = try FileDigest.sha256(of: archive.appendingPathComponent("Archive.sqlite"))
        await restored.restore(scope, workspace: workspace, store: store)
        let lines = try #require(store.roadFileMapSelection)
        #expect(lines.retainedChoices == [choice] && lines.legs.map(\.id) == [all[0].id, all[2].id])
        store.roadFileMapSelection = nil
        await restored.restore(scope, workspace: workspace, store: store)
        #expect(store.roadFileMapSelection == nil) // stay hidden on a day change
        restored.save([.init(dataset: dataset.id, digest: "changed", mode: .walking), .init(dataset: UUID(), digest: stored.sourceDigest, mode: .driving)], library: library, trip: id)
        restored.retry()
        await restored.restore(scope, workspace: workspace, store: store)
        #expect(store.roadFileMapSelection == nil && restored.notice.contains("2개"))
        restored.save([], library: library, trip: id)
        #expect(RememberedRoadMaps(defaults: prefs).choices(library: library, trip: id).isEmpty)
        #expect(try FileDigest.sha256(of: archive.appendingPathComponent("Archive.sqlite")) == beforeRestore)

        // Hold the background match between its ledger read and its geometry result.
        // A foreground read and a real write must both finish before we release it.
        let reader = try await s.roadComparisonReader(), pinned = try await reader.prepare(tripID: trip.trip.id)
        let reached = AsyncStream<Void>.makeStream(), resume = DispatchSemaphore(value: 0)
        let attempt = Task.detached {
            defer { reached.continuation.finish() }
            return try await reader.compare(.retained(dataset.id), context: pinned, analysisID: analysis.id, mode: .walking) { n, total in
                guard n == 0, total > 0 else { return }
                reached.continuation.yield(()); reached.continuation.finish()
                _ = resume.wait(timeout: .now() + 5)
            }
        }
        defer { resume.signal(); attempt.cancel(); reached.continuation.finish() }
        for await _ in reached.stream { break }
        #expect(try await s.snapshot().trips.trips.first?.trip.id == trip.trip.id)
        _ = try await s.importNetwork(at: root.appendingPathComponent("region-2.osm"), origin: .synthetic)
        resume.signal()
        await #expect(throws: LibraryError.self) { _ = try await attempt.value }
        let readDB = try Database(url: archive.appendingPathComponent("Archive.sqlite"), create: false, readOnly: true)
        #expect(throws: LibraryError.self) { try readDB.execute("CREATE TABLE read_only_write_probe (id INTEGER)") }
    }
}
