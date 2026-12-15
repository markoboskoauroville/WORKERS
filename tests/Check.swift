import Foundation
import Darwin

struct Dice: RandomNumberGenerator {          // the same numbers in every run
    var s: UInt64
    mutating func next() -> UInt64 { s &+= 0x9E3779B97F4A7C15; var z = s; z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB; return z ^ (z >> 31) }
}

@main
enum Check {
    static var failed = 0
    static func expect(_ ok: Bool, _ what: String) { print((ok ? "ok    " : "FAIL  ") + what); if !ok { failed += 1 } }
    static let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("workers-check").path
    static var dice = Dice(s: 7)
    static let models = ["x-opus-5", "x-sonnet-5", "x-fable-5", "x-haiku-5"]
    static let filler = String(repeating: "Invented text with some words, \u{00E9}\u{0161} and \\\"quotes\\\".\\n", count: 1200)

    static func stamp(_ d: Date) -> String { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f.string(from: d) }

    static func user(_ at: Date, _ size: Int) -> String {
        "{\"parentUuid\":null,\"message\":{\"role\":\"user\",\"content\":[{\"type\":\"tool_result\",\"content\":\"\(filler.prefix(min(size, 40000)))\(String(repeating: "A", count: max(0, size - 40000)))\"}]},\"type\":\"user\",\"timestamp\":\"\(stamp(at))\"}\n"
    }
    static func reply(_ at: Date, _ id: String, _ model: String, _ u: [Int], _ block: String, stop: String = "tool_use") -> String {
        "{\"parentUuid\":\"p\",\"message\":{\"model\":\"\(model)\",\"id\":\"\(id)\",\"type\":\"message\",\"role\":\"assistant\",\"content\":[\(block)],\"stop_reason\":\"\(stop)\",\"usage\":{\"input_tokens\":\(u[0]),\"cache_creation_input_tokens\":\(u[1]),\"cache_read_input_tokens\":\(u[2]),\"output_tokens\":\(u[3])}},\"type\":\"assistant\",\"cwd\":\"/tmp/demo\",\"timestamp\":\"\(stamp(at))\"}\n"
    }
    static func tool(_ n: Int) -> String { "{\"type\":\"tool_use\",\"id\":\"t\",\"name\":\"Bash\",\"input\":{\"command\":\"true\",\"description\":\"Step \(n)\"}}" }
    static func text(_ s: String) -> String { "{\"type\":\"text\",\"text\":\"\(s)\"}" }

    static func write(_ path: String, bytes: Int, end: Date, finished: Bool, shared: [String] = []) {
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: path, contents: nil)
        let h = FileHandle(forWritingAtPath: path)!
        var at = end.addingTimeInterval(-Double(bytes) / 2000 - 600), n = 0, size = 0
        func put(_ s: String) { let d = Data(s.utf8); h.write(d); size += d.count }
        put("{\"message\":{\"role\":\"user\",\"content\":\"# The brief\\n\\nBuild the demo.\\n\(filler)\"},\"type\":\"user\",\"cwd\":\"/tmp/demo\",\"timestamp\":\"\(stamp(at))\"}\n")
        for s in shared { put(s) }
        while size < bytes {
            n += 1; at = at.addingTimeInterval(Double.random(in: 1...20, using: &dice))
            let id = "m-\((path as NSString).lastPathComponent)-\(n)", model = models.randomElement(using: &dice)!
            let u = [Int.random(in: 1...9, using: &dice), Int.random(in: 0...9000, using: &dice), Int.random(in: 0...200_000, using: &dice), Int.random(in: 1...3000, using: &dice)]
            for k in 0..<Int.random(in: 1...3, using: &dice) { put(reply(at, id, model, k == 0 ? [u[0], u[1], u[2], max(1, u[3] - 5)] : u, k == 0 ? text("Working on part \(n).") : tool(n))) }
            if n % 40 == 0 { put(reply(at, "s\(n)", "<synthetic>", [9, 9, 9, 9], text("no"))) }
            if n % 25 == 0 {            // a saved request: whole old conversation inside, must not be counted
                put("{\"type\":\"api-request-blob\",\"message\":{\"role\":\"assistant\",\"content\":[\(tool(999)),\(text("WRONG"))]},\"old\":{\"type\":\"assistant\",\"usage\":{\"output_tokens\":999999}}}\n")
            }
            let big = n % 30 == 0 ? Int.random(in: 1_000_000...3_000_000, using: &dice) : Int.random(in: 200...60_000, using: &dice)
            put(user(at, big))
        }
        if finished { put(reply(end, "end-\(path.hashValue)", models[0], [1, 2, 3, 4], text("All done.\\nSecond line."), stop: "end_turn")) }
        else { put(reply(end, "last-" + (path as NSString).lastPathComponent, models[1], [1, 2, 3, 4], tool(777))) }
        h.closeFile()
        touch(path, end)
    }
    static func touch(_ path: String, _ d: Date) { try! FileManager.default.setAttributes([.modificationDate: d], ofItemAtPath: path) }

    struct Truth { var sums: [String: [Int]] = [:]; var tools: [String: Int] = [:]; var out: [String: Int] = [:] }
    static func truth(_ from: Date, _ to: Date) -> Truth {
        var t = Truth(), ids: [String: (Date, String, [Int])] = [:]
        let e = FileManager.default.enumerator(atPath: root + "/projects")!
        while let f = e.nextObject() as? String {
            guard f.hasSuffix(".jsonl") else { continue }
            let p = root + "/projects/" + f
            var tools = 0, mine: [String: Int] = [:]
            let d = try! Data(contentsOf: URL(fileURLWithPath: p), options: .mappedIfSafe)
            for line in d.split(separator: 10) {
                autoreleasepool {
                    guard let o = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any], o["type"] as? String == "assistant",
                          let m = o["message"] as? [String: Any] else { return }
                    tools += (m["content"] as! [[String: Any]]).filter { $0["type"] as? String == "tool_use" }.count
                    let model = m["model"] as! String, id = m["id"] as! String, u = m["usage"] as! [String: Int]
                    if model == "<synthetic>" { return }
                    let v = [u["input_tokens"]! + u["cache_creation_input_tokens"]!, u["output_tokens"]!, u["cache_read_input_tokens"]!]
                    let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                    let at = f.date(from: o["timestamp"] as! String)!
                    if let old = ids[id] { ids[id] = (min(old.0, at), model, zip(old.2, v).map { max($0, $1) }) } else { ids[id] = (at, model, v) }
                    mine[id] = max(mine[id] ?? 0, v[1])
                }
            }
            t.tools[p] = tools; t.out[p] = mine.values.reduce(0, +)
        }
        for (_, v) in ids where Int(v.0.timeIntervalSince1970) >= Int(from.timeIntervalSince1970) && v.0 < to {
            let k = Words.modelName(v.1)
            t.sums[k] = zip(t.sums[k] ?? [0, 0, 0], v.2).map { $0 + $1 }
        }
        return t
    }
    static func compare(_ l: Ledger, _ span: Span, _ now: Date, _ what: String) {
        let r = l.q.sync { l.report(span, now: now) }
        let t = truth(r.start, r.end)
        var same = true
        for m in Model.allCases {
            let a = r.models[Int(m.rawValue)], b = t.sums[m.name] ?? [0, 0, 0]
            if [a.input, a.output, a.cacheRead] != b { same = false; print("      \(m.name): \(a) against \(b)") }
        }
        expect(same && r.sum.output > 0, "\(what): tokens by model equal to the slow reader (\(span.rawValue), output \(r.sum.output))")
        expect(r.buckets.reduce(0) { $0 + $1.total } == r.sum.new && r.rows.reduce(0) { $0 + $1.sum.new } == r.sum.new, "\(what): columns and rows add up (\(span.rawValue))")
        let files = l.q.sync { l.books.mapValues { ($0.tools, $0.out) } }
        expect(files.allSatisfy { t.tools[$0.key] == $0.value.0 && t.out[$0.key] == $0.value.1 }, "\(what): tools and output of each of \(files.count) files")
    }

    static func scan(_ cache: String? = nil) -> (Scanner, [Worker], Double) {
        let s = Scanner(projects: root + "/projects", sessions: root + "/sessions", cache: cache.map { URL(fileURLWithPath: $0) })
        let t = Date()
        let ws = s.dump(print: false)
        s.timer?.cancel()
        return (s, ws, Date().timeIntervalSince(t))
    }

    static func main() {
        try? FileManager.default.removeItem(atPath: root)
        try! FileManager.default.createDirectory(atPath: root + "/sessions", withIntermediateDirectories: true)
        let now = Date()
        try! "{\"pid\":\(getpid()),\"sessionId\":\"live-session\",\"name\":\"Demo session\"}".write(toFile: root + "/sessions/1.json", atomically: true, encoding: .utf8)
        var total = 0
        let common = [reply(now.addingTimeInterval(-4000), "shared-1", models[0], [5, 50, 500, 77], tool(1)), reply(now.addingTimeInterval(-3990), "shared-2", models[2], [5, 50, 500, 88], tool(2))]
        for i in 0..<12 { write(root + "/projects/p/live-session/subagents/agent-run\(i).jsonl", bytes: 6_000_000, end: now.addingTimeInterval(-Double(i) * 30), finished: false, shared: i < 2 ? common : []); total += 6 }
        for i in 0..<40 { write(root + "/projects/p/live-session/subagents/agent-fin\(i).jsonl", bytes: 2_000_000, end: now.addingTimeInterval(-600 - Double(i) * 200), finished: true); total += 2 }
        for i in 0..<60 { write(root + "/projects/q/old\(i % 6)/subagents/agent-old\(i).jsonl", bytes: 1_000_000, end: now.addingTimeInterval(-86400 * 1.2 - Double(i) * 3600), finished: true); total += 1 }
        write(root + "/projects/p/live-session.jsonl", bytes: 300_000_000, end: now, finished: false); total += 300
        try! "{\"description\":\"Demo worker\",\"model\":\"opus\"}".write(toFile: root + "/projects/p/live-session/subagents/agent-run0.meta.json", atomically: true, encoding: .utf8)
        let h = FileHandle(forWritingAtPath: root + "/projects/p/live-session.jsonl")!
        h.seekToEndOfFile()
        h.write(Data("{\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":\"<task-notification>\\n<task-id>run11</task-id>\\n<status>killed</status>\\n</task-notification>\"},\"timestamp\":\"\(stamp(now))\"}\n".utf8))
        h.closeFile()
        print("invented data: \(total) MB, \(ProcessInfo.processInfo.activeProcessorCount) processors")

        let (s, ws, all) = scan(root + "/cache.bin")
        print(String(format: "TIME  first list %.3f s, all cards %.3f s, all totals %.2f s", s.firstList!, s.complete!, all))
        expect(s.firstList! < 1, "the first list within 1 s")
        expect(ws.filter { $0.status == .running }.count == 11, "11 running")
        expect(ws.filter { $0.status == .finished }.count == 40, "40 finished in the day")
        expect(ws.first { $0.id == "run11" }?.status == .stopped, "the killed one is stopped")
        let w = ws.first { $0.id == "run0" }!
        expect(w.desc == "Demo worker" && w.session == "Demo session" && w.doing == "Bash: Step 777" && w.actions.count == 20 && w.brief.hasPrefix("The brief"), "a card has its name, session, action, 20 actions and brief")
        expect(ws.first { $0.id == "fin0" }?.result == "All done.\nSecond line.", "a finished one has its result")
        expect(ws.allSatisfy { !$0.lastText.contains("WRONG") && !$0.actions.contains { $0.words.contains("999") } }, "saved requests are not shown as actions")
        compare(s.ledger, .week, now, "first count")
        compare(s.ledger, .day, now, "first count")
        compare(s.ledger, .session, now, "first count")

        s.ledger.q.sync { s.ledger.save() }
        let p = root + "/projects/p/live-session/subagents/agent-run0.jsonl"
        let add = reply(now, "grow", models[2], [1, 2, 3, 4000], tool(888)) + user(now, 2_500_000) + reply(now, "grow", models[2], [1, 2, 3, 4001], tool(889))
        let bytes = Array(add.utf8), cut = bytes.count - 200
        for part in [Data(bytes[..<cut]), Data(bytes[cut...])] {
            let h = FileHandle(forWritingAtPath: p)!; h.seekToEndOfFile(); h.write(part); h.closeFile()
            s.ledger.q.sync { _ = s.ledger.scan(p) }
            s.q.sync { _ = s.update(s.tracked[p]!) }
        }
        expect(s.q.sync { s.tracked[p]!.actions.last?.words } == "Bash: Step 889", "the card follows a growing file")
        compare(s.ledger, .day, now, "after growing")

        let (s2, _, again) = scan(root + "/cache.bin")
        print(String(format: "TIME  second start: first list %.3f s, totals %.2f s", s2.firstList!, again))
        expect(s2.ledger.q.sync { s2.ledger.total } == 1, "only the grown file is counted again")
        compare(s2.ledger, .week, now, "from the disk")

        var busy: [Process] = []
        for _ in 0..<(ProcessInfo.processInfo.activeProcessorCount * 8) { let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/yes"); p.standardOutput = FileHandle.nullDevice; try? p.run(); busy.append(p) }
        usleep(500_000)
        let (s3, _, loaded) = scan()
        busy.forEach { $0.terminate() }
        print(String(format: "TIME  with 8 busy programs per processor: first list %.3f s, all cards %.3f s, totals %.2f s", s3.firstList!, s3.complete!, loaded))
        expect(s3.firstList! < 3, "the first list within 3 s on a loaded Mac")
        var ru = rusage(); getrusage(RUSAGE_SELF, &ru)

        func rep(_ at: Double, _ body: String) -> (at: Date, limits: [Limit]) { Limits.parse(Data("{\"at\":\(at),\"rate_limits\":{\(body)}}".utf8))! }
        var b = LimitBook()
        for (at, body) in [(1000.0, "\"seven_day\":{\"used_percentage\":84,\"resets_at\":90000}"), (1005, "\"seven_day\":{\"used_percentage\":79,\"resets_at\":90000},\"seven_day_fable\":{\"used_percentage\":12.5,\"resets_at\":90000}")] { let r = rep(at, body); b.take(r.at, r.limits) }
        expect(b.limits()["seven_day"]?.percent == 84 && b.limits()["seven_day_fable"]?.percent == 12.5 && b.limits()["five_hour"] == nil, "an idle session's older number does not win; a missing limit stays missing")
        var r = rep(1100, "\"seven_day\":{\"used_percentage\":1,\"resets_at\":694800}"); b.take(r.at, r.limits)
        r = rep(1110, "\"seven_day\":{\"used_percentage\":84,\"resets_at\":90000}"); b.take(r.at, r.limits)
        expect(b.limits()["seven_day"]?.percent == 1, "after a reset the new window wins")
        r = rep(2000, "\"seven_day\":{\"used_percentage\":0,\"resets_at\":694800}"); b.take(r.at, r.limits)
        expect(b.limits()["seven_day"]?.percent == 0, "a number older than 10 minutes is dropped")
        expect(Limits.parse(Data("{}".utf8)) == nil && Limits.parse(Data("{\"at\":5}".utf8))?.limits.isEmpty == true, "an empty report gives no limits")
        expect(Bytes.time("2026-12-15T13:52:04.123Z").map { abs($0 - 1797342724.123) < 0.001 } == true && Bytes.time("2024-02-29T00:00:00Z") == 1709164800 && Bytes.time("x") == nil, "time stamps")

        func gv(_ body: String, at: Double = 1000, now: Double = 1010) -> GuardView {
            GuardView.make(Data("{\"at\":\(at),\(body)}".utf8), now: Date(timeIntervalSince1970: now))
        }
        let lm = "\"limits\":{\"disk_warn\":60,\"disk_pause\":40,\"disk_stop\":25,\"swap_warn\":12,\"swap_pause\":24,\"swap_stop\":30}"
        func g(_ disk: String, _ ext: String, _ swap: String, _ pr: String, _ level: String, _ jobs: String = "[]", _ top: String = "[[6.6,\"Resolve\"]]") -> GuardView {
            gv("\"disk\":\(disk),\"ext\":\(ext),\"swap\":\(swap),\"pressure\":\"\(pr)\",\"level\":\"\(level)\",\"jobs\":\(jobs),\"top\":\(top),\(lm)")
        }
        let fine = g("200", "381.5", "2", "normal", "ok")
        expect(fine.tone == .ok && !fine.down && fine.sentence == "Room for one more heavy job." && fine.cells.map { $0.tone } == [.ok, .ok, .ok] && fine.cells[0].value == "normal", "guard: fine")
        let one = g("200", "381.5", "2", "normal", "ok", "[{\"name\":\"room X\",\"mem\":1.5,\"now\":1.1,\"frozen\":false}]")
        expect(one.sentence == "One heavy job is running: room X. Wait before starting another." && one.jobs == [.init(name: "room X", now: 1.1, declared: 1.5, frozen: false)], "guard: a heavy job running")
        let wn = g("49.7", "381.5", "12.6", "warn", "warn")
        expect(wn.tone == .warn && wn.cells[0].tone == .warn && wn.cells[1].tone == .warn && wn.cells[1].value == "49 GB free" && wn.sentence == "The Mac disk is getting full: 49 GB free.", "guard: warn")
        let wm = g("200", "381.5", "12.6", "warn", "warn")
        expect(wm.sentence == "The Mac is short of memory: 12.6 GB is on disk. Resolve uses the most.", "guard: memory warn names the biggest program")
        let pa = g("39", "381.5", "5", "normal", "pause", "[{\"name\":\"j\",\"mem\":2,\"now\":0.5,\"frozen\":true}]")
        expect(pa.tone == .pause && pa.cells[1].tone == .pause && pa.sentence == "Our jobs are frozen until there is room again." && pa.jobs[0].frozen, "guard: pause")
        let st = g("20", "381.5", "31", "critical", "stop")
        expect(st.tone == .stop && st.cells[0].tone == .stop && st.cells[0].value == "full" && st.cells[1].tone == .stop && st.sentence == "The Mac is at its limit. Close Resolve if you don't need it.", "guard: stop")
        expect(g("200", "381.5", "2", "critical", "ok").cells[0].tone == .stop, "guard: critical pressure is red even when the level says ok")
        expect(g("200", "381.5", "2", "normal", "stop").tone == .stop && g("200", "381.5", "2", "normal", "stop").sentence.hasPrefix("The Mac is at its limit"), "guard: the file's level counts")
        let ne = g("200", "null", "2", "normal", "ok")
        expect(ne.cells[2].value == "not connected" && ne.cells[2].muted && ne.tone == .ok, "guard: drive not connected is not an alarm")
        let old = GuardView.make(Data("{\"at\":1000,\"disk\":200,\"ext\":null,\"swap\":1,\"pressure\":\"normal\",\"level\":\"ok\",\"jobs\":[],\"top\":[]}".utf8), now: Date(timeIntervalSince1970: 1061))
        expect(old.down && old.cells.isEmpty && old.sentence == "The guard isn't running" && old.tone == .stop, "guard: older than 60 s shows no numbers")
        expect(!gv("\"disk\":200,\"swap\":1", at: 1000, now: 1060).down, "guard: 60 s is still current")
        let miss = GuardView.make(nil, now: Date())
        expect(miss.down && miss.sentence == "The guard isn't running" && miss.cells.isEmpty, "guard: missing file")
        let bad = GuardView.make(Data("{\"at\": 12".utf8), now: Date())
        expect(bad.down && bad.cells.isEmpty && GuardView.make(Data("[]".utf8), now: Date()).down && GuardView.make(Data("{}".utf8), now: Date()).down, "guard: broken JSON")
        expect(gv("\"swap\":1").cells[1].value == "unknown" && !gv("\"swap\":1").down, "guard: a field missing does not crash")

        try? FileManager.default.removeItem(atPath: root)
        print(failed == 0 ? "ALL OK" : "\(failed) FAILED")
        exit(failed == 0 ? 0 : 1)
    }
}
