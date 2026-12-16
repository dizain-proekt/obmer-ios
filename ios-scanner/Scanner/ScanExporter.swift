import Foundation
import RoomPlan
import UIKit
import simd

/// Перевод результата RoomPlan в наш формат dp-scan (JSON).
/// Формат описан в desktop/dp/passport.py: координаты ARKit (метры, y вверх),
/// матрицы 4x4 записаны по столбцам — 16 чисел.
///
/// Версия 2 добавляет «project» (адрес, заказчик, тип) и «rooms» — помещения с названиями,
/// статусом и контуром пола. Поля walls/doors/… — вся квартира, собранная StructureBuilder
/// (или простое объединение помещений, если сборка не удалась), как в версии 1.
/// Версия 3 — замеры рулеткой и план после расчёта («solved»). Версия 4 (0.6) — «marks»: метки инженерии.
/// С 0.6 у замера может быть «frame»: 2 — левый и правый угол стены отсчитаны по обходу контура.
/// Версия 5 (0.6.2) — «furniture»: выгружена ли мебель, и справка «exportInfo». При furniture = false
/// предметы не выгружаются нигде: objects, solved[].objects, solved[].removedObjectIds пустые, edits.objects нет.
/// Версия 6 (0.7) — строящаяся квартира по плану застройщика: kind = "underConstruction", source, ceiling;
/// синтетические walls/doors/windows/openings из обводки, чтобы desktop/dp/passport.py читал без переделки.
/// Версия 7 (0.7.2) — «area»: площадь квартиры с балконом ×0,3 / лоджией ×0,5; в rooms — summerFactor;
/// в solved[].openings — sharedWith у второй копии двери между двумя обведёнными комнатами (в синтетических
/// doors/openings она не выгружается — одна дверь на общую стену); в source — accuracy словами, lowResolution,
/// у checks — calcM2, perimeterM, offsetCm и summer (балкон и лоджия в сверку масштаба не входят).
enum ScanExporter {
    static func exportProject(_ p: ScanProject, rooms: [(RoomEntry, CapturedRoom)],
                              adjusted: Adjusted? = nil, furniture: Bool = true) async throws -> Data {
        let captured = rooms.map { $0.1 }
        var merged = captured.isEmpty ? "developerPlan" : "single"
        var walls: [CapturedRoom.Surface] = [], doors: [CapturedRoom.Surface] = []
        var windows: [CapturedRoom.Surface] = [], openings: [CapturedRoom.Surface] = []
        var floors: [CapturedRoom.Surface] = [], objects: [CapturedRoom.Object] = []
        func union() {
            walls = captured.flatMap(\.walls); doors = captured.flatMap(\.doors)
            windows = captured.flatMap(\.windows); openings = captured.flatMap(\.openings)
            floors = captured.flatMap(\.floors); objects = captured.flatMap(\.objects)
        }
        if captured.isEmpty {
            // обводка плана застройщика: сырых CapturedRoom нет
        } else if captured.count == 1 {
            union()
        } else {
            do {
                let s = try await StructureBuilder(options: [.beautifyObjects]).capturedStructure(from: captured)
                walls = s.walls; doors = s.doors; windows = s.windows
                openings = s.openings; floors = s.floors; objects = s.objects
                merged = "structureBuilder"
                // Apple бывает, что не склеил ничего и об ошибке не сказал: стены из файла пропадать не должны
                if walls.isEmpty, captured.contains(where: { !$0.walls.isEmpty }) {
                    union()
                    merged = "union"
                }
            } catch {
                union()
                merged = "union"
            }
        }
        if !furniture { objects = [] }
        let totalRooms = captured.isEmpty ? (adjusted?.rooms.count ?? p.rooms.count) : rooms.count
        var doc = body(walls: walls, doors: doors, windows: windows, openings: openings,
                       floors: floors, objects: objects, roomCount: totalRooms)
        let shared = PlanShared.duplicateOpenings(in: adjusted?.rooms ?? [])
        if captured.isEmpty, let planRooms = adjusted?.rooms, !planRooms.isEmpty {
            let synth = syntheticSurfaces(from: planRooms, skip: Set(shared.keys))
            doc["walls"] = synth.walls
            doc["doors"] = synth.doors
            doc["windows"] = synth.windows
            doc["openings"] = synth.openings
        }
        doc["version"] = 2
        doc["merged"] = merged
        doc["kind"] = p.kind.rawValue
        doc["project"] = [
            "id": p.id.uuidString, "title": p.title, "client": p.client, "kind": p.kind.rawValue,
        ]
        // Версия 3: замеры рулеткой и план после расчёта (координаты плана: x, z ARKit, метры).
        if let adjusted {
            doc["version"] = 3
            doc["measurements"] = (p.measurements ?? []).map { m -> [String: Any] in
                var d: [String: Any] = ["id": m.id.uuidString, "roomId": m.roomId.uuidString,
                                        "kind": m.kind.rawValue, "mm": m.mm,
                                        "date": ISO8601DateFormatter().string(from: m.date)]
                if let t = m.targetId { d["targetId"] = t.uuidString }
                // frame 2 — «левый/правый угол» по обходу контура (с 0.6); поля нет — замер введён раньше
                if let f = m.frame { d["frame"] = f }
                if let issue = adjusted.issues[m.id] { d["issue"] = issue }
                return d
            }
            doc["adjustment"] = ["scale": adjusted.scale, "scaleWalls": adjusted.scaleWalls,
                                 "method": "scale + closure least squares (sigma scan 30 mm, tape 2 mm)"]
            doc["solved"] = adjusted.rooms.map { r -> [String: Any] in
                [
                    "roomId": r.id.uuidString, "name": r.name, "ceiling": r.height, "area": r.area,
                    "floorXZ": r.floor.map { [Double($0.x), Double($0.y)] },
                    "walls": r.walls.map { w -> [String: Any] in
                        ["id": w.id.uuidString, "a": [Double(w.a.x), Double(w.a.y)],
                         "b": [Double(w.b.x), Double(w.b.y)], "length": w.length, "height": w.height]
                    },
                    "openings": r.openings.map { o -> [String: Any] in
                        var d: [String: Any] = ["id": o.id.uuidString,
                                                "kind": o.kind == .door ? "door" : o.kind == .window ? "window" : "opening",
                                                "a": [Double(o.a.x), Double(o.a.y)], "b": [Double(o.b.x), Double(o.b.y)],
                                                "width": o.width, "height": o.height, "bottom": o.bottom]
                        if let pid = o.parent { d["parentId"] = pid.uuidString }
                        if let main = shared[o.id] { d["sharedWith"] = main.uuidString }
                        if o.edited { d["edited"] = true }
                        if o.kind == .door, let s = o.swing {
                            d["opens"] = s > 0 ? "in" : "out"
                            let h = o.hingeAtB ? o.b : o.a
                            d["hinge"] = [Double(h.x), Double(h.y)]
                        }
                        if o.reveal > 0 { d["reveal"] = o.reveal }
                        if o.revealEstimate > 0 { d["revealLidar"] = o.revealEstimate }
                        return d
                    },
                    "objects": r.objects.map { o -> [String: Any] in
                        ["id": o.id.uuidString, "category": o.category,
                         "center": [Double(o.center.x), Double(o.center.y)], "angle": o.angle,
                         "width": o.width, "depth": o.depth, "height": o.height, "bottom": o.bottom,
                         "edited": o.edited]
                    },
                    "removedOpeningIds": r.removedOpenings.map { $0.id.uuidString },
                    "removedObjectIds": furniture ? r.removedObjects.map { $0.id.uuidString } : [],
                ]
            }
            // Правки пользователя как есть (тип проёма; предмет: удалён, тип, сдвиг, поворот, размер)
            if let e = p.edits, e.count > 0 {
                var edits: [String: Any] = [
                    "confirmed": e.confirmed ?? [],
                    "openings": e.openings,
                ]
                if furniture {
                    edits["objects"] = e.objects.mapValues { o -> [String: Any] in
                        var d: [String: Any] = ["deleted": o.deleted, "dx": o.dx, "dz": o.dz, "turn": o.turn]
                        if let c = o.category { d["category"] = c }
                        if let w = o.width { d["width"] = w }
                        if let v = o.depth { d["depth"] = v }
                        if let h = o.height { d["height"] = h }
                        return d
                    }
                }
                doc["edits"] = edits
            }
        }
        // Версия 4: метки инженерии (розетки, выключатели, свет, батареи, стояки, вода, щиток, вентиляция).
        let marks = p.marks ?? []
        if !marks.isEmpty {
            doc["version"] = 4
            var solved: [UUID: PlanMark] = [:]
            for r in adjusted?.rooms ?? [] { for pm in r.marks { solved[pm.id] = pm } }
            doc["marks"] = marks.map { m -> [String: Any] in
                let roomName = p.room(m.roomId)?.name ?? "Помещение"
                let title = Mark.title(m, among: marks)
                var d: [String: Any] = [
                    "id": m.id.uuidString, "roomId": m.roomId.uuidString, "room": roomName,
                    "type": m.type.rawValue, "title": title, "surface": m.surface ?? "wall",
                    "count": m.count, "tape": m.tape, "farFromWall": m.farFromWall,
                    "deleted": m.deleted, "manual": m.manual,
                    "date": ISO8601DateFormatter().string(from: m.date),
                ]
                if let v = m.variant ?? m.type.defaultVariant { d["variant"] = v }
                if let w = m.wallId { d["wallId"] = w.uuidString }
                if let l = m.label { d["label"] = l }
                if let n = m.note { d["note"] = n }
                var scan: [String: Any] = [:]
                if let v = m.along { scan["along"] = v }
                if let v = m.height { scan["height"] = v }
                if let v = m.offset { scan["offset"] = v }
                if !scan.isEmpty { d["scan"] = scan }
                if let w = m.world { d["world"] = w.map { Double($0) } }
                if let n = m.normal { d["normal"] = n.map { Double($0) } }
                if m.photo && !m.deleted { d["photo"] = ProjectStore.markPhotoName(room: roomName, title: title, id: m.id) }
                if m.isBox {
                    d["width"] = m.width
                    d["sizeHeight"] = m.sizeHeight
                    d["sized"] = m.sized
                }
                if m.type == .riser || (m.type == .water && m.variant == "drain") { d["diameter"] = m.diameter }
                if let pm = solved[m.id] {
                    d["along"] = pm.along
                    d["height"] = pm.height
                    d["offset"] = pm.offset
                    d["pointXZ"] = [Double(pm.point.x), Double(pm.point.y)]
                    if pm.wall != nil { d["wallLength"] = pm.wallLength }
                    if m.isBox {
                        d["left"] = pm.left
                        d["bottom"] = pm.bottom
                    }
                }
                return d
            }
            doc["marksInfo"] = [
                "type": "outlet, switch, light, radiator, riser, water, panel, vent, other",
                "variant": "outlet: power, data; riser: water, sewer, heating, gas; water: cold, hot, drain; vent: duct, ac",
                "surface": "wall, ceiling, floor",
                "along, height, offset": "итог на плане после расчёта, м: от левого угла стены (если стоять в комнате лицом к ней) до середины метки, от пола до середины, от стены в комнату",
                "left, bottom, width, sizeHeight": "метки с размером (батарея, щиток, вентиляция): до края и до низа, ширина и высота, м; sized = false — размер по умолчанию",
                "tape": "введено рулеткой, мм: along, height, offset, left, bottom, width, sizeHeight, diameter; чего здесь нет — то по LiDAR",
                "scan": "как сняло LiDAR (масштаб скана, до расчёта по замерам), м; manual = true — место задано пальцем на чертеже",
                "pointXZ": "точка на плане в координатах «solved» (x, z ARKit)",
                "world, normal": "точка сеанса AR и нормаль поверхности к камере",
                "farFromWall": "метка стояла дальше допуска от стены — место надо проверить",
                "deleted": "убрана в «Правке плана» (на плане и в 3D её нет)",
                "photo": "имя файла фото в комплекте, если отправляли «Фото окон, дверей и меток»",
            ]
        }
        // Версия 5 (0.6.2): с мебелью или «пустая коробка»
        if adjusted != nil { doc["version"] = 5 }
        // Версия 7 (0.7.2): площадь квартиры с коэффициентом летних помещений
        if let adjusted {
            let a = p.apartmentArea(adjusted.rooms)
            func r2(_ v: Double) -> Double { (v * 100).rounded() / 100 }
            doc["area"] = [
                "roomsM2": r2(a.rooms),
                "summerM2": r2(a.summerFull),
                "summerReducedM2": r2(a.summerReduced),
                "totalM2": r2(a.total),
                "factors": a.factors,
                "summerFromPlan": a.summerFromPlan,
                "factorSource": !p.isUnderConstruction ? "default" : p.devPlan?.summerCoef != nil ? "plan" : p.devPlan?.summerWhole != nil ? "user" : "default",
                "info": "roomsM2 — помещения без балконов и лоджий; totalM2 = roomsM2 + балконы и лоджии со своим коэффициентом (factors: из таблички застройщика, иначе 0,3 и 0,5); summerFromPlan — площадь балкона/лоджии взята с плана застройщика; factorSource — откуда коэффициент: plan — табличка застройщика, user — ответ человека, default — обычные 0,3 и 0,5",
            ]
        }
        doc["furniture"] = furniture
        if let s = p.screed { doc["screed"] = s }
        doc["exportInfo"] = [
            "furniture": furniture
                ? "true — файл с мебелью: предметы RoomPlan в objects (как сняты) и solved[].objects (после правок)"
                : "false — «пустая коробка»: стены, пол, окна, двери, проёмы и метки выгружены полностью, предметов нет — objects, solved[].objects и solved[].removedObjectIds пустые, правок предметов (edits.objects) нет",
            "version": "8 — areaM2 у комнат «Строится» — цифра плана, если обводка с ней сходится (contourM2 — по обводке), areaFromPlan — цифру плана оставил человек, contourFitted — границы балкона подобраны под цифру плана (примерные), zones — несколько цифр в одном помещении, screed — стяжка на полу (true — есть, false — ещё нет, нет поля — не ответили), opens — куда открывается дверь (in — в эту комнату, out — из неё), hinge — угол петель; 7 — area (площадь с коэффициентом балкона и лоджии), summerFactor у помещений, sharedWith у второй копии двери между комнатами"
                + (p.isUnderConstruction
                   ? "; 6 — план застройщика (kind = underConstruction, source, ceiling); геометрия стен и проёмов совместима с desktop/dp/passport.py"
                   : "; 5 — поле furniture и эта справка; marks и marksInfo — если в объекте есть метки"),
        ]
        if adjusted != nil { doc["version"] = 8 }
        // Версия 6 (0.7): источник данных (план застройщика или скан LiDAR)
        if p.isUnderConstruction, let dp = p.devPlan {
            doc["version"] = adjusted != nil ? 8 : 6
            var src: [String: Any] = [
                "type": "developerPlan",
                "label": "По плану застройщика, не обмер",
                "image": dp.image,
                "rotation": dp.rotation,
                "accuracyCm": dp.accuracyCm,
                "accuracy": dp.accuracyWord,
                "lowResolution": dp.isLowResolution,
            ]
            if let orig = dp.originalFile {
                var o: [String: Any] = ["file": orig]
                if let pg = dp.page { o["page"] = pg }
                if let pgs = dp.pages { o["pages"] = pgs }
                src["original"] = o
            }
            if let c = dp.crop {
                src["crop"] = [Double(c.minX), Double(c.minY), Double(c.width), Double(c.height)]
            }
            if let sc = dp.scale {
                var sDict: [String: Any] = [
                    "method": sc.method,
                    "mmPerPx": sc.mmPerPx,
                    "refPx": sc.refPx.map { [Double($0.x), Double($0.y)] },
                ]
                if let mm = sc.refMm { sDict["refMm"] = mm }
                if let m2 = sc.refM2 { sDict["refM2"] = m2 }
                src["scale"] = sDict
            }
            src["checks"] = dp.checks.map { ch -> [String: Any] in
                var d: [String: Any] = ["method": ch.method, "diffPct": ch.diffPct]
                if let rid = ch.room {
                    d["roomId"] = rid.uuidString
                    if let name = p.room(rid)?.name { d["room"] = name }
                }
                if let mm = ch.planMm { d["planMm"] = mm }
                if let m2 = ch.planM2 { d["planM2"] = m2 }
                if let v = ch.calcM2 { d["calcM2"] = (v * 100).rounded() / 100 }
                if let v = ch.perimeterM { d["perimeterM"] = (v * 100).rounded() / 100 }
                if let v = DeveloperPlan.offsetCm(ch) { d["offsetCm"] = (v * 10).rounded() / 10 }
                if ch.summer == true { d["summer"] = true }
                return d
            }
            if let total = dp.totalPlanM2 { src["totalPlanM2"] = total }
            doc["source"] = src
            doc["ceiling"] = [
                "m": dp.ceiling,
                "source": dp.ceilingIsDefault ? "default" : "user",
            ]
        } else {
            doc["source"] = ["type": "scan"]
        }

        if captured.isEmpty, let planRooms = adjusted?.rooms {
            doc["rooms"] = planRooms.map { r -> [String: Any] in
                let entry = p.room(r.id)
                var d: [String: Any] = [
                    "id": r.id.uuidString, "name": r.name,
                    "type": entry?.type.rawValue ?? "other",
                    "status": entry?.status.rawValue ?? "scanned",
                    "source": "plan",
                    "areaM2": (r.labelArea * 100).rounded() / 100,
                    "contourM2": (r.area * 100).rounded() / 100,
                    "wallIds": r.walls.map { $0.id.uuidString },
                    "floorPolygonWorld": r.floor.map { [Double($0.x), 0.0, Double($0.y)] },
                ]
                if let pm2 = entry?.planM2 { d["planM2"] = pm2 }
                if entry?.planAccepted == true { d["areaFromPlan"] = true }
                if r.fitted { d["contourFitted"] = true }
                if r.zones.count > 1 { d["zones"] = r.zones.map { ["planM2": $0.planM2, "type": $0.type?.rawValue ?? ""] as [String: Any] } }
                if let e = entry, let f = p.summerFactor(e) { d["summerFactor"] = f }
                return d
            }
        } else {
            doc["rooms"] = rooms.map { e, r -> [String: Any] in
                var d: [String: Any] = [
                    "id": e.id.uuidString, "name": e.name, "type": e.type.rawValue,
                    "status": e.status.rawValue, "warnings": e.warnings,
                    "wallIds": r.walls.map { $0.identifier.uuidString },
                ]
                if let s = e.sessionId { d["sessionId"] = s.uuidString }
                if let f = p.summerFactor(e) { d["summerFactor"] = f }
                // проверка глубины LiDAR (0.5): вердикт и цифры по каждому окну и двери — для калибровки порогов
                if let checks = e.depthChecks, !checks.isEmpty {
                    d["depthChecks"] = checks.mapValues { c -> [String: Any] in
                        var x: [String: Any] = ["verdict": c.verdict.rawValue, "frames": c.frames, "spots": c.spots]
                        if let v = c.depth { x["depth"] = v }
                        if let v = c.inner { x["inner"] = v }
                        if let v = c.band { x["band"] = v }
                        if let v = c.glass { x["glass"] = v }
                        if let v = c.ring { x["ring"] = v }
                        if let v = c.reveal { x["reveal"] = v }
                        if let v = c.width { x["width"] = v }
                        if let v = c.height { x["height"] = v }
                        if let v = c.warning { x["warning"] = v }
                        return x
                    }
                }
                if let f = r.floors.first {
                    d["floorPolygonWorld"] = f.polygonCorners.map { c -> [Double] in
                        let w = f.transform * SIMD4<Float>(c.x, c.y, c.z, 1)
                        return [Double(w.x), Double(w.y), Double(w.z)]
                    }
                }
                return d
            }
        }
        return try JSONSerialization.data(withJSONObject: doc, options: [.prettyPrinted, .sortedKeys])
    }

    /// Синтетические поверхности ARKit из PlanRoom (для обводки плана застройщика),
    /// чтобы `desktop/dp/passport.py` читал JSON v6 без переделки.
    private static func syntheticSurfaces(from rooms: [PlanRoom], skip: Set<UUID> = []) -> (walls: [[String: Any]], doors: [[String: Any]], windows: [[String: Any]], openings: [[String: Any]]) {
        func matrix(_ a: CGPoint, _ b: CGPoint, height: Double, bottom: Double) -> [Double] {
            let dx = Double(b.x - a.x), dz = Double(b.y - a.y)
            let L = max(hypot(dx, dz), 0.0001)
            let ux = dx / L, uz = dz / L
            let nx = -uz, nz = ux
            let mx = Double(a.x + b.x) / 2, mz = Double(a.y + b.y) / 2
            let my = bottom + height / 2
            return [ux, 0, uz, 0,  0, 1, 0, 0,  nx, 0, nz, 0,  mx, my, mz, 1]
        }
        var walls: [[String: Any]] = [], doors: [[String: Any]] = []
        var windows: [[String: Any]] = [], openings: [[String: Any]] = []
        for r in rooms {
            for w in r.walls where w.length > 0.01 {
                walls.append([
                    "id": w.id.uuidString,
                    "category": "wall",
                    "dimensions": [w.length, w.height, 0.0],
                    "transform": matrix(w.a, w.b, height: w.height, bottom: 0),
                    "confidence": "high",
                ])
            }
            // вторая копия двери между комнатами (skip) — та же дверь, не выгружаем
            for o in r.openings where o.width > 0.01 && !skip.contains(o.id) {
                var item: [String: Any] = [
                    "id": o.id.uuidString,
                    "category": o.kind.code,
                    "dimensions": [o.width, o.height, 0.0],
                    "transform": matrix(o.a, o.b, height: o.height, bottom: o.bottom),
                    "confidence": "high",
                ]
                if let pid = o.parent { item["parentId"] = pid.uuidString }
                switch o.kind {
                case .door:
                    item["isOpen"] = false
                    doors.append(item)
                case .window:
                    windows.append(item)
                case .opening:
                    openings.append(item)
                }
            }
        }
        return (walls, doors, windows, openings)
    }

    private static func body(walls: [CapturedRoom.Surface], doors: [CapturedRoom.Surface],
                             windows: [CapturedRoom.Surface], openings: [CapturedRoom.Surface],
                             floors: [CapturedRoom.Surface], objects: [CapturedRoom.Object],
                             roomCount: Int) -> [String: Any] {
        [
            "format": "dp-scan",
            "version": 1,
            "appVersion": AppVersion.short,
            "appBuild": AppVersion.build,
            "createdAt": ISO8601DateFormatter().string(from: Date()),
            "device": "\(UIDevice.current.model), iOS \(UIDevice.current.systemVersion)",
            "units": "meters",
            "coordinateSystem": "ARKit: y вверх, матрицы 4x4 по столбцам",
            "roomCount": roomCount,
            "walls": walls.map(surface),
            "doors": doors.map(surface),
            "windows": windows.map(surface),
            "openings": openings.map(surface),
            "floors": floors.map(surface),
            "objects": objects.map(object),
        ]
    }

    private static func surface(_ s: CapturedRoom.Surface) -> [String: Any] {
        var d: [String: Any] = [
            "id": s.identifier.uuidString,
            "dimensions": vec(s.dimensions),
            "transform": mat(s.transform),
            "confidence": confidence(s.confidence),
        ]
        switch s.category {
        case .wall: d["category"] = "wall"
        case .door(let isOpen):
            d["category"] = "door"
            d["isOpen"] = isOpen
        case .window: d["category"] = "window"
        case .opening: d["category"] = "opening"
        case .floor: d["category"] = "floor"
        @unknown default: d["category"] = "unknown"
        }
        if let parent = s.parentIdentifier {
            d["parentId"] = parent.uuidString
        }
        // Углы контура (у пола — форма комнаты) сразу в мировых координатах
        if !s.polygonCorners.isEmpty {
            d["polygonCornersWorld"] = s.polygonCorners.map { c -> [Double] in
                let w = s.transform * SIMD4<Float>(c.x, c.y, c.z, 1)
                return [Double(w.x), Double(w.y), Double(w.z)]
            }
        }
        return d
    }

    private static func object(_ o: CapturedRoom.Object) -> [String: Any] {
        [
            "id": o.identifier.uuidString,
            "category": String(describing: o.category),
            "dimensions": vec(o.dimensions),
            "transform": mat(o.transform),
            "confidence": confidence(o.confidence),
        ]
    }

    private static func vec(_ v: simd_float3) -> [Double] {
        [Double(v.x), Double(v.y), Double(v.z)]
    }

    private static func mat(_ m: simd_float4x4) -> [Double] {
        [m.columns.0, m.columns.1, m.columns.2, m.columns.3]
            .flatMap { [Double($0.x), Double($0.y), Double($0.z), Double($0.w)] }
    }

    private static func confidence(_ c: CapturedRoom.Confidence) -> String {
        switch c {
        case .high: return "high"
        case .medium: return "medium"
        case .low: return "low"
        @unknown default: return "unknown"
        }
    }
}
