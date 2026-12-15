import SwiftUI
import NetFS

// MARK: - Get Info, batch rename, archives, name clashes, servers

/// Folder sizes that were asked for (View > Calculate Folder Sizes), kept until the app quits.
@MainActor enum FolderSizes { static var known: [URL: Int64] = [:] }

/// Get Info: what the Mac knows about the picked files. Read-only.
struct InfoView: View {
    let browser: Browser, urls: [URL]
    @State private var size: Int64?

    var body: some View {
        let first = urls[0], facts = (try? FileManager.default.attributesOfItem(atPath: first.path)) ?? [:]
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                FileIcon(url: first, size: 56)
                VStack(alignment: .leading, spacing: 2) {
                    Text(urls.count == 1 ? first.lastPathComponent : "\(urls.count) items").font(.title3).lineLimit(2)
                    if urls.count == 1 { Text((try? first.resourceValues(forKeys: [.localizedTypeDescriptionKey]))?.localizedTypeDescription ?? "").foregroundStyle(.secondary) }
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                fact("Size", size.map { "\($0.formatted(.byteCount(style: .file))) (\($0.formatted()) bytes)" } ?? "Adding up…")
                fact("Where", first.deletingLastPathComponent().path)
                if urls.count == 1 {
                    if let made = facts[.creationDate] as? Date { fact("Created", made.formatted(date: .long, time: .shortened)) }
                    if let changed = facts[.modificationDate] as? Date { fact("Modified", changed.formatted(date: .long, time: .shortened)) }
                    if let mode = facts[.posixPermissions] as? Int { fact("Permissions", InfoView.readable(mode)) }
                    if let owner = facts[.ownerAccountName] as? String { fact("Owner", owner + ((facts[.groupOwnerAccountName] as? String).map { " (\($0))" } ?? "")) }
                }
            }
            HStack {
                Button("Copy Path") { copyPaths(Set(urls)) }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(urls) }
                Spacer()
                Button("Done") { browser.sheet = nil }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 460)
        .task { let all = urls; size = await Task.detached { all.reduce(0) { $0 + treeSize($1) } }.value }
    }

    private func fact(_ name: String, _ value: String) -> some View {
        GridRow { Text(name).foregroundStyle(.secondary); Text(value).textSelection(.enabled).lineLimit(3) }
    }
    /// 0o755 → "rwxr-xr-x (755)"
    static func readable(_ mode: Int) -> String {
        let letters = (0..<9).map { bit in mode & (1 << (8 - bit)) != 0 ? ["r", "w", "x"][bit % 3] : "-" }.joined()
        return "\(letters) (\(String(mode & 0o777, radix: 8)))"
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
