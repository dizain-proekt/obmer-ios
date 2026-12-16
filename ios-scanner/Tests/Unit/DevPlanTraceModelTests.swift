import XCTest
@testable import DPScanner

/// 0.7.4, ревью раздела А: обводка целиком — с хранилищем на диске и пальцем, но без чтения плана
/// (разбор задан готовым). Каждый тест на коде до исправления падает.
@MainActor
final class DevPlanTraceModelTests: XCTestCase {

    private var store: ProjectStore!
    private var id: UUID!
    private var kept: [ProjectStore] = []

    override func tearDown() async throws {
        if let p = store?.projects.first(where: { $0.id == id }) { store.delete(p) }
        store = nil
        kept = []
    }

    // MARK: Заготовки

    private func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> [CGPoint] {
        [CGPoint(x: x, y: y), CGPoint(x: x + w, y: y), CGPoint(x: x + w, y: y + h), CGPoint(x: x, y: y + h)]
    }

    /// План 1000×700 px, 10 мм в пикселе: слева комната 18 м², справа две — 8,47 и 8,47, дверь из левой в верхнюю правую.
    private func analysis(balcony: Bool = false) -> DevPlanAnalysis {
        var a = DevPlanAnalysis()
        let polys = [rect(50, 50, 300, 600), rect(362, 50, 288, 294), rect(362, 356, 288, 294)]
        let m2 = [18.0, 8.47, 8.46]
        for (i, p) in polys.enumerated() {
            let c = DevPlanOCR.centroid(p)
            a.digits.append(.init(value: m2[i], rect: CGRect(x: c.x - 20, y: c.y - 8, width: 40, height: 16)))
            a.rooms.append(.init(digits: [i], planM2: m2[i], corners: p, error: DevPlanMask.polygonAreaPx(p) / 10_000 / m2[i] - 1,
                                 outside: balcony && i == 2, type: balcony && i == 2 ? .balcony : .bedroom))
        }
        a.mmPerPx = 10
        a.openings = [.init(kind: .door, a: CGPoint(x: 356, y: 250), b: CGPoint(x: 356, y: 340), thickness: 12, rooms: [0, 1],
                            swing: CGPoint(x: 380, y: 295), hinge: CGPoint(x: 356, y: 250))]
        return a
    }

    private func makeStore(_ a: DevPlanAnalysis) throws {
        store = ProjectStore()
        id = store.create(title: "Тест обводки", client: "", kind: .underConstruction, rooms: []).id
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        let img = UIGraphicsImageRenderer(size: CGSize(width: 1000, height: 700), format: f).image { c in
            UIColor.white.setFill()
            c.fill(CGRect(x: 0, y: 0, width: 1000, height: 700))
        }
        store.saveDevPlanSource(id, imageJpeg: try XCTUnwrap(img.jpegData(compressionQuality: 0.9)))
        store.savePlanReading(id, a, key: project.devPlan?.labelsKey ?? "")
    }

    private var project: ScanProject { store.projects.first { $0.id == id }! }

    /// Экран открыли: картинка прочитана, разбор — готовый.
    private func open(_ s: ProjectStore? = nil) async throws -> DevPlanTraceModel {
        let m = DevPlanTraceModel(projectId: id)
        m.layout(CGSize(width: 390, height: 450))
        if let s { kept.append(s) }                    // модель держит хранилище слабо
        m.start(s ?? store)
        for _ in 0..<200 where m.loading { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertFalse(m.loading, "план не открылся")
        return m
    }

    /// Палец: нажали, повели, задержались, отпустили.
    private func drag(_ m: DevPlanTraceModel, _ a: CGPoint, _ b: CGPoint) {
        let p = m.camera.screen(a, m.size), q = m.camera.screen(b, m.size)
        m.touchDown(p, 0)
        for i in 1...10 { m.touchMove(CGPoint(x: p.x + (q.x - p.x) * CGFloat(i) / 10, y: p.y + (q.y - p.y) * CGFloat(i) / 10), Double(i) * 0.03) }
        m.touchMove(q, 0.6)
        m.touchUp(q, 0.8)
    }

    /// Левая стена комнаты в работе — на 40 px наружу.
    private func moveLeftWall(_ m: DevPlanTraceModel) throws {
        let s = try XCTUnwrap(m.draft?.shape)
        let i = try XCTUnwrap(s.corners.indices.first { k in
            let w = s.wall(k)
            return abs(w.a.x - w.b.x) < 1 && w.a.x == s.corners.map(\.x).min()
        })
        let w = s.wall(i), c = CGPoint(x: w.a.x, y: (w.a.y + w.b.y) / 2)
        drag(m, c, CGPoint(x: c.x - 40, y: c.y))
        XCTAssertNotEqual(m.draft?.shape.corners, s.corners, "стена не сдвинулась — тест ничего не проверяет")
    }

    private func undoAll(_ m: DevPlanTraceModel) {
        for _ in 0..<10 where m.draft != nil { m.undoDraft() }
        XCTAssertNil(m.draft)
    }

    // MARK: 1. Касание за краем плана

    /// Карта областей кончается раньше листа (у `t8_flat` — на x ≈ 1066 из 1280): касание правее роняло приложение.
    func testTouchOutsidePlanIsNotARoom() async throws {
        let (fx, img) = try DevPlanAnalysisTests.load("t8_flat")
        let digits = DevPlanOCR.digits(from: await DevPlanOCR.readWords(in: img))
        let a = DevPlanAnalysis.run(image: try XCTUnwrap(img.cgImage), digits: digits)
        XCTAssertNotNil(a.map)
        let w = img.size.width, h = img.size.height
        for p in [CGPoint(x: w - 3, y: h / 2), CGPoint(x: w / 2, y: h - 2), CGPoint(x: 2, y: 2), CGPoint(x: w - 1, y: h - 1),
                  CGPoint(x: -500, y: h / 2), CGPoint(x: w / 2, y: -500), CGPoint(x: w + 5000, y: h + 5000),
                  CGPoint(x: CGFloat.infinity, y: 0), CGPoint(x: CGFloat.nan, y: 0)] {
            XCTAssertNil(a.contour(at: p), "«комната» в точке \(p)")
        }
        let seed = try XCTUnwrap(fx.rooms.first).seedPx
        XCTAssertNotNil(a.contour(at: CGPoint(x: seed[0], y: seed[1])), "внутри комнаты карта работать перестала")
        // та же точка в палочке и у стен
        let mask = try XCTUnwrap(DevPlanMask.build(from: img))
        for p in [CGPoint(x: -500, y: 10), CGPoint(x: w + 5000, y: h + 5000), CGPoint(x: CGFloat.nan, y: 0)] {
            if case .success = mask.magicWand(at: p) { XCTFail("палочка нашла комнату за краем листа") }
        }
        let e = try XCTUnwrap(PlanEdges(try XCTUnwrap(img.cgImage)))
        XCTAssertTrue(e.offsets(CGPoint(x: w + 50, y: 10), CGPoint(x: w + 50, y: 300), inward: 1, reach: 20, thick: 3).isEmpty)
    }

    // MARK: 4–6. Правки не теряются и отменяются

    /// «Нашли сами»: поправили стену и тип, ушли с экрана — в новом запуске правки на месте.
    func testFoundRoomEditsSurvive() async throws {
        try makeStore(analysis())
        let m = try await open()
        XCTAssertEqual(m.card, .overview)
        m.open(proposal: 0, inOverview: true)
        m.setType(.kids)
        try moveLeftWall(m)
        m.keepDraft(close: true)
        XCTAssertTrue(project.rooms.isEmpty, "найденное ещё не подтвердили — комнатой объекта оно не стало")
        // приложение закрыли и открыли снова
        let again = try await open(ProjectStore())
        XCTAssertEqual(again.card, .overview)
        XCTAssertEqual(again.proposals[0].type, .kids)
        XCTAssertEqual(Double(again.proposals[0].corners.map(\.x).min() ?? 0), 10, accuracy: 2)
        XCTAssertEqual(again.proposals[1].type, .bedroom)
        // «Отменить» до конца в той же правке возвращает найденное — и на диске
        let p0 = m.proposals[0]
        m.open(proposal: 0, inOverview: true)
        m.setType(.study)
        m.keepDraft(close: false)
        undoAll(m)
        XCTAssertEqual(m.proposals[0], p0)
        XCTAssertEqual(project.devPlan?.foundRooms?.first?.type, .kids)
    }

    /// Правили готовую комнату, свернули приложение, вернулись и отменили всё: комната прежняя и на диске.
    func testUndoAfterBackgroundRestoresRoom() async throws {
        try makeStore(analysis())
        let m = try await open()
        m.acceptAll()
        m.backToRooms()
        let room = try XCTUnwrap(m.rooms.first)
        m.edit(room.id)
        m.setType(.kids)
        try moveLeftWall(m)
        m.keepDraft(close: false)
        XCTAssertNotEqual(store.loadTracedRoom(project, room.id)?.corners, room.traced.corners, "свёрнутое приложение правку не сохранило")
        undoAll(m)
        let disk = ProjectStore(), p = try XCTUnwrap(disk.projects.first { $0.id == id })
        XCTAssertEqual(disk.loadTracedRoom(p, room.id)?.corners, room.traced.corners)
        XCTAssertEqual(p.room(room.id)?.type, .bedroom)
        XCTAssertEqual(p.room(room.id)?.name, room.entry.name)
    }

    /// Новую комнату начали, свернули, отменили — её нет ни на экране, ни в файле.
    func testUndoAfterBackgroundRemovesNewRoom() async throws {
        try makeStore(analysis())
        let m = try await open()
        m.oneByOne()
        m.startRoom(try XCTUnwrap(m.nextLabel))
        XCTAssertNotNil(m.draft)
        m.keepDraft(close: false)
        XCTAssertEqual(project.rooms.count, 1)
        undoAll(m)
        XCTAssertTrue(m.rooms.isEmpty)
        XCTAssertTrue(project.rooms.isEmpty)
        XCTAssertTrue(ProjectStore().projects.first { $0.id == id }?.rooms.isEmpty ?? false)
    }

    /// Дверь вела в верхнюю комнату, новая ведёт в нижнюю: старая исчезает и у верхней — в файле тоже.
    func testReplacedDoorLeavesNoPair() async throws {
        try makeStore(analysis())
        let m = try await open()
        m.acceptAll()
        XCTAssertEqual(m.step, .doors)
        XCTAssertEqual(m.openingCounts.doors, 1)
        let upper = m.rooms[1].id, lower = m.rooms[2].id
        XCTAssertEqual(store.loadTracedRoom(project, upper)?.openings.count, 1)
        m.tool = .door
        drag(m, CGPoint(x: 350, y: 285), CGPoint(x: 350, y: 485))
        XCTAssertEqual(m.openingCounts.doors, 1, "на экране осталась и старая дверь")
        let disk = ProjectStore(), p = try XCTUnwrap(disk.projects.first { $0.id == id })
        XCTAssertEqual(disk.loadTracedRoom(p, upper)?.openings.count, 0, "старая дверь вернулась из файла")
        XCTAssertEqual(disk.loadTracedRoom(p, lower)?.openings.count, 1)
    }

    // MARK: 3. Балкон

    /// Балкон подогнан под цифру — «сходится» не пишем, пометка идёт до объекта и файлов; поправили стену — пометки нет.
    func testFittedBalconyIsNotCalledMatching() async throws {
        try makeStore(analysis(balcony: true))
        let m = try await open()
        m.acceptAll()
        m.backToRooms()
        let b = try XCTUnwrap(m.rooms.first { $0.entry.type == .balcony })
        XCTAssertEqual(m.state(b), .unchecked)
        XCTAssertEqual(m.state(try XCTUnwrap(m.rooms.first)), .ok)
        func note() -> String? {
            let p = project
            return store.adjustedPlans(p).rooms.first { $0.id == b.id }.flatMap { p.summerNote($0) }
        }
        XCTAssertEqual(note(), "Границы примерные, в итог взято 8,46 с плана")
        m.edit(b.id)
        XCTAssertEqual(m.draft?.approx, true)
        try moveLeftWall(m)
        XCTAssertEqual(m.draft?.approx, false)
        m.finishRoom()
        XCTAssertTrue(note()?.hasPrefix("Обведено 9,6") == true, note() ?? "нет пометки")
    }

    // MARK: 10, 14. Чтение плана один раз

    /// Разбор лежит рядом с планом: новый запуск берёт его, другая обрезка — нет; чужой разбор цифр не пишет.
    func testReadingIsKeptForSameCrop() async throws {
        try makeStore(analysis())
        // запись на диск — в фоне
        for _ in 0..<60 {
            if FileManager.default.fileExists(atPath: store.folder(project).appendingPathComponent("source/разбор.json").path) { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let disk = ProjectStore(), p = try XCTUnwrap(disk.projects.first { $0.id == id })
        let a = try XCTUnwrap(disk.planReading(p))
        XCTAssertEqual(a.rooms.map(\.corners), analysis().rooms.map(\.corners))
        XCTAssertEqual(a.openings.count, 1)
        let m = try await open()
        XCTAssertEqual(m.labels.count, 3)
        store.updateDevPlan(id) { $0.crop = CGRect(x: 10, y: 10, width: 800, height: 600) }
        XCTAssertNil(store.planReading(project))
        let before = project.devPlan?.areaLabels
        var other = analysis()
        other.digits[0].value = 99
        m.finishAnalysis(other, key: "0|full")
        XCTAssertEqual(project.devPlan?.areaLabels, before, "цифры прежней обрезки записались в новую")
    }

    /// Разбор листа, сдвинутый на рамку обрезки, — тот же, что у обрезанной картинки.
    func testSheetReadingFitsCrop() async throws {
        let (_, img) = try DevPlanAnalysisTests.load("t8_flat")
        let words = await DevPlanOCR.readWords(in: img)
        let a = DevPlanAnalysis.run(image: try XCTUnwrap(img.cgImage), digits: DevPlanOCR.digits(from: words))
        let box = try XCTUnwrap(a.planBox(words: words.map(\.rect))).intersection(CGRect(origin: .zero, size: img.size)).integral
        let moved = try XCTUnwrap(a.cropped(to: box), "рамка, которую ставим сами, режет найденное")
        let cut = img.cropped(to: box)
        let own = DevPlanAnalysis.run(image: try XCTUnwrap(cut.cgImage), digits: DevPlanOCR.digits(from: await DevPlanOCR.readWords(in: cut)))
        XCTAssertEqual(moved.rooms.count, own.rooms.count)
        var mapped = 0
        for r in moved.rooms {
            let c = TraceGeometry.roomiest(r.corners)
            let q = try XCTUnwrap(own.rooms.first { DevPlanOCR.pointInPolygon(c, $0.corners) }, "нет помещения \(r.planM2)")
            XCTAssertEqual(DevPlanMask.polygonAreaPx(q.corners), DevPlanMask.polygonAreaPx(r.corners), accuracy: 0.03 * DevPlanMask.polygonAreaPx(r.corners))
            // карта сдвинулась вместе с планом: под той же точкой — тот же контур
            // (или так же ничего: комнату могли найти другим способом, не по карте)
            let was = a.contour(at: CGPoint(x: c.x + box.minX, y: c.y + box.minY)), now = moved.contour(at: c)
            XCTAssertEqual(now?.count, was?.count, "карта не сдвинулась вместе с планом: \(r.planM2)")
            for (p, q) in zip(now ?? [], was ?? []) {
                XCTAssertEqual(p.x + box.minX, q.x, accuracy: 0.01)
                XCTAssertEqual(p.y + box.minY, q.y, accuracy: 0.01)
            }
            // Балкон по карте не находится и на целом листе: его ограждение тоньше стены, он открыт наружу.
            // Обрезка тут ни при чём (выше сверено с целым листом), контур балкона приходит готовым из разбора.
            if now != nil { mapped += 1 } else { XCTAssertEqual(r.planM2, 2.46, accuracy: 0.001, "карта потеряла обычную комнату") }
        }
        XCTAssertGreaterThanOrEqual(mapped, moved.rooms.count - 1, "карта нашла слишком мало комнат")
        // то, что лежит на диске, читается обратно без потерь
        let back = try JSONDecoder().decode(DevPlanAnalysis.self, from: JSONEncoder().encode(moved))
        XCTAssertEqual(back.rooms.map(\.corners), moved.rooms.map(\.corners))
        let c = TraceGeometry.roomiest(moved.rooms[0].corners)
        XCTAssertEqual(back.contour(at: c), moved.contour(at: c))
        XCTAssertNil(a.cropped(to: box.insetBy(dx: 0.2 * box.width, dy: 0)), "рамка режет комнаты, а разбор взяли")
    }

    // MARK: 15. Сдвиг плана от стены

    func testPanFromWallStartsWithoutJump() async throws {
        try makeStore(analysis())
        let m = try await open()
        m.acceptAll()
        let c0 = m.camera.c, p = m.camera.screen(CGPoint(x: 50, y: 350), m.size)
        m.touchDown(p, 0)
        m.touchMove(CGPoint(x: p.x + 21, y: p.y), 0.05)
        XCTAssertEqual(Double(m.camera.c.x), Double(c0.x), accuracy: 0.5, "план прыгнул")
        m.touchMove(CGPoint(x: p.x + 31, y: p.y), 0.1)
        XCTAssertEqual(Double(c0.x - m.camera.c.x) * Double(m.camera.k), 10, accuracy: 0.5)
        m.touchUp(CGPoint(x: p.x + 31, y: p.y), 0.2)
    }
}
