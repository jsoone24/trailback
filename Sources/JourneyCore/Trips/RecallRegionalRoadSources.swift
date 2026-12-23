import Foundation

/// Local source ordering only. A source covering all waypoints still has to pass
/// the router's access, connectivity, time and retained-byte checks.
enum RecallRegionalRoadSources {
    static func candidates(points: [TrackObservation], datasets: [NetworkDataset],
        verifiedExtents: [UUID: NetworkCoverageExtent], preferredDatasetID: UUID?) throws -> [UUID] {
        _ = try RecallRouteStageInput(points: points)
        // Road data fetched area by area runs to hundreds of sets for a library of several trips.
        guard datasets.count <= 4096, Set(datasets.map(\.id)).count == datasets.count else {
            throw LibraryError.temporal(String(localized: "서로 다른 도로 자료 4096개 이하를 비교하세요."))
        }
        return datasets.filter { dataset in
            verifiedExtents[dataset.id].map { extent in points.allSatisfy { extent.contains($0.coordinate) } } ?? false
        }.sorted { first, last in
            let a = first.id == preferredDatasetID, b = last.id == preferredDatasetID
            if a != b { return a }
            if first.importedAt != last.importedAt { return first.importedAt > last.importedAt }
            return first.id.uuidString < last.id.uuidString
        }.map(\.id)
    }

    // MARK: Joined areas

    /// The rules a long hop's road is matched under: over the stored areas across its rectangle joined
    /// (`joined`). A road saved under earlier rules for a long hop is matched again.
    static let joinedVersion = "joined-areas-v3"
    /// The rules the road of a move the owner gave a walk, drive or ride is matched under when it is joined
    /// by itself (`LibrarySession.proposeOwnerRoad`): over its wider ring, the areas nearest its line first,
    /// within `maximumOwnerJoinedAreas`, with the streets away from its photos left out of a drive.
    /// Automatic hops keep `joinedVersion` and its rules.
    static let ownerJoinedVersion = "joined-areas-owner-v1"
    /// The rules an automatic long drive whose road the areas across it could not join in its time is
    /// matched again under (`LibrarySession.proposeWiderGroundRoads`): the owner's join over its wider
    /// ring, with every photo at the automatic snap radius.
    static let widenedJoinedVersion = "joined-areas-widened-v1"
    /// At most this many areas, and this many road nodes, are joined for one hop: the node limit keeps the
    /// search about as large as over one big area, and the area count lets a long drive cross the chain of
    /// small areas fetched along it.
    static let maximumJoinedAreas = 16
    /// For a move the owner gave a road mode the area count only guards against a library of thousands of
    /// tiny areas: a long drive across the chain of small areas pulled along it is limited by its nodes.
    static let maximumOwnerJoinedAreas = 256
    static let maximumJoinedNodes = 1_500_000

    /// A stored area by its saved bounds: what choosing the areas to join reads (no area's bytes).
    struct StoredArea {
        let id: UUID
        let nodes: Int
        let extent: NetworkCoverageExtent
        /// The rectangle an automatic area was asked for: it holds every road there of its kind. Nil for
        /// an area the owner imported, which holds every road of its extent.
        var asked: OpenStreetMapAreas.Box? = nil
        /// It holds every street and path of its bounds, not only main roads: an area the owner imported,
        /// or an automatic area of every street. A photo inside it lies near any road there is.
        var allStreets = true
        /// The bounds every road it holds lies within: the rectangle it was asked for, else its extent.
        func holds(_ point: GeoCoordinate, marginMeters: Double) -> Bool {
            guard extent.contains(point, marginMeters: marginMeters) else { return false }
            guard let asked else { return true }
            let latitude = marginMeters / 111_320, longitude = marginMeters / max(1_000, 111_320 * cos(point.latitude * .pi / 180))
            return asked.south - latitude <= point.latitude && point.latitude <= asked.north + latitude
                && asked.west - longitude <= point.longitude && point.longitude <= asked.east + longitude
        }
    }

    /// The areas a road is matched over: the bounds of its roads (for an area with railways, those of
    /// its roads), and no ferry-only area.
    static func storedAreas(_ datasets: [NetworkDataset]) -> [StoredArea] {
        datasets.compactMap { dataset in
            guard !dataset.title.hasPrefix(LibrarySession.autoFerriesTitle) else { return nil }
            let extent = dataset.includesTransportWays == true ? dataset.verifiedRoadSubsetMetadata?.extent : dataset.coverageExtentV1
            guard let extent, extent.isUsable else { return nil }
            let automatic = dataset.title.hasPrefix(LibrarySession.autoMainTitle) || dataset.title.hasPrefix(LibrarySession.autoStreetsTitle)
            return StoredArea(id: dataset.id, nodes: dataset.nodeCount, extent: extent,
                asked: automatic ? OpenStreetMapAreas.Box(fileTitle: dataset.title) : nil,
                allStreets: !dataset.title.hasPrefix(LibrarySession.autoMainTitle))
        }
    }

    /// Whether a hop through these positions is long enough for its road to stray from the one area
    /// that holds its ends: longer than the street hops whose areas hold every street around them.
    static func isLong(_ points: [GeoCoordinate]) -> Bool {
        zip(points, points.dropFirst()).reduce(0.0) { $0 + GeoMath.distance($1.0, $1.1) } > OpenStreetMapAreas.streetHopMeters
    }

    /// The stored areas a long hop is matched over joined, `lead` first: every area whose bounds cross
    /// the hop's whole rectangle with the main-road margin around it (the road between two places far
    /// apart may bend well off the line between them, out of an area that holds both, and back), widest
    /// across the rectangle first, within `maximumJoinedAreas` and `maximumJoinedNodes`. Each position is
    /// held by one of them (within `marginMeters`). OSM ids are shared, so the areas join where they
    /// overlap. Empty for a short hop, when the lead already holds every road of the whole rectangle (it
    /// was asked for that rectangle or more: other areas only add what lies outside it), or when fewer
    /// than two areas would be joined.
    ///
    /// With `ownerRingMeters`, for a move the owner gave a road mode (`ownerJoinedVersion`): the margin is
    /// at least that ring, up to `maximumOwnerJoinedAreas` are joined, each position is held by an area of
    /// every street where there is one (an area of main roads only may hold a photo with no road near it),
    /// and the others follow by how near they lie to the line through the positions, so the node budget
    /// goes to the ground the road most likely crosses, not to the widest area off to one side.
    static func joined(points: [GeoCoordinate], areas: [StoredArea], lead: UUID?, marginMeters: Double = 100,
                       ownerRingMeters: Double? = nil) -> [UUID] {
        guard isLong(points), let first = points.first, let last = points.last else { return [] }
        let south = points.map(\.latitude).min() ?? 0, north = points.map(\.latitude).max() ?? 0
        let west = points.map(\.longitude).min() ?? 0, east = points.map(\.longitude).max() ?? 0
        // A hop across the antimeridian is left to the areas that hold it.
        guard east - west <= 180, let southWest = try? GeoCoordinate(latitude: south, longitude: west),
              let northEast = try? GeoCoordinate(latitude: north, longitude: east) else { return [] }
        let owner = ownerRingMeters != nil
        let pad = max(ownerRingMeters ?? 0, OpenStreetMapAreas.mainRoadMargin(GeoMath.distance(first, last), latitude: (south + north) / 2))
        let rectangle = OpenStreetMapAreas.Box(southWest, northEast, padMeters: pad)
        var measured: [(area: StoredArea, covered: Double, off: Double)] = []
        for area in areas {
            if let covered = overlap(area.extent, rectangle) { measured.append((area, covered, owner ? distance(area, toLine: points) : 0)) }
        }
        measured.sort { a, b in
            if a.off != b.off { return a.off < b.off }
            return a.covered == b.covered ? a.area.id.uuidString < b.area.id.uuidString : a.covered > b.covered
        }
        let crossing = measured.map(\.area)
        let mostAreas = owner ? maximumOwnerJoinedAreas : maximumJoinedAreas
        var chosen: [StoredArea] = [], nodes = 0
        func add(_ area: StoredArea) -> Bool {
            if chosen.contains(where: { $0.id == area.id }) { return true }
            guard chosen.count < mostAreas, nodes + area.nodes <= maximumJoinedNodes else { return false }
            chosen.append(area); nodes += area.nodes
            return true
        }
        if let lead {
            guard let area = crossing.first(where: { $0.id == lead }), !holdsAll(area, rectangle), add(area) else { return [] }
        }
        for point in points {
            if owner {
                if chosen.contains(where: { $0.allStreets && $0.holds(point, marginMeters: marginMeters) }) { continue }
                if let streets = crossing.first(where: { $0.allStreets && $0.holds(point, marginMeters: marginMeters) }), add(streets) { continue }
            }
            if chosen.contains(where: { $0.extent.contains(point, marginMeters: marginMeters) }) { continue }
            guard let area = crossing.first(where: { $0.extent.contains(point, marginMeters: marginMeters) }), add(area) else { return [] }
        }
        for area in crossing { _ = add(area) }
        return chosen.count >= 2 ? chosen.map(\.id) : []
    }

    /// Whether an area holds every road of the rectangle: the rectangle it was asked for, or else the
    /// extent of its data, takes in the whole of it (to about ten metres, as a title keeps five decimals).
    private static func holdsAll(_ area: StoredArea, _ box: OpenStreetMapAreas.Box) -> Bool {
        let slack = 0.000_1
        if let asked = area.asked {
            return asked.south <= box.south + slack && asked.north >= box.north - slack
                && asked.west <= box.west + slack && asked.east >= box.east - slack
        }
        guard area.extent.south <= box.south, area.extent.north >= box.north else { return false }
        let west = (box.west.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        return [-360.0, 0, 360].contains { shift in
            area.extent.west <= west + shift && west + shift + box.width <= area.extent.west + area.extent.longitudeSpan
        }
    }

    /// How far an area lies from the line through the positions, in degrees of latitude (longitude scaled
    /// to the latitude): 0 when the line crosses it. An automatic area is measured by the rectangle it was
    /// asked for, where its roads are: its extent also holds whole ways that run far out of it. Measured
    /// at points along each leg, about every hundredth of a degree, so that it is read from bounds alone.
    static func distance(_ area: StoredArea, toLine points: [GeoCoordinate]) -> Double {
        let middle: Double = ((points.first?.latitude ?? 0) + (points.last?.latitude ?? 0)) / 2
        let scale: Double = cos(middle * .pi / 180)
        struct Bounds { let south, north, west, span: Double }
        let extent: Bounds = area.asked.map { box -> Bounds in
            Bounds(south: box.south, north: box.north, west: (box.west.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360), span: box.width)
        } ?? Bounds(south: area.extent.south, north: area.extent.north, west: area.extent.west, span: area.extent.longitudeSpan)
        let low = extent.west, high = extent.west + extent.span
        func off(_ latitude: Double, _ longitude: Double) -> Double {
            let dy = max(0, extent.south - latitude, latitude - extent.north)
            let east = (longitude.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
            let dx: Double = [-360.0, 0, 360].map { (shift: Double) -> Double in max(0, low - (east + shift), (east + shift) - high) }.min() ?? 0
            return (dy * dy + dx * scale * dx * scale).squareRoot()
        }
        var nearest = Double.infinity
        for (a, b) in zip(points, points.dropFirst()) {
            let steps = max(1, min(512, Int((max(abs(b.latitude - a.latitude), abs(b.longitude - a.longitude)) / 0.01).rounded(.up))))
            for step in 0...steps {
                let t = Double(step) / Double(steps)
                nearest = min(nearest, off(a.latitude + (b.latitude - a.latitude) * t, a.longitude + (b.longitude - a.longitude) * t))
                if nearest == 0 { return 0 }
            }
        }
        return nearest
    }

    /// How much of the rectangle an area's bounds cover, in square degrees (longitude scaled to the
    /// rectangle's latitude); nil when they do not meet it.
    private static func overlap(_ extent: NetworkCoverageExtent, _ box: OpenStreetMapAreas.Box) -> Double? {
        let height = min(extent.north, box.north) - max(extent.south, box.south)
        guard height >= 0 else { return nil }
        // Longitudes on 0..<360, as the extent keeps them; the box may wrap past 360 by one turn.
        let west = (box.west.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        let low = extent.west, high = extent.west + extent.longitudeSpan
        var width = -1.0
        for shift in [-360.0, 0, 360] {
            let a = max(low, west + shift), b = min(high, west + box.width + shift)
            width = max(width, b - a)
        }
        guard width >= 0 else { return nil }
        return height * width * cos((box.south + box.north) / 2 * .pi / 180)
    }

    /// How far from a drive's positions an automatic area of every street keeps its streets when joined.
    static let streetsKeptMeters = 2_000.0
    static let mainRoadHighways = Set(OpenStreetMapAreas.mainRoads.split(separator: "|").map(String.init))

    /// Whether a joined area is taken with its main roads only for a drive through `positions`: an
    /// automatic area of every street whose asked rectangle lies more than `streetsKeptMeters` from all of
    /// them. An area the owner imported, one of main roads only, or one near a position keeps every road.
    static func keepsOnlyMainRoads(_ dataset: NetworkDataset, positions: [GeoCoordinate]) -> Bool {
        guard !positions.isEmpty, dataset.title.hasPrefix(LibrarySession.autoStreetsTitle),
              let box = OpenStreetMapAreas.Box(fileTitle: dataset.title) else { return false }
        return !positions.contains { point in
            let latitude = streetsKeptMeters / 111_320, longitude = streetsKeptMeters / max(1_000, 111_320 * cos(point.latitude * .pi / 180))
            return box.south - latitude <= point.latitude && point.latitude <= box.north + latitude
                && box.west - longitude <= point.longitude && point.longitude <= box.east + longitude
        }
    }

    /// An area's network with its main roads only (`OpenStreetMapAreas.mainRoads`); railways and ferry
    /// lines stay, as every node does.
    static func mainRoadsOnly(_ network: RoadNetwork) -> RoadNetwork {
        RoadNetwork(nodes: network.nodes, ways: network.ways.filter { way in way.tags["highway"].map(mainRoadHighways.contains) ?? true },
            restrictions: network.restrictions, warnings: network.warnings,
            namedPlaceAreas: network.namedPlaceAreas, indoorReferenceWays: network.indoorReferenceWays)
    }

    /// The areas of a joined network taken with their main roads only (`mainRoadsOnly`), as the network
    /// and a road found over it are told apart by: empty when every area is whole.
    static func mainRoadsNote(_ ids: Set<UUID>) -> String {
        ids.isEmpty ? "" : "|main:" + ids.map(\.uuidString).sorted().joined(separator: ",")
    }

    /// What a joined source is asked under: every area of it by its content.
    static func joinedDigest(_ datasets: [NetworkDataset]) -> String {
        "joined:" + RouteFirstRoads.digest(datasets.map { "\($0.id.uuidString):\($0.contentDigest):\($0.includesTransportWays == true)" }.sorted())
    }
}
