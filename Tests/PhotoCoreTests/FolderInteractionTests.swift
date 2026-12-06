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
