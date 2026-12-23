import Foundation
import JourneyCore

extension TrailbackService {
    /// 교통망 가져오기 (`ArchiveStore.importRouteNetwork`, without the trial and portion variants): an OSM XML file up to 64 MiB kept as a
    /// road, rail and ferry dataset. A file that declares its source takes it unless the caller gives one; `other` needs an attribution.
    func importNetwork(_ input: NetworkImportParams) async throws -> NetworkImportResult {
        let session = try openSession()
        let file = URL(fileURLWithPath: input.path)
        let declared = try? NetworkSourceDeclaration.read(at: file)
        var origin: NetworkDataset.Origin = declared != nil ? .other : .openStreetMap
        switch input.origin {
        case "openStreetMap": origin = .openStreetMap
        case "other": origin = .other
        case nil: break
        default: throw ServiceError(kind: "invalid", message: "origin must be openStreetMap or other")
        }
        let attribution = (input.attribution ?? declared?.attribution ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let license = (input.license ?? declared?.licenseURL ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard origin != .other || !attribution.isEmpty else {
            throw ServiceError(kind: "invalid", message: String(localized: "자료의 출처를 입력하세요."))
        }
        let dataset = try await session.importNetwork(at: file, origin: origin, attribution: attribution, licenseURL: license.isEmpty ? nil : license,
                                                includeTransportWays: input.includeTransportWays ?? true)
        opened = [:]
        return NetworkImportResult(id: dataset.id, title: dataset.title, origin: dataset.origin.rawValue, attribution: dataset.attribution,
            nodeCount: dataset.nodeCount, wayCount: dataset.wayCount, warnings: dataset.warnings,
            status: String(localized: "도로망 보관 완료 · 지점 \(String(describing: dataset.nodeCount))개 · 도로 구간 \(String(describing: dataset.wayCount))개"))
    }

    func prepareNetworkExtents(_ input: NetworkPrepareParams?) async throws -> NetworkPrepareResult {
        let session = try openSession()
        let datasets = try await session.routingSnapshot().datasets
        let wanted = input?.datasetID.map { id in datasets.filter { $0.id == id } } ?? datasets.filter(\.needsCoveragePreparation)
        if let id = input?.datasetID, wanted.isEmpty { throw ServiceError.notFound("Dataset \(id)") }
        var prepared = 0, failed = 0
        for dataset in wanted {
            try Task.checkCancellation()
            do { if try await session.prepareNetworkExtent(datasetID: dataset.id) { prepared += 1 } } catch is CancellationError { throw CancellationError() } catch { failed += 1 }
        }
        opened = [:]
        let pending = try await session.routingSnapshot().datasets.filter(\.needsCoveragePreparation).count
        return NetworkPrepareResult(prepared: prepared, failed: failed, pending: pending)
    }
}
