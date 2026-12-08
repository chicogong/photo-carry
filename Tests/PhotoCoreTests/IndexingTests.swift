import Foundation
import Testing

@testable import PhotoCore

@Test func catalogTotalsAndDeepPagesStayExactAcrossWritesAndLegacyReopen() throws {
    let f = try Fixture()
    defer { f.remove() }
    let writer = try Catalog(root: f.url)
    let reader = try Catalog(root: f.url, access: .existingReadOnly)
    try writer.db.script("""
        WITH RECURSIVE n(x) AS (VALUES(0) UNION ALL SELECT x+1 FROM n WHERE x<3004)
        INSERT INTO assets(id,path,folder,name,stem,kind,size,mtime,inode,seen,taken)
        SELECT x,printf('A/IMG-%d.jpg',x),'A',printf('IMG-%02d.jpg',x%31),'img',
               CASE x%2 WHEN 0 THEN 'video' ELSE 'photo' END,1,1,x,'fixture',x%17 FROM n;
        UPDATE assets SET owner='1' WHERE id='2';
        UPDATE assets SET kind='sidecar' WHERE id='3';
        UPDATE assets SET missing=1 WHERE id IN ('4','5');
        DELETE FROM assets WHERE id IN ('6','7');
        """)
    #expect(throws: CarryError.self) {
        try writer.db.transaction {
            try writer.db.run("UPDATE assets SET missing=1 WHERE id='1'")
            throw CarryError("roll back")
        }
    }
    for shelf in [Shelf.all, .videos, .missing] {
        for order in Order.allCases {
            var scope = Selection()
            scope.shelf = shelf
            scope.order = order
            var reference = scope
            reference.search = "IMG-"
            let count = try reader.count(reference)
            #expect(try reader.count(scope) == count)
            for offset in [0, 1024, count / 2, max(0, count - 121), max(0, count - 1), count, count + 7] {
                #expect(try reader.page(scope, offset: offset) == reader.page(reference, offset: offset))
            }
        }
    }
    try writer.db.script("""
        DROP TRIGGER media_totals_insert; DROP TRIGGER media_totals_update; DROP TRIGGER media_totals_delete;
        DROP TABLE media_totals;
        """)
    let legacy = try Catalog(root: f.url, access: .existingReadOnly)
    #expect(try legacy.count() == 2999)
    let upgraded = try Catalog(root: f.url, access: .existing)
    #expect(try upgraded.count() == 2999)
}

@Test func resumeInsideFolderAndFinishMetadataSeparately() throws {
    let f = try Fixture()
    defer { f.remove() }
    for n in 0..<700 { try f.put(String(format: "A/%04d.jpg", n)) }
    let cat = try Catalog(root: f.url)
    let before = try f.inventory()
    var stop = false
    do {
        try cat.scan(includeMetadata: false, cancelled: { stop }) { if $0.scanned >= 128 { stop = true } }
        Issue.record("Expected cancellation")
    } catch is CancellationError {}
    #expect(try cat.count() == 128)
    let next = try Catalog(root: f.url)
    #expect(try next.startupWork() == .inventory)
    var finalCount = 0
    try next.scan(includeMetadata: false, progress: { finalCount = $0.scanned })
    #expect(finalCount == 700)
    #expect(try next.startupWork() == .metadata)
    #expect(try next.page().count == 120)
    let metadata = try Catalog(root: f.url)
    try metadata.finishMetadata(in: "A")
    #expect(try metadata.startupWork() == .none)
    #expect(try metadata.count() == 700)
    #expect(try f.inventory() == before)
    // A 0.1 catalog has no metadata queue or inventory marker. Its completed index is usable as-is.
    try metadata.db.script("DROP TABLE file_probe; DELETE FROM settings WHERE key='inventoried'")
    #expect(try Catalog(root: f.url).startupWork() == .none)
}

@Test func shallowRootChangesPreserveNeighborsAndDiscoverNewSubtrees() throws {
    let f = try Fixture()
    defer { f.remove() }
    try f.put("A/a.jpg")
    try f.put("旧目录/一层/旧.jpg")
    let cat = try Catalog(root: f.url)
    try cat.scan()
    let old = try #require(try cat.page().first { $0.folder.hasPrefix("旧目录") })
    try cat.mark(old.id, .favorite)
    let seen = try cat.db.run("SELECT seen FROM assets WHERE folder='A'")[0][0]
    try FileManager.default.moveItem(at: f.url.appendingPathComponent("旧目录"), to: f.url.appendingPathComponent("新目录"))
    try f.put("新增.jpg")
    let original = try f.inventory()
    try cat.scan(folders: [""], changedOnly: true)
    #expect(try cat.count() == 3)
    #expect(try cat.db.run("SELECT seen FROM assets WHERE folder='A'")[0][0] == seen)
    #expect(try cat.asset(id: old.id)?.favorite == true)
    #expect(try cat.asset(id: old.id)?.folder == "新目录/一层")
    #expect(try cat.childFolders() == ["A", "新目录"])
    #expect(try f.inventory() == original)
}

@Test func folderCacheMatchesFullOrderAndInvalidatesAcrossConnections() throws {
    let f = try Fixture()
    defer { f.remove() }
    // Seed direct rows, descendants, similar prefixes, and tied capture dates.
    let cat = try Catalog(root: f.url)
    try cat.db.transaction {
        for i in 0..<384 {
            let folder = ["A", "A/一", "A/二/子", "AA"][i % 4]
            let path = folder + "/" + String(format: "%03d.jpg", i)
            try cat.db.run(
                """
                INSERT INTO assets(id,path,folder,name,stem,kind,size,mtime,inode,seen,taken)
                VALUES(?,?,?,?,'','photo',1,1,'0','test',?)
                """, [.text(path), .text(path), .text(folder), .text(path), .int(Int64(i % 9))])
        }
    }
    var scope = Selection()
    for sort in [Order.newest, .oldest, .name] {
        scope.order = sort
        scope.folder = nil
        let global = try cat.page(scope, limit: 1000)
        for folder in ["A", "A/二/子", "AA", "缺失"] {
            scope.folder = folder
            let exact = global.filter { $0.relativePath.hasPrefix(folder + "/") }
            #expect(try cat.count(scope) == exact.count)
            for offset in [0, 37, 119, 261, 2000] {
                #expect(
                    try cat.page(scope, offset: offset, limit: 41).map(\.id)
                        == Array(exact.dropFirst(offset).prefix(41)).map(\.id))
            }
        }
    }
    scope.folder = "A"
    scope.order = .newest
    let count = try cat.count(scope)
    let top = try #require(try cat.page(scope, limit: 1).first)
    let other = try Catalog(root: f.url)
    try other.mark(top.id, .favorite)
    #expect(try cat.page(scope, limit: 1).first?.favorite == true)
    try other.db.run("UPDATE assets SET missing=1 WHERE id=?", [.text(top.id)])
    #expect(try cat.count(scope) == count - 1)
    #expect(try cat.page(scope, limit: 1).first?.id != top.id)
}
