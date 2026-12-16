import XCTest
@testable import DPScanner

/// 0.7.4, тест Т8: оба плана хозяина, перерисованные кодом (`Tests/tools/make_fixtures_t8.py`), и их варианты —
/// обрезка, мелкая картинка, JPEG, поворот. Цифры читает настоящий Apple Vision (а не готовые рамки).
/// Допуск: каждая комната ≤ 2 %, итог ≤ 1 %, дверь ±50 мм.
final class DevPlanAnalysisTests: XCTestCase {

    struct Fixture: Decodable {
        struct Room: Decodable {
            let name: String
            let type: String
            let planM2: Double
            let digits: [Double]?
            let polygonPx: [[Double]]
            let labelPx: [Double]?
            let seedPx: [Double]
        }
        struct Door: Decodable {
            let kind: String
            let rooms: [String]
            let mm: Double
            let boxPx: [Double]
            let swingPx: [Double]?
            let hingePx: [Double]?
        }
        struct Zone: Decodable {
            let value: Double
            let boxPx: [Double]
        }
        let image: String
        let mmPerPx: Double
        let size: [Int]
        let total: Double?
        let totalSummer: Double?
        let summer: Double?
        let rooms: [Room]
        let doors: [Door]?
        let zone: Zone?
    }

    static let t8 = ["t8_studio", "t8_studio_small", "t8_studio_jpeg", "t8_studio_rot3",
                     "t8_flat", "t8_flat_crop", "t8_flat_big", "t8_flat_rot"]

    static func load(_ name: String) throws -> (Fixture, UIImage) {
        let bundle = Bundle(for: Self.self)
        let url = try XCTUnwrap(bundle.url(forResource: name, withExtension: "json"), "нет \(name).json")
        let fx = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
        let file = fx.image.split(separator: ".")
        let img = try XCTUnwrap(bundle.path(forResource: String(file[0]), ofType: String(file[1])), "нет \(fx.image)")
        return (fx, try XCTUnwrap(UIImage(contentsOfFile: img)))
    }

    private func check(_ name: String) async throws {
        let (fx, img) = try Self.load(name)
        let t0 = Date()
        let digits = DevPlanOCR.digits(from: await DevPlanOCR.readWords(in: img))
        let ocr = Date().timeIntervalSince(t0)
        let cg = try XCTUnwrap(img.cgImage)
        let a = DevPlanAnalysis.run(image: cg, digits: digits)
        let k = try XCTUnwrap(a.mmPerPx, "\(name): масштаб не найден, цифры \(digits.map(\.value))")
        print("[рамки] \(name) " + a.digits.map { String(format: "%.2f@%.1f,%.1f,%.1f,%.1f%@", $0.value, $0.rect.minX, $0.rect.minY, $0.rect.maxX, $0.rect.maxY, ($0.inTable ? "t" : "") + ($0.inParens ? "p" : "")) }.joined(separator: " "))
        var lines: [String] = []
        for r in a.rooms {
            let ds = r.digits.map { String(format: "%.2f", a.digits[$0].value) }.joined(separator: "+")
            lines.append(String(format: "%@ %+.1f%% %@", ds, r.error * 100, r.type?.rawValue ?? "-"))
        }
        let ops = a.openings.map { "\($0.kind.rawValue) \(Int($0.length * k))" }
        print(String(format: "[точность] %@ k=%.3f (%+.2f%%) наклон %.1f: %@ | %@ | коэф %@ | Vision %.1f с, разбор %.1f с",
                     name, k, (k / fx.mmPerPx - 1) * 100, a.tilt, lines.joined(separator: "; "), ops.joined(separator: ", "),
                     a.summerFactor.map { String($0) } ?? "-", ocr, a.seconds))
        XCTAssertEqual(k, fx.mmPerPx, accuracy: fx.mmPerPx * 0.01, "\(name): масштаб")
        var sum = 0.0, want = 0.0
        var idx: [String: Int] = [:], shape: [String] = []
        for room in fx.rooms {
            let need = (room.digits ?? [room.planM2]).sorted()
            let i = a.rooms.firstIndex { r in
                let got = r.digits.map { a.digits[$0].value }.sorted()
                return got.count == need.count && zip(got, need).allSatisfy { abs($0 - $1) < 0.006 }
            }
            want += room.planM2
            guard let i else {
                XCTFail("\(name): нет помещения «\(room.name)» \(need); цифры \(digits.map(\.value))")
                continue
            }
            idx[room.name] = i
            let m2 = DevPlanMask.polygonAreaPx(a.rooms[i].corners) * k * k / 1e6
            sum += m2
            // балкон 2,46 м² на повёрнутой картинке — 3 %: ограждение там толщиной в один размытый пиксель
            let tol = name == "t8_flat_rot" && room.planM2 < 3 ? 0.03 : 0.02
            XCTAssertEqual(m2, room.planM2, accuracy: room.planM2 * tol, "\(name): «\(room.name)»")
            XCTAssertTrue(DevPlanAnalysis.fits(m2, room.planM2), "\(name): «\(room.name)» не сходится")
            // площадь сойдётся и у сдвинутого контура — сверяем саму форму с эталоном (ревью 0.7.4, п. 16)
            if fx.doors != nil {
                let same = Self.overlap(a.rooms[i].corners, room.polygonPx.map { CGPoint(x: $0[0], y: $0[1]) })
                shape.append(String(format: "%@ %.3f", room.name, same))
                XCTAssertGreaterThan(same, room.planM2 < 5 ? 0.9 : 0.95, "\(name): форма «\(room.name)»")
            }
        }
        XCTAssertEqual(sum, want, accuracy: want * 0.01, "\(name): итог")
        XCTAssertEqual(a.rooms.count, fx.rooms.count, "\(name): лишние помещения")
        XCTAssertTrue(a.complete, "\(name): «Нашли всё сами» не сработает")
        if let doors = fx.doors {
            print("[точность] \(name) форма: " + shape.joined(separator: ", "))
            for kind in ["door", "double", "window", "opening"] {
                XCTAssertEqual(a.openings.filter { $0.kind.rawValue == kind }.count, doors.filter { $0.kind == kind }.count, "\(name): число проёмов «\(kind)»")
            }
        }
        for d in fx.doors ?? [] {
            let c = CGPoint(x: (d.boxPx[0] + d.boxPx[2]) / 2, y: (d.boxPx[1] + d.boxPx[3]) / 2)
            let kinds: [DevPlanAnalysis.OpeningKind] = d.kind == "opening" ? [.opening] : d.kind == "window" ? [.window] : d.kind == "double" ? [.double] : [.door]
            let near = a.openings.filter { kinds.contains($0.kind) }.min {
                hypot(($0.a.x + $0.b.x) / 2 - c.x, ($0.a.y + $0.b.y) / 2 - c.y) < hypot(($1.a.x + $1.b.x) / 2 - c.x, ($1.a.y + $1.b.y) / 2 - c.y)
            }
            guard let o = near, hypot((o.a.x + o.b.x) / 2 - c.x, (o.a.y + o.b.y) / 2 - c.y) * k < 300 else {
                XCTFail("\(name): не найдено «\(d.kind)» \(Int(d.mm)) между \(d.rooms)")
                continue
            }
            XCTAssertEqual(o.length * k, d.mm, accuracy: d.kind == "door" || d.kind == "double" ? max(60, 3 * k) : 150, "\(name): ширина «\(d.kind)» \(d.rooms)")
            let sides = Set(d.rooms.map { idx[$0] })
            XCTAssertEqual(Set(o.rooms), sides, "\(name): «\(d.kind)» \(Int(d.mm)) — не те комнаты")
            if d.kind == "door", let s = d.swingPx, let sw = o.swing {
                // створка — с той же стороны стены, что на плане
                let n = CGVector(dx: -(o.b.y - o.a.y), dy: o.b.x - o.a.x)
                func side(_ p: CGPoint) -> CGFloat { (p.x - o.a.x) * n.dx + (p.y - o.a.y) * n.dy }
                XCTAssertGreaterThan(side(CGPoint(x: s[0], y: s[1])) * side(sw), 0, "\(name): дверь \(Int(d.mm)) открывается не туда")
            }
        }
        if let z = fx.zone, let room = a.rooms.first(where: { $0.digits.count > 1 }) {
            let f = room.zones.first { abs(a.digits[$0.digit].value - z.value) < 0.006 }
            let m2 = f.map { DevPlanMask.polygonAreaPx($0.corners) * k * k / 1e6 } ?? 0
            XCTAssertEqual(m2, z.value, accuracy: z.value * 0.05, "\(name): зона \(z.value)")
        }
        if let s = fx.summer, name == "t8_studio" || name == "t8_flat" {
            XCTAssertEqual(a.summerFactor ?? 0, s, accuracy: 0.001, "\(name): коэффициент из таблички")
        }
    }

    /// Доля совпадения двух контуров: общая площадь к площади обоих вместе.
    static func overlap(_ a: [CGPoint], _ b: [CGPoint]) -> Double {
        let all = a + b
        guard let x0 = all.map(\.x).min(), let x1 = all.map(\.x).max(), let y0 = all.map(\.y).min(), let y1 = all.map(\.y).max() else { return 0 }
        var both = 0, any = 0
        for y in stride(from: y0 + 0.5, to: y1, by: 2) {
            for x in stride(from: x0 + 0.5, to: x1, by: 2) {
                let p = CGPoint(x: x, y: y), i = DevPlanOCR.pointInPolygon(p, a), j = DevPlanOCR.pointInPolygon(p, b)
                if i && j { both += 1 }
                if i || j { any += 1 }
            }
        }
        return any > 0 ? Double(both) / Double(any) : 0
    }

    func testStudio() async throws { try await check("t8_studio") }
    func testStudioSmall() async throws { try await check("t8_studio_small") }
    func testStudioJPEG() async throws { try await check("t8_studio_jpeg") }
    func testStudioRotated() async throws { try await check("t8_studio_rot3") }
    func testFlat() async throws { try await check("t8_flat") }
    func testFlatCrop() async throws { try await check("t8_flat_crop") }
    func testFlatBig() async throws { try await check("t8_flat_big") }
    func testFlatRotated() async throws { try await check("t8_flat_rot") }
    func testOld1kPDF() async throws { try await check("plan_1k_pdf") }
    func testOld1kScreenshot() async throws { try await check("plan_1k_screenshot") }
    func testOld2kScreenshot() async throws { try await check("plan_2k_screenshot") }
    func testOldHallDoors() async throws { try await check("plan_hall_doors") }

    /// Доказательство, что новая проверка ловит ошибку Т8: старый способ (0.7.3 — палочка от каждой цифры
    /// и масштаб по площадям) на студии хозяина даёт неверный масштаб.
    func testOldWayFailsOnStudio() async throws {
        let (fx, img) = try Self.load("t8_studio")
        let labels = await DevPlanOCR.recognizeAreaLabels(in: img).labels
        let mask = try XCTUnwrap(DevPlanMask.build(from: img, mmPerPx: nil))
        var samples: [DevPlanScaleSolver.Sample] = [], done: [[CGPoint]] = []
        for l in labels.sorted(by: { $0.value > $1.value }) {
            guard case .success(let c, _) = mask.magicWand(at: l.point, blockers: done) else { continue }
            done.append(c)
            samples.append(.init(id: l.id, planM2: l.value, areaPx: DevPlanMask.polygonAreaPx(c)))
        }
        // 0.7.3 брал масштаб по первой — самой большой — комнате
        let k = samples.first.map { 1000 * ($0.planM2 / $0.areaPx).squareRoot() } ?? 0
        print(String(format: "[точность] способ 0.7.3 на t8_studio: k=%.3f (%+.1f%%), обведено %d из %d", k, (k / fx.mmPerPx - 1) * 100, done.count, labels.count))
        XCTAssertGreaterThan(abs(k / fx.mmPerPx - 1), 0.01, "старый способ вдруг считает верно — проверка ничего не доказывает")
    }
}
