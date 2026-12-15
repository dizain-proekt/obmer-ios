import RoomPlan
import XCTest
@testable import DPScanner

/// Подмена съёмки в автотесте: RoomPlan читает придуманный JSON как свой.
final class FakeScanTests: XCTestCase {

    func testRoomPlanReadsFakeScan() throws {
        var bad: [String] = []
        for r in FakeScans.flat {
            var o: Any = FakeScans.json(r), log: [String] = [], done = false
            for _ in 0..<60 {
                do {
                    _ = try JSONDecoder().decode(CapturedRoom.self, from: JSONSerialization.data(withJSONObject: o))
                    done = true
                    break
                } catch let e as DecodingError {
                    log.append("\(e)".prefix(400).description)
                    guard let next = Self.heal(o, e) else { break }
                    o = next
                }
            }
            if !log.isEmpty || !done { bad.append("\(r.name): прочитан \(done)\n" + log.joined(separator: "\n")) }
        }
        for b in bad { print("[точность] скан: " + b.replacingOccurrences(of: "\n", with: "\n[точность] ")) }
        XCTAssertEqual(bad.count, 0, "RoomPlan не принял придуманный скан")
    }

    /// Подставляет недостающее, чтобы за один прогон увидеть всё, чего не хватает.
    private static func heal(_ o: Any, _ e: DecodingError) -> Any? {
        switch e {
        case .keyNotFound(let k, let c):
            var v: Any = 0
            if k.stringValue.lowercased().contains("transform") { v = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1] as [Double] }
            if k.stringValue == "coreModel" { v = "" }
            return put(o, c.codingPath, k, v)
        case .typeMismatch(let t, let c), .valueNotFound(let t, let c):
            guard let last = c.codingPath.last else { return nil }
            let name = "\(t)"
            var v: Any = 0
            if name.contains("Bool") { v = false }
            if name.contains("String") { v = "" }
            if name.contains("Array") || name.contains("Unkeyed") { v = [Any]() }
            if name.contains("Dictionary") || name.contains("Keyed") { v = [String: Any]() }
            return put(o, Array(c.codingPath.dropLast()), last, v)
        default: return nil
        }
    }

    private static func put(_ o: Any, _ path: [CodingKey], _ key: CodingKey, _ v: Any) -> Any? {
        guard let f = path.first else {
            if var d = o as? [String: Any] { d[key.stringValue] = v; return d }
            if var a = o as? [Any], let i = key.intValue, i < a.count { a[i] = v; return a }
            return nil
        }
        let rest = Array(path.dropFirst())
        if var d = o as? [String: Any], let x = d[f.stringValue] { d[f.stringValue] = put(x, rest, key, v); return d }
        if var a = o as? [Any], let i = f.intValue, i < a.count, let n = put(a[i], rest, key, v) { a[i] = n; return a }
        return nil
    }
}
