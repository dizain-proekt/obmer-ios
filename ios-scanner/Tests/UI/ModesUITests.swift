import XCTest

/// 0.7.4, раздел Б: три режима от старта до объекта, «назад» и «отмена», повторный запуск, старые объекты.
/// Съёмка подменяется придуманными сканами: LiDAR в симуляторе нет, он здесь НЕ проверяется.
/// Тот же проход снимает все экраны макета; тему, размер телефона и шрифта задаёт workflow (`SHOTS_TAG`).
final class ModesUITests: XCTestCase {

    private var app: XCUIApplication!
    private var dir: URL!
    private var step = 0
    private var part = ""

    private var env: [String: String] { ProcessInfo.processInfo.environment }
    private var tag: String { env["SHOTS_TAG"] ?? "" }
    /// Прогон ради снимков крупным шрифтом: проверки попадания в один экран не действуют.
    private var bigText: Bool { tag.contains("krupno") }

    override func setUpWithError() throws {
        continueAfterFailure = false
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("obmer-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        step = 0
    }

    private func launch(plan: String? = nil, scans: Bool = true) throws {
        app = XCUIApplication()
        app.launchArguments = ["-uiTest", "-exportFormats", "pdf,dxf,usdz,obj,glb,json"]
        app.launchEnvironment["UITEST_DIR"] = dir.path
        if let plan { app.launchEnvironment["UITEST_PLAN"] = try XCTUnwrap(Bundle(for: Self.self).path(forResource: plan, ofType: "png")) }
        if scans {
            let d = dir.appendingPathComponent("scans")
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            for (i, r) in FakeScans.flat.enumerated() {
                try FakeScans.data(r).write(to: d.appendingPathComponent("scan\(i).json"))
            }
            app.launchEnvironment["UITEST_SCANS"] = d.path
        }
        app.launch()
    }

    // MARK: Помощники

    private func pause(_ t: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(t)) }

    private func shot(_ name: String) {
        step += 1
        let title = [part, String(format: "%02d", step), name].joined(separator: "_") + (tag.isEmpty ? "" : "__" + tag)
        let s = XCUIScreen.main.screenshot()
        if let d = env["SCREENSHOT_DIR"], !d.isEmpty {
            let u = URL(fileURLWithPath: d).appendingPathComponent(tag.isEmpty ? "svetlaya" : tag)
            try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
            try? s.pngRepresentation.write(to: u.appendingPathComponent(title + ".png"))
        }
    }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    @discardableResult
    private func need(_ id: String, _ t: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let e = el(id)
        if !e.waitForExistence(timeout: t) {
            shot("OSHIBKA_net_" + id.replacingOccurrences(of: ".", with: "_"))
            XCTFail("нет «\(id)» на экране", file: file, line: line)
        }
        return e
    }

    /// Касание по месту; если кнопка ниже экрана — сначала прокрутка.
    private func press(_ id: String, _ t: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) {
        let e = need(id, t, file: file, line: line), screen = app.windows.firstMatch.frame
        for _ in 0..<6 where e.frame.midY > screen.maxY - 30 { app.swipeUp(velocity: .slow); pause(0.4) }
        // кнопка ушла под шапку (SE, крупный шрифт) — назад, как сделал бы человек; иначе касание попадает в шапку
        let bar = app.navigationBars.firstMatch, scrolls = id.hasPrefix("path.") || id.hasPrefix("project.")
        for _ in 0..<6 where scrolls && bar.exists && e.frame.midY < bar.frame.maxY + 10 {
            app.swipeDown(velocity: .slow); pause(0.4)
        }
        XCTAssertTrue(e.isEnabled, "«\(id)» не нажимается", file: file, line: line)
        touch(e)
        pause(0.5)
    }

    /// Касание по месту на экране: XCTest не пытается прокрутить к кнопке, которая и так видна.
    private func touch(_ e: XCUIElement) {
        let f = e.frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: f.midX, dy: f.midY)).tap()
    }

    private func back() {
        touch(app.navigationBars.buttons.element(boundBy: 0))
        pause(0.8)
    }

    private func close() {
        for t in ["Готово", "Закрыть"] {
            let b = app.navigationBars.buttons[t].firstMatch
            if b.exists { touch(b); return pause(0.8) }
        }
        back()
    }

    private func files(_ folder: String, _ ext: String) -> [URL] {
        (FileManager.default.enumerator(at: dir.appendingPathComponent(folder), includingPropertiesForKeys: nil)?.allObjects ?? [])
            .compactMap { $0 as? URL }.filter { $0.pathExtension == ext }
    }

    private func projects() -> [URL] { files("Объекты", "json").filter { $0.lastPathComponent == "project.json" } }

    private func texts() -> [String] { app.staticTexts.allElementsBoundByIndex.map(\.label) + app.buttons.allElementsBoundByIndex.map(\.label) }

    /// Слова, которых на экране быть не должно.
    private func noWords(_ bad: [String], file: StaticString = #filePath, line: UInt = #line) {
        for t in texts() {
            let l = t.lowercased().replacingOccurrences(of: "без мебели", with: "")
            for b in bad where l.contains(b) { XCTFail("на экране «\(t)»", file: file, line: line) }
        }
    }

    private func noKeyboard(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(app.keyboards.firstMatch.exists, "клавиатура открылась сама", file: file, line: line)
    }

    // MARK: Первый запуск

    /// Ровно три карточки без прокрутки; «назад» возвращает сюда же, пустых объектов нет.
    func testFirstStartAndBack() throws {
        part = "01_start"
        try launch()
        for m in ["secondary", "newBuilding", "underConstruction"] {
            let c = need("start." + m, 25)
            if !bigText { XCTAssertTrue(app.windows.firstMatch.frame.contains(c.frame), "карточка \(m) не помещается: \(c.frame)") }
            XCTAssertGreaterThanOrEqual(c.frame.height, 44)
        }
        noKeyboard()
        pause(0.5)
        shot("pervyy_zapusk")
        press("start.secondary")
        need("setup.studio")
        XCTAssertFalse(app.buttons["setup.start"].isEnabled, "комнаты не выбраны, а кнопка нажимается")
        noKeyboard()
        shot("vtorichka_pusto")
        press("setup.one")
        XCTAssertTrue(app.buttons["setup.start"].isEnabled)
        shot("vtorichka_odna_komnata")
        press("setup.more")
        need("types.done")
        pause(0.6)
        shot("tipy")
        press("type.wardrobe")
        press("types.done")
        pause(0.5)
        shot("vtorichka_s_garderobnoy")
        back()
        press("start.newBuilding")
        need("setup.studio")
        XCTAssertFalse(app.buttons["setup.start"].isEnabled)
        shot("novostroyka_pusto")
        back()
        press("start.underConstruction")
        need("source.file")
        pause(0.5)
        shot("otkuda_plan")
        back()
        need("start.secondary")
        XCTAssertEqual(projects().count, 0, "ходили туда-обратно — остался пустой объект")
    }

    /// «Своя»: помещения по одному, своё название, название объекта.
    func testOwnRoomsAndName() throws {
        part = "02_svoya"
        try launch()
        press("start.secondary", 25)
        press("name.row")
        let f = need("name.title")
        pause(1)
        shot("nazvanie")
        f.tap()
        f.typeText(" на Лесной")
        press("name.done")
        pause(0.6)
        press("setup.own")
        need("types.done")
        press("type.bedroom")
        press("type.bedroom")
        press("type.other")
        let a = app.alerts.firstMatch
        XCTAssertTrue(a.waitForExistence(timeout: 5), "не спросили своё название")
        a.textFields.firstMatch.typeText("Мастерская")
        shot("svoe_nazvanie")
        a.buttons["Добавить"].tap()
        pause(0.5)
        shot("tipy_vybrany")
        press("types.done")
        pause(0.5)
        shot("svoya_kvartira")
        press("setup.start")
        need("tips.start")
        XCTAssertEqual(projects().count, 1)
        let doc = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: projects()[0])) as? [String: Any])
        XCTAssertTrue((doc["title"] as? String ?? "").hasSuffix("на Лесной"), "\(doc["title"] ?? "")")
        XCTAssertEqual((doc["rooms"] as? [[String: Any]])?.compactMap { $0["name"] as? String }, ["Спальня", "Спальня 2", "Мастерская"])
    }

    // MARK: Вторичка

    func testSecondary() throws {
        part = "03_vtorichka"
        try launch()
        press("start.secondary", 25)
        press("setup.one")
        press("setup.start")
        need("tips.start")
        pause(0.6)
        shot("pered_syomkoy")
        XCTAssertTrue(texts().contains { $0.contains("шторы") }, "советы не для вторички")
        // передумали: объект остался, съёмка — главной кнопкой
        back()
        let main = need("project.main")
        pause(0.6)
        XCTAssertTrue(main.label.hasPrefix("Снять: "), main.label)
        shot("obekt_pusto")
        XCTAssertEqual(steps(), 3)
        press("project.main")
        press("tips.start")
        waitMain("Уточнить рулеткой")
        pause(1)
        shot("obekt_snyat")
        XCTAssertTrue(texts().contains("с мебелью") || texts().contains { $0.contains("с мебелью") })
        app.swipeUp()
        pause(0.5)
        shot("obekt_snyat_nizhe")
        app.swipeDown()
        press("project.plan")
        pause(1)
        shot("plan")
        press("Правка", byLabel: true)
        pause(0.6)
        shot("pravka")
        press("Рулетка", byLabel: true)
        pause(0.6)
        shot("ruletka")
        close()
        press("project.3d")
        pause(4)
        shot("3d")
        close()
        // «Рулетку» можно пропустить касанием «Отправить»
        press("path.send")
        need("project.send")
        pause(0.4)
        shot("ruletka_propushena")
        press("path.tape")
        waitMain("Уточнить рулеткой")
        press("path.send")
        press("project.send")
        need("export.send")
        pause(0.5)
        shot("chto_otpravit")
        press("export.send")
        exportCheck("vtorichka")
    }

    private func press(_ label: String, byLabel: Bool) {
        let b = app.buttons[label].firstMatch
        XCTAssertTrue(b.waitForExistence(timeout: 6), "нет «\(label)»")
        touch(b)
    }

    private func steps() -> Int { ["scan", "outlets", "tape", "send", "plan", "rooms", "doors", "height"].filter { el("path." + $0).exists }.count }

    private func waitMain(_ text: String, _ t: TimeInterval = 12, file: StaticString = #filePath, line: UInt = #line) {
        let end = Date().addingTimeInterval(t)
        while Date() < end, !el("project.main").exists || !el("project.main").label.hasPrefix(text) { pause(0.3) }
        let got = el("project.main").exists ? el("project.main").label : "нет кнопки"
        if !got.hasPrefix(text) { shot("OSHIBKA_glavnaya") }
        XCTAssertTrue(got.hasPrefix(text), "главная кнопка «\(got)», а не «\(text)»", file: file, line: line)
    }

    /// Все форматы появились; файлы — в артефакты прогона.
    private func exportCheck(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        let want = ["pdf", "dxf", "usdz", "obj", "glb", "json"], end = Date().addingTimeInterval(45)
        while Date() < end, want.contains(where: { files("Экспорт", $0).isEmpty }) { pause(0.5) }
        pause(2)
        shot("podelitsya")
        for ext in want {
            let f = files("Экспорт", ext)
            XCTAssertFalse(f.isEmpty, "нет файла \(ext)", file: file, line: line)
            for u in f {
                let size = (try? Data(contentsOf: u))?.count ?? 0
                XCTAssertGreaterThan(size, 500, "пустой файл \(u.lastPathComponent)", file: file, line: line)
                if ext == "json", let doc = (try? Data(contentsOf: u)).flatMap({ try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any] {
                    for (key, n) in [("walls", 16), ("doors", 7), ("windows", 2), ("rooms", 4)] {
                        XCTAssertEqual((doc[key] as? [Any])?.count, n, "в данных не все «\(key)»", file: file, line: line)
                    }
                }
                if tag.isEmpty, let d = env["SCREENSHOT_DIR"], !d.isEmpty {
                    let to = URL(fileURLWithPath: d).appendingPathComponent("export")
                    try? FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
                    try? FileManager.default.copyItem(at: u, to: to.appendingPathComponent(name + "_" + u.lastPathComponent))
                }
            }
        }
    }

    // MARK: Новостройка

    func testNewBuilding() throws {
        part = "04_novostroyka"
        let bad = ["мебел", "диван", "картин", "масштаб", "контур"]
        try launch()
        press("start.newBuilding", 25)
        press("setup.one")
        press("screed.no")
        pause(0.3)
        shot("komnaty_i_styazhka")
        noWords(bad)
        press("setup.start")
        need("tips.start")
        pause(0.6)
        shot("pered_syomkoy")
        XCTAssertTrue(texts().contains { $0.contains("трубы") }, "советы не для новостройки")
        noWords(bad)
        press("tips.start")
        waitMain("Отметить трубы и щиток")
        XCTAssertEqual(steps(), 4)
        pause(1)
        shot("obekt_vyvody")
        noWords(bad)
        press("project.main")
        pause(1)
        shot("vyvody_na_plane")
        noWords(bad)
        press("Правка", byLabel: true)
        pause(0.6)
        shot("pravka")
        noWords(bad)
        press("Просмотр", byLabel: true)
        pause(0.6)
        shot("plan_bez_mebeli")
        noWords(bad)
        close()
        press("project.3d")
        pause(4)
        shot("3d_bez_mebeli")
        close()
        press("path.send")
        press("project.send")
        need("export.send")
        pause(0.5)
        shot("chto_otpravit")
        noWords(bad)
        press("export.send")
        exportCheck("novostroyka")
        let j = try XCTUnwrap(files("Экспорт", "json").first)
        let doc = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: j)) as? [String: Any])
        XCTAssertEqual(doc["screed"] as? Bool, false, "ответ про стяжку не дошёл до файла")
        XCTAssertEqual(doc["furniture"] as? Bool, false)
    }

    // MARK: Строится

    /// Отмена на обрезке, возврат, «Найти комнаты», экраны обводки, повторный запуск с незаконченным объектом.
    func testUnderConstruction() throws {
        part = "05_stroitsya"
        try launch(plan: "t8_studio")
        press("start.underConstruction", 25)
        press("source.photo")
        need("crop.next", 25)
        pause(0.5)
        touch(app.navigationBars.buttons.element(boundBy: 0))          // «Отмена»
        waitMain("Найти комнаты")
        pause(0.6)
        shot("otmena_obrezki")
        XCTAssertEqual(steps(), 4)
        XCTAssertEqual(projects().count, 1)
        press("project.main")
        need("crop.next", 15)
        let hint = el("crop.hint"), end = Date().addingTimeInterval(90)
        while Date() < end, hint.label.isEmpty || hint.label.contains("Ищу план") { pause(0.3) }
        XCTAssertTrue(hint.label.contains("Рамку поставили сами"), "рамка не нашлась сама: \(hint.label)")
        pause(0.5)
        shot("obrezka")
        press("crop.next")
        need("ask.one", 45)
        pause(0.5)
        shot("dve_ploshchadi")
        press("ask.one")
        waitCard("overview")
        pause(0.6)
        shot("nashli_sami")
        noWords(["масштаб", "контур"])
        press("trace.chip.19,3")
        waitCard("room")
        pause(0.6)
        shot("komnata")
        if app.buttons["trace.type.more"].exists {
            press("trace.type.more")
            pause(0.6)
            shot("vse_tipy")
            close()
        }
        press("trace.primary")
        waitCard("overview")
        // ушли, приложение закрыли, открыли — всё на месте
        press("trace.back")
        need("project.main", 12)
        pause(1)
        shot("obekt_ne_zakonchen")
        app.terminate()
        app.launch()
        let card = need("object.card", 25)
        pause(1)
        shot("spisok")
        XCTAssertTrue(card.label.contains("Строится") && card.label.contains("Осталось"), card.label)
        press("object.card")
        need("project.main")
        press("project.main")
        wait("комнаты после перезапуска", 45) { ["overview", "list", "done", "doors"].contains($0["card"] ?? "") }
        pause(0.6)
        shot("posle_perezapuska")
        if state()["card"] == "list" { return }
        press("trace.primary")
        waitCard("doors")
        pause(0.5)
        shot("dveri")
        press("trace.primary")
        waitCard("height")
        press("ceiling.preset.280")
        pause(0.3)
        shot("vysota")
        press("trace.primary")
        need("project.send", 15)
        pause(1)
        shot("obekt_gotov")
        back()
        pause(0.8)
        XCTAssertTrue(need("object.card").label.contains("Готово к отправке"), need("object.card").label)
        shot("spisok_gotovo")
    }

    private func state() -> [String: String] {
        let e = el("trace.state")
        guard e.exists else { return [:] }
        var out: [String: String] = [:]
        for part in ((e.value as? String) ?? "").split(separator: ";") {
            let kv = part.split(separator: ":", maxSplits: 1)
            if kv.count == 2 { out[String(kv[0])] = String(kv[1]) }
        }
        return out
    }

    private func wait(_ what: String, _ t: TimeInterval, file: StaticString = #filePath, line: UInt = #line, _ ok: ([String: String]) -> Bool) {
        let end = Date().addingTimeInterval(t)
        while Date() < end { if ok(state()) { return }; pause(0.2) }
        shot("OSHIBKA_ne_dozhdalis")
        XCTFail("не дождались: \(what). Сейчас \(state())", file: file, line: line)
    }

    private func waitCard(_ c: String, file: StaticString = #filePath, line: UInt = #line) {
        wait("карточка \(c)", 20, file: file, line: line) { $0["card"] == c }
    }

    // MARK: Старые объекты

    /// Папка «Объекты» от 0.6, 0.7.1 и 0.7.3 (с незаконченной комнатой): всё открывается, ничего не пропало.
    func testOldObjects() throws {
        part = "06_starye"
        let root = dir.appendingPathComponent("Объекты")
        let living = UUID().uuidString, hall = UUID().uuidString
        try write(root.appendingPathComponent("Обмер 0.6/project.json"), """
        {"id":"\(UUID().uuidString)","title":"Обмер 0.6","folder":"Обмер 0.6","client":"","kind":"secondary","createdAt":"2026-10-12T09:00:00Z",
         "rooms":[{"id":"\(living)","type":"living","name":"Гостиная","status":"scanned","warnings":[],"sessionId":"\(hall)"},
                  {"id":"\(hall)","type":"corridor","name":"Коридор","status":"notScanned","warnings":[]}],"measurements":[],"marks":[]}
        """)
        try writeData(root.appendingPathComponent("Обмер 0.6/rooms/\(living).json"), FakeScans.data(FakeScans.flat[0]))

        // 0.7.1 — 0.7.3: «Строится», одна комната обведена, вторая — черновик
        for (title, draft) in [("План 0.7.1", false), ("План 0.7.3", true)] {
            let r = UUID().uuidString, d = UUID().uuidString, folder = root.appendingPathComponent(title)
            let rooms = "{\"id\":\"\(r)\",\"type\":\"corridor\",\"name\":\"Коридор\",\"status\":\"scanned\",\"warnings\":[],\"source\":\"plan\",\"planM2\":6}"
                + (draft ? ",{\"id\":\"\(d)\",\"type\":\"other\",\"name\":\"Мастерская\",\"status\":\"notScanned\",\"warnings\":[],\"source\":\"plan\"}" : "")
            try write(folder.appendingPathComponent("project.json"), """
            {"id":"\(UUID().uuidString)","title":"\(title)","folder":"\(title)","client":"","kind":"underConstruction","createdAt":"2026-11-20T09:00:00Z",
             "rooms":[\(rooms)],"devPlan":{"image":"source/plan.jpg","rotation":0,"ceiling":2.75,"ceilingIsDefault":false,"checks":[],
             "scale":{"method":"area","refPx":[],"mmPerPx":10}}}
            """)
            let wall = (0..<4).map { _ in "\"\(UUID().uuidString)\"" }.joined(separator: ",")
            try write(folder.appendingPathComponent("rooms/\(r).traced.json"),
                      "{\"corners\":[[200,200],[500,200],[500,400],[200,400]],\"wallIds\":[\(wall)],\"openings\":[]}")
            if draft {
                try write(folder.appendingPathComponent("rooms/\(d).traced.json"),
                          "{\"corners\":[[520,200],[800,200],[800,400]],\"wallIds\":[],\"openings\":[]}")
            }
            let png = try XCTUnwrap(Bundle(for: Self.self).path(forResource: "t8_flat", ofType: "png"))
            try writeData(folder.appendingPathComponent("source/plan.jpg"), XCTUnwrap(UIImage(contentsOfFile: png)?.jpegData(compressionQuality: 0.9)))
        }
        try launch()
        need("object.card", 25)
        pause(1.5)
        shot("spisok_staryh")
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "object.card").count, 3, "объект пропал из списка")
        for title in ["Обмер 0.6", "План 0.7.1", "План 0.7.3"] {
            let c = app.descendants(matching: .any).matching(identifier: "object.card").matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
            XCTAssertTrue(c.exists, title)
            touch(c)
            need("path." + (title.hasPrefix("План") ? "plan" : "scan"))
            pause(1.2)
            shot(title.replacingOccurrences(of: " ", with: "_"))
            XCTAssertTrue(texts().contains { $0.contains("Коридор") }, "имя «Коридор» пропало: \(title)")
            if title == "План 0.7.3" {
                XCTAssertTrue(texts().contains { $0.contains("Мастерская") })
                XCTAssertTrue(need("project.main").label.hasPrefix("Продолжить обводку"), "комната-черновик потерялась")
            }
            back()
            need("object.card")
        }
        // новый объект поверх старых, удаление — с вопросом
        press("start.newBuilding")
        need("setup.studio")
        back()
        let c = need("object.card")
        c.swipeLeft()
        pause(0.5)
        app.buttons["Удалить"].firstMatch.tap()
        pause(0.8)
        shot("udalit")
        let ask = app.buttons["Отмена"].firstMatch
        XCTAssertTrue(ask.exists, "удаление без вопроса")
        ask.tap()
        XCTAssertEqual(projects().count, 3)
    }

    private func write(_ u: URL, _ s: String) throws { try writeData(u, Data(s.utf8)) }
    private func writeData(_ u: URL, _ d: Data) throws {
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try d.write(to: u)
    }
}
