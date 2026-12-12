// Colours and animation timings, all in one place.

import AppKit
import DropCore
import SwiftUI

/// Drop's colours and motion, in one place. Graphite surfaces with a cool
/// cast, one blue accent, and a colour per action group that stays readable
/// as a 7 pt dot in both appearances.
enum Theme {
    // MARK: Colour

    static let accent = Color(light: 0x1F6FEB, dark: 0x4C8DFF)
    /// Fill behind white text (highlighted chips, buttons): 4.5:1 or better in both appearances.
    static let accentFill = Color(light: 0x1A5FD0, dark: 0x2F6FE0)
    /// The top of the accent gradient, for highlighted chips and the progress ring.
    static let accentLift = Color(light: 0x3F7FE8, dark: 0x4C8DFF)
    static let success = Color(light: 0x137A49, dark: 0x3DD68C)
    static let failure = Color(light: 0xC23A24, dark: 0xFF6A55)

    /// Solid fills, used in snapshots and under the materials in live windows.
    static let backdrop = Color(light: 0xF2F3F6, dark: 0x111317)
    static let chip = Color(light: 0xFFFFFF, dark: 0x22252C)
    static let chipEdge = Color(light: 0x000000, dark: 0xFFFFFF).opacity(0.09)
    static let ink = Color(light: 0x16181D, dark: 0xEEF0F4)
    static let inkSoft = Color(light: 0x5D636F, dark: 0xA0A7B4)

    static func color(for group: Action.Group) -> Color {
        switch group {
        case .convert: Color(light: 0x1F6FEB, dark: 0x5B9BFF)
        case .shrink: Color(light: 0x14A06A, dark: 0x3DD68C)
        case .edit: Color(light: 0xE07B12, dark: 0xFFA54D)
        case .extract: Color(light: 0xC2409F, dark: 0xEC76D3)
        case .combine: Color(light: 0x0E9C97, dark: 0x34CFC8)
        }
    }

    // MARK: Motion

    /// Chips leaving the orb: quick, with a little overshoot.
    static let reveal = Animation.spring(duration: 0.42, bounce: 0.3)
    /// Chips folding back: faster than they came, no bounce.
    static let fold = Animation.spring(duration: 0.22, bounce: 0)
    /// Hover lift: snappy and slightly springy.
    static let hover = Animation.spring(duration: 0.2, bounce: 0.35)
    static let fade = Animation.easeOut(duration: 0.16)

    /// Stagger for a chip: one beat per ring and a small step along it. The
    /// step is small enough that a ring is fully out before the next begins.
    static func revealDelay(ring: Int, position: Int) -> Double {
        Double(ring) * 0.06 + Double(position) * 0.009
    }
}

extension Color {
    /// A colour that follows the window's appearance.
    init(light: UInt32, dark: UInt32) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .vibrantDark, .accessibilityHighContrastDarkAqua]) != nil
            return NSColor(hex: isDark ? dark : light)
        })
    }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255,
                  alpha: 1)
    }
}
