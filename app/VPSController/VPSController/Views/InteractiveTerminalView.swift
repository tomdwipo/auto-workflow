import SwiftUI

struct InteractiveTerminalView: View {
    let ssh: SSHService

    var body: some View {
        SwiftTerminalContainer(ssh: ssh)
            .ignoresSafeArea(.all)
            .background(Color.black)
            .navigationTitle("Interactive Terminal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.black, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
    }
}

struct SwiftTerminalContainer: UIViewControllerRepresentable {
    let ssh: SSHService

    func makeUIViewController(context: Context) -> SwiftTerminalViewController {
        SwiftTerminalViewController(ssh: ssh)
    }

    func updateUIViewController(_ vc: SwiftTerminalViewController, context: Context) {}
}
