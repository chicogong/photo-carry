import Darwin
import Foundation

extension Catalog {
    static let reviewDirectory = "PhotoCarry 整理"
    private static let reviewMarker = ".photocarry-review"
    public static func isReviewDirectory(_ url: URL, libraryID: UUID) -> Bool {
        guard url.lastPathComponent.hasPrefix(reviewDirectory),
            let st = try? Disk.node(url), st.st_mode & S_IFMT == S_IFDIR
        else { return false }
        let marker = url.appendingPathComponent(reviewMarker)
        guard let file = try? Disk.node(marker), file.st_mode & S_IFMT == S_IFREG, file.st_size == 36,
            let data = try? Data(contentsOf: marker), let id = UUID(uuidString: String(decoding: data, as: UTF8.self))
        else { return false }
        return libraryID == id
    }
    private func reviewBase(create: Bool) throws -> URL? {
        if let name = try db.run("SELECT value FROM settings WHERE key='reviewDirectory'").first?[0].string {
            guard (try Disk.components(name)).count == 1 else { throw CarryError("整理目录名称无效。") }
            let url = root.appendingPathComponent(name, isDirectory: true)
            if Self.isReviewDirectory(url, libraryID: info.libraryId) { return url }
            if !create { return nil }
        }
        guard create else { return nil }
        for name in [Self.reviewDirectory, Self.reviewDirectory + " " + info.libraryId.uuidString] {
            let base = root.appendingPathComponent(name, isDirectory: true)
            if mkdir(base.path, 0o755) == 0 {
                try Data(info.libraryId.uuidString.utf8).write(
                    to: base.appendingPathComponent(Self.reviewMarker), options: .withoutOverwriting)
            }
            guard Self.isReviewDirectory(base, libraryID: info.libraryId) else { continue }
            try db.run("INSERT OR REPLACE INTO settings VALUES('reviewDirectory',?)", [.text(name)])
            return base
        }
        throw CarryError("无法创建 PhotoCarry 整理目录。")
    }

    /// Materialize Finder links on demand. The registry limits cleanup to links we published.
    public func reviewFolder(_ shelf: Shelf) throws -> URL {
        guard !source.isCloud else { throw CarryError("云端图库的收藏和待删除可在本机的整理页查看。") }
        guard shelf == .favorites || shelf == .pending else { throw CarryError("请选择收藏或待删除。") }
        try checkConnection()
        if readOnly {
            guard let base = try reviewBase(create: false) else { throw CarryError("这份只读图库还没有整理文件夹。请在硬盘可写时打开一次。") }
            return try Disk.child(base, shelf.title)
        }
        return try db.transaction {
            guard let base = try reviewBase(create: true) else { throw CarryError("无法打开整理目录。") }
            try db.script(
                "CREATE TABLE IF NOT EXISTS review_files(shelf TEXT,asset TEXT,name TEXT,target TEXT,PRIMARY KEY(shelf,asset))"
            )
            try reconcileLinks(base: base, assetID: nil)
            return try Disk.child(base, shelf.title)
        }
    }
    func refreshReviewFolders(assetID: String? = nil) throws {
        guard !source.isCloud, let base = try reviewBase(create: false) else { return }
        try checkConnection()
        do { try db.transaction { try reconcileLinks(base: base, assetID: assetID) } } catch {
            throw CarryError("整理标记已保存，Finder 文件夹同步失败。\(error.localizedDescription)")
        }
    }
    private func reconcileLinks(base: URL, assetID: String?) throws {
        let filter = assetID.map { _ in " AND a.id=?" } ?? ""
        let args: [SQL] = assetID.map { [.text($0)] } ?? []
        let rows = try db.run(
            """
            SELECT a.id,a.name,a.path,f.favorite,f.review FROM flags f JOIN assets a ON a.id=f.id
            WHERE a.missing=0 AND (f.favorite=1 OR f.review='pending')
            """ + filter, args)
        for shelf in [Shelf.favorites, .pending] {
            let dir = try Disk.child(base, shelf.title, createDirs: true)
            let want = Dictionary(
                uniqueKeysWithValues: rows.filter {
                    shelf == .favorites ? $0[3].integer == 1 : $0[4].string == "pending"
                }.map { ($0[0].string, $0) })
            let old = try db.run(
                "SELECT asset,name,target FROM review_files WHERE shelf=?" + (assetID == nil ? "" : " AND asset=?"),
                [.text(shelf.rawValue)] + args)
            var kept = Set<String>()
            for record in old {
                let id = record[0].string
                let name = record[1].string
                let target = record[2].string
                guard (try Disk.components(name)).count == 1 else { throw CarryError("整理捷径名称无效。") }
                let url = dir.appendingPathComponent(name)
                let existing = try? Disk.fm.destinationOfSymbolicLink(atPath: url.path)
                if existing == target {
                    if let item = want[id], "../../" + item[2].string == target {
                        kept.insert(id)
                        continue
                    }
                    if unlink(url.path) != 0 && errno != ENOENT { throw POSIXError(.EIO) }
                }
                try db.run("DELETE FROM review_files WHERE shelf=? AND asset=?", [.text(shelf.rawValue), .text(id)])
            }
            for (id, row) in want where !kept.contains(id) {
                guard UUID(uuidString: id) != nil, (try Disk.components(row[1].string)).count == 1 else { continue }
                let source = try sourceURL(row[2].string)
                guard try Disk.node(source) != nil else { continue }
                let target = "../../" + row[2].string
                let file = row[1].string as NSString
                let ext = file.pathExtension.isEmpty ? "" : "." + file.pathExtension
                let stem =
                    file.deletingPathExtension.utf8.count <= 156
                    ? file.deletingPathExtension : String(file.deletingPathExtension.prefix(28))
                var suffix = 0
                while true {
                    let name =
                        suffix == 0 ? (file as String) : "\(stem) · \(id)\(suffix == 1 ? "" : "-\(suffix)")\(ext)"
                    let site = dir.appendingPathComponent(name)
                    if symlink(target, site.path) == 0 {
                        try db.run(
                            "INSERT OR REPLACE INTO review_files VALUES(?,?,?,?)",
                            [.text(shelf.rawValue), .text(id), .text(name), .text(target)])
                        break
                    }
                    guard (try Disk.node(site)) != nil else { throw CarryError("这个磁盘无法创建整理捷径。原件仍在 \(row[2].string)。") }
                    suffix += 1
                }
            }
        }
    }
}
