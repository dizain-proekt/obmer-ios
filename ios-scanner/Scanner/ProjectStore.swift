import ARKit
import Foundation
import RoomPlan
import SceneKit
import UIKit

/// Хранение объектов на телефоне. Всё лежит в Documents и видно в приложении «Файлы»:
///
///   Documents/Объекты/<Адрес — 1a2b>/project.json        — список помещений, статусы
///   Documents/Объекты/<Адрес — 1a2b>/rooms/<id>.json      — скан помещения (CapturedRoom)
///   Documents/Объекты/<Адрес — 1a2b>/worldmap.arworldmap  — карта AR (для 0.3: переснятие после перерыва)
///   Documents/Объекты/<Адрес — 1a2b>/Фото проёмов/<id>.jpg — снимки окон и дверей со съёмки
///   Documents/Объекты/<Адрес — 1a2b>/Фото меток/<id>.jpg   — снимки меток инженерии (розетки, батареи…)
///   Documents/Экспорт/<Адрес> <дата>/                     — комплект «на компьютер» (план, 3D, данные.json, фото)
///
/// Сохраняем после каждой комнаты: звонок, блокировка или вылет не теряют обмер.
@MainActor
final class ProjectStore: ObservableObject {
    @Published private(set) var projects: [ScanProject] = []

    /// 0.7.3: в автотесте (`-uiTest`) объекты лежат в отдельной временной папке и не смешиваются с настоящими.
    static let documents: URL = {
        let real = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        guard UITestMode.isOn else { return real }
        // папка автотеста: он читает из неё готовые файлы экспорта
        if let path = ProcessInfo.processInfo.environment["UITEST_DIR"] {
            let dir = URL(fileURLWithPath: path, isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("uitest-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()
    static let objectsRoot = documents.appendingPathComponent("Объекты", isDirectory: true)
    static let exportRoot = documents.appendingPathComponent("Экспорт", isDirectory: true)

    init() {
        try? FileManager.default.createDirectory(at: Self.objectsRoot, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: Self.exportRoot, withIntermediateDirectories: true)
        load()
    }

    // MARK: - Объекты

    func load() {
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: Self.objectsRoot, includingPropertiesForKeys: nil)) ?? []
        var list: [ScanProject] = []
        for dir in dirs {
            let url = dir.appendingPathComponent("project.json")
            guard let data = try? Data(contentsOf: url),
                  var p = try? Self.decoder.decode(ScanProject.self, from: data) else { continue }
            p.folder = dir.lastPathComponent
            // чтение терпимое (0.7.2): если что-то из файла не прочиталось, первое же сохранение
            // объекта это сотрёт — поэтому сразу кладём рядом копию исходного файла
            if Self.lostOnRead(data, p) { Self.backupProjectFile(data, in: dir) }
            list.append(p)
        }
        projects = list.sorted { $0.createdAt > $1.createdAt }
    }

    /// Есть ли в project.json данные, которые терпимое чтение `ScanProject.init(from:)` пропустило:
    /// ключ в файле есть, а прочиталось nil, меньше элементов или значение по умолчанию.
    nonisolated static func lostOnRead(_ data: Data, _ p: ScanProject) -> Bool {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return false }
        func present(_ key: String) -> Bool {
            guard let v = obj[key] else { return false }
            return !(v is NSNull)
        }
        func count(_ key: String) -> Int? { (obj[key] as? [Any])?.count }
        if let n = count("rooms"), n != p.rooms.count { return true }
        if present("rooms") && count("rooms") == nil { return true }
        if present("marks") && (count("marks") ?? -1) != (p.marks?.count ?? -1) { return true }
        if present("measurements") && (count("measurements") ?? -1) != (p.measurements?.count ?? -1) { return true }
        if present("edits") && p.edits == nil { return true }
        if present("devPlan") && p.devPlan == nil { return true }
        if present("kind") && (obj["kind"] as? String) != p.kind.rawValue { return true }
        if present("title") && (obj["title"] as? String) != p.title { return true }
        if present("client") && (obj["client"] as? String) != p.client { return true }
        if present("createdAt") && p.createdAt == Date(timeIntervalSince1970: 0) { return true }
        return false
    }

    /// Копия исходного project.json: project.bak.json, а если он уже есть (и не такой же) —
    /// project.bak-<дата>.json. Существующие копии не затираются.
    nonisolated static func backupProjectFile(_ data: Data, in dir: URL) {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        for n in names where n.hasPrefix("project.bak") {
            if let old = try? Data(contentsOf: dir.appendingPathComponent(n)), old == data { return }
        }
        var url = dir.appendingPathComponent("project.bak.json")
        if fm.fileExists(atPath: url.path) {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyyMMdd-HHmmss"
            url = dir.appendingPathComponent("project.bak-\(f.string(from: Date())).json")
        }
        try? data.write(to: url, options: .withoutOverwriting)
    }

    func create(title: String, client: String, kind: ObjectKind, rooms: [RoomType], names: [String?] = [],
                screed: Bool? = nil) -> ScanProject {
        var p = ScanProject(title: freeTitle(title))
        p.client = client.trimmingCharacters(in: .whitespacesAndNewlines)
        p.kind = kind
        p.screed = screed
        p.folder = "\(Self.safeName(p.title)) — \(p.id.uuidString.prefix(4))"
        for (i, type) in rooms.enumerated() { p.addRoom(type, name: i < names.count ? names[i] : nil) }
        save(p)
        return p
    }

    /// «Квартира 15 декабря» — название, пока не придумали своё.
    nonisolated static func dateTitle(_ d: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "d MMMM"
        return "Квартира " + f.string(from: d)
    }

    /// Пустое название — дата; такое уже есть — добавляем «(2)» (тест Т8-Б п. 44: три объекта «Тест 3»).
    func freeTitle(_ raw: String, except id: UUID? = nil) -> String {
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines), base = clean.isEmpty ? Self.dateTitle() : clean
        let used = Set(projects.filter { $0.id != id }.map { $0.title.lowercased() })
        guard used.contains(base.lowercased()) else { return base }
        var n = 2
        while used.contains("\(base) (\(n))".lowercased()) { n += 1 }
        return "\(base) (\(n))"
    }

    /// Новое название и заказчик. Папка объекта прежняя: на неё уже могли сослаться в «Файлах».
    func rename(_ projectId: UUID, title: String, client: String) {
        guard var p = projects.first(where: { $0.id == projectId }) else { return }
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean != p.title { p.title = clean.isEmpty ? freeTitle(Self.dateTitle(p.createdAt), except: p.id) : freeTitle(clean, except: p.id) }
        p.client = client.trimmingCharacters(in: .whitespacesAndNewlines)
        save(p)
    }

    func update(_ projectId: UUID, _ change: (inout ScanProject) -> Void) {
        guard var p = projects.first(where: { $0.id == projectId }) else { return }
        change(&p)
        save(p)
    }

    // MARK: - Где остановились (макет 0.7.4 §3)

    struct Progress {
        /// Ещё не обведённые помещения плана, большие — первыми: цифра и площадь (14,23 + 5,06 — одно).
        var undone: [(label: UUID, m2: Double)] = []
        var hasPlan = false
        /// У всех обведённых комнат есть вход.
        var doors = false
        var step: PathStep?
        var done: Set<PathStep> = []
        var left: String?
    }

    func progress(_ p: ScanProject) -> Progress {
        var out = Progress()
        if p.isUnderConstruction {
            out.hasPlan = hasDevPlanImage(p)
            let traced = p.rooms.compactMap { loadTracedRoom(p, $0.id) }
            if let dp = p.devPlan, dp.areaLabelsKey == dp.labelsKey {
                let labels = dp.areaLabels ?? []
                var closed = Set<UUID>()
                for t in traced {
                    if t.labels.isEmpty { for l in labels where DevPlanOCR.pointInPolygon(l.point, t.corners) { closed.insert(l.id) } }
                    closed.formUnion(t.labels)
                }
                var left = labels.filter { $0.isRoom && !closed.contains($0.id) }
                for g in dp.labelGroups ?? [] {
                    let mine = left.filter { g.contains($0.id) }.sorted { $0.value > $1.value }
                    guard mine.count > 1 else { continue }
                    out.undone.append((label: mine[0].id, m2: mine.map(\.value).reduce(0, +)))
                    left.removeAll { g.contains($0.id) }
                }
                out.undone = (out.undone + left.map { (label: $0.id, m2: $0.value) }).sorted { $0.m2 > $1.m2 }
            }
            out.doors = !traced.isEmpty && traced.allSatisfy { r in r.openings.contains { $0.kind != "window" } }
        }
        let n = out.undone.count
        out.step = p.currentStep(hasPlan: out.hasPlan, undone: n, doors: out.doors)
        out.done = Set(p.kind.steps.filter { p.isDone($0, hasPlan: out.hasPlan, undone: n, doors: out.doors) })
        out.left = p.leftText(out.step, undone: n)
        return out
    }

    func save(_ p: ScanProject) {
        let dir = folder(p)
        try? FileManager.default.createDirectory(at: dir.appendingPathComponent("rooms"), withIntermediateDirectories: true)
        if let data = try? Self.encoder.encode(p) {
            try? data.write(to: dir.appendingPathComponent("project.json"), options: .atomic)
        }
        if let i = projects.firstIndex(where: { $0.id == p.id }) {
            projects[i] = p
        } else {
            projects.insert(p, at: 0)
        }
    }

    /// Удаление в корзину нельзя — в «Файлах» у приложения её нет, поэтому спрашиваем на экране.
    func delete(_ p: ScanProject) {
        let prefix = folder(p).path
        tracedCache = tracedCache.filter { !$0.key.hasPrefix(prefix) }
        try? FileManager.default.removeItem(at: folder(p))
        projects.removeAll { $0.id == p.id }
    }

    func folder(_ p: ScanProject) -> URL {
        Self.objectsRoot.appendingPathComponent(p.folder.isEmpty ? p.id.uuidString : p.folder, isDirectory: true)
    }

    // MARK: - Помещения

    func roomURL(_ p: ScanProject, _ roomId: UUID) -> URL {
        folder(p).appendingPathComponent("rooms/\(roomId.uuidString).json")
    }

    func saveRoom(_ room: CapturedRoom, id: UUID, in p: ScanProject) throws {
        let data = try JSONEncoder().encode(room)
        try FileManager.default.createDirectory(at: folder(p).appendingPathComponent("rooms"), withIntermediateDirectories: true)
        try data.write(to: roomURL(p, id), options: .atomic)
    }

    func loadRoom(_ p: ScanProject, _ roomId: UUID) -> CapturedRoom? {
        guard let data = try? Data(contentsOf: roomURL(p, roomId)) else { return nil }
        return try? JSONDecoder().decode(CapturedRoom.self, from: data)
    }

    func deleteRoomFile(_ p: ScanProject, _ roomId: UUID) {
        try? FileManager.default.removeItem(at: roomURL(p, roomId))
    }

    /// Все снятые помещения объекта вместе с их сканами.
    func scannedRooms(_ p: ScanProject) -> [(RoomEntry, CapturedRoom)] {
        p.rooms.compactMap { e in
            guard e.status != .notScanned, let r = loadRoom(p, e.id) else { return nil }
            return (e, r)
        }
    }

    /// Автотест: вместо камеры — сканы из папки по порядку помещений (LiDAR симулятор не умеет).
    func fakeScan(_ projectId: UUID, from dir: URL, room: UUID?) {
        guard UITestMode.isOn, var p = projects.first(where: { $0.id == projectId }) else { return }
        let session = UUID()
        for i in p.rooms.indices where p.rooms[i].status == .notScanned {
            let src = dir.appendingPathComponent("scan\(i).json"), dst = roomURL(p, p.rooms[i].id)
            guard let data = try? Data(contentsOf: src) else { continue }
            try? FileManager.default.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: dst, options: .atomic)
            p.rooms[i].status = .scanned
            p.rooms[i].scannedAt = Date()
            p.rooms[i].sessionId = session
        }
        save(p)
    }

    // MARK: - План застройщика (0.7)

    func tracedRoomURL(_ p: ScanProject, _ roomId: UUID) -> URL {
        folder(p).appendingPathComponent("rooms/\(roomId.uuidString).traced.json")
    }

    /// Обводки в памяти (0.7.2, тест Т6 «тормозит»): раньше каждое действие на экране обводки
    /// заново читало с диска обводки ВСЕХ комнат, чтобы пересчитать масштаб.
    private var tracedCache: [String: TracedRoom] = [:]

    func saveTracedRoom(_ traced: TracedRoom, id: UUID, in p: ScanProject) {
        let url = tracedRoomURL(p, id)
        if tracedCache[url.path] == traced, FileManager.default.fileExists(atPath: url.path) { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? Self.encoder.encode(traced) {
            try? data.write(to: url, options: .atomic)
        }
        tracedCache[url.path] = traced
    }

    func loadTracedRoom(_ p: ScanProject, _ roomId: UUID) -> TracedRoom? {
        let url = tracedRoomURL(p, roomId)
        if let t = tracedCache[url.path] { return t }
        guard let data = try? Data(contentsOf: url),
              let t = try? Self.decoder.decode(TracedRoom.self, from: data) else { return nil }
        tracedCache[url.path] = t
        return t
    }

    func deleteTracedRoom(_ p: ScanProject, _ roomId: UUID) {
        let url = tracedRoomURL(p, roomId)
        tracedCache[url.path] = nil
        try? FileManager.default.removeItem(at: url)
    }

    func devPlanImageURL(_ p: ScanProject) -> URL {
        folder(p).appendingPathComponent(p.devPlan?.image ?? "source/plan.jpg")
    }

    func hasDevPlanImage(_ p: ScanProject) -> Bool {
        p.devPlan != nil && FileManager.default.fileExists(atPath: devPlanImageURL(p).path)
    }

    func devPlanOriginalURL(_ p: ScanProject) -> URL? {
        guard let rel = p.devPlan?.originalFile else { return nil }
        let url = folder(p).appendingPathComponent(rel)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Сохранить исходную картинку плана застройщика (и копию PDF, если исходник был PDF).
    func saveDevPlanSource(_ projectId: UUID, imageJpeg: Data, originalPDF: Data? = nil,
                           page: Int? = nil, pages: Int? = nil) {
        guard var p = projects.first(where: { $0.id == projectId }) else { return }
        // 0.7.3 (мелочи ревью 0.7.2): сначала пишем новую картинку — не записалась, обводку не трогаем
        let dir = folder(p).appendingPathComponent("source", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let imgURL = dir.appendingPathComponent("plan.jpg")
        do { try imageJpeg.write(to: imgURL, options: .atomic) } catch { return }
        readings = [:]
        try? FileManager.default.removeItem(at: readingURL(p))
        // новый план — старая обводка в пикселях старой картинки больше не годится (ревью 0.7.2):
        // удаляем обведённые комнаты (файлы обводки, метки, замеры) и сверку
        let traced = p.rooms.filter { $0.source == "plan" }.map(\.id)
        if !traced.isEmpty {
            for id in traced {
                deleteTracedRoom(p, id)
                deleteMarks(projectId, room: id)
                deleteMeasurements(projectId, room: id)
            }
            guard let fresh = projects.first(where: { $0.id == projectId }) else { return }
            p = fresh
            p.rooms.removeAll { traced.contains($0.id) }
        }
        var dp = p.devPlan ?? DeveloperPlan()
        dp.image = "source/plan.jpg"
        let pdfURL = dir.appendingPathComponent("plan.pdf")
        if let pdf = originalPDF {
            try? pdf.write(to: pdfURL, options: .atomic)
            dp.originalFile = "source/plan.pdf"
            dp.page = page
            dp.pages = pages
        } else {
            try? FileManager.default.removeItem(at: pdfURL)
            dp.originalFile = nil
            dp.page = nil
            dp.pages = nil
        }
        dp.crop = nil
        dp.rotation = 0
        dp.scale = nil
        dp.checks = []
        // 0.7.3 (ревью): площади, прочитанные со старой картинки, — заново
        dp.areaLabels = nil
        dp.areaLabelsKey = nil
        dp.planTotalM2 = nil
        dp.seenTraceCoach = nil
        dp.cropConfirmed = nil
        dp.autoMm = nil
        dp.summerCoef = nil
        dp.summerWhole = nil
        dp.planTotalKind = nil
        dp.foundRooms = nil
        dp.foundKey = nil
        dp.labelGroups = nil
        dp.doorsDone = nil
        dp.heightDone = nil
        // replacedAt — только для Шага 3 («план заменили обмером»), не для новой картинки плана
        p.devPlan = dp
        save(p)
    }

    func loadDevPlanImage(_ p: ScanProject) -> UIImage? {
        guard let data = try? Data(contentsOf: devPlanImageURL(p)) else { return nil }
        return UIImage(data: data)
    }

    /// Рабочая картинка плана застройщика: исходник с применённым поворотом и обрезкой.
    /// Масштаб и обводка работают в пикселях этой картинки.
    func workingDevPlanImage(_ p: ScanProject) -> UIImage? {
        Self.workingImage(url: devPlanImageURL(p), rotation: p.devPlan?.rotation ?? 0, crop: p.devPlan?.crop)
    }

    /// То же без хранилища — чтобы готовить картинку в фоне (0.7.2, тест Т6 «тормозит»):
    /// чтение, поворот, обрезка и раскодирование большого плана не держат экран.
    nonisolated static func workingImage(url: URL, rotation: Int, crop: CGRect?, decode: Bool = false) -> UIImage? {
        guard let data = try? Data(contentsOf: url), let raw = UIImage(data: data) else { return nil }
        let rotated = raw.rotatedBy(degrees: rotation)
        var out = rotated
        if let crop, crop.width > 20, crop.height > 20 {
            out = rotated.cropped(to: crop)
        }
        if decode { return out.preparingForDisplay() ?? out }
        return out
    }

    func updateDevPlan(_ projectId: UUID, _ change: (inout DeveloperPlan) -> Void) {
        guard var p = projects.first(where: { $0.id == projectId }) else { return }
        var dp = p.devPlan ?? DeveloperPlan()
        change(&dp)
        p.devPlan = dp
        save(p)
    }

    /// Добавить или обновить обведённую комнату и обновить масштаб по площади / сверку в checks.
    func upsertTracedRoom(_ projectId: UUID, entry: RoomEntry, traced: TracedRoom) {
        upsertTracedRooms(projectId, [(entry: entry, traced: traced)])
    }

    /// Несколько комнат за раз (дверь и её пара в соседней комнате, отмена и возврат):
    /// один пересчёт масштаба и одна запись project.json вместо нескольких.
    func upsertTracedRooms(_ projectId: UUID, _ items: [(entry: RoomEntry, traced: TracedRoom)]) {
        guard var p = projects.first(where: { $0.id == projectId }), !items.isEmpty else { return }
        for item in items {
            saveTracedRoom(item.traced, id: item.entry.id, in: p)
            var e = item.entry
            e.status = .scanned
            e.source = "plan"
            e.scannedAt = e.scannedAt ?? Date()
            if let i = p.rooms.firstIndex(where: { $0.id == e.id }) {
                p.rooms[i] = e
            } else {
                p.rooms.append(e)
            }
        }
        recalcDevPlanScaleAndChecks(&p)
        save(p)
    }

    // MARK: Прочитанный план

    /// Разбор плана хранится рядом с картинкой: вход в обводку не ждёт 5 с каждый раз (ревью 0.7.4, п. 10).
    private struct PlanReading: Codable {
        var build: String
        var key: String
        var bytes: Int
        var analysis: DevPlanAnalysis
    }

    private var readings: [String: DevPlanAnalysis] = [:]

    private func readingURL(_ p: ScanProject) -> URL { folder(p).appendingPathComponent("source/разбор.json") }

    private func imageBytes(_ p: ScanProject) -> Int {
        (try? FileManager.default.attributesOfItem(atPath: devPlanImageURL(p).path)[.size] as? Int) ?? 0
    }

    private func readingKey(_ p: ScanProject, _ key: String) -> String { "\(p.id.uuidString)|\(imageBytes(p))|\(key)" }

    /// Готовый разбор для нынешней обрезки; другая обрезка, картинка или сборка приложения — читаем заново.
    func planReading(_ p: ScanProject) -> DevPlanAnalysis? {
        guard let key = p.devPlan?.labelsKey else { return nil }
        if let a = readings[readingKey(p, key)] { return a }
        guard let data = try? Data(contentsOf: readingURL(p)), let r = try? JSONDecoder().decode(PlanReading.self, from: data),
              r.build == AppVersion.build, r.key == key, r.bytes == imageBytes(p) else { return nil }
        readings[readingKey(p, key)] = r.analysis
        return r.analysis
    }

    func savePlanReading(_ projectId: UUID, _ a: DevPlanAnalysis, key: String) {
        guard let p = projects.first(where: { $0.id == projectId }), a.mmPerPx != nil || !a.digits.isEmpty else { return }
        readings[readingKey(p, key)] = a
        let url = readingURL(p), r = PlanReading(build: AppVersion.build, key: key, bytes: imageBytes(p), analysis: a)
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(r) { try? data.write(to: url, options: .atomic) }
        }
    }

    /// Итог разбора плана (0.7.4): цифры, масштаб, коэффициент балкона. Масштаб, заданный длиной стены, не трогаем.
    /// key — обрезка, для которой читали: пока читали, план обрезали иначе — цифры чужие, не пишем (ревью 0.7.4, п. 14).
    func saveDevPlanAnalysis(_ projectId: UUID, labels: [AreaLabel], key: String, total: Double?, kind: PlanTotalKind? = nil,
                             mmPerPx: Double?, summerCoef: Double?, groups: [[UUID]] = []) {
        guard var p = projects.first(where: { $0.id == projectId }), p.devPlan == nil || p.devPlan?.labelsKey == key else { return }
        let before = p
        var dp = p.devPlan ?? DeveloperPlan()
        dp.areaLabels = labels
        dp.areaLabelsKey = key
        dp.planTotalM2 = total
        dp.planTotalKind = total == nil ? nil : kind
        dp.autoMm = mmPerPx
        dp.summerCoef = summerCoef
        dp.labelGroups = groups.isEmpty ? nil : groups
        p.devPlan = dp
        recalcDevPlanScaleAndChecks(&p)
        if p != before { save(p) }
    }

    /// «Длина стены» (макет 0.7.4 §7): масштаб по размеру из документов; nil — снова считаем сами.
    func setDevPlanWallLength(_ projectId: UUID, a: CGPoint, b: CGPoint, mm: Int?) {
        guard var p = projects.first(where: { $0.id == projectId }) else { return }
        let px = Double(hypot(b.x - a.x, b.y - a.y))
        if let mm, px > 4 {
            p.devPlan?.scale = PlanScale(method: "wall", mmPerPx: Double(mm) / px, refMm: mm, refM2: nil, refPx: [a, b])
        } else {
            p.devPlan?.scale = nil
        }
        recalcDevPlanScaleAndChecks(&p)
        save(p)
    }

    /// Пересчитать сверку площадей (0.7.2: летние помещения не в сверке, сверка «сдвигом стен»).
    /// Зовётся с экрана объекта для объектов из 0.7.1, у которых проверки старого вида.
    func refreshDevPlanChecks(_ projectId: UUID) {
        guard var p = projects.first(where: { $0.id == projectId }), p.isUnderConstruction else { return }
        let before = p
        recalcDevPlanScaleAndChecks(&p)
        if p != before { save(p) }
    }

    func removeTracedRoom(_ projectId: UUID, roomId: UUID) {
        guard let p = projects.first(where: { $0.id == projectId }) else { return }
        deleteTracedRoom(p, roomId)
        deleteMarks(projectId, room: roomId)
        deleteMeasurements(projectId, room: roomId)
        // перечитываем после deleteMarks/deleteMeasurements
        guard var p2 = projects.first(where: { $0.id == projectId }) else { return }
        p2.rooms.removeAll { $0.id == roomId }
        p2.devPlan?.checks.removeAll { $0.room == roomId }
        recalcDevPlanScaleAndChecks(&p2)
        save(p2)
    }

    /// Автоуточнение масштаба по сумме площадей (если масштаб не задан или задан «По площади»)
    /// и пересчёт проверок `checks` для всех комнат с введённой площадью с плана.
    private func recalcDevPlanScaleAndChecks(_ p: inout ScanProject) {
        var dp = p.devPlan ?? DeveloperPlan()

        // Собираем все обведённые комнаты с известной площадью с плана, их площадь в px² и периметр в px
        var known: [(entry: RoomEntry, traced: TracedRoom, areaPx: Double, perimPx: Double, planM2: Double, summer: Bool)] = []
        for e in p.rooms where e.source == "plan" {
            guard let pm2 = e.planM2, pm2 > 0.1,
                  let tr = loadTracedRoom(p, e.id) else { continue }
            let aPx = DevPlanMask.polygonAreaPx(tr.corners)
            if aPx > 100 {
                known.append((e, tr, aPx, Self.perimeterPx(tr.corners), pm2, e.summerFactor != nil))
            }
        }
        // Балконы и лоджии (тест Т6) в масштаб не берём: застройщик меряет их до наружного края
        // ограждения, а обводят по внутреннему — масштаб «по площади» съезжал на 1–2 %.
        // Только если других комнат с площадью нет — берём и их.
        let indoor = known.filter { !$0.summer }
        let forScale = indoor.isEmpty ? known : indoor

        func checks(_ mmPerPx: Double) -> [ScaleCheck] {
            let mPerPx = mmPerPx / 1000.0
            return known.compactMap { item -> ScaleCheck? in
                let calcM2 = item.areaPx * mPerPx * mPerPx
                guard calcM2 > 0.05 else { return nil }
                let diffPct = abs(sqrt(calcM2 / item.planM2) - 1.0) * 100.0
                return ScaleCheck(method: "area", room: item.entry.id, planM2: item.planM2, diffPct: diffPct,
                                  calcM2: calcM2, perimeterM: item.perimPx * mPerPx,
                                  summer: item.summer ? true : nil)
            }
        }

        // Если длину стены человек не задал — масштаб считаем сами (0.7.4, тест Т8): главный — из разбора
        // всего плана (`autoMm`), без него голосуют обведённые комнаты. Не сошедшиеся помечаются (`outlier`)
        if dp.scale == nil || dp.scale?.method == "area" {
            let samples = forScale.map { DevPlanScaleSolver.Sample(id: $0.entry.id, planM2: $0.planM2, areaPx: $0.areaPx) }
            if let solved = DevPlanScaleSolver.solve(samples, prior: dp.autoMm) {
                let mmPerPx = solved.mmPerPx
                let used = forScale.filter { solved.used.contains($0.entry.id) }
                dp.scale = PlanScale(method: "area",
                                     mmPerPx: mmPerPx,
                                     refMm: nil,
                                     refM2: used.map(\.planM2).reduce(0, +),
                                     refPx: (used.first ?? forScale[0]).traced.corners)
                dp.checks.removeAll { $0.method == "area" }
                // Проверка появляется, когда есть 2+ комнаты с площадью с плана
                if forScale.count >= 2 {
                    dp.checks += checks(mmPerPx).map { c in
                        var c = c
                        if let r = c.room, solved.outliers.contains(r) { c.outlier = true }
                        return c
                    }
                }
            } else if let mm = dp.autoMm, mm > 0 {
                // комнаты с площадью ещё нет, но масштаб плана уже известен
                dp.scale = PlanScale(method: "area", mmPerPx: mm, refMm: nil, refM2: nil, refPx: [])
                dp.checks.removeAll { $0.method == "area" }
            } else if dp.scale?.method == "area" {
                dp.scale = nil
                dp.checks.removeAll { $0.method == "area" }
            }
        } else if let mmPerPx = dp.scale?.mmPerPx, mmPerPx > 0 {
            // Масштаб задан по стене: его не меняем, только обновляем проверки площадей
            dp.checks.removeAll { $0.method == "area" }
            dp.checks += checks(mmPerPx)
        }

        p.devPlan = dp
    }

    nonisolated static func perimeterPx(_ pts: [CGPoint]) -> Double {
        guard pts.count >= 2 else { return 0 }
        var s = 0.0
        for i in pts.indices {
            let a = pts[i], b = pts[(i + 1) % pts.count]
            s += Double(hypot(b.x - a.x, b.y - a.y))
        }
        return s
    }

    /// Единый слой геометрии комнат: скан LiDAR или ручная обводка плана застройщика.
    func planRooms(_ p: ScanProject) -> [(RoomEntry, PlanRoom)] {
        Self.loadPlanRoomsWithEntries(project: p, folder: folder(p))
    }

    /// Чтение PlanRoom с диска (потокобезопасно, можно вызывать из Task.detached).
    nonisolated static func loadPlanRoomsWithEntries(project p: ScanProject, folder: URL) -> [(RoomEntry, PlanRoom)] {
        let localDecoder = JSONDecoder()
        localDecoder.dateDecodingStrategy = .iso8601
        let dp = p.devPlan
        let mmPerPx = dp?.scale?.mmPerPx ?? 0
        let defH = dp?.ceiling ?? 2.7
        let defFlag = dp?.ceilingIsDefault ?? true
        return p.rooms.compactMap { e -> (RoomEntry, PlanRoom)? in
            guard e.status != .notScanned else { return nil }
            let tracedURL = folder.appendingPathComponent("rooms/\(e.id.uuidString).traced.json")
            if e.source == "plan" || (!FileManager.default.fileExists(atPath: folder.appendingPathComponent("rooms/\(e.id.uuidString).json").path) && FileManager.default.fileExists(atPath: tracedURL.path)) {
                guard mmPerPx > 0,
                      let data = try? Data(contentsOf: tracedURL),
                      let traced = try? localDecoder.decode(TracedRoom.self, from: data) else { return nil }
                var room = PlanBuilder.room(traced: traced, mmPerPx: mmPerPx, defaultHeight: defH, ceilingIsDefault: defFlag, id: e.id, name: e.name)
                room.isSummer = e.summerFactor != nil
                room.zones = traced.zones ?? []
                room.fitted = traced.fitted == true
                room.shownM2 = p.shownArea(e, calc: room.area)
                return (e, room)
            }
            let scanURL = folder.appendingPathComponent("rooms/\(e.id.uuidString).json")
            guard let data = try? Data(contentsOf: scanURL),
                  let room = try? JSONDecoder().decode(CapturedRoom.self, from: data) else { return nil }
            var plan = PlanBuilder.room(room, id: e.id, name: e.name)
            // «Новостройка»: голые стены — случайные «предметы» скана (ящик, стремянка) не показываем и не выгружаем
            if p.kind == .newBuilding { plan.objects = [] }
            return (e, plan)
        }
    }

    // MARK: - Карта AR

    /// Карта нужна версии 0.3, чтобы телефон «узнал» квартиру после перерыва. Пишем фоном.
    func saveWorldMap(from session: ARSession, for p: ScanProject) {
        let url = folder(p).appendingPathComponent("worldmap.arworldmap")
        session.getCurrentWorldMap { map, _ in
            guard let map,
                  let data = try? NSKeyedArchiver.archivedData(withRootObject: map, requiringSecureCoding: true)
            else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    // MARK: - Замеры

    /// Записать замер (mm = nil — удалить). Один замер на каждую величину: новый заменяет старый.
    func setMeasurement(_ projectId: UUID, room: UUID, target: UUID?, kind: Measurement.Kind, mm: Int?) {
        guard var p = projects.first(where: { $0.id == projectId }) else { return }
        var list = p.measurements ?? []
        list.removeAll { $0.roomId == room && $0.targetId == target && $0.kind == kind }
        // frame 2 — левый и правый угол по обходу контура (с 0.6)
        if let mm { list.append(Measurement(roomId: room, targetId: target, kind: kind, mm: mm, frame: 2)) }
        p.measurements = list
        save(p)
    }

    /// Лист «Стена» посмотрели и сохранили: замеры «от угла до проёма» её проёмов, введённые до 0.6,
    /// считаются проверенными в новом отсчёте сторон — замечание о смене углов снимается.
    func confirmSides(_ projectId: UUID, room: UUID, openings: [UUID]) {
        guard var p = projects.first(where: { $0.id == projectId }), var list = p.measurements else { return }
        var changed = false
        for i in list.indices {
            let m = list[i]
            guard m.roomId == room, m.frame == nil, m.kind == .openingLeft || m.kind == .openingRight,
                  let t = m.targetId, openings.contains(t) else { continue }
            list[i].frame = 2
            changed = true
        }
        guard changed else { return }
        p.measurements = list
        save(p)
    }

    /// Помещение удалено: его замеры рулеткой больше не к чему привязать.
    func deleteMeasurements(_ projectId: UUID, room: UUID) {
        guard var p = projects.first(where: { $0.id == projectId }), let list = p.measurements,
              list.contains(where: { $0.roomId == room }) else { return }
        p.measurements = list.filter { $0.roomId != room }
        save(p)
    }

    /// Планы помещений с учётом замеров.
    func adjustedPlans(_ p: ScanProject) -> Adjusted {
        let raw = PlanMarks.attach(p.marks, to: planRooms(p).map(\.1))
        let plans = (p.edits ?? PlanEdits()).apply(raw)
        var adj = Adjust.apply(plans, p.measurements ?? [])
        // проверка глубины: окно под вопросом — оранжевая метка; откос по LiDAR — если рулеткой не мерили
        var checks: [UUID: DepthCheck] = [:]
        for e in p.rooms { for (k, c) in e.depthChecks ?? [:] { if let id = UUID(uuidString: k) { checks[id] = c } } }
        let confirmed = Set(p.edits?.confirmed ?? [])
        adj.rooms = adj.rooms.map { r in
            var r = r
            r.openings = r.openings.map { o in
                var o = o
                guard let c = checks[o.id] else { return o }
                if p.kind != .newBuilding && c.warning != nil && !o.edited && !confirmed.contains(o.id.uuidString) { o.lowConfidence = true }
                if let est = c.reveal { o.revealEstimate = est }
                return o
            }
            return r
        }
        return adj
    }

    // MARK: - Проверка глубины и фото проёмов

    func cropURL(_ p: ScanProject, opening: UUID) -> URL {
        folder(p).appendingPathComponent("Фото проёмов/\(opening.uuidString).jpg")
    }

    func saveCrop(_ jpg: Data, project p: ScanProject, opening: UUID) {
        let url = cropURL(p, opening: opening)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? jpg.write(to: url, options: .atomic)
    }

    func depthCheck(_ p: ScanProject, opening: UUID) -> DepthCheck? {
        p.rooms.lazy.compactMap { $0.depthChecks?[opening.uuidString] }.first
    }

    func deleteCrops(_ p: ScanProject, keys: [String]) {
        for k in keys {
            if let id = UUID(uuidString: k) { try? FileManager.default.removeItem(at: cropURL(p, opening: id)) }
        }
    }

    /// «Да, это окно»: оставить как в скане, вопрос снят.
    func confirmOpening(_ projectId: UUID, opening: UUID) {
        guard var p = projects.first(where: { $0.id == projectId }) else { return }
        var e = p.edits ?? PlanEdits()
        var list = e.confirmed ?? []
        if !list.contains(opening.uuidString) { list.append(opening.uuidString) }
        e.confirmed = list
        p.edits = e
        save(p)
    }

    // MARK: - Метки инженерии

    func markPhotoURL(_ p: ScanProject, mark: UUID) -> URL {
        folder(p).appendingPathComponent("Фото меток/\(mark.uuidString).jpg")
    }

    /// Имя фото метки в комплекте «на компьютер» (то же имя пишется в JSON).
    nonisolated static func markPhotoName(room: String, title: String, id: UUID) -> String {
        "\(safeName(room)) — метка — \(safeName(title)) — \(id.uuidString.prefix(8)).jpg"
    }

    /// Заменить все метки помещения (после съёмки, после листа «Стена»).
    /// Фото меток, которых больше нет, удаляются; photos — новые снимки со съёмки.
    func setMarks(_ projectId: UUID, room: UUID, marks: [Mark], photos: [UUID: Data] = [:]) {
        guard var p = projects.first(where: { $0.id == projectId }) else { return }
        var list = p.marks ?? []
        let keep = Set(marks.map(\.id))
        for old in list where old.roomId == room && !keep.contains(old.id) {
            try? FileManager.default.removeItem(at: markPhotoURL(p, mark: old.id))
        }
        list.removeAll { $0.roomId == room }
        list.append(contentsOf: marks)
        for (id, jpg) in photos where keep.contains(id) {
            let url = markPhotoURL(p, mark: id)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? jpg.write(to: url, options: .atomic)
        }
        p.marks = list
        save(p)
    }

    /// Изменить одну метку (тип, место, «убрана» в «Правке плана»).
    func updateMark(_ projectId: UUID, _ mark: Mark) {
        guard var p = projects.first(where: { $0.id == projectId }), var list = p.marks,
              let i = list.firstIndex(where: { $0.id == mark.id }) else { return }
        list[i] = mark
        p.marks = list
        save(p)
    }

    /// Пересъёмка или удаление помещения: его метки и их фото больше не нужны.
    func deleteMarks(_ projectId: UUID, room: UUID) {
        guard let p = projects.first(where: { $0.id == projectId }),
              (p.marks ?? []).contains(where: { $0.roomId == room }) else { return }
        setMarks(projectId, room: room, marks: [])
    }

    // MARK: - Правки плана

    /// Тип проёма (door, window, opening, wall); nil — как в скане.
    func setOpeningEdit(_ projectId: UUID, opening: UUID, code: String?) {
        setOpeningEdits(projectId, openings: [opening], code: code)
    }

    /// Одна правка на обе стороны двери между комнатами.
    func setOpeningEdits(_ projectId: UUID, openings: [UUID], code: String?) {
        guard var p = projects.first(where: { $0.id == projectId }) else { return }
        var e = p.edits ?? PlanEdits()
        for o in openings { e.openings[o.uuidString] = code }
        p.edits = e
        save(p)
    }

    /// Правка предмета; nil — вернуть как в скане.
    func setObjectEdit(_ projectId: UUID, object: UUID, edit: ObjectEdit?) {
        guard var p = projects.first(where: { $0.id == projectId }) else { return }
        var e = p.edits ?? PlanEdits()
        e.objects[object.uuidString] = edit
        p.edits = e
        save(p)
    }

    func clearEdits(_ projectId: UUID) {
        guard var p = projects.first(where: { $0.id == projectId }) else { return }
        p.edits = nil
        save(p)
    }

    // MARK: - Экспорт

    /// Комплект «на компьютер» в папке Экспорт/<Адрес> <дата>/:
    ///   план.pdf  — план с размерами и площадями (откроется где угодно, можно печатать);
    ///   3D.usdz   — модель (Blender: Файл › Импорт › Universal Scene Description; на Mac/iPhone — двойным нажатием);
    ///   данные.json — для нашей программы на компьютере (точный план, 3D в Blender, замеры).
    /// furniture = false — «пустая коробка» во всех файлах: стены, пол, проёмы, метки, без предметов RoomPlan.
    func exportPackage(_ p: ScanProject, formats: Set<ExportFormat> = Set(ExportFormat.allCases),
                       furniture: Bool = true, includeSourcePlan: Bool = true) async throws -> [URL] {
        let rooms = scannedRooms(p)
        let adjusted = adjustedPlans(p)
        guard !adjusted.rooms.isEmpty else { throw StoreError.nothingScanned }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH-mm"
        let name = Self.safeName(p.title)
        let dir = Self.exportRoot.appendingPathComponent("\(name) \(f.string(from: Date()))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let isUC = p.isUnderConstruction, furniture = furniture && !p.noFurniture
        // без мебели предметы убираются из плана до всех форматов — ни один файл их не получит
        let plans = furniture ? adjusted.rooms : adjusted.rooms.map { r -> PlanRoom in
            var r = r
            r.objects = []
            r.removedObjects = []
            return r
        }
        var urls: [URL] = []
        if formats.contains(.pdf) {
            let pdf = dir.appendingPathComponent("\(name) — план.pdf")
            try PlanPDF.write(project: p, plans: plans, note: adjusted.summary,
                              showFurniture: furniture,
                              sourceImage: isUC ? workingDevPlanImage(p) : nil,
                              to: pdf)
            urls.append(pdf)
        }
        if formats.contains(.dxf) {
            let dxf = dir.appendingPathComponent("\(name) — план.dxf")
            let note = isUC ? "По плану застройщика, не обмер · точность \((p.devPlan ?? DeveloperPlan()).accuracyWord)" : nil
            try PlanDXF.write(plans, title: p.title, sourceNote: note, to: dxf)
            urls.append(dxf)
        }
        let needs3D = formats.contains(.usdz) || formats.contains(.obj) || formats.contains(.glb)
        if needs3D {
            let mesh = Mesh3D.build(plans, furniture: furniture)
            let suffix = isUC ? " — план застройщика" : ""
            if formats.contains(.usdz) {
                let usdz = dir.appendingPathComponent("\(name) — 3D\(suffix).usdz")
                try mesh.writeUSDZ(to: usdz)
                urls.append(usdz)
            }
            if formats.contains(.obj) {
                let obj = dir.appendingPathComponent("\(name) — 3D\(suffix).obj")
                let mtl = try mesh.writeOBJ(to: obj)
                urls += [obj, mtl]
            }
            if formats.contains(.glb) {
                let glb = dir.appendingPathComponent("\(name) — 3D\(suffix).glb")
                try mesh.writeGLB(to: glb, source: isUC ? "developerPlan" : nil)
                urls.append(glb)
            }
        }
        if isUC && includeSourcePlan {
            let src = devPlanOriginalURL(p) ?? devPlanImageURL(p)
            if FileManager.default.fileExists(atPath: src.path) {
                let ext = src.pathExtension.isEmpty ? "jpg" : src.pathExtension.lowercased()
                let dst = dir.appendingPathComponent("\(name) — исходный план.\(ext)")
                try? FileManager.default.removeItem(at: dst)
                if (try? FileManager.default.copyItem(at: src, to: dst)) != nil { urls.append(dst) }
            }
        }
        if formats.contains(.photos) {
            // имя: помещение, тип, ответ пользователя, вердикт LiDAR, начало id — по имени понятно, что на фото
            let all = adjusted.rooms
            for e in p.rooms {
                for (key, c) in e.depthChecks ?? [:] {
                    guard let id = UUID(uuidString: key) else { continue }
                    let src = cropURL(p, opening: id)
                    guard FileManager.default.fileExists(atPath: src.path) else { continue }
                    let o = all.first { $0.id == e.id }.flatMap { r in (r.openings + r.removedOpenings).first { $0.id == id } }
                    let label = (p.edits?.openings[key]).map { $0 == "wall" ? "стена" : PlanRoom.OpeningKind(code: $0)?.title.lowercased() ?? $0 }
                        ?? (p.edits?.confirmed?.contains(key) == true ? "подтверждено" : "без ответа")
                    let kind = o?.kind.title ?? "Проём"
                    let dst = dir.appendingPathComponent("\(Self.safeName(e.name)) — \(kind) — \(label) — LiDAR \(c.verdict.rawValue) — \(key.prefix(8)).jpg")
                    try? FileManager.default.removeItem(at: dst)
                    if (try? FileManager.default.copyItem(at: src, to: dst)) != nil { urls.append(dst) }
                }
            }
            // фото меток: помещение, название метки, начало id
            for m in p.marks ?? [] where m.photo && !m.deleted {
                let src = markPhotoURL(p, mark: m.id)
                guard FileManager.default.fileExists(atPath: src.path) else { continue }
                let room = p.room(m.roomId)?.name ?? "Помещение"
                let dst = dir.appendingPathComponent(Self.markPhotoName(room: room, title: p.markTitle(m), id: m.id))
                try? FileManager.default.removeItem(at: dst)
                if (try? FileManager.default.copyItem(at: src, to: dst)) != nil { urls.append(dst) }
            }
        }
        if formats.contains(.json) {
            let json = dir.appendingPathComponent("\(name) — данные.json")
            var solved = adjusted
            solved.rooms = plans
            try await ScanExporter.exportProject(p, rooms: rooms, adjusted: solved, furniture: furniture)
                .write(to: json, options: .atomic)
            urls.append(json)
        }
        return urls
    }

    /// Своя 3D-модель для просмотра на телефоне: с замерами и правками.
    /// Ей же пользуется и шторка съёмки — одна модель везде.
    func scene3D(_ p: ScanProject) -> View3D? {
        let plans = adjustedPlans(p).rooms
        guard !plans.isEmpty else { return nil }
        return Mesh3D.build(plans).viewer()
    }

    // MARK: - Служебное

    enum StoreError: LocalizedError {
        case nothingScanned
        var errorDescription: String? { "Ещё ни одно помещение не снято" }
    }

    nonisolated static func safeName(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        let cleaned = s.components(separatedBy: bad).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Объект" : String(cleaned.prefix(60))
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}

/// Что можно отправить на компьютер. Выбор запоминается.
enum ExportFormat: String, CaseIterable, Identifiable {
    case pdf, dxf, usdz, obj, glb, json, photos
    var id: String { rawValue }

    var title: String {
        switch self {
        case .pdf: return "План — PDF"
        case .dxf: return "План — DXF"
        case .usdz: return "3D — USDZ"
        case .obj: return "3D — OBJ"
        case .glb: return "3D — GLB"
        case .json: return "Данные — JSON"
        case .photos: return "Фото окон, дверей и меток"
        }
    }

    var hint: String {
        switch self {
        case .pdf: return "Открыть на любом устройстве, распечатать"
        case .dxf: return "Чертёж: AutoCAD, nanoCAD, ArchiCAD, КОМПАС"
        case .usdz: return "Blender, просмотр на iPhone и Mac"
        case .obj: return "Почти любая 3D-программа: 3ds Max, SketchUp, Blender, ArchiCAD, Revit (вместе с файлом цветов .mtl)"
        case .glb: return "Blender, просмотр в браузере и в Windows"
        case .json: return "Для нашей программы на компьютере и проверки расчёта"
        case .photos: return "Снимки со съёмки — чтобы свериться с фото при проектировании"
        }
    }

    var icon: String {
        switch self {
        case .pdf: return "doc.richtext"
        case .dxf: return "pencil.and.ruler"
        case .usdz, .obj, .glb: return "cube"
        case .json: return "curlybraces"
        case .photos: return "photo.on.rectangle"
        }
    }

    static let defaults: Set<ExportFormat> = [.pdf, .usdz, .json]
}

// MARK: - Работа с картинкой плана застройщика

extension UIImage {
    /// Привести ориентацию EXIF к `.up`, чтобы `cgImage` и `size` всегда совпадали по осям.
    func normalizedUp() -> UIImage {
        if imageOrientation == .up, scale == 1 { return self }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let pixelSize = CGSize(width: size.width * scale, height: size.height * scale)
        return UIGraphicsImageRenderer(size: pixelSize, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: pixelSize))
        }
    }

    /// Уменьшить картинку так, чтобы длинная сторона была не больше `maxSide` пикселей (для JPEG до 4096 px).
    func downscaled(maxSide: CGFloat) -> UIImage {
        let up = normalizedUp()
        let mx = max(up.size.width, up.size.height)
        guard mx > maxSide, mx > 0 else { return up }
        let k = maxSide / mx
        let target = CGSize(width: (up.size.width * k).rounded(), height: (up.size.height * k).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            up.draw(in: CGRect(origin: .zero, size: target))
        }
    }

    /// Повернуть на 0 / 90 / 180 / 270° по часовой стрелке (в пикселях, scale = 1).
    func rotatedBy(degrees: Int) -> UIImage {
        let up = normalizedUp()
        let deg = ((degrees % 360) + 360) % 360
        guard deg != 0 else { return up }
        let swapAxes = deg == 90 || deg == 270
        let newSize = swapAxes ? CGSize(width: up.size.height, height: up.size.width) : up.size
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: newSize, format: format).image { ctx in
            ctx.cgContext.translateBy(x: newSize.width / 2, y: newSize.height / 2)
            ctx.cgContext.rotate(by: CGFloat(deg) * .pi / 180)
            up.draw(in: CGRect(x: -up.size.width / 2, y: -up.size.height / 2,
                               width: up.size.width, height: up.size.height))
        }
    }

    /// Обрезать по прямоугольнику в пикселях картинки (scale = 1).
    func cropped(to rect: CGRect) -> UIImage {
        let up = normalizedUp()
        guard let cg = up.cgImage else { return up }
        let bounds = CGRect(x: 0, y: 0, width: cg.width, height: cg.height)
        let clipped = rect.integral.intersection(bounds)
        guard clipped.width >= 20, clipped.height >= 20, let sub = cg.cropping(to: clipped) else { return up }
        return UIImage(cgImage: sub, scale: 1, orientation: .up)
    }
}
