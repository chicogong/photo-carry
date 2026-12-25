import AVKit
import QuickLook
import SwiftUI

#if canImport(PhotoCore)
    import PhotoCore
#endif
extension View {
    @ViewBuilder func phoneTapTarget() -> some View {
        #if os(iOS)
        frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        #else
        self
        #endif
    }
}

struct Viewer: View {
    @ObservedObject var model: LibraryModel
    let item: Asset
    let catalog: Catalog
    @ViewState private var photo: CGImage?
    @StateObject private var playback = MoviePlayback()
    @AppStorage(ViewerDefaults.autoplay) private var autoplay = true
    @AppStorage(ViewerDefaults.resumeVideo) private var rememberVideo = true
    @AppStorage(ViewerDefaults.clickToMark) private var clickToMark = false
    @Environment(\.scenePhase) private var scenePhase
    @ViewState private var readyID: String?
    @ViewState private var playStatus = AVPlayer.TimeControlStatus.paused
    @ViewState private var videoDetails = [String]()
    @ViewState private var source: URL?
    @ViewState private var renderedID: String?
    @ViewState private var problem: String?
    @ViewState private var quickLook: URL?
    @ViewState private var attempt = 0
    @ViewState private var openedSize: Int64?
    @GestureState private var pinching = false
    #if os(iOS)
    @ViewState private var edgePreview: (rank: Int, asset: Asset)?
    #else
    @ViewState private var gestureItem: String?
    #endif
    @ViewState private var zoom: CGFloat = 1
    @ViewState private var pinchStart: CGFloat = 1
    @ViewState private var pan = CGSize.zero
    @ViewState private var startPan = CGSize.zero
    @ViewState private var companions = [Resource]()
    @ViewState private var relations: AssetRelations?
    @ViewState private var prefetch: Task<Void, Never>?
    @FocusState private var focused: Bool
    var body: some View {
        VStack(spacing: 0) {
            #if os(iOS)
            PhonePhotoSwipe(item: item, previous: neighbor(-1), next: neighbor(1),
                canGoBack: canAdvance(-1), canGoForward: canAdvance(1), catalog: catalog, previewPixels: previewPixels,
                canReview: model.reviewMode && canMark, zoom: zoom, pinching: pinching,
                advance: { model.advance($0) }, mark: { action in
                    guard canMark else { return }
                    mark(action)
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }, panBy: { delta in
                    pan.width += delta.width
                    pan.height += delta.height
                }) { mediaContent }
                .simultaneousGesture(magnify)
            #else
            mediaContent.clipped().contentShape(Rectangle())
                .gesture(drag, including: item.isVideo ? .subviews : .all)
                .simultaneousGesture(magnify)
            .background {
                PreviewScroll(id: item.id, enabled: zoom == 1 && quickLook == nil, video: item.isVideo) { action in
                    guard model.viewed?.id == item.id else { return }
                    switch action {
                    case .grid: model.returnToGrid()
                    case .previous: model.advance(-1)
                    case .next: model.advance(1)
                    }
                }
            }
            #endif
            Divider()
            if model.showInfo, renderedID == item.id {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(item.name).font(.callout.weight(.semibold)).textSelection(.enabled)
                            if let px = relations?.pixelSize {
                                Text("\(px.width) × \(px.height)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            if item.isVideo, !videoDetails.isEmpty {
                                Text(videoDetails.joined(separator: " · ")).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if let source {
                                #if os(macOS)
                                    Button("在 Finder 中显示原件") { NSWorkspace.shared.activateFileViewerSelecting([source]) }
                                        .controlSize(.small)
                                #else
                                    ShareLink(item: source) { Label("在文件中打开或共享原件", systemImage: "square.and.arrow.up") }
                                #endif
                            }
                        }
                        HStack(spacing: 12) {
                            Text("\(item.captureDate.formatted())  ·  \(fileSize)")
                            if let lat = item.latitude, let lon = item.longitude {
                                Text(String(format: "GPS %.5f, %.5f", lat, lon))
                            }
                        }.textSelection(.enabled)
                        HStack(spacing: 6) {
                            Text("原件路径:").foregroundStyle(.tertiary)
                            Text(item.relativePath).textSelection(.enabled)
                        }
                        if companions.count > 1 {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("配对与伴随文件 (\(companions.count))").font(.caption.weight(.medium)).foregroundStyle(.primary)
                                ForEach(companions, id: \.relativePath) { res in
                                    HStack(spacing: 6) {
                                        Text(roleTitle(res.role)).foregroundStyle(.tertiary)
                                        Text((res.relativePath as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle)
                                        Text(ByteCountFormatter.string(fromByteCount: res.size, countStyle: .file)).monospacedDigit().foregroundStyle(.tertiary)
                                        if let orig = res.originalFilename, !orig.isEmpty {
                                            Text("原名: \(orig)").foregroundStyle(.tertiary)
                                        }
                                    }
                                }
                            }
                        }
                        if let rel = relations {
                                if !rel.albums.isEmpty || !rel.shortcutFolders.isEmpty {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("相簿与快捷引用关系").font(.caption.weight(.medium)).foregroundStyle(.primary)
                                    FlowChips(items:
                                        rel.albums.map { RelationChip(icon: "rectangle.stack", title: ($0 as NSString).lastPathComponent, full: $0, isAlbum: true) }
                                        + rel.shortcutFolders.map { RelationChip(icon: "photo.stack", title: ($0 as NSString).lastPathComponent, full: $0, isAlbum: false) }
                                    ) { chip in
                                        if chip.isAlbum {
                                            model.change(.all, album: chip.full)
                                        } else {
                                            model.change(.all, folder: chip.full)
                                        }
                                    }
                                }
                            }
                            if rel.linkedDevices > 0 {
                                Text("已关联 Apple 相册设备记录：\(rel.linkedDevices) 处")
                            }
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(14)
                }
                .frame(maxHeight: 210)
            }
            if item.isVideo {
                Text(([fileSize] + (renderedID == item.id ? videoDetails : [])).joined(separator: " · "))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                    .accessibilityValue(playStatus == .playing ? "正在播放" : playStatus == .paused ? "已暂停" : "正在缓冲")
                    .accessibilityIdentifier("video-summary").padding(.top, 6)
            }
            #if os(iOS)
            if model.reviewMode && model.canEdit {
                VStack(spacing: 2) {
                    Text(model.reviewReceipt ?? (item.review == "pending" ? "上滑恢复 · 下滑保留" : "上滑待删除 · 下滑保留"))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        .accessibilityIdentifier("review-feedback")
                    HStack(spacing: 12) {
                        pendingButton.buttonStyle(.bordered).tint(item.review == "pending" ? .accentColor : .orange)
                        keepButton.buttonStyle(.bordered).tint(.green)
                    }.labelStyle(.titleAndIcon).disabled(!canMark)
                    HStack {
                        navigation
                        Spacer()
                        favoriteButton.disabled(!canMark)
                        undo
                    }.labelStyle(.iconOnly)
                }.padding(.horizontal, GalleryLayout.inset).padding(.vertical, 4)
            } else { compactControls }
            #else
            compactControls
            #endif
        }
        .background(.bar).foregroundStyle(.primary).quickLookPreview($quickLook)
        #if os(iOS)
        .task(id: edgeRank) {
            edgePreview = nil
            guard let rank = edgeRank else { return }
            let scope = model.selection
            let page = try? await offMain { try catalog.page(scope, offset: rank, limit: 1) }
            if !Task.isCancelled, let asset = page?.first { edgePreview = (rank, asset) }
        }
        .navigationTitle(item.name)
        .navigationSubtitle(item.folder.isEmpty ? catalog.info.libraryName : item.folder)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .navigation) {
                viewerButton("返回图库", "chevron.backward") { model.returnToGrid() }
            }
            ToolbarItemGroup(placement: .primaryAction) {
                #if os(iOS)
                Toggle(isOn: $model.reviewMode) { Label("整理", systemImage: "checklist") }
                    .toggleStyle(.button).disabled(!model.canEdit).accessibilityIdentifier("review-mode")
                #else
                viewerButton("在 Finder 中显示原件", "folder") {
                    if let source { NSWorkspace.shared.activateFileViewerSelecting([source]) }
                }.disabled(renderedID != item.id || source == nil)
                viewerButton("全屏", "arrow.up.left.and.arrow.down.right") { NSApp.keyWindow?.toggleFullScreen(nil) }
                #endif
                viewerButton("详细信息", model.showInfo ? "info.circle.fill" : "info.circle") { model.showInfo.toggle() }
            }
        }
        .focusable().focused($focused)
        #if os(macOS)
            .focusEffectDisabled()
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in playback.save() }
        #endif
        .onAppear { focused = true }
        .onDisappear {
            playback.close()
            prefetch?.cancel()
        }
        .task(id: "\(item.id)-\(attempt)") {
            playback.close()
            readyID = nil
            photo = Thumbnails.shared.cached(item, in: catalog, pixels: previewPixels) ?? Thumbnails.shared.cached(item, in: catalog)
            openedSize = nil
            source = nil
            prefetch?.cancel()
            renderedID = item.id
            problem = nil
            quickLook = nil
            zoom = 1
            pinchStart = 1
            pan = .zero
            startPan = .zero
            playStatus = .paused
            videoDetails = []
            let id = item.id
            do {
                guard !item.missing else { throw CarryError("原件已移走。请接回原件并刷新索引。") }
                let url = try await catalog.preparePreview(item.relativePath, assetID: id)
                guard !Task.isCancelled, model.viewed?.id == id else { return }
                if catalog.source.isCloud, var updated = try await offMain({ try catalog.asset(id: id) }) {
                    guard !Task.isCancelled, let active = model.viewed, active.id == id else { return }
                    updated.favorite = active.favorite
                    updated.review = active.review
                    if active != updated { model.viewed = updated }
                }
                let openedItem = model.viewed ?? item
                source = url
                if item.size < 0 {
                    openedSize = try? await offMain { (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) }
                    guard !Task.isCancelled, model.viewed?.id == id else { return }
                }
                if item.isVideo {
                    let movie = AVURLAsset(url: url)
                    async let playable = movie.load(.isPlayable)
                    async let tracks = movie.loadTracks(withMediaType: .video)
                    guard (try? await playable) == true, let track = (try? await tracks)?.first else {
                        throw CarryError("系统找不到可播放的视频轨道。文件可能不完整，或使用了系统不支持的编码。")
                    }
                    guard !Task.isCancelled, model.viewed?.id == id else { return }
                    readyID = id
                    await playback.open(movie, item: openedItem, library: catalog.info.libraryId,
                        autoplay: autoplay && scenePhase != .background, remember: rememberVideo)
                    guard !Task.isCancelled, model.viewed?.id == id else { return }
                    let details = await Self.summary(for: movie, track: track)
                    guard !Task.isCancelled, model.viewed?.id == id else { return }
                    videoDetails = details
                } else {
                    let image = await Thumbnails.shared.image(openedItem, in: catalog, pixels: previewPixels, openedByUser: true)
                    guard !Task.isCancelled, model.viewed?.id == id else { return }
                    guard let image else { throw CarryError("系统无法解码此图像。文件内容可能损坏，或编码不受支持。") }
                    photo = image
                    readyID = id
                }
                if catalog.source.isCloud { _ = await Thumbnails.shared.image(openedItem, in: catalog, openedByUser: true) }
            } catch {
                guard !Task.isCancelled, model.viewed?.id == id else { return }
                problem = error.localizedDescription
                if !item.missing, !catalog.source.isCloud, source == nil {
                    let original = try? await offMain { try catalog.sourceURL(item.relativePath) }
                    if !Task.isCancelled, model.viewed?.id == id { source = original }
                }
            }
            if !catalog.source.isCloud, let index = model.media.firstIndex(where: { $0.id == id }) {
                let neighbors = [index + 1, index - 1].compactMap { position -> Asset? in
                    guard model.media.indices.contains(position) else { return nil }
                    let asset = model.media[position]
                    return asset.isVideo || asset.missing ? nil : asset
                }
                prefetch = Task(priority: .utility) {
                    for neighbor in neighbors {
                        guard !Task.isCancelled else { return }
                        _ = await Thumbnails.shared.image(neighbor, in: catalog, pixels: previewPixels)
                    }
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { playback.suspend() }
        }
        .task(id: model.showInfo ? item.id : nil) {
            companions = []
            relations = nil
            guard model.showInfo else { return }
            let id = item.id
            let current = item
            if let rel = try? await offMain({ try catalog.relations(for: current) }),
                !Task.isCancelled, model.viewed?.id == id
            {
                relations = rel
                companions = rel.resources
            }
        }
        .onKeyPress(phases: .down) { key in
            switch key.key {
            case .escape: model.returnToGrid()
            case .delete, .deleteForward: mark(.pending)
            case .leftArrow, .upArrow: model.advance(-1)
            case .rightArrow, .downArrow: model.advance(1)
            case .space: if let p = playback.player { if p.rate == 0 { p.play() } else { p.pause() } }
            case .return:
                #if os(macOS)
                    NSApp.keyWindow?.toggleFullScreen(nil)
                #else
                    model.showInfo.toggle()
                #endif
            default:
                if key.modifiers.contains(.command) && key.characters.lowercased() != "z" { return .ignored }
                switch key.characters.lowercased() {
                case "d": mark(.pending)
                case "k": mark(.keep)
                case "f": mark(.favorite)
                case "i": model.showInfo.toggle()
                case "z" where key.modifiers.contains(.command): model.undo()
                default: return .ignored
                }
            }
            return .handled
        }
    }
    private var compactControls: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                navigation
                Spacer()
                actions
                Spacer()
                undo
            }
            VStack(spacing: 8) {
                HStack {
                    navigation
                    Spacer()
                    undo
                }
                actions
            }
        }.labelStyle(.iconOnly).padding(.horizontal, GalleryLayout.inset).padding(.vertical, 6)
    }

    private var mediaContent: some View {
        Rectangle().fill(.black).overlay {
            if renderedID == item.id, let problem {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle").font(.title)
                    Text(problem).multilineTextAlignment(.center)
                    if catalog.source.isCloud { Button("重新读取") { attempt += 1 }.buttonStyle(.bordered) }
                    if let source {
                        HStack {
                            Button("系统快速查看") { quickLook = source }
                            #if os(macOS)
                            Button("显示原件") { NSWorkspace.shared.activateFileViewerSelecting([source]) }
                            #endif
                        }.buttonStyle(.bordered)
                    }
                }.padding(16).foregroundStyle(.white).environment(\.colorScheme, .dark)
            } else if renderedID == item.id, let player = playback.player, let active = player.currentItem, item.isVideo {
                VideoPlayer(player: player).id(item.id)
                    .onAppear { playback.displayed(player) }
                    .onReceive(player.publisher(for: \.timeControlStatus).removeDuplicates()) { playStatus = $0 }
                    .onReceive(active.publisher(for: \.status)) { status in
                        if status == .readyToPlay { playback.startIfReady(player) }
                        if status == .failed, model.viewed?.id == item.id {
                            problem = "视频解码失败。" + (active.error?.localizedDescription ?? "可用其他播放器打开原件。")
                            player.pause()
                        }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification, object: active)) { notice in
                        if model.viewed?.id == item.id {
                            problem = (notice.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription ?? "播放中断，请检查硬盘连接或使用其他播放器。"
                        }
                    }
            } else if !item.isVideo, let photo = visiblePhoto {
                Image(decorative: photo, scale: 1).resizable().scaledToFit().scaleEffect(zoom).offset(pan)
                    .contentShape(Rectangle())
                    .gesture(TapGesture(count: 2).onEnded { toggleZoom() }
                        .exclusively(before: TapGesture().onEnded {
                            if clickToMark && readyID == item.id && zoom == 1 && item.review != "pending" { mark(.pending) }
                        }))
            } else {
                VStack(spacing: 8) {
                    ProgressView().tint(.white)
                    if catalog.source.isCloud { Text("正在读取云端原件…").font(.caption).foregroundStyle(.white) }
                }
            }
        }
    }

    private var visiblePhoto: CGImage? {
        if renderedID == item.id, let photo { return photo }
        return Thumbnails.shared.cached(item, in: catalog, pixels: previewPixels) ?? Thumbnails.shared.cached(item, in: catalog)
    }

    private var magnify: some Gesture {
        MagnificationGesture().updating($pinching) { _, active, _ in active = true }
            .onChanged { value in
                if !item.isVideo { zoom = max(1, min(6, pinchStart * value)) }
            }
            .onEnded { _ in
                pinchStart = zoom
                if zoom == 1 { pan = .zero; startPan = .zero }
            }
    }

    private var canMark: Bool {
        model.canEdit && model.advancingFrom == nil && renderedID == item.id && model.viewed?.id == item.id
            && !item.missing && (readyID == item.id || problem != nil)
    }
    #if os(iOS)
    private func canAdvance(_ step: Int) -> Bool {
        guard model.advancingFrom == nil, let index = model.media.firstIndex(where: { $0.id == item.id }) else { return false }
        let target = model.offset + index + step
        return target >= 0 && (target < model.total || model.media.indices.contains(index + step))
    }
    private func neighbor(_ step: Int) -> Asset? {
        guard let index = model.media.firstIndex(where: { $0.id == item.id }) else { return nil }
        if model.media.indices.contains(index + step) { return model.media[index + step] }
        return edgePreview?.rank == model.offset + index + step ? edgePreview?.asset : nil
    }
    private var edgeRank: Int? {
        guard let index = model.media.firstIndex(where: { $0.id == item.id }) else { return nil }
        if index == 0 && model.offset > 0 { return model.offset - 1 }
        let next = model.offset + index + 1
        return index + 1 == model.media.count && next < model.total ? next : nil
    }
    #endif

    private func mark(_ action: ReviewAction) {
        guard canMark else { return }
        model.mark(action)
    }
    private func toggleZoom() {
        zoom = zoom == 1 ? 2 : 1
        pinchStart = zoom
        pan = .zero
        startPan = .zero
    }
    private var previewPixels: Int {
        #if os(iOS)
        return 2048
        #else
        return 3200
        #endif
    }
    private var fileSize: String {
        let bytes = item.size >= 0 ? item.size : (renderedID == item.id ? openedSize : nil)
        return bytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "大小待下载"
    }

    private static func summary(for movie: AVURLAsset, track: AVAssetTrack) async -> [String] {
        async let duration = try? movie.load(.duration)
        async let geometry = try? track.load(.naturalSize, .preferredTransform)
        var details = [String]()
        if let seconds = await duration?.seconds, seconds.isFinite, seconds >= 0, seconds < Double(Int32.max) {
            let time = Duration.seconds(Int(seconds.rounded()))
            details.append(time.formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond)))
        }
        if let (size, transform) = await geometry {
            let displayed = CGRect(origin: .zero, size: size).applying(transform).standardized.size
            if displayed.width > 0, displayed.height > 0, displayed.width < 100_000, displayed.height < 100_000 {
                details.append("\(Int(displayed.width.rounded())) × \(Int(displayed.height.rounded()))")
            }
        }
        return details
    }

    private func viewerButton(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(title, systemImage: symbol, action: action).help(title)
    }

    #if os(macOS)
    private var drag: some Gesture {
        DragGesture(minimumDistance: 18).onChanged { v in
            if gestureItem == nil { gestureItem = item.id }
            if zoom > 1 {
                pan = CGSize(
                    width: startPan.width + v.translation.width, height: startPan.height + v.translation.height)
            }
        }.onEnded { v in
            defer { gestureItem = nil }
            guard gestureItem == item.id, model.viewed?.id == item.id else { return }
            if zoom > 1 {
                startPan = pan
                return
            }
            let x = v.translation.width
            let y = v.translation.height
            if abs(x) > abs(y), abs(x) > 46 {
                model.advance(x < 0 ? 1 : -1)
            } else if model.reviewMode && abs(y) > abs(x) * 1.2 && abs(y) > 68 {
                mark(y < 0 ? .pending : .keep)
            }
        }
    }
    #endif
    var navigation: some View {
        HStack(spacing: 13) {
            Button {
                model.advance(-1)
            } label: {
                Image(systemName: "chevron.left").phoneTapTarget()
            }.accessibilityLabel("上一项").help("上一项（←）")
            Text("\(model.offset+(model.media.firstIndex(where:{$0.id==item.id}) ?? 0)+1) / \(model.total)").font(
                .caption.monospacedDigit()
            ).foregroundStyle(.secondary)
            Button {
                model.advance(1)
            } label: {
                Image(systemName: "chevron.right").phoneTapTarget()
            }.accessibilityLabel("下一项").help("下一项（→）")
        }
    }
    private var actions: some View {
        HStack(spacing: 8) { favoriteButton; keepButton; pendingButton }.disabled(!canMark)
    }
    private var favoriteButton: some View {
        Button { mark(.favorite) } label: {
            Label("收藏", systemImage: item.favorite ? "heart.fill" : "heart").phoneTapTarget()
        }.help("切换收藏（F）").foregroundStyle(item.favorite ? Color.accentColor : Color.primary)
    }
    private var keepButton: some View {
        Button { mark(.keep) } label: {
            Label("保留", systemImage: item.review == "keep" ? "checkmark.circle.fill" : "checkmark.circle").phoneTapTarget()
        }.help("标为保留并看下一项（K）")
    }
    private var pendingButton: some View {
        Button { mark(item.review == "pending" ? .restore : .pending) } label: {
            Label(item.review == "pending" ? "恢复标记" : "待删除", systemImage: item.review == "pending" ? "arrow.uturn.backward.circle" : "tray").phoneTapTarget()
        }.help(item.review == "pending" ? "移出待删除清单" : "标为待删除并看下一项（D 或 Delete）")
    }
    var undo: some View {
        Button {
            model.undo()
        } label: {
            Label("撤销", systemImage: "arrow.uturn.backward").phoneTapTarget()
        }.help(model.undoHelp).accessibilityHint(model.undoHelp).disabled(!model.canUndo)
    }

    private func roleTitle(_ role: String) -> String {
        switch role {
        case "original": return "主原件"
        case "pairedVideo": return "Live实况视频"
        case "alternatePhoto": return "RAW原片"
        default: return "附属文件"
        }
    }
}

private struct RelationChip: Identifiable {
    let icon: String
    let title: String
    let full: String
    let isAlbum: Bool
    var id: String { (isAlbum ? "a:" : "f:") + full }
}

private struct FlowChips: View {
    let items: [RelationChip]
    let tap: (RelationChip) -> Void
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(items) { chip in
                    Button { tap(chip) } label: {
                        Label(chip.title, systemImage: chip.icon).lineLimit(1)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help(chip.full)
                }
            }
        }
    }
}
