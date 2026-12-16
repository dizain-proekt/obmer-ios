import SwiftUI

// Общие элементы оформления 0.6.2 (макет `агенты/agent-diziner-interfase/макеты/0.6.2-дизайн-приложения.md`,
// правила — `references/стиль.md`): карточки, одна главная кнопка, плитки, цифры, пилюли, перенос чипов.

/// Карточка на сером фоне экрана: светлая подложка, скругление 16–20 pt, мягкая тень.
struct CardBackground: ViewModifier {
    var radius: CGFloat = 18
    func body(content: Content) -> some View {
        content
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .shadow(color: .black.opacity(0.06), radius: 8, x: 0, y: 2)
    }
}

extension View {
    func card(radius: CGFloat = 18) -> some View { modifier(CardBackground(radius: radius)) }

    /// Стекло поверх плана и камеры: тонкий материал и тонкая обводка, без тяжёлой тени.
    func glass<S: Shape>(_ shape: S) -> some View {
        background(.regularMaterial, in: shape)
            .overlay(shape.stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
    }
}

/// Главная кнопка экрана: залитая акцентным цветом, высота 50 pt, скругление 14 pt.
struct PrimaryButtonStyle: ButtonStyle {
    var tint: Color = .accentColor
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            // крупный шрифт: одна строка, не в край кнопки
            .lineLimit(1).minimumScaleFactor(0.6)
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(tint.opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.35),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Вторичная кнопка рядом с главной: светлая заливка акцентным цветом.
struct SecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(Color.accentColor)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(Color.accentColor.opacity(configuration.isPressed ? 0.2 : 0.12),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .opacity(isEnabled ? 1 : 0.4)
    }
}

/// Плитка инструмента: значок, слово и короткая подпись. Неактивная — бледная.
struct ToolTile: View {
    let icon: String
    let title: String
    let subtitle: String
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 34, height: 34)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1).minimumScaleFactor(0.6)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.6)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .card(radius: 16)
        }
        .buttonStyle(.plain)
        .dimWhenDisabled()
    }
}

/// Полоска пути: кружки шагов, пройденные — зелёные с галочкой. Касание кружка открывает шаг.
struct PathBar: View {
    let steps: [PathStep]
    let done: Set<PathStep>
    let current: PathStep
    let onPick: (PathStep) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(steps.enumerated()), id: \.element) { i, s in
                let ok = done.contains(s), on = s == current
                Button { onPick(s) } label: {
                    VStack(spacing: 5) {
                        ZStack {
                            Circle().fill(on ? Color.accentColor : ok ? Color.green : Color(.systemGray5)).frame(width: 26, height: 26)
                            if ok && !on {
                                Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                            } else {
                                Text("\(i + 1)").font(.system(size: 13, weight: .bold)).foregroundStyle(on ? Color.white : Color.secondary)
                            }
                        }
                        Text(s.title).font(.caption.weight(on ? .semibold : .regular))
                            .foregroundStyle(on ? Color.primary : ok ? TraceColors.okText : Color.secondary)
                            .lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(alignment: .top) {
                        // линия к следующему кружку
                        if i < steps.count - 1 {
                            GeometryReader { g in
                                Rectangle().fill(ok ? Color.green : Color(.systemGray5))
                                    .frame(width: max(g.size.width - 34, 0), height: 2)
                                    .offset(x: g.size.width / 2 + 17, y: 12)
                            }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Шаг \(i + 1): \(s.title)" + (ok ? ", готово" : on ? ", сейчас" : ""))
                .accessibilityIdentifier("path.\(s.rawValue)")
            }
        }
    }
}

/// Цифра с подписью (площадь, помещения, точность).
struct MetricView: View {
    let value: String
    let label: String
    var color: Color = .primary

    var body: some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.title3.weight(.bold)).monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.6)
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity)
    }
}

/// Маленькая пилюля-бейдж: значок и короткий текст цветом.
struct Pill: View {
    let text: String
    var icon: String? = nil
    var color: Color = .secondary

    var body: some View {
        HStack(spacing: 3) {
            if let icon { Image(systemName: icon).font(.system(size: 10, weight: .bold)) }
            Text(text).font(.caption.weight(.semibold)).monospacedDigit()
        }
        .foregroundStyle(color)
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(color.opacity(0.12), in: Capsule())
    }
}

/// Заголовок секции в стиле iOS: мелко, прописными, серым.
struct SectionTitle: View {
    let text: String
    var body: some View {
        Text(text.uppercased())
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
    }
}

/// Раскладка «в строку с переносом» — чипы помещений.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, maxX: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                x = 0
                y += rowH + spacing
                rowH = 0
            }
            x += size.width + spacing
            maxX = max(maxX, x - spacing)
            rowH = max(rowH, size.height)
        }
        return CGSize(width: proposal.width ?? maxX, height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowH + spacing
                rowH = 0
            }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowH = max(rowH, size.height)
        }
    }
}

/// Значок типа помещения. У кухни-гостиной — сковорода и диван рядом (макет 0.7.4 §9), поэтому это картинка,
/// а не одно имя символа: годится и в меню, и на плане.
extension RoomType {
    /// Имена символов, которые есть в этой системе.
    var symbolNames: [String] {
        symbolChoices.map { names in names.first { UIImage(systemName: $0) != nil } ?? names.last ?? "square.dashed" }
    }

    /// Картинка-шаблон (красится цветом текста) высотой около `size` pt.
    @MainActor func iconImage(_ size: CGFloat, weight: UIImage.SymbolWeight = .medium) -> UIImage {
        let key = "\(rawValue)|\(size)|\(weight.rawValue)"
        if let i = RoomIconCache.items[key] { return i }
        let conf = UIImage.SymbolConfiguration(pointSize: size, weight: weight)
        let parts = symbolNames.compactMap { UIImage(systemName: $0, withConfiguration: conf) }
        var out = parts.first ?? UIImage()
        if parts.count > 1 {
            let gap = size * 0.12, k: CGFloat = 0.82
            let sizes = parts.map { CGSize(width: $0.size.width * k, height: $0.size.height * k) }
            let box = CGSize(width: sizes.map(\.width).reduce(0, +) + gap * CGFloat(parts.count - 1), height: sizes.map(\.height).max() ?? size)
            out = UIGraphicsImageRenderer(size: box).image { _ in
                var x: CGFloat = 0
                for (p, s) in zip(parts, sizes) {
                    p.withTintColor(.black, renderingMode: .alwaysOriginal).draw(in: CGRect(x: x, y: box.height - s.height, width: s.width, height: s.height))
                    x += s.width + gap
                }
            }
        }
        out = out.withRenderingMode(.alwaysTemplate)
        RoomIconCache.items[key] = out
        return out
    }
}

@MainActor private enum RoomIconCache { static var items: [String: UIImage] = [:] }

struct RoomIcon: View {
    let type: RoomType
    var size: CGFloat = 17
    var body: some View {
        Image(uiImage: type.iconImage(size)).renderingMode(.template).accessibilityHidden(true)
    }
}

/// Плашка со значком типа: список помещений, советы, съёмка.
struct RoomBadge: View {
    let type: RoomType
    var on = true
    var side: CGFloat = 36
    var body: some View {
        let color = on ? Color.accentColor : Color.secondary
        RoomIcon(type: type, size: side * (type == .kitchenLiving ? 0.29 : 0.46))
            .foregroundStyle(color)
            .frame(width: side, height: side)
            .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: side * 0.28, style: .continuous))
    }
}

/// Площадь «48,4 м²».
func areaText(_ m2: Double) -> String {
    String(format: "%.1f м²", m2).replacingOccurrences(of: ".", with: ",")
}

/// Точность плана по тому, сколько стен уточнили масштаб скана (как в «Замерах»).
func accuracyText(scaleWalls: Int) -> (text: String, good: Bool) {
    if scaleWalls >= 2 { return ("±1 см", true) }
    if scaleWalls == 1 { return ("±1–2 см", true) }
    return ("±2–6 см", false)
}

/// «1 вопрос», «2 вопроса», «5 вопросов».
func plural(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
    let d = n % 10, h = n % 100
    if d == 1 && h != 11 { return "\(n) \(one)" }
    if (2...4).contains(d) && !(12...14).contains(h) { return "\(n) \(few)" }
    return "\(n) \(many)"
}

/// Переключатель мебели с подписью и явным состоянием (тест Т3: диван без подписи был непонятен).
/// Включено — залитая капсула «Мебель», выключено — пустая капсула «Без мебели».
struct FurnitureChip: View {
    @Binding var isOn: Bool
    var height: CGFloat = 36

    var body: some View {
        Button { isOn.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: isOn ? "sofa.fill" : "sofa")
                Text(isOn ? "Мебель" : "Без мебели")
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(isOn ? Color.white : Color.primary)
            .padding(.horizontal, 12)
            .frame(height: height)
            .background(isOn ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.regularMaterial), in: Capsule())
            .overlay(Capsule().stroke(isOn ? Color.clear : Color.primary.opacity(0.25), lineWidth: 1))
            .fixedSize()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isOn ? "Мебель показана" : "Мебель скрыта")
        .accessibilityHint("Нажмите, чтобы " + (isOn ? "скрыть" : "показать"))
    }
}

/// Маленькая картинка-подсказка «комната с мебелью / пустая коробка» для «Что отправить».
struct RoomPictogram: View {
    let furniture: Bool
    var tint: Color = .accentColor

    var body: some View {
        Canvas { ctx, s in
            let room = CGRect(x: 3, y: 3, width: s.width - 6, height: s.height - 6)
            // пол
            ctx.fill(Path(room), with: .color(Color(red: 0.96, green: 0.93, blue: 0.87)))
            // окно сверху и проём двери внизу
            var walls = Path(roundedRect: room, cornerRadius: 1.5)
            walls = walls.strokedPath(StrokeStyle(lineWidth: 3, lineJoin: .round))
            ctx.fill(walls, with: .color(Color(white: 0.25)))
            let win = CGRect(x: room.midX - room.width * 0.2, y: room.minY - 1.5, width: room.width * 0.4, height: 3)
            ctx.fill(Path(win), with: .color(Color(red: 0.35, green: 0.65, blue: 1)))
            let door = CGRect(x: room.minX + room.width * 0.12, y: room.maxY - 1.5, width: room.width * 0.22, height: 3)
            ctx.fill(Path(door), with: .color(.white))
            guard furniture else { return }
            let f = tint.opacity(0.75)
            // диван у правой стены, стол со стульями, шкаф слева
            ctx.fill(Path(roundedRect: CGRect(x: room.maxX - room.width * 0.22, y: room.minY + room.height * 0.2,
                                              width: room.width * 0.16, height: room.height * 0.5), cornerRadius: 2),
                     with: .color(f))
            ctx.fill(Path(ellipseIn: CGRect(x: room.midX - room.width * 0.12, y: room.midY - room.height * 0.12,
                                            width: room.width * 0.24, height: room.height * 0.24)),
                     with: .color(f))
            ctx.fill(Path(roundedRect: CGRect(x: room.minX + 3, y: room.minY + room.height * 0.18,
                                              width: room.width * 0.12, height: room.height * 0.36), cornerRadius: 1.5),
                     with: .color(f))
        }
        .accessibilityHidden(true)
    }
}
