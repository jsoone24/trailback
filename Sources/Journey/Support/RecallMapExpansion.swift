import SwiftUI
import JourneyCore

/// A photo group opened up close on the day map: every photo of it is an icon of its own, the rest of
/// the map steps back, and the capsule at the top leads back (Esc, a click on empty map, another day).
struct RecallMapExpansion: Equatable {
    /// The photos opened, in time order. After 한 곳으로 모으기 or 나눠 보기 the whole bundle's.
    var photoIDs: [UUID]
    let dayID: String
    /// The group's title on the map when it had one (a place name).
    let place: String?
}

/// A photo group spread out under the pointer: while the pointer rests on a group's icon, or on the
/// photo icons it spread into, each photo stands where it was taken; a moment after the pointer leaves
/// them all, the group gathers into its one icon again. Nothing else on the map changes.
@MainActor @Observable final class RecallMapPeek {
    private(set) var shown: RecallMapExpansion?
    @ObservationIgnored private var inside = Set<String>()
    @ObservationIgnored private var closing: Task<Void, Never>?

    /// The pointer came onto `part` (the group's icon or one of its photos): `open` is the group to spread.
    func enter(_ part: String, open: RecallMapExpansion? = nil) {
        closing?.cancel(); closing = nil
        if let open, shown?.photoIDs != open.photoIDs { shown = open; inside = [] }
        inside.insert(part)
    }

    func leave(_ part: String) {
        inside.remove(part)
        guard inside.isEmpty, shown != nil else { return }
        closing?.cancel()
        closing = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self, self.inside.isEmpty else { return }
            self.shown = nil
        }
    }

    func close() {
        closing?.cancel(); closing = nil; inside = []
        if shown != nil { shown = nil }
    }
}

/// Where the icons of an opened group stand: each photo at its own position on the map, and only
/// photos that share a spot on screen (`stackPoints`) fanned out on a small ring around it, each joined
/// to its own position by a leader line. No position is made up; only the icons move. At most
/// `iconLimit` photos get an icon (the annotation budget), evenly through the group's time, and a spot's
/// ring holds at most `ringLimit`; the others stay the map's photo dots.
enum RecallMapSpider {
    struct Item: Equatable, Sendable {
        let id: UUID
        /// The icon's place, in points from the cluster's centre (x right, y down).
        let icon: CGPoint
        /// The photo's own position on the map, in points from the cluster's centre.
        let own: CGPoint
    }
    struct Cluster: Identifiable, Equatable, Sendable {
        var id: UUID { items[0].id }
        /// The first photo's position: the cluster's annotation stands there.
        let centre: GeoCoordinate
        let items: [Item]
        /// Half the side of the square that holds every icon, in points.
        var reach: CGFloat { items.map { max(abs($0.icon.x), abs($0.icon.y), abs($0.own.x), abs($0.own.y)) }.max() ?? 0 }
    }
    struct Layout: Equatable, Sendable {
        let clusters: [Cluster]
        /// The photos drawn as an icon; the rest of the group keeps its dots.
        let iconIDs: Set<UUID>
        static let empty = Layout(clusters: [], iconIDs: [])
    }
    /// Photos closer than this on screen share a spot and are fanned out.
    static let stackPoints = 4.0
    static let ringLimit = 12
    /// Photo icons on the map at most (§X8's budget).
    static let iconLimit = 80

    /// - Parameters:
    ///   - photos: the photos in time order with the positions the map stands them at.
    ///   - metresPerPoint: the zoom; `heading`: the compass direction at the top of the map.
    static func layout(_ photos: [(id: UUID, coordinate: GeoCoordinate)], metresPerPoint: Double, heading: Double = 0,
                       icon: Double = 32) -> Layout {
        guard metresPerPoint.isFinite, metresPerPoint > 0, !photos.isEmpty else { return .empty }
        // The photos that get an icon, evenly through the group's time, the first and the last always.
        let chosen: [(id: UUID, coordinate: GeoCoordinate)]
        if photos.count <= iconLimit { chosen = photos } else {
            let step = Double(photos.count - 1) / Double(iconLimit - 1)
            chosen = (0..<iconLimit).map { photos[Int((Double($0) * step).rounded())] }
        }
        // Each photo joins the first spot within `stackPoints` of it, else starts a spot: no chain of
        // photos a few points apart grows into one ring.
        let reach = stackPoints * metresPerPoint, cell = max(reach, 0.01) / 111_320
        struct Key: Hashable { let row: Int, column: Int }
        func key(_ coordinate: GeoCoordinate) -> Key {
            Key(row: Int(floor(coordinate.latitude / cell)),
                column: Int(floor(coordinate.longitude * max(0.01, cos(coordinate.latitude * .pi / 180)) / cell)))
        }
        var spots: [[Int]] = [], index: [Key: [Int]] = [:]
        for (number, photo) in chosen.enumerated() {
            let here = key(photo.coordinate)
            var joined: Int?
            search: for row in (here.row - 1)...(here.row + 1) {
                for column in (here.column - 1)...(here.column + 1) {
                    for spot in index[Key(row: row, column: column)] ?? []
                        where GeoMath.distance(chosen[spots[spot][0]].coordinate, photo.coordinate) < reach {
                        joined = spot; break search
                    }
                }
            }
            // A full ring takes no more icons: the photo stays a dot under it, never a second ring there.
            if let joined { if spots[joined].count < ringLimit { spots[joined].append(number) } } else {
                index[here, default: []].append(spots.count)
                spots.append([number])
            }
        }
        let clusters = spots.map { numbers in
            let centre = chosen[numbers[0]].coordinate
            guard numbers.count > 1 else { return Cluster(centre: centre, items: [Item(id: chosen[numbers[0]].id, icon: .zero, own: .zero)]) }
            // A ring round the spot, wide enough for its icons (at most `ringLimit`), starting at the top.
            let radius = max(icon * 1.1, (icon + 4) * Double(numbers.count) / (2 * .pi))
            let items = numbers.enumerated().map { place, number in
                let angle = -Double.pi / 2 + 2 * .pi * Double(place) / Double(numbers.count)
                return Item(id: chosen[number].id, icon: CGPoint(x: radius * cos(angle), y: radius * sin(angle)),
                            own: offset(of: chosen[number].coordinate, from: centre, metresPerPoint: metresPerPoint, heading: heading))
            }
            return Cluster(centre: centre, items: items)
        }
        return Layout(clusters: clusters, iconIDs: Set(clusters.flatMap { $0.items.map(\.id) }))
    }

    /// Where `coordinate` stands on screen from `centre`, in points (x right, y down), at a zoom and heading.
    static func offset(of coordinate: GeoCoordinate, from centre: GeoCoordinate, metresPerPoint: Double, heading: Double) -> CGPoint {
        guard metresPerPoint.isFinite, metresPerPoint > 0 else { return .zero }
        let turn = heading * .pi / 180
        let north = (coordinate.latitude - centre.latitude) * 111_320
        var longitude = coordinate.longitude - centre.longitude
        if longitude > 180 { longitude -= 360 } else if longitude < -180 { longitude += 360 }
        let east = longitude * 111_320 * cos(centre.latitude * .pi / 180)
        return CGPoint(x: (east * cos(turn) - north * sin(turn)) / metresPerPoint,
                       y: -(east * sin(turn) + north * cos(turn)) / metresPerPoint)
    }
}

/// The ring round the photo the hover list or an opened icon is on, where the map stands it. It reads
/// the focus itself, so stepping through the list redraws this ring alone, not the map's content.
struct RecallMapFocusRing: View {
    let focus: RecallMapPhotoFocus
    /// Each photo's place, in points from where the ring's view stands on the map.
    let offset: (UUID) -> CGPoint?
    var body: some View {
        if let id = focus.photoID, let point = offset(id) {
            Circle().fill(Color.accentColor.opacity(0.25))
                .overlay { Circle().stroke(Color.accentColor, lineWidth: 2.5) }
                .frame(width: 14, height: 14)
                .offset(x: point.x, y: point.y)
                .allowsHitTesting(false)
        }
    }
}

/// One photo of an opened group: its thumbnail in a circle with the day's rim, dashed where the map
/// stands it at an estimated position. A click chooses it; a double click opens it in the itinerary.
struct RecallMapExpandedPhoto: View {
    let photoID: UUID
    let store: ArchiveStore
    let color: Color
    var estimated = false
    let help: String
    let choose: () -> Void
    let open: () -> Void
    let hovered: (Bool) -> Void
    /// The photo the map's focus is on (`RecallMapPhotoFocus`), which the pointer resting on it sets: it shows
    /// large above its icon. One focus for the whole map, so only one photo is ever shown large.
    var enlarges = false
    @State private var image: NSImage?
    private var selected: Bool { store.selectedPhotoID == photoID }
    private var rim: StrokeStyle { StrokeStyle(lineWidth: selected ? 3 : 2, dash: estimated ? [3, 2.5] : []) }
    @ViewBuilder private var picture: some View {
        if let image { Image(nsImage: image).resizable().scaledToFill() }
        else { Image(systemName: "photo").font(.system(size: 12)).foregroundStyle(.secondary) }
    }
    private var circle: some View {
        picture
            .frame(width: 32, height: 32)
            .background(.background)
            .clipShape(.circle)
            .overlay { Circle().strokeBorder(selected ? Color.accentColor : color, style: rim) }
            .shadow(color: .black.opacity(0.25), radius: 1.5, y: 1)
    }
    /// The large photo's longer side.
    static let enlargedSide: CGFloat = 220
    private var enlarged: some View {
        let size = image.map { RecallMapExpandedPhoto.fit($0.size, in: Self.enlargedSide) } ?? CGSize(width: Self.enlargedSide, height: Self.enlargedSide * 3 / 4)
        return picture
            .frame(width: size.width, height: size.height)
            .background(.background)
            .clipShape(.rect(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? Color.accentColor : color, lineWidth: 2) }
            .shadow(color: .black.opacity(0.3), radius: 6, y: 2)
            // It stands clear above the icon, so the pointer stays on the icon and the icons around it.
            .offset(y: -(size.height / 2 + 16 + 4))
            .allowsHitTesting(false)
            .transition(.opacity.combined(with: .scale(scale: 0.6, anchor: .bottom)))
    }
    /// `size` scaled to fit a square of `side`, keeping its proportions.
    static func fit(_ size: CGSize, in side: CGFloat) -> CGSize {
        guard size.width > 0, size.height > 0 else { return CGSize(width: side, height: side) }
        let scale = side / max(size.width, size.height)
        return CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
    }
    var body: some View {
        circle
        .contentShape(.circle)
        .overlay { if enlarges { enlarged } }
        .animation(.easeOut(duration: 0.12), value: enlarges)
        .onTapGesture(count: 2, perform: open)
        .onTapGesture(perform: choose)
        .onHover(perform: hovered)
        .help(help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(help)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { choose() }
        .accessibilityAction(named: Text("일정에서 크게 보기")) { open() }
        .task(id: "\(photoID):\(store.previewRevision)") {
            guard let photo = store.photo(photoID) else { return }
            let loaded = await store.thumbnail(photo)
            if !Task.isCancelled { image = loaded }
        }
    }
}

/// A cluster of an opened group: its icons on their ring, each with a thin line to where it was taken.
struct RecallMapSpiderView<Icon: View>: View {
    let cluster: RecallMapSpider.Cluster
    let color: Color
    /// Photos at an estimated position: their base dot is hollow, as the map's photo dots are.
    let estimated: Set<UUID>
    let focus: RecallMapPhotoFocus
    @ViewBuilder let icon: (RecallMapSpider.Item) -> Icon
    var body: some View {
        let side = (cluster.reach + 20) * 2
        ZStack {
            if cluster.items.count > 1 {
                Path { path in
                    for item in cluster.items {
                        path.move(to: CGPoint(x: side / 2 + item.own.x, y: side / 2 + item.own.y))
                        path.addLine(to: CGPoint(x: side / 2 + item.icon.x, y: side / 2 + item.icon.y))
                    }
                }
                .stroke(color.opacity(0.8), lineWidth: 1)
                .allowsHitTesting(false)
                ForEach(cluster.items, id: \.id) { item in
                    let hollow = estimated.contains(item.id)
                    Circle().fill(hollow ? Color.white : color).frame(width: 5, height: 5)
                        .overlay { Circle().stroke(hollow ? color : .white, lineWidth: 1) }
                        .position(x: side / 2 + item.own.x, y: side / 2 + item.own.y)
                        .allowsHitTesting(false)
                }
            }
            RecallMapFocusRing(focus: focus) { id in
                cluster.items.first { $0.id == id }.map { CGPoint(x: $0.own.x, y: $0.own.y) }
            }
            ForEach(cluster.items, id: \.id) { item in
                // The photo under the pointer stands over its neighbours, so its large view is not covered.
                icon(item).position(x: side / 2 + item.icon.x, y: side / 2 + item.icon.y)
                    .zIndex(focus.photoID == item.id ? 1 : 0)
            }
        }
        .frame(width: side, height: side)
    }
}

/// The capsule over an opened group: the way back, what the group is, and how the map shows it.
struct RecallMapExpansionCapsule: View {
    let title: String
    let times: String?
    let count: Int
    /// "한 곳으로 모으기" or "나눠 보기", with its action, when the group is one bundle the owner may change.
    var change: (title: String, help: String, action: () -> Void)?
    /// "앱 판단으로 되돌리기", once the owner chose for the bundle.
    var reset: (() -> Void)?
    let close: () -> Void
    var body: some View {
        HStack(spacing: 10) {
            Button(action: close) { Label("지도로 돌아가기", systemImage: "chevron.backward") }
                .buttonStyle(.borderless)
                .help("묶음을 닫고 앞서 보던 지도로 돌아갑니다 (지도에서 esc)")
            Divider().frame(height: 14)
            Text([title, times, AppLanguage.photos(count)].compactMap { $0 }.joined(separator: " · "))
                .lineLimit(1).truncationMode(.middle)
                .monospacedDigit()
            if let change {
                Divider().frame(height: 14)
                Button(change.title, action: change.action).buttonStyle(.borderless).help(change.help)
            }
            if let reset {
                Button("앱 판단으로 되돌리기", action: reset).buttonStyle(.borderless)
                    .help("묶음은 일정에 그대로 두고, 지도에서 한 곳으로 볼지 나눠 볼지만 앱이 사진 위치로 다시 정합니다 · ⌘Z로 묶음 전으로 되돌립니다")
            }
        }
        .font(ArchiveFont.caption)
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(.regularMaterial, in: .capsule)
        .overlay { Capsule().strokeBorder(.separator, lineWidth: 0.5) }
        .padding(.top, 8).padding(.horizontal, 16)
    }
}
