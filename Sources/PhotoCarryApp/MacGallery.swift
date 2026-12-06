#if os(macOS)
    import SwiftUI
    import AppKit
    #if canImport(PhotoCore)
        import PhotoCore
    #endif

    private final class PhotoGridView: NSCollectionView {
        var openItem: ((IndexPath) -> Void)?
        var zoom: ((CGFloat) -> Void)?
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            guard let index = indexPathForItem(at: point) else {
                super.mouseDown(with: event)
                return
            }
            window?.makeFirstResponder(self)
            selectionIndexPaths = [index]
            openItem?(index)
        }
        override func keyDown(with event: NSEvent) {
            if [36, 76].contains(event.keyCode),
                let index = selectionIndexPaths.first
                    ?? (numberOfItems(inSection: 0) > 0 ? IndexPath(item: 0, section: 0) : nil)
            {
                openItem?(index)
            } else {
                super.keyDown(with: event)
            }
        }
        override func magnify(with event: NSEvent) { zoom?(event.magnification) }
    }

    private final class TileCanvas: NSView {
        var bitmap: CGImage? { didSet { needsDisplay = true } }
        var selected = false { didSet { needsDisplay = true } }
        override func draw(_ dirtyRect: NSRect) {
            let outline = NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5)
            outline.addClip()
            NSColor.quaternaryLabelColor.setFill()
            outline.fill()
            if let bitmap, let context = NSGraphicsContext.current?.cgContext {
                let scale = max(bounds.width / CGFloat(bitmap.width), bounds.height / CGFloat(bitmap.height))
                let w = CGFloat(bitmap.width) * scale
                let h = CGFloat(bitmap.height) * scale
                context.interpolationQuality = .medium
                context.draw(bitmap, in: CGRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h))
            }
            if selected {
                NSColor.controlAccentColor.setStroke()
                let inset = NSBezierPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), xRadius: 4, yRadius: 4)
                inset.lineWidth = 3
                inset.stroke()
            }
        }
    }
    private final class PhotoTile: NSCollectionViewItem {
        static let reuseID = NSUserInterfaceItemIdentifier("photo")
        private var decode: Task<Void, Never>?
        private let canvas = TileCanvas()
        private let badges = NSStackView()
        private var shown: Asset?
        private var library: UUID?
        override var isSelected: Bool { didSet { canvas.selected = isSelected } }
        override func loadView() {
            view = canvas
            badges.spacing = 3
            badges.edgeInsets = NSEdgeInsets(top: 3, left: 5, bottom: 3, right: 5)
            badges.wantsLayer = true
            badges.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.53).cgColor
            badges.layer?.cornerRadius = 4
            badges.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(badges)
            NSLayoutConstraint.activate([
                badges.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6),
                badges.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -6),
            ])
            view.setAccessibilityElement(true)
            view.setAccessibilityRole(.button)
        }
        func configure(_ asset: Asset, in catalog: Catalog) {
            _ = view
            let versionChanged =
                library != catalog.info.libraryId || shown?.id != asset.id || shown?.modified != asset.modified
                || shown?.size != asset.size
            shown = asset
            library = catalog.info.libraryId
            view.toolTip = asset.name
            view.setAccessibilityLabel(asset.name)
            for icon in badges.arrangedSubviews {
                badges.removeArrangedSubview(icon)
                icon.removeFromSuperview()
            }
            var symbols = [String]()
            if asset.isVideo { symbols.append("play.fill") }
            if asset.favorite { symbols.append("heart.fill") }
            if !asset.review.isEmpty { symbols.append(asset.review == "pending" ? "tray.fill" : "checkmark") }
            if asset.missing { symbols.append("externaldrive.badge.exclamationmark") }
            for symbol in symbols {
                let icon = NSImageView(
                    image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
                icon.contentTintColor = .white
                icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
                badges.addArrangedSubview(icon)
            }
            badges.isHidden = symbols.isEmpty
            if versionChanged {
                decode?.cancel()
                let hit = Thumbnails.shared.cached(asset, in: catalog)
                canvas.bitmap = hit
                if hit == nil {
                    decode = Task { [weak self] in
                        let image = await Thumbnails.shared.image(asset, in: catalog)
                        if !Task.isCancelled { self?.canvas.bitmap = image }
                    }
                }
            }
            canvas.selected = isSelected
        }
        override func prepareForReuse() {
            super.prepareForReuse()
            decode?.cancel()
            shown = nil
            canvas.bitmap = nil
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
            grid.backgroundColors = [.clear]
            grid.isSelectable = true
            grid.allowsMultipleSelection = false
            grid.dataSource = c
            grid.delegate = c
            grid.register(PhotoTile.self, forItemWithIdentifier: PhotoTile.reuseID)
            grid.openItem = { [weak c] index in
                guard let c, c.rows.indices.contains(index.item) else { return }
                c.model.view(c.rows[index.item])
            }
            grid.zoom = { [weak model] scale in
                guard let model else { return }
                model.density = min(250, max(76, model.density * (1 + scale)))
                model.persist()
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
            if abs(c.grid.frame.width - scroll.contentSize.width) > 0.5, scroll.contentSize.width > 0 {
                c.grid.setFrameSize(NSSize(width: scroll.contentSize.width, height: c.grid.frame.height))
            }
            if c.density != model.density {
                c.density = model.density
                c.layout.invalidateLayout()
            }
            c.updating = true
            if c.rows != model.media {
                let sameIDs = c.rows.map(\.id) == model.media.map(\.id)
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
                    c.grid.reloadData()
                }
            }
            let selected = model.selectedID.flatMap { id in c.rows.firstIndex { $0.id == id } }
            let indexes = Set(selected.map { [IndexPath(item: $0, section: 0)] } ?? [])
            if c.grid.selectionIndexPaths != indexes { c.grid.selectionIndexPaths = indexes }
            c.updating = false
            if c.request != model.scrollRequest {
                c.request = model.scrollRequest
                if let request = c.request, let i = c.rows.firstIndex(where: { $0.id == request.id }) {
                    DispatchQueue.main.async { [weak c] in
                        guard let c, c.request == request, c.rows.indices.contains(i) else { return }
                        c.grid.scrollToItems(at: [IndexPath(item: i, section: 0)], scrollPosition: .top)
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
                let usable = max(1, environment.container.effectiveContentSize.width - 24)
                let columns = max(1, Int((usable + 5) / ((self?.density ?? 150) + 5)))
                let side = max(1, (usable - CGFloat(columns - 1) * 5) / CGFloat(columns))
                let tile = NSCollectionLayoutItem(
                    layoutSize: NSCollectionLayoutSize(
                        widthDimension: .fractionalWidth(1), heightDimension: .fractionalHeight(1)))
                let group = NSCollectionLayoutGroup.horizontal(
                    layoutSize: NSCollectionLayoutSize(
                        widthDimension: .fractionalWidth(1), heightDimension: .absolute(side)), subitem: tile,
                    count: columns)
                group.interItemSpacing = .fixed(5)
                let section = NSCollectionLayoutSection(group: group)
                section.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 12, bottom: 12, trailing: 12)
                section.interGroupSpacing = 5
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
                tile.configure(rows[index.item], in: catalog)
                return tile
            }
            func collectionView(_ cv: NSCollectionView, didSelectItemsAt paths: Set<IndexPath>) {
                guard !updating, let i = paths.first?.item, rows.indices.contains(i) else { return }
                model.selectedID = rows[i].id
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
