import Darwin
import Foundation

extension Catalog {
    static func createLinkTables(_ connection: Database, temporary: Bool) throws {
        let kind = temporary ? "TEMP " : ""
        try connection.script(
            """
            CREATE \(kind)TABLE IF NOT EXISTS folder_links(folder TEXT,target TEXT,PRIMARY KEY(folder,target)) WITHOUT ROWID;
            CREATE \(kind)TABLE IF NOT EXISTS link_stamps(folder TEXT PRIMARY KEY,stamp REAL NOT NULL);
            """)
        if temporary, try !connection.run("SELECT 1 FROM main.sqlite_master WHERE name='link_stamps'").isEmpty {
            try connection.script(
                """
                INSERT INTO temp.folder_links SELECT * FROM main.folder_links;
                INSERT INTO temp.link_stamps SELECT * FROM main.link_stamps;
                """)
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
        var modified = false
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
        for old in stamps.keys where !live.contains(old) {
            try linkDB.transaction {
                try linkDB.run("DELETE FROM folder_links WHERE folder=?", [.text(old)])
                try linkDB.run("DELETE FROM link_stamps WHERE folder=?", [.text(old)])
            }
            modified = true
            changed()
        }
        for path in dirs {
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
}
