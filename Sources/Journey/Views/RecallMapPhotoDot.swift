import JourneyCore
import SwiftUI

struct RecallMapPhotoDot: View {
  let group: RecallPhotoCluster
  let day: TripRecallDay
  let store: ArchiveStore
  let zone: String
  /// The dot stands where the other photos place it, not at a position this photo recorded.
  var estimated = false
  var place: String? = nil
  /// The trip's days, so the preview can name a group spanning several ("3-5일차").
  var days: [TripRecallDay] = []
  /// One click on the previewed photo selects it; a double click opens it in the itinerary.
  let choose: (UUID) -> Void
  let openInItinerary: (UUID) -> Void
  /// Where the dot stands on the map and how large the map is, asked when the pointer comes onto it:
  /// the preview opens on the side that keeps it inside the map.
  var mapPlace: () -> (anchor: CGPoint, size: CGSize)? = { nil }
  /// "기록 위치에서 31m 옮김" for each photo of the group the map stands on its road; usually none.
  var movedLabels: [UUID: String] = [:]
  /// The pointer came onto the dot or its preview, or left both: the map shows where a moved photo was recorded.
  var hovered: (Bool) -> Void = { _ in }
  /// The photo the preview is on (paged to or pointed at), nil once it closes: the map rings its dot.
  var focus: (UUID?) -> Void = { _ in }
  /// Set for a group the map spreads out under the pointer: resting on the dot spreads it (true) instead
  /// of opening the preview, and leaving gathers it again (false).
  var spread: ((Bool) -> Void)? = nil
  let select: () -> Void
  @State private var previewEdge = Edge.bottom
  @State private var markerHovered = false
  @State private var previewHovered = false
  @State private var showsPreview = false
  /// Opening or closing the preview's grid resizes it, which can leave the pointer outside: it is held
  /// open until the pointer is back on it, or for a moment at most.
  @State private var held = false
  @State private var resizes = 0
  /// Read here, not by the map: choosing a photo redraws its marks, not the map's lines.
  private var selected: Bool { group.photos.contains { $0.id == store.selectedPhotoID } }
  /// The move of the one photo the dot stands for, added to the labels the dot already has.
  private var movedLabel: String? { RecallMovedPhotos.label(movedLabels, group: group.photos.map(\.id), selected: store.selectedPhotoID) }
  var body: some View {
    Image(systemName: "camera.fill").font(.system(size: 13, weight: .semibold))
        .foregroundStyle(RecallMapStyle.color(day: day.number))
        .padding(5).background(.background, in: .circle)
        .overlay { Circle().stroke(RecallMapStyle.color(day: day.number), style: StrokeStyle(lineWidth: selected ? 2 : estimated ? 1.2 : 0.5, dash: estimated ? [3, 2.5] : [])) }
        .contentShape(.circle)
      // A click selects the spot; a double click opens its first photo in the itinerary.
      .onTapGesture(count: 2) { showsPreview = false; if let first = group.photos.first { openInItinerary(first.id) } }
      .onTapGesture { showsPreview = false; select() }
      .accessibilityAddTraits(.isButton)
      .accessibilityAction { select() }
      .accessibilityLabel("\(day.number)일차 · \(place.map { $0 + " · " } ?? "")\(estimated ? String(localized: "추정 위치") : String(localized: "촬영 지점"))\(movedLabel.map { " · " + $0 } ?? "") · 사진 \(group.photos.count)장 열기")
      .accessibilityAddTraits(selected ? [.isSelected] : [])
      .accessibilityAction(named: Text("사진 미리보기")) { showsPreview = true }
      .onHover { inside in
        if inside, !showsPreview, let place = mapPlace(), place.size.width > 0, place.size.height > 0 {
          previewEdge = RecallMapPhotoStripLayout.edge(anchor: place.anchor, map: place.size, count: group.photos.count)
        }
        markerHovered = inside
      }
      .task(id: markerHovered || previewHovered || held) {
        let hovered = markerHovered || previewHovered || held
        do { try await Task.sleep(for: .milliseconds(hovered ? 250 : 220)) }
        catch { return }
        // While a route is drawn or photos are moved, clicks on the dot belong to that; no preview opens over the map.
        if let spread {
          if hovered, !store.mapEditMode.isActive { spread(true) } else if !hovered { spread(false) }
          return
        }
        showsPreview = hovered && !store.mapEditMode.isActive
      }
      .task(id: resizes) {
        guard held else { return }
        do { try await Task.sleep(for: RecallMapPhotoStripLayout.resizeHold) }
        catch { return }
        held = false
      }
      .popover(isPresented: $showsPreview, arrowEdge: previewEdge) {
        RecallMapPhotoHoverPreview(group: group, zone: zone,
          dayLabel: (RecallPhotoClustering.dayLabel(group.photos, days: days) ?? String(localized: "\(String(describing: day.number))일차")) + (movedLabel.map { " · " + $0 } ?? ""),
          selectedID: store.selectedPhotoID, revision: store.previewRevision,
          captionBelow: RecallMapPhotoStripLayout.captionBelow(edge: previewEdge),
          resized: { held = true; resizes += 1 },
          thumbnail: { [store] id in
            guard let photo = store.photo(id) else { return nil }
            return await store.thumbnail(photo)
          },
          choose: { id in showsPreview = false; choose(id) },
          openInItinerary: { id in showsPreview = false; openInItinerary(id) },
          focus: focus)
          .onHover { inside in
            previewHovered = inside
            if inside { held = false }
          }
      }
      .onChange(of: showsPreview) { if !showsPreview { previewHovered = false; held = false } }
      .onChange(of: markerHovered || previewHovered) { _, inside in hovered(inside) }
      .onDisappear { hovered(false); spread?(false) }
  }
}
