import Foundation

/// Container formats the built-in archive engine can read.
enum ArchiveKind: String, Sendable {
    case zip, tar, tarGz, sevenZip, iso, rar

    /// Plain containers (TAR, ISO) store entries as they are; the others compress them.
    var compressesEntries: Bool {
        switch self {
        case .zip, .tarGz, .sevenZip, .rar: return true
        case .tar, .iso: return false
        }
    }

    var displayName: String {
        switch self {
        case .zip: return "ZIP"
        case .tar: return "TAR"
        case .tarGz: return "TAR.GZ"
        case .sevenZip: return "7Z"
        case .iso: return "ISO"
        case .rar: return "RAR"
        }
    }
}

/// One error type for the whole engine. `code` lets the UI react (ask for a password)
/// without parsing messages; `message` is safe to show and never contains secrets.
struct ArchiveError: LocalizedError, Equatable, Sendable {
    enum Code: Sendable {
        case notAnArchive, corrupt, unsupported, passwordRequired, wrongPassword, limitExceeded, cancelled, io
    }

    let code: Code
    let message: String

    var errorDescription: String? { message }

    static func corrupt(_ detail: String = "") -> ArchiveError {
        ArchiveError(code: .corrupt, message: detail.isEmpty ? "The archive is damaged." : "The archive is damaged (\(detail)).")
    }

    static func unsupported(_ what: String) -> ArchiveError {
        ArchiveError(code: .unsupported, message: "\(what) isn't supported.")
    }

    static func limit(_ what: String) -> ArchiveError {
        ArchiveError(code: .limitExceeded, message: "The archive exceeds a safety limit (\(what)).")
    }

    static func io(_ detail: String) -> ArchiveError { ArchiveError(code: .io, message: detail) }

    static let notAnArchive = ArchiveError(code: .notAnArchive, message: "This file isn't a supported archive.")
    static let passwordRequired = ArchiveError(code: .passwordRequired, message: "This archive is protected by a password.")
    static let wrongPassword = ArchiveError(code: .wrongPassword, message: "The password is incorrect.")
    static let cancelled = ArchiveError(code: .cancelled, message: "Cancelled.")

    /// Garbage produced by a wrong key looks like corruption; say so when a password was involved.
    func asPasswordFailure(ifEncrypted encrypted: Bool) -> ArchiveError {
        guard encrypted, code == .corrupt else { return self }
        return ArchiveError(code: .wrongPassword, message: "The password is incorrect, or the archive is damaged.")
    }
}

/// Hard ceilings that keep a hostile archive from exhausting memory or CPU (OWASP: bound
/// every size read from untrusted input before allocating or looping on it).
enum ArchiveLimits {
    /// Entries kept in memory for one archive.
    static let maxEntries = 2_000_000
    /// Bytes of one path as stored in the archive.
    static let maxPathBytes = 4_096
    /// Metadata block read into memory in one piece (7z header, pax record, RAR header).
    static let maxHeaderBytes = 256 * 1024 * 1024
    /// LZ dictionary / window allocation.
    static let maxDictionaryBytes = 1_024 * 1024 * 1024
    /// One directory of an ISO / UDF image.
    static let maxDirectoryBytes = 64 * 1024 * 1024
    /// Largest key-stretching work factor accepted (2^24 rounds).
    static let maxKeyDerivationLog2 = 24
    /// Bytes of a symbolic-link target.
    static let maxLinkTargetBytes = 4_096
    /// Nesting of folders inside an image.
    static let maxDirectoryDepth = 64
}

/// A file or folder stored in an archive.
struct ArchiveEntry: Sendable {
    /// Path as stored: "/"-separated, relative. Sanitised later by `ArchiveIndex`.
    let path: String
    let isDirectory: Bool
    /// Uncompressed size in bytes.
    let size: Int64
    /// Seconds since 1970, or 0 when the archive doesn't record one.
    let modified: TimeInterval
    let isEncrypted: Bool
    let isSymbolicLink: Bool
    /// POSIX permission bits (0 when unknown). Only the execute bit is honoured on extraction.
    let permissions: UInt16
}

/// Receives the content of extracted entries. Calls arrive in the order
/// `begin` → `write`* → `end` for each accepted entry, on the extracting thread.
protocol ArchiveEntryConsumer: AnyObject {
    /// Return false to skip the entry's content.
    func begin(entryIndex: Int, entry: ArchiveEntry) throws -> Bool
    func write(_ bytes: UnsafePointer<UInt8>, count: Int) throws
    func end(entryIndex: Int, entry: ArchiveEntry) throws
    /// Polled between chunks; return true to stop.
    var isCancelled: Bool { get }
}

/// A parsed archive. Immutable after `init`, so listings and extractions may overlap.
protocol ArchiveReader: AnyObject {
    var kind: ArchiveKind { get }
    var entries: [ArchiveEntry] { get }
    /// Streams the wanted entries to `consumer` in the cheapest order for the format.
    func extract(_ wanted: Set<Int>, password: String?, consumer: ArchiveEntryConsumer) throws
}

/// Pull-based byte stream. Decoders are chained as sources so data flows in fixed-size
/// buffers and nothing larger than a decoder's own window is ever held in memory.
protocol ByteSource: AnyObject {
    /// Reads up to `count` bytes; returns 0 only at the end of the stream.
    func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int
    /// Discards `count` bytes. Seekable sources override this with an O(1) jump.
    func skip(_ count: Int64) throws
}

extension ByteSource {
    func skip(_ count: Int64) throws {
        try ByteSourceTools.discard(from: self, count: count)
    }

    /// Fills `buffer` completely or throws: a short stream means a damaged archive.
    func readExactly(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws {
        var done = 0
        while done < count {
            let got = try read(into: buffer + done, count: count - done)
            if got <= 0 { throw ArchiveError.corrupt("unexpected end of data") }
            done += got
        }
    }

    /// Reads until the buffer is full or the stream ends; returns the byte count.
    func readUpTo(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        var done = 0
        while done < count {
            let got = try read(into: buffer + done, count: count - done)
            if got <= 0 { break }
            done += got
        }
        return done
    }

    func readBytes(_ count: Int) throws -> [UInt8] {
        guard count >= 0, count <= ArchiveLimits.maxHeaderBytes else { throw ArchiveError.limit("block size") }
        var bytes = [UInt8](repeating: 0, count: count)
        if count > 0 {
            try bytes.withUnsafeMutableBufferPointer { try readExactly(into: $0.baseAddress!, count: count) }
        }
        return bytes
    }
}

enum ByteSourceTools {
    static let chunkSize = 128 * 1024

    static func discard(from source: ByteSource, count: Int64) throws {
        guard count > 0 else { return }
        let scratch = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer { scratch.deallocate() }
        var left = count
        while left > 0 {
            let want = Int(min(Int64(chunkSize), left))
            let got = try source.read(into: scratch, count: want)
            if got <= 0 { throw ArchiveError.corrupt("unexpected end of data") }
            left -= Int64(got)
        }
    }

    /// Copies exactly `size` bytes from `source` to `consumer`, checking CRC-32 when given.
    static func pump(_ source: ByteSource, size: Int64, expectedCRC: UInt32?, to consumer: ArchiveEntryConsumer) throws {
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer { buffer.deallocate() }
        var left = size
        var crc: UInt32 = 0
        while left > 0 {
            if consumer.isCancelled { throw ArchiveError.cancelled }
            let want = Int(min(Int64(chunkSize), left))
            let got = try source.read(into: buffer, count: want)
            if got <= 0 { throw ArchiveError.corrupt("unexpected end of data") }
            if expectedCRC != nil { crc = Checksum.crc32(crc, buffer, got) }
            try consumer.write(buffer, count: got)
            left -= Int64(got)
        }
        if let expectedCRC, expectedCRC != crc { throw ArchiveError.corrupt("checksum mismatch") }
    }
}

/// In-memory source, used for small inline payloads (link targets, UDF embedded files).
final class MemorySource: ByteSource {
    private let bytes: [UInt8]
    private var position = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        let take = min(count, bytes.count - position)
        guard take > 0 else { return 0 }
        bytes.withUnsafeBufferPointer { src in
            buffer.update(from: src.baseAddress! + position, count: take)
        }
        position += take
        return take
    }
}

/// Caps a source at `limit` bytes.
final class LimitedSource: ByteSource {
    private let upstream: ByteSource
    private var remaining: Int64

    init(_ upstream: ByteSource, limit: Int64) {
        self.upstream = upstream
        self.remaining = max(0, limit)
    }

    func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        let want = Int(min(Int64(count), remaining))
        guard want > 0 else { return 0 }
        let got = try upstream.read(into: buffer, count: want)
        remaining -= Int64(got)
        return got
    }
}

/// Several sources read one after another (multi-extent files in disc images).
final class ConcatenatedSource: ByteSource {
    private var sources: [ByteSource]
    private var index = 0

    init(_ sources: [ByteSource]) { self.sources = sources }

    func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        while index < sources.count {
            let got = try sources[index].read(into: buffer, count: count)
            if got > 0 { return got }
            index += 1
        }
        return 0
    }
}

/// A run of zero bytes (unrecorded extents in UDF images).
final class ZeroSource: ByteSource {
    private var remaining: Int64

    init(length: Int64) { remaining = max(0, length) }

    func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        let take = Int(min(Int64(count), remaining))
        guard take > 0 else { return 0 }
        buffer.update(repeating: 0, count: take)
        remaining -= Int64(take)
        return take
    }
}
