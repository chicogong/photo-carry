import CoreLocation
import CryptoKit
import Darwin
import Foundation
import Photos

public struct AppleAlbum: Identifiable, Hashable, Sendable {
    public let id: String
    public let path: String
    public let isFolder: Bool
}
public struct TransferReport: Codable, Sendable {
    public var copied = 0
    public var reused = 0
    public var skipped = 0
    public var issues: [String] = []
    public var finished = false
    public init() {}
}
private func safeTitle(_ title: String?) -> String {
    let value = (title ?? "").components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters))
        .joined(separator: "_")
    let short = String(value.prefix(110)).trimmingCharacters(in: .whitespacesAndNewlines)
    if short.isEmpty || short.hasPrefix(".") || Disk.isPackage(short) {
        return "相簿_" + short.replacingOccurrences(of: ".", with: "_")
    }
    return short
}
private func diskFilename(_ raw: String) -> String {
    let cleaned = raw.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters)).joined(
        separator: "_")
    let safe = cleaned.isEmpty || cleaned.hasPrefix(".") ? "资源_" + cleaned : cleaned
    let ext = String((safe as NSString).pathExtension.prefix(20))
    var stem = (safe as NSString).deletingPathExtension
    while stem.utf8.count + ext.utf8.count > 235 { stem.removeLast() }
    return stem + (ext.isEmpty ? "" : "." + ext)
}
private func digest(_ url: URL) throws -> String {
    let f = try FileHandle(forReadingFrom: url)
    defer { try? f.close() }
    var sha = SHA256()
    while let chunk = try f.read(upToCount: 1024 * 1024), !chunk.isEmpty {
        try Task.checkCancellation()
        sha.update(data: chunk)
    }
    return sha.finalize().map { String(format: "%02x", $0) }.joined()
}

extension Catalog {
    // Reserve a unique output and journal the complete staged hash before its exclusive publication.
    func publish(
        device: String, local: String, resource: String, filename: String, folder: String,
        writer: (URL) async throws -> Void
    ) async throws -> String {
        guard !source.isCloud else { throw CarryError("请选择可写的本机或硬盘图库作为迁移目录。") }
        try requireWrite()
        let keys: [SQL] = [.text(device), .text(local), .text(resource)]
        let (relative, expectedHash) = try db.transaction {
            let record = try db.run("SELECT path,hash FROM export_jobs WHERE device=? AND local=? AND resource=?", keys).first
            var destinationFolder = folder
            if let record {
                let path = record[0].string, hash = record[1].string
                let url = try sourceURL(path)
                let exists = try Disk.node(url) != nil
                let others = try db.run("""
                    SELECT hash FROM export_jobs WHERE path=? COLLATE NOCASE AND NOT (device=? AND local=? AND resource=?)
                    """, [.text(path)] + keys)
                if !hash.isEmpty {
                    if others.isEmpty || !exists { return (path, hash) }
                    let actual = try digest(url)
                    if actual == hash { return (path, hash) }
                    guard others.contains(where: { $0[0].string == actual }) else {
                        throw CarryError("目标文件已变化，已跳过：\(path)")
                    }
                } else if !exists && others.isEmpty {
                    return (path, hash)
                }
                // A failed legacy job can share a reservation with a different, completed export.
                destinationFolder = (path as NSString).deletingLastPathComponent
            }
            let dir = try Disk.child(root, destinationFolder, createDirs: true)
            var name = diskFilename(filename)
            let stem = (name as NSString).deletingPathExtension
            let ext = (name as NSString).pathExtension
            var i = 1
            var path = destinationFolder + "/" + name
            while try Disk.node(dir.appendingPathComponent(name)) != nil ||
                !db.run("SELECT 1 FROM export_jobs WHERE path=? COLLATE NOCASE LIMIT 1", [.text(path)]).isEmpty {
                i += 1
                name = stem + " (\(i))" + (ext.isEmpty ? "" : "." + ext)
                path = destinationFolder + "/" + name
            }
            try db.run("""
                INSERT INTO export_jobs(device,local,resource,path,originalName) VALUES(?,?,?,?,?)
                ON CONFLICT(device,local,resource) DO UPDATE SET path=excluded.path,hash=''
                """, keys + [.text(path), .text(filename)])
            return (path, "")
        }
        let output = try sourceURL(relative)
        if try Disk.node(output) != nil {
            guard !expectedHash.isEmpty, try digest(output) == expectedHash else {
                throw CarryError("目标文件已变化，已跳过：\(relative)")
            }
            return relative
        }
        let staged = try managedDir("staging").appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: staged) }
        try await writer(staged)
        try Task.checkCancellation()
        let hash = try digest(staged)
        try requireWrite()
        try db.run("UPDATE export_jobs SET hash=? WHERE device=? AND local=? AND resource=?", [.text(hash)] + keys)
        _ = try sourceURL(relative)
        try Disk.publishExclusive(staged, to: output)
        return relative
    }
    func signature(_ id: String) throws -> String {
        try resources(for: id).map { "\($0.role):\($0.size):\($0.modified.bitPattern)" }.sorted().joined(separator: "|")
    }
    func report(_ value: TransferReport) throws -> URL {
        let dir = try managedDir("exports")
        let temp = dir.appendingPathComponent(UUID().uuidString + ".tmp")
        defer { try? Disk.fm.removeItem(at: temp) }
        try Disk.data(value).write(to: temp, options: .withoutOverwriting)
        let out = dir.appendingPathComponent("migration-report.json")
        try Disk.fm.replaceOrPublish(temp, at: out)
        return out
    }
}

public enum PhotoTransfer {
    private static let photos = PHPhotoLibrary.shared()
    private static let device: String = {
        let key = "photocarry.photos.installation.v1"
        if let id = UserDefaults.standard.string(forKey: key) { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: key)
        return id
    }()
    public static func authorize() async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized else {
            throw CarryError(
                status == .limited ? "当前仅能访问所选照片。迁移完整相簿需要在系统设置中允许完整照片访问。" : "照片权限尚未开启。可在系统设置中允许 PhotoCarry 访问照片。")
        }
    }
    private static func children(_ parent: PHCollectionList?) -> [PHCollection] {
        let result =
            parent.map { PHCollection.fetchCollections(in: $0, options: nil) }
            ?? PHCollection.fetchTopLevelUserCollections(with: nil)
        var resultArray = [PHCollection]()
        result.enumerateObjects { item, _, _ in resultArray.append(item) }
        return resultArray
    }
    public static func albums() -> [AppleAlbum] {
        var list = [AppleAlbum]()
        func visit(_ parent: PHCollectionList?, _ path: String) {
            let children = children(parent)
            let names = Dictionary(grouping: children, by: { safeTitle($0.localizedTitle).lowercased() })
            for child in children {
                var name = safeTitle(child.localizedTitle)
                if (names[name.lowercased()]?.count ?? 0) > 1 {
                    name += " · " + String(child.localIdentifier.prefix(8))
                }
                let full = [path, name].filter { !$0.isEmpty }.joined(separator: "/")
                if let folder = child as? PHCollectionList {
                    list.append(AppleAlbum(id: child.localIdentifier, path: full, isFolder: true))
                    visit(folder, full)
                } else if let album = child as? PHAssetCollection, album.assetCollectionType == .album {
                    list.append(AppleAlbum(id: child.localIdentifier, path: full, isFolder: false))
                }
            }
        }
        visit(nil, "")
        return list.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }
    private static func collection(at path: String, folder leafFolder: Bool, catalog cat: Catalog) async throws
        -> PHCollection
    {
        let parts = try Disk.components(path)
        guard !parts.isEmpty else { throw CarryError("需要目标集合名。") }
        var parent: PHCollectionList?
        for (i, name) in parts.enumerated() {
            let last = i == parts.count - 1
            let isFolder = (!last || leafFolder)
            let key = parts.prefix(i + 1).joined(separator: "/")
            let args: [SQL] = [.text(key), .int(isFolder ? 1 : 0)]
            let links = try cat.db.run(
                "SELECT device,local,cloud FROM collection_links WHERE path=? AND folder=?", args)
            let available = children(parent)
            var existing: PHCollection?
            for r in links {
                var ident: String?
                if r[0].string == device { ident = r[1].string }
                if ident == nil && !r[2].string.isEmpty {
                    let cid = PHCloudIdentifier(stringValue: r[2].string)
                    ident = try? photos.localIdentifierMappings(for: [cid])[cid]?.get()
                }
                if let ident { existing = available.first(where: { $0.localIdentifier == ident }) }
                if existing != nil { break }
            }
            if existing == nil && !links.isEmpty { throw CarryError("已映射的集合被移动或在此设备不可访问：" + key) }
            if existing == nil {
                let matches = available.filter { $0.localizedTitle == name }
                guard matches.count <= 1 else { throw CarryError("目标有多个同名集合：" + key) }
                existing = matches.first
            }
            let selected: PHCollection
            if let existing {
                selected = existing
            } else {
                let currentParent = parent
                if let parent, !parent.canPerform(.addContent) { throw CarryError("目标文件夹无法添加相簿：" + key) }
                var madeID: String?
                try await photos.performChanges {
                    let made: PHObjectPlaceholder?
                    if isFolder {
                        made =
                            PHCollectionListChangeRequest.creationRequestForCollectionList(withTitle: name)
                            .placeholderForCreatedCollectionList
                    } else {
                        made =
                            PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: name)
                            .placeholderForCreatedAssetCollection
                    }
                    madeID = made?.localIdentifier
                    if let currentParent, let made {
                        PHCollectionListChangeRequest(for: currentParent)?.addChildCollections([made] as NSArray)
                    }
                }
                guard let madeID else { throw CarryError("系统未返回集合标识。") }
                let made: PHCollection? =
                    isFolder
                    ? PHCollectionList.fetchCollectionLists(withLocalIdentifiers: [madeID], options: nil).firstObject
                    : PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [madeID], options: nil).firstObject
                guard let made else { throw CarryError("无法读取刚建立的集合。") }
                selected = made
            }
            guard (selected is PHCollectionList) == isFolder else { throw CarryError("同名文件夹与相簿冲突：" + key) }
            if !links.contains(where: { $0[0].string == device && $0[1].string == selected.localIdentifier }) {
                try cat.db.run(
                    "INSERT OR REPLACE INTO collection_links VALUES(?,?,?,?,?)",
                    args + [.text(device), .text(selected.localIdentifier), .text(cloud(selected.localIdentifier))])
            }
            if last { return selected }
            parent = selected as? PHCollectionList
        }
        throw CarryError("目标集合不可用。")
    }
    private static func album(at path: String, catalog: Catalog) async throws -> PHAssetCollection {
        guard let album = try await collection(at: path, folder: false, catalog: catalog) as? PHAssetCollection,
            album.canPerform(.addContent)
        else { throw CarryError("目标相簿无法添加媒体：" + path) }
        return album
    }
    private static func lookup(_ id: String) -> PHAsset? {
        PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
    }
    private static func cloud(_ id: String) -> String {
        (try? photos.cloudIdentifierMappings(forLocalIdentifiers: [id])[id]?.get().stringValue) ?? ""
    }
    private static func mapped(_ cat: Catalog, _ asset: Asset) throws -> PHAsset? {
        let rows = try cat.db.run("SELECT device,local,cloud,signature FROM photos_links WHERE id=?", [.text(asset.id)])
        guard !rows.isEmpty else { return nil }
        let sig = try cat.signature(asset.id)
        for r in rows where r[3].string == sig {
            if r[0].string == device, let found = lookup(r[1].string) { return found }
            if !r[2].string.isEmpty {
                let cid = PHCloudIdentifier(stringValue: r[2].string)
                if let local = try? photos.localIdentifierMappings(for: [cid])[cid]?.get(), let found = lookup(local) {
                    return found
                }
            }
        }
        throw CarryError("已有映射与当前原件或系统图库不匹配，已保留双方原件。")
    }
    private static func reserve(_ cat: Catalog, _ id: String, local: String, signature: String, cloud: String = "")
        throws
    {
        try cat.db.run(
            """
            INSERT INTO photos_links(id,device,local,cloud,signature) VALUES(?,?,?,?,?)
            ON CONFLICT(id,device) DO UPDATE SET local=excluded.local,cloud=excluded.cloud,signature=excluded.signature
            """, [.text(id), .text(device), .text(local), .text(cloud), .text(signature)])
    }
    private static func importOne(_ item: Asset, cat: Catalog, into albums: [PHAssetCollection]) async throws -> Bool {
        for r in try cat.resources(for: item.id) {
            let url = try cat.sourceURL(r.relativePath)
            guard let st = try Disk.node(url), st.st_size == r.size,
                abs(Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9 - r.modified) < 0.000001
            else {
                throw CarryError("硬盘原件已变化，请刷新索引。")
            }
        }
        if let existing = try mapped(cat, item) {
            let current = PHAssetCollection.fetchAssetCollectionsContaining(existing, with: .album, options: nil)
            var ids = Set<String>()
            current.enumerateObjects { a, _, _ in ids.insert(a.localIdentifier) }
            let missing = albums.filter { !ids.contains($0.localIdentifier) }
            if !missing.isEmpty {
                try await photos.performChanges {
                    for album in missing {
                        PHAssetCollectionChangeRequest(for: album)?.addAssets([existing] as NSArray)
                    }
                }
            }
            return false
        }
        let sig = try cat.signature(item.id)
        let parts = try cat.resources(for: item.id).filter { $0.kind != .sidecar }.map {
            r -> (PHAssetResourceType, URL, String) in
            let type: PHAssetResourceType =
                r.role == "pairedVideo"
                ? .pairedVideo : (r.role == "alternatePhoto" ? .alternatePhoto : (r.kind == .video ? .video : .photo))
            let url = try cat.sourceURL(r.relativePath)
            guard let st = try Disk.node(url), st.st_size == r.size,
                abs(Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9 - r.modified) < 0.000001
            else { throw CarryError("源文件已变化，请刷新索引。") }
            return (type, url, r.originalFilename ?? url.lastPathComponent)
        }
        guard !parts.isEmpty,
            PHAssetCreationRequest.supportsAssetResourceTypes(parts.map { NSNumber(value: $0.0.rawValue) })
        else { throw CarryError("系统不支持这一组媒体资源。") }
        // A durable intent prevents a duplicate if power is lost between the Photos and SQLite commits.
        try reserve(cat, item.id, local: "intent-" + UUID().uuidString, signature: sig)
        var created: String?
        var journalError: Error?
        do {
            try await photos.performChanges {
                let request = PHAssetCreationRequest.forAsset()
                guard let placeholder = request.placeholderForCreatedAsset else { return }
                created = placeholder.localIdentifier
                do { try reserve(cat, item.id, local: placeholder.localIdentifier, signature: sig) } catch {
                    journalError = error
                    return
                }
                for (type, url, filename) in parts {
                    let options = PHAssetResourceCreationOptions()
                    options.shouldMoveFile = false
                    options.originalFilename = filename
                    request.addResource(with: type, fileURL: url, options: options)
                }
                request.creationDate = item.captureDate
                request.isFavorite = item.favorite
                if let lat = item.latitude, let lon = item.longitude {
                    request.location = CLLocation(latitude: lat, longitude: lon)
                }
                for album in albums { PHAssetCollectionChangeRequest(for: album)?.addAssets([placeholder] as NSArray) }
            }
        } catch {
            // A failed Photos transaction created no asset. Release the intent for a retry.
            try cat.db.run("DELETE FROM photos_links WHERE id=? AND device=?", [.text(item.id), .text(device)])
            throw error
        }
        if let journalError { throw journalError }
        guard let created else { throw CarryError("系统未返回媒体标识，请核对迁移报告。") }
        try reserve(cat, item.id, local: created, signature: sig, cloud: cloud(created))
        return true
    }
    private static func transferLock(_ cat: Catalog) throws -> Int32 {
        guard !cat.source.isCloud else { throw CarryError("相册迁移需要本机或硬盘图库。") }
        try cat.requireWrite()
        let path = cat.management.appendingPathComponent("migration.lock")
        try Disk.regular(path, managed: true)
        let fd = Darwin.open(path.path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw CarryError("无法写入迁移日志。") }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            Darwin.close(fd)
            throw CarryError("已有迁移正在运行。")
        }
        return fd
    }
    public static func importFolder(
        _ folder: String, target: String, catalog cat: Catalog, progress: @escaping (Int) -> Void
    ) async throws -> TransferReport {
        try await authorize()
        let fd = try transferLock(cat)
        defer { Darwin.close(fd) }
        _ = try Disk.components(folder)
        _ = try Disk.components(target)
        guard !target.isEmpty else { throw CarryError("需要目标文件夹名。") }
        if try cat.startupWork() == .inventory {
            try cat.scan(includeMetadata: false, cancelled: { Task.isCancelled })
        }
        try cat.finishMetadata(in: folder, cancelled: { Task.isCancelled })
        var report = TransferReport()
        var cache = [String: PHAssetCollection]()
        defer { if !report.finished { _ = try? cat.report(report) } }
        // Keyset traversal stays stable as PhotoKit mappings are added.
        var folderCursor = ""
        while true {
            try Task.checkCancellation()
            let emptyLeaves = try cat.db.run(
                """
                SELECT d.path FROM folders d WHERE d.path>? AND (d.path=? OR (d.path>=? AND d.path<?) OR ?='')
                AND NOT EXISTS(SELECT 1 FROM folders child WHERE child.parent=d.path)
                AND NOT EXISTS(SELECT 1 FROM assets a WHERE a.folder=d.path AND a.missing=0)
                ORDER BY d.path LIMIT 120
                """, [.text(folderCursor), .text(folder), .text(folder + "/"), .text(folder + "0"), .text(folder)])
            for leaf in emptyLeaves {
                try Task.checkCancellation()
                try cat.checkConnection()
                folderCursor = leaf[0].string
                let suffix =
                    folder.isEmpty
                    ? folderCursor : String(folderCursor.dropFirst(min(folderCursor.count, folder.count + 1)))
                let path = [target, suffix].filter { !$0.isEmpty }.joined(separator: "/")
                do { _ = try await collection(at: path, folder: true, catalog: cat) } catch {
                    report.issues.append(path + " · " + error.localizedDescription)
                }
            }
            if emptyLeaves.count < 120 { break }
        }
        var last = ""
        while true {
            try Task.checkCancellation()
            try cat.checkConnection()
            let rows = try cat.db.run(
                """
                SELECT id,path FROM assets INDEXED BY asset_path WHERE path>? AND owner IS NULL AND kind!='sidecar' AND missing=0
                 AND (folder=? OR (folder>=? AND folder<?) OR ?='') ORDER BY path LIMIT 100
                """, [.text(last), .text(folder), .text(folder + "/"), .text(folder + "0"), .text(folder)])
            for row in rows {
                try Task.checkCancellation()
                try cat.checkConnection()
                last = row[1].string
                guard let item = try cat.asset(id: row[0].string) else { continue }
                if item.review == "pending" {
                    report.skipped += 1
                    continue
                }
                do {
                    var targets = [PHAssetCollection]()
                    for path in try cat.targetAlbums(for: item, folder: folder, target: target) {
                        if cache[path] == nil { cache[path] = try await album(at: path, catalog: cat) }
                        if let a = cache[path] { targets.append(a) }
                    }
                    if try await importOne(item, cat: cat, into: targets) {
                        report.copied += 1
                    } else {
                        report.reused += 1
                    }
                } catch is CancellationError { throw CancellationError() } catch {
                    report.issues.append("\(last) · \(error.localizedDescription)")
                }
                progress(report.copied + report.reused + report.issues.count)
            }
            if rows.count < 100 { break }
        }
        report.finished = true
        _ = try cat.report(report)
        return report
    }
    public static func export(
        _ selection: AppleAlbum, catalog cat: Catalog, network: Bool, progress: @escaping (Int) -> Void
    ) async throws -> TransferReport {
        try await authorize()
        let fd = try transferLock(cat)
        defer { Darwin.close(fd) }
        var report = TransferReport()
        defer { if !report.finished { _ = try? cat.report(report) } }
        let chosen = albums().filter {
            $0.id == selection.id || (selection.isFolder && $0.path.hasPrefix(selection.path + "/"))
        }
        guard !chosen.isEmpty else { throw CarryError("来源相簿已变化，请重新选择。") }
        for node in chosen {
            try Task.checkCancellation()
            try cat.checkConnection()
            let components = node.path.split(separator: "/").map(String.init)
            let directAlbum = !node.isFolder && components.count > 1 && components.last == "本层照片"
            let diskPath = "Apple 相册/" + (directAlbum ? components.dropLast().joined(separator: "/") : node.path)
            _ = try Disk.child(cat.root, diskPath, createDirs: true)
            if node.isFolder { continue }
            try cat.db.run("INSERT OR IGNORE INTO albums VALUES(?)", [.text(node.path)])
            guard
                let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [node.id], options: nil)
                    .firstObject
            else { continue }
            let assets = PHAsset.fetchAssets(in: album, options: nil)
            for index in 0..<assets.count {
                try Task.checkCancellation()
                try cat.checkConnection()
                let source = assets.object(at: index)
                do {
                    if try await exportOne(source, album: node.path, folder: diskPath, cat: cat, network: network) {
                        report.copied += 1
                    } else {
                        report.reused += 1
                    }
                } catch is CancellationError { throw CancellationError() } catch {
                    report.issues.append("\(node.path) / \(source.localIdentifier) · \(error.localizedDescription)")
                }
                progress(report.copied + report.reused + report.issues.count)
            }
        }
        report.finished = true
        _ = try cat.report(report)
        return report
    }
    private static func exportOne(_ source: PHAsset, album: String, folder: String, cat: Catalog, network: Bool)
        async throws -> Bool
    {
        let local = source.localIdentifier
        let cloudID = cloud(local)
        if let row = try cat.db.run(
            "SELECT id,signature FROM photos_links WHERE (device=? AND local=?) OR (cloud<>'' AND cloud=?) LIMIT 1",
            [.text(device), .text(local), .text(cloudID)]
        ).first {
            let id = row[0].string
            let resources = try cat.resources(for: id)
            guard !resources.isEmpty, try cat.signature(id) == row[1].string else { throw CarryError("映射原件已变化，请核对。") }
            for r in resources {
                let url = try cat.sourceURL(r.relativePath)
                guard let st = try Disk.node(url), st.st_size == r.size,
                    abs(Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9 - r.modified) < 0.000001
                else { throw CarryError("硬盘原件已变化，请核对。") }
            }
            try cat.db.run("INSERT OR IGNORE INTO memberships VALUES(?,?)", [.text(album), .text(id)])
            return false
        }
        let resources = PHAssetResource.assetResources(for: source).filter {
            [.photo, .video, .pairedVideo, .alternatePhoto, .adjustmentData].contains($0.type)
        }
        guard let primary = resources.first(where: { $0.type == .photo || $0.type == .video }) else {
            throw CarryError("此媒体无可导出的原始资源。")
        }
        var files = [(PHAssetResource, String)]()
        for (index, r) in resources.enumerated() {
            let filename = r.originalFilename
            let path = try await cat.publish(
                device: device, local: local, resource: "\(r.type.rawValue)-\(index)-\(filename)", filename: filename,
                folder: folder
            ) { temp in
                let options = PHAssetResourceRequestOptions()
                options.isNetworkAccessAllowed = network
                try await PHAssetResourceManager.default().writeData(for: r, toFile: temp, options: options)
            }
            files.append((r, path))
        }
        var primaryID: String?
        var otherIDs = [String]()
        try cat.db.transaction {
            for (r, path) in files {
                let url = try cat.sourceURL(path)
                let publishedFolder = (path as NSString).deletingLastPathComponent
                guard let st = try Disk.node(url), let f = FileStamp(url: url, folder: publishedFolder, stat: st) else {
                    if r === primary { throw CarryError("原件格式尚不能索引：\(path)") }
                    continue
                }
                var metadata = Metadata(f, reading: url)
                metadata.date = source.creationDate?.timeIntervalSince1970 ?? metadata.date
                if let loc = source.location {
                    metadata.latitude = .real(loc.coordinate.latitude)
                    metadata.longitude = .real(loc.coordinate.longitude)
                }
                let id = try cat.upsert(f, metadata: metadata, run: "export")
                if r === primary { primaryID = id } else { otherIDs.append(id) }
            }
            guard let id = primaryID else { throw CarryError("无法记录导出映射。") }
            for other in otherIDs {
                try cat.db.run("UPDATE assets SET owner=? WHERE id=?", [.text(id), .text(other)])
                try cat.db.run("INSERT OR REPLACE INTO known_parts VALUES(?,?)", [.text(other), .text(id)])
            }
            try cat.db.run("INSERT OR IGNORE INTO flags VALUES(?,?, '')", [.text(id), .int(source.isFavorite ? 1 : 0)])
            try cat.db.run("INSERT OR IGNORE INTO memberships VALUES(?,?)", [.text(album), .text(id)])
            try reserve(cat, id, local: local, signature: try cat.signature(id), cloud: cloudID)
        }
        return true
    }
}
