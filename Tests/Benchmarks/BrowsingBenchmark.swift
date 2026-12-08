import Foundation

@main enum BrowsingBenchmark {
    static let total = 1_000_000
    static let pageSize = 120

    static func seed(_ root: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let catalog = try Catalog(root: root)
        try catalog.db.script("""
            WITH RECURSIVE n(x) AS (VALUES(0) UNION ALL SELECT x+1 FROM n WHERE x<99999)
            INSERT INTO folders SELECT printf('folder-%06d',x),'',printf('folder-%06d',x),'bench' FROM n;
            WITH RECURSIVE n(x) AS (VALUES(0) UNION ALL SELECT x+1 FROM n WHERE x<999999)
            INSERT INTO assets(id,path,folder,name,stem,kind,size,mtime,inode,seen,taken)
            SELECT printf('id-%08d',x),printf('folder-%06d/%08d.jpg',x%100000,x),
                printf('folder-%06d',x%100000),printf('%08d.jpg',x),'test','photo',x+10,1720000000+x,x,'bench',1720000000+x FROM n;
            """)
    }

    static func timed<T>(_ work: () throws -> T) rethrows -> (T, Double) {
        let start = DispatchTime.now().uptimeNanoseconds
        let result = try work()
        return (result, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
    }

    static func verify(_ page: [Asset], offset: Int) {
        let expected = (0..<pageSize).map { String(format: "id-%08d", total - 1 - offset - $0) }
        precondition(page.map(\.id) == expected)
    }

    static func sample(_ root: URL) throws -> [Double] {
        let catalog = try Catalog(root: root, access: .existingReadOnly)
        let (count, countMS) = try timed { try catalog.count() }
        precondition(count == total)
        let ((firstCount, firstPage), firstMS) = try timed {
            let fresh = try Catalog(root: root, access: .existingReadOnly)
            return (try fresh.count(), try fresh.page())
        }
        precondition(firstCount == total)
        verify(firstPage, offset: 0)
        let (middle, middleMS) = try timed { try catalog.page(offset: total / 2) }
        verify(middle, offset: total / 2)
        let (last, lastMS) = try timed { try catalog.page(offset: total - pageSize) }
        verify(last, offset: total - pageSize)
        var folder = Selection()
        folder.folder = "folder-000123"
        let (children, folderMS) = try timed { try catalog.page(folder) }
        precondition(children.map(\.id) == (0..<10).reversed().map { String(format: "id-%08d", $0 * 100_000 + 123) })
        return [countMS, firstMS, middleMS, lastMS, folderMS]
    }

    static func scanAndMark(in scratch: URL) throws -> [Double] {
        let fm = FileManager.default
        let root = scratch.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let source = URL(fileURLWithPath: "App/Samples/山野/冰湖独舟.jpg")
        for folder in 0..<8 {
            let dir = root.appendingPathComponent(String(folder))
            try fm.createDirectory(at: dir, withIntermediateDirectories: false)
            for file in 0..<64 { try fm.copyItem(at: source, to: dir.appendingPathComponent("\(file).jpg")) }
        }
        let (catalog, scanMS) = try timed {
            let catalog = try Catalog(root: root)
            try catalog.scan()
            return catalog
        }
        let items = try catalog.page(limit: 512)
        precondition(items.count == 512)
        let (_, markMS) = try timed {
            for item in items.prefix(128) { try catalog.mark(item.id, .pending) }
        }
        let count = try catalog.pendingTotals().count
        precondition(count == 128)
        return [scanMS, markMS]
    }

    static func main() throws {
        let args = CommandLine.arguments
        guard args.count == 3 else { throw CarryError("Expected a benchmark command and a fixture directory") }
        let root = URL(fileURLWithPath: args[2], isDirectory: true)
        switch args[1] {
        case "seed": try seed(root)
        case "upgrade": _ = try Catalog(root: root, access: .existing)
        case "measure":
            let samples = try (0..<5).map { _ in try sample(root) }
            print(String(decoding: try JSONEncoder().encode(samples), as: UTF8.self))
        case "writes":
            print(String(decoding: try JSONEncoder().encode(scanAndMark(in: root)), as: UTF8.self))
        default: throw CarryError("Unknown benchmark command")
        }
    }
}
