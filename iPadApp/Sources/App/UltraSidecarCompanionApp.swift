import SwiftUI

@main
struct UltraSidecarCompanionApp: App {
    @StateObject private var client = MacCompanionClient()

    var body: some Scene {
        WindowGroup {
            ContentView(client: client)
                .task {
                    client.start()
                }
        }
    }
}
