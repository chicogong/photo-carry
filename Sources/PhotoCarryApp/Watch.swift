import Foundation

#if os(macOS)
    import CoreServices
    private final class WatchListener {
        let root: String
        let changed: ([String]) -> Void
        var delayed: DispatchWorkItem?
        var pending = Set<String>()
        let queue = DispatchQueue(label: "PhotoCarry file changes", qos: .utility)
        init(root: String, changed: @escaping ([String]) -> Void) {
            self.root = root
            self.changed = changed
        }
        func signal(_ paths: Set<String>) {
            pending.formUnion(paths)
            delayed?.cancel()
            let task = DispatchWorkItem { [weak self] in
                guard let self else { return }
                let batch = Array(self.pending)
                self.pending.removeAll()
                self.changed(batch.contains("") ? [] : batch)
            }
            delayed = task
            queue.asyncAfter(deadline: .now() + 1.2, execute: task)
        }
    }
    final class VolumeWatch {
        private var stream: FSEventStreamRef?
        private let listener: WatchListener
        init?(url: URL, changed: @escaping ([String]) -> Void) {
            listener = WatchListener(root: url.path, changed: changed)
            var context = FSEventStreamContext(
                version: 0, info: Unmanaged.passUnretained(listener).toOpaque(),
                retain: { ptr in
                    guard let ptr else { return nil }
                    _ = Unmanaged<WatchListener>.fromOpaque(ptr).retain()
                    return ptr
                },
                release: { ptr in if let ptr { Unmanaged<WatchListener>.fromOpaque(ptr).release() } },
                copyDescription: nil)
            let callback: FSEventStreamCallback = { _, ptr, count, raw, flags, _ in
                guard let ptr else { return }
                let paths = unsafeBitCast(raw, to: NSArray.self) as? [String] ?? []
                let lost =
                    kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged
                    | kFSEventStreamEventFlagUnmount
                let state = Unmanaged<WatchListener>.fromOpaque(ptr).takeUnretainedValue()
                var parents = Set<String>()
                for i in 0..<count {
                    if flags[i] & UInt32(lost) != 0 {
                        parents.insert("")
                        break
                    }
                    guard paths.indices.contains(i) else { continue }
                    let path = paths[i]
                    if path.split(separator: "/").contains(where: { $0 == ".photocarry" }) { continue }
                    let parent = (path as NSString).deletingLastPathComponent
                    parents.insert(
                        parent.hasPrefix(state.root + "/") ? String(parent.dropFirst(state.root.count + 1)) : "")
                }
                if !parents.isEmpty { state.signal(parents) }
            }
            let flags = UInt32(
                kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents
                    | kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagNoDefer)
            stream = FSEventStreamCreate(
                nil, callback, &context, [url.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                0.7, flags)
            guard let stream else { return nil }
            FSEventStreamSetDispatchQueue(stream, listener.queue)
            guard FSEventStreamStart(stream) else { return nil }
        }
        deinit {
            if let stream {
                FSEventStreamStop(stream)
                FSEventStreamInvalidate(stream)
                FSEventStreamRelease(stream)
            }
            let state = listener
            state.queue.async { state.delayed?.cancel() }
        }
    }
#endif
