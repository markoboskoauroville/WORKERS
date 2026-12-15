import Foundation
import Darwin

final class RawFile {
    let fd: Int32
    init?(_ path: String, noCache: Bool = false) {
        fd = Darwin.open(path, O_RDONLY | O_CLOEXEC)
        if fd < 0 { return nil }
        if noCache { _ = fcntl(fd, F_NOCACHE, 1) }
    }
    deinit { Darwin.close(fd) }
    func read(_ buf: UnsafeMutableRawPointer, _ n: Int, at off: UInt64) -> Int {
        var got = 0
        while got < n {
            let r = pread(fd, buf + got, n - got, off_t(off) + off_t(got))
            if r < 0 && errno == EINTR { continue }
            if r <= 0 { break }
            got += r
        }
        return got
    }
}

struct FileInfo { let size: UInt64, mtime: Date, born: Date }

private func posixStat(_ p: String, _ s: UnsafeMutablePointer<Darwin.stat>) -> Int32 { stat(p, s) }

enum Bytes {
    static func info(_ p: String) -> FileInfo? {
        var s = Darwin.stat()
        guard posixStat(p, &s) == 0 else { return nil }
        func d(_ t: timespec) -> Date { Date(timeIntervalSince1970: TimeInterval(t.tv_sec) + TimeInterval(t.tv_nsec) / 1e9) }
        return FileInfo(size: UInt64(max(0, s.st_size)), mtime: d(s.st_mtimespec), born: d(s.st_birthtimespec))
    }

    static func find(_ needle: StaticString, in b: UnsafeRawBufferPointer) -> Int? {
        guard let base = b.baseAddress, let hit = memmem(base, b.count, needle.utf8Start, needle.utf8CodeUnitCount) else { return nil }
        return UnsafeRawPointer(hit) - base
    }

    @discardableResult
    static func lines(_ b: UnsafeRawBufferPointer, _ line: (UnsafeRawBufferPointer) -> Void) -> Int {
        guard let base = b.baseAddress else { return 0 }
        var p = 0
        while p < b.count, let hit = memchr(base + p, 10, b.count - p) {
            let e = UnsafeRawPointer(hit) - base
            if e > p { line(UnsafeRawBufferPointer(start: base + p, count: e - p)) }
            p = e + 1
        }
        return p
    }

    static func json(_ b: UnsafeRawBufferPointer) -> [String: Any]? {
        guard let base = b.baseAddress, b.count > 1 else { return nil }
        let d = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base), count: b.count, deallocator: .none)
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }

    static func hash(_ s: String) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for c in s.utf8 { h = (h ^ UInt64(c)) &* 0x100000001b3 }
        return h
    }

    static func time(_ s: String) -> TimeInterval? {
        var s = s
        return s.withUTF8 { u -> TimeInterval? in
            guard u.count >= 20, u[4] == 45, u[7] == 45, u[10] == 84, u[13] == 58, u[16] == 58, u[u.count - 1] == 90 else { return nil }
            var ok = true
            func n(_ a: Int, _ k: Int) -> Int {
                var v = 0
                for i in a..<(a + k) { let c = Int(u[i]) - 48; if c < 0 || c > 9 { ok = false }; v = v * 10 + c }
                return v
            }
            let y0 = n(0, 4), m = n(5, 2), d = n(8, 2), hh = n(11, 2), mm = n(14, 2), ss = n(17, 2)
            var frac = 0.0
            if u.count > 21, u[19] == 46 { let k = min(6, u.count - 21); frac = Double(n(20, k)) / pow(10, Double(k)) }
            guard ok, (1...12).contains(m), (1...31).contains(d) else { return nil }
            let y = m <= 2 ? y0 - 1 : y0                         // days from the civil date
            let era = y / 400, yoe = y - era * 400
            let doy = (153 * (m > 2 ? m - 3 : m + 9) + 2) / 5 + d - 1
            let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
            let days = era * 146097 + doe - 719468
            return Double(days * 86400 + hh * 3600 + mm * 60 + ss) + frac
        }
    }
    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    static func date(_ s: String?) -> Date? {
        guard let s else { return nil }
        if let t = time(s) { return Date(timeIntervalSince1970: t) }
        return iso.date(from: s)
    }
}

enum Place {
    static let home = FileManager.default.homeDirectoryForCurrentUser.path
    static func list(_ projects: String, sessions: Bool) -> [String] {
        let fm = FileManager.default
        var out: [String] = []
        for p in (try? fm.contentsOfDirectory(atPath: projects)) ?? [] where !p.hasPrefix(".") {
            let pdir = projects + "/" + p
            for s in (try? fm.contentsOfDirectory(atPath: pdir)) ?? [] where !s.hasPrefix(".") {
                if s.hasSuffix(".jsonl") { if sessions { out.append(pdir + "/" + s) }; continue }
                let sub = pdir + "/" + s + "/subagents"
                for f in (try? fm.contentsOfDirectory(atPath: sub)) ?? [] where f.hasPrefix("agent-") && f.hasSuffix(".jsonl") {
                    out.append(sub + "/" + f)
                }
            }
        }
        return out
    }
    static func isWorker(_ path: String) -> Bool { path.contains("/subagents/agent-") }
    static func session(of path: String) -> (dir: String, id: String) {
        let p = path as NSString
        if isWorker(path) {
            let s = (p.deletingLastPathComponent as NSString).deletingLastPathComponent as NSString
            return (s.deletingLastPathComponent, s.lastPathComponent)
        }
        return (p.deletingLastPathComponent, String(p.lastPathComponent.dropLast(".jsonl".count)))
    }
    static func workerId(_ path: String) -> String {
        String((path as NSString).lastPathComponent.dropFirst("agent-".count).dropLast(".jsonl".count))
    }
    static func meta(_ path: String) -> (desc: String, model: String) {
        guard let d = FileManager.default.contents(atPath: String(path.dropLast(".jsonl".count)) + ".meta.json"),
              let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return ("", "") }
        return (Mask.clean(Words.clip((o["description"] as? String) ?? "", 200)),
                (o["model"] as? String) ?? (o["pickedEffortModel"] as? String) ?? "")
    }
    static func title(dir: String, id: String, cwd: String) -> String {
        var n = ""
        if let d = FileManager.default.contents(atPath: dir + "/" + id + "/custom-title.json"),
           let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], let c = o["customTitle"] as? String { n = c }
        if n.isEmpty { n = (cwd.isEmpty ? "session" : (cwd as NSString).lastPathComponent) + " \u{00B7} " + String(id.prefix(8)) }
        return Mask.clean(n)
    }
    static func live(_ dir: String) -> [String: (alive: Bool, name: String)] {
        var m: [String: (alive: Bool, name: String)] = [:]
        for f in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where f.hasSuffix(".json") {
            guard let d = FileManager.default.contents(atPath: dir + "/" + f),
                  let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
                  let sid = o["sessionId"] as? String else { continue }
            let pid = (o["pid"] as? Int).map { Int32($0) } ?? 0
            m[sid] = (pid > 0 && (kill(pid, 0) == 0 || errno == EPERM), (o["name"] as? String) ?? "")
        }
        return m
    }
}
