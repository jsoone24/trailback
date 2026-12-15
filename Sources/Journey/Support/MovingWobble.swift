import SwiftUI

/// 옮기기 상태's one look: what can be moved wobbles a little (±1.5–2°, about 0.14 s each way, each
/// item on its own phase taken from its id), and in the itinerary it is also translucent (45%). With
/// Reduce Motion it stands still behind a dashed accent outline and a lifted shadow instead, so the
/// meaning never rests on motion alone.
struct MovingWobble: ViewModifier {
    let id: UUID
    let active: Bool
    /// The itinerary dims what is being moved; the map does not.
    var dims = true
    var cornerRadius: CGFloat = 6
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var swing = false

    // One structure whether moving or not, so a photo starting or stopping to move keeps its view (and
    // its decoded image); only the values change.
    func body(content: Content) -> some View {
        let seed = Self.seed(id), moves = active && !reduceMotion
        let degrees = 1.5 + 0.5 * seed
        content
            .opacity(active && dims ? 0.45 : 1)
            .overlay {
                if active && reduceMotion {
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
                }
            }
            .shadow(color: .black.opacity(active && reduceMotion ? 0.25 : 0), radius: 6, y: 3)
            // Each item starts on its own side and swings at its own pace, so the set never ticks together.
            .rotationEffect(.degrees(moves ? (swing == (seed < 0.5) ? degrees : -degrees) : 0))
            .onChange(of: moves, initial: true) {
                if moves {
                    withAnimation(.easeInOut(duration: 0.13 + 0.02 * seed).repeatForever(autoreverses: true)) { swing.toggle() }
                } else {
                    withAnimation(.easeOut(duration: 0.12)) { swing = false }
                }
            }
    }

    /// 0…1 from the id, the same on every redraw.
    static func seed(_ id: UUID) -> Double {
        let bytes = id.uuid
        return Double((Int(bytes.0) << 8 | Int(bytes.1)) % 1000) / 999
    }
}

extension View {
    /// The 옮기기 상태 look on a photo being moved (`MovingWobble`).
    func movingWobble(_ id: UUID, active: Bool, dims: Bool = true, cornerRadius: CGFloat = 6) -> some View {
        modifier(MovingWobble(id: id, active: active, dims: dims, cornerRadius: cornerRadius))
    }
}
