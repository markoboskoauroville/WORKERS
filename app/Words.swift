import Foundation

enum Words {
    static func tool(_ name: String, _ input: [String: Any]) -> String {
        func s(_ k: String) -> String { ((input[k] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        func file(_ k: String) -> String { let p = s(k); return p.isEmpty ? "a file" : (p as NSString).lastPathComponent }
        switch name {
        case "Bash":
            let d = s("description")
            return d.isEmpty ? (program(s("command")).map { "Bash: runs " + $0 } ?? "Bash: a command") : "Bash: " + clip(d, 90)
        case "Read": return "Reading " + file("file_path")
        case "Edit", "MultiEdit": return "Editing " + file("file_path")
        case "Write": return "Writing " + file("file_path")
        case "NotebookEdit": return "Editing " + file("notebook_path")
        case "Grep": return "Searching the code for \u{201C}" + clip(s("pattern"), 40) + "\u{201D}"
        case "Glob": return "Finding files " + clip(s("pattern"), 50)
        case "WebFetch": return "Reading the web page " + (URL(string: s("url"))?.host ?? "")
        case "WebSearch": return "Searching the web: " + clip(s("query"), 70)
        case "Agent", "Task": return "Starting a worker: " + clip(s("description"), 70)
        case "SendMessage": return "Messaging " + clip(s("to"), 40)
        case "ToolSearch": return "Loading tools"
        case "SubagentHandback": return "Handing back its report"
        case "Skill": return "Using the skill " + clip(s("skill"), 40)
        case "Monitor": let d = s("description"); return d.isEmpty ? "Watching a process" : "Watching: " + clip(d, 80)
        case "TaskStop", "KillShell": return "Stopping a task"
        case "TaskOutput", "BashOutput": return "Reading a task's output"
        case "TodoWrite": return "Updating its to-do list"
        case "ExitPlanMode": return "Presenting a plan"
        case "AskUserQuestion": return "Asking a question"
        default:
            if name.hasPrefix("mcp__") {
                let parts = name.components(separatedBy: "__").filter { !$0.isEmpty }
                if parts.count >= 3 { return parts[1] + ": " + parts[2...].joined(separator: " ").replacingOccurrences(of: "_", with: " ") }
            }
            return name
        }
    }

    static func program(_ cmd: String) -> String? {
        var c = start(cmd, bytes: 4096)
        for sep in ["&&", "||", ";", "|", "\n"] { c = c.replacingOccurrences(of: sep, with: "\u{1F}") }
        for part in c.split(separator: "\u{1F}") {
            var words = part.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            while let w = words.first, w.contains("=") || w == "export" || w == "set" || w == "-e" { words.removeFirst() }
            guard let first = words.first, first != "cd", !first.hasPrefix("#") else { continue }
            let name = (first.trimmingCharacters(in: CharacterSet(charactersIn: "\"'(")) as NSString).lastPathComponent
            guard (1...30).contains(name.count), name.allSatisfy({ $0.isLetter || $0.isNumber || "._+-".contains($0) }) else { return nil }
            return name
        }
        return nil
    }

    static func text(of content: Any?) -> String {
        if let s = content as? String { return s }
        if let a = content as? [[String: Any]] {
            return a.compactMap { ($0["type"] as? String) == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
        }
        return ""
    }

    static func clean(_ raw: Substring) -> String {
        var l = raw.trimmingCharacters(in: .whitespaces)
        while l.hasPrefix("#") || l.hasPrefix(">") { l.removeFirst(); l = l.trimmingCharacters(in: .whitespaces) }
        return l.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
    }

    static func start(_ s: String, bytes: Int) -> String {
        s.utf8.count <= bytes ? s : String(decoding: s.utf8.prefix(bytes), as: UTF8.self)
    }

    static func firstLine(_ s: String, max n: Int = 160) -> String {
        let s = start(s, bytes: 4096)
        for raw in s.split(whereSeparator: \.isNewline) {
            let l = clean(raw)
            if !l.isEmpty { return clip(l, n) }
        }
        return ""
    }

    static func lines(_ s: String, _ k: Int, max n: Int = 220) -> String {
        let s = start(s, bytes: 16384)
        var out: [String] = []
        for raw in s.split(whereSeparator: \.isNewline) {
            let l = clean(raw)
            if l.isEmpty || l == "---" { continue }
            out.append(clip(l, n))
            if out.count >= k { break }
        }
        return out.joined(separator: "\n")
    }

    static func clip(_ s: String, _ n: Int) -> String { s.utf8.count <= n || s.count <= n ? s : String(s.prefix(n - 1)) + "\u{2026}" }

    static func modelName(_ m: String) -> String {
        let l = m.lowercased()
        if l.contains("fable") { return "Fable" }
        if l.contains("opus") { return "Opus" }
        if l.contains("sonnet") { return "Sonnet" }
        if l.contains("haiku") { return "Haiku" }
        return m.isEmpty ? "Model" : clip(m, 12)
    }

    static func duration(_ s: TimeInterval) -> String {
        let t = max(0, Int(s)), h = t / 3600, m = (t % 3600) / 60, sec = t % 60
        if h > 0 { return "\(h) h " + String(format: "%02d", m) + " min" }
        if m > 0 { return "\(m) min " + String(format: "%02d", sec) + " s" }
        return "\(sec) s"
    }

    static func axis(_ n: Int) -> String { tokens(n).replacingOccurrences(of: ".0", with: "") }

    static func tokens(_ n: Int) -> String {
        if n >= 1_000_000_000 { return String(format: "%.2fB", Double(n) / 1_000_000_000) }
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
        if n >= 1000 { return String(format: "%.1fk", Double(n) / 1000) }
        return "\(n)"
    }
}

enum Mask {
    static let rules: [(NSRegularExpression, String)] = {
        let list: [(String, String)] = [
            (#"sk-(?:ant-)?[A-Za-z0-9_\-]{8,}"#, "sk-\u{2022}\u{2022}\u{2022}"),
            (#"\bgh[pousr]_[A-Za-z0-9]{16,}"#, "gh_\u{2022}\u{2022}\u{2022}"),
            (#"\bgithub_pat_[A-Za-z0-9_]{16,}"#, "github_pat_\u{2022}\u{2022}\u{2022}"),
            (#"\bxox[abprse]-[A-Za-z0-9\-]{8,}"#, "xox-\u{2022}\u{2022}\u{2022}"),
            (#"\bAIza[0-9A-Za-z_\-]{16,}"#, "AIza\u{2022}\u{2022}\u{2022}"),
            (#"\bAKIA[0-9A-Z]{12,}"#, "AKIA\u{2022}\u{2022}\u{2022}"),
            (#"\b(?:hf|gsk|pk|rk|whsec|SG)[_.][A-Za-z0-9_\-.]{16,}"#, "\u{2022}\u{2022}\u{2022}"),
            (#"(?i)\bbearer\s+[A-Za-z0-9._\-~+/=]{6,}"#, "Bearer \u{2022}\u{2022}\u{2022}"),
            (#"(?i)\b(api[_-]?key|access[_-]?token|auth[_-]?token|refresh[_-]?token|token|secret|password|passwd|pwd|client[_-]?secret|authorization)(["']?\s*[:=]\s*["']?)[^\s"',;]{4,}"#, "$1$2\u{2022}\u{2022}\u{2022}"),
            (#"\beyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}(?:\.[A-Za-z0-9_\-]+)?"#, "\u{2022}\u{2022}\u{2022}"),
            (#"-----BEGIN [A-Z ]*PRIVATE KEY-----"#, "\u{2022}\u{2022}\u{2022}"),
        ]
        return list.compactMap { p, r in (try? NSRegularExpression(pattern: p)).map { ($0, r) } }
    }()
    static let longToken = try! NSRegularExpression(pattern: #"[A-Za-z0-9+/_=\-]{32,}"#)

    static func clean(_ s: String) -> String {
        if s.isEmpty { return s }
        var out = s
        for (re, rep) in rules {
            out = re.stringByReplacingMatches(in: out, range: NSRange(location: 0, length: (out as NSString).length), withTemplate: rep)
        }
        let ns = out as NSString
        var result = "", last = 0
        for m in longToken.matches(in: out, range: NSRange(location: 0, length: ns.length)) {
            let tok = ns.substring(with: m.range)
            let digits = tok.filter(\.isNumber).count, letters = tok.filter(\.isLetter).count
            let pathy = tok.contains("/") && tok.split(separator: "/").allSatisfy { $0.count < 32 }
            if digits >= 4 && letters >= 4 && !pathy {
                result += ns.substring(with: NSRange(location: last, length: m.range.location - last)) + "\u{2022}\u{2022}\u{2022}"
                last = m.range.location + m.range.length
            }
        }
        result += ns.substring(from: last)
        return result
    }
}
