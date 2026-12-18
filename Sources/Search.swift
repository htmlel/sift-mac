import Foundation
import UniformTypeIdentifiers

// MARK: - Search: what the search box says, taken apart (no UI; safe off the main thread)

enum Scope: String, CaseIterable, Sendable { case folder, subfolders, mac }

/// `report type:document size:>1mb dm:7d content:"due date"`: plain words match the name; the rest are filters.
struct Query: Sendable, Equatable {
    var words: [String] = []          // lowercased; every one must be in the name
    var exts = Set<String>()          // ext:pdf;docx or *.pdf
    var types = Set<String>()         // type:image;video — folder, document, image, audio, video, archive, code, app
    var parent: String?               // docs\report: the folder it lies in has "docs" in its name
    var size: ClosedRange<Int64>?
    var date: ClosedRange<Date>?
    var only: Bool?                   // folder: → true, file: → false
    var content: String?              // content:"text inside the file"
    var tags = Set<String>()          // tag:red;work — Finder tags, lowercased; the file must have every one
    var recent = false                // recent: — opened in the last 30 days (Finder's Recents)

    var isEmpty: Bool { self == Query() }

    init() {}
    init(_ text: String, now: Date = Date()) {
        for token in Query.tokens(text) {
            let lower = token.lowercased()
            func value(_ prefix: String) -> String? { lower.hasPrefix(prefix) ? String(token.dropFirst(prefix.count)) : nil }
            if let v = value("type:") { types.formUnion(v.lowercased().split(separator: ";").map { $0 == "doc" || $0 == "documents" ? "document" : String($0) }) }
            else if let v = value("ext:") { exts.formUnion(v.lowercased().split(separator: ";").map { $0.hasPrefix(".") ? String($0.dropFirst()) : String($0) }) }
            else if lower.hasPrefix("*."), lower.count > 2 { exts.insert(String(lower.dropFirst(2))) }
            else if let v = value("size:") { size = Query.sizes(v.lowercased()) ?? size }
            else if let v = value("dm:") { date = Query.dates(v.lowercased(), now: now) ?? date }
            else if let v = value("content:") { if !v.isEmpty { content = v } }
            else if let v = value("tag:") { tags.formUnion(v.lowercased().split(separator: ";").map(String.init)) }
            else if lower == "recent:" { recent = true }
            else if let v = value("folder:") { only = true; if !v.isEmpty { words.append(v.lowercased()) } }
            else if let v = value("file:") { only = false; if !v.isEmpty { words.append(v.lowercased()) } }
            else if let slash = lower.firstIndex(of: "\\") {
                parent = String(lower[..<slash])
                let name = String(lower[lower.index(after: slash)...])
                if !name.isEmpty { words.append(name) }
            } else { words.append(lower) }
        }
    }

    /// Splits on spaces, keeping "quoted text" together (the quotes are dropped).
    static func tokens(_ text: String) -> [String] {
        var out: [String] = [], now = "", quoted = false
        for c in text {
            if c == "\"" { quoted.toggle() } else if c == " " && !quoted { if !now.isEmpty { out.append(now); now = "" } } else { now.append(c) }
        }
        if !now.isEmpty { out.append(now) }
        return out
    }

    /// `>10mb`, `<1kb`, `1mb..10mb`, `500kb`, or a word: empty, tiny, small, medium, large, huge, gigantic.
    static func sizes(_ text: String) -> ClosedRange<Int64>? {
        let kb: Int64 = 1024, mb = kb * 1024
        let named: [String: ClosedRange<Int64>] = ["empty": 0...0, "tiny": 1...(10 * kb), "small": (10 * kb + 1)...(100 * kb), "medium": (100 * kb + 1)...mb,
                                                   "large": (mb + 1)...(16 * mb), "huge": (16 * mb + 1)...(128 * mb), "gigantic": (128 * mb + 1)...Int64.max]
        if let hit = named[text] { return hit }
        func bytes(_ s: String) -> Int64? {
            let units: [(String, Double)] = [("tb", 1_099_511_627_776), ("gb", 1_073_741_824), ("mb", 1_048_576), ("kb", 1024), ("b", 1)]
            for (unit, factor) in units where s.hasSuffix(unit) { return Double(s.dropLast(unit.count)).map { Int64($0 * factor) } }
            return Int64(s)
        }
        if let dots = text.range(of: "..") { if let a = bytes(String(text[..<dots.lowerBound])), let b = bytes(String(text[dots.upperBound...])), a <= b { return a...b }; return nil }
        if text.hasPrefix(">"), let a = bytes(String(text.dropFirst())) { return (a + 1)...Int64.max }
        if text.hasPrefix("<"), let a = bytes(String(text.dropFirst())), a > 0 { return 0...(a - 1) }
        return bytes(text).map { $0...$0 }
    }

    /// `today`, `yesterday`, `week`, `month`, `year`, `7d` / `12h` / `2w` (the last so many), `2026-11`, `>2026-01-01`, `2026-01..2026-03`.
    static func dates(_ text: String, now: Date) -> ClosedRange<Date>? {
        let cal = Calendar.current, today = cal.startOfDay(for: now), far = Date.distantFuture
        /// A written date as the stretch of time it covers: a year, a month or a day.
        func span(_ s: String) -> ClosedRange<Date>? {
            let p = s.split(separator: "-").compactMap { Int($0) }
            guard !p.isEmpty, p.count <= 3, p.count == s.split(separator: "-").count,
                  let start = cal.date(from: DateComponents(year: p[0], month: p.count > 1 ? p[1] : 1, day: p.count > 2 ? p[2] : 1)),
                  let end = cal.date(byAdding: p.count == 1 ? .year : p.count == 2 ? .month : .day, value: 1, to: start) else { return nil }
            return start...end.addingTimeInterval(-1)
        }
        switch text {
        case "today": return today...far
        case "yesterday": return cal.date(byAdding: .day, value: -1, to: today).map { $0...today.addingTimeInterval(-1) }
        case "week", "thisweek": return cal.dateInterval(of: .weekOfYear, for: now).map { $0.start...far }
        case "month", "thismonth": return cal.dateInterval(of: .month, for: now).map { $0.start...far }
        case "year", "thisyear": return cal.dateInterval(of: .year, for: now).map { $0.start...far }
        default: break
        }
        if let unit = text.last, let n = Double(text.dropLast()), let seconds = ["h": 3600.0, "d": 86400, "w": 604_800][unit] { return now.addingTimeInterval(-n * seconds)...far }
        if let dots = text.range(of: "..") { if let a = span(String(text[..<dots.lowerBound])), let b = span(String(text[dots.upperBound...])), a.lowerBound <= b.upperBound { return a.lowerBound...b.upperBound }; return nil }
        if text.hasPrefix(">") { return span(String(text.dropFirst())).map { $0.upperBound.addingTimeInterval(1)...far } }
        if text.hasPrefix("<") { return span(String(text.dropFirst())).map { Date.distantPast...$0.lowerBound.addingTimeInterval(-1) } }
        return span(text)
    }

    /// Which `type:` words a file extension answers to.
    static func kinds(of ext: String) -> Set<String> {
        if ext == "app" { return ["app"] }
        var out = Set<String>()
        if ["zip", "7z", "rar", "tar", "gz", "tgz", "bz2", "xz", "dmg", "iso", "pkg"].contains(ext) { out.insert("archive") }
        if ["doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "odt", "rtf", "md", "epub"].contains(ext) { out.insert("document") }
        if ["json", "xml", "yml", "yaml", "toml", "html", "css", "sql", "sh"].contains(ext) { out.insert("code") }
        guard let type = UTType(filenameExtension: ext) else { return out }
        if type.conforms(to: .image) { out.insert("image") }
        if type.conforms(to: .movie) || type.conforms(to: .video) { out.insert("video") }
        if type.conforms(to: .audio) { out.insert("audio") }
        if type.conforms(to: .archive) { out.insert("archive") }
        if type.conforms(to: .sourceCode) || type.conforms(to: .script) { out.insert("code") }
        if out.isEmpty, type.conforms(to: .pdf) || type.conforms(to: .text) || type.conforms(to: .presentation) || type.conforms(to: .spreadsheet) { out.insert("document") }
        return out
    }

    /// Every filter except the name words and the content.
    private func passes(_ i: Item, _ known: inout [String: Set<String>]) -> Bool {
        if let only, only != i.isDir { return false }
        if !exts.isEmpty, i.isDir || !exts.contains(i.kind) { return false }
        if let size, i.isDir || !size.contains(i.size) { return false }
        if let date, !date.contains(i.modified) { return false }
        if let parent, !i.url.deletingLastPathComponent().lastPathComponent.lowercased().contains(parent) { return false }
        if !tags.isEmpty, !tags.isSubset(of: Set(Tags.of(i.url).map { $0.lowercased() })) { return false }
        if recent, (lastOpened(i.url) ?? .distantPast) < Date().addingTimeInterval(-30 * 86400) { return false }
        if !types.isEmpty {
            if i.isDir { return types.contains("folder") }
            if known[i.kind] == nil { known[i.kind] = Query.kinds(of: i.kind) }
            if types.isDisjoint(with: known[i.kind] ?? []) { return false }
        }
        return true
    }

    /// The items that match. Names that contain every word win; only when there are none do loose matches count ("rdm" finds "readme").
    func filter(_ items: [Item]) -> [Item] {
        if isEmpty { return items }
        var known: [String: Set<String>] = [:]
        let base = items.filter { passes($0, &known) }
        guard !words.isEmpty else { return base }
        let named = base.map { ($0, $0.name.lowercased()) }
        let exact = named.filter { pair in words.allSatisfy { pair.1.contains($0) } }
        if !exact.isEmpty { return exact.map(\.0) }
        return named.filter { pair in words.allSatisfy { Query.loose($0, in: pair.1) } }.map(\.0)
    }

    /// The letters of `word` appear in `name` in that order.
    static func loose(_ word: String, in name: String) -> Bool {
        var at = name.startIndex
        for c in word {
            guard let hit = name[at...].firstIndex(of: c) else { return false }
            at = name.index(after: hit)
        }
        return word.count >= 2
    }

    /// The same question for Spotlight, or nil when there is nothing it could look up (a size or date alone would list the whole Mac).
    var spotlight: String? {
        func quoted(_ s: String) -> String { s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }
        var parts = words.map { "kMDItemFSName == \"*\(quoted($0))*\"cd" }
        if !exts.isEmpty { parts.append("(" + exts.sorted().map { "kMDItemFSName == \"*.\(quoted($0))\"c" }.joined(separator: " || ") + ")") }
        if let content { parts.append("kMDItemTextContent == \"*\(quoted(content))*\"cd") }
        parts += tags.sorted().map { "kMDItemUserTags == \"\(quoted($0))\"c" }
        if recent { parts.append("kMDItemLastUsedDate >= $time.today(-30) && kMDItemContentTypeTree != \"public.folder\" && kMDItemContentTypeTree != \"com.apple.application\"") }
        return parts.isEmpty ? nil : parts.joined(separator: " && ")
    }
}

/// Everything below a folder. Apps and other packages count as one file.
// shortcut: stops after 300,000 items and reads the tree again when the search box goes from empty to not; keep an index if big trees feel slow.
func walk(_ dir: URL, hidden: Bool) -> [Item] {
    let options: FileManager.DirectoryEnumerationOptions = hidden ? .skipsPackageDescendants : [.skipsPackageDescendants, .skipsHiddenFiles]
    guard let all = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil, options: options) else { return [] }
    var out: [Item] = []
    for case let url as URL in all {
        if Task.isCancelled || out.count >= 300_000 { break }
        out.append(item(url))
    }
    return out
}

/// Spotlight's answer, on the whole Mac or below one folder.
// shortcut: uses Spotlight's index, so hidden and system files are never found, and only the first 2000 hits show; build an own index if that hurts.
func spotlight(_ query: Query, in dir: URL? = nil) async -> [Item] {
    guard let raw = query.spotlight else { return [] }
    let p = Process(), out = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
    p.arguments = (dir.map { ["-onlyin", $0.path] } ?? []) + [raw]
    (p.standardOutput, p.standardError) = (out, FileHandle.nullDevice)
    return await withTaskCancellationHandler {
        guard (try? p.run()) != nil else { return [] }
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return text.split(separator: "\n").prefix(2000).map { item(URL(fileURLWithPath: String($0))) }
    } onCancel: { if p.isRunning { p.terminate() } }
}

/// The items with `text` inside: whatever Spotlight has read (PDF, Office…), plus plain-text files read here.
// shortcut: files Spotlight hasn't indexed are only read when they are plain text under 2 MB.
func containing(_ text: String, among items: [Item], in dir: URL) async -> [Item] {
    var ask = Query(); ask.content = text
    let indexed = Set(await spotlight(ask, in: dir).map(\.url.standardizedFileURL.path))
    let needle = text.lowercased()
    return items.filter { i in
        if indexed.contains(i.url.standardizedFileURL.path) { return true }
        guard !i.isDir, i.size <= 2_000_000, !Task.isCancelled, let body = try? String(contentsOf: i.url, encoding: .utf8) else { return false }
        return body.lowercased().contains(needle)
    }
}

/// Lists (this folder, everything below it, or the whole Mac), filters and sorts.
@concurrent nonisolated func load(_ dir: URL, hidden: Bool, scope: Scope, cached: [Item]?, filter: String, sort: Sort) async throws -> ([Item], [Item]) {
    var query = Query(filter)
    let all: [Item]
    if let cached { all = cached }
    else if scope == .mac, filter.count >= 2 { all = await spotlight(query) }
    else if scope == .subfolders, !query.isEmpty { all = walk(dir, hidden: hidden) }
    else { all = try list(dir, hidden: hidden) }
    let text = query.content
    query.content = nil
    var hits = query.filter(all)
    if let text, !(scope == .mac && filter.count >= 2) { hits = await containing(text, among: hits, in: dir) }   // on the whole Mac, Spotlight already looked inside
    return (all, arrange(hits, filter: "", sort: sort))
}
