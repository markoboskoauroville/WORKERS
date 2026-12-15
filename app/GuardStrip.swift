import SwiftUI

enum GuardStyle {
    static let green = Color(hex: 0x33D17A), yellow = Color(hex: 0xF2C94C), orange = Color(hex: 0xE9853B), red = Color(hex: 0xFF4D3D)
    static func color(_ t: Tone, down: Bool = false) -> Color {
        if down { return red }
        switch t { case .ok: return green; case .warn: return yellow; case .pause: return orange; case .stop: return red }
    }
}

struct GuardStrip: View {
    @EnvironmentObject var store: Store
    var body: some View {
        let g = store.guardView
        VStack(alignment: .leading, spacing: 10) {
            if g.down {
                Text(g.sentence).font(Site.sans(13, .semibold)).foregroundStyle(GuardStyle.red)
            } else {
                HStack(alignment: .top, spacing: 20) {
                    ForEach(g.cells.indices, id: \.self) { i in
                        let c = g.cells[i]
                        VStack(alignment: .leading, spacing: 4) {
                            Text(c.title).font(Site.mono(11, .semibold)).tracking(1).foregroundStyle(Site.mu)
                            Text(c.value).font(Site.sans(15, .semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                                .foregroundStyle(c.muted ? Site.mu : GuardStyle.color(c.tone))
                            Text(c.detail.isEmpty ? " " : c.detail).font(Site.sans(11)).foregroundStyle(Site.mu).lineLimit(1).minimumScaleFactor(0.85)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine)
                    }
                }
                Text(g.sentence).font(Site.sans(13)).foregroundStyle(g.tone == .ok ? Site.ink : GuardStyle.color(g.tone))
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(g.jobs.indices, id: \.self) { i in
                    let j = g.jobs[i]
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(j.name).font(Site.sans(12)).foregroundStyle(Site.ink).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 8)
                        Text(String(format: "%.1f of %.1f GB", j.now, j.declared)).font(Site.mono(11)).foregroundStyle(Site.mu)
                        if j.frozen { Text("frozen").font(Site.sans(11, .semibold)).foregroundStyle(GuardStyle.orange) }
                    }
                }
            }
        }
        .padding(.horizontal, 24).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Site.bg)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Mac guard")
        .accessibilityValue(g.state + ": " + g.sentence)
    }
}
