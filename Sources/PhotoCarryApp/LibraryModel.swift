import Foundation
import SwiftUI

#if canImport(PhotoCore)
    import PhotoCore
#endif
#if os(macOS)
    import AppKit
#endif

func offMain<T>(_ action: @escaping () throws -> T) async throws -> T {
    let worker = Task.detached(priority: .userInitiated) {
        try Task.checkCancellation()
        return try action()
    }
    return try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
}
struct RecentLibrary: Codable, Identifiable {
    let id: UUID
    let name: String
    let bookmark: Data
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
    @Published var openPicker = false
    @Published var transferSheet = false
    @Published var migrating = false
    @Published var migrationText = ""
    @Published var report: TransferReport?
    @Published var error: String?
    @Published var notice = ""
    @Published var scanning = false
    @Published var opening = false
    @Published var scanCount = 0
    @Published var revision = 0
    @Published var showInfo = false
    @Published var reviewMode = false
    @Published var pendingBytes: Int64 = 0
    @Published var mobileTab = 0
    @Published var findText = ""
    private var scanTask: Task<Void, Never>?
    private var browseTask: Task<Void, Never>?
    private var reviewTask: Task<Void, Never>?
    private var transferTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private var scopeTask: Task<Void, Never>?
    private var openingToken = UUID()
    private var queryToken = UUID()
    private var scanToken = UUID()
    private var repeatScan = false
    var topVisibleID: String?
    #if os(macOS)
        private var watcher: VolumeWatch?
    #endif
    var canEdit: Bool { catalog != nil && catalog?.readOnly == false && !migrating }
    var title: String { selection.folder.map { ($0 as NSString).lastPathComponent } ?? selection.shelf.title }

    func open(_ url: URL) {
        guard !migrating else { return }
        close()
        let token = UUID()
        openingToken = token
        opening = true
        Task {
            do {
                let cat = try await offMain { try Catalog.openSelected(url) }
                guard openingToken == token else { return }
                catalog = cat
                opening = false
                #if os(macOS)
                    watcher = VolumeWatch(url: cat.root) { [weak self] folders in
                        Task { @MainActor in if self?.catalog === cat { self?.changedOnDisk(folders: folders) } }
                    }
                #endif
                remember(url, cat: cat)
                change(.all)
                if !cat.readOnly || cat.transient { startScan() }
            } catch {
                if openingToken == token {
                    opening = false
                    self.error = error.localizedDescription
                }
            }
        }
    }
    private func remember(_ url: URL, cat: Catalog) {
        #if os(macOS)
            let options: URL.BookmarkCreationOptions = [.withSecurityScope]
        #else
            let options: URL.BookmarkCreationOptions = [.minimalBookmark]
        #endif
        guard let data = try? url.bookmarkData(options: options, includingResourceValuesForKeys: nil, relativeTo: nil)
        else { return }
        recents.removeAll { $0.id == cat.info.libraryId }
        recents.insert(RecentLibrary(id: cat.info.libraryId, name: cat.info.libraryName, bookmark: data), at: 0)
        recents = Array(recents.prefix(12))
        UserDefaults.standard.set(try? JSONEncoder().encode(recents), forKey: "recentLibraries")
    }
    func reopen(_ recent: RecentLibrary) {
        do {
            var stale = false
            #if os(macOS)
                let opts: URL.BookmarkResolutionOptions = [.withSecurityScope, .withoutUI, .withoutMounting]
            #else
                let opts: URL.BookmarkResolutionOptions = [.withoutUI]
            #endif
            let url = try URL(
                resolvingBookmarkData: recent.bookmark, options: opts, relativeTo: nil, bookmarkDataIsStale: &stale)
            open(url)
        } catch { self.error = "无法打开「\(recent.name)」。请接入硬盘后重新选择目录。" }
    }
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
        scopeTask?.cancel()
        #if os(macOS)
            watcher = nil
        #endif
        scopedReset()
        catalog = nil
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
        repeatScan = false
        mobileTab = 0
    }
    private func scopedReset() {
        topVisibleID = nil
        findText = ""
        reviewMode = false
        showInfo = false
    }
    func changedOnDisk(folders: [String] = []) {
        guard let cat = catalog, !migrating else { return }
        Task {
            do {
                try await offMain { try cat.checkConnection() }
                guard catalog === cat else { return }
                if scanning {
                    repeatScan = true
                } else if !cat.readOnly || cat.transient {
                    startScan(folders: folders)
                } else {
                    reload()
                }
            } catch {
                guard catalog === cat else { return }
                close()
                self.error = "图库连接已中断。请重新接入硬盘，再从最近图库打开。"
            }
        }
    }
    func startScan(rebuild: Bool = false, folders: [String] = []) {
        guard let cat = catalog, !scanning, !migrating, !cat.readOnly || cat.transient else { return }
        scanTask?.cancel()
        scanning = true
        notice = ""
        scanCount = 0
        let token = UUID()
        scanToken = token
        scanTask = Task {
            let worker = Task.detached(priority: .utility) {
                var lastPaint = Date.distantPast
                try cat.scan(rebuild: rebuild, folders: folders, cancelled: { Task.isCancelled }) { progress in
                    guard progress.finished || Date().timeIntervalSince(lastPaint) > 0.65 else { return }
                    lastPaint = Date()
                    Task { @MainActor [weak self] in
                        guard let self, self.scanToken == token, self.catalog === cat else { return }
                        self.scanCount = progress.scanned
                        if progress.finished {
                            self.notice = progress.warnings > 0 ? "\(progress.warnings) 个目录未完整读取，可重新刷新。" : "索引已更新"
                        }
                        self.revision += 1
                        if self.viewed == nil { self.reload() }
                    }
                }
            }
            do {
                try await withTaskCancellationHandler(
                    operation: { try await worker.value }, onCancel: { worker.cancel() })
            } catch is CancellationError { if scanToken == token { notice = "扫描已暂停，可继续刷新" } } catch {
                if scanToken == token { self.error = error.localizedDescription }
            }
            guard scanToken == token else { return }
            scanning = false
            if repeatScan {
                repeatScan = false
                startScan()
            }
        }
    }
    func pause() {
        repeatScan = false
        scanTask?.cancel()
    }
    func change(_ shelf: Shelf, folder: String? = nil) {
        if catalog != nil, !media.isEmpty { persist(now: true) }
        scopeTask?.cancel()
        browseTask?.cancel()
        queryToken = UUID()
        selection = Selection()
        selection.shelf = shelf
        selection.folder = folder
        viewed = nil
        selectedID = nil
        offset = 0
        scopedReset()
        guard let cat = catalog else { return }
        let key = selection.key
        scopeTask = Task {
            let prefs = (try? await offMain { try cat.preferences(key) }) ?? LocationPrefs()
            guard !Task.isCancelled, catalog === cat, selection.key == key else { return }
            offset = prefs.offset
            selectedID = prefs.anchor
            topVisibleID = prefs.firstVisible ?? prefs.anchor
            selection.order = prefs.order
            density = prefs.density
            if let folder { _ = try? await offMain { try cat.prioritize(folder: folder) } }
            guard !Task.isCancelled, catalog === cat, selection.key == key else { return }
            reload()
        }
    }
    func search(_ text: String) {
        guard selection.search != text else { return }
        selection.search = text
        offset = 0
        reload(delay: true)
    }
    func reload(delay: Bool = false, openFirst: Bool = false, openLast: Bool = false) {
        guard let cat = catalog else { return }
        browseTask?.cancel()
        let token = UUID()
        queryToken = token
        let s = selection
        let requested = offset
        let limit = pageSize
        browseTask = Task {
            if delay { try? await Task.sleep(nanoseconds: 220_000_000) }
            guard !Task.isCancelled else { return }
            do {
                let (count, page, adjusted, bytes) = try await offMain {
                    let count = try cat.count(s)
                    let off = min(max(0, requested), max(0, (count - 1) / limit) * limit)
                    let bytes = s.shelf == .pending ? try cat.pendingTotals().bytes : 0
                    return (count, try cat.page(s, offset: off, limit: limit), off, bytes)
                }
                guard !Task.isCancelled, queryToken == token, catalog === cat else { return }
                total = count
                media = page
                offset = adjusted
                pendingBytes = bytes
                if openFirst, let a = page.first { view(a) }
                if openLast, let a = page.last { view(a) }
            } catch is CancellationError {} catch { if queryToken == token { self.error = error.localizedDescription } }
        }
    }
    func go(_ direction: Int, opening: Bool = false) {
        let next = offset + pageSize * direction
        guard next >= 0, next < total else { return }
        offset = next
        selectedID = nil
        reload(openFirst: opening && direction > 0, openLast: opening && direction < 0)
        persist()
    }
    func view(_ asset: Asset) {
        viewed = asset
        selectedID = asset.id
        persist()
    }
    func advance(_ step: Int) {
        guard let current = viewed, let i = media.firstIndex(where: { $0.id == current.id }) else { return }
        if media.indices.contains(i + step) { view(media[i + step]) } else { go(step, opening: true) }
    }
    func mark(_ action: ReviewAction) {
        guard let cat = catalog, canEdit, var item = viewed, let i = media.firstIndex(where: { $0.id == item.id })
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
        } else if offset + pageSize < total {
            go(1, opening: true)
        } else {
            viewed = nil
            selectedID = item.id
            notice = "已整理至本页末尾"
        }
        reviewTask = Task {
            await previous?.value
            do { try await offMain { try cat.mark(before, action) } } catch {
                if catalog === cat {
                    self.error = error.localizedDescription
                    reload()
                }
            }
            if catalog === cat, viewed == nil || leaves { reload() }
        }
    }
    func undo() {
        guard let cat = catalog, canEdit else { return }
        let previous = reviewTask
        reviewTask = Task {
            await previous?.value
            do {
                guard let a = try await offMain({ try cat.undo().flatMap { try cat.asset(id: $0) } }), catalog === cat
                else { return }
                let s = selection
                let limit = pageSize
                if let pos = try await offMain({ try cat.position(id: a.id, in: s) }) {
                    offset = pos / limit * limit
                } else {
                    selection = Selection()
                    findText = ""
                    if let pos = try await offMain({ try cat.position(id: a.id, in: Selection()) }) {
                        offset = pos / limit * limit
                    }
                }
                reload()
                view(a)
                notice = "已撤销整理"
            } catch { if catalog === cat { self.error = error.localizedDescription } }
        }
    }
    func persist(now: Bool = false) {
        guard let cat = catalog, !cat.readOnly else { return }
        saveTask?.cancel()
        var p = LocationPrefs()
        p.offset = offset
        p.anchor = selectedID
        p.firstVisible = topVisibleID
        p.density = density
        p.order = selection.order
        let key = selection.key
        let value = p
        if now {
            Task.detached(priority: .utility) { try? cat.save(value, scope: key) }
            return
        }
        saveTask = Task {
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            _ = try? await offMain { try cat.save(value, scope: key) }
        }
    }
    func writeAction(_ body: @escaping (Catalog) throws -> String) {
        guard let cat = catalog, canEdit else { return }
        let prior = reviewTask
        Task {
            await prior?.value
            do {
                let result = try await offMain { try body(cat) }
                if catalog === cat {
                    notice = result
                    reload()
                }
            } catch { if catalog === cat { self.error = error.localizedDescription } }
        }
    }
    func migrate(_ job: @escaping (Catalog, @escaping (Int) -> Void) async throws -> TransferReport) {
        guard let cat = catalog, canEdit else { return }
        pause()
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
            startScan()
        }
    }
    func stopTransfer() { transferTask?.cancel() }
}
