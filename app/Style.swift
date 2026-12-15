import SwiftUI
import AppKit

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255,
                  blue: Double(hex & 0xff) / 255, opacity: alpha)
    }
}

enum Site {
    static let bg = Color(hex: 0x000000)       // pure black ground (the site itself keeps #171411)
    static let sf = Color(hex: 0x1e1a16)       // --sf  surfaces: the bar, cards, dialogs
    static let rs = Color(hex: 0x28221c)       // --rs  raised: button hover
    static let hi = Color(hex: 0x332b23)       // --hi  the chosen segment
    static let ln = Color(hex: 0x3b3229)       // --ln  every hairline and border
    static let lnHover = Color(hex: 0x55483a)  // button:hover border
    static let ink = Color(hex: 0xf3ecdf)      // --ink text
    static let mu = Color(hex: 0xa5998a)       // --mu  muted text, labels
    static let ac = Color(hex: 0xe9853b)       // --ac  the orange accent
    static let ac2 = Color(hex: 0xffb56b)      // --ac2 light orange: links, section labels, "running"
    static let er = Color(hex: 0xff6f5b)       // --er
    static let ok = Color(hex: 0x8fd19e)       // --ok
    static let blue = Color(hex: 0x7cc4ff)     // the site's blue accent
    static let violet = Color(hex: 0xc8a2ff)   // the site's violet accent
    static let onAccent = Color(hex: 0x1a0f05) // text on an orange button
    static let nsBg = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)

    static func sans(_ s: CGFloat, _ w: Font.Weight = .regular) -> Font { .system(size: s, weight: w) }
    static func mono(_ s: CGFloat, _ w: Font.Weight = .regular) -> Font { .system(size: s, weight: w, design: .monospaced) }

    static func modelColor(_ m: String) -> Color {
        switch m {
        case "Opus": return ac
        case "Sonnet": return blue
        case "Haiku": return ok
        case "Fable": return violet
        default: return mu
        }
    }
    static func chart(_ m: Model) -> Color {
        switch m {
        case .sonnet: return Color(hex: 0x3f8fd9)
        case .opus: return Color(hex: 0xd97326)
        case .fable: return Color(hex: 0xb45fc4)
        case .haiku: return Color(hex: 0x3fa35c)
        case .other: return Color(hex: 0x8a7f72)
        }
    }
    static func statusColor(_ s: WStatus) -> Color {
        switch s {
        case .running: return ac2
        case .finished: return ok
        case .stopped: return mu
        }
    }
}

struct Pill: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text.uppercased())
            .font(Site.mono(10, .semibold)).tracking(1)
            .foregroundStyle(color)
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(Capsule().fill(color.opacity(0x22 / 255.0)))
            .fixedSize()
    }
}

struct RingMark: View {
    var size: CGFloat = 22
    var body: some View {
        let ray = size * 0.7071
        ZStack {
            Circle().fill(Site.ac).frame(width: ray * 0.56, height: ray * 0.56)
            Circle().stroke(Site.ac, lineWidth: ray * 0.10).frame(width: ray * 1.18, height: ray * 1.18)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct SiteButtonStyle: ButtonStyle {
    var primary = false
    func makeBody(configuration: ButtonStyleConfiguration) -> some View { SiteButtonBody(configuration: configuration, primary: primary) }
}

struct SiteButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let primary: Bool
    @Environment(\.isEnabled) private var enabled
    @State private var hot = false
    var body: some View {
        let on = hot && enabled
        configuration.label
            .font(Site.sans(13, primary ? .semibold : .medium))
            .foregroundStyle(primary ? Site.onAccent : (enabled ? Site.ink : Site.mu))
            .padding(.horizontal, 11).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 9).fill(primary ? (on ? Site.ac2 : Site.ac) : (on ? Site.rs : Color.clear)))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(primary ? (on ? Site.ac2 : Site.ac) : (on ? Color.white.opacity(0.55) : Site.ln), lineWidth: 1))
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.12), value: on)
            .onHover { inside in
                hot = inside
                if enabled { if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() } }
            }
    }
}

struct SegButtonStyle: ButtonStyle {
    let on: Bool
    func makeBody(configuration: ButtonStyleConfiguration) -> some View { SegBody(configuration: configuration, on: on) }
}

struct SegBody: View {
    let configuration: ButtonStyleConfiguration
    let on: Bool
    @State private var hot = false
    var body: some View {
        configuration.label
            .font(Site.sans(13, .medium))
            .foregroundStyle(on || hot ? Site.ink : Site.mu)
            .padding(.horizontal, 11).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7).fill(on ? Site.hi : (hot ? Site.rs : Color.clear)))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(hot && !on ? Color.white.opacity(0.55) : Color.clear, lineWidth: 1))
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.12), value: hot)
            .onHover { inside in hot = inside; if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() } }
    }
}

struct SectionLabel: View {
    let text: String
    var color: Color = Site.ac2
    var body: some View {
        Text(text.uppercased()).font(Site.mono(11, .semibold)).tracking(1.3).foregroundStyle(color)
    }
}

extension View {
    func axButton(_ label: String, id: String, value: String? = nil, _ action: @escaping () -> Void) -> some View {
        accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityIdentifier(id)
            .accessibilityValue(value ?? "")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, action)
    }
}
