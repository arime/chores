import SwiftUI
import ChoresCore

@main
struct ChoresApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var environment = AppEnvironment.live()

    var body: some Scene {
        WindowGroup {
            RootView(environment: environment)
                .onAppear {
                    let registrar = environment.pushRegistrar
                    delegate.onDeviceToken = { token in
                        Task { await registrar.tokenDidArrive(token) }
                    }
                }
        }
    }
}
