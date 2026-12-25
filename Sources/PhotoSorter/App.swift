import SwiftUI

final class Delegate: NSObject, NSApplicationDelegate {
    let model = Model()
    func applicationDidFinishLaunching(_ n: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        // For trying the app out: open "Photo Sorter.app" --args -folder <path>
        if let f = UserDefaults.standard.string(forKey: "folder") { model.open(URL(fileURLWithPath: f)) }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ a: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ a: NSApplication) -> NSApplication.TerminateReply { model.work == nil ? .terminateNow : .terminateCancel }
}

struct AppMenus: Commands {
    @ObservedObject var m: Model
    var body: some Commands {
        let sorting = m.screen == .sort && m.isFree     // plain letters must never act behind a sheet or a file panel
        CommandGroup(replacing: .newItem) { Button("Open Folder…") { m.chooseFolder() }.keyboardShortcut("o") }
        CommandGroup(replacing: .undoRedo) { Button("Undo Choice") { m.undo() }.keyboardShortcut("z").disabled(!m.canUndo || !m.isFree) }
        CommandGroup(before: .sidebar) { Toggle("Show Upcoming Photos", isOn: $m.showStrip).keyboardShortcut("i", modifiers: [.command, .option]) }
        CommandMenu("Photo") {
            Group {
                Button("Good to Go") { m.choose(.ready) }.keyboardShortcut("g", modifiers: [])
                Button("Needs Edit") { m.choose(.edit) }.keyboardShortcut("e", modifiers: [])
                Button("Delete") { m.choose(.delete) }.keyboardShortcut("d", modifiers: [])
                Divider()
                Button("Next Photo") { m.next() }.keyboardShortcut(.rightArrow, modifiers: [])
                Button("Previous Photo") { m.previous() }.keyboardShortcut(.leftArrow, modifiers: [])
                Divider()
                Button("Full Size") { m.toggleZoom() }.keyboardShortcut("z", modifiers: [])
                Button(m.auto ? "Pause" : "Play") { m.auto.toggle() }.keyboardShortcut(.space, modifiers: [])
                Button("Finish") { m.finish() }
            }.disabled(!sorting)
        }
        CommandGroup(replacing: .help) { Button("Swipes and Shortcuts") { m.showHelp = true }.keyboardShortcut("?") }
    }
}

@main struct PhotoSorterApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) private var delegate
    var body: some Scene {
        Window("Photo Sorter", id: "main") { Root(m: delegate.model) }
            .defaultSize(width: 1280, height: 860)
            .commands { AppMenus(m: delegate.model) }
    }
}
