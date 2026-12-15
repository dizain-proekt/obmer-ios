import SwiftUI
import UIKit
import Vision
import VisionKit

// MARK: - Маска стен, «Волшебная палочка» и прилипание «Рамки» (0.7.1, 100% офлайн)

/// Рабочая бинарная маска стен плана застройщика (уменьшена до ~1400 px по длинной стороне).
/// Построена по проверенному прототипу на реальных планах ПИК (ч/б и цветные рендеры), БТИ и плане теста Т7.
///
/// 0.7.3 (тест Т7): все пороги — в миллиметрах через масштаб (до масштаба — доли рабочей картинки, она уже
/// обрезана по квартире), поэтому выступы и ниши от 60–100 мм остаются, а дверь 1 м закрывается точно.
/// Тонкие длинные линии считаются стеной (окно), только если оба конца упираются в толстую стену той же оси:
/// край столешницы, ванны, шкафа — мебель. Толстые куски (колонны, пилоны) не «продлеваются» через комнату.
struct DevPlanMask: Sendable {
    let width: Int
    let height: Int
    /// Коэффициенты пересчёта: workX = origX * scaleX, workY = origY * scaleY.
    let scaleX: Double
    let scaleY: Double
    /// Горизонтальные стены (0/1), размер width * height.
    let horiz: [UInt8]
    /// Вертикальные стены (0/1), размер width * height.
    let vert: [UInt8]
    /// Барьер для flood-fill (стены с закрытыми дверными проёмами), размер width * height.
    let barrier: [UInt8]
    /// 0.7.3: яркость рабочей картинки (0…255) — для доводки сторон по краю линии стены.
    let gray: [UInt8]
    /// 0.7.3: миллиметров в пикселе рабочей маски (nil — масштаб ещё не известен).
    let mmPerWorkPx: Double?

    enum WandResult: Sendable {
        case success(corners: [CGPoint], areaPx: Double)
        case failed(String)
    }

    // MARK: - Построение маски (запускать в Task.detached)

    /// mmPerPx — масштаб исходной картинки, если уже известен: тогда все пороги в миллиметрах
    /// (стена ≥ 300 мм, дверь до 1,05 м, ступенька ≥ 60 мм), иначе — доли рабочей картинки.
    static func build(from image: UIImage, maxSide: Int = 1400, mmPerPx: Double? = nil) -> DevPlanMask? {
        guard let cg = image.cgImage else { return nil }
        let origW = cg.width
        let origH = cg.height
        guard origW >= 32, origH >= 32 else { return nil }

        let longest = max(origW, origH)
        let baseScale = min(1.0, Double(maxSide) / Double(longest))
        let w = max(32, Int((Double(origW) * baseScale).rounded()))
        let h = max(32, Int((Double(origH) * baseScale).rounded()))
        let scaleX = Double(w) / Double(origW)
        let scaleY = Double(h) / Double(origH)
        let count = w * h

        // Рендерим уменьшенную картинку в RGBA8
        var rgba = [UInt8](repeating: 255, count: count * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let ok = rgba.withUnsafeMutableBytes { buf -> Bool in
            guard let base = buf.baseAddress,
                  let ctx = CGContext(data: base, width: w, height: h,
                                      bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: colorSpace, bitmapInfo: bitmapInfo) else { return false }
            ctx.interpolationQuality = .medium
            ctx.setFillColor(UIColor.white.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }

        // Яркость (0..255), цветность и гистограмма
        var gray = [Float](repeating: 255, count: count)
        var gray8 = [UInt8](repeating: 255, count: count)
        var chroma = [UInt8](repeating: 0, count: count)
        var hist = [Int](repeating: 0, count: 256)
        var colorPixels = 0
        var blackPixels = 0

        for i in 0..<count {
            let o = i * 4
            let r = Int(rgba[o])
            let g = Int(rgba[o + 1])
            let b = Int(rgba[o + 2])
            let y = 0.299 * Float(r) + 0.587 * Float(g) + 0.114 * Float(b)
            gray[i] = y
            let yi = min(255, max(0, Int(y)))
            gray8[i] = UInt8(yi)
            hist[yi] += 1
            if y < 48 { blackPixels += 1 }
            let ch = max(r, max(g, b)) - min(r, min(g, b))
            chroma[i] = UInt8(ch)
            if ch > 20 { colorPixels += 1 }
        }

        let colorRatio = Double(colorPixels) / Double(count)
        let blackRatio = Double(blackPixels) / Double(count)

        // 85-й перцентиль яркости (фон)
        let target85 = Int(Double(count) * 0.85)
        var acc = 0
        var p85: Float = 240
        for v in 0..<256 {
            acc += hist[v]
            if acc >= target85 { p85 = Float(v); break }
        }

        let workLongest = max(w, h)
        let mmW: Double? = mmPerPx.flatMap { $0 > 0 ? $0 / scaleX : nil }
        /// Порог в пикселях маски: в мм, если масштаб известен, иначе доля длинной стороны рабочей картинки.
        func px(_ mm: Double, _ frac: Double, _ lo: Int) -> Int {
            if let mmW { return max(lo, Int((mm / mmW).rounded())) }
            return max(lo, Int((Double(workLongest) * frac).rounded()))
        }

        let isColorRender = colorRatio > 0.04 && blackRatio > 0.015
        var rawDark = [UInt8](repeating: 0, count: count)

        enum PlanMode { case colorRender, bwThick, bwThin }
        let mode: PlanMode
        var wallSeedH: [UInt8]
        var wallSeedV: [UInt8]
        let minWallLen: Int
        let gapR: Int

        if isColorRender {
            mode = .colorRender
            for i in 0..<count {
                if gray[i] < 58 && chroma[i] < 35 { rawDark[i] = 1 }
            }
            wallSeedH = erode1DV(rawDark, w: w, h: h, radius: 1)
            wallSeedV = erode1DH(rawDark, w: w, h: h, radius: 1)
            minWallLen = px(300, 0.032, 6)
            gapR = px(525, 0.045, 6)
        } else {
            let locMean = boxMean(gray, w: w, h: h, r: 18)
            let globThr = min(Float(165), max(Float(95), p85 - 45))
            var rawSum = 0
            for i in 0..<count {
                let g = gray[i]
                if g < globThr && (g < locMean[i] - 20 || g < 75) {
                    rawDark[i] = 1
                    rawSum += 1
                }
            }
            let veryThickH = erode1DV(rawDark, w: w, h: h, radius: 2)
            let veryThickV = erode1DH(rawDark, w: w, h: h, radius: 2)
            var thickSum = 0
            for i in 0..<count {
                if veryThickH[i] != 0 || veryThickV[i] != 0 { thickSum += 1 }
            }
            let thickRatio = Double(thickSum) / Double(max(1, rawSum))

            if thickRatio > 0.25 {
                mode = .bwThick
                wallSeedH = erode1DV(rawDark, w: w, h: h, radius: 1)
                wallSeedV = erode1DH(rawDark, w: w, h: h, radius: 1)
                minWallLen = px(300, 0.028, 6)
                gapR = px(525, 0.056, 6)
            } else {
                mode = .bwThin
                let solid = dilate1DH(dilate1DV(rawDark, w: w, h: h, radius: 1), w: w, h: h, radius: 1)
                wallSeedH = solid
                wallSeedV = solid
                minWallLen = px(300, 0.046, 8)
                gapR = px(525, 0.038, 6)
            }
        }

        let rOpen = minWallLen / 2
        var horiz = dilate1DH(erode1DH(wallSeedH, w: w, h: h, radius: rOpen), w: w, h: h, radius: rOpen)
        var vert = dilate1DV(erode1DV(wallSeedV, w: w, h: h, radius: rOpen), w: w, h: h, radius: rOpen)

        if mode == .bwThick || mode == .colorRender {
            horiz = dilate1DV(horiz, w: w, h: h, radius: 1)
            vert = dilate1DH(vert, w: w, h: h, radius: 1)
        }

        // Толстые стены по своей длинной оси: толстая вертикальная стена тоже даёт «горизонтальные»
        // отрезки (её ширина ≥ minWall) — их нельзя продлевать и «закрывать» поперёк комнаты
        func oriented(_ hz: [UInt8], _ vt: [UInt8]) -> (h: [UInt8], v: [UInt8], hr: [Int32], vr: [Int32]) {
            var any = [UInt8](repeating: 0, count: count)
            for i in 0..<count where hz[i] != 0 || vt[i] != 0 { any[i] = 1 }
            let hr = runLengthsH(any, w: w, h: h)
            let vr = runLengthsV(any, w: w, h: h)
            var ho = [UInt8](repeating: 0, count: count)
            var vo = [UInt8](repeating: 0, count: count)
            for i in 0..<count {
                if hz[i] != 0 && hr[i] >= vr[i] { ho[i] = 1 }
                if vt[i] != 0 && vr[i] >= hr[i] { vo[i] = 1 }
            }
            return (ho, vo, hr, vr)
        }
        let thick = oriented(horiz, vert)

        // Для bwThick — тонкие длинные линии окон, если оба конца упираются в толстую стену той же оси
        if mode == .bwThick {
            let winR = px(450, 0.038, 8)
            let reach = px(150, 0.01, 3)
            let raw1 = dilate1DH(dilate1DV(rawDark, w: w, h: h, radius: 1), w: w, h: h, radius: 1)
            let winH = dilate1DH(erode1DH(raw1, w: w, h: h, radius: winR), w: w, h: h, radius: winR)
            let winV = dilate1DV(erode1DV(raw1, w: w, h: h, radius: winR), w: w, h: h, radius: winR)
            let keepH = bridging(winH, thick: horiz, w: w, h: h, vertical: false, reach: reach)
            let keepV = bridging(winV, thick: vert, w: w, h: h, vertical: true, reach: reach)
            for i in 0..<count {
                if keepH[i] != 0 { horiz[i] = 1 }
                if keepV[i] != 0 { vert[i] = 1 }
            }
        }

        // 1D-закрытие дверных проёмов вдоль каждой оси (только по длинной оси стены)
        let all = oriented(horiz, vert)
        let horizClosed = erode1DH(dilate1DH(all.h, w: w, h: h, radius: gapR), w: w, h: h, radius: gapR)
        let vertClosed = erode1DV(dilate1DV(all.v, w: w, h: h, radius: gapR), w: w, h: h, radius: gapR)

        var combined = [UInt8](repeating: 0, count: count)
        for i in 0..<count {
            if horizClosed[i] != 0 || vertClosed[i] != 0 { combined[i] = 1 }
        }

        // 0.7.2 (тест Т6: «Палочка» залила кухню и спальню через дверь у угла). Продлеваем концы стен
        // вдоль их оси до ближайшей другой стены, если зазор не больше ширины двери с запасом (1,05 м).
        // 0.7.3: только тонкие стены (≤ 260 мм) и без «своего продолжения» у конца (тест Т7: дверь спальни).
        let maxGap = px(1050, 0.08, 8)
        let maxThick = px(260, 0.02, 4)
        var anyWall = combined
        for i in 0..<count where horiz[i] != 0 || vert[i] != 0 { anyWall[i] = 1 }
        let extV = extendEnds(thick.v, other: anyWall, perp: all.hr, w: w, h: h, vertical: true,
                              maxGap: maxGap, minRun: minWallLen, maxThick: maxThick)
        let extH = extendEnds(thick.h, other: anyWall, perp: all.vr, w: w, h: h, vertical: false,
                              maxGap: maxGap, minRun: minWallLen, maxThick: maxThick)
        for i in 0..<count where extV[i] != 0 || extH[i] != 0 { combined[i] = 1 }

        let barrier = dilate1DH(dilate1DV(combined, w: w, h: h, radius: 1), w: w, h: h, radius: 1)

        return DevPlanMask(width: w, height: h, scaleX: scaleX, scaleY: scaleY, horiz: horiz, vert: vert,
                           barrier: barrier, gray: gray8, mmPerWorkPx: mmW)
    }

    /// Длина горизонтального отрезка, в который входит пиксель.
    private static func runLengthsH(_ a: [UInt8], w: Int, h: Int) -> [Int32] {
        var out = [Int32](repeating: 0, count: w * h)
        for y in 0..<h {
            let row = y * w
            var x = 0
            while x < w {
                if a[row + x] == 0 { x += 1; continue }
                let s = x
                while x < w && a[row + x] != 0 { x += 1 }
                let len = Int32(x - s)
                for k in s..<x { out[row + k] = len }
            }
        }
        return out
    }

    /// Длина вертикального отрезка, в который входит пиксель.
    private static func runLengthsV(_ a: [UInt8], w: Int, h: Int) -> [Int32] {
        var out = [Int32](repeating: 0, count: w * h)
        for x in 0..<w {
            var y = 0
            while y < h {
                if a[y * w + x] == 0 { y += 1; continue }
                let s = y
                while y < h && a[y * w + x] != 0 { y += 1 }
                let len = Int32(y - s)
                for k in s..<y { out[k * w + x] = len }
            }
        }
        return out
    }

    /// Тонкая длинная линия — стена (окно), только если оба её конца в пределах reach упираются в толстую
    /// стену той же оси. Край столешницы, ванны «от стены до стены» (концы — у стен другой оси) — не стена.
    private static func bridging(_ lines: [UInt8], thick: [UInt8], w: Int, h: Int,
                                 vertical: Bool, reach: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: w * h)
        let nLines = vertical ? w : h
        let len = vertical ? h : w
        func idx(_ line: Int, _ t: Int) -> Int { vertical ? t * w + line : line * w + t }
        func thickNear(_ line: Int, _ t0: Int, _ t1: Int) -> Bool {
            for l in max(0, line - 1)...min(nLines - 1, line + 1) {
                for t in max(0, t0)..<min(len, t1) where thick[idx(l, t)] != 0 { return true }
            }
            return false
        }
        for line in 0..<nLines {
            var t = 0
            while t < len {
                if lines[idx(line, t)] == 0 { t += 1; continue }
                let s = t
                while t < len && lines[idx(line, t)] != 0 { t += 1 }
                let e = t
                if thickNear(line, s - reach, s + reach + 1) && thickNear(line, e - 1 - reach, e + reach) {
                    for k in s..<e { out[idx(line, k)] = 1 }
                }
            }
        }
        return out
    }

    // MARK: - «Волшебная палочка» (1 касание внутрь комнаты)

    /// blockers — уже обведённые комнаты (углы в px исходной картинки): для палочки это стены (тест Т7 п. 23).
    func magicWand(at origPoint: CGPoint, blockers: [[CGPoint]] = []) -> WandResult {
        guard origPoint.x.isFinite, origPoint.y.isFinite, abs(origPoint.x) < 1e6, abs(origPoint.y) < 1e6 else { return .failed("Точка вне плана") }
        var tx = Int((Double(origPoint.x) * scaleX).rounded())
        var ty = Int((Double(origPoint.y) * scaleY).rounded())
        guard tx >= 0, tx < width, ty >= 0, ty < height else {
            return .failed("Точка вне плана")
        }
        var bar = barrier
        if !blockers.isEmpty {
            for poly in blockers { rasterize(poly, into: &bar) }
            if bar[ty * width + tx] != 0 && barrier[ty * width + tx] == 0 {
                return .failed("Эта комната уже обведена")
            }
        }

        // Если ткнули на линию — ищем ближайшую свободную точку в радиусе 10 px
        if bar[ty * width + tx] != 0 {
            var found: (Int, Int)?
            outer: for r in 1...10 {
                for dy in -r...r {
                    for dx in -r...r {
                        let nx = tx + dx, ny = ty + dy
                        if nx >= 0, nx < width, ny >= 0, ny < height, bar[ny * width + nx] == 0 {
                            found = (nx, ny)
                            break outer
                        }
                    }
                }
            }
            guard let f = found else {
                return .failed("Нажмите внутрь комнаты, не на стену")
            }
            tx = f.0
            ty = f.1
        }

        // BFS flood-fill с защитой от утечки
        let total = width * height
        let maxArea = Int(Double(total) * 0.45)
        var visited = [UInt8](repeating: 0, count: total)
        var queue = [Int]()
        queue.reserveCapacity(min(maxArea, 65536))
        let startIdx = ty * width + tx
        visited[startIdx] = 1
        queue.append(startIdx)
        var head = 0
        var count = 0
        var touchedBorder = false
        var minX = tx, maxX = tx, minY = ty, maxY = ty

        while head < queue.count {
            let idx = queue[head]
            head += 1
            count += 1
            if count > maxArea {
                return .failed("Стены не замкнуты или мешает мебель — проведите «Рамкой»")
            }
            let x = idx % width
            let y = idx / width
            if x == 0 || y == 0 || x == width - 1 || y == height - 1 {
                touchedBorder = true
                break
            }
            if x < minX { minX = x }
            if x > maxX { maxX = x }
            if y < minY { minY = y }
            if y > maxY { maxY = y }

            let n1 = idx + 1
            if visited[n1] == 0 && bar[n1] == 0 { visited[n1] = 1; queue.append(n1) }
            let n2 = idx - 1
            if visited[n2] == 0 && bar[n2] == 0 { visited[n2] = 1; queue.append(n2) }
            let n3 = idx + width
            if visited[n3] == 0 && bar[n3] == 0 { visited[n3] = 1; queue.append(n3) }
            let n4 = idx - width
            if visited[n4] == 0 && bar[n4] == 0 { visited[n4] = 1; queue.append(n4) }
        }

        if touchedBorder {
            return .failed("Стены не замкнуты или мешает мебель — проведите «Рамкой»")
        }
        if count < 150 {
            return .failed("Область слишком маленькая — проведите «Рамкой»")
        }

        // Заполняем внутренние дырки (текст/мебель) + сглаживаем тонкие щели (30 мм; до масштаба — 1 px)
        var filled = Self.fillHoles(visited, w: width, h: height, minX: minX, maxX: maxX, minY: minY, maxY: maxY)
        let sr = mmPerWorkPx.map { max(1, Int((30.0 / $0).rounded())) } ?? 1
        filled = Self.dilate1DH(Self.dilate1DV(filled, w: width, h: height, radius: sr), w: width, h: height, radius: sr)
        filled = Self.erode1DH(Self.erode1DV(filled, w: width, h: height, radius: sr), w: width, h: height, radius: sr)

        let contour = Self.traceOuterContour(filled, w: width, h: height)
        guard contour.count >= 8 else {
            return .failed("Стены не нашли. Обведите комнату рамкой")
        }

        // 0.7.3 (тест Т7 п. 22): упрощение в миллиметрах — выступ или ниша от 60 мм остаются углами
        let longest = Double(max(width, height))
        let eps: Double, minEdge: Double
        if let mmW = mmPerWorkPx {
            eps = max(1.0, 25.0 / mmW)
            minEdge = max(2.0, 60.0 / mmW)
        } else {
            eps = max(2.0, longest * 0.004)
            minEdge = max(4.0, longest * 0.008)
        }
        var polyWork = Self.simplifyAndOrthogonalize(contour, eps: eps, minEdge: minEdge, orthoDeg: 14.0)
        guard polyWork.count >= 3 else {
            return .failed("Стены не нашли. Обведите комнату рамкой")
        }
        // доводка сторон к краю линии стены по яркости (субпиксельно)
        polyWork = refineSides(polyWork)

        let invX = 1.0 / scaleX
        let invY = 1.0 / scaleY
        let corners = polyWork.map { CGPoint(x: $0.x * invX, y: $0.y * invY) }
        let areaPx = Self.polygonAreaPx(corners)
        guard areaPx > 200 else {
            return .failed("Область слишком маленькая — проведите «Рамкой»")
        }
        return .success(corners: corners, areaPx: areaPx)
    }

    /// Закрашивает многоугольник (углы в px исходной картинки) в маску рабочего размера (чёт-нечет по строкам).
    private func rasterize(_ poly: [CGPoint], into m: inout [UInt8]) {
        guard poly.count >= 3 else { return }
        let pts = poly.map { (Double($0.x) * scaleX, Double($0.y) * scaleY) }
        let ys = pts.map(\.1)
        let y0 = max(0, Int(floor(ys.min()!))), y1 = min(height - 1, Int(ceil(ys.max()!)))
        guard y0 <= y1 else { return }
        let n = pts.count
        for y in y0...y1 {
            let yc = Double(y) + 0.5
            var xs: [Double] = []
            for i in 0..<n {
                let a = pts[i], b = pts[(i + 1) % n]
                if (a.1 <= yc && b.1 > yc) || (b.1 <= yc && a.1 > yc) {
                    xs.append(a.0 + (yc - a.1) / (b.1 - a.1) * (b.0 - a.0))
                }
            }
            xs.sort()
            var k = 0
            while k + 1 < xs.count {
                let xa = max(0, Int((xs[k] - 0.5).rounded(.up)))
                let xb = min(width - 1, Int((xs[k + 1] - 0.5).rounded(.down)))
                if xa <= xb { for x in xa...xb { m[y * width + x] = 1 } }
                k += 2
            }
        }
    }

    /// 0.7.3: каждую осевую сторону двигаем к краю тёмной линии стены — по медиане яркости вдоль середины
    /// стороны (20–80 %), сдвиг −3…+4 px с шагом 0,25 px, переход через середину «светло → темно».
    /// Без этого контур палочки идёт на 1–2 px внутрь комнаты (−5…−10 % площади).
    func refineSides(_ poly: [CGPoint]) -> [CGPoint] {
        let n = poly.count
        guard n >= 3 else { return poly }
        var P = poly
        var area2 = 0.0
        for i in 0..<n {
            let a = P[i], b = P[(i + 1) % n]
            area2 += Double(a.x * b.y - b.x * a.y)
        }
        let sgn: Double = area2 > 0 ? 1 : -1
        let offs: [Double] = stride(from: -3.0, through: 4.0, by: 0.25).map { $0 }
        for i in 0..<n {
            let a = P[i], b = P[(i + 1) % n]
            let dx = Double(b.x - a.x), dy = Double(b.y - a.y)
            let L = hypot(dx, dy)
            guard L >= 6 else { continue }
            let isH = abs(dy) < 0.5 && abs(dx) > 0
            let isV = abs(dx) < 0.5 && abs(dy) > 0
            guard isH || isV else { continue }
            let nx = sgn > 0 ? dy / L : -dy / L
            let ny = sgn > 0 ? -dx / L : dx / L
            var prof: [Double] = []
            prof.reserveCapacity(offs.count)
            for o in offs {
                var vals: [UInt8] = []
                for k in 0..<24 {
                    let t = 0.2 + 0.6 * Double(k) / 23.0
                    let x = Int((Double(a.x) + dx * t + nx * o).rounded())
                    let y = Int((Double(a.y) + dy * t + ny * o).rounded())
                    if x >= 0, x < width, y >= 0, y < height { vals.append(gray[y * width + x]) }
                }
                if vals.isEmpty { prof.append(255); continue }
                vals.sort()
                let c = vals.count
                prof.append(c % 2 == 1 ? Double(vals[c / 2]) : (Double(vals[c / 2 - 1]) + Double(vals[c / 2])) / 2)
            }
            let lo = prof.min() ?? 0
            let hi = zip(offs, prof).filter { $0.0 <= 0 }.map(\.1).max() ?? (prof.max() ?? 255)
            guard hi - lo >= 60 else { continue }
            let mid = (lo + hi) / 2
            var best: Double?
            for j in 1..<offs.count where prof[j - 1] > mid && mid >= prof[j] {
                let t = (prof[j - 1] - mid) / max(1e-6, prof[j - 1] - prof[j])
                best = offs[j - 1] + t * (offs[j] - offs[j - 1])
                break
            }
            guard let d = best else { continue }
            let j = (i + 1) % n
            if isH {
                P[i].y += CGFloat(ny * d); P[j].y += CGFloat(ny * d)
            } else {
                P[i].x += CGFloat(nx * d); P[j].x += CGFloat(nx * d)
            }
        }
        return P
    }

    /// 0.7.3 (тест Т7 п. 24): ближайшая к точке линия стены (по маске) в радиусе radiusPx исходных пикселей —
    /// угол «Точек» прилипает к стене по каждой оси отдельно. Нет стены рядом — координата не меняется.
    func snapToWall(_ origPoint: CGPoint, radiusPx: Double) -> CGPoint {
        let cx = Int(Double(origPoint.x) * scaleX)
        let cy = Int(Double(origPoint.y) * scaleY)
        let r = max(2, Int((radiusPx * scaleX).rounded()))
        guard cx >= 0, cx < width, cy >= 0, cy < height else { return origPoint }
        var out = origPoint
        // точка уже на стене — сторону комнаты не знаем, не трогаем
        if vert[cy * width + cx] == 0 {
            for d in 1...r {
                if cx + d < width && vert[cy * width + cx + d] != 0 { out.x = CGFloat(Double(cx + d) / scaleX); break }
                if cx - d >= 0 && vert[cy * width + cx - d] != 0 { out.x = CGFloat(Double(cx - d + 1) / scaleX); break }
            }
        }
        if horiz[cy * width + cx] == 0 {
            for d in 1...r {
                if cy + d < height && horiz[(cy + d) * width + cx] != 0 { out.y = CGFloat(Double(cy + d) / scaleY); break }
                if cy - d >= 0 && horiz[(cy - d) * width + cx] != 0 { out.y = CGFloat(Double(cy - d + 1) / scaleY); break }
            }
        }
        return out
    }

    // MARK: - «Быстрая рамка»: прилипание 4 сторон к ближайшим стенам

    func snapBox(_ rect: CGRect, searchWorkPx: Int = 16) -> CGRect {
        let r = rect.standardized
        let ix0 = Int((Double(r.minX) * scaleX).rounded())
        let iy0 = Int((Double(r.minY) * scaleY).rounded())
        let ix1 = Int((Double(r.maxX) * scaleX).rounded())
        let iy1 = Int((Double(r.maxY) * scaleY).rounded())
        guard ix1 - ix0 >= 10, iy1 - iy0 >= 10 else { return r }

        func snapX(_ ix: Int, inward: Int) -> Int {
            let yA = max(0, iy0 + 3)
            let yB = min(height, iy1 - 3)
            guard yB > yA else { return ix }
            let span = Double(yB - yA)
            var bestX = ix
            var bestScore = 0.25
            for dx in -searchWorkPx...searchWorkPx {
                let cx = ix + dx
                guard cx >= 0, cx < width else { continue }
                var sum = 0
                for y in yA..<yB { sum += Int(vert[y * width + cx]) }
                let score = Double(sum) / span - Double(abs(dx)) * 0.008
                if score > bestScore {
                    bestScore = score
                    bestX = cx
                }
            }
            if bestScore > 0.25 {
                var cx = bestX
                for _ in 0..<14 {
                    let nx = cx + inward
                    guard nx >= 0, nx < width else { break }
                    var sum = 0
                    for y in yA..<yB { sum += Int(vert[y * width + nx]) }
                    if Double(sum) / span > 0.25 { cx = nx } else { break }
                }
                return min(max(0, cx + inward), width - 1)
            }
            return ix
        }

        func snapY(_ iy: Int, inward: Int) -> Int {
            let xA = max(0, ix0 + 3)
            let xB = min(width, ix1 - 3)
            guard xB > xA else { return iy }
            let span = Double(xB - xA)
            var bestY = iy
            var bestScore = 0.25
            for dy in -searchWorkPx...searchWorkPx {
                let cy = iy + dy
                guard cy >= 0, cy < height else { continue }
                var sum = 0
                let row = cy * width
                for x in xA..<xB { sum += Int(horiz[row + x]) }
                let score = Double(sum) / span - Double(abs(dy)) * 0.008
                if score > bestScore {
                    bestScore = score
                    bestY = cy
                }
            }
            if bestScore > 0.25 {
                var cy = bestY
                for _ in 0..<14 {
                    let ny = cy + inward
                    guard ny >= 0, ny < height else { break }
                    var sum = 0
                    let row = ny * width
                    for x in xA..<xB { sum += Int(horiz[row + x]) }
                    if Double(sum) / span > 0.25 { cy = ny } else { break }
                }
                return min(max(0, cy + inward), height - 1)
            }
            return iy
        }

        let nx0 = snapX(ix0, inward: 1)
        let nx1 = snapX(ix1, inward: -1)
        let ny0 = snapY(iy0, inward: 1)
        let ny1 = snapY(iy1, inward: -1)
        guard nx1 - nx0 >= 8, ny1 - ny0 >= 8 else { return r }

        let invX = 1.0 / scaleX
        let invY = 1.0 / scaleY
        return CGRect(x: Double(nx0) * invX,
                      y: Double(ny0) * invY,
                      width: Double(nx1 - nx0) * invX,
                      height: Double(ny1 - ny0) * invY)
    }

    // MARK: - Продление концов стен (0.7.2)

    /// Для каждого участка стены этой оси длиной ≥ minRun ищет вдоль оси другую стену за концом;
    /// если зазор 1…maxGap пикселей — закрашивает его. vertical: стены идут по y (столбцы), иначе по x.
    /// 0.7.3: своё продолжение стены за концом (в other) пропускается — раньше зазор считался 0 и дверь у угла
    /// не закрывалась (тест Т7: кухня слилась со спальней); толстые куски (perp > maxThick) не продлеваются.
    private static func extendEnds(_ wall: [UInt8], other: [UInt8], perp: [Int32], w: Int, h: Int,
                                   vertical: Bool, maxGap: Int, minRun: Int, maxThick: Int) -> [UInt8] {
        var out = wall
        let lines = vertical ? w : h
        let len = vertical ? h : w
        func idx(_ line: Int, _ t: Int) -> Int { vertical ? t * w + line : line * w + t }
        for line in 0..<lines {
            var t = 0
            while t < len {
                if wall[idx(line, t)] == 0 { t += 1; continue }
                let s = t
                while t < len && wall[idx(line, t)] != 0 { t += 1 }
                let e = t
                guard e - s >= minRun else { continue }
                if Int(perp[idx(line, e - 1)]) > maxThick && Int(perp[idx(line, s)]) > maxThick { continue }
                // вперёд от конца
                var e0 = e
                while e0 < len && other[idx(line, e0)] != 0 { e0 += 1 }
                var g = 0
                var tt = e0
                while tt < len && other[idx(line, tt)] == 0 && g <= maxGap { tt += 1; g += 1 }
                if tt < len && other[idx(line, tt)] != 0 && g > 0 && g <= maxGap {
                    for k in e..<tt { out[idx(line, k)] = 1 }
                }
                // назад от начала
                var s0 = s - 1
                while s0 >= 0 && other[idx(line, s0)] != 0 { s0 -= 1 }
                g = 0
                tt = s0
                while tt >= 0 && other[idx(line, tt)] == 0 && g <= maxGap { tt -= 1; g += 1 }
                if tt >= 0 && other[idx(line, tt)] != 0 && g > 0 && g <= maxGap {
                    for k in (tt + 1)..<s { out[idx(line, k)] = 1 }
                }
            }
        }
        return out
    }

    // MARK: - Выравнивание контура «Точек» (0.7.2)

    private enum EdgeKind { case h, v, free }

    /// Приводит обведённый по точкам контур в порядок (тест Т6: «линии не ровные», «ступеньки»):
    /// - убирает точки на одной прямой и повторы;
    /// - стены с наклоном до tolDeg к главной оси делает строго по оси;
    /// - убирает микро-ступеньки короче minStepPx между параллельными стенами.
    /// pinned — углы соседних комнат: точка, стоящая на таком углу, не сдвигается (общая стена — одна).
    /// Если площадь от правки меняется больше чем на 15 %, возвращает контур как был.
    static func tidy(_ pts: [CGPoint], axis: Double, tolDeg: Double = 12, minStepPx: Double,
                     pinned: [CGPoint] = []) -> [CGPoint] {
        guard pts.count >= 3 else { return pts }
        let c0 = cos(-axis), s0 = sin(-axis)
        func rot(_ p: CGPoint, _ c: Double, _ s: Double) -> CGPoint {
            CGPoint(x: Double(p.x) * c - Double(p.y) * s, y: Double(p.x) * s + Double(p.y) * c)
        }
        func dist(_ a: CGPoint, _ b: CGPoint) -> Double { Double(hypot(b.x - a.x, b.y - a.y)) }
        let pins = pinned.map { rot($0, c0, s0) }
        func isPinned(_ p: CGPoint) -> Bool { pins.contains { dist($0, p) < 0.5 } }

        var P: [CGPoint] = []
        for p in pts {
            let q = rot(p, c0, s0)
            if let l = P.last, dist(l, q) <= 1.5 { continue }
            P.append(q)
        }
        if P.count > 1, dist(P[0], P[P.count - 1]) <= 1.5 { P.removeLast() }
        guard P.count >= 3 else { return pts }

        func kind(_ a: CGPoint, _ b: CGPoint) -> EdgeKind {
            var ang = atan2(Double(b.y - a.y), Double(b.x - a.x)) * 180.0 / .pi
            ang = ang.truncatingRemainder(dividingBy: 180.0)
            if ang < 0 { ang += 180.0 }
            if min(ang, 180.0 - ang) <= tolDeg { return .h }
            if abs(ang - 90.0) <= tolDeg { return .v }
            return .free
        }
        func dev(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> Double {
            let L = dist(a, b)
            if L < 1e-6 { return dist(p, a) }
            return abs(Double((b.x - a.x) * (a.y - p.y) - (a.x - p.x) * (b.y - a.y))) / L
        }

        var changed = true
        var loops = 0
        while changed && P.count > 3 && loops < 400 {
            changed = false
            loops += 1
            let n = P.count
            // точка на прямой или малый излом между стенами одного направления
            for i in 0..<n {
                let a = P[(i + n - 1) % n], v = P[i], b = P[(i + 1) % n]
                let k1 = kind(a, v), k2 = kind(v, b)
                let d = dev(v, a, b)
                // точка на углу соседней комнаты остаётся: на ней держится общая стена
                if isPinned(v) { continue }
                if d < 1.0 || (k1 == k2 && k1 != .free && d < minStepPx) {
                    P.remove(at: i)
                    changed = true
                    break
                }
            }
            if changed || n < 5 { continue }
            // микро-ступенька: короткое ребро между двумя параллельными стенами
            for i in 0..<n {
                let p0 = P[(i + n - 1) % n], p1 = P[i], p2 = P[(i + 1) % n], p3 = P[(i + 2) % n]
                let k0 = kind(p0, p1), k1 = kind(p1, p2), k2 = kind(p2, p3)
                if dist(p1, p2) < minStepPx && k0 == k2 && k0 != .free && k1 != k0
                    && !isPinned(p1) && !isPinned(p2) {
                    let j = (i + 1) % n
                    P.remove(at: max(i, j))
                    P.remove(at: min(i, j))
                    changed = true
                    break
                }
            }
        }
        let n = P.count
        guard n >= 3 else { return pts }

        var kinds = (0..<n).map { kind(P[$0], P[($0 + 1) % n]) }
        // две стены подряд одного направления (крупный излом) — короткую не выравниваем
        for i in 0..<n {
            let j = (i + 1) % n
            if kinds[i] != .free && kinds[i] == kinds[j] {
                let shorter = dist(P[i], P[j]) < dist(P[j], P[(j + 1) % n]) ? i : j
                kinds[shorter] = .free
            }
        }
        var X = P.map { Double($0.x) }
        var Y = P.map { Double($0.y) }
        let pinnedFlags = P.map { isPinned($0) }
        for i in 0..<n {
            let j = (i + 1) % n
            switch kinds[i] {
            case .h:
                if pinnedFlags[i] && pinnedFlags[j] { continue }
                let y = pinnedFlags[i] ? Y[i] : pinnedFlags[j] ? Y[j] : (Double(P[i].y) + Double(P[j].y)) / 2
                Y[i] = y; Y[j] = y
            case .v:
                if pinnedFlags[i] && pinnedFlags[j] { continue }
                let x = pinnedFlags[i] ? X[i] : pinnedFlags[j] ? X[j] : (Double(P[i].x) + Double(P[j].x)) / 2
                X[i] = x; X[j] = x
            case .free:
                break
            }
        }
        let c1 = cos(axis), s1 = sin(axis)
        let out = (0..<n).map { rot(CGPoint(x: X[$0], y: Y[$0]), c1, s1) }
        let a0 = polygonAreaPx(pts), a1 = polygonAreaPx(out)
        if a0 > 0, abs(a1 - a0) / a0 > 0.15 { return pts }
        return out
    }

    // MARK: - Геометрия и 1D-морфология O(W*H)

    /// Порог `fixtureM2`: столько м² замкнутых фигур (ванна, унитаз, раковина) внутри контура — это санузел.
    /// Синтетика и план Т7: прихожие и коридоры 0 м² (дуги дверей открыты в проём), санузлы 1,1–1,6 м²,
    /// туалет 0,2 м².
    static let sanitaryM2 = 0.15

    /// 0.7.3 (повторное ревью): сантехника внутри контура — по замкнутым фигурам, а не по доле тёмного.
    /// Белое заливается от всего, что снаружи контура (через проёмы — и сектор открытой двери), и от цифры
    /// площади. Белые места внутри, куда заливка не дошла, — замкнутые фигуры; складываем те, что
    /// от 0,04 м² (дырки в цифрах мельче) и не больше 45 % комнаты (это сам пол, если двери нарисованы
    /// закрытыми). Точки — в px исходной картинки. nil — масштаба маски нет.
    func fixtureM2(_ corners: [CGPoint], seeds: [CGPoint], seedR: Double) -> Double? {
        guard let mm = mmPerWorkPx, mm > 0, corners.count >= 3 else { return nil }
        let pts = corners.map { CGPoint(x: Double($0.x) * scaleX, y: Double($0.y) * scaleY) }
        guard let minX = pts.map(\.x).min(), let maxX = pts.map(\.x).max(),
              let minY = pts.map(\.y).min(), let maxY = pts.map(\.y).max() else { return nil }
        let pad = max(6, 0.25 * Double(min(maxX - minX, maxY - minY)))
        let x0 = max(0, Int(Double(minX) - pad)), x1 = min(width - 1, Int(Double(maxX) + pad))
        let y0 = max(0, Int(Double(minY) - pad)), y1 = min(height - 1, Int(Double(maxY) + pad))
        guard x1 - x0 > 4, y1 - y0 > 4 else { return nil }
        let W = x1 - x0 + 1, H = y1 - y0 + 1, n = W * H
        // «бумага» — светлый край гистограммы окна; тёмное — на 35 темнее бумаги (не светлее 220)
        var hist = [Int](repeating: 0, count: 256)
        for y in y0...y1 { for x in x0...x1 { hist[Int(gray[y * width + x])] += 1 } }
        var acc = 0, paper = 255
        for v in stride(from: 255, through: 0, by: -1) {
            acc += hist[v]
            if acc >= n / 10 { paper = v; break }
        }
        let th = UInt8(max(120, min(220, paper - 35)))
        var free = [Bool](repeating: false, count: n)
        var inside = [Bool](repeating: false, count: n)
        var seen = [Bool](repeating: false, count: n)
        var queue = [Int]()
        queue.reserveCapacity(n)
        let sd = seeds.map { CGPoint(x: Double($0.x) * scaleX, y: Double($0.y) * scaleY) }
        let r2 = pow(max(3, seedR * scaleX), 2)
        var roomPx = 0
        for y in 0..<H {
            for x in 0..<W {
                let i = y * W + x
                free[i] = gray[(y + y0) * width + x + x0] >= th
                let p = CGPoint(x: Double(x + x0) + 0.5, y: Double(y + y0) + 0.5)
                inside[i] = DevPlanOCR.pointInPolygon(p, pts)
                if inside[i] { roomPx += 1 }
                guard free[i] else { continue }
                let seed = !inside[i] || sd.contains { pow(Double(p.x - $0.x), 2) + pow(Double(p.y - $0.y), 2) <= r2 }
                if seed { seen[i] = true; queue.append(i) }
            }
        }
        func spread(_ start: Int, _ mark: inout [Bool], _ q: inout [Int], allow: (Int) -> Bool) -> Int {
            var head = start, count = 0
            while head < q.count {
                let i = q[head]; head += 1; count += 1
                let x = i % W, y = i / W
                for (nx, ny) in [(x + 1, y), (x - 1, y), (x, y + 1), (x, y - 1)] where nx >= 0 && nx < W && ny >= 0 && ny < H {
                    let j = ny * W + nx
                    if !mark[j] && allow(j) { mark[j] = true; q.append(j) }
                }
            }
            return count
        }
        _ = spread(0, &seen, &queue) { free[$0] }
        // замкнутые белые места внутри контура — по одному
        let pxM2 = mm * mm / 1e6
        let floorPx = 0.45 * Double(roomPx)
        var total = 0.0
        for i in 0..<n where free[i] && inside[i] && !seen[i] {
            var q = [i]
            seen[i] = true
            let c = spread(0, &seen, &q) { free[$0] && inside[$0] }
            let m2 = Double(c) * pxM2
            if m2 >= 0.04 && Double(c) <= floorPx { total += m2 }
        }
        return total
    }

    static func polygonAreaPx(_ pts: [CGPoint]) -> Double {
        guard pts.count >= 3 else { return 0 }
        var s = 0.0
        for i in pts.indices {
            let p = pts[i], q = pts[(i + 1) % pts.count]
            s += Double(p.x * q.y - q.x * p.y)
        }
        return abs(s) * 0.5
    }

    private static func dilate1DH(_ src: [UInt8], w: Int, h: Int, radius: Int) -> [UInt8] {
        guard radius > 0 else { return src }
        var out = [UInt8](repeating: 0, count: w * h)
        var pref = [Int](repeating: 0, count: w + 1)
        for y in 0..<h {
            let row = y * w
            pref[0] = 0
            for x in 0..<w { pref[x + 1] = pref[x] + Int(src[row + x]) }
            for x in 0..<w {
                let x0 = max(0, x - radius)
                let x1 = min(w, x + radius + 1)
                if pref[x1] - pref[x0] > 0 { out[row + x] = 1 }
            }
        }
        return out
    }

    private static func erode1DH(_ src: [UInt8], w: Int, h: Int, radius: Int) -> [UInt8] {
        guard radius > 0 else { return src }
        var out = [UInt8](repeating: 0, count: w * h)
        var pref = [Int](repeating: 0, count: w + 1)
        for y in 0..<h {
            let row = y * w
            pref[0] = 0
            for x in 0..<w { pref[x + 1] = pref[x] + Int(src[row + x]) }
            for x in 0..<w {
                let x0 = max(0, x - radius)
                let x1 = min(w, x + radius + 1)
                if pref[x1] - pref[x0] == (x1 - x0) { out[row + x] = 1 }
            }
        }
        return out
    }

    private static func dilate1DV(_ src: [UInt8], w: Int, h: Int, radius: Int) -> [UInt8] {
        guard radius > 0 else { return src }
        var out = [UInt8](repeating: 0, count: w * h)
        var pref = [Int](repeating: 0, count: h + 1)
        for x in 0..<w {
            pref[0] = 0
            for y in 0..<h { pref[y + 1] = pref[y] + Int(src[y * w + x]) }
            for y in 0..<h {
                let y0 = max(0, y - radius)
                let y1 = min(h, y + radius + 1)
                if pref[y1] - pref[y0] > 0 { out[y * w + x] = 1 }
            }
        }
        return out
    }

    private static func erode1DV(_ src: [UInt8], w: Int, h: Int, radius: Int) -> [UInt8] {
        guard radius > 0 else { return src }
        var out = [UInt8](repeating: 0, count: w * h)
        var pref = [Int](repeating: 0, count: h + 1)
        for x in 0..<w {
            pref[0] = 0
            for y in 0..<h { pref[y + 1] = pref[y] + Int(src[y * w + x]) }
            for y in 0..<h {
                let y0 = max(0, y - radius)
                let y1 = min(h, y + radius + 1)
                if pref[y1] - pref[y0] == (y1 - y0) { out[y * w + x] = 1 }
            }
        }
        return out
    }

    private static func boxMean(_ gray: [Float], w: Int, h: Int, r: Int) -> [Float] {
        let stride = w + 1
        var ii = [Double](repeating: 0, count: (h + 1) * stride)
        for y in 0..<h {
            var rowSum = 0.0
            let rowOff = y * w
            let iiCur = (y + 1) * stride
            let iiPrev = y * stride
            for x in 0..<w {
                rowSum += Double(gray[rowOff + x])
                ii[iiCur + x + 1] = ii[iiPrev + x + 1] + rowSum
            }
        }
        var out = [Float](repeating: 255, count: w * h)
        for y in 0..<h {
            let y0 = max(0, y - r)
            let y1 = min(h, y + r + 1)
            let row0 = y0 * stride
            let row1 = y1 * stride
            let dy = Double(y1 - y0)
            let outRow = y * w
            for x in 0..<w {
                let x0 = max(0, x - r)
                let x1 = min(w, x + r + 1)
                let sum = ii[row1 + x1] - ii[row0 + x1] - ii[row1 + x0] + ii[row0 + x0]
                out[outRow + x] = Float(sum / max(1.0, dy * Double(x1 - x0)))
            }
        }
        return out
    }

    private static func fillHoles(_ mask: [UInt8], w: Int, h: Int,
                                  minX: Int, maxX: Int, minY: Int, maxY: Int) -> [UInt8] {
        let x0 = max(0, minX - 1), x1 = min(w, maxX + 2)
        let y0 = max(0, minY - 1), y1 = min(h, maxY + 2)
        let sw = x1 - x0, sh = y1 - y0
        let pw = sw + 2, ph = sh + 2
        var pad = [UInt8](repeating: 0, count: pw * ph)
        for y in 0..<sh {
            let srcRow = (y0 + y) * w + x0
            let dstRow = (y + 1) * pw + 1
            for x in 0..<sw { pad[dstRow + x] = mask[srcRow + x] }
        }
        var ext = [UInt8](repeating: 0, count: pw * ph)
        var q = [Int]()
        q.reserveCapacity(pw * ph / 2)
        ext[0] = 1
        q.append(0)
        var head = 0
        while head < q.count {
            let idx = q[head]; head += 1
            let x = idx % pw, y = idx / pw
            if x + 1 < pw { let n = idx + 1; if ext[n] == 0 && pad[n] == 0 { ext[n] = 1; q.append(n) } }
            if x - 1 >= 0 { let n = idx - 1; if ext[n] == 0 && pad[n] == 0 { ext[n] = 1; q.append(n) } }
            if y + 1 < ph { let n = idx + pw; if ext[n] == 0 && pad[n] == 0 { ext[n] = 1; q.append(n) } }
            if y - 1 >= 0 { let n = idx - pw; if ext[n] == 0 && pad[n] == 0 { ext[n] = 1; q.append(n) } }
        }
        var out = mask
        for y in 0..<sh {
            let dstRow = (y0 + y) * w + x0
            let extRow = (y + 1) * pw + 1
            for x in 0..<sw {
                out[dstRow + x] = ext[extRow + x] == 0 ? 1 : 0
            }
        }
        return out
    }

    private static func traceOuterContour(_ mask: [UInt8], w: Int, h: Int) -> [CGPoint] {
        var sx = -1, sy = -1
        outer: for y in 0..<h {
            let row = y * w
            for x in 0..<w where mask[row + x] != 0 {
                sx = x; sy = y; break outer
            }
        }
        guard sx >= 0 else { return [] }
        let dirs: [(Int, Int)] = [(1, 0), (1, 1), (0, 1), (-1, 1), (-1, 0), (-1, -1), (0, -1), (1, -1)]
        var cx = sx, cy = sy
        var backDir = 4
        var contour = [CGPoint(x: cx, y: cy)]
        let maxSteps = w * h * 2
        for _ in 0..<maxSteps {
            var found = false
            for k in 1...8 {
                let d = (backDir + k) % 8
                let nx = cx + dirs[d].0, ny = cy + dirs[d].1
                if nx >= 0, nx < w, ny >= 0, ny < h, mask[ny * w + nx] != 0 {
                    cx = nx; cy = ny
                    backDir = (d + 4) % 8
                    found = true
                    break
                }
            }
            if !found || (cx == sx && cy == sy) { break }
            contour.append(CGPoint(x: cx, y: cy))
        }
        return contour
    }

    private static func rdp(_ pts: [CGPoint], eps: Double) -> [CGPoint] {
        guard pts.count >= 3 else { return pts }
        let a = pts[0], b = pts[pts.count - 1]
        let dx = Double(b.x - a.x), dy = Double(b.y - a.y)
        let l2 = dx * dx + dy * dy
        var bestI = 0
        var bestD = -1.0
        for i in 1..<(pts.count - 1) {
            let p = pts[i]
            let d: Double
            if l2 < 1e-9 {
                d = hypot(Double(p.x - a.x), Double(p.y - a.y))
            } else {
                let t = max(0.0, min(1.0, (Double(p.x - a.x) * dx + Double(p.y - a.y) * dy) / l2))
                d = hypot(Double(p.x) - (Double(a.x) + t * dx), Double(p.y) - (Double(a.y) + t * dy))
            }
            if d > bestD { bestD = d; bestI = i }
        }
        if bestD > eps {
            let left = rdp(Array(pts[0...bestI]), eps: eps)
            let right = rdp(Array(pts[bestI..<pts.count]), eps: eps)
            return Array(left.dropLast()) + right
        }
        return [a, b]
    }

    private static func simplifyAndOrthogonalize(_ contour: [CGPoint], eps: Double, minEdge: Double, orthoDeg: Double) -> [CGPoint] {
        guard contour.count >= 4 else { return contour }
        let p0 = contour[0]
        var farI = 0
        var farD = -1.0
        for i in contour.indices {
            let d = Double((contour[i].x - p0.x) * (contour[i].x - p0.x) + (contour[i].y - p0.y) * (contour[i].y - p0.y))
            if d > farD { farD = d; farI = i }
        }
        let c1 = rdp(Array(contour[0...farI]), eps: eps)
        let c2 = rdp(Array(contour[farI..<contour.count]) + [contour[0]], eps: eps)
        var pts = Array(c1.dropLast()) + Array(c2.dropLast())

        for _ in 0..<3 {
            let n = pts.count
            guard n >= 3 else { break }
            for i in 0..<n {
                let j = (i + 1) % n
                let dx = Double(pts[j].x - pts[i].x)
                let dy = Double(pts[j].y - pts[i].y)
                if hypot(dx, dy) < 1e-3 { continue }
                let ang = abs(atan2(dy, dx) * 180.0 / .pi)
                if ang < orthoDeg || abs(ang - 180.0) < orthoDeg {
                    let my = (pts[i].y + pts[j].y) * 0.5
                    pts[i].y = my
                    pts[j].y = my
                } else if abs(ang - 90.0) < orthoDeg {
                    let mx = (pts[i].x + pts[j].x) * 0.5
                    pts[i].x = mx
                    pts[j].x = mx
                }
            }
            var cleaned: [CGPoint] = []
            for p in pts {
                if let last = cleaned.last {
                    if hypot(Double(p.x - last.x), Double(p.y - last.y)) >= minEdge { cleaned.append(p) }
                } else {
                    cleaned.append(p)
                }
            }
            if cleaned.count >= 2,
               hypot(Double(cleaned[0].x - cleaned[cleaned.count - 1].x),
                     Double(cleaned[0].y - cleaned[cleaned.count - 1].y)) < minEdge {
                cleaned.removeLast()
            }
            var finalPts: [CGPoint] = []
            let m = cleaned.count
            for i in 0..<m {
                let prevP = cleaned[(i - 1 + m) % m]
                let curP = cleaned[i]
                let nextP = cleaned[(i + 1) % m]
                let v1x = Double(curP.x - prevP.x), v1y = Double(curP.y - prevP.y)
                let v2x = Double(nextP.x - curP.x), v2y = Double(nextP.y - curP.y)
                let l1 = hypot(v1x, v1y), l2 = hypot(v2x, v2y)
                if l1 < 1e-3 || l2 < 1e-3 { continue }
                let cross = abs(v1x * v2y - v1y * v2x) / (l1 * l2)
                if cross > 0.08 { finalPts.append(curP) }
            }
            pts = finalPts
        }
        return pts
    }
}

// MARK: - Встроенный офлайн OCR площади комнаты (Apple Vision)

enum DevPlanOCR {
    /// Площадь и, если получилось, тип помещения по надписям на плане (0.7.2, тест Т6:
    /// «по умолчанию всегда Спальня»). «2,46 (0,74)» — балкон (вторая цифра = площадь × 0,3),
    /// «(1,23)» при × 0,5 — лоджия; «Кухня», «С/У», «Прихожая»… — по словам.
    /// 0.7.3 (тест Т7 п. 21): берём только надписи, центр которых внутри контура, и площадь — у надписи,
    /// ближайшей к центру комнаты (раньше — первое дробное число в описанном прямоугольнике: у Г-образной
    /// комнаты туда попадала площадь соседа или цифры таблицы).
    static func recognizeRoom(in image: UIImage, corners: [CGPoint]) async -> (area: Double?, type: RoomType?) {
        guard let cg = image.cgImage, corners.count >= 3 else { return (nil, nil) }
        let xs = corners.map(\.x), ys = corners.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return (nil, nil) }
        let rect = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
            .intersection(CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            .integral
        guard rect.width >= 20, rect.height >= 20, let cropped = cg.cropping(to: rect) else { return (nil, nil) }

        let items: [OCRItem] = await Task.detached(priority: .userInitiated) { () -> [OCRItem] in
            let req = VNRecognizeTextRequest()
            req.recognitionLevel = .accurate
            req.recognitionLanguages = ["ru-RU", "en-US"]
            req.usesLanguageCorrection = false
            let handler = VNImageRequestHandler(cgImage: cropped, options: [:])
            try? handler.perform([req])
            guard let observations = req.results else { return [] }
            return observations.compactMap { o -> OCRItem? in
                guard let text = o.topCandidates(1).first?.string else { return nil }
                let b = o.boundingBox    // доли кропа, начало внизу слева
                let c = CGPoint(x: rect.minX + b.midX * rect.width, y: rect.minY + (1 - b.midY) * rect.height)
                return OCRItem(text: text, center: c)
            }
        }.value
        let inside = items.filter { pointInPolygon($0.center, corners) }
        return (pickArea(inside, corners: corners), guessType(from: inside.map(\.text)))
    }

    struct OCRItem: Sendable {
        let text: String
        /// Центр надписи в px исходной картинки.
        let center: CGPoint
    }

    /// Площадь — у надписи с площадью, ближайшей к центру комнаты (центр тяжести контура).
    static func pickArea(_ items: [OCRItem], corners: [CGPoint]) -> Double? {
        let c = centroid(corners)
        let withArea = items.compactMap { it -> (Double, CGFloat)? in
            guard let a = parseBestArea(from: [it.text]) else { return nil }
            return (a, hypot(it.center.x - c.x, it.center.y - c.y))
        }
        return withArea.min { $0.1 < $1.1 }?.0
    }

    static func centroid(_ pts: [CGPoint]) -> CGPoint {
        let n = pts.count
        guard n >= 3 else { return pts.first ?? .zero }
        var a = 0.0, cx = 0.0, cy = 0.0
        for i in 0..<n {
            let p = pts[i], q = pts[(i + 1) % n]
            let cr = Double(p.x * q.y - q.x * p.y)
            a += cr
            cx += Double(p.x + q.x) * cr
            cy += Double(p.y + q.y) * cr
        }
        guard abs(a) > 1e-9 else { return pts[0] }
        return CGPoint(x: cx / (3 * a), y: cy / (3 * a))
    }

    static func pointInPolygon(_ p: CGPoint, _ poly: [CGPoint]) -> Bool {
        var inside = false
        var j = poly.count - 1
        for i in 0..<poly.count {
            let a = poly[i], b = poly[j]
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x {
                inside.toggle()
            }
            j = i
        }
        return inside
    }

    /// Тип помещения по надписям внутри контура; nil — не понять.
    static func guessType(from lines: [String]) -> RoomType? {
        let text = lines.joined(separator: " ").lowercased()
        // 1. Сначала слова — надпись надёжнее цифр
        let words: [(String, RoomType)] = [
            ("лодж", .loggia), ("балк", .balcony), ("гардер", .wardrobe), ("кладов", .storage),
            ("постир", .laundry), ("кухня-гост", .kitchenLiving), ("кухня гост", .kitchenLiving),
            ("кух", .kitchen), ("гост", .living), ("спал", .bedroom), ("детск", .kids), ("кабин", .study),
            ("прих", .hallway), ("холл", .hallway), ("корид", .corridor), ("с/у", .combinedBath),
            ("с.у", .combinedBath), ("сануз", .combinedBath), ("ванн", .bathroom), ("туал", .toilet),
            ("уборн", .toilet),
        ]
        for (w, t) in words where text.contains(w) { return t }
        // 2. Пара «площадь (приведённая площадь)»: вторая цифра ТОЛЬКО в скобках, иначе два случайных
        //    числа на плане (размеры, площадь соседа) дадут ложный «балкон»
        func number(_ str: String) -> Double? { Double(str.replacingOccurrences(of: ",", with: ".")) }
        guard let regex = try? NSRegularExpression(
            pattern: #"(?<!\d)(\d{1,3}[.,]\d{1,2})\s*(?:м²|м2)?\s*\(\s*(\d{1,3}[.,]\d{1,2})\s*\)"#) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        for m in regex.matches(in: text, range: range) {
            guard let r1 = Range(m.range(at: 1), in: text), let r2 = Range(m.range(at: 2), in: text),
                  let a = number(String(text[r1])), let b = number(String(text[r2])), a >= 1, b > 0.1, b < a else { continue }
            if abs(b - a * 0.3) <= max(0.03, a * 0.025) { return .balcony }
            if abs(b - a * 0.5) <= max(0.03, a * 0.025) { return .loggia }
        }
        return nil
    }

    // MARK: - 0.7.3: все площади на плане — список дел (макет 0.7.3-обводка §4.1)

    /// Слово, распознанное на плане, с рамкой в пикселях картинки.
    struct OCRBox: Sendable {
        let text: String
        let rect: CGRect
    }

    /// Площади помещений на всём плане и «всего» из таблички.
    /// Не помещения: числа в скобках «(0,74)», числа таблички-штампа (столбик из 3+ чисел друг под другом:
    /// «10,29 / 41,36 / 42,10» рядом с «1» и «299»), целые числа (размеры, номера).
    /// «Всего» — число таблички, равное сумме площадей (без одного помещения — балкона) ±1 %.
    static func findAreaLabels(_ boxes: [OCRBox]) -> (labels: [AreaLabel], total: Double?) {
        func matches(_ s: String, _ pattern: String) -> NSTextCheckingResult? {
            guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
            return re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s))
        }
        let texts = boxes.map { $0.text.trimmingCharacters(in: .whitespaces) }
        // числа (и целые) — для поиска столбика таблички
        let nums = boxes.indices.filter { matches(texts[$0], #"^\(?\d{1,4}(?:[.,]\d{1,2})?\)?$"#) != nil }
        var parent = Dictionary(uniqueKeysWithValues: nums.map { ($0, $0) })
        func root(_ i: Int) -> Int {
            var i = i
            while let p = parent[i], p != i { i = p }
            return i
        }
        for (ai, a) in nums.enumerated() {
            for b in nums[(ai + 1)...] {
                let ra = boxes[a].rect, rb = boxes[b].rect
                let h = max(ra.height, rb.height)
                guard abs(ra.midX - rb.midX) <= 0.5 * max(ra.width, rb.width) else { continue }
                let gap = max(rb.minY - ra.maxY, ra.minY - rb.maxY)
                if gap < 0.8 * h { parent[root(a)] = root(b) }
            }
        }
        var groupSize: [Int: Int] = [:]
        for i in nums { groupSize[root(i), default: 0] += 1 }
        // столбик из двух чисел — табличка, если слева в строке целое число («1   10,29», «299 41,36»)
        let ints = boxes.indices.filter { matches(texts[$0], #"^\d{1,4}$"#) != nil }
        func hasIntLeft(_ i: Int) -> Bool {
            let r = boxes[i].rect
            return ints.contains { j in
                let o = boxes[j].rect
                return j != i && abs(o.midY - r.midY) < 0.6 * r.height && o.maxX <= r.minX + 2 && r.minX - o.maxX < 4 * r.height
            }
        }
        var groupHasInt: Set<Int> = []
        for i in nums where hasIntLeft(i) { groupHasInt.insert(root(i)) }
        let stamp = Set(nums.filter {
            let g = groupSize[root($0)] ?? 0
            return g >= 3 || (g >= 2 && groupHasInt.contains(root($0)))
        })

        var rooms: [AreaLabel] = []
        var stampValues: [Double] = []
        for i in boxes.indices {
            let t = texts[i]
            guard !t.contains("("), !t.contains(")"),
                  let m = matches(t, #"^[^\d]{0,2}(\d{1,3}[.,]\d{1,2})\s*(?:м²|м2|m²|m2)?$"#),
                  let r = Range(m.range(at: 1), in: t),
                  let v = Double(t[r].replacingOccurrences(of: ",", with: ".")), (0.5...150).contains(v) else { continue }
            if stamp.contains(i) { stampValues.append(v); continue }
            let rect = boxes[i].rect
            // слова рядом: буквы в пределах трёх высот надписи и «(0,74)» прямо под цифрой
            var near: [String] = [t]
            for j in boxes.indices where j != i {
                let o = boxes[j].rect
                let d = hypot(o.midX - rect.midX, o.midY - rect.midY)
                guard d <= 3 * max(rect.height, 1) else { continue }
                let s = texts[j]
                if s.rangeOfCharacter(from: .letters) != nil || (s.hasPrefix("(") && s.hasSuffix(")")) { near.append(s) }
            }
            rooms.append(AreaLabel(value: v, point: CGPoint(x: rect.midX, y: rect.midY), heightPx: Double(rect.height),
                                   word: near.count > 1 ? near.joined(separator: " ") : nil))
        }
        // одна и та же цифра прочиталась дважды (перекрытие рамок) — оставляем одну
        var unique: [AreaLabel] = []
        for l in rooms where !unique.contains(where: {
            abs($0.value - l.value) < 0.005 && hypot($0.point.x - l.point.x, $0.point.y - l.point.y) < 2 * CGFloat(l.heightPx)
        }) { unique.append(l) }

        let sum = unique.map(\.value).reduce(0, +)
        var total = stampValues.first { abs($0 - sum) <= 0.01 * sum }
        if total == nil {
            outer: for v in stampValues {
                for l in unique where abs(v - (sum - l.value)) <= 0.01 * (sum - l.value) {
                    total = v
                    break outer
                }
            }
        }
        return (unique, total)
    }

    /// Читает все площади на рабочей картинке (в фоне). Мелкую картинку перед чтением увеличиваем вдвое:
    /// на скриншоте 1280 px Vision пропускает мелкие цифры.
    static func recognizeAreaLabels(in image: UIImage) async -> (labels: [AreaLabel], total: Double?) {
        findAreaLabels(await readWords(in: image))
    }

    /// Все слова на картинке с рамками (px картинки). Мелкие цифры Vision на целом листе пропускает
    /// (на скриншоте 1280 px — три из десяти), поэтому второй проход — увеличенная часть листа вокруг чисел.
    static func readWords(in image: UIImage) async -> [OCRBox] {
        guard let cg = image.cgImage else { return [] }
        return await Task.detached(priority: .userInitiated) { () -> [OCRBox] in
            let full = CGRect(x: 0, y: 0, width: cg.width, height: cg.height)
            var boxes = read(cg, part: full, scale: max(cg.width, cg.height) < 2000 ? 2 : 1)
            let nums = digits(from: boxes)
            let hs = nums.map(\.rect.height).sorted()
            guard !hs.isEmpty else { return boxes }
            let h = max(hs[hs.count / 2], 4)
            var area = nums.reduce(CGRect.null) { $0.union($1.rect) }.insetBy(dx: -22 * h, dy: -22 * h).intersection(full)
            if nums.count < 3 { area = full }
            let k = min(max(44 / h, 1), 5)
            // куски не больше 2400 px с нахлёстом в длину числа: крупнее Vision сам уменьшает
            let side = 2400 / k, lap = 6 * h
            let nx = max(1, Int(((area.width - lap) / max(side - lap, 1)).rounded(.up))), ny = max(1, Int(((area.height - lap) / max(side - lap, 1)).rounded(.up)))
            guard nx * ny <= 9 else { return boxes }
            let pw = (area.width + CGFloat(nx - 1) * lap) / CGFloat(nx), ph = (area.height + CGFloat(ny - 1) * lap) / CGFloat(ny)
            /// Слова куска, увеличенного в z раз, — в общий список; на крупной части читается точнее, чем на целом листе.
            /// replace: false — добираем пропущенное: берём только числа обычной высоты, прочитанные целиком.
            func add(_ part: CGRect, _ z: CGFloat, replace: Bool) {
                for b in read(cg, part: part.integral.intersection(full), scale: z) {
                    let edge = part.insetBy(dx: 2, dy: 2)
                    // слово на срезе куска прочитано не целиком
                    if (b.rect.minX < edge.minX && part.minX > 1) || (b.rect.maxX > edge.maxX && part.maxX < full.maxX - 1) { continue }
                    // две строки одной рамкой («2,46» и «(0,74)» → «10,74)») — не берём
                    let number = !digits(from: [b]).isEmpty
                    if number, b.rect.height > 1.7 * h { continue }
                    if !replace, !number || b.rect.height < 0.6 * h || b.rect.minY < edge.minY || b.rect.maxY > edge.maxY { continue }
                    if let o = boxes.firstIndex(where: { $0.rect.intersects(b.rect) && overlap($0.rect, b.rect) > 0.4 }) {
                        if number, replace || digits(from: [boxes[o]]).isEmpty { boxes[o] = b }
                    } else { boxes.append(b) }
                }
            }
            for j in 0..<ny {
                for i in 0..<nx {
                    let part = CGRect(x: area.minX + CGFloat(i) * (pw - lap), y: area.minY + CGFloat(j) * (ph - lap), width: pw, height: ph)
                    add(part, k, replace: true)
                }
            }
            // третий проход: куски со сдвигом на полшага и чуть мельче — Vision пропускает отдельные цифры, а на другом кадре читает
            if nx * ny <= 4 {
                let z = max(0.8 * k, 1)
                for j in 0...ny {
                    for i in 0...nx {
                        let part = CGRect(x: area.minX + (CGFloat(i) - 0.5) * (pw - lap), y: area.minY + (CGFloat(j) - 0.5) * (ph - lap), width: pw, height: ph).intersection(area)
                        if part.width > lap, part.height > lap { add(part, z, replace: false) }
                    }
                }
            }
            // «(0,74)» есть, а цифры над ней нет — читаем это место крупно
            let found = digits(from: boxes)
            for p in found where p.inParens {
                let r = p.rect, hh = max(r.height, 4)
                guard !found.contains(where: { !$0.inParens && abs($0.rect.midX - r.midX) < 2 * hh && r.midY > $0.rect.midY && r.midY - $0.rect.midY < 3 * hh }) else { continue }
                add(CGRect(x: r.midX - 5 * hh, y: r.midY - 5 * hh, width: 10 * hh, height: 6.5 * hh).intersection(full), min(60 / hh, 8), replace: false)
            }
            return boxes
        }.value
    }

    private static func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let i = a.intersection(b)
        return i.isNull ? 0 : i.width * i.height / max(min(a.width * a.height, b.width * b.height), 1)
    }

    /// Слова на части листа, увеличенной в scale раз; рамки — в px всего листа.
    private static func read(_ cg0: CGImage, part: CGRect, scale k: CGFloat) -> [OCRBox] {
        guard part.width > 4, part.height > 4, var cg = cg0.cropping(to: part) else { return [] }
        if k > 1.01 {
            let size = CGSize(width: (part.width * k).rounded(), height: (part.height * k).rounded())
            let fmt = UIGraphicsImageRendererFormat()
            fmt.scale = 1
            fmt.opaque = true
            let src = cg
            let up = UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
                UIColor.white.setFill()
                ctx.fill(CGRect(origin: .zero, size: size))
                ctx.cgContext.interpolationQuality = .high
                UIImage(cgImage: src).draw(in: CGRect(origin: .zero, size: size))
            }
            guard let c = up.cgImage else { return [] }
            cg = c
        }
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.recognitionLanguages = ["ru-RU", "en-US"]
        req.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: cg, options: [:]).perform([req])
        var boxes: [OCRBox] = []
        for o in req.results ?? [] {
            guard let cand = o.topCandidates(1).first else { continue }
            let s = cand.string
            // строку «2,46 (0,74)» или «10,29 41,36» делим на слова — у каждого своя рамка
            var start = s.startIndex
            while start < s.endIndex {
                while start < s.endIndex, s[start].isWhitespace { start = s.index(after: start) }
                guard start < s.endIndex else { break }
                var end = start
                while end < s.endIndex, !s[end].isWhitespace { end = s.index(after: end) }
                let nb = (try? cand.boundingBox(for: start..<end))?.boundingBox ?? o.boundingBox
                boxes.append(OCRBox(text: String(s[start..<end]),
                                    rect: CGRect(x: part.minX + nb.minX * part.width, y: part.minY + (1 - nb.maxY) * part.height,
                                                 width: nb.width * part.width, height: nb.height * part.height)))
                start = end
            }
        }
        return boxes
    }

    /// Числа «N,NN» для разбора плана (0.7.4): площади помещений, строки таблички и «(0,74)».
    /// Что из них табличка, решает `DevPlanAnalysis` — по линиям вокруг числа, а не по соседним числам.
    static func digits(from boxes: [OCRBox]) -> [DevPlanAnalysis.Digit] {
        guard let re = try? NSRegularExpression(pattern: #"^[^\d(]{0,2}(\()?(\d{1,3}[.,]\d{1,2})(\))?\s*(?:м²|м2|m²|m2|м|m)?\)?[.,;:]?$"#) else { return [] }
        var out: [DevPlanAnalysis.Digit] = []
        for b in boxes {
            let t = b.text.trimmingCharacters(in: .whitespaces)
            guard let m = re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)), let r = Range(m.range(at: 2), in: t),
                  let v = Double(t[r].replacingOccurrences(of: ",", with: ".")), (0.3...400).contains(v) else { continue }
            let paren = t.contains("(") || t.contains(")")
            // одно и то же число прочиталось дважды
            if out.contains(where: { abs($0.value - v) < 0.005 && $0.rect.intersects(b.rect) }) { continue }
            out.append(DevPlanAnalysis.Digit(id: UUID(), value: v, rect: b.rect, inParens: paren))
        }
        // «(0,74)» без скобок: под цифрой стоит её же доля 0,3 или 0,5 — это приведённая площадь, а не комната
        for i in out.indices where !out[i].inParens {
            let a = out[i].rect
            out[i].inParens = out.contains { o in
                let b = o.rect, h = max(b.height, 1), dy = a.midY - b.midY
                return !o.inParens && dy > 0.6 * h && dy < 2.4 * h && abs(a.midX - b.midX) < 2 * h
                    && (abs(out[i].value - 0.3 * o.value) < 0.011 || abs(out[i].value - 0.5 * o.value) < 0.011)
            }
        }
        return out
    }

    /// Быстро читает площадь комнаты (1.0…150.0 м²) — надпись внутри контура, ближайшая к центру.
    static func recognizeRoomArea(in image: UIImage, corners: [CGPoint]) async -> Double? {
        await recognizeRoom(in: image, corners: corners).area
    }

    /// Выбирает наиболее вероятное число площади (1.0…150.0 м²) из распознанных строк.
    /// Приоритет: (1) число рядом с «м²»/«м2», (2) дробное число вида 18,4 / 10.4, (3) целое 2…120.
    static func parseBestArea(from lines: [String]) -> Double? {
        let joined = lines.joined(separator: " ")

        // 1. Число рядом с м² / м2 / m² / m2 / кв.м
        if let m = firstNumber(matching: #"(\d{1,3}[.,]\d{1,2}|\d{1,3})\s*(?:м²|м2|m²|m2|кв\.?\s*м)"#, in: joined) {
            return m
        }
        // 2. Дробное число с 1–2 знаками после запятой (как на планах ПИК: «17,2», «10,4», «4,0»)
        var decimals: [Double] = []
        for line in lines {
            if let v = firstNumber(matching: #"(?<!\d)(\d{1,3}[.,]\d{1,2})(?!\d)"#, in: line) {
                decimals.append(v)
            }
        }
        if let first = decimals.first { return first }

        // 3. Целое число в разумных пределах (если на плане написано без десятых)
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if let v = Double(trimmed), (2.0...120.0).contains(v) {
                return v
            }
        }
        return nil
    }

    private static func firstNumber(matching pattern: String, in text: String) -> Double? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        for match in regex.matches(in: text, range: range) {
            guard match.numberOfRanges >= 2, let r = Range(match.range(at: 1), in: text) else { continue }
            let numStr = text[r].replacingOccurrences(of: ",", with: ".")
            if let v = Double(numStr), (1.0...150.0).contains(v) {
                return v
            }
        }
        return nil
    }
}

// MARK: - Сканер буклета (VisionKit VNDocumentCameraViewController)

struct DocumentScannerView: UIViewControllerRepresentable {
    let onScan: (UIImage) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onScan: onScan, onCancel: onCancel)
    }

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let vc = VNDocumentCameraViewController()
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ uiViewController: VNDocumentCameraViewController, context: Context) {}

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let onScan: (UIImage) -> Void
        let onCancel: () -> Void

        init(onScan: @escaping (UIImage) -> Void, onCancel: @escaping () -> Void) {
            self.onScan = onScan
            self.onCancel = onCancel
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController,
                                          didFinishWith scan: VNDocumentCameraScan) {
            if scan.pageCount > 0 {
                let img = scan.imageOfPage(at: 0)
                onScan(img)
            } else {
                onCancel()
            }
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
            onCancel()
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController,
                                          didFailWithError error: Error) {
            onCancel()
        }
    }
}
