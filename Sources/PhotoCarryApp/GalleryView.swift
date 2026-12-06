import SwiftUI

#if canImport(PhotoCore)
    import PhotoCore
#endif
#if !os(macOS)
    private struct GridPositions: PreferenceKey {
        static let defaultValue = [String: CGFloat]()
        static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
            value.merge(nextValue(), uniquingKeysWith: { _, new in new })
        }
    }
#endif
struct GalleryView: View {
    @ObservedObject var model: LibraryModel
    @ViewState private var showTimeline = false
    @ViewState private var months: [String]?
    @ViewState private var restorePrompt = false
    #if !os(macOS)
        @ViewState private var baseDensity: Double?
    #endif
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                #if !os(macOS)
                    Text(model.title).font(.headline).lineLimit(1)
                #endif
                Text(!model.countReady || (model.checkingLinks && model.total == 0) ? "正在读取…"
                    : model.checkingLinks ? "已读取 \(model.total.formatted()) 项…" : "\(model.total.formatted()) 个项目").foregroundStyle(.secondary).monospacedDigit()
                if model.selection.shelf == .pending, model.countReady {
                    Text(ByteCountFormatter.string(fromByteCount: model.pendingBytes, countStyle: .file)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                #if os(macOS)
                    Button {
                        if reviewShelf { model.showReviewFolder(model.selection.shelf) }
                        else { model.showFolder(model.selection.folder) }
                    } label: {
                        Label("在 Finder 中打开", systemImage: "folder")
                    }.help(reviewShelf ? "查看硬盘上的「" + model.selection.shelf.title + "」快捷方式" : "在 Finder 中打开当前位置")
                #else
                    timeline
                    options
                #endif
            }.font(.subheadline).padding(.horizontal, 12).padding(.vertical, 8)
            if reviewShelf {
                VStack(alignment: .leading, spacing: 7) {
                    if model.selection.shelf == .pending {
                        Text("待删除是可撤销的标记，原件保留在原目录。")
                        HStack {
                            Button("恢复全部标记") { restorePrompt = true }.disabled(model.total == 0 || !model.canEdit)
                            Button("导出待处理清单") {
                                model.writeAction(afterScan: true) { cat in
                                    "已保存 " + (try cat.exportManifest(pendingOnly: true)).lastPathComponent
                                }
                            }.disabled(!model.canEdit)
                        }
                    } else {
                        #if os(macOS)
                            Text("在 Finder 中打开，可查看硬盘上的收藏快捷方式。")
                        #endif
                    }
                }.font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).padding(.bottom, 8)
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
                    GeometryReader { geometry in
                        ScrollViewReader { reader in
                            ScrollView {
                                LazyVGrid(
                                    columns: [GridItem(.adaptive(minimum: CGFloat(model.density)), spacing: 5)],
                                    spacing: 5
                                ) {
                                    ForEach(model.media) { item in
                                        if let cat = model.catalog {
                                            Button {
                                                model.view(item)
                                            } label: {
                                                ThumbnailCell(
                                                    item: item, cat: cat, selected: item.id == model.selectedID)
                                            }.buttonStyle(.plain).id(item.id).accessibilityLabel(item.name).background {
                                                GeometryReader { cell in
                                                    Color.clear.preference(
                                                        key: GridPositions.self,
                                                        value: [item.id: cell.frame(in: .named("galleryViewport")).maxY]
                                                    )
                                                }
                                            }
                                        }
                                    }
                                }.padding(.horizontal, 12)
                            }.coordinateSpace(name: "galleryViewport").onPreferenceChange(GridPositions.self) {
                                positions in
                                guard model.viewed == nil,
                                    let first = model.media.first(where: { (positions[$0.id] ?? -1) > 1 }),
                                    model.topVisibleID != first.id
                                else { return }
                                model.topVisibleID = first.id
                                model.persist()
                            }.task(id: model.scrollRequest) {
                                guard let id = model.scrollRequest?.id else { return }
                                await Task.yield()
                                if !Task.isCancelled { reader.scrollTo(id, anchor: .top) }
                            }.onChange(of: model.selectedID) { _, id in
                                if model.viewed == nil, let id { reader.scrollTo(id, anchor: .center) }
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
                }
            #endif
            Divider()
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
                Spacer()
                if model.total > model.pageSize {
                    Button {
                        model.go(-1)
                    } label: {
                        Image(systemName: "chevron.left")
                    }.disabled(model.offset == 0)
                    Text("\(model.offset/model.pageSize+1) / \((model.total+model.pageSize-1)/model.pageSize)")
                        .monospacedDigit()
                    Button {
                        model.go(1)
                    } label: {
                        Image(systemName: "chevron.right")
                    }.disabled(model.offset + model.pageSize >= model.total)
                }
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 15).padding(.vertical, 8)
        }.background(.background)
        .searchable(text: $model.findText, prompt: "搜索文件名或路径")
        .onChange(of: model.findText) { _, text in model.search(text) }
        #if os(macOS)
        .toolbar {
            if model.viewed == nil {
                ToolbarItem { timeline }
                ToolbarItem { options }
            }
        }
        #endif
        .confirmationDialog("恢复所有待删除标记？", isPresented: $restorePrompt) {
            Button("恢复全部") {
                model.writeAction { cat in
                    try cat.restorePending()
                    return "已恢复全部标记"
                }
            }
        }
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
                description: Text(model.selection.shelf == .pending ? "整理时按 D 或上滑可标记项目。" : model.selection.shelf == .favorites ? "在预览中点爱心或按 F 加入收藏。" : "可以在 Finder 中查看原目录，或清除搜索和月份筛选。"))
        }
    }
    private var timeline: some View {
        Button {
            showTimeline.toggle()
        } label: {
            Label(model.selection.month.isEmpty ? "时间线" : model.selection.month, systemImage: "calendar")
        }.buttonStyle(.borderless).fixedSize().popover(isPresented: $showTimeline) {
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
    var options: some View {
        Menu {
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
            Button("重新读取全部媒体元数据") { model.startScan(rebuild: true) }.disabled(model.scanning || !model.canEdit)
            Button("Apple 相册迁移…") {
                model.report = nil
                model.transferSheet = true
            }.disabled(!model.canEdit)
            Button("导出关系清单") {
                model.writeAction(afterScan: true) { cat in "已保存 " + (try cat.exportManifest()).lastPathComponent }
            }.disabled(!model.canEdit)
            Button("备份索引与整理记录") { model.writeAction { cat in "已备份至 backups/" + (try cat.backup()).lastPathComponent } }
                .disabled(!model.canEdit)
            #if os(macOS)
                Button("在 Finder 中打开图库根目录") { model.showFolder(nil) }
                Button("在 Finder 中显示管理目录") {
                    if let root = model.catalog?.root {
                        NSWorkspace.shared.open(root.appendingPathComponent(".photocarry"))
                    }
                }
            #endif
        } label: {
            Image(systemName: "slider.horizontal.3").font(.title3).frame(width: 28, height: 28)
        }.accessibilityLabel("图库选项")
    }
}
#if !os(macOS)
    struct ThumbnailCell: View {
        let item: Asset
        let cat: Catalog
        let selected: Bool
        @ViewState private var img: CGImage?
        var body: some View {
            Rectangle().fill(.quaternary.opacity(0.65)).aspectRatio(1, contentMode: .fit).overlay {
                GeometryReader { geo in
                    ZStack {
                        if let img = img ?? Thumbnails.shared.cached(item, in: cat) {
                            Image(decorative: img, scale: 1).resizable().scaledToFill().frame(
                                width: geo.size.width, height: geo.size.height
                            ).clipped()
                        } else {
                            Image(
                                systemName: item.missing
                                    ? "externaldrive.badge.exclamationmark" : (item.isVideo ? "film" : "photo")
                            ).foregroundStyle(.tertiary)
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
            }.clipShape(RoundedRectangle(cornerRadius: 5)).overlay {
                if selected { RoundedRectangle(cornerRadius: 5).strokeBorder(.tint, lineWidth: 3) }
            }.task(id: "\(item.id)-\(item.modified)") {
                img = nil
                let image = await Thumbnails.shared.image(item, in: cat)
                if !Task.isCancelled { img = image }
            }
        }
    }

#endif
