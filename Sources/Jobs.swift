import Foundation

// MARK: - File jobs: every change is a step that can be undone

enum Clash: Sendable { case keepBoth, replace, skip }

/// One file change. Running it yields the step that undoes it (`remove` has none).
enum Step: Sendable, Equatable {
    case copy(URL, URL)      // from, to. Undone by putting `to` in the Trash.
    case move(URL, URL)      // from, to (also a rename)
    case trash(URL)
    case untrash(URL, URL)   // where it lies in the Trash, where it goes back to
    case create(URL)         // a new folder
    case remove(URL)         // deleted for good
    case zip([URL], URL)     // files, the new .zip
    case unpack(URL, URL)    // an archive, the new folder its contents go into
    case convert(URL, URL)   // a picture or sound file, the new file in another format (its extension says which)
}

func isArchive(_ url: URL) -> Bool { ["zip", "7z", "rar", "tar", "gz", "tgz", "bz2", "tbz", "xz", "txz"].contains(url.pathExtension.lowercased()) }

/// Runs a system tool to the end. Cancel stops it; a stop or a failure removes the half-made `partial`.
func runTool(_ tool: String, _ arguments: [String], in dir: URL? = nil, control: Control, partial: URL) throws {
    let p = Process(), said = Pipe()
    (p.executableURL, p.arguments, p.currentDirectoryURL, p.standardOutput, p.standardError) = (URL(fileURLWithPath: tool), arguments, dir, FileHandle.nullDevice, said)
    try p.run()
    while p.isRunning {
        do { try control.checkpoint() } catch { p.terminate(); p.waitUntilExit(); try? FileManager.default.removeItem(at: partial); throw error }
        usleep(50_000)
    }
    guard p.terminationStatus == 0 else {
        try? FileManager.default.removeItem(at: partial)
        let why = String(decoding: said.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        throw Problem(errorDescription: why.isEmpty ? "\((tool as NSString).lastPathComponent) couldn't finish." : String(why.suffix(300)))
    }
}

/// The names inside an archive (bsdtar reads zip, tar, 7z, rar and the compressed tars).
func archiveContents(_ archive: URL) async -> [String] {
    await Task.detached {
        let p = Process(), out = Pipe()
        (p.executableURL, p.arguments, p.standardOutput, p.standardError) = (URL(fileURLWithPath: "/usr/bin/bsdtar"), ["-tf", archive.path], out, FileHandle.nullDevice)
        guard (try? p.run()) != nil else { return [] }
        return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").map(String.init)
    }.value
}

struct Halted: Error {}   // the user cancelled

/// Pause and cancel, shared between the window and the worker thread.
final class Control: @unchecked Sendable {
    private let lock = NSLock()
    private var paused = false, cancelled = false
    private(set) var waited = 0.0   // seconds spent paused, so they don't count as copying time (worker thread only)
    func set(paused p: Bool? = nil, cancelled c: Bool? = nil) {
        lock.lock(); defer { lock.unlock() }
        if let p { paused = p }
        if let c { cancelled = c }
    }
    /// Called between files and between chunks of a big file: waits while paused, throws once cancelled.
    func checkpoint() throws {
        while true {
            lock.lock(); let (p, c) = (paused, cancelled); lock.unlock()
            if c { throw Halted() }
            if !p { return }
            usleep(50_000); waited += 0.05
        }
    }
}

private func same(_ a: URL, _ b: URL) -> Bool { a.standardizedFileURL.path == b.standardizedFileURL.path }

func sameVolume(_ a: URL, _ b: URL) -> Bool {
    guard let x = (try? a.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier,
          let y = (try? b.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier else { return false }
    return x.isEqual(y)
}

/// Sources whose name is already taken in `dir`. A file that already lives in `dir` doesn't count: pasting it there makes a second copy.
func clashes(_ urls: [URL], in dir: URL) -> [URL] {
    urls.filter { !same($0.deletingLastPathComponent(), dir) && FileManager.default.fileExists(atPath: dir.appendingPathComponent($0.lastPathComponent).path) }
}

/// The steps that copy or move `urls` into `dir`. Nothing is ever overwritten: a replaced item goes to the Trash first.
/// `each` holds the choice for single names, where the user made one; `clash` covers the rest.
func plan(_ urls: [URL], to dir: URL, move: Bool, clash: Clash, each: [String: Clash] = [:]) throws -> [Step] {
    let to = dir.standardizedFileURL.path
    var steps: [Step] = [], taken = Set<String>()   // names this batch already uses
    for u in urls {
        let from = u.standardizedFileURL.path
        if to == from || to.hasPrefix(from + "/") { throw Problem(errorDescription: "Can't put “\(u.lastPathComponent)” inside itself.") }
        let here = same(u.deletingLastPathComponent(), dir)
        if move && here { continue }   // already there
        var dest = dir.appendingPathComponent(u.lastPathComponent)
        let inBatch = taken.contains(dest.lastPathComponent)
        if inBatch || FileManager.default.fileExists(atPath: dest.path) {
            switch here ? .keepBoth : each[u.lastPathComponent] ?? clash {
            case .skip: continue
            case .replace where !inBatch: steps.append(.trash(dest))
            default: dest = freeURL(u.lastPathComponent, in: dir, avoiding: taken)
            }
        }
        taken.insert(dest.lastPathComponent)
        steps.append(move ? .move(u, dest) : .copy(u, dest))
    }
    return steps
}

func treeSize(_ url: URL) -> Int64 {
    func size(_ u: URL) -> Int64 { Int64((try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
    guard let all = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return size(url) }
    return all.reduce(size(url)) { $0 + size($1 as! URL) }
}

/// Byte counts for the progress bar, filled in by copyfile's callback.
final class CopyProgress {
    var base: Int64 = 0      // finished top-level items
    var inTree: Int64 = 0    // finished files inside the folder being copied
    var current: Int64 = 0   // the file being copied
    let total: Int64, control: Control, report: @Sendable (Double, String, String) -> Void   // fraction, the file, sizes and time left
    private var last = 0.0
    private let began = CFAbsoluteTimeGetCurrent()
    init(total: Int64, control: Control, report: @escaping @Sendable (Double, String, String) -> Void) { (self.total, self.control, self.report) = (max(total, 1), control, report) }
    func tick(_ path: String?) {
        let now = CFAbsoluteTimeGetCurrent()
        guard now - last > 0.1 else { return }   // ten updates a second is plenty
        last = now
        let done = min(base + inTree + current, total)
        report(Double(done) / Double(total), ((path ?? "") as NSString).lastPathComponent, transferStats(done: done, total: total, elapsed: now - began - control.waited))
    }
}

/// How long is left, in Finder's words.
func timeLeft(_ seconds: Double) -> String {
    let m = Int((seconds / 60).rounded())
    switch seconds {
    case ..<52.5: return "About \(max(1, Int((seconds / 5).rounded())) * 5) seconds remaining"
    case ..<90: return "About a minute remaining"
    case ..<3570: return "About \(m) minutes remaining"
    default: return "About \(m / 60) hour\(m < 120 ? "" : "s")" + (m % 60 == 0 ? "" : " \(m % 60) min") + " remaining"
    }
}

/// The line under a copy's bar: 1.2 GB of 4.5 GB · About 2 minutes remaining. The time is the average speed so far, carried forward.
func transferStats(done: Int64, total: Int64, elapsed: Double) -> String {
    let sizes = "\(done.formatted(.byteCount(style: .file))) of \(total.formatted(.byteCount(style: .file)))"
    guard elapsed >= 2, done > 0, done < total else { return sizes }   // a guess made any earlier jumps about
    return sizes + " · " + timeLeft(Double(total - done) * elapsed / Double(done))
}

/// What a job is called while it runs, as Finder words it: Copying 3 items to “Music”. Other jobs keep their plain name.
func jobTitle(_ name: String, _ steps: [Step]) -> String {
    let pairs: [(URL, URL)] = steps.compactMap { if case .copy(let a, let b) = $0 { (a, b) } else if case .move(let a, let b) = $0 { (a, b) } else { nil } }
    guard let verb = ["Copy": "Copying", "Move": "Moving"][name], let first = pairs.first else { return name }
    let folder = FileManager.default.displayName(atPath: first.1.deletingLastPathComponent().path)
    return "\(verb) \(pairs.count == 1 ? "“\(first.0.lastPathComponent)”" : "\(pairs.count) items") to “\(folder)”"
}

private let copyCallback: copyfile_callback_t = { what, stage, state, src, _, context in
    guard let context else { return COPYFILE_CONTINUE }
    let p = Unmanaged<CopyProgress>.fromOpaque(context).takeUnretainedValue()
    if stage == COPYFILE_ERR { return COPYFILE_QUIT }
    if what == COPYFILE_COPY_DATA {
        var n: off_t = 0
        copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &n)
        p.current = n
    } else if what == COPYFILE_RECURSE_FILE && stage == COPYFILE_FINISH {
        var info = stat()
        if let src, lstat(src, &info) == 0 { p.inTree += info.st_size }
        p.current = 0
    }
    p.tick(src.map { String(cString: $0) })
    do { try p.control.checkpoint() } catch { return COPYFILE_QUIT }
    return COPYFILE_CONTINUE
}

/// Copies a file or a whole folder with the system's copyfile: instant clones on the same APFS disk, progress and cancel otherwise.
func copyTree(_ from: URL, _ to: URL, _ progress: CopyProgress) throws {
    // Checked first so that everything at `to` after this line is ours, and safe to remove when the copy fails half-way.
    guard !FileManager.default.fileExists(atPath: to.path) else { throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: to.path]) }
    let state = copyfile_state_alloc()
    defer { copyfile_state_free(state) }
    copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(copyCallback, to: UnsafeRawPointer.self))
    copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(progress).toOpaque())
    if copyfile(from.path, to.path, state, copyfile_flags_t(COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_CLONE)) != 0 {
        let code = errno
        try? FileManager.default.removeItem(at: to)   // the unfinished copy
        do { try progress.control.checkpoint() } catch { throw Halted() }
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: from.path])
    }
}

/// Runs the steps in order, off the main thread. Returns the steps that undo whatever was done, also when it stopped half-way.
func perform(_ steps: [Step], control: Control, report: @escaping @Sendable (Double, String, String) -> Void) -> (undo: [Step], error: Error?) {
    let fm = FileManager.default
    // Only real copies take time: a move within one disk is a rename.
    let sizes: [Int64?] = steps.map {
        switch $0 {
        case .copy(let a, _): return treeSize(a)
        case .move(let a, let b) where !sameVolume(a, b.deletingLastPathComponent()): return treeSize(a)
        default: return nil
        }
    }
    let progress = CopyProgress(total: sizes.reduce(0) { $0 + ($1 ?? 0) }, control: control, report: report)
    var undo: [Step] = []
    do {
        for (step, size) in zip(steps, sizes) {
            try control.checkpoint()
            switch step {
            case .copy(let a, let b):
                try copyTree(a, b, progress)
                undo.append(.trash(b))
            case .move(let a, let b):
                if size != nil { try copyTree(a, b, progress); try fm.removeItem(at: a) } else { try fm.moveItem(at: a, to: b) }   // moveItem refuses to replace
                undo.append(.move(b, a))
            case .trash(let a):
                var inTrash: NSURL?
                try fm.trashItem(at: a, resultingItemURL: &inTrash)
                if let inTrash { undo.append(.untrash(inTrash as URL, a)) }
            case .untrash(let inTrash, let a):
                try fm.moveItem(at: inTrash, to: a)
                undo.append(.trash(a))
            case .create(let dir):
                try fm.createDirectory(at: dir, withIntermediateDirectories: false)
                undo.append(.trash(dir))
            case .remove(let a):
                try fm.removeItem(at: a)
            case .zip(let files, let out):
                let dir = out.deletingLastPathComponent()   // names inside the zip are relative to the folder it is made in
                let names = files.map { same($0.deletingLastPathComponent(), dir) ? $0.lastPathComponent : $0.path }
                try runTool("/usr/bin/zip", ["-r", "-q", "-y", out.path, "--"] + names, in: dir, control: control, partial: out)
                undo.append(.trash(out))
            case .unpack(let archive, let dest):
                try fm.createDirectory(at: dest, withIntermediateDirectories: false)
                if archive.pathExtension.lowercased() == "zip" { try runTool("/usr/bin/ditto", ["-x", "-k", archive.path, dest.path], control: control, partial: dest) }
                else { try runTool("/usr/bin/bsdtar", ["-xf", archive.path, "-C", dest.path], control: control, partial: dest) }
                undo.append(.trash(dest))
            case .convert(let file, let out):
                guard let (tool, arguments) = converter(file, out) else { throw Problem(errorDescription: "Sift can't convert to \(out.pathExtension).") }
                guard !fm.fileExists(atPath: out.path) else { throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: out.path]) }   // sips would replace it
                try runTool(tool, arguments, control: control, partial: out)
                undo.append(.trash(out))
            }
            (progress.base, progress.inTree, progress.current) = (progress.base + (size ?? 0), 0, 0)
        }
    } catch { return (undo.reversed(), error) }
    return (undo.reversed(), nil)
}
