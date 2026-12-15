import Foundation
import Darwin

enum WStatus: String { case running = "RUNNING", finished = "FINISHED", stopped = "STOPPED" }

struct WAction: Hashable { let time: Date; let words: String }

struct Worker: Identifiable, Equatable {
    let id: String
    let sessionId: String
    let session: String
    let desc: String
    let modelName: String
    let status: WStatus
    let started: Date?
    let lastAt: Date
    let tools: Int?              // nil until the ledger has counted the file
    let outTokens: Int?
    let context: Int
    let doing: String
    let lastText: String
    let actions: [WAction]
    let brief: String
    let result: String
    let path: String
}

struct Progress: Equatable { var read = 0, total = 0; var done: Bool { read >= total } }

final class Tracked {
    let id: String, path: String, sessionId: String, projectDir: String
    var desc = "", metaModel = "", metaRead = false
    var model = "", cwd = "", brief = ""
    var started: Date?, born: Date?
    var lastAt: Date?
    var done = false
    var handedBack = false          // its last call was SubagentHandback: the report is delivered, the worker is over
    var tools: Int?, out: Int?
    var headRead = false, tailRead = false, deep = false
    var context = 0
    var raw: [(time: Date, words: String)] = [], actions: [WAction] = []
    var lastFull = "", lastText = "", finalText = ""
    var offset: UInt64 = 0, size: UInt64 = 0
    var mtime = Date.distantPast
    init(path: String) {
        self.path = path
        id = Place.workerId(path)
        let s = Place.session(of: path)
        projectDir = s.dir; sessionId = s.id
    }
    var parentPath: String { projectDir + "/" + sessionId + ".jsonl" }
    func forget() { lastAt = nil; done = false; handedBack = false; context = 0; raw = []; lastFull = "" }
}

final class Scanner {
    static let shared = Scanner()
    let q = DispatchQueue(label: "workers.scan", qos: .userInitiated)
    let projects: String
    let sessionsDir: String
    let ledger: Ledger
    var tracked: [String: Tracked] = [:]          // by path
    var waiting: [(path: String, mtime: Date)] = []   // not read yet, the newest last
    var progress = Progress()
    var dirty = Set<String>(), ledgerDirty = Set<String>(), ledgerAt = Date.distantPast
    var needList = true, lastList = Date.distantPast
    var live: [String: (alive: Bool, name: String)] = [:]
    var liveRead = Date.distantPast
    var titles: [String: String] = [:]
    var notif: [String: (status: String, at: Date)] = [:]
    var parentOffset: [String: UInt64] = [:]
    var watchedParents = Set<String>(), parentsDirty = Set<String>()
    var horizonDays: Double = 1
    var watcher: Watcher?
    var timer: DispatchSourceTimer?
    var onUpdate: (([Worker], Progress) -> Void)?
    var lastPublished: [Worker] = [], lastProgress = Progress(), publishedAt = Date.distantPast
    var published = false                         // the first build is always published, even when it is empty
    var changed = true, lastBuild = Date.distantPast
    var firstList: TimeInterval?, complete: TimeInterval?     // seconds since the start, for the log and the tests
    let t0 = Date()

    static let staleAfter: TimeInterval = 30 * 60     // a worker silent this long while waiting for a tool is not running
    static let step = 256 << 10, deepStep = 8 << 20

    convenience init() {
        func real(_ p: String) -> String { ((Place.home + p) as NSString).resolvingSymlinksInPath }
        let caches = URL(fileURLWithPath: Place.home + "/Library/Caches/community.auroville.workers/ledger-1.bin")
        self.init(projects: real("/.claude/projects"), sessions: real("/.claude/sessions"), cache: caches)
    }
    init(projects: String, sessions: String, cache: URL?) {
        self.projects = projects; sessionsDir = sessions
        ledger = Ledger(projects: projects, cache: cache)
        ledger.onFile = { [weak self] path, tools, out in
            guard let self, Place.isWorker(path) else { return }
            self.q.async {
                guard let t = self.tracked[path], t.tools != tools || t.out != out else { return }
                t.tools = tools; t.out = out; self.changed = true
            }
        }
    }

    func start(watch: Bool = true) {
        q.async {
            if watch {
                self.watcher = Watcher(paths: [self.projects, self.sessionsDir], queue: self.q) { [weak self] paths, lost in
                    if lost { self?.needList = true }
                    self?.events(paths)
                }
            }
            self.tick()
        }
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + 1, repeating: 1.0, leeway: .milliseconds(250))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    func setHorizon(days: Double) {
        q.async { if days > self.horizonDays { self.horizonDays = days; self.needList = true; self.tick() } }
    }


    func events(_ paths: [String]) {
        for p in paths {
            if p.hasPrefix(sessionsDir) { liveRead = .distantPast; continue }
            if p.hasSuffix(".jsonl") { ledgerDirty.insert(p) }
            if p.contains("/subagents/agent-") {
                if p.hasSuffix(".jsonl") { dirty.insert(p); if tracked[p] == nil { add(p) } }
                else if p.hasSuffix(".meta.json") {
                    let j = String(p.dropLast(".meta.json".count)) + ".jsonl"
                    tracked[j]?.metaRead = false; dirty.insert(j)
                }
            } else if watchedParents.contains(p) {
                parentsDirty.insert(p)
            }
        }
    }

    func tick() {
        let now = Date()
        if now.timeIntervalSince(liveRead) > 10 { live = Place.live(sessionsDir); liveRead = now; changed = true }
        if needList || now.timeIntervalSince(lastList) > 600 { list(); lastList = now; needList = false; changed = true }
        let paths = dirty; dirty.removeAll()
        for p in paths { if let t = tracked[p], t.tailRead || !waiting.contains(where: { $0.path == p }) { if update(t) { changed = true } } }
        if !parentsDirty.isEmpty { changed = true }
        for p in parentsDirty { readParent(p) }
        parentsDirty.removeAll()
        if !ledgerDirty.isEmpty, now.timeIntervalSince(ledgerAt) > 3 { ledger.changed(Array(ledgerDirty)); ledgerDirty.removeAll(); ledgerAt = now }
        if !waiting.isEmpty { more() }
        else {
            if changed || now.timeIntervalSince(lastBuild) >= 5 { publish() }
            if complete == nil { deepen() }
        }
    }

    func more() {
        let until = Date().addingTimeInterval(firstList == nil ? 0.15 : 0.25)
        while let w = waiting.popLast() {
            if let t = tracked[w.path] { update(t) }
            progress.read += 1
            if Date() > until { break }
        }
        publish()
        if !waiting.isEmpty { q.async { self.waiting.isEmpty ? () : self.more() } } else { deepen() }
    }

    func deepen() {
        if complete == nil { complete = Date().timeIntervalSince(t0); NSLog("[Workers] all %d read after %.2f s", progress.total, complete!) }
        ledger.start()
        let next = tracked.values.filter { $0.tailRead && !$0.deep }.max { $0.mtime < $1.mtime }
        guard let t = next else { return }
        t.deep = true
        if t.raw.count < 20 || t.lastFull.isEmpty { tail(t, Scanner.deepStep) { t.raw.count >= 20 && !t.lastFull.isEmpty }; settle(t); changed = true }
        q.async { if self.waiting.isEmpty { self.deepen() } }
    }

    func publish() {
        changed = false; lastBuild = Date()
        let out = build(lastBuild)
        guard out != lastPublished || progress != lastProgress || !published else { return }
        if firstList == nil { firstList = Date().timeIntervalSince(t0); NSLog("[Workers] first list after %.2f s (%d of %d read)", firstList!, progress.read, progress.total) }
        lastPublished = out; lastProgress = progress; published = true
        let p = progress
        DispatchQueue.main.async { self.onUpdate?(out, p) }
    }


    func add(_ path: String) {
        guard tracked[path] == nil, let st = Bytes.info(path) else { return }
        guard Date().timeIntervalSince(st.mtime) < horizonDays * 86400 else { return }
        tracked[path] = Tracked(path: path)
        dirty.insert(path)
    }

    func list() {
        let cutoff = Date().addingTimeInterval(-horizonDays * 86400)
        var new: [(path: String, mtime: Date)] = []
        for path in Place.list(projects, sessions: false) {
            if tracked[path] != nil { dirty.insert(path); continue }
            guard let st = Bytes.info(path), st.mtime > cutoff else { continue }
            tracked[path] = Tracked(path: path)
            new.append((path, st.mtime))
        }
        waiting = (waiting + new).sorted { $0.mtime < $1.mtime }
        progress.total += new.count
        for (k, t) in tracked where t.mtime < cutoff && t.mtime != .distantPast { tracked[k] = nil }
    }


    @discardableResult
    func update(_ t: Tracked) -> Bool {
        guard let st = Bytes.info(t.path) else { return false }
        if !t.metaRead || t.desc.isEmpty {
            t.metaRead = true
            let m = Place.meta(t.path)
            if !m.desc.isEmpty { t.desc = m.desc }
            if !m.model.isEmpty { t.metaModel = m.model }
        }
        if st.size == t.size && st.mtime == t.mtime { return false }
        t.mtime = st.mtime; t.size = st.size; t.born = st.born
        if !t.headRead { readHead(t) }
        if !t.tailRead || st.size < t.offset || st.size - t.offset > UInt64(Scanner.deepStep) {
            t.tailRead = true
            tail(t, Scanner.deepStep) { t.lastAt != nil && !(t.raw.isEmpty && t.lastFull.isEmpty) }
        } else if st.size > t.offset, let f = RawFile(t.path) {
            let n = Int(st.size - t.offset)
            let buf = UnsafeMutableRawPointer.allocate(byteCount: n, alignment: 16)
            defer { buf.deallocate() }
            let got = f.read(buf, n, at: t.offset)
            t.offset += UInt64(Bytes.lines(UnsafeRawBufferPointer(start: buf, count: got)) { handle(t, $0) })
        }
        settle(t)
        return true
    }

    func tail(_ t: Tracked, _ most: Int, _ enough: () -> Bool) {
        guard let f = RawFile(t.path) else { return }
        var n = Scanner.step
        while true {
            let from = t.size > UInt64(n) ? t.size - UInt64(n) : 0
            let len = Int(t.size - from)
            let buf = UnsafeMutableRawPointer.allocate(byteCount: max(1, len), alignment: 16)
            defer { buf.deallocate() }
            let got = f.read(buf, len, at: from)
            var b = UnsafeRawBufferPointer(start: buf, count: got), skipped = 0
            if from > 0 {                                        // begin at the first whole line
                guard let nl = memchr(buf, 10, got) else {
                    if n >= most { t.offset = from; return }
                    n *= 2; continue
                }
                skipped = UnsafeRawPointer(nl) - UnsafeRawPointer(buf) + 1
                b = UnsafeRawBufferPointer(rebasing: b[skipped...])
            }
            t.forget()
            t.offset = from + UInt64(skipped) + UInt64(Bytes.lines(b) { handle(t, $0) })
            if from == 0 || n >= most || enough() { return }
            n *= 2
        }
    }

    func handle(_ t: Tracked, _ line: UnsafeRawBufferPointer) {
        let head = UnsafeRawBufferPointer(rebasing: line.prefix(900))
        if Bytes.find("\"role\":\"assistant\"", in: head) != nil {
            if line.count <= Ledger.maxLine { autoreleasepool { parseAssistant(t, line) } }
        } else if Bytes.find("\"role\":\"user\"", in: head) != nil {
            if !t.handedBack { t.done = false }
            if t.lastAt != nil, line.count <= Ledger.maxLine, Bytes.find("\"role\":\"user\",\"content\":\"", in: head) != nil {
                let ts = Bytes.date(Bytes.json(line)?["timestamp"] as? String) ?? t.mtime
                t.raw.append((ts, "A new message from its session"))
            }
        }
    }

    func parseAssistant(_ t: Tracked, _ line: UnsafeRawBufferPointer) {
        guard let o = Bytes.json(line), let m = o["message"] as? [String: Any], (o["type"] as? String) == "assistant" else { return }   // not a saved request
        let ts = Bytes.date(o["timestamp"] as? String) ?? t.mtime
        t.lastAt = ts
        t.handedBack = false
        if let model = m["model"] as? String, !model.hasPrefix("<") { t.model = model }
        if let u = m["usage"] as? [String: Any] {
            t.context = ((u["input_tokens"] as? Int) ?? 0) + ((u["cache_read_input_tokens"] as? Int) ?? 0)
                + ((u["cache_creation_input_tokens"] as? Int) ?? 0)
        }
        for b in (m["content"] as? [[String: Any]]) ?? [] {
            switch b["type"] as? String {
            case "tool_use":
                if (b["name"] as? String) == "SubagentHandback" {
                    t.handedBack = true
                    if let msg = (b["input"] as? [String: Any])?["message"] as? String { t.lastFull = msg }
                }
                t.raw.append((ts, Words.tool(b["name"] as? String ?? "a tool", b["input"] as? [String: Any] ?? [:])))
            case "text":
                if let s = b["text"] as? String, s.utf8.contains(where: { $0 > 32 }) { t.lastFull = s }
            default: break
            }
        }
        if let stop = m["stop_reason"] as? String { t.done = (stop == "end_turn" || stop == "refusal" || t.handedBack) }
    }

    func settle(_ t: Tracked) {
        if t.raw.count > 20 { t.raw.removeFirst(t.raw.count - 20) }
        t.actions = t.raw.map { WAction(time: $0.time, words: Mask.clean(Words.clip($0.words, 300))) }
        t.lastText = Mask.clean(Words.firstLine(t.lastFull))
        t.finalText = t.done ? Mask.clean(Words.lines(t.lastFull, 10)) : ""
    }

    func readHead(_ t: Tracked) {
        guard t.size > 0, let f = RawFile(t.path) else { return }
        var n = 64 << 10
        while true {
            let buf = UnsafeMutableRawPointer.allocate(byteCount: n, alignment: 16)
            defer { buf.deallocate() }
            let got = f.read(buf, n, at: 0)
            if let nl = memchr(buf, 10, got) {
                t.headRead = true
                guard let o = Bytes.json(UnsafeRawBufferPointer(start: buf, count: UnsafeRawPointer(nl) - UnsafeRawPointer(buf))) else { return }
                t.started = Bytes.date(o["timestamp"] as? String)
                t.cwd = (o["cwd"] as? String) ?? ""
                if let m = o["message"] as? [String: Any] { t.brief = Mask.clean(Words.lines(Words.text(of: m["content"]), 8)) }
                return
            }
            if got < n { return }                                // the first line is still being written
            if n >= 4 << 20 { t.headRead = true; return }
            n *= 4
        }
    }


    static let notifRe = try! NSRegularExpression(pattern: #"<task-id>([0-9a-z]+)</task-id>(?:(?!</task-notification>).){0,900}?<status>([a-z_]+)</status>"#,
                                                  options: [.dotMatchesLineSeparators])
    static let tsRe = try! NSRegularExpression(pattern: #""timestamp":"([0-9T:.\-Z]+)""#)

    func readParent(_ path: String) {
        guard let st = Bytes.info(path) else { return }
        var off = parentOffset[path] ?? (st.size > (2 << 20) ? st.size - (2 << 20) : 0)
        if st.size < off { off = 0 }
        parentOffset[path] = off
        guard st.size > off, let f = RawFile(path) else { return }
        let cap: UInt64 = 8 << 20
        if st.size - off > cap { off = st.size - cap }
        let n = Int(st.size - off)
        let buf = UnsafeMutableRawPointer.allocate(byteCount: n, alignment: 16)
        defer { buf.deallocate() }
        let got = f.read(buf, n, at: off)
        let used = Bytes.lines(UnsafeRawBufferPointer(start: buf, count: got)) { line in
            guard Bytes.find("<task-notification>", in: line) != nil else { return }
            note(String(decoding: line, as: UTF8.self))
        }
        parentOffset[path] = off + UInt64(used == 0 && UInt64(got) == cap ? got : used)
    }

    func note(_ s: String) {
        let ns = s as NSString
        guard let tm = Scanner.tsRe.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)),
              let at = Bytes.date(ns.substring(with: tm.range(at: 1))) else { return }
        for m in Scanner.notifRe.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let id = ns.substring(with: m.range(at: 1)), status = ns.substring(with: m.range(at: 2))
            if let old = notif[id], old.at > at { continue }
            notif[id] = (status, at)
        }
    }


    func sessionName(_ t: Tracked) -> String {
        if let l = live[t.sessionId], !l.name.isEmpty { return Mask.clean(l.name) }
        if let n = titles[t.sessionId] { return n }
        let n = Place.title(dir: t.projectDir, id: t.sessionId, cwd: t.cwd)
        if !t.cwd.isEmpty { titles[t.sessionId] = n }
        return n
    }

    func status(_ t: Tracked, _ now: Date) -> WStatus {
        let last = t.lastAt ?? t.mtime
        if let n = notif[t.id], last <= n.at.addingTimeInterval(3) {
            if n.status == "killed" || n.status == "failed" || n.status == "stopped" { return .stopped }
            if n.status == "completed" && !t.done { return .finished }
        }
        if t.done { return .finished }
        let quiet = now.timeIntervalSince(t.mtime)
        let alive = live.isEmpty ? true : (live[t.sessionId]?.alive ?? (quiet < 120))
        return (alive && quiet < Scanner.staleAfter) ? .running : .stopped
    }

    func build(_ now: Date) -> [Worker] {
        var out: [Worker] = []
        let parents = Set(tracked.values.filter { $0.tailRead && !$0.done && now.timeIntervalSince($0.mtime) < 7200 }.map { $0.parentPath })
        for p in parents.subtracting(watchedParents) { readParent(p) }
        watchedParents = parents
        for t in tracked.values where t.tailRead && (t.started != nil || t.lastAt != nil) {
            let st = status(t, now)
            let model = t.model.isEmpty ? t.metaModel : t.model
            let doing = t.actions.last?.words ?? (t.lastText.isEmpty ? "Starting" : t.lastText)
            out.append(Worker(
                id: t.id, sessionId: t.sessionId, session: sessionName(t),
                desc: t.desc.isEmpty ? "Worker " + String(t.id.prefix(8)) : t.desc,
                modelName: Words.modelName(model), status: st,
                started: t.started ?? t.born, lastAt: t.lastAt ?? t.mtime,
                tools: t.tools, outTokens: t.out, context: t.context,
                doing: doing, lastText: t.lastText,
                actions: t.actions,
                brief: t.brief,
                result: st == .finished ? t.finalText : "",
                path: t.path))
        }
        out.sort { a, b in
            if (a.status == .running) != (b.status == .running) { return a.status == .running }
            return (a.started ?? a.lastAt) > (b.started ?? b.lastAt)
        }
        return out
    }


    func dump(days: Double = 1, print out: Bool = true) -> [Worker] {
        let end = DispatchSemaphore(value: 0)
        var files = 0
        ledger.onProgress = { d, n in if d >= n { files = n; self.q.async { end.signal() } } }
        horizonDays = days
        start(watch: false)
        end.wait()
        let all = Date().timeIntervalSince(t0)
        let ws = q.sync { build(Date()) }
        guard out else { return ws }
        let run = ws.filter { $0.status == .running }
        let day = Calendar.current.startOfDay(for: Date())
        print("\(run.count) workers running \u{00B7} \(ws.filter { $0.status == .finished && $0.lastAt >= day }.count) finished today")
        print(String(format: "first list %.2f s \u{00B7} all %d workers %.2f s \u{00B7} totals (%d new files) %.2f s", firstList ?? -1, progress.total, complete ?? -1, files, all))
        for w in ws {
            print("\(w.status.rawValue.padding(toLength: 9, withPad: " ", startingAt: 0)) \(w.modelName.padding(toLength: 7, withPad: " ", startingAt: 0)) \(w.id)  \(w.desc)  [\(w.session)]")
            print("          tools \(w.tools.map(String.init) ?? "?")  out \(w.outTokens.map(String.init) ?? "?")  now: \(w.doing)")
        }
        return ws
    }
}

final class Watcher {
    private var stream: FSEventStreamRef?
    let onPaths: ([String], Bool) -> Void
    init(paths: [String], queue: DispatchQueue, onPaths: @escaping ([String], Bool) -> Void) {
        self.onPaths = onPaths
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                       retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, n, paths, flags, _ in
            guard let info else { return }
            let me = Unmanaged<Watcher>.fromOpaque(info).takeUnretainedValue()
            let arr = (unsafeBitCast(paths, to: NSArray.self) as? [String]) ?? []
            let bad = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped)
            me.onPaths(arr, (0..<n).contains { flags[$0] & bad != 0 })
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
        stream = FSEventStreamCreate(kCFAllocatorDefault, cb, &ctx, paths as CFArray,
                                     FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5, flags)
        if let s = stream { FSEventStreamSetDispatchQueue(s, queue); FSEventStreamStart(s) }
    }
    deinit { if let s = stream { FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s) } }
}
