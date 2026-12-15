import SwiftUI
import UniformTypeIdentifiers

// MARK: - Settings window (⌘,): looks, layout, shortcuts

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            LayoutSettings().tabItem { Label("Layout", systemImage: "sidebar.left") }
            ShortcutSettings().tabItem { Label("Shortcuts", systemImage: "keyboard") }
        }
        .frame(width: 580, height: 440)
    }
}

private struct GeneralSettings: View {
    @Bindable private var prefs = Prefs.shared
    @State private var opensFolders = GeneralSettings.isDefault
    @State private var failure: String?

    private static var isDefault: Bool { NSWorkspace.shared.urlForApplication(toOpen: .folder)?.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL }

    var body: some View {
        Form {
            Picker("Appearance", selection: $prefs.appearance) { Text("Match the Mac").tag("system"); Text("Light").tag("light"); Text("Dark").tag("dark") }
            Picker("Accent colour", selection: $prefs.accent) { ForEach(Prefs.accents, id: \.self) { Text($0 == "system" ? "The Mac's" : $0.capitalized).tag($0) } }
            Picker("Behind the files", selection: $prefs.background) { Text("Standard").tag("standard"); Text("Tinted with the accent").tag("tinted"); Text("Black").tag("black") }
            Picker("Text and row size", selection: $prefs.scale) { Text("Small").tag(0.9); Text("Standard").tag(1.0); Text("Large").tag(1.15); Text("Larger").tag(1.3) }
            Toggle("New tabs start at Home", isOn: $prefs.homeOnNewTab)
            Toggle("Open folders in Sift instead of Finder", isOn: Binding(get: { opensFolders }, set: setDefault))
            Text(failure ?? "Changes what opens when another app shows a folder. Finder itself, the Desktop and the Dock are not affected. Turn it off to hand folders back to Finder.")
                .font(.caption).foregroundStyle(failure == nil ? Color.secondary : Color.orange)
        }
        .formStyle(.grouped)
    }

    private func setDefault(_ on: Bool) {
        let app = on ? Bundle.main.bundleURL : URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
        NSWorkspace.shared.setDefaultApplication(at: app, toOpen: .folder) { error in
            let why = error?.localizedDescription
            Task { @MainActor in (failure, opensFolders) = (why, GeneralSettings.isDefault) }
        }
    }
}

/// The layout editor: which sidebar sections show and in what order, and which bars a pane has.
private struct LayoutSettings: View {
    @Bindable private var prefs = Prefs.shared

    var body: some View {
        Form {
            Picker("Window layout", selection: $prefs.layout) {
                Text("Sidebar (standard)").tag("sidebar")
                Text("Dock: tabs across the top, places in a dock at the bottom").tag("dock")
            }
            .pickerStyle(.radioGroup)
            Section("Sidebar (drag to reorder)") {
                List {
                    ForEach(prefs.sidebar, id: \.self) { entry in
                        let name = entry.hasPrefix("-") ? String(entry.dropFirst()) : entry
                        Toggle(name, isOn: Binding(get: { !entry.hasPrefix("-") }, set: { on in
                            if let i = prefs.sidebar.firstIndex(of: entry) { prefs.sidebar[i] = on ? name : "-" + name }
                        }))
                    }
                    .onMove { prefs.sidebar.move(fromOffsets: $0, toOffset: $1) }
                }
                .frame(height: 150)
            }
            Section("Each pane") {
                Toggle("Path bar", isOn: $prefs.showPath)
                Toggle("Status bar", isOn: $prefs.showStatus)
            }
            Button("Back to the Standard Layout") { (prefs.layout, prefs.sidebar, prefs.showPath, prefs.showStatus) = ("sidebar", Prefs.sections, true, true) }
        }
        .formStyle(.grouped)
    }
}

/// Every command with its shortcut. Click one and press the new keys.
private struct ShortcutSettings: View {
    @Bindable private var prefs = Prefs.shared
    @State private var recording: String?   // the command waiting for a key press
    @State private var monitor: Any?
    @State private var search = ""

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                TextField("Find a command", text: $search).textFieldStyle(.roundedBorder)
                Button("Reset All") { stop(); prefs.keys = [:] }.disabled(prefs.keys.isEmpty)
            }
            List(Cmd.all.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }) { c in
                HStack {
                    Text(c.title)
                    Text(c.menu == "Undo" ? "Edit" : c.menu).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if prefs.keys[c.id] != nil { Button("Reset") { prefs.keys[c.id] = nil }.buttonStyle(.link) }
                    Button(recording == c.id ? "Press the keys…" : c.shortcut.isEmpty ? "None" : Keys.display(c.shortcut)) { recording == c.id ? stop() : record(c.id) }
                        .frame(minWidth: 110).help("Click, then press the new shortcut. Delete removes it, Esc cancels.")
                }
            }
            Text("Click a shortcut, then press the new keys. Delete removes it; Esc cancels. A shortcut another command had is taken from that command.")
                .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .onDisappear(perform: stop)
    }

    private func record(_ id: String) {
        stop()
        recording = id
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { stop(); return nil }                                            // Esc
            let bare = event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift])
            if event.keyCode == 51 && bare { prefs.keys[id] = ""; stop(); return nil }               // Delete: no shortcut
            guard let text = Keys.text(for: event) else { return nil }
            for other in Cmd.all where other.id != id && other.shortcut == text { prefs.keys[other.id] = "" }
            prefs.keys[id] = text
            stop()
            return nil
        }
    }
    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        (monitor, recording) = (nil, nil)
    }
}
