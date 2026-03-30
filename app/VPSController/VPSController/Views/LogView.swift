import SwiftUI

struct LogView: View {
    let vm: DashboardViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                if vm.logs.isEmpty {
                    ContentUnavailableView(
                        "No Logs",
                        systemImage: "doc.text",
                        description: Text("Pull to refresh")
                    )
                } else {
                    Text(vm.logs)
                        .font(.system(.caption2, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .textSelection(.enabled)
                        .id("bottom")
                }
            }
            .onChange(of: vm.logs) {
                withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
        .navigationTitle("Logs")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Done") { dismiss() }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { Task { await vm.fetchLogs() } } label: {
                    Image(systemName: "arrow.clockwise")
                }
            }
        }
        .task { await vm.fetchLogs() }
    }
}
