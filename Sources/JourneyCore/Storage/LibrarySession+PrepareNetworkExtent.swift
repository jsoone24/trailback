import Foundation

extension LibrarySession {
    /// Prepare one existing dataset without reading or modifying an external file.
    /// Coverage inspection remains read-only. Call this as separate maintenance.
    @discardableResult
    public func prepareNetworkExtent(datasetID: UUID) throws -> Bool {
        try Task.checkCancellation()
        try database.execute("BEGIN IMMEDIATE")
        do {
            let id = Database.Value.text(datasetID.uuidString)
            guard let payload = try database.rows(
                "SELECT payload FROM entities WHERE id=? AND kind='networkDataset'", [id]
            ).first else { throw LibraryError.temporal(String(localized: "도로 자료를 찾을 수 없습니다.")) }
            let dataset = try JSONDecoder().decode(NetworkDataset.self, from: payload)
            let needsGeneral = dataset.coverageExtentV1?.isUsable != true
            let needsRoadSubset = dataset.includesTransportWays == true && dataset.verifiedRoadSubsetMetadata == nil
            if needsGeneral || needsRoadSubset {
                guard var fields = try JSONSerialization.jsonObject(with: payload) as? [String: Any] else {
                    throw LibraryError.temporal(String(localized: "도로 자료 메타데이터를 읽을 수 없습니다."))
                }
                let encoder = JSONEncoder()
                // Reuse one verified parse when a mixed source needs both extents.
                let graph = try needsRoadSubset ? network(source: dataset) : nil
                if needsGeneral {
                    let extent = try graph.map { try NetworkCoverageExtent(network: $0) } ?? networkExtent(dataset: dataset)
                    fields["coverageExtentV1"] = try JSONSerialization.jsonObject(with: encoder.encode(extent))
                }
                if let graph {
                    let coverage = try RoadSubsetCoverage(sourceDigest: dataset.contentDigest,
                        extent: NetworkCoverageExtent.roadSubset(in: graph))
                    fields["roadSubsetCoverageV1"] = try JSONSerialization.jsonObject(with: encoder.encode(coverage))
                }
                try Task.checkCancellation()
                try database.execute("UPDATE entities SET payload=? WHERE id=? AND kind='networkDataset'",
                    [.data(try JSONSerialization.data(withJSONObject: fields)), id])
            } else {
                // Always validate the retained bytes, including on a no-op.
                _ = try rawNetwork(source: dataset)
            }
            try database.execute("COMMIT")
            return needsGeneral || needsRoadSubset
        } catch {
            try? database.execute("ROLLBACK")
            throw error
        }
    }
}
