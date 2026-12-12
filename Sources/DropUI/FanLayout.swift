// Plain geometry for the fan: where each option sits on the rings around the
// corner, how big the window has to be, and which option is under the pointer.
// No views in here, so it's all tested directly.

import CoreGraphics
import Foundation

/// Geometry of the corner fan. Choices sit on quarter-circle rings around the
/// orb, inner ring first, so the most common actions are the shortest drag away.
/// All points are in window coordinates with the origin at the top left.
struct FanLayout: Equatable {
    static let orbDiameter: CGFloat = 54
    /// Distance from the window edge to the orb center.
    static let inset: CGFloat = 48
    static let idleSize: CGFloat = 70
    static let chipDiameter: CGFloat = 66
    static let firstRadius: CGFloat = 112
    static let ringSpacing: CGFloat = 80
    static let minChipSpacing: CGFloat = 76
    /// Space past the outer chips for the caption: its tallest form (two-line
    /// title, detail and hint) is about 89 pt, plus clearance on both sides.
    static let captionRoom: CGFloat = 100

    let corner: ScreenCorner
    let size: CGFloat
    let anchor: CGPoint
    let points: [CGPoint]
    /// Which ring each chip is on (0 = innermost) and its place along that ring.
    let slots: [Slot]
    let outerRadius: CGFloat

    struct Slot: Equatable {
        let ring: Int
        let position: Int
    }

    /// A layout for `count` chips. With `count == 0` it is just big enough for the
    /// result caption next to the orb.
    init(count: Int, corner: ScreenCorner) {
        self.corner = corner
        let startAngle = 5.0 * Double.pi / 180
        let sweep = 80.0 * Double.pi / 180

        var rings: [(radius: CGFloat, count: Int)] = []
        var radius = Self.firstRadius
        var remaining = count
        while remaining > 0 {
            let capacity = max(2, Int(CGFloat(sweep) * radius / Self.minChipSpacing) + 1)
            let n = min(capacity, remaining)
            rings.append((radius, n))
            remaining -= n
            radius += Self.ringSpacing
        }
        outerRadius = rings.last?.radius ?? Self.firstRadius
        size = Self.inset + outerRadius + Self.chipDiameter / 2 + Self.captionRoom
        anchor = CGPoint(x: corner.isRight ? size - Self.inset : Self.inset,
                         y: corner.isTop ? Self.inset : size - Self.inset)

        let dx: CGFloat = corner.isRight ? -1 : 1
        let dy: CGFloat = corner.isTop ? 1 : -1
        var points: [CGPoint] = []
        var slots: [Slot] = []
        for (ringIndex, ring) in rings.enumerated() {
            for index in 0..<ring.count {
                slots.append(Slot(ring: ringIndex, position: index))
                let t = ring.count == 1 ? 0.5 : Double(index) / Double(ring.count - 1)
                let angle = startAngle + t * sweep
                points.append(CGPoint(x: anchor.x + dx * CGFloat(cos(angle)) * ring.radius,
                                      y: anchor.y + dy * CGFloat(sin(angle)) * ring.radius))
            }
        }
        self.points = points
        self.slots = slots
    }

    /// Unit vector from the orb towards chip `index`, for the hover lift.
    func outward(_ index: Int) -> CGVector {
        let p = points[index]
        let length = max(1, hypot(p.x - anchor.x, p.y - anchor.y))
        return CGVector(dx: (p.x - anchor.x) / length, dy: (p.y - anchor.y) / length)
    }

    /// The window while a file is being dragged somewhere: big enough to hold a
    /// glowing landing zone around the orb and its "Drop here" caption.
    static func landing(corner: ScreenCorner) -> FanLayout { FanLayout(count: 0, corner: corner) }

    /// Radius of the landing zone shown while a file is being dragged.
    static let landingRadius: CGFloat = firstRadius + chipDiameter / 2

    /// The small window used while idle.
    static func idle(corner: ScreenCorner) -> FanLayout { FanLayout(count: 0, corner: corner, idle: true) }

    private init(count: Int, corner: ScreenCorner, idle: Bool) {
        self.corner = corner
        // Just the orb plus room for its hover lift and shadow, so the idle
        // window covers nothing but the circle itself.
        size = Self.idleSize
        anchor = CGPoint(x: Self.idleSize / 2, y: Self.idleSize / 2)
        points = []
        slots = []
        outerRadius = 0
    }

    /// The chip under `point`, or nil over the orb (cancel) or empty space.
    func chip(at point: CGPoint) -> Int? {
        if hypot(point.x - anchor.x, point.y - anchor.y) < Self.orbDiameter / 2 + 8 { return nil }
        var best: (index: Int, distance: CGFloat)?
        for (index, center) in points.enumerated() {
            let distance = hypot(point.x - center.x, point.y - center.y)
            if distance < Self.chipDiameter / 2 + 12, distance < (best?.distance ?? .infinity) {
                best = (index, distance)
            }
        }
        return best?.index
    }

    static let captionWidth: CGFloat = 220

    /// Where the caption goes: past the far end of the fan, against the screen
    /// edge, where no chip can sit under it.
    var captionPoint: CGPoint {
        let half = Self.captionWidth / 2 + 8
        let distance = outerRadius + Self.chipDiameter / 2 + 50
        return CGPoint(x: corner.isRight ? size - half : half,
                       y: anchor.y + (corner.isTop ? distance : -distance))
    }

    /// Radius of the frosted backdrop behind the chips.
    var backdropRadius: CGFloat { outerRadius + Self.chipDiameter / 2 + 14 }

    /// The window frame, in screen coordinates, that keeps the orb at `orbCenter`.
    func windowFrame(orbCenter: CGPoint) -> CGRect {
        CGRect(x: orbCenter.x - anchor.x, y: orbCenter.y - (size - anchor.y), width: size, height: size)
    }
}
