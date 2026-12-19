import AppKit
import QuickLookThumbnailing
import UniformTypeIdentifiers
import ImageIO

// MARK: - What every file view shares

enum ViewMode: String, CaseIterable, Identifiable {
    case details, icons, list, columns, gallery, photos
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .details: "list.bullet"
        case .icons: "square.grid.2x2"
        case .list: "list.dash"
        case .columns: "rectangle.split.3x1"
        case .gallery: "squares.below.rectangle"
        case .photos: "photo.on.rectangle"
        }
    }
}

extension Item {
    /// A heading row in a grouped list ("Today", "PDF"…), which is not a file.
    static func header(_ title: String) -> Item { Item(url: URL(fileURLWithPath: "/dev/null/" + title), name: title, isDir: false, size: 0, modified: .distantPast, kind: "\u{1}") }
    var isHeader: Bool { kind == "\u{1}" }
}

/// Splits a sorted list into titled groups, keeping the order inside each. `by`: "" (one untitled group), kind, date or size.
func grouped(_ items: [Item], by: String, now: Date = Date()) -> [(title: String, items: [Item])] {
    func place(_ i: Item) -> (Int, String) {
        switch by {
        case "kind": return i.isDir ? (0, "Folders") : (1, i.kind.isEmpty ? "No Extension" : i.kind.uppercased())
        case "date":
            let age = now.timeIntervalSince(i.modified) / 86400
            return age < 1 ? (0, "Today") : age < 2 ? (1, "Yesterday") : age < 7 ? (2, "Last 7 Days") : age < 30 ? (3, "Last 30 Days") : age < 365 ? (4, "This Year") : (5, "Older")
        default:
            let mb: Int64 = 1_048_576
            return i.isDir ? (0, "Folders") : i.size == 0 ? (1, "Empty") : i.size < mb ? (2, "Under 1 MB") : i.size < 100 * mb ? (3, "1 MB to 100 MB") : i.size < 1024 * mb ? (4, "100 MB to 1 GB") : (5, "Over 1 GB")
        }
    }
    guard ["kind", "date", "size"].contains(by) else { return [("", items)] }
    var groups: [String: (rank: Int, items: [Item])] = [:]
    for i in items { let (rank, title) = place(i); groups[title, default: (rank, [])].items.append(i) }
    return groups.sorted { ($0.value.rank, $0.key) < ($1.value.rank, $1.key) }.map { ($0.key, $0.value.items) }
}

/// Where a drag would land. Shared by the list and the grid: drop on a folder to put files in it, rest on it to open it (spring-loaded).
@MainActor final class DropAim {
    private var over: URL?, since = Date()

    static func files(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
    /// `folder`: the folder under the pointer, if any; `dir`: the folder the view shows. Calls `spring` when the pointer has rested on a folder for a second.
    /// Returns nothing when the drop would do nothing (the files already lie there), move for Sift's own files on the same disk, else copy.
    func aim(_ info: NSDraggingInfo, folder: URL?, dir: URL, spring: (URL) -> Void) -> NSDragOperation {
        if folder != over { (over, since) = (folder, Date()) }
        else if let folder, Date().timeIntervalSince(since) > 1 { over = nil; spring(folder) }
        let target = (folder ?? dir).standardizedFileURL.path
        guard let first = info.draggingPasteboard.pasteboardItems?.first?.string(forType: .fileURL).flatMap(URL.init(string:))?.standardizedFileURL else { return [] }
        if first.deletingLastPathComponent().path == target || first.path == target { return [] }
        let ours = info.draggingSource is KeyTable || info.draggingSource is KeyGrid
        return ours && sameVolume(first, folder ?? dir) ? .move : .copy
    }
}

/// Whether a file extension is a picture or a video.
@MainActor func isMedia(_ ext: String) -> Bool {
    if let known = mediaKinds[ext] { return known }
    let type = UTType(filenameExtension: ext)
    let answer = type.map { $0.conforms(to: .image) || $0.conforms(to: .movie) } ?? false
    mediaKinds[ext] = answer
    return answer
}
@MainActor private var mediaKinds: [String: Bool] = [:]

/// Width ÷ height of a picture, read from its header only. Videos and unreadable files count as 3:2.
// shortcut: videos aren't measured (that needs AVFoundation and is slow); measure them if the photo wall shows them squashed.
func pictureShape(_ url: URL) -> CGFloat {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let w = info[kCGImagePropertyPixelWidth] as? CGFloat, let h = info[kCGImagePropertyPixelHeight] as? CGFloat, w > 0, h > 0 else { return 1.5 }
    let sideways = (info[kCGImagePropertyOrientation] as? Int ?? 1) >= 5   // the camera was held upright
    return sideways ? h / w : w / h
}

/// The keys and the right-click menu that the details, icon, list, column and photo views all share.
@MainActor struct Actions {
    let browser: Browser, tab: Tab
    let pane: Pane   // the folder being shown: in columns view, that column's
    let home: Pane   // the tab's pane it belongs to

    func activate() { tab.active = tab.panes.firstIndex { $0 === home } ?? 0 }
    func open(_ picked: Set<URL>) { activate(); browser.open(picked) }

    /// Return opens, Space previews, Backspace goes up, Delete trashes, Esc clears the filter and then the selection.
    /// Returns false for any other key, which is then the view's own (arrows, type to select).
    func key(_ event: NSEvent, picked: Set<URL>, clear: () -> Void) -> Bool {
        guard event.modifierFlags.isDisjoint(with: [.command, .option, .control]) else { return false }
        switch event.keyCode {
        case 36, 76: browser.open(picked)
        case 49: browser.quickLook(picked)
        case 51: home.goUp()
        case 117: browser.trash(picked)
        case 53 where !home.filter.isEmpty: home.filter = ""
        case 53: clear()
        default: return false
        }
        return true
    }

    /// The right-click menu, in Finder's order: the same commands as the menu bar, for what was clicked (already selected by the view).
    func menu(picked: Set<URL>) -> NSMenu {
        activate()
        let b = browser, menu = NSMenu()
        let ids = picked.isEmpty
            ? ["newFolder", "paste", "moveHere", "-", "info", "diskUsage", "terminal", "reveal", "copyPath", "favorite", "dock", "-", "refresh"]
            // Finder's order (open, trash, info…quick look, copy, share), then what only Sift has
            : ["open", "openWith", "showPackage", "showOriginal", "openTab", "-", "trash", "delete", "-", "info", "rename", "batchRename", "compress", "extract", "browseArchive", "convert", "duplicate", "alias",
               "quicklook", "print", "-", "cut", "copy", "copyPath", "copyAcross", "moveAcross", "share", "-", "tagRow", "tags", "-", "newFolderWith", "favorite", "dock", "shelf", "diskUsage", "terminal", "reveal"]
        let one = picked.count == 1 ? picked.first : nil, folders = picked.allSatisfy { item($0).isDir }
        /// Whether the command means anything for what was clicked.
        func wanted(_ id: String) -> Bool {
            switch id {
            case "batchRename": picked.count > 1
            case "favorite", "dock": picked.isEmpty || folders
            case "showPackage": one.map(isPackage) ?? false
            case "showOriginal": one.flatMap(original) != nil
            case "print": !picked.contains { item($0).isDir }
            case "terminal", "diskUsage": picked.isEmpty || (one != nil && folders)
            case "copyAcross", "moveAcross": b.otherPane != nil
            default: true
            }
        }
        for id in ids {
            if id == "-" { if menu.items.last?.isSeparatorItem == false { menu.addItem(.separator()) } }
            else if id == "openWith" { if let item = openWith(picked) { menu.addItem(item) } }
            else if id == "convert" {   // the formats these files can become, as a submenu
                let formats = convertTargets(Array(picked))
                if !formats.isEmpty {
                    let top = NSMenuItem(title: "Convert to", action: nil, keyEquivalent: ""), sub = NSMenu()
                    for ext in formats { sub.addItem(ActionItem(["jpg": "JPEG", "webp": "WebP"][ext] ?? ext.uppercased()) { b.convert(picked, to: ext) }) }
                    (top.submenu, top.image) = (sub, NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: nil))
                    menu.addItem(top)
                }
            }
            else if id == "share" { menu.addItem(NSSharingServicePicker(items: picked.sorted { $0.path < $1.path }).standardShareMenuItem) }
            else if id == "tagRow" {   // Finder's row of colour dots
                let sets = picked.map { Set(Tags.of($0)) }
                let row = NSMenuItem()
                row.view = TagRow(on: sets.dropFirst().reduce(sets.first ?? []) { $0.intersection($1) }) { b.toggleTag($0, on: picked) }
                menu.addItem(row)
            }
            else if let c = Cmd.named(id), c.fits(picked), wanted(id) {
                let one = id == "compress" && picked.count == 1 ? "Compress “\(picked.first!.lastPathComponent)”" : c.title
                let item = ActionItem(one) { c.go(b) }
                item.image = Actions.symbols[id].flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
                menu.addItem(item)
            }
        }
        return menu
    }
    private static let symbols = [
        "open": "arrow.up.forward.square", "openTab": "macwindow.badge.plus", "trash": "trash", "info": "info.circle", "rename": "pencil", "batchRename": "character.cursor.ibeam",
        "compress": "doc.zipper", "extract": "shippingbox", "browseArchive": "archivebox", "duplicate": "plus.square.on.square", "alias": "arrowshape.turn.up.right", "quicklook": "eye",
        "cut": "scissors", "copy": "doc.on.doc", "copyPath": "link", "newFolderWith": "folder.badge.plus", "favorite": "star", "shelf": "tray.and.arrow.down", "reveal": "folder",
        "delete": "trash.slash", "newFolder": "folder.badge.plus", "paste": "doc.on.clipboard", "moveHere": "arrow.right.doc.on.clipboard", "refresh": "arrow.clockwise",
        "showPackage": "shippingbox", "showOriginal": "arrow.uturn.backward", "print": "printer", "tags": "tag", "dock": "dock.arrow.down.rectangle", "terminal": "terminal",
        "copyAcross": "arrow.right.square", "moveAcross": "arrow.right.to.line", "diskUsage": "chart.pie"]

    /// Finder's Open With, for files: the usual app first, then the others that can open the first picked file, then any app at all.
    private func openWith(_ picked: Set<URL>) -> NSMenuItem? {
        let files = picked.sorted { $0.path < $1.path }, ws = NSWorkspace.shared
        guard let first = files.first, !files.contains(where: { item($0).isDir }) else { return nil }
        let sub = NSMenu(), usual = ws.urlForApplication(toOpen: first)
        var seen: Set<String> = []
        func add(_ app: URL, note: String = "") {
            let name = FileManager.default.displayName(atPath: app.path)
            guard seen.insert(name).inserted else { return }   // two copies of one app show once
            let entry = ActionItem(name + note) { ws.open(files, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) }
            let icon = ws.icon(forFile: app.path); icon.size = NSSize(width: 16, height: 16); entry.image = icon
            sub.addItem(entry)
        }
        if let usual { add(usual, note: " (default)"); sub.addItem(.separator()) }
        let others = ws.urlsForApplications(toOpen: first).filter { $0 != usual }
        for app in others.sorted(by: { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }) { add(app) }
        if sub.items.last?.isSeparatorItem == false { sub.addItem(.separator()) }
        sub.addItem(ActionItem("Other…") {
            let panel = NSOpenPanel()
            panel.directoryURL = URL(fileURLWithPath: "/Applications"); panel.allowedContentTypes = [.application]; panel.prompt = "Open"
            if panel.runModal() == .OK, let app = panel.url { ws.open(files, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) }
        })
        let top = NSMenuItem(title: "Open With", action: nil, keyEquivalent: "")
        top.submenu = sub
        return top
    }
}

/// A menu item that runs a closure.
final class ActionItem: NSMenuItem {
    private let run: () -> Void
    init(_ title: String, _ run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError("not used") }
    @objc private func fire() { run() }
}

/// Real thumbnails from Quick Look, made off the main thread and kept for reuse.
@MainActor enum Thumbnails {
    private static let cache: NSCache<NSString, NSImage> = { let c = NSCache<NSString, NSImage>(); c.countLimit = 3000; return c }()

    /// Calls `then` with the thumbnail: at once when it is cached, later when it has to be made, never when the file has none (its icon stays).
    /// Returns the request, so a cell that scrolls away can cancel it.
    static func load(_ item: Item, side: CGFloat, then: @escaping @MainActor (NSImage) -> Void) -> QLThumbnailGenerator.Request? {
        let pixels = side <= 64 ? 64.0 : side <= 128 ? 128 : side <= 256 ? 256 : 512
        let key = "\(item.url.path)|\(pixels)|\(item.modified.timeIntervalSince1970)"   // a changed file gets a new thumbnail
        if let hit = cache.object(forKey: key as NSString) { then(hit); return nil }
        let request = QLThumbnailGenerator.Request(fileAt: item.url, size: CGSize(width: pixels, height: pixels),
                                                   scale: NSScreen.main?.backingScaleFactor ?? 2, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { thumbnail, _ in
            guard let image = thumbnail?.nsImage else { return }
            Task { @MainActor in cache.setObject(image, forKey: key as NSString); then(image) }
        }
        return request
    }
}
