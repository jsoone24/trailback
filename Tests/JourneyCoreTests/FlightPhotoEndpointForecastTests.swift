import Foundation
import Testing
@testable import JourneyCore

struct FlightPhotoEndpointForecastTests {
    func annotation(from: (Double,Double), to: (Double,Double), duration: Double = 3600) throws -> FlightEvidenceAnnotation {
        .init(label: "Generated declared endpoints", departure: TripTests.start, arrival: TripTests.start.addingTimeInterval(duration),
            from: try GeoCoordinate(latitude: from.0, longitude: from.1), to: try GeoCoordinate(latitude: to.0, longitude: to.1),
            attribution: "Generated declaration only, no recorded flight track")
    }
    @Test func endpointTimeForecastCrossesDatelineAndRetainsExplicitModelAssumptions() throws {
        let input = try annotation(from: (0,179), to: (0,-179))
        let forecast = try #require(try FlightPhotoEndpointForecast.make(at: TripTests.start.addingTimeInterval(1800), annotation: input,
            maximumSpeed: 400, endpointRadius: 50000, timeTolerance: 900))
        #expect(abs(abs(forecast.coordinate.longitude)-180) < 0.00001)
        #expect(forecast.progressFraction == 0.5 && forecast.elapsedSeconds == 1800)
        #expect(forecast.conditionalRadiusMeters > 1_000_000)
        #expect(forecast.assumptions.contains { $0.contains("실제") && $0.contains("GPS") })
        #expect(forecast.method == "declared-flight-endpoint-time-forecast-v1")
    }
    @Test func longHaulForecastFollowsSphericalProgressAndBoundsStayFinite() throws {
        let input = try annotation(from: (30.0,120.0), to: (40.0,-60.0), duration: 13*3600)
        let forecast = try #require(try FlightPhotoEndpointForecast.make(at: TripTests.start.addingTimeInterval(6.5*3600), annotation: input,
            maximumSpeed: 400, endpointRadius: 50000, timeTolerance: 900))
        #expect(forecast.coordinate.latitude > 60)
        #expect(forecast.conditionalRadiusMeters.isFinite && forecast.conditionalRadiusMeters <= Double.pi*6_371_008.8)
        let departure = try #require(try FlightPhotoEndpointForecast.make(at: input.departure, annotation: input,
            maximumSpeed: 400, endpointRadius: 50000, timeTolerance: 900))
        #expect(GeoMath.distance(departure.coordinate,input.from) < 0.1 && abs(departure.conditionalRadiusMeters - 410000) < 0.1)
    }
    @Test func missingUniqueGeometryImpossibleTimesAndExtrapolationRemainUnknown() throws {
        for input in try [annotation(from: (0,0), to: (0,0)), annotation(from: (0,0), to: (0,180), duration: 86400), annotation(from: (0,0), to: (0,90), duration: 1)] {
            #expect(try FlightPhotoEndpointForecast.make(at: input.departure, annotation: input,
                maximumSpeed: 400, endpointRadius: 50000, timeTolerance: 900) == nil)
        }
        let input = try annotation(from: (0,0), to: (0,1))
        #expect(try FlightPhotoEndpointForecast.make(at: input.departure.addingTimeInterval(-1), annotation: input,
            maximumSpeed: 400, endpointRadius: 50000, timeTolerance: 900) == nil)
        #expect(throws: (any Error).self) { try FlightPhotoEndpointForecast.make(at: input.departure, annotation: input,
            maximumSpeed: .infinity, endpointRadius: 50000, timeTolerance: 900) }
    }
    @Test func storedForecastRoundTripKeepsModelAndRejectsMalformedBoundsOrActualGPSClaim() throws {
        let input = try annotation(from: (0,179), to: (0,-179))
        let forecast = try #require(try FlightPhotoEndpointForecast.make(at: TripTests.start.addingTimeInterval(1800), annotation: input,
            maximumSpeed: 400, endpointRadius: 50000, timeTolerance: 900))
        let data = try JSONEncoder().encode(forecast)
        #expect(try JSONDecoder().decode(FlightPhotoEndpointForecast.self, from: data) == forecast)
        let original = try #require(JSONSerialization.jsonObject(with: data) as? [String:Any])
        for (field, value) in [("progressFraction", 0.6 as Any), ("conditionalRadiusMeters", -1 as Any), ("method", "actual-gps" as Any)] {
            var changed = original; changed[field] = value
            let bad = try JSONSerialization.data(withJSONObject: changed)
            #expect(throws: (any Error).self) { try JSONDecoder().decode(FlightPhotoEndpointForecast.self, from: bad) }
        }
    }

}
