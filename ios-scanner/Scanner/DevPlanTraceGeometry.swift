import CoreGraphics
import Foundation

// MARK: - Геометрия правки комнаты (0.7.4, макет «три режима» §6)

/// Контур комнаты со стенами и проёмами — всё, что меняет правка. Чистые функции, проверяются юнит-тестами.
struct RoomShape: Equatable {
    var corners: [CGPoint]
    /// id стены i (от угла i к углу i + 1): метки и проёмы держатся за него.
    var wallIds: [UUID]
    var openings: [TracedOpening] = []

    init(corners: [CGPoint], wallIds: [UUID]? = nil, openings: [TracedOpening] = []) {
        self.corners = corners
        var ids = wallIds ?? []
        while ids.count < corners.count { ids.append(UUID()) }
        self.wallIds = Array(ids.prefix(corners.count))
        self.openings = openings
    }

    var count: Int { corners.count }
    func next(_ i: Int) -> Int { (i + 1) % count }
    func prev(_ i: Int) -> Int { (i + count - 1) % count }
    func wall(_ i: Int) -> (a: CGPoint, b: CGPoint) { (corners[i], corners[next(i)]) }
    func length(_ i: Int) -> Double { TraceGeometry.dist(corners[i], corners[next(i)]) }
    var areaPx: Double { DevPlanMask.polygonAreaPx(corners) }
}

enum TraceGeometry {
    static func dist(_ a: CGPoint, _ b: CGPoint) -> Double { Double(hypot(b.x - a.x, b.y - a.y)) }

    static func unit(_ a: CGPoint, _ b: CGPoint) -> CGVector {
        let l = max(hypot(b.x - a.x, b.y - a.y), 1e-9)
        return CGVector(dx: (b.x - a.x) / l, dy: (b.y - a.y) / l)
    }

    /// Нормаль стены (поворот направления на +90°).
    static func normal(_ u: CGVector) -> CGVector { CGVector(dx: -u.dy, dy: u.dx) }

    static func dot(_ a: CGVector, _ b: CGVector) -> Double { Double(a.dx * b.dx + a.dy * b.dy) }
    static func cross(_ a: CGVector, _ b: CGVector) -> Double { Double(a.dx * b.dy - a.dy * b.dx) }
    static func vec(_ a: CGPoint, _ b: CGPoint) -> CGVector { CGVector(dx: b.x - a.x, dy: b.y - a.y) }

    static func add(_ p: CGPoint, _ v: CGVector, _ k: Double) -> CGPoint {
        CGPoint(x: Double(p.x) + Double(v.dx) * k, y: Double(p.y) + Double(v.dy) * k)
    }

    static func nearest(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> (dist: Double, t: Double) {
        let dx = Double(b.x - a.x), dy = Double(b.y - a.y)
        let l2 = max(dx * dx + dy * dy, 1e-9)
        let t = min(max((Double(p.x - a.x) * dx + Double(p.y - a.y) * dy) / l2, 0), 1)
        return (hypot(Double(p.x) - Double(a.x) - dx * t, Double(p.y) - Double(a.y) - dy * t), t)
    }

    /// Расстояние от точки до контура (меньше нуля — точка снаружи).
    static func depth(_ p: CGPoint, _ poly: [CGPoint]) -> Double {
        var d = Double.infinity
        for i in poly.indices { d = min(d, nearest(p, poly[i], poly[(i + 1) % poly.count]).dist) }
        return DevPlanOCR.pointInPolygon(p, poly) ? d : -d
    }

    /// Нормаль стены внутрь комнаты.
    static func inward(_ c: [CGPoint], _ i: Int) -> CGVector {
        var s = 0.0
        for k in c.indices {
            let p = c[k], q = c[(k + 1) % c.count]
            s += Double(p.x * q.y - q.x * p.y)
        }
        let n = normal(unit(c[i], c[(i + 1) % c.count]))
        return s > 0 ? n : CGVector(dx: -n.dx, dy: -n.dy)
    }

    /// Самая просторная точка внутри контура — для подписи, когда цифры нет (макет §8.1).
    static func roomiest(_ poly: [CGPoint]) -> CGPoint {
        let xs = poly.map(\.x), ys = poly.map(\.y)
        guard let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max(), x1 > x0, y1 > y0 else { return poly.first ?? .zero }
        var best = DevPlanOCR.centroid(poly), bd = -Double.infinity
        var cell = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        for _ in 0..<3 {
            for i in 0...12 {
                for j in 0...12 {
                    let p = CGPoint(x: cell.minX + cell.width * CGFloat(i) / 12, y: cell.minY + cell.height * CGFloat(j) / 12)
                    let d = depth(p, poly)
                    if d > bd + 1e-6 { bd = d; best = p }
                }
            }
            cell = CGRect(x: best.x - cell.width / 10, y: best.y - cell.height / 10, width: cell.width / 5, height: cell.height / 5)
        }
        return best
    }

    // MARK: Стена целиком

    /// Стена едет только поперёк себя на d пикселей (вдоль нормали `normal(unit(a, b))`), соседние удлиняются,
    /// углы остаются прежними. Сосед на той же прямой (после «Сделать уступ») — между ними встаёт уступ.
    static func moveWall(_ s: RoomShape, _ i: Int, by dIn: Double, keep: Double = 2) -> RoomShape {
        let n = s.count
        guard n >= 3, i >= 0, i < n, abs(dIn) > 1e-9 else { return s }
        let j = s.next(i), a = s.corners[i], b = s.corners[j]
        let u = unit(a, b), nrm = normal(u)
        let p = s.corners[s.prev(i)], q = s.corners[s.next(j)]
        let up = unit(p, a), un = unit(b, q)
        let parP = abs(cross(up, u)) < 0.2, parN = abs(cross(un, u)) < 0.2
        // дальше конца соседней стены не двигаем: контур вывернулся бы
        var d = dIn
        if !parP {
            // |pa| + d / (n·up) ≥ keep
            let k = 1 / dot(nrm, up), l = dist(p, a)
            if l + d * k < keep { d = (keep - l) / k }
        }
        if !parN {
            let k = -1 / dot(nrm, un), l = dist(b, q)
            if l + d * k < keep { d = (keep - l) / k }
        }
        if d * dIn <= 0 { return s }
        func shifted(_ c: CGPoint, _ along: CGVector, parallel: Bool) -> CGPoint {
            parallel ? add(c, nrm, d) : add(c, along, d / dot(nrm, along))
        }
        let a2 = shifted(a, up, parallel: parP), b2 = shifted(b, un, parallel: parN)
        var cs: [CGPoint] = [], ids: [UUID] = []
        for k in 0..<n {
            if k == i {
                if parP { cs.append(a); ids.append(stepId(s.wallIds[i], 1)) }
                cs.append(a2); ids.append(s.wallIds[i])
            } else if k == j {
                if parN { cs.append(b2); ids.append(stepId(s.wallIds[i], 2)); cs.append(b); ids.append(s.wallIds[j]) }
                else { cs.append(b2); ids.append(s.wallIds[j]) }
            } else {
                cs.append(s.corners[k]); ids.append(s.wallIds[k])
            }
        }
        return reanchor(s, corners: cs, wallIds: ids)
    }

    /// id стенки уступа — один и тот же, пока палец ведёт стену (иначе у каждого кадра были бы новые стены).
    private static func stepId(_ id: UUID, _ k: UInt8) -> UUID {
        var b = id.uuid
        b.15 ^= k
        b.0 ^= 0x5A
        return UUID(uuid: b)
    }

    /// Угол едет в точку p и тянет обе соседние стены по их осям — косых стен не бывает.
    static func moveCorner(_ s: RoomShape, _ i: Int, to p: CGPoint) -> RoomShape {
        guard s.count >= 3, i >= 0, i < s.count else { return s }
        let c = s.corners[i], v = vec(c, p), pi = s.prev(i)
        let n1 = normal(unit(s.corners[pi], c)), n2 = normal(unit(c, s.corners[s.next(i)]))
        if abs(cross(n1, n2)) < 0.2 { return freeCorner(s, i, to: p) }
        let id = s.wallIds[i]
        let one = moveWall(s, pi, by: dot(v, n1))
        guard let k = one.wallIds.firstIndex(of: id) else { return one }
        return moveWall(one, k, by: dot(v, n2))
    }

    /// «Косой угол»: едет только сам угол.
    static func freeCorner(_ s: RoomShape, _ i: Int, to p: CGPoint) -> RoomShape {
        var c = s.corners
        c[i] = p
        return reanchor(s, corners: c, wallIds: s.wallIds)
    }

    /// «Сделать уступ»: стена делится пополам, половину можно тянуть отдельно.
    static func split(_ s: RoomShape, _ i: Int) -> RoomShape {
        let w = s.wall(i), m = CGPoint(x: (w.a.x + w.b.x) / 2, y: (w.a.y + w.b.y) / 2)
        var c = s.corners, ids = s.wallIds
        c.insert(m, at: i + 1)
        ids.insert(UUID(), at: i + 1)
        return reanchor(s, corners: c, wallIds: ids)
    }

    /// «Убрать уступ»: короткая стенка исчезает, соседние встают в одну линию.
    static func collapse(_ s: RoomShape, _ i: Int) -> RoomShape? {
        guard s.count > 4 else { return nil }
        let p = s.prev(i), q = s.next(i)
        let a = s.wall(p), b = s.wall(q), u = unit(s.corners[i], s.corners[q])
        let ua = unit(a.a, a.b), ub = unit(b.a, b.b)
        guard abs(cross(ua, u)) > 0.5, abs(cross(ub, u)) > 0.5 else { return nil }
        var out: RoomShape
        if dot(ua, ub) > 0 {
            // ступенька: короткую соседнюю стену ставим в линию с длинной
            let l = s.length(i)
            if s.length(p) >= s.length(q) {
                out = moveWall(s, q, by: l * (dot(normal(ub), u) > 0 ? -1 : 1), keep: 0)
            } else {
                out = moveWall(s, p, by: l * (dot(normal(ua), u) > 0 ? 1 : -1), keep: 0)
            }
        } else {
            // ниша или выступ: дно уезжает на глубину короткой стороны
            let l = min(s.length(p), s.length(q)), n = normal(u)
            out = moveWall(s, i, by: l * (dot(n, ua) > 0 ? -1 : 1), keep: 0)
        }
        out = tidied(out, eps: 3)
        return out.count >= 4 && out.count < s.count ? out : nil
    }

    /// «Удалить угол»: если рядом ступенька — убираем её (стены остаются прямыми), иначе просто угол.
    static func removeCorner(_ s: RoomShape, _ i: Int) -> RoomShape? {
        guard s.count > 4 else { return nil }
        let order = [s.prev(i), i].sorted { s.length($0) < s.length($1) }
        for w in order { if let r = collapse(s, w) { return r } }
        var c = s.corners, ids = s.wallIds
        c.remove(at: i)
        ids.remove(at: i)
        return reanchor(s, corners: c, wallIds: ids)
    }

    /// Лишние углы: двойные и лежащие на прямой (тест Т8-А п. 54: одна стена из трёх кусков) — убираем.
    /// Проёмы переезжают на слитую стену.
    static func tidied(_ s: RoomShape, eps: Double = 1.0) -> RoomShape {
        var c = s.corners, ids = s.wallIds
        var changed = true
        while changed && c.count > 3 {
            changed = false
            for i in c.indices {
                let n = c.count, p = (i + n - 1) % n, q = (i + 1) % n
                let lp = dist(c[p], c[i]), lq = dist(c[i], c[q])
                let flat: Bool
                if lp < 0.6 || lq < 0.6 {
                    flat = true
                } else {
                    let l = dist(c[p], c[q])
                    // отклонение от прямой и разворота назад нет
                    flat = l > 1 && abs(cross(unit(c[p], c[q]), vec(c[p], c[i]))) <= eps && dot(unit(c[p], c[i]), unit(c[i], c[q])) > 0.9
                }
                guard flat else { continue }
                // у слитой стены остаётся id более длинного куска
                if lq > lp { ids[p] = ids[i] }
                c.remove(at: i)
                ids.remove(at: i)
                changed = true
                break
            }
        }
        return reanchor(s, corners: c, wallIds: ids)
    }

    /// Проёмы после правки контура: держатся за свою стену по месту на плане, не влезли — ищут соседнюю
    /// такую же, совсем негде — исчезают.
    static func reanchor(_ old: RoomShape, corners c: [CGPoint], wallIds ids: [UUID]) -> RoomShape {
        var out = RoomShape(corners: c, wallIds: ids)
        for o in old.openings {
            guard o.wallIndex >= 0, o.wallIndex < old.count else { continue }
            let w = old.wall(o.wallIndex), u = unit(w.a, w.b)
            let pa = add(w.a, u, o.aPx), pb = add(w.a, u, o.bPx), mid = CGPoint(x: (pa.x + pb.x) / 2, y: (pa.y + pb.y) / 2)
            let width = abs(o.bPx - o.aPx)
            func place(_ k: Int) -> (a: Double, b: Double, flip: Bool)? {
                let v = out.wall(k), l = dist(v.a, v.b), uv = unit(v.a, v.b)
                guard l > 1, abs(cross(u, uv)) < 0.17 else { return nil }
                var a = dot(vec(v.a, pa), uv), b = dot(vec(v.a, pb), uv)
                let flip = a > b
                if flip { swap(&a, &b) }
                a = max(0, a)
                b = min(l, b)
                return b - a >= 0.5 * width ? (a, b, flip) : nil
            }
            var hit: (Int, (a: Double, b: Double, flip: Bool))?
            if let k = ids.firstIndex(of: old.wallIds[o.wallIndex]), let q = place(k) { hit = (k, q) }
            if hit == nil {
                var bd = Double.infinity
                for k in c.indices {
                    guard let q = place(k) else { continue }
                    let d = nearest(mid, out.wall(k).a, out.wall(k).b).dist
                    if d < bd { bd = d; hit = (k, q) }
                }
            }
            guard let h = hit else { continue }
            var n = o
            n.wallIndex = h.0
            n.aPx = h.1.a
            n.bPx = h.1.b
            if h.1.flip, let e = n.hingeEnd { n.hingeEnd = 1 - e }
            out.openings.append(n)
        }
        return out
    }

    // MARK: Прилипание

    /// Прилипание с запасом (макет §6): вошли ближе 8 pt — прилипло, отлипает дальше 14 pt.
    /// Дрожь пальца на границе ничего не переключает.
    struct Snap: Equatable {
        static let enter = 8.0, leave = 14.0
        var locked: Double?

        mutating func apply(_ raw: Double, to candidates: [Double], ptPerPx: Double) -> Double {
            if let l = locked {
                if abs(raw - l) * ptPerPx <= Self.leave { return l }
                locked = nil
            }
            guard let c = candidates.min(by: { abs($0 - raw) < abs($1 - raw) }), abs(c - raw) * ptPerPx <= Self.enter else { return raw }
            locked = c
            return c
        }
    }

    /// Положение за 90 мс до отрыва, если палец с тех пор сдвинулся меньше чем на 6 pt: при отрыве он дрожит.
    static func settled(_ track: [(t: TimeInterval, p: CGPoint)], end: TimeInterval) -> CGPoint? {
        guard let last = track.last else { return nil }
        let before = track.last { $0.t <= end - 0.09 } ?? track.first ?? last
        return dist(before.p, last.p) <= 6 ? before.p : last.p
    }

    // MARK: Проёмы

    /// Куда на контуре встаёт проём a–b: ближайшая параллельная стена не дальше maxGap, накрывающая больше 60 % проёма.
    static func wallFor(_ a: CGPoint, _ b: CGPoint, in c: [CGPoint], maxGap: Double) -> (wall: Int, a: Double, b: Double)? {
        let u = unit(a, b), l = dist(a, b)
        var best: (wall: Int, a: Double, b: Double)?, bd = Double.infinity
        for i in c.indices {
            let p = c[i], q = c[(i + 1) % c.count], wl = dist(p, q), w = unit(p, q)
            guard wl > 1, abs(cross(u, w)) < 0.12 else { continue }
            let m = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            let d = abs(dot(vec(p, m), normal(w)))
            guard d <= maxGap, d < bd else { continue }
            let t0 = dot(vec(p, a), w), t1 = dot(vec(p, b), w)
            let lo = max(0, min(t0, t1)), hi = min(wl, max(t0, t1))
            guard hi - lo >= 0.6 * l else { continue }
            bd = d
            best = (i, lo, hi)
        }
        return best
    }
}

// MARK: - Стены на картинке плана: к чему липнуть

/// Края стен, торцы проёмов и углы на самом плане — по яркости картинки, без масштаба и маски.
struct PlanEdges: Sendable {
    let bitmap: PlanBitmap
    /// Темнее этого — стена.
    let ink: Int
    /// Темнее этого — уже не бумага (тонкие линии).
    let line: Int

    init?(_ cg: CGImage) {
        guard let b = PlanBitmap(cg) else { return nil }
        self.init(b)
    }

    init(_ b: PlanBitmap) {
        bitmap = b
        let l = PlanBitmap.levels(b)
        ink = l.ink
        line = l.paper - 35
    }

    private func value(_ x: Double, _ y: Double) -> Int {
        let xi = Int(x.rounded(.down)), yi = Int(y.rounded(.down))
        guard xi >= 0, yi >= 0, xi < bitmap.w, yi < bitmap.h else { return 255 }
        return Int(bitmap.g[yi * bitmap.w + xi])
    }

    /// Сдвиги стены a–b поперёк себя (вдоль нормали), при которых она ложится на край стены плана со стороны
    /// комнаты. inward — с какой стороны комната: +1 — по нормали, −1 — против. thick — от какой толщины
    /// полоса считается стеной; если такой рядом нет — годится тонкая линия (ограждение балкона).
    func offsets(_ a: CGPoint, _ b: CGPoint, inward: Double, reach: Double, thick: Double) -> [Double] {
        let u = TraceGeometry.unit(a, b), n = TraceGeometry.normal(u), l = TraceGeometry.dist(a, b)
        guard l > 2, reach >= 1 else { return [] }
        let m = min(160, max(12, Int(l * 0.84)))
        let pts = (0..<m).map { TraceGeometry.add(a, u, l * (0.08 + 0.84 * (Double($0) + 0.5) / Double(m))) }
        let step = 0.5, half = Int((reach / step).rounded(.up))
        func cover(_ d: Double, _ t: Int) -> Double {
            var c = 0
            for p in pts where value(Double(p.x) + Double(n.dx) * d, Double(p.y) + Double(n.dy) * d) < t { c += 1 }
            return Double(c) / Double(m)
        }
        func bands(_ t: Int, _ need: Double) -> [(Double, Double)] {
            let v = (-half...half).map { cover(Double($0) * step, t) >= need }
            return PlanGeometry.runs(v).map { (Double($0.0 - half) * step - step / 2, Double($0.1 - half) * step - step / 2) }
        }
        // полоса со стороны комнаты кончается своим краем; обрезанная краем поиска — без края
        func face(_ r: (Double, Double)) -> Double? {
            let e = inward > 0 ? r.1 : r.0
            return abs(abs(e) - Double(half) * step) <= step ? nil : e
        }
        let solid = bands(ink, 0.35).filter { $0.1 - $0.0 >= thick }.compactMap(face)
        if !solid.isEmpty { return solid }
        return bands(line, 0.7).compactMap(face)
    }

    /// Разрыв в стене под точкой t (px от a): от торца до торца. Стена — полоса глубиной depth с наружной
    /// стороны контура. nil — здесь сплошная стена или разрыв не кончается.
    func gap(_ a: CGPoint, _ b: CGPoint, at t: Double, inward: Double, depth: Double) -> (a: Double, b: Double)? {
        let u = TraceGeometry.unit(a, b), n = TraceGeometry.normal(u), l = TraceGeometry.dist(a, b)
        guard l > 4, depth >= 2 else { return nil }
        // закрашено хотя бы 60 % глубины сразу за контуром — стена
        func solid(_ s: Double) -> Bool {
            let q = max(3, Int(depth / 0.5))
            var c = 0
            for k in 0..<q {
                let d = -inward * (depth * (Double(k) + 0.5) / Double(q))
                if value(Double(a.x) + Double(u.dx) * s + Double(n.dx) * d, Double(a.y) + Double(u.dy) * s + Double(n.dy) * d) < ink { c += 1 }
            }
            return Double(c) >= 0.6 * Double(q)
        }
        guard !solid(t) else { return nil }
        // торец — стена не тоньше 2 px подряд: полотно двери и линия окна его не дают
        func end(_ dir: Double) -> Double? {
            var s = t
            while s >= -2, s <= l + 2 {
                if solid(s), solid(s + dir), solid(s + 2 * dir) { return s }
                s += 0.5 * dir
            }
            return nil
        }
        let lo = end(-1) ?? 0, hi = end(1) ?? l
        guard end(-1) != nil || end(1) != nil else { return nil }
        return hi - lo > 2 ? (max(0, lo), min(l, hi)) : nil
    }

    /// Угол стен рядом с точкой (для «По углам»): по X и по Y отдельно.
    func corner(near p: CGPoint, reach: Double, arm: Double, thick: Double) -> (x: Double?, y: Double?) {
        func pick(_ vertical: Bool) -> Double? {
            var all: [Double] = []
            for s in [-1.0, 1.0] {
                let q = vertical ? CGPoint(x: p.x, y: p.y + CGFloat(s * arm)) : CGPoint(x: p.x + CGFloat(s * arm), y: p.y)
                for side in [-1.0, 1.0] { all += offsets(p, q, inward: side, reach: reach, thick: thick).map { vertical ? -$0 * s : $0 * s } }
            }
            return all.min { abs($0) < abs($1) }.map { (vertical ? Double(p.x) : Double(p.y)) + $0 }
        }
        return (pick(true), pick(false))
    }
}

extension PlanBitmap {
    /// Порог «чернил» и яркость бумаги — по самой картинке.
    static func levels(_ b: PlanBitmap) -> (ink: Int, paper: Int) {
        var h = [Int](repeating: 0, count: 256)
        for v in b.g { h[Int(v)] += 1 }
        func pct(_ p: Double) -> Int {
            var s = 0
            for i in 0..<256 { s += h[i]; if Double(s) >= p * Double(b.g.count) { return i } }
            return 255
        }
        let ink = pct(0.01), paper = pct(0.75)
        return (min(max(Int(Double(ink) + 0.5 * Double(paper - ink)), 60), 170), paper)
    }
}
