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
    case newest, oldest, name
    public var title: String {
        switch self {
        case .newest: return "最近拍摄"
        case .oldest: return "最早拍摄"
        case .name: return "文件名称"
        }
    }
}
public struct Selection: Equatable, Sendable {
    public var shelf: Shelf = .all
    public var folder: String?
    public var search = ""
    public var month = ""
    public var order: Order = .newest
    public init() {}
    public var key: String { shelf.rawValue + "|" + (folder ?? "") }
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
public struct LocationPrefs: Codable, Sendable {
    public var offset = 0
    public var firstVisible: String?
    public var anchor: String?
    public var order = Order.newest
    public var density = 150.0
    public init() {}
}
public enum ReviewAction: String { case favorite, pending, keep, restore }

extension Catalog {
    private var fields: String {
        "a.id,a.path,a.folder,a.name,a.kind,a.size,a.mtime,a.taken,a.lat,a.lon,coalesce(f.favorite,0),coalesce(f.review,''),a.missing"
    }
    private func predicate(_ s: Selection, monthIndex: Bool = false) -> (String, [SQL]) {
        var terms = ["a.owner IS NULL", "a.kind!='sidecar'", s.shelf == .missing ? "a.missing=1" : "a.missing=0"]
        var args = [SQL]()
        switch s.shelf {
        case .favorites: terms.append("f.favorite=1")
        case .pending: terms.append("f.review='pending'")
        case .kept: terms.append("f.review='keep'")
        case .videos: terms.append("a.kind='video'")
        default: break
        }
        if let folder = s.folder, !folder.isEmpty {
            terms.append("a.path>=? AND a.path<?")
            args += [.text(folder + "/"), .text(folder + "0")]
        }
        if !s.search.isEmpty {
            terms.append("instr(lower(a.path),lower(?))>0")
            args.append(.text(s.search))
        }
        if !s.month.isEmpty {
            terms.append("a.month=?")
            args.append(.text(s.month))
        }
        let source: String
        if [.favorites, .pending, .kept].contains(s.shelf) {
            source = " FROM flags f CROSS JOIN assets a ON a.id=f.id"
        } else {
            let index: String
            if s.folder?.isEmpty == false {
                index = "asset_path"
            } else if s.shelf == .missing {
                index = "asset_missing"
            } else if monthIndex || !s.month.isEmpty {
                index = "asset_month"
            } else if s.shelf == .videos && s.order != .name {
                index = "asset_video"
            } else {
                index = s.order == .name ? "asset_name" : "asset_timeline"
            }
            source = " FROM assets a INDEXED BY " + index + " LEFT JOIN flags f ON f.id=a.id"
        }
        return (source + " WHERE " + terms.joined(separator: " AND "), args)
    }
    public func page(_ s: Selection = Selection(), offset: Int = 0, limit: Int = 120) throws -> [Asset] {
        let (from, args) = predicate(s)
        let ordering: String
        switch s.order {
        case .newest: ordering = "a.taken DESC,a.path"
        case .oldest: ordering = "a.taken ASC,a.path DESC"
        case .name: ordering = "a.name COLLATE NOCASE,a.path"
        }
        return try db.run(
            "SELECT " + fields + from + " ORDER BY " + ordering + " LIMIT ? OFFSET ?",
            args + [.int(Int64(min(max(0, limit), 1000))), .int(Int64(max(0, offset)))]
        ).map(Asset.init)
    }
    public func count(_ s: Selection = Selection()) throws -> Int {
        let (from, args) = predicate(s)
        let counted =
            [Shelf.all, .videos, .missing].contains(s.shelf)
            ? from.replacingOccurrences(of: " LEFT JOIN flags f ON f.id=a.id", with: "") : from
        return Int(try db.run("SELECT count(*)" + counted, args).first?[0].integer ?? 0)
    }
    public func asset(id: String) throws -> Asset? {
        try db.run("SELECT " + fields + " FROM assets a LEFT JOIN flags f ON f.id=a.id WHERE a.id=?", [.text(id)]).first
            .map(Asset.init)
    }
    public func childFolders(of folder: String = "", offset: Int = 0, limit: Int = 80) throws -> [String] {
        try db.run(
            "SELECT path FROM folders WHERE parent=? ORDER BY name,path LIMIT ? OFFSET ?",
            [.text(folder), .int(Int64(limit)), .int(Int64(offset))]
        ).map { $0[0].string }
    }
    public func months(_ selection: Selection) throws -> [String] {
        var s = selection
        s.month = ""
        let (origin, args) = predicate(s, monthIndex: true)
        let from = origin.replacingOccurrences(of: " LEFT JOIN flags f ON f.id=a.id", with: "")
        return try db.run("SELECT DISTINCT a.month AS month" + from + " ORDER BY month DESC", args).map { $0[0].string }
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
        let r = try db.run(
            """
            SELECT count(DISTINCT f.id),coalesce(sum(a.size),0) FROM flags f JOIN assets a ON (a.id=f.id OR a.owner=f.id)
            WHERE f.review='pending' AND a.missing=0
            """
        ).first
        return (Int(r?[0].integer ?? 0), r?[1].integer ?? 0)
    }
    public func mark(_ id: String, _ action: ReviewAction) throws {
        try requireWrite()
        try db.transaction {
            guard let item = try asset(id: id), !item.missing else { throw CarryError("原件索引已发生变化，请刷新。") }
            if try db.run("SELECT 1 FROM identity_hints WHERE id=?", [.text(id)]).isEmpty,
                let url = try? sourceURL(item.relativePath), let hint = try? Self.sample(url)
            {
                try db.run(
                    "INSERT OR IGNORE INTO identity_hints VALUES(?,?,?,?)",
                    [.text(id), .int(item.size), .real(item.modified), .text(hint)])
            }
            let op = UUID().uuidString
            let newFavorite = action == .favorite ? !item.favorite : item.favorite
            let review: String
            switch action {
            case .pending: review = "pending"
            case .keep: review = "keep"
            case .restore: review = ""
            case .favorite: review = item.review
            }
            guard newFavorite != item.favorite || review != item.review else { return }
            try db.run(
                "INSERT INTO history(op,id,favorite,review) VALUES(?,?,?,?)",
                [.text(op), .text(id), .int(item.favorite ? 1 : 0), .text(item.review)])
            try db.run(
                "INSERT OR REPLACE INTO flags VALUES(?,?,?)", [.text(id), .int(newFavorite ? 1 : 0), .text(review)])
        }
    }
    public func restorePending() throws {
        try requireWrite()
        try db.transaction {
            try db.run(
                "INSERT INTO history(op,id,favorite,review) SELECT ?,id,favorite,review FROM flags WHERE review='pending'",
                [.text(UUID().uuidString)])
            try db.run("UPDATE flags SET review='' WHERE review='pending'")
        }
    }
    @discardableResult public func undo() throws -> String? {
        try requireWrite()
        return try db.transaction {
            guard let r = try db.run("SELECT op,id FROM history ORDER BY seq DESC LIMIT 1").first else { return nil }
            try db.run("INSERT OR REPLACE INTO flags SELECT id,favorite,review FROM history WHERE op=?", [r[0]])
            try db.run("DELETE FROM history WHERE op=?", [r[0]])
            return r[1].string
        }
    }
    public func preferences(_ key: String) throws -> LocationPrefs {
        guard let text = try db.run("SELECT value FROM prefs WHERE scope=?", [.text(key)]).first?[0].string else {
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
}

extension Catalog {
    public func position(id: String, in selection: Selection) throws -> Int? {
        guard let a = try asset(id: id) else { return nil }
        let (from, args) = predicate(selection)
        guard try !db.run("SELECT 1" + from + " AND a.id=?", args + [.text(id)]).isEmpty else { return nil }
        let condition: String
        let values: [SQL]
        if selection.order == .name {
            condition = "(a.name COLLATE NOCASE<? OR (a.name COLLATE NOCASE=? AND a.path<?))"
            values = [.text(a.name), .text(a.name), .text(a.relativePath)]
        } else {
            condition =
                "(a.taken" + (selection.order == .newest ? ">" : "<") + "? OR (a.taken=? AND a.path"
                + (selection.order == .newest ? "<" : ">") + "?))"
            values = [
                .real(a.captureDate.timeIntervalSince1970), .real(a.captureDate.timeIntervalSince1970),
                .text(a.relativePath),
            ]
        }
        return Int(try db.run("SELECT count(*)" + from + " AND " + condition, args + values).first?[0].integer ?? 0)
    }
}
