// Runs the file handling on throwaway files. Usage: ./test.sh
import Foundation
import Darwin
enum FileTests {
    static func run(_ args: [String]) throws {
        setvbuf(stdout, nil, _IOLBF, 0)
        let fm = FileManager.default
        let base = Files.canonical(URL(fileURLWithPath: args[0]))
        let other = args.count > 1 ? URL(fileURLWithPath: args[1]) : nil
        var bad = 0
        func check(_ ok: Bool, _ s: String) { print(ok ? "ok   " : "FAIL ", s); if !ok { bad += 1 } }
        let card = base.appendingPathComponent("card"), state = base.appendingPathComponent("state")
        func put(_ p: String, _ s: String) throws {
            let u = card.appendingPathComponent(p)
            try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try s.write(to: u, atomically: false, encoding: .utf8)
        }
        func ls(_ d: URL) -> [String] { ((try? fm.contentsOfDirectory(atPath: d.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted() }
        func tree() -> [String] { (fm.enumerator(atPath: card.path)!.allObjects as! [String]).filter { $0.contains(".") && !$0.contains("/._") }.sorted() }
        for i in 1...6 { try put("DCIM/100/DSC_\(i).JPG", "j\(i)"); try put("DCIM/100/DSC_\(i).NEF", "r\(i)") }
        try put("DCIM/101/DSC_1.JPG", "other j1"); try put("DCIM/101/DSC_1.NEF", "other r1")  // same name, other folder
        try put("DCIM/100/DSC_7.JPG", "jpg only"); try put("DCIM/100/DSC_8.NEF", "raw only")
        try put("DCIM/100/DSC_3.xmp", "side"); try put("DCIM/100/._DSC_1.JPG", "junk"); try put("DCIM/100/clip.MOV", "video")
        let before = tree()

        var s = try Session(root: card, stateDir: state)
        func p(_ id: String) -> Photo { s.photos.first { $0.id.hasSuffix(id.lowercased()) }! }
        check(s.photos.count == 9, "9 shots found from pairs, singles and a repeated name")
        try s.set(p("100/DSC_1"), .delete)
        try s.set(p("101/DSC_1"), .delete)
        check(ls(card.appendingPathComponent("to delete")) == ["DSC_1.JPG", "DSC_1.NEF", "DSC_1_2.JPG", "DSC_1_2.NEF"], "delete moves JPG and raw at once, repeated name keeps both")
        check(fm.fileExists(atPath: p("101/DSC_1").display!.path), "a deleted photo can still be shown")
        try s.set(p("100/DSC_1"), nil); try s.set(p("101/DSC_1"), nil)
        check(tree() == before, "undo puts everything back exactly")
        check(try! String(contentsOf: card.appendingPathComponent("DCIM/101/DSC_1.JPG"), encoding: .utf8) == "other j1", "undo returns the right file to the right folder")

        try s.set(p("100/DSC_1"), .delete)
        for i in [2, 7, 8] { try s.set(p("100/DSC_\(i)"), .ready) }
        for i in [3, 4] { try s.set(p("100/DSC_\(i)"), .edit) }
        try s.set(p("101/DSC_1"), .ready)
        s = try Session(root: card, stateDir: state)
        check(s.photos.count == 9 && p("100/DSC_1").choice == .delete && p("100/DSC_2").choice == .ready && p("100/DSC_3").choice == .edit && p("100/DSC_5").choice == nil, "choices survive a restart, deleted photo still listed as deleted")

        // a file with the same name is already in the target folder
        try put("ready to send/DSC_2.JPG", "do not overwrite")
        let r = try s.send(.ready, to: card)
        check(r.photos == 3 && r.skipped == ["DSC_8"] && r.failed.isEmpty, "3 JPGs sent, raw-only photo reported")
        check(ls(card.appendingPathComponent("ready to send")) == ["DSC_1.JPG", "DSC_2.JPG", "DSC_2_2.JPG", "DSC_7.JPG"], "ready folder has JPGs only")
        check(try! String(contentsOf: card.appendingPathComponent("ready to send/DSC_2.JPG"), encoding: .utf8) == "do not overwrite", "existing file not overwritten")
        check(fm.fileExists(atPath: card.appendingPathComponent("DCIM/100/DSC_2.NEF").path), "raw of a ready photo stays put")
        let target = other ?? card
        let e = try s.send(.edit, to: target)
        check(e.photos == 2 && e.failed.isEmpty, "2 raws sent\(other == nil ? "" : " to another drive")")
        check(ls(target.appendingPathComponent("to edit")) == ["DSC_3.NEF", "DSC_3.xmp", "DSC_4.NEF"], "edit folder has raws only (plus the .xmp edit settings)")
        check(!fm.fileExists(atPath: card.appendingPathComponent("DCIM/100/DSC_3.NEF").path) && fm.fileExists(atPath: card.appendingPathComponent("DCIM/100/DSC_3.JPG").path), "raw left the source, JPG stayed")
        s = try Session(root: card, stateDir: state)
        check(s.photos.count == 10 && s.photos.filter { $0.choice == nil }.map(\.name) == ["DSC_5", "DSC_6"] && p("100/DSC_3").sent && !p("100/DSC_8").sent, "after a restart every photo is known, moved ones and one put in by hand included")

        // failure half way: a read-only folder must leave the pair together
        let ro = card.appendingPathComponent("to delete")
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: ro.path)
        let locked = !fm.isWritableFile(atPath: ro.path)   // exFAT has no permissions, so it cannot be locked
        var threw = !locked
        if !locked { print("skip  failed move test: this drive format cannot be locked") }
        else { do { try s.set(p("100/DSC_5"), .delete) } catch { threw = true } }
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ro.path)
        check(threw && p("100/DSC_5").choice == nil && fm.fileExists(atPath: card.appendingPathComponent("DCIM/100/DSC_5.JPG").path) && fm.fileExists(atPath: card.appendingPathComponent("DCIM/100/DSC_5.NEF").path), "failed move leaves the photo untouched")

        // a new shoot reusing a name must be shown
        try put("DCIM/100/DSC_2.JPG", "brand new photo"); try put("DCIM/100/DSC_2.NEF", "brand new raw")
        s = try Session(root: card, stateDir: state)
        check(s.photos.contains { $0.name == "DSC_2" && $0.choice == nil }, "a new photo with an old name is shown as unsorted")
        // second round: change photos that were already moved
        let here = card.appendingPathComponent("DCIM/100")
        func at(_ n: String, _ d: URL) -> Bool { fm.fileExists(atPath: d.appendingPathComponent(n).path) }
        let old3 = p("100/DSC_3")
        try s.set(old3, .edit)
        check(old3.sent, "same choice again changes nothing")
        try s.set(old3, .ready)
        check(at("DSC_3.JPG", here) && at("DSC_3.NEF", here) && at("DSC_3.xmp", here) && !at("DSC_3.NEF", target.appendingPathComponent("to edit")), "edit to good: raw and xmp come back")
        _ = try s.send(.ready, to: card)
        check(at("DSC_3.JPG", card.appendingPathComponent("ready to send")) && at("DSC_3.NEF", here), "edit to good: JPG now in ready")
        try s.set(old3, .delete)
        check(["DSC_3.JPG", "DSC_3.NEF", "DSC_3.xmp"].allSatisfy { at($0, card.appendingPathComponent("to delete")) } && !at("DSC_3.JPG", card.appendingPathComponent("ready to send")), "good to delete: JPG, raw and xmp all move")
        s = try Session(root: card, stateDir: state)
        try s.set(p("100/DSC_3"), .edit); _ = try s.send(.edit, to: card)
        check(at("DSC_3.NEF", card.appendingPathComponent("to edit")) && at("DSC_3.JPG", here) && !at("DSC_3.NEF", card.appendingPathComponent("to delete")), "delete to edit, after a restart: raw in edit, JPG back home")
        try fm.removeItem(at: card.appendingPathComponent("to edit/DSC_3.NEF")); try put("to edit/DSC_3 edited.jpg", "export")
        s = try Session(root: card, stateDir: state)
        check(p("100/DSC_3").sent && p("100/DSC_3").kind == "JPG" && s.photos.count == 11, "raw removed by hand: photo stays listed, edited exports are not picked up")
        for q in s.photos { try s.set(q, nil) }
        check(at("DSC_2.JPG", here) && at("DSC_2_2.JPG", here) && (try! String(contentsOf: here.appendingPathComponent("DSC_2.JPG"), encoding: .utf8)) == "brand new photo", "a returning photo never overwrites a newer one with its name")
        s = try Session(root: card, stateDir: state)
        check(s.photos.allSatisfy { $0.files.allSatisfy { $0.at == $0.home } } && ls(card.appendingPathComponent("to delete")).isEmpty, "everything can go back to where it started")

        // no saved choices, for example after the folder was renamed: they are read from the three folders
        let v1 = base.appendingPathComponent("v1"), vs = base.appendingPathComponent("vstate")
        func pv(_ q: String) throws { let u = v1.appendingPathComponent(q); try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try Data(q.utf8).write(to: u) }
        for q in ["to delete/A.JPG", "to delete/A.NEF", "ready to send/B.JPG", "DCIM/1/B.NEF", "to edit/C.NEF", "DCIM/1/C.JPG", "DCIM/1/E.JPG", "DCIM/1/E.NEF"] { try pv(q) }
        func brief(_ o: Session) -> [String] { o.photos.map { "\($0.name)\($0.choice?.rawValue ?? "-")\($0.files.count)\($0.sent)" } }
        for round in 1...2 {
            let o = try Session(root: v1, stateDir: vs)
            check(brief(o) == ["Adelete2true", "Bready2true", "Cedit2true", "E-2false"], "choices read from the folders (open \(round))")
            if round == 2 {
                try o.set(o.photos[0], nil); try o.set(o.photos[1], .edit); _ = try o.send(.edit, to: v1); try o.set(o.photos[2], .ready)
                check(brief(try Session(root: v1, stateDir: vs)) == ["A-2false", "Bedit2true", "Cready2false", "E-2false"], "and can be changed, also after a restart")
            }
        }

        // copying a card to the Mac
        let c2 = (other ?? base).appendingPathComponent("card2"), home = base.appendingPathComponent("Pictures")
        func put2(_ p: String, _ s: String) throws {
            let u = c2.appendingPathComponent(p); try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(s.utf8).write(to: u)
        }
        func imp() throws -> Importer.Outcome { try Importer(card: c2, name: "CARD", home: home, stateDir: state, spare: 0).run() }
        func rel(_ d: URL) -> [String] { ((fm.enumerator(atPath: d.path)?.allObjects as? [String]) ?? []).filter { $0.contains(".") && !$0.contains("._") }.sorted() }
        for i in 1...3 { try put2("DCIM/100/A\(i).JPG", "j\(i)"); try put2("DCIM/100/A\(i).NEF", "r\(i)") }
        try put2("DCIM/101/A1.JPG", "other"); try put2("DCIM/100/clip.MOV", String(repeating: "v", count: 9_000_000)); try put2("to delete/X.JPG", "x")
        let card2 = rel(c2)
        let i1 = try imp()
        check(i1.copied == 8 && i1.failed.isEmpty && rel(i1.folder) == card2.filter { !$0.hasPrefix("to delete") }, "card copied with its folders and video, deleted photos left out")
        check(rel(c2) == card2, "card itself unchanged")
        check(rel(i1.folder).allSatisfy { fm.contentsEqual(atPath: i1.folder.appendingPathComponent($0).path, andPath: c2.appendingPathComponent($0).path) }, "every copy identical")
        let da = try fm.attributesOfItem(atPath: c2.appendingPathComponent("DCIM/100/A1.JPG").path)[.modificationDate] as! Date
        let db = try fm.attributesOfItem(atPath: i1.folder.appendingPathComponent("DCIM/100/A1.JPG").path)[.modificationDate] as! Date
        check(abs(da.timeIntervalSince(db)) < 1, "photo dates kept")
        let ms = try Session(root: i1.folder, stateDir: state)
        try ms.set(ms.photos[0], .delete); try ms.set(ms.photos[1], .ready); _ = try ms.send(.ready, to: i1.folder)
        let i2 = try imp()
        check(i2.copied == 0 && i2.folder.path == i1.folder.path, "same card again: nothing copied twice, sorting carries on")
        try put2("DCIM/100/A4.JPG", "new")
        let i3 = try imp()
        check(i3.copied == 1 && i3.folder.path != i1.folder.path && rel(i3.folder) == ["DCIM/100/A4.JPG"], "new photos on the card go to a new folder")
        // interrupted copy: mark the last batch unfinished with a file missing
        let lu = state.appendingPathComponent("imports.json")
        var lg = try JSONDecoder().decode(ImportLog.self, from: Data(contentsOf: lu))
        lg.batches[0].complete = false; let gone = "DCIM/100/A3.NEF"; lg.batches[0].files[gone] = nil
        try JSONEncoder().encode(lg).write(to: lu); try fm.removeItem(at: i1.folder.appendingPathComponent("DCIM/100/A3.NEF"))
        try "half".write(to: Files.partial(for: i1.folder.appendingPathComponent("DCIM/100/A3.NEF")), atomically: false, encoding: .utf8)
        let i4 = try imp()
        check(i4.copied == 1 && i4.folder.path == i1.folder.path && !rel(i1.folder).contains { $0.hasSuffix("partial") }, "interrupted copy carries on in the same folder")
        try fm.removeItem(at: i1.folder); try fm.removeItem(at: i3.folder)
        check(try imp().copied == 9, "if the Mac copy is gone, the card is copied again")

        print(bad == 0 ? "ALL PASSED" : "\(bad) FAILED"); exit(bad == 0 ? 0 : 1)
    }
}
