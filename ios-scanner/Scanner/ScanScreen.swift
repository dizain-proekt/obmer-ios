import SwiftUI
import UIKit

/// Экран обмера: камера RoomPlan на весь экран, поверх — наши элементы.
/// Внизу по центру остаётся мини-модель Apple: ничего туда не ставим.
struct ScanScreen: View {
    @StateObject private var model: ScanViewModel
    @AppStorage("units") private var units: Units = .mm
    @State private var mapExpanded = false
    @State private var askName: RoomType?
    @State private var renaming: RoomEntry?
    @State private var nameText = ""
    @State private var confirmCancel = false
    @State private var confirmCloseWithKept = false
    @State private var confirmStale = false
    @State private var heatInfo = false
    /// Своё название нового помещения спросили сразу при входе — после «Готово» начать его съёмку.
    @State private var autoStartAdded = false
    @State private var show3D: Scene3DItem?
    @State private var busy3D = false
    @State private var showPlan = false
    /// «Переснять помещение?» — если у помещения есть метки или замеры рулеткой, они удалятся вместе со сканом.
    @State private var confirmRescan: RescanAsk?

    /// «Удалить помещение?» — спрашиваем, если вместе с ним пропадут метки или замеры рулеткой.
    @State private var confirmDelete: DeleteAsk?

    private struct DeleteAsk {
        let id: UUID
        let name: String
        let marks: Int
        let measures: Int
    }

    private struct RescanAsk: Identifiable {
        let id: UUID
        let marks: Int
        let measures: Int
        /// true — «Переснять» на карточке «Готово», false — «Переснять: …» в шторке.
        let last: Bool
    }

    /// Помещение, которое надо сразу начать снимать (нажали «не снято» на экране объекта).
    @State private var pendingStart: UUID?

    /// Выбор сделан до камеры («Что сделать?» на экране объекта): старые помещения сбросить без алерта.
    private let resetStale: Bool
    /// «Добавить новое помещение»: добавить такое и сразу снимать.
    private let addType: RoomType?

    init(project: ScanProject, store: ProjectStore, select: UUID? = nil, autoStart: Bool = false,
         resetStale: Bool = false, addType: RoomType? = nil, onClose: @escaping () -> Void) {
        // Модель создаётся один раз за показ экрана (StateObject берёт выражение лениво).
        _model = StateObject(wrappedValue: ScanViewModel(project: project, store: store, select: select, onClose: onClose))
        _pendingStart = State(initialValue: autoStart ? select : nil)
        self.resetStale = resetStale
        self.addType = addType
    }

    /// После сброса старых помещений: добавить новое (если выбрали) и начать съёмку.
    private func afterStale() {
        if let t = addType {
            if t == .other {
                nameText = ""
                askName = t
                autoStartAdded = true
                return
            }
            model.addRoom(t)
            pendingStart = model.selectedRoomId
        }
        startPending()
    }

    /// Сразу снять помещение, выбранное на экране объекта (после вопроса о старых помещениях, если он был).
    private func startPending() {
        guard let id = pendingStart else { return }
        pendingStart = nil
        guard model.project.room(id)?.status == .notScanned else { return }
        model.selectedRoomId = id
        let ties = model.roomTies(id)
        guard ties.marks + ties.measures == 0 else { return }
        Task { @MainActor in
            // камера должна успеть встать на экран
            try? await Task.sleep(nanoseconds: 400_000_000)
            model.startScan()
        }
    }

    var body: some View {
        ZStack {
            CaptureHost(controller: model.capture).ignoresSafeArea()

            // касание камеры ставит метку — только в режиме меток; слой лежит под всеми кнопками
            if model.phase == .scanning && model.markMode {
                MarkTapLayer(model: model, mapExpanded: mapExpanded)
            }

            VStack(spacing: 8) {
                topBar
                HStack(alignment: .top) {
                    Spacer()
                    miniMap
                }
                Spacer()
                bottom
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            if model.phase == .scanning {
                // в режиме меток «Комната готова» спрятана; также не показываем её, пока не снята ни одна стена
                if !model.markMode && !(model.livePlan?.walls.isEmpty ?? true) { doneButton }
                MarkControls(model: model, mapExpanded: mapExpanded)
            }
            if model.phase == .processing || model.phase == .starting {
                processing
            }
        }
        .statusBarHidden(model.phase == .scanning)
        .onAppear {
            // Экран не гаснет во время обмера: блокировка сбивает положение телефона.
            UIApplication.shared.isIdleTimerDisabled = true
            // без алерта «Телефон будет нагреваться» (0.6.2): о нагреве скажет градусник, когда он правда появится
            // выбор «что снимать» сделан до камеры — сбрасываем без алерта; старый алерт — только запасной путь
            if model.staleRooms.isEmpty {
                afterStale()
            } else if resetStale {
                model.resetStaleRooms()
                afterStale()
            } else {
                confirmStale = true
            }
        }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .alert("Помещения из прошлого раза", isPresented: $confirmStale) {
            Button("Переснять их заново", role: .destructive) {
                model.resetStaleRooms()
                startPending()
            }
            Button("Назад", role: .cancel) { model.close() }
        } message: {
            Text(staleText)
        }
        .alert("Переснять помещение?",
               isPresented: Binding(get: { confirmRescan != nil }, set: { if !$0 { confirmRescan = nil } })) {
            Button("Переснять", role: .destructive) {
                let ask = confirmRescan
                confirmRescan = nil
                if ask?.last == true { model.rescanLast() } else { model.startScan() }
            }
            Button("Отмена", role: .cancel) { confirmRescan = nil }
        } message: {
            Text(rescanText)
        }
        .alert(WarmPhone.title(model.heat), isPresented: $heatInfo) {
            Button("Понятно", role: .cancel) {}
        } message: {
            Text(WarmPhone.message(model.heat))
        }
        .alert("Остались несохранённые метки", isPresented: $confirmCloseWithKept) {
            Button("Выйти без меток", role: .destructive) { model.close() }
            Button("Остаться", role: .cancel) { model.selectKeptRoom() }
        } message: {
            Text(keptCloseText)
        }
        .alert("Отменить помещение?", isPresented: $confirmCancel) {
            Button("Отменить съёмку", role: .destructive) { model.cancelRoom() }
            Button("Продолжить", role: .cancel) {}
        } message: {
            Text(model.roomMarks.isEmpty ? "Снятое в этом помещении не сохранится."
                 : "Снятое в этом помещении и поставленные метки (\(model.roomMarks.count)) не сохранятся.")
        }
        .alert(askName == nil ? "Название помещения" : "Новое помещение",
               isPresented: Binding(get: { askName != nil || renaming != nil },
                                    set: { if !$0 { askName = nil; renaming = nil } })) {
            TextField("Например, Детская", text: $nameText)
            Button("Готово") {
                if let t = askName {
                    model.addRoom(t, name: nameText)
                    if autoStartAdded {
                        autoStartAdded = false
                        pendingStart = model.selectedRoomId
                        startPending()
                    }
                }
                if let r = renaming { model.rename(r.id, to: nameText) }
                askName = nil
                renaming = nil
            }
            Button("Отмена", role: .cancel) { askName = nil; renaming = nil; autoStartAdded = false }
        }
        .alert("Ошибка", isPresented: Binding(get: { model.errorText != nil }, set: { if !$0 { model.errorText = nil } })) {
            Button("Понятно", role: .cancel) {}
        } message: {
            Text(model.errorText ?? "")
        }
        .sheet(item: $show3D) { item in
            ModelPreview(model: item.model)
        }
        .sheet(isPresented: $showPlan) {
            PlanFullScreen(title: model.project.title, rooms: model.sessionPlans)
        }
    }

    // MARK: - Верх: закрыть, подсказка

    private var topBar: some View {
        HStack(alignment: .top, spacing: 10) {
            Button {
                if model.phase == .scanning { confirmCancel = true } else { requestClose() }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 17, weight: .bold))
                    .frame(width: 44, height: 44)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .dimWhenDisabled()
            .disabled(model.phase == .processing || model.phase == .starting)

            if model.phase == .scanning {
                VStack(alignment: .leading, spacing: 4) {
                    Text((model.scanningRoom?.name ?? "") + (model.markMode ? " · меток \(model.roomMarks.count)" : ""))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.9))
                    // в режиме меток синей подсказки нет — показываем только критические предупреждения
                    if model.markMode {
                        if let h = model.hint, h.serious { hintPlaque(h) }
                    } else {
                        hintView
                    }
                }
            }
            Spacer(minLength: 0)
            // градусник виден и в списке помещений; нажатие — короткое пояснение вместо плашки
            if model.heat > 0 {
                Button { heatInfo = true } label: { HeatBadge(level: model.heat) }
            }
        }
        .foregroundStyle(.white)
        .padding(.top, 4)
    }

    @ViewBuilder private var hintView: some View {
        if let h = model.hint, h.serious || !model.appleHintActive {
            hintPlaque(h)
        } else if !model.appleHintActive {
            Text("Медленно обведите камерой стены, углы, окна и двери")
                .font(.subheadline)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func hintPlaque(_ h: ScanHint) -> some View {
        Label(h.text, systemImage: h.symbol)
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(h.serious ? Color.red.opacity(0.85) : Color.orange.opacity(0.85),
                        in: RoundedRectangle(cornerRadius: 12))
            .transition(.opacity)
    }

    // MARK: - Мини-карта квартиры справа сверху

    @ViewBuilder private var miniMap: some View {
        let hasPlan = !model.sessionPlans.isEmpty || model.livePlan != nil
        if hasPlan && model.phase != .hub {
            let side: CGFloat = mapExpanded ? 320 : 130
            PlanCanvasView(rooms: model.sessionPlans, live: model.livePlan,
                           highlight: model.scanningRoom?.id ?? model.lastRoomId,
                           device: model.device, showLabels: mapExpanded,
                           showLengths: mapExpanded, units: units, dark: true,
                           dots: model.roomMarkDots)
                .frame(width: side, height: side)
                .background(.black.opacity(mapExpanded ? 0.85 : 0.35), in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.4), lineWidth: 1))
                .opacity(mapExpanded ? 1 : 0.75)
                .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { mapExpanded.toggle() } }
                .accessibilityLabel("План квартиры, нажмите, чтобы увеличить")
        }
    }

    // MARK: - Кнопка «Комната готова» — справа внизу, ниже системных подсказок RoomPlan и под «Метками»

    private var doneButton: some View {
        Button {
            model.finishRoom()
        } label: {
            VStack(spacing: 4) {
                Image(systemName: "checkmark").font(.system(size: 22, weight: .bold))
                Text("Комната\nготова").font(.caption2.weight(.bold)).multilineTextAlignment(.center)
            }
            .foregroundStyle(.white)
            .frame(width: 84, height: 82)
            .background(Color.green, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(.white.opacity(0.35), lineWidth: 1))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .padding(.trailing, 12)
        .padding(.bottom, 44)
        .ignoresSafeArea()
    }

    private var processing: some View {
        VStack(spacing: 12) {
            ProgressView().controlSize(.large).tint(.white)
            Text(model.phase == .starting ? "Запускаю камеру…" : "Обрабатываю «\(model.scanningRoom?.name ?? "помещение")»…")
                .font(.headline)
        }
        .foregroundStyle(.white)
        .padding(28)
        .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 20))
    }

    // MARK: - Низ: шторка или карточка

    @ViewBuilder private var bottom: some View {
        switch model.phase {
        case .hub: hub
        case .roomDone: doneCard
        default: EmptyView()
        }
    }

    /// Карточка «{Комната} готова»: площадь, высота и метки одной строкой, план, замечания, две кнопки.
    private var doneCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            let room = model.lastRoom
            let warn = room?.status == .warning
            HStack(spacing: 12) {
                Image(systemName: warn ? "exclamationmark.triangle.fill" : "checkmark")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(warn ? Color.orange : Color.green, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text("Готово: \(room?.name ?? "помещение")")
                        .font(.title3.weight(.bold)).lineLimit(1)
                    Text(doneLine(room)).font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer(minLength: 0)
            }
            if let id = room?.id, let plan = model.plans[id] {
                PlanCanvasView(rooms: [plan], showLabels: true, showLengths: true, units: units)
                    .frame(height: 190)
                    .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            let w = notes(room)
            if !w.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(w.enumerated()), id: \.offset) {
                        Label($0.element, systemImage: "exclamationmark.circle").font(.footnote)
                    }
                    Text("Можно уточнить позже в «Рулетке» и «Правке»").font(.caption).foregroundStyle(.secondary)
                }
                .foregroundStyle(.orange)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            HStack(spacing: 10) {
                Button {
                    if let id = room?.id {
                        let ties = model.roomTies(id)
                        if ties.marks + ties.measures > 0 {
                            confirmRescan = RescanAsk(id: id, marks: ties.marks, measures: ties.measures, last: true)
                        } else {
                            model.rescanLast()
                        }
                    } else {
                        model.rescanLast()
                    }
                } label: {
                    Label("Переснять", systemImage: "arrow.counterclockwise")
                }
                .buttonStyle(SecondaryButtonStyle())
                Button { model.next() } label: {
                    Label("Дальше", systemImage: "arrow.right")
                }
                .buttonStyle(PrimaryButtonStyle())
            }
        }
        .padding(16)
        .glass(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    /// «9,2 м² · потолок 2,58 м · 8 меток».
    private func doneLine(_ room: RoomEntry?) -> String {
        guard let room else { return "" }
        var parts: [String] = []
        if let plan = model.plans[room.id] {
            if plan.area > 0 { parts.append(areaText(plan.area)) }
            if !plan.heightText.isEmpty { parts.append(plan.heightText) }
        }
        let marks = model.project.markCounts(room: room.id).map(\.count).reduce(0, +)
        parts.append(marks > 0 ? plural(marks, "метка", "метки", "меток") : "меток нет")
        return parts.joined(separator: " · ")
    }

    /// Замечания к снятому помещению: скан, вопросы LiDAR по окнам, метки далеко от стены.
    private func notes(_ room: RoomEntry?) -> [String] {
        guard let room else { return [] }
        var list = room.warnings
        list += model.project.depthQuestions(room).map(\.text)
        list += model.project.farMarks(room: room.id).map(\.text)
        return list
    }

    // MARK: - Шторка «Помещения»

    private var hub: some View {
        VStack(alignment: .leading, spacing: 12) {
            let total = model.project.rooms.count
            let done = model.project.scannedCount
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(model.project.title).font(.headline).lineLimit(1)
                    Text(total == 0 ? "Добавьте помещения кнопкой «Комната»"
                                    : "Снято \(done) из \(plural(total, "помещения", "помещений", "помещений"))")
                        .font(.caption).foregroundStyle(.secondary)
                    if total > 0 {
                        ProgressView(value: Double(done), total: Double(total))
                            .tint(done == total ? Color.green : Color.accentColor)
                    }
                }
                Spacer(minLength: 4)
                if !model.sessionPlans.isEmpty {
                    Button { open3D() } label: {
                        if busy3D { ProgressView() } else { Text("3D").font(.subheadline.weight(.semibold)) }
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .dimWhenDisabled()
                    .disabled(busy3D)
                }
                addMenu
            }

            if !model.sessionPlans.isEmpty {
                PlanCanvasView(rooms: model.sessionPlans, highlight: model.selectedRoomId,
                               device: model.device, showLabels: true, showLengths: false, units: units)
                    .frame(height: 140)
                    .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.caption.weight(.bold)).padding(6)
                            .background(.thinMaterial, in: Circle()).padding(6)
                    }
                    .onTapGesture { showPlan = true }
                    .accessibilityLabel("План с размерами, нажмите, чтобы открыть")
            }

            ScrollView {
                VStack(spacing: 6) {
                    ForEach(model.project.rooms) { r in roomRow(r) }
                }
            }
            .frame(maxHeight: model.sessionPlans.isEmpty ? 250 : 170)
            .alert("Удалить помещение «\(confirmDelete?.name ?? "")»?",
                   isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
                Button("Удалить", role: .destructive) {
                    let ask = confirmDelete
                    confirmDelete = nil
                    if let ask { model.deleteRoom(ask.id) }
                }
                Button("Отмена", role: .cancel) { confirmDelete = nil }
            } message: {
                Text(deleteText)
            }

            // снятое помещение выбрано — его можно переснять (неснятые снимаются кнопкой «Снять» в строке)
            if let r = model.selectedRoom, r.status != .notScanned {
                Button { start(r) } label: {
                    Label("Переснять: \(r.name)", systemImage: "arrow.counterclockwise").lineLimit(1)
                }
                .buttonStyle(SecondaryButtonStyle())
            }

            if done > 0 {
                Button { requestClose() } label: {
                    Label("Завершить и открыть план", systemImage: "checkmark")
                }
                .buttonStyle(PrimaryButtonStyle(tint: .green))
            } else {
                Button { requestClose() } label: {
                    Text("Выйти").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .glass(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    /// Начать съёмку помещения; если у него есть метки или замеры — сначала спросить (они удалятся).
    private func start(_ r: RoomEntry) {
        model.selectedRoomId = r.id
        let ties = model.roomTies(r.id)
        if ties.marks + ties.measures > 0 {
            confirmRescan = RescanAsk(id: r.id, marks: ties.marks, measures: ties.measures, last: false)
        } else {
            model.startScan()
        }
    }

    /// Выход из обмера: если после сбоя остались отложенные метки — сначала спросить.
    private func requestClose() {
        if model.keptMarksCount > 0 {
            confirmCloseWithKept = true
        } else {
            model.close()
        }
    }

    /// Текст вопроса при выходе из обмера с отложенными после сбоя метками.
    private var keptCloseText: String {
        let rooms = model.keptMarksRoomNames.joined(separator: ", ")
        let whereText = rooms.isEmpty ? "" : " (\(rooms))"
        return "После сбоя сохранены метки (\(model.keptMarksCount))\(whereText). Если выйти сейчас, они пропадут — после выхода телефон начнёт новую систему координат.\n\nЧтобы сохранить их, останьтесь и переснимите помещение."
    }

    /// Что пропадёт при пересъёмке помещения — текст вопроса «Переснять помещение?».
    private var rescanText: String {
        guard let ask = confirmRescan else { return "" }
        var parts: [String] = []
        if ask.marks > 0 { parts.append("метки (\(ask.marks))") }
        if ask.measures > 0 { parts.append("замеры рулеткой (\(ask.measures))") }
        return "Вместе со старым сканом удалятся " + parts.joined(separator: " и ") + " этого помещения."
    }

    /// Текст вопроса «Помещения из прошлого раза»: что переснимать и что пропадёт вместе со сканами.
    private var staleText: String {
        let names = model.staleRooms.map(\.name).joined(separator: ", ")
        var text = "Снято раньше: \(names). После выхода из съёмки телефон не узнаёт квартиру: новые помещения не совпадут со старыми. Чтобы план сошёлся, старые помещения нужно снять заново."
        var parts: [String] = []
        if model.staleMarkCount > 0 { parts.append("метки (\(model.staleMarkCount))") }
        if model.staleMeasureCount > 0 { parts.append("замеры рулеткой (\(model.staleMeasureCount))") }
        if !parts.isEmpty { text += "\n\nВместе со старыми сканами удалятся " + parts.joined(separator: " и ") + " этих помещений." }
        return text
    }

    /// Что пропадёт вместе с помещением — текст вопроса «Удалить помещение?».
    private var deleteText: String {
        guard let ask = confirmDelete else { return "" }
        var parts: [String] = []
        if ask.marks > 0 { parts.append("метки (\(ask.marks))") }
        if ask.measures > 0 { parts.append("замеры рулеткой (\(ask.measures))") }
        return "Вместе с помещением удалятся " + parts.joined(separator: " и ") + ". Отменить нельзя."
    }

    /// «Удалить» в меню помещения: есть метки или замеры — сначала спросить.
    private func askDelete(_ r: RoomEntry) {
        let ties = model.roomTies(r.id)
        if ties.marks + ties.measures > 0 {
            confirmDelete = DeleteAsk(id: r.id, name: r.name, marks: ties.marks, measures: ties.measures)
        } else {
            model.deleteRoom(r.id)
        }
    }

    /// Строка помещения: неснятое снимается кнопкой «Снять» в одно касание, снятое показывает площадь.
    private func roomRow(_ r: RoomEntry) -> some View {
        let selected = r.id == model.selectedRoomId
        return HStack(spacing: 10) {
            RoomBadge(type: r.type, on: r.status != .notScanned, side: 30)
            Text(r.name).lineLimit(1)
            Spacer(minLength: 4)
            if r.status == .notScanned {
                Button { start(r) } label: {
                    Text("Снять").font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14).padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
            } else {
                statusBadge(r)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(selected ? Color.accentColor.opacity(0.14) : Color(.secondarySystemBackground).opacity(0.8),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(selected ? Color.accentColor : .clear, lineWidth: 1.5))
        .contentShape(Rectangle())
        .onTapGesture { model.selectedRoomId = r.id }
        .contextMenu {
            Button { nameText = r.name; renaming = r } label: { Label("Переименовать", systemImage: "pencil") }
            Button(role: .destructive) { askDelete(r) } label: { Label("Удалить", systemImage: "trash") }
        }
    }

    @ViewBuilder private func statusBadge(_ r: RoomEntry) -> some View {
        let area = model.plans[r.id].map { areaText($0.area) }
        switch r.status {
        case .notScanned:
            Text("не снято").font(.caption).foregroundStyle(.secondary)
        case .scanned:
            Label(area ?? "снято", systemImage: "checkmark.circle.fill").font(.caption.weight(.semibold))
                .foregroundStyle(.green).monospacedDigit()
        case .warning:
            Label(area ?? "замечания", systemImage: "exclamationmark.triangle.fill").font(.caption.weight(.semibold))
                .foregroundStyle(.orange).monospacedDigit()
        }
    }

    private var addMenu: some View {
        Menu {
            ForEach(RoomType.menu) { t in
                Button {
                    if t == .other {
                        nameText = ""
                        askName = t
                    } else {
                        model.addRoom(t)
                    }
                } label: { Label { Text(t.title) } icon: { RoomIcon(type: t) } }
            }
        } label: {
            Label("Комната", systemImage: "plus").font(.subheadline.weight(.semibold))
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
    }

    /// 3D — та же своя модель, что на экране объекта (с замерами и правками).
    private func open3D() {
        busy3D = true
        Task {
            defer { busy3D = false }
            let p = model.store.projects.first { $0.id == model.project.id } ?? model.project
            if let m = model.store.scene3D(p) {
                show3D = Scene3DItem(model: m)
            } else {
                model.errorText = "Ещё ни одно помещение не снято"
            }
        }
    }
}

extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}
