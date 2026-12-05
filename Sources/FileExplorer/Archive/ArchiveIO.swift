import Foundation

// MARK: - Random-access file

/// Read-only file handle built on `pread`, so several decoders can read different ranges of
/// one archive without sharing a file position and without mapping the file into memory.
final class RandomAccessFile: @unchecked Sendable {
    let path: String
    let size: Int64
    /// Modification time in whole seconds; with `size` it tells a cached index is still valid.
    let modified: TimeInterval
    private let descriptor: Int32

    init(path: String) throws {
        let handle = open(path, O_RDONLY | O_CLOEXEC)
        guard handle >= 0 else {
            let code = errno
            let denied = code == EACCES || code == EPERM
            throw ArchiveError.io(denied ? "You don't have permission to read this archive." : "Couldn't open the archive.")
        }
        var info = stat()
        guard fstat(handle, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            close(handle)
            throw ArchiveError.notAnArchive
        }
        self.path = path
        self.size = Int64(info.st_size)
        self.modified = TimeInterval(info.st_mtimespec.tv_sec)
        self.descriptor = handle
    }

    deinit { close(descriptor) }

    /// Reads up to `count` bytes at `offset`; a short count means the end of the file.
    func read(at offset: Int64, into buffer: UnsafeMutableRawPointer, count: Int) throws -> Int {
        guard offset >= 0, count >= 0 else { throw ArchiveError.corrupt("offset out of range") }
        var done = 0
        while done < count {
            let got = pread(descriptor, buffer + done, count - done, off_t(offset + Int64(done)))
            if got < 0 {
                if errno == EINTR { continue }
                throw ArchiveError.io("Couldn't read the archive.")
            }
            if got == 0 { break }
            done += got
        }
        return done
    }

    /// Exactly `count` bytes at `offset`, or a `corrupt` error when the range leaves the file.
    func bytes(at offset: Int64, count: Int) throws -> [UInt8] {
        guard offset >= 0, count >= 0, count <= ArchiveLimits.maxHeaderBytes,
              offset <= size, Int64(count) <= size - offset else {
            throw ArchiveError.corrupt("data lies outside the file")
        }
        var result = [UInt8](repeating: 0, count: count)
        guard count > 0 else { return result }
        let got = try result.withUnsafeMutableBytes { try read(at: offset, into: $0.baseAddress!, count: count) }
        guard got == count else { throw ArchiveError.corrupt("unexpected end of file") }
        return result
    }
}

/// A byte range of the archive file as a stream.
final class FileRangeSource: ByteSource {
    private let file: RandomAccessFile
    private var offset: Int64
    private var remaining: Int64

    init(file: RandomAccessFile, offset: Int64, length: Int64) throws {
        guard offset >= 0, length >= 0, offset <= file.size, length <= file.size - offset else {
            throw ArchiveError.corrupt("data lies outside the file")
        }
        self.file = file
        self.offset = offset
        self.remaining = length
    }

    func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        let want = Int(min(Int64(count), remaining))
        guard want > 0 else { return 0 }
        let got = try file.read(at: offset, into: UnsafeMutableRawPointer(buffer), count: want)
        guard got > 0 else { throw ArchiveError.corrupt("unexpected end of file") }
        offset += Int64(got)
        remaining -= Int64(got)
        return got
    }

    func skip(_ count: Int64) throws {
        guard count >= 0, count <= remaining else { throw ArchiveError.corrupt("unexpected end of data") }
        offset += count
        remaining -= count
    }
}

// MARK: - Buffered reader

/// Small look-ahead buffer over a source with little-endian field readers. Used to walk
/// headers (ZIP central directory, TAR, RAR) sequentially without loading them whole.
final class BufferedReader: ByteSource {
    private let source: ByteSource
    private let storage: UnsafeMutablePointer<UInt8>
    private let capacity: Int
    private var start = 0
    private var end = 0
    private var sourceEnded = false
    /// Bytes consumed from the stream so far.
    private(set) var offset: Int64 = 0

    init(_ source: ByteSource, capacity: Int = 64 * 1024) {
        self.source = source
        self.capacity = max(capacity, 1_024)
        self.storage = UnsafeMutablePointer<UInt8>.allocate(capacity: max(capacity, 1_024))
    }

    deinit { storage.deallocate() }

    private var buffered: Int { end - start }

    /// Makes at least `count` bytes available; false when the stream ends first.
    private func fill(_ count: Int) throws -> Bool {
        if buffered >= count { return true }
        guard count <= capacity else { throw ArchiveError.limit("header field size") }
        if start > 0 {
            if buffered > 0 { storage.update(from: storage + start, count: buffered) }
            end = buffered
            start = 0
        }
        while buffered < count && !sourceEnded {
            let got = try source.read(into: storage + end, count: capacity - end)
            if got <= 0 { sourceEnded = true } else { end += got }
        }
        return buffered >= count
    }

    /// True when no byte is left.
    func isAtEnd() throws -> Bool { try !fill(1) }

    func readByte() throws -> UInt8 {
        guard try fill(1) else { throw ArchiveError.corrupt("unexpected end of data") }
        let value = storage[start]
        start += 1
        offset += 1
        return value
    }

    func readUInt16() throws -> UInt16 {
        guard try fill(2) else { throw ArchiveError.corrupt("unexpected end of data") }
        let value = UInt16(storage[start]) | (UInt16(storage[start + 1]) << 8)
        start += 2
        offset += 2
        return value
    }

    func readUInt32() throws -> UInt32 {
        guard try fill(4) else { throw ArchiveError.corrupt("unexpected end of data") }
        var value: UInt32 = 0
        for index in 0..<4 { value |= UInt32(storage[start + index]) << UInt32(8 * index) }
        start += 4
        offset += 4
        return value
    }

    func readUInt64() throws -> UInt64 {
        guard try fill(8) else { throw ArchiveError.corrupt("unexpected end of data") }
        var value: UInt64 = 0
        for index in 0..<8 { value |= UInt64(storage[start + index]) << UInt64(8 * index) }
        start += 8
        offset += 8
        return value
    }

    func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        guard count > 0 else { return 0 }
        if buffered == 0 {
            if sourceEnded { return 0 }
            // Large reads bypass the buffer entirely.
            if count >= capacity {
                let got = try source.read(into: buffer, count: count)
                if got <= 0 { sourceEnded = true; return 0 }
                offset += Int64(got)
                return got
            }
            guard try fill(1) else { return 0 }
        }
        let take = min(count, buffered)
        buffer.update(from: storage + start, count: take)
        start += take
        offset += Int64(take)
        return take
    }

    func skip(_ count: Int64) throws {
        guard count > 0 else { return }
        let fromBuffer = Int(min(Int64(buffered), count))
        start += fromBuffer
        offset += Int64(fromBuffer)
        let rest = count - Int64(fromBuffer)
        if rest > 0 {
            try source.skip(rest)
            offset += rest
        }
    }
}

// MARK: - Array parser

/// Bounds-checked cursor over a header held in memory. Every overrun throws instead of
/// trapping, so a malformed archive can't crash the app.
struct ByteParser {
    let bytes: [UInt8]
    var position: Int

    init(_ bytes: [UInt8], position: Int = 0) {
        self.bytes = bytes
        self.position = position
    }

    var remaining: Int { bytes.count - position }

    mutating func byte() throws -> UInt8 {
        guard position < bytes.count else { throw ArchiveError.corrupt("header is truncated") }
        let value = bytes[position]
        position += 1
        return value
    }

    mutating func uint16() throws -> UInt16 {
        let value = try Bytes.uint16(bytes, position)
        position += 2
        return value
    }

    mutating func uint32() throws -> UInt32 {
        let value = try Bytes.uint32(bytes, position)
        position += 4
        return value
    }

    mutating func uint64() throws -> UInt64 {
        let value = try Bytes.uint64(bytes, position)
        position += 8
        return value
    }

    mutating func take(_ count: Int) throws -> [UInt8] {
        guard count >= 0, count <= remaining else { throw ArchiveError.corrupt("header is truncated") }
        let slice = Array(bytes[position..<(position + count)])
        position += count
        return slice
    }

    mutating func skip(_ count: Int) throws {
        guard count >= 0, count <= remaining else { throw ArchiveError.corrupt("header is truncated") }
        position += count
    }

    /// Moves to an absolute position inside the buffer.
    mutating func seek(_ target: Int) throws {
        guard target >= 0, target <= bytes.count else { throw ArchiveError.corrupt("header is truncated") }
        position = target
    }
}

/// Checked fixed-width reads at an offset of a byte array.
enum Bytes {
    static func uint16(_ bytes: [UInt8], _ offset: Int) throws -> UInt16 {
        guard offset >= 0, offset + 2 <= bytes.count else { throw ArchiveError.corrupt("header is truncated") }
        return UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    static func uint32(_ bytes: [UInt8], _ offset: Int) throws -> UInt32 {
        guard offset >= 0, offset + 4 <= bytes.count else { throw ArchiveError.corrupt("header is truncated") }
        var value: UInt32 = 0
        for index in 0..<4 { value |= UInt32(bytes[offset + index]) << UInt32(8 * index) }
        return value
    }

    static func uint64(_ bytes: [UInt8], _ offset: Int) throws -> UInt64 {
        guard offset >= 0, offset + 8 <= bytes.count else { throw ArchiveError.corrupt("header is truncated") }
        var value: UInt64 = 0
        for index in 0..<8 { value |= UInt64(bytes[offset + index]) << UInt64(8 * index) }
        return value
    }

    /// A size or offset read from an archive, as a non-negative `Int64`.
    static func int64(_ value: UInt64) throws -> Int64 {
        guard value <= UInt64(Int64.max) else { throw ArchiveError.corrupt("size out of range") }
        return Int64(value)
    }

    /// Adds two non-negative offsets from an archive; overflow means a forged header, not a crash.
    static func sum(_ lhs: Int64, _ rhs: Int64) throws -> Int64 {
        let (value, overflow) = lhs.addingReportingOverflow(rhs)
        guard !overflow, value >= 0 else { throw ArchiveError.corrupt("offset out of range") }
        return value
    }

    /// UTF-8 when valid, otherwise Latin-1 so no name is ever dropped.
    static func text(_ bytes: [UInt8]) -> String {
        if let utf8 = String(bytes: bytes, encoding: .utf8) { return utf8 }
        return String(bytes: bytes, encoding: .isoLatin1) ?? String(decoding: bytes, as: UTF8.self)
    }

    /// Bytes up to (not including) the first NUL.
    static func untilNUL(_ bytes: ArraySlice<UInt8>) -> [UInt8] {
        if let end = bytes.firstIndex(of: 0) { return Array(bytes[bytes.startIndex..<end]) }
        return Array(bytes)
    }
}

// MARK: - Time

enum ArchiveTime {
    /// Seconds since 1970 for a UTC calendar date (proleptic Gregorian, no table lookups).
    static func unix(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int) -> TimeInterval {
        let safeMonth = min(max(month, 1), 12)
        let safeDay = min(max(day, 1), 31)
        let adjustedYear = safeMonth <= 2 ? year - 1 : year
        let era = (adjustedYear >= 0 ? adjustedYear : adjustedYear - 399) / 400
        let yearOfEra = adjustedYear - era * 400
        let dayOfYear = (153 * (safeMonth + (safeMonth > 2 ? -3 : 9)) + 2) / 5 + safeDay - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        let days = era * 146_097 + dayOfEra - 719_468
        let seconds = days * 86_400 + min(max(hour, 0), 23) * 3_600 + min(max(minute, 0), 59) * 60 + min(max(second, 0), 59)
        return TimeInterval(seconds)
    }

    /// MS-DOS date and time words (ZIP, RAR4). They carry local time without a zone,
    /// so the current zone is assumed, as every other unarchiver does.
    static func dos(date: UInt16, time: UInt16) -> TimeInterval {
        guard date != 0 else { return 0 }
        let utc = unix(year: 1980 + Int(date >> 9), month: Int((date >> 5) & 0x0F), day: Int(date & 0x1F),
                       hour: Int(time >> 11), minute: Int((time >> 5) & 0x3F), second: Int(time & 0x1F) * 2)
        let zoneOffset = TimeZone.current.secondsFromGMT(for: Date(timeIntervalSince1970: utc))
        return utc - TimeInterval(zoneOffset)
    }

    /// Latest timestamp accepted from an archive (1 January 3000).
    private static let latest: TimeInterval = 32_503_680_000

    /// Timestamps come from untrusted headers: anything that isn't a finite, plausible
    /// date becomes 0 ("unknown") so it can't upset date math or formatting later.
    static func sanitized(_ value: TimeInterval) -> TimeInterval {
        guard value.isFinite, value > 0, value < latest else { return 0 }
        return value
    }

    /// Windows FILETIME (100 ns ticks since 1601) to seconds since 1970.
    static func windowsFileTime(_ ticks: UInt64) -> TimeInterval {
        guard ticks != 0 else { return 0 }
        return TimeInterval(ticks) / 10_000_000 - 11_644_473_600
    }
}

// MARK: - Path rules

enum ArchivePath {
    /// Splits a stored path into safe components. Returns nil for paths that must never be
    /// materialised — `..` traversal ("zip slip"), NUL bytes, over-long names — and an empty
    /// array for entries that only name the archive root ("." or "./").
    /// A leading "/" or drive prefix is dropped, which turns absolute paths into relative ones.
    static func components(_ raw: String) -> [String]? {
        if raw.utf8.contains(0) { return nil }
        var parts: [String] = []
        for piece in raw.split(separator: "/", omittingEmptySubsequences: true) {
            if piece == "." { continue }
            if piece == ".." { return nil }
            if piece.utf8.count > 255 { return nil }
            parts.append(String(piece))
        }
        if let first = parts.first, first.count == 2, first.hasSuffix(":") { parts.removeFirst() }   // "C:"
        return parts
    }
}
