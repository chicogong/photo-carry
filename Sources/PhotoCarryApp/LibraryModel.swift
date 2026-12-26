import Foundation
import SwiftUI

#if canImport(PhotoCore)
    import PhotoCore
#endif
#if os(macOS)
    import AppKit
#endif

func offMain<T>(priority: TaskPriority = .userInitiated, _ action: @escaping () throws -> T) async throws -> T {
    let worker = Task.detached(priority: priority) {
        try Task.checkCancellation()
        return try action()
    }
    return try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
}
struct RecentLibrary: Codable, Identifiable {
    let id: UUID
    let name: String
    var bookmark: Data
    var path: String? = nil
    var source: FolderSource? = nil
    var transient: Bool? = nil
}

@MainActor final class LibraryModel: ObservableObject {
    @Published var catalog: Catalog?
    @Published var recents =
        (try? JSONDecoder().decode(
            [RecentLibrary].self, from: UserDefaults.standard.data(forKey: "recentLibraries") ?? Data())) ?? []
    @Published var selection = Selection()
    @Published var media = [Asset]()
    @Published var total = 0
    @Published var offset = 0
    let pageSize = 120
    @Published var density = 150.0
    @Published var viewed: Asset?
    @Published var selectedID: String?
    @Published var multiSelectedCount = 0
    @Published var openPicker = false
    private(set) var pickerSource: FolderSource?
    func chooseFolder(_ source: FolderSource? = nil) {
        pickerSource = source
        openPicker = true
    }
    @Published var transferSheet = false
    @Published var migrating = false
    @Published var migrationText = ""
    @Published var report: TransferReport?
    @Published var error: String?
    @Published var notice = ""
    @Published var lastExport: URL?
    @Published var scanning = false
    @Published var loadingPage = false
    @Published var countReady = false
    @Published var readingMetadata = false
    @Published var paused = false
    @Published var opening = false
    @Published var scanCount = 0
    @Published var revision = 0
    @Published var showInfo = false
    @Published var reviewMode = false
    @Published private(set) var collections = [RelationCollection]()
    @Published private(set) var shelfCounts = [Shelf: Int]()
    @Published private(set) var folderCounts = [String: Int]()
    @Published private(set) var ignoredFolders = [String]()
    @Published private(set) var bookmark: ReviewBookmark?
    @Published private(set) var undoSteps = 0
    @Published private(set) var reviewReceipt: String?
    @Published private(set) var advancingFrom: String?
    @Published private var pendingEdits = 0
    var canUndo: Bool { canEdit && (undoSteps > 0 || pendingEdits > 0) }
    var undoHelp: String { "撤销上一次整理（⌘Z）。当前可撤销 " + String(undoSteps) + " 步，最多 20 步。" }
    @Published var pendingBytes: Int64 = 0
    @Published var mobileTab = 0
    @Published var findText = ""
    private var scanTask: Task<Void, Never>?
    private var browseTask: Task<Void, Never>?
    private var reviewTask: Task<Void, Never>?
    private var transferTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    @Published private(set) var checkingLinks = false
    private var linkTask: Task<Void, Never>?
    private var scopeTask: Task<Void, Never>?
    private var metaTask: Task<Void, Never>?
    private var openingToken = UUID()
    private var queryToken = UUID()
    private var fetching = false
    private var refreshAfterFetch = false
    private var scanToken = UUID()
    private var inBackground = false
    private var resumeAfterCancellation = false
    private var queuedChanges = Set<String>()
    private var rescanAll = false
    private var savedLocations = [String: LocationPrefs]()
    private let locationWriter = DispatchQueue(label: "app.photocarry.browse-position", qos: .utility)
    private var loadedLocation: String?
    private func localPositionKey(_ cat: Catalog, _ scope: String) -> String {
        "position." + cat.info.libraryId.uuidString + "." + scope
    }
    private var locationKey: String { "scope." + (catalog?.info.libraryId.uuidString ?? "") }
    private var pauseKey: String { "paused." + (catalog?.info.libraryId.uuidString ?? "") }
    struct ScrollRequest: Equatable {
        let id: String
        var revealOnly = false
        let token = UUID()
    }
    @Published private(set) var scrollRequest: ScrollRequest?
    private var displayedScope: Selection?
    private var displayedOffset = -1
    private var pendingAnchor: String?
    var topVisibleID: String?
    #if os(macOS)
        private var watcher: VolumeWatch?
        private var watchTask: Task<Void, Never>?
        private var checkedNeighbor = false

        func openLibraryBesideApp(_ bundle: URL) async {
            guard !checkedNeighbor, !opening, catalog == nil else { return }
            let token = openingToken
            let root = bundle.deletingLastPathComponent()
            let info = try? await offMain { try Catalog.libraryInfo(at: root) }
            guard !Task.isCancelled, !checkedNeighbor, openingToken == token, !opening, catalog == nil else { return }
            checkedNeighbor = true
            if let info { open(root, expectedID: info.libraryId) }
        }
    #endif
    var canEdit: Bool { catalog != nil && catalog?.readOnly == false && !migrating }
    var title: String {
        selection.album.map { ($0 as NSString).lastPathComponent }
            ?? selection.folder.map { ($0 as NSString).lastPathComponent }
            ?? selection.shelf.title
    }

    var countLabel: String {
        guard countReady, !checkingLinks || total > 0 else { return "正在读取…" }
        var text = "\(total.formatted()) 个项目"
        if selection.folder?.isEmpty == false && !selection.includeSubfolders { text += " · 仅本层" }
        if selection.shelf == .pending {
            text += " · " + ByteCountFormatter.string(fromByteCount: pendingBytes, countStyle: .file)
        }
        return checkingLinks ? text + " · 正在读取" : text
    }

    private let readOnlySession: Bool
    private let isolatedPosition: Bool
    init(readOnly: Bool = false, isolatedPosition: Bool = false) {
        readOnlySession = readOnly
        self.isolatedPosition = isolatedPosition
    }

    func open(_ url: URL, access requested: Catalog.Access = .openOrCreate, expectedID: UUID? = nil,
        source: FolderSource? = nil, replacingRecentID: UUID? = nil, initialSelection: Selection? = nil) {
        guard !migrating else { return }
        let access: Catalog.Access = readOnlySession ? .existingReadOnly
            : (expectedID != nil && requested == .openOrCreate ? .existing : requested)
        close()
        let token = UUID()
        openingToken = token
        opening = true
        let edits = reviewTask
        Task {
            await edits?.value
            do {
                let (cat, work, steps) = try await offMain {
                    if let expectedID { try Catalog.verifyLocation(url, id: expectedID, source: source ?? .portable) }
                    let cat = try Catalog.openSelected(url, access: access, source: source)
                    if let expectedID, cat.info.libraryId != expectedID { throw CarryError("硬盘已更换，请重新选择图库。") }
                    return (cat, try cat.startupWork(), try cat.undoCount())
                }
                guard openingToken == token else { return }
                catalog = cat
                undoSteps = steps
                opening = false
                #if os(macOS)
                    if !cat.readOnly || cat.transient {
                        let changed: @Sendable ([String]?) -> Void = { [weak self] folders in
                            Task { @MainActor in
                                if self?.catalog === cat { self?.changedOnDisk(folders: folders) }
                            }
                        }
                        watchTask = Task {
                            let watcher = try? await offMain(priority: .utility) {
                                VolumeWatch(url: cat.root, libraryID: cat.info.libraryId, changed: changed)
                            }
                            if !Task.isCancelled, catalog === cat { self.watcher = watcher }
                        }
                    }
                #endif
                if access != .existingReadOnly && !isolatedPosition { Task { await remember(url, cat: cat, replacing: replacingRecentID) } }
                guard catalog === cat else { return }
                if let initialSelection {
                    change(initialSelection.shelf, folder: initialSelection.folder, album: initialSelection.album, includeSubfolders: initialSelection.includeSubfolders)
                } else {
                    let stored = UserDefaults.standard.string(forKey: locationKey) ?? "all|"
                    let parts = stored.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                    let savedShelf = parts.first.flatMap(Shelf.init(rawValue:)) ?? .all
                    let savedFolder = parts.count >= 2 && !parts[1].isEmpty ? parts[1] : nil
                    let savedAlbum = parts.dropFirst(2).first { $0.hasPrefix("album:") }.map { String($0.dropFirst(6)) }
                    let savedDirect = parts.dropFirst(2).contains("direct")
                    change(savedShelf, folder: savedFolder, album: savedAlbum, includeSubfolders: !savedDirect)
                }
                paused = !isolatedPosition && UserDefaults.standard.bool(forKey: pauseKey) && work != .none
                refreshSidebarMeta(in: cat, inspectChanges: work == .none && !paused && !isolatedPosition)
                if !paused, !isolatedPosition, work != .none { startScan(metadataOnly: work == .metadata) }
                if work == .none, !cat.readOnly { checkFolderOnReturn() }
            } catch {
                if openingToken == token {
                    opening = false
                    self.error = error.localizedDescription
                }
            }
        }
    }
    private func remember(_ url: URL, cat: Catalog, replacing oldID: UUID?) async {
        guard catalog === cat else { return }
        #if os(macOS)
            let options: URL.BookmarkCreationOptions = [.withSecurityScope]
        #else
            let options: URL.BookmarkCreationOptions = [.minimalBookmark]
        #endif
        let old = recents.first { $0.id == cat.info.libraryId || $0.id == oldID }
        recents.removeAll { $0.id == cat.info.libraryId || $0.id == oldID }
        recents.insert(RecentLibrary(id: cat.info.libraryId, name: cat.info.libraryName, bookmark: old?.bookmark ?? Data(),
            path: url.path, source: cat.source, transient: cat.transient), at: 0)
        recents = Array(recents.prefix(12))
        saveRecents()
        let data = try? await offMain(priority: .utility) {
            if let scoped = try? url.bookmarkData(options: options, includingResourceValuesForKeys: nil, relativeTo: nil) { return scoped }
            return try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        }
        if let data, catalog === cat, let index = recents.firstIndex(where: { $0.id == cat.info.libraryId }) {
            recents[index].bookmark = data
            saveRecents()
        }
    }
    private func saveRecents() {
        UserDefaults.standard.set(try? JSONEncoder().encode(recents), forKey: "recentLibraries")
    }
    func reopen(_ recent: RecentLibrary) {
        guard !migrating else { return }
        let token = UUID()
        openingToken = token
        opening = true
        Task {
            do {
                let (url, id) = try await offMain {
                    #if os(macOS)
                    let options: [URL.BookmarkResolutionOptions] = [[.withSecurityScope, .withoutUI, .withoutMounting], [.withoutUI, .withoutMounting]]
                    #else
                    let options: [URL.BookmarkResolutionOptions] = [[.withoutUI]]
                    #endif
                    var stale = false
                    for option in options where !recent.bookmark.isEmpty {
                        guard let url = try? URL(resolvingBookmarkData: recent.bookmark, options: option,
                            relativeTo: nil, bookmarkDataIsStale: &stale) else { continue }
                        if (try? Catalog.verifyLocation(url, id: recent.id, source: recent.source ?? .portable)) != nil {
                            return (url, recent.id)
                        }
                        // Older releases saved a random ID for a memory-only catalog. Only a resolved
                        // bookmark to the original read-only folder may upgrade that record.
                        if recent.transient == nil, !stale, recent.source != .iCloudDrive,
                            let id = try? Catalog.unindexedReadOnlyID(at: url) { return (url, id) }
                    }
                    if let path = recent.path {
                        let url = URL(fileURLWithPath: path, isDirectory: true)
                        try Catalog.verifyLocation(url, id: recent.id, source: recent.source ?? .portable)
                        return (url, recent.id)
                    }
                    throw CarryError("请接入「\(recent.name)」所在的硬盘，或从“打开图库”重新选择原目录。")
                }
                guard openingToken == token else { return }
                open(url, expectedID: id, source: recent.source, replacingRecentID: recent.id)
            } catch {
                if openingToken == token { opening = false; self.error = error.localizedDescription }
            }
        }
    }
    /// A drop uses the same opening and permission path as the system folder picker.
    func openDroppedDirectory(_ urls: [URL]) -> Bool {
        guard !migrating, urls.count == 1, let url = urls.first, url.isFileURL,
            (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return false }
        open(url)
        return true
    }
    #if os(macOS)
    func showFolder(_ path: String?) {
        guard let cat = catalog else { return }
        Task {
            do {
                let url = try await offMain { try cat.folderURL(path ?? "") }
                if catalog === cat { NSWorkspace.shared.open(url) }
            } catch { if catalog === cat { self.error = error.localizedDescription } }
        }
    }
    func showReviewFolder(_ shelf: Shelf) {
        guard let cat = catalog else { return }
        let previous = reviewTask
        Task {
            do {
                await previous?.value
                let url = try await offMain { try cat.reviewFolder(shelf) }
                if catalog === cat { NSWorkspace.shared.open(url) }
            } catch { if catalog === cat { self.error = error.localizedDescription } }
        }
    }
    #endif
    func startDemo() {
        guard !opening else { return }
        opening = true
        Task {
            do {
                let url = try await offMain { try DemoLibrary.prepare() }
                opening = false
                open(url)
            } catch {
                opening = false
                self.error = error.localizedDescription
            }
        }
    }
    func close() {
        guard !migrating else { return }
        persist(now: true)
        openingToken = UUID()
        scanToken = UUID()
        queryToken = UUID()
        scanTask?.cancel()
        browseTask?.cancel()
        linkTask?.cancel()
        metaTask?.cancel()
        checkingLinks = false
        scopeTask?.cancel()
        #if os(macOS)
            watchTask?.cancel()
            watcher = nil
        #endif
        scopedReset()
        catalog = nil
        collections = []
        shelfCounts = [:]
        folderCounts = [:]
        ignoredFolders = []
        selection = Selection()
        media = []
        total = 0
        offset = 0
        viewed = nil
        selectedID = nil
        opening = false
        scanning = false
        scanCount = 0
        notice = ""
        queuedChanges.removeAll()
        rescanAll = false
        savedLocations.removeAll()
        undoSteps = 0
        pendingEdits = 0
        readingMetadata = false
        paused = false
        loadingPage = false
        fetching = false
        refreshAfterFetch = false
        countReady = false
        lastExport = nil
        mobileTab = 0
        resumeAfterCancellation = false
    }
    private func scopedReset() {
        reviewReceipt = nil
        advancingFrom = nil
        loadedLocation = nil
        bookmark = nil
        topVisibleID = nil
        scrollRequest = nil
        pendingAnchor = nil
        displayedScope = nil
        findText = ""
        reviewMode = false
        showInfo = false
    }
    func enterBackground() {
        inBackground = true
        resumeAfterCancellation = false
        pause(remember: false)
        persist(now: true)
    }
    func checkConnection(resume: Bool = false) {
        if resume { inBackground = false }
        guard let cat = catalog else { return }
        Task {
            do {
                try await offMain { try cat.checkConnection() }
                if resume, catalog === cat, !inBackground, !paused {
                    if scanning {
                        resumeAfterCancellation = scanTask?.isCancelled == true
                        return
                    }
                    let work = try await offMain { try cat.startupWork() }
                    guard catalog === cat else { return }
                    if work != .none {
                        startScan(metadataOnly: work == .metadata)
                    } else {
                        checkFolderOnReturn()
                        refreshSidebarMeta(in: cat, inspectChanges: true)
                    }
                }
            } catch {
                guard catalog === cat else { return }
                close()
                self.error = cat.source.isCloud ? "暂时无法访问 iCloud 云盘。请在“文件”中检查连接，然后重新打开图库。" : "图库连接已中断。重新接入硬盘后，可以从最近图库继续。"
            }
        }
    }
    private func checkFolderOnReturn() {
        guard let cat = catalog, !cat.readOnly, !scanning, !paused else { return }
        let folder = selection.folder ?? ""
        Task {
            if let changed = try? await offMain({ try cat.folderChangedSinceScan(folder) }), changed, catalog === cat {
                changedOnDisk(folders: [folder])
            }
        }
    }
    func changedOnDisk(folders: [String]?) {
        guard let cat = catalog else { return }
        if cat.readOnly && !cat.transient {
            checkConnection()
            return
        }
        if let folders { queuedChanges.formUnion(folders) } else { rescanAll = true }
        runQueuedChanges()
    }
    private func runQueuedChanges() {
        guard !inBackground, !scanning, !migrating, !paused, rescanAll || !queuedChanges.isEmpty else { return }
        let paths = queuedChanges
        queuedChanges.removeAll()
        let full = rescanAll
        rescanAll = false
        startScan(folders: full ? [] : Array(paths), changedOnly: !full)
    }
    func startScan(rebuild: Bool = false, folders: [String] = [], metadataOnly: Bool = false, changedOnly: Bool = false)
    {
        guard !inBackground, let cat = catalog, !scanning, !migrating, !cat.readOnly || cat.transient else { return }
        let resuming = paused && !rebuild && folders.isEmpty
        paused = false
        UserDefaults.standard.removeObject(forKey: pauseKey)
        scanning = true
        readingMetadata = metadataOnly
        notice = ""
        scanCount = 0
        let token = UUID()
        scanToken = token
        scanTask = Task {
            let worker = Task.detached(priority: .utility) {
                var lastPaint = Date.distantPast
                var foldersChanged = false
                var lastTree = Date.distantPast
                var lastPhase = false
                func publish(_ p: ScanProgress) {
                    foldersChanged = foldersChanged || p.directoriesChanged
                    let now = Date()
                    let endOfInventory = p.folder.isEmpty && p.directoriesChanged && p.scanned > 0
                    guard
                        p.finished || endOfInventory || lastPhase != p.readingMetadata
                            || now.timeIntervalSince(lastPaint) >= 1
                    else { return }
                    lastPaint = now
                    lastPhase = p.readingMetadata
                    let tree = p.finished || endOfInventory || (foldersChanged && now.timeIntervalSince(lastTree) >= 3)
                    if tree {
                        lastTree = now
                        foldersChanged = false
                    }
                    Task { @MainActor [weak self] in
                        guard let self, self.scanToken == token, self.catalog === cat else { return }
                        self.scanCount = p.scanned
                        self.readingMetadata = p.readingMetadata
                        if tree { self.revision += 1 }
                        if p.finished {
                            self.notice = p.warnings > 0 ? "有 " + String(p.warnings) + " 个目录未完整读取，可再次刷新" : "索引已更新"
                        }
                        if self.viewed == nil {
                            if p.finished || endOfInventory {
                                if self.fetching || self.loadingPage {
                                    self.refreshAfterFetch = true
                                } else {
                                    self.reload()
                                }
                            } else if !self.fetching, !self.loadingPage, self.media.isEmpty,
                                self.selection.shelf == .all, !p.readingMetadata
                            {
                                self.reload()
                            }
                        }
                    }
                }
                let metadata = metadataOnly || (resuming && (try? cat.startupWork()) == .metadata)
                if metadata {
                    try cat.finishMetadata(cancelled: { Task.isCancelled }) { folder in
                        publish(
                            ScanProgress(
                                scanned: 0, folder: folder, finished: false, warnings: 0, readingMetadata: true))
                    }
                    publish(ScanProgress(scanned: 0, folder: "", finished: true, warnings: 0, readingMetadata: true))
                } else {
                    try cat.scan(
                        rebuild: rebuild, folders: folders, changedOnly: changedOnly, cancelled: { Task.isCancelled },
                        progress: publish)
                }
            }
            do {
                try await withTaskCancellationHandler(
                    operation: { try await worker.value }, onCancel: { worker.cancel() })
            } catch is CancellationError { if scanToken == token { notice = "已保存扫描进度" } } catch {
                if scanToken == token {
                    notice = error.localizedDescription
                    checkConnection()
                }
            }
            guard scanToken == token else { return }
            scanning = false
            readingMetadata = false
            refreshSidebarMeta(in: cat, inspectChanges: false)
            if resumeAfterCancellation, !inBackground {
                resumeAfterCancellation = false
                checkConnection(resume: true)
            } else if !inBackground {
                if !paused, let folder = selection.folder { loadFolderLinks(folder, in: cat) }
                runQueuedChanges()
            }
        }
    }
    func pause(remember: Bool = true) {
        guard scanning else { return }
        if remember {
            resumeAfterCancellation = false
            paused = true
            UserDefaults.standard.set(true, forKey: pauseKey)
        }
        scanTask?.cancel()
    }
    func refreshSidebarMeta(in cat: Catalog, inspectChanges: Bool = false) {
        metaTask?.cancel()
        metaTask = Task {
            let initial = try? await offMain(priority: .utility) {
                (try cat.shelfCounts(), try cat.collections(), try cat.folderCounts(), try cat.ignoredFolders())
            }
            guard !Task.isCancelled, catalog === cat else { return }
            if let (counts, cols, fCounts, ignored) = initial {
                shelfCounts = counts
                collections = cols
                folderCounts = fCounts
                ignoredFolders = ignored
            }
            if inspectChanges && !cat.readOnly && !scanning && !paused {
                let changed = (try? await offMain(priority: .utility) { try cat.changedFoldersSinceLastScan() }) ?? []
                guard !Task.isCancelled, catalog === cat else { return }
                if !changed.isEmpty {
                    changedOnDisk(folders: changed)
                    return
                }
            }
            if !cat.source.isCloud && !cat.readOnly {
                let prepChanged = (try? await offMain(priority: .utility) { try cat.prepareShortcutCollections() }) ?? false
                guard !Task.isCancelled, catalog === cat else { return }
                if prepChanged || initial?.1.isEmpty == true {
                    let refreshed = try? await offMain(priority: .utility) { (try cat.collections(), try cat.folderCounts()) }
                    guard !Task.isCancelled, catalog === cat, let (cols, fCounts) = refreshed else { return }
                    var bumped = false
                    if collections != cols {
                        collections = cols
                        bumped = true
                    }
                    if folderCounts != fCounts {
                        folderCounts = fCounts
                        bumped = true
                    }
                    if bumped { revision += 1 }
                }
            }
        }
    }
    func refreshShelfCounts() {
        guard let cat = catalog else { return }
        Task {
            guard let counts = try? await offMain(priority: .utility, { (try cat.shelfCounts(), try cat.folderCounts()) }),
                catalog === cat else { return }
            shelfCounts = counts.0
            folderCounts = counts.1
        }
    }
    func refreshFolder(_ folder: String) {
        guard let cat = catalog, !cat.readOnly else { return }
        changedOnDisk(folders: [folder])
    }
    func ignoreFolder(_ folder: String) {
        guard let cat = catalog, canEdit else { return }
        let wasScanning = scanning
        if wasScanning { pause(remember: false) }
        let scan = scanTask
        let review = reviewTask
        Task {
            await scan?.value
            await review?.value
            do {
                try await offMain { try cat.ignoreFolder(folder) }
                guard catalog === cat else { return }
                notice = "已从索引忽略：\(folder)"
                if let cur = selection.folder, cur == folder || cur.hasPrefix(folder + "/") {
                    change(.all)
                } else {
                    reload()
                }
                refreshSidebarMeta(in: cat, inspectChanges: false)
                revision += 1
                if wasScanning { checkConnection(resume: true) }
            } catch {
                if catalog === cat {
                    self.error = error.localizedDescription
                    if wasScanning { checkConnection(resume: true) }
                }
            }
        }
    }
    func unignoreFolder(_ folder: String) {
        guard let cat = catalog, canEdit else { return }
        let wasScanning = scanning
        if wasScanning { pause(remember: false) }
        let scan = scanTask
        let review = reviewTask
        Task {
            await scan?.value
            await review?.value
            do {
                try await offMain { try cat.unignoreFolder(folder) }
                guard catalog === cat else { return }
                ignoredFolders.removeAll { $0 == folder }
                notice = "已恢复扫描：\(folder)"
                if scanning || migrating {
                    changedOnDisk(folders: [folder])
                } else {
                    startScan(folders: [folder], changedOnly: true)
                }
            } catch {
                if catalog === cat {
                    self.error = error.localizedDescription
                    if wasScanning { checkConnection(resume: true) }
                }
            }
        }
    }
    @discardableResult func purgeMissingEntries(in folder: String? = nil) async -> Int {
        guard let cat = catalog, canEdit else { return 0 }
        let wasScanning = scanning
        if wasScanning { pause(remember: false) }
        await scanTask?.value
        await reviewTask?.value
        do {
            let removed = try await offMain { try cat.purgeMissingEntries(in: folder) }
            guard catalog === cat else { return removed }
            notice = "已清理 \(removed.formatted()) 条缺失索引记录"
            refreshShelfCounts()
            reload()
            if wasScanning { checkConnection(resume: true) }
            return removed
        } catch {
            if catalog === cat {
                self.error = error.localizedDescription
                if wasScanning { checkConnection(resume: true) }
            }
            return 0
        }
    }
    func toggleIncludeSubfolders() {
        guard selection.folder?.isEmpty == false else { return }
        selection.includeSubfolders.toggle()
        if !isolatedPosition { UserDefaults.standard.set(selection.key, forKey: locationKey) }
        offset = 0
        viewed = nil
        selectedID = nil
        reload()
        persist()
    }
    func change(_ shelf: Shelf, folder: String? = nil, album: String? = nil, includeSubfolders: Bool = true, reveal id: String? = nil) {
        if !media.isEmpty { persist(now: true) }
        linkTask?.cancel()
        checkingLinks = false
        scopeTask?.cancel()
        browseTask?.cancel()
        queryToken = UUID()
        var next = Selection()
        next.shelf = shelf
        next.folder = folder
        next.album = album
        next.includeSubfolders = includeSubfolders
        selection = next
        viewed = nil
        selectedID = nil
        multiSelectedCount = 0
        offset = 0
        media = []
        total = 0
        countReady = false
        scopedReset()
        guard let cat = catalog else { return }
        loadingPage = true
        let key = next.key
        if !isolatedPosition { UserDefaults.standard.set(key, forKey: locationKey) }
        let cached = savedLocations[key]
        scopeTask = Task {
            let prefs: LocationPrefs
            if let cached {
                prefs = cached
            } else if isolatedPosition {
                prefs = LocationPrefs()
            } else if cat.readOnly, let data = UserDefaults.standard.data(forKey: localPositionKey(cat, key)),
                let local = try? JSONDecoder().decode(LocationPrefs.self, from: data) {
                prefs = local
            } else {
                let writer = locationWriter
                prefs = (try? await offMain { try writer.sync { try cat.preferences(key) } }) ?? LocationPrefs()
            }
            guard !Task.isCancelled, catalog === cat, selection.key == key else { return }
            loadedLocation = key
            bookmark = prefs.bookmark
            savedLocations[key] = prefs
            offset = prefs.offset
            selectedID = prefs.anchor
            pendingAnchor = prefs.firstVisible ?? prefs.anchor
            topVisibleID = pendingAnchor
            selection.order = prefs.order
            density = prefs.density
            if let id { openPosition(prefs.offset, id: id, scope: selection, cat: cat) } else { reload() }
            if let folder {
                loadFolderLinks(folder, in: cat)
                if scanning {
                    Task.detached(priority: .utility) { try? cat.prioritize(folder: folder) }
                } else {
                    checkFolderOnReturn()
                }
            }
        }
    }
    private func loadFolderLinks(_ folder: String, in cat: Catalog) {
        linkTask?.cancel()
        guard !cat.source.isCloud else { checkingLinks = false; return }
        checkingLinks = true
        linkTask = Task {
            do {
                while loadingPage { try await Task.sleep(for: .milliseconds(15)) }
                if !media.isEmpty { try await Task.sleep(for: .milliseconds(250)) }
                let changed = try await offMain(priority: .utility) {
                    var last = Date.distantPast
                    return try cat.prepareFolderLinks(folder) {
                        if Date().timeIntervalSince(last) > 0.45 {
                            last = Date()
                            Task { @MainActor in
                                if self.catalog === cat, self.selection.folder == folder, self.media.isEmpty { self.reload() }
                            }
                        }
                    }
                }
                guard !Task.isCancelled, catalog === cat, selection.folder == folder else { return }
                checkingLinks = false
                if changed { reload() }
            } catch is CancellationError {} catch {
                if !Task.isCancelled, catalog === cat, selection.folder == folder { checkingLinks = false; notice = error.localizedDescription }
            }
        }
    }
    func search(_ text: String) {
        guard selection.search != text else { return }
        viewed = nil
        advancingFrom = nil
        reviewReceipt = nil
        selection.search = text
        offset = 0
        reload(delay: true)
    }
    private func display(_ page: [Asset], scope: Selection, offset: Int) {
        if media != page {
            media = page
            multiSelectedCount = 0
        }
        guard let first = page.first, displayedScope != scope || displayedOffset != offset else { return }
        displayedScope = scope
        displayedOffset = offset
        let id =
            pendingAnchor.flatMap { anchor in page.contains(where: { $0.id == anchor }) ? anchor : nil } ?? first.id
        pendingAnchor = nil
        topVisibleID = id
        scrollRequest = ScrollRequest(id: id)
    }
    func reload(delay: Bool = false) {
        guard let cat = catalog else { return }
        if advancingFrom != nil {
            refreshAfterFetch = true
            return
        }
        browseTask?.cancel()
        let token = UUID()
        queryToken = token
        let s = selection
        let requested = offset
        let limit = pageSize
        loadingPage = true
        fetching = true
        browseTask = Task {
            defer {
                if queryToken == token {
                    fetching = false
                    if refreshAfterFetch {
                        refreshAfterFetch = false
                        reload()
                    }
                }
            }
            if delay { try? await Task.sleep(nanoseconds: 200_000_000) }
            guard !Task.isCancelled else { return }
            do {
                var page = try await offMain { try cat.page(s, offset: requested, limit: limit) }
                guard queryToken == token, catalog === cat else { return }
                display(page, scope: s, offset: requested)
                loadingPage = false
                let (count, bytes) = try await offMain {
                    (try cat.count(s), s.shelf == .pending ? try cat.pendingTotals().bytes : 0)
                }
                guard queryToken == token, catalog === cat else { return }
                if page.isEmpty && requested > 0 {
                    let off = max(0, (count - 1) / limit) * limit
                    page = try await offMain { try cat.page(s, offset: off, limit: limit) }
                    guard queryToken == token else { return }
                    offset = off
                    display(page, scope: s, offset: off)
                }
                total = count
                countReady = true
                pendingBytes = bytes
            } catch is CancellationError {} catch {
                if queryToken == token {
                    loadingPage = false
                    self.error = error.localizedDescription
                }
            }
        }
    }
    func go(_ direction: Int) {
        let next = offset + pageSize * direction
        guard next >= 0, next < total else { return }
        offset = next
        selectedID = nil
        reload()
        persist()
    }
    func view(_ asset: Asset) {
        if advancingFrom != nil { advancingFrom = nil }
        viewed = asset
        selectedID = asset.id
        if let i = media.firstIndex(where: { $0.id == asset.id }) {
            bookmark = ReviewBookmark(item: asset, index: offset + i, scope: selection)
        }
        persist()
    }
    func returnToGrid() {
        guard let viewed else { return }
        self.viewed = nil
        advancingFrom = nil
        selectedID = viewed.id
        scrollRequest = ScrollRequest(id: viewed.id, revealOnly: true)
        persist()
        if catalog?.source.isCloud == true { reload() }
    }

    func resumeBookmark() {
        guard let cat = catalog, let bookmark else { return }
        selection.search = bookmark.search
        selection.month = bookmark.month
        findText = selection.search
        openPosition(bookmark.index, id: bookmark.id, scope: selection, cat: cat)
    }

    private func openPosition(_ index: Int, id: String? = nil, scope: Selection, cat: Catalog) {
        let startingItem = viewed?.id
        browseTask?.cancel()
        let token = UUID()
        queryToken = token
        let limit = pageSize
        loadingPage = true
        browseTask = Task {
            defer {
                if queryToken == token {
                    loadingPage = false
                    fetching = false
                    if advancingFrom == startingItem && advancingFrom != nil { advancingFrom = nil }
                    if refreshAfterFetch { refreshAfterFetch = false; reload() }
                }
            }
            do {
                let (page, start, i, count) = try await offMain {
                    let count = try cat.count(scope)
                    let hint = max(0, index) / limit * limit
                    let rank = try id.flatMap { try cat.position(id: $0, in: scope, nearPageAt: hint, pageSize: limit) }
                    let i = max(0, min(rank ?? index, count - 1))
                    let start = i / limit * limit
                    return (try cat.page(scope, offset: start, limit: limit), start, i - start, count)
                }
                guard catalog === cat, queryToken == token, selection == scope, viewed?.id == startingItem else { return }
                offset = start
                total = count
                countReady = true
                display(page, scope: scope, offset: start)
                if page.indices.contains(i) { view(page[i]) }
                else { viewed = nil; bookmark = nil; persist(now: true) }
            } catch { if queryToken == token { self.error = error.localizedDescription } }
        }
    }

    func advance(_ step: Int) {
        guard advancingFrom == nil, let cat = catalog, let current = viewed,
              let i = media.firstIndex(where: { $0.id == current.id }) else { return }
        let target = i + step
        if media.indices.contains(target) { view(media[target]) }
        else if (0..<total).contains(offset + target) {
            openPosition(offset + target, scope: selection, cat: cat)
        }
    }
    func mark(_ action: ReviewAction) {
        guard let cat = catalog, canEdit, advancingFrom == nil, var item = viewed, !item.missing, let i = media.firstIndex(where: { $0.id == item.id })
        else { return }
        switch action {
        case .favorite: item.favorite.toggle()
        case .pending: item.review = "pending"
        case .keep: item.review = "keep"
        case .restore: item.review = ""
        }
        let before = item.id
        let previous = reviewTask
        browseTask?.cancel()
        queryToken = UUID()
        fetching = false
        loadingPage = false
        let scope = selection
        let rank = offset + i
        let hasFollowing = rank + 1 < total || (!countReady && media.count == pageSize)
        let next = media.indices.contains(i + 1) ? media[i + 1] : nil
        let leaves =
            (selection.shelf == .pending && item.review != "pending")
            || (selection.shelf == .kept && item.review != "keep") || (selection.shelf == .favorites && !item.favorite)
        if leaves {
            media.remove(at: i)
            total = max(0, total - 1)
        } else {
            media[i] = item
        }
        if action == .favorite && !leaves {
            view(item)
        } else if let next {
            view(next)
        } else if hasFollowing {
            // Keep the preview presented while the write and next-page lookup finish.
            advancingFrom = item.id
            viewed = item
        } else {
            bookmark = ReviewBookmark(item: item, index: rank, scope: scope, completed: true)
            viewed = nil
            selectedID = item.id
            notice = "已整理到最后一项"
            persist(now: true)
        }
        let summary: String
        switch action {
        case .pending: summary = "已加入待删除"
        case .keep: summary = "已保留"
        case .restore: summary = "已移出待删除"
        case .favorite: summary = item.favorite ? "已收藏" : "已取消收藏"
        }
        reviewReceipt = summary + " · " + item.name
        let crossPage = advancingFrom == before
        pendingEdits += 1
        reviewTask = Task {
            await previous?.value
            defer { if catalog === cat { pendingEdits -= 1 } }
            do {
                let count = try await offMain { try cat.mark(before, action); return try cat.undoCount() }
                guard catalog === cat else { return }
                undoSteps = count
                refreshShelfCounts()
            } catch {
                if catalog === cat {
                    reviewReceipt = nil
                    if advancingFrom == before { advancingFrom = nil }
                    self.error = error.localizedDescription
                    if selection == scope && viewed?.id == before { openPosition(rank, id: before, scope: scope, cat: cat) }
                    else { reload() }
                }
                return
            }
            guard catalog === cat, selection == scope else { return }
            if crossPage, advancingFrom == before, viewed?.id == before {
                openPosition(leaves ? rank : rank + 1, scope: scope, cat: cat)
            } else if pendingEdits == 1 && (viewed == nil || leaves || !countReady) { reload() }
        }
    }
    func restorePending() {
        guard let cat = catalog, canEdit else { return }
        let previous = reviewTask
        pendingEdits += 1
        reviewTask = Task {
            await previous?.value
            defer { if catalog === cat { pendingEdits -= 1 } }
            do {
                let count = try await offMain { try cat.restorePending(); return try cat.undoCount() }
                guard catalog === cat else { return }
                undoSteps = count
                reviewReceipt = nil
                notice = "已恢复全部标记"
                refreshShelfCounts()
                reload()
            } catch { if catalog === cat { self.error = error.localizedDescription } }
        }
    }
    func quickMark(_ item: Asset, _ action: ReviewAction) {
        quickMark([item], action)
    }

    func quickMark(_ items: [Asset], _ action: ReviewAction) {
        let targets = items.filter { !$0.missing }
        guard let cat = catalog, canEdit, !targets.isEmpty else { return }
        if targets.count == 1, viewed?.id == targets[0].id {
            mark(action)
            return
        }
        let targetFavorite = action == .favorite ? !targets.allSatisfy(\.favorite) : false
        let targetIDs = Set(targets.map(\.id))
        var leaves = false
        for idx in media.indices.reversed() {
            let item = media[idx]
            guard targetIDs.contains(item.id) else { continue }
            var updated = item
            switch action {
            case .favorite: updated.favorite = targetFavorite
            case .pending: updated.review = "pending"
            case .keep: updated.review = "keep"
            case .restore: updated.review = ""
            }
            let removes =
                (selection.shelf == .pending && updated.review != "pending")
                || (selection.shelf == .kept && updated.review != "keep")
                || (selection.shelf == .favorites && !updated.favorite)
            if removes {
                leaves = true
                media.remove(at: idx)
                total = max(0, total - 1)
            } else {
                media[idx] = updated
            }
        }
        let ids = targets.map(\.id)
        let previous = reviewTask
        pendingEdits += 1
        reviewTask = Task {
            await previous?.value
            defer { if catalog === cat { pendingEdits -= 1 } }
            do {
                let steps = try await offMain { try cat.mark(ids, action); return try cat.undoCount() }
                guard catalog === cat else { return }
                undoSteps = steps
                refreshShelfCounts()
                if leaves { reload() }
            } catch {
                if catalog === cat {
                    self.error = error.localizedDescription
                    reload()
                }
            }
        }
    }

    func undo() {
        guard let cat = catalog, canEdit else { return }
        let previous = reviewTask
        reviewTask = Task {
            await previous?.value
            do {
                let (asset, steps) = try await offMain { (try cat.undo().flatMap { try cat.asset(id: $0) }, try cat.undoCount()) }
                guard catalog === cat else { return }
                undoSteps = steps
                refreshShelfCounts()
                guard let a = asset else { return }
                let scope = selection
                let hint = offset
                let limit = pageSize
                let position = try await offMain { try cat.position(id: a.id, in: scope, nearPageAt: hint, pageSize: limit) }
                guard catalog === cat, selection == scope else { return }
                if let position {
                    openPosition(position, id: a.id, scope: scope, cat: cat)
                } else {
                    change(a.missing ? .missing : .all, reveal: a.id)
                }
                reviewReceipt = "已撤销 · " + a.name
                notice = "已撤销整理"
            } catch { if catalog === cat { self.error = error.localizedDescription } }
        }
    }
    func persist(now: Bool = false) {
        guard let cat = catalog, !isolatedPosition, loadedLocation == selection.key else { return }
        var p = LocationPrefs()
        p.bookmark = bookmark
        p.offset = offset
        p.anchor = selectedID
        p.firstVisible = topVisibleID
        p.density = density
        p.order = selection.order
        let key = selection.key
        let value = p
        saveTask?.cancel()
        if savedLocations[key] == value { return }
        func enqueue() {
            savedLocations[key] = value
            if cat.readOnly {
                UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: localPositionKey(cat, key))
            } else {
                locationWriter.async { try? cat.save(value, scope: key) }
            }
        }
        if now {
            enqueue()
            return
        }
        saveTask = Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled, catalog === cat, selection.key == key else { return }
            enqueue()
        }
    }
    func flushPosition() {
        persist(now: true)
        locationWriter.sync {}
    }

    func writeAction(_ message: String, afterScan: Bool = false, _ body: @escaping (Catalog) throws -> URL?) {
        guard let cat = catalog, canEdit else { return }
        let prior = reviewTask
        let index = afterScan ? scanTask : nil
        if afterScan && scanning { notice = "扫描完成后将导出清单" }
        Task {
            await index?.value
            await prior?.value
            do {
                let result = try await offMain { try body(cat) }
                if catalog === cat {
                    lastExport = result
                    reviewReceipt = nil
                    notice = message + (result?.lastPathComponent ?? "")
                    reload()
                }
            } catch { if catalog === cat { self.error = error.localizedDescription } }
        }
    }
    func migrate(_ job: @escaping (Catalog, @escaping (Int) -> Void) async throws -> TransferReport) {
        guard let cat = catalog, canEdit else { return }
        let wasScanning = scanning
        pause(remember: false)
        migrating = true
        migrationText = "准备迁移…"
        report = nil
        let scan = scanTask
        let review = reviewTask
        transferTask = Task {
            await scan?.value
            await review?.value
            let worker = Task.detached {
                try await job(cat) { n in Task { @MainActor [weak self] in self?.migrationText = "已处理 \(n) 项" } }
            }
            do {
                report = try await withTaskCancellationHandler(
                    operation: { try await worker.value }, onCancel: { worker.cancel() })
            } catch is CancellationError { notice = "迁移已停止，已完成的项目可在报告中查看" } catch {
                self.error = error.localizedDescription
            }
            migrating = false
            if wasScanning { checkConnection(resume: true) }
            runQueuedChanges()
            reload()
        }
    }
    func stopTransfer() { transferTask?.cancel() }
}

#if os(macOS)
struct LibraryWindowScope: Codable, Hashable {
    let rootPath: String
    let shelf: Shelf
    let folder: String?
    let album: String?
    let includeSubfolders: Bool
    let title: String
}
#endif
