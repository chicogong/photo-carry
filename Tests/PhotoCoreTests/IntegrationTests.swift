import AVFoundation
import Foundation
import Testing

@testable import PhotoCore

@Test func scopedRefreshAndRebuildKeepOtherFoldersAndMappings() throws {
    let f = try Fixture()
    defer { f.remove() }
    try f.put("A/一.jpg")
    try f.put("B/二.jpg")
    let c = try Catalog(root: f.url)
    try c.scan()
    let a = try #require(try c.page().first { $0.folder == "A" })
    let b = try #require(try c.page().first { $0.folder == "B" })
    try c.mark(a.id, .favorite)
    try c.mark(b.id, .pending)
    try c.db.run("INSERT INTO memberships VALUES(?,?),(?,?)", [.text("旅行/精选"), .text(a.id), .text("家人"), .text(a.id)])
    try c.db.run(
        "INSERT INTO photos_links VALUES(?,?,?,?,?)",
        [.text(a.id), .text("device1"), .text("local1"), .text("cloud1"), .text(try c.signature(a.id))])
    try f.put("A/三.jpg")
    let before = try f.inventory()
    try c.scan(folders: ["A"])
    #expect(try c.count() == 3)
    #expect(try c.asset(id: b.id)?.missing == false)
    try c.scan(rebuild: true)
    #expect(try c.asset(id: a.id)?.favorite == true)
    #expect(try c.asset(id: b.id)?.review == "pending")
    #expect(Set(try c.albumNames(for: a)) == Set(["旅行/精选", "家人"]))
    let plan = try c.previewImport(folder: "", target: "T7")
    #expect(plan.mapped == 1)
    #expect(plan.skippedPending == 1)
    #expect(Set(try #require(plan.examples.first { $0.id == a.id }).albums) == Set(["T7/旅行/精选", "T7/家人"]))
    #expect(try f.inventory() == before)
}

private var sampleMovie: URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("App/Samples/海岸/海岸短片.mov")
}
@Test func playableVideoAndThumbnail() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let url = try f.put("影片.mov", Data(contentsOf: sampleMovie))
    let before = try f.inventory()
    let c = try Catalog(root: f.url)
    try c.scan()
    var s = Selection()
    s.shelf = .videos
    let video = try #require(try c.page(s).first)
    #expect(video.isVideo)
    let av = AVURLAsset(url: url)
    #expect(try await av.load(.isPlayable))
    #expect(try await av.load(.duration).seconds >= 2.9)
    #expect(await Thumbnails.shared.image(video, in: c) != nil)
    try c.mark(video.id, .pending)
    #expect(try f.inventory() == before)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["PHOTOCARRY_SPARSE_VIDEO"] == "1"))
func largeSparseMovie() async throws {
    let f = try Fixture()
    defer { f.remove() }
    var fs = statfs()
    guard statfs(f.url.path, &fs) == 0 else { throw CarryError("无法识别测试卷。") }
    let fsName = withUnsafeBytes(of: &fs.f_fstypename) {
        String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
    }
    try #require(fsName == "apfs", "请在 APFS 测试目录运行稀疏大文件测试。")
    let url = try f.put("50GiB.mov", Data(contentsOf: sampleMovie))
    let target: UInt64 = 50 * 1024 * 1024 * 1024
    let handle = try FileHandle(forWritingTo: url)
    let end = try handle.seekToEnd()
    var size = (target - end).bigEndian
    var atom = Data([0, 0, 0, 1, 102, 114, 101, 101])
    withUnsafeBytes(of: &size) { atom.append(contentsOf: $0) }
    try handle.write(contentsOf: atom)
    try handle.truncate(atOffset: target)
    try handle.close()
    let c = try Catalog(root: f.url)
    try c.scan()
    let item = try #require(try c.page().first)
    #expect(item.size == Int64(target))
    #expect(try await AVURLAsset(url: url).load(.isPlayable))
    #expect(await Thumbnails.shared.image(item, in: c) != nil)
    print("SPARSE_VIDEO PASS 50 GiB logical size, H.264 metadata and actual poster decode")
}
