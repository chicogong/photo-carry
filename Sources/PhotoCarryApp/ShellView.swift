import SwiftUI
import UniformTypeIdentifiers

#if canImport(PhotoCore)
    import PhotoCore
#endif
#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

private let accent = Color(red: 0.13, green: 0.46, blue: 0.42)
struct ShellView: View {
    @ObservedObject var model: LibraryModel
    @Environment(\.scenePhase) private var phase
    var body: some View {
        ZStack {
            if model.catalog == nil {
                WelcomeView(model: model)
            } else {
                #if os(macOS)
                    NavigationSplitView {
                        SidePanel(model: model).navigationSplitViewColumnWidth(min: 185, ideal: 215, max: 310)
                    } detail: {
                        GalleryView(model: model)
                    }
                #else
                    TabView(selection: $model.mobileTab) {
                        NavigationStack { GalleryView(model: model) }.tag(0).tabItem {
                            Label("图库", systemImage: "photo.on.rectangle")
                        }
                        NavigationStack { SidePanel(model: model) }.tag(1).tabItem {
                            Label("文件夹", systemImage: "folder")
                        }
                        NavigationStack { ReviewPanel(model: model) }.tag(2).tabItem {
                            Label("整理", systemImage: "checklist")
                        }
                    }
                #endif
            }
            if let item = model.viewed, let cat = model.catalog {
                Viewer(model: model, item: item, catalog: cat).transition(.identity).zIndex(2)
            }
        }.tint(accent)
        #if os(macOS)
            .frame(minWidth: 740, minHeight: 490).onReceive(
                NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)
            ) { _ in model.checkConnection() }
            #else
                .onChange(of: phase) { _, p in
                    if p == .active { model.checkConnection(resume: true) }
                    if p == .background {
                        model.pause(remember: false)
                        model.persist(now: true)
                    }
                }
            #endif
        .onOpenURL { url in if url.isFileURL { model.open(url) } }.fileImporter(
                isPresented: $model.openPicker, allowedContentTypes: [.folder]
            ) { result in
                switch result {
                case .success(let url): model.open(url)
                case .failure(let error):
                    if (error as NSError).code != NSUserCancelledError { model.error = error.localizedDescription }
                }
            }.sheet(isPresented: $model.transferSheet) {
                TransferView(model: model).interactiveDismissDisabled(model.migrating)
            }.alert(
                "PhotoCarry", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })
            ) {
                Button("好", role: .cancel) { model.error = nil }
            } message: {
                Text(model.error ?? "")
            }
    }
}
struct BundledPhoto: View {
    let path: String
    var body: some View {
        if let url = Bundle.main.resourceURL?.appendingPathComponent(path) {
            #if os(macOS)
                if let pic = NSImage(contentsOf: url) {
                    Image(nsImage: pic).resizable().aspectRatio(contentMode: .fill)
                }
            #else
                if let pic = UIImage(contentsOfFile: url.path) {
                    Image(uiImage: pic).resizable().aspectRatio(contentMode: .fill)
                }
            #endif
        }
    }
}
struct WelcomeView: View {
    @ObservedObject var model: LibraryModel
    @Environment(\.colorScheme) var scheme
    var titleColor: Color { scheme == .dark ? .white : Color(red: 0.10, green: 0.15, blue: 0.15) }
    var body: some View {
        GeometryReader { geo in
            let narrow = geo.size.width < 680
            ScrollView {
                VStack(alignment: .leading, spacing: narrow ? 28 : 46) {
                    HStack(spacing: 10) {
                        BundledPhoto(path: "Brand.png").frame(width: 33, height: 33).clipShape(
                            RoundedRectangle(cornerRadius: 8))
                        Text("PhotoCarry").font(.system(size: 20, weight: .semibold, design: .rounded)).foregroundStyle(
                            titleColor)
                    }
                    if narrow {
                        art.frame(height: 190)
                        introduction
                    } else {
                        HStack(spacing: 38) {
                            introduction.frame(maxWidth: .infinity, alignment: .leading)
                            art.frame(width: min(geo.size.width * 0.39, 420), height: 310)
                        }
                    }
                    if !model.recents.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("最近图库").font(.headline)
                            ForEach(model.recents.prefix(narrow ? 2 : 3)) { recent in
                                Button {
                                    model.reopen(recent)
                                } label: {
                                    HStack {
                                        Image(systemName: "externaldrive")
                                        Text(recent.name)
                                        Spacer()
                                        Image(systemName: "chevron.right").font(.caption)
                                    }.padding(.vertical, 8)
                                }.buttonStyle(.plain)
                                Divider()
                            }
                        }.frame(maxWidth: 460, alignment: .leading)
                    }
                }.padding(.horizontal, narrow ? 26 : 52).padding(.vertical, narrow ? 30 : 42).frame(
                    maxWidth: 1080, alignment: .leading
                ).frame(maxWidth: .infinity)
            }.background(
                scheme == .dark
                    ? Color(red: 0.10, green: 0.12, blue: 0.12) : Color(red: 0.969, green: 0.965, blue: 0.949))
        }
    }
    var introduction: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("随身硬盘相册").font(.system(size: 40, weight: .semibold)).tracking(-1.6).foregroundStyle(titleColor)
            Text("打开一个硬盘或文件夹，即可浏览里面的照片和视频。收藏和整理进度会随硬盘一起保存。").font(.body).foregroundStyle(.secondary).lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 370, alignment: .leading)
            HStack(spacing: 15) {
                Button {
                    model.openPicker = true
                } label: {
                    Label("打开图库", systemImage: "folder").padding(.horizontal, 9).padding(.vertical, 4)
                }.buttonStyle(.borderedProminent).controlSize(.large)
                Button("浏览示例") { model.startDemo() }.buttonStyle(.borderless)
                if model.opening { ProgressView().controlSize(.small) }
            }.padding(.top, 7).disabled(model.opening)
        }
    }
    var art: some View {
        GeometryReader { g in
            let w = g.size.width
            let h = g.size.height
            ZStack {
                printCard("Samples/海岸/余晖.jpg", w: w * 0.50, h: h * 0.65).rotationEffect(.degrees(9)).position(
                    x: w * 0.71, y: h * 0.42)
                printCard("Samples/山野/山脊晨光.jpg", w: w * 0.64, h: h * 0.77).rotationEffect(.degrees(-7)).position(
                    x: w * 0.41, y: h * 0.52)
            }
        }.accessibilityHidden(true)
    }
    func printCard(_ path: String, w: CGFloat, h: CGFloat) -> some View {
        BundledPhoto(path: path).frame(width: w, height: h).clipped().padding(6).padding(.bottom, 9).background(
            Color.white
        ).shadow(color: .black.opacity(0.20), radius: 9, x: 0, y: 5)
    }
}

struct SidePanel: View {
    @ObservedObject var model: LibraryModel
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "externaldrive.fill").font(.title3).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.catalog?.info.libraryName ?? "").font(.headline).lineLimit(2)
                    Text(model.catalog?.readOnly == true ? "只读图库" : "便携图库").font(.caption).foregroundStyle(.secondary)
                }
            }.padding(.horizontal, 16).padding(.vertical, 14)
            Divider()
            #if os(macOS)
                if let cat = model.catalog {
                    FolderOutline(model: model, catalog: cat, revision: model.revision, selection: model.selection).id(
                        cat.info.libraryId
                    ).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            #else
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Shelf.allCases, id: \.self) { shelf in
                            Button {
                                model.change(shelf)
                                model.mobileTab = 0
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: shelf.symbol).foregroundStyle(accent).frame(width: 20)
                                    Text(shelf.title)
                                    Spacer()
                                }.padding(.vertical, 7).padding(.horizontal, 8).contentShape(Rectangle())
                            }.buttonStyle(.plain).background(
                                model.selection.shelf == shelf && model.selection.folder == nil
                                    ? accent.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 7))
                        }
                        Divider().padding(.vertical, 10)
                        Text("文件夹").font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.bottom, 4)
                        if let cat = model.catalog {
                            FolderList(model: model, cat: cat, parent: "", depth: 0).id(cat.info.libraryId)
                        }
                    }.padding(10)
                }
            #endif
            Divider()

            Menu {
                Button("打开其他图库…") { model.openPicker = true }
                ForEach(model.recents.filter { $0.id != model.catalog?.info.libraryId }) { r in
                    Button(r.name) { model.reopen(r) }
                }
                Divider()
                Button("关闭图库") { model.close() }
            } label: {
                Label("切换图库", systemImage: "externaldrive").frame(maxWidth: .infinity)
            }.disabled(model.migrating).padding(12)
        }
    }
}
#if !os(macOS)
    struct FolderList: View {
        @ObservedObject var model: LibraryModel
        let cat: Catalog
        let parent: String
        let depth: Int
        @ViewState private var paths = [String]()
        @ViewState private var expanded = Set<String>()
        @ViewState private var cap = 60
        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(paths.prefix(cap), id: \.self) { path in
                    HStack(spacing: 4) {
                        Button {
                            if expanded.contains(path) { expanded.remove(path) } else { expanded.insert(path) }
                        } label: {
                            Image(systemName: expanded.contains(path) ? "chevron.down" : "chevron.right").font(
                                .caption2
                            ).frame(width: 44, height: 44).contentShape(Rectangle())
                        }.accessibilityLabel("展开或收起").buttonStyle(.plain)
                        Button {
                            model.change(.all, folder: path)
                            model.mobileTab = 0
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "folder").foregroundStyle(.secondary)
                                Text((path as NSString).lastPathComponent).lineLimit(1)
                                Spacer(minLength: 0)
                            }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }.background(
                        model.selection.folder == path ? accent.opacity(0.13) : .clear,
                        in: RoundedRectangle(cornerRadius: 4))
                    if expanded.contains(path) {
                        FolderList(model: model, cat: cat, parent: path, depth: depth + 1).padding(.leading, 9)
                    }
                }
                if paths.count > cap { Button("更多文件夹") { cap += 60 }.buttonStyle(.borderless) }
                if paths.isEmpty && depth > 0 { Text("无子目录").font(.caption).foregroundStyle(.tertiary) }
            }.task(id: "\(model.revision)-\(cap)") {
                let limit = cap + 1
                if let list = try? await offMain({ try cat.childFolders(of: parent, limit: limit) }), !Task.isCancelled
                {
                    paths = list
                }
            }
        }
    }
#endif
struct ReviewPanel: View {
    @ObservedObject var model: LibraryModel
    var body: some View {
        List {
            Button("从当前位置开始整理") {
                model.mobileTab = 0
                model.reviewMode = true
                if let a = model.media.first(where: { $0.id == model.selectedID }) ?? model.media.first {
                    model.view(a)
                }
            }.disabled(model.media.isEmpty)
            ForEach([Shelf.pending, .kept, .favorites], id: \.self) { s in
                Button {
                    model.change(s)
                    model.mobileTab = 0
                } label: {
                    Label(s.title, systemImage: s.symbol)
                }
            }
            Button("撤销上一次整理") { model.undo() }.disabled(!model.canEdit)
        }.navigationTitle("整理")
    }
}
