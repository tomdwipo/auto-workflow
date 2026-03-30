import Foundation

@Observable
class TerminalViewModel {
    var entries: [TerminalEntry] = []
    var currentCommand: String = ""
    var isRunning = false
    var mode: TerminalMode = .exec
    var canUseShell: Bool = false

    let ssh: SSHService
    private var commandHistory: [String] = []
    private var historyIndex: Int = -1
    private var streamTask: Task<Void, Never>?
    private var workingDirectory: String = "~"

    private static let interactiveCommands = [
        "vim", "vi", "nano", "htop", "top", "less", "more", "ssh", "python3", "python", "node"
    ]

    var showClaudePromptForCommand: String?

    static let quickCommands = [
        ("Status", "bash ~/w tickets"),
        ("Logs", "bash ~/w log 20"),
        ("JSON", "bash ~/w s"),
        ("Trigger", "bash ~/w run"),
        ("Enable", "bash ~/w on"),
        ("Disable", "bash ~/w off"),
        ("Claude", "__claude_prompt__"),
    ]

    init(ssh: SSHService) {
        self.ssh = ssh

        if #available(iOS 18.0, *) {
            canUseShell = true
        }

        entries.append(TerminalEntry("Connected to \(ssh.host)", type: .output))
        entries.append(TerminalEntry(
            canUseShell
                ? "Type a command, tap a quick button, or start Shell mode."
                : "Type a command or tap a quick button. (Shell mode requires iOS 18+)",
            type: .system
        ))
    }

    // MARK: - Execute

    func execute(_ command: String? = nil) async {
        let cmd = command ?? currentCommand
        guard !cmd.trimmingCharacters(in: .whitespaces).isEmpty else { return }

        currentCommand = ""
        commandHistory.append(cmd)
        historyIndex = commandHistory.count

        switch mode {
        case .exec:
            if isClaudeInteractive(cmd) {
                entries.append(TerminalEntry("tommy@vps:\(shortDir)$ \(cmd)", type: .command))
                entries.append(TerminalEntry("Claude Code TUI can't render here. Use claude -p (pipe mode) instead.", type: .system))
                showClaudePromptForCommand = cmd
            } else if needsInteractiveShell(cmd) {
                if canUseShell {
                    entries.append(TerminalEntry("tommy@vps:\(shortDir)$ \(cmd)", type: .command))
                    entries.append(TerminalEntry("'\(baseCommand(cmd))' needs interactive shell. Auto-starting Shell mode...", type: .system))
                    startShell()
                    try? await Task.sleep(for: .seconds(1))
                    await sendToShell(cmd)
                } else {
                    entries.append(TerminalEntry("tommy@vps:\(shortDir)$ \(cmd)", type: .command))
                    entries.append(TerminalEntry("'\(baseCommand(cmd))' requires Shell mode (iOS 18+).", type: .error))
                }
            } else if isCdCommand(cmd) {
                await executeCd(cmd)
            } else {
                await executeExec(cmd)
            }
        case .stream:
            await executeStream(cmd)
        case .shell:
            await sendToShell(cmd)
        }
    }

    // MARK: - Exec Mode

    private func executeExec(_ cmd: String) async {
        entries.append(TerminalEntry("tommy@vps:\(shortDir)$ \(cmd)", type: .command))
        isRunning = true
        let fullCmd = prependCd(cmd)
        print("[TerminalVM] Exec: \(fullCmd)")

        do {
            let output = try await ssh.run(fullCmd)
            let lines = output.components(separatedBy: "\n")
            for line in lines {
                entries.append(TerminalEntry(line))
            }
        } catch {
            entries.append(TerminalEntry("Error: \(error.localizedDescription)", type: .error))
        }

        isRunning = false
    }

    // MARK: - CD Tracking

    private func executeCd(_ cmd: String) async {
        entries.append(TerminalEntry("tommy@vps:\(shortDir)$ \(cmd)", type: .command))
        isRunning = true

        let target = String(cmd.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        let resolveCmd: String
        if target.isEmpty || target == "~" {
            resolveCmd = "echo ~"
        } else if target.hasPrefix("/") {
            resolveCmd = "cd \(target) && pwd"
        } else {
            resolveCmd = "cd \(workingDirectory)/\(target) && pwd"
        }

        print("[TerminalVM] CD resolve: \(resolveCmd)")

        do {
            let output = try await ssh.run(resolveCmd)
            let resolved = output.trimmingCharacters(in: .whitespacesAndNewlines)
            if !resolved.isEmpty {
                workingDirectory = resolved
                print("[TerminalVM] Working directory: \(workingDirectory)")
            }
        } catch {
            entries.append(TerminalEntry("cd: no such directory: \(target)", type: .error))
        }

        isRunning = false
    }

    private func prependCd(_ cmd: String) -> String {
        if workingDirectory == "~" {
            return cmd
        }
        return "cd \(workingDirectory) && \(cmd)"
    }

    private var shortDir: String {
        if workingDirectory == "~" { return "~" }
        let home = "/home/tommy"
        if workingDirectory == home { return "~" }
        if workingDirectory.hasPrefix(home + "/") {
            return "~/" + workingDirectory.dropFirst(home.count + 1)
        }
        return workingDirectory
    }

    // MARK: - Stream Mode

    private func executeStream(_ cmd: String) async {
        entries.append(TerminalEntry("tommy@vps:\(shortDir)$ \(cmd)", type: .command))
        isRunning = true
        let fullCmd = prependCd(cmd)
        print("[TerminalVM] Stream: \(fullCmd)")

        do {
            try await ssh.runStream(fullCmd) { [weak self] text in
                Task { @MainActor in
                    let lines = text.components(separatedBy: "\n")
                    for line in lines where !line.isEmpty {
                        self?.entries.append(TerminalEntry(line))
                    }
                }
            }
        } catch {
            await MainActor.run {
                entries.append(TerminalEntry("Error: \(error.localizedDescription)", type: .error))
            }
        }

        isRunning = false
    }

    // MARK: - Shell Mode

    func startShell() {
        guard canUseShell else {
            entries.append(TerminalEntry("Shell mode requires iOS 18+", type: .error))
            return
        }

        if #available(iOS 18.0, *) {
            mode = .shell
            isRunning = true
            entries.append(TerminalEntry("Starting interactive shell...", type: .system))
            print("[TerminalVM] Starting shell mode")

            streamTask = Task { [weak self] in
                guard let self else { return }
                do {
                    try await ssh.openShell(
                        onOutput: { [weak self] text in
                            Task { @MainActor in
                                let cleaned = self?.stripAnsiCodes(text) ?? text
                                let lines = cleaned.components(separatedBy: "\n")
                                for line in lines where !line.isEmpty {
                                    self?.entries.append(TerminalEntry(line))
                                }
                            }
                        },
                        onExit: { [weak self] in
                            Task { @MainActor in
                                self?.mode = .exec
                                self?.isRunning = false
                                self?.entries.append(TerminalEntry("Shell session ended.", type: .system))
                                print("[TerminalVM] Shell exited")
                            }
                        }
                    )
                } catch {
                    await MainActor.run {
                        self.mode = .exec
                        self.isRunning = false
                        self.entries.append(TerminalEntry("Shell error: \(error.localizedDescription)", type: .error))
                        print("[TerminalVM] Shell error: \(error)")
                    }
                }
            }
        }
    }

    private func sendToShell(_ cmd: String) async {
        guard #available(iOS 18.0, *) else { return }
        print("[TerminalVM] Shell input: \(cmd)")

        do {
            try await ssh.sendInput(cmd + "\n")
        } catch {
            entries.append(TerminalEntry("Send error: \(error.localizedDescription)", type: .error))
        }
    }

    func stopShell() {
        streamTask?.cancel()
        streamTask = nil
        ssh.closeShell()
        mode = .exec
        isRunning = false
        entries.append(TerminalEntry("Shell session stopped.", type: .system))
        print("[TerminalVM] Shell stopped by user")
    }

    func sendInterrupt() async {
        guard mode == .shell, #available(iOS 18.0, *) else { return }
        do {
            try await ssh.sendInput("\u{03}")
            print("[TerminalVM] Sent Ctrl+C")
        } catch {
            entries.append(TerminalEntry("Interrupt failed: \(error.localizedDescription)", type: .error))
        }
    }

    // MARK: - Helpers

    func runClaudePrompt(_ prompt: String) async {
        let escaped = prompt.replacingOccurrences(of: "'", with: "'\\''")
        let cmd = "claude -p '\(escaped)'"
        let fullCmd = prependCd(cmd)
        entries.append(TerminalEntry("tommy@vps:\(shortDir)$ \(cmd)", type: .command))
        isRunning = true
        print("[TerminalVM] Claude pipe: \(fullCmd)")

        do {
            try await ssh.runStream(fullCmd) { [weak self] text in
                Task { @MainActor in
                    let cleaned = self?.stripAnsiCodes(text) ?? text
                    let lines = cleaned.components(separatedBy: "\n")
                    for line in lines where !line.isEmpty {
                        self?.entries.append(TerminalEntry(line))
                    }
                }
            }
        } catch {
            await MainActor.run {
                entries.append(TerminalEntry("Error: \(error.localizedDescription)", type: .error))
            }
        }

        isRunning = false
    }

    private func isClaudeInteractive(_ cmd: String) -> Bool {
        let trimmed = cmd.trimmingCharacters(in: .whitespaces)
        let base = baseCommand(trimmed)
        guard base == "claude" else { return false }
        return !trimmed.contains(" -p ") && !trimmed.contains(" --print")
    }

    private func isCdCommand(_ cmd: String) -> Bool {
        let trimmed = cmd.trimmingCharacters(in: .whitespaces)
        return trimmed == "cd" || trimmed.hasPrefix("cd ")
    }

    private func needsInteractiveShell(_ cmd: String) -> Bool {
        let base = baseCommand(cmd)
        return Self.interactiveCommands.contains(base)
    }

    private func baseCommand(_ cmd: String) -> String {
        let trimmed = cmd.trimmingCharacters(in: .whitespaces)
        return trimmed.components(separatedBy: " ").first ?? trimmed
    }

    func previousCommand() {
        guard !commandHistory.isEmpty else { return }
        historyIndex = max(0, historyIndex - 1)
        currentCommand = commandHistory[historyIndex]
    }

    func nextCommand() {
        guard !commandHistory.isEmpty else { return }
        historyIndex = min(commandHistory.count, historyIndex + 1)
        currentCommand = historyIndex < commandHistory.count ? commandHistory[historyIndex] : ""
    }

    func clear() {
        entries.removeAll()
        entries.append(TerminalEntry("Screen cleared. Mode: \(mode.rawValue)", type: .system))
    }

    private func stripAnsiCodes(_ text: String) -> String {
        var result = text
        let patterns = [
            "\u{1B}\\[[0-9;?]*[A-Za-z]",       // CSI sequences: ESC[...X (includes DEC private like [?2004h)
            "\u{1B}\\][^\u{07}\u{1B}]*(\u{07}|\u{1B}\\\\)", // OSC sequences: ESC]...BEL or ESC]...ST
            "\u{1B}[()][A-Za-z0-9]",            // Character set selection: ESC(B, ESC)0
            "\u{1B}[=>]",                        // Keypad mode: ESC= ESC>
            "\r",                                // Carriage returns
        ]
        for pattern in patterns {
            result = result.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        return result
    }
}
