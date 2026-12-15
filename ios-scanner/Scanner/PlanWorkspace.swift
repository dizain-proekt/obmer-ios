import SwiftUI

/// Режим единого экрана плана (0.6.2): просмотр, замеры рулеткой, правка.
enum PlanMode: String, CaseIterable, Identifiable {
    case view, measure, edit
    var id: String { rawValue }
    var title: String {
        switch self {
        case .view: return "Просмотр"
        case .measure: return "Рулетка"
        case .edit: return "Правка"
        }
    }
}

/// Что открыть: режим и что сразу выбрать (стена и метка в «Рулетке», проём в «Правке»).
struct PlanTarget: Identifiable {
    let id = UUID()
    let mode: PlanMode
    var focus: UUID? = nil
    var wall: UUID? = nil
    var mark: UUID? = nil
    /// Шаг «Выводы»: те же стены, но подсказка — про трубы и щиток.
    var marking = false
}

/// Единый экран плана: сверху переключатель «Просмотр | Рулетка | Правка», под ним — сам режим.
/// Режимы — прежние экраны (`PlanFullScreen`, `MeasureView`, `PlanEditView`) с общей шапкой:
/// каждый пишет в хранилище сразу, поэтому переключение ничего не теряет.
struct PlanWorkspace: View {
    let projectId: UUID
    let target: PlanTarget
    @EnvironmentObject private var store: ProjectStore
    @State private var mode: PlanMode
    /// Фокус из цели нужен только при первом показе; после переключения режима — без фокуса.
    @State private var switched = false

    init(projectId: UUID, target: PlanTarget) {
        self.projectId = projectId
        self.target = target
        _mode = State(initialValue: target.mode)
    }

    /// Переключатель режима: флаг «переключали» ставится в том же изменении, что и режим —
    /// новый экран уже не получит старый фокус.
    private var modeBinding: Binding<PlanMode> {
        Binding(get: { mode }, set: { new in
            guard new != mode else { return }
            switched = true
            mode = new
        })
    }

    var body: some View {
        let focus = switched ? nil : target
        // «Строится» (тест Т6, п. 21): только «Просмотр | Правка», меток и рулетки нет
        let isUC = store.projects.first(where: { $0.id == projectId })?.isUnderConstruction == true
        let shown: PlanMode = isUC && mode == .measure ? .view : mode
        Group {
            switch shown {
            case .view:
                PlanBrowse(projectId: projectId, mode: modeBinding)
            case .measure:
                MeasureView(projectId: projectId, focusRoom: focus?.focus, focusWall: focus?.wall,
                            focusMark: focus?.mark, mode: modeBinding, marking: target.marking)
            case .edit:
                PlanEditView(projectId: projectId, focus: focus?.focus, mode: modeBinding)
            }
        }
    }
}

/// Переключатель режимов под шапкой экрана.
struct PlanModeBar: View {
    @Binding var mode: PlanMode
    var isUnderConstruction = false

    var body: some View {
        Picker("Режим", selection: $mode.animation(.easeInOut(duration: 0.15))) {
            ForEach(isUnderConstruction ? [PlanMode.view, .edit] : PlanMode.allCases) { m in
                Text(m.title).tag(m)
            }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }
}

/// «Просмотр»: план объекта с учётом замеров и правок.
private struct PlanBrowse: View {
    let projectId: UUID
    @Binding var mode: PlanMode
    @EnvironmentObject private var store: ProjectStore
    @State private var rooms: [PlanRoom] = []
    @State private var isUC = false
    @State private var noFurniture = false

    var body: some View {
        PlanFullScreen(title: "План", rooms: rooms, mode: $mode, isUnderConstruction: isUC, noFurniture: noFurniture)
            .onAppear {
                if let p = store.projects.first(where: { $0.id == projectId }) {
                    rooms = store.adjustedPlans(p).rooms
                    isUC = p.isUnderConstruction
                    noFurniture = p.noFurniture
                }
            }
    }
}
