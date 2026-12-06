import AppKit
import SwiftUI

#if canImport(PhotoCore)
    import PhotoCore
#endif

typealias ViewState<Value> = SwiftUI.State<Value>

@main enum Smoke {
    @MainActor static func wait(_ reason: String, _ predicate: () -> Bool) async throws {
        for _ in 0..<160 {
            if predicate() { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw CarryError("Timed out: " + reason)
    }
    @MainActor static func capture(_ view: NSView, _ file: URL) throws {
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw CarryError("Missing bitmap")
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])!.write(to: file)
    }
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let args = CommandLine.arguments
        let root = URL(fileURLWithPath: args[1])
        let out = URL(fileURLWithPath: args[2])
        let model = LibraryModel()
        let host = NSHostingView(rootView: ShellView(model: model).environment(\.locale, Locale(identifier: "zh-Hans")))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1090, height: 710), styleMask: [.titled, .closable, .resizable],
            backing: .buffered, defer: false)
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -1350, y: 100))
        window.makeKeyAndOrderFront(nil)
        Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: 500_000_000)
                try capture(host, out.appendingPathComponent("welcome.png"))
                model.open(root)
                try await wait("first gallery page") {
                    model.error != nil || (model.media.count == 7 && !model.scanning)
                }
                if let error = model.error { throw CarryError(error) }
                model.density = 235
                try await Task.sleep(nanoseconds: 800_000_000)
                try capture(host, out.appendingPathComponent("gallery.png"))
                let item = model.media.first(where: { !$0.isVideo })!
                model.view(item)
                try await Task.sleep(nanoseconds: 500_000_000)
                try capture(host, out.appendingPathComponent("viewer.png"))
                let event = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                    context: nil, characters: "d", charactersIgnoringModifiers: "d", isARepeat: false, keyCode: 2)!
                window.sendEvent(event)
                try await wait("D key marked original and advanced") {
                    (try? model.catalog?.asset(id: item.id)?.review) == "pending" && model.viewed?.id != item.id
                }
                model.undo()
                try await wait("undo restored position") {
                    model.viewed?.id == item.id && (try? model.catalog?.asset(id: item.id)?.review) == ""
                }
                model.viewed = nil
                model.change(.all, folder: "海岸")
                try await wait("folder navigation") { model.media.count == 3 }
                model.search("灯塔")
                try await wait("search") { model.media.count == 1 && model.media[0].name == "暮色灯塔.jpg" }
                model.change(.all)
                try await wait("return to full library") { model.total == 7 && model.media.count == 7 }
                let addition = root.appendingPathComponent("山野/FSEvents.jpg")
                try FileManager.default.copyItem(at: root.appendingPathComponent("山野/山脊晨光.jpg"), to: addition)
                try await wait("automatic FSEvents refresh") { model.total == 8 }
                model.close()
                print("UI_SMOKE PASS welcome gallery viewer keyboard-D undo-position folder-search FSEvents close")
                exit(0)
            } catch {
                fputs("UI_SMOKE FAIL \(error)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }
}
