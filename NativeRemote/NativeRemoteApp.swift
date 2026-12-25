import SwiftUI

@main
struct NativeRemoteApp: App {
    @StateObject private var model = RemoteSessionModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RemoteRootView(model: model)
                .onChange(of: scenePhase) { _, phase in
                    switch phase {
                    case .active:
                        model.activate()
                    case .background:
                        model.deactivate()
                    default:
                        break
                    }
                }
        }
    }
}
