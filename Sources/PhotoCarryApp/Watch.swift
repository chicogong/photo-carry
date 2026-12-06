import Foundation

#if os(macOS)
    import CoreServices
    #if canImport(PhotoCore)
        import PhotoCore
    #endif
    private final class WatchListener {
        let root: String
        let libraryID: UUID
        let changed: ([String]?) -> Void
        var delayed: DispatchWorkItem?
        var pending = Set<String>()
        var rescanAll = false
        let queue = DispatchQueue(label: "PhotoCarry file changes", qos: .utility)
        init(root: String, libraryID: UUID, changed: @escaping ([String]?) -> Void) {
            self.libraryID = libraryID
            self.root = Self.normalized(root)
            self.changed = changed
        }
        // FSEvents may spell Darwin's /var and /tmp aliases with their /private prefix.
        static func normalized(_ path: String) -> String {
            let clean = "/" + path.split(separator: "/").joined(separator: "/")
            if clean.hasPrefix("/private/var/") || clean.hasPrefix("/private/tmp/") {
                return String(clean.dropFirst(8))
            }
            return clean
        }
        func signal(_ paths: Set<String>, rescan: Bool) {
            rescanAll = rescanAll || rescan
            pending.formUnion(paths)
            delayed?.cancel()
            let task = DispatchWorkItem { [weak self] in
                guard let self else { return }
                let batch = Array(self.pending)
                self.pending.removeAll()
                let full = self.rescanAll
                self.rescanAll = false
                self.changed(full ? nil : batch)
            }
            delayed = task
            queue.asyncAfter(deadline: .now() + 1.2, execute: task)
        }
    }
    final class VolumeWatch: @unchecked Sendable {
        private var stream: FSEventStreamRef?
        private let listener: WatchListener
        init?(url: URL, libraryID: UUID, changed: @escaping ([String]?) -> Void) {
            listener = WatchListener(root: url.path, libraryID: libraryID, changed: changed)
            var context = FSEventStreamContext(
                version: 0, info: Unmanaged.passUnretained(listener).toOpaque(),
                retain: { ptr in
                    guard let ptr else { return nil }
                    _ = Unmanaged<WatchListener>.fromOpaque(ptr).retain()
                    return ptr
                }, release: { ptr in if let ptr { Unmanaged<WatchListener>.fromOpaque(ptr).release() } },
                copyDescription: nil)
            let callback: FSEventStreamCallback = { _, ptr, count, raw, flags, _ in
                guard let ptr else { return }
                let paths = unsafeBitCast(raw, to: NSArray.self) as? [String] ?? []
                let lost =
                    kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged
                    | kFSEventStreamEventFlagUnmount
                let state = Unmanaged<WatchListener>.fromOpaque(ptr).takeUnretainedValue()
                var parents = Set<String>()
                var rescan = false
                for i in 0..<count {
                    if flags[i] & UInt32(lost) != 0 {
                        rescan = true
                        break
                    }
                    guard paths.indices.contains(i) else { continue }
                    let path = WatchListener.normalized(paths[i])
                    if path == state.root {
                        parents.insert("")
                        continue
                    }
                    guard path.hasPrefix(state.root + "/") else {
                        rescan = true
                        continue
                    }
                    let relative = String(path.dropFirst(state.root.count + 1))
                    let components = relative.split(separator: "/")
                    if components.contains(where: { $0.hasPrefix(".") || Disk.isPackage(String($0)) }) { continue }
                    if let first = components.first, first.hasPrefix("PhotoCarry 整理"),
                        Catalog.isReviewDirectory(URL(fileURLWithPath: state.root).appendingPathComponent(String(first)), libraryID: state.libraryID) { continue }
                    parents.insert((relative as NSString).deletingLastPathComponent)
                    let isDirectory = flags[i] & UInt32(kFSEventStreamEventFlagItemIsDir) != 0
                    let removed =
                        flags[i] & UInt32(kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemRenamed) != 0
                    if isDirectory && !removed { parents.insert(relative) }

                }
                if rescan || !parents.isEmpty { state.signal(parents, rescan: rescan) }
            }
            let flags = UInt32(
                kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents
                    | kFSEventStreamCreateFlagNoDefer)
            stream = FSEventStreamCreate(
                nil, callback, &context, [url.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                0.7, flags)
            guard let stream else { return nil }
            FSEventStreamSetDispatchQueue(stream, listener.queue)
            guard FSEventStreamStart(stream) else { return nil }
        }
        deinit {
            let state = listener
            let stream = stream
            DispatchQueue.global(qos: .utility).async {
                if let stream { FSEventStreamStop(stream); FSEventStreamInvalidate(stream) }
                state.queue.async { state.delayed?.cancel() }
            }
        }
    }
#endif
