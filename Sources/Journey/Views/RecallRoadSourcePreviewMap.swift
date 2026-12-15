import JourneyCore
import MapKit
import SwiftUI

struct RecallRoadSourcePreviewMap: View {
    let segments: [RoadMode: [[GeoCoordinate]]]
    var anchors: [RoadPortionAttachment] = []
    init(geometry: [RoadMode: [GeoCoordinate]]) { segments = geometry.mapValues { [$0] } }
    init(segments: [RoadMode: [[GeoCoordinate]]], anchors: [RoadPortionAttachment] = []) { self.segments = segments; self.anchors = anchors }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                if segments[.walking] != nil {
                    Label("도보 후보 · 점선", systemImage: "figure.walk").foregroundStyle(.teal)
                }
                if segments[.driving] != nil {
                    Label("차량 후보 · 점선", systemImage: "car").foregroundStyle(.orange)
                }
                if segments[.cycling] != nil {
                    Label("자전거 후보 · 점선", systemImage: "bicycle").foregroundStyle(.green)
                }
            }
            Map(initialPosition: .automatic, interactionModes: [.pan, .zoom]) {
                ForEach(Array((segments[.driving] ?? []).indices), id: \.self) { i in
                    MapPolyline(coordinates: coordinates(segments[.driving]?[i] ?? []))
                        .stroke(.orange, style: RecallMapStyle.inferred(width: 5))
                }
                ForEach(Array((segments[.walking] ?? []).indices), id: \.self) { i in
                    MapPolyline(coordinates: coordinates(segments[.walking]?[i] ?? []))
                        .stroke(.teal, style: RecallMapStyle.inferred(width: 4))
                }
                ForEach(Array((segments[.cycling] ?? []).indices), id: \.self) { i in
                    MapPolyline(coordinates: coordinates(segments[.cycling]?[i] ?? []))
                        .stroke(.green, style: RecallMapStyle.inferred(width: 4))
                }
                ForEach(anchors) { anchor in
                    Annotation("위치 기록", coordinate: .init(latitude: anchor.point.coordinate.latitude,
                                                       longitude: anchor.point.coordinate.longitude)) {
                        Circle().fill(.white).overlay { Circle().strokeBorder(.indigo, lineWidth: 2) }
                            .frame(width: 12, height: 12)
                    }.annotationTitles(.hidden)
                }
            }
            .mapStyle(.standard)
            .frame(height: 180)
            .clipShape(.rect(cornerRadius: 8))
        }
    }

    private func coordinates(_ points: [GeoCoordinate]) -> [CLLocationCoordinate2D] {
        points.map { .init(latitude: $0.latitude, longitude: $0.longitude) }
    }
}
