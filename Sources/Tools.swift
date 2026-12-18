import SwiftUI
import NetFS

// MARK: - Get Info, batch rename, archives, name clashes, servers

/// Folder sizes that were asked for (View > Calculate Folder Sizes), kept until the app quits.
@MainActor enum FolderSizes { static var known: [URL: Int64] = [:] }

/// Get Info windows: one per file, as in Finder. A file that already has one gets it brought forward.
@MainActor enum InfoWindows {
    private static var open: [URL: NSWindow] = [:]
    private static var corner = NSPoint.zero

    static func show(_ urls: [URL], browser: Browser) {
        for url in urls.prefix(10) {   // shortcut: at most 10 windows per go, a stop against Select All + Get Info; raise it if that is ever too few
            if let w = open[url] { w.makeKeyAndOrderFront(nil); continue }
            let w = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            w.title = FileManager.default.displayName(atPath: url.path) + " Info"
            w.representedURL = url
            w.isReleasedWhenClosed = false
            w.contentViewController = NSHostingController(rootView: InfoView(browser: browser, url: url) { [weak w] in w?.close() }.tint(Prefs.shared.tint))
            if open.isEmpty { w.center() }
            corner = w.cascadeTopLeft(from: open.isEmpty ? .zero : corner)
            w.makeKeyAndOrderFront(nil)
            open[url] = w
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
                MainActor.assumeIsolated { open[url] = nil }
            }
        }
    }
}

/// Get Info, laid out like Finder's: sections that fold. Read-only, except that the name can be changed.
struct InfoView: View {
    let browser: Browser, url: URL, close: () -> Void
    private let facts: [FileAttributeKey: Any], values: URLResourceValues?
    @State private var size: Int64?
    @State private var name: String
    @State private var picture: NSImage?
    @State private var tags: String
    @State private var locked: Bool
    @State private var comment: String
    @State private var mode: Int
    @State private var opener: URL?   // Open with: the app chosen for files of this kind
    @State private var shown: Set<String> = ["General", "More Info", "Name & Extension", "Open with", "Preview", "Sharing & Permissions"]

    init(browser: Browser, url: URL, close: @escaping () -> Void) {
        (self.browser, self.url, self.close) = (browser, url, close)
        facts = (try? FileManager.default.attributesOfItem(atPath: url.path)) ?? [:]
        values = try? url.resourceValues(forKeys: [.localizedTypeDescriptionKey, .isVolumeKey, .volumeLocalizedFormatDescriptionKey, .volumeTotalCapacityKey,
                                                   .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
        _tags = State(initialValue: Tags.of(url).joined(separator: ", "))
        _locked = State(initialValue: (try? url.resourceValues(forKeys: [.isUserImmutableKey]))?.isUserImmutable == true)
        _comment = State(initialValue: MDItemCreateWithURL(nil, url as CFURL).flatMap { MDItemCopyAttribute($0, kMDItemFinderComment) as? String } ?? "")
        _mode = State(initialValue: facts[.posixPermissions] as? Int ?? 0)
        _opener = State(initialValue: NSWorkspace.shared.urlForApplication(toOpen: url))
        _name = State(initialValue: values?.isVolume == true ? FileManager.default.displayName(atPath: url.path) : url.lastPathComponent)
    }

    private var isVolume: Bool { values?.isVolume == true }
    private func date(_ key: FileAttributeKey) -> String? { (facts[key] as? Date)?.formatted(date: .long, time: .shortened) }
    private func bytes(_ n: Int64) -> String { n.formatted(.byteCount(style: .file)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                FileIcon(url: url, size: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text(FileManager.default.displayName(atPath: url.path)).font(.system(size: 13, weight: .bold)).lineLimit(2)
                    if let modified = date(.modificationDate) { Text("Modified: \(modified)").foregroundStyle(.secondary) }
                }
            }
            .padding(12)
            TextField("Add Tags…", text: $tags).textFieldStyle(.roundedBorder).padding(.horizontal, 12).padding(.bottom, 10)
                .onSubmit { browser.setTags([Tags.parse(tags)], on: [url]) }
                .help("Tags, separated by commas. Return saves them.")
            section("General") { general }
            section("More Info") { more }
            section("Name & Extension") {
                TextField("", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .disabled(!FileManager.default.isDeletableFile(atPath: url.path))   // disks, Desktop, Documents: macOS refuses
                    // shortcut: the window closes after a rename, because it is tied to the old address; keep it open if that gets annoying
                    .onSubmit { if name != url.lastPathComponent { browser.rename(url, to: name); close() } }
            }
            if !isVolume && !item(url).isDir { section("Open with") { openWith } }
            section("Comments") {
                TextField("", text: $comment, axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(1...4)
                    .onSubmit {   // Finder keeps the comments; it is asked to save them
                        if let problem = tellFinder("set comment of (POSIX file \(scriptText(url.path)) as alias) to \(scriptText(comment))") { browser.failure = problem }
                    }
                    .help("Return saves the comment.")
            }
            section("Preview") {
                Image(nsImage: picture ?? NSWorkspace.shared.icon(forFile: url.path)).resizable().aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity).frame(height: 128)
                HStack {   // Finder: paste a picture onto the icon. Here: pick one.
                    Button("Choose Icon…") {
                        let panel = NSOpenPanel()
                        panel.allowedContentTypes = [.image]
                        if panel.runModal() == .OK, let image = panel.url.flatMap(NSImage.init(contentsOf:)) { setIcon(image) }
                    }
                    Button("Reset Icon") { setIcon(nil) }
                }
                .controlSize(.small).disabled(isVolume)
            }
            section("Sharing & Permissions") { sharing }
        }
        .font(.system(size: 12))
        .frame(width: 290)
        .fixedSize(horizontal: false, vertical: true)
        .task {
            _ = Thumbnails.load(item(url), side: 256) { picture = $0 }
            if !isVolume { let u = url; size = await Task.detached { treeSize(u) }.value }   // a whole disk is read from its capacity, not added up
        }
    }

    @ViewBuilder private var general: some View {
        Grid(alignment: .leading, horizontalSpacing: 5, verticalSpacing: 3) {
            fact("Kind", values?.localizedTypeDescription ?? "--")
            if !isVolume {
                fact("Size", size.map { "\($0.formatted()) bytes (\(bytes($0)))" } ?? "Adding up…")
                fact("Where", url.deletingLastPathComponent().path)
            }
            if let made = date(.creationDate) { fact("Created", made) }
            if let changed = date(.modificationDate) { fact("Modified", changed) }
            if !isVolume {
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    Toggle("Locked", isOn: Binding(get: { locked }, set: { on in
                        var file = url, change = URLResourceValues()
                        change.isUserImmutable = on
                        do { try file.setResourceValues(change); locked = on } catch { browser.failure = error.localizedDescription }
                    }))
                }
            }
            if isVolume, let total = values?.volumeTotalCapacity.map(Int64.init), let free = values?.volumeAvailableCapacityForImportantUsage {
                fact("Format", values?.volumeLocalizedFormatDescription ?? "--")
                fact("Capacity", bytes(total))
                fact("Available", bytes(free) + ((values?.volumeAvailableCapacity).map { " (\(bytes(max(0, free - Int64($0)))) purgeable)" } ?? ""))
                fact("Used", "\((total - free).formatted()) bytes (\(bytes(total - free)))")
            }
        }
    }

    /// What Spotlight knows beyond the basics; "--" when it knows nothing, as in Finder.
    @ViewBuilder private var more: some View {
        let width: Int? = spotlight(kMDItemPixelWidth), height: Int? = spotlight(kMDItemPixelHeight)
        let length: Double? = spotlight(kMDItemDurationSeconds), opened: Date? = spotlight(kMDItemLastUsedDate), from: [String]? = spotlight(kMDItemWhereFroms)
        if width == nil && length == nil && opened == nil && from?.first == nil { Text("--").foregroundStyle(.secondary) }
        Grid(alignment: .leading, horizontalSpacing: 5, verticalSpacing: 3) {
            if let width, let height { fact("Dimensions", "\(width) × \(height)") }
            if let length { fact("Duration", Duration.seconds(length).formatted(.time(pattern: .hourMinuteSecond))) }
            if let opened { fact("Last opened", opened.formatted(date: .long, time: .shortened)) }
            if let source = from?.first { fact("Where from", source) }
        }
    }

    /// Finder's "Open with": the app for this kind of file, and Change All to make it the one for every file of the kind.
    @ViewBuilder private var openWith: some View {
        let apps = ([opener].compactMap { $0 } + NSWorkspace.shared.urlsForApplications(toOpen: url)).reduce(into: [URL]()) { out, app in
            if !out.contains(where: { $0.lastPathComponent == app.lastPathComponent }) { out.append(app) }
        }
        Picker("", selection: $opener) {
            ForEach(apps, id: \.self) { app in Text(FileManager.default.displayName(atPath: app.path)).tag(Optional(app)) }
        }
        .labelsHidden()
        Text("Use this application to open all documents like this one.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Button("Change All…") {
            guard let opener, let kind = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType else { return }
            NSWorkspace.shared.setDefaultApplication(at: opener, toOpen: kind) { error in
                if let error { Task { @MainActor in browser.failure = error.localizedDescription } }
            }
        }
        .controlSize(.small).disabled(opener == nil || opener == NSWorkspace.shared.urlForApplication(toOpen: url))
    }

    private func setIcon(_ image: NSImage?) {
        if !NSWorkspace.shared.setIcon(image, forFile: url.path) { browser.failure = "The icon of “\(url.lastPathComponent)” can't be changed." }
        picture = nil
        for p in browser.tab.panes { p.refresh(relist: true) }
    }

    @ViewBuilder private var sharing: some View {
        let fm = FileManager.default, mine = (facts[.ownerAccountID] as? NSNumber)?.uint32Value == getuid()
        Text(fm.isWritableFile(atPath: url.path) ? "You can read and write" : fm.isReadableFile(atPath: url.path) ? "You can only read" : "You have no access")
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
            GridRow { Text("Name"); Text("Privilege") }.foregroundStyle(.secondary)
            Divider()
            who("person.circle", facts[.ownerAccountName] as? String ?? "owner", 6, mine)
            who("person.2.fill", facts[.groupOwnerAccountName] as? String ?? "group", 3, mine)
            who("person.3.fill", "everyone", 0, mine)
        }
        .padding(8)
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(.quaternary))
        Text(InfoView.readable(mode)).foregroundStyle(.secondary).textSelection(.enabled)
    }

    private func spotlight<T>(_ key: CFString) -> T? {
        MDItemCreateWithURL(nil, url as CFURL).flatMap { MDItemCopyAttribute($0, key) as? T }
    }
    /// One line of the permissions table. The file's owner can change it, as in Finder.
    private func who(_ symbol: String, _ name: String, _ shift: Int, _ mine: Bool) -> some View {
        GridRow {
            Label(name, systemImage: symbol).lineLimit(1).fixedSize()
            Picker("", selection: Binding(get: { (mode >> shift) & 6 }, set: { privilege in
                let new = InfoView.changed(mode, shift: shift, privilege: privilege, folder: item(url).isDir || isVolume)
                do { try FileManager.default.setAttributes([.posixPermissions: new], ofItemAtPath: url.path); mode = new } catch { browser.failure = error.localizedDescription }
            })) {
                Text("Read & Write").tag(6); Text("Read only").tag(4); Text("Write only (Drop Box)").tag(2); Text("No Access").tag(0)
            }
            .labelsHidden().controlSize(.small).disabled(!mine)
        }
    }
    private func fact(_ name: String, _ value: String) -> some View {
        GridRow {
            Text(name + ":").gridColumnAlignment(.trailing)
            Text(value).textSelection(.enabled).lineLimit(4).fixedSize(horizontal: false, vertical: true)
        }
    }
    /// A divider, a title that folds the section, and the section when it is unfolded.
    private func section<V: View>(_ title: String, @ViewBuilder _ content: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            Button { shown.formSymmetricDifference([title]) } label: {
                HStack(spacing: 6) {
                    Image(systemName: shown.contains(title) ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary).frame(width: 10)
                    Text(title + ":").fontWeight(.semibold)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).padding(.horizontal, 12)
            if shown.contains(title) { VStack(alignment: .leading, spacing: 6) { content() }.padding(.leading, 28).padding(.trailing, 12) }
        }
        .padding(.bottom, 8)
    }

    /// 0o755 → "rwxr-xr-x (755)"
    static func readable(_ mode: Int) -> String {
        let letters = (0..<9).map { bit in mode & (1 << (8 - bit)) != 0 ? ["r", "w", "x"][bit % 3] : "-" }.joined()
        return "\(letters) (\(String(mode & 0o777, radix: 8)))"
    }
    /// The file's mode after the owner (shift 6), the group (3) or everyone (0) gets a privilege: 6 read & write, 4 read only, 2 write only, 0 none.
    /// A folder can only be looked into with "x", so it gets that along with read; a file keeps "x" if it had it and can still be read.
    static func changed(_ mode: Int, shift: Int, privilege: Int, folder: Bool) -> Int {
        let run = privilege & 4 != 0 && (folder || (mode >> shift) & 1 == 1) ? 1 : 0
        return mode & ~(7 << shift) | (privilege | run) << shift
    }
    /// One person's three permission bits, in Finder's words.
    static func privilege(_ bits: Int) -> String {
        switch bits & 0o6 { case 6: "Read & Write"; case 4: "Read only"; case 2: "Write only (Drop Box)"; default: "No Access" }
    }
}

struct RenameRule: Equatable { var find = "", replace = "", prefix = "", suffix = "", number = false, start = 1 }

/// The new names, in order. The extension stays; the suffix and the number go before it.
func renamed(_ names: [String], _ rule: RenameRule) -> [String] {
    names.enumerated().map { n, name in
        let ext = (name as NSString).pathExtension
        var base = (name as NSString).deletingPathExtension
        if !rule.find.isEmpty { base = base.replacingOccurrences(of: rule.find, with: rule.replace, options: .caseInsensitive) }
        return rule.prefix + base + rule.suffix + (rule.number ? " \(rule.start + n)" : "") + (ext.isEmpty ? "" : "." + ext)
    }
}

/// Rename many files at once: replace text, add to the front or back, number them. One Undo takes it all back.
struct BatchRenameView: View {
    let browser: Browser, urls: [URL]
    @State private var rule = RenameRule()

    private var names: [String] { renamed(urls.map(\.lastPathComponent), rule) }
    /// Why these names can't be used, or nil when they can.
    private var problem: String? {
        let new = names, old = Set(urls.map(\.path))
        if new.contains(where: { $0.isEmpty || $0.contains("/") || $0 == "." + ($0 as NSString).pathExtension }) { return "A name would be empty or contain “/”." }
        if Set(new.map { $0.lowercased() }).count != new.count { return "Two files would get the same name. Turn on numbering." }
        for (u, name) in zip(urls, new) {
            let to = u.deletingLastPathComponent().appendingPathComponent(name).path
            if name != u.lastPathComponent, !old.contains(to), FileManager.default.fileExists(atPath: to) { return "“\(name)” already exists." }
        }
        return nil
    }

    var body: some View {
        let new = names
        VStack(alignment: .leading, spacing: 12) {
            Text("Rename \(urls.count) item\(urls.count == 1 ? "" : "s")").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow { Text("Replace"); TextField("text to find", text: $rule.find); Text("with"); TextField("new text", text: $rule.replace) }
                GridRow { Text("Add in front"); TextField("", text: $rule.prefix); Text("at the end"); TextField("", text: $rule.suffix) }
                GridRow {
                    Toggle("Number them", isOn: $rule.number).gridCellColumns(2)
                    Text("from")
                    TextField("", value: $rule.start, format: .number).disabled(!rule.number)
                }
            }
            List(Array(zip(urls, new).prefix(200)), id: \.0) { url, name in
                HStack { Text(url.lastPathComponent).foregroundStyle(.secondary).lineLimit(1); Image(systemName: "arrow.right").foregroundStyle(.tertiary); Text(name).lineLimit(1) }
            }
            .frame(height: 180)
            HStack {
                if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).lineLimit(2) }
                Spacer()
                Button("Cancel", role: .cancel) { browser.sheet = nil }.keyboardShortcut(.cancelAction)
                Button("Rename") {
                    browser.sheet = nil
                    browser.start("Rename", zip(urls, new).filter { $0.0.lastPathComponent != $0.1 }.map { .move($0.0, $0.0.deletingLastPathComponent().appendingPathComponent($0.1)) })
                }
                .keyboardShortcut(.defaultAction).disabled(problem != nil || rule == RenameRule())
            }
        }
        .padding(20).frame(width: 560)
    }
}

/// What is inside an archive, without unpacking it.
struct ArchiveView: View {
    let browser: Browser, archive: URL
    @State private var names: [String]?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack { FileIcon(url: archive, size: 28); Text(archive.lastPathComponent).font(.headline).lineLimit(1) }
            if let names {
                if names.isEmpty { Text("Sift can't read this archive.").foregroundStyle(.secondary) }
                List(names.prefix(5000), id: \.self) { name in
                    Label(name, systemImage: name.hasSuffix("/") ? "folder" : "doc").lineLimit(1).truncationMode(.middle)
                }
                Text("\(names.count) item\(names.count == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
            } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            HStack {
                Spacer()
                Button("Close", role: .cancel) { browser.sheet = nil }.keyboardShortcut(.cancelAction)
                Button("Extract Here") { browser.sheet = nil; browser.extract(archive) }.keyboardShortcut(.defaultAction).disabled(names?.isEmpty != false)
            }
        }
        .padding(20).frame(width: 520, height: 420)
        .task { names = await archiveContents(archive) }
    }
}

/// "These names are taken": a choice for each file.
struct ClashView: View {
    let browser: Browser, ask: Ask
    @State private var choice: [String: Clash] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Already in “\(ask.dir.lastPathComponent)”").font(.headline)
            HStack {
                Text("Set all to").foregroundStyle(.secondary)
                Button("Keep Both") { setAll(.keepBoth) }; Button("Replace") { setAll(.replace) }; Button("Skip") { setAll(.skip) }
            }
            List(ask.taken, id: \.self) { url in
                HStack {
                    FileIcon(url: url)
                    Text(url.lastPathComponent).lineLimit(1)
                    Spacer()
                    Picker("What to do with \(url.lastPathComponent)", selection: Binding(get: { choice[url.lastPathComponent] ?? .keepBoth }, set: { choice[url.lastPathComponent] = $0 })) {
                        Text("Keep Both").tag(Clash.keepBoth); Text("Replace").tag(Clash.replace); Text("Skip").tag(Clash.skip)
                    }
                    .labelsHidden().fixedSize()
                }
            }
            Text("Replaced items go to the Trash, so Undo can bring them back.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { browser.sheet = nil; browser.ask = nil }.keyboardShortcut(.cancelAction)
                Button(ask.move ? "Move" : "Copy") { browser.sheet = nil; browser.answer(.keepBoth, each: choice) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 520, height: 400)
    }
    private func setAll(_ c: Clash) { for u in ask.taken { choice[u.lastPathComponent] = c } }
}

/// Connect to Server: the Mac mounts the share and it shows up under Drives.
struct ConnectView: View {
    let browser: Browser
    @State private var address = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Connect to Server").font(.headline)
            TextField("smb://server/share", text: $address).onSubmit(connect)
            Text("smb:// and afp:// (shared folders), https:// or http:// (WebDAV), ftp://, nfs://, and sftp://user@host/path (needs macFUSE and sshfs installed).")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !Prefs.shared.servers.isEmpty {
                List(Prefs.shared.servers, id: \.self) { server in
                    Button(server) { address = server }.buttonStyle(.plain)
                        .contextMenu { Button("Forget") { Prefs.shared.servers.removeAll { $0 == server } } }
                }
                .frame(height: 110)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { browser.sheet = nil }.keyboardShortcut(.cancelAction)
                Button("Connect", action: connect).keyboardShortcut(.defaultAction).disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20).frame(width: 460)
    }
    private func connect() { browser.sheet = nil; browser.connect(address) }
}

extension Browser {
    /// Mounts a server address and opens it. The system asks for the name and password itself; Sift never sees them.
    func connect(_ address: String) {
        let text = address.trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), let host = url.host else { failure = "“\(text)” isn't a server address. Try smb://server/share."; return }
        Prefs.shared.servers = Array(([text] + Prefs.shared.servers.filter { $0 != text }).prefix(8))
        if scheme == "sftp" { return connectSFTP(url, host: host) }
        var request: AsyncRequestID?
        let status = NetFSMountURLAsync(url as CFURL, nil, nil, nil, nil, nil, &request, DispatchQueue.main) { status, _, mounts in
            let path = (mounts as? [String])?.first
            Task { @MainActor in self.mounted(path, status: status, what: text) }
        }
        if status != 0 { mounted(nil, status: status, what: text) }
    }
    private func mounted(_ path: String?, status: Int32, what: String) {
        if let path { pane.go(URL(fileURLWithPath: path)) }
        else if status != ECANCELED && status != -128 { failure = "Couldn't connect to \(what): " + (status > 0 ? String(cString: strerror(status)) : "error \(status)") + "." }
    }

    /// macOS has no SFTP disks of its own: this uses sshfs when it is installed, with the keys ssh already has (it can't ask for a password).
    private func connectSFTP(_ url: URL, host: String) {
        guard let sshfs = ["/opt/homebrew/bin/sshfs", "/usr/local/bin/sshfs"].first(where: FileManager.default.isExecutableFile) else {
            failure = "SFTP needs macFUSE and sshfs, which aren't installed on this Mac. Shared folders (smb://) and WebDAV (https://) work without anything extra."
            return
        }
        let mount = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("local.sift/mounts/\(host)")
        let remote = (url.user.map { $0 + "@" } ?? "") + host + ":" + url.path
        Task {
            let why: String? = await Task.detached {
                do {
                    try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
                    let p = Process(), said = Pipe()
                    (p.executableURL, p.standardError) = (URL(fileURLWithPath: sshfs), said)
                    p.arguments = [remote, mount.path, "-o", "reconnect,BatchMode=yes,volname=\(host)"] + (url.port.map { ["-p", "\($0)"] } ?? [])
                    try p.run(); p.waitUntilExit()
                    return p.terminationStatus == 0 ? nil : String(decoding: said.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                } catch { return error.localizedDescription }
            }.value
            if let why { failure = "Couldn't connect to \(host): \(why.trimmingCharacters(in: .whitespacesAndNewlines))" } else { pane.go(mount) }
        }
    }
}
