import Foundation

struct Limit: Equatable, Codable, Identifiable {
    var kind: String, percent: Double, resets: Date?, seen: Date
    var id: String { kind }
    static func name(_ kind: String) -> String {
        switch kind {
        case "five_hour": return "Session, 5 h"
        case "seven_day": return "Week, all models"
        default:
            if kind.hasPrefix("seven_day_") { return "Week, " + kind.dropFirst("seven_day_".count).replacingOccurrences(of: "_", with: " ").capitalized }
            return kind.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
    static func rank(_ kind: String) -> Int { kind == "five_hour" ? 0 : kind == "seven_day" ? 1 : 2 }
}

struct Limits: Equatable {
    var all: [Limit] = []
    var at: Date?                       // when a session last reported
    subscript(_ kind: String) -> Limit? { all.first { $0.kind == kind } }

    static func parse(_ d: Data) -> (at: Date, limits: [Limit])? {
        guard let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], let at = o["at"] as? Double, at > 0 else { return nil }
        let seen = Date(timeIntervalSince1970: at)
        let rl = (o["rate_limits"] as? [String: Any]) ?? [:]
        let ls = rl.compactMap { k, v -> Limit? in
            guard let w = v as? [String: Any], let p = w["used_percentage"] as? Double, p.isFinite else { return nil }
            return Limit(kind: k, percent: min(100, max(0, p)), resets: (w["resets_at"] as? Double).map { Date(timeIntervalSince1970: $0) }, seen: seen)
        }
        return (seen, ls)
    }
}

struct LimitBook: Codable {
    var reports: [Limit] = []
    var at: Date?
    mutating func take(_ at: Date, _ ls: [Limit]) {
        self.at = max(self.at ?? .distantPast, at)
        for l in ls where !reports.contains(l) { reports.append(l) }
        let newest = Dictionary(reports.map { ($0.kind, $0.seen) }, uniquingKeysWith: max)
        reports.removeAll { $0.seen < (newest[$0.kind] ?? .distantPast).addingTimeInterval(-600) }
    }
    func limits() -> Limits {
        var out: [Limit] = []
        for (_, rs) in Dictionary(grouping: reports, by: { $0.kind }) {
            let last = rs.map { $0.resets ?? .distantPast }.max()!
            let same = rs.filter { last.timeIntervalSince($0.resets ?? .distantPast) < 600 }
            guard var best = same.max(by: { $0.percent < $1.percent }) else { continue }
            best.seen = same.map { $0.seen }.max()!
            out.append(best)
        }
        return Limits(all: out.sorted { (Limit.rank($0.kind), $0.kind) < (Limit.rank($1.kind), $1.kind) }, at: at)
    }
}

final class LimitReader {
    let path: String
    var book: LimitBook
    private var last = Date.distantPast
    private var timer: DispatchSourceTimer?
    var onChange: ((Limits) -> Void)?
    init(path: String = Place.home + "/.cache/claude-usage.json") {
        self.path = path
        book = UserDefaults.standard.data(forKey: "limits").flatMap { try? JSONDecoder().decode(LimitBook.self, from: $0) } ?? LimitBook()
    }
    func start() {
        onChange?(book.limits())
        look()
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + 2, repeating: 2, leeway: .milliseconds(500))
        t.setEventHandler { [weak self] in self?.look() }
        t.resume()
        timer = t
    }
    func look() {
        guard let i = Bytes.info(path), i.mtime != last, i.size < 1 << 20 else { return }
        last = i.mtime
        guard let d = FileManager.default.contents(atPath: path), let r = Limits.parse(d) else { return }
        book.take(r.at, r.limits)
        if let d = try? JSONEncoder().encode(book) { UserDefaults.standard.set(d, forKey: "limits") }
        onChange?(book.limits())
    }
}
