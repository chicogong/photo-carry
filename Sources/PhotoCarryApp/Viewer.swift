import AVKit
import QuickLook
import SwiftUI

#if canImport(PhotoCore)
    import PhotoCore
#endif
struct Viewer: View {
    @ObservedObject var model: LibraryModel
    let item: Asset
    let catalog: Catalog
    @ViewState private var photo: CGImage?
    @ViewState private var player: AVPlayer?
    @ViewState private var source: URL?
    @ViewState private var renderedID: String?
    @ViewState private var problem: String?
    @ViewState private var quickLook: URL?
    @ViewState private var zoom: CGFloat = 1
    @ViewState private var pinchStart: CGFloat = 1
    @ViewState private var pan = CGSize.zero
    @ViewState private var startPan = CGSize.zero
    @ViewState private var companions = [Resource]()
    @ViewState private var prefetch: Task<Void, Never>?
    @FocusState private var focused: Bool
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 13) {
                Button {
                    model.viewed = nil
                } label: {
                    Image(systemName: "chevron.backward").frame(width: 24, height: 28)
                }.accessibilityLabel("返回图库")
                VStack(alignment: .leading) {
                    Text(item.name).font(.headline).lineLimit(1)
                    Text(item.folder.isEmpty ? catalog.info.libraryName : item.folder).font(.caption).foregroundStyle(
                        .secondary
                    ).lineLimit(1)
                }
                Spacer()
                #if os(iOS)
                    Toggle("整理", isOn: $model.reviewMode).toggleStyle(.button).disabled(!model.canEdit)
                #else
                    Button {
                        if let source { NSWorkspace.shared.activateFileViewerSelecting([source]) }
                    } label: { Image(systemName: "folder") }.disabled(renderedID != item.id || source == nil)
                        .accessibilityLabel("在 Finder 中显示原件").help("在 Finder 中显示原件")
                    Button {
                        NSApp.keyWindow?.toggleFullScreen(nil)
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                    }.help("全屏")
                #endif
                Button {
                    model.showInfo.toggle()
                } label: {
                    Image(systemName: "info.circle")
                }.accessibilityLabel("详细信息")
            }.padding(.horizontal, 15).padding(.vertical, 11)
            Rectangle().fill(.black).overlay {
                if renderedID == item.id, let problem {
                    VStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle").font(.title)
                        Text(problem).multilineTextAlignment(.center)
                        if let source {
                            HStack {
                                Button("系统快速查看") { quickLook = source }
                                #if os(macOS)
                                Button("显示原件") { NSWorkspace.shared.activateFileViewerSelecting([source]) }
                                #endif
                            }.buttonStyle(.bordered)
                        }
                    }.padding(16).foregroundStyle(.white)
                } else if renderedID == item.id, let player, let active = player.currentItem, item.isVideo {
                    VideoPlayer(player: player).id(item.id)
                        .onReceive(active.publisher(for: \.status)) { status in
                            if status == .failed, model.viewed?.id == item.id {
                                problem = "视频解码失败。" + (active.error?.localizedDescription ?? "可用其他播放器打开原件。")
                                player.pause()
                            }
                        }
                        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime, object: active)) { notice in
                            if model.viewed?.id == item.id {
                                problem = (notice.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription ?? "播放中断，请检查硬盘连接或使用其他播放器。"
                            }
                        }
                } else if renderedID == item.id, let photo {
                    Image(decorative: photo, scale: 1).resizable().scaledToFit().scaleEffect(zoom).offset(pan)
                } else { ProgressView().tint(.white) }
            }
            .clipped().contentShape(Rectangle())
            .gesture(drag, including: item.isVideo ? .subviews : .all)
            .simultaneousGesture(
                MagnificationGesture().onChanged { v in if !item.isVideo { zoom = max(1, min(6, pinchStart * v)) } }
                    .onEnded { _ in
                        pinchStart = zoom
                        if zoom == 1 {
                            pan = .zero
                            startPan = .zero
                        }
                    }
            )
            .onTapGesture(count: 2) {
                if !item.isVideo {
                    zoom = zoom == 1 ? 2 : 1
                    pinchStart = zoom
                    pan = .zero
                    startPan = .zero
                }
            }
            if model.showInfo, renderedID == item.id {
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.relativePath).font(.callout.weight(.medium)).textSelection(.enabled)
                    Text(
                        "\(item.captureDate.formatted())  ·  \(ByteCountFormatter.string(fromByteCount:item.size,countStyle:.file))"
                    )
                    if let lat = item.latitude, let lon = item.longitude {
                        Text(String(format: "GPS  %.5f, %.5f", lat, lon))
                    }
                    if companions.count > 1 {
                        Text(
                            companions.map { ($0.relativePath as NSString).lastPathComponent }.joined(
                                separator: "  ·  ")
                        ).lineLimit(3)
                    }
                    if let source {
                        #if os(macOS)
                            Button("在 Finder 中显示原件") { NSWorkspace.shared.activateFileViewerSelecting([source]) }
                        #else
                            ShareLink(item: source) { Label("在文件中打开或共享原件", systemImage: "square.and.arrow.up") }
                        #endif
                    }
                }.font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(14)
            }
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
            }.padding(.horizontal, 14).padding(.vertical, 11)
        }
        .background(.bar).foregroundStyle(.primary).quickLookPreview($quickLook)
        .buttonStyle(.borderless)
        .focusable().focused($focused)
        #if os(macOS)
            .focusEffectDisabled()
        #endif
        .onAppear { focused = true }
        .onDisappear {
            player?.pause()
            player?.replaceCurrentItem(with: nil)
            player = nil
            prefetch?.cancel()
        }
        .task(id: item.id) {
            player?.pause()
            player?.replaceCurrentItem(with: nil)
            player = nil
            photo = Thumbnails.shared.cached(item, in: catalog)
            source = nil
            prefetch?.cancel()
            renderedID = item.id
            problem = nil
            quickLook = nil
            zoom = 1
            pinchStart = 1
            pan = .zero
            startPan = .zero
            companions = []
            let id = item.id
            do {
                let url = try await offMain { try catalog.sourceURL(item.relativePath) }
                guard !Task.isCancelled, model.viewed?.id == id else { return }
                source = url
                try await offMain { try catalog.checkPreviewSource(url) }
                guard !Task.isCancelled, model.viewed?.id == id else { return }
                if item.isVideo {
                    let asset = AVURLAsset(url: url)
                    let playable = (try? await asset.load(.isPlayable)) == true
                    let tracks = try? await asset.loadTracks(withMediaType: .video)
                    guard playable, tracks?.isEmpty == false else { throw CarryError("系统找不到可播放的视频轨道。文件可能不完整，或使用了系统不支持的编码。") }
                    guard !Task.isCancelled, model.viewed?.id == id else { return }
                    player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
                } else {
                    let image = await Thumbnails.shared.image(item, in: catalog, pixels: 3200)
                    guard !Task.isCancelled, model.viewed?.id == id else { return }
                    guard let image else { throw CarryError("系统无法解码此图像。文件内容可能损坏，或编码不受支持。") }
                    photo = image
                }
            } catch {
                guard !Task.isCancelled, model.viewed?.id == id else { return }
                problem = error.localizedDescription
            }
            if let rs = try? await offMain({ try catalog.resources(for: id) }), !Task.isCancelled { companions = rs }
            if let idx = model.media.firstIndex(where: { $0.id == id }), model.media.indices.contains(idx + 1) {
                let next = model.media[idx + 1]
                if !next.isVideo {
                    prefetch = Task {
                        try? await Task.sleep(nanoseconds: 250_000_000)
                        guard !Task.isCancelled else { return }
                        _ = await Thumbnails.shared.image(next, in: catalog, pixels: 3200)
                    }
                }
            }
        }
        .onKeyPress { key in
            switch key.key {
            case .escape: model.viewed = nil
            case .leftArrow, .upArrow: model.advance(-1)
            case .rightArrow, .downArrow: model.advance(1)
            case .space: if let p = player { if p.rate == 0 { p.play() } else { p.pause() } }
            case .return:
                #if os(macOS)
                    NSApp.keyWindow?.toggleFullScreen(nil)
                #else
                    model.showInfo.toggle()
                #endif
            default:
                switch key.characters.lowercased() {
                case "d": model.mark(.pending)
                case "k": model.mark(.keep)
                case "f": model.mark(.favorite)
                case "i": model.showInfo.toggle()
                case "z" where key.modifiers.contains(.command): model.undo()
                default: return .ignored
                }
            }
            return .handled
        }
    }
    var drag: some Gesture {
        DragGesture(minimumDistance: 18).onChanged { v in
            if zoom > 1 {
                pan = CGSize(
                    width: startPan.width + v.translation.width, height: startPan.height + v.translation.height)
            }
        }.onEnded { v in
            if zoom > 1 {
                startPan = pan
                return
            }
            let x = v.translation.width
            let y = v.translation.height
            if abs(x) > abs(y), abs(x) > 46 {
                model.advance(x < 0 ? 1 : -1)
            } else if model.reviewMode && abs(y) > abs(x) * 1.2 && abs(y) > 68 {
                #if os(iOS)
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                #endif
                model.mark(y < 0 ? .pending : .keep)
            }
        }
    }
    var navigation: some View {
        HStack(spacing: 13) {
            Button {
                model.advance(-1)
            } label: {
                Image(systemName: "chevron.left")
            }.accessibilityLabel("上一项")
            Text("\(model.offset+(model.media.firstIndex(where:{$0.id==item.id}) ?? 0)+1) / \(model.total)").font(
                .caption.monospacedDigit()
            ).foregroundStyle(.secondary)
            Button {
                model.advance(1)
            } label: {
                Image(systemName: "chevron.right")
            }.accessibilityLabel("下一项")
        }
    }
    var actions: some View {
        HStack(spacing: 18) {
            Button {
                model.mark(.favorite)
            } label: {
                Label("收藏", systemImage: item.favorite ? "heart.fill" : "heart")
            }.foregroundStyle(item.favorite ? Color.pink : Color.primary)
            Button {
                model.mark(.keep)
            } label: {
                Label("保留", systemImage: "checkmark.circle")
            }.foregroundStyle(item.review == "keep" ? Color.accentColor : Color.primary)
            if item.review == "pending" {
                Button {
                    model.mark(.restore)
                } label: {
                    Label("恢复标记", systemImage: "arrow.uturn.backward.circle")
                }
            } else {
                Button {
                    model.mark(.pending)
                } label: {
                    Label("待删除", systemImage: "tray")
                }
            }
        }.disabled(!model.canEdit)
    }
    var undo: some View {
        Button {
            model.undo()
        } label: {
            Label("撤销", systemImage: "arrow.uturn.backward")
        }.disabled(!model.canEdit)
    }
}
