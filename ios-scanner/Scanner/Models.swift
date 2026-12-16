import CoreGraphics
import Foundation

/// Тип помещения. Названия общие — подходят к любой квартире; «Другое» — своё название.
enum RoomType: String, Codable, CaseIterable, Identifiable {
    case living, bedroom, kids, study, kitchen, kitchenLiving, hallway, corridor
    case bathroom, toilet, combinedBath, laundry, balcony, loggia, wardrobe, storage, other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .living: return "Гостиная"
        case .bedroom: return "Спальня"
        case .kids: return "Детская"
        case .study: return "Кабинет"
        case .kitchen: return "Кухня"
        case .kitchenLiving: return "Кухня-гостиная"
        // «Прихожая» и «Коридор» — один тип (0.7.4); `corridor` остаётся только ради старых объектов
        case .hallway, .corridor: return "Прихожая-коридор"
        case .bathroom: return "Ванная"
        case .toilet: return "Туалет"
        case .combinedBath: return "Санузел"
        case .laundry: return "Постирочная"
        case .balcony: return "Балкон"
        case .loggia: return "Лоджия"
        case .wardrobe: return "Гардеробная"
        case .storage: return "Кладовая"
        case .other: return "Своё название"
        }
    }

    /// Типы для выбора: 16 штук, сначала частые (макет 0.7.4 §9).
    static let menu: [RoomType] = [.kitchenLiving, .living, .bedroom, .kids, .study, .kitchen, .hallway, .combinedBath,
                                   .bathroom, .toilet, .laundry, .balcony, .loggia, .wardrobe, .storage, .other]

    /// Значки типа: у кухни-гостиной — два рядом. Второе имя в паре — запасное, если первого нет в системе.
    var symbolChoices: [[String]] {
        switch self {
        case .kitchenLiving: return [["frying.pan", "fork.knife"], ["sofa"]]
        case .living: return [["sofa"]]
        case .bedroom: return [["bed.double"]]
        case .kids: return [["teddybear", "figure.and.child.holdinghands"]]
        case .study: return [["desktopcomputer"]]
        case .kitchen: return [["frying.pan", "fork.knife"]]
        case .hallway, .corridor: return [["door.left.hand.open"]]
        case .bathroom: return [["bathtub"]]
        case .toilet: return [["toilet"]]
        case .combinedBath: return [["shower"]]
        case .laundry: return [["washer"]]
        case .balcony: return [["sun.max"]]
        case .loggia: return [["window.casement", "window.vertical.closed"]]
        case .wardrobe: return [["hanger", "tshirt"]]
        case .storage: return [["shippingbox"]]
        case .other: return [["pencil"]]
        }
    }

    /// Имя помещения по умолчанию.
    var shortTitle: String {
        self == .other ? "Помещение" : title
    }

    /// Летнее помещение: в площадь квартиры входит с понижающим коэффициентом
    /// (как у застройщиков и БТИ: балкон ×0,3, лоджия ×0,5). nil — обычное помещение.
    var summerFactor: Double? {
        switch self {
        case .balcony: return 0.3
        case .loggia: return 0.5
        default: return nil
        }
    }
}

extension RoomEntry {
    /// Коэффициент летнего помещения. До 0.7.2 тип был один — «Балкон / лоджия» (×0,3);
    /// если такое помещение назвали просто «Лоджия» — ×0,5.
    var summerFactor: Double? {
        if type == .balcony {
            let n = name.lowercased()
            if n.contains("лодж") && !n.contains("балкон") { return 0.5 }
        }
        return type.summerFactor
    }
}

/// Площадь квартиры (0.7.2, тест Т6): помещения без летних — отдельно, балконы и лоджии —
/// с коэффициентом, как пишут застройщики: «41,4 м² · с балконом 42,1 м²».
struct ApartmentArea: Equatable {
    /// Площадь помещений без балконов и лоджий, м².
    var rooms: Double = 0
    /// Балконы и лоджии целиком (по обводке или скану), м².
    var summerFull: Double = 0
    /// Балконы и лоджии с коэффициентом, м².
    var summerReduced: Double = 0
    var balconies = 0
    var loggias = 0
    /// Площадь летних взята с плана застройщика (там она официальная), а не по обводке.
    var summerFromPlan = false

    var total: Double { rooms + summerReduced }
    var hasSummer: Bool { balconies + loggias > 0 }

    /// «с балконом», «с лоджией», «с балконами», «с балконом и лоджией».
    var withWord: String {
        if balconies > 0 && loggias > 0 { return "с балконом и лоджией" }
        if loggias > 0 { return loggias == 1 ? "с лоджией" : "с лоджиями" }
        return balconies == 1 ? "с балконом" : "с балконами"
    }

    /// «без балкона», «без лоджии», «без балкона и лоджии».
    var withoutWord: String {
        if balconies > 0 && loggias > 0 { return "балкона и лоджии" }
        if loggias > 0 { return loggias == 1 ? "лоджии" : "лоджий" }
        return balconies == 1 ? "балкона" : "балконов"
    }

    /// Коэффициенты летних помещений, как они вошли в итог (из таблички застройщика или 0,3 / 0,5).
    var factors: [Double] = []

    /// «×0,3» / «×0,5» / «×1» / «×0,3 и ×0,5».
    var factorText: String { Array(Set(factors)).sorted().map(Self.times).joined(separator: " и ") }

    static func times(_ f: Double) -> String {
        "×" + (abs(f - f.rounded()) < 0.001 ? "\(Int(f.rounded()))" : String(format: "%.1f", f).replacingOccurrences(of: ".", with: ","))
    }
}

extension ScanProject {
    /// Коэффициент летнего помещения. «Строится» — из таблички застройщика (27,20 − 23,78 = 3,42 → ×1,
    /// 42,10 − 41,36 = 0,74 → ×0,3); таблички нет — обычные 0,3 у балкона и 0,5 у лоджии (0.7.4, тест Т8).
    /// Не прочитали — спрашиваем человека («целиком» или с коэффициентом), см. `summerQuestion`.
    func summerFactor(_ e: RoomEntry) -> Double? {
        guard let f = e.summerFactor else { return nil }
        guard isUnderConstruction else { return f }
        return devPlan?.summerCoef ?? (devPlan?.summerWhole == true ? 1 : f)
    }

    /// Балконы и лоджии, про которые план молчит, а человек ещё не ответил: итог с ними — наша догадка
    /// (ревью 0.7.4, п. 2: 25,49 вместо 27,20 без единого слова). Пусто — вопроса нет.
    var summerQuestion: [RoomEntry] {
        guard isUnderConstruction, devPlan?.summerCoef == nil, devPlan?.summerWhole == nil else { return [] }
        return rooms.filter { $0.status != .notScanned && $0.summerFactor != nil }
    }

    /// «Лоджия в итоге: ×0,5 — наша догадка» / «Балкон и лоджия в итоге: ×0,3 и ×0,5 — наша догадка».
    var summerQuestionText: String? {
        let q = summerQuestion
        guard !q.isEmpty else { return nil }
        return summerWord(q) + " в итоге: " + summerTimes(q) + " — на плане не прочитали"
    }

    /// «Лоджия», «Балкон и лоджия» — по составу, а не по названиям комнат.
    func summerWord(_ q: [RoomEntry]) -> String {
        let l = q.contains { ($0.summerFactor ?? 0) >= 0.45 }, b = q.contains { ($0.summerFactor ?? 1) < 0.45 }
        return l && b ? "Балкон и лоджия" : l ? "Лоджия" : "Балкон"
    }

    func summerTimes(_ q: [RoomEntry]) -> String {
        Set(q.compactMap(\.summerFactor)).sorted().map(ApartmentArea.times).joined(separator: " и ")
    }

    /// Балкон и лоджия в итог идут цифрой плана, даже если обведены иначе. Расхождение больше 3 % и контур,
    /// подогнанный под цифру, не прячем (ревью 0.7.4, п. 3). nil — говорить не о чем.
    func summerNote(_ r: PlanRoom) -> String? {
        guard isUnderConstruction, let e = room(r.id), e.summerFactor != nil, let plan = e.planM2, plan > 0.1 else { return nil }
        func t(_ v: Double) -> String { String(format: "%.2f", v).replacingOccurrences(of: ".", with: ",") }
        if abs(r.area - plan) > 0.03 * plan { return "Обведено \(t(r.area)), в итог взято \(t(plan)) с плана" }
        return r.fitted ? "Границы примерные, в итог взято \(t(plan)) с плана" : nil
    }

    /// Площадь помещения для экрана, PDF и JSON — одно и то же число везде (тест Т8-А п. 21).
    /// «Строится»: цифра плана, если обводка с ней сходится, это балкон или человек нажал «Оставить»;
    /// иначе — по обводке. Скан — всегда по скану.
    func shownArea(_ e: RoomEntry?, calc: Double) -> Double {
        guard isUnderConstruction, let e, let plan = e.planM2, plan > 0.1 else { return calc }
        return e.summerFactor != nil || e.planAccepted == true || DevPlanAnalysis.fits(calc, plan) ? plan : calc
    }

    /// Площадь квартиры по готовым планам помещений.
    /// Летнее помещение с площадью с плана застройщика берётся по плану: по обводке у балкона
    /// не видно наружного края ограждения, а в итог застройщика входит именно его площадь.
    func apartmentArea(_ plans: [PlanRoom]) -> ApartmentArea {
        var a = ApartmentArea()
        for r in plans {
            let e = room(r.id)
            let s = shownArea(e, calc: r.area)
            guard let e, let f = summerFactor(e) else {
                a.rooms += s
                continue
            }
            if isUnderConstruction, let pm2 = e.planM2, pm2 > 0.1 { a.summerFromPlan = true }
            a.summerFull += s
            a.summerReduced += s * f
            a.factors.append(f)
            if e.summerFactor ?? 0 >= 0.45 { a.loggias += 1 } else { a.balconies += 1 }
        }
        return a
    }

    /// Помещения «Строится», где обводка не сходится с планом: «Гардеробная: 2,0, на плане 2,16».
    func mismatchedRooms(_ plans: [PlanRoom]) -> [(entry: RoomEntry, calc: Double, plan: Double)] {
        guard isUnderConstruction, plans.count >= 2 else { return [] }
        return plans.compactMap { r in
            guard let e = room(r.id), let pm2 = e.planM2, pm2 > 0.1, e.planAccepted != true,
                  !DevPlanAnalysis.matches(r.area, pm2, summer: e.summerFactor != nil) else { return nil }
            return (e, r.area, pm2)
        }
    }

    /// Вопрос перед отправкой (макет 0.7.4 §7): итог отличается от таблички застройщика больше чем на 3 %
    /// или обведены не все помещения. nil — отправляем молча.
    func sendQuestion(_ plans: [PlanRoom]) -> String? {
        func t(_ v: Double) -> String { String(format: "%.1f", v).replacingOccurrences(of: ".", with: ",") }
        if let d = totalDiff(plans) { return "Вышло \(t(d.got)) м², на плане \(t(d.want)). Отправить?" }
        guard let q = summerQuestionText else { return nil }
        return q + ". Итог \(t(apartmentArea(plans).total)) м². Отправить?"
    }

    /// Главная цифра объекта — одна и та же в списке и на экране объекта: «Строится» — итог с балконом и лоджией,
    /// как в табличке застройщика; скан — помещения без них.
    func mainArea(_ plans: [PlanRoom]) -> Double {
        let a = apartmentArea(plans)
        return isUnderConstruction ? a.total : a.rooms
    }

    /// Итог против плана застройщика; nil — сходится (до 3 %) или сравнить не с чем.
    func totalDiff(_ plans: [PlanRoom]) -> (got: Double, want: Double)? {
        guard let t = planTotals(plans), abs(t.got - t.want) > 0.03 * t.want else { return nil }
        return t
    }

    /// Сколько обведено и сколько на плане — одним видом площади.
    func planTotals(_ plans: [PlanRoom]) -> (got: Double, want: Double)? {
        guard isUnderConstruction, let dp = devPlan else { return nil }
        let a = apartmentArea(plans)
        let full = a.rooms + a.summerFull
        // «всего» в табличке бывает без балкона, с балконом целиком и с коэффициентом — сравниваем с тем же
        // видом площади, а не с любым подходящим (ревью 0.7.4, п. 2)
        let got: Double, want: Double
        if let t = dp.planTotalM2, t > 1 {
            want = t
            switch dp.planTotalKind {
            case .rooms?: got = a.rooms
            case .full?: got = full
            case .reduced?: got = a.total
            // объект до 0.7.4: вид площади не записан
            case nil: got = [a.rooms, a.total, full].min { abs($0 - t) < abs($1 - t) } ?? a.total
            }
        } else {
            want = (dp.areaLabels ?? []).filter(\.isRoom).map(\.value).reduce(0, +)
            got = full
        }
        return want > 1 ? (got, want) : nil
    }
}

// MARK: - Путь объекта (макет 0.7.4 §3)

/// Шаги на экране объекта. Путь у каждого режима свой.
enum PathStep: String, Codable, CaseIterable, Identifiable {
    case scan, outlets, tape, send
    case plan, rooms, doors, height
    var id: String { rawValue }

    var title: String {
        switch self {
        case .scan: return "Съёмка"
        case .outlets: return "Выводы"
        case .tape: return "Рулетка"
        case .send: return "Отправить"
        case .plan: return "План"
        case .rooms: return "Комнаты"
        case .doors: return "Двери"
        case .height: return "Высота"
        }
    }

    /// Можно пропустить касанием следующего кружка.
    var optional: Bool { self == .outlets || self == .tape }
}

extension ObjectKind {
    var steps: [PathStep] {
        switch self {
        case .secondary: return [.scan, .tape, .send]
        case .newBuilding: return [.scan, .outlets, .tape, .send]
        case .underConstruction: return [.plan, .rooms, .doors, .height]
        }
    }
}

extension ScanProject {
    /// Голые стены: мебели нет нигде, про окно или картину не спрашиваем.
    var noFurniture: Bool { kind != .secondary }

    /// Трубы, щиток и вентиляция — метки шага «Выводы».
    var outletMarks: [Mark] {
        (marks ?? []).filter { !$0.deleted && [MarkType.water, .riser, .panel, .vent].contains($0.type) }
    }

    /// Стены, измеренные рулеткой.
    var tapedWalls: Int { Set((measurements ?? []).filter { $0.kind == .wall }.compactMap(\.targetId)).count }

    /// «Строится» от 0.7.3: комнату начали обводить и не закончили — шаг «Комнаты» ещё не пройден.
    var hasDraftRooms: Bool { isUnderConstruction && rooms.contains { $0.status == .notScanned } }

    /// Что уже сделано. undone — сколько помещений плана ещё не обведено, doors — у всех комнат есть вход.
    func isDone(_ s: PathStep, hasPlan: Bool, undone: Int, doors: Bool) -> Bool {
        let traced = rooms.contains { $0.status != .notScanned } && undone == 0 && !hasDraftRooms
        switch s {
        case .scan: return !rooms.isEmpty && scannedCount == rooms.count
        case .outlets: return outletMarks.contains { $0.type == .panel } && outletMarks.contains { $0.type != .panel }
        case .tape: return tapedWalls >= 2
        case .send: return false
        case .plan: return hasPlan
        case .rooms: return traced
        // объекты до 0.7.4 отметок не хранят: двери есть у всех комнат — шаг пройден
        case .doors: return traced && (devPlan?.doorsDone ?? doors)
        case .height: return traced && (devPlan?.heightDone ?? (devPlan?.ceilingIsDefault == false))
        }
    }

    /// Шаг, на котором остановились; nil — сделано всё, осталось отправить («Строится»).
    func currentStep(hasPlan: Bool, undone: Int, doors: Bool) -> PathStep? {
        kind.steps.first { s in
            !isDone(s, hasPlan: hasPlan, undone: undone, doors: doors) && !(s.optional && skipped?.contains(s.rawValue) == true)
        }
    }

    /// «Осталось: двери и окна» для списка объектов; nil — готово к отправке.
    func leftText(_ step: PathStep?, undone: Int) -> String? {
        switch step {
        case .scan?:
            let n = rooms.count - scannedCount
            if rooms.isEmpty { return "Осталось: выбрать помещения" }
            return "Осталось снять " + plural(n, "комнату", "комнаты", "комнат")
        case .outlets?: return "Осталось: трубы и щиток"
        case .tape?: return "Осталось: рулетка"
        case .plan?: return "Осталось: выбрать план"
        case .rooms?: return undone > 0 ? "Осталось обвести " + plural(undone, "комнату", "комнаты", "комнат") : "Осталось: обвести комнаты"
        case .doors?: return "Осталось: двери и окна"
        case .height?: return "Осталось: высота"
        case .send?, nil: return nil
        }
    }
}

enum RoomStatus: String, Codable {
    case notScanned, scanned, warning
}

/// Помещение в объекте. Сам скан (CapturedRoom) лежит отдельным файлом rooms/<id>.json.
struct RoomEntry: Codable, Identifiable, Equatable {
    var id = UUID()
    var type: RoomType
    var name: String
    var status: RoomStatus = .notScanned
    var warnings: [String] = []
    var scannedAt: Date?
    /// AR-сеанс, в котором снята комната. Комнаты одного сеанса лежат в общей системе координат.
    var sessionId: UUID?
    /// Проверка глубины окон и дверей LiDAR-ом при съёмке. Ключ — id проёма в скане.
    var depthChecks: [String: DepthCheck]?
    /// Откуда геометрия: "plan" — обводка плана застройщика; nil — скан LiDAR.
    var source: String?
    /// Площадь комнаты с плана застройщика (м²); несколько цифр в одном помещении — их сумма (14,23 + 5,06).
    var planM2: Double?
    /// 0.7.4: площадь не сошлась, но человек нажал «Оставить» — в файлы идёт цифра плана с пометкой «с плана».
    var planAccepted: Bool?
}

/// Насколько проём утоплен в стену — по глубине LiDAR.
/// Настоящее окно или дверь уходит вглубь стены (откос), рамка или картина висит вровень со стеной.
struct DepthCheck: Codable, Equatable {
    enum Verdict: String, Codable { case recessed, flush, unknown }
    var verdict: Verdict
    /// Откуда глубина: sceneDepth — есть; noDepth — RoomPlan её не отдал; noSamples — проём не попал в кадр.
    var depth: String?
    /// Уступ середины и полосы рамы относительно стены вокруг (медиана), м; плюс — глубже в стену.
    var inner: Double?
    var band: Double?
    /// Доля кадров, где середина без годной глубины (стекло), и сдвиг стены вокруг от плоскости скана.
    var glass: Double?
    var ring: Double?
    /// Оценка глубины откоса (от плоскости стены до рамы), м — подсказка, не замер.
    var reveal: Double?
    var frames: Int = 0
    var spots: Int = 0
    /// Размер проёма по скану, м.
    var width: Double?
    var height: Double?
    /// Текст предупреждения в списке помещения (чтобы убрать его, когда пользователь ответил).
    var warning: String?
}

enum ObjectKind: String, Codable, CaseIterable, Identifiable {
    case secondary, newBuilding, underConstruction
    var id: String { rawValue }
    var title: String {
        switch self {
        case .secondary: return "Вторичное жильё"
        case .newBuilding: return "Новостройка (черновая)"
        case .underConstruction: return "Строится (план застройщика)"
        }
    }
    var shortTitle: String {
        switch self {
        case .secondary: return "Вторичка"
        case .newBuilding: return "Новостройка"
        case .underConstruction: return "Строится"
        }
    }
}

// MARK: - План застройщика (0.7)

/// Исходный план строящейся квартиры, обрезка, масштаб, проверки и общая высота потолка.
/// Сама обводка каждой комнаты хранится в пикселях исходника в rooms/<id>.traced.json.
struct DeveloperPlan: Codable, Equatable {
    var image = "source/plan.jpg"
    /// Копия исходного файла застройщика (например "source/plan.pdf"), если загружали PDF.
    var originalFile: String?
    var page: Int?
    var pages: Int?
    /// Рамка обрезки в пикселях исходной картинки (nil — вся картинка).
    var crop: CGRect?
    /// Поворот на 0 / 90 / 180 / 270 градусов по часовой стрелке.
    var rotation = 0
    /// Масштаб картинки; nil — ещё не задан.
    var scale: PlanScale?
    /// Проверки масштаба вторым размером или площадями комнат с плана.
    var checks: [ScaleCheck] = []
    /// Общая высота потолков (м) и признак, что оставлено значение по умолчанию (2,70 м).
    var ceiling = 2.7
    var ceilingIsDefault = true
    var totalPlanM2: Double?
    /// Когда план застройщика заменили обмером LiDAR (Шаг 3).
    var replacedAt: Date?
    /// 0.7.2 (макет обводки): подсказки инструментов, которые уже не показываем — инструментом
    /// в этом объекте что-то сделали («wand», «box», «points», «door», «window», «opening»).
    var seenHints: Set<String>?
    /// 0.7.3 (макет 0.7.3-обводка §4.1): площади, прочитанные на плане, — список дел «Нашли 6 помещений».
    /// Точки — в пикселях рабочей (повёрнутой и обрезанной) картинки, как углы обводки.
    var areaLabels: [AreaLabel]?
    /// Для какой обрезки и поворота прочитаны площади: другая обрезка — читаем заново.
    var areaLabelsKey: String?
    /// «Всего 41,36 м²» из таблички застройщика (число, равное сумме площадей без балкона).
    var planTotalM2: Double?
    /// Три шага-подсказки «Нажмите на площадь · Поправьте углы · Комната готова» уже видели.
    var seenTraceCoach: Bool?
    /// Обрезку подтвердили «Дальше: комнаты» (и «Сбросить» — весь лист). Иначе `crop == nil` не отличить
    /// от «ещё не обрезали» (повторное ревью 0.7.3).
    var cropConfirmed: Bool?
    /// 0.7.4: масштаб, найденный разбором всего плана (все помещения и двери сразу), мм в пикселе.
    /// Главный масштаб, пока человек не задал длину стены: одна неверная комната его не портит.
    var autoMm: Double?
    /// 0.7.4: коэффициент балкона и лоджии из таблички застройщика.
    var summerCoef: Double?
    /// 0.7.4: таблички нет — ответ человека: true — балкон и лоджия в итоге целиком, false — с коэффициентом
    /// (×0,3 и ×0,5); nil — ещё не спрашивали.
    var summerWhole: Bool?
    /// 0.7.4: какая площадь стоит в `planTotalM2` — сравниваем с такой же.
    var planTotalKind: PlanTotalKind?
    /// 0.7.4: помещения, найденные на плане сами и поправленные человеком, пока он не нажал «Всё верно»:
    /// выход с экрана или закрытие приложения правки не теряет (ревью 0.7.4, п. 4).
    var foundRooms: [FoundRoom]?
    var foundKey: String?
    /// 0.7.4: цифры одного помещения (14,23 и 5,06) — чтобы на экране объекта оно считалось одним.
    var labelGroups: [[UUID]]?
    /// 0.7.4: шаги «Двери и окна» и «Высота» пройдены (высоту 2,70 можно и оставить).
    var doorsDone: Bool?
    var heightDone: Bool?

    /// Ключ обрезки и поворота для `areaLabelsKey`.
    var labelsKey: String {
        let c = crop.map { "\(Int($0.minX)),\(Int($0.minY)),\(Int($0.width)),\(Int($0.height))" } ?? "full"
        return "\(rotation)|\(c)"
    }

    /// Оценка точности, см (0.7.2). Её не показываем цифрой — только словами (`accuracyWord`), тест Т6:
    /// «±43 см» пугало и ничего не объясняло. Складывается из двух частей:
    /// - размер пикселя плана: 1 см + 2 пикселя (на мелком скриншоте 1 пиксель ≈ 1,4 см);
    /// - сверка площадей: на сколько пришлось бы сдвинуть стены комнаты, чтобы площадь совпала
    ///   с планом (`offsetCm`), — по худшей комнате. Балконы и лоджии не считаются: застройщик
    ///   меряет их до наружного края, по обводке его не видно.
    var accuracyCm: Int {
        guard let mmPerPx = scale?.mmPerPx, mmPerPx > 0 else { return 5 }
        let pixel = 1.0 + 2.0 * mmPerPx / 10.0
        let checked = checks.filter { $0.summer != true && !checkOK($0) }
        if checked.isEmpty { return max(5, Int(ceil(pixel))) }
        var worst = 0.0
        for c in checked {
            if let off = Self.offsetCm(c) {
                worst = max(worst, off)
            } else {
                // проверка до 0.7.2 (без площади по обводке и периметра) или по стене: по разнице длины
                worst = max(worst, abs(c.diffPct) / 100.0 * 300.0)
            }
        }
        return max(2, Int(ceil(max(pixel, worst))))
    }

    var isChecked: Bool { checks.contains { $0.summer != true } }

    /// Точность словами: высокая (до ±3 см), средняя (до ±6 см), низкая.
    var accuracyWord: String {
        let a = accuracyCm
        if !isChecked && a <= 5 { return "не проверена" }
        return a <= 3 ? "высокая" : a <= 6 ? "средняя" : "низкая"
    }

    /// План мелкий: 1 пиксель больше 8 мм — размеры примерные, лучше загрузить PDF.
    var isLowResolution: Bool { (scale?.mmPerPx ?? 0) > 8 }

    /// Почему точность не высокая (макет 0.7.2, §5.3): большая из двух причин — размер пикселя плана
    /// или расхождение площадей. nil — точность высокая или ещё не проверена.
    var accuracyReason: String? {
        guard let mm = scale?.mmPerPx, mm > 0 else { return nil }
        let word = accuracyWord
        guard word == "средняя" || word == "низкая" else { return nil }
        let pixel = 1.0 + 2.0 * mm / 10.0
        var worst = 0.0
        for c in checks where c.summer != true {
            if let o = Self.offsetCm(c) { worst = max(worst, o) }
        }
        if worst > pixel { return "площади на плане расходятся" }
        return mm > 5 ? "план мелкий" : nil
    }

    /// «Точность: средняя — план мелкий».
    var accuracyLine: String {
        let base = "Точность: " + accuracyWord
        return accuracyReason.map { base + " — " + $0 } ?? base
    }

    /// Площадь по обводке сходится с планом. Допуск один на все экраны (макет 0.7.4 §7): 3 % или 0,1 м², что больше.
    func checkOK(_ c: ScaleCheck) -> Bool {
        if let calc = c.calcM2, let plan = c.planM2, plan > 0.1 {
            return DevPlanAnalysis.matches(calc, plan, summer: c.summer == true)
        }
        // проверка до 0.7.2: разница по площади больше 5 % — не сходится
        let r = 1.0 + abs(c.diffPct) / 100.0
        return (r * r - 1.0) * 100.0 <= 5.0
    }

    /// Разброс площадей по комнатам, по которым посчитан масштаб, % (для PDF: «масштаб по площадям, разброс ±x %»).
    var areaSpreadPct: Double? {
        let list = checks.filter { $0.method == "area" && $0.summer != true && $0.outlier != true }
        guard list.count >= 2 else { return nil }
        return list.compactMap { c -> Double? in
            guard let calc = c.calcM2, let plan = c.planM2, plan > 0.1 else { return nil }
            return abs(calc - plan) / plan * 100.0
        }.max()
    }

    /// Насколько сдвинуть все стены комнаты, чтобы её площадь совпала с планом, см: |ΔS| / периметр.
    /// Так маленькая гардеробная с разницей 0,2 м² (9 %) не пугает: это 3–4 см на стену, в пределах пикселя.
    static func offsetCm(_ c: ScaleCheck) -> Double? {
        guard let calc = c.calcM2, let plan = c.planM2, let per = c.perimeterM, per > 0.3 else { return nil }
        return abs(calc - plan) / per * 100.0
    }

    /// Итог сверки площадей для бейджа: nil — сверять пока нечего (меньше двух комнат с площадью с плана).
    /// worst — комната с самым большим расхождением, если оно больше допуска.
    var areaVerdict: (ok: Bool, rooms: Int, worst: ScaleCheck?)? {
        let list = checks.filter { $0.method == "area" && $0.summer != true }
        guard list.count >= 2 else { return nil }
        var worst: (ScaleCheck, Double)?
        for c in list {
            // худшая — с самой большой разницей площади в %
            let off: Double
            if let calc = c.calcM2, let plan = c.planM2, plan > 0.1 {
                off = abs(calc - plan) / plan * 100.0
            } else {
                let r = 1.0 + abs(c.diffPct) / 100.0
                off = (r * r - 1.0) * 100.0
            }
            if !checkOK(c), worst == nil || off > worst!.1 { worst = (c, off) }
        }
        return (worst == nil, list.count, worst?.0)
    }
}

/// Вид общей площади в табличке застройщика.
enum PlanTotalKind: String, Codable {
    /// без балконов и лоджий
    case rooms
    /// с балконами и лоджиями целиком
    case full
    /// с балконами и лоджиями по коэффициенту
    case reduced
}

/// Помещение, найденное на плане само: ещё не комната объекта, ждёт «Всё верно».
struct FoundRoom: Codable, Equatable {
    var labelIds: [UUID]
    var corners: [CGPoint]
    var type: RoomType
    var name: String?
    var zones: [TracedZone]
    var twoZones = false
    var answered: Bool
    /// Контур балкона подобран под цифру плана — сверять его с ней нечестно.
    var fitted: Bool?
}

/// Заданный масштаб картинки застройщика: миллиметров в одном пикселе рабочей (повёрнутой и обрезанной) картинки.
struct PlanScale: Codable, Equatable {
    /// "wall" или "area"
    var method: String
    var mmPerPx: Double
    var refMm: Int?
    var refM2: Double?
    /// Точки эталона в пикселях рабочей картинки.
    var refPx: [CGPoint]
}

/// Проверка масштаба вторым размером или площадью комнаты с плана.
struct ScaleCheck: Codable, Equatable, Identifiable {
    var id = UUID()
    /// "wall" или "area"
    var method: String
    var room: UUID?
    var planMm: Int?
    var planM2: Double?
    /// Разница по длине в процентах (≥ 0).
    var diffPct: Double
    /// 0.7.2: площадь по обводке (м²) и периметр комнаты (м) — для сверки «сдвигом стен», см. `DeveloperPlan.offsetCm`.
    var calcM2: Double?
    var perimeterM: Double?
    /// 0.7.2: балкон или лоджия — в сверку масштаба и точность не входит (застройщик меряет до наружного края).
    var summer: Bool?
    /// 0.7.3 (тест Т7): комната сильно расходится с остальными — в масштаб не взята («не сходится»).
    var outlier: Bool?
}

/// Обведённая комната с плана застройщика. Хранится в rooms/<id>.traced.json в пикселях рабочей картинки:
/// при смене масштаба все длины и площади пересчитываются без потери обводки и меток.
struct TracedRoom: Codable, Equatable {
    var corners: [CGPoint]
    /// Стабильные id стен (по числу углов): на них ссылаются метки инженерии и правки.
    var wallIds: [UUID]
    var openings: [TracedOpening] = []
    /// Своя высота потолка комнаты (м); nil — общая высота из DeveloperPlan.
    var height: Double?
    /// 0.7.3: к какой площади с плана привязана комната (`DeveloperPlan.areaLabels`). С 0.7.4 — `labelIds`.
    var labelId: UUID? = nil
    /// 0.7.4 (тест Т8-Б п. 1): все цифры помещения. Кухня-гостиная 14,23 + 5,06 — одна комната, две цифры.
    var labelIds: [UUID]? = nil
    /// 0.7.4: «Две зоны» — части помещения без стены между ними (на плане пунктир, в 3D стены нет).
    var zones: [TracedZone]? = nil
    /// 0.7.4: двери и окна этой комнаты уже поставлены с плана (второй раз сами не ставим).
    var openingsPlaced: Bool? = nil
    /// 0.7.4: контур балкона подобран под цифру плана (человек его не двигал) — размеры примерные.
    var fitted: Bool? = nil

    /// Цифры плана, которые закрывает комната (и в объектах из 0.7.3).
    var labels: [UUID] { labelIds ?? (labelId.map { [$0] } ?? []) }
}

/// Часть помещения со своей цифрой: «Кухня 5,06» в кухне-гостиной 19,29.
struct TracedZone: Codable, Equatable {
    var planM2: Double
    /// Граница зоны в пикселях рабочей картинки; пусто — на плане её не нашли.
    var corners: [CGPoint] = []
    var type: RoomType?
}

/// 0.7.3: площадь, прочитанная на плане застройщика (пункт списка «Нашли 6 помещений»).
struct AreaLabel: Codable, Equatable, Identifiable {
    var id = UUID()
    /// м²
    var value: Double
    /// Центр надписи в пикселях рабочей картинки.
    var point: CGPoint
    /// Высота надписи, px (по ней — куда ещё ткнуть палочкой, если центр цифры попал на линию).
    var heightPx: Double = 12
    /// Слова рядом («Кухня», «(0,74)») — для подсказки типа.
    var word: String?
    /// false — человек сказал «Это не помещение».
    var isRoom = true
}

/// Проём на стене обведённой комнаты (позиция along стены в пикселях рабочей картинки).
struct TracedOpening: Codable, Equatable, Identifiable {
    var id = UUID()
    var wallIndex: Int
    /// Начало и конец проёма вдоль стены от угла wallIndex в пикселях.
    var aPx: Double
    var bPx: Double
    /// "window", "door" или "opening"
    var kind: String
    /// Высота проёма и высота от пола (м).
    var height: Double
    var bottom: Double
    /// Оставлены ли значения по умолчанию (на плане застройщика их нет).
    var heightIsDefault = true
    var bottomIsDefault = true
    /// Сторона открывания двери (+1 — в эту комнату, −1 — в соседнюю или наружу), если задана.
    var hinge: Int?
    /// 0.7.4: на каком конце петли: 0 — у `aPx`, 1 — у `bPx`. nil — у начала проёма (до 0.7.4).
    var hingeEnd: Int?
    /// 0.7.2: тот же проём на общей стене соседней комнаты (дверь между комнатами). В обеих комнатах
    /// стена нужна с дырой, но в выгрузке и счёте это одна дверь (тест Т6: 11 дверей вместо 6).
    var pairId: UUID?
}

/// Объект обмера — квартира.
struct ScanProject: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
    /// Папка объекта внутри Documents/Объекты (видна в приложении «Файлы»).
    var folder: String = ""
    var client: String = ""
    var kind: ObjectKind = .secondary
    var createdAt = Date()
    var rooms: [RoomEntry] = []
    /// Замеры рулеткой. Optional — чтобы открывались объекты из версий до 0.3.
    var measurements: [Measurement]?
    /// Правки поверх скана («это не окно, а стена», мебель). Сам скан не меняется — правку можно отменить.
    var edits: PlanEdits?
    /// Метки инженерии (розетки, батареи, стояки…). Optional — чтобы открывались объекты из версий до 0.6.
    var marks: [Mark]?
    /// План застройщика для строящейся квартиры (0.7). Optional — старые объекты читаются.
    var devPlan: DeveloperPlan?
    /// 0.7.4, «Новостройка»: стяжка на полу уже есть / ещё нет; nil — не ответили.
    var screed: Bool?
    /// 0.7.4: советы «Перед съёмкой» показали (один раз на объект).
    var tipsSeen: Bool?
    /// 0.7.4: пропущенные шаги пути («Выводы», «Рулетка»).
    var skipped: [String]?

    var isUnderConstruction: Bool { kind == .underConstruction }

    init(title: String) {
        self.title = title
    }

    /// Читаем объект сами (а не автоматически) ради меток: испорченная метка пропускается, объект открывается.
    /// Остальные поля — как раньше. Запись в файл — автоматическая.
    /// Добавляете поле в ScanProject — допишите его и сюда, иначе оно не прочитается из файла.
    init(from decoder: Decoder) throws {
        // 0.7.2 (тест Т6, «пропали объекты»): объект не должен исчезать из списка из-за одного
        // непрочитанного поля. Обязательны только id и название; остальное — со значением по умолчанию,
        // испорченное помещение или блок пропускается, а не весь объект.
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = (try? c.decode(String.self, forKey: .title)) ?? "Объект"
        folder = (try? c.decodeIfPresent(String.self, forKey: .folder)) ?? ""
        client = (try? c.decodeIfPresent(String.self, forKey: .client)) ?? ""
        kind = (try? c.decodeIfPresent(ObjectKind.self, forKey: .kind)) ?? .secondary
        createdAt = (try? c.decodeIfPresent(Date.self, forKey: .createdAt)) ?? Date(timeIntervalSince1970: 0)
        let rawRooms = (try? c.decodeIfPresent([LossyRoom].self, forKey: .rooms)) ?? []
        rooms = rawRooms.compactMap { $0.room }
        measurements = try? c.decodeIfPresent([Measurement].self, forKey: .measurements)
        edits = try? c.decodeIfPresent(PlanEdits.self, forKey: .edits)
        let raw = try? c.decodeIfPresent([LossyMark].self, forKey: .marks)
        marks = raw?.compactMap { $0.mark }
        devPlan = try? c.decodeIfPresent(DeveloperPlan.self, forKey: .devPlan)
        screed = try? c.decodeIfPresent(Bool.self, forKey: .screed)
        tipsSeen = try? c.decodeIfPresent(Bool.self, forKey: .tipsSeen)
        skipped = try? c.decodeIfPresent([String].self, forKey: .skipped)
    }

    var scannedCount: Int { rooms.filter { $0.status != .notScanned }.count }

    /// Следующее свободное название: «Спальня», «Спальня 2», …
    func defaultName(for type: RoomType) -> String {
        let base = type.shortTitle
        let used = Set(rooms.map(\.name))
        if !used.contains(base) { return base }
        var n = 2
        while used.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    @discardableResult
    mutating func addRoom(_ type: RoomType, name: String? = nil) -> RoomEntry {
        let entry = RoomEntry(type: type, name: name ?? defaultName(for: type))
        rooms.append(entry)
        return entry
    }

    func room(_ id: UUID?) -> RoomEntry? { rooms.first { $0.id == id } }

    /// Открытые вопросы проверки глубины в помещении: (id проёма, текст).
    /// Вопрос закрыт, если проём исправлен в «Правке плана» или подтверждён («Да, это окно»);
    /// вернули правку или сбросили — вопрос снова открыт.
    /// «Новостройка»: на голых стенах картин и рамок нет — не спрашиваем (макет 0.7.4 §3).
    func depthQuestions(_ e: RoomEntry) -> [(id: UUID, text: String)] {
        guard kind != .newBuilding else { return [] }
        let confirmed = Set(edits?.confirmed ?? [])
        return (e.depthChecks ?? [:]).compactMap { k, c -> (id: UUID, text: String)? in
            guard let text = c.warning, let id = UUID(uuidString: k),
                  edits?.openings[k] == nil, !confirmed.contains(k) else { return nil }
            return (id, text)
        }
        .sorted { $0.text < $1.text }
    }

    mutating func update(_ entry: RoomEntry) {
        if let i = rooms.firstIndex(where: { $0.id == entry.id }) { rooms[i] = entry }
    }
}

/// Замер рулеткой или дальномером. Хранится в целых миллиметрах.
struct Measurement: Codable, Identifiable, Equatable {
    enum Kind: String, Codable {
        case wall           // длина стены (от угла до угла, выше плинтуса)
        case ceiling        // высота потолка в помещении
        case openingWidth   // ширина проёма (окно, дверь)
        case openingHeight  // высота проёма
        case sill           // от пола до низа окна (подоконник)
        case openingLeft    // от левого угла стены до проёма (если стоять в комнате лицом к стене)
        case openingRight   // от проёма до правого угла стены
        case reveal         // глубина откоса (по ней видна толщина стены)
    }
    var id = UUID()
    var roomId: UUID
    /// Стена или проём; для потолка — nil.
    var targetId: UUID?
    var kind: Kind
    var mm: Int
    var date = Date()
    /// Как отсчитаны «левый» и «правый» угол стены: nil — замер введён до 0.6 (сторона «от центра комнаты»),
    /// 2 — с 0.6 (сторона по обходу контура — верно и в Г- и П-образных комнатах).
    var frame: Int?

    var meters: Double { Double(mm) / 1000 }
}

/// Правки плана поверх скана. Ключ — id проёма или предмета RoomPlan.
struct PlanEdits: Codable, Equatable {
    /// Новый тип проёма: door, window, opening или wall (проёма нет — сплошная стена).
    var openings: [String: String] = [:]
    var objects: [String: ObjectEdit] = [:]
    /// Проёмы, которые пользователь подтвердил («Да, это окно») после вопроса проверки глубины.
    /// Optional — чтобы читались правки из версии 0.4.
    var confirmed: [String]?

    var count: Int { openings.count + objects.count + (confirmed?.count ?? 0) }
}

/// Правка предмета: удалить, сменить тип, сдвинуть, повернуть, задать размер (м).
struct ObjectEdit: Codable, Equatable {
    var deleted = false
    var category: String?
    /// Сдвиг на плане (м) и поворот (рад) относительно скана.
    var dx = 0.0
    var dz = 0.0
    var turn = 0.0
    var width: Double?
    var depth: Double?
    var height: Double?
}

/// Единицы показа размеров. Внутри всё хранится в метрах (скан) и целых миллиметрах (замеры).
enum Units: String, CaseIterable, Identifiable {
    case mm, cm
    var id: String { rawValue }
    var title: String { self == .mm ? "Миллиметры" : "Сантиметры" }

    /// Разбор ввода: «4170», «417», «417,5» → миллиметры. Для сантиметров умножаем на 10.
    /// allowZero — ноль годится (метка вплотную к углу, к полу, к стене); длина стены нулём быть не может.
    func parse(_ text: String, allowZero: Bool = false) -> Int? {
        let t = text.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: " ", with: "")
        guard let v = Double(t), v > 0 || (allowZero && v == 0) else { return nil }
        return Int((self == .mm ? v : v * 10).rounded())
    }

    func input(mm: Int) -> String {
        self == .mm ? "\(mm)" : String(format: "%.1f", Double(mm) / 10).replacingOccurrences(of: ".", with: ",")
    }

    var short: String { self == .mm ? "мм" : "см" }

    func format(meters: Double) -> String {
        switch self {
        case .mm: return String(format: "%.0f", meters * 1000)
        case .cm: return String(format: "%.1f", meters * 100).replacingOccurrences(of: ".", with: ",")
        }
    }
}

/// Версия и номер сборки приложения из Info.plist (для настроек, JSON и PDF).
enum AppVersion {
    static var short: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }
    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
    }
    /// Например: «0.6.1 (15)».
    static var full: String { "\(short) (\(build))" }
}

// MARK: - Чтение объекта из файла

/// Одна метка из файла project.json. Не прочиталась (файл правили руками, обрыв записи) —
/// пропускаем её, а не весь объект (см. ScanProject.init(from:)).
private struct LossyMark: Decodable {
    let mark: Mark?
    init(from decoder: Decoder) throws { mark = try? Mark(from: decoder) }
}

/// Одно помещение из project.json — так же терпимо, как метка.
private struct LossyRoom: Decodable {
    let room: RoomEntry?
    init(from decoder: Decoder) throws { room = try? RoomEntry(from: decoder) }
}

// MARK: - Масштаб по площадям комнат (0.7.4, тест Т8)

/// Масштаб по обведённым комнатам и их цифрам. Считается сам, человек его не выбирает.
/// - есть масштаб из разбора всего плана (`prior`) — он главный: там голосовали все помещения и двери.
///   Комнаты его перебивают, только если сошлись между собой три и больше, а с ним не сходятся;
/// - иначе комнаты голосуют: побеждает масштаб, при котором сходится больше всего площади,
///   дальше — взвешенная медиана сошедшихся. Первая неверная комната остальные не портит.
enum DevPlanScaleSolver {
    struct Sample {
        let id: UUID
        let planM2: Double
        let areaPx: Double
    }

    struct Result: Equatable {
        let mmPerPx: Double
        let used: [UUID]
        let outliers: Set<UUID>
    }

    static func solve(_ samples: [Sample], prior: Double? = nil) -> Result? {
        let s = samples.filter { $0.planM2 > 0.1 && $0.areaPx > 1 }
        guard !s.isEmpty else { return nil }
        func k(_ x: Sample) -> Double { 1000.0 * (x.planM2 / x.areaPx).squareRoot() }
        func agree(_ mm: Double) -> [Sample] {
            s.filter { DevPlanAnalysis.fits($0.areaPx * mm * mm / 1e6, $0.planM2) }
        }
        func result(_ mm: Double, _ inside: [Sample]) -> Result {
            let ids = Set(inside.map(\.id))
            return Result(mmPerPx: mm, used: inside.map(\.id), outliers: Set(s.map(\.id)).subtracting(ids))
        }
        // лучшая группа: вес комнаты — корень площади (у маленькой ошибка в пиксель сильнее)
        func weight(_ xs: [Sample]) -> Double { xs.map { $0.planM2.squareRoot() }.reduce(0, +) }
        let best = s.map { agree(k($0)) }.max { weight($0) < weight($1) } ?? s
        let sorted = best.sorted { k($0) < k($1) }
        var acc = 0.0
        let half = weight(best) / 2
        var median = k(sorted[0])
        for x in sorted {
            acc += x.planM2.squareRoot()
            median = k(x)
            if acc >= half { break }
        }
        if let p = prior, p > 0 {
            let own = agree(p)
            if best.count < 3 || own.count >= best.count { return result(p, own) }
        }
        return result(median, agree(median))
    }
}
