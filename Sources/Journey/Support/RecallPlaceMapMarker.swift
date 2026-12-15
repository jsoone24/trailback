import SwiftUI
import JourneyCore

/// The pin of a `RecallPlaceMapMark`: a small disc in the day's colour with the place's glyph, or, for a
/// suggestion, an empty dashed ring. The right-click menu adds, removes or moves it, the same as its row.
struct RecallPlaceMapMarker: View {
    let mark: RecallPlaceMapMark
    let color: Color
    let store: ArchiveStore
    @Environment(\.undoManager) private var undoManager

    private var placing: Bool {
        if case .stop(let id) = mark.role { return store.placeStopState.placing?.stopID == id }
        return false
    }

    private var focused: Bool { store.mapPlaceFocus?.markID == mark.id }

    var body: some View {
        Group {
            if mark.isSuggestion {
                Image(systemName: mark.systemImage).font(.system(size: 10, weight: .semibold)).foregroundStyle(color)
                    .frame(width: 22, height: 22)
                    .background(.background.opacity(0.85), in: .circle)
                    .overlay { Circle().strokeBorder(color, style: StrokeStyle(lineWidth: 1.5, dash: [3, 2.5])) }
            } else {
                Image(systemName: mark.systemImage).font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(color, in: .circle)
                    .overlay { Circle().strokeBorder(.white, lineWidth: 1.5) }
            }
        }
        // Being placed: lifted, with an accent ring; the next click on the map sets it.
        .overlay { if placing { Circle().strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [4, 3])).padding(-5) } }
        // Asked for from its itinerary row: an accent ring and its name, for a few seconds.
        .overlay { if focused { Circle().strokeBorder(Color.accentColor, lineWidth: 2.5).padding(-6) } }
        .overlay(alignment: .top) {
            if focused {
                Text(mark.title).font(ArchiveFont.caption.weight(.semibold)).lineLimit(1).fixedSize()
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.background, in: .capsule).shadow(color: .black.opacity(0.2), radius: 1.5, y: 0.5)
                    .offset(y: -28).allowsHitTesting(false)
            }
        }
        .shadow(color: .black.opacity(placing ? 0.35 : 0.2), radius: placing ? 4 : 1.5, y: placing ? 2 : 0.5)
        .scaleEffect(placing ? 1.1 : focused ? 1.3 : 1)
        .animation(.snappy, value: focused)
        .help(mark.isSuggestion ? String(localized: "\(String(describing: mark.title)) · 제안 · 오른쪽 클릭으로 일정에 추가") : mark.title)
        .contextMenu { menu }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(mark.isSuggestion ? String(localized: "제안: \(String(describing: mark.title))") : String(localized: "위치: \(String(describing: mark.title))"))
    }

    @ViewBuilder private var menu: some View {
        switch mark.role {
        case .suggestion(let suggestion):
            Button("일정에 추가") { store.acceptSuggestion(suggestion, undoManager: undoManager) }
            Button("제안 지우기") { store.dismissSuggestion(suggestion, undoManager: undoManager) }
        case .stop(let id):
            Button("지도에서 위치 옮기기") { store.beginPlacingStop(.stop(id)) }
            Button("일정에서 빼기") { store.removePlaceStop(id, undoManager: undoManager) }
        case .landmark(let id):
            if let visit = store.recallLandmarkVisits?.visit(id) {
                Button("일정에서 빼기") { store.answerLandmarkVisit(visit, .rejected, undoManager: undoManager) }
            }
        }
    }
}
