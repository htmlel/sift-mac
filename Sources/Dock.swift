import SwiftUI

// MARK: - The dock layout (Settings > Layout): tabs across the top, places in a floating dock at the bottom

/// Tabs side by side, like a browser's.
struct TabStrip: View {
    let browser: Browser
    @State private var hovered: Tab.ID?

    var body: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(browser.tabs) { tab in
                        let on = tab.id == browser.current
                        HStack(spacing: 7) {
                            Image(systemName: tab.pinned ? "pin.fill" : tab.pane.atHome ? "house" : tab.panes.count > 1 ? "rectangle.split.2x1" : "folder")
                                .foregroundStyle(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                            Text(tab.title).lineLimit(1).frame(maxWidth: 160, alignment: .leading)
                            if !tab.pinned && (on || hovered == tab.id) {
                                Button { browser.closeTab(tab) } label: { Image(systemName: "xmark").font(.caption2.weight(.semibold)) }
                                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Close Tab").accessibilityLabel("Close \(tab.title)")
                            }
                        }
                        .padding(.horizontal, 11).frame(height: 30)
                        .foregroundStyle(on ? .primary : .secondary)
                        .background {
                            if on {
                                RoundedRectangle(cornerRadius: 9).fill(Color(nsColor: .controlBackgroundColor))
                                    .shadow(color: .black.opacity(0.25), radius: 5, y: 2)
                                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.primary.opacity(0.08)))
                            } else if hovered == tab.id {
                                RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.06))
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { browser.current = tab.id }
                        .onHover { hovered = $0 ? tab.id : (hovered == tab.id ? nil : hovered) }
                        .acceptsFiles(browser) { tab.pane.dir }
                        .contextMenu { TabMenu(browser: browser, tab: tab) }
                        .accessibilityElement(children: .combine).accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
                    }
                }
                .padding(.vertical, 4).padding(.horizontal, 2)
            }
            Button { browser.newTab(browser.pane.dir); browser.pane.atHome = Prefs.shared.homeOnNewTab } label: { Image(systemName: "plus") }
                .buttonStyle(.borderless).help("New Tab (⌘T)").accessibilityLabel("New Tab")
        }
        .padding(.horizontal, 10).padding(.vertical, 4)
        .overlay(alignment: .bottom) { Divider() }
    }
}

/// One place in the dock: where it goes, what it is called, how it looks.
struct DockPlace: Identifiable {
    let id: String, title: String, glyph: Image, url: URL?
    var action: (@MainActor () -> Void)?   // for AirDrop, which isn't a folder
    var favorite = false, drive = false
}

/// Favorites, then Locations, in a floating bar. Click to go; drop files on one to copy them there.
struct PlacesDock: View {
    let browser: Browser
    @State private var drives = Sidebar.mounted()
    private var prefs: Prefs { Prefs.shared }

    private var places: (favorites: [DockPlace], locations: [DockPlace]) {
        func place(_ url: URL, _ name: String? = nil) -> DockPlace {
            DockPlace(id: url.path, title: name ?? FileManager.default.displayName(atPath: url.path), glyph: sidebarGlyph(url), url: url)
        }
        let favorites = prefs.favorites.map { path in var p = place(URL(fileURLWithPath: path)); p.favorite = true; return p }
        var locations: [DockPlace] = []
        if FileManager.default.fileExists(atPath: iCloudDrive.path) { locations.append(place(iCloudDrive, "iCloud Drive")) }
        locations += Sidebar.clouds().map { place($0, Sidebar.cloudName($0)) }
        locations.append(DockPlace(id: "airdrop", title: "AirDrop", glyph: systemSidebarArt("AirDrop"), url: nil) {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app/Contents/Applications/AirDrop.app"))
        })
        locations.append(place(trash, "Trash"))
        locations += drives.filter { $0.path != "/" && !prefs.favorites.contains($0.path) }.map { var p = place($0); p.drive = true; return p }
        return (favorites, locations)
    }

    var body: some View {
        let all = places
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(all.favorites) { item($0) }
            if !all.locations.isEmpty {
                Rectangle().fill(Color.primary.opacity(0.15)).frame(width: 1, height: 38).padding(.horizontal, 6).padding(.bottom, 6)
                ForEach(all.locations) { item($0) }
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 7)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.primary.opacity(0.10)))
        .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
        .onFiles { urls in   // drop a folder on the dock's edge to keep it there
            for u in urls where u.hasDirectoryPath || (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                if !prefs.favorites.contains(u.path) { prefs.favorites.append(u.path) }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8).padding(.bottom, 12)
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in drives = Sidebar.mounted() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in drives = Sidebar.mounted() }
    }

    private func item(_ p: DockPlace) -> some View {
        let here = p.url.map { !browser.pane.atHome && browser.pane.dir.standardizedFileURL.path == $0.standardizedFileURL.path } ?? false
        return Button { if let url = p.url { browser.pane.go(url) } else { p.action?() } } label: {
            VStack(spacing: 4) {
                p.glyph.resizable().renderingMode(.template).aspectRatio(contentMode: .fit).frame(width: 22, height: 20)
                Text(p.title).font(.system(size: 10.5)).lineLimit(1).truncationMode(.tail)
            }
            .frame(width: 64).padding(.vertical, 6)
            .foregroundStyle(here ? .white : .primary)
            .background(here ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(p.url?.path ?? p.title)
        .modifier(DropInto(browser: browser, url: p.url))
        .contextMenu {
            if p.favorite { Button("Remove from Dock") { prefs.favorites.removeAll { $0 == p.id } } }
            if let url = p.url {
                Button("Open in New Tab") { browser.newTab(url) }
                Button("Show in Finder") { NSWorkspace.shared.open(url) }
            }
            if p.drive, let url = p.url {
                Button("Eject") { do { try NSWorkspace.shared.unmountAndEjectDevice(at: url) } catch { browser.failure = error.localizedDescription } }
            }
        }
        .accessibilityLabel(p.title)
    }
}

/// Files dropped on a place are copied into it (AirDrop takes no drops).
private struct DropInto: ViewModifier {
    let browser: Browser, url: URL?
    func body(content: Content) -> some View {
        if let url { content.acceptsFiles(browser) { url } } else { content }
    }
}
