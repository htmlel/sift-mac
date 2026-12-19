import SwiftUI
import QuickLook
import Quartz
import UniformTypeIdentifiers

// MARK: - The details view (AppKit)

// SwiftUI's Table was tried first: on a 100,000-file folder, filtering froze the window for 5 s and clearing the filter for over 25 s
// (measured). NSTableView only builds the rows on screen. It also drags the real file; SwiftUI's drag hands over a copy from ~/Library/Caches.
struct FileTable: NSViewRepresentable {
    let browser: Browser, tab: Tab, pane: Pane
    // Passed in so SwiftUI calls updateNSView when they change.
    let version: Int, selection: Set<URL>, searching: Bool, sort: Sort, dimmed: Set<URL>, look: String, renaming: URL?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = KeyTable(), me = context.coordinator
        // Finder's columns; right-click the headings to choose which show
        for (id, title, width) in [("name", "Name", 280.0), ("modified", "Date Modified", 130), ("created", "Date Created", 130), ("added", "Date Added", 130),
                                   ("opened", "Date Last Opened", 130), ("size", "Size", 70), ("kind", "Kind", 120), ("tags", "Tags", 110), ("git", "Git", 100)] {
            let column = NSTableColumn(identifier: .init(id))
            (column.title, column.width, column.minWidth) = (title, width, id == "name" ? 140 : 50)
            column.resizingMask = id == "name" ? [.autoresizingMask, .userResizingMask] : .userResizingMask   // only Name stretches with the window
            column.sortDescriptorPrototype = NSSortDescriptor(key: id, ascending: true)
            column.isHidden = id != "name" && !Prefs.shared.columns.contains(id)
            table.addTableColumn(column)
        }
        table.headerView?.menu = me.headerMenu(table)
        table.sortDescriptors = [NSSortDescriptor(key: pane.sort.key, ascending: pane.sort.up)]
        table.allowsMultipleSelection = true
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.setDraggingSourceOperationMask(.every, forLocal: false)   // Finder decides: move on the same disk, copy to another
        table.setDraggingSourceOperationMask(.every, forLocal: true)
        table.registerForDraggedTypes([.fileURL])
        (table.dataSource, table.delegate, table.target, table.doubleAction) = (me, me, me, #selector(Coordinator.open))
        table.setAccessibilityLabel("Files")
        table.owner = me
        me.plainRow = table.rowHeight
        let scroll = NSScrollView()
        (scroll.documentView, scroll.hasVerticalScroller, scroll.hasHorizontalScroller, scroll.autohidesScrollers) = (table, true, true, true)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? NSTableView else { return }
        let me = context.coordinator
        me.parent = self
        me.syncing = true; defer { me.syncing = false }   // changes made here are not the user's
        let order = [NSSortDescriptor(key: sort.key, ascending: sort.up)] + (sort.key2.isEmpty ? [] : [NSSortDescriptor(key: sort.key2, ascending: sort.up2)])
        if Array(table.sortDescriptors.prefix(order.count)) != order { table.sortDescriptors = order }   // a folder can bring its own remembered sort
        let restyle = me.look != look
        if restyle {   // text size and background from Settings
            let prefs = Prefs.shared, plain = prefs.paneColor == nil
            (me.look, table.rowHeight) = (look, (me.plainRow * prefs.scale).rounded())
            (table.usesAlternatingRowBackgroundColors, table.backgroundColor, scroll.drawsBackground) = (plain, plain ? .controlBackgroundColor : .clear, plain)
        }
        if me.version != version || me.searching != searching || me.dimmed != dimmed || restyle {
            (me.version, me.searching, me.dimmed) = (version, searching, dimmed)
            me.build()
            table.reloadData()
            table.deselectAll(nil)   // rows moved: the old row numbers mean nothing now
        }
        if Set(table.selectedRowIndexes.map { me.items[$0].url }) != selection {
            table.selectRowIndexes(IndexSet(me.items.indices.filter { selection.contains(me.items[$0].url) }), byExtendingSelection: false)
        }
        if let renaming, let row = me.items.firstIndex(where: { $0.url == renaming }) {
            DispatchQueue.main.async { browser.renaming = nil; me.edit(row, in: table) }   // not while SwiftUI is updating
        }
    }

    @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
        var parent: FileTable
        var items: [Item] = []            // the rows: files, group headings, and the contents of folders opened in place
        private var depths: [Int] = []    // how far each row is indented; empty when nothing is opened in place
        var version = -1, searching = false, syncing = false, dimmed = Set<URL>(), look = "", plainRow: CGFloat = 24
        private var editing: URL?         // the file whose name is being typed over
        private let aim = DropAim()
        init(_ parent: FileTable) { self.parent = parent }

        private var pane: Pane { parent.pane }
        var actions: Actions { Actions(browser: parent.browser, tab: parent.tab, pane: pane, home: pane) }
        func activate() { actions.activate() }
        private func urls(_ table: NSTableView) -> Set<URL> { Set(table.selectedRowIndexes.map { items[$0].url }) }

        /// Lays the rows out: groups get a heading, and a folder opened in place is followed by what is in it.
        func build() {
            guard !pane.group.isEmpty || !pane.expanded.isEmpty else { (items, depths) = (pane.shown, []); return }
            var rows: [Item] = [], levels: [Int] = []
            func add(_ files: [Item], _ level: Int) {
                for i in files {
                    rows.append(i); levels.append(level)
                    // shortcut: an opened folder is listed on the main thread at every refresh; list it in the background if big ones stutter.
                    if i.isDir, pane.expanded.contains(i.url) { add(arrange((try? list(i.url, hidden: pane.hidden)) ?? [], filter: "", sort: pane.sort), level + 1) }
                }
            }
            for group in grouped(pane.shown, by: pane.group) {
                if !group.title.isEmpty { rows.append(.header(group.title)); levels.append(0) }
                add(group.items, 0)
            }
            (items, depths) = (rows, levels)
        }

        /// Right-click the column headings: tick the columns to show.
        func headerMenu(_ table: NSTableView) -> NSMenu {
            let menu = NSMenu()
            for column in table.tableColumns where column.identifier.rawValue != "name" {
                let entry = ActionItem(column.title) { [weak self, weak table] in
                    guard let self, let table else { return }
                    column.isHidden.toggle()
                    Prefs.shared.columns = table.tableColumns.filter { !$0.isHidden }.map(\.identifier.rawValue)
                    self.pane.loadGit()
                    table.headerView?.menu = self.headerMenu(table)
                    table.sizeToFit()
                }
                entry.state = column.isHidden ? .off : .on
                menu.addItem(entry)
            }
            return menu
        }

        func numberOfRows(in tableView: NSTableView) -> Int { items.count }
        func tableView(_ table: NSTableView, isGroupRow row: Int) -> Bool { items[row].isHeader }
        func tableView(_ table: NSTableView, shouldSelectRow row: Int) -> Bool { !items[row].isHeader }

        func tableView(_ table: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
            let i = items[row], scale = Prefs.shared.scale
            guard let id = column?.identifier else {   // a group heading spans the row
                let cell = table.makeView(withIdentifier: .init("group"), owner: nil) as? NSTableCellView ?? Coordinator.makeCell(.init("group"))
                cell.textField?.stringValue = i.name
                cell.textField?.font = .boldSystemFont(ofSize: 12 * scale)
                return cell
            }
            let cell = table.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? Coordinator.makeCell(id)
            cell.alphaValue = dimmed.contains(i.url) ? 0.45 : 1   // cut, waiting for Paste
            cell.textField?.font = .systemFont(ofSize: 13 * scale)
            switch id.rawValue {
            case "name":
                cell.imageView?.image = NSWorkspace.shared.icon(forFile: i.url.path)
                cell.textField?.stringValue = i.name
                let dots = Tags.dots(Tags.of(i.url))   // Finder's tag colours, after the name
                if searching || dots.length > 0 {
                    let text = NSMutableAttributedString(string: i.name)
                    text.append(dots)
                    // search results come from everywhere, so say where
                    if searching { text.append(NSAttributedString(string: "   " + i.url.deletingLastPathComponent().path, attributes: [.foregroundColor: NSColor.secondaryLabelColor])) }
                    cell.textField?.attributedStringValue = text
                }
                if let arrow = cell.subviews.compactMap({ $0 as? NSButton }).first {   // the triangle that opens a folder in place
                    (arrow.isHidden, arrow.state, arrow.target, arrow.action) = (!i.isDir || searching, pane.expanded.contains(i.url) ? .on : .off, self, #selector(toggle))
                }
                cell.constraints.first { $0.identifier == "indent" }?.constant = 2 + CGFloat(depths.isEmpty ? 0 : depths[row]) * 16
            case "modified": cell.textField?.stringValue = i.modified.formatted(date: .numeric, time: .shortened)
            case "size": cell.textField?.stringValue = i.isDir ? FolderSizes.known[i.url]?.formatted(.byteCount(style: .file)) ?? "--" : i.size.formatted(.byteCount(style: .file))
            case "created", "added":
                let key: URLResourceKey = id.rawValue == "created" ? .creationDateKey : .addedToDirectoryDateKey
                cell.textField?.stringValue = ((try? i.url.resourceValues(forKeys: [key]))?.allValues[key] as? Date)?.formatted(date: .numeric, time: .shortened) ?? "--"
            case "opened": cell.textField?.stringValue = lastOpened(i.url)?.formatted(date: .numeric, time: .shortened) ?? "--"
            case "tags": cell.textField?.stringValue = Tags.of(i.url).joined(separator: ", ")
            case "git": cell.textField?.stringValue = GitMarks.word(for: i.url)
            default: cell.textField?.stringValue = (try? i.url.resourceValues(forKeys: [.localizedTypeDescriptionKey]))?.localizedTypeDescription ?? ""
            }
            return cell
        }

        static func makeCell(_ id: NSUserInterfaceItemIdentifier) -> NSTableCellView {
            let cell = NSTableCellView(), text = NSTextField(labelWithString: "")
            (cell.identifier, cell.textField, text.lineBreakMode, text.translatesAutoresizingMaskIntoConstraints) = (id, text, .byTruncatingTail, false)
            text.usesSingleLineMode = true   // long names are cut with "…", never wrapped onto a second line
            cell.addSubview(text)
            var left = cell.leadingAnchor
            if id.rawValue == "name" {
                let icon = NSImageView(), arrow = NSButton(title: "", target: nil, action: nil)
                arrow.bezelStyle = .disclosure
                arrow.setButtonType(.onOff)
                arrow.setAccessibilityLabel("Show what is inside")
                (cell.imageView, icon.translatesAutoresizingMaskIntoConstraints, arrow.translatesAutoresizingMaskIntoConstraints) = (icon, false, false)
                cell.addSubview(arrow); cell.addSubview(icon)
                let indent = arrow.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2)
                indent.identifier = "indent"
                NSLayoutConstraint.activate([indent, arrow.centerYAnchor.constraint(equalTo: cell.centerYAnchor), arrow.widthAnchor.constraint(equalToConstant: 13),
                                             icon.leadingAnchor.constraint(equalTo: arrow.trailingAnchor, constant: 3), icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                                             icon.widthAnchor.constraint(equalToConstant: 16), icon.heightAnchor.constraint(equalToConstant: 16)])
                left = icon.trailingAnchor
            } else if id.rawValue != "group" { text.textColor = .secondaryLabelColor }
            NSLayoutConstraint.activate([text.leadingAnchor.constraint(equalTo: left, constant: id.rawValue == "name" ? 6 : 2),
                                         text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2), text.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
            return cell
        }

        /// The triangle beside a folder: shows what is inside it right here, or hides it again.
        @objc func toggle(_ sender: NSButton) {
            guard let table = sender.enclosingScrollView?.documentView as? NSTableView else { return }
            let row = table.row(for: sender)
            if items.indices.contains(row) { pane.expanded.formSymmetricDifference([items[row].url]) }
        }

        func tableViewSelectionDidChange(_ note: Notification) {
            guard !syncing, let table = note.object as? NSTableView else { return }
            pane.selection = urls(table); activate()
            pane.selectionBytes = table.selectedRowIndexes.reduce(0) { $0 + max(items[$1].size, 0) }
        }
        func tableView(_ table: NSTableView, sortDescriptorsDidChange old: [NSSortDescriptor]) {
            // Click one header, then another: the first click now breaks the ties of the second.
            guard !syncing, let d = table.sortDescriptors.first, let key = d.key else { return }
            let before = table.sortDescriptors.dropFirst().first
            pane.setSort(Sort(key: key, up: d.ascending, key2: before?.key ?? "", up2: before?.ascending ?? true))
        }
        func tableView(_ table: NSTableView, typeSelectStringFor column: NSTableColumn?, row: Int) -> String? { items[row].isHeader ? nil : items[row].name }   // type a name to jump to it

        // MARK: Renaming where the name stands

        func edit(_ row: Int, in table: NSTableView) {
            let column = table.column(withIdentifier: .init("name"))
            guard items.indices.contains(row), column >= 0, let field = (table.view(atColumn: column, row: row, makeIfNecessary: true) as? NSTableCellView)?.textField else { return }
            let name = items[row].name
            (editing, field.stringValue, field.isEditable, field.delegate) = (items[row].url, name, true, self)
            table.scrollRowToVisible(row)
            table.window?.makeFirstResponder(field)
            field.currentEditor()?.selectedRange = NSRange(location: 0, length: ((name as NSString).deletingPathExtension as NSString).length)   // not the extension
        }
        func controlTextDidEndEditing(_ note: Notification) {
            guard let field = note.object as? NSTextField, let url = editing else { return }
            (editing, field.isEditable) = (nil, false)
            let cancelled = (note.userInfo?["NSTextMovement"] as? Int) == NSTextMovement.cancel.rawValue
            let name = field.stringValue
            field.stringValue = url.lastPathComponent   // the list shows the new name once the rename has really happened
            if !cancelled { parent.browser.rename(url, to: name) }
        }

        // MARK: Drag and drop

        // Drag out: the real file. Drop in: onto a folder row puts it in that folder, anywhere else in the folder shown.
        func tableView(_ table: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? { items[row].isHeader ? nil : items[row].url as NSURL }
        private func folder(at row: Int, _ how: NSTableView.DropOperation) -> URL? { how == .on && items.indices.contains(row) && items[row].isDir ? items[row].url : nil }
        func tableView(_ table: NSTableView, validateDrop info: NSDraggingInfo, proposedRow: Int, proposedDropOperation: NSTableView.DropOperation) -> NSDragOperation {
            let target = folder(at: proposedRow, proposedDropOperation)
            if target == nil { table.setDropRow(-1, dropOperation: .on) }   // the whole list is the target
            return aim.aim(info, folder: target, dir: pane.dir) { pane.go($0) }
        }
        func tableView(_ table: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
            let urls = DropAim.files(info), target = folder(at: row, dropOperation)
            parent.browser.drop(urls, into: target ?? pane.dir, move: aim.aim(info, folder: target, dir: pane.dir) { _ in } == .move)
            return !urls.isEmpty
        }

        @objc func open(_ sender: NSTableView) { if sender.clickedRow >= 0, !items[sender.clickedRow].isHeader { actions.open(urls(sender)) } }

        func key(_ event: NSEvent, in table: NSTableView) -> Bool {
            // Right opens the picked folder in place, Left closes it, as in Finder's list.
            if [123, 124].contains(event.keyCode), event.modifierFlags.isDisjoint(with: [.command, .option, .control]) {
                let folders = table.selectedRowIndexes.map { items[$0] }.filter(\.isDir).map(\.url)
                if !folders.isEmpty { if event.keyCode == 124 { pane.expanded.formUnion(folders) } else { pane.expanded.subtract(folders) }; return true }
            }
            return actions.key(event, picked: urls(table)) { table.deselectAll(nil) }
        }

        func menu(in table: NSTableView, row: Int) -> NSMenu {
            let onFile = row >= 0 && !items[row].isHeader
            if onFile, !table.selectedRowIndexes.contains(row) { table.selectRowIndexes([row], byExtendingSelection: false) }
            return actions.menu(picked: onFile ? urls(table) : [])
        }
    }
}

/// NSTableView that hands keys, right-clicks and focus to the coordinator.
final class KeyTable: NSTableView, NSServicesMenuRequestor {
    weak var owner: FileTable.Coordinator?
    private var picked: Set<URL> { owner?.actions.pane.picked ?? [] }
    override func validRequestor(forSendType send: NSPasteboard.PasteboardType?, returnType back: NSPasteboard.PasteboardType?) -> Any? {
        servicesTake(send, back, picked) ? self : super.validRequestor(forSendType: send, returnType: back)
    }
    func writeSelection(to board: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool { servicesWrite(picked, to: board) }
    override func keyDown(with event: NSEvent) { if owner?.key(event, in: self) != true { super.keyDown(with: event) } }
    override func menu(for event: NSEvent) -> NSMenu? { owner?.menu(in: self, row: row(at: convert(event.locationInWindow, from: nil))) }
    override func becomeFirstResponder() -> Bool { owner?.activate(); return super.becomeFirstResponder() }
    // A new table has no width yet; once it has one, fit the columns to it (afterwards AppKit does this on every resize).
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); DispatchQueue.main.async { [weak self] in self?.sizeToFit() } }
}
