import XCTest
@testable import FileExplorer

final class HexSearchTests: XCTestCase {
    func testHexSearchWithSeparatorsAndPrefix() {
        let data = Data([0x4D, 0x5A, 0x90, 0x00, 0x4D, 0x5A])
        let result = HexSearch.findMatches(in: data, query: "0x4d 5A", mode: .hex)
        XCTAssertEqual(result, .success([HexMatch(offset: 0, length: 2), HexMatch(offset: 4, length: 2)]))
    }

    func testHexSearchRejectsOddLength() {
        let data = Data([0xAA, 0xBB])
        let result = HexSearch.findMatches(in: data, query: "AAB", mode: .hex)
        if case .failure = result {
            // expected
        } else {
            XCTFail("Expected invalidHex error for odd-length input")
        }
    }

    func testByStringCaseInsensitiveAndSensitive() {
        let data = Data("Hello world hello HELLO".utf8)

        let insensitive = HexSearch.findMatches(in: data, query: "hello", mode: .byString, caseSensitive: false)
        XCTAssertEqual(insensitive, .success([
            HexMatch(offset: 0, length: 5),
            HexMatch(offset: 12, length: 5),
            HexMatch(offset: 18, length: 5)
        ]))

        let sensitive = HexSearch.findMatches(in: data, query: "hello", mode: .byString, caseSensitive: true)
        XCTAssertEqual(sensitive, .success([HexMatch(offset: 12, length: 5)]))
    }

    func testRegexSearchWithByteOffsetPreservation() {
        var data = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A])
        data.append(Data("abc123def45".utf8))

        let pngResult = HexSearch.findMatches(in: data, query: "\\x89PNG", mode: .regex, caseSensitive: true)
        XCTAssertEqual(pngResult, .success([HexMatch(offset: 0, length: 4)]))

        let digitsResult = HexSearch.findMatches(in: data, query: "\\d+", mode: .regex)
        XCTAssertEqual(digitsResult, .success([
            HexMatch(offset: 9, length: 3),
            HexMatch(offset: 15, length: 2)
        ]))
    }

    func testValueSearchLittleAndBigEndian() {
        let data = Data([0x00, 0x04, 0x00, 0x00, 0x00, 0x00, 0x04, 0x00]) // 1024 in LE at 0, BE at 4

        let leResult = HexSearch.findMatches(in: data, query: "1024", mode: .value, valueType: .uint32, endianness: .little)
        XCTAssertEqual(leResult, .success([HexMatch(offset: 0, length: 4)]))

        let beResult = HexSearch.findMatches(in: data, query: "0x400", mode: .value, valueType: .uint32, endianness: .big)
        XCTAssertEqual(beResult, .success([HexMatch(offset: 4, length: 4)]))
    }

    func testValueSearchFloat32() {
        let value: Float = 1.5
        var bits = value.bitPattern.littleEndian
        let data = Data([0x01, 0x02]) + withUnsafeBytes(of: &bits) { Data($0) }

        let result = HexSearch.findMatches(in: data, query: "1.5", mode: .value, valueType: .float32, endianness: .little)
        XCTAssertEqual(result, .success([HexMatch(offset: 2, length: 4)]))
    }
}
