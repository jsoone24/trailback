import Foundation
import JourneyCore

/// Local display preferences. Never persist a trial geometry, a selected file URL, or an observation.
struct RetainedRoadChoice: Hashable, Codable {
    let dataset: UUID
    let digest: String
    let mode: RoadMode
}

@MainActor @Observable
final class RememberedRoadMaps {
    private let defaults: UserDefaults
    private(set) var change = 0
    private(set) var notice = ""
    private(set) var loadingScope: RecallRoadPreviewStore.Scope?
    private var lastScope: RecallRoadPreviewStore.Scope?
    private var attempt = UUID()
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private func key(_ library: UUID, _ trip: UUID) -> String {
        "Journey.recall.retainedRoadChoices.v1." + library.uuidString + "." + trip.uuidString
    }
    func choices(library: UUID, trip: UUID) -> [RetainedRoadChoice] {
        _ = change
        guard let data = defaults.data(forKey: key(library, trip)) else { return [] }
        return (try? JSONDecoder().decode([RetainedRoadChoice].self, from: data)) ?? []
    }
    func save(_ choices: [RetainedRoadChoice], library: UUID, trip: UUID) {
        var seen = Set<RetainedRoadChoice>()
        let unique = choices.filter { seen.insert($0).inserted }
        if unique.isEmpty { defaults.removeObject(forKey: key(library, trip)) }
        else if let data = try? JSONEncoder().encode(unique) { defaults.set(data, forKey: key(library, trip)) }
        change += 1; loadingScope = nil; notice = ""
    }
    func resetScope() { attempt = UUID(); lastScope = nil; loadingScope = nil; notice = "" }
    func retry() { resetScope(); change += 1 }

    func restore(_ scope: RecallRoadPreviewStore.Scope?, workspace: TripWorkspace, store: ArchiveStore) async {
        guard let scope, let session = store.session, let analysis = workspace.analysis else { resetScope(); return }
        guard scope != lastScope else { return }
        let picks = choices(library: session.manifest.id, trip: scope.trip)
        let token = UUID(); attempt = token
        lastScope = nil; loadingScope = nil; notice = ""
        guard !picks.isEmpty else { lastScope = scope; return }
        if let current = store.roadFileMapSelection, current.analysis == scope.analysis, current.revision == scope.revision,
           current.generation == nil || current.generation == scope.generation { lastScope = scope; return }
        loadingScope = scope
        let version = change, selectionVersion = store.roadFileSelectionChange
        func current() -> Bool {
            !Task.isCancelled && attempt == token && version == change && store.roadFileSelectionChange == selectionVersion &&
            scope == RecallRoadPreviewStore.Scope(store: store, workspace: workspace)
        }
        defer {
            if attempt == token { loadingScope = nil }
            if !Task.isCancelled && attempt == token && version == change { lastScope = scope }
        }
        do {
            let catalog = try await session.networkDatasets()
            guard current() else { return }
            let available = picks.filter { pick in catalog.contains { $0.id == pick.dataset && $0.contentDigest == pick.digest } }
            guard !available.isEmpty else {
                notice = String(localized: "기억한 지도·수단 \(String(describing: picks.count))개에 맞는 자료가 보관함에 없습니다.")
                return
            }
            let reader = try await session.roadComparisonReader()
            let context = try await reader.prepare(tripID: scope.trip)
            var restored: [RoadFileMapSelection] = []
            for pick in available {
                guard current() else { return }
                do {
                    let preview = try await reader.compare(.retained(pick.dataset), context: context, analysisID: analysis.id, mode: pick.mode)
                    guard preview.sourceDigest == pick.digest,
                          var result = RoadFileMapSelection(preview: preview, movements: analysis.movements, mode: pick.mode, revision: scope.revision) else { continue }
                    result.retainedChoices = [pick]; restored.append(result)
                } catch is CancellationError { return }
                catch { continue } // Other sources may still be usable. Verify the whole context before publishing.
            }
            try await reader.verify(context)
            guard current() else { return }
            if let result = RoadFileMapSelection(combining: restored, generation: scope.generation) { store.roadFileMapSelection = result }
            let unavailable = picks.count - restored.count
            if unavailable > 0 { notice = String(localized: "기억한 지도·수단 중 \(String(describing: unavailable))개에서 현재 표시할 경로가 없습니다.") }
        } catch {
            if current() { notice = String(localized: "현재 여행 자료로 도로 후보를 복원하지 못했습니다.") }
        }
    }
}
