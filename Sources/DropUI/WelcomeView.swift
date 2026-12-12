// The window you see the first time Drop opens.

import SwiftUI

/// The first thing a new user sees: what Drop is, in three steps anyone can
/// follow, and a button that points at the corner target.
public struct WelcomeView: View {
    let corner: ScreenCorner
    let showMe: () -> Void
    let done: () -> Void

    public init(corner: ScreenCorner, showMe: @escaping () -> Void, done: @escaping () -> Void) {
        self.corner = corner
        self.showMe = showMe
        self.done = done
    }

    public var body: some View {
        VStack(spacing: 22) {
            VStack(spacing: 6) {
                Text("Welcome to Drop")
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                Text("Change any file into what you need. Nothing leaves your Mac.")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.inkSoft)
                    .multilineTextAlignment(.center)
            }

            HStack(alignment: .top, spacing: 14) {
                Step(number: 1, symbol: "hand.draw", title: "Drag a file",
                     text: "Drag any photo, video, PDF or document to the circle in the \(corner.title.lowercased()) corner.")
                Step(number: 2, symbol: "circle.grid.cross", title: "Pick one",
                     text: "Choices pop out. Let go on the one you want, or let go on the circle and click.")
                Step(number: 3, symbol: "checkmark.circle", title: "Done",
                     text: "The new file appears next to the old one. Your original is never changed.")
            }

            Text("In the way? Drag the circle to another corner, or hide it from the menu bar.\nNo dragging? Click the menu bar icon and choose files instead.")
                .multilineTextAlignment(.center)
                .font(.system(size: 12))
                .foregroundStyle(Theme.inkSoft)

            HStack(spacing: 12) {
                Button("Show me the circle", action: showMe)
                    .controlSize(.large)
                Button("Start using Drop", action: done)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(32)
        .frame(width: 640)
    }
}

private struct Step: View {
    let number: Int
    let symbol: String
    let title: String
    let text: String

    var body: some View {
        VStack(spacing: 10) {
            ZStack(alignment: .topTrailing) {
                Image(systemName: symbol)
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 64, height: 64)
                    .background(Circle().fill(Theme.accent.opacity(0.12)))
                    .accessibilityHidden(true)
                Text("\(number)")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Theme.accent))
                    .offset(x: 4, y: -4)
                    .accessibilityHidden(true)
            }
            Text(title).font(.system(size: 15, weight: .semibold))
            Text(text)
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.inkSoft)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.chipEdge.opacity(0.5)))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Step \(number): \(title). \(text)")
    }
}
