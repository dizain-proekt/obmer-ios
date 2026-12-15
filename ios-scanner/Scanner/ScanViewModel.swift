import Foundation
import RoomPlan
import SwiftUI
import UIKit
import simd

/// Состояние экрана обмера. Порядок помещений любой: выбрали в шторке → сняли →
/// карточка «готово» → снова шторка. Каждое действие проверяет текущее состояние,
/// поэтому повторное нажатие ничего не ломает (раньше из-за этого появлялись лишние комнаты).
@MainActor
final class ScanViewModel: ObservableObject {
    enum Phase: Equatable {
        case hub         // шторка «Помещения» поверх камеры
        case starting    // нажали «Начать», ждём запуска
        case scanning    // идёт съёмка помещения
        case processing  // нажали «Комната готова», считаем
        case roomDone    // карточка «<Помещение> готова ✓»
    }

    @Published private(set) var project: ScanProject
    @Published private(set) var phase: Phase = .hub
    @Published var selectedRoomId: UUID?
    @Published private(set) var lastRoomId: UUID?
    @Published private(set) var hint: ScanHint?
    /// Сейчас на экране системная подсказка RoomPlan (скрываем наши несерьёзные, чтобы не было двух сразу).
    @Published var appleHintActive = false
    @Published private(set) var livePlan: PlanRoom?
    @Published private(set) var plans: [UUID: PlanRoom] = [:]
    @Published var device: DevicePose?
    /// Нагрев телефона: 0 — нормально, 1 — тёплый (оранжевый), 2 — горячий (красный).
    @Published var heat = 0
    @Published var errorText: String?
    /// Комнаты, снятые в прошлый раз (другая AR-сессия — с новыми не совместятся).
    @Published private(set) var staleRooms: [RoomEntry] = []

    // Метки инженерии (0.6). Пока помещение снимают, его метки живут здесь как точки мира;
    // в хранилище попадают при «Комната готова», уже привязанные к стенам.
    @Published private(set) var markMode = false
    @Published var markType: MarkType = .outlet
    /// Редкий тип из «Ещё» — встаёт в верхнюю кнопку рейки.
    @Published var extraType: MarkType?
    @Published private(set) var roomMarks: [Mark] = []
    /// Плашка «Розетка 4 поставлена» (висит 6 с).
    @Published private(set) var placed: PlacedMark?
    /// Почему касание камеры не поставило метку — строка у пальца, висит 2 с.
    @Published private(set) var tapNote: TapNote?
    /// Вопрос «Удалить метку?» (коснулись уже стоящей) и «Что здесь?» (тип «Другое»).
    @Published var removeTarget: Mark?
    @Published var labelTarget: UUID?
    /// Что под крестиком. Отдельный объект: обновляется 5 раз в секунду и не перерисовывает весь экран.
    let cross = CrosshairModel()

    let store: ProjectStore
    let capture = ScanCaptureController()
    let sessionId = UUID()
    var onClose: (() -> Void)?

    private var scanningRoomId: UUID?
    private var roomPhotos: [UUID: Data] = [:]
    /// Метки помещений, которые не удалось обработать (вместе с фото). Живут, пока открыт экран обмера:
    /// у него один сеанс AR, точки меток остаются на своих местах. Начали снимать помещение снова — возвращаются.
    private var keptMarks: [UUID: (marks: [Mark], photos: [UUID: Data])] = [:]
    private var tapNoteToken = 0
    private var markModeSince = Date.distantPast
    private var lastVariant: [MarkType: String] = [:]
    private var liveFloorY: Float?
    private var plaqueToken = 0
    private var candidate: ScanHint?
    private var candidateSince = Date()
    private var shownSince = Date.distantPast
    private var watchdog = 0

    init(project: ScanProject, store: ProjectStore, select: UUID? = nil, onClose: (() -> Void)? = nil) {
        self.project = project
        self.store = store
        self.onClose = onClose
        capture.model = self
        staleRooms = project.rooms.filter { $0.status != .notScanned }
        selectedRoomId = select ?? project.rooms.first { $0.status == .notScanned }?.id ?? project.rooms.first?.id
    }

    /// Сохранить помещения, не затирая то, что сделано на других экранах (замеры, правки плана):
    /// у экрана съёмки своя копия объекта, снятая в момент открытия.
    private func persist() {
        if let cur = store.projects.first(where: { $0.id == project.id }) {
            project.measurements = cur.measurements
            project.edits = cur.edits
            project.marks = cur.marks
        }
        store.save(project)
    }

    /// Метки и замеры меняет только хранилище; сюда забираем свежую копию.
    private func pullMarks() {
        let cur = store.projects.first(where: { $0.id == project.id })
        project.marks = cur?.marks
        project.measurements = cur?.measurements
    }

    var selectedRoom: RoomEntry? { project.room(selectedRoomId) }
    var lastRoom: RoomEntry? { project.room(lastRoomId) }
    var scanningRoom: RoomEntry? { project.room(scanningRoomId) }

    /// Планы помещений этого сеанса, в порядке списка.
    var sessionPlans: [PlanRoom] { project.rooms.compactMap { plans[$0.id] } }

    // MARK: - Помещения

    func addRoom(_ type: RoomType, name: String? = nil) {
        let clean = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let e = project.addRoom(type, name: (clean?.isEmpty ?? true) ? nil : clean)
        selectedRoomId = e.id
        persist()
    }

    func rename(_ id: UUID, to name: String) {
        guard var e = project.room(id) else { return }
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        e.name = clean
        project.update(e)
        if var p = plans[id] { p.name = clean; plans[id] = p }
        persist()
    }

    func deleteRoom(_ id: UUID) {
        guard phase == .hub else { return }
        if let e = project.room(id) { store.deleteCrops(project, keys: Array((e.depthChecks ?? [:]).keys)) }
        store.deleteMarks(project.id, room: id)
        store.deleteMeasurements(project.id, room: id)
        keptMarks[id] = nil
        project.rooms.removeAll { $0.id == id }
        plans[id] = nil
        staleRooms.removeAll { $0.id == id }
        store.deleteRoomFile(project, id)
        if selectedRoomId == id { selectedRoomId = nextRoomToScan() }
        persist()
    }

    /// Что пропадёт вместе с помещением: метки и замеры рулеткой (для вопроса «Удалить помещение?»).
    func roomTies(_ id: UUID) -> (marks: Int, measures: Int) {
        let cur = store.projects.first(where: { $0.id == project.id }) ?? project
        let measures = (cur.measurements ?? []).filter { $0.roomId == id }.count
        return (marks: cur.marks(in: id).count, measures: measures)
    }

    /// Сколько меток пропадёт, если переснять помещения из прошлого раза (вместе с их размерами рулеткой).
    var staleMarkCount: Int {
        let cur = store.projects.first(where: { $0.id == project.id }) ?? project
        return staleRooms.reduce(0) { $0 + cur.marks(in: $1.id).count }
    }

    /// Сколько замеров рулеткой пропадёт, если переснять помещения из прошлого раза.
    var staleMeasureCount: Int {
        let cur = store.projects.first(where: { $0.id == project.id }) ?? project
        let ids = Set(staleRooms.map(\.id))
        return (cur.measurements ?? []).filter { ids.contains($0.roomId) }.count
    }

    /// Сколько отложенных меток (после сбоя обработки) ждут пересъёмки и пропадут при выходе из обмера.
    var keptMarksCount: Int {
        keptMarks.values.reduce(0) { $0 + $1.marks.count }
    }

    /// Имена помещений, у которых есть отложенные после сбоя метки.
    var keptMarksRoomNames: [String] {
        project.rooms.filter { keptMarks[$0.id] != nil }.map(\.name)
    }

    /// Выбрать первое помещение с отложенными метками (после «Остаться» при попытке выйти).
    func selectKeptRoom() {
        if let cur = selectedRoomId, keptMarks[cur] != nil { return }
        if let r = project.rooms.first(where: { keptMarks[$0.id] != nil }) {
            selectedRoomId = r.id
        }
    }

    /// Старые комнаты лежат в другой системе координат. Чтобы план сложился, их переснимаем.
    func resetStaleRooms() {
        for var e in staleRooms {
            store.deleteRoomFile(project, e.id)
            store.deleteCrops(project, keys: Array((e.depthChecks ?? [:]).keys))
            store.deleteMarks(project.id, room: e.id)
            store.deleteMeasurements(project.id, room: e.id)
            e.depthChecks = nil
            e.status = .notScanned
            e.warnings = []
            e.scannedAt = nil
            e.sessionId = nil
            project.update(e)
        }
        staleRooms = []
        selectedRoomId = nextRoomToScan()
        persist()
    }

    private func nextRoomToScan() -> UUID? {
        project.rooms.first { $0.status == .notScanned }?.id ?? project.rooms.first?.id
    }

    // MARK: - Сканирование

    func startScan() {
        guard phase == .hub || phase == .roomDone, let room = selectedRoom else { return }
        scanningRoomId = room.id
        livePlan = nil
        clearRoomMarks()
        // это помещение в прошлый раз не обработалось — его метки возвращаются (тот же сеанс AR, те же места)
        if let kept = keptMarks.removeValue(forKey: room.id) {
            roomMarks = kept.marks
            roomPhotos = kept.photos
            syncOverlay()
        }
        candidate = nil
        hint = nil
        appleHintActive = false
        phase = .starting
        capture.start()
        // Страховка: если Apple не сообщила о старте, через 4 с всё равно показываем съёмку.
        arm(4, for: .starting) { $0.phase = .scanning }
    }

    /// Переснять только что снятую комнату.
    func rescanLast() {
        guard phase == .roomDone, let id = lastRoomId else { return }
        selectedRoomId = id
        startScan()
    }

    func finishRoom() {
        guard phase == .scanning else { return }
        exitMarkMode()
        phase = .processing
        hint = nil
        appleHintActive = false
        capture.finish()
        arm(90, for: .processing) { $0.roomFailed("обработка заняла слишком много времени") }
    }

    func cancelRoom() {
        guard phase == .scanning || phase == .starting else { return }
        exitMarkMode()
        phase = .processing
        appleHintActive = false
        capture.cancel()
        arm(5, for: .processing) { $0.scanCancelled() }
    }

    /// «Дальше» на карточке: обратно в шторку, следующее неснятое помещение уже выбрано.
    func next() {
        guard phase == .roomDone else { return }
        selectedRoomId = nextRoomToScan()
        phase = .hub
    }

    func close() {
        guard phase == .hub || phase == .roomDone else { return }
        // Карта AR уже сохранена после каждого помещения.
        capture.shutdown()
        onClose?()
    }

    // MARK: - События от камеры

    func scanDidStart() {
        if phase == .starting { phase = .scanning }
    }

    func liveUpdate(_ room: CapturedRoom) {
        guard phase == .scanning, let e = scanningRoom else { return }
        livePlan = PlanBuilder.room(room, id: e.id, name: e.name)
        // уровень пола — низ стен (как в PlanBuilder); по нему считается «31 см от пола»
        liveFloorY = room.walls.map { $0.transform.columns.3.y - $0.dimensions.y / 2 }.min()
    }

    func scanCancelled() {
        guard phase == .processing || phase == .starting else { return }
        watchdog += 1
        livePlan = nil
        clearRoomMarks()
        scanningRoomId = nil
        phase = .hub
    }

    func roomFailed(_ message: String) {
        guard phase == .processing || phase == .scanning || phase == .starting else { return }
        watchdog += 1
        var text = "Не удалось обработать помещение: \(message). Снимите его ещё раз."
        if !roomMarks.isEmpty, let id = scanningRoomId {
            // метки не теряем: вернутся, когда это помещение начнут снимать снова (см. startScan)
            keptMarks[id] = (marks: roomMarks, photos: roomPhotos)
            text += " Метки (\(roomMarks.count)) не пропали: начните снимать это помещение снова, не выходя из обмера, — они вернутся. Проверьте, что точки стоят на своих местах."
        }
        errorText = text
        livePlan = nil
        clearRoomMarks()
        phase = .hub
    }

    func roomProcessed(_ room: CapturedRoom) {
        guard phase == .processing, var e = scanningRoom else { return }
        do {
            try store.saveRoom(room, id: e.id, in: project)
        } catch {
            errorText = "Не удалось сохранить помещение: \(error.localizedDescription)"
        }
        e.warnings = RoomChecks.warnings(room)
        // проверка глубины: окна вровень со стеной — вопрос пользователю; фото проёмов — в папку объекта
        let depth = capture.probe.results(for: room)
        var checks: [String: DepthCheck] = [:]
        for (id, var c) in depth.checks {
            if let w = room.windows.first(where: { $0.identifier == id }) {
                c.warning = DepthWording.warning(c, width: Double(w.dimensions.x), height: Double(w.dimensions.y))
            }
            checks[id.uuidString] = c
        }
        // пересъёмка: старые фото проёмов этого помещения больше не нужны
        store.deleteCrops(project, keys: Array((e.depthChecks ?? [:]).keys))
        e.depthChecks = checks
        for (id, jpg) in depth.crops { store.saveCrop(jpg, project: project, opening: id) }
        e.status = e.warnings.isEmpty ? .scanned : .warning
        e.scannedAt = Date()
        e.sessionId = sessionId
        project.update(e)
        staleRooms.removeAll { $0.id == e.id }
        persist()
        // пересъёмка: старые замеры рулеткой указывают на id стен прошлого скана — чистим
        store.deleteMeasurements(project.id, room: e.id)
        // метки: привязать к стенам итогового скана. Старые метки и фото этого помещения
        // (от прошлой съёмки) заменяются — помещение пересняли целиком.
        let plan = PlanBuilder.room(room, id: e.id, name: e.name)
        let floorY = room.walls.map { $0.transform.columns.3.y - $0.dimensions.y / 2 }.min() ?? liveFloorY
        store.setMarks(project.id, room: e.id, marks: PlanMarks.bind(roomMarks, room: plan, floorY: floorY),
                       photos: roomPhotos)
        pullMarks()
        clearRoomMarks()
        if let ar = capture.arSession { store.saveWorldMap(from: ar, for: project) }
        watchdog += 1

        plans[e.id] = PlanMarks.attach(project.marks, to: [plan]).first ?? plan
        livePlan = nil
        lastRoomId = e.id
        scanningRoomId = nil
        phase = .roomDone
    }

    /// Если за отведённое время состояние не сменилось — выполнить запасной выход.
    private func arm(_ seconds: Double, for p: Phase, _ action: @escaping (ScanViewModel) -> Void) {
        watchdog += 1
        let g = watchdog
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard let self, self.watchdog == g, self.phase == p else { return }
            action(self)
        }
    }

    // MARK: - Метки инженерии

    func enterMarkMode() {
        guard phase == .scanning, !markMode else { return }
        markMode = true
        markModeSince = Date()
        cross.state = CrossState()
    }

    func exitMarkMode() {
        guard markMode else { return }
        markMode = false
        hidePlaque()
        hideTapNote()
    }

    func selectMarkType(_ t: MarkType) {
        if MarkType.extra.contains(t) { extraType = t }
        if markType != t { markType = t }
    }

    func markTitle(_ m: Mark) -> String { Mark.title(m, among: roomMarks) }

    /// Метки помещения, которое сейчас снимают, — цветные точки для мини-карты.
    var roomMarkDots: [PlanMarkDot] {
        roomMarks.compactMap { m -> PlanMarkDot? in
            guard let w = m.world, w.count == 3 else { return nil }
            return PlanMarkDot(point: CGPoint(x: CGFloat(w[0]), y: CGFloat(w[2])), color: m.palette.cam)
        }
    }

    /// 5 раз в секунду от камеры: что под крестиком.
    func crossTick(_ r: MarkProbe.Result) {
        guard markMode else { return }
        let st = judge(r, type: markType).state
        if st != cross.state { cross.state = st }
    }

    private struct Judged {
        var state: CrossState
        var hit: MarkProbe.Hit?
        var surface: String?
    }

    private func nearestLiveWall(_ p: CGPoint) -> (distance: CGFloat, wall: PlanRoom.Seg)? {
        var best: (distance: CGFloat, wall: PlanRoom.Seg)?
        for w in livePlan?.walls ?? [] where w.length > 0.05 {
            let d = PlanMarks.distance(p, w.a, w.b)
            if best == nil || d < best!.distance { best = (d, w) }
        }
        return best
    }

    /// Годится ли точка для метки этого типа и что написать под крестиком.
    /// Порядок проверок — как в описании дизайнера (0.6-метки.md, 1г).
    private func judge(_ r: MarkProbe.Result, type: MarkType) -> Judged {
        func bad(_ text: String, gray: Bool = false) -> Judged {
            Judged(state: CrossState(kind: gray ? .gray : .warn, text: text), hit: nil, surface: nil)
        }
        let h: MarkProbe.Hit
        switch r {
        case .tracking: return bad("Камера теряет положение — ведите медленнее", gray: true)
        case .noSurface: return bad("Не вижу поверхность — подойдите ближе")
        case .far(let d):
            return bad("Далеко: \(String(format: "%.1f", d).replacingOccurrences(of: ".", with: ",")) м — подойдите ближе 4 м")
        case .near: return bad("Слишком близко — отодвиньте телефон")
        case .hit(let hit): h = hit
        }
        let notWall = type == .light ? "Здесь не стена и не потолок" : "Здесь не стена — наведите на стену"
        // точка далеко от стен, которые телефон уже снял: это мебель — или стена, по которой ещё не провели камерой
        let noWallYet = "Здесь не стена — или стена ещё не снята: поведите по ней камерой"
        let p = CGPoint(x: CGFloat(h.world.x), y: CGFloat(h.world.z))
        let above = liveFloorY.map { Double(h.world.y - $0) }
        let wallDistance = nearestLiveWall(p).map { Double($0.distance) }
        let surface: String
        let text: String
        switch h.surface {
        case .wall:
            // вертикаль далеко от стен — это мебель (холодильник, шкаф). Стены скана ещё «плывут»,
            // поэтому допуск шире, чем при привязке; стен пока нет — не проверяем.
            let limit = (type == .radiator || type == .riser || type == .vent) ? 0.55 : 0.35
            if type != .other, let wd = wallDistance, wd > limit { return bad(noWallYet) }
            surface = "wall"
            text = above.map { "стена, \(Int((max($0, 0) * 100).rounded())) см от пола" } ?? "стена"
        case .floor:
            if let a = above, a > 0.15 {
                // горизонталь выше пола — верх мебели или подоконник
                guard type == .other else { return bad(notWall) }
                surface = "wall"
                text = "поверхность, \(Int((a * 100).rounded())) см от пола"
            } else {
                guard type == .riser || type == .water || type == .other else { return bad(notWall) }
                if type != .other, let wd = wallDistance, wd > 0.45 { return bad(noWallYet) }
                surface = "floor"
                text = type == .other ? "пол" : "пол у стены"
            }
        case .ceiling:
            guard type == .light || type == .vent || type == .other else { return bad(notWall) }
            surface = "ceiling"
            text = "потолок"
        case .slanted:
            guard type == .other else { return bad(notWall) }
            surface = "wall"
            text = "наклонная поверхность"
        }
        // та же метка ближе 3 см
        let same = roomMarks.contains { m -> Bool in
            guard m.type == type, let w = m.world, w.count == 3 else { return false }
            return simd_distance(SIMD3<Float>(w[0], w[1], w[2]), h.world) < 0.03
        }
        if same { return bad("Здесь уже есть \(type.nominative)") }
        return Judged(state: CrossState(kind: .ok, text: text, boldPrefix: type.camLabel), hit: h, surface: surface)
    }

    /// Поставить метку: под крестиком (p == nil) или в точке касания. true — поставлена.
    @discardableResult
    func placeMark(at p: CGPoint? = nil) -> Bool {
        guard phase == .scanning, markMode, let roomId = scanningRoomId,
              Date().timeIntervalSince(markModeSince) >= 0.6,
              let probe = capture.probeMark(at: p) else { return false }
        let j = judge(probe.result, type: markType)
        if p == nil, j.state != cross.state { cross.state = j.state }
        guard let hit = j.hit else {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            // коснулись камеры — причина рядом с пальцем (под крестиком подпись про другую точку)
            if let p { showTapNote(j.state.text, at: p) }
            return false
        }
        hideTapNote()
        var m = Mark(roomId: roomId, type: markType)
        m.variant = lastVariant[markType] ?? markType.defaultVariant
        m.surface = j.surface
        m.world = [hit.world.x, hit.world.y, hit.world.z]
        m.normal = [hit.normal.x, hit.normal.y, hit.normal.z]
        if let floorY = liveFloorY { m.height = Double(max(hit.world.y - floorY, 0)) }
        if let jpg = capture.markPhoto(probe.frame, hit) {
            roomPhotos[m.id] = jpg
            m.photo = true
        }
        roomMarks.append(m)
        syncOverlay()
        capture.markOverlay.flash(m.id)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        placed = PlacedMark(id: m.id, place: placeText(hit, surface: j.surface ?? "wall"))
        armPlaque()
        if m.type == .other { labelTarget = m.id }
        return true
    }

    /// Касание камеры в режиме меток: рядом с уже стоящей меткой — спросить, удалить ли её; иначе поставить новую.
    func tapCamera(at p: CGPoint) {
        guard phase == .scanning, markMode else { return }
        if let id = capture.markOverlay.nearest(to: p, within: 30), let m = roomMarks.first(where: { $0.id == id }) {
            removeTarget = m
            return
        }
        if placeMark(at: p) { capture.markOverlay.ring(at: p) }
    }

    /// «Отменить» на плашке и «Удалить» по касанию метки.
    func removeMark(_ id: UUID) {
        roomMarks.removeAll { $0.id == id }
        roomPhotos[id] = nil
        if placed?.id == id { hidePlaque() }
        syncOverlay()
    }

    /// Быстрый выбор на плашке: сколько штук в блоке, вариант (вода/канализация…), подпись «Другого».
    func updateMark(_ id: UUID, _ change: (inout Mark) -> Void) {
        guard let i = roomMarks.firstIndex(where: { $0.id == id }) else { return }
        change(&roomMarks[i])
        if let v = roomMarks[i].variant { lastVariant[roomMarks[i].type] = v } else { lastVariant[roomMarks[i].type] = nil }
        syncOverlay()
        if placed?.id == id { armPlaque() }
    }

    private func placeText(_ hit: MarkProbe.Hit, surface: String) -> String {
        let p = CGPoint(x: CGFloat(hit.world.x), y: CGFloat(hit.world.z))
        let near = nearestLiveWall(p)
        switch surface {
        case "ceiling":
            guard let near else { return "Потолок" }
            return "Потолок · \(String(format: "%.1f", Double(near.distance)).replacingOccurrences(of: ".", with: ",")) м от стены"
        case "floor":
            return "Пол у стены"
        default:
            var name = "Стена"
            if let near, near.distance < 0.6, let live = livePlan {
                let on = live.openings.filter { $0.parent == near.wall.id }
                if on.contains(where: { $0.kind == .window }) { name = "Стена у окна" }
                else if on.contains(where: { $0.kind == .door }) { name = "Стена у двери" }
            }
            guard let floorY = liveFloorY else { return name }
            return "\(name) · \(Int((Double(max(hit.world.y - floorY, 0)) * 100).rounded())) см от пола"
        }
    }

    /// Плашка висит 6 с; тронули её кнопки — отсчёт заново.
    private func armPlaque() {
        plaqueToken += 1
        let token = plaqueToken
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard let self, self.plaqueToken == token else { return }
            self.placed = nil
        }
    }

    private func hidePlaque() {
        plaqueToken += 1
        if placed != nil { placed = nil }
    }

    /// Строка «почему не поставилось» у точки касания; через 2 с пропадает сама.
    private func showTapNote(_ text: String, at p: CGPoint) {
        guard !text.isEmpty else { return }
        tapNoteToken += 1
        let token = tapNoteToken
        tapNote = TapNote(point: p, text: text)
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard let self, self.tapNoteToken == token else { return }
            self.tapNote = nil
        }
    }

    private func hideTapNote() {
        tapNoteToken += 1
        if tapNote != nil { tapNote = nil }
    }

    private func syncOverlay() {
        capture.markOverlay.set(roomMarks.compactMap { m -> MarkOverlayView.Item? in
            guard let w = m.world, w.count == 3 else { return nil }
            return MarkOverlayView.Item(id: m.id, world: SIMD3<Float>(w[0], w[1], w[2]), symbol: m.type.symbol(m.variant))
        })
    }

    /// Метки текущей съёмки помещения больше не нужны (отмена, ошибка, новая съёмка, привязаны и сохранены).
    private func clearRoomMarks() {
        if markMode { markMode = false }
        if !roomMarks.isEmpty { roomMarks = [] }
        roomPhotos = [:]
        liveFloorY = nil
        removeTarget = nil
        labelTarget = nil
        hidePlaque()
        hideTapNote()
        syncOverlay()
    }

    // MARK: - Подсказки без мелькания

    /// Новая подсказка показывается, если держится ≥1 с; показанная висит ≥1,5 с.
    func propose(_ h: ScanHint?) {
        let now = Date()
        if h != candidate {
            candidate = h
            candidateSince = now
        }
        guard h != hint else { return }
        let stable = now.timeIntervalSince(candidateSince) >= ((h?.serious ?? false) ? 0.4 : 1.0)
        if stable && now.timeIntervalSince(shownSince) >= 1.5 {
            hint = h
            shownSince = now
        }
    }
}

/// Что под крестиком в режиме меток: годится точка или нет и подпись.
struct CrossState: Equatable {
    enum Kind { case idle, ok, warn, gray }
    var kind: Kind = .idle
    var text = ""
    /// Жирное название типа перед « · …» при годной цели (0.6.1).
    var boldPrefix: String? = nil
}

/// Состояние крестика отдельно от экрана обмера: меняется до 5 раз в секунду,
/// и перерисовываются только крестик и кнопка «Поставить».
@MainActor
final class CrosshairModel: ObservableObject {
    @Published var state = CrossState()
}

/// Причина, почему касание камеры не поставило метку, и точка касания (в координатах экрана).
struct TapNote: Equatable {
    var point: CGPoint
    var text: String
}

/// Только что поставленная метка — для плашки «Розетка 4 поставлена».
struct PlacedMark: Equatable {
    var id: UUID
    /// «Стена у окна · 31 см от пола».
    var place: String
}
