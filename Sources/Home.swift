import SwiftUI

// MARK: - Sidebar, folder tree, Home page and shelf

extension View {
    /// Calls `action` with the files dropped here, and `spring` when files are held over it for a moment.
    func onFiles(spring: (@MainActor () -> Void)? = nil, _ action: @escaping @MainActor ([URL]) -> Void) -> some View { modifier(FileDrop(spring: spring, action: action)) }
    /// Files dropped here are copied into the folder.
    func acceptsFiles(_ browser: Browser, spring: (@MainActor () -> Void)? = nil, into dir: @escaping () -> URL) -> some View {
        onFiles(spring: spring) { browser.drop($0, into: dir()) }
    }
}

private struct FileDrop: ViewModifier {
    let spring: (@MainActor () -> Void)?, action: @MainActor ([URL]) -> Void
    @State private var over = false
    func body(content: Content) -> some View {
        content.onDrop(of: [.fileURL], isTargeted: $over) { providers in
            Task { @MainActor in
                var urls: [URL] = []
                for p in providers {
                    if let u = await withCheckedContinuation({ c in _ = p.loadObject(ofClass: URL.self) { url, _ in c.resume(returning: url) } }) { urls.append(u) }
                }
                action(urls)
            }
            return true
        }
        .task(id: over) {   // as Finder's spring-loaded folders: resting on it opens it, and the drag goes on from there
            guard over, let spring else { return }
            try? await Task.sleep(for: .seconds(0.7))
            if !Task.isCancelled { spring() }
        }
    }
}

struct FileIcon: View {
    let url: URL
    var size: CGFloat = 16
    var body: some View { Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: size, height: size) }
}

/// The outline glyph Finder's sidebar shows for a place. Finder draws these with SF Symbols; Applications and AirDrop keep the system's own sidebar art.
@MainActor func sidebarGlyph(_ url: URL) -> Image {
    let home = NSHomeDirectory(), path = url.standardizedFileURL.path
    let symbols: [String: String] = [home: "house", home + "/Desktop": "menubar.dock.rectangle", home + "/Documents": "doc", home + "/Downloads": "arrow.down.circle",
                                     home + "/Movies": "film", home + "/Music": "music.note", home + "/Pictures": "photo", home + "/Developer": "hammer",
                                     home + "/Public": "person.2", iCloudDrive.path: "icloud", trash.path: "trash", "/": "internaldrive"]
    if path == "/Applications" { return systemSidebarArt("ApplicationsFolder") }
    if let name = symbols[path] { return Image(systemName: name) }
    if path.hasPrefix(home + "/Library/CloudStorage/") { return cloudLogo(url) }
    if (try? url.resourceValues(forKeys: [.isVolumeKey]))?.isVolume == true {
        let network = (try? url.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal == false
        return Image(systemName: network ? "server.rack" : "externaldrive")
    }
    return Image(systemName: item(url).isDir ? "folder" : "doc")
}
/// One of the template icons the system keeps for Finder's sidebar (CoreTypes).
@MainActor func systemSidebarArt(_ name: String) -> Image {
    if let known = glyphs[name] { return known }
    let art = NSImage(contentsOfFile: "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/Sidebar\(name).icns")
    art?.isTemplate = true
    let image = art.map { Image(nsImage: $0) } ?? Image(systemName: "folder")
    glyphs[name] = image
    return image
}
@MainActor private var glyphs: [String: Image] = [:]
/// A cloud service's logo, from the app that provides the folder (Google Drive keeps one for Finder's sidebar); a cloud otherwise.
@MainActor private func cloudLogo(_ url: URL) -> Image {
    if url.lastPathComponent.hasPrefix("GoogleDrive-"),
       let drive = Bundle(path: "/Applications/Google Drive.app/Contents/PlugIns/DFSFileProviderExtension.appex")?.image(forResource: "google_symbols/drive") {
        drive.isTemplate = true
        return Image(nsImage: drive)
    }
    return Image(systemName: "cloud")
}
/// `--demo` (for README pictures): the home folder is called "user", and cloud accounts and the folder tree are left out.
let demoMode = CommandLine.arguments.contains("--demo")

let iCloudDrive = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Mobile Documents/com~apple~CloudDocs")
let trash = URL(fileURLWithPath: NSHomeDirectory() + "/.Trash")

/// How macOS's Dock keeps a folder on its right-hand side.
func dockTile(_ url: URL) -> [String: Any] {
    ["tile-type": "directory-tile", "tile-data": ["file-data": ["_CFURLString": url.absoluteString, "_CFURLStringType": 15], "file-type": 2]]
}
/// Adds the folder to macOS's Dock, as Finder's Add to Dock does; says what went wrong, if anything.
/// The Dock only reads its list when it starts, so it is restarted.
func addToDock(_ url: URL) -> String? {
    let dock = "com.apple.dock" as CFString, key = "persistent-others" as CFString
    let old = CFPreferencesCopyAppValue(key, dock)
    // A list that can't be read must not be replaced by a one-folder list
    guard let tiles = old == nil ? [] : old as? [[String: Any]] else { return "Couldn't read the Dock's list of folders." }
    let there = tiles.contains { (($0["tile-data"] as? [String: Any])?["file-data"] as? [String: Any])?["_CFURLString"] as? String == url.absoluteString }
    if there { return nil }
    CFPreferencesSetAppValue(key, (tiles + [dockTile(url)]) as CFArray, dock)
    guard CFPreferencesAppSynchronize(dock) else { return "Couldn't save the Dock's list of folders." }
    let restart = Process()
    restart.executableURL = URL(fileURLWithPath: "/usr/bin/killall"); restart.arguments = ["Dock"]
    do { try restart.run() } catch { return error.localizedDescription }
    return nil
}

struct Sidebar: View {
    @Bindable var browser: Browser
    @State private var drives = Sidebar.mounted()
    private var prefs: Prefs { Prefs.shared }

    static let places: [URL] = Prefs.finderFavorites.map { URL(fileURLWithPath: $0) }
    static func mounted() -> [URL] {
        FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: .skipHiddenVolumes) ?? []
    }
    /// Google Drive, Dropbox, OneDrive and the like: the folders the Mac's cloud services keep, named as Finder names them.
    static func clouds() -> [URL] {
        let root = URL(fileURLWithPath: NSHomeDirectory() + "/Library/CloudStorage")
        return ((try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []).sorted { $0.path < $1.path }
    }
    static func cloudName(_ url: URL) -> String {
        let raw = url.lastPathComponent, parts = raw.split(separator: "-", maxSplits: 1)
        guard parts.count == 2 else { return raw }
        let service = parts[0].replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)   // GoogleDrive → Google Drive
        return "\(service) - \(parts[1])"
    }

    var body: some View {
        List(selection: $browser.current) {
            ForEach(prefs.sidebar.filter { !$0.hasPrefix("-") && !(demoMode && $0 == "Folders") }, id: \.self) { section in
                switch section {
                case "Tabs": tabs
                case "Favorites": favorites
                case "Locations": locations
                case "Tags": tagList
                case "Smart Folders": if !prefs.searches.isEmpty { smartFolders }
                case "Folders":
                    Section("Folders") {
                        TreeRow(browser: browser, url: FileManager.default.homeDirectoryForCurrentUser)
                        TreeRow(browser: browser, url: URL(fileURLWithPath: "/"))
                    }
                default: EmptyView()
                }
            }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in drives = Sidebar.mounted() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in drives = Sidebar.mounted() }
    }

    private var tabs: some View {
        Section("Tabs") {
            ForEach(browser.tabs) { tab in
                HStack {
                    Label(tab.title, systemImage: tab.pinned ? "pin.fill" : tab.pane.atHome ? "house" : tab.panes.count > 1 ? "rectangle.split.2x1" : "folder")
                    Spacer()
                    if !tab.pinned {
                        Button { browser.closeTab(tab) } label: { Image(systemName: "xmark") }
                            .buttonStyle(.plain).foregroundStyle(.secondary).help("Close Tab").accessibilityLabel("Close Tab")
                    }
                }
                .tag(tab.id)
                .acceptsFiles(browser, spring: { browser.current = tab.id }) { tab.pane.dir }
                .contextMenu { TabMenu(browser: browser, tab: tab) }
            }
            .onMove { browser.tabs.move(fromOffsets: $0, toOffset: $1) }
            Button { browser.newTab(browser.pane.dir) } label: { Label("New Tab", systemImage: "plus") }
                .buttonStyle(.plain).foregroundStyle(.secondary)
        }
    }

    private var favorites: some View {
        Section {
            ForEach(connected(prefs.favorites, disks: drives), id: \.self) { path in
                let url = URL(fileURLWithPath: path, isDirectory: true)
                place(url).contextMenu {   // Finder's menu for a sidebar folder
                    if path != "/" && drives.contains(where: { $0.path == path }) {   // a disk kept in Favorites is still a disk
                        Button("Eject “\(url.lastPathComponent)”", systemImage: "eject") { browser.eject(url) }
                        Divider()
                    }
                    Button("Open in New Tab", systemImage: "arrow.up.forward.square") { browser.newTab(url) }
                    Button("Show in Enclosing Folder", systemImage: "arrow.up.folder") { browser.pane.go(url.deletingLastPathComponent()); browser.pane.selection = [url] }
                    Divider()
                    Button("Remove from Sidebar", systemImage: "xmark") { prefs.favorites.removeAll { $0 == path } }
                    Divider()
                    Button("Get Info", systemImage: "info.circle") { InfoWindows.show([url], browser: browser) }
                    Button("Rename “\(url.lastPathComponent)”", systemImage: "pencil") {
                        browser.prompt = Prompt(title: "Rename", text: url.lastPathComponent, button: "Rename") { browser.rename(url, to: $0) }
                    }
                    .disabled(!FileManager.default.isDeletableFile(atPath: path))   // Desktop, Documents, disks: macOS refuses
                    Button("Add to Dock", systemImage: "dock.arrow.down.rectangle") { if let problem = addToDock(url) { browser.failure = problem } }
                }
            }
            .onMove {
                var shown = connected(prefs.favorites, disks: drives)
                shown.move(fromOffsets: $0, toOffset: $1)
                prefs.favorites = reordered(prefs.favorites, shown: shown)
            }
        } header: {
            Text("Favorites").onFiles { urls in for u in urls where item(u).isDir && !prefs.favorites.contains(u.path) { prefs.favorites.append(u.path) } }
        }
    }

    /// Finder's colour tags: a click lists every file on the Mac that has the tag.
    private var tagList: some View {
        Section("Tags") {
            ForEach(Tags.colours.indices, id: \.self) { n in
                Button { browser.showTag(Tags.colours[n].name) } label: {
                    HStack(spacing: 7) {
                        Circle().fill(Color(nsColor: Tags.colours[n].colour)).frame(width: 10, height: 10).frame(width: 18)
                        Text(Tags.colours[n].name)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
    /// Saved searches (Edit > Save Search as Smart Folder…).
    private var smartFolders: some View {
        Section("Smart Folders") {
            ForEach(prefs.searches, id: \.self) { saved in
                row(Image(systemName: "gearshape"), String(saved.prefix { $0 != "\t" }), current: false) { browser.openSearch(saved) }
                    .contextMenu { Button("Delete Smart Folder", systemImage: "trash") { prefs.searches.removeAll { $0 == saved } } }
            }
        }
    }

    /// As in Finder: iCloud Drive, cloud services, AirDrop, Trash, then disks and servers other than the startup disk.
    private var locations: some View {
        Section("Locations") {
            if FileManager.default.fileExists(atPath: iCloudDrive.path) { place(iCloudDrive, name: "iCloud Drive") }
            ForEach(demoMode ? [] : Sidebar.clouds(), id: \.self) { place($0, name: Sidebar.cloudName($0)) }
            row(systemSidebarArt("AirDrop"), "AirDrop", current: false) {   // AirDrop lives in Finder; Sift opens it there
                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app/Contents/Applications/AirDrop.app"))
            }
            place(trash, name: "Trash").contextMenu {
                // Sift may not list the Trash (macOS asks for Full Disk Access); Finder always can.
                Button("Open in Finder") { NSWorkspace.shared.open(trash) }
                Button("Empty Trash…", systemImage: "trash") { browser.emptyTrash() }
            }
            ForEach(drives.filter { $0.path != "/" && !prefs.favorites.contains($0.path) }, id: \.self) { drive in
                place(drive).contextMenu {
                    Button("Eject", systemImage: "eject") { browser.eject(drive) }
                }
            }
            Button { browser.sheet = .connect } label: { Label("Connect to Server…", systemImage: "network") }.buttonStyle(.plain).foregroundStyle(.secondary)
        }
    }

    private func place(_ url: URL, name: String? = nil) -> some View {
        row(sidebarGlyph(url), name ?? (demoMode && url.path == NSHomeDirectory() ? "user" : FileManager.default.displayName(atPath: url.path)), current: !browser.pane.atHome && browser.pane.dir.standardizedFileURL.path == url.standardizedFileURL.path) {
            browser.pane.go(url)
        }
        .acceptsFiles(browser) { url }
    }
    /// One line: glyph and name, blue when it is the folder being shown (as Finder marks it).
    private func row(_ glyph: Image, _ title: String, current: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                glyph.resizable().renderingMode(.template).aspectRatio(contentMode: .fit).fontWeight(.regular).frame(width: 18, height: 16)
                Text(title).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .foregroundStyle(current ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(current ? RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.08)).padding(.horizontal, 10) : nil)
    }
}

/// A tab's right-click menu, in the sidebar and in the tab strip.
struct TabMenu: View {
    let browser: Browser, tab: Tab
    var body: some View {
        Button("Rename Tab…") {
            browser.prompt = Prompt(title: "Tab name", text: tab.title, button: "Rename") { tab.name = $0.isEmpty ? nil : $0 }
        }
        Button(tab.pinned ? "Unpin Tab" : "Pin Tab") { browser.togglePin(tab) }
        Button("Duplicate Tab") { browser.newTab(tab.pane.dir) }
        Button("Move Tab to New Window") { openExtraWindow(tab.pane.dir); if browser.tabs.count > 1 { browser.closeTab(tab) } }   // the Mac's "drag a tab out"
        Divider()
        Button("Close Tab") { browser.closeTab(tab) }
        Button("Close Other Tabs") { browser.closeOthers(tab) }
    }
}

/// One folder in the sidebar's tree. Its subfolders are read the first time it is opened.
struct TreeRow: View {
    let browser: Browser, url: URL
    @State private var open = false
    @State private var kids: [URL]?

    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            ForEach(kids ?? [], id: \.self) { TreeRow(browser: browser, url: $0) }
        } label: {
            Button { browser.pane.go(url) } label: {
                HStack(spacing: 6) { FileIcon(url: url); Text(FileManager.default.displayName(atPath: url.path)).lineLimit(1); Spacer() }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .acceptsFiles(browser) { url }
        }
        .onChange(of: open) {
            // shortcut: read once, on the main thread, and not refreshed; close and reopen the row to see new folders.
            if open && kids == nil { kids = arrange(((try? list(url, hidden: browser.hidden)) ?? []).filter(\.isDir), filter: "", sort: Sort()).map(\.url) }
        }
    }
}

/// Files opened lately, newest first (what Spotlight knows of the last two weeks).
func recentFiles() async -> [URL] {
    await Task.detached {
        let p = Process(), out = Pipe()
        (p.executableURL, p.standardOutput, p.standardError) = (URL(fileURLWithPath: "/usr/bin/mdfind"), out, FileHandle.nullDevice)
        p.arguments = ["-onlyin", NSHomeDirectory(), "kMDItemLastUsedDate >= $time.now(-1209600) && kMDItemContentTypeTree != 'public.folder'"]
        guard (try? p.run()) != nil else { return [] }
        let found = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").prefix(400).map { URL(fileURLWithPath: String($0)) }
        func used(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentAccessDateKey]))?.contentAccessDate ?? .distantPast }
        return found.filter { !$0.path.contains("/Library/") }.map { ($0, used($0)) }.sorted { $0.1 > $1.1 }.prefix(14).map(\.0)
    }.value
}

/// The start page: favourite places, drives with their free space, and what was open lately.
struct HomeView: View {
    let browser: Browser, pane: Pane
    @State private var recent: [URL] = []
    @State private var drives = Sidebar.mounted()
    private var prefs: Prefs { Prefs.shared }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                block("Places") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10, alignment: .leading)], alignment: .leading, spacing: 10) {
                        ForEach(connected(prefs.favorites, disks: drives).map { URL(fileURLWithPath: $0) }, id: \.self) { url in
                            Button { pane.go(url) } label: {
                                HStack(spacing: 8) { FileIcon(url: url, size: 28); Text(FileManager.default.displayName(atPath: url.path)).lineLimit(1); Spacer() }
                                    .padding(8).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8)).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                block("Drives") {
                    ForEach(drives, id: \.self) { drive in
                        let v = try? drive.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
                        let total = Double(v?.volumeTotalCapacity ?? 0), free = Double(v?.volumeAvailableCapacityForImportantUsage ?? 0)
                        Button { pane.go(drive) } label: {
                            HStack(spacing: 10) {
                                FileIcon(url: drive, size: 28)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(FileManager.default.displayName(atPath: drive.path))
                                    ProgressView(value: total > 0 ? min(1, max(0, 1 - free / total)) : 0).frame(maxWidth: 320)
                                    Text("\(Int64(free).formatted(.byteCount(style: .file))) free of \(Int64(total).formatted(.byteCount(style: .file)))").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                if !prefs.recents.isEmpty { block("Recent Folders") { ForEach(prefs.recents.map { URL(fileURLWithPath: $0) }, id: \.self) { row($0) { pane.go($0) } } } }
                if !recent.isEmpty { block("Recent Files") { ForEach(recent, id: \.self) { row($0) { NSWorkspace.shared.open($0) } } } }
            }
            .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        }
        .task { recent = await recentFiles() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in drives = Sidebar.mounted() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in drives = Sidebar.mounted() }
    }

    private func block(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) { Text(title).font(.headline); content() }
    }
    private func row(_ url: URL, action: @escaping (URL) -> Void) -> some View {
        Button { action(url) } label: {
            HStack(spacing: 8) {
                FileIcon(url: url)
                Text(url.lastPathComponent).lineLimit(1)
                Text(url.deletingLastPathComponent().path).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { Button("Show in Its Folder") { pane.go(url.deletingLastPathComponent()); pane.selection = [url] } }
    }
}

/// A strip along the bottom that holds files while you go somewhere else, then copies or moves them there.
struct ShelfStrip: View {
    @Bindable var browser: Browser

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                Image(systemName: "tray").foregroundStyle(.secondary)
                if browser.shelf.isEmpty { Text("Shelf: drop files here to carry them to another folder").foregroundStyle(.secondary) }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(browser.shelf, id: \.self) { url in
                            HStack(spacing: 4) {
                                FileIcon(url: url)
                                Text(url.lastPathComponent).lineLimit(1)
                                Button { browser.shelf.removeAll { $0 == url } } label: { Image(systemName: "xmark") }
                                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Take off the shelf").accessibilityLabel("Take \(url.lastPathComponent) off the shelf")
                            }
                            .padding(.horizontal, 6).padding(.vertical, 3).background(.quaternary.opacity(0.6), in: Capsule()).help(url.path)
                        }
                    }
                }
                Spacer()
                if !browser.shelf.isEmpty {
                    Button("Copy Here") { browser.transfer(browser.shelf, to: browser.pane.here, move: false) }
                    Button("Move Here") { browser.transfer(browser.shelf, to: browser.pane.here, move: true); browser.shelf = [] }
                    Button("Clear") { browser.shelf = [] }
                }
                Button { browser.showShelf = false } label: { Image(systemName: "chevron.down") }.buttonStyle(.plain).help("Hide the shelf").accessibilityLabel("Hide the shelf")
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
        }
        .background(.bar)
        .onFiles { browser.addToShelf($0) }
    }
}
