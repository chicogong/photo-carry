import SwiftUI
#if canImport(PhotoCore)
import PhotoCore
#endif

struct PreferencesView: View {
    @ObservedObject var model: LibraryModel
    @AppStorage(ViewerDefaults.autoplay) private var autoplay = true
    @AppStorage(ViewerDefaults.resumeVideo) private var resumeVideo = true
    @AppStorage(ViewerDefaults.clickToMark) private var clickToMark = false

    var body: some View {
        Form {
            Section("播放") {
                Toggle("打开视频时自动播放", isOn: $autoplay)
                Toggle("记住这台设备上的播放位置", isOn: $resumeVideo)
            }
            Section {
                Toggle("单击照片标为待删除", isOn: $clickToMark)
            } header: { Text("快速整理") } footer: {
                Text("单击已载入的照片会标记并前进一项。双击可缩放。最近 20 次整理可撤销。")
            }
            if model.catalog != nil {
                Section("图库维护") {
                    Button(model.catalog?.source.isCloud == true ? "重建云端文件目录" : "重新读取全部媒体元数据") {
                        model.startScan(rebuild: true)
                    }.disabled(model.scanning || !model.canEdit)
                    Button("备份索引与整理记录") { model.writeAction("已备份至 backups/") { try $0.backup() } }
                        .disabled(!model.canEdit)
                    if let url = model.lastExport {
                        ShareLink(item: url) { Label("分享或存储导出文件", systemImage: "square.and.arrow.up") }
                            .accessibilityIdentifier("share-export")
                    }
                }
                if !model.ignoredFolders.isEmpty {
                    Section("已忽略文件夹") {
                        ForEach(model.ignoredFolders, id: \.self) { folder in
                            HStack {
                                Text(folder).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Button("恢复扫描") { model.unignoreFolder(folder) }
                                    .disabled(!model.canEdit || model.scanning)
                            }
                        }
                    }
                }
            }
        }.formStyle(.grouped)
        #if os(macOS)
        .frame(width: 440, height: model.catalog == nil ? 282 : 422)
        #else
        .navigationTitle("设置")
        #endif
    }
}
