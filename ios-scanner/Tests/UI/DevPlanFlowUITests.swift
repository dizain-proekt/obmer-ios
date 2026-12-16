import PDFKit
import SceneKit
import XCTest

/// 0.7.4: оба плана хозяина (перерисованы кодом) проходят целиком — от обрезки до файлов экспорта.
/// Проверяем то, на что хозяин наткнулся в тесте Т8: план не двигается под пальцем, угол и стена остаются там,
/// где их отпустили, каждая кнопка выполняет обещанное, двери нужной ширины, итог как в табличке застройщика.
/// Снимок на каждом шаге — вложением и в папку `SCREENSHOT_DIR`.
final class DevPlanFlowUITests: XCTestCase {

    private var app: XCUIApplication!
    private var step = 0
    private var fx: Fixture!
    private var dir: URL!
    private var prefix = ""

    struct Fixture: Decodable {
        struct Room: Decodable { let name: String; let type: String; let planM2: Double; let polygonPx: [[Double]] }
        struct Door: Decodable { let kind: String; let mm: Double; let boxPx: [Double] }
        let image: String
        let size: [Int]
        let total: Double
        let totalSummer: Double
        let rooms: [Room]
        let doors: [Door]
    }

    private func launch(_ name: String) throws {
        continueAfterFailure = false
        prefix = name
        let bundle = Bundle(for: Self.self)
        fx = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: XCTUnwrap(bundle.url(forResource: name, withExtension: "json"))))
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("obmer-" + UUID().uuidString)
        app = XCUIApplication()
        app.launchArguments = ["-uiTest", "-exportFormats", "pdf,dxf,usdz,obj,glb,json"]
        app.launchEnvironment["UITEST_PLAN"] = try XCTUnwrap(bundle.path(forResource: name, ofType: "png"))
        app.launchEnvironment["UITEST_DIR"] = dir.path
        app.launch()
        // с самого начала: «Какая квартира?» → «Строится» → «Фото»
        let mode = app.buttons["start.underConstruction"]
        XCTAssertTrue(mode.waitForExistence(timeout: 20), "нет первого экрана")
        mode.tap()
        let photo = app.buttons["source.photo"]
        XCTAssertTrue(photo.waitForExistence(timeout: 8), "нет экрана «Откуда план»")
        XCTAssertFalse(objects().contains { $0.pathExtension == "json" }, "объект создан раньше, чем выбран план")
        photo.tap()
    }

    /// Файлы папки «Объекты».
    private func objects() -> [URL] {
        (FileManager.default.enumerator(at: dir.appendingPathComponent("Объекты"), includingPropertiesForKeys: nil)?.allObjects ?? []).compactMap { $0 as? URL }
    }

    /// Касание по месту кнопки: рядом с нижним краем XCTest пытается её прокрутить и падает, хотя она видна.
    private func press(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
        let b = app.buttons[id].firstMatch
        XCTAssertTrue(b.waitForExistence(timeout: 5), "нет кнопки \(id)", file: file, line: line)
        XCTAssertTrue(app.windows.firstMatch.frame.contains(b.frame), "кнопка \(id) за краем экрана", file: file, line: line)
        // по месту на экране: XCTest не пытается прокрутить к кнопке, которая и так видна
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: b.frame.midX, dy: b.frame.midY)).tap()
    }

    // MARK: Помощники

    private var shotsDir: URL? {
        guard let d = ProcessInfo.processInfo.environment["SCREENSHOT_DIR"], !d.isEmpty else { return nil }
        try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
        return URL(fileURLWithPath: d)
    }

    private func shot(_ name: String) {
        step += 1
        let title = String(format: "%@_%02d_%@", prefix, step, name), s = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: s)
        a.name = title
        a.lifetime = .keepAlways
        add(a)
        if let d = shotsDir { try? s.pngRepresentation.write(to: d.appendingPathComponent(title + ".png")) }
    }

    private var plan: XCUIElement { app.descendants(matching: .any)["trace.plan"].firstMatch }
    private func pause(_ t: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(t)) }

    private func state() -> [String: String] {
        let e = app.descendants(matching: .any)["trace.state"].firstMatch
        guard e.exists else { return [:] }
        var out: [String: String] = [:]
        for part in ((e.value as? String) ?? "").split(separator: ";") {
            let kv = part.split(separator: ":", maxSplits: 1)
            if kv.count == 2 { out[String(kv[0])] = String(kv[1]) }
        }
        return out
    }

    @discardableResult
    private func wait(_ t: TimeInterval, _ what: String, file: StaticString = #filePath, line: UInt = #line,
                      _ ok: ([String: String]) -> Bool) -> [String: String] {
        let end = Date().addingTimeInterval(t)
        var s = state()
        while Date() < end {
            s = state()
            if ok(s) { return s }
            pause(0.2)
        }
        shot("ne_dozhdalis")
        XCTFail("не дождались: \(what). Сейчас: \(s)", file: file, line: line)
        return s
    }

    private func waitCard(_ c: String, _ t: TimeInterval = 15, file: StaticString = #filePath, line: UInt = #line) {
        wait(t, "карточка \(c)", file: file, line: line) { $0["card"] == c }
        noDeadEnds(file: file, line: line)
    }

    private func pt(_ s: String) -> CGPoint? {
        let v = s.split(separator: ",").compactMap { Double($0) }
        return v.count == 2 ? CGPoint(x: v[0], y: v[1]) : nil
    }

    private func corners(_ s: [String: String]) -> [CGPoint] { (s["corners"] ?? "").split(separator: "|").compactMap { pt(String($0)) } }
    private func scale(_ s: [String: String]) -> CGFloat { CGFloat(Double(s["k"] ?? "") ?? 1) }
    private func len(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

    /// Точка картинки → точка экрана внутри плана.
    private func screen(_ p: CGPoint, _ s: [String: String]) -> CGPoint {
        let k = scale(s), c = pt(s["c"] ?? "") ?? .zero, z = pt(s["size"] ?? "") ?? .zero
        return CGPoint(x: (p.x - c.x) * k + z.x / 2, y: (p.y - c.y) * k + z.y / 2)
    }

    private func at(_ p: CGPoint) -> XCUICoordinate { plan.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: p.x, dy: p.y)) }

    /// Карточка не заводит в тупик: нет фраз из теста Т8 и главная кнопка живая.
    private func noDeadEnds(file: StaticString = #filePath, line: UInt = #line) {
        for id in ["trace.hint", "trace.title"] {
            let e = app.staticTexts[id].firstMatch
            guard e.exists else { continue }
            let text = e.label
            for bad in ["в рамке", "Слишком узко", "асштаб", "Не нашли стены", "Сначала"] where text.contains(bad) {
                XCTFail("тупиковая фраза: \(text)", file: file, line: line)
            }
        }
        let b = app.buttons["trace.primary"].firstMatch
        if b.exists { XCTAssertTrue(b.isEnabled, "главная кнопка «\(b.label)» не работает", file: file, line: line) }
    }

    private func primary() { app.buttons["trace.primary"].firstMatch.tap() }
    private func secondary() { app.buttons["trace.secondary"].firstMatch.tap() }

    /// «•••» комнаты — касанием по месту: у меню рядом с краем карточки XCTest иначе пытается прокрутить экран.
    private func roomMenu(file: StaticString = #filePath, line: UInt = #line) {
        let b = app.buttons["trace.roomMenu"].firstMatch
        XCTAssertTrue(b.waitForExistence(timeout: 5), "нет меню комнаты", file: file, line: line)
        b.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        pause(0.6)
    }

    private func openCrop() {
        let next = app.buttons["crop.next"]
        XCTAssertTrue(next.waitForExistence(timeout: 25), "обрезка не открылась сама")
        let hint = app.descendants(matching: .any)["crop.hint"].firstMatch
        // Ждём конца поиска, а не секунд: чтение текста в симуляторе занимает 12–22 с (на телефоне есть нейромодуль).
        // Проверка прежняя: поиск закончился — рамка обязана найтись сама.
        let start = Date()
        while Date().timeIntervalSince(start) < 90, hint.label.isEmpty || hint.label.contains("Ищу план") { pause(0.3) }
        print("АВТОРАМКА: \(String(format: "%.1f", Date().timeIntervalSince(start))) с")
        XCTAssertTrue(hint.label.contains("Рамку поставили сами"), "рамка не нашлась сама: \(hint.label)")
        pause(0.5)
        shot("obrezka")
        next.tap()
        XCTAssertTrue(plan.waitForExistence(timeout: 15))
    }

    /// Тянем и ждём на месте: палец отрывается не на ходу.
    private func drag(_ a: CGPoint, _ b: CGPoint) {
        at(a).press(forDuration: 0.15, thenDragTo: at(b), withVelocity: .slow, thenHoldForDuration: 0.4)
    }

    private func camera(_ s: [String: String]) -> String { "\(s["k"] ?? "") \(s["c"] ?? "") \(s["size"] ?? "")" }

    /// Угол: берём в стороне от его центра и ведём внутрь комнаты. Он сдвигается ровно на путь пальца (±2 pt),
    /// к пальцу не прыгает, после отпускания стоит, а план и карточка не двигаются.
    private func checkCorner(file: StaticString = #filePath, line: UInt = #line) throws {
        let s0 = state(), c0 = corners(s0), k = scale(s0), n = c0.count
        XCTAssertGreaterThanOrEqual(n, 4, "\(s0)", file: file, line: line)
        // угол, у которого обе стороны длинные: рядом нет другой ручки
        let short = c0.indices.map { i in min(len(c0[i], c0[(i + 1) % n]), len(c0[i], c0[(i + n - 1) % n])) }
        let i = try XCTUnwrap(short.indices.max { short[$0] < short[$1] })
        let p = screen(c0[i], s0), a = screen(c0[(i + 1) % n], s0), b = screen(c0[(i + n - 1) % n], s0)
        let dx: CGFloat = (abs(a.x - p.x) > abs(b.x - p.x) ? a.x : b.x) > p.x ? 37 : -37
        let dy: CGFloat = (abs(a.y - p.y) > abs(b.y - p.y) ? a.y : b.y) > p.y ? 23 : -23
        let from = CGPoint(x: p.x + (dx > 0 ? 7 : -7), y: p.y + (dy > 0 ? 7 : -7))
        // касание ничего не двигает
        at(from).tap()
        pause(0.5)
        let s1 = state()
        XCTAssertEqual(corners(s1), c0, "касание сдвинуло угол", file: file, line: line)
        XCTAssertEqual(camera(s1), camera(s0), "план сдвинулся от касания", file: file, line: line)
        shot("ugol_kasanie")
        drag(from, CGPoint(x: from.x + dx, y: from.y + dy))
        let c2 = corners(state())
        pause(1.2)
        let s3 = state(), c3 = corners(s3)
        shot("ugol_posle")
        XCTAssertEqual(c2, c3, "угол сдвинулся сам после отпускания", file: file, line: line)
        XCTAssertEqual(camera(s3), camera(s0), "план сдвинулся под пальцем", file: file, line: line)
        XCTAssertEqual(c3.count, n, file: file, line: line)
        let got = CGVector(dx: (c3[i].x - c0[i].x) * k, dy: (c3[i].y - c0[i].y) * k)
        print("[точность] \(prefix) угол: палец на (\(Int(dx)), \(Int(dy))) pt, угол на (\(String(format: "%.1f, %.1f", got.dx, got.dy))) pt")
        XCTAssertEqual(got.dx, dx, accuracy: 2, "угол не там, где отпустили", file: file, line: line)
        XCTAssertEqual(got.dy, dy, accuracy: 2, "угол не там, где отпустили", file: file, line: line)
        secondary()                                          // «Отменить»
        wait(4, "«Отменить» вернуло угол", file: file, line: line) { corners($0) == c0 }
    }

    /// Самая длинная стена комнаты: номер, середина на экране, вертикальна ли и сторона «внутрь».
    private func longWall(_ s: [String: String]) -> (i: Int, mid: CGPoint, vertical: Bool, inward: CGFloat)? {
        let c = corners(s), n = c.count
        guard n >= 4 else { return nil }
        let ls = c.indices.map { len(c[$0], c[($0 + 1) % n]) }
        guard let i = ls.indices.max(by: { ls[$0] < ls[$1] }) else { return nil }
        let a = screen(c[i], s), b = screen(c[(i + 1) % n], s), m = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        let o = screen(CGPoint(x: c.map(\.x).reduce(0, +) / CGFloat(n), y: c.map(\.y).reduce(0, +) / CGFloat(n)), s)
        let v = abs(a.x - b.x) < abs(a.y - b.y)
        return (i, m, v, (v ? o.x > m.x : o.y > m.y) ? 1 : -1)
    }

    /// Стена целиком: углы остаются прямыми, сдвиг равен пути пальца.
    private func checkWall(file: StaticString = #filePath, line: UInt = #line) throws {
        let s0 = state(), c0 = corners(s0), k = scale(s0), n = c0.count, w = try XCTUnwrap(longWall(s0)), d = 30 * w.inward
        drag(w.mid, CGPoint(x: w.mid.x + (w.vertical ? d : 0), y: w.mid.y + (w.vertical ? 0 : d)))
        pause(0.5)
        let s1 = state(), c1 = corners(s1)
        shot("stena_posle")
        let hint = app.descendants(matching: .any)["trace.hint"].firstMatch.label
        XCTAssertTrue(hint.contains("Не хватает"), "стену сдвинули, а подсказка осталась от прошлого жеста: «\(hint)»", file: file, line: line)
        XCTAssertEqual(c1.count, n, "у стены появились лишние углы", file: file, line: line)
        XCTAssertEqual(camera(s1), camera(s0), "план сдвинулся под пальцем", file: file, line: line)
        for j in [w.i, (w.i + 1) % n] {
            let x = (c1[j].x - c0[j].x) * k, y = (c1[j].y - c0[j].y) * k
            XCTAssertEqual(w.vertical ? x : y, d, accuracy: 2, "стена не там, где отпустили", file: file, line: line)
            XCTAssertEqual(w.vertical ? y : x, 0, accuracy: 1, "стена стала косой", file: file, line: line)
        }
        secondary()
        wait(4, "«Отменить» вернуло стену", file: file, line: line) { corners($0) == c0 }
    }

    private func ops(_ s: [String: String]) -> [[String]] {
        (s["ops"] ?? "").split(separator: "|").map { $0.split(separator: "@").map(String.init) }.filter { $0.count == 4 }
    }

    /// Двери и окна встали сами: столько же и той же ширины, что на плане. Поворот двери отменяется.
    private func checkDoors() throws {
        let s = wait(8, "двери встали сами") { $0["card"] == "doors" && !($0["ops"] ?? "").isEmpty }
        pause(0.4)
        shot("dveri_sami")
        noDeadEnds()
        print("[точность] \(prefix) проёмы: \(s["ops"] ?? "")")
        let found = ops(s)
        for (kind, names) in [("door", ["door", "double"]), ("opening", ["opening"])] {
            let want = fx.doors.filter { names.contains($0.kind) }.map(\.mm).sorted()
            let got = found.filter { $0[0] == kind }.compactMap { Double($0[1]) }.sorted()
            XCTAssertEqual(got.count, want.count, "\(kind): \(got) вместо \(want)")
            for (g, w) in zip(got, want) { XCTAssertEqual(g, w, accuracy: kind == "door" ? 70 : 150, "\(kind): ширина") }
        }
        XCTAssertEqual(found.filter { $0[0] == "window" }.count, fx.doors.filter { $0.kind == "window" }.count, "окна: \(found)")
        let i = try XCTUnwrap(found.firstIndex { $0[0] == "door" && (Double($0[1]) ?? 0) < 1100 }), c = try XCTUnwrap(pt(found[i][2]))
        at(screen(c, s)).tap()
        waitCard("opening")
        shot("dver_vybrana")
        at(screen(c, state())).tap()
        wait(4, "дверь открывается по-другому") { let o = ops($0); return o.count == found.count && o[i][3] != found[i][3] }
        shot("dver_povernuta")
        secondary()
        wait(4, "«Отменить» вернуло дверь") { $0["ops"] == s["ops"] }
        noDeadEnds()
    }

    /// Закрыть полноэкранный просмотр.
    private func close() {
        for t in ["Готово", "Закрыть", "Назад", "Объект"] {
            let b = app.navigationBars.buttons[t].firstMatch
            if b.exists { return b.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        }
        app.navigationBars.buttons.element(boundBy: 0).tap()
    }

    /// Высота → объект → план → 3D → файлы; цифры в данных — как в табличке застройщика.
    private func finishAndExport() throws {
        primary()
        waitCard("height")
        // 2,80, а не то, что стоит само: высота должна дойти до объекта, файлов и 3D (ревью 0.7.4, п. 9)
        press("ceiling.preset.280")
        pause(0.3)
        shot("vysota")
        primary()
        let send = app.buttons["project.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 15), "нет экрана объекта")
        pause(1.2)
        shot("obekt")
        XCTAssertFalse(app.buttons["project.fixRoom"].exists, "комната не сходится при верной обводке")
        press("project.plan")
        pause(1.5)
        shot("plan")
        close()
        XCTAssertTrue(send.waitForExistence(timeout: 10))
        pause(1)
        press("project.3d")
        pause(5)
        shot("3d")
        close()
        XCTAssertTrue(send.waitForExistence(timeout: 10))
        pause(1)
        app.swipeUp()
        pause(0.5)
        shot("obekt_nizhe")
        send.tap()
        let go = app.buttons["export.send"]
        XCTAssertTrue(go.waitForExistence(timeout: 6), "вместо отправки вопрос, хотя итог верный")
        pause(0.5)
        shot("chto_otpravit")
        go.tap()
        var json: URL?, pdf: URL?
        let end = Date().addingTimeInterval(40)
        while Date() < end, json == nil || pdf == nil {
            pause(0.5)
            let walk = FileManager.default.enumerator(at: dir.appendingPathComponent("Экспорт"), includingPropertiesForKeys: nil)
            let all = (walk?.allObjects ?? []).compactMap { $0 as? URL }
            json = all.first { $0.pathExtension == "json" }
            pdf = all.first { $0.pathExtension == "pdf" }
        }
        pause(2)
        shot("podelitsya")
        if let p = pdf {
            let a = XCTAttachment(contentsOfFile: p)
            a.name = prefix + "_plan.pdf"
            a.lifetime = .keepAlways
            add(a)
            if let d = shotsDir { try? FileManager.default.copyItem(at: p, to: d.appendingPathComponent(prefix + ".pdf")) }
        }
        let url = try XCTUnwrap(json, "файл данных не появился")
        if let d = shotsDir { try? FileManager.default.copyItem(at: url, to: d.appendingPathComponent(prefix + "_data.json")) }
        let doc = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let saved = try XCTUnwrap(objects().first { $0.lastPathComponent == "project.json" }, "объект не сохранён")
        let project = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: saved)) as? [String: Any])
        let dp = try XCTUnwrap(project["devPlan"] as? [String: Any])
        XCTAssertEqual(dp["ceiling"] as? Double ?? 0, 2.8, accuracy: 0.001, "высота в объекте")
        XCTAssertEqual(dp["ceilingIsDefault"] as? Bool, false)
        let ceiling = try XCTUnwrap(doc["ceiling"] as? [String: Any], "в файле данных нет высоты")
        XCTAssertEqual(ceiling["m"] as? Double ?? 0, 2.8, accuracy: 0.001, "высота в файле данных")
        XCTAssertEqual(ceiling["source"] as? String, "user")
        for w in try XCTUnwrap(doc["walls"] as? [[String: Any]]) {
            XCTAssertEqual((w["dimensions"] as? [Double])?[1] ?? 0, 2.8, accuracy: 0.001, "высота стены")
        }
        let text = PDFDocument(url: try XCTUnwrap(pdf, "PDF не появился"))?.string ?? ""
        XCTAssertTrue(text.contains("2,80") || text.contains("2800"), "в PDF нет высоты 2,80")
        XCTAssertFalse(text.contains("2,70"), "в PDF осталась высота 2,70")
        try checkModels()
        let area = try XCTUnwrap(doc["area"] as? [String: Any])
        XCTAssertEqual(area["roomsM2"] as? Double ?? 0, fx.total, accuracy: 0.02, "площадь без балкона")
        XCTAssertEqual(area["totalM2"] as? Double ?? 0, fx.totalSummer, accuracy: 0.02, "итог")
        let rooms = try XCTUnwrap(doc["rooms"] as? [[String: Any]])
        XCTAssertEqual(rooms.compactMap { $0["areaM2"] as? Double }.sorted(), fx.rooms.map(\.planM2).sorted())
        for r in rooms {
            let c = r["contourM2"] as? Double ?? 0, p = r["planM2"] as? Double ?? 1, name = r["name"] as? String ?? "", type = r["type"] as? String ?? ""
            print("[точность] \(prefix) \(name) (\(type)): по обводке \(String(format: "%.2f, на плане %.2f (%+.1f%%)", c, p, (c / p - 1) * 100))")
            XCTAssertEqual(c, p, accuracy: max(0.03 * p, 0.1), name)
        }
    }

    /// 3D-файлы: модель 2,80 м высотой, чертёж непустой. Файлы — в артефакты прогона.
    private func checkModels() throws {
        let walk = FileManager.default.enumerator(at: dir.appendingPathComponent("Экспорт"), includingPropertiesForKeys: nil)
        let all = (walk?.allObjects ?? []).compactMap { $0 as? URL }
        print("[точность] \(prefix) файлы: \(all.map(\.lastPathComponent).joined(separator: ", "))")
        for u in all where !u.hasDirectoryPath {
            if let d = shotsDir { try? FileManager.default.copyItem(at: u, to: d.appendingPathComponent(prefix + "_" + u.lastPathComponent)) }
        }
        for ext in ["usdz", "obj"] {
            guard let u = all.first(where: { $0.pathExtension == ext }) else { XCTFail("нет файла \(ext)"); continue }
            let (lo, hi) = try SCNScene(url: u, options: nil).rootNode.boundingBox
            print("[точность] \(prefix) \(ext): \(hi.x - lo.x) × \(hi.y - lo.y) × \(hi.z - lo.z)")
            XCTAssertEqual(Double(hi.y - lo.y), 2.8, accuracy: 0.25, "высота модели \(ext)")
        }
        for ext in ["dxf", "glb"] { XCTAssertTrue(all.contains { $0.pathExtension == ext }, "нет файла \(ext)") }
    }

    // MARK: Сценарии

    /// Студия: 14,23 + 5,06 — одно помещение, всё находится само.
    func testStudioFoundByItself() throws {
        try launch("t8_studio")
        openCrop()
        waitCard("ask", 40)
        shot("dve_ploshchadi")
        press("ask.one")
        waitCard("overview")
        pause(0.5)
        shot("nashli_sami")
        let title = app.staticTexts["trace.title"].firstMatch.label
        XCTAssertEqual(title, "Нашли 3 помещения")
        // открываем кухню-гостиную, правим и возвращаем
        press("trace.chip.19,3")
        waitCard("room")
        pause(0.6)
        shot("komnata")
        try checkCorner()
        try checkWall()
        primary()
        waitCard("overview")
        primary()                                            // «Всё верно»
        try checkDoors()
        try finishAndExport()
    }

    /// Квартира: по одной комнате, «Рамка» и «По углам», несходящаяся комната, выход и возврат.
    func testFlatOneByOne() throws {
        try launch("t8_flat")
        openCrop()
        waitCard("overview", 40)
        pause(0.5)
        shot("nashli_sami")
        let title = app.staticTexts["trace.title"].firstMatch.label
        XCTAssertEqual(title, "Нашли \(fx.rooms.count) помещений")
        XCTAssertTrue(app.descendants(matching: .any)["trace.ok"].firstMatch.exists, "итог верный, а «сходится» нет")
        secondary()                                          // «По одной»
        waitCard("list")
        shot("po_odnoy")
        for n in 0..<fx.rooms.count {
            let next = try XCTUnwrap((state()["undone"] ?? "").split(separator: "|").first.map(String.init))
            let label = app.buttons["trace.primary"].firstMatch.label
            XCTAssertTrue(label.contains(next.replacingOccurrences(of: ".", with: ",")), "кнопка «\(label)», а следующая \(next)")
            primary()
            waitCard("room", 20)
            pause(0.5)
            if n == 0 {
                shot("komnata")
                try checkCorner()
                try checkWall()
            }
            if n == 1 { try methodsAndMismatch() } else { primary() }
            wait(8, "комната \(n + 1) сохранилась") { ($0["rooms"] ?? "").split(separator: "|").count == n + 1 && $0["card"] != "room" }
            noDeadEnds()
            XCTAssertFalse((state()["undone"] ?? "").split(separator: "|").map(String.init).contains(next), "«Обвести \(next)» осталась после обводки")
            if n == 2 {
                shot("tri_gotovy")
                // ушли на экран объекта и вернулись — всё на месте
                press("trace.back")
                let again = app.descendants(matching: .any)["project.trace"].firstMatch
                XCTAssertTrue(again.waitForExistence(timeout: 10))
                pause(0.8)
                shot("obekt_ne_zakonchen")
                let main = app.buttons["project.main"].firstMatch
                XCTAssertTrue(main.label.hasPrefix("Обвести "), "обведено 3 из 6, а главная кнопка — «\(main.label)»")
                XCTAssertFalse(app.buttons["project.send"].exists, "обведено не всё, а главная кнопка — «Отправить»")
                again.tap()
                wait(40, "комнаты после возврата") { ($0["rooms"] ?? "").split(separator: "|").count == n + 1 && $0["card"] == "list" }
            }
        }
        waitCard("done")
        pause(0.4)
        shot("vse_gotovy")
        XCTAssertTrue(app.descendants(matching: .any)["trace.ok"].firstMatch.exists, "итог верный, а «сходится» нет")
        let rooms = state()["rooms"] ?? ""
        XCTAssertFalse(rooms.contains("@off@"), "верно обведённая комната не сходится: \(rooms)")
        primary()
        try checkDoors()
        try finishAndExport()
    }

    /// Вторая комната: рамка, по углам (и отмена), потом нарочно не та площадь.
    private func methodsAndMismatch() throws {
        let c0 = corners(state())
        roomMenu()
        app.buttons["Способ: рамка или по углам"].firstMatch.tap()
        press("trace.method.box")
        wait(4, "рамка из четырёх углов") { corners($0).count == 4 }
        pause(0.4)
        shot("ramka")
        press("trace.method.points")
        pause(0.5)
        shot("po_uglam")
        for _ in 0..<2 {
            secondary()
            pause(0.4)
        }
        wait(4, "«Отменить» вернуло комнату") { corners($0) == c0 }
        pause(0.5)
        // стена на 40 pt внутрь — площадь не сходится
        let w = try XCTUnwrap(longWall(state())), d = 40 * w.inward
        drag(w.mid, CGPoint(x: w.mid.x + (w.vertical ? d : 0), y: w.mid.y + (w.vertical ? 0 : d)))
        pause(0.5)
        shot("ne_hvataet")
        primary()
        wait(5, "вопрос о несходящейся комнате") { ($0["card"] ?? "").hasPrefix("mismatch") }
        pause(0.4)
        shot("ne_shoditsya")
        primary()                                            // «Поправить стены»
        waitCard("room")
        roomMenu()
        app.buttons["Способ: рамка или по углам"].firstMatch.tap()
        press("trace.method.auto")
        pause(0.5)
        primary()
    }
}
