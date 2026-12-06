import SwiftUI

@main
struct ShashaApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environmentObject(model)
                .environment(\.layoutDirection, .rightToLeft)
                .preferredColorScheme(.dark)
                .tint(.accentColor)
                .onOpenURL { url in model.importFiles([url]) }
                .onChange(of: phase) { p in
                    if p == .active { model.didBecomeActive() }
                }
        }
    }
}
