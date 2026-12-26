import Darwin
import Foundation
import ImageIO

/// A navigable sidebar entry representing an internal directory symlink, shortcut mirror folder, or Apple album.
public struct RelationCollection: Identifiable, Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable { case directoryAlias, mirrorFolder, album }
    public let kind: Kind
    public let title: String
    public let targetPath: String
    public let count: Int
    public var id: String { kind.rawValue + "|" + targetPath }
}

/// A dangling file symlink inside a shortcut/mirror directory whose target original is gone.
public struct BrokenShortcut: Identifiable, Hashable, Sendable {
    public let folder: String
    public let name: String
    public let relativePath: String
    public let target: String
    public var id: String { relativePath }
}

/// Complete relationship summary for a single asset: resources, album memberships, and shortcut references.
public struct AssetRelations: Sendable {
    public let resources: [Resource]
    public let albums: [String]
    public let shortcutFolders: [String]
    public let linkedDevices: Int
    public let pixelSize: (width: Int, height: Int)?
}

extension Catalog {
    static func createLinkTables(_ connection: Database, temporary: Bool) throws {
        let kind = temporary ? "TEMP " : ""
        try connection.script(
            """
            CREATE \(kind)TABLE IF NOT EXISTS folder_links(folder TEXT,target TEXT,PRIMARY KEY(folder,target)) WITHOUT ROWID;
            CREATE \(kind)TABLE IF NOT EXISTS link_stamps(folder TEXT PRIMARY KEY,stamp REAL NOT NULL);
            CREATE \(kind)TABLE IF NOT EXISTS folder_aliases(alias TEXT PRIMARY KEY,target TEXT NOT NULL) WITHOUT ROWID;
            """)
        if temporary, try !connection.run("SELECT 1 FROM main.sqlite_master WHERE name='link_stamps'").isEmpty {
            try connection.script(
                """
                INSERT INTO temp.folder_links SELECT * FROM main.folder_links;
                INSERT INTO temp.link_stamps SELECT * FROM main.link_stamps;
                """)
        }
        if temporary, try !connection.run("SELECT 1 FROM main.sqlite_master WHERE name='folder_aliases'").isEmpty {
            try connection.script("INSERT INTO temp.folder_aliases SELECT * FROM main.folder_aliases;")
        }
    }

    // Filter internal targets before looking up each original. A companion inside the
    // subtree can still belong to a primary that was subsequently moved outside it.
    func externalTargetPaths(_ folder: String) -> (query: String, args: [SQL]) {
        let bounds: [SQL] = [.text(folder + "/"), .text(folder + "0")]
        return ("""
            SELECT l.target FROM folder_links l WHERE (l.folder=? OR (l.folder>=? AND l.folder<?))
            AND (l.target<? OR l.target>=? OR l.target IN (
                SELECT part.path FROM assets part INDEXED BY asset_owner
                CROSS JOIN assets parent ON parent.id=part.owner
                WHERE part.owner IS NOT NULL AND part.missing=0 AND part.path>=? AND part.path<? AND (parent.path<? OR parent.path>=?)))
            """, [.text(folder)] + bounds + bounds + bounds + bounds)
    }

    func hasFolderLinks(_ folder: String?) throws -> Bool {
        guard let folder, !folder.isEmpty else { return false }
        let targets = externalTargetPaths(folder)
        return try !linkDB.run(targets.query + " LIMIT 1", targets.args).isEmpty
    }

    /// Resolve file links lexically. Reading the original still goes through sourceURL's directory and file checks.
    private func targetPath(_ text: String, from folder: String) -> String? {
        var parts: [Substring]
        let path: Substring
        if text.hasPrefix("/") {
            guard text.hasPrefix(root.path + "/") else { return nil }
            path = text.dropFirst(root.path.count + 1)
            parts = []
        } else {
            path = text[...]
            parts = folder.split(separator: "/")
        }
        for part in path.split(separator: "/") {
            if part == "." { continue }
            if part == ".." {
                guard !parts.isEmpty else { return nil }
                parts.removeLast()
            } else {
                guard !part.hasPrefix("."), !Disk.isPackage(String(part)) else { return nil }
                parts.append(part)
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: "/")
    }

    /// Only the selected subtree is inspected. Each completed directory is cached by its modification time.
    @discardableResult public func prepareFolderLinks(_ folder: String, changed: () -> Void = {}) throws -> Bool {
        guard !source.isCloud, !folder.isEmpty else { return false }
        let range: [SQL] = [.text(folder + "/"), .text(folder + "0")]
        let dirs =
            [folder]
            + (try reader.run("SELECT path FROM folders WHERE path>=? AND path<? ORDER BY path", range)).map {
                $0[0].string
            }
        let indexed = try linkDB.run(
            "SELECT folder,stamp FROM link_stamps WHERE folder=? OR (folder>=? AND folder<?)", [.text(folder)] + range)
        let stamps = Dictionary(uniqueKeysWithValues: indexed.map { ($0[0].string, $0[1].double) })
        let live = Set(dirs)
        let stale = stamps.keys.filter { !live.contains($0) }
        return try scanLinkDirectories(dirs, stamps: stamps, staleFolders: stale, changed: changed)
    }

    private func scanLinkDirectories(
        _ dirs: [String], stamps: [String: Double], staleFolders: [String], changed: () -> Void
    ) throws -> Bool {
        var modified = false
        for old in staleFolders {
            try linkDB.transaction {
                try linkDB.run("DELETE FROM folder_links WHERE folder=?", [.text(old)])
                try linkDB.run("DELETE FROM link_stamps WHERE folder=?", [.text(old)])
            }
            modified = true
            changed()
        }
        for path in dirs where !path.isEmpty {
            try Task.checkCancellation()
            guard let dir = try? Disk.child(root, path), let st = try Disk.node(dir) else { continue }
            let stamp = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9
            if stamps[path] == stamp { continue }
            guard let stream = opendir(dir.path) else { continue }
            let targets: Set<String> = try {
                defer { closedir(stream) }
                var result = Set<String>()
                while let entry = readdir(stream) {
                    try Task.checkCancellation()
                    let type = Int32(entry.pointee.d_type)
                    if type != DT_LNK && type != DT_UNKNOWN { continue }
                    let name = withUnsafeBytes(of: &entry.pointee.d_name) {
                        String(cString: $0.baseAddress!.assumingMemoryBound(to: CChar.self))
                    }
                    guard !name.hasPrefix("."), MediaKind.identify((name as NSString).pathExtension) != nil,
                        let raw = try? FileManager.default.destinationOfSymbolicLink(
                            atPath: dir.appendingPathComponent(name).path),
                        let target = targetPath(raw, from: path)
                    else { continue }
                    result.insert(target)
                }
                return result
            }()
            try Task.checkCancellation()
            let encoded = String(decoding: try JSONEncoder().encode(targets), as: UTF8.self)
            try linkDB.transaction {
                try linkDB.run("DELETE FROM folder_links WHERE folder=?", [.text(path)])
                if !targets.isEmpty {
                    try linkDB.run(
                        "INSERT INTO folder_links SELECT ?,value FROM json_each(?)", [.text(path), .text(encoded)])
                }
                try linkDB.run("INSERT OR REPLACE INTO link_stamps VALUES(?,?)", [.text(path), .real(stamp)])
            }
            if !targets.isEmpty || stamps[path] != nil {
                modified = true
                changed()
            }
        }
        return modified
    }

    /// Resolve internal directory symlinks cleanly without scanning linked subtrees as duplicate assets.
    public func prepareDirectoryAliases(at parents: [String] = [""]) throws {
        guard !source.isCloud else { return }
        var aliases = [(String, String)]()
        var cleared = [String]()
        for parent in parents {
            try Task.checkCancellation()
            guard let dir = parent.isEmpty ? root : (try? Disk.child(root, parent)),
                let stream = opendir(dir.path)
            else { continue }
            defer { closedir(stream) }
            cleared.append(parent)
            while let entry = readdir(stream) {
                try Task.checkCancellation()
                let type = Int32(entry.pointee.d_type)
                if type != DT_LNK && type != DT_UNKNOWN { continue }
                let name = withUnsafeBytes(of: &entry.pointee.d_name) {
                    String(cString: $0.baseAddress!.assumingMemoryBound(to: CChar.self))
                }
                guard !name.hasPrefix("."), !Disk.isPackage(name) else { continue }
                let entryURL = dir.appendingPathComponent(name)
                guard let st = try? Disk.node(entryURL), (st.st_mode & S_IFMT) == S_IFLNK,
                    let raw = try? Disk.fm.destinationOfSymbolicLink(atPath: entryURL.path),
                    let target = targetPath(raw, from: parent),
                    let resolvedURL = try? Disk.child(root, target),
                    let targetStat = try? Disk.node(resolvedURL), (targetStat.st_mode & S_IFMT) == S_IFDIR,
                    !(parent.isEmpty && Self.isReviewDirectory(resolvedURL, libraryID: info.libraryId))
                else { continue }
                let alias = parent.isEmpty ? name : parent + "/" + name
                aliases.append((alias, target))
            }
        }
        guard !cleared.isEmpty else { return }
        try linkDB.transaction {
            for parent in cleared {
                if parent.isEmpty {
                    try linkDB.run("DELETE FROM folder_aliases WHERE instr(alias,'/')=0")
                } else {
                    try linkDB.run(
                        "DELETE FROM folder_aliases WHERE alias>=? AND alias<? AND instr(substr(alias,?),'/')=0",
                        [.text(parent + "/"), .text(parent + "0"), .int(Int64(parent.count + 2))])
                }
            }
            for (alias, target) in aliases {
                try linkDB.run("INSERT OR REPLACE INTO folder_aliases VALUES(?,?)", [.text(alias), .text(target)])
            }
        }
    }

    public func directoryAliases() throws -> [(alias: String, target: String)] {
        try linkDB.run("SELECT alias,target FROM folder_aliases ORDER BY alias").map { ($0[0].string, $0[1].string) }
    }

    public func linkedCollectionFolders(limit: Int = 256) throws -> [(folder: String, count: Int)] {
        let linkCount = Int((try? linkDB.run("SELECT count(*) FROM folder_links").first?.first?.integer) ?? 0)
        if linkCount > 10_000 {
            return try linkDB.run(
                """
                SELECT folder,count(*) AS total
                FROM folder_links
                WHERE folder NOT LIKE 'PhotoCarry 整理%'
                GROUP BY folder HAVING total>0 ORDER BY folder LIMIT ?
                """, [.int(Int64(limit))]
            ).map { ($0[0].string, Int($0[1].integer)) }
        }
        return try linkDB.run(
            """
            SELECT l.folder,count(DISTINCT coalesce(b.owner,b.id)) AS total
            FROM folder_links l
            JOIN assets b ON b.path=l.target AND b.missing=0
            WHERE b.kind!='sidecar' AND l.folder NOT LIKE 'PhotoCarry 整理%'
            GROUP BY l.folder HAVING total>0 ORDER BY l.folder LIMIT ?
            """, [.int(Int64(limit))]
        ).map { ($0[0].string, Int($0[1].integer)) }
    }

    /// Map each target relative path to sorted distinct shortcut/mirror folders referencing it.
    public func referencingMap(for targetPaths: [String]) throws -> [String: [String]] {
        let unique = Array(Set(targetPaths.filter { !$0.isEmpty }))
        guard !unique.isEmpty else { return [:] }
        var map = [String: Set<String>]()
        let chunkSize = 400
        for start in stride(from: 0, to: unique.count, by: chunkSize) {
            let chunk = Array(unique[start..<min(start + chunkSize, unique.count)])
            let placeholders = chunk.map { _ in "?" }.joined(separator: ",")
            let rows = try linkDB.run(
                "SELECT target,folder FROM folder_links WHERE target IN (\(placeholders)) AND folder NOT LIKE 'PhotoCarry 整理%' ORDER BY folder",
                chunk.map { .text($0) }
            )
            for row in rows {
                map[row[0].string, default: []].insert(row[1].string)
            }
        }
        return map.mapValues { $0.sorted() }
    }

    public func referencingFolders(for targetPaths: [String]) throws -> [String] {
        Array(Set(try referencingMap(for: targetPaths).values.flatMap { $0 })).sorted()
    }

    public func albumCollections(limit: Int = 256) throws -> [(album: String, count: Int)] {
        guard try !reader.run("SELECT 1 FROM memberships LIMIT 1").isEmpty else { return [] }
        return try reader.run(
            """
            SELECT m.album,count(DISTINCT a.id) AS total
            FROM memberships m CROSS JOIN assets a ON a.id=m.asset
            WHERE a.owner IS NULL AND a.kind!='sidecar' AND a.missing=0
            GROUP BY m.album HAVING total>0 ORDER BY m.album LIMIT ?
            """, [.int(Int64(limit))]
        ).map { ($0[0].string, Int($0[1].integer)) }
    }

    public func collections(limit: Int = 512) throws -> [RelationCollection] {
        var raw = [(kind: RelationCollection.Kind, path: String, count: Int)]()
        let aliases = try directoryAliases()
        for item in aliases {
            var s = Selection()
            s.folder = item.target
            raw.append((.directoryAlias, item.target, try self.count(s)))
        }
        let aliasByTarget = Dictionary(aliases.map { ($0.target, ($0.alias as NSString).lastPathComponent) }, uniquingKeysWith: { a, _ in a })
        for item in try linkedCollectionFolders(limit: limit) {
            raw.append((.mirrorFolder, item.folder, item.count))
        }
        for item in try albumCollections(limit: limit) {
            raw.append((.album, item.album, item.count))
        }
        let leafCounts = Dictionary(grouping: raw) { item -> String in
            if item.kind == .directoryAlias, let name = aliasByTarget[item.path] { return name }
            return (item.path as NSString).lastPathComponent
        }.mapValues(\.count)
        return raw.map { item in
            let leaf = (item.kind == .directoryAlias ? aliasByTarget[item.path] : nil) ?? (item.path as NSString).lastPathComponent
            let title: String
            if (leafCounts[leaf] ?? 0) > 1 {
                let parent = ((item.path as NSString).deletingLastPathComponent as NSString).lastPathComponent
                title = parent.isEmpty || parent == "." ? leaf : "\(parent) / \(leaf)"
            } else {
                title = leaf
            }
            return RelationCollection(kind: item.kind, title: title, targetPath: item.path, count: item.count)
        }
    }

    @discardableResult public func prepareShortcutCollections() throws -> Bool {
        guard !source.isCloud else { return false }
        let ignored = (try? ignoredFolders()) ?? []
        var changed = false
        let existingAliases = try directoryAliases()
        var aliasParents = [""]
        let extraParents = try reader.run(
            "SELECT path FROM folders WHERE (length(path)-length(replace(path,'/','')))<=1 ORDER BY path LIMIT 64"
        ).map { $0[0].string }
        aliasParents.append(contentsOf: extraParents.filter { !Self.isIgnoredPath($0, list: ignored) })
        try prepareDirectoryAliases(at: Array(Set(aliasParents)).sorted())
        if existingAliases.count != (try directoryAliases()).count { changed = true }
        let totalFolders = Int(try reader.run("SELECT count(*) FROM folders")[0][0].integer)
        if totalFolders <= 64 {
            let topFolders = try reader.run("SELECT path FROM folders WHERE parent='' ORDER BY path").map { $0[0].string }
                .filter { !Self.isIgnoredPath($0, list: ignored) }
            for folder in topFolders {
                try Task.checkCancellation()
                if try prepareFolderLinks(folder) { changed = true }
            }
            return changed
        }
        let patternDirs = try reader.run(
            """
            SELECT path FROM folders
            WHERE parent='' OR path LIKE '%镜像%' OR path LIKE '%快照%' OR path LIKE '%快捷%' OR path LIKE '%聚合%'
               OR path LIKE '%合集%' OR path LIKE '%shortcut%' OR path LIKE '%mirror%' OR name LIKE '00_%'
            ORDER BY path
            """
        ).map { $0[0].string }
        let linkedDirs = try linkDB.run("SELECT DISTINCT folder FROM folder_links ORDER BY folder").map { $0[0].string }
        let targets = Array(Set(patternDirs + linkedDirs))
            .filter { !Self.isIgnoredPath($0, list: ignored) }
            .sorted()
        let indexed = try linkDB.run("SELECT folder,stamp FROM link_stamps")
        let stamps = Dictionary(uniqueKeysWithValues: indexed.map { ($0[0].string, $0[1].double) })
        let stale = linkedDirs.filter { path in
            Self.isIgnoredPath(path, list: ignored) || (try? Disk.child(root, path)).flatMap { try? Disk.node($0) } == nil
        }
        if try scanLinkDirectories(targets, stamps: stamps, staleFolders: stale, changed: {}) { changed = true }
        return changed
    }

    /// Find symlinks inside known shortcut/mirror directories whose targets inside the library no longer exist.
    public func brokenShortcuts(limit: Int = 500) throws -> [BrokenShortcut] {
        guard !source.isCloud else { return [] }
        let ignored = (try? ignoredFolders()) ?? []
        let dirs = try linkDB.run(
            "SELECT DISTINCT folder FROM folder_links WHERE folder NOT LIKE 'PhotoCarry 整理%' ORDER BY folder"
        ).map { $0[0].string }.filter { !Self.isIgnoredPath($0, list: ignored) }
        var broken = [BrokenShortcut]()
        for folder in dirs {
            try Task.checkCancellation()
            guard let dir = try? Disk.child(root, folder), let stream = opendir(dir.path) else { continue }
            defer { closedir(stream) }
            while let entry = readdir(stream) {
                try Task.checkCancellation()
                let type = Int32(entry.pointee.d_type)
                if type != DT_LNK && type != DT_UNKNOWN { continue }
                let name = withUnsafeBytes(of: &entry.pointee.d_name) {
                    String(cString: $0.baseAddress!.assumingMemoryBound(to: CChar.self))
                }
                guard !name.hasPrefix("."), MediaKind.identify((name as NSString).pathExtension) != nil else { continue }
                let linkURL = dir.appendingPathComponent(name)
                guard let st = try? Disk.node(linkURL), (st.st_mode & S_IFMT) == S_IFLNK,
                    let raw = try? Disk.fm.destinationOfSymbolicLink(atPath: linkURL.path),
                    let target = targetPath(raw, from: folder)
                else { continue }
                let parts = target.split(separator: "/").map(String.init)
                let parentURL = parts.count > 1
                    ? (try? Disk.child(root, parts.dropLast().joined(separator: "/")))
                    : root
                let targetExists = parts.last.flatMap { leaf in
                    parentURL.flatMap { try? Disk.node($0.appendingPathComponent(leaf)) }
                } != nil
                if !targetExists {
                    let rel = folder + "/" + name
                    broken.append(BrokenShortcut(folder: folder, name: name, relativePath: rel, target: target))
                    if broken.count >= limit { return broken }
                }
            }
        }
        return broken
    }

    #if os(macOS)
    /// Move confirmed dangling shortcut symlinks to Trash without modifying any real media files.
    @discardableResult public func trashBrokenShortcuts(_ items: [BrokenShortcut]) throws -> Int {
        try requireWrite()
        try checkConnection()
        var trashed = [BrokenShortcut]()
        for item in items {
            guard !item.name.isEmpty, item.name != ".", item.name != "..", !item.name.contains("/") else { continue }
            let dir = try Disk.child(root, item.folder)
            let url = dir.appendingPathComponent(item.name)
            guard let st = try Disk.node(url), (st.st_mode & S_IFMT) == S_IFLNK else { continue }
            try Disk.fm.trashItem(at: url, resultingItemURL: nil)
            trashed.append(item)
        }
        if !trashed.isEmpty {
            try linkDB.transaction {
                for item in trashed {
                    try linkDB.run("DELETE FROM folder_links WHERE folder=? AND target=?", [.text(item.folder), .text(item.target)])
                    try linkDB.run("DELETE FROM link_stamps WHERE folder=?", [.text(item.folder)])
                }
            }
        }
        return trashed.count
    }
    #endif

    /// Gather companion resources, albums, shortcut folder references, linked devices, and image pixel dimensions.
    public func relations(for item: Asset) throws -> AssetRelations {
        let parts = try resources(for: item.id)
        let rawAlbums = try db.run("SELECT album FROM memberships WHERE asset=? ORDER BY album", [.text(item.id)]).map { $0[0].string }
        let candidatePaths = Array(Set([item.relativePath] + parts.map(\.relativePath)))
        let refs = try referencingFolders(for: candidatePaths)
        let devices = Int(try db.run("SELECT count(*) FROM photos_links WHERE id=?", [.text(item.id)]).first?.first?.integer ?? 0)
        var pixels: (Int, Int)?
        if !item.isVideo && !item.missing && (!source.isCloud || (try? sourceURL(item.relativePath)).map { isDownloaded($0) } == true),
            let url = try? sourceURL(item.relativePath),
            let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any],
            let w = props[kCGImagePropertyPixelWidth as String] as? Int,
            let h = props[kCGImagePropertyPixelHeight as String] as? Int, w > 0, h > 0
        {
            pixels = (w, h)
        }
        return AssetRelations(
            resources: parts, albums: rawAlbums, shortcutFolders: refs,
            linkedDevices: devices, pixelSize: pixels)
    }
}
