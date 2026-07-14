import SwiftUI

@main
struct GifmeApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("Gifme", id: "main") {
            ContentView()
                .environmentObject(model)
                .onAppear {
                    model.start()
                }
        }
        .defaultSize(width: 700, height: 680)
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .newItem) { }
        }
    }
}
