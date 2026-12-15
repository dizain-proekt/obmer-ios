import ARKit
import CoreImage
import UIKit
import simd

/// Точка под крестиком (или под пальцем) в режиме меток: глубина LiDAR → точка мира, нормаль,
/// вид поверхности. Проверка лёгкая — её зовут 5 раз в секунду: медиана окна 5×5 карты глубины
/// и четыре соседние точки для нормали. Карту глубины и камеру читаем готовыми средствами DepthProbe.
enum MarkProbe {
    /// Поверхность по нормали: вертикальная — стена, смотрит вверх — пол (или верх мебели),
    /// смотрит вниз — потолок, остальное — наклонная.
    enum Surface { case wall, floor, ceiling, slanted }

    struct Hit {
        var world: SIMD3<Float>
        /// Нормаль поверхности в сторону камеры.
        var normal: SIMD3<Float>
        var distance: Float
        var surface: Surface
        /// Пиксель снимка камеры — для фото метки.
        var pixel: SIMD2<Float>
    }

    enum Result {
        case tracking          // камера теряет положение
        case noSurface         // в точке нет годной глубины
        case far(Float)
        case near
        case hit(Hit)
    }

    static let maxDistance: Float = 4.0
    static let minDistance: Float = 0.2

    /// Точка экрана (в координатах вида камеры, портрет) → пиксель снимка камеры.
    static func pixel(_ p: CGPoint, frame: ARFrame, viewport: CGSize) -> SIMD2<Float>? {
        guard viewport.width > 1, viewport.height > 1 else { return nil }
        // displayTransform: снимок (0…1) → экран (0…1); нам нужно обратное
        let t = frame.displayTransform(for: .portrait, viewportSize: viewport).inverted()
        let n = CGPoint(x: p.x / viewport.width, y: p.y / viewport.height).applying(t)
        guard n.x >= 0, n.y >= 0, n.x <= 1, n.y <= 1 else { return nil }
        let size = frame.camera.imageResolution
        return SIMD2<Float>(Float(n.x * size.width), Float(n.y * size.height))
    }

    static func probe(_ frame: ARFrame, at p: CGPoint, viewport: CGSize) -> Result {
        guard case .normal = frame.camera.trackingState else { return .tracking }
        guard let px = pixel(p, frame: frame, viewport: viewport),
              let data = frame.smoothedSceneDepth ?? frame.sceneDepth,
              let map = DepthProbe.DepthMap(data) else { return .noSurface }
        defer { map.unlock() }
        let cam = DepthProbe.Cam(frame)
        let sx = Float(map.w) / Float(cam.image.width), sy = Float(map.h) / Float(cam.image.height)
        let ix = Int((px.x * sx).rounded(.down)), iy = Int((px.y * sy).rounded(.down))

        /// Медиана глубины в окне (2·half+1)² с уверенностью не ниже средней.
        func depth(_ cx: Int, _ cy: Int, half: Int, need: Int) -> Float? {
            var v: [Float] = []
            v.reserveCapacity((2 * half + 1) * (2 * half + 1))
            for y in (cy - half)...(cy + half) {
                for x in (cx - half)...(cx + half) {
                    if let r = map.read(x, y), r.1 >= 1 { v.append(r.0) }
                }
            }
            return v.count >= need ? DepthProbe.median(v) : nil
        }
        func world(_ x: Int, _ y: Int, _ d: Float) -> SIMD3<Float> {
            cam.unproject(SIMD2<Float>((Float(x) + 0.5) / sx, (Float(y) + 0.5) / sy), d, world: cam.T)
        }

        guard let d = depth(ix, iy, half: 2, need: 8) else { return .noSurface }
        let c = world(ix, iy, d)
        let dist = simd_distance(cam.pos, c)
        if dist > maxDistance { return .far(dist) }
        if dist < minDistance { return .near }

        // нормаль: соседи слева-справа и сверху-снизу на карте глубины.
        // Сосед за краем предмета (глубина прыгнула больше 25 см) не годится — берём середину.
        let step = 5
        func neighbour(_ dx: Int, _ dy: Int) -> SIMD3<Float>? {
            guard let dd = depth(ix + dx, iy + dy, half: 1, need: 3), abs(dd - d) < 0.25 else { return nil }
            return world(ix + dx, iy + dy, dd)
        }
        let hx = (neighbour(step, 0) ?? c) - (neighbour(-step, 0) ?? c)
        let hy = (neighbour(0, step) ?? c) - (neighbour(0, -step) ?? c)
        let cr = simd_cross(hx, hy)
        guard simd_length(cr) > 1e-7 else { return .noSurface }
        var n = simd_normalize(cr)
        if simd_dot(n, cam.pos - c) < 0 { n = -n }
        let surface: Surface = n.y > 0.75 ? .floor : n.y < -0.75 ? .ceiling : abs(n.y) < 0.45 ? .wall : .slanted
        return .hit(Hit(world: c, normal: n, distance: dist, surface: surface, pixel: px))
    }

    /// Фото метки: квадрат снимка, который на глубине точки занимает 0,8 м (но не меньше 400 точек снимка),
    /// повёрнутый как видит человек, с оранжевым кольцом в точке. JPEG 0,7.
    static func photo(_ frame: ARFrame, hit: Hit, context: CIContext) -> Data? {
        let size = frame.camera.imageResolution
        let W = size.width, H = size.height
        guard W > 16, H > 16 else { return nil }
        let fx = CGFloat(frame.camera.intrinsics[0][0])
        let side = min(max(fx * 0.8 / CGFloat(max(hit.distance, minDistance)), 400), min(W, H)).rounded(.down)
        let px = CGFloat(hit.pixel.x), py = CGFloat(hit.pixel.y)
        let x0 = min(max(px - side / 2, 0), W - side).rounded()
        let y0 = min(max(py - side / 2, 0), H - side).rounded()
        // Core Image: начало координат внизу
        let rect = CGRect(x: x0, y: H - y0 - side, width: side, height: side)
        let image = CIImage(cvPixelBuffer: frame.capturedImage).cropped(to: rect)
        guard let cg = context.createCGImage(image, from: rect) else { return nil }

        let out: CGFloat = 480
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: out, height: out), format: format)
        let result = renderer.image { _ in
            // снимок камеры лежит на боку (телефон держат вертикально): ориентация .right ставит его как видит человек
            UIImage(cgImage: cg, scale: 1, orientation: .right).draw(in: CGRect(x: 0, y: 0, width: out, height: out))
            // точка (x, y) лежачего снимка после поворота: (сторона − y, x)
            let k = out / side
            let mx = (side - (py - y0)) * k, my = (px - x0) * k
            let ring = UIBezierPath(ovalIn: CGRect(x: mx - 18, y: my - 18, width: 36, height: 36))
            ring.lineWidth = 3
            UIColor.systemOrange.setStroke()
            ring.stroke()
        }
        return result.jpegData(compressionQuality: 0.7)
    }
}

/// Поставленные метки поверх камеры: белые кружки со значком типа. Только показ — касаний не ловит.
/// Положение кружков обновляет ScanCaptureController (30 раз в секунду, пока идёт съёмка и метки есть).
final class MarkOverlayView: UIView {
    struct Item {
        let id: UUID
        let world: SIMD3<Float>
        let symbol: String
    }

    private var items: [Item] = []
    private var dots: [UUID: UIView] = [:]
    private var symbols: [UUID: String] = [:]
    /// Где сейчас кружки на экране (только видимые) — чтобы понять, что коснулись метки.
    private(set) var positions: [UUID: CGPoint] = [:]

    var isEmpty: Bool { items.isEmpty }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) { super.init(coder: coder) }

    private static func icon(_ symbol: String) -> UIImage? {
        UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold))
    }

    func set(_ new: [Item]) {
        items = new
        let ids = Set(new.map(\.id))
        for (id, v) in dots where !ids.contains(id) {
            v.removeFromSuperview()
            dots[id] = nil
            symbols[id] = nil
            positions[id] = nil
        }
        for it in new {
            if let v = dots[it.id] {
                if symbols[it.id] != it.symbol, let img = v.subviews.first as? UIImageView {
                    img.image = Self.icon(it.symbol)
                    symbols[it.id] = it.symbol
                }
                continue
            }
            let v = UIView(frame: CGRect(x: 0, y: 0, width: 26, height: 26))
            v.backgroundColor = .white
            v.layer.cornerRadius = 13
            v.layer.shadowColor = UIColor.black.cgColor
            v.layer.shadowOpacity = 0.35
            v.layer.shadowRadius = 2
            v.layer.shadowOffset = .zero
            let img = UIImageView(image: Self.icon(it.symbol))
            img.tintColor = .systemBlue
            img.contentMode = .center
            img.frame = v.bounds
            v.addSubview(img)
            v.isHidden = true
            addSubview(v)
            dots[it.id] = v
            symbols[it.id] = it.symbol
        }
    }

    /// Поставить кружки по текущему кадру: точка мира → экран. За камерой и за краем экрана — прячем.
    func update(frame: ARFrame) {
        let size = bounds.size
        guard size.width > 1, size.height > 1 else { return }
        let inv = frame.camera.transform.inverse
        for it in items {
            guard let v = dots[it.id] else { continue }
            let q = inv * SIMD4<Float>(it.world, 1)
            var shown = q.z < -0.1
            var p = CGPoint.zero
            if shown {
                p = frame.camera.projectPoint(it.world, orientation: .portrait, viewportSize: size)
                shown = p.x > -20 && p.y > -20 && p.x < size.width + 20 && p.y < size.height + 20
            }
            if shown {
                v.center = p
                positions[it.id] = p
            } else {
                positions[it.id] = nil
            }
            if v.isHidden == shown { v.isHidden = !shown }
        }
    }

    func hideAll() {
        guard !positions.isEmpty else { return }
        for v in dots.values { v.isHidden = true }
        positions = [:]
    }

    /// Ближайшая метка к точке экрана, не дальше radius.
    func nearest(to p: CGPoint, within radius: CGFloat) -> UUID? {
        var best: (CGFloat, UUID)?
        for (id, q) in positions {
            let d = hypot(p.x - q.x, p.y - q.y)
            if d <= radius, best == nil || d < best!.0 { best = (d, id) }
        }
        return best?.1
    }

    /// Зелёное кольцо вокруг новой метки на 0,6 с.
    func flash(_ id: UUID) {
        guard let v = dots[id] else { return }
        v.layer.borderColor = UIColor.systemGreen.cgColor
        v.layer.borderWidth = 3
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak v] in
            v?.layer.borderWidth = 0
        }
    }

    /// Кольцо в месте касания: вспыхивает и гаснет за 1 с.
    func ring(at p: CGPoint) {
        let v = UIView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
        v.center = p
        v.backgroundColor = .clear
        v.layer.cornerRadius = 22
        v.layer.borderColor = UIColor.white.cgColor
        v.layer.borderWidth = 3
        addSubview(v)
        UIView.animate(withDuration: 1.0, animations: {
            v.alpha = 0
            v.transform = CGAffineTransform(scaleX: 1.5, y: 1.5)
        }, completion: { _ in
            v.removeFromSuperview()
        })
    }
}
