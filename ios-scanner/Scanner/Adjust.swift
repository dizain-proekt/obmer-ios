import Foundation
import CoreGraphics

/// Расчёт по замерам: скан + рулетка → точный план.
///
/// 1. Масштаб. Ошибка LiDAR в основном одинаковая по всей квартире (скан чуть растянут или сжат).
///    Замеры длинных стен (от 2,5 м) дают поправку масштаба для всего скана — так уточняются
///    и стены, которые не мерили. Пользователь ничего отдельно не делает.
/// 2. Контур каждого помещения. Направления стен берём из скана, длины — из замеров (точность ±2 мм)
///    и скана (±3 см). Метод наименьших квадратов с условием «контур замкнут»:
///    min Σ wᵢ(Lᵢ − mᵢ)²  при  Σ Lᵢ·dᵢ = 0. Решение в явном виде (система 2×2).
///    Неизмеренные стены забирают на себя невязку, измеренные почти не меняются.
/// 3. Проверки: опечатка (замер отличается от скана больше 5 %), замер не сходится с другими.
///
/// Тот же расчёт должен быть в программе на компьютере (desktop/dp) — считаем одинаково.
struct Adjusted {
    var rooms: [PlanRoom]
    /// Поправка масштаба скана (1 — без поправки) и сколько стен её дали.
    var scale: Double = 1
    var scaleWalls = 0
    /// Замечания к замерам: id замера → текст.
    var issues: [UUID: String] = [:]

    var summary: String? {
        guard scaleWalls > 0 else { return nil }
        let pct = (scale - 1) * 100
        let sign = pct >= 0 ? "+" : "−"
        let walls = scaleWalls == 1 ? "1 стене" : "\(scaleWalls) стенам"
        return "Масштаб скана уточнён по \(walls): \(sign)\(String(format: "%.1f", abs(pct)).replacingOccurrences(of: ".", with: ",")) %. Точность неизмеренных стен ≈ 1–2 см."
    }
}

enum Adjust {
    static let sigmaScan = 0.03      // м, стена по скану
    static let sigmaTape = 0.002     // м, рулетка / дальномер
    static let minScaleWall = 2.5    // м, по более коротким стенам масштаб не считаем

    static func apply(_ input: [PlanRoom], _ ms: [Measurement]) -> Adjusted {
        var out = Adjusted(rooms: input)
        guard !ms.isEmpty else { return out }

        // --- длины стен по скану
        var scanLen: [UUID: Double] = [:]
        for r in input { for w in r.walls { scanLen[w.id] = w.length } }
        let wallMs = ms.filter { $0.kind == .wall && $0.targetId != nil && scanLen[$0.targetId!] != nil }

        // --- проверка на опечатку
        var typo = Set<UUID>()
        // Скан ошибается на 2–6 см, поэтому у коротких стен процент большой, а разница — нет.
        // Опечатка — только если разница больше 5 % И больше 6 см.
        for m in wallMs {
            let scan = scanLen[m.targetId!]!
            let diff = abs(m.meters - scan)
            if diff > max(0.05 * scan, 0.06) {
                typo.insert(m.id)
                out.issues[m.id] = "Отличается от скана на \(Int((diff * 1000).rounded())) мм (скан \(Int((scan * 1000).rounded()))). Опечатка?\(swapHint(m.mm))"
            }
        }
        // Проёмы и потолок: разница больше 10 % и больше 10 см.
        var scanOpen: [UUID: PlanRoom.Opening] = [:]
        for r in input { for o in r.openings { scanOpen[o.id] = o } }
        for m in ms {
            var scan: Double?
            switch m.kind {
            case .openingWidth: scan = m.targetId.flatMap { scanOpen[$0]?.width }
            case .openingHeight: scan = m.targetId.flatMap { scanOpen[$0]?.height }
            case .ceiling: scan = input.first { $0.id == m.roomId }?.height
            default: break
            }
            guard let scan, scan > 0 else { continue }
            let diff = abs(m.meters - scan)
            if diff > max(0.10 * scan, 0.10) {
                out.issues[m.id] = "Сильно отличается от скана (\(Int((scan * 1000).rounded()))). Проверьте: может быть, измерено не то?"
            }
        }

        // --- масштаб по длинным стенам (взвешенно по длине)
        let scaleMs = wallMs.filter { !typo.contains($0.id) && scanLen[$0.targetId!]! >= minScaleWall }
        var scale = 1.0
        if !scaleMs.isEmpty {
            var sw = 0.0, s = 0.0
            for m in scaleMs {
                let L = scanLen[m.targetId!]!
                s += m.meters / L * L
                sw += L
            }
            let candidate = s / sw
            if abs(candidate - 1) <= 0.04 {
                scale = candidate
                out.scale = scale
                out.scaleWalls = scaleMs.count
                if scaleMs.count >= 2 {
                    for m in scaleMs {
                        let L = scanLen[m.targetId!]!
                        let diff = m.meters - L * scale
                        if abs(diff) / L > 0.005 {
                            out.issues[m.id] = "Не сходится с другими замерами на \(Int(abs(diff) * 1000)) мм — перемерьте"
                        }
                    }
                }
            }
        }

        // --- каждое помещение: масштаб, контур, высоты, проёмы
        out.rooms = input.map { room in
            adjustRoom(room, scale: scale, ms: ms.filter { $0.roomId == room.id }, issues: &out.issues)
        }
        return out
    }

    private static func swapHint(_ mm: Int) -> String {
        let d = String(mm)
        guard d.count == 4 else { return "" }
        let c = Array(d)
        let swapped = String([c[0], c[2], c[1], c[3]])
        return swapped != d ? " Может быть, \(swapped)?" : ""
    }

    private static func adjustRoom(_ room: PlanRoom, scale s: Double, ms: [Measurement],
                                   issues: inout [UUID: String]) -> PlanRoom {
        var r = room
        let k = CGFloat(s)
        // 1) масштаб всего помещения относительно начала координат квартиры
        func sc(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * k, y: p.y * k) }
        r.walls = r.walls.map { var w = $0; w.a = sc(w.a); w.b = sc(w.b); w.height *= s; return w }
        r.openings = r.openings.map {
            var o = $0; o.a = sc(o.a); o.b = sc(o.b); o.height *= s; o.bottom *= s; return o
        }
        r.removedOpenings = r.removedOpenings.map {
            var o = $0; o.a = sc(o.a); o.b = sc(o.b); o.height *= s; o.bottom *= s; return o
        }
        r.floor = r.floor.map(sc)
        func scObj(_ o: PlanObject) -> PlanObject {
            var o = o
            o.center = sc(o.center); o.width *= s; o.depth *= s; o.height *= s; o.bottom *= s
            return o
        }
        r.objects = r.objects.map(scObj)
        r.removedObjects = r.removedObjects.map(scObj)
        r.height *= s
        let scaled = r

        // 2) контур: замкнутая цепочка стен
        var measured: [UUID: Double] = [:]
        for m in ms where m.kind == .wall { if let t = m.targetId { measured[t] = m.meters } }
        if let loop = orderLoop(r.walls) {
            var dirs: [CGPoint] = [], lens: [Double] = [], meas: [Int: Double] = [:]
            for (i, (j, rev)) in loop.enumerated() {
                let w = r.walls[j]
                let a = rev ? w.b : w.a, b = rev ? w.a : w.b
                let L = max(Double(hypot(b.x - a.x, b.y - a.y)), 0.001)
                dirs.append(CGPoint(x: (b.x - a.x) / CGFloat(L), y: (b.y - a.y) / CGFloat(L)))
                lens.append(L)
                if let m = measured[w.id] { meas[i] = m }
            }
            if let sol = solveClosure(lens: lens, dirs: dirs, meas: meas) {
                // опорная точка — начало первой стены; потом выравниваем по центру старого контура
                let (j0, rev0) = loop[0]
                var p = rev0 ? r.walls[j0].b : r.walls[j0].a
                var corners: [CGPoint] = []
                for (i, d) in dirs.enumerated() {
                    corners.append(p)
                    p = CGPoint(x: p.x + d.x * CGFloat(sol[i]), y: p.y + d.y * CGFloat(sol[i]))
                }
                let oldCorners = loop.map { j, rev in rev ? r.walls[j].b : r.walls[j].a }
                let shift = centroid(oldCorners) - centroid(corners)
                corners = corners.map { $0 + shift }
                // замер, который не удалось выдержать (все стены измерены и не сходятся)
                for (i, m) in meas where abs(sol[i] - m) > 0.005 {
                    let id = r.walls[loop[i].0].id
                    if let mid = ms.first(where: { $0.kind == .wall && $0.targetId == id })?.id, issues[mid] == nil {
                        issues[mid] = "Контур не сходится: стена получилась \(Int((sol[i] * 1000).rounded())). Проверьте замеры этой комнаты"
                    }
                }
                var newWalls = r.walls
                for (i, (j, rev)) in loop.enumerated() {
                    let a = corners[i], b = corners[(i + 1) % corners.count]
                    newWalls[j].a = rev ? b : a
                    newWalls[j].b = rev ? a : b
                }
                r.openings = r.openings.map { moveOpening($0, old: scaled.walls, new: newWalls) }
                r.removedOpenings = r.removedOpenings.map { moveOpening($0, old: scaled.walls, new: newWalls) }
                r.walls = newWalls
                r.floor = corners
                r.objects = r.objects.map { var o = $0; o.center = o.center + shift; return o }
                r.removedObjects = r.removedObjects.map { var o = $0; o.center = o.center + shift; return o }
            }
        } else {
            // контур не замкнут — просто ставим измеренную длину, центр стены на месте
            var newWalls = r.walls
            for i in newWalls.indices {
                guard let m = measured[newWalls[i].id] else { continue }
                let w = newWalls[i], c = (w.a + w.b) * 0.5
                let L = max(w.length, 0.001)
                let d = CGPoint(x: (w.b.x - w.a.x) / CGFloat(L), y: (w.b.y - w.a.y) / CGFloat(L))
                newWalls[i].a = c - d * CGFloat(m / 2)
                newWalls[i].b = c + d * CGFloat(m / 2)
                if let mid = ms.first(where: { $0.kind == .wall && $0.targetId == w.id })?.id, issues[mid] == nil {
                    issues[mid] = "Контур комнаты в скане не замкнут — соседние стены по этому замеру не пересчитаны"
                }
            }
            r.openings = r.openings.map { moveOpening($0, old: scaled.walls, new: newWalls) }
            r.walls = newWalls
        }

        // 3) высота потолка
        if let h = ms.last(where: { $0.kind == .ceiling })?.meters {
            r.height = h
            r.walls = r.walls.map { var w = $0; w.height = h; return w }
        }
        // 4) проёмы: ширина (центр на месте), высота, подоконник
        r.openings = r.openings.map { o in
            var o = o
            if let wdt = ms.last(where: { $0.kind == .openingWidth && $0.targetId == o.id })?.meters {
                let c = (o.a + o.b) * 0.5
                let L = max(o.width, 0.001)
                let d = CGPoint(x: (o.b.x - o.a.x) / CGFloat(L), y: (o.b.y - o.a.y) / CGFloat(L))
                o.a = c - d * CGFloat(wdt / 2)
                o.b = c + d * CGFloat(wdt / 2)
            }
            if let h = ms.last(where: { $0.kind == .openingHeight && $0.targetId == o.id })?.meters { o.height = h }
            if let b = ms.last(where: { $0.kind == .sill && $0.targetId == o.id })?.meters { o.bottom = b }
            if let d = ms.last(where: { $0.kind == .reveal && $0.targetId == o.id })?.meters { o.reveal = d }
            return o
        }
        // 5) положение проёма: от левого угла и/или до правого угла
        let roomNow = r
        // замеры «от угла до проёма», введённые до 0.6: на стене, где левый и правый угол поменялись местами
        // (Г- и П-образные комнаты), размер теперь отсчитывается от другого угла — просим проверить
        for m in ms where (m.kind == .openingLeft || m.kind == .openingRight) && m.frame == nil {
            guard issues[m.id] == nil,
                  let o = roomNow.openings.first(where: { $0.id == m.targetId }), let pid = o.parent,
                  let wall = roomNow.walls.first(where: { $0.id == pid }), roomNow.sidesChanged(wall) else { continue }
            issues[m.id] = "В 0.6 исправлены левый и правый угол этой стены — проверьте размер от угла до проёма"
        }
        r.openings = r.openings.map { o in
            let left = ms.last(where: { $0.kind == .openingLeft && $0.targetId == o.id })?.meters
            let right = ms.last(where: { $0.kind == .openingRight && $0.targetId == o.id })?.meters
            guard left != nil || right != nil, let pid = o.parent,
                  let wall = roomNow.walls.first(where: { $0.id == pid }) else { return o }
            let f = roomNow.viewFrame(of: wall)
            let widthMeasured = ms.contains { $0.kind == .openingWidth && $0.targetId == o.id }
            var w = o.width
            var start: Double
            switch (left, right) {
            case let (l?, rr?):
                if widthMeasured { start = (l + (f.length - rr - w)) / 2 } else { start = l; w = max(f.length - l - rr, 0.1) }
            case let (l?, nil): start = l
            case let (nil, rr?): start = f.length - rr - w
            default: return o
            }
            var o = o
            o.a = f.origin + f.u * CGFloat(start)
            o.b = f.origin + f.u * CGFloat(start + w)
            return o
        }
        // 6) метки инженерии едут вместе со своей стеной: та же доля длины стены, что в скане
        //    (как проёмы), высота и отступ — с поправкой масштаба; размеры рулеткой — как введены
        let solved = r
        r.marks = solved.marks.map { PlanMarks.resolve($0.mark, in: solved, rawLength: $0.rawWallLength, scale: s) }
        return r
    }

    /// Проём переезжает вместе со своей стеной: та же доля длины от начала стены.
    private static func moveOpening(_ o: PlanRoom.Opening, old: [PlanRoom.Seg], new: [PlanRoom.Seg]) -> PlanRoom.Opening {
        guard let pid = o.parent, let i = old.firstIndex(where: { $0.id == pid }), i < new.count else { return o }
        let ow = old[i], nw = new[i]
        let L = max(ow.length, 0.001)
        let u = CGPoint(x: (ow.b.x - ow.a.x) / CGFloat(L), y: (ow.b.y - ow.a.y) / CGFloat(L))
        let c = (o.a + o.b) * 0.5
        let t = Double((c.x - ow.a.x) * u.x + (c.y - ow.a.y) * u.y) / L
        let nc = nw.a + (nw.b - nw.a) * CGFloat(t)
        let nL = max(nw.length, 0.001)
        let nu = CGPoint(x: (nw.b.x - nw.a.x) / CGFloat(nL), y: (nw.b.y - nw.a.y) / CGFloat(nL))
        var r = o
        let half = CGFloat(o.width / 2)
        r.a = nc - nu * half
        r.b = nc + nu * half
        return r
    }

    /// Стены → замкнутая цепочка [(индекс, развернуть)], концы сходятся в пределах tol.
    /// Скан иногда добавляет лишнюю короткую стенку (обрывок у угла или окна, оба конца ни к чему
    /// не примыкают). Она рвёт контур — такие обрывки короче 30 см в цепочку не берём.
    static func orderLoop(_ walls: [PlanRoom.Seg], tol: CGFloat = 0.25) -> [(Int, Bool)]? {
        if let loop = chain(walls, Array(walls.indices), tol: tol) { return loop }
        func near(_ p: CGPoint, _ i: Int) -> Bool {
            walls.indices.contains { j in
                j != i && (hypot(p.x - walls[j].a.x, p.y - walls[j].a.y) <= tol || hypot(p.x - walls[j].b.x, p.y - walls[j].b.y) <= tol)
            }
        }
        let keep = walls.indices.filter { i in !(walls[i].length < 0.3 && (!near(walls[i].a, i) || !near(walls[i].b, i))) }
        guard keep.count < walls.count else { return nil }
        return chain(walls, keep, tol: tol)
    }

    private static func chain(_ walls: [PlanRoom.Seg], _ ids: [Int], tol: CGFloat) -> [(Int, Bool)]? {
        guard ids.count >= 3 else { return nil }
        var used = Set<Int>([ids[0]])
        var loop: [(Int, Bool)] = [(ids[0], false)]
        var end = walls[ids[0]].b
        for _ in 1..<ids.count {
            var best: (CGFloat, Int, Bool)?
            for j in ids where !used.contains(j) {
                for rev in [false, true] {
                    let a = rev ? walls[j].b : walls[j].a
                    let d = hypot(a.x - end.x, a.y - end.y)
                    if best == nil || d < best!.0 { best = (d, j, rev) }
                }
            }
            guard let b = best, b.0 <= tol else { return nil }
            used.insert(b.1)
            loop.append((b.1, b.2))
            end = b.2 ? walls[b.1].a : walls[b.1].b
        }
        guard hypot(end.x - walls[ids[0]].a.x, end.y - walls[ids[0]].a.y) <= tol else { return nil }
        return loop
    }

    /// min Σ w(L−m)²  при  Σ L·d = 0.  m — замер (вес 1/σ²рулетки) или скан (1/σ²скана).
    static func solveClosure(lens: [Double], dirs: [CGPoint], meas: [Int: Double]) -> [Double]? {
        let m = lens.indices.map { meas[$0] ?? lens[$0] }
        let w = lens.indices.map { meas[$0] != nil ? 1 / (sigmaTape * sigmaTape) : 1 / (sigmaScan * sigmaScan) }
        var a11 = 0.0, a12 = 0.0, a22 = 0.0, b1 = 0.0, b2 = 0.0
        for i in lens.indices {
            let dx = Double(dirs[i].x), dy = Double(dirs[i].y)
            a11 += dx * dx / w[i]; a12 += dx * dy / w[i]; a22 += dy * dy / w[i]
            b1 += m[i] * dx; b2 += m[i] * dy
        }
        let det = a11 * a22 - a12 * a12
        guard abs(det) > 1e-12 else { return nil }
        let l1 = (b1 * a22 - b2 * a12) / det
        let l2 = (a11 * b2 - a12 * b1) / det
        let sol = lens.indices.map { m[$0] - (Double(dirs[$0].x) * l1 + Double(dirs[$0].y) * l2) / w[$0] }
        return sol.allSatisfy({ $0 > 0 }) ? sol : nil
    }

    private static func centroid(_ p: [CGPoint]) -> CGPoint {
        guard !p.isEmpty else { return .zero }
        return CGPoint(x: p.map(\.x).reduce(0, +) / CGFloat(p.count), y: p.map(\.y).reduce(0, +) / CGFloat(p.count))
    }
}
