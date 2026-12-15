import SwiftUI
import JourneyCore

/// A 제안 행: something the app proposes for the itinerary, in a dashed accent outline until the owner
/// adds it ([+ 일정에 추가]) or turns it down ([×]). One click each, both undoable.
struct RecallSuggestionRow: View {
    let title: String
    /// The suggested place's own (local) name, read after the title more quietly when it is another name.
    var original: String? = nil
    var detail: String? = nil
    let systemImage: String
    /// A suggestion the evidence leans against (a landmark this Mac's model did not see in the photos):
    /// its title reads more quietly, with the same answers.
    var isQuiet = false
    /// The other places the same photos could be at, offered in a menu (a landmark's alternatives).
    var alternatives: [(id: String, name: String, choose: () -> Void)] = []
    /// The accept button's words: a suggestion for the itinerary goes into it, a photo's place is used.
    var acceptTitle = String(localized: "일정에 추가")
    var acceptSystemImage = "plus"
    var acceptHelp = String(localized: "일정에 넣습니다 · ⌘Z로 되돌립니다")
    let accept: () -> Void
    let dismiss: () -> Void
    /// "모두 추가": every suggestion of the day, when the day has more than one.
    var acceptAll: (count: Int, action: () -> Void)? = nil
    var acceptAllHelp = String(localized: "이날의 제안을 모두 일정에 넣습니다 · ⌘Z로 한 번에 되돌립니다")
    /// Shows the suggested place on the map: its glyph is the button, and a double click on the row does the same.
    var showOnMap: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 8) {
            if let showOnMap {
                Button("지도에서 보기", systemImage: systemImage, action: showOnMap)
                    .labelStyle(.iconOnly).buttonStyle(.borderless).imageScale(.medium).foregroundStyle(.tint)
                    .help("지도에서 이곳을 봅니다 · 행을 더블클릭해도 됩니다")
            } else {
                Image(systemName: systemImage).foregroundStyle(.tint).imageScale(.medium).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 1) {
                RecallText.paired(title, original: original, quiet: isQuiet ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.secondary))
                    .font(isQuiet ? ArchiveFont.body : ArchiveFont.headline).lineLimit(2).foregroundStyle(isQuiet ? .secondary : .primary)
                if let detail {
                    Text(detail).font(ArchiveFont.caption).foregroundStyle(ArchiveTheme.supportingText).monospacedDigit()
                }
            }
            Spacer(minLength: 4)
            if !alternatives.isEmpty {
                Menu("다른 곳") {
                    ForEach(alternatives, id: \.id) { other in Button(other.name, action: other.choose) }
                }
                .menuStyle(.borderlessButton).fixedSize().font(ArchiveFont.caption)
                .help("같은 사진들이 찍혔을 수 있는 다른 곳")
            }
            if let acceptAll, acceptAll.count > 1 {
                Button("모두 추가 (\(acceptAll.count))", action: acceptAll.action)
                    .buttonStyle(.link).font(ArchiveFont.caption)
                    .help(acceptAllHelp)
            }
            Button(acceptTitle, systemImage: acceptSystemImage, action: accept)
                .buttonStyle(.bordered).controlSize(.small)
                .help(acceptHelp)
            Button("제안 지우기", systemImage: "xmark", action: dismiss)
                .labelStyle(.iconOnly).buttonStyle(.borderless).controlSize(.small)
                .help("이 제안을 지웁니다 · 사진은 그대로입니다")
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(Color.accentColor.opacity(isQuiet ? 0.04 : 0.10), in: .rect(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.accentColor.opacity(isQuiet ? 0.45 : 0.85), style: StrokeStyle(lineWidth: isQuiet ? 1 : 1.5, dash: [4, 3]))
        }
        .contentShape(.rect(cornerRadius: 8))
        .onTapGesture(count: 2) { showOnMap?() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("제안: \(RecallText.pairedWords(title, original: original))")
    }
}
