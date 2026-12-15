import ARKit
import CoreImage
import RoomPlan
import SwiftUI
import UIKit

/// Камера RoomPlan для SwiftUI.
struct CaptureHost: UIViewControllerRepresentable {
    let controller: ScanCaptureController
    func makeUIViewController(context: Context) -> ScanCaptureController { controller }
    func updateUIViewController(_ vc: ScanCaptureController, context: Context) {}
}

/// Управляет сканированием. Вся квартира снимается в ОДНОЙ AR-сессии: между комнатами
/// останавливаем только RoomCaptureSession (pauseARSession: false), поэтому телефон не теряет
/// положение и комнаты в любом порядке ложатся в общую систему координат.
final class ScanCaptureController: UIViewController, RoomCaptureViewDelegate, RoomCaptureSessionDelegate {
    weak var model: ScanViewModel?

    private var captureView: RoomCaptureView!
    private let configuration = RoomCaptureSession.Configuration()
    private var discardNext = false
    private var appleInstruction: RoomCaptureSession.Instruction = .normal
    private var appleInstructionAt = Date.distantPast
    private var ticker: Task<Void, Never>?
    private var probeTicker: Task<Void, Never>?
    private var overlayTicker: Task<Void, Never>?
    /// Идёт ли съёмка помещения (между run и didEndWith). Лишний stop() не вызываем.
    private var isCapturing = false

    var arSession: ARSession? { captureView?.captureSession.arSession }
    /// Проверка окон и дверей глубиной LiDAR (см. DepthProbe) и последний промежуточный скан комнаты.
    let probe = DepthProbe()
    private var latestRoom: CapturedRoom?
    /// Метки инженерии поверх камеры (белые кружки) и контекст для фото меток.
    let markOverlay = MarkOverlayView()
    private let photoContext = CIContext(options: [.cacheIntermediates: false])

    init() { super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { super.init(coder: coder) }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        captureView = RoomCaptureView(frame: view.bounds)
        captureView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        captureView.delegate = self
        captureView.captureSession.delegate = self
        view.addSubview(captureView)
        markOverlay.frame = view.bounds
        markOverlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(markOverlay)
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                self?.tick()
            }
        }
        // проверка глубины — 5 раз в секунду: больше кадров с хороших ракурсов
        probeTicker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 200_000_000)
                self?.probeTick()
            }
        }
        // кружки меток поверх камеры — 30 раз в секунду; без меток ничего не делает
        overlayTicker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 33_000_000)
                self?.overlayTick()
            }
        }
    }

    deinit {
        ticker?.cancel()
        probeTicker?.cancel()
        overlayTicker?.cancel()
    }

    private func probeTick() {
        guard let model, model.phase == .scanning, let frame = arSession?.currentFrame else { return }
        if let room = latestRoom { probe.process(frame: frame, room: room) }
        // режим меток: что под крестиком в центре экрана (лёгкая проверка, см. MarkProbe)
        if model.markMode {
            let size = view.bounds.size
            model.crossTick(MarkProbe.probe(frame, at: CGPoint(x: size.width / 2, y: size.height / 2), viewport: size))
        }
    }

    private func overlayTick() {
        guard !markOverlay.isEmpty else { return }
        guard model?.phase == .scanning, let frame = arSession?.currentFrame else {
            markOverlay.hideAll()
            return
        }
        markOverlay.update(frame: frame)
    }

    // MARK: - Метки инженерии

    /// Проверить точку экрана прямо сейчас (nil — крестик в центре). Кадр нужен для фото метки.
    func probeMark(at p: CGPoint?) -> (result: MarkProbe.Result, frame: ARFrame)? {
        guard let frame = arSession?.currentFrame else { return nil }
        let size = view.bounds.size
        let q = p ?? CGPoint(x: size.width / 2, y: size.height / 2)
        return (MarkProbe.probe(frame, at: q, viewport: size), frame)
    }

    func markPhoto(_ frame: ARFrame, _ hit: MarkProbe.Hit) -> Data? {
        MarkProbe.photo(frame, hit: hit, context: photoContext)
    }

    // MARK: - Команды от модели

    func start() {
        guard let captureView else { return }
        discardNext = false
        appleInstruction = .normal
        isCapturing = true
        probe.reset()
        latestRoom = nil
        captureView.captureSession.run(configuration: configuration)
    }

    /// «Комната готова»: остановить сканирование комнаты, AR-сессию не трогаем.
    func finish() {
        guard isCapturing else { return }
        captureView?.captureSession.stop(pauseARSession: false)
    }

    /// Отмена комнаты: результат выбросим, когда придёт.
    func cancel() {
        guard isCapturing else { return }
        discardNext = true
        captureView?.captureSession.stop(pauseARSession: false)
    }

    /// Выход с экрана: всё останавливаем.
    func shutdown() {
        ticker?.cancel()
        probeTicker?.cancel()
        overlayTicker?.cancel()
        guard let captureView else { return }
        if isCapturing {
            discardNext = true
            captureView.captureSession.stop()
        }
        captureView.captureSession.arSession.pause()
    }

    // MARK: - RoomCaptureViewDelegate

    /// false — не показывать экран результата Apple (из-за него был белый экран
    /// с английской подсказкой). Комнату обрабатываем сами через RoomBuilder.
    func captureView(shouldPresent roomDataForProcessing: CapturedRoomData, error: Error?) -> Bool {
        false
    }

    func captureView(didPresent processedResult: CapturedRoom, error: Error?) {}

    // MARK: - RoomCaptureSessionDelegate

    func captureSession(_ session: RoomCaptureSession, didStartWith configuration: RoomCaptureSession.Configuration) {
        DispatchQueue.main.async { self.model?.scanDidStart() }
    }

    func captureSession(_ session: RoomCaptureSession, didUpdate room: CapturedRoom) {
        DispatchQueue.main.async {
            self.latestRoom = room
            self.model?.liveUpdate(room)
        }
    }

    func captureSession(_ session: RoomCaptureSession, didProvide instruction: RoomCaptureSession.Instruction) {
        DispatchQueue.main.async {
            self.appleInstruction = instruction
            self.appleInstructionAt = Date()
        }
    }

    func captureSession(_ session: RoomCaptureSession, didEndWith data: CapturedRoomData, error: Error?) {
        DispatchQueue.main.async {
            self.isCapturing = false
            if self.discardNext {
                self.discardNext = false
                self.model?.scanCancelled()
                return
            }
            if let error {
                self.model?.roomFailed(error.localizedDescription)
                return
            }
            Task { @MainActor in
                do {
                    let room = try await RoomBuilder(options: [.beautifyObjects]).capturedRoom(from: data)
                    self.model?.roomProcessed(room)
                } catch {
                    self.model?.roomFailed(error.localizedDescription)
                }
            }
        }
    }

    // MARK: - Подсказки: опрос камеры дважды в секунду

    private func tick() {
        guard let model, let frame = arSession?.currentFrame else { return }
        // Точку «вы здесь» обновляем, только если телефон заметно сдвинулся или повернулся:
        // лишние перерисовки мешают меню и полям ввода в шторке.
        let pose = PlanBuilder.pose(frame.camera.transform)
        if let old = model.device {
            let moved = hypot(pose.position.x - old.position.x, pose.position.y - old.position.y)
            let turned = hypot(pose.heading.x - old.heading.x, pose.heading.y - old.heading.y)
            if moved > 0.05 || turned > 0.1 { model.device = pose }
        } else {
            model.device = pose
        }
        let thermal = ProcessInfo.processInfo.thermalState
        let heat = thermal == .critical ? 2 : thermal == .serious ? 1 : 0
        if model.heat != heat { model.heat = heat }
        guard model.phase == .scanning else {
            model.propose(nil)
            if model.appleHintActive { model.appleHintActive = false }
            return
        }

        // Системные подсказки RoomPlan («Переместите устройство…», «Отодвиньте…», «Двигайтесь медленнее» и др.)
        // iOS показывает сама на русском — не дублируем их и скрываем свои несерьёзные подсказки, пока они на экране.
        let appleActive = (appleInstruction != .normal && Date().timeIntervalSince(appleInstructionAt) < 2.5)
            || frame.camera.trackingState == .limited(.initializing)
        if model.appleHintActive != appleActive { model.appleHintActive = appleActive }

        // «Тёплый» телефон (serious) при LiDAR — обычное дело, съёмку не прерываем.
        // Предупреждаем только когда iOS сама начинает душить камеру (critical), потеряно положение или темно.
        var hint: ScanHint? = thermal == .critical ? .hot : nil
        if hint == nil {
            switch frame.camera.trackingState {
            case .notAvailable, .limited(.relocalizing): hint = .lost
            default: break
            }
        }
        if hint == nil, !appleActive, Self.luma(frame.capturedImage) < 55 {
            hint = .dark
        }
        model.propose(hint)
    }

    /// Средняя яркость кадра (канал Y, 16…235) по сетке точек.
    static func luma(_ pb: CVPixelBuffer) -> Double {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard CVPixelBufferGetPlaneCount(pb) > 0,
              let base = CVPixelBufferGetBaseAddressOfPlane(pb, 0) else { return 255 }
        let w = CVPixelBufferGetWidthOfPlane(pb, 0)
        let h = CVPixelBufferGetHeightOfPlane(pb, 0)
        let row = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        let p = base.assumingMemoryBound(to: UInt8.self)
        var sum = 0, n = 0
        for y in stride(from: 0, to: h, by: max(h / 24, 1)) {
            for x in stride(from: 0, to: w, by: max(w / 32, 1)) {
                sum += Int(p[y * row + x])
                n += 1
            }
        }
        return n > 0 ? Double(sum) / Double(n) : 255
    }
}

/// Подсказка сверху экрана. Показываем по одной, без мелькания.
enum ScanHint: Equatable {
    case closer, farther, slowDown, dark, lowTexture, lost, initializing, hot

    var text: String {
        switch self {
        case .closer: return "Подойдите ближе к стене"
        case .farther: return "Отойдите от стены"
        case .slowDown: return "Двигайтесь медленнее"
        case .dark: return "Мало света — включите свет или откройте шторы"
        case .lowTexture: return "Мало деталей — наведите камеру на угол или дверь"
        case .lost: return "Телефон потерял положение — вернитесь к уже снятому месту"
        case .initializing: return "Медленно поведите телефоном из стороны в сторону"
        case .hot: return "Телефон горячий — доснимите комнату и нажмите «Комната готова»"
        }
    }

    var symbol: String {
        switch self {
        case .closer: return "arrow.up.forward"
        case .farther: return "arrow.down.backward"
        case .slowDown: return "tortoise"
        case .dark: return "lightbulb"
        case .lowTexture: return "viewfinder"
        case .lost: return "location.slash"
        case .initializing: return "arrow.left.and.right"
        case .hot: return "thermometer.high"
        }
    }

    var serious: Bool { self == .lost || self == .hot }
}

/// Проверка помещения после скана: что стоит переснять.
enum RoomChecks {
    static func warnings(_ r: CapturedRoom) -> [String] {
        var w: [String] = []
        if r.walls.count < 3 {
            w.append("Мало стен (\(r.walls.count)) — пройдите вдоль всех стен")
        }
        if r.floors.isEmpty {
            w.append("Не найден пол — наведите камеру на пол у стен")
        }
        let lowWalls = r.walls.filter { $0.confidence == .low }.count
        if lowWalls > 0 {
            w.append("Стены распознаны плохо (\(lowWalls)) — уточните их рулеткой в «Замерах» или пройдите вдоль них ещё раз")
        }
        if r.windows.contains(where: { $0.confidence == .low }) {
            w.append("Окно распознано плохо — уточните его рулеткой в «Замерах» (переснимать не обязательно)")
        }
        if r.doors.contains(where: { $0.confidence == .low }) {
            w.append("Дверь распознана плохо — уточните её рулеткой в «Замерах» (переснимать не обязательно)")
        }
        if r.walls.count >= 3 && !closed(r) {
            w.append("Контур не замкнут — обойдите углы ещё раз")
        }
        return w
    }

    /// Каждый конец стены должен сходиться с концом другой стены (±35 см).
    private static func closed(_ r: CapturedRoom) -> Bool {
        let segs = r.walls.map { PlanBuilder.seg($0) }
        for (i, s) in segs.enumerated() {
            for end in [s.a, s.b] {
                let ok = segs.enumerated().contains { j, t in
                    j != i && (dist(end, t.a) < 0.35 || dist(end, t.b) < 0.35)
                }
                if !ok { return false }
            }
        }
        return true
    }

    private static func dist(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
}
