import RoomPlan
import SwiftUI

/// Главный экран (макет 0.7.4 §2): объектов нет — «Какая квартира?», есть — три режима плитками и «Мои объекты».
struct ProjectsView: View {
    @EnvironmentObject private var store: ProjectStore
    @StateObject private var router = Router()
    @State private var showSettings = false
    @State private var toDelete: ScanProject?
    @State private var searching = false
    @State private var query = ""
    @FocusState private var searchFocus: Bool

    private var filtered: [ScanProject] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard searching, !q.isEmpty else { return store.projects }
        return store.projects.filter { $0.title.lowercased().contains(q) || $0.client.lowercased().contains(q) }
    }

    /// Подпись кнопки «назад» следующего экрана.
    private var backTitle: String {
        if case .object? = router.path.first { return "Объекты" }
        return "Назад"
    }

    var body: some View {
        NavigationStack(path: $router.path) {
            Group {
                if store.projects.isEmpty {
                    FirstStartView { router.path = [$0.route] }
                } else {
                    home
                }
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle(backTitle)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Route.self) { r in
                switch r {
                case .object(let id): ProjectView(projectId: id)
                case .setup(let k): SetupView(kind: k)
                case .source: PlanSourceView()
                case .tips(let id): ScanTipsView(projectId: id)
                }
            }
        }
        .environmentObject(router)
        .fullScreenCover(item: $router.newPlan, onDismiss: {
            router.flowClosed += 1
            if router.wantsReplace, case .object(let id)? = router.path.last { router.replacePlan = id }
            router.wantsReplace = false
        }) { p in
            DevPlanFlow(projectId: p.project, initialStep: .crop,
                        onReplacePlan: { router.wantsReplace = true },
                        onShown: { router.flowShown = true })
        }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .confirmationDialog("Удалить объект «\(toDelete?.title ?? "")»?",
                            isPresented: Binding(get: { toDelete != nil }, set: { if !$0 { toDelete = nil } }),
                            titleVisibility: .visible) {
            Button("Удалить навсегда", role: .destructive) {
                if let p = toDelete { store.delete(p) }
                toDelete = nil
            }
            Button("Отмена", role: .cancel) { toDelete = nil }
        } message: {
            Text("Все помещения этого объекта будут удалены с телефона. Отменить нельзя. Файлы в папке «Экспорт» останутся.")
        }
    }

    private var home: some View {
        List {
            Group {
                HStack {
                    Text("Новый объект").font(.largeTitle.weight(.heavy))
                        .lineLimit(1).minimumScaleFactor(0.6)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    Button { showSettings = true } label: {
                        Image(systemName: "gearshape").font(.system(size: 18, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 44, height: 44)
                            .background(Color(.secondarySystemGroupedBackground), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Настройки")
                }
                .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 4, trailing: 16))

                ModeTiles { router.path = [$0.route] }
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 10, trailing: 16))

                listHeader
                    .listRowInsets(EdgeInsets(top: 10, leading: 18, bottom: 4, trailing: 18))

                ForEach(filtered) { p in
                    Button { router.path = [.object(p.id)] } label: { ProjectCard(project: p) }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("object.card")
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                        .swipeActions {
                            Button(role: .destructive) { toDelete = p } label: { Label("Удалить", systemImage: "trash") }
                        }
                        .contextMenu {
                            Button(role: .destructive) { toDelete = p } label: { Label("Удалить", systemImage: "trash") }
                        }
                }
                if filtered.isEmpty {
                    Text("Ничего не нашлось").foregroundStyle(.secondary).frame(maxWidth: .infinity)
                }
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    /// «Найти» — когда объектов шесть и больше.
    private var listHeader: some View {
        VStack(spacing: 8) {
            HStack {
                Text("Мои объекты").font(.title3.weight(.bold)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if store.projects.count >= 6 {
                    Button(searching ? "Отмена" : "Найти") {
                        searching.toggle()
                        query = ""
                        searchFocus = searching
                    }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("home.search")
                }
            }
            if searching {
                TextField("Название или заказчик", text: $query)
                    .focused($searchFocus)
                    .padding(.horizontal, 12).frame(height: 44)
                    .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
    }
}

/// Карточка объекта: мини-план, название, режим с площадью и что осталось.
private struct ProjectCard: View {
    @EnvironmentObject private var store: ProjectStore
    @AppStorage("units") private var units: Units = .mm
    let project: ScanProject
    @State private var info: Info?

    struct Info {
        var rooms: [PlanRoom]
        var area: Double
    }

    var body: some View {
        let progress = store.progress(project)
        HStack(spacing: 14) {
            ZStack {
                (info?.rooms.isEmpty ?? true) ? Color(.systemBackground) : Color.white
                if let info, !info.rooms.isEmpty {
                    PlanCanvasView(rooms: info.rooms, showLabels: false, showLengths: false, units: units,
                                   showFurniture: false)
                        .padding(4)
                } else {
                    Image(systemName: project.isUnderConstruction ? "doc.text.image" : "square.split.bottomrightquarter")
                        .font(.system(size: 24, weight: .light)).foregroundStyle(.tertiary)
                }
            }
            .frame(width: 66, height: 66)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.primary.opacity(0.06), lineWidth: 1))

            VStack(alignment: .leading, spacing: 3) {
                Text(project.title).font(.headline).foregroundStyle(.primary).lineLimit(1).minimumScaleFactor(0.7)
                Text(subtitle).font(.footnote).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.6)
                if let left = progress.left {
                    Text(left).font(.footnote.weight(.medium)).foregroundStyle(Color.accentColor).lineLimit(1).minimumScaleFactor(0.6)
                } else {
                    HStack(spacing: 4) { Image(systemName: "checkmark"); Text("Готово к отправке") }
                        .font(.footnote.weight(.medium)).foregroundStyle(TraceColors.okText).lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(12)
        .card(radius: 20)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .task(id: project) { await load() }
    }

    /// «Строится · 27,2 м² · сегодня»; снято не всё — «Новостройка · 2 из 4 комнат · вчера».
    private var subtitle: String {
        var parts = [project.kind.shortTitle]
        if !project.isUnderConstruction, project.scannedCount < project.rooms.count {
            parts.append("\(project.scannedCount) из \(plural(project.rooms.count, "комнаты", "комнат", "комнат"))")
        } else if let a = info?.area, a > 0 {
            parts.append(areaText(a))
        }
        parts.append(Self.when(project.createdAt))
        return parts.joined(separator: " · ")
    }

    static func when(_ d: Date) -> String {
        let c = Calendar.current
        if c.isDateInToday(d) { return "сегодня" }
        if c.isDateInYesterday(d) { return "вчера" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = c.isDate(d, equalTo: Date(), toGranularity: .year) ? "d MMMM" : "d MMMM yyyy"
        return f.string(from: d)
    }

    /// План и площадь объекта. Считаются один раз на изменение объекта (кеш в памяти), сканы читаются
    /// с диска не в главном потоке.
    private func load() async {
        let p = project
        if let c = CardCache.items[p.id], c.project == p {
            info = c.info
            return
        }
        guard p.scannedCount > 0 else {
            info = Info(rooms: [], area: 0)
            return
        }
        let dir = store.folder(p)
        let result = await Task.detached(priority: .utility) { () -> Info in
            let raw = ProjectStore.loadPlanRoomsWithEntries(project: p, folder: dir).map(\.1)
            let plans = (p.edits ?? PlanEdits()).apply(PlanMarks.attach(p.marks, to: raw))
            let adj = Adjust.apply(plans, p.measurements ?? [])
            // та же первая цифра, что на экране объекта
            return Info(rooms: adj.rooms, area: p.mainArea(adj.rooms))
        }.value
        guard !Task.isCancelled else { return }
        CardCache.items[p.id] = (p, result)
        info = result
    }
}

/// Кеш карточек списка объектов: пока объект не менялся, план и цифры не пересчитываются.
@MainActor
private enum CardCache {
    static var items: [UUID: (project: ScanProject, info: ProjectCard.Info)] = [:]
}

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("units") private var units: Units = .mm
    @AppStorage("hideChecklist") private var hideChecklist = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Единицы размеров", selection: $units) {
                        ForEach(Units.allCases) { Text($0.title).tag($0) }
                    }
                } footer: {
                    Text("Внутри приложение всегда хранит точные значения; единицы влияют только на показ.")
                }
                Section {
                    Toggle("Показывать советы перед съёмкой", isOn: Binding(get: { !hideChecklist }, set: { hideChecklist = !$0 }))
                }
                Section {
                    LabeledContent("Версия", value: AppVersion.full)
                }
            }
            .navigationTitle("Настройки")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } } }
        }
    }
}
