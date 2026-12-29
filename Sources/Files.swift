// Sift: a fast file browser for the Mac. Vertical tabs, split view, Quick Look, instant filter, whole-Mac search.
// Sources/: Files (listing, sorting, self-test), Search (query syntax), Jobs (copy/move/zip/undo engine), State (tabs, panes, browser), Commands (every command, palette, sift:// links), Prefs (settings, shortcuts), App (window), Home (sidebar, tree, Home page, shelf), Tools (Get Info, batch rename, archives, servers), Settings, FileTable/FileGrid/Views (file views), DevHook (self-test driver).
// Build with ./build.sh.
import SwiftUI
import QuickLook
import Quartz
import UniformTypeIdentifiers

@main enum Main {
    static func main() {
        if CommandLine.arguments.contains("--selftest") { selftest() } else { SiftApp.main() }
    }
}

// MARK: - Files (no UI; everything here is safe to run off the main thread)

struct Item: Identifiable, Hashable, Sendable {
    let url: URL
    let name: String
    let isDir: Bool
    let size: Int64   // -1 for folders, so they sort together
    let modified: Date
    let kind: String  // the extension: sorting by Kind groups by it; the readable name is looked up only for rows on screen
    var id: URL { url }
}

struct Problem: LocalizedError { let errorDescription: String? }

// No .localizedTypeDescriptionKey here: asking for it took 2.2 s of a 2.6 s listing of 100,000 files (measured).
private let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .fileSizeKey, .contentModificationDateKey]
/// key: name, modified, size or kind. key2: the column sorted by before this one, which now breaks ties ("" for none).
struct Sort: Equatable, Sendable {
    var key = "name", up = true, key2 = "", up2 = true
    /// "size-,name+", as each folder remembers it.
    var text: String { key + (up ? "+" : "-") + (key2.isEmpty ? "" : "," + key2 + (up2 ? "+" : "-")) }
    init(key: String = "name", up: Bool = true, key2: String = "", up2: Bool = true) { (self.key, self.up, self.key2, self.up2) = (key, up, key2, up2) }
    init(text: String) {
        let parts = text.split(separator: ",").map { (String($0.dropLast()), $0.hasSuffix("+")) }
        self.init(key: parts.first?.0 ?? "name", up: parts.first?.1 ?? true, key2: parts.count > 1 ? parts[1].0 : "", up2: parts.count > 1 ? parts[1].1 : true)
    }
}

func item(_ url: URL) -> Item {
    let v = try? url.resourceValues(forKeys: Set(keys))
    let dir = v?.isDirectory == true && v?.isPackage != true   // apps and other packages act as files, like in Finder
    return Item(url: url, name: url.lastPathComponent, isDir: dir, size: dir ? -1 : Int64(v?.fileSize ?? 0),
                modified: v?.contentModificationDate ?? .distantPast, kind: dir ? "" : url.pathExtension.lowercased())
}

func list(_ dir: URL, hidden: Bool) throws -> [Item] {
    try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: hidden ? [] : .skipsHiddenFiles).map(item)
}

/// Filters (see Query), sorts, and puts folders first. Ties go to the second sort column, then to the name.
func arrange(_ items: [Item], filter: String, sort: Sort) -> [Item] {
    let hits = Query(filter).filter(items)
    /// For what a listing doesn't carry: looked up once per file, and only when that sort is chosen, so plain listing stays as fast as before.
    func by<T: Comparable>(_ value: (Item) -> T) -> (Item, Item) -> Int {
        let known = Dictionary(hits.map { ($0.url, value($0)) }, uniquingKeysWith: { a, _ in a })
        return { a, b in
            guard let x = known[a.url], let y = known[b.url] else { return 0 }
            return x < y ? -1 : x > y ? 1 : 0
        }
    }
    func order(_ key: String) -> ((Item, Item) -> Int)? {
        switch key {
        case "name": return { $0.name.localizedStandardCompare($1.name).rawValue }
        case "modified": return { $0.modified < $1.modified ? -1 : $0.modified > $1.modified ? 1 : 0 }
        case "size": return { $0.size < $1.size ? -1 : $0.size > $1.size ? 1 : 0 }
        case "kind": return { $0.kind < $1.kind ? -1 : $0.kind > $1.kind ? 1 : 0 }
        case "created", "added":
            let k: URLResourceKey = key == "created" ? .creationDateKey : .addedToDirectoryDateKey
            return by { (try? $0.url.resourceValues(forKeys: [k]))?.allValues[k] as? Date ?? .distantPast }
        case "opened": return by { lastOpened($0.url) ?? .distantPast }
        case "tags": return by { Tags.of($0.url).first?.lowercased() ?? "\u{10FFFF}" }   // untagged files last
        default: return nil
        }
    }
    let first = order(sort.key) ?? { _, _ in 0 }, second = order(sort.key2), name = order("name")!
    let (up, up2) = (sort.up ? 1 : -1, sort.up2 ? 1 : -1)
    let sorted = hits.sorted { a, b in
        let c = first(a, b) * up
        if c != 0 { return c < 0 }
        if let second { let d = second(a, b) * up2; if d != 0 { return d < 0 } }
        return name(a, b) * up < 0
    }
    return sorted.filter(\.isDir) + sorted.filter { !$0.isDir }
}

/// A free name in `dir`: "a.txt", then "a 2.txt", "a 3.txt"…
func freeURL(_ name: String, in dir: URL, avoiding: Set<String> = []) -> URL {
    let ext = (name as NSString).pathExtension, base = (name as NSString).deletingPathExtension
    var url = dir.appendingPathComponent(name), n = 2
    while FileManager.default.fileExists(atPath: url.path) || avoiding.contains(url.lastPathComponent) {
        url = dir.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"); n += 1
    }
    return url
}

/// Tab in the path box: completes the last part of a typed path as far as the matching folders agree.
func completePath(_ typed: String) -> String {
    let full = (typed as NSString).expandingTildeInPath
    if full.hasSuffix("/") { return typed }
    let parent = (full as NSString).deletingLastPathComponent, stem = (full as NSString).lastPathComponent.lowercased()
    let folders = ((try? FileManager.default.contentsOfDirectory(atPath: parent)) ?? []).filter { name in
        var isDir: ObjCBool = false
        return name.lowercased().hasPrefix(stem) && FileManager.default.fileExists(atPath: parent + "/" + name, isDirectory: &isDir) && isDir.boolValue
    }
    guard let first = folders.first else { return typed }
    let common = folders.dropFirst().reduce(first) { $0.commonPrefix(with: $1, options: .caseInsensitive) }
    return (parent as NSString).appendingPathComponent(common) + (folders.count == 1 ? "/" : "")
}

func selftest() {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("sift-selftest-\(getpid())"), z = dir.appendingPathComponent("z")
    try! fm.createDirectory(at: z, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }
    for n in ["a9.txt", "B.txt", "a10.txt", ".hidden"] { fm.createFile(atPath: dir.appendingPathComponent(n).path, contents: Data("hi".utf8)) }
    let all = try! list(dir, hidden: false)
    precondition(arrange(all, filter: "", sort: Sort()).map(\.name) == ["z", "a9.txt", "a10.txt", "B.txt"], "folders first, then natural name order")
    precondition(arrange(all, filter: "", sort: Sort(up: false)).map(\.name) == ["z", "B.txt", "a10.txt", "a9.txt"], "reverse keeps folders first")
    precondition(arrange(all, filter: "", sort: Sort(key: "kind")).map(\.name) == ["z", "a9.txt", "a10.txt", "B.txt"], "ties fall back to the name")
    precondition(arrange(all, filter: "b", sort: Sort()).map(\.name) == ["B.txt"], "filter ignores case")
    precondition(try! list(dir, hidden: true).count == 5, "hidden files listed on request")
    precondition(freeURL("B.txt", in: dir).lastPathComponent == "B 2.txt" && freeURL("z", in: dir).lastPathComponent == "z 2")
    // Jobs: planning never overwrites, and running a job hands back the steps that undo it. (Trash steps aren't run here: they'd litter the real Trash.)
    let b = dir.appendingPathComponent("B.txt"), quiet = Control(), silent: @Sendable (Double, String, String) -> Void = { _, _, _ in }
    precondition(timeLeft(3) == "About 5 seconds remaining" && timeLeft(31) == "About 30 seconds remaining" && timeLeft(70) == "About a minute remaining"
                 && timeLeft(150) == "About 3 minutes remaining" && timeLeft(3600) == "About 1 hour remaining" && timeLeft(8000) == "About 2 hours 13 min remaining", "time left, in words")
    precondition(transferStats(done: 1_000_000_000, total: 4_000_000_000, elapsed: 60).hasSuffix(" · About 3 minutes remaining")
                 && !transferStats(done: 1_000, total: 4_000, elapsed: 1).contains("About") && !transferStats(done: 0, total: 4_000, elapsed: 9).contains("About"), "no time guess too early or from nothing")
    precondition(jobTitle("Copy", [.trash(b), .copy(b, dir.appendingPathComponent("x/B.txt"))]) == "Copying “B.txt” to “x”"
                 && jobTitle("Move", [.move(b, dir.appendingPathComponent("1")), .move(b, dir.appendingPathComponent("2"))]) == "Moving 2 items to “\(dir.lastPathComponent)”" && jobTitle("Duplicate", [.copy(b, b)]) == "Duplicate", "what a running job is called")
    func run(_ steps: [Step]) -> [Step] { let r = perform(steps, control: quiet, report: silent); precondition(r.error == nil, "\(r.error!)"); return r.undo }
    precondition(try! plan([b], to: z, move: false, clash: .skip) == [.copy(b, z.appendingPathComponent("B.txt"))], "a free name needs no decision")
    precondition(run(try! plan([b], to: z, move: false, clash: .skip)) == [.trash(z.appendingPathComponent("B.txt"))], "a copy is undone by trashing the copy")
    precondition(clashes([b], in: z) == [b] && clashes([b], in: dir).isEmpty, "the same name elsewhere clashes; pasting where it lives doesn't")
    precondition(try! plan([b], to: z, move: false, clash: .skip).isEmpty)
    precondition(try! plan([b], to: z, move: false, clash: .keepBoth) == [.copy(b, z.appendingPathComponent("B 2.txt"))])
    precondition(try! plan([b], to: z, move: false, clash: .replace) == [.trash(z.appendingPathComponent("B.txt")), .copy(b, z.appendingPathComponent("B.txt"))],
                 "replacing sends the old one to the Trash first")
    precondition(try! plan([b, b], to: dir, move: false, clash: .skip) == [.copy(b, dir.appendingPathComponent("B 2.txt")), .copy(b, dir.appendingPathComponent("B 3.txt"))],
                 "two copies in one batch get two names")
    precondition(try! plan([b], to: dir, move: true, clash: .replace).isEmpty, "moving to the same folder does nothing")
    precondition((try? plan([z], to: z, move: false, clash: .keepBoth)) == nil, "a folder can't go inside itself")
    let moved = run(try! plan([b], to: z, move: true, clash: .keepBoth))
    precondition(!fm.fileExists(atPath: b.path) && moved == [.move(z.appendingPathComponent("B 2.txt"), b)], "move never overwrites")
    _ = run(moved)
    precondition(fm.fileExists(atPath: b.path) && !fm.fileExists(atPath: z.appendingPathComponent("B 2.txt").path), "undoing the move puts it back")
    precondition(run([.copy(z, dir.appendingPathComponent("z copy"))]).count == 1 && fm.fileExists(atPath: dir.appendingPathComponent("z copy/B.txt").path), "folders copy whole")
    let stopped = Control(); stopped.set(cancelled: true)
    precondition(perform([.copy(b, dir.appendingPathComponent("never.txt"))], control: stopped, report: silent).error is Halted
                 && !fm.fileExists(atPath: dir.appendingPathComponent("never.txt").path), "a cancelled job leaves nothing behind")
    precondition(completePath(dir.path + "/z c") == dir.path + "/z copy/" && completePath(dir.path + "/Z") == dir.path + "/z", "Tab completes folder names")
    // Search syntax
    func hit(_ text: String, _ name: String, size: Int64 = 5, dir: Bool = false, age: Double = 0, in folder: String = "/x") -> Bool {
        let i = Item(url: URL(fileURLWithPath: folder + "/" + name), name: name, isDir: dir, size: dir ? -1 : size, modified: Date().addingTimeInterval(-age),
                     kind: dir ? "" : (name as NSString).pathExtension.lowercased())
        return !Query(text).filter([i]).isEmpty
    }
    precondition(hit("read", "README.md") && hit("rdm", "readme.md") && !hit("xyz", "readme.md"), "names match loosely when nothing matches exactly")
    precondition(hit("ext:md;txt", "a.MD") && hit("*.md", "a.md") && !hit("ext:pdf", "a.md"), "ext:")
    precondition(hit("type:image", "a.png") && hit("type:image;video", "a.mov") && !hit("type:image", "a.txt") && hit("type:folder", "a", dir: true)
                 && hit("type:document", "a.pdf") && hit("type:archive", "a.zip") && hit("type:code", "a.swift"), "type:")
    precondition(hit("size:>1kb", "a", size: 2000) && !hit("size:>1kb", "a", size: 1000) && hit("size:1kb..2kb", "a", size: 1500) && hit("size:empty", "a", size: 0)
                 && !hit("size:>1", "a", dir: true), "size:")
    precondition(hit("dm:today", "a") && hit("dm:2d", "a", age: 86400) && !hit("dm:1d", "a", age: 3 * 86400) && !hit("dm:<2000", "a") && hit("dm:>2000-01-01", "a"), "dm:")
    precondition(hit("folder:", "a", dir: true) && !hit("folder:", "a") && hit("file: a", "a") && hit("docs\\rep", "report.txt", in: "/my docs") && !hit("docs\\rep", "report.txt"), "file: folder: and folder\\name")
    precondition(Query("content:\"due date\" x").content == "due date" && Query("a").spotlight == "kMDItemFSName == \"*a*\"cd" && Query("size:>1").spotlight == nil, "content: and the Spotlight form")
    let both = arrange(["a", "b"].map { Item(url: URL(fileURLWithPath: "/x/" + $0), name: $0, isDir: false, size: 7, modified: .distantPast, kind: "") }, filter: "", sort: Sort(text: "size+,name-"))
    precondition(both.map(\.name) == ["b", "a"] && Sort(text: "size+,name-").text == "size+,name-", "the second sort column breaks ties")
    // Tools
    precondition(renamed(["a.txt", "b"], RenameRule(find: "A", replace: "x", prefix: "p-", suffix: "-s", number: true, start: 5)) == ["p-x-s 5.txt", "p-b-s 6"], "batch rename keeps the extension")
    let sample = [Item(url: URL(fileURLWithPath: "/x/d"), name: "d", isDir: true, size: -1, modified: Date(), kind: ""),
                  Item(url: URL(fileURLWithPath: "/x/a.pdf"), name: "a.pdf", isDir: false, size: 5, modified: Date().addingTimeInterval(-3 * 86400), kind: "pdf"),
                  Item(url: URL(fileURLWithPath: "/x/b.pdf"), name: "b.pdf", isDir: false, size: 0, modified: .distantPast, kind: "pdf")]
    precondition(grouped(sample, by: "kind").map(\.title) == ["Folders", "PDF"] && grouped(sample, by: "date").map(\.title) == ["Today", "Last 7 Days", "Older"]
                 && grouped(sample, by: "size").map(\.title) == ["Folders", "Empty", "Under 1 MB"] && grouped(sample, by: "").count == 1, "grouping")
    precondition(Keys.display("cmd+shift+n") == "⇧⌘N" && Keys.display("f2") == "F2" && Keys.display("ctrl+tab") == "⌃⇥" && Keys.shortcut("cmd+=") != nil && Keys.shortcut("") == nil, "shortcut text")
    precondition(InfoView.readable(0o755) == "rwxr-xr-x (755)", "permissions read out")
    precondition([0o755 >> 6, 0o755 >> 3, 0o755, 0o700, 0o733].map(InfoView.privilege) == ["Read & Write", "Read only", "Read only", "No Access", "Write only (Drop Box)"], "permissions in words")
    let taken = dir.appendingPathComponent("taken.txt"), other = dir.appendingPathComponent("sub/taken.txt")
    try! fm.createDirectory(at: other.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! "1".write(to: taken, atomically: true, encoding: .utf8); try! "2".write(to: other, atomically: true, encoding: .utf8)
    precondition((try! plan([other], to: dir, move: false, clash: .keepBoth, each: ["taken.txt": .skip])).isEmpty
                 && (try! plan([other], to: dir, move: false, clash: .skip, each: ["taken.txt": .replace])).first == .trash(taken), "a choice for one name beats the choice for all")
    let zipped = dir.appendingPathComponent("z.zip"), unzipped = dir.appendingPathComponent("out")
    precondition(run([.zip([taken], zipped)]) == [.trash(zipped)] && run([.unpack(zipped, unzipped)]) == [.trash(unzipped)]
                 && (try? String(contentsOf: unzipped.appendingPathComponent("taken.txt"), encoding: .utf8)) == "1", "zip and unzip round trip")
    if let big = CommandLine.arguments.dropFirst(2).first {   // --selftest <folder>: time a real folder
        let t0 = Date(), items = try! list(URL(fileURLWithPath: big), hidden: true)
        let t1 = Date(), n = arrange(items, filter: "", sort: Sort()).count
        print("\(n) items: listed in \(Int(t1.timeIntervalSince(t0) * 1000)) ms, sorted in \(Int(Date().timeIntervalSince(t1) * 1000)) ms")
    }
    precondition(followed(["/a/b", "/a/b/c", "/a/bc", "/x"], from: "/a/b", to: "/a/z") == ["/a/z", "/a/z/c", "/a/bc", "/x"], "favorites follow a rename")
    let kept = ["/a", "/Volumes/P", "/Volumes/P/Music", "/Volumes/P2", "/b"], root = URL(fileURLWithPath: "/")
    precondition(connected(kept, disks: [root]) == ["/a", "/b"] && connected(kept, disks: [root, URL(fileURLWithPath: "/Volumes/P")]) == ["/a", "/Volumes/P", "/Volumes/P/Music", "/b"], "favorites on an absent disk are hidden")
    precondition(reordered(kept, shown: ["/b", "/a"]) == ["/b", "/Volumes/P", "/Volumes/P/Music", "/Volumes/P2", "/a"], "hidden favorites keep their places")
    let tile = dockTile(URL(fileURLWithPath: "/Users/Shared", isDirectory: true))["tile-data"] as? [String: Any]
    precondition((tile?["file-data"] as? [String: Any])?["_CFURLString"] as? String == "file:///Users/Shared/", "Dock entry has the folder's address")
    precondition(InfoView.changed(0o644, shift: 0, privilege: 0, folder: false) == 0o640 && InfoView.changed(0o755, shift: 3, privilege: 6, folder: true) == 0o775, "permissions changed")
    precondition(InfoView.changed(0o755, shift: 6, privilege: 4, folder: false) == 0o555 && InfoView.changed(0o700, shift: 0, privilege: 4, folder: true) == 0o705, "x follows read")
    let shot = dir.appendingPathComponent("shot.png"), bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
                                                                                  hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    try! bitmap.representation(using: .png, properties: [:])!.write(to: shot)
    precondition(dimensions(of: shot) == "4×2" && dimensions(of: dir.appendingPathComponent("nothing.txt")) == nil, "picture size")
    try! rotateLeft(shot)
    precondition(dimensions(of: shot) == "2×4", "a quarter turn swaps the sides")
    // Finder's tags: set, read back, searched for, sorted by
    let tagged = dir.appendingPathComponent("a9.txt")
    try! Tags.set(["Red", "work"], on: tagged)
    precondition(Tags.of(tagged) == ["Red", "work"], "a tag set is a tag read")
    precondition(arrange(all, filter: "tag:red", sort: Sort()).map(\.name) == ["a9.txt"], "tag: finds tagged files")
    precondition(arrange(all, filter: "", sort: Sort(key: "tags")).map(\.name) == ["z", "a9.txt", "a10.txt", "B.txt"], "sorted by tags, untagged last")
    precondition(arrange(all, filter: "", sort: Sort(key: "created")).count == 4, "sorted by date created")
    precondition(Tags.toggled("Red", in: [["Red"], []]) == [["Red"], ["Red"]] && Tags.toggled("Red", in: [["Red"], ["Red", "x"]]) == [[], ["x"]], "a tag click adds, or removes when all have it")
    precondition(Tags.parse("Red, work,, red ") == ["Red", "work"], "typed tags")
    precondition(Query("tag:Red;work").tags == ["red", "work"] && Query("tag:Red").spotlight == "kMDItemUserTags == \"red\"c", "tag: in a search")
    precondition(Query("recent:").recent && Query("recent:").spotlight?.contains("kMDItemLastUsedDate") == true, "recent: in a search")
    // Convert: only into formats macOS can write, never into the file's own, and the job is undone by trashing the new file
    func u(_ names: String...) -> [URL] { names.map { dir.appendingPathComponent($0) } }
    precondition(convertTargets(u("a.PNG", "b.jpeg"), mp3: false, webp: false) == ["jpg", "png", "heic", "tiff"] && convertTargets(u("a.jpeg"), mp3: true, webp: true) == ["png", "heic", "tiff", "webp"], "pictures")
    precondition(convertTargets(u("a.mp3"), mp3: true, webp: true) == ["m4a", "wav", "aiff", "flac"] && convertTargets(u("a.wav"), mp3: true, webp: false) == ["m4a", "aiff", "flac", "mp3"], "sound; MP3 only with its tool")
    precondition(convertTargets(u("a.png", "b.mp3")).isEmpty && convertTargets(u("a.txt")).isEmpty && convertTargets([]).isEmpty, "nothing for a mix or other files")
    precondition(converter(u("a.png")[0], u("a.jpg")[0])!.arguments.prefix(3) == ["-s", "format", "jpeg"] && converter(u("a.wav")[0], u("a.flac")[0])!.tool.hasSuffix("afconvert") && converter(u("a.png")[0], u("a.txt")[0]) == nil)
    let png = dir.appendingPathComponent("pic.png"), jpg = dir.appendingPathComponent("pic.jpg")
    let dot = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    try! dot.representation(using: .png, properties: [:])!.write(to: png)
    precondition(run([.convert(png, jpg)]) == [.trash(jpg)] && (try! Data(contentsOf: jpg)).prefix(2) == Data([0xFF, 0xD8]), "a PNG becomes a real JPEG")
    precondition(perform([.convert(png, jpg)], control: quiet, report: silent).error != nil, "an existing file is never replaced")
    // Shift-click: the whole run between two items, either way round, across groups
    func at(_ item: Int, _ section: Int = 0) -> IndexPath { IndexPath(item: item, section: section) }
    precondition(span(at(1), at(3), counts: [5]) == [at(1), at(2), at(3)] && span(at(3), at(1), counts: [5]) == [at(1), at(2), at(3)] && span(at(2), at(2), counts: [5]) == [at(2)], "a run in one group")
    precondition(span(at(1, 1), at(1, 0), counts: [3, 2, 4]) == [at(1, 0), at(2, 0), at(0, 1), at(1, 1)], "a run across groups")
    // Comparing panes
    func it(_ name: String, _ size: Int64, _ age: TimeInterval, dir isDir: Bool = false) -> Item {
        Item(url: URL(fileURLWithPath: "/x/" + name), name: name, isDir: isDir, size: size, modified: Date(timeIntervalSince1970: 1000 - age), kind: "")
    }
    let mine = [it("same", 5, 0), it("onlyMine", 5, 0), it("bigger", 9, 0), it("newer", 5, 0), it("older", 5, 100), it("fat", 5, 0), it("sub", -1, 0, dir: true)]
    let theirs = [it("SAME", 5, 0), it("bigger", 5, 0), it("newer", 5, 100), it("older", 5, 0), it("fat", 5, 2), it("sub", -1, 500, dir: true)]
    precondition(Set(differing(mine, from: theirs).map(\.lastPathComponent)) == ["onlyMine", "bigger", "newer"], "missing, another size or newer; two seconds and folder dates don't count")
    // Git column
    let marks = gitMarks("?? new.txt\0 M Sources/deep/a.swift\0R  b.txt\0old.txt\0?? dir/\0UU both.txt\0", root: "/r")
    precondition(marks == ["/r/new.txt": "New", "/r/Sources/deep/a.swift": "Modified", "/r/Sources/deep": "Changes inside", "/r/Sources": "Changes inside",
                           "/r/b.txt": "Renamed", "/r/dir": "New", "/r/both.txt": "Conflict"], "git status read: \(marks)")
    precondition(["a.wav", "a.mp3", "a.m4a"].allSatisfy { playsAsSound(URL(fileURLWithPath: $0)) }, "sound files get the sound preview")
    precondition(["a.mid", "a.mp4", "a.png", "a"].allSatisfy { !playsAsSound(URL(fileURLWithPath: $0)) }, "everything else keeps the system's preview")
    print("selftest ok")
}
