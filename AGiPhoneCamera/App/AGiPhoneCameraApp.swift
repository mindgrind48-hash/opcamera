import SwiftUI

@main
struct AGiPhoneCameraApp: App {
    @StateObject private var appState = AppState()

    var body: some Scene {
        WindowGroup {
            CameraView()
                .environmentObject(appState)
                .environmentObject(appState.settings)
                .environmentObject(appState.camera)
                .preferredColorScheme(.dark)
                .statusBarHidden(true)
        }
    }
}
