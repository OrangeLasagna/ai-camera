import SwiftUI

@main
struct AlphaApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            CameraScreen(model: model)
        }
    }
}
