import SwiftUI
import QuickLookThumbnailing

// MARK: - Icons, List, Columns and Photos views (one collection view, four layouts)

/// Columns: the folder, then each folder picked in the column before, side by side.
struct ColumnsView: View {
    let browser: Browser, tab: Tab, pane: Pane
    /// The one file picked (not a folder: that opens as a column instead).
    private var previewed: URL? { pane.picked.count == 1 ? pane.picked.first.flatMap { item($0).isDir ? nil : $0 } : nil }

    var body: some View {
        GeometryReader { room in
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach([pane] + pane.trail) { column in
                        FileGrid(browser: browser, tab: tab, pane: column, home: pane, version: column.version, selection: column.selection,
                                 mode: .columns, iconSize: 16, dimmed: browser.dimmed, look: Prefs.shared.look)
                            .frame(width: 230)
                            .id(column.id)
                        Divider()
                    }
                    if let file = previewed {   // Finder's last column: the picked file itself
                        // It takes the room the columns leave, as in Finder (a column is 230 wide plus its line)
                        ColumnPreview(browser: browser, tab: tab, pane: pane, url: file)
                            .frame(width: max(300, room.size.width - CGFloat(pane.trail.count + 1) * 231)).id("preview")
                    }
                }
            }
            .onChange(of: pane.trail.count) { if let last = pane.trail.last { reader.scrollTo(last.id, anchor: .trailing) } }   // keep the newest column in sight
            .onChange(of: previewed) { if previewed != nil { reader.scrollTo("preview", anchor: .trailing) } }
        }
        }
    }
}

struct FileGrid: NSViewRepresentable {
    let browser: Browser, tab: Tab
    let pane: Pane   // the folder shown here
    let home: Pane   // the tab's pane this belongs to (differs from `pane` in the deeper columns of columns view)
    let version: Int, selection: Set<URL>, mode: ViewMode, iconSize: CGFloat, dimmed: Set<URL>, look: String   // passed in so SwiftUI calls updateNSView when they change

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let grid = KeyGrid(), me = context.coordinator
        grid.collectionViewLayout = NSCollectionViewFlowLayout()
        grid.register(FileCell.self, forItemWithIdentifier: FileCell.id)
        grid.register(MonthHeader.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader, withIdentifier: MonthHeader.id)
        (grid.dataSource, grid.delegate, grid.owner) = (me, me, me)
        (grid.isSelectable, grid.allowsMultipleSelection, grid.allowsEmptySelection) = (true, true, true)
        grid.backgroundColors = [.clear]
        grid.setDraggingSourceOperationMask(.every, forLocal: false)   // Finder decides: move on the same disk, copy to another
        grid.setDraggingSourceOperationMask(.every, forLocal: true)
        grid.registerForDraggedTypes([.fileURL])
        grid.setAccessibilityLabel("Files")
        let scroll = NSScrollView()
        (scroll.documentView, scroll.hasVerticalScroller, scroll.hasHorizontalScroller, scroll.autohidesScrollers, scroll.drawsBackground) = (grid, true, true, true, false)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let grid = scroll.documentView as? NSCollectionView, let layout = grid.collectionViewLayout as? NSCollectionViewFlowLayout else { return }
        let me = context.coordinator
        me.parent = self
        me.syncing = true; defer { me.syncing = false }   // changes made here are not the user's
        let reshaped = me.mode != mode || me.iconSize != iconSize || me.look != look
        let scale = Prefs.shared.scale, grouping = mode == .photos || (!pane.group.isEmpty && mode != .columns)
        if reshaped || (layout.headerReferenceSize.height > 0) != grouping {
            switch mode {
            case .columns:   // one name per line; the width follows the column (sizeForItemAt)
                (layout.scrollDirection, layout.minimumLineSpacing, layout.minimumInteritemSpacing) = (.vertical, 0, 0)
            case .gallery:   // one row of small pictures under the big preview; it scrolls sideways
                (layout.scrollDirection, layout.itemSize, layout.minimumLineSpacing, layout.minimumInteritemSpacing) = (.horizontal, NSSize(width: iconSize + 28, height: iconSize + 28 + 16 * scale), 6, 6)
            case .list:   // names run down a column and on into the next; the view scrolls sideways
                (layout.scrollDirection, layout.itemSize, layout.minimumLineSpacing, layout.minimumInteritemSpacing) = (.horizontal, NSSize(width: 240 * scale, height: (22 * scale).rounded()), 10, 0)
            default:
                (layout.scrollDirection, layout.itemSize, layout.minimumLineSpacing, layout.minimumInteritemSpacing) = (.vertical, NSSize(width: iconSize + 28, height: iconSize + 28 + 16 * scale), 6, 6)
            }
            layout.sectionInset = mode == .columns ? NSEdgeInsets(top: 4, left: 4, bottom: 4, right: 4) : NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
            layout.headerReferenceSize = grouping ? NSSize(width: 100, height: 34) : .zero
        }
        if me.version != version || reshaped || me.dimmed != dimmed {
            (me.version, me.mode, me.iconSize, me.dimmed, me.look) = (version, mode, iconSize, dimmed, look)
            me.load(pane.shown, into: grid)
        }
        if Set(grid.selectionIndexPaths.map { me.item($0).url }) != selection {
            grid.selectionIndexPaths = Set(me.paths { selection.contains($0.url) })
        }
    }

    @MainActor final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
        var parent: FileGrid
        var sections: [(title: String, items: [Item])] = []
        var version = -1, mode = ViewMode.details, iconSize: CGFloat = 0, dimmed = Set<URL>(), syncing = false, look = ""
        private let aim = DropAim()
        private var shapes: [URL: CGFloat] = [:]                     // width ÷ height of each picture, for the photo wall
        private var wall: [[NSSize]] = [], wallWidth: CGFloat = -1   // the photo wall's cell sizes, and the width they were worked out for
        private var typed = "", typedAt = Date.distantPast           // type a name to jump to it
        init(_ parent: FileGrid) { self.parent = parent }

        private var pane: Pane { parent.pane }
        var actions: Actions { Actions(browser: parent.browser, tab: parent.tab, pane: pane, home: parent.home) }
        func item(_ path: IndexPath) -> Item { sections[path.section].items[path.item] }
        func paths(where test: (Item) -> Bool) -> [IndexPath] {
            sections.indices.flatMap { s in sections[s].items.indices.filter { test(sections[s].items[$0]) }.map { IndexPath(item: $0, section: s) } }
        }
        private func picked(_ grid: NSCollectionView) -> Set<URL> { Set(grid.selectionIndexPaths.map { item($0).url }) }

        func load(_ items: [Item], into grid: NSCollectionView) {
            if mode == .photos {   // pictures and videos only, newest month first
                let media = items.filter { isMedia($0.kind) }.sorted { $0.modified > $1.modified }
                let months = Dictionary(grouping: media) { Calendar.current.dateComponents([.year, .month], from: $0.modified) }
                sections = months.keys.sorted { ($0.year ?? 0, $0.month ?? 0) > ($1.year ?? 0, $1.month ?? 0) }.map { month in
                    ((Calendar.current.date(from: month) ?? .distantPast).formatted(.dateTime.month(.wide).year()), months[month] ?? [])
                }
                measure(media.map(\.url), then: grid)
            } else { sections = grouped(items, by: mode == .columns ? "" : pane.group) }
            wallWidth = -1
            grid.reloadData()
        }

        /// Reads the pictures' shapes off the main thread, then lays the wall out again.
        // shortcut: one relayout when all are measured; do it in chunks if a folder of 20,000 photos takes too long to settle.
        private func measure(_ urls: [URL], then grid: NSCollectionView) {
            let unknown = urls.filter { shapes[$0] == nil }
            guard !unknown.isEmpty else { return }
            Task {
                let found = await Task.detached { Dictionary(unknown.map { ($0, pictureShape($0)) }) { a, _ in a } }.value
                shapes.merge(found) { $1 }
                wallWidth = -1
                grid.collectionViewLayout?.invalidateLayout()
            }
        }

        func numberOfSections(in grid: NSCollectionView) -> Int { sections.count }
        func collectionView(_ grid: NSCollectionView, numberOfItemsInSection section: Int) -> Int { sections[section].items.count }

        func collectionView(_ grid: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
            let cell = grid.makeItem(withIdentifier: FileCell.id, for: path)
            let i = item(path)
            (cell as? FileCell)?.show(i, mode: mode, side: mode == .photos ? iconSize * 2 : iconSize, dimmed: dimmed.contains(i.url))
            return cell
        }
        func collectionView(_ grid: NSCollectionView, viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind, at path: IndexPath) -> NSView {
            let header = grid.makeSupplementaryView(ofKind: kind, withIdentifier: MonthHeader.id, for: path)
            (header as? MonthHeader)?.label.stringValue = sections[path.section].title
            return header
        }
        func collectionView(_ grid: NSCollectionView, layout: NSCollectionViewLayout, sizeForItemAt path: IndexPath) -> NSSize {
            if mode == .columns { return NSSize(width: max(60, grid.bounds.width - 8), height: (24 * Prefs.shared.scale).rounded()) }
            guard mode == .photos else { return (layout as? NSCollectionViewFlowLayout)?.itemSize ?? .zero }
            if wallWidth != grid.bounds.width { buildWall(grid.bounds.width) }
            return wall[path.section][path.item]
        }

        /// A justified wall: each row is filled edge to edge by pictures of one height, each at its own shape, so nothing is cropped.
        /// The last row of a month keeps the standard height and stops short.
        private func buildWall(_ width: CGFloat) {
            let base = max(110, iconSize * 1.7), gap: CGFloat = 6, room = max(200, width - 21)   // 10 inset each side, 1 spare for rounding
            wall = sections.map { section in
                var sizes: [NSSize] = [], row: [CGFloat] = []
                func close(full: Bool) {
                    guard !row.isEmpty else { return }
                    let natural = row.reduce(0, +) * base, space = room - gap * CGFloat(row.count - 1)
                    let height = full || natural > space ? base * space / natural : base
                    sizes += row.map { NSSize(width: floor($0 * height), height: floor(height)) }
                    row = []
                }
                for item in section.items {
                    row.append(shapes[item.url] ?? 1.5)
                    if row.reduce(0, +) * base + gap * CGFloat(row.count - 1) >= room { close(full: true) }
                }
                close(full: false)
                return sizes
            }
            wallWidth = width
        }

        func collectionView(_ grid: NSCollectionView, didSelectItemsAt paths: Set<IndexPath>) { publish(grid) }
        func collectionView(_ grid: NSCollectionView, didDeselectItemsAt paths: Set<IndexPath>) { publish(grid) }
        func publish(_ grid: NSCollectionView) {
            guard !syncing else { return }
            pane.selection = picked(grid); actions.activate()
            pane.selectionBytes = grid.selectionIndexPaths.reduce(0) { $0 + max(item($1).size, 0) }
        }

        // Drag out: the real file. Drop in: copy into this folder.
        func collectionView(_ grid: NSCollectionView, canDragItemsAt paths: Set<IndexPath>, with event: NSEvent) -> Bool { true }
        func collectionView(_ grid: NSCollectionView, pasteboardWriterForItemAt path: IndexPath) -> NSPasteboardWriting? { item(path).url as NSURL }
        func collectionView(_ grid: NSCollectionView, draggingSession: NSDraggingSession, willBeginAt point: NSPoint, forItemsAt paths: Set<IndexPath>) {
            if !FolderPrefs.persistent { print("drag began:", paths.map { item($0).name }.sorted()) }   // test runs say so, since a drag can't be seen from a script
        }
        func collectionView(_ grid: NSCollectionView, validateDrop info: NSDraggingInfo, proposedIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
                            dropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
            aim.aim(info, folder: folder(at: proposedIndexPath.pointee as IndexPath, dropOperation.pointee), dir: pane.dir) { pane.go($0) }
        }
        func collectionView(_ grid: NSCollectionView, acceptDrop info: NSDraggingInfo, indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
            let urls = DropAim.files(info), target = folder(at: indexPath, dropOperation)
            parent.browser.drop(urls, into: target ?? pane.dir, move: aim.aim(info, folder: target, dir: pane.dir) { _ in } == .move)
            return !urls.isEmpty
        }
        /// The folder a drop would go into when it is let go right on one.
        private func folder(at path: IndexPath, _ how: NSCollectionView.DropOperation) -> URL? {
            guard how == .on, sections.indices.contains(path.section), sections[path.section].items.indices.contains(path.item) else { return nil }
            let i = item(path)
            return i.isDir ? i.url : nil
        }

        func open(in grid: NSCollectionView) { if !grid.selectionIndexPaths.isEmpty { actions.open(picked(grid)) } }

        func key(_ event: NSEvent, in grid: NSCollectionView) -> Bool {
            if mode == .columns, [123, 124].contains(event.keyCode) { return step(event.keyCode == 124 ? 1 : -1, from: grid) }
            if actions.key(event, picked: picked(grid), clear: { grid.deselectAll(nil); self.publish(grid) }) { return true }
            // Type letters to jump to the first name that starts with them; a pause starts a new word.
            guard event.modifierFlags.isDisjoint(with: [.command, .option, .control]), let text = event.charactersIgnoringModifiers,
                  !text.isEmpty, text.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.union(.punctuationCharacters).contains($0) }) else { return false }
            typed = (Date().timeIntervalSince(typedAt) < 1 ? typed : "") + text.lowercased()
            typedAt = Date()
            if let hit = paths(where: { $0.name.lowercased().hasPrefix(typed) }).first {
                grid.selectionIndexPaths = [hit]
                grid.scrollToItems(at: [hit], scrollPosition: .nearestHorizontalEdge)
                publish(grid)
            }
            return true
        }

        /// Columns view: Right goes into the next column (picking its first file if nothing is picked there), Left goes back.
        private func step(_ by: Int, from grid: NSCollectionView) -> Bool {
            var columns: [KeyGrid] = []
            func collect(_ view: NSView) { if let g = view as? KeyGrid, g.owner?.parent.home === parent.home { columns.append(g) }; view.subviews.forEach(collect) }
            grid.window?.contentView.map(collect)
            columns.sort { $0.convert(NSPoint.zero, to: nil).x < $1.convert(NSPoint.zero, to: nil).x }
            guard let at = columns.firstIndex(where: { $0 === grid }), columns.indices.contains(at + by) else { return true }
            let next = columns[at + by]
            grid.window?.makeFirstResponder(next)
            if next.selectionIndexPaths.isEmpty, next.numberOfSections > 0, next.numberOfItems(inSection: 0) > 0 {
                next.selectionIndexPaths = [IndexPath(item: 0, section: 0)]
                next.owner?.publish(next)
            }
            return true
        }

        func menu(in grid: NSCollectionView, at point: NSPoint) -> NSMenu {
            let hit = grid.indexPathForItem(at: point)
            if let hit, !grid.selectionIndexPaths.contains(hit) { grid.selectionIndexPaths = [hit]; publish(grid) }
            return actions.menu(picked: hit == nil ? [] : picked(grid))
        }

        /// Pinch on the trackpad to size the icons.
        func pinch(_ amount: CGFloat) { if mode == .icons || mode == .photos, abs(amount) > 0.01 { pane.setView(pane.view, size: min(256, max(32, pane.iconSize * (1 + amount)))) } }
    }
}

/// Every item from `a` to `b`, both included, in reading order (through group headings too). `counts`: how many items each section has.
func span(_ a: IndexPath, _ b: IndexPath, counts: [Int]) -> [IndexPath] {
    let (low, high) = (min(a, b), max(a, b))
    return counts.indices.flatMap { s in (0..<counts[s]).map { IndexPath(item: $0, section: s) } }.filter { $0 >= low && $0 <= high }
}

/// NSCollectionView that hands keys, double-clicks, right-clicks, pinches and focus to the coordinator.
final class KeyGrid: NSCollectionView, NSServicesMenuRequestor {
    weak var owner: FileGrid.Coordinator?
    private var picked: Set<URL> { owner?.actions.pane.picked ?? [] }
    override func validRequestor(forSendType send: NSPasteboard.PasteboardType?, returnType back: NSPasteboard.PasteboardType?) -> Any? {
        servicesTake(send, back, picked) ? self : super.validRequestor(forSendType: send, returnType: back)
    }
    func writeSelection(to board: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool { servicesWrite(picked, to: board) }
    override func keyDown(with event: NSEvent) { if owner?.key(event, in: self) != true { super.keyDown(with: event) } }
    private var anchor: IndexPath?   // where a Shift-click's range starts: the last item clicked without Shift
    override func mouseDown(with event: NSEvent) {
        let hit = indexPathForItem(at: convert(event.locationInWindow, from: nil))
        var event = event
        // Shift-click picks everything from the last plain click to here, as Finder's lists and Windows do. AppKit alone adds just the one item.
        if event.modifierFlags.contains(.shift), !event.modifierFlags.contains(.command), let hit, let from = anchor ?? selectionIndexPaths.min() {
            // Only a click does that. A Shift-drag carries the files off as any drag does: Shift is then for the app they are dropped on (VS Code opens them in the editor).
            var dragged = false
            while let next = window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged], until: .distantFuture, inMode: .eventTracking, dequeue: true), next.type != .leftMouseUp {
                if hypot(next.locationInWindow.x - event.locationInWindow.x, next.locationInWindow.y - event.locationInWindow.y) > 4 { dragged = true; break }
            }
            guard dragged, let plain = NSEvent.mouseEvent(with: .leftMouseDown, location: event.locationInWindow, modifierFlags: event.modifierFlags.subtracting(.shift), timestamp: event.timestamp,
                                                          windowNumber: event.windowNumber, context: nil, eventNumber: event.eventNumber, clickCount: event.clickCount, pressure: event.pressure) else {
                selectionIndexPaths = Set(span(from, hit, counts: (0..<numberOfSections).map { numberOfItems(inSection: $0) }))
                owner?.publish(self)
                return
            }
            event = plain   // without Shift, so the grid drags what is selected and doesn't add to it
        }
        else if hit != nil { anchor = hit }
        super.mouseDown(with: event)
        if event.clickCount == 2 { owner?.open(in: self) }
    }
    override func menu(for event: NSEvent) -> NSMenu? { owner?.menu(in: self, at: convert(event.locationInWindow, from: nil)) }
    override func becomeFirstResponder() -> Bool { owner?.actions.activate(); return super.becomeFirstResponder() }
    override func magnify(with event: NSEvent) { owner?.pinch(event.magnification) }
    override func setFrameSize(_ size: NSSize) {   // a wider or narrower window lays the photo wall and the columns out again
        let old = frame.width
        super.setFrameSize(size)
        if old != size.width { collectionViewLayout?.invalidateLayout() }
    }
}

/// One file: a big picture over its name (icons), a small icon beside its name (list), or the picture alone (photos).
final class FileCell: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("file")
    private let picture = NSImageView(), name = NSTextField(labelWithString: ""), arrow = NSImageView()   // arrow: "this is a folder", in columns
    private var mode = ViewMode.icons
    private var request: QLThumbnailGenerator.Request?

    override func loadView() {
        view = NSView()
        view.wantsLayer = true
        view.layer?.cornerRadius = 6
        picture.imageScaling = .scaleProportionallyUpOrDown
        name.lineBreakMode = .byTruncatingMiddle
        arrow.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
        arrow.contentTintColor = .tertiaryLabelColor
        view.addSubview(picture); view.addSubview(name); view.addSubview(arrow)
    }

    func show(_ item: Item, mode: ViewMode, side: CGFloat, dimmed: Bool) {
        if let request { QLThumbnailGenerator.shared.cancel(request) }   // this cell showed another file a moment ago
        (self.mode, representedObject, name.stringValue, view.toolTip, view.alphaValue) = (mode, item.url, item.name, item.name, dimmed ? 0.45 : 1)
        (name.isHidden, name.alignment, arrow.isHidden) = (mode == .photos, mode == .icons || mode == .gallery ? .center : .left, !(mode == .columns && item.isDir))
        name.font = .systemFont(ofSize: (mode == .icons || mode == .gallery ? 12 : 13) * Prefs.shared.scale)
        let dots = mode == .photos ? NSAttributedString() : Tags.dots(Tags.of(item.url))   // Finder's tag colours, after the name
        if dots.length > 0 {
            let text = NSMutableAttributedString(string: item.name)
            text.append(dots)
            name.attributedStringValue = text
        }
        picture.image = NSWorkspace.shared.icon(forFile: item.url.path)
        request = mode == .list || item.isDir ? nil : Thumbnails.load(item, side: side) { [weak self] image in
            if self?.representedObject as? URL == item.url { self?.picture.image = image }
        }
        view.setAccessibilityLabel(item.name)
        view.needsLayout = true
        paint()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let b = view.bounds
        switch mode {
        case .list, .columns:
            picture.frame = NSRect(x: 4, y: (b.height - 16) / 2, width: 16, height: 16)
            name.frame = NSRect(x: 26, y: (b.height - name.intrinsicContentSize.height) / 2, width: b.width - 46, height: name.intrinsicContentSize.height)
            arrow.frame = NSRect(x: b.width - 16, y: (b.height - 11) / 2, width: 10, height: 11)
        case .photos:
            picture.frame = b.insetBy(dx: 2, dy: 2)
        default:   // the name sits under the picture (AppKit counts y from the bottom)
            let line = name.intrinsicContentSize.height
            name.frame = NSRect(x: 4, y: 4, width: b.width - 8, height: line)
            picture.frame = NSRect(x: 10, y: line + 9, width: b.width - 20, height: b.height - line - 15)
        }
    }

    override var isSelected: Bool { didSet { paint() } }
    private func paint() {
        let colour = Prefs.shared.highlight
        view.layer?.backgroundColor = isSelected ? colour.withAlphaComponent(0.3).cgColor : nil
        view.layer?.borderWidth = isSelected && mode == .photos ? 3 : 0
        view.layer?.borderColor = colour.cgColor
    }
}

/// "December 2026" above a month of photos.
final class MonthHeader: NSView, NSCollectionViewElement {
    static let id = NSUserInterfaceItemIdentifier("month")
    let label = NSTextField(labelWithString: "")
    override init(frame: NSRect) {
        super.init(frame: frame)
        label.font = .boldSystemFont(ofSize: 14)
        label.frame = NSRect(x: 12, y: 6, width: 400, height: 20)
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError("not used") }
}
