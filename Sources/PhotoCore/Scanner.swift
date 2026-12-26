import AVFoundation
import CryptoKit
import Darwin
import Foundation
import ImageIO

public enum MediaKind: String, Codable, Sendable {
    case photo, raw, video, sidecar
    static func identify(_ ext: String) -> Self? {
        switch ext.lowercased() {
        case "heif", "heic", "jpeg", "jpg", "png", "tiff", "tif", "gif", "webp", "bmp", "avif": return .photo
        case "dng", "arw", "cr2", "cr3", "nef", "orf", "raf", "rw2", "pef": return .raw
        case "mov", "mp4", "m4v", "mts", "m2ts", "avi", "mkv": return .video
        case "xmp", "aae": return .sidecar
        default: return nil
        }
    }
}

struct FileStamp {
    let path: String
    let folder: String
    let name: String
    let stem: String
    let kind: MediaKind
    let size: Int64
    let mtime: Double
    let inode: String
    let url: URL
    init?(url: URL, folder: String, size: Int64, mtime: Double, inode: UInt64) {
        guard let kind = MediaKind.identify(url.pathExtension) else { return nil }
        self.url = url
        self.folder = folder
        self.kind = kind
        self.size = size
        self.mtime = mtime
        self.inode = String(inode)
        name = url.lastPathComponent
        path = folder.isEmpty ? name : folder + "/" + name
        stem = url.deletingPathExtension().lastPathComponent.lowercased()
    }
    init?(url: URL, folder: String, stat value: stat) {
        guard value.st_mode & S_IFMT == S_IFREG else { return nil }
        self.init(
            url: url, folder: folder, size: value.st_size,
            mtime: Double(value.st_mtimespec.tv_sec) + Double(value.st_mtimespec.tv_nsec) / 1e9, inode: value.st_ino)
    }
}

struct Metadata {
    var date: Double
    var latitude: SQL = .null
    var longitude: SQL = .null
    var live = ""
    init(date: Double) { self.date = date }
    init(_ file: FileStamp, reading url: URL) {
        date = file.mtime
        if file.kind == .video {
            let av = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])
            if let d = av.creationDate?.dateValue { date = d.timeIntervalSince1970 }
            let metadata = av.metadata(forFormat: .quickTimeMetadata)
            live = metadata.first(where: { $0.identifier == .quickTimeMetadataContentIdentifier })?.stringValue ?? ""
            if let value = metadata.first(where: { $0.identifier == .quickTimeMetadataLocationISO6709 })?.stringValue,
                let match = value.range(of: #"^[+-]\d+(\.\d+)?[+-]\d+(\.\d+)?"#, options: .regularExpression)
            {
                let coords = String(value[match])
                if let split = coords.dropFirst().firstIndex(where: { $0 == "+" || $0 == "-" }),
                    let lat = Double(coords[..<split]), let lon = Double(coords[split...])
                {
                    latitude = .real(lat)
                    longitude = .real(lon)
                }
            }
            return
        }
        guard file.kind != .sidecar,
            let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
        else { return }
        if let dict = properties[kCGImagePropertyMakerAppleDictionary as String] as? [String: Any] {
            live = dict["17"] as? String ?? ""
        }
        if let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any],
            let time = exif[kCGImagePropertyExifDateTimeOriginal as String] as? String
        {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            let offset = exif["OffsetTimeOriginal"] as? String ?? ""
            formatter.dateFormat = offset.isEmpty ? "yyyy:MM:dd HH:mm:ss" : "yyyy:MM:dd HH:mm:ssXXXXX"
            if let d = formatter.date(from: time + offset) { date = d.timeIntervalSince1970 }
        }
        if let gps = properties[kCGImagePropertyGPSDictionary as String] as? [String: Any],
            let lat = gps["Latitude"] as? Double, let lon = gps["Longitude"] as? Double
        {
            latitude = .real(gps["LatitudeRef"] as? String == "S" ? -lat : lat)
            longitude = .real(gps["LongitudeRef"] as? String == "W" ? -lon : lon)
        }
    }
}

public struct ScanProgress: Sendable {
    public let scanned: Int
    public let folder: String
    public let finished: Bool
    public let warnings: Int
    public var readingMetadata = false
    public var directoriesChanged = false
    public init(
        scanned: Int, folder: String, finished: Bool, warnings: Int, readingMetadata: Bool = false,
        directoriesChanged: Bool = false
    ) {
        self.scanned = scanned
        self.folder = folder
        self.finished = finished
        self.warnings = warnings
        self.readingMetadata = readingMetadata
        self.directoriesChanged = directoriesChanged
    }
}

private struct DirectoryInventory {
    let path: String
    let stamp: Double
    let children: [String]
    let files: [FileStamp]
    static func read(_ catalog: Catalog, path: String, ignored: [String] = []) throws -> Self {
        let dir = try Disk.child(catalog.root, path)
        if catalog.source.isCloud {
            return try coordinatedRead(dir, options: .immediatelyAvailableMetadataOnly) {
                try Self(dir: $0, path: path, libraryID: catalog.info.libraryId, source: catalog.source, ignored: ignored)
            }
        }
        return try Self(dir: dir, path: path, libraryID: catalog.info.libraryId, source: catalog.source, ignored: ignored)
    }
    private init(dir: URL, path: String, libraryID: UUID, source: FolderSource, ignored: [String]) throws {
        self.path = path
        let keys: Set<URLResourceKey> = [
            .isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .contentModificationDateKey, .fileSizeKey,
            .fileIdentifierKey,
        ]
        stamp =
            try dir.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate?
            .timeIntervalSince1970 ?? 0
        let entries = try Disk.fm.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: Array(keys), options: source.isCloud ? [] : .skipsHiddenFiles)
        var children = [String]()
        var files = [FileStamp]()
        // Older iCloud providers expose a hidden .filename.ext.icloud placeholder until the first download.
        let visibleNames = source.isCloud ? Set(entries.lazy.map(\.lastPathComponent).filter { !$0.hasPrefix(".") }) : []
        for url in entries {
            let name = url.lastPathComponent
            if source.isCloud, name.hasPrefix("."), name.hasSuffix(".icloud"), name.count > 8 {
                let originalName = String(name.dropFirst().dropLast(7))
                if !originalName.hasPrefix("."), !visibleNames.contains(originalName),
                    let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true, values.isSymbolicLink != true,
                    let file = FileStamp(url: dir.appendingPathComponent(originalName), folder: path, size: -1,
                        mtime: values.contentModificationDate?.timeIntervalSince1970 ?? 0, inode: 0) {
                    files.append(file)
                }
                continue
            }
            if name.hasPrefix(".") || Disk.isPackage(name) || (path.isEmpty && !source.isCloud && Catalog.isReviewDirectory(url, libraryID: libraryID)) { continue }
            let v = try url.resourceValues(forKeys: keys)
            guard v.isSymbolicLink != true else { continue }
            if v.isDirectory == true {
                let child = path.isEmpty ? name : path + "/" + name
                if !Catalog.isIgnoredPath(child, list: ignored) { children.append(child) }
            } else if v.isRegularFile == true, MediaKind.identify(url.pathExtension) != nil {
                if let size = v.fileSize, let time = v.contentModificationDate,
                    let f = FileStamp(
                        url: url, folder: path, size: Int64(size), mtime: time.timeIntervalSince1970,
                        inode: v.fileIdentifier ?? 0)
                {
                    files.append(f)
                } else if let st = try Disk.node(url), let f = FileStamp(url: url, folder: path, stat: st) {
                    files.append(f)
                } else {
                    throw CarryError("目录内容在读取时发生变化")
                }
            }
        }
        self.children = children
        self.files = files.sorted { $0.name.utf8.lexicographicallyPrecedes($1.name.utf8) }
    }
}

public enum StartupWork { case inventory, metadata, none }

extension Catalog {
    public func startupWork() throws -> StartupWork {
        guard !readOnly || transient else { return .none }
        if try !reader.run("SELECT 1 FROM scan_job LIMIT 1").isEmpty { return .inventory }
        if try !reader.run("SELECT 1 FROM sqlite_master WHERE name='file_probe'").isEmpty,
            try !reader.run("SELECT 1 FROM file_probe LIMIT 1").isEmpty
        {
            return .metadata
        }
        if try !reader.run(
            "SELECT 1 FROM settings WHERE key='inventoried' UNION ALL SELECT 1 FROM assets UNION ALL SELECT 1 FROM folders LIMIT 1"
        ).isEmpty {
            return .none
        }
        return .inventory
    }
    public func folderChangedSinceScan(_ path: String) throws -> Bool {
        guard try !reader.run("SELECT 1 FROM sqlite_master WHERE name='folder_stamp'").isEmpty,
            let stored = try reader.run("SELECT stamp FROM folder_stamp WHERE path=?", [.text(path)]).first
        else { return false }
        let url = try Disk.child(root, path)
        return try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate?
            .timeIntervalSince1970 != stored[0].double
    }

    /// List folder prefixes excluded from catalog scanning and browsing.
    public func ignoredFolders() throws -> [String] {
        guard let text = try reader.run("SELECT value FROM settings WHERE key='ignoredFolders'").first?[0].string,
            let list = try? JSONDecoder().decode([String].self, from: Data(text.utf8))
        else { return [] }
        return list
    }

    static func isIgnoredPath(_ path: String, list: [String]) -> Bool {
        !path.isEmpty && list.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    /// Exclude a folder from the catalog index without touching any file on disk.
    public func ignoreFolder(_ folder: String) throws {
        try requireWrite()
        let parts = try Disk.components(folder)
        guard !parts.isEmpty else { throw CarryError("不能忽略图库根目录。") }
        let clean = parts.joined(separator: "/")
        try checkConnection()
        var current = try ignoredFolders()
        if !current.contains(clean) {
            current.append(clean)
            current.sort()
        }
        let encoded = String(decoding: try JSONEncoder().encode(current), as: UTF8.self)
        let bounds: [SQL] = [.text(clean), .text(clean + "/"), .text(clean + "0")]
        let subRange: [SQL] = [.text(clean + "/"), .text(clean + "0")]
        try db.transaction {
            try db.run("INSERT OR REPLACE INTO settings VALUES('ignoredFolders',?)", [.text(encoded)])
            let condition = "folder=? OR (path>=? AND path<?)"
            for table in ["history", "flags", "memberships", "photos_links", "identity_hints", "known_parts"] {
                let col = table == "memberships" ? "asset" : "id"
                try db.run("DELETE FROM \(table) WHERE \(col) IN (SELECT id FROM assets WHERE \(condition))", bounds)
            }
            try db.run("DELETE FROM assets WHERE \(condition)", bounds)
            try db.run("DELETE FROM folders WHERE path=? OR (path>=? AND path<?)", bounds)
            try db.run("DELETE FROM folder_stamp WHERE path=? OR (path>=? AND path<?)", bounds)
            try db.run("DELETE FROM scan_queue WHERE path=? OR (path>=? AND path<?)", bounds)
            try db.run("DELETE FROM scan_cursor WHERE folder=? OR (folder>=? AND folder<?)", bounds)
            try db.run("DELETE FROM folder_links WHERE folder=? OR (folder>=? AND folder<?)", bounds)
            try db.run("DELETE FROM folder_links WHERE target>=? AND target<?", subRange)
            try db.run("DELETE FROM link_stamps WHERE folder=? OR (folder>=? AND folder<?)", bounds)
            try db.run("DELETE FROM folder_aliases WHERE target=? OR (target>=? AND target<?) OR alias=? OR (alias>=? AND alias<?)",
                bounds + bounds)
        }
    }

    /// Re-enable scanning for a previously ignored folder.
    public func unignoreFolder(_ folder: String) throws {
        try requireWrite()
        var current = try ignoredFolders()
        current.removeAll { $0 == folder }
        let encoded = String(decoding: try JSONEncoder().encode(current), as: UTF8.self)
        try db.run("INSERT OR REPLACE INTO settings VALUES('ignoredFolders',?)", [.text(encoded)])
    }

    /// Detect directories added or modified externally since the last scan without walking unchanged files.
    public func changedFoldersSinceLastScan(limit: Int = 1024) throws -> [String] {
        guard !source.isCloud,
            try !reader.run("SELECT 1 FROM sqlite_master WHERE name='folder_stamp'").isEmpty
        else { return [] }
        let ignored = try ignoredFolders()
        let rows = try reader.run("SELECT path,stamp FROM folder_stamp ORDER BY path")
        let unstamped = try reader.run(
            "SELECT f.path FROM folders f LEFT JOIN folder_stamp s ON s.path=f.path WHERE s.path IS NULL ORDER BY f.path"
        ).map { $0[0].string }
        guard !rows.isEmpty || !unstamped.isEmpty else { return [] }
        var baseline = rows.reduce(0.0) { max($0, $1[1].double) }
        if baseline == 0, let marker = try? Disk.node(management.appendingPathComponent("library.json")) {
            baseline = Double(marker.st_mtimespec.tv_sec) + Double(marker.st_mtimespec.tv_nsec) / 1e9
        }
        var changed = [String]()
        var seen = Set<String>()
        func add(_ folder: String) {
            guard !Self.isIgnoredPath(folder, list: ignored) else { return }
            if seen.insert(folder).inserted { changed.append(folder) }
        }
        let topDirs = Set(
            try reader.run("SELECT path FROM folders WHERE parent=''").map { $0[0].string })
        if let rootEntries = try? Disk.fm.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: .skipsHiddenFiles)
        {
            for entry in rootEntries {
                try Task.checkCancellation()
                let name = entry.lastPathComponent
                if name.hasPrefix(".") || Disk.isPackage(name) || Self.isReviewDirectory(entry, libraryID: info.libraryId)
                    || Self.isIgnoredPath(name, list: ignored)
                {
                    continue
                }
                if let vals = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                    vals.isSymbolicLink != true, vals.isDirectory == true, !topDirs.contains(name)
                {
                    add("")
                    break
                }
            }
        }
        func checkDirectory(_ path: String, changedIf predicate: (Double) -> Bool) throws {
            guard !Self.isIgnoredPath(path, list: ignored) else { return }
            try Task.checkCancellation()
            if let url = try? Disk.child(root, path),
                let live = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate?
                    .timeIntervalSince1970
            {
                if predicate(live) { add(path) }
            } else {
                let parent = (path as NSString).deletingLastPathComponent
                add(parent == "." ? "" : parent)
            }
        }
        for row in rows {
            try checkDirectory(row[0].string) { $0 != row[1].double }
            if changed.count >= limit { return changed }
        }
        if baseline > 0 {
            for path in unstamped {
                try checkDirectory(path) { $0 > baseline }
                if changed.count >= limit { break }
            }
        }
        return changed
    }
    public func prioritize(folder: String) throws {
        guard !readOnly || transient, !folder.isEmpty else { return }
        guard let job = try reader.run("SELECT scope FROM scan_job LIMIT 1").first else { return }
        let scope = try JSONDecoder().decode([String].self, from: Data(job[0].string.utf8))
        guard
            scope.isEmpty || scope.contains("") || scope.contains(where: { folder == $0 || folder.hasPrefix($0 + "/") })
        else { return }
        try db.transaction {
            try db.run("INSERT OR REPLACE INTO settings VALUES('scanFocus',?)", [.text(folder)])
            var ancestor = ""
            for name in try Disk.components(folder) {
                ancestor = ancestor.isEmpty ? name : ancestor + "/" + name
                try db.run("UPDATE scan_queue SET priority=2 WHERE path=? AND priority<2", [.text(ancestor)])
            }
            try db.run(
                "UPDATE scan_queue SET priority=1 WHERE priority=0 AND path>=? AND path<?",
                [.text(folder + "/"), .text(folder + "0")])
        }
    }
    public func scan(
        rebuild: Bool = false, folders requested: [String] = [], includeMetadata: Bool = true,
        changedOnly: Bool = false, cancelled: () -> Bool = { false }, progress: (ScanProgress) -> Void = { _ in }
    ) throws {
        guard !readOnly || transient else { throw CarryError("只读图库支持直接浏览。") }
        try checkConnection()
        let fd = try scanLock()
        defer { if fd >= 0 { Darwin.close(fd) } }
        let ignored = try ignoredFolders()
        let readMetadata = includeMetadata && !source.isCloud
        let input = Set(requested)
        for path in input { _ = try Disk.components(path) }
        let filtered = input.filter { !Self.isIgnoredPath($0, list: ignored) }
        let scope = changedOnly
            ? filtered.sorted()
            : filtered.filter { path in !filtered.contains("") && !filtered.contains(where: { path.hasPrefix($0 + "/") }) }
                .sorted()
        let job = try db.transaction { () -> Row in
            if rebuild { try db.script("DELETE FROM scan_queue; DELETE FROM scan_cursor; DELETE FROM scan_job;") }
            if let row = try db.run("SELECT run,force,scope,processed,failed FROM scan_job").first { return row }
            let id = UUID().uuidString
            let paths = rebuild ? [] : scope
            let json = String(decoding: try JSONEncoder().encode(paths), as: UTF8.self)
            try db.run(
                "INSERT INTO scan_job(run,force,scope) VALUES(?,?,?)", [.text(id), .int(rebuild ? 1 : 0), .text(json)])
            try db.run("DELETE FROM settings WHERE key IN ('shallowRun','scanFocus')")
            if changedOnly && !rebuild { try db.run("INSERT INTO settings VALUES('shallowRun',?)", [.text(id)]) }
            for path in paths.isEmpty ? [""] : paths {
                try db.run("INSERT OR IGNORE INTO scan_queue(path) VALUES(?)", [.text(path)])
            }
            return [.text(id), .int(rebuild ? 1 : 0), .text(json), .int(0), .int(0)]
        }
        let run = job[0].string
        let force = job[1].integer != 0
        let scopes = try JSONDecoder().decode([String].self, from: Data(job[2].string.utf8))
        let shallow = try !db.run("SELECT 1 FROM settings WHERE key='shallowRun' AND value=?", [.text(run)]).isEmpty
        var focus: String?
        var scanned = Int(job[3].integer)
        var warnings = Int(job[4].integer)
        var lastCheck = Date.distantPast
        func check() throws {
            if cancelled() { throw CancellationError() }
            if Date().timeIntervalSince(lastCheck) > 1 {
                try checkConnection()
                lastCheck = Date()
            }
        }
        func saveChildren(_ inventory: DirectoryInventory, _ priority: Int64) throws {
            let previous =
                shallow
                ? Set(
                    try db.run("SELECT path FROM folders WHERE parent=?", [.text(inventory.path)]).map { $0[0].string })
                : []
            for child in inventory.children {
                if shallow && previous.contains(child) { continue }
                let key: [SQL] = [
                    .text(child), .text(inventory.path), .text((child as NSString).lastPathComponent), .text(run),
                ]
                try db.run(
                    "INSERT INTO folders VALUES(?,?,?,?) ON CONFLICT(path) DO UPDATE SET seen=excluded.seen", key)
                let isFocus = focus == child || focus?.hasPrefix(child + "/") == true
                try db.run(
                    "INSERT OR IGNORE INTO scan_queue(path,priority) VALUES(?,?)",
                    [.text(child), .int(isFocus ? 2 : min(priority, 1))])
            }
            if shallow {
                for removed in previous.subtracting(inventory.children) {
                    let range: [SQL] = [.text(removed + "/"), .text(removed + "0")]
                    try db.run("UPDATE assets SET missing=1 WHERE path>=? AND path<? AND missing=0", range)
                    try db.run("DELETE FROM folders WHERE path=? OR (path>=? AND path<?)", [.text(removed)] + range)
                }
            }
        }
        func finish(_ inventory: DirectoryInventory, _ known: [String: Row]) throws {
            let args: [SQL] = [.text(run), .text(inventory.path)]
            try db.run(
                "UPDATE assets SET seen=? WHERE folder=? AND missing=0 AND seen<>?", args + [.text(run)])
            let present = Set(inventory.files.map(\.name))
            for name in known.keys where !present.contains(name) {
                try db.run(
                    "UPDATE assets SET missing=1 WHERE path=?",
                    [.text(inventory.path.isEmpty ? name : inventory.path + "/" + name)])
            }
            try regroup(folder: inventory.path, run: run)
            try db.run(
                "INSERT OR REPLACE INTO folder_stamp VALUES(?,?)", [.text(inventory.path), .real(inventory.stamp)])
            try db.run("DELETE FROM scan_queue WHERE path=?", [.text(inventory.path)])
            try db.run("DELETE FROM scan_cursor WHERE folder=?", [.text(inventory.path)])
        }
        func knownFiles(_ folder: String) throws -> [String: Row] {
            try db.run("""
                SELECT a.name,a.size,a.mtime,a.inode,h.size,h.sample FROM assets a
                LEFT JOIN identity_hints h ON h.id=a.id WHERE a.folder=? AND a.missing=0
                """, [.text(folder)]).reduce(into: [:]) {
                $0[$1[0].string] = $1
            }
        }
        func index(_ files: ArraySlice<FileStamp>, _ known: [String: Row]) throws {
            for f in files {
                var sample: String?
                if let old = known[f.name] {
                    // Eviction and metadata-only rebuilds must preserve metadata read in the cloud viewer.
                    if source.isCloud && f.size < 0 { continue }
                    if !source.isCloud, old[5] != .null, f.size == old[4].integer {
                        sample = try Self.sample(f.url)
                    }
                    if (!force || source.isCloud), old[1].integer == f.size,
                        abs(old[2].double - f.mtime) < 0.000001, (source.isCloud || old[3].string == f.inode),
                        old[5] == .null || sample == old[5].string { continue }
                }
                try upsert(f, metadata: Metadata(date: f.mtime), run: run, sample: sample)
                if !source.isCloud, f.kind != .sidecar { try db.run("INSERT OR IGNORE INTO file_probe VALUES(?)", [.text(f.path)]) }
            }
            scanned += files.count
        }
        while true {
            try check()
            focus = try db.run("SELECT value FROM settings WHERE key='scanFocus'").first?[0].string
            let queued = try db.run("SELECT path,priority FROM scan_queue ORDER BY priority DESC,rowid LIMIT 32")
            if queued.isEmpty { break }
            var small = [(DirectoryInventory, Int64)]()
            var smallCount = 0
            func flushSmall() throws {
                guard !small.isEmpty else { return }
                try check()
                try db.transaction {
                    for (inv, priority) in small {
                        let known = try knownFiles(inv.path)
                        try saveChildren(inv, priority)
                        try index(inv.files[...], known)
                        try finish(inv, known)
                    }
                    try db.run("UPDATE scan_job SET processed=?", [.int(Int64(scanned))])
                }
                for (inv, _) in small {
                    progress(
                        ScanProgress(
                            scanned: scanned, folder: inv.path, finished: false, warnings: warnings,
                            directoriesChanged: !inv.children.isEmpty))
                }
                small.removeAll(keepingCapacity: true)
                smallCount = 0
            }
            var preempted = false
            for row in queued {
                try check()
                let path = row[0].string
                let priority = row[1].integer
                if Self.isIgnoredPath(path, list: ignored) {
                    try db.run("DELETE FROM scan_queue WHERE path=?", [.text(path)])
                    continue
                }
                let inv: DirectoryInventory
                do { inv = try DirectoryInventory.read(self, path: path, ignored: ignored) } catch {
                    try checkConnection()
                    warnings += 1
                    try db.transaction {
                        try db.run("UPDATE scan_job SET failed=failed+1")
                        try db.run("DELETE FROM scan_queue WHERE path=?", [.text(path)])
                    }
                    continue
                }
                if inv.files.count <= 128 {
                    small.append((inv, priority))
                    smallCount += inv.files.count
                    if smallCount >= 256 || small.count >= 16 || path.isEmpty { try flushSmall() }
                } else {
                    try flushSmall()
                    let known = try knownFiles(path)
                    let cursor = try db.run("SELECT stamp,name FROM scan_cursor WHERE folder=?", [.text(path)]).first
                    let after = cursor?[0].double == inv.stamp ? cursor?[1].string : nil
                    var first =
                        after.flatMap { name in
                            inv.files.firstIndex { name.utf8.lexicographicallyPrecedes($0.name.utf8) }
                                ?? inv.files.count
                        } ?? 0
                    if first == 0 {
                        try db.transaction { try saveChildren(inv, priority) }
                        if !inv.children.isEmpty {
                            progress(
                                ScanProgress(
                                    scanned: scanned, folder: path, finished: false, warnings: warnings,
                                    directoriesChanged: true))
                        }
                    }
                    while first < inv.files.count {
                        try check()
                        let end = min(inv.files.count, first + (first == 0 ? 128 : 512))
                        try db.transaction {
                            try index(inv.files[first..<end], known)
                            try db.run(
                                "INSERT OR REPLACE INTO scan_cursor VALUES(?,?,?)",
                                [.text(path), .real(inv.stamp), .text(inv.files[end - 1].name)])
                            try db.run("UPDATE scan_job SET processed=?", [.int(Int64(scanned))])
                        }
                        first = end
                        progress(ScanProgress(scanned: scanned, folder: path, finished: false, warnings: warnings))
                        if first < inv.files.count,
                            try !db.run("SELECT 1 FROM scan_queue WHERE priority>? LIMIT 1", [.int(priority)]).isEmpty
                        {
                            preempted = true
                            break
                        }
                    }
                    if preempted { break }
                    try db.transaction { try finish(inv, known) }
                }
                if try !db.run("SELECT 1 FROM scan_queue WHERE priority>? LIMIT 1", [.int(priority)]).isEmpty { break }
            }
            try flushSmall()
        }
        try checkConnection()
        try db.transaction {
            if warnings == 0 && !shallow {
                if scopes.isEmpty {
                    try db.run("UPDATE assets SET missing=1 WHERE seen<>? AND missing=0", [.text(run)])
                    try db.run("DELETE FROM folders WHERE seen<>?", [.text(run)])
                } else {
                    for scope in scopes {
                        let args: [SQL] = [.text(run), .text(scope + "/"), .text(scope + "0")]
                        try db.run(
                            "UPDATE assets SET missing=1 WHERE seen<>? AND missing=0 AND path>=? AND path<?", args)
                        try db.run("DELETE FROM folders WHERE seen<>? AND path>=? AND path<?", args)
                    }
                }
            }
            try db.run(
                "UPDATE assets SET owner=(SELECT owner FROM known_parts WHERE id=assets.id) WHERE id IN (SELECT id FROM known_parts)"
            )
            try db.script(
                "DELETE FROM scan_job; DELETE FROM scan_cursor; DELETE FROM settings WHERE key IN ('shallowRun','scanFocus'); INSERT OR REPLACE INTO settings VALUES('inventoried','1');"
            )
        }
        if !readOnly { try refreshReviewFolders() }
        progress(
            ScanProgress(
                scanned: scanned, folder: "", finished: !readMetadata, warnings: warnings, directoriesChanged: true))
        if readMetadata {
            try probeFiles(in: nil, cancelled: cancelled) { folder in
                progress(
                    ScanProgress(
                        scanned: scanned, folder: folder, finished: false, warnings: warnings, readingMetadata: true))
            }
            progress(ScanProgress(scanned: scanned, folder: "", finished: true, warnings: warnings))
        }
    }
    private func scanLock() throws -> Int32 {
        if transient { return -1 }
        let url = management.appendingPathComponent("scan.lock")
        try Disk.regular(url, managed: true)
        let fd = Darwin.open(url.path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw CarryError("无法取得扫描锁。") }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            Darwin.close(fd)
            throw CarryError("另一个 PhotoCarry 窗口或版本正在扫描这个图库。已有照片仍可浏览。")
        }
        return fd
    }
    public func finishMetadata(
        in folder: String? = nil, cancelled: () -> Bool = { false }, progress: (String) -> Void = { _ in }
    ) throws {
        guard !source.isCloud, try !reader.run("SELECT 1 FROM sqlite_master WHERE name='file_probe'").isEmpty,
            try !reader.run("SELECT 1 FROM file_probe LIMIT 1").isEmpty
        else { return }
        guard !readOnly || transient else { throw CarryError("请在可写图库中完成拍摄信息读取。") }
        try checkConnection()
        let fd = try scanLock()
        defer { if fd >= 0 { Darwin.close(fd) } }
        try probeFiles(in: folder, cancelled: cancelled, progress: progress)
    }
    private func probeFiles(in folder: String?, cancelled: () -> Bool, progress: (String) -> Void) throws {
        guard try !db.run("SELECT 1 FROM sqlite_master WHERE name='file_probe'").isEmpty else { return }
        let scope = folder ?? ""
        _ = try Disk.components(scope)
        let filter = scope.isEmpty ? "" : " AND q.path>=? AND q.path<?"
        let bounds: [SQL] = scope.isEmpty ? [] : [.text(scope + "/"), .text(scope + "0")]
        var last = ""
        var changedFiles = 0
        while true {
            if cancelled() { throw CancellationError() }
            let rows = try db.run(
                "SELECT q.path,a.folder,a.size,a.mtime,a.missing FROM file_probe q LEFT JOIN assets a ON a.path=q.path AND a.missing=0 WHERE q.path>?"
                    + filter + " ORDER BY q.path LIMIT 32", [.text(last)] + bounds)
            if rows.isEmpty {
                if changedFiles > 0 { throw CarryError("有 " + String(changedFiles) + " 个原件在读取时变化或无法访问。刷新索引后可继续。") }
                return
            }
            try checkConnection()
            var results = [(Row, Metadata?)]()
            for r in rows {
                if cancelled() { throw CancellationError() }
                last = r[0].string
                if r[2] == .null || r[4].integer != 0 {
                    results.append((r, nil))
                    continue
                }
                guard let url = try? sourceURL(last), let st = try? Disk.node(url),
                    let f = FileStamp(url: url, folder: r[1].string, stat: st), f.size == r[2].integer,
                    abs(f.mtime - r[3].double) < 0.000001
                else {
                    changedFiles += 1
                    continue
                }
                let m = try coordinatedRead(url) { coordinated in autoreleasepool { Metadata(f, reading: coordinated) }
                }
                results.append((r, m))
            }
            try db.transaction {
                for (r, m) in results {
                    if let m {
                        try db.run(
                            "UPDATE assets SET taken=?,lat=?,lon=?,live=? WHERE path=? AND missing=0 AND size=? AND mtime=?",
                            [.real(m.date), m.latitude, m.longitude, .text(m.live), r[0], r[2], r[3]])
                        try pairLivePhoto(m.live, in: r[1].string)
                    }
                    try db.run("DELETE FROM file_probe WHERE path=?", [r[0]])
                }
            }
            progress(rows.last![1].string)
        }
    }
    func pairLivePhoto(_ live: String, in folder: String) throws {
        guard !live.isEmpty else { return }
        let pair: [SQL] = [.text(folder), .text(live)]
        try db.run("""
            UPDATE assets SET owner=(SELECT CASE WHEN count(*)=1 THEN min(id) END FROM assets WHERE folder=? AND live=? AND kind='photo' AND missing=0)
            WHERE folder=? AND live=? AND kind='video' AND missing=0 AND id NOT IN (SELECT id FROM known_parts)
            """, pair + pair)
    }
    @discardableResult func upsert(_ f: FileStamp, metadata m: Metadata, run: String, sample: String? = nil) throws -> String {
        var fingerprint = sample
        func matchesHint(size: SQL, hash: SQL) throws -> Bool {
            guard hash != .null else { return true }
            guard f.size == size.integer else { return false }
            if fingerprint == nil { fingerprint = try Self.sample(f.url) }
            return fingerprint == hash.string
        }
        let versions = try db.run("""
            SELECT a.id,a.size,a.mtime,a.inode,a.missing,h.size,h.sample FROM assets a
            LEFT JOIN identity_hints h ON h.id=a.id WHERE a.path=? ORDER BY a.missing,a.rowid DESC
            """, [.text(f.path)])
        var id = try versions.first { row in
            if source.isCloud && (row[1].integer < 0 || f.size < 0) { return row[4].integer == 0 }
            if !source.isCloud, f.inode != "0", row[3].string != "0", row[3].string != f.inode { return false }
            if row[6] != .null { return try matchesHint(size: row[5], hash: row[6]) }
            if f.inode != "0", row[3].string == f.inode { return true }
            return row[1].integer == f.size && abs(row[2].double - f.mtime) < 0.000001
        }?[0].string
        if let current = versions.first, current[4].integer == 0, current[0].string != id {
            // Keep the old ID, marks and migration links as a missing original. A pre-fix scan may
            // already have overwritten its file stamp, but its recorded review fingerprint survives.
            try db.run("""
                UPDATE assets SET missing=1,inode=CASE WHEN inode=? THEN '0' ELSE inode END,
                    size=coalesce((SELECT size FROM identity_hints WHERE id=assets.id),size),
                    mtime=coalesce((SELECT mtime FROM identity_hints WHERE id=assets.id),mtime) WHERE id=?
                """, [.text(f.inode), current[0]])
        }
        if id == nil, f.inode != "0" {
            let candidates = try db.run("""
                SELECT a.id,a.path,a.missing,h.size,h.sample FROM assets a LEFT JOIN identity_hints h ON h.id=a.id
                WHERE a.inode=? AND a.size=? AND a.mtime=? AND a.path<>? LIMIT 2
                """, [.text(f.inode), .int(f.size), .real(f.mtime), .text(f.path)])
            if candidates.count == 1, let old = candidates.first,
                try matchesHint(size: old[3], hash: old[4]) {
                let previous = root.appendingPathComponent(old[1].string)
                if old[2].integer != 0 || (try? Disk.node(previous)).map({ String($0.st_ino) }) != f.inode {
                    id = old[0].string
                }
            }
        }
        if id == nil, !source.isCloud {
            let candidates = try db.run(
                """
                SELECT a.id,a.path,h.sample,a.missing FROM identity_hints h JOIN assets a ON a.id=h.id
                WHERE h.size=? AND h.mtime BETWEEN ? AND ? AND a.path<>? LIMIT 8
                """, [.int(f.size), .real(f.mtime - 0.001), .real(f.mtime + 0.001), .text(f.path)])
            let missing = candidates.filter {
                $0[3].integer != 0 || !Disk.fm.fileExists(atPath: root.appendingPathComponent($0[1].string).path)
            }
            if candidates.count < 8, !missing.isEmpty, let sample = try? Self.sample(f.url) {
                let matches = missing.filter { $0[2].string == sample }
                if matches.count == 1 { id = matches[0][0].string }
            }
        }
        let resolved = id ?? UUID().uuidString
        if !versions.isEmpty, !versions.contains(where: { $0[0].string == resolved }),
            try db.run("PRAGMA user_version")[0][0].integer == 1 {
            // Only a real path collision requires the new format. The caller holds a write transaction.
            try db.script("""
                DROP INDEX asset_path;
                CREATE INDEX asset_path ON assets(path);
                CREATE UNIQUE INDEX asset_present_path ON assets(path) WHERE missing=0;
                PRAGMA user_version=2;
                """)
        }
        try db.run(
            """
            INSERT INTO assets(id,path,folder,name,stem,kind,size,mtime,inode,seen,taken,lat,lon,live) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET path=excluded.path,folder=excluded.folder,name=excluded.name,stem=excluded.stem,
            kind=excluded.kind,size=excluded.size,mtime=excluded.mtime,inode=excluded.inode,seen=excluded.seen,taken=excluded.taken,
            lat=excluded.lat,lon=excluded.lon,live=excluded.live,missing=0,owner=NULL
            """,
            [
                .text(resolved), .text(f.path), .text(f.folder), .text(f.name), .text(f.stem),
                .text(f.kind.rawValue), .int(f.size), .real(f.mtime), .text(f.inode), .text(run), .real(m.date),
                m.latitude, m.longitude, .text(m.live),
            ])
        return resolved
    }
    static func sample(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let length = try file.seekToEnd()
        try file.seek(toOffset: 0)
        var hash = SHA256()
        if let head = try file.read(upToCount: 16_384) { hash.update(data: head) }
        if length > 16_384 {
            try file.seek(toOffset: length - 16_384)
            if let tail = try file.read(upToCount: 16_384) { hash.update(data: tail) }
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
    func regroup(folder: String, run: String) throws {
        // A same-name movie alone is never evidence of a Live Photo.
        try db.run(
            """
            UPDATE assets AS a SET owner=CASE
            WHEN kind='video' AND live<>'' THEN (SELECT CASE WHEN count(*)=1 THEN min(id) END FROM assets b WHERE b.folder=a.folder AND b.live=a.live AND b.kind='photo' AND b.missing=0 AND b.seen=?)
            WHEN kind IN ('raw','sidecar') THEN coalesce((SELECT CASE WHEN count(*)=1 THEN min(id) END FROM assets b WHERE b.folder=a.folder AND b.stem=a.stem AND b.kind='photo' AND b.missing=0 AND b.seen=?),
            (SELECT CASE WHEN a.kind='sidecar' AND count(*)=1 THEN min(id) END FROM assets b WHERE b.folder=a.folder AND b.stem=a.stem AND b.kind='raw' AND b.missing=0 AND b.seen=?))
            ELSE NULL END WHERE folder=? AND seen=? AND missing=0 AND (kind IN ('raw','sidecar') OR (kind='video' AND (live<>'' OR owner IS NOT NULL)))
            """, [.text(run), .text(run), .text(run), .text(folder), .text(run)])
    }
}
