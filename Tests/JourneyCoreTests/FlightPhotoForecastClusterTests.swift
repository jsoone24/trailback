import Foundation
import Testing
@testable import JourneyCore

struct FlightPhotoForecastClusterTests {
    private func record(_ longitude: Double, photoID: UUID = UUID()) throws -> FlightPhotoForecastRevision {
        let start=TripTests.start
        let annotation=FlightEvidenceAnnotation(label:"Generated forecast",departure:start,arrival:start.addingTimeInterval(3600),
            from:try GeoCoordinate(latitude:0,longitude:longitude-0.01),to:try GeoCoordinate(latitude:0,longitude:longitude+0.01),attribution:"Synthetic declaration")
        let forecast=try #require(try FlightPhotoEndpointForecast.make(at:start.addingTimeInterval(1800),annotation:annotation,
            maximumSpeed:400,endpointRadius:50000,timeTolerance:900))
        return .init(id:UUID(),tripID:UUID(),tripRevisionID:UUID(),flightProposalID:UUID(),flightReviewID:nil,flightEvidenceID:UUID(),
            evidenceDigest:"fixture",photoID:photoID,correctedTime:start.addingTimeInterval(1800),clockRevisionID:nil,metadataSignature:"fixture",
            forecast:forecast,enabled:true,reason:"Synthetic display only",createdAt:start,supersedesID:nil)
    }

    @Test func viewportWrapIncludesBothSidesOfDatelineAndRetainsExactForecastCenters() throws {
        let records=try [record(179.9),record(-179.9),record(0)]
        let groups=try FlightPhotoForecastClustering.groups(records,center:GeoCoordinate(latitude:0,longitude:180),
            latitudeSpan:10,longitudeSpan:10,width:600,height:400)
        #expect(Set(groups.flatMap(\.records).map(\.id))==Set(records.prefix(2).map(\.id)))
        #expect(groups.allSatisfy {$0.coordinate==$0.records.first?.forecast.coordinate})
        #expect(records.count==3 && records.allSatisfy {$0.forecast.method==FlightPhotoEndpointForecast.methodVersion})
    }

    @Test func theCellIsSizedForTheScreenWhileTheWiderRegionIsGrouped() throws {
        let records=try (-40...40).map {try record(Double($0))}
        let center=try GeoCoordinate(latitude:0,longitude:0)
        // Over the whole region four groups would need a coarse cell; the screen itself holds few forecasts.
        let whole=try FlightPhotoForecastClustering.groups(records,center:center,latitudeSpan:90,longitudeSpan:90,width:9000,height:9000,maximumClusters:4)
        let screen=RecallMapWindow(latitude:0,longitude:0,latitudeSpan:6,longitudeSpan:6)
        let counted=try FlightPhotoForecastClustering.groups(records,center:center,latitudeSpan:90,longitudeSpan:90,width:9000,height:9000,maximumClusters:4,counting:screen)
        #expect(whole.count<=4 && counted.count>whole.count)
        #expect(counted.filter {screen.contains($0.coordinate)}.count<=4)
        #expect(counted.flatMap(\.records).count==records.count)
        // A pan of the screen within the region leaves the groups as they are.
        let panned=try FlightPhotoForecastClustering.groups(records,center:center,latitudeSpan:90,longitudeSpan:90,width:9000,height:9000,maximumClusters:4,
            counting:RecallMapWindow(latitude:0,longitude:10,latitudeSpan:6,longitudeSpan:6))
        #expect(panned==counted)
    }

    @Test func densityIsBoundedWithoutDroppingPhotosAndInvalidRequestsFail() throws {
        let records=try (-100...100).map {try record(Double($0))}
        let center=try GeoCoordinate(latitude:0,longitude:0)
        let groups=try FlightPhotoForecastClustering.groups(records,center:center,
            latitudeSpan:180,longitudeSpan:360,width:20000,height:10000,maximumClusters:4)
        #expect(groups.count<=4 && groups.flatMap(\.records).count==records.count)
        #expect(Set(groups.flatMap(\.records).map(\.photoID))==Set(records.map(\.photoID)))
        #expect(throws:(any Error).self) {try FlightPhotoForecastClustering.groups([records[0],records[0]],center:center,latitudeSpan:10,longitudeSpan:10,width:600,height:400)}
        #expect(throws:(any Error).self) {try FlightPhotoForecastClustering.groups(records,center:center,latitudeSpan:.nan,longitudeSpan:10,width:600,height:400)}
        #expect(throws:(any Error).self) {try FlightPhotoForecastClustering.groups(records,center:center,latitudeSpan:10,longitudeSpan:10,width:.infinity,height:400)}
    }
}
