import RoomPlan
import SwiftUI
import simd

/// Помещение на плане сверху. Координаты в метрах: x вправо, y = z ARKit (вниз по экрану).
/// Так вид сверху не зеркалится: ARKit правый, y вверх, z «к зрителю».
struct PlanRoom: Identifiable {
    /// Стена: концы на плане (м), id стены RoomPlan, высота (м).
    struct Seg {
        var a: CGPoint
        var b: CGPoint
        var id = UUID()
        var height: Double = 0
        var lowConfidence = false
        /// Толщина наружу от комнаты, м («Строится», 0.7.4): до соседней комнаты — половина перегородки. 0 — по умолчанию.
        var thickness: Double = 0
        var length: Double { Double(hypot(b.x - a.x, b.y - a.y)) }
    }
    enum OpeningKind { case door, window, opening }
    /// Проём: концы на плане, стена-родитель, высота и низ от пола (у окна — подоконник), м.
    struct Opening {
        var a: CGPoint
        var b: CGPoint
        var kind: OpeningKind
        var id = UUID()
        var parent: UUID?
        var height: Double = 0
        var bottom: Double = 0
        /// 0.7.2: тот же проём у соседней обведённой комнаты (`TracedOpening.pairId`).
        var pairId: UUID?
        /// 0.7.4: куда открывается дверь (+1 — в эту комнату, −1 — из неё) и петли у конца b. nil — неизвестно.
        var swing: Int?
        var hingeAtB = false
        var lowConfidence = false
        /// Тип исправлен вручную — оранжевая метка «распознано плохо» больше не нужна.
        var edited = false
        /// Глубина откоса (от плоскости стены до рамы), м; 0 — не мерили.
        var reveal: Double = 0
        /// Оценка откоса по LiDAR (подсказка, не замер), м; 0 — нет.
        var revealEstimate: Double = 0
        /// Для 3D: рулетка, иначе разумная оценка LiDAR (8–35 см), иначе 0 — по умолчанию.
        var revealForModel: Double {
            if reveal > 0 { return reveal }
            return (0.08...0.35).contains(revealEstimate) ? revealEstimate : 0
        }
        var width: Double { Double(hypot(b.x - a.x, b.y - a.y)) }
    }

    let id: UUID
    var name: String
    var walls: [Seg] = []
    var openings: [Opening] = []
    var floor: [CGPoint] = []
    var objects: [PlanObject] = []
    /// Убранные правкой проёмы и предметы: на экране правки видны бледно, их можно вернуть.
    var removedOpenings: [Opening] = []
    var removedObjects: [PlanObject] = []
    /// Метки инженерии (розетки, батареи, стояки…) — уже на своих местах в этом плане.
    var marks: [PlanMark] = []
    /// Высота потолка по скану, м (самая высокая стена помещения). 0 — неизвестно.
    var height: Double = 0
    /// Помещение обведено с плана застройщика (а не снято LiDAR): размеры показываем серым.
    var isPlanSource = false
    /// Высота потолка оставлена по умолчанию (2,70 м).
    var ceilingIsDefault = false
    /// Балкон или лоджия.
    var isSummer = false
    /// Контур балкона подобран под цифру плана: размеры примерные.
    var fitted = false
    /// Зоны без стены между ними (кухня 5,06 и гостиная 14,23 в одном помещении).
    var zones: [TracedZone] = []
    /// Площадь, которую показываем: «Строится» — цифра плана, если обводка с ней сходится (0.7.4).
    var shownM2: Double?
    var labelArea: Double { shownM2 ?? area }

    var heightText: String {
        guard height > 0 else { return "" }
        let base = "потолок " + String(format: "%.2f м", height).replacingOccurrences(of: ".", with: ",")
        return ceilingIsDefault ? base + " · по умолч." : base
    }

    var area: Double {
        guard floor.count > 2 else { return 0 }
        var s = 0.0
        for i in floor.indices {
            let p = floor[i], q = floor[(i + 1) % floor.count]
            s += Double(p.x * q.y - q.x * p.y)
        }
        return abs(s) / 2
    }

    var points: [CGPoint] { walls.flatMap { [$0.a, $0.b] } + floor }

    /// Единичная нормаль стены внутрь помещения.
    /// Берётся по обходу контура (как наружная сторона стен в 3D), а не «в сторону центра»:
    /// в Г- и П-образных комнатах центр оказывается не с той стороны стены, и лево с право менялись местами.
    /// Контур не замкнут или стена в него не вошла — в сторону центра, как раньше.
    func inward(of wall: Seg) -> CGPoint {
        let L = max(wall.length, 0.0001)
        let d = (wall.b - wall.a) * (1 / CGFloat(L))
        if let loop = Adjust.orderLoop(walls), let i = loop.firstIndex(where: { walls[$0.0].id == wall.id }) {
            let pts = loop.map { j, rev in rev ? walls[j].b : walls[j].a }
            var area: CGFloat = 0
            for k in pts.indices {
                let p = pts[k], q = pts[(k + 1) % pts.count]
                area += p.x * q.y - q.x * p.y
            }
            // направление стены по ходу обхода; при обходе «против часовой» комната слева
            let u = loop[i].1 ? d * -1 : d
            return area > 0 ? CGPoint(x: -u.y, y: u.x) : CGPoint(x: u.y, y: -u.x)
        }
        var n = CGPoint(x: -d.y, y: d.x)
        let toCenter = center - (wall.a + wall.b) * 0.5
        if n.x * toCenter.x + n.y * toCenter.y < 0 { n = n * -1 }
        return n
    }

    /// Стена, как её видно изнутри помещения: левый угол и направление вдоль стены вправо.
    /// В выпуклой комнате результат тот же, что и раньше (проверено прототипом marks_proto.py).
    func viewFrame(of wall: Seg) -> (origin: CGPoint, u: CGPoint, length: Double) {
        let mid = (wall.a + wall.b) * 0.5
        let f = inward(of: wall) * -1                     // взгляд из комнаты на стену
        let right = CGPoint(x: -f.y, y: f.x)              // ARKit: right = forward × up
        let L = max(wall.length, 0.0001)
        var u = (wall.b - wall.a) * (1 / CGFloat(L))
        if u.x * right.x + u.y * right.y < 0 { u = u * -1 }
        let origin = (wall.a.x - mid.x) * u.x + (wall.a.y - mid.y) * u.y <= 0 ? wall.a : wall.b
        return (origin, u, L)
    }

    /// Левый угол стены, как его считали до 0.6 («взгляд от центра комнаты»).
    /// Нужен только для сравнения: найти старые замеры «от угла до проёма», у которых сторона поменялась.
    func legacyLeftCorner(of wall: Seg) -> CGPoint {
        let mid = (wall.a + wall.b) * 0.5
        var f = mid - center
        f = f * (1 / max(f.length, 0.0001))
        let right = CGPoint(x: -f.y, y: f.x)
        let L = max(wall.length, 0.0001)
        var u = (wall.b - wall.a) * (1 / CGFloat(L))
        if u.x * right.x + u.y * right.y < 0 { u = u * -1 }
        return (wall.a.x - mid.x) * u.x + (wall.a.y - mid.y) * u.y <= 0 ? wall.a : wall.b
    }

    /// В 0.6 у этой стены левый и правый угол поменялись местами (внутренняя стена Г- или П-образной комнаты).
    func sidesChanged(_ wall: Seg) -> Bool {
        let old = legacyLeftCorner(of: wall)
        let new = viewFrame(of: wall).origin
        return hypot(old.x - new.x, old.y - new.y) > 0.001
    }

    /// Положение точки вдоль стены от левого угла (м).
    func along(_ p: CGPoint, wall: Seg) -> Double {
        let f = viewFrame(of: wall)
        return Double((p.x - f.origin.x) * f.u.x + (p.y - f.origin.y) * f.u.y)
    }

    var center: CGPoint {
        let pts = floor.count > 2 ? floor : points
        guard !pts.isEmpty else { return .zero }
        return CGPoint(x: pts.map(\.x).reduce(0, +) / CGFloat(pts.count),
                       y: pts.map(\.y).reduce(0, +) / CGFloat(pts.count))
    }

    /// Как назвать стену человеку: «Стена с окном», «Стена с дверью», иначе по длине.
    func wallTitle(_ id: UUID?) -> String {
        guard let id, let w = walls.first(where: { $0.id == id }) else { return "Стена" }
        let on = openings.filter { $0.parent == id }
        if on.contains(where: { $0.kind == .window }) { return "Стена с окном" }
        if on.contains(where: { $0.kind == .door }) { return "Стена с дверью" }
        if on.contains(where: { $0.kind == .opening }) { return "Стена с проёмом" }
        return "Стена \(Int((w.length * 1000).rounded())) мм"
    }
}

/// Предмет (мебель, техника): прямоугольник на плане, высота и низ от пола (м).
struct PlanObject: Identifiable {
    var id: UUID
    /// Категория RoomPlan: bed, sofa, chair, table, storage, …
    var category: String
    var center: CGPoint
    /// Направление ширины предмета на плане (рад).
    var angle: Double
    var width: Double
    var depth: Double
    var height: Double
    var bottom: Double = 0
    var lowConfidence = false
    var edited = false

    var corners: [CGPoint] {
        let u = CGPoint(x: cos(angle), y: sin(angle)), v = CGPoint(x: -sin(angle), y: cos(angle))
        let w = CGFloat(width / 2), d = CGFloat(depth / 2)
        return [center - u * w - v * d, center + u * w - v * d, center + u * w + v * d, center - u * w + v * d]
    }

    var title: String { Self.title(category) }

    static let categories = ["bed", "sofa", "chair", "table", "storage", "refrigerator", "stove", "oven",
                             "dishwasher", "washerDryer", "sink", "bathtub", "toilet", "television",
                             "fireplace", "stairs"]

    static func title(_ c: String) -> String {
        switch c {
        case "bed": return "Кровать"
        case "sofa": return "Диван"
        case "chair": return "Стул / кресло"
        case "table": return "Стол"
        case "storage": return "Шкаф / тумба"
        case "refrigerator": return "Холодильник"
        case "stove": return "Плита"
        case "oven": return "Духовка"
        case "dishwasher": return "Посудомойка"
        case "washerDryer": return "Стиральная машина"
        case "sink": return "Раковина / мойка"
        case "bathtub": return "Ванна / душ"
        case "toilet": return "Унитаз"
        case "television": return "Телевизор"
        case "fireplace": return "Камин"
        case "stairs": return "Лестница"
        default: return "Предмет"
        }
    }
}

extension PlanRoom.OpeningKind {
    var code: String { self == .door ? "door" : self == .window ? "window" : "opening" }
    var title: String { self == .door ? "Дверь" : self == .window ? "Окно" : "Проём" }
    init?(code: String) {
        switch code {
        case "door": self = .door
        case "window": self = .window
        case "opening": self = .opening
        default: return nil
        }
    }
}

/// 0.7.2 (тест Т6): двери и перегородки между обведёнными комнатами.
/// Цвета проёмов (макет 0.7.2, §4.2): окно голубое (двойная линия), дверь коричневая, проём без двери
/// серый пунктир — на экране обводки, на плане и в PDF одинаково.
enum OpeningPalette {
    static func color(_ kind: String, dark: Bool) -> Color {
        switch kind {
        case "window":
            return dark ? Color(red: 0.235, green: 0.765, blue: 0.941) : Color(red: 0, green: 0.635, blue: 0.851)
        case "door":
            return dark ? Color(red: 0.878, green: 0.541, blue: 0.271) : Color(red: 0.722, green: 0.392, blue: 0.118)
        default:
            return dark ? Color(red: 0.631, green: 0.631, blue: 0.651) : Color(red: 0.486, green: 0.486, blue: 0.510)
        }
    }

    static func color(_ kind: PlanRoom.OpeningKind, dark: Bool) -> Color {
        switch kind {
        case .window: return color("window", dark: dark)
        case .door: return color("door", dark: dark)
        case .opening: return color("opening", dark: dark)
        }
    }
}

enum PlanShared {
    /// Толщина стен обведённых комнат: половина расстояния до соседней комнаты, наружная — 30 см, у балкона — 10.
    /// Раньше толщина зависела от окна на стене, и в 3D стояли то 10, то 36 см (тест Т8-А п. 55).
    static func withWallThickness(_ rooms: [PlanRoom]) -> [PlanRoom] {
        rooms.map { r in
            guard r.isPlanSource else { return r }
            var r = r
            for i in r.walls.indices where r.walls[i].thickness == 0 {
                let g = gap(r.walls[i], of: r, in: rooms)
                r.walls[i].thickness = g.map { min(max($0 / 2, 0.03), 0.25) } ?? (r.isSummer ? 0.1 : 0.3)
            }
            return r
        }
    }

    /// Расстояние от стены наружу до стены соседней обведённой комнаты (до 70 см), м.
    static func gap(_ w: PlanRoom.Seg, of r: PlanRoom, in rooms: [PlanRoom]) -> Double? {
        let L = w.length
        guard L > 0.05 else { return nil }
        let n = r.inward(of: w), ux = Double(w.b.x - w.a.x) / L, uy = Double(w.b.y - w.a.y) / L
        var best: Double?
        for q in rooms where q.id != r.id && q.isPlanSource {
            for v in q.walls where v.length > 0.05 {
                let vx = Double(v.b.x - v.a.x) / v.length, vy = Double(v.b.y - v.a.y) / v.length
                guard abs(ux * vy - uy * vx) < 0.05 else { continue }
                let d = -(Double(v.a.x + v.b.x - w.a.x - w.b.x) / 2 * Double(n.x) + Double(v.a.y + v.b.y - w.a.y - w.b.y) / 2 * Double(n.y))
                guard d > 0.01, d < 0.7 else { continue }
                let t1 = Double(v.a.x - w.a.x) * ux + Double(v.a.y - w.a.y) * uy, t2 = Double(v.b.x - w.a.x) * ux + Double(v.b.y - w.a.y) * uy
                guard min(L, max(t1, t2)) - max(0, min(t1, t2)) >= 0.4 * min(L, v.length) else { continue }
                best = min(best ?? d, d)
            }
        }
        return best
    }

    /// Варианты имени для тесной подписи (тест Т6, п. 24): полное, затем короче с точкой —
    /// «Гардеробная» → «Гардероб.» → … → «Гард.». Не короче 4 букв.
    static func abbreviations(_ name: String) -> [String] {
        var out = [name]
        let chars = Array(name)
        var k = chars.count - 2
        while k >= 4 {
            var cut = String(chars[0..<k])
            while let last = cut.last, last == "-" || last == " " || last == "." { cut.removeLast() }
            let cand = cut + "."
            if cut.count >= 4, cand.count < name.count, !out.contains(cand) { out.append(cand) }
            k -= 1
        }
        return out
    }

    /// Размер стены пишем один раз (тест Т6, п. 24: «1107, 1790, 2435, 3729 по два раза»): у общей стены
    /// двух комнат одинаковые длины (±5 мм) на параллельных рёбрах ближе 45 см — подпись остаётся
    /// со стороны большей комнаты. Возвращает id стен, у которых подпись не рисуем.
    static func duplicateWallLabels(_ rooms: [PlanRoom]) -> Set<UUID> {
        struct W {
            let room: Int
            let seg: PlanRoom.Seg
            let area: Double
        }
        var ws: [W] = []
        for (ri, r) in rooms.enumerated() where r.isPlanSource {
            let a = r.area
            for s in r.walls where s.length > 0.05 { ws.append(W(room: ri, seg: s, area: a)) }
        }
        var skip = Set<UUID>()
        for i in ws.indices {
            for j in ws.indices where j > i {
                let p = ws[i], q = ws[j]
                guard p.room != q.room, abs(p.seg.length - q.seg.length) <= 0.005,
                      !skip.contains(p.seg.id), !skip.contains(q.seg.id) else { continue }
                let L = p.seg.length
                let ux = Double(p.seg.b.x - p.seg.a.x) / L, uy = Double(p.seg.b.y - p.seg.a.y) / L
                let vx = Double(q.seg.b.x - q.seg.a.x) / q.seg.length, vy = Double(q.seg.b.y - q.seg.a.y) / q.seg.length
                guard abs(ux * vy - uy * vx) <= sin(5.0 * .pi / 180.0) else { continue }
                // расстояние от середины второй стены до линии первой
                let mx = Double(q.seg.a.x + q.seg.b.x) / 2 - Double(p.seg.a.x)
                let my = Double(q.seg.a.y + q.seg.b.y) / 2 - Double(p.seg.a.y)
                guard abs(mx * uy - my * ux) <= 0.45 else { continue }
                // перекрытие вдоль стены — не меньше половины
                let t1 = Double(q.seg.a.x - p.seg.a.x) * ux + Double(q.seg.a.y - p.seg.a.y) * uy
                let t2 = Double(q.seg.b.x - p.seg.a.x) * ux + Double(q.seg.b.y - p.seg.a.y) * uy
                let ov = min(L, max(t1, t2)) - max(0, min(t1, t2))
                guard ov >= 0.5 * L else { continue }
                skip.insert(p.area >= q.area ? q.seg.id : p.seg.id)
            }
        }
        return skip
    }

    /// Дверь или проём между двумя обведёнными комнатами есть в обеих (у каждой своя дыра в стене),
    /// но это одна дверь (в тесте 11 дверей вместо 6). Возвращает: id второй копии → id основной.
    /// Сначала пары по связи `pairId` (с 0.7.2 — дверь, проём и окно балкона, любое расстояние),
    /// затем для проёмов без связи (обводка 0.7.1) — по геометрии: тот же тип, параллельно, середины ≤ 45 см.
    static func duplicateOpenings(in rooms: [PlanRoom]) -> [UUID: UUID] {
        var out: [UUID: UUID] = [:]
        var paired = Set<UUID>()
        var allIds = Set<UUID>()
        for r in rooms where r.isPlanSource { for o in r.openings { allIds.insert(o.id) } }
        for r in rooms where r.isPlanSource {
            for o in r.openings {
                guard let pid = o.pairId, pid != o.id, allIds.contains(pid),
                      !paired.contains(o.id), !paired.contains(pid) else { continue }
                out[pid] = o.id
                paired.insert(o.id)
                paired.insert(pid)
            }
        }
        var primaries: [(room: Int, o: PlanRoom.Opening, mid: CGPoint, dir: CGPoint)] = []
        var matched = Set<UUID>()
        for (ri, r) in rooms.enumerated() where r.isPlanSource {
            for o in r.openings where o.kind != .window && !paired.contains(o.id) {
                let w = o.width
                guard w > 0.05 else { continue }
                let dir = CGPoint(x: (o.b.x - o.a.x) / CGFloat(w), y: (o.b.y - o.a.y) / CGFloat(w))
                let mid = CGPoint(x: (o.a.x + o.b.x) / 2, y: (o.a.y + o.b.y) / 2)
                let match = primaries.first { pr in
                    guard pr.room != ri, pr.o.kind == o.kind, !matched.contains(pr.o.id) else { return false }
                    let cross = abs(Double(pr.dir.x * dir.y - pr.dir.y * dir.x))
                    guard cross < 0.1 else { return false }
                    let d = Double(hypot(pr.mid.x - mid.x, pr.mid.y - mid.y))
                    return d <= 0.45 && abs(pr.o.width - w) <= max(0.25, 0.4 * w)
                }
                if let match {
                    out[o.id] = match.o.id
                    matched.insert(match.o.id)
                } else {
                    primaries.append((ri, o, mid, dir))
                }
            }
        }
        return out
    }

    /// Обе стороны одного проёма между обведёнными комнатами (сам проём — первый).
    static func sides(of id: UUID, in rooms: [PlanRoom]) -> [UUID] {
        let copies = duplicateOpenings(in: rooms)
        return [id] + [copies[id], copies.first { $0.value == id }?.key].compactMap { $0 }
    }

    /// Перегородка между соседними обведёнными комнатами — две параллельные стены на расстоянии 2–35 см.
    /// Возвращает четырёхугольники (м) между ними без дверных проёмов: на плане перегородка
    /// заливается и читается одной стеной, а не двумя линиями («двойные стены кухня/спальня»).
    static func partitionFills(_ rooms: [PlanRoom]) -> [[CGPoint]] {
        let plan = rooms.filter(\.isPlanSource)
        guard plan.count >= 2 else { return [] }
        var out: [[CGPoint]] = []
        for i in 0..<(plan.count - 1) {
            for j in (i + 1)..<plan.count {
                for w1 in plan[i].walls {
                    let L1 = w1.length
                    guard L1 > 0.2 else { continue }
                    let ux = Double(w1.b.x - w1.a.x) / L1, uy = Double(w1.b.y - w1.a.y) / L1
                    let nx = -uy, ny = ux
                    func along(_ p: CGPoint) -> Double { Double(p.x - w1.a.x) * ux + Double(p.y - w1.a.y) * uy }
                    func across(_ p: CGPoint) -> Double { Double(p.x - w1.a.x) * nx + Double(p.y - w1.a.y) * ny }
                    for w2 in plan[j].walls {
                        let L2 = w2.length
                        guard L2 > 0.2 else { continue }
                        let vx = Double(w2.b.x - w2.a.x) / L2, vy = Double(w2.b.y - w2.a.y) / L2
                        guard abs(ux * vy - uy * vx) < 0.05 else { continue }
                        let d1 = across(w2.a), d2 = across(w2.b)
                        let gap = (d1 + d2) / 2
                        guard abs(gap) >= 0.02, abs(gap) <= 0.55, abs(d1 - d2) < 0.04 else { continue }
                        let t1 = along(w2.a), t2 = along(w2.b)
                        let lo = max(0, min(t1, t2)), hi = min(L1, max(t1, t2))
                        guard hi - lo > 0.2 else { continue }
                        var cuts: [(Double, Double)] = []
                        for o in plan[i].openings where o.parent == w1.id {
                            let a = along(o.a), b = along(o.b)
                            cuts.append((min(a, b), max(a, b)))
                        }
                        for o in plan[j].openings where o.parent == w2.id {
                            let a = along(o.a), b = along(o.b)
                            cuts.append((min(a, b), max(a, b)))
                        }
                        var segs: [(Double, Double)] = [(lo, hi)]
                        for c in cuts {
                            segs = segs.flatMap { sg -> [(Double, Double)] in
                                if c.1 <= sg.0 || c.0 >= sg.1 { return [sg] }
                                var parts: [(Double, Double)] = []
                                if c.0 > sg.0 { parts.append((sg.0, c.0)) }
                                if c.1 < sg.1 { parts.append((c.1, sg.1)) }
                                return parts
                            }
                        }
                        for sg in segs where sg.1 - sg.0 > 0.02 {
                            func P(_ t: Double, _ off: Double) -> CGPoint {
                                CGPoint(x: Double(w1.a.x) + ux * t + nx * off, y: Double(w1.a.y) + uy * t + ny * off)
                            }
                            out.append([P(sg.0, 0), P(sg.1, 0), P(sg.1, gap), P(sg.0, gap)])
                        }
                    }
                }
            }
        }
        return out
    }
}

/// Точка метки на тёмной мини-карте камеры.
struct PlanMarkDot {
    let point: CGPoint
    let color: Color
}

/// Положение телефона на плане: точка и направление взгляда.
struct DevicePose {
    var position: CGPoint
    var heading: CGPoint
}

enum PlanBuilder {
    /// Сборка PlanRoom из ручной обводки плана застройщика (в пикселях рабочей картинки).
    /// Ось y картинки направлена вниз — как y плана (= z ARKit), зеркалить не нужно.
    static func room(traced: TracedRoom, mmPerPx: Double, defaultHeight: Double,
                     ceilingIsDefault: Bool, id: UUID, name: String) -> PlanRoom {
        var p = PlanRoom(id: id, name: name)
        p.isPlanSource = true
        p.height = traced.height ?? defaultHeight
        p.ceilingIsDefault = traced.height == nil && ceilingIsDefault
        let mPerPx = CGFloat(mmPerPx / 1000.0)
        guard traced.corners.count >= 3, mPerPx > 0 else { return p }
        let pts = traced.corners.map { CGPoint(x: $0.x * mPerPx, y: $0.y * mPerPx) }
        p.floor = pts
        var walls: [PlanRoom.Seg] = []
        for i in pts.indices {
            let a = pts[i]
            let b = pts[(i + 1) % pts.count]
            let wid = i < traced.wallIds.count ? traced.wallIds[i] : UUID()
            walls.append(PlanRoom.Seg(a: a, b: b, id: wid, height: p.height))
        }
        p.walls = walls
        var openings: [PlanRoom.Opening] = []
        for o in traced.openings {
            guard o.wallIndex >= 0 && o.wallIndex < walls.count else { continue }
            let w = walls[o.wallIndex]
            let L = w.length
            guard L > 0.01 else { continue }
            let ux = (w.b.x - w.a.x) / CGFloat(L)
            let uy = (w.b.y - w.a.y) / CGFloat(L)
            var aM = max(0.0, min(L, o.aPx * mmPerPx / 1000.0))
            var bM = max(0.0, min(L, o.bPx * mmPerPx / 1000.0))
            if bM < aM { swap(&aM, &bM) }
            guard bM - aM > 0.05 else { continue }
            let pa = CGPoint(x: w.a.x + ux * CGFloat(aM), y: w.a.y + uy * CGFloat(aM))
            let pb = CGPoint(x: w.a.x + ux * CGFloat(bM), y: w.a.y + uy * CGFloat(bM))
            let kind = PlanRoom.OpeningKind(code: o.kind) ?? .opening
            var op = PlanRoom.Opening(a: pa, b: pb, kind: kind, id: o.id,
                                      parent: w.id, height: o.height, bottom: o.bottom)
            op.pairId = o.pairId
            op.swing = o.hinge
            // nil — до 0.7.4 (петли у начала проёма)
            op.hingeAtB = (o.hingeEnd == 1) != (o.aPx > o.bPx)
            openings.append(op)
        }
        p.openings = openings
        return p
    }

    static func room(_ r: CapturedRoom, id: UUID, name: String) -> PlanRoom {
        var p = PlanRoom(id: id, name: name)
        p.walls = r.walls.map { seg($0) }
        p.height = Double(r.walls.map(\.dimensions.y).max() ?? 0)
        // уровень пола: низ стен (у RoomPlan центр стены — на середине высоты)
        let floorY = r.walls.map { $0.transform.columns.3.y - $0.dimensions.y / 2 }.min() ?? 0
        p.openings = r.doors.map { opening($0, .door, floorY) }
            + r.windows.map { opening($0, .window, floorY) }
            + r.openings.map { opening($0, .opening, floorY) }
        if let f = r.floors.first {
            p.floor = f.polygonCorners.map { c in
                let w = f.transform * SIMD4<Float>(c.x, c.y, c.z, 1)
                return CGPoint(x: CGFloat(w.x), y: CGFloat(w.z))
            }
        }
        p.objects = r.objects.map { o in
            let c = o.transform.columns.3, ux = o.transform.columns.0
            return PlanObject(id: o.identifier, category: String(describing: o.category),
                              center: CGPoint(x: CGFloat(c.x), y: CGFloat(c.z)),
                              angle: Double(atan2(ux.z, ux.x)),
                              width: Double(o.dimensions.x), depth: Double(o.dimensions.z),
                              height: Double(o.dimensions.y),
                              bottom: Double(max(c.y - o.dimensions.y / 2 - floorY, 0)),
                              lowConfidence: o.confidence == .low)
        }
        return p
    }

    static func seg(_ s: CapturedRoom.Surface) -> PlanRoom.Seg {
        let c = s.transform.columns.3, u = s.transform.columns.0
        let len = simd_length(SIMD2<Float>(u.x, u.z))
        let dx = len > 0 ? u.x / len : 1, dz = len > 0 ? u.z / len : 0
        let h = s.dimensions.x / 2
        return .init(a: CGPoint(x: CGFloat(c.x - dx * h), y: CGFloat(c.z - dz * h)),
                     b: CGPoint(x: CGFloat(c.x + dx * h), y: CGFloat(c.z + dz * h)),
                     id: s.identifier, height: Double(s.dimensions.y), lowConfidence: s.confidence == .low)
    }

    static func opening(_ s: CapturedRoom.Surface, _ kind: PlanRoom.OpeningKind, _ floorY: Float = 0) -> PlanRoom.Opening {
        let g = seg(s)
        let bottom = s.transform.columns.3.y - s.dimensions.y / 2 - floorY
        return .init(a: g.a, b: g.b, kind: kind, id: s.identifier, parent: s.parentIdentifier,
                     height: Double(s.dimensions.y), bottom: Double(max(bottom, 0)),
                     lowConfidence: s.confidence == .low)
    }

    static func pose(_ t: simd_float4x4) -> DevicePose {
        let f = -t.columns.2
        let n = max(simd_length(SIMD2<Float>(f.x, f.z)), 0.001)
        return DevicePose(position: CGPoint(x: CGFloat(t.columns.3.x), y: CGFloat(t.columns.3.z)),
                          heading: CGPoint(x: CGFloat(f.x / n), y: CGFloat(f.z / n)))
    }

    /// Главное направление стен (по модулю 90°) — чтобы план стоял ровно, а не наискосок.
    static func mainAngle(_ rooms: [PlanRoom]) -> Double {
        var sx = 0.0, sy = 0.0
        for r in rooms {
            for w in r.walls {
                let dx = Double(w.b.x - w.a.x), dy = Double(w.b.y - w.a.y)
                let len = hypot(dx, dy)
                guard len > 0.3 else { continue }
                let a = atan2(dy, dx) * 4
                sx += cos(a) * len
                sy += sin(a) * len
            }
        }
        return (sx == 0 && sy == 0) ? 0 : atan2(sy, sx) / 4
    }
}

extension CGPoint {
    func rotated(_ a: Double) -> CGPoint {
        let c = CGFloat(cos(a)), s = CGFloat(sin(a))
        return CGPoint(x: x * c - y * s, y: x * s + y * c)
    }
    static func - (l: CGPoint, r: CGPoint) -> CGPoint { CGPoint(x: l.x - r.x, y: l.y - r.y) }
    static func + (l: CGPoint, r: CGPoint) -> CGPoint { CGPoint(x: l.x + r.x, y: l.y + r.y) }
    static func * (l: CGPoint, k: CGFloat) -> CGPoint { CGPoint(x: l.x * k, y: l.y * k) }
    var length: CGFloat { hypot(x, y) }
}

/// Как план ложится в рамку экрана: поворот (стены ровно), масштаб, приближение, сдвиг.
/// Одна и та же рамка нужна для рисования и для нажатий на стены.
struct PlanFrame {
    /// Поворот, чтобы стены стояли ровно, и поворот пользователя (вращение плана пальцами).
    let angle: Double
    let rotation: Double
    /// Точек экрана на метр с учётом приближения.
    let k: CGFloat
    private let k0: CGFloat, ox0: CGFloat, oy0: CGFloat, minX: CGFloat, minY: CGFloat
    private let c: CGPoint, zoom: CGFloat, pan: CGSize

    init?(rooms: [PlanRoom], extra: [CGPoint] = [], size: CGSize, pad: CGFloat,
          zoom: CGFloat = 1, pan: CGSize = .zero, rotation: Double = 0) {
        // дверь «Строится», которая открывается наружу, тоже должна влезть в кадр
        let extra = extra + rooms.filter(\.isPlanSource).flatMap { r in
            r.openings.filter { $0.kind == .door && ($0.swing ?? 0) < 0 && $0.pairId == nil }.flatMap { o -> [CGPoint] in
                guard let w = r.walls.first(where: { $0.id == o.parent }) else { return [] }
                let n = r.inward(of: w) * -CGFloat(o.width + 0.2)
                return [o.a + n, o.b + n]
            }
        }
        let angle = -PlanBuilder.mainAngle(rooms)
        // «Строится»: стены толстые, рисуются наружу от комнаты — им тоже нужно место в кадре
        let walls = rooms.filter(\.isPlanSource).flatMap { r -> [CGPoint] in
            let t: CGFloat = r.isSummer ? 0.1 : 0.2
            return r.points.map { $0.rotated(angle) }.flatMap { [CGPoint(x: $0.x - t, y: $0.y - t), CGPoint(x: $0.x + t, y: $0.y + t)] }
        }
        let pts = (rooms.flatMap(\.points) + extra).map { $0.rotated(angle) } + walls
        guard let minX = pts.map(\.x).min(), let maxX = pts.map(\.x).max(),
              let minY = pts.map(\.y).min(), let maxY = pts.map(\.y).max() else { return nil }
        let w = max(maxX - minX, 1), h = max(maxY - minY, 1)
        // при повороте план вписываем по большей стороне, чтобы он не «дышал»
        let turned = abs(sin(rotation)) > 0.01
        let fw = turned ? max(w, h) : w, fh = turned ? max(w, h) : h
        k0 = min((size.width - 2 * pad) / fw, (size.height - 2 * pad) / fh)
        ox0 = (size.width - w * k0) / 2
        oy0 = (size.height - h * k0) / 2
        self.angle = angle
        self.rotation = rotation
        self.minX = minX
        self.minY = minY
        self.zoom = zoom
        self.pan = pan
        c = CGPoint(x: size.width / 2, y: size.height / 2)
        k = k0 * zoom
    }

    /// Метры плана → точка экрана: вписать → повернуть вокруг центра → приблизить → сдвинуть.
    func P(_ p: CGPoint) -> CGPoint {
        let r = p.rotated(angle)
        let base = CGPoint(x: ox0 + (r.x - minX) * k0, y: oy0 + (r.y - minY) * k0)
        let v = (base - c).rotated(rotation)
        return CGPoint(x: c.x + v.x * zoom + pan.width, y: c.y + v.y * zoom + pan.height)
    }

    /// Сдвиг на экране (точки) → сдвиг на плане (м).
    func toPlan(_ v: CGSize) -> CGPoint {
        CGPoint(x: v.width / k, y: v.height / k).rotated(-(angle + rotation))
    }

    /// Толщина линии стены на экране — значки меток стоят у её внутренней грани.
    var wallLineWidth: CGFloat { max(2, min(5, k * 0.06)) }

    /// Метка под пальцем (в том числе убранная) — по раскладке цветных значков `MarkBadge`.
    func mark(at q: CGPoint, in rooms: [PlanRoom], tol: CGFloat = 16) -> UUID? {
        MarkBadge.hit(at: q, in: rooms, frame: self, radius: 10, tol: max(tol - 10, 6), editing: true).first?.id
    }

    /// Все метки попавшего значка или пачки (для листа «Здесь N метки» и перетаскивания в правке плана).
    func marks(at q: CGPoint, in rooms: [PlanRoom], tol: CGFloat = 6, editing: Bool = true) -> [PlanMark] {
        MarkBadge.hit(at: q, in: rooms, frame: self, radius: 10, tol: tol, editing: editing)
    }

    private func distance(_ q: CGPoint, _ a0: CGPoint, _ b0: CGPoint) -> CGFloat {
        let a = P(a0), b = P(b0)
        let ab = CGPoint(x: b.x - a.x, y: b.y - a.y)
        let l2 = max(ab.x * ab.x + ab.y * ab.y, 0.0001)
        let t = min(max(((q.x - a.x) * ab.x + (q.y - a.y) * ab.y) / l2, 0), 1)
        return hypot(q.x - (a.x + ab.x * t), q.y - (a.y + ab.y * t))
    }

    /// Ближайший проём (в том числе убранный) — не дальше tol точек.
    func opening(at q: CGPoint, in rooms: [PlanRoom], tol: CGFloat = 22) -> UUID? {
        var best: (CGFloat, UUID)?
        for r in rooms {
            for o in r.openings + r.removedOpenings {
                let d = distance(q, o.a, o.b)
                if d <= tol, best == nil || d < best!.0 { best = (d, o.id) }
            }
        }
        return best?.1
    }

    /// Предмет под пальцем (в том числе удалённый). Из нескольких — самый маленький.
    func object(at q: CGPoint, in rooms: [PlanRoom]) -> UUID? {
        var best: (Double, UUID)?
        for r in rooms {
            for o in r.objects + r.removedObjects {
                let poly = o.corners.map(P)
                var inside = false
                var j = poly.count - 1
                for i in poly.indices {
                    let a = poly[i], b = poly[j]
                    if (a.y > q.y) != (b.y > q.y), q.x < (b.x - a.x) * (q.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
                    j = i
                }
                // маленький предмет — ещё и рядом с ним
                let c = P(o.center)
                if !inside && hypot(q.x - c.x, q.y - c.y) > 18 { continue }
                let area = o.width * o.depth
                if best == nil || area < best!.0 { best = (area, o.id) }
            }
        }
        return best?.1
    }

    /// Ближайшая к точке экрана стена (не дальше tol точек).
    func wall(at q: CGPoint, in rooms: [PlanRoom], tol: CGFloat = 26) -> (room: UUID, wall: UUID)? {
        var best: (CGFloat, UUID, UUID)?
        for r in rooms {
            for s in r.walls {
                let a = P(s.a), b = P(s.b)
                let ab = CGPoint(x: b.x - a.x, y: b.y - a.y)
                let l2 = max(ab.x * ab.x + ab.y * ab.y, 0.0001)
                let t = min(max(((q.x - a.x) * ab.x + (q.y - a.y) * ab.y) / l2, 0), 1)
                let d = hypot(q.x - (a.x + ab.x * t), q.y - (a.y + ab.y * t))
                if d <= tol, best == nil || d < best!.0 { best = (d, r.id, s.id) }
            }
        }
        return best.map { ($0.1, $0.2) }
    }
}

/// Рисует план: полы, мебель, стены, проёмы, подписи и «вы здесь».
struct PlanCanvasView: View {
    var rooms: [PlanRoom]
    var live: PlanRoom? = nil
    var highlight: UUID? = nil
    var device: DevicePose? = nil
    var showLabels = true
    var showLengths = true
    var units: Units = .mm
    var dark = false
    /// Приближение (1 — весь план в рамке) и сдвиг в точках экрана. Подписи от приближения
    /// не растут, поэтому при увеличении появляются размеры и коротких стен.
    var zoom: CGFloat = 1
    var pan: CGSize = .zero
    /// Экран «Замеры»: выбранная стена (оранжевая) и стены с замером (зелёная подпись).
    var selectedWall: UUID? = nil
    var measuredWalls: Set<UUID> = []
    var issueWalls: Set<UUID> = []
    var rotation: Double = 0
    /// Экран «Правка»: выбранный проём или предмет, показ убранного и названий предметов.
    var selectedItem: UUID? = nil
    var editing = false
    /// Мини-карта при съёмке: метки помещения, которое сейчас снимают (точки плана с цветом группы).
    var dots: [PlanMarkDot] = []
    /// Показывать мебель на плане (в режиме правки показывается всегда).
    var showFurniture = true
    /// Для PDF: выносить подписи длин коротких (и не помещающихся) стен в сторону с выносной линией.
    var calloutShortWalls = false
    /// Режим PDF: значки r=6 pt на белом фоне, номера строк ведомости.
    var isPDF = false
    var markNumbers: [UUID: Int] = [:]

    var padding: CGFloat { calloutShortWalls ? 38 : (showLengths ? 28 : rooms.contains(where: \.isPlanSource) ? 14 : 10) }

    var body: some View {
        if dark {
            // мини-карта поверх камеры
            Canvas { ctx, size in draw(ctx: &ctx, size: size) }
        } else {
            // план всегда на белом листе, в тёмной теме тоже (макет 0.7.4 §4.2): на чёрном пропадали площадь и высота
            Canvas { ctx, size in draw(ctx: &ctx, size: size) }
                .environment(\.colorScheme, .light)
                .background(isPDF ? Color.clear : Color.white)
        }
    }

    private func draw(ctx: inout GraphicsContext, size: CGSize) {
        var all = rooms
        if let live { all.append(live) }
        guard let frame = PlanFrame(rooms: all, extra: device.map { [$0.position] } ?? [],
                                    size: size, pad: padding, zoom: zoom, pan: pan, rotation: rotation) else {
            ctx.draw(Text("План появится после первой комнаты").font(.caption)
                        .foregroundColor(dark ? .white.opacity(0.8) : .secondary),
                     at: CGPoint(x: size.width / 2, y: size.height / 2))
            return
        }
        let angle = frame.angle
        let k = frame.k
        func P(_ p: CGPoint) -> CGPoint { frame.P(p) }

        let wallColor: Color = dark ? .white : Color(white: 0.2)
        let floorColor: Color = dark ? .white.opacity(0.12) : Color(red: 0.96, green: 0.94, blue: 0.90)
        let accent = Color(red: 0.95, green: 0.62, blue: 0.20)

        func path(_ poly: [CGPoint]) -> Path {
            var p = Path()
            guard let f = poly.first else { return p }
            p.move(to: P(f))
            poly.dropFirst().forEach { p.addLine(to: P($0)) }
            p.closeSubpath()
            return p
        }

        // «Строится»: стены единым телом — полоса вокруг каждой комнаты, поверх неё полы. Стыки стен и углы
        // перегородок закрашены сами, белых квадратиков нет (тест Т8-А п. 52)
        let solid = PlanShared.withWallThickness(all.filter(\.isPlanSource))
        for r in solid where r.floor.count > 2 {
            let t = r.isSummer ? 0.1 : 0.2
            ctx.stroke(path(r.floor), with: .color(wallColor), style: StrokeStyle(lineWidth: CGFloat(2 * t) * k, lineJoin: .miter))
        }
        for r in solid where r.floor.count > 2 { ctx.fill(path(r.floor), with: .color(dark ? .black : .white)) }
        // полы
        for r in all where r.floor.count > 2 {
            let isLive = r.id == live?.id
            let fill: Color = r.id == highlight ? accent.opacity(dark ? 0.35 : 0.25)
                : isLive ? accent.opacity(0.15) : floorColor
            ctx.fill(path(r.floor), with: .color(fill))
        }
        var furnLabels: [CGRect] = []
        // мебель: тихая подложка (тонкий контур, светлая заливка), чтобы не загромождать план
        if showFurniture || editing {
            let furnFill: Color = editing
                ? Color.blue.opacity(dark ? 0.18 : 0.08)
                : (dark ? .white.opacity(0.08) : Color(white: 0.45).opacity(0.06))
            let furnStroke: Color = editing
                ? Color.blue.opacity(0.38)
                : (dark ? .white.opacity(0.28) : Color(white: 0.45).opacity(0.30))
            let furnLine: CGFloat = editing ? 0.7 : 0.5
            // подписи предметов в правке: выбранный — всегда, остальные — только если помещаются в предмет
            // и не налезают на другие (тест Т3: «Стул / кресло» ×3 слоями)
            // (полное название или короткое — «Стул» вместо «Стул / кресло»)
            func furnLabel(_ o: PlanObject, force: Bool) {
                let c = P(o.center)
                let short = o.title.components(separatedBy: " /").first ?? o.title
                for text in [o.title, short] {
                    let w = CGFloat(text.count) * 5.2 + 4, h: CGFloat = 12
                    let rect = CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h)
                    let fits = CGFloat(max(o.width, o.depth)) * k >= w && CGFloat(min(o.width, o.depth)) * k > 14
                    let free = !furnLabels.contains { $0.intersects(rect) }
                    guard (force && (text == short || free)) || (fits && free) else { continue }
                    furnLabels.append(rect)
                    ctx.draw(Text(text).font(.system(size: 9, weight: force ? .semibold : .regular))
                                .foregroundColor(Color.blue.opacity(0.85)), at: c)
                    return
                }
            }
            for r in all {
                for o in r.objects {
                    let p = path(o.corners)
                    let sel = o.id == selectedItem
                    ctx.fill(p, with: .color(sel ? accent.opacity(0.35) : furnFill))
                    ctx.stroke(p, with: .color(sel ? accent : furnStroke), lineWidth: sel ? 2.5 : furnLine)
                }
                if editing {
                    if let sel = r.objects.first(where: { $0.id == selectedItem }) { furnLabel(sel, force: true) }
                    for o in r.objects where o.id != selectedItem { furnLabel(o, force: false) }
                    for o in r.removedObjects {
                        let p = path(o.corners)
                        let sel = o.id == selectedItem
                        ctx.stroke(p, with: .color(sel ? accent : Color.gray.opacity(0.6)),
                                   style: StrokeStyle(lineWidth: sel ? 2.5 : 1, dash: [3, 3]))
                    }
                }
            }
        }
        // стены
        let lw = frame.wallLineWidth
        // перегородки между обведёнными комнатами — одной сплошной стеной (0.7.2)
        for q in PlanShared.partitionFills(all) {
            ctx.fill(path(q), with: .color(wallColor))
        }
        for r in all {
            let isLive = r.id == live?.id
            for s in r.walls {
                var p = Path()
                p.move(to: P(s.a))
                p.addLine(to: P(s.b))
                let selected = s.id == selectedWall
                ctx.stroke(p, with: .color(isLive || selected ? accent : wallColor),
                           style: StrokeStyle(lineWidth: selected ? lw + 4 : lw, lineCap: .round,
                                              dash: isLive ? [6, 4] : []))
            }
            for o in r.openings where r.isPlanSource {
                drawPlanOpening(ctx: &ctx, o, room: r, all: all, frame: frame, wall: lw, selected: o.id == selectedItem || (o.pairId != nil && o.pairId == selectedItem))
            }
            for o in r.openings where !r.isPlanSource {
                var p = Path()
                p.move(to: P(o.a))
                p.addLine(to: P(o.b))
                // 0.7.2 (макет обводки, §4.2): окно — голубая двойная линия с белым центром (не сливается
                // со стеной), дверь — коричневая полоса, проём без двери — серый пунктир
                let ocol = OpeningPalette.color(o.kind, dark: dark)
                let gap: Color = dark ? .black : .white
                let ow = max(lw + 1, 3.5)
                switch o.kind {
                case .window:
                    ctx.stroke(p, with: .color(ocol), style: StrokeStyle(lineWidth: ow, lineCap: .butt))
                    ctx.stroke(p, with: .color(gap), style: StrokeStyle(lineWidth: ow * 0.55, lineCap: .butt))
                    ctx.stroke(p, with: .color(ocol), style: StrokeStyle(lineWidth: 0.8, lineCap: .butt))
                case .door:
                    ctx.stroke(p, with: .color(gap), style: StrokeStyle(lineWidth: lw + 1, lineCap: .butt))
                    ctx.stroke(p, with: .color(ocol), style: StrokeStyle(lineWidth: max(lw * 0.7, 2.5), lineCap: .butt))
                case .opening:
                    ctx.stroke(p, with: .color(gap), style: StrokeStyle(lineWidth: lw + 1, lineCap: .butt))
                    ctx.stroke(p, with: .color(ocol), style: StrokeStyle(lineWidth: max(lw * 0.7, 2.5),
                                                                          lineCap: .butt, dash: [3, 2]))
                }
                if o.lowConfidence && !o.edited {
                    ctx.stroke(p, with: .color(.orange), style: StrokeStyle(lineWidth: 2, dash: [2, 3]))
                }
                if o.id == selectedItem {
                    ctx.stroke(p, with: .color(accent.opacity(0.6)), style: StrokeStyle(lineWidth: lw + 8, lineCap: .round))
                }
            }
            if editing {
                for o in r.removedOpenings {
                    var p = Path()
                    p.move(to: P(o.a))
                    p.addLine(to: P(o.b))
                    ctx.stroke(p, with: .color(o.id == selectedItem ? accent : Color.gray),
                               style: StrokeStyle(lineWidth: o.id == selectedItem ? lw + 6 : 2, dash: [2, 4]))
                }
            }
        }
        // названия комнат (прямоугольники нужны и словам-вариантам, и длинам стен, чтобы не налезать)
        var labelRects: [CGRect] = []
        if showLabels {
            // комнаты с плана застройщика подписываются после размеров и сами уступают им место (тест Т6, п. 24)
            for r in all where (!r.walls.isEmpty || r.floor.count > 2) && !r.isPlanSource {
                let c = P(r.center)
                labelRects.append(CGRect(x: c.x - 34, y: c.y - 16, width: 68, height: 42))
            }
        }
        // метки инженерии: на светлом/тёмном плане и в PDF — цветные кружки MarkBadge поверх мебели и стен;
        // на тёмной мини-карте камеры — цветные точки с тонкой чёрной обводкой
        var avoidForLengths: [CGRect] = labelRects
        // Размер значка — от размера плана (тест Т3: на миниатюре значки лежали кучей поверх плана):
        // миниатюра (< 130 pt) — только цветные точки 5 pt; мелкий план (карточка объекта, «Готово») —
        // кружки поменьше и без слов; во весь экран, в правке и в PDF — как раньше.
        let minSide = min(size.width, size.height)
        let thumb = !isPDF && !editing && minSide < 130
        let badgeR: CGFloat = isPDF ? 6 : (editing || minSide >= 300) ? 10 : min(max(k * 0.12, 5.5), 9)
        if thumb && !dark {
            for r in all {
                for m in r.marks where !m.mark.deleted {
                    let p = P(m.point)
                    let dot = Path(ellipseIn: CGRect(x: p.x - 2.5, y: p.y - 2.5, width: 5, height: 5))
                    ctx.fill(dot, with: .color(m.mark.palette.fill))
                    ctx.stroke(dot, with: .color(.white), lineWidth: 0.8)
                }
            }
        } else if dark {
            for r in all {
                for m in r.marks where !m.mark.deleted {
                    let p = P(m.point)
                    let dot = Path(ellipseIn: CGRect(x: p.x - 2.2, y: p.y - 2.2, width: 4.4, height: 4.4))
                    ctx.fill(dot, with: .color(m.mark.palette.cam))
                    ctx.stroke(dot, with: .color(.black), lineWidth: 0.8)
                }
            }
            for d in dots {
                let p = P(d.point)
                let dot = Path(ellipseIn: CGRect(x: p.x - 2.2, y: p.y - 2.2, width: 4.4, height: 4.4))
                ctx.fill(dot, with: .color(d.color))
                ctx.stroke(dot, with: .color(.black), lineWidth: 0.8)
            }
        } else {
            let badgeLay = MarkBadge.layout(rooms: all, frame: frame, radius: badgeR, editing: editing)
            avoidForLengths = MarkBadge.draw(badgeLay, ctx: &ctx,
                                             dark: false,
                                             isPDF: isPDF,
                                             wallColor: wallColor,
                                             selectedItem: selectedItem,
                                             numbers: markNumbers,
                                             extraOccupied: labelRects,
                                             words: isPDF || badgeR >= 9,
                                             canvas: CGRect(origin: .zero, size: size))
        }
        // длины стен — внутрь помещения; при перекрытии со значком/пачкой сдвигаются вдоль стены;
        // в PDF короткие (и не помещающиеся) выносятся в сторону с выносной линией
        // «Строится»: имя комнаты важнее размеров — ставим первым, размеры его обходят (тест Т8-А п. 53)
        if showLabels {
            for r in all where r.isPlanSource && r.floor.count > 2 {
                drawPlanLabel(ctx: &ctx, room: r, frame: frame, minSide: minSide, occupied: &avoidForLengths)
            }
        }
        // снятые комнаты: имя целиком внутри своей комнаты, в тесной — короче (0.7.4: «Прихожая-коридор» ложилась
        // на санузел). На тёмной мини-карте камеры и в миниатюрах — как раньше.
        let fitNames = showLabels && !dark && (isPDF || minSide >= 170)
        if fitNames {
            var busy = avoidForLengths.filter { !labelRects.contains($0) } + furnLabels
            for r in all where !r.isPlanSource && r.floor.count > 2 && r.id != live?.id {
                drawPlanLabel(ctx: &ctx, room: r, frame: frame, minSide: minSide, occupied: &busy)
            }
            avoidForLengths = busy
        }
        if showLengths {
            // размер не пишем поверх полотна и дуги двери
            for r in all where r.isPlanSource {
                for o in r.openings where o.kind == .door && (o.swing ?? 0) > 0 {
                    guard let w = r.walls.first(where: { $0.id == o.parent }) else { continue }
                    let n = r.inward(of: w) * CGFloat(o.width)
                    let q = [o.a, o.b, o.a + n, o.b + n].map(P)
                    avoidForLengths.append(q.dropFirst().reduce(CGRect(origin: q[0], size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }.insetBy(dx: 2, dy: 2))
                }
            }
            _ = drawLengths(ctx: &ctx, all: all, frame: frame, size: size, avoidRects: avoidForLengths)
        }
        // названия и площади
        if showLabels {
            for r in all where (!r.walls.isEmpty || r.floor.count > 2) && !r.isPlanSource
                && !(fitNames && r.floor.count > 2 && r.id != live?.id) {
                let p = P(r.center)
                let area = r.area > 0 ? String(format: "%.1f м²", r.area).replacingOccurrences(of: ".", with: ",") : ""
                ctx.draw(Text(r.name).font(.system(size: 11, weight: .bold))
                            .foregroundColor(dark ? .white : Color(white: 0.3)),
                         at: CGPoint(x: p.x, y: p.y - 7))
                if !area.isEmpty {
                    ctx.draw(Text(area).font(.system(size: 10))
                                .foregroundColor(dark ? .white.opacity(0.8) : .secondary),
                             at: CGPoint(x: p.x, y: p.y + 7))
                }
                if !r.heightText.isEmpty && (showLengths || zoom > 1) {
                    ctx.draw(Text(r.heightText).font(.system(size: 10))
                                .foregroundColor(dark ? .white.opacity(0.8) : .secondary),
                             at: CGPoint(x: p.x, y: p.y + 20))
                }
            }
        }
        // вы здесь
        if let d = device {
            let p = P(d.position)
            let h = d.heading.rotated(angle).rotated(rotation)
            var cone = Path()
            cone.move(to: p)
            let l: CGFloat = 22
            let left = CGPoint(x: h.x * 0.94 - h.y * 0.34, y: h.x * 0.34 + h.y * 0.94)
            let right = CGPoint(x: h.x * 0.94 + h.y * 0.34, y: -h.x * 0.34 + h.y * 0.94)
            cone.addLine(to: CGPoint(x: p.x + left.x * l, y: p.y + left.y * l))
            cone.addLine(to: CGPoint(x: p.x + right.x * l, y: p.y + right.y * l))
            cone.closeSubpath()
            ctx.fill(cone, with: .color(Color.blue.opacity(0.35)))
            let dot = Path(ellipseIn: CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10))
            ctx.fill(dot, with: .color(.blue))
            ctx.stroke(dot, with: .color(.white), lineWidth: 2)
        }
    }

    /// Проём «Строится»: на всю толщину стены; у двери полотно и дуга, куда она открывается (тест Т8-А пп. 42, 53).
    private func drawPlanOpening(ctx: inout GraphicsContext, _ o: PlanRoom.Opening, room r: PlanRoom, all: [PlanRoom],
                                 frame: PlanFrame, wall lw: CGFloat, selected: Bool) {
        guard let w = r.walls.first(where: { $0.id == o.parent }) else { return }
        let n = r.inward(of: w), t = CGFloat(PlanShared.gap(w, of: r, in: all) ?? (r.isSummer ? 0.1 : 0.2))
        func P(_ p: CGPoint) -> CGPoint { frame.P(p) }
        func line(_ a: CGPoint, _ b: CGPoint) -> Path { Path { $0.move(to: P(a)); $0.addLine(to: P(b)) } }
        let a2 = o.a - n * t, b2 = o.b - n * t, color = OpeningPalette.color(o.kind, dark: dark), paper: Color = dark ? .black : .white
        // линия контура у стены толще нуля — проём перекрывает и её
        let over = lw / 2 / max(frame.k, 0.001) + 0.005
        let band = Path { p in
            p.move(to: P(o.a + n * over)); p.addLine(to: P(o.b + n * over))
            p.addLine(to: P(b2 - n * over)); p.addLine(to: P(a2 - n * over)); p.closeSubpath()
        }
        if selected { ctx.stroke(band, with: .color(Color(red: 0.95, green: 0.62, blue: 0.20).opacity(0.6)), lineWidth: 8) }
        ctx.fill(band, with: .color(paper))
        switch o.kind {
        case .window:
            for f in [CGFloat(0), 0.5, 1] { ctx.stroke(line(o.a - n * (t * f), o.b - n * (t * f)), with: .color(color), lineWidth: f == 0.5 ? 1 : 1.4) }
        case .opening:
            for f in [CGFloat(0), 1] { ctx.stroke(line(o.a - n * (t * f), o.b - n * (t * f)), with: .color(color), style: StrokeStyle(lineWidth: 1, dash: [3, 2])) }
        case .door:
            guard let s = o.swing else {
                ctx.stroke(line(o.a - n * (t / 2), o.b - n * (t / 2)), with: .color(color), lineWidth: 2.5)
                return
            }
            // дверь между комнатами записана в обеих — дугу рисует та, куда она открывается
            if s < 0 && o.pairId != nil { return }
            let dir = s > 0 ? n : n * -1, p = s > 0 ? o.a : a2, q = s > 0 ? o.b : b2, width = CGFloat(o.width)
            func leaf(_ h: CGPoint, _ far: CGPoint, _ len: CGFloat) {
                let u = (far - h) * (1 / max((far - h).length, 0.0001))
                let arc = Path { path in
                    for i in 0...14 {
                        let f = Double(i) / 28 * Double.pi
                        let c = h + dir * (len * CGFloat(cos(f))) + u * (len * CGFloat(sin(f)))
                        if i == 0 { path.move(to: P(c)) } else { path.addLine(to: P(c)) }
                    }
                }
                ctx.stroke(arc, with: .color(color.opacity(0.7)), lineWidth: 0.8)
                ctx.stroke(line(h, h + dir * len), with: .color(color), lineWidth: 2)
            }
            if o.width >= 1.1 {
                let m = (p + q) * 0.5
                leaf(p, m, width / 2)
                leaf(q, m, width / 2)
            } else if o.hingeAtB { leaf(q, p, width) } else { leaf(p, q, width) }
        }
    }

    /// Подпись комнаты с плана застройщика (тест Т8-А п. 53, Т8-Б п. 23): имя и площадь — целиком внутри своей
    /// комнаты, в самом просторном месте; тесно — короткое имя, затем только площадь. Имя важнее размеров стен:
    /// место выбирает первым. «потолок 2,70 · по умолч.» — один раз внизу экрана и в подзаголовке PDF.
    private func drawPlanLabel(ctx: inout GraphicsContext, room r: PlanRoom, frame: PlanFrame,
                               minSide: CGFloat, occupied: inout [CGRect]) {
        let pts = r.floor.map { frame.P($0) }
        guard let minX = pts.map(\.x).min(), let maxX = pts.map(\.x).max(),
              let minY = pts.map(\.y).min(), let maxY = pts.map(\.y).max() else { return }
        // середина комнаты; у Г-образной она снаружи или у стены — тогда самая просторная точка
        let wide = TraceGeometry.roomiest(pts), mid = DevPlanOCR.centroid(pts)
        let home = DevPlanOCR.pointInPolygon(mid, pts) && TraceGeometry.depth(mid, pts) >= 0.8 * TraceGeometry.depth(wide, pts) ? mid : wide
        var spots = [home]
        for i in 1..<10 { for j in 1..<10 { spots.append(CGPoint(x: minX + (maxX - minX) * CGFloat(i) / 10, y: minY + (maxY - minY) * CGFloat(j) / 10)) } }
        spots.sort { TraceGeometry.dist($0, home) < TraceGeometry.dist($1, home) }
        let area: String? = r.labelArea > 0 ? String(format: "%.1f м²", r.labelArea).replacingOccurrences(of: ".", with: ",") : nil
        let nameColor: Color = dark ? .white : Color(white: 0.3)
        let areaColor: Color = dark ? .white.opacity(0.8) : .secondary
        let height: String? = !r.isPlanSource && !r.heightText.isEmpty && (showLengths || zoom > 1) ? r.heightText : nil
        var variants: [(name: String?, area: String?)] = []
        // миниатюра в списке объектов — только площади
        if isPDF || minSide >= 170 { for n in PlanShared.abbreviations(r.name) { variants.append((n, area)) } }
        if area != nil { variants.append((nil, area)) }
        // высота — третьей строкой и только вместе с полным именем
        // у снятых комнат по краям стоят размеры стен: сначала ищем подпись, которая оставит им место
        let edgeGap: CGFloat = !r.isPlanSource && showLengths ? 40 : 0
        var lines: [(name: String?, area: String?, height: String?, gap: CGFloat)] = []
        if let height, let v = variants.first { lines.append((v.name, v.area, height, edgeGap)) }
        // ради размеров имя не режем до «Сану.»: такой обрубок — только когда иначе не влезает
        for (i, v) in variants.enumerated() where edgeGap == 0 || (v.name != nil && (i == 0 || v.name!.count > 6)) { lines.append((v.name, v.area, nil, edgeGap)) }
        if edgeGap > 0 { for v in variants { lines.append((v.name, v.area, nil, 0)) } }
        for (name, area, height, gap) in lines {
            let nameT = name.map { ctx.resolve(Text($0).font(.system(size: 11, weight: .bold)).foregroundColor(nameColor)) }
            let heightT = height.map { ctx.resolve(Text($0).font(.system(size: 10)).foregroundColor(areaColor)) }
            let areaT = area.map { ctx.resolve(Text($0).font(.system(size: 10)).foregroundColor(areaColor)) }
            let big = CGSize(width: 2000, height: 100)
            let w = max(nameT?.measure(in: big).width ?? 0, areaT?.measure(in: big).width ?? 0, heightT?.measure(in: big).width ?? 0) + 4
            let top: CGFloat = (nameT != nil ? 14 : 0) + (areaT != nil ? 13 : 0), h = top + (heightT != nil ? 13 : 0)
            guard w <= maxX - minX - gap, h <= maxY - minY - gap else { continue }
            for c in spots {
                let rect = CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h)
                let edge = [rect.minX, rect.midX, rect.maxX].flatMap { x in [CGPoint(x: x, y: rect.minY), CGPoint(x: x, y: rect.maxY)] }
                guard edge.allSatisfy({ DevPlanOCR.pointInPolygon($0, pts) }), !occupied.contains(where: { $0.intersects(rect) }) else { continue }
                occupied.append(rect)
                if let nameT { ctx.draw(nameT, at: CGPoint(x: rect.midX, y: rect.minY + 7)) }
                if let areaT { ctx.draw(areaT, at: CGPoint(x: rect.midX, y: rect.minY + top - 6.5)) }
                if let heightT { ctx.draw(heightT, at: CGPoint(x: rect.midX, y: rect.maxY - 6.5)) }
                return
            }
        }
    }

    /// Подписи длин стен. В обычном режиме при перекрытии со значком/пачкой подпись сдвигается вдоль стены.
    /// В PDF (`calloutShortWalls`) короткие или не помещающиеся подписи выносятся в сторону с выносной линией.
    /// Возвращает прямоугольники подписей — названия комнат на них не садятся.
    @discardableResult
    private func drawLengths(ctx: inout GraphicsContext, all: [PlanRoom], frame: PlanFrame,
                             size: CGSize, avoidRects: [CGRect]) -> [CGRect] {
        func P(_ p: CGPoint) -> CGPoint { frame.P(p) }
        // у общей стены двух комнат одинаковый размер пишем один раз (тест Т6, п. 24)
        let skipWalls = PlanShared.duplicateWallLabels(all)
        func labelColor(_ id: UUID, isPlan: Bool) -> Color {
            issueWalls.contains(id) ? Color.orange
                : measuredWalls.contains(id) ? Color(red: 0.1, green: 0.55, blue: 0.2)
                : dark ? .white
                : isPlan ? Color(red: 0.43, green: 0.43, blue: 0.45)
                : Color(red: 0.75, green: 0.22, blue: 0.17)
        }

        /// Кандидаты сдвига вдоль стены: 0, +10, -10, +20, -20… пока подпись остаётся в пределах стены.
        func alongShifts(wallPx: CGFloat, labelW: CGFloat) -> [CGFloat] {
            let maxShift = max((wallPx - labelW) / 2 - 4, 0)
            var out: [CGFloat] = [0]
            var d: CGFloat = 10
            while d <= maxShift {
                out.append(d)
                out.append(-d)
                d += 10
            }
            return out
        }

        if !calloutShortWalls {
            var placed: [CGRect] = []
            for r in all {
                for s in r.walls where !skipWalls.contains(s.id) && !Self.tiny(s, r) {
                    let len = (s.b - s.a).length
                    let label = units.format(meters: Double(len))
                    let lw = CGFloat(label.count) * 6.5 + 6
                    let lh: CGFloat = 13
                    let pa = P(s.a), pb = P(s.b)
                    let wallVec = pb - pa
                    let wallPx = wallVec.length
                    guard wallPx > lw else { continue }
                    let tDir = wallVec * (1 / max(wallPx, 0.001))
                    let mid = (s.a + s.b) * 0.5
                    let inw = r.inward(of: s)
                    let pm = P(mid), pc = P(mid + inw * 0.01)
                    let dir = pc - pm
                    let dn = max(dir.length, 0.001)
                    let inDir = dir * (1 / dn)
                    var deg = atan2(Double(wallVec.y), Double(wallVec.x))
                    if deg > .pi / 2 { deg -= .pi }
                    if deg < -.pi / 2 { deg += .pi }
                    let vert = abs(sin(deg)) > 0.7
                    let rw = vert ? lh : lw
                    let rh = vert ? lw : lh

                    // внутрь комнаты со сдвигом вдоль стены; всё занято значками — снаружи стены (тест Т3, угол 1202)
                    var chosenAt = CGPoint(x: pm.x + inDir.x * 11, y: pm.y + inDir.y * 11)
                    var free = false
                    let bounds = CGRect(origin: .zero, size: size).insetBy(dx: 2, dy: 2)
                    // «Строится»: стена толстая — снаружи подпись встаёт за ней, а у общей стены только внутри
                    let outer: CGFloat? = !r.isPlanSource ? -11
                        : PlanShared.gap(s, of: r, in: all) == nil ? -(11 + (r.isSummer ? 0.1 : 0.2) * frame.k) : nil
                    search: for side in [CGFloat(11), outer].compactMap({ $0 }) {
                        for sh in alongShifts(wallPx: wallPx, labelW: lw) {
                            let at = CGPoint(x: pm.x + inDir.x * side + tDir.x * sh,
                                             y: pm.y + inDir.y * side + tDir.y * sh)
                            let rect = CGRect(x: at.x - rw / 2, y: at.y - rh / 2, width: rw, height: rh)
                            if bounds.contains(rect),
                               !(avoidRects + placed).contains(where: { $0.intersects(rect.insetBy(dx: -1.5, dy: -1.5)) }) {
                                chosenAt = at
                                free = true
                                break search
                            }
                        }
                    }
                    // «Строится»: места нет — размер не пишем поверх имени комнаты, он появится при приближении
                    // (снятые комнаты — тоже; замер рулеткой показываем всегда)
                    if !free && (r.isPlanSource || (showLabels && !dark && !measuredWalls.contains(s.id) && !issueWalls.contains(s.id) && s.id != selectedWall)) { continue }
                    placed.append(CGRect(x: chosenAt.x - rw / 2, y: chosenAt.y - rh / 2, width: rw, height: rh))
                    var c2 = ctx
                    c2.translateBy(x: chosenAt.x, y: chosenAt.y)
                    c2.rotate(by: .radians(deg))
                    c2.draw(Text(label)
                                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                .foregroundColor(labelColor(s.id, isPlan: r.isPlanSource)),
                            at: .zero)
                }
            }
            return placed
        }

        // Режим PDF: собираем занятые области (значки, пачки, слова-варианты, названия комнат, стены, полы)
        var placedRects: [CGRect] = avoidRects
        var screenWalls: [(CGPoint, CGPoint)] = []
        var screenFloors: [(room: UUID, poly: [CGPoint])] = []
        for r in all {
            if r.floor.count > 2 { screenFloors.append((r.id, r.floor.map(P))) }
            for s in r.walls { screenWalls.append((P(s.a), P(s.b))) }
        }

        struct ShortItem {
            let label: String
            let wallId: UUID
            let roomId: UUID
            let isPlan: Bool
            let pm: CGPoint
            let tDir: CGPoint
            let outDir: CGPoint
            let lw: CGFloat
            let lh: CGFloat
        }
        var shortWalls: [ShortItem] = []

        for r in all {
            for s in r.walls where !skipWalls.contains(s.id) && !Self.tiny(s, r) {
                let len = (s.b - s.a).length
                let label = units.format(meters: Double(len))
                let lw = CGFloat(label.count) * 6.5 + 6
                let lh: CGFloat = 13
                let pa = P(s.a), pb = P(s.b)
                let wallVec = pb - pa
                let wallPx = wallVec.length
                let tDir = wallPx > 0.001 ? wallVec * (1 / wallPx) : CGPoint(x: 1, y: 0)
                let mid = (s.a + s.b) * 0.5
                let inw = r.inward(of: s)
                let pm = P(mid), pc = P(mid + inw * 0.01)
                let dir = pc - pm
                let dn = max(dir.length, 0.001)
                let inDir = dir * (1 / dn)
                let outDir = inDir * -1

                var deg = atan2(Double(wallVec.y), Double(wallVec.x))
                if deg > .pi / 2 { deg -= .pi }
                if deg < -.pi / 2 { deg += .pi }
                let vert = abs(sin(deg)) > 0.7
                let rw = vert ? lh : lw
                let rh = vert ? lw : lh

                var placed = false
                if wallPx > lw + 4 {
                    for sh in alongShifts(wallPx: wallPx, labelW: lw) {
                        let at = CGPoint(x: pm.x + inDir.x * 11 + tDir.x * sh,
                                         y: pm.y + inDir.y * 11 + tDir.y * sh)
                        let rect = CGRect(x: at.x - rw / 2, y: at.y - rh / 2, width: rw, height: rh)
                        let hitLabel = placedRects.contains { $0.intersects(rect.insetBy(dx: -1.5, dy: -1.5)) }
                        let hitWall = screenWalls.contains { Self.segIntersectsRect($0.0, $0.1, rect.insetBy(dx: -1, dy: -1)) }
                        if !hitLabel && !hitWall {
                            placedRects.append(rect)
                            var c2 = ctx
                            c2.translateBy(x: at.x, y: at.y)
                            c2.rotate(by: .radians(deg))
                            c2.draw(Text(label)
                                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                        .foregroundColor(labelColor(s.id, isPlan: r.isPlanSource)),
                                    at: .zero)
                            placed = true
                            break
                        }
                    }
                }
                if !placed && len >= 0.05 {
                    shortWalls.append(ShortItem(label: label, wallId: s.id, roomId: r.id, isPlan: r.isPlanSource, pm: pm,
                                                tDir: tDir, outDir: outDir, lw: lw, lh: lh))
                }
            }
        }

        // Выносные подписи для коротких (и не поместившихся) стен: сначала пробуем наружу, затем внутрь
        for item in shortWalls {
            var bestScore = CGFloat.greatestFiniteMagnitude
            var bestCenter = item.pm
            var bestRect = CGRect.zero
            let dirs: [(CGPoint, [CGFloat], CGFloat)] = [
                (item.outDir, [20, 32, 46], 0),
                (item.outDir * -1, [18, 30, 42], 60),
            ]
            let shifts: [CGFloat] = [0, 18, -18, 34, -34]
            for (dVec, dists, sidePenalty) in dirs {
                for dist in dists {
                    for sh in shifts {
                        let cx = item.pm.x + dVec.x * dist + item.tDir.x * sh
                        let cy = item.pm.y + dVec.y * dist + item.tDir.y * sh
                        let rect = CGRect(x: cx - item.lw / 2, y: cy - item.lh / 2, width: item.lw, height: item.lh)
                        var score = 0.5 * hypot(cx - item.pm.x, cy - item.pm.y) + sidePenalty
                        if rect.minX < 4 || rect.maxX > size.width - 4 || rect.minY < 4 || rect.maxY > size.height - 4 {
                            score += 10_000
                        }
                        let rPad = rect.insetBy(dx: -2, dy: -2)
                        for pr in placedRects where rPad.intersects(pr) { score += 1000 }
                        let rWall = rect.insetBy(dx: -1.5, dy: -1.5)
                        for w in screenWalls where Self.segIntersectsRect(w.0, w.1, rWall) { score += 500 }
                        let pt = CGPoint(x: cx, y: cy)
                        // в чужой комнате размер читается как её собственный (ревью 0.7.4, п. 12: 3811 прихожей в санузле)
                        if let f = screenFloors.first(where: { Self.pointInPoly(pt, $0.poly) }) { score += f.room == item.roomId ? 120 : 1000 }
                        if score < bestScore {
                            bestScore = score
                            bestCenter = pt
                            bestRect = rect
                        }
                    }
                }
            }
            // «Строится»: свободного места нет — лучше без этого размера, чем поверх имени комнаты
            if item.isPlan && bestScore >= 1000 { continue }
            placedRects.append(bestRect)
            // Выносная линия от середины короткой стены до ближайшего края подписи
            let anchor = CGPoint(x: min(max(item.pm.x, bestRect.minX), bestRect.maxX),
                                 y: min(max(item.pm.y, bestRect.minY), bestRect.maxY))
            var leader = Path()
            leader.move(to: item.pm)
            leader.addLine(to: anchor)
            ctx.stroke(leader, with: .color(Color.gray.opacity(0.65)), lineWidth: 0.7)
            let dot = Path(ellipseIn: CGRect(x: item.pm.x - 1.5, y: item.pm.y - 1.5, width: 3, height: 3))
            ctx.fill(dot, with: .color(Color.gray.opacity(0.8)))
            let bg = Path(roundedRect: bestRect.insetBy(dx: -1, dy: -0.5), cornerRadius: 2)
            ctx.fill(bg, with: .color(Color.white.opacity(0.88)))
            ctx.draw(Text(item.label)
                        .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                        .foregroundColor(labelColor(item.wallId, isPlan: item.isPlan)),
                     at: bestCenter)
        }
        return placedRects
    }

    /// Простенок короче 25 см с картинки застройщика: точности на него нет, а план загромождает.
    private static func tiny(_ s: PlanRoom.Seg, _ r: PlanRoom) -> Bool { r.isPlanSource && s.length < 0.25 }

    /// Пересечение отрезка с прямоугольником (Liang-Barsky).
    private static func segIntersectsRect(_ a: CGPoint, _ b: CGPoint, _ r: CGRect) -> Bool {
        let dx = b.x - a.x, dy = b.y - a.y
        var t0: CGFloat = 0, t1: CGFloat = 1
        let checks: [(CGFloat, CGFloat)] = [
            (-dx, a.x - r.minX), (dx, r.maxX - a.x),
            (-dy, a.y - r.minY), (dy, r.maxY - a.y),
        ]
        for (p, q) in checks {
            if abs(p) < 1e-6 {
                if q < 0 { return false }
            } else {
                let t = q / p
                if p < 0 {
                    if t > t1 { return false }
                    if t > t0 { t0 = t }
                } else {
                    if t < t0 { return false }
                    if t < t1 { t1 = t }
                }
            }
        }
        return t0 <= t1
    }

    private static func pointInPoly(_ q: CGPoint, _ poly: [CGPoint]) -> Bool {
        guard poly.count > 2 else { return false }
        var inside = false
        var j = poly.count - 1
        for i in poly.indices {
            let a = poly[i], b = poly[j]
            if (a.y > q.y) != (b.y > q.y),
               q.x < (b.x - a.x) * (q.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            j = i
        }
        return inside
    }
}
