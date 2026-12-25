// Tries to lose or damage a photo: random use, sudden kills, and drives made to cause harm.
import Darwin
import Foundation

struct Random: RandomNumberGenerator {   // repeatable, so a failure can be run again with its seed
    var s: UInt64
    init(_ seed: UInt64) { s = seed &* 0x9E3779B97F4A7C15 | 1 }
    mutating func next() -> UInt64 { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s }
}

enum SafetyTests {
    static let fm = FileManager.default
    static var bad = 0
    static func check(_ ok: Bool, _ s: String) { print(ok ? "ok   " : "FAIL ", s); if !ok { bad += 1 } }

    /// Every file is unique, so its content says which photo and which half it is.
    static func fill(_ root: URL, _ r: inout Random, _ n: Int) throws {
        for i in 0..<n {
            let dir = root.appendingPathComponent(["DCIM/100", "DCIM/101", "été/ñandú 写真"].randomElement(using: &r)!)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let name = ["DSC_\(i % 17)", "IMG \(i % 11).v1", "é\(i % 7)"].randomElement(using: &r)!
            for ext in [["JPG", "NEF"], ["jpg"], ["CR3"], ["HEIC", "DNG", "xmp"], ["JPG", "ARW", "ARW.xmp"]].randomElement(using: &r)! {
                let u = dir.appendingPathComponent("\(name).\(ext)")
                if !fm.fileExists(atPath: u.path) { try Data("\(i)|\(name)|\(ext)|\(UUID())".utf8).write(to: u) }
            }
        }
    }
    static func contents(_ roots: [URL]) -> [String: String] {   // content -> path
        var out: [String: String] = [:]
        for r in roots {
            for case let u as URL in fm.enumerator(at: r, includingPropertiesForKeys: nil)! where Files.isRegularFile(u) && !u.lastPathComponent.hasPrefix(".") {
                let c = (try? String(contentsOf: u, encoding: .utf8)) ?? "?"
                if out[c] != nil { out["DUPLICATE " + c] = u.path }
                out[c] = u.path
            }
        }
        return out
    }
    /// What the app believes must match the disk.
    static func problems(_ s: Session) -> [String] {
        var e: [String] = []
        for p in s.photos {
            for f in p.files where !Files.isRegularFile(f.at) { e.append("\(p.name): \(f.at.path) is missing") }
            for f in p.files {
                let folder = f.at.deletingLastPathComponent().lastPathComponent
                let want: String? = !p.sent ? nil : p.choice == .delete ? Folder.delete : p.choice == .ready ? (f.kind == .jpg ? Folder.ready : nil) : p.choice == .edit ? (f.kind == .jpg ? nil : Folder.edit) : nil
                if want == nil ? Folder.all.contains(folder) : folder != want { e.append("\(p.name) \(p.choice?.rawValue ?? "-") sent \(p.sent): \(f.at.path)") }
            }
            if Set(p.files.map(\.at)).count != p.files.count { e.append("\(p.name) lists a file twice") }
        }
        return e
    }

    static func random(_ base: URL, _ other: URL?, seeds: Range<UInt64>) throws {
        var moves = 0, restarts = 0
        for seed in seeds {
            var r = Random(seed)
            let root = base.appendingPathComponent("r\(seed)"), state = base.appendingPathComponent("s\(seed)")
            let away = (other ?? base).appendingPathComponent("away\(seed)")
            for d in [root, state, away] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
            try fill(root, &r, 30)
            let before = Set(contents([root]).keys)
            var s = try Session(root: root, stateDir: state)
            var want: [String: Choice?] = [:]
            for _ in 0..<250 {
                switch Int.random(in: 0..<100, using: &r) {
                case 0..<86:
                    let p = s.photos.randomElement(using: &r)!, c = ([nil] + Choice.allCases.map { $0 }).randomElement(using: &r)!
                    try s.set(p, c); want[p.id] = c; moves += 1
                case 86..<95:
                    let res = try s.send(Bool.random(using: &r) ? .ready : .edit, to: Bool.random(using: &r) ? root : away)
                    if !res.failed.isEmpty { check(false, "seed \(seed): \(res.failed)") }
                default:
                    s = try Session(root: root, stateDir: state); restarts += 1
                }
            }
            s = try Session(root: root, stateDir: state)
            let e = problems(s), after = Set(contents([root, away]).keys)
            if !e.isEmpty { check(false, "seed \(seed): \(e.prefix(3))") }
            if after != before { check(false, "seed \(seed): \(before.subtracting(after).count) files lost, \(after.subtracting(before).count) unexpected") }
            for p in s.photos where want[p.id] != nil && want[p.id]! != p.choice { check(false, "seed \(seed): \(p.name) forgot its choice") }
            for d in [root, state, away] { try? fm.removeItem(at: d) }
        }
        check(bad == 0, "random use: \(seeds.count) shoots, \(moves) choices, \(restarts) restarts, no file lost, changed or misplaced")
    }

    /// Runs in its own process and is killed at a random moment.
    static func worker(_ root: URL, _ state: URL, _ away: URL, _ seed: UInt64) throws {
        var r = Random(seed)
        let s = try Session(root: root, stateDir: state)
        print("go")
        while true {
            for _ in 0..<12 { try s.set(s.photos.randomElement(using: &r)!, ([nil] + Choice.allCases.map { $0 }).randomElement(using: &r)!) }
            _ = try s.send(Bool.random(using: &r) ? .ready : .edit, to: Bool.random(using: &r) ? root : away)
        }
    }
    static func kills(_ base: URL, _ other: URL?, rounds: Int) throws {
        let root = base.appendingPathComponent("k"), state = base.appendingPathComponent("ks"), away = (other ?? base).appendingPathComponent("kaway")
        for d in [root, state, away] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
        var r = Random(99)
        try fill(root, &r, 40)
        let before = Set(contents([root]).keys)
        var interrupted = 0
        for n in 0..<rounds {
            Session.releaseLocks()
            let p = Process(), out = Pipe()
            p.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            p.arguments = ["worker", root.path, state.path, away.path, "\(n + 1)"]
            p.standardOutput = out
            try p.run()
            if out.fileHandleForReading.readData(ofLength: 3) != Data("go\n".utf8) { check(false, "kill \(n): the worker did not start"); return }
            usleep(UInt32.random(in: 200...40_000, using: &r))
            kill(p.processIdentifier, SIGKILL); p.waitUntilExit()
            if try fm.contentsOfDirectory(atPath: state.path).contains(where: { $0.hasSuffix(".moves") }) { interrupted += 1 }
            let s = try Session(root: root, stateDir: state)
            let e = problems(s), now = contents([root, away]), after = Set(now.keys)
            if !e.isEmpty { check(false, "kill \(n): \(e.prefix(3))"); return }
            if after != before { check(false, "kill \(n): lost \(before.subtracting(after).count), extra \(after.subtracting(before).prefix(3).map { $0 + " " + now[$0]! })"); return }
            let known = Set(s.photos.flatMap { $0.files.map { Files.canonical($0.at).path } })
            let forgotten = now.values.filter { !known.contains(Files.canonical(URL(fileURLWithPath: $0)).path) }
            if !forgotten.isEmpty { check(false, "kill \(n): app forgot \(forgotten.prefix(3))"); return }
        }
        check(interrupted * 10 >= rounds, "killed \(rounds) times (\(interrupted) in the middle of a move): nothing lost, nothing forgotten")
    }

    static func hostile(_ base: URL) throws {
        let root = base.appendingPathComponent("evil"), state = base.appendingPathComponent("es"), secret = base.appendingPathComponent("secret")
        let d = root.appendingPathComponent("DCIM")
        for x in [d, secret, state] { try fm.createDirectory(at: x, withIntermediateDirectories: true) }
        try Data("private".utf8).write(to: secret.appendingPathComponent("key.jpg"))
        try Data("a".utf8).write(to: d.appendingPathComponent("A.JPG")); try Data("b".utf8).write(to: d.appendingPathComponent("A.NEF"))
        try fm.createSymbolicLink(at: d.appendingPathComponent("link.jpg"), withDestinationURL: secret.appendingPathComponent("key.jpg"))
        try fm.createSymbolicLink(at: d.appendingPathComponent("folder"), withDestinationURL: secret)
        try fm.createSymbolicLink(at: root.appendingPathComponent(Folder.delete), withDestinationURL: secret)
        mkfifo(d.appendingPathComponent("pipe.jpg").path, 0o644)      // reading this would hang forever
        try fm.createDirectory(at: d.appendingPathComponent("dir.jpg"), withIntermediateDirectories: true)
        let s = try Session(root: root, stateDir: state)
        check(s.photos.map(\.name) == ["A"], "links, pipes and folders that pretend to be photos are ignored")
        var threw = false
        do { try s.set(s.photos[0], .delete) } catch { threw = true }
        try check(threw && fm.fileExists(atPath: d.appendingPathComponent("A.JPG").path) && fm.contentsOfDirectory(atPath: secret.path) == ["key.jpg"], "a “to delete” that links elsewhere is refused")
        let pics = base.appendingPathComponent("pics")
        for name in ["../../escape", "..", "", ".hidden", "a/b:c\n", String(repeating: "x", count: 400)] {
            try? fm.removeItem(at: state); try? fm.removeItem(at: pics)
            let o = try Importer(card: root, name: name, home: pics, stateDir: state).run()
            let inside = o.folder.deletingLastPathComponent().standardizedFileURL.path == pics.standardizedFileURL.path && !o.folder.lastPathComponent.hasPrefix(".")
            if !inside || o.copied != 2 { check(false, "drive name \(name.prefix(20)) gave \(o.folder.path)") }
        }
        check(bad == 0, "odd drive names stay inside the Pictures folder, links are not copied")
        for p in ["/", NSHomeDirectory(), NSHomeDirectory() + "/Library/Mail", "/System", "/Applications/Utilities", "/tmp/x.photoslibrary/originals"] where Files.reasonNotToSort(URL(fileURLWithPath: p)) == nil { check(false, "\(p) should be refused") }
        check(Files.reasonNotToSort(URL(fileURLWithPath: NSHomeDirectory() + "/Pictures/Trip")) == nil && Files.reasonNotToSort(URL(fileURLWithPath: "/Volumes/CARD")) == nil, "system folders, home and Photos libraries refused, normal folders allowed")

        // damaged saved data must never lead to a move
        for junk in ["", "{", "[]", "{\"version\":9,\"records\":{}}", "{\"records\":{\"x\":{\"name\":\"A\",\"choice\":\"explode\",\"sent\":true,\"files\":[]}}}"] {
            let st = base.appendingPathComponent("junk"); try? fm.removeItem(at: st)
            let t = base.appendingPathComponent("jr"); try? fm.removeItem(at: t); try fm.createDirectory(at: t, withIntermediateDirectories: true)
            try Data("1".utf8).write(to: t.appendingPathComponent("Q.JPG"))
            let q = try Session(root: t, stateDir: st); try q.set(q.photos[0], .ready)
            let f = try fm.contentsOfDirectory(at: st, includingPropertiesForKeys: nil).first { $0.pathExtension == "json" }!
            try Data(junk.utf8).write(to: f)
            var refused = false
            do { _ = try Session(root: t, stateDir: st) } catch { refused = true }
            if try !refused || !fm.fileExists(atPath: t.appendingPathComponent("Q.JPG").path) || String(contentsOf: f, encoding: .utf8) != junk { check(false, "damaged choices file accepted: \(junk)") }
        }
        check(bad == 0, "damaged or newer choices files are refused and left as they are")
    }

    static func speed(_ base: URL) throws {
        let root = base.appendingPathComponent("big"), state = base.appendingPathComponent("bs"), d = root.appendingPathComponent("DCIM")
        try fm.createDirectory(at: d, withIntermediateDirectories: true)
        for i in 0..<5000 { for e in ["JPG", "NEF"] { fm.createFile(atPath: d.path + "/DSC_\(i).\(e)", contents: Data("\(i)\(e)".utf8)) } }
        var t = Date(); func lap() -> Double { defer { t = Date() }; return Date().timeIntervalSince(t) }
        let s = try Session(root: root, stateDir: state); let scan = lap()
        for p in s.photos.prefix(4990) { p.choice = .ready }     // straight to a nearly finished shoot
        _ = try s.send(.ready, to: root); let send = lap()
        for p in s.photos.suffix(10) { try s.set(p, .delete) }; let each = lap() / 10
        _ = try Session(root: root, stateDir: state); let again = lap()
        print(String(format: "      5000 pairs: open %.1f s, reopen %.1f s, move 4990 %.1f s, one choice %.0f ms", scan, again, send, each * 1000))
        check(scan < 10 && again < 10 && each < 0.25, "still quick with 5000 photos")
    }
}
