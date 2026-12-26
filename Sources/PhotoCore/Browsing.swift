import Foundation

public enum Shelf: String, CaseIterable, Sendable, Codable {
    case all, favorites, pending, kept, videos, missing
    public var title: String {
        switch self {
        case .all: return "全部媒体"
        case .favorites: return "收藏"
        case .pending: return "待删除"
        case .kept: return "已保留"
        case .videos: return "视频"
        case .missing: return "原件缺失"
        }
    }
    public static let missingHelp = "上次扫描时，在原路径找不到的已收录媒体会列在这里。接回硬盘或放回原件后，刷新索引即可重新核对。"
    public var symbol: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .favorites: return "heart"
        case .pending: return "tray"
        case .kept: return "checkmark.circle"
        case .videos: return "film"
        case .missing: return "externaldrive.badge.exclamationmark"
        }
    }
}
public enum Order: String, CaseIterable, Codable, Sendable {
    case newest, oldest, name, largest, smallest
    public var title: String {
        switch self {
        case .newest: return "最近拍摄"
        case .oldest: return "最早拍摄"
        case .name: return "文件名称"
        case .largest: return "文件最大"
        case .smallest: return "文件最小"
        }
    }
}
public struct Selection: Hashable, Sendable {
    public var shelf: Shelf = .all
    public var folder: String?
    public var album: String?
    public var includeSubfolders = true
    public var search = ""
    public var month = ""
    public var order: Order = .newest
    public init() {}
    public var key: String {
        var base = shelf.rawValue + "|" + (folder ?? "")
        if let album, !album.isEmpty { base += "|album:" + album }
        if folder?.isEmpty == false, !includeSubfolders { base += "|direct" }
        return base
    }
}
public struct Asset: Identifiable, Codable, Hashable, Sendable {
    public let id, relativePath, folder, name: String
    public let kind: MediaKind
    public let size: Int64
    public let modified: Double
    public let captureDate: Date
    public let latitude, longitude: Double?
    public var favorite: Bool
    public var review: String
    public let missing: Bool
    public var isVideo: Bool { kind == .video }
    init(_ r: Row) {
        id = r[0].string
        relativePath = r[1].string
        folder = r[2].string
        name = r[3].string
        kind = MediaKind(rawValue: r[4].string) ?? .photo
        size = r[5].integer
        modified = r[6].double
        captureDate = Date(timeIntervalSince1970: r[7].double)
        latitude = r[8] == .null ? nil : r[8].double
        longitude = r[9] == .null ? nil : r[9].double
        favorite = r[10].integer != 0
        review = r[11].string
        missing = r[12].integer != 0
    }
}
public struct Resource: Codable, Sendable {
    public let relativePath: String
    public let kind: MediaKind
    public let size: Int64
    public let modified: Double
    public let role: String
    public var originalFilename: String? = nil
}
public struct ReviewBookmark: Codable, Sendable, Equatable {
    public var id, name: String
    public var index: Int
    public var completed: Bool
    public var search, month: String
    public init(item: Asset, index: Int, scope: Selection, completed: Bool = false) {
        id = item.id
        name = item.name
        self.index = index
        self.completed = completed
        search = scope.search
        month = scope.month
    }
}

public struct LocationPrefs: Codable, Sendable, Equatable {
    public var offset = 0
    public var bookmark: ReviewBookmark?
    public var firstVisible: String?
    public var anchor: String?
    public var order = Order.newest
    public var density = 150.0
    public init() {}
}
public enum ReviewAction: String { case favorite, pending, keep, restore }

extension Catalog {
    static func prepareMediaTotals(_ db: Database, writable: Bool) throws -> Bool {
        let exists = "SELECT 1 FROM sqlite_master WHERE name='media_totals' AND type='table'"
        if try !db.run(exists).isEmpty { return true }
        guard writable else { return false }
        try db.transaction {
            if try !db.run(exists).isEmpty { return }
            // SQLite maintains these counts in the writer's transaction, including writes by older clients.
            try db.script("""
                CREATE TABLE media_totals(missing INTEGER,kind TEXT,total INTEGER NOT NULL,PRIMARY KEY(missing,kind)) WITHOUT ROWID;
                INSERT INTO media_totals SELECT missing,kind,count(*) FROM assets
                    WHERE owner IS NULL AND kind!='sidecar' GROUP BY missing,kind;
                CREATE TRIGGER media_totals_insert AFTER INSERT ON assets WHEN NEW.owner IS NULL AND NEW.kind!='sidecar' BEGIN
                    INSERT INTO media_totals VALUES(NEW.missing,NEW.kind,1) ON CONFLICT(missing,kind) DO UPDATE SET total=total+1;
                END;
                CREATE TRIGGER media_totals_delete AFTER DELETE ON assets WHEN OLD.owner IS NULL AND OLD.kind!='sidecar' BEGIN
                    UPDATE media_totals SET total=total-1 WHERE missing=OLD.missing AND kind=OLD.kind;
                END;
                CREATE TRIGGER media_totals_update AFTER UPDATE OF missing,kind,owner ON assets
                WHEN OLD.missing!=NEW.missing OR OLD.kind!=NEW.kind OR (OLD.owner IS NULL)!=(NEW.owner IS NULL) BEGIN
                    UPDATE media_totals SET total=total-1 WHERE OLD.owner IS NULL AND OLD.kind!='sidecar'
                        AND missing=OLD.missing AND kind=OLD.kind;
                    INSERT INTO media_totals SELECT NEW.missing,NEW.kind,1 WHERE NEW.owner IS NULL AND NEW.kind!='sidecar'
                        ON CONFLICT(missing,kind) DO UPDATE SET total=total+1;
                END;
                """)
        }
        return true
    }
    private func totalQuery(for s: Selection) -> String? {
        guard hasMediaTotals, s.folder?.isEmpty != false, s.album?.isEmpty != false, s.search.isEmpty, s.month.isEmpty else { return nil }
        let base = "SELECT coalesce(sum(total),0) FROM media_totals WHERE "
        switch s.shelf {
        case .all: return base + "missing=0"
        case .videos: return base + "missing=0 AND kind='video'"
        case .missing: return base + "missing=1"
        default: return nil
        }
    }
    private var fields: String {
        "a.id,a.path,a.folder,a.name,a.kind,a.size,a.mtime,a.taken,a.lat,a.lon,coalesce(f.favorite,0),coalesce(f.review,''),a.missing"
    }
    private func predicate(_ s: Selection, monthIndex: Bool = false, links: Bool = false, linkSearch: Bool = false) -> (String, [SQL]) {
        var terms = ["a.owner IS NULL", "a.kind!='sidecar'", s.shelf == .missing ? "a.missing=1" : "a.missing=0"]
        var args = [SQL]()
        switch s.shelf {
        case .favorites: terms.append("f.favorite=1")
        case .pending: terms.append("f.review='pending'")
        case .kept: terms.append("f.review='keep'")
        case .videos: terms.append("a.kind='video'")
        default: break
        }
        if let album = s.album, !album.isEmpty {
            terms.append("EXISTS (SELECT 1 FROM memberships m WHERE m.asset=a.id AND m.album=?)")
            args.append(.text(album))
        }
        if let folder = s.folder, !folder.isEmpty {
            let range: [SQL] = [.text(folder + "/"), .text(folder + "0")]
            if !s.includeSubfolders {
                if links {
                    terms.append("""
                        a.id IN (SELECT id FROM assets WHERE folder=? UNION
                            SELECT coalesce(b.owner,b.id) FROM folder_links l JOIN assets b ON b.path=l.target AND b.missing=0
                            WHERE l.folder=?)
                        """)
                    args += [.text(folder), .text(folder)]
                } else {
                    terms.append("a.folder=?")
                    args.append(.text(folder))
                }
            } else if links {
                terms.append("""
                    a.id IN (SELECT id FROM assets WHERE path>=? AND path<? UNION
                        SELECT coalesce(b.owner,b.id) FROM folder_links l JOIN assets b ON b.path=l.target AND b.missing=0
                        WHERE l.folder=? OR (l.folder>=? AND l.folder<?))
                    """)
                args += range + [.text(folder)] + range
            } else {
                terms.append("a.path>=? AND a.path<?")
                args += range
            }
        }
        if !s.search.isEmpty {
            if linkSearch {
                terms.append("""
                    (instr(lower(a.path),lower(?))>0
                    OR EXISTS (SELECT 1 FROM memberships m WHERE m.asset=a.id AND instr(lower(m.album),lower(?))>0)
                    OR EXISTS (SELECT 1 FROM folder_links l WHERE l.target=a.path AND instr(lower(l.folder),lower(?))>0)
                    OR EXISTS (SELECT 1 FROM assets p WHERE p.owner=a.id AND p.missing=0 AND instr(lower(p.name),lower(?))>0)
                    OR EXISTS (SELECT 1 FROM export_jobs e WHERE e.path=a.path AND instr(lower(e.originalName),lower(?))>0))
                    """)
                args += [.text(s.search), .text(s.search), .text(s.search), .text(s.search), .text(s.search)]
            } else {
                terms.append("instr(lower(a.path),lower(?))>0")
                args.append(.text(s.search))
            }
        }
        if !s.month.isEmpty {
            terms.append("a.month=?")
            args.append(.text(s.month))
        }
        let source: String
        if [.favorites, .pending, .kept].contains(s.shelf) {
            source = " FROM flags f CROSS JOIN assets a ON a.id=f.id"
        } else if links {
            source = " FROM assets a LEFT JOIN flags f ON f.id=a.id"
        } else {
            let index: String?
            if s.folder?.isEmpty == false && s.album == nil {
                index = s.includeSubfolders ? "asset_path" : "asset_folder_timeline"
            } else if s.shelf == .missing {
                index = "asset_missing"
            } else if monthIndex || !s.month.isEmpty {
                index = "asset_month"
            } else if [.largest, .smallest].contains(s.order) {
                index = hasSizeIndex ? "asset_size" : nil
            } else if s.shelf == .videos && s.order != .name {
                index = "asset_video"
            } else {
                index = s.order == .name ? "asset_name" : "asset_timeline"
            }
            source = " FROM assets a" + (index.map { " INDEXED BY " + $0 } ?? "") + " LEFT JOIN flags f ON f.id=a.id"
        }
        return (source + " WHERE " + terms.joined(separator: " AND "), args)
    }
    // Resolve shortcuts by primary key and exclude originals already in the subtree.
    private func externalLinks(_ folder: String) -> (from: String, args: [SQL]) {
        let bounds: [SQL] = [.text(folder + "/"), .text(folder + "0")]
        let targets = externalTargetPaths(folder)
        let from = """
             FROM (SELECT DISTINCT coalesce(b.owner,b.id) AS id FROM (\(targets.query)) l
                CROSS JOIN assets b ON b.path=l.target AND b.missing=0) link
             CROSS JOIN assets a ON a.id=link.id
             WHERE a.owner IS NULL AND a.kind!='sidecar' AND a.missing=0 AND (a.path<? OR a.path>=?)
            """
        return (from, targets.args + bounds)
    }

    private func folderPage(_ folder: String, order: Order, offset: Int, limit: Int, links: Bool, connection: Database) throws -> [Asset] {
        let visible = "owner IS NULL AND kind!='sidecar' AND missing=0"
        let sort = order == .newest ? "taken DESC,path" : "taken ASC,path DESC"
        let finalOrder = order == .newest ? "a.taken DESC,a.path" : "a.taken ASC,a.path DESC"
        let bounds: [SQL] = [.text(folder + "/"), .text(folder + "0")]
        let tail: [SQL] = [.int(Int64(limit)), .int(Int64(offset))]
        let extra = links ? externalLinks(folder) : nil
        func materialize(_ sql: String, _ args: [SQL]) throws -> [Asset] {
            let query =
                "WITH page AS MATERIALIZED (" + sql + " ORDER BY " + sort + " LIMIT ? OFFSET ?) SELECT " + fields
                + " FROM page JOIN assets a ON a.path=page.path AND a.missing=0 LEFT JOIN flags f ON f.id=a.id ORDER BY " + finalOrder
            return try connection.run(query, args + tail).map(Asset.init)
        }
        let base = "SELECT path,taken FROM assets INDEXED BY asset_folder_timeline WHERE " + visible
        let nested = try connection.run(
            "SELECT 1 FROM assets INDEXED BY asset_folder_timeline WHERE " + visible + " AND folder>=? AND folder<? LIMIT 1", bounds)
        if !nested.isEmpty, offset <= 1024 - limit {
            // A full page from the leading global window already has the exact final order.
            let pool = "SELECT path,taken FROM assets INDEXED BY asset_timeline WHERE " + visible + " ORDER BY " + sort + " LIMIT ?"
            let inScope = "path>=? AND path<?" + (extra.map { " OR path IN (SELECT a.path" + $0.from + ")" } ?? "")
            let result = try materialize("SELECT path,taken FROM (" + pool + ") WHERE " + inScope,
                [.int(Int64(max(1024, 4 * (offset + limit))))] + bounds + (extra?.args ?? []))
            if result.count == limit { return result }
        }
        var query = base + " AND folder=?"
        var args: [SQL] = [.text(folder)]
        if !nested.isEmpty { query += " UNION ALL " + base + " AND folder>=? AND folder<?"; args += bounds }
        if let extra { query += " UNION ALL SELECT a.path,a.taken" + extra.from; args += extra.args }
        return try materialize(query, args)
    }
    private func plainFolder(_ s: Selection) -> String? {
        guard s.shelf == .all, s.album?.isEmpty != false, s.includeSubfolders, s.search.isEmpty, s.month.isEmpty,
            let folder = s.folder, !folder.isEmpty
        else { return nil }
        return folder
    }
    private func queryConnection(links: Bool, search: String, fallback: Database) -> Database {
        ((links || !search.isEmpty) && readOnly && !transient) ? linkDB : fallback
    }

    public func page(_ s: Selection = Selection(), offset: Int = 0, limit: Int = 120) throws -> [Asset] {
        let offset = max(0, offset)
        let limit = min(max(0, limit), 1000)
        let links = try hasFolderLinks(s.folder)
        let connection = queryConnection(links: links, search: s.search, fallback: reader)
        return try connection.cachedPage(s, offset: offset, limit: limit) {
            try fetchPage(s, offset: offset, limit: limit, links: links, connection: connection)
        }
    }
    private func fetchPage(_ s: Selection, offset: Int, limit: Int, links: Bool, connection: Database) throws -> [Asset] {
        if let folder = plainFolder(s), s.order == .newest || s.order == .oldest {
            return try folderPage(folder, order: s.order, offset: offset, limit: limit, links: links, connection: connection)
        }
        let (from, args) = predicate(s, links: links, linkSearch: !s.search.isEmpty)
        let ordering: String, reverseOrder: String
        switch s.order {
        case .newest: (ordering, reverseOrder) = ("a.taken DESC,a.path", "a.taken,a.path DESC")
        case .oldest: (ordering, reverseOrder) = ("a.taken,a.path DESC", "a.taken DESC,a.path")
        case .name: (ordering, reverseOrder) = ("a.name COLLATE NOCASE,a.path", "a.name COLLATE NOCASE DESC,a.path DESC")
        case .largest: (ordering, reverseOrder) = ("a.size DESC,a.path", "a.size,a.path DESC")
        case .smallest: (ordering, reverseOrder) = ("a.size,a.path DESC", "a.size DESC,a.path")
        }
        if offset >= 1024, s.shelf != .missing, let total = totalQuery(for: s) {
            let n = try connection.run(total)[0][0].integer
            let backwards = Int64(offset) > n / 2
            let index = from.replacingOccurrences(of: " LEFT JOIN flags f ON f.id=a.id", with: "")
            var window = " LIMIT ? OFFSET ?"
            var bounds: [SQL] = [.int(Int64(limit)), .int(Int64(offset))]
            if backwards {
                // Re-read the total inside this statement so a concurrent scan cannot shift the page.
                window = " LIMIT (SELECT min(?,max(0,n-?)) FROM size) OFFSET (SELECT max(0,n-?-?) FROM size)"
                bounds += [.int(Int64(offset)), .int(Int64(limit))]
            }
            // Walk only the nearer end of the ordering index. Read full rows and flags for the visible page.
            let sql = "WITH size(n) AS MATERIALIZED (" + total + "), page AS MATERIALIZED (SELECT a.rowid AS ref"
                + index + " ORDER BY " + (backwards ? reverseOrder : ordering) + window + ") SELECT " + fields
                + " FROM page JOIN assets a ON a.rowid=page.ref LEFT JOIN flags f ON f.id=a.id ORDER BY " + ordering
            return try connection.run(sql, args + bounds).map(Asset.init)
        }
        return try connection.run(
            "SELECT " + fields + from + " ORDER BY " + ordering + (s.shelf == .missing ? ",a.id" : "") + " LIMIT ? OFFSET ?",
            args + [.int(Int64(min(max(0, limit), 1000))), .int(Int64(max(0, offset)))]
        ).map(Asset.init)
    }
    public func count(_ s: Selection = Selection()) throws -> Int {
        if let sql = totalQuery(for: s) { return Int(try statistics.run(sql)[0][0].integer) }
        let links = try hasFolderLinks(s.folder)
        let connection = queryConnection(links: links, search: s.search, fallback: statistics)
        return try connection.cachedCount(s) { try fetchCount(s, links: links, connection: connection) }
    }
    private func directCount(in folder: String) throws -> Int {
        let visible = "owner IS NULL AND kind!='sidecar' AND missing=0"
        let source = " FROM assets INDEXED BY asset_folder_timeline WHERE " + visible + " AND "
        let bounds: [SQL] = [.text(folder), .text(folder + "/"), .text(folder + "0")]
        let inside = source + "folder=? UNION ALL SELECT 1" + source + "folder>=? AND folder<?"
        if !folder.contains("/"),
            try !statistics.run("SELECT 1 FROM (SELECT 1" + inside + ") LIMIT 1 OFFSET 1024", bounds).isEmpty {
            // Large top-level folders often contain almost the entire disk. Count their complement
            // in bounded index ranges and get the global total from the smaller month index.
            let outside = source + "folder<? UNION ALL SELECT 1" + source + "folder>? AND folder<? UNION ALL SELECT 1" + source + "folder>=?"
            let global = totalQuery(for: Selection()) ?? ("SELECT count(*) FROM assets INDEXED BY asset_month WHERE " + visible)
            let sql = "WITH excluded AS MATERIALIZED (SELECT 1" + outside + " LIMIT 1025) "
                + "SELECT (" + global + ") - count(*) FROM excluded HAVING count(*)<=1024"
            if let n = try statistics.run(sql, [bounds[0]] + bounds).first { return Int(n[0].integer) }
        }
        let rows = try statistics.run("SELECT count(*)" + source + "folder=? UNION ALL SELECT count(*)" + source + "folder>=? AND folder<?", bounds)
        return rows.reduce(0) { $0 + Int($1[0].integer) }
    }
    private func fetchCount(_ s: Selection, links: Bool, connection: Database) throws -> Int {
        if let folder = plainFolder(s) {
            let direct = try directCount(in: folder)
            guard links else { return direct }
            let extra = externalLinks(folder)
            return direct + Int(try connection.run("SELECT count(*)" + extra.from, extra.args)[0][0].integer)
        }
        let (from, args) = predicate(s, monthIndex: s.shelf == .all && s.folder == nil && s.album == nil, links: links, linkSearch: !s.search.isEmpty)
        let counted =
            [Shelf.all, .videos, .missing].contains(s.shelf)
            ? from.replacingOccurrences(of: " LEFT JOIN flags f ON f.id=a.id", with: "") : from
        return Int(try connection.run("SELECT count(*)" + counted, args).first?[0].integer ?? 0)
    }
    public func asset(id: String) throws -> Asset? {
        try db.run("SELECT " + fields + " FROM assets a LEFT JOIN flags f ON f.id=a.id WHERE a.id=?", [.text(id)]).first
            .map(Asset.init)
    }
    public func folderChild(_ path: String) throws -> (path: String, hasChildren: Bool)? {
        try reader.run(
            "SELECT path,EXISTS(SELECT 1 FROM folders c WHERE c.parent=d.path) FROM folders d WHERE path=?",
            [.text(path)]
        ).first.map { ($0[0].string, $0[1].integer != 0) }
    }
    public func folderChildren(of parent: String, limit: Int) throws -> [(path: String, hasChildren: Bool)] {
        try reader.run(
            """
            SELECT d.path,EXISTS(SELECT 1 FROM folders c WHERE c.parent=d.path)
            FROM folders d WHERE d.parent=? ORDER BY d.name,d.path LIMIT ?
            """, [.text(parent), .int(Int64(limit))]
        ).map { ($0[0].string, $0[1].integer != 0) }
    }
    public func childFolders(of folder: String = "", offset: Int = 0, limit: Int = 80) throws -> [String] {
        try reader.run(
            "SELECT path FROM folders WHERE parent=? ORDER BY name,path LIMIT ? OFFSET ?",
            [.text(folder), .int(Int64(limit)), .int(Int64(offset))]
        ).map { $0[0].string }
    }
    public func months(_ selection: Selection) throws -> [String] {
        var s = selection
        s.month = ""
        if s.shelf == .all, s.folder?.isEmpty != false, s.album?.isEmpty != false, s.search.isEmpty {
            // Seek once per distinct month using the partial index, including undated rows.
            let visible = "FROM assets INDEXED BY asset_month WHERE owner IS NULL AND kind!='sidecar' AND missing=0"
            return try statistics.run("""
                WITH RECURSIVE months(value) AS (
                    SELECT max(month) \(visible)
                    UNION ALL
                    SELECT (SELECT max(month) \(visible) AND month < months.value)
                    FROM months WHERE value IS NOT NULL
                )
                SELECT value FROM months WHERE value IS NOT NULL
                UNION ALL SELECT '' WHERE EXISTS (SELECT 1 \(visible) AND month IS NULL)
                """).map { $0[0].string }
        }
        let links = try hasFolderLinks(s.folder)
        let connection = queryConnection(links: links, search: s.search, fallback: statistics)
        let (origin, args) = predicate(s, monthIndex: true, links: links, linkSearch: !s.search.isEmpty)
        let from = origin.replacingOccurrences(of: " LEFT JOIN flags f ON f.id=a.id", with: "")
        return try connection.run("SELECT DISTINCT a.month AS month" + from + " ORDER BY month DESC", args).map {
            $0[0].string
        }
    }
    public func resources(for id: String) throws -> [Resource] {
        try db.run(
            "SELECT path,kind,size,mtime,id,(SELECT originalName FROM export_jobs e WHERE e.path=assets.path LIMIT 1) FROM assets WHERE (id=? OR owner=?) AND missing=0 ORDER BY (id=?) DESC,path",
            [.text(id), .text(id), .text(id)]
        ).map { r in
            let kind = MediaKind(rawValue: r[1].string) ?? .sidecar
            let role =
                r[4].string == id
                ? "original" : (kind == .video ? "pairedVideo" : (kind == .raw ? "alternatePhoto" : "sidecar"))
            return Resource(
                relativePath: r[0].string, kind: kind, size: r[2].integer, modified: r[3].double, role: role,
                originalFilename: r[5] == .null ? nil : r[5].string)
        }
    }
    public func pendingTotals() throws -> (count: Int, bytes: Int64) {
        let r = try statistics.run(
            """
            SELECT count(DISTINCT f.id),coalesce(sum(max(0,a.size)),0) FROM flags f JOIN assets a ON (a.id=f.id OR a.owner=f.id)
            JOIN assets primaryAsset ON primaryAsset.id=f.id AND primaryAsset.missing=0
            WHERE f.review='pending' AND a.missing=0
            """
        ).first
        return (Int(r?[0].integer ?? 0), r?[1].integer ?? 0)
    }
    public static let undoLimit = 20

    public func undoCount() throws -> Int {
        Int(try db.run("SELECT count(*) FROM (SELECT op FROM history GROUP BY op LIMIT ?)", [.int(Int64(Self.undoLimit))])[0][0].integer)
    }

    // One operation can span many rows, for example when restoring an entire list.
    private func trimHistory() throws {
        try db.run("""
            DELETE FROM history WHERE seq < (
                SELECT min(seq) FROM history WHERE op = (
                    SELECT DISTINCT op FROM history ORDER BY seq DESC LIMIT 1 OFFSET ?
                )
            )
            """, [.int(Int64(Self.undoLimit - 1))])
    }

    public func mark(_ id: String, _ action: ReviewAction) throws {
        try mark([id], action)
    }

    /// Apply a review action or favorite toggle across one or many items under a single atomic undo step.
    public func mark(_ ids: [String], _ action: ReviewAction) throws {
        let unique = Array(Set(ids))
        guard !unique.isEmpty else { return }
        try requireWrite()
        var singleTouched: String?
        try db.transaction {
            var loaded = [Asset]()
            loaded.reserveCapacity(unique.count)
            for id in unique {
                guard let item = try asset(id: id), !item.missing else {
                    throw CarryError("原件索引已发生变化，请刷新。")
                }
                if !source.isCloud, try db.run("SELECT 1 FROM identity_hints WHERE id=?", [.text(id)]).isEmpty,
                    let url = try? sourceURL(item.relativePath), let hint = try? Self.sample(url)
                {
                    try db.run(
                        "INSERT OR IGNORE INTO identity_hints VALUES(?,?,?,?)",
                        [.text(id), .int(item.size), .real(item.modified), .text(hint)])
                }
                loaded.append(item)
            }
            let targetFavorite = action == .favorite ? !loaded.allSatisfy(\.favorite) : false
            let op = UUID().uuidString
            var changed = [String]()
            for item in loaded {
                let newFavorite = action == .favorite ? targetFavorite : item.favorite
                let review: String
                switch action {
                case .pending: review = "pending"
                case .keep: review = "keep"
                case .restore: review = ""
                case .favorite: review = item.review
                }
                guard newFavorite != item.favorite || review != item.review else { continue }
                try db.run(
                    "INSERT INTO history(op,id,favorite,review) VALUES(?,?,?,?)",
                    [.text(op), .text(item.id), .int(item.favorite ? 1 : 0), .text(item.review)])
                try db.run(
                    "INSERT OR REPLACE INTO flags VALUES(?,?,?)",
                    [.text(item.id), .int(newFavorite ? 1 : 0), .text(review)])
                changed.append(item.id)
            }
            guard !changed.isEmpty else { return }
            singleTouched = changed.count == 1 ? changed[0] : nil
            try trimHistory()
        }
        try refreshReviewFolders(assetID: singleTouched)
    }

    /// Return aggregated live item counts (including descendants and pure shortcut folders) per directory path.
    public func folderCounts() throws -> [String: Int] {
        var realTotals = [String: Int]()
        for r in try statistics.run(
            "SELECT folder,count(*) FROM assets WHERE owner IS NULL AND kind!='sidecar' AND missing=0 GROUP BY folder"
        ) {
            realTotals[r[0].string, default: 0] += Int(r[1].integer)
        }
        let parents = try reader.run("SELECT path,parent FROM folders").map { ($0[0].string, $0[1].string) }
        let bottomUp = parents.sorted(by: { $0.0.count > $1.0.count })
        for (path, parent) in bottomUp where !parent.isEmpty {
            realTotals[parent, default: 0] += realTotals[path] ?? 0
        }
        var linkTotals = [String: Int]()
        let linkSource: Database
        if !readOnly, !transient, (try? statistics.run("SELECT 1 FROM sqlite_master WHERE name='folder_links'").isEmpty) == false {
            linkSource = statistics
        } else {
            linkSource = linkDB
        }
        for r in try linkSource.run("SELECT folder,count(*) FROM folder_links WHERE folder NOT LIKE 'PhotoCarry 整理%' GROUP BY folder") {
            linkTotals[r[0].string, default: 0] += Int(r[1].integer)
        }
        for (path, parent) in bottomUp where !parent.isEmpty {
            linkTotals[parent, default: 0] += linkTotals[path] ?? 0
        }
        var result = realTotals
        for (folder, count) in linkTotals where count > 0 && (result[folder] ?? 0) == 0 {
            result[folder] = count
        }
        return result
    }

    /// Group missing-original catalog entries by original folder so resolved deletions can be pruned safely.
    public func missingFolderSummary() throws -> [(folder: String, count: Int, bytes: Int64)] {
        try statistics.run(
            """
            SELECT folder,count(*),coalesce(sum(size),0) FROM assets
            WHERE owner IS NULL AND kind!='sidecar' AND missing=1
            GROUP BY folder ORDER BY count(*) DESC, folder
            """
        ).map { ($0[0].string, Int($0[1].integer), $0[2].integer) }
    }

    /// Remove confirmed missing-original rows from the SQLite catalog without touching files on disk.
    @discardableResult public func purgeMissingEntries(in folder: String? = nil) throws -> Int {
        try requireWrite()
        try checkConnection()
        var removed = 0
        try db.transaction {
            let scopeArgs: [SQL] = folder.map { [.text($0)] } ?? []
            let bareCond = folder == nil ? "missing=1" : "missing=1 AND folder=?"
            let primaryCond = "owner IS NULL AND " + bareCond
            let ownerCond = folder == nil ? "o.missing=1" : "o.missing=1 AND o.folder=?"
            for table in ["history", "flags", "memberships", "photos_links", "identity_hints", "known_parts"] {
                let col = table == "memberships" ? "asset" : "id"
                try db.run(
                    "DELETE FROM \(table) WHERE \(col) IN (SELECT id FROM assets WHERE \(primaryCond) UNION SELECT p.id FROM assets p JOIN assets o ON o.id=p.owner WHERE \(ownerCond))",
                    scopeArgs + scopeArgs)
            }
            try db.run(
                "DELETE FROM assets WHERE owner IN (SELECT id FROM assets WHERE \(primaryCond))",
                scopeArgs)
            try db.run("DELETE FROM assets WHERE \(bareCond)", scopeArgs)
            removed = Int(try db.run("SELECT changes()")[0][0].integer)
        }
        return removed
    }
    public func restorePending() throws {
        try requireWrite()
        try db.transaction {
            try db.run(
                "INSERT INTO history(op,id,favorite,review) SELECT ?,id,favorite,review FROM flags WHERE review='pending'",
                [.text(UUID().uuidString)])
            try db.run("UPDATE flags SET review='' WHERE review='pending'")
            try trimHistory()
        }
        try refreshReviewFolders()
    }
    @discardableResult public func undo() throws -> String? {
        try requireWrite()
        let restored: (id: String, single: Bool)? = try db.transaction {
            try trimHistory() // Also limit history written by older versions.
            guard let row = try db.run("SELECT op,id FROM history ORDER BY seq DESC LIMIT 1").first else { return nil }
            try db.run("INSERT OR REPLACE INTO flags SELECT id,favorite,review FROM history WHERE op=?", [row[0]])
            try db.run("DELETE FROM history WHERE op=?", [row[0]])
            return (row[1].string, try db.run("SELECT changes()")[0][0].integer == 1)
        }
        guard let restored else { return nil }
        try refreshReviewFolders(assetID: restored.single ? restored.id : nil)
        return restored.id
    }
    public func preferences(_ key: String) throws -> LocationPrefs {
        guard let text = try reader.run("SELECT value FROM prefs WHERE scope=?", [.text(key)]).first?[0].string else {
            return LocationPrefs()
        }
        return (try? JSONDecoder().decode(LocationPrefs.self, from: Data(text.utf8))) ?? LocationPrefs()
    }
    public func save(_ prefs: LocationPrefs, scope: String) throws {
        try requireWrite()
        try db.run(
            "INSERT OR REPLACE INTO prefs VALUES(?,?)",
            [.text(scope), .text(String(decoding: try JSONEncoder().encode(prefs), as: UTF8.self))])
    }
    public func albumNames(for asset: Asset) throws -> [String] {
        var names = Set(
            try db.run("SELECT album FROM memberships WHERE asset=?", [.text(asset.id)]).map { $0[0].string })
        if names.isEmpty { names.insert(asset.folder) }
        return names.sorted()
    }
    public func shelfCounts() throws -> [Shelf: Int] {
        var result = [Shelf: Int]()
        for shelf in [Shelf.all, .videos, .missing] {
            var s = Selection()
            s.shelf = shelf
            if let sql = totalQuery(for: s) {
                result[shelf] = Int(try statistics.run(sql).first?.first?.integer ?? 0)
            } else {
                result[shelf] = try count(s)
            }
        }
        let fav =
            try statistics.run(
                """
                SELECT count(*) FROM flags f JOIN assets a ON a.id=f.id
                WHERE a.owner IS NULL AND a.kind!='sidecar' AND a.missing=0 AND f.favorite=1
                """
            ).first?.first?.integer ?? 0
        let rows = try statistics.run(
            """
            SELECT f.review,count(*) FROM flags f JOIN assets a ON a.id=f.id
            WHERE a.owner IS NULL AND a.kind!='sidecar' AND a.missing=0 AND f.review IN ('pending','keep')
            GROUP BY f.review
            """)
        result[.favorites] = Int(fav)
        result[.pending] = 0
        result[.kept] = 0
        for r in rows {
            if r[0].string == "pending" { result[.pending] = Int(r[1].integer) }
            else if r[0].string == "keep" { result[.kept] = Int(r[1].integer) }
        }
        return result
    }
}

extension Catalog {
    public func position(id: String, in selection: Selection, nearPageAt offset: Int? = nil, pageSize: Int = 120) throws -> Int? {
        if let offset, offset >= 0,
            let index = try page(selection, offset: offset, limit: pageSize).firstIndex(where: { $0.id == id }) {
            return offset + index
        }
        guard let a = try asset(id: id) else { return nil }
        let links = try hasFolderLinks(selection.folder)
        let connection = queryConnection(links: links, search: selection.search, fallback: reader)
        let (from, args) = predicate(selection, links: links, linkSearch: !selection.search.isEmpty)
        guard try !connection.run("SELECT 1" + from + " AND a.id=?", args + [.text(id)]).isEmpty else { return nil }
        let condition: String
        let values: [SQL]
        switch selection.order {
        case .name:
            condition = "(a.name COLLATE NOCASE<? OR (a.name COLLATE NOCASE=? AND a.path<?))"
            values = [.text(a.name), .text(a.name), .text(a.relativePath)]
        case .largest, .smallest:
            let op = selection.order == .largest ? ">" : "<"
            let pathOp = selection.order == .largest ? "<" : ">"
            condition = "(a.size\(op)? OR (a.size=? AND a.path\(pathOp)?))"
            values = [.int(a.size), .int(a.size), .text(a.relativePath)]
        case .newest, .oldest:
            condition =
                "(a.taken" + (selection.order == .newest ? ">" : "<") + "? OR (a.taken=? AND a.path"
                + (selection.order == .newest ? "<" : ">") + "?))"
            values = [
                .real(a.captureDate.timeIntervalSince1970), .real(a.captureDate.timeIntervalSince1970),
                .text(a.relativePath),
            ]
        }
        var before = condition
        var bounds = args + values
        if selection.shelf == .missing {
            let tie: String
            switch selection.order {
            case .name: tie = ""
            case .largest, .smallest: tie = " AND a.size=?"
            case .newest, .oldest: tie = " AND a.taken=?"
            }
            before = "(" + condition + " OR (a.path=? AND a.id<?" + tie + "))"
            bounds += [.text(a.relativePath), .text(id)]
            if selection.order == .largest || selection.order == .smallest { bounds.append(.int(a.size)) }
            else if selection.order == .newest || selection.order == .oldest { bounds.append(.real(a.captureDate.timeIntervalSince1970)) }
        }
        return Int(try connection.run("SELECT count(*)" + from + " AND " + before, bounds).first?[0].integer ?? 0)
    }
}
