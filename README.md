# Sift for Mac

A fast file browser for macOS, made as an alternative to Finder. Tabs down
the side, split view, a real list that stays quick with 100,000 files,
search with filters, and every file change undoable.

![Sift](docs/screenshot.png)

The feature set is modelled on [Arke](https://github.com/Koimsurai/Arke),
a file manager for Windows and Linux. Sift is a separate, native Mac app
written from scratch in Swift; it shares no code with Arke. Disk usage,
Convert and comparing the two panes follow ideas from
[rustyfiles](https://github.com/gelenmedya/rustyfiles), again with no
shared code.

## Features

**Browsing**
- Vertical tabs: pin, rename, reorder, close others, reopen closed (⇧⌘T),
  ⌘1–9 to jump, ⌃Tab to cycle. Tabs come back after a restart.
- Split view (⌘D) with two folders side by side. Copy or Move to Other Pane
  (F5 / F6), and Select Differences from Other Pane (⇧F2) picks what the
  other folder lacks or has older or in another size.
- Views: Icons in four sizes with real thumbnails, List, Details, Columns,
  Gallery (a big preview over a strip of the folder) and Photos (pictures
  and videos by month). ⌥⌘1–⌥⌘9 switch views, ⌘+ / ⌘− resize icons. The
  view you pick stays as you browse, as in Finder; each folder remembers
  its sort.
- Details columns you choose (right-click the headings): Date Modified,
  Created, Added, Last Opened, Size, Kind, Tags and Git (Modified, New,
  Changes inside…). Sort by any of the first seven.
- Go menu with Finder's places and shortcuts: Recents (⇧⌘F), Documents,
  Desktop, Downloads, Home, Computer, AirDrop, iCloud Drive, Applications,
  Utilities, Trash and recent folders.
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
- Copies use APFS clones where possible, show what is going where with the
  sizes and the time left, and can be paused or cancelled. Big copies queue
  up.
- Keep Both / Replace / Skip when names clash, per file.
- Rename in place (F2), rename many at once (⇧⌘R), New Folder with
  Selection (⌃⌘N).
- Compress to zip, extract archives, browse inside an archive.
- Convert from the right-click menu: pictures to JPEG, PNG, HEIC or TIFF,
  sound to M4A, WAV, AIFF or FLAC. The new file lands next to the original.
  WebP and MP3 are offered too once their encoders are installed
  (`brew install webp ffmpeg`): macOS has none of its own.
- Paste a picture or text from the clipboard as a new file.
- Get Info in its own window, like Finder's, and editable: tags, Locked,
  Open with (and Change All), comments, custom icon, permissions.
- Folder sizes, Copy Path (⌥⌘C).
- Show Disk Usage: what takes the space in a folder, biggest first;
  double-click a folder to look inside it.
- Open With, Share, Services and Quick Actions in the right-click menu.
- Make Alias (⌃⌘A), Show Original, Show Package Contents, Print (⌘P),
  Open in Terminal, Add to Dock, Empty Trash (⇧⌘⌫), Eject (⌘E).
- Finder tags: colour dots next to names, a row of colours in the
  right-click menu, a Tags section in the sidebar.
- Drag in and out, drop onto folders, spring-loaded folders and tabs (hold
  files over a tab and it opens).

**Search**
- Instant filter as you type in the current folder.
- Search this folder, its subfolders or the whole Mac, with filters such as
  `type:`, `ext:`, `size:`, `dm:` (date modified), `tag:`, `recent:`,
  `file:`, `folder:` and `content:`.
- Save a search as a Smart Folder in the sidebar (⌥⌘N).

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
- Empty Trash and saving a file's comment go through Finder, so macOS asks
  once to let Sift control Finder.
- Put Back only works for things Sift itself moved to the Trash (use Undo).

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
