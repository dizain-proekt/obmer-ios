import CoreGraphics
import Foundation

// MARK: - Поиск всех помещений на плане застройщика (0.7.4, тест Т8)

/// Результат: масштаб, помещения с контурами, двери и окна — сразу по всему плану.
/// Все точки — в пикселях рабочей (повёрнутой и обрезанной) картинки, как углы обводки.
///
/// Перенос прототипа `агенты/agent-programist/references/прототип_плана_0.7.4/plan2.py`. Главное отличие от
/// «палочки» 0.7.3: мерка — высота цифры на плане, а не доля картинки, поэтому обрезка, размер и окно
/// редактора вокруг плана ничего не меняют; масштаб дают все помещения сразу (в одном помещении может быть
/// несколько цифр), двери его проверяют — неверная первая комната не портит остальные.
struct DevPlanAnalysis: Sendable, Codable {
    /// Число «N,NN» с плана. inTable — строка таблички, inParens — приведённая площадь «(0,74)».
    struct Digit: Sendable, Codable {
        var id: UUID?
        var value: Double
        var rect: CGRect
        var inParens = false
        var inTable = false
    }

    struct Zone: Sendable, Codable {
        let digit: Int
        let corners: [CGPoint]
    }

    struct Room: Sendable, Codable {
        /// Номера цифр (в `digits`), попавших в помещение: 14,23 и 5,06 — одно помещение.
        var digits: [Int]
        /// Сумма цифр.
        var planM2: Double
        var corners: [CGPoint]
        /// Насколько площадь контура отличается от цифр, доля (0,02 = 2 %).
        var error: Double
        /// Балкон с тонким ограждением: найден по линиям, а не по стенам.
        var outside = false
        var type: RoomType?
        var zones: [Zone] = []
        /// Доля площади под замкнутыми фигурами (сантехника, мебель) и число кружков (конфорки).
        var figures = 0.0
        var rings = 0
    }

    enum OpeningKind: String, Sendable, Codable { case door, double, window, opening }

    struct Opening: Sendable, Codable {
        var kind: OpeningKind
        /// Концы проёма по середине толщины стены.
        var a: CGPoint
        var b: CGPoint
        /// Толщина стены в этом месте, px.
        var thickness: Double
        /// Помещения по обе стороны (nil — улица или подъезд).
        var rooms: [Int?]
        /// Точка на стороне, куда открывается дверь, и петля.
        var swing: CGPoint?
        var hinge: CGPoint?
        var length: Double { Double(hypot(b.x - a.x, b.y - a.y)) }
    }

    var digits: [Digit] = []
    /// Миллиметров в пикселе картинки; nil — помещения с цифрами не нашлись.
    var mmPerPx: Double?
    /// Наклон плана, °.
    var tilt = 0.0
    var rooms: [Room] = []
    var openings: [Opening] = []
    /// Пустоты без цифры и без двери — вентшахты.
    var shafts: [[CGPoint]] = []
    /// Коэффициент летних помещений из таблички и номера помещений, к которым он относится.
    var summerFactor: Double?
    var summerRooms: [Int] = []
    var tableValues: [Double] = []
    var seconds = 0.0
    /// Карта областей — чтобы найти помещение под пальцем и там, где цифры нет.
    fileprivate(set) var map: DevPlanRegionMap?

    /// Допуск «сходится» один на все экраны: 3 % или 0,1 м², что больше (макет 0.7.4 §7).
    static func fits(_ calc: Double, _ plan: Double) -> Bool {
        abs(calc - plan) <= max(0.03 * plan, 0.1) + 1e-9
    }

    /// То же с поправкой на балкон: застройщик меряет его до наружного края ограждения, в обводке (и в объектах
    /// из 0.7.3) он внутренний. Расхождение до 15 % — не ошибка, но и не «сходится» (тест Т8-Б п. 10).
    static func matches(_ calc: Double, _ plan: Double, summer: Bool) -> Bool {
        fits(calc, plan) || (summer && abs(calc - plan) <= 0.15 * plan)
    }

    /// Все цифры плана обведены и площади сходятся — можно показывать «Нашли всё сами».
    var complete: Bool {
        let want = digits.indices.filter { !digits[$0].inTable && !digits[$0].inParens }
        guard mmPerPx != nil, !want.isEmpty else { return false }
        let got = Set(rooms.filter { Self.fits($0.planM2 * (1 + $0.error), $0.planM2) }.flatMap(\.digits))
        return want.allSatisfy { got.contains($0) }
    }

    /// Сумма цифр нашлась в табличке — прочитали всё, ничего не потеряли.
    var confirmed: Bool {
        let want = digits.filter { !$0.inTable && !$0.inParens }.map(\.value).reduce(0, +)
        return complete && (summerFactor != nil || tableValues.contains { abs($0 - want) < 0.03 })
    }

    /// Разбор всего листа → разбор его части: обрезка ничего не считает заново (ревью 0.7.4, п. 10).
    /// nil — не всё прочитано наверняка или рамка режет найденное: тогда читаем обрезанный план отдельно.
    func cropped(to r: CGRect) -> DevPlanAnalysis? {
        guard confirmed, let mm = mmPerPx else { return nil }
        let walls = r.insetBy(dx: CGFloat(120 / mm), dy: CGFloat(120 / mm))
        guard rooms.allSatisfy({ $0.corners.allSatisfy { walls.contains($0) } }), digits.allSatisfy({ r.contains($0.rect) }) else { return nil }
        let move = CGAffineTransform(translationX: -r.minX, y: -r.minY)
        func go(_ c: [CGPoint]) -> [CGPoint] { c.map { $0.applying(move) } }
        var a = self
        for i in a.digits.indices { a.digits[i].rect = a.digits[i].rect.offsetBy(dx: -r.minX, dy: -r.minY) }
        a.rooms = rooms.map { q in
            var q = q
            q.corners = go(q.corners)
            q.zones = q.zones.map { Zone(digit: $0.digit, corners: go($0.corners)) }
            return q
        }
        for i in a.openings.indices {
            a.openings[i].a = a.openings[i].a.applying(move)
            a.openings[i].b = a.openings[i].b.applying(move)
            a.openings[i].swing = a.openings[i].swing?.applying(move)
            a.openings[i].hinge = a.openings[i].hinge?.applying(move)
        }
        a.shafts = shafts.map(go)
        a.map = map?.moved(by: r.origin)
        return a
    }

    /// Помещение под пальцем (и без цифры): контур или nil — стен вокруг нет.
    func contour(at p: CGPoint) -> [CGPoint]? { map?.contour(at: p) }

    /// Где на картинке план: помещения со стенами и табличка площадей, с полем 3 %. nil — не нашли.
    var planBox: CGRect? { planBox(words: []) }

    /// words — рамки всех слов листа: строку, через которую прошёл край рамки, оставляем снаружи.
    func planBox(words: [CGRect]) -> CGRect? {
        guard let mm = mmPerPx else { return nil }
        let pts = rooms.flatMap(\.corners)
        guard let x0 = pts.map(\.x).min(), let x1 = pts.map(\.x).max(), let y0 = pts.map(\.y).min(), let y1 = pts.map(\.y).max() else { return nil }
        // наружная стена до 45 см
        var b = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0).insetBy(dx: -CGFloat(450 / mm), dy: -CGFloat(450 / mm))
        for d in digits where d.inTable { b = b.union(d.rect.insetBy(dx: -2.2 * d.rect.height, dy: -1.2 * d.rect.height)) }
        for s in openings.compactMap(\.swing) { b = b.union(CGRect(x: s.x, y: s.y, width: 1, height: 1).insetBy(dx: -CGFloat(300 / mm), dy: -CGFloat(300 / mm))) }
        let core = b                                     // стены, табличка и двери — их не режем
        b = b.insetBy(dx: -0.03 * b.width, dy: -0.03 * b.height)
        for q in words where q.intersects(b) && !b.contains(q) {
            let gap = 0.3 * q.height
            if q.minY < b.minY, q.maxX > b.minX, q.maxX < b.maxX || q.minX > b.minX {
                let y = min(q.maxY + gap, y0 - CGFloat(250 / mm), core.minY + CGFloat(200 / mm))
                if y > b.minY { b = CGRect(x: b.minX, y: y, width: b.width, height: b.maxY - y) }
            } else if q.maxY > b.maxY {
                let y = max(q.minY - gap, y1 + CGFloat(250 / mm), core.maxY - CGFloat(200 / mm))
                if y < b.maxY { b.size.height = y - b.minY }
            }
        }
        return b
    }

    // MARK: Запуск

    /// Пустой список цифр — масштаб не считаем, но карта помещений под пальцем работает.
    static func run(image cg: CGImage, digits: [Digit]) -> DevPlanAnalysis {
        let t0 = CFAbsoluteTimeGetCurrent()
        guard let gray = PlanBitmap(cg) else { return DevPlanAnalysis(digits: digits) }
        let digits = digits.map { d in
            var d = d
            d.rect = gray.tightened(d.rect)
            return d
        }
        var a = Analyzer(gray: gray, digits: digits, margin: 0.45).run()
        // цифры прочитались не все и комната упёрлась в край поля — поле шире
        if a.bad > 0, !a.whole {
            let b = Analyzer(gray: gray, digits: digits, margin: 1.3).run()
            if b.bad < a.bad { a = b }
        }
        var r = a.result
        r.seconds = CFAbsoluteTimeGetCurrent() - t0
        return r
    }
}

/// Карта областей последнего разбора (для касаний мимо цифр).
struct DevPlanRegionMap: Sendable {
    fileprivate let w: Int
    fileprivate let h: Int
    fileprivate let lab: [Int32]
    fileprivate let border: Set<Int32>
    fileprivate let toWork: CGAffineTransform
    fileprivate let mm: Double

    func contour(at p: CGPoint) -> [CGPoint]? {
        let q = p.applying(toWork)
        // карта — только вокруг плана, а касание бывает и на пустом месте листа (ревью 0.7.4, п. 1: вылет)
        guard q.x.isFinite, q.y.isFinite, q.x >= 0, q.y >= 0, q.x < CGFloat(w), q.y < CGFloat(h) else { return nil }
        var votes: [Int32: Int] = [:]
        let cx = Int(q.x), cy = Int(q.y)
        for y in max(0, cy - 4)...min(h - 1, cy + 4) {
            for x in max(0, cx - 4)...min(w - 1, cx + 4) {
                let v = lab[y * w + x]
                if v > 0 { votes[v, default: 0] += 1 }
            }
        }
        guard let id = votes.max(by: { $0.value < $1.value })?.key, !border.contains(id) else { return nil }
        var m = [UInt8](repeating: 0, count: w * h)
        var n = 0
        for i in 0..<(w * h) where lab[i] == id { m[i] = 1; n += 1 }
        guard Double(n) * mm * mm / 1e6 > 0.2 else { return nil }
        let poly = PlanGeometry.polygon(m, w: w, h: h, mm: mm)
        guard poly.count >= 4 else { return nil }
        let back = toWork.inverted()
        return poly.map { $0.applying(back) }
    }
}

/// Карта на диске: номера областей сжаты, план с той же обрезкой второй раз не читаем.
extension DevPlanRegionMap: Codable {
    private enum Key: String, CodingKey { case w, h, lab, border, toWork, mm }

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: Key.self)
        w = try c.decode(Int.self, forKey: .w)
        h = try c.decode(Int.self, forKey: .h)
        border = try c.decode(Set<Int32>.self, forKey: .border)
        toWork = try c.decode(CGAffineTransform.self, forKey: .toWork)
        mm = try c.decode(Double.self, forKey: .mm)
        let raw = try (c.decode(Data.self, forKey: .lab) as NSData).decompressed(using: .zlib) as Data
        guard w > 0, h > 0, w < 20_000, h < 20_000, raw.count == w * h * 4 else {
            throw DecodingError.dataCorruptedError(forKey: .lab, in: c, debugDescription: "карта не того размера")
        }
        var v = [Int32](repeating: 0, count: w * h)
        _ = v.withUnsafeMutableBytes { raw.copyBytes(to: $0) }
        lab = v
    }

    func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: Key.self)
        try c.encode(w, forKey: .w)
        try c.encode(h, forKey: .h)
        try c.encode(border, forKey: .border)
        try c.encode(toWork, forKey: .toWork)
        try c.encode(mm, forKey: .mm)
        let raw = lab.withUnsafeBytes { Data($0) }
        try c.encode((raw as NSData).compressed(using: .zlib) as Data, forKey: .lab)
    }

    func moved(by o: CGPoint) -> DevPlanRegionMap {
        DevPlanRegionMap(w: w, h: h, lab: lab, border: border, toWork: CGAffineTransform(translationX: o.x, y: o.y).concatenating(toWork), mm: mm)
    }
}

// MARK: - Картинка и простые действия с масками

/// Яркость 0…255 по строкам.
struct PlanBitmap: Sendable {
    let w: Int
    let h: Int
    var g: [UInt8]

    init(w: Int, h: Int, g: [UInt8]) { self.w = w; self.h = h; self.g = g }

    init?(_ cg: CGImage) {
        let w = cg.width, h = cg.height
        guard w > 8, h > 8 else { return nil }
        var buf = [UInt8](repeating: 255, count: w * h)
        let ok = buf.withUnsafeMutableBytes { p -> Bool in
            guard let ctx = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.interpolationQuality = .none
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        self.init(w: w, h: h, g: buf)
    }

    /// Рамка OCR свободная и сдвинутая (у Apple Vision она выше цифр в полтора раза) — ужимаем до самих цифр.
    func tightened(_ b: CGRect) -> CGRect {
        let bh = Double(b.height), e = 0.1 * bh
        let x0 = max(0, Int((Double(b.minX) - e).rounded())), y0 = max(0, Int((Double(b.minY) - e).rounded()))
        let x1 = min(w, Int((Double(b.maxX) + e).rounded())), y1 = min(h, Int((Double(b.maxY) + e).rounded()))
        guard x1 - x0 > 4, y1 - y0 > 4 else { return b }
        var lo = 255, hi = 0
        for y in y0..<y1 { for x in x0..<x1 { let v = Int(g[y * w + x]); lo = min(lo, v); hi = max(hi, v) } }
        guard hi - lo >= 40 else { return b }
        let cw = x1 - x0, ch = y1 - y0
        var m = PlanMask(w: cw, h: ch)
        for y in 0..<ch { for x in 0..<cw where 2 * Int(g[(y0 + y) * w + x0 + x]) < lo + hi { m.m[y * cw + x] = 1 } }
        var ax = Int.max, ay = Int.max, bx = -1, by = -1
        for i in PlanComponents(m, value: 1, eight: true).info.dropFirst() {
            let iw = i.x1 - i.x0 + 1, ih = i.y1 - i.y0 + 1
            // линии таблички и стены доходят до края вырезки
            if i.x0 <= 0 || i.y0 <= 0 || i.x1 >= cw - 1 || i.y1 >= ch - 1 || Double(ih) < 0.3 * bh || Double(iw) > 4.5 * Double(ih) { continue }
            ax = min(ax, i.x0); ay = min(ay, i.y0); bx = max(bx, i.x1 + 1); by = max(by, i.y1 + 1)
        }
        guard bx > ax, by > ay, Double(bx - ax) > 1.2 * Double(by - ay) else { return b }
        return CGRect(x: x0 + ax, y: y0 + ay, width: bx - ax, height: by - ay)
    }

    /// Размытие по Гауссу перед уменьшением, чтобы тонкие линии не пропадали.
    func blurred(_ sigma: Double) -> PlanBitmap {
        let r = max(1, Int(ceil(2.5 * sigma)))
        var k = (-r...r).map { exp(-Double($0 * $0) / (2 * sigma * sigma)) }
        let s = k.reduce(0, +)
        k = k.map { $0 / s }
        let kf = k.map(Float.init)
        var t = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                var v: Float = 0
                for i in -r...r { v += kf[i + r] * Float(g[y * w + min(max(x + i, 0), w - 1)]) }
                t[y * w + x] = v
            }
        }
        var o = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                var v: Float = 0
                for i in -r...r { v += kf[i + r] * t[min(max(y + i, 0), h - 1) * w + x] }
                o[y * w + x] = UInt8(min(max(v.rounded(), 0), 255))
            }
        }
        return PlanBitmap(w: w, h: h, g: o)
    }

    /// Вырезка с масштабом и поворотом: A — из px этой картинки в px новой (координаты — края пикселей).
    func warped(_ a: CGAffineTransform, w ww: Int, h hh: Int) -> PlanBitmap {
        let inv = a.inverted()
        var out = [UInt8](repeating: 255, count: ww * hh)
        func cub(_ t: Float) -> (Float, Float, Float, Float) {
            let a: Float = -0.75
            let t1 = t + 1, t3 = 1 - t, t4 = 2 - t
            let c0 = ((a * t1 - 5 * a) * t1 + 8 * a) * t1 - 4 * a
            let c1 = ((a + 2) * t - (a + 3)) * t * t + 1
            let c2 = ((a + 2) * t3 - (a + 3)) * t3 * t3 + 1
            _ = t4
            return (c0, c1, c2, 1 - c0 - c1 - c2)
        }
        g.withUnsafeBufferPointer { src in
            for y in 0..<hh {
                for x in 0..<ww {
                    let dx = Double(x) + 0.5, dy = Double(y) + 0.5
                    let sx = Float(Double(inv.a) * dx + Double(inv.c) * dy + Double(inv.tx) - 0.5)
                    let sy = Float(Double(inv.b) * dx + Double(inv.d) * dy + Double(inv.ty) - 0.5)
                    let ix = Int(sx.rounded(.down)), iy = Int(sy.rounded(.down))
                    if ix < -1 || iy < -1 || ix > w || iy > h { continue }
                    let cx = cub(sx - Float(ix)), cy = cub(sy - Float(iy))
                    let wx = [cx.0, cx.1, cx.2, cx.3], wy = [cy.0, cy.1, cy.2, cy.3]
                    var v: Float = 0
                    for j in 0..<4 {
                        let yy = iy - 1 + j
                        var r: Float = 0
                        for i in 0..<4 {
                            let xx = ix - 1 + i
                            let p: Float = xx < 0 || yy < 0 || xx >= w || yy >= h ? 255 : Float(src[yy * w + xx])
                            r += p * wx[i]
                        }
                        v += r * wy[j]
                    }
                    out[y * ww + x] = UInt8(min(max(v.rounded(), 0), 255))
                }
            }
        }
        return PlanBitmap(w: ww, h: hh, g: out)
    }
}

/// Бинарная маска и морфология (квадратные окна — бегущей суммой).
struct PlanMask {
    var w: Int
    var h: Int
    var m: [UInt8]

    init(w: Int, h: Int) { self.w = w; self.h = h; m = [UInt8](repeating: 0, count: w * h) }
    init(w: Int, h: Int, m: [UInt8]) { self.w = w; self.h = h; self.m = m }

    var isEmpty: Bool { !m.contains(1) }

    /// Окно [−a, +b] вдоль оси: all — все единицы (сужение), иначе — хоть одна (расширение).
    func window(_ a: Int, _ b: Int, vertical: Bool, all: Bool) -> PlanMask {
        var o = [UInt8](repeating: 0, count: w * h)
        let lines = vertical ? w : h, n = vertical ? h : w
        let step = vertical ? w : 1
        m.withUnsafeBufferPointer { s in
            o.withUnsafeMutableBufferPointer { d in
                for l in 0..<lines {
                    let base = vertical ? l : l * w
                    var sum = 0
                    // сумма окна [i−a, i+b]; за краем картинки — белое
                    for j in 0..<min(b, n) { sum += Int(s[base + j * step]) }
                    for i in 0..<n {
                        if i + b < n { sum += Int(s[base + (i + b) * step]) }
                        if i - a - 1 >= 0 { sum -= Int(s[base + (i - a - 1) * step]) }
                        d[base + i * step] = all ? (sum == a + b + 1 ? 1 : 0) : (sum > 0 ? 1 : 0)
                    }
                }
            }
        }
        return PlanMask(w: w, h: h, m: o)
    }

    func opened(_ tx: Int, _ ty: Int) -> PlanMask {
        let ax = (tx - 1) / 2, bx = tx - 1 - ax, ay = (ty - 1) / 2, by = ty - 1 - ay
        var r = self
        if tx > 1 { r = r.window(ax, bx, vertical: false, all: true) }
        if ty > 1 { r = r.window(ay, by, vertical: true, all: true) }
        if tx > 1 { r = r.window(bx, ax, vertical: false, all: false) }
        if ty > 1 { r = r.window(by, ay, vertical: true, all: false) }
        return r
    }

    func dilated(_ r: Int) -> PlanMask {
        window(r, r, vertical: false, all: false).window(r, r, vertical: true, all: false)
    }

    func and(_ o: PlanMask) -> PlanMask {
        var r = self
        for i in r.m.indices { r.m[i] &= o.m[i] }
        return r
    }

    func minus(_ o: PlanMask) -> PlanMask {
        var r = self
        for i in r.m.indices where o.m[i] == 1 { r.m[i] = 0 }
        return r
    }

    var transposed: PlanMask {
        var o = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w { o[x * h + y] = m[y * w + x] } }
        return PlanMask(w: h, h: w, m: o)
    }

    /// Сумма по прямоугольникам: размер (w+1)×(h+1).
    var integral: [Int32] {
        var o = [Int32](repeating: 0, count: (w + 1) * (h + 1))
        for y in 0..<h {
            var row: Int32 = 0
            for x in 0..<w {
                row += Int32(m[y * w + x])
                o[(y + 1) * (w + 1) + x + 1] = o[y * (w + 1) + x + 1] + row
            }
        }
        return o
    }
}

/// Связные области маски.
struct PlanComponents {
    struct Info { var count = 0; var x0 = Int.max; var y0 = Int.max; var x1 = -1; var y1 = -1 }
    var lab: [Int32]
    var info: [Info]          // [0] — фон

    /// value — какие пиксели собираем (0 или 1); eight — по диагонали тоже.
    init(_ mask: PlanMask, value: UInt8, eight: Bool) {
        let w = mask.w, h = mask.h
        var lab = [Int32](repeating: 0, count: w * h)
        var parent: [Int32] = [0]
        func find(_ i: Int32) -> Int32 {
            var i = i
            while parent[Int(i)] != i { parent[Int(i)] = parent[Int(parent[Int(i)])]; i = parent[Int(i)] }
            return i
        }
        func union(_ a: Int32, _ b: Int32) -> Int32 {
            let x = find(a), y = find(b)
            if x < y { parent[Int(y)] = x; return x }
            parent[Int(x)] = y
            return y
        }
        mask.m.withUnsafeBufferPointer { m in
            for y in 0..<h {
                for x in 0..<w {
                    let i = y * w + x
                    guard m[i] == value else { continue }
                    var l: Int32 = 0
                    if x > 0, lab[i - 1] > 0 { l = lab[i - 1] }
                    if y > 0 {
                        if lab[i - w] > 0 { l = l == 0 ? lab[i - w] : (l == lab[i - w] ? l : union(l, lab[i - w])) }
                        if eight {
                            if x > 0, lab[i - w - 1] > 0 { l = l == 0 ? lab[i - w - 1] : (l == lab[i - w - 1] ? l : union(l, lab[i - w - 1])) }
                            if x < w - 1, lab[i - w + 1] > 0 { l = l == 0 ? lab[i - w + 1] : (l == lab[i - w + 1] ? l : union(l, lab[i - w + 1])) }
                        }
                    }
                    if l == 0 { l = Int32(parent.count); parent.append(l) }
                    lab[i] = l
                }
            }
        }
        var id = [Int32](repeating: 0, count: parent.count)
        var n: Int32 = 0
        for i in 1..<max(parent.count, 1) where find(Int32(i)) == Int32(i) { n += 1; id[i] = n }
        var info = [Info](repeating: Info(), count: Int(n) + 1)
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                guard lab[i] > 0 else { continue }
                let k = id[Int(find(lab[i]))]
                lab[i] = k
                let j = Int(k)
                info[j].count += 1
                info[j].x0 = min(info[j].x0, x)
                info[j].x1 = max(info[j].x1, x)
                info[j].y0 = min(info[j].y0, y)
                info[j].y1 = max(info[j].y1, y)
            }
        }
        self.lab = lab
        self.info = info
    }
}

enum PlanGeometry {
    static func area(_ p: [CGPoint]) -> Double {
        guard p.count >= 3 else { return 0 }
        var s = 0.0
        for i in p.indices {
            let q = p[(i + 1) % p.count]
            s += Double(p[i].x * q.y - q.x * p[i].y)
        }
        return abs(s) / 2
    }

    /// Отрезки единиц в строке.
    static func runs(_ v: [Bool]) -> [(Int, Int)] {
        var out: [(Int, Int)] = []
        var s = -1
        for i in v.indices {
            if v[i] { if s < 0 { s = i } } else if s >= 0 { out.append((s, i)); s = -1 }
        }
        if s >= 0 { out.append((s, v.count)) }
        return out
    }

    /// Обход границы области по краям пикселей (внутри — справа), область связна по сторонам.
    static func outline(_ m: [UInt8], w: Int, h: Int) -> [CGPoint] {
        guard let first = m.firstIndex(of: 1) else { return [] }
        func at(_ x: Int, _ y: Int) -> Bool { x >= 0 && y >= 0 && x < w && y < h && m[y * w + x] == 1 }
        let sx = first % w, sy = first / w
        var x = sx, y = sy, dx = 1, dy = 0
        var out: [CGPoint] = []
        repeat {
            out.append(CGPoint(x: x, y: y))
            x += dx
            y += dy
            // пиксели впереди: справа и слева от направления
            let r: (Int, Int), l: (Int, Int)
            switch (dx, dy) {
            case (1, 0): r = (x, y); l = (x, y - 1)
            case (0, 1): r = (x - 1, y); l = (x, y)
            case (-1, 0): r = (x - 1, y - 1); l = (x - 1, y)
            default: r = (x, y - 1); l = (x - 1, y - 1)
            }
            if !at(r.0, r.1) { (dx, dy) = (-dy, dx) } else if at(l.0, l.1) { (dx, dy) = (dy, -dx) }
        } while !(x == sx && y == sy && dx == 1 && dy == 0) && out.count < 4 * (w * h)
        return out
    }

    /// Номера опорных точек замкнутого контура (Рамер — Дуглас — Пекер).
    static func rdpClosed(_ c: [CGPoint], eps: Double) -> [Int] {
        guard c.count > 3 else { return Array(c.indices) }
        // начинаем с угла: самая дальняя точка от центра
        func far(from p: CGPoint) -> Int {
            var b = 0, d = -1.0
            for i in c.indices {
                let q = Double((c[i].x - p.x) * (c[i].x - p.x) + (c[i].y - p.y) * (c[i].y - p.y))
                if q > d { d = q; b = i }
            }
            return b
        }
        let mid = CGPoint(x: c.map(\.x).reduce(0, +) / CGFloat(c.count), y: c.map(\.y).reduce(0, +) / CGFloat(c.count))
        let a = far(from: mid), b = far(from: c[a])
        let n = c.count
        var keep = Set([a, b])
        var stack = [(a, b <= a ? b + n : b), (b, a <= b ? a + n : a)]
        while let (s, e) = stack.popLast() {
            guard e - s > 1 else { continue }
            let p = c[s % n], q = c[e % n]
            let dx = Double(q.x - p.x), dy = Double(q.y - p.y), L = max(hypot(dx, dy), 1e-9)
            var bi = -1, bd = eps
            for i in (s + 1)..<e {
                let r = c[i % n]
                let d = abs(Double(r.x - p.x) * dy - Double(r.y - p.y) * dx) / L
                if d > bd { bd = d; bi = i }
            }
            if bi > 0 {
                keep.insert(bi % n)
                stack.append((s, bi))
                stack.append((bi, e))
            }
        }
        return keep.sorted()
    }

    private enum Axis { case h, v, d }

    /// Контур области: обводка по краям пикселей → RDP → стороны ровно по осям (план уже выпрямлен).
    static func polygon(_ m: [UInt8], w: Int, h: Int, mm: Double) -> [CGPoint] {
        let c = outline(m, w: w, h: h)
        guard c.count > 8 else { return [] }
        let idx = rdpClosed(c, eps: max(1.2, 28 / mm))
        struct Side { var axis: Axis; var pos: Double; var len: Double; var pts: [CGPoint] }
        func med(_ v: [CGFloat]) -> Double { let s = v.sorted(); return Double(s[s.count / 2] + s[(s.count - 1) / 2]) / 2 }
        var sides: [Side] = []
        for i in idx.indices {
            let a = idx[i], b = idx[(i + 1) % idx.count]
            let seg = b > a ? Array(c[a...b]) : Array(c[a...]) + Array(c[...b])
            guard let p = seg.first, let q = seg.last else { continue }
            let dx = Double(q.x - p.x), dy = Double(q.y - p.y), L = hypot(dx, dy)
            guard L >= 2 else { continue }
            if abs(dx) > 6 * abs(dy) {
                sides.append(Side(axis: .h, pos: med(seg.map(\.y)), len: L, pts: seg))
            } else if abs(dy) > 6 * abs(dx) {
                sides.append(Side(axis: .v, pos: med(seg.map(\.x)), len: L, pts: seg))
            } else {
                sides.append(Side(axis: .d, pos: 0, len: L, pts: seg))
            }
        }
        // короткая косая: между одинаковыми сторонами — ступенька, между разными — срезанный угол
        var z: [Side] = []
        for (i, s) in sides.enumerated() {
            var s = s
            if s.axis == .d, s.len <= 120 / mm {
                let a = sides[(i + sides.count - 1) % sides.count].axis, b = sides[(i + 1) % sides.count].axis
                guard a == b, a != .d else { continue }
                s.axis = a == .h ? .v : .h
                s.pos = med(s.pts.map { a == .h ? $0.x : $0.y })
            }
            z.append(s)
        }
        sides = z
        // ступенька меньше 60 мм между параллельными сторонами — не выступ, а толщина линии: две ручки в одной точке никому не нужны
        while sides.count > 5, let i = sides.indices.first(where: { i in
            let a = sides[(i + sides.count - 1) % sides.count], b = sides[(i + 1) % sides.count]
            return sides[i].axis != .d && sides[i].len < 60 / mm && a.axis == b.axis && a.axis != .d && a.axis != sides[i].axis && abs(a.pos - b.pos) < 60 / mm
        }) { sides.remove(at: i) }
        var changed = true
        while changed, sides.count > 4 {
            changed = false
            for i in sides.indices {
                let j = (i + 1) % sides.count
                let a = sides[i], b = sides[j]
                guard a.axis == b.axis, a.axis != .d else { continue }
                let L = a.len + b.len
                let pos = abs(a.pos - b.pos) < 60 / mm ? (a.pos * a.len + b.pos * b.len) / L : (a.len > b.len ? a.pos : b.pos)
                sides[i] = Side(axis: a.axis, pos: pos, len: L, pts: a.pts)
                sides.remove(at: j)
                changed = true
                break
            }
        }
        let lines = sides.map { s -> (Double, Double, Double) in
            switch s.axis {
            case .h: return (0, 1, s.pos)
            case .v: return (1, 0, s.pos)
            case .d:
                let p = s.pts[0], q = s.pts[s.pts.count - 1]
                let dx = Double(q.x - p.x), dy = Double(q.y - p.y), L = max(hypot(dx, dy), 1e-9)
                let nx = -dy / L, ny = dx / L
                let mx = Double(s.pts.map(\.x).reduce(0, +)) / Double(s.pts.count)
                let my = Double(s.pts.map(\.y).reduce(0, +)) / Double(s.pts.count)
                return (nx, ny, nx * mx + ny * my)
            }
        }
        var out: [CGPoint] = []
        for i in lines.indices {
            let a = lines[(i + lines.count - 1) % lines.count], b = lines[i]
            let det = a.0 * b.1 - b.0 * a.1
            guard abs(det) > 0.05 else { continue }
            out.append(CGPoint(x: (a.2 * b.1 - b.2 * a.1) / det, y: (a.0 * b.2 - b.0 * a.2) / det))
        }
        return out
    }

    /// Заливка многоугольника в маску.
    static func fill(_ p: [CGPoint], into m: inout PlanMask) {
        guard p.count >= 3, let y0 = p.map(\.y).min(), let y1 = p.map(\.y).max() else { return }
        for y in max(0, Int(y0))..<max(max(0, Int(y0)), min(m.h, Int(ceil(y1)))) {
            let yy = CGFloat(y) + 0.5
            var xs: [CGFloat] = []
            for i in p.indices {
                let a = p[i], b = p[(i + 1) % p.count]
                if (a.y > yy) != (b.y > yy) { xs.append(a.x + (yy - a.y) * (b.x - a.x) / (b.y - a.y)) }
            }
            xs.sort()
            var i = 0
            while i + 1 < xs.count {
                let a = max(0, Int((xs[i] - 0.5).rounded(.up))), b = min(m.w - 1, Int((xs[i + 1] - 0.5).rounded(.down)))
                if a <= b { for x in a...b { m.m[y * m.w + x] = 1 } }
                i += 2
            }
        }
    }
}

// MARK: - Сам разбор

private struct Analyzer {
    /// Высота цифры в рабочей картинке, px, и толщины стен, которые пробуем (доли высоты цифры).
    static let hw = 28.0
    static let wallFractions = [0.16, 0.24, 0.34, 0.5]

    typealias Digit = DevPlanAnalysis.Digit

    struct Row { var s: Int; var e: Int }

    /// Дуга створки: c — петля вдоль проёма, line — поперёк, dir — куда от петли, side — в какую сторону открывается.
    struct Arc { var score: Double; var c: Double; var line: Double; var r: Double; var dir: Int; var side: Int }

    enum Kind { case door, double, block }

    struct Gap {
        var horizontal: Bool
        var y0: Int              // поперёк проёма
        var rows: [Row]
        var s: Int
        var e: Int
        var face: Bool
        var run: Int             // толщина стены у торца, px
        var kind: Kind?
        var arcs: [Arc] = []
        var glass = 0
        var dash: Int?
        var sides = (0, 0)
        var t: Int { rows.count }
        var len: Int { e - s }
    }

    struct Region { var id: Int; var area: Double; var digits: [Int] }

    final class Cache {
        var thin: PlanMask?
        var thinT: PlanMask?
        struct Key: Hashable { let a: Bool; let b: Int; let c: Int; let d: Int; let e: Int }
        struct Value { let kind: Kind?; let arcs: [Arc]; let glass: Int; let dash: Int? }
        var found: [Key: Value] = [:]
    }

    struct Pass {
        var walls: PlanMask
        var gaps: [Gap]
        var lab: [Int32]
        var regions: [Region]
        var border: Set<Int32>
        var t: Int
    }

    struct Vote { var score: Double; var mm: Double; var doors: Double }

    struct Outcome { var result: DevPlanAnalysis; var bad: Int; var whole: Bool }

    // рабочая картинка
    let digits: [Digit]
    let all: [CGRect]            // рамки всех цифр в рабочих px
    let toWork: CGAffineTransform
    let scale: Double
    let tilt: Double
    let whole: Bool
    let g: PlanBitmap
    let dark: PlanMask
    let thin: PlanMask
    let thinT: PlanMask
    let inTable: [Bool]
    let ids: [Int]               // цифры помещений (не табличка и не в скобках)
    let boxes: [CGRect]
    let vals: [Double]
    var w: Int { g.w }
    var h: Int { g.h }

    init(gray: PlanBitmap, digits: [Digit], margin: Double) {
        self.digits = digits
        let W = Double(gray.w), H = Double(gray.h)
        let hs = digits.map { Double($0.rect.height) }.sorted()
        let dh = hs.isEmpty ? Self.hw * max(W, H) / 1400 : max(hs[hs.count / 2], 3)
        var x0 = 0.0, y0 = 0.0, x1 = W, y1 = H
        if digits.count >= 3 {
            let bx0 = digits.map { Double($0.rect.minX) }.min() ?? 0, bx1 = digits.map { Double($0.rect.maxX) }.max() ?? W
            let by0 = digits.map { Double($0.rect.minY) }.min() ?? 0, by1 = digits.map { Double($0.rect.maxY) }.max() ?? H
            let m = max(14 * dh, margin * max(bx1 - bx0, by1 - by0))
            x0 = max(0, bx0 - m)
            y0 = max(0, by0 - m)
            x1 = min(W, bx1 + m)
            y1 = min(H, by1 + m)
        }
        whole = x0 <= 0 && y0 <= 0 && x1 >= W && y1 >= H
        let s = min(4.0, Self.hw / dh, 2200 / max(x1 - x0, y1 - y0))
        scale = s
        let ww = max(16, Int((x1 - x0) * s)), hh = max(16, Int((y1 - y0) * s))
        let src = s >= 0.8 ? gray : gray.blurred(0.45 / s)
        func affine(_ deg: Double) -> CGAffineTransform {
            let c = cos(deg * .pi / 180), sn = sin(deg * .pi / 180), cx = (x0 + x1) / 2, cy = (y0 + y1) / 2
            // x' = c·s·x + sn·s·y + tx;  y' = −sn·s·x + c·s·y + ty
            let tx = Double(ww) / 2 - (c * s * cx + sn * s * cy), ty = Double(hh) / 2 - (-sn * s * cx + c * s * cy)
            return CGAffineTransform(a: c * s, b: -sn * s, c: sn * s, d: c * s, tx: tx, ty: ty)
        }
        var a = affine(0)
        var img = src.warped(a, w: ww, h: hh)
        let (thr, paper) = Self.levels(img)
        func mask(_ b: PlanBitmap, below t: Int) -> PlanMask {
            PlanMask(w: b.w, h: b.h, m: b.g.map { Int($0) < t ? 1 : 0 })
        }
        let angle = Self.deskew(mask(img, below: thr))
        if abs(angle) > 0.01 {
            a = affine(angle)
            img = src.warped(a, w: ww, h: hh)
        }
        tilt = angle
        toWork = a
        g = img
        dark = mask(img, below: thr)
        thin = mask(img, below: paper - 35)
        thinT = thin.transposed
        let t = a
        all = digits.map { d in
            let q = [CGPoint(x: d.rect.minX, y: d.rect.minY), CGPoint(x: d.rect.maxX, y: d.rect.minY),
                     CGPoint(x: d.rect.minX, y: d.rect.maxY), CGPoint(x: d.rect.maxX, y: d.rect.maxY)].map { $0.applying(t) }
            let xs = q.map(\.x), ys = q.map(\.y)
            return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        }
        let tb = Self.tableCells(thin, all, paren: digits.map(\.inParens))
        inTable = tb
        ids = digits.indices.filter { !tb[$0] && !digits[$0].inParens }
        boxes = ids.map { [all] in all[$0] }
        vals = ids.map { digits[$0].value }
    }

    /// Порог «тёмного» и яркость бумаги — по самой картинке.
    static func levels(_ b: PlanBitmap) -> (Int, Int) {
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

    /// Наклон плана, °: при верном угле проекции стен на оси самые «острые».
    static func deskew(_ dark: PlanMask) -> Double {
        let lines = dark.minus(dark.opened(Int(1.2 * hw), Int(1.2 * hw)))
        var xs: [Float] = [], ys: [Float] = []
        for y in 0..<lines.h { for x in 0..<lines.w where lines.m[y * lines.w + x] == 1 { xs.append(Float(x)); ys.append(Float(y)) } }
        guard xs.count >= 500 else { return 0 }
        // не больше 80 тысяч точек, с шагом, который не совпадает с сеткой
        if xs.count > 80_000 {
            let k = Double(xs.count) / 80_000
            let pick = (0..<80_000).map { Int(Double($0) * k) }
            xs = pick.map { [xs] in xs[$0] }
            ys = pick.map { [ys] in ys[$0] }
        }
        let size = 2 * (lines.w + lines.h) + 4
        func score(_ deg: Double) -> Double {
            let c = Float(cos(deg * .pi / 180)), s = Float(sin(deg * .pi / 180))
            var t = 0.0
            for k in 0..<2 {
                var hist = [Float](repeating: 0, count: size)
                let off = Float(size / 2)
                for i in xs.indices {
                    let v = k == 0 ? xs[i] * c + ys[i] * s : -xs[i] * s + ys[i] * c
                    hist[min(max(Int(v + off), 0), size - 1)] += 1
                }
                for i in 1..<size { let d = Double(hist[i] - hist[i - 1]); t += d * d }
            }
            return t
        }
        var best = 0.0, bs = -1.0
        for i in -10...10 { let a = Double(i) * 0.5, v = score(a); if v > bs { bs = v; best = a } }
        let c0 = best
        for i in -5...5 { let a = c0 + Double(i) * 0.1, v = score(a); if v > bs { bs = v; best = a } }
        return bs < 1.1 * score(0) ? 0 : best
    }

    /// Клетка таблички: число зажато тонкими линиями с четырёх сторон, и рядом такая же клетка — или в одной
    /// небольшой рамке стоят два числа (не площадь балкона с «(0,74)» под ней).
    static func tableCells(_ t: PlanMask, _ boxes: [CGRect], paren: [Bool]) -> [Bool] {
        struct Cell { let l: Int, u: Int, r: Int, d: Int }
        func cell(_ b: CGRect, _ k: Double) -> Cell? {
            let x0 = max(0, Int(b.minX.rounded())), y0 = Int(b.minY.rounded()), x1 = min(t.w, Int(b.maxX.rounded())), y1 = Int(b.maxY.rounded())
            let h = Double(max(6, y1 - y0)), q = Int(0.15 * Double(x1 - x0)), cy = (y0 + y1) / 2
            guard x1 - x0 - 2 * q > 2 else { return nil }
            // линии ищем от середины числа: рамка Vision бывает выше клетки
            func row(_ ys: [Int]) -> Int? {
                for y in ys where y >= 1 && y < t.h - 1 {
                    var n = 0
                    for x in (x0 + q)..<(x1 - q) where t.m[(y - 1) * t.w + x] | t.m[y * t.w + x] | t.m[(y + 1) * t.w + x] == 1 { n += 1 }
                    if Double(n) > 0.93 * Double(x1 - x0 - 2 * q) { return y }
                }
                return nil
            }
            guard let up = row(Array(stride(from: cy, to: Int(Double(y0) - k * h), by: -1))),
                  let dn = row(Array(stride(from: cy, to: Int(Double(y1) + k * h), by: 1))), dn - up > 6, Double(dn - up) >= 0.8 * h else { return nil }
            func col(_ xs: [Int]) -> Int? {
                for x in xs where x >= 1 && x < t.w - 1 {
                    var n = 0
                    for y in (up + 2)..<(dn - 1) where t.m[y * t.w + x - 1] | t.m[y * t.w + x] | t.m[y * t.w + x + 1] == 1 { n += 1 }
                    if Double(n) > 0.93 * Double(dn - up - 3) { return x }
                }
                return nil
            }
            guard let l = col(Array(stride(from: Int(Double(x0) + 0.25 * h), to: Int(Double(x0) - 2.5 * k * h), by: -1))),
                  let r = col(Array(stride(from: Int(Double(x1) - 0.25 * h), to: Int(Double(x1) + 2.5 * k * h), by: 1))) else { return nil }
            return Cell(l: l, u: up, r: r, d: dn)
        }
        let cells = boxes.map { cell($0, 1.4) }, wide = boxes.map { cell($0, 2.8) }
        let near = Int(0.5 * hw)
        return cells.indices.map { i in
            if let e = wide[i], !paren[i], Double(e.d - e.u) < 5.5 * hw, Double(e.r - e.l) < 12 * hw,
               wide.indices.contains(where: { j in
                   guard j != i, !paren[j], let d = wide[j] else { return false }
                   return max(abs(e.l - d.l), abs(e.u - d.u), abs(e.r - d.r), abs(e.d - d.d)) <= near
               }) { return true }
            guard let c = cells[i] else { return false }
            return cells.indices.contains { j in
                guard j != i, let d = cells[j] else { return false }
                if min(abs(c.u - d.d), abs(c.d - d.u)) <= near, min(c.r, d.r) > max(c.l, d.l) { return true }
                return min(abs(c.l - d.r), abs(c.r - d.l)) <= near && min(c.d, d.d) > max(c.u, d.u)
            }
        }
    }

    // MARK: Стены и проёмы

    /// Стена — тёмное толще t по обеим осям, крупный кусок или сплошной простенок.
    func walls(_ t: Int) -> PlanMask {
        let op = dark.opened(t, t).dilated(1).and(dark)
        let cc = PlanComponents(op, value: 1, eight: true)
        let keep = cc.info.map { i -> Bool in
            guard i.count > 0 else { return false }
            let a = Double(i.x1 - i.x0 + 1), b = Double(i.y1 - i.y0 + 1)
            let solid = Double(i.count) >= 0.8 * a * b && min(a, b) >= 0.4 * Self.hw && max(a, b) >= 0.8 * Self.hw
            return max(a, b) >= 4 * Self.hw || solid
        }
        var m = PlanMask(w: w, h: h)
        for i in m.m.indices where cc.lab[i] > 0 && keep[Int(cc.lab[i])] { m.m[i] = 1 }
        return m
    }

    /// Толщина самой толстой стены, px (расстояние до края, 98-й процентиль, ×2).
    static func thickness(_ m: PlanMask) -> Double {
        let w = m.w, h = m.h
        var d = [Int32](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w where m.m[y * w + x] == 1 {
                let i = y * w + x
                var v: Int32 = 3
                if x > 0, y > 0, x < w - 1 {
                    v = min(min(d[i - 1], d[i - w]) + 3, min(d[i - w - 1], d[i - w + 1]) + 4)
                }
                d[i] = v
            }
        }
        var hist = [Int](repeating: 0, count: 4096)
        var n = 0
        for y in stride(from: h - 1, through: 0, by: -1) {
            for x in stride(from: w - 1, through: 0, by: -1) where m.m[y * w + x] == 1 {
                let i = y * w + x
                var v = d[i]
                if x < w - 1, y < h - 1, x > 0 {
                    v = min(v, min(min(d[i + 1], d[i + w]) + 3, min(d[i + w + 1], d[i + w - 1]) + 4))
                } else { v = min(v, 3) }
                d[i] = v
                hist[min(Int(v), 4095)] += 1
                n += 1
            }
        }
        guard n > 0 else { return 10 }
        var s = 0
        for i in hist.indices { s += hist[i]; if Double(s) >= 0.98 * Double(n) { return 2 * Double(i) / 3 } }
        return 10
    }

    /// Перемычки между концами стен: соседние строки с теми же концами — один проём; слои коробки и откоса сливаем.
    func gaps(_ W: PlanMask, _ WT: PlanMask, maxLen: Int, maxT: Int) -> [Gap] {
        var out: [Gap] = []
        let tol = 2
        for horizontal in [true, false] {
            let A = horizontal ? W : WT
            struct G { var y0: Int; var s: Int; var e: Int; var rows: [Row]; var a = 0.0; var b = 0.0 }
            var done: [G] = [], act: [G] = []
            A.m.withUnsafeBufferPointer { m in
                for y in 0..<A.h {
                    var list: [(Int, Int)] = []
                    var lastEnd = -1
                    var x = 0
                    let base = y * A.w
                    while x < A.w {
                        if m[base + x] == 1 {
                            if lastEnd >= 0, x - lastEnd <= maxLen { list.append((lastEnd, x)) }
                            while x < A.w, m[base + x] == 1 { x += 1 }
                            lastEnd = x
                        } else { x += 1 }
                    }
                    var next: [G] = []
                    var used = [Bool](repeating: false, count: list.count)
                    for var q in act {
                        if let j = list.indices.first(where: { !used[$0] && abs(list[$0].0 - q.s) <= tol && abs(list[$0].1 - q.e) <= tol }) {
                            used[j] = true
                            q.rows.append(Row(s: list[j].0, e: list[j].1))
                            q.s = list[j].0
                            q.e = list[j].1
                            next.append(q)
                        } else { done.append(q) }
                    }
                    for j in list.indices where !used[j] {
                        next.append(G(y0: y, s: list[j].0, e: list[j].1, rows: [Row(s: list[j].0, e: list[j].1)]))
                    }
                    act = next
                }
            }
            func med(_ v: [Int]) -> Double { let s = v.sorted(); return Double(s[s.count / 2] + s[(s.count - 1) / 2]) / 2 }
            var gs: [G] = []
            for var q in (done + act).sorted(by: { $0.y0 < $1.y0 }) {
                guard q.rows.count <= maxT else { continue }
                q.a = med(q.rows.map(\.s))
                q.b = med(q.rows.map(\.e))
                if let k = gs.firstIndex(where: { p in
                    let d = q.y0 - (p.y0 + p.rows.count)
                    return (0...1).contains(d) && abs(p.a - q.a) <= 0.3 * Self.hw && abs(p.b - q.b) <= 0.3 * Self.hw
                        && p.rows.count + d + q.rows.count <= maxT
                }) {
                    while gs[k].y0 + gs[k].rows.count < q.y0, let last = gs[k].rows.last { gs[k].rows.append(last) }
                    gs[k].rows += q.rows
                    gs[k].a = q.a
                    gs[k].b = q.b
                } else { gs.append(q) }
            }
            for q in gs {
                let t = q.rows.count, s = Int(med(q.rows.map(\.s))), e = Int(med(q.rows.map(\.e))), L = e - s
                if t < 3 || Double(L) < Double(t) * 0.75 || Double(L) < 0.5 * Self.hw { continue }
                // хотя бы с одной стороны стена кончается торцом той же толщины (иначе это ниша или угол комнаты)
                let mid = q.rows[t / 2], yy = q.y0 + t / 2
                func perp(_ x: Int) -> Int {
                    guard x >= 0, x < A.w, A.m[yy * A.w + x] == 1 else { return 9999 }
                    var a = yy, b = yy
                    while a > 0, A.m[(a - 1) * A.w + x] == 1 { a -= 1 }
                    while b < A.h - 1, A.m[(b + 1) * A.w + x] == 1 { b += 1 }
                    return b - a + 1
                }
                let ends = [2, 5].map { (perp(mid.s - $0), perp(mid.e + $0 - 1)) }
                let f = ends.map { min($0.0, $0.1) }.min() ?? 9999, run = f
                out.append(Gap(horizontal: horizontal, y0: q.y0, rows: q.rows, s: s, e: e,
                               face: Double(f) <= 1.35 * Double(t) + 3, run: run))
            }
        }
        return out
    }

    private static let angles: [(Double, Double)] = stride(from: 12.0, through: 80, by: 4).map { (cos($0 * .pi / 180), sin($0 * .pi / 180)) }

    /// Дуги створок: центр на линии проёма, радиус не больше проёма, створка — линия от центра поперёк.
    func arcs(_ T: PlanMask, _ o: Gap) -> [Arc] {
        let L = Double(o.len), a0 = o.y0 - 3, a1 = o.y0 + o.t + 3
        var out: [Arc] = []
        let n = Self.angles.count, maxMiss = Int(0.2 * Double(n))
        T.m.withUnsafeBufferPointer { m in
            func hit(_ u: Double, _ v: Double) -> Bool {
                let x = Int(u.rounded()), y = Int(v.rounded())
                return x >= 0 && y >= 0 && x < T.w && y < T.h && m[y * T.w + x] == 1
            }
            for dir in [1, -1] {
                for side in [1, -1] {
                    var r = max(0.3 * L, 0.9 * Self.hw)
                    while r < 1.12 * L {
                        var lo = dir > 0 ? Double(o.s) - 0.08 * L : Double(o.s) - 0.08 * L + r
                        var hi = dir > 0 ? Double(o.e) + 0.08 * L - r : Double(o.e) + 0.08 * L
                        if hi < lo { lo = (lo + hi) / 2; hi = lo }
                        var best = (0.0, 0.0, 0.0)
                        let off = Self.angles.map { (Double(dir) * r * $0.0, Double(side) * r * $0.1) }
                        var y = a0
                        while y <= a1 {
                            var c = lo
                            while c <= hi + 0.99 {
                                var miss = 0
                                for k in 0..<n where !hit(c + off[k].0, Double(y) + off[k].1) {
                                    miss += 1
                                    if miss > maxMiss { break }
                                }
                                if miss <= maxMiss {
                                    let sc = 1 - Double(miss) / Double(n)
                                    if sc > best.0 { best = (sc, c, Double(y)) }
                                }
                                c += 2
                            }
                            y += 2
                        }
                        if best.0 >= 0.8 {
                            var leaf = 0.0
                            for d in -4...4 {
                                var k = 0
                                for i in 0..<20 {
                                    let t = (0.15 + 0.8 * Double(i) / 19) * r
                                    if hit(best.1 + Double(d), best.2 + Double(side) * t) { k += 1 }
                                }
                                leaf = max(leaf, Double(k) / 20)
                            }
                            if leaf >= 0.6 || best.0 >= 0.97 {
                                out.append(Arc(score: best.0 + 0.2 * leaf + 0.05 * r / L, c: best.1, line: best.2, r: r, dir: dir, side: side))
                            }
                        }
                        r += 2
                    }
                }
            }
        }
        return out.sorted { $0.score > $1.score }
    }

    /// Что нарисовано в проёме: створки, стекло, пунктир порога.
    func classify(_ W: PlanMask, _ o: inout Gap, _ cache: Cache) {
        let key = Cache.Key(a: o.horizontal, b: o.s / 3, c: o.e / 3, d: o.y0 / 3, e: o.t / 3)
        if let v = cache.found[key] {
            o.kind = v.kind
            o.arcs = v.arcs
            o.glass = v.glass
            o.dash = v.dash
            return
        }
        if cache.thin == nil {
            let t = thin.minus(W.dilated(1)).dilated(1)
            cache.thin = t
            cache.thinT = t.transposed
        }
        let T = o.horizontal ? cache.thin! : cache.thinT!
        let L = Double(o.len)
        let c = arcs(T, o)
        var kind: Kind?, pick: [Arc] = []
        let r1 = c.filter { $0.dir > 0 }.prefix(40), r2 = c.filter { $0.dir < 0 }.prefix(40)
        var bd = -1.0
        for a in r1 {
            for b in r2 where a.side == b.side && abs(a.r - b.r) < 0.12 * a.r + 2 && abs(a.r + b.r - L) < 0.2 * L
                && b.c > a.c && abs(a.line - b.line) < 8 && a.score + b.score > bd {
                bd = a.score + b.score
                kind = .double
                pick = [a, b]
            }
        }
        // строки проёма: какая доля закрашена тонкой линией
        let src = o.horizontal ? thin : thinT
        let x0 = o.s + Int(0.08 * L), x1 = max(x0 + 1, o.s + Int(0.92 * L))
        var strong: [Bool] = [], top = (0.0, 0)
        for y in o.y0..<min(o.y0 + o.t, src.h) {
            var n = 0, f = 0
            for x in o.s..<min(o.e, src.w) where src.m[y * src.w + x] == 1 {
                f += 1
                if x >= x0, x < x1 { n += 1 }
            }
            strong.append(Double(n) > 0.85 * Double(x1 - x0))
            let part = Double(f) / max(L, 1)
            if part > top.0 { top = (part, y) }
        }
        let nStrong = strong.filter { $0 }.count
        var glass = PlanGeometry.runs(strong).count
        if nStrong >= 4 { glass = max(glass, 2) }
        if kind == nil {
            // одна створка — во весь проём; меньше — только балконный блок со стеклом
            if let a = c.first(where: { $0.r >= 0.72 * L }) {
                kind = .door
                pick = [a]
            } else if glass >= 2, L > 3.5 * Self.hw, let a = c.first(where: { $0.r <= 0.62 * L }) {
                kind = .block
                pick = [a]
            }
        }
        let dash: Int? = kind == nil && nStrong < 2 && top.0 > 0.25 && top.0 < 0.85 ? top.1 : nil
        cache.found[key] = Cache.Value(kind: kind, arcs: pick, glass: glass, dash: dash)
        o.kind = kind
        o.arcs = pick
        o.glass = glass
        o.dash = dash
    }

    /// Между двумя слоями — сплошная тонкая полоса (рама окна).
    func bar(_ W: PlanMask, _ WT: PlanMask, _ a: Gap, _ b: Gap) -> Bool {
        let (p, q) = a.y0 < b.y0 ? (a, b) : (b, a)
        let A = a.horizontal ? W : WT
        let y = min(max((p.y0 + p.t + q.y0) / 2, 0), A.h - 1), s = max(a.s, b.s), e = min(a.e, b.e)
        guard e > s else { return false }
        var n = 0
        for x in s..<e where A.m[y * A.w + x] == 1 { n += 1 }
        return Double(n) > 0.8 * Double(e - s)
    }

    func sides(_ o: Gap, _ lab: [Int32]) -> (Int, Int) {
        func one(_ d: Int) -> Int {
            var votes: [Int: Int] = [:]
            for t in [0.25, 0.4, 0.5, 0.6, 0.75] {
                let u = Int(Double(o.s) + t * Double(o.len))
                let (x, y) = o.horizontal ? (u, d) : (d, u)
                guard x >= 0, y >= 0, x < w, y < h else { continue }
                let l = Int(lab[y * w + x])
                if l > 0 { votes[l, default: 0] += 1 }
            }
            return votes.max { $0.value < $1.value }?.key ?? 0
        }
        return (one(o.y0 - 4), one(o.y0 + o.t + 3))
    }

    /// Куда ведёт окно: от каждого края идём сквозь соседние слои до области; упёрлись в толстую стену — 0
    /// (это ниша или край ванны, а не окно).
    /// Третье число — толщина сплошной стены на этом пути, px.
    func through(_ o: Gap, _ lab: [Int32], _ W: PlanMask, _ maxT: Int) -> (Int, Int, Int) {
        var solid = 0
        func one(_ from: Int, _ step: Int) -> Int {
            var votes: [Int: Int] = [:], tops: [Int] = []
            for t in [0.25, 0.4, 0.5, 0.6, 0.75] {
                let u = Int(Double(o.s) + t * Double(o.len))
                var run = 0, got = 0, top = 0
                for k in 0..<max(maxT, 1) {
                    let (x, y) = o.horizontal ? (u, from + step * k) : (from + step * k, u)
                    guard x >= 0, y >= 0, x < w, y < h else { break }
                    if lab[y * w + x] > 0 { got = Int(lab[y * w + x]); break }
                    run = W.m[y * w + x] == 1 ? run + 1 : 0
                    top = max(top, run)
                    if Double(run) > 0.45 * Self.hw { break }
                }
                votes[got, default: 0] += 1
                tops.append(top)
            }
            solid = max(solid, tops.sorted()[2])
            return votes.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key ?? 0
        }
        let a = one(o.y0 - 1, -1), b = one(o.y0 + o.t, 1)
        return (a, b, solid)
    }

    func region(_ lab: [Int32], _ b: CGRect) -> Int {
        var votes: [Int32: Int] = [:]
        let x0 = max(0, Int(b.minX) - 2), x1 = min(w, Int(b.maxX) + 3), y0 = max(0, Int(b.minY) - 2), y1 = min(h, Int(b.maxY) + 3)
        guard x1 > x0, y1 > y0 else { return 0 }
        for y in y0..<y1 { for x in x0..<x1 where lab[y * w + x] > 0 { votes[lab[y * w + x], default: 0] += 1 } }
        return Int(votes.max { $0.value < $1.value }?.key ?? 0)
    }

    /// Один проход: стены толщиной от t, проёмы, области. mm — миллиметров в рабочем px (второй проход).
    func analyse(_ t: Int, _ cache: Cache, mm: Double?, keep: Bool = false) -> Pass? {
        let W = walls(t)
        guard !W.isEmpty else { return nil }
        let WT = W.transposed
        let hw = Self.hw
        let maxT = Int(min(max(1.4 * Self.thickness(W), 1.3 * hw), mm.map { 900 / $0 } ?? 4 * hw))
        let door = Int(mm.map { 1900 / $0 } ?? 7 * hw), glassL = Int(mm.map { 4500 / $0 } ?? 14 * hw)
        var ops: [Gap] = []
        for var o in gaps(W, WT, maxLen: glassL, maxT: maxT) {
            classify(W, &o, cache)
            if !o.face {
                // без торца — только как слой окна (ниша перед рамой); концы упираются в длинные стены комнаты —
                // это полоса вдоль стены, а не ниша
                if Double(o.run) > 1.35 * Double(maxT) + 3 { continue }
                o.kind = nil
                o.arcs = []
                o.dash = nil
                o.glass = min(1, o.glass)
                ops.append(o)
                continue
            }
            if let mm, let k = o.kind, k != .block {
                let L = Double(o.len) * mm
                if k == .door ? !(450...1350).contains(L) : !(900...2300).contains(L) { o.kind = nil }
            }
            if o.len > door, o.glass < 2, o.kind == nil { continue }
            ops.append(o)
        }
        for _ in 0..<2 {            // стекло нашли в одном слое окна — окно целиком
            for i in ops.indices where ops[i].kind == nil && ops[i].glass < 2 {
                let o = ops[i]
                for j in ops.indices where j != i && ops[j].horizontal == o.horizontal {
                    let q = ops[j]
                    let ov = min(o.e, q.e) - max(o.s, q.s), gap = max(q.y0 - o.y0 - o.t, o.y0 - q.y0 - q.t)
                    guard gap >= -2, Double(gap) <= 0.6 * hw, Double(ov) >= 0.8 * Double(min(o.len, q.len)),
                          max(o.y0 + o.t, q.y0 + q.t) - min(o.y0, q.y0) <= maxT else { continue }
                    if q.glass >= 2 || q.kind == .block
                        || (gap >= 3 && Double(gap) <= 0.4 * hw && o.glass >= 1 && q.glass >= 1 && bar(W, WT, o, q)) {
                        ops[i].glass = 2
                        break
                    }
                }
            }
        }
        ops = ops.filter { $0.face || $0.glass >= 2 }.sorted { $0.len < $1.len }

        var lab: [Int32] = [], info: [PlanComponents.Info] = [], border = Set<Int32>()
        while true {               // перемычка, отрезающая кусок без цифры, — не проём
            var B = W
            for o in ops {
                for (k, r) in o.rows.enumerated() where r.e > r.s {
                    for x in r.s..<r.e { B.m[o.horizontal ? (o.y0 + k) * w + x : x * w + o.y0 + k] = 1 }
                }
            }
            let cc = PlanComponents(B, value: 0, eight: false)
            lab = cc.lab
            info = cc.info
            border = []
            for x in 0..<w { border.insert(lab[x]); border.insert(lab[(h - 1) * w + x]) }
            for y in 0..<h { border.insert(lab[y * w]); border.insert(lab[y * w + w - 1]) }
            border.remove(0)
            let have = Set(boxes.map { region(lab, $0) })
            var bad: Int?
            for i in ops.indices.reversed() {
                let o = ops[i], glazed = o.kind == .block || o.glass >= 2
                var a = 0, b = 0, solid = 0
                if glazed { (a, b, solid) = through(o, lab, W, maxT) } else { (a, b) = sides(o, lab) }
                let inner = !border.contains(Int32(a)) && !border.contains(Int32(b)), half = have.contains(a) != have.contains(b)
                if a == 0 || b == 0 || a == b { bad = i; break }
                // между двумя комнатами сплошная стена — это полоса вдоль стены, а не окно
                if glazed, !o.face, inner, Double(solid) > 0.25 * Self.hw { bad = i; break }
                if glazed {
                    if inner, half { bad = i; break }      // «стекло» внутри помещения — край ванны или шкафа
                    continue
                }
                if o.kind == nil, !keep, inner, half { bad = i; break }
            }
            guard let b = bad else { break }
            ops.remove(at: b)
        }
        var counts = info.map { Double($0.count) }
        // порог без двери: полоса стены до пунктира принадлежит комнате
        for i in ops.indices {
            ops[i].sides = sides(ops[i], lab)
            let o = ops[i]
            guard let dash = o.dash else { continue }
            for (k, r) in o.rows.enumerated() where r.e > r.s {
                let id = o.y0 + k <= dash ? o.sides.0 : o.sides.1
                for x in r.s..<r.e { lab[o.horizontal ? (o.y0 + k) * w + x : x * w + o.y0 + k] = Int32(id) }
                if id < counts.count { counts[id] += Double(r.e - r.s) }
            }
        }
        var regs: [Region] = []
        for i in 1..<max(counts.count, 1) where !border.contains(Int32(i)) && counts[i] >= 2 * hw * hw {
            regs.append(Region(id: i, area: counts[i], digits: []))
        }
        for (k, b) in boxes.enumerated() {
            let r = region(lab, b)
            if let i = regs.firstIndex(where: { $0.id == r }) { regs[i].digits.append(k) }
        }
        return Pass(walls: W, gaps: ops, lab: lab, regions: regs, border: border, t: t)
    }

    /// Масштаб голосованием: гипотезы — все суммы цифр внутри каждой области, голосуют области и двери.
    func vote(_ p: Pass) -> Vote? {
        struct Hyp { let k: Double; let region: Int; let sum: Double; let full: Bool }
        var hyp: [Hyp] = []
        for r in p.regions where !r.digits.isEmpty {
            let n = min(r.digits.count, 8)
            for mask in 1..<(1 << n) {
                var s = 0.0
                for i in 0..<n where mask >> i & 1 == 1 { s += vals[r.digits[i]] }
                hyp.append(Hyp(k: (s * 1e6 / r.area).squareRoot(), region: r.id, sum: s, full: mask == (1 << n) - 1 && n == r.digits.count))
            }
        }
        let doors = p.gaps.filter { $0.kind != nil }
        var best: (Double, Double, [Int: Hyp], Double)?
        for a in hyp {
            var sup: [Int: (Hyp, Double)] = [:]
            for b in hyp {
                let e = abs(b.k / a.k - 1)
                guard e <= 0.025 else { continue }
                if let old = sup[b.region], !((b.full && !old.0.full) || (b.full == old.0.full && e < old.1)) { continue }
                sup[b.region] = (b, e)
            }
            var sc = sup.values.reduce(0) { $0 + ($1.0.full ? 1 : 0.35) - 8 * $1.1 }
            var ok = 0
            for d in doors {
                if d.kind == .double {
                    if (1100...2000).contains(Double(d.len) * a.k) { ok += 1 }
                } else if let arc = d.arcs.first, (600...1150).contains(arc.r * a.k * 1.05) { ok += 1 }
            }
            let part = doors.isEmpty ? 0.5 : Double(ok) / Double(doors.count)
            sc += 1.5 * part
            if best == nil || sc > best!.0 { best = (sc, a.k, sup.mapValues(\.0), part) }
        }
        guard let b = best else { return nil }
        // общий масштаб — медиана по комнатам (вес — корень площади): одна кривая комната не сдвигает остальные
        let ks = b.2.values.filter(\.full).map { ($0.k, $0.sum.squareRoot()) }.sorted { $0.0 < $1.0 }
        var k = b.1
        if !ks.isEmpty {
            let half = ks.map(\.1).reduce(0, +) / 2
            var acc = 0.0
            k = ks[ks.count - 1].0
            for (i, x) in ks.enumerated() {
                if acc + x.1 >= half {
                    k = acc + x.1 > half * 1.0001 || i + 1 == ks.count ? x.0 : (x.0 + ks[i + 1].0) / 2
                    break
                }
                acc += x.1
            }
        }
        return Vote(score: b.0, mm: k, doors: b.3)
    }

    /// Общий масштаб по всем толщинам стен сразу: помещение голосует тем вариантом контура, который ближе к остальным.
    func pooled(_ passes: [Pass], _ mm: Double, tol: Double = 0.012) -> Double {
        var pool: [[Int]: [Double]] = [:]
        for p in passes {
            for r in p.regions where !r.digits.isEmpty {
                let k = (r.digits.map { vals[$0] }.reduce(0, +) * 1e6 / r.area).squareRoot()
                if abs(k / mm - 1) <= 0.03 { pool[r.digits, default: []].append(k) }
            }
        }
        let votes = pool.map { (weight: $0.key.map { vals[$0] }.reduce(0, +).squareRoot(), ks: $0.value.sorted()) }
        guard !votes.isEmpty else { return mm }
        func off(_ ks: [Double], _ k: Double) -> Double { ks.map { abs($0 / k - 1) }.min() ?? 1 }
        func score(_ k: Double) -> Double { votes.reduce(0) { $0 + $1.weight * max(0, 1 - off($1.ks, k) / tol) } }
        var best = mm, bs = -1.0
        for k in votes.flatMap(\.ks).sorted() { let s = score(k); if s > bs + 1e-9 { bs = s; best = k } }
        let near = votes.compactMap { v -> (Double, Double)? in
            guard let k = v.ks.min(by: { abs($0 / best - 1) < abs($1 / best - 1) }), abs(k / best - 1) <= tol else { return nil }
            return (k, v.weight)
        }.sorted { $0.0 < $1.0 }
        let half = near.map(\.1).reduce(0, +) / 2
        var acc = 0.0
        for n in near { acc += n.1; if acc >= half { return n.0 } }
        return best
    }

    // MARK: Всё вместе

    func run() -> Outcome {
        var res = DevPlanAnalysis()
        res.digits = digits
        for i in digits.indices { res.digits[i].inTable = inTable[i] }
        res.tilt = tilt
        res.tableValues = digits.indices.filter { inTable[$0] && !digits[$0].inParens }.map { digits[$0].value }
        var passes: [(t: Int, cache: Cache, vote: Vote?)] = []
        var best: (Double, Double)?
        var first: Pass?
        for f in Self.wallFractions {
            let t = max(3, Int((f * Self.hw).rounded())), cache = Cache()
            let p = analyse(t, cache, mm: nil, keep: boxes.isEmpty)
            if first == nil || f == 0.24 { first = p ?? first }
            if boxes.isEmpty, f > 0.2 { break }
            let v = p.flatMap { vote($0) }
            passes.append((t, cache, v))
            if let v, best == nil || v.score > best!.0 + 0.05 { best = (v.score, v.mm) }
        }
        func makeMap(_ p: Pass, _ mm: Double) -> DevPlanRegionMap {
            DevPlanRegionMap(w: w, h: h, lab: p.lab, border: p.border, toWork: toWork, mm: mm)
        }
        guard let b = best else {
            if let p = first { res.map = makeMap(p, 8) }
            return Outcome(result: res, bad: max(ids.count, 1), whole: whole)
        }
        // второй проход с порогами в мм: все толщины стен, общий масштаб; у каждого помещения — лучший вариант
        var second: [(Pass, Vote?)] = []
        for q in passes {
            if let p = analyse(q.t, q.cache, mm: b.1) { second.append((p, vote(p))) }
        }
        guard let main = second.filter({ $0.1 != nil && abs($0.1!.mm / b.1 - 1) < 0.02 }).max(by: { $0.1!.score < $1.1!.score })
            ?? second.first(where: { $0.1 != nil }), let mv = main.1 else {
            return Outcome(result: res, bad: max(ids.count, 1), whole: whole)
        }
        let pass0 = main.0, mm = pooled(second.map(\.0), mv.mm)
        struct Cand { let cost: Double; let err: Double; let region: Int; let pass: Pass }
        var cand: [[Int]: [Cand]] = [:]
        func add(_ p: Pass, _ pen: Double) {
            for r in p.regions where !r.digits.isEmpty {
                let e = r.area * mm * mm / 1e6 / r.digits.map { vals[$0] }.reduce(0, +) - 1
                cand[r.digits, default: []].append(Cand(cost: abs(e) + pen, err: e, region: r.id, pass: p))
            }
        }
        for (p, _) in second { add(p, p.t == pass0.t ? 0 : 0.006) }
        func cheapest(_ c: [Cand]) -> Cand { c.min { $0.cost < $1.cost }! }
        if cand.values.contains(where: { cheapest($0).cost > 0.04 }) {
            // цифру рядом не прочитали: перемычку к «пустой» комнате тоже пробуем
            for q in passes { if let p = analyse(q.t, q.cache, mm: mm, keep: true) { add(p, 0.01) } }
        }
        var rooms: [DevPlanAnalysis.Room] = []      // контуры — пока в рабочих px
        var used = Set<Int>()
        let order = cand.keys.sorted { a, b in
            let x = cheapest(cand[a]!).cost > 0.04, y = cheapest(cand[b]!).cost > 0.04
            if x != y { return !x }
            if a.count != b.count { return a.count < b.count }
            return a.lexicographicallyPrecedes(b)
        }
        for key in order where used.isDisjoint(with: key) {
            let c = cheapest(cand[key]!)
            if abs(c.err) > 0.15, key.count > 1 { continue }
            used.formUnion(key)
            var m = PlanMask(w: w, h: h)
            for i in m.m.indices where c.pass.lab[i] == Int32(c.region) { m.m[i] = 1 }
            let poly = PlanGeometry.polygon(m.m, w: w, h: h, mm: mm), sum = key.map { vals[$0] }.reduce(0, +)
            guard poly.count >= 4 else { continue }
            var r = DevPlanAnalysis.Room(digits: key, planM2: sum, corners: poly, error: PlanGeometry.area(poly) * mm * mm / 1e6 / sum - 1)
            if key.count > 1 { r.zones = zones(m, key) }
            rooms.append(r)
        }
        // цифра снаружи стен — балкон с тонким ограждением
        var inside = PlanMask(w: w, h: h)
        let innerIds = Set(pass0.regions.map { Int32($0.id) })
        for i in inside.m.indices where innerIds.contains(pass0.lab[i]) { inside.m[i] = 1 }
        for k in vals.indices where !used.contains(k) {
            guard let poly = outside(pass0.walls, inside, k, mm) else { continue }
            rooms.append(DevPlanAnalysis.Room(digits: [k], planM2: vals[k], corners: poly,
                                              error: PlanGeometry.area(poly) * mm * mm / 1e6 / vals[k] - 1, outside: true))
        }
        let (factor, summer) = Self.summer(rooms, table: res.tableValues)
        var ops = merge(pass0, rooms, mm)
        guessTypes(&rooms, ops, summer, mm)
        // наружу — в px исходной картинки и с номерами всех цифр
        let back = toWork.inverted()
        res.mmPerPx = mm * scale
        res.summerFactor = factor
        res.summerRooms = summer
        res.rooms = rooms.map { r in
            var r = r
            r.corners = r.corners.map { $0.applying(back) }
            r.zones = r.zones.map { DevPlanAnalysis.Zone(digit: ids[$0.digit], corners: $0.corners.map { $0.applying(back) }) }
            r.digits = r.digits.map { ids[$0] }
            return r
        }
        for i in ops.indices {
            ops[i].a = ops[i].a.applying(back)
            ops[i].b = ops[i].b.applying(back)
            ops[i].thickness /= scale
            ops[i].swing = ops[i].swing?.applying(back)
            ops[i].hinge = ops[i].hinge?.applying(back)
        }
        res.openings = ops
        let doorIds = Set(pass0.gaps.filter { $0.kind != nil }.flatMap { [$0.sides.0, $0.sides.1] })
        for r in pass0.regions where r.digits.isEmpty && r.area * mm * mm > 0.15e6 && !doorIds.contains(r.id) {
            var m = PlanMask(w: w, h: h)
            for i in m.m.indices where pass0.lab[i] == Int32(r.id) { m.m[i] = 1 }
            let poly = PlanGeometry.polygon(m.m, w: w, h: h, mm: mm)
            // пустота внутри найденного помещения (разные толщины стен) — не шахта
            let c = DevPlanOCR.centroid(poly)
            if poly.count >= 4, !rooms.contains(where: { DevPlanOCR.pointInPolygon(c, $0.corners) }) { res.shafts.append(poly.map { $0.applying(back) }) }
        }
        res.map = makeMap(pass0, mm)
        let bad = ids.count - Set(rooms.filter { abs($0.error) <= 0.05 }.flatMap(\.digits)).count
        return Outcome(result: res, bad: bad, whole: whole)
    }

    // MARK: Зоны и балкон

    private func sum(_ I: [Int32], _ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) -> Int {
        let n = w + 1
        return Int(I[y1 * n + x1] - I[y0 * n + x1] - I[y1 * n + x0] + I[y0 * n + x0])
    }

    /// Помещение с несколькими цифрами: зона — прямоугольник из тонких линий и стен, доля площади = доле цифры.
    func zones(_ m: PlanMask, _ key: [Int]) -> [DevPlanAnalysis.Zone] {
        let cc = PlanComponents(m, value: 1, eight: true)
        guard let box = cc.info.dropFirst().max(by: { $0.count < $1.count }) else { return [] }
        let x = box.x0, y = box.y0, x2 = box.x1 + 1, y2 = box.y1 + 1
        let mn = max(3, Int(0.1 * Double(max(x2 - x, y2 - y)))), t = thin.and(m)
        let vv = t.opened(1, mn), hh = t.opened(mn, 1)
        var cols = [Bool](repeating: false, count: w), rows = [Bool](repeating: false, count: h)
        for yy in y..<y2 { for xx in x..<x2 { if vv.m[yy * w + xx] == 1 { cols[xx] = true }; if hh.m[yy * w + xx] == 1 { rows[yy] = true } } }
        let xs = Array(Set([x, x2] + PlanGeometry.runs(cols).map { ($0.0 + $0.1) / 2 })).sorted()
        let ys = Array(Set([y, y2] + PlanGeometry.runs(rows).map { ($0.0 + $0.1) / 2 })).sorted()
        let I = m.integral, total = Double(sum(I, x, y, x2, y2)), all = key.map { vals[$0] }.reduce(0, +), t3 = thin.dilated(1)
        var out: [DevPlanAnalysis.Zone] = []
        for k in key {
            let c = CGPoint(x: boxes[k].midX, y: boxes[k].midY)
            let others = key.filter { $0 != k }.map { CGPoint(x: boxes[$0].midX, y: boxes[$0].midY) }
            var best: (Double, [CGPoint])?
            for (i, x0) in xs.enumerated() where CGFloat(x0) < c.x {
                for x1 in xs[(i + 1)...] where CGFloat(x1) > c.x {
                    for (j, y0) in ys.enumerated() where CGFloat(y0) < c.y {
                        for y1 in ys[(j + 1)...] where CGFloat(y1) > c.y {
                            let r = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
                            if others.contains(where: { r.contains($0) }) { continue }
                            let inside = Double(sum(I, x0, y0, x1, y1)), er = inside / total / (vals[k] / all) - 1
                            // прямоугольник целиком в помещении, а не наполовину за стеной
                            if abs(er) > 0.06 || inside < 0.9 * Double((x1 - x0) * (y1 - y0)) { continue }
                            var on = 0, n = 0
                            func see(_ xx: Int, _ yy: Int) {
                                let i = min(max(yy, 0), h - 1) * w + min(max(xx, 0), w - 1)
                                if m.m[i] == 1 { n += 1; if t3.m[i] == 1 { on += 1 } }
                            }
                            for yy in y0..<y1 { see(x0, yy); see(x1, yy) }
                            for xx in x0..<x1 { see(xx, y0); see(xx, y1) }
                            let cov = Double(on) / Double(max(n, 1))
                            if cov > 0.75, best == nil || cov - 3 * abs(er) > best!.0 {
                                best = (cov - 3 * abs(er), [CGPoint(x: x0, y: y0), CGPoint(x: x1, y: y0), CGPoint(x: x1, y: y1), CGPoint(x: x0, y: y1)])
                            }
                        }
                    }
                }
            }
            if let b = best { out.append(DevPlanAnalysis.Zone(digit: k, corners: b.1)) }
        }
        return out
    }

    /// Строки, где длинная горизонтальная линия или грань стены начинается или кончается.
    private static func edges(_ t: PlanMask, _ mn: Int) -> [Int] {
        let o = t.opened(mn, 1), q = max(3, Int(0.6 * Double(mn)))
        var out: [Int] = []
        for y in 1..<max(o.h, 1) {
            var up = 0, dn = 0, hit = false
            for x in 0..<o.w {
                let a = o.m[y * o.w + x], b = o.m[(y - 1) * o.w + x]
                up = a == 1 && b == 0 ? up + 1 : 0
                dn = a == 0 && b == 1 ? dn + 1 : 0
                if up >= q || dn >= q { hit = true; break }
            }
            if hit { out.append(y) }
        }
        return out
    }

    /// Балкон: прямоугольник из тонких линий и граней стен с площадью, равной цифре; стены внутри вычитаем.
    func outside(_ W: PlanMask, _ inside: PlanMask, _ k: Int, _ mm: Double) -> [CGPoint]? {
        let want = vals[k] * 1e6 / mm / mm, b = boxes[k], rr = 2.6 * want.squareRoot()
        let x0 = max(0, Int(Double(b.midX) - rr)), y0 = max(0, Int(Double(b.midY) - rr))
        let x1 = min(w, Int(Double(b.midX) + rr)), y1 = min(h, Int(Double(b.midY) + rr)), mn = max(4, Int(0.35 * want.squareRoot()))
        guard x1 - x0 > mn, y1 - y0 > mn else { return nil }
        var t = PlanMask(w: x1 - x0, h: y1 - y0)
        for y in y0..<y1 { for x in x0..<x1 { t.m[(y - y0) * t.w + x - x0] = thin.m[y * w + x] } }
        let X = Self.edges(t.transposed, mn).map { $0 + x0 }, Y = Self.edges(t, mn).map { $0 + y0 }
        let WI = W.integral, OI = inside.integral, t3 = thin.dilated(2)
        let rowI = t3.integral
        func cover(_ ax: Int, _ ay: Int, _ bx: Int, _ by: Int) -> Double {
            Double(sum(rowI, ax, ay, bx, by)) / Double(max((bx - ax) * (by - ay), 1))
        }
        var best: (Double, Int, Int, Int, Int)?
        for xa in X where CGFloat(xa) < b.minX {
            for xb in X where CGFloat(xb) > b.maxX && xb - xa >= mn {
                for ya in Y where CGFloat(ya) < b.minY {
                    for yb in Y where CGFloat(yb) > b.maxY && yb - ya >= mn {
                        let ar = Double((xb - xa) * (yb - ya)), wa = Double(sum(WI, xa, ya, xb, yb))
                        let er = (ar - wa) / want - 1
                        if abs(er) > 0.05 || wa > 0.12 * ar || Double(sum(OI, xa, ya, xb, yb)) > 0.02 * ar { continue }
                        let cv = [cover(xa, ya, xb, ya + 1), cover(xa, yb - 1, xb, yb), cover(xa, ya, xa + 1, yb), cover(xb - 1, ya, xb, yb)]
                        guard let low = cv.min(), low >= 0.7 else { continue }
                        let s = cv.reduce(0, +) / 4 - 8 * abs(er)
                        if best == nil || s > best!.0 { best = (s, xa, ya, xb, yb) }
                    }
                }
            }
        }
        guard let (_, xa, ya, xb, yb) = best else { return nil }
        var m = PlanMask(w: w, h: h)
        for y in ya..<yb { for x in xa..<xb where W.m[y * w + x] == 0 { m.m[y * w + x] = 1 } }
        let cc = PlanComponents(m, value: 1, eight: false)
        guard let id = cc.info.indices.dropFirst().max(by: { cc.info[$0].count < cc.info[$1].count }) else { return nil }
        for i in m.m.indices { m.m[i] = cc.lab[i] == Int32(id) ? 1 : 0 }
        let p = PlanGeometry.polygon(m.m, w: w, h: h, mm: mm)
        return p.count >= 4 ? p : nil
    }

    /// Коэффициент летних помещений — из таблички: «с ними» минус «без них» (27,20 − 23,78 = 3,42 → ×1).
    static func summer(_ rooms: [DevPlanAnalysis.Room], table: [Double]) -> (Double?, [Int]) {
        let v = rooms.map(\.planM2), all = v.reduce(0, +)
        func has(_ x: Double) -> Bool { table.contains { abs($0 - x) < 0.015 } }
        let order = v.indices.sorted { (rooms[$0].outside ? 0 : 1, v[$0]) < (rooms[$1].outside ? 0 : 1, v[$1]) }
        var sets = order.map { [$0] }
        for i in order.indices { for j in order.indices where j > i { sets.append([order[i], order[j]]) } }
        for c in sets {
            let s = c.map { v[$0] }.reduce(0, +)
            for q in [1.0, 0.5, 0.3] where has(all - s) && has(all - s + q * s) { return (q, c) }
        }
        return (nil, [])
    }

    // MARK: Двери, окна и типы

    /// Дуга нашлась с допуском на толщину линии: уточняем центр и радиус по её середине (размытая карта тонких линий).
    private static func refine(_ T: PlanMask, _ a: Arc) -> Arc {
        var b = a
        T.m.withUnsafeBufferPointer { m in
            func dark(_ u: Double, _ v: Double) -> Int {
                let x = Int(u.rounded()), y = Int(v.rounded())
                guard x >= 2, y >= 2, x < T.w - 2, y < T.h - 2 else { return 0 }
                var n = 0
                for j in -2...2 { for i in -2...2 { n += Int(m[(y + j) * T.w + x + i]) } }
                return n
            }
            for (step, n) in [(3.0, 5), (1.0, 3)] {
                var all: [(Int, Double, Double, Double)] = [], top = 0
                for i in -n...n {
                    for j in -n...n {
                        for k in -n...n {
                            let c = b.c + Double(i) * step, y = b.line + Double(j) * step, r = b.r + Double(k) * step
                            var s = 0
                            for g in angles { s += dark(c + Double(b.dir) * r * g.0, y + Double(b.side) * r * g.1) }
                            if s + 5 >= top { all.append((s, c, y, r)) }
                            top = max(top, s)
                        }
                    }
                }
                // плато — берём середину
                let best = all.filter { $0.0 + 4 >= top }, q = Double(best.count)
                guard top > 0, q > 0 else { return }
                b.c = best.reduce(0) { $0 + $1.1 } / q
                b.line = best.reduce(0) { $0 + $1.2 } / q
                b.r = best.reduce(0) { $0 + $1.3 } / q
            }
        }
        return b
    }

    /// Слои одного проёма → одна дверь или окно; комнаты по обе стороны — по контурам; балконный блок → дверь и окно.
    func merge(_ p: Pass, _ rooms: [DevPlanAnalysis.Room], _ mm: Double) -> [DevPlanAnalysis.Opening] {
        struct Item { var o: DevPlanAnalysis.Opening; var h: Bool; var s: Double; var e: Double; var y0: Int; var y1: Int; var face: Bool }
        let lines = thin.minus(p.walls.dilated(1)), linesT = lines.transposed
        var groups: [[Gap]] = []
        for o in p.gaps.sorted(by: { $0.y0 < $1.y0 }) {
            if let i = groups.firstIndex(where: { g in
                guard g[0].horizontal == o.horizontal, let lo = g.map(\.s).min(), let hi = g.map(\.e).max(), let end = g.map({ $0.y0 + $0.t }).max() else { return false }
                return Double(min(hi, o.e) - max(lo, o.s)) >= 0.7 * Double(min(hi - lo, o.len)) && Double(o.y0 - end) <= 0.6 * Self.hw
            }) { groups[i].append(o) } else { groups.append([o]) }
        }
        var items: [Item] = []
        for g in groups {
            // слой с откосами важнее широкого куска фасада
            guard let big = g.max(by: { ($0.face ? 1 : 0, $0.len * $0.t) < ($1.face ? 1 : 0, $1.len * $1.t) }), var y0 = g.map(\.y0).min(), var y1 = g.map({ $0.y0 + $0.t }).max() else { continue }
            let k = g.first { $0.kind == .double } ?? g.first { $0.kind == .door } ?? g.first { $0.kind == .block }
            let m = k ?? big, horizontal = m.horizontal
            func P(_ u: Double, _ v: Double) -> CGPoint { horizontal ? CGPoint(x: u, y: v) : CGPoint(x: v, y: u) }
            // у окна ниша и подоконник бывают не в проёме — смотрим дальше
            let window = k.map { $0.kind == .block } ?? g.contains { $0.glass >= 2 }
            func side(_ sg: Int, _ steps: [Int]) -> (room: Int, d: Int)? {
                for d in steps {
                    let y = Double(sg < 0 ? y0 - d : y1 + d)
                    var votes: [Int: Int] = [:]
                    for t in [0.5, 0.3, 0.7, 0.15, 0.85] {
                        let q = P(Double(m.s) + t * Double(m.len), y)
                        if let r = rooms.firstIndex(where: { DevPlanOCR.pointInPolygon(q, $0.corners) }) { votes[r, default: 0] += 1 }
                    }
                    if let b = votes.max(by: { $0.value < $1.value }) { return (b.key, d) }
                }
                return nil
            }
            let far: [Int] = window ? [4, 9, 16, 26, 40, 56] : [4, 9, 16, 26]
            let sa = side(-1, far), sb = side(1, far), a = sa?.room, b = sb?.room
            if a == b { continue }
            // слой у стены не нашёлся (наклонный план) — окно всё равно на всю толщину стены, до комнаты
            if window {
                let near: [Int] = Array(stride(from: 1, through: 56, by: 2))
                if let d = sa?.d, d > 9, let e = side(-1, near)?.d { y0 -= e }
                if let d = sb?.d, d > 9, let e = side(1, near)?.d { y1 += e }
            }
            let mid = Double(y0 + y1) / 2
            func add(_ kind: DevPlanAnalysis.OpeningKind, _ s: Double, _ e: Double, _ arc: Arc?) {
                guard (e - s) * mm >= 350 else { return }
                var o = DevPlanAnalysis.Opening(kind: kind, a: P(s, mid), b: P(e, mid), thickness: Double(y1 - y0), rooms: [a, b])
                if let arc {
                    o.swing = P((s + e) / 2, arc.side < 0 ? Double(y0) - 0.5 * Self.hw : Double(y1) + 0.5 * Self.hw)
                    if kind == .door { o.hinge = P(abs(arc.c - s) < abs(arc.c - e) ? s : e, mid) }
                }
                items.append(Item(o: o, h: horizontal, s: s, e: e, y0: y0, y1: y1, face: m.face))
            }
            let s = Double(m.s), e = Double(m.e)
            switch k?.kind {
            case .double: add(.double, s, e, m.arcs.first)
            case .door:
                var p = s, q = e
                let len = e - s
                // ширина двери — проём в стене; по створке — если одна створка шире метра (нарисован толстый короб) или рядом большая глухая часть
                if let arc = m.arcs.first.map({ Self.refine(horizontal ? lines : linesT, $0) }),
                   (len * mm > 1020 && arc.r < 0.93 * len) || (arc.r < 0.8 * len && (len - arc.r) * mm > 150) {
                    p = max(min(arc.c, arc.c + Double(arc.dir) * arc.r), s)
                    q = min(max(arc.c, arc.c + Double(arc.dir) * arc.r), e)
                    if (p - s) * mm < 25 { p = s }
                    if (e - q) * mm < 25 { q = e }
                }
                add(.door, p, q, m.arcs.first)
            case .block:
                guard let arc = m.arcs.first.map({ Self.refine(horizontal ? lines : linesT, $0) }) else { continue }
                var p = max(min(arc.c, arc.c + Double(arc.dir) * arc.r), s), q = min(max(arc.c, arc.c + Double(arc.dir) * arc.r), e)
                if (p - s) * mm < 160 { p = s }
                if (e - q) * mm < 160 { q = e }
                add(.door, p, q, arc)
                add(.window, s, p, nil)
                add(.window, q, e, nil)
            case nil: add(g.contains { $0.glass >= 2 } ? .window : .opening, s, e, nil)
            }
        }
        // одно и то же нашли дважды — остаётся дверь, потом окно с откосами (длинное), потом короткое
        func rank(_ k: DevPlanAnalysis.OpeningKind) -> Int { k == .double ? 0 : k == .door ? 1 : k == .window ? 2 : 3 }
        func order(_ i: Item) -> Double { i.o.kind == .window ? (i.face ? 0 : 1e5) - (i.e - i.s) : i.e - i.s }
        var keep: [Item] = []
        for o in items.sorted(by: { (rank($0.o.kind), order($0)) < (rank($1.o.kind), order($1)) }) {
            // кусок фасада рядом с настоящим окном
            if o.o.kind == .window, !o.face, keep.contains(where: { $0.o.kind == .window && $0.face && $0.h == o.h && Set($0.o.rooms) == Set(o.o.rooms) }) { continue }
            let dup = keep.contains { q in
                q.h == o.h && Set(q.o.rooms) == Set(o.o.rooms)
                    && min(q.e, o.e) - max(q.s, o.s) > 0.3 * min(q.e - q.s, o.e - o.s)
                    && Double(max(q.y0, o.y0) - min(q.y1, o.y1)) < Self.hw
            }
            if !dup { keep.append(o) }
        }
        return keep.map(\.o)
    }

    /// Тип — по рисунку (сантехника, конфорки, окна, входная дверь), потом по площади.
    func guessTypes(_ rooms: inout [DevPlanAnalysis.Room], _ ops: [DevPlanAnalysis.Opening], _ summer: [Int], _ mm: Double) {
        struct Facts { var win = false; var entry = false; var doors = 0 }
        var facts = [Facts](repeating: Facts(), count: rooms.count)
        for i in rooms.indices {
            var m = PlanMask(w: w, h: h)
            PlanGeometry.fill(rooms[i].corners, into: &m)
            let cc = PlanComponents(m.minus(thin), value: 1, eight: false)
            let big = cc.info.indices.dropFirst().max { cc.info[$0].count < cc.info[$1].count }
            var fig = 0.0, rings = 0
            for j in cc.info.indices.dropFirst() where j != big {
                let c = cc.info[j], a = Double(c.count) * mm * mm / 1e6
                let ww = Double(c.x1 - c.x0 + 1), hh = Double(c.y1 - c.y0 + 1), fill = Double(c.count) / (ww * hh)
                if a > 0.02, a < 2.2 { fig += a }
                if ww * mm > 90, ww * mm < 330, ww / hh > 0.8, ww / hh < 1.25, fill > 0.25, fill < 0.9 { rings += 1 }
            }
            rooms[i].figures = fig / rooms[i].planM2
            rooms[i].rings = rings
            for o in ops where o.rooms.contains(i) {
                if o.kind == .window { facts[i].win = true } else { facts[i].doors += 1 }
                if o.kind == .door || o.kind == .double, o.rooms.contains(nil) { facts[i].entry = true }
            }
        }
        for i in rooms.indices {
            let r = rooms[i], f = facts[i], a = r.planM2
            if r.outside { rooms[i].type = .balcony }
            else if summer.contains(i) { rooms[i].type = .loggia }
            else if r.digits.count > 1 { rooms[i].type = .kitchenLiving }
            else if f.entry, a < 12 { rooms[i].type = .hallway }
            else if a <= 8, !f.win, r.figures >= 0.08 { rooms[i].type = a < 2.2 ? .toilet : .combinedBath }
            else if a <= 6, f.win, r.figures < 0.2, r.rings < 2 { rooms[i].type = .loggia }
            else if f.doors >= 3, !f.win { rooms[i].type = .hallway }
            else if a < 6, !f.win { rooms[i].type = .wardrobe }
            else if r.rings >= 2 { rooms[i].type = a >= 14 ? .kitchenLiving : .kitchen }
        }
        if rooms.contains(where: { $0.type == .toilet }), let i = rooms.firstIndex(where: { $0.type == .combinedBath }) { rooms[i].type = .bathroom }
        var rest = rooms.indices.filter { rooms[$0].type == nil }.sorted { rooms[$0].planM2 > rooms[$1].planM2 }
        if !rooms.contains(where: { $0.type == .kitchen || $0.type == .kitchenLiving }), !rest.isEmpty {
            let i = rest.first { rooms[$0].rings >= 1 && rooms[$0].figures >= 0.08 } ?? rest[0]
            rooms[i].type = rooms[i].planM2 >= 14 ? .kitchenLiving : .kitchen
            rest.removeAll { $0 == i }
        }
        let open = rooms.contains { $0.type == .kitchenLiving }
        for (j, i) in rest.enumerated() { rooms[i].type = j == 0 && rest.count > 1 && !open ? .living : .bedroom }
    }
}
