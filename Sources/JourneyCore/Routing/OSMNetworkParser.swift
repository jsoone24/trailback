import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Bounded offline OSM XML reader. It never resolves external entities or fetches map data.
public enum OSMNetworkParser {
    public static func parse(_ data: Data, includeTransportWays: Bool = false) throws -> RoadNetwork {
        try parseXML(OSMFileContents.xml(data), includeTransportWays: includeTransportWays)
    }

    static func parseXML(_ data: Data, includeTransportWays: Bool, fast: Bool = true) throws -> RoadNetwork {
        try Task.checkCancellation()
        guard !data.isEmpty, data.count <= 64 * 1024 * 1024 else { throw LibraryError.temporal(String(localized: "64MiB 이하의 비어 있지 않은 OSM XML 파일을 선택하세요.")) }
        guard declarationSafe(data) else { throw LibraryError.temporal(String(localized: "DTD나 엔티티가 포함된 XML 또는 지원하지 않는 문자 인코딩은 읽을 수 없습니다. 일반 OSM XML 파일을 선택하세요.")) }
        // A large file is read in pieces side by side when every piece reads cleanly; otherwise as one piece.
        var reader = (fast ? OSMFastScanner.scanParts(data, includeTransportWays: includeTransportWays, width: RoutingTuning.workers) : nil)
            ?? OSMReader(includeTransportWays: includeTransportWays)
        // Under verification the pieces must give what one reader of the whole file gives.
        if RoutingTuning.verifies, reader.validRoot {
            let plain = OSMReader(includeTransportWays: includeTransportWays)
            precondition(OSMFastScanner.scan(data, into: plain) && plain.nodes == reader.nodes && plain.ways == reader.ways
                && plain.placeAreas == reader.placeAreas && plain.indoorReferences == reader.indoorReferences
                && plain.relations == reader.relations && plain.wayIDs == reader.wayIDs && plain.relationIDs == reader.relationIDs,
                "OSM pieces read differently from the whole file")
        }
        // The plain byte scanner reads ordinary OSM XML several times faster than `XMLParser`. It gives up
        // at the first thing it does not read exactly as `XMLParser` would, and then `XMLParser` reads the
        // whole file again with a fresh reader, so what is built and every message stay the same.
        if !reader.validRoot, !(fast && OSMFastScanner.scan(data, into: reader)) {
            try Task.checkCancellation()
            reader = OSMReader(includeTransportWays: includeTransportWays)
            let parser = XMLInput.parser(data)
            parser.shouldResolveExternalEntities = false
            parser.delegate = reader
            let parsed = parser.parse()
            try Task.checkCancellation()
            guard parsed, reader.validRoot, reader.failure == nil else {
                let line = max(1, parser.lineNumber)
                throw LibraryError.temporal(reader.failure
                    ?? String(localized: "OSM XML을 읽을 수 없습니다. osm으로 시작하는 OSM XML 파일인지 확인하세요. (읽기를 멈춘 줄: \(String(describing: line)))"))
            }
        }
        try Task.checkCancellation()
        var warnings = reader.warnings
        let ferryMembers = includeTransportWays ? ferryGeometryMembers(in: reader.relations) : []
        let nodes = reader.nodes, readWays = reader.ways
        // A large area holds hundreds of thousands of ways: they are checked in runs side by side, which
        // stop promptly when the work is cancelled, and joined in order with their messages.
        let run = max(256, readWays.count / (RoutingTuning.workers * 4) + 1)
        let parts = try ParallelWork.orderedMap(Array(stride(from: 0, to: readWays.count, by: run))) { start -> (ways: [NetworkWay], missing: [Int64]) in
            var kept: [NetworkWay] = [], missing: [Int64] = []
            for index in start..<min(start + run, readWays.count) {
                if index.isMultiple(of: 4096) { try Task.checkCancellation() }
                var way = readWays[index]
                if way.tags["highway"] == nil && (!includeTransportWays || (way.tags["railway"] == nil && way.tags["route"] != "ferry" && !ExcursionPassage.isLine(way))) {
                    guard ferryMembers.contains(way.id), way.tags["route"] == nil,
                          way.tags["waterway"] == nil, way.tags["man_made"] == nil,
                          way.tags["natural"] == nil, way.tags["building"] == nil else { continue }
                    var tags = way.tags
                    tags["route"] = "ferry"
                    way = NetworkWay(id: way.id, nodeIDs: way.nodeIDs, tags: tags)
                }
                let complete = way.nodeIDs.allSatisfy { nodes[$0] != nil }
                // Only the first 100 messages are kept, so a run never needs more.
                if !complete, missing.count < 100 { missing.append(way.id) }
                if complete && way.nodeIDs.count > 1 { kept.append(way) }
            }
            return (kept, missing)
        }
        var ways: [NetworkWay] = []
        ways.reserveCapacity(parts.reduce(0) { $0 + $1.ways.count })
        for part in parts {
            ways += part.ways
            for id in part.missing where warnings.count < 100 {
                warnings.append("Way \(id) has missing nodes; excluded rather than bridging absent geometry.")
            }
        }
        guard !ways.isEmpty else { throw LibraryError.temporal(String(localized: "이 파일에는 사용할 수 있는 완전한 도로 또는 교통망 선이 없습니다. 선이 참조하는 지점까지 포함된 OSM XML 파일을 선택하세요.")) }
        // The place outlines and indoor lines are checked for their points in runs side by side, joined in order.
        func withAllPoints(_ list: [NetworkWay]) -> [NetworkWay] {
            let run = max(256, list.count / (RoutingTuning.workers * 4) + 1)
            return ParallelWork.mapInOrder(Array(stride(from: 0, to: list.count, by: run))) { start in
                list[start..<min(start + run, list.count)].filter { $0.nodeIDs.allSatisfy { nodes[$0] != nil } }
            }.flatMap { $0 }
        }
        let areas = withAllPoints(reader.placeAreas)
        let indoor = withAllPoints(reader.indoorReferences)
        return RoadNetwork(nodes: reader.nodes, ways: ways, restrictions: reader.relations.filter { $0.tags["type"] == "restriction" },
            warnings: warnings, namedPlaceAreas: areas.isEmpty ? nil : areas, indoorReferenceWays: indoor.isEmpty ? nil : indoor)
    }

    private static func ferryGeometryMembers(in relations: [NetworkRelation]) -> Set<Int64> {
        var ids = Set<Int64>()
        for relation in relations where relation.tags["type"] == "route" && relation.tags["route"] == "ferry" {
            guard !["no", "private"].contains(relation.tags["access"] ?? ""),
                  relation.tags["construction"] == nil, relation.tags["proposed"] == nil,
                  !NetworkAccess.hasConditionalRule(relation.tags, on: NetworkAccess.conditionalLineKeys) else { continue }
            for member in relation.members where member.type == "way" && member.role.isEmpty {
                ids.insert(member.ref)
            }
        }
        return ids
    }

    private static func declarationSafe(_ data: Data) -> Bool {
        // Inspect ASCII declaration prefixes directly in UTF-8. UTF-16 can
        // contain ASCII-looking bytes across code-unit boundaries; scan its
        // decoded text instead, including BOM-less XML signatures.
        let head = Array(data.prefix(4))
        let encoding: String.Encoding
        if head.starts(with: [0xFF, 0xFE]) || head.starts(with: [0xFE, 0xFF]) { encoding = .utf16 }
        else if head.starts(with: [0x3C, 0]) { encoding = .utf16LittleEndian }
        else if head.starts(with: [0, 0x3C]) { encoding = .utf16BigEndian }
        else { encoding = .utf8 }
        guard let text = String(data: data, encoding: encoding) else { return false }
        // UTF-8 text holds the file's own bytes (a byte-order mark has neither a zero nor a declaration).
        return holdsNoDeclaration(encoding == .utf8 ? data : Data(text.utf8))
    }

    /// Whether `bytes` hold no zero byte and no `<!DOCTYPE` or `<!ENTITY` in any letter case: looked at
    /// in up to `width` pieces side by side, each answering for the bytes that begin in it.
    static func holdsNoDeclaration(_ bytes: Data, width: Int = RoutingTuning.workers) -> Bool {
        let forbidden = [Array("DOCTYPE".utf8), Array("ENTITY".utf8)]
        return bytes.withUnsafeBytes { raw -> Bool in
            let p = raw.bindMemory(to: UInt8.self), n = p.count
            func clean(_ from: Int, _ to: Int) -> Bool {
                var i = from
                while i < to {
                    let byte = p[i]
                    if byte == 0 { return false }
                    if byte == 0x3C, i + 1 < n, p[i + 1] == 0x21 {
                        let start = i + 2
                        if forbidden.contains(where: { word in
                            n - start >= word.count && word.indices.allSatisfy { p[start + $0] == word[$0] || p[start + $0] == word[$0] + 32 }
                        }) { return false }
                    }
                    i += 1
                }
                return true
            }
            let pieces = max(1, min(width, n / (1 << 20)))
            guard pieces > 1, let answers = try? ParallelWork.orderedMap(Array(0..<pieces), width: pieces, observesTask: false, { k in
                clean(k * n / pieces, (k + 1) * n / pieces)
            }) else { return clean(0, n) }
            return answers.allSatisfy { $0 }
        }
    }
}

final class OSMReader: NSObject, XMLParserDelegate {
    private let includeTransportWays: Bool
    /// `insideRoot`: the reader is given a piece of the file that starts inside the root element.
    init(includeTransportWays: Bool, insideRoot: Bool = false) {
        self.includeTransportWays = includeTransportWays
        super.init()
        if insideRoot { depth = 1; validRoot = true }
    }

    /// The readers of the file's pieces as the one reader of the whole file; nil when the whole file
    /// repeats an ID or holds more than a reader takes, which the reader of the whole file reports.
    static func joined(_ parts: [OSMReader], includeTransportWays: Bool) -> OSMReader? {
        let reader = OSMReader(includeTransportWays: includeTransportWays)
        guard let first = parts.first, first.validRoot, parts.allSatisfy({ $0.failure == nil && $0.warnings.isEmpty }) else { return nil }
        let nodes = parts.reduce(0) { $0 + $1.nodes.count }
        let ways = parts.reduce(0) { $0 + $1.wayIDs.count }
        let relations = parts.reduce(0) { $0 + $1.relationIDs.count }
        guard nodes <= 500_000, ways <= 250_000, relations <= 100_000 else { return nil }
        reader.validRoot = true
        reader.nodes.reserveCapacity(nodes)
        reader.wayIDs.reserveCapacity(ways)
        reader.relationIDs.reserveCapacity(relations)
        for part in parts {
            reader.nodes.merge(part.nodes) { kept, _ in kept }
            reader.wayIDs.formUnion(part.wayIDs)
            reader.relationIDs.formUnion(part.relationIDs)
            reader.ways += part.ways
            reader.placeAreas += part.placeAreas
            reader.indoorReferences += part.indoorReferences
            reader.relations += part.relations
        }
        guard reader.nodes.count == nodes, reader.wayIDs.count == ways, reader.relationIDs.count == relations else { return nil }
        return reader
    }
    var nodes: [Int64: NetworkNode] = [:]
    var ways: [NetworkWay] = []
    var placeAreas: [NetworkWay] = []
    var indoorReferences: [NetworkWay] = []
    var relations: [NetworkRelation] = []
    var warnings: [String] = []
    var validRoot = false
    var failure: String?
    private var elementsRead = 0
    private var depth = 0
    private var element: String?
    private var id: Int64?
    private var coordinate: GeoCoordinate?
    private var tags: [String: String] = [:]
    private var refs: [Int64] = []
    private var members: [NetworkRelation.Member] = []
    private(set) var wayIDs = Set<Int64>()
    private(set) var relationIDs = Set<Int64>()

    /// Set when reading must stop: a rule of the file was broken (`failure`) or the work was cancelled.
    var stopped = false
    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        begin(name) { attributes[$0] }
        if stopped { parser.abortParsing() }
    }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        end(name)
        if stopped { parser.abortParsing() }
    }

    /// An element opens; `attributes` answers for the attribute of a name.
    func begin(_ name: String, attributes: (String) -> String?) {
        elementsRead += 1
        if elementsRead.isMultiple(of: 256), Task.isCancelled { stopped = true; return }
        depth += 1
        if depth == 1 { validRoot = name == "osm"; return }
        if depth == 2, name == "node" || name == "way" || name == "relation" {
            element = name; id = attributes("id").flatMap(Int64.init); tags = [:]; refs = []; members = []; coordinate = nil
            if name == "node", let lat = attributes("lat").flatMap(Double.init), let lon = attributes("lon").flatMap(Double.init) {
                coordinate = try? GeoCoordinate(latitude: lat, longitude: lon)
            }
            guard id != nil else { fail(String(localized: "OSM 요소에 올바른 숫자 ID가 없습니다.")); return }
        } else if depth == 3, element != nil {
            if name == "tag", let key = attributes("k"), let value = attributes("v") { tags[key] = value }
            if name == "nd", element == "way" {
                guard let ref = attributes("ref").flatMap(Int64.init) else { fail(String(localized: "OSM 선이 올바르지 않은 지점을 참조합니다. 빠진 부분에 임의로 선을 잇지 않습니다.")); return }
                refs.append(ref)
            }
            if name == "member", element == "relation" {
                guard let ref = attributes("ref").flatMap(Int64.init), let type = attributes("type"), let role = attributes("role") else { fail(String(localized: "OSM 관계에 올바르지 않은 구성 요소가 있습니다.")); return }
                members.append(NetworkRelation.Member(type: type, ref: ref, role: role))
            }
        }
    }
    /// The tag sets met so far in this file. Elements with equal tags (the pieces of one street, every
    /// plain footpath, every crossing) share one dictionary instead of each keeping its own copy: in a
    /// city's roads most ways repeat a set already seen, and a copy each was most of what an area's
    /// graph held besides its nodes.
    private var tagSets = Set<[String: String]>()
    private func shared(_ tags: [String: String]) -> [String: String] {
        tags.isEmpty ? tags : tagSets.insert(tags).memberAfterInsert
    }

    func end(_ name: String) {
        defer { depth -= 1 }
        guard depth == 2, name == element, let id else { return }
        defer { element = nil; self.id = nil }
        switch name {
        case "node":
            guard let coordinate else { fail(String(localized: "OSM 지점 \(String(describing: id))의 좌표가 올바르지 않습니다.")); return }
            guard nodes[id] == nil, nodes.count < 500_000 else { fail(String(localized: "지점 ID가 중복되거나 파일에 지점이 50만 개를 넘습니다.")); return }
            nodes[id] = NetworkNode(id: id, coordinate: coordinate, tags: shared(tags))
        case "way":
            guard wayIDs.insert(id).inserted, wayIDs.count <= 250_000 else { fail(String(localized: "선 ID가 중복되거나 파일에 선이 25만 개를 넘습니다.")); return }
            // Only the tags of a way that is kept are remembered for sharing: those of the ways left
            // out (buildings, land use) would be held until the end of the file for nothing.
            let placeArea = (4...2_000).contains(refs.count) && refs.first == refs.last
                && tags["area"] != "no" && PhotoMapPlaceReference.placeIdentity(tags) != nil
            let indoor = tags["highway"] == nil && tags["area"] != "yes" && (2...2_000).contains(refs.count) && refs.first != refs.last
                && (tags["aeroway"] == "jet_bridge" || tags["indoor"] == "corridor")
            let road = tags["highway"] != nil || includeTransportWays
            guard placeArea || indoor || road else { break }
            tags = shared(tags)
            if placeArea { placeAreas.append(NetworkWay(id: id, nodeIDs: refs, tags: tags)) }
            if indoor { indoorReferences.append(NetworkWay(id: id, nodeIDs: refs, tags: tags)) }
            if road { ways.append(NetworkWay(id: id, nodeIDs: refs, tags: tags)) }
        case "relation":
            guard relationIDs.insert(id).inserted, relationIDs.count <= 100_000 else { fail(String(localized: "관계 ID가 중복되거나 파일에 관계가 10만 개를 넘습니다.")); return }
            relations.append(NetworkRelation(id: id, members: members, tags: tags))
        default: break
        }
    }
    private func fail(_ reason: String) { failure = reason; stopped = true }
}
