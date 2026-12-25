import SwiftUI
import UniformTypeIdentifiers

// MARK: - What Finder has and Arke doesn't: tags, the Trash, packages, aliases' originals, printing, Terminal, disks, smart folders

/// Finder's tags: any name; seven of them have a colour.
enum Tags {
    static let colours: [(name: String, colour: NSColor)] = [("Red", .systemRed), ("Orange", .systemOrange), ("Yellow", .systemYellow), ("Green", .systemGreen),
                                                              ("Blue", .systemBlue), ("Purple", .systemPurple), ("Gray", .systemGray)]
    /// A file's tags. Asked afresh each time: a URL remembers the answer it got once.
    static func of(_ url: URL) -> [String] { (try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.tagNamesKey]))?.tagNames ?? [] }
    static func set(_ tags: [String], on url: URL) throws { try (url as NSURL).setResourceValue(tags, forKey: .tagNamesKey) }

    /// A click on a tag: every file gets it, unless they all have it already; then they all lose it (as Finder's dots work).
    static func toggled(_ tag: String, in sets: [[String]]) -> [[String]] {
        let all = sets.allSatisfy { $0.contains(tag) }
        return sets.map { all ? $0.filter { $0 != tag } : $0.contains(tag) ? $0 : $0 + [tag] }
    }
    /// "Red, work,, Red" → ["Red", "work"]
    static func parse(_ text: String) -> [String] {
        var seen = Set<String>()
        return text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }
    /// Coloured dots to hang after a file's name; a tag without a colour is a ring.
    static func dots(_ tags: [String]) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for tag in tags {
            let colour = colours.first { $0.name == tag }?.colour
            out.append(NSAttributedString(string: colour == nil ? " ○" : " ●", attributes: [.foregroundColor: colour ?? NSColor.secondaryLabelColor]))
        }
        return out
    }
}

/// When Spotlight last saw the file opened (Finder's "Date Last Opened").
func lastOpened(_ url: URL) -> Date? {
    MDItemCreateWithURL(nil, url as CFURL).flatMap { MDItemCopyAttribute($0, kMDItemLastUsedDate) as? Date }
}
/// What an alias or a link points at; nil for anything else.
func original(of url: URL) -> URL? {
    guard (try? url.resourceValues(forKeys: [.isAliasFileKey]))?.isAliasFile == true else { return nil }
    return try? URL(resolvingAliasFileAt: url)
}
func isPackage(_ url: URL) -> Bool { (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true }

/// The row of seven colour dots in the right-click menu. A ring marks a colour every picked file has.
final class TagRow: NSView {
    private let pick: (String) -> Void
    init(on: Set<String>, pick: @escaping (String) -> Void) {
        self.pick = pick
        super.init(frame: NSRect(x: 0, y: 0, width: 230, height: 28))
        for (n, tag) in Tags.colours.enumerated() {
            let dot = NSButton(title: "", target: self, action: #selector(hit))
            (dot.tag, dot.isBordered, dot.wantsLayer, dot.toolTip) = (n, false, true, tag.name)
            dot.frame = NSRect(x: 24 + n * 26, y: 5, width: 18, height: 18)
            dot.layer?.cornerRadius = 9
            dot.layer?.backgroundColor = tag.colour.cgColor
            if on.contains(tag.name) { dot.layer?.borderWidth = 2.5; dot.layer?.borderColor = NSColor.labelColor.cgColor }
            dot.setAccessibilityLabel(tag.name + (on.contains(tag.name) ? ", on" : ""))
            addSubview(dot)
        }
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    @objc private func hit(_ dot: NSButton) { enclosingMenuItem?.menu?.cancelTracking(); pick(Tags.colours[dot.tag].name) }
}

/// Whether a service that wants `send` and gives nothing back can have the picked files (Finder's Services submenu, Quick Actions included).
@MainActor func servicesTake(_ send: NSPasteboard.PasteboardType?, _ back: NSPasteboard.PasteboardType?, _ picked: Set<URL>) -> Bool {
    back == nil && !picked.isEmpty && (send == .fileURL || send == .URL || send?.rawValue == "NSFilenamesPboardType")
}
@MainActor func servicesWrite(_ picked: Set<URL>, to board: NSPasteboard) -> Bool {
    board.clearContents()
    return board.writeObjects(picked.sorted { $0.path < $1.path }.map { $0 as NSURL })
}

/// Runs one line of AppleScript in Finder (the Trash and file comments are Finder's to change). Returns what went wrong, if anything.
@MainActor func tellFinder(_ line: String) -> String? {
    var failure: NSDictionary?
    NSAppleScript(source: "tell application \"Finder\" to \(line)")?.executeAndReturnError(&failure)
    return failure.map { $0[NSAppleScript.errorMessage] as? String ?? "Finder refused." }
}
/// A path as AppleScript text.
func scriptText(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }

extension Browser {
    // MARK: Tags

    func toggleTag(_ tag: String, on urls: Set<URL>) {
        let files = urls.sorted { $0.path < $1.path }
        setTags(Tags.toggled(tag, in: files.map(Tags.of)), on: files)
    }
    func setTags(_ sets: [[String]], on files: [URL]) {
        for (file, tags) in zip(files, sets) { do { try Tags.set(tags, on: file) } catch { failure = error.localizedDescription } }
        for p in tab.panes { p.refresh(relist: true) }   // a tag change is not a change the folder watcher sees
    }
    /// Finder's "Tags…": type them, separated by commas.
    func askTags(_ urls: Set<URL>) {
        let files = urls.sorted { $0.path < $1.path }
        guard let first = files.first else { return }
        prompt = Prompt(title: "Tags, separated by commas", text: Tags.of(first).joined(separator: ", "), button: "Set") { [weak self] text in
            self?.setTags(Array(repeating: Tags.parse(text), count: files.count), on: files)
        }
    }
    /// Every file on the Mac with this tag, as Finder's sidebar tags show.
    func showTag(_ tag: String) { pane.atHome = false; pane.scope = .mac; pane.filter = "tag:\(tag.contains(" ") ? "\"\(tag)\"" : tag)" }
    /// Finder's Recents: what was opened in the last 30 days, newest first.
    func showRecents() { pane.atHome = false; pane.sort = Sort(key: "opened", up: false); pane.scope = .mac; pane.filter = "recent:" }

    // MARK: Looking inside, and going to the real thing

    func showPackage(_ url: URL) { if isPackage(url) { pane.go(url) } }
    func showOriginal(_ url: URL) {
        guard let real = original(of: url) else { return }
        guard FileManager.default.fileExists(atPath: real.path) else { failure = "The original of “\(url.lastPathComponent)” can't be found."; return }
        pane.go(real.deletingLastPathComponent()); pane.selection = [real]
    }
    /// Asks each file's own app to print it, as Finder's Print does.
    func printFiles(_ urls: Set<URL>) {
        let config = NSWorkspace.OpenConfiguration()
        config.isForPrinting = true
        for u in urls where !item(u).isDir { NSWorkspace.shared.open(u, configuration: config) }
    }
    func openTerminal(at dir: URL) {
        NSWorkspace.shared.open([dir], withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"), configuration: NSWorkspace.OpenConfiguration())
    }

    // MARK: Trash and disks

    func emptyTrash() {
        let alert = NSAlert()
        alert.messageText = "Are you sure you want to permanently erase the items in the Trash?"
        alert.informativeText = "You can't undo this action."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Empty Trash"); alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if let problem = tellFinder("empty trash") { failure = problem }
        for p in tab.panes { p.refresh(relist: true) }
    }
    /// Ejects the disk the picked item is, or the one the folder shown lies on.
    func eject() {
        let about = pane.picked.count == 1 ? pane.picked.first! : pane.here
        guard let disk = (try? about.resourceValues(forKeys: [.volumeURLKey]))?.volume, disk.path != "/" else { failure = "The startup disk can't be ejected."; return }
        eject(disk)
    }
    func eject(_ disk: URL) {
        for t in tabs { for p in t.panes where p.dir.path.hasPrefix(disk.path) { p.go(FileManager.default.homeDirectoryForCurrentUser) } }   // leave before it goes
        do { try NSWorkspace.shared.unmountAndEjectDevice(at: disk) } catch { failure = error.localizedDescription }
    }

    // MARK: Smart folders: a search, kept in the sidebar

    func saveSearch() {
        guard !pane.filter.isEmpty else { failure = "Type a search first, then save it as a Smart Folder."; return }
        let (scope, filter, dir) = (pane.scope.rawValue, pane.filter, pane.dir.path)
        prompt = Prompt(title: "Save this search as a Smart Folder", text: filter, button: "Save") { name in
            guard !name.isEmpty else { return }
            Prefs.shared.searches.removeAll { $0.hasPrefix(name + "\t") }
            Prefs.shared.searches.append([name, scope, filter, dir].joined(separator: "\t"))
        }
    }
    /// `saved`: name, scope, search text and folder, tab-separated.
    func openSearch(_ saved: String) {
        let parts = saved.components(separatedBy: "\t")
        guard parts.count == 4 else { return }
        pane.go(URL(fileURLWithPath: parts[3]))
        pane.scope = Scope(rawValue: parts[1]) ?? .folder
        pane.filter = parts[2]
    }
}

// MARK: - The preview column of Columns view

/// A picture's size in pixels, "1200×800"; nil for anything that is not a picture.
func dimensions(of url: URL) -> String? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let w = facts[kCGImagePropertyPixelWidth] as? Int, let h = facts[kCGImagePropertyPixelHeight] as? Int else { return nil }
    return "\(w)×\(h)"
}

/// Turns a picture a quarter turn to the left, in place, as Finder's Rotate Left does.
/// shortcut: no undo step (three more turns bring it back); JPEGs are saved again, so give it an undo step if that ever loses someone a photo.
func rotateLeft(_ url: URL) throws {
    let sips = Process()
    sips.executableURL = URL(fileURLWithPath: "/usr/bin/sips")
    sips.arguments = ["-r", "270", url.path]
    (sips.standardOutput, sips.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice)
    try sips.run()
    sips.waitUntilExit()
    if sips.terminationStatus != 0 { throw Problem(errorDescription: "“\(url.lastPathComponent)” can't be rotated.") }
}

/// Finder's preview column: the picked file large, what it is, a few facts, and quick actions.
struct ColumnPreview: View {
    let browser: Browser, tab: Tab, pane: Pane, url: URL
    @State private var turned = 0   // counts rotations, so the preview is made again

    var body: some View {
        let values = try? url.resourceValues(forKeys: [.localizedTypeDescriptionKey, .fileSizeKey, .creationDateKey, .contentModificationDateKey, .contentTypeKey])
        let kind = values?.contentType, picture = kind?.conforms(to: .image) == true
        VStack(spacing: 0) {
            PreviewPane(url: url).id("\(url.path)|\(turned)").frame(minHeight: 120, maxHeight: .infinity).padding([.horizontal, .top], 12)   // as large as the column allows
            VStack(alignment: .leading, spacing: 4) {
                    Text(url.lastPathComponent).font(.title3).lineLimit(2).textSelection(.enabled)
                    Text([values?.localizedTypeDescription, values?.fileSize.map { Int64($0).formatted(.byteCount(style: .file)) }].compactMap { $0 }.joined(separator: " - "))
                        .foregroundStyle(.secondary)
                    Text("Information").bold().padding(.top, 8)
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
                        fact("Created", values?.creationDate?.formatted(date: .abbreviated, time: .shortened))
                        fact("Modified", values?.contentModificationDate?.formatted(date: .abbreviated, time: .shortened))
                        fact("Last opened", lastOpened(url)?.formatted(date: .abbreviated, time: .shortened))
                        fact("Dimensions", picture ? dimensions(of: url) : nil)
                        fact("Tags", Tags.of(url).isEmpty ? nil : Tags.of(url).joined(separator: ", "))
                    }
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            HStack {
                if picture {
                    action("Rotate Left", "rotate.left") {
                        do { try rotateLeft(url); turned += 1; for p in tab.panes { p.refresh(relist: true) } } catch { browser.failure = error.localizedDescription }
                    }
                }
                if picture || kind?.conforms(to: .pdf) == true {   // Preview has the Markup tools
                    action("Markup", "pencil.tip.crop.circle") {
                        NSWorkspace.shared.open([url], withApplicationAt: URL(fileURLWithPath: "/System/Applications/Preview.app"), configuration: NSWorkspace.OpenConfiguration())
                    }
                }
                action("More…", "ellipsis.circle") {   // everything the right-click menu has
                    Actions(browser: browser, tab: tab, pane: pane, home: pane).menu(picked: [url]).popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
                }
            }
            .padding(.vertical, 8)
        }
    }

    @ViewBuilder private func fact(_ name: String, _ value: String?) -> some View {
        if let value { GridRow { Text(name).foregroundStyle(.secondary); Text(value).textSelection(.enabled) } }
    }
    private func action(_ title: String, _ symbol: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            VStack(spacing: 4) { Image(systemName: symbol).font(.system(size: 17)); Text(title).font(.caption) }.frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain).foregroundStyle(.secondary)
    }
}
