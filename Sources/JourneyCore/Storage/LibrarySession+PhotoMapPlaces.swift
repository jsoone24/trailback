import Foundation

extension LibrarySession {
    /// Local name lookup only. No photo bytes, queries or coordinates leave the device.
    public func searchPhotoPlaces(datasetID:UUID,query:String,limit:Int = 20) throws -> LocalPhotoPlaceSearch {
        guard let dataset = try networkDatasets().first(where:{ $0.id == datasetID }) else {
            throw LibraryError.temporal(String(localized: "가져온 지도 자료를 선택하세요."))
        }
        return try LocalPhotoPlaceSearch.make(graph:network(datasetID:datasetID),dataset:dataset,query:query,limit:limit)
    }
    /// Bounded, read-only search of already-retained map files, without sending
    /// the photo or its coordinate to a map service.
    public func nearbyPhotoPlaces(center: GeoCoordinate, radiusMeters: Double = 250,
        limit: Int = 12) throws -> NearbyPhotoPlaceSearch {
        let center = try GeoCoordinate(latitude: center.latitude, longitude: center.longitude)
        guard radiusMeters.isFinite, (10...1_000).contains(radiusMeters), (1...30).contains(limit) else {
            throw LibraryError.temporal(String(localized: "지도 장소는 10–1,000m 안에서 최대 30곳까지 찾을 수 있습니다."))
        }
        let sources = try networkDatasets().filter {
            guard let extent = $0.coverageExtentV1, extent.isUsable else { return true }
            return extent.contains(center, marginMeters: radiusMeters)
        }.sorted {
            if $0.needsCoveragePreparation != $1.needsCoveragePreparation { return !$0.needsCoveragePreparation }
            if $0.importedAt != $1.importedAt { return $0.importedAt > $1.importedAt }
            return $0.id.uuidString < $1.id.uuidString
        }
        let attempt = sources.prefix(8)
        var accumulator = NearbyPhotoPlaceSearch.Accumulator(center: center, radius: radiusMeters, limit: limit)
        var checked = 0, unavailable = 0
        for source in attempt {
            try Task.checkCancellation()
            do {
                try accumulator.add(network(source: source), from: source)
                checked += 1
            } catch is CancellationError { throw CancellationError() }
            catch { unavailable += 1 }
        }
        return .init(radiusMeters: radiusMeters, matches: accumulator.matches, checkedSources: checked,
            unavailableSources: unavailable, deferredSources: sources.count - attempt.count)
    }
    /// Checks saved map places against the map data they came from. With `bytesMayBeMissing` (reading a
    /// trip or its day records), a place whose map data is no longer kept — a fetched area whose road
    /// cache is gone — is taken as saved, its digest still checked against the area's record: that map
    /// data is a source the trip can open without, not a reason to refuse the trip.
    func verifyPhotoMapPlaceReferences(_ references:[PhotoMapPlaceReference], bytesMayBeMissing: Bool = false) throws {
        guard !references.isEmpty else { return }
        let datasets = Dictionary(uniqueKeysWithValues:try routingSnapshot().datasets.map { ($0.id,$0) })
        let held = bytesMayBeMissing ? Set(try networkDatasets().map(\.id)) : []
        for (id,items) in Dictionary(grouping:references,by:\.datasetID) {
            try Task.checkCancellation()
            guard let dataset = datasets[id] else { throw LibraryError.temporal(String(localized: "사진 장소의 지도 출처가 없습니다. 검증된 백업을 확인하세요.")) }
            if bytesMayBeMissing, !held.contains(id) {
                for reference in items {
                    try reference.validate()
                    guard reference.datasetSHA256 == dataset.contentDigest else {
                        throw LibraryError.temporal(String(localized: "사진에 연결한 지도 장소의 출처·이름·좌표가 바뀌었습니다. 원시 자료를 확인하고 다시 선택하세요."))
                    }
                }
                continue
            }
            let graph = try network(datasetID:id)
            for reference in items {
                try reference.validate()
                let retained: PhotoMapPlaceReference?
                if let nodeID = reference.nodeID, let node = graph.nodes[nodeID] {
                    retained = .make(node: node, dataset: dataset)
                } else if let wayID = reference.wayID, let area = graph.namedPlaceAreas?.first(where: { $0.id == wayID }) {
                    retained = .make(area: area, graph: graph, dataset: dataset)
                } else { retained = nil }
                guard reference.datasetSHA256 == dataset.contentDigest, retained == reference else {
                    throw LibraryError.temporal(String(localized: "사진에 연결한 지도 장소의 출처·이름·좌표가 바뀌었습니다. 원시 자료를 확인하고 다시 선택하세요."))
                }
            }
        }
    }
}
