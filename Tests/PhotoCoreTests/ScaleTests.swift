import Foundation
import Testing

@testable import PhotoCore

@Test(.enabled(if: ProcessInfo.processInfo.environment["PHOTOCARRY_BENCHMARK"] == "1"))
func catalogScale() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let catalog = try Catalog(root: fixture.url)
    func elapsed(_ body: () throws -> Void) rethrows -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        try body()
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }
    func percentile(_ times: [Double]) -> Double {
        let sorted = times.sorted()
        return sorted[Int(ceil(Double(sorted.count) * 0.95)) - 1]
    }
    let folderCount = 100_000
    try catalog.db.script(
        """
        WITH RECURSIVE n(x) AS (VALUES(0) UNION ALL SELECT x+1 FROM n WHERE x<99999)
        INSERT INTO folders(path,parent,name,seen) SELECT printf('folder-%06d',x),'',printf('folder-%06d',x),'benchmark' FROM n;
        """)
    var start = 0
    for count in [100_000, 1_000_000] {
        try catalog.db.transaction {
            try catalog.db.run(
                """
                WITH RECURSIVE n(x) AS (VALUES(?) UNION ALL SELECT x+1 FROM n WHERE x<?)
                INSERT INTO assets(id,path,folder,name,stem,kind,size,mtime,inode,seen,taken)
                SELECT printf('asset-%08d',x),printf('folder-%06d/IMG_%08d.jpg',x%100000,x),printf('folder-%06d',x%100000),
                  printf('IMG_%08d.jpg',x),printf('img_%08d',x),'photo',1000000+x,1720000000+x,printf('%d',x),'benchmark',1720000000+x FROM n
                """, [.int(Int64(start)), .int(Int64(count - 1))])
        }
        start = count
        var opens = [Double]()
        var folders = [Double]()
        var rootPages = [Double]()
        var tree = [Double]()
        for sample in 0..<30 {
            opens.append(
                try elapsed {
                    let c = try Catalog(root: fixture.url, access: .existingReadOnly)
                    #expect(try c.count() == count)
                    #expect(try c.page(limit: 120).count == 120)
                })
            var s = Selection()
            s.folder = String(format: "folder-%06d", (sample * 1999) % folderCount)
            folders.append(
                try elapsed {
                    _ = try catalog.count(s)
                    _ = try catalog.page(s, limit: 120)
                })
            rootPages.append(try elapsed { _ = try catalog.page(offset: (sample % 10) * 120, limit: 120) })
            tree.append(try elapsed { _ = try catalog.childFolders(offset: sample * 60, limit: 60) })
        }
        print(
            String(
                format:
                    "BENCH rows=%d folders=%d open_count_first_page_p95_ms=%.3f folder_count_page_p95_ms=%.3f root_page_p95_ms=%.3f tree_page_p95_ms=%.3f",
                count, folderCount, percentile(opens), percentile(folders), percentile(rootPages), percentile(tree)))
    }
    var times = [Double]()
    for i in 0..<10_000 {
        let id = String(format: "asset-%08d", i % 100)
        times.append(try elapsed { try catalog.mark(id, (i / 100).isMultiple(of: 2) ? .pending : .keep) })
    }
    #expect(try catalog.undoCount() == Catalog.undoLimit)
    #expect(try catalog.db.run("SELECT count(*) FROM history")[0][0].integer == Int64(Catalog.undoLimit))
    #expect(try catalog.integrity() == "ok")
    print(
        String(
            format: "BENCH reviews=%d durable_mark_p95_ms=%.3f total_review_seconds=%.3f", times.count,
            percentile(times), times.reduce(0, +) / 1000))
}
