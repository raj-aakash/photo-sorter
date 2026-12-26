// One test for every bug found in code review, so none of them can come back.
import Foundation

enum ReviewTests {
    static let fm = FileManager.default
    static func check(_ ok: Bool, _ s: String) { SafetyTests.check(ok, s) }
    static func put(_ u: URL, _ s: String) throws {
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try Data(s.utf8).write(to: u)
    }
    static func text(_ u: URL) -> String? { try? String(contentsOf: u, encoding: .utf8) }

    static func run(_ base: URL) throws {
        let base = Files.canonical(base)
        var n = 0
        func fresh() throws -> (URL, URL) { n += 1; let r = base.appendingPathComponent("r\(n)"); try fm.createDirectory(at: r, withIntermediateDirectories: true); return (r, base.appendingPathComponent("s\(n)")) }

        // A folder is emptied in Finder and the next photo gets the same name.
        for reopen in [false, true] {
            let (r, st) = try fresh()
            try put(r.appendingPathComponent("100/A.JPG"), "first"); try put(r.appendingPathComponent("101/A.JPG"), "second one")
            var s = try Session(root: r, stateDir: st)
            try s.set(s.photos[0], .ready); _ = try s.send(.ready, to: r)
            try fm.removeItem(at: r.appendingPathComponent("ready to send/A.JPG"))
            try s.set(s.photos[1], .ready); _ = try s.send(.ready, to: r)
            if reopen { s = try Session(root: r, stateDir: st) }
            if let old = s.photos.first(where: { $0.id.contains("/100/") }) { try? s.set(old, .delete) }
            check(text(r.appendingPathComponent("ready to send/A.JPG")) == "second one", "an old photo never grabs a new photo’s file (\(reopen ? "after" : "without") reopening)")
        }
        do { // photos in the folders that nobody remembers
            let (r, st) = try fresh()
            try put(r.appendingPathComponent("DCIM/1/A.JPG"), "a"); try put(r.appendingPathComponent("DCIM/1/B.JPG"), "b")
            let sub = try Session(root: r.appendingPathComponent("DCIM/1"), stateDir: st); try sub.set(sub.photos[0], .delete)
            let top = try Session(root: r, stateDir: st)
            check(top.photos.count == 2 && top.photos.contains { $0.choice == .delete }, "photos sorted from a folder inside are shown from outside too")
            try put(r.appendingPathComponent("to delete/C.JPG"), "c")
            let t2 = try Session(root: r, stateDir: st)
            check(t2.photos.contains { $0.name == "C" && $0.choice == .delete }, "an unknown photo in “to delete” is shown")
            let j = try fm.contentsOfDirectory(at: st, includingPropertiesForKeys: nil).first { $0.pathExtension == "json" }!.deletingPathExtension().appendingPathExtension("moves")
            try Data("{bad".utf8).write(to: j); _ = try Session(root: r, stateDir: st); _ = try Session(root: r.appendingPathComponent("DCIM/1"), stateDir: st)
            check(try fm.contentsOfDirectory(atPath: st.path).contains { $0.contains("damaged") }, "a damaged move list is kept, not dropped")
        }
        do { // undo when a newer photo took the name
            let (r, st) = try fresh(), d = r.appendingPathComponent("D")
            try put(d.appendingPathComponent("A.JPG"), "old"); try put(d.appendingPathComponent("A.NEF"), "old raw")
            var s = try Session(root: r, stateDir: st); try s.set(s.photos[0], .ready); _ = try s.send(.ready, to: r)
            try put(d.appendingPathComponent("A.JPG"), "new photo"); s = try Session(root: r, stateDir: st)
            try s.set(s.photos.first { $0.choice == .ready }!, nil); s = try Session(root: r, stateDir: st)
            check(s.photos.count == 2 && s.photos.first { $0.name == "A" }!.files.count == 1 && s.photos.first { $0.name == "A_2" }!.files.count == 2, "a raw file never pairs with someone else’s JPG")
        }
        do { // moved back by hand
            let (r, st) = try fresh()
            try put(r.appendingPathComponent("A.JPG"), "a"); try put(r.appendingPathComponent("B.JPG"), "b")
            var s = try Session(root: r, stateDir: st); try s.set(s.photos[0], .ready); _ = try s.send(.ready, to: r); try s.set(s.photos[1], .delete)
            for (f, x) in [("ready to send", "A"), ("to delete", "B")] { try fm.moveItem(at: r.appendingPathComponent("\(f)/\(x).JPG"), to: r.appendingPathComponent("\(x).JPG")) }
            s = try Session(root: r, stateDir: st)
            check(s.photos[0].choice == .ready && !s.photos[0].sent && s.photos[1].choice == nil, "files dragged back in Finder count as not moved")
        }
        do { // folders that cannot be read, locked files
            let (r, st) = try fresh()
            try put(r.appendingPathComponent("A.JPG"), "a"); try put(r.appendingPathComponent("secret/B.JPG"), "b")
            chmod(r.appendingPathComponent("secret").path, 0); defer { chmod(r.appendingPathComponent("secret").path, 0o755) }
            let s = try Session(root: r, stateDir: st); check(s.unreadable == ["secret"], "folders that cannot be read are reported")
            try fm.setAttributes([.immutable: true], ofItemAtPath: r.appendingPathComponent("A.JPG").path)
            var e = ""; do { try s.set(s.photos[0], .delete) } catch { e = error.localizedDescription }
            try fm.setAttributes([.immutable: false], ofItemAtPath: r.appendingPathComponent("A.JPG").path)
            check(e.contains("locked") && s.photos[0].choice == nil, "a locked file stays put and says why")
        }
        do { // a failed delete must not lose the earlier choice
            let (r, st) = try fresh(), f = r.appendingPathComponent("A.JPG"); try put(f, "a")
            var s = try Session(root: r, stateDir: st); try s.set(s.photos[0], .ready)
            try fm.setAttributes([.immutable: true], ofItemAtPath: f.path); try? s.set(s.photos[0], .delete); try fm.setAttributes([.immutable: false], ofItemAtPath: f.path)
            let now = s.photos[0].choice; s = try Session(root: r, stateDir: st)
            check(now == .ready && s.photos[0].choice == .ready, "a failed delete keeps the earlier choice")
        }
        for (name, old) in [("A.xmp", false), ("A.xmp", true), ("A.NEF.xmp", false)] { // edit settings written after the choice was made
            let (r, st) = try fresh(); for e in ["JPG", "NEF"] { try put(r.appendingPathComponent("A.\(e)"), e) }
            if old { try put(r.appendingPathComponent(name), "x") }
            var s = try Session(root: r, stateDir: st); try s.set(s.photos[0], .edit)
            try put(r.appendingPathComponent(name), "new settings"); s = try Session(root: r, stateDir: st); _ = try s.send(.edit, to: r)
            check(text(r.appendingPathComponent("to edit/\(name)")) == "new settings", "edit settings \(old ? "changed" : "made") later move with the raw file (\(name))")
            try? fm.removeItem(at: r.appendingPathComponent("to edit/\(name)")); s = try Session(root: r, stateDir: st)
            try put(r.appendingPathComponent("to edit/\(name)"), "made there"); try s.set(s.photos[0], .ready)
            check(text(r.appendingPathComponent(name)) == "made there", "and come back with it (\(name))")
        }
        do { // the JPG of a pair is edited where it is
            let (r, st) = try fresh(); for e in ["JPG", "NEF"] { try put(r.appendingPathComponent("A.\(e)"), e) }
            var s = try Session(root: r, stateDir: st); try s.set(s.photos[0], .ready); try put(r.appendingPathComponent("A.JPG"), "edited picture"); s = try Session(root: r, stateDir: st)
            check(s.photos.count == 1 && s.photos[0].files.count == 2 && s.photos[0].choice == .ready, "editing a JPG does not split it from its raw file (\(s.photos.count) photos)")
        }
        do { // the same folder in two running copies of the app
            let (r, st) = try fresh(); try put(r.appendingPathComponent("A.JPG"), "a"); _ = try Session(root: r, stateDir: st)
            let p = Process(), o = Pipe(); p.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]); p.arguments = ["worker", r.path, st.path, r.path, "1"]; p.standardOutput = o
            try p.run(); p.waitUntilExit()
            check(String(data: o.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)!.contains("already open"), "a second copy of the app is kept out")
        }

        // copying cards
        let (card, st) = try fresh(), pics = base.appendingPathComponent("pics")
        func imp(_ c: URL, again: Bool = false) throws -> Importer.Outcome { try Importer(card: c, name: "NO NAME", home: pics, stateDir: st, spare: 0).run(recopy: again) }
        let long = String(repeating: "x", count: 244)
        for p in ["DCIM/1/A.JPG", "DCIM/1/A.HIF", "DCIM/1/A.ERF", "DCIM/1/A.odd", "DCIM/1/\(long).JPG", "Trip.bundle/B.JPG", ".hidden/C.JPG", "D/to delete/E.JPG", "x/F.WAV"] { try put(card.appendingPathComponent(p), p) }
        try put(card.appendingPathComponent("DCIM/1/flag.JPG"), "flag"); chflags(card.appendingPathComponent("DCIM/1/flag.JPG").path, UInt32(UF_HIDDEN))
        try put(card.appendingPathComponent("notes.docx"), "n"); try put(card.appendingPathComponent(".Trashes/T.JPG"), "t"); try put(card.appendingPathComponent("MISC/x.ctg"), "t")
        let a = try imp(card)
        check(a.copied == 10 && a.failed.isEmpty && a.skipped == ["notes.docx"], "every kind of photo is copied, also hidden ones, and other files are listed (\(a.copied) \(a.failed) \(a.skipped))")
        let copy = a.folder.appendingPathComponent("DCIM/1/A.JPG")
        try fm.removeItem(at: copy)
        let b = try imp(card); check(b.copied == 0 && b.missing == ["DCIM/1/A.JPG"], "a copy that is gone is reported")
        let c = try imp(card, again: true); check(c.copied == 1 && text(c.folder.appendingPathComponent("DCIM/1/A.JPG")) == "DCIM/1/A.JPG", "and can be copied again")
        for x in try fm.contentsOfDirectory(atPath: a.folder.path) { try fm.removeItem(at: a.folder.appendingPathComponent(x)) }
        try fm.removeItem(at: c.folder)
        check(try imp(card).copied == 10, "an emptied folder means a full new copy")
        let (twin, _) = try fresh(), when = try fm.attributesOfItem(atPath: card.appendingPathComponent("DCIM/1/A.JPG").path)[.modificationDate]!
        try put(twin.appendingPathComponent("DCIM/1/A.JPG"), "dcim/1/a.jpg"); try fm.setAttributes([.modificationDate: when], ofItemAtPath: twin.appendingPathComponent("DCIM/1/A.JPG").path)
        let t = try imp(twin); check(t.copied == 1 && text(t.folder.appendingPathComponent("DCIM/1/A.JPG")) == "dcim/1/a.jpg", "a second card with the same name, size and date is not mistaken for the first")
        let (same, _) = try fresh()   // uncompressed raw files all have one size
        for p in ["DCIM/1/D_11.NEF", "DCIM/1/D_12.NEF", "DCIM/1/E_0001.NEF", "DCIM/2/E_0001.NEF"] { try put(same.appendingPathComponent(p), p.suffix(15).padding(toLength: 20, withPad: p, startingAt: 0)) }
        let u = try imp(same); for p in ["DCIM/1/D_12.NEF", "DCIM/2/E_0001.NEF"] { try fm.removeItem(at: u.folder.appendingPathComponent(p)) }
        let miss = try imp(same).missing; check(miss == ["DCIM/1/D_12.NEF", "DCIM/2/E_0001.NEF"], "a lost copy is noticed even if another file has its size (\(miss))")
    }

    /// Two real (disk image) drives with one name, and a drive pulled out halfway through a pair.
    static func drives(_ base: URL) throws {
        let base = Files.canonical(base), name = "PS\(getpid())", vol = URL(fileURLWithPath: "/Volumes/\(name)")
        func sh(_ a: String...) { let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil"); p.arguments = a; try? p.run(); p.waitUntilExit() }
        func img(_ x: String) -> String { base.appendingPathComponent("\(x).dmg").path }
        func plug(_ x: String) { sh("attach", "-quiet", "-nobrowse", img(x)) }
        func pull() { sh("detach", "-quiet", "-force", vol.path) }
        for x in ["a", "b"] { sh("create", "-quiet", "-size", "20m", "-fs", "exFAT", "-volname", name, img(x)) }
        defer { Files.willMove = nil; pull() }
        let root = base.appendingPathComponent("mac"), st = base.appendingPathComponent("st")
        for e in ["DNG", "NEF", "JPG"] { try put(root.appendingPathComponent("A.\(e)"), "A\(e)") }; try put(root.appendingPathComponent("B.NEF"), "B")
        plug("a")
        var s = try Session(root: root, stateDir: st); for p in s.photos { try s.set(p, .edit) }
        var n = 0; Files.willMove = { _, _ in n += 1; if n == 2 { pull() } }
        let r = try? s.send(.edit, to: vol); Files.willMove = nil
        check(r?.photos == 0 && r!.failed.count == 2, "drive pulled out halfway: nothing counted as moved, both photos mentioned")
        check(s.photos[0].files.count == 3, "the file on the drive is remembered")
        s = try Session(root: root, stateDir: st); check(s.photos[0].files.count == 3, "also after a restart without the drive")
        plug("b"); s = try Session(root: root, stateDir: st); check(s.photos[0].files.count == 3, "also with a different drive of the same name")
        pull(); plug("a"); s = try Session(root: root, stateDir: st)
        check(["DNG", "NEF", "JPG"].allSatisfy { text(root.appendingPathComponent("A.\($0)")) == "A\($0)" } && s.photos[0].files.count == 3, "with the right drive back, everything returns home")
        let left = (try? fm.contentsOfDirectory(atPath: vol.appendingPathComponent(Folder.edit).path)) ?? []; check(left.filter { !$0.hasPrefix("._") }.isEmpty, "and nothing is left behind on it \(left)")
        // cards that share a name do not share choices
        try put(vol.appendingPathComponent("P.JPG"), "p"); s = try Session(root: vol, stateDir: st); try s.set(s.photos[0], .ready)
        pull(); plug("b"); try put(vol.appendingPathComponent("P.JPG"), "q"); check(try Session(root: vol, stateDir: st).photos[0].choice == nil, "two cards with one name keep separate choices")
        pull(); plug("a"); check(try Session(root: vol, stateDir: st).photos[0].choice == .ready, "and the first card still knows its own")
        // a source folder that cannot be changed must not leave copies behind
        chmod(root.path, 0o555); defer { chmod(root.path, 0o755) }
        s = try Session(root: root, stateDir: st); for _ in 1...3 { _ = try? s.send(.edit, to: vol) }
        let dup = (try? fm.contentsOfDirectory(atPath: vol.appendingPathComponent(Folder.edit).path)) ?? []; check(dup.filter { !$0.hasPrefix("._") }.isEmpty, "a failed move leaves no copies behind \(dup)")
    }
}
