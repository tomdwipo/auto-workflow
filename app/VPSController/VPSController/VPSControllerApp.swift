import SwiftUI

@main
struct VPSControllerApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

struct ContentView: View {
    @State private var hasSSHKey = KeychainService.getSSHKey() != nil

    var body: some View {
        if hasSSHKey {
            DashboardView()
        } else {
            SettingsView(onSaved: { hasSSHKey = true })
        }
    }
}
