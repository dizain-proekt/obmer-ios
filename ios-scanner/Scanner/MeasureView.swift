import SwiftUI

/// Экран «Замеры»: план квартиры, нажали на стену → вид стены изнутри и поля для рулетки.
/// Масштаб скана уточняется сам по первым длинным стенам — отдельного шага калибровки нет.
struct MeasureView: View {
    let projectId: UUID
    /// Открыть сразу стену с плохо распознанным объектом в этом помещении.
    var focusRoom: UUID? = nil
    /// Открыть сразу эту стену и выбрать на ней метку («Размеры рулеткой» из «Правки плана»).
    var focusWall: UUID? = nil
    var focusMark: UUID? = nil
    /// Режим единого экрана плана (переключатель сверху); nil — отдельный экран «Замеры».
    var mode: Binding<PlanMode>? = nil
    /// Шаг «Выводы» (новостройка): отмечаем трубы, щиток и вентиляцию на стенах.
    var marking = false
    @EnvironmentObject private var store: ProjectStore
    @Environment(\.dismiss) private var dismiss

    /// Планы по скану (загружаются один раз — файлы помещений читаются с диска).
    @State private var base: [PlanRoom] = []
    @State private var selection: WallRef?
    @State private var showGuide = false
    /// Шторка «Вопросы»: выбранную в ней стену открываем, когда шторка закроется.
    @State private var showIssues = false
    @State private var pendingRef: WallRef?

    private var project: ScanProject? { store.projects.first { $0.id == projectId } }
    private var measurements: [Measurement] { project?.measurements ?? [] }

    var body: some View {
        let adj = Adjust.apply(PlanMarks.attach(project?.marks, to: base), measurements)
        let issues = issueList(adj)
        let isUC = project?.isUnderConstruction == true
        NavigationStack {
            VStack(spacing: 0) {
                if let mode { PlanModeBar(mode: mode, isUnderConstruction: isUC) }
                ZoomablePlan(rooms: adj.rooms, selectedWall: selection?.wall,
                             measuredWalls: Set(measurements.filter { $0.kind == .wall }.compactMap(\.targetId)),
                             issueWalls: Set(issues.map(\.ref.wall)),
                             footnote: isUC ? "Размеры по плану застройщика, не обмер" : "Зелёные — рулеткой, красные — по скану",
                             rotatable: true,
                             onTapWall: { room, wall in selection = WallRef(room: room, wall: wall) })
                    .overlay(alignment: .top) { topBar(adj, issues: issues, isUC: isUC) }
            }
            .navigationTitle(mode == nil ? "Замеры" : "План")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showGuide = true } label: { Image(systemName: "questionmark.circle") }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } }
            }
            .alert("Сколько мерить", isPresented: $showGuide) {
                Button("Ок", role: .cancel) {}
            } message: {
                Text(project?.noFurniture == true
                     ? "Мерить всё не нужно. Чем больше замеров, тем точнее план.\n\n• Ничего не мерили: ±2–6 см (только скан).\n• 2 длинные стены в каждой комнате: ±1–2 см — хватает для дизайн-проекта.\n• Стена целиком (длина, проёмы, расстояния до углов): ±2–3 мм — нужно там, где будет кухня и шкафы.\n\nМерьте на высоте около 1 м, от угла до угла."
                     : "Мерить всё не нужно. Чем больше замеров, тем точнее план.\n\n• Ничего не мерили: ±2–6 см (только скан).\n• 2 длинные стены в каждой комнате: ±1–2 см — хватает для дизайн-проекта и расстановки мебели.\n• Стена целиком (длина, проёмы, расстояния до углов): ±2–3 мм — нужно там, где будет встроенная мебель, кухня, шкафы.\n\nМерьте на высоте около 1 м, выше плинтуса, от угла до угла.")
            }
        }
        .onAppear {
            guard base.isEmpty, let p = project else { return }
            base = store.planRooms(p).map(\.1)
            if let focusRoom, let r = base.first(where: { $0.id == focusRoom }) {
                if let focusWall, r.walls.contains(where: { $0.id == focusWall }) {
                    selection = WallRef(room: r.id, wall: focusWall, mark: focusMark)
                } else {
                    let wall = r.openings.first(where: \.lowConfidence)?.parent
                        ?? r.walls.first(where: \.lowConfidence)?.id
                    if let wall { selection = WallRef(room: r.id, wall: wall) }
                }
            }
        }
        .sheet(isPresented: $showIssues, onDismiss: {
            if let r = pendingRef { pendingRef = nil; selection = r }
        }) {
            issuesSheet(adj, issues: issues)
        }
        .sheet(item: $selection) { ref in
            if let p = project, let raw = base.first(where: { $0.id == ref.room }),
               let room = adj.rooms.first(where: { $0.id == ref.room }) {
                WallSheet(project: p, ref: ref, raw: raw, room: room, issues: adj.issues, scale: adj.scale)
                    .presentationDetents([.large])
            }
        }
    }

    // MARK: - Пилюля точности и бейдж вопросов поверх плана (вместо серой шапки)

    @ViewBuilder private func topBar(_ adj: Adjusted, issues: [IssueItem], isUC: Bool) -> some View {
        let measured = Set(measurements.filter { $0.kind == .wall }.compactMap(\.targetId)).count
        let total = adj.rooms.map(\.walls.count).reduce(0, +)
        HStack(alignment: .top, spacing: 8) {
            Group {
                if isUC {
                    Label("Нажмите на стену — поставьте метки розеток и труб", systemImage: "hand.tap")
                        .foregroundStyle(.primary)
                } else if marking {
                    Label("Нажмите на стену — отметьте трубы, щиток и вентканал", systemImage: "drop")
                        .foregroundStyle(.primary)
                } else if measured == 0 {
                    Label("Нажмите на стену — введите размер с рулетки", systemImage: "hand.tap")
                        .foregroundStyle(.primary)
                } else {
                    let acc = accuracyText(scaleWalls: adj.scaleWalls)
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        Text("Измерено \(measured)/\(total) стен").monospacedDigit()
                        Text("· \(acc.text)").foregroundStyle(acc.good ? Color.green : Color.secondary)
                    }
                }
            }
            .font(.caption.weight(.semibold))
            .lineLimit(2)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .glass(Capsule())
            .environment(\.colorScheme, .light)          // лежит на белом листе
            Spacer(minLength: 0)
            if !issues.isEmpty {
                Button { showIssues = true } label: {
                    Label(plural(issues.count, "вопрос", "вопроса", "вопросов"), systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(Color.orange, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
    }

    /// Шторка: точность словами и все замечания; нажали — открывается стена.
    private func issuesSheet(_ adj: Adjusted, issues: [IssueItem]) -> some View {
        let measured = Set(measurements.filter { $0.kind == .wall }.compactMap(\.targetId)).count
        return NavigationStack {
            List {
                Section {
                    ForEach(issues) { item in
                        Button {
                            pendingRef = item.ref
                            showIssues = false
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                                    Text(item.text).font(.footnote).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                            }
                        }
                    }
                } footer: {
                    if measured > 0 { Text(accuracy(adj, measured: measured)) }
                }
            }
            .navigationTitle("Вопросы")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { showIssues = false } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func accuracy(_ adj: Adjusted, measured: Int) -> String {
        if adj.scaleWalls >= 2 {
            return "Точность: измеренные стены ±2 мм, остальные ±1 см (масштаб скана уточнён по \(adj.scaleWalls) стенам)."
        } else if adj.scaleWalls == 1 {
            return "Точность: измеренные стены ±2 мм, остальные ±1–2 см. Ещё одна длинная стена — и будет ±1 см."
        }
        return "Точность: измеренные стены ±2 мм, остальные ±2–6 см. Измерьте стену длиннее 2,5 м — уточнится весь скан."
    }

    // MARK: - Замечания: понятно, какая стена, и по нажатию она открывается

    struct IssueItem: Identifiable {
        let id: UUID
        let ref: WallRef
        let title: String
        let text: String
    }

    private func issueList(_ adj: Adjusted) -> [IssueItem] {
        var out: [IssueItem] = []
        for m in measurements {
            guard let text = adj.issues[m.id], let room = adj.rooms.first(where: { $0.id == m.roomId }) else { continue }
            var wallId: UUID?
            var what = ""
            switch m.kind {
            case .wall:
                wallId = m.targetId
                if let w = room.walls.first(where: { $0.id == m.targetId }) {
                    what = "стена \(Int((w.length * 1000).rounded())) мм"
                }
            case .ceiling:
                wallId = room.walls.max(by: { $0.length < $1.length })?.id
                what = "высота потолка"
            default:
                let o = room.openings.first { $0.id == m.targetId }
                wallId = o?.parent
                what = o?.kind == .window ? "окно" : o?.kind == .door ? "дверь" : "проём"
            }
            guard let wallId else { continue }
            out.append(IssueItem(id: m.id, ref: WallRef(room: room.id, wall: wallId),
                                 title: "\(room.name): \(what)", text: text))
        }
        // метки, которые стоят далеко от стены (розетка «на холодильнике»)
        for room in adj.rooms {
            for pm in room.marks where pm.mark.farFromWall && !pm.mark.deleted {
                guard let wallId = pm.wall else { continue }
                let name = project?.markTitle(pm.mark) ?? pm.mark.type.title
                let cm = Int(((PlanMarks.tolerance(pm.mark) ?? 0.15) * 100).rounded())
                out.append(IssueItem(id: pm.id, ref: WallRef(room: room.id, wall: wallId, mark: pm.id),
                                     title: "\(room.name): \(name.prefix(1).lowercased() + String(name.dropFirst()))",
                                     text: "дальше \(cm) см от стены"))
            }
        }
        return out
    }
}

struct WallRef: Identifiable, Equatable {
    let room: UUID
    let wall: UUID
    /// Метка, которую надо сразу выбрать на листе стены.
    var mark: UUID? = nil
    var id: UUID { wall }
}

/// Фото метки для показа на весь экран.
struct MarkPhoto: Identifiable {
    let id: UUID
    let image: UIImage
}

/// Стена: вид изнутри комнаты с размерами и поля для замеров.
/// Нажали на размер на рисунке — открывается его поле.
struct WallSheet: View {
    let project: ScanProject
    let ref: WallRef
    /// Помещение по скану (подсказки «по скану …») и после расчёта (рисунок).
    let raw: PlanRoom
    let room: PlanRoom
    let issues: [UUID: String]
    /// Поправка масштаба скана: место метки «по LiDAR» показываем в размерах итогового плана.
    var scale: Double = 1

    @EnvironmentObject private var store: ProjectStore
    @AppStorage("units") private var units: Units = .mm
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var text: [String: String] = [:]
    @State private var loaded = false
    @State private var cancelled = false
    @FocusState private var focus: String?
    /// Метки помещения — рабочая копия: в объект пишется при закрытии листа (кроме «Отмены»).
    @State private var marks: [Mark] = []
    @State private var photos: [UUID: UIImage] = [:]
    @State private var selectedMark: UUID?
    /// Тип метки, которую сейчас ставят касанием по стене.
    @State private var adding: MarkType?
    @State private var deleteAsk: Mark?
    @State private var photoShown: MarkPhoto?

    private var rawWall: PlanRoom.Seg? { raw.walls.first { $0.id == ref.wall } }
    private var wall: PlanRoom.Seg? { room.walls.first { $0.id == ref.wall } }
    private var openings: [PlanRoom.Opening] {
        guard let wall else { return [] }
        return room.openings.filter { $0.parent == ref.wall }
            .sorted { room.along(($0.a + $0.b) * 0.5, wall: wall) < room.along(($1.a + $1.b) * 0.5, wall: wall) }
    }
    private var measurements: [Measurement] { project.measurements ?? [] }

    var body: some View {
        let wm = wallMarks
        let chosen = wm.first { $0.id == selectedMark }
        NavigationStack {
            ScrollViewReader { proxy in
                VStack(spacing: 0) {
                    elevationHeader(wm, proxy)
                    Divider()
                    Form {
                        // карточка выбранной метки — сразу под рисунком стены
                        if let chosen { markSection(chosen, selected: true) }

                        if !project.isUnderConstruction {
                            Section {
                                field("Длина стены", key: key(.wall, ref.wall), scan: rawWall?.length)
                            } footer: {
                                Text("От угла до угла, на высоте около 1 м, выше плинтуса.")
                            }

                            Section("Помещение «\(room.name)»") {
                                field("Высота потолка", key: key(.ceiling, nil), scan: raw.height)
                            }

                            ForEach(openings, id: \.id) { o in
                                openingSection(o)
                            }
                        }

                        // остальные метки стены — слева направо
                        ForEach(wm.filter { $0.id != selectedMark }) { pm in
                            markSection(pm, selected: false)
                        }
                    }
                }
            }
            .navigationTitle("Стена")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { cancelled = true; dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Сохранить") { dismiss() }.bold() }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Готово") { focus = nil }
                }
            }
        }
        .onAppear(perform: load)
        // Сохраняем при любом закрытии (кнопка «Сохранить», свайп вниз). Не сохраняем только по «Отмене».
        .onDisappear { if !cancelled { save() } }
        .confirmationDialog(deleteAsk.map { "Удалить метку «\(Mark.title($0, among: marks))»?" } ?? "",
                            isPresented: Binding(get: { deleteAsk != nil }, set: { if !$0 { deleteAsk = nil } }),
                            titleVisibility: .visible) {
            Button("Удалить", role: .destructive) {
                if let d = deleteAsk {
                    marks.removeAll { $0.id == d.id }
                    if selectedMark == d.id { selectedMark = nil }
                }
                deleteAsk = nil
            }
        }
        .fullScreenCover(item: $photoShown) { p in
            PhotoFullScreen(image: p.image)
        }
    }

    // MARK: - Закреплённый рисунок стены и «Добавить метку» (всегда на виду при вводе)

    @ViewBuilder private func elevationHeader(_ wm: [PlanMark], _ proxy: ScrollViewProxy) -> some View {
        VStack(spacing: 6) {
            if project.isUnderConstruction {
                Label("Метки по проекту — на стене их пока нет", systemImage: "doc.text.image")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.top, 6)
            }
            if let adding {
                HStack {
                    Label("Коснитесь стены, где \(adding.nominative)", systemImage: adding.symbol())
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button("Отмена") { self.adding = nil }.buttonStyle(.borderless)
                }
                .foregroundStyle(.blue)
                .padding(.horizontal, 14).padding(.vertical, 6)
                .background(Color.blue.opacity(0.12))
            }
            if let wall {
                WallElevation(wall: wall, room: room, openings: openings, units: units,
                              measured: measuredKeys(wm), marks: wm, selectedMark: selectedMark,
                              focusedKey: focus,
                              adding: adding != nil,
                              onSelect: { id in selectedMark = id },
                              onAdd: { along, height in addMark(along, height, proxy) },
                              onMove: { id, along, height in moveMark(id, along, height) },
                              onTap: { k in
                                  focus = k
                                  withAnimation { proxy.scrollTo(k, anchor: .center) }
                              })
                    .frame(height: 205)
                    .padding(.horizontal, 8)
                    .padding(.top, 4)

                HStack {
                    Text("Вид изнутри «\(room.name)»")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    Menu {
                        ForEach(MarkType.allCases) { t in
                            Button {
                                focus = nil
                                adding = t
                            } label: {
                                Label(t.title, systemImage: t.symbol())
                                    .foregroundStyle(t.palette().wordLight)
                            }
                        }
                    } label: {
                        Label("Добавить метку", systemImage: "plus")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
            }
        }
        .background(Color(.secondarySystemGroupedBackground))
    }

    // MARK: - Метки этой стены

    /// Во сколько раз стена после расчёта длиннее, чем в скане.
    private var kAlong: Double {
        guard let wall, let rawWall, rawWall.length > 0.001, wall.length > 0.001 else { return 1 }
        return wall.length / rawWall.length
    }

    /// Метка с тем, что сейчас набрано в её полях (ещё не сохранено). Непонятный ввод не трогаем.
    private func live(_ m0: Mark) -> Mark {
        var m = m0
        for f in MarkField.allCases {
            guard let v = text[f.key(m.id)] else { continue }
            let t = v.trimmingCharacters(in: .whitespaces)
            if t.isEmpty {
                m.tape[f.rawValue] = nil
            } else if let mm = units.parse(t, allowZero: f == .left || f == .bottom || f == .offset) {
                m.tape[f.rawValue] = mm
            }
        }
        // место вдоль стены введено рулеткой — замерщик метку проверил, «далеко от стены» снимается
        if m.farFromWall, m.tape[MarkField.along.rawValue] != nil || m.tape[MarkField.left.rawValue] != nil {
            m.farFromWall = false
        }
        return m
    }

    /// Метки этой стены на своих местах, слева направо.
    private var wallMarks: [PlanMark] {
        let rawLength = rawWall?.length ?? 0
        return marks.filter { $0.wallId == ref.wall && !$0.deleted }
            .map { PlanMarks.resolve(live($0), in: room, rawLength: rawLength, scale: scale) }
            .sorted { $0.along < $1.along }
    }

    /// Ключи размеров, введённых рулеткой (на рисунке они зелёные).
    private func measuredKeys(_ wm: [PlanMark]) -> Set<String> {
        var s = Set(measurements.filter { $0.roomId == ref.room }.map { key($0.kind, $0.targetId) })
        for pm in wm {
            for k in pm.mark.tape.keys {
                if let f = MarkField(rawValue: k) { s.insert(f.key(pm.id)) }
            }
        }
        return s
    }

    private func change(_ id: UUID, _ f: (inout Mark) -> Void) {
        guard let i = marks.firstIndex(where: { $0.id == id }) else { return }
        f(&marks[i])
    }

    /// Коснулись стены в режиме «Добавить метку»: along — от левого угла, height — от пола (м, итоговый план).
    private func addMark(_ along: Double, _ height: Double, _ proxy: ScrollViewProxy) {
        guard let t = adding else { return }
        adding = nil
        var m = Mark(roomId: ref.room, type: t)
        m.variant = t.defaultVariant
        m.surface = "wall"
        m.wallId = ref.wall
        m.along = along / kAlong
        m.height = height / max(scale, 0.001)
        m.offset = 0
        m.manual = true
        marks.append(m)
        selectedMark = m.id
        let card = "card|\(m.id.uuidString)"
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            withAnimation { proxy.scrollTo(card, anchor: .center) }
        }
    }

    /// Метку подвинули пальцем на рисунке стены: новые «до середины» в размерах итогового плана.
    /// Значения «по LiDAR» заменяются новыми «по чертежу»; введённое рулеткой место стирается.
    private func moveMark(_ id: UUID, _ along: Double, _ height: Double) {
        guard let i = marks.firstIndex(where: { $0.id == id }) else { return }
        var m = live(marks[i])
        m.along = along / kAlong
        m.height = height / max(scale, 0.001)
        for f in [MarkField.along, .left, .height, .bottom] {
            m.tape[f.rawValue] = nil
            text[f.key(id)] = nil
        }
        m.manual = true
        // место задано рукой — «далеко от стены» снимается; отступ от стены не трогаем
        m.farFromWall = false
        marks[i] = m
    }

    private func setType(_ id: UUID, _ t: MarkType) {
        guard let i = marks.firstIndex(where: { $0.id == id }) else { return }
        var m = live(marks[i])
        m.setType(t)
        marks[i] = m
        for f in MarkField.allCases {
            text[f.key(id)] = m.tape[f.rawValue].map { units.input(mm: $0) }
        }
    }

    @ViewBuilder private func markSection(_ pm: PlanMark, selected: Bool) -> some View {
        let m = pm.mark
        Section {
            Group {
                photoRow(m)
                if m.farFromWall {
                    Button { change(m.id) { $0.farFromWall = false } } label: {
                        Label("Место верное", systemImage: "checkmark.circle")
                    }
                }
                kindRows(m)
                markFields(pm)
                TextField("Заметка", text: Binding(get: { m.note ?? "" },
                                                   set: { v in change(m.id) { $0.note = v.isEmpty ? nil : v } }),
                          axis: .vertical)
                    .focused($focus, equals: "note|\(m.id.uuidString)")
                Button("Удалить метку", role: .destructive) { deleteAsk = m }
            }
            .listRowBackground(MarkCardBack(selected: selected))
        } header: {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Menu {
                        ForEach(MarkType.allCases) { t in
                            Button { setType(m.id, t) } label: {
                                Label(t.title, systemImage: t.symbol())
                                    .foregroundStyle(t.palette().wordLight)
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: m.type.symbol(m.variant))
                                .foregroundStyle(m.palette.word(dark: colorScheme == .dark))
                            Text(Mark.title(m, among: marks))
                            Image(systemName: "chevron.up.chevron.down").font(.caption2)
                        }
                        .font(.subheadline.weight(.semibold))
                    }
                    Spacer()
                    if m.count > 1 { Text("блок из \(m.count)").foregroundStyle(.secondary) }
                }
                Text("если стоять лицом к этой стене")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .textCase(nil)
            .id("card|\(m.id.uuidString)")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if m.farFromWall {
                    let cm = Int(((PlanMarks.tolerance(m) ?? 0.15) * 100).rounded())
                    Text("Метка стоит дальше \(cm) см от стены. Проверьте место: подвиньте метку, введите размер от угла рулеткой или нажмите «Место верное».")
                        .foregroundStyle(.orange)
                }
                if m.type == .radiator && !m.sized {
                    Text("Размер батареи не введён — на плане она нарисована пунктиром 800 × 500 мм.")
                        .foregroundStyle(.orange)
                }
                Text("Левый угол — если стоять в комнате лицом к этой стене.")
            }
        }
    }

    @ViewBuilder private func photoRow(_ m: Mark) -> some View {
        if m.photo, let img = photos[m.id] {
            Button { photoShown = MarkPhoto(id: m.id, image: img) } label: {
                HStack(spacing: 12) {
                    Image(uiImage: img).resizable().scaledToFill()
                        .frame(width: 72, height: 56)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Фото при обмере").foregroundStyle(Color.primary)
                        Text("Нажмите, чтобы увеличить").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .buttonStyle(.plain)
        }
    }

    /// Вид (обычная, силовая…), сколько в блоке, подпись у «Другого».
    @ViewBuilder private func kindRows(_ m: Mark) -> some View {
        let variants = m.type.variants
        if !variants.isEmpty {
            Picker("Вид", selection: Binding(get: { m.variant ?? m.type.defaultVariant ?? "" },
                                             set: { v in change(m.id) { $0.variant = v.isEmpty ? nil : v } })) {
                ForEach(variants) { v in
                    Text(variants.count > 3 ? v.short : v.title).tag(v.code)
                }
            }
            .pickerStyle(.segmented)
        }
        if m.type.maxCount > 1 {
            Stepper("В блоке, шт: \(m.count)",
                    value: Binding(get: { m.count }, set: { v in change(m.id) { $0.count = v } }),
                    in: 1...m.type.maxCount)
        }
        if m.type == .other {
            HStack {
                Text("Подпись")
                TextField("Например, домофон", text: Binding(get: { m.label ?? "" },
                                                             set: { v in change(m.id) { $0.label = v.isEmpty ? nil : v } }))
                    .multilineTextAlignment(.trailing)
                    .focused($focus, equals: "label|\(m.id.uuidString)")
            }
        }
    }

    /// Поля размеров метки. Серое значение — место по LiDAR (или по чертежу, если метку двигали пальцем).
    @ViewBuilder private func markFields(_ pm: PlanMark) -> some View {
        let m = pm.mark
        let place = scanPlace(m)
        let src = m.manual ? "по чертежу ≈" : "по LiDAR ≈"
        if m.onCeiling {
            markField("От этой стены до центра", m, .offset, place.offset, src)
            markField("От левого угла стены до центра", m, .along, place.along, src)
        } else if m.type == .riser {
            markField("Диаметр", m, .diameter, m.defaultDiameter, "обычно")
            markField("От левого угла стены до центра трубы", m, .along, place.along, src)
            markField("От стены до центра трубы", m, .offset, place.offset, src)
        } else if m.isBox {
            markField("Ширина", m, .width, m.defaultSize.w, "обычно")
            markField("Высота", m, .sizeHeight, m.defaultSize.h, "обычно")
            markField("От пола до низа", m, .bottom, place.bottom, src)
            let edgeLabel = m.type == .radiator
                ? "От левого угла стены до левого края батареи"
                : "От левого угла стены до левого края"
            markField(edgeLabel, m, .left, place.left, src)
        } else {
            markField("От левого угла стены до центра", m, .along, place.along, src)
            if m.onFloor {
                markField("От стены до центра", m, .offset, place.offset, src)
            } else {
                markField("От пола до центра", m, .height, place.height, src)
            }
            if m.type == .water && m.variant == "drain" {
                markField("Диаметр", m, .diameter, m.defaultDiameter, "обычно")
            }
        }
    }

    /// Место метки без того, что введено рулеткой: по LiDAR (или по чертежу), в размерах итогового плана.
    private func scanPlace(_ m: Mark) -> PlanMark {
        var bare = m
        for f in [MarkField.along, .left, .height, .bottom, .offset] { bare.tape[f.rawValue] = nil }
        return PlanMarks.resolve(bare, in: room, rawLength: rawWall?.length ?? 0, scale: scale)
    }

    private func markField(_ title: String, _ m: Mark, _ f: MarkField, _ hint: Double, _ source: String) -> some View {
        field(title, key: f.key(m.id), scan: max(hint, 0), source: source)
    }

    @ViewBuilder private func openingSection(_ o: PlanRoom.Opening) -> some View {
        let rawO = raw.openings.first { $0.id == o.id }
        let rawW = rawWall
        let leftScan: Double? = rawO.flatMap { ro in rawW.map { w in
            min(raw.along(ro.a, wall: w), raw.along(ro.b, wall: w)) } }
        let rightScan: Double? = rawO.flatMap { ro in rawW.map { w in
            w.length - max(raw.along(ro.a, wall: w), raw.along(ro.b, wall: w)) } }
        Section {
            field("Ширина", key: key(.openingWidth, o.id), scan: rawO?.width)
            field("Высота", key: key(.openingHeight, o.id), scan: rawO?.height)
            if o.kind == .window {
                field("От пола до низа окна", key: key(.sill, o.id), scan: rawO?.bottom)
            }
            field("От левого угла до \(o.kind == .window ? "окна" : "проёма")", key: key(.openingLeft, o.id),
                  scan: leftScan.map { max($0, 0) })
            field("От \(o.kind == .window ? "окна" : "проёма") до правого угла", key: key(.openingRight, o.id),
                  scan: rightScan.map { max($0, 0) })
            field("Глубина откоса", key: key(.reveal, o.id), scan: store.depthCheck(project, opening: o.id)?.reveal,
                  source: "по LiDAR ≈", note: " — проверьте рулеткой")
        } header: {
            Text(title(o))
        } footer: {
            if o.lowConfidence {
                Text("Распознано плохо — введите размеры рулеткой, переснимать не обязательно.")
                    .foregroundStyle(.orange)
            } else {
                Text("Левый и правый угол — если стоять в комнате лицом к этой стене. Откос — от плоскости стены до рамы или коробки.")
            }
        }
    }

    // MARK: - Поля

    private func key(_ kind: Measurement.Kind, _ target: UUID?) -> String {
        "\(kind.rawValue)|\(target?.uuidString ?? "")"
    }

    private func issueFor(_ key: String) -> String? {
        measurements.first { $0.roomId == ref.room && self.key($0.kind, $0.targetId) == key }
            .flatMap { issues[$0.id] }
    }

    private func field(_ title: String, key: String, scan: Double?, source: String = "по скану", note: String = "") -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                TextField(scan.map { units.format(meters: $0) } ?? "", text: Binding(get: { text[key] ?? "" }, set: { text[key] = $0 }))
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 96)
                    .monospacedDigit()
                    .focused($focus, equals: key)
                Text(units.short).foregroundStyle(.secondary)
            }
            if let scan, scan > 0 {
                Text("\(source) \(units.format(meters: scan)) \(units.short)\(note)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let issue = issueFor(key) {
                Label(issue, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .id(key)
    }

    private func title(_ o: PlanRoom.Opening) -> String {
        let same = openings.filter { $0.kind == o.kind }
        let n = same.count > 1 ? " \((same.firstIndex { $0.id == o.id } ?? 0) + 1)" : ""
        switch o.kind {
        case .window: return "Окно\(n)"
        case .door: return "Дверь\(n)"
        case .opening: return "Проём\(n)"
        }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        for m in measurements where m.roomId == ref.room {
            text[key(m.kind, m.targetId)] = units.input(mm: m.mm)
        }
        marks = (project.marks ?? []).filter { $0.roomId == ref.room }
        for m in marks where m.wallId == ref.wall {
            for (k, mm) in m.tape {
                if let f = MarkField(rawValue: k) { text[f.key(m.id)] = units.input(mm: mm) }
            }
            if m.photo, let img = UIImage(contentsOfFile: store.markPhotoURL(project, mark: m.id).path) {
                photos[m.id] = img
            }
        }
        if let sel = ref.mark, marks.contains(where: { $0.id == sel && $0.wallId == ref.wall && !$0.deleted }) {
            selectedMark = sel
        }
    }

    private func save() {
        for (k, v) in text {
            let parts = k.split(separator: "|", omittingEmptySubsequences: false)
            guard parts.count == 2, let kind = Measurement.Kind(rawValue: String(parts[0])) else { continue }
            let target = UUID(uuidString: String(parts[1]))
            let trimmed = v.trimmingCharacters(in: .whitespaces)
            let mm = trimmed.isEmpty ? nil : units.parse(trimmed)
            if !trimmed.isEmpty && mm == nil { continue }  // непонятный ввод не трогаем
            let old = measurements.first { $0.roomId == ref.room && $0.targetId == target && $0.kind == kind }?.mm
            if old != mm {
                store.setMeasurement(project.id, room: ref.room, target: target, kind: kind, mm: mm)
            }
        }
        // лист стены посмотрели и сохранили — старые замеры «от угла до проёма» считаем проверенными (см. Adjust)
        store.confirmSides(project.id, room: ref.room, openings: openings.map(\.id))
        // метки: рабочая копия с тем, что набрано в полях (у ключей меток три части — цикл выше их пропускает)
        let updated = marks.map { live($0) }
        let old = (project.marks ?? []).filter { $0.roomId == ref.room }
        if updated != old {
            store.setMarks(project.id, room: ref.room, marks: updated)
        }
    }
}

/// Фон строки карточки метки: у выбранной — оранжевая полоса слева.
private struct MarkCardBack: View {
    let selected: Bool
    var body: some View {
        HStack(spacing: 0) {
            if selected { Color.orange.frame(width: 3) }
            Color(.secondarySystemGroupedBackground)
        }
    }
}

/// Развёртка стены — вид изнутри помещения, как на обмерном чертеже:
/// под стеной цепочка «угол — проём — угол» и общая длина, слева высота,
/// у проёма высота, у окна — от пола до низа. Нажатие на размер вызывает onTap(ключ поля).
/// Метки инженерии этой стены — вид спереди; выбранную можно тянуть пальцем.
struct WallElevation: View {
    let wall: PlanRoom.Seg
    let room: PlanRoom
    let openings: [PlanRoom.Opening]
    let units: Units
    var measured: Set<String> = []
    /// Метки этой стены (уже на своих местах), выбранная метка, активное поле в фокусе, режим «коснитесь стены».
    var marks: [PlanMark] = []
    var selectedMark: UUID? = nil
    var focusedKey: String? = nil
    var adding = false
    var onSelect: (UUID?) -> Void = { _ in }
    /// Коснулись стены в режиме добавления: от левого угла и от пола, м.
    var onAdd: (Double, Double) -> Void = { _, _ in }
    /// Тянут выбранную метку: новые «от левого угла до середины» и «от пола до середины», м.
    var onMove: (UUID, Double, Double) -> Void = { _, _, _ in }
    var onTap: (String) -> Void = { _ in }

    /// Где была метка, когда её начали тянуть.
    @State private var dragFrom: DragStart?

    private struct DragStart {
        let id: UUID
        let along: Double
        let height: Double
    }

    struct DimLabel: Identifiable {
        let id = UUID()
        let text: String
        let at: CGPoint
        let vertical: Bool
        let key: String?
    }

    var body: some View {
        GeometryReader { geo in
            let lay = layout(geo.size)
            ZStack {
                Canvas { ctx, _ in draw(&ctx, lay) }
                // область 44×44 вокруг выбранной метки — за неё метку тянут (остальная форма прокручивается как обычно)
                if let s = lay.marks.first(where: { $0.pm.id == selectedMark }) {
                    Color.clear
                        .contentShape(Rectangle())
                        .frame(width: 44, height: 44)
                        .position(x: s.rect.midX, y: s.rect.midY)
                        .gesture(drag(s.pm, lay))
                }
                ForEach(lay.labels.filter { $0.key != nil }) { l in
                    Color.clear
                        .contentShape(Rectangle())
                        .frame(width: l.vertical ? 30 : 56, height: l.vertical ? 56 : 30)
                        .position(l.at)
                        .onTapGesture { onTap(l.key!) }
                }
            }
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { v in tap(v.location, lay) })
        }
    }

    /// Метка на рисунке: прямоугольник значка (в него же попадают пальцем).
    private struct MarkBox {
        let pm: PlanMark
        let rect: CGRect
    }

    /// Активная размерная стрелка для поля в фокусе: подсвечивает, что именно сейчас меряют.
    private struct ActiveArrow {
        let a: CGPoint
        let b: CGPoint
        let label: String
    }

    private struct Layout {
        var wallRect: CGRect = .zero
        /// Точек экрана в метре, длина и высота стены, м.
        var k: CGFloat = 1
        var L = 1.0
        var H = 1.0
        var openings: [(CGRect, PlanRoom.OpeningKind)] = []
        var openingRects: [UUID: CGRect] = [:]
        var lines: [(CGPoint, CGPoint, Bool)] = []   // размерные линии (пунктир?)
        var labels: [DimLabel] = []
        var marks: [MarkBox] = []
        var activeArrow: ActiveArrow?
    }

    private func key(_ k: Measurement.Kind, _ id: UUID?) -> String { "\(k.rawValue)|\(id?.uuidString ?? "")" }

    // MARK: - Касания

    private func tap(_ p: CGPoint, _ lay: Layout) {
        if adding {
            // касание вне стены метку не создаёт
            guard lay.wallRect.contains(p) else { return }
            let along = Double((p.x - lay.wallRect.minX) / lay.k)
            let height = Double((lay.wallRect.maxY - p.y) / lay.k)
            onAdd((along * 100).rounded() / 100, (height * 100).rounded() / 100)
            return
        }
        // из значков под пальцем — самый маленький (розетка поверх батареи)
        let hits = lay.marks.filter { $0.rect.insetBy(dx: -8, dy: -8).contains(p) }
        let best = hits.min { $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height }
        onSelect(best?.pm.id)
    }

    /// Тянем выбранную метку. Шаг 10 мм — по тому размеру, который показан:
    /// до края и до низа у меток с размером, до середины у остальных.
    private func drag(_ pm: PlanMark, _ lay: Layout) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { v in
                var start = DragStart(id: pm.id, along: pm.along, height: pm.height)
                if let d = dragFrom, d.id == pm.id { start = d } else { dragFrom = start }
                guard hypot(v.translation.width, v.translation.height) > 3 else { return }
                let m = pm.mark
                let halfW = m.isBox ? m.width / 2 : 0
                let halfH = m.isBox ? m.sizeHeight / 2 : 0
                func snap(_ value: Double, _ half: Double, _ limit: Double) -> Double {
                    let lo = min(half, limit / 2), hi = max(limit - half, limit / 2)
                    let c = min(max(value, lo), hi)
                    return ((c - half) * 100).rounded() / 100 + half
                }
                let along = snap(start.along + Double(v.translation.width / lay.k), halfW, lay.L)
                var height = start.height
                // стояк идёт от пола до потолка, свет на потолке и метка на полу — по высоте не двигаются
                if !m.onCeiling && !m.onFloor && m.type != .riser {
                    height = snap(start.height - Double(v.translation.height / lay.k), halfH, lay.H)
                }
                if abs(along - pm.along) > 0.0005 || abs(height - pm.height) > 0.0005 {
                    onMove(pm.id, along, height)
                }
            }
            .onEnded { _ in dragFrom = nil }
    }

    // MARK: - Раскладка

    private func layout(_ size: CGSize) -> Layout {
        var lay = Layout()
        let L = max(wall.length, 0.01)
        let H = max(wall.height > 0 ? wall.height : room.height, 1.0)
        let padL: CGFloat = 34, padR: CGFloat = 14, padT: CGFloat = 24, padB: CGFloat = 56
        let k = max(min((size.width - padL - padR) / CGFloat(L), (size.height - padT - padB) / CGFloat(H)), 1)
        let x0 = padL + (size.width - padL - padR - CGFloat(L) * k) / 2
        let y0 = padT + CGFloat(H) * k                      // пол
        func X(_ x: Double) -> CGFloat { x0 + CGFloat(x) * k }
        func Y(_ y: Double) -> CGFloat { y0 - CGFloat(y) * k }
        lay.wallRect = CGRect(x: X(0), y: Y(H), width: CGFloat(L) * k, height: CGFloat(H) * k)
        lay.k = k
        lay.L = L
        lay.H = H

        // высота потолка — слева
        lay.lines.append((CGPoint(x: X(0) - 12, y: Y(0)), CGPoint(x: X(0) - 12, y: Y(H)), false))
        lay.labels.append(DimLabel(text: units.format(meters: H), at: CGPoint(x: X(0) - 22, y: (Y(0) + Y(H)) / 2),
                                   vertical: true, key: key(.ceiling, nil)))

        // сначала раскладываем метки, чтобы выносная линия подоконника могла обойти батарею под окном
        for pm in marks {
            let m = pm.mark
            let cx = X(min(max(pm.along, 0), L))
            let rect: CGRect
            if m.onCeiling {
                // над верхней линией стены
                rect = CGRect(x: cx - 9, y: Y(H) - 22, width: 18, height: 18)
            } else if m.type == .riser {
                let w = max(CGFloat(m.diameter) * k, 8)
                rect = CGRect(x: cx - w / 2, y: Y(H), width: w, height: CGFloat(H) * k)
            } else {
                var w: CGFloat = 18, h: CGFloat = 18
                switch m.type {
                case .radiator, .panel, .vent:
                    w = max(CGFloat(m.width) * k, 18)
                    h = max(CGFloat(m.sizeHeight) * k, 18)
                default:
                    break
                }
                // значок целиком на стене: не ниже пола и не выше потолка
                let cy = max(min(Y(pm.height), Y(0) - h / 2), Y(H) + h / 2)
                rect = CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h)
            }
            lay.marks.append(MarkBox(pm: pm, rect: rect))
        }

        // проёмы
        var chain: [(Double, Double, String?)] = []   // отрезки цепочки: от, до, ключ поля
        var cursor = 0.0
        for (i, o) in openings.enumerated() {
            let c = room.along((o.a + o.b) * 0.5, wall: wall)
            let left = max(c - o.width / 2, 0), right = min(c + o.width / 2, L)
            let bottom = o.kind == .window ? o.bottom : 0
            let top = min(bottom + o.height, H)
            let r = CGRect(x: X(left), y: Y(top), width: CGFloat(right - left) * k, height: CGFloat(top - bottom) * k)
            lay.openings.append((r, o.kind))
            lay.openingRects[o.id] = r
            // высота проёма — внутри у правого края
            lay.labels.append(DimLabel(text: units.format(meters: top - bottom), at: CGPoint(x: r.maxX - 10, y: r.midY),
                                       vertical: true, key: key(.openingHeight, o.id)))
            // от пола до низа окна — сдвигаем в сторону от края окна, если под окном батарея/метка (тест Т5)
            if o.kind == .window && bottom > 0.05 {
                let candidates: [(lineX: CGFloat, labelX: CGFloat)] = [
                    (r.midX, r.midX + 10),
                    (r.minX + 6, r.minX + 16),
                    (r.maxX - 6, r.maxX - 16),
                    (max(X(0) + 12, r.minX - 8), max(X(0) + 22, r.minX - 18)),
                    (min(X(L) - 12, r.maxX + 8), min(X(L) - 22, r.maxX + 18)),
                ]
                let chosen = candidates.first { cand in
                    let band = CGRect(x: min(cand.lineX, cand.labelX) - 6, y: r.maxY + 2,
                                      width: abs(cand.labelX - cand.lineX) + 14, height: max(Y(0) - r.maxY - 4, 4))
                    return !lay.marks.contains { $0.rect.insetBy(dx: -3, dy: -3).intersects(band) }
                } ?? candidates[0]
                lay.lines.append((CGPoint(x: chosen.lineX, y: Y(0)), CGPoint(x: chosen.lineX, y: r.maxY), true))
                lay.labels.append(DimLabel(text: units.format(meters: bottom), at: CGPoint(x: chosen.labelX, y: (Y(0) + r.maxY) / 2),
                                           vertical: true, key: key(.sill, o.id)))
            }
            // цепочка: простенок слева (у первого — от левого угла), сам проём
            let leftKey: String? = i == 0 ? key(.openingLeft, o.id) : nil
            if left > cursor + 0.005 { chain.append((cursor, left, leftKey)) }
            chain.append((left, right, key(.openingWidth, o.id)))
            cursor = right
        }
        if !openings.isEmpty, L > cursor + 0.005 {
            chain.append((cursor, L, key(.openingRight, openings.last!.id)))
        }

        // ряд 1 — цепочка, ряд 2 — общая длина
        let row1 = Y(0) + 16, row2 = Y(0) + 40
        for (a, b, kk) in chain {
            lay.lines.append((CGPoint(x: X(a), y: row1), CGPoint(x: X(b), y: row1), false))
            let w = CGFloat(b - a) * k
            let t = units.format(meters: b - a)
            if w > CGFloat(t.count) * 6 + 4 {
                lay.labels.append(DimLabel(text: t, at: CGPoint(x: (X(a) + X(b)) / 2, y: row1 - 7), vertical: false, key: kk))
            }
        }
        lay.lines.append((CGPoint(x: X(0), y: row2), CGPoint(x: X(L), y: row2), false))
        lay.labels.append(DimLabel(text: units.format(meters: L), at: CGPoint(x: (X(0) + X(L)) / 2, y: row2 - 7),
                                   vertical: false, key: key(.wall, wall.id)))

        // размеры выбранной метки: «от левого угла» и «от пола» (у стояка и на потолке — только от угла)
        if let s = lay.marks.first(where: { $0.pm.id == selectedMark }) {
            let pm = s.pm, m = pm.mark
            let y: CGFloat = m.onCeiling ? Y(H) + 12 : m.type == .riser ? lay.wallRect.midY : s.rect.midY
            let toLeft = max(m.isBox ? pm.left : pm.along, 0)
            let toX = X(min(toLeft, L))
            if toX - X(0) > 2 { lay.lines.append((CGPoint(x: X(0), y: y), CGPoint(x: toX, y: y), true)) }
            lay.labels.append(DimLabel(text: units.format(meters: toLeft),
                                       at: CGPoint(x: max((X(0) + toX) / 2, X(0) + 16), y: y - 7),
                                       vertical: false, key: pm.alongField.key(pm.id)))
            if !m.onCeiling && !m.onFloor && m.type != .riser {
                let toBottom = max(m.isBox ? pm.bottom : pm.height, 0)
                let toY = m.isBox ? s.rect.maxY : s.rect.midY
                let x = s.rect.midX
                if Y(0) - toY > 2 { lay.lines.append((CGPoint(x: x, y: Y(0)), CGPoint(x: x, y: toY), true)) }
                lay.labels.append(DimLabel(text: units.format(meters: toBottom),
                                           at: CGPoint(x: s.rect.width <= 30 ? s.rect.maxX + 8 : x + 10, y: (Y(0) + toY) / 2),
                                           vertical: true, key: pm.heightField.key(pm.id)))
            }
        }

        // живая стрелка подсветки для активного поля в фокусе (запрос хозяина после Т5)
        if let fk = focusedKey {
            lay.activeArrow = activeArrow(for: fk, lay: lay, X: X, Y: Y, L: L, H: H)
        }
        return lay
    }

    private func activeArrow(for fk: String, lay: Layout,
                             X: (Double) -> CGFloat, Y: (Double) -> CGFloat, L: Double, H: Double) -> ActiveArrow? {
        let parts = fk.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        if parts.count == 3 && parts[0] == "mark",
           let mid = UUID(uuidString: parts[1]),
           let field = MarkField(rawValue: parts[2]),
           let box = lay.marks.first(where: { $0.pm.id == mid }) {
            let r = box.rect
            let m = box.pm.mark
            switch field {
            case .left:
                let y = r.midY
                return ActiveArrow(a: CGPoint(x: X(0), y: y), b: CGPoint(x: r.minX, y: y), label: "от угла")
            case .along:
                let y = m.onCeiling ? Y(H) + 14 : r.midY
                return ActiveArrow(a: CGPoint(x: X(0), y: y), b: CGPoint(x: r.midX, y: y), label: "от угла")
            case .width:
                let y = max(r.minY - 10, Y(H) + 10)
                return ActiveArrow(a: CGPoint(x: r.minX, y: y), b: CGPoint(x: r.maxX, y: y), label: "ширина")
            case .sizeHeight:
                let x = min(r.maxX + 10, X(L) - 8)
                return ActiveArrow(a: CGPoint(x: x, y: r.minY), b: CGPoint(x: x, y: r.maxY), label: "высота")
            case .bottom:
                return ActiveArrow(a: CGPoint(x: r.midX, y: Y(0)), b: CGPoint(x: r.midX, y: r.maxY), label: "от пола")
            case .height:
                return ActiveArrow(a: CGPoint(x: r.midX, y: Y(0)), b: CGPoint(x: r.midX, y: r.midY), label: "от пола")
            case .offset, .diameter:
                return nil
            }
        }
        if parts.count == 2, let kind = Measurement.Kind(rawValue: parts[0]) {
            switch kind {
            case .wall:
                let y = Y(0) + 40
                return ActiveArrow(a: CGPoint(x: X(0), y: y), b: CGPoint(x: X(L), y: y), label: "длина стены")
            case .ceiling:
                let x = X(0) - 12
                return ActiveArrow(a: CGPoint(x: x, y: Y(0)), b: CGPoint(x: x, y: Y(H)), label: "высота")
            case .openingWidth:
                if let id = UUID(uuidString: parts[1]), let r = lay.openingRects[id] {
                    return ActiveArrow(a: CGPoint(x: r.minX, y: r.midY), b: CGPoint(x: r.maxX, y: r.midY), label: "ширина")
                }
            case .openingHeight:
                if let id = UUID(uuidString: parts[1]), let r = lay.openingRects[id] {
                    return ActiveArrow(a: CGPoint(x: r.midX, y: r.minY), b: CGPoint(x: r.midX, y: r.maxY), label: "высота")
                }
            case .sill:
                if let id = UUID(uuidString: parts[1]), let r = lay.openingRects[id] {
                    return ActiveArrow(a: CGPoint(x: r.midX, y: Y(0)), b: CGPoint(x: r.midX, y: r.maxY), label: "от пола")
                }
            case .openingLeft:
                if let id = UUID(uuidString: parts[1]), let r = lay.openingRects[id] {
                    return ActiveArrow(a: CGPoint(x: X(0), y: r.midY), b: CGPoint(x: r.minX, y: r.midY), label: "от угла")
                }
            case .openingRight:
                if let id = UUID(uuidString: parts[1]), let r = lay.openingRects[id] {
                    return ActiveArrow(a: CGPoint(x: r.maxX, y: r.midY), b: CGPoint(x: X(L), y: r.midY), label: "до угла")
                }
            case .reveal:
                return nil
            }
        }
        return nil
    }

    // MARK: - Рисунок

    private func draw(_ ctx: inout GraphicsContext, _ lay: Layout) {
        ctx.fill(Path(lay.wallRect), with: .color(Color(red: 0.96, green: 0.94, blue: 0.90)))
        ctx.stroke(Path(lay.wallRect), with: .color(Color(white: 0.25)), lineWidth: 2)
        for (r, kind) in lay.openings {
            let color: Color = kind == .window ? Color(red: 0.35, green: 0.65, blue: 1)
                : kind == .door ? Color(red: 0.7, green: 0.45, blue: 0.2) : .gray
            ctx.fill(Path(r), with: .color(color.opacity(0.22)))
            ctx.stroke(Path(r), with: .color(color), lineWidth: 1.5)
        }
        // метки: большие снизу, мелкие сверху
        let boxes = lay.marks.sorted { $0.rect.width * $0.rect.height > $1.rect.width * $1.rect.height }
        for b in boxes { drawMark(&ctx, b, lay) }

        let dim = Color(red: 0.75, green: 0.22, blue: 0.17)
        for (a, b, dashed) in lay.lines {
            var p = Path()
            p.move(to: a)
            p.addLine(to: b)
            ctx.stroke(p, with: .color(dim.opacity(0.6)), style: StrokeStyle(lineWidth: 0.8, dash: dashed ? [3, 2] : []))
            // засечки на концах
            for e in [a, b] {
                var t = Path()
                t.move(to: CGPoint(x: e.x - 3, y: e.y + 3))
                t.addLine(to: CGPoint(x: e.x + 3, y: e.y - 3))
                ctx.stroke(t, with: .color(dim), lineWidth: 1)
            }
        }
        let green = Color(red: 0.1, green: 0.55, blue: 0.2)
        for l in lay.labels {
            var c = ctx
            c.translateBy(x: l.at.x, y: l.at.y)
            if l.vertical { c.rotate(by: .degrees(-90)) }
            let isMeasured = l.key.map { measured.contains($0) } ?? false
            c.draw(Text(l.text).font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundColor(isMeasured ? green : dim), at: .zero)
        }
        // живая акцентная стрелка для поля в фокусе
        if let arrow = lay.activeArrow {
            drawActiveArrow(&ctx, arrow)
        }
    }

    private func drawActiveArrow(_ ctx: inout GraphicsContext, _ arrow: ActiveArrow) {
        let dx = arrow.b.x - arrow.a.x
        let dy = arrow.b.y - arrow.a.y
        let len = hypot(dx, dy)
        guard len > 3 else { return }
        let ux = dx / len, uy = dy / len
        let px = -uy, py = ux
        let col = Color.accentColor

        var line = Path()
        line.move(to: arrow.a)
        line.addLine(to: arrow.b)
        ctx.stroke(line, with: .color(.white.opacity(0.85)), style: StrokeStyle(lineWidth: 4.5, lineCap: .round))
        ctx.stroke(line, with: .color(col), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))

        // стрелочки на обоих концах
        let head: CGFloat = min(7, len * 0.35)
        let wing: CGFloat = 3.8
        for (tip, dir) in [(arrow.a, 1.0 as CGFloat), (arrow.b, -1.0 as CGFloat)] {
            var tri = Path()
            tri.move(to: tip)
            tri.addLine(to: CGPoint(x: tip.x + ux * dir * head + px * wing, y: tip.y + uy * dir * head + py * wing))
            tri.addLine(to: CGPoint(x: tip.x + ux * dir * head - px * wing, y: tip.y + uy * dir * head - py * wing))
            tri.closeSubpath()
            ctx.fill(tri, with: .color(col))
        }

        // синяя капсула с подписью по центру стрелки
        let mid = CGPoint(x: (arrow.a.x + arrow.b.x) / 2, y: (arrow.a.y + arrow.b.y) / 2)
        let w = CGFloat(arrow.label.count) * 5.8 + 12
        let h: CGFloat = 16
        let pill = CGRect(x: mid.x - w / 2, y: mid.y - h / 2, width: w, height: h)
        ctx.fill(Path(roundedRect: pill, cornerRadius: 8), with: .color(col))
        ctx.draw(Text(arrow.label).font(.system(size: 9.5, weight: .bold)).foregroundColor(.white), at: mid)
    }

    /// Цветной значок метки на виде стены (0.6.1): кружки `MarkBadge` (r=9 pt);
    /// батарея — прямоугольник своего размера (заливка `hot` 25%, пунктир если не измерена) + кружок.
    private func drawMark(_ ctx: inout GraphicsContext, _ b: MarkBox, _ lay: Layout) {
        let m = b.pm.mark
        let r = b.rect
        let selected = b.pm.id == selectedMark
        let c = CGPoint(x: r.midX, y: r.midY)
        let badgeR: CGFloat = 9
        let wallBg = Color(red: 0.96, green: 0.94, blue: 0.90)

        if m.onCeiling {
            var p = Path()
            p.move(to: CGPoint(x: c.x, y: r.maxY))
            p.addLine(to: CGPoint(x: c.x, y: lay.wallRect.minY))
            ctx.stroke(p, with: .color(m.palette.wordLight), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
        } else if m.type == .radiator {
            let path = Path(roundedRect: r, cornerRadius: 2)
            ctx.fill(path, with: .color(MarkPalette.hot.fill.opacity(0.25)))
            ctx.stroke(path, with: .color(MarkPalette.hot.fill),
                       style: StrokeStyle(lineWidth: 1.5, dash: m.sized ? [] : [4, 3]))
            if selected {
                ctx.stroke(Path(roundedRect: r.insetBy(dx: -3, dy: -3), cornerRadius: 4),
                           with: .color(Color.accentColor), lineWidth: 2)
            }
        } else if m.type == .riser {
            ctx.fill(Path(r), with: .color(m.palette.fill.opacity(0.25)))
            ctx.stroke(Path(r), with: .color(m.palette.fill), lineWidth: 1.2)
        } else if m.isBox {
            let path = Path(roundedRect: r, cornerRadius: 2)
            ctx.fill(path, with: .color(m.palette.fill.opacity(0.18)))
            ctx.stroke(path, with: .color(m.palette.fill),
                       style: StrokeStyle(lineWidth: 1.2, dash: m.sized ? [] : [3, 2]))
        }

        MarkBadge.drawCircle(MarkBadge.glyph(for: m), palette: m.palette, at: c, radius: badgeR,
                             bgColor: m.onCeiling ? .white : wallBg, ringPad: 1.5, ctx: &ctx)

        if selected && m.type != .radiator {
            let sr = badgeR + 3.5
            ctx.stroke(Path(ellipseIn: CGRect(x: c.x - sr, y: c.y - sr, width: sr * 2, height: sr * 2)),
                       with: .color(Color.accentColor), lineWidth: 2.2)
        } else if m.farFromWall {
            let wr = badgeR + 2.5
            ctx.stroke(Path(ellipseIn: CGRect(x: c.x - wr, y: c.y - wr, width: wr * 2, height: wr * 2)),
                       with: .color(Color.orange), style: StrokeStyle(lineWidth: 1.6, dash: [3, 2]))
        }

        if m.count > 1 {
            ctx.draw(Text("×\(m.count)").font(.system(size: 9, weight: .bold))
                        .foregroundColor(m.palette.wordLight),
                     at: CGPoint(x: c.x + badgeR + 3, y: c.y), anchor: .leading)
        }
    }
}
