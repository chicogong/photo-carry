import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import Testing

@testable import PhotoCore

struct Fixture {
    let url: URL
    let fm = FileManager.default
    init() throws {
        let base =
            ProcessInfo.processInfo.environment["PHOTOCARRY_TEST_PARENT"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.temporaryDirectory
        url = base.appendingPathComponent("pc-test-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
    }
    func remove() { try? fm.removeItem(at: url) }
    @discardableResult func put(_ path: String, _ bytes: Data? = nil) throws -> URL {
        let dest = url.appendingPathComponent(path)
        try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (bytes ?? Self.jpeg).write(to: dest, options: .withoutOverwriting)
        return dest
    }
    static let jpeg: Data = {
        let ctx = CGContext(
            data: nil, width: 16, height: 12, bitsPerComponent: 8, bytesPerRow: 64,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(red: 0.15, green: 0.5, blue: 0.4, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 12))
        let bytes = NSMutableData()
        let sink = CGImageDestinationCreateWithData(bytes, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(sink, ctx.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(sink))
        return bytes as Data
    }()
    func inventory() throws -> [String: String] {
        var snapshot = [String: String]()
        guard
            let walker = fm.enumerator(
                at: url, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
        else { return [:] }
        for case let file as URL in walker
        where try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
            let rel = String(file.path.dropFirst(url.path.count + 1))
            snapshot[rel] = SHA256.hash(data: try Data(contentsOf: file)).map { String(format: "%02x", $0) }.joined()
        }
        return snapshot
    }
}

@Test func reviewRefreshRestoreAndOriginalBytes() throws {
    let f = try Fixture()
    defer { f.remove() }
    try f.put("旅行/甲.jpg")
    try f.put("旅行/乙.jpg")
    try f.put("生活/丙.jpg")
    let before = try f.inventory()
    let c = try Catalog(root: f.url)
    try c.scan()
    let items = try c.page()
    #expect(items.count == 3)
    let id = items[0].id
    try c.mark(id, .favorite)
    try c.mark(id, .pending)
    try c.mark(items[1].id, .pending)
    #expect(try c.pendingTotals().count == 2)
    try c.restorePending()
    #expect(try c.pendingTotals().count == 0)
    _ = try c.undo()
    #expect(try c.pendingTotals().count == 2)
    try c.scan()
    let reopened = try Catalog(root: f.url)
    #expect(try reopened.asset(id: id)?.favorite == true)
    #expect(try reopened.asset(id: id)?.review == "pending")
    #expect(try reopened.integrity() == "ok")
    #expect(try f.inventory() == before)
    let backup = try c.backup()
    #expect(try Database(backup.path, readOnly: true).run("PRAGMA quick_check").first?[0].string == "ok")
}
@Test func portableRelativeIdentityMoveAndMissing() throws {
    let f = try Fixture()
    defer { f.remove() }
    try f.put("2025/A.jpg")
    let c = try Catalog(root: f.url)
    try c.scan()
    let a = try #require(try c.page().first)
    try c.mark(a.id, .pending)
    try f.fm.moveItem(at: f.url.appendingPathComponent("2025"), to: f.url.appendingPathComponent("2026"))
    try c.scan()
    #expect(try c.asset(id: a.id)?.relativePath == "2026/A.jpg")
    #expect(try c.asset(id: a.id)?.review == "pending")
    try f.fm.removeItem(at: f.url.appendingPathComponent("2026/A.jpg"))
    try c.scan()
    #expect(try c.asset(id: a.id)?.missing == true)
    var filter = Selection()
    filter.shelf = .missing
    #expect(try c.page(filter).map(\.id) == [a.id])
    let moved = f.url.deletingLastPathComponent().appendingPathComponent("reattached-" + UUID().uuidString)
    try f.fm.moveItem(at: f.url, to: moved)
    defer { try? f.fm.removeItem(at: moved) }
    #expect(throws: (any Error).self) { try c.checkConnection() }
    let connected = try Catalog(root: moved)
    #expect(connected.info.libraryId == c.info.libraryId)
    #expect(try connected.asset(id: a.id)?.review == "pending")
}
@Test func scanInterruptionResumesAndIgnoresPackages() throws {
    let f = try Fixture()
    defer { f.remove() }
    for i in 0..<260 { try f.put("目录/\(i).jpg") }
    try f.put("Apple.photoslibrary/private.jpg")
    try f.put(".隐藏/secret.jpg")
    let c = try Catalog(root: f.url)
    var stop = false
    #expect(throws: CancellationError.self) {
        try c.scan(cancelled: { stop }) { p in if p.scanned >= 128 { stop = true } }
    }
    let count = try c.count()
    #expect(count >= 128 && count < 260)
    let next = try Catalog(root: f.url)
    try next.scan()
    #expect(try next.count() == 260)
    #expect(try next.childFolders() == ["目录"])
    #expect(try next.integrity() == "ok")
}
@Test func resourceGroupingNeedsLiveIdentifierAndPreservesSidecars() throws {
    let f = try Fixture()
    defer { f.remove() }
    try f.put("P.jpg")
    try f.put("P.xmp", Data("<xmp/>".utf8))
    try f.put("P.dng")
    try f.put("P.mov", Data([0, 1, 2, 3]))
    let before = try f.inventory()
    let c = try Catalog(root: f.url)
    try c.scan()
    #expect(try c.count() == 2)
    let image = try #require(try c.page().first(where: { $0.name == "P.jpg" }))
    #expect(Set(try c.resources(for: image.id).map(\.role)) == Set(["original", "sidecar", "alternatePhoto"]))
    try c.db.run("UPDATE assets SET live='fixture-content-id' WHERE kind IN ('photo','video')")
    try c.regroup(folder: "", run: try c.db.run("SELECT seen FROM assets LIMIT 1")[0][0].string)
    #expect(try c.count() == 1)
    #expect(try c.resources(for: image.id).contains(where: { $0.role == "pairedVideo" }))
    #expect(try f.inventory() == before)
}
@Test func manifestsPlansAndReadOnlyConnection() async throws {
    let f = try Fixture()
    defer { f.remove() }
    try f.put("旅行/甲.jpg")
    try f.put("旅行/子目录/乙.jpg")
    try f.put("旅行2/丙.jpg")
    let c = try Catalog(root: f.url)
    try c.scan()
    let before = try f.inventory()
    let a = try #require(try c.page().first(where: { $0.name == "甲.jpg" }))
    try c.mark(a.id, .pending)
    let ro = try Catalog(root: f.url, access: .existingReadOnly)
    #expect(throws: (any Error).self) { try ro.mark(a.id, .keep) }
    let plan = try ro.previewImport(folder: "旅行", target: "T7/旅行")
    #expect(plan.total == 1)
    #expect(plan.skippedPending == 1)
    #expect(plan.examples.first?.albums == ["T7/旅行/子目录/本层照片"])
    #expect(throws: (any Error).self) { try ro.previewImport(folder: "../outside", target: "T7") }
    _ = try c.exportManifest()
    let out = try c.exportManifest(pendingOnly: true)
    let obj = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: out)) as? [String: Any])
    #expect((obj["assets"] as? [[String: Any]])?.count == 1)
    let thumbnail = await Thumbnails.shared.image(a, in: c)
    #expect(thumbnail != nil)
    #expect(try f.inventory() == before)
}
@Test func publicationRejectsOverwriteAndResumesExactlyOnce() async throws {
    let f = try Fixture()
    defer { f.remove() }
    try f.put("导出/同名.jpg", Data("original".utf8))
    let c = try Catalog(root: f.url)
    let write: (URL) async throws -> Void = { try Fixture.jpeg.write(to: $0, options: .withoutOverwriting) }
    let path = try await c.publish(
        device: "D", local: "A", resource: "r", filename: "同名.jpg", folder: "导出", writer: write)
    #expect(path == "导出/同名 (2).jpg")
    let again = try await c.publish(
        device: "D", local: "A", resource: "r", filename: "同名.jpg", folder: "导出",
        writer: { _ in throw CarryError("unexpected duplicate") })
    #expect(again == path)
    let dest = f.url.appendingPathComponent(path)
    try Data("edited by owner".utf8).write(to: dest)
    await #expect(throws: (any Error).self) {
        try await c.publish(device: "D", local: "A", resource: "r", filename: "同名.jpg", folder: "导出", writer: write)
    }
    #expect(try Data(contentsOf: dest) == Data("edited by owner".utf8))
    #expect(try Data(contentsOf: f.url.appendingPathComponent("导出/同名.jpg")) == Data("original".utf8))
    await #expect(throws: (any Error).self) {
        try await c.publish(device: "D", local: "B", resource: "r", filename: "新.jpg", folder: "导出") { temp in
            try Data([0]).write(to: temp)
            throw CarryError("interrupted")
        }
    }
    #expect(!f.fm.fileExists(atPath: f.url.appendingPathComponent("导出/新.jpg").path))
    _ = try await c.publish(device: "D", local: "B", resource: "r", filename: "新.jpg", folder: "导出", writer: write)
    #expect(try Data(contentsOf: f.url.appendingPathComponent("导出/新.jpg")) == Fixture.jpeg)
}
@Test func reservedDirectoryAndSymlinks() throws {
    let f = try Fixture()
    defer { f.remove() }
    try f.put(".photocarry/unrelated.txt", Data("preserve".utf8))
    #expect(throws: (any Error).self) { try Catalog(root: f.url) }
    #expect(try Data(contentsOf: f.url.appendingPathComponent(".photocarry/unrelated.txt")) == Data("preserve".utf8))
    let other = try Fixture()
    defer { other.remove() }
    let c = try Catalog(root: other.url)
    guard
        (try? other.fm.createSymbolicLink(at: other.url.appendingPathComponent("linked"), withDestinationURL: f.url))
            != nil
    else { return }
    #expect(throws: (any Error).self) { try c.sourceURL("linked/private.jpg") }
    try other.fm.createSymbolicLink(
        at: other.url.appendingPathComponent(".photocarry/exports"), withDestinationURL: f.url)
    #expect(throws: (any Error).self) { try c.exportManifest() }
    try c.scan()
    #expect(try c.count() == 0)
}
@Test func pagingAndPreferencePersistence() throws {
    let f = try Fixture()
    defer { f.remove() }
    try f.put("A/孙.jpg")
    try f.put("A/子/孟.jpg")
    try f.put("AB/赵.jpg")
    let c = try Catalog(root: f.url)
    try c.scan()
    var s = Selection()
    s.folder = "A"
    s.order = .name
    let rows = try c.page(s)
    #expect(rows.count == 2)
    #expect(try c.position(id: rows[1].id, in: s) == 1)
    var p = LocationPrefs()
    p.anchor = rows[1].id
    p.density = 90
    p.order = .name
    try c.save(p, scope: s.key)
    let ro = try Catalog(root: f.url, access: .existingReadOnly)
    #expect(try ro.preferences(s.key).anchor == rows[1].id)
    #expect(try c.months(s).count == 1)
}

@Test func twentyUndoGroupsSurviveReopenAndKeepBulkRestoreTogether() throws {
    let f = try Fixture()
    defer { f.remove() }
    for n in 0..<24 { try f.put("A/\(n).jpg") }
    let before = try f.inventory()
    let cat = try Catalog(root: f.url)
    try cat.scan()
    let items = try cat.page()
    for item in items { try cat.mark(item.id, .pending) }
    try cat.mark(items.last!.id, .pending) // An unchanged flag consumes no undo slot.
    try cat.restorePending()
    let reopened = try Catalog(root: f.url)
    #expect(try reopened.undoCount() == 20)
    try reopened.undo()
    #expect(try reopened.pendingTotals().count == 24)
    for item in items.suffix(19).reversed() { #expect(try reopened.undo() == item.id) }
    #expect(try reopened.undo() == nil)
    #expect(try reopened.pendingTotals().count == 5)
    // Old databases could have unlimited history before the first new write.
    for i in 0..<25 {
        try cat.db.run("INSERT INTO history(op,id,favorite,review) VALUES(?,?,0,'')", [.text("legacy-\(i)"), .text(items[0].id)])
    }
    for _ in 0..<20 { #expect(try cat.undo() != nil) }
    #expect(try cat.undo() == nil)
    #expect(try f.inventory() == before)
}

@Test func finderReviewListsActualFilesAndRejectsStaleOrReplacedEntries() throws {
    let f = try Fixture()
    defer { f.remove() }
    let a = try f.put("A/twin.jpg")
    let xmp = try f.put("A/twin.xmp", Data("sidecar".utf8))
    let b = try f.put("B/twin.jpg")
    let before = try f.inventory()
    let cat = try Catalog(root: f.url)
    try cat.scan()
    let items = try cat.page()
    for item in items { try cat.mark(item.id, .pending) }
    let entries = try cat.pendingOriginals()
    let local = entries.filter { $0.folder == "A" }
    #expect(entries.count == 3 && local.filter(\.companion).count == 1)
    #expect(try Set(cat.originalURLs(for: local).map(\.path)) == Set([a.path, xmp.path]))
    #expect(throws: CarryError.self) { try cat.originalURLs(for: entries) }
    try cat.restorePending()
    #expect(throws: CarryError.self) { try cat.originalURLs(for: local) }
    try cat.undo()
    #expect(try f.inventory() == before)
    try f.fm.removeItem(at: xmp)
    try f.fm.createSymbolicLink(at: xmp, withDestinationURL: b)
    #expect(throws: CarryError.self) { try cat.originalURLs(for: local) }
    try f.fm.removeItem(at: xmp)
    #expect(throws: CarryError.self) { try cat.originalURLs(for: local) }
    #expect(try Data(contentsOf: a) == Fixture.jpeg && Data(contentsOf: b) == Fixture.jpeg)
}
