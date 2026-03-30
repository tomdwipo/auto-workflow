import Foundation

@Observable
class AppConfig {
    static let shared = AppConfig()

    var host: String { KeychainService.getHost() ?? "" }
    var user: String { KeychainService.getUser() ?? "" }
    var sshKey: String { KeychainService.getSSHKey() ?? "" }

    var projectPath: String {
        get { UserDefaults.standard.string(forKey: "config.projectPath") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "config.projectPath") }
    }

    var jiraSiteUrl: String {
        get { UserDefaults.standard.string(forKey: "config.jiraSiteUrl") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "config.jiraSiteUrl") }
    }

    var jiraProjectKey: String {
        get { UserDefaults.standard.string(forKey: "config.jiraProjectKey") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "config.jiraProjectKey") }
    }

    var jiraBoardId: String {
        get { UserDefaults.standard.string(forKey: "config.jiraBoardId") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "config.jiraBoardId") }
    }

    var jiraAccountId: String {
        get { UserDefaults.standard.string(forKey: "config.jiraAccountId") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "config.jiraAccountId") }
    }

    var gitAuthorName: String {
        get { UserDefaults.standard.string(forKey: "config.gitAuthorName") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "config.gitAuthorName") }
    }

    var gitAuthorEmail: String {
        get { UserDefaults.standard.string(forKey: "config.gitAuthorEmail") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "config.gitAuthorEmail") }
    }

    var repoDir: String {
        projectPath.isEmpty ? "~/projects" : projectPath
    }

    var claudeCmd: String {
        "cd \(repoDir) && claude -p"
    }

    var jiraBoardUrl: String {
        guard !jiraSiteUrl.isEmpty, !jiraProjectKey.isEmpty, !jiraBoardId.isEmpty else { return "" }
        return "\(jiraSiteUrl)/jira/software/c/projects/\(jiraProjectKey)/boards/\(jiraBoardId)/backlog?assignee=\(jiraAccountId)&epics=visible"
    }

    var gitAuthor: String {
        guard !gitAuthorName.isEmpty, !gitAuthorEmail.isEmpty else { return "" }
        return "\(gitAuthorName) <\(gitAuthorEmail)>"
    }

    var isProjectConfigured: Bool {
        !projectPath.isEmpty && !jiraProjectKey.isEmpty
    }

    func loadFromVPS(ssh: SSHService) async {
        print("[AppConfig] Loading config from VPS workflow-config.yaml")
        do {
            let yaml = try await ssh.run("cat ~/.claude/workflow-config.yaml 2>/dev/null")
            parseYaml(yaml)
            print("[AppConfig] Config loaded from VPS")
        } catch {
            print("[AppConfig] Failed to load from VPS: \(error)")
        }
    }

    private func parseYaml(_ yaml: String) {
        let lines = yaml.components(separatedBy: "\n")
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("dir:") {
                let val = extractYamlValue(trimmed)
                if !val.isEmpty { projectPath = val.replacingOccurrences(of: "$HOME", with: "~") }
            } else if trimmed.hasPrefix("project_key:") {
                let val = extractYamlValue(trimmed)
                if !val.isEmpty { jiraProjectKey = val }
            } else if trimmed.hasPrefix("author_name:") {
                let val = extractYamlValue(trimmed)
                if !val.isEmpty { gitAuthorName = val }
            } else if trimmed.hasPrefix("author_email:") {
                let val = extractYamlValue(trimmed)
                if !val.isEmpty { gitAuthorEmail = val }
            } else if trimmed.hasPrefix("assignee:") {
                let val = extractYamlValue(trimmed)
                if !val.isEmpty && gitAuthorEmail.isEmpty { gitAuthorEmail = val }
            }
        }
    }

    private func extractYamlValue(_ line: String) -> String {
        guard let colonIdx = line.firstIndex(of: ":") else { return "" }
        let value = line[line.index(after: colonIdx)...]
            .trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        return value
    }
}
