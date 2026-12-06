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
    @ViewState private var showTimeline = false
    @ViewState private var months: [String]?
    @ViewState private var restorePrompt = false
    #if !os(macOS)
        @ViewState private var baseDensity: Double?
        @ViewState private var firstVisibleID: String?
    #endif
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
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
                                        }.buttonStyle(.plain).id(item.id).accessibilityLabel(item.name)
                                    }
                                }
                            }.scrollTargetLayout()
                        }.contentMargins(.horizontal, GalleryLayout.inset, for: .scrollContent)
                        .scrollPosition(id: $firstVisibleID, anchor: .top)
                        .onChange(of: firstVisibleID) { _, id in
                            guard model.viewed == nil, let id, model.topVisibleID != id else { return }
                            model.topVisibleID = id
                            model.persist()
                        }.onChange(of: model.scrollRequest, initial: true) { _, request in
                            if let request { firstVisibleID = request.id }
                        }.simultaneousGesture(
                            MagnificationGesture().onChanged { v in
                                if baseDensity == nil { baseDensity = model.density }
                                model.density = min(250, max(76, (baseDensity ?? 150) * v))
                            }.onEnded { _ in
                                baseDensity = nil
                                model.persist()
                            })
                    }
                }
            #endif
            if model.scanning || model.paused || !model.notice.isEmpty || model.total > model.pageSize || model.catalog?.readOnly == true || model.lastExport != nil {
            HStack(spacing: 7) {
                if model.scanning {
                    ProgressView().controlSize(.mini)
                    Text(model.readingMetadata ? "正在补充拍摄信息" : "已登记 " + model.scanCount.formatted() + " 项").lineLimit(1)
                    Button("暂停") { model.pause() }.buttonStyle(.borderless)
                } else {
                    Image(systemName: model.catalog?.readOnly == true ? "lock" : "checkmark.circle").foregroundStyle(
                        .secondary)
                    Text(model.notice.isEmpty ? (model.paused ? "扫描已暂停" : "图库已打开") : model.notice).lineLimit(1)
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
                    Text("\(model.offset/model.pageSize+1) / \((model.total+model.pageSize-1)/model.pageSize)")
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
        .searchable(text: $model.findText, prompt: "搜索文件名或路径")
        .onChange(of: model.findText) { _, text in model.search(text) }
        .navigationTitle(model.title)
        .navigationSubtitle(countLabel)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if model.viewed == nil {
                ToolbarItemGroup(placement: .primaryAction) {
                    #if os(macOS)
                    Button {
                        if reviewShelf { model.showReviewFolder(model.selection.shelf) }
                        else { model.showFolder(model.selection.folder) }
                    } label: { Label("在 Finder 中打开", systemImage: "folder") }
                    .help("在 Finder 中打开当前位置")
                    #endif
                    timeline
                    options
                }
            }
        }
        .confirmationDialog("恢复所有待删除标记？", isPresented: $restorePrompt) {
            Button("恢复全部") {
                model.writeAction("已恢复全部标记") { cat in
                    try cat.restorePending()
                    return nil
                }
            }
        }
    }
    private var countLabel: String {
        guard model.countReady, !model.checkingLinks || model.total > 0 else { return "正在读取…" }
        var text = "\(model.total.formatted()) 个项目"
        if model.selection.shelf == .pending {
            text += " · " + ByteCountFormatter.string(fromByteCount: model.pendingBytes, countStyle: .file)
        }
        return model.checkingLinks ? text + " · 正在读取" : text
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
                description: Text(model.selection.shelf == .pending ? "整理时按 D 或上滑可标记项目。" : model.selection.shelf == .favorites ? "在预览中点爱心或按 F 加入收藏。" : "请检查所选文件夹、搜索词和月份筛选。"))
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
            Button("恢复全部标记") { restorePrompt = true }.disabled(model.total == 0 || !model.canEdit)
            Button("导出待处理清单") {
                model.writeAction("已保存 ", afterScan: true) { try $0.exportManifest(pendingOnly: true) }
            }.disabled(!model.canEdit)
            Divider()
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
        Button(model.catalog?.source.isCloud == true ? "重建云端文件目录" : "重新读取全部媒体元数据") { model.startScan(rebuild: true) }.disabled(model.scanning || !model.canEdit)
        if model.catalog?.source.isCloud != true {
            Button("Apple 相册迁移…") {
                model.report = nil
                model.transferSheet = true
            }.disabled(!model.canEdit)
        }
        Button("导出关系清单") {
            model.writeAction("已保存 ", afterScan: true) { try $0.exportManifest() }
        }.disabled(!model.canEdit)
        Button("备份索引与整理记录") { model.writeAction("已备份至 backups/") { try $0.backup() } }
            .disabled(!model.canEdit)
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
    struct ThumbnailCell: View {
        let item: Asset
        let cat: Catalog
        let selected: Bool
        let returnedFromPreview: Bool
        @ViewState private var img: CGImage?
        var body: some View {
            Rectangle().fill(.quaternary).aspectRatio(1, contentMode: .fit).overlay {
                GeometryReader { geo in
                    ZStack {
                        if let img = img ?? Thumbnails.shared.cached(item, in: cat) {
                            Image(decorative: img, scale: 1).resizable().scaledToFill().frame(
                                width: geo.size.width, height: geo.size.height
                            ).clipped()
                        } else {
                            VStack(spacing: 5) {
                                Image(systemName: item.missing ? "externaldrive.badge.exclamationmark"
                                    : cat.source.isCloud ? "icloud" : (item.isVideo ? "film" : "photo"))
                                if cat.source.isCloud { Text(item.name).font(.caption2).lineLimit(2).multilineTextAlignment(.center) }
                            }.padding(5).foregroundStyle(.secondary)
                        }
                    }.frame(width: geo.size.width, height: geo.size.height)
                }
            }.overlay(alignment: .bottomLeading) {
                HStack(spacing: 4) {
                    if item.isVideo { Image(systemName: "play.fill") }
                    if item.favorite { Image(systemName: "heart.fill") }
                    if !item.review.isEmpty {
                        Image(systemName: item.review == "pending" ? "tray.fill" : "checkmark.circle.fill")
                    }
                }.font(.caption2.bold()).foregroundStyle(.white).shadow(radius: 2).padding(6)
            }.clipped().overlay {
                if selected { Rectangle().strokeBorder(.tint, lineWidth: 3) }
            }.task(id: "\(item.id)-\(item.modified)-\(returnedFromPreview)") {
                img = Thumbnails.shared.cached(item, in: cat)
                guard img == nil else { return }
                if item.isVideo || item.size > 24 * 1024 * 1024 {
                    try? await Task.sleep(for: .milliseconds(100))
                    guard !Task.isCancelled else { return }
                }
                let image = await Thumbnails.shared.image(item, in: cat)
                if !Task.isCancelled { img = image }
            }
        }
    }
