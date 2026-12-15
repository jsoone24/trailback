import SwiftUI

/// The one look of 옮기기 상태: a movable item wobbles a little (±1.5–2°, about 0.14 s, each item in
/// its own phase from its id), and with Reduce Motion on it stands still in a dashed accent outline
/// with a lifted shadow. A paused item (under the pointer, or dragged) stands straight.
struct MovableWobble: ViewModifier {
    let active: Bool
    let seed: Int
    /// Under the pointer or being dragged: still, so it can be aimed at.
    var paused = false
    /// Only so many items move at once; the others show the still outline.
    var animates = true
    /// The itinerary's photos being moved are see-through as well.
    var translucent = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tilted = false

    private var moving: Bool { active && animates && !reduceMotion && !paused }
    private var outlined: Bool { active && (reduceMotion || !animates) }
    private var angle: Double { 1.5 + Double(abs(seed) % 6) * 0.1 }
    private var phase: Double { Double(abs(seed / 7) % 9) * 0.017 }

    func body(content: Content) -> some View {
        content
            .rotationEffect(.degrees(moving ? (tilted ? angle : -angle) : 0))
            .opacity(active && translucent ? 0.45 : 1)
            .overlay {
                if outlined {
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                        .padding(-3)
                        .allowsHitTesting(false)
                }
            }
            .shadow(color: .black.opacity(outlined ? 0.25 : 0), radius: 4, y: 2)
            .task(id: moving) {
                guard moving else { tilted = false; return }
                do { try await Task.sleep(for: .seconds(phase)) } catch { return }
                withAnimation(.easeInOut(duration: 0.14).repeatForever(autoreverses: true)) { tilted = true }
            }
    }
}

extension View {
    func movableWobble(_ active: Bool, seed: Int, paused: Bool = false, animates: Bool = true, translucent: Bool = false) -> some View {
        modifier(MovableWobble(active: active, seed: seed, paused: paused, animates: animates, translucent: translucent))
    }
}
