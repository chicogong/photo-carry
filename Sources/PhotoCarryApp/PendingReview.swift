#if os(macOS)
import SwiftUI
#if canImport(PhotoCore)
import PhotoCore
#endif

struct PendingReview: View {
    let catalog: Catalog
    @Environment(\.dismiss) private var dismiss
    @ViewState private var groups: [(folder: String, files: [PendingOriginal])]?
    @ViewState private var shortcutRefs = [String: [String]]()
    @ViewState private var problem: String?
    @ViewState private var checking: String?
    @ViewState private var revision = 0

    var body: some View {
        let affectedLinksCount = Set(shortcutRefs.values.flatMap { $0 }).count
        VStack(alignment: .leading, spacing: 12) {
            Text("核对待删除原件").font(.title2.bold())
            Text("按原文件夹核对后，在 Finder 中选中该组文件。按 ⌘Delete 会将选中的原件移到废纸篓。App 内的撤销适用于整理标记。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if affectedLinksCount > 0 {
                Text("提示：本次清单中有 \(shortcutRefs.count) 项原件同时被 \(affectedLinksCount) 个快捷/镜像目录引用；删除原件后，这些目录里指向它的快捷方式会失效。")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if let problem { Text(problem).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
            if let groups, groups.isEmpty {
                ContentUnavailableView("没有待处理的原件", systemImage: "tray")
            } else if let groups {
                List {
                    ForEach(groups, id: \.folder) { group in
                        Section {
                            ForEach(group.files) { file in
                                let refs = shortcutRefs[file.path] ?? []
                                HStack {
                                    Text((file.path as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    if !refs.isEmpty {
                                        Text("\(refs.count) 处快捷引用")
                                            .font(.caption).foregroundStyle(.orange)
                                            .help("引用目录: " + refs.joined(separator: "、"))
                                    }
                                    if file.companion { Text("配对文件").foregroundStyle(.secondary) }
                                    if file.size >= 0 { Text(file.size.formatted(.byteCount(style: .file))).foregroundStyle(.secondary) }
                                }.font(.callout).help(file.path)
                            }
                        } header: {
                            HStack {
                                Label(group.folder.isEmpty ? catalog.info.libraryName : group.folder, systemImage: "folder")
                                    .lineLimit(2).textCase(nil)
                                Spacer()
                                Button("在 Finder 中选中 \(group.files.count) 个原件") { reveal(group.files) }
                                    .buttonStyle(.bordered).disabled(checking != nil)
                            }
                        }
                    }
                }.listStyle(.inset)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                Button("刷新清单") { revision += 1 }.disabled(checking != nil)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(minWidth: 520, idealWidth: 620, minHeight: 360, idealHeight: 480)
        .task(id: revision) {
            do {
                let result = try await offMain {
                    let entries = try catalog.pendingOriginals()
                    let refs = (try? catalog.referencingMap(for: entries.map(\.path))) ?? [:]
                    let sorted = Dictionary(grouping: entries, by: \.folder).sorted { $0.key < $1.key }
                    return (sorted, refs)
                }
                guard !Task.isCancelled else { return }
                shortcutRefs = result.1
                groups = result.0.map { (folder: $0.key, files: $0.value) }
                problem = nil
            } catch { if !Task.isCancelled { groups = []; shortcutRefs = [:]; problem = error.localizedDescription } }
        }
    }

    private func reveal(_ files: [PendingOriginal]) {
        checking = files.first?.folder
        problem = nil
        Task {
            defer { checking = nil }
            do {
                let urls = try await offMain { try catalog.originalURLs(for: files) }
                NSWorkspace.shared.activateFileViewerSelecting(urls)
            } catch { problem = error.localizedDescription }
        }
    }
}
#endif
