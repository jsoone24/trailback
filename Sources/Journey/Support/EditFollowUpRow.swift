import SwiftUI

/// The 이어서 묻기 row at `site`, when the question showing stands there: one line, the recommended
/// button first (Return), the other with Esc. Nothing shows otherwise.
struct EditFollowUpRow: View {
    let store: ArchiveStore
    let site: EditFollowUp.Site
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        if let followUp = store.inPlaceEdits.followUp(at: site) {
            HStack(spacing: 8) {
                Image(systemName: "questionmark.bubble").foregroundStyle(.tint).accessibilityHidden(true)
                Text(followUp.question).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if followUp.recommendsAccept {
                    accept(followUp).keyboardShortcut(.defaultAction)
                    decline(followUp).keyboardShortcut(.cancelAction)
                } else {
                    decline(followUp).keyboardShortcut(.defaultAction)
                    accept(followUp)
                    // Esc leaves things as they are here too.
                    Button("") { answer(false) }.keyboardShortcut(.cancelAction).buttonStyle(.plain)
                        .frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
                }
            }
            .font(ArchiveFont.caption).controlSize(.small)
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(Color.accentColor.opacity(0.08), in: .rect(cornerRadius: 6))
            .id(followUp.id)
            .transition(.opacity)
            .accessibilityElement(children: .contain)
        }
    }
    private func accept(_ followUp: EditFollowUp) -> some View { Button(followUp.acceptTitle) { answer(true) } }
    private func decline(_ followUp: EditFollowUp) -> some View { Button(followUp.declineTitle) { answer(false) } }
    private func answer(_ accept: Bool) { store.inPlaceEdits.answer(accept: accept, undoManager: undoManager) }
}
