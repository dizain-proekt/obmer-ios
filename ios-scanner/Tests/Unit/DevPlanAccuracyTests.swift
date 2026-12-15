import XCTest
@testable import DPScanner

/// 0.7.3: точность режима «План застройщика» на планах в стиле застройщиков (тест Т7).
/// Планы — синтетические (`Tests/tools/make_fixtures.py`): стены, двери у углов, окна тремя линиями,
/// сантехника и мебель, ниши 60–100 мм, площади подписаны как у застройщика. Площадь по обводке
/// сверяется с цифрой на плане, допуск 2 %.
final class DevPlanAccuracyTests: XCTestCase {

    struct Fixture: Decodable {
        struct Room: Decodable {
            let name: String
            let type: String
            let planM2: Double
            let seedPx: [Double]
            let labelPx: [Double]?
            let polygonPx: [[Double]]
        }
        let image: String
        let mmPerPx: Double
        let size: [Int]
        let rooms: [Room]
    }

    private func loadFixture(_ name: String) throws -> (Fixture, UIImage) {
        let bundle = Bundle(for: Self.self)
        let jsonURL = try XCTUnwrap(bundle.url(forResource: name, withExtension: "json"), "нет \(name).json")
        let fx = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: jsonURL))
        let pngURL = try XCTUnwrap(bundle.url(forResource: name, withExtension: "png"), "нет \(name).png")
        let img = try XCTUnwrap(UIImage(contentsOfFile: pngURL.path))
        return (fx, img)
    }

    /// Обвести все комнаты палочкой (уже обведённые — стены для следующих), как в приложении.
    private func traceAll(_ mask: DevPlanMask, _ fx: Fixture) -> [String: [CGPoint]] {
        var done: [String: [CGPoint]] = [:]
        var blockers: [[CGPoint]] = []
        for r in fx.rooms {
            let seed = CGPoint(x: r.seedPx[0], y: r.seedPx[1])
            switch mask.magicWand(at: seed, blockers: blockers) {
            case .success(let corners, _):
                done[r.name] = corners
                blockers.append(corners)
            case .failed(let msg):
                XCTFail("\(fx.image): «\(r.name)» — палочка не нашла комнату: \(msg)")
            }
        }
        return done
    }

    /// Масштаб — медиана по комнатам (как `DevPlanScaleSolver` в приложении).
    private func solveScale(_ fx: Fixture, _ traced: [String: [CGPoint]]) -> Double? {
        let samples = fx.rooms.compactMap { r -> DevPlanScaleSolver.Sample? in
            guard let c = traced[r.name] else { return nil }
            return DevPlanScaleSolver.Sample(id: UUID(), planM2: r.planM2, areaPx: DevPlanMask.polygonAreaPx(c))
        }
        return DevPlanScaleSolver.solve(samples)?.mmPerPx
    }

    private func checkFixture(_ name: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let (fx, img) = try loadFixture(name)
        // 1-й проход: маска без масштаба (как до первой комнаты), масштаб по первым обводкам
        let mask0 = try XCTUnwrap(DevPlanMask.build(from: img, mmPerPx: nil))
        let k0 = try XCTUnwrap(solveScale(fx, traceAll(mask0, fx)), "\(name): масштаб не найден")
        // 2-й проход: маска с масштабом (пороги в мм) — как после перестройки маски в приложении
        let mask = try XCTUnwrap(DevPlanMask.build(from: img, mmPerPx: k0))
        let traced = traceAll(mask, fx)
        let k = try XCTUnwrap(solveScale(fx, traced))
        XCTAssertEqual(k, fx.mmPerPx, accuracy: fx.mmPerPx * 0.02, "\(name): масштаб \(k) мм/px, верный \(fx.mmPerPx)",
                       file: file, line: line)
        var report: [String] = []
        for r in fx.rooms {
            guard let c = traced[r.name] else { continue }
            let m2 = DevPlanMask.polygonAreaPx(c) * k * k / 1_000_000
            let dev = (m2 / r.planM2 - 1) * 100
            report.append(String(format: "%@ %.2f/%.2f (%+.1f%%, углов %d)", r.name, m2, r.planM2, dev, c.count))
            XCTAssertLessThanOrEqual(abs(dev), 2.0,
                                     String(format: "%@: «%@» %.2f м² при %.2f на плане (%+.1f %%)", name, r.name, m2, r.planM2, dev),
                                     file: file, line: line)
        }
        print("[точность] \(name) k=\(String(format: "%.2f", k)): " + report.joined(separator: "; "))
    }

    func testScreenshot1k() throws { try checkFixture("plan_1k_screenshot") }
    func testPDF1k() throws { try checkFixture("plan_1k_pdf") }
    func testScreenshot2k() throws { try checkFixture("plan_2k_screenshot") }

    /// Выступ 100 мм и ниша 60–80 мм остаются углами (тест Т7 п. 13: «санузел без ниши»).
    func testSmallStepsKept() throws {
        let (fx, img) = try loadFixture("plan_1k_pdf")
        let mask = try XCTUnwrap(DevPlanMask.build(from: img, mmPerPx: fx.mmPerPx))
        let traced = traceAll(mask, fx)
        for r in fx.rooms where r.polygonPx.count > 4 {
            let n = traced[r.name]?.count ?? 0
            XCTAssertGreaterThanOrEqual(n, r.polygonPx.count, "«\(r.name)»: углов \(n), на плане \(r.polygonPx.count)")
        }
    }

    /// Уже обведённая комната — стена для палочки (тест Т7 п. 8).
    func testWandRespectsTracedRooms() throws {
        let (fx, img) = try loadFixture("plan_1k_screenshot")
        let mask = try XCTUnwrap(DevPlanMask.build(from: img, mmPerPx: fx.mmPerPx))
        let r = fx.rooms[0]
        let seed = CGPoint(x: r.seedPx[0], y: r.seedPx[1])
        guard case .success(let corners, _) = mask.magicWand(at: seed) else { return XCTFail("палочка не нашла комнату") }
        guard case .failed(let msg) = mask.magicWand(at: seed, blockers: [corners]) else {
            return XCTFail("повторная заливка в обведённой комнате")
        }
        XCTAssertEqual(msg, "Эта комната уже обведена")
    }

    // MARK: - Масштаб с отсечением выбросов (тест Т7 п. 9)

    func testScaleSolverRejectsOutlier() throws {
        let k = 14.0
        func px(_ m2: Double, err: Double = 0) -> Double { m2 * 1_000_000 / (k * k) * (1 + err) }
        let ids = (0..<4).map { _ in UUID() }
        let s = [DevPlanScaleSolver.Sample(id: ids[0], planM2: 19.26, areaPx: px(19.26, err: 0.08)),  // кухня обведена с лишним
                 DevPlanScaleSolver.Sample(id: ids[1], planM2: 10.29, areaPx: px(10.29)),
                 DevPlanScaleSolver.Sample(id: ids[2], planM2: 4.09, areaPx: px(4.09, err: 0.01)),
                 DevPlanScaleSolver.Sample(id: ids[3], planM2: 5.56, areaPx: px(5.56, err: -0.01))]
        let r = try XCTUnwrap(DevPlanScaleSolver.solve(s))
        XCTAssertEqual(r.outliers, [ids[0]])
        XCTAssertEqual(r.mmPerPx, k, accuracy: k * 0.005)
    }

    func testScaleSolverTwoRoomsKeepsCurrent() throws {
        let k = 14.0
        let a = UUID(), b = UUID()
        let s = [DevPlanScaleSolver.Sample(id: a, planM2: 10.29, areaPx: 10.29e6 / (k * k)),
                 DevPlanScaleSolver.Sample(id: b, planM2: 2.16, areaPx: 7.0e6 / (k * k))]  // OCR взял чужое число
        let r = try XCTUnwrap(DevPlanScaleSolver.solve(s, prior: k))
        XCTAssertEqual(r.used, [a])
        XCTAssertEqual(r.outliers, [b])
        XCTAssertEqual(r.mmPerPx, k, accuracy: 0.01)
    }

    /// Санузел 3,8 при 4,09 на плане (7 %) — не «сходится» (тест Т7 п. 11). Допуск один на все экраны: 3 % или 0,1 м².
    func testAreaMatchIsStrict() {
        XCTAssertFalse(DevPlanAnalysis.fits(3.8, 4.09))
        XCTAssertFalse(DevPlanAnalysis.fits(3.92, 4.09))   // 4 %: больше 3 %
        XCTAssertTrue(DevPlanAnalysis.fits(10.25, 10.29))
        XCTAssertTrue(DevPlanAnalysis.fits(2.08, 2.16))    // гардеробная Т8: 0,08 м² — не тревога
        // балкон: до 15 % — не ошибка, но и не «сходится»
        XCTAssertTrue(DevPlanAnalysis.matches(2.12, 2.46, summer: true))
        XCTAssertFalse(DevPlanAnalysis.fits(2.12, 2.46))
        XCTAssertFalse(DevPlanAnalysis.matches(0.9, 3.42, summer: true))
    }

    // MARK: - Площадь с плана: надпись ближе к центру комнаты (тест Т7 п. 10)

    func testOCRPicksNumberNearestToCenter() {
        let room = [CGPoint(x: 0, y: 0), CGPoint(x: 400, y: 0), CGPoint(x: 400, y: 300), CGPoint(x: 0, y: 300)]
        let items = [DevPlanOCR.OCRItem(text: "2.16", center: CGPoint(x: 20, y: 20)),     // число соседа у края
                     DevPlanOCR.OCRItem(text: "5,56", center: CGPoint(x: 210, y: 140)),
                     DevPlanOCR.OCRItem(text: "1 10.29", center: CGPoint(x: 380, y: 280))]
        XCTAssertEqual(DevPlanOCR.pickArea(items, corners: room), 5.56)
    }

    /// Список площадей (макет 0.7.3 §4.1, план как в тесте Т7): 6 помещений и «всего» из таблички;
    /// числа таблички-штампа (столбик 10,29 / 41,36 / 42,10 рядом с «1» и «299») и «(0,74)» в список не берём.
    func testAreaLabelsSkipStamp() {
        func b(_ t: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat = 30, _ h: CGFloat = 12) -> DevPlanOCR.OCRBox {
            DevPlanOCR.OCRBox(text: t, rect: CGRect(x: x, y: y, width: w, height: h))
        }
        let boxes = [b("ПЛАНИРОВОЧНОЕ", 573, 93, 156, 13), b("2.16", 667, 164, 25), b("5,56", 743, 187, 29),
                     b("4.09", 674, 248), b("19.26", 682, 390, 34), b("1", 755, 505, 8, 16),
                     b("10.29", 800, 496, 34), b("41.36", 800, 513, 34), b("299", 768, 530, 25), b("42,10", 800, 530, 33),
                     b("10.29", 787, 557, 35), b("2.46", 648, 650, 30), b("(0.74)", 643, 667, 40, 16)]
        let r = DevPlanOCR.findAreaLabels(boxes)
        XCTAssertEqual(r.labels.map(\.value).sorted(), [2.16, 2.46, 4.09, 5.56, 10.29, 19.26])
        XCTAssertEqual(r.total, 41.36)
        let balcony = r.labels.first { $0.value == 2.46 }?.word ?? ""
        XCTAssertEqual(DevPlanOCR.guessType(from: [balcony]), .balcony)
    }

    /// Подсказка типа (повторное ревью 0.7.3): сантехника — замкнутые фигуры внутри контура.
    /// «Прихожая с дугами дверей» (`plan_hall_doors`: створки открыты поперёк стены, как на плане Т7) — не санузел.
    func testSanitaryFixtures() throws {
        let wet = ["combinedBath", "bathroom", "toilet"], dry = ["hallway", "corridor", "storage", "wardrobe"]
        for name in ["plan_1k_screenshot", "plan_1k_pdf", "plan_2k_screenshot", "plan_hall_doors"] {
            let (fx, img) = try loadFixture(name)
            let mask = try XCTUnwrap(DevPlanMask.build(from: img, mmPerPx: fx.mmPerPx))
            for r in fx.rooms where wet.contains(r.type) || dry.contains(r.type) {
                let poly = r.polygonPx.map { CGPoint(x: $0[0], y: $0[1]) }
                let lp = r.labelPx ?? r.seedPx
                let m2 = try XCTUnwrap(mask.fixtureM2(poly, seeds: [CGPoint(x: lp[0], y: lp[1])], seedR: 312 / fx.mmPerPx))
                print("[сантехника] \(name) \(r.name): \(String(format: "%.3f", m2)) м²")
                if dry.contains(r.type) {
                    XCTAssertLessThan(m2, DevPlanMask.sanitaryM2, "\(name): «\(r.name)» похожа на санузел")
                } else {
                    XCTAssertGreaterThan(m2, DevPlanMask.sanitaryM2, "\(name): в «\(r.name)» не видно сантехники")
                }
            }
        }
    }

    /// «Заменить план» (ревью 0.7.3): список площадей старой картинки обнуляется — прочитаем заново.
    @MainActor
    func testReplacePlanResetsAreaLabels() throws {
        let store = ProjectStore()
        let p = store.create(title: "Тест замены", client: "", kind: .underConstruction, rooms: [])
        defer { if let fresh = store.projects.first(where: { $0.id == p.id }) { store.delete(fresh) } }
        let (_, img) = try loadFixture("plan_1k_screenshot")
        let jpeg = try XCTUnwrap(img.jpegData(compressionQuality: 0.9))
        store.saveDevPlanSource(p.id, imageJpeg: jpeg)
        store.updateDevPlan(p.id) { dp in
            dp.areaLabels = [AreaLabel(value: 10.29, point: CGPoint(x: 10, y: 10))]
            dp.areaLabelsKey = dp.labelsKey
            dp.planTotalM2 = 41.36
            dp.seenTraceCoach = true
        }
        store.saveDevPlanSource(p.id, imageJpeg: jpeg)
        let dp = try XCTUnwrap(store.projects.first { $0.id == p.id }?.devPlan)
        XCTAssertNil(dp.areaLabels)
        XCTAssertNil(dp.areaLabelsKey)
        XCTAssertNil(dp.planTotalM2)
        XCTAssertNil(dp.seenTraceCoach)
    }

    func testPointInPolygonLShape() {
        let l = [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 40),
                 CGPoint(x: 40, y: 40), CGPoint(x: 40, y: 100), CGPoint(x: 0, y: 100)]
        XCTAssertTrue(DevPlanOCR.pointInPolygon(CGPoint(x: 20, y: 80), l))
        XCTAssertFalse(DevPlanOCR.pointInPolygon(CGPoint(x: 80, y: 80), l))
    }
}
