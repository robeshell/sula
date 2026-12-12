import Observation
import SulaKit
import SwiftUI

/// The look of the app: glass slabs floating in coloured ambient light. One light source
/// follows the pointer, so every surface catches a highlight from the same direction.
enum Skin {
    // A dark walnut room lit by warm lamps. The only cool colour is `sky`, kept for
    // "ready" so it stands apart from the amber of "needs confirming".
    static let base = Color(red: 0.070, green: 0.050, blue: 0.036)
    static let umber = Color(red: 0.42, green: 0.26, blue: 0.15)
    static let copper = Color(red: 0.89, green: 0.52, blue: 0.27)
    static let rust = Color(red: 0.72, green: 0.30, blue: 0.20)
    static let sky = Color(red: 0.50, green: 0.76, blue: 0.86)
    static let amber = Color(red: 1.0, green: 0.74, blue: 0.30)
    static let green = Color(red: 0.52, green: 0.82, blue: 0.52)
    static let red = Color(red: 0.96, green: 0.40, blue: 0.36)
    static let idle = Color(red: 0.66, green: 0.61, blue: 0.56)

    /// Secondary and tertiary text on glass. Brighter than the system's own, which gets
    /// hard to read when the glass behind it lightens.
    static let soft = Color.white.opacity(0.78)
    static let faint = Color.white.opacity(0.56)

    static let accent = LinearGradient(colors: [copper, amber], startPoint: .topLeading, endPoint: .bottomTrailing)

    static func color(for status: UnitPlan.Status, result: Executor.UnitResult? = nil) -> Color {
        if let result { return result.succeeded ? green : red }
        return switch status {
        case .pending: idle
        case .done: green
        case .ready: sky
        case .uncertain, .unmatched: amber
        case .conflict, .failed: red
        }
    }

    static func label(for status: UnitPlan.Status, result: Executor.UnitResult? = nil) -> String {
        if let result { return result.succeeded ? "已整理" : "未完成" }
        return switch status {
        case .pending: "等待"
        case .done: "已完好"
        case .ready: "可整理"
        case .uncertain: "需确认"
        case .unmatched: "未匹配"
        case .conflict: "冲突"
        case .failed: "出错"
        }
    }
}

/// Where the pointer is, in the window's "stage" coordinate space. Surfaces read it to
/// place their highlight.
@MainActor @Observable
final class PointerLight {
    var location = CGPoint(x: -2000, y: -2000)
}

/// Slow-moving coloured light behind everything. When a matched title is selected its
/// poster is blurred into the room, so the window takes on the film's colours.
struct Backdrop: View {
    var poster: URL?
    @State private var drift = false

    var body: some View {
        ZStack {
            Skin.base
            MeshGradient(
                width: 3, height: 3,
                points: [
                    [0, 0], [0.5, 0], [1, 0],
                    [0, drift ? 0.42 : 0.58], [drift ? 0.62 : 0.38, drift ? 0.40 : 0.60], [1, drift ? 0.60 : 0.40],
                    [0, 1], [0.5, 1], [1, 1],
                ],
                colors: [
                    Skin.base, Skin.umber.opacity(0.70), Skin.base,
                    Skin.umber.opacity(0.55), Skin.copper.opacity(0.42), Skin.rust.opacity(0.40),
                    Skin.base, Skin.rust.opacity(0.28), Skin.umber.opacity(0.45),
                ]
            )
            .opacity(0.62)
            .blur(radius: 50)

            if let poster {
                Color.clear
                    .overlay {
                        AsyncImage(url: poster) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Color.clear
                        }
                    }
                    .clipped()
                    .blur(radius: 90)
                    .opacity(0.55)
                    .id(poster)
                    .transition(.opacity)
            }

            // Darker toward the edges, so the content area reads as lit from the middle.
            RadialGradient(colors: [.clear, .black.opacity(0.55)], center: .center, startRadius: 200, endRadius: 900)
        }
        .animation(.easeInOut(duration: 0.8), value: poster)
        .onAppear {
            withAnimation(.easeInOut(duration: 11).repeatForever(autoreverses: true)) { drift = true }
        }
    }
}

/// A frosted slab that catches the pointer light: a soft sheen on its face and a bright
/// rim on the edge nearest the pointer.
struct LitSurface: ViewModifier {
    @Environment(PointerLight.self) private var light
    var cornerRadius: CGFloat = 18
    var tint: Color = Skin.sky
    var isSelected = false
    @State private var hovering = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                shape.fill(.ultraThinMaterial)
                shape.fill(LinearGradient(colors: [.white.opacity(0.11), .white.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                shape.fill(tint.opacity(isSelected ? 0.16 : 0))
            }
            .overlay {
                GeometryReader { proxy in
                    let frame = proxy.frame(in: .named("stage"))
                    let center = UnitPoint(
                        x: (light.location.x - frame.minX) / max(frame.width, 1),
                        y: (light.location.y - frame.minY) / max(frame.height, 1))
                    ZStack {
                        shape.fill(RadialGradient(colors: [.white.opacity(0.14), .clear], center: center, startRadius: 0, endRadius: 240))
                            .blendMode(.plusLighter)
                        shape.strokeBorder(
                            RadialGradient(colors: [.white.opacity(0.9), .white.opacity(0.10)], center: center, startRadius: 0, endRadius: 300),
                            lineWidth: 1)
                    }
                }
                .allowsHitTesting(false)
            }
            .overlay {
                if isSelected {
                    shape.strokeBorder(LinearGradient(colors: [tint, tint.opacity(0.35)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1.5)
                }
            }
            .shadow(color: isSelected ? tint.opacity(0.42) : .black.opacity(0.38), radius: isSelected ? 20 : 12, x: 0, y: 8)
            .scaleEffect(hovering ? 1.006 : 1)
            .animation(.spring(duration: 0.3), value: hovering)
            .animation(.spring(duration: 0.35), value: isSelected)
            .onHover { hovering = $0 }
    }
}

extension View {
    func litSurface(cornerRadius: CGFloat = 18, tint: Color = Skin.sky, isSelected: Bool = false) -> some View {
        modifier(LitSurface(cornerRadius: cornerRadius, tint: tint, isSelected: isSelected))
    }

    /// A shallow dark well for text fields and readouts.
    func well(cornerRadius: CGFloat = 10) -> some View {
        background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color.black.opacity(0.32).shadow(.inner(color: .black.opacity(0.6), radius: 3, x: 0, y: 2)))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(LinearGradient(colors: [.black.opacity(0.4), .white.opacity(0.18)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
        )
    }
}

/// A small lit gem: the status light of a row.
struct Jewel: View {
    var color: Color
    var pulsing = false
    var size: CGFloat = 11

    var body: some View {
        Circle()
            .fill(RadialGradient(colors: [.white, color, color.opacity(0.55)], center: UnitPoint(x: 0.34, y: 0.28), startRadius: 0, endRadius: size * 0.75))
            .frame(width: size, height: size)
            .overlay(Circle().strokeBorder(.white.opacity(0.35), lineWidth: 0.5))
            .shadow(color: color.opacity(0.95), radius: size * 0.55)
            .phaseAnimator([1.0, pulsing ? 0.35 : 1.0]) { view, phase in
                view.opacity(phase)
            } animation: { _ in
                .easeInOut(duration: 0.9)
            }
    }
}

/// A switch whose track lights up when on.
struct GlowSwitchStyle: ToggleStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let isOn = configuration.isOn
        Capsule()
            .fill(isOn ? AnyShapeStyle(Skin.accent) : AnyShapeStyle(Color.white.opacity(0.14)))
            .overlay(Capsule().strokeBorder(LinearGradient(colors: [.black.opacity(0.35), .white.opacity(0.25)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
            .frame(width: 38, height: 22)
            .shadow(color: isOn ? Skin.sky.opacity(0.7) : .clear, radius: 7)
            .overlay(alignment: isOn ? .trailing : .leading) {
                Circle()
                    .fill(LinearGradient(colors: [.white, Color(white: 0.80)], startPoint: .top, endPoint: .bottom))
                    .shadow(color: .black.opacity(0.45), radius: 2, x: 0, y: 1)
                    .padding(2.5)
            }
            .opacity(isEnabled ? 1 : 0.3)
            .animation(.spring(duration: 0.28, bounce: 0.35), value: isOn)
            .contentShape(Capsule())
            .onTapGesture { configuration.isOn.toggle() }
            .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

/// A quiet pill button for use on top of glass, where another layer of glass would be too much.
struct ChipButtonStyle: ButtonStyle {
    var tint: Color?
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(tint == nil ? Color.white : Color.black.opacity(0.85))
            .padding(.horizontal, 12)
            .frame(height: 26)
            .background(
                Capsule()
                    .fill(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(Color.white.opacity(configuration.isPressed ? 0.26 : 0.15)))
                    .overlay(Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(0.5), .white.opacity(0.05)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
                    .shadow(color: (tint ?? .clear).opacity(0.6), radius: 8)
            )
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(isEnabled ? 1 : 0.4)
            .animation(.spring(duration: 0.2), value: configuration.isPressed)
    }
}

/// The poster of a match, or a glass tile with the kind's symbol when there is none.
struct PosterTile: View {
    var url: URL?
    var kind: MediaKind
    var width: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: width * 0.16, style: .continuous)
        ZStack {
            shape.fill(LinearGradient(colors: [.white.opacity(0.16), .white.opacity(0.04)], startPoint: .top, endPoint: .bottom))
            Image(systemName: kind == .movie ? "film" : "tv")
                .font(.system(size: width * 0.36, weight: .medium))
                .foregroundStyle(.white.opacity(0.45))
            if let url {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color.clear
                }
            }
        }
        .frame(width: width, height: width * 1.5)
        .clipShape(shape)
        .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.55), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: width * 0.12, x: 0, y: width * 0.08)
    }
}

extension View {
    /// The surface of side panels and lists: system Liquid Glass, like the small pieces.
    func panel(cornerRadius: CGFloat = 22) -> some View {
        glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

/// The one control for picking among a few options: the current choice in a well, with
/// the rest in a pull-down menu.
struct Dropdown<Value: Hashable>: View {
    var options: [(value: Value, title: String)]
    @Binding var selection: Value
    var accessibilityName: String

    var body: some View {
        HStack(spacing: 6) {
            Text(options.first { $0.value == selection }?.title ?? "")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(1)
            Spacer(minLength: 0)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(Skin.soft)
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .well(cornerRadius: 8)
        .pullDown(accessibilityName) {
            ForEach(options, id: \.value) { option in
                Button {
                    selection = option.value
                } label: {
                    if option.value == selection {
                        Label(option.title, systemImage: "checkmark")
                    } else {
                        Text(option.title)
                    }
                }
            }
        }
    }
}

extension View {
    /// Makes the whole of this view open a menu. The menu's own button is laid invisibly
    /// over it, so the click target is the full shape and not just the text.
    func pullDown<Items: View>(_ name: String, @ViewBuilder items: @escaping () -> Items) -> some View {
        overlay {
            Menu(content: items) {
                Rectangle().fill(Color.white.opacity(0.001))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .accessibilityLabel(name)
        }
    }
}

/// A small tick box in the app's own colours.
struct TickStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 7) {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(configuration.isOn ? AnyShapeStyle(Skin.accent) : AnyShapeStyle(Color.black.opacity(0.32)))
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 1))
                    .overlay {
                        if configuration.isOn {
                            Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy)).foregroundStyle(.black.opacity(0.8))
                        }
                    }
                    .frame(width: 16, height: 16)
                configuration.label.font(.system(size: 12)).foregroundStyle(Skin.soft)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

extension View {
    /// System Liquid Glass for small floating pieces (pills, the slide track, the mode
    /// switch). It shifts between dark and light with what is behind it, which is fine
    /// here because these carry a word or two; large reading surfaces use `panel()`.
    func smoked<S: Shape>(in shape: S) -> some View {
        glassEffect(.regular, in: shape)
    }
}

/// The app's standard button: a smoked-glass pill, or a lit copper one when `prominent`.
struct PillButtonStyle: ButtonStyle {
    var prominent = false
    var height: CGFloat = 34
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let label = configuration.label
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(prominent ? AnyShapeStyle(Color.black.opacity(0.85)) : AnyShapeStyle(.primary))
            .padding(.horizontal, height * 0.42)
            .frame(height: height)
        return Group {
            if prominent {
                label
                    .background(Capsule().fill(Skin.accent))
                    .overlay(Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(0.55), .white.opacity(0.05)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
                    .shadow(color: Skin.copper.opacity(isEnabled ? 0.55 : 0), radius: 14, x: 0, y: 5)
            } else {
                // Text in the primary style follows the glass when it turns light or dark.
                label.glassEffect(.regular.interactive(), in: Capsule())
            }
        }
        .contentShape(Capsule())
        .brightness(configuration.isPressed ? 0.10 : 0)
        .scaleEffect(configuration.isPressed ? 0.97 : 1)
        .opacity(isEnabled ? 1 : 0.4)
        .animation(.spring(duration: 0.2), value: configuration.isPressed)
    }
}
