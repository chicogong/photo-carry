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

@Test func relationsSearchDirectFolderAndAliases() throws {
    let f = try Fixture()
    defer { f.remove() }
    let target = try f.put("Originals/Sub/hidden_name.png", Fixture.jpeg)
    _ = try f.put("Originals/top.jpg")
    _ = try f.put("ArchiveA/2026/a.jpg")
    _ = try f.put("ArchiveB/2026/b.jpg")
    let mirror = f.url.appendingPathComponent("Mirror/年度精选")
    try FileManager.default.createDirectory(at: mirror, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
        atPath: mirror.appendingPathComponent("ref.png").path,
        withDestinationPath: "../../Originals/Sub/hidden_name.png")
    let dupLink1 = f.url.appendingPathComponent("LinksA/2026")
    let dupLink2 = f.url.appendingPathComponent("LinksB/2026")
    try FileManager.default.createDirectory(at: dupLink1, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: dupLink2, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
        atPath: dupLink1.appendingPathComponent("a.jpg").path,
        withDestinationPath: "../../ArchiveA/2026/a.jpg")
    try FileManager.default.createSymbolicLink(
        atPath: dupLink2.appendingPathComponent("b.jpg").path,
        withDestinationPath: "../../ArchiveB/2026/b.jpg")
    try FileManager.default.createSymbolicLink(
        atPath: f.url.appendingPathComponent("ShortcutToOriginals").path,
        withDestinationPath: "Originals")
    try FileManager.default.createSymbolicLink(
        atPath: f.url.appendingPathComponent("UnsafeExternal").path,
        withDestinationPath: "/System/Library")

    let cat = try Catalog(root: f.url)
    try cat.scan()
    #expect(try cat.count() == 4)
    try cat.prepareShortcutCollections()
    let aliases = try cat.directoryAliases()
    #expect(aliases.count == 1 && aliases[0].alias == "ShortcutToOriginals" && aliases[0].target == "Originals")

    let subAsset = try #require(try cat.page().first { $0.name == "hidden_name.png" })
    try cat.db.run("INSERT OR IGNORE INTO albums VALUES(?)", [.text("2026旅行/精选")])
    try cat.db.run("INSERT OR IGNORE INTO memberships VALUES(?,?)", [.text("2026旅行/精选"), .text(subAsset.id)])

    var albumScope = Selection()
    albumScope.album = "2026旅行/精选"
    #expect(try cat.count(albumScope) == 1 && cat.page(albumScope).first?.id == subAsset.id)

    var searchAlbum = Selection()
    searchAlbum.search = "2026旅行"
    #expect(try cat.count(searchAlbum) == 1 && cat.page(searchAlbum).first?.id == subAsset.id)

    var searchMirror = Selection()
    searchMirror.search = "年度精选"
    #expect(try cat.count(searchMirror) == 1 && cat.page(searchMirror).first?.id == subAsset.id)

    var direct = Selection()
    direct.folder = "Originals"
    direct.includeSubfolders = false
    #expect(try cat.count(direct) == 1 && cat.page(direct).first?.name == "top.jpg")

    let cols = try cat.collections()
    #expect(cols.contains { $0.kind == .directoryAlias && $0.targetPath == "Originals" && $0.title == "ShortcutToOriginals" })
    #expect(cols.contains { $0.kind == .mirrorFolder && $0.targetPath == "Mirror/年度精选" })
    #expect(cols.contains { $0.kind == .mirrorFolder && $0.targetPath == "LinksA/2026" && $0.title == "LinksA / 2026" })
    #expect(cols.contains { $0.kind == .mirrorFolder && $0.targetPath == "LinksB/2026" && $0.title == "LinksB / 2026" })
    #expect(cols.contains { $0.kind == .album && $0.targetPath == "2026旅行/精选" })

    let rel = try cat.relations(for: subAsset)
    #expect(rel.albums == ["2026旅行/精选"])
    #expect(rel.shortcutFolders == ["Mirror/年度精选"])
    #expect((try cat.referencingMap(for: [subAsset.relativePath]))[subAsset.relativePath] == ["Mirror/年度精选"])
    #expect(try Data(contentsOf: target) == Fixture.jpeg)
}

@Test func changedFoldersSinceLastScanDetectsOfflineNestedChanges() throws {
    let f = try Fixture()
    defer { f.remove() }
    _ = try f.put("A/Inner/one.jpg")
    let cat = try Catalog(root: f.url)
    try cat.scan()
    #expect(try cat.changedFoldersSinceLastScan().isEmpty)

    _ = try f.put("A/Inner/two.jpg")
    try FileManager.default.setAttributes(
        [.modificationDate: Date().addingTimeInterval(5)],
        ofItemAtPath: f.url.appendingPathComponent("A/Inner").path)
    let changed = try cat.changedFoldersSinceLastScan()
    #expect(changed.contains("A/Inner"))

    try cat.scan(folders: changed, changedOnly: true)
    #expect(try cat.count() == 2)
    #expect(try cat.changedFoldersSinceLastScan().isEmpty)

    _ = try f.put("NewTop/new.jpg")
    let withNewRoot = try cat.changedFoldersSinceLastScan()
    #expect(withNewRoot.contains(""))
    try cat.scan(folders: withNewRoot, changedOnly: true)
    #expect(try cat.count() == 3)

    // Upgraded legacy catalogs can have folders without folder_stamp rows.
    try cat.db.run("DELETE FROM folder_stamp WHERE path='A/Inner'")
    _ = try f.put("A/Inner/three.jpg")
    try FileManager.default.setAttributes(
        [.modificationDate: Date().addingTimeInterval(10)],
        ofItemAtPath: f.url.appendingPathComponent("A/Inner").path)
    let legacyChanged = try cat.changedFoldersSinceLastScan()
    #expect(legacyChanged.contains("A/Inner"))
    try cat.scan(folders: legacyChanged, changedOnly: true)
    #expect(try cat.count() == 4)
}

@Test func phase2OrderingBatchIgnoreBrokenAndMissingCleanup() throws {
    let f = try Fixture()
    defer { f.remove() }
    let bigURL = try f.put("Media/big.jpg", Data(repeating: 0xAB, count: 4096))
    let smallURL = try f.put("Media/small.jpg", Data(repeating: 0xCD, count: 512))
    let goneURL = try f.put("Media/gone.jpg", Fixture.jpeg)
    let debugURL = try f.put("Ledger/debug.png", Fixture.jpeg)
    let mirror = f.url.appendingPathComponent("Mirror")
    let subMirror = mirror.appendingPathComponent("Sub")
    try FileManager.default.createDirectory(at: subMirror, withIntermediateDirectories: true)
    let validLink = mirror.appendingPathComponent("big.jpg")
    let brokenLink = mirror.appendingPathComponent("gone.jpg")
    let nestedLink = subMirror.appendingPathComponent("small.jpg")
    try FileManager.default.createSymbolicLink(atPath: validLink.path, withDestinationPath: "../Media/big.jpg")
    try FileManager.default.createSymbolicLink(atPath: brokenLink.path, withDestinationPath: "../Media/gone.jpg")
    try FileManager.default.createSymbolicLink(atPath: nestedLink.path, withDestinationPath: "../../Media/small.jpg")

    let cat = try Catalog(root: f.url)
    try cat.scan()
    try cat.prepareShortcutCollections()

    // 1. Order by size (largest / smallest) and position lookup
    var largest = Selection()
    largest.order = .largest
    let ascDesc = try cat.page(largest)
    #expect(ascDesc.first?.name == "big.jpg" && ascDesc.last?.name == "small.jpg")
    if let big = ascDesc.first, let small = ascDesc.last {
        #expect(try cat.position(id: small.id, in: largest) == ascDesc.count - 1)

        // 2. Atomic batch mark & single-step undo
        try cat.mark([big.id, small.id], .pending)
        #expect(try cat.asset(id: big.id)?.review == "pending")
        #expect(try cat.asset(id: small.id)?.review == "pending")
        #expect(try cat.undoCount() == 1)
        _ = try cat.undo()
        #expect(try cat.asset(id: big.id)?.review == "")
        #expect(try cat.asset(id: small.id)?.review == "")
    }

    // 3. Folder counts propagate upward cleanly for both physical folders and pure-shortcut parent containers
    let fCounts = try cat.folderCounts()
    #expect((fCounts["Media"] ?? 0) == 3)
    #expect((fCounts["Mirror/Sub"] ?? 0) == 1)
    #expect((fCounts["Mirror"] ?? 0) == 3)

    // 4. Ignore folder removes SQLite index rows only without deleting disk file
    try cat.ignoreFolder("Ledger")
    #expect(try cat.ignoredFolders() == ["Ledger"])
    #expect(try cat.count() == 3)
    #expect(FileManager.default.fileExists(atPath: debugURL.path))
    try cat.unignoreFolder("Ledger")
    try cat.scan(folders: ["Ledger"], changedOnly: true)
    #expect(try cat.count() == 4)

    // 5. Missing cleanup + broken shortcut trashing
    try FileManager.default.removeItem(at: goneURL)
    try cat.scan()
    let missingSummary = try cat.missingFolderSummary()
    #expect(missingSummary.first?.folder == "Media" && missingSummary.first?.count == 1)
    let broken = try cat.brokenShortcuts()
    #expect(broken.count == 1 && broken[0].name == "gone.jpg")
    let trashedCount = try cat.trashBrokenShortcuts(broken)
    #expect(trashedCount == 1)
    #expect(!FileManager.default.fileExists(atPath: brokenLink.path))
    #expect(FileManager.default.fileExists(atPath: validLink.path))
    #expect(FileManager.default.fileExists(atPath: bigURL.path) && FileManager.default.fileExists(atPath: smallURL.path))
    #expect(try cat.purgeMissingEntries(in: "Media") == 1)
    #expect(try cat.missingFolderSummary().isEmpty)
}
