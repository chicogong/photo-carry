import Foundation

public struct ImportItem: Codable, Sendable {
    public let id: String
    public let relativePath: String
    public let albums: [String]
    public let resources: [Resource]
    public let status: String
}
public struct ImportPreview: Codable, Sendable {
    public let total: Int
    public let mapped: Int
    public let skippedPending: Int
    public let examples: [ImportItem]
}

extension Catalog {
    public func previewImport(folder: String, target: String, examples: Int = 8) throws -> ImportPreview {
        _ = try Disk.components(folder)
        _ = try Disk.components(target)
        let eligible =
            " " + """
                FROM assets a LEFT JOIN flags f ON f.id=a.id WHERE a.owner IS NULL AND a.kind!='sidecar' AND a.missing=0
                AND (a.folder=? OR (a.folder>=? AND a.folder<?) OR ?='')
                """
        let args: [SQL] = [.text(folder), .text(folder + "/"), .text(folder + "0"), .text(folder)]
        let r = try db.run(
            """
            SELECT count(*),coalesce(sum(f.review='pending'),0),
            coalesce(sum(coalesce(f.review,'')!='pending' AND EXISTS(SELECT 1 FROM photos_links p WHERE p.id=a.id)),0)
            """ + eligible, args
        ).first!
        var rows = [ImportItem]()
        if examples > 0 {
            let sample = try db.run(
                "SELECT a.id" + eligible + " AND coalesce(f.review,'')!='pending' ORDER BY a.path LIMIT ?",
                args + [.int(Int64(examples))])
            for entry in sample {
                guard let asset = try asset(id: entry[0].string) else { continue }
                let paths = try targetAlbums(for: asset, folder: folder, target: target)
                let mapped = try !db.run("SELECT 1 FROM photos_links WHERE id=? LIMIT 1", [.text(asset.id)]).isEmpty
                rows.append(
                    ImportItem(
                        id: asset.id, relativePath: asset.relativePath, albums: paths,
                        resources: try resources(for: asset.id), status: mapped ? "checkMapping" : "copy"))
            }
        }
        return ImportPreview(
            total: Int(r[0].integer - r[1].integer), mapped: Int(r[2].integer), skippedPending: Int(r[1].integer),
            examples: rows)
    }
    func targetAlbums(for asset: Asset, folder: String, target: String) throws -> [String] {
        let originals = try db.run("SELECT album FROM memberships WHERE asset=? ORDER BY album", [.text(asset.id)])
        if !originals.isEmpty {
            return originals.map { row in
                let path = row[0].string
                return path == target || path.hasPrefix(target + "/")
                    ? path : [target, path].filter { !$0.isEmpty }.joined(separator: "/")
            }
        }
        let suffix =
            folder.isEmpty
            ? asset.folder : (asset.folder == folder ? "" : String(asset.folder.dropFirst(folder.count + 1)))
        return [[target, suffix, "本层照片"].filter { !$0.isEmpty }.joined(separator: "/")]
    }

    /// A temporary file in the private exports directory is published only after all JSON is written.
    public func exportManifest(pendingOnly: Bool = false) throws -> URL {
        try requireWrite()
        try finishMetadata()
        let dir = try managedDir("exports")
        let name = pendingOnly ? "pending.json" : "manifest.json"
        let final = dir.appendingPathComponent(name)
        try Disk.regular(final, managed: true)
        let temp = dir.appendingPathComponent(UUID().uuidString + ".tmp")
        guard Disk.fm.createFile(atPath: temp.path, contents: nil) else { throw CarryError("无法写入清单。") }
        defer { try? Disk.fm.removeItem(at: temp) }
        let output = try FileHandle(forWritingTo: temp)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        func write(_ s: String) throws { try output.write(contentsOf: Data(s.utf8)) }
        func value<T: Encodable>(_ item: T) throws { try output.write(contentsOf: encoder.encode(item)) }
        struct Record: Encodable {
            let asset: Asset
            let resources: [Resource]
            let albums: [String]
            let applePhotos: [[String: String]]
        }
        // Serialize a consistent catalog snapshot without holding the live writer during JSON encoding.
        let snapshot = dir.appendingPathComponent(UUID().uuidString + ".sqlite")
        defer { try? Disk.fm.removeItem(at: snapshot) }
        try db.snapshot(to: snapshot)
        let reader = try Database(snapshot.path, readOnly: true)
        try write("{\"schemaVersion\":1,\"libraryId\":")
        try value(info.libraryId)
        try write(",\"libraryName\":")
        try value(info.libraryName)
        try write(",\"folders\":[")
        var last = ""
        var first = true
        while true {
            let rows = try reader.run("SELECT path FROM folders WHERE path>? ORDER BY path LIMIT 512", [.text(last)])
            for r in rows {
                if !first { try write(",") }
                first = false
                last = r[0].string
                try value(last)
            }
            if rows.count < 512 { break }
        }
        try write("],\"albums\":[")
        struct Album: Encodable {
            let path: String
            let name: String
            let parentPath: String?
            let applePhotos: [[String: String]]
        }
        last = ""
        first = true
        while true {
            let rows = try reader.run(
                """
                SELECT path FROM (SELECT path FROM albums UNION SELECT path FROM folders UNION SELECT path FROM collection_links)
                WHERE path>? ORDER BY path LIMIT 512
                """, [.text(last)])
            for r in rows {
                let path = r[0].string
                let parts = path.split(separator: "/").map(String.init)
                let ids = try reader.run(
                    "SELECT device,local,cloud,folder FROM collection_links WHERE path=?", [.text(path)]
                ).map {
                    [
                        "device": $0[0].string, "localIdentifier": $0[1].string, "cloudIdentifier": $0[2].string,
                        "type": $0[3].integer == 1 ? "folder" : "album",
                    ]
                }
                if !first { try write(",") }
                first = false
                last = path
                try value(
                    Album(
                        path: path, name: parts.last ?? path,
                        parentPath: parts.count > 1 ? parts.dropLast().joined(separator: "/") : nil, applePhotos: ids))
            }
            if rows.count < 512 { break }
        }
        try write("],\"assets\":[")
        last = ""
        var lastID = ""
        first = true
        while true {
            let filter = pendingOnly ? " AND f.review='pending'" : ""
            let rows = try reader.run(
                """
                SELECT a.id,a.path,a.folder,a.name,a.kind,a.size,a.mtime,a.taken,a.lat,a.lon,coalesce(f.favorite,0),coalesce(f.review,''),a.missing
                FROM assets a LEFT JOIN flags f ON a.id=f.id WHERE a.owner IS NULL AND a.kind!='sidecar' AND (a.path,a.id)>(?,?)
                """ + filter + " ORDER BY a.path,a.id LIMIT 256", [.text(last), .text(lastID)])
            for r in rows {
                let a = Asset(r)
                last = a.relativePath
                lastID = a.id
                let parts = try reader.run(
                    "SELECT path,kind,size,mtime,id,(SELECT originalName FROM export_jobs e WHERE e.path=assets.path LIMIT 1) FROM assets WHERE id=? OR owner=? ORDER BY path",
                    [.text(a.id), .text(a.id)]
                ).map { v in
                    let k = MediaKind(rawValue: v[1].string) ?? .sidecar
                    return Resource(
                        relativePath: v[0].string, kind: k, size: v[2].integer, modified: v[3].double,
                        role: v[4].string == a.id
                            ? "original" : (k == .video ? "pairedVideo" : (k == .raw ? "alternatePhoto" : "sidecar")),
                        originalFilename: v[5] == .null ? nil : v[5].string)
                }
                let albums = try reader.run("SELECT album FROM memberships WHERE asset=? ORDER BY album", [.text(a.id)])
                    .map { $0[0].string }
                let maps = try reader.run("SELECT device,local,cloud FROM photos_links WHERE id=?", [.text(a.id)]).map {
                    ["device": $0[0].string, "localIdentifier": $0[1].string, "cloudIdentifier": $0[2].string]
                }
                if !first { try write(",") }
                first = false
                try value(
                    Record(asset: a, resources: parts, albums: albums.isEmpty ? [a.folder] : albums, applePhotos: maps))
            }
            if rows.count < 256 { break }
        }
        try write("]}")
        try output.synchronize()
        try output.close()
        try FileManager.default.replaceOrPublish(temp, at: final)
        return final
    }
}
extension FileManager {
    func replaceOrPublish(_ temp: URL, at final: URL) throws {
        try Disk.regular(final, managed: true)
        guard Darwin.rename(temp.path, final.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
