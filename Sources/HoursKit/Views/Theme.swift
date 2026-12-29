import SwiftUI
import AppKit

// The look of the app: the same night-blue wells, white pills and sky as the
// website, so the two read as one product.

enum Ink {
    static let navy  = Color(red: 0.047, green: 0.078, blue: 0.251)
    static let well  = Color(red: 0.035, green: 0.055, blue: 0.204).opacity(0.52)
    static let well2 = Color(red: 0.035, green: 0.055, blue: 0.204).opacity(0.66)
    static let sheet = Color(red: 0.086, green: 0.114, blue: 0.361)
    /// Secondary words. Anything dimmer fails on the lighter midday sky.
    static let soft  = Color.white.opacity(0.86)
    /// Only for marks that repeat something said elsewhere.
    static let faint = Color.white.opacity(0.62)
    static let hair  = Color.white.opacity(0.14)
    static let field = Color.white.opacity(0.09)
    static let blue  = Color(red: 0.114, green: 0.663, blue: 0.910)
    static let amber = Color(red: 0.949, green: 0.710, blue: 0.259)
    static let mint  = Color(red: 0.373, green: 0.890, blue: 0.631)
    static let coral = Color(red: 1.0, green: 0.561, blue: 0.478)
}

extension Font {
    static func avenir(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font {
        .custom("Avenir Next", fixedSize: size).weight(weight)
    }
}

extension View {
    func type(_ size: CGFloat, _ weight: Font.Weight = .medium) -> some View {
        font(.avenir(size, weight))
    }
    /// Figures keep their width, so a column lines up and a clock stays put.
    func num(_ size: CGFloat, _ weight: Font.Weight = .medium) -> some View {
        font(.avenir(size, weight).monospacedDigit())
    }
    func card(_ radius: CGFloat = 22, fill: Color = Ink.well2) -> some View {
        background(fill, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

/// Redraws its contents every second while a clock runs. Everything else in the
/// window is left alone between minutes, which is most of what kept it busy.
struct Live<Content: View>: View {
    @ObservedObject var ticker: Ticker
    @ViewBuilder var content: () -> Content
    var body: some View { content() }
}

// MARK: - Buttons

struct PillButton: ButtonStyle {
    enum Kind { case solid, line, ghost, tinted(Color) }
    var kind: Kind = .solid
    var height: CGFloat = 34

    func makeBody(configuration: Configuration) -> some View {
        Pill(kind: kind, height: height, configuration: configuration)
    }

    private struct Pill: View {
        let kind: Kind
        let height: CGFloat
        let configuration: Configuration
        @State private var over = false
        @Environment(\.isEnabled) private var enabled

        private var dark: Bool {
            switch kind { case .solid, .tinted: return true; default: return false }
        }
        private var fill: Color {
            switch kind {
            case .solid: return over ? Color(red: 0.875, green: 0.949, blue: 1) : .white
            case .tinted(let c): return c
            case .line, .ghost: return .white.opacity(over ? 0.14 : 0)
            }
        }
        private var edge: Color { if case .line = kind { return .white.opacity(0.5) }; return .clear }

        var body: some View {
            configuration.label
                .type(height > 40 ? 15 : 13, dark ? .bold : .semibold)
                .lineLimit(1)
                .foregroundStyle(dark ? Ink.navy : .white)
                .padding(.horizontal, height * 0.46)
                .frame(minHeight: height)
                .background(fill, in: Capsule())
                .overlay(RoundedRectangle(cornerRadius: height / 2 - 1, style: .circular).strokeBorder(edge, lineWidth: 1.2))
                .brightness(dark && over ? 0.03 : 0)
                .contentShape(Capsule())
                .scaleEffect(configuration.isPressed ? 0.95 : 1)
                .opacity(enabled ? 1 : 0.4)
                .animation(.easeOut(duration: 0.16), value: over)
                .animation(.spring(duration: 0.25), value: configuration.isPressed)
                .onHover { over = $0 }
        }
    }
}

struct RoundButton: ButtonStyle {
    var size: CGFloat = 34
    func makeBody(configuration: Configuration) -> some View { Face(size: size, configuration: configuration) }
    private struct Face: View {
        let size: CGFloat
        let configuration: Configuration
        @State private var over = false
        var body: some View {
            configuration.label
                .type(size * 0.38, .semibold)
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(over ? Ink.well2 : Ink.well, in: Circle())
                .contentShape(Circle())
                .scaleEffect(configuration.isPressed ? 0.92 : 1)
                .onHover { over = $0 }
        }
    }
}

extension ButtonStyle where Self == PillButton {
    static var solid: PillButton { PillButton(kind: .solid) }
    static var line: PillButton { PillButton(kind: .line) }
    static var ghost: PillButton { PillButton(kind: .ghost) }
}

/// A row of choices with a white pill on the one that is picked.
struct PillPicker<Value: Hashable>: View {
    let options: [(value: Value, label: String)]
    @Binding var selection: Value
    var height: CGFloat = 32
    @Namespace private var slot

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.value) { option in
                let on = option.value == selection
                Button { selection = option.value } label: {
                    Text(option.label)
                        .type(13, .semibold)
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundStyle(on ? Ink.navy : Ink.soft)
                        .padding(.horizontal, 15)
                        .frame(height: height)
                        .background {
                            if on { Capsule().fill(.white).matchedGeometryEffect(id: "on", in: slot) }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Ink.well, in: Capsule())
        .animation(.spring(duration: 0.3, bounce: 0.15), value: selection)
    }
}

// MARK: - Fields

/// Every text box in the app. Quiet until you reach for it.
struct WellField: TextFieldStyle {
    var marked = false
    func _body(configuration: TextField<Self._Label>) -> some View {
        Box(marked: marked) { configuration }
    }
    private struct Box<F: View>: View {
        let marked: Bool
        @ViewBuilder var field: () -> F
        @State private var over = false
        @FocusState private var focused: Bool
        var body: some View {
            field()
                .textFieldStyle(.plain)
                .focused($focused)
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(focused ? Color(red: 0.035, green: 0.055, blue: 0.204).opacity(0.8)
                                    : .white.opacity(over ? 0.15 : 0.09),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(focused ? .white : marked ? Ink.amber : .clear, lineWidth: 1.2))
                .onHover { over = $0 }
        }
    }
}

// MARK: - Sky

/// The sky for the hour it is. The middle of every one is dark enough for
/// white words. Same table as the website.
enum SkyTone {
    private static let table: [(h: Double, top: UInt32, mid: UInt32, low: UInt32, stars: Double)] = [
        (0, 0x070b2e, 0x141a56, 0x2b2f86, 1), (4.5, 0x0a1040, 0x1f2168, 0x4a3a90, 0.9),
        (6.2, 0x16226a, 0x4b3480, 0xa04a72, 0.35), (7.6, 0x14408f, 0x35559f, 0xb9685c, 0),
        (9.5, 0x0b4a9e, 0x1762ad, 0x2f86c4, 0), (13, 0x0a479f, 0x1163b4, 0x2a86c8, 0),
        (16, 0x0d4394, 0x1c5ca8, 0x3f86b8, 0), (17.8, 0x1c2f7c, 0x5c3f86, 0xb85a4c, 0.1),
        (19.3, 0x131a5a, 0x3f2c78, 0xb4537e, 0.55), (21, 0x0b1040, 0x20205f, 0x443a90, 0.95),
        (24, 0x070b2e, 0x141a56, 0x2b2f86, 1),
    ]
    struct Tone { let top, mid, low: Color; let stars: Double; let night: Bool }

    static func at(_ hour: Double) -> Tone {
        let h = min(max(hour, 0), 23.999)
        let i = table.lastIndex { $0.h <= h } ?? 0, a = table[i], b = table[min(i + 1, table.count - 1)]
        let t = b.h > a.h ? (h - a.h) / (b.h - a.h) : 0
        func mix(_ x: UInt32, _ y: UInt32) -> Color {
            func c(_ s: UInt32) -> Double {
                let p = Double((x >> s) & 255), q = Double((y >> s) & 255)
                return (p + (q - p) * t) / 255
            }
            return Color(red: c(16), green: c(8), blue: c(0))
        }
        return Tone(top: mix(a.top, b.top), mid: mix(a.mid, b.mid), low: mix(a.low, b.low),
                    stars: a.stars + (b.stars - a.stars) * t, night: h < 6.4 || h > 18.2)
    }

    /// 1 by night, 0 by day, and the way between at dawn and dusk.
    static func night(_ hour: Double) -> Double { 1 - max(0, min(1, min(hour - 5.6, 19 - hour) / 1.6)) }

    static func hour(_ date: Date) -> Double {
        date.timeIntervalSince(Calendar.current.startOfDay(for: date)) / 3600
    }
}

/// Drawn once and then left alone until the hour has moved on.
struct Sky: View {
    var fixedHour: Double?
    var body: some View {
        TimelineView(.periodic(from: .now, by: 600)) { tick in
            SceneView(state: SceneState(sky: true, hour: fixedHour ?? SkyTone.hour(tick.date)))
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}
