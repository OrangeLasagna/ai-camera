import SwiftUI

@main
struct AlphaApp: App {
    @State private var model = AppModel()
    /// Unit tests launch the app as their host: skip the camera so tests run on the simulator.
    private let testing = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    var body: some Scene {
        WindowGroup {
            if testing {
                Text("Alpha tests")
            } else {
                CameraScreen(model: model)
            }
        }
    }
}
