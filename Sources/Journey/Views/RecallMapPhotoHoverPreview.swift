import AppKit
import JourneyCore
import SwiftUI

/// Cached preview only. Hovering never changes selection or the map camera; one click on a photo
/// selects it, a double click opens its day in the itinerary with the photo shown large. The window is
/// as wide as the photos it shows: one, two or three in a row from the first. A spot of more than
/// three scrolls that row sideways by trackpad, mouse wheel or the arrow keys, and "사진 N장" opens it
/// away from its marker (downward when it stands below) into a grid three wide and up to three rows
/// high, scrolled up and down.
struct RecallMapPhotoHoverPreview: View {
  let group: RecallPhotoCluster
  let zone: String
  /// "3일차", or the days a group spans.
  let dayLabel: String
  /// The photo chosen in the itinerary, outlined in the row and the grid.
  var selectedID: UUID? = nil
  /// Changes when cached previews were remade, so the photos are read again.
  var revision = 0
  /// Starts with the grid open, for a spot of more than three.
  var startsExpanded = false
  /// The preview stands above its marker and grows upward: the caption and its button go under the
  /// photos, at the edge that stays, so the button is under the pointer before and after a press.
  var captionBelow = false
  /// Told when the button opened or closed the grid, which resizes the window under the pointer.
  var resized: () -> Void = {}
  /// A photo's cached thumbnail, read off the main thread.
  let thumbnail: @MainActor (UUID) async -> NSImage?
  let choose: (UUID) -> Void
  let openInItinerary: (UUID) -> Void
  /// The photo the list is on: the one paged to, or the one under the pointer; nil once it closes.
  var focus: (UUID?) -> Void = { _ in }
  @State private var expanded = false
  /// The photo at the row's leading edge, or one in the grid's top row. The scroll views follow it,
  /// and scrolling by hand sets it.
  @State private var leading: UUID?
  @State private var wheel = RecallMapPhotoWheel()
  @FocusState private var stripFocused: Bool
  private typealias Layout = RecallMapPhotoStripLayout
  private var ids: [UUID] { group.photos.map(\.id) }
  private var leadingIndex: Int { leading.flatMap(ids.firstIndex) ?? 0 }
  private var scrolls: Bool { Layout.expands(count: ids.count) }
  var body: some View {
    VStack(alignment: .leading, spacing: Layout.spacing) {
      // The caption stays at the edge the window grows from: on top over a grid that opens downward.
      if captionBelow { photos }
      HStack {
        Text(dayLabel)
        if scrolls {
          let shown = Layout.visibleRange(leading: leadingIndex, count: ids.count, expanded: expanded)
          Text("\(shown.lowerBound)–\(shown.upperBound) / \(ids.count)")
            .monospacedDigit().foregroundStyle(ArchiveTheme.supportingText)
        }
        Spacer()
        if scrolls {
          Button(action: toggle) {
            Label("사진 \(ids.count)장", systemImage: expanded ? "chevron.up" : "chevron.down")
              .labelStyle(.titleAndIcon)
          }
          .buttonStyle(.borderless)
          .help(expanded ? String(localized: "사진들을 한 줄로 접습니다") : captionBelow ? String(localized: "이 자리의 사진을 위로 펼쳐 봅니다") : String(localized: "이 자리의 사진을 아래로 펼쳐 봅니다"))
          .accessibilityLabel(expanded ? String(localized: "사진 \(String(describing: ids.count))장 접기") : String(localized: "사진 \(String(describing: ids.count))장 펼치기"))
        }
      }
      .font(ArchiveFont.caption)
      .frame(height: Layout.captionHeight)
      if !captionBelow { photos }
    }
    .padding(Layout.padding)
    .onAppear {
      if startsExpanded, scrolls { expanded = true }
      stripFocused = scrolls
    }
    .onChange(of: expanded) { stripFocused = scrolls }
    .onChange(of: leading, initial: true) { focus(leading ?? ids.first) }
    .onDisappear { wheel.stop(); focus(nil) }
  }

  /// Exactly the room of the photos shown: a row of one, two or three, or the opened grid's rows.
  private var photos: some View {
    Group {
      if expanded { grid } else { strip }
    }
    .frame(width: Layout.bodySize(count: ids.count, expanded: expanded).width,
      height: Layout.bodySize(count: ids.count, expanded: expanded).height, alignment: .topLeading)
    .focused($stripFocused)
    .focusEffectDisabled()
  }

  /// Every photo of the spot from the first, in one row. The window is exactly as wide as its photos up
  /// to three, and they start at its leading edge, so the first is never cut.
  private var strip: some View {
    ScrollView(.horizontal) {
      LazyHStack(alignment: .top, spacing: Layout.spacing) { cells }
        .scrollTargetLayout()
    }
    // The window is as high as the photos and their times; a scroll bar that takes room would cover
    // the times, and the caption above says which photos of how many are shown.
    .scrollIndicators(.never)
    .scrollTargetBehavior(.viewAligned)
    .scrollPosition(id: $leading, anchor: .leading)
    .defaultScrollAnchor(.leading)
    .focusable(scrolls)
    .onKeyPress(.leftArrow) { step(-1) }
    .onKeyPress(.rightArrow) { step(1) }
    // A wheel or a swipe up and down moves nothing sideways by itself; over the row it moves the photos.
    .onHover { inside in
      if inside, scrolls { wheel.start { _ = step($0) } } else { wheel.stop() }
    }
  }

  /// The same photos three to a row, scrolled up and down by the scroll view itself.
  private var grid: some View {
    ScrollView(.vertical) {
      LazyVGrid(
        columns: Array(repeating: GridItem(.fixed(Layout.cell.width), spacing: Layout.spacing, alignment: .topLeading),
          count: Layout.visibleCount),
        alignment: .leading, spacing: Layout.spacing
      ) { cells }
        .scrollTargetLayout()
    }
    .scrollIndicators(.never)
    .scrollTargetBehavior(.viewAligned)
    .scrollPosition(id: $leading, anchor: .top)
    .defaultScrollAnchor(.top)
    .focusable(Layout.scrollsDown(count: ids.count))
    .onKeyPress(.upArrow) { stepRows(-1) }
    .onKeyPress(.downArrow) { stepRows(1) }
  }

  /// A photo and its time under it, for the row and the grid alike; made only when it comes into view.
  private var cells: some View {
    ForEach(group.photos, id: \.id) { moment in
      VStack(alignment: .leading, spacing: 0) {
        RecallMapPreviewPhoto(photoID: moment.id, size: Layout.thumbnail, selected: moment.id == selectedID,
          revision: revision, thumbnail: thumbnail, choose: choose, openInItinerary: openInItinerary)
          .onHover { inside in focus(inside ? moment.id : leading ?? ids.first) }
        Text(moment.time.map { RecallText.time($0, zoneID: zone) } ?? " ")
          .font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText).lineLimit(1)
          .frame(width: Layout.thumbnail.width, height: Layout.captionHeight, alignment: .leading)
      }
    }
  }

  /// Opens the grid at the row that holds the photo the row stood at, and closes it back to a row that
  /// starts in the grid's top row.
  private func toggle() {
    wheel.stop()
    let next = expanded ? Layout.rowLeadingIndex(fromGrid: leadingIndex, count: ids.count)
      : Layout.gridLeadingIndex(from: leadingIndex, count: ids.count)
    expanded.toggle()
    if ids.indices.contains(next) { leading = ids[next] }
    resized()
  }

  private func step(_ count: Int) -> KeyPress.Result {
    let next = Layout.leadingIndex(from: leadingIndex, step: count, count: ids.count)
    guard scrolls, ids.indices.contains(next) else { return .ignored }
    withAnimation(.snappy) { leading = ids[next] }
    return .handled
  }

  private func stepRows(_ count: Int) -> KeyPress.Result {
    let next = Layout.gridLeadingIndex(from: leadingIndex, stepRows: count, count: ids.count)
    guard Layout.scrollsDown(count: ids.count), ids.indices.contains(next) else { return .ignored }
    withAnimation(.snappy) { leading = ids[next] }
    return .handled
  }
}

/// A wheel or a swipe that turns up and down, read while the pointer is over the strip, moves the
/// photos sideways: a notch of a plain wheel is one photo, and a trackpad or a smooth wheel moves a
/// photo for every stretch of points. A turn sideways is left to the scroll view.
@MainActor
private final class RecallMapPhotoWheel {
  private var monitor: Any?
  private var carry: CGFloat = 0
  func start(_ step: @escaping @MainActor (Int) -> Void) {
    guard monitor == nil else { return }
    carry = 0
    monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
      let began = event.phase.contains(.began), precise = event.hasPreciseScrollingDeltas
      let deltaX = event.scrollingDeltaX, deltaY = event.scrollingDeltaY
      let taken = MainActor.assumeIsolated {
        self.take(deltaX: deltaX, deltaY: deltaY, precise: precise, began: began, step: step)
      }
      return taken ? nil : event
    }
  }
  /// Whether the event turned up or down and so was the strip's; one that turned sideways is not.
  private func take(deltaX: CGFloat, deltaY: CGFloat, precise: Bool, began: Bool, step: (Int) -> Void) -> Bool {
    if began { carry = 0 }
    guard let steps = RecallMapPhotoStripLayout.wheelSteps(deltaX: deltaX, deltaY: deltaY, precise: precise,
      carry: &carry) else { return false }
    if steps != 0 { step(steps) }
    return true
  }
  func stop() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    carry = 0
  }
}

/// One photo of the preview: its cached thumbnail, read when the photo comes into the window; a click
/// selects it, a double click opens it large in the itinerary.
private struct RecallMapPreviewPhoto: View {
  let photoID: UUID
  let size: CGSize
  let selected: Bool
  let revision: Int
  let thumbnail: @MainActor (UUID) async -> NSImage?
  let choose: (UUID) -> Void
  let openInItinerary: (UUID) -> Void
  @State private var image: NSImage?
  var body: some View {
    Group {
      if let image { Image(nsImage: image).resizable().scaledToFit() }
      else { ProgressView().controlSize(.small) }
    }
    .frame(width: size.width, height: size.height)
    .background(.quaternary.opacity(0.5))
    .clipShape(.rect(cornerRadius: 4))
    .overlay { if selected { RoundedRectangle(cornerRadius: 4).strokeBorder(Color.accentColor, lineWidth: 2) } }
    .contentShape(.rect)
    .onTapGesture(count: 2) { openInItinerary(photoID) }
    .onTapGesture { choose(photoID) }
    .help("클릭하면 이 사진을 선택하고, 두 번 클릭하면 일정에서 크게 봅니다.")
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("사진")
    .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    .accessibilityAction { choose(photoID) }
    .accessibilityAction(named: Text("일정에서 크게 보기")) { openInItinerary(photoID) }
    .task(id: "\(photoID):\(revision)") {
      image = nil
      let loaded = await thumbnail(photoID)
      if !Task.isCancelled { image = loaded }
    }
  }
}
