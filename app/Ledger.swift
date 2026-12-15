import Foundation

enum Model: UInt32, CaseIterable {
    case sonnet = 0, opus, fable, haiku, other
    var name: String { ["Sonnet", "Opus", "Fable", "Haiku", "Other"][Int(rawValue)] }
    static func of(_ s: String) -> Model {
        let n = Words.modelName(s)
        return allCases.first { $0.name == n } ?? .other
    }
}

struct Sum: Equatable {
    var input = 0, output = 0, cacheRead = 0
    var new: Int { input + output }
    static func += (a: inout Sum, b: Sum) { a.input += b.input; a.output += b.output; a.cacheRead += b.cacheRead }
}

enum Span: String, CaseIterable, Identifiable {
    case session = "SESSION", day = "DAY", week = "WEEK"
    var id: String { rawValue }
}

struct UsageReport: Equatable {
    struct Bucket: Equatable { let start: Date; let end: Date; var byModel = [Sum](repeating: Sum(), count: Model.allCases.count)
        var total: Int { byModel.reduce(0) { $0 + $1.new } } }
    struct Row: Equatable, Identifiable { let id: String; let name: String; var sum = Sum(); var model = [Int](repeating: 0, count: Model.allCases.count)
        var parts: [Row] = [] }
    var span = Span.day
    var rolling = false                      // SESSION without a reported 5-hour window: simply the last 5 hours
    var start = Date.distantPast, end = Date.distantPast
    var buckets: [Bucket] = []
    var models = [Sum](repeating: Sum(), count: Model.allCases.count)
    var rows: [Row] = []
    var done = 0, total = 0                  // files counted, files to count
    var sum: Sum { models.reduce(into: Sum()) { $0 += $1 } }
}

final class Ledger {
    struct Entry { var id: UInt64, t: UInt32, model: UInt32, input: UInt32, output: UInt32, cacheRead: UInt32, spare: UInt32 = 0 }
    final class Book {
        var size: UInt64 = 0, mtime = 0.0, offset: UInt64 = 0, tools = 0, out = 0, cwd = ""
        var entries: [Entry] = []
        var index: [UInt64: Int] = [:]          // filled only while a file is read
    }

    let projects: String
    let cache: URL?
    let q = DispatchQueue(label: "workers.ledger", qos: .utility)
    var books: [String: Book] = [:]
    var queue: [String] = [], queued = Set<String>()
    var total = 0, done = 0, running = false, started = false, listed = false
    var unsaved = false, savedAt = Date.distantPast, reported = Date.distantPast
    var live: [String: (alive: Bool, name: String)] = [:]
    var titles: [String: String] = [:], descs: [String: String] = [:]
    var onFile: ((_ path: String, _ tools: Int, _ out: Int) -> Void)?
    var onProgress: ((_ done: Int, _ total: Int) -> Void)?
    static let keep: TimeInterval = 8 * 86400
    static let maxLine = 4 << 20                  // an assistant record is a few kB (the biggest of a week: 160 kB)

    init(projects: String, cache: URL?) { self.projects = projects; self.cache = cache }


    func start() {
        q.async {
            guard !self.started else { return }
            self.started = true
            self.load()
            self.relist()
        }
    }

    func relist() {
        let cut = Date().addingTimeInterval(-7 * 86400)
        var all: [(String, Date)] = []
        for p in Place.list(projects, sessions: true) {
            guard let i = Bytes.info(p), i.mtime > cut else { continue }
            if let b = books[p], b.size == i.size, b.mtime == i.mtime.timeIntervalSince1970 { onFile?(p, b.tools, b.out); continue }
            all.append((p, i.mtime))
        }
        all.sort { $0.1 > $1.1 }
        total = all.count; done = 0; listed = true
        add(all.map { $0.0 })
        if all.isEmpty { onProgress?(0, 0) }
    }

    func changed(_ paths: [String]) {
        q.async { if self.started { self.add(paths) } }
    }

    private func add(_ paths: [String]) {
        for p in paths where queued.insert(p).inserted { queue.append(p) }
        step()
    }

    private func step() {
        guard !running, !queue.isEmpty else { return }
        running = true
        q.async { self.one() }
    }

    private func one() {
        running = false
        guard !queue.isEmpty else { return }
        let p = queue.removeFirst()
        queued.remove(p)
        if scan(p), let b = books[p] { unsaved = true; onFile?(p, b.tools, b.out) }
        if done < total { done += 1 }
        let now = Date()
        if queue.isEmpty || now.timeIntervalSince(reported) > 0.3 { reported = now; onProgress?(done, total) }
        if queue.isEmpty {
            if unsaved && now.timeIntervalSince(savedAt) > 300 { save() }
        } else { step() }
    }

    @discardableResult
    func scan(_ path: String) -> Bool {
        guard let st = Bytes.info(path) else { books[path] = nil; return false }
        let b = books[path] ?? Book()
        books[path] = b
        let m = st.mtime.timeIntervalSince1970
        if b.size == st.size && b.mtime == m { return false }
        guard let f = RawFile(path, noCache: true) else { return false }
        if b.offset > 0 {
            var last: UInt8 = 0
            if st.size < b.offset || f.read(&last, 1, at: b.offset - 1) != 1 || last != 10 {      // rewritten: from the start
                b.offset = 0; b.tools = 0; b.out = 0; b.entries = []
            }
        }
        b.index = Dictionary(b.entries.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        defer { b.index = [:] }

        let page = 16384, cap = 1 << 20
        var raw: UnsafeMutableRawPointer?
        guard posix_memalign(&raw, page, cap) == 0, let buf = raw else { return false }
        defer { free(buf) }
        var line: [UInt8] = []              // the piece of a line that began in an earlier block
        var mode = 0                        // of that piece: 0 unknown yet, 1 keep, 2 skip to its end
        var at = b.offset
        func judge() { if mode == 0 && line.count >= 900 { mode = Ledger.wanted(line) ? 1 : 2; if mode == 2 { line.removeAll(keepingCapacity: true) } } }
        while at < st.size {
            let aligned = at & ~UInt64(page - 1), skip = Int(at - aligned)
            let want = Int(min(UInt64(cap), st.size - aligned))
            let got = f.read(buf, want, at: aligned)
            guard got > skip else { break }
            let block = UnsafeRawBufferPointer(start: buf + skip, count: got - skip)
            var from = 0
            if !line.isEmpty || mode != 0 {                                       // finish the carried line
                let nl = memchr(block.baseAddress!, 10, block.count).map { UnsafeRawPointer($0) - block.baseAddress! }
                let end = nl ?? block.count
                if mode != 2 {
                    let room = mode == 0 ? min(end, max(0, 900 - line.count)) : end
                    line.append(contentsOf: UnsafeRawBufferPointer(rebasing: block[0..<room]))
                    judge()
                    if mode == 1 && room < end { line.append(contentsOf: UnsafeRawBufferPointer(rebasing: block[room..<end])) }
                    if line.count > Ledger.maxLine { mode = 2; line.removeAll() }
                }
                if nl != nil {
                    if mode != 2 { line.withUnsafeBytes { read($0, b) } }
                    line.removeAll(keepingCapacity: true); mode = 0
                    from = end + 1
                    b.offset = at + UInt64(from)
                } else { from = block.count }
            }
            if from < block.count {
                let rest = UnsafeRawBufferPointer(rebasing: block[from...])
                let used = Bytes.lines(rest) { read($0, b) }
                if used > 0 { b.offset = at + UInt64(from + used) }
                let tail = UnsafeRawBufferPointer(rebasing: rest[used...])
                if !tail.isEmpty {
                    if tail.count < 900 || Ledger.wanted(tail) { line.append(contentsOf: tail); judge() } else { mode = 2 }
                }
            }
            at += UInt64(block.count)
        }
        b.size = st.size; b.mtime = m
        return true
    }

    static func wanted<C: ContiguousBytes>(_ c: C) -> Bool {
        c.withUnsafeBytes { Bytes.find("\"role\":\"assistant\"", in: UnsafeRawBufferPointer(rebasing: $0.prefix(900))) != nil }
    }

    private func read(_ l: UnsafeRawBufferPointer, _ b: Book) {
        guard l.count <= Ledger.maxLine,
              Bytes.find("\"role\":\"assistant\"", in: UnsafeRawBufferPointer(rebasing: l.prefix(900))) != nil else { return }
        autoreleasepool {
            guard let o = Bytes.json(l), (o["type"] as? String) == "assistant", let m = o["message"] as? [String: Any] else { return }
            for c in (m["content"] as? [[String: Any]]) ?? [] where (c["type"] as? String) == "tool_use" { b.tools += 1 }
            if b.cwd.isEmpty, let c = o["cwd"] as? String { b.cwd = c }
            guard let id = m["id"] as? String, let u = m["usage"] as? [String: Any],
                  let name = m["model"] as? String, !name.hasPrefix("<"),
                  let t = Bytes.date(o["timestamp"] as? String)?.timeIntervalSince1970, t > 0 else { return }
            func n(_ k: String) -> UInt32 { UInt32(clamping: (u[k] as? Int) ?? 0) }
            var e = Entry(id: Bytes.hash(id), t: UInt32(clamping: Int(t)), model: Model.of(name).rawValue,
                          input: n("input_tokens") &+ n("cache_creation_input_tokens"), output: n("output_tokens"), cacheRead: n("cache_read_input_tokens"))
            if let i = b.index[e.id] {
                let old = b.entries[i]
                e.t = old.t
                e.input = max(e.input, old.input); e.output = max(e.output, old.output); e.cacheRead = max(e.cacheRead, old.cacheRead)
                b.out += Int(e.output) - Int(old.output)
                b.entries[i] = e
            } else {
                b.index[e.id] = b.entries.count
                b.entries.append(e)
                b.out += Int(e.output)
            }
        }
    }


    static func window(_ span: Span, now: Date, sessionReset: Date?, cal: Calendar = .current) -> (start: Date, end: Date, edges: [Date], rolling: Bool) {
        switch span {
        case .session:
            let start: Date
            var rolling = false
            if let r = sessionReset, r > now, r.timeIntervalSince(now) <= 5 * 3600 { start = r.addingTimeInterval(-5 * 3600) }
            else { rolling = true; start = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 900).rounded(.down) * 900 - 19 * 900) }
            return (start, start.addingTimeInterval(5 * 3600), (0...20).map { start.addingTimeInterval(Double($0) * 900) }, rolling)
        case .day:
            let s = cal.startOfDay(for: now), e = cal.date(byAdding: .day, value: 1, to: s)!
            var edges: [Date] = [], t = s
            while t < e { edges.append(t); t = t.addingTimeInterval(3600) }
            return (s, e, edges + [e], false)
        case .week:
            let today = cal.startOfDay(for: now)
            let edges = (-6...1).map { cal.date(byAdding: .day, value: $0, to: today)! }
            return (edges[0], edges[7], edges, false)
        }
    }

    func report(_ span: Span, now: Date = Date(), sessionReset: Date? = nil) -> UsageReport {
        let w = Ledger.window(span, now: now, sessionReset: sessionReset)
        var r = UsageReport(span: span, rolling: w.rolling, start: w.start, end: w.end, done: done, total: listed ? total : max(1, total))
        r.buckets = zip(w.edges, w.edges.dropFirst()).map { UsageReport.Bucket(start: $0, end: $1) }
        let lo = UInt32(w.start.timeIntervalSince1970), hi = UInt32(w.end.timeIntervalSince1970)
        let edges = w.edges.map { UInt32($0.timeIntervalSince1970) }
        let order = books.filter { !$0.value.entries.isEmpty && $0.value.mtime >= Double(lo) }
            .sorted { ($0.value.entries[0].t, $0.key) < ($1.value.entries[0].t, $1.key) }
        var seen = Set<UInt64>()
        var sessions: [String: (path: String, cwd: String, sum: Sum, model: [Int], parts: [UsageReport.Row])] = [:]
        let none = [Int](repeating: 0, count: Model.allCases.count)
        for (path, b) in order {
            var sum = Sum(), mix = none
            for e in b.entries where e.t >= lo && e.t < hi && seen.insert(e.id).inserted {
                let s = Sum(input: Int(e.input), output: Int(e.output), cacheRead: Int(e.cacheRead))
                let m = Int(min(e.model, 4))
                var k = edges.count - 2
                while k > 0 && edges[k] > e.t { k -= 1 }
                r.buckets[k].byModel[m] += s
                r.models[m] += s
                sum += s; mix[m] += s.new
            }
            guard sum != Sum() else { continue }
            let s = Place.session(of: path)
            var g = sessions[s.id] ?? (path, b.cwd, Sum(), none, [])
            g.sum += sum
            for i in mix.indices { g.model[i] += mix[i] }
            let worker = Place.isWorker(path)
            if !worker { g.cwd = b.cwd }
            g.parts.append(UsageReport.Row(id: path, name: worker ? desc(path) : "The session itself", sum: sum, model: mix))
            sessions[s.id] = g
        }
        func bigger(_ a: UsageReport.Row, _ b: UsageReport.Row) -> Bool { a.sum.new != b.sum.new ? a.sum.new > b.sum.new : a.id < b.id }
        for (id, g) in sessions {
            r.rows.append(UsageReport.Row(id: id, name: name(id, g.path, g.cwd), sum: g.sum, model: g.model, parts: g.parts.sorted(by: bigger)))
        }
        r.rows.sort(by: bigger)
        return r
    }

    func ask(_ span: Span, sessionReset: Date?, live: [String: (alive: Bool, name: String)], _ done: @escaping (UsageReport) -> Void) {
        q.async(qos: .userInitiated, flags: .enforceQoS) {
            self.live = live
            let r = self.report(span, sessionReset: sessionReset)
            DispatchQueue.main.async { done(r) }
        }
    }

    private func name(_ id: String, _ path: String, _ cwd: String) -> String {
        if let l = live[id], !l.name.isEmpty { return Mask.clean(l.name) }
        if let t = titles[id] { return t }
        let t = Place.title(dir: Place.session(of: path).dir, id: id, cwd: cwd)
        titles[id] = t
        return t
    }
    private func desc(_ path: String) -> String {
        if let d = descs[path] { return d }
        let m = Place.meta(path).desc
        if m.isEmpty { return "Worker " + String(Place.workerId(path).prefix(8)) }
        descs[path] = m
        return m
    }


    private struct Head: Codable { var version = 1; var files: [FileRow] = [] }
    private struct FileRow: Codable { let path: String, size: UInt64, mtime: Double, offset: UInt64, tools: Int, out: Int, cwd: String, count: Int }

    func save() {
        guard let cache else { return }
        let cut = UInt32(Date().timeIntervalSince1970 - Ledger.keep)
        var head = Head(), body = Data()
        for (p, b) in books where b.mtime > Double(cut) {
            b.entries.removeAll { $0.t < cut }
            head.files.append(FileRow(path: p, size: b.size, mtime: b.mtime, offset: b.offset, tools: b.tools, out: b.out, cwd: b.cwd, count: b.entries.count))
            b.entries.withUnsafeBytes { body.append(contentsOf: $0) }
        }
        books = books.filter { $0.value.mtime > Double(cut) }
        guard var d = try? JSONEncoder().encode(head) else { return }
        d.append(10); d.append(body)
        try? FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: cache, options: .atomic)
        savedAt = Date(); unsaved = false
    }

    func load() {
        guard let cache, let d = try? Data(contentsOf: cache), let nl = d.firstIndex(of: 10),
              let head = try? JSONDecoder().decode(Head.self, from: d[..<nl]), head.version == 1 else { return }
        let size = MemoryLayout<Entry>.stride
        guard head.files.allSatisfy({ $0.count >= 0 }), d.count == nl + 1 + head.files.reduce(0, { $0 + $1.count }) * size else { return }
        var at = nl + 1
        for f in head.files {
            let b = Book()
            b.size = f.size; b.mtime = f.mtime; b.offset = f.offset; b.tools = f.tools; b.out = f.out; b.cwd = f.cwd
            b.entries = [Entry](unsafeUninitializedCapacity: f.count) { buf, n in
                if f.count > 0 { _ = d.copyBytes(to: UnsafeMutableRawBufferPointer(buf), from: at..<(at + f.count * size)) }
                n = f.count
            }
            at += f.count * size
            books[f.path] = b
        }
        savedAt = Date()                       // without a file the first pass is saved as soon as it ends
    }
    func saveNow() { q.sync { if self.unsaved { self.save() } } }
}
