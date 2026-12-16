import RoomPlan
import XCTest
@testable import DPScanner

/// Подмена съёмки в автотесте: RoomPlan читает придуманный JSON как свой и отдаёт ту же геометрию.
final class FakeScanTests: XCTestCase {

    func testRoomPlanReadsFakeScan() throws {
        for r in FakeScans.flat {
            let c: (room: CapturedRoom, added: [String], replaced: [String])
            do { c = try FakeScans.captured(r) } catch {
                XCTFail("RoomPlan не принял придуманный скан «\(r.name)»: \("\(error)".prefix(600))")
                continue
            }
            print("[точность] скан «\(r.name)»: добавлены поля \(c.added)")
            XCTAssertEqual(c.replaced, [], "\(r.name): наши поля не подошли")
            let back = try JSONDecoder().decode(CapturedRoom.self, from: FakeScans.data(r))
            XCTAssertEqual(back.walls.count, r.corners.count)
            XCTAssertEqual(back.doors.count, r.openings.filter { $0.kind == "door" }.count)
            XCTAssertEqual(back.windows.count, r.openings.filter { $0.kind == "window" }.count)
            XCTAssertEqual(back.objects.count, r.objects.count)
            // наш план по этому скану: размеры стен и площадь
            let p = PlanBuilder.room(back, id: UUID(), name: r.name)
            for (i, w) in p.walls.enumerated() where i < r.corners.count {
                XCTAssertEqual(w.length, FakeScans.length(r.corners[i], r.corners[(i + 1) % r.corners.count]), accuracy: 0.005, "\(r.name), стена \(i)")
            }
            let xs = r.corners.map(\.0), zs = r.corners.map(\.1)
            XCTAssertEqual(p.area, (xs.max()! - xs.min()!) * (zs.max()! - zs.min()!), accuracy: 0.05, r.name)
        }
    }
}
