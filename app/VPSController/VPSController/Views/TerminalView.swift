import SwiftUI

struct TerminalView: View {
    @State var vm: TerminalViewModel
    @FocusState private var inputFocused: Bool
    @State private var showClaudePrompt = false
    @State private var claudePromptText = ""

    var body: some View {
        VStack(spacing: 0) {
            modeBar
            quickButtons
            Divider()
            scrollback
            Divider()
            inputBar
        }
        .background(Color.black)
        .navigationTitle("Terminal")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Clear") { vm.clear() }
                    .foregroundStyle(.red)
            }
        }
        .toolbarBackground(Color.black, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .onChange(of: vm.showClaudePromptForCommand) {
            if vm.showClaudePromptForCommand != nil {
                showClaudePrompt = true
            }
        }
    }

    private var modeBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 4) {
                Circle()
                    .fill(vm.mode == .shell ? .green : .gray)
                    .frame(width: 8, height: 8)
                Text(vm.mode.rawValue.uppercased())
                    .font(.system(.caption2, design: .monospaced))
                    .fontWeight(.bold)
                    .foregroundStyle(vm.mode == .shell ? .green : .gray)
            }

            Spacer()

            if vm.canUseShell {
                if vm.mode == .shell {
                    Button {
                        vm.stopShell()
                    } label: {
                        Text("Exit Shell")
                            .font(.caption2)
                            .fontWeight(.medium)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(.red.opacity(0.3))
                            .clipShape(Capsule())
                    }
                    .tint(.red)

                    Button {
                        Task { await vm.sendInterrupt() }
                    } label: {
                        Text("Ctrl+C")
                            .font(.caption2)
                            .fontWeight(.medium)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(.orange.opacity(0.3))
                            .clipShape(Capsule())
                    }
                    .tint(.orange)
                } else {
                    Button {
                        vm.startShell()
                    } label: {
                        Text("Start Shell")
                            .font(.caption2)
                            .fontWeight(.medium)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(.green.opacity(0.3))
                            .clipShape(Capsule())
                    }
                    .tint(.green)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.black)
    }

    private var quickButtons: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(TerminalViewModel.quickCommands, id: \.0) { name, cmd in
                    Button {
                        if cmd == "__claude_prompt__" {
                            showClaudePrompt = true
                        } else {
                            Task {
                                if vm.mode == .shell {
                                    await vm.execute(cmd)
                                } else {
                                    let previousMode = vm.mode
                                    vm.mode = .exec
                                    await vm.execute(cmd)
                                    vm.mode = previousMode
                                }
                            }
                        }
                    } label: {
                        Text(name)
                            .font(.caption)
                            .fontWeight(.medium)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(name == "Claude" ? .purple.opacity(0.3) : .gray.opacity(0.2))
                            .clipShape(Capsule())
                    }
                    .tint(name == "Claude" ? .purple : .green)
                    .disabled(vm.isRunning && vm.mode != .shell)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(Color.black)
        .sheet(isPresented: $showClaudePrompt) {
            claudePromptSheet
        }
    }

    private var scrollback: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(vm.entries) { entry in
                        Text(entry.text)
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(colorFor(entry.type))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(entry.id)
                    }
                    if vm.isRunning && vm.mode != .shell {
                        HStack(spacing: 4) {
                            ProgressView()
                                .scaleEffect(0.5)
                                .tint(.gray)
                            Text("running...")
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.gray)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .onChange(of: vm.entries.count) {
                if let last = vm.entries.last {
                    withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
        }
        .background(Color.black)
    }

    private var inputBar: some View {
        HStack(spacing: 8) {
            Text(vm.mode == .shell ? ">" : "$")
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(vm.mode == .shell ? .cyan : .green)

            TextField(
                vm.mode == .shell ? "shell input..." : "command...",
                text: $vm.currentCommand
            )
            .font(.system(.body, design: .monospaced))
            .foregroundStyle(.white)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .focused($inputFocused)
            .onSubmit { Task { await vm.execute() } }

            Button { vm.previousCommand() } label: {
                Image(systemName: "chevron.up")
            }
            .tint(.gray)

            Button { vm.nextCommand() } label: {
                Image(systemName: "chevron.down")
            }
            .tint(.gray)

            Button {
                Task { await vm.execute() }
            } label: {
                Image(systemName: vm.mode == .shell ? "return" : "play.fill")
                    .foregroundStyle(vm.mode == .shell ? .cyan : .green)
            }
            .disabled(vm.currentCommand.isEmpty)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color(.systemGray6).opacity(0.15))
    }

    private var claudePromptSheet: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Text("What should Claude do?")
                    .font(.headline)

                TextEditor(text: $claudePromptText)
                    .font(.system(.body, design: .monospaced))
                    .frame(minHeight: 120)
                    .padding(8)
                    .background(Color(.systemGray6))
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                Text("Runs: claude -p \"your prompt\" in current directory")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer()
            }
            .padding()
            .navigationTitle("Claude Prompt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        showClaudePrompt = false
                        claudePromptText = ""
                        vm.showClaudePromptForCommand = nil
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Run") {
                        let prompt = claudePromptText
                        claudePromptText = ""
                        showClaudePrompt = false
                        vm.showClaudePromptForCommand = nil
                        Task {
                            await vm.runClaudePrompt(prompt)
                        }
                    }
                    .disabled(claudePromptText.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func colorFor(_ type: TerminalEntry.EntryType) -> Color {
        switch type {
        case .command: .green
        case .output: .white
        case .error: .red
        case .system: .cyan
        }
    }
}
