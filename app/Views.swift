import SwiftUI
import AppKit

enum Filter: String, CaseIterable, Identifiable {
    case running = "RUNNING", today = "TODAY", all = "ALL"
    var id: String { rawValue }
}

final class Store: ObservableObject {
    static let shared = Store()
    @Published var workers: [Worker] = []
    @Published var now = Date()
    @Published var expanded: Set<String> = []
    @Published var focus: String?
    @Published var loaded = false
    @Published var progress = Progress()
    @Published var limits = Limits()
    @Published var guardView = GuardView.off("The guard isn't running")
    @Published var report = UsageReport()
    @Published var usageOpen = false { didSet { if usageOpen { count() } } }
    @Published var span = Span(rawValue: UserDefaults.standard.string(forKey: "span") ?? "") ?? .day {
        didSet { UserDefaults.standard.set(span.rawValue, forKey: "span"); count() }
    }
    private var asking = false, again = false
    func count() {
        guard usageOpen else { return }
        if asking { again = true; return }
        asking = true
        let s = Scanner.shared
        let reset = limits["five_hour"]?.resets, want = span
        s.q.async {
            let live = s.live
            s.ledger.ask(want, sessionReset: reset, live: live) { r in
                self.asking = false
                if r.span == self.span, r != self.report { self.report = r }
                if self.again { self.again = false; self.count() }
            }
        }
    }
    @Published var filter: Filter {
        didSet {
            UserDefaults.standard.set(filter.rawValue, forKey: "filter")
            if filter == .all { Scanner.shared.setHorizon(days: 7) }
        }
    }
    init() { filter = Filter(rawValue: UserDefaults.standard.string(forKey: "filter") ?? "") ?? .running }

    var running: [Worker] { workers.filter { $0.status == .running } }
    var startOfDay: Date { Calendar.current.startOfDay(for: now) }
    var finishedToday: Int { let d = startOfDay; return workers.filter { $0.status == .finished && $0.lastAt >= d }.count }
    var todayCount: Int { let d = startOfDay; return workers.filter { $0.status == .running || $0.lastAt >= d }.count }

    func shown() -> [Worker] {
        switch filter {
        case .running: return running
        case .today: let d = startOfDay; return workers.filter { $0.status == .running || $0.lastAt >= d }
        case .all: return workers
        }
    }
    func count(_ f: Filter) -> Int {
        switch f {
        case .running: return running.count
        case .today: return todayCount
        case .all: return workers.count
        }
    }

    struct Group: Identifiable { let id: String; let name: String; var workers: [Worker] }
    func groups() -> [Group] {
        var order: [String] = [], map: [String: Group] = [:]
        for w in shown() {
            if map[w.sessionId] == nil { order.append(w.sessionId); map[w.sessionId] = Group(id: w.sessionId, name: w.session, workers: []) }
            map[w.sessionId]?.workers.append(w)
        }
        let newest: (Group) -> Date = { g in g.workers.map { $0.lastAt }.max() ?? .distantPast }
        return order.compactMap { map[$0] }.sorted { newest($0) > newest($1) }
    }
}

struct MainView: View {
    @EnvironmentObject var store: Store
    let margin: CGFloat = 24
    var body: some View {
        VStack(spacing: 0) {
            TopBar()
            Rectangle().fill(Site.ln).frame(height: 1)
            UsageStrip()
            Rectangle().fill(Site.ln).frame(height: 1)
            GuardStrip()
            Rectangle().fill(Site.ln).frame(height: 1)
            GeometryReader { g in
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 18) {
                            if store.usageOpen { UsageView() } else {
                                CountLine()
                                FilterRow()
                                WorkerList()
                            }
                            Text("\u{00A9} 2026 Mantra Production")
                                .font(Site.sans(12)).foregroundStyle(Site.mu.opacity(0.8))
                                .frame(maxWidth: .infinity).multilineTextAlignment(.center).padding(.vertical, 16)
                        }
                        .frame(width: max(240, g.size.width - 2 * margin), alignment: .leading)
                        .padding(margin)
                    }
                    .onChange(of: store.focus) { _, id in
                        guard let id else { return }
                        withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .top) }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { store.focus = nil }
                    }
                }
            }
        }
        .background(Site.bg)
        .preferredColorScheme(.dark)
    }
}

struct TopBar: View {
    @EnvironmentObject var store: Store
    @AppStorage("top") private var top = false
    var body: some View {
        HStack(spacing: 10) {
            RingMark(size: 22)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text("Workers").font(Site.sans(17, .semibold)).foregroundStyle(Site.ink)
                Text("(Mantra)").font(Site.sans(13)).foregroundStyle(Site.mu)
            }
            .fixedSize()
            Spacer(minLength: 8)
            Text("TOP").font(Site.mono(12, .semibold)).tracking(1.2).foregroundStyle(top ? Site.ac2 : Site.mu)
                .frame(width: 44, height: 28).contentShape(Rectangle())
                .onTapGesture { top.toggle() }
                .help(top ? "Stays above all windows. Click to switch off." : "Keep above all windows")
                .accessibilityElement().accessibilityLabel("Top").accessibilityValue(top ? "on" : "off")
                .accessibilityIdentifier("top").accessibilityAddTraits(.isButton)
                .accessibilityAction { top.toggle() }
            Text("v\(VERSION)").font(Site.mono(12)).foregroundStyle(Site.mu).padding(.leading, 6)
            Button { AppDelegate.shared.window?.performClose(nil) } label: {
                Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).frame(width: 28, height: 28)
            }
            .buttonStyle(SegButtonStyle(on: false))
            .focusable(false)
            .axButton("Close", id: "close") { AppDelegate.shared.window?.performClose(nil) }
        }
        .padding(.leading, 84).padding(.trailing, 12)
        .frame(height: 48)
        .background(Site.bg)
        .onChange(of: top) { _, v in AppDelegate.shared.window?.level = v ? .floating : .normal }
    }
}

struct CountLine: View {
    @EnvironmentObject var store: Store
    var body: some View {
        let r = store.running.count, f = store.finishedToday
        let big = HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(r)").font(.system(size: 40, weight: .semibold)).monospacedDigit().foregroundStyle(r > 0 ? Site.ac2 : Site.mu)
            Text(r == 1 ? "worker running" : "workers running").font(Site.sans(22, .semibold)).foregroundStyle(Site.ink)
        }
        let small = Text("\u{00B7}  \(f) finished today").font(Site.sans(16)).foregroundStyle(Site.mu)
        VStack(alignment: .leading, spacing: 4) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 12) { big; small }
                VStack(alignment: .leading, spacing: 2) { big; small }
            }
            Text(!store.loaded ? "Looking for the workers\u{2026}"
                 : store.progress.done ? "Claude Code workers on this Mac, live"
                 : "Live. Reading the earlier ones: \(store.progress.read) of \(store.progress.total)")
                .font(Site.sans(13)).foregroundStyle(Site.mu)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("count")
    }
}

struct FilterRow: View {
    @EnvironmentObject var store: Store
    var body: some View {
        HStack(spacing: 2) {
            ForEach(Filter.allCases) { f in
                Button { store.filter = f } label: {
                    HStack(spacing: 6) {
                        Text(f.rawValue).font(Site.mono(11, .semibold)).tracking(1)
                        Text("\(store.count(f))").font(Site.mono(11)).foregroundStyle(store.filter == f ? Site.ac2 : Site.mu)
                    }
                }
                .buttonStyle(SegButtonStyle(on: store.filter == f))
                .focusable(false)
                .axButton(f.rawValue.capitalized, id: "filter-" + f.rawValue.lowercased(), value: "\(store.count(f))") { store.filter = f }
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 10).fill(Site.bg))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Site.ln, lineWidth: 1))
        .fixedSize()
    }
}

struct WorkerList: View {
    @EnvironmentObject var store: Store
    var body: some View {
        let groups = store.groups()
        if groups.isEmpty && !(store.loaded && store.progress.done) {
            Color.clear.frame(height: 60)
        } else if groups.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(store.filter == .running ? "No worker is running now." : "No workers in this view.")
                    .font(Site.sans(15, .medium)).foregroundStyle(Site.ink)
                Text(store.filter == .running ? "TODAY shows the ones that finished." : "ALL looks a week back.")
                    .font(Site.sans(13)).foregroundStyle(Site.mu)
            }
            .padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14).fill(Site.sf))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Site.ln, lineWidth: 1))
        } else {
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(groups) { g in
                    GroupHeader(group: g).padding(.top, 8)
                    ForEach(g.workers) { w in
                        WorkerCard(w: w).id(w.id)
                    }
                }
            }
        }
    }
}

struct GroupHeader: View {
    let group: Store.Group
    var body: some View {
        let run = group.workers.filter { $0.status == .running }.count
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            SectionLabel(text: group.name).fixedSize(horizontal: false, vertical: true)
            Text(run > 0 ? "\(run) running \u{00B7} \(group.workers.count) here" : "\(group.workers.count) here")
                .font(Site.sans(12)).foregroundStyle(Site.mu).fixedSize()
            Spacer(minLength: 0)
        }
        .overlay(alignment: .bottom) { Rectangle().fill(Site.ln).frame(height: 1).offset(y: 7) }
        .padding(.bottom, 6)
    }
}

struct StatusDot: View {
    let status: WStatus
    let now: Date
    var body: some View {
        let c = Site.statusColor(status)
        let beat = Int(now.timeIntervalSince1970) % 2 == 0
        ZStack {
            if status == .running {
                Circle().fill(c.opacity(beat ? 0.28 : 0.10)).frame(width: 16, height: 16)
                    .animation(.easeInOut(duration: 0.9), value: beat)
            }
            if status == .stopped {
                Circle().strokeBorder(c, style: StrokeStyle(lineWidth: 1.5, dash: [2, 2])).frame(width: 9, height: 9)
            } else {
                Circle().fill(c).frame(width: 9, height: 9)
            }
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}

struct WorkerCard: View {
    let w: Worker
    @EnvironmentObject var store: Store
    @State private var hot = false
    static let hm: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f }()
    static let hms: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f }()

    var open: Bool { store.expanded.contains(w.id) }
    func toggle() {
        withAnimation(.easeOut(duration: 0.15)) {
            if open { store.expanded.remove(w.id) } else { store.expanded.insert(w.id) }
        }
    }
    var elapsed: String {
        guard let s = w.started else { return "" }
        let end = w.status == .running ? store.now : w.lastAt
        return Words.duration(end.timeIntervalSince(s))
    }
    var metaLine: String {
        var p: [String] = []
        if !elapsed.isEmpty { p.append(elapsed) }
        if let n = w.tools { p.append(n == 1 ? "1 tool" : "\(n) tools") }
        if let n = w.outTokens, n > 0 { p.append(Words.tokens(n) + " out") }
        if w.context > 0 { p.append(Words.tokens(w.context) + " context") }
        if let s = w.started { p.append("started " + WorkerCard.hm.string(from: s)) }
        if w.status != .running { p.append("last " + WorkerCard.hm.string(from: w.lastAt)) }
        return p.map { $0.replacingOccurrences(of: " ", with: "\u{00A0}") }.joined(separator: "  \u{00B7}  ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            summary
                .contentShape(Rectangle())
                .onTapGesture { toggle() }
                .axButton(w.desc, id: "card-" + w.id, value: w.status.rawValue + ", " + w.doing) { toggle() }
            if open { details.padding(.top, 12) }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14).fill(hot ? Site.rs : Site.sf))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(hot ? Site.ac.opacity(0.55) : Site.ln, lineWidth: 1))
        .animation(.easeOut(duration: 0.12), value: hot)
        .onHover { inside in hot = inside; if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() } }
    }

    var summary: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 8) {
                StatusDot(status: w.status, now: store.now)
                Text(w.desc).font(Site.sans(15, .semibold)).foregroundStyle(Site.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Pill(text: w.modelName, color: Site.modelColor(w.modelName))
                Pill(text: w.status.rawValue, color: Site.statusColor(w.status))
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(w.status == .running ? "NOW" : "LAST").font(Site.mono(10, .semibold)).tracking(1)
                    .foregroundStyle(w.status == .running ? Site.ac2 : Site.mu).frame(width: 34, alignment: .leading)
                Text(w.doing).font(Site.sans(14)).foregroundStyle(Site.ink).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !w.lastText.isEmpty && w.lastText != w.doing {
                Text(w.lastText).font(Site.sans(13)).foregroundStyle(Site.mu).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true).padding(.leading, 42)
            }
            Text(metaLine).font(Site.mono(11)).foregroundStyle(Site.mu).padding(.leading, 42)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    var details: some View {
        VStack(alignment: .leading, spacing: 12) {
            Rectangle().fill(Site.ln).frame(height: 1)
            if !w.result.isEmpty {
                SectionLabel(text: "Result", color: Site.ok)
                Text(w.result).font(Site.sans(13)).foregroundStyle(Site.ink)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            SectionLabel(text: "Last actions")
            if w.actions.isEmpty {
                Text("No tool used yet").font(Site.sans(13)).foregroundStyle(Site.mu)
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(w.actions.reversed().enumerated()), id: \.offset) { i, a in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Circle().fill(i == 0 && w.status == .running ? Site.ac : Site.ln).frame(width: 6, height: 6)
                            Text(WorkerCard.hms.string(from: a.time)).font(Site.mono(11)).foregroundStyle(Site.mu)
                            Text(a.words).font(Site.sans(13)).foregroundStyle(i == 0 ? Site.ink : Site.ink.opacity(0.8))
                                .lineLimit(1).truncationMode(.tail)
                        }
                    }
                }
            }
            if !w.brief.isEmpty {
                SectionLabel(text: "The brief")
                Text(w.brief).font(Site.mono(12)).foregroundStyle(Site.mu)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Site.bg))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Site.ln, lineWidth: 1))
            }
            HStack(spacing: 10) {
                Button("SHOW IN FINDER") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: w.path)]) }
                    .buttonStyle(SiteButtonStyle())
                    .focusable(false)
                    .axButton("Show in Finder", id: "finder-" + w.id) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: w.path)]) }
                Text((w.path as NSString).lastPathComponent).font(Site.mono(11)).foregroundStyle(Site.mu).lineLimit(1)
            }
        }
    }
}
