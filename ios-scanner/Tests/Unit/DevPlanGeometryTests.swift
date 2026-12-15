import XCTest
@testable import DPScanner

/// 0.7.4: правка комнаты (макет «три режима» §6), единые числа на всех экранах и старые объекты.
final class DevPlanGeometryTests: XCTestCase {

    private func shape(_ p: [(Double, Double)], _ ops: [TracedOpening] = []) -> RoomShape {
        RoomShape(corners: p.map { CGPoint(x: $0.0, y: $0.1) }, openings: ops)
    }

    private func same(_ a: [CGPoint], _ b: [(Double, Double)], eps: Double = 0.01, file: StaticString = #filePath, line: UInt = #line) {
        guard a.count == b.count else { return XCTFail("углов \(a.count), а не \(b.count): \(a)", file: file, line: line) }
        for (p, q) in zip(a, b) {
            XCTAssertEqual(Double(p.x), q.0, accuracy: eps, "\(a)", file: file, line: line)
            XCTAssertEqual(Double(p.y), q.1, accuracy: eps, "\(a)", file: file, line: line)
        }
    }

    private let box = [(0.0, 0.0), (100.0, 0.0), (100.0, 80.0), (0.0, 80.0)]

    // MARK: Стена и угол

    func testWallMovesWholeAndKeepsCorners() {
        // нормаль стены 0 (вправо) — вниз, стены 1 (вниз) — влево
        same(TraceGeometry.moveWall(shape(box), 0, by: 10).corners, [(0, 10), (100, 10), (100, 80), (0, 80)])
        same(TraceGeometry.moveWall(shape(box), 1, by: -15).corners, [(0, 0), (115, 0), (115, 80), (0, 80)])
    }

    /// Косая комната (план снят с наклоном): стена едет вдоль соседних, углы остаются прямыми.
    func testWallMoveOnTiltedRoom() {
        let a = 12.0 * Double.pi / 180
        let t = shape(box.map { ($0.0 * cos(a) - $0.1 * sin(a), $0.0 * sin(a) + $0.1 * cos(a)) })
        let m = TraceGeometry.moveWall(t, 2, by: -20)
        XCTAssertEqual(m.areaPx, 100 * 100, accuracy: 0.5)
        for i in m.corners.indices {
            let u = TraceGeometry.unit(m.corners[m.prev(i)], m.corners[i]), v = TraceGeometry.unit(m.corners[i], m.corners[m.next(i)])
            XCTAssertEqual(TraceGeometry.dot(u, v), 0, accuracy: 1e-6)
        }
    }

    func testWallNeverTurnsRoomInsideOut() {
        let m = TraceGeometry.moveWall(shape(box), 0, by: 500)
        XCTAssertEqual(m.count, 4)
        XCTAssertGreaterThan(m.areaPx, 0)
        XCTAssertLessThan(Double(m.corners[0].y), 80)
    }

    /// Угол встаёт ровно туда, куда привёл палец, обе соседние стены остаются прямыми (тест Т8-А п. 2, Т8-Б п. 34).
    func testCornerGoesExactlyWhereFingerIs() {
        let m = TraceGeometry.moveCorner(shape(box), 2, to: CGPoint(x: 117.3, y: 71.9))
        same(m.corners, [(0, 0), (117.3, 0), (117.3, 71.9), (0, 71.9)])
    }

    func testFreeCornerMovesAlone() {
        same(TraceGeometry.freeCorner(shape(box), 1, to: CGPoint(x: 90, y: 12)).corners, [(0, 0), (90, 12), (100, 80), (0, 80)])
    }

    /// «Сделать уступ» и потянуть половину: появляется ступенька, а не косая стена; «Убрать уступ» возвращает.
    func testSplitStepAndCollapse() throws {
        let s = TraceGeometry.split(shape(box), 0)
        same(s.corners, [(0, 0), (50, 0), (100, 0), (100, 80), (0, 80)])
        let m = TraceGeometry.moveWall(s, 1, by: 12)
        same(m.corners, [(0, 0), (50, 0), (50, 12), (100, 12), (100, 80), (0, 80)])
        // стенка уступа та же самая на каждом кадре жеста
        XCTAssertEqual(m.wallIds, TraceGeometry.moveWall(s, 1, by: 12).wallIds)
        XCTAssertEqual(Set(m.wallIds).count, m.count)
        let c = try XCTUnwrap(TraceGeometry.collapse(m, 1))
        XCTAssertEqual(c.count, 4)
    }

    /// Ниша окна убирается целиком: дно уезжает на линию стены.
    func testCollapseNiche() throws {
        let s = shape([(0, 0), (30, 0), (30, -10), (70, -10), (70, 0), (100, 0), (100, 80), (0, 80)])
        same(try XCTUnwrap(TraceGeometry.collapse(s, 2)).corners, box)
    }

    /// Одна прямая стена из трёх кусков становится одной, проёмы с неё не пропадают (тест Т8-А п. 54).
    func testTidiedMergesStraightWall() {
        let door = TracedOpening(wallIndex: 1, aPx: 5, bPx: 25, kind: "door", height: 2.1, bottom: 0)
        let t = TraceGeometry.tidied(shape([(0, 0), (30, 0.4), (70, 0), (100, 0), (100, 80), (0, 80)], [door]))
        same(t.corners, box)
        XCTAssertEqual(t.openings.count, 1)
        XCTAssertEqual(t.openings.first?.wallIndex, 0)
        XCTAssertEqual(t.openings.first?.aPx ?? 0, 35, accuracy: 0.6)
        XCTAssertEqual(t.openings.first?.bPx ?? 0, 55, accuracy: 0.6)
    }

    /// Дверь стоит на месте, когда стену удлиняют с другого конца.
    func testOpeningStaysInPlace() throws {
        let door = TracedOpening(wallIndex: 0, aPx: 60, bPx: 80, kind: "door", height: 2.1, bottom: 0)
        let m = TraceGeometry.moveWall(shape(box, [door]), 3, by: 20)
        let o = try XCTUnwrap(m.openings.first), w = m.wall(o.wallIndex), u = TraceGeometry.unit(w.a, w.b)
        XCTAssertEqual(Double(TraceGeometry.add(w.a, u, o.aPx).x), 60, accuracy: 0.01)
        XCTAssertEqual(o.bPx - o.aPx, 20, accuracy: 0.01)
    }

    // MARK: Прилипание и отрыв

    func testSnapHasMargin() {
        var s = TraceGeometry.Snap()
        XCTAssertEqual(s.apply(9, to: [0], ptPerPx: 1), 9)      // ещё не прилипло
        XCTAssertEqual(s.apply(7, to: [0], ptPerPx: 1), 0)      // прилипло
        XCTAssertEqual(s.apply(13, to: [0], ptPerPx: 1), 0)     // дрожь на границе не отлепляет
        XCTAssertEqual(s.apply(15, to: [0], ptPerPx: 1), 15)    // ушли дальше 14 pt
    }

    func testReleaseJitterIgnored() {
        let track: [(t: TimeInterval, p: CGPoint)] = [(0, CGPoint(x: 0, y: 0)), (0.5, CGPoint(x: 50, y: 0)), (0.60, CGPoint(x: 53, y: 2))]
        XCTAssertEqual(TraceGeometry.settled(track, end: 0.62), CGPoint(x: 50, y: 0))
        // настоящее движение до самого отрыва — берём последнее место
        let fast: [(t: TimeInterval, p: CGPoint)] = [(0, CGPoint(x: 0, y: 0)), (0.5, CGPoint(x: 50, y: 0)), (0.60, CGPoint(x: 80, y: 0))]
        XCTAssertEqual(TraceGeometry.settled(fast, end: 0.62), CGPoint(x: 80, y: 0))
    }

    /// Имя комнаты — внутри неё, а не в вырезе Г-образного контура (тест Т8-Б п. 23).
    func testRoomiestPointIsInside() {
        let l = [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 30), CGPoint(x: 30, y: 30), CGPoint(x: 30, y: 100), CGPoint(x: 0, y: 100)]
        XCTAssertGreaterThan(TraceGeometry.depth(TraceGeometry.roomiest(l), l), 14)
    }

    // MARK: Единые числа

    private func project(_ rooms: [(String, RoomType, Double?)], coef: Double?, total: Double?) -> ScanProject {
        var p = ScanProject(title: "Тест")
        p.kind = .underConstruction
        var dp = DeveloperPlan()
        dp.scale = PlanScale(method: "area", mmPerPx: 10, refMm: nil, refM2: nil, refPx: [])
        dp.summerCoef = coef
        dp.planTotalM2 = total
        dp.planTotalKind = total == nil ? nil : .reduced
        p.devPlan = dp
        for r in rooms {
            var e = RoomEntry(type: r.1, name: r.0)
            e.planM2 = r.2
            e.status = .scanned
            e.source = "plan"
            p.rooms.append(e)
        }
        return p
    }

    private func planRoom(_ e: RoomEntry, _ m2: Double) -> PlanRoom {
        let s = 1000 * m2.squareRoot() / 10
        let t = TracedRoom(corners: [CGPoint(x: 0, y: 0), CGPoint(x: s, y: 0), CGPoint(x: s, y: s), CGPoint(x: 0, y: s)], wallIds: (0..<4).map { _ in UUID() })
        return PlanBuilder.room(traced: t, mmPerPx: 10, defaultHeight: 2.7, ceilingIsDefault: true, id: e.id, name: e.name)
    }

    /// Студия хозяина: 19,29 + 4,49 + 3,42 × 1 = 27,20 (тест Т8-Б п. 9); план Т7: балкон × 0,3.
    func testTotalsFollowTable() {
        let st = project([("Кухня-гостиная", .kitchenLiving, 19.29), ("Санузел", .combinedBath, 4.49), ("Лоджия", .loggia, 3.42)], coef: 1, total: 27.2)
        let a = st.apartmentArea(zip(st.rooms, [19.31, 4.46, 3.34]).map { planRoom($0, $1) })
        XCTAssertEqual(a.rooms, 23.78, accuracy: 0.001)
        XCTAssertEqual(a.total, 27.20, accuracy: 0.001)
        XCTAssertEqual(a.factorText, "×1")
        let fl = project([("Спальня", .bedroom, 10.29), ("Балкон", .balcony, 2.46)], coef: 0.3, total: nil)
        XCTAssertEqual(fl.apartmentArea(zip(fl.rooms, [10.3, 2.1]).map { planRoom($0, $1) }).total, 10.29 + 2.46 * 0.3, accuracy: 0.001)
    }

    /// Обвели не всё или не так — перед отправкой вопрос; всё сходится — молчим (тест Т8-Б п. 14).
    func testSendQuestion() {
        let p = project([("Комната", .living, 19.29), ("Лоджия", .loggia, 3.42)], coef: 1, total: 27.2)
        XCTAssertNotNil(p.sendQuestion([planRoom(p.rooms[0], 5.1), planRoom(p.rooms[1], 3.4)]))
        let ok = project([("Комната", .living, 19.29), ("Санузел", .combinedBath, 4.49), ("Лоджия", .loggia, 3.42)], coef: 1, total: 27.2)
        XCTAssertNil(ok.sendQuestion(zip(ok.rooms, [19.3, 4.5, 3.4]).map { planRoom($0, $1) }))
    }

    /// Коэффициента на плане нет: 25,49 вместо 27,20 молча не выдаём (ревью 0.7.4, п. 2).
    func testSummerFactorIsAsked() {
        var p = project([("Кухня-гостиная", .kitchenLiving, 19.29), ("Санузел", .combinedBath, 4.49), ("Лоджия", .loggia, 3.42)], coef: nil, total: nil)
        let plans = zip(p.rooms, [19.3, 4.5, 3.4]).map { planRoom($0, $1) }
        XCTAssertEqual(p.summerQuestion.map(\.name), ["Лоджия"])
        XCTAssertEqual(p.apartmentArea(plans).total, 25.49, accuracy: 0.001)
        XCTAssertEqual(p.sendQuestion(plans), "Лоджия в итоге: ×0,5 — на плане не прочитали. Итог 25,5 м². Отправить?")
        p.devPlan?.summerWhole = true
        XCTAssertEqual(p.apartmentArea(plans).total, 27.20, accuracy: 0.001)
        XCTAssertTrue(p.summerQuestion.isEmpty)
        XCTAssertNil(p.sendQuestion(plans))
        p.devPlan?.summerWhole = false
        XCTAssertEqual(p.apartmentArea(plans).total, 25.49, accuracy: 0.001)
        XCTAssertNil(p.sendQuestion(plans))
        // табличка важнее ответа
        p.devPlan?.summerCoef = 0.3
        p.devPlan?.summerWhole = true
        XCTAssertEqual(p.summerFactor(p.rooms[2]), 0.3)
    }

    /// «Всего» с плана сравниваем с той же площадью, а не с любой подходящей: санузел обвели неверно,
    /// но с лоджией целиком сумма случайно похожа на площадь без неё.
    func testTotalComparedWithSameKind() {
        var p = project([("Комната", .living, nil), ("Лоджия", .loggia, 3.42)], coef: 0.5, total: 23.78)
        let plans = [planRoom(p.rooms[0], 20.4), planRoom(p.rooms[1], 3.4)]
        p.devPlan?.planTotalKind = .rooms
        XCTAssertEqual(p.totalDiff(plans)?.got ?? 0, 20.4, accuracy: 0.01)
        p.devPlan?.planTotalKind = .full
        XCTAssertNil(p.totalDiff(plans))
        p.devPlan?.planTotalKind = .reduced
        XCTAssertEqual(p.totalDiff(plans)?.got ?? 0, 22.11, accuracy: 0.01)
    }

    /// Балкон в итоге — цифрой плана, но обвели иначе — говорим об этом (ревью 0.7.4, п. 3).
    func testSummerNoteIsHonest() {
        let p = project([("Спальня", .bedroom, 10.29), ("Балкон", .balcony, 2.46)], coef: 0.3, total: nil)
        XCTAssertEqual(p.summerNote(planRoom(p.rooms[1], 2.1)), "Обведено 2,10, в итог взято 2,46 с плана")
        XCTAssertNil(p.summerNote(planRoom(p.rooms[1], 2.45)))
        XCTAssertNil(p.summerNote(planRoom(p.rooms[0], 9)))
        var r = planRoom(p.rooms[1], 2.46)
        r.fitted = true
        XCTAssertNotNil(p.summerNote(r))
    }

    /// Не сходится — показываем свою площадь и говорим об этом; нажали «Оставить» — в файлах цифра плана.
    func testShownArea() {
        var p = project([("Санузел", .combinedBath, 4.09), ("Спальня", .bedroom, 10.29)], coef: nil, total: nil)
        XCTAssertEqual(p.shownArea(p.rooms[0], calc: 4.0), 4.09)
        XCTAssertEqual(p.shownArea(p.rooms[0], calc: 3.5), 3.5)
        XCTAssertEqual(p.mismatchedRooms([planRoom(p.rooms[0], 3.5), planRoom(p.rooms[1], 10.3)]).map(\.entry.name), ["Санузел"])
        p.rooms[0].planAccepted = true
        XCTAssertEqual(p.shownArea(p.rooms[0], calc: 3.5), 4.09)
        XCTAssertTrue(p.mismatchedRooms([planRoom(p.rooms[0], 3.5), planRoom(p.rooms[1], 10.3)]).isEmpty)
    }

    /// Дверь между комнатами — одна: правка трогает обе стороны (тест Т8-А п. 50), в 3D одно полотно (п. 55).
    func testDoorBetweenRoomsIsOne() {
        var a = TracedOpening(wallIndex: 1, aPx: 100, bPx: 180, kind: "door", height: 2.1, bottom: 0)
        var b = TracedOpening(wallIndex: 3, aPx: 120, bPx: 200, kind: "door", height: 2.1, bottom: 0)
        a.pairId = b.id
        b.pairId = a.id
        a.hinge = 1
        b.hinge = -1
        func rect(_ x: Double, _ o: TracedOpening) -> PlanRoom {
            let t = TracedRoom(corners: [CGPoint(x: x, y: 0), CGPoint(x: x + 300, y: 0), CGPoint(x: x + 300, y: 300), CGPoint(x: x, y: 300)],
                               wallIds: (0..<4).map { _ in UUID() }, openings: [o])
            return PlanBuilder.room(traced: t, mmPerPx: 10, defaultHeight: 2.7, ceilingIsDefault: true, id: UUID(), name: "К")
        }
        let rooms = [rect(0, a), rect(312, b)]
        XCTAssertEqual(Set(PlanShared.sides(of: a.id, in: rooms)), [a.id, b.id])
        XCTAssertEqual(Set(PlanShared.sides(of: b.id, in: rooms)), [a.id, b.id])
        // зазор 12 см — половина каждой комнате, наружная — 30 см
        let t = PlanShared.withWallThickness(rooms)
        XCTAssertEqual(t[0].walls[1].thickness, 0.06, accuracy: 0.001)
        XCTAssertEqual(t[0].walls[3].thickness, 0.30, accuracy: 0.001)
        XCTAssertEqual(Mesh3D.build(rooms).parts.filter { $0.name.hasSuffix("_Door") }.count, 1)
    }

    // MARK: Старые объекты

    /// Обводка из 0.7.1–0.7.3: одна цифра, у двери нет петель и пары — читается без потерь.
    func testOldTracedRoomDecodes() throws {
        let label = UUID(), ids = (0..<4).map { _ in "\"\(UUID().uuidString)\"" }.joined(separator: ",")
        let json = """
        {"corners":[[0,0],[300,0],[300,200],[0,200]],"wallIds":[\(ids)],
         "openings":[{"id":"\(UUID().uuidString)","wallIndex":0,"aPx":20,"bPx":80,"kind":"door","height":2.1,"bottom":0,
                      "heightIsDefault":true,"bottomIsDefault":true,"hinge":-1}],"labelId":"\(label.uuidString)"}
        """
        let t = try JSONDecoder().decode(TracedRoom.self, from: Data(json.utf8))
        XCTAssertEqual(t.labels, [label])
        XCTAssertNil(t.zones)
        XCTAssertEqual(t.openings.first?.hinge, -1)
        XCTAssertNil(t.openings.first?.hingeEnd)
        let back = try JSONDecoder().decode(TracedRoom.self, from: JSONEncoder().encode(t))
        XCTAssertEqual(back, t)
    }

    /// Старые типы (и «Коридор») читаются, название комнаты сохраняется.
    func testOldRoomTypesDecode() throws {
        for raw in ["corridor", "hallway", "combinedBath", "balcony", "loggia", "kitchenLiving"] {
            let json = "{\"id\":\"\(UUID().uuidString)\",\"type\":\"\(raw)\",\"name\":\"Моя комната\",\"status\":\"scanned\",\"warnings\":[]}"
            let e = try JSONDecoder().decode(RoomEntry.self, from: Data(json.utf8))
            XCTAssertEqual(e.name, "Моя комната")
            XCTAssertNil(e.planAccepted)
        }
    }

    /// Все значки обводки есть в системе.
    func testSymbolsExist() {
        var names = DevPlanTraceModel.Tool.allCases.map(\.icon)
        names += ["stairs", "angle", "wand.and.stars", "rectangle.dashed", "point.topleft.down.to.point.bottomright.curvepath",
                  "rectangle.split.2x1", "arrow.up.and.down", "cube", "ruler", "hand.draw", "hand.tap", "arrow.uturn.backward",
                  "arrow.up.left.and.arrow.down.right", "doc.text.image", "rotate.right", "ellipsis.circle"]
        for n in names { XCTAssertNotNil(UIImage(systemName: n), "нет значка \(n)") }
    }
}
