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
    let tools: Int
    let toolsPartial: Bool
    let outTokens: Int
    let context: Int
    let doing: String
    let lastText: String
    let actions: [WAction]
    let brief: String
    let result: String
    let path: String
}

final class Tracked {
    let id: String, path: String, sessionId: String, projectDir: String
    var desc = "", metaModel = "", metaRead = false
    var model = "", cwd = ""
    var started: Date?
    var lastAt: Date?
    var done = false
    var handedBack = false          // its last call was SubagentHandback: the report is delivered, the worker is over
    var tools = 0
    var partial = false, skipPartialLine = false, headRead = false
    var outByMsg: [String: Int] = [:]
    var context = 0
    var actions: [WAction] = []
    var lastText = "", lastFull = "", finalText = "", brief = ""
    var offset: UInt64 = 0, size: UInt64 = 0
    var carry = Data()
    var mtime = Date.distantPast
    init(path: String) {
        self.path = path
        let file = (path as NSString).lastPathComponent                     // agent-<id>.jsonl
        id = String(file.dropFirst("agent-".count).dropLast(".jsonl".count))
        let sessionDir = ((path as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
        sessionId = (sessionDir as NSString).lastPathComponent
        projectDir = (sessionDir as NSString).deletingLastPathComponent
    }
    var parentPath: String { projectDir + "/" + sessionId + ".jsonl" }
    var metaPath: String { String(path.dropLast(".jsonl".count)) + ".meta.json" }
}

final class Scanner {
    static let shared = Scanner()
    let q = DispatchQueue(label: "workers.scan", qos: .utility)
    let projects: String
    let sessionsDir: String
    var tracked: [String: Tracked] = [:]          // by path
    var dirty = Set<String>()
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
    var onUpdate: (([Worker]) -> Void)?
    var lastPublished: [Worker] = []
    var published = false                         // the first build is always published, even when it is empty
    var changed = true, lastBuild = Date.distantPast

    static let staleAfter: TimeInterval = 30 * 60     // a worker silent this long while waiting for a tool is not running

    init() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        projects = ((home + "/.claude/projects") as NSString).resolvingSymlinksInPath
        sessionsDir = ((home + "/.claude/sessions") as NSString).resolvingSymlinksInPath
    }

    func start() {
        q.async {
            self.watcher = Watcher(paths: [self.projects, self.sessionsDir], queue: self.q) { [weak self] paths in self?.events(paths) }
            self.tick()
        }
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + 1, repeating: 1.0, leeway: .milliseconds(250))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    func setHorizon(days: Double) {
        q.async { if days > self.horizonDays { self.horizonDays = days; self.needList = true } }
    }


    func events(_ paths: [String]) {
        for p in paths {
            if p.contains("/subagents/agent-") {
                if p.hasSuffix(".jsonl") { dirty.insert(p); if tracked[p] == nil { add(p) } }
                else if p.hasSuffix(".meta.json") {
                    let j = String(p.dropLast(".meta.json".count)) + ".jsonl"
                    tracked[j]?.metaRead = false; dirty.insert(j)
                }
            } else if p.hasPrefix(sessionsDir) {
                liveRead = .distantPast
            } else if watchedParents.contains(p) {
                parentsDirty.insert(p)
            }
        }
    }

    func tick() {
        let now = Date()
        if now.timeIntervalSince(liveRead) > 10 { readLive(); liveRead = now }
        if needList || now.timeIntervalSince(lastList) > 60 { list(); lastList = now; needList = false }
        let paths = dirty; dirty.removeAll()
        for p in paths { if let t = tracked[p] { if update(t) { changed = true } } }
        if !parentsDirty.isEmpty { changed = true }
        for p in parentsDirty { readParent(p) }
        parentsDirty.removeAll()
        guard changed || now.timeIntervalSince(lastBuild) >= 5 else { return }
        changed = false; lastBuild = now
        let out = build(now)
        if out != lastPublished || !published {
            lastPublished = out; published = true
            DispatchQueue.main.async { self.onUpdate?(out) }
        }
    }


    func add(_ path: String) {
        guard tracked[path] == nil, let st = Scanner.stat(path) else { return }
        guard Date().timeIntervalSince(st.mtime) < horizonDays * 86400 else { return }
        tracked[path] = Tracked(path: path)
        dirty.insert(path)
    }

    func list() {
        let fm = FileManager.default
        guard let projs = try? fm.contentsOfDirectory(atPath: projects) else { return }
        for p in projs where !p.hasPrefix(".") {
            let pdir = projects + "/" + p
            guard let entries = try? fm.contentsOfDirectory(atPath: pdir) else { continue }
            for s in entries where !s.hasSuffix(".jsonl") && !s.hasPrefix(".") {
                let sub = pdir + "/" + s + "/subagents"
                guard let files = try? fm.contentsOfDirectory(atPath: sub) else { continue }
                for f in files where f.hasPrefix("agent-") && f.hasSuffix(".jsonl") {
                    let path = sub + "/" + f
                    if tracked[path] == nil { add(path) } else { dirty.insert(path) }
                }
            }
        }
        let cutoff = Date().addingTimeInterval(-horizonDays * 86400)
        for (k, t) in tracked where t.mtime < cutoff && t.mtime != .distantPast { tracked[k] = nil }
    }

    func readLive() {
        changed = true
        var m: [String: (alive: Bool, name: String)] = [:]
        let files = (try? FileManager.default.contentsOfDirectory(atPath: sessionsDir)) ?? []
        for f in files where f.hasSuffix(".json") {
            guard let d = FileManager.default.contents(atPath: sessionsDir + "/" + f),
                  let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let sid = o["sessionId"] as? String else { continue }
            let pid = (o["pid"] as? Int).map { Int32($0) } ?? 0
            let alive = pid > 0 && (kill(pid, 0) == 0 || errno == EPERM)
            m[sid] = (alive, (o["name"] as? String) ?? "")
        }
        live = m
    }


    @discardableResult
    func update(_ t: Tracked) -> Bool {
        guard let st = Scanner.stat(t.path) else { return false }
        if !t.metaRead || t.desc.isEmpty { readMeta(t) }
        if st.size == t.size && st.mtime == t.mtime { return false }
        t.mtime = st.mtime
        if st.size < t.offset { t.offset = 0; t.carry = Data(); t.tools = 0; t.actions = []; t.outByMsg = [:]; t.partial = false }
        guard let fh = FileHandle(forReadingAtPath: t.path) else { return false }
        defer { try? fh.close() }
        if !t.headRead { readHead(t, fh); t.headRead = true }
        if t.offset == 0 {
            let cap: UInt64 = Date().timeIntervalSince(st.mtime) < 86400 ? (32 << 20) : (1 << 20)
            if st.size > cap { t.offset = st.size - cap; t.partial = true; t.skipPartialLine = true }
        }
        guard st.size > t.offset else { t.size = st.size; return true }
        do { try fh.seek(toOffset: t.offset) } catch { return false }
        guard let chunk = try? fh.read(upToCount: Int(st.size - t.offset)), !chunk.isEmpty else { return false }
        t.offset += UInt64(chunk.count)
        t.size = st.size
        var buf = t.carry
        buf.append(chunk)
        var start = buf.startIndex
        if t.skipPartialLine {
            if let nl = buf[start...].firstIndex(of: 10) { start = buf.index(after: nl) } else { start = buf.endIndex }
            t.skipPartialLine = false
        }
        while let nl = buf[start...].firstIndex(of: 10) {
            if nl > start { handle(t, buf[start..<nl]) }
            start = buf.index(after: nl)
        }
        t.carry = Data(buf[start...])
        return true
    }

    static let roleAssistant = Data("\"role\":\"assistant\"".utf8)
    static let roleUser = Data("\"role\":\"user\"".utf8)
    static let userText = Data("\"role\":\"user\",\"content\":\"".utf8)

    func handle(_ t: Tracked, _ line: Data) {
        let head = Data(line.prefix(900))
        if head.range(of: Scanner.roleAssistant) != nil {
            parseAssistant(t, line)
        } else if head.range(of: Scanner.roleUser) != nil {
            if !t.handedBack { t.done = false }
            if head.range(of: Scanner.userText) != nil, t.lastAt != nil {
                let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any]
                let ts = Scanner.date(o?["timestamp"] as? String) ?? t.mtime
                t.actions.append(WAction(time: ts, words: "A new message from its session"))
                trimActions(t)
            }
        }
    }

    func parseAssistant(_ t: Tracked, _ line: Data) {
        guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let m = o["message"] as? [String: Any] else { return }
        let ts = Scanner.date(o["timestamp"] as? String) ?? t.mtime
        t.lastAt = ts
        t.handedBack = false
        if t.started == nil { t.started = ts }
        if let model = m["model"] as? String, !model.hasPrefix("<") { t.model = model }
        if let id = m["id"] as? String, let u = m["usage"] as? [String: Any] {
            t.outByMsg[id] = (u["output_tokens"] as? Int) ?? 0
            t.context = ((u["input_tokens"] as? Int) ?? 0) + ((u["cache_read_input_tokens"] as? Int) ?? 0)
                + ((u["cache_creation_input_tokens"] as? Int) ?? 0)
        }
        for b in (m["content"] as? [[String: Any]]) ?? [] {
            switch b["type"] as? String {
            case "tool_use":
                t.tools += 1
                if (b["name"] as? String) == "SubagentHandback" {
                    t.handedBack = true
                    if let msg = (b["input"] as? [String: Any])?["message"] as? String { t.lastFull = msg }
                }
                let w = Words.tool(b["name"] as? String ?? "a tool", b["input"] as? [String: Any] ?? [:])
                t.actions.append(WAction(time: ts, words: Mask.clean(w)))
                trimActions(t)
            case "text":
                if let s = b["text"] as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    t.lastFull = s
                    t.lastText = Mask.clean(Words.firstLine(s))
                }
            default: break
            }
        }
        if let stop = m["stop_reason"] as? String {
            t.done = (stop == "end_turn" || stop == "refusal" || t.handedBack)
            if t.done { t.finalText = Mask.clean(Words.lines(t.lastFull, 10)) }
        }
    }

    func trimActions(_ t: Tracked) { if t.actions.count > 40 { t.actions.removeFirst(t.actions.count - 40) } }

    func readHead(_ t: Tracked, _ fh: FileHandle) {
        do { try fh.seek(toOffset: 0) } catch { return }
        guard let d = try? fh.read(upToCount: 512 * 1024), let nl = d.firstIndex(of: 10),
              let o = try? JSONSerialization.jsonObject(with: d[d.startIndex..<nl]) as? [String: Any] else { return }
        if let ts = Scanner.date(o["timestamp"] as? String) { t.started = ts }
        t.cwd = (o["cwd"] as? String) ?? ""
        if let m = o["message"] as? [String: Any] { t.brief = Mask.clean(Words.lines(Words.text(of: m["content"]), 8)) }
    }

    func readMeta(_ t: Tracked) {
        t.metaRead = true
        guard let d = FileManager.default.contents(atPath: t.metaPath),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
        t.desc = Mask.clean((o["description"] as? String) ?? t.desc)
        t.metaModel = (o["model"] as? String) ?? (o["pickedEffortModel"] as? String) ?? ""
    }


    static let notifTag = Data("<task-notification>".utf8)
    static let notifRe = try! NSRegularExpression(pattern: #"<task-id>([0-9a-z]+)</task-id>(?:(?!</task-notification>).){0,900}?<status>([a-z_]+)</status>"#,
                                                  options: [.dotMatchesLineSeparators])
    static let tsRe = try! NSRegularExpression(pattern: #""timestamp":"([0-9T:.\-Z]+)""#)

    func readParent(_ path: String) {
        guard let st = Scanner.stat(path) else { return }
        var off = parentOffset[path] ?? (st.size > (2 << 20) ? st.size - (2 << 20) : 0)
        if st.size < off { off = 0 }
        guard st.size > off, let fh = FileHandle(forReadingAtPath: path) else { parentOffset[path] = off; return }
        defer { try? fh.close() }
        do { try fh.seek(toOffset: off) } catch { return }
        guard let d = try? fh.read(upToCount: Int(min(st.size - off, 8 << 20))), let lastNL = d.lastIndex(of: 10) else {
            parentOffset[path] = off; return
        }
        let body = d[d.startIndex...lastNL]
        parentOffset[path] = off + UInt64(body.count)
        var start = body.startIndex
        while let nl = body[start...].firstIndex(of: 10) {
            let line = body[start..<nl]
            start = body.index(after: nl)
            guard line.range(of: Scanner.notifTag) != nil, let s = String(data: line, encoding: .utf8) else { continue }
            let ns = s as NSString
            guard let tm = Scanner.tsRe.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)),
                  let at = Scanner.date(ns.substring(with: tm.range(at: 1))) else { continue }
            for m in Scanner.notifRe.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
                let id = ns.substring(with: m.range(at: 1)), status = ns.substring(with: m.range(at: 2))
                if let old = notif[id], old.at > at { continue }
                notif[id] = (status, at)
            }
        }
    }


    func sessionName(_ t: Tracked) -> String {
        if let l = live[t.sessionId], !l.name.isEmpty { return Mask.clean(l.name) }
        if let n = titles[t.sessionId] { return n }
        var n = ""
        if let d = FileManager.default.contents(atPath: t.projectDir + "/" + t.sessionId + "/custom-title.json"),
           let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let c = o["customTitle"] as? String { n = c }
        if n.isEmpty { n = (t.cwd.isEmpty ? "session" : (t.cwd as NSString).lastPathComponent) + " · " + String(t.sessionId.prefix(8)) }
        n = Mask.clean(n)
        titles[t.sessionId] = n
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
        var parents = Set<String>()
        for t in tracked.values where t.started != nil || t.lastAt != nil {
            let st = status(t, now)
            if !t.done && now.timeIntervalSince(t.mtime) < 7200 { parents.insert(t.parentPath) }
            let model = t.model.isEmpty ? t.metaModel : t.model
            let doing = t.actions.last?.words ?? (t.lastText.isEmpty ? "Starting" : t.lastText)
            out.append(Worker(
                id: t.id, sessionId: t.sessionId, session: sessionName(t),
                desc: t.desc.isEmpty ? "Worker " + String(t.id.prefix(8)) : t.desc,
                modelName: Words.modelName(model), status: st,
                started: t.started, lastAt: t.lastAt ?? t.mtime,
                tools: t.tools, toolsPartial: t.partial,
                outTokens: t.outByMsg.values.reduce(0, +), context: t.context,
                doing: doing, lastText: t.lastText,
                actions: Array(t.actions.suffix(20)),
                brief: t.brief,
                result: st == .finished ? t.finalText : "",
                path: t.path))
        }
        for p in parents.subtracting(watchedParents) { readParent(p) }
        watchedParents = parents
        out.sort { a, b in
            if (a.status == .running) != (b.status == .running) { return a.status == .running }
            return (a.started ?? a.lastAt) > (b.started ?? b.lastAt)
        }
        return out
    }


    func dump() {
        let ws: [Worker] = q.sync {
            readLive(); list()
            for t in tracked.values { update(t) }
            _ = build(Date())                 // reads the parents
            return build(Date())
        }
        let run = ws.filter { $0.status == .running }
        let day = Calendar.current.startOfDay(for: Date())
        print("\(run.count) workers running · \(ws.filter { $0.status == .finished && $0.lastAt >= day }.count) finished today")
        for w in ws {
            print("\(w.status.rawValue.padding(toLength: 9, withPad: " ", startingAt: 0)) \(w.modelName.padding(toLength: 7, withPad: " ", startingAt: 0)) \(w.id)  \(w.desc)  [\(w.session)]")
            print("          tools \(w.tools)\(w.toolsPartial ? "+" : "")  out \(w.outTokens)  now: \(w.doing)")
        }
    }


    static func stat(_ p: String) -> (size: UInt64, mtime: Date)? {
        var s = Darwin.stat()
        guard posixStat(p, &s) == 0 else { return nil }
        let t = TimeInterval(s.st_mtimespec.tv_sec) + TimeInterval(s.st_mtimespec.tv_nsec) / 1e9
        return (UInt64(max(0, s.st_size)), Date(timeIntervalSince1970: t))
    }

    static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    static let isoPlain = ISO8601DateFormatter()
    static func date(_ s: String?) -> Date? {
        guard let s else { return nil }
        return iso.date(from: s) ?? isoPlain.date(from: s)
    }
}

private func posixStat(_ p: String, _ s: UnsafeMutablePointer<Darwin.stat>) -> Int32 { stat(p, s) }

final class Watcher {
    private var stream: FSEventStreamRef?
    let onPaths: ([String]) -> Void
    init(paths: [String], queue: DispatchQueue, onPaths: @escaping ([String]) -> Void) {
        self.onPaths = onPaths
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                       retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, _, paths, _, _ in
            guard let info else { return }
            let me = Unmanaged<Watcher>.fromOpaque(info).takeUnretainedValue()
            let arr = (unsafeBitCast(paths, to: NSArray.self) as? [String]) ?? []
            me.onPaths(arr)
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
        stream = FSEventStreamCreate(kCFAllocatorDefault, cb, &ctx, paths as CFArray,
                                     FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5, flags)
        if let s = stream { FSEventStreamSetDispatchQueue(s, queue); FSEventStreamStart(s) }
    }
    deinit { if let s = stream { FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s) } }
}
