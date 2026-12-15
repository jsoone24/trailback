import SwiftUI
import MapKit
import JourneyCore

/// The one edit row under the day map: the route being drawn, or 옮기기 상태. Nothing otherwise.
struct RecallMapEditPanel: View {
    let store: ArchiveStore
    @Bindable var presentation: RecallMapPresentation
    /// The day map's place search (nil: the map has none).
    var search: RecallMapSearchModel? = nil

    var body: some View {
        switch store.mapEditMode {
        case .drawingRoute(let drawing): RecallRouteDrawingPanel(store: store, drawing: drawing)
        case .placing(let scope):
            RecallMapPlacingPanel(store: store, placing: store.mapPlacing, scope: scope, presentation: presentation, search: search)
        case .none: EmptyView()
        }
    }
}

/// The row of 옮기기 상태: `[지도 | 위성]  사진을 끌어 옮기세요 · 3장 옮김   [장소 이름으로 찾기]   완료`, and the
/// 이어서 묻기 of the last move. 장소 이름으로 찾기 is the day map's own search field (a place chosen there
/// takes the one photo being moved with it). It takes the keyboard: the
/// arrows nudge the picked pins (⇧ further), Delete puts them back, Return and Esc are 완료 (they answer
/// the question instead while one shows, and are the search field's own while it is being typed in).
struct RecallMapPlacingPanel: View {
    let store: ArchiveStore
    let placing: RecallMapPlacing
    let scope: RecallMapPlacing.Scope
    @Bindable var presentation: RecallMapPresentation
    var search: RecallMapSearchModel?
    @Environment(\.undoManager) private var undoManager
    @FocusState private var focused: Bool

    private var single: UUID? {
        if case .photos(let ids) = scope, ids.count == 1 { return ids.first }
        return nil
    }
    private var asking: Bool { store.inPlaceEdits.followUp(at: .map) != nil }
    /// Return and Esc go to the question, or to the search field while it is being typed in (Return
    /// picks the place, Esc clears it), instead of ending move mode.
    private var keysTaken: Bool { asking || search?.isEditing == true }
    private var statusText: String {
        var text: String
        switch scope {
        case .all: text = String(localized: "사진을 끌어 옮기세요 · 묶음은 함께 옮겨집니다")
        case .photos(let ids):
            text = (ids.count > 1 ? String(localized: "사진 \(String(describing: ids.count))장 · ") : "") + (placing.armed ? String(localized: "사진을 끌거나 지도를 눌러 옮기세요") : String(localized: "사진을 끌어 옮기세요"))
        }
        if placing.movedCount > 0 { text += String(localized: " · \(String(describing: placing.movedCount))장 옮김") }
        return text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Picker("지도 배경", selection: $presentation.satellite) {
                    Text("지도").tag(false)
                    Text("위성").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .help("일반 지도와 위성 사진")
                Text(statusText)
                    .lineLimit(1).truncationMode(.tail)
                    .foregroundStyle(ArchiveTheme.supportingText)
                    .monospacedDigit()
                    .help("화살표: 조금씩 옮기기 (⇧: 크게) · Delete: 원래 위치로 · ⌘Z: 되돌리기 · Return·Esc: 완료")
                Spacer(minLength: 4)
                if let search {
                    Button("장소 이름으로 찾기", systemImage: "magnifyingglass", action: search.focus)
                        .help(single == nil ? "지도 검색에서 장소를 찾아 지도를 옮깁니다 · ⌘F"
                            : "지도 검색에서 장소를 찾아 사진을 그곳으로 옮깁니다 · ⌘F")
                }
                if !placing.picked.isEmpty {
                    Button("원래 위치로", systemImage: "arrow.uturn.backward", action: restore)
                        .help("고른 사진을 사진에 기록된 위치(없으면 앱이 짐작한 위치)로 되돌립니다 · Delete")
                }
                Button("완료", action: store.endMapPlacing)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(keysTaken ? nil : .defaultAction)
                    .help("옮기기를 마칩니다 · 옮긴 위치는 그대로 남습니다 · Return·Esc")
                if !keysTaken {
                    Button("", action: store.endMapPlacing).keyboardShortcut(.cancelAction).buttonStyle(.plain)
                        .frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
                }
            }
            EditFollowUpRow(store: store, site: .map)
        }
        .font(ArchiveFont.caption)
        .controlSize(.small)
        .padding(6)
        .background(.quaternary, in: .rect(cornerRadius: 6))
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onDeleteCommand(perform: restore)
        .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow], action: nudge)
        .onChange(of: placing.focusToken, initial: true) { focused = true }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("사진 위치 옮기기")
    }

    private func restore() { store.restorePickedPhotosOnMap(undoManager: undoManager) }
    private func nudge(_ press: KeyPress) -> KeyPress.Result {
        let direction: (dx: Int, dy: Int) = switch press.key {
        case .upArrow: (0, -1)
        case .downArrow: (0, 1)
        case .leftArrow: (-1, 0)
        default: (1, 0)
        }
        store.nudgePickedPhotosOnMap(RecallMapPlacing.nudgeStep(direction, large: press.modifiers.contains(.shift)), undoManager: undoManager)
        return .handled
    }
}

/// The one row under the day map while a route is drawn: how the selected stretch was travelled, one
/// line saying where the drawing stands, and 취소 and 저장. It takes the keyboard (Return saves, Esc
/// cancels, Delete takes a point out), also again after each click on the map, which takes no focus.
struct RecallRouteDrawingPanel: View {
    let store: ArchiveStore
    @Bindable var drawing: RecallOwnerRouteDraft
    @Environment(\.undoManager) private var undoManager
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Picker("이동 수단", selection: $drawing.pickerMode) {
                ForEach(Array(RecallOwnerRouteDraft.modes.enumerated()), id: \.element) { index, mode in
                    Label(RecallOwnerRouteDraft.title(mode), systemImage: RecallOwnerRouteDraft.symbol(mode))
                        .labelStyle(.iconOnly)
                        .help("\(RecallOwnerRouteDraft.title(mode)) · ⌥⌘\(index + 1)")
                        .tag(mode)
                }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            .help(String(localized: "고른 점부터 도착까지의 이동 수단 · ") + RecallOwnerRouteDraft.modes.enumerated()
                .map { "\(RecallOwnerRouteDraft.title($1)) ⌥⌘\($0 + 1)" }.joined(separator: " · "))
            Text(drawing.statusText)
                .lineLimit(1).truncationMode(.tail)
                .foregroundStyle(ArchiveTheme.supportingText)
                .monospacedDigit()
            if drawing.showsProgress || drawing.isSaving {
                ProgressView().controlSize(.small)
            }
            Spacer(minLength: 4)
            if let via = drawing.selectedVia {
                Button("점 지우기", systemImage: "trash") { drawing.remove(via.id) }
                    .help("고른 점을 지웁니다 · Delete")
            }
            Button("취소", action: store.cancelRouteDrawing)
                .keyboardShortcut(.cancelAction)
                .help("그리던 경로를 닫습니다 · Esc · ⌘Z로 되살릴 수 있습니다")
            Button("저장") { store.saveRouteDrawing(undoManager: undoManager) }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .help("이 경로를 저장합니다 · Return")
        }
        .font(ArchiveFont.caption)
        .controlSize(.small)
        .padding(6)
        .background(.quaternary, in: .rect(cornerRadius: 6))
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onDeleteCommand(perform: drawing.removeSelectedOrLast)
        .onChange(of: drawing.pickerMode) { drawing.applyPickerMode() }
        .onChange(of: drawing.focusToken, initial: true) { focused = true }
        .onChange(of: undoManager.map(ObjectIdentifier.init), initial: true) { drawing.undoManager = undoManager }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("경로 그리기")
    }
}

/// The route being drawn, on the day map above its other lines: each leg as found along the roads (or
/// straight, as asked for) in the accent colour on a white casing, a leg no road joined in the faint
/// dots of an unknown connection, a leg still being found as a thin straight line, the clicked points
/// as handles to drag, and "출발" and "도착" at the two photos.
///
/// The drawing is read in `body` alone, never where the layer is made: the map's own content then does
/// not follow every click, routed leg or dragged point.
struct RecallRouteDrawingLayer: MapContent {
    let drawing: RecallOwnerRouteDraft
    let proxy: MapProxy
    /// The map is a satellite photo: an unrouted leg takes the white unknown line.
    var satellite = false

    var body: some MapContent {
        let legs = drawing.shownLegs
        let nodes = drawing.session?.nodes ?? []
        let selected = drawing.session?.selected
        ForEach(legs) { leg in
            let points = leg.geometry.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
            switch leg.state {
            case .pending:
                MapPolyline(coordinates: points)
                    .stroke(Color.accentColor.opacity(0.5), style: StrokeStyle(lineWidth: 2, lineCap: .round))
            case .unrouted:
                MapPolyline(coordinates: points)
                    .stroke(RecallMapStyle.unknownLine(satellite: satellite), style: RecallMapStyle.unknown)
            case .roads, .straight:
                MapPolyline(coordinates: points)
                    .stroke(.white, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                MapPolyline(coordinates: points)
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            }
        }
        ForEach(nodes) { node in
            let coordinate = CLLocationCoordinate2D(latitude: node.coordinate.latitude, longitude: node.coordinate.longitude)
            switch node.role {
            case .via:
                Annotation("지나간 곳", coordinate: coordinate, anchor: .center) {
                    RecallRouteDrawingHandle(selected: node.id == selected) { location in
                        guard let point = proxy.convert(location, from: .global),
                              let target = try? GeoCoordinate(latitude: point.latitude, longitude: point.longitude) else { return }
                        drawing.drag(node.id, to: target)
                    } ended: {
                        drawing.endDrag()
                    } remove: {
                        drawing.remove(node.id)
                    }
                }.annotationTitles(.hidden)
            case .start, .end:
                Annotation(node.role == .start ? String(localized: "출발") : String(localized: "도착"), coordinate: coordinate, anchor: .bottom) {
                    RecallRouteDrawingEndMark(title: node.role == .start ? String(localized: "출발") : String(localized: "도착"), selected: node.id == selected)
                }.annotationTitles(.hidden)
            }
        }
    }
}

/// A clicked point: a small white circle ringed in the accent colour, filled and a little larger while
/// it is the selected one. It drags; a right click takes it out.
struct RecallRouteDrawingHandle: View {
    let selected: Bool
    let moved: (CGPoint) -> Void
    let ended: () -> Void
    let remove: () -> Void
    var body: some View {
        Circle()
            .fill(selected ? Color.accentColor : .white)
            .overlay { Circle().stroke(Color.accentColor, lineWidth: 2) }
            .frame(width: selected ? 12 : 10, height: selected ? 12 : 10)
            .frame(width: 22, height: 22)
            .contentShape(.circle)
            .highPriorityGesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { moved($0.location) }
                .onEnded { _ in ended() })
            .contextMenu { Button("이 점 지우기", systemImage: "trash", action: remove) }
            .help("끌어서 옮기기 · 오른쪽 클릭: 이 점 지우기")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(selected ? String(localized: "고른 경로 점") : String(localized: "경로 점"))
            .accessibilityAction(named: Text("이 점 지우기"), remove)
    }
}

/// "출발" or "도착" above the photo the route starts or ends at. It leaves clicks to the photo below.
struct RecallRouteDrawingEndMark: View {
    let title: String
    let selected: Bool
    var body: some View {
        Text(title)
            .font(ArchiveFont.caption.weight(.semibold))
            .foregroundStyle(selected ? Color.white : Color.accentColor)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(selected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.background), in: .capsule)
            .overlay { Capsule().stroke(Color.accentColor, lineWidth: 1.5) }
            .padding(.bottom, 16)
            .allowsHitTesting(false)
            .accessibilityLabel(title + (selected ? String(localized: " · 고름") : ""))
    }
}

/// While a route is drawn, a thin dotted line from the selected point to the pointer: where the next
/// click joins. It reads the pointer alone, so a mouse move redraws only this line.
struct RecallRouteDrawingRubberBand: View {
    let pointer: RecallRouteDrawingPointer
    let drawing: RecallOwnerRouteDraft
    let proxy: MapProxy
    var body: some View {
        // Read here, in this view's own body: a mouse move or a click redraws this line alone.
        let location = pointer.location
        let from = drawing.session.flatMap { session in session.nodes.first { $0.id == session.selected }?.coordinate }
        Canvas { context, _ in
            guard let location, let from,
                  let start = proxy.convert(CLLocationCoordinate2D(latitude: from.latitude, longitude: from.longitude), to: .local) else { return }
            var path = Path()
            path.move(to: start)
            path.addLine(to: location)
            context.stroke(path, with: .color(.accentColor.opacity(0.8)), style: StrokeStyle(lineWidth: 1.2, lineCap: .round, dash: [2, 4]))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
