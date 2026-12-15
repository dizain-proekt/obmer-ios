import SwiftUI
import UIKit

/// Режим меток на экране съёмки (0.6): слой касаний камеры и кнопки.
/// Главный способ — крестик в центре и кнопка «Поставить» под большим пальцем;
/// касание камеры — второй способ, работает только в режиме меток.
///
/// Места кнопок даны от нижнего края экрана (макет — iPhone 13 Pro Max, 430×932):
/// «Метки» и «Поставить» — центр на 187 pt от низа, «Готово» — на 102 pt, рейка типов — низ на 278 pt.
/// Мини-модель Apple (по центру внизу) ничем не закрываем.

/// Слой под кнопками: ловит одиночное касание камеры в режиме меток.
struct MarkTapLayer: View {
    @ObservedObject var model: ScanViewModel
    let mapExpanded: Bool
    @State private var touchStart: Date?

    var body: some View {
        GeometryReader { geo in
            Color.clear
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { v in if touchStart == nil { touchStart = v.time } }
                        .onEnded { v in
                            let start = touchStart ?? v.time
                            touchStart = nil
                            // одиночное касание: короче 0,35 с и палец почти не сдвинулся
                            guard v.time.timeIntervalSince(start) < 0.35,
                                  hypot(v.translation.width, v.translation.height) < 10,
                                  allowed(v.startLocation, geo.size) else { return }
                            model.tapCamera(at: v.startLocation)
                        }
                )
        }
        .ignoresSafeArea()
    }

    /// Касания не считаются: верх, мини-карта, сетка 2×4, кнопки справа внизу, мини-модель Apple.
    private func allowed(_ p: CGPoint, _ size: CGSize) -> Bool {
        let W = size.width, H = size.height
        if p.y < 120 { return false }
        if p.x > W - 148 && p.y > H - 505 && p.y < H - 225 { return false }
        if p.x > W - 96 && p.y > H - 235 { return false }
        let map: CGFloat = mapExpanded ? 340 : 150
        if p.x > W - map && p.y < map + 170 { return false }
        if p.x > W * 0.28 && p.x < W * 0.72 && p.y > H - 242 { return false }
        return true
    }
}

/// Кнопки поверх камеры во время съёмки: «Метки» (обычный режим) или рейка типов, крестик,
/// «Поставить», «Готово» и плашка поставленной метки (режим меток).
struct MarkControls: View {
    @ObservedObject var model: ScanViewModel
    let mapExpanded: Bool
    @State private var labelText = ""

    var body: some View {
        ZStack {
            if model.markMode {
                CrosshairView(cross: model.cross, accusative: model.markType.accusative)
                if !mapExpanded {
                    corner(typeGrid, bottom: 233)
                }
                corner(PlaceButton(cross: model.cross,
                                   symbol: model.markType.symbol(),
                                   tint: model.markType.palette().wordLight) { model.placeMark() },
                       bottom: 132)
                corner(doneButton, bottom: 82)
                if let placed = model.placed, let m = model.roomMarks.first(where: { $0.id == placed.id }) {
                    plaque(m, placed)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                        .padding(.leading, 12)
                        .padding(.bottom, 232)
                        .transition(.opacity)
                }
                if let note = model.tapNote {
                    tapNoteView(note)
                }
            } else {
                corner(marksButton, bottom: 140)
            }
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.2), value: model.placed)
        .animation(.easeInOut(duration: 0.15), value: model.tapNote)
        .alert("Удалить метку «\(model.removeTarget.map { model.markTitle($0) } ?? "")»?",
               isPresented: Binding(get: { model.removeTarget != nil }, set: { if !$0 { model.removeTarget = nil } })) {
            Button("Удалить", role: .destructive) {
                if let m = model.removeTarget { model.removeMark(m.id) }
                model.removeTarget = nil
            }
            Button("Оставить", role: .cancel) { model.removeTarget = nil }
        }
        .alert("Что здесь?",
               isPresented: Binding(get: { model.labelTarget != nil }, set: { if !$0 { model.labelTarget = nil } })) {
            TextField("Например, домофон", text: $labelText)
            Button("Готово") {
                let text = labelText.trimmingCharacters(in: .whitespacesAndNewlines)
                if let id = model.labelTarget, !text.isEmpty { model.updateMark(id) { $0.label = text } }
                labelText = ""
                model.labelTarget = nil
            }
            Button("Отмена", role: .cancel) {
                labelText = ""
                model.labelTarget = nil
            }
        }
    }

    /// Строка «почему метка не поставилась» над точкой касания (не под пальцем), не вылезает за края экрана.
    private func tapNoteView(_ note: TapNote) -> some View {
        GeometryReader { geo in
            Text(note.text)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 13))
                .frame(width: 280)
                .position(x: min(max(note.point.x, 148), max(geo.size.width - 148, 148)),
                          y: max(note.point.y - 48, 150))
        }
        .allowsHitTesting(false)
        .transition(.opacity)
    }

    /// Поставить кнопку в правый нижний угол на заданной высоте от низа экрана.
    private func corner<V: View>(_ view: V, bottom: CGFloat, trailing: CGFloat = 12) -> some View {
        view
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .padding(.trailing, trailing)
            .padding(.bottom, bottom)
    }

    // MARK: - Обычный режим: кнопка «Метки»

    private var marksButton: some View {
        Button { model.enterMarkMode() } label: {
            VStack(spacing: 4) {
                Image(systemName: "mappin.and.ellipse")
                    .font(.system(size: 28))
                    .frame(width: 60, height: 60)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().stroke(.white.opacity(0.35), lineWidth: 1))
                    .overlay(alignment: .topTrailing) {
                        if !model.roomMarks.isEmpty {
                            Text("\(model.roomMarks.count)")
                                .font(.caption2.weight(.bold)).monospacedDigit()
                                .padding(.horizontal, 5).frame(minWidth: 20, minHeight: 20)
                                .background(Color.accentColor, in: Capsule())
                                .offset(x: 4, y: -4)
                        }
                    }
                Text("Метки").font(.caption2.weight(.bold))
            }
            .foregroundStyle(.white)
            .environment(\.colorScheme, .dark)
        }
        .accessibilityLabel("Метки: розетки, выключатели, батареи. Поставлено \(model.roomMarks.count)")
    }

    // MARK: - Режим меток

    private var doneButton: some View {
        Button { model.exitMarkMode() } label: {
            Label("Готово", systemImage: "checkmark")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .frame(height: 40)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(.white.opacity(0.35), lineWidth: 1))
                .environment(\.colorScheme, .dark)
        }
    }

    /// Сетка типов 2×4 (132×264 pt): внизу частые, ближе к «Поставить»; у каждой кнопки подпись и цвет группы.
    private var typeGrid: some View {
        let slots = MarkType.grid
        return VStack(spacing: 0) {
            ForEach(0..<4, id: \.self) { row in
                HStack(spacing: 4) {
                    gridSlot(slots[row * 2])
                    gridSlot(slots[row * 2 + 1])
                }
            }
        }
        .frame(width: 132, height: 264)
    }

    @ViewBuilder private func gridSlot(_ type: MarkType?) -> some View {
        if let t = type {
            let selected = model.markType == t
            Button { model.selectMarkType(t) } label: {
                gridCell(symbol: t.symbol(), label: t.camLabel, color: t.palette().cam, selected: selected, showMoreDot: false)
            }
            .accessibilityLabel(t.title)
        } else {
            Menu {
                ForEach(MarkType.extra) { t in
                    Button { model.selectMarkType(t) } label: {
                        Label(t == .other ? "Другое — своя подпись" : t.title, systemImage: t.symbol())
                    }
                }
            } label: {
                let extra = model.extraType
                let selected = extra != nil && extra == model.markType
                gridCell(symbol: extra?.symbol() ?? "ellipsis",
                         label: extra?.camLabel ?? "Ещё",
                         color: (extra?.palette() ?? .other).cam,
                         selected: selected,
                         showMoreDot: extra != nil)
            }
            .accessibilityLabel("Ещё: щиток, другое")
        }
    }

    private func gridCell(symbol: String, label: String, color: Color, selected: Bool, showMoreDot: Bool) -> some View {
        VStack(spacing: 3) {
            Image(systemName: symbol)
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(selected ? Color.black : color)
                .frame(width: 48, height: 48)
                .background {
                    if selected {
                        Circle().fill(color)
                    } else {
                        Circle().fill(.ultraThinMaterial).environment(\.colorScheme, .dark)
                    }
                }
                .overlay(Circle().stroke(.white.opacity(selected ? 1 : 0.28), lineWidth: selected ? 2.5 : 1))
                .overlay(alignment: .bottomTrailing) {
                    if showMoreDot {
                        Image(systemName: "ellipsis").font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white).padding(3)
                            .background(.black.opacity(0.7), in: Circle())
                            .offset(x: 3, y: 3)
                    }
                }
            Text(label)
                .font(.system(size: 10, weight: selected ? .heavy : .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .fixedSize()
                .shadow(color: .black.opacity(0.85), radius: 2, x: 0, y: 1)
        }
        .frame(width: 64, height: 66)
    }

    // MARK: - Плашка «Розетка 4 поставлена»

    private func plaque(_ m: Mark, _ placed: PlacedMark) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .leading, spacing: 3) {
                    Label {
                        Text(m.type.placedText(model.markTitle(m), m.variant)).font(.subheadline.weight(.semibold))
                    } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                    Text(placed.place).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Button { model.removeMark(m.id) } label: {
                    Label("Отменить", systemImage: "arrow.uturn.backward")
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 10).frame(height: 34)
                        .background(Color.white.opacity(0.15), in: Capsule())
                }
            }
            // быстрый выбор — отдельной строкой
            if m.type.maxCount > 1 || !m.type.variants.isEmpty {
                HStack(spacing: 6) { quickChoice(m) }
            }
        }
        .foregroundStyle(.white)
        .padding(12)
        .frame(width: 266, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .environment(\.colorScheme, .dark)
    }

    /// Быстрый выбор на плашке: штук в блоке или вариант (с цветом группы). У остальных типов — только «Отменить».
    @ViewBuilder private func quickChoice(_ m: Mark) -> some View {
        switch m.type {
        case .outlet, .lightSwitch:
            Text("В блоке:").font(.footnote)
            ForEach(1...4, id: \.self) { n in
                chip("\(n)", color: MarkPalette.elec.cam, showDot: false, selected: m.count == n) {
                    model.updateMark(m.id) { $0.count = n }
                }
            }
        case .riser, .water, .vent:
            let current = m.variant ?? m.type.defaultVariant ?? ""
            ForEach(m.type.variants) { v in
                let col = m.type.palette(v.code).cam
                chip(v.short, color: col, showDot: true, selected: current == v.code) {
                    model.updateMark(m.id) { $0.variant = v.code }
                }
            }
        default:
            EmptyView()
        }
    }

    private func chip(_ text: String, color: Color, showDot: Bool, selected: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if showDot && !selected {
                    Circle().fill(color).frame(width: 9, height: 9)
                }
                Text(text)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                    .fixedSize()
            }
            .foregroundStyle(selected ? Color.black : Color.white)
            .padding(.horizontal, 8)
            .frame(minWidth: 30, minHeight: 34)
            .background(selected ? color : Color.white.opacity(0.15), in: RoundedRectangle(cornerRadius: 9))
        }
    }
}

/// Крестик в центре экрана и подпись над ним (чтобы не пересекалась с сеткой 2×4).
struct CrosshairView: View {
    @ObservedObject var cross: CrosshairModel
    let accusative: String

    var body: some View {
        let st = cross.state
        let ok = st.kind == .ok
        let color: Color = ok || st.kind == .idle ? .white : st.kind == .gray ? Color(white: 0.75) : .orange
        ZStack {
            Circle().fill(.black.opacity(0.25))
            Circle().stroke(color, style: StrokeStyle(lineWidth: 2.2, dash: ok || st.kind == .idle ? [] : [5, 4]))
            Circle().fill(color).frame(width: 4, height: 4)
        }
        .frame(width: 30, height: 30)
        .overlay(alignment: .bottom) {
            captionView(st)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 13))
                .frame(width: 200, alignment: .bottom)
                .offset(y: -44)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
        .accessibilityLabel(st.text.isEmpty ? "Наведите крестик на \(accusative)" : st.text)
    }

    @ViewBuilder private func captionView(_ st: CrossState) -> some View {
        if st.kind == .idle || st.text.isEmpty {
            Text("Наведите крестик на \(accusative)")
        } else if let pref = st.boldPrefix {
            Text(pref).fontWeight(.heavy) + Text(" · \(st.text)")
        } else {
            Text(st.text)
        }
    }
}

/// Большая белая кнопка «Поставить». Серая, пока точка под крестиком не годится.
struct PlaceButton: View {
    @ObservedObject var cross: CrosshairModel
    let symbol: String
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 34, weight: .medium))
                    .foregroundStyle(tint)
                    .frame(width: 76, height: 76)
                    .background(.white, in: Circle())
                    .shadow(radius: 5)
                Text("Поставить").font(.caption2.weight(.bold)).foregroundStyle(.white)
            }
        }
        .dimWhenDisabled()
        .disabled(cross.state.kind != .ok)
        .accessibilityLabel("Поставить метку")
    }
}
