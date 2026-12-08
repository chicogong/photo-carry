import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

public final class Thumbnails: @unchecked Sendable {
    public static let shared = Thumbnails()
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.name = "PhotoCarry visible media"
        q.maxConcurrentOperationCount = 3
        q.qualityOfService = .userInitiated
        return q
    }()
    private let previewQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "PhotoCarry full preview"
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .userInitiated
        return q
    }()
    // A speculative decode of a large original must not queue ahead of a photo the user opens.
    private let prefetchQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "PhotoCarry neighboring previews"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        return queue
    }()
    private let memory = NSCache<NSString, CGImage>()
    private init() {
        #if os(iOS)
        memory.totalCostLimit = 48 * 1024 * 1024
        #else
        memory.totalCostLimit = 96 * 1024 * 1024
        #endif
    }

    private func key(_ asset: Asset, _ catalog: Catalog, _ pixels: Int) -> String {
        "\(catalog.info.libraryId)-\(asset.id)-\(asset.modified.bitPattern)-\(asset.size)-\(pixels)"
    }
    public func cached(_ asset: Asset, in catalog: Catalog, pixels: Int = 384) -> CGImage? {
        memory.object(forKey: key(asset, catalog, pixels) as NSString)
    }
    public func image(_ asset: Asset, in catalog: Catalog, pixels: Int = 384, openedByUser: Bool = false) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let key = key(asset, catalog, pixels)
        if let hit = memory.object(forKey: key as NSString) { return hit }
        let gate = DecodeGate()
        return await withTaskCancellationHandler(
            operation: {
                await withCheckedContinuation { continuation in
                    let operation = BlockOperation()
                    operation.addExecutionBlock { [weak operation] in
                        guard operation?.isCancelled == false else { return }
                        if let hit = self.memory.object(forKey: key as NSString) {
                            gate.finish(hit)
                            return
                        }
                        let img: CGImage? = autoreleasepool {
                            let cache = pixels <= 512 ? self.cacheURL(asset, catalog, pixels: pixels) : nil
                            if let url = cache, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                                let image = CGImageSourceCreateImageAtIndex(
                                    source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
                            {
                                return image
                            }
                            guard let original = try? catalog.sourceURL(asset.relativePath), !asset.missing,
                                operation?.isCancelled == false, !catalog.source.isCloud || openedByUser || catalog.isDownloaded(original)
                            else { return nil }
                            let decoded: CGImage? = try? coordinatedRead(original) { url in
                                if asset.isVideo {
                                    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                                    generator.appliesPreferredTrackTransform = true
                                    generator.maximumSize = CGSize(width: pixels, height: pixels)
                                    if let first = try? generator.copyCGImage(at: .zero, actualTime: nil) { return first }
                                    return try? generator.copyCGImage(at: CMTime(seconds: 0.5, preferredTimescale: 600), actualTime: nil)
                                }
                                guard
                                    let source = CGImageSourceCreateWithURL(
                                        url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
                                else { return nil }
                                var options: [CFString: Any] = [
                                    kCGImageSourceCreateThumbnailWithTransform: true,
                                    kCGImageSourceThumbnailMaxPixelSize: pixels,
                                    kCGImageSourceShouldCacheImmediately: true,
                                ]
                                if pixels <= 512 {
                                    options[kCGImageSourceCreateThumbnailFromImageIfAbsent] = true
                                    if let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) { return image }
                                    options.removeValue(forKey: kCGImageSourceCreateThumbnailFromImageIfAbsent)
                                }
                                options[kCGImageSourceCreateThumbnailFromImageAlways] = true
                                return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
                            }
                            if let decoded, pixels <= 512, !catalog.readOnly, operation?.isCancelled == false,
                                let file = self.cacheURL(asset, catalog, pixels: pixels, create: true)
                            {
                                let bytes = NSMutableData()
                                if let sink = CGImageDestinationCreateWithData(
                                    bytes, UTType.jpeg.identifier as CFString, 1, nil)
                                {
                                    CGImageDestinationAddImage(
                                        sink, decoded,
                                        [kCGImageDestinationLossyCompressionQuality: 0.78] as CFDictionary)
                                    if CGImageDestinationFinalize(sink) {
                                        try? (bytes as Data).write(to: file, options: .withoutOverwriting)
                                    }
                                }
                            }
                            return decoded
                        }
                        if let img, operation?.isCancelled == false {
                            self.memory.setObject(img, forKey: key as NSString, cost: img.bytesPerRow * img.height)
                        }
                        gate.finish(img)
                    }
                    gate.install(operation, continuation)
                    let target = pixels <= 512 ? self.queue : (openedByUser ? self.previewQueue : self.prefetchQueue)
                    target.addOperation(operation)
                }
            }, onCancel: { gate.cancel() })
    }
    private func cacheURL(_ asset: Asset, _ catalog: Catalog, pixels: Int, create: Bool = false) -> URL? {
        guard !catalog.transient, UUID(uuidString: asset.id) != nil else { return nil }
        do {
            let base: URL
            if create {
                base = try catalog.managedDir("thumbnails")
            } else {
                try Disk.directory(catalog.management)
                base = catalog.management.appendingPathComponent("thumbnails")
                try Disk.directory(base)
            }
            let shard = base.appendingPathComponent(String(asset.id.prefix(2)))
            try Disk.directory(shard, create: create)
            let file = shard.appendingPathComponent(
                "\(asset.id)-\(asset.modified.bitPattern)-\(asset.size)-\(pixels).jpg")
            if let node = try Disk.node(file) {
                guard node.st_mode & S_IFMT == S_IFREG, node.st_nlink == 1 else { return nil }
            } else if !create {
                return nil
            }
            return file
        } catch { return nil }
    }

}
private final class DecodeGate: @unchecked Sendable {
    private let lock = NSLock()
    private var operation: Operation?
    private var waiter: CheckedContinuation<CGImage?, Never>?
    private var cancelled = false
    func install(_ op: Operation, _ w: CheckedContinuation<CGImage?, Never>) {
        lock.lock()
        if cancelled {
            lock.unlock()
            op.cancel()
            w.resume(returning: nil)
            return
        }
        operation = op
        waiter = w
        lock.unlock()
    }
    func finish(_ result: CGImage?) {
        lock.lock()
        let w = waiter
        waiter = nil
        operation = nil
        lock.unlock()
        w?.resume(returning: result)
    }
    func cancel() {
        lock.lock()
        cancelled = true
        let op = operation
        let w = waiter
        waiter = nil
        operation = nil
        lock.unlock()
        op?.cancel()
        w?.resume(returning: nil)
    }
}

extension Catalog {
    // A status lookup never opens a file. Unknown provider status is treated as online-only in the grid.
    func isDownloaded(_ url: URL) -> Bool {
        guard let node = try? Disk.node(url), node.st_mode & S_IFMT == S_IFREG, node.st_flags & UInt32(SF_DATALESS) == 0,
            let status = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus
        else { return false }
        return status == .current || status == .downloaded
    }

    /// Only the current viewer calls this. Cancellation releases a coordinated read waiting on the provider.
    public func preparePreview(_ path: String, assetID: String? = nil) async throws -> URL {
        let coordinator = NSFileCoordinator()
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let url = try self.sourceURL(path)
            let row = try self.reader.run("SELECT id,size,mtime,folder FROM assets WHERE path=? AND missing=0", [.text(path)]).first
            if let assetID, row?.first?.string != assetID { throw CarryError("原件已变化，请刷新图库。") }
            if self.source.isCloud {
                let values = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
                let placeholder = url.deletingLastPathComponent().appendingPathComponent("." + url.lastPathComponent + ".icloud")
                if values?.ubiquitousItemDownloadingStatus == .notDownloaded {
                    try Disk.fm.startDownloadingUbiquitousItem(at: url)
                } else if try Disk.node(url) == nil, try Disk.node(placeholder) != nil {
                    do { try Disk.fm.startDownloadingUbiquitousItem(at: url) }
                    catch { try Disk.fm.startDownloadingUbiquitousItem(at: placeholder) }
                }
                try Task.checkCancellation()
                var outcome: Result<URL, Error>?
                var error: NSError?
                coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &error) { available in
                    outcome = Result {
                        try self.checkPreviewSource(available)
                        let file = try FileHandle(forReadingFrom: available)
                        defer { try? file.close() }
                        guard try file.read(upToCount: 1)?.isEmpty == false else { throw CarryError("原件尚未下载完成。") }
                        if !self.readOnly, let row, let stat = try Disk.node(available),
                            let stamp = FileStamp(url: url, folder: row[3].string, stat: stat) {
                            let metadata = Metadata(stamp, reading: available)
                            try Task.checkCancellation()
                            try self.db.transaction {
                                try self.db.run("""
                                    UPDATE assets SET size=?,mtime=?,inode=?,taken=?,lat=?,lon=?,live=?
                                    WHERE id=? AND path=? AND missing=0 AND size=? AND mtime=?
                                    """, [.int(stamp.size), .real(stamp.mtime), .text(stamp.inode), .real(metadata.date),
                                          metadata.latitude, metadata.longitude, .text(metadata.live),
                                          row[0], .text(path), row[1], row[2]])
                                if try self.db.run("SELECT changes()")[0][0].integer != 0 {
                                    try self.pairLivePhoto(metadata.live, in: stamp.folder)
                                }
                            }
                        }
                        return available
                    }
                }
                if let error { throw error }
                guard let outcome else { throw CarryError("文件提供方暂时无法读取原件，请检查网络后重试。") }
                return try outcome.get()
            }
            try self.checkPreviewSource(url)
            return url
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
            coordinator.cancel()
        }
    }
}

func coordinatedRead<T>(_ url: URL, options: NSFileCoordinator.ReadingOptions = .withoutChanges, _ action: (URL) throws -> T) throws -> T {
    #if os(iOS)
        var result: Result<T, Error>?
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: options, error: &error) { newURL in
            result = Result { try action(newURL) }
        }
        if let error { throw error }
        guard let result else { throw CarryError("文件提供方没有返回可读内容。") }
        return try result.get()
    #else
        return try action(url)
    #endif
}
