import SwiftUI

#if canImport(PhotoCore)
    import PhotoCore
#endif
struct TransferView: View {
    @ObservedObject var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @ViewState private var direction = 0
    @ViewState private var target = ""
    @ViewState private var source = ""
    @ViewState private var preview: ImportPreview?
    @ViewState private var apple = [AppleAlbum]()
    @ViewState private var albumID = ""
    @ViewState private var network = false
    @ViewState private var confirm = false
    @ViewState private var loading = false
    @ViewState private var message = ""
    var chosen: AppleAlbum? { apple.first(where: { $0.id == albumID }) }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("方向", selection: $direction) {
                        Text("硬盘 → Apple 相册").tag(0)
                        Text("Apple 相册 → 硬盘").tag(1)
                    }.pickerStyle(.segmented)
                }
                if direction == 0 {
                    Section("硬盘来源") {
                        Text(source.isEmpty ? (model.catalog?.info.libraryName ?? "") : source)
                        if model.selection.folder != nil {
                            Button(source.isEmpty ? "仅迁移当前文件夹" : "迁移整个图库") {
                                source = source.isEmpty ? (model.selection.folder ?? "") : ""
                            }
                        }
                    }
                    Section("Apple 相册目标") { TextField("目标文件夹，例如 T7/旅行", text: $target) }
                    if let p = preview {
                        Section("迁移预览") {
                            LabeledContent("候选媒体", value: "\(p.total)")
                            LabeledContent("已有映射，将复核", value: "\(p.mapped)")
                            LabeledContent("跳过待删除", value: "\(p.skippedPending)")
                            ForEach(p.examples, id: \.id) { row in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(row.relativePath).font(.callout)
                                    Text(row.albums.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } else {
                    Section("Apple 相册来源") {
                        Button(loading ? "正在读取…" : "授权并读取相簿") { readAlbums() }.disabled(loading)
                        if !apple.isEmpty {
                            Picker("文件夹或相簿", selection: $albumID) {
                                ForEach(apple) { a in
                                    Label(a.path, systemImage: a.isFolder ? "folder" : "rectangle.stack").tag(a.id)
                                }
                            }
                        }
                        Toggle("允许从 iCloud 下载原件", isOn: $network)
                    }
                    if let chosen {
                        Section("硬盘目标") {
                            Text((model.catalog?.info.libraryName ?? "") + "/Apple 相册/" + chosen.path).textSelection(
                                .enabled)
                        }
                    }
                }
                if let r = model.report {
                    Section("本次迁移") {
                        Text("已复制 \(r.copied) · 已复用 \(r.reused) · 跳过 \(r.skipped) · 待核对 \(r.issues.count)")
                        ForEach(Array(r.issues.prefix(8).enumerated()), id: \.offset) { v in
                            Text(v.element).font(.caption)
                        }
                        Text("完整报告保存在 .photocarry/exports/migration-report.json").font(.caption).textSelection(.enabled)
                    }
                }
                if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
                if model.migrating {
                    HStack {
                        ProgressView()
                        Text(model.migrationText)
                        Spacer()
                        Button("停止") { model.stopTransfer() }
                    }
                } else {
                    Button(direction == 0 ? "确认导入…" : "确认导出…") { confirm = true }
                        .disabled(
                            !model.canEdit
                                || (direction == 0 ? (preview?.total ?? 0) == 0 || target.isEmpty : chosen == nil))
                }
            }
            .formStyle(.grouped).navigationTitle("Apple 相册迁移")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() }.disabled(model.migrating) }
            }
        }
        #if os(macOS)
            .frame(minWidth: 500, idealWidth: 560, minHeight: 470, idealHeight: 620)
        #endif
        .onAppear {
            source = model.selection.folder ?? ""
            target = [model.catalog?.info.libraryName ?? "", source].filter { !$0.isEmpty }.joined(separator: "/")
        }
        .onChange(of: source) { old, new in
            let name = model.catalog?.info.libraryName ?? ""
            if target == [name, old].filter({ !$0.isEmpty }).joined(separator: "/") {
                target = [name, new].filter { !$0.isEmpty }.joined(separator: "/")
            }
        }
        .task(id: source + "\n" + target) {
            preview = nil
            guard let cat = model.catalog, !target.isEmpty else { return }
            let folder = source
            let to = target
            do {
                let result = try await offMain { try cat.previewImport(folder: folder, target: to, examples: 4) }
                if !Task.isCancelled {
                    preview = result
                    message = ""
                }
            } catch { if !Task.isCancelled { message = error.localizedDescription } }
        }
        .confirmationDialog(direction == 0 ? "复制到 Apple 相册？" : "将原件导出到硬盘？", isPresented: $confirm) {
            Button("开始复制") {
                let f = source
                let to = target
                let c = chosen
                let net = network
                if direction == 0 {
                    model.migrate { cat, p in
                        try await PhotoTransfer.importFolder(f, target: to, catalog: cat, progress: p)
                    }
                } else if let c {
                    model.migrate { cat, p in try await PhotoTransfer.export(c, catalog: cat, network: net, progress: p)
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(direction == 0 ? "将复核已有映射并复制新项目。开启 iCloud 照片时，系统可能上传导入的原件。" : "将创建普通媒体文件。已有同名文件会保留。")
        }
    }
    func readAlbums() {
        loading = true
        message = ""
        Task {
            defer { loading = false }
            do {
                try await PhotoTransfer.authorize()
                let result = try await offMain { PhotoTransfer.albums() }
                apple = result
                albumID = result.first?.id ?? ""
                if result.isEmpty { message = "系统图库中没有可导出的用户相簿。" }
            } catch { message = error.localizedDescription }
        }
    }
}
