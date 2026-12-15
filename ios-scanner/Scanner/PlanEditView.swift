import SwiftUI

/// Правка плана: исправить то, что скан распознал неверно.
/// Окно/дверь/проём — сменить тип или сказать «тут стена». Мебель — тип, размер, сдвиг, поворот, удалить.
/// Скан не меняется: правки лежат отдельно, любую можно вернуть.
/// Метки инженерии — не правка скана, а данные замерщика: их можно двигать вдоль стены, менять тип,
/// убирать и возвращать; «Сбросить» их не трогает.
struct PlanEditView: View {
    @EnvironmentObject private var store: ProjectStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("units") private var units: Units = .mm
    let projectId: UUID
    /// Сразу выбрать проём (нажали на предупреждение «похоже на рамку»).
    var focus: UUID? = nil
    /// Режим единого экрана плана (переключатель сверху); nil — отдельный экран «Правка плана».
    var mode: Binding<PlanMode>? = nil

    @State private var rooms: [PlanRoom] = []
    @State private var selected: UUID?
    /// Сдвиг выбранного предмета, пока его тянут пальцем.
    @State private var dragDelta: CGPoint = .zero
    @State private var sizeText = ["", "", ""]
    @State private var confirmReset = false
    /// Фото выбранного проёма или метки (читаем с диска один раз при выборе, не на каждой перерисовке).
    @State private var photo: (id: UUID, image: UIImage?)?
    @State private var photoShown: MarkPhoto?
    /// «Размеры рулеткой»: открыть «Замеры» на стене выбранной метки.
    @State private var measure: MeasureTarget?
    /// Касание пачки из ≥2 меток открывает лист выбора «Здесь N метки».
    @State private var packPick: PackPick?

    private struct PackPick: Identifiable {
        let id = UUID()
        let marks: [PlanMark]
    }

    private struct MeasureTarget: Identifiable {
        let id = UUID()
        let room: UUID
        let wall: UUID
        let mark: UUID
    }

    private var project: ScanProject? { store.projects.first { $0.id == projectId } }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let mode { PlanModeBar(mode: mode, isUnderConstruction: project?.isUnderConstruction == true) }
                ZoomablePlan(rooms: shown, footnote: footnote,
                             rotatable: project?.isUnderConstruction != true, selectedItem: selected, editing: true,
                             onTapPoint: { q, f in tap(q, f) },
                             canDrag: { q, f in
                                 guard let s = selected else { return false }
                                 if let hit = mark(s) {
                                     // метку тянем за значок или пачку (палец толще значка — допуск побольше)
                                     guard !hit.1.mark.deleted, hit.1.wall != nil else { return false }
                                     return f.marks(at: q, in: shown, tol: 14).contains(where: { $0.id == s })
                                 }
                                 guard object(s) != nil, !isRemoved(s) else { return false }
                                 return f.object(at: q, in: shown) == s
                             },
                             onDragItem: { d, ended in
                                 if ended { commitMove(d) } else { dragDelta = d }
                             })
                panel
            }
            .navigationTitle(mode == nil ? "Правка плана" : "План")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Сбросить") { confirmReset = true }
                        .disabled((project?.edits?.count ?? 0) == 0)
                }
            }
            .confirmationDialog(project?.isUnderConstruction == true ? "Вернуть всё как было?" : "Вернуть всё как в скане?", isPresented: $confirmReset, titleVisibility: .visible) {
                Button("Сбросить все правки", role: .destructive) {
                    store.clearEdits(projectId)
                    selected = nil
                    reload()
                }
            }
        }
        .onAppear {
            reload()
            if let focus, selected == nil { selected = focus }
        }
        .sheet(item: $measure, onDismiss: reload) { t in
            MeasureView(projectId: projectId, focusRoom: t.room, focusWall: t.wall, focusMark: t.mark)
        }
        .fullScreenCover(item: $photoShown) { p in
            PhotoFullScreen(image: p.image)
        }
        .sheet(item: $packPick) { pick in
            NavigationStack {
                List(pick.marks) { pm in
                    Button {
                        selected = pm.id
                        packPick = nil
                        dragDelta = .zero
                        fillSize()
                    } label: {
                        HStack(spacing: 12) {
                            MarkBadgeIcon(mark: pm.mark, size: 22)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(project?.markTitle(pm.mark) ?? pm.mark.type.title)
                                    .foregroundStyle(.primary)
                                Text(packPlaceText(pm))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .navigationTitle(packTitle(pick.marks.count))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { packPick = nil } } }
            }
            .presentationDetents([.medium])
        }
    }

    private func packTitle(_ n: Int) -> String {
        let d = n % 10, h = n % 100
        let word = (d == 1 && h != 11) ? "метка"
            : ((2...4).contains(d) && !(12...14).contains(h)) ? "метки" : "меток"
        return "Здесь \(n) \(word)"
    }

    private func packPlaceText(_ pm: PlanMark) -> String {
        if pm.mark.onCeiling { return "Потолок" }
        if pm.mark.onFloor { return "Пол у стены" }
        return "\(Int((max(pm.height, 0) * 100).rounded())) см от пола"
    }

    private var footnote: String {
        // ничего не выбрано — подсказка уже в панели снизу
        guard let s = selected else { return "" }
        if let hit = mark(s) {
            return hit.1.mark.deleted ? "Метка убрана — её можно вернуть"
                : hit.1.mark.onCeiling ? "Тяните метку пальцем" : "Тяните метку вдоль стены"
        }
        return object(s) != nil ? "Тяните предмет пальцем" : ""
    }

    // MARK: - Данные

    /// План с учётом перетаскивания выбранного предмета или метки.
    private var shown: [PlanRoom] {
        guard dragDelta != .zero, let s = selected else { return rooms }
        return rooms.map { r in
            var r = r
            r.marks = r.marks.map { m -> PlanMark in
                guard m.id == s else { return m }
                var m = m
                let p = moved(m, by: dragDelta)
                m.base = m.base + m.u * CGFloat(p.along - m.along)
                m.along = p.along
                m.offset = p.offset
                m.point = m.base + m.inward * CGFloat(p.offset)
                return m
            }
            r.objects = r.objects.map { o in
                guard o.id == s else { return o }
                var o = o
                o.center = o.center + dragDelta
                return o
            }
            return r
        }
    }

    private func reload() {
        guard let p = project else { return }
        rooms = store.adjustedPlans(p).rooms
        fillSize()
    }

    private func opening(_ id: UUID) -> (PlanRoom, PlanRoom.Opening)? {
        for r in rooms { if let o = (r.openings + r.removedOpenings).first(where: { $0.id == id }) { return (r, o) } }
        return nil
    }

    private func object(_ id: UUID) -> PlanObject? {
        for r in rooms { if let o = (r.objects + r.removedObjects).first(where: { $0.id == id }) { return o } }
        return nil
    }

    private func mark(_ id: UUID) -> (PlanRoom, PlanMark)? {
        for r in rooms { if let m = r.marks.first(where: { $0.id == id }) { return (r, m) } }
        return nil
    }

    /// Куда встанет метка после сдвига пальцем на d (м плана): только вдоль своей стены,
    /// шаг 10 мм (у меток с размером — по краю). Свет на потолке двигается свободно: ещё и от стены.
    private func moved(_ pm: PlanMark, by d: CGPoint) -> (along: Double, offset: Double) {
        let half = pm.mark.isBox ? pm.mark.width / 2 : 0
        let raw = pm.along + Double(d.x * pm.u.x + d.y * pm.u.y)
        let lo = min(half, pm.wallLength / 2), hi = max(pm.wallLength - half, pm.wallLength / 2)
        let along = ((min(max(raw, lo), hi) - half) * 100).rounded() / 100 + half
        var offset = pm.offset
        if pm.mark.onCeiling {
            offset = ((max(pm.offset + Double(d.x * pm.inward.x + d.y * pm.inward.y), 0)) * 100).rounded() / 100
        }
        return (along, offset)
    }

    private func isRemoved(_ id: UUID) -> Bool {
        rooms.contains { r in r.removedOpenings.contains { $0.id == id } || r.removedObjects.contains { $0.id == id } }
    }

    private var objectEdit: ObjectEdit {
        guard let s = selected else { return ObjectEdit() }
        return project?.edits?.objects[s.uuidString] ?? ObjectEdit()
    }

    // MARK: - Действия

    private func tap(_ q: CGPoint, _ f: PlanFrame) {
        // метка или пачка важнее проёма и предмета: значок маленький.
        // Проём приоритетнее предмета: он тонкий, в него труднее попасть
        let hitMarks = f.marks(at: q, in: rooms)
        if hitMarks.count > 1 {
            packPick = PackPick(marks: hitMarks)
            return
        } else if let m = hitMarks.first {
            selected = m.id
        } else if let o = f.opening(at: q, in: rooms) {
            selected = o
        } else if let o = f.object(at: q, in: rooms) {
            selected = o
        } else {
            selected = nil
        }
        dragDelta = .zero
        fillSize()
    }

    private func setKind(_ code: String) {
        guard let s = selected, opening(s) != nil else { return }
        // вернули исходный тип — правку убираем
        // дверь между двумя обведёнными комнатами — одна: меняем обе её стороны (тест Т8-А п. 50)
        store.setOpeningEdits(projectId, openings: bothSides(s), code: code == originalKind(s) ? nil : code)
        reload()
    }

    /// Проём и он же в соседней комнате («Строится»).
    private func bothSides(_ id: UUID) -> [UUID] {
        guard let p = project else { return [id] }
        return PlanShared.sides(of: id, in: store.planRooms(p).map(\.1))
    }

    /// Тип проёма в скане или обводке (без правок).
    private func originalKind(_ id: UUID) -> String? {
        guard let p = project else { return nil }
        for (_, plan) in store.planRooms(p) {
            if let o = plan.openings.first(where: { $0.id == id }) { return o.kind.code }
        }
        return nil
    }

    private func updateObject(_ change: (inout ObjectEdit) -> Void) {
        guard let s = selected else { return }
        var e = objectEdit
        change(&e)
        store.setObjectEdit(projectId, object: s, edit: e == ObjectEdit() ? nil : e)
        reload()
    }

    /// Изменить выбранную метку (тип, «убрана», место). Метки лежат в объекте отдельно от правок скана.
    private func updateMark(_ change: (inout Mark) -> Void) {
        guard let s = selected, var m = project?.marks?.first(where: { $0.id == s }) else { return }
        change(&m)
        store.updateMark(projectId, m)
        reload()
    }

    private func commitMove(_ d: CGPoint) {
        dragDelta = .zero
        if let s = selected, let hit = mark(s) {
            // метка: итоговое место → масштаб скана; введённое рулеткой место стирается («по чертежу»)
            let pm = hit.1
            let p = moved(pm, by: d)
            guard abs(p.along - pm.along) > 0.0005 || abs(p.offset - pm.offset) > 0.0005 else { return }
            updateMark { m in
                m.along = p.along / pm.kAlong
                m.tape[MarkField.along.rawValue] = nil
                m.tape[MarkField.left.rawValue] = nil
                if m.onCeiling {
                    m.offset = p.offset / max(pm.scale, 0.001)
                    m.tape[MarkField.offset.rawValue] = nil
                }
                m.manual = true
                // место задано рукой — «далеко от стены» снимается
                m.farFromWall = false
            }
            return
        }
        updateObject { e in
            e.dx += Double(d.x)
            e.dz += Double(d.y)
        }
    }

    private func fillSize() {
        guard let s = selected, let o = object(s) else { sizeText = ["", "", ""]; return }
        sizeText = [o.width, o.depth, o.height].map { units.input(mm: Int(($0 * 1000).rounded())) }
    }

    private func applySize() {
        let v = sizeText.map { units.parse($0).map { Double($0) / 1000 } }
        updateObject { e in
            if let w = v[0] { e.width = w }
            if let d = v[1] { e.depth = d }
            if let h = v[2] { e.height = h }
        }
    }

    // MARK: - Панель снизу

    @ViewBuilder private var panel: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let s = selected, let hit = mark(s) {
                markPanel(hit.0, hit.1)
            } else if let s = selected, let hit = opening(s) {
                openingPanel(hit.0, hit.1)
            } else if let s = selected, let o = object(s) {
                objectPanel(o)
            } else if project?.isUnderConstruction == true {
                // 0.7.2 (тест Т6, п. 21): у «Строится» меток нет — и в подсказке о них ни слова
                Label("Нажмите на окно или дверь", systemImage: "hand.tap")
                    .font(.subheadline.weight(.semibold))
                Text("Любую правку можно вернуть.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else if project?.noFurniture == true {
                Label("Нажмите на окно, дверь или метку", systemImage: "hand.tap")
                    .font(.subheadline.weight(.semibold))
                Text("Лишнее окно — выберите его и нажмите «Стена». Скан не меняется: любую правку можно вернуть.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                Label("Нажмите на окно, дверь, предмет или метку", systemImage: "hand.tap")
                    .font(.subheadline.weight(.semibold))
                Text("Рамку приняли за окно — выберите её и нажмите «Стена». Скан не меняется: любую правку можно вернуть.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial)
        .task(id: selected) {
            guard let s = selected, let p = project else { return }
            let url = mark(s) != nil ? store.markPhotoURL(p, mark: s) : store.cropURL(p, opening: s)
            photo = (s, UIImage(contentsOfFile: url.path))
        }
    }

    private func markPanel(_ room: PlanRoom, _ pm: PlanMark) -> some View {
        let m = pm.mark
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Menu {
                    ForEach(MarkType.allCases) { t in
                        Button { updateMark { $0.setType(t) } } label: {
                            Label(t.title, systemImage: t.symbol())
                                .foregroundStyle(t.palette().wordLight)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: m.type.symbol(m.variant))
                            .foregroundStyle(m.palette.word(dark: colorScheme == .dark))
                        Text(project?.markTitle(m) ?? m.type.title).font(.headline)
                        Image(systemName: "chevron.up.chevron.down").font(.caption)
                    }
                }
                .disabled(m.deleted)
                Text(m.count > 1 ? "· блок из \(m.count) · \(room.name)" : "· \(room.name)")
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if m.deleted {
                    Button("Вернуть") { updateMark { $0.deleted = false } }
                } else {
                    Button(role: .destructive) { updateMark { $0.deleted = true } } label: {
                        Label("Удалить", systemImage: "trash")
                    }
                }
            }
            if !m.deleted {
                HStack(alignment: .top, spacing: 10) {
                    if photo?.id == m.id, let img = photo?.image {
                        Image(uiImage: img).resizable().scaledToFill()
                            .frame(width: 72, height: 56)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .onTapGesture { photoShown = MarkPhoto(id: m.id, image: img) }
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(room.wallTitle(pm.wall)).font(.subheadline)
                        markPlace(pm).font(.footnote).monospacedDigit()
                        if m.farFromWall {
                            Text("Стоит далеко от стены — проверьте место").font(.footnote).foregroundStyle(.orange)
                            Button("Место верное") { updateMark { $0.farFromWall = false } }
                                .font(.footnote.weight(.semibold))
                        }
                    }
                }
                if let wall = pm.wall {
                    Button { measure = MeasureTarget(room: room.id, wall: wall, mark: m.id) } label: {
                        Label("Размеры рулеткой", systemImage: "ruler")
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    /// «450 мм от левого угла · 300 мм от пола»; зелёным — то, что введено рулеткой.
    private func markPlace(_ pm: PlanMark) -> Text {
        let m = pm.mark
        let green = Color(red: 0.1, green: 0.55, blue: 0.2)
        func part(_ meters: Double, _ what: String, _ tape: Bool) -> Text {
            Text("\(units.format(meters: max(meters, 0))) \(units.short) \(what)")
                .foregroundColor(tape ? green : .secondary)
        }
        let dot = Text(" · ").foregroundColor(.secondary)
        let along = part(pm.left, m.isBox ? "от левого угла стены до левого края" : "от левого угла стены", pm.alongTape)
        if m.onCeiling || m.onFloor || m.type == .riser {
            return along + dot + part(pm.offset, "от стены", pm.offsetTape)
        }
        return along + dot + part(pm.bottom, m.isBox ? "от пола до низа" : "от пола", pm.heightTape)
    }

    private func openingPanel(_ room: PlanRoom, _ o: PlanRoom.Opening) -> some View {
        let removed = isRemoved(o.id)
        let current = removed ? "wall" : o.kind.code
        let size = "\(units.format(meters: o.width)) × \(units.format(meters: o.height)) \(units.short)"
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(removed ? "Здесь стена" : "\(o.kind.title) · \(room.name)").font(.headline)
                Spacer()
                Text(size).font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
            }
            if let p = project {
                let check = store.depthCheck(p, opening: o.id)
                HStack(alignment: .top, spacing: 10) {
                    if photo?.id == o.id, let img = photo?.image {
                        Image(uiImage: img).resizable().scaledToFit()
                            .frame(maxWidth: 120, maxHeight: 90)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                    if let check {
                        Text(DepthWording.summary(check)).font(.footnote)
                            .foregroundStyle(check.warning != nil ? Color.orange : Color.secondary)
                    }
                }
                if check?.warning != nil && !removed {
                    Button {
                        store.confirmOpening(projectId, opening: o.id)
                        reload()
                    } label: {
                        Label("Да, это \(o.kind == .window ? "окно" : o.kind == .door ? "дверь" : "проём")", systemImage: "checkmark.circle")
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            Text("Что здесь на самом деле?").font(.footnote).foregroundStyle(.secondary)
            Picker("Тип", selection: Binding(get: { current }, set: { setKind($0) })) {
                Text("Окно").tag("window")
                Text("Дверь").tag("door")
                Text("Проём").tag("opening")
                Text("Стена").tag("wall")
            }
            .pickerStyle(.segmented)
            if o.edited {
                Button(project?.isUnderConstruction == true ? "Вернуть как было" : "Вернуть как в скане") {
                    store.setOpeningEdits(projectId, openings: bothSides(o.id), code: nil)
                    reload()
                }
                .font(.footnote)
            }
        }
    }

    private func objectPanel(_ o: PlanObject) -> some View {
        let removed = isRemoved(o.id)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Menu {
                    ForEach(PlanObject.categories, id: \.self) { c in
                        Button(PlanObject.title(c)) { updateObject { $0.category = c } }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(o.title).font(.headline)
                        Image(systemName: "chevron.up.chevron.down").font(.caption)
                    }
                }
                .disabled(removed)
                Spacer()
                if removed {
                    Button("Вернуть") { updateObject { $0.deleted = false } }
                } else {
                    Button(role: .destructive) { updateObject { $0.deleted = true } } label: {
                        Label("Удалить", systemImage: "trash")
                    }
                }
            }
            if !removed {
                HStack(spacing: 8) {
                    sizeField("Ширина", 0)
                    sizeField("Глубина", 1)
                    sizeField("Высота", 2)
                }
                HStack {
                    Button { updateObject { $0.turn += .pi / 2 } } label: {
                        Label("Повернуть", systemImage: "rotate.right")
                    }
                    Spacer()
                    if o.edited {
                        Button("Как в скане") {
                            if let s = selected { store.setObjectEdit(projectId, object: s, edit: nil) }
                            reload()
                        }
                    }
                }
                .font(.subheadline)
                Text("Передвинуть — тяните предмет пальцем на плане.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Готово") {
                    applySize()
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }
            }
        }
    }

    private func sizeField(_ title: String, _ i: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(title), \(units.short)").font(.caption2).foregroundStyle(.secondary)
            TextField(title, text: $sizeText[i])
                .keyboardType(.decimalPad)
                .textFieldStyle(.roundedBorder)
                .monospacedDigit()
        }
    }
}
