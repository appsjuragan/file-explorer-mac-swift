import CoreServices
import Foundation

/// One running FSEvents stream over a folder tree. Stops when released.
final class FileEventStream {
    typealias Handler = (_ paths: [String], _ flags: [FSEventStreamEventFlags]) -> Void

    /// Set when FSEvents lost track of single changes, so everything below the path is suspect.
    static let rescanFlags = FSEventStreamEventFlags(
        kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped)
    static let rootChangedFlag = FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged)

    /// Owned by the stream, so a callback in flight never outlives what it points to.
    private final class HandlerBox {
        let handle: Handler
        init(_ handle: @escaping Handler) { self.handle = handle }
    }

    private let stream: FSEventStreamRef

    /// `handler` runs on `queue`. At most eight paths can be excluded (an FSEvents limit).
    init?(path: String, latency: TimeInterval, flags: Int, queue: DispatchQueue,
          excluding excludedPaths: [String] = [], handler: @escaping Handler) {
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passRetained(HandlerBox(handler)).toOpaque(),
            retain: nil,
            release: { info in
                if let info { Unmanaged<HandlerBox>.fromOpaque(info).release() }
            },
            copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, clientInfo, numEvents, eventPaths, eventFlags, _ in
            guard let clientInfo else { return }
            // kFSEventStreamCreateFlagUseCFTypes: eventPaths is a CFArray of CFString.
            let paths = unsafeBitCast(eventPaths, to: NSArray.self) as? [String] ?? []
            let flags = Array(UnsafeBufferPointer(start: eventFlags, count: numEvents))
            Unmanaged<HandlerBox>.fromOpaque(clientInfo).takeUnretainedValue().handle(paths, flags)
        }
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            [path] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot | flags)
        ) else { return nil }
        self.stream = stream
        if !excludedPaths.isEmpty { FSEventStreamSetExclusionPaths(stream, excludedPaths as CFArray) }
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
    }

    deinit {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    /// Delivers changes still held back by `latency`. Never call it on the handler's queue.
    func flush() { FSEventStreamFlushSync(stream) }
}
