import XCTest
import PhotoCarry

final class FolderAccessTests: XCTestCase {
    func testCloudInventoryAndPortableReopen() async throws {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let cloudFolder = scratch.appendingPathComponent("云盘", isDirectory: true)
        let drive = scratch.appendingPathComponent("移动硬盘", isDirectory: true)
        let cache = scratch.appendingPathComponent("本机索引", isDirectory: true)
        for dir in [cloudFolder, drive] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        defer { try? fm.removeItem(at: scratch) }
        let sample = try XCTUnwrap(Bundle.main.resourceURL).appendingPathComponent("Samples/山野/山脊晨光.jpg")
        try fm.copyItem(at: sample, to: cloudFolder.appendingPathComponent("本地照片.jpg"))
        for i in 0..<1000 { try Data().write(to: cloudFolder.appendingPathComponent(".视频-\(i).mov.icloud")) }
        let clock = ContinuousClock()
        let cat = try Catalog(root: cloudFolder, source: .iCloudDrive, cacheDirectory: cache)
        let scan = try clock.measure { try cat.scan() }
        XCTAssertEqual(try cat.count(Selection()), 1001)
        let firstPage = try cat.page()
        XCTAssertEqual(firstPage.count, 120)
        let cloudItem = try XCTUnwrap(firstPage.first { $0.isVideo })
        let thumbnail = await Thumbnails.shared.image(cloudItem, in: cat)
        XCTAssertNil(thumbnail)
        try cat.mark(cloudItem.id, .favorite)
        let localURL = try await cat.preparePreview("本地照片.jpg")
        XCTAssertEqual(try Data(contentsOf: localURL), try Data(contentsOf: sample))
        let reopen = try clock.measure {
            let again = try Catalog(root: cloudFolder, access: .existing, source: .iCloudDrive, cacheDirectory: cache)
            XCTAssertEqual(try again.asset(id: cloudItem.id)?.favorite, true)
            XCTAssertEqual(try again.page().count, 120)
            XCTAssertEqual(try again.startupWork(), .none)
        }
        XCTAssertFalse(fm.fileExists(atPath: cloudFolder.appendingPathComponent(".photocarry").path))
        print("IPHONE_SIM_CLOUD items=1001 scan=\(scan) reopen_favorite_and_120=\(reopen)")

        try fm.copyItem(at: sample, to: drive.appendingPathComponent("共用照片.jpg"))
        let portable = try Catalog.openSelected(drive)
        try portable.scan()
        let fromDisk = try XCTUnwrap(portable.page().first)
        try portable.mark(fromDisk.id, .favorite)
        let again = try Catalog.openSelected(drive, access: .existingReadOnly)
        XCTAssertEqual(again.info.libraryId, portable.info.libraryId)
        XCTAssertEqual(try again.asset(id: fromDisk.id)?.favorite, true)
        XCTAssertEqual(try again.startupWork(), .none)
    }
}
