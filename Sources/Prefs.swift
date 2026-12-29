import SwiftUI

// MARK: - Settings (one place; saved in UserDefaults, except in test runs)

@MainActor @Observable final class Prefs {
    static let shared = Prefs()
    static let sections = ["Tabs", "Favorites", "Locations", "Tags", "Smart Folders", "Folders"]
    /// Finder's standard Favorites, for a first run (Finder keeps the user's own list where other apps can't read it).
    static let finderFavorites: [String] = {
        let home = NSHomeDirectory()
        return ["/Applications", home + "/Desktop", home, home + "/Documents", home + "/Downloads", "/"].filter { FileManager.default.fileExists(atPath: $0) }
    }()
    static let accents = ["system", "blue", "purple", "pink", "red", "orange", "yellow", "green", "gray"]

    private static func read<T>(_ key: String, _ fallback: T) -> T { FolderPrefs.persistent ? UserDefaults.standard.object(forKey: key) as? T ?? fallback : fallback }
    private func write(_ key: String, _ value: Any) { if FolderPrefs.persistent { UserDefaults.standard.set(value, forKey: key) } }

    var appearance = read("appearance", "system") { didSet { write("appearance", appearance); applyAppearance() } }   // system, light, dark
    var accent = read("accent", "system") { didSet { write("accent", accent) } }
    var background = read("background", "standard") { didSet { write("background", background) } }                  // standard, tinted, black
    var scale = read("scale", 1.0) { didSet { write("scale", scale) } }                                              // size of text and rows in the file views
    // A list saved before Locations replaced Places and Drives is brought up to date.
    var sidebar = Prefs.upgrade(read("sidebar", Prefs.sections)) { didSet { write("sidebar", sidebar) } }                           // in order; a leading "-" hides one
    var layout = read("layout", "sidebar") { didSet { write("layout", layout) } }                                    // sidebar, or dock (tabs on top, places in a dock)
    var showPath = read("showPath", true) { didSet { write("showPath", showPath) } }
    var showStatus = read("showStatus", true) { didSet { write("showStatus", showStatus) } }
    var homeOnNewTab = read("homeOnNewTab", false) { didSet { write("homeOnNewTab", homeOnNewTab) } }
    var previewWidth = read("previewWidth", 320.0) { didSet { write("previewWidth", previewWidth) } }
    var keys = read("shortcuts", [String: String]()) { didSet { write("shortcuts", keys) } }                         // command id → the user's own shortcut ("" for none)
    var favorites = read("favorites", Prefs.finderFavorites) { didSet { write("favorites", favorites) } }
    var searches = read("searches", [String]()) { didSet { write("searches", searches) } }                           // Smart Folders: name, scope, search, folder (tab-separated)
    var columns = read("columns", ["modified", "size", "kind"]) { didSet { write("columns", columns) } }             // the details list's columns besides Name
    var recents = read("recentFolders", [String]()) { didSet { write("recentFolders", recents) } }
    var servers = read("servers", [String]()) { didSet { write("servers", servers) } }
    var workspaces = read("workspaces", [String: Data]()) { didSet { write("workspaces", workspaces) } }             // name → saved tabs

    private static func upgrade(_ list: [String]) -> [String] {
        let kept = list.filter { sections.contains($0.hasPrefix("-") ? String($0.dropFirst()) : $0) }
        let named = Set(kept.map { $0.hasPrefix("-") ? String($0.dropFirst()) : $0 })
        return kept + sections.filter { !named.contains($0) }
    }

    var look: String { "\(scale)|\(background)|\(accent)|\(appearance)" }   // changes whenever the file views must redraw

    var tint: Color? {
        switch accent {
        case "blue": .blue; case "purple": .purple; case "pink": .pink; case "red": .red
        case "orange": .orange; case "yellow": .yellow; case "green": .green; case "gray": .gray
        default: nil
        }
    }
    /// The colour of a picked file in the icon, list, column and photo views.
    var highlight: NSColor { tint.map { NSColor($0) } ?? .selectedContentBackgroundColor }
    /// Behind the file views, or nil for the system's own.
    var paneColor: Color? { background == "black" ? .black : background == "tinted" ? (tint ?? .accentColor).opacity(0.10) : nil }

    func applyAppearance() { NSApp?.appearance = appearance == "light" ? NSAppearance(named: .aqua) : appearance == "dark" ? NSAppearance(named: .darkAqua) : nil }

    func noteVisit(_ dir: URL) {   // newest first, no repeats, a dozen at most
        let path = dir.path
        if recents.first != path { recents = Array(([path] + recents.filter { $0 != path }).prefix(12)) }
    }
    func toggleFavorite(_ dir: URL) {
        if favorites.contains(dir.path) { favorites.removeAll { $0 == dir.path } } else { favorites.append(dir.path) }
    }
}

/// Favorites are kept by path: when a folder is renamed or moved, the ones at or under it follow.
func followed(_ paths: [String], from: String, to: String) -> [String] {
    paths.map { $0 == from ? to : $0.hasPrefix(from + "/") ? to + $0.dropFirst(from.count) : $0 }
}

/// The favorites to show: one on a disk that isn't connected stays saved, but out of sight until the disk is back.
func connected(_ favorites: [String], disks: [URL]) -> [String] {
    favorites.filter { path in !path.hasPrefix("/Volumes/") || disks.contains { $0.path != "/" && (path + "/").hasPrefix($0.path + "/") } }
}
/// The whole list after the shown favorites were reordered; the hidden ones keep their places.
func reordered(_ favorites: [String], shown: [String]) -> [String] {
    let moved = Set(shown)
    var next = shown.makeIterator()
    return favorites.map { moved.contains($0) ? next.next() ?? $0 : $0 }
}

// MARK: - Shortcuts as text: "cmd+shift+n", "f2", "ctrl+tab"

enum Keys {
    private static let named: [String: (KeyEquivalent, String)] = [
        "delete": (.delete, "⌫"), "up": (.upArrow, "↑"), "down": (.downArrow, "↓"), "left": (.leftArrow, "←"), "right": (.rightArrow, "→"),
        "tab": (.tab, "⇥"), "return": (.return, "↩"), "space": (.space, "Space"), "escape": (.escape, "⎋"),
    ]
    private static func parts(_ text: String) -> (mods: [Substring], key: String) {
        let all = text.split(separator: "+", omittingEmptySubsequences: false)
        return text.hasSuffix("+") ? (Array(all.dropLast(2)), "+") : (Array(all.dropLast()), String(all.last ?? ""))
    }

    static func shortcut(_ text: String) -> KeyboardShortcut? {
        let (mods, key) = parts(text)
        var flags: EventModifiers = []
        for m in mods { flags.insert(m == "cmd" ? .command : m == "shift" ? .shift : m == "opt" ? .option : m == "ctrl" ? .control : []) }
        if let hit = named[key] { return KeyboardShortcut(hit.0, modifiers: flags) }
        if key.hasPrefix("f"), let n = Int(key.dropFirst()), (1...12).contains(n), let scalar = UnicodeScalar(NSF1FunctionKey + n - 1) {
            return KeyboardShortcut(KeyEquivalent(Character(scalar)), modifiers: flags)
        }
        return key.count == 1 ? KeyboardShortcut(KeyEquivalent(Character(key)), modifiers: flags) : nil
    }

    /// "⇧⌘N", for showing.
    static func display(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        let (mods, key) = parts(text)
        let symbols = ["ctrl": "⌃", "opt": "⌥", "shift": "⇧", "cmd": "⌘"]
        return ["ctrl", "opt", "shift", "cmd"].filter { mods.contains(Substring($0)) }.compactMap { symbols[$0] }.joined() + (named[key]?.1 ?? key.uppercased())
    }

    /// The text for a key press, or nil for a bare modifier or a plain letter with no modifier (that would hijack typing).
    static func text(for event: NSEvent) -> String? {
        let flags = event.modifierFlags
        let mods = [(NSEvent.ModifierFlags.control, "ctrl"), (.option, "opt"), (.shift, "shift"), (.command, "cmd")].filter { flags.contains($0.0) }.map(\.1)
        let special: [UInt16: String] = [51: "delete", 126: "up", 125: "down", 123: "left", 124: "right", 48: "tab", 36: "return", 49: "space"]
        var key = special[event.keyCode]
        if key == nil, let scalar = event.charactersIgnoringModifiers?.unicodeScalars.first, (NSF1FunctionKey...NSF12FunctionKey).contains(Int(scalar.value)) {
            key = "f\(Int(scalar.value) - NSF1FunctionKey + 1)"
        }
        let function = key?.hasPrefix("f") == true
        if key == nil { key = event.characters(byApplyingModifiers: [])?.lowercased() }
        guard let key, !key.isEmpty, function || !mods.filter({ $0 != "shift" }).isEmpty else { return nil }
        return (mods + [key]).joined(separator: "+")
    }
}
