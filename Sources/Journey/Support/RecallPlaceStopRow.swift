import SwiftUI
import JourneyCore

/// A 위치 in the itinerary: one line with its kind, name and time. A double click on the name (or 이름
/// 바꾸기) opens its name field, which finds places as the owner types.
struct RecallPlaceStopRow: View {
    let stop: TripPlaceStop
    let store: ArchiveStore
    let zone: String
    @Environment(\.undoManager) private var undoManager

    private var naming: Bool { store.placeStopState.naming == stop.id }
    private var placing: Bool { store.placeStopState.placing?.stopID == stop.id }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: Self.symbol(stop.kind)).foregroundStyle(.secondary).frame(width: 18)
            if naming {
                RecallPlaceStopNameField(stop: stop, store: store)
            } else {
                Text(stop.title).font(ArchiveFont.body).lineLimit(1)
                    .onDoubleClick(help: String(localized: "두 번 클릭: 이름 바꾸기")) { store.placeStopState.naming = stop.id }
            }
            Text((stop.timeIsEstimate ? "≈" : "") + RecallText.time(stop.time, zoneID: zone))
                .font(ArchiveFont.caption).monospacedDigit()
                .foregroundStyle(stop.timeIsEstimate ? AnyShapeStyle(.secondary) : AnyShapeStyle(ArchiveTheme.supportingText))
                .help(stop.timeIsEstimate ? String(localized: "앞뒤 일정으로 짐작한 시각") : String(localized: "직접 정한 시각"))
            if placing {
                Text("지도를 클릭해 자리를 정하세요").font(ArchiveFont.caption).foregroundStyle(.tint)
                // Esc does the same from the map (`RecallTripMapView`), which is on screen with or without this row.
                Button("그만두기") { store.cancelPlacingStop(undoManager: undoManager) }
                    .buttonStyle(.link).font(ArchiveFont.caption)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .contentShape(.rect)
        .contextMenu {
            Button("이름 바꾸기") { store.placeStopState.naming = stop.id }
            Button("지도에서 위치 옮기기") { store.beginPlacingStop(.stop(stop.id)) }
            Divider()
            Button("일정에서 빼기") { store.removePlaceStop(stop.id, undoManager: undoManager) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("위치: \(stop.title)")
    }

    static func symbol(_ kind: TripPlaceStop.Kind) -> String {
        switch kind {
        case .airportTerminal: "airplane"
        case .landmark: "building.columns"
        case .place: "mappin"
        }
    }
}
