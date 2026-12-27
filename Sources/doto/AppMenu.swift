import AppKit
import ServiceManagement
import SwiftUI

/// doto has no Dock or menu bar icon, so these live on the ring and in Sessions.
struct AppMenuItems: View {
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Toggle("Open at Login", isOn: Binding(get: { opensAtLogin }, set: setOpensAtLogin))
        Divider()
        Button("Quit doto") { NSApp.terminate(nil) }
    }

    private func setOpensAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            SMAppService.openSystemSettingsLoginItems()
        }
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }
}
