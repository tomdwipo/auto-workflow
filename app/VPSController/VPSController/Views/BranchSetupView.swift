import SwiftUI

enum BranchSetupMode {
    case trd
    case plan
}

struct BranchSetupView: View {
    let ssh: SSHService
    let mode: BranchSetupMode

    @State private var baseBranch = "develop"
    @State private var newBranch = ""
    @State private var isChecking = false
    @State private var error: String?
    @State private var navigateToChat = false
    @State private var branches: [String] = []
    @State private var currentBranch: String = ""
    @State private var isLoadingBranches = false
    @State private var hasSavedSession = false
    @State private var savedSessionInfo: String = ""

    private var repoDir: String { AppConfig.shared.repoDir }
    private let baseBranches = ["develop", "master", "main", "regress", "staging"]

    init(ssh: SSHService, mode: BranchSetupMode = .trd) {
        self.ssh = ssh
        self.mode = mode
    }

    var body: some View {
        Form {
            branchSection
            if let error { errorSection(error) }
            resumeSessionSection
            existingBranchesSection
        }
        .navigationTitle(mode == .trd ? "New TRD Branch" : "New Feature Branch")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if isChecking {
                    ProgressView()
                } else {
                    Button("Start") { Task { await checkout() } }
                        .fontWeight(.semibold)
                        .disabled(!canStart)
                }
            }
        }
        .task {
            let sessionMode = mode == .plan ? "plan" : "trd"
            if let saved = ChatSession.load(mode: sessionMode) {
                hasSavedSession = true
                let ago = RelativeDateTimeFormatter()
                ago.unitsStyle = .short
                let branch = saved.newBranch.isEmpty ? saved.baseBranch : saved.newBranch
                savedSessionInfo = "\(branch) · \(saved.messages.count) msgs · \(ago.localizedString(for: saved.savedAt, relativeTo: Date()))"
            }
            await fetchBranches()
        }
        .navigationDestination(isPresented: $navigateToChat) {
            if mode == .plan {
                PlanChatView(
                    vm: PlanChatViewModel(
                        ssh: ssh,
                        baseBranch: baseBranch,
                        newBranch: newBranch
                    )
                )
            } else {
                TRDChatView(
                    vm: TRDChatViewModel(
                        ssh: ssh,
                        baseBranch: baseBranch,
                        newBranch: newBranch
                    )
                )
            }
        }
    }

    // MARK: - Branch Setup Form

    private var branchSection: some View {
        Section {
            TextField("Base branch", text: $baseBranch)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .disabled(isChecking)

            TextField("New branch name (optional)", text: $newBranch)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .disabled(isChecking)
        } header: {
            Text("Branch Setup")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if newBranch.trimmingCharacters(in: .whitespaces).isEmpty {
                    Text("Leave empty to use base branch directly")
                        .font(.caption)
                } else {
                    Text("Creates: git checkout -b \(newBranch) origin/\(baseBranch.isEmpty ? "develop" : baseBranch)")
                        .font(.caption)
                }
                Text("If branch exists, switches to it instead.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    // MARK: - Resume Session

    @ViewBuilder
    private var resumeSessionSection: some View {
        if hasSavedSession {
            Section {
                Button {
                    if let saved = ChatSession.load(mode: mode == .plan ? "plan" : "trd") {
                        baseBranch = saved.baseBranch
                        newBranch = saved.newBranch
                    }
                    navigateToChat = true
                } label: {
                    HStack {
                        Image(systemName: "arrow.counterclockwise.circle.fill")
                            .foregroundStyle(.orange)
                            .font(.title3)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Resume last session")
                                .font(.subheadline)
                                .fontWeight(.medium)
                            Text(savedSessionInfo)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                }
                .disabled(isChecking)
            } header: {
                Text("Saved Session")
            }
        }
    }

    // MARK: - Existing Branches

    private var existingBranchesSection: some View {
        Section {
            if isLoadingBranches {
                HStack {
                    ProgressView().scaleEffect(0.8)
                    Text("Loading branches...")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else if branches.isEmpty && currentBranch.isEmpty {
                Text("No branches found")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                if !currentBranch.isEmpty {
                    Button {
                        baseBranch = currentBranch
                        newBranch = ""
                        Task { await checkout() }
                    } label: {
                        HStack {
                            Image(systemName: "arrow.right.circle.fill")
                                .foregroundStyle(.green)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Use current branch")
                                    .font(.subheadline)
                                    .fontWeight(.medium)
                                Text(currentBranch)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                    }
                    .disabled(isChecking)
                }

                ForEach(branches.filter { $0 != currentBranch }, id: \.self) { branch in
                    Button {
                        newBranch = branch
                        baseBranch = branch
                        Task { await checkout() }
                    } label: {
                        HStack {
                            Image(systemName: "arrow.triangle.branch")
                                .foregroundStyle(.blue)
                            Text(branch)
                                .font(.subheadline)
                            Spacer()
                        }
                    }
                    .disabled(isChecking)
                }
            }
        } header: {
            Text("Existing Branches")
        } footer: {
            Text("Tap to switch and start immediately")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    private func errorSection(_ message: String) -> some View {
        Section {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.red)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    // MARK: - Logic

    private var canStart: Bool {
        !baseBranch.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func fetchBranches() async {
        isLoadingBranches = true
        print("[BranchSetup] Fetching branches from VPS")

        do {
            let head = try await ssh.run("cd \(repoDir) && git rev-parse --abbrev-ref HEAD 2>&1")
            currentBranch = head.trimmingCharacters(in: .whitespacesAndNewlines)
            print("[BranchSetup] Current branch: \(currentBranch)")

            let output = try await ssh.run("cd \(repoDir) && git branch --sort=-committerdate --format='%(refname:short)' 2>&1")
            let allBranches = output
                .components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }

            branches = allBranches.filter { branch in
                !baseBranches.contains(branch)
            }
            print("[BranchSetup] Found \(branches.count) feature branches")
        } catch {
            print("[BranchSetup] Failed to fetch branches: \(error)")
        }

        isLoadingBranches = false
    }

    private func checkout() async {
        error = nil
        isChecking = true
        let base = baseBranch.trimmingCharacters(in: .whitespaces)
        let new = newBranch.trimmingCharacters(in: .whitespaces)

        print("[BranchSetup] Starting checkout: base=\(base) new=\(new)")

        do {
            let isCurrentBranch = (new.isEmpty && base == currentBranch) ||
                                  (new == currentBranch)
            if !isCurrentBranch {
                _ = try await ssh.run("cd \(repoDir) && git fetch origin 2>&1")
            }

            if new.isEmpty {
                if base == currentBranch {
                    print("[BranchSetup] Already on \(base), skipping checkout")
                } else {
                    _ = try await ssh.run("cd \(repoDir) && git checkout \(base) 2>&1 || git checkout origin/\(base) 2>&1")
                    print("[BranchSetup] Switched to base branch: \(base)")
                }
            } else if new == base {
                if new == currentBranch {
                    print("[BranchSetup] Already on \(new), skipping checkout")
                } else {
                    _ = try await ssh.run("cd \(repoDir) && git checkout \(new) 2>&1")
                    print("[BranchSetup] Switched to existing branch: \(new)")
                }
            } else {
                let createResult = try? await ssh.run("cd \(repoDir) && git checkout -b \(new) origin/\(base) 2>&1")
                if createResult != nil {
                    print("[BranchSetup] Created new branch: \(new)")
                } else {
                    _ = try await ssh.run("cd \(repoDir) && git checkout \(new) 2>&1")
                    print("[BranchSetup] Switched to existing branch: \(new)")
                }
            }

            isChecking = false
            navigateToChat = true
        } catch {
            self.error = error.localizedDescription
            isChecking = false
            print("[BranchSetup] Checkout failed: \(error)")
        }
    }
}
