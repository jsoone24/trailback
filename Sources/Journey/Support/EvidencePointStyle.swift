import SwiftUI
import JourneyCore

/// The map and offline diagram use the same provenance shapes, independent of color.
enum EvidencePointStyle: Int, CaseIterable {
    case recorded, serviceEstimate, reviewedEstimate, humanPlace

    init(_ origin: TrackObservation.Origin) {
        switch origin {
        case .recordedTrack, .reportedLocation, .photoGPS: self = .recorded
        case .timelineDerived: self = .serviceEstimate
        case .reviewedPhotoLocation, .automaticPhotoPlace: self = .reviewedEstimate
        case .humanPhotoPlace: self = .humanPlace
        }
    }
    var symbol: String {
        switch self {
        case .recorded: "circle.fill"
        case .serviceEstimate: "square.fill"
        case .reviewedEstimate: "triangle.fill"
        case .humanPlace: "diamond.fill"
        }
    }
    var color: Color {
        switch self {
        case .recorded: .blue
        case .serviceEstimate: .gray
        case .reviewedEstimate: .purple
        case .humanPlace: .orange
        }
    }
    var legend: String {
        switch self {
        case .recorded: String(localized: "원: 원시 위치 기록·사진 GPS")
        case .serviceEstimate: String(localized: "사각형: 서비스 추정 위치")
        case .reviewedEstimate: String(localized: "삼각형: 검토한 위치 추정")
        case .humanPlace: String(localized: "마름모: 직접 연결한 장소")
        }
    }
    func path(in frame: CGRect) -> Path {
        switch self {
        case .recorded: Path(ellipseIn: frame)
        case .serviceEstimate: Path(frame)
        case .reviewedEstimate:
            Path { path in
                path.move(to: CGPoint(x: frame.midX, y: frame.minY))
                path.addLine(to: CGPoint(x: frame.maxX, y: frame.maxY))
                path.addLine(to: CGPoint(x: frame.minX, y: frame.maxY))
                path.closeSubpath()
            }
        case .humanPlace:
            Path { path in
                path.move(to: CGPoint(x: frame.midX, y: frame.minY))
                path.addLine(to: CGPoint(x: frame.maxX, y: frame.midY))
                path.addLine(to: CGPoint(x: frame.midX, y: frame.maxY))
                path.addLine(to: CGPoint(x: frame.minX, y: frame.midY))
                path.closeSubpath()
            }
        }
    }
}
