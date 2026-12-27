import SwiftUI
import AVKit
import QuickLook
import Quartz
import UniformTypeIdentifiers

// MARK: - Views

struct SiftApp: App {
    @State private var browser = Browser()
    var body: some Scene {
        Window("Sift", id: "main") {
            RootView(browser: browser)
                .onOpenURL { browser.handle($0) }
                .task { if let i = CommandLine.arguments.firstIndex(of: "--script") { await runScript(CommandLine.arguments[i + 1], on: browser) } }
        }
        .defaultSize(width: 1150, height: 700)
        .commands { SiftCommands(main: browser) }
        // Further windows (File > New Window, or "Move Tab to New Window"). Each has its own tabs; only the first window's are saved.
        WindowGroup("Sift", id: "extra", for: String.self) { start in ExtraWindow(start: start.wrappedValue ?? "") }
            .defaultSize(width: 1000, height: 640)
        Settings { SettingsView() }
    }
}

struct ExtraWindow: View {
    @State private var browser: Browser
    /// `start` is a folder's path, then a line break and a random tag that makes each window its own.
    init(start: String) {
        let path = start.split(separator: "\n").first.map(String.init) ?? NSHomeDirectory()
        _browser = State(initialValue: Browser(start: URL(fileURLWithPath: path)))
    }
    var body: some View { RootView(browser: browser) }
}

struct RootView: View {
    @Bindable var browser: Browser
    @FocusState private var searchFocused: Bool
    @Environment(\.openWindow) private var openWindow
    @State private var dragFrom: Double?   // the preview's width when a drag on its edge began
    @State private var columns = NavigationSplitViewVisibility.automatic
    @State private var tucked = false   // the sidebar was hidden because the window got narrow: it comes back when there is room
    private var prefs: Prefs { Prefs.shared }

    /// The panes, the preview, and the shelf and job strips under them.
    private var detail: some View {
        let tab = browser.tab, pane = tab.pane
        return HStack(spacing: 0) {   // not HSplitView: it gave the first pane its minimum width and the second all the rest
            ForEach(tab.panes) { pane in
                if pane !== tab.panes.first { Divider() }
                PaneView(browser: browser, tab: tab, pane: pane)
            }
            if browser.showPreview {
                Divider().overlay {   // drag the edge to size the preview
                    Color.clear.frame(width: 9).contentShape(Rectangle())
                        .gesture(DragGesture().onChanged { drag in
                            let from = dragFrom ?? prefs.previewWidth
                            dragFrom = from
                            prefs.previewWidth = min(800, max(180, from - drag.translation.width))
                        }.onEnded { _ in dragFrom = nil })
                        .onHover { if $0 { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                        .accessibilityLabel("Preview width")
                }
                PreviewPane(url: pane.picked.count == 1 ? pane.picked.first : nil).frame(width: prefs.previewWidth)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if browser.showShelf { ShelfStrip(browser: browser) }
                if browser.jobs.contains(where: \.visible) { JobStrip(browser: browser) }
            }
        }
    }

    /// The chosen layout with its sheets; split from body so the compiler can type-check it in time.
    private var layout: some View {
        Group {
            if prefs.layout == "dock" {   // Settings > Layout: tabs across the top, places in a dock at the bottom
                VStack(spacing: 0) {
                    TabStrip(browser: browser)
                    detail.safeAreaInset(edge: .bottom, spacing: 0) { PlacesDock(browser: browser) }
                }
            } else {
                NavigationSplitView(columnVisibility: $columns) {
                    Sidebar(browser: browser).navigationSplitViewColumnWidth(min: 160, ideal: 210)
                } detail: { detail }
            }
        }
        .frame(minWidth: 300, minHeight: 228)   // as small as a Finder window goes
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in   // Finder drops its sidebar in a narrow window
            if width < 470, columns != .detailOnly { (columns, tucked) = (.detailOnly, true) }
            else if width > 560, tucked { (columns, tucked) = (.automatic, false) }
        }
        .tint(prefs.tint)
        .focusedSceneValue(\.browser, browser)
        .onAppear {
            prefs.applyAppearance()
            NSApp.registerServicesMenuSendTypes([.fileURL, NSPasteboard.PasteboardType("NSFilenamesPboardType")], returnTypes: [])   // Services act on the picked files
            if browser.main { openExtraWindow = { openWindow(id: "extra", value: $0.path + "\n" + UUID().uuidString) } }
        }
        .sheet(item: $browser.sheet) { sheet in
            switch sheet {
            case .rename(let urls): BatchRenameView(browser: browser, urls: urls)
            case .archive(let url): ArchiveView(browser: browser, archive: url)
            case .usage(let url): DiskUsageView(browser: browser, dir: url)
            case .palette: PaletteView(browser: browser)
            case .connect: ConnectView(browser: browser)
            case .clash: if let ask = browser.ask { ClashView(browser: browser, ask: ask) }
            }
        }
    }

    var body: some View {
        let tab = browser.tab, pane = tab.pane
        layout
        .navigationTitle(tab.title)
        .toolbar {
            Button { tab.toggleSplit() } label: { Label("Split View", systemImage: "rectangle.split.2x1") }.help("Split View (⌘D)")
            Button { browser.showPreview.toggle() } label: { Label("Preview Pane", systemImage: "sidebar.right") }.help("Preview Pane (⇧⌘P)")
        }
        .searchable(text: Bindable(pane).filter, prompt: "Name, or type: ext: size: dm: content:")
        .searchScopes(Bindable(pane).scope) { Text("This Folder").tag(Scope.folder); Text("Subfolders").tag(Scope.subfolders); Text("This Mac").tag(Scope.mac) }
        .searchFocused($searchFocused)
        .onChange(of: browser.find) { searchFocused = true }
        .onChange(of: browser.session) { browser.save() }
        .quickLookPreview($browser.preview, in: browser.previewList)
        .alert(browser.prompt?.title ?? "", isPresented: .constant(browser.prompt != nil)) {
            TextField("", text: Binding(get: { browser.prompt?.text ?? "" }, set: { browser.prompt?.text = $0 }))
            Button(browser.prompt?.button ?? "OK") { let p = browser.prompt; browser.prompt = nil; if let p { p.action(p.text) } }
            Button("Cancel", role: .cancel) { browser.prompt = nil }
        }
        .alert(browser.ask.map { "\($0.count) item\($0.count == 1 ? "" : "s") with the same name already exist\($0.count == 1 ? "s" : "") in “\($0.dir.lastPathComponent)”" } ?? "",
               isPresented: .constant(browser.ask != nil && browser.sheet == nil)) {
            Button("Keep Both") { browser.answer(.keepBoth) }
            Button("Replace") { browser.answer(.replace) }
            Button("Skip") { browser.answer(.skip) }
            if (browser.ask?.count ?? 0) > 1 { Button("Choose for Each…") { browser.sheet = .clash } }
            Button("Cancel", role: .cancel) { browser.ask = nil }
        } message: { Text("Replaced items go to the Trash, so Undo can bring them back.") }
        .alert("Delete \(browser.confirmDelete?.count ?? 0) item\(browser.confirmDelete?.count == 1 ? "" : "s") immediately?", isPresented: .constant(browser.confirmDelete != nil)) {
            Button("Delete", role: .destructive) { let urls = browser.confirmDelete ?? []; browser.confirmDelete = nil; browser.deleteForever(urls) }
            Button("Cancel", role: .cancel) { browser.confirmDelete = nil }
        } message: { Text("They won't go to the Trash, and this can't be undone.") }
        .alert("That didn't work", isPresented: .constant(browser.failure != nil)) {
            Button("OK") { browser.failure = nil }
        } message: { Text(browser.failure ?? "") }
    }
}

/// Running file jobs along the bottom of the window.
struct JobStrip: View {
    let browser: Browser
    var body: some View {
        VStack(spacing: 0) {
            Divider()
            ForEach(browser.jobs.filter(\.visible)) { job in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {   // as Finder's copy window: what goes where, then how far and how long
                        HStack(spacing: 8) {
                            Text(job.title).lineLimit(1).truncationMode(.middle).layoutPriority(1)
                            if !job.title.contains(job.detail) { Text(job.detail).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }   // the file inside a folder being copied
                        }
                        let stats = Text(job.paused ? "Paused" : job.stats).font(.callout).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) { ProgressView(value: job.fraction).frame(minWidth: 120, maxWidth: 240); stats.fixedSize() }
                            VStack(alignment: .leading, spacing: 3) { ProgressView(value: job.fraction); stats }   // a narrow window: the bar gets a line to itself
                        }
                    }
                    Spacer(minLength: 0)
                    Button { job.togglePause() } label: { Image(systemName: job.paused ? "play.fill" : "pause.fill") }
                        .help(job.paused ? "Resume" : "Pause").accessibilityLabel(job.paused ? "Resume" : "Pause")
                    Button { job.cancel() } label: { Image(systemName: "xmark.circle.fill") }.help("Cancel").accessibilityLabel("Cancel")
                }
                .buttonStyle(.borderless).padding(.leading, 12).padding(.trailing, 20).padding(.vertical, 6)   // the buttons stay clear of the window's round corner
            }
        }
        .background(.bar)
    }
}

/// The preview of one file, beside the list: the system's own, except for sound.
struct PreviewPane: View {
    let url: URL?
    var body: some View {
        if let url, playsAsSound(url) { SoundPreview(url: url).id(url) } else { SystemPreview(url: url) }
    }
}

/// Sound the Mac can play. MIDI is left to the system's preview: AVPlayer has no instruments for it.
func playsAsSound(_ url: URL) -> Bool {
    guard let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .audio), !type.conforms(to: .midi) else { return false }
    return AVURLAsset.audiovisualTypes().contains { $0.rawValue == type.identifier }
}

/// The cover (or the file's icon) with the player under it. The system's preview lays its play bar over the cover.
struct SoundPreview: View {
    let url: URL
    @State private var cover: NSImage?
    var body: some View {
        VStack(spacing: 12) {
            Image(nsImage: cover ?? NSWorkspace.shared.icon(forFile: url.path)).resizable().aspectRatio(contentMode: .fit)
                .frame(maxWidth: 512).accessibilityHidden(true)
            SoundPlayer(url: url).frame(height: 44)
        }
        .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { _ = Thumbnails.load(item(url), side: 512) { cover = $0 } }
    }
}

struct SoundPlayer: NSViewRepresentable {
    let url: URL
    final class Player: AVPlayerView {
        override func viewDidMoveToWindow() {   // SwiftUI keeps the view when the window closes, and the song would play on
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
            if let window { NotificationCenter.default.addObserver(self, selector: #selector(hush), name: NSWindow.willCloseNotification, object: window) }
        }
        @objc func hush() { player?.pause() }
    }
    func makeNSView(context: Context) -> Player {
        let view = Player()
        view.controlsStyle = .inline
        view.player = AVPlayer(url: url)
        return view
    }
    func updateNSView(_ view: Player, context: Context) {}
    static func dismantleNSView(_ view: Player, coordinator: ()) { view.hush() }
}

struct SystemPreview: NSViewRepresentable {
    let url: URL?
    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal)!
        // Left on, the preview shuts down for good when its window closes, and the next file given to it aborts the app
        // (the window closed and reopened, then any file picked). It is closed below instead, when SwiftUI is done with it.
        view.shouldCloseWithWindow = false
        return view
    }
    static func dismantleNSView(_ view: QLPreviewView, coordinator: ()) { view.close() }
    func updateNSView(_ view: QLPreviewView, context: Context) {
        if (view.previewItem as? NSURL) as URL? != url { view.previewItem = url as NSURL? }
    }
}

struct PaneView: View {
    let browser: Browser
    let tab: Tab
    let pane: Pane
    @State private var typed: String?   // the path being typed (⌘L); nil while the folder buttons show
    @FocusState private var typing: Bool
    private var prefs: Prefs { Prefs.shared }

    private var isActive: Bool { tab.pane === pane }
    private func activate() { tab.active = tab.panes.firstIndex { $0 === pane } ?? 0 }

    var body: some View {
        VStack(spacing: 0) {
            if prefs.showPath || typed != nil {
                pathBar
                Divider()
            }
            if pane.atHome {
                HomeView(browser: browser, pane: pane)
            } else if let error = pane.error {
                ContentUnavailableView {
                    Label("Can't open this folder", systemImage: "lock")
                } description: {
                    Text(pane.blocked ? "macOS keeps this folder private. Turn on Sift under Full Disk Access, then quit and reopen Sift." : error)
                } actions: {
                    if pane.blocked {
                        Button("Open Full Disk Access Settings") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)   // or the path bar and status line float in mid-window
            } else {
                Group {
                    switch pane.view {
                    case .details:
                        FileTable(browser: browser, tab: tab, pane: pane, version: pane.version, selection: pane.selection, searching: pane.searching,
                                  sort: pane.sort, dimmed: browser.dimmed, look: prefs.look, renaming: browser.renaming)
                    case .columns:
                        ColumnsView(browser: browser, tab: tab, pane: pane)
                    case .gallery:   // Finder's Gallery: the picked file large, the folder as a strip under it
                        VStack(spacing: 0) {
                            PreviewPane(url: pane.selection.count == 1 ? pane.selection.first : pane.shown.first?.url)
                            Divider()
                            FileGrid(browser: browser, tab: tab, pane: pane, home: pane, version: pane.version, selection: pane.selection, mode: .gallery,
                                     iconSize: 64, dimmed: browser.dimmed, look: prefs.look)
                                .frame(height: 64 + 28 + 16 * prefs.scale + 30)
                        }
                    default:
                        FileGrid(browser: browser, tab: tab, pane: pane, home: pane, version: pane.version, selection: pane.selection, mode: pane.view,
                                 iconSize: pane.iconSize, dimmed: browser.dimmed, look: prefs.look)
                    }
                }
                    .background(prefs.paneColor)
                    .overlay {
                        if pane.shown.isEmpty && !pane.loading { Text(pane.filter.isEmpty ? "Empty folder" : "No matches").foregroundStyle(.secondary) }
                    }
            }
            if prefs.showStatus && !pane.atHome {
                Divider()
                HStack(spacing: 6) {
                    Text(status)
                    if pane.loading { ProgressView().controlSize(.mini) }
                    Spacer()
                }
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.vertical, 5)   // clear of the window's round corner when no sidebar is beside it
            }
        }
        .frame(minWidth: 260, maxWidth: .infinity)
        .onChange(of: browser.editPath) { if isActive { typed = pane.dir.path } }
        .onChange(of: typing) { if !typing { typed = nil } }   // clicking elsewhere puts the folder buttons back
    }

    private var status: String {
        let count = "\(pane.shown.count) item\(pane.shown.count == 1 ? "" : "s")"
        guard !pane.selection.isEmpty else { return count }
        return count + ", \(pane.selection.count) selected" + (pane.selectionBytes > 0 ? " (\(pane.selectionBytes.formatted(.byteCount(style: .file))))" : "")
    }

    private var pathBar: some View {
        HStack(spacing: 4) {
            Button { activate(); pane.goBack() } label: { Image(systemName: "chevron.left") }.disabled(pane.back.isEmpty).help("Back")
            Button { activate(); pane.goForward() } label: { Image(systemName: "chevron.right") }.disabled(pane.forward.isEmpty).help("Forward")
            Button { activate(); pane.goUp() } label: { Image(systemName: "arrow.up") }.disabled(pane.dir.path == "/").help("Enclosing Folder")
            if let typed {
                TextField("Path", text: Binding(get: { typed }, set: { self.typed = $0 }))
                    .textFieldStyle(.plain).focused($typing)
                    .onAppear { typing = true }
                    .onSubmit { goTyped(typed) }
                    .onExitCommand { self.typed = nil }
                    .onKeyPress(.tab) { self.typed = completePath(typed); return .handled }
                    .help("Type a path. Tab completes a folder name, Return goes there, Esc cancels.")
            } else {
                ViewThatFits(in: .horizontal) {   // a short path sits on the left; a long one scrolls and shows its end
                    crumbs
                    ScrollView(.horizontal, showsIndicators: false) { crumbs }.defaultScrollAnchor(.trailing)
                }
                .layoutPriority(1)   // the path gets the room first; the empty strip takes what is left
                // The empty part of the bar: double-click to type a path
                Color.clear.frame(maxWidth: .infinity, maxHeight: 18).contentShape(Rectangle())
                    .onTapGesture(count: 2) { activate(); typed = pane.dir.path }
            }
            viewMenu
        }
        .buttonStyle(.borderless).padding(.horizontal, 8).padding(.vertical, 5)
        .background(isActive && tab.panes.count > 1 ? Color.accentColor.opacity(0.15) : .clear)
    }

    /// Each pane picks its own view and sort.
    private var viewMenu: some View {
        Menu {
            Picker("View", selection: Binding(get: { pane.view }, set: { pane.setView($0) })) {
                ForEach(ViewMode.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
            }
            .pickerStyle(.inline)
            Picker("Sort By", selection: Binding(get: { pane.sort.key }, set: { pane.setSort(Sort(key: $0, up: pane.sort.up)) })) {
                Text("Name").tag("name"); Text("Kind").tag("kind"); Text("Date Last Opened").tag("opened"); Text("Date Added").tag("added")
                Text("Date Modified").tag("modified"); Text("Date Created").tag("created"); Text("Size").tag("size"); Text("Tags").tag("tags")
            }
            Toggle("Ascending", isOn: Binding(get: { pane.sort.up }, set: { pane.setSort(Sort(key: pane.sort.key, up: $0)) }))
            Picker("Group By", selection: Bindable(pane).group) { Text("None").tag(""); Text("Kind").tag("kind"); Text("Date Modified").tag("date"); Text("Size").tag("size") }
        } label: { Image(systemName: pane.view.symbol) }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("View and sort").accessibilityLabel("View and sort")
    }

    /// Return in the path box: a folder opens; a file opens its folder.
    private func goTyped(_ text: String) {
        let url = URL(fileURLWithPath: (text.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath).standardizedFileURL
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { browser.failure = "There's nothing at “\(url.path)”."; return }
        typed = nil
        pane.go(isDir.boolValue ? url : url.deletingLastPathComponent())
    }

    private var crumbs: some View {
        HStack(spacing: 2) {
            ForEach(pane.crumbs, id: \.self) { u in
                if u != pane.crumbs.first { Image(systemName: "chevron.compact.right").foregroundStyle(.tertiary) }
                Button(FileManager.default.displayName(atPath: u.path)) { activate(); pane.go(u) }
            }
        }
        .fixedSize()
    }
}
