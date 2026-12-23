import Foundation

// Fast reader for the names a trip keeps for its photo spots (`OfflinePlaceNameSet`): a record holds a name for each ~100 m spot,
// thousands of them, and every trip's record is read to make the library's one table. A row that is not plain goes to `JSONDecoder`.

extension RowScanner {
    mutating func offlineNames() -> OfflineNames? {
        var name: String??, ko: String??, en: String??, other: [String: String]??
        guard object({ key, scanner in
            if key.isKey("name") { guard name == nil else { return false }; name = scanner.optionalString(); return name != nil }
            if key.isKey("ko") { guard ko == nil else { return false }; ko = scanner.optionalString(); return ko != nil }
            if key.isKey("en") { guard en == nil else { return false }; en = scanner.optionalString(); return en != nil }
            if key.isKey("other") {
                guard other == nil else { return false }
                other = scanner.optional { inner in
                    var found: [String: String] = [:]
                    guard inner.object({ key, scanner in
                        guard let code = String(bytes: key, encoding: .utf8), found[code] == nil, let value = scanner.string() else { return false }
                        found[code] = value; return true
                    }), !found.isEmpty else { return nil }   // an empty table is left to JSONDecoder (the initialiser would drop it)
                    return found
                }
                return other != nil
            }
            return scanner.skip()
        }) else { return nil }
        return OfflineNames(name: name ?? nil, ko: ko ?? nil, en: en ?? nil, other: other ?? nil)
    }
    mutating func offlinePlaceNameEntry() -> OfflinePlaceNameSet.Entry? {
        var name: String?, settlement: String??, build: String?, names: OfflineNames??, settlementNames: OfflineNames??
        guard object({ key, scanner in
            if key.isKey("name") { guard name == nil else { return false }; name = scanner.string(); return name != nil }
            if key.isKey("settlement") { guard settlement == nil else { return false }; settlement = scanner.optionalString(); return settlement != nil }
            if key.isKey("storeBuildID") { guard build == nil else { return false }; build = scanner.string(); return build != nil }
            if key.isKey("names") { guard names == nil else { return false }; names = scanner.optional { $0.offlineNames() }; return names != nil }
            if key.isKey("settlementNames") { guard settlementNames == nil else { return false }; settlementNames = scanner.optional { $0.offlineNames() }; return settlementNames != nil }
            return scanner.skip()
        }), let name, let build else { return nil }
        return OfflinePlaceNameSet.Entry(name: name, settlement: settlement ?? nil, storeBuildID: build, names: names ?? nil, settlementNames: settlementNames ?? nil)
    }
}

extension OfflinePlaceNameSet: FastRowDecodable {
    static func fastDecode(_ row: Data) -> Self? {
        row.withUnsafeBytes { raw in
            var scanner = RowScanner(raw)
            var id: UUID?, trip: UUID?, build: String?, version: Int?
            var names: [String: Entry]?
            guard scanner.object({ key, scanner in
                if key.isKey("id") { guard id == nil else { return false }; id = scanner.uuid(); return id != nil }
                if key.isKey("tripID") { guard trip == nil else { return false }; trip = scanner.uuid(); return trip != nil }
                if key.isKey("storeBuildID") { guard build == nil else { return false }; build = scanner.string(); return build != nil }
                if key.isKey("version") { guard version == nil else { return false }; version = scanner.int(); return version != nil }
                if key.isKey("names") {
                    guard names == nil else { return false }
                    var found: [String: Entry] = [:]
                    guard scanner.object({ spot, inner in
                        guard let spotKey = String(bytes: spot, encoding: .utf8), found[spotKey] == nil, let entry = inner.offlinePlaceNameEntry() else { return false }
                        found[spotKey] = entry; return true
                    }) else { return false }
                    names = found; return true
                }
                return scanner.skip()
            }), scanner.atEnd(), let id, let trip, let build, let version, let names else { return nil }
            return OfflinePlaceNameSet(id: id, tripID: trip, storeBuildID: build, version: version, names: names)
        }
    }
}
