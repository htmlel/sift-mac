import SwiftUI

// MARK: - Every command, once: the menus, the command palette, the shortcut editor and sift:// links all read this list

enum Need { case nothing, selection, one, archive }

@MainActor struct Cmd: Identifiable {
    let id: String, menu: String, title: String
    let key: String                 // the built-in shortcut, as Keys reads it
    var needs = Need.nothing        // what must be picked for it to do anything
    var gap = false                 // a divider follows it in the menu
    var scriptable = false          // a sift:// link may run it: it looks and moves around, and changes no files
    var on: ((Browser) -> Bool)?    // set for switches, which show a tick
    var label: ((Browser) -> String)?
    let run: (Browser) -> Void

    var shortcut: String { Prefs.shared.keys[id] ?? key }

    func go(_ b: Browser) {
        let picked = b.pane.picked
        switch needs {
        case .selection where picked.isEmpty, .one where picked.count != 1: return
        case .archive where !(picked.count == 1 && picked.allSatisfy(isArchive)): return
        default: run(b)
        }
    }
    func fits(_ picked: Set<URL>) -> Bool {
        switch needs {
        case .nothing: true
        case .selection: !picked.isEmpty
        case .one: picked.count == 1
        case .archive: picked.count == 1 && picked.allSatisfy(isArchive)
        }
    }

    static func named(_ id: String) -> Cmd? { all.first { $0.id == id } }

    private static func text(_ action: String) { NSApp.sendAction(Selector((action)), to: nil, from: nil) }   // to whatever text field has the keyboard
    private static func view(_ id: String, _ title: String, _ key: String, gap: Bool = false, _ run: @escaping (Pane) -> Void) -> Cmd {
        Cmd(id: id, menu: "View", title: title, key: key, gap: gap, scriptable: true) { run($0.pane) }
    }

    private static func place(_ id: String, _ title: String, _ key: String, gap: Bool = false, _ path: String) -> Cmd {
        Cmd(id: id, menu: "Go", title: title, key: key, gap: gap, scriptable: true) { $0.pane.go(URL(fileURLWithPath: path)) }
    }

    static let all: [Cmd] = [
        Cmd(id: "newTab", menu: "File", title: "New Tab", key: "cmd+t", scriptable: true) { $0.newTab($0.pane.dir); $0.pane.atHome = Prefs.shared.homeOnNewTab },
        Cmd(id: "newWindow", menu: "File", title: "New Window", key: "cmd+n", scriptable: true) { openExtraWindow($0.pane.dir) },
        Cmd(id: "newFolder", menu: "File", title: "New Folder", key: "cmd+shift+n") { $0.newFolder(in: $0.pane.here) },
        Cmd(id: "newFolderWith", menu: "File", title: "New Folder with Selection", key: "ctrl+cmd+n", needs: .selection) { $0.newFolderWithSelection() },
        Cmd(id: "reopenTab", menu: "File", title: "Reopen Closed Tab", key: "cmd+shift+t", scriptable: true) { $0.reopenTab() },
        Cmd(id: "closeTab", menu: "File", title: "Close Tab", key: "cmd+w", gap: true, scriptable: true) { $0.closeTab($0.tab) },
        Cmd(id: "open", menu: "File", title: "Open", key: "cmd+down", needs: .selection) { $0.open($0.pane.picked) },
        Cmd(id: "showPackage", menu: "File", title: "Show Package Contents", key: "", needs: .one) { $0.showPackage($0.pane.picked.first!) },
        Cmd(id: "showOriginal", menu: "File", title: "Show Original", key: "", needs: .one) { $0.showOriginal($0.pane.picked.first!) },
        Cmd(id: "print", menu: "File", title: "Print", key: "cmd+p", needs: .selection) { $0.printFiles($0.pane.picked) },
        Cmd(id: "openTab", menu: "File", title: "Open in New Tab", key: "", needs: .selection) { b in for u in b.pane.picked { b.newTab(item(u).isDir ? u : u.deletingLastPathComponent()) } },
        Cmd(id: "quicklook", menu: "File", title: "Quick Look", key: "cmd+y", needs: .selection) { $0.quickLook($0.pane.picked) },
        Cmd(id: "info", menu: "File", title: "Get Info", key: "cmd+i") { InfoWindows.show($0.target.sorted { $0.path < $1.path }, browser: $0) },
        Cmd(id: "terminal", menu: "File", title: "Open in Terminal", key: "") { b in b.openTerminal(at: b.pane.picked.count == 1 && item(b.pane.picked.first!).isDir ? b.pane.picked.first! : b.pane.here) },
        Cmd(id: "reveal", menu: "File", title: "Show in Finder", key: "", gap: true) { NSWorkspace.shared.activateFileViewerSelecting(Array($0.target)) },
        Cmd(id: "rename", menu: "File", title: "Rename…", key: "f2", needs: .one) { $0.startRename($0.pane.picked) },
        Cmd(id: "batchRename", menu: "File", title: "Rename Items…", key: "cmd+shift+r", needs: .selection) { $0.sheet = .rename($0.pane.shown.map(\.url).filter($0.pane.picked.contains)) },
        Cmd(id: "duplicate", menu: "File", title: "Duplicate", key: "cmd+shift+d", needs: .selection) { $0.duplicate($0.pane.picked) },
        Cmd(id: "alias", menu: "File", title: "Make Alias", key: "ctrl+cmd+a", needs: .selection) { $0.makeAlias($0.pane.picked) },
        Cmd(id: "compress", menu: "File", title: "Compress", key: "", needs: .selection) { $0.compress($0.pane.picked) },
        Cmd(id: "extract", menu: "File", title: "Extract Here", key: "", needs: .archive) { $0.extract($0.pane.picked.first!) },
        Cmd(id: "browseArchive", menu: "File", title: "Browse Archive…", key: "", needs: .archive, gap: true) { $0.sheet = .archive($0.pane.picked.first!) },
        Cmd(id: "copyAcross", menu: "File", title: "Copy to Other Pane", key: "f5", needs: .selection) { $0.sendAcross(move: false) },
        Cmd(id: "moveAcross", menu: "File", title: "Move to Other Pane", key: "f6", needs: .selection, gap: true) { $0.sendAcross(move: true) },
        Cmd(id: "favorite", menu: "File", title: "Add to Favorites", key: "cmd+ctrl+t") { b in for u in b.target where item(u).isDir && !Prefs.shared.favorites.contains(u.path) { Prefs.shared.toggleFavorite(u) } },
        Cmd(id: "dock", menu: "File", title: "Add to Dock", key: "ctrl+shift+cmd+t") { b in for u in b.target where item(u).isDir { if let problem = addToDock(u) { b.failure = problem } } },
        Cmd(id: "tags", menu: "File", title: "Tags…", key: "", needs: .selection) { $0.askTags($0.pane.picked) },
        Cmd(id: "shelf", menu: "File", title: "Add to Shelf", key: "", needs: .selection, gap: true) { $0.addToShelf(Array($0.pane.picked)) },
        Cmd(id: "trash", menu: "File", title: "Move to Trash", key: "cmd+delete", needs: .selection) { $0.trash($0.pane.picked) },
        Cmd(id: "delete", menu: "File", title: "Delete Immediately…", key: "cmd+opt+delete", needs: .selection, gap: true) { if !$0.typing { $0.confirmDelete = $0.pane.picked } },
        Cmd(id: "emptyTrash", menu: "File", title: "Empty Trash…", key: "cmd+shift+delete") { $0.emptyTrash() },
        Cmd(id: "eject", menu: "File", title: "Eject", key: "cmd+e", gap: true) { $0.eject() },
        Cmd(id: "connect", menu: "File", title: "Connect to Server…", key: "cmd+shift+k") { $0.sheet = .connect },

        // Own Undo, Copy and Paste. SwiftUI's file copy (.copyable, .onCopyCommand) duplicates each file into ~/Library/Caches and
        // puts that copy on the clipboard (seen in testing). While typing, the keys go to the text field as usual.
        Cmd(id: "undo", menu: "Undo", title: "Undo", key: "cmd+z", label: { $0.undoStack.last.map { "Undo \($0.name)" } ?? "Undo" }) { if $0.typing { text("undo:") } else { $0.undo() } },
        Cmd(id: "redo", menu: "Undo", title: "Redo", key: "cmd+shift+z", label: { $0.redoStack.last.map { "Redo \($0.name)" } ?? "Redo" }) { if $0.typing { text("redo:") } else { $0.redo() } },
        Cmd(id: "cut", menu: "Edit", title: "Cut", key: "cmd+x") { if $0.typing { text("cut:") } else { $0.cut($0.pane.picked) } },
        Cmd(id: "copy", menu: "Edit", title: "Copy", key: "cmd+c") { if $0.typing { text("copy:") } else { $0.copy($0.pane.picked) } },
        Cmd(id: "paste", menu: "Edit", title: "Paste", key: "cmd+v") { if $0.typing { text("paste:") } else { $0.paste(into: $0.pane.here) } },
        Cmd(id: "selectAll", menu: "Edit", title: "Select All", key: "cmd+a") { _ in text("selectAll:") },
        Cmd(id: "moveHere", menu: "Edit", title: "Move Items Here", key: "cmd+opt+v") { $0.paste(into: $0.pane.here, move: true) },
        Cmd(id: "copyPath", menu: "Edit", title: "Copy Path", key: "cmd+opt+c") { copyPaths($0.target) },
        Cmd(id: "compare", menu: "Edit", title: "Select Differences from Other Pane", key: "shift+f2", gap: true) { $0.selectDifferences() },
        Cmd(id: "find", menu: "Edit", title: "Find", key: "cmd+f", scriptable: true) { $0.find += 1 },
        Cmd(id: "saveSearch", menu: "Edit", title: "Save Search as Smart Folder…", key: "cmd+opt+n") { $0.saveSearch() },
        Cmd(id: "palette", menu: "Edit", title: "Command Palette…", key: "cmd+k", scriptable: true) { $0.sheet = .palette },

        // ⌥⌘ and a digit, where Arke has Ctrl+Shift: on a Mac ⇧⌘3, 4 and 5 are the system's screenshot keys.
        view("iconsXL", "as Extra Large Icons", "cmd+opt+1") { $0.setView(.icons, size: 256) },
        view("iconsL", "as Large Icons", "cmd+opt+2") { $0.setView(.icons, size: 160) },
        view("iconsM", "as Medium Icons", "cmd+opt+3") { $0.setView(.icons, size: 96) },
        view("iconsS", "as Small Icons", "cmd+opt+4") { $0.setView(.icons, size: 48) },
        view("list", "as List", "cmd+opt+5") { $0.setView(.list) },
        view("details", "as Details", "cmd+opt+6") { $0.setView(.details) },
        view("columns", "as Columns", "cmd+opt+7") { $0.setView(.columns) },
        view("gallery", "as Gallery", "cmd+opt+8") { $0.setView(.gallery) },
        view("photos", "as Photos", "cmd+opt+9", gap: true) { $0.setView(.photos) },
        view("bigger", "Bigger Icons", "cmd+=") { $0.zoom(1) },
        view("smaller", "Smaller Icons", "cmd+-") { $0.zoom(-1) },
        view("standard", "Standard Icon Size", "cmd+0", gap: true) { $0.zoom(0) },
        view("groupNone", "No Groups", "") { $0.group = "" },
        view("groupKind", "Group by Kind", "") { $0.group = "kind" },
        view("groupDate", "Group by Date", "") { $0.group = "date" },
        view("groupSize", "Group by Size", "", gap: true) { $0.group = "size" },
        Cmd(id: "folderSizes", menu: "View", title: "Calculate Folder Sizes", key: "", scriptable: true) { $0.pane.measureFolders() },
        Cmd(id: "diskUsage", menu: "View", title: "Show Disk Usage…", key: "", gap: true) { b in b.sheet = .usage(b.pane.picked.count == 1 && item(b.pane.picked.first!).isDir ? b.pane.picked.first! : b.pane.here) },
        Cmd(id: "split", menu: "View", title: "Split View", key: "cmd+d", scriptable: true, on: { $0.tab.panes.count > 1 }) { $0.tab.toggleSplit() },
        Cmd(id: "preview", menu: "View", title: "Preview Pane", key: "cmd+shift+p", scriptable: true, on: { $0.showPreview }) { $0.showPreview.toggle() },
        Cmd(id: "shelfToggle", menu: "View", title: "Shelf", key: "cmd+shift+s", scriptable: true, on: { $0.showShelf }) { $0.showShelf.toggle() },
        Cmd(id: "hidden", menu: "View", title: "Show Hidden Files", key: "cmd+shift+.", scriptable: true, on: { $0.hidden }) { $0.hidden.toggle() },
        Cmd(id: "useGroups", menu: "View", title: "Use Groups", key: "ctrl+cmd+0", scriptable: true, on: { !$0.pane.group.isEmpty }) { $0.pane.group = $0.pane.group.isEmpty ? "kind" : "" },
        Cmd(id: "pathBar", menu: "View", title: "Show Path Bar", key: "cmd+opt+p", scriptable: true, on: { _ in Prefs.shared.showPath }) { _ in Prefs.shared.showPath.toggle() },
        Cmd(id: "statusBar", menu: "View", title: "Show Status Bar", key: "cmd+/", scriptable: true, on: { _ in Prefs.shared.showStatus }) { _ in Prefs.shared.showStatus.toggle() },
        Cmd(id: "toolbar", menu: "View", title: "Show or Hide Toolbar", key: "cmd+opt+t", scriptable: true) { _ in NSApp.keyWindow?.toggleToolbarShown(nil) },
        Cmd(id: "refresh", menu: "View", title: "Refresh", key: "cmd+r", scriptable: true) { $0.pane.refresh(relist: true) },

        Cmd(id: "back", menu: "Go", title: "Back", key: "cmd+[", scriptable: true) { $0.pane.goBack() },
        Cmd(id: "forward", menu: "Go", title: "Forward", key: "cmd+]", scriptable: true) { $0.pane.goForward() },
        Cmd(id: "up", menu: "Go", title: "Enclosing Folder", key: "cmd+up", scriptable: true) { $0.pane.goUp() },
        Cmd(id: "home", menu: "Go", title: "Home", key: "cmd+shift+h", scriptable: true) { $0.pane.atHome = true },
        Cmd(id: "goRecents", menu: "Go", title: "Recents", key: "cmd+shift+f", scriptable: true) { $0.showRecents() },
        place("goDocuments", "Documents", "cmd+shift+o", NSHomeDirectory() + "/Documents"),
        place("goDesktop", "Desktop", "", NSHomeDirectory() + "/Desktop"),
        place("goDownloads", "Downloads", "cmd+opt+l", NSHomeDirectory() + "/Downloads"),
        place("goHomeFolder", "Home Folder", "", NSHomeDirectory()),
        place("goComputer", "Computer", "cmd+shift+c", "/Volumes"),
        Cmd(id: "goAirDrop", menu: "Go", title: "AirDrop", key: "", scriptable: true) { _ in NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app/Contents/Applications/AirDrop.app")) },
        place("goICloud", "iCloud Drive", "cmd+shift+i", iCloudDrive.path),
        place("goApplications", "Applications", "cmd+shift+a", "/Applications"),
        place("goUtilities", "Utilities", "cmd+shift+u", "/Applications/Utilities"),
        place("goTrash", "Trash", "", gap: true, trash.path),
        Cmd(id: "goto", menu: "Go", title: "Go to Folder…", key: "cmd+l", gap: true, scriptable: true) { $0.editPath += 1 },
        Cmd(id: "nextTab", menu: "Go", title: "Next Tab", key: "ctrl+tab", scriptable: true) { $0.selectTab(step: 1) },
        Cmd(id: "prevTab", menu: "Go", title: "Previous Tab", key: "ctrl+shift+tab", scriptable: true) { $0.selectTab(step: -1) },
        Cmd(id: "saveWorkspace", menu: "Go", title: "Save Workspace…", key: "") { $0.saveWorkspace() },
    ]
}

extension FocusedValues { @Entry var browser: Browser? }

/// Opens another window on a folder. Set by the first window, which has SwiftUI's window opener.
@MainActor var openExtraWindow: (URL) -> Void = { _ in }

struct SiftCommands: Commands {
    let main: Browser
    @FocusedValue(\.browser) private var focused
    private var browser: Browser { focused ?? main }   // the window in front, or the first one

    @ViewBuilder private func items(_ menu: String) -> some View {
        let b = browser
        ForEach(Cmd.all.filter { $0.menu == menu }) { c in
            if let on = c.on {
                Toggle(c.title, isOn: Binding(get: { on(b) }, set: { _ in c.go(b) })).keyboardShortcut(Keys.shortcut(c.shortcut))
            } else {
                Button(c.label?(b) ?? c.title) { c.go(b) }.keyboardShortcut(Keys.shortcut(c.shortcut))
            }
            if c.gap { Divider() }
        }
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) { items("File") }
        CommandGroup(replacing: .undoRedo) { items("Undo") }
        CommandGroup(replacing: .pasteboard) { items("Edit") }
        CommandGroup(before: .sidebar) { items("View") }
        CommandMenu("Go") {
            items("Go")
            Menu("Recent Folders") {
                ForEach(Prefs.shared.recents, id: \.self) { path in Button(FileManager.default.displayName(atPath: path)) { browser.pane.go(URL(fileURLWithPath: path)) } }
            }
            Menu("Workspaces") {
                ForEach(Prefs.shared.workspaces.keys.sorted(), id: \.self) { name in Button(name) { browser.loadWorkspace(name) } }
                if !Prefs.shared.workspaces.isEmpty {
                    Divider()
                    Menu("Delete Workspace") {
                        ForEach(Prefs.shared.workspaces.keys.sorted(), id: \.self) { name in Button(name) { Prefs.shared.workspaces[name] = nil } }
                    }
                }
            }
            Menu("Switch to Tab") {
                ForEach(1..<10) { n in
                    Button(n == 9 ? "Last Tab" : "Tab \(n)") { browser.selectTab(number: n) }.keyboardShortcut(KeyEquivalent(Character("\(n)")))
                }
            }
        }
    }
}

@MainActor func copyPaths(_ urls: Set<URL>) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(urls.map(\.path).sorted().joined(separator: "\n"), forType: .string)
}

// MARK: - Command palette (⌘K): type part of a command's or place's name, Return runs it

struct PaletteView: View {
    let browser: Browser
    @State private var text = ""
    @State private var pick = 0
    @FocusState private var typing: Bool

    private struct Entry: Identifiable { let id: String, title: String, detail: String, run: @MainActor () -> Void }

    private var entries: [Entry] {
        let b = browser
        var all = Cmd.all.map { c in Entry(id: c.id, title: c.title, detail: Keys.display(c.shortcut)) { c.go(b) } }
        for url in connected(Prefs.shared.favorites, disks: Sidebar.mounted()).map({ URL(fileURLWithPath: $0) }) {
            all.append(Entry(id: "go:" + url.path, title: "Go to " + FileManager.default.displayName(atPath: url.path), detail: url.path) { b.pane.go(url) })
        }
        for name in Prefs.shared.workspaces.keys.sorted() { all.append(Entry(id: "ws:" + name, title: "Workspace: " + name, detail: "") { b.loadWorkspace(name) }) }
        let ask = text.lowercased().trimmingCharacters(in: .whitespaces)
        guard !ask.isEmpty else { return all }
        let exact = all.filter { $0.title.lowercased().contains(ask) }
        return exact.isEmpty ? all.filter { Query.loose(ask.filter { $0 != " " }, in: $0.title.lowercased()) } : exact
    }

    private func run(_ entry: Entry?) {
        browser.sheet = nil
        if let entry { DispatchQueue.main.async { entry.run() } }   // after the palette has closed, so a command that opens a sheet can
    }

    var body: some View {
        let found = entries
        VStack(spacing: 0) {
            TextField("Type a command or a place", text: $text)
                .textFieldStyle(.plain).font(.title3).padding(12).focused($typing)
                .onSubmit { run(found.indices.contains(pick) ? found[pick] : nil) }
                .onKeyPress(.downArrow) { pick = min(pick + 1, found.count - 1); return .handled }
                .onKeyPress(.upArrow) { pick = max(pick - 1, 0); return .handled }
                .onExitCommand { browser.sheet = nil }
                .onChange(of: text) { pick = 0 }
            Divider()
            ScrollViewReader { reader in
                List(Array(found.enumerated()), id: \.element.id) { index, entry in
                    HStack { Text(entry.title); Spacer(); Text(entry.detail).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head) }
                        .contentShape(Rectangle())
                        .listRowBackground(index == pick ? Color.accentColor.opacity(0.25) : Color.clear)
                        .onTapGesture { run(entry) }
                        .id(entry.id)
                }
                .onChange(of: pick) { if found.indices.contains(pick) { reader.scrollTo(found[pick].id) } }
            }
        }
        .frame(width: 540, height: 380)
        .onAppear { typing = true }
    }
}

// MARK: - Scripting: sift:// links, for Shortcuts, scripts and other apps (`open "sift://open?path=/tmp"`)

extension Browser {
    /// sift://open?path=…  sift://reveal?path=…  sift://search?q=…[&scope=subfolders|mac]  sift://command?id=…
    /// A link can come from anywhere, a web page included, so it can only look around: commands that change files are refused.
    func handle(_ url: URL) {
        guard url.scheme == "sift" else { newTab(item(url).isDir ? url : url.deletingLastPathComponent()); return }
        let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { fields.first { $0.name == name }?.value }
        let file = value("path").map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).standardizedFileURL }
        switch url.host {
        case "open", "reveal":
            guard let file, FileManager.default.fileExists(atPath: file.path) else { failure = "There's nothing at “\(value("path") ?? "")”."; return }
            let folder = item(file).isDir && url.host == "open"
            newTab(folder ? file : file.deletingLastPathComponent())
            if !folder { pane.selection = [file] }
        case "search":
            pane.scope = Scope(rawValue: value("scope") ?? "") ?? .folder
            pane.filter = value("q") ?? ""
        case "command":
            if let c = Cmd.named(value("id") ?? ""), c.scriptable { c.go(self) } else { failure = "A link can't run “\(value("id") ?? "")”." }
        default: failure = "Sift doesn't know the link “\(url.absoluteString)”."
        }
    }

    /// What Get Info, Copy Path and Show in Finder act on: the picked files, or the folder itself when nothing is picked.
    var target: Set<URL> { pane.picked.isEmpty ? [pane.here] : pane.picked }

    // MARK: Workspaces: named sets of tabs

    func saveWorkspace() {
        prompt = Prompt(title: "Save these tabs as a workspace", text: tab.title, button: "Save") { [weak self] name in
            guard let self, !name.isEmpty, let data = try? JSONEncoder().encode(session) else { return }
            Prefs.shared.workspaces[name] = data
        }
    }
    func loadWorkspace(_ name: String) {
        guard let data = Prefs.shared.workspaces[name], let saved = try? JSONDecoder().decode(Session.self, from: data) else { return }
        apply(saved)
    }
}
