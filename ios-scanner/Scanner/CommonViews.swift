import SwiftUI

/// Строка-кнопка для списков. Неактивная — серая, с пояснением, когда станет доступна.
struct ActionLabel: View {
    let title: String
    let icon: String
    var disabledHint: String? = nil
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if !isEnabled, let disabledHint {
                    Text(disabledHint).font(.caption)
                }
            }
        }
        .foregroundStyle(isEnabled ? Color.accentColor : Color(.systemGray3))
    }
}

/// Любая неактивная кнопка заметно бледнеет и теряет цвет.
struct DimWhenDisabled: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    func body(content: Content) -> some View {
        content.opacity(isEnabled ? 1 : 0.35).saturation(isEnabled ? 1 : 0)
    }
}

extension View {
    func dimWhenDisabled() -> some View { modifier(DimWhenDisabled()) }
}

/// План на весь экран (просмотр). mode — режим единого экрана плана (переключатель сверху).
struct PlanFullScreen: View {
    let title: String
    let rooms: [PlanRoom]
    var mode: Binding<PlanMode>? = nil
    var isUnderConstruction = false
    var noFurniture = false
    @Environment(\.dismiss) private var dismiss
    @AppStorage("showFurniture") private var showFurniture = true

    /// Макет 0.7.2, §9.3 (тест Т6, п. 24): «потолок 2,70 м · по умолч.» не пишем в каждой комнате —
    /// один раз внизу: «Размеры с плана застройщика · потолок 2,70 м по умолч.».
    static func devPlanFootnote(_ rooms: [PlanRoom]) -> String {
        guard let r = rooms.first(where: { $0.isPlanSource && $0.height > 0 }) else {
            return "Размеры с плана застройщика"
        }
        let h = String(format: "%.2f", r.height).replacingOccurrences(of: ".", with: ",")
        return "Размеры с плана застройщика · потолок \(h) м" + (r.ceilingIsDefault ? " по умолч." : "")
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let mode { PlanModeBar(mode: mode, isUnderConstruction: isUnderConstruction) }
                ZoomablePlan(rooms: rooms,
                             footnote: isUnderConstruction ? PlanFullScreen.devPlanFootnote(rooms) : "Размеры по скану, ±2–6 см",
                             showFurniture: isUnderConstruction || noFurniture ? false : showFurniture)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !isUnderConstruction && !noFurniture {
                    ToolbarItem(placement: .topBarLeading) {
                        FurnitureChip(isOn: $showFurniture, height: 30)
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } }
            }
        }
    }
}

/// Фото на весь экран (фото метки). Закрывается касанием или кнопкой.
struct PhotoFullScreen: View {
    let image: UIImage
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            Image(uiImage: image).resizable().scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(Color.black.opacity(0.5), in: Circle())
            }
            .padding(16)
            .accessibilityLabel("Закрыть")
        }
        .contentShape(Rectangle())
        .onTapGesture { dismiss() }
    }
}

/// План с приближением.
/// Два пальца: развели — крупнее, свели — мельче (приближается то место, где пальцы).
/// Один палец — двигать план. Двойное касание — приблизить / вернуть весь план.
/// Подписи при приближении не растут, поэтому появляются размеры и коротких стен.
/// onTapWall — нажатие на стену (экран «Замеры»).
struct ZoomablePlan: View {
    let rooms: [PlanRoom]
    var selectedWall: UUID? = nil
    var measuredWalls: Set<UUID> = []
    var issueWalls: Set<UUID> = []
    var footnote = "Размеры по скану, ±2–6 см"
    /// Можно вращать план двумя пальцами и кнопкой (экран «Замеры»: повернуть план так, как стоишь в комнате).
    var rotatable = false
    var onTapWall: ((UUID, UUID) -> Void)? = nil
    /// Экран «Правка»: выбранный проём/предмет, нажатие в любую точку,
    /// перетаскивание выбранного предмета (сдвиг в метрах плана; true — палец отпущен).
    var selectedItem: UUID? = nil
    var editing = false
    var showFurniture = true
    var onTapPoint: ((CGPoint, PlanFrame) -> Void)? = nil
    var canDrag: ((CGPoint, PlanFrame) -> Bool)? = nil
    var onDragItem: ((CGPoint, Bool) -> Void)? = nil
    @AppStorage("units") private var units: Units = .mm

    @State private var zoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var pinchStart: (zoom: CGFloat, pan: CGSize)?
    @State private var dragStart: CGSize?
    @State private var size: CGSize = .zero
    @State private var rotation: Double = 0
    @State private var rotateStart: (rotation: Double, pan: CGSize)?
    /// Тянем предмет, а не план.
    @State private var draggingItem: Bool?
    @State private var showLegend = false

    private let maxZoom: CGFloat = 10

    private var hasMarks: Bool {
        rooms.contains { $0.marks.contains { !$0.mark.deleted } }
    }

    var body: some View {
        GeometryReader { geo in
            let canvas = PlanCanvasView(rooms: rooms, showLabels: true, showLengths: true, units: units,
                                        zoom: zoom, pan: pan, selectedWall: selectedWall,
                                        measuredWalls: measuredWalls, issueWalls: issueWalls,
                                        rotation: rotation, selectedItem: selectedItem, editing: editing,
                                        showFurniture: showFurniture)
            canvas
                .frame(width: geo.size.width, height: geo.size.height)
                .contentShape(Rectangle())
                .gesture(rotatable ? AnyGesture(drag.simultaneously(with: pinch).simultaneously(with: rotate).map { _ in () })
                                   : AnyGesture(drag.simultaneously(with: pinch).map { _ in () }))
                .onTapGesture(count: 2, coordinateSpace: .local) { loc in
                    withAnimation(.easeInOut(duration: 0.25)) {
                        if zoom > 1.2 { zoom = 1; pan = .zero; rotation = 0 } else { zoomBy(3, at: loc) }
                    }
                }
                .onTapGesture(count: 1, coordinateSpace: .local) { loc in
                    if let onTapPoint, let frame = currentFrame(geo.size, canvas.padding) {
                        onTapPoint(loc, frame)
                        return
                    }
                    guard let onTapWall,
                          let frame = PlanFrame(rooms: rooms, size: geo.size, pad: canvas.padding,
                                                zoom: zoom, pan: pan, rotation: rotation),
                          let hit = frame.wall(at: loc, in: rooms) else { return }
                    onTapWall(hit.room, hit.wall)
                }
                .onAppear { size = geo.size }
                .onChange(of: geo.size) { _, s in size = s }
        }
        .clipped()
        // план «Строится» не прячется под подписью внизу
        .padding(.bottom, !footnote.isEmpty && rooms.contains(where: \.isPlanSource) ? 52 : 0)
        .background(Color.white)
        .overlay(alignment: .bottom) {
            // внизу только подпись, «Обозначения», «Весь план» (когда приближено) и «Повернуть»;
            // приближать — двумя пальцами или двойным касанием
            HStack(alignment: .bottom, spacing: 8) {
                if !footnote.isEmpty {
                    Text(footnote).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(2)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .glass(Capsule())
                }
                Spacer(minLength: 0)
                if !editing && hasMarks {
                    Button { showLegend = true } label: {
                        HStack(spacing: 5) {
                            MarkBadgeIcon(item: .outlet, size: 16)
                            Text("Обозначения").font(.caption.weight(.semibold))
                        }
                        .fixedSize()
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .glass(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                if zoom > 1.01 || abs(rotation) > 0.001 {
                    smallButton("arrow.down.right.and.arrow.up.left", label: "Весь план") { zoom = 1; pan = .zero; rotation = 0 }
                        .transition(.scale.combined(with: .opacity))
                }
                if rotatable {
                    smallButton("rotate.right", label: "Повернуть на 90°") { rotateBy(.pi / 2) }
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
            .animation(.easeOut(duration: 0.15), value: zoom > 1.01 || abs(rotation) > 0.001)
            .environment(\.colorScheme, .light)          // лежит на белом листе
        }
        .sheet(isPresented: $showLegend) {
            MarksLegendSheet(rooms: rooms)
                .presentationDetents([.medium])
        }
    }

    /// Небольшая круглая кнопка на стекле (вместо прежних четырёх больших кнопок зума).
    private func smallButton(_ icon: String, label: String, _ action: @escaping () -> Void) -> some View {
        Button { withAnimation(.easeInOut(duration: 0.2)) { action() } } label: {
            Image(systemName: icon).font(.system(size: 15, weight: .semibold))
                .frame(width: 38, height: 38)
                .glass(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var center: CGPoint { CGPoint(x: size.width / 2, y: size.height / 2) }

    private func currentFrame(_ s: CGSize, _ pad: CGFloat) -> PlanFrame? {
        PlanFrame(rooms: rooms, size: s, pad: pad, zoom: zoom, pan: pan, rotation: rotation)
    }

    /// Поворот вокруг центра экрана: то, что сейчас в центре, там и остаётся.
    private func rotateBy(_ d: Double) {
        let c = CGFloat(cos(d)), s = CGFloat(sin(d))
        pan = CGSize(width: pan.width * c - pan.height * s, height: pan.width * s + pan.height * c)
        rotation += d
    }

    /// Поворот двумя пальцами — только намеренный: первые 20° щипок план не крутит (тест Т8-А п. 49),
    /// а почти ровный угол (до 8° от четверти) встаёт ровно.
    private var rotate: some Gesture {
        RotateGesture()
            .onChanged { v in
                let turn = v.rotation.radians, dead = 20.0 * Double.pi / 180
                guard rotateStart != nil || abs(turn) > dead else { return }
                // сдвиг не трогаем: им одновременно управляет приближение двумя пальцами
                let start = rotateStart ?? (rotation, pan)
                rotateStart = start
                rotation = start.rotation + turn - (turn > 0 ? dead : -dead)
            }
            .onEnded { _ in
                if rotateStart != nil {
                    let q = (rotation / (Double.pi / 2)).rounded() * Double.pi / 2
                    if abs(rotation - q) < 8 * Double.pi / 180 { withAnimation(.easeOut(duration: 0.15)) { rotation = q } }
                }
                rotateStart = nil
                dragStart = nil
            }
    }

    /// Приблизить в k раз так, чтобы точка q осталась на месте.
    private func zoomBy(_ k: CGFloat, at q: CGPoint) {
        apply(zoom: zoom * k, from: zoom, pan: pan, at: q)
    }

    private func apply(zoom z1Raw: CGFloat, from z0: CGFloat, pan p0: CGSize, at q: CGPoint) {
        let z1 = min(max(z1Raw, 1), maxZoom)
        let c = center
        let r = z1 / z0
        var p = CGSize(width: (q.x - c.x) - (q.x - c.x - p0.width) * r,
                       height: (q.y - c.y) - (q.y - c.y - p0.height) * r)
        if z1 <= 1.001 { p = .zero }
        zoom = z1
        pan = clamp(p, zoom: z1)
    }

    /// План не уезжает за край целиком.
    private func clamp(_ p: CGSize, zoom z: CGFloat) -> CGSize {
        let mx = size.width * (z - 1) / 2 + size.width * 0.25
        let my = size.height * (z - 1) / 2 + size.height * 0.25
        return CGSize(width: min(max(p.width, -mx), mx), height: min(max(p.height, -my), my))
    }

    private var pinch: some Gesture {
        MagnifyGesture()
            .onChanged { v in
                let start = pinchStart ?? (zoom, pan)
                pinchStart = start
                apply(zoom: start.zoom * v.magnification, from: start.zoom, pan: start.pan, at: v.startLocation)
            }
            .onEnded { _ in
                pinchStart = nil
                dragStart = nil
            }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { v in
                guard pinchStart == nil, rotateStart == nil else { dragStart = nil; return }
                // правка: палец лёг на выбранный предмет — тянем предмет
                if draggingItem == nil {
                    let pad: CGFloat = 28
                    if let canDrag, let f = currentFrame(size, pad), canDrag(v.startLocation, f) {
                        draggingItem = true
                    } else {
                        draggingItem = false
                    }
                }
                if draggingItem == true {
                    if let f = currentFrame(size, 28) { onDragItem?(f.toPlan(v.translation), false) }
                    return
                }
                // начало считаем так, чтобы план не прыгал после того, как убрали второй палец
                let start = dragStart ?? CGSize(width: pan.width - v.translation.width,
                                                height: pan.height - v.translation.height)
                dragStart = start
                pan = clamp(CGSize(width: start.width + v.translation.width,
                                   height: start.height + v.translation.height), zoom: zoom)
            }
            .onEnded { v in
                if draggingItem == true, let f = currentFrame(size, 28) { onDragItem?(f.toPlan(v.translation), true) }
                draggingItem = nil
                dragStart = nil
            }
    }
}

/// Совет о нагреве в шторке и на карточке «Готово».
/// level 1 — тёплый (оранжевый, «это нормально»), 2 — горячий (красный, «сделайте паузу»).
/// Пояснение к градуснику (по нажатию на него). Оранжевой плашки на карточке «Готово» и в списке
/// помещений больше нет (тест Т3, 0.6.3): о нагреве говорит только градусник.
enum WarmPhone {
    static func title(_ level: Int) -> String { level >= 2 ? "Телефон горячий" : "Телефон тёплый" }
    static func message(_ level: Int) -> String {
        level >= 2
            ? "Перед следующим помещением положите его на 5 минут экраном вверх, из обмера не выходите — иначе снятое придётся переснимать. Снимите чехол и отключите зарядку."
            : "Это нормально: камера, LiDAR и построение 3D работают одновременно. Можно продолжать. Чтобы грелся меньше: снимите чехол и не снимайте на зарядке."
    }
}

/// Значок нагрева в углу экрана во время съёмки: оранжевый — тёплый, красный — горячий.
struct HeatBadge: View {
    let level: Int
    var body: some View {
        Image(systemName: level >= 2 ? "thermometer.high" : "thermometer.medium")
            .font(.system(size: 17, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 44, height: 44)
            .background((level >= 2 ? Color.red : Color.orange).opacity(0.9), in: Circle())
            .accessibilityLabel(level >= 2 ? "Телефон горячий" : "Телефон тёплый, это нормально")
    }
}

/// Шторка «Обозначения» с экрана плана: только виды меток, которые есть в объекте.
struct MarksLegendSheet: View {
    let rooms: [PlanRoom]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    private var items: [MarkBadge.LegendItem] { MarkBadge.legendItems(in: rooms) }

    /// Есть ли на стенах близкие метки, которые могут собираться в «пачку».
    private var hasCloseMarks: Bool {
        for r in rooms {
            var byWall: [UUID: [Double]] = [:]
            for pm in r.marks where !pm.mark.deleted && !pm.free && pm.mark.type != .riser {
                if let w = pm.wall { byWall[w, default: []].append(pm.along) }
            }
            for arr in byWall.values {
                let s = arr.sorted()
                for i in 1..<s.count where s[i] - s[i - 1] < 0.35 { return true }
            }
        }
        return false
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(items) { item in
                    HStack(spacing: 12) {
                        MarkBadgeIcon(item: item, size: 22)
                        Text(item.title)
                        if let word = item.word {
                            Text(word)
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(item.palette.word(dark: colorScheme == .dark))
                        }
                    }
                }
                if hasCloseMarks {
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.secondary.opacity(0.7), lineWidth: 1)
                            .frame(width: 26, height: 14)
                        Text("Метки рядом — в одной рамке")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Обозначения")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } }
            }
        }
    }
}
