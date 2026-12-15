import SwiftUI

/// План квартиры в PDF (A4 альбомная): план с размерами стен и список помещений с площадями.
/// Если метки есть — дальше листы «Ведомость меток»; на первом из них — условные обозначения значков
/// (на листе плана им не хватало места, когда помещений много).
/// Открывается на любом компьютере, можно печатать.
@MainActor
enum PlanPDF {
    static let page = CGSize(width: 842, height: 595)
    /// Строк ведомости на одном листе; на первом меньше — там ещё условные обозначения.
    private static let rowsPerPage = 28
    private static let rowsFirstPage = 23
    /// Значков условных обозначений в одной строке.
    private static let legendPerRow = 7

    static func write(project: ScanProject, plans: [PlanRoom], note: String? = nil,
                      showFurniture: Bool = true, sourceImage: UIImage? = nil, to url: URL) throws {
        let rows = markRows(project, plans)
        var markNumbers: [UUID: Int] = [:]
        for (i, r) in rows.enumerated() { markNumbers[r.id] = i + 1 }

        let legendItems = MarkBadge.legendItems(in: plans)
        let pdfFrame = PlanFrame(rooms: plans, size: CGSize(width: 560, height: 555), pad: 38)
        let hasPacks = pdfFrame.map { MarkBadge.layout(rooms: plans, frame: $0, radius: 6, editing: false).hasPacks } ?? false
        // Проверяем, поместится ли блок «Обозначения» в правую колонку листа плана (с учётом отступов, заказчика и сноски)
        let sourceBlockH: CGFloat = project.isUnderConstruction ? 175 : 0
        let estHeight: CGFloat = (project.client.isEmpty ? 85 : 105)
            + sourceBlockH
            + CGFloat(plans.count) * 32 + 36
            + (legendItems.isEmpty ? 0 : 25 + CGFloat(legendItems.count) * 18 + (hasPacks ? 18 : 0) + 38)
            + (note != nil ? 95 : 60)
        let legendOnPlan = !legendItems.isEmpty && estHeight <= 535

        var pages: [AnyView] = [AnyView(Sheet(project: project, plans: plans, note: note,
                                              showFurniture: showFurniture,
                                              sourceImage: sourceImage,
                                              markNumbers: markNumbers,
                                              legendItems: legendOnPlan ? legendItems : [],
                                              hasPacks: hasPacks,
                                              legendMoved: !legendItems.isEmpty && !legendOnPlan)
            .frame(width: page.width, height: page.height))]
        var parts: [[MarkRow]] = []
        var rest = rows[...]
        while !rest.isEmpty {
            let n = (parts.isEmpty && !legendOnPlan && !legendItems.isEmpty) ? rowsFirstPage : rowsPerPage
            parts.append(Array(rest.prefix(n)))
            rest = rest.dropFirst(n)
        }
        var legendRows: [[MarkBadge.LegendItem]] = []
        if !legendOnPlan && !legendItems.isEmpty {
            var k = 0
            while k < legendItems.count {
                legendRows.append(Array(legendItems[k..<min(k + legendPerRow, legendItems.count)]))
                k += legendPerRow
            }
        }
        for (i, part) in parts.enumerated() {
            pages.append(AnyView(MarkTable(title: project.title, rows: part,
                                           legend: i == 0 ? legendRows : [],
                                           hasPacks: i == 0 && !legendOnPlan && hasPacks,
                                           pageNo: i + 1, pageCount: parts.count)
                .frame(width: page.width, height: page.height)))
        }
        var box = CGRect(origin: .zero, size: page)
        guard let pdf = CGContext(url as CFURL, mediaBox: &box, nil) else { throw CocoaError(.fileWriteUnknown) }
        var drawn = 0
        for view in pages {
            let renderer = ImageRenderer(content: view)
            renderer.render { _, draw in
                pdf.beginPDFPage(nil)
                draw(pdf)
                pdf.endPDFPage()
                drawn += 1
            }
        }
        pdf.closePDF()
        if drawn == 0 { throw CocoaError(.fileWriteUnknown) }
    }

    // MARK: - Ведомость меток

    /// Строка ведомости: ячейки по столбцам; gray — значение по LiDAR (не рулетка).
    struct MarkRow: Identifiable {
        let id: UUID
        let mark: Mark
        var cells: [(text: String, gray: Bool)]
    }

    private static let columns: [(title: String, width: CGFloat)] = [
        ("Помещение", 130), ("№", 26), ("Что", 170), ("Стена", 130),
        ("От угла, мм", 80), ("От пола, мм", 80), ("Размер, от стены, мм", 150), ("Шт", 36),
    ]

    static func markRows(_ project: ScanProject, _ plans: [PlanRoom]) -> [MarkRow] {
        var rows: [MarkRow] = []
        func mm(_ v: Double) -> String { "\(Int((max(v, 0) * 1000).rounded()))" }
        var n = 0
        for room in plans {
            for pm in room.marks where !pm.mark.deleted {
                let m = pm.mark
                n += 1
                var what = project.markTitle(m)
                switch m.type {
                case .outlet:
                    if m.variant != nil, let v = m.variantTitle { what += " (\(v.lowercased()))" }
                case .riser:
                    if let v = m.variantTitle { what += " (\(v.lowercased()))" }
                case .water:
                    if m.variant != "drain", let v = m.variantTitle { what += " (\(v.lowercased()))" }
                case .light:
                    what += m.onCeiling ? " (потолок)" : " (стена)"
                default:
                    break
                }
                var wall = pm.wall == nil ? "—" : room.wallTitle(pm.wall)
                if m.onCeiling { wall = "Потолок · " + wall }
                if m.onFloor { wall = "Пол · " + wall }
                var along = (text: "—", gray: false)
                if pm.wall != nil { along = ((pm.alongTape ? "" : "≈ ") + mm(pm.left), !pm.alongTape) }
                var height = (text: "—", gray: false)
                if m.type != .riser && !m.onFloor { height = ((pm.heightTape ? "" : "≈ ") + mm(pm.bottom), !pm.heightTape) }
                var parts: [String] = []
                var gray = false
                if m.isBox {
                    if m.sized { parts.append("\(mm(m.width)) × \(mm(m.sizeHeight))") } else { parts.append("размер не измерен"); gray = true }
                }
                if m.tape[MarkField.diameter.rawValue] != nil, m.type == .riser || m.type == .water {
                    parts.append("Ø \(mm(m.diameter))")
                }
                if pm.wall != nil, m.onCeiling || m.onFloor || m.type == .riser {
                    parts.append("от стены " + (pm.offsetTape ? "" : "≈ ") + mm(pm.offset))
                    if !pm.offsetTape { gray = true }
                }
                rows.append(MarkRow(id: m.id, mark: m, cells: [
                    (room.name, false), ("\(n)", false), (what, false), (wall, false),
                    along, height, (parts.isEmpty ? "—" : parts.joined(separator: ", "), gray),
                    ("\(max(m.count, 1))", false),
                ]))
            }
        }
        return rows
    }

    private struct LegendCell: View {
        let item: MarkBadge.LegendItem

        var body: some View {
            HStack(spacing: 4) {
                MarkBadgeIcon(item: item, size: 11)
                Group {
                    if let w = item.word {
                        Text(item.title + " ") + Text(w).bold().foregroundColor(item.palette.wordLight)
                    } else {
                        Text(item.title)
                    }
                }
                .font(.system(size: 8.5)).lineLimit(1).minimumScaleFactor(0.65)
            }
            .frame(width: 108, alignment: .leading)
        }
    }

    private struct MarkTable: View {
        let title: String
        let rows: [MarkRow]
        /// Цветная легенда — только если не поместилась на лист плана (на остальных пусто).
        let legend: [[MarkBadge.LegendItem]]
        let hasPacks: Bool
        let pageNo: Int
        let pageCount: Int

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Ведомость меток").font(.system(size: 16, weight: .bold))
                    Spacer()
                    Text(pageCount > 1 ? "\(title) · лист \(pageNo) из \(pageCount)" : title)
                        .font(.system(size: 10)).foregroundColor(.gray)
                }
                .padding(.bottom, 8)
                if !legend.isEmpty {
                    Text("Обозначения").font(.system(size: 10, weight: .semibold))
                        .padding(.bottom, 4)
                    ForEach(Array(legend.enumerated()), id: \.offset) { _, row in
                        HStack(spacing: 4) {
                            ForEach(row) { item in LegendCell(item: item) }
                        }
                        .padding(.bottom, 2)
                    }
                    if hasPacks {
                        Text("Метки рядом — в одной рамке").font(.system(size: 8.5)).foregroundColor(.gray)
                            .padding(.top, 2)
                    }
                    Rectangle().fill(Color.gray.opacity(0.35)).frame(height: 0.5).padding(.vertical, 6)
                }
                HStack(spacing: 0) {
                    ForEach(Array(PlanPDF.columns.enumerated()), id: \.offset) { _, c in
                        Text(c.title).font(.system(size: 9, weight: .semibold)).lineLimit(1)
                            .frame(width: c.width, alignment: .leading)
                    }
                }
                .padding(.vertical, 3)
                Rectangle().fill(Color.black).frame(height: 0.8)
                ForEach(rows) { r in
                    HStack(spacing: 0) {
                        ForEach(Array(r.cells.enumerated()), id: \.offset) { i, cell in
                            let w = i < PlanPDF.columns.count ? PlanPDF.columns[i].width : 40
                            if i == 2 {
                                HStack(alignment: .top, spacing: 4) {
                                    MarkBadgeIcon(mark: r.mark, size: 10)
                                        .padding(.top, 1)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(cell.text).font(.system(size: 9)).lineLimit(1).monospacedDigit()
                                            .foregroundColor(cell.gray ? .gray : .black)
                                        if let note = r.mark.note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
                                            Text(note).font(.system(size: 7.5)).foregroundColor(.gray).lineLimit(2)
                                        }
                                    }
                                }
                                .frame(width: w, alignment: .leading)
                            } else {
                                Text(cell.text).font(.system(size: 9)).lineLimit(1).monospacedDigit()
                                    .foregroundColor(cell.gray ? .gray : .black)
                                    .frame(width: w, alignment: .leading)
                            }
                        }
                    }
                    .padding(.vertical, 2.5)
                    Rectangle().fill(Color.gray.opacity(0.35)).frame(height: 0.5)
                }
                Spacer(minLength: 0)
                HStack(alignment: .bottom, spacing: 8) {
                    Text("От угла — от левого угла стены, если стоять в комнате лицом к ней: до середины метки (у батареи, щитка, вентканала и кондиционера — до края). От пола — до середины (у них — до низа). Чёрное — измерено рулеткой; серое со знаком ≈ — по LiDAR, точность 2–5 см.")
                        .font(.system(size: 8.5)).foregroundColor(.gray)
                    Spacer(minLength: 4)
                    Text("Обмер \(AppVersion.full)")
                        .font(.system(size: 7.5)).foregroundColor(.gray.opacity(0.75))
                        .fixedSize()
                }
            }
            .padding(20)
            .foregroundColor(.black)
            .background(Color.white)
            .environment(\.colorScheme, .light)
        }
    }

    private struct Sheet: View {
        let project: ScanProject
        let plans: [PlanRoom]
        let note: String?
        let showFurniture: Bool
        let sourceImage: UIImage?
        let markNumbers: [UUID: Int]
        let legendItems: [MarkBadge.LegendItem]
        let hasPacks: Bool
        let legendMoved: Bool
        @AppStorage("units") private var units: Units = .mm

        var body: some View {
            HStack(alignment: .top, spacing: 18) {
                PlanCanvasView(rooms: plans, showLabels: true, showLengths: true, units: units,
                               showFurniture: showFurniture, calloutShortWalls: true,
                               isPDF: true, markNumbers: markNumbers)
                    .frame(width: 560, height: 555)
                VStack(alignment: .leading, spacing: 6) {
                    if project.isUnderConstruction {
                        Text("ПО ПЛАНУ ЗАСТРОЙЩИКА — НЕ ОБМЕР")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundColor(Color(white: 0.25))
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color(white: 0.45), lineWidth: 1))
                            .padding(.bottom, 2)
                    }
                    Text(project.isUnderConstruction ? "План квартиры" : "Обмерный план")
                        .font(.system(size: 18, weight: .bold))
                    Text(project.title).font(.system(size: 13, weight: .semibold))
                    if !project.client.isEmpty {
                        Text("Заказчик: \(project.client)").font(.system(size: 11))
                    }
                    Text(Date(), format: .dateTime.day().month(.wide).year())
                        .font(.system(size: 11)).foregroundColor(.gray)
                    if project.isUnderConstruction {
                        // тест Т6, п. 24: «потолок 2,70 · по умолч.» — один раз, а не в каждой комнате
                        Text(PlanFullScreen.devPlanFootnote(plans))
                            .font(.system(size: 10)).foregroundColor(.gray)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let s = project.screed {
                        Text(s ? "Высота измерена со стяжкой" : "Высота измерена без стяжки")
                            .font(.system(size: 10)).foregroundColor(.gray)
                    }
                    Divider().padding(.vertical, 4)
                    ForEach(plans) { r in
                        VStack(alignment: .leading, spacing: 1) {
                            HStack {
                                Text(r.name)
                                Spacer()
                                Text(m2(r.labelArea)).monospacedDigit()
                            }
                            .font(.system(size: 11))
                            if let n = project.summerNote(r) {
                                Text(n).font(.system(size: 8)).foregroundColor(.gray).fixedSize(horizontal: false, vertical: true)
                            }
                            if !r.heightText.isEmpty && !r.isPlanSource {
                                Text(r.heightText).font(.system(size: 9)).foregroundColor(.gray)
                            }
                        }
                    }
                    Divider().padding(.vertical, 4)
                    // 0.7.2 (тест Т6): балкон ×0,3, лоджия ×0,5 — как в итоге у застройщика
                    let area = project.apartmentArea(plans)
                    HStack {
                        Text(area.hasSummer ? "Площадь квартиры" : "Итого").bold()
                        Spacer()
                        Text(m2(area.rooms)).bold().monospacedDigit()
                    }
                    .font(.system(size: 12))
                    if area.hasSummer {
                        HStack {
                            Text("\(area.withWord.prefix(1).uppercased() + area.withWord.dropFirst()) (\(area.factorText))")
                            Spacer()
                            Text(m2(area.total)).monospacedDigit()
                        }
                        .font(.system(size: 11))
                        if let q = project.summerQuestionText {
                            Text(q + ". Проверьте по договору.").font(.system(size: 8)).foregroundColor(.gray)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if project.isUnderConstruction, let dp = project.devPlan {
                        sourcePlanBlock(dp)
                    }
                    if !legendItems.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Обозначения").font(.system(size: 11, weight: .bold))
                                .padding(.top, 6).padding(.bottom, 2)
                            ForEach(legendItems) { item in
                                HStack(spacing: 5) {
                                    MarkBadgeIcon(item: item, size: 11)
                                    Group {
                                        if let w = item.word {
                                            Text(item.title + " ") + Text(w).bold().foregroundColor(item.palette.wordLight)
                                        } else {
                                            Text(item.title)
                                        }
                                    }
                                    .font(.system(size: 8.5)).lineLimit(1)
                                }
                                .frame(height: 15, alignment: .leading)
                            }
                            if hasPacks {
                                Text("Метки рядом — в одной рамке")
                                    .font(.system(size: 8)).foregroundColor(.gray)
                                    .frame(height: 15, alignment: .leading)
                            }
                            Text("Число у значка — номер строки в «Ведомости меток»: там высота от пола и расстояние до угла.")
                                .font(.system(size: 7.5)).foregroundColor(.gray)
                                .padding(.top, 3)
                        }
                    } else if legendMoved {
                        Text("Обозначения — на листе «Ведомость меток».")
                            .font(.system(size: 9)).foregroundColor(.gray)
                            .padding(.top, 4)
                    }
                    Spacer()
                    if project.isUnderConstruction {
                        Text("Размеры сняты с плана застройщика. Перед заказом окон, кухни и мебели проверьте обмером после сдачи дома.")
                            .font(.system(size: 8.5)).foregroundColor(.gray)
                    } else {
                        if let note {
                            Text(note).font(.system(size: 9)).foregroundColor(Color(red: 0.1, green: 0.5, blue: 0.2))
                        }
                        Text(note == nil
                             ? "Размеры стен — внутренние, по скану LiDAR (iPhone), точность 2–6 см. Для рабочих чертежей уточняются рулеткой."
                             : "Размеры стен — внутренние. Измеренные рулеткой — точные, остальные рассчитаны по скану с поправкой.")
                            .font(.system(size: 9)).foregroundColor(.gray)
                    }
                    Text("Обмер \(AppVersion.full)")
                        .font(.system(size: 7.5)).foregroundColor(.gray.opacity(0.75))
                        .padding(.top, 2)
                }
                .frame(width: 220)
            }
            .padding(20)
            .foregroundColor(.black)
            .background(Color.white)
            .environment(\.colorScheme, .light)
        }

        private func sourcePlanBlock(_ dp: DeveloperPlan) -> some View {
            VStack(alignment: .leading, spacing: 3) {
                Text("Исходный план").font(.system(size: 10, weight: .bold))
                    .padding(.top, 6)
                if let img = sourceImage {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFit()
                        .border(Color.gray.opacity(0.35), width: 0.5)
                        .frame(maxWidth: 150, maxHeight: 110, alignment: .leading)
                }
                if let pg = dp.page, let pgs = dp.pages {
                    Text("Стр. \(pg) из \(pgs), PDF застройщика")
                        .font(.system(size: 8.5)).foregroundColor(.gray)
                }
                // Заказчику — только итог сверки: «Проверьте обводку» видит сам замерщик на экране (тест Т8-А п. 58)
                if let v = dp.areaVerdict, v.ok {
                    (Text("Проверка: ").bold() + Text("площади сходятся с планом застройщика"))
                        .font(.system(size: 8.5)).foregroundColor(.black)
                } else if let mm = dp.scale?.refMm {
                    (Text("Размеры: ").bold() + Text("по стене \(mm) мм из документов")).font(.system(size: 8.5)).foregroundColor(.black)
                }
                (Text("Точность: ").bold() + Text(dp.accuracyWord))
                    .font(.system(size: 8.5)).foregroundColor(.black)
                if dp.isLowResolution {
                    Text("План мелкий — размеры примерные; для точных размеров нужен PDF застройщика.")
                        .font(.system(size: 8)).foregroundColor(.gray)
                }
            }
        }

        private func m2(_ a: Double) -> String {
            String(format: "%.1f м²", a).replacingOccurrences(of: ".", with: ",")
        }
    }
}
