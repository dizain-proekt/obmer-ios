import SwiftUI

// MARK: - Старт: три режима, комнаты, название, советы (макет 0.7.4 «три режима» §2–3)

enum Route: Hashable {
    case object(UUID)
    /// Сколько комнат: «Вторичка» и «Новостройка».
    case setup(ObjectKind)
    /// Откуда план: «Строится».
    case source
    /// «Перед съёмкой» — один раз на объект.
    case tips(UUID)
}

/// Переходы старта. Объект сам открывает камеру или обрезку, когда экран уже на месте.
@MainActor
final class Router: ObservableObject {
    struct Camera: Equatable { let project: UUID; let room: UUID? }
    struct NewPlan: Identifiable { let id = UUID(); let project: UUID }

    @Published var path: [Route] = []
    @Published var camera: Camera?
    /// План только что выбран — обрезка поверх всего: ни списка, ни пустого объекта между ними (тест Т8-А п. 46).
    @Published var newPlan: NewPlan?
    /// «Есть PDF» на экране обводки: объект спросит про замену, когда обводка закроется.
    @Published var replacePlan: UUID?
    /// Обводка закрылась — объекту пора пересчитать план.
    @Published var flowClosed = 0
    var flowShown = false
    var wantsReplace = false

    /// Обрезка с проверкой: показ мог совпасть с закрытием галереи и пропасть — пробуем ещё раз.
    func openCrop(_ id: UUID) async {
        for _ in 0..<4 {
            flowShown = false
            newPlan = NewPlan(project: id)
            try? await Task.sleep(nanoseconds: 900_000_000)
            if flowShown { break }
            newPlan = nil
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
        // под обрезкой уже ждёт объект
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) { path = [.object(id)] }
    }
}

extension ObjectKind {
    var picture: String {
        switch self {
        case .secondary: return "ModeSecondary"
        case .newBuilding: return "ModeNewBuilding"
        case .underConstruction: return "ModeUnderConstruction"
        }
    }
    /// Пояснение на большой карточке.
    var about: String {
        switch self {
        case .secondary: return "Есть ремонт и мебель"
        case .newBuilding: return "Дом сдан, голые стены"
        case .underConstruction: return "Есть только план застройщика"
        }
    }
    /// Подпись на плитке.
    var caption: String {
        switch self {
        case .secondary: return "с мебелью"
        case .newBuilding: return "голые стены"
        case .underConstruction: return "по плану"
        }
    }
    var route: Route { self == .underConstruction ? .source : .setup(self) }
}

// MARK: Первый запуск

/// «Какая квартира?» — три карточки и больше ничего.
struct FirstStartView: View {
    let onPick: (ObjectKind) -> Void

    var body: some View {
        GeometryReader { geo in
            let small = geo.size.height < 700
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Какая квартира?").font(.largeTitle.weight(.heavy))
                        .lineLimit(1).minimumScaleFactor(0.6)
                        .accessibilityAddTraits(.isHeader)
                    Text("Выберите — дальше подскажем по шагам").font(.subheadline).foregroundStyle(.secondary)
                        .padding(.top, 4)
                    VStack(spacing: 12) {
                        ForEach(ObjectKind.allCases) { k in card(k, small) }
                    }
                    .padding(.top, small ? 14 : 18)
                    Text("Работает без интернета").font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, small ? 12 : 22)
                }
                .padding(.horizontal, 16)
                .padding(.top, small ? 12 : 20)
                .padding(.bottom, 8)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func card(_ k: ObjectKind, _ small: Bool) -> some View {
        Button { onPick(k) } label: {
            HStack(spacing: 14) {
                Image(k.picture).resizable().scaledToFit()
                    .frame(width: small ? 110 : 152, height: small ? 101 : 140)
                VStack(alignment: .leading, spacing: 4) {
                    Text(k.shortTitle).font(.title3.weight(.bold)).foregroundStyle(.primary)
                        .lineLimit(1).minimumScaleFactor(0.7)
                    Text(k.about).font(.subheadline).foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading).lineLimit(3).minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.leading, 12).padding(.trailing, 14)
            .padding(.vertical, 8)
            .frame(minHeight: small ? 128 : 170)
            .card(radius: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(k.shortTitle). \(k.about)")
        .accessibilityIdentifier("start.\(k.rawValue)")
    }
}

/// Те же три режима плитками — когда объекты уже есть.
struct ModeTiles: View {
    let onPick: (ObjectKind) -> Void

    var body: some View {
        HStack(spacing: 10) {
            ForEach(ObjectKind.allCases) { k in
                Button { onPick(k) } label: {
                    VStack(spacing: 2) {
                        Image(k.picture).resizable().scaledToFit().frame(height: 80)
                        Text(k.shortTitle).font(.system(size: 14, weight: .bold)).foregroundStyle(.primary)
                            .lineLimit(1).minimumScaleFactor(0.8)
                        Text(k.caption).font(.system(size: 12)).foregroundStyle(.secondary)
                            .lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .padding(.horizontal, 6).padding(.vertical, 10)
                    .frame(maxWidth: .infinity)
                    .card(radius: 18)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Новый объект: \(k.shortTitle), \(k.caption)")
                .accessibilityIdentifier("start.\(k.rawValue)")
            }
        }
    }
}

// MARK: Сколько комнат

struct RoomPick: Identifiable, Equatable {
    let id = UUID()
    let type: RoomType
    var name: String?
}

enum RoomPreset: String, CaseIterable, Identifiable {
    case studio, one, two, three
    var id: String { rawValue }
    var title: String {
        switch self {
        case .studio: return "Студия"
        case .one: return "1-комнатная"
        case .two: return "2-комнатная"
        case .three: return "3-комнатная"
        }
    }
    var rooms: [RoomType] {
        switch self {
        case .studio: return [.kitchenLiving, .combinedBath, .hallway]
        case .one: return [.living, .kitchen, .combinedBath, .hallway]
        case .two: return [.living, .bedroom, .kitchen, .combinedBath, .hallway]
        case .three: return [.living, .bedroom, .kids, .kitchen, .bathroom, .toilet, .hallway]
        }
    }
}

/// «Вторичка» и «Новостройка»: сколько комнат. Объект появляется по «Начать съёмку», не раньше.
struct SetupView: View {
    let kind: ObjectKind
    @EnvironmentObject private var store: ProjectStore
    @EnvironmentObject private var router: Router
    @AppStorage("hideChecklist") private var hideChecklist = false

    @State private var title = ProjectStore.dateTitle()
    @State private var client = ""
    @State private var preset: RoomPreset?
    @State private var own = false
    @State private var rooms: [RoomPick] = []
    @State private var screed: Bool?
    @State private var showTypes = false
    @State private var showName = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                NameRow(title: title) { showName = true }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(RoomPreset.allCases) { p in presetCard(p) }
                }
                ownCard
                if preset != nil || own { roomsBlock }
                if kind == .newBuilding { screedBlock }
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 16)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .navigationTitle(kind.shortTitle)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            Button(action: create) { Label("Начать съёмку", systemImage: "camera.viewfinder") }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(rooms.isEmpty)
                .accessibilityIdentifier("setup.start")
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(.bar)
        }
        .sheet(isPresented: $showTypes) { RoomTypesSheet(rooms: $rooms) }
        .sheet(isPresented: $showName) {
            NameView(title: title, client: client) { t, c in
                title = t.isEmpty ? ProjectStore.dateTitle() : t
                client = c
            }
        }
    }

    private func presetCard(_ p: RoomPreset) -> some View {
        let on = preset == p
        return Button {
            preset = p
            own = false
            rooms = p.rooms.map { RoomPick(type: $0) }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                PresetPlan(preset: p).frame(height: 58).frame(maxWidth: .infinity)
                Text(p.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            .padding(12)
            .card(radius: 16)
            .choice(on, radius: 16)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(p.title)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("setup.\(p.rawValue)")
    }

    private var ownCard: some View {
        Button {
            if !own { rooms = [] }
            preset = nil
            own = true
            showTypes = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "plus").font(.system(size: 18, weight: .semibold)).foregroundStyle(Color.accentColor)
                    .frame(width: 40, height: 40)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Своя").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Text("Соберу помещения сам").font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .card(radius: 16)
            .choice(own, radius: 16)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("setup.own")
    }

    private var roomsBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Помещения").font(.footnote.weight(.semibold)).foregroundStyle(.secondary).padding(.leading, 4)
            FlowLayout(spacing: 8) {
                ForEach(rooms) { r in chip(r) }
                Button { showTypes = true } label: {
                    Label("Ещё", systemImage: "plus").font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14).frame(height: 40)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                }
                .accessibilityIdentifier("setup.more")
            }
        }
        .padding(.top, 4)
    }

    private func chip(_ r: RoomPick) -> some View {
        // вторая спальня — сразу «Спальня 2», как потом в объекте
        let same = rooms.filter { ($0.name ?? $0.type.title) == (r.name ?? r.type.title) }.firstIndex { $0.id == r.id } ?? 0
        let name = (r.name ?? r.type.title) + (same > 0 ? " \(same + 1)" : "")
        return HStack(spacing: 6) {
            RoomIcon(type: r.type, size: r.type == .kitchenLiving ? 13 : 14).foregroundStyle(Color.accentColor)
            Text(name).font(.subheadline.weight(.medium)).lineLimit(1)
            Button { rooms.removeAll { $0.id == r.id } } label: {
                Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary)
                    .frame(width: 36, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Убрать: \(name)")
        }
        .padding(.leading, 12)
        .frame(height: 40)
        .background(Color(.secondarySystemGroupedBackground), in: Capsule())
    }

    /// Без стяжки высота потолка потом станет меньше — это попадёт в PDF.
    private var screedBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Стяжка на полу").font(.footnote.weight(.semibold)).foregroundStyle(.secondary).padding(.leading, 4)
            HStack(spacing: 4) {
                screedButton("Уже есть", true)
                screedButton("Ещё нет", false)
            }
            .padding(3)
            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        }
        .padding(.top, 4)
    }

    private func screedButton(_ t: String, _ v: Bool) -> some View {
        let on = screed == v
        return Button { screed = on ? nil : v } label: {
            Text(t).font(.subheadline.weight(.semibold)).foregroundStyle(on ? Color.accentColor : Color.primary)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(on ? Color(.secondarySystemGroupedBackground) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier(v ? "screed.yes" : "screed.no")
    }

    private func create() {
        let p = store.create(title: title, client: client, kind: kind, rooms: rooms.map(\.type), names: rooms.map(\.name), screed: screed)
        if hideChecklist {
            router.camera = Router.Camera(project: p.id, room: p.scanOrder.first?.id)
            router.path = [.object(p.id)]
        } else {
            router.path = [.object(p.id), .tips(p.id)]
        }
    }
}

extension ScanProject {
    /// С чего начать: прихожая — от входа телефон проходит квартиру за один раз.
    var scanOrder: [RoomEntry] {
        let left = rooms.filter { $0.status == .notScanned }
        func hall(_ r: RoomEntry) -> Bool { r.type == .hallway || r.type == .corridor }
        return left.filter(hall) + left.filter { !hall($0) }
    }
}

private extension View {
    /// Выбрано: синяя рамка и галочка.
    func choice(_ on: Bool, radius: CGFloat) -> some View {
        overlay {
            if on { RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 2.5) }
        }
        .overlay(alignment: .topTrailing) {
            if on {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 22)).symbolRenderingMode(.palette)
                    .foregroundStyle(Color.white, Color.accentColor).padding(8)
            }
        }
        .contentShape(Rectangle())
    }
}

/// Строка-название с карандашом. Клавиатура сама не открывается.
struct NameRow: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title).font(.body.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
                Spacer(minLength: 8)
                Image(systemName: "pencil").font(.body.weight(.semibold)).foregroundStyle(Color.accentColor)
            }
            .padding(.horizontal, 14).frame(minHeight: 48)
            .card(radius: 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Название: \(title)")
        .accessibilityHint("Нажмите, чтобы изменить")
        .accessibilityIdentifier("name.row")
    }
}

/// Отдельный экран названия: поля вверху, клавиатура их не закрывает.
struct NameView: View {
    @State private var title: String
    @State private var client: String
    private let onDone: (String, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: Bool

    init(title: String, client: String, onDone: @escaping (String, String) -> Void) {
        _title = State(initialValue: title)
        _client = State(initialValue: client)
        self.onDone = onDone
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(spacing: 0) {
                        TextField("Название или адрес", text: $title)
                            .focused($focus).padding(14)
                            .submitLabel(.done).onSubmit(done)
                            .accessibilityIdentifier("name.title")
                        Divider().padding(.horizontal, 14)
                        TextField("Заказчик, если нужен", text: $client)
                            .padding(14)
                            .submitLabel(.done).onSubmit(done)
                            .accessibilityIdentifier("name.client")
                    }
                    .card(radius: 18)
                    Text("По названию найдёте объект в списке и в файлах.")
                        .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 6)
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("Название")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово", action: done).accessibilityIdentifier("name.done")
                }
            }
        }
        .task {
            // лист должен доехать — иначе клавиатура открывается рывком
            try? await Task.sleep(nanoseconds: 450_000_000)
            focus = true
        }
    }

    private func done() {
        onDone(title.trimmingCharacters(in: .whitespacesAndNewlines), client.trimmingCharacters(in: .whitespacesAndNewlines))
        dismiss()
    }
}

/// «Что это за помещение?» — 16 типов; можно добавить несколько подряд.
struct RoomTypesSheet: View {
    @Binding var rooms: [RoomPick]
    @Environment(\.dismiss) private var dismiss
    @State private var askName = false
    @State private var name = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                RoomTypeGrid(count: { t in rooms.filter { $0.type == t }.count }) { t in
                    if t == .other { name = ""; askName = true } else { rooms.append(RoomPick(type: t)) }
                }
                .padding(16)
            }
            .navigationTitle("Что это за помещение?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }.accessibilityIdentifier("types.done")
                }
            }
            .alert("Своё название", isPresented: $askName) {
                TextField("Например, библиотека", text: $name)
                Button("Добавить") {
                    let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !n.isEmpty { rooms.append(RoomPick(type: .other, name: n)) }
                }
                Button("Отмена", role: .cancel) {}
            }
        }
        .presentationDetents([.height(450), .large])
        .presentationDragIndicator(.visible)
    }
}

/// Сетка 4×4 типов помещений.
struct RoomTypeGrid: View {
    var count: (RoomType) -> Int = { _ in 0 }
    let onPick: (RoomType) -> Void

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
            ForEach(RoomType.menu) { t in cell(t, count(t)) }
        }
    }

    private func cell(_ t: RoomType, _ n: Int) -> some View {
        Button { onPick(t) } label: {
            VStack(spacing: 5) {
                RoomIcon(type: t, size: t == .kitchenLiving ? 17 : 20).foregroundStyle(Color.accentColor).frame(height: 26)
                Text(t.title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.primary)
                    .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.75)
                    .frame(height: 28)
            }
            .padding(.horizontal, 3).padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(Color(.secondarySystemFill).opacity(0.55), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(alignment: .topTrailing) {
                if n > 0 {
                    Text("\(n)").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                        .frame(minWidth: 18, minHeight: 18).background(Color.accentColor, in: Capsule()).padding(4)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(t.title + (n > 0 ? ", выбрано \(n)" : ""))
        .accessibilityIdentifier("type.\(t.rawValue)")
    }
}

/// Мини-план шаблона: стены и две закрашенные комнаты, в долях рамки.
private struct PresetPlan: View {
    let preset: RoomPreset

    private struct Spec {
        let ratio: CGFloat
        let fill: [CGRect]
        /// x1, y1, x2, y2
        let lines: [[CGFloat]]
    }

    private var spec: Spec {
        switch preset {
        case .studio:
            return Spec(ratio: 1.3, fill: [CGRect(x: 0, y: 0.38, width: 1, height: 0.62), CGRect(x: 0.36, y: 0, width: 0.64, height: 0.39)],
                        lines: [[0.36, 0, 0.36, 0.38], [0, 0.38, 0.36, 0.38]])
        case .one:
            return Spec(ratio: 1.45, fill: [CGRect(x: 0, y: 0, width: 0.48, height: 1)],
                        lines: [[0.48, 0, 0.48, 0.55], [0.48, 0.75, 0.48, 1], [0.48, 0.45, 1, 0.45], [0, 0.58, 0.24, 0.58]])
        case .two:
            return Spec(ratio: 1.75, fill: [CGRect(x: 0, y: 0, width: 0.4, height: 0.5), CGRect(x: 0.4, y: 0.5, width: 0.6, height: 0.5)],
                        lines: [[0.4, 0, 0.4, 1], [0, 0.5, 0.2, 0.5], [0.4, 0.5, 1, 0.5], [0.7, 0, 0.7, 0.5]])
        case .three:
            return Spec(ratio: 2.05, fill: [CGRect(x: 0, y: 0, width: 0.3, height: 0.5), CGRect(x: 0.64, y: 0.5, width: 0.36, height: 0.5)],
                        lines: [[0.3, 0, 0.3, 1], [0, 0.5, 0.14, 0.5], [0.3, 0.5, 1, 0.5], [0.64, 0, 0.64, 1]])
        }
    }

    var body: some View {
        Canvas { ctx, size in
            let s = spec, h = size.height - 4, w = min(h * s.ratio, size.width - 4)
            let x0 = (size.width - w) / 2, y0: CGFloat = 2
            for f in s.fill {
                ctx.fill(Path(CGRect(x: x0 + f.minX * w, y: y0 + f.minY * h, width: f.width * w, height: f.height * h)),
                         with: .color(Color.accentColor.opacity(0.22)))
            }
            var p = Path(roundedRect: CGRect(x: x0, y: y0, width: w, height: h), cornerRadius: 2)
            for l in s.lines {
                p.move(to: CGPoint(x: x0 + l[0] * w, y: y0 + l[1] * h))
                p.addLine(to: CGPoint(x: x0 + l[2] * w, y: y0 + l[3] * h))
            }
            ctx.stroke(p, with: .color(Color.primary.opacity(0.85)), style: StrokeStyle(lineWidth: 3, lineCap: .round))
        }
        .accessibilityHidden(true)
    }
}

// MARK: Откуда план

/// «Строится»: план — полный экран, без названия и шаблонов. Объект появляется, когда файл выбран.
struct PlanSourceView: View {
    @EnvironmentObject private var store: ProjectStore
    @EnvironmentObject private var router: Router
    @State private var created: UUID?
    @State private var opening = false

    var body: some View {
        GeometryReader { geo in
            let small = geo.size.height < 620
            ScrollView {
                VStack(spacing: 0) {
                    Image(ObjectKind.underConstruction.picture).resizable().scaledToFit()
                        .frame(height: small ? 120 : 190)
                        .padding(.top, small ? 4 : 20)
                        .accessibilityHidden(true)
                    Text("Нужен план застройщика").font(.title2.weight(.heavy))
                        .multilineTextAlignment(.center).minimumScaleFactor(0.8)
                        .padding(.top, 10)
                        .accessibilityAddTraits(.isHeader)
                    Text("Найдём комнаты и построим 3D").font(.subheadline).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.top, 4)
                    DevPlanSourceList(resolveProject: makeProject) { id in
                        opening = true
                        Task {
                            await router.openCrop(id)
                            opening = false
                        }
                    }
                    .padding(.top, 18)
                }
                .padding(.horizontal, 16).padding(.bottom, 16)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .overlay { if opening { OpeningPlan() } }
        .navigationTitle(ObjectKind.underConstruction.shortTitle)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func makeProject() -> UUID? {
        if let created { return created }
        let p = store.create(title: "", client: "", kind: .underConstruction, rooms: [])
        created = p.id
        return p.id
    }
}

struct OpeningPlan: View {
    var text = "Открываю план…"
    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text(text).font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
    }
}

// MARK: Перед съёмкой

/// Советы своего режима и с какой комнаты начать. Показываем один раз на объект.
struct ScanTipsView: View {
    let projectId: UUID
    @EnvironmentObject private var store: ProjectStore
    @EnvironmentObject private var router: Router
    @State private var picked: UUID?

    struct Tip {
        let icon: String
        let title: String
        var text: String?
    }

    static func tips(_ k: ObjectKind) -> [Tip] {
        k == .newBuilding ? [
            Tip(icon: "sun.max", title: "Снимайте днём", text: "Лампочек может не быть"),
            Tip(icon: "figure.walk", title: "Ведите медленнее", text: "Голым стенам нужно больше времени"),
            Tip(icon: "drop", title: "Отметьте трубы и выводы", text: "Потом их закроет отделка"),
            Tip(icon: "square.grid.2x2", title: "Найдите щиток и вентканал"),
        ] : [
            Tip(icon: "square.stack.3d.up", title: "Отодвиньте шторы", text: "Иначе окно не распознается"),
            Tip(icon: "door.left.hand.open", title: "Откройте двери", text: "Чтобы пройти квартиру за один раз"),
            Tip(icon: "oval.portrait", title: "Прикройте большие зеркала", text: "Камера видит в них ещё одну комнату"),
            Tip(icon: "lightbulb", title: "Включите весь свет"),
        ]
    }

    var body: some View {
        let p = store.projects.first { $0.id == projectId }
        let kind = p?.kind ?? .secondary
        let order = p?.scanOrder ?? []
        let first = picked ?? order.first?.id
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Перед съёмкой").font(.title2.weight(.heavy)).accessibilityAddTraits(.isHeader)
                tipsCard(Self.tips(kind))
                Text("С чего начнём").font(.title3.weight(.heavy)).padding(.top, 4).accessibilityAddTraits(.isHeader)
                roomsCard(order, first)
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .navigationTitle(kind.shortTitle)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            Button {
                store.update(projectId) { $0.tipsSeen = true }
                router.camera = Router.Camera(project: projectId, room: first)
                router.path = [.object(projectId)]
            } label: { Label("Снять первую комнату", systemImage: "camera.viewfinder") }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(first == nil)
                .accessibilityIdentifier("tips.start")
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(.bar)
        }
    }

    private func tipsCard(_ tips: [Tip]) -> some View {
        VStack(spacing: 0) {
            ForEach(tips.indices, id: \.self) { i in
                if i > 0 { Divider().padding(.leading, 62) }
                HStack(spacing: 12) {
                    Image(systemName: tips[i].icon).font(.system(size: 17, weight: .medium)).foregroundStyle(Color.accentColor)
                        .frame(width: 36, height: 36)
                        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tips[i].title).font(.subheadline.weight(.semibold))
                        if let t = tips[i].text { Text(t).font(.footnote).foregroundStyle(.secondary) }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14).padding(.vertical, 9)
                .accessibilityElement(children: .combine)
            }
        }
        .card(radius: 18)
    }

    private func roomsCard(_ order: [RoomEntry], _ first: UUID?) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(order.enumerated()), id: \.element.id) { i, r in
                if i > 0 { Divider().padding(.leading, 62) }
                Button { picked = r.id } label: {
                    HStack(spacing: 12) {
                        RoomBadge(type: r.type, on: r.id == first)
                        Text(r.name).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                        Spacer(minLength: 0)
                        if r.id == first {
                            Image(systemName: "checkmark").font(.subheadline.weight(.bold)).foregroundStyle(Color.accentColor)
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .frame(minHeight: 50)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(r.id == first ? .isSelected : [])
            }
        }
        .card(radius: 18)
    }
}
