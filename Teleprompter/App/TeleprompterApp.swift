import SwiftUI

@main
struct TeleprompterApp: App {
    @State private var settings = AppSettings()
    @State private var scripts = ScriptStore()

    var body: some Scene {
        WindowGroup {
            RecorderView()
                .environment(settings)
                .environment(scripts)
                .preferredColorScheme(.dark)
        }
    }
}
