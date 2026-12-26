// Copies a card to the Mac. Only ever reads from the card.
import CryptoKit
import Foundation

struct ImportLog: Codable {
    /// files: card path of every file that was copied and checked, with a key made from its size and content.
    struct Batch: Codable { var folder: String; var files: [String: String]; var complete: Bool }
    var batches: [Batch] = []
}

final class Importer {
    let card: URL
    private let name: String, home: URL, logURL: URL
    private let spare: Int64     // space to leave free on the Mac
    private let fm = FileManager.default

    /// home: where the dated folders go. Default is Pictures/Photo Sorter.
    init(card: URL, name: String, home: URL? = nil, stateDir: URL? = nil, spare: Int64 = 2_000_000_000) throws {
        self.spare = spare
        self.card = Files.canonical(card)
        // A drive can have any name. Keep it from becoming a path or a hidden folder.
        let clean = name.components(separatedBy: CharacterSet(charactersIn: "/:").union(.controlCharacters)).joined(separator: "-")
        let trimmed = clean.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        self.name = String((trimmed.isEmpty ? "Card" : trimmed).prefix(80))
        self.home = home ?? Files.importFolder()
        let dir = stateDir ?? Files.supportFolder()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        logURL = dir.appendingPathComponent("imports.json")
    }

    struct Outcome {
        var folder: URL
        var copied = 0
        var failed: [String] = []
        var skipped: [String] = []   // files on the card that are not photos, videos or sound
        var missing: [String] = []   // copied earlier, but no longer in the folder on the Mac
    }

    private static let junkFolders: Set<String> = [".trashes", ".spotlight-v100", ".fseventsd", ".temporaryitems", ".documentrevisions-v100", "system volume information", "$recycle.bin"]
    /// Small files cameras keep for themselves.
    private static let cameraFiles: Set<String> = ["ctg", "dat", "bin", "xml", "ind", "inf", "bdm", "bdmv", "mpl", "cpi", "thm", "dsc", "db", "sys", "tmp", "idx", "bim", "smi", "ppn", "url", "cde", ""]
    private struct Item { let url: URL, rel: String, key: String, size: Int64 }

    /// Size plus a few pieces of the content. Two cameras can produce the same name, size and date, never the same picture.
    static func key(_ u: URL, _ size: Int64) throws -> String {
        let h = try FileHandle(forReadingFrom: u); defer { try? h.close() }
        var s = SHA256()
        for at in Set([0, max(0, size / 2 - 32_768), max(0, size - 65_536)]).sorted() {
            try h.seek(toOffset: UInt64(at)); s.update(data: try h.read(upToCount: 65_536) ?? Data())
        }
        return "\(size)-" + s.finalize().prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// Everything on the card that belongs to a shoot. Anything left out is listed in `skipped`.
    private func list(_ out: inout Outcome, _ isCancelled: () -> Bool) throws -> [Item] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .fileSizeKey]
        _ = try fm.contentsOfDirectory(at: card, includingPropertiesForKeys: nil)
        var bad: [String] = [], items: [Item] = []
        guard let walk = fm.enumerator(at: card, includingPropertiesForKeys: Array(keys),
                                       errorHandler: { u, _ in bad.append(u.lastPathComponent); return true }) else { throw SortError("Could not read the card.") }
        for case let u as URL in walk {
            if isCancelled() { throw CancellationError() }
            let last = u.lastPathComponent, rel = String(u.path.dropFirst(card.path.count + 1))
            guard let v = try? u.resourceValues(forKeys: keys) else { bad.append(rel); continue }
            if v.isDirectory == true {
                if Self.junkFolders.contains(last.lowercased()) { walk.skipDescendants() }
                else if rel.lowercased() == Folder.delete { walk.skipDescendants(); out.skipped.append("the “\(rel)” folder") }
                continue
            }
            guard v.isRegularFile == true, !last.hasPrefix("._"), last != ".DS_Store" else { continue }
            let ext = u.pathExtension.lowercased(), size = Int64(v.fileSize ?? 0)
            // Inside the camera's own folder everything is copied, known or not.
            guard jpgExts.contains(ext) || rawExts.contains(ext) || videoExts.contains(ext) || ext == "xmp" || rel.lowercased().hasPrefix("dcim/") else {
                if !Self.cameraFiles.contains(ext) { out.skipped.append(rel) }
                continue
            }
            do { items.append(Item(url: u, rel: rel, key: try Self.key(u, size), size: size)) } catch { bad.append(rel) }
        }
        out.failed += bad.map { "\($0): could not be read" }
        return items.sorted { $0.rel < $1.rel }
    }

    /// recopy: also copy files that were copied before and have since been moved or deleted on the Mac.
    func run(recopy: Bool = false, isCancelled: () -> Bool = { false }, progress: (Int, Int, Int64, Int64) -> Void = { _, _, _, _ in }) throws -> Outcome {
        var out = Outcome(folder: home)
        let items = try list(&out, isCancelled)
        if items.isEmpty { throw SortError(out.failed.isEmpty ? "No photos found on this card." : "This card could not be read. Do not erase it.\n\n" + out.failed.prefix(5).joined(separator: "\n")) }

        var log = (try? JSONDecoder().decode(ImportLog.self, from: Data(contentsOf: logURL))) ?? ImportLog()
        // Only count a file as copied if it is still on the Mac.
        var have = Set<String>(), gone: [String: String] = [:]
        for (i, b) in log.batches.enumerated() where items.contains(where: { b.files[$0.rel] == $0.key }) {
            let there = Self.contents(URL(fileURLWithPath: b.folder))
            var left = b.files
            for rel in Self.lost(b.files, there) { gone[rel + b.files[rel]!] = rel; left[rel] = nil }
            for (rel, key) in left { have.insert(rel + key) }
            if left.isEmpty { log.batches[i].files = [:] }
        }
        let used = log.batches.indices.filter { i in items.contains { log.batches[i].files[$0.rel] == $0.key } }
        // With nothing left of an earlier copy, start over without asking.
        if !used.isEmpty, !recopy { out.missing = items.filter { !have.contains($0.rel + $0.key) && gone[$0.rel + $0.key] != nil }.map(\.rel) }
        let wait = Set(out.missing)
        let todo = items.filter { !have.contains($0.rel + $0.key) && !wait.contains($0.rel) }
        if todo.isEmpty, let i = used.last { out.folder = URL(fileURLWithPath: log.batches[i].folder); return out }

        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        let total = todo.reduce(Int64(0)) { $0 + $1.size }
        let space = try home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        let free = max(space.volumeAvailableCapacityForImportantUsage ?? 0, Int64(space.volumeAvailableCapacity ?? 0))
        if free < total + spare {
            throw SortError("Not enough space on the Mac. This card needs \((total + spare) / 1_000_000_000 + 1) GB and \(free / 1_000_000_000) GB is free.")
        }
        let index: Int
        if let i = used.last(where: { !log.batches[$0].complete }) { index = i }   // carry on an interrupted copy
        else {
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH.mm"
            let first = home.appendingPathComponent("\(name) \(f.string(from: Date()))")
            var folder = first, n = 2
            while Files.exists(folder) { folder = URL(fileURLWithPath: first.path + " (\(n))"); n += 1 }
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            log.batches.append(.init(folder: folder.path, files: [:], complete: false)); index = log.batches.count - 1
        }
        out.folder = URL(fileURLWithPath: log.batches[index].folder)
        func save() throws { try JSONEncoder().encode(log).write(to: logURL, options: .atomic) }
        try save()

        var bytes: Int64 = 0
        for (n, it) in todo.enumerated() {
            if isCancelled() { try save(); throw CancellationError() }
            progress(n, todo.count, bytes, total)
            do {
                try autoreleasepool { try copy(it, out.folder.appendingPathComponent(it.rel)) }
                log.batches[index].files[it.rel] = it.key; out.copied += 1
                if n == 0 || n % 25 == 24 { try save() }   // the first one marks the folder as belonging to this card
            } catch {
                out.failed.append("\(it.rel): \(error.localizedDescription)")
                if !fm.fileExists(atPath: card.path) { try? save(); throw SortError("The card was removed. Plug it back in and choose it again to carry on copying.") }
            }
            bytes += it.size
        }
        log.batches[index].complete = out.failed.isEmpty
        try save()
        Files.flush(logURL)
        return out
    }

    private static func mark(_ rel: String, _ key: String) -> String {
        // Sorting can add _2 to a name, so only the start of the name and the size count.
        let base = (rel as NSString).lastPathComponent.lowercased(), size = key.split(separator: "-")[0]
        return "\(stem(base))|\((base as NSString).pathExtension)|\(size)"
    }
    private static func stem(_ base: String) -> String {
        let s = String(base.prefix { $0 != "." })
        guard let u = s.lastIndex(of: "_"), s.distance(from: u, to: s.endIndex) <= 3, Int(s[s.index(after: u)...]) != nil else { return s }
        return String(s[..<u])
    }
    /// Every file in the folder, by path inside it, with its size.
    private static func contents(_ folder: URL) -> [String: Int] {
        var out: [String: Int] = [:]
        let root = Files.canonical(folder)
        guard let w = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) else { return out }
        for case let u as URL in w { if let n = (try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize { out[String(u.path.dropFirst(root.path.count + 1))] = n } }
        return out
    }
    /// Copied files that are gone. A file still in its place counts first, then a sorted one. Each file on the Mac counts once,
    /// because uncompressed raw files all have the same size.
    private static func lost(_ files: [String: String], _ there: [String: Int]) -> [String] {
        var there = there, away: [String] = []
        for (rel, key) in files {
            if let n = there[rel], key.hasPrefix("\(n)-") { there[rel] = nil } else if !rel.lowercased().hasSuffix(".xmp") { away.append(rel) }
        }
        var spare: [String: Int] = [:]
        for (rel, n) in there { spare[mark(rel, "\(n)-"), default: 0] += 1 }
        return away.sorted().filter { rel in
            let m = mark(rel, files[rel]!), n = spare[m] ?? 0
            spare[m] = n - 1
            return n <= 0
        }
    }

    /// Never replaces a file: if the card has a changed version of a file copied before, it gets a _2 name.
    private func copy(_ it: Item, _ b: URL) throws {
        try fm.createDirectory(at: b.deletingLastPathComponent(), withIntermediateDirectories: true)
        var to = b, n = 2
        while Files.exists(to) {       // left by an interrupted copy, already checked before it got this name
            if try Files.hash(it.url) == Files.hash(to) { return }
            let base = b.lastPathComponent, dot = base.firstIndex(of: ".") ?? base.endIndex
            to = b.deletingLastPathComponent().appendingPathComponent("\(base[..<dot])_\(n)\(base[dot...])"); n += 1
        }
        try Files.copy(it.url, to, expect: it.size)
    }
}
