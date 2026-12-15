import SwiftUI
import AppKit

private struct ArchiveSplitResizeKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var archiveSplitIsResizing: Bool {
        get { self[ArchiveSplitResizeKey.self] }
        set { self[ArchiveSplitResizeKey.self] = newValue }
    }
}

/// The guide follows the pointer while the underlying panels keep their size.
/// In Recall this prevents continuous MapKit relayout during a divider drag.
struct ArchiveResizableSplit<First: View, Second: View>: View {
    let axis: Axis
    @Binding var fraction: Double
    let minimumFirst: CGFloat
    let minimumSecond: CGFloat
    let label: String
    let first: First
    let second: Second
    @Environment(\.archiveSplitIsResizing) private var ancestorIsResizing
    @GestureState private var dragTranslation: CGFloat? = nil
    @FocusState private var gripFocused: Bool
    @Namespace private var coordinateSpace
    init(axis: Axis, fraction: Binding<Double>, minimumFirst: CGFloat, minimumSecond: CGFloat, label: String,
         @ViewBuilder first: () -> First, @ViewBuilder second: () -> Second) {
        self.axis = axis; _fraction = fraction; self.minimumFirst = minimumFirst; self.minimumSecond = minimumSecond
        self.label = label; self.first = first(); self.second = second()
    }
    var body: some View {
        GeometryReader { geometry in
            let total = max(1, (axis == .horizontal ? geometry.size.width : geometry.size.height) - 12)
            let lower = Double(min(0.5, minimumFirst / total)), upper = Double(max(0.5, 1 - minimumSecond / total))
            let base = min(upper, max(lower, fraction.isFinite ? fraction : 0.5))
            let preview = resolvedFraction(base: base, distance: dragTranslation ?? 0, total: total, lower: lower, upper: upper)
            Group {
                if axis == .horizontal {
                    HStack(spacing: 0) {
                        first.frame(width: total * CGFloat(base))
                        grip(total: total, lower: lower, upper: upper, base: base).frame(width: 12)
                        second.frame(width: total * CGFloat(1 - base))
                    }
                } else {
                    VStack(spacing: 0) {
                        first.frame(height: total * CGFloat(base))
                        grip(total: total, lower: lower, upper: upper, base: base).frame(height: 12)
                        second.frame(height: total * CGFloat(1 - base))
                    }
                }
            }
            .overlay(alignment: .topLeading) {
                if dragTranslation != nil {
                    let position = total * CGFloat(preview) + 6
                    Rectangle()
                        .fill(Color.accentColor)
                        .frame(width: axis == .horizontal ? 3 : geometry.size.width,
                               height: axis == .vertical ? 3 : geometry.size.height)
                        .offset(x: axis == .horizontal ? position - 1.5 : 0,
                                y: axis == .vertical ? position - 1.5 : 0)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }
        .coordinateSpace(name: coordinateSpace)
        .environment(\.archiveSplitIsResizing, ancestorIsResizing || dragTranslation != nil)
    }
    private func grip(total: CGFloat, lower: Double, upper: Double, base: Double) -> some View {
        ZStack {
            Color(nsColor: .controlBackgroundColor)
            if gripFocused { Rectangle().strokeBorder(Color.accentColor, lineWidth: 2).accessibilityHidden(true) }
            Image(systemName: "ellipsis").rotationEffect(.degrees(axis == .horizontal ? 90 : 0))
                .foregroundStyle(.secondary).accessibilityHidden(true)
        }.contentShape(.rect)
        // The resize pointer for as long as the pointer is on the grip.
        .modifier(ArchiveResizePointer(axis: axis))
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(coordinateSpace))
        .updating($dragTranslation) { gesture, translation, _ in
            translation = axis == .horizontal ? gesture.translation.width : gesture.translation.height
        }.onEnded { gesture in
            let distance = axis == .horizontal ? gesture.translation.width : gesture.translation.height
            gripFocused = true
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                fraction = resolvedFraction(base: base, distance: distance, total: total, lower: lower, upper: upper)
            }
        })
        .simultaneousGesture(TapGesture().onEnded { gripFocused = true })
        .focusable(interactions: .edit).focused($gripFocused).accessibilityElement(children: .ignore).accessibilityLabel(label)
        .accessibilityValue("\(Int((base * 100).rounded()))퍼센트")
        .accessibilityHint("크기를 조절하거나 절반씩 보기로 되돌릴 수 있습니다.")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: adjust(base, by: 0.05, lower: lower, upper: upper)
            case .decrement: adjust(base, by: -0.05, lower: lower, upper: upper)
            @unknown default: break
            }
        }
        .accessibilityAction(named: Text("절반씩 보기")) { fraction = 0.5 }
        .onKeyPress(.leftArrow) {
            guard axis == .horizontal else { return .ignored }
            adjust(base, by: -0.05, lower: lower, upper: upper)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            guard axis == .horizontal else { return .ignored }
            adjust(base, by: 0.05, lower: lower, upper: upper)
            return .handled
        }
        .onKeyPress(.upArrow) {
            guard axis == .vertical else { return .ignored }
            adjust(base, by: -0.05, lower: lower, upper: upper)
            return .handled
        }
        .onKeyPress(.downArrow) {
            guard axis == .vertical else { return .ignored }
            adjust(base, by: 0.05, lower: lower, upper: upper)
            return .handled
        }
        .contextMenu {
            Button("절반씩 보기") { fraction = 0.5 }
            Button("앞쪽 영역 넓게") { fraction = min(upper, 0.65) }
            Button("뒤쪽 지도·기록 넓게") { fraction = max(lower, 0.35) }
        }
    }
    private func adjust(_ displayed: Double, by step: Double, lower: Double, upper: Double) {
        fraction = min(upper, max(lower, displayed + step))
    }
    private func resolvedFraction(base: Double, distance: CGFloat, total: CGFloat, lower: Double, upper: Double) -> Double {
        min(upper, max(lower, base + Double(distance / total)))
    }
}

/// Shows the resize pointer while the pointer is on the grip. On macOS 15 and later the system keeps the
/// grip's pointer style itself, so it holds while the window redraws. Earlier systems hand the pointer
/// back to the arrow whenever anything in the window redraws (the status line counting directions, the
/// map), so there the resize pointer is put back as soon as it has been replaced.
private struct ArchiveResizePointer: ViewModifier {
    let axis: Axis
    @State private var hover = ArchiveGripHover()
    private var cursor: NSCursor { axis == .horizontal ? .resizeLeftRight : .resizeUpDown }
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.pointerStyle(axis == .horizontal ? .columnResize : .rowResize)
        } else {
            content
                .onContinuousHover { phase in
                    switch phase {
                    case .active: hover.begin(cursor)
                    case .ended: hover.end()
                    }
                }
                .onDisappear { hover.end() }
        }
    }
}

/// The grip's hover, kept outside SwiftUI state so that hovering never redraws anything.
@MainActor private final class ArchiveGripHover {
    private var keeping: Task<Void, Never>?
    func begin(_ cursor: NSCursor) {
        cursor.set()
        guard keeping == nil else { return }
        keeping = Task { @MainActor in
            while !Task.isCancelled {
                if NSCursor.current != cursor { cursor.set() }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }
    func end() {
        guard let keeping else { return }
        keeping.cancel()
        self.keeping = nil
        NSCursor.arrow.set()
    }
}
