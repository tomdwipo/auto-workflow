import SwiftUI

struct SettingsView: View {
    var onSaved: (() -> Void)?
    var ssh: SSHService?

    @State private var host: String = ""
    @State private var user: String = ""
    @State private var sshKey: String = ""
    @State private var showPassword = false
    @State private var showSaved = false
    @State private var isAutoDetecting = false
    @Environment(\.dismiss) private var dismiss

    @State private var projectPath: String = ""
    @State private var jiraSiteUrl: String = ""
    @State private var jiraProjectKey: String = ""
    @State private var jiraBoardId: String = ""
    @State private var jiraAccountId: String = ""
    @State private var gitAuthorName: String = ""
    @State private var gitAuthorEmail: String = ""

    var body: some View {
        Form {
            Section("VPS Connection") {
                LabeledContent("Host") {
                    TextField("192.168.1.100", text: $host)
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.numbersAndPunctuation)
                }
                LabeledContent("Port") {
                    Text("22")
                        .foregroundStyle(.secondary)
                }
                LabeledContent("User") {
                    TextField("developer", text: $user)
                        .multilineTextAlignment(.trailing)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
            }

            Section {
                HStack {
                    if showPassword {
                        TextField("Password or SSH key", text: $sshKey, axis: .vertical)
                            .font(.system(.caption2, design: .monospaced))
                            .lineLimit(1...10)
                    } else {
                        SecureField("Password or SSH key", text: $sshKey)
                            .font(.system(.caption2, design: .monospaced))
                    }
                    Button { showPassword.toggle() } label: {
                        Image(systemName: showPassword ? "eye.slash" : "eye")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            } header: {
                Text("SSH Private Key or Password")
            } footer: {
                Text("Paste your SSH private key (id_ed25519) or VPS password")
            }

            Section {
                LabeledContent("Project Path") {
                    TextField("~/projects/my-app", text: $projectPath)
                        .multilineTextAlignment(.trailing)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
                LabeledContent("Jira Site URL") {
                    TextField("https://site.atlassian.net", text: $jiraSiteUrl)
                        .multilineTextAlignment(.trailing)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                }
                LabeledContent("Project Key") {
                    TextField("PROJ", text: $jiraProjectKey)
                        .multilineTextAlignment(.trailing)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.characters)
                }
                LabeledContent("Board ID") {
                    TextField("123", text: $jiraBoardId)
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.numberPad)
                }
                LabeledContent("Account ID") {
                    TextField("Jira account ID", text: $jiraAccountId)
                        .multilineTextAlignment(.trailing)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .font(.system(.caption2, design: .monospaced))
                }
                LabeledContent("Git Author") {
                    TextField("Your Name", text: $gitAuthorName)
                        .multilineTextAlignment(.trailing)
                }
                LabeledContent("Git Email") {
                    TextField("dev@company.com", text: $gitAuthorEmail)
                        .multilineTextAlignment(.trailing)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .keyboardType(.emailAddress)
                }

                if ssh != nil {
                    Button {
                        Task { await autoDetectFromVPS() }
                    } label: {
                        HStack {
                            if isAutoDetecting {
                                ProgressView()
                                    .controlSize(.small)
                                Text("Detecting...")
                            } else {
                                Image(systemName: "arrow.down.circle")
                                Text("Auto-detect from VPS Config")
                            }
                        }
                    }
                    .disabled(isAutoDetecting)
                }
            } header: {
                Text("Project Settings")
            } footer: {
                Text("Required for TRD builder, Plan feature, and Jira task creation. Tap 'Auto-detect' to pull from VPS workflow-config.yaml.")
            }

            Section {
                Button {
                    KeychainService.saveSSHKey(sshKey)
                    KeychainService.saveHost(host)
                    KeychainService.saveUser(user)

                    let config = AppConfig.shared
                    config.projectPath = projectPath
                    config.jiraSiteUrl = jiraSiteUrl
                    config.jiraProjectKey = jiraProjectKey
                    config.jiraBoardId = jiraBoardId
                    config.jiraAccountId = jiraAccountId
                    config.gitAuthorName = gitAuthorName
                    config.gitAuthorEmail = gitAuthorEmail

                    showSaved = true
                    print("[Settings] Saved all config")
                } label: {
                    HStack {
                        Spacer()
                        Text("Save & Connect")
                            .fontWeight(.semibold)
                        Spacer()
                    }
                }
                .disabled(sshKey.isEmpty)
            }
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if onSaved == nil {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .alert("Saved", isPresented: $showSaved) {
            Button("OK") {
                onSaved?()
            }
        } message: {
            Text("Credentials stored in Keychain. Connecting...")
        }
        .onAppear {
            host = KeychainService.getHost() ?? ""
            user = KeychainService.getUser() ?? ""
            sshKey = KeychainService.getSSHKey() ?? ""

            let config = AppConfig.shared
            projectPath = config.projectPath
            jiraSiteUrl = config.jiraSiteUrl
            jiraProjectKey = config.jiraProjectKey
            jiraBoardId = config.jiraBoardId
            jiraAccountId = config.jiraAccountId
            gitAuthorName = config.gitAuthorName
            gitAuthorEmail = config.gitAuthorEmail
        }
    }

    private func autoDetectFromVPS() async {
        guard let ssh else { return }
        isAutoDetecting = true
        print("[Settings] Auto-detecting config from VPS")

        await AppConfig.shared.loadFromVPS(ssh: ssh)

        await MainActor.run {
            let config = AppConfig.shared
            projectPath = config.projectPath
            jiraSiteUrl = config.jiraSiteUrl
            jiraProjectKey = config.jiraProjectKey
            gitAuthorName = config.gitAuthorName
            gitAuthorEmail = config.gitAuthorEmail
            isAutoDetecting = false
            print("[Settings] Auto-detect complete")
        }
    }
}
