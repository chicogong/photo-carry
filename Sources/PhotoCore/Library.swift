import CryptoKit
import Darwin
import Foundation

public struct LibraryInfo: Codable, Sendable {
    public let schemaVersion: Int
    public let libraryId: UUID
    public let libraryName: String
}

public enum Disk {
    static let fm = FileManager.default
    static func node(_ url: URL) throws -> stat? {
        var value = stat()
        if lstat(url.path, &value) == 0 { return value }
        if errno == ENOENT { return nil }
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    static func directory(_ url: URL, create: Bool = false) throws {
        if let st = try node(url) {
            guard st.st_mode & S_IFMT == S_IFDIR else { throw CarryError("目录被链接或其他文件占用：\(url.lastPathComponent)") }
        } else if create {
            try fm.createDirectory(at: url, withIntermediateDirectories: false)
        } else {
            throw CarryError("找不到目录：\(url.lastPathComponent)")
        }
    }
    static func regular(_ url: URL, managed: Bool = false) throws {
        if let st = try node(url), st.st_mode & S_IFMT != S_IFREG || (managed && st.st_nlink != 1) {
            throw CarryError("文件路径不安全：\(url.lastPathComponent)")
        }
    }
    public static func components(_ path: String) throws -> [String] {
        if path.isEmpty { return [] }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") && !$0.contains("\0") && !isPackage($0) }) else {
            throw CarryError("请选择图库内的普通目录。")
        }
        return parts
    }
    public static func isPackage(_ name: String) -> Bool {
        let lower = name.lowercased()
        return [
            ".photoslibrary", ".photolibrary", ".app", ".bundle", ".framework", ".backupbundle", ".sparsebundle",
            ".backupdb", ".library", ".pkg",
        ].contains { lower.hasSuffix($0) }
    }
    static func child(_ root: URL, _ path: String, leaf: Bool = false, createDirs: Bool = false) throws -> URL {
        var url = root
        let parts = try components(path)
        for (i, part) in parts.enumerated() {
            url.appendPathComponent(part)
            if leaf && i == parts.count - 1 { try regular(url) } else { try directory(url, create: createDirs) }
        }
        return url
    }
    static func publishExclusive(_ source: URL, to dest: URL) throws {
        if renamex_np(source.path, dest.path, UInt32(RENAME_EXCL)) == 0 { return }
        let reason = errno
        guard [ENOTSUP, EINVAL, ENOSYS, EPERM].contains(reason) else {
            throw POSIXError(POSIXErrorCode(rawValue: reason) ?? .EIO)
        }
        let sourceFD = open(source.path, O_RDONLY | O_NOFOLLOW)
        guard sourceFD >= 0 else { throw POSIXError(.EIO) }
        defer { close(sourceFD) }
        let fd = open(dest.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        guard fcopyfile(sourceFD, fd, nil, copyfile_flags_t(COPYFILE_DATA)) == 0, fsync(fd) == 0 else {
            throw CarryError("导出时连接中断。已创建的目标文件将保留，重试时会校验完整性。")
        }
    }
    static func data<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(value)
    }
}

public enum FolderSource: String, Codable, Sendable {
    case portable, iCloudDrive

    public var isCloud: Bool { self == .iCloudDrive }

    static func detected(at url: URL) -> Self {
        if Disk.fm.isUbiquitousItem(at: url) { return .iCloudDrive }
        return url.pathComponents.contains("com~apple~CloudDocs") ? .iCloudDrive : .portable
    }

    func indexRoot(for folder: URL, cacheDirectory: URL?, create: Bool) throws -> URL {
        guard isCloud else { return folder }
        let base = try cacheDirectory ?? Disk.fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: create).appendingPathComponent("PhotoCarry/CloudLibraries")
        let values = try? folder.resourceValues(forKeys: [.volumeUUIDStringKey, .fileIdentifierKey])
        let identity: String
        if let volume = values?.volumeUUIDString, let file = values?.fileIdentifier, file != 0 {
            identity = volume + "/" + String(file)
        } else {
            identity = folder.standardizedFileURL.path
        }
        let key = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        let location = base.appendingPathComponent(key, isDirectory: true)
        if create { try Disk.fm.createDirectory(at: location, withIntermediateDirectories: true) }
        return location
    }
}

public final class Catalog: @unchecked Sendable {
    public let root: URL
    public let source: FolderSource
    public let info: LibraryInfo
    public let readOnly: Bool
    public let transient: Bool
    let db: Database
    let statistics: Database
    let linkDB: Database
    let reader: Database
    let hasMediaTotals: Bool
    let hasSizeIndex: Bool
    let management: URL
    private let scopedURL: URL
    private let scoped: Bool
    public enum Access { case openOrCreate, existing, existingReadOnly }

    public convenience init(root selected: URL, access: Access = .openOrCreate, source: FolderSource = .portable,
        cacheDirectory: URL? = nil) throws {
        try self.init(root: selected, grant: selected, access: access, source: source, cacheDirectory: cacheDirectory)
    }
    private init(root selected: URL, grant: URL, access: Access, source: FolderSource, cacheDirectory: URL?) throws {
        self.source = source
        scopedURL = grant
        scoped = grant.startAccessingSecurityScopedResource()
        root = selected.resolvingSymlinksInPath().standardizedFileURL
        var completed = false
        let scopeStarted = scoped
        defer { if !completed && scopeStarted { grant.stopAccessingSecurityScopedResource() } }
        try Disk.directory(root)
        guard !Disk.isPackage(root.lastPathComponent),
            !root.pathComponents.contains(where: { $0.lowercased() == ".photocarry" || Disk.isPackage($0) })
        else { throw CarryError("请选择普通照片目录。") }
        let indexRoot = try source.indexRoot(for: root, cacheDirectory: cacheDirectory, create: access == .openOrCreate)
        management = indexRoot.appendingPathComponent(".photocarry", isDirectory: true)
        let marker = management.appendingPathComponent("library.json")
        let dbURL = management.appendingPathComponent("catalog.sqlite")
        let fm = Disk.fm
        if try Disk.node(management) != nil {
            let found = try Self.libraryInfo(at: indexRoot)
            info = found
            for file in ["catalog.sqlite", "catalog.sqlite-journal", "catalog.sqlite-wal", "catalog.sqlite-shm"] {
                try Disk.regular(management.appendingPathComponent(file), managed: true)
            }
            guard try Disk.node(dbURL) != nil else { throw CarryError("缺少 catalog.sqlite。请从该图库的备份恢复索引。") }
            let needsReadOnly =
                access == .existingReadOnly || !fm.isWritableFile(atPath: dbURL.path)
                || !fm.isWritableFile(atPath: management.path)
            transient = false
            if !needsReadOnly, let writable = try? Database(dbURL.path) {
                db = writable
                readOnly = false
            } else {
                db = try Database(dbURL.path, readOnly: true)
                readOnly = true
            }
            let markerID = try db.run("SELECT value FROM settings WHERE key='libraryId'").first?.first?.string
            let version = try db.run("PRAGMA user_version")[0][0].integer
            guard markerID == found.libraryId.uuidString, (1...2).contains(version)
            else { throw CarryError("索引与图库标识或版本不符。") }
        } else {
            readOnly = !fm.isWritableFile(atPath: indexRoot.path)
            transient = readOnly
            guard access == .openOrCreate || (access == .existing && transient && !source.isCloud) else {
                throw CarryError("此目录尚未建立 PhotoCarry 索引。")
            }
            let id = transient ? try Self.folderIdentity(root) : UUID()
            info = LibraryInfo(schemaVersion: 1, libraryId: id, libraryName: root.lastPathComponent)
            if transient {
                db = try Database(":memory:")
            } else {
                // mkdir claims this exact name exclusively on APFS and exFAT. The marker is the final commit.
                guard mkdir(management.path, 0o700) == 0 else { throw CarryError("图库目录正被使用或无法创建，请重新打开。") }
                db = try Database(dbURL.path)
                try Self.initialize(db, info: info)
                try Disk.data(info).write(to: marker, options: .withoutOverwriting)
            }
            if transient { try Self.initialize(db, info: info) }
        }
        if !readOnly || transient { try db.script("PRAGMA journal_mode=DELETE; PRAGMA synchronous=FULL;") }
        if !readOnly || transient {
            try db.script("CREATE INDEX IF NOT EXISTS export_reserved_path ON export_jobs(path COLLATE NOCASE)")
            try db.script("CREATE INDEX IF NOT EXISTS asset_size ON assets(size DESC, path) WHERE owner IS NULL AND kind!='sidecar' AND missing=0")
            let tables = try db.run(
                "SELECT count(*) FROM sqlite_master WHERE type='table' AND name IN ('file_probe','folder_stamp','scan_cursor')"
            )[0][0].integer
            if tables != 3 {
                let writer = db
                try writer.transaction {
                    try writer.script(
                        """
                        CREATE TABLE IF NOT EXISTS file_probe(path TEXT PRIMARY KEY);
                        CREATE TABLE IF NOT EXISTS folder_stamp(path TEXT PRIMARY KEY,stamp REAL NOT NULL);
                        CREATE TABLE IF NOT EXISTS scan_cursor(folder TEXT PRIMARY KEY,stamp REAL NOT NULL,name TEXT NOT NULL);
                        """)
                }
            }
        }
        hasMediaTotals = try Self.prepareMediaTotals(db, writable: !readOnly || transient)
        hasSizeIndex = try !db.run("SELECT 1 FROM sqlite_master WHERE type='index' AND name='asset_size'").isEmpty
        reader = (readOnly || transient) ? db : try Database(dbURL.path)
        statistics = transient ? db : try Database(dbURL.path, readOnly: readOnly)
        if !transient {
            try reader.script("PRAGMA query_only=ON")
            try statistics.script("PRAGMA query_only=ON")
        }
        if readOnly && !transient {
            linkDB = try Database(dbURL.path, readOnly: true)
            try linkDB.script("PRAGMA temp_store=MEMORY")
            try Self.createLinkTables(linkDB, temporary: true)
        } else {
            linkDB = db
            try Self.createLinkTables(db, temporary: false)
        }
        completed = true
    }
    deinit { if scoped { scopedURL.stopAccessingSecurityScopedResource() } }
    private static func initialize(_ db: Database, info: LibraryInfo) throws {
        try db.transaction {
            try db.script(schema)
            try db.run("INSERT INTO settings VALUES('libraryId',?)", [.text(info.libraryId.uuidString)])
        }
    }
    public static func openSelected(_ url: URL, access: Access = .openOrCreate, source requested: FolderSource? = nil) throws -> Catalog {
        #if os(iOS)
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let source = requested == .iCloudDrive ? FolderSource.iCloudDrive : FolderSource.detected(at: url)
            var outcome: Result<Catalog, Error>?
            var providerError: NSError?
            let openFolder: (URL) -> Void = { coordinated in
                outcome = Result { try Catalog(root: coordinated, grant: url, access: access, source: source, cacheDirectory: nil) }
            }
            let coordinator = NSFileCoordinator()
            if !source.isCloud, access != .existingReadOnly, Disk.fm.isWritableFile(atPath: url.path) {
                coordinator.coordinate(writingItemAt: url, options: .forMerging, error: &providerError, byAccessor: openFolder)
            } else {
                coordinator.coordinate(readingItemAt: url, options: source.isCloud ? .immediatelyAvailableMetadataOnly : .withoutChanges, error: &providerError, byAccessor: openFolder)
            }
            if let providerError { throw providerError }
            guard let outcome else { throw CarryError("文件提供方未返回可用目录。") }
            return try outcome.get()
        #else
            return try Catalog(root: url, access: access, source: requested ?? .portable)
        #endif
    }
    public func checkConnection() throws {
        try Disk.directory(root)
        if transient {
            guard try Self.folderIdentity(root) == info.libraryId else { throw CarryError("只读图库已断开或硬盘已更换。") }
            return
        }
        guard (try? Self.libraryInfo(at: management.deletingLastPathComponent()))?.libraryId == info.libraryId else {
            throw CarryError("图库已断开或硬盘已更换。请重新连接并打开图库。")
        }
    }
    func requireWrite() throws {
        guard !readOnly else { throw CarryError("该图库以只读方式打开。") }
        try checkConnection()
    }
    public static func libraryInfo(at root: URL) throws -> LibraryInfo {
        let management = root.appendingPathComponent(".photocarry", isDirectory: true)
        let marker = management.appendingPathComponent("library.json")
        try Disk.directory(management)
        try Disk.regular(marker, managed: true)
        guard let data = try? Data(contentsOf: marker),
            let info = try? JSONDecoder().decode(LibraryInfo.self, from: data), info.schemaVersion == 1
        else { throw CarryError("已有 .photocarry 目录无法识别。请选择正确的图库根目录。") }
        return info
    }
    public static func verifyLocation(_ url: URL, id: UUID, source: FolderSource = .portable) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        try Disk.directory(url.resolvingSymlinksInPath())
        let indexRoot = try source.indexRoot(for: url.resolvingSymlinksInPath(), cacheDirectory: nil, create: false)
        if try Disk.node(indexRoot.appendingPathComponent(".photocarry")) != nil {
            if try libraryInfo(at: indexRoot).libraryId == id { return }
        } else if source == .portable, try unindexedReadOnlyID(at: url) == id { return }
        throw CarryError("找不到这份图库。请接入原硬盘，或从“打开图库”重新选择原目录。")
    }
    public static func unindexedReadOnlyID(at url: URL) throws -> UUID? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let root = url.resolvingSymlinksInPath()
        try Disk.directory(root)
        guard !Disk.fm.isWritableFile(atPath: root.path),
            try Disk.node(root.appendingPathComponent(".photocarry")) == nil else { return nil }
        return try folderIdentity(root)
    }
    private static func folderIdentity(_ root: URL) throws -> UUID {
        guard let stat = try Disk.node(root) else { throw CarryError("找不到只读图库。") }
        let values = try? root.resourceValues(forKeys: [.volumeUUIDStringKey, .fileIdentifierKey])
        let volume = values?.volumeUUIDString ?? "\(stat.st_dev)/\(stat.st_birthtimespec.tv_sec)/\(stat.st_birthtimespec.tv_nsec)"
        let file = values?.fileIdentifier ?? UInt64(stat.st_ino)
        var bytes = Array(SHA256.hash(data: Data("PhotoCarry/read-only/\(volume)/\(file)".utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x80
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return NSUUID(uuidBytes: bytes) as UUID
    }
    public func checkPreviewSource(_ url: URL) throws {
        guard let st = try Disk.node(url) else { throw CarryError("原件已移走或硬盘未连接。") }
        guard st.st_mode & S_IFMT == S_IFREG else { throw CarryError("该位置不是普通媒体文件。") }
        guard st.st_size > 0 else { throw CarryError("这个文件是 0 字节，没有可预览的内容。") }
        guard access(url.path, R_OK) == 0 else { throw CarryError("无法读取原件。请检查文件的读取权限。") }
    }
    public func folderURL(_ path: String) throws -> URL { try Disk.child(root, path) }
    public func sourceURL(_ path: String) throws -> URL { try Disk.child(root, path, leaf: true) }
    func managedDir(_ name: String, create: Bool = true) throws -> URL {
        guard ["backups", "exports", "thumbnails", "staging"].contains(name) else { throw CarryError("未知的管理目录。") }
        try checkConnection()
        let url = management.appendingPathComponent(name)
        try Disk.directory(url, create: create && !readOnly)
        return url
    }
    public func backup() throws -> URL {
        try requireWrite()
        let out = try managedDir("backups").appendingPathComponent("catalog-\(UUID().uuidString).sqlite")
        try db.snapshot(to: out)
        return out
    }
    public func integrity() throws -> String { try db.run("PRAGMA quick_check").first?.first?.string ?? "" }
    static let schema = """
        PRAGMA user_version=1;
        CREATE TABLE settings(key TEXT PRIMARY KEY, value TEXT NOT NULL);
        CREATE TABLE folders(path TEXT PRIMARY KEY,parent TEXT NOT NULL,name TEXT NOT NULL,seen TEXT NOT NULL);
        CREATE INDEX folder_parent ON folders(parent,name,path);
        CREATE TABLE assets(id TEXT PRIMARY KEY,path TEXT NOT NULL,folder TEXT NOT NULL,name TEXT NOT NULL,stem TEXT NOT NULL,
          kind TEXT NOT NULL,size INTEGER NOT NULL,mtime REAL NOT NULL,inode TEXT NOT NULL,seen TEXT NOT NULL,
          taken REAL NOT NULL,month TEXT GENERATED ALWAYS AS (strftime('%Y-%m',taken,'unixepoch')) STORED,lat REAL,lon REAL,live TEXT NOT NULL DEFAULT '',owner TEXT,missing INTEGER NOT NULL DEFAULT 0);
        CREATE UNIQUE INDEX asset_path ON assets(path);
        CREATE INDEX asset_folder ON assets(folder,stem);
        CREATE INDEX asset_size_time ON assets(size,mtime);
        CREATE INDEX asset_inode ON assets(inode);
        CREATE INDEX asset_pair ON assets(folder,live);
        CREATE INDEX asset_owner ON assets(owner);
        CREATE INDEX asset_timeline ON assets(taken DESC,path) WHERE owner IS NULL AND kind!='sidecar' AND missing=0;
        CREATE INDEX asset_month ON assets(month DESC) WHERE owner IS NULL AND kind!='sidecar' AND missing=0;
        CREATE INDEX asset_video ON assets(taken DESC,path) WHERE owner IS NULL AND kind='video' AND missing=0;
        CREATE INDEX asset_missing ON assets(taken DESC,path) WHERE owner IS NULL AND kind!='sidecar' AND missing=1;
        CREATE INDEX asset_name ON assets(name COLLATE NOCASE,path) WHERE owner IS NULL AND kind!='sidecar' AND missing=0;
        CREATE INDEX asset_folder_timeline ON assets(folder,taken DESC,path) WHERE owner IS NULL AND kind!='sidecar' AND missing=0;
        CREATE TABLE flags(id TEXT PRIMARY KEY,favorite INTEGER NOT NULL DEFAULT 0,review TEXT NOT NULL DEFAULT '');
        CREATE INDEX flags_favorite ON flags(favorite,id);
        CREATE INDEX flags_review ON flags(review,id);
        CREATE TABLE history(seq INTEGER PRIMARY KEY AUTOINCREMENT,op TEXT NOT NULL,id TEXT NOT NULL,favorite INTEGER NOT NULL,review TEXT NOT NULL);
        CREATE INDEX history_op ON history(op);
        CREATE TABLE scan_queue(path TEXT PRIMARY KEY,priority INTEGER NOT NULL DEFAULT 0);
        CREATE INDEX scan_priority ON scan_queue(priority DESC);
        CREATE TABLE identity_hints(id TEXT PRIMARY KEY,size INTEGER NOT NULL,mtime REAL NOT NULL,sample TEXT NOT NULL);
        CREATE INDEX hint_stamp ON identity_hints(size,mtime);
        CREATE TABLE collection_links(path TEXT NOT NULL,folder INTEGER NOT NULL,device TEXT NOT NULL,local TEXT NOT NULL,cloud TEXT NOT NULL,PRIMARY KEY(path,folder,device));
        CREATE TABLE known_parts(id TEXT PRIMARY KEY,owner TEXT NOT NULL);
        CREATE TABLE scan_job(run TEXT PRIMARY KEY,processed INTEGER NOT NULL DEFAULT 0,failed INTEGER NOT NULL DEFAULT 0,force INTEGER NOT NULL DEFAULT 0,scope TEXT NOT NULL DEFAULT '[]');
        CREATE TABLE photos_links(id TEXT NOT NULL,device TEXT NOT NULL,local TEXT NOT NULL,cloud TEXT NOT NULL DEFAULT '',signature TEXT NOT NULL,
          PRIMARY KEY(id,device),UNIQUE(device,local));
        CREATE TABLE albums(path TEXT PRIMARY KEY);
        CREATE TABLE memberships(album TEXT NOT NULL,asset TEXT NOT NULL,PRIMARY KEY(album,asset));
        CREATE INDEX membership_asset ON memberships(asset);
        CREATE TABLE export_jobs(device TEXT NOT NULL,local TEXT NOT NULL,resource TEXT NOT NULL,path TEXT NOT NULL,hash TEXT NOT NULL DEFAULT '',originalName TEXT NOT NULL,
          PRIMARY KEY(device,local,resource));
        CREATE INDEX export_path ON export_jobs(path);
        CREATE TABLE prefs(scope TEXT PRIMARY KEY,value TEXT NOT NULL);
        """
}
