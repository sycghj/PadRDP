import Combine
import SwiftUI
import UIKit

@main
struct PadRDPApp: App {
    @StateObject private var sessionController = RemoteSessionController()

    var body: some Scene {
        WindowGroup {
            ContentView(controller: sessionController)
                .preferredColorScheme(.dark)
                .modifier(SessionLifecycle(controller: sessionController))
        }
    }
}

/// Observe the guest window's phase and handle app-level interruptions in a container host.
private struct SessionLifecycle: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    let controller: RemoteSessionController

    func body(content: Content) -> some View {
        content
            .onChange(of: scenePhase, initial: true) { _, phase in
                controller.setSessionActive(phase == .active)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                controller.setSessionActive(false)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                controller.setSessionActive(true)
            }
    }
}
