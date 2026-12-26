// Which photos there are, what was chosen for each, and where their files are.
// Nothing in here deletes a photo. Files are only moved, and every move can be undone.
import CryptoKit
import Foundation

enum Choice: String, Codable, CaseIterable { case delete, ready, edit }

/// One file of a shot. `home` is where it came from, `at` is where it is now.
struct PhotoFile {
    enum Kind { case jpg, raw, sidecar }
    var home: URL
    var at: URL
    var print: String         // path, size and date when first seen
    var volume: String? = nil // the drive it is on, if it is not the Mac
    var kind: Kind {
        let e = home.pathExtension.lowercased()
        return jpgExts.contains(e) ? .jpg : rawExts.contains(e) ? .raw : .sidecar
    }
}

/// One shot: the JPG, the raw file and any sidecar that share a name in the same folder.
final class Photo: Identifiable {
    let id: String
    let name: String
    var files: [PhotoFile]
    var choice: Choice?
    var sent = false          // already in the folder for its choice

    init(id: String, name: String, files: [PhotoFile], choice: Choice? = nil, sent: Bool = false) {
        self.id = id; self.name = name; self.choice = choice; self.sent = sent
        self.files = files.sorted { $0.home.path < $1.home.path }
    }
    func has(_ k: PhotoFile.Kind) -> Bool { files.contains { $0.kind == k } }
    /// The file to show on screen, wherever it currently sits.
    var display: URL? { (files.first { $0.kind == .jpg } ?? files.first { $0.kind == .raw })?.at }
    var kind: String { !has(.jpg) ? "Raw" : has(.raw) ? "JPG + Raw" : "JPG" }
    /// Whether it has the file its folder needs: a JPG for ready, a raw file for edit.
    func canSend(_ c: Choice) -> Bool { has(c == .ready ? .jpg : .raw) }
}

struct Saved: Codable {
    struct File: Codable { var home: String, at: String, print: String, volume: String? }   // inside the photo folder unless it starts with /
    struct Record: Codable { var name: String, choice: Choice, sent: Bool, files: [File] }
    var version: Int? = 2
    var step: Int? = 0            // goes up with every save, see Journal
    var records: [String: Record] = [:]
}

/// Moves made since save number `step`. Once a newer save exists the moves are part of it, and only `stuck` still counts.
struct Journal: Codable {
    struct Move: Codable { var from: String, to: String, size: Int64, fromVolume: String?, toVolume: String? }
    var step: Int
    var moves: [Move]
    var stuck: [Move]             // moves to undo once their drive is back
}

struct MoveResult {
    var photos = 0, files = 0
    var skipped: [String] = []       // photos without the kind of file this folder needs
    var failed: [String] = []
}

final class Session {
    let root: URL
    private(set) var photos: [Photo] = []
    private let stateURL: URL, journalURL: URL
    private var saved = Saved()
    private var journal: [Journal.Move] = []     // moves made since the choices were last saved
    private var stuck: [Journal.Move] = []
    private var owner: [String: Photo] = [:] // which photo a moved file belongs to, by path
    private(set) var unreadable: [String] = []   // folders that could not be looked into
    private static var locks: [String: Int32] = [:]
    /// For tests that hand a folder to another process.
    static func releaseLocks() { locks.values.forEach { close($0) }; locks = [:] }
    private let fm = FileManager.default

    init(root: URL, stateDir: URL? = nil) throws {
        self.root = Files.canonical(root)
        let dir = stateDir ?? Files.supportFolder()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        // The drive is part of the key, so two cards with one name do not share choices.
        let key = SHA256.hash(data: Data((self.root.path + (Files.volumeID(self.root).map { "|" + $0 } ?? "")).utf8)).map { String(format: "%02x", $0) }.joined()
        stateURL = dir.appendingPathComponent(key + ".json")
        journalURL = dir.appendingPathComponent(key + ".moves")
        if Self.locks[key] == nil {     // held until the app quits
            let f = open(dir.appendingPathComponent(key + ".lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
            var l = flock(l_start: 0, l_len: 0, l_pid: 0, l_type: Int16(F_WRLCK), l_whence: Int16(SEEK_SET))
            guard f >= 0, fcntl(f, F_SETLK, &l) == 0 else { if f >= 0 { close(f) }; throw SortError("This folder is already open in another copy of Photo Sorter.") }
            Self.locks[key] = f
        }
        if fm.fileExists(atPath: stateURL.path) {
            guard let d = try? Data(contentsOf: stateURL), let s = try? JSONDecoder().decode(Saved.self, from: d) else {
                throw SortError("The saved choices for this folder could not be read. Nothing was changed.\n\nThe file is \(stateURL.path)")
            }
            guard (s.version ?? 2) <= 2 else { throw SortError("These choices were saved by a newer version of Photo Sorter. Please update the app.") }
            saved = s
        }
        do { _ = try fm.contentsOfDirectory(at: self.root, includingPropertiesForKeys: nil) } catch CocoaError.fileReadNoPermission {
            throw SortError("macOS did not let Photo Sorter look into this folder. Open System Settings, Privacy & Security, Files and Folders, and turn it on for Photo Sorter.")
        }
        recover()
        try scan()
    }

    // MARK: crash safety

    /// If the app or the Mac stopped between moving files and saving the choice, put those files back.
    private func recover() {
        guard let d = try? Data(contentsOf: journalURL) else { return }
        guard let j = try? JSONDecoder().decode(Journal.self, from: d) else {      // `scan` still finds the files
            try? fm.moveItem(at: journalURL, to: journalURL.appendingPathExtension("damaged-\(Int(Date().timeIntervalSince1970))")); return
        }
        for m in (j.stuck + (j.step == saved.step ?? 0 ? j.moves : [])).reversed() {
            let from = URL(fileURLWithPath: m.from), to = URL(fileURLWithPath: m.to)
            if Files.isOffline(to, volume: m.toVolume) || Files.isOffline(from, volume: m.fromVolume) { stuck.insert(m, at: 0); continue }
            try? fm.removeItem(at: Files.partial(for: to))
            if Files.exists(from) {
                // The copy to another drive was finished but the original not removed yet.
                if Files.isRegularFile(to), let a = try? Files.hash(from), let b = try? Files.hash(to), a == b { try? fm.removeItem(at: to) }
            } else if Files.isRegularFile(to), Files.size(to) == m.size {
                try? fm.createDirectory(at: from.deletingLastPathComponent(), withIntermediateDirectories: true)
                if (try? Files.move(to, from)) == nil { stuck.insert(m, at: 0) }
            }
        }
        try? writeJournal()
    }

    private func writeJournal() throws {
        if stuck.isEmpty, journal.isEmpty { try? fm.removeItem(at: journalURL) }
        else { try JSONEncoder().encode(Journal(step: saved.step ?? 0, moves: journal, stuck: stuck)).write(to: journalURL, options: .atomic) }
    }

    private func save() throws {
        saved.step = (saved.step ?? 0) + 1
        do { try JSONEncoder().encode(saved).write(to: stateURL, options: .atomic) } catch { saved.step! -= 1; throw error }
        journal = []
        try? writeJournal()
    }

    private func record(_ p: Photo) {
        saved.records[p.id] = p.choice.map { c in
            .init(name: p.name, choice: c, sent: p.sent, files: p.files.map { .init(home: rel($0.home), at: rel($0.at), print: $0.print, volume: $0.volume) })
        }
    }

    // MARK: finding photos

    private func rel(_ u: URL) -> String { u.path.hasPrefix(root.path + "/") ? String(u.path.dropFirst(root.path.count + 1)) : u.path }
    private func abs(_ p: String) -> URL { p.hasPrefix("/") ? URL(fileURLWithPath: p) : root.appendingPathComponent(p) }
    private static func stem(_ u: URL) -> String {
        let s = u.deletingPathExtension().lastPathComponent
        let isSide = u.pathExtension.lowercased() == "xmp" && rawExts.contains((s as NSString).pathExtension.lowercased())
        return isSide ? (s as NSString).deletingPathExtension : s
    }
    private static func usable(_ u: URL) -> Bool {
        let e = u.pathExtension.lowercased()
        return !u.lastPathComponent.hasPrefix("._") && (jpgExts.contains(e) || rawExts.contains(e) || e == "xmp")
    }
    private func print(_ u: URL) -> String {
        let v = try? URL(fileURLWithPath: u.path).resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        return "/\(rel(u))|\(v?.fileSize ?? 0)|\(Int((v?.contentModificationDate?.timeIntervalSince1970 ?? 0).rounded(.down)))"
    }
    /// Same size and date. The path part is left out: it differs if the file was first seen in one of the three folders.
    /// Memory cards round dates to 2 seconds.
    private static func sameFile(_ a: String, _ b: String) -> Bool {
        let x = a.split(separator: "|").suffix(2).compactMap { Int64($0) }, y = b.split(separator: "|").suffix(2).compactMap { Int64($0) }
        return x.count == 2 && y.count == 2 && x[0] == y[0] && (x[1] - y[1]).magnitude <= 2
    }
    private static let skipped: Set<String> = ["app", "photoslibrary", "aplibrary", "lrdata", "lrlibrary", "lrcat-data", "cocatalog"]

    private func scan() throws {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let walk = fm.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                       errorHandler: { [unowned self] u, _ in self.unreadable.append(u.lastPathComponent); return true }) else {
            throw SortError("Could not read \(root.path).")
        }
        var home: [String: PhotoFile] = [:]     // files still in their original folder
        var placed: [URL] = []                  // the folders this app made
        for case let url as URL in walk {
            let v = try? url.resourceValues(forKeys: keys)
            if v?.isDirectory == true {
                if Folder.all.contains(url.lastPathComponent.lowercased()) { placed.append(url); walk.skipDescendants() }
                else if url.lastPathComponent.hasPrefix(".") || Self.skipped.contains(url.pathExtension.lowercased()) { walk.skipDescendants() }
            } else if v?.isRegularFile == true, Self.usable(url) {      // links are ignored
                home[url.path] = PhotoFile(home: url, at: url, print: print(url))
            }
        }

        // 1. Photos with a remembered choice, wherever their files are now.
        // If a folder was emptied and its names used again, the photo whose size and date match owns the file.
        var claims: [String: (id: String, sure: Bool)] = [:]
        for (id, r) in saved.records.sorted(by: { $0.key < $1.key }) {
            for f in r.files where f.at != f.home {
                let at = abs(f.at), sure = !Files.isOffline(at, volume: f.volume) && Self.sameFile(print(at), f.print)
                if let c = claims[f.at], c.sure || !sure { continue }
                claims[f.at] = (id, sure)
            }
        }
        var list: [Photo] = [], known: [(id: String, files: [PhotoFile], cameHome: Int)] = []
        for (id, r) in saved.records {
            var files: [PhotoFile] = [], cameHome = 0
            for f in r.files {
                let h = abs(f.home), at = abs(f.at)
                if at != h, claims[f.at]?.id == id, Files.isOffline(at, volume: f.volume) || Files.isRegularFile(at) {
                    files.append(PhotoFile(home: h, at: at, print: f.print, volume: f.volume))
                } else if let now = home[h.path], Self.sameFile(now.print, f.print) {
                    files.append(now); home[h.path] = nil
                    if at != h { cameHome += 1 }     // put back by hand, or by `recover`
                }
            }
            known.append((id, files, cameHome))
        }
        for (id, matched, cameHome) in known {
            var files = matched
            let r = saved.records[id]!
            // One file of the shot was edited where it is. The other one is unchanged and still next to it, so it is the same shot.
            if files.contains(where: { $0.kind != .sidecar && $0.at == $0.home }) {
                for f in r.files where f.at == f.home { if let now = home.removeValue(forKey: abs(f.home).path) { files.append(now) } }
            }
            guard files.contains(where: { $0.kind != .sidecar }) else { continue }
            let allHome = cameHome > 0 && files.allSatisfy { $0.at == $0.home }
            list.append(Photo(id: id, name: r.name, files: files, choice: allHome && r.choice == .delete ? nil : r.choice, sent: r.sent && !allHome))
        }

        // 2. Everything else in the original folders, grouped by name.
        var groups: [String: [PhotoFile]] = [:]
        for f in home.values { groups[f.home.deletingLastPathComponent().appendingPathComponent(Self.stem(f.home)).path.lowercased(), default: []].append(f) }
        var fresh: [String: Photo] = [:]
        for (key, files) in groups where files.contains(where: { $0.kind != .sidecar }) {
            var id = key, n = 2
            while saved.records[id] != nil { id = "\(key)#\(n)"; n += 1 }   // the camera used this name before
            fresh[key] = Photo(id: id, name: Self.stem(files[0].home), files: files)
        }
        // 3. Photos in this app's folders that nobody remembers.
        let adopted = placed.sorted { $0.path < $1.path }.flatMap { adopt($0, &fresh, known: list) }
        list += adopted + fresh.values
        photos = list.sorted {
            let c = $0.id.localizedStandardCompare($1.id)
            return c == .orderedSame ? $0.id < $1.id : c == .orderedAscending
        }
        for p in photos { for f in p.files where f.at != f.home { owner[f.at.path] = p } }
        if !adopted.isEmpty { adopted.forEach(record); try save() }
    }

    /// Reads choices from one of the three folders. Needed after a folder was renamed, or if saved choices were lost.
    private func adopt(_ dir: URL, _ fresh: inout [String: Photo], known: [Photo]) -> [Photo] {
        let folder = dir.lastPathComponent.lowercased(), base = dir.deletingLastPathComponent()
        let choice: Choice = folder == Folder.delete ? .delete : folder == Folder.ready ? .ready : .edit
        let taken = Set(known.flatMap { $0.files.map(\.at.path) })
        let editing = Set(known.filter { p in p.choice == .edit || (p.choice == .ready && p.sent && p.files.allSatisfy { $0.at == $0.home }) }.map { $0.name.lowercased() })
        let found = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []).map { dir.appendingPathComponent($0.lastPathComponent) }.filter {
            Files.isRegularFile($0) && Self.usable($0) && !taken.contains($0.path)
                && (choice == .delete || (choice == .ready) == jpgExts.contains($0.pathExtension.lowercased()))
                && !(choice == .ready && editing.contains(Self.stem($0).lowercased()))     // the edited version of a photo already listed
        }
        let near = fresh.filter { $0.value.files[0].home.path.hasPrefix(base.path + "/") }
        let dirs = Set(near.values.map { $0.files[0].home.deletingLastPathComponent() })
        let missing: PhotoFile.Kind = choice == .ready ? .jpg : .raw
        var out: [Photo] = [], ids = Set(fresh.keys).union(known.map(\.id)).union(saved.records.keys)
        for (stem, files) in Dictionary(grouping: found, by: { Self.stem($0).lowercased() }).sorted(by: { $0.key < $1.key })
        where files.contains(where: { $0.pathExtension.lowercased() != "xmp" }) {
            // The other half of the pair is still in its original folder.
            let halves = choice == .delete ? [:] : near.filter { fresh[$0.key] != nil && $0.value.name.lowercased() == stem && !$0.value.has(missing) }
            let half = halves.count == 1 ? halves.first : nil
            let back = half?.value.files[0].home.deletingLastPathComponent() ?? (dirs.count == 1 ? dirs.first! : base)
            let moved = files.map { PhotoFile(home: back.appendingPathComponent($0.lastPathComponent), at: $0, print: print($0), volume: Files.volumeID($0)) }
            if let half { fresh[half.key] = nil; ids.remove(half.key) }
            let name = Self.stem(files[0]), key = back.appendingPathComponent(name).path.lowercased()
            var id = key, n = 2
            while ids.contains(id) { id = "\(key)#\(n)"; n += 1 }
            ids.insert(id)
            out.append(Photo(id: id, name: name, files: (half?.value.files ?? []) + moved, choice: choice, sent: true))
        }
        return out
    }

    // MARK: choices

    /// Can be called again at any time, also after a photo was sent to a folder.
    /// A changed choice first brings the photo's files back together. Delete then moves them at once,
    /// ready and edit wait for `send`.
    func set(_ p: Photo, _ c: Choice?) throws {
        guard c != p.choice else { return }
        let old = p.choice
        findSidecars(p)
        let away = p.files.indices.filter { p.files[$0].at != p.files[$0].home }
        if let i = p.files.indices.first(where: { Files.isOffline(p.files[$0].at, volume: p.files[$0].volume) }) {
            throw SortError("\(p.files[i].at.lastPathComponent) is on a drive that is not connected. Connect it to change this photo.")
        }
        if let first = away.first {
            let dir = p.files[first].home.deletingLastPathComponent()
            try Files.makeFolder(dir)
            var which = away
            var back = names(1, away.map { p.files[$0].home.lastPathComponent }).map(dir.appendingPathComponent)
            if back.contains(where: isTaken) {
                // A newer photo took a name. Rename the whole photo, so a raw file never ends up next to someone else's JPG.
                which = Array(p.files.indices)
                back = freeNames(which.map { p.files[$0].home.lastPathComponent }, in: dir, from: 2)
            }
            try relocate(p, zip(which, back).map { (i: $0.0, to: $0.1) })
            for i in which { p.files[i].home = p.files[i].at; p.files[i].print = print(p.files[i].at) }
        }
        p.choice = nil; p.sent = false
        do {
            if c == .delete {
                let dir = root.appendingPathComponent(Folder.delete)
                try Files.makeFolder(dir)
                try relocate(p, zip(p.files.indices, freeNames(p.files.map(\.at.lastPathComponent), in: dir)).map { (i: $0.0, to: $0.1) })
                p.sent = true
            }
            p.choice = c
        } catch { p.choice = old; record(p); try? save(); throw error }
        record(p)
        try save()
    }

    /// Photo editors write .xmp settings next to a photo at any time, also after it was sorted. They belong to the photo.
    private func findSidecars(_ p: Photo) {
        for f in p.files where f.kind != .sidecar {
            for full in [false, true] where !full || f.kind == .raw {        // A.xmp, and A.NEF.xmp
                func side(_ u: URL) -> URL { u.deletingLastPathComponent().appendingPathComponent((full ? u.lastPathComponent : Self.stem(u)) + ".xmp") }
                let at = side(f.at), home = side(f.home)
                func same(_ a: URL, _ b: URL) -> Bool { a.path.caseInsensitiveCompare(b.path) == .orderedSame }
                guard Files.isRegularFile(at), !p.files.contains(where: { same($0.at, at) || same($0.home, home) }),
                      !photos.contains(where: { q in q !== p && q.files.contains { same($0.at, at) } }) else { continue }
                p.files.append(PhotoFile(home: home, at: at, print: print(at), volume: Files.volumeID(at)))
                if at != home { owner[at.path] = p }
            }
        }
    }

    /// Moves every file of the list or none. The plan is written down first, so `recover` can undo it after a crash.
    private func relocate(_ p: Photo, _ moves: [(i: Int, to: URL)]) throws {
        guard !moves.isEmpty else { return }
        let plan = moves.map { m -> Journal.Move in
            let f = p.files[m.i].at
            return .init(from: f.path, to: m.to.path, size: Files.size(f) ?? 0, fromVolume: Files.volumeID(f), toVolume: Files.volumeID(m.to))
        }
        // These places are being used again, so older plans and older owners no longer apply.
        let touched = Set(plan.flatMap { [$0.from, $0.to] })
        stuck.removeAll { touched.contains($0.to) }
        for m in moves {
            if let q = owner[m.to.path], q !== p, !Files.exists(m.to) { q.files.removeAll { $0.at == m.to }; owner[m.to.path] = nil; record(q) }
        }
        journal += plan
        do { try writeJournal() } catch {
            journal.removeLast(plan.count)
            throw SortError("Could not write to this Mac’s disk, so nothing was moved. \(error.localizedDescription)")
        }
        var done = 0
        do {
            for m in moves { let old = p.files[m.i].at; try Files.move(old, m.to); place(p, m.i, m.to, from: old); done += 1 }
        } catch {
            journal.removeLast(plan.count)
            // The move that failed can leave an unfinished copy on a drive that was pulled out.
            let to = moves[done].to
            if Files.isOffline(to, volume: plan[done].toVolume) || Files.exists(to) || Files.exists(Files.partial(for: to)) { stuck.append(plan[done]) }
            var left: [String] = []
            for k in (0..<done).reversed() {
                let from = URL(fileURLWithPath: plan[k].from)
                do { try Files.move(moves[k].to, from); place(p, moves[k].i, from, from: moves[k].to) }
                catch { stuck.append(plan[k]); left.append(from.lastPathComponent) }
            }
            record(p)
            if left.isEmpty { try? writeJournal(); throw error }
            try? save()
            throw SortError("\(error.localizedDescription) \(left.joined(separator: ", ")) is already in “\(to.deletingLastPathComponent().path)”. Connect that drive and open this folder again to bring it back.")
        }
    }
    private func place(_ p: Photo, _ i: Int, _ to: URL, from: URL) {
        p.files[i].at = to; p.files[i].volume = Files.volumeID(to)
        owner[from.path] = nil
        if to != p.files[i].home { owner[to.path] = p }
    }

    private func isTaken(_ u: URL) -> Bool { Files.exists(u) || Files.exists(Files.partial(for: u)) }
    private func names(_ n: Int, _ base: [String]) -> [String] {
        n == 1 ? base : base.map { let dot = $0.firstIndex(of: ".") ?? $0.endIndex; return "\($0[..<dot])_\(n)\($0[dot...])" }
    }
    /// Never overwrites. If a name is taken, the whole pair gets the same _2, _3 ending so it still matches.
    private func freeNames(_ base: [String], in dir: URL, from first: Int = 1) -> [URL] {
        var n = first
        while true {
            let out = names(n, base).map(dir.appendingPathComponent)
            // Also keep a raw file away from someone else's settings.
            let sides = out.filter { rawExts.contains($0.pathExtension.lowercased()) }.flatMap { [$0.deletingPathExtension(), $0].map { $0.appendingPathExtension("xmp") } }
            if !(out + sides).contains(where: isTaken) { return out }
            n += 1
        }
    }

    // MARK: sending to a folder

    /// ready: JPGs only. edit: raw files only (with their .xmp). The other half of the pair stays where it was.
    func send(_ kind: Choice, to base: URL, progress: (Int, Int) -> Void = { _, _ in }) throws -> MoveResult {
        precondition(kind != .delete)
        var r = MoveResult()
        let todo = photos.filter { $0.choice == kind && !$0.sent }
        let dir = Files.canonical(base).appendingPathComponent(kind == .ready ? Folder.ready : Folder.edit)
        try Files.makeFolder(dir)
        for (i, p) in todo.enumerated() {
            progress(i, todo.count)
            guard p.canSend(kind) else { r.skipped.append(p.name); continue }
            if kind == .edit { findSidecars(p) }
            let which = p.files.indices.filter { kind == .ready ? p.files[$0].kind == .jpg : p.files[$0].kind != .jpg }
            do {
                let names = freeNames(which.map { p.files[$0].at.lastPathComponent }, in: dir)
                try relocate(p, zip(which, names).map { (i: $0.0, to: $0.1) })
                p.sent = true
                r.photos += 1; r.files += which.count
                record(p)
                if r.photos % 50 == 0 { try save() }   // the journal covers the moves in between
            } catch {
                r.failed.append("\(p.name): \(error.localizedDescription)")
                if !fm.fileExists(atPath: root.path) || !fm.fileExists(atPath: dir.path) {   // a drive was pulled out
                    if i + 1 < todo.count { r.failed.append("\(todo.count - i - 1) more were not tried, because the drive was disconnected.") }
                    break
                }
            }
        }
        try save()
        return r
    }
}
