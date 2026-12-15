import Foundation

/// A named point in retained map data. It is neither a camera position nor a visit.
public struct PhotoMapPlaceReference: Codable, Equatable, Sendable, Identifiable {
    public static let catalogMethod = "local-named-poi-node-v1"
    public static let areaMethod = "local-named-poi-closed-way-v1"
    public let method: String
    public let datasetID: UUID
    public let datasetSHA256: String
    public let nodeID: Int64?
    public let wayID: Int64?
    public let areaRadiusMeters: Double?
    public let name: String
    public let coordinate: GeoCoordinate
    public let category: String
    public let attribution: String
    public let licenseURL: String?
    public var isArea: Bool { wayID != nil }
    var objectKey: String {
        if let wayID { return "way:\(wayID)" }
        if let nodeID { return String(nodeID) }
        return "invalid"
    }
    public var id: String { "\(datasetID.uuidString)/\(objectKey)" }

    static func placeIdentity(_ tags: [String: String]) -> (name: String, category: String)? {
        let keys = ["place", "tourism", "historic", "amenity", "shop", "leisure", "railway", "aeroway"]
        guard let key = keys.first(where: {
            guard let value = tags[$0], !value.isEmpty else { return false }
            switch $0 {
            case "place": return value == "square"
            case "railway": return ["station","halt","tram_stop"].contains(value)
            case "aeroway": return ["aerodrome","terminal","helipad"].contains(value)
            default: return true
            }
        }) else { return nil }
        let preferred = ["name","name:ko","name:en"]
        let names = preferred + tags.keys.filter { $0.hasPrefix("name:") && !preferred.contains($0) }.sorted()
        guard let name = names.compactMap({ tags[$0] }).first(where:{ !$0.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && $0.utf8.count <= 800 && $0.rangeOfCharacter(from:.newlines) == nil }) else { return nil }
        return (name, "\(key)=\(tags[key] ?? "")")
    }

    static func make(node:NetworkNode,dataset:NetworkDataset) -> Self? {
        // Preserve the original v1 taxonomy and identity for saved references.
        var tags = node.tags
        tags.removeValue(forKey: "place")
        let keys = ["tourism","historic","amenity","shop","leisure","railway","aeroway"]
        guard let key = keys.first(where:{ !(tags[$0] ?? "").isEmpty }),
              let identity = placeIdentity(tags), identity.category.hasPrefix("\(key)=") else { return nil }
        let value = Self(method:catalogMethod,datasetID:dataset.id,datasetSHA256:dataset.contentDigest,nodeID:node.id,
            wayID:nil,areaRadiusMeters:nil,name:identity.name,coordinate:node.coordinate,category:identity.category,attribution:dataset.attribution,licenseURL:dataset.licenseURL)
        do { try value.validate(); return value } catch { return nil }
    }
    static func make(area: NetworkWay, graph: RoadNetwork, dataset: NetworkDataset) -> Self? {
        guard (4...2_000).contains(area.nodeIDs.count), area.nodeIDs.first == area.nodeIDs.last,
              let identity = placeIdentity(area.tags), let firstID = area.nodeIDs.first,
              let center = graph.nodes[firstID]?.coordinate else { return nil }
        // The first retained boundary point anchors a conservative search/display
        // radius; it is neither a centroid nor the photo's recording position.
        let vertices = area.nodeIDs.compactMap { graph.nodes[$0]?.coordinate }
        guard vertices.count == area.nodeIDs.count, Set(area.nodeIDs).count >= 3,
              let farthest = vertices.map({ GeoMath.distance(center, $0) }).max(),
              farthest > 0, farthest <= 1_500 else { return nil }
        let value = Self(method:areaMethod,datasetID:dataset.id,datasetSHA256:dataset.contentDigest,nodeID:nil,
            wayID:area.id,areaRadiusMeters:ceil(farthest),name:identity.name,coordinate:center,category:identity.category,
            attribution:dataset.attribution,licenseURL:dataset.licenseURL)
        do { try value.validate(); return value } catch { return nil }
    }
    func validate() throws {
        let node = method == Self.catalogMethod && nodeID != nil && wayID == nil && areaRadiusMeters == nil
        let area = method == Self.areaMethod && nodeID == nil && wayID != nil &&
            areaRadiusMeters.map { $0.isFinite && (1...1_500).contains($0) } == true
        guard node || area, datasetSHA256.count == 64,
              datasetSHA256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, name.utf8.count <= 800,
              name.rangeOfCharacter(from:.newlines) == nil, !category.isEmpty, category.utf8.count <= 200,
              !attribution.isEmpty, attribution.utf8.count <= 8000, (licenseURL?.utf8.count ?? 0) <= 4000 else {
            throw LibraryError.temporal(String(localized: "지도 장소의 이름·좌표·출처를 확인할 수 없습니다. 가져온 자료에서 다시 선택하세요."))
        }
        _ = try GeoCoordinate(latitude:coordinate.latitude,longitude:coordinate.longitude)
    }
}
