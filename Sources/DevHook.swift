import SwiftUI
import AVKit
import QuickLook
import Quartz
import UniformTypeIdentifiers

// MARK: - Dev hook

@MainActor private var heard: AVPlayer?

/// The terminal on this Mac can't see the screen or press keys, so the app can drive itself:
/// `Sift --script "go=/tmp/x;select=a.txt;focus;key=49, ;print;snap=/tmp/a.png;quit"` runs one step every 0.8 s.
/// Script runs use fresh settings and save nothing; add --persist AFTER the script to test saving (an argument before --script makes
/// AppKit take the script text for a file to open, and no window appears).
/// view=details|icons|list|columns|photos, size=<points>, column=<name> (select in the last column), where (view, columns, target folder, picked).
/// key=<keyCode>,<characters>[,cmd]   49 space, 36 return, 8 c, 9 v, 13 w, 17 t, 2 d
@MainActor func runScript(_ script: String, on browser: Browser) async {
    func find<T: NSView>(_ type: T.Type, in view: NSView?) -> T? {
        if let hit = view as? T { return hit }
        for sub in view?.subviews ?? [] { if let hit = find(type, in: sub) { return hit } }
        return nil
    }
    setvbuf(stdout, nil, _IONBF, 0)
    if !FolderPrefs.persistent {   // a test run must not leave its window size or hidden sidebar behind for the real Sift to open with
        for w in NSApp.windows { w.setFrameAutosaveName(""); find(NSSplitView.self, in: w.contentView)?.autosaveName = nil }
    }
    for step in script.split(separator: ";") {
        await withCheckedContinuation { c in DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { c.resume() } }   // not Task.sleep: closing the window cancels this task, and the waits must still wait
        print(">", step, "at", Int(ProcessInfo.processInfo.systemUptime * 1000) % 100000, "ms")
        let parts = step.split(separator: "=", maxSplits: 1).map(String.init), arg = parts.count > 1 ? parts[1] : ""
        let window = NSApp.windows.first { $0.isVisible && !($0 is NSPanel) }
        switch parts[0] {
        case "go": browser.pane.go(URL(fileURLWithPath: arg))
        case "split": browser.tab.toggleSplit()
        case "filter": browser.pane.filter = arg
        case "scope": browser.pane.scope = Scope(rawValue: arg) ?? .folder
        case "names": print("names:", browser.pane.shown.prefix(12).map(\.name))
        case "run": if let c = Cmd.named(arg) { c.go(browser) } else { print("no command", arg) }   // run=<command id>
        case "url": if let u = URL(string: arg) { browser.handle(u) }                                // url=sift://…
        case "state": print("sheet=\(browser.sheet?.id ?? "-") shelf=\(browser.shelf.count) home=\(browser.pane.atHome) group=\(browser.pane.group) expanded=\(browser.pane.expanded.count)",
                            "scope=\(browser.pane.scope.rawValue) filter=\(browser.pane.filter) failure=\(browser.failure ?? "-") favorites=\(Prefs.shared.favorites.count) renaming=\(browser.renaming != nil)")
        case "sheet": (browser.sheet, browser.failure, browser.prompt) = (nil, nil, nil)
        case "pref": let kv = arg.split(separator: ":", maxSplits: 1).map(String.init)                // pref=scale:1.3
            switch kv.first { case "scale": Prefs.shared.scale = Double(kv[1]) ?? 1; case "background": Prefs.shared.background = kv[1]; case "accent": Prefs.shared.accent = kv[1]
                              case "appearance": Prefs.shared.appearance = kv[1]; case "layout": Prefs.shared.layout = kv[1]; case "key": let p = kv[1].split(separator: ":").map(String.init); Prefs.shared.keys[p[0]] = p.count > 1 ? p[1] : nil
                              default: print("no pref", arg) }
        case "type":   // type=<text>: into the text field that has the keyboard, then Return
            if let field = window?.firstResponder as? NSTextView { field.selectAll(nil); field.insertText(arg, replacementRange: field.selectedRange()); field.insertNewline(nil) } else { print("no text field has the keyboard") }
        case "select": let names = Set(arg.split(separator: "|").map(String.init)); browser.pane.selection = Set(browser.pane.shown.filter { names.contains($0.name) }.map(\.url))   // select=a.txt|b.txt
        case "workspace": browser.loadWorkspace(arg)
        case "convert": browser.convert(browser.pane.picked, to: arg)                                 // convert=jpg, on the selection
        case "column+": Prefs.shared.columns.append(arg); browser.pane.loadGit()                      // column+=git: show a details column (this run only)
        case "git": print("git:", browser.pane.shown.prefix(40).compactMap { i in let w = GitMarks.word(for: i.url); return w.isEmpty ? nil : "\(i.name)=\(w)" })
        case "each": browser.sheet = .clash          // the "choose for each" sheet of a waiting name question
        case "column": if let last = browser.pane.trail.last { last.selection = Set(last.shown.filter { $0.name == arg }.map(\.url)) }   // select in the last column
        case "where": print("view=\(browser.pane.view.rawValue) size=\(Int(browser.pane.iconSize)) columns=\(browser.pane.trail.count + 1) here=\(browser.pane.here.lastPathComponent) picked=\(browser.pane.picked.map(\.lastPathComponent).sorted())")
        case "focus": NSApp.activate(); window?.makeKeyAndOrderFront(nil); window?.makeFirstResponder(find(KeyTable.self, in: window?.contentView) ?? find(KeyGrid.self, in: window?.contentView))
        case "key":
            let k = arg.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: k.count > 2 ? .command : [], timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: NSApp.keyWindow?.windowNumber ?? 0, context: nil, characters: k[1], charactersIgnoringModifiers: k[1],
                                        isARepeat: false, keyCode: UInt16(k[0]) ?? 0) { NSApp.sendEvent(e) }
        case "print":
            let ql = QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
            print("dir=\(browser.pane.dir.path) tabs=\(browser.tabs.count) panes=\(browser.tab.panes.count) shown=\(browser.pane.shown.count)",
                  "first=\(browser.pane.shown.first?.name ?? "-") selected=\(browser.pane.selection.count) quicklook=\(ql) windows=\(window == nil ? 0 : 1)",
                  "failure=\(browser.failure ?? "-") jobs=\(browser.jobs.count) undo=\(browser.undoStack.last?.name ?? "-") redo=\(browser.redoStack.last?.name ?? "-") ask=\(browser.ask?.count ?? 0)",
                  "active=\(NSApp.isActive) key=\(NSApp.keyWindow.map { "\(type(of: $0))" } ?? "-")")
        case "prompt": let p = browser.prompt; browser.prompt = nil; p?.action(arg)   // answers a one-line question (tab name, workspace name)
        case "connect": browser.connect(arg)
        case "settings": for m in NSApp.mainMenu?.items.first?.submenu?.items ?? [] where m.title.hasPrefix("Settings") { _ = m.target.map { NSApp.sendAction(m.action!, to: $0, from: m) } ?? NSApp.sendAction(m.action!, to: nil, from: m) }
        case "windows": print("windows:", NSApp.windows.filter { $0.isVisible }.map { "\($0.title)\($0.attachedSheet == nil ? "" : "+sheet")" })
        case "snapside":   // the sidebar alone, on a plain background (its glass comes out blank in a window snapshot)
            func tables(_ v: NSView) -> [NSTableView] { (v is NSTableView && !(v is KeyTable) ? [v as! NSTableView] : []) + v.subviews.flatMap(tables) }
            if let list = window?.contentView.flatMap(tables)?.first, let rep = list.bitmapImageRepForCachingDisplay(in: list.visibleRect) {
                let back = NSImage(size: list.visibleRect.size, flipped: false) { r in
                    NSColor(white: 0.17, alpha: 1).setFill(); r.fill()
                    list.effectiveAppearance.performAsCurrentDrawingAppearance { list.cacheDisplay(in: list.visibleRect, to: rep) }
                    rep.draw(in: r); return true
                }
                if let tiff = back.tiffRepresentation { try? NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: arg)) }
            }
        case "snap":   // snap=<png>[,<window title>]; a sheet is snapped in place of the window it covers
            let k = arg.split(separator: ",").map(String.init)
            var target = k.count > 1 ? NSApp.windows.first { $0.isVisible && $0.title.contains(k[1]) } : window
            if let sheet = target?.attachedSheet { target = sheet }
            let arg = k[0]
            if let v = target?.contentView?.superview ?? target?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                v.cacheDisplay(in: v.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: arg))
            }
        case "answer": browser.answer(arg == "replace" ? .replace : arg == "skip" ? .skip : .keepBoth)   // the "name is taken" question
        case "wait": break
        case "frame": if let window, let screen = window.screen { print("frame:", Int(window.frame.minX), Int(screen.frame.height - window.frame.maxY), Int(window.frame.width), Int(window.frame.height)) }   // from the top left
        case "size":   // size=<width>x<height>: resize the window (it stops at the smallest size allowed)
            let n = arg.split(separator: "x").compactMap { Double($0) }
            if let window, n.count == 2 { window.setFrame(NSRect(x: window.frame.minX, y: window.frame.maxY - n[1], width: n[0], height: n[1]), display: true) }
        case "popup":   // popup=<seconds>: the real right-click menu of the file list, for the picked files
            if let list = find(KeyTable.self, in: window?.contentView) ?? find(KeyGrid.self, in: window?.contentView), let window,
               let click = NSEvent.mouseEvent(with: .rightMouseDown, location: NSPoint(x: window.frame.width / 2, y: window.frame.height - 140), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                window.makeFirstResponder(list)
                let menu = Actions(browser: browser, tab: browser.tab, pane: browser.pane, home: browser.pane).menu(picked: browser.pane.picked)
                let close = Timer(timeInterval: Double(arg) ?? 4, repeats: false) { _ in MainActor.assumeIsolated { menu.cancelTracking() } }
                RunLoop.main.add(close, forMode: .common)
                print("services accepted:", list.validRequestor(forSendType: .fileURL, returnType: nil) != nil)
                NSMenu.popUpContextMenu(menu, with: click, for: list)
            }
        case "tag": browser.toggleTag(arg, on: browser.pane.picked)   // tag=Red: Finder's colour dot, clicked
        case "shiftclick":   // shiftclick=<name>: a Shift-click on that file in the icon, list or columns view
            if let grid = find(KeyGrid.self, in: window?.contentView), let window, let path = grid.owner?.paths(where: { $0.name == arg }).first, let box = grid.layoutAttributesForItem(at: path)?.frame,
               let click = NSEvent.mouseEvent(with: .leftMouseDown, location: grid.convert(NSPoint(x: box.midX, y: box.midY), to: nil), modifierFlags: .shift, timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1),
               let up = NSEvent.mouseEvent(with: .leftMouseUp, location: click.locationInWindow, modifierFlags: .shift, timestamp: click.timestamp, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0) {
                NSApp.postEvent(up, atStart: false)   // the grid waits to see whether the click turns into a drag
                grid.mouseDown(with: click)
            }
            else { print("shiftclick: no such file in a grid view") }
        case "spot":   // spot=<name>: where that file is on the screen, from the top left, for a real pointer test
            if let grid = find(KeyGrid.self, in: window?.contentView), let window, let screen = window.screen, let path = grid.owner?.paths(where: { $0.name == arg }).first, let box = grid.layoutAttributesForItem(at: path)?.frame {
                let p = window.convertPoint(toScreen: grid.convert(NSPoint(x: box.midX, y: box.midY), to: nil))
                print("spot:", Int(p.x), Int(screen.frame.height - p.y))
            }
        case "spotside":   // spotside=<row>: where that row of the sidebar is on the screen, from the top left, for a real pointer test
            func tables(_ v: NSView) -> [NSTableView] { (v is NSTableView && !(v is KeyTable) ? [v as! NSTableView] : []) + v.subviews.flatMap(tables) }
            if let list = window?.contentView.flatMap(tables)?.first, let window, let screen = window.screen, let row = Int(arg), row < list.numberOfRows {
                let box = list.rect(ofRow: row), p = window.convertPoint(toScreen: list.convert(NSPoint(x: box.midX, y: box.midY), to: nil))
                print("spotside:", Int(p.x), Int(screen.frame.height - p.y), "of", list.numberOfRows, "rows")
            }
        case "rightclick":   // the right-click menu for the picked files, with submenus
            for i in Actions(browser: browser, tab: browser.tab, pane: browser.pane, home: browser.pane).menu(picked: browser.pane.picked).items {
                print("menu:", i.isSeparatorItem ? "--" : i.view != nil ? "(colour dots)" : i.title, i.image == nil ? "" : "[icon]", i.submenu.map { "> " + $0.items.map { $0.isSeparatorItem ? "--" : $0.title }.joined(separator: " | ") } ?? "")
            }
        case "view": browser.pane.setView(ViewMode(rawValue: arg) ?? .details)
        case "size": browser.pane.setView(browser.pane.view, size: Double(arg) ?? 96)
        case "play": heard = find(SoundPlayer.Player.self, in: window?.contentView)?.player; heard?.isMuted = true; heard?.play()   // the previewed song, without a sound
        case "sound": print("sound:", heard.map { "rate=\($0.rate) at=\(($0.currentTime().seconds * 10).rounded() / 10) s" } ?? "no player")   // the song last started by play
        case "reopen":   // the window closed and shown again, as when it is closed and Sift is clicked in the Dock
            if let window { window.close(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { window.makeKeyAndOrderFront(nil) } }
        case "press":   // press=<title>: clicks that button in the alert or sheet that is up
            func buttons(_ v: NSView?) -> [NSButton] { (v as? NSButton).map { [$0] } ?? [] + (v?.subviews.flatMap(buttons) ?? []) }
            if let b = NSApp.windows.flatMap({ buttons($0.attachedSheet?.contentView) }).first(where: { $0.title == arg }) { b.performClick(nil) } else { print("no button", arg) }
        case "deleteforever":   // Delete Immediately, with its question already answered; prints how long the files stayed in the list
            let gone = browser.pane.picked, began = Date()
            browser.deleteForever(gone)
            Task { while browser.pane.shown.contains(where: { gone.contains($0.url) }) { try? await Task.sleep(for: .milliseconds(5)) }
                   print("left the list after", Int(Date().timeIntervalSince(began) * 1000), "ms") }
        case "pause": browser.jobs.first?.togglePause()
        case "cancel": browser.jobs.first?.cancel()
        case "job": print("job:", browser.jobs.first.map { "\($0.title) \(Int($0.fraction * 100))% \($0.detail) | \($0.stats) | paused=\($0.paused)" } ?? "none")
        case "menu":   // menu=Move to Trash picks that menu item
            for m in NSApp.mainMenu?.items ?? [] { if let sub = m.submenu, let i = sub.items.firstIndex(where: { $0.title == arg }) { sub.performActionForItem(at: i) } }
        case "menus": for m in NSApp.mainMenu?.items ?? [] { print(m.title, m.submenu?.items.map { "\($0.title)[\($0.keyEquivalent)]" } ?? []) }
        case "action":   // action=copy: sends what the Edit menu sends; the menu itself only works in the frontmost app
            var r = window?.firstResponder, sent = false
            while let x = r, !sent {   // walk the responder chain the way AppKit does
                let target: NSObject? = x.responds(to: Selector(arg)) ? x : x.supplementalTarget(forAction: Selector(arg), sender: nil) as? NSObject
                if let target { sent = true; print("sent to \(type(of: target)):", NSApp.sendAction(Selector(arg), to: target, from: nil)) }
                r = x.nextResponder
            }
            if !sent { print("nobody in the responder chain handles", arg) }
        case "quit": (browser.sheet, browser.ask, browser.failure) = (nil, nil, nil); try? await Task.sleep(for: .milliseconds(300)); NSApp.terminate(nil)   // an open sheet would hold the quit up
        default: print("unknown step \(step)")
        }
    }
}
