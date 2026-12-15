import SwiftUI
import JourneyCore

/// How the selected stretch of the route being drawn was travelled (⌥⌘1–4), the drawing panel's four
/// choices; the one in force is checked.
struct RouteDrawingModeMenu: View {
    let store: ArchiveStore
    /// A trip is open on the trip screen.
    let enabled: Bool
    var body: some View {
        let drawing = store.routeDrawing
        Menu("그리는 이동 수단") {
            ForEach(Array(RecallOwnerRouteDraft.modes.enumerated()), id: \.element) { index, mode in
                Toggle(RecallOwnerRouteDraft.title(mode), isOn: Binding(get: { drawing.pickerMode == mode },
                    set: { if $0 { drawing.setMode(mode) } }))
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: [.command, .option])
            }
        }
        .disabled(!enabled || !drawing.isActive)
    }
}
