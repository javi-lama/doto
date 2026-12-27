import AppKit
import DotoCore

@main
enum DotoApp {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private var edge: EdgeController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = Self.menu()
        do {
            let model = AppModel(store: try Store(path: Self.databaseFile().path))
            let edge = EdgeController(model: model)
            self.edge = edge
            edge.start()
            // Only the app itself may register as a login item, so scripts/install.sh asks it to.
            if CommandLine.arguments.contains("--open-at-login") { LoginItem.set(true) }
        } catch {
            Self.reportUnreadableData(error)
        }
    }

    /// Launching doto again, e.g. from Spotlight, opens the panel.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        edge?.summon()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        edge?.saveBeforeQuitting()
    }

    private static func databaseFile() throws -> URL {
        let folder = ProcessInfo.processInfo.environment["DOTO_DATA_DIR"].map { URL(filePath: $0, directoryHint: .isDirectory) }
            ?? URL.applicationSupportDirectory.appending(path: "doto", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return folder.appending(path: "doto.sqlite")
    }

    private static func reportUnreadableData(_ error: any Error) {
        let alert = NSAlert()
        alert.messageText = "doto can’t open your tasks"
        alert.informativeText = "\(error.localizedDescription)\n\nThe file has not been changed."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Show in Finder")
        NSApp.activate()
        if alert.runModal() == .alertSecondButtonReturn, let file = try? databaseFile() {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        }
        NSApp.terminate(nil)
    }

    /// Never visible, but without it ⌘C, ⌘V and the rest do nothing in text fields.
    private static func menu() -> NSMenu {
        let app = NSMenu()
        app.addItem(withTitle: "Quit doto", action: #selector(NSApplication.terminate), keyEquivalent: "q")
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll), keyEquivalent: "a")
        let main = NSMenu()
        for submenu in [app, edit] {
            let item = NSMenuItem()
            item.submenu = submenu
            main.addItem(item)
        }
        return main
    }
}
