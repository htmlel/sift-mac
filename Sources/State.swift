import SwiftUI
import QuickLook
import Quartz
import UniformTypeIdentifiers

// MARK: - State

@MainActor @Observable final class Pane: Identifiable {
    private(set) var dir: URL
    private(set) var shown: [Item] = []
    private(set) var error: String?
    private(set) var blocked = false   // macOS privacy (EPERM) said no, not the folder's own permissions (EACCES): Full Disk Access opens it
    private(set) var loading = false
    private(set) var back: [URL] = []
    private(set) var forward: [URL] = []
    var selection = Set<URL>() { didSet { if selection.isEmpty { selectionBytes = 0 }; openNext() } }
    private(set) var trail: [Pane] = []          // columns view: the columns to the right of this one, each a folder picked in the one before
    @ObservationIgnored private weak var owner: Pane?   // set on those columns: the tab's pane they belong to
    /// What commands act on: in columns view, the selection of the deepest column that has one.
    var picked: Set<URL> { trail.last { !$0.selection.isEmpty }?.selection ?? selection }
    /// Where New Folder and Paste go: in columns view, the last column's folder.
    var here: URL { trail.last?.dir ?? dir }
    var selectionBytes: Int64 = 0   // set by the file list along with the selection
    var atHome = false              // showing the Home page instead of the folder
    var group = "" { didSet { if group != oldValue { version += 1 } } }           // "", kind, date or size
    var expanded = Set<URL>() { didSet { if expanded != oldValue { version += 1 } } }   // details view: folders opened in place
    private(set) var view = ViewMode.details
    private(set) var iconSize: CGFloat = 96
    private(set) var version = 0   // goes up each time `shown` is replaced, so the table knows to reload without comparing 100,000 rows
    var sort = Sort() { didSet { if sort != oldValue { refresh(relist: false) } } }
    var filter = "" { didSet { if filter != oldValue { refresh(relist: scope == .mac || deep != listedDeep) } } }
    var scope = Scope.folder { didSet { if scope != oldValue { refresh(relist: true) } } }   // where the search box looks
    private var deep: Bool { scope == .subfolders && !Query(filter).isEmpty }
    @ObservationIgnored private var listedDeep = false   // `all` holds the whole tree below dir, not just dir
    var hidden: Bool { didSet { if hidden != oldValue { refresh(relist: true); trail.forEach { $0.hidden = hidden } } } }
    @ObservationIgnored private var all: [Item] = []
    @ObservationIgnored private var stale = true   // `all` doesn't match dir yet
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) private var watcher: DispatchSourceFileSystemObject?

    /// As in Finder, the view is not the folder's: a new tab or column starts in the view chosen last, and keeps it from folder to folder.
    init(_ dir: URL, hidden: Bool) {
        self.dir = dir; self.hidden = hidden
        sort = FolderPrefs.sort(for: dir)
        if let saved = FolderPrefs.view { (view, iconSize) = saved }
        refresh(relist: true); watch()
    }
    /// Columns view: one folder picked in a column opens it as the next column; anything else closes the columns after it.
    private func openNext() {
        let root = owner ?? self
        guard root.view == .columns else { return }
        let depth = owner == nil ? 0 : (root.trail.firstIndex { $0 === self } ?? 0) + 1
        let next = selection.count == 1 ? selection.first.flatMap { item($0).isDir ? $0 : nil } : nil
        if depth < root.trail.count, root.trail[depth].dir == next { return }   // already open
        root.trail.removeSubrange(min(depth, root.trail.count)...)
        if let next {
            let column = Pane(next, hidden: hidden)
            column.owner = root
            root.trail.append(column)
        }
    }

    func setView(_ mode: ViewMode, size: CGFloat? = nil) {
        if mode != .columns { trail = [] }
        (view, iconSize) = (mode, size ?? iconSize)
        FolderPrefs.view = (view, iconSize)
    }
    /// Bigger (+1), smaller (-1) or the standard size (0), in the views that have icons.
    func zoom(_ step: Int) { setView(view, size: step == 0 ? 96 : min(256, max(32, iconSize + CGFloat(step) * 16))) }
    func setSort(_ new: Sort) { sort = new; FolderPrefs.set(new, for: dir) }
    deinit { watcher?.cancel() }

    var title: String { FileManager.default.displayName(atPath: dir.path) }
    /// The list shows files from other folders, so each row says where it lies.
    var searching: Bool { scope == .mac ? filter.count >= 2 : deep }
    var crumbs: [URL] { Array(sequence(first: dir) { $0.path == "/" ? nil : $0.deletingLastPathComponent() }).reversed() }

    func go(_ url: URL) {
        atHome = false
        if url.path == dir.path { return refresh(relist: true) }
        back.append(dir); forward = []; show(url)
    }
    func goBack() { if let u = back.popLast() { forward.append(dir); show(u) } }
    func goForward() { if let u = forward.popLast() { back.append(dir); show(u) } }
    func goUp() { if dir.path != "/" { go(dir.deletingLastPathComponent()) } }

    private func show(_ url: URL) {
        dir = url; selection = []; trail = []; expanded = []; scope = .folder; filter = ""; sort = FolderPrefs.sort(for: url)   // the sort is the folder's, the view stays
        if owner == nil { Prefs.shared.noteVisit(url) }
        refresh(relist: true); watch()
    }

    /// Lists, filters and sorts off the main thread, then swaps the result in. A newer call cancels an older one.
    func refresh(relist: Bool, wait: Bool = false) {
        work?.cancel()
        if relist { stale = true }
        let cached = stale ? nil : all
        let (dir, hidden, filter, sort, searching, scope, deep) = (dir, hidden, filter, sort, searching, scope, deep)
        loading = true
        work = Task {
            do {
                if wait || (cached == nil && searching) { try await Task.sleep(for: .milliseconds(200)) }   // let typing and bursts of changes settle
                try Task.checkCancellation()   // a newer refresh already replaced this one: skip the listing
                let (all, shown) = try await load(dir, hidden: hidden, scope: scope, cached: cached, filter: filter, sort: sort)
                try Task.checkCancellation()
                (self.all, self.shown, error, stale, loading, listedDeep) = (all, shown, nil, false, false, cached == nil ? deep : listedDeep)
                version += 1
                if cached == nil { loadGit() }
                // Never keep a selected file the user can no longer see: Trash would take it too.
                if !selection.isEmpty { selection.formIntersection(shown.map(\.url)) }
            } catch is CancellationError {
            } catch {
                blocked = (error as NSError).underlyingErrors.contains { ($0 as? POSIXError)?.code == .EPERM }
                (all, shown, self.error, loading) = ([], [], error.localizedDescription, false); version += 1
            }
        }
    }

    /// Takes files out of the list at once, ahead of the re-listing: a delete shows straight away, as in Finder.
    /// (The re-listing took 150 to 230 ms in a folder of 4,000 files on the built-in disk, and longer on a card.)
    func drop(_ urls: Set<URL>) {
        for p in [self] + trail where p.shown.contains(where: { urls.contains($0.url) }) {
            p.all.removeAll { urls.contains($0.url) }; p.shown.removeAll { urls.contains($0.url) }
            p.selection.subtract(urls); p.version += 1
        }
    }

    /// Tells the views to draw the rows again (something beside the listing changed: a size, a git word).
    func touch() { version += 1 }

    /// Adds up what is inside each folder shown, off the main thread; the Size column fills in as the answers come.
    func measureFolders() {
        let folders = shown.filter(\.isDir).map(\.url)
        Task {
            for (n, folder) in folders.enumerated() {
                FolderSizes.known[folder] = await Task.detached { treeSize(folder) }.value
                if n % 20 == 19 || n == folders.count - 1 { version += 1 }
            }
        }
    }

    /// Re-lists when something else changes the folder.
    private func watch() {
        watcher?.cancel(); watcher = nil
        let fd = open(dir.path, O_EVTONLY); guard fd >= 0 else { return }
        let w = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        w.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.refresh(relist: true, wait: true) } }
        w.setCancelHandler { close(fd) }
        w.resume(); watcher = w
    }
}

@MainActor @Observable final class Tab: Identifiable {
    var panes: [Pane]
    var active = 0
    var pinned = false
    var name: String?   // the user's own name for the tab
    init(_ pane: Pane) { panes = [pane] }
    var pane: Pane { panes[min(active, panes.count - 1)] }
    var title: String { name ?? (pane.atHome ? "Home" : pane.title) }
    func toggleSplit() {
        if panes.count == 1 { panes.append(Pane(pane.dir, hidden: pane.hidden)); active = 1 } else { panes = [pane]; active = 0 }
    }
}

/// A copy, move or other file job on screen: progress, pause, cancel.
@MainActor @Observable final class Job: Identifiable {
    let title: String
    var fraction = 0.0
    var detail = ""   // the file being copied
    var stats = ""    // sizes and time left
    var paused = false
    var visible = false   // a job over in a moment never shows its bar: the list would jump up and back down
    @ObservationIgnored let control = Control()
    init(_ title: String) { self.title = title }
    func togglePause() { paused.toggle(); control.set(paused: paused) }
    func cancel() { control.set(cancelled: true) }
}

/// A one-line question (rename a file, name a tab).
struct Prompt { var title: String, text: String, button: String, action: (String) -> Void }
/// "These names are taken": the copy or move waits for Keep Both, Replace or Skip.
struct Ask { let urls: [URL], dir: URL, move: Bool, taken: [URL]; var count: Int { taken.count } }
/// What comes back after quitting.
struct Session: Codable, Equatable {
    struct TabState: Codable, Equatable { var dirs: [String], active: Int, pinned: Bool, name: String? }
    var tabs: [TabState], current: Int, hidden: Bool
}

/// Each folder remembers its sort; a folder never set takes it from the nearest folder above that was. The view is one setting for everywhere.
enum FolderPrefs {
    // Test runs neither read nor change the user's settings, unless they ask to (--persist, for testing the saving itself).
    static let persistent = !CommandLine.arguments.contains("--script") || CommandLine.arguments.contains("--persist")

    private static func nearest(_ key: String, for dir: URL) -> String? {
        guard persistent, let saved = UserDefaults.standard.dictionary(forKey: key) as? [String: String] else { return nil }
        for folder in sequence(first: dir.standardizedFileURL, next: { $0.path == "/" ? nil : $0.deletingLastPathComponent() }) {
            if let value = saved[folder.path] { return value }
        }
        return nil
    }
    private static func store(_ key: String, _ value: String, for dir: URL) {
        guard persistent else { return }
        var saved = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
        saved[dir.standardizedFileURL.path] = value
        UserDefaults.standard.set(saved, forKey: key)
    }

    static func sort(for dir: URL) -> Sort { nearest("folderSort", for: dir).map { Sort(text: $0) } ?? Sort() }
    static func set(_ sort: Sort, for dir: URL) { store("folderSort", sort.text, for: dir) }
    /// The view and icon size chosen last, or nil before any was chosen.
    static var view: (ViewMode, CGFloat)? {
        get {
            guard persistent, let parts = UserDefaults.standard.string(forKey: "view")?.split(separator: ":"), parts.count == 2,
                  let mode = ViewMode(rawValue: String(parts[0])), let size = Double(parts[1]) else { return nil }
            return (mode, size)
        }
        set { if persistent, let (mode, size) = newValue { UserDefaults.standard.set("\(mode.rawValue):\(Int(size))", forKey: "view") } }
    }
}

@MainActor @Observable final class Browser {
    var tabs: [Tab]
    var current: Tab.ID?
    var hidden = false { didSet { for t in tabs { for p in t.panes { p.hidden = hidden } } } }
    var preview: URL?
    var previewList: [URL] = []
    var showPreview = FolderPrefs.persistent && UserDefaults.standard.bool(forKey: "previewPane") {
        didSet { if FolderPrefs.persistent { UserDefaults.standard.set(showPreview, forKey: "previewPane") } }
    }
    var prompt: Prompt?
    var ask: Ask?
    var confirmDelete: Set<URL>?
    var failure: String?
    enum Sheet: Identifiable {
        case rename([URL]), archive(URL), usage(URL), palette, connect, clash
        var id: String { switch self { case .rename: "rename"; case .archive: "archive"; case .usage: "usage"; case .palette: "palette"; case .connect: "connect"; case .clash: "clash" } }
    }
    var sheet: Sheet?
    var shelf: [URL] = []      // files being carried from one folder to another
    var showShelf = false
    var renaming: URL?         // details view: this file's name is to be edited in place
    let main: Bool             // the first window: the one whose tabs are saved
    var find = 0       // bumped by ⌘F; the window focuses its search field
    var editPath = 0   // bumped by ⌘L; the active pane turns its path into a text box
    var jobs: [Job] = []
    private(set) var undoStack: [(name: String, steps: [Step])] = []
    private(set) var redoStack: [(name: String, steps: [Step])] = []
    private(set) var cut: (urls: Set<URL>, change: Int)?   // files waiting to be moved by the next Paste
    @ObservationIgnored private var closed: [[URL]] = []          // folders of closed tabs, for Reopen Closed Tab
    @ObservationIgnored private var queue: Task<Void, Never>?     // big copies run one after another

    /// The first window brings back the saved tabs. A further window (`start` given) opens on that folder and saves nothing.
    init(start: URL? = nil) {
        main = start == nil
        tabs = []
        if let start { tabs = [Tab(Pane(start, hidden: false))] }
        else if FolderPrefs.persistent, let data = UserDefaults.standard.data(forKey: "session"), let saved = try? JSONDecoder().decode(Session.self, from: data) { apply(saved) }
        if tabs.isEmpty { tabs = [Tab(Pane(FileManager.default.homeDirectoryForCurrentUser, hidden: hidden))] }
        if current == nil { current = tabs[0].id }
    }

    /// Replaces the tabs with saved ones (after quitting, or a workspace). Folders that are gone (an unplugged drive) are left out.
    func apply(_ saved: Session) {
        var restored: [Tab] = []
        for t in saved.tabs {
            var isDir: ObjCBool = false
            let panes = t.dirs.filter { FileManager.default.fileExists(atPath: $0, isDirectory: &isDir) && isDir.boolValue }.map { Pane(URL(fileURLWithPath: $0), hidden: saved.hidden) }
            guard let first = panes.first else { continue }
            let tab = Tab(first)
            (tab.panes, tab.active, tab.pinned, tab.name) = (panes, min(t.active, panes.count - 1), t.pinned, t.name)
            restored.append(tab)
        }
        guard !restored.isEmpty else { return }
        (hidden, tabs) = (saved.hidden, restored)
        current = (restored.indices.contains(saved.current) ? restored[saved.current] : restored[0]).id
    }

    var session: Session {
        Session(tabs: tabs.map { .init(dirs: $0.panes.map(\.dir.path), active: $0.active, pinned: $0.pinned, name: $0.name) },
                current: tabs.firstIndex { $0.id == current } ?? 0, hidden: hidden)
    }
    func save() { if main && FolderPrefs.persistent { UserDefaults.standard.set(try? JSONEncoder().encode(session), forKey: "session") } }

    /// The user is typing in a text field, so ⌘C, ⌘V, ⌘Z and ⌘⌫ belong to the text, not to the selected files.
    var typing: Bool { NSApp.keyWindow?.firstResponder is NSText }
    var tab: Tab { tabs.first { $0.id == current } ?? tabs[0] }
    var pane: Pane { tab.pane }
    /// Files that were cut and not yet pasted: drawn faded.
    var dimmed: Set<URL> { cut.map { $0.change == NSPasteboard.general.changeCount ? $0.urls : [] } ?? [] }

    // MARK: Tabs

    func newTab(_ dir: URL) { let t = Tab(Pane(dir, hidden: hidden)); tabs.append(t); current = t.id }
    func addToShelf(_ urls: [URL]) { shelf += urls.filter { !shelf.contains($0) }; showShelf = true }
    func record(_ name: String, undo steps: [Step]) { undoStack.append((name, steps)); redoStack = [] }
    func closeTab(_ tab: Tab) {
        guard tabs.count > 1, let i = tabs.firstIndex(where: { $0 === tab }) else { NSApp.keyWindow?.performClose(nil); return }
        closed.append(tab.panes.map(\.dir))
        tabs.remove(at: i)
        if current == tab.id { current = tabs[min(i, tabs.count - 1)].id }
    }
    func closeOthers(_ keep: Tab) {
        for t in tabs where t !== keep && !t.pinned { closed.append(t.panes.map(\.dir)) }
        tabs.removeAll { $0 !== keep && !$0.pinned }
        current = keep.id
    }
    func reopenTab() {
        guard let dirs = closed.popLast(), let first = dirs.first else { return }
        let t = Tab(Pane(first, hidden: hidden))
        t.panes += dirs.dropFirst().map { Pane($0, hidden: hidden) }
        tabs.append(t); current = t.id
    }
    func togglePin(_ tab: Tab) {
        tab.pinned.toggle()
        tabs.sort { $0.pinned && !$1.pinned }   // pinned tabs first; the sort is stable, so the rest keep their order
    }
    /// Tab 1…8 by number, 9 for the last, or one step forward or back, round the ends.
    func selectTab(number: Int? = nil, step: Int = 0) {
        let now = tabs.firstIndex { $0.id == current } ?? 0
        let i = number.map { $0 == 9 ? tabs.count - 1 : $0 - 1 } ?? (now + step + tabs.count) % tabs.count
        if tabs.indices.contains(i) { current = tabs[i].id }
    }

    // MARK: Opening and looking

    func open(_ urls: Set<URL>) {
        for u in urls.map({ (try? URL(resolvingAliasFileAt: $0)) ?? $0 }) {   // an alias opens what it points at
            if !item(u).isDir { NSWorkspace.shared.open(u) } else if urls.count == 1 { pane.go(u) } else { newTab(u) }
        }
    }
    func quickLook(_ urls: Set<URL>) {
        if preview != nil { preview = nil; return }
        let picked = pane.shown.map(\.url).filter(urls.contains)   // in list order
        guard let first = picked.first else { return }
        previewList = picked.count > 1 ? picked : pane.shown.map(\.url)
        preview = first
    }

    // MARK: File work

    func copy(_ urls: Set<URL>) {
        guard !urls.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(urls.map { $0 as NSURL })
        cut = nil
    }
    func cut(_ urls: Set<URL>) {
        guard !urls.isEmpty else { return }
        copy(urls)
        cut = (urls, NSPasteboard.general.changeCount)   // only while the clipboard still holds exactly these files
    }
    func paste(into dir: URL, move: Bool = false) {
        let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if urls.isEmpty { return pasteAsFile(into: dir) }
        let moving = move || cut?.change == NSPasteboard.general.changeCount
        if moving { cut = nil }
        transfer(urls, to: dir, move: moving)
    }
    /// A drop copies, or moves when it comes from Sift and stays on one disk (as in Finder). Dropping a file on its own folder does nothing.
    func drop(_ urls: [URL], into dir: URL, move: Bool = false) {
        transfer(urls.filter { $0.deletingLastPathComponent().standardizedFileURL.path != dir.standardizedFileURL.path }, to: dir, move: move)
    }
    /// Nothing but a picture or some text on the clipboard: Paste makes a file of it.
    private func pasteAsFile(into dir: URL) {
        let board = NSPasteboard.general
        do {
            if let tiff = NSImage(pasteboard: board)?.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                let file = freeURL("Pasted Image.png", in: dir)
                try png.write(to: file, options: .withoutOverwriting)
                record("Paste", undo: [.trash(file)])
            } else if let text = board.string(forType: .string), !text.isEmpty {
                let file = freeURL("Pasted Text.txt", in: dir)
                try Data(text.utf8).write(to: file, options: .withoutOverwriting)
                record("Paste", undo: [.trash(file)])
            }
        } catch { failure = error.localizedDescription }
        for p in tab.panes { p.refresh(relist: true) }
    }
    func newFolderWithSelection() {
        let urls = pane.picked.sorted { $0.path < $1.path }
        guard let first = urls.first else { return }
        let folder = freeURL("New Folder With Items", in: first.deletingLastPathComponent())
        start("New Folder with Selection", [.create(folder)] + urls.map { .move($0, folder.appendingPathComponent($0.lastPathComponent)) })
    }
    func compress(_ urls: Set<URL>) {
        let files = urls.sorted { $0.path < $1.path }
        guard let first = files.first else { return }
        let name = files.count == 1 ? first.deletingPathExtension().lastPathComponent : "Archive"
        start("Compress", [.zip(files, freeURL(name + ".zip", in: first.deletingLastPathComponent()))])
    }
    func extract(_ archive: URL) {
        var name = archive.deletingPathExtension().lastPathComponent
        if name.lowercased().hasSuffix(".tar") { name = String(name.dropLast(4)) }
        start("Extract", [.unpack(archive, freeURL(name, in: archive.deletingLastPathComponent()))])
    }
    /// Copies or moves. When names are taken and no choice was made yet, asks first.
    func transfer(_ urls: [URL], to dir: URL, move: Bool, clash: Clash? = nil, each: [String: Clash] = [:]) {
        let taken = clashes(urls, in: dir)
        if clash == nil && !taken.isEmpty { ask = Ask(urls: urls, dir: dir, move: move, taken: taken); return }
        do { start(move ? "Move" : "Copy", try plan(urls, to: dir, move: move, clash: clash ?? .keepBoth, each: each)) } catch { failure = error.localizedDescription }
    }
    /// One answer for every taken name, or `each` with an answer per name.
    func answer(_ clash: Clash, each: [String: Clash] = [:]) {
        guard let a = ask else { return }
        ask = nil
        transfer(a.urls, to: a.dir, move: a.move, clash: clash, each: each)
    }
    func duplicate(_ urls: Set<URL>) {
        do { start("Duplicate", try urls.sorted { $0.path < $1.path }.flatMap { try plan([$0], to: $0.deletingLastPathComponent(), move: false, clash: .keepBoth) }) }
        catch { failure = error.localizedDescription }
    }
    /// Finder's Make Alias: "name alias" next to each file. Undo puts the aliases in the Trash.
    func makeAlias(_ urls: Set<URL>) {
        var made: [Step] = []
        for u in urls.sorted(by: { $0.path < $1.path }) {
            let alias = freeURL(u.lastPathComponent + " alias", in: u.deletingLastPathComponent())
            do { try URL.writeBookmarkData(try u.bookmarkData(options: .suitableForBookmarkFile), to: alias); made.append(.trash(alias)) }
            catch { failure = error.localizedDescription }
        }
        if !made.isEmpty { undoStack.append(("Make Alias", made)); redoStack = [] }
        for p in tab.panes { p.refresh(relist: true) }
    }
    func trash(_ urls: Set<URL>) {
        guard !typing else { return }
        start("Move to Trash", urls.map { .trash($0) })
    }
    func deleteForever(_ urls: Set<URL>) { start("Delete", urls.map { .remove($0) }, record: .none) }
    func newFolder(in dir: URL) { start("New Folder", [.create(freeURL("untitled folder", in: dir))]) }
    /// In the details view the name is edited where it stands; elsewhere a small question asks for it.
    func startRename(_ urls: Set<URL>) {
        guard urls.count == 1, let u = urls.first else { return }
        if pane.view == .details && !pane.atHome { renaming = u; return }
        prompt = Prompt(title: "Rename", text: u.lastPathComponent, button: "Rename") { [weak self] in self?.rename(u, to: $0) }
    }
    func rename(_ u: URL, to name: String) {
        guard !name.isEmpty, name != u.lastPathComponent else { return }
        guard !name.contains("/") else { failure = "A name can't contain “/”."; return }
        start("Rename", [.move(u, u.deletingLastPathComponent().appendingPathComponent(name))])   // refuses a name that is taken
    }

    // MARK: Jobs, undo and redo

    enum Record { case fresh, undone, redone, none }

    /// Runs the steps off the main thread and shows the job while it lasts. Real copies queue up behind each other; everything else runs at once.
    func start(_ name: String, _ steps: [Step], record: Record = .fresh) {
        guard !steps.isEmpty else { return }
        let job = Job(record == .undone ? "Undo \(name)" : record == .redone ? "Redo \(name)" : jobTitle(name, steps)), control = job.control
        jobs.append(job)
        Task { try? await Task.sleep(for: .milliseconds(300)); job.visible = true }
        // What is deleted or trashed leaves the lists now; the re-listing at the end brings back anything that could not be removed.
        let leaving = Set(steps.compactMap { if case .remove(let u) = $0 { u } else if case .trash(let u) = $0 { u } else { nil } })
        if !leaving.isEmpty { for p in tab.panes { p.drop(leaving) } }
        let heavy = steps.contains { step in
            switch step {
            case .copy: true
            case .move(let a, let b): !sameVolume(a, b.deletingLastPathComponent())
            default: false
            }
        }
        let before = heavy ? queue : nil
        let task = Task {
            await before?.value
            let result = await Task.detached { perform(steps, control: control) { fraction, file, stats in Task { @MainActor in (job.fraction, job.detail, job.stats) = (fraction, file, stats) } } }.value
            jobs.removeAll { $0 === job }
            for case .move(let to, let from) in result.undo {   // each move that happened, as its undo
                let favorites = followed(Prefs.shared.favorites, from: from.path, to: to.path)
                if favorites != Prefs.shared.favorites { Prefs.shared.favorites = favorites }
            }
            if !result.undo.isEmpty {
                switch record {
                case .fresh: undoStack.append((name, result.undo)); redoStack = []
                case .redone: undoStack.append((name, result.undo))
                case .undone: redoStack.append((name, result.undo))
                case .none: break
                }
            }
            if let error = result.error, !(error is Halted) { failure = error.localizedDescription }
            for p in tab.panes { p.refresh(relist: true) }   // folder watchers miss some network drives
        }
        if heavy { queue = task }
    }
    func undo() { if let last = undoStack.popLast() { start(last.name, last.steps, record: .undone) } }
    func redo() { if let last = redoStack.popLast() { start(last.name, last.steps, record: .redone) } }
}
