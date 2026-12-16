import SceneKit
import SwiftUI
import UIKit

/// Результат обмера: план сверху, помещения, 3D и отправка на компьютер.
struct ProjectView: View {
    @EnvironmentObject private var store: ProjectStore
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("units") private var units: Units = .mm
    @AppStorage("showFurniture") private var showFurniture = true
    let projectId: UUID
    @EnvironmentObject private var router: Router

    @State private var plans: [PlanRoom] = []
    /// Экран съёмки открывается по значению (item:): какое помещение сразу снимать.
    @State private var scanStart: ScanStart?
    /// «Что сделать?» перед камерой, если в объекте уже есть снятые помещения (тест Т3: алерт поверх камеры пугал).
    @State private var scanAsk: ScanAsk?
    /// Второй шаг «Добавить новое помещение» — какое.
    @State private var chooseNewType = false
    @State private var busy = false
    @State private var show3D: Scene3DItem?
    /// Единый экран плана (Просмотр | Рулетка | Правка). Открывается по значению (item:), а не по флагу —
    /// иначе при первом показе виден старый фокус.
    @State private var planTarget: PlanTarget?
    @State private var chooseFormats = false
    @State private var share: [URL]?
    @State private var summary: String?
    @State private var scaleWalls = 0
    @State private var errorText: String?
    @State private var showAttention = false
    @State private var pendingAttention: AttentionGo?
    @State private var showPlanSource = false
    @State private var devPlanFlow: DevPlanFlowStart?
    /// Экран обрезки/обводки действительно показан (сообщает сам поток) — для проверки автооткрытия.
    @State private var devPlanFlowShown = false
    @State private var showSourcePhoto: SourcePlanPhoto?
    /// «Заменить план застройщика…» — с подтверждением «Обводку придётся сделать заново» (0.7.2).
    @State private var askReplacePlan = false
    /// «Заменить план» нажали на экране обводки — спрашиваем, когда он закроется.
    @State private var replaceAfterFlow = false
    /// Обводка изменилась, план ещё пересчитываем: прежние цифры не показываем (ревью 0.7.4, п. 11).
    @State private var recalculating = false
    /// Шаг, открытый касанием кружка; nil — тот, на котором остановились.
    @State private var pickedStep: PathStep?
    @State private var progress = ProjectStore.Progress()
    @State private var showName = false
    /// План застройщика, пока комнат ещё нет.
    @State private var sourceThumb: UIImage?
    @AppStorage("hideChecklist") private var hideChecklist = false
    /// «Вышло 24,1 м², на плане 27,2. Отправить?»
    @State private var sendQuestion: String?
    @AppStorage("exportFormats") private var storedFormats = ExportFormat.defaults.map(\.rawValue).sorted().joined(separator: ",")

    private var project: ScanProject? { store.projects.first { $0.id == projectId } }

    private var screen: some View {
        Group {
            if let p = project {
                content(p)
            } else {
                Text("Объект не найден").foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Объект")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            reload()
            openCamera(router.camera)
        }
        .onChange(of: router.camera) { _, c in openCamera(c) }
        .onChange(of: router.flowClosed) { _, _ in recalculate() }
        .onChange(of: router.replacePlan) { _, id in
            guard id == projectId else { return }
            router.replacePlan = nil
            askReplacePlan = true
        }
        .onChange(of: project) { _, p in
            if let p { progress = store.progress(p) }
        }
    }

    /// Обводка плана и съёмка. Показы разложены на части: одной цепочкой компилятор её не вытягивает.
    private var withCamera: some View {
        screen
        .sheet(isPresented: $showName) {
            NameView(title: project?.title ?? "", client: project?.client ?? "") { t, c in
                store.rename(projectId, title: t, client: c)
            }
        }
        .sheet(isPresented: $showPlanSource) {
            DevPlanSourceSheet(projectId: projectId) {
                openDevPlanFlow(.crop)
            }
            .presentationDetents([.medium, .large])
        }
        .fullScreenCover(item: $devPlanFlow, onDismiss: {
            devPlanFlowShown = false
            recalculate()
            // экран обводки уже закрыт — второй показ не столкнётся с анимацией закрытия
            if replaceAfterFlow {
                replaceAfterFlow = false
                askReplacePlan = true
            }
        }) { item in
            DevPlanFlow(projectId: projectId, initialStep: item.step, focus: item.focus,
                        onReplacePlan: { replaceAfterFlow = true },
                        onShown: { devPlanFlowShown = true; recalculating = true; pickedStep = nil })
        }
        .confirmationDialog("Обводку придётся сделать заново", isPresented: $askReplacePlan,
                            titleVisibility: .visible) {
            Button("Заменить план", role: .destructive) { showPlanSource = true }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text(replaceMessage)
        }
        .fullScreenCover(item: $showSourcePhoto) { item in
            PhotoFullScreen(image: item.image)
        }
        .fullScreenCover(item: $scanStart, onDismiss: { pickedStep = nil; reload() }) { start in
            if let p = project {
                ScanScreen(project: p, store: store, select: start.room, autoStart: start.room != nil,
                           resetStale: start.resetStale, addType: start.addType) { scanStart = nil }
            }
        }
        .confirmationDialog("Что сделать?",
                            isPresented: Binding(get: { scanAsk != nil }, set: { if !$0 { scanAsk = nil } }),
                            titleVisibility: .visible, presenting: scanAsk) { ask in
            scanChoices(ask)
        } message: { _ in
            Text(project.map(staleMessage) ?? "")
        }
        .sheet(isPresented: $chooseNewType) {
            NavigationStack {
                ScrollView {
                    RoomTypeGrid(onPick: { t in
                        chooseNewType = false
                        openScan(ScanStart(resetStale: true, addType: t))
                    })
                    .padding(16)
                }
                .navigationTitle("Что это за помещение?")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Отмена") { chooseNewType = false } } }
            }
            .presentationDetents([.height(450), .large])
        }
    }

    var body: some View {
        withCamera
        .sheet(item: $show3D) { item in ModelPreview(model: item.model) }
        .fullScreenCover(item: $planTarget, onDismiss: reload) { t in
            PlanWorkspace(projectId: projectId, target: t)
                .onAppear { pickedStep = nil }
        }
        .alert(sendQuestion ?? "", isPresented: Binding(get: { sendQuestion != nil }, set: { if !$0 { sendQuestion = nil } })) {
            Button("Вернуться к обводке") { devPlanFlow = DevPlanFlowStart(step: .trace) }
            Button("Отправить") { chooseFormats = true }
            Button("Отмена", role: .cancel) {}
        }
        .sheet(isPresented: $chooseFormats) {
            let isUC = project?.isUnderConstruction == true
            ExportFormatsSheet(isUnderConstruction: isUC, noFurniture: project?.noFurniture == true,
                               sourcePlanHint: isUC ? sourcePlanSizeHint(project) : nil) { formats, furniture, includeSource in
                chooseFormats = false
                if let p = project { sendToPC(p, formats, furniture: furniture, includeSourcePlan: includeSource) }
            }
        }
        .sheet(isPresented: Binding(get: { share != nil }, set: { if !$0 { share = nil } })) {
            ActivityView(items: share ?? [])
        }
        .alert("Ошибка", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
            Button("Понятно", role: .cancel) {}
        } message: { Text(errorText ?? "") }
    }

    // MARK: - Дашборд объекта (0.6.2)

    private func content(_ p: ScanProject) -> some View {
        ScrollView {
            VStack(spacing: 14) {
                header(p)
                hero(p)
                let items = attention(p)
                if !items.isEmpty { attentionBanner(items) }
                if !p.summerQuestion.isEmpty { summerCard(p) }
                pathCard(p)
                tiles(p)
                if !p.rooms.isEmpty { roomsCard(p) }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 24)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .toolbar {
            // имя и режим — крупно на экране; в шапке только кнопки
            ToolbarItem(placement: .principal) { Text("").accessibilityHidden(true) }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { requestSend() } label: { Image(systemName: "square.and.arrow.up") }
                    .disabled(plans.isEmpty || busy)
                    .accessibilityLabel("Отправить")
                aboutMenu(p)
            }
        }
        .sheet(isPresented: $showAttention, onDismiss: {
            if let a = pendingAttention { pendingAttention = nil; go(a) }
        }) {
            attentionSheet(p)
        }
    }

    /// Имя и режим; касание — переименовать.
    private func header(_ p: ScanProject) -> some View {
        Button { showName = true } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(p.title).font(.title.weight(.heavy)).foregroundStyle(.primary)
                        .lineLimit(2).minimumScaleFactor(0.7).multilineTextAlignment(.leading)
                    Image(systemName: "pencil").font(.subheadline.weight(.semibold)).foregroundStyle(Color.accentColor)
                }
                Text(p.kind.shortTitle + (p.isUnderConstruction ? " · по плану застройщика" : "") + (p.client.isEmpty ? "" : " · " + p.client))
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(p.title), \(p.kind.shortTitle)")
        .accessibilityHint("Нажмите, чтобы переименовать")
        .accessibilityIdentifier("project.name")
    }

    /// Карточка плана: чертёж (касание — на весь экран) и две-три цифры.
    private func hero(_ p: ScanProject) -> some View {
        let wait = recalculating || (plans.isEmpty && p.isUnderConstruction && !p.rooms.isEmpty && (p.devPlan?.scale?.mmPerPx ?? 0) > 0)
        return VStack(spacing: 0) {
            ZStack {
                if wait {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("Строю план…").font(.subheadline).foregroundStyle(.secondary)
                    }
                } else if plans.isEmpty {
                    if p.isUnderConstruction, let img = sourceThumb {
                        // план выбран, комнат ещё нет — показываем сам план
                        Image(uiImage: img).resizable().scaledToFit().padding(10)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color.white)
                            .accessibilityLabel("План застройщика")
                    } else {
                        VStack(spacing: 8) {
                            Image(systemName: "square.split.bottomrightquarter")
                                .font(.system(size: 40, weight: .light))
                                .foregroundStyle(.tertiary)
                            Text(p.isUnderConstruction ? "Здесь будет план" : "План появится после первой комнаты")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                } else {
                    // «Строится»: в миниатюре — имена и площади; размеры стен — на весь экран
                    PlanCanvasView(rooms: plans, showLabels: true, showLengths: !p.isUnderConstruction, units: units,
                                   showFurniture: showFurniture && !p.noFurniture)
                        .contentShape(Rectangle())
                        .onTapGesture { planTarget = PlanTarget(mode: .view) }
                        .accessibilityElement()
                        .accessibilityLabel("План на весь экран")
                        .accessibilityAddTraits(.isButton)
                        .accessibilityIdentifier("project.plan")
                        .overlay(alignment: .topTrailing) {
                            heroButton("arrow.up.left.and.arrow.down.right", label: "Открыть план") { planTarget = PlanTarget(mode: .view) }
                                .padding(4)
                        }
                }
                if busy {
                    ProgressView("Собираю квартиру…")
                        .padding(14)
                        .glass(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .environment(\.colorScheme, .light)
                }
            }
            .frame(height: 230)
            .frame(maxWidth: .infinity)
            .background(Color(.systemBackground))

            Divider()
            metrics(p, wait).padding(.vertical, 12)

            if p.isUnderConstruction, let dp = p.devPlan, !plans.isEmpty, !wait {
                Divider()
                planCheck(p, dp)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Color(.secondarySystemGroupedBackground))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .card(radius: 20)
    }

    /// Две-три цифры под планом. Первая — та же, что в списке объектов.
    private func metrics(_ p: ScanProject, _ wait: Bool) -> some View {
        let area = p.apartmentArea(plans), empty = plans.isEmpty || wait
        return HStack(spacing: 0) {
            if p.isUnderConstruction {
                let left = progress.undone.count, t = p.planTotals(plans)
                if left > 0, let t {
                    MetricView(value: empty ? "—" : areaText(t.got), label: "из \(TraceText.m2(t.want)) по плану")
                    Divider().frame(height: 30)
                    MetricView(value: "\(p.rooms.count) из \(p.rooms.count + left)", label: "помещений")
                } else {
                    MetricView(value: empty ? "—" : areaText(area.total), label: area.hasSummer ? area.withWord : "площадь")
                    Divider().frame(height: 30)
                    if area.hasSummer {
                        MetricView(value: empty ? "—" : areaText(area.rooms), label: "без " + area.withoutWord)
                        Divider().frame(height: 30)
                    }
                    MetricView(value: p.hasDraftRooms ? "\(p.scannedCount) из \(p.rooms.count)" : "\(p.rooms.count)",
                               label: p.hasDraftRooms ? "помещений" : plural(p.rooms.count, "помещение", "помещения", "помещений")
                                .replacingOccurrences(of: "\(p.rooms.count) ", with: ""))
                }
            } else {
                MetricView(value: empty ? "—" : areaText(area.rooms),
                           label: area.hasSummer ? "\(area.withWord) \(areaText(area.total))" : "площадь")
                Divider().frame(height: 30)
                MetricView(value: "\(p.scannedCount) из \(p.rooms.count)", label: "помещений")
                Divider().frame(height: 30)
                if p.kind == .newBuilding {
                    let n = p.outletMarks.count
                    MetricView(value: "\(n)", label: plural(n, "вывод", "вывода", "выводов").replacingOccurrences(of: "\(n) ", with: ""))
                } else {
                    let acc = accuracyText(scaleWalls: scaleWalls)
                    MetricView(value: empty ? "—" : acc.text, label: "точность", color: acc.good ? .green : .primary)
                }
            }
        }
    }

    /// Одна строка сверки: какая комната не сходится и на сколько (касание — к обводке) или «как на плане».
    @ViewBuilder private func planCheck(_ p: ScanProject, _ dp: DeveloperPlan) -> some View {
        let bad = p.mismatchedRooms(plans)
        if let m = bad.first {
            Button { devPlanFlow = DevPlanFlowStart(step: .trace, focus: .room(m.entry.id)) } label: {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text("\(m.entry.name): \(TraceText.m2(m.calc)), на плане \(TraceText.plan(m.plan))" + (bad.count > 1 ? " и ещё \(bad.count - 1)" : ""))
                        .lineLimit(1).minimumScaleFactor(0.8)
                    Spacer(minLength: 4)
                    Text("Поправить").foregroundStyle(Color.accentColor)
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(TraceColors.warnText)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("project.fixRoom")
        } else if progress.undone.count > 0 {
            // обведено не всё — «сходятся» писать рано (тест Т8-А п. 9); что делать — на главной кнопке
            Label("Обведено не всё", systemImage: "circle.dashed")
                .font(.footnote.weight(.semibold)).foregroundStyle(TraceColors.warnText)
                .accessibilityIdentifier("project.unfinished")
        } else if let d = p.totalDiff(plans) {
            Label("Вышло \(TraceText.m2(d.got)) м², на плане \(TraceText.m2(d.want))", systemImage: "exclamationmark.triangle.fill")
                .font(.footnote.weight(.semibold)).foregroundStyle(TraceColors.warnText)
        } else if plans.count > 1, dp.areaVerdict?.ok == true {
            Label("Площади сходятся с планом", systemImage: "checkmark")
                .font(.footnote.weight(.semibold)).foregroundStyle(TraceColors.okText)
        } else {
            Label("Размеры по плану застройщика", systemImage: "doc.text.image")
                .font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
        }
    }

    /// Таблички на плане нет — спрашиваем, как считать балкон и лоджию, а не решаем молча (ревью 0.7.4, п. 2).
    private func summerCard(_ p: ScanProject) -> some View {
        let q = p.summerQuestion, area = p.apartmentArea(plans), word = p.summerWord(q)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Как считать: \(TraceText.lower(word))?").font(.subheadline.weight(.semibold))
                    Text("На плане не нашли. Посмотрите в договоре").font(.footnote).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 8) {
                summerChoice("Целиком", area.rooms + area.summerFull, id: "summer.whole") { store.updateDevPlan(p.id) { $0.summerWhole = true } }
                summerChoice(p.summerTimes(q), area.total, id: "summer.part") { store.updateDevPlan(p.id) { $0.summerWhole = false } }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.orange.opacity(0.35), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("project.summer")
    }

    private func summerChoice(_ title: String, _ total: Double, id: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 1) {
                Text(title).font(.subheadline.weight(.semibold))
                Text("всего \(areaText(total))").font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .accessibilityIdentifier(id)
    }

    private func heroButton(_ icon: String, label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 36, height: 36)
                .glass(Circle())
                .environment(\.colorScheme, .light)      // лежит на белом листе
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.accentColor)
        .accessibilityLabel(label)
    }

    // MARK: - Путь и одна главная кнопка (макет 0.7.4 §3.2)

    private func pathCard(_ p: ScanProject) -> some View {
        // «Строится»: всё обведено — путь пройден, остаётся отправить
        let current = progress.step ?? .send, step = pickedStep ?? current
        return VStack(spacing: 14) {
            PathBar(steps: p.kind.steps, done: progress.done, current: step) { s in pick(s, p) }
            mainButton(p, step)
            if step == .scan, p.scannedCount > 0 {
                Text("В новой съёмке снятые помещения придётся снять заново — телефон не узнаёт квартиру после выхода из камеры.")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(14)
        .card(radius: 20)
    }

    /// Касание кружка открывает шаг. Пропускаются только «Выводы» и «Рулетка».
    private func pick(_ s: PathStep, _ p: ScanProject) {
        let steps = p.kind.steps
        guard let to = steps.firstIndex(of: s) else { return }
        let open = steps[..<to].filter { !progress.done.contains($0) && p.skipped?.contains($0.rawValue) != true }
        guard open.allSatisfy(\.optional) else { return }          // сначала съёмка, план, комнаты…
        let skip = open.map(\.rawValue)
        store.update(projectId) { q in
            var list = Set(q.skipped ?? [])
            list.formUnion(skip)
            list.remove(s.rawValue)                               // вернулись к пропущенному
            q.skipped = list.isEmpty ? nil : list.sorted()
        }
        pickedStep = s
    }

    private func mainButton(_ p: ScanProject, _ step: PathStep) -> some View {
        let b = mainAction(p, step)
        return Button(action: b.run) { Label(b.title, systemImage: b.icon).lineLimit(1).minimumScaleFactor(0.6) }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(busy || recalculating)
            .accessibilityIdentifier(step == .send ? "project.send" : "project.main")
    }

    private func mainAction(_ p: ScanProject, _ step: PathStep) -> (title: String, icon: String, run: () -> Void) {
        switch step {
        case .scan:
            if p.rooms.isEmpty { return ("Добавить помещение", "plus", { chooseNewType = true }) }
            guard let next = p.scanOrder.first else { return ("Добавить или переснять", "plus.viewfinder", { scanAsk = ScanAsk() }) }
            return ("Снять: \(next.name)", "camera.viewfinder", { requestScan(p, room: next.id) })
        case .outlets:
            return ("Отметить трубы и щиток", "drop", { planTarget = PlanTarget(mode: .measure, marking: true) })
        case .tape:
            return ("Уточнить рулеткой", "ruler", { planTarget = PlanTarget(mode: .measure) })
        case .send:
            return ("Отправить проект", "square.and.arrow.up", { requestSend() })
        case .plan:
            if progress.hasPlan { return ("Посмотреть план", "doc.text.image", { showSource(p) }) }
            return ("Выбрать план", "doc.badge.plus", { showPlanSource = true })
        case .rooms:
            return roomsAction(p)
        case .doors:
            return ("Двери и окна", "door.left.hand.open", { devPlanFlow = DevPlanFlowStart(step: .doors) })
        case .height:
            return ("Высота потолков", "arrow.up.and.down", { devPlanFlow = DevPlanFlowStart(step: .ceiling) })
        }
    }

    /// «Обвести 4,49 м²» открывает ровно эту комнату; обрезки ещё не было — сначала она.
    private func roomsAction(_ p: ScanProject) -> (title: String, icon: String, run: () -> Void) {
        guard progress.hasPlan else { return ("Выбрать план", "doc.badge.plus", { showPlanSource = true }) }
        let needCrop = p.devPlan?.crop == nil && p.devPlan?.cropConfirmed != true && p.rooms.isEmpty
        if needCrop { return ("Найти комнаты", "wand.and.stars", { devPlanFlow = DevPlanFlowStart(step: .crop) }) }
        if !p.rooms.isEmpty, let l = progress.undone.first {
            return ("Обвести \(TraceText.plan(l.m2)) м²", "wand.and.stars", { devPlanFlow = DevPlanFlowStart(step: .trace, focus: .label(l.label)) })
        }
        return (p.rooms.isEmpty || p.hasDraftRooms ? "Продолжить обводку" : "Поправить комнаты", "pencil.and.outline", { devPlanFlow = DevPlanFlowStart(step: .trace) })
    }

    private func showSource(_ p: ScanProject) {
        if let img = store.loadDevPlanImage(p) { showSourcePhoto = SourcePlanPhoto(image: img) }
    }

    // MARK: - Перед камерой: что снимать

    /// Нет снятых помещений — сразу в камеру. Есть — сначала «Что сделать?» (решение до камеры, без алерта поверх неё).
    private func requestScan(_ p: ScanProject, room: UUID? = nil) {
        if p.scannedCount == 0 {
            if p.tipsSeen != true && !hideChecklist {
                router.path = [.object(projectId), .tips(projectId)]
            } else {
                showCamera(ScanStart(room: room))
            }
        } else {
            scanAsk = ScanAsk(room: room)
        }
    }

    /// Экран съёмки — после того, как закроется шторка выбора (две презентации подряд iOS не любит).
    private func openScan(_ start: ScanStart) {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 350_000_000)
            showCamera(start)
        }
    }

    private func showCamera(_ start: ScanStart) {
        // камеры у симулятора нет: автотест подставляет готовые сканы
        if UITestMode.isOn, let dir = UITestMode.scansPath {
            store.fakeScan(projectId, from: URL(fileURLWithPath: dir), room: start.room)
            reload()
            return
        }
        scanStart = start
    }

    /// Из «Перед съёмкой»: ждём конца перехода, иначе экран съёмки может не открыться.
    private func openCamera(_ c: Router.Camera?) {
        guard let c, c.project == projectId else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard router.camera == c else { return }
            router.camera = nil
            showCamera(ScanStart(room: c.room))
        }
    }

    @ViewBuilder private func scanChoices(_ ask: ScanAsk) -> some View {
        if let p = project {
            let scanned = p.rooms.filter { $0.status != .notScanned }
            let next = ask.room.flatMap { p.room($0) } ?? p.scanOrder.first
            if let next, next.status == .notScanned {
                Button("Снять: \(next.name)") { openScan(ScanStart(room: next.id, resetStale: true)) }
            }
            Button("Добавить новое помещение") {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    chooseNewType = true
                }
            }
            if let first = scanned.first {
                Button(scanned.count == 1 ? "Переснять: \(first.name)" : "Переснять все помещения (\(scanned.count))",
                       role: .destructive) {
                    openScan(ScanStart(room: first.id, resetStale: true))
                }
            }
            Button("Отмена", role: .cancel) {}
        }
    }

    /// Честно: после выхода из камеры телефон не узнаёт квартиру — снятое придётся снять заново (пока так).
    private func staleMessage(_ p: ScanProject) -> String {
        let scanned = p.rooms.filter { $0.status != .notScanned }
        let ids = Set(scanned.map(\.id))
        let names = scanned.map(\.name).joined(separator: ", ")
        let marks = scanned.reduce(0) { $0 + p.marks(in: $1.id).count }
        let measures = (p.measurements ?? []).filter { ids.contains($0.roomId) }.count
        var text = "Снято раньше: \(names). После выхода из камеры телефон не узнаёт квартиру, поэтому в новой съёмке "
            + (scanned.count == 1 ? "это помещение" : "эти помещения") + " придётся снять заново (пока так)."
        var parts: [String] = []
        if marks > 0 { parts.append("метки (\(marks))") }
        if measures > 0 { parts.append("замеры рулеткой (\(measures))") }
        if !parts.isEmpty { text += " Вместе со старым сканом удалятся " + parts.joined(separator: " и ") + "." }
        return text
    }

    /// Три плитки под главной кнопкой.
    @ViewBuilder private func tiles(_ p: ScanProject) -> some View {
        let left = progress.undone.count
        if p.isUnderConstruction {
            HStack(spacing: 10) {
                ToolTile(icon: "pencil", title: "Комнаты",
                         subtitle: left > 0 && !p.rooms.isEmpty ? (left == 1 ? "осталась 1" : "осталось \(left)")
                            : p.rooms.isEmpty ? "начать" : plural(p.rooms.count, "помещение", "помещения", "помещений")) {
                    roomsTile(p)
                }
                .accessibilityIdentifier("project.trace")
                ToolTile(icon: "door.left.hand.open", title: "Двери", subtitle: left > 0 || p.rooms.isEmpty ? "после комнат" : "и окна") {
                    devPlanFlow = DevPlanFlowStart(step: .doors)
                }
                .disabled(left > 0 || p.rooms.isEmpty)
                .accessibilityIdentifier("project.doors")
                // пока обводим — «Файлы»; всё готово, и главная кнопка сама «Отправить» — «3D»
                if progress.step == nil {
                    tile3D(p)
                } else {
                    filesTile(subtitle: "в конце")
                }
            }
            .disabled(recalculating)
        } else {
            let edits = p.edits?.count ?? 0
            HStack(spacing: 10) {
                ToolTile(icon: "pencil", title: "Правка",
                         subtitle: edits > 0 ? "\(edits) испр." : p.noFurniture ? "окна, проёмы" : "окна, мебель") {
                    planTarget = PlanTarget(mode: .edit)
                }
                tile3D(p)
                filesTile(subtitle: exportSubtitle)
            }
            .disabled(plans.isEmpty)
        }
    }

    private func roomsTile(_ p: ScanProject) {
        if p.rooms.isEmpty { roomsAction(p).run() } else { devPlanFlow = DevPlanFlowStart(step: .trace) }
    }

    private func tile3D(_ p: ScanProject) -> some View {
        ToolTile(icon: "cube", title: "3D", subtitle: p.isUnderConstruction ? "посмотреть" : p.noFurniture || !showFurniture ? "без мебели" : "с мебелью") { open3D(p) }
            .disabled(busy || plans.isEmpty)
            .accessibilityIdentifier("project.3d")
    }

    private func filesTile(subtitle: String) -> some View {
        ToolTile(icon: "square.and.arrow.up", title: "Файлы", subtitle: subtitle) { requestSend() }
            .disabled(busy || plans.isEmpty)
            .accessibilityIdentifier("project.files")
    }

    /// «PDF, USDZ» — что отмечено в «Что отправить».
    private var exportSubtitle: String {
        let chosen = Set(storedFormats.split(separator: ",").compactMap { ExportFormat(rawValue: String($0)) })
        let names = ExportFormat.allCases.filter { chosen.contains($0) && $0 != .photos }.map { $0.rawValue.uppercased() }
        return names.isEmpty ? "выбрать" : names.prefix(2).joined(separator: ", ") + (names.count > 2 ? "…" : "")
    }

    // MARK: - Помещения

    private func roomsCard(_ p: ScanProject) -> some View {
        VStack(spacing: 8) {
            SectionTitle(text: "Помещения")
            VStack(spacing: 0) {
                ForEach(Array(p.rooms.enumerated()), id: \.element.id) { i, r in
                    if i > 0 { Divider().padding(.leading, 60) }
                    roomRow(p, r)
                }
            }
            .card(radius: 18)
            if !p.isUnderConstruction, p.scannedCount > 0 {
                Button { scanAsk = ScanAsk() } label: {
                    Label("Добавить или переснять", systemImage: "plus.viewfinder").font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .accessibilityIdentifier("project.rescan")
            }
        }
    }

    /// Строка помещения: значок, название, статус, площадь, высота и метки цветными значками с числами.
    /// Неснятое — нажатие начинает его съёмку; снятое — открывает его в «Рулетке».
    private func roomRow(_ p: ScanProject, _ r: RoomEntry) -> some View {
        let plan = plans.first { $0.id == r.id }
        let counts = p.markCounts(room: r.id)
        // оранжевым — только то, на что можно ответить (вопрос LiDAR, метка далеко от стены);
        // замечания скана — серой строкой ниже, они не горят вечно
        let attention = !p.depthQuestions(r).isEmpty || !p.farMarks(room: r.id).isEmpty
        let status: RoomStatus = r.status == .notScanned ? .notScanned : attention ? .warning : .scanned
        let scanNotes = r.status == .notScanned ? [] : openWarnings(p, r)
        return Button {
            if r.status == .notScanned {
                requestScan(p, room: r.id)
            } else if p.isUnderConstruction && plans.isEmpty {
                devPlanFlow = DevPlanFlowStart(step: .trace)
            } else if p.isUnderConstruction {
                // у «Строится» нет «Рулетки» и «Меток» (п. 21) — открываем план
                planTarget = PlanTarget(mode: .view, focus: r.id)
            } else {
                planTarget = PlanTarget(mode: .measure, focus: r.id)
            }
        } label: {
            HStack(spacing: 12) {
                RoomBadge(type: r.type, on: r.status != .notScanned)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        // 0.7.2 (тест Т6, п. 25): длинное имя — в две строки, а не «Прихо…»
                        Text(r.name).font(.body.weight(.medium)).foregroundStyle(.primary)
                            // одно слово не рвём по буквам («Спальн-я»), а чуть уменьшаем
                            .lineLimit(r.name.contains(where: { $0 == " " || $0 == "-" }) ? 2 : 1).minimumScaleFactor(0.75)
                            .multilineTextAlignment(.leading)
                        statusIcon(status).font(.caption)
                    }
                    // высота — своей строкой и без переносов (тест Т3: «h / 2,5 / 8 м» в три строки),
                    // метки — отдельной строкой, при нехватке места переносятся целыми значками
                    if r.status == .notScanned {
                        Text("не снято — нажмите, чтобы снять").font(.caption).foregroundStyle(Color.accentColor)
                    } else if let plan, plan.height > 0 {
                        let hStr = String(format: "%.2f", plan.height).replacingOccurrences(of: ".", with: ",")
                        Text(plan.ceilingIsDefault ? "h \(hStr) · по умолч." : "потолок \(hStr) м")
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                            .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                    }
                    if !counts.isEmpty {
                        FlowLayout(spacing: 8) {
                            ForEach(counts) { c in
                                HStack(spacing: 2) {
                                    Image(systemName: c.type.symbol()).font(.system(size: 11))
                                        .foregroundStyle(c.type.palette().word(dark: colorScheme == .dark))
                                    Text("\(c.count)").font(.caption.weight(.bold)).monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                                .fixedSize()
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(p.markSummary(room: r.id) ?? "")
                    }
                    if let n = plan.flatMap({ p.summerNote($0) }) {
                        Label(n, systemImage: "exclamationmark.triangle")
                            .font(.caption2.weight(.semibold)).foregroundStyle(TraceColors.warnText).lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .accessibilityIdentifier("room.summerNote")
                    }
                    if !scanNotes.isEmpty {
                        Label(scanNotes.count == 1 ? scanNotes[0] : "Замечания скана: \(scanNotes.count)",
                              systemImage: "info.circle")
                            .font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let plan, plan.area > 0 {
                    // одна и та же цифра на экране, чертеже, в PDF и JSON (тест Т8-А п. 21)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(areaText(p.shownArea(r, calc: plan.area))).font(.subheadline.weight(.semibold)).monospacedDigit()
                            .foregroundStyle(.primary).fixedSize()
                        if let f = p.summerFactor(r), p.isUnderConstruction {
                            Text("в итог \(ApartmentArea.times(f))")
                                .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        } else if let planM2 = r.planM2, planM2 > 0.1, plans.count > 1 {
                            if DevPlanAnalysis.fits(plan.area, planM2) {
                                Text("✓ как на плане").font(.caption2.weight(.semibold)).foregroundStyle(TraceColors.okText)
                            } else if r.planAccepted == true {
                                Text("с плана").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                            } else {
                                Text("на плане \(TraceText.plan(planM2))").font(.caption2.weight(.semibold)).foregroundStyle(TraceColors.warnText)
                            }
                        }
                    }
                    .frame(width: p.isUnderConstruction ? 92 : nil, alignment: .trailing)
                }
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private func statusIcon(_ s: RoomStatus) -> some View {
        switch s {
        case .notScanned: Image(systemName: "circle.dashed").foregroundStyle(.secondary)
        case .scanned: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .warning: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }

    // MARK: - Нужно проверить

    /// Куда ведёт замечание: «Правка» на проём или «Рулетка» на стену / метку.
    private enum AttentionGo {
        case edit(UUID)
        case measure(room: UUID, wall: UUID?, mark: UUID?)
    }

    private struct AttentionItem: Identifiable {
        let id = UUID()
        let room: String
        let text: String
        let go: AttentionGo
    }

    /// Замечания объекта, на которые можно ответить: вопросы LiDAR по окнам, метки далеко от стены.
    /// Замечания скана (`r.warnings`) сюда не входят — их не погасить; они в строке помещения и на карточке «Готово».
    private func attention(_ p: ScanProject) -> [AttentionItem] {
        var out: [AttentionItem] = []
        for r in p.rooms where r.status != .notScanned {
            for q in p.depthQuestions(r) { out.append(AttentionItem(room: r.name, text: q.text, go: .edit(q.id))) }
            for f in p.farMarks(room: r.id) {
                let wall = p.marks?.first(where: { $0.id == f.id })?.wallId
                out.append(AttentionItem(room: r.name, text: f.text, go: .measure(room: r.id, wall: wall, mark: f.id)))
            }
        }
        return out
    }

    /// Один оранжевый баннер: одно замечание — сразу к нему, несколько — список.
    private func attentionBanner(_ items: [AttentionItem]) -> some View {
        Button {
            if items.count == 1 { go(items[0].go) } else { showAttention = true }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.title3).foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Нужно проверить (\(items.count))").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Text(items.prefix(2).map { "\($0.room): \($0.text)" }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.orange)
            }
            .padding(14)
            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.orange.opacity(0.35), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func attentionSheet(_ p: ScanProject) -> some View {
        NavigationStack {
            List(attention(p)) { item in
                Button {
                    pendingAttention = item.go
                    showAttention = false
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.room).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                            Text(item.text).font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }
                }
            }
            .navigationTitle("Нужно проверить")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { showAttention = false } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func go(_ a: AttentionGo) {
        switch a {
        case .edit(let id): planTarget = PlanTarget(mode: .edit, focus: id)
        case .measure(let room, let wall, let mark): planTarget = PlanTarget(mode: .measure, focus: room, wall: wall, mark: mark)
        }
    }

    /// Меню «•••»: об объекте, действия с планом застройщика и где лежат файлы.
    private func aboutMenu(_ p: ScanProject) -> some View {
        Menu {
            if p.isUnderConstruction {
                Section("План застройщика") {
                    if store.hasDevPlanImage(p) {
                        Button { showSource(p) } label: {
                            Label("Исходный план", systemImage: "doc.text.image")
                        }
                    }
                    Button { requestReplacePlan() } label: {
                        Label("Заменить план застройщика…", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
            }
            Section("Об объекте") {
                Label(p.kind.title, systemImage: "house")
                if !p.client.isEmpty { Label(p.client, systemImage: "person") }
                Label("Создан " + p.createdAt.formatted(date: .abbreviated, time: .omitted), systemImage: "calendar")
            }
            Section("Папка в «Файлах»") {
                Label("Обмер › Объекты › \(p.folder)", systemImage: "folder")
            }
            if let summary {
                Section("Точность") { Label(summary, systemImage: "checkmark.seal") }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("Об объекте")
    }

    /// Замечания скана, которые ещё актуальны: «стены/окно/дверь распознаны плохо» гаснут,
    /// когда в помещении есть замеры рулеткой стен (или проёмов).
    private func openWarnings(_ p: ScanProject, _ r: RoomEntry) -> [String] {
        let ms = (p.measurements ?? []).filter { $0.roomId == r.id }
        let walls = ms.contains { $0.kind == .wall }
        let openings = ms.contains { $0.kind == .openingWidth || $0.kind == .openingHeight }
        return r.warnings.filter { w in
            if w.hasPrefix("Стены распознаны плохо") { return !walls }
            if w.hasPrefix("Окно распознано плохо") || w.hasPrefix("Дверь распознана плохо") { return !openings }
            return true
        }
    }

    /// Итог не сходится с табличкой плана или обведено не всё — один вопрос перед отправкой (макет 0.7.4 §7).
    private func requestSend() {
        if let p = project, let q = p.sendQuestion(plans) { sendQuestion = q } else { chooseFormats = true }
    }

    /// «Заменить план застройщика…» — сначала подтверждение: обведённые комнаты удалятся.
    /// Из меню и окошка точности — после конца их анимации закрытия.
    private func requestReplacePlan() {
        afterPopover { askReplacePlan = true }
    }

    private func afterPopover(_ action: @escaping () -> Void) {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 450_000_000)
            action()
        }
    }

    private var replaceMessage: String {
        let n = project?.rooms.filter { $0.source == "plan" }.count ?? 0
        guard n > 0 else { return "Загрузите новый план." }
        return "Обведённые помещения (\(n)) и их проёмы удалятся. Обводку придётся сделать заново."
    }

    private func reload() {
        if let old = project,
           // объект из 0.7.1: сверка площадей старого вида (балкон в масштабе, «разница 27 %») — пересчитать
           old.isUnderConstruction,
           old.devPlan?.checks.contains(where: { $0.method == "area" && $0.calcM2 == nil }) == true {
            store.refreshDevPlanChecks(old.id)
        }
        guard let p = project else { return }
        let adjusted = store.adjustedPlans(p)
        plans = adjusted.rooms
        progress = store.progress(p)
        if plans.isEmpty, progress.hasPlan, sourceThumb == nil {
            sourceThumb = store.workingDevPlanImage(p)?.downscaled(maxSide: 900)
        }
        summary = adjusted.summary
        scaleWalls = adjusted.scaleWalls
    }

    /// После обводки: сначала экран с «Строю план…», потом новые цифры — старых не видно (ревью 0.7.4, п. 11).
    private func recalculate() {
        recalculating = true
        sourceThumb = nil
        Task { @MainActor in
            await Task.yield()
            try? await Task.sleep(nanoseconds: 30_000_000)
            reload()
            recalculating = false
        }
    }

    private func open3D(_ p: ScanProject) {
        busy = true
        Task {
            defer { busy = false }
            if let m = store.scene3D(p) { show3D = Scene3DItem(model: m) } else { errorText = "Ещё ни одно помещение не снято" }
        }
    }

    private func openDevPlanFlow(_ step: DevPlanStep) {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 350_000_000)
            if step == .crop {
                await openCropReliably()
            } else {
                devPlanFlow = DevPlanFlowStart(step: step)
            }
        }
    }

    /// 0.7.3 (тест Т7 п. 6): обрезка открывается с проверкой — если показ пропал (совпал с анимацией перехода
    /// или закрытия шторки), пробуем ещё раз, до 4 раз. Раньше один таймер, и обрезка молча пропускалась.
    private func openCropReliably() async {
        for _ in 0..<4 {
            devPlanFlowShown = false
            devPlanFlow = DevPlanFlowStart(step: .crop)
            try? await Task.sleep(nanoseconds: 900_000_000)
            if devPlanFlowShown { return }
            devPlanFlow = nil
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
    }

    private func sourcePlanSizeHint(_ p: ScanProject?) -> String? {
        guard let p else { return nil }
        let url = store.devPlanOriginalURL(p) ?? store.devPlanImageURL(p)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let bytes = attrs[.size] as? Int64 else { return "картинка застройщика" }
        let mb = Double(bytes) / (1024 * 1024)
        let sizeStr = mb >= 0.1
            ? String(format: "%.1f МБ", mb).replacingOccurrences(of: ".", with: ",")
            : "\(max(1, bytes / 1024)) КБ"
        return (store.devPlanOriginalURL(p) != nil ? "PDF застройщика, " : "картинка застройщика, ") + sizeStr
    }

    private func sendToPC(_ p: ScanProject, _ formats: Set<ExportFormat>, furniture: Bool,
                          includeSourcePlan: Bool = true) {
        busy = true
        Task {
            defer { busy = false }
            // шторка выбора форматов должна успеть закрыться, иначе «Поделиться» не откроется
            try? await Task.sleep(nanoseconds: 500_000_000)
            do {
                share = try await store.exportPackage(p, formats: formats, furniture: furniture,
                                                      includeSourcePlan: includeSourcePlan)
            } catch {
                errorText = error.localizedDescription
            }
        }
    }
}

/// Открыть съёмку; room — сразу начать снимать это помещение.
struct ScanStart: Identifiable {
    let id = UUID()
    var room: UUID? = nil
    /// Пользователь уже согласился в «Что сделать?»: старые помещения сбросить без алерта над камерой.
    var resetStale = false
    /// «Добавить новое помещение»: какое (камера сразу начнёт его снимать).
    var addType: RoomType? = nil
}

/// «Что сделать?» перед камерой; room — нажатое неснятое помещение.
struct ScanAsk: Identifiable {
    let id = UUID()
    var room: UUID? = nil
}

struct Scene3DItem: Identifiable {
    let id = UUID()
    let model: View3D
}

struct SourcePlanPhoto: Identifiable {
    let id = UUID()
    let image: UIImage
}

/// Выбор форматов перед отправкой. Отмеченное запоминается.
/// «Мебель» действует на все файлы; по умолчанию — как переключатель «Мебель» на экране объекта.
struct ExportFormatsSheet: View {
    var isUnderConstruction = false
    /// «Новостройка» и «Строится»: мебели нет, и спрашивать не о чем.
    var noFurniture = false
    var sourcePlanHint: String? = nil
    let onSend: (Set<ExportFormat>, Bool, Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage("exportFormats") private var stored = ExportFormat.defaults.map(\.rawValue).sorted().joined(separator: ",")
    @AppStorage("showFurniture") private var showFurniture = true
    @State private var furniture: Bool?
    @State private var includeSourcePlan = true
    @State private var showProFormats = false

    /// «Строится»: съёмки не было — и фото окон нет (тест Т8-А п. 57).
    private var primaryFormats: [ExportFormat] { isUnderConstruction ? [.pdf, .usdz, .json] : [.pdf, .usdz, .json, .photos] }
    private let proFormats: [ExportFormat] = [.dxf, .obj, .glb]

    private var chosen: Set<ExportFormat> {
        let all = stored.split(separator: ",").compactMap { ExportFormat(rawValue: String($0)) }
        return Set(all.filter { $0 != .photos || !isUnderConstruction })
    }

    private func toggle(_ f: ExportFormat) {
        var s = Set(stored.split(separator: ",").compactMap { ExportFormat(rawValue: String($0)) })
        if s.contains(f) { s.remove(f) } else { s.insert(f) }
        stored = s.map(\.rawValue).sorted().joined(separator: ",")
    }

    var body: some View {
        NavigationStack {
            List {
                if isUnderConstruction {
                    Section {
                        HStack(spacing: 12) {
                            Image(systemName: "doc.text.image")
                                .font(.title3).foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("По плану застройщика").font(.subheadline.weight(.semibold))
                                Text("Пометка будет во всех файлах").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Toggle(isOn: $includeSourcePlan) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Приложить исходный план")
                                if let sourcePlanHint {
                                    Text(sourcePlanHint).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } else if !noFurniture {
                    // Первым и крупно — с мебелью или пустая коробка (тест Т3: было непонятно, что уйдёт в файлы)
                    Section {
                        HStack(spacing: 10) {
                            furnitureTile(true, title: "С мебелью", hint: "стены, окна, метки и мебель")
                            furnitureTile(false, title: "Пустая коробка", hint: "без мебели — для своей расстановки")
                        }
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                        .listRowBackground(Color.clear)
                    } header: {
                        Text("Мебель в файлах")
                    }
                }
                Section {
                    ForEach(primaryFormats) { f in formatRow(f) }
                    let proSelected = proFormats.filter { chosen.contains($0) }.count
                    DisclosureGroup(isExpanded: $showProFormats) {
                        ForEach(proFormats) { f in formatRow(f) }
                    } label: {
                        HStack {
                            Text("Ещё форматы (DXF, OBJ, GLB)")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            if proSelected > 0 {
                                Text("выбрано \(proSelected)")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                    }
                } header: {
                    Text("Форматы")
                } footer: {
                    Text(isUnderConstruction ? "Отмеченное запомнится. В 3D и на плане учтены ваши правки."
                         : "Отмеченное запомнится. В 3D и на плане учтены замеры рулеткой и правки.")
                }
            }
            .navigationTitle("Что отправить")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
            }
            // выбор повторён на кнопке
            .safeAreaInset(edge: .bottom) {
                Button { onSend(chosen, noFurniture ? false : withFurniture, includeSourcePlan) } label: {
                    let countLabel = chosen.isEmpty ? "" : " (\(chosen.count))"
                    Label(noFurniture
                          ? "Отправить проект\(countLabel)"
                          : (withFurniture ? "Отправить\(countLabel) · с мебелью" : "Отправить\(countLabel) · пустая коробка"),
                          systemImage: "square.and.arrow.up")
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(chosen.isEmpty)
                .accessibilityIdentifier("export.send")
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 8)
                .background(.bar)
            }
        }
        .presentationDetents([.large])
    }

    private var withFurniture: Bool { furniture ?? showFurniture }

    private func formatRow(_ f: ExportFormat) -> some View {
        Button { toggle(f) } label: {
            HStack(spacing: 12) {
                Image(systemName: chosen.contains(f) ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(chosen.contains(f) ? Color.accentColor : Color(.systemGray3))
                VStack(alignment: .leading, spacing: 2) {
                    Text(f.title).foregroundStyle(.primary)
                    Text(f.hint).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Крупная плитка выбора с картинкой комнаты.
    private func furnitureTile(_ value: Bool, title: String, hint: String) -> some View {
        let on = withFurniture == value
        return Button { furniture = value } label: {
            VStack(spacing: 8) {
                RoomPictogram(furniture: value)
                    .frame(width: 76, height: 56)
                Text(title).font(.headline).foregroundStyle(.primary).lineLimit(1).minimumScaleFactor(0.6)
                Text(hint).font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12).padding(.horizontal, 8)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(on ? Color.accentColor : Color.primary.opacity(0.1), lineWidth: on ? 2.5 : 1))
            .overlay(alignment: .topTrailing) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(on ? Color.accentColor : Color(.systemGray3))
                    .padding(8)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Просмотр 3D-модели: крутить одним пальцем, приближать двумя.
/// Свой просмотр без камеры: системный (с вкладкой «AR») забирал бы камеру у обмера.
/// Камера ставится по габаритам модели: снаружи, сверху-сбоку, вся квартира в кадре. Стены, повёрнутые
/// к камере, почти прозрачные — не закрывают комнату и при вращении. Пока SceneKit не отрисовал первый
/// кадр, держим заглушку «Готовлю 3D…».
struct ModelPreview: View {
    let model: View3D
    @Environment(\.dismiss) private var dismiss
    @AppStorage("showFurniture") private var showFurniture = true
    @State private var ready = false
    @State private var resetTick = 0

    var body: some View {
        NavigationStack {
            ZStack {
                Color(.systemGray6).ignoresSafeArea(edges: .bottom)
                SceneKitHost(model: model, showFurniture: showFurniture, resetTick: resetTick) {
                    if !ready { withAnimation(.easeOut(duration: 0.2)) { ready = true } }
                }
                .ignoresSafeArea(edges: .bottom)
                if !ready {
                    VStack(spacing: 12) {
                        ProgressView().controlSize(.large)
                        Text("Готовлю 3D…").font(.subheadline).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(.systemGray6).ignoresSafeArea(edges: .bottom))
                }
            }
            .overlay(alignment: .bottom) {
                if ready {
                    HStack(spacing: 10) {
                        if !model.furniture.isEmpty {
                            FurnitureChip(isOn: $showFurniture)
                        }
                        Button { resetTick += 1 } label: {
                            Label("Общий вид", systemImage: "arrow.counterclockwise")
                        }
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                    }
                    .padding(8)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
                    .padding(.bottom, 16)
                }
            }
            .navigationTitle("3D")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } } }
        }
        .task {
            // страховка: если SceneKit так и не сообщил о первом кадре — убрать заглушку через 6 с
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled else { return }
            if !ready { ready = true }
        }
    }
}

/// Обёртка вокруг SCNView: своя камера по габаритам модели и своё управление ею (вращение вокруг
/// центра квартиры, наклон 20°–85°, двойное касание — «Общий вид»), прозрачные ближние стены,
/// сообщает через `onReady`, когда первый кадр реально отрисован.
private struct SceneKitHost: UIViewRepresentable {
    let model: View3D
    let showFurniture: Bool
    let resetTick: Int
    let onReady: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(model: model, onReady: onReady) }

    func makeUIView(context: Context) -> SCNView {
        let v = SCNView()
        let scene = model.scene
        scene.background.contents = UIColor.systemGray6
        v.scene = scene
        v.backgroundColor = .systemGray6
        v.antialiasingMode = .multisampling4X
        // свет — свой (см. View3D): системный «налобный» фонарь делал стены плоско-белыми
        v.autoenablesDefaultLighting = false
        let cam = SCNNode()
        cam.name = "Obmer_Camera"
        let c = SCNCamera()
        c.projectionDirection = .horizontal
        c.fieldOfView = CGFloat(View3D.fieldOfView)
        c.automaticallyAdjustsZRange = true
        cam.camera = c
        scene.rootNode.addChildNode(cam)
        context.coordinator.camera = cam
        v.pointOfView = cam
        // 0.7.2 (тест Т6, п. 23): своё управление камерой вместо системного — системное крутило
        // вокруг точки под пальцем, уходило под пол, а двойное касание прыгало в другую камеру.
        // Один палец — вращение вокруг центра квартиры, два — сдвиг и масштаб, двойное касание — «Общий вид».
        v.allowsCameraControl = false
        let c3 = context.coordinator
        let orbit = UIPanGestureRecognizer(target: c3, action: #selector(Coordinator.handleOrbit(_:)))
        orbit.maximumNumberOfTouches = 1
        let shift = UIPanGestureRecognizer(target: c3, action: #selector(Coordinator.handleShift(_:)))
        shift.minimumNumberOfTouches = 2
        let pinch = UIPinchGestureRecognizer(target: c3, action: #selector(Coordinator.handlePinch(_:)))
        let double = UITapGestureRecognizer(target: c3, action: #selector(Coordinator.handleDoubleTap(_:)))
        double.numberOfTapsRequired = 2
        for g in [orbit, shift, pinch, double] as [UIGestureRecognizer] {
            g.delegate = c3
            v.addGestureRecognizer(g)
        }
        context.coordinator.view = v
        context.coordinator.resetView(animated: false)
        context.coordinator.lastTick = resetTick
        for n in model.furniture { n.isHidden = !showFurniture }
        v.delegate = context.coordinator.renderWatcher
        // без постоянной перерисовки: кадры идут, когда жесты двигают камеру; прозрачность стен
        // пересчитывает `Coordinator.apply` на главном потоке
        return v
    }

    func updateUIView(_ v: SCNView, context: Context) {
        for n in model.furniture where n.isHidden == showFurniture { n.isHidden = !showFurniture }
        if context.coordinator.lastTick != resetTick {
            context.coordinator.lastTick = resetTick
            context.coordinator.resetView(animated: true)
        }
    }

    /// Делегат отрисовки SceneKit — отдельный объект без главного потока: его зовёт поток отрисовки,
    /// а `Coordinator` (жесты UIKit) живёт на главном (ревью 0.7.2, Swift 6).
    final class RenderWatcher: NSObject, SCNSceneRendererDelegate, @unchecked Sendable {
        private let onReady: () -> Void
        private let lock = NSLock()
        private var fired = false

        init(onReady: @escaping () -> Void) {
            self.onReady = onReady
        }

        func renderer(_ renderer: SCNSceneRenderer, didRenderScene scene: SCNScene, atTime time: TimeInterval) {
            lock.lock()
            let first = !fired
            fired = true
            lock.unlock()
            guard first else { return }
            let cb = onReady
            DispatchQueue.main.async { cb() }
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let model: View3D
        /// SCNView держит делегата слабо — храним здесь.
        let renderWatcher: RenderWatcher
        weak var view: SCNView?
        var camera: SCNNode?
        var lastTick = 0

        // Камера по орбите вокруг центра рамки квартиры (тест Т6, п. 23)
        private var center = SIMD3<Float>(0, 0, 0)
        private var target = SIMD3<Float>(0, 0, 0)
        private var yaw: Float = 0
        private var pitch: Float = 40 * .pi / 180
        private var distance: Float = 10
        /// Размер квартиры (диагональ рамки), м: приближение — от 0,5 до 3 размеров.
        private var size: Float = 6
        private var startYaw: Float = 0
        private var startPitch: Float = 0
        private var startDistance: Float = 10
        private var startTarget = SIMD3<Float>(0, 0, 0)
        /// Наклон ограничен 20°–85°: не уходим под пол и не встаём ровно над квартирой.
        private let minPitch: Float = 20 * .pi / 180
        private let maxPitch: Float = 85 * .pi / 180

        init(model: View3D, onReady: @escaping () -> Void) {
            self.model = model
            self.renderWatcher = RenderWatcher(onReady: onReady)
        }

        /// Общий вид: камера снаружи, сверху-сбоку, смотрит в середину квартиры.
        func resetView(animated: Bool) {
            let shot = model.initialShot()
            center = shot.target
            target = shot.target
            let d = shot.position - shot.target
            distance = max(simd_length(d), 0.5)
            yaw = atan2(d.x, d.z)
            pitch = min(max(asin(d.y / distance), minPitch), maxPitch)
            // initialShot ставит камеру на 1,02 радиуса / sin(22,5°) — отсюда размер квартиры
            let half = View3D.fieldOfView / 2 * .pi / 180
            size = max(2 * distance * sin(half) / 1.02, 1)
            apply(animated: animated)
        }

        private func apply(animated: Bool) {
            guard let v = view, let cam = camera else { return }
            let dir = SIMD3<Float>(sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch))
            let pos = target + dir * distance
            SCNTransaction.begin()
            SCNTransaction.animationDuration = animated ? 0.4 : 0
            v.pointOfView = cam
            cam.simdPosition = pos
            cam.simdLook(at: target, up: SIMD3<Float>(0, 1, 0), localFront: SIMD3<Float>(0, 0, -1))
            SCNTransaction.commit()
            model.updateCutaway(camera: pos)
        }

        @objc func handleOrbit(_ g: UIPanGestureRecognizer) {
            guard let v = view else { return }
            if g.state == .began {
                startYaw = yaw
                startPitch = pitch
            }
            let t = g.translation(in: v)
            let k = Float.pi / Float(max(v.bounds.width, 1))
            yaw = startYaw - Float(t.x) * k
            pitch = min(max(startPitch + Float(t.y) * k, minPitch), maxPitch)
            apply(animated: false)
        }

        @objc func handleShift(_ g: UIPanGestureRecognizer) {
            guard let v = view else { return }
            if g.state == .began { startTarget = target }
            let t = g.translation(in: v)
            // сдвиг в плоскости пола, в метрах ~ видимой ширины
            let k = distance / Float(max(v.bounds.width, 1)) * 0.8
            let right = SIMD3<Float>(cos(yaw), 0, -sin(yaw))
            let fwd = SIMD3<Float>(-sin(yaw), 0, -cos(yaw))
            var nt = startTarget - right * Float(t.x) * k + fwd * Float(t.y) * k
            // центр не уводим дальше размера квартиры
            let off = nt - center
            // приблизились — середина квартиры остаётся в кадре (тест Т8-А п. 56)
            let lim = size * 0.35
            if simd_length(SIMD2<Float>(off.x, off.z)) > lim {
                let o2 = simd_normalize(SIMD2<Float>(off.x, off.z)) * lim
                nt = SIMD3<Float>(center.x + o2.x, center.y, center.z + o2.y)
            }
            target = nt
            apply(animated: false)
        }

        @objc func handlePinch(_ g: UIPinchGestureRecognizer) {
            if g.state == .began { startDistance = distance }
            let sc = Float(max(g.scale, 0.05))
            distance = min(max(startDistance / sc, size * 0.5), size * 3)
            apply(animated: false)
        }

        @objc func handleDoubleTap(_ g: UITapGestureRecognizer) {
            resetView(animated: true)
        }

        func gestureRecognizer(_ g: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            // щипок и сдвиг двумя пальцами — вместе
            (g is UIPinchGestureRecognizer && other is UIPanGestureRecognizer)
                || (g is UIPanGestureRecognizer && other is UIPinchGestureRecognizer)
        }

        // прозрачность ближних стен пересчитывает `apply` — камеру двигают только наши жесты (главный поток)
    }
}

/// Системное меню «Поделиться»: AirDrop, Telegram, почта, «Сохранить в Файлы».
struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
