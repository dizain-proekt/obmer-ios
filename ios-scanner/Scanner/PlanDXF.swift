import CoreGraphics
import Foundation

/// План в DXF (AutoCAD R12 — открывают AutoCAD, nanoCAD, ArchiCAD, Revit, КОМПАС, LibreCAD).
/// Миллиметры, вид сверху, стены вдоль осей — как на плане в приложении.
/// Слои: WALLS — стены (внутренний контур), WINDOWS, DOORS, OPENINGS, FURNITURE, DIMENSIONS, TEXT,
/// MARKS — метки инженерии (розетки, батареи, стояки…) теми же условными значками, что на плане.
/// Текст в кодировке Windows-1251 ($DWGCODEPAGE ANSI_1251) — так кириллицу читают все версии.
enum PlanDXF {
    static func write(_ input: [PlanRoom], title: String, sourceNote: String? = nil, to url: URL) throws {
        let rooms = Mesh3D.aligned(input)
        var out = "999\nObmer (DPScanner): \(title)\n"
        out += "0\nSECTION\n2\nHEADER\n9\n$ACADVER\n1\nAC1009\n9\n$DWGCODEPAGE\n3\nANSI_1251\n0\nENDSEC\n"
        out += "0\nSECTION\n2\nENTITIES\n"

        // план: x вправо, z ARKit вниз по экрану → в DXF y вверх, поэтому y = −z
        func X(_ p: CGPoint) -> Double { Double(p.x) * 1000 }
        func Y(_ p: CGPoint) -> Double { -Double(p.y) * 1000 }
        func n(_ v: Double) -> String { String(format: "%.1f", v) }

        func line(_ a: CGPoint, _ b: CGPoint, layer: String, color: Int) {
            out += "0\nLINE\n8\n\(layer)\n62\n\(color)\n10\n\(n(X(a)))\n20\n\(n(Y(a)))\n30\n0.0\n11\n\(n(X(b)))\n21\n\(n(Y(b)))\n31\n0.0\n"
        }
        func text(_ s: String, at p: CGPoint, height: Double, angle: Double = 0, layer: String = "TEXT", color: Int = 7) {
            let clean = s.replacingOccurrences(of: "²", with: "2").replacingOccurrences(of: "\n", with: " ")
            out += "0\nTEXT\n8\n\(layer)\n62\n\(color)\n10\n\(n(X(p)))\n20\n\(n(Y(p)))\n30\n0.0\n40\n\(n(height))\n1\n\(clean)\n50\n\(n(angle))\n72\n1\n73\n2\n11\n\(n(X(p)))\n21\n\(n(Y(p)))\n31\n0.0\n"
        }

        func circle(_ c: CGPoint, radius: Double, layer: String, color: Int) {
            out += "0\nCIRCLE\n8\n\(layer)\n62\n\(color)\n10\n\(n(X(c)))\n20\n\(n(Y(c)))\n30\n0.0\n40\n\(n(radius * 1000))\n"
        }
        /// Залитый треугольник (SOLID: четвёртая вершина повторяет третью).
        func solid(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, layer: String, color: Int) {
            out += "0\nSOLID\n8\n\(layer)\n62\n\(color)\n10\n\(n(X(a)))\n20\n\(n(Y(a)))\n30\n0.0\n11\n\(n(X(b)))\n21\n\(n(Y(b)))\n31\n0.0\n"
            out += "12\n\(n(X(c)))\n22\n\(n(Y(c)))\n32\n0.0\n13\n\(n(X(c)))\n23\n\(n(Y(c)))\n33\n0.0\n"
        }
        /// Метка: те же линии значка, что на плане в приложении. Одна точка значка = 20 мм чертежа
        /// (розетка — полукруг радиусом 80 мм); батарея и стояк — в настоящем размере.
        let unit: CGFloat = 0.02
        func mark(_ pm: PlanMark) {
            let m = pm.mark
            let free = pm.free
            let glyph = MarkSymbol.shape(m, width: CGFloat(m.width) / unit, radius: CGFloat(m.diameter) / 2 / unit,
                                         off: CGFloat(pm.offset) / unit, free: free, exact: true)
            let origin = free ? pm.point : pm.base
            let ux = free ? CGPoint(x: 1, y: 0) : pm.u
            let uy = free ? CGPoint(x: 0, y: 1) : pm.inward
            func P(_ q: CGPoint) -> CGPoint { origin + ux * (q.x * unit) + uy * (q.y * unit) }
            for prim in glyph.prims {
                switch prim {
                case let .poly(pts, closed, fill):
                    let w = pts.map(P)
                    guard w.count > 1 else { continue }
                    for i in 0..<(w.count - 1) { line(w[i], w[i + 1], layer: "MARKS", color: 6) }
                    if closed { line(w[w.count - 1], w[0], layer: "MARKS", color: 6) }
                    if fill, w.count > 2 {
                        for i in 1..<(w.count - 1) { solid(w[0], w[i], w[i + 1], layer: "MARKS", color: 6) }
                    }
                case let .circle(c, radius, _):
                    circle(P(c), radius: Double(radius * unit), layer: "MARKS", color: 6)
                case let .text(s, at, size, _):
                    text(s, at: P(at), height: Double(size * unit) * 700, layer: "MARKS", color: 6)
                }
            }
        }

        for r in rooms {
            let frames = Mesh3D.wallFrames(r)
            for w in r.walls {
                line(w.a, w.b, layer: "WALLS", color: 7)
                // наружная грань стены (толщина условная: перегородка 10 см, наружная по откосу окна)
                if let f = frames[w.id] {
                    line(CGPoint(x: CGFloat(f.outerA.x), y: CGFloat(f.outerA.y)),
                         CGPoint(x: CGFloat(f.outerB.x), y: CGFloat(f.outerB.y)), layer: "WALLS_OUTER", color: 8)
                }
            }
            for o in r.openings {
                switch o.kind {
                case .window: line(o.a, o.b, layer: "WINDOWS", color: 5)
                case .door: line(o.a, o.b, layer: "DOORS", color: 30)
                case .opening: line(o.a, o.b, layer: "OPENINGS", color: 8)
                }
                // ширина проёма — подпись снаружи стены
                let mid = (o.a + o.b) * 0.5
                var out2 = mid - r.center
                out2 = out2 * (0.18 / max(out2.length, 0.001))
                text("\(o.kind.title) \(Int((o.width * 1000).rounded()))", at: mid + out2, height: 70,
                     angle: readable(o.a, o.b), layer: "DIMENSIONS", color: 5)
            }
            for o in r.objects {
                let c = o.corners
                for i in c.indices { line(c[i], c[(i + 1) % c.count], layer: "FURNITURE", color: 8) }
                if min(o.width, o.depth) > 0.35 {
                    text(o.title, at: o.center, height: 60, angle: 0, layer: "FURNITURE", color: 8)
                }
            }
            // метки инженерии (убранные в «Правке плана» не пишем)
            for pm in r.marks where !pm.mark.deleted { mark(pm) }
            // длины стен — внутрь помещения
            for w in r.walls {
                let mid = (w.a + w.b) * 0.5
                var toC = r.center - mid
                toC = toC * (0.15 / max(toC.length, 0.001))
                text("\(Int((w.length * 1000).rounded()))", at: mid + toC, height: 90,
                     angle: readable(w.a, w.b), layer: "DIMENSIONS", color: 1)
            }
            // название, площадь, потолок
            text(r.name, at: r.center, height: 160)
            text(String(format: "%.1f м2", r.labelArea).replacingOccurrences(of: ".", with: ","),
                 at: r.center + CGPoint(x: 0, y: 0.25), height: 110)
            if !r.heightText.isEmpty {
                text(r.heightText, at: r.center + CGPoint(x: 0, y: 0.45), height: 90)
            }
        }
        if let sourceNote, !rooms.isEmpty {
            let pts = rooms.flatMap(\.points)
            let minX = pts.map(\.x).min() ?? 0
            let minY = pts.map(\.y).min() ?? 0
            text(sourceNote, at: CGPoint(x: minX, y: minY - 0.5), height: 140, angle: 0, layer: "SOURCE", color: 8)
        }
        out += "0\nENDSEC\n0\nEOF\n"
        guard let data = out.replacingOccurrences(of: "\n", with: "\r\n")
            .data(using: .windowsCP1251, allowLossyConversion: true) else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: url, options: .atomic)
    }

    /// Угол подписи вдоль отрезка (градусы), чтобы текст не был вверх ногами. В DXF y вверх.
    private static func readable(_ a: CGPoint, _ b: CGPoint) -> Double {
        var deg = atan2(-Double(b.y - a.y), Double(b.x - a.x)) * 180 / .pi
        if deg > 90 { deg -= 180 }
        if deg < -90 { deg += 180 }
        return deg
    }
}
