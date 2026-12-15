import XCTest
@testable import DPScanner

/// 0.7.4, раздел Б: типы помещений, значки, путь объекта, названия и чтение старых объектов.
@MainActor
final class StartTests: XCTestCase {
    private var store: ProjectStore!
    private var made: [UUID] = []

    override func setUp() async throws { store = ProjectStore() }
    override func tearDown() async throws {
        for p in store.projects where made.contains(p.id) { store.delete(p) }
        made = []
    }

    private func make(_ kind: ObjectKind, _ rooms: [RoomType], _ title: String = "Тест старта " + UUID().uuidString) -> ScanProject {
        let p = store.create(title: title, client: "", kind: kind, rooms: rooms)
        made.append(p.id)
        return store.projects.first { $0.id == p.id }!
    }

    // MARK: Типы и значки (макет §9)

    func testSixteenTypes() {
        XCTAssertEqual(RoomType.menu.count, 16)
        XCTAssertEqual(Set(RoomType.menu.map(\.title)).count, 16, "два типа с одним названием")
        XCTAssertEqual(RoomType.menu.filter { $0.title == "Прихожая-коридор" }.count, 1)
        XCTAssertTrue(RoomType.menu.contains(.kitchen) && RoomType.menu.contains(.kitchenLiving))
        XCTAssertFalse(RoomType.menu.contains(.corridor), "коридор отдельно больше не предлагаем")
    }

    func testIconsExistAndDiffer() {
        for t in RoomType.allCases {
            for names in t.symbolChoices {
                for n in names { print("[точность] значок \(n): \(UIImage(systemName: n) == nil ? "НЕТ" : "есть")") }
                XCTAssertNotNil(UIImage(systemName: names.last!), "у «\(t.title)» нет и запасного значка")
            }
            let i = t.iconImage(40)
            XCTAssertGreaterThan(i.size.width, 10, "пустой значок: \(t.title)")
        }
        // «Кухня» и «Кухня-гостиная» тоже разные — и по запасным именам
        XCTAssertEqual(Set(RoomType.menu.map { $0.symbolNames.joined(separator: "+") }).count, 16)
        XCTAssertEqual(Set(RoomType.menu.map { $0.symbolChoices.map { $0.last! }.joined(separator: "+") }).count, 16)
        XCTAssertEqual(Set(RoomType.menu.map { $0.iconImage(40).pngData() }).count, 16, "две одинаковые картинки")
    }

    // MARK: Названия (тест Т8-Б п. 44)

    func testEmptyAndSameTitles() {
        let a = make(.secondary, [.living], ""), b = make(.secondary, [.living], "")
        XCTAssertTrue(a.title.hasPrefix("Квартира "), a.title)
        XCTAssertNotEqual(a.title, b.title)
        XCTAssertTrue(b.title.hasSuffix(")"), b.title)
        store.rename(b.id, title: a.title, client: " Мария ")
        let c = store.projects.first { $0.id == b.id }!
        XCTAssertNotEqual(c.title, a.title, "два объекта с одним названием")
        XCTAssertEqual(c.client, "Мария")
        XCTAssertEqual(c.folder, b.folder, "папка объекта не переезжает")
    }

    // MARK: Путь

    func testSecondaryPath() throws {
        var p = make(.secondary, RoomPreset.one.rooms)
        XCTAssertEqual(p.rooms.map(\.name), ["Гостиная", "Кухня", "Санузел", "Прихожая-коридор"])
        XCTAssertEqual(p.scanOrder.first?.type, .hallway, "начинаем от входа")
        XCTAssertEqual(store.progress(p).step, .scan)
        XCTAssertEqual(store.progress(p).left, "Осталось снять 4 комнаты")
        for i in p.rooms.indices { p.rooms[i].status = .scanned }
        XCTAssertEqual(store.progress(p).step, .tape)
        p.skipped = ["tape"]
        let done = store.progress(p)
        XCTAssertEqual(done.step, .send)
        XCTAssertNil(done.left)
    }

    func testNewBuildingPathHasOutlets() {
        var p = make(.newBuilding, RoomPreset.studio.rooms)
        XCTAssertEqual(p.kind.steps, [.scan, .outlets, .tape, .send])
        for i in p.rooms.indices { p.rooms[i].status = .scanned }
        XCTAssertEqual(store.progress(p).step, .outlets)
        XCTAssertEqual(store.progress(p).left, "Осталось: трубы и щиток")
        XCTAssertTrue(p.noFurniture)
        // на голых стенах про картину не спрашиваем
        p.rooms[0].depthChecks = [UUID().uuidString: DepthCheck(verdict: .flush, warning: "Окно или картина?")]
        XCTAssertTrue(p.depthQuestions(p.rooms[0]).isEmpty)
        p.kind = .secondary
        XCTAssertFalse(p.depthQuestions(p.rooms[0]).isEmpty)
    }

    func testUnderConstructionStartsWithPlan() {
        let p = make(.underConstruction, [])
        XCTAssertEqual(store.progress(p).step, .plan)
        XCTAssertEqual(store.progress(p).left, "Осталось: выбрать план")
    }

    // MARK: Новые поля переживают сохранение

    func testNewFieldsSurviveRestart() throws {
        let p = store.create(title: "Тест стяжки " + UUID().uuidString, client: "", kind: .newBuilding, rooms: [.other, .hallway],
                             names: ["Библиотека", nil], screed: false)
        made.append(p.id)
        store.update(p.id) { $0.tipsSeen = true; $0.skipped = ["tape"] }
        let q = try XCTUnwrap(ProjectStore().projects.first { $0.id == p.id })
        XCTAssertEqual(q.rooms.map(\.name), ["Библиотека", "Прихожая-коридор"])
        XCTAssertEqual(q.screed, false)
        XCTAssertEqual(q.tipsSeen, true)
        XCTAssertEqual(q.skipped, ["tape"])
    }

    // MARK: Старые объекты (0.6 – 0.7.3)

    /// Так project.json писали прежние версии: новых полей нет, типы «corridor» и «other», свои имена.
    static func oldProject(_ id: String, kind: String, rooms: [(String, String, String)], extra: String = "") -> String {
        let list = rooms.map { "{\"id\":\"\(UUID().uuidString)\",\"type\":\"\($0.0)\",\"name\":\"\($0.1)\",\"status\":\"\($0.2)\",\"warnings\":[]}" }.joined(separator: ",")
        return "{\"id\":\"\(id)\",\"title\":\"Старый объект\",\"folder\":\"x\",\"client\":\"\",\"kind\":\"\(kind)\",\"createdAt\":\"2026-09-01T10:00:00Z\",\"rooms\":[\(list)]\(extra)}"
    }

    func testOldObjectsOpen() throws {
        let cases: [(String, String)] = [
            ("secondary", ",\"marks\":[],\"measurements\":[]"),
            ("newBuilding", ""),
            ("underConstruction", ",\"devPlan\":{\"image\":\"source/plan.jpg\",\"rotation\":0,\"ceiling\":2.7,\"ceilingIsDefault\":true,\"checks\":[]}"),
        ]
        for (kind, extra) in cases {
            let id = UUID(), dir = ProjectStore.objectsRoot.appendingPathComponent("старый-" + id.uuidString)
            defer { try? FileManager.default.removeItem(at: dir) }
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let text = Self.oldProject(id.uuidString, kind: kind, rooms: [("corridor", "Коридор", "notScanned"), ("hallway", "Прихожая", "notScanned"),
                                                                        ("combinedBath", "Совмещённый санузел", "notScanned"), ("other", "Мастерская", "notScanned")], extra: extra)
            let data = Data(text.utf8)
            try data.write(to: dir.appendingPathComponent("project.json"))
            let s = ProjectStore(), p = try XCTUnwrap(s.projects.first { $0.id == id }, "объект \(kind) пропал")
            XCTAssertFalse(ProjectStore.lostOnRead(data, p))
            XCTAssertEqual(p.kind.rawValue, kind)
            XCTAssertEqual(p.rooms.map(\.name), ["Коридор", "Прихожая", "Совмещённый санузел", "Мастерская"], "имена помещений поменялись")
            XCTAssertEqual(p.rooms.map(\.type), [.corridor, .hallway, .combinedBath, .other])
            XCTAssertEqual(p.rooms[0].type.title, "Прихожая-коридор")
            XCTAssertNil(p.screed)
            XCTAssertNotNil(s.progress(p).step)
            // сохранили новой версией — прежнее на месте
            s.update(id) { $0.tipsSeen = true }
            let again = try XCTUnwrap(ProjectStore().projects.first { $0.id == id })
            XCTAssertEqual(again.rooms.map(\.type), [.corridor, .hallway, .combinedBath, .other])
            XCTAssertEqual(again.devPlan?.image, kind == "underConstruction" ? "source/plan.jpg" : nil)
        }
    }

    /// Объект 0.7.3 с высотой, заданной до 0.7.4: шаги «Двери» и «Высота» отметок ещё не имели.
    func testOldTracedObjectIsNotSentBack() {
        var p = ScanProject(title: "Старый")
        p.kind = .underConstruction
        p.rooms = [RoomEntry(type: .living, name: "Гостиная", status: .scanned)]
        p.devPlan = DeveloperPlan()
        p.devPlan?.ceiling = 2.8
        p.devPlan?.ceilingIsDefault = false
        XCTAssertNil(p.currentStep(hasPlan: true, undone: 0, doors: true))
        XCTAssertEqual(p.currentStep(hasPlan: true, undone: 0, doors: false), .doors)
        XCTAssertEqual(p.currentStep(hasPlan: true, undone: 2, doors: true), .rooms)
    }
}
