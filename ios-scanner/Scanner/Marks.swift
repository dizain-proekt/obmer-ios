import CoreGraphics
import Foundation
import SwiftUI
import UIKit

/// Метки инженерии (0.6): розетки, выключатели, свет, батареи, стояки, вода, щиток, вентиляция.
///
/// При съёмке метка — точка мира и нормаль (стены RoomPlan ещё «плывут»). При «Комната готова»
/// она привязывается к ближайшей стене итогового скана: along — от левого угла, если смотреть
/// на стену изнутри (как у проёмов), height — от пола, offset — от стены в комнату.
/// Значения по LiDAR лежат в масштабе скана; то, что введено рулеткой, — отдельно в `tape` (мм).
/// При пересчёте плана замерами метка едет вместе со своей стеной (та же доля длины, как проёмы).

/// Тип метки. Порядок — как в меню и на рейке: частые первыми.
enum MarkType: String, Codable, CaseIterable, Identifiable {
    case outlet
    case lightSwitch = "switch"
    case light, radiator, riser, water, panel, vent, other

    var id: String { rawValue }

    /// Сетка 2×4 в камере (сверху вниз, слева направо; nil — кнопка «Ещё»). Внизу частые, ближе к «Поставить».
    static let grid: [MarkType?] = [.vent, nil, .water, .riser, .light, .radiator, .outlet, .lightSwitch]
    static let extra: [MarkType] = [.panel, .other]

    /// Короткая подпись клетки в камере (0.6.1).
    var camLabel: String {
        switch self {
        case .outlet: return "Розетка"
        case .lightSwitch: return "Выключатель"
        case .light: return "Свет"
        case .radiator: return "Батарея"
        case .riser: return "Стояк"
        case .water: return "Вода, слив"
        case .panel: return "Щиток"
        case .vent: return "Вентиляция"
        case .other: return "Другое"
        }
    }

    func palette(_ variant: String? = nil) -> MarkPalette {
        MarkPalette.group(for: self, variant: variant)
    }

    var title: String {
        switch self {
        case .outlet: return "Розетка"
        case .lightSwitch: return "Выключатель"
        case .light: return "Свет"
        case .radiator: return "Батарея"
        case .riser: return "Стояк, труба"
        case .water: return "Вода и слив"
        case .panel: return "Щиток"
        case .vent: return "Вентиляция, кондиционер"
        case .other: return "Другое"
        }
    }

    /// Короткое имя для карточки и номера: «Розетка 4», «Кондиционер 1».
    func name(_ variant: String?) -> String {
        switch self {
        case .outlet: return "Розетка"
        case .lightSwitch: return "Выключатель"
        case .light: return "Свет"
        case .radiator: return "Батарея"
        case .riser: return "Стояк"
        case .water: return variant == "drain" ? "Слив" : "Вода"
        case .panel: return "Щиток"
        case .vent: return variant == "ac" ? "Кондиционер" : "Вентиляция"
        case .other: return "Другое"
        }
    }

    /// «Наведите крестик на …».
    var accusative: String {
        switch self {
        case .outlet: return "розетку"
        case .lightSwitch: return "выключатель"
        case .light: return "вывод света"
        case .radiator: return "батарею"
        case .riser: return "стояк или трубу"
        case .water: return "вывод воды или слив"
        case .panel: return "щиток"
        case .vent: return "вентиляцию или кондиционер"
        case .other: return "нужное место"
        }
    }

    /// «Коснитесь стены, где …», «Здесь уже есть …».
    var nominative: String {
        switch self {
        case .outlet: return "розетка"
        case .lightSwitch: return "выключатель"
        case .light: return "свет"
        case .radiator: return "батарея"
        case .riser: return "стояк"
        case .water: return "вода или слив"
        case .panel: return "щиток"
        case .vent: return "вентиляция или кондиционер"
        case .other: return "метка"
        }
    }

    /// «Розетка 4 поставлена», «Стояк 1 поставлен» — для плашки при съёмке.
    func placedText(_ title: String, _ variant: String?) -> String {
        switch self {
        case .outlet, .radiator: return "\(title) поставлена"
        case .water: return variant == "drain" ? "\(title) поставлен" : "\(title) поставлена"
        case .vent: return variant == "ac" ? "\(title) поставлен" : "\(title) поставлена"
        case .lightSwitch, .light, .riser, .panel: return "\(title) поставлен"
        case .other: return "\(title): метка поставлена"
        }
    }

    /// Для строки «Метки: 11 — розетки 6, выключатель 1».
    func counted(_ n: Int) -> String {
        let many = n > 1
        switch self {
        case .outlet: return many ? "розетки" : "розетка"
        case .lightSwitch: return many ? "выключатели" : "выключатель"
        case .light: return "свет"
        case .radiator: return many ? "батареи" : "батарея"
        case .riser: return many ? "стояки" : "стояк"
        case .water: return "вода и слив"
        case .panel: return many ? "щитки" : "щиток"
        case .vent: return "вентиляция"
        case .other: return "другое"
        }
    }

    /// SF Symbol типа. Если основного символа в этой iOS нет — запасной, иначе кружок.
    func symbol(_ variant: String? = nil) -> String {
        let names: [String]
        switch self {
        case .outlet: names = ["poweroutlet.type.f.square", "poweroutlet.type.f"]
        case .lightSwitch: names = ["lightswitch.on.square", "lightswitch.on"]
        case .light: names = ["lamp.ceiling.fill", "lamp.ceiling"]
        case .radiator: names = ["heater.vertical.fill", "heater.vertical"]
        case .riser: names = ["pipe.and.drop", "cylinder"]
        case .water: names = ["spigot.fill", "spigot"]
        case .panel: names = ["bolt.square"]
        case .vent: names = variant == "ac" ? ["air.conditioner.horizontal", "fan"] : ["fan"]
        case .other: names = ["tag"]
        }
        return MarkSymbolName.safe(names)
    }

    struct Variant: Identifiable {
        let code: String
        let title: String
        /// Короткое имя для кнопки на плашке и буква на плане.
        let short: String
        let letter: String
        var id: String { code }
    }

    /// Варианты типа. У розетки «обычная» — пустой код (variant == nil).
    var variants: [Variant] {
        switch self {
        case .outlet:
            return [.init(code: "", title: "Обычная", short: "Обычная", letter: ""),
                    .init(code: "power", title: "Силовая", short: "Силовая", letter: ""),
                    .init(code: "data", title: "Интернет, ТВ", short: "Интернет", letter: "")]
        case .riser:
            return [.init(code: "water", title: "Вода", short: "Вода", letter: "В"),
                    .init(code: "sewer", title: "Канализация", short: "Канал.", letter: "К"),
                    .init(code: "heating", title: "Отопление", short: "Отопл.", letter: "О"),
                    .init(code: "gas", title: "Газ", short: "Газ", letter: "Г")]
        case .water:
            return [.init(code: "cold", title: "Холодная", short: "Холодн.", letter: "Х"),
                    .init(code: "hot", title: "Горячая", short: "Горяч.", letter: "Г"),
                    .init(code: "drain", title: "Слив", short: "Слив", letter: "С")]
        case .vent:
            return [.init(code: "duct", title: "Вентканал", short: "Вентканал", letter: ""),
                    .init(code: "ac", title: "Кондиционер", short: "Кондиц.", letter: "")]
        default:
            return []
        }
    }

    var defaultVariant: String? {
        switch self {
        case .riser: return "water"
        case .water: return "cold"
        case .vent: return "duct"
        default: return nil
        }
    }

    /// Сколько штук может быть в блоке (розетки, клавиши). 1 — блока нет.
    var maxCount: Int { self == .outlet ? 6 : self == .lightSwitch ? 4 : 1 }
}

/// Группы и цвета меток инженерии (0.6.1): одинаковые в камере, на плане и в PDF.
enum MarkPalette: String, CaseIterable {
    case elec, cold, hot, sewer, gas, air, other

    static func group(for type: MarkType, variant: String? = nil) -> MarkPalette {
        let v = variant ?? type.defaultVariant
        switch type {
        case .outlet, .lightSwitch, .light, .panel: return .elec
        case .radiator: return .hot
        case .water:
            if v == "hot" { return .hot }
            if v == "drain" { return .sewer }
            return .cold
        case .riser:
            if v == "sewer" { return .sewer }
            if v == "heating" { return .hot }
            if v == "gas" { return .gas }
            return .cold
        case .vent: return .air
        case .other: return .other
        }
    }

    /// Кнопка в камере, на тёмном фоне.
    var cam: Color {
        switch self {
        case .elec: return Self.hex(0xFFD60A)
        case .cold: return Self.hex(0x5AC8FA)
        case .hot: return Self.hex(0xFF6B5A)
        case .sewer: return Self.hex(0xC9A27E)
        case .gas: return Self.hex(0xFFB340)
        case .air: return Self.hex(0xC08CFF)
        case .other: return Self.hex(0xD1D1D6)
        }
    }

    /// Заливка кружка на плане и в PDF.
    var fill: Color {
        switch self {
        case .elec: return Self.hex(0xFFCC00)
        case .cold: return Self.hex(0x1E90D6)
        case .hot: return Self.hex(0xE5483A)
        case .sewer: return Self.hex(0x8B6A4F)
        case .gas: return Self.hex(0xF2A900)
        case .air: return Self.hex(0x8E5CD9)
        case .other: return Self.hex(0x8E8E93)
        }
    }

    /// Цвет рисунка внутри кружка (чёрный на жёлтом/газе, белый на остальных).
    var ink: Color {
        switch self {
        case .elec, .gas: return Self.hex(0x1C1C1E)
        default: return .white
        }
    }

    /// Слово-вариант на светлом фоне (и значок на белой кнопке «Поставить» / в списках).
    var wordLight: Color {
        switch self {
        case .elec: return Self.hex(0xB38600)
        case .cold: return Self.hex(0x0A6FA8)
        case .hot: return Self.hex(0xC7362A)
        case .sewer: return Self.hex(0x6E523B)
        case .gas: return Self.hex(0xB07A00)
        case .air: return Self.hex(0x6E3FB8)
        case .other: return Self.hex(0x636366)
        }
    }

    /// Слово-вариант на тёмном фоне.
    var wordDark: Color { cam }

    func word(dark: Bool) -> Color { dark ? wordDark : wordLight }

    private static func hex(_ v: UInt32) -> Color {
        Color(red: Double((v >> 16) & 0xFF) / 255,
              green: Double((v >> 8) & 0xFF) / 255,
              blue: Double(v & 0xFF) / 255)
    }
}

/// Проверка, что SF Symbol есть в этой версии iOS (вызывается только с главного потока, из экранов).
enum MarkSymbolName {
    private static var cache: [String: String] = [:]

    static func safe(_ name: String) -> String { safe([name]) }

    static func safe(_ candidates: [String]) -> String {
        let key = candidates.joined(separator: "|")
        if let c = cache[key] { return c }
        let found = candidates.first { UIImage(systemName: $0) != nil } ?? "circle"
        cache[key] = found
        return found
    }
}

/// Размеры метки, которые вводят рулеткой. Ключи словаря `Mark.tape`.
/// У меток с размером (батарея, щиток, вентиляция) меряют до края и до низа — `left`, `bottom`;
/// у остальных до середины — `along`, `height`.
enum MarkField: String, CaseIterable {
    case along, height, offset, left, bottom, width, sizeHeight, diameter

    /// Ключ поля ввода на листе «Стена» (и подписи размера на развёртке).
    func key(_ mark: UUID) -> String { "mark|\(mark.uuidString)|\(rawValue)" }
}

struct Mark: Codable, Identifiable, Equatable {
    var id = UUID()
    var roomId: UUID
    var type: MarkType
    /// power/data; water/sewer/heating/gas; cold/hot/drain; duct/ac. nil — обычная.
    var variant: String?
    /// Штук в блоке (розетки, клавиши выключателя).
    var count = 1
    /// На чём стоит: wall, ceiling, floor.
    var surface: String?
    /// Стена итогового скана — после «Комната готова» (или после добавления на виде стены).
    var wallId: UUID?
    /// По LiDAR или «по чертежу» (после перетаскивания), м, в масштабе скана:
    /// от левого угла стены до середины, от пола до середины, от стены в комнату.
    var along: Double?
    var height: Double?
    var offset: Double?
    /// Введено рулеткой, мм. Ключи — `MarkField`.
    var tape: [String: Int] = [:]
    var label: String?
    var note: String?
    /// Стоит дальше допуска от стены (розетка «на холодильнике») — проверить в «Замерах».
    var farFromWall = false
    /// Убрана в «Правке плана» (можно вернуть).
    var deleted = false
    /// Точка сеанса AR и нормаль поверхности к камере — для привязки и проверки.
    var world: [Float]?
    var normal: [Float]?
    /// Есть фото «Фото меток/<id>.jpg».
    var photo = false
    /// Место задано вручную: метку добавили на виде стены или подвинули пальцем («по чертежу», не по LiDAR).
    var manual = false
    var date = Date()

    init(roomId: UUID, type: MarkType) {
        self.roomId = roomId
        self.type = type
    }

    /// Читаем терпимо: нет поля — значение по умолчанию, незнакомый тип — «Другое».
    /// Одна непонятная метка не должна мешать открыть весь объект.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        roomId = try c.decode(UUID.self, forKey: .roomId)
        type = MarkType(rawValue: (try? c.decode(String.self, forKey: .type)) ?? "") ?? .other
        variant = try? c.decode(String.self, forKey: .variant)
        count = (try? c.decode(Int.self, forKey: .count)) ?? 1
        surface = try? c.decode(String.self, forKey: .surface)
        wallId = try? c.decode(UUID.self, forKey: .wallId)
        along = try? c.decode(Double.self, forKey: .along)
        height = try? c.decode(Double.self, forKey: .height)
        offset = try? c.decode(Double.self, forKey: .offset)
        tape = (try? c.decode([String: Int].self, forKey: .tape)) ?? [:]
        label = try? c.decode(String.self, forKey: .label)
        note = try? c.decode(String.self, forKey: .note)
        farFromWall = (try? c.decode(Bool.self, forKey: .farFromWall)) ?? false
        deleted = (try? c.decode(Bool.self, forKey: .deleted)) ?? false
        world = try? c.decode([Float].self, forKey: .world)
        normal = try? c.decode([Float].self, forKey: .normal)
        photo = (try? c.decode(Bool.self, forKey: .photo)) ?? false
        manual = (try? c.decode(Bool.self, forKey: .manual)) ?? false
        date = (try? c.decode(Date.self, forKey: .date)) ?? Date()
    }

    var onCeiling: Bool { surface == "ceiling" }
    var onFloor: Bool { surface == "floor" }

    /// Метка с размером на стене (батарея, щиток, вентиляция, кондиционер).
    var isBox: Bool { !onCeiling && (type == .radiator || type == .panel || type == .vent) }

    func meters(_ f: MarkField) -> Double? { tape[f.rawValue].map { Double($0) / 1000 } }

    /// Размер по умолчанию, пока не ввели рулеткой, м.
    var defaultSize: (w: Double, h: Double) {
        switch type {
        case .radiator: return (0.8, 0.5)
        case .panel: return (0.3, 0.4)
        case .vent: return variant == "ac" ? (0.8, 0.3) : (0.15, 0.15)
        default: return (0.08, 0.08)
        }
    }

    var width: Double { meters(.width) ?? defaultSize.w }
    var sizeHeight: Double { meters(.sizeHeight) ?? defaultSize.h }
    /// Размер введён рулеткой (иначе батарея на плане пунктиром).
    var sized: Bool { tape[MarkField.width.rawValue] != nil && tape[MarkField.sizeHeight.rawValue] != nil }

    var defaultDiameter: Double {
        if type == .riser {
            switch variant {
            case "sewer": return 0.11
            case "gas": return 0.025
            default: return 0.032
            }
        }
        return 0.05
    }

    var diameter: Double { meters(.diameter) ?? defaultDiameter }

    /// Буква на плане: В, К, О, Г у стояка; Х, Г, С у воды.
    var letter: String {
        let code = variant ?? type.defaultVariant ?? ""
        return type.variants.first { $0.code == code }?.letter ?? ""
    }

    var variantTitle: String? {
        let code = variant ?? type.defaultVariant ?? ""
        return type.variants.first { $0.code == code }?.title
    }

    /// Группа и цвета метки (с учётом варианта).
    var palette: MarkPalette { MarkPalette.group(for: type, variant: variant) }

    /// Короткое слово рядом со значком на плане и в PDF (nil — слово не нужно).
    var planWord: String? {
        switch type {
        case .outlet:
            if variant == "power" { return "силовая" }
            if variant == "data" { return "интернет" }
            return nil
        case .water:
            let v = variant ?? "cold"
            if v == "hot" { return "горячая" }
            if v == "drain" { return "слив" }
            return "холодная"
        case .riser:
            let v = variant ?? "water"
            if v == "sewer" { return "канализ." }
            if v == "heating" { return "отопл." }
            if v == "gas" { return "газ" }
            return "вода"
        case .other:
            let l = (label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return l.isEmpty ? nil : String(l.prefix(10))
        default:
            return nil
        }
    }

    /// Сменить тип. Размеры рулеткой до края/низа и до середины пересчитываются друг в друга.
    mutating func setType(_ t: MarkType) {
        guard t != type else { return }
        let centerAlong = isBox ? meters(.left).map { $0 + width / 2 } : meters(.along)
        let centerHeight = isBox ? meters(.bottom).map { $0 + sizeHeight / 2 } : meters(.height)
        type = t
        variant = t.defaultVariant
        count = min(max(count, 1), t.maxCount)
        // на потолке бывают только свет, вентиляция и «другое», на полу — стояк, вода и «другое»
        if onCeiling && !(t == .light || t == .vent || t == .other) { surface = "wall" }
        if onFloor && !(t == .riser || t == .water || t == .other) { surface = "wall" }
        for f in [MarkField.along, .left, .height, .bottom, .width, .sizeHeight, .diameter] { tape[f.rawValue] = nil }
        if let a = centerAlong {
            let v = isBox ? max(a - width / 2, 0) : a
            tape[(isBox ? MarkField.left : MarkField.along).rawValue] = Int((v * 1000).rounded())
        }
        if let h = centerHeight {
            let v = isBox ? max(h - sizeHeight / 2, 0) : h
            tape[(isBox ? MarkField.bottom : MarkField.height).rawValue] = Int((v * 1000).rounded())
        }
    }

    /// «Розетка 4»: номер внутри помещения по типу, в порядке постановки. У «Другого» — подпись.
    static func title(_ m: Mark, among all: [Mark]) -> String {
        if m.type == .other {
            let l = (m.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return l.isEmpty ? "Другое" : l
        }
        // номер считаем при показе (не храним): по показанному имени — «Слив 1», «Кондиционер 1»,
        // а не «Слив 3» после двух «Вод»; убранная метка номера не занимает
        let name = m.type.name(m.variant)
        guard !m.deleted else { return name }
        let same = all.filter { $0.roomId == m.roomId && !$0.deleted && $0.type.name($0.variant) == name }
        let n = (same.firstIndex { $0.id == m.id } ?? same.count) + 1
        return "\(name) \(n)"
    }
}

/// Сколько меток типа в помещении (для строки значков).
struct MarkCount: Identifiable {
    let type: MarkType
    let count: Int
    var id: String { type.rawValue }
}

extension ScanProject {
    /// Метки помещения (без убранных в «Правке плана»).
    func marks(in room: UUID) -> [Mark] {
        (marks ?? []).filter { $0.roomId == room && !$0.deleted }
    }

    func markTitle(_ m: Mark) -> String { Mark.title(m, among: marks ?? []) }

    func markCounts(room: UUID) -> [MarkCount] {
        let list = marks(in: room)
        return MarkType.allCases.compactMap { t -> MarkCount? in
            let n = list.filter { $0.type == t }.count
            return n > 0 ? MarkCount(type: t, count: n) : nil
        }
    }

    /// «Метки: 11 — розетки 6, выключатель 1, свет 1». Меток нет — nil.
    func markSummary(room: UUID) -> String? {
        let counts = markCounts(room: room)
        guard !counts.isEmpty else { return nil }
        let total = counts.map(\.count).reduce(0, +)
        return "Метки: \(total) — " + counts.map { "\($0.type.counted($0.count)) \($0.count)" }.joined(separator: ", ")
    }

    /// Замечания по меткам, которые стоят далеко от стены: «Розетка 5 стоит дальше 15 см от стены».
    func farMarks(room: UUID) -> [(id: UUID, text: String)] {
        marks(in: room).filter(\.farFromWall).map { m -> (id: UUID, text: String) in
            let cm = Int(((PlanMarks.tolerance(m) ?? 0.15) * 100).rounded())
            return (m.id, "\(markTitle(m)) стоит дальше \(cm) см от стены — проверьте в «Замерах»")
        }
    }
}

/// Метка на плане: итоговое место после привязки и расчёта по замерам.
struct PlanMark: Identifiable {
    var mark: Mark
    var id: UUID { mark.id }
    var wall: UUID?
    /// От левого угла стены до середины метки, от пола до середины, от стены в комнату — м, итог.
    var along = 0.0
    var height = 0.0
    var offset = 0.0
    /// Точка на линии стены и сама метка на плане.
    var base = CGPoint.zero
    var point = CGPoint.zero
    /// Вдоль стены вправо (если смотреть изнутри) и от стены в комнату.
    var u = CGPoint(x: 1, y: 0)
    var inward = CGPoint(x: 0, y: 1)
    var wallLength = 0.0
    /// Длина стены в скане и поправка масштаба — чтобы пересчитать место после замеров
    /// и перевести перетаскивание обратно в масштаб скана.
    var rawWallLength = 0.0
    var scale = 1.0

    /// Во сколько раз стена после расчёта длиннее, чем в скане.
    var kAlong: Double { rawWallLength > 0.001 && wallLength > 0 ? wallLength / rawWallLength : 1 }

    /// Значок рисуется в самой точке (потолок, пол, скан без стен), а не у стены.
    var free: Bool { wall == nil || mark.onCeiling || (mark.onFloor && mark.type != .riser) }

    /// Левый край и низ — для меток с размером; у остальных совпадают с серединой.
    var left: Double { along - (mark.isBox ? mark.width / 2 : 0) }
    var bottom: Double { height - (mark.isBox ? mark.sizeHeight / 2 : 0) }

    var alongField: MarkField { mark.isBox ? .left : .along }
    var heightField: MarkField { mark.isBox ? .bottom : .height }
    var alongTape: Bool { mark.tape[alongField.rawValue] != nil }
    var heightTape: Bool { mark.tape[heightField.rawValue] != nil }
    var offsetTape: Bool { mark.tape[MarkField.offset.rawValue] != nil }
}

enum PlanMarks {
    /// Разложить метки объекта по помещениям (план по скану, до расчёта по замерам).
    static func attach(_ marks: [Mark]?, to rooms: [PlanRoom]) -> [PlanRoom] {
        let all = marks ?? []
        return rooms.map { room in
            var r = room
            r.marks = all.filter { $0.roomId == room.id }.map { m -> PlanMark in
                let raw = room.walls.first { $0.id == m.wallId }?.length ?? 0
                return resolve(m, in: room, rawLength: raw, scale: 1)
            }
            return r
        }
    }

    /// Итоговое место метки в помещении.
    /// rawLength — длина её стены в скане, scale — поправка масштаба скана (1 — без замеров).
    /// Вдоль стены: рулетка — точно от левого угла; иначе та же доля длины стены, что в скане
    /// (так же переезжают проёмы — метка не уходит от соседнего окна).
    static func resolve(_ m: Mark, in room: PlanRoom, rawLength: Double, scale s: Double) -> PlanMark {
        var pm = PlanMark(mark: m)
        pm.scale = s
        pm.rawWallLength = rawLength
        let tapeHeight = m.isBox ? m.meters(.bottom).map { $0 + m.sizeHeight / 2 } : m.meters(.height)
        pm.height = tapeHeight ?? (m.height ?? 0) * s
        // метка на потолке — на высоте потолка помещения (в том числе измеренной рулеткой)
        if m.onCeiling, room.height > 0 { pm.height = room.height }
        pm.offset = max(m.meters(.offset) ?? (m.offset ?? 0) * s, 0)
        guard let wid = m.wallId, let wall = room.walls.first(where: { $0.id == wid }) else {
            // стены нет (скан без стен) — точка как снята
            if let w = m.world, w.count == 3 {
                pm.point = CGPoint(x: CGFloat(Double(w[0]) * s), y: CGFloat(Double(w[2]) * s))
            } else {
                pm.point = room.center
            }
            pm.base = pm.point
            return pm
        }
        let f = room.viewFrame(of: wall)
        pm.wall = wid
        pm.wallLength = f.length
        pm.u = f.u
        pm.inward = room.inward(of: wall)
        let k = rawLength > 0.001 ? f.length / rawLength : 1
        let tapeAlong = m.isBox ? m.meters(.left).map { $0 + m.width / 2 } : m.meters(.along)
        pm.along = min(max(tapeAlong ?? (m.along ?? 0) * k, 0), f.length)
        pm.base = f.origin + f.u * CGFloat(pm.along)
        pm.point = pm.base + pm.inward * CGFloat(pm.offset)
        return pm
    }

    /// Допуск «у стены», м. nil — метке не обязательно быть у стены.
    static func tolerance(_ m: Mark) -> Double? {
        if m.onCeiling { return nil }
        switch m.type {
        case .outlet, .lightSwitch, .panel, .light: return 0.15
        case .water: return m.onFloor ? 0.40 : 0.15
        case .radiator: return 0.35
        case .riser: return m.onFloor ? 0.40 : 0.35
        case .vent: return m.variant == "ac" ? 0.35 : 0.15
        case .other: return nil
        }
    }

    /// «Комната готова»: привязать метки (точки мира) к стенам итогового скана.
    /// Стена — ближайшая к точке; у угла помогает нормаль: поверхность метки смотрит туда же,
    /// куда стена (внутрь комнаты), иначе стене штраф 25 см. Проверено прототипом marks_proto.py.
    static func bind(_ marks: [Mark], room: PlanRoom, floorY: Float?) -> [Mark] {
        marks.map { m0 -> Mark in
            var m = m0
            guard let w = m.world, w.count == 3 else { return m }
            let p = CGPoint(x: CGFloat(w[0]), y: CGFloat(w[2]))
            if let floorY { m.height = Double(max(w[1] - floorY, 0)) }
            var facing: CGPoint?
            if let n = m.normal, n.count == 3, abs(n[1]) < 0.5 {
                let h = CGPoint(x: CGFloat(n[0]), y: CGFloat(n[2]))
                if h.length > 0.3 { facing = h * (1 / h.length) }
            }
            var best: (cost: CGFloat, wall: PlanRoom.Seg, inward: CGPoint)?
            for wall in room.walls where wall.length > 0.05 {
                let inw = room.inward(of: wall)
                var d = distance(p, wall.a, wall.b)
                if let facing, facing.x * inw.x + facing.y * inw.y < 0.5 { d += 0.25 }
                if best == nil || d < best!.cost { best = (d, wall, inw) }
            }
            guard let hit = best else { return m }
            let off = Double((p.x - hit.wall.a.x) * hit.inward.x + (p.y - hit.wall.a.y) * hit.inward.y)
            m.wallId = hit.wall.id
            m.along = min(max(room.along(p, wall: hit.wall), 0), hit.wall.length)
            m.offset = max(off, 0)
            if let tol = tolerance(m) { m.farFromWall = abs(off) > tol } else { m.farFromWall = false }
            return m
        }
    }

    /// Расстояние от точки до отрезка на плане, м.
    static func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let ab = b - a
        let l2 = max(ab.x * ab.x + ab.y * ab.y, 0.000001)
        let t = min(max(((p.x - a.x) * ab.x + (p.y - a.y) * ab.y) / l2, 0), 1)
        return hypot(p.x - (a.x + ab.x * t), p.y - (a.y + ab.y * t))
    }
}
