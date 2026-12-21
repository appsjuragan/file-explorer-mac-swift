import Foundation

enum HexSearchMode: String, CaseIterable, Identifiable {
    case hex = "HEX"
    case byString = "Bystring"
    case regex = "Regex"
    case value = "Value"

    var id: String { rawValue }

    var placeholder: String {
        switch self {
        case .hex: return "e.g. 4D 5A 90 00"
        case .byString: return "Search text..."
        case .regex: return "e.g. \\x89PNG|foo\\d+"
        case .value: return "e.g. 1024 or 0x400"
        }
    }
}

enum HexValueType: String, CaseIterable, Identifiable {
    case uint8 = "UInt8"
    case int8 = "Int8"
    case uint16 = "UInt16"
    case int16 = "Int16"
    case uint32 = "UInt32"
    case int32 = "Int32"
    case uint64 = "UInt64"
    case int64 = "Int64"
    case float32 = "Float32"
    case float64 = "Float64"

    var id: String { rawValue }
}

enum HexEndianness: String, CaseIterable, Identifiable {
    case little = "LE"
    case big = "BE"

    var id: String { rawValue }
}

struct HexMatch: Equatable, Hashable {
    let offset: Int
    let length: Int

    var endOffset: Int { offset + length }
}

enum HexSearchError: LocalizedError, Equatable {
    case invalidHex(String)
    case invalidRegex(String)
    case invalidValue(String)

    var errorDescription: String? {
        switch self {
        case .invalidHex(let msg), .invalidRegex(let msg), .invalidValue(let msg):
            return msg
        }
    }
}

enum HexSearch {
    /// Finds all matching byte ranges in `data` for the given query and search mode.
    static func findMatches(
        in data: Data,
        query: String,
        mode: HexSearchMode,
        caseSensitive: Bool = false,
        valueType: HexValueType = .uint32,
        endianness: HexEndianness = .little,
        maxMatches: Int = 5000
    ) -> Result<[HexMatch], HexSearchError> {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !data.isEmpty else {
            return .success([])
        }

        switch mode {
        case .hex:
            return parseHexBytes(query).map { needle in
                findByteSequence(needle, in: data, maxMatches: maxMatches)
            }

        case .byString:
            let needle = Data(query.utf8)
            guard !needle.isEmpty else { return .success([]) }
            if caseSensitive {
                return .success(findByteSequence(needle, in: data, maxMatches: maxMatches))
            } else {
                return .success(findASCIIInsensitive(needle, in: data, maxMatches: maxMatches))
            }

        case .regex:
            return findRegex(pattern: query, in: data, caseSensitive: caseSensitive, maxMatches: maxMatches)

        case .value:
            return encodeValue(trimmed, type: valueType, endianness: endianness).map { needle in
                findByteSequence(needle, in: data, maxMatches: maxMatches)
            }
        }
    }

    // MARK: - HEX parsing

    static func parseHexBytes(_ input: String) -> Result<Data, HexSearchError> {
        // Strip common separators and optional 0x prefixes.
        let cleaned = input
            .replacingOccurrences(of: "0x", with: "", options: .caseInsensitive)
            .filter { !$0.isWhitespace && $0 != "," && $0 != "-" && $0 != ":" }

        guard !cleaned.isEmpty else {
            return .failure(.invalidHex("Enter one or more hex bytes (e.g. 4D 5A)."))
        }
        guard cleaned.count.isMultiple(of: 2) else {
            return .failure(.invalidHex("Hex input must have an even number of digits."))
        }

        var bytes = Data()
        bytes.reserveCapacity(cleaned.count / 2)
        var index = cleaned.startIndex
        while index < cleaned.endIndex {
            let nextIndex = cleaned.index(index, offsetBy: 2)
            let pair = cleaned[index..<nextIndex]
            guard let byte = UInt8(pair, radix: 16) else {
                return .failure(.invalidHex("Invalid hex byte \"\(pair)\"."))
            }
            bytes.append(byte)
            index = nextIndex
        }
        return .success(bytes)
    }

    // MARK: - Value encoding

    static func encodeValue(
        _ input: String,
        type: HexValueType,
        endianness: HexEndianness
    ) -> Result<Data, HexSearchError> {
        func integerBytes<T: FixedWidthInteger>(_ value: T) -> Data {
            var oriented = endianness == .little ? value.littleEndian : value.bigEndian
            return withUnsafeBytes(of: &oriented) { Data($0) }
        }

        func parseInt<T: FixedWidthInteger>(_ s: String) -> T? {
            let lower = s.lowercased()
            if lower.hasPrefix("0x") {
                return T(s.dropFirst(2), radix: 16)
            }
            if lower.hasPrefix("-0x") {
                guard T.isSigned else { return nil }
                return T("-" + s.dropFirst(3), radix: 16)
            }
            return T(s)
        }

        switch type {
        case .uint8:
            guard let v: UInt8 = parseInt(input) else {
                return .failure(.invalidValue("Invalid UInt8 value (0…255)."))
            }
            return .success(integerBytes(v))
        case .int8:
            guard let v: Int8 = parseInt(input) else {
                return .failure(.invalidValue("Invalid Int8 value (-128…127)."))
            }
            return .success(integerBytes(v))
        case .uint16:
            guard let v: UInt16 = parseInt(input) else {
                return .failure(.invalidValue("Invalid UInt16 value."))
            }
            return .success(integerBytes(v))
        case .int16:
            guard let v: Int16 = parseInt(input) else {
                return .failure(.invalidValue("Invalid Int16 value."))
            }
            return .success(integerBytes(v))
        case .uint32:
            guard let v: UInt32 = parseInt(input) else {
                return .failure(.invalidValue("Invalid UInt32 value."))
            }
            return .success(integerBytes(v))
        case .int32:
            guard let v: Int32 = parseInt(input) else {
                return .failure(.invalidValue("Invalid Int32 value."))
            }
            return .success(integerBytes(v))
        case .uint64:
            guard let v: UInt64 = parseInt(input) else {
                return .failure(.invalidValue("Invalid UInt64 value."))
            }
            return .success(integerBytes(v))
        case .int64:
            guard let v: Int64 = parseInt(input) else {
                return .failure(.invalidValue("Invalid Int64 value."))
            }
            return .success(integerBytes(v))
        case .float32:
            guard let v = Float(input) else {
                return .failure(.invalidValue("Invalid Float32 value."))
            }
            return .success(integerBytes(v.bitPattern))
        case .float64:
            guard let v = Double(input) else {
                return .failure(.invalidValue("Invalid Float64 value."))
            }
            return .success(integerBytes(v.bitPattern))
        }
    }

    // MARK: - Search helpers

    private static func findByteSequence(_ needle: Data, in haystack: Data, maxMatches: Int) -> [HexMatch] {
        guard !needle.isEmpty, haystack.count >= needle.count else { return [] }
        var matches: [HexMatch] = []
        var searchStart = haystack.startIndex
        let end = haystack.endIndex
        let baseOffset = haystack.startIndex

        while searchStart < end, matches.count < maxMatches,
              let range = haystack.range(of: needle, in: searchStart..<end) {
            let offset = haystack.distance(from: baseOffset, to: range.lowerBound)
            matches.append(HexMatch(offset: offset, length: needle.count))
            searchStart = range.lowerBound + 1
        }
        return matches
    }

    private static func findASCIIInsensitive(_ needle: Data, in haystack: Data, maxMatches: Int) -> [HexMatch] {
        guard !needle.isEmpty, haystack.count >= needle.count else { return [] }
        let lowerNeedle = needle.map(asciiLower)
        let bytes = [UInt8](haystack)
        let nLen = lowerNeedle.count
        let limit = bytes.count - nLen
        var matches: [HexMatch] = []

        var i = 0
        while i <= limit, matches.count < maxMatches {
            var matched = true
            for j in 0..<nLen {
                if asciiLower(bytes[i + j]) != lowerNeedle[j] {
                    matched = false
                    break
                }
            }
            if matched {
                matches.append(HexMatch(offset: i, length: nLen))
                i += 1
            } else {
                i += 1
            }
        }
        return matches
    }

    private static func asciiLower(_ byte: UInt8) -> UInt8 {
        (byte >= 65 && byte <= 90) ? (byte + 32) : byte
    }

    private static func findRegex(
        pattern: String,
        in data: Data,
        caseSensitive: Bool,
        maxMatches: Int
    ) -> Result<[HexMatch], HexSearchError> {
        var options: NSRegularExpression.Options = []
        if !caseSensitive {
            options.insert(.caseInsensitive)
        }
        let regex: NSRegularExpression
        do {
            regex = try NSRegularExpression(pattern: pattern, options: options)
        } catch {
            return .failure(.invalidRegex(error.localizedDescription))
        }

        // ISO-8859-1 maps every single byte 0x00...0xFF to UTF-16 code unit 0x0000...0x00FF 1:1.
        guard let text = String(data: data, encoding: .isoLatin1) else {
            return .success([])
        }
        let fullRange = NSRange(location: 0, length: data.count)
        var matches: [HexMatch] = []
        regex.enumerateMatches(in: text, options: [], range: fullRange) { result, _, stop in
            guard let result, result.range.length > 0 else { return }
            matches.append(HexMatch(offset: result.range.location, length: result.range.length))
            if matches.count >= maxMatches {
                stop.pointee = true
            }
        }
        return .success(matches)
    }
}
