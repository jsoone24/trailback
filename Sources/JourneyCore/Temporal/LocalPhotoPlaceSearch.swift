import Foundation

public struct LocalPhotoPlaceSearch: Sendable {
    public let dataset: NetworkDataset
    public let query: String
    public let matches: [PhotoMapPlaceReference]
    public let totalMatches: Int
    public let namedPlaceCount: Int

    static func make(graph:RoadNetwork,dataset:NetworkDataset,query:String,limit:Int) throws -> Self {
        let query = query.trimmingCharacters(in:.whitespacesAndNewlines)
        guard (1...120).contains(query.count), query.utf8.count <= 480, (1...50).contains(limit) else {
            throw LibraryError.temporal(String(localized: "검색할 장소 이름을1–120자로 입력하세요. 한 번에50개까지 확인할 수 있습니다."))
        }
        let key = normalized(query)
        var matches:[(rank:Int,name:String,place:PhotoMapPlaceReference)] = [], namedCount = 0, totalMatches = 0
        func ordered(_ a:(rank:Int,name:String,place:PhotoMapPlaceReference),_ b:(rank:Int,name:String,place:PhotoMapPlaceReference)) -> Bool {
            if a.rank != b.rank { return a.rank < b.rank }
            if a.name != b.name { return a.name < b.name }
            if a.place.isArea != b.place.isArea { return a.place.isArea }
            return (a.place.wayID ?? a.place.nodeID ?? 0) < (b.place.wayID ?? b.place.nodeID ?? 0)
        }
        func consider(_ reference: PhotoMapPlaceReference, tags: [String: String]) {
            namedCount += 1
            let preferred = ["name","name:ko","name:en","alt_name","official_name","short_name"]
            let keys = preferred + tags.keys.filter { $0.hasPrefix("name:") && !preferred.contains($0) }.sorted()
            var names: [String] = [reference.name]
            for name in keys.prefix(32) {
                let parts: [Substring] = (tags[name] ?? "").split(separator: ";")
                names += parts.prefix(16).map { String($0) }
            }
            let aliases: [String] = names.filter { $0.utf8.count <= 800 }.map(normalized)
            let rank = aliases.map { $0 == key ? 0 : ($0.hasPrefix(key) ? 1 : ($0.contains(key) ? 2 : 3)) }.min() ?? 3
            guard rank < 3 else { return }
            totalMatches += 1
            let candidate = (rank:rank,name:normalized(reference.name),place:reference)
            if matches.count == limit, let last = matches.last, !ordered(candidate,last) { return }
            let index = matches.firstIndex(where:{ ordered(candidate,$0) }) ?? matches.endIndex
            matches.insert(candidate,at:index)
            if matches.count > limit { matches.removeLast() }
        }
        for node in graph.nodes.values {
            try Task.checkCancellation()
            if let place = PhotoMapPlaceReference.make(node:node,dataset:dataset) { consider(place, tags: node.tags) }
        }
        for area in graph.namedPlaceAreas ?? [] {
            try Task.checkCancellation()
            if let place = PhotoMapPlaceReference.make(area: area, graph: graph, dataset: dataset) { consider(place, tags: area.tags) }
        }
        return Self(dataset:dataset,query:query,matches:matches.map(\.place),totalMatches:totalMatches,namedPlaceCount:namedCount)
    }
    private static func normalized(_ text:String) -> String {
        text.folding(options:[.caseInsensitive,.diacriticInsensitive,.widthInsensitive],locale:Locale(identifier:"en_US_POSIX"))
            .split(whereSeparator: { $0.isWhitespace }).joined(separator:" ")
    }
}
