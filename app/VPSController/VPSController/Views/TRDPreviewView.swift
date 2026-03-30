import SwiftUI

struct TRDPreviewView: View {
    @Bindable var vm: TRDChatViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var featureName: String = ""
    @State private var showSaveDialog = false

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(vm.trdContent.isEmpty
                     ? "No TRD content yet. Keep chatting with Claude."
                     : vm.trdContent)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle("TRD Preview")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Back") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            dismiss()
                            Task { await vm.requestFullTRD() }
                        } label: {
                            Label("Regenerate Full TRD", systemImage: "arrow.clockwise")
                        }
                        Button {
                            showSaveDialog = true
                        } label: {
                            Label("Approve & Save", systemImage: "checkmark.circle")
                        }
                        .disabled(vm.trdContent.isEmpty)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
            .alert("Save TRD", isPresented: $showSaveDialog) {
                TextField("Feature name (kebab-case)", text: $featureName)
                Button("Save") {
                    Task { await vm.saveTRD(featureName: featureName) }
                    dismiss()
                }
                .disabled(featureName.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("File will be saved as:\n.docs/trd/TRD-{name}.md")
            }
        }
    }
}
