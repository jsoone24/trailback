import AppKit
import SwiftUI

/// A pin of the day map in 옮기기 상태: it wobbles; under the pointer it stands still, lifts a little
/// and shows the open hand; a drag moves only its offset (closed hand), and letting go reports how far
/// it went, so the map turns that into a place. A drag starts after two points, so a click stays a click.
struct MapMovablePin: ViewModifier {
    let active: Bool
    let seed: Int
    var animates = true
    /// A lit move's end pin stands still: it is draggable with no mode on, so it does not look like one.
    var wobbles = true
    /// The keyboard's move of this pin, still under way.
    var nudge = CGSize.zero
    let dropped: (CGSize) -> Void
    @State private var hovered = false
    @State private var drag = CGSize.zero
    @State private var dragging = false
    @State private var cursorPushed = false

    func body(content: Content) -> some View {
        if active {
            content
                .scaleEffect(hovered || dragging ? 1.1 : 1)
                .shadow(color: .black.opacity(hovered || dragging ? 0.3 : 0), radius: 5, y: 3)
                .movableWobble(wobbles, seed: seed, paused: hovered || dragging, animates: animates)
                .offset(x: drag.width + nudge.width, y: drag.height + nudge.height)
                .onHover { inside in
                    hovered = inside
                    if inside, !cursorPushed { NSCursor.openHand.push(); cursorPushed = true }
                    if !inside, !dragging, cursorPushed { NSCursor.pop(); cursorPushed = false }
                }
                .highPriorityGesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .onChanged { value in
                        if !dragging { dragging = true; NSCursor.closedHand.push() }
                        drag = value.translation
                    }
                    .onEnded { value in
                        NSCursor.pop()
                        dragging = false
                        drag = .zero
                        if !hovered, cursorPushed { NSCursor.pop(); cursorPushed = false }
                        dropped(value.translation)
                    })
                .onDisappear { if cursorPushed { NSCursor.pop(); cursorPushed = false } }
                .accessibilityHint("끌어서 사진 위치를 옮깁니다")
        } else {
            content
        }
    }
}
