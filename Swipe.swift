import Foundation

struct Contact {
    let id: Int32
    let x, y: Float
}

struct Swipe {
    enum Action { case open, close }
    private var origins: [Int32: Contact] = [:]
    private var start = 0.0
    private var blocked = false
    private var paired = false
    private var last: Double?

    mutating func sample(_ fingers: [Contact], time: Double) -> Action? {
        if fingers.isEmpty {
            self = Swipe()
            return nil
        }
        // Some drivers omit the final empty frame when a device sleeps.
        if let last, time - last > 1.0 { self = Swipe() }
        last = time
        guard !blocked else { return nil }
        if origins.isEmpty { start = time }
        for f in fingers where origins[f.id] == nil { origins[f.id] = f }
        guard origins.count <= 2, fingers.count <= 2, time - start <= 0.75,
              !paired || fingers.count == 2 else {
            blocked = true
            return nil
        }
        guard fingers.count == 2, origins.count == 2 else { return nil }
        if !paired && time - start > 0.20 { blocked = true; return nil }
        paired = true
        let a = origins[fingers[0].id]!, b = origins[fingers[1].id]!
        let dx = fingers[0].x - a.x, du = fingers[1].x - b.x
        let vertical = max(abs(fingers[0].y - a.y), abs(fingers[1].y - b.y))
        if vertical > 0.14 { blocked = true; return nil }
        // One fingertip enters at the left edge, its neighbor may land a finger-width inside.
        let fromLeft = min(a.x, b.x) <= 0.055 && max(a.x, b.x) <= 0.19
        if fromLeft && min(dx, du) > 0.085 && min(dx, du) > vertical {
            blocked = true
            return .open
        }
        if max(dx, du) < -0.11 && -max(dx, du) > vertical {
            blocked = true
            return .close
        }
        return nil
    }
}
