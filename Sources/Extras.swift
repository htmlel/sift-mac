import SwiftUI

// MARK: - Convert: pictures and sound into other formats, with the tools macOS ships (sips, afconvert)
// MP3 and WebP have no encoder in macOS: they are offered when Homebrew's ffmpeg (MP3) or cwebp (WebP) is installed.

private func brewTool(_ name: String) -> String? { ["/opt/homebrew/bin/", "/usr/local/bin/"].map { $0 + name }.first { FileManager.default.isExecutableFile(atPath: $0) } }
let mp3Tool = brewTool("ffmpeg"), webpTool = brewTool("cwebp")

private let pictureInputs: Set = ["jpg", "jpeg", "png", "heic", "heif", "tiff", "tif", "gif", "bmp", "webp"]
private let soundInputs: Set = ["mp3", "m4a", "aac", "wav", "aiff", "aif", "flac", "caf"]

/// The formats every one of these files can become, as file extensions. Empty unless they are all pictures or all sound.
/// shortcut: MP3 and WebP only with the Homebrew tools installed; bundle encoders in the app if they must work on every Mac.
func convertTargets(_ urls: [URL], mp3: Bool = mp3Tool != nil, webp: Bool = webpTool != nil) -> [String] {
    let exts = Set(urls.map { $0.pathExtension.lowercased() })
    let same = ["jpeg": "jpg", "tif": "tiff", "heif": "heic", "aif": "aiff"]
    let own = exts.count == 1 ? exts.first.map { same[$0] ?? $0 } : nil   // a file into its own format is pointless
    if !exts.isEmpty, exts.isSubset(of: pictureInputs) { return (["jpg", "png", "heic", "tiff"] + (webp ? ["webp"] : [])).filter { $0 != own } }
    if !exts.isEmpty, exts.isSubset(of: soundInputs) { return (["m4a", "wav", "aiff", "flac"] + (mp3 ? ["mp3"] : [])).filter { $0 != own } }
    return []
}

/// The system tool, with its arguments, that writes `out` from `file`. The format is `out`'s extension.
func converter(_ file: URL, _ out: URL) -> (tool: String, arguments: [String])? {
    let sound = ["m4a": ["m4af", "aac"], "wav": ["WAVE", "LEI16"], "aiff": ["AIFF", "BEI16"], "flac": ["flac", "flac"]]
    switch out.pathExtension.lowercased() {
    case "jpg": return ("/usr/bin/sips", ["-s", "format", "jpeg", file.path, "--out", out.path])
    case "mp3": return mp3Tool.map { ($0, ["-nostdin", "-loglevel", "error", "-i", file.path, "-codec:a", "libmp3lame", "-q:a", "2", out.path]) }
    case "webp":   // cwebp reads few formats, so every picture goes through a PNG first
        let script = #"/usr/bin/sips -s format png "$1" --out "$2.png" >/dev/null && "$3" -quiet "$2.png" -o "$2"; s=$?; rm -f "$2.png"; exit $s"#
        return webpTool.map { ("/bin/sh", ["-c", script, "sh", file.path, out.path, $0]) }
    case "png", "heic", "tiff": return ("/usr/bin/sips", ["-s", "format", out.pathExtension.lowercased(), file.path, "--out", out.path])
    case let ext: return sound[ext].map { ("/usr/bin/afconvert", ["-f", $0[0], "-d", $0[1], file.path, out.path]) }
    }
}

// MARK: - Comparing the two panes

/// What `mine` has that the other folder lacks, or has in another size or older: the files worth copying across.
/// Times up to two seconds apart count as the same, since FAT disks keep them no finer.
/// shortcut: folders are matched by name only, not by what is inside them; open both to compare inside.
func differing(_ mine: [Item], from theirs: [Item]) -> Set<URL> {
    let other = Dictionary(theirs.map { ($0.name.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
    return Set(mine.filter { m in
        guard let t = other[m.name.lowercased()] else { return true }
        if m.isDir || t.isDir { return m.isDir != t.isDir }
        return m.size != t.size || m.modified.timeIntervalSince(t.modified) > 2
    }.map(\.url))
}

// MARK: - Git column

/// Where git is, found without /usr/bin/git: on a Mac without the developer tools that one opens an "install" dialog.
let gitTool = ["/Library/Developer/CommandLineTools/usr/bin/git", "/Applications/Xcode.app/Contents/Developer/usr/bin/git", "/opt/homebrew/bin/git", "/usr/local/bin/git"]
    .first { FileManager.default.isExecutableFile(atPath: $0) }

/// `git status --porcelain -z` as a word per changed path below `root`. A folder with changes somewhere inside says so.
func gitMarks(_ porcelain: String, root: String) -> [String: String] {
    var marks: [String: String] = [:], entries = porcelain.split(separator: "\0", omittingEmptySubsequences: true).makeIterator()
    while let e = entries.next() {
        guard e.count > 3 else { continue }
        let x = e.first!, y = e.dropFirst().first!
        if x == "R" || x == "C" { _ = entries.next() }   // followed by the name it had before
        let parts = e.dropFirst(3).split(separator: "/").map(String.init)
        let code = x == " " ? y : x
        marks[root + "/" + parts.joined(separator: "/")] = (x == "?" ? "New" : x == "U" || y == "U" ? "Conflict"
            : ["M": "Modified", "A": "Added", "D": "Deleted", "R": "Renamed", "C": "Copied", "T": "Modified"][String(code)]) ?? String(code)
        for depth in 1..<max(parts.count, 1) { marks[root + "/" + parts.prefix(depth).joined(separator: "/")] = "Changes inside" }
    }
    return marks
}

private func toolOutput(_ tool: String, _ arguments: [String]) -> String? {
    let p = Process(), out = Pipe()
    (p.executableURL, p.arguments, p.standardOutput, p.standardError) = (URL(fileURLWithPath: tool), arguments, out, FileHandle.nullDevice)
    guard (try? p.run()) != nil else { return nil }
    let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    p.waitUntilExit()
    return p.terminationStatus == 0 ? text : nil
}

/// The repository `dir` is in and the word for each changed path in it. Nil when it is in none, or git isn't installed.
func gitMarks(in dir: URL) -> (root: String, marks: [String: String])? {
    guard let git = gitTool, let prefix = toolOutput(git, ["-C", dir.path, "rev-parse", "--show-prefix"])?.trimmingCharacters(in: .newlines) else { return nil }
    var root = String(dir.path.dropLast(prefix.count))   // the folder's own spelling of the path, so it matches the rows
    if root.count > 1, root.hasSuffix("/") { root.removeLast() }
    guard let status = toolOutput(git, ["-C", root, "status", "--porcelain", "-z"]) else { return nil }
    return (root, gitMarks(status, root: root))
}

@MainActor enum GitMarks {
    static var known: [String: [String: String]] = [:]   // repository folder → path → word
    static func word(for url: URL) -> String {
        for (root, marks) in known where url.path.hasPrefix(root + "/") { if let word = marks[url.path] { return word } }
        return ""
    }
}

extension Pane {
    /// Fills the Git column for the repository this folder is in, off the main thread. Does nothing while the column is hidden.
    /// shortcut: read when the folder is listed or changes, so an edit inside a file shows only after Refresh (⌘R); watch .git/index if that lag ever matters.
    func loadGit() {
        guard Prefs.shared.columns.contains("git") else { return }
        let dir = dir
        Task {
            guard let found = await Task.detached(operation: { gitMarks(in: dir) }).value, GitMarks.known[found.root] != found.marks else { return }
            GitMarks.known[found.root] = found.marks
            touch()
        }
    }
}

// MARK: - The other pane

extension Browser {
    /// Split view's second folder: the one that doesn't have the keyboard.
    var otherPane: Pane? { tab.panes.count > 1 ? tab.panes[tab.active == 0 ? 1 : 0] : nil }

    func sendAcross(move: Bool) {
        guard let other = otherPane else { failure = "Open Split View (⌘D) first: this sends the selection to the other pane."; return }
        transfer(pane.picked.sorted { $0.path < $1.path }, to: other.here, move: move)
    }
    /// Selects what this pane has that the other lacks, or has newer or in another size. A beep when the two match.
    func selectDifferences() {
        guard let other = otherPane else { failure = "Open Split View (⌘D) first: this compares the two panes."; return }
        pane.selection = differing(pane.shown, from: other.shown)
        if pane.selection.isEmpty { NSSound.beep() }
    }
    func convert(_ urls: Set<URL>, to ext: String) {
        var taken: Set<String> = []
        start("Convert", urls.sorted { $0.path < $1.path }.map { file in
            let out = freeURL(file.deletingPathExtension().lastPathComponent + "." + ext, in: file.deletingLastPathComponent(), avoiding: taken)
            taken.insert(out.lastPathComponent)
            return .convert(file, out)
        })
    }
}

// MARK: - Disk usage

struct Usage: Identifiable, Equatable { let url: URL, bytes: Int64; var id: URL { url } }

/// What takes the space in a folder, biggest first. Double-click a folder to look inside it.
struct DiskUsageView: View {
    let browser: Browser
    @State var dir: URL
    @State private var rows: [Usage] = []
    @State private var busy = false
    @State private var picked: URL?
    @State private var back: [URL] = []

    var body: some View {
        let top = Double(max(rows.first?.bytes ?? 0, 1))
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button { if let last = back.popLast() { dir = last } } label: { Image(systemName: "chevron.left") }.disabled(back.isEmpty).help("Back")
                FileIcon(url: dir, size: 28)
                Text(FileManager.default.displayName(atPath: dir.path)).font(.headline).lineLimit(1)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Text(rows.reduce(0) { $0 + $1.bytes }.formatted(.byteCount(style: .file))).foregroundStyle(.secondary).monospacedDigit()
            }
            List(rows, selection: $picked) { row in
                HStack {
                    FileIcon(url: row.url, size: 18)
                    Text(row.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    ProgressView(value: Double(row.bytes), total: top).frame(width: 140)
                    Text(row.bytes.formatted(.byteCount(style: .file))).monospacedDigit().frame(width: 84, alignment: .trailing)
                }
            }
            .contextMenu(forSelectionType: URL.self) { _ in } primaryAction: { urls in
                if let folder = urls.first, item(folder).isDir { back.append(dir); dir = folder }
            }
            Text(busy ? "Measuring…" : "Double-click a folder to look inside it.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Move to Trash") { if let u = picked { browser.trash([u]); rows.removeAll { $0.url == u }; picked = nil } }.disabled(picked == nil)
                Button("Show in Sift") { if let u = picked { browser.sheet = nil; browser.pane.go(dir); browser.pane.selection = [u] } }.disabled(picked == nil)
                Spacer()
                Button("Close", role: .cancel) { browser.sheet = nil }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20).frame(width: 600, height: 500)
        .task(id: dir) { await measure() }
    }

    /// Adds up each thing in the folder, hidden ones too, and files it under the bigger ones as its size arrives.
    /// shortcut: a folder being added up is finished even after the sheet closes or moves on; make treeSize stoppable if that ever wastes real time.
    private func measure() async {
        (rows, busy, picked) = ([], true, nil)
        let dir = dir
        for kid in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
            let bytes = await Task.detached(operation: { treeSize(kid) }).value
            if Task.isCancelled { return }
            rows.insert(Usage(url: kid, bytes: bytes), at: rows.firstIndex { $0.bytes < bytes } ?? rows.count)
        }
        busy = false
    }
}
