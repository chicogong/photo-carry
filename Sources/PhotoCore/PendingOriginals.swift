import Darwin
import Foundation

public struct PendingOriginal: Identifiable, Hashable, Sendable {
    public let id, path, folder: String
    public let companion: Bool
    public let size: Int64
    public let modified: Double
}

extension Catalog {
    public func pendingOriginals() throws -> [PendingOriginal] {
        try reader.run("""
            SELECT a.id,a.path,a.folder,a.owner IS NOT NULL,a.size,a.mtime FROM flags f
            JOIN assets a ON (a.id=f.id OR a.owner=f.id)
            WHERE f.review='pending' AND a.missing=0 ORDER BY a.folder,a.path
            """).map {
                PendingOriginal(id: $0[0].string, path: $0[1].string, folder: $0[2].string,
                    companion: $0[3].integer != 0, size: $0[4].integer, modified: $0[5].double)
            }
    }

    /// Finder must receive the same files the user just reviewed, even after a rescan or undo.
    public func originalURLs(for displayed: [PendingOriginal]) throws -> [URL] {
        guard let first = displayed.first else { return [] }
        try checkConnection()
        let current = Set(try pendingOriginals())
        return try displayed.map { entry in
            guard entry.folder == first.folder, current.contains(entry) else {
                throw CarryError("待删除清单已变化，请刷新后重新核对。")
            }
            let url = try sourceURL(entry.path)
            guard let st = try Disk.node(url), st.st_mode & S_IFMT == S_IFREG,
                entry.size < 0 || st.st_size == entry.size,
                entry.modified <= 0 || abs(Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9 - entry.modified) < 0.001
            else { throw CarryError("原件已变化或无法访问，请刷新索引后重新核对：" + entry.path) }
            return url
        }
    }
}
