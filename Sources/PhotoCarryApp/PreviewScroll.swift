#if os(macOS)
import AppKit
import SwiftUI

/// Track a single physical gesture. Changing photos, reversing direction or momentum cannot turn a second page.
struct PreviewSwipe {
    enum Action: Equatable { case grid, previous, next }
    private var id: String?
    private var x = 0.0, y = 0.0

    mutating func begin(_ id: String) { self.id = id; x = 0; y = 0 }
    mutating func cancel() { id = nil }
    mutating func move(_ dx: Double, _ dy: Double, ended: Bool, id: String) -> Action? {
        guard self.id == id else { return nil }
        x += dx
        y += dy
        if abs(x) >= 48, abs(x) > abs(y) * 1.3 {
            cancel()
            return x > 0 ? .previous : .next
        }
        if ended {
            cancel()
            if y >= 64, y > abs(x) * 1.3 { return .grid }
        }
        return nil
    }
}

struct PreviewScroll: NSViewRepresentable {
    let id: String
    let enabled, video: Bool
    let perform: (PreviewSwipe.Action) -> Void

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) { view.input = self }
    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.detach() }

    @MainActor final class Anchor: NSView {
        var input: PreviewScroll?
        private var monitor: Any?
        private var swipe = PreviewSwipe()
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            detach()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self else { return event }
                    return self.handle(event)
                }
            }
        }
        func detach() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            swipe.cancel()
        }
        private func handle(_ event: NSEvent) -> NSEvent? {
            guard let input, input.enabled, let window, window.isKeyWindow, window.attachedSheet == nil,
                event.window === window, event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty,
                !event.phase.isEmpty else { swipe.cancel(); return event }
            let point = convert(event.locationInWindow, from: nil)
            guard bounds.contains(point), !input.video || point.y > bounds.minY + 60,
                !event.phase.contains(.cancelled) else { swipe.cancel(); return event }
            if event.phase.contains(.began) { swipe.begin(input.id) }
            let sign = event.isDirectionInvertedFromDevice ? 1.0 : -1.0
            if let action = swipe.move(event.scrollingDeltaX * sign, event.scrollingDeltaY * sign,
                ended: event.phase.contains(.ended), id: input.id) { input.perform(action) }
            return nil
        }
    }
}
#endif
