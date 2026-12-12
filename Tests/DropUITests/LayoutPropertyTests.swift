// Fan geometry for random counts and corners: options don't overlap, stay
// inside the window, and the caption never covers one.

import AppKit
import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import DropUI

// Invariant tests for the corner fan, over every corner and every chip count
// the wheel can show. Pure geometry plus one off-screen measurement; no windows.

@Suite("Properties: Fan layout")
struct LayoutPropertyTests {
    static let counts = Array(0...24)
    static let r = FanLayout.chipDiameter / 2

    static func cases() -> [(ScreenCorner, Int)] {
        ScreenCorner.allCases.flatMap { corner in counts.map { (corner, $0) } }
    }

    /// Tallest caption the orb can show: two-line title, two-line detail and a
    /// hint, measured off-screen at the real caption width.
    @MainActor static func captionHeight(titleLines: Int) -> CGFloat {
        let long = String(repeating: "Something long enough to wrap ", count: 4)
        let title = titleLines == 2 ? long : "That didn't work"
        let view = CaptionView(caption: .init(title: title, detail: long, tone: .error, hint: "Click the circle to see it"))
            .frame(width: FanLayout.captionWidth)
            .fixedSize(horizontal: false, vertical: true)
        return NSHostingView(rootView: view).fittingSize.height
    }

    static func captionRect(_ layout: FanLayout, height: CGFloat) -> CGRect {
        let c = layout.captionPoint
        return CGRect(x: c.x - FanLayout.captionWidth / 2, y: c.y - height / 2, width: FanLayout.captionWidth, height: height)
    }

    /// Invariants: one slot per point per chip; chips never overlap each other or
    /// the orb; every chip is fully inside the window.
    @Test func chipsAreCountedSeparatedAndInside() {
        for (corner, count) in Self.cases() {
            let layout = FanLayout(count: count, corner: corner)
            let tag = "\(corner) count \(count)"
            #expect(layout.points.count == count && layout.slots.count == count, "\(tag)")
            #expect(Set(layout.slots.map { "\($0.ring).\($0.position)" }).count == count, "\(tag): repeated slot")
            let window = CGRect(x: 0, y: 0, width: layout.size, height: layout.size)
            for (i, p) in layout.points.enumerated() {
                let chip = CGRect(x: p.x - Self.r, y: p.y - Self.r, width: Self.r * 2, height: Self.r * 2)
                #expect(window.contains(chip), "\(tag): chip \(i) at \(p) leaves \(window)")
                #expect(hypot(p.x - layout.anchor.x, p.y - layout.anchor.y) >= FanLayout.orbDiameter / 2 + Self.r,
                        "\(tag): chip \(i) at \(p) overlaps the orb")
                for j in layout.points.indices where j > i {
                    let q = layout.points[j]
                    #expect(hypot(p.x - q.x, p.y - q.y) >= FanLayout.chipDiameter, "\(tag): chips \(i) and \(j) overlap")
                }
            }
        }
    }

    /// Invariant: the caption is fully inside the window and covers no chip, for
    /// a one-line title with a two-line detail and a hint.
    @Test @MainActor func captionFitsAndCoversNoChip() {
        Self.checkCaption(height: Self.captionHeight(titleLines: 1))
    }

    /// Same invariant for the tallest caption: two-line title, two-line detail, hint.
    @Test
    @MainActor func tallestCaptionFitsAndCoversNoChip() {
        Self.checkCaption(height: Self.captionHeight(titleLines: 2))
    }

    static func checkCaption(height: CGFloat) {
        #expect(height > 20, "measured caption height \(height)")
        for (corner, count) in Self.cases() {
            let layout = FanLayout(count: count, corner: corner)
            let caption = Self.captionRect(layout, height: height)
            let tag = "\(corner) count \(count), caption \(caption)"
            #expect(CGRect(x: 0, y: 0, width: layout.size, height: layout.size).contains(caption), "\(tag): clipped")
            for (i, p) in layout.points.enumerated() {
                let nearest = CGPoint(x: min(max(p.x, caption.minX), caption.maxX), y: min(max(p.y, caption.minY), caption.maxY))
                #expect(hypot(p.x - nearest.x, p.y - nearest.y) >= Self.r, "\(tag): covers chip \(i)")
            }
        }
    }

    /// Invariant: outward(i) is a unit vector pointing from the orb to chip i.
    @Test func outwardIsAUnitVectorAwayFromTheOrb() {
        for (corner, count) in Self.cases() {
            let layout = FanLayout(count: count, corner: corner)
            for i in layout.points.indices {
                let v = layout.outward(i)
                let p = layout.points[i]
                let d = CGVector(dx: p.x - layout.anchor.x, dy: p.y - layout.anchor.y)
                let tag = "\(corner) count \(count) chip \(i): \(v)"
                #expect(abs(hypot(v.dx, v.dy) - 1) < 1e-9, "\(tag) is not unit length")
                let length = hypot(d.dx, d.dy)
                #expect(abs(v.dx - d.dx / length) < 1e-9 && abs(v.dy - d.dy / length) < 1e-9, "\(tag) does not point at the chip")
            }
        }
    }

    /// Invariant: hit testing at a chip's centre finds that chip, and the orb is never a chip.
    @Test func hitTestFindsEachChip() {
        for (corner, count) in Self.cases() {
            let layout = FanLayout(count: count, corner: corner)
            #expect(layout.chip(at: layout.anchor) == nil, "\(corner) count \(count): orb hit a chip")
            for (i, p) in layout.points.enumerated() {
                #expect(layout.chip(at: p) == i, "\(corner) count \(count): centre of chip \(i)")
            }
        }
    }

    /// Invariant: along a ring, chips appear one after another.
    @Test func revealDelayRisesAlongEachRing() {
        for (corner, count) in Self.cases() {
            let slots = FanLayout(count: count, corner: corner).slots
            for (a, b) in zip(slots, slots.dropFirst()) where a.ring == b.ring {
                #expect(Theme.revealDelay(ring: b.ring, position: b.position) > Theme.revealDelay(ring: a.ring, position: a.position),
                        "\(corner) count \(count): \(a) → \(b)")
            }
            #expect(slots.first.map { Theme.revealDelay(ring: $0.ring, position: $0.position) } ?? 0 >= 0)
        }
    }

    /// Invariant: chips appear in index order, inner ring before outer ring, so
    /// revealDelay never goes down from one chip to the next.
    @Test
    func revealDelayIsMonotonicInIndexOrder() {
        for (corner, count) in Self.cases() {
            let slots = FanLayout(count: count, corner: corner).slots
            for (i, (a, b)) in zip(slots, slots.dropFirst()).enumerated() {
                #expect(Theme.revealDelay(ring: b.ring, position: b.position) >= Theme.revealDelay(ring: a.ring, position: a.position),
                        "\(corner) count \(count): chip \(i) \(a) → chip \(i + 1) \(b)")
            }
        }
    }
}
