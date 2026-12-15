import SwiftUI

/// The pin on a photo's corner that shows where it was taken on the day map, in one click.
struct RecallPhotoMapButton: View {
    let slot: RecallPhotoMapJump.Slot
    /// Something places the photo: its own record, or the app's or the owner's placement.
    let located: Bool
    /// The pointer is on the photo. A large photo shows the pin either way.
    var hovering = true
    let action: () -> Void
    /// The circle's diameter.
    static func side(_ slot: RecallPhotoMapJump.Slot) -> CGFloat { slot == .large ? 26 : 22 }
    private var side: CGFloat { Self.side(slot) }
    var body: some View {
        let presence = RecallPhotoMapJump.presence(slot, located: located, hovering: hovering)
        if presence != .hidden {
            // The circle is the button's label, so all of it takes the click: on a plain button a frame
            // or content shape added outside leaves everything but the glyph to the photo underneath.
            Button(action: action) {
                Label(RecallPhotoMapJump.title, systemImage: "mappin.and.ellipse")
                    .labelStyle(.iconOnly)
                    .font(.system(size: slot == .large ? 13 : 11, weight: .semibold))
                    .frame(width: side, height: side)
                    .background(.regularMaterial, in: .circle)
                    .overlay { Circle().strokeBorder(.separator) }
                    .contentShape(.circle)
            }
                .buttonStyle(.plain)
                .disabled(presence == .unavailable)
                .help(RecallPhotoMapJump.help(located: located))
        }
    }
}
