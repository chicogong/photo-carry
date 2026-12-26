import AppKit
import AVFoundation
import SwiftUI

#if canImport(PhotoCore)
    import PhotoCore
#endif

typealias ViewState<Value> = SwiftUI.State<Value>

private final class TestScrollEvent: NSEvent {
    weak var target: NSWindow?
    var point = NSPoint.zero
    var step: NSEvent.Phase = .began
    var dx: CGFloat = 0, dy: CGFloat = 0
    var inverted = true
    override var window: NSWindow? { target }
    override var windowNumber: Int { target?.windowNumber ?? 0 }
    override var locationInWindow: NSPoint { point }
    override var type: NSEvent.EventType { .scrollWheel }
    override var hasPreciseScrollingDeltas: Bool { true }
    override var phase: NSEvent.Phase { step }
    override var momentumPhase: NSEvent.Phase { [] }
    override var scrollingDeltaX: CGFloat { dx }
    override var scrollingDeltaY: CGFloat { dy }
    override var isDirectionInvertedFromDevice: Bool { inverted }
}

@main enum Smoke {
    @MainActor static weak var observed: LibraryModel?
    @MainActor static func wait(_ reason: String, timeout: Duration = .seconds(12), _ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if predicate() { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        if let m = observed {
            print(
                "UI state", m.scanning, m.loadingPage, m.countReady, m.media.count, m.total, m.notice, m.error ?? "",
                (try? m.catalog?.count()) ?? -1)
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
    @MainActor static func outline(in view: NSView) -> NSOutlineView? {
        if let outline = view as? NSOutlineView { return outline }
        return view.subviews.lazy.compactMap { outline(in: $0) }.first
    }
    @MainActor static func gallery(in view: NSView) -> NSCollectionView? {
        if let grid = view as? NSCollectionView { return grid }
        return view.subviews.lazy.compactMap { gallery(in: $0) }.first
    }
    @MainActor static func row(_ path: String, in table: NSOutlineView) -> Int? {
        (0..<table.numberOfRows).first { (table.item(atRow: $0) as? FolderOutline.Node)?.path == path }
    }
    // Dispatch through the window so an overlay, wrong scroll offset, dead trailing area or
    // incorrect row boundary makes this test fail the same way a physical mouse click does.
    @MainActor static func click(_ point: NSPoint, table: NSView, window: NSWindow) throws {
        let location = table.convert(point, to: nil)
        guard table.visibleRect.contains(point) else { throw CarryError("Click is outside visible rows") }
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        NSApp.postEvent(event(.leftMouseUp), atStart: true)
        window.sendEvent(event(.leftMouseDown))
    }
    @MainActor static func select(
        _ path: String, _ x: CGFloat, _ y: CGFloat, table: NSOutlineView, window: NSWindow, model: LibraryModel
    ) async throws {
        try await wait("visible folder") { row(path, in: table) != nil }
        let index = row(path, in: table)!
        table.scrollRowToVisible(index)
        try await Task.sleep(nanoseconds: 32_000_000)
        let rect = table.rect(ofRow: index).intersection(table.visibleRect)
        let point = NSPoint(x: rect.minX + rect.width * x, y: rect.minY + rect.height * y)
        try await wait("folder row is exposed to mouse events") {
            let hit = window.contentView?.hitTest(table.convert(point, to: nil))
            return hit === table || hit?.isDescendant(of: table) == true
        }
        guard table.row(at: point) == row(path, in: table) else {
            throw CarryError("A visible directory moved under the pointer")
        }
        let t = Date()
        try click(point, table: table, window: window)
        try await wait("matching folder page (row \(index), x \(x), y \(y), received selection \(model.selection.folder == path), original outline \(table.window === window))") {
            model.selection.folder == path && !model.loadingPage
        }
        let shown = Date()
        try await wait("directory total") { model.countReady }
        let counted = Date()
        if let cat = model.catalog, !model.media.allSatisfy({ $0.relativePath.hasPrefix(path + "/") }) {
            let scope = model.selection, offset = model.offset, ids = model.media.prefix(3).map(\.id)
            let valid = try await offMain { try ids.allSatisfy { try cat.position(id: $0, in: scope, nearPageAt: offset) != nil } }
            guard valid else { throw CarryError("Folder displayed unrelated originals") }
        }
        guard table.selectedRow == row(path, in: table) else {
            throw CarryError("Highlight and selected folder differ")
        }
        print(
            "MOUSE_TO_PAGE_MS", Int(shown.timeIntervalSince(t) * 1000), "WITH_COUNT",
            Int(counted.timeIntervalSince(t) * 1000))
        fflush(stdout)
    }
    @MainActor static func expand(_ path: String, table: NSOutlineView, window: NSWindow) async throws {
        try await wait("expandable parent") { row(path, in: table) != nil }
        let r = row(path, in: table)!
        table.scrollRowToVisible(r)
        let disclosure = table.frameOfOutlineCell(atRow: r)
        if !table.isItemExpanded(table.item(atRow: r)) {
            try click(NSPoint(x: disclosure.midX, y: disclosure.midY), table: table, window: window)
        }
        try await wait("disclosure click") { table.isItemExpanded(table.item(atRow: r)) }
    }
    // Resolve the playback view by name so the test itself cannot cause AVKit to be linked.
    @MainActor static func player(in view: NSView) -> AVPlayer? {
        if let type = NSClassFromString("AVPlayerView"), view.isKind(of: type) {
            return view.value(forKey: "player") as? AVPlayer
        }
        return view.subviews.lazy.compactMap { player(in: $0) }.first
    }
    @MainActor static func press(_ characters: String, code: UInt16, window: NSWindow) {
        for type: NSEvent.EventType in [.keyDown, .keyUp] {
            if let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
            ) { window.sendEvent(event) }
        }
    }
    @MainActor static func anchor(in view: NSView) -> PreviewScroll.Anchor? {
        if let found = view as? PreviewScroll.Anchor { return found }
        return view.subviews.lazy.compactMap { anchor(in: $0) }.first
    }

    @MainActor static func scrollDown(in view: NSView, window: NSWindow, inverted: Bool) async throws {
        if !window.isKeyWindow {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            try await wait("test window accepts physical input") { window.isKeyWindow }
        }
        guard let anchor = anchor(in: view), anchor.bounds.height > 100 else { throw CarryError("Missing preview gesture region") }
        for (phase, dy) in [(NSEvent.Phase.began, 0), (.changed, 80), (.ended, 0)] {
            let event = TestScrollEvent()
            event.target = window
            event.point = anchor.convert(NSPoint(x: anchor.bounds.midX, y: anchor.bounds.midY), to: nil)
            event.step = phase
            event.inverted = inverted
            event.dy = CGFloat(inverted ? dy : -dy)
            guard anchor.consume(event) else { throw CarryError("Preview rejected trackpad event (key window: \(window.isKeyWindow))") }
        }
    }

    @MainActor static func playVideo(
        at n: Int, grid: NSCollectionView, model: LibraryModel, host: NSView, window: NSWindow, screenshots: URL? = nil, autoplay: Bool = true
    ) async throws {
        let video = model.media[n]
        let index = IndexPath(item: n, section: 0)
        try await wait("video page applied to native grid") {
            grid.numberOfItems(inSection: 0) == model.media.count && grid.collectionViewLayout?.layoutAttributesForItem(at: index) != nil
        }
        grid.layoutSubtreeIfNeeded()
        grid.scrollToItems(at: [index], scrollPosition: .centeredVertically)
        try await wait("video cell visible") { grid.item(at: index)?.view.accessibilityLabel() == video.name }
        guard let rect = grid.collectionViewLayout?.layoutAttributesForItem(at: index)?.frame else {
            throw CarryError("Missing video click target")
        }
        print("VIDEO_CLICK"); fflush(stdout)
        try click(NSPoint(x: rect.midX, y: rect.midY), table: grid, window: window)
        try await wait("mouse selected intended video") { model.viewed?.id == video.id }
        try await wait("video viewer and native player", timeout: .seconds(30)) {
            model.viewed?.id == video.id && player(in: host) != nil
        }
        guard let active = player(in: host) else { throw CarryError("Missing player") }
        try await wait("video ready", timeout: .seconds(30)) {
            active.currentItem?.status == .readyToPlay || active.currentItem?.status == .failed
        }
        guard active.currentItem?.status == .readyToPlay else {
            throw active.currentItem?.error ?? CarryError("Video could not play")
        }
        if !autoplay {
            try await Task.sleep(for: .milliseconds(250))
            guard active.rate == 0 && active.currentTime().seconds >= 1 else {
                throw CarryError("Reopened video did not retain pause and playback position")
            }
            press(" ", code: 49, window: window)
        }
        do {
            try await wait("video autoplay clock advanced") { active.currentTime().seconds > 0.12 && active.rate > 0 }
        } catch {
            print("PLAYER_STATE", active.rate, active.currentTime().seconds, active.timeControlStatus.rawValue,
                active.reasonForWaitingToPlay?.rawValue ?? "", active.currentItem?.duration.seconds ?? -1)
            throw error
        }
        press(" ", code: 49, window: window)
        try await wait("video paused") { active.timeControlStatus == .paused }
        if screenshots != nil {
            await active.seek(to: CMTime(seconds: 1.3, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        }
        if let screenshots {
            let original = window.appearance
            defer { window.appearance = original }
            for name in [NSAppearance.Name.aqua, .darkAqua] {
                window.appearance = NSAppearance(named: name)
                try await Task.sleep(for: .milliseconds(200))
                guard host.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == name, !model.showInfo else {
                    throw CarryError("Video appearance or default information visibility changed")
                }
                try capture(host, screenshots.appendingPathComponent("video-" + name.rawValue + ".png"))
            }
            print("NATIVE_VIDEO_LIGHT_DARK PASS")
        }
        press("\u{1b}", code: 53, window: window)
        try await wait("video closed and released") { model.viewed == nil && active.currentItem == nil }
        print("VIDEO_PLAY_PAUSE_RETURN PASS"); fflush(stdout)
    }
    @MainActor static func captureReview(_ cat: Catalog, in directory: URL) async throws {
        let host = NSHostingView(rootView: PendingReview(catalog: cat).environment(\.locale, Locale(identifier: "zh-Hans")))
        let panel = NSPanel(contentRect: NSRect(x: -1600, y: 100, width: 620, height: 425),
            styleMask: [.titled], backing: .buffered, defer: false)
        let previous = NSApp.keyWindow
        panel.contentView = host
        panel.orderFront(nil)
        defer { panel.orderOut(nil); previous?.makeKeyAndOrderFront(nil) }
        try await Task.sleep(for: .milliseconds(350))
        try capture(host, directory.appendingPathComponent("pending-originals.png"))
    }

    @MainActor static func pageBoundary(_ sample: URL, beside root: URL) async throws {
        let folder = root.deletingLastPathComponent().appendingPathComponent("分页测试")
        let cat = try await offMain {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            for i in 0..<123 {
                try FileManager.default.linkItem(at: sample, to: folder.appendingPathComponent(String(format: "%03d.jpg", i)))
            }
            let cat = try Catalog(root: folder)
            try cat.scan()
            for asset in try cat.page(limit: 123) { try cat.mark(asset.id, .pending) }
            return cat
        }
        let model = LibraryModel()
        model.open(folder)
        try await wait("boundary library loaded") { model.countReady && model.total == 123 }
        model.change(.pending)
        try await wait("pending page loaded") { model.countReady && model.media.count == 120 }
        let items = try cat.page(model.selection, limit: 123)
        model.view(items[119])
        model.mark(.restore)
        guard model.viewed?.id == items[119].id else { throw CarryError("Cross-page review dismissed the viewer") }
        model.mark(.keep)
        model.reload()
        try await wait("a removed item does not skip the first item beyond the old page") {
            model.viewed?.id == items[120].id && model.total == 122 && model.bookmark?.index == 119
        }
        model.returnToGrid()
        model.close()
        model.open(folder)
        try await wait("reopen filtered scope") { model.countReady && model.selection.shelf == .pending }
        model.resumeBookmark()
        try await wait("resume exact boundary item") { model.viewed?.id == items[120].id }
        model.undo()
        try await wait("undo after restart restores removed item and focus") { model.viewed?.id == items[119].id }
        model.change(.all)
        try await wait("normal page loaded") { model.countReady && model.media.count == 120 }
        model.view(items[119])
        model.advance(1)
        try await wait("next page opens at the next photo") { model.viewed?.id == items[120].id && model.offset == 120 }
        model.advance(-1)
        try await wait("previous page opens at its last photo") { model.viewed?.id == items[119].id && model.offset == 0 }
        model.mark(.keep)
        model.returnToGrid()
        try await wait("the final mark finished after leaving") {
            (try? cat.asset(id: items[119].id)?.review) == "keep" && !model.loadingPage
        }
        guard model.viewed == nil else { throw CarryError("An outstanding mark reopened the viewer after leaving") }
        model.close()
        print("REVIEW_PAGE_BOUNDARY_AND_REOPEN PASS")
    }

    @MainActor static func readOnlyRecent(_ sample: URL, beside root: URL) async throws {
        let fm = FileManager.default
        let folder = root.deletingLastPathComponent().appendingPathComponent("只读近期图库", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        try fm.copyItem(at: sample, to: folder.appendingPathComponent("sample.jpg"))
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        let model = LibraryModel()
        model.open(folder)
        try await wait("unindexed read-only library and its bookmark") {
            model.catalog?.transient == true && model.total == 1 && model.recents.first?.id == model.catalog?.info.libraryId
                && model.recents.first?.bookmark.isEmpty == false
        }
        let recent = model.recents[0]
        model.close()
        model.reopen(recent)
        try await wait("reopen unindexed read-only library") { model.catalog?.info.libraryId == recent.id && model.total == 1 }
        model.close()
        var legacy = RecentLibrary(id: UUID(), name: recent.name, bookmark: recent.bookmark, path: recent.path, source: .portable)
        model.recents = [legacy]
        model.reopen(legacy)
        try await wait("upgrade legacy transient bookmark") {
            model.catalog?.info.libraryId == recent.id && model.total == 1 && model.recents.map(\.id) == [recent.id]
        }
        model.close()
        legacy.bookmark = Data()
        model.reopen(legacy)
        try await wait("reject an unverified legacy path") { model.catalog == nil && model.error != nil }
        guard !fm.fileExists(atPath: folder.appendingPathComponent(".photocarry").path) else {
            throw CarryError("Read-only recent created a persistent catalog")
        }
        print("READ_ONLY_RECENT_AND_LEGACY_BOOKMARK PASS")
    }

    @MainActor static func realDrive(_ path: String, model: LibraryModel, host: NSView, window: NSWindow) async throws {
        let root = URL(fileURLWithPath: path, isDirectory: true)
        model.open(root, access: .existingReadOnly)
        try await wait("read-only drive page") {
            model.catalog?.readOnly == true && model.countReady && !model.loadingPage
        }
        guard let cat = model.catalog, !model.scanning, let table = outline(in: host) else {
            throw CarryError("Missing read-only sidebar")
        }
        let pending = try cat.pendingOriginals()
        for files in Dictionary(grouping: pending, by: \.folder).values {
            guard try cat.originalURLs(for: files).count == files.count else { throw CarryError("Incomplete Finder selection") }
        }
        print("READ_ONLY_ORIGINAL_REVIEW", pending.count, "files matched their original locations")
        let roots = try cat.childFolders(limit: 128)
        guard roots.count >= 2 else { throw CarryError("Test requires two drive folders") }
        let nested = try cat.childFolders(of: roots[0], limit: 16)
        for x: CGFloat in [0.48, 0.94, 0.70] {
            try await select(roots[0], x, 0.08, table: table, window: window, model: model)
            try await select(roots[1], x, 0.92, table: table, window: window, model: model)
        }
        if nested.count >= 2 {
            try await expand(roots[0], table: table, window: window)
            for child in nested.prefix(4) {
                try await select(child, 0.90, 0.54, table: table, window: window, model: model)
            }
        }
        model.change(.videos)
        try await wait("read-only video page") { model.countReady && !model.loadingPage }
        var movie: Int?
        for (n, asset) in model.media.enumerated() where ["mov","mp4","m4v"].contains((asset.name as NSString).pathExtension.lowercased()) {
            guard let source = try? cat.sourceURL(asset.relativePath) else { continue }
            let av = AVURLAsset(url: source)
            if (try? await av.load(.isPlayable)) == true, let duration = try? await av.load(.duration),
                duration.seconds > 1, !(try await av.loadTracks(withMediaType: .video)).isEmpty {
                movie = n; break
            }
        }
        if let movie {
            guard let grid = gallery(in: host) else { throw CarryError("Missing read-only video grid") }
            try await playVideo(at: movie, grid: grid, model: model, host: host, window: window)
            print("READ_ONLY_DRIVE_VIDEO PASS")
        }
        guard cat.readOnly, !model.scanning else { throw CarryError("Read-only session unexpectedly started a scan") }
        model.close()
        print("READ_ONLY_DRIVE_MOUSE PASS")
    }
    @MainActor static func main() {
        setbuf(stdout, nil)
        for key in [ViewerDefaults.clickToMark, ViewerDefaults.autoplay, ViewerDefaults.resumeVideo] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let args = CommandLine.arguments
        let root = URL(fileURLWithPath: args[1])
        let out = URL(fileURLWithPath: args[2])
        let model = LibraryModel()
        observed = model
        let host = NSHostingView(rootView: ShellView(model: model).environment(\.locale, Locale(identifier: "zh-Hans")).environment(\.scenePhase, .active))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1090, height: 710), styleMask: [.titled, .closable, .resizable],
            backing: .buffered, defer: false)
        host.sizingOptions = []
        window.contentMinSize = NSSize(width: 620, height: 420)
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -1350, y: 100))
        window.makeKeyAndOrderFront(nil)
        Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: 500_000_000)
                try capture(host, out.appendingPathComponent("welcome.png"))
                for i in 0..<160 {
                    try FileManager.default.createDirectory(
                        at: root.appendingPathComponent(String(format: "街巷/子目录-%02d", i)),
                        withIntermediateDirectories: true)
                }
                model.open(root)
                try await wait("first gallery page") {
                    model.error != nil || (model.media.count == 7 && !model.scanning)
                }
                if let error = model.error { throw CarryError(error) }
                model.density = 235
                try await Task.sleep(nanoseconds: 800_000_000)
                try capture(host, out.appendingPathComponent("gallery.png"))
                let item = model.media.first(where: { !$0.isVideo })!
                guard let grid = gallery(in: host), let idx = model.media.firstIndex(where: { $0.id == item.id }) else {
                    throw CarryError("Native gallery missing")
                }
                let index = IndexPath(item: idx, section: 0)

                try await wait("visible thumbnail cell") { grid.item(at: index) != nil && grid.visibleRect.width > 100 }
                guard let rect = grid.collectionViewLayout?.layoutAttributesForItem(at: index)?.frame else {
                    throw CarryError("Thumbnail had no hit target")
                }
                let firstRow = (0..<model.media.count).compactMap {
                    grid.collectionViewLayout?.layoutAttributesForItem(at: IndexPath(item: $0, section: 0))?.frame
                }.filter { abs($0.minY - rect.minY) < 1 }.sorted { $0.minX < $1.minX }
                guard firstRow.count >= 3, firstRow[1].minX - firstRow[0].maxX < 9 else {
                    throw CarryError("Incorrect gallery columns or spacing")
                }
                try click(NSPoint(x: rect.midX, y: rect.midY), table: grid, window: window)
                try await wait("mouse opened the chosen photo") { model.viewed?.id == item.id }
                try await Task.sleep(nanoseconds: 500_000_000)
                try capture(host, out.appendingPathComponent("viewer.png"))
                press("d", code: 2, window: window)
                try await wait("D key marked original and advanced") {
                    (try? model.catalog?.asset(id: item.id)?.review) == "pending" && model.viewed?.id != item.id
                }
                model.undo()
                try await wait("undo restored position") {
                    model.viewed?.id == item.id && (try? model.catalog?.asset(id: item.id)?.review) == ""
                }
                for inverted in [true, false] {
                    try await wait("gesture anchor mounted") { anchor(in: host)?.bounds.height ?? 0 > 100 }
                    try await scrollDown(in: host, window: window, inverted: inverted)
                    try await wait("two fingers down return to current thumbnail") { model.viewed == nil && model.selectedID == item.id }
                    guard model.bookmark?.id == item.id else { throw CarryError("Lost folder bookmark") }
                    model.resumeBookmark()
                    try await wait("resume current photo") { model.viewed?.id == item.id }
                }
                print("PREVIEW_TRACKPAD_BOTH_DIRECTIONS PASS")
                UserDefaults.standard.set(true, forKey: ViewerDefaults.clickToMark)
                try await Task.sleep(for: .milliseconds(350))
                guard let preview = anchor(in: host) else { throw CarryError("Missing preview") }
                try click(NSPoint(x: preview.bounds.midX, y: preview.bounds.midY), table: preview, window: window)
                try await wait("opt-in click marks only presented photo") {
                    model.undoSteps == 1 && model.viewed?.id != item.id && (try? model.catalog?.asset(id: item.id)?.review) == "pending"
                }
                model.undo()
                try await wait("undo exact click target") { model.undoSteps == 0 && model.viewed?.id == item.id }
                UserDefaults.standard.removeObject(forKey: ViewerDefaults.clickToMark)
                print("CLICK_TO_MARK_AND_UNDO PASS")
                model.returnToGrid()
                guard let table = outline(in: host) else { throw CarryError("Native outline missing") }
                for size in [NSSize(width: 1090, height: 710), NSSize(width: 810, height: 520), NSSize(width: 650, height: 450)] {
                    window.setContentSize(size)
                    for (x, y) in [(0.49, 0.08), (0.94, 0.92), (0.72, 0.50)] {
                        try await select("山野", x, y, table: table, window: window, model: model)
                        try await select("海岸", x, y, table: table, window: window, model: model)
                    }
                }
                try await select("街巷", 0.62, 0.5, table: table, window: window, model: model)
                try await wait("single click opened folder disclosure") {
                    guard let r = row("街巷", in: table) else { return false }
                    return table.isItemExpanded(table.item(atRow: r)) && row("街巷/子目录-62", in: table) != nil
                }
                print("SINGLE_CLICK_FOLDER_EXPAND PASS")
                if let r = row("街巷", in: table) {
                    let rect = table.rect(ofRow: r).intersection(table.visibleRect)
                    try click(NSPoint(x: rect.minX + rect.width * 0.62, y: rect.minY + rect.height * 0.5), table: table, window: window)
                    try await wait("clicking selected expanded folder collapses it") {
                        !table.isItemExpanded(table.item(atRow: r))
                    }
                    try click(NSPoint(x: rect.minX + rect.width * 0.62, y: rect.minY + rect.height * 0.5), table: table, window: window)
                    try await wait("clicking selected collapsed folder expands it again") {
                        table.isItemExpanded(table.item(atRow: r)) && row("街巷/子目录-62", in: table) != nil
                    }
                    print("CLICK_FOLDER_TOGGLE_COLLAPSE PASS")
                }
                try await select("街巷/子目录-62", 0.94, 0.80, table: table, window: window, model: model)
                let distant = "街巷/子目录-99"
                model.change(.all, folder: distant)
                try await wait("restore off-page folder without reading every earlier sibling") {
                    guard let index = row(distant, in: table) else { return false }
                    return table.selectedRow == index && table.numberOfRows < 150
                }
                try await select("街巷/子目录-05", 0.70, 0.15, table: table, window: window, model: model)
                try await select("海岸", 0.87, 0.15, table: table, window: window, model: model)
                try await wait("folder navigation") { model.media.count == 3 }
                model.search("灯塔")
                try await wait("search") { model.media.count == 1 && model.media[0].name == "暮色灯塔.jpg" }
                model.change(.all)
                try await wait("return to full library") { model.total == 7 && model.media.count == 7 }
                guard let video = model.media.firstIndex(where: { $0.isVideo }) else {
                    throw CarryError("Missing sample video")
                }
                for pass in 0..<2 {
                    UserDefaults.standard.set(pass == 0, forKey: ViewerDefaults.autoplay)
                    try await playVideo(at: video, grid: grid, model: model, host: host, window: window,
                        screenshots: pass == 0 ? out : nil, autoplay: pass == 0)
                }
                UserDefaults.standard.removeObject(forKey: ViewerDefaults.autoplay)
                let addition = root.appendingPathComponent("山野/FSEvents.jpg")
                try FileManager.default.copyItem(at: root.appendingPathComponent("山野/山脊晨光.jpg"), to: addition)
                try await wait("automatic FSEvents refresh") { model.total == 8 }
                let savedMovie = model.bookmark?.id
                model.close()
                model.open(root)
                try await wait("completed catalog reopens without restarting scanner") {
                    model.total == 8 && !model.scanning
                }
                model.resumeBookmark()
                try await wait("stable-id bookmark survives reopen and insertion") {
                    savedMovie != nil && model.viewed?.id == savedMovie && model.viewed?.isVideo == true
                }
                model.close()
                // A real scan is in flight while clicks alternate between two pre-indexed folders.
                let inbox = root.appendingPathComponent("新入库", isDirectory: true)
                try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
                let source = root.appendingPathComponent("山野/山脊晨光.jpg")
                for i in 0..<1200 {
                    try FileManager.default.linkItem(at: source, to: inbox.appendingPathComponent("\(i).jpg"))
                }
                model.open(root)
                try await wait("known folders initially available") { model.catalog != nil && model.countReady }
                if !model.scanning { model.startScan(rebuild: true) }
                guard model.scanning, let busyTable = outline(in: host) else {
                    throw CarryError("Missing concurrent scan")
                }
                try await select("海岸", 0.88, 0.15, table: busyTable, window: window, model: model)
                try await select("山野", 0.90, 0.82, table: busyTable, window: window, model: model)
                model.pause()
                try await wait("scan pause") { !model.scanning }
                model.close()
                model.open(root)
                try await wait("last folder restored after reopening") {
                    model.selection.folder == "山野" && model.countReady && !model.scanning
                }
                model.close()
                guard let recent = model.recents.first(where: { $0.path == root.path }) else { throw CarryError("Missing recent library") }
                model.reopen(RecentLibrary(id: recent.id, name: recent.name, bookmark: Data(), path: recent.path))
                try await wait("recent library path fallback") { model.catalog?.info.libraryId == recent.id && model.countReady }
                model.close()
                guard !model.openDroppedDirectory([root.appendingPathComponent("海岸/余晖.jpg")]),
                    model.openDroppedDirectory([root]) else { throw CarryError("Folder drop validation failed") }
                try await wait("dropped folder opens") { model.catalog?.info.libraryId == recent.id && model.countReady }
                model.close()
                print("RECENT_AND_FOLDER_DROP PASS")
                print("SCANNING_MOUSE PASS")
                fflush(stdout)
                try await pageBoundary(source, beside: root)
                try await readOnlyRecent(source, beside: root)
                if let path = ProcessInfo.processInfo.environment["PHOTOCARRY_UI_READONLY_ROOT"] {
                    try await realDrive(path, model: model, host: host, window: window)
                }
                let demo = try Catalog(root: root)
                var coast = Selection()
                coast.folder = "海岸"
                for item in try demo.page(coast, limit: 2) { try demo.mark(item.id, .pending) }
                try await captureReview(demo, in: out)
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
