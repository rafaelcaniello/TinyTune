import AppKit
import SwiftUI

/// A button revealed by swiping a row, like the Spotify app.
struct SwipeAction {
    let title: String
    let systemImage: String
    let tint: Color
    var isDestructive = false
    let action: () -> Void
}

extension View {
    /// Swipe right reveals `leading` actions, swipe left reveals `trailing` ones.
    /// A long swipe runs the first action of that side; a short one leaves the
    /// buttons open to pick. Works with the trackpad (two-finger swipe while the
    /// row is hovered) and with a mouse drag.
    func swipeRow(leading: [SwipeAction] = [], trailing: [SwipeAction] = []) -> some View {
        modifier(SwipeRow(leading: leading, trailing: trailing))
    }
}

/// SwiftUI's `swipeActions` doesn't receive trackpad swipes inside the popover,
/// so this tracks horizontal scroll-wheel events while the row is hovered.
private struct SwipeRow: ViewModifier {
    let leading: [SwipeAction]
    let trailing: [SwipeAction]

    private static let buttonWidth: CGFloat = 64
    private static let fullSwipe: CGFloat = 140
    private static let openThreshold: CGFloat = 30

    @State private var offset: CGFloat = 0
    /// Resting offset when the buttons are left open (0 = closed).
    @State private var restingOffset: CGFloat = 0
    @State private var monitor: Any?
    /// Direction of the current trackpad gesture, decided on its first real movement.
    private enum Axis { case undecided, horizontal, vertical }
    @State private var axis: Axis = .undecided
    @State private var busy = false
    @State private var hovering = false

    private var isEnabled: Bool { !leading.isEmpty || !trailing.isEmpty }

    func body(content: Content) -> some View {
        if isEnabled {
            swipeable(content)
        } else {
            content
        }
    }

    private func swipeable(_ content: Content) -> some View {
        ZStack {
            if offset > 0 { actionsBar(leading, width: offset, alignment: .leading) }
            if offset < 0 { actionsBar(trailing, width: -offset, alignment: .trailing) }
            content
                .background(Color(nsColor: .windowBackgroundColor).opacity(offset != 0 ? 1 : 0))
                .offset(x: offset)
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .simultaneousGesture(
            DragGesture(minimumDistance: 12)
                .onChanged { value in
                    guard abs(value.translation.width) > abs(value.translation.height) else { return }
                    offset = clamped(restingOffset + value.translation.width)
                }
                .onEnded { _ in settle() }
        )
        .onHover { isHovering in
            hovering = isHovering
            if isHovering {
                startMonitoring()
            } else {
                stopMonitoring()
                // Close an open row only if the pointer really left it (small
                // grace period so it's easy to reach the buttons).
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    if !hovering { close() }
                }
            }
        }
        .onDisappear(perform: stopMonitoring)
    }

    // MARK: - Buttons

    private func actionsBar(_ actions: [SwipeAction], width: CGFloat, alignment: HorizontalAlignment) -> some View {
        let full = width >= Self.fullSwipe
        return HStack(spacing: 0) {
            if alignment == .trailing { Spacer(minLength: 0) }
            if full, let first = actions.first {
                // Long swipe: the first action takes the whole revealed area.
                actionButton(first).frame(width: width)
            } else {
                // The first action (the long-swipe one) sits at the outer edge.
                let ordered = alignment == .trailing ? Array(actions.reversed()) : actions
                ForEach(Array(ordered.enumerated()), id: \.offset) { _, action in
                    actionButton(action).frame(width: max(width / CGFloat(actions.count), 0))
                }
            }
            if alignment == .leading { Spacer(minLength: 0) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func actionButton(_ action: SwipeAction) -> some View {
        Button {
            run(action)
        } label: {
            VStack(spacing: 2) {
                Image(systemName: action.systemImage)
                    .font(.system(size: 13, weight: .semibold))
                Text(action.title)
                    .font(.system(size: 9, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(action.tint)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Gesture logic

    private func clamped(_ value: CGFloat) -> CGFloat {
        var value = value
        if leading.isEmpty { value = min(value, 0) }
        if trailing.isEmpty { value = max(value, 0) }
        return max(-260, min(260, value))
    }

    private func settle() {
        if offset >= Self.fullSwipe, let first = leading.first {
            run(first)
        } else if offset <= -Self.fullSwipe, let first = trailing.first {
            run(first)
        } else if offset > Self.openThreshold, !leading.isEmpty {
            open(CGFloat(leading.count) * Self.buttonWidth)
        } else if offset < -Self.openThreshold, !trailing.isEmpty {
            open(-CGFloat(trailing.count) * Self.buttonWidth)
        } else {
            close()
        }
    }

    private func open(_ value: CGFloat) {
        restingOffset = value
        withAnimation(.spring(duration: 0.25)) { offset = value }
    }

    private func close() {
        restingOffset = 0
        guard offset != 0, !busy else { return }
        withAnimation(.spring(duration: 0.25)) { offset = 0 }
    }

    private func run(_ action: SwipeAction) {
        guard !busy else { return }
        busy = true
        restingOffset = 0
        if action.isDestructive {
            // Slide the row out, then remove it.
            withAnimation(.easeOut(duration: 0.2)) { offset = offset < 0 ? -420 : 420 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                action.action()
                offset = 0
                busy = false
            }
        } else {
            action.action()
            withAnimation(.spring(duration: 0.3)) { offset = 0 }
            busy = false
        }
    }

    // MARK: - Trackpad

    private func startMonitoring() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            guard event.hasPreciseScrollingDeltas else { return event }

            // Momentum after the fingers lift: swallow it if this was our swipe.
            if event.momentumPhase != [] {
                return axis == .horizontal || offset != restingOffset ? nil : event
            }

            switch event.phase {
            case .began, .mayBegin:
                axis = .undecided
            case .ended, .cancelled:
                let wasSwiping = axis == .horizontal
                axis = .undecided
                if wasSwiping {
                    settle()
                    return nil
                }
                return event
            default:
                break
            }

            // The first events of a gesture often carry no movement: decide the
            // direction on the first one that does.
            if axis == .undecided {
                let dx = abs(event.scrollingDeltaX), dy = abs(event.scrollingDeltaY)
                guard dx > 0 || dy > 0 else { return event }
                axis = dx > dy ? .horizontal : .vertical
            }
            guard axis == .horizontal else { return event }

            // Follow the fingers whether "natural scrolling" is on or off.
            let fingerDelta = event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
            offset = clamped(offset + fingerDelta)
            return nil
        }
    }

    private func stopMonitoring() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        axis = .undecided
    }
}
