import SwiftUI
import JourneyCore

typealias RecallPhotoMapGroup = RecallPhotoCluster

struct RecallMapPhotoPin: View {
    let group: RecallPhotoMapGroup
    let day: TripRecallDay
    /// The trip's days, so a group from several days names them ("3-5일차").
    let days: [TripRecallDay]
    let store: ArchiveStore
    let zone: String
    /// The pin stands where the other photos place it, not where this photo's own GPS said.
    var estimated = false
    /// The landmark or visit every photo of this group belongs to.
    var place: String? = nil
    let select: () -> Void
    /// A double click opens the group's first photo in the itinerary, shown large there.
    var openInItinerary: ((UUID) -> Void)? = nil
    /// "기록 위치에서 31m 옮김" for each photo of the group the map stands on its road; usually none.
    var movedLabels: [UUID: String] = [:]
    /// The pointer came onto the pin or left it: the map shows where a moved photo was recorded.
    var hovered: (Bool) -> Void = { _ in }
    @State private var image: NSImage?
    private var dayLabel: String { RecallPhotoClustering.dayLabel(group.photos, days: days) ?? String(localized: "\(String(describing: day.number))일차") }
    private var selected: Bool { group.photos.contains { $0.id == store.selectedPhotoID } }
    private var helpText: String {
        let basis = estimated ? String(localized: "앞뒤 사진으로 추정한 위치입니다 · 지도에서 위치 옮기기로 바꿀 수 있습니다.")
            : String(localized: "위치: \(String(describing: group.photos.first.map { ArchiveText.label($0.locationBasis.displayName) } ?? String(localized: "위치 정보 없음")))")
        return basis + (movedLabel.map { " · \($0)." } ?? "") + String(localized: " 두 번 클릭하면 일정에서 크게 봅니다.")
    }
    /// The move of the one photo the pin stands for, added to the labels the pin already has.
    private var movedLabel: String? { RecallMovedPhotos.label(movedLabels, group: group.photos.map(\.id), selected: store.selectedPhotoID) }
    private var firstPhotoID: UUID? { group.photos.min { ($0.time ?? .distantFuture) < ($1.time ?? .distantFuture) }?.id }
    private func openFirstPhoto() { if let firstPhotoID { openInItinerary?(firstPhotoID) } }
    var body: some View {
        VStack(spacing: 3) {
            if let image {
                Image(nsImage: image).resizable().scaledToFit().frame(width: 66, height: 44)
            } else { Image(systemName: "photo").frame(width: 66, height: 44) }
            if let place { Text(place).font(ArchiveFont.caption).lineLimit(1).frame(maxWidth: 110) }
            Text(dayLabel + " · " + AppLanguage.photos(group.photos.count)).font(ArchiveFont.caption)
            if let date = group.photos.first?.time { Text(RecallText.time(date, zoneID: zone)).font(ArchiveFont.footnote) }
        }.padding(5).background(.background, in: .rect(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).stroke(RecallMapStyle.color(day: day.number),
                style: StrokeStyle(lineWidth: selected ? 3 : 1.5, dash: estimated ? [4, 3] : [])) }
        .contentShape(.rect)
        // One click selects (a moment later, so it can tell a double click); a double click opens the itinerary.
        .onTapGesture(count: 2, perform: openFirstPhoto)
        .onTapGesture(perform: select)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(place.map { $0 + " · " } ?? "")\(dayLabel)\(movedLabel.map { " · " + $0 } ?? "") 사진 \(group.photos.count)장 열기")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { select() }
        .accessibilityAction(named: Text("일정에서 크게 보기")) { openFirstPhoto() }
        .help(helpText)
        .onHover { hovered($0) }
        .onDisappear { hovered(false) }
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .task(id: "\(group.id)-\(group.photos.first?.id.uuidString ?? "none")-\(store.previewRevision)") {
            if let id = group.photos.first?.id, let photo = store.photo(id) { image = await store.thumbnail(photo) }
        }
    }
}

/// A chosen photo's own pin in 옮기기 상태 (지도에서 위치 옮기기): its thumbnail in a ring of its day's
/// colour, thicker while it is the one the keyboard moves. A pin standing where the app worked the
/// photo out has a dashed ring, the look of an estimate; one standing only on a first guess (the map
/// had no place for the photo) has a "?" too.
struct RecallMapPlacingPin: View {
    static let diameter: CGFloat = 40
    /// Which end of the lit move the pin's photo is, when it stands for one with no mode on.
    enum HopEnd { case start, end }
    let photoID: UUID
    let day: TripRecallDay
    let store: ArchiveStore
    let guessed: Bool
    var estimated = false
    let picked: Bool
    var hopEnd: HopEnd? = nil
    let pick: () -> Void
    @State private var image: NSImage?
    private var helpText: String {
        if let hopEnd { return hopEnd == .start ? String(localized: "이 이동의 출발 사진 · 끌어서 찍은 곳에 놓으세요") : String(localized: "이 이동의 도착 사진 · 끌어서 찍은 곳에 놓으세요") }
        return guessed ? String(localized: "이 사진은 지도에 놓인 곳이 없어 앞뒤 사진 사이에 두었습니다 · 끌어서 찍은 곳에 놓으세요")
            : estimated ? String(localized: "앱이 짐작한 위치입니다 · 끌거나, 누른 뒤 지도를 눌러 찍은 곳에 놓으세요")
            : String(localized: "끌어서 옮기기 · 누른 뒤 지도를 눌러도 옮깁니다 · 화살표로 조금씩")
    }
    private var face: some View {
        let color = RecallMapStyle.color(day: day.number)
        return Group {
            if let image { Image(nsImage: image).resizable().scaledToFill() }
            else { Image(systemName: "photo").foregroundStyle(.secondary) }
        }
        .frame(width: Self.diameter, height: Self.diameter)
        .background(.background)
        .clipShape(.circle)
        .overlay { Circle().stroke(color, style: StrokeStyle(lineWidth: picked ? 3 : 2, dash: guessed || estimated ? [4, 3] : [])) }
        .overlay(alignment: .topTrailing) {
            if guessed {
                Image(systemName: "questionmark.circle.fill").font(.system(size: 14, weight: .semibold))
                    .symbolRenderingMode(.palette).foregroundStyle(.white, color)
                    .offset(x: 4, y: -4)
            }
        }
        .contentShape(.circle)
    }
    private var accessibilityText: String {
        if let hopEnd { return (hopEnd == .start ? String(localized: "이동의 출발 사진") : String(localized: "이동의 도착 사진")) + (estimated ? String(localized: " · 짐작한 위치") : "") }
        return guessed ? String(localized: "옮길 사진 · 위치 모름") : estimated ? String(localized: "옮길 사진 · 짐작한 위치") : String(localized: "옮길 사진")
    }
    var body: some View {
        Group {
            // A lit move's end pin is only dragged: a click or double click goes on to the move's line
            // beneath, as on the rest of the line (its row, or 경로 그리기).
            if hopEnd != nil { face }
            else { Button(action: pick) { face }.buttonStyle(.plain) }
        }
        .help(helpText)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(picked ? .isSelected : [])
        .task(id: "\(photoID)-\(store.previewRevision)") {
            if let photo = store.photo(photoID) { image = await store.thumbnail(photo) }
        }
    }
}
