import ARKit
import CoreImage
import CoreImage.CIFilterBuiltins
import RoomPlan
import UIKit
import simd

/// Проверка окон и дверей глубиной LiDAR во время съёмки.
///
/// Настоящее окно утоплено в стену: рама на 5–30 см глубже, стекло LiDAR «пробивает» (далеко или шум).
/// Рамка, картина, телевизор висят вровень со стеной. Сравниваем не с плоскостью стены из скана
/// (она ошибается на 2–4 см), а с самой стеной вокруг проёма: уступ = стена вокруг − середина проёма.
///
/// Зоны в плоскости проёма (RoomPlan ошибается в границах на 5–10 см):
///   середина — 70 % проёма;  полоса рамы — 3–12 см внутрь от краёв;
///   кольцо стены — 8–30 см снаружи слева, справа и сверху (снизу подоконник и батарея).
/// Кадр годится: трекинг нормальный, 0,5–4 м, угол к стене до 55°, проём ≥ 12 точек карты глубины.
/// Вердикт — после 8+ кадров с 2+ мест съёмки. Ничего не удаляем: только вопрос пользователю.
///
/// Заодно сохраняем выпрямленное фото каждого проёма (лучший кадр) — для вопроса «Это окно?»
/// и как данные для будущей модели распознавания (метка — ответ пользователя).
final class DepthProbe {
    enum Kind { case window, door }

    /// Один годный кадр. Расстояния — «за плоскостью проёма из скана», м (плюс — глубже в стену).
    struct Sample {
        var ring: Float
        var inner: Float?
        var band: Float?
        /// Середина проёма почти без годной глубины при хорошей стене вокруг — стекло.
        var innerUnreliable: Bool
        var cam: SIMD3<Float>
    }

    struct Track {
        var kind: Kind
        var center: SIMD3<Float>
        var width: Float
        var height: Float
        var samples: [Sample] = []
        var crop: Data?
        var cropScore: Float = 0
        var cropAt = Date.distantPast
    }

    private(set) var tracks: [UUID: Track] = [:]
    /// Была ли глубина LiDAR хоть в одном кадре (проверка, что RoomPlan её отдаёт).
    private(set) var depthSeen = false
    private(set) var framesSeen = 0
    private let ci = CIContext(options: [.cacheIntermediates: false])

    static let maxSamples = 80

    func reset() {
        tracks = [:]
        depthSeen = false
        framesSeen = 0
    }

    // MARK: - Кадр

    func process(frame: ARFrame, room: CapturedRoom) {
        guard case .normal = frame.camera.trackingState else { return }
        framesSeen += 1
        let depth = frame.smoothedSceneDepth ?? frame.sceneDepth
        if depth != nil { depthSeen = true }
        let cam = Cam(frame)

        let items = room.windows.map { ($0, Kind.window) } + room.doors.map { ($0, Kind.door) }
        guard !items.isEmpty else { return }
        let map = depth.flatMap { DepthMap($0) }
        defer { map?.unlock() }

        for (s, kind) in items {
            let t = s.transform
            let c = SIMD3<Float>(t.columns.3.x, t.columns.3.y, t.columns.3.z)
            var tr = tracks[s.identifier] ?? Track(kind: kind, center: c, width: s.dimensions.x, height: s.dimensions.y)
            tr.kind = kind
            tr.center = c
            tr.width = s.dimensions.x
            tr.height = s.dimensions.y
            defer { tracks[s.identifier] = tr }

            guard let g = Geometry(t, s.dimensions, cam: cam) else { continue }

            // фото — лучший ракурс, не чаще раза в 1,5 с
            let score = g.facing / max(g.dist, 0.5)
            if score > tr.cropScore * 1.15, Date().timeIntervalSince(tr.cropAt) > 1.5,
               let jpg = crop(frame, g, cam) {
                tr.crop = jpg
                tr.cropScore = score
                tr.cropAt = Date()
            }

            guard let map, let sample = measure(g, cam: cam, map: map) else { continue }
            // храним последние кадры: в начале съёмки границы проёма ещё неточные
            tr.samples.append(sample)
            if tr.samples.count > Self.maxSamples { tr.samples.removeFirst(tr.samples.count - Self.maxSamples) }
        }
    }

    /// Камера: положение, обратная матрица, внутренние параметры (для снимка камеры).
    struct Cam {
        let pos: SIMD3<Float>
        let T: simd_float4x4
        let inv: simd_float4x4
        let K: simd_float3x3
        let image: CGSize

        init(_ f: ARFrame) {
            let t = f.camera.transform
            pos = SIMD3<Float>(t.columns.3.x, t.columns.3.y, t.columns.3.z)
            T = t
            inv = t.inverse
            K = f.camera.intrinsics
            image = f.camera.imageResolution
        }

        /// Точка мира → пиксель снимка (u вправо, v вниз), nil — за камерой.
        /// Камера ARKit: x — по ширине снимка, y — вверх, смотрит в −z.
        func project(_ p: SIMD3<Float>) -> SIMD2<Float>? {
            let q = inv * SIMD4<Float>(p, 1)
            guard q.z < -0.1 else { return nil }
            let z = -q.z
            return SIMD2<Float>(K[0][0] * q.x / z + K[2][0], K[1][1] * (-q.y) / z + K[2][1])
        }

        /// Пиксель снимка + глубина (м от плоскости камеры) → точка мира.
        func unproject(_ px: SIMD2<Float>, _ d: Float, world t: simd_float4x4) -> SIMD3<Float> {
            let x = (px.x - K[2][0]) / K[0][0] * d
            let y = -(px.y - K[2][1]) / K[1][1] * d
            let w = t * SIMD4<Float>(x, y, -d, 1)
            return SIMD3<Float>(w.x, w.y, w.z)
        }
    }

    /// Проём в мире: центр, оси (вправо и вверх — как видит человек из комнаты), нормаль к камере.
    struct Geometry {
        let c: SIMD3<Float>
        let R: SIMD3<Float>
        let Y: SIMD3<Float>
        let N: SIMD3<Float>
        let hw: Float
        let hh: Float
        let dist: Float
        let facing: Float

        init?(_ t: simd_float4x4, _ dim: SIMD3<Float>, cam: Cam) {
            c = SIMD3<Float>(t.columns.3.x, t.columns.3.y, t.columns.3.z)
            var y = simd_normalize(SIMD3<Float>(t.columns.1.x, t.columns.1.y, t.columns.1.z))
            if y.y < 0 { y = -y }
            var n = simd_normalize(SIMD3<Float>(t.columns.2.x, t.columns.2.y, t.columns.2.z))
            let toCam = cam.pos - c
            let d = simd_length(toCam)
            guard d > 0.01 else { return nil }
            if simd_dot(n, toCam) < 0 { n = -n }
            Y = y
            N = n
            R = simd_normalize(simd_cross(-n, y))
            hw = dim.x / 2
            hh = dim.y / 2
            dist = d
            facing = simd_dot(n, toCam / d)
        }

        func point(_ x: Float, _ y: Float) -> SIMD3<Float> { c + R * x + Y * y }
    }

    /// Карта глубины с уверенностью; читаем, пока заблокирована, и не храним после кадра.
    final class DepthMap {
        let depth: CVPixelBuffer
        let conf: CVPixelBuffer?
        let w: Int, h: Int
        private let dRow: Int, cRow: Int
        private let dBase: UnsafeMutableRawPointer?
        private let cBase: UnsafeMutableRawPointer?

        init?(_ d: ARDepthData) {
            // формат проверяем: читаем как Float32 (глубина) и UInt8 (уверенность того же размера)
            guard CVPixelBufferGetPixelFormatType(d.depthMap) == kCVPixelFormatType_DepthFloat32 else { return nil }
            depth = d.depthMap
            if let c = d.confidenceMap, CVPixelBufferGetPixelFormatType(c) == kCVPixelFormatType_OneComponent8,
               CVPixelBufferGetWidth(c) == CVPixelBufferGetWidth(d.depthMap),
               CVPixelBufferGetHeight(c) == CVPixelBufferGetHeight(d.depthMap) {
                conf = c
            } else {
                conf = nil
            }
            CVPixelBufferLockBaseAddress(depth, .readOnly)
            if let conf { CVPixelBufferLockBaseAddress(conf, .readOnly) }
            w = CVPixelBufferGetWidth(depth)
            h = CVPixelBufferGetHeight(depth)
            dRow = CVPixelBufferGetBytesPerRow(depth)
            dBase = CVPixelBufferGetBaseAddress(depth)
            cRow = conf.map { CVPixelBufferGetBytesPerRow($0) } ?? 0
            cBase = conf.flatMap { CVPixelBufferGetBaseAddress($0) }
        }

        func unlock() {
            CVPixelBufferUnlockBaseAddress(depth, .readOnly)
            if let conf { CVPixelBufferUnlockBaseAddress(conf, .readOnly) }
        }

        /// Глубина в пикселе карты и уверенность 0…2 (нет карты уверенности — считаем 2).
        func read(_ x: Int, _ y: Int) -> (Float, Int)? {
            guard x >= 0, y >= 0, x < w, y < h, let dBase else { return nil }
            let d = dBase.advanced(by: y * dRow).assumingMemoryBound(to: Float32.self)[x]
            guard d.isFinite, d > 0.05 else { return nil }
            var c = 2
            if let cBase { c = Int(cBase.advanced(by: y * cRow).assumingMemoryBound(to: UInt8.self)[x]) }
            return (d, c)
        }
    }

    /// Один кадр: медианы «за плоскостью» по зонам.
    private func measure(_ g: Geometry, cam: Cam, map: DepthMap) -> Sample? {
        guard g.dist >= 0.5, g.dist <= 4.0, g.facing >= 0.57 else { return nil }   // ≤ 55°
        let sx = Float(map.w) / Float(cam.image.width), sy = Float(map.h) / Float(cam.image.height)
        // размер проёма на карте глубины
        let corners = [g.point(-g.hw, g.hh), g.point(g.hw, g.hh), g.point(g.hw, -g.hh), g.point(-g.hw, -g.hh)]
        let px = corners.compactMap(cam.project)
        guard px.count == 4 else { return nil }
        let us = px.map { $0.x * sx }, vs = px.map { $0.y * sy }
        guard us.max()! - us.min()! >= 12, vs.max()! - vs.min()! >= 12 else { return nil }

        /// Расстояние за плоскостью проёма для точки плоскости (x, y); nil — нет годной глубины.
        func behind(_ x: Float, _ y: Float, minConf: Int) -> Float?? {
            guard let p = cam.project(g.point(x, y)) else { return .some(nil) }
            let ix = Int((p.x * sx).rounded(.down)), iy = Int((p.y * sy).rounded(.down))
            guard ix >= 0, iy >= 0, ix < map.w, iy < map.h else { return nil }       // вне кадра — не считаем
            guard let rc = map.read(ix, iy), rc.1 >= minConf else { return .some(nil) }
            let q = cam.unproject(SIMD2<Float>((Float(ix) + 0.5) / sx, (Float(iy) + 0.5) / sy), rc.0, world: cam.T)
            return .some(-simd_dot(q - g.c, g.N))
        }

        // кольцо стены: слева, справа, сверху
        var ring: [Float] = []
        for off in stride(from: Float(0.08), through: 0.30, by: 0.0733) {
            for k in 0...6 {
                let y = -g.hh * 0.8 + g.hh * 1.6 * Float(k) / 6
                for x in [-g.hw - off, g.hw + off] {
                    if case let .some(v?) = behind(x, y, minConf: 1) { ring.append(v) }
                }
            }
            for k in 0...6 {
                let x = -g.hw * 0.8 + g.hw * 1.6 * Float(k) / 6
                if case let .some(v?) = behind(x, g.hh + off, minConf: 1) { ring.append(v) }
            }
        }
        guard ring.count >= 8 else { return nil }

        // середина: 70 % проёма, сетка 7×7
        var inner: [Float] = [], innerTried = 0
        for i in 0...6 { for j in 0...6 {
            let x = -g.hw * 0.7 + g.hw * 1.4 * Float(i) / 6
            let y = -g.hh * 0.7 + g.hh * 1.4 * Float(j) / 6
            guard let r = behind(x, y, minConf: 1) else { continue }   // вне кадра
            innerTried += 1
            if let v = r { inner.append(v) }
        } }

        // полоса рамы: 3–12 см внутрь от левого, правого и верхнего края
        var band: [Float] = []
        for inset in [Float(0.04), 0.07, 0.10] where inset < min(g.hw, g.hh) * 0.6 {
            for k in 0...6 {
                let y = -g.hh * 0.7 + g.hh * 1.4 * Float(k) / 6
                for x in [-g.hw + inset, g.hw - inset] {
                    if case let .some(v?) = behind(x, y, minConf: 2) { band.append(v) }
                }
                let x = -g.hw * 0.7 + g.hw * 1.4 * Float(k) / 6
                if case let .some(v?) = behind(x, g.hh - inset, minConf: 2) { band.append(v) }
            }
        }

        let innerOK = innerTried >= 10 && inner.count >= max(8, innerTried / 2)
        return Sample(ring: Self.median(ring),
                      inner: innerOK ? Self.median(inner) : nil,
                      band: band.count >= 6 ? Self.median(band) : nil,
                      innerUnreliable: innerTried >= 10 && !innerOK,
                      cam: cam.pos)
    }

    // MARK: - Фото проёма

    /// Выпрямленный снимок проёма с полями 12 %, по длинной стороне до 384 точек.
    private func crop(_ frame: ARFrame, _ g: Geometry, _ cam: Cam) -> Data? {
        guard g.dist <= 4.5, g.facing >= 0.5 else { return nil }
        let m: Float = 1.12
        let pts = [g.point(-g.hw * m, g.hh * m), g.point(g.hw * m, g.hh * m),
                   g.point(-g.hw * m, -g.hh * m), g.point(g.hw * m, -g.hh * m)].compactMap(cam.project)
        guard pts.count == 4 else { return nil }
        let W = Float(cam.image.width), H = Float(cam.image.height)
        guard pts.allSatisfy({ $0.x >= 0 && $0.y >= 0 && $0.x <= W && $0.y <= H }) else { return nil }
        // Core Image: начало координат внизу
        func cg(_ p: SIMD2<Float>) -> CGPoint { CGPoint(x: CGFloat(p.x), y: CGFloat(H - p.y)) }
        let f = CIFilter.perspectiveCorrection()
        f.inputImage = CIImage(cvPixelBuffer: frame.capturedImage)
        f.topLeft = cg(pts[0]); f.topRight = cg(pts[1]); f.bottomLeft = cg(pts[2]); f.bottomRight = cg(pts[3])
        guard var out = f.outputImage, out.extent.width > 8, out.extent.height > 8 else { return nil }
        // соотношение сторон как у проёма, длинная сторона 384
        let aspect = CGFloat(g.hw / max(g.hh, 0.01))
        let tw: CGFloat = aspect >= 1 ? 384 : 384 * aspect
        let th: CGFloat = aspect >= 1 ? 384 / aspect : 384
        out = out.transformed(by: CGAffineTransform(scaleX: tw / out.extent.width, y: th / out.extent.height))
        out = out.transformed(by: CGAffineTransform(translationX: -out.extent.minX, y: -out.extent.minY))
        guard let img = ci.createCGImage(out, from: CGRect(x: 0, y: 0, width: tw.rounded(), height: th.rounded())) else { return nil }
        return UIImage(cgImage: img).jpegData(compressionQuality: 0.75)
    }

    // MARK: - Итог по помещению

    /// Сопоставить с итоговой комнатой (после RoomBuilder id могут смениться — тогда по положению).
    func results(for room: CapturedRoom) -> (checks: [UUID: DepthCheck], crops: [UUID: Data]) {
        var checks: [UUID: DepthCheck] = [:], crops: [UUID: Data] = [:]
        let items = room.windows.map { ($0, Kind.window) } + room.doors.map { ($0, Kind.door) }
        // 1) тот же id; 2) остальное — по положению (ближайший свободный трек до 35 см; тип мог смениться)
        var match: [UUID: UUID] = [:]
        var used = Set<UUID>()
        for (s, _) in items where tracks[s.identifier] != nil {
            match[s.identifier] = s.identifier
            used.insert(s.identifier)
        }
        for (s, kind) in items where match[s.identifier] == nil {
            let c = SIMD3<Float>(s.transform.columns.3.x, s.transform.columns.3.y, s.transform.columns.3.z)
            let near = tracks.filter { !used.contains($0.key) && simd_distance($0.value.center, c) < 0.35 }
            let best = near.min { a, b in
                // при равном расстоянии предпочитаем тот же тип
                let da = simd_distance(a.value.center, c) + (a.value.kind == kind ? 0 : 0.1)
                let db = simd_distance(b.value.center, c) + (b.value.kind == kind ? 0 : 0.1)
                return da < db
            }
            if let k = best?.key {
                match[s.identifier] = k
                used.insert(k)
            }
        }
        for (s, kind) in items {
            guard let k = match[s.identifier], let tr = tracks[k] else {
                checks[s.identifier] = DepthCheck(verdict: .unknown, depth: depthSeen ? "noSamples" : "noDepth")
                continue
            }
            var check = Self.verdict(tr.samples, kind: kind)
            check.depth = depthSeen ? "sceneDepth" : "noDepth"
            check.width = Double(s.dimensions.x)
            check.height = Double(s.dimensions.y)
            checks[s.identifier] = check
            if let jpg = tr.crop { crops[s.identifier] = jpg }
        }
        return (checks, crops)
    }

    /// Вердикт по кадрам. Пороги — стартовые, уточнять по реальным квартирам.
    static func verdict(_ samples: [Sample], kind: Kind) -> DepthCheck {
        var out = DepthCheck(verdict: .unknown)
        out.frames = samples.count
        // места съёмки: точки дальше 0,4 м друг от друга
        var spots: [SIMD3<Float>] = []
        for s in samples where !spots.contains(where: { simd_distance($0, s.cam) < 0.4 }) { spots.append(s.cam) }
        out.spots = spots.count
        let rInner = samples.compactMap { s in s.inner.map { $0 - s.ring } }
        let rBand = samples.compactMap { s in s.band.map { $0 - s.ring } }
        let glass = samples.isEmpty ? 0 : Float(samples.filter(\.innerUnreliable).count) / Float(samples.count)
        let ringAbs = median(samples.map(\.ring))
        if !rInner.isEmpty { out.inner = Double(median(rInner)) }
        if !rBand.isEmpty { out.band = Double(median(rBand)) }
        out.glass = Double(glass)
        out.ring = Double(ringAbs)
        guard samples.count >= 8, spots.count >= 2 else { return out }

        let mi = rInner.isEmpty ? nil : median(rInner)
        let mb = rBand.isEmpty ? nil : median(rBand)
        if (mb ?? 0) >= 0.06 || (mi ?? 0) >= 0.06 || glass >= 0.6 {
            out.verdict = .recessed
            if let mb, mb >= 0.03, mb <= 0.6 { out.reveal = Double(mb) }
        } else if abs(ringAbs) <= 0.05, rInner.count >= 6, let mi, mi >= -0.045, mi <= 0.025,
                  iqr(rInner) <= 0.02, glass < 0.2, (mb ?? 0) < 0.04 {
            out.verdict = .flush
        }
        return out
    }

    static func median(_ v: [Float]) -> Float {
        guard !v.isEmpty else { return 0 }
        let s = v.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    static func iqr(_ v: [Float]) -> Float {
        guard v.count >= 4 else { return 0 }
        let s = v.sorted()
        return s[(s.count * 3) / 4] - s[s.count / 4]
    }
}

/// Тексты проверки глубины для экрана.
enum DepthWording {
    private static func cm(_ m: Double) -> String { "\(Int((m * 100).rounded()))" }

    /// Предупреждение для окна (nil — всё в порядке). Только окна: у дверей глубина ненадёжна.
    static func warning(_ c: DepthCheck, width: Double, height: Double) -> String? {
        let size = "\(cm(width))×\(cm(height)) см"
        if c.verdict == .flush {
            return "Окно \(size) вровень со стеной — похоже на рамку или картину (или окно закрыто тюлем). Нажмите, чтобы проверить"
        }
        if c.verdict != .recessed && height < 0.6 {
            return "Окно \(size) очень низкое — может быть, это рамка или картина. Нажмите, чтобы проверить"
        }
        return nil
    }

    /// Строка для панели правки.
    static func summary(_ c: DepthCheck) -> String {
        switch c.verdict {
        case .recessed:
            if let r = c.reveal { return "LiDAR: утоплено в стену, откос ≈ \(cm(r)) см — похоже на настоящий проём" }
            return "LiDAR: утоплено в стену — похоже на настоящий проём"
        case .flush:
            return "LiDAR: вровень со стеной — так выглядят рамка, картина или окно за тюлем"
        case .unknown:
            if c.depth == "noDepth" { return "LiDAR: глубина недоступна — проверить не удалось" }
            // проём за спиной весь обмер (например, снимали от двери) — это не ошибка скана
            if c.depth == "noSamples" || c.frames == 0 {
                return "LiDAR: проём не попал в кадр — посмотрите на него при съёмке"
            }
            if c.frames < 8 || c.spots < 2 {
                return "LiDAR: мало кадров с проёмом — посмотрите на него с двух-трёх мест (или он закрыт шторой)"
            }
            return "LiDAR: глубина неясная — возможно, проём закрыт шторой или тюлем"
        }
    }
}
