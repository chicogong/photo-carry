import SwiftUI

#if canImport(PhotoCore)
    import PhotoCore
#endif
enum GalleryLayout {
    static let inset: CGFloat = 16
    static let gap: CGFloat = 3
}

struct GalleryView: View {
    @ObservedObject var model: LibraryModel
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif
    @ViewState private var showTimeline = false
    @ViewState private var months: [String]?
    @ViewState private var reviewOriginals = false
    @ViewState private var missingCleanup = false
    @ViewState private var restorePrompt = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let mark = model.bookmark, model.total > 0, model.countReady {
                Button { model.resumeBookmark() } label: {
                    HStack(spacing: 7) {
                        Image(systemName: mark.completed ? "checkmark.circle" : "bookmark")
                        Text(mark.completed ? "已到末尾 · 再看最后一项" : "继续浏览 · 第 " + (mark.index + 1).formatted() + " 项")
                        Text(mark.name).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    }.font(.callout)
                }.buttonStyle(.borderless).padding(.horizontal, GalleryLayout.inset).padding(.vertical, 6)
                    .accessibilityIdentifier("resume-position")
                Divider()
            }
            #if os(macOS)
                GeometryReader { geometry in
                    ZStack {
                        if let cat = model.catalog {
                            MacGallery(model: model, catalog: cat, width: geometry.size.width).id(cat.info.libraryId)
                        }
                        if model.media.isEmpty { emptyState }
                    }
                }
            #else
                if model.media.isEmpty {
                    emptyState
                } else {
                    PhoneGrid(model: model).id(model.selection.key + "-\(model.offset)")
                }
            #endif
            if model.scanning || model.paused || !model.notice.isEmpty || model.total > model.pageSize || model.catalog?.readOnly == true || model.lastExport != nil || gridReceipt != nil || model.multiSelectedCount >= 2 {
            HStack(spacing: 7) {
                if model.scanning {
                    ProgressView().controlSize(.mini)
                    Text(model.readingMetadata ? "正在补充拍摄信息" : "已登记 " + model.scanCount.formatted() + " 项").lineLimit(1)
                    Button("暂停") { model.pause() }.buttonStyle(.borderless)
                } else {
                    Image(systemName: model.catalog?.readOnly == true ? "lock" : "checkmark.circle").foregroundStyle(
                        .secondary)
                    #if os(iOS)
                    if let receipt = gridReceipt {
                        Text(receipt).lineLimit(1).truncationMode(.middle).accessibilityIdentifier("review-feedback")
                        if model.canUndo { Button("撤销") { model.undo() }.buttonStyle(.borderless).phoneTapTarget() }
                    } else { statusText }
                    #else
                    if model.multiSelectedCount >= 2 {
                        Text("已选中 \(model.multiSelectedCount.formatted()) 项（D 待删除 · F 收藏 · K 保留）")
                            .lineLimit(1).foregroundStyle(.primary)
                    } else {
                        statusText
                    }
                    #endif
                    if model.paused { Button("继续") { model.startScan() }.buttonStyle(.borderless) }
                }
                #if os(iOS)
                if let url = model.lastExport {
                    ShareLink(item: url) { Image(systemName: "square.and.arrow.up").phoneTapTarget() }
                        .accessibilityLabel("分享或存储导出文件").accessibilityIdentifier("share-export")
                }
                #endif
                Spacer()
                if model.total > model.pageSize {
                    Button {
                        model.go(-1)
                    } label: {
                        Image(systemName: "chevron.left").phoneTapTarget()
                    }.disabled(model.offset == 0)
                    let pageNumber = model.offset / model.pageSize + 1
                    let pageTotal = (model.total + model.pageSize - 1) / model.pageSize
                    Text("\(pageNumber) / \(pageTotal)")
                        .monospacedDigit()
                    Button {
                        model.go(1)
                    } label: {
                        Image(systemName: "chevron.right").phoneTapTarget()
                    }.disabled(model.offset + model.pageSize >= model.total)
                }
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, GalleryLayout.inset).padding(.vertical, 6)
            }
        }.background(.background)
        .searchable(text: $model.findText, prompt: "搜索文件名、路径、相簿或来源")
        .onChange(of: model.findText) { _, text in model.search(text) }
        #if os(iOS)
        .navigationTitle(model.title)
        .navigationSubtitle(model.countLabel)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if model.viewed == nil {
                ToolbarItemGroup(placement: .primaryAction) {
                    #if os(macOS)
                    if model.selection.shelf == .pending {
                        Button { reviewOriginals = true } label: { Label("核对待删除原件", systemImage: "checklist") }
                            .help("核对每个文件夹的清单，在 Finder 中选中真正的原件")
                    }
                    if model.selection.shelf == .missing && model.total > 0 {
                        Button { missingCleanup = true } label: { Label("清理缺失记录", systemImage: "tray.and.arrow.up") }
                            .help("按目录查看并移除已确认删除的缺失索引记录，不会修改磁盘文件")
                    }
                    if model.selection.folder?.isEmpty == false {
                        Button { model.toggleIncludeSubfolders() } label: {
                            Label(
                                model.selection.includeSubfolders ? "仅看本层" : "包含子文件夹",
                                systemImage: model.selection.includeSubfolders ? "square.stack.3d.up" : "folder")
                        }
                        .help(model.selection.includeSubfolders ? "当前包含子文件夹，点击切换为仅看当前层文件" : "当前仅看本层文件，点击切换为包含子文件夹")
                    }
                    Button {
                        if let cat = model.catalog {
                            let scope = LibraryWindowScope(
                                rootPath: cat.root.path,
                                shelf: model.selection.shelf,
                                folder: model.selection.folder,
                                album: model.selection.album,
                                includeSubfolders: model.selection.includeSubfolders,
                                title: model.title
                            )
                            openWindow(value: scope)
                        }
                    } label: { Label("新窗口对比", systemImage: "macwindow.badge.plus") }
                    .help("在独立只读窗口打开当前位置以便对比核查")
                    Button {
                        if reviewShelf { model.showReviewFolder(model.selection.shelf) }
                        else { model.showFolder(model.selection.folder) }
                    } label: { Label(reviewShelf ? "打开快捷方式文件夹" : "在 Finder 中打开", systemImage: "folder") }
                    .help(reviewShelf ? "打开硬盘上的快捷方式文件夹。删除其中的链接会保留原件。" : "在 Finder 中打开当前位置")
                    Button { model.startScan() } label: { Label("刷新索引", systemImage: "arrow.clockwise") }
                        .disabled(model.scanning || model.migrating || (model.catalog?.readOnly == true && model.catalog?.transient != true))
                        .help(model.scanning ? "正在刷新索引…" : "重新扫描硬盘上新增或改动的目录与照片")
                    #endif
                    timeline
                    options
                }
            }
        }
        #if os(macOS)
        .sheet(isPresented: $reviewOriginals) {
            if let cat = model.catalog {
                PendingReview(catalog: cat) {
                    model.refreshSidebarMeta(in: cat, inspectChanges: false)
                }
            }
        }
        .sheet(isPresented: $missingCleanup) {
            MissingCleanupSheet(model: model)
        }
        #endif
        .confirmationDialog("恢复所有待删除标记？", isPresented: $restorePrompt) {
            Button("恢复全部") {
                model.restorePending()
            }
        }
    }
    private var gridReceipt: String? {
        #if os(iOS)
        return model.viewed == nil ? model.reviewReceipt : nil
        #else
        return nil
        #endif
    }
    private var statusText: some View {
        Text(model.notice.isEmpty ? (model.paused ? "扫描已暂停" : "图库已打开") : model.notice).lineLimit(1)
    }
    private var reviewShelf: Bool { [.favorites, .pending].contains(model.selection.shelf) }

    @ViewBuilder private var emptyState: some View {
        if model.loadingPage || model.checkingLinks {
            ProgressView(model.checkingLinks ? "正在读取文件夹里的媒体捷径…" : "正在打开这一页…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView(
                model.findText.isEmpty
                    ? (model.scanning && !model.readingMetadata && model.selection.shelf == .all
                        ? "此处暂未收录媒体" : "这里还没有媒体") : "未找到匹配的媒体", systemImage: model.selection.shelf.symbol,
                description: Text(model.selection.shelf == .missing ? Shelf.missingHelp : model.selection.shelf == .pending ? "整理时按 D 或上滑可标记项目。" : model.selection.shelf == .favorites ? "在预览中点爱心或按 F 加入收藏。" : "请检查所选文件夹、搜索词和月份筛选。"))
        }
    }
    private var timeline: some View {
        Button {
            showTimeline.toggle()
        } label: {
            Label(model.selection.month.isEmpty ? "时间线" : model.selection.month, systemImage: "calendar").phoneTapTarget()
        }.help("按月份筛选").popover(isPresented: $showTimeline) {
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    Button("所有月份") { chooseMonth("") }
                    if let months {
                        ForEach(months, id: \.self) { month in Button(month) { chooseMonth(month) } }
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }.buttonStyle(.borderless).padding(14).frame(maxWidth: .infinity, alignment: .leading)
            }.frame(width: 150, height: 220).task {
                months = nil
                guard let cat = model.catalog else { return }
                let scope = model.selection
                if let result = try? await offMain({ try cat.months(scope) }), !Task.isCancelled {
                    months = result
                }
            }
        }
    }
    private func chooseMonth(_ month: String) {
        model.selection.month = month
        model.offset = 0
        showTimeline = false
        model.reload()
    }
    private var optionsLabel: some View {
        Label("图库选项", systemImage: "slider.horizontal.3").labelStyle(.iconOnly).phoneTapTarget()
    }

    @ViewBuilder private var options: some View {
        #if os(iOS)
        NavigationLink {
            Form {
                optionItems
                if let url = model.lastExport {
                    ShareLink(item: url) { Label("分享或存储导出文件", systemImage: "square.and.arrow.up") }
                        .accessibilityIdentifier("share-export")
                }
            }.navigationTitle("图库选项")
        } label: { optionsLabel }
        #else
        Menu { optionItems } label: { optionsLabel }
        #endif
    }

    @ViewBuilder private var optionItems: some View {
        if model.selection.shelf == .pending {
            #if os(macOS)
            Button("核对待删除原件…") { reviewOriginals = true }
            #endif
            Button("恢复全部标记") { restorePrompt = true }.disabled(model.total == 0 || !model.canEdit)
            Button("导出待处理清单") {
                model.writeAction("已保存 ", afterScan: true) { try $0.exportManifest(pendingOnly: true) }
            }.disabled(!model.canEdit)
            Divider()
        } else if model.catalog?.source.isCloud != true {
            #if os(macOS)
            Button("检查失效快捷链接…") { reviewOriginals = true }
            Divider()
            #endif
        }
        Picker(
            "排序",
            selection: Binding(
                get: { model.selection.order },
                set: {
                    model.selection.order = $0
                    model.offset = 0
                    model.reload()
                    model.persist()
                })
        ) { ForEach(Order.allCases, id: \.self) { Text($0.title).tag($0) } }
        Menu("缩略图大小") {
            ForEach([90, 140, 195, 245], id: \.self) { n in
                Button("\(n) 点") {
                    model.density = Double(n)
                    model.persist()
                }
            }
        }
        Divider()
        Button("刷新索引") { model.startScan() }.disabled(
            model.scanning || model.migrating || model.catalog?.readOnly == true && model.catalog?.transient != true
        )
        if model.catalog?.source.isCloud != true {
            Button("Apple 相册迁移…") {
                model.report = nil
                model.transferSheet = true
            }.disabled(!model.canEdit)
        }
        Button("导出关系清单") {
            model.writeAction("已保存 ", afterScan: true) { try $0.exportManifest() }
        }.disabled(!model.canEdit)
        #if os(macOS)
        SettingsLink { Label("设置…", systemImage: "gearshape") }
        #else
        NavigationLink { PreferencesView(model: model) } label: { Label("设置", systemImage: "gearshape") }
        #endif
        #if os(macOS)
            Button("在 Finder 中打开图库根目录") { model.showFolder(nil) }
            Button("在 Finder 中显示管理目录") {
                if let root = model.catalog?.root {
                    NSWorkspace.shared.open(root.appendingPathComponent(".photocarry"))
                }
            }
        #endif
    }
}
#if os(iOS)
private struct PhoneGrid: View {
    @ObservedObject var model: LibraryModel
    @ViewState private var baseDensity: Double?
    @ViewState private var firstVisibleID: String?
    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: min(CGFloat(model.density), max(76, (geometry.size.width - 2 * GalleryLayout.inset - GalleryLayout.gap) / 2))), spacing: GalleryLayout.gap)],
                    spacing: GalleryLayout.gap
                ) {
                    ForEach(model.media) { item in
                        if let cat = model.catalog {
                            Button {
                                model.view(item)
                            } label: {
                                ThumbnailCell(
                                    item: item, cat: cat, selected: item.id == model.selectedID,
                                    returnedFromPreview: cat.source.isCloud && model.viewed == nil && item.id == model.selectedID)
                                    .equatable()
                            }.buttonStyle(.plain).contentShape(Rectangle())
                                .accessibilityLabel(item.name).id(item.id)
                        }
                    }
                }.scrollTargetLayout()
            }.contentMargins(.horizontal, GalleryLayout.inset, for: .scrollContent)
            .accessibilityIdentifier("photo-grid")
            .scrollPosition(id: $firstVisibleID)
            .onChange(of: firstVisibleID) { _, id in
                guard model.viewed == nil, let id, model.topVisibleID != id else { return }
                model.topVisibleID = id
                model.persist()
            }.onChange(of: model.scrollRequest, initial: true) { _, request in
                guard let request else { return }
                // A fresh scroll view already starts inside the system navigation safe area.
                if request.id != model.media.first?.id || firstVisibleID != nil {
                    firstVisibleID = request.id
                }
            }.simultaneousGesture(
                MagnificationGesture().onChanged { v in
                    if baseDensity == nil { baseDensity = model.density }
                    model.density = min(250, max(76, (baseDensity ?? 150) * v))
                }.onEnded { _ in
                    baseDensity = nil
                    model.persist()
                })
        }
        .clipped()
    }
}
#endif

struct ThumbnailCell: View, Equatable {
    let item: Asset
    let cat: Catalog
    let selected: Bool
    let returnedFromPreview: Bool
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.cat === rhs.cat && lhs.item == rhs.item && lhs.selected == rhs.selected
            && lhs.returnedFromPreview == rhs.returnedFromPreview
    }

    @ViewState private var img: CGImage?
    var body: some View {
        Rectangle().fill(.quaternary).aspectRatio(1, contentMode: .fit).overlay {
            if let image = img ?? Thumbnails.shared.cached(item, in: cat).map(Self.square) {
                Image(decorative: image, scale: 1).resizable()
            } else {
                VStack(spacing: 5) {
                    Image(systemName: item.missing ? "externaldrive.badge.exclamationmark"
                        : cat.source.isCloud ? "icloud" : (item.isVideo ? "film" : "photo"))
                    if cat.source.isCloud { Text(item.name).font(.caption2).lineLimit(2).multilineTextAlignment(.center) }
                }.padding(5).foregroundStyle(.secondary)
            }
        }.overlay(alignment: .bottomLeading) {
            HStack(spacing: 4) {
                if item.isVideo { Image(systemName: "play.fill") }
                if item.favorite { Image(systemName: "heart.fill") }
                if !item.review.isEmpty {
                    Image(systemName: item.review == "pending" ? "tray.fill" : "checkmark.circle.fill")
                }
                if item.size >= 50 * 1024 * 1024 {
                    Text(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
                }
            }.font(.caption2.bold()).foregroundStyle(.white).shadow(radius: 2).padding(6)
        }.clipped().overlay {
            if selected { Rectangle().strokeBorder(.tint, lineWidth: 3) }
        }.task(id: "\(item.id)-\(item.modified)-\(returnedFromPreview)") {
            img = Thumbnails.shared.cached(item, in: cat).map(Self.square)
            guard img == nil else { return }
            if item.isVideo || item.size > 24 * 1024 * 1024 {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else { return }
            }
            let image = await Thumbnails.shared.image(item, in: cat)
            if !Task.isCancelled { img = image.map(Self.square) }
        }
    }
    // Crop the bitmap, so the thumbnail, pointer hit region and accessibility frame agree.
    // CGImage keeps a subimage of the decoded thumbnail without resampling the original.
    private static func square(_ image: CGImage) -> CGImage {
        let side = min(image.width, image.height)
        guard image.width != image.height else { return image }
        return image.cropping(to: CGRect(x: (image.width - side) / 2, y: (image.height - side) / 2,
            width: side, height: side)) ?? image
    }
}

#if os(macOS)
private struct MissingCleanupSheet: View {
    @ObservedObject var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @ViewState private var groups: [(folder: String, count: Int, bytes: Int64)]?
    @ViewState private var confirmAll = false
    @ViewState private var purging = false
    @ViewState private var revision = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("清理缺失原件的索引记录").font(.title2.bold())
            Text("若之前已在外部整理或清除了部分目录，可在此批量移除过期的「原件缺失」索引记录。此操作只清理 SQLite 索引，不会修改硬盘上的任何文件。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let groups, groups.isEmpty {
                ContentUnavailableView("没有缺失原件的索引记录", systemImage: "checkmark.circle")
            } else if let groups {
                List {
                    ForEach(groups, id: \.folder) { g in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(g.folder.isEmpty ? "图库根目录" : g.folder).lineLimit(1).truncationMode(.middle)
                                Text("\(g.count.formatted()) 项 · \(ByteCountFormatter.string(fromByteCount: g.bytes, countStyle: .file))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("清理此目录") {
                                Task {
                                    purging = true
                                    _ = await model.purgeMissingEntries(in: g.folder)
                                    revision += 1
                                    purging = false
                                }
                            }.disabled(!model.canEdit || purging)
                        }
                    }
                }.listStyle(.inset)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                if let groups, !groups.isEmpty {
                    Button("清理全部缺失记录…", role: .destructive) { confirmAll = true }.disabled(!model.canEdit || purging)
                }
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 500, idealWidth: 600, minHeight: 360, idealHeight: 460)
        .confirmationDialog("确认清理全部缺失原件的索引记录？", isPresented: $confirmAll) {
            Button("仅从索引移除", role: .destructive) {
                Task {
                    purging = true
                    _ = await model.purgeMissingEntries(in: nil)
                    revision += 1
                    purging = false
                }
            }
        } message: {
            Text("仅删除「原件缺失」记录，如果未来文件恢复到原目录，刷新索引即可重新扫描回来。")
        }
        .task(id: revision) {
            guard let cat = model.catalog else { groups = []; return }
            let loaded = try? await offMain { try cat.missingFolderSummary() }
            if !Task.isCancelled { groups = loaded ?? [] }
        }
    }
}
#endif
