import Foundation
import Testing
@testable import JourneyCore

struct LocalPhotoPlaceCatalogTests {
    static let xml = """
    <osm version="0.6">
      <node id="1" lat="0" lon="0.001"><tag k="name" v="Test Café"/><tag k="name:ko" v="테스트 카페"/><tag k="amenity" v="cafe"/></node>
      <node id="2" lat="0.001" lon="0.002"><tag k="name" v="Test Café"/><tag k="alt_name" v="Second Branch;Branch Two"/><tag k="amenity" v="cafe"/></node>
      <node id="3" lat="0.001" lon="0.003"><tag k="name" v="Test Road"/><tag k="highway" v="traffic_signals"/></node>
      <node id="4" lat="0.002" lon="0.003"><tag k="amenity" v="cafe"/></node>
      <node id="5" lat="0" lon="0.002"/>
      <node id="6" lat="0.002" lon="0.003"><tag k="name:ja" v="神社"/><tag k="historic" v="shrine"/></node>
      <node id="7" lat="0.002" lon="0.004"><tag k="name" v=""/><tag k="name:fr" v="Musée Test"/><tag k="tourism" v="museum"/></node>
      <way id="10"><nd ref="1"/><nd ref="5"/><nd ref="2"/><nd ref="3"/><tag k="highway" v="residential"/></way>
    </osm>
    """
    @Test func sameNameSquareAndStationStayDistinctWithoutAddingRoutingGeometry() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        let original = try helper.photo(fixture, "Square.jpg")
        let checksum = try FileDigest.sha256(of: original)
        let (library, trip) = try await helper.trip(fixture)
        let photo = try #require(try await library.snapshot().photos.first)
        let priorPin = try GeoCoordinate(latitude: 0.0003, longitude: 0.0004)
        let prior = try await library.setPhotoPlaceAnchor(photoID: photo.id, expectedRevisionID: nil,
            placeName: "Prior position", coordinate: priorPin, radiusMeters: 10, reason: "Synthetic manual position")
        let analysis = try await library.analyzeTrip(tripID: trip.trip.id, photoEvidence: .exifGPSAndHumanPlaces)
        let before = try await library.tripWorkspace(tripID: trip.trip.id)
        let additions = """
        <node id="20" lat="0" lon="0.001"><tag k="name" v="Market Square"/><tag k="railway" v="station"/></node>
        <way id="20"><nd ref="1"/><nd ref="5"/><nd ref="2"/><nd ref="1"/><tag k="name" v="Market Square"/><tag k="place" v="square"/></way>
        <way id="21"><nd ref="1"/><nd ref="5"/><nd ref="999"/><nd ref="1"/><tag k="name" v="Market Square"/><tag k="place" v="square"/></way>
        """
        let file = fixture.root.appendingPathComponent("Square.osm")
        try Data(Self.xml.replacingOccurrences(of: "</osm>", with: additions + "</osm>").utf8).write(to: file)
        let source = try await library.importNetwork(at: file, origin: .synthetic)
        let graph = try await library.network(datasetID: source.id)
        #expect(graph.ways.map(\.id) == [10])
        let result = try await library.searchPhotoPlaces(datasetID: source.id, query: "Market Square")
        #expect(result.matches.map(\.category) == ["place=square", "railway=station"])
        let area = try #require(result.matches.first)
        #expect(area.wayID == 20 && area.nodeID == nil && area.areaRadiusMeters != nil)
        await #expect(throws: LibraryError.self) {
            try await library.setPhotoPlaceAnchor(photoID: photo.id, expectedRevisionID: prior.id, placeName: area.name,
                coordinate: area.coordinate, radiusMeters: nil, reason: "No derived pin", mapPlace: area)
        }
        let saved = try await library.setPhotoPlaceAnchor(photoID: photo.id, expectedRevisionID: prior.id, placeName: area.name,
            coordinate: nil, radiusMeters: nil, reason: "Reviewed the venue, exact location unknown", mapPlace: area)
        let reopened = try LibrarySession.open(at: fixture.library)
        let anchor = try #require(try await reopened.snapshot().temporal.locationRevision(for: photo.id)?.manualAnchor)
        #expect(anchor.coordinate == nil && anchor.mapPlace == area)
        let after = try await reopened.tripWorkspace(tripID: trip.trip.id)
        #expect(after.isAnalysisStale == false && after.observations == before.observations)
        #expect(after.photos.first?.coordinate == priorPin && after.photos.first?.manualAnchor == anchor)
        #expect(try await reopened.analyzeTrip(tripID: trip.trip.id, photoEvidence: .exifGPSAndHumanPlaces).id == analysis.id)
        let export = fixture.root.appendingPathComponent("Export")
        try FileManager.default.createDirectory(at: export, withIntermediateDirectories: false)
        let sidecar = try await reopened.exportSidecar(photoID: photo.id, to: export)
        let xmp = try String(contentsOf: sidecar, encoding: .utf8)
        #expect(xmp.contains("journey:mapPlaceWay=\"20\"") && !xmp.contains("exif:GPSLatitude="))
        let cleared = try await reopened.clearPhotoPlaceAnchor(photoID: photo.id, expectedRevisionID: saved.id)
        #expect(cleared.manualAnchor == prior.manualAnchor)
        #expect(try await reopened.tripWorkspace(tripID: trip.trip.id).isAnalysisStale == false)
        #expect(try FileDigest.sha256(of: original) == checksum)
    }

    @Test func nearbyCandidatesUseCurrentLocalSourcesWithoutWritingLocations() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Generated nearby places")
        let file = fixture.root.appendingPathComponent("Nearby.osm")
        try Data(Self.xml.utf8).write(to: file)
        let nearby = try await library.importNetwork(at: file, origin: .openStreetMap)
        let alternate = fixture.root.appendingPathComponent("Duplicate.osm")
        try Data((Self.xml + "\n").utf8).write(to: alternate)
        _ = try await library.importNetwork(at: alternate, origin: .openStreetMap)
        let broken = fixture.root.appendingPathComponent("Broken.osm")
        try Data(Self.xml.replacingOccurrences(of: "Test Café", with: "Invalid after import").utf8).write(to: broken)
        let brokenSource = try await library.importNetwork(at: broken, origin: .openStreetMap)
        let db = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(Data("corrupt".utf8)), .text(brokenSource.id.uuidString)])
        let center = try GeoCoordinate(latitude: 0, longitude: 0.001)
        let result = try await library.nearbyPhotoPlaces(center: center, radiusMeters: 180)
        #expect(result.matches.map { $0.place.nodeID } == [1, 2])
        #expect(result.matches.first?.distanceMeters == 0)
        #expect(result.matches.allSatisfy { $0.place.attribution == nearby.attribution })
        #expect(result.checkedSources == 2 && result.unavailableSources == 1 && result.deferredSources == 0)
        let distant = try GeoCoordinate(latitude: 50, longitude: 30)
        let noCoverage = try await library.nearbyPhotoPlaces(center: distant)
        #expect(noCoverage.matches.isEmpty && noCoverage.checkedSources == 0)
        #expect(try await library.snapshot().temporal.locationRevisions.isEmpty)
    }

    @Test func namesRetainSourceCoordinatesAndDuplicateAlternatives() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at:fixture.library,title:"Generated catalog")
        let file = fixture.root.appendingPathComponent("Named.osm")
        let translations = (0..<40).map { "<tag k='name:aa\($0)' v='Alias \($0)'/>" }.joined()
        let names = "<node id='8' lat='0.003' lon='0.003'><tag k='name:ko' v='아덴공원'/><tag k='leisure' v='park'/>\(translations)</node><node id='9' lat='0.003' lon='0.004'><tag k='name' v='숲'/><tag k='leisure' v='park'/></node>"
        try Data(Self.xml.replacingOccurrences(of:"</osm>",with:names+"</osm>").utf8).write(to:file)
        let dataset = try await library.importNetwork(at:file,origin:.synthetic)
        let result = try await library.searchPhotoPlaces(datasetID:dataset.id,query:"test cafe")
        #expect(result.matches.count == 2 && result.totalMatches == 2)
        #expect(result.matches.map(\.nodeID) == [1,2])
        #expect(result.matches.allSatisfy { $0.datasetID == dataset.id && $0.datasetSHA256 == dataset.contentDigest })
        #expect(result.matches[0].coordinate == (try GeoCoordinate(latitude:0,longitude:0.001)))
        #expect(result.matches[0].name == "Test Café")
        #expect(try await library.searchPhotoPlaces(datasetID:dataset.id,query:"테스트 카페").matches.map(\.nodeID) == [1])
        #expect(try await library.searchPhotoPlaces(datasetID:dataset.id,query:"branch two").matches.map(\.nodeID) == [2])
        #expect(try await library.searchPhotoPlaces(datasetID:dataset.id,query:"神社").matches.map(\.nodeID) == [6])
        #expect(try await library.searchPhotoPlaces(datasetID:dataset.id,query:"Musee").matches.map(\.nodeID) == [7])
        #expect(try await library.searchPhotoPlaces(datasetID:dataset.id,query:"아덴공원").matches.map(\.nodeID) == [8])
        #expect(try await library.searchPhotoPlaces(datasetID:dataset.id,query:"숲").matches.map(\.nodeID) == [9])
        #expect(try await library.searchPhotoPlaces(datasetID:dataset.id,query:"Test Road").matches.isEmpty)
        #expect(try await library.searchPhotoPlaces(datasetID:dataset.id,query:"not present").matches.isEmpty)
        #expect(try await library.searchPhotoPlaces(datasetID:dataset.id,query:"test cafe",limit:1).totalMatches == 2)
        await #expect(throws:(any Error).self) { try await library.searchPhotoPlaces(datasetID:dataset.id,query:"") }
        await #expect(throws:(any Error).self) { try await library.searchPhotoPlaces(datasetID:dataset.id,query:"test",limit:0) }
    }
    @Test func selectedMapPlaceBindsRawSourceAndRoutesWithoutChangingOriginals() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        let first = try helper.photo(fixture,"A.jpg",coordinate:(0,0.001))
        let second = try helper.photo(fixture,"B.jpg",time:"2026:06:14 00:10:00",coordinate:nil)
        let hashes = try [first,second].map { try FileDigest.sha256(of:$0) }
        let (library,trip) = try await helper.trip(fixture)
        let target = try #require(try await library.snapshot().photos.first { $0.filename == "B.jpg" })
        let file = fixture.root.appendingPathComponent("Catalog.osm")
        try Data(Self.xml.utf8).write(to:file)
        let dataset = try await library.importNetwork(at:file,origin:.other,attribution:"Generated catalog credit",licenseURL:"https://example.invalid/catalog-license")
        let roads = fixture.root.appendingPathComponent("Routing.osm")
        try Data(RoutingPersistenceTests.xml.utf8).write(to:roads)
        let routingDataset = try await library.importNetwork(at:roads,origin:.synthetic)
        let center = try GeoCoordinate(latitude: 0, longitude: 0.001)
        let suggestions = try await library.nearbyPhotoPlaces(center: center)
        let match = try #require(suggestions.matches.first { $0.place.datasetID == dataset.id && $0.place.nodeID == 2 }?.place)
        await #expect(throws:(any Error).self) {
            try await library.setPhotoPlaceAnchor(photoID:target.id,expectedRevisionID:nil,placeName:match.name,
                coordinate:nil,radiusMeters:nil,reason:"A name-only association cannot retain a coordinate proof",mapPlace:match)
        }
        let saved = try await library.setPhotoPlaceAnchor(photoID:target.id,expectedRevisionID:nil,placeName:match.name,
            coordinate:match.coordinate,radiusMeters:50,reason:"Generated photo compared with retained map label",mapPlace:match)
        #expect(saved.manualAnchor?.mapPlace == match)
        let analysis = try await library.analyzeTrip(tripID:trip.trip.id,photoEvidence:.exifGPSAndCorrections)
        let movement = try #require(analysis.movements.first)
        let route = try await library.proposeRoadRoute(tripID:trip.trip.id,movementID:movement.id,datasetID:routingDataset.id,mode:.walking,maximumSnapDistance:10)
        let option = try #require(route.options.first)
        #expect(option.path.geometry.count == 3 && !option.path.wayIDs.isEmpty)
        _ = try await library.reviewRoadRoute(proposalID:route.id,pathID:option.id,reason:"Generated source-backed place")
        let output = fixture.root.appendingPathComponent("Export")
        try FileManager.default.createDirectory(at:output,withIntermediateDirectories:false)
        let exported = try await library.exportReviewedRoadRoute(proposalID:route.id,to:output)
        let geoJSON = try #require(JSONSerialization.jsonObject(with:Data(contentsOf:exported)) as? [String:Any])
        let properties = try #require((geoJSON["features"] as? [[String:Any]])?.first?["properties"] as? [String:Any])
        let places = try #require(properties["photoMapPlaces"] as? [[String:Any]])
        #expect(places.count == 1 && places[0]["attribution"] as? String == dataset.attribution && places[0]["licenseURL"] as? String == dataset.licenseURL)
        #expect((properties["sourceSHA256"] as? [String:String])?[dataset.id.uuidString] == dataset.contentDigest)
        let journal = try await library.startJournalDay(tripID:trip.trip.id,day:"2026-06-14")
        let frozen = try #require(journal.revision.sources.routes?.first)
        #expect(frozen.mapPlaces == [match] && frozen.attribution.contains(dataset.attribution))
        #expect(frozen.attribution.contains(dataset.licenseURL!))
        let xmp = try await library.exportSidecar(photoID:target.id,to:output)
        let xml = try String(contentsOf:xmp,encoding:.utf8)
        #expect(xml.contains("journey:mapPlaceNode=\"2\"") && xml.contains(match.datasetSHA256))
        #expect(xml.contains("journey:mapPlaceName=\"Test Café\""))
        let db = try Database(url:fixture.library.appendingPathComponent("Archive.sqlite"),create:false)
        let raw = try Data(contentsOf:file)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?",[.data(Data("corrupt".utf8)),.text(dataset.id.uuidString)])
        await #expect(throws:(any Error).self) { try await library.searchPhotoPlaces(datasetID:dataset.id,query:"test") }
        await #expect(throws:(any Error).self) { try await library.tripWorkspace(tripID:trip.trip.id) }
        await #expect(throws:(any Error).self) { try await library.tripWorkspace(tripID:trip.trip.id,analysisID:analysis.id) }
        await #expect(throws:(any Error).self) { try await library.recallMapSnapshot(tripID:trip.trip.id) }
        await #expect(throws:(any Error).self) { try await library.exportSidecar(photoID:target.id,to:fixture.root) }
        await #expect(throws:(any Error).self) { try await library.exportReviewedRoadRoute(proposalID:route.id,to:fixture.root) }
        await #expect(throws:(any Error).self) {
            try await library.setPhotoPlaceAnchor(photoID:target.id,expectedRevisionID:saved.id,placeName:match.name,
                coordinate:match.coordinate,radiusMeters:50,reason:"Corrupt map must refuse reuse",mapPlace:match)
        }
        #expect(try await library.snapshot().temporal.locationRevisions.count == 1)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?",[.data(raw),.text(dataset.id.uuidString)])
        let reopened = try LibrarySession.open(at:fixture.library)
        #expect(try await reopened.snapshot().temporal.locationRevision(for:target.id)?.manualAnchor?.mapPlace == match)
        #expect(try await reopened.tripWorkspace(tripID:trip.trip.id).isAnalysisStale == false)
        #expect(try [first,second].map { try FileDigest.sha256(of:$0) } == hashes)
        #expect(target.metadata.latitude == nil && target.metadata.longitude == nil)
        let cleared = try await reopened.clearPhotoPlaceAnchor(photoID: target.id, expectedRevisionID: saved.id)
        #expect(cleared.supersedesID == saved.id && cleared.manualAnchor == nil)
        let afterUndo = try LibrarySession.open(at: fixture.library)
        #expect(try await afterUndo.snapshot().temporal.locationRevision(for: target.id)?.id == cleared.id)
        #expect(try [first,second].map { try FileDigest.sha256(of:$0) } == hashes)
    }

    @Test func forgedPlaceFactsAndCoordinateRebindingAreRejectedWithoutWrites() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at:fixture.library,title:"Generated forged catalog")
        _ = try fixture.photo("Generated.jpg")
        _ = try await library.reference(folder:fixture.source)
        let photo = try #require(try await library.snapshot().photos.first)
        let file = fixture.root.appendingPathComponent("Catalog.osm")
        try Data(Self.xml.utf8).write(to:file)
        let dataset = try await library.importNetwork(at:file,origin:.synthetic)
        let match = try #require(try await library.searchPhotoPlaces(datasetID:dataset.id,query:"branch two").matches.first)
        let fields = try #require(JSONSerialization.jsonObject(with:JSONEncoder().encode(match)) as? [String:Any])
        let changes:[(String,Any)] = [("nodeID",1),("name","Another place"),("datasetSHA256",String(repeating:"a",count:64)),("method","unrecognized-version"),("attribution","Unrelated credit"),("coordinate",["latitude":0,"longitude":0.003])]
        for (key,value) in changes {
            var changed = fields; changed[key] = value
            let forged = try JSONDecoder().decode(PhotoMapPlaceReference.self,from:JSONSerialization.data(withJSONObject:changed))
            await #expect(throws:(any Error).self) {
                try await library.setPhotoPlaceAnchor(photoID:photo.id,expectedRevisionID:nil,placeName:forged.name,
                    coordinate:forged.coordinate,radiusMeters:nil,reason:"Generated invalid source binding",mapPlace:forged)
            }
        }
        #expect(throws:(any Error).self) {
            try ManualPhotoAnchor(placeName:match.name,coordinate:GeoCoordinate(latitude:0,longitude:0.003),radiusMeters:nil,
                reason:"Coordinates were edited",originalSHA256:photo.contentDigest,mapPlace:match)
        }
        #expect(try await library.snapshot().temporal.locationRevisions.isEmpty)
        let legacy = try ManualPhotoAnchor(placeName:"Legacy human name",coordinate:nil,radiusMeters:nil,reason:"Original association",originalSHA256:nil)
        let encoded = try JSONEncoder().encode(legacy)
        let legacyFields = try #require(JSONSerialization.jsonObject(with:encoded) as? [String:Any])
        #expect(legacyFields["mapPlace"] == nil && legacyFields["aiExplanation"] == nil)
        #expect(try JSONDecoder().decode(ManualPhotoAnchor.self,from:encoded) == legacy)
    }

}
