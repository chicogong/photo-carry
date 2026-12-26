import SwiftUI

#if canImport(PhotoCore)
    import PhotoCore
#endif

// Name the backward-compatible property wrapper explicitly when building with standalone Command Line Tools.
typealias ViewState<Value> = SwiftUI.State<Value>

@main struct PhotoCarryApplication: App {
    @StateObject private var model = LibraryModel(readOnly: CommandLine.arguments.contains("--read-only"))
    var body: some Scene {
        WindowGroup("PhotoCarry") {
            ShellView(model: model)
                #if os(macOS)
                    .task { await model.openLibraryBesideApp(Bundle.main.bundleURL) }
                #endif
        }
            #if os(macOS)
                .defaultSize(width: 1120, height: 740)
                .windowToolbarStyle(.unified)
                .commands {
                    CommandGroup(after: .newItem) {
                        Button("打开图库…") { model.openPicker = true }.keyboardShortcut("o")
                        Button("关闭图库") { model.close() }.disabled(model.catalog == nil || model.migrating)
                    }
                    CommandGroup(replacing: .undoRedo) {
                        Button("撤销整理") { model.undo() }.keyboardShortcut("z").disabled(!model.canUndo)
                    }
                }
            #endif
        #if os(macOS)
        WindowGroup("位置对比", for: LibraryWindowScope.self) { $scope in
            if let scope {
                ComparisonWindowView(scope: scope)
            }
        }
        .defaultSize(width: 920, height: 660)
        .windowToolbarStyle(.unified)
        Settings { PreferencesView(model: model) }
        #endif
    }
}

#if os(macOS)
private struct ComparisonWindowView: View {
    let scope: LibraryWindowScope
    @StateObject private var model = LibraryModel(readOnly: true, isolatedPosition: true)
    var body: some View {
        ShellView(model: model)
            .task(id: scope) {
                var sel = Selection()
                sel.shelf = scope.shelf
                sel.folder = scope.folder
                sel.album = scope.album
                sel.includeSubfolders = scope.includeSubfolders
                model.open(URL(fileURLWithPath: scope.rootPath, isDirectory: true), access: .existingReadOnly, initialSelection: sel)
            }
    }
}
#endif
