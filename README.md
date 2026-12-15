# Sift for Mac

A fast file browser for macOS, made as an alternative to Finder. Tabs down
the side, split view, a real list that stays quick with 100,000 files,
search with filters, and every file change undoable.

![Sift](docs/screenshot.png)

The feature set is modelled on [Arke](https://github.com/Koimsurai/Arke),
a file manager for Windows and Linux. Sift is a separate, native Mac app
written from scratch in Swift; it shares no code with Arke.

## Features

**Browsing**
- Vertical tabs: pin, rename, reorder, close others, reopen closed (⇧⌘T),
  ⌘1–9 to jump, ⌃Tab to cycle. Tabs come back after a restart.
- Split view (⌘D) with two folders side by side.
- Views: Icons in four sizes with real thumbnails, List, Details, Columns
  and Photos (pictures and videos by month). ⌥⌘1–⌥⌘9 switch views, ⌘+ / ⌘−
  resize icons. Each folder remembers its view and sort.
- Type a path (⌘L, Tab completes), Back / Forward (⌘[ / ⌘]), up (⌘↑ or
  Backspace).
- Home page with favorites, recent folders and recent files, a folder tree,
  places and drives (with eject), and a shelf for collecting files.
- Quick Look (Space), preview pane (⇧⌘P), hidden files (⇧⌘.).
- Command palette (⌘K) for every command.

**Files**
- Copy, cut, paste, duplicate (⇧⌘D), move to Trash, delete immediately.
- Undo and redo (⌘Z / ⇧⌘Z) for copies, moves, renames, trashing and new
  folders.
- Copies use APFS clones where possible, show progress, and can be paused
  or cancelled. Big copies queue up.
- Keep Both / Replace / Skip when names clash, per file.
- Rename in place (F2), rename many at once (⇧⌘R), New Folder with
  Selection (⌃⌘N).
- Compress to zip, extract archives, browse inside an archive.
- Paste a picture or text from the clipboard as a new file.
- Get Info, folder sizes, Copy Path (⌥⌘C).
- Drag in and out, drop onto folders, spring-loaded folders.

**Search**
- Instant filter as you type in the current folder.
- Search this folder, its subfolders or the whole Mac, with filters such as
  `type:`, `ext:`, `size:`, `dm:` (date modified), `file:`, `folder:` and
  `content:`.

**Other**
- Connect to Server (⇧⌘K): SMB, AFP, WebDAV, FTP and NFS.
- Settings: appearance, accent, background, text size, layout (sidebar or
  a tab strip with a floating dock), and editable keyboard shortcuts.
- Workspaces: save and restore a set of tabs.
- `sift://` links to open, reveal or search from other apps and scripts.

## What you need

- macOS Tahoe (26) or later.
  - Tested on a MacBook Air (13-inch, M4, 2025) with macOS Tahoe 26.6.2.

## Setup

1. Get `Sift.zip` from the Releases page, unzip it and drag Sift into
   Applications.
2. The app isn't notarized by Apple, so macOS may say it can't be opened or
   is damaged. To allow it, run this once in Terminal:

       xattr -dr com.apple.quarantine /Applications/Sift.app

3. Open Sift. macOS asks the first time Sift opens folders such as
   Documents, Desktop and Downloads; allow them. To see everything,
   including the Trash, allow Sift under System Settings › Privacy &
   Security › Full Disk Access.

## Good to know

- Finder still handles the desktop, Open and Save dialogs, and "Show in
  Finder" in other apps. macOS doesn't let another app take those over.
- Dragging a tab out of the window isn't supported; use Move Tab to New
  Window instead.

## Building from source

Needs Apple's Command Line Tools:

    xcode-select --install
    ./build.sh

`build.sh` compiles `Sources/`, draws the icon from `icon.swift`, signs the
app (with your Apple Development certificate if you have one, so folder
permissions survive rebuilds), runs a self-test and copies the app to
`/Applications/Sift.app`.

## License

MIT
