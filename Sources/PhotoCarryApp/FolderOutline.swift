#if os(macOS)
    import SwiftUI
    import AppKit
    #if canImport(PhotoCore)
        import PhotoCore
    #endif
    private final class LocationOutlineView: NSOutlineView {
        var revealDirectory: ((String) -> Void)?
        var choose: ((FolderOutline.Node) -> Void)?
        override func menu(for event: NSEvent) -> NSMenu? {
            let row = row(at: convert(event.locationInWindow, from: nil))
            guard row >= 0, let node = item(atRow: row) as? FolderOutline.Node, let path = node.path else { return nil }
            let menu = NSMenu()
            let entry = menu.addItem(withTitle: "在 Finder 中打开文件夹", action: #selector(reveal(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = path
            return menu
        }
        @objc private func reveal(_ sender: NSMenuItem) { if let path = sender.representedObject as? String { revealDirectory?(path) } }
        override func hitTest(_ point: NSPoint) -> NSView? {
            // Row labels, symbols and trailing whitespace all belong to the native outline.
            super.hitTest(point) == nil ? nil : self
        }

        // Capture the represented folder on mouse-down. A scan may insert rows before mouse-up.
        override func mouseDown(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            let index = row(at: point)
            guard index >= 0, let node = item(atRow: index) as? FolderOutline.Node,
                !(isExpandable(node) && frameOfOutlineCell(atRow: index).contains(point))
            else { super.mouseDown(with: event); return }
            if node.path == "" {
                if isItemExpanded(node) { collapseItem(node) } else { expandItem(node) }
            } else if delegate?.outlineView?(self, shouldSelectItem: node) != false {
                window?.makeFirstResponder(self)
                selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
                choose?(node)
            }
        }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    private final class LocationCell: NSTableCellView {
        var section = false
        var folder = false
        override var backgroundStyle: NSView.BackgroundStyle { didSet { updateColors() } }
        func updateColors() {
            let selected = backgroundStyle == .emphasized
            textField?.textColor = selected ? .alternateSelectedControlTextColor : (section ? .secondaryLabelColor : .labelColor)
            imageView?.contentTintColor = selected ? .alternateSelectedControlTextColor : (folder ? .controlAccentColor : .secondaryLabelColor)
        }
    }

    /// AppKit owns row geometry, selection, scrolling, disclosure hit testing and keyboard navigation.
    struct FolderOutline: NSViewRepresentable {
        let model: LibraryModel
        let catalog: Catalog
        let revision: Int
        let selection: Selection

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
                outline.choose = { [weak coordinator = context.coordinator] node in coordinator?.activate(node) }
                outline.revealDirectory = { [weak model] path in model?.showFolder(path) }
            }
            table.reloadData()
            table.expandItem(context.coordinator.group)
            return scroll
        }
        func updateNSView(_ scroll: NSScrollView, context: Context) {
            let c = context.coordinator
            if c.revision != revision {
                c.revision = revision
                c.refreshVisible()
            }
            c.syncSelection()
        }

        final class Node: NSObject {
            let title: String
            let shelf: Shelf?
            let path: String?
            weak var parent: Node?
            var children: [Node]?
            var expandable = false
            var limit = 128
            var requestedChild: String?
            init(_ title: String, path: String? = nil, shelf: Shelf? = nil, parent: Node? = nil) {
                self.title = title
                self.path = path
                self.shelf = shelf
                self.parent = parent
            }
        }

        @MainActor final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
            let model: LibraryModel
            let catalog: Catalog
            let table: NSOutlineView = LocationOutlineView()
            let group = Node("文件夹", path: "")
            let shelves = Shelf.allCases.map { Node($0.title, shelf: $0) }
            var revision = -1
            private var loading = Set<String>()
            private var updating = false
            private var lastRequested: String?
            private var reveal: String?
            init(model: LibraryModel, catalog: Catalog) {
                self.model = model
                self.catalog = catalog
                group.expandable = true
            }
            func refreshVisible() {
                load(group)
                for row in 0..<table.numberOfRows {
                    if let node = table.item(atRow: row) as? Node, node !== group, table.isItemExpanded(node) {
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
                if let folder = s.folder { return node.path == folder && node !== group }
                return node.shelf == s.shelf
            }
            func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
                if let node = item as? Node { return node.children?.count ?? 0 }
                return shelves.count + 1
            }
            func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
                if let node = item as? Node { return node.children![index] }
                return index == shelves.count ? group : shelves[index]
            }
            func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
                (item as? Node)?.expandable == true
            }
            func outlineViewItemDidExpand(_ notification: Notification) {
                if let node = notification.userInfo?["NSObject"] as? Node { load(node) }
            }
            func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
                guard let node = item as? Node, node !== group else { return false }
                if node.path == nil, node.shelf == nil, let parent = node.parent {
                    parent.limit += 128
                    load(parent)
                    return false
                }
                return true
            }
            func outlineViewSelectionDidChange(_ notification: Notification) {
                guard !updating, let node = table.item(atRow: table.selectedRow) as? Node else { return }
                activate(node)
            }
            func activate(_ node: Node) {
                if node !== group, node.expandable, !table.isItemExpanded(node) { table.expandItem(node) }
                guard node !== group, !matches(node, model.selection) || model.viewed != nil else { return }
                if let shelf = node.shelf {
                    model.change(shelf)
                } else if let path = node.path {
                    model.change(.all, folder: path)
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
                    for view in [icon, label] as [NSView] {
                        view.translatesAutoresizingMaskIntoConstraints = false
                        cell.addSubview(view)
                    }
                    NSLayoutConstraint.activate([
                        icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 3),
                        icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                        icon.widthAnchor.constraint(equalToConstant: 17),
                        icon.heightAnchor.constraint(equalToConstant: 17),
                        label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 7),
                        label.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -3),
                        label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    ])
                    cell.imageView = icon
                    cell.textField = label
                }
                let groupRow = node === group
                let symbol = node.shelf?.symbol ?? (groupRow ? "folder.fill" : node.path == nil ? "ellipsis" : "folder")
                cell.imageView?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
                cell.folder = node.path != nil && !groupRow
                cell.section = groupRow
                cell.textField?.stringValue = node.title
                cell.textField?.font = groupRow ? .preferredFont(forTextStyle: .subheadline) : .preferredFont(forTextStyle: .body)
                cell.updateColors()
                cell.toolTip = node.shelf == .missing ? Shelf.missingHelp : (node.path?.isEmpty == false ? node.path : node.title)
                cell.setAccessibilityHelp(cell.toolTip)
                cell.setAccessibilityLabel(node.title)
                return cell
            }
        }
    }
#endif
