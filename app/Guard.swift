import Foundation

enum Tone: Int, Comparable {
    case ok = 0, warn, pause, stop
    static func < (a: Tone, b: Tone) -> Bool { a.rawValue < b.rawValue }
    init(level: String?) { self = level == "warn" ? .warn : level == "pause" ? .pause : level == "stop" ? .stop : .ok }
}

struct GuardView: Equatable {
    struct Cell: Equatable { var title: String, value: String, detail: String, tone: Tone, muted = false }
    struct Job: Equatable { var name: String, now: Double, declared: Double, frozen: Bool }
    var cells: [Cell] = []
    var jobs: [Job] = []
    var sentence = ""
    var tone: Tone = .ok
    var down = false            // the guard is not running: red words, no numbers
    var state: String { down ? "stop" : ["ok", "warn", "pause", "stop"][tone.rawValue] }

    static func gb(_ v: Double) -> String { "\(Int(v.rounded(.down))) GB" }
    static func gb1(_ v: Double) -> String { String(format: "%.1f GB", v) }

    static func off(_ why: String) -> GuardView { GuardView(sentence: why, tone: .stop, down: true) }

    static func make(_ data: Data?, now: Date) -> GuardView {
        guard let data else { return off("The guard isn't running") }
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let at = (o["at"] as? NSNumber)?.doubleValue, at > 0 else { return off("The guard's report can't be read") }
        if now.timeIntervalSince1970 - at > 60 { return off("The guard isn't running") }
        func num(_ k: String, _ d: [String: Any]) -> Double? { (d[k] as? NSNumber).map { $0.doubleValue } }
        let lim = (o["limits"] as? [String: Any]) ?? [:]
        let diskWarn = num("disk_warn", lim) ?? 60, diskPause = num("disk_pause", lim) ?? 40, diskStop = num("disk_stop", lim) ?? 25
        let swapWarn = num("swap_warn", lim) ?? 12, swapPause = num("swap_pause", lim) ?? 24, swapStop = num("swap_stop", lim) ?? 30
        func low(_ v: Double) -> Tone { v <= diskStop ? .stop : v <= diskPause ? .pause : v <= diskWarn ? .warn : .ok }

        let disk = num("disk", o), ext = num("ext", o), swap = num("swap", o) ?? 0
        var memTone: Tone = swap >= swapStop ? .stop : swap >= swapPause ? .pause : swap >= swapWarn ? .warn : .ok
        let pressure = o["pressure"] as? String
        if pressure == "critical" { memTone = .stop } else if pressure == "warn" { memTone = max(memTone, .warn) }
        let diskTone = disk.map(low) ?? .ok
        let extTone = ext.map(low) ?? .ok

        var cells = [Cell(title: "MEMORY", value: memTone == .ok ? "normal" : memTone == .stop ? "full" : "high",
                          detail: gb1(swap) + " pushed to disk", tone: memTone)]
        cells.append(Cell(title: "MAC DISK", value: disk.map { gb($0) + " free" } ?? "unknown", detail: "", tone: diskTone, muted: disk == nil))
        cells.append(Cell(title: "1 TB DRIVE", value: ext.map { gb($0) + " free" } ?? "not connected", detail: "", tone: extTone, muted: ext == nil))

        var jobs: [Job] = []
        for j in (o["jobs"] as? [[String: Any]]) ?? [] {
            jobs.append(Job(name: (j["name"] as? String) ?? "a job", now: num("now", j) ?? 0, declared: num("mem", j) ?? 0, frozen: (j["frozen"] as? Bool) ?? false))
        }
        let top = ((o["top"] as? [[Any]]) ?? []).compactMap { $0.count == 2 ? $0[1] as? String : nil }.first

        let level = max(Tone(level: o["level"] as? String), memTone, diskTone, extTone)
        let sentence: String
        switch level {
        case .stop:
            if memTone == .stop { sentence = "The Mac is at its limit. Close " + (top ?? "Resolve or Chrome") + " if you don't need it." }
            else if diskTone == .stop, let d = disk { sentence = "The Mac is at its limit: \(gb(d)) free on the disk. Free some space." }
            else { sentence = "The Mac is at its limit. Close Resolve or Chrome if you don't need them." }
        case .pause: sentence = "Our jobs are frozen until there is room again."
        case .warn:
            if diskTone == .warn, let d = disk { sentence = "The Mac disk is getting full: \(gb(d)) free." }
            else if memTone == .warn { sentence = "The Mac is short of memory: \(gb1(swap)) is on disk." + (top.map { " " + $0 + " uses the most." } ?? "") }
            else if let e = ext, extTone == .warn { sentence = "The 1 TB drive is getting full: \(gb(e)) free." }
            else { sentence = "The Mac is getting full. Wait before starting a heavy job." }
        case .ok:
            if jobs.count == 1 { sentence = "One heavy job is running: \(jobs[0].name). Wait before starting another." }
            else if jobs.count > 1 { sentence = "\(jobs.count) heavy jobs are running. Wait before starting another." }
            else { sentence = "Room for one more heavy job." }
        }
        return GuardView(cells: cells, jobs: jobs, sentence: sentence, tone: level, down: false)
    }
}

final class GuardReader {
    let path: String
    var onChange: ((GuardView) -> Void)?
    private var last: GuardView?
    private var timer: DispatchSourceTimer?
    init(path: String = Place.home + "/.mantra/guard/state.json") { self.path = path }
    func start() {
        look()
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + 2, repeating: 2, leeway: .milliseconds(500))
        t.setEventHandler { [weak self] in self?.look() }
        t.resume()
        timer = t
    }
    func look() {
        let v = GuardView.make(FileManager.default.contents(atPath: path), now: Date())
        if v != last { last = v; onChange?(v) }
    }
}
