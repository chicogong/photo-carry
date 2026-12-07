import Foundation
import ImageIO
import Testing

@testable import PhotoCore

@Test func openedCloudPhotoUsesCaptureMonthAcrossRescans() async throws {
    let f = try Fixture(), cache = try Fixture()
    defer { f.remove(); cache.remove() }
    let bytes = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(bytes, "public.jpeg" as CFString, 1, nil))
    let source = try #require(CGImageSourceCreateWithData(Fixture.jpeg as CFData, nil))
    let exif = [kCGImagePropertyExifDateTimeOriginal: "2012:02:10 13:00:00"]
    CGImageDestinationAddImageFromSource(destination, source, 0, [kCGImagePropertyExifDictionary: exif] as CFDictionary)
    try #require(CGImageDestinationFinalize(destination))
    let file = try f.put("date.jpg", bytes as Data)
    try f.fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_794_744_000)], ofItemAtPath: file.path)
    let before = try f.inventory()
    let catalog = try Catalog(root: f.url, source: .iCloudDrive, cacheDirectory: cache.url)
    try catalog.scan()
    #expect(try catalog.months(Selection()) == ["2026-11"])
    _ = try await catalog.preparePreview("date.jpg")
    #expect(try catalog.months(Selection()) == ["2012-02"])
    try catalog.scan(rebuild: true)
    let reopened = try Catalog(root: f.url, access: .existing, source: .iCloudDrive, cacheDirectory: cache.url)
    #expect(try reopened.months(Selection()) == ["2012-02"])
    #expect(try f.inventory() == before)
}

@Test func cloudInventoryAndReviewLeaveOriginalsAlone() async throws {
    let source = try Fixture(), indexes = try Fixture()
    defer { source.remove(); indexes.remove() }
    let original = try source.put("旅行/相片.jpg")
    let stub = try source.put("旅行/.远处.mov.icloud", Data("provider record".utf8))
    try source.put("旅行/.隐藏.jpg")
    try source.put("旅行/.相片.jpg.icloud")
    let before = try source.inventory()
    let catalog = try Catalog(root: source.url, source: .iCloudDrive, cacheDirectory: indexes.url)
    try catalog.scan()
    #expect(try catalog.startupWork() == .none)
    let page = try catalog.page()
    #expect(Set(page.map(\.name)) == ["相片.jpg", "远处.mov"])
    let cloudMovie = try #require(page.first { $0.isVideo })
    #expect(cloudMovie.size == -1)
    #expect(try catalog.db.run("SELECT count(*) FROM file_probe")[0][0].integer == 0)
    #expect(await Thumbnails.shared.image(cloudMovie, in: catalog) == nil)
    try catalog.mark(cloudMovie.id, .favorite)
    try catalog.mark(cloudMovie.id, .pending)
    #expect(try catalog.pendingTotals().bytes == 0)
    #expect(try catalog.undo() == cloudMovie.id)
    #expect(try catalog.db.run("SELECT count(*) FROM identity_hints")[0][0].integer == 0)
    #expect(throws: CarryError.self) { try catalog.reviewFolder(.favorites) }
    #expect(!source.fm.fileExists(atPath: source.url.appendingPathComponent("PhotoCarry 整理").path))
    #expect(!source.fm.fileExists(atPath: source.url.appendingPathComponent(".photocarry").path))

    let jpg = try #require(page.first { !$0.isVideo })
    #expect(await Thumbnails.shared.image(jpg, in: catalog) == nil)
    #expect(try await catalog.preparePreview(jpg.relativePath).standardizedFileURL == original.resolvingSymlinksInPath().standardizedFileURL)
    #expect(await Thumbnails.shared.image(jpg, in: catalog, openedByUser: true) != nil)
    #expect(await Thumbnails.shared.image(jpg, in: catalog) != nil)

    let again = try Catalog(root: source.url, access: .existing, source: .iCloudDrive, cacheDirectory: indexes.url)
    #expect(again.info.libraryId == catalog.info.libraryId)
    #expect(try again.startupWork() == .none)
    #expect(try again.asset(id: cloudMovie.id)?.favorite == true)
    try again.scan(rebuild: true)
    #expect(try source.inventory() == before)
    #expect(try Data(contentsOf: stub) == Data("provider record".utf8))
    // A provider may expose its downloaded file before removing the corresponding legacy placeholder.
    try source.put("旅行/远处.mov", Data([1, 2, 3]))
    try again.scan()
    #expect(try again.asset(id: cloudMovie.id)?.size == 3)
    #expect(try again.asset(id: cloudMovie.id)?.favorite == true)
    #expect(try again.count(Selection()) == 2)
}

@Test func sameNameCloudFoldersUseSeparateIndexes() throws {
    let f = try Fixture(), cache = try Fixture()
    defer { f.remove(); cache.remove() }
    try f.put("A/相册/1.jpg")
    try f.put("B/相册/2.jpg")
    let a = try Catalog(root: f.url.appendingPathComponent("A/相册"), source: .iCloudDrive, cacheDirectory: cache.url)
    let b = try Catalog(root: f.url.appendingPathComponent("B/相册"), source: .iCloudDrive, cacheDirectory: cache.url)
    #expect(a.info.libraryId != b.info.libraryId)
    try a.scan()
    try b.scan()
    #expect(try a.page().map(\.name) == ["1.jpg"])
    #expect(try b.page().map(\.name) == ["2.jpg"])
    let id = try #require(a.page().first?.id)
    try a.mark(id, .pending)
    #expect(try b.pendingTotals().count == 0)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["PHOTOCARRY_BENCHMARK"] == "1"))
func cloudFolderListingBenchmark() throws {
    let source = try Fixture(), cache = try Fixture()
    defer { source.remove(); cache.remove() }
    for i in 0..<4000 { try source.put("批次/." + String(i) + ".jpg.icloud", Data()) }
    let catalog = try Catalog(root: source.url, source: .iCloudDrive, cacheDirectory: cache.url)
    let clock = ContinuousClock()
    let first = try clock.measure { try catalog.scan() }
    let reopen = try clock.measure {
        let again = try Catalog(root: source.url, access: .existing, source: .iCloudDrive, cacheDirectory: cache.url)
        #expect(try again.startupWork() == .none)
        #expect(try again.page().count == 120)
    }
    #expect(try catalog.count(Selection()) == 4000)
    #expect(try catalog.db.run("SELECT count(*) FROM file_probe")[0][0].integer == 0)
    print("CLOUD_BENCH placeholders=4000 inventory=\(first) reopen_and_120=\(reopen)")
}
