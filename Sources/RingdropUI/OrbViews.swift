import RingdropCore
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

    var body: some View {
        let layout = model.layout
        ZStack(alignment: .topLeading) {
            if model.phase == .choosing {
                Backdrop(radius: layout.backdropRadius, revealed: model.revealed)
                    .position(layout.anchor)
                ForEach(Array(model.actions.enumerated()), id: \.element.id) { index, action in
                    ChipView(action: action, highlighted: model.hovered == index)
                        .scaleEffect(model.revealed ? (model.hovered == index ? 1.14 : 1) : 0.3)
                        .opacity(model.revealed ? 1 : 0)
                        .position(model.revealed ? layout.points[index] : layout.anchor)
                        .animation(.spring(response: 0.34, dampingFraction: 0.74).delay(Double(index) * 0.012), value: model.revealed)
                }
            }
            if let caption {
                CaptionView(caption: caption)
                    .frame(width: FanLayout.captionWidth)
                    .position(layout.captionPoint)
                    .transition(.opacity.combined(with: .scale(scale: 0.95)))
            }
            OrbView(model: model, store: store)
                .position(layout.anchor)
                .onTapGesture(perform: onClick)
                .onHover { inside in withAnimation(.easeOut(duration: 0.15)) { model.mouseInside = inside } }
        }
        .frame(width: layout.size, height: layout.size, alignment: .topLeading)
        .animation(.easeOut(duration: 0.15), value: model.hovered)
    }

    private var caption: CaptionView.Caption? {
        switch model.phase {
        case .choosing:
            if model.actions.isEmpty { return .init(title: "Nothing to do with these yet", detail: model.dragSummary, tone: .muted) }
            if let index = model.hovered, model.actions.indices.contains(index) {
                return .init(title: model.actions[index].detail, detail: model.dragSummary, tone: .normal)
            }
            return .init(title: model.overOrb ? "Drag onto a choice" : "Release here to cancel", detail: model.dragSummary, tone: .muted)
        case .working(let batch):
            let summary = store.summary(of: batch)
            let detail = summary.total > 1 ? "\(summary.finished) of \(summary.total) done" : "\(Int(summary.progress * 100))%"
            return .init(title: "Working…", detail: detail, tone: .muted)
        case .finished(let batch):
            return Self.resultCaption(store.summary(of: batch))
        case .idle, .armed:
            return nil
        }
    }

    static func resultCaption(_ s: JobStore.BatchSummary) -> CaptionView.Caption {
        if s.failed > 0 {
            let title = s.failed == s.total ? "Failed" : "\(s.failed) of \(s.total) failed"
            return .init(title: title, detail: s.message ?? "", tone: .error)
        }
        if s.outputs.isEmpty {
            return .init(title: s.message ?? "Nothing to do", detail: "", tone: .muted)
        }
        let files = s.outputs.count == 1 ? s.outputs[0].lastPathComponent : "\(s.outputs.count) files"
        var detail = "\(ByteFormat.string(s.inputBytes)) → \(ByteFormat.string(s.outputBytes))"
        if s.savedBytes > 0, s.inputBytes > 0 {
            detail += "  −\(Int((Double(s.savedBytes) / Double(s.inputBytes) * 100).rounded()))%"
        }
        return .init(title: "Saved \(files)", detail: detail + " · click to show", tone: .success)
    }
}

/// The frosted quarter disc behind the chips. It also gives the transparent
/// window a surface, so drags between chips stay inside the window.
private struct Backdrop: View {
    let radius: CGFloat
    let revealed: Bool
    @Environment(\.solidSurfaces) private var solid

    var body: some View {
        Circle()
            .fill(solid ? AnyShapeStyle(Color(white: 0.13).opacity(0.94)) : AnyShapeStyle(.ultraThinMaterial))
            .overlay(Circle().fill(Color.black.opacity(0.18)))
            .overlay(Circle().strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
            .frame(width: radius * 2, height: radius * 2)
            .scaleEffect(revealed ? 1 : 0.2)
            .opacity(revealed ? 1 : 0)
            .animation(.spring(response: 0.3, dampingFraction: 0.85), value: revealed)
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
            Text(action.title)
                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .foregroundStyle(highlighted ? Color.white : Color.primary)
        .padding(.horizontal, 4)
        .frame(width: FanLayout.chipDiameter, height: FanLayout.chipDiameter)
        .background {
            Circle()
                .fill(highlighted ? AnyShapeStyle(Color.accentColor) : (solid ? AnyShapeStyle(Color(white: 0.2)) : AnyShapeStyle(.regularMaterial)))
                .shadow(color: .black.opacity(highlighted ? 0.35 : 0.18), radius: highlighted ? 10 : 5, y: 2)
        }
        .overlay(Circle().strokeBorder(Color.white.opacity(highlighted ? 0 : 0.12), lineWidth: 1))
        .overlay(alignment: .topTrailing) { GroupDot(group: action.group).offset(x: -6, y: 6) }
    }
}

/// A tiny colored dot that tells convert / shrink / edit / extract apart at a glance.
private struct GroupDot: View {
    let group: Action.Group

    var body: some View {
        Circle().fill(color).frame(width: 6, height: 6)
    }

    private var color: Color {
        switch group {
        case .convert: .blue
        case .shrink: .green
        case .edit: .orange
        case .extract: .purple
        case .combine: .teal
        }
    }
}

struct CaptionView: View {
    struct Caption: Equatable {
        enum Tone { case normal, muted, success, error }
        let title: String
        let detail: String
        let tone: Tone
    }

    let caption: Caption
    @Environment(\.solidSurfaces) private var solid

    var body: some View {
        VStack(spacing: 2) {
            Text(caption.title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(titleColor)
                .multilineTextAlignment(.center)
                .lineLimit(2)
            if !caption.detail.isEmpty {
                Text(caption.detail)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .surface(.regularMaterial, solid: Color(white: 0.19), in: RoundedRectangle(cornerRadius: 11, style: .continuous), useSolid: solid)
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.white.opacity(0.1)))
        .shadow(color: .black.opacity(0.2), radius: 8, y: 2)
    }

    private var titleColor: Color {
        switch caption.tone {
        case .normal: .primary
        case .muted: .secondary
        case .success: .primary
        case .error: .red
        }
    }
}

struct OrbView: View {
    let model: OrbModel
    let store: JobStore
    @Environment(\.solidSurfaces) private var solid

    var body: some View {
        ZStack {
            Circle()
                .fill(solid ? AnyShapeStyle(Color(white: 0.2)) : AnyShapeStyle(.regularMaterial))
                .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
            Circle()
                .strokeBorder(ringColor.opacity(ringOpacity), lineWidth: model.phase == .armed ? 2.5 : 1)
            if let progress {
                Circle()
                    .trim(from: 0, to: max(0.02, progress))
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(3)
                    .animation(.easeOut(duration: 0.25), value: progress)
            }
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(symbolColor)
                .contentTransition(.symbolEffect(.replace))
        }
        .frame(width: FanLayout.orbDiameter, height: FanLayout.orbDiameter)
        .scaleEffect(scale)
        .opacity(model.phase == .idle && !model.mouseInside ? 0.72 : 1)
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: model.phase)
        .help("Ringdrop: drop files here")
    }

    private var progress: Double? {
        if case .working(let batch) = model.phase { return store.summary(of: batch).progress }
        return nil
    }

    private var finishedSummary: JobStore.BatchSummary? {
        if case .finished(let batch) = model.phase { return store.summary(of: batch) }
        return nil
    }

    private var symbol: String {
        switch model.phase {
        case .idle: "tray.and.arrow.down"
        case .armed: "plus"
        case .choosing: model.overOrb ? "xmark" : "circle.dotted"
        case .working: "hourglass"
        case .finished: (finishedSummary?.failed ?? 0) > 0 ? "exclamationmark" : "checkmark"
        }
    }

    private var symbolColor: Color {
        switch model.phase {
        case .armed: .accentColor
        case .finished: (finishedSummary?.failed ?? 0) > 0 ? .orange : .green
        default: .secondary
        }
    }

    private var ringColor: Color { model.phase == .armed ? .accentColor : .white }
    private var ringOpacity: Double { model.phase == .armed ? 0.9 : 0.15 }

    private var scale: CGFloat {
        switch model.phase {
        case .armed: 1.22
        case .choosing: 0.9
        default: model.mouseInside ? 1.06 : 1
        }
    }
}
