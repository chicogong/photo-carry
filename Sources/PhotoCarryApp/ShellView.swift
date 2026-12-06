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

private let accent = Color.accentColor
struct ShellView: View {
    @ObservedObject var model: LibraryModel
    @Environment(\.scenePhase) private var phase
    @ViewState private var dropTarget = false
    var body: some View {
        ZStack {
            if model.catalog == nil {
                if model.opening { ProgressView("正在打开图库…").frame(maxWidth: .infinity, maxHeight: .infinity) }
                else { WelcomeView(model: model) }
            } else {
                #if os(macOS)
                    NavigationSplitView {
                        SidePanel(model: model).navigationSplitViewColumnWidth(min: 180, ideal: 235, max: 380)
                    } detail: {
                        ZStack {
                            GalleryView(model: model).allowsHitTesting(model.viewed == nil).accessibilityHidden(model.viewed != nil)
                            if let item = model.viewed, let cat = model.catalog {
                                Viewer(model: model, item: item, catalog: cat)
                            }
                        }.clipped().navigationTitle(model.viewed?.name ?? model.title)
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
            #if !os(macOS)
                if let item = model.viewed, let cat = model.catalog { Viewer(model: model, item: item, catalog: cat) }
            #endif
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTarget) { providers in
            guard providers.count == 1, let file = providers.first else { return false }
            file.loadObject(ofClass: NSURL.self) { object, _ in
                guard let url = object as? URL else { return }
                Task { @MainActor in _ = model.openDroppedDirectory([url]) }
            }
            return true
        }
        .overlay {
            if dropTarget {
                RoundedRectangle(cornerRadius: 7).strokeBorder(.tint, lineWidth: 2).allowsHitTesting(false)
            }
        }
        #if os(macOS)
            .frame(minWidth: 620, minHeight: 420).onReceive(
                NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)
            ) { _ in model.checkConnection() }
            .onChange(of: phase) { _, value in if value == .active { model.checkConnection() } }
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
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 14) {
                    BundledPhoto(path: "Brand.png").frame(width: 60, height: 60)
                        .clipShape(RoundedRectangle(cornerRadius: 14)).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("PhotoCarry").font(.largeTitle.bold())
                        Text("随身硬盘相册").font(.headline).foregroundStyle(.secondary)
                    }
                }
                Text("选择或拖入一个图库文件夹。").foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    Button { model.openPicker = true } label: { Label("打开图库", systemImage: "folder") }
                        .buttonStyle(.borderedProminent)
                    Button("浏览示例") { model.startDemo() }.buttonStyle(.bordered)
                }.controlSize(.large)
                if !model.recents.isEmpty {
                    Divider()
                    Text("最近图库").font(.headline)
                    VStack(spacing: 2) {
                        ForEach(model.recents) { recent in
                            Button { model.reopen(recent) } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "externaldrive").frame(width: 23)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(recent.name).lineLimit(1)
                                        if let path = recent.path {
                                            Text(path).font(.caption)
                                                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                        }
                                    }
                                    Spacer(minLength: 8)
                                    Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
                                }.padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 46)
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityIdentifier("recent-" + recent.id.uuidString)
                        }
                    }
                }
            }.frame(maxWidth: 510, alignment: .leading).padding(36).frame(maxWidth: .infinity)
        }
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
                            expanded.insert(path)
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
