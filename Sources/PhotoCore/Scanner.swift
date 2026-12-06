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
    init?(url: URL, folder: String, stat value: stat) {
        guard let kind = MediaKind.identify(url.pathExtension), value.st_mode & S_IFMT == S_IFREG else { return nil }
        self.kind = kind
        self.url = url
        self.folder = folder
        name = url.lastPathComponent
        path = folder.isEmpty ? name : folder + "/" + name
        stem = url.deletingPathExtension().lastPathComponent.lowercased()
        size = value.st_size
        mtime = Double(value.st_mtimespec.tv_sec) + Double(value.st_mtimespec.tv_nsec) / 1e9
        inode = String(value.st_ino)
    }
}

struct Metadata {
    var date: Double
    var latitude: SQL = .null
    var longitude: SQL = .null
    var live = ""
    init(_ file: FileStamp) {
        date = file.mtime
        if file.kind == .video {
            let av = AVURLAsset(url: file.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])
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
            let source = CGImageSourceCreateWithURL(
                file.url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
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
}

extension Catalog {
    public func prioritize(folder: String) throws {
        guard !readOnly || transient, !folder.isEmpty else { return }
        try db.run("UPDATE scan_queue SET priority=1 WHERE path=?", [.text(folder)])
    }

    /// Completed batches are durable. Cancellation leaves the current directory on the queue.
    public func scan(
        rebuild: Bool = false, folders requested: [String] = [], cancelled: () -> Bool = { false },
        progress: (ScanProgress) -> Void = { _ in }
    ) throws {
        guard !readOnly || transient else { throw CarryError("已索引的只读图库支持直接浏览。") }
        try checkConnection()
        var lockFile: Int32 = -1
        if !transient {
            let url = management.appendingPathComponent("scan.lock")
            try Disk.regular(url, managed: true)
            lockFile = Darwin.open(url.path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
            guard lockFile >= 0 else { throw CarryError("无法取得索引写入权限。") }
            guard flock(lockFile, LOCK_EX | LOCK_NB) == 0 else {
                Darwin.close(lockFile)
                throw CarryError("另一项扫描正在运行。")
            }
        }
        defer { if lockFile >= 0 { Darwin.close(lockFile) } }
        var scopes = requested.sorted()
        for path in scopes { _ = try Disk.components(path) }
        if rebuild || scopes.contains("") { scopes = [] }
        let requestedPaths = scopes
        scopes = requestedPaths.filter { path in !requestedPaths.contains { parent in path.hasPrefix(parent + "/") } }
        let run = try db.transaction {
            if rebuild {
                try db.run("DELETE FROM scan_queue")
                try db.run("DELETE FROM scan_job")
            }
            if let existing = try db.run("SELECT run FROM scan_job").first { return existing[0].string }
            let id = UUID().uuidString
            let pathJSON = String(decoding: try JSONEncoder().encode(scopes), as: UTF8.self)
            try db.run(
                "INSERT INTO scan_job(run,force,scope) VALUES(?,?,?)",
                [.text(id), .int(rebuild ? 1 : 0), .text(pathJSON)])
            for path in scopes.isEmpty ? [""] : scopes {
                try db.run("INSERT OR REPLACE INTO scan_queue VALUES(?,0)", [.text(path)])
            }
            return id
        }
        let persisted = try db.run("SELECT force,scope FROM scan_job")[0]
        let probeAgain = persisted[0].integer != 0
        scopes = try JSONDecoder().decode([String].self, from: Data(persisted[1].string.utf8))
        var scanned = Int(try db.run("SELECT processed FROM scan_job").first?[0].integer ?? 0)
        while let row = try db.run("SELECT path FROM scan_queue ORDER BY priority DESC,rowid LIMIT 1").first {
            if cancelled() { throw CancellationError() }
            try checkConnection()
            let folder = row[0].string
            var batch = [FileStamp]()
            var subfolders = [String]()
            var enumerationError: Error?
            var prepared = [(FileStamp, Metadata?)]()
            var firstDirectoryPublished = false
            func saveDirectories() throws {
                try db.transaction {
                    for child in subfolders {
                        let name = (child as NSString).lastPathComponent
                        try db.run(
                            "INSERT INTO folders VALUES(?,?,?,?) ON CONFLICT(path) DO UPDATE SET seen=excluded.seen",
                            [.text(child), .text(folder), .text(name), .text(run)])
                        try db.run("INSERT OR IGNORE INTO scan_queue(path) VALUES(?)", [.text(child)])
                    }
                }
                subfolders.removeAll(keepingCapacity: true)
            }
            func flush() throws {
                if cancelled() { throw CancellationError() }
                if !subfolders.isEmpty { try saveDirectories() }
                for entry in try prepare(batch, force: probeAgain) { prepared.append(entry) }
                try db.transaction {
                    for item in prepared { try upsert(item.0, metadata: item.1, run: run) }
                }
                scanned += batch.count
                progress(ScanProgress(scanned: scanned, folder: folder, finished: false, warnings: 0))
                batch.removeAll(keepingCapacity: true)
                subfolders.removeAll(keepingCapacity: true)
                prepared.removeAll(keepingCapacity: true)
            }
            do {
                let directory = try Disk.child(root, folder)
                guard
                    let walker = Disk.fm.enumerator(
                        at: directory, includingPropertiesForKeys: nil,
                        options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants, .skipsPackageDescendants],
                        errorHandler: { _, error in
                            enumerationError = error
                            return false
                        })
                else { throw CarryError("目录读取失败。") }
                for case let url as URL in walker {
                    if cancelled() { throw CancellationError() }
                    let name = url.lastPathComponent
                    if name.hasPrefix(".") || Disk.isPackage(name) { continue }
                    guard let st = try Disk.node(url) else { continue }
                    if st.st_mode & S_IFMT == S_IFDIR {
                        subfolders.append(folder.isEmpty ? name : folder + "/" + name)
                        if folder.isEmpty && !firstDirectoryPublished {
                            try saveDirectories()
                            firstDirectoryPublished = true
                            progress(ScanProgress(scanned: scanned, folder: "", finished: false, warnings: 0))
                        }
                    } else if let item = FileStamp(url: url, folder: folder, stat: st) {
                        batch.append(item)
                    }
                    if batch.count + subfolders.count >= 128 { try flush() }
                }
                try flush()
                if let error = enumerationError { throw error }
            } catch is CancellationError { throw CancellationError() } catch {
                try checkConnection()
                try db.run("UPDATE scan_job SET failed=failed+1")
            }
            try db.transaction {
                try regroup(folder: folder, run: run)
                try db.run("DELETE FROM scan_queue WHERE path=?", [.text(folder)])
                try db.run("UPDATE scan_job SET processed=?", [.int(Int64(scanned))])
            }
        }
        try checkConnection()
        let failures = Int(try db.run("SELECT failed FROM scan_job").first?[0].integer ?? 0)
        try db.transaction {
            if failures == 0 {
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
            try db.run("DELETE FROM scan_job")
        }
        progress(ScanProgress(scanned: scanned, folder: "", finished: true, warnings: failures))
    }
    private func prepare(_ batch: [FileStamp], force: Bool) throws -> [(FileStamp, Metadata?)] {
        try batch.map { file in
            let old = try db.run("SELECT size,mtime FROM assets WHERE path=?", [.text(file.path)]).first
            let same = !force && old?[0].integer == file.size && old?[1].double == file.mtime
            return (file, same ? nil : try coordinatedRead(file.url) { _ in autoreleasepool { Metadata(file) } })
        }
    }
    func upsert(_ f: FileStamp, metadata: Metadata?, run: String) throws {
        guard let m = metadata else {
            try db.run(
                "UPDATE assets SET seen=?,missing=0,inode=? WHERE path=?", [.text(run), .text(f.inode), .text(f.path)])
            return
        }
        var id = try db.run("SELECT id FROM assets WHERE path=?", [.text(f.path)]).first?[0].string
        if id == nil, f.inode != "0" {
            let candidates = try db.run(
                "SELECT id,path FROM assets WHERE inode=? AND size=? AND mtime=? LIMIT 2",
                [.text(f.inode), .int(f.size), .real(f.mtime)])
            if candidates.count == 1, let oldURL = try? sourceURL(candidates[0][1].string),
                !Disk.fm.fileExists(atPath: oldURL.path)
            {
                id = candidates[0][0].string
            } else if candidates.count == 1 {
                let old = root.appendingPathComponent(candidates[0][1].string)
                if !Disk.fm.fileExists(atPath: old.path) { id = candidates[0][0].string }
            }
        }
        if id == nil {
            let candidates = try db.run(
                """
                SELECT a.id,a.path,h.sample FROM identity_hints h JOIN assets a ON a.id=h.id
                WHERE h.size=? AND h.mtime BETWEEN ? AND ? LIMIT 8
                """, [.int(f.size), .real(f.mtime - 0.001), .real(f.mtime + 0.001)])
            let missing = candidates.filter {
                !Disk.fm.fileExists(atPath: root.appendingPathComponent($0[1].string).path)
            }
            if candidates.count < 8, !missing.isEmpty, let sample = try? Self.sample(f.url) {
                let matches = missing.filter { $0[2].string == sample }
                if matches.count == 1 { id = matches[0][0].string }
            }
        }
        try db.run(
            """
            INSERT INTO assets(id,path,folder,name,stem,kind,size,mtime,inode,seen,taken,lat,lon,live) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET path=excluded.path,folder=excluded.folder,name=excluded.name,stem=excluded.stem,
            kind=excluded.kind,size=excluded.size,mtime=excluded.mtime,inode=excluded.inode,seen=excluded.seen,taken=excluded.taken,
            lat=excluded.lat,lon=excluded.lon,live=excluded.live,missing=0,owner=NULL
            """,
            [
                .text(id ?? UUID().uuidString), .text(f.path), .text(f.folder), .text(f.name), .text(f.stem),
                .text(f.kind.rawValue),
                .int(f.size), .real(f.mtime), .text(f.inode), .text(run), .real(m.date), m.latitude, m.longitude,
                .text(m.live),
            ])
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
            WHEN kind='video' AND live<>'' THEN (SELECT CASE WHEN count(*)=1 THEN min(id) END FROM assets b WHERE b.folder=a.folder AND b.live=a.live AND b.kind='photo' AND b.seen=?)
            WHEN kind IN ('raw','sidecar') THEN coalesce((SELECT CASE WHEN count(*)=1 THEN min(id) END FROM assets b WHERE b.folder=a.folder AND b.stem=a.stem AND b.kind='photo' AND b.seen=?),
            (SELECT CASE WHEN a.kind='sidecar' AND count(*)=1 THEN min(id) END FROM assets b WHERE b.folder=a.folder AND b.stem=a.stem AND b.kind='raw' AND b.seen=?))
            ELSE NULL END WHERE folder=? AND seen=? AND (kind IN ('raw','sidecar') OR (kind='video' AND (live<>'' OR owner IS NOT NULL)))
            """, [.text(run), .text(run), .text(run), .text(folder), .text(run)])
    }
}
