import SwiftUI

enum When {
    static func f(_ s: String) -> DateFormatter { let f = DateFormatter(); f.locale = Locale(identifier: "en_GB"); f.dateFormat = s; return f }
    static let hm = f("HH:mm"), day = f("EEE"), dayHM = f("EEE HH:mm"), dayDate = f("EEE d MMM")
    static func reset(_ d: Date?, _ now: Date) -> String {
        guard let d else { return "no reset time" }
        let m = Int(d.timeIntervalSince(now) / 60)
        if m < 0 { return "reset " + dayHM.string(from: d) }
        if m < 60 { return "resets in \(m) min" }
        if m < 24 * 60 { return "resets in \(m / 60) h \(m % 60) min" }
        return "resets " + dayHM.string(from: d)
    }
    static func ago(_ d: Date, _ now: Date) -> String {
        let s = max(0, Int(now.timeIntervalSince(d)))
        if s < 60 { return "\(s) s ago" }
        if s < 3600 { return "\(s / 60) min ago" }
        if s < 86400 { return "\(s / 3600) h ago" }
        return dayHM.string(from: d)
    }
}

extension Limits {
    struct Slot: Identifiable { let kind: String, limit: Limit?; var id: String { kind } }
    var slots: [Slot] {
        let fixed = ["five_hour", "seven_day", "seven_day_fable"]
        return fixed.map { Slot(kind: $0, limit: self[$0]) } + all.filter { !fixed.contains($0.kind) }.map { Slot(kind: $0.kind, limit: $0) }
    }
    var missing: [String] { slots.filter { $0.limit == nil }.map { Limit.name($0.kind) } }
    func stale(_ now: Date) -> Bool { at.map { now.timeIntervalSince($0) > 900 } ?? true }
}

struct Meter: View {
    let percent: Double?
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(percent == nil ? Site.ln.opacity(0.6) : (percent! >= 90 ? Site.er : Site.ac).opacity(0.22))
                if let p = percent, p > 0 {
                    Capsule().fill(p >= 90 ? Site.er : Site.ac).frame(width: max(6, g.size.width * p / 100))
                }
            }
        }
        .frame(height: 6)
    }
}

struct LimitCell: View {
    let kind: String, limit: Limit?, now: Date
    var body: some View {
        let over = limit?.resets.map { $0 < now } ?? false
        let p = over ? nil : limit?.percent
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    Text(Limit.name(kind)).fixedSize()
                    Text(Limit.name(kind).replacingOccurrences(of: " models", with: "")).fixedSize()
                    Text(Limit.name(kind)).lineLimit(1)
                }
                .font(Site.sans(12, .medium)).foregroundStyle(Site.mu)
                Spacer(minLength: 0)
                Text(p.map { "\(Int($0.rounded()))%" } ?? "\u{2013}").font(Site.sans(15, .semibold)).monospacedDigit()
                    .foregroundStyle(p == nil ? Site.mu : (p! >= 90 ? Site.er : Site.ink))
            }
            Meter(percent: p)
            Text(limit == nil ? "not reported" : When.reset(limit!.resets, now)).font(Site.sans(11)).foregroundStyle(Site.mu).lineLimit(1).minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct LimitRow: View {
    @EnvironmentObject var store: Store
    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            ForEach(store.limits.slots) { s in LimitCell(kind: s.kind, limit: s.limit, now: store.now) }
        }
        .opacity(store.limits.stale(store.now) ? 0.6 : 1)
    }
}

struct UsageStrip: View {
    @EnvironmentObject var store: Store
    var body: some View {
        Button { store.usageOpen.toggle() } label: { LimitRow() }
            .buttonStyle(StripStyle())
            .focusable(false)
            .axButton("Usage", id: "usage", value: store.limits.all.map { "\(Limit.name($0.kind)) \(Int($0.percent))%" }.joined(separator: ", ")) { store.usageOpen.toggle() }
    }
}

struct StripStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { StripBody(configuration: configuration) }
}
struct StripBody: View {
    let configuration: ButtonStyleConfiguration
    @State private var hot = false
    var body: some View {
        configuration.label
            .padding(.horizontal, 24).padding(.vertical, 12)
            .background(hot ? Site.rs : Site.bg)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Rectangle())
            .onHover { inside in hot = inside; if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() } }
    }
}

struct Card<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14).fill(Site.sf))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Site.ln, lineWidth: 1))
    }
}

struct UsageView: View {
    @EnvironmentObject var store: Store
    var body: some View {
        let r = store.report
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Button { store.usageOpen = false } label: {
                    HStack(spacing: 6) { Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold)); Text("Workers") }
                }
                .buttonStyle(SiteButtonStyle()).focusable(false).axButton("Back to the workers", id: "usage-back") { store.usageOpen = false }
                Spacer(minLength: 0)
                HStack(spacing: 2) {
                    ForEach(Span.allCases) { s in
                        Button { store.span = s } label: { Text(s.rawValue).font(Site.mono(11, .semibold)).tracking(1) }
                            .buttonStyle(SegButtonStyle(on: store.span == s)).focusable(false)
                            .axButton(s.rawValue.capitalized, id: "span-" + s.rawValue.lowercased()) { store.span = s }
                    }
                }
                .padding(3)
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Site.ln, lineWidth: 1))
            }
            LimitNote()
            if r.span != store.span || r.start == .distantPast {
                Text("Counting\u{2026}").font(Site.sans(13)).foregroundStyle(Site.mu)
            } else {
                TokenCard(r: r)
                if r.sum != Sum() { ModelCard(r: r); SessionsCard(r: r) }
            }
        }
    }
}

struct LimitNote: View {
    @EnvironmentObject var store: Store
    var body: some View {
        let l = store.limits
        VStack(alignment: .leading, spacing: 3) {
            if let at = l.at {
                Text("Limits reported by Claude Code " + When.ago(at, store.now) + (l.stale(store.now) ? ". No session has reported since." : "."))
                if !l.missing.isEmpty {
                    Text("Not in its report now: " + l.missing.joined(separator: "; ") + ".")
                }
            } else {
                Text("No session has reported the limits yet. They come with the status line of a running Claude Code session.")
            }
        }
        .font(Site.sans(12)).foregroundStyle(Site.mu).fixedSize(horizontal: false, vertical: true)
    }
}

struct TokenCard: View {
    let r: UsageReport
    @State private var hover: Int?
    static let height: CGFloat = 150
    var title: String {
        switch r.span {
        case .session: return r.rolling ? "Tokens, last 5 hours" : "Tokens, " + When.hm.string(from: r.start) + " to " + When.hm.string(from: r.end)
        case .day: return "Tokens today, by hour"
        case .week: return "Tokens in 7 days, by day"
        }
    }
    static func nice(_ m: Int) -> Int {
        guard m > 0 else { return 1 }
        let p = pow(10, floor(log10(Double(m))))
        for k in [1, 2, 4, 5, 10] where Double(k) * p >= Double(m) { return Int(Double(k) * p) }
        return m
    }
    func label(_ i: Int) -> String {
        let b = r.buckets[i]
        switch r.span {
        case .session: return i % 4 == 0 ? When.hm.string(from: b.start) : ""
        case .day: return i % 4 == 0 ? When.hm.string(from: b.start) : ""
        case .week: return When.day.string(from: b.start)
        }
    }
    func when(_ i: Int) -> String {
        let b = r.buckets[i]
        return r.span == .week ? When.dayDate.string(from: b.start) : When.hm.string(from: b.start) + " to " + When.hm.string(from: b.end)
    }
    var body: some View {
        let top = TokenCard.nice(r.buckets.map { $0.total }.max() ?? 0)
        let used = Model.allCases.filter { r.models[Int($0.rawValue)].new > 0 }
        Card {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                SectionLabel(text: title)
                Spacer(minLength: 0)
                if r.done < r.total { Text("counted \(r.done) of \(r.total) files").font(Site.sans(12)).foregroundStyle(Site.mu) }
            }
            HStack(alignment: .top, spacing: 28) {
                Figure(name: "Output", n: r.sum.output)
                Figure(name: "Input", n: r.sum.input)
                Figure(name: "Cache reads", n: r.sum.cacheRead, quiet: true)
            }
            if r.sum == Sum() {
                Text(r.done < r.total ? "Still counting." : "No tokens in this time.").font(Site.sans(13)).foregroundStyle(Site.mu)
            } else {
                chart(top)
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    if let i = hover, r.buckets.indices.contains(i) {
                        Text(when(i)).font(Site.sans(12, .medium)).foregroundStyle(Site.ink)
                        if r.buckets[i].total == 0 { Text("no tokens").font(Site.sans(12)).foregroundStyle(Site.mu) }
                        ForEach(used.filter { r.buckets[i].byModel[Int($0.rawValue)].new > 0 }, id: \.self) { m in
                            Key(model: m, text: m.name + " " + Words.tokens(r.buckets[i].byModel[Int(m.rawValue)].new))
                        }
                    } else {
                        ForEach(used, id: \.self) { Key(model: $0, text: $0.name) }
                    }
                }
                .lineLimit(1).frame(height: 18, alignment: .leading)
                Text("Columns are input and output. Input is new text and what was written to the cache; cache reads are not in them.")
                    .font(Site.sans(11)).foregroundStyle(Site.mu).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    func chart(_ top: Int) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .trailing, spacing: 0) {
                Text(Words.axis(top)); Spacer(minLength: 0); Text(Words.axis(top / 2)); Spacer(minLength: 0); Text("0")
            }
            .font(Site.mono(10)).foregroundStyle(Site.mu).frame(width: 40, height: TokenCard.height + 12, alignment: .trailing)
            VStack(spacing: 6) {
                ZStack(alignment: .bottom) {
                    VStack(spacing: 0) {
                        Rectangle().fill(Site.ln.opacity(0.6)).frame(height: 1); Spacer(minLength: 0)
                        Rectangle().fill(Site.ln.opacity(0.6)).frame(height: 1); Spacer(minLength: 0)
                        Rectangle().fill(Site.ln).frame(height: 1)
                    }
                    HStack(alignment: .bottom, spacing: 0) {
                        ForEach(r.buckets.indices, id: \.self) { i in column(i, top) }
                    }
                }
                .frame(height: TokenCard.height)
                HStack(spacing: 0) {
                    ForEach(r.buckets.indices, id: \.self) { i in
                        Color.clear.frame(height: 14).frame(maxWidth: .infinity)
                            .overlay { Text(label(i)).font(Site.mono(10)).foregroundStyle(Site.mu).fixedSize() }
                    }
                }
            }
            .padding(.top, 6)
        }
    }
    func column(_ i: Int, _ top: Int) -> some View {
        let b = r.buckets[i]
        let parts = Model.allCases.filter { b.byModel[Int($0.rawValue)].new > 0 }
        return ZStack(alignment: .bottom) {
            Rectangle().fill(hover == i ? Color.white.opacity(0.07) : Color.clear)
            VStack(spacing: 2) {
                ForEach(parts.reversed(), id: \.self) { m in
                    let h = CGFloat(b.byModel[Int(m.rawValue)].new) / CGFloat(top) * TokenCard.height
                    UnevenRoundedRectangle(topLeadingRadius: m == parts.last ? min(4, h) : 0, topTrailingRadius: m == parts.last ? min(4, h) : 0)
                        .fill(Site.chart(m)).frame(height: max(1, h - (m == parts.first ? 0 : 2)))
                }
            }
            .frame(maxWidth: 24).padding(.horizontal, 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { inside in if inside { hover = i } else if hover == i { hover = nil } }
        .accessibilityElement().accessibilityLabel(when(i)).accessibilityValue(Words.tokens(b.total) + " tokens")
    }
}

struct Figure: View {
    let name: String, n: Int
    var quiet = false
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(Site.sans(12)).foregroundStyle(Site.mu)
            Text(Words.tokens(n)).font(Site.sans(22, .semibold)).foregroundStyle(quiet ? Site.mu : Site.ink)
        }
        .fixedSize()
    }
}

struct Key: View {
    let model: Model, text: String
    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            RoundedRectangle(cornerRadius: 2).fill(Site.chart(model)).frame(width: 10, height: 10)
            Text(text).font(Site.sans(12)).foregroundStyle(Site.ink).monospacedDigit()
        }
        .fixedSize()
    }
}

struct NumberRow<Name: View>: View {
    let values: [String]
    var head = false
    @ViewBuilder let name: Name
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            name
            Spacer(minLength: 8)
            ForEach(values.indices, id: \.self) { i in
                Text(values[i]).font(head ? Site.sans(12) : Site.mono(12))
                    .foregroundStyle(head || i == 2 ? Site.mu : Site.ink).lineLimit(1).frame(width: i == 2 ? 82 : 62, alignment: .trailing)
            }
        }
    }
    static func of(_ s: Sum) -> [String] { [Words.tokens(s.output), Words.tokens(s.input), Words.tokens(s.cacheRead)] }
}
let numberHead = ["Output", "Input", "Cache reads"]

struct ModelCard: View {
    let r: UsageReport
    var body: some View {
        Card {
            NumberRow(values: numberHead, head: true) { SectionLabel(text: "By model") }
            ForEach(Model.allCases.filter { r.models[Int($0.rawValue)] != Sum() }, id: \.self) { m in
                NumberRow(values: NumberRow<Key>.of(r.models[Int(m.rawValue)])) { Key(model: m, text: m.name) }
            }
        }
    }
}

struct SessionsCard: View {
    let r: UsageReport
    @State private var open: Set<String> = []
    @State private var all = false
    var body: some View {
        let top = max(1, r.rows.first?.sum.new ?? 1)
        Card {
            NumberRow(values: numberHead, head: true) { SectionLabel(text: "By session") }
            ForEach(all ? r.rows : Array(r.rows.prefix(8))) { s in
                let on = open.contains(s.id)
                VStack(alignment: .leading, spacing: 8) {
                    Line(row: s, top: top, chevron: on ? "chevron.down" : "chevron.right") {
                        if on { open.remove(s.id) } else { open.insert(s.id) }
                    }
                    if on {
                        ForEach(s.parts.prefix(30)) { p in Line(row: p, top: top, chevron: nil, action: {}).padding(.leading, 18) }
                        if s.parts.count > 30 {
                            Text("and \(s.parts.count - 30) smaller ones").font(Site.sans(12)).foregroundStyle(Site.mu).padding(.leading, 18)
                        }
                    }
                }
            }
            if r.rows.count > 8 {
                Button(all ? "Show fewer" : "Show all \(r.rows.count)") { all.toggle() }
                    .buttonStyle(SiteButtonStyle()).focusable(false).axButton(all ? "Show fewer" : "Show all", id: "usage-all") { all.toggle() }
            }
        }
    }
    struct Line: View {
        let row: UsageReport.Row, top: Int, chevron: String?
        let action: () -> Void
        @State private var hot = false
        var body: some View {
            VStack(alignment: .leading, spacing: 5) {
                NumberRow(values: NumberRow<Text>.of(row.sum)) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if let c = chevron { Text(Image(systemName: c)).font(.system(size: 9, weight: .semibold)).foregroundStyle(Site.mu).frame(width: 12) }
                        Text(row.name).font(Site.sans(13, chevron == nil ? .regular : .medium)).foregroundStyle(Site.ink).lineLimit(2).truncationMode(.tail)
                    }
                }
                GeometryReader { g in
                    HStack(spacing: 2) {
                        ForEach(Model.allCases.filter { row.model[Int($0.rawValue)] > 0 }, id: \.self) { m in
                            Rectangle().fill(Site.chart(m)).frame(width: max(1, (g.size.width - 8) * CGFloat(row.model[Int(m.rawValue)]) / CGFloat(top)))
                        }
                    }
                }
                .frame(height: 4).padding(.leading, chevron == nil ? 0 : 18)
            }
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6).fill(hot && chevron != nil ? Site.rs : Color.clear).padding(.horizontal, -6))
            .contentShape(Rectangle())
            .onTapGesture { action() }
            .onHover { hot = $0 }
            .axButton(row.name, id: "row-" + row.id, value: Words.tokens(row.sum.new) + " tokens") { action() }
        }
    }
}
