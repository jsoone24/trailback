import AppKit
import SwiftUI
import JourneyCore

// The trip map's place search, as the map's bar and the map show it (`RecallMapSearchModel` holds
// what is typed and found).

/// The search field in the map's bar: a native search field, so ↑ ↓ move in the list under it, Return
/// shows the place on the map and Esc clears the search.
struct RecallMapSearchField: NSViewRepresentable {
    let model: RecallMapSearchModel
    /// The text changed (typed, pasted): search again.
    let changed: () -> Void
    let submit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = String(localized: "지도에서 장소 찾기")
        field.setAccessibilityLabel(String(localized: "지도에서 장소 찾기"))
        field.toolTip = String(localized: "명소·지명·역·공항, 이 여행의 장소를 찾아 지도를 옮깁니다 (⌘F)")
        field.sendsSearchStringImmediately = true
        field.sendsWholeSearchString = false
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.changed(_:))
        field.lineBreakMode = .byTruncatingTail
        return field
    }
    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != model.text { field.stringValue = model.text }
        if context.coordinator.focusRequest != model.focusRequest {
            context.coordinator.focusRequest = model.focusRequest
            DispatchQueue.main.async { field.window?.makeFirstResponder(field) }
        }
    }

    @MainActor final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: RecallMapSearchField
        var focusRequest: Int
        init(_ parent: RecallMapSearchField) { self.parent = parent; focusRequest = parent.model.focusRequest }

        @objc func changed(_ sender: NSSearchField) {
            let model = parent.model
            guard sender.stringValue != model.text else { return }
            if sender.stringValue.isEmpty { model.clear() } else { model.text = sender.stringValue; parent.changed() }
        }
        func controlTextDidBeginEditing(_ notification: Notification) { parent.model.isEditing = true }
        func controlTextDidEndEditing(_ notification: Notification) { parent.model.isEditing = false }
        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSSearchField { changed(field) }
        }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)): parent.model.move(-1); return true
            case #selector(NSResponder.moveDown(_:)): parent.model.move(1); return true
            case #selector(NSResponder.insertNewline(_:)): parent.submit(); return true
            case #selector(NSResponder.cancelOperation(_:)):
                if parent.model.isEmpty { control.window?.makeFirstResponder(nil) } else { parent.model.clear() }
                return true
            default: return false
            }
        }
    }
}

/// What the search found, in a list over the top of the map under the field. Its own view, so the
/// list redraws as results come in and the map does not.
struct RecallMapSearchResults: View {
    let model: RecallMapSearchModel
    let choose: (PlaceSearchResult) -> Void
    let showPhotos: (PlaceSearchResult) -> Void

    var body: some View {
        if model.listIsOpen { list }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(model.results.enumerated()), id: \.element.id) { index, result in
                RecallMapSearchRow(result: result, highlighted: index == model.highlighted, photoCount: model.nearbyPhotoCount(result),
                                   choose: { choose(result) }, showPhotos: { showPhotos(result) })
                    .onHover { inside in if inside { model.highlighted = index } }
            }
            if model.results.isEmpty, !model.isLoading {
                Text(model.isSearching ? String(localized: "찾는 중…") : String(localized: "찾은 장소가 없습니다"))
                    .foregroundStyle(ArchiveTheme.supportingText)
                    .padding(.horizontal, 8).padding(.vertical, 6)
            }
            if let note {
                Text(note).font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8).padding(.vertical, 4)
            }
        }
        .font(ArchiveFont.callout)
        .padding(4)
        .frame(width: 340, alignment: .leading)
        .background(.regularMaterial, in: .rect(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).stroke(.separator) }
        .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("찾은 장소")
        .padding(8)
    }

    private var note: String? {
        if model.isLoading {
            // The answer comes late when macOS is still asking the owner about the drive holding the place store.
            return OfflinePlaceStoreOpener.shared.block == .pending ? String(localized: "외장 디스크 읽기 허용을 기다리는 중… 허용하면 이어서 찾습니다")
                : String(localized: "장소 자료를 찾는 중… 찾는 대로 더합니다")
        }
        if model.notes.contains(.placeStoreDenied) { return String(localized: "외장 디스크 읽기가 허용되지 않아 이 여행의 장소에서 찾았습니다 · 시스템 설정 › 개인정보 보호 및 보안 › 파일 및 폴더") }
        if model.notes.contains(.placeStoreMissing) {
            // A Mac that was never told of a place store has no drive to connect: only where the search looked is said.
            return OfflinePlaceStore.isKnown() ? String(localized: "장소·노선 자료가 연결되어 있지 않아 이 여행의 장소에서 찾았습니다.")
                : String(localized: "이 여행의 장소에서 찾았습니다.")
        }
        if model.notes.contains(.placeSearchListMissing) { return String(localized: "장소 목록이 없어 지금은 지도 주변과 여행지 근처에서만 찾습니다.") }
        return nil
    }
}

/// One place in the search's list: a click shows it on the map; the photo button picks the trip's photos near it.
/// Its title is followed by the place's own (local) name, more quietly, when that is another name.
struct RecallMapSearchRow: View {
    let result: PlaceSearchResult
    let highlighted: Bool
    let photoCount: Int
    let choose: () -> Void
    let showPhotos: () -> Void

    var body: some View {
        let original = RecallMapSearchText.original(result.place)
        HStack(spacing: 8) {
            Button(action: choose) {
                HStack(spacing: 8) {
                    Image(systemName: RecallMapSearchText.symbol(result.place.kind)).frame(width: 18)
                        .foregroundStyle(highlighted ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
                    VStack(alignment: .leading, spacing: 1) {
                        RecallText.paired(result.place.title, original: original,
                                          quiet: highlighted ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(.secondary)).lineLimit(1)
                        Text(RecallMapSearchText.detail(result)).font(ArchiveFont.caption).lineLimit(1)
                            .foregroundStyle(highlighted ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(ArchiveTheme.supportingText))
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(RecallText.pairedWords(result.place.title, original: original)), \(RecallMapSearchText.detail(result)), 지도에서 보기")
            Button("이 근처 사진 보기", systemImage: "photo.on.rectangle", action: showPhotos)
                .labelStyle(.iconOnly).buttonStyle(.borderless)
                .foregroundStyle(highlighted ? AnyShapeStyle(.white) : AnyShapeStyle(.tint))
                .opacity(photoCount > 0 ? 1 : 0)
                .disabled(photoCount == 0)
                .accessibilityHidden(photoCount == 0)
                .help("이 근처 사진 보기 · \(photoCount)장")
                .accessibilityLabel("이 근처 사진 보기, \(photoCount)장")
        }
        .foregroundStyle(highlighted ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(highlighted ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 5))
    }
}

/// The chosen place on the map: its name and kind over a pin, with its photos one click away.
struct RecallMapSearchMarker: View {
    let result: PlaceSearchResult
    let photoCount: Int
    let showPhotos: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(result.place.title).font(ArchiveFont.headline).lineLimit(1)
                    Text(result.kindLabel).font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText)
                }
                if photoCount > 0 {
                    Button("이 근처 사진 보기 · \(photoCount)장", action: showPhotos).controlSize(.small)
                }
                Button("표시 지우기", systemImage: "xmark", action: close)
                    .labelStyle(.iconOnly).buttonStyle(.borderless).controlSize(.small)
                    .help("찾은 장소 표시 지우기 (Esc)")
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(.background, in: .rect(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).stroke(.tint, lineWidth: 1.5) }
            Image(systemName: "mappin").font(.system(size: 26, weight: .semibold)).foregroundStyle(.tint)
                .shadow(color: .black.opacity(0.25), radius: 1, y: 1)
                .accessibilityHidden(true)
        }
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("찾은 장소: \(result.place.title), \(result.kindLabel)")
    }
}

enum RecallMapSearchText {
    static func symbol(_ kind: PlaceSearchKind) -> String {
        switch kind {
        case .landmark: "building.columns"
        case .settlement: "building.2"
        case .station: "tram"
        case .airport: "airplane"
        case .visit: "checkmark.seal"
        case .photoSpot: "camera"
        case .tripPlace: "mappin.circle"
        case .apple: "map"
        }
    }
    /// The place's own (local) name, read after its title in the list; nil when the title is that name,
    /// or the place came without the store's names.
    static func original(_ place: PlaceSearchCandidate) -> String? { place.placeNames?.original(beside: place.title) }
    /// "궁전 · Palace name", "역 · 여객 터미널", "공항 · XYZ": the kind, then the name the query matched when
    /// the row does not show it already as its title or its original name, else the place's own detail.
    static func detail(_ result: PlaceSearchResult) -> String {
        let shown = [result.place.title, original(result.place)].compactMap { $0 }.map { PlaceSearchText.Folded($0).compact }
        let matched = result.matchedName.flatMap { shown.contains(PlaceSearchText.Folded($0).compact) ? nil : $0 }
        return [result.kindLabel, matched ?? result.place.detail].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Lends ⌘F to the map that carries the search; the other map of the pair leaves it alone.
struct RecallMapSearchCommand: ViewModifier {
    let action: (@MainActor () -> Void)?
    func body(content: Content) -> some View {
        if let action { content.focusedSceneValue(\.mapSearchAction, action) } else { content }
    }
}
