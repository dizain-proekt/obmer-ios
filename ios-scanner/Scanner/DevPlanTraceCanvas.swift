import SwiftUI
import UIKit

enum TraceColors {
    static let tile = Color(.secondarySystemFill).opacity(0.55)
    static let okText = dual(light: (0.09, 0.50, 0.22), dark: (0.35, 0.82, 0.45))
    static let warnText = dual(light: (0.72, 0.36, 0.02), dark: (1, 0.67, 0.30))
    /// Лист плана всегда белый, поэтому на нём цвета без тёмной темы.
    static let blue = Color(red: 0, green: 0.48, blue: 1)
    static let green = Color(red: 0.16, green: 0.68, blue: 0.30)
    static let orange = Color(red: 0.90, green: 0.49, blue: 0.06)
    static let door = Color(red: 0.72, green: 0.39, blue: 0.11)
    static let window = Color(red: 0.05, green: 0.62, blue: 0.80)
    static let gap = Color(red: 0.42, green: 0.45, blue: 0.50)

    static func opening(_ kind: String) -> Color { kind == "door" ? door : kind == "window" ? window : gap }

    private static func dual(light l: (CGFloat, CGFloat, CGFloat), dark d: (CGFloat, CGFloat, CGFloat)) -> Color {
        Color(UIColor { t in
            let c = t.userInterfaceStyle == .dark ? d : l
            return UIColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
        })
    }
}

// MARK: - Рисунок: план, контуры, двери, подписи и ручки — одним преобразованием

struct TraceCanvas: View, Animatable {
    @ObservedObject var model: DevPlanTraceModel
    var camera: PlanCamera
    var inLoupe = false

    var animatableData: AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(camera.k, AnimatablePair(camera.c.x, camera.c.y)) }
        set { camera = PlanCamera(k: newValue.first, c: CGPoint(x: newValue.second.first, y: newValue.second.second)) }
    }

    var body: some View {
        Canvas { ctx, size in draw(&ctx, size) }
            .accessibilityHidden(true)
    }

    /// Точка картинки → точка экрана.
    private struct Map {
        let camera: PlanCamera
        let size: CGSize
        func callAsFunction(_ p: CGPoint) -> CGPoint { camera.screen(p, size) }
        func path(_ c: [CGPoint], closed: Bool = true) -> Path {
            Path { p in
                for (i, q) in c.enumerated() { if i == 0 { p.move(to: self(q)) } else { p.addLine(to: self(q)) } }
                if closed { p.closeSubpath() }
            }
        }
    }

    private func draw(_ ctx: inout GraphicsContext, _ size: CGSize) {
        guard let img = model.image else { return }
        let s = Map(camera: camera, size: size), o = s(.zero)
        let sheet = CGRect(x: o.x, y: o.y, width: img.size.width * camera.k, height: img.size.height * camera.k)
        ctx.fill(Path(sheet), with: .color(.white))
        ctx.draw(Image(uiImage: img), in: sheet)

        let later = model.step != .rooms
        for r in model.rooms where r.id != model.draft?.id {
            let c = later ? TraceColors.blue : model.state(r) == .off ? TraceColors.orange : TraceColors.green
            area(&ctx, s, r.traced.corners, c, fill: later ? 0.07 : 0.17, line: later ? 1.5 : 2, alpha: later ? 0.55 : 1)
            zones(&ctx, s, r.traced.zones, c)
        }
        if model.draft == nil, model.overview || model.ask != nil {
            for (i, p) in model.proposals.enumerated() {
                if let a = model.ask, a.proposal != i { continue }
                area(&ctx, s, p.corners, TraceColors.blue, fill: 0.17, line: 2, alpha: 1)
                if p.twoZones || model.ask != nil { zones(&ctx, s, p.zones, TraceColors.blue) }
            }
        }
        if later { openings(&ctx, s) }
        if let d = model.draft {
            if let pts = d.path { corners(&ctx, s, pts) } else { draft(&ctx, s, d) }
        }
        if !inLoupe {
            digits(&ctx, s)
            labels(&ctx, s)
        }
    }

    private func area(_ ctx: inout GraphicsContext, _ s: Map, _ c: [CGPoint], _ color: Color, fill: Double, line: CGFloat, alpha: Double) {
        let p = s.path(c)
        ctx.fill(p, with: .color(color.opacity(fill)))
        ctx.stroke(p, with: .color(color.opacity(alpha)), style: StrokeStyle(lineWidth: line, lineJoin: .round))
    }

    private func zones(_ ctx: inout GraphicsContext, _ s: Map, _ z: [TracedZone]?, _ c: Color) {
        for z in z ?? [] where z.corners.count >= 3 {
            ctx.fill(s.path(z.corners), with: .color(c.opacity(0.14)))
            ctx.stroke(s.path(z.corners), with: .color(c), style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
        }
    }

    private func line(_ ctx: inout GraphicsContext, _ a: CGPoint, _ b: CGPoint, _ color: Color, _ style: StrokeStyle) {
        var p = Path()
        p.move(to: a)
        p.addLine(to: b)
        ctx.stroke(p, with: .color(color), style: style)
    }

    private func dot(_ ctx: inout GraphicsContext, _ p: CGPoint, _ r: CGFloat, on: Bool = false) {
        let e = Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
        ctx.fill(e, with: .color(on ? TraceColors.blue : .white))
        ctx.stroke(e, with: .color(on ? .white : TraceColors.blue), lineWidth: 2.2)
    }

    // MARK: Комната в работе

    private func draft(_ ctx: inout GraphicsContext, _ s: Map, _ d: DevPlanTraceModel.Draft) {
        let sh = d.shape
        guard sh.count >= 3 else { return }
        area(&ctx, s, sh.corners, TraceColors.blue, fill: 0.17, line: 2.5, alpha: 1)
        zones(&ctx, s, d.zones, TraceColors.blue)
        // двигаемые стороны: прилипли — зелёные
        var hot: [Int] = []
        switch model.active {
        case .wall(let i)?: hot = [i]
        case .corner(let i)?: hot = i < sh.count ? [sh.prev(i), i] : []
        case nil: break
        }
        for i in hot where i < sh.count {
            let w = sh.wall(i)
            line(&ctx, s(w.a), s(w.b), model.activeSnapped ? TraceColors.green : TraceColors.blue, StrokeStyle(lineWidth: 4, lineCap: .round))
        }
        guard !inLoupe else { return }
        for i in sh.corners.indices {
            let w = sh.wall(i), a = s(w.a), b = s(w.b)
            if hypot(b.x - a.x, b.y - a.y) >= 56 {
                var c = ctx
                c.translateBy(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                c.rotate(by: .radians(Double(atan2(b.y - a.y, b.x - a.x))))
                let on = model.active == .wall(i) || model.bubble == .wall(i)
                let r = CGRect(x: -15, y: -5, width: 30, height: 10), p = Path(roundedRect: r, cornerRadius: 5)
                if on { c.fill(Path(roundedRect: r.insetBy(dx: -6, dy: -6), cornerRadius: 11), with: .color(TraceColors.blue.opacity(0.25))) }
                c.fill(p, with: .color(on ? TraceColors.blue : .white))
                c.stroke(p, with: .color(on ? .white : TraceColors.blue), lineWidth: 2)
            }
            if !model.isFlat(sh, i) {
                let on = model.active == .corner(i) || model.bubble == .corner(i)
                dot(&ctx, a, on ? 10 : 6.5, on: on)
            }
        }
    }

    /// «По углам»: крестик в центре, план двигается под ним.
    private func corners(_ ctx: inout GraphicsContext, _ s: Map, _ pts: [CGPoint]) {
        guard let x = model.cross else { return }
        let q = s(x.point), tint = x.snapped ? TraceColors.green : TraceColors.blue
        if pts.count >= 2 {
            ctx.fill(s.path(pts + [x.point]), with: .color(TraceColors.blue.opacity(0.12)))
            ctx.stroke(s.path(pts, closed: false), with: .color(TraceColors.blue), lineWidth: 2.5)
        }
        if let l = pts.last {
            let a = s(l)
            line(&ctx, a, q, TraceColors.blue, StrokeStyle(lineWidth: 2.5, dash: [6, 4]))
            if hypot(a.x - q.x, a.y - q.y) > 40 {
                plaque(&ctx, TraceText.length(TraceGeometry.dist(l, x.point) * model.mm, model.units), at: CGPoint(x: (a.x + q.x) / 2, y: (a.y + q.y) / 2 + 18))
            }
        }
        for c in pts { dot(&ctx, s(c), 6.5) }
        let ring = Path(ellipseIn: CGRect(x: q.x - 18, y: q.y - 18, width: 36, height: 36))
        if x.snapped { ctx.fill(ring, with: .color(tint.opacity(0.25))) }
        ctx.stroke(ring, with: .color(tint), lineWidth: 2)
        line(&ctx, CGPoint(x: q.x - 24, y: q.y), CGPoint(x: q.x + 24, y: q.y), tint, StrokeStyle(lineWidth: 1.5))
        line(&ctx, CGPoint(x: q.x, y: q.y - 24), CGPoint(x: q.x, y: q.y + 24), tint, StrokeStyle(lineWidth: 1.5))
    }

    private func plaque(_ ctx: inout GraphicsContext, _ text: String, at p: CGPoint) {
        let t = ctx.resolve(Text(text).font(.system(size: 12, weight: .bold).monospacedDigit()).foregroundColor(.white))
        let m = t.measure(in: CGSize(width: 200, height: 40))
        ctx.fill(Path(roundedRect: CGRect(x: p.x - m.width / 2 - 8, y: p.y - 12, width: m.width + 16, height: 24), cornerRadius: 8), with: .color(.black.opacity(0.82)))
        ctx.draw(t, at: p)
    }

    // MARK: Двери и окна

    private func openings(_ ctx: inout GraphicsContext, _ s: Map) {
        var seen = Set<UUID>()
        for (ri, r) in model.rooms.enumerated() {
            for o in r.traced.openings where !seen.contains(o.id) {
                if let p = o.pairId { seen.insert(p) }
                if let e = model.ends(ri, o) { opening(&ctx, s, ri, o, e.a, e.b) }
            }
        }
        if let d = model.drawing, d.room < model.rooms.count {
            let w = RoomShape(corners: model.rooms[d.room].traced.corners).wall(d.wall), u = TraceGeometry.unit(w.a, w.b)
            line(&ctx, s(TraceGeometry.add(w.a, u, d.a)), s(TraceGeometry.add(w.a, u, d.b)), TraceColors.opening(model.tool.rawValue), StrokeStyle(lineWidth: 7))
        }
    }

    /// Проём — на всю толщину стены; у двери полотно и дуга, куда открывается.
    private func opening(_ ctx: inout GraphicsContext, _ s: Map, _ ri: Int, _ o: TracedOpening, _ a: CGPoint, _ b: CGPoint) {
        let inn = TraceGeometry.inward(model.rooms[ri].traced.corners, o.wallIndex), t = model.thickness(ri, o)
        let color = TraceColors.opening(o.kind), sel = model.selected.map { $0.opening == o.id || $0.opening == o.pairId } ?? false
        let a2 = TraceGeometry.add(a, inn, -t), b2 = TraceGeometry.add(b, inn, -t), band = s.path([a, b, b2, a2])
        switch o.kind {
        case "opening":
            ctx.fill(band, with: .color(.white.opacity(0.7)))
            ctx.stroke(band, with: .color(color), style: StrokeStyle(lineWidth: sel ? 2.5 : 1.8, dash: [4, 3]))
        case "window":
            ctx.fill(band, with: .color(.white))
            ctx.stroke(band, with: .color(color), lineWidth: sel ? 3 : 2)
            line(&ctx, s(TraceGeometry.add(a, inn, -t / 2)), s(TraceGeometry.add(b, inn, -t / 2)), color, StrokeStyle(lineWidth: 1.5))
        default:
            ctx.fill(band, with: .color(color.opacity(sel ? 1 : 0.9)))
            let w = model.swing(ri, o), n = CGVector(dx: inn.dx * CGFloat(w.side), dy: inn.dy * CGFloat(w.side))
            let p = w.side > 0 ? a : a2, q = w.side > 0 ? b : b2, l = TraceGeometry.dist(p, q)
            if model.isDouble(o) {
                leaf(&ctx, s, p, q, n, l / 2, color, sel)
                leaf(&ctx, s, q, p, n, l / 2, color, sel)
            } else if w.end == 0 {
                leaf(&ctx, s, p, q, n, l, color, sel)
            } else {
                leaf(&ctx, s, q, p, n, l, color, sel)
            }
        }
        if sel, !inLoupe { dot(&ctx, s(a), 7); dot(&ctx, s(b), 7) }
    }

    private func leaf(_ ctx: inout GraphicsContext, _ s: Map, _ hinge: CGPoint, _ far: CGPoint, _ n: CGVector, _ len: Double, _ color: Color, _ sel: Bool) {
        let u = TraceGeometry.unit(hinge, far)
        let arc = (0...18).map { k -> CGPoint in
            let f = Double(k) / 36 * Double.pi
            return TraceGeometry.add(TraceGeometry.add(hinge, n, len * cos(f)), u, len * sin(f))
        }
        ctx.stroke(s.path(arc, closed: false), with: .color(color.opacity(0.8)), lineWidth: sel ? 2 : 1.3)
        line(&ctx, s(hinge), s(arc[0]), color, StrokeStyle(lineWidth: sel ? 4 : 2.5, lineCap: .round))
    }

    // MARK: Цифры и подписи

    private func digitFrame(_ l: AreaLabel, _ s: Map) -> CGRect {
        let h = CGFloat(l.heightPx) * camera.k, p = s(l.point)
        let w = h * 0.62 * CGFloat(TraceText.plan(l.value).count)
        return CGRect(x: p.x - w / 2 - 5, y: p.y - h / 2 - 4, width: w + 10, height: h + 8)
    }

    /// Пунктир вокруг цифры — ещё не обведено.
    private func digits(_ ctx: inout GraphicsContext, _ s: Map) {
        guard model.step == .rooms, !model.loading else { return }
        let next = model.nextLabel?.id, own = Set(model.draft?.labelIds ?? [])
        let asked = Set(model.ask.map { model.proposals[$0.proposal].labelIds } ?? []), lost = Set(model.notFound.map(\.id))
        for l in model.undone {
            let mine = own.contains(l.id) || asked.contains(l.id)
            if model.overview, !mine, !lost.contains(l.id) { continue }
            let hot = mine || (model.draft == nil && !model.overview && l.id == next), r = digitFrame(l, s)
            let p = Path(roundedRect: r, cornerRadius: min(8, r.height / 2.5))
            if hot { ctx.fill(p, with: .color(TraceColors.blue.opacity(0.13))) }
            ctx.stroke(p, with: .color(TraceColors.blue.opacity(hot ? 1 : 0.7)), style: StrokeStyle(lineWidth: hot ? 1.5 : 1, dash: [3, 2.5]))
        }
    }

    private struct Tag {
        var name: String
        var area: String
        var type: RoomType
        var color: Color
        var ids: [UUID]
        var poly: [CGPoint]
        var off = false

        var nameText: Text { Text(name).font(.system(size: 12, weight: .bold)).foregroundColor(.black) }
        var areaText: Text {
            Text(area).font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundColor(off ? TraceColors.orange : Color(white: 0.35))
        }
    }

    private var tags: [Tag] {
        guard model.draft == nil, model.ask == nil else { return [] }
        var out: [Tag] = []
        if model.overview {
            for p in model.proposals {
                out.append(Tag(name: p.name ?? p.type.shortTitle, area: TraceText.m2(model.planM2(p.labelIds) ?? model.areaM2(p.corners)) + " м²",
                               type: p.type, color: TraceColors.blue, ids: p.labelIds, poly: p.corners))
            }
        }
        for r in model.rooms {
            let bad = model.state(r) == .off, off = bad && r.entry.planAccepted != true
            let c = model.step != .rooms ? TraceColors.blue : bad ? TraceColors.orange : TraceColors.green
            let a = off ? "\(TraceText.m2(model.areaM2(r.traced.corners))) из \(TraceText.plan(r.entry.planM2 ?? 0))" : TraceText.m2(model.shown(r)) + " м²"
            out.append(Tag(name: r.entry.name, area: model.needsLength ? "" : a, type: r.entry.type, color: c, ids: r.traced.labels, poly: r.traced.corners, off: off))
        }
        return out
    }

    /// Плашка комнаты встаёт на место цифры плана; тесно — короче: имя и площадь → площадь → значок (§8.1).
    private func labels(_ ctx: inout GraphicsContext, _ s: Map) {
        let tags = self.tags, mine = Set(tags.flatMap(\.ids))
        var busy = model.labels.filter { !mine.contains($0.id) && $0.isRoom }.map { digitFrame($0, s) }
        // «Двери и окна»: плашка не закрывает проём, створку и дугу (макет 0.7.4 §8, ревью п. 8)
        let gaps = openingFrames(s)
        busy += gaps.bands + gaps.arcs
        // мелким комнатам деваться некуда — ставим их первыми
        for t in tags.sorted(by: { DevPlanMask.polygonAreaPx($0.poly) < DevPlanMask.polygonAreaPx($1.poly) }) {
            let own = t.ids.compactMap { id in model.labels.first { $0.id == id } }.sorted { $0.value > $1.value }
            for (i, l) in own.enumerated() { ctx.fill(Path(roundedRect: digitFrame(l, s), cornerRadius: 6), with: .color(.white.opacity(i == 0 ? 0.85 : 0.7))) }
            let roomy = TraceGeometry.roomiest(t.poly), poly = t.poly.map { s($0) }
            let spots = [s(own.first?.point ?? roomy), s(roomy)]
            // место цифры занято соседней плашкой — другое место в своей комнате, ближе к цифре
            let box = poly.reduce(CGRect.null) { $0.union(CGRect(x: $1.x, y: $1.y, width: 0, height: 0)) }
            var spare: [CGPoint] = []
            for i in 1..<8 { for j in 1..<12 { spare.append(CGPoint(x: box.minX + box.width * CGFloat(i) / 8, y: box.minY + box.height * CGFloat(j) / 12)) } }
            spare.sort { TraceGeometry.dist($0, spots[0]) < TraceGeometry.dist($1, spots[0]) }
            var frame: CGRect?, short = 2
            search: for mode in 0..<3 {
                let w = width(&ctx, t, mode)
                for (i, c) in (spots + (mode < 2 || !gaps.bands.isEmpty ? spare : [])).enumerated() {
                    let r = CGRect(x: c.x - w / 2, y: c.y - 17, width: w, height: 34)
                    if inside(r, poly) >= (i < 2 ? 0.67 : 0.95), !busy.contains(where: { $0.insetBy(dx: -4, dy: -4).intersects(r) }) {
                        frame = r
                        short = mode
                        break search
                    }
                }
            }
            // совсем тесно — значок там, где он меньше всего закрывает, чтобы комната не осталась без подписи
            func icon(_ c: CGPoint) -> CGRect { CGRect(x: c.x - 17, y: c.y - 17, width: 34, height: 34) }
            func hidden(_ r: CGRect) -> CGFloat {
                func cut(_ b: CGRect) -> CGFloat { let i = b.intersection(r); return i.isNull ? 0 : i.width * i.height }
                return gaps.bands.map(cut).reduce(0, +) * 4 + gaps.arcs.map(cut).reduce(0, +) + CGFloat(1 - inside(r, poly)) * 2500
            }
            let r = frame ?? (gaps.bands.isEmpty ? icon(spots[0]) : (spots + spare).map(icon).min { hidden($0) < hidden($1) } ?? icon(spots[0]))
            label(&ctx, t, short, r)
            busy.append(r)
        }
        guard model.step == .rooms else { return }
        // вентшахты — серым, в комнаты и площадь не входят
        for z in model.analysis?.shafts ?? [] where z.count >= 3 {
            let xs = z.map { s($0).x }, c = s(DevPlanOCR.centroid(z)), r = CGRect(x: c.x - 18, y: c.y - 7, width: 36, height: 14)
            guard (xs.max() ?? 0) - (xs.min() ?? 0) > 30, !busy.contains(where: { $0.intersects(r) }) else { continue }
            ctx.draw(Text("шахта").font(.system(size: 10, weight: .medium)).foregroundColor(Color(white: 0.45)), at: c)
        }
    }

    /// Где на экране проёмы (на всю толщину стены) и куда открываются двери.
    private func openingFrames(_ s: Map) -> (bands: [CGRect], arcs: [CGRect]) {
        guard model.step != .rooms else { return ([], []) }
        func box(_ c: [CGPoint]) -> CGRect { c.map { s($0) }.reduce(CGRect.null) { $0.union(CGRect(x: $1.x, y: $1.y, width: 0.1, height: 0.1)) } }
        var seen = Set<UUID>(), bands: [CGRect] = [], arcs: [CGRect] = []
        for (ri, r) in model.rooms.enumerated() {
            for o in r.traced.openings where !seen.contains(o.id) {
                if let p = o.pairId { seen.insert(p) }
                guard let e = model.ends(ri, o) else { continue }
                let inn = TraceGeometry.inward(r.traced.corners, o.wallIndex), t = model.thickness(ri, o)
                let a2 = TraceGeometry.add(e.a, inn, -t), b2 = TraceGeometry.add(e.b, inn, -t)
                bands.append(box([e.a, e.b, a2, b2]))
                guard o.kind == "door" else { continue }
                let w = model.swing(ri, o), n = CGVector(dx: inn.dx * CGFloat(w.side), dy: inn.dy * CGFloat(w.side))
                let p = w.side > 0 ? e.a : a2, q = w.side > 0 ? e.b : b2, l = TraceGeometry.dist(p, q) / (model.isDouble(o) ? 2 : 1)
                arcs.append(box([p, q, TraceGeometry.add(p, n, l), TraceGeometry.add(q, n, l)]))
            }
        }
        return (bands, arcs)
    }

    /// Доля плашки внутри контура.
    private func inside(_ r: CGRect, _ poly: [CGPoint]) -> Double {
        var n = 0
        for i in 0..<9 {
            for j in 0..<5 {
                let p = CGPoint(x: r.minX + r.width * (CGFloat(i) + 0.5) / 9, y: r.minY + r.height * (CGFloat(j) + 0.5) / 5)
                if DevPlanOCR.pointInPolygon(p, poly) { n += 1 }
            }
        }
        return Double(n) / 45
    }

    /// 0 — имя и площадь, 1 — только площадь, 2 — значок.
    private func width(_ ctx: inout GraphicsContext, _ t: Tag, _ mode: Int) -> CGFloat {
        if mode == 2 || (mode == 1 && t.area.isEmpty) { return 34 }
        let big = CGSize(width: 400, height: 40), a = ctx.resolve(t.areaText).measure(in: big).width
        // «Прихожая-коридор» целиком — 150 pt
        return min(150, (mode == 0 ? max(a, ctx.resolve(t.nameText).measure(in: big).width) : a) + 22 + iconWidth(t))
    }

    private func iconWidth(_ t: Tag) -> CGFloat { t.type == .kitchenLiving ? 24 : 16 }

    private func iconSize(_ t: Tag, _ z: CGSize) -> CGSize {
        let k = min(16 / max(z.height, 1), iconWidth(t) / max(z.width, 1))
        return CGSize(width: z.width * k, height: z.height * k)
    }

    private func label(_ ctx: inout GraphicsContext, _ t: Tag, _ mode: Int, _ r: CGRect) {
        var sh = ctx
        sh.addFilter(.shadow(color: .black.opacity(0.22), radius: 4, y: 1.5))
        sh.fill(Path(roundedRect: r, cornerRadius: 12), with: .color(.white))
        var icon = ctx.resolve(Image(uiImage: t.type.iconImage(40)).renderingMode(.template))
        icon.shading = .color(t.color)
        let z = iconSize(t, icon.size), wide = iconWidth(t)
        ctx.draw(icon, in: CGRect(x: (mode == 2 ? r.midX : r.minX + 8 + wide / 2) - z.width / 2, y: r.midY - z.height / 2, width: z.width, height: z.height))
        guard mode < 2 else { return }
        let x = r.minX + 12 + wide, w = r.width - 17 - wide
        if mode == 1 {
            ctx.draw(t.areaText, at: CGPoint(x: x, y: r.midY), anchor: .leading)
        } else if t.area.isEmpty {
            ctx.draw(t.nameText, in: CGRect(x: x, y: r.midY - 7.5, width: w, height: 15))
        } else {
            ctx.draw(t.nameText, in: CGRect(x: x, y: r.minY + 3, width: w, height: 15))
            ctx.draw(t.areaText, in: CGRect(x: x, y: r.minY + 17, width: w, height: 14))
        }
    }
}

// MARK: - Пальцы

/// Один палец — тянуть стену, угол, край проёма или план; два — приблизить. Своя вьюха вместо жестов SwiftUI:
/// нужны точка касания до движения, второй палец и прерывание системой.
struct TraceTouchPad: UIViewRepresentable {
    let model: DevPlanTraceModel

    func makeUIView(context: Context) -> PadView {
        let v = PadView()
        v.model = model
        v.isMultipleTouchEnabled = true
        v.backgroundColor = .clear
        v.isAccessibilityElement = true
        v.accessibilityLabel = "План"
        v.accessibilityIdentifier = "trace.plan"
        v.accessibilityTraits = .allowsDirectInteraction
        return v
    }

    func updateUIView(_ v: PadView, context: Context) { v.model = model }

    final class PadView: UIView {
        weak var model: DevPlanTraceModel?
        private var first: UITouch?
        private var pair: [UITouch] = []
        private var start: CGFloat = 1
        /// После щипка оставшийся палец ничего не двигает, пока не поднимут оба.
        private var blocked = false

        private func span() -> (CGFloat, CGPoint) {
            let p = pair[0].location(in: self), q = pair[1].location(in: self)
            return (max(hypot(p.x - q.x, p.y - q.y), 20), CGPoint(x: (p.x + q.x) / 2, y: (p.y + q.y) / 2))
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let model else { return }
            for t in touches where !blocked && pair.isEmpty {
                if let f = first {
                    guard !model.holding else { continue }
                    pair = [f, t]
                    first = nil
                    let s = span()
                    start = s.0
                    model.pinchBegan(s.1)
                } else {
                    first = t
                    model.touchDown(t.location(in: self), t.timestamp)
                }
            }
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let model else { return }
            if pair.count == 2 {
                let s = span()
                model.pinchMoved(s.0 / start, s.1)
            } else if let f = first, touches.contains(f) {
                model.touchMove(f.location(in: self), f.timestamp)
            }
        }

        private func finish(_ touches: Set<UITouch>, _ event: UIEvent?, cancelled: Bool) {
            guard let model else { return }
            if pair.contains(where: { touches.contains($0) }) {
                model.pinchEnded()
                pair = []
                blocked = true
            } else if let f = first, touches.contains(f) {
                if cancelled { model.touchCancel() } else { model.touchUp(f.location(in: self), f.timestamp) }
                first = nil
            }
            let left = (event?.allTouches ?? []).filter { $0.phase != .ended && $0.phase != .cancelled && $0.view === self }
            if left.isEmpty { blocked = false }
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { finish(touches, event, cancelled: false) }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { finish(touches, event, cancelled: true) }
    }
}
