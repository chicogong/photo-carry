import ImageIO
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

struct ShellView: View {
    @ObservedObject var model: LibraryModel
    @Environment(\.scenePhase) private var phase
    @ViewState private var dropTarget = false
    var body: some View {
        ZStack {
            if model.catalog == nil {
                if model.opening { ProgressView("正在打开图库…").frame(maxWidth: .infinity, maxHeight: .infinity) }
                else {
                    #if os(iOS)
                    NavigationStack {
                        WelcomeView(model: model).toolbar {
                            NavigationLink { PreferencesView(model: model) } label: { Label("设置", systemImage: "gearshape") }
                        }
                    }
                    #else
                    WelcomeView(model: model)
                    #endif
                }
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
                        }.clipped()
                            .navigationTitle(model.viewed?.name ?? model.title)
                            .navigationSubtitle(model.viewed.map { $0.folder.isEmpty ? model.catalog?.info.libraryName ?? "" : $0.folder } ?? model.countLabel)
                    }
                #else
                    TabView(selection: $model.mobileTab) {
                        Tab("图库", systemImage: "photo.on.rectangle", value: 0) {
                            NavigationStack { GalleryView(model: model) }
                        }
                        Tab("文件夹", systemImage: "folder", value: 1) {
                            NavigationStack {
                                if let cat = model.catalog {
                                    PhoneFolders(model: model, cat: cat, parent: "").id(cat.info.libraryId)
                                }
                            }
                        }
                        Tab("整理", systemImage: "checklist", value: 2) {
                            NavigationStack { ReviewPanel(model: model) }
                        }
                    }.accessibilityHidden(model.viewed != nil)
                #endif
            }
        }
        #if os(macOS)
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
            .frame(minWidth: 620, minHeight: 420).onReceive(
                NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)
            ) { _ in model.checkConnection() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in model.flushPosition() }
            .onChange(of: phase) { _, value in if value == .active { model.checkConnection() } }
            #else
                .fullScreenCover(isPresented: Binding(get: { model.viewed != nil }, set: { if !$0 { model.returnToGrid() } })) {
                    NavigationStack { PhoneViewer(model: model) }
                }
                .onChange(of: phase) { _, p in
                    if p == .active { model.checkConnection(resume: true) }
                    if p == .background { model.enterBackground() }
                }
            #endif
        .onOpenURL { url in if url.isFileURL { model.open(url) } }.fileImporter(
                isPresented: $model.openPicker, allowedContentTypes: [.folder]
            ) { result in
                switch result {
                case .success(let url): model.open(url, source: model.pickerSource)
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
struct WelcomeView: View {
    private static let artwork: CGImage? = {
        guard let url = Bundle.main.url(forResource: "Brand", withExtension: "png"),
            let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }()

    @ObservedObject var model: LibraryModel
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 14) {
                    if let artwork = Self.artwork {
                        Image(decorative: artwork, scale: 1).resizable().scaledToFit()
                            .frame(width: 60, height: 60).accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("PhotoCarry").font(.largeTitle.bold())
                        Text("随身硬盘相册").font(.headline).foregroundStyle(.secondary)
                    }
                }
                #if os(macOS)
                Text("选择或拖入一个图库文件夹。").foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    Button { model.openPicker = true } label: { Label("打开图库", systemImage: "folder") }
                        .buttonStyle(.borderedProminent)
                    Button("浏览示例") { model.startDemo() }.buttonStyle(.bordered)
                }.controlSize(.large)
                #else
                Text("在“文件”的“浏览”中选择硬盘或 iCloud 云盘里的图库文件夹。").foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 12) {
                    Button { model.chooseFolder() } label: { Label("打开硬盘或本机文件夹", systemImage: "externaldrive").frame(maxWidth: .infinity) }
                        .buttonStyle(.borderedProminent)
                    Button { model.chooseFolder(.iCloudDrive) } label: { Label("打开 iCloud 云盘文件夹", systemImage: "icloud").frame(maxWidth: .infinity) }
                        .buttonStyle(.bordered)
                    Button("浏览示例") { model.startDemo() }.frame(maxWidth: .infinity)
                }.controlSize(.large)
                #endif
                if !model.recents.isEmpty {
                    Divider()
                    Text("最近图库").font(.headline)
                    VStack(spacing: 2) {
                        ForEach(model.recents) { recent in
                            Button { model.reopen(recent) } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: recent.source == .iCloudDrive ? "icloud" : "externaldrive").frame(width: 23)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(recent.name).lineLimit(1)
                                        #if os(macOS)
                                        if let path = recent.path {
                                            Text(path).font(.caption)
                                                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                        }
                                        #else
                                        Text(recent.source == .iCloudDrive ? "iCloud 云盘" : "文件夹").font(.caption).foregroundStyle(.secondary)
                                        #endif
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

private struct LibraryMenu: View {
    @ObservedObject var model: LibraryModel
    var body: some View {
        Menu {
            #if os(macOS)
            Button("打开其他图库…") { model.chooseFolder() }
            #else
            Button("打开硬盘或本机文件夹") { model.chooseFolder() }
            Button("打开 iCloud 云盘文件夹") { model.chooseFolder(.iCloudDrive) }
            #endif
            ForEach(model.recents.filter { $0.id != model.catalog?.info.libraryId }) { recent in
                Button(recent.name) { model.reopen(recent) }
            }
            Divider()
            Button("关闭图库") { model.close() }
        } label: {
            Label(model.catalog?.info.libraryName ?? "切换图库", systemImage: model.catalog?.source.isCloud == true ? "icloud" : "externaldrive")
        }.accessibilityLabel("切换图库").help("切换图库").disabled(model.migrating)
    }
}

#if os(macOS)
struct SidePanel: View {
    @ObservedObject var model: LibraryModel
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        if let cat = model.catalog {
            FolderOutline(
                model: model, catalog: cat, revision: model.revision, selection: model.selection,
                collections: model.collections, shelfCounts: model.shelfCounts, folderCounts: model.folderCounts,
                openInWindow: { col, folder in
                    let scope = LibraryWindowScope(
                        rootPath: cat.root.path,
                        shelf: .all,
                        folder: col?.kind == .album ? nil : (folder ?? col?.targetPath),
                        album: col?.kind == .album ? col?.targetPath : nil,
                        includeSubfolders: true,
                        title: col?.title ?? folder.map { ($0 as NSString).lastPathComponent } ?? cat.info.libraryName
                    )
                    openWindow(value: scope)
                }
            )
                .id(cat.info.libraryId)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    HStack {
                        LibraryMenu(model: model).menuStyle(.borderlessButton).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        if cat.readOnly { Image(systemName: "lock").accessibilityLabel("只读图库") }
                    }.padding(.horizontal, GalleryLayout.inset).padding(.vertical, 10)
                }
                .navigationTitle("图库")
        }
    }
}
#else
private struct PhoneViewer: View {
    @ObservedObject var model: LibraryModel
    var body: some View {
        if let item = model.viewed, let cat = model.catalog { Viewer(model: model, item: item, catalog: cat) }
    }
}

private struct PhoneFolders: View {
    @ObservedObject var model: LibraryModel
    let cat: Catalog
    let parent: String
    @ViewState private var children = [(path: String, hasChildren: Bool)]()
    @ViewState private var limit = 60

    var body: some View {
        List {
            if parent.isEmpty {
                Section {
                    ForEach(Shelf.allCases, id: \.self) { shelf in
                        Button { model.change(shelf); model.mobileTab = 0 } label: {
                            Label(shelf.title, systemImage: shelf.symbol)
                                .accessibilityHint(shelf == .missing ? Shelf.missingHelp : "")
                        }
                    }
                } header: { Text(cat.info.libraryName) }
            } else {
                Button { show(parent) } label: { Label("查看此文件夹的全部媒体", systemImage: "photo.on.rectangle") }
            }
            Section("文件夹") {
                ForEach(children.prefix(limit), id: \.path) { child in
                    let label = Label((child.path as NSString).lastPathComponent, systemImage: "folder")
                    if child.hasChildren {
                        NavigationLink { PhoneFolders(model: model, cat: cat, parent: child.path) } label: { label }
                    } else {
                        Button { show(child.path) } label: { label.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()) }
                    }
                }
                if children.count > limit { Button("更多文件夹") { limit += 60 } }
            }
        }
        .navigationTitle(parent.isEmpty ? "文件夹" : (parent as NSString).lastPathComponent)
        .toolbar {
            if parent.isEmpty {
                LibraryMenu(model: model)
            }
        }
        .task(id: "\(model.revision)-\(limit)") {
            let size = limit + 1
            do {
                let list = try await offMain { try cat.folderChildren(of: parent, limit: size) }
                if !Task.isCancelled { children = list }
            } catch { if !Task.isCancelled { model.error = error.localizedDescription } }
        }
    }
    private func show(_ path: String) { model.change(.all, folder: path); model.mobileTab = 0 }
}
#endif
struct ReviewPanel: View {
    @ObservedObject var model: LibraryModel
    var body: some View {
        List {
            if model.catalog?.source.isCloud == true { Text("此 iCloud 云盘图库的整理记录保存在这台设备上。").font(.footnote).foregroundStyle(.secondary) }
            Button("从当前位置开始整理") {
                model.mobileTab = 0
                model.reviewMode = true
                if model.bookmark != nil { model.resumeBookmark() }
                else if let a = model.media.first(where: { $0.id == model.selectedID }) ?? model.media.first {
                    model.view(a)
                }
            }.disabled(model.media.isEmpty)
            ForEach([Shelf.pending, .kept, .favorites], id: \.self) { s in
                Button {
                    model.change(s)
                    model.reviewMode = model.canEdit && (s == .pending || s == .kept)
                    model.mobileTab = 0
                } label: {
                    Label(s.title, systemImage: s.symbol)
                }
            }
            Button("撤销上一次整理") { model.undo() }.disabled(!model.canUndo).help(model.undoHelp)
            #if os(iOS)
            NavigationLink { PreferencesView(model: model) } label: { Label("设置", systemImage: "gearshape") }
            #endif
        }.navigationTitle("整理")
    }
}
