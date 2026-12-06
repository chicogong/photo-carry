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
    private let memory = NSCache<NSString, CGImage>()
    private init() { memory.totalCostLimit = 96 * 1024 * 1024 }

    public func image(_ asset: Asset, in catalog: Catalog, pixels: Int = 384) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let key = "\(catalog.info.libraryId)-\(asset.id)-\(asset.modified.bitPattern)-\(asset.size)-\(pixels)"
        if let hit = memory.object(forKey: key as NSString) { return hit }
        let gate = DecodeGate()
        return await withTaskCancellationHandler(
            operation: {
                await withCheckedContinuation { continuation in
                    let operation = BlockOperation()
                    operation.addExecutionBlock { [weak operation] in
                        guard operation?.isCancelled == false else { return }
                        let img: CGImage? = autoreleasepool {
                            let cache = pixels <= 512 ? self.cacheURL(asset, catalog, pixels: pixels) : nil
                            if let url = cache, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                                let image = CGImageSourceCreateImageAtIndex(
                                    source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
                            {
                                return image
                            }
                            guard let original = try? catalog.sourceURL(asset.relativePath), !asset.missing,
                                operation?.isCancelled == false
                            else { return nil }
                            let decoded: CGImage? = try? coordinatedRead(original) { url in
                                if asset.isVideo {
                                    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                                    generator.appliesPreferredTrackTransform = true
                                    generator.maximumSize = CGSize(width: pixels, height: pixels)
                                    return try? generator.copyCGImage(at: .zero, actualTime: nil)
                                }
                                guard
                                    let source = CGImageSourceCreateWithURL(
                                        url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
                                else { return nil }
                                return CGImageSourceCreateThumbnailAtIndex(
                                    source, 0,
                                    [
                                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: pixels,
                                        kCGImageSourceShouldCacheImmediately: true,
                                    ] as CFDictionary)
                            }
                            if let decoded, let file = cache, !catalog.readOnly, operation?.isCancelled == false {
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
                    self.queue.addOperation(operation)
                }
            }, onCancel: { gate.cancel() })
    }
    private func cacheURL(_ asset: Asset, _ catalog: Catalog, pixels: Int) -> URL? {
        guard UUID(uuidString: asset.id) != nil, !catalog.transient,
            let base = try? catalog.managedDir("thumbnails", create: !catalog.readOnly)
        else { return nil }
        let shard = base.appendingPathComponent(String(asset.id.prefix(2)))
        guard (try? Disk.directory(shard, create: !catalog.readOnly)) != nil else { return nil }
        let file = shard.appendingPathComponent("\(asset.id)-\(asset.modified.bitPattern)-\(asset.size)-\(pixels).jpg")
        guard (try? Disk.regular(file, managed: true)) != nil else { return nil }
        return file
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

func coordinatedRead<T>(_ url: URL, _ action: (URL) throws -> T) throws -> T {
    #if os(iOS)
        var result: Result<T, Error>?
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &error) { newURL in
            result = Result { try action(newURL) }
        }
        if let error { throw error }
        guard let result else { throw CarryError("文件提供方没有返回可读内容。") }
        return try result.get()
    #else
        return try action(url)
    #endif
}
