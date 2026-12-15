import CoreGraphics
import Foundation

/// Правки пользователя поверх скана. Применяются до расчёта по замерам:
/// скан → правки → масштаб и контур по рулетке.
extension PlanEdits {
    func apply(_ rooms: [PlanRoom]) -> [PlanRoom] {
        guard count > 0 else { return rooms }
        return rooms.map { room in
            var r = room
            var kept: [PlanRoom.Opening] = []
            for var o in r.openings {
                guard let code = openings[o.id.uuidString] else { kept.append(o); continue }
                if code == "wall" {
                    o.edited = true
                    r.removedOpenings.append(o)
                    continue
                }
                if let kind = PlanRoom.OpeningKind(code: code), kind != o.kind {
                    // окно стало дверью или проёмом — низ на полу; дверь стала окном — подоконник 0,8 м
                    if kind != .window { o.bottom = 0 }
                    if kind == .window && o.kind != .window {
                        o.bottom = 0.8
                        o.height = min(o.height, max(r.height - 1.0, 0.5))
                    }
                    o.kind = kind
                }
                o.edited = true
                kept.append(o)
            }
            r.openings = kept

            var objs: [PlanObject] = []
            for var o in r.objects {
                guard let e = objects[o.id.uuidString] else { objs.append(o); continue }
                if let c = e.category { o.category = c }
                o.center = CGPoint(x: o.center.x + CGFloat(e.dx), y: o.center.y + CGFloat(e.dz))
                o.angle += e.turn
                if let w = e.width { o.width = w }
                if let d = e.depth { o.depth = d }
                if let h = e.height { o.height = h }
                o.edited = true
                if e.deleted { r.removedObjects.append(o) } else { objs.append(o) }
            }
            r.objects = objs
            return r
        }
    }
}
