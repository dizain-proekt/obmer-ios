import SwiftUI
import UIKit

// MARK: - Обводка плана застройщика: экран (0.7.4, макет «три режима» §4–8)

/// Комнаты → Двери и окна → Высота. Одна карточка постоянной высоты, план под ней не двигается никогда.
struct DevPlanTraceView: View {
    let projectId: UUID
    let startStep: DevPlanTraceModel.Step
    /// С чего продолжить: площадь плана или готовая комната.
    var focus: DevPlanTraceModel.Focus?
    let onCrop: () -> Void
    let onClose: () -> Void
    /// «Есть PDF» — заменить план (делает экран объекта, с вопросом).
    let onReplacePlan: (() -> Void)?

    @EnvironmentObject private var store: ProjectStore
    @Environment(\.scenePhase) private var phase
    @StateObject private var model: DevPlanTraceModel
    @State private var showTypes = false
    @State private var showMethods = false
    @State private var askName = false
    @State private var nameText = ""
    @State private var lengthText = ""
    @State private var askCeiling = false
    @State private var ceilingText = ""
    @State private var askSkip = false
    @State private var askReset = false
    @State private var askCrop = false
    @State private var askDelete = false
    @State private var sourcePhoto: SourcePlanPhoto?

    init(projectId: UUID, startStep: DevPlanTraceModel.Step = .rooms, focus: DevPlanTraceModel.Focus? = nil, onCrop: @escaping () -> Void,
         onClose: @escaping () -> Void, onReplacePlan: (() -> Void)? = nil) {
        self.projectId = projectId
        self.startStep = startStep
        self.focus = focus
        self.onCrop = onCrop
        self.onClose = onClose
        self.onReplacePlan = onReplacePlan
        _model = StateObject(wrappedValue: DevPlanTraceModel(projectId: projectId))
    }

    static let cardHeight: CGFloat = 248

    var body: some View {
        screen
            .sheet(isPresented: $showTypes) { typesSheet }
            .fullScreenCover(item: $sourcePhoto) { PhotoFullScreen(image: $0.image) }
            .modifier(inputs)
            .modifier(questions)
    }

    private var screen: some View {
        VStack(spacing: 0) {
            plan
            card
        }
        .ignoresSafeArea(.container, edges: .bottom)
        .ignoresSafeArea(.keyboard)
        .background(Color(.systemGray6).ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar { toolbar }
        .onAppear { model.start(store, at: startStep, focus: focus) }
        .onDisappear { model.keepDraft(close: false) }
        .onChange(of: phase) { _, p in
            if p != .active { model.touchCancel(); model.keepDraft(close: false) }
        }
    }

    private var inputs: TraceInputs {
        TraceInputs(model: model, askName: $askName, nameText: $nameText, lengthText: $lengthText, askCeiling: $askCeiling, ceilingText: $ceilingText)
    }

    private var questions: TraceQuestions {
        TraceQuestions(model: model, askSkip: $askSkip, askReset: $askReset, askCrop: $askCrop, askDelete: $askDelete, onCrop: onCrop)
    }

    // MARK: Шапка

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(action: back) {
                HStack(spacing: 3) {
                    Image(systemName: "chevron.left").fontWeight(.semibold)
                    Text(model.step == .rooms ? "Объект" : model.step == .doors ? "Комнаты" : "Двери")
                }
            }
            .accessibilityIdentifier("trace.back")
        }
        ToolbarItem(placement: .principal) {
            VStack(spacing: 0) {
                Text(model.step == .rooms ? "Комнаты" : model.step == .doors ? "Двери и окна" : "Высота").font(.headline)
                Text("шаг \(model.step == .rooms ? 2 : model.step == .doors ? 3 : 4) из 4").font(.caption).foregroundStyle(.secondary)
            }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if model.zoomed {
                Button { model.fitAll() } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                    .accessibilityLabel("Весь план")
                    .accessibilityIdentifier("trace.fit")
            }
            Menu {
                Button {
                    if let p = model.project, let img = store.loadDevPlanImage(p) { sourcePhoto = SourcePlanPhoto(image: img) }
                } label: { Label("Исходный план", systemImage: "doc.text.image") }
                Button { if model.rooms.isEmpty { onCrop() } else { askCrop = true } } label: { Label("Обрезать заново", systemImage: "crop") }
                Button(role: .destructive) { askReset = true } label: { Label("Начать заново", systemImage: "arrow.counterclockwise") }
            } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel("Ещё")
                .accessibilityIdentifier("trace.menu")
        }
    }

    private func back() {
        switch model.step {
        case .rooms: model.keepDraft(close: true); onClose()
        case .doors: model.backToRooms()
        case .height: model.backToDoors()
        }
    }

    // MARK: План

    private var plan: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                TraceCanvas(model: model, camera: model.camera)
                TraceTouchPad(model: model)
                bubble
                if let l = model.loupe { loupe(l) }
                if model.image == nil { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
                if UITestMode.isOn {
                    Color.clear.frame(width: 1, height: 1)
                        .accessibilityElement()
                        .accessibilityIdentifier("trace.state")
                        .accessibilityValue(model.testState)
                }
            }
            .onAppear { model.layout(geo.size) }
            .onChange(of: geo.size) { _, s in model.layout(s) }
        }
        .clipped()
    }

    /// Лупа 132×132 в верхнем углу, ×2,5 к экрану: план, контур, двигаемая стена, размер (§6.1).
    private func loupe(_ l: DevPlanTraceModel.Loupe) -> some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        return ZStack(alignment: .bottom) {
            TraceCanvas(model: model, camera: PlanCamera(k: model.camera.k * 2.5, c: l.point), inLoupe: true)
            Path { p in
                p.move(to: CGPoint(x: 52, y: 66)); p.addLine(to: CGPoint(x: 80, y: 66))
                p.move(to: CGPoint(x: 66, y: 52)); p.addLine(to: CGPoint(x: 66, y: 80))
            }
            .stroke(l.snapped ? Color.green : Color.accentColor, lineWidth: 1.5)
            if let t = l.text {
                HStack(spacing: 4) {
                    Text(t).lineLimit(1).minimumScaleFactor(0.6)
                    if l.snapped { Image(systemName: "checkmark").foregroundStyle(.green) }
                }
                .font(.system(size: 12, weight: .bold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: 26)
                .background(Color.black.opacity(0.72))
            }
        }
        .frame(width: 132, height: 132)
        .background(Color.white)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white, lineWidth: 3))
        .shadow(color: .black.opacity(0.28), radius: 10, y: 4)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: l.right ? .trailing : .leading)
        .allowsHitTesting(false)
        .transition(.opacity)
        .accessibilityHidden(true)
    }

    /// Пузырь стены или угла — снаружи комнаты, не закрывает цифры и карточку.
    @ViewBuilder private var bubble: some View {
        if let b = model.bubble, let s = model.draft?.shape {
            HStack(spacing: 0) {
                switch b {
                case .wall(let i):
                    bubbleButton("Сделать уступ", "stairs", id: "bubble.split") { model.splitWall(i) }
                    if model.canCollapse(i) {
                        bubbleLine
                        bubbleButton("Убрать уступ", "minus", id: "bubble.collapse") { model.collapseWall(i) }
                    }
                case .corner(let i):
                    if model.canDeleteCorner {
                        bubbleButton("Удалить угол", "trash", id: "bubble.delete") { model.deleteCorner(i) }
                        bubbleLine
                    }
                    bubbleButton(model.draft?.free == i ? "Прямой угол" : "Косой угол", "angle", id: "bubble.free") { model.freeCorner(i) }
                }
            }
            .background(Color.black.opacity(0.84), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .fixedSize()
            .position(bubblePoint(b, s))
        }
    }

    private var bubbleLine: some View { Rectangle().fill(Color.white.opacity(0.35)).frame(width: 0.5, height: 22) }

    private func bubbleButton(_ title: String, _ icon: String, id: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(height: 44)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private func bubblePoint(_ b: DevPlanTraceModel.Bubble, _ s: RoomShape) -> CGPoint {
        let size = model.size
        var anchor = CGPoint.zero, out = CGVector(dx: 0, dy: 1), half: CGFloat = 80
        switch b {
        case .wall(let i):
            guard i < s.count else { return CGPoint(x: -500, y: -500) }
            let w = s.wall(i), n = TraceGeometry.inward(s.corners, i)
            anchor = CGPoint(x: (w.a.x + w.b.x) / 2, y: (w.a.y + w.b.y) / 2)
            out = CGVector(dx: -n.dx, dy: -n.dy)
            if model.canCollapse(i) { half = 150 }
        case .corner(let i):
            guard i < s.count else { return CGPoint(x: -500, y: -500) }
            let a = TraceGeometry.inward(s.corners, i), c = TraceGeometry.inward(s.corners, s.prev(i))
            anchor = s.corners[i]
            out = CGVector(dx: 0, dy: a.dy + c.dy > 0 ? -1 : 1)
            half = 136
        }
        let p = model.camera.screen(anchor, size), side = abs(out.dx) > abs(out.dy)
        var q = CGPoint(x: p.x + (side ? out.dx * (half + 22) : 0), y: p.y + (side ? 0 : out.dy > 0 ? 42 : -42))
        // не влез сбоку — над или под стеной
        if side, q.x < half + 8 || q.x > size.width - half - 8 { q = CGPoint(x: p.x, y: p.y < size.height / 2 ? p.y + 60 : p.y - 60) }
        return CGPoint(x: min(max(q.x, half + 8), max(half + 8, size.width - half - 8)), y: min(max(q.y, 30), size.height - 30))
    }

    // MARK: - Карточка: 28 + 34 + 66 + 50, всего 248 (§4.1)

    private var card: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch model.card {
            case .loading: loadingCard
            case .ask: askCard
            case .overview: overviewCard
            case .list: listCard
            case .searching: searchingCard
            case .room: roomCard
            case .mismatch(let id): mismatchCard(id)
            case .allOff, .pickWall: lengthCard
            case .done: doneCard
            case .doors, .opening: doorsCard
            case .height: heightCard
            }
        }
        .padding(.top, 12)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, minHeight: Self.cardHeight, maxHeight: Self.cardHeight, alignment: .top)
        .background(Color(.systemBackground))
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24, style: .continuous))
        .shadow(color: .black.opacity(0.10), radius: 10, y: -2)
    }

    private func row1<T: View>(_ title: String, _ sub: String? = nil, dot: Color? = nil, ok: Bool = false, @ViewBuilder _ trailing: () -> T) -> some View {
        HStack(spacing: 7) {
            if let d = dot { Circle().fill(d).frame(width: 9, height: 9) }
            Text(title).font(.system(size: 18, weight: .bold)).lineLimit(1).minimumScaleFactor(0.7).layoutPriority(1)
                .accessibilityIdentifier("trace.title")
            if let s = sub {
                // площадь — целиком («19,3…» на SE): сжимается имя
                Text(s).font(.system(size: 15).monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                    .layoutPriority(s.count <= 8 ? 2 : 0)
                    .accessibilityIdentifier("trace.sub")
            }
            if ok { okMark }
            Spacer(minLength: 4)
            trailing()
        }
        .frame(height: 28)
    }

    private var okMark: some View {
        HStack(spacing: 4) {
            Image(systemName: "checkmark").font(.system(size: 12, weight: .bold))
            Text("сходится").font(.system(size: 14, weight: .semibold))
        }
        .foregroundStyle(TraceColors.okText)
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("trace.ok")
    }

    /// Строка 2: сообщение о последнем действии или подсказка. Высота всегда 34.
    private func row2(_ text: String, _ tone: DevPlanTraceModel.Tone = .info, icon: String = "hand.tap", live: Bool = true) -> some View {
        let n = live ? model.note : nil
        let t = n?.text ?? text, tone = n?.tone ?? tone
        let sign = tone == .ok ? "checkmark" : tone == .warn ? "exclamationmark.triangle" : n == nil ? icon : "info.circle"
        let color: Color = tone == .ok ? TraceColors.okText : tone == .warn ? TraceColors.warnText : .secondary
        return HStack(spacing: 7) {
            Image(systemName: sign).font(.system(size: 14, weight: .semibold)).foregroundStyle(tone == .info ? Color.accentColor : color)
            Text(t).font(.system(size: 14, weight: tone == .info ? .regular : .semibold)).foregroundStyle(color)
                .lineLimit(1).minimumScaleFactor(0.75)
                .accessibilityIdentifier("trace.hint")
            Spacer(minLength: 0)
        }
        .frame(height: 34)
    }

    /// Вторая кнопка слева, ширина 104.
    private struct Left {
        let title: String
        var icon: String?
        var on = true
        let action: () -> Void
    }

    private func buttons(_ title: String, _ icon: String, left: Left? = nil, enabled: Bool = true, _ action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            if let l = left {
                Button(action: l.action) {
                    HStack(spacing: 4) {
                        if let i = l.icon { Image(systemName: i).font(.system(size: 13, weight: .semibold)) }
                        Text(l.title).font(.system(size: 15, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(l.on ? Color.accentColor : Color(.systemGray2))
                    .frame(width: 104, height: 50)
                    .background(TraceColors.tile, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(!l.on)
                .accessibilityIdentifier("trace.secondary")
            }
            Button(action: action) {
                HStack(spacing: 7) {
                    Image(systemName: icon).font(.system(size: 16, weight: .semibold))
                    Text(title).lineLimit(1).minimumScaleFactor(0.75)
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(!enabled)
            .accessibilityIdentifier("trace.primary")
        }
        .frame(height: 50)
    }

    private var skeleton: some View {
        HStack(spacing: 6) {
            ForEach(0..<5, id: \.self) { _ in RoundedRectangle(cornerRadius: 14, style: .continuous).fill(TraceColors.tile) }
        }
        .frame(height: 66)
    }

    private func tile(_ title: String, icon: String? = nil, room: RoomType? = nil, on: Bool, tint: Color = .accentColor, id: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                if let room { RoomIcon(type: room, size: room == .kitchenLiving ? 17 : 19).frame(height: 24).foregroundStyle(on ? Color.white : tint) }
                if let icon { Image(systemName: icon).font(.system(size: 19)).frame(height: 24).foregroundStyle(on ? Color.white : tint) }
                Text(title).font(.system(size: icon == nil && room == nil ? 16 : 11, weight: .semibold)).multilineTextAlignment(.center)
                    .lineLimit(2).minimumScaleFactor(0.7).foregroundStyle(on ? Color.white : Color.primary)
            }
            .padding(.horizontal, 3)
            .frame(maxWidth: .infinity, minHeight: 66, maxHeight: 66)
            .background(on ? tint : TraceColors.tile, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: Чипы

    private enum ChipStyle { case plain, next, ok, done, off }

    private struct Chip: Identifiable {
        let id: UUID
        let value: String
        let caption: String
        let style: ChipStyle
        let action: () -> Void
    }

    private func chips(_ list: [Chip]) -> some View {
        let next = list.first { $0.style == .next }?.id
        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) { ForEach(list) { chip($0).id($0.id) } }
            }
            .onChange(of: next) { _, n in if let n { withAnimation { proxy.scrollTo(n, anchor: .center) } } }
            .onAppear { if let n = next { proxy.scrollTo(n, anchor: .center) } }
        }
        .frame(height: 66)
    }

    private func chip(_ c: Chip) -> some View {
        let color: Color = c.style == .plain ? .primary : c.style == .next ? .accentColor : c.style == .off ? TraceColors.warnText : TraceColors.okText
        let fill: Color = c.style == .plain ? TraceColors.tile : c.style == .next ? Color.accentColor.opacity(0.12) : c.style == .off ? Color.orange.opacity(0.16) : Color.green.opacity(0.14)
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return Button(action: c.action) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    if c.style == .ok { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)) }
                    Text(c.value).font(.system(size: 17, weight: .bold).monospacedDigit())
                }
                .foregroundStyle(color)
                Text(c.caption.isEmpty ? " " : c.caption).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    .foregroundStyle(c.style == .plain ? Color.secondary : color)
            }
            .padding(.horizontal, 11)
            .frame(minWidth: 74, minHeight: 66, maxHeight: 66, alignment: .leading)
            .background(fill, in: shape)
            .overlay(shape.strokeBorder(Color.accentColor, lineWidth: c.style == .next ? 1.5 : 0))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("trace.chip.\(c.value)")
    }

    private func shortName(_ s: String) -> String { s.replacingOccurrences(of: "Кухня-гостиная", with: "Кухня-гост.") }

    /// Чипы: готовые комнаты, потом цифры, которые ещё не обведены.
    private var roomChips: [Chip] {
        var out: [Chip] = []
        for r in model.rooms {
            let st = model.state(r), off = st == .off
            let parts = r.traced.zones.map { $0.map { TraceText.m2($0.planM2) }.joined(separator: " + ") }
            let caption = off && r.entry.planAccepted != true ? "нужно " + TraceText.plan(r.entry.planM2 ?? 0) : shortName(r.entry.name)
            out.append(Chip(id: r.id, value: parts ?? TraceText.m2(model.shown(r)), caption: caption, style: off ? .off : st == .ok ? .ok : .done) { model.edit(r.id) })
        }
        for (i, l) in model.undone.enumerated() {
            let caption = i > 0 ? "" : model.rooms.isEmpty ? "первая" : "следующая"
            out.append(Chip(id: l.id, value: TraceText.plan(l.value), caption: caption, style: i == 0 ? .next : .plain) { model.startRoom(l) })
        }
        return out
    }

    private var foundChips: [Chip] {
        var out: [Chip] = []
        for (i, p) in model.proposals.enumerated() {
            let v = model.planM2(p.labelIds) ?? model.areaM2(p.corners)
            let parts = p.twoZones ? model.values(p.labelIds).map(TraceText.m2).joined(separator: " + ") : nil
            out.append(Chip(id: p.labelIds.first ?? UUID(), value: parts ?? TraceText.m2(v), caption: shortName(p.name ?? p.type.shortTitle), style: .plain) {
                model.open(proposal: i, inOverview: true)
            })
        }
        for (i, l) in model.notFound.enumerated() {
            out.append(Chip(id: l.id, value: TraceText.plan(l.value), caption: "не нашли", style: i == 0 ? .next : .plain) { model.acceptFoundThen(l) })
        }
        return out
    }

    // MARK: Состояния карточки

    @ViewBuilder private var loadingCard: some View {
        row1("Читаю план…") { ProgressView() }
        row2("Ищу площади и стены", icon: "wand.and.stars", live: false)
        skeleton
        buttons("Обвести", "wand.and.stars", enabled: false) {}
    }

    @ViewBuilder private var askCard: some View {
        let v = model.askValues
        row1("Здесь \(TraceText.areasWord(v.count))") { EmptyView() }
        row2("Между \(TraceText.list(v.map(TraceText.plan))) нет стены. Как считать?", icon: "questionmark.circle", live: false)
        HStack(spacing: 8) {
            answer("Одно помещение", TraceText.plan(v.reduce(0, +)) + " м²", split: false, id: "ask.one") { model.answer(twoZones: false) }
            answer(v.count == 2 ? "Две зоны" : "Зоны", v.map(TraceText.plan).joined(separator: " + "), split: true, id: "ask.zones") { model.answer(twoZones: true) }
        }
        .frame(height: 124)
    }

    private func answer(_ title: String, _ sub: String, split: Bool, id: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 4).fill(Color.accentColor.opacity(0.22))
                    if split {
                        Rectangle().fill(Color.accentColor.opacity(0.3)).frame(width: 33)
                        Path { p in p.move(to: CGPoint(x: 33, y: 0)); p.addLine(to: CGPoint(x: 33, y: 40)) }
                            .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [5, 3]))
                    }
                    RoundedRectangle(cornerRadius: 4).strokeBorder(Color.accentColor, lineWidth: 2.5)
                }
                .frame(width: 66, height: 40)
                Text(title).font(.system(size: 16, weight: .bold)).foregroundStyle(Color.accentColor).lineLimit(1).minimumScaleFactor(0.8)
                Text(sub).font(.system(size: 13).monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    @ViewBuilder private var overviewCard: some View {
        let n = model.proposals.count, left = model.notFound
        let title = "Нашли \(n) " + TraceText.count(n, "помещение", "помещения", "помещений") + (left.isEmpty ? "" : " из \(n + left.count)")
        row1(title) { if model.foundAll && model.totalChecked { okMark } }
        if let l = left.first {
            row2("Не нашли \(TraceText.plan(l.value)). Нажмите на цифру", .warn)
        } else {
            row2("Что-то не так? Нажмите на комнату")
        }
        chips(foundChips)
        if let l = left.first {
            buttons("Обвести \(TraceText.plan(l.value)) м²", "wand.and.stars", left: Left(title: "По одной") { model.oneByOne() }) { model.acceptFoundThen(l) }
        } else {
            buttons("Всё верно", "checkmark", left: Left(title: "По одной") { model.oneByOne() }) { model.acceptAll() }
        }
    }

    @ViewBuilder private var listCard: some View {
        if model.labels.isEmpty { noDigitsCard } else if model.rooms.isEmpty { firstCard } else { nextCard }
    }

    /// Площадей на плане нет: касание внутри комнаты, рамка, в конце — длина одной стены.
    @ViewBuilder private var noDigitsCard: some View {
        if model.rooms.isEmpty {
            row1("Площадей на плане нет") { EmptyView() }
            row2("Нажмите внутрь любой комнаты")
            HStack(spacing: 6) {
                stepTile("1", "коснитесь")
                stepTile("2", "проверьте")
                stepTile("3", "длина стены")
                Spacer(minLength: 0)
            }
            buttons("Поставить рамку", "rectangle.dashed") { model.boxInCenter() }
        } else {
            row1("Комнаты: \(model.rooms.count)", model.needsLength ? nil : TraceText.m2(model.doneM2) + " м²") { if !model.needsLength { nextButton } }
            row2("Нажмите внутрь следующей комнаты")
            chips(roomChips)
            let box = Left(title: "Рамка", icon: "rectangle.dashed") { model.boxInCenter() }
            if model.needsLength {
                buttons("Длина стены", "ruler", left: box) { model.pickWall = true }
            } else {
                buttons("Двери и окна", "door.left.hand.open", left: box) { model.goDoors() }
            }
        }
    }

    private func stepTile(_ n: String, _ t: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(n).font(.system(size: 17, weight: .bold))
            Text(t).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 11)
        .frame(minHeight: 66, maxHeight: 66, alignment: .leading)
        .background(TraceColors.tile, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder private var firstCard: some View {
        let n = model.labels.filter(\.isRoom).count, small = model.smallPlan
        row1("Нашли \(n) " + TraceText.count(n, "площадь", "площади", "площадей")) {
            if let t = model.planTotal {
                Text("всего \(TraceText.m2(t)) м²").font(.system(size: 15).monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        if small { row2("План мелкий. Если есть PDF, будет точнее", .warn) } else { row2("Нажмите на цифру — обведём комнату") }
        chips(roomChips)
        if let l = model.nextLabel {
            let pdf = small ? onReplacePlan.map { f in Left(title: "Есть PDF", action: f) } : nil
            buttons("Обвести \(TraceText.plan(l.value)) м²", "wand.and.stars", left: pdf) { model.startRoom(l) }
        }
    }

    @ViewBuilder private var nextCard: some View {
        row1("Комнаты \(model.rooms.count) из \(model.roomsTotal)", model.planTotal.map { "\(TraceText.m2(model.doneM2)) из \(TraceText.m2($0)) м²" }) { nextButton }
        row2("Нажмите на цифру — обведём комнату")
        chips(roomChips)
        if let l = model.nextLabel {
            buttons("Обвести \(TraceText.plan(l.value)) м²", "wand.and.stars", left: reopen) { model.startRoom(l) }
        }
    }

    /// «Вернуть» — снова открыть последнюю комнату, готовое не стирается.
    private var reopen: Left {
        Left(title: "Вернуть", icon: "arrow.uturn.backward") { if let r = model.lastRoom ?? model.rooms.last?.id { model.edit(r) } }
    }

    private var nextButton: some View {
        Button { if model.undone.isEmpty { model.goDoors() } else { askSkip = true } } label: {
            HStack(spacing: 2) { Text("Дальше"); Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)) }
                .font(.system(size: 15, weight: .semibold))
                .frame(height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityIdentifier("trace.next")
        .frame(height: 28)
    }

    @ViewBuilder private var searchingCard: some View {
        row1(model.searchLabel.map { TraceText.plan($0) + " м²" } ?? "Комната", dot: .accentColor) { ProgressView() }
        row2("Ищу стены…", icon: "wand.and.stars", live: false)
        skeleton
        buttons("Комната готова", "checkmark", left: Left(title: "Стоп") { model.stopSearch() }, enabled: false) {}
    }

    @ViewBuilder private var roomCard: some View {
        if let d = model.draft {
            if let path = d.path { cornersCard(d, path.count) } else { draftCard(d) }
        }
    }

    private var undo: Left { Left(title: "Отменить", icon: "arrow.uturn.backward") { model.undoDraft() } }

    @ViewBuilder private func cornersCard(_ d: DevPlanTraceModel.Draft, _ n: Int) -> some View {
        let closes = model.cross?.closes == true, snapped = model.cross?.snapped == true
        row1("По углам", "\(n) " + TraceText.count(n, "угол", "угла", "углов"), dot: .accentColor) { roomMenu }
        row2(closes ? "Крестик у первого угла" : snapped ? "Крестик на углу стены" : "Двигайте план под крестиком", snapped ? .ok : .info, icon: "hand.draw")
        methods(d)
        buttons(closes ? "Замкнуть" : "Поставить угол", closes ? "checkmark" : "plus", left: undo) { model.putCorner() }
    }

    @ViewBuilder private func draftCard(_ d: DevPlanTraceModel.Draft) -> some View {
        let calc = model.areaM2(d.shape.corners), plan = model.draftPlan
        let fits = plan.map { DevPlanAnalysis.fits(calc, $0) } ?? true
        let close = plan.map { DevPlanAnalysis.matches(calc, $0, summer: d.type.summerFactor != nil) } ?? true
        let summer = d.type.summerFactor != nil
        let sub = fits ? TraceText.m2(plan ?? calc) + " м²" : "\(TraceText.m2(calc)) м² · на плане \(TraceText.plan(plan ?? 0))"
        row1(d.name ?? d.type.shortTitle, model.needsScale ? nil : sub, dot: .accentColor, ok: fits && plan != nil && model.othersDone && !model.boxUntouched && !d.approx) { roomMenu }
        if model.activeSnapped {
            row2("Стена на месте — отпускайте", .ok, live: false)
        } else if model.boxUntouched {
            row2("Подтяните рамку к стенам", icon: "hand.draw")
        } else if !close, let p = plan {
            row2(calc > p ? "На \(TraceText.m2(calc - p)) больше. Есть выступ? Нажмите на стену" : "Не хватает \(TraceText.m2(p - calc)). Потяните стену", .warn)
        } else if d.approx {
            row2("Границы примерные, проверьте стены", .warn)
        } else if summer, !fits, let p = plan {
            row2("В итог пойдёт \(TraceText.plan(p)) с плана", .warn)
        } else {
            row2("Стена не на месте? Потяните её", icon: "hand.draw")
        }
        if showMethods { methods(d) } else { types(d) }
        buttons("Комната готова", "checkmark", left: undo) { showMethods = false; model.finishRoom() }
    }

    /// «•••» комнаты: не больше четырёх пунктов.
    private var roomMenu: some View {
        Menu {
            Button { showMethods.toggle() } label: { Label("Способ: рамка или по углам", systemImage: "wand.and.stars") }
            if model.draftValues.count > 1 {
                let two = model.draft?.zones != nil
                Button { model.setZones(!two) } label: { Label(two ? "Одно помещение" : "Две зоны", systemImage: two ? "rectangle" : "rectangle.split.2x1") }
            }
            Button(role: .destructive) { askDelete = true } label: { Label("Удалить комнату", systemImage: "trash") }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 14, weight: .bold)).foregroundStyle(Color.accentColor)
                .frame(width: 32, height: 32).background(TraceColors.tile, in: Circle())
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .frame(width: 34, height: 28)
        .accessibilityLabel("Комната: ещё")
        .accessibilityIdentifier("trace.roomMenu")
    }

    private func types(_ d: DevPlanTraceModel.Draft) -> some View {
        HStack(spacing: 6) {
            ForEach(model.typeTiles) { t in
                tile(t == d.type ? d.name ?? t.shortTitle : t.shortTitle, room: t, on: t == d.type, id: "trace.type.\(t.rawValue)") { model.setType(t) }
            }
            tile("Ещё", icon: "ellipsis", on: false, id: "trace.type.more") { showTypes = true }
        }
        .frame(height: 66)
    }

    private func methods(_ d: DevPlanTraceModel.Draft) -> some View {
        HStack(spacing: 6) {
            tile("Найти самим", icon: "wand.and.stars", on: d.method == .auto, id: "trace.method.auto") { model.setMethod(.auto) }
            tile("Рамка", icon: "rectangle.dashed", on: d.method == .box, id: "trace.method.box") { model.setMethod(.box) }
            tile("По углам", icon: "point.topleft.down.to.point.bottomright.curvepath", on: d.method == .points, id: "trace.method.points") { model.setMethod(.points) }
        }
        .frame(height: 66)
    }

    @ViewBuilder private func mismatchCard(_ id: UUID) -> some View {
        if let r = model.rooms.first(where: { $0.id == id }) {
            let calc = model.areaM2(r.traced.corners), plan = r.entry.planM2 ?? 0
            let diff = calc < plan ? "не хватает \(TraceText.m2(plan - calc))" : "лишние \(TraceText.m2(calc - plan))"
            row1("\(r.entry.name) не сходится", dot: .orange) { EmptyView() }
            row2("Обвели \(TraceText.m2(calc)) м², на плане \(TraceText.plan(plan)) — \(diff)", .warn, live: false)
            chips(roomChips)
            buttons("Поправить стены", "pencil", left: Left(title: "Оставить") { model.acceptMismatch() }) { model.edit(id) }
        }
    }

    @ViewBuilder private var lengthCard: some View {
        row1(model.pickWall ? "Длина стены" : "Площади не сходятся", dot: .orange) { EmptyView() }
        if model.pickWall {
            row2("Нажмите на стену, длину которой знаете")
        } else if let w = model.narrowDoor {
            row2("Дверь вышла \(Int((w / 10).rounded())) см — комната больше?", .warn)
        } else {
            row2("Нужна точная длина одной стены", .warn)
        }
        chips(roomChips)
        buttons("Длина стены", "ruler", left: Left(title: model.pickWall ? "Отмена" : "Оставить") {
            if model.pickWall { model.pickWall = false } else { model.dismissAllOff() }
        }, enabled: !model.pickWall) { model.pickWall = true }
    }

    @ViewBuilder private var doneCard: some View {
        let off = model.rooms.filter { model.state($0) == .off }, total = model.doneM2
        let same = model.totalChecked && off.isEmpty && abs(total - (model.planTotal ?? 0)) < 0.06
        row1("Все комнаты готовы") { if same { okMark } }
        if same {
            let bare = model.totalKind == .rooms ? " без балкона" : ""
            row2("\(TraceText.m2(total)) м²\(bare) — как на плане застройщика", .ok)
        } else if let r = off.first {
            row2("Проверьте: \(TraceText.lower(r.entry.name)) — \(TraceText.m2(model.areaM2(r.traced.corners))), на плане \(TraceText.plan(r.entry.planM2 ?? 0))", .warn)
        } else {
            row2("\(TraceText.m2(total)) м². Что-то не так? Нажмите на комнату")
        }
        chips(roomChips)
        buttons("Двери и окна", "door.left.hand.open", left: reopen) { model.goDoors() }
    }

    // MARK: Двери и высота

    @ViewBuilder private var doorsCard: some View {
        let sel = model.selected, o = sel.flatMap { model.opening($0) }
        if let s = sel, let o {
            row1(model.title(o), TraceText.length(model.mmWidth(o), model.units)) { deleteButton(s) }
            if model.activeSnapped {
                row2("Край на месте — отпускайте", .ok, live: false)
            } else if o.kind == "door" {
                row2("Открывается не туда? Нажмите на дверь")
            } else {
                row2("Ширина не та? Потяните кружок", icon: "hand.draw")
            }
        } else {
            let n = model.openingCounts, none = model.roomsWithoutDoor
            row1("Двери и окна", "\(n.doors) " + TraceText.count(n.doors, "дверь", "двери", "дверей") + " · \(n.windows) " + TraceText.count(n.windows, "окно", "окна", "окон")) { EmptyView() }
            if !none.isEmpty {
                row2("Без входа: \(TraceText.list(none.map { TraceText.lower($0.entry.name) })). Поставьте дверь", .warn)
            } else if let t = model.foundText, !model.canUndoDoors {
                row2(t, .ok)
            } else {
                row2("Во все комнаты есть вход", .ok)
            }
        }
        HStack(spacing: 6) {
            ForEach(DevPlanTraceModel.Tool.allCases, id: \.self) { t in
                let on = o.map { $0.kind == t.rawValue } ?? (model.tool == t)
                tile(t.title, icon: t.icon, on: on, tint: TraceColors.opening(t.rawValue), id: "trace.tool.\(t.rawValue)") {
                    if let s = sel { model.setKind(s, t) } else { model.tool = t }
                }
            }
        }
        .frame(height: 66)
        buttons("Высота", "arrow.up.and.down", left: Left(title: "Отменить", icon: "arrow.uturn.backward", on: model.canUndoDoors) { model.undoDoors() }) { model.goHeight() }
    }

    private func deleteButton(_ s: DevPlanTraceModel.Selection) -> some View {
        Button { model.deleteOpening(s) } label: {
            Image(systemName: "trash").font(.system(size: 14, weight: .semibold)).foregroundStyle(.red)
                .frame(width: 32, height: 32).background(TraceColors.tile, in: Circle())
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .frame(width: 34, height: 28)
        .accessibilityLabel("Удалить")
        .accessibilityIdentifier("trace.deleteOpening")
    }

    @ViewBuilder private var heightCard: some View {
        let h = model.project?.devPlan?.ceiling ?? 2.7, auto = model.project?.devPlan?.ceilingIsDefault ?? true
        let presets = [2.6, 2.7, 2.8, 3.0], own = !presets.contains { abs($0 - h) < 0.005 }
        row1("Высота потолков", TraceText.plan(h) + " м") { EmptyView() }
        if auto {
            row2("Не знаете? Оставьте 2,70, в файлах отметим", icon: "info.circle", live: false)
        } else {
            row2("Сохранили \(TraceText.plan(h)) м", .ok, live: false)
        }
        HStack(spacing: 6) {
            ForEach(presets, id: \.self) { v in
                tile(TraceText.plan(v), on: abs(v - h) < 0.005, id: "ceiling.preset.\(Int((v * 100).rounded()))") { model.setCeiling(v) }
            }
            tile(own ? TraceText.plan(h) : "Другая", on: own, id: "ceiling.other") { ceilingText = ""; askCeiling = true }
        }
        .frame(height: 66)
        buttons("Построить план и 3D", "cube") { model.finishHeight(); onClose() }
    }

    // MARK: «Что это за помещение?»

    private var typesSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Что это за помещение?").font(.system(size: 20, weight: .bold))
                Spacer()
                Button { showTypes = false } label: {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).frame(width: 32, height: 32)
                        .background(TraceColors.tile, in: Circle()).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Закрыть")
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                ForEach(RoomType.menu) { t in
                    tile(t.title, room: t, on: model.draft?.type == t, id: "types.\(t.rawValue)") { pick(t) }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .presentationDetents([.height(420), .large])
        .presentationDragIndicator(.visible)
    }

    private func pick(_ t: RoomType) {
        showTypes = false
        guard t == .other else { return model.setType(t) }
        nameText = model.draft?.name ?? ""
        // лист ещё закрывается — вопрос после него
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 450_000_000)
            askName = true
        }
    }
}

// MARK: - Вопросы и поля поверх экрана

private struct TraceInputs: ViewModifier {
    @ObservedObject var model: DevPlanTraceModel
    @Binding var askName: Bool
    @Binding var nameText: String
    @Binding var lengthText: String
    @Binding var askCeiling: Bool
    @Binding var ceilingText: String

    private var askLength: Binding<Bool> {
        Binding(get: { model.lengthWall != nil }, set: { if !$0 { model.lengthWall = nil } })
    }

    func body(content: Content) -> some View {
        content
            .alert("Своё название", isPresented: $askName) {
                TextField("Например, терраса", text: $nameText)
                Button("Готово") { model.rename(nameText) }
                Button("Отмена", role: .cancel) {}
            }
            .alert("Сколько здесь по документам?", isPresented: askLength) {
                TextField(model.units == .mm ? "Например, 3640" : "Например, 364", text: $lengthText).keyboardType(.decimalPad)
                Button("Готово") { model.applyLength(lengthText); lengthText = "" }
                Button("Отмена", role: .cancel) { lengthText = "" }
            } message: {
                Text("Длина этой стены, \(model.units.short)")
            }
            .alert("Высота потолков, м", isPresented: $askCeiling) {
                TextField("2,75", text: $ceilingText).keyboardType(.decimalPad)
                Button("Готово") { if let v = Double(ceilingText.replacingOccurrences(of: ",", with: ".")) { model.setCeiling(v) } }
                Button("Отмена", role: .cancel) {}
            }
    }
}

private struct TraceQuestions: ViewModifier {
    @ObservedObject var model: DevPlanTraceModel
    @Binding var askSkip: Bool
    @Binding var askReset: Bool
    @Binding var askCrop: Bool
    @Binding var askDelete: Bool
    let onCrop: () -> Void

    private var skipTitle: String { "Не обведено: " + TraceText.list(model.undone.map { TraceText.plan($0.value) }) }

    func body(content: Content) -> some View {
        content
            .confirmationDialog(skipTitle, isPresented: $askSkip, titleVisibility: .visible) {
                if let l = model.nextLabel { Button("Обвести \(TraceText.plan(l.value)) м²") { model.startRoom(l) } }
                Button("Пропустить") { model.goDoors() }
                Button("Отмена", role: .cancel) {}
            }
            .confirmationDialog("Удалить всю обводку?", isPresented: $askReset, titleVisibility: .visible) {
                Button("Начать заново", role: .destructive) { model.resetAll() }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("Комнаты, двери и окна на этом плане удалятся.")
            }
            .confirmationDialog("Обводку придётся сделать заново", isPresented: $askCrop, titleVisibility: .visible) {
                Button("Обрезать заново", role: .destructive) { model.resetAll(); onCrop() }
                Button("Отмена", role: .cancel) {}
            }
            .confirmationDialog("Удалить комнату?", isPresented: $askDelete, titleVisibility: .visible) {
                Button("Удалить", role: .destructive) { model.deleteRoom() }
                Button("Отмена", role: .cancel) {}
            }
    }
}
