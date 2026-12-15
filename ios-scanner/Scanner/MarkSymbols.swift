import SwiftUI

/// Линии условного значка метки. Один набор для экрана, PDF и DXF.
/// Локальные координаты (точки экрана): x — вдоль стены вправо (если смотреть изнутри),
/// y — от внутренней грани стены в комнату.
enum MarkPrim {
    case poly([CGPoint], closed: Bool, fill: Bool)
    case circle(CGPoint, CGFloat, fill: Bool)
    /// Текст: буква или число — по центру точки; label — подпись, растёт от стены в комнату.
    case text(String, CGPoint, CGFloat, label: Bool)

    func moved(_ d: CGPoint) -> MarkPrim {
        switch self {
        case let .poly(pts, closed, fill): return .poly(pts.map { $0 + d }, closed: closed, fill: fill)
        case let .circle(c, r, fill): return .circle(c + d, r, fill: fill)
        case let .text(s, at, size, label): return .text(s, at + d, size, label: label)
        }
    }
}

enum MarkSymbol {
    /// Вид значка — от него зависит рисунок и строка «Условных обозначений».
    enum Kind: String, CaseIterable, Identifiable {
        case outlet, outletPower, outletData, lightSwitch, lightCeiling, lightWall
        case radiator, riser, water, panel, vent, ac, other
        var id: String { rawValue }

        var title: String {
            switch self {
            case .outlet: return "Розетка"
            case .outletPower: return "Розетка силовая"
            case .outletData: return "Интернет, ТВ"
            case .lightSwitch: return "Выключатель"
            case .lightCeiling: return "Свет на потолке"
            case .lightWall: return "Свет на стене"
            case .radiator: return "Батарея"
            case .riser: return "Стояк, труба"
            case .water: return "Вывод воды, слив"
            case .panel: return "Щиток"
            case .vent: return "Вентканал"
            case .ac: return "Кондиционер"
            case .other: return "Другое"
            }
        }

        /// Метка-образец для легенды.
        var sample: Mark {
            var m = Mark(roomId: UUID(), type: .other)
            switch self {
            case .outlet: m.type = .outlet
            case .outletPower: m.type = .outlet; m.variant = "power"
            case .outletData: m.type = .outlet; m.variant = "data"
            case .lightSwitch: m.type = .lightSwitch
            case .lightCeiling: m.type = .light; m.surface = "ceiling"
            case .lightWall: m.type = .light
            case .radiator: m.type = .radiator; m.tape = ["width": 800, "sizeHeight": 500]
            case .riser: m.type = .riser; m.variant = "water"
            case .water: m.type = .water; m.variant = "cold"
            case .panel: m.type = .panel
            case .vent: m.type = .vent; m.variant = "duct"
            case .ac: m.type = .vent; m.variant = "ac"
            case .other: m.type = .other
            }
            return m
        }
    }

    static func kind(_ m: Mark) -> Kind {
        switch m.type {
        case .outlet: return m.variant == "power" ? .outletPower : m.variant == "data" ? .outletData : .outlet
        case .lightSwitch: return .lightSwitch
        case .light: return m.onCeiling ? .lightCeiling : .lightWall
        case .radiator: return .radiator
        case .riser: return .riser
        case .water: return .water
        case .panel: return .panel
        case .vent: return m.variant == "ac" ? .ac : .vent
        case .other: return .other
        }
    }

    struct Glyph {
        var prims: [MarkPrim] = []
        /// Пунктир (батарея без размера) и жирная линия (стояк).
        var dashed = false
        var heavy = false
        /// Середина значка — для выделения и попадания пальцем.
        var center = CGPoint(x: 0, y: 5)
    }

    /// Линии значка в локальных координатах.
    /// width — длина батареи, radius — радиус стояка, off — отступ стояка от стены (всё в точках);
    /// free — значок стоит в самой точке (потолок, пол), а не у стены;
    /// exact — батарея и стояк в настоящем размере, без «не меньше 14 точек» (чертёж DXF).
    static func shape(_ m: Mark, width w: CGFloat = 14, radius r: CGFloat = 3.5, off: CGFloat = 0,
                      free: Bool = false, exact: Bool = false) -> Glyph {
        var s = Glyph()
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        func line(_ a: CGPoint, _ b: CGPoint) { s.prims.append(.poly([a, b], closed: false, fill: false)) }
        func rect(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat) {
            s.prims.append(.poly([pt(x0, y0), pt(x1, y0), pt(x1, y1), pt(x0, y1)], closed: true, fill: false))
        }
        func cross(_ c: CGPoint, _ d: CGFloat) {
            line(pt(c.x - d, c.y - d), pt(c.x + d, c.y + d))
            line(pt(c.x + d, c.y - d), pt(c.x - d, c.y + d))
        }
        let k = kind(m)
        switch k {
        case .outlet, .outletPower:
            // полукруг: диаметр на грани стены, дуга в комнату
            var arc: [CGPoint] = []
            for i in 0...12 {
                let a = CGFloat.pi * CGFloat(i) / 12
                arc.append(pt(-4 * cos(a), 4 * sin(a)))
            }
            s.prims.append(.poly(arc, closed: true, fill: k == .outletPower))
            if m.count > 1 { s.prims.append(.text("\(m.count)", pt(8, 7), 7, label: false)) }
            s.center = pt(0, 2)
        case .outletData:
            s.prims.append(.poly([pt(-4, 0), pt(4, 0), pt(0, 6)], closed: true, fill: false))
            if m.count > 1 { s.prims.append(.text("\(m.count)", pt(8, 7), 7, label: false)) }
            s.center = pt(0, 2.5)
        case .lightSwitch:
            s.prims.append(.circle(pt(0, 4.5), 2.2, fill: false))
            line(pt(1.6, 6.1), pt(5.5, 10))
            line(pt(4, 11.5), pt(7, 8.5))
            if m.count > 1 { s.prims.append(.text("\(m.count)", pt(-7, 8), 7, label: false)) }
            s.center = pt(2, 6)
        case .lightCeiling:
            s.prims.append(.circle(pt(0, 5), 5, fill: false))
            cross(pt(0, 5), 3.5)
        case .lightWall:
            line(pt(0, 0), pt(0, 2))
            s.prims.append(.circle(pt(0, 6), 4, fill: false))
            cross(pt(0, 6), 2.8)
            s.center = pt(0, 6)
        case .radiator:
            let h = (exact ? max(w, 1) : max(w, 14)) / 2
            rect(-h, 1.5, h, 5.5)
            var x = -h + 3
            while x < h - 1 {
                line(pt(x, 1.5), pt(x, 5.5))
                x += 3
            }
            s.dashed = !m.sized
            s.center = pt(0, 3.5)
        case .riser:
            let rr = exact ? max(r, 0.2) : max(r, 3.5)
            let cy = max(off, exact ? rr : rr + 2)
            s.prims.append(.circle(pt(0, cy), rr, fill: false))
            if !m.letter.isEmpty { s.prims.append(.text(m.letter, pt(rr + 5, cy), 7, label: false)) }
            s.heavy = true
            s.center = pt(0, cy)
        case .water:
            if !free { line(pt(0, 0), pt(0, 2.6)) }
            s.prims.append(.circle(pt(0, 5), 2.4, fill: false))
            if !m.letter.isEmpty { s.prims.append(.text(m.letter, pt(6, 6.5), 6.5, label: false)) }
        case .panel:
            rect(-7, 1, 7, 6)
            s.prims.append(.poly([pt(-7, 6), pt(7, 6), pt(7, 1)], closed: true, fill: true))
            s.center = pt(0, 3.5)
        case .vent:
            rect(-4, 1, 4, 9)
            line(pt(-4, 1), pt(4, 9))
            line(pt(4, 1), pt(-4, 9))
        case .ac:
            rect(-7, 1, 7, 6)
            line(pt(-5, 2.7), pt(5, 2.7))
            line(pt(-5, 4.3), pt(5, 4.3))
            s.center = pt(0, 3.5)
        case .other:
            s.prims.append(.poly([pt(0, 2), pt(4, 6), pt(0, 10), pt(-4, 6)], closed: true, fill: false))
            let label = String((m.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(10))
            if !label.isEmpty { s.prims.append(.text(label, pt(0, 12), 6.5, label: true)) }
            s.center = pt(0, 6)
        }
        if free {
            // значок стоит в самой точке: середина значка — в начале координат
            let d = CGPoint(x: -s.center.x, y: -s.center.y)
            s.prims = s.prims.map { $0.moved(d) }
            s.center = .zero
        }
        return s
    }

    /// Куда и как значок ложится на экран.
    struct Placement {
        var origin: CGPoint
        var ux: CGPoint
        var uy: CGPoint
        var shape: Glyph

        func map(_ p: CGPoint) -> CGPoint { origin + ux * p.x + uy * p.y }
        var center: CGPoint { map(shape.center) }
    }

    static func placement(_ pm: PlanMark, frame: PlanFrame) -> Placement {
        if pm.free {
            return Placement(origin: frame.P(pm.point), ux: CGPoint(x: 1, y: 0), uy: CGPoint(x: 0, y: 1),
                             shape: shape(pm.mark, free: true))
        }
        let k = frame.k
        let o = frame.P(pm.base)
        var ux = frame.P(pm.base + pm.u) - o
        ux = ux * (1 / max(ux.length, 0.0001))
        var uy = frame.P(pm.base + pm.inward) - o
        uy = uy * (1 / max(uy.length, 0.0001))
        let s = shape(pm.mark, width: CGFloat(pm.mark.width) * k, radius: CGFloat(pm.mark.diameter) * k / 2,
                      off: CGFloat(pm.offset) * k)
        return Placement(origin: o + uy * (frame.wallLineWidth / 2), ux: ux, uy: uy, shape: s)
    }

    /// Расстояние от пальца до значка (у батареи — до её полосы вдоль стены).
    static func hitDistance(_ pm: PlanMark, _ q: CGPoint, frame: PlanFrame) -> CGFloat {
        let pl = placement(pm, frame: frame)
        let c = pl.center
        guard !pm.free, pm.mark.type == .radiator else { return hypot(q.x - c.x, q.y - c.y) }
        let half = max(CGFloat(pm.mark.width) * frame.k, 14) / 2
        let t = min(max((q.x - c.x) * pl.ux.x + (q.y - c.y) * pl.ux.y, -half), half)
        return hypot(q.x - (c.x + pl.ux.x * t), q.y - (c.y + pl.ux.y * t))
    }

    /// Нарисовать значок метки на плане.
    static func draw(_ pm: PlanMark, ctx: inout GraphicsContext, frame: PlanFrame, color: Color,
                     selected: Bool, removed: Bool) {
        let pl = placement(pm, frame: frame)
        let orange = Color(red: 0.95, green: 0.62, blue: 0.20)
        if selected {
            let c = pl.center
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - 11, y: c.y - 11, width: 22, height: 22)),
                     with: .color(orange.opacity(0.35)))
        }
        let ink: Color = selected ? orange : removed ? Color.gray.opacity(0.7) : color
        draw(pl, ctx: &ctx, color: ink, lineWidth: selected ? 1.8 : 1.2, dashed: removed)
    }

    static func draw(_ pl: Placement, ctx: inout GraphicsContext, color: Color, lineWidth: CGFloat, dashed: Bool = false) {
        let lw = pl.shape.heavy ? max(lineWidth, 1.8) : lineWidth
        let dash: [CGFloat] = dashed ? [2, 2] : pl.shape.dashed ? [3, 2] : []
        let style = StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round, dash: dash)
        for prim in pl.shape.prims {
            switch prim {
            case let .poly(pts, closed, fill):
                guard let first = pts.first else { continue }
                var path = Path()
                path.move(to: pl.map(first))
                for p in pts.dropFirst() { path.addLine(to: pl.map(p)) }
                if closed { path.closeSubpath() }
                if fill { ctx.fill(path, with: .color(color)) }
                ctx.stroke(path, with: .color(color), style: style)
            case let .circle(c, r, fill):
                let cc = pl.map(c)
                let path = Path(ellipseIn: CGRect(x: cc.x - r, y: cc.y - r, width: 2 * r, height: 2 * r))
                if fill { ctx.fill(path, with: .color(color)) }
                ctx.stroke(path, with: .color(color), style: style)
            case let .text(str, at, size, label):
                // подпись растёт от стены в комнату: ближний к стене край текста — у точки
                let anchor = label ? UnitPoint(x: 0.5 - 0.5 * pl.uy.x, y: 0.5 - 0.5 * pl.uy.y) : UnitPoint.center
                ctx.draw(Text(str).font(.system(size: size, weight: label ? .regular : .bold)).foregroundColor(color),
                         at: pl.map(at), anchor: anchor)
            }
        }
    }
}

/// Значок для «Условных обозначений» в PDF: кусочек стены сверху, значок под ним, в размере 1:1.
struct MarkLegendIcon: View {
    let kind: MarkSymbol.Kind

    var body: some View {
        Canvas { ctx, size in
            let m = kind.sample
            let free = m.onCeiling
            let ink = Color(white: 0.2)
            if !free {
                var wall = Path()
                wall.move(to: CGPoint(x: 0, y: 2))
                wall.addLine(to: CGPoint(x: size.width, y: 2))
                ctx.stroke(wall, with: .color(ink), lineWidth: 2.5)
            }
            let shape = MarkSymbol.shape(m, width: 22, radius: 4, off: 7, free: free)
            let origin = free ? CGPoint(x: size.width / 2, y: size.height / 2) : CGPoint(x: size.width / 2, y: 3.2)
            let pl = MarkSymbol.Placement(origin: origin, ux: CGPoint(x: 1, y: 0), uy: CGPoint(x: 0, y: 1), shape: shape)
            MarkSymbol.draw(pl, ctx: &ctx, color: ink, lineWidth: 1.2)
        }
        .frame(width: 34, height: 18)
    }
}

// MARK: - Цветные значки меток на плане, виде стены и в PDF (0.6.1)

/// Простые цветные кружки-пиктограммы для заказчика (план, вид стены, PDF).
/// Старый `MarkSymbol` выше остаётся нетронутым для DXF и будущего листа для бригады (этап 4).
enum MarkBadge {
    /// 13 собственных пиктограмм (координаты в системе ±7 для кружка r=11, масштаб r/11).
    enum GlyphKind {
        case outlet, port, lightSwitch, bulb, panel, fins, pipe, flame, drop, drain, grille, snow, tag
    }

    static func glyph(for m: Mark) -> GlyphKind {
        switch m.type {
        case .outlet: return m.variant == "data" ? .port : .outlet
        case .lightSwitch: return .lightSwitch
        case .light: return .bulb
        case .panel: return .panel
        case .radiator: return .fins
        case .riser: return m.variant == "gas" ? .flame : .pipe
        case .water: return m.variant == "drain" ? .drain : .drop
        case .vent: return m.variant == "ac" ? .snow : .grille
        case .other: return .tag
        }
    }

    /// Строка легенды (шторка «Обозначения» и правая колонка PDF) в порядке таблицы §2.
    enum LegendItem: String, CaseIterable, Identifiable {
        case outlet, outletPower, outletData, lightSwitch, lightCeiling, lightWall, panel
        case radiator
        case riserWater, riserSewer, riserHeat, riserGas
        case waterCold, waterHot, waterDrain
        case vent, ac, other

        var id: String { rawValue }

        var glyph: GlyphKind {
            switch self {
            case .outlet, .outletPower: return .outlet
            case .outletData: return .port
            case .lightSwitch: return .lightSwitch
            case .lightCeiling, .lightWall: return .bulb
            case .panel: return .panel
            case .radiator: return .fins
            case .riserWater, .riserSewer, .riserHeat: return .pipe
            case .riserGas: return .flame
            case .waterCold, .waterHot: return .drop
            case .waterDrain: return .drain
            case .vent: return .grille
            case .ac: return .snow
            case .other: return .tag
            }
        }

        var palette: MarkPalette {
            switch self {
            case .outlet, .outletPower, .outletData, .lightSwitch, .lightCeiling, .lightWall, .panel: return .elec
            case .radiator, .riserHeat, .waterHot: return .hot
            case .riserWater, .waterCold: return .cold
            case .riserSewer, .waterDrain: return .sewer
            case .riserGas: return .gas
            case .vent, .ac: return .air
            case .other: return .other
            }
        }

        /// Основное название в легенде.
        var title: String {
            switch self {
            case .outlet: return "Розетка"
            case .outletPower: return "Розетка"
            case .outletData: return "Интернет, ТВ"
            case .lightSwitch: return "Выключатель"
            case .lightCeiling: return "Свет на потолке"
            case .lightWall: return "Свет на стене (бра)"
            case .panel: return "Щиток"
            case .radiator: return "Батарея"
            case .riserWater, .riserSewer, .riserHeat, .riserGas: return "Стояк"
            case .waterCold, .waterHot: return "Вывод воды"
            case .waterDrain: return "Слив"
            case .vent: return "Вентканал"
            case .ac: return "Кондиционер"
            case .other: return "Другое"
            }
        }

        /// Слово-вариант в легенде (пишется жирным цветом группы).
        var word: String? {
            switch self {
            case .outletPower: return "силовая"
            case .outletData: return "интернет"
            case .riserWater: return "вода"
            case .riserSewer: return "канализ."
            case .riserHeat: return "отопл."
            case .riserGas: return "газ"
            case .waterCold: return "холодная"
            case .waterHot: return "горячая"
            case .waterDrain: return "слив"
            default: return nil
            }
        }

        static func of(_ m: Mark) -> LegendItem {
            switch m.type {
            case .outlet: return m.variant == "power" ? .outletPower : m.variant == "data" ? .outletData : .outlet
            case .lightSwitch: return .lightSwitch
            case .light: return m.onCeiling ? .lightCeiling : .lightWall
            case .panel: return .panel
            case .radiator: return .radiator
            case .riser:
                switch m.variant ?? "water" {
                case "sewer": return .riserSewer
                case "heating": return .riserHeat
                case "gas": return .riserGas
                default: return .riserWater
                }
            case .water:
                switch m.variant ?? "cold" {
                case "hot": return .waterHot
                case "drain": return .waterDrain
                default: return .waterCold
                }
            case .vent: return m.variant == "ac" ? .ac : .vent
            case .other: return .other
            }
        }
    }

    static func legendItems(in rooms: [PlanRoom]) -> [LegendItem] {
        let present = Set(rooms.flatMap { $0.marks.filter { !$0.mark.deleted }.map { LegendItem.of($0.mark) } })
        return LegendItem.allCases.filter { present.contains($0) }
    }

    // MARK: - Рисование одного кружка и 13 пиктограмм

    static func drawCircle(_ glyph: GlyphKind, palette: MarkPalette, at c: CGPoint, radius r: CGFloat,
                           bgColor: Color, ringPad: CGFloat, ctx: inout GraphicsContext,
                           opacity: Double = 1) {
        var g = ctx
        if opacity < 1 { g.opacity = opacity }
        let outer = Path(ellipseIn: CGRect(x: c.x - r - ringPad, y: c.y - r - ringPad,
                                           width: 2 * (r + ringPad), height: 2 * (r + ringPad)))
        g.fill(outer, with: .color(bgColor))
        let circle = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
        g.fill(circle, with: .color(palette.fill))
        g.translateBy(x: c.x, y: c.y)
        let sc = r / 11
        g.scaleBy(x: sc, y: sc)
        drawGlyph(glyph, ink: palette.ink, fill: palette.fill, ctx: &g)
    }

    static func drawGlyph(_ g: GlyphKind, ink: Color, fill: Color, ctx: inout GraphicsContext) {
        let stroke = StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round)
        func seg(_ a: CGPoint, _ b: CGPoint) -> Path {
            var p = Path(); p.move(to: a); p.addLine(to: b); return p
        }
        switch g {
        case .outlet:
            let box = Path(roundedRect: CGRect(x: -6.3, y: -6.3, width: 12.6, height: 12.6), cornerRadius: 2.4)
            ctx.stroke(box, with: .color(ink), style: stroke)
            ctx.fill(Path(ellipseIn: CGRect(x: -4.1, y: -4.1, width: 8.2, height: 8.2)), with: .color(ink))
            ctx.fill(Path(ellipseIn: CGRect(x: -1.8 - 1.1, y: -1.1, width: 2.2, height: 2.2)), with: .color(fill))
            ctx.fill(Path(ellipseIn: CGRect(x: 1.8 - 1.1, y: -1.1, width: 2.2, height: 2.2)), with: .color(fill))
        case .port:
            var p = Path()
            p.move(to: CGPoint(x: -5.6, y: -4.6))
            p.addLine(to: CGPoint(x: 5.6, y: -4.6))
            p.addLine(to: CGPoint(x: 5.6, y: 2))
            p.addLine(to: CGPoint(x: 2.6, y: 2))
            p.addLine(to: CGPoint(x: 2.6, y: 4.8))
            p.addLine(to: CGPoint(x: -2.6, y: 4.8))
            p.addLine(to: CGPoint(x: -2.6, y: 2))
            p.addLine(to: CGPoint(x: -5.6, y: 2))
            p.closeSubpath()
            ctx.stroke(p, with: .color(ink), style: stroke)
        case .lightSwitch:
            ctx.stroke(Path(roundedRect: CGRect(x: -5.8, y: -5.8, width: 11.6, height: 11.6), cornerRadius: 2),
                       with: .color(ink), style: stroke)
            ctx.fill(Path(roundedRect: CGRect(x: -2.4, y: -3.9, width: 4.8, height: 7.8), cornerRadius: 1),
                     with: .color(ink))
        case .bulb:
            ctx.fill(Path(ellipseIn: CGRect(x: -4.7, y: -6.6, width: 9.4, height: 9.4)), with: .color(ink))
            ctx.fill(Path(CGRect(x: -2.8, y: 0.4, width: 5.6, height: 3.0)), with: .color(ink))
            ctx.fill(Path(roundedRect: CGRect(x: -2.6, y: 4.4, width: 5.2, height: 2.0), cornerRadius: 0.8),
                     with: .color(ink))
        case .panel:
            ctx.stroke(Path(roundedRect: CGRect(x: -5, y: -6.4, width: 10, height: 12.8), cornerRadius: 1.5),
                       with: .color(ink), style: stroke)
            var p = Path()
            p.move(to: CGPoint(x: 1, y: -4.6))
            p.addLine(to: CGPoint(x: -2.4, y: 0.7))
            p.addLine(to: CGPoint(x: 0, y: 0.7))
            p.addLine(to: CGPoint(x: -1, y: 4.6))
            p.addLine(to: CGPoint(x: 2.4, y: -0.7))
            p.addLine(to: CGPoint(x: 0, y: -0.7))
            p.closeSubpath()
            ctx.fill(p, with: .color(ink))
        case .fins:
            for x in [-5.9, -2.7, 0.5, 3.7] as [CGFloat] {
                ctx.fill(Path(roundedRect: CGRect(x: x, y: -5.8, width: 2.2, height: 11.6), cornerRadius: 1.1),
                         with: .color(ink))
            }
        case .pipe:
            ctx.stroke(Path(ellipseIn: CGRect(x: -4.6, y: -4.6, width: 9.2, height: 9.2)),
                       with: .color(ink), style: StrokeStyle(lineWidth: 2.6))
        case .flame:
            var p = Path()
            p.move(to: CGPoint(x: 0.4, y: -6.8))
            p.addCurve(to: CGPoint(x: 4.6, y: 2.6),
                       control1: CGPoint(x: 3.6, y: -3.6), control2: CGPoint(x: 5.4, y: -0.6))
            p.addCurve(to: CGPoint(x: 0, y: 7.2),
                       control1: CGPoint(x: 4.6, y: 5.14), control2: CGPoint(x: 2.54, y: 7.2))
            p.addCurve(to: CGPoint(x: -4.6, y: 2.6),
                       control1: CGPoint(x: -2.54, y: 7.2), control2: CGPoint(x: -4.6, y: 5.14))
            p.addCurve(to: CGPoint(x: -2, y: -3.4),
                       control1: CGPoint(x: -5.2, y: 0.2), control2: CGPoint(x: -3.6, y: -2))
            p.addCurve(to: CGPoint(x: 0.2, y: -0.9),
                       control1: CGPoint(x: -1.6, y: -1.4), control2: CGPoint(x: -0.6, y: -0.6))
            p.addCurve(to: CGPoint(x: 0.4, y: -6.8),
                       control1: CGPoint(x: 1, y: -2.8), control2: CGPoint(x: 1, y: -5))
            p.closeSubpath()
            ctx.fill(p, with: .color(ink))
        case .drop:
            var p = Path()
            p.move(to: CGPoint(x: 0, y: -6.8))
            p.addCurve(to: CGPoint(x: 5, y: 2.1),
                       control1: CGPoint(x: 2.4, y: -3.4), control2: CGPoint(x: 5, y: -0.8))
            p.addCurve(to: CGPoint(x: 0, y: 7.1),
                       control1: CGPoint(x: 5, y: 4.86), control2: CGPoint(x: 2.76, y: 7.1))
            p.addCurve(to: CGPoint(x: -5, y: 2.1),
                       control1: CGPoint(x: -2.76, y: 7.1), control2: CGPoint(x: -5, y: 4.86))
            p.addCurve(to: CGPoint(x: 0, y: -6.8),
                       control1: CGPoint(x: -5, y: -0.8), control2: CGPoint(x: -2.4, y: -3.4))
            p.closeSubpath()
            ctx.fill(p, with: .color(ink))
        case .drain:
            ctx.stroke(Path(ellipseIn: CGRect(x: -5.8, y: -5.8, width: 11.6, height: 11.6)),
                       with: .color(ink), style: stroke)
            ctx.stroke(seg(CGPoint(x: -3.2, y: -2.2), CGPoint(x: 3.2, y: -2.2)), with: .color(ink), style: stroke)
            ctx.stroke(seg(CGPoint(x: -3.9, y: 0.2), CGPoint(x: 3.9, y: 0.2)), with: .color(ink), style: stroke)
            ctx.stroke(seg(CGPoint(x: -3.2, y: 2.6), CGPoint(x: 3.2, y: 2.6)), with: .color(ink), style: stroke)
        case .grille:
            ctx.stroke(Path(roundedRect: CGRect(x: -5.8, y: -5.8, width: 11.6, height: 11.6), cornerRadius: 1.6),
                       with: .color(ink), style: stroke)
            ctx.stroke(seg(CGPoint(x: -3.4, y: -2.4), CGPoint(x: 3.4, y: -2.4)), with: .color(ink), style: stroke)
            ctx.stroke(seg(CGPoint(x: -3.4, y: 0), CGPoint(x: 3.4, y: 0)), with: .color(ink), style: stroke)
            ctx.stroke(seg(CGPoint(x: -3.4, y: 2.4), CGPoint(x: 3.4, y: 2.4)), with: .color(ink), style: stroke)
        case .snow:
            var p = Path()
            p.move(to: CGPoint(x: 0, y: -6.6)); p.addLine(to: CGPoint(x: 0, y: 6.6))
            p.move(to: CGPoint(x: -5.7, y: -3.3)); p.addLine(to: CGPoint(x: 5.7, y: 3.3))
            p.move(to: CGPoint(x: -5.7, y: 3.3)); p.addLine(to: CGPoint(x: 5.7, y: -3.3))
            p.move(to: CGPoint(x: -1.8, y: -5.4)); p.addLine(to: CGPoint(x: 0, y: -3.6)); p.addLine(to: CGPoint(x: 1.8, y: -5.4))
            p.move(to: CGPoint(x: -1.8, y: 5.4)); p.addLine(to: CGPoint(x: 0, y: 3.6)); p.addLine(to: CGPoint(x: 1.8, y: 5.4))
            ctx.stroke(p, with: .color(ink), style: stroke)
        case .tag:
            var p = Path()
            p.move(to: CGPoint(x: -6, y: -1.2))
            p.addLine(to: CGPoint(x: -6, y: -6))
            p.addLine(to: CGPoint(x: -1.2, y: -6))
            p.addLine(to: CGPoint(x: 6, y: 1.2))
            p.addLine(to: CGPoint(x: 1.2, y: 6))
            p.closeSubpath()
            ctx.stroke(p, with: .color(ink), style: stroke)
            ctx.fill(Path(ellipseIn: CGRect(x: -3.6 - 1.1, y: -3.6 - 1.1, width: 2.2, height: 2.2)), with: .color(ink))
        }
    }

    // MARK: - Раскладка на плане: одиночные значки, пачки, батареи, слова-варианты

    struct Pack {
        let marks: [PlanMark]
        /// Видимые кружки (до 3 при >4 метках) и их центры на экране.
        let slots: [(pm: PlanMark, center: CGPoint)]
        /// Если меток > 4, центр четвёртого кружка «+N» и число N.
        let overflow: (center: CGPoint, count: Int)?
        /// Вдоль стены (для капсулы) и центр пачки.
        let center: CGPoint
        let ux: CGPoint
        let uy: CGPoint
        let capsuleLength: CGFloat
        let capsuleWidth: CGFloat
        /// Точки настоящих мест на линии стены (только для пачки из ≥2 меток).
        let wallDots: [(point: CGPoint, color: Color)]
        /// Полоса батареи (если одиночная батарея на стене).
        let radiatorHalfWidth: CGFloat?
        /// Охватывающий прямоугольник для проверки наложений и сдвига подписей.
        let bounds: CGRect

        /// Одиночный значок, сдвинутый вдоль стены, чтобы не лечь на соседний (угол комнаты):
        /// настоящее место остаётся точкой на стене.
        func shifted(by d: CGPoint, trueSpot: CGPoint, color: Color) -> Pack {
            Pack(marks: marks, slots: slots.map { ($0.pm, $0.center + d) }, overflow: overflow,
                 center: center + d, ux: ux, uy: uy, capsuleLength: capsuleLength, capsuleWidth: capsuleWidth,
                 wallDots: [(trueSpot, color)], radiatorHalfWidth: radiatorHalfWidth,
                 bounds: bounds.offsetBy(dx: d.x, dy: d.y))
        }
    }

    struct PlanLayout {
        let packs: [Pack]
        let radius: CGFloat
        var hasPacks: Bool { packs.contains { $0.marks.count > 1 } }
        var occupiedRects: [CGRect] { packs.map(\.bounds) }
    }

    /// Построить раскладку значков и пачек на текущем масштабе `frame.k`.
    static func layout(rooms: [PlanRoom], frame: PlanFrame, radius r: CGFloat, editing: Bool) -> PlanLayout {
        var packs: [Pack] = []
        let wallHalf = frame.wallLineWidth / 2
        let offsetIn = r + 2

        func wallAxes(_ pm: PlanMark) -> (origin: CGPoint, ux: CGPoint, uy: CGPoint) {
            let o = frame.P(pm.base)
            var ux = frame.P(pm.base + pm.u) - o
            ux = ux * (1 / max(ux.length, 0.0001))
            var uy = frame.P(pm.base + pm.inward) - o
            uy = uy * (1 / max(uy.length, 0.0001))
            return (o + uy * wallHalf, ux, uy)
        }

        for room in rooms {
            let visible = room.marks.filter { editing || !$0.mark.deleted }
            var byWall: [UUID: [PlanMark]] = [:]
            var solo: [PlanMark] = []

            for pm in visible {
                // Потолок, пол без стены и стояки стоят отдельно и в пачки не объединяются (§5.3)
                if pm.free || pm.mark.type == .riser || pm.wall == nil {
                    solo.append(pm)
                } else if let wid = pm.wall {
                    byWall[wid, default: []].append(pm)
                }
            }

            // Отдельно стоящие значки (потолок, пол, стояк)
            for pm in solo {
                let c: CGPoint
                let ux: CGPoint
                let uy: CGPoint
                if pm.free {
                    c = frame.P(pm.point)
                    ux = CGPoint(x: 1, y: 0)
                    uy = CGPoint(x: 0, y: 1)
                } else {
                    let ax = wallAxes(pm)
                    ux = ax.ux
                    uy = ax.uy
                    let offPx = max(CGFloat(pm.offset) * frame.k, offsetIn)
                    c = ax.origin + uy * offPx
                }
                let rect = CGRect(x: c.x - r - 2, y: c.y - r - 2, width: 2 * (r + 2), height: 2 * (r + 2))
                packs.append(Pack(marks: [pm], slots: [(pm, c)], overflow: nil, center: c,
                                  ux: ux, uy: uy, capsuleLength: 0, capsuleWidth: 0,
                                  wallDots: [], radiatorHalfWidth: nil, bounds: rect))
            }

            // Настенные метки: группируем цепочкой по каждой стене при сближении < 2r
            for (_, list) in byWall {
                let sorted = list.sorted { $0.along < $1.along }
                var groups: [[PlanMark]] = []
                for pm in sorted {
                    if let last = groups.last?.last, CGFloat(pm.along - last.along) * frame.k < 2 * r {
                        groups[groups.count - 1].append(pm)
                    } else {
                        groups.append([pm])
                    }
                }
                for grp in groups {
                    if grp.count == 1, let pm = grp.first {
                        let ax = wallAxes(pm)
                        let c = ax.origin + ax.uy * offsetIn
                        let radHalf: CGFloat? = pm.mark.type == .radiator
                            ? max(CGFloat(pm.mark.width) * frame.k, 14) / 2 : nil
                        let bx = max(r + 2, radHalf ?? 0)
                        let corners = [c + ax.ux * bx + ax.uy * (r + 2),
                                       c - ax.ux * bx + ax.uy * (r + 2),
                                       c + ax.ux * bx - ax.uy * (r + 2),
                                       c - ax.ux * bx - ax.uy * (r + 2)]
                        let rect = boundingRect(corners)
                        packs.append(Pack(marks: [pm], slots: [(pm, c)], overflow: nil, center: c,
                                          ux: ax.ux, uy: ax.uy, capsuleLength: 0, capsuleWidth: 0,
                                          wallDots: [], radiatorHalfWidth: radHalf, bounds: rect))
                    } else {
                        let first = grp[0]
                        let ax = wallAxes(first)
                        let bases = grp.map { frame.P($0.base) }
                        let meanBase = bases.reduce(CGPoint.zero, +) * (1 / CGFloat(bases.count))
                        let center = meanBase + ax.uy * (wallHalf + offsetIn)
                        let vis = grp.count <= 4 ? grp : Array(grp.prefix(3))
                        let ovfCount = grp.count > 4 ? grp.count - 3 : 0
                        let m = vis.count + (ovfCount > 0 ? 1 : 0)
                        let step = 2 * r + 1
                        var slots: [(PlanMark, CGPoint)] = []
                        for (i, pm) in vis.enumerated() {
                            let shift = (CGFloat(i) - CGFloat(m - 1) / 2) * step
                            slots.append((pm, center + ax.ux * shift))
                        }
                        var overflow: (CGPoint, Int)? = nil
                        if ovfCount > 0 {
                            let shift = (CGFloat(m - 1) / 2) * step
                            overflow = (center + ax.ux * shift, ovfCount)
                        }
                        let capLen = CGFloat(m - 1) * step + 2 * r + 4
                        let capW = 2 * r + 4
                        let hx = capLen / 2, hy = capW / 2
                        let corners = [center + ax.ux * hx + ax.uy * hy,
                                       center - ax.ux * hx + ax.uy * hy,
                                       center + ax.ux * hx - ax.uy * hy,
                                       center - ax.ux * hx - ax.uy * hy]
                        let dots = grp.map { (frame.P($0.base), $0.mark.palette.fill) }
                        packs.append(Pack(marks: grp, slots: slots, overflow: overflow, center: center,
                                          ux: ax.ux, uy: ax.uy, capsuleLength: capLen, capsuleWidth: capW,
                                          wallDots: dots, radiatorHalfWidth: nil, bounds: boundingRect(corners)))
                    }
                }
            }
        }
        return PlanLayout(packs: resolveOverlaps(packs, frame: frame, radius: r), radius: r)
    }

    /// Значки на разных стенах у угла ложились друг на друга (тест Т3: вода и вентканал у угла 1202).
    /// Пачки и батареи стоят на месте; одиночный значок, задевший уже поставленный, сдвигается вдоль
    /// своей стены на 1–3 радиуса (в ту сторону, где свободно), настоящее место — точка на стене.
    private static func resolveOverlaps(_ packs: [Pack], frame: PlanFrame, radius r: CGFloat) -> [Pack] {
        func movable(_ p: Pack) -> Bool { p.marks.count == 1 && p.radiatorHalfWidth == nil }
        var placed: [CGRect] = packs.filter { !movable($0) }.map(\.bounds)
        var out = packs
        let shifts: [CGFloat] = [1.2, -1.2, 2.4, -2.4, 3.6, -3.6].map { $0 * r }
        for i in out.indices where movable(out[i]) {
            let p = out[i]
            func hits(_ b: CGRect) -> Bool { placed.contains { $0.intersects(b.insetBy(dx: 1, dy: 1)) } }
            if hits(p.bounds), let pm = p.marks.first {
                for sh in shifts {
                    let d = p.ux * sh
                    let nb = p.bounds.offsetBy(dx: d.x, dy: d.y)
                    if !hits(nb) {
                        let spot = pm.free ? p.center : frame.P(pm.base)
                        out[i] = p.shifted(by: d, trueSpot: spot, color: pm.mark.palette.fill)
                        break
                    }
                }
            }
            placed.append(out[i].bounds)
        }
        return out
    }

    private static func boundingRect(_ pts: [CGPoint]) -> CGRect {
        guard let f = pts.first else { return .zero }
        var minX = f.x, maxX = f.x, minY = f.y, maxY = f.y
        for p in pts.dropFirst() {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Попадание пальца в значок или пачку (для «Правки плана»). Возвращает все метки попавшей пачки.
    static func hit(at q: CGPoint, in rooms: [PlanRoom], frame: PlanFrame, radius r: CGFloat = 10,
                    tol: CGFloat = 6, editing: Bool = true) -> [PlanMark] {
        let lay = layout(rooms: rooms, frame: frame, radius: r, editing: editing)
        var best: (CGFloat, [PlanMark])?
        for pack in lay.packs {
            let d: CGFloat
            if pack.marks.count > 1 {
                let half = max(pack.capsuleLength / 2 - pack.capsuleWidth / 2, 0)
                let t = min(max((q.x - pack.center.x) * pack.ux.x + (q.y - pack.center.y) * pack.ux.y, -half), half)
                let p = pack.center + pack.ux * t
                d = max(hypot(q.x - p.x, q.y - p.y) - pack.capsuleWidth / 2, 0)
                guard d <= tol else { continue }
            } else if let radHalf = pack.radiatorHalfWidth {
                let t = min(max((q.x - pack.center.x) * pack.ux.x + (q.y - pack.center.y) * pack.ux.y, -radHalf), radHalf)
                let p = pack.center + pack.ux * t
                d = hypot(q.x - p.x, q.y - p.y)
                guard d <= r + tol else { continue }
            } else {
                d = hypot(q.x - pack.center.x, q.y - pack.center.y)
                guard d <= r + tol else { continue }
            }
            if best == nil || d < best!.0 { best = (d, pack.marks) }
        }
        return best?.1 ?? []
    }

    /// Нарисовать все значки, пачки, батареи, номера (в PDF) и слова-варианты.
    /// Возвращает прямоугольники всех значков и подписей (чтобы длины стен их обходили).
    /// words = false — без слов-вариантов (мелкий план: карточка объекта, «Готово»).
    /// canvas — края холста: слова не выходят за них (тест Т3: «холодная» обрезалась у края экрана).
    static func draw(_ lay: PlanLayout, ctx: inout GraphicsContext, dark: Bool, isPDF: Bool,
                     wallColor: Color, selectedItem: UUID?, numbers: [UUID: Int] = [:],
                     extraOccupied: [CGRect] = [], words: Bool = true, canvas: CGRect? = nil) -> [CGRect] {
        let r = lay.radius
        let ringPad: CGFloat = isPDF ? 1 : 2
        let bgColor: Color = isPDF ? .white : (dark ? Color(red: 0.11, green: 0.11, blue: 0.12) : .white)
        let dotR: CGFloat = isPDF ? 1.3 : 1.8
        let radThickness: CGFloat = isPDF ? 3.2 : 4.5
        var occupied = extraOccupied + lay.occupiedRects

        // 1. Полосы батарей (под кружками)
        for pack in lay.packs {
            guard let half = pack.radiatorHalfWidth, let pm = pack.marks.first else { continue }
            let m = pm.mark
            var c2 = ctx
            if m.deleted { c2.opacity = 0.4 }
            let ang = atan2(Double(pack.ux.y), Double(pack.ux.x))
            c2.translateBy(x: pack.center.x, y: pack.center.y)
            c2.rotate(by: .radians(ang))
            let rect = CGRect(x: -half, y: -radThickness / 2, width: half * 2, height: radThickness)
            let p = Path(roundedRect: rect, cornerRadius: 1.5)
            c2.fill(p, with: .color(MarkPalette.hot.fill.opacity(0.35)))
            c2.stroke(p, with: .color(MarkPalette.hot.fill),
                      style: StrokeStyle(lineWidth: 1.1, dash: m.sized ? [] : [3, 2]))
            // полосу батареи добавляем в occupied, чтобы номера и слова-варианты на неё не садились
            let hx = abs(pack.ux.x) * half + abs(pack.uy.x) * (radThickness / 2)
            let hy = abs(pack.ux.y) * half + abs(pack.uy.y) * (radThickness / 2)
            occupied.append(CGRect(x: pack.center.x - hx, y: pack.center.y - hy, width: hx * 2, height: hy * 2))
        }

        // 2. Точки настоящих мест на стене (пачки и сдвинутые значки) и капсулы пачек
        for pack in lay.packs {
            for dot in pack.wallDots {
                let p = Path(ellipseIn: CGRect(x: dot.point.x - dotR, y: dot.point.y - dotR,
                                               width: dotR * 2, height: dotR * 2))
                ctx.fill(p, with: .color(dot.color))
                ctx.stroke(p, with: .color(wallColor), lineWidth: 0.6)
            }
            guard pack.marks.count > 1 else { continue }
            var c2 = ctx
            let ang = atan2(Double(pack.ux.y), Double(pack.ux.x))
            c2.translateBy(x: pack.center.x, y: pack.center.y)
            c2.rotate(by: .radians(ang))
            let rect = CGRect(x: -pack.capsuleLength / 2, y: -pack.capsuleWidth / 2,
                              width: pack.capsuleLength, height: pack.capsuleWidth)
            let cap = Path(roundedRect: rect, cornerRadius: pack.capsuleWidth / 2)
            c2.fill(cap, with: .color(bgColor))
            c2.stroke(cap, with: .color(Color.gray.opacity(0.65)), lineWidth: 0.7)
        }

        // 3. Кружки-значки
        for pack in lay.packs {
            for (pm, c) in pack.slots {
                let m = pm.mark
                let sel = pm.id == selectedItem
                drawCircle(glyph(for: m), palette: m.palette, at: c, radius: r,
                           bgColor: bgColor, ringPad: pack.marks.count > 1 ? 0.5 : ringPad,
                           ctx: &ctx, opacity: m.deleted ? 0.4 : 1)
                if m.deleted {
                    let dr = r + 1.5
                    ctx.stroke(Path(ellipseIn: CGRect(x: c.x - dr, y: c.y - dr, width: dr * 2, height: dr * 2)),
                               with: .color(Color.gray.opacity(0.75)),
                               style: StrokeStyle(lineWidth: 1.2, dash: [3, 2]))
                }
                if sel {
                    let sr = r + 4
                    ctx.stroke(Path(ellipseIn: CGRect(x: c.x - sr, y: c.y - sr, width: sr * 2, height: sr * 2)),
                               with: .color(Color.accentColor), lineWidth: 2.5)
                }
                // Блок из нескольких розеток/клавиш (одиночный значок)
                if pack.marks.count == 1 && m.count > 1 {
                    let txt = "×\(m.count)"
                    let fontSize: CGFloat = isPDF ? 6.5 : 9
                    let at = CGPoint(x: c.x + r + 3, y: c.y)
                    drawHaloText(txt, at: at, anchor: .leading, fontSize: fontSize,
                                 color: m.palette.word(dark: dark && !isPDF), halo: bgColor, ctx: &ctx)
                    occupied.append(CGRect(x: at.x, y: at.y - fontSize * 0.6, width: CGFloat(txt.count) * fontSize * 0.65, height: fontSize * 1.2))
                }
            }
            if let ovf = pack.overflow {
                let c = ovf.center
                let circle = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
                ctx.fill(circle, with: .color(MarkPalette.other.fill))
                ctx.draw(Text("+\(ovf.count)").font(.system(size: isPDF ? 6 : 9, weight: .bold)).foregroundColor(.white),
                         at: c)
            }
        }

        // 4. Слова-варианты и номера строк ведомости (в PDF)
        let wordSize: CGFloat = isPDF ? 6 : 9
        let numColor = Color(white: 0.4)
        for pack in lay.packs {
            if pack.marks.count > 1 {
                // В PDF у пачки номера смещаем перпендикулярно линии пачки в сторону комнаты (§6.1)
                if isPDF {
                    for (pm, c) in pack.slots {
                        guard let num = numbers[pm.id] else { continue }
                        let at = c + pack.uy * (r + 4.5)
                        drawHaloText("\(num)", at: at, anchor: .center, fontSize: 6, color: numColor, halo: bgColor, ctx: &ctx)
                        occupied.append(CGRect(x: at.x - 5, y: at.y - 4, width: 10, height: 8))
                    }
                }
                continue
            }
            guard let (pm, c) = pack.slots.first else { continue }
            let word = words ? pm.mark.planWord : nil
            let num = isPDF ? numbers[pm.id] : nil
            guard word != nil || num != nil else { continue }

            let fullText: String
            if let num, let word { fullText = "\(num) \(word)" }
            else if let num { fullText = "\(num)" }
            else { fullText = word ?? "" }

            let estW = CGFloat(fullText.count) * (wordSize * 0.62) + 4
            let estH = wordSize * 1.3
            let gap: CGFloat = isPDF ? 2.5 : 3
            // первым кандидатом — внутрь комнаты (pack.uy), как у пачек, чтобы номер не садился на стену или полосу батареи
            let inwDist = r + gap + abs(pack.uy.x) * (estW / 2) + abs(pack.uy.y) * (estH / 2)
            let inwPt = c + pack.uy * inwDist
            let candidates: [(CGPoint, UnitPoint, CGRect)] = [
                (inwPt, .center,
                 CGRect(x: inwPt.x - estW / 2, y: inwPt.y - estH / 2, width: estW, height: estH)),
                (CGPoint(x: c.x + r + gap, y: c.y), .leading,
                 CGRect(x: c.x + r + gap, y: c.y - estH / 2, width: estW, height: estH)),
                (CGPoint(x: c.x - r - gap, y: c.y), .trailing,
                 CGRect(x: c.x - r - gap - estW, y: c.y - estH / 2, width: estW, height: estH)),
                (CGPoint(x: c.x, y: c.y + r + gap), .top,
                 CGRect(x: c.x - estW / 2, y: c.y + r + gap, width: estW, height: estH)),
                (CGPoint(x: c.x, y: c.y - r - gap), .bottom,
                 CGRect(x: c.x - estW / 2, y: c.y - r - gap - estH, width: estW, height: estH)),
            ]
            // слово не выходит за край холста и не ложится на значки и подписи; не нашлось — хотя бы внутри холста
            let inside = canvas.map { cv in candidates.filter { cv.insetBy(dx: 2, dy: 2).contains($0.2) } } ?? candidates
            let pool = inside.isEmpty ? candidates : inside
            let chosen = pool.first { cand in
                !occupied.contains { $0.intersects(cand.2.insetBy(dx: -1, dy: -1)) }
            } ?? pool[0]
            occupied.append(chosen.2)

            let wordColor = pm.mark.palette.word(dark: dark && !isPDF)
            if let num, let word {
                let composed = Text("\(num) ").font(.system(size: wordSize, weight: .bold)).foregroundColor(numColor)
                    + Text(word).font(.system(size: wordSize, weight: .bold)).foregroundColor(wordColor)
                drawHaloComposed(composed, plain: fullText, at: chosen.0, anchor: chosen.1,
                                 fontSize: wordSize, halo: bgColor, ctx: &ctx)
            } else if let num {
                drawHaloText("\(num)", at: chosen.0, anchor: chosen.1, fontSize: wordSize,
                             color: numColor, halo: bgColor, ctx: &ctx)
            } else if let word {
                drawHaloText(word, at: chosen.0, anchor: chosen.1, fontSize: wordSize,
                             color: wordColor, halo: bgColor, ctx: &ctx)
            }
        }
        return occupied
    }

    private static func drawHaloText(_ text: String, at p: CGPoint, anchor: UnitPoint,
                                     fontSize: CGFloat, color: Color, halo: Color, ctx: inout GraphicsContext) {
        let d: CGFloat = fontSize <= 6.5 ? 0.9 : 1.3
        let bg = Text(text).font(.system(size: fontSize, weight: .bold)).foregroundColor(halo)
        for (dx, dy) in [(-d, 0), (d, 0), (0, -d), (0, d), (-d, -d), (d, d), (-d, d), (d, -d)] as [(CGFloat, CGFloat)] {
            ctx.draw(bg, at: CGPoint(x: p.x + dx, y: p.y + dy), anchor: anchor)
        }
        ctx.draw(Text(text).font(.system(size: fontSize, weight: .bold)).foregroundColor(color),
                 at: p, anchor: anchor)
    }

    private static func drawHaloComposed(_ text: Text, plain: String, at p: CGPoint, anchor: UnitPoint,
                                         fontSize: CGFloat, halo: Color, ctx: inout GraphicsContext) {
        let d: CGFloat = fontSize <= 6.5 ? 0.9 : 1.3
        let bg = Text(plain).font(.system(size: fontSize, weight: .bold)).foregroundColor(halo)
        for (dx, dy) in [(-d, 0), (d, 0), (0, -d), (0, d), (-d, -d), (d, d), (-d, d), (d, -d)] as [(CGFloat, CGFloat)] {
            ctx.draw(bg, at: CGPoint(x: p.x + dx, y: p.y + dy), anchor: anchor)
        }
        ctx.draw(text, at: p, anchor: anchor)
    }
}

/// SwiftUI-кружок значка для шторки «Обозначения», кнопки и PDF-легенды / ведомости.
struct MarkBadgeIcon: View {
    let glyph: MarkBadge.GlyphKind
    let palette: MarkPalette
    var size: CGFloat = 22
    var bgColor: Color = .clear

    init(item: MarkBadge.LegendItem, size: CGFloat = 22, bgColor: Color = .clear) {
        self.glyph = item.glyph
        self.palette = item.palette
        self.size = size
        self.bgColor = bgColor
    }

    init(mark: Mark, size: CGFloat = 12, bgColor: Color = .clear) {
        self.glyph = MarkBadge.glyph(for: mark)
        self.palette = mark.palette
        self.size = size
        self.bgColor = bgColor
    }

    var body: some View {
        Canvas { ctx, s in
            let r = min(s.width, s.height) / 2 - (bgColor == .clear ? 0.5 : 1.5)
            MarkBadge.drawCircle(glyph, palette: palette, at: CGPoint(x: s.width / 2, y: s.height / 2),
                                 radius: max(r, 2), bgColor: bgColor, ringPad: bgColor == .clear ? 0 : 1, ctx: &ctx)
        }
        .frame(width: size, height: size)
    }
}
