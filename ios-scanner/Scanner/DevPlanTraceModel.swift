import SwiftUI
import UIKit

// MARK: - Обводка плана застройщика: состояние и логика (0.7.4, макет «три режима» §4–8)

/// Вид плана: сколько точек экрана на пиксель картинки и какая точка картинки в центре.
/// Картинка, контуры, подписи и ручки рисуются одним преобразованием — поэтому всегда едут вместе.
struct PlanCamera: Equatable {
    var k: CGFloat = 1
    var c: CGPoint = .zero

    func screen(_ p: CGPoint, _ size: CGSize) -> CGPoint {
        CGPoint(x: (p.x - c.x) * k + size.width / 2, y: (p.y - c.y) * k + size.height / 2)
    }

    func image(_ p: CGPoint, _ size: CGSize) -> CGPoint {
        CGPoint(x: (p.x - size.width / 2) / k + c.x, y: (p.y - size.height / 2) / k + c.y)
    }
}

/// Тексты обводки: одинаковые числа и слова на всех карточках.
enum TraceText {
    /// «19,3»
    static func m2(_ v: Double) -> String { String(format: "%.1f", v).replacingOccurrences(of: ".", with: ",") }
    /// «14,23» — как на плане.
    static func plan(_ v: Double) -> String { String(format: "%.2f", v).replacingOccurrences(of: ".", with: ",") }
    /// «3 643 мм» / «364,3 см»
    static func length(_ mm: Double, _ units: Units) -> String {
        guard units == .mm else { return units.format(meters: mm / 1000) + " см" }
        let v = Int(mm.rounded())
        return (v >= 1000 ? "\(v / 1000)\u{00A0}" + String(format: "%03d", v % 1000) : "\(v)") + " мм"
    }

    static func lower(_ s: String) -> String { s.prefix(1).lowercased() + s.dropFirst() }

    static func count(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
        let d = n % 10, h = n % 100
        if d == 1 && h != 11 { return one }
        return (2...4).contains(d) && !(12...14).contains(h) ? few : many
    }

    /// «Здесь две площади» (тест Т8-Б п. 4: слово «две» стояло и при трёх).
    static func areasWord(_ n: Int) -> String {
        switch n {
        case 2: return "две площади"
        case 3: return "три площади"
        case 4: return "четыре площади"
        default: return "\(n) " + count(n, "площадь", "площади", "площадей")
        }
    }

    /// «3,42 и 4,49», «2,16, 4,09 и 5,56»
    static func list(_ v: [String]) -> String {
        v.count < 2 ? v.first ?? "" : v.dropLast().joined(separator: ", ") + " и " + (v.last ?? "")
    }
}

@MainActor
final class DevPlanTraceModel: ObservableObject {
    enum Step { case rooms, doors, height }
    enum Method: String { case auto, box, points }
    enum Tone { case info, ok, warn }
    enum RoomState { case unchecked, ok, off }

    enum Tool: String, CaseIterable {
        case door, window, opening
        var title: String { self == .door ? "Дверь" : self == .window ? "Окно" : "Проём без двери" }
        var icon: String {
            self == .door ? "door.left.hand.open" : self == .window ? "window.vertical.closed" : "rectangle.portrait.arrowtriangle.2.inward"
        }
    }

    struct Item: Identifiable, Equatable {
        var entry: RoomEntry
        var traced: TracedRoom
        var id: UUID { entry.id }
    }

    /// Комната в работе.
    struct Draft: Equatable {
        var id = UUID()
        /// Комната уже сохранена раньше (или это помещение из «Нашли сами») — «Отменить» вернёт прежнюю.
        var existing = false
        var proposal: Int?
        var shape: RoomShape
        var labelIds: [UUID] = []
        var type: RoomType = .living
        var name: String?
        var method: Method = .auto
        var zones: [TracedZone]?
        /// «По углам»: уже поставленные углы.
        var path: [CGPoint]?
        /// Угол с этим номером тянется свободно («Косой угол»).
        var free: Int?
        /// Контур балкона, подобранный под цифру плана: пока человек его не тронул, «сходится» не пишем.
        var fitted: RoomShape?
        var approx: Bool { fitted != nil && fitted == shape }
    }

    /// Помещение, найденное на плане само: ещё не комната объекта, ждёт «Всё верно».
    typealias Proposal = FoundRoom

    /// Что было до правки: последняя «Отменить» возвращает это и на диск (ревью 0.7.4, п. 5).
    private enum Origin { case room(Item?), found(Int, Proposal) }

    /// Вопрос «Здесь две площади».
    struct Ask: Equatable {
        var proposal: Int
        /// Открыть комнату после ответа (запасной путь) или показать следующий вопрос и «Нашли …».
        var openRoom: Bool
    }

    enum Bubble: Equatable { case wall(Int), corner(Int) }

    enum Card: Equatable {
        case loading, ask, overview, list, searching, room, mismatch(UUID), allOff, pickWall, done, doors, opening, height
    }

    struct Note: Equatable {
        var text: String
        var tone: Tone = .info
        var id = 0
    }

    struct Loupe: Equatable {
        var point: CGPoint
        var right: Bool
        var text: String?
        var snapped = false
    }

    struct Selection: Equatable { var room: UUID; var opening: UUID }

    // данные
    let projectId: UUID
    private(set) weak var store: ProjectStore?
    @Published private(set) var image: UIImage?
    @Published private(set) var labels: [AreaLabel] = []
    @Published private(set) var rooms: [Item] = []
    @Published private(set) var proposals: [Proposal] = []
    @Published private(set) var analysis: DevPlanAnalysis?
    private var edges: PlanEdges?
    private var mask: DevPlanMask?
    /// Итог из таблички (с балконом по её коэффициенту) и проверен ли он сложением площадей.
    @Published private(set) var planTotal: Double?
    private(set) var totalChecked = false
    private(set) var totalKind: PlanTotalKind = .full
    /// Как нашлось само — для «Начать заново».
    private var foundItself: [Proposal] = []

    // экран
    @Published var camera = PlanCamera()
    @Published private(set) var size: CGSize = .zero
    @Published private(set) var step: Step = .rooms
    @Published private(set) var overview = false
    @Published private(set) var ask: Ask?
    @Published private(set) var draft: Draft?
    @Published private(set) var searching = false
    private(set) var searchLabel: Double?
    @Published private(set) var mismatch: UUID?
    @Published private(set) var allOffDismissed = false
    @Published var pickWall = false
    @Published var bubble: Bubble?
    @Published private(set) var loupe: Loupe?
    @Published private(set) var note: Note?
    @Published var tool: Tool = .door
    @Published var selected: Selection?
    @Published private(set) var cross: (point: CGPoint, snapped: Bool, closes: Bool)?
    /// Под пальцем: стена или угол (для крупной ручки и зелёной стороны).
    @Published private(set) var active: Bubble?
    @Published private(set) var activeSnapped = false
    /// Протяжка нового проёма: стена и концы, px.
    @Published private(set) var drawing: (room: Int, wall: Int, a: Double, b: Double)?
    @Published var lengthWall: (a: CGPoint, b: CGPoint)?
    @Published private(set) var resumed = false
    private(set) var lastRoom: UUID?

    private var draftUndo: [(draft: Draft, label: String)] = []
    private var origin: Origin?
    /// Комнату в работе уже записали (экран свернули): «Отменить» до конца должна вернуть и файл.
    private var draftSaved = false
    private var doorsUndo: [(rooms: [Item], label: String)] = []
    private var noteSerial = 0
    private var searchTask: Task<Void, Never>?
    private var searchSerial = 0
    private let haptic = UIImpactFeedbackGenerator(style: .light)

    init(projectId: UUID) { self.projectId = projectId }

    var units: Units { Units(rawValue: UserDefaults.standard.string(forKey: "units") ?? "") ?? .mm }
    var project: ScanProject? { store?.projects.first { $0.id == projectId } }

    /// Миллиметров в пикселе. До первой комнаты на плане без цифр — грубая оценка по высоте надписей.
    var mm: Double {
        if let m = project?.devPlan?.scale?.mmPerPx, m > 0 { return m }
        if let m = analysis?.mmPerPx { return m }
        if let d = draft, let p = planM2(d.labelIds), d.shape.areaPx > 100 { return 1000 * (p / d.shape.areaPx).squareRoot() }
        let hs = labels.map(\.heightPx).sorted()
        if let h = hs.isEmpty ? nil : hs[hs.count / 2], h > 2 { return 260 / h }
        return 10_000 / Double(max(image?.size.width ?? 1000, image?.size.height ?? 1000, 1))
    }

    private var hasMm: Bool { (project?.devPlan?.scale?.mmPerPx ?? analysis?.mmPerPx ?? 0) > 0 }

    func px(_ mmLen: Double) -> Double { mmLen / max(mm, 0.01) }
    func areaM2(_ c: [CGPoint]) -> Double { DevPlanMask.polygonAreaPx(c) * mm * mm / 1e6 }

    func planM2(_ ids: [UUID]) -> Double? {
        let v = ids.compactMap { id in labels.first { $0.id == id }?.value }
        return v.isEmpty ? nil : v.reduce(0, +)
    }

    // MARK: - Загрузка и разбор плана

    /// С чего продолжить обводку, когда пришли с экрана объекта.
    enum Focus: Equatable {
        case label(UUID)
        case room(UUID)
    }
    private var focus: Focus?

    func start(_ store: ProjectStore, at first: Step = .rooms, focus: Focus? = nil) {
        guard self.store == nil else { return }
        self.store = store
        self.focus = focus
        step = first
        reloadRooms()
        resumed = !rooms.isEmpty
        guard let p = project else { return }
        let url = store.devPlanImageURL(p), rotation = p.devPlan?.rotation ?? 0, crop = p.devPlan?.crop
        let key = p.devPlan?.labelsKey ?? "", known = store.planReading(p)
        Task {
            let img = await Task.detached(priority: .userInitiated) {
                ProjectStore.workingImage(url: url, rotation: rotation, crop: crop, decode: true)
            }.value
            image = img
            fitAll(animated: false)
            guard let img, let cg = img.cgImage else { return }
            // план с этой обрезкой уже читали — второй раз человек не ждёт (ревью 0.7.4, п. 10)
            if let a = known {
                edges = await Task.detached(priority: .userInitiated) { PlanEdges(cg) }.value
                return finishAnalysis(a, key: key)
            }
            let digits = DevPlanOCR.digits(from: await DevPlanOCR.readWords(in: img))
            let out = await Task.detached(priority: .userInitiated) { () -> (DevPlanAnalysis, PlanEdges?) in
                (DevPlanAnalysis.run(image: cg, digits: digits), PlanEdges(cg))
            }.value
            edges = out.1
            self.store?.savePlanReading(projectId, out.0, key: key)
            finishAnalysis(out.0, key: key)
        }
    }

    private func reloadRooms() {
        guard let store, let p = project else { return }
        rooms = p.rooms.compactMap { e in store.loadTracedRoom(p, e.id).map { Item(entry: e, traced: $0) } }
    }

    /// Разбор готов: список площадей, масштаб, найденные помещения — и первый экран.
    /// key — обрезка, для которой читали: пока читали, план обрезали иначе — этот результат уже не нужен.
    func finishAnalysis(_ a: DevPlanAnalysis, key: String) {
        guard let p = project, (p.devPlan?.labelsKey ?? "") == key else { return }
        let old = p.devPlan?.areaLabelsKey == p.devPlan?.labelsKey ? p.devPlan?.areaLabels ?? [] : []
        var ids: [Int: UUID] = [:]
        var list: [AreaLabel] = []
        for (i, d) in a.digits.enumerated() where !d.inTable && !d.inParens {
            let c = CGPoint(x: d.rect.midX, y: d.rect.midY), h = Double(d.rect.height)
            // та же цифра, что в прошлый раз, — с прежним id: за неё держатся готовые комнаты
            let same = old.first { abs($0.value - d.value) < 0.005 && TraceGeometry.dist($0.point, c) < 2.5 * max(h, $0.heightPx) }
            let l = AreaLabel(id: same?.id ?? d.id ?? UUID(), value: d.value, point: c, heightPx: h, word: same?.word, isRoom: same?.isRoom ?? true)
            ids[i] = l.id
            list.append(l)
        }
        // цифры готовых комнат и поправленных находок, которых в этот раз не прочли, не теряем
        let saved = p.devPlan?.foundKey == key ? p.devPlan?.foundRooms : nil
        let used = Set(rooms.flatMap(\.traced.labels) + (saved ?? []).flatMap(\.labelIds))
        for l in old where used.contains(l.id) && !list.contains(where: { $0.id == l.id }) { list.append(l) }
        labels = list
        analysis = a
        foundItself = a.rooms.compactMap { r in
            guard DevPlanAnalysis.fits(r.planM2 * (1 + r.error), r.planM2), r.corners.count >= 4 else { return nil }
            let zones = r.zones.map { z in TracedZone(planM2: a.digits[z.digit].value, corners: z.corners) }
            return Proposal(labelIds: r.digits.compactMap { ids[$0] }, corners: r.corners, type: r.type ?? Self.typeByArea(r.planM2),
                            zones: zones, answered: r.digits.count < 2, fitted: r.outside ? true : nil)
        }
        // человек уже поправлял найденное — показываем его правки, а не то, что нашли мы
        proposals = saved ?? foundItself
        let summerIds = Set(a.summerRooms.flatMap { a.rooms[$0].digits.compactMap { ids[$0] } })
        let coef = a.summerFactor
        let outIds = Set(a.rooms.filter { $0.outside || $0.type == .balcony || $0.type == .loggia }.flatMap { $0.digits.compactMap { ids[$0] } })
        // какая из трёх площадей стоит в табличке: с коэффициентом, целиком или без балконов
        func total(_ part: (AreaLabel) -> Double) -> Double { list.filter(\.isRoom).map(part).reduce(0, +) }
        let full = total { $0.value }
        var kinds: [(PlanTotalKind, Double)] = [(.full, full), (.rooms, total { outIds.contains($0.id) ? 0 : $0.value })]
        if let c = coef { kinds.insert((.reduced, total { summerIds.contains($0.id) ? $0.value * c : $0.value }), at: 0) }
        let hit = kinds.first { k in k.1 > 1 && a.tableValues.contains { abs($0 - k.1) < 0.03 } }
        totalChecked = hit != nil
        totalKind = hit?.0 ?? .full
        planTotal = hit?.1 ?? (full > 0 ? full : nil)
        store?.saveDevPlanAnalysis(projectId, labels: list, key: key, total: hit?.1, kind: hit?.0,
                                   mmPerPx: a.mmPerPx, summerCoef: coef,
                                   groups: foundItself.map(\.labelIds).filter { $0.count > 1 })
        reloadRooms()
        openFirstCard()
        if step == .doors { placeFoundOpenings() }
    }

    private func openFirstCard() {
        guard rooms.isEmpty, draft == nil else {
            let f = focus
            focus = nil
            if step == .rooms, draft == nil {
                // кнопка объекта «Обвести 4,49 м²» открывает ровно эту комнату
                if case .label(let id)? = f, let l = undone.first(where: { $0.id == id }) { return startRoom(l) }
                if case .room(let id)? = f, rooms.contains(where: { $0.id == id }) { return edit(id) }
            }
            if resumed, step == .rooms { say("Всё сохранено, продолжаем") }
            return
        }
        guard !proposals.isEmpty else { return }
        overview = true
        nextAsk()
    }

    private func nextAsk() {
        ask = proposals.firstIndex { !$0.answered }.map { Ask(proposal: $0, openRoom: false) }
        if let a = ask { fit(proposals[a.proposal].corners) } else { fitAll() }
    }

    var loading: Bool { analysis == nil }

    // MARK: - Карточка

    var card: Card {
        if step == .height { return .height }
        if step == .doors { return selected != nil ? .opening : .doors }
        if loading && draft == nil { return .loading }
        if ask != nil { return .ask }
        if searching { return .searching }
        if draft != nil { return .room }
        if overview { return .overview }
        if pickWall { return .pickWall }
        if let m = mismatch { return .mismatch(m) }
        if allOff && !allOffDismissed { return .allOff }
        if undone.isEmpty && !rooms.isEmpty && !labels.isEmpty { return .done }
        return .list
    }

    /// Строка 2 карточки: сообщение о последнем действии или подсказка состояния. Пустой не бывает.
    func say(_ text: String, _ tone: Tone = .info) {
        noteSerial += 1
        let id = noteSerial
        note = Note(text: text, tone: tone, id: id)
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if self?.note?.id == id { self?.note = nil }
        }
    }

    // MARK: - Что обведено

    private var done: Set<UUID> { Set(rooms.flatMap { doneLabels($0) }) }

    /// Цифры, которые закрывает комната: свои, а у комнаты без цифр — лежащие внутри контура.
    private func doneLabels(_ r: Item) -> [UUID] {
        let own = r.traced.labels
        return own.isEmpty ? labels.filter { DevPlanOCR.pointInPolygon($0.point, r.traced.corners) }.map(\.id) : own
    }

    /// Ещё не обведённые площади, большие — первыми.
    var undone: [AreaLabel] {
        let d = done
        return labels.filter { $0.isRoom && !d.contains($0.id) }.sorted { $0.value > $1.value }
    }

    var nextLabel: AreaLabel? { undone.first }

    /// Сколько всего помещений: 14,23 + 5,06 — одно.
    var roomsTotal: Int {
        let d = done
        let left = labels.filter { $0.isRoom && !d.contains($0.id) }.map(\.id)
        var groups = 0, seen = Set<UUID>()
        for id in left where !seen.contains(id) {
            groups += 1
            seen.formUnion(proposals.first { $0.labelIds.contains(id) }?.labelIds ?? [id])
        }
        return rooms.count + groups
    }

    /// Площадь готовых комнат так же, как считает табличка (балкон — с коэффициентом).
    var doneM2: Double {
        guard let p = project else { return 0 }
        return rooms.map { r in
            let a = p.shownArea(r.entry, calc: areaM2(r.traced.corners))
            guard let f = p.summerFactor(r.entry) else { return a }
            return totalKind == .full ? a : totalKind == .rooms ? 0 : a * f
        }.reduce(0, +)
    }

    func state(_ r: Item) -> RoomState {
        guard let plan = r.entry.planM2, plan > 0.1 else { return .unchecked }
        let calc = areaM2(r.traced.corners), summer = r.entry.summerFactor != nil
        if !DevPlanAnalysis.matches(calc, plan, summer: summer) { return rooms.count > 1 ? .off : .unchecked }
        // балкон подогнали под цифру сами — она ничего не доказывает (ревью 0.7.4, п. 3)
        if r.traced.fitted == true { return .unchecked }
        // одна комната: сверять не с чем (тест Т8-А п. 16, Т8-Б п. 11)
        return rooms.count > 1 && DevPlanAnalysis.fits(calc, plan) ? .ok : .unchecked
    }

    func shown(_ r: Item) -> Double {
        project?.shownArea(r.entry, calc: areaM2(r.traced.corners)) ?? areaM2(r.traced.corners)
    }

    /// Не сходится больше половины комнат — нужна длина стены (макет §7).
    private var allOff: Bool {
        guard project?.devPlan?.scale?.method != "wall" else { return false }
        let st = rooms.filter { $0.entry.planM2 != nil && $0.entry.planAccepted != true }.map(state)
        return st.count >= 3 && st.filter { $0 == .off }.count * 2 > st.count
    }

    /// Дверь вышла меньше 500 мм — подозрительно (тест Т8-Б п. 2).
    var narrowDoor: Double? {
        rooms.flatMap { r in r.traced.openings.filter { $0.kind == "door" }.map { abs($0.bPx - $0.aPx) * mm } }.filter { $0 < 500 }.min()
    }

    // MARK: - Вид

    func layout(_ s: CGSize) {
        guard s.width > 10, s.height > 10, s != size else { return }
        let first = size == .zero
        size = s
        if first { fitAll(animated: false) }
    }

    private var baseK: CGFloat {
        guard let img = image, size.width > 40, size.height > 40 else { return 1 }
        return max(0.01, min((size.width - 20) / max(img.size.width, 1), (size.height - 20) / max(img.size.height, 1)))
    }

    static let maxK: CGFloat = 6
    var zoomed: Bool {
        guard let img = image else { return false }
        return camera.k > baseK * 1.05 || abs(camera.c.x - img.size.width / 2) * camera.k > 10 || abs(camera.c.y - img.size.height / 2) * camera.k > 10
    }

    private func set(_ c: PlanCamera, animated: Bool) {
        if animated { withAnimation(.easeInOut(duration: 0.25)) { camera = c } } else { camera = c }
        updateCross()
    }

    /// Край плана не уходит дальше середины экрана.
    private func clamped(_ c: PlanCamera) -> PlanCamera {
        guard let img = image else { return c }
        var c = c
        c.k = min(max(c.k, baseK * 0.9), max(Self.maxK, baseK))
        c.c.x = min(max(c.c.x, 0), img.size.width)
        c.c.y = min(max(c.c.y, 0), img.size.height)
        return c
    }

    func fitAll(animated: Bool = true) {
        guard let img = image, size != .zero else { return }
        set(PlanCamera(k: baseK, c: CGPoint(x: img.size.width / 2, y: img.size.height / 2)), animated: animated)
    }

    /// Комната занимает 80 % ширины или высоты.
    func fit(_ pts: [CGPoint], animated: Bool = true) {
        guard size != .zero, let x0 = pts.map(\.x).min(), let x1 = pts.map(\.x).max(), let y0 = pts.map(\.y).min(), let y1 = pts.map(\.y).max() else { return }
        let k = min(0.8 * size.width / max(x1 - x0, 4), 0.8 * size.height / max(y1 - y0, 4))
        set(clamped(PlanCamera(k: k, c: CGPoint(x: (x0 + x1) / 2, y: (y0 + y1) / 2))), animated: animated)
    }

    // MARK: - «Здесь две площади»

    var askValues: [Double] {
        guard let a = ask, a.proposal < proposals.count else { return [] }
        return proposals[a.proposal].labelIds.compactMap { id in labels.first { $0.id == id }?.value }
    }

    func answer(twoZones: Bool) {
        guard let a = ask, a.proposal < proposals.count else { return }
        proposals[a.proposal].answered = true
        proposals[a.proposal].twoZones = twoZones
        ask = nil
        saveFound()
        if a.openRoom { open(proposal: a.proposal, inOverview: false) } else { nextAsk() }
    }

    /// Части помещения: найденная граница у одной зоны, остальные — без границы.
    private func zones(_ p: Proposal) -> [TracedZone]? {
        guard p.twoZones else { return nil }
        return p.labelIds.compactMap { id in labels.first { $0.id == id }?.value }.sorted(by: >).map { v in
            p.zones.first { abs($0.planM2 - v) < 0.005 } ?? TracedZone(planM2: v)
        }
    }

    // MARK: - «Нашли всё сами»

    /// Все площади плана нашлись сами.
    var foundAll: Bool {
        let got = Set(proposals.flatMap(\.labelIds))
        return !labels.isEmpty && labels.allSatisfy { !$0.isRoom || got.contains($0.id) }
    }

    var notFound: [AreaLabel] {
        let got = Set(proposals.flatMap(\.labelIds))
        return labels.filter { $0.isRoom && !got.contains($0.id) }.sorted { $0.value > $1.value }
    }

    /// «Всё верно»: сохраняем все найденные помещения разом и ставим двери и окна.
    func acceptAll() {
        saveProposals()
        if undone.isEmpty { goDoors() } else if let l = nextLabel { startRoom(l) }
    }

    private func saveProposals() {
        guard let p = project else { return }
        var used = Set(p.rooms.map(\.name)), items: [Item] = []
        for q in proposals where !rooms.contains(where: { !Set($0.traced.labels).isDisjoint(with: q.labelIds) }) {
            let shape = RoomShape(corners: q.corners)
            items.append(makeItem(id: UUID(), old: nil, shape: shape, labelIds: q.labelIds, type: q.type, name: q.name, zones: zones(q),
                                  approx: q.fitted == true, used: &used))
        }
        overview = false
        persist(items)
    }

    /// «По одной»: дальше человек сам выбирает комнаты; найденные стены подставим сразу.
    func oneByOne() {
        overview = false
        ask = nil
        fitAll()
    }

    // MARK: - Комната в работе

    func startRoom(_ l: AreaLabel) {
        note = nil
        if let r = rooms.first(where: { doneLabels($0).contains(l.id) }) { return edit(r.id) }
        if let i = proposals.firstIndex(where: { $0.labelIds.contains(l.id) }) {
            if !proposals[i].answered {
                ask = Ask(proposal: i, openRoom: true)
                fit(proposals[i].corners)
            } else { open(proposal: i, inOverview: false) }
            return
        }
        find(at: l.point, label: l)
    }

    func open(proposal i: Int, inOverview: Bool) {
        guard i < proposals.count else { return }
        let p = proposals[i], shape = RoomShape(corners: p.corners)
        begin(Draft(existing: inOverview, proposal: inOverview ? i : nil, shape: shape, labelIds: p.labelIds,
                    type: p.type, name: p.name, zones: zones(p), fitted: p.fitted == true ? shape : nil))
    }

    /// Правки в «Нашли сами» — сразу на диск: выход с экрана и закрытие приложения их не теряют.
    private func saveFound() {
        let list = proposals
        store?.updateDevPlan(projectId) { $0.foundRooms = list; $0.foundKey = $0.labelsKey }
    }

    func edit(_ id: UUID) {
        guard let r = rooms.first(where: { $0.id == id }) else { return }
        mismatch = nil
        let custom = r.entry.name != r.entry.type.shortTitle && !r.entry.name.hasPrefix(r.entry.type.shortTitle + " ")
        let shape = RoomShape(corners: r.traced.corners, wallIds: r.traced.wallIds, openings: r.traced.openings)
        begin(Draft(id: id, existing: true, shape: shape, labelIds: r.traced.labels, type: r.entry.type, name: custom ? r.entry.name : nil,
                    zones: r.traced.zones, fitted: r.traced.fitted == true ? shape : nil))
    }

    private func begin(_ d: Draft) {
        searchTask?.cancel()
        searching = false
        pickWall = false
        bubble = nil
        draft = d
        draftUndo = []
        draftSaved = false
        if let i = d.proposal, i < proposals.count { origin = .found(i, proposals[i]) } else { origin = .room(rooms.first { $0.id == d.id }) }
        if d.shape.count >= 3 { fit(d.shape.corners) }
        updateCross()
    }

    /// Ищем стены вокруг точки: сначала по разбору всего плана, потом старой заливкой, потом — рамка нужной
    /// площади. Тупика «Не нашли стены» больше нет.
    func find(at p: CGPoint, label: AreaLabel?) {
        let want = label?.value
        if let c = analysis?.contour(at: p), plausible(c, want) { return accept(contour: c, at: p, label: label) }
        searchTask?.cancel()
        searching = true
        searchSerial += 1
        let serial = searchSerial
        searchLabel = label?.value
        note = nil
        let img = image, scale = hasMm ? mm : nil, known = mask, blockers = rooms.map(\.traced.corners)
        let h = label?.heightPx ?? 10
        // центр цифры часто попадает на линию или в саму цифру — пробуем рядом
        let around: [(Double, Double)] = [(0, 0), (0, 1.4), (0, -1.4), (2.2, 0), (-2.2, 0)]
        let seeds = around.map { CGPoint(x: Double(p.x) + $0.0 * h, y: Double(p.y) + $0.1 * h) }
        searchTask = Task {
            let work = Task.detached(priority: .userInitiated) { () -> (DevPlanMask?, [CGPoint]?) in
                guard let m = known ?? img.flatMap({ DevPlanMask.build(from: $0, mmPerPx: scale) }) else { return (nil, nil) }
                for s in seeds {
                    if case .success(let c, _) = m.magicWand(at: s, blockers: blockers) { return (m, c) }
                    if Task.isCancelled { break }
                }
                return (m, nil)
            }
            // дольше 8 с не ждём — рамка; маска досчитается в фоне и пригодится следующей комнате
            let limit = Task {
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                guard !Task.isCancelled, searching, searchSerial == serial else { return }
                work.cancel()
                searching = false
                putBox(at: p, label: label)
            }
            let out = await work.value
            limit.cancel()
            mask = out.0 ?? mask
            guard !Task.isCancelled, searching, searchSerial == serial else { return }
            searching = false
            if let c = out.1, plausible(c, want) { accept(contour: c, at: p, label: label) } else { putBox(at: p, label: label) }
        }
    }

    func stopSearch() {
        searchTask?.cancel()
        searching = false
        say("Поиск остановлен. Нажмите на цифру или внутрь комнаты")
    }

    /// Контур похож на комнату: площадь не отличается от цифры больше чем на четверть, соседей не накрывает.
    private func plausible(_ c: [CGPoint], _ want: Double?) -> Bool {
        guard c.count >= 4 else { return false }
        let m = areaM2(c)
        if hasMm {
            if let w = want {
                let inside = labels.filter { $0.isRoom && DevPlanOCR.pointInPolygon($0.point, c) }.map(\.value).reduce(0, +)
                guard abs(m / w - 1) < 0.25 || (inside > w && abs(m / inside - 1) < 0.1) else { return false }
            } else if m < 0.4 || m > 150 { return false }
        }
        return !rooms.contains { DevPlanOCR.pointInPolygon(TraceGeometry.roomiest($0.traced.corners), c) }
    }

    private func accept(contour c: [CGPoint], at p: CGPoint, label: AreaLabel?) {
        let free = Set(undone.map(\.id))
        var ids = labels.filter { free.contains($0.id) && DevPlanOCR.pointInPolygon($0.point, c) }.map(\.id)
        if let l = label {
            // стен между цифрами нет и площадь — сумма: это одно помещение; иначе берём только свою цифру
            let sum = planM2(ids) ?? 0
            if !ids.contains(l.id) || (hasMm && ids.count > 1 && abs(areaM2(c) - l.value) < abs(areaM2(c) - sum)) { ids = [l.id] }
        }
        let a = planM2(ids) ?? areaM2(c)
        begin(Draft(shape: RoomShape(corners: c), labelIds: ids, type: Self.typeByArea(a)))
    }

    /// Рамка нужной площади вокруг цифры: «Стены не нашли. Подтяните рамку к ним».
    private func putBox(at p: CGPoint, label: AreaLabel?) {
        let side = CGFloat(px(1000 * (label?.value ?? 9).squareRoot())) / 2
        let w = image?.size.width ?? 1000, h = image?.size.height ?? 1000
        let r = CGRect(x: p.x - side, y: p.y - side, width: 2 * side, height: 2 * side).intersection(CGRect(x: 0, y: 0, width: w, height: h))
        rawBox = Self.box(r)
        begin(Draft(shape: Self.box(r), labelIds: label.map { [$0.id] } ?? [], type: Self.typeByArea(label?.value ?? 9), method: .box))
        say("Стены не нашли. Подтяните рамку к ним", .warn)
    }

    private static func box(_ r: CGRect) -> RoomShape {
        RoomShape(corners: [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)])
    }

    /// Рамка поставлена по площади, но к стенам её ещё не подтянули: цифра сошлась сама собой, «сходится» писать рано.
    var boxUntouched: Bool { draft?.method == .box && draft?.shape == rawBox }
    private var rawBox: RoomShape?

    /// Способ в той же карточке: «Найти самим / Рамка / По углам» — имя, площадь и цифра остаются.
    func setMethod(_ m: Method) {
        guard var d = draft else { return }
        pushDraft("Вернули прежние стены")
        let labels = self.labels.filter { d.labelIds.contains($0.id) }
        let center = labels.first?.point ?? (d.shape.count >= 3 ? TraceGeometry.roomiest(d.shape.corners) : camera.c)
        switch m {
        case .points:
            d.method = .points
            d.path = []
            draft = d
            updateCross()
            say("Наведите крестик на угол комнаты")
        case .box:
            let side = CGFloat(px(1000 * (planM2(d.labelIds) ?? max(areaM2(d.shape.corners), 4)).squareRoot())) / 2
            d.method = .box
            d.path = nil
            d.shape = Self.box(CGRect(x: center.x - side, y: center.y - side, width: 2 * side, height: 2 * side))
            rawBox = d.shape
            draft = d
            fit(d.shape.corners)
        case .auto:
            d.method = .auto
            d.path = nil
            let found = proposals.first { !Set($0.labelIds).isDisjoint(with: d.labelIds) }?.corners ?? analysis?.contour(at: center)
            if let c = found { d.shape = RoomShape(corners: c); draft = d; fit(c) } else {
                draft = d
                say("Стены не нашли. Подтяните рамку к ним", .warn)
                if d.shape.count < 3 { setMethod(.box) }
            }
        }
        bubble = nil
    }

    func setType(_ t: RoomType, name: String? = nil) {
        guard var d = draft else { return }
        d.type = t
        d.name = name
        draft = d
    }

    /// Цифра плана, с которой сравниваем комнату в работе.
    var draftPlan: Double? { draft.flatMap { planM2($0.labelIds) } }

    func rename(_ s: String) {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        setType(.other, name: t)
    }

    /// «Комната готова».
    func finishRoom() {
        guard let d = draft, d.path == nil, d.shape.count >= 3 else { return }
        bubble = nil
        let shape = TraceGeometry.tidied(d.shape, eps: max(1, px(15)))
        if let i = d.proposal, i < proposals.count {
            proposals[i].corners = shape.corners
            proposals[i].type = d.type
            proposals[i].name = d.name
            proposals[i].fitted = d.approx ? true : nil
            draft = nil
            saveFound()
            fitAll()
            say("Готово: " + TraceText.lower(d.name ?? d.type.shortTitle), .ok)
            return
        }
        guard let p = project else { return }
        let old = rooms.first { $0.id == d.id }
        var used = Set(p.rooms.filter { $0.id != d.id }.map(\.name))
        let item = makeItem(id: d.id, old: old, shape: shape, labelIds: d.labelIds, type: d.type, name: d.name, zones: d.zones, approx: d.approx, used: &used)
        draft = nil
        persist([item])
        lastRoom = d.id
        fitAll()
        if let r = rooms.first(where: { $0.id == d.id }), state(r) == .off, r.entry.planAccepted != true {
            mismatch = r.id
        } else {
            let z = item.traced.zones.map { ", \($0.count) " + TraceText.count($0.count, "зона", "зоны", "зон") } ?? ""
            say("Готово: " + TraceText.lower(item.entry.name) + z, .ok)
        }
    }

    private func makeItem(id: UUID, old: Item?, shape: RoomShape, labelIds: [UUID], type: RoomType, name: String?,
                          zones: [TracedZone]?, approx: Bool, used: inout Set<String>) -> Item {
        var e = old?.entry ?? RoomEntry(id: id, type: type, name: "")
        let base = name ?? type.shortTitle
        if old == nil || old?.entry.type != type || (name != nil && name != old?.entry.name) || e.name.isEmpty {
            var n = 2, s = base
            while used.contains(s) { s = "\(base) \(n)"; n += 1 }
            e.name = s
        }
        used.insert(e.name)
        e.type = type
        e.planM2 = planM2(labelIds) ?? old?.entry.planM2
        e.status = .scanned
        e.source = "plan"
        e.scannedAt = e.scannedAt ?? Date()
        if old?.traced.corners != shape.corners { e.planAccepted = nil }
        var t = TracedRoom(corners: shape.corners, wallIds: shape.wallIds, openings: shape.openings, height: old?.traced.height)
        t.labelId = labelIds.first
        t.labelIds = labelIds.isEmpty ? nil : labelIds
        t.zones = zones
        t.openingsPlaced = old?.traced.openingsPlaced
        t.fitted = approx ? true : nil
        return Item(entry: e, traced: t)
    }

    private func persist(_ items: [Item]) {
        guard let store, !items.isEmpty else { return }
        store.upsertTracedRooms(projectId, items.map { (entry: $0.entry, traced: $0.traced) })
        for i in items {
            if let k = rooms.firstIndex(where: { $0.id == i.id }) { rooms[k] = i } else { rooms.append(i) }
        }
        allOffDismissed = allOffDismissed && allOff
    }

    /// Ушли с экрана или в фон: комнату в работе не теряем.
    func keepDraft(close: Bool) {
        defer { if close { draft = nil } }
        guard let d = draft, d.path == nil, d.shape.count >= 3, let p = project else { return }
        let shape = TraceGeometry.tidied(d.shape, eps: max(1, px(15)))
        if let i = d.proposal {
            guard i < proposals.count else { return }
            var q = proposals[i]
            q.corners = d.approx || d.shape == RoomShape(corners: q.corners, wallIds: d.shape.wallIds) ? q.corners : shape.corners
            q.type = d.type
            q.name = d.name
            q.fitted = d.approx ? true : nil
            guard q != proposals[i] else { return }
            proposals[i] = q
            draftSaved = true
            return saveFound()
        }
        let old = rooms.first { $0.id == d.id }
        var used = Set(p.rooms.filter { $0.id != d.id }.map(\.name))
        let item = makeItem(id: d.id, old: old, shape: shape, labelIds: d.labelIds, type: d.type, name: d.name, zones: d.zones, approx: d.approx, used: &used)
        guard item != old else { return }
        persist([item])
        draftSaved = true
    }

    // MARK: Отмена

    private func pushDraft(_ label: String) {
        guard let d = draft else { return }
        draftUndo.append((d, label))
        if draftUndo.count > 60 { draftUndo.removeFirst() }
    }

    /// Один жест за раз и только в этой комнате. Отменять нечего — комната закрывается, готовое не стирается.
    func undoDraft() {
        bubble = nil
        if let last = draftUndo.popLast() {
            draft = last.draft
            if last.draft.path == nil, last.draft.shape.count >= 3, !inView(last.draft.shape.corners) { fit(last.draft.shape.corners) }
            say(last.label)
            updateCross()
            return
        }
        guard let d = draft else { return }
        draft = nil
        if draftSaved {
            // пока правили, экран сворачивали и комнату записали — возвращаем и запись
            switch origin {
            case .room(let r?)?: persist([r])
            case .found(let i, let q)? where i < proposals.count: proposals[i] = q; saveFound()
            case .room(nil)?:
                store?.removeTracedRoom(projectId, roomId: d.id)
                reloadRooms()
            default: break
            }
            draftSaved = false
        }
        fitAll()
        say(d.existing ? "Оставили как было" : "Убрали. Комнату можно обвести снова")
    }

    var draftChanged: Bool { !draftUndo.isEmpty }

    private func inView(_ pts: [CGPoint]) -> Bool {
        pts.allSatisfy { let s = camera.screen($0, size); return s.x >= 0 && s.y >= 0 && s.x <= size.width && s.y <= size.height }
    }

    // MARK: Не сходится

    func acceptMismatch() {
        guard let id = mismatch, var r = rooms.first(where: { $0.id == id }) else { return }
        r.entry.planAccepted = true
        mismatch = nil
        persist([r])
        say("Оставили. В файлах — площадь с плана")
    }

    func dismissAllOff() { allOffDismissed = true }

    func applyLength(_ text: String) {
        guard let w = lengthWall, let v = units.parse(text), v >= 300 else { return }
        lengthWall = nil
        pickWall = false
        store?.setDevPlanWallLength(projectId, a: w.a, b: w.b, mm: v)
        reloadRooms()
        let bad = rooms.filter { state($0) == .off }
        say(bad.isEmpty ? "Площади сходятся" : "Не сходится: " + TraceText.list(bad.map { TraceText.lower($0.entry.name) }), bad.isEmpty ? .ok : .warn)
    }

    // MARK: Удаление

    func deleteRoom() {
        guard let d = draft else { return }
        let name = d.name ?? d.type.shortTitle
        if let i = d.proposal, i < proposals.count { proposals.remove(at: i); saveFound() } else {
            store?.removeTracedRoom(projectId, roomId: d.id)
            reloadRooms()
        }
        draft = nil
        fitAll()
        say("Удалили: " + TraceText.lower(name))
    }

    func resetAll() {
        searchTask?.cancel()
        searching = false
        draft = nil
        for r in rooms { store?.removeTracedRoom(projectId, roomId: r.id) }
        store?.setDevPlanWallLength(projectId, a: .zero, b: .zero, mm: nil)
        reloadRooms()
        mismatch = nil
        selected = nil
        bubble = nil
        pickWall = false
        allOffDismissed = false
        doorsUndo = []
        tool = .door
        step = .rooms
        resumed = false
        proposals = foundItself
        store?.updateDevPlan(projectId) { $0.foundRooms = nil; $0.foundKey = nil; $0.doorsDone = nil; $0.heightDone = nil }
        openFirstCard()
        if proposals.isEmpty { fitAll() }
    }

    // MARK: - Типы

    static func typeByArea(_ a: Double) -> RoomType {
        a >= 16 ? .living : a >= 8 ? .bedroom : a >= 5 ? .hallway : a >= 2.5 ? .combinedBath : a >= 1.8 ? .wardrobe : .toilet
    }

    /// Четыре подсказки: выбранный тип — всегда первый. Балкон и лоджия — рядом и только там, где они возможны
    /// (тест Т8-А п. 28, Т8-Б пп. 25, 27).
    func suggestions() -> [RoomType] {
        guard let d = draft else { return [] }
        let a = draftPlan ?? areaM2(d.shape.corners)
        var list: [RoomType] = [d.type]
        let kind = analysis?.rooms.first { r in r.digits.contains { i in i < (analysis?.digits.count ?? 0) && labels.contains { l in
            d.labelIds.contains(l.id) && abs(l.value - (analysis?.digits[i].value ?? 0)) < 0.005 } } }?.type
        if let k = kind, k != d.type { list.append(k) }
        if list.contains(where: { $0.summerFactor != nil }) { list += [.loggia, .balcony] }
        if d.labelIds.count > 1 { list += [.kitchenLiving, .living, .bedroom] }
        list += a >= 14 ? [.living, .kitchenLiving, .bedroom, .kitchen] : a >= 8 ? [.bedroom, .kitchen, .kids, .living]
            : a >= 4 ? [.hallway, .combinedBath, .kitchen, .study] : a >= 2 ? [.combinedBath, .wardrobe, .hallway, .storage]
            : [.toilet, .storage, .wardrobe, .combinedBath]
        var seen = Set<RoomType>()
        return Array(list.filter { $0 != .other || d.type == .other }.filter { seen.insert($0).inserted }.prefix(4))
    }

    // MARK: - Двери и окна

    func goDoors() {
        keepDraft(close: true)
        mismatch = nil
        pickWall = false
        bubble = nil
        overview = false
        step = .doors
        note = nil
        selected = nil
        tool = .door                                   // макет §8.3: первой всегда «Дверь»
        doorsUndo = []
        fitAll()
        placeFoundOpenings()
    }

    func backToRooms() {
        selected = nil
        drawing = nil
        note = nil
        step = .rooms
        resumed = false
        fitAll()
    }

    func mmWidth(_ o: TracedOpening) -> Double { abs(o.bPx - o.aPx) * mm }
    func isDouble(_ o: TracedOpening) -> Bool { o.kind == "door" && mmWidth(o) >= 1100 }

    func title(_ o: TracedOpening) -> String {
        o.kind == "window" ? "Окно" : o.kind == "opening" ? "Проём" : isDouble(o) ? "Двойная дверь" : "Дверь"
    }

    var roomsWithoutDoor: [Item] { rooms.filter { r in !r.traced.openings.contains { $0.kind != "window" } } }

    /// Проёмы плана без повторов: дверь между комнатами — одна.
    var openingCounts: (doors: Int, windows: Int, openings: Int) {
        var seen = Set<UUID>(), n = (0, 0, 0)
        for o in rooms.flatMap(\.traced.openings) where !seen.contains(o.id) {
            seen.insert(o.id)
            if let p = o.pairId { seen.insert(p) }
            if o.kind == "door" { n.0 += 1 } else if o.kind == "window" { n.1 += 1 } else { n.2 += 1 }
        }
        return n
    }

    /// Двери и окна, найденные разбором, встают сами — один раз на комнату.
    private func placeFoundOpenings() {
        guard let a = analysis, rooms.contains(where: { $0.traced.openingsPlaced != true }) else { return }
        for o in a.openings {
            let gap = o.thickness / 2 + px(160)
            var hits: [(room: Int, wall: Int, a: Double, b: Double)] = []
            for (ri, r) in rooms.enumerated() {
                if let h = TraceGeometry.wallFor(o.a, o.b, in: r.traced.corners, maxGap: gap) { hits.append((ri, h.wall, h.a, h.b)) }
            }
            guard !hits.isEmpty, hits.contains(where: { rooms[$0.room].traced.openingsPlaced != true }) else { continue }
            if hits.count > 2 {
                let m = CGPoint(x: (o.a.x + o.b.x) / 2, y: (o.a.y + o.b.y) / 2)
                hits = Array(hits.sorted { abs(TraceGeometry.depth(m, rooms[$0.room].traced.corners)) < abs(TraceGeometry.depth(m, rooms[$1.room].traced.corners)) }.prefix(2))
            }
            // место занято (человек уже поставил своё) — не трогаем
            if hits.contains(where: { h in rooms[h.room].traced.openings.contains { $0.wallIndex == h.wall && min($0.bPx, h.b) - max($0.aPx, h.a) > 0 } }) { continue }
            let kind = o.kind == .window ? "window" : o.kind == .opening ? "opening" : "door"
            add(hits, kind: kind, swing: o.swing, hinge: o.hinge)
        }
        for i in rooms.indices { rooms[i].traced.openingsPlaced = true }
        persist(rooms)
        let n = openingCounts
        var parts: [String] = []
        if n.doors > 0 { parts.append("\(n.doors) " + TraceText.count(n.doors, "дверь", "двери", "дверей")) }
        if n.openings > 0 { parts.append("\(n.openings) " + TraceText.count(n.openings, "проём", "проёма", "проёмов")) }
        if n.windows > 0 { parts.append("\(n.windows) " + TraceText.count(n.windows, "окно", "окна", "окон")) }
        foundText = parts.isEmpty ? nil : "Нашли " + TraceText.list(parts) + ". Проверьте"
        tool = .door                                   // макет §8.3: первой всегда «Дверь»
    }

    private(set) var foundText: String?

    /// Проём на одной или двух комнатах (общая стена): в выгрузке это одна дверь.
    @discardableResult
    private func add(_ hits: [(room: Int, wall: Int, a: Double, b: Double)], kind: String, swing: CGPoint?, hinge: CGPoint?) -> Selection? {
        var ids: [(Int, UUID)] = []
        for h in hits.prefix(2) {
            var o = TracedOpening(wallIndex: h.wall, aPx: h.a, bPx: h.b, kind: kind, height: kind == "window" ? 1.5 : 2.1, bottom: kind == "window" ? 0.85 : 0)
            if kind == "door" {
                let c = rooms[h.room].traced.corners, p = c[h.wall], q = c[(h.wall + 1) % c.count], u = TraceGeometry.unit(p, q)
                let inn = TraceGeometry.inward(c, h.wall), pa = TraceGeometry.add(p, u, h.a), pb = TraceGeometry.add(p, u, h.b)
                if let s = swing {
                    let m = CGPoint(x: (pa.x + pb.x) / 2, y: (pa.y + pb.y) / 2)
                    o.hinge = TraceGeometry.dot(TraceGeometry.vec(m, s), inn) > 0 ? 1 : -1
                } else if hits.count > 1 {
                    // сторона не видна — внутрь меньшей комнаты
                    let other = hits.first { $0.room != h.room }?.room ?? h.room
                    o.hinge = DevPlanMask.polygonAreaPx(c) <= DevPlanMask.polygonAreaPx(rooms[other].traced.corners) ? 1 : -1
                } else { o.hinge = 1 }
                if let g = hinge { o.hingeEnd = TraceGeometry.dist(g, pa) <= TraceGeometry.dist(g, pb) ? 0 : 1 }
            }
            rooms[h.room].traced.openings.append(o)
            ids.append((h.room, o.id))
        }
        if ids.count == 2 {
            link(ids[0].0, ids[0].1, ids[1].1)
            link(ids[1].0, ids[1].1, ids[0].1)
            // у пары сторона — обратная, петля — в том же месте
            if kind == "door", let a = index(rooms[ids[0].0].id, ids[0].1), let b = index(rooms[ids[1].0].id, ids[1].1) {
                let s = rooms[a.0].traced.openings[a.1]
                rooms[b.0].traced.openings[b.1].hinge = s.hinge.map { -$0 }
                rooms[b.0].traced.openings[b.1].hingeEnd = sameEnd(a, b, s.hingeEnd)
            }
        }
        return ids.first.map { Selection(room: rooms[$0.0].id, opening: $0.1) }
    }

    private func link(_ ri: Int, _ id: UUID, _ pair: UUID) {
        if let i = rooms[ri].traced.openings.firstIndex(where: { $0.id == id }) { rooms[ri].traced.openings[i].pairId = pair }
    }

    private func index(_ room: UUID, _ opening: UUID) -> (Int, Int)? {
        guard let ri = rooms.firstIndex(where: { $0.id == room }), let oi = rooms[ri].traced.openings.firstIndex(where: { $0.id == opening }) else { return nil }
        return (ri, oi)
    }

    func opening(_ s: Selection) -> TracedOpening? { index(s.room, s.opening).map { rooms[$0.0].traced.openings[$0.1] } }

    /// Концы проёма на картинке.
    func ends(_ ri: Int, _ o: TracedOpening) -> (a: CGPoint, b: CGPoint)? {
        let c = rooms[ri].traced.corners
        guard o.wallIndex >= 0, o.wallIndex < c.count else { return nil }
        let p = c[o.wallIndex], u = TraceGeometry.unit(p, c[(o.wallIndex + 1) % c.count])
        return (TraceGeometry.add(p, u, min(o.aPx, o.bPx)), TraceGeometry.add(p, u, max(o.aPx, o.bPx)))
    }

    /// Тот же конец проёма у пары: стены соседних комнат идут навстречу, начало одной — конец другой.
    private func sameEnd(_ a: (Int, Int), _ b: (Int, Int), _ e: Int?) -> Int? {
        guard let e, let p = ends(a.0, rooms[a.0].traced.openings[a.1]), let q = ends(b.0, rooms[b.0].traced.openings[b.1]) else { return nil }
        let h = e == 0 ? p.a : p.b
        return TraceGeometry.dist(h, q.a) <= TraceGeometry.dist(h, q.b) ? 0 : 1
    }

    /// Пара в соседней комнате: по связи, а у проёмов из 0.7.1 — такой же не дальше 40 см.
    func partner(_ ri: Int, _ o: TracedOpening) -> (Int, Int)? {
        if let pid = o.pairId {
            for (k, r) in rooms.enumerated() where k != ri {
                if let oi = r.traced.openings.firstIndex(where: { $0.id == pid }) { return (k, oi) }
            }
            return nil
        }
        guard o.kind != "window", let e = ends(ri, o) else { return nil }
        let m = CGPoint(x: (e.a.x + e.b.x) / 2, y: (e.a.y + e.b.y) / 2)
        var best: (Int, Int)?, bd = px(400)
        for (k, r) in rooms.enumerated() where k != ri {
            for (oi, o2) in r.traced.openings.enumerated() where o2.kind == o.kind && o2.pairId == nil {
                guard let q = ends(k, o2) else { continue }
                let d = TraceGeometry.dist(m, CGPoint(x: (q.a.x + q.b.x) / 2, y: (q.a.y + q.b.y) / 2))
                if d <= bd { bd = d; best = (k, oi) }
            }
        }
        return best
    }

    /// Куда открывается: сторона (+1 — в эту комнату) и конец с петлями.
    func swing(_ ri: Int, _ o: TracedOpening) -> (side: Int, end: Int) {
        let end = o.hingeEnd == 1 ? 1 : 0
        if let h = o.hinge { return (h >= 0 ? 1 : -1, end) }
        guard let p = partner(ri, o) else { return (1, end) }
        return (DevPlanMask.polygonAreaPx(rooms[ri].traced.corners) <= DevPlanMask.polygonAreaPx(rooms[p.0].traced.corners) ? 1 : -1, end)
    }

    private func pushDoors(_ label: String) {
        doorsUndo.append((rooms, label))
        if doorsUndo.count > 60 { doorsUndo.removeFirst() }
    }

    var canUndoDoors: Bool { !doorsUndo.isEmpty }

    func undoDoors() {
        guard let last = doorsUndo.popLast() else { return say("Отменять нечего") }
        rooms = last.rooms
        selected = nil
        persist(rooms)
        say("Отменили: " + last.label)
    }

    /// Следующая сторона открывания из четырёх (у двойной — из двух), и у пары в соседней комнате.
    func turnDoor(_ s: Selection) {
        guard let i = index(s.room, s.opening) else { return }
        var o = rooms[i.0].traced.openings[i.1]
        guard o.kind == "door" else { return }
        pushDoors("открывание двери")
        let now = swing(i.0, o)
        var side = now.side, end = now.end
        if isDouble(o) { side = -side } else if end == 0 { end = 1 } else { end = 0; side = -side }
        o.hinge = side
        o.hingeEnd = end
        rooms[i.0].traced.openings[i.1] = o
        var changed = [rooms[i.0]]
        if let p = partner(i.0, o) {
            rooms[p.0].traced.openings[p.1].hinge = -side
            rooms[p.0].traced.openings[p.1].hingeEnd = sameEnd(i, p, end)
            changed.append(rooms[p.0])
        }
        persist(changed)
    }

    func setKind(_ s: Selection, _ kind: Tool) {
        guard let i = index(s.room, s.opening) else { return }
        var o = rooms[i.0].traced.openings[i.1]
        guard o.kind != kind.rawValue else { return }
        pushDoors(TraceText.lower(title(o)))
        let pair = partner(i.0, o)
        func change(_ o: inout TracedOpening) {
            o.kind = kind.rawValue
            if o.heightIsDefault { o.height = kind == .window ? 1.5 : 2.1 }
            if o.bottomIsDefault { o.bottom = kind == .window ? 0.85 : 0 }
        }
        change(&o)
        rooms[i.0].traced.openings[i.1] = o
        var changed = [rooms[i.0]]
        if let p = pair { change(&rooms[p.0].traced.openings[p.1]); changed.append(rooms[p.0]) }
        persist(changed)
    }

    func deleteOpening(_ s: Selection) {
        guard let i = index(s.room, s.opening) else { return }
        let o = rooms[i.0].traced.openings[i.1]
        pushDoors(TraceText.lower(title(o)))
        if let p = partner(i.0, o) { rooms[p.0].traced.openings.remove(at: p.1) }
        rooms[i.0].traced.openings.removeAll { $0.id == o.id }
        selected = nil
        persist(rooms)
        say("Удалили: " + TraceText.lower(title(o)))
    }

    /// Новый проём на стене: соседи на ней, накрытые больше чем наполовину, заменяются, остальные — граница.
    private func place(room ri: Int, wall wi: Int, a: Double, b: Double, swing: CGPoint? = nil, hinge: CGPoint? = nil) {
        let l = RoomShape(corners: rooms[ri].traced.corners).length(wi)
        var lo = max(0, min(a, b)), hi = min(l, max(a, b)), drop: [UUID] = []
        for o in rooms[ri].traced.openings where o.wallIndex == wi {
            let ov = min(hi, o.bPx) - max(lo, o.aPx)
            guard ov > 0 else { continue }
            if ov > 0.5 * (o.bPx - o.aPx) { drop.append(o.id) } else if o.aPx + o.bPx < lo + hi { lo = o.bPx } else { hi = o.aPx }
        }
        guard hi - lo >= 4 else { return }
        pushDoors(TraceText.lower(tool.title))
        let needDoor = !roomsWithoutDoor.isEmpty
        // у старой двери пара бывает и в третьей комнате — её тоже записываем, иначе дверь вернётся (ревью 0.7.4, п. 6)
        var touched: Set<Int> = [ri]
        for id in drop {
            if let i = index(rooms[ri].id, id), let p = partner(ri, rooms[i.0].traced.openings[i.1]) {
                rooms[p.0].traced.openings.remove(at: p.1)
                touched.insert(p.0)
            }
            rooms[ri].traced.openings.removeAll { $0.id == id }
        }
        let c = rooms[ri].traced.corners, p = c[wi], u = TraceGeometry.unit(p, c[(wi + 1) % c.count])
        let pa = TraceGeometry.add(p, u, lo), pb = TraceGeometry.add(p, u, hi)
        var hits = [(room: ri, wall: wi, a: lo, b: hi)]
        // вторая сторона той же стены; окно — только между комнатой и балконом
        var bd = Double.infinity, other: (room: Int, wall: Int, a: Double, b: Double)?
        for (k, r) in rooms.enumerated() where k != ri {
            let summer = r.entry.summerFactor != nil || rooms[ri].entry.summerFactor != nil
            if tool == .window && !summer { continue }
            guard let h = TraceGeometry.wallFor(pa, pb, in: r.traced.corners, maxGap: px(summer ? 650 : 450)) else { continue }
            let m = CGPoint(x: (pa.x + pb.x) / 2, y: (pa.y + pb.y) / 2)
            let d = abs(TraceGeometry.depth(m, r.traced.corners))
            if d < bd { bd = d; other = (k, h.wall, h.a, h.b) }
        }
        if let o = other { hits.append(o) }
        selected = add(hits, kind: tool.rawValue, swing: swing, hinge: hinge)
        persist(touched.union(hits.map(\.room)).sorted().map { rooms[$0] })
        if let s = selected, let o = opening(s), mmWidth(o) < 400 {
            say("Узко — \(TraceText.length(mmWidth(o), units)). Потяните край", .warn)
        } else { note = nil }
        if needDoor && roomsWithoutDoor.isEmpty && tool == .door { tool = .window }   // последний вход поставлен — дальше окна
    }

    // MARK: - Пальцы

    private enum Grab {
        case wall(Int, [Double]), corner(Int, [Double], [Double])
        case opening(Selection, Int, [Double])
        case mayDraw(Int, Int, Double)
        case draw(Int, Int, Double)
        case pan(PlanCamera)
    }

    private var down: CGPoint?
    private var grab: Grab?
    private var moved = false
    private var startShape: RoomShape?
    private var snap1 = TraceGeometry.Snap(), snap2 = TraceGeometry.Snap()
    private var track: [(t: TimeInterval, p: CGPoint)] = []
    private var pinch: (camera: PlanCamera, anchor: CGPoint)?

    /// Палец держит стену, угол или край проёма — второй палец и кнопки его не сбивают.
    var holding: Bool { moved && { if case .pan = grab { return false }; return grab != nil }() }

    static let hit: CGFloat = 22

    enum Handle: Equatable { case wall(Int), corner(Int) }

    /// Ручка под пальцем: у плашки стены и кружка угла зона 44, побеждает ближняя.
    func handle(at p: CGPoint) -> Handle? {
        guard let d = draft, d.path == nil, step == .rooms else { return nil }
        var best: (Handle, CGFloat)?
        for i in d.shape.corners.indices {
            let c = camera.screen(d.shape.corners[i], size), e = hypot(c.x - p.x, c.y - p.y)
            if e <= Self.hit, !isFlat(d.shape, i), best == nil || e < best!.1 { best = (.corner(i), e) }
            guard d.shape.length(i) * Double(camera.k) >= 56 else { continue }
            let w = d.shape.wall(i), m = camera.screen(CGPoint(x: (w.a.x + w.b.x) / 2, y: (w.a.y + w.b.y) / 2), size), q = hypot(m.x - p.x, m.y - p.y)
            if q <= Self.hit, best == nil || q < best!.1 { best = (.wall(i), q) }
        }
        return best?.0
    }

    /// Точка на прямой (после «Сделать уступ») — не угол, ручки у неё нет.
    func isFlat(_ s: RoomShape, _ i: Int) -> Bool {
        abs(TraceGeometry.cross(TraceGeometry.unit(s.corners[s.prev(i)], s.corners[i]), TraceGeometry.unit(s.corners[i], s.corners[s.next(i)]))) < 0.05
    }

    func touchDown(_ p: CGPoint, _ t: TimeInterval) {
        down = p
        moved = false
        grab = nil
        track = [(t, p)]
        guard image != nil else { return }
        if step == .doors {
            if let s = selected, let i = index(s.room, s.opening), let e = ends(i.0, rooms[i.0].traced.openings[i.1]) {
                let a = camera.screen(e.a, size), b = camera.screen(e.b, size)
                let da = hypot(a.x - p.x, a.y - p.y), db = hypot(b.x - p.x, b.y - p.y)
                if min(da, db) <= Self.hit { grab = .opening(s, da <= db ? 0 : 1, jambs(i.0, rooms[i.0].traced.openings[i.1])); return }
            }
            if let w = wall(at: p, tol: 16) { grab = .mayDraw(w.room, w.wall, w.t) }
            return
        }
        switch handle(at: p) {
        case .wall(let i)?: grab = .wall(i, candidates(i))
        case .corner(let i)?:
            guard let s = draft?.shape else { return }
            grab = .corner(i, candidates(s.prev(i)), candidates(i))
        case nil: break
        }
    }

    func touchMove(_ p: CGPoint, _ t: TimeInterval) {
        guard let d = down, pinch == nil else { return }
        track.append((t, p))
        if track.count > 60 { track.removeFirst(20) }
        let far = hypot(p.x - d.x, p.y - d.y)
        if !moved {
            if case .mayDraw(let ri, let wi, let t0)? = grab {
                // 20 pt решают: вдоль стены — новый проём на этой стене, поперёк — двигаем план
                guard far >= 20 else { return }
                let w = RoomShape(corners: rooms[ri].traced.corners).wall(wi), u = TraceGeometry.unit(w.a, w.b)
                let along = abs(TraceGeometry.dot(u, CGVector(dx: p.x - d.x, dy: p.y - d.y))) / Double(far)
                grab = along > 0.87 ? .draw(ri, wi, t0) : nil
                // план едет с этого места, а не рывком на пройденные 20 pt (ревью 0.7.4, п. 15)
                if grab == nil { down = p }
            }
            guard far >= 4 else { return }
            moved = true
            bubble = nil
            if !beginDrag(at: down ?? d) { return }
        }
        drag(to: p)
    }

    /// false — вместо правки приблизили план (сторона на экране мельче 56 pt).
    private func beginDrag(at d: CGPoint) -> Bool {
        snap1 = .init()
        snap2 = .init()
        startShape = draft?.shape
        switch grab {
        case .wall(let i, _)?:
            active = .wall(i)
        case .corner(let i, _, _)?:
            guard let s = draft?.shape else { return false }
            let short = min(s.length(i), s.length(s.prev(i))) * Double(camera.k)
            if short < 56, camera.k < Self.maxK * 0.95 {
                let k = min(Self.maxK, camera.k * CGFloat(70 / max(short, 2)))
                set(clamped(PlanCamera(k: k, c: s.corners[i])), animated: true)
                say("Приблизили. Теперь потяните угол")
                grab = nil
                down = nil
                return false
            }
            active = .corner(i)
        case .opening?: break
        case .draw?: break
        default:
            grab = .pan(camera)
            return true
        }
        // новый жест — прежнее сообщение («Вернули угол на место») уже неправда
        note = nil
        if case .draw? = grab {} else if draft != nil, step == .rooms { pushDraft(active.map { if case .corner = $0 { return "Вернули угол на место" }; return "Вернули стену на место" } ?? "") }
        // лупа — слева вверху; палец или стена рядом — справа. Выбор один раз на жест (макет §6.1)
        let zone = CGRect(x: 12, y: 12, width: 132, height: 132).insetBy(dx: -24, dy: -24)
        var near = zone.contains(d)
        if case .wall(let i, _)? = grab, let s = draft?.shape {
            let w = s.wall(i), a = camera.screen(w.a, size), b = camera.screen(w.b, size)
            near = near || (0...20).contains { zone.contains(CGPoint(x: a.x + (b.x - a.x) * CGFloat($0) / 20, y: a.y + (b.y - a.y) * CGFloat($0) / 20)) }
        }
        loupe = Loupe(point: camera.image(d, size), right: near)
        return true
    }

    private func drag(to p: CGPoint) {
        guard let d = down, let g = grab else { return }
        let f0 = camera.image(d, size), f = camera.image(p, size), v = TraceGeometry.vec(f0, f), k = Double(camera.k)
        switch g {
        case .pan(let c0):
            set(clamped(PlanCamera(k: c0.k, c: CGPoint(x: c0.c.x - (p.x - d.x) / c0.k, y: c0.c.y - (p.y - d.y) / c0.k))), animated: false)
        case .wall(let i, let cand):
            guard let s = startShape else { return }
            let w = s.wall(i), n = TraceGeometry.normal(TraceGeometry.unit(w.a, w.b))
            // сдвиг считаем от точки захвата: стена не прыгает к пальцу (тест Т8-А п. 3)
            let off = snap1.apply(TraceGeometry.dot(v, n), to: cand, ptPerPx: k)
            let out = TraceGeometry.moveWall(s, i, by: off)
            draft?.shape = out
            let id = s.wallIds[i], j = out.wallIds.firstIndex(of: id) ?? i
            active = .wall(j)
            let q = out.wall(j), near = TraceGeometry.nearest(f, q.a, q.b).t
            showSnap(snap1.locked != nil)
            loupe?.point = CGPoint(x: q.a.x + (q.b.x - q.a.x) * near, y: q.a.y + (q.b.y - q.a.y) * near)
            loupe?.text = TraceText.length(out.length(out.prev(j)) * mm, units)
        case .corner(let i, let c1, let c2):
            guard let s = startShape else { return }
            let c = s.corners[i], out: RoomShape
            if draft?.free == i {
                out = TraceGeometry.freeCorner(s, i, to: TraceGeometry.add(c, v, 1))
            } else {
                let n1 = TraceGeometry.normal(TraceGeometry.unit(s.corners[s.prev(i)], c)), n2 = TraceGeometry.normal(TraceGeometry.unit(c, s.corners[s.next(i)]))
                let d1 = snap1.apply(TraceGeometry.dot(v, n1), to: c1, ptPerPx: k), d2 = snap2.apply(TraceGeometry.dot(v, n2), to: c2, ptPerPx: k)
                // точка, у которой сдвиг поперёк одной стены d1, поперёк другой d2
                let det = TraceGeometry.cross(n1, n2)
                if abs(det) > 0.2 {
                    let x = (d1 * Double(n2.dy) - d2 * Double(n1.dy)) / det, y = (d2 * Double(n1.dx) - d1 * Double(n2.dx)) / det
                    out = TraceGeometry.moveCorner(s, i, to: CGPoint(x: Double(c.x) + x, y: Double(c.y) + y))
                } else { out = TraceGeometry.freeCorner(s, i, to: TraceGeometry.add(c, v, 1)) }
            }
            draft?.shape = out
            let j = out.wallIds.firstIndex(of: s.wallIds[i]) ?? i
            active = .corner(j)
            showSnap(snap1.locked != nil || snap2.locked != nil)
            loupe?.point = out.corners[j]
            loupe?.text = TraceText.length(out.length(out.prev(j)) * mm, units) + " × " + TraceText.length(out.length(j) * mm, units).replacingOccurrences(of: " мм", with: "")
        case .opening(let s, let end, let cand):
            guard let i = index(s.room, s.opening) else { return }
            if doorsUndoMark == nil { doorsUndoMark = rooms }
            let o = rooms[i.0].traced.openings[i.1], shape = RoomShape(corners: rooms[i.0].traced.corners)
            let w = shape.wall(o.wallIndex), u = TraceGeometry.unit(w.a, w.b), l = shape.length(o.wallIndex)
            guard let start = doorsUndoMark?[i.0].traced.openings[i.1] else { return }
            let from = end == 0 ? start.aPx : start.bPx
            let t = snap1.apply(from + TraceGeometry.dot(v, u), to: cand, ptPerPx: k), least = px(200)
            if end == 0 { rooms[i.0].traced.openings[i.1].aPx = min(max(0, t), o.bPx - least) } else { rooms[i.0].traced.openings[i.1].bPx = max(min(l, t), o.aPx + least) }
            let n = rooms[i.0].traced.openings[i.1]
            showSnap(snap1.locked != nil)
            loupe?.point = TraceGeometry.add(w.a, u, end == 0 ? n.aPx : n.bPx)
            loupe?.text = title(n) + " " + TraceText.length(mmWidth(n), units)
        case .draw(let ri, let wi, let t0):
            let shape = RoomShape(corners: rooms[ri].traced.corners), w = shape.wall(wi), u = TraceGeometry.unit(w.a, w.b), l = shape.length(wi)
            let t = min(max(0, snap1.apply(TraceGeometry.dot(TraceGeometry.vec(w.a, f), u), to: jambCache ?? [], ptPerPx: k)), l)
            if jambCache == nil { jambCache = gapEnds(ri, wi) }
            drawing = (ri, wi, t0, t)
            showSnap(snap1.locked != nil)
            loupe?.point = TraceGeometry.add(w.a, u, t)
            loupe?.text = tool.title + " " + TraceText.length(abs(t - t0) * mm, units)
        case .mayDraw: break
        }
    }

    private var doorsUndoMark: [Item]?
    private var jambCache: [Double]?

    private func showSnap(_ on: Bool) {
        if on && !activeSnapped { haptic.impactOccurred() }
        activeSnapped = on
        loupe?.snapped = on
    }

    func touchUp(_ p: CGPoint, _ t: TimeInterval) {
        guard down != nil else { return endTouch() }
        if !moved {
            if track.count > 0, t - (track.first?.t ?? t) < 0.8 { tap(p) }
            return endTouch()
        }
        if case .pan? = grab { return endTouch() }
        // палец при отрыве дрожит: берём место за 90 мс до него; само после отпускания ничего не двигается
        if let s = TraceGeometry.settled(track, end: t) { drag(to: s) }
        switch grab {
        case .wall?, .corner?:
            if draft?.shape == startShape { _ = draftUndo.popLast() }
        case .opening(let s, _, _)?:
            if let i = index(s.room, s.opening), let before = doorsUndoMark {
                doorsUndo.append((before, "ширину"))
                syncPair(i)
                let o = rooms[i.0].traced.openings[i.1]
                if mmWidth(o) < 400 { say("Узко — \(TraceText.length(mmWidth(o), units)). Потяните край", .warn) } else { note = nil }
            }
        case .draw(let ri, let wi, _)?:
            if let d = drawing, abs(d.b - d.a) * Double(camera.k) >= 12 { place(room: ri, wall: wi, a: d.a, b: d.b) }
        default: break
        }
        endTouch()
    }

    /// Жест прервала система (шторка, второй палец, звонок): возвращаем как было.
    func touchCancel() {
        if moved, case .wall? = grab, let s = startShape { draft?.shape = s; _ = draftUndo.popLast() }
        if moved, case .corner? = grab, let s = startShape { draft?.shape = s; _ = draftUndo.popLast() }
        if let m = doorsUndoMark { rooms = m }
        endTouch()
    }

    private func endTouch() {
        down = nil
        grab = nil
        moved = false
        startShape = nil
        track = []
        doorsUndoMark = nil
        jambCache = nil
        drawing = nil
        active = nil
        activeSnapped = false
        if loupe != nil { withAnimation(.easeOut(duration: 0.15)) { loupe = nil } }
    }

    private func syncPair(_ i: (Int, Int)) {
        let o = rooms[i.0].traced.openings[i.1]
        var changed = [rooms[i.0]]
        if let p = partner(i.0, o), let e = ends(i.0, o) {
            let q = rooms[p.0].traced.openings[p.1], c = rooms[p.0].traced.corners
            let a = c[q.wallIndex], u = TraceGeometry.unit(a, c[(q.wallIndex + 1) % c.count])
            let t0 = TraceGeometry.dot(TraceGeometry.vec(a, e.a), u), t1 = TraceGeometry.dot(TraceGeometry.vec(a, e.b), u)
            let l = RoomShape(corners: c).length(q.wallIndex)
            rooms[p.0].traced.openings[p.1].aPx = max(0, min(t0, t1))
            rooms[p.0].traced.openings[p.1].bPx = min(l, max(t0, t1))
            changed.append(rooms[p.0])
        }
        persist(changed)
    }

    func pinchBegan(_ c: CGPoint) {
        guard !holding else { return }
        touchCancel()
        pinch = (camera, camera.image(c, size))
        bubble = nil
    }

    func pinchMoved(_ scale: CGFloat, _ c: CGPoint) {
        guard let s = pinch else { return }
        var n = clamped(PlanCamera(k: s.camera.k * scale, c: s.camera.c))
        n.c = CGPoint(x: s.anchor.x - (c.x - size.width / 2) / n.k, y: s.anchor.y - (c.y - size.height / 2) / n.k)
        set(clamped(n), animated: false)
    }

    func pinchEnded() { pinch = nil }
    var pinching: Bool { pinch != nil }

    // MARK: Прилипание к плану

    /// Сдвиги стены, при которых она ложится на край стены плана или в линию со стеной соседней комнаты.
    private func candidates(_ i: Int) -> [Double] {
        guard let s = draft?.shape, i < s.count else { return [] }
        let w = s.wall(i), u = TraceGeometry.unit(w.a, w.b), n = TraceGeometry.normal(u)
        let inn = TraceGeometry.dot(TraceGeometry.inward(s.corners, i), n)
        let reach = max(px(1500), 60 / Double(camera.k))
        var out = edges?.offsets(w.a, w.b, inward: inn, reach: reach, thick: max(2, px(55))) ?? []
        let guardPx = TraceGeometry.Snap.leave / Double(camera.k), m = CGPoint(x: (w.a.x + w.b.x) / 2, y: (w.a.y + w.b.y) / 2)
        for c in rooms.filter({ $0.id != draft?.id }).map(\.traced.corners) {
            let q = RoomShape(corners: c)
            for k in q.corners.indices where q.length(k) > px(500) {
                let o = q.wall(k)
                guard abs(TraceGeometry.cross(u, TraceGeometry.unit(o.a, o.b))) < 0.05, TraceGeometry.nearest(m, o.a, o.b).dist < px(4000) else { continue }
                let d = TraceGeometry.dot(TraceGeometry.vec(w.a, o.a), n)
                if abs(d) <= reach, !out.contains(where: { abs($0 - d) < guardPx }) { out.append(d) }
            }
        }
        return out
    }

    /// Торцы стены у проёма — к ним липнут концы.
    private func jambs(_ ri: Int, _ o: TracedOpening) -> [Double] {
        var v = gapEnds(ri, o.wallIndex)
        if v.isEmpty { v = [o.aPx, o.bPx] }
        return v
    }

    private func gapEnds(_ ri: Int, _ wi: Int) -> [Double] {
        let s = RoomShape(corners: rooms[ri].traced.corners), w = s.wall(wi), l = s.length(wi)
        var out: [Double] = [], t = 4.0
        while t < l - 4 {
            if let g = gap(ri, w, at: t), g.b > t { out += [g.a, g.b]; t = g.b + 2 } else { t += 2 }
        }
        return out
    }

    private func gap(_ ri: Int, _ w: (a: CGPoint, b: CGPoint), at t: Double) -> (a: Double, b: Double)? {
        guard let e = edges else { return nil }
        let c = rooms[ri].traced.corners
        guard let i = c.firstIndex(of: w.a) else { return nil }
        let n = TraceGeometry.normal(TraceGeometry.unit(w.a, w.b))
        // полоса чуть глубже контура: контур стоит по краю стены, а не по её середине
        return e.gap(w.a, w.b, at: t, inward: TraceGeometry.dot(TraceGeometry.inward(c, i), n), depth: max(3, px(80)))
    }

    private func wall(at p: CGPoint, tol: Double) -> (room: Int, wall: Int, t: Double)? {
        let q = camera.image(p, size)
        var best: (room: Int, wall: Int, t: Double)?, bd = tol / Double(camera.k)
        for (ri, r) in rooms.enumerated() {
            let s = RoomShape(corners: r.traced.corners)
            for i in s.corners.indices {
                let w = s.wall(i), d = TraceGeometry.nearest(q, w.a, w.b)
                if d.dist <= bd, s.length(i) > px(200) { bd = d.dist; best = (ri, i, d.t * s.length(i)) }
            }
        }
        return best
    }

    // MARK: Касания

    private func label(at p: CGPoint) -> AreaLabel? {
        var best: (AreaLabel, CGFloat)?
        for l in labels where l.isRoom {
            let s = camera.screen(l.point, size), h = max(CGFloat(l.heightPx) * camera.k, 22)
            let d = hypot(max(0, abs(s.x - p.x) - 1.5 * h), max(0, abs(s.y - p.y) - h / 2))
            if d <= 12, best == nil || d < best!.1 { best = (l, d) }
        }
        return best?.0
    }

    func tap(_ p: CGPoint) {
        let q = camera.image(p, size)
        if step == .doors { return tapDoors(p, q) }
        if step == .height { return }
        guard !loading, ask == nil, !searching else { return }
        if let d = draft {
            if d.path != nil { return }
            if bubble != nil { bubble = nil; return }
            switch handle(at: p) {
            case .wall(let i)?: bubble = .wall(i); return
            case .corner(let i)?: bubble = .corner(i); return
            case nil: break
            }
            // касание самой стены, даже короткой
            for i in d.shape.corners.indices {
                let w = d.shape.wall(i)
                if TraceGeometry.nearest(q, w.a, w.b).dist * Double(camera.k) <= 14 { bubble = .wall(i); return }
            }
            if let l = label(at: p), !d.labelIds.contains(l.id) {
                if DevPlanOCR.pointInPolygon(l.point, d.shape.corners) { return say("\(TraceText.plan(l.value)) уже внутри этой комнаты") }
                // сходится — сохраняем и переходим (тест Т8-Б п. 29)
                guard let plan = draftPlan, DevPlanAnalysis.fits(areaM2(d.shape.corners), plan) else { return say("Сначала нажмите «Комната готова»", .warn) }
                let overviewRoom = d.proposal != nil
                finishRoom()
                if overviewRoom { if let i = proposals.firstIndex(where: { $0.labelIds.contains(l.id) }) { open(proposal: i, inOverview: true) } } else { startRoom(l) }
            }
            return
        }
        if pickWall {
            if let w = wall(at: p, tol: 24) {
                let s = RoomShape(corners: rooms[w.room].traced.corners).wall(w.wall)
                lengthWall = (s.a, s.b)
            } else { say("Нажмите на стену обведённой комнаты", .warn) }
            return
        }
        if overview {
            if let i = proposals.firstIndex(where: { DevPlanOCR.pointInPolygon(q, $0.corners) }) { open(proposal: i, inOverview: true); return }
            if let l = label(at: p) { acceptFoundThen(l) }
            return
        }
        if let r = rooms.first(where: { DevPlanOCR.pointInPolygon(q, $0.traced.corners) }) { return edit(r.id) }
        if let l = label(at: p) { return startRoom(l) }
        // касание внутри необведённого места всегда ищет стены (тест Т8-А п. 8)
        if let i = proposals.firstIndex(where: { DevPlanOCR.pointInPolygon(q, $0.corners) }), let id = proposals[i].labelIds.first,
           let l = labels.first(where: { $0.id == id }) { return startRoom(l) }
        guard let img = image, q.x >= 0, q.y >= 0, q.x <= img.size.width, q.y <= img.size.height else { return }
        find(at: q, label: nil)
    }

    /// «Не нашли 3,42. Нажмите на цифру»: найденное сохраняем и обводим эту.
    func acceptFoundThen(_ l: AreaLabel) {
        saveProposals()
        startRoom(l)
    }

    private func tapDoors(_ p: CGPoint, _ q: CGPoint) {
        // проём под пальцем
        var best: (Selection, Double)?
        for (ri, r) in rooms.enumerated() {
            for o in r.traced.openings {
                guard let e = ends(ri, o) else { continue }
                let d = TraceGeometry.nearest(q, e.a, e.b).dist * Double(camera.k)
                if d <= Double(Self.hit), best == nil || d < best!.1 { best = (Selection(room: r.id, opening: o.id), d) }
            }
        }
        if let b = best {
            if let s = selected, let o = opening(s), s.opening == b.0.opening || o.pairId == b.0.opening {
                turnDoor(s)
            } else { selected = b.0; note = nil }
            return
        }
        selected = nil
        // найденный на плане проём, который удалили или не поставили
        if let a = analysis, let o = a.openings.filter({ TraceGeometry.nearest(q, $0.a, $0.b).dist * Double(camera.k) <= 24 })
            .min(by: { TraceGeometry.nearest(q, $0.a, $0.b).dist < TraceGeometry.nearest(q, $1.a, $1.b).dist }) {
            for (ri, r) in rooms.enumerated() {
                if let h = TraceGeometry.wallFor(o.a, o.b, in: r.traced.corners, maxGap: o.thickness / 2 + px(160)) {
                    return place(room: ri, wall: h.wall, a: h.a, b: h.b, swing: o.swing, hinge: o.hinge)
                }
            }
        }
        guard let w = wall(at: p, tol: 24) else { return say("Нажмите на дверь или окно на плане") }
        let s = RoomShape(corners: rooms[w.room].traced.corners).wall(w.wall)
        if let g = gap(w.room, s, at: w.t), (350...4000).contains((g.b - g.a) * mm) {
            return place(room: w.room, wall: w.wall, a: g.a, b: g.b)
        }
        say("Здесь сплошная стена. Проведите вдоль неё, где \(TraceText.lower(tool.title))")
    }

    // MARK: Пузырь

    func splitWall(_ i: Int) {
        guard var d = draft else { return }
        pushDraft("Убрали уступ")
        d.shape = TraceGeometry.split(d.shape, i)
        draft = d
        bubble = nil
        // половинки на экране мельче 56 pt — ручек не видно, приближаем
        if d.shape.length(i) * Double(camera.k) < 60 {
            set(clamped(PlanCamera(k: camera.k * CGFloat(80 / max(d.shape.length(i) * Double(camera.k), 2)), c: d.shape.corners[i + 1])), animated: true)
        }
        say("Потяните половину стены")
    }

    /// Короткая стенка уступа или ниши — её можно убрать.
    func canCollapse(_ i: Int) -> Bool {
        guard let s = draft?.shape, i < s.count else { return false }
        return s.length(i) < max(s.length(s.prev(i)), s.length(s.next(i))) && s.length(i) * mm < 1500 && TraceGeometry.collapse(s, i) != nil
    }

    func collapseWall(_ i: Int) {
        guard let s = draft?.shape, let n = TraceGeometry.collapse(s, i) else { return }
        pushDraft("Вернули уступ")
        draft?.shape = n
        draft?.free = nil
        bubble = nil
    }

    var canDeleteCorner: Bool { (draft?.shape.count ?? 0) > 4 }

    func deleteCorner(_ i: Int) {
        guard let s = draft?.shape, let n = TraceGeometry.removeCorner(s, i) else { return }
        pushDraft("Вернули угол")
        draft?.shape = n
        draft?.free = nil
        bubble = nil
        say("Удалили угол")
    }

    func freeCorner(_ i: Int) {
        draft?.free = draft?.free == i ? nil : i
        bubble = nil
        say(draft?.free == nil ? "Стены снова прямые" : "Потяните угол — стена станет косой")
    }

    // MARK: По углам

    private func updateCross() {
        guard let d = draft, let path = d.path else { if cross != nil { cross = nil }; return }
        var p = camera.c, snapped = false, closes = false
        let tol = 8 / Double(camera.k)
        if let f = path.first, path.count >= 3, TraceGeometry.dist(p, f) * Double(camera.k) <= 14 { p = f; snapped = true; closes = true } else {
            let c = edges?.corner(near: p, reach: tol, arm: max(px(350), 8), thick: max(2, px(55)))
            var gx = c?.x, gy = c?.y
            // прямой угол к прошлой точке и к первой
            for q in [path.last, path.first].compactMap({ $0 }) {
                if gx == nil, abs(Double(q.x - camera.c.x)) <= tol { gx = Double(q.x) }
                if gy == nil, abs(Double(q.y - camera.c.y)) <= tol { gy = Double(q.y) }
            }
            if let x = gx { p.x = CGFloat(x) }
            if let y = gy { p.y = CGFloat(y) }
            snapped = gx != nil && gy != nil
        }
        if snapped && cross?.snapped != true { haptic.impactOccurred() }
        cross = (p, snapped, closes)
    }

    /// «Поставить угол» / «Замкнуть контур».
    func putCorner() {
        guard var d = draft, var path = d.path, let c = cross else { return }
        pushDraft("Убрали угол")
        if c.closes {
            let s = TraceGeometry.tidied(RoomShape(corners: path), eps: max(1, px(15)))
            d.path = nil
            d.shape = s
            draft = d
            updateCross()
            fit(s.corners)
            say("Стена не на месте? Потяните её")
            return
        }
        guard path.last.map({ TraceGeometry.dist($0, c.point) > px(60) }) ?? true else { return say("Угол уже стоит. Подвиньте план к следующему", .warn) }
        path.append(c.point)
        d.path = path
        draft = d
        updateCross()
    }

    // MARK: - Для карточки

    /// Есть ещё хотя бы одна готовая комната — сверять уже есть с чем (§5.4).
    var othersDone: Bool { rooms.contains { $0.id != draft?.id } || (draft?.proposal != nil && proposals.count > 1) }

    /// Значения цифр по убыванию.
    func values(_ ids: [UUID]) -> [Double] { ids.compactMap { id in labels.first { $0.id == id }?.value }.sorted(by: >) }
    var draftValues: [Double] { values(draft?.labelIds ?? []) }

    /// «Одно помещение» / «Две зоны» у комнаты в работе.
    func setZones(_ two: Bool) {
        guard var d = draft else { return }
        let own = Set(d.labelIds), found = proposals.first { !own.isDisjoint(with: $0.labelIds) }?.zones ?? []
        d.zones = two ? draftValues.map { v in found.first { abs($0.planM2 - v) < 0.005 } ?? TracedZone(planM2: v) } : nil
        draft = d
        if let i = d.proposal, i < proposals.count {
            proposals[i].twoZones = two
            draftSaved = true
            saveFound()
        }
    }

    /// Плитки типа: пока комната открыта, порядок не прыгает; выбранный из «Ещё» встаёт первым.
    var typeTiles: [RoomType] {
        guard let d = draft else { return [] }
        if tiles.room != d.id || !tiles.list.contains(d.type) { tiles = (d.id, suggestions()) }
        return tiles.list
    }
    private var tiles: (room: UUID?, list: [RoomType]) = (nil, [])

    /// Картинка мелкая: цифры ниже 11 px — размеры будут примерные (§8.5).
    var smallPlan: Bool {
        let h = labels.map(\.heightPx).sorted()
        return !h.isEmpty && h[h.count / 2] < 11
    }

    /// Размеров ещё нет: ни цифр на плане, ни длины стены.
    var needsScale: Bool { !hasMm && draftPlan == nil }
    var needsLength: Bool { !hasMm && !rooms.isEmpty }

    /// «Поставить рамку» на плане без цифр — в середине видимого места.
    func boxInCenter() { putBox(at: camera.c, label: nil) }

    /// Толщина стены у проёма, px: до стены соседней комнаты, по найденному проёму или обычные 200 мм.
    func thickness(_ ri: Int, _ o: TracedOpening) -> Double {
        guard let e = ends(ri, o) else { return px(200) }
        let m = CGPoint(x: (e.a.x + e.b.x) / 2, y: (e.a.y + e.b.y) / 2), n = TraceGeometry.inward(rooms[ri].traced.corners, o.wallIndex)
        if let p = partner(ri, o), let q = ends(p.0, rooms[p.0].traced.openings[p.1]) {
            return max(px(40), -TraceGeometry.dot(TraceGeometry.vec(m, q.a), n))
        }
        let near = analysis?.openings.min { TraceGeometry.nearest(m, $0.a, $0.b).dist < TraceGeometry.nearest(m, $1.a, $1.b).dist }
        if let a = near, TraceGeometry.nearest(m, a.a, a.b).dist < a.thickness + px(150) { return max(a.thickness, px(60)) }
        return px(200)
    }

    // MARK: - Высота

    /// «Построить план и 3D»: высоту оставили или выбрали — шаг пройден.
    func finishHeight() { store?.updateDevPlan(projectId) { $0.heightDone = true } }

    func goHeight() {
        store?.updateDevPlan(projectId) { $0.doorsDone = true }
        selected = nil
        drawing = nil
        note = nil
        step = .height
        fitAll()
    }

    func backToDoors() {
        note = nil
        step = .doors
        doorsUndo = []
        fitAll()
        placeFoundOpenings()
    }

    /// Пишем сразу при касании.
    func setCeiling(_ v: Double) {
        guard (1.8...6.0).contains(v) else { return }
        objectWillChange.send()
        store?.updateDevPlan(projectId) { dp in
            dp.ceiling = v
            dp.ceilingIsDefault = false
        }
    }

    // MARK: - Автотест

    /// Состояние для UI-теста: вид, контур, комнаты, цифры, проёмы. В обычном запуске пусто.
    var testState: String {
        guard UITestMode.isOn else { return "" }
        func pt(_ p: CGPoint) -> String { String(format: "%.2f,%.2f", p.x, p.y) }
        func poly(_ c: [CGPoint]) -> String { c.map(pt).joined(separator: "|") }
        var s = ["card:\(card)", "step:\(step)", String(format: "k:%.5f", camera.k), "c:\(pt(camera.c))",
                 String(format: "size:%.1f,%.1f", size.width, size.height), String(format: "mm:%.4f", mm)]
        s.append("labels:" + labels.map { String(format: "%.2f@", $0.value) + pt($0.point) }.joined(separator: "|"))
        s.append("undone:" + undone.map { String(format: "%.2f", $0.value) }.joined(separator: "|"))
        if let d = draft { s.append("corners:" + poly(d.path ?? d.shape.corners)) }
        if overview { s.append("found:" + proposals.map { p in (planM2(p.labelIds).map { String(format: "%.2f", $0) } ?? "-") + "@" + pt(TraceGeometry.roomiest(p.corners)) }.joined(separator: "|")) }
        s.append("rooms:" + rooms.map { r in
            [r.entry.name, r.entry.type.rawValue, String(format: "%.3f", areaM2(r.traced.corners)), String(format: "%.2f", r.entry.planM2 ?? 0), "\(state(r))",
             pt(TraceGeometry.roomiest(r.traced.corners))].joined(separator: "@")
        }.joined(separator: "|"))
        var seen = Set<UUID>(), ops: [String] = []
        for (ri, r) in rooms.enumerated() {
            for o in r.traced.openings where !seen.contains(o.id) {
                if let p = o.pairId { seen.insert(p) }
                guard let e = ends(ri, o) else { continue }
                let w = swing(ri, o)
                ops.append("\(o.kind)@\(Int(mmWidth(o)))@\(pt(CGPoint(x: (e.a.x + e.b.x) / 2, y: (e.a.y + e.b.y) / 2)))@\(w.side)\(w.end)")
            }
        }
        s.append("ops:" + ops.joined(separator: "|"))
        if let l = loupe { s.append("loupe:\(l.right ? "right" : "left")") }
        return s.joined(separator: ";")
    }
}
