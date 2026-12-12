// What the circle, the fan of options and the caption look like, and how they move.

import DropCore
import SwiftUI

/// When true, views draw solid fills instead of live materials. Materials need a
/// real window behind them, so off-screen snapshots (tests, docs) turn this on.
private struct SolidSurfacesKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    public var solidSurfaces: Bool {
        get { self[SolidSurfacesKey.self] }
        set { self[SolidSurfacesKey.self] = newValue }
    }
}

extension View {
    /// A material in a live window, a matching solid color in snapshots.
    func surface<S: Shape>(_ material: Material, solid: Color, in shape: S, useSolid: Bool) -> some View {
        background {
            if useSolid { shape.fill(solid) } else { shape.fill(material) }
        }
    }
}

struct OrbRootView: View {
    let model: OrbModel
    let store: JobStore
    let onClick: () -> Void
    var onPick: (Int) -> Void = { _ in }
    /// Dragging the orb itself moves it; `true` when the drag ends.
    var onMove: (Bool) -> Void = { _ in }
    /// Right-click menu on the orb: move it, hide it, open the menu, quit.
    var orbMenu: OrbMenu = .init()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let layout = model.layout
        ZStack(alignment: .topLeading) {
            if model.phase == .armed {
                LandingZone(reduceMotion: reduceMotion)
                    .position(layout.anchor)
                    .transition(.opacity)
            }
            if model.phase == .choosing {
                Backdrop(radius: layout.backdropRadius, revealed: model.revealed, reduceMotion: reduceMotion)
                    .position(layout.anchor)
                ForEach(Array(model.actions.enumerated()), id: \.element.id) { index, action in
                    chip(action, index: index, layout: layout)
                }
            }
            if let caption {
                CaptionView(caption: caption)
                    .frame(width: FanLayout.captionWidth)
                    .position(layout.captionPoint)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: layout.corner.isTop ? -6 : 6)))
                    .id(caption.tone)
            }
            OrbView(model: model, store: store)
                .position(layout.anchor)
                .onTapGesture(perform: onClick)
                .highPriorityGesture(
                    DragGesture(minimumDistance: 4)
                        .onChanged { _ in onMove(false) }
                        .onEnded { _ in onMove(true) }
                )
                .onHover { inside in withAnimation(Theme.fade) { model.mouseInside = inside } }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Drop")
                .accessibilityValue(caption.map { [$0.title, $0.detail].filter { !$0.isEmpty }.joined(separator: ", ") } ?? "Drop files here")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction(.default, onClick)
                .contextMenu { orbMenu.items }
        }
        .frame(width: layout.size, height: layout.size, alignment: .topLeading)
        .animation(Theme.fade, value: caption)
        // Always solid in the orb window. Materials are AppKit views, and
        // animating their scale while the window resizes crashed AppKit with a
        // non-finite transform. Solid fills are also cheaper to draw.
        .environment(\.solidSurfaces, true)
    }

    /// One chip: it springs out of the orb along its ray, ring by ring, and
    /// lifts a few points away from the orb while hovered.
    @ViewBuilder
    private func chip(_ action: Action, index: Int, layout: FanLayout) -> some View {
        let revealed = model.revealed
        let hovered = model.hovered == index
        let slot = layout.slots.indices.contains(index) ? layout.slots[index] : .init(ring: 0, position: index)
        let target = layout.points[index]
        let lift = layout.outward(index)
        let liftDistance: CGFloat = hovered && !reduceMotion ? 5 : 0
        let start = reduceMotion ? target : layout.anchor

        ChipView(action: action, highlighted: hovered)
            .contentShape(Circle())
            .onHover { inside in
                guard model.picking else { return }
                if inside { model.hovered = index } else if model.hovered == index { model.hovered = nil }
            }
            .onTapGesture { onPick(index) }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default) { onPick(index) }
            .scaleEffect(revealed ? (hovered ? 1.12 : 1) : (reduceMotion ? 1 : 0.35))
            .opacity(revealed ? 1 : 0)
            .position(revealed ? target : start)
            .offset(x: lift.dx * liftDistance, y: lift.dy * liftDistance)
            .animation(reduceMotion ? Theme.fade : Theme.hover, value: hovered)
            .animation(revealed
                       ? (reduceMotion ? Theme.fade : Theme.reveal.delay(Theme.revealDelay(ring: slot.ring, position: slot.position)))
                       : Theme.fold,
                       value: revealed)
            .zIndex(hovered ? 1 : 0)
    }

    private var caption: CaptionView.Caption? {
        switch model.phase {
        case .choosing:
            if model.actions.isEmpty {
                return model.needsFFmpeg
                    ? .init(title: "Video and sound need a free helper", detail: model.dragSummary, tone: .muted,
                            hint: "Click the menu bar icon to see how")
                    : .init(title: "Drop can't change this kind of file yet", detail: model.dragSummary, tone: .muted)
            }
            if let index = model.hovered, model.actions.indices.contains(index) {
                return .init(title: model.actions[index].detail, detail: model.dragSummary, tone: .normal,
                             hint: model.picking ? "Click to do it" : "Let go to do it")
            }
            if model.picking {
                return .init(title: "Click what you want", detail: model.dragSummary, tone: .normal,
                             hint: "Click anywhere else to cancel")
            }
            return .init(title: "Move onto a choice and let go", detail: model.dragSummary, tone: .normal,
                         hint: "Or let go here and click one")
        case .working(let batch):
            let summary = store.summary(of: batch)
            let detail = summary.total > 1 ? "\(summary.finished) of \(summary.total) done" : "\(Int(summary.progress * 100))%"
            return .init(title: "Working on it…", detail: detail, tone: .muted)
        case .finished(let batch):
            return Self.resultCaption(store.summary(of: batch))
        case .armed:
            return .init(title: "Drop here", detail: "Then pick what you want", tone: .normal)
        case .idle:
            return nil
        }
    }

    static func resultCaption(_ s: JobStore.BatchSummary) -> CaptionView.Caption {
        if s.failed > 0 {
            let title = s.failed == s.total ? "That didn't work" : "\(s.failed) of \(s.total) didn't work"
            return .init(title: title, detail: s.message ?? "", tone: .error,
                         hint: s.outputs.isEmpty ? "Click the circle for details" : "Click the circle to see what was saved")
        }
        if s.outputs.isEmpty {
            return .init(title: s.message ?? "Your file is already as good as it gets", detail: "Nothing was changed", tone: .muted)
        }
        let files = s.outputs.count == 1 ? s.outputs[0].lastPathComponent : "\(s.outputs.count) files"
        var detail = "\(ByteFormat.string(s.inputBytes)) → \(ByteFormat.string(s.outputBytes))"
        if s.savedBytes > 0, s.inputBytes > 0 {
            detail += ", \(Int((Double(s.savedBytes) / Double(s.inputBytes) * 100).rounded()))% smaller"
        }
        return .init(title: "Saved \(files)", detail: detail, tone: .success, hint: "Click the circle to see it")
    }
}

/// The glowing area that appears around the orb while a file is being dragged
/// anywhere, so the target is big and obvious.
private struct LandingZone: View {
    let reduceMotion: Bool
    @State private var breathe = false

    var body: some View {
        let diameter = FanLayout.landingRadius * 2
        Circle()
            .fill(RadialGradient(colors: [Theme.accent.opacity(0.32), Theme.accent.opacity(0.12), Theme.accent.opacity(0.04)],
                                 center: .center, startRadius: 20, endRadius: FanLayout.landingRadius))
            .overlay(Circle().strokeBorder(Theme.accent.opacity(0.55), style: StrokeStyle(lineWidth: 2, dash: [7, 6])))
            .frame(width: diameter, height: diameter)
            .scaleEffect(breathe ? 1.03 : 0.97)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { breathe = true }
            }
    }
}

/// The frosted disc behind the chips. It also gives the transparent window a
/// surface, so drags between chips stay inside the window.
private struct Backdrop: View {
    let radius: CGFloat
    let revealed: Bool
    let reduceMotion: Bool
    @Environment(\.solidSurfaces) private var solid

    var body: some View {
        Circle()
            .fill(solid ? AnyShapeStyle(Theme.backdrop.opacity(0.94)) : AnyShapeStyle(.ultraThinMaterial))
            .overlay(Circle().fill(Theme.backdrop.opacity(solid ? 0 : 0.35)))
            // Light from the top left: a faint sheen on the rim nearest it.
            .overlay(Circle().strokeBorder(
                LinearGradient(colors: [.white.opacity(0.14), .white.opacity(0.03)], startPoint: .topLeading, endPoint: .bottomTrailing),
                lineWidth: 1))
            .frame(width: radius * 2, height: radius * 2)
            .scaleEffect(revealed || reduceMotion ? 1 : 0.25)
            .opacity(revealed ? 1 : 0)
            .animation(revealed ? (reduceMotion ? Theme.fade : .spring(duration: 0.36, bounce: 0.12)) : Theme.fold, value: revealed)
    }
}

private struct ChipView: View {
    let action: Action
    let highlighted: Bool
    @Environment(\.solidSurfaces) private var solid

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: action.symbol)
                .font(.system(size: 17, weight: .medium))
                .symbolRenderingMode(.hierarchical)
            Text(action.title)
                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .foregroundStyle(highlighted ? Color.white : Theme.ink)
        .padding(.horizontal, 4)
        .frame(width: FanLayout.chipDiameter, height: FanLayout.chipDiameter)
        .background {
            ZStack {
                Circle().fill(solid ? AnyShapeStyle(Theme.chip) : AnyShapeStyle(.regularMaterial))
                Circle()
                    .fill(LinearGradient(colors: [Theme.accentLift, Theme.accentFill], startPoint: .top, endPoint: .bottom))
                    .opacity(highlighted ? 1 : 0)
            }
            .shadow(color: (highlighted ? Theme.accent : .black).opacity(highlighted ? 0.45 : 0.22),
                    radius: highlighted ? 12 : 4, y: highlighted ? 4 : 2)
        }
        .overlay(Circle().strokeBorder(highlighted ? Color.white.opacity(0.25) : Theme.chipEdge, lineWidth: 1))
        .overlay(alignment: .topTrailing) {
            GroupDot(group: action.group, onAccent: highlighted).offset(x: -7, y: 7)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(action.title.replacingOccurrences(of: "≤", with: "Under "))
        .accessibilityHint(action.detail)
    }
}

/// A small dot that tells convert, shrink, edit, extract and combine apart.
private struct GroupDot: View {
    let group: Action.Group
    let onAccent: Bool

    var body: some View {
        Circle()
            .fill(Theme.color(for: group))
            .frame(width: 7, height: 7)
            .overlay(Circle().strokeBorder(Color.white.opacity(onAccent ? 0.9 : 0), lineWidth: 1.2))
    }
}

struct CaptionView: View {
    struct Caption: Equatable {
        enum Tone { case normal, muted, success, error }
        let title: String
        let detail: String
        let tone: Tone
        /// What to do next, in a few words.
        var hint: String? = nil
    }

    let caption: Caption
    @Environment(\.solidSurfaces) private var solid

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 5) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(titleColor)
                }
                Text(caption.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(caption.tone == .muted ? Theme.inkSoft : Theme.ink)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
            if !caption.detail.isEmpty {
                Text(caption.detail)
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(Theme.inkSoft)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .contentTransition(.numericText())
            }
            if let hint = caption.hint {
                Text(hint)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(caption.tone == .error ? Theme.failure : Theme.accent)
                    .padding(.top, 2)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .surface(.regularMaterial, solid: Theme.chip, in: RoundedRectangle(cornerRadius: 11, style: .continuous), useSolid: solid)
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Theme.chipEdge))
        .shadow(color: .black.opacity(0.22), radius: 10, y: 3)
    }

    private var symbol: String? {
        switch caption.tone {
        case .success: "checkmark.circle.fill"
        case .error: "exclamationmark.triangle.fill"
        default: nil
        }
    }

    private var titleColor: Color {
        switch caption.tone {
        case .success: Theme.success
        case .error: Theme.failure
        default: Theme.ink
        }
    }
}

struct OrbView: View {
    let model: OrbModel
    let store: JobStore
    @Environment(\.solidSurfaces) private var solid
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            // One expanding ring when a batch finishes.
            Circle()
                .strokeBorder(finishColor, lineWidth: 2)
                .scaleEffect(ripple.scale)
                .opacity(ripple.opacity)
            Circle()
                .fill(solid ? AnyShapeStyle(Theme.chip) : AnyShapeStyle(.regularMaterial))
                .shadow(color: .black.opacity(0.28), radius: 7, y: 2)
            Circle()
                .strokeBorder(ringStyle, lineWidth: model.phase == .armed ? 2.5 : 1)
                .animation(Theme.fade, value: model.phase)
            if let progress {
                Circle()
                    .trim(from: 0, to: max(0.03, progress))
                    .stroke(AngularGradient(colors: [Theme.accent, Theme.accentLift, Theme.accent], center: .center),
                            style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(3)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: progress)
            }
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(symbolColor)
                .contentTransition(.symbolEffect(.replace.downUp))
                .symbolEffect(.bounce, value: reduceMotion ? nil : finishedBatch)
        }
        .frame(width: FanLayout.orbDiameter, height: FanLayout.orbDiameter)
        .scaleEffect(scale)
        .onChange(of: finishedBatch) { _, batch in
            guard batch != nil, !reduceMotion else { return }
            var start = Transaction(); start.disablesAnimations = true
            withTransaction(start) { ripple = Ripple(scale: 1, opacity: 0.7) }
            withAnimation(.smooth(duration: 0.7)) { ripple = Ripple(scale: 2.1, opacity: 0) }
        }
        .keyframeAnimator(initialValue: 0.0, trigger: failedBatch) { orb, shake in
            orb.offset(x: shake)
        } keyframes: { _ in
            let amount = failedBatch != nil && !reduceMotion ? 1.0 : 0
            KeyframeTrack {
                SpringKeyframe(-5 * amount, duration: 0.07)
                SpringKeyframe(4 * amount, duration: 0.07)
                SpringKeyframe(-3 * amount, duration: 0.07)
                SpringKeyframe(2 * amount, duration: 0.07)
                SpringKeyframe(0, duration: 0.07)
            }
        }
        .opacity(model.phase == .idle && !model.mouseInside ? 0.74 : 1)
        .animation(reduceMotion ? Theme.fade : .spring(duration: 0.32, bounce: 0.4), value: model.phase)
        .animation(Theme.fade, value: model.mouseInside)
        .help(finishedBatch == nil
              ? "Drop files here. Drag the circle to move it; right-click for more."
              : "Click to show the results in Finder")
    }

    private struct Ripple { var scale = 1.0; var opacity = 0.0 }
    /// Plain state, not a keyframe track: a zero-length keyframe in front of a
    /// spring gave the spring an infinite start velocity, and AppKit aborted
    /// on the resulting non-finite transform.
    @State private var ripple = Ripple()

    private var progress: Double? {
        if case .working(let batch) = model.phase { return store.summary(of: batch).progress }
        return nil
    }

    private var finishedSummary: JobStore.BatchSummary? {
        if case .finished(let batch) = model.phase { return store.summary(of: batch) }
        return nil
    }

    private var finishedBatch: UUID? {
        if case .finished(let batch) = model.phase { return batch }
        return nil
    }

    private var failedBatch: UUID? {
        (finishedSummary?.failed ?? 0) > 0 ? finishedBatch : nil
    }

    private var finishColor: Color { failedBatch != nil ? Theme.failure : Theme.success }

    private var symbol: String {
        switch model.phase {
        case .idle: "tray.and.arrow.down"
        case .armed: "arrow.down"
        case .choosing: model.picking ? "xmark" : "arrow.down"
        case .working: "hourglass"
        case .finished: failedBatch != nil ? "exclamationmark" : "checkmark"
        }
    }

    private var symbolColor: Color {
        switch model.phase {
        case .armed: Theme.accent
        case .finished: finishColor
        default: Theme.inkSoft
        }
    }

    private var ringStyle: AnyShapeStyle {
        model.phase == .armed ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.chipEdge)
    }

    private var scale: CGFloat {
        switch model.phase {
        case .armed: 1.22
        case .choosing: 0.9
        default: model.mouseInside ? 1.06 : 1
        }
    }
}


/// What right-clicking the orb offers. Built by the controller.
@MainActor
struct OrbMenu {
    var corner: ScreenCorner = .bottomRight
    var move: @MainActor (ScreenCorner) -> Void = { _ in }
    var hide: @MainActor () -> Void = {}
    var openMenu: @MainActor () -> Void = {}
    var help: @MainActor () -> Void = {}

    @ViewBuilder var items: some View {
        Button("Choose Files…", action: openMenu)
        Button("How to Use Drop", action: help)
        Divider()
        Menu("Move Circle To") {
            ForEach(ScreenCorner.allCases) { c in
                let move = self.move
                Button { move(c) } label: {
                    if c == corner { Label(c.title, systemImage: "checkmark") } else { Text(c.title) }
                }
            }
        }
        Button("Hide Circle", action: hide)
        Divider()
        Button("Quit Drop") { NSApp.terminate(nil) }
    }
}
