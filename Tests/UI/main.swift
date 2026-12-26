// Drives the window's model with real key and trackpad events on made-up photos.
import AppKit

let app = NSApplication.shared
var bad = 0
func check(_ ok: Bool, _ s: String) { print(ok ? "ok   " : "FAIL ", s); if !ok { bad += 1 } }
func wait(_ t: Double = 10, _ done: () -> Bool) { let end = Date() + t; while !done(), Date() < end { RunLoop.main.run(until: Date() + 0.01) } }
func shot(_ u: URL, _ i: Int) throws {
    let c = CGContext(data: nil, width: 600, height: 400, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: 5)!
    c.setFillColor(NSColor(hue: CGFloat(i % 7) / 7, saturation: 0.7, brightness: 0.8, alpha: 1).cgColor); c.fill(CGRect(x: 0, y: 0, width: 600, height: 400))
    c.setFillColor(.white); c.fillEllipse(in: CGRect(x: i * 40, y: 100, width: 150, height: 150))
    try NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .jpeg, properties: [:])!.write(to: u)
}
let base = URL(fileURLWithPath: CommandLine.arguments[1]), fm = FileManager.default
let card = base.appendingPathComponent("card"), d = card.appendingPathComponent("DCIM")
try fm.createDirectory(at: d, withIntermediateDirectories: true)
for i in 0..<12 {
    try shot(d.appendingPathComponent(String(format: "IMG_%02d.JPG", i)), i)
    try Data("raw \(i)".utf8).write(to: d.appendingPathComponent(String(format: "IMG_%02d.NEF", i)))
}
try Data("not a picture".utf8).write(to: d.appendingPathComponent("IMG_12.JPG"))
try Data().write(to: d.appendingPathComponent("IMG_13.JPG"))
let m = Model(stateDir: base.appendingPathComponent("state"), importDir: base.appendingPathComponent("pics"))
let ready = { wait { m.visible } }

func key(_ s: String, _ code: UInt16 = 200, again: Bool = false, mods: NSEvent.ModifierFlags = []) -> Bool {
    m.key(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: 0, context: nil, characters: s, charactersIgnoringModifiers: s, isARepeat: again, keyCode: code)!)
}
func swipe(_ x: Double, _ y: Double, momentum: Bool = false) {
    func send(_ x: Double, _ y: Double, _ phase: Int64) {
        let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: 0, wheel3: 0)!
        e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        e.setIntegerValueField(momentum ? .scrollWheelEventMomentumPhase : .scrollWheelEventScrollPhase, value: phase)
        for (f, v) in [(CGEventField.scrollWheelEventPointDeltaAxis1, y), (.scrollWheelEventPointDeltaAxis2, x)] { e.setDoubleValueField(f, value: v) }
        let n = NSEvent(cgEvent: e)!
        _ = m.scroll(n)
    }
    // Follow the fingers whichever way this event reports its direction.
    let probe = NSEvent(cgEvent: CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: 0, wheel3: 0)!)!
    let s: Double = probe.isDirectionInvertedFromDevice ? 1 : -1
    send(0, 0, 1); for _ in 0..<10 { send(x / 10 * s, y / 10 * s, momentum ? 2 : 2) }; send(0, 0, momentum ? 3 : 4)
}

m.copyThenOpen(.init(url: card, name: "TEST")); wait { m.screen == .sort || m.problem != nil }
check(m.screen == .sort && m.deck.count == 14 && m.recent.count == 1, "card copied and opened, \(m.deck.count) photos")
check(fm.contents(atPath: d.appendingPathComponent("IMG_00.JPG").path) != nil && m.session!.root.path.contains("/pics/"), "sorting happens on the Mac copy")
_ = key("d"); check(m.index == 0 && m.deck[0].choice == nil || m.visible, "a key before the photo shows does nothing")
ready()
let i0 = m.index
_ = key("d"); check(m.index == i0 + 1 && m.deck[i0].choice == .delete, "D deletes and moves on"); ready()
_ = key("d", again: true); check(m.index == i0 + 1, "holding D down does not delete more")
check(!key("d", mods: .command) && !key("e", mods: .control) && m.index == i0 + 1, "command and control keys are left alone")
_ = key("g"); ready(); _ = key("e"); ready(); check(m.deck[i0 + 1].choice == .ready && m.deck[i0 + 2].choice == .edit, "G and E")
swipe(-200, 5); ready(); swipe(200, 5); ready(); swipe(5, -200); ready()
check(m.deck[i0 + 3].choice == .delete && m.deck[i0 + 4].choice == .ready && m.deck[i0 + 5].choice == .edit, "swipe left, right and up")
swipe(5, 200); check(m.index == i0 + 5 && m.deck[i0 + 5].choice == nil, "swipe down undoes"); ready()
swipe(-40, 0); check(m.deck[i0 + 5].choice == nil && m.drag == .zero, "a small swipe does nothing")
swipe(-300, 0, momentum: true); check(m.deck[i0 + 5].choice == nil, "leftover momentum does nothing")
m.overStrip = true; swipe(-300, 0); check(m.deck[i0 + 5].choice == nil, "scrolling the strip does not sort"); m.overStrip = false
m.showHelp = true; check(!key("d") && m.deck[i0 + 5].choice == nil, "keys do nothing behind the help sheet"); m.choose(.delete); check(m.deck[i0 + 5].choice == nil, "nor do menu commands"); m.showHelp = false
_ = key("", 123); check(m.index == i0 + 4, "left arrow"); _ = key("", 124); check(m.index == i0 + 5, "right arrow"); ready()
m.canvas = CGSize(width: 100, height: 100)
_ = key("z"); wait { m.zoom != nil }; check(m.zoom != nil, "Z zooms")
swipe(5000, 0); check(abs(m.pan.width) > 0 && abs(m.pan.width) < 600, "a zoomed photo cannot be pushed out of the window"); check(key("", 53) && m.zoom == nil, "Esc leaves zoom")
let t = Date(), at = m.index; _ = key(" ", 49); wait(5) { m.index > at }; let dt = Date().timeIntervalSince(t); _ = key(" ", 49)
check(dt > 2.5 && dt < 3.8 && !m.auto, String(format: "Space moves on after %.1f s", dt))
m.go(12); ready(); check(m.loader.isFailed(m.deck[12]), "a damaged photo says so")
_ = key("d"); ready(); check(m.deck[12].choice == .delete && m.loader.isFailed(m.deck[13]), "and can still be sorted; an empty file too")
while m.canUndo { m.undo(); ready() }
check(m.photos.allSatisfy { $0.choice == nil && $0.files.allSatisfy { $0.at == $0.home } }, "undo all the way puts every file back")
for i in 0..<14 { m.go(i); ready(); m.choose(i < 6 ? .ready : i < 10 ? .edit : .delete) }
check(m.screen == .summary && m.count(.ready) == 6, "after the last photo the summary shows")
m.send(.ready); wait { m.work == nil }; m.send(.edit); wait { m.work == nil }
let root = m.session!.root
func list(_ f: String) -> [String] { ((try? fm.contentsOfDirectory(atPath: root.appendingPathComponent(f).path)) ?? []).map { ($0 as NSString).pathExtension } }
check(list(Folder.ready) == Array(repeating: "JPG", count: 6) && list(Folder.edit) == Array(repeating: "NEF", count: 4) && list(Folder.delete).count == 6, "JPGs in ready, raws in edit, pairs in delete")
m.again(.ready); check(m.deck.count == 6, "a second round of the good ones"); ready(); _ = key("d"); check(m.count(.ready) == 5 && list(Folder.delete).count == 8, "changing one moves its files")
m.open(URL(fileURLWithPath: "/")); check(m.problem != nil, "the system drive is refused"); m.problem = nil
m.home(); m.open(root); wait { m.screen == .summary }; check(m.count(.delete) == 5 && m.count(nil) == 0, "choices are back after reopening")
// found in code review
let one = base.appendingPathComponent("one"), two = base.appendingPathComponent("two")
for (f, n) in [(one, 1), (two, 400)] { try fm.createDirectory(at: f, withIntermediateDirectories: true); for i in 0..<n { try fm.copyItem(at: d.appendingPathComponent("IMG_01.JPG"), to: f.appendingPathComponent("P\(i).JPG")) } }
m.home(); m.open(one); m.open(two); wait { m.screen == .sort }; wait(1) { false }
check(m.session?.root.lastPathComponent == "two", "opening a second folder while the first loads shows the second")
ready(); m.choose(.ready); ready(); m.choose(.delete); ready()
try? fm.removeItem(at: m.session!.root.appendingPathComponent("to delete")); m.undo(); m.problem = nil; m.undo(); m.problem = nil
check(m.count(.ready) == 0, "a photo erased in Finder does not block earlier undos"); ready()
let sim = Similar(), lost = Photo(id: "lost", name: "lost", files: [.init(home: base.appendingPathComponent("lost.jpg"), at: base.appendingPathComponent("lost.jpg"), print: "")])
var asked = 0; sim.changed = { asked += 1; _ = sim.thumb(lost) }; _ = sim.thumb(lost); wait(1) { false }
check(asked < 5, "a missing file is not read over and over (\(asked) times in 1 s)")
func fingers(_ x: Double, _ phase: Int64) {
    let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: 0, wheel3: 0)!
    e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1); e.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase); e.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: x); _ = m.scroll(NSEvent(cgEvent: e)!)
}
m.toggleZoom(); fingers(0, 1); fingers(150, 2); wait { m.zoom != nil }; fingers(0, 4); m.toggleZoom()
let c0 = m.photos.filter { $0.choice != nil }.count; m.overStrip = true; swipe(-300, 0); m.overStrip = false
check(m.photos.filter { $0.choice != nil }.count == c0 && m.drag == .zero, "zoom arriving during a swipe leaves nothing half done"); ready()
for p in m.photos where p.choice == nil { try? m.session!.set(p, .ready) }
m.finish(); m.send(.ready); while m.work != nil { _ = m.waiting(.ready) + m.count(.ready) + m.unusable(.edit); RunLoop.main.run(until: Date() + 0.0005) }
check(m.waiting(.ready) == 0, "numbers can be read while files are moving")
print(bad == 0 ? "UI TESTS PASSED" : "\(bad) FAILED"); exit(bad == 0 ? 0 : 1)
