#if os(macOS)
    import SwiftUI
    import AppKit
    #if canImport(PhotoCore)
        import PhotoCore
    #endif

    private final class PhotoGridView: NSCollectionView {
        var openItem: ((IndexPath) -> Void)?
        var inspectItem: ((IndexPath) -> Void)?
        var markItems: (([IndexPath], ReviewAction) -> Void)?
        var revealItem: ((IndexPath) -> Void)?
        var itemForIndex: ((IndexPath) -> Asset?)?
        var canEdit = false
        var zoom: ((CGFloat) -> Void)?
        var sourceForItem: ((IndexPath) -> URL?)?
        var openDirectory: (([URL]) -> Bool)?
        private var dropFolder: URL?
        private func highlightDrop(_ active: Bool) {
            guard let scroll = enclosingScrollView else { return }
            scroll.wantsLayer = true
            scroll.layer?.borderColor = NSColor.controlAccentColor.cgColor
            scroll.layer?.borderWidth = active ? 2 : 0
        }
        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            let files = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
            dropFolder = nil
            if files?.count == 1, let url = files?.first, (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                dropFolder = url
            }
            highlightDrop(dropFolder != nil)
            return dropFolder == nil ? [] : .copy
        }
        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { dropFolder == nil ? [] : .copy }
        override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { dropFolder != nil }
        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            defer { dropFolder = nil; highlightDrop(false) }
            guard let dropFolder else { return false }
            return openDirectory?([dropFolder]) ?? false
        }
        override func draggingExited(_ sender: NSDraggingInfo?) { dropFolder = nil; highlightDrop(false) }
        private var pressed: IndexPath?
        private var origin = NSPoint.zero
        private(set) var interaction = 0
        override func scrollWheel(with event: NSEvent) { interaction &+= 1; super.scrollWheel(with: event) }
        func cancelPress() { pressed = nil }
        override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        private func cell(at point: NSPoint) -> IndexPath? {
            let region = NSRect(origin: point, size: NSSize(width: 1, height: 1))
            return collectionViewLayout?.layoutAttributesForElements(in: region).first {
                $0.representedElementCategory == .item && $0.frame.contains(point)
            }?.indexPath
        }
        override func mouseDown(with event: NSEvent) {
            interaction &+= 1
            window?.makeFirstResponder(self)
            let point = convert(event.locationInWindow, from: nil)
            guard let index = cell(at: point) else {
                super.mouseDown(with: event)
                return
            }
            let modifiers = event.modifierFlags.intersection([.command, .shift])
            if !modifiers.isEmpty {
                pressed = nil
                super.mouseDown(with: event)
                return
            }
            selectionIndexPaths = [index]
            pressed = index
            origin = event.locationInWindow
        }
        override func mouseUp(with event: NSEvent) {
            defer { pressed = nil }
            guard let pressed, cell(at: convert(event.locationInWindow, from: nil)) == pressed else { return }
            openItem?(pressed)
        }
        override func mouseDragged(with event: NSEvent) {
            guard let index = pressed, hypot(event.locationInWindow.x - origin.x, event.locationInWindow.y - origin.y) >= 5 else { return }
            pressed = nil
            guard let url = sourceForItem?(index), let rect = collectionViewLayout?.layoutAttributesForItem(at: index)?.frame else { return }
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let bitmap = (self.item(at: index) as? PhotoTile)?.cachedImage
            let icon = bitmap.map { NSImage(cgImage: $0, size: rect.size) } ?? NSWorkspace.shared.icon(forFile: url.path)
            item.setDraggingFrame(rect, contents: icon)
            beginDraggingSession(with: [item], event: event, source: self)
        }
        override func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
        override func keyDown(with event: NSEvent) {
            let active = Array(selectionIndexPaths).sorted()
            let selected = active.first
                ?? (numberOfItems(inSection: 0) > 0 ? IndexPath(item: 0, section: 0) : nil)
            if [36, 76, 49].contains(event.keyCode), let index = selected {
                openItem?(index)
            } else if [51, 117].contains(event.keyCode), !active.isEmpty, canEdit {
                markItems?(active, .pending)
            } else if !event.modifierFlags.contains(.command), let chars = event.charactersIgnoringModifiers?.lowercased(),
                !active.isEmpty
            {
                switch chars {
                case "i": inspectItem?(active[0])
                case "f" where canEdit: markItems?(active, .favorite)
                case "k" where canEdit: markItems?(active, .keep)
                case "d" where canEdit: markItems?(active, .pending)
                default: super.keyDown(with: event)
                }
            } else {
                super.keyDown(with: event)
            }
        }
        override func menu(for event: NSEvent) -> NSMenu? {
            let point = convert(event.locationInWindow, from: nil)
            guard let index = cell(at: point), let clickedAsset = itemForIndex?(index) else { return nil }
            window?.makeFirstResponder(self)
            if !selectionIndexPaths.contains(index) {
                selectionIndexPaths = [index]
            }
            let active = Array(selectionIndexPaths).sorted()
            let targets = active.compactMap { itemForIndex?($0) }.filter { !$0.missing }
            let multi = active.count > 1
            let menu = NSMenu()
            func add(_ title: String, _ action: Selector, _ payload: Any) {
                let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
                entry.target = self
                entry.representedObject = payload
            }
            add("打开预览", #selector(menuOpen(_:)), index)
            add("查看关系与详细信息", #selector(menuInspect(_:)), index)
            if canEdit && !targets.isEmpty {
                menu.addItem(.separator())
                let countNote = multi ? " (\(targets.count) 项)" : ""
                let allFav = targets.allSatisfy(\.favorite)
                add((allFav ? "取消收藏" : "收藏") + countNote, #selector(menuFavorite(_:)), active)
                let allPending = targets.allSatisfy { $0.review == "pending" }
                add((allPending ? "移出待删除" : "标为待删除") + countNote, #selector(menuPending(_:)), active)
                add("标为保留" + countNote, #selector(menuKeep(_:)), active)
            }
            if !clickedAsset.missing {
                menu.addItem(.separator())
                add("在 Finder 中显示原件", #selector(menuReveal(_:)), index)
            }
            return menu
        }
        @objc private func menuOpen(_ sender: NSMenuItem) { if let i = sender.representedObject as? IndexPath { openItem?(i) } }
        @objc private func menuInspect(_ sender: NSMenuItem) { if let i = sender.representedObject as? IndexPath { inspectItem?(i) } }
        @objc private func menuFavorite(_ sender: NSMenuItem) { if let list = sender.representedObject as? [IndexPath] { markItems?(list, .favorite) } }
        @objc private func menuPending(_ sender: NSMenuItem) {
            guard let list = sender.representedObject as? [IndexPath] else { return }
            let assets = list.compactMap { itemForIndex?($0) }.filter { !$0.missing }
            let action: ReviewAction = assets.allSatisfy { $0.review == "pending" } ? .restore : .pending
            markItems?(list, action)
        }
        @objc private func menuKeep(_ sender: NSMenuItem) { if let list = sender.representedObject as? [IndexPath] { markItems?(list, .keep) } }
        @objc private func menuReveal(_ sender: NSMenuItem) { if let i = sender.representedObject as? IndexPath { revealItem?(i) } }
        var onSelectAll: (() -> Void)?
        override func magnify(with event: NSEvent) { zoom?(event.magnification) }
        override func selectAll(_ sender: Any?) {
            super.selectAll(sender)
            onSelectAll?()
        }
    }

    private final class TileCanvas: NSView {
        let content = NSHostingView(rootView: AnyView(EmptyView()))
        var activate: (() -> Void)?

        override func accessibilityPerformPress() -> Bool {
            guard let activate else { return false }
            activate()
            return true
        }
    }

    private final class PhotoTile: NSCollectionViewItem {
        static let reuseID = NSUserInterfaceItemIdentifier("photo")
        private let canvas = TileCanvas()
        private var asset: Asset?
        private var catalog: Catalog?
        var cachedImage: CGImage? {
            guard let asset, let catalog else { return nil }
            return Thumbnails.shared.cached(asset, in: catalog)
        }
        override var isSelected: Bool {
            didSet { if oldValue != isSelected { display() } }
        }
        override func loadView() {
            view = canvas
            canvas.content.frame = canvas.bounds
            canvas.content.autoresizingMask = [.width, .height]
            canvas.addSubview(canvas.content)
            canvas.setAccessibilityElement(true)
            canvas.setAccessibilityRole(.button)
            canvas.setAccessibilityChildren([])
        }
        func configure(_ asset: Asset, in catalog: Catalog) {
            guard self.asset != asset || self.catalog !== catalog else { return }
            self.asset = asset
            self.catalog = catalog
            view.toolTip = asset.name
            view.setAccessibilityLabel(asset.name)
            display()
        }
        private func display() {
            guard let asset, let catalog else { return }
            canvas.content.rootView = AnyView(
                ThumbnailCell(item: asset, cat: catalog, selected: isSelected, returnedFromPreview: false)
                    .id(asset.id).accessibilityHidden(true))
        }
        override func prepareForReuse() {
            super.prepareForReuse()
            asset = nil
            catalog = nil
            canvas.content.rootView = AnyView(EmptyView())
        }
    }

    struct MacGallery: NSViewRepresentable {
        @ObservedObject var model: LibraryModel
        let catalog: Catalog
        let width: CGFloat
        func makeCoordinator() -> Coordinator { Coordinator(model, catalog) }
        func makeNSView(context: Context) -> NSScrollView {
            let c = context.coordinator
            let grid = c.grid
            grid.collectionViewLayout = c.layout
            grid.registerForDraggedTypes([.fileURL])
            grid.openDirectory = { [weak model] urls in model?.openDroppedDirectory(urls) ?? false }
            grid.backgroundColors = [.clear]
            grid.isSelectable = true
            grid.allowsMultipleSelection = true
            grid.dataSource = c
            grid.delegate = c
            grid.register(PhotoTile.self, forItemWithIdentifier: PhotoTile.reuseID)
            grid.openItem = { [weak c] index in
                guard let c, c.rows.indices.contains(index.item) else { return }
                c.model.view(c.rows[index.item])
            }
            grid.inspectItem = { [weak c] index in
                guard let c, c.rows.indices.contains(index.item) else { return }
                c.model.view(c.rows[index.item])
                c.model.showInfo = true
            }
            grid.markItems = { [weak c] indexes, action in
                guard let c else { return }
                let assets = indexes.compactMap { c.rows.indices.contains($0.item) ? c.rows[$0.item] : nil }
                c.model.quickMark(assets, action)
            }
            grid.revealItem = { [weak c] index in
                guard let c, c.rows.indices.contains(index.item), !c.rows[index.item].missing,
                    let url = try? c.catalog.sourceURL(c.rows[index.item].relativePath) else { return }
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
            grid.itemForIndex = { [weak c] index in
                guard let c, c.rows.indices.contains(index.item) else { return nil }
                return c.rows[index.item]
            }
            grid.canEdit = model.canEdit
            grid.sourceForItem = { [weak c] index in
                guard let c, c.rows.indices.contains(index.item) else { return nil }
                guard !c.rows[index.item].missing else { return nil }
                return try? c.catalog.sourceURL(c.rows[index.item].relativePath)
            }
            grid.zoom = { [weak model] scale in
                guard let model else { return }
                model.density = min(250, max(76, model.density * (1 + scale)))
                model.persist()
            }
            grid.onSelectAll = { [weak c] in
                guard let c else { return }
                c.syncMultiSelection(c.grid, added: [])
            }
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: max(1, width), height: 400))
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            grid.frame = scroll.contentView.bounds
            grid.autoresizingMask = [.width]
            scroll.documentView = grid
            scroll.contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(
                c, selector: #selector(Coordinator.scrolled), name: NSView.boundsDidChangeNotification,
                object: scroll.contentView)
            return scroll
        }
        func updateNSView(_ scroll: NSScrollView, context: Context) {
            let c = context.coordinator
            c.grid.canEdit = model.canEdit
            if abs(c.grid.frame.width - scroll.contentSize.width) > 0.5, scroll.contentSize.width > 0 {
                c.grid.setFrameSize(NSSize(width: scroll.contentSize.width, height: c.grid.frame.height))
            }
            if c.density != model.density {
                c.density = model.density
                c.layout.invalidateLayout()
            }
            c.updating = true
            var sameIDs = true
            if c.rows != model.media {
                sameIDs = c.rows.elementsEqual(model.media) { $0.id == $1.id }
                c.rows = model.media
                if sameIDs {
                    for item in c.grid.visibleItems() {
                        if let tile = item as? PhotoTile, let i = c.grid.indexPath(for: item)?.item,
                            c.rows.indices.contains(i)
                        {
                            tile.configure(c.rows[i], in: catalog)
                        }
                    }
                } else {
                    c.grid.cancelPress()
                    c.grid.reloadData()
                }
            }
            let selected = model.selectedID.flatMap { id in c.rows.firstIndex { $0.id == id } }
            let indexes = Set(selected.map { [IndexPath(item: $0, section: 0)] } ?? [])
            let currentIDs = Set(c.grid.selectionIndexPaths.compactMap { $0.item < c.rows.count ? c.rows[$0.item].id : nil })
            if c.grid.selectionIndexPaths.count <= 1 || !sameIDs || (model.selectedID != nil && !currentIDs.contains(model.selectedID!)) {
                if c.grid.selectionIndexPaths != indexes { c.grid.selectionIndexPaths = indexes }
            }
            c.updating = false
            if c.request != model.scrollRequest {
                c.request = model.scrollRequest
                if let request = c.request, let i = c.rows.firstIndex(where: { $0.id == request.id }) {
                    let interaction = c.grid.interaction
                    DispatchQueue.main.async { [weak c] in
                        guard let c, c.grid.interaction == interaction, c.request == request, c.rows.indices.contains(i) else { return }
                        let index = IndexPath(item: i, section: 0)
                        if request.revealOnly, let frame = c.layout.layoutAttributesForItem(at: index)?.frame,
                            c.grid.visibleRect.contains(frame) { return }
                        c.grid.scrollToItems(at: [index], scrollPosition: request.revealOnly ? .centeredVertically : .top)
                    }
                }
            }
        }
        @MainActor final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate {
            let model: LibraryModel
            let catalog: Catalog
            fileprivate let grid = PhotoGridView()
            var density: CGFloat = 150
            lazy var layout = NSCollectionViewCompositionalLayout { [weak self] _, environment in
                let usable = max(1, environment.container.effectiveContentSize.width - 2 * GalleryLayout.inset)
                let columns = max(1, Int((usable + GalleryLayout.gap) / ((self?.density ?? 150) + GalleryLayout.gap)))
                let side = max(1, (usable - CGFloat(columns - 1) * GalleryLayout.gap) / CGFloat(columns))
                let tile = NSCollectionLayoutItem(
                    layoutSize: NSCollectionLayoutSize(
                        widthDimension: .fractionalWidth(1), heightDimension: .fractionalHeight(1)))
                let group = NSCollectionLayoutGroup.horizontal(
                    layoutSize: NSCollectionLayoutSize(
                        widthDimension: .fractionalWidth(1), heightDimension: .absolute(side)), subitem: tile, count: columns)
                group.interItemSpacing = .fixed(GalleryLayout.gap)
                let section = NSCollectionLayoutSection(group: group)
                section.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: GalleryLayout.inset, bottom: GalleryLayout.inset, trailing: GalleryLayout.inset)
                section.interGroupSpacing = GalleryLayout.gap
                return section
            }
            var rows = [Asset]()
            var updating = false
            var request: LibraryModel.ScrollRequest?
            init(_ model: LibraryModel, _ catalog: Catalog) {
                self.model = model
                self.catalog = catalog
            }
            func numberOfSections(in collectionView: NSCollectionView) -> Int { 1 }
            func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
                rows.count
            }
            func collectionView(_ cv: NSCollectionView, itemForRepresentedObjectAt index: IndexPath)
                -> NSCollectionViewItem
            {
                let tile = cv.makeItem(withIdentifier: PhotoTile.reuseID, for: index) as! PhotoTile
                (tile.view as? TileCanvas)?.activate = { [weak self, weak tile] in
                    guard let self, let tile, let current = grid.indexPath(for: tile), rows.indices.contains(current.item) else { return }
                    model.view(rows[current.item])
                }
                tile.configure(rows[index.item], in: catalog)
                return tile
            }
            func collectionView(_ cv: NSCollectionView, didSelectItemsAt paths: Set<IndexPath>) {
                guard !updating else { return }
                syncMultiSelection(cv, added: paths)
            }
            func collectionView(_ cv: NSCollectionView, didDeselectItemsAt paths: Set<IndexPath>) {
                guard !updating else { return }
                syncMultiSelection(cv, added: [])
            }
            func syncMultiSelection(_ cv: NSCollectionView, added: Set<IndexPath>) {
                let valid = cv.selectionIndexPaths.filter { rows.indices.contains($0.item) }
                model.multiSelectedCount = valid.count
                if let pick = added.sorted().first(where: { rows.indices.contains($0.item) }) ?? valid.sorted().first {
                    model.selectedID = rows[pick.item].id
                } else {
                    model.selectedID = nil
                }
                model.persist()
            }
            @objc func scrolled() {
                guard !updating, model.viewed == nil, let i = grid.indexPathsForVisibleItems().min()?.item,
                    rows.indices.contains(i), model.topVisibleID != rows[i].id
                else { return }
                model.topVisibleID = rows[i].id
                model.persist()
            }
        }
    }
#endif
