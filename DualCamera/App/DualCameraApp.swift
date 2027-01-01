import SwiftUI

@main
struct DualCameraApp: App {
    var body: some Scene {
        WindowGroup {
            CameraView()
                .environment(\.layoutDirection, .rightToLeft)
                .preferredColorScheme(.dark)
        }
    }
}
