// The window. Standard Mac controls throughout, so it follows light and dark mode, accent color and accessibility settings.
import SwiftUI

extension Choice {
    var color: Color { self == .delete ? .red : self == .ready ? .green : .orange }
    var title: String { self == .delete ? "Deleted" : self == .ready ? "Good to Go" : "Needs Edit" }
    var verb: String { self == .delete ? "Delete" : self == .ready ? "Good to Go" : "Needs Edit" }
    var icon: String { self == .delete ? "trash" : self == .ready ? "checkmark" : "slider.horizontal.3" }
    var key: String { self == .delete ? "D" : self == .ready ? "G" : "E" }
    var way: String { self == .delete ? "left" : self == .ready ? "right" : "up" }
}

struct Root: View {
    @ObservedObject var m: Model
    @AppStorage("seenHelp") private var seenHelp = false
    var body: some View {
        Group {
            switch m.screen {
            case .welcome: Welcome(m: m)
            case .loading: ProgressView("Finding photos…").frame(maxWidth: .infinity, maxHeight: .infinity)
            case .sort: Sorter(m: m)
            case .summary: Summary(m: m)
            }
        }
        .frame(minWidth: 820, minHeight: 560)
        .dropDestination(for: URL.self) { urls, _ in
            guard let u = urls.first(where: \.hasDirectoryPath), m.work == nil else { return false }
            m.open(u); return true
        }
        .sheet(isPresented: Binding(get: { m.work != nil }, set: { _ in })) { Working(m: m).interactiveDismissDisabled() }
        .sheet(isPresented: $m.showHelp) { Help { m.showHelp = false } }
        .alert(m.problem?.title ?? "", isPresented: Binding(get: { m.problem != nil }, set: { if !$0 { m.problem = nil } }), presenting: m.problem) { p in
            if let run = p.run { Button(p.action) { m.problem = nil; run() } }
            Button(p.run == nil ? "OK" : "Not Now", role: .cancel) {}
        } message: { Text($0.text) }
        .onChange(of: m.screen) { if m.screen == .sort, !seenHelp { seenHelp = true; m.showHelp = true } }
    }
}

// MARK: welcome

struct Welcome: View {
    @ObservedObject var m: Model
    var body: some View {
        Form {
            Section {
                if m.drives.isEmpty {
                    Label("Connect a memory card or drive", systemImage: "sdcard").foregroundStyle(.secondary)
                }
                ForEach(m.drives) { d in
                    HStack {
                        Label(d.name, systemImage: "sdcard").lineLimit(1)
                        Spacer()
                        Button("Copy and Sort") { m.copyThenOpen(d) }.buttonStyle(.borderedProminent)
                            .accessibilityLabel("Copy and sort \(d.name)")
                    }
                }
            } header: {
                VStack(spacing: 6) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 112, height: 112).accessibilityHidden(true)
                    Text("Photo Sorter").font(.largeTitle.bold()).foregroundStyle(.primary)
                    Text("Decide on every photo from a shoot, one at a time.").font(.title3).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity).padding(.bottom, 20).textCase(nil)
            } footer: {
                Text("Photos are copied to Pictures and checked. Nothing on the card is changed.").font(.callout).foregroundStyle(.secondary)
            }
            if !m.recent.isEmpty {
                Section("On This Mac") {
                    ForEach(m.recent, id: \.path) { u in
                        HStack {
                            Label(u.lastPathComponent, systemImage: "folder").lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button("Open") { m.open(u) }.accessibilityLabel("Open \(u.lastPathComponent)")
                        }
                        .contextMenu { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([u]) } }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: 620).frame(maxWidth: .infinity)
        .navigationTitle("Photo Sorter")
        .toolbar { ToolbarItem { Button { m.chooseFolder() } label: { Label("Open Folder…", systemImage: "folder") }.help("Sort a folder where it is, without copying it first") } }
    }
}

struct Working: View {
    @ObservedObject var m: Model
    @State private var shown = Model.Work(title: "")
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(shown.title).font(.headline).lineLimit(1)
            ProgressView(value: shown.done).progressViewStyle(.linear)
            HStack {
                Text(shown.detail.isEmpty ? " " : shown.detail).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                if shown.canStop { Button("Stop", role: .cancel) { m.stopWork() }.keyboardShortcut(.cancelAction).help("Choose the card again later to carry on") }
            }.frame(minHeight: 24)
        }
        .padding(20).frame(width: 440)
        .onAppear { if let w = m.work { shown = w } }
        .onReceive(m.$work) { if let w = $0 { shown = w } }
    }
}

struct Help: View {
    var close: () -> Void
    private let rows: [(String, Color, String, String)] = [
        ("arrow.left", .red, "Delete", "Swipe left, or press D. The photo goes to a “\(Folder.delete)” folder. Nothing is erased."),
        ("arrow.right", .green, "Good to Go", "Swipe right, or press G."),
        ("arrow.up", .orange, "Needs Edit", "Swipe up, or press E."),
        ("arrow.down", .gray, "Undo", "Swipe down, or press U."),
        ("plus.magnifyingglass", .blue, "Check Sharpness", "Double-click the photo, or press Z."),
        ("rectangle.stack", .cyan, "Similar Shots", "The strip on the right shows what comes next. Shots that look alike are outlined, so you can compare before you choose."),
    ]
    var body: some View {
        VStack(spacing: 24) {
            Text("Sort with a Swipe").font(.largeTitle.bold())
            VStack(alignment: .leading, spacing: 16) {
                ForEach(rows, id: \.2) { r in
                    HStack(alignment: .top, spacing: 14) {
                        Image(systemName: r.0).font(.title2).foregroundStyle(r.1).frame(width: 34).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.2).font(.headline)
                            Text(r.3).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }.accessibilityElement(children: .combine)
                }
            }
            Button { close() } label: { Text("Continue").frame(width: 180) }.buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
        }.padding(32).frame(width: 460)
    }
}

// MARK: sorting

struct Sorter: View {
    @ObservedObject var m: Model
    @Environment(\.accessibilityReduceMotion) private var calm
    @State private var panStart: CGSize?

    var body: some View {
        VStack(spacing: 0) {
            picture
            Divider()
            HStack(spacing: 12) {
                Button { m.previous() } label: { Image(systemName: "chevron.left").frame(height: 20) }.disabled(m.index == 0).help("Previous photo (left arrow)").accessibilityLabel("Previous photo")
                ForEach([Choice.delete, .edit, .ready], id: \.self) { decide($0) }
                Button { m.next() } label: { Image(systemName: "chevron.right").frame(height: 20) }.help("Next photo, without changing this one (right arrow)").accessibilityLabel("Next photo")
            }
            .controlSize(.extraLarge).padding(.vertical, 14).frame(maxWidth: .infinity).background(.bar)
        }
        .inspector(isPresented: $m.showStrip) { Strip(m: m).inspectorColumnWidth(min: 170, ideal: 200, max: 300) }
        .navigationTitle(m.round)
        .navigationSubtitle("\(m.index + 1) of \(m.deck.count)")
        .toolbar {
            ToolbarItem(placement: .navigation) { Button { m.home() } label: { Label("All Shoots", systemImage: "chevron.left") }.help("Back to the start. Your choices are saved.") }
            ToolbarItemGroup {
                Button { m.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }.disabled(!m.canUndo).help("Undo the last choice (U)")
                Button { m.toggleZoom() } label: { Label("Full Size", systemImage: m.zoom == nil ? "plus.magnifyingglass" : "minus.magnifyingglass") }.help("Check sharpness at full size (Z)")
                Button { m.auto.toggle() } label: { Label(m.auto ? "Pause" : "Play", systemImage: m.auto ? "pause.fill" : "play.fill") }.help("Move on every 3 seconds (Space)")
            }
            ToolbarItem { Button("Finish") { m.finish() }.help("Stop here and see the result") }
            ToolbarItem { Button { m.showStrip.toggle() } label: { Label("Upcoming Photos", systemImage: "sidebar.right") }.help("Show or hide upcoming photos") }
        }
    }

    @ViewBuilder func decide(_ c: Choice) -> some View {
        let on = m.current?.choice == c
        let label = HStack(spacing: 8) {
            Image(systemName: c.icon)
            Text(c.verb)
            Text("\(m.count(c))").monospacedDigit().opacity(0.6)
        }.frame(minWidth: 130, minHeight: 20)
        let button = Button { m.choose(c) } label: { label }
            .help("\(c.verb): press \(c.key) or swipe \(c.way)")
            .accessibilityLabel(c.verb).accessibilityValue("\(m.count(c)) photos").accessibilityAddTraits(on ? .isSelected : [])
        if on { button.buttonStyle(.borderedProminent).tint(c.color) } else { button.buttonStyle(.bordered) }
    }

    var picture: some View {
        GeometryReader { g in
            ZStack {
                Color(nsColor: .underPageBackgroundColor)
                if let z = m.zoom {
                    Image(decorative: z, scale: NSScreen.main?.backingScaleFactor ?? 2).offset(m.pan).frame(width: g.size.width, height: g.size.height)
                } else if let p = m.current, let img = m.loader.image(p) {
                    Image(img, scale: 1, label: Text("Photo \(p.name)")).resizable().interpolation(.high).scaledToFit()
                        .shadow(color: .black.opacity(0.25), radius: 8, y: 2).padding(16)
                        .offset(m.drag).rotationEffect(.degrees(calm ? 0 : Double(m.drag.width) / 60))
                } else if let p = m.current, m.loader.isFailed(p) {
                    ContentUnavailableView("This Photo Cannot Be Opened", systemImage: "photo.badge.exclamationmark", description: Text("“\(p.name)” may be damaged. You can still sort it or skip it."))
                } else { ProgressView() }
                if m.zoom == nil { badge.allowsHitTesting(false) }
            }
            .clipped().contentShape(Rectangle())
            .onTapGesture(count: 2) { m.toggleZoom() }
            .gesture(DragGesture(minimumDistance: 8)
                .onChanged { v in
                    if m.zoom == nil { m.drag = v.translation } else {
                        let s = panStart ?? m.pan; panStart = s
                        m.setPan(CGSize(width: s.width + v.translation.width, height: s.height + v.translation.height))
                    }
                }
                .onEnded { _ in panStart = nil; if m.zoom == nil { m.release() } })
            .onChange(of: g.size, initial: true) { m.canvas = g.size }
        }
        .overlay(alignment: .bottomLeading) {
            if let p = m.current { Text("\(p.name)  \(p.kind)").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 8).padding(.vertical, 4).background(.regularMaterial, in: Capsule()).padding(10) }
        }
    }

    @ViewBuilder var badge: some View {
        if let c = Model.action(for: m.drag) { tag(c.verb, c.icon, c.color).font(.title.bold()) }
        else if Model.isUndo(m.drag) { tag("Undo", "arrow.uturn.backward", .gray).font(.title.bold()) }
        else if let c = m.current?.choice { tag(c.title, c.icon, c.color).font(.headline).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(14) }
    }
    func tag(_ t: String, _ i: String, _ c: Color) -> some View {
        Label(t, systemImage: i).padding(.horizontal, 14).padding(.vertical, 8).background(c, in: Capsule()).foregroundStyle(.white)
    }
}

/// Right side: the similar shots around this photo, and what comes next.
struct Strip: View {
    @ObservedObject var m: Model
    var body: some View {
        if m.deck.indices.contains(m.index) {
            let g = m.similar.group(m.index, in: m.deck)
            let r = g.range, left = r.upperBound - m.index
            let from = max(r.lowerBound, m.index - 30), to = min(m.deck.count - 1, max(min(r.upperBound, m.index + 30), m.index + 3))
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    if r.count > 1 {
                        Text(left > 0 ? "\(left) more like this" : "Last one like this").font(.headline)
                        Text("Photo \(m.index - r.lowerBound + 1) of \(r.count) similar").font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        Text(g.ready ? "No similar shots" : "Comparing…").font(.headline)
                        Text(m.index + 1 < m.deck.count ? "Coming up next" : "This is the last photo").font(.subheadline).foregroundStyle(.secondary)
                    }
                }.padding(14).accessibilityElement(children: .combine)
                ScrollViewReader { s in
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(Array(from ... to), id: \.self) { i in cell(i, similar: r.count > 1 && r.contains(i)).id(m.deck[i].id) }
                        }.padding(.horizontal, 14).padding(.bottom, 14)
                    }
                    .onChange(of: m.index, initial: true) { center(s) }
                    .onChange(of: from) { center(s) }
                }
            }
            .onHover { m.overStrip = $0 }
            .onDisappear { m.overStrip = false }
        }
    }

    func center(_ s: ScrollViewProxy) {
        guard let p = m.current else { return }
        DispatchQueue.main.async { s.scrollTo(p.id, anchor: UnitPoint(x: 0.5, y: 0.25)) }
    }

    func cell(_ i: Int, similar: Bool) -> some View {
        let p = m.deck[i], now = i == m.index
        return Button { m.go(i) } label: {
            ZStack {
                Rectangle().fill(.quaternary)
                if let t = m.similar.thumb(p) { Image(decorative: t, scale: 1).resizable().scaledToFit() }
            }
            .aspectRatio(1.5, contentMode: .fit).opacity(p.choice == .delete && !now ? 0.4 : 1)
            .overlay(alignment: .topTrailing) {
                if let c = p.choice { Image(systemName: c.icon).font(.caption2.bold()).frame(width: 20, height: 20).background(c.color, in: Circle()).foregroundStyle(.white).padding(5) }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(now ? Color.accentColor : similar ? Color.accentColor.opacity(0.45) : .clear, lineWidth: now ? 4 : 2))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(p.name)
        .accessibilityLabel("\(p.name)\(p.choice.map { ", \($0.title)" } ?? "")\(similar ? ", similar" : "")\(now ? ", current photo" : "")")
    }
}

// MARK: summary

struct Summary: View {
    @ObservedObject var m: Model
    var body: some View {
        Form {
            if m.count(nil) > 0 {
                Section {
                    HStack {
                        Label("\(m.count(nil)) not sorted yet", systemImage: "circle.dashed").font(.headline)
                        Spacer()
                        Button("Continue Sorting") { m.startUnsorted() }.buttonStyle(.borderedProminent)
                    }
                }
            }
            Section {
                row(.ready, "Move JPGs")
                row(.edit, "Move Raw Files")
                row(.delete, nil)
            }
            Section {
                LabeledContent("Folders are made in") {
                    HStack {
                        Text((m.dest ?? m.session?.root)?.lastPathComponent ?? "").lineLimit(1).truncationMode(.middle).help((m.dest ?? m.session?.root)?.path ?? "")
                        Button("Change…") { m.chooseDest() }
                    }
                }
            } footer: { Text("Move JPGs puts them in “\(Folder.ready)”. Move Raw Files puts them in “\(Folder.edit)”. The other file of each pair stays where it is.").font(.callout).foregroundStyle(.secondary) }
        }
        .formStyle(.grouped)
        .frame(maxWidth: 720).frame(maxWidth: .infinity)
        .navigationTitle(m.session?.root.lastPathComponent ?? "")
        .navigationSubtitle(m.count(nil) == 0 ? "All \(m.photos.count) photos sorted" : "\(m.photos.count - m.count(nil)) of \(m.photos.count) photos sorted")
        .toolbar {
            ToolbarItem(placement: .navigation) { Button { m.home() } label: { Label("All Shoots", systemImage: "chevron.left") }.help("Back to the start. Your choices are saved.") }
            ToolbarItem { Button("Go Through All Again") { m.startAll() }.help("Look at every photo again. Current choices are kept until you change them.") }
        }
    }

    func note(_ c: Choice) -> String {
        if c == .delete { return m.count(c) == 0 ? "Nothing here" : "In “\(Folder.delete)”. Nothing is erased." }
        let wait = m.waiting(c), none = m.unusable(c), sent = m.count(c) - wait - none
        var t: [String] = []
        if sent > 0 { t.append("\(sent) in “\(c == .ready ? Folder.ready : Folder.edit)”") }
        if wait > 0 { t.append("\(wait) not moved yet") }
        if none > 0 { t.append("\(none) without a \(c == .ready ? "JPG" : "raw file"), left in place") }
        return t.isEmpty ? "Nothing here" : t.joined(separator: ", ")
    }

    func row(_ c: Choice, _ button: String?) -> some View {
        HStack(spacing: 12) {
            Image(systemName: c.icon).font(.body.weight(.semibold)).foregroundStyle(.white).frame(width: 30, height: 30)
                .background(c.color.gradient, in: RoundedRectangle(cornerRadius: 7)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("\(m.count(c)) \(c.title)").font(.headline).monospacedDigit()
                Text(note(c)).font(.callout).foregroundStyle(.secondary)
            }.accessibilityElement(children: .combine)
            Spacer()
            if m.photos.contains(where: { $0.choice == c && $0.sent }) { Button("Show in Finder") { m.reveal(c) }.accessibilityLabel("Show \(c.title) in Finder") }
            Button("Sort Again") { m.again(c) }.disabled(m.count(c) == 0).help("Go through only these photos and change any of them").accessibilityLabel("Sort \(c.title) again")
            if let button { Button(button) { m.send(c) }.buttonStyle(.borderedProminent).disabled(m.waiting(c) == 0) }
        }.padding(.vertical, 4)
    }
}
