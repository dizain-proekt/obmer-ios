import Foundation
import RoomPlan

/// Придуманная двухкомнатная квартира в том виде, в каком её сохраняет RoomPlan (`CapturedRoom`, JSON).
/// Нужна автотестам: у симулятора нет LiDAR, а проверять экраны «Вторички» и «Новостройки» на чём-то надо.
/// Это НЕ проверка съёмки. Координаты — метры, x вправо, z вниз, пол на y = −1,4.
enum FakeScans {
    struct Opening { let kind: String; let wall: Int; let at: Double; let width: Double; let height: Double; let bottom: Double }
    struct Object { let category: String; let x, z, w, d, h: Double }
    struct Room {
        let name: String
        let corners: [(Double, Double)]
        let openings: [Opening]
        let objects: [Object]
        var height = 2.72
    }

    /// Порядок — как в шаблоне «1-комнатная»: гостиная, кухня, санузел, прихожая.
    static let flat: [Room] = [
        Room(name: "Гостиная", corners: [(0, 0), (4.2, 0), (4.2, 5.0), (0, 5.0)],
             openings: [Opening(kind: "window", wall: 3, at: 2.5, width: 1.8, height: 1.45, bottom: 0.85),
                        Opening(kind: "door", wall: 1, at: 4.2, width: 0.82, height: 2.05, bottom: 0)],
             objects: [Object(category: "sofa", x: 1.1, z: 4.4, w: 2.1, d: 0.9, h: 0.8),
                       Object(category: "table", x: 2.2, z: 2.4, w: 1.2, d: 0.8, h: 0.75),
                       Object(category: "television", x: 2.0, z: 0.1, w: 1.2, d: 0.08, h: 0.7)]),
        Room(name: "Кухня", corners: [(4.32, 0), (7.4, 0), (7.4, 3.1), (4.32, 3.1)],
             openings: [Opening(kind: "window", wall: 1, at: 1.5, width: 1.4, height: 1.45, bottom: 0.85),
                        Opening(kind: "door", wall: 2, at: 2.4, width: 0.8, height: 2.05, bottom: 0)],
             objects: [Object(category: "refrigerator", x: 4.7, z: 0.35, w: 0.6, d: 0.62, h: 1.9),
                       Object(category: "stove", x: 5.9, z: 0.32, w: 0.6, d: 0.6, h: 0.88),
                       Object(category: "sink", x: 6.8, z: 0.32, w: 0.55, d: 0.5, h: 0.2)]),
        Room(name: "Санузел", corners: [(5.9, 3.22), (7.4, 3.22), (7.4, 5.0), (5.9, 5.0)],
             openings: [Opening(kind: "door", wall: 3, at: 0.6, width: 0.7, height: 2.05, bottom: 0)],
             objects: [Object(category: "toilet", x: 7.0, z: 3.7, w: 0.38, d: 0.6, h: 0.75),
                       Object(category: "bathtub", x: 6.65, z: 4.62, w: 1.4, d: 0.7, h: 0.6)]),
        Room(name: "Прихожая", corners: [(4.32, 3.22), (5.78, 3.22), (5.78, 5.0), (4.32, 5.0)],
             openings: [Opening(kind: "door", wall: 2, at: 0.7, width: 0.9, height: 2.1, bottom: 0),
                        Opening(kind: "door", wall: 3, at: 0.8, width: 0.82, height: 2.05, bottom: 0),
                        Opening(kind: "door", wall: 0, at: 0.75, width: 0.8, height: 2.05, bottom: 0),
                        Opening(kind: "door", wall: 1, at: 1.18, width: 0.7, height: 2.05, bottom: 0)],
             objects: [Object(category: "storage", x: 4.6, z: 4.6, w: 0.5, d: 0.6, h: 2.2)]),
    ]

    static let floorY = -1.4

    static func json(_ r: Room) -> [String: Any] {
        let n = r.corners.count
        var walls: [[String: Any]] = [], doors: [[String: Any]] = [], windows: [[String: Any]] = [], gaps: [[String: Any]] = []
        var ids: [String] = []
        for i in 0..<n {
            let a = r.corners[i], b = r.corners[(i + 1) % n], l = length(a, b), id = UUID().uuidString
            ids.append(id)
            walls.append(surface(id, ["wall": [:] as [String: Any]], a, b, from: 0, to: l, height: r.height, bottom: 0, parent: nil))
        }
        for o in r.openings {
            let a = r.corners[o.wall], b = r.corners[(o.wall + 1) % n]
            let cat: [String: Any] = o.kind == "door" ? ["door": ["isOpen": false]] : [o.kind: [:] as [String: Any]]
            let s = surface(UUID().uuidString, cat, a, b, from: o.at - o.width / 2, to: o.at + o.width / 2, height: o.height, bottom: o.bottom, parent: ids[o.wall])
            if o.kind == "door" { doors.append(s) } else if o.kind == "window" { windows.append(s) } else { gaps.append(s) }
        }
        let cx = r.corners.map(\.0).reduce(0, +) / Double(n), cz = r.corners.map(\.1).reduce(0, +) / Double(n)
        let xs = r.corners.map(\.0), zs = r.corners.map(\.1)
        let lie: [Double] = [1, 0, 0, 0, 0, 0, 1, 0, 0, -1, 0, 0, cx, floorY, cz, 1]
        let size: [Double] = [xs.max()! - xs.min()!, zs.max()! - zs.min()!, 0]
        let poly: [[Double]] = r.corners.map { [$0.0 - cx, $0.1 - cz, 0] }
        // пол: плоскость лежит, её z смотрит вверх; углы — в её координатах
        let floor: [String: Any] = [
            "identifier": UUID().uuidString, "category": ["floor": [:] as [String: Any]], "confidence": ["high": [:] as [String: Any]],
            "dimensions": size, "transform": lie, "polygonCorners": poly,
            "completedEdges": [] as [Any], "curve": NSNull(), "parentIdentifier": NSNull(), "story": 0,
        ]
        let objects: [[String: Any]] = r.objects.map { o -> [String: Any] in
            let y = floorY + o.h / 2 + (o.category == "television" ? 1.1 : 0), box: [Double] = [o.w, o.h, o.d]
            let place: [Double] = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, o.x, y, o.z, 1]
            return ["identifier": UUID().uuidString, "category": [o.category: [:] as [String: Any]], "confidence": ["high": [:] as [String: Any]],
             "dimensions": box, "transform": place, "story": 0]
        }
        return ["identifier": UUID().uuidString, "version": 2, "story": 0, "walls": walls, "doors": doors, "windows": windows,
                "openings": gaps, "objects": objects, "floors": [floor]]
    }

    static func length(_ a: (Double, Double), _ b: (Double, Double)) -> Double { hypot(a.0 - b.0, a.1 - b.1) }

    private static func surface(_ id: String, _ category: [String: Any], _ a: (Double, Double), _ b: (Double, Double),
                                from: Double, to: Double, height: Double, bottom: Double, parent: String?) -> [String: Any] {
        let l = length(a, b), ux = (b.0 - a.0) / l, uz = (b.1 - a.1) / l, m = (from + to) / 2
        let x = a.0 + ux * m, y = floorY + bottom + height / 2, z = a.1 + uz * m
        let place: [Double] = [ux, 0, uz, 0, 0, 1, 0, 0, -uz, 0, ux, 0, x, y, z, 1], size: [Double] = [to - from, height, 0]
        let edges: [[String: Any]] = ["top", "bottom", "left", "right"].map { [$0: [String: Any]()] }
        var s: [String: Any] = [
            "identifier": id, "category": category, "confidence": ["high": [:] as [String: Any]],
            "dimensions": size, "transform": place, "completedEdges": edges,
            "polygonCorners": [] as [Any], "curve": NSNull(), "parentIdentifier": NSNull(), "story": 0,
        ]
        if let parent { s["parentIdentifier"] = parent }
        return s
    }

    // MARK: Служебные поля RoomPlan

    /// `CapturedRoom`, прочитанный самим RoomPlan. Формат у Apple не описан: служебные поля, которых не хватает,
    /// подбираем по ответам декодера. `replaced` — поля, где не подошло НАШЕ значение: геометрия уже не та, это ошибка.
    static func captured(_ r: Room) throws -> (room: CapturedRoom, added: [String], replaced: [String]) {
        var o: Any = json(r), tried: [String: Int] = [:], good: [String: Int] = [:], added: [String] = [], replaced: [String] = []
        let identity: [Double] = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]
        let options: [Any] = [NSNull(), [Any](), [String: Any](), 0, "", false, 1, [0, 0] as [Double], [0, 0, 0] as [Double],
                              [0, 0, 0, 0] as [Double], identity, UUID().uuidString]
        func text(_ p: [CodingKey], _ any: Bool) -> String { p.map { $0.intValue.map { any ? "*" : "\($0)" } ?? $0.stringValue }.joined(separator: "/") }
        var last: Error = CocoaError(.coderReadCorrupt)
        for _ in 0..<3000 {
            do {
                return (try JSONDecoder().decode(CapturedRoom.self, from: JSONSerialization.data(withJSONObject: o)), added, replaced)
            } catch let e as DecodingError {
                last = e
                var path: [CodingKey], missing = false
                switch e {
                case .keyNotFound(let k, let c): path = c.codingPath + [k]; missing = true
                case .typeMismatch(_, let c), .valueNotFound(_, let c), .dataCorrupted(let c): path = c.codingPath
                @unknown default: throw e
                }
                // поле внутри того, что подставили мы сами: меняем подставленное целиком
                if let n = (1...max(path.count, 1)).first(where: { tried[text(Array(path.prefix($0)), false)] != nil }) { path = Array(path.prefix(n)) }
                guard !path.isEmpty else { throw e }
                let id = text(path, false), any = text(path, true)
                let i = tried[id].map { $0 + 1 } ?? good[any] ?? 0
                guard i < options.count, let next = put(o, path, options[i]) else { throw e }
                if tried[id] == nil, good[any] == nil {
                    if missing { added.append(any) } else { replaced.append("\(any): \("\(e)".prefix(300))") }
                }
                tried[id] = i
                good[any] = i
                o = next
            }
        }
        throw last
    }

    /// То, что лежит на диске у настоящего обмера: запись самого RoomPlan.
    static func data(_ r: Room) throws -> Data { try JSONEncoder().encode(captured(r).room) }

    private static func put(_ o: Any, _ path: [CodingKey], _ v: Any) -> Any? {
        guard let f = path.first else { return v }
        let rest = Array(path.dropFirst())
        if var d = o as? [String: Any] {
            guard let n = put(d[f.stringValue] ?? NSNull(), rest, v) else { return nil }
            d[f.stringValue] = n
            return d
        }
        if var a = o as? [Any], let i = f.intValue, i < a.count, let n = put(a[i], rest, v) { a[i] = n; return a }
        return nil
    }
}
