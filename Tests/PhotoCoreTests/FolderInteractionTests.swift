import Foundation
import Testing

@testable import PhotoCore

@Test func linkedFolderUsesOriginalAssetsAndPreservesFlags() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let original = try f.put("Original/one.png", Fixture.jpeg)
    _ = try f.put("Albums/Year/direct.jpg")
    let folder = f.url.appendingPathComponent("Albums/Year")
    func link(_ name: String, _ target: String) throws {
        try FileManager.default.createSymbolicLink(
            atPath: folder.appendingPathComponent(name).path, withDestinationPath: target)
    }
    try link("alias.png", "../../Original/one.png")
    try link("again.jpeg", "../../Original/one.png")
    try link("outside.png", "/System/Library/Outside.png")
    try link("broken.png", "absent.png")
    try link("loop", "..")
    let cat = try Catalog(root: f.url)
    try cat.scan()
    var album = Selection()
    album.folder = "Albums"
    #expect(try cat.count(album) == 1)
    try cat.prepareFolderLinks("Albums")
    let page = try cat.page(album)
    #expect(
        try cat.count(album) == 2 && Set(page.map(\.relativePath)) == ["Original/one.png", "Albums/Year/direct.jpg"])
    let asset = try #require(page.first { $0.name == "one.png" })
    #expect(try cat.count() == 2)
    #expect(await Thumbnails.shared.image(asset, in: cat) != nil)
    #expect(try cat.position(id: asset.id, in: album) == page.firstIndex { $0.id == asset.id })
    try cat.mark(asset.id, .favorite)
    let reader = try Catalog(root: f.url, access: .existingReadOnly)
    #expect(try reader.page(album).first { $0.id == asset.id }?.favorite == true)
    album.search = "one"
    #expect(try reader.count(album) == 1 && reader.page(album).first?.id == asset.id)
    try FileManager.default.removeItem(at: folder.appendingPathComponent("alias.png"))
    try FileManager.default.removeItem(at: folder.appendingPathComponent("again.jpeg"))
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: folder.path)
    try reader.prepareFolderLinks("Albums")
    #expect(try reader.count(album) == 0)
    #expect(try Data(contentsOf: original) == Fixture.jpeg)
}

@Test func finderReviewFoldersFollowMarksAndProtectForeignFiles() throws {
    let f = try Fixture()
    defer { f.remove() }
    let one = try f.put("A/one.jpg")
    let two = try f.put("B/one.jpg")
    let unrelated = try f.put("PhotoCarry 整理/my.txt", Data("user".utf8))
    let cat = try Catalog(root: f.url)
    try cat.scan()
    let a = try #require(try cat.page().first { $0.folder == "A" })
    let b = try #require(try cat.page().first { $0.folder == "B" })
    try cat.mark(a.id, .favorite)
    try cat.mark(b.id, .favorite)
    try cat.mark(a.id, .pending)
    let favorites = try cat.reviewFolder(.favorites)
    let pending = try cat.reviewFolder(.pending)
    #expect(favorites.deletingLastPathComponent() != unrelated.deletingLastPathComponent())
    let links = try FileManager.default.contentsOfDirectory(
        at: favorites, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
    #expect(links.count == 2)
    #expect(
        Set(links.map { $0.resolvingSymlinksInPath().standardizedFileURL.path })
            == Set([one, two].map { $0.resolvingSymlinksInPath().standardizedFileURL.path }))
    let protected = pending.appendingPathComponent("one.jpg")
    try FileManager.default.removeItem(at: protected)
    try Data("manually placed".utf8).write(to: protected)
    try cat.restorePending()
    #expect(try Data(contentsOf: protected) == Data("manually placed".utf8))
    try cat.undo()
    try cat.mark(a.id, .favorite)
    #expect(
        try FileManager.default.contentsOfDirectory(
            at: favorites, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
        ).count == 1)
    try cat.scan(rebuild: true)
    #expect(try cat.count() == 2 && cat.childFolders().contains("PhotoCarry 整理"))
    #expect(
        try Data(contentsOf: one) == Fixture.jpeg && Data(contentsOf: two) == Fixture.jpeg
            && Data(contentsOf: unrelated) == Data("user".utf8))
}

@Test func mediaDiagnosticsAndRecentLibraryIdentity() throws {
    let f = try Fixture()
    defer { f.remove() }
    let zero = try f.put("empty.png", Data())
    let photo = try f.put("normal.png", Fixture.jpeg)
    let cat = try Catalog(root: f.url)
    try cat.checkPreviewSource(photo)
    #expect(throws: CarryError.self) { try cat.checkPreviewSource(zero) }
    #expect(throws: CarryError.self) { try cat.checkPreviewSource(f.url.appendingPathComponent("missing.mov")) }
    try Catalog.verifyLocation(f.url, id: cat.info.libraryId)
    #expect(throws: CarryError.self) { try Catalog.verifyLocation(f.url, id: UUID()) }
}

@Test func portableCatalogReopensAtNewLocationAndProtectsReplacedDrive() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let root = fixture.url.appendingPathComponent("First mount")
    let moved = fixture.url.appendingPathComponent("Second mount")
    _ = try fixture.put("First mount/Media/one.jpg")
    _ = try fixture.put("First mount/Media/two.jpg")
    _ = try fixture.put("First mount/PhotoCarry.app/Contents/Resources/demo.jpg")
    #expect(throws: CarryError.self) { try Catalog(root: root, access: .existing) }
    #expect(!fixture.fm.fileExists(atPath: root.appendingPathComponent(".photocarry").path))

    let original = try Catalog(root: root)
    try original.scan()
    let photos = try original.page()
    #expect(photos.count == 2)
    for item in photos { try original.mark(item.id, .pending) }
    _ = try original.reviewFolder(.pending)
    try fixture.fm.moveItem(at: root, to: moved)
    try fixture.fm.createDirectory(at: root, withIntermediateDirectories: false)
    _ = try Catalog(root: root)
    #expect(throws: CarryError.self) { try original.reviewFolder(.pending) }
    #expect(!fixture.fm.fileExists(atPath: root.appendingPathComponent("PhotoCarry 整理").path))

    let next = try Catalog(root: moved, access: .existing)
    #expect(try Catalog.libraryInfo(at: moved).libraryId == original.info.libraryId)
    let pending = try next.reviewFolder(.pending)
    for file in photos {
        let link = pending.appendingPathComponent(file.name)
        #expect(try fixture.fm.destinationOfSymbolicLink(atPath: link.path) == "../../" + file.relativePath)
        #expect(try Data(contentsOf: link) == Fixture.jpeg)
    }
    try next.restorePending()
    try next.undo()
    #expect(try fixture.fm.contentsOfDirectory(at: pending, includingPropertiesForKeys: nil, options: .skipsHiddenFiles).count == 2)
    try next.mark(photos[0].id, .restore)
    try next.undo()
    #expect(try Data(contentsOf: pending.appendingPathComponent(photos[0].name)) == Fixture.jpeg)
}

@Test func timelineAndUndoPositionStayExactAcrossScopes() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let catalog = try Catalog(root: fixture.url)
    #expect(try catalog.months(Selection()).isEmpty)
    try catalog.db.script("""
        WITH RECURSIVE n(x) AS (VALUES(0) UNION ALL SELECT x+1 FROM n WHERE x<32)
        INSERT INTO assets(id,path,folder,name,stem,kind,size,mtime,inode,seen,taken)
        SELECT printf('%d',x),printf('A/%d.jpg',x),'A',printf('%d.jpg',x),'img','photo',20,1,x,'fixture',
               CASE WHEN x=0 THEN 1e25 ELSE 1600000000+2592000*(x%4) END FROM n;
        UPDATE assets SET missing=1 WHERE id='32';
        INSERT INTO flags VALUES('3',1,'pending');
        """)
    let months = try catalog.statistics.run("SELECT DISTINCT month FROM assets WHERE missing=0 ORDER BY month DESC").map { $0[0].string }
    #expect(try catalog.months(Selection()) == months)
    var scope = Selection()
    for shelf in [Shelf.all, .favorites, .missing, .pending] {
        scope.shelf = shelf
        for order in Order.allCases {
            scope.order = order
            let page = try catalog.page(scope)
            for (index, item) in page.enumerated() {
                #expect(try catalog.position(id: item.id, in: scope, nearPageAt: index / 4 * 4, pageSize: 4) == index)
                #expect(try catalog.position(id: item.id, in: scope, nearPageAt: 500, pageSize: 4) == index)
            }
        }
    }
    #expect(try catalog.position(id: "10", in: scope, nearPageAt: 0) == nil)
}

@Test func folderPagesMergeShortcutsInGlobalOrder() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let catalog = try Catalog(root: fixture.url)
    try catalog.db.script("""
        WITH RECURSIVE n(x) AS (VALUES(0) UNION ALL SELECT x+1 FROM n WHERE x<299)
        INSERT INTO assets(id,path,folder,name,stem,kind,size,mtime,inode,seen,taken)
        SELECT printf('%d',x),printf('%s/%03d.jpg',CASE x%3 WHEN 0 THEN 'Other' WHEN 1 THEN 'A/Child' ELSE 'A' END,x),
               CASE x%3 WHEN 0 THEN 'Other' WHEN 1 THEN 'A/Child' ELSE 'A' END,printf('%03d.jpg',x),'img','photo',100,1,x,'fixture',1600000000+(x%13)
        FROM n;
        INSERT INTO folder_links SELECT 'A',path FROM assets WHERE CAST(id AS INTEGER)%5=0;
        INSERT INTO folder_links SELECT 'A/Child',path FROM assets WHERE CAST(id AS INTEGER)%7=0;
        UPDATE assets SET owner='6' WHERE id='0';
        UPDATE assets SET missing=1 WHERE id='105';
        """)
    var scope = Selection()
    scope.folder = "A"
    for order in Order.allCases {
        scope.order = order
        // A search for "/" matches every relative path here and exercises the general SQL implementation.
        var reference = scope
        reference.search = "/"
        let expected = try catalog.page(reference, limit: 1000)
        #expect(try catalog.count(scope) == expected.count)
        for offset in [0, 4, 120, expected.count - 2, 1025] {
            #expect(try catalog.page(scope, offset: offset, limit: 24) == Array(expected.dropFirst(offset).prefix(24)))
        }
    }
}

@Test func dominantFolderCountHandlesAdjacentSiblingNames() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let catalog = try Catalog(root: fixture.url)
    try catalog.db.script("""
        WITH RECURSIVE n(x) AS (VALUES(0) UNION ALL SELECT x+1 FROM n WHERE x<1200)
        INSERT INTO assets(id,path,folder,name,stem,kind,size,mtime,inode,seen,taken)
        SELECT printf('%d',x),printf('%s/%d.jpg',folder,x),folder,'p.jpg','p','photo',1,1,x,'test',1
        FROM (SELECT x,CASE x WHEN 0 THEN 'A.' WHEN 1 THEN 'A-z' WHEN 2 THEN 'Z' WHEN 3 THEN '0' WHEN 4 THEN 'A' ELSE 'A/Inner' END AS folder FROM n);
        UPDATE assets SET missing=1 WHERE id='5';
        """)
    var scope = Selection()
    scope.folder = "A"
    #expect(try catalog.count(scope) == 1196)
}

@Test func linkToLocalCompanionCanRevealPrimaryOutsideTheSelectedFolder() throws {
    let f = try Fixture()
    defer { f.remove() }
    try f.put("原片/A.jpg")
    try f.put("整理/A.xmp", Data("edit".utf8))
    try f.put("整理/B.jpg")
    let cat = try Catalog(root: f.url)
    try cat.scan()
    // A known Apple Photos companion can retain its owner after one file is relocated.
    let primary = try #require(try cat.page().first { $0.folder == "原片" })
    try cat.db.run("UPDATE assets SET owner=? WHERE path='整理/A.xmp'", [.text(primary.id)])
    try cat.db.run("INSERT INTO folder_links VALUES('整理','整理/A.xmp'),('整理','整理/B.jpg')")
    for reader in [cat, try Catalog(root: f.url, access: .existingReadOnly)] {
        var s = Selection()
        s.folder = "整理"
        for order in Order.allCases {
            s.order = order
            let items = try reader.page(s)
            #expect(items.count == 2 && items.contains { $0.id == primary.id })
            #expect(try reader.count(s) == 2)
            #expect(try reader.position(id: primary.id, in: s) == items.firstIndex { $0.id == primary.id })
        }
    }
}
