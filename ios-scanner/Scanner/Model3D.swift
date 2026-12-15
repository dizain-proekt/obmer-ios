import CoreGraphics
import Foundation
import SceneKit
import simd
import UIKit

/// Своя 3D-модель квартиры из плана (с замерами и правками).
/// Из неё же пишутся все форматы: USDZ (через SceneKit), OBJ + MTL, GLB — модель везде одна.
///
/// Оси: метры, Y вверх. План повёрнут так, чтобы стены шли вдоль осей, центр квартиры в начале координат.
/// Стены — толщиной 8 см наружу от комнаты (внутренние размеры как на плане), с вырезами под проёмы.
/// Мебель — простые формы по типу и размеру предмета (кровать с изголовьем, диван со спинкой, стол на ножках).
/// Метки инженерии — простые объёмы на стенах: видно, что и где, без подробностей.
struct Mesh3D {
    struct Material {
        let name: String
        let color: SIMD4<Float>
    }
    struct Part {
        var name: String
        var material: Int
        var pos: [SIMD3<Float>] = []
        var nrm: [SIMD3<Float>] = []
        var idx: [UInt32] = []
        /// Для просмотра на телефоне: наружная сторона стены на плане (x, z). Стену, повёрнутую к камере,
        /// просмотр делает прозрачной, чтобы она не закрывала комнату. nil — не стена.
        var facing: SIMD2<Float>? = nil
        /// Предмет мебели (переключатель «Мебель»).
        var isFurniture = false
    }

    static let materials: [Material] = [
        .init(name: "floor", color: [0.80, 0.70, 0.56, 1]),
        .init(name: "wall", color: [0.93, 0.92, 0.90, 1]),
        .init(name: "glass", color: [0.55, 0.75, 0.95, 0.35]),
        .init(name: "wood", color: [0.66, 0.50, 0.36, 1]),
        .init(name: "fabric", color: [0.45, 0.55, 0.70, 1]),
        .init(name: "linen", color: [0.95, 0.95, 0.93, 1]),
        .init(name: "appliance", color: [0.90, 0.91, 0.93, 1]),
        .init(name: "dark", color: [0.25, 0.25, 0.27, 1]),
        .init(name: "ceramic", color: [0.97, 0.97, 0.98, 1]),
        .init(name: "frame", color: [0.98, 0.98, 0.98, 1]),
    ]
    enum M: Int { case floor, wall, glass, wood, fabric, linen, appliance, dark, ceramic, frame }

    var parts: [Part] = []

    /// Толщина стен: внутренняя перегородка и наружная (с окном). Откос по умолчанию — если не мерили.
    static let innerWall: Float = 0.10
    static let outerWall: Float = 0.36
    static let defaultReveal: Float = 0.18
    static let defaultHeight: Float = 2.7
    /// Рама окна: ширина профиля и глубина.
    static let frameWidth: Float = 0.06
    static let frameDepth: Float = 0.07

    // MARK: - Сборка

    /// furniture = false — «пустая коробка»: стены, пол, проёмы и метки без предметов RoomPlan.
    static func build(_ input: [PlanRoom], furniture: Bool = true) -> Mesh3D {
        let rooms = aligned(PlanShared.withWallThickness(input))
        // дверь между двумя обведёнными комнатами записана в обеих — полотно рисуем одно
        let copies = PlanShared.duplicateOpenings(in: rooms)
        var mesh = Mesh3D()
        for (ri, room) in rooms.enumerated() {
            let tag = "Room\(ri + 1)"
            let H = Float(room.height > 0 ? room.height : Double(defaultHeight))
            // пол
            if room.floor.count > 2 {
                var p = Part(name: "\(tag)_Floor", material: M.floor.rawValue)
                p.addPolygon(room.floor)
                if room.isPlanSource { addThresholds(room, &p) }
                mesh.parts.append(p)
            }
            // стены с проёмами, углы стыкуются «на ус»
            let frames = wallFrames(room)
            for (wi, w) in room.walls.enumerated() {
                guard let f = frames[w.id] else { continue }
                var p = Part(name: "\(tag)_Wall\(wi + 1)", material: M.wall.rawValue)
                var window = Part(name: "\(tag)_Wall\(wi + 1)_Window", material: M.frame.rawValue)
                var glass = Part(name: "\(tag)_Wall\(wi + 1)_Glass", material: M.glass.rawValue)
                let wh = Float(w.height > 0 ? w.height : Double(H))
                addWall(w, f, room: room, height: wh, wall: &p, window: &window, glass: &glass)
                var door = Part(name: "\(tag)_Wall\(wi + 1)_Door", material: M.wood.rawValue)
                if room.isPlanSource { addDoors(w, f, room: room, copies: copies, height: wh, &door) }
                door.facing = f.n
                p.facing = f.n; window.facing = f.n; glass.facing = f.n
                mesh.parts.append(p)
                if !window.idx.isEmpty { mesh.parts.append(window) }
                if !glass.idx.isEmpty { mesh.parts.append(glass) }
                if !door.idx.isEmpty { mesh.parts.append(door) }
            }
            // мебель
            var count: [String: Int] = [:]
            for o in room.objects where furniture {
                count[o.category, default: 0] += 1
                var parts = Self.furniture(o, room: room, name: "\(tag)_\(o.category)\(count[o.category]!)")
                for i in parts.indices { parts[i].isFurniture = true }
                mesh.parts.append(contentsOf: parts)
            }
            // метки инженерии
            mesh.parts.append(contentsOf: markParts(room, tag: tag, height: H))
        }
        return mesh
    }

    // MARK: - Метки инженерии

    /// Простые объёмы меток: розетки и выключатели — плоские коробочки на стене, батарея — по размеру
    /// (не ввели — 800 × 500), стояк — восьмигранник от пола до потолка, щиток, вентканал и кондиционер —
    /// коробки, свет на потолке — плоский плафон. Убранные в «Правке плана» метки не строим.
    private static func markParts(_ room: PlanRoom, tag: String, height H: Float) -> [Part] {
        var out: [Part] = []
        var count: [String: Int] = [:]
        for pm in room.marks where !pm.mark.deleted {
            let m = pm.mark
            count[m.type.rawValue, default: 0] += 1
            let mat: M
            switch m.type {
            case .outlet, .lightSwitch: mat = .frame
            case .light: mat = .linen
            case .radiator: mat = .ceramic
            case .riser, .panel: mat = .appliance
            case .vent: mat = m.variant == "ac" ? .frame : .dark
            case .water, .other: mat = .dark
            }
            var p = Part(name: "\(tag)_Mark_\(m.type.rawValue)\(count[m.type.rawValue]!)", material: mat.rawValue)
            let u = v2(pm.u), inw = v2(pm.inward), base = v2(pm.base), point = v2(pm.point)
            let yc = Float(pm.height)
            /// Коробка у стены: wide — вдоль стены, tall — по высоте, deep — выступ в комнату,
            /// gap — зазор от стены, shift — сдвиг вдоль стены. Середина по высоте — высота метки.
            func box(wide: Float, tall: Float, deep: Float, gap: Float = 0, shift: Float = 0) {
                let c = base + u * shift + inw * (gap + deep / 2)
                let cy = min(max(yc, tall / 2), max(H - tall / 2, tall / 2))
                p.addBox(center: [c.x, cy, c.y], size: [wide, tall, deep], u: u)
            }
            if m.onCeiling {
                p.addBox(center: [point.x, H - 0.025, point.y], size: [0.2, 0.05, 0.2], u: u)
            } else if pm.wall == nil || (m.onFloor && m.type != .riser) {
                // метка без стены или на полу — небольшой кубик в самой точке
                let tall: Float = m.onFloor ? 0.1 : 0.08
                let cy: Float = m.onFloor ? tall / 2 : max(yc, tall / 2)
                p.addBox(center: [point.x, cy, point.y], size: [0.08, tall, 0.08], u: u)
            } else {
                switch m.type {
                case .outlet, .lightSwitch:
                    let n = max(m.count, 1)
                    for i in 0..<n {
                        box(wide: 0.075, tall: 0.075, deep: 0.012, shift: (Float(i) - Float(n - 1) / 2) * 0.08)
                    }
                case .light:
                    box(wide: 0.12, tall: 0.12, deep: 0.08)
                case .radiator:
                    box(wide: Float(m.width), tall: Float(m.sizeHeight), deep: 0.09, gap: 0.03)
                case .riser:
                    let r = max(Float(m.diameter) / 2, 0.012)
                    let c = base + inw * max(Float(pm.offset), r + 0.005)
                    var poly: [SIMD2<Float>] = []
                    for i in 0..<8 {
                        let a = Float(i) * Float.pi / 4
                        poly.append(c + SIMD2<Float>(cos(a), sin(a)) * r)
                    }
                    p.addPrism(poly, y0: 0, y1: H)
                case .water:
                    box(wide: 0.05, tall: 0.05, deep: 0.04)
                case .panel:
                    box(wide: Float(m.width), tall: Float(m.sizeHeight), deep: 0.1)
                case .vent:
                    box(wide: Float(m.width), tall: Float(m.sizeHeight), deep: m.variant == "ac" ? 0.2 : 0.015)
                case .other:
                    box(wide: 0.08, tall: 0.08, deep: 0.05)
                }
            }
            // метка на стене прячется вместе со стеной, когда та повёрнута к камере
            if pm.wall != nil && !m.onCeiling && !m.onFloor { p.facing = -inw }
            if !p.idx.isEmpty { out.append(p) }
        }
        return out
    }

    /// Поворот плана (стены вдоль осей) и центр квартиры в нуле. Мебель, задевшую стену, сдвигаем внутрь.
    static func aligned(_ rooms: [PlanRoom]) -> [PlanRoom] {
        let angle = -PlanBuilder.mainAngle(rooms)
        let pts = rooms.flatMap(\.points).map { $0.rotated(angle) }
        guard let minX = pts.map(\.x).min(), let maxX = pts.map(\.x).max(),
              let minY = pts.map(\.y).min(), let maxY = pts.map(\.y).max() else { return rooms }
        let c = CGPoint(x: (minX + maxX) / 2, y: (minY + maxY) / 2)
        func T(_ p: CGPoint) -> CGPoint { p.rotated(angle) - c }
        return rooms.map { r in
            var r = r
            r.walls = r.walls.map { var w = $0; w.a = T(w.a); w.b = T(w.b); return w }
            r.openings = r.openings.map { var o = $0; o.a = T(o.a); o.b = T(o.b); return o }
            r.floor = r.floor.map(T)
            r.objects = r.objects.map { var o = $0; o.center = T(o.center); o.angle += angle; return o }
            // метки: заново ставим на повёрнутые стены; метка без стены — просто поворот точки
            let turned = r
            r.marks = turned.marks.map { m -> PlanMark in
                var n = PlanMarks.resolve(m.mark, in: turned, rawLength: m.rawWallLength, scale: m.scale)
                if n.wall == nil {
                    n.point = T(m.point)
                    n.base = n.point
                }
                return n
            }
            let frames = wallFrames(r)
            r.objects = r.objects.map { keepInside($0, r, frames) }
            return r
        }
    }

    /// Стена в 3D: направление, наружу, толщина и наружные углы (стык с соседними стенами «на ус»).
    struct WallFrame {
        var u: SIMD2<Float>
        var n: SIMD2<Float>
        var t: Float
        var outerA: SIMD2<Float>
        var outerB: SIMD2<Float>
    }

    static func v2(_ p: CGPoint) -> SIMD2<Float> { SIMD2<Float>(Float(p.x), Float(p.y)) }

    /// Наружная сторона берётся по обходу контура (а не «от центра комнаты») — так верно и для ниш и выступов.
    static func wallFrames(_ room: PlanRoom) -> [UUID: WallFrame] {
        var out: [UUID: WallFrame] = [:]
        let hasWindow = Set(room.openings.filter { $0.kind == .window }.compactMap(\.parent))
        func thickness(_ w: PlanRoom.Seg) -> Float {
            if w.thickness > 0 { return Float(w.thickness) }
            guard hasWindow.contains(w.id) else { return innerWall }
            let r = room.openings.filter { $0.parent == w.id && $0.kind == .window }.map { Float($0.revealForModel) }.max() ?? 0
            return r > 0 ? max(r + frameDepth + 0.10, 0.2) : outerWall
        }
        // стены вне замкнутого контура (обрывки, или контур не замкнут): наружу — от центра, без стыковки
        func loose() {
            let c = v2(room.center)
            for w in room.walls where out[w.id] == nil {
                let a = v2(w.a), b = v2(w.b)
                let L = simd_length(b - a)
                guard L > 0.001 else { continue }
                let u = (b - a) / L
                var n = SIMD2<Float>(-u.y, u.x)
                if simd_dot((a + b) / 2 - c, n) < 0 { n = -n }
                let t = thickness(w)
                out[w.id] = WallFrame(u: u, n: n, t: t, outerA: a + n * t, outerB: b + n * t)
            }
        }
        guard let loop = Adjust.orderLoop(room.walls) else {
            loose()
            return out
        }
        let pts = loop.map { j, rev in v2(rev ? room.walls[j].b : room.walls[j].a) }
        var area: Float = 0
        for i in pts.indices { let p = pts[i], q = pts[(i + 1) % pts.count]; area += p.x * q.y - q.x * p.y }
        let N = loop.count
        var segs: [(a: SIMD2<Float>, b: SIMD2<Float>, u: SIMD2<Float>, n: SIMD2<Float>, t: Float, id: UUID, rev: Bool)] = []
        for i in 0..<N {
            let a = pts[i], b = pts[(i + 1) % N]
            let L = max(simd_length(b - a), 0.0001)
            let u = (b - a) / L
            // против часовой — наружу справа, по часовой — слева
            let n = area > 0 ? SIMD2<Float>(u.y, -u.x) : SIMD2<Float>(-u.y, u.x)
            let w = room.walls[loop[i].0]
            segs.append((a, b, u, n, thickness(w), w.id, loop[i].1))
        }
        func meet(_ p: SIMD2<Float>, _ d1: SIMD2<Float>, _ q: SIMD2<Float>, _ d2: SIMD2<Float>) -> SIMD2<Float>? {
            let det = d1.x * (-d2.y) - d1.y * (-d2.x)
            guard abs(det) > 1e-4 else { return nil }
            let r = q - p
            let s = (r.x * (-d2.y) - r.y * (-d2.x)) / det
            return p + d1 * s
        }
        var outerB = [SIMD2<Float>](repeating: .zero, count: N)
        var outerA = [SIMD2<Float>](repeating: .zero, count: N)
        for i in 0..<N {
            let s = segs[i], nx = segs[(i + 1) % N]
            var q = meet(s.a + s.n * s.t, s.u, nx.a + nx.n * nx.t, nx.u) ?? (s.b + s.n * s.t)
            // слишком острый угол — не тянем ус далеко
            if simd_length(q - s.b) > 3 * max(s.t, nx.t) { q = s.b + s.n * s.t }
            outerB[i] = q
            outerA[(i + 1) % N] = q
        }
        for i in 0..<N {
            let s = segs[i]
            // в стене концы a/b могут идти в обратном порядке
            let oa = s.rev ? outerB[i] : outerA[i], ob = s.rev ? outerA[i] : outerB[i]
            let u = s.rev ? -s.u : s.u
            out[s.id] = WallFrame(u: u, n: s.n, t: s.t, outerA: oa, outerB: ob)
        }
        loose()
        return out
    }

    /// Предмет залез в стену (скан ставит его «впритык» с ошибкой) — сдвигаем внутрь комнаты, до 40 см.
    static func keepInside(_ o: PlanObject, _ room: PlanRoom, _ frames: [UUID: WallFrame]) -> PlanObject {
        var o = o
        for w in room.walls {
            guard let f = frames[w.id] else { continue }
            let a = v2(w.a), L = Float(w.length)
            var pen: Float = 0
            for p in o.corners.map(v2) {
                let s = simd_dot(p - a, f.u)
                guard s > 0.02, s < L - 0.02 else { continue }
                pen = max(pen, simd_dot(p - a, f.n))
            }
            if pen > 0.003 && pen < 0.4 {
                o.center = CGPoint(x: o.center.x - CGFloat(f.n.x * (pen + 0.005)), y: o.center.y - CGFloat(f.n.y * (pen + 0.005)))
            }
        }
        return o
    }

    /// Стена: куски между проёмами на всю высоту, над и под проёмами — перемычки.
    /// Окно: откосы (бока проёма в толще стены), рама с импостом на глубине откоса, стекло, подоконник.
    private static func addWall(_ w: PlanRoom.Seg, _ f: WallFrame, room: PlanRoom, height H: Float,
                                wall: inout Part, window: inout Part, glass: inout Part) {
        let L = Float(w.length)
        guard L > 0.01 else { return }
        let a = v2(w.a), u = f.u, n = f.n, t = f.t

        // проёмы этой стены: отрезок вдоль стены
        var holes: [(s0: Float, s1: Float, o: PlanRoom.Opening)] = []
        for o in room.openings {
            let oa = v2(o.a), ob = v2(o.b)
            let om = (oa + ob) / 2
            let onWall = o.parent == w.id
                || (o.parent == nil || !room.walls.contains { $0.id == o.parent })
                && abs(simd_dot(om - a, n)) < 0.2 && (0...L).contains(simd_dot(om - a, u))
            guard onWall else { continue }
            var s0 = simd_dot(oa - a, u), s1 = simd_dot(ob - a, u)
            if s0 > s1 { swap(&s0, &s1) }
            s0 = max(s0, 0); s1 = min(s1, L)
            if s1 - s0 > 0.05 { holes.append((s0, s1, o)) }
        }
        holes.sort { $0.s0 < $1.s0 }

        // кусок стены по длине s0…s1 и высоте y0…y1; у концов стены — наружный угол «на ус»
        func piece(_ s0: Float, _ s1: Float, _ y0: Float, _ y1: Float) {
            guard s1 - s0 > 0.001, y1 - y0 > 0.001 else { return }
            let i0 = a + u * s0, i1 = a + u * s1
            let o0 = s0 <= 0.0001 ? f.outerA : i0 + n * t
            let o1 = s1 >= L - 0.0001 ? f.outerB : i1 + n * t
            wall.addPrism([i0, i1, o1, o0], y0: y0, y1: y1)
        }
        /// Коробка в осях стены: s — вдоль, depth0…depth1 — от плоскости стены наружу (минус — в комнату).
        func box(_ p: inout Part, _ s0: Float, _ s1: Float, _ y0: Float, _ y1: Float, _ d0: Float, _ d1: Float) {
            guard s1 - s0 > 0.001, y1 - y0 > 0.001, d1 - d0 > 0.001 else { return }
            let c = a + u * ((s0 + s1) / 2) + n * ((d0 + d1) / 2)
            p.addBox(center: [c.x, (y0 + y1) / 2, c.y], size: [s1 - s0, y1 - y0, d1 - d0], u: u)
        }

        var s: Float = 0
        for h in holes {
            if h.s0 > s { piece(s, h.s0, 0, H) }
            let bottom = min(Float(h.o.bottom), H)
            let top = min(bottom + Float(h.o.height > 0 ? h.o.height : 2.0), H)
            piece(h.s0, h.s1, 0, bottom)
            piece(h.s0, h.s1, top, H)
            if h.o.kind == .window {
                let r = min(h.o.revealForModel > 0 ? Float(h.o.revealForModel) : defaultReveal, max(t - frameDepth, 0.02))
                let fw = frameWidth, fd = frameDepth
                let sill: Float = 0.03
                // подоконник: от рамы в комнату на 5 см, шире проёма на 5 см с каждой стороны
                box(&window, h.s0 - 0.05, h.s1 + 0.05, bottom, bottom + sill, -0.05, r)
                let yb = bottom + sill
                // рама по периметру проёма
                box(&window, h.s0, h.s1, yb, yb + fw, r, r + fd)
                box(&window, h.s0, h.s1, top - fw, top, r, r + fd)
                box(&window, h.s0, h.s0 + fw, yb, top, r, r + fd)
                box(&window, h.s1 - fw, h.s1, yb, top, r, r + fd)
                // импост: окно шире 1 м — две створки, шире 2 м — три
                let ww = h.s1 - h.s0
                let sashes = ww > 2.0 ? 3 : ww > 1.0 ? 2 : 1
                for k in 1..<sashes {
                    let x = h.s0 + ww * Float(k) / Float(sashes)
                    box(&window, x - fw / 2, x + fw / 2, yb, top, r, r + fd)
                }
                box(&glass, h.s0 + fw, h.s1 - fw, yb + fw, top - fw, r + fd / 2 - 0.005, r + fd / 2 + 0.005)
            }
            s = max(s, h.s1)
        }
        piece(s, L, 0, H)
    }

    /// Пол в проёмах «Строится»: без него между комнатами оставались белые щели (тест Т8-А п. 55).
    private static func addThresholds(_ room: PlanRoom, _ p: inout Part) {
        let frames = wallFrames(room)
        for o in room.openings where o.kind != .window && o.bottom < 0.01 {
            guard let w = o.parent, let f = frames[w] else { continue }
            let a = o.a, b = o.b, d = CGPoint(x: CGFloat(f.n.x * f.t), y: CGFloat(f.n.y * f.t))
            p.addPolygon([a, b, CGPoint(x: b.x + d.x, y: b.y + d.y), CGPoint(x: a.x + d.x, y: a.y + d.y)])
        }
    }

    /// Закрытые двери «Строится»: полотно 4 см у той стороны, куда открывается; у двойной — две створки.
    private static func addDoors(_ w: PlanRoom.Seg, _ f: WallFrame, room: PlanRoom, copies: [UUID: UUID], height H: Float, _ p: inout Part) {
        for o in room.openings where o.kind == .door && o.parent == w.id {
            // у двери между комнатами полотно строит та комната, куда она открывается
            if o.pairId != nil || copies[o.id] != nil {
                if let s = o.swing { if s < 0 { continue } } else if copies[o.id] != nil { continue }
            }
            let a = v2(w.a), s0 = simd_dot(v2(o.a) - a, f.u), s1 = simd_dot(v2(o.b) - a, f.u)
            let lo = min(s0, s1) + 0.02, hi = max(s0, s1) - 0.02, top = min(Float(o.height > 0 ? o.height : 2.1), H) - 0.02
            guard hi - lo > 0.2 else { continue }
            let outward = (o.swing ?? 1) < 0, d = outward ? f.t - 0.02 : 0.02
            let leaves = o.width >= 1.1 ? 2 : 1, step = (hi - lo) / Float(leaves)
            for k in 0..<leaves {
                let l0 = lo + step * Float(k) + (k > 0 ? 0.005 : 0), l1 = lo + step * Float(k + 1) - (k + 1 < leaves ? 0.005 : 0)
                let c = a + f.u * ((l0 + l1) / 2) + f.n * d
                p.addBox(center: [c.x, top / 2 + 0.005, c.y], size: [l1 - l0, top - 0.01, 0.04], u: f.u)
            }
        }
    }

    // MARK: - Мебель

    /// Сторона «спиной к стене»: +1 — задняя сторона по +v, −1 — по −v.
    private static func backSide(_ o: PlanObject, _ room: PlanRoom) -> Float {
        let v = CGPoint(x: -sin(o.angle), y: cos(o.angle))
        let d = CGFloat(o.depth / 2)
        func dist(_ p: CGPoint) -> CGFloat {
            room.walls.map { w -> CGFloat in
                let ab = w.b - w.a
                let l2 = max(ab.x * ab.x + ab.y * ab.y, 0.0001)
                let tt = min(max(((p.x - w.a.x) * ab.x + (p.y - w.a.y) * ab.y) / l2, 0), 1)
                return hypot(p.x - (w.a.x + ab.x * tt), p.y - (w.a.y + ab.y * tt))
            }.min() ?? 0
        }
        return dist(o.center + v * d) <= dist(o.center - v * d) ? 1 : -1
    }

    private static func furniture(_ o: PlanObject, room: PlanRoom, name: String) -> [Part] {
        let W = Float(o.width), D = Float(o.depth), H = max(Float(o.height), 0.05)
        let y0 = Float(o.bottom)
        let u = SIMD2<Float>(Float(cos(o.angle)), Float(sin(o.angle)))
        let v = SIMD2<Float>(-u.y, u.x)
        let c = SIMD2<Float>(Float(o.center.x), Float(o.center.y))
        let back = backSide(o, room)
        var parts: [Int: Part] = [:]

        /// Коробка в осях предмета: x — по ширине от центра, z — по глубине (+ — к стене), y — от пола предмета.
        func box(_ m: M, x: Float = 0, z: Float = 0, y: Float, w: Float, d: Float, h: Float) {
            guard w > 0.005, d > 0.005, h > 0.005 else { return }
            let p2 = c + u * x + v * (z * back)
            var p = parts[m.rawValue] ?? Part(name: name + (parts.isEmpty ? "" : "_\(m)"), material: m.rawValue)
            p.addBox(center: [p2.x, y0 + y + h / 2, p2.y], size: [w, h, d], u: u)
            parts[m.rawValue] = p
        }
        func legs(_ m: M, height: Float, inset: Float = 0.04, size: Float = 0.045) {
            for sx in [Float(-1), 1] { for sz in [Float(-1), 1] {
                box(m, x: sx * (W / 2 - inset - size / 2), z: sz * (D / 2 - inset - size / 2), y: 0, w: size, d: size, h: height)
            } }
        }

        switch o.category {
        case "bed":
            let base = min(0.3, H * 0.45)
            let matt = min(0.2, max(H - base, 0.05))
            box(.wood, y: 0, w: W, d: D, h: base)
            box(.linen, z: -0.02, y: base, w: W - 0.06, d: D - 0.1, h: matt)
            box(.wood, z: D / 2 - 0.04, y: 0, w: W, d: 0.08, h: max(H, base + matt + 0.3))   // изголовье у стены
            let pw = min(0.6, (W - 0.2) / 2)
            if pw > 0.2 {
                for sx in [Float(-1), 1] where W > 1.2 {
                    box(.linen, x: sx * (pw / 2 + 0.05), z: D / 2 - 0.3, y: base + matt, w: pw, d: 0.35, h: 0.12)
                }
                if W <= 1.2 { box(.linen, z: D / 2 - 0.3, y: base + matt, w: pw, d: 0.35, h: 0.12) }
            }
        case "sofa":
            let seat = min(0.42, H * 0.55)
            let arm = min(0.16, W * 0.12)
            box(.fabric, z: -0.02, y: 0, w: W - 2 * arm, d: D - 0.2, h: seat)
            box(.fabric, z: D / 2 - 0.1, y: 0, w: W, d: 0.2, h: H)                   // спинка
            for sx in [Float(-1), 1] {
                box(.fabric, x: sx * (W / 2 - arm / 2), y: 0, w: arm, d: D, h: min(H, seat + 0.2))
            }
        case "chair":
            let seat = min(0.46, H * 0.6)
            legs(.dark, height: seat - 0.05, inset: 0.03, size: 0.035)
            box(.fabric, y: seat - 0.05, w: W, d: D, h: 0.06)
            if H > 0.65 { box(.fabric, z: D / 2 - 0.04, y: seat, w: W, d: 0.06, h: H - seat) }
        case "table":
            legs(.wood, height: H - 0.04)
            box(.wood, y: H - 0.04, w: W, d: D, h: 0.04)
        case "storage":
            box(.dark, y: 0, w: W - 0.02, d: D - 0.02, h: min(0.08, H * 0.1))
            box(.wood, y: min(0.08, H * 0.1), w: W, d: D, h: H - min(0.08, H * 0.1))
        case "television":
            box(.dark, y: 0, w: W, d: max(D, 0.04), h: H)
        case "toilet", "sink", "bathtub":
            box(.ceramic, y: 0, w: W, d: D, h: H)
        case "refrigerator", "stove", "oven", "dishwasher", "washerDryer":
            box(.appliance, y: 0, w: W, d: D, h: H)
        default:
            box(.wood, y: 0, w: W, d: D, h: H)
        }
        return parts.keys.sorted().compactMap { parts[$0] }
    }

    // MARK: - SceneKit (просмотр и USDZ)

    func scene() -> SCNScene { sceneNodes().scene }

    /// Сцена и узел каждой части (в том же порядке, что `parts` без пустых).
    private func sceneNodes() -> (scene: SCNScene, nodes: [(node: SCNNode, part: Part)]) {
        let scene = SCNScene()
        var nodes: [(node: SCNNode, part: Part)] = []
        let mats = Mesh3D.materials.map { m -> SCNMaterial in
            let s = SCNMaterial()
            s.diffuse.contents = UIColor(red: CGFloat(m.color.x), green: CGFloat(m.color.y),
                                         blue: CGFloat(m.color.z), alpha: 1)
            s.transparency = CGFloat(m.color.w)
            s.isDoubleSided = true
            s.name = m.name
            return s
        }
        for p in parts where !p.idx.isEmpty {
            let g = SCNGeometry(sources: [SCNGeometrySource(vertices: p.pos.map { SCNVector3($0.x, $0.y, $0.z) }),
                                          SCNGeometrySource(normals: p.nrm.map { SCNVector3($0.x, $0.y, $0.z) })],
                                elements: [SCNGeometryElement(indices: p.idx, primitiveType: .triangles)])
            g.materials = [mats[p.material]]
            let node = SCNNode(geometry: g)
            node.name = p.name
            scene.rootNode.addChildNode(node)
            nodes.append((node, p))
        }
        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 400
        scene.rootNode.addChildNode(ambient)
        return (scene, nodes)
    }

    /// 3D для просмотра на телефоне: сцена с мягким светом, стены (чтобы прятать повёрнутые к камере)
    /// и мебель (переключатель «Мебель»). В файлы экспорта это не попадает.
    func viewer() -> View3D {
        let (scene, nodes) = sceneNodes()
        // ключевой свет сверху-сбоку и слабый встречный — стены разного тона, углы читаются
        for (angles, power) in [(SCNVector3(-Float.pi / 3, Float.pi / 5, 0), CGFloat(650)),
                                (SCNVector3(-Float.pi / 4, Float.pi + Float.pi / 4, 0), CGFloat(250))] {
            let n = SCNNode()
            n.light = SCNLight()
            n.light?.type = .directional
            n.light?.intensity = power
            n.eulerAngles = angles
            scene.rootNode.addChildNode(n)
        }
        var walls: [View3D.Wall] = []
        var furniture: [SCNNode] = []
        for (node, p) in nodes {
            if let out = p.facing, !p.pos.isEmpty {
                let c = p.pos.reduce(SIMD3<Float>.zero, +) / Float(p.pos.count)
                walls.append(View3D.Wall(node: node, center: SIMD2<Float>(c.x, c.z), out: out))
            }
            if p.isFurniture { furniture.append(node) }
        }
        return View3D(scene: scene, walls: walls, furniture: furniture)
    }

    func writeUSDZ(to url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        guard scene().write(to: url, options: nil, delegate: nil, progressHandler: nil),
              FileManager.default.fileExists(atPath: url.path) else { throw CocoaError(.fileWriteUnknown) }
    }

    // MARK: - OBJ + MTL

    /// OBJ с файлом цветов MTL рядом (то же имя). Blender, 3ds Max, SketchUp, ArchiCAD, Revit.
    func writeOBJ(to url: URL) throws -> URL {
        let mtlURL = url.deletingPathExtension().appendingPathExtension("mtl")
        var mtl = "# Обмер — цвета материалов\n"
        for m in Mesh3D.materials {
            mtl += "newmtl \(m.name)\nKd \(f(m.color.x)) \(f(m.color.y)) \(f(m.color.z))\nd \(f(m.color.w))\nillum 1\n\n"
        }
        var obj = "# Обмер — 3D-модель квартиры. Метры, ось Y вверх.\nmtllib \(mtlURL.lastPathComponent)\n"
        var base: UInt32 = 1
        for p in parts where !p.idx.isEmpty {
            obj += "o \(p.name)\nusemtl \(Mesh3D.materials[p.material].name)\n"
            for v in p.pos { obj += "v \(f(v.x)) \(f(v.y)) \(f(v.z))\n" }
            for v in p.nrm { obj += "vn \(f(v.x)) \(f(v.y)) \(f(v.z))\n" }
            for i in stride(from: 0, to: p.idx.count, by: 3) {
                let a = p.idx[i] + base, b = p.idx[i + 1] + base, c = p.idx[i + 2] + base
                obj += "f \(a)//\(a) \(b)//\(b) \(c)//\(c)\n"
            }
            base += UInt32(p.pos.count)
        }
        try Data(mtl.utf8).write(to: mtlURL, options: .atomic)
        try Data(obj.utf8).write(to: url, options: .atomic)
        return mtlURL
    }

    private func f(_ x: Float) -> String { String(format: "%.4f", x) }

    // MARK: - GLB (glTF 2.0, один файл)

    func writeGLB(to url: URL, source: String? = nil) throws {
        var bin = Data()
        var bufferViews: [[String: Any]] = [], accessors: [[String: Any]] = []
        var meshes: [[String: Any]] = [], nodes: [[String: Any]] = []
        func view(_ d: Data, target: Int) -> Int {
            while bin.count % 4 != 0 { bin.append(0) }
            bufferViews.append(["buffer": 0, "byteOffset": bin.count, "byteLength": d.count, "target": target])
            bin.append(d)
            return bufferViews.count - 1
        }
        func floats(_ v: [SIMD3<Float>]) -> Data {
            var d = Data(capacity: v.count * 12)
            for p in v { for x in [p.x, p.y, p.z] { withUnsafeBytes(of: x.bitPattern.littleEndian) { d.append(contentsOf: $0) } } }
            return d
        }
        for p in parts where !p.idx.isEmpty {
            let pv = view(floats(p.pos), target: 34962)
            let nv = view(floats(p.nrm), target: 34962)
            var id = Data(capacity: p.idx.count * 4)
            for i in p.idx { withUnsafeBytes(of: i.littleEndian) { id.append(contentsOf: $0) } }
            let iv = view(id, target: 34963)
            let mn = p.pos.reduce(SIMD3<Float>(repeating: .greatestFiniteMagnitude)) { simd_min($0, $1) }
            let mx = p.pos.reduce(SIMD3<Float>(repeating: -.greatestFiniteMagnitude)) { simd_max($0, $1) }
            accessors.append(["bufferView": pv, "componentType": 5126, "count": p.pos.count, "type": "VEC3",
                              "min": [mn.x, mn.y, mn.z].map(Double.init), "max": [mx.x, mx.y, mx.z].map(Double.init)])
            accessors.append(["bufferView": nv, "componentType": 5126, "count": p.nrm.count, "type": "VEC3"])
            accessors.append(["bufferView": iv, "componentType": 5125, "count": p.idx.count, "type": "SCALAR"])
            let a0 = accessors.count - 3
            meshes.append(["name": p.name, "primitives": [["attributes": ["POSITION": a0, "NORMAL": a0 + 1],
                                                            "indices": a0 + 2, "material": p.material, "mode": 4]]])
            nodes.append(["name": p.name, "mesh": meshes.count - 1])
        }
        while bin.count % 4 != 0 { bin.append(0) }
        let materials = Mesh3D.materials.map { m -> [String: Any] in
            var d: [String: Any] = ["name": m.name, "doubleSided": true,
                                    "pbrMetallicRoughness": ["baseColorFactor": [m.color.x, m.color.y, m.color.z, m.color.w].map(Double.init),
                                                             "metallicFactor": 0.0, "roughnessFactor": 0.85]]
            if m.color.w < 1 { d["alphaMode"] = "BLEND" }
            return d
        }
        var asset: [String: Any] = ["version": "2.0", "generator": "Obmer (DPScanner)"]
        if let source { asset["extras"] = ["source": source] }
        let doc: [String: Any] = [
            "asset": asset,
            "scene": 0,
            "scenes": [["name": "Квартира", "nodes": Array(0..<nodes.count)]],
            "nodes": nodes, "meshes": meshes, "materials": materials,
            "accessors": accessors, "bufferViews": bufferViews,
            "buffers": [["byteLength": bin.count]],
        ]
        var json = try JSONSerialization.data(withJSONObject: doc, options: [])
        while json.count % 4 != 0 { json.append(0x20) }
        var out = Data()
        func u32(_ x: UInt32) { withUnsafeBytes(of: x.littleEndian) { out.append(contentsOf: $0) } }
        u32(0x4654_6C67)                                   // «glTF»
        u32(2)
        u32(UInt32(12 + 8 + json.count + 8 + bin.count))
        u32(UInt32(json.count)); u32(0x4E4F_534A); out.append(json)   // JSON
        u32(UInt32(bin.count)); u32(0x004E_4942); out.append(bin)     // BIN
        try out.write(to: url, options: .atomic)
    }
}

/// 3D для просмотра на телефоне (см. `Mesh3D.viewer()`).
final class View3D {
    struct Wall {
        let node: SCNNode
        /// Середина стены и её наружная сторона на плане (x, z).
        let center: SIMD2<Float>
        let out: SIMD2<Float>
    }
    let scene: SCNScene
    let walls: [Wall]
    let furniture: [SCNNode]

    init(scene: SCNScene, walls: [Wall], furniture: [SCNNode]) {
        self.scene = scene
        self.walls = walls
        self.furniture = furniture
    }

    /// Начальный вид: снаружи, сверху-сбоку (40° вниз, с угла), вся квартира в кадре с запасом.
    /// Считается по габаритам модели; поле зрения камеры — по ширине экрана (телефон держат вертикально).
    struct Shot {
        let position: SIMD3<Float>
        let target: SIMD3<Float>
    }

    static let fieldOfView: Float = 45

    func initialShot() -> Shot {
        var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var hi = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        var pts: [SIMD3<Float>] = []
        scene.rootNode.enumerateHierarchy { node, _ in
            guard node.geometry != nil else { return }
            let (a, b) = node.boundingBox
            for x in [a.x, b.x] { for y in [a.y, b.y] { for z in [a.z, b.z] {
                let w = node.convertPosition(SCNVector3(x, y, z), to: nil)
                let v = SIMD3<Float>(Float(w.x), Float(w.y), Float(w.z))
                lo = simd_min(lo, v); hi = simd_max(hi, v); pts.append(v)
            } } }
        }
        guard lo.x <= hi.x else { return Shot(position: [4, 5, 6], target: .zero) }
        let size = hi - lo
        var target = SIMD3<Float>((lo.x + hi.x) / 2, lo.y + size.y * 0.25, (lo.z + hi.z) / 2)
        let half = Self.fieldOfView / 2 * .pi / 180
        var distance = max(simd_length(size) / 2, 1.0) / sin(half) * 1.02
        let elevation: Float = 40 * .pi / 180
        let azimuth: Float = 30 * .pi / 180
        let dir = SIMD3<Float>(sin(azimuth) * cos(elevation), sin(elevation), cos(azimuth) * cos(elevation))
        // «Общий вид» — по центру и во всю ширину (тест Т8-А п. 56): смотрим, куда модель легла на экран, и поправляем
        let right = simd_normalize(simd_cross(SIMD3<Float>(0, 1, 0), dir)), up = simd_cross(dir, right), t = tan(half)
        for _ in 0..<6 {
            var x0 = Float.greatestFiniteMagnitude, x1 = -x0, y0 = x0, y1 = -x0
            for p in pts {
                let d = p - target, z = max(distance - simd_dot(d, dir), 0.1)
                let x = simd_dot(d, right) / z, y = simd_dot(d, up) / z
                x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
            }
            guard x1 > x0 else { break }
            target += (right * ((x0 + x1) / 2) + up * ((y0 + y1) / 2)) * distance
            distance = max(distance * max((x1 - x0) / (2 * t * 0.9), (y1 - y0) / (2 * t * 1.1)), 1.5)
        }
        return Shot(position: target + dir * distance, target: target)
    }

    /// Стены, повёрнутые наружной стороной к камере, становятся почти прозрачными — они бы закрыли комнату.
    /// Вызывается на потоке отрисовки SceneKit каждый кадр; меняет только то, что перешло черту.
    func updateCutaway(camera: SIMD3<Float>) {
        let cam = SIMD2<Float>(camera.x, camera.z)
        var changed: [(SCNNode, CGFloat)] = []
        for w in walls {
            let d = cam - w.center
            let len = simd_length(d)
            guard len > 0.01 else { continue }
            let s = simd_dot(d / len, w.out)
            let ghost = w.node.opacity < 0.5
            // небольшой зазор, чтобы стена не мигала, когда камера смотрит вдоль неё
            if !ghost && s > 0.08 { changed.append((w.node, 0.1)) }
            if ghost && s < -0.02 { changed.append((w.node, 1)) }
        }
        guard !changed.isEmpty else { return }
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0.25
        for (n, o) in changed { n.opacity = o }
        SCNTransaction.commit()
    }
}

// MARK: - Геометрия

extension Mesh3D.Part {
    /// Коробка: центр, размер (вдоль u, высота, поперёк u), u — направление ширины на плане (x, z).
    mutating func addBox(center c: SIMD3<Float>, size s: SIMD3<Float>, u u2: SIMD2<Float>) {
        let U = SIMD3<Float>(u2.x, 0, u2.y), Y = SIMD3<Float>(0, 1, 0)
        let V = simd_cross(U, Y)                       // (U, Y, V) — правая тройка
        let hu = U * (s.x / 2), hy = Y * (s.y / 2), hv = V * (s.z / 2)
        // грань: нормаль n и оси t1, t2 с t1 × t2 = n — обход против часовой снаружи
        let faces: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] = [
            (hu, hy, hv), (-hu, hv, hy), (hy, hv, hu), (-hy, hu, hv), (hv, hu, hy), (-hv, hy, hu),
        ]
        for (n, t1, t2) in faces {
            let i0 = UInt32(pos.count)
            let nn = simd_normalize(n)
            for (a, b) in [(-1, -1), (1, -1), (1, 1), (-1, 1)] as [(Float, Float)] {
                pos.append(c + n + t1 * a + t2 * b)
                nrm.append(nn)
            }
            idx += [i0, i0 + 1, i0 + 2, i0, i0 + 2, i0 + 3]
        }
    }

    /// Призма: выпуклый многоугольник на плане (x, z), от y0 до y1. Грани с нормалями наружу.
    mutating func addPrism(_ poly0: [SIMD2<Float>], y0: Float, y1: Float) {
        var poly = poly0
        var area: Float = 0
        for i in poly.indices { let p = poly[i], q = poly[(i + 1) % poly.count]; area += p.x * q.y - q.x * p.y }
        guard abs(area) > 1e-7 else { return }
        if area < 0 { poly.reverse() }
        let n = poly.count
        // верх и низ
        for (y, up) in [(y1, true), (y0, false)] {
            let i0 = UInt32(pos.count)
            for p in poly { pos.append([p.x, y, p.y]); nrm.append([0, up ? 1 : -1, 0]) }
            for k in 1..<(n - 1) {
                idx += up ? [i0, i0 + UInt32(k + 1), i0 + UInt32(k)] : [i0, i0 + UInt32(k), i0 + UInt32(k + 1)]
            }
        }
        // бока
        for k in 0..<n {
            let p = poly[k], q = poly[(k + 1) % n]
            let e = q - p
            let len = simd_length(e)
            guard len > 1e-5 else { continue }
            let nn = SIMD3<Float>(e.y / len, 0, -e.x / len)
            let i0 = UInt32(pos.count)
            pos += [[p.x, y0, p.y], [p.x, y1, p.y], [q.x, y1, q.y], [q.x, y0, q.y]]
            nrm += [nn, nn, nn, nn]
            idx += [i0, i0 + 1, i0 + 2, i0, i0 + 2, i0 + 3]
        }
    }

    /// Многоугольник пола (y = 0), нормаль вверх. Разбиение на треугольники «отрезанием ушей».
    mutating func addPolygon(_ poly: [CGPoint]) {
        var pts = poly.map { SIMD2<Float>(Float($0.x), Float($0.y)) }
        guard pts.count >= 3 else { return }
        func cross(_ o: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
            (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
        }
        var area: Float = 0
        for i in pts.indices { let p = pts[i], q = pts[(i + 1) % pts.count]; area += p.x * q.y - q.x * p.y }
        if area < 0 { pts.reverse() }
        let i0 = UInt32(pos.count)
        for p in pts { pos.append([p.x, 0, p.y]); nrm.append([0, 1, 0]) }
        var rest = Array(pts.indices)
        var guardCount = 0
        while rest.count > 3 && guardCount < 10_000 {
            guardCount += 1
            var cut = false
            for k in rest.indices {
                let ia = rest[(k + rest.count - 1) % rest.count], ib = rest[k], ic = rest[(k + 1) % rest.count]
                let a = pts[ia], b = pts[ib], c = pts[ic]
                guard cross(a, b, c) > 1e-6 else { continue }
                let inside = rest.contains { j in
                    j != ia && j != ib && j != ic
                        && cross(a, b, pts[j]) >= 0 && cross(b, c, pts[j]) >= 0 && cross(c, a, pts[j]) >= 0
                }
                if inside { continue }
                // в (x, z) против часовой → нормаль вниз, поэтому порядок a, c, b — нормаль вверх
                idx += [i0 + UInt32(ia), i0 + UInt32(ic), i0 + UInt32(ib)]
                rest.remove(at: k)
                cut = true
                break
            }
            if !cut { break }
        }
        if rest.count == 3 {
            idx += [i0 + UInt32(rest[0]), i0 + UInt32(rest[2]), i0 + UInt32(rest[1])]
        }
    }
}
