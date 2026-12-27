import AVFAudio
import Combine
import PadRDPCore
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
                switch phase {
                case .active: controller.setSessionActivity(.active)
                case .background: controller.setSessionActivity(.background)
                case .inactive: controller.setSessionActivity(.inactive)
                @unknown default: controller.setSessionActivity(.inactive)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
                .receive(on: DispatchQueue.main)) { notification in
                controller.microphone.interruption(notification)
            }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
                .receive(on: DispatchQueue.main)) { _ in
                controller.microphone.routeChanged()
            }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.mediaServicesWereResetNotification)
                .receive(on: DispatchQueue.main)) { _ in
                controller.microphone.routeChanged(reset: true)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                controller.setSessionActivity(.inactive)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
                controller.setSessionActivity(.background)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                controller.setSessionActivity(.active)
            }
    }
}
