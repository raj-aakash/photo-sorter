// What the window is doing: which screen, which round, which photo, and what the user just pressed.
import AppKit
import SwiftUI

final class Model: ObservableObject {
    enum Screen { case welcome, loading, sort, summary }
    struct Drive: Identifiable { let url: URL; let name: String; var id: String { url.path } }
    struct Problem { var title: String, text: String; var action = ""; var run: (() -> Void)? = nil }
    struct Work { var title: String; var detail = ""; var done: Double?; var canStop = false }

    @Published var screen = Screen.welcome
    @Published var drives: [Drive] = []
    @Published var recent: [URL] = []       // card copies on this Mac, newest first
    @Published var deck: [Photo] = []       // the photos in this round
    @Published var round = "All Photos"
    @Published var index = 0
    @Published var drag = CGSize.zero
    @Published var auto = false { didSet { restartTimer() } }
    @Published var zoom: CGImage?
    @Published var pan = CGSize.zero
    @Published var problem: Problem?
    @Published var work: Work?
    @Published var dest: URL?
    @Published var showHelp = false
    @Published var showStrip = true

    let loader = Loader(), similar = Similar()
    private(set) var session: Session?
    var overStrip = false                   // the pointer is over the strip, so scrolling belongs to it
    var canvas = CGSize.zero                // size of the photo area in points
    private let stateDir: URL?, importDir: URL     // tests use their own folders
    private var undoStack: [(id: String, old: Choice?)] = []
    private var timer: Timer?, monitors: [Any] = [], swiping = false
    private let stop = Stop()
    private let opener = DispatchQueue(label: "open", qos: .userInitiated)     // one folder at a time
    private var opening = 0                 // the newest folder asked for

    private final class Stop {              // read by the copying thread
        private let lock = NSLock(); private var on = false
        var value: Bool { get { lock.lock(); defer { lock.unlock() }; return on } set { lock.lock(); on = newValue; lock.unlock() } }
    }

    var photos: [Photo] { session?.photos ?? [] }
    var current: Photo? { deck.indices.contains(index) ? deck[index] : nil }
    var canUndo: Bool { !undoStack.isEmpty && (screen == .sort || screen == .summary) }
    /// The numbers on screen. While files are moving, another thread changes the photos, so the window shows the numbers from before.
    private struct Tally { var all: [Choice?: Int] = [:], waiting: [Choice?: Int] = [:], unusable: [Choice?: Int] = [:], sent: [Choice?: Int] = [:] }
    private var frozen: Tally?
    private var tally: Tally {
        if let frozen { return frozen }
        var t = Tally()
        for p in photos {
            t.all[p.choice, default: 0] += 1
            guard let c = p.choice else { continue }
            if p.sent { t.sent[c, default: 0] += 1 } else if p.canSend(c) { t.waiting[c, default: 0] += 1 } else { t.unusable[c, default: 0] += 1 }
        }
        return t
    }
    func count(_ c: Choice?) -> Int { tally.all[c] ?? 0 }
    func waiting(_ c: Choice) -> Int { tally.waiting[c] ?? 0 }
    func unusable(_ c: Choice) -> Int { tally.unusable[c] ?? 0 }
    func hasSent(_ c: Choice) -> Bool { tally.sent[c] != nil }
    /// Nothing is covering the window.
    var isFree: Bool { problem == nil && work == nil && !showHelp && NSApp.modalWindow == nil }

    init(stateDir: URL? = nil, importDir: URL? = nil) {
        self.stateDir = stateDir; self.importDir = importDir ?? Files.importFolder()
        loader.changed = { [weak self] in self?.objectWillChange.send() }
        similar.changed = { [weak self] in self?.objectWillChange.send() }
        let nc = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.didMountNotification, NSWorkspace.didRenameVolumeNotification] {
            nc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in self?.findDrives() }
        }
        nc.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.findDrives()
            if let r = self.session?.root, self.work == nil, !FileManager.default.fileExists(atPath: r.path) {
                self.home()
                self.problem = Problem(title: "The drive was removed", text: "Your choices are saved. Connect the drive again to carry on.")
            }
        }
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in self?.key(e) == true ? nil : e } as Any)
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in self?.scroll(e) == true ? nil : e } as Any)
        findDrives()
    }

    // MARK: opening

    func findDrives() {
        let fm = FileManager.default
        let made = { (u: URL) in (try? u.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast }
        recent = ((try? fm.contentsOfDirectory(at: importDir, includingPropertiesForKeys: [.creationDateKey], options: .skipsHiddenFiles)) ?? [])
            .filter(\.hasDirectoryPath).sorted { made($0) > made($1) }.prefix(6).map { $0 }
        let k: Set<URLResourceKey> = [.volumeLocalizedNameKey, .volumeIsInternalKey, .volumeIsRootFileSystemKey, .volumeIsLocalKey]
        drives = (fm.mountedVolumeURLs(includingResourceValuesForKeys: Array(k), options: .skipHiddenVolumes) ?? []).compactMap {
            guard let v = try? $0.resourceValues(forKeys: k), v.volumeIsRootFileSystem != true, v.volumeIsLocal != false else { return nil }
            // Built-in card readers can report as internal, so a DCIM folder also counts.
            guard v.volumeIsInternal != true || fm.fileExists(atPath: $0.appendingPathComponent("DCIM").path) else { return nil }
            return Drive(url: $0, name: v.volumeLocalizedName ?? $0.lastPathComponent)
        }
    }

    func chooseFolder() {
        guard work == nil else { return }
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.prompt = "Open"
        p.message = "Choose a folder of photos. They are sorted where they are, without making a copy."
        if p.runModal() == .OK, let u = p.url { open(u) }
    }

    /// Copies the card to the Mac, then opens the copy. The card is only read.
    func copyThenOpen(_ d: Drive, recopy: Bool = false) {
        guard work == nil else { return }
        let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Copying photos")
        stop.value = false
        work = Work(title: "Looking for photos on “\(d.name)”", canStop: true)
        let stateDir = stateDir, importDir = importDir, stop = stop
        DispatchQueue.global(qos: .userInitiated).async {
            let size = ByteCountFormatter()
            let r = Result { try Importer(card: d.url, name: d.name, home: importDir, stateDir: stateDir).run(recopy: recopy, isCancelled: { stop.value }) { n, all, done, total in
                let w = Work(title: "Copying “\(d.name)” to this Mac", detail: "Photo file \(n + 1) of \(all), \(size.string(fromByteCount: done)) of \(size.string(fromByteCount: total))",
                             done: total > 0 ? Double(done) / Double(total) : nil, canStop: true)
                DispatchQueue.main.async { if self.work != nil { self.work = w } }
            } }
            DispatchQueue.main.async {
                ProcessInfo.processInfo.endActivity(awake)
                self.work = nil
                self.findDrives()
                switch r {
                case .failure(is CancellationError): break      // choosing the card again carries on
                case .failure(let e): self.problem = Problem(title: "The card was not copied", text: e.localizedDescription)
                case .success(let o) where !o.failed.isEmpty:
                    self.problem = Problem(title: o.failed.count == 1 ? "1 file could not be copied" : "\(o.failed.count) files could not be copied",
                                           text: "Do not erase the card yet. Choose it again to try once more.\n\n" + Model.some(o.failed), action: "Sort What Was Copied") { self.open(o.folder) }
                case .success(let o) where !o.missing.isEmpty:
                    self.open(o.folder)
                    self.problem = Problem(title: "\(o.missing.count) files copied earlier are gone from the Mac folder",
                                           text: "They were moved or deleted since. They are still on the card.\n\n" + Model.some(o.missing), action: "Copy Them Again") { self.home(); self.copyThenOpen(d, recopy: true) }
                case .success(let o):
                    self.open(o.folder)
                    if !o.skipped.isEmpty { self.problem = Problem(title: "Some files on the card are not photos", text: "They were not copied. Save them yourself before you erase the card.\n\n" + Model.some(o.skipped)) }
                }
            }
        }
    }
    private static func some(_ s: [String]) -> String { s.prefix(5).joined(separator: "\n") + (s.count > 5 ? "\nand \(s.count - 5) more" : "") }
    func stopWork() { stop.value = true; work?.title = "Stopping after this file"; work?.canStop = false }

    func open(_ url: URL) {
        guard work == nil else { return }
        if let why = Files.reasonNotToSort(url) { problem = Problem(title: "“\(url.lastPathComponent)” cannot be sorted", text: why); return }
        auto = false; zoom = nil; session = nil; deck = []; dest = nil; undoStack = []
        loader.reset(); similar.reset()
        screen = .loading
        opening += 1
        let stateDir = stateDir, mine = opening
        opener.async {
            let r = Result { try Session(root: url, stateDir: stateDir) }
            DispatchQueue.main.async {
                guard self.screen == .loading, self.opening == mine else { return }
                switch r {
                case .failure(let e): self.screen = .welcome; self.problem = Problem(title: "“\(url.lastPathComponent)” could not be opened", text: e.localizedDescription)
                case .success(let s) where s.photos.isEmpty:
                    self.screen = .welcome; self.problem = Problem(title: "No photos found", text: "“\(url.lastPathComponent)” has no JPG, HEIC, PNG, TIFF or raw photos.")
                case .success(let s):
                    self.session = s
                    if !s.unreadable.isEmpty { self.problem = Problem(title: "Some folders could not be read", text: "Photos in them are not shown.\n\n" + Model.some(s.unreadable)) }
                    if let i = s.photos.firstIndex(where: { $0.choice == nil }) {
                        if s.photos.contains(where: \.sent) { self.startUnsorted() } else { self.start(s.photos, "All Photos", at: i) }
                    } else { self.screen = .summary }
                }
            }
        }
    }

    func home() {
        auto = false; zoom = nil; session = nil; deck = []; undoStack = []
        loader.reset(); similar.reset()
        screen = .welcome
        findDrives()
    }

    // MARK: rounds

    /// Starts a round. The list stays fixed until the round ends, so photos do not jump around while sorting.
    func start(_ list: [Photo], _ name: String, at i: Int = 0) {
        guard !list.isEmpty else { return }
        deck = list; round = name; screen = .sort
        similar.analyse(list, from: i)
        go(i)
    }
    func startUnsorted() { start(photos.filter { $0.choice == nil }, "Not Sorted Yet") }
    func startAll() { start(photos, "All Photos") }
    func again(_ c: Choice) { start(photos.filter { $0.choice == c }, c.title) }

    func go(_ i: Int) {
        zoom = nil; pan = .zero; drag = .zero
        guard deck.indices.contains(i) else { if i >= deck.count { finish() }; return }
        index = i
        loader.focus(i, in: deck)
        restartTimer()
    }
    func next() { if screen == .sort { go(index + 1) } }
    func previous() { if screen == .sort, index > 0 { go(index - 1) } }
    func finish() { auto = false; zoom = nil; drag = .zero; screen = .summary }

    /// A photo can only be sorted once it is visible, so a fast key press never hits an unseen photo.
    var visible: Bool { current.map { loader.image($0) != nil || loader.isFailed($0) } ?? false }

    func choose(_ c: Choice) {
        guard screen == .sort, isFree, let p = current, visible, let s = session else { drag = .zero; return }
        let old = p.choice
        do {
            try s.set(p, c)
            loader.retry(p)
            if old != c { undoStack.append((p.id, old)) }
            next()
        } catch { drag = .zero; auto = false; problem = Problem(title: "“\(p.name)” was not changed", text: error.localizedDescription) }
    }

    func undo() {
        guard canUndo, isFree, let u = undoStack.last, let p = photos.first(where: { $0.id == u.id }) else { drag = .zero; return }
        do {
            try session?.set(p, u.old)
            undoStack.removeLast()
            loader.retry(p)
            if let i = deck.firstIndex(where: { $0.id == p.id }) { screen = .sort; go(i) }
            else { start(photos, "All Photos", at: photos.firstIndex { $0.id == p.id } ?? 0) }
        } catch {
            drag = .zero; problem = Problem(title: "Could not undo", text: error.localizedDescription)
            // Files erased in Finder cannot come back. Forget this step, so that the ones before it can still be undone.
            if p.files.contains(where: { !Files.exists($0.at) && !Files.isOffline($0.at, volume: $0.volume) }) { undoStack.removeLast() }
        }
    }

    private func restartTimer() {
        timer?.invalidate(); timer = nil
        guard auto, screen == .sort else { return }
        timer = .scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            guard let self, self.visible, self.zoom == nil, self.drag == .zero, self.isFree else { return }
            self.next()
        }
    }

    func toggleZoom() {
        swiping = false; drag = .zero
        if zoom != nil { zoom = nil; pan = .zero; return }
        guard screen == .sort, let p = current, let url = p.display else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let img = Loader.decode(url, 12000)
            DispatchQueue.main.async { if self.current?.id == p.id, self.screen == .sort { self.swiping = false; self.drag = .zero; self.pan = .zero; self.zoom = img } }
        }
    }

    /// Keeps the zoomed photo inside the window.
    func setPan(_ p: CGSize) {
        guard let z = zoom else { return }
        let s = NSScreen.main?.backingScaleFactor ?? 2
        let x = max(0, (CGFloat(z.width) / s - canvas.width) / 2), y = max(0, (CGFloat(z.height) / s - canvas.height) / 2)
        pan = CGSize(width: min(x, max(-x, p.width)), height: min(y, max(-y, p.height)))
    }

    // MARK: input

    static let swipe: CGFloat = 90          // points a swipe must travel
    static func action(for d: CGSize) -> Choice? {
        guard max(abs(d.width), abs(d.height)) > swipe else { return nil }
        if abs(d.width) > abs(d.height) { return d.width < 0 ? .delete : .ready }
        return d.height < 0 ? .edit : nil
    }
    static func isUndo(_ d: CGSize) -> Bool { d.height > swipe && d.height >= abs(d.width) }

    func release() {
        if let c = Model.action(for: drag) { choose(c) } else if Model.isUndo(drag) { undo() } else { drag = .zero }
    }

    func key(_ e: NSEvent) -> Bool {
        guard screen == .sort, isFree, !(e.window is NSPanel), e.window?.attachedSheet == nil,
              e.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        let chars = e.charactersIgnoringModifiers?.lowercased() ?? "", once = !e.isARepeat
        let c: Choice? = [51, 117].contains(e.keyCode) || chars == "d" ? .delete : chars == "g" ? .ready : chars == "e" ? .edit : nil
        if let c { if once { choose(c) }; return true }
        switch (e.keyCode, chars) {
        case (123, _): previous()
        case (124, _): next()
        case (49, _): if once { auto.toggle() }
        case (53, _): if zoom != nil { toggleZoom() } else { return false }
        case (_, "z"): if once { toggleZoom() }
        case (_, "u"): if once { undo() }
        default: return false
        }
        return true
    }

    func scroll(_ e: NSEvent) -> Bool {
        if swiping, !isFree { swiping = false; drag = .zero }      // a message appeared in the middle of a swipe
        guard screen == .sort, isFree, e.hasPreciseScrollingDeltas, !(e.window is NSPanel) else { return false }
        if overStrip, !swiping { return false }
        if zoom != nil { setPan(CGSize(width: pan.width + e.scrollingDeltaX, height: pan.height + e.scrollingDeltaY)); return true }
        let s: CGFloat = e.isDirectionInvertedFromDevice ? 1 : -1   // follow the fingers with either scroll setting
        switch e.phase {
        case .began, .mayBegin: swiping = true; drag = .zero
        case .changed where swiping: drag.width += e.scrollingDeltaX * s; drag.height += e.scrollingDeltaY * s
        case .ended where swiping: swiping = false; release()
        case .cancelled: swiping = false; drag = .zero
        default: break   // leftover momentum is ignored
        }
        return true
    }

    // MARK: moving to folders

    func chooseDest() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true; p.prompt = "Choose"
        p.message = "“\(Folder.ready)” and “\(Folder.edit)” are made inside this folder."
        if p.runModal() == .OK { dest = p.url }
    }

    func send(_ c: Choice) {
        guard let s = session, work == nil, waiting(c) > 0 else { return }
        let base = dest ?? s.root, title = c == .ready ? "Moving JPGs to “\(Folder.ready)”" : "Moving raw files to “\(Folder.edit)”"
        frozen = tally
        work = Work(title: title)
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Result { try s.send(c, to: base) { i, n in
                DispatchQueue.main.async { if self.work != nil { self.work = Work(title: title, detail: "\(i + 1) of \(n)", done: Double(i) / Double(n)) } }
            } }
            DispatchQueue.main.async {
                self.frozen = nil
                self.work = nil
                self.loader.reset()
                switch r {
                case .failure(let e): self.problem = Problem(title: "The photos were not moved", text: e.localizedDescription)
                case .success(let m) where !m.failed.isEmpty:
                    self.problem = Problem(title: m.failed.count == 1 ? "1 photo was not moved" : "\(m.failed.count) photos were not moved", text: m.failed.prefix(5).joined(separator: "\n"))
                case .success: break
                }
            }
        }
    }

    func reveal(_ c: Choice) {
        let f = photos.first { $0.choice == c && $0.sent }?.files.first { $0.at != $0.home }
        if let u = f?.at.deletingLastPathComponent() ?? session?.root { NSWorkspace.shared.open(u) }
    }
}
