import AppKit
import SwiftUI

struct MenuBarContent: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Label(model.statusTitle, systemImage: statusSymbol)
            .disabled(true)

        Text(model.statusDetail)
            .font(.caption)
            .foregroundStyle(.secondary)

        Divider()

        Button("Open Gifme") {
            model.prepareToOpenWindow()
            openWindow(id: "main")
            DispatchQueue.main.async {
                NSApplication.shared.activate(ignoringOtherApps: true)
            }
        }
        .keyboardShortcut("o")

        Button("Copy Last GIF") {
            model.copyLastGIFAgain()
        }
        .disabled(model.lastGIFData == nil || model.controlsAreDisabled)

        Toggle("Show in Dock", isOn: Binding(
            get: { model.showInDock },
            set: { model.setShowInDock($0) }
        ))

        Divider()

        Button("Quit Gifme") {
            NSApplication.shared.terminate(nil)
        }
        .keyboardShortcut("q")
    }

    private var statusSymbol: String {
        switch model.activity {
        case .recording: return "record.circle.fill"
        case .encoding: return "wand.and.stars"
        case .editing: return "sparkles"
        case .copied: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        case .idle: return "photo.stack"
        }
    }
}
