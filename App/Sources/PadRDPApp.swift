import SwiftUI

@main
struct PadRDPApp: App {
    @StateObject private var sessionController = RemoteSessionController()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView(controller: sessionController)
                .preferredColorScheme(.dark)
                .onChange(of: scenePhase) { _, newPhase in
                    sessionController.handleScenePhaseChange(newPhase)
                }
        }
    }
}
