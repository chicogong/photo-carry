#if os(macOS)
    import SwiftUI
    import AppKit
    #if canImport(PhotoCore)
        import PhotoCore
    #endif
    private final class LocationOutlineView: NSOutlineView {
        var revealDirectory: ((String) -> Void)?
        var openWindowDirectory: ((RelationCollection?, String?) -> Void)?
        var refreshDirectory: ((String) -> Void)?
        var ignoreDirectory: ((String) -> Void)?
        var canIgnore = false
        var choose: ((FolderOutline.Node, Bool) -> Void)?
        var suppressSelectionChange = false
        override func menu(for event: NSEvent) -> NSMenu? {
            let row = row(at: convert(event.locationInWindow, from: nil))
            guard row >= 0, let node = item(atRow: row) as? FolderOutline.Node, !node.isGroupHeader else { return nil }
            let col = node.collection
            let targetPath = node.path ?? node.collectionFolder ?? (col?.kind != .album ? col?.targetPath : nil)
            guard targetPath != nil || col != nil else { return nil }
            let menu = NSMenu()
            if let path = targetPath {
                let revealItem = menu.addItem(withTitle: "在 Finder 中打开文件夹", action: #selector(reveal(_:)), keyEquivalent: "")
                revealItem.target = self
                revealItem.representedObject = path
            }
            if openWindowDirectory != nil, col != nil || node.path != nil || node.collectionFolder != nil {
                let winItem = menu.addItem(withTitle: "在新窗口中对比打开", action: #selector(openInWindow(_:)), keyEquivalent: "")
                winItem.target = self
                winItem.representedObject = node
            }
            if let path = targetPath, !path.isEmpty {
                menu.addItem(.separator())
                let refreshItem = menu.addItem(withTitle: "刷新此文件夹索引", action: #selector(refreshFolder(_:)), keyEquivalent: "")
                refreshItem.target = self
                refreshItem.representedObject = path
                let copyItem = menu.addItem(withTitle: "复制文件夹路径", action: #selector(copyFolderPath(_:)), keyEquivalent: "")
                copyItem.target = self
                copyItem.representedObject = path
                if node.path != nil, canIgnore {
                    menu.addItem(.separator())
                    let ignItem = menu.addItem(withTitle: "在索引中忽略此文件夹", action: #selector(ignoreFolder(_:)), keyEquivalent: "")
                    ignItem.target = self
                    ignItem.representedObject = path
                }
            }
            return menu
        }
        @objc private func reveal(_ sender: NSMenuItem) { if let path = sender.representedObject as? String { revealDirectory?(path) } }
        @objc private func openInWindow(_ sender: NSMenuItem) {
            guard let node = sender.representedObject as? FolderOutline.Node else { return }
            openWindowDirectory?(node.collection, node.path ?? node.collectionFolder)
        }
        @objc private func refreshFolder(_ sender: NSMenuItem) { if let path = sender.representedObject as? String { refreshDirectory?(path) } }
        @objc private func ignoreFolder(_ sender: NSMenuItem) { if let path = sender.representedObject as? String { ignoreDirectory?(path) } }
        @objc private func copyFolderPath(_ sender: NSMenuItem) {
            guard let path = sender.representedObject as? String else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(path, forType: .string)
        }
        override func hitTest(_ point: NSPoint) -> NSView? {
            // Row labels, symbols and trailing whitespace all belong to the native outline.
            super.hitTest(point) == nil ? nil : self
        }

        // Capture the represented folder on mouse-down. A scan may insert rows before mouse-up.
        override func mouseDown(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            let index = row(at: point)
            guard index >= 0, let node = item(atRow: index) as? FolderOutline.Node else {
                super.mouseDown(with: event)
                return
            }
            if isExpandable(node) && frameOfOutlineCell(atRow: index).contains(point) {
                if isItemExpanded(node) { collapseItem(node) } else { expandItem(node) }
                return
            }
            if node.isGroupHeader {
                if isItemExpanded(node) { collapseItem(node) } else { expandItem(node) }
                return
            }
            guard delegate?.outlineView?(self, shouldSelectItem: node) != false else { return }
            let wasSelected = selectedRow == index
            window?.makeFirstResponder(self)
            suppressSelectionChange = true
            if !wasSelected {
                selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            }
            suppressSelectionChange = false
            choose?(node, wasSelected)
        }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    private final class LocationCell: NSTableCellView {
        var section = false
        var folder = false
        let countLabel = NSTextField(labelWithString: "")
        override var backgroundStyle: NSView.BackgroundStyle { didSet { updateColors() } }
        func updateColors() {
            let selected = backgroundStyle == .emphasized
            textField?.textColor = selected ? .alternateSelectedControlTextColor : (section ? .secondaryLabelColor : .labelColor)
            imageView?.contentTintColor = selected ? .alternateSelectedControlTextColor : (folder ? .controlAccentColor : .secondaryLabelColor)
            countLabel.textColor = selected ? .alternateSelectedControlTextColor : .tertiaryLabelColor
        }
    }

    /// AppKit owns row geometry, selection, scrolling, disclosure hit testing and keyboard navigation.
    struct FolderOutline: NSViewRepresentable {
        let model: LibraryModel
        let catalog: Catalog
        let revision: Int
        let selection: Selection
        let collections: [RelationCollection]
        let shelfCounts: [Shelf: Int]
        let folderCounts: [String: Int]
        let openInWindow: ((RelationCollection?, String?) -> Void)?

        func makeCoordinator() -> Coordinator { Coordinator(model: model, catalog: catalog) }
        func makeNSView(context: Context) -> NSScrollView {
            let table = context.coordinator.table
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("location"))
            column.resizingMask = .autoresizingMask
            table.addTableColumn(column)
            table.outlineTableColumn = column
            table.headerView = nil
            table.style = .sourceList
            table.backgroundColor = .clear
            table.rowSizeStyle = .medium
            table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
            table.usesAutomaticRowHeights = false
            table.allowsEmptySelection = true
            table.dataSource = context.coordinator
            table.delegate = context.coordinator
            table.setAccessibilityLabel("图库位置")
            let scroll = NSScrollView()
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.documentView = table
            if let outline = table as? LocationOutlineView {
                outline.choose = { [weak coordinator = context.coordinator] node, wasSelected in
                    coordinator?.activate(node, toggleIfCurrent: wasSelected)
                }
                outline.revealDirectory = { [weak model] path in model?.showFolder(path) }
                outline.openWindowDirectory = openInWindow
                outline.refreshDirectory = { [weak model] path in model?.refreshFolder(path) }
                outline.ignoreDirectory = { [weak model] path in model?.ignoreFolder(path) }
                outline.canIgnore = model.canEdit
            }
            context.coordinator.updateMeta(collections: collections, shelfCounts: shelfCounts, folderCounts: folderCounts)
            table.reloadData()
            table.expandItem(context.coordinator.group)
            if !collections.isEmpty { table.expandItem(context.coordinator.collectionsGroup) }
            return scroll
        }
        func updateNSView(_ scroll: NSScrollView, context: Context) {
            let c = context.coordinator
            if let outline = c.table as? LocationOutlineView {
                outline.canIgnore = model.canEdit
                outline.openWindowDirectory = openInWindow
            }
            c.updateMeta(collections: collections, shelfCounts: shelfCounts, folderCounts: folderCounts)
            if c.revision != revision {
                c.revision = revision
                c.refreshVisible()
            }
            c.syncSelection()
        }

        final class Node: NSObject {
            let idKey: String
            let title: String
            let shelf: Shelf?
            let path: String?
            var collection: RelationCollection?
            let collectionFolder: String?
            let collectionAlbum: String?
            let isGroupHeader: Bool
            weak var parent: Node?
            var children: [Node]?
            var expandable = false
            var limit = 128
            var requestedChild: String?
            var aggregatedCount = 0
            init(
                _ title: String, path: String? = nil, shelf: Shelf? = nil, collection: RelationCollection? = nil,
                collectionFolder: String? = nil, collectionAlbum: String? = nil, isGroupHeader: Bool = false, parent: Node? = nil,
                idSuffix: String? = nil
            ) {
                self.title = title
                self.path = path
                self.shelf = shelf
                self.collection = collection
                self.collectionFolder = collectionFolder
                self.collectionAlbum = collectionAlbum
                self.isGroupHeader = isGroupHeader
                self.parent = parent
                if let shelf { self.idKey = "shelf:" + shelf.rawValue }
                else if let idSuffix { self.idKey = idSuffix }
                else if let collection { self.idKey = "col:" + collection.id }
                else if let collectionFolder { self.idKey = "colf:" + collectionFolder }
                else if let collectionAlbum { self.idKey = "cola:" + collectionAlbum }
                else if isGroupHeader { self.idKey = "hdr:" + title }
                else if let path { self.idKey = "dir:" + path }
                else { self.idKey = "more:" + (parent?.path ?? "") }
            }
            override var hash: Int { idKey.hash }
            override func isEqual(_ object: Any?) -> Bool {
                guard let other = object as? Node else { return false }
                return other.idKey == idKey && other.title == title && other.expandable == expandable
            }
        }

        @MainActor final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
            let model: LibraryModel
            let catalog: Catalog
            let table: NSOutlineView = LocationOutlineView()
            let group = Node("文件夹", path: "", isGroupHeader: true)
            let collectionsGroup = Node("快捷合集与相簿", isGroupHeader: true)
            let shelves = Shelf.allCases.map { Node($0.title, shelf: $0) }
            var revision = -1
            private var loading = Set<String>()
            private var updating = false
            private var lastRequested: String?
            private var reveal: String?
            private var shelfCounts = [Shelf: Int]()
            private var folderCounts = [String: Int]()
            private var lastCollections = [RelationCollection]()
            private var didAutoExpandCollections = false
            init(model: LibraryModel, catalog: Catalog) {
                self.model = model
                self.catalog = catalog
                group.expandable = true
            }
            private static func displayMirrorSegments(for targetPath: String) -> [String] {
                let parts = targetPath.split(separator: "/").map(String.init)
                let markers = ["镜像", "快照", "快捷", "聚合", "合集", "专题相册", "shortcut", "mirror", "00_"]
                if let idx = parts.firstIndex(where: { seg in markers.contains { seg.localizedCaseInsensitiveContains($0) } }) {
                    return Array(parts.dropFirst(idx))
                }
                if parts.count > 2, ["01_照片视频", "01_照片", "02_视频"].contains(parts[0]) {
                    if ["01_照片", "02_视频"].contains(parts[1]), parts.count > 3 { return Array(parts.dropFirst(2)) }
                    return Array(parts.dropFirst(1))
                }
                return parts
            }
            private func buildCollectionTree(_ items: [RelationCollection]) -> [Node] {
                var topNodes = [Node]()
                var groupLookup = [String: Node]()
                func ensureBranch(key: String, title: String, folder: String?, album: String?, parent: Node?) -> Node {
                    if let existing = groupLookup[key] { return existing }
                    let node = Node(title, collectionFolder: folder, collectionAlbum: album, parent: parent, idSuffix: key)
                    groupLookup[key] = node
                    if let parent {
                        parent.children = (parent.children ?? []) + [node]
                        parent.expandable = true
                    } else {
                        topNodes.append(node)
                    }
                    return node
                }
                let aliases = items.filter { $0.kind == .directoryAlias }.sorted { $0.targetPath.count > $1.targetPath.count }
                var aliasNodes = [String: Node]()
                for col in items where col.kind == .directoryAlias {
                    let n = Node(col.title, collection: col, parent: collectionsGroup, idSuffix: "col:" + col.id)
                    n.aggregatedCount = col.count
                    aliasNodes[col.targetPath] = n
                    topNodes.append(n)
                }
                for col in items where col.kind == .mirrorFolder {
                    if let matchedAlias = aliases.first(where: { col.targetPath == $0.targetPath || col.targetPath.hasPrefix($0.targetPath + "/") }),
                       let rootAliasNode = aliasNodes[matchedAlias.targetPath]
                    {
                        if col.targetPath == matchedAlias.targetPath { continue }
                        let rel = col.targetPath.dropFirst(matchedAlias.targetPath.count + 1).split(separator: "/").map(String.init)
                        var parent: Node = rootAliasNode
                        for (i, seg) in rel.enumerated() {
                            let actualPrefix = matchedAlias.targetPath + "/" + rel.prefix(i + 1).joined(separator: "/")
                            let key = "coltree:" + actualPrefix
                            let node = ensureBranch(key: key, title: seg, folder: actualPrefix, album: nil, parent: parent)
                            if i == rel.count - 1 {
                                node.collection = col
                                node.aggregatedCount = col.count
                            }
                            parent = node
                        }
                        continue
                    }
                    let rawParts = col.targetPath.split(separator: "/").map(String.init)
                    let shown = Self.displayMirrorSegments(for: col.targetPath)
                    let trimmedCount = rawParts.count - shown.count
                    var parent: Node? = nil
                    for (i, seg) in shown.enumerated() {
                        let actualPrefix = rawParts.prefix(trimmedCount + i + 1).joined(separator: "/")
                        let key = "coltree:" + actualPrefix
                        let node = ensureBranch(key: key, title: seg, folder: actualPrefix, album: nil, parent: parent)
                        if i == shown.count - 1 {
                            node.collection = col
                            node.aggregatedCount = col.count
                        }
                        parent = node
                    }
                }
                for col in items where col.kind == .album {
                    let parts = col.targetPath.split(separator: "/").map(String.init)
                    var parent: Node? = nil
                    for (i, seg) in parts.enumerated() {
                        let prefix = parts.prefix(i + 1).joined(separator: "/")
                        let key = "colalb:" + prefix
                        let node = ensureBranch(key: key, title: seg, folder: nil, album: i == parts.count - 1 ? prefix : nil, parent: parent)
                        if i == parts.count - 1 {
                            node.collection = col
                            node.aggregatedCount = col.count
                        }
                        parent = node
                    }
                }
                func rollUp(_ node: Node) -> Int {
                    guard let children = node.children, !children.isEmpty else { return node.aggregatedCount }
                    let sum = children.reduce(0) { $0 + rollUp($1) }
                    if node.collection?.kind != .directoryAlias {
                        node.aggregatedCount += sum
                    } else if node.aggregatedCount == 0 {
                        node.aggregatedCount = sum
                    }
                    return node.aggregatedCount
                }
                for n in topNodes { _ = rollUp(n) }
                return topNodes
            }
            func updateMeta(collections: [RelationCollection], shelfCounts: [Shelf: Int], folderCounts: [String: Int]) {
                let countsChanged = self.shelfCounts != shelfCounts || self.folderCounts != folderCounts
                let collectionsChanged = lastCollections != collections
                self.shelfCounts = shelfCounts
                self.folderCounts = folderCounts
                if collectionsChanged {
                    let hadCollections = !lastCollections.isEmpty
                    lastCollections = collections
                    collectionsGroup.expandable = !collections.isEmpty
                    collectionsGroup.children = buildCollectionTree(collections)
                    let expanded = (0..<table.numberOfRows).compactMap { self.table.item(atRow: $0) as? Node }
                        .filter { self.table.isItemExpanded($0) }
                    updating = true
                    table.reloadData()
                    for open in expanded where table.row(forItem: open) >= 0 { table.expandItem(open) }
                    if !hadCollections && !collections.isEmpty && !didAutoExpandCollections {
                        didAutoExpandCollections = true
                        table.expandItem(collectionsGroup)
                    }
                    updating = false
                    syncSelection()
                } else if countsChanged {
                    for row in 0..<table.numberOfRows {
                        if let node = table.item(atRow: row) as? Node,
                            node.shelf != nil || node.collection != nil || node.collectionFolder != nil || node.path != nil
                        {
                            table.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integer: 0))
                        }
                    }
                }
            }
            func refreshVisible() {
                load(group)
                for row in 0..<table.numberOfRows {
                    if let node = table.item(atRow: row) as? Node, node !== group, node.path != nil, table.isItemExpanded(node) {
                        load(node)
                    }
                }
            }
            func load(_ node: Node) {
                guard let path = node.path, loading.insert(path).inserted else { return }
                let cap = node.limit
                let requestedChild = node.requestedChild
                let requestedRevision = revision
                let previous = (node.children ?? []).compactMap(\.path)
                Task { [weak self] in
                    guard let self else { return }
                    defer {
                        loading.remove(path)
                        if requestedRevision != revision || cap != node.limit || requestedChild != node.requestedChild { load(node) }
                    }
                    do {
                        let (items, more) = try await offMain { [catalog] in
                            let rows = try catalog.folderChildren(of: path, limit: cap + 1)
                            let more = rows.count > cap
                            var data = Array(rows.prefix(cap))
                            if more {
                                // An insertion before the page boundary can push a visible row out of the SQL window.
                                let inPage = Set(data.map(\.path))
                                for pinned in Set(previous + [requestedChild].compactMap { $0 }) where !inPage.contains(pinned) {
                                    if let row = try catalog.folderChild(pinned) { data.append(row) }
                                }
                            }
                            return (data, more)
                        }
                        guard model.catalog === catalog else { return }
                        let old = (node.children ?? []).compactMap { child in child.path.map { ($0, child) } }
                        let indexed = Dictionary(old, uniquingKeysWith: { a, _ in a })
                        var changed = false
                        let nextByPath = Dictionary(items.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
                        let retained = previous.compactMap { nextByPath[$0] }
                        let ordered = retained + items.filter { indexed[$0.path] == nil }
                        var visibleRows = Array(ordered.prefix(cap))
                        if let requestedChild, let target = nextByPath[requestedChild], !visibleRows.contains(where: { $0.path == requestedChild }) {
                            visibleRows.append(target)
                        }
                        var next = visibleRows.map { item -> Node in
                            let child =
                                indexed[item.path]
                                ?? Node((item.path as NSString).lastPathComponent, path: item.path, parent: node)
                            if child.expandable != item.hasChildren {
                                changed = true
                                child.expandable = item.hasChildren
                            }
                            return child
                        }
                        if more {
                            next.append(
                                node.children?.last.flatMap { $0.path == nil ? $0 : nil }
                                    ?? Node("显示更多文件夹…", parent: node))
                        }
                        if changed || node.children == nil || node.children! != next {
                            let expanded = (0..<table.numberOfRows).compactMap { self.table.item(atRow: $0) as? Node }
                                .filter { self.table.isItemExpanded($0) }
                            let visible = table.visibleRect
                            let top = table.row(at: NSPoint(x: visible.midX, y: visible.minY + 1))
                            let anchor = top >= 0 ? table.item(atRow: top) : nil
                            let inset = top >= 0 ? visible.minY - table.rect(ofRow: top).minY : 0
                            updating = true
                            node.children = next
                            table.reloadItem(node, reloadChildren: true)
                            for open in expanded where table.row(forItem: open) >= 0 { table.expandItem(open) }
                            if let anchor, let clip = table.enclosingScrollView?.contentView {
                                let row = table.row(forItem: anchor)
                                if row >= 0 {
                                    clip.scroll(to: NSPoint(x: visible.minX, y: table.rect(ofRow: row).minY + inset))
                                }
                            }
                            updating = false
                            syncSelection()
                        }
                    } catch { if model.catalog === catalog { model.notice = error.localizedDescription } }
                }
            }
            func syncSelection() {
                let chosen = model.selection
                if lastRequested != chosen.key {
                    lastRequested = chosen.key
                    reveal = chosen.folder
                }
                if let current = table.item(atRow: table.selectedRow) as? Node, matches(current, chosen) {
                    reveal = nil
                    return
                }
                let match = (0..<table.numberOfRows).first { row in
                    guard let node = table.item(atRow: row) as? Node else { return false }
                    return matches(node, chosen)
                }
                if match == nil, let target = reveal {
                    var parent = group
                    for part in target.split(separator: "/") {
                        if !table.isItemExpanded(parent) { table.expandItem(parent) }
                        guard let children = parent.children else {
                            load(parent)
                            break
                        }
                        guard let child = children.first(where: { $0.path != nil && $0.title == part }) else {
                            let key = [parent.path ?? "", String(part)].filter { !$0.isEmpty }.joined(separator: "/")
                            if children.last?.path == nil, parent.requestedChild != key {
                                parent.requestedChild = key
                                load(parent)
                            }
                            break
                        }
                        parent = child
                    }
                }
                updating = true
                if let match {
                    table.selectRowIndexes(IndexSet(integer: match), byExtendingSelection: false)
                    if reveal != nil {
                        table.scrollRowToVisible(match)
                        reveal = nil
                    }
                } else if table.selectedRow >= 0 {
                    table.deselectAll(nil)
                }
                updating = false
            }
            private func matches(_ node: Node, _ s: Selection) -> Bool {
                if node.isGroupHeader { return false }
                if let col = node.collection {
                    switch col.kind {
                    case .album: return s.album == col.targetPath && s.folder == nil
                    case .directoryAlias, .mirrorFolder: return s.album == nil && s.folder == col.targetPath
                    }
                }
                if let cf = node.collectionFolder { return s.album == nil && s.folder == cf }
                if let ca = node.collectionAlbum { return s.album == ca && s.folder == nil }
                if let folder = s.folder { return s.album == nil && node.path == folder && node !== group }
                return s.album == nil && node.shelf == s.shelf
            }
            func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
                if let node = item as? Node { return node.children?.count ?? 0 }
                return shelves.count + (lastCollections.isEmpty ? 1 : 2)
            }
            func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
                if let node = item as? Node { return node.children![index] }
                if index < shelves.count { return shelves[index] }
                if !lastCollections.isEmpty && index == shelves.count { return collectionsGroup }
                return group
            }
            func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
                (item as? Node)?.expandable == true
            }
            func outlineViewItemDidExpand(_ notification: Notification) {
                if let node = notification.userInfo?["NSObject"] as? Node, node.path != nil { load(node) }
            }
            func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
                guard let node = item as? Node, !node.isGroupHeader else { return false }
                if node.path == nil, node.shelf == nil, node.collection == nil,
                    node.collectionFolder == nil, node.collectionAlbum == nil, let parent = node.parent
                {
                    parent.limit += 128
                    load(parent)
                    return false
                }
                return true
            }
            func outlineViewSelectionDidChange(_ notification: Notification) {
                guard !updating, (table as? LocationOutlineView)?.suppressSelectionChange != true,
                    let node = table.item(atRow: table.selectedRow) as? Node else { return }
                activate(node, toggleIfCurrent: false)
            }
            func activate(_ node: Node, toggleIfCurrent: Bool) {
                guard !node.isGroupHeader else { return }
                if node.shelf == nil && node.collection == nil && node.collectionFolder == nil
                    && node.collectionAlbum == nil && node.path == nil
                {
                    if node.expandable {
                        if table.isItemExpanded(node) { table.collapseItem(node) } else { table.expandItem(node) }
                    }
                    return
                }
                let alreadyMatches = matches(node, model.selection) && model.viewed == nil
                if !alreadyMatches {
                    if let col = node.collection {
                        switch col.kind {
                        case .directoryAlias, .mirrorFolder: model.change(.all, folder: col.targetPath)
                        case .album: model.change(.all, album: col.targetPath)
                        }
                    } else if let cf = node.collectionFolder {
                        model.change(.all, folder: cf)
                    } else if let ca = node.collectionAlbum {
                        model.change(.all, album: ca)
                    } else if let shelf = node.shelf {
                        model.change(shelf)
                    } else if let path = node.path {
                        model.change(.all, folder: path)
                    }
                    if node.expandable, !table.isItemExpanded(node) { table.expandItem(node) }
                } else if toggleIfCurrent, node.expandable {
                    if table.isItemExpanded(node) { table.collapseItem(node) } else { table.expandItem(node) }
                }
            }
            func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
                guard let node = item as? Node else { return nil }
                let id = NSUserInterfaceItemIdentifier("folder-cell")
                let cell = (table.makeView(withIdentifier: id, owner: self) as? LocationCell) ?? LocationCell()
                if cell.identifier == nil {
                    cell.identifier = id
                    let icon = NSImageView()
                    let label = NSTextField(labelWithString: "")
                    label.lineBreakMode = .byTruncatingMiddle
                    label.maximumNumberOfLines = 1
                    cell.countLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
                    cell.countLabel.alignment = .right
                    cell.countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
                    cell.countLabel.setContentHuggingPriority(.required, for: .horizontal)
                    for view in [icon, label, cell.countLabel] as [NSView] {
                        view.translatesAutoresizingMaskIntoConstraints = false
                        cell.addSubview(view)
                    }
                    NSLayoutConstraint.activate([
                        icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 3),
                        icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                        icon.widthAnchor.constraint(equalToConstant: 17),
                        icon.heightAnchor.constraint(equalToConstant: 17),
                        label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 7),
                        label.trailingAnchor.constraint(lessThanOrEqualTo: cell.countLabel.leadingAnchor, constant: -6),
                        label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                        cell.countLabel.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                        cell.countLabel.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    ])
                    cell.imageView = icon
                    cell.textField = label
                }
                let groupRow = node.isGroupHeader
                let symbol: String
                if let shelf = node.shelf { symbol = shelf.symbol }
                else if let col = node.collection {
                    switch col.kind {
                    case .directoryAlias: symbol = "link"
                    case .mirrorFolder: symbol = "photo.stack"
                    case .album: symbol = "rectangle.stack"
                    }
                } else if node.collectionFolder != nil { symbol = "folder.badge.gearshape" }
                else if node.collectionAlbum != nil { symbol = "rectangle.stack" }
                else if node === collectionsGroup { symbol = "square.stack.3d.up.fill" }
                else if groupRow { symbol = "folder.fill" }
                else if node.path == nil { symbol = "ellipsis" }
                else { symbol = "folder" }
                cell.imageView?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
                cell.folder = (node.path != nil || node.collection != nil || node.collectionFolder != nil || node.collectionAlbum != nil) && !groupRow
                cell.section = groupRow
                cell.textField?.stringValue = node.title
                cell.textField?.font = groupRow ? .preferredFont(forTextStyle: .subheadline) : .preferredFont(forTextStyle: .body)
                if let shelf = node.shelf, let count = shelfCounts[shelf], count > 0 {
                    cell.countLabel.stringValue = count.formatted()
                } else if let col = node.collection, col.count > 0 {
                    cell.countLabel.stringValue = col.count.formatted()
                } else if node.aggregatedCount > 0 {
                    cell.countLabel.stringValue = node.aggregatedCount.formatted()
                } else if let path = node.path, !path.isEmpty, let count = folderCounts[path], count > 0 {
                    cell.countLabel.stringValue = count.formatted()
                } else {
                    cell.countLabel.stringValue = ""
                }
                cell.updateColors()
                if let col = node.collection {
                    cell.toolTip = "\(col.targetPath)（\(col.count.formatted()) 项）"
                } else if let cf = node.collectionFolder {
                    cell.toolTip = node.aggregatedCount > 0 ? "\(cf)（\(node.aggregatedCount.formatted()) 项）" : cf
                } else if let path = node.path, !path.isEmpty, let count = folderCounts[path], count > 0 {
                    cell.toolTip = "\(path)（\(count.formatted()) 项）"
                } else {
                    cell.toolTip = node.shelf == .missing ? Shelf.missingHelp : (node.path?.isEmpty == false ? node.path : node.title)
                }
                cell.setAccessibilityHelp(cell.toolTip)
                cell.setAccessibilityLabel(node.title)
                return cell
            }
        }
    }
#endif
