import SwiftUI
import EkiCore

@main
struct EkiApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
                .tint(Ink.accent)
        }
    }
}
