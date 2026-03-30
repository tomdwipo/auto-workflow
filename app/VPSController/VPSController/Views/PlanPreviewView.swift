import SwiftUI

struct PlanPreviewView: View {
    @Bindable var vm: PlanChatViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var featureName: String = ""
    @State private var showSaveDialog = false

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(vm.planContent.isEmpty
                     ? "No plan content yet. Keep chatting with Claude."
                     : vm.planContent)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle("Plan Preview")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Back") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            dismiss()
                            Task { await vm.requestFullPlan() }
                        } label: {
                            Label("Regenerate Plan", systemImage: "arrow.clockwise")
                        }
                        Button {
                            showSaveDialog = true
                        } label: {
                            Label("Approve & Save", systemImage: "checkmark.circle")
                        }
                        .disabled(vm.planContent.isEmpty)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
            .alert("Save Plan", isPresented: $showSaveDialog) {
                TextField("Feature name (kebab-case)", text: $featureName)
                Button("Save") {
                    Task { await vm.savePlan(featureName: featureName) }
                    dismiss()
                }
                .disabled(featureName.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Saved to .docs/YYYY/MM/DD/\n{name}-implementation-plan.md")
            }
        }
    }
}
