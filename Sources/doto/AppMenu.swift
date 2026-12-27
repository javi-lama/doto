import AppKit
import ServiceManagement
import SwiftUI

/// doto has no Dock or menu bar icon, so these live on the ring and in Sessions.
struct AppMenuItems: View {
    @State private var opensAtLogin = LoginItem.isOn

    var body: some View {
        Toggle("Open at Login", isOn: Binding(get: { opensAtLogin }, set: { LoginItem.set($0); opensAtLogin = LoginItem.isOn }))
        Divider()
        Button("Quit doto") { NSApp.terminate(nil) }
    }
}

enum LoginItem {
    static var isOn: Bool { SMAppService.mainApp.status == .enabled }

    static func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            SMAppService.openSystemSettingsLoginItems()
        }
    }
}
