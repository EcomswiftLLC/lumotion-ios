import XCTest

/// Equality after a trip through JSON. iOS 16's JSON reader can be off in the last digit of a decimal
/// (0.07000000000000003 comes back as 0.07), so there numbers are compared within a hair; elsewhere exactly.
func assertSameAfterJSON<T: Encodable & Equatable>(_ result: T, _ expected: T, _ message: String = "",
                                                   file: StaticString = #filePath, line: UInt = #line) throws {
    if #available(iOS 17.0, *) {
        XCTAssertEqual(result, expected, message, file: file, line: line)
        return
    }
    let a = try JSONSerialization.jsonObject(with: JSONEncoder().encode(result), options: [.fragmentsAllowed])
    let b = try JSONSerialization.jsonObject(with: JSONEncoder().encode(expected), options: [.fragmentsAllowed])
    XCTAssertTrue(sameJSON(a, b), "values differ after the JSON round trip \(message)", file: file, line: line)
}

private func sameJSON(_ x: Any, _ y: Any) -> Bool {
    if let a = x as? [String: Any], let b = y as? [String: Any] {
        return Set(a.keys) == Set(b.keys) && a.allSatisfy { key, value in b[key].map { sameJSON(value, $0) } ?? false }
    }
    if let a = x as? [Any], let b = y as? [Any] {
        return a.count == b.count && zip(a, b).allSatisfy { sameJSON($0, $1) }
    }
    if let a = x as? NSNumber, let b = y as? NSNumber {
        return abs(a.doubleValue - b.doubleValue) <= 1e-9 * max(1, abs(a.doubleValue))
    }
    guard let a = x as? NSObject, let b = y as? NSObject else { return false }
    return a == b
}
