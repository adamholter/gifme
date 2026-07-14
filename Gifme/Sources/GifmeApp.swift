import SwiftUI

@main
struct GifmeApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("Gifme", id: "main") {
            AppWindowContent()
                .environmentObject(model)
        }
        .defaultSize(width: 700, height: 680)
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .newItem) { }
        }

        MenuBarExtra {
            MenuBarContent()
                .environmentObject(model)
        } label: {
            Image(systemName: model.isRecording ? "record.circle.fill" : "photo.stack")
                .accessibilityLabel(model.isRecording ? "Gifme is recording" : "Gifme")
                .onAppear {
                    model.start()
                }
        }
        .menuBarExtraStyle(.menu)
    }
}

private struct AppWindowContent: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        ContentView()
            .onAppear {
                model.start()
                guard model.shouldDismissInitialWindow() else { return }
                DispatchQueue.main.async {
                    dismissWindow(id: "main")
                }
            }
    }
}
