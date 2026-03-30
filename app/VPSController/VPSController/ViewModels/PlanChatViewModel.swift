import Foundation
import SwiftUI
import PhotosUI

@Observable
class PlanChatViewModel {
    var messages: [ChatMessage] = []
    var currentInput: String = ""
    var state: ChatState = .idle
    var selectedPhotos: [PhotosPickerItem] = []
    var pendingImages: [ImageAttachment] = []
    var planContent: String = ""
    var showPreview = false

    let ssh: SSHService
    let baseBranch: String
    let newBranch: String
    private let workDir = "/tmp/plan-builder"
    private var conversationHistory: [String] = []

    init(ssh: SSHService, baseBranch: String = "", newBranch: String = "") {
        self.ssh = ssh
        self.baseBranch = baseBranch
        self.newBranch = newBranch

        if let saved = ChatSession.load(mode: "plan") {
            for msg in saved.messages {
                let role: ChatMessage.Role = switch msg.role {
                    case "user": .user
                    case "system": .system
                    default: .assistant
                }
                messages.append(ChatMessage(msg.content, role: role))
            }
            conversationHistory = saved.conversationHistory
            planContent = saved.planContent
            print("[PlanChat] Restored session with \(messages.count) messages")
        } else {
            let branchLine = newBranch.isEmpty
                ? ""
                : "\n\nBranch: `\(newBranch)` (from `\(baseBranch)`)"
            messages.append(ChatMessage(
                "What feature do you want to plan?\(branchLine)\n\nYou can provide:\n- Text description\n- Screenshots/photos\n- Jira ticket link\n- Figma URL\n- Confluence URL\n\nI'll give you implementation options to choose from.",
                role: .assistant
            ))
        }
        print("[PlanChat] Initialized, workDir=\(workDir), branch=\(newBranch)")
    }

    // MARK: - Photo Handling

    func processSelectedPhotos() async {
        for item in selectedPhotos {
            if let data = try? await item.loadTransferable(type: Data.self),
               let uiImage = UIImage(data: data) {
                let attachment = ImageAttachment(image: uiImage, remotePath: nil)
                await MainActor.run { pendingImages.append(attachment) }
                print("[PlanChat] Photo added to pending, total=\(pendingImages.count)")
            }
        }
        await MainActor.run { selectedPhotos = [] }
    }

    private func uploadPendingImages() async -> [String] {
        var remotePaths: [String] = []
        let count = pendingImages.count
        guard count > 0 else { return [] }

        state = .uploading(count)
        print("[PlanChat] Uploading \(count) images to VPS")

        for i in 0..<pendingImages.count {
            pendingImages[i].isUploading = true
            let filename = "photo-\(UUID().uuidString.prefix(8)).jpg"
            let remotePath = "\(workDir)/images/\(filename)"

            if let jpegData = pendingImages[i].image.jpegData(compressionQuality: 0.8) {
                do {
                    try await ssh.uploadFile(data: jpegData, remotePath: remotePath)
                    pendingImages[i] = ImageAttachment(
                        image: pendingImages[i].image,
                        remotePath: remotePath
                    )
                    remotePaths.append(remotePath)
                    print("[PlanChat] Uploaded image \(i+1)/\(count): \(remotePath)")
                } catch {
                    print("[PlanChat] Upload failed for image \(i+1): \(error)")
                }
            }
            pendingImages[i].isUploading = false
        }

        return remotePaths
    }

    // MARK: - Send Message

    func send() async {
        let text = currentInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !pendingImages.isEmpty else { return }

        let uploadedPaths = await uploadPendingImages()

        let userMessage = ChatMessage(text, role: .user, images: pendingImages)
        messages.append(userMessage)
        currentInput = ""

        let prompt = buildPrompt(userText: text, imagePaths: uploadedPaths)
        conversationHistory.append("Human: \(text)")

        pendingImages = []

        let isCreatingTasks = text.lowercased().contains("create") &&
            (text.lowercased().contains("jira") || text.lowercased().contains("task"))
        state = isCreatingTasks ? .creatingTasks : .generating

        var responseText = ""
        let assistantIndex = messages.count
        messages.append(ChatMessage("", role: .assistant))

        print("[PlanChat] Sending prompt to Claude, length=\(prompt.count)")

        do {
            let escaped = prompt.replacingOccurrences(of: "'", with: "'\\''")
            let cmd = "\(AppConfig.shared.claudeCmd) '\(escaped)'"

            try await ssh.runStream(cmd) { [weak self] chunk in
                guard let self else { return }
                let cleaned = self.stripAnsiCodes(chunk)
                responseText += cleaned
                Task { @MainActor in
                    self.messages[assistantIndex] = ChatMessage(
                        responseText, role: .assistant
                    )
                }
            }

            conversationHistory.append("Assistant: \(responseText)")
            state = .idle

            if responseText.contains("## Step 1:") || responseText.contains("# Step-by-Step Implementation Plan") {
                planContent = responseText
                print("[PlanChat] Implementation plan detected in response")
            }

            let key = AppConfig.shared.jiraProjectKey
            if !key.isEmpty && responseText.contains("\(key)-") && responseText.contains("Ticket:") {
                state = .done("Jira tasks created")
                clearSession()
                print("[PlanChat] Jira tasks created successfully")
            }

            saveSession()
            print("[PlanChat] Response complete, length=\(responseText.count)")
        } catch {
            state = .error(error.localizedDescription)
            messages.append(ChatMessage("Error: \(error.localizedDescription)", role: .system))
            print("[PlanChat] Error: \(error)")
        }
    }

    // MARK: - Build Prompt

    private func buildPrompt(userText: String, imagePaths: [String]) -> String {
        var parts: [String] = []

        if conversationHistory.isEmpty {
            let branchContext = newBranch.isEmpty
                ? ""
                : "\nThe work will be done on branch `\(newBranch)` (checked out from `\(baseBranch)`)."
            parts.append("""
            You are helping plan a feature implementation interactively.\(branchContext)

            Follow this pipeline:

            PHASE 1 - PLAN FIRST:
            - Understand what the user wants to build
            - If they provide a Jira link, fetch the issue details using mcp__atlassian__getJiraIssue
            - If they provide a Jira link with attachments, use mcp__jira-attachment__list_attachments and mcp__jira-attachment__download_all_images to get images
            - If videos are attached, use mcp__video-to-image__extract_frames_by_interval (interval: 1) to extract frames
            - If they provide a Figma URL, fetch design details using mcp__figma__get_file_nodes
            - Give 2-3 implementation options starting with simplest
            - Add philosophy (max 15 words), pros/cons, comparison matrix
            - Ask the user which option to take

            PHASE 2 - BREAKDOWN DESIGN (after user chooses):
            - Follow the breakdown-design template from .claude/commands/breakdown-design.md
            - Create a step-by-step implementation plan with before/after code examples
            - Read module README.md files for codebase context
            - Map each step to AN- benchmarks from .docs/benchmark/benchmark.md
            - Save the plan to .docs/ folder on VPS
            - Max 29000 characters
            - IMPORTANT: After saving the plan file, commit and push it to the current branch:
              git add .docs/ && git commit -m "docs: add implementation plan for {feature}" --author="\(AppConfig.shared.gitAuthor)" && git push origin HEAD
            - This ensures the plan is available on the branch for /do-implementation later

            PHASE 3 - CREATE JIRA TASKS (when user says "create tasks" or "create jira"):
            - Default Jira board: \(AppConfig.shared.jiraBoardUrl)
            - User can override by pasting a different Jira link
            - If user provides a Jira link with selectedIssue=\(AppConfig.shared.jiraProjectKey)-XXXX, use that as parent issue
            - Read the breakdown design doc that was just created
            - For each step, create a Jira Task ticket using mcp__atlassian__createJiraIssue:
              - cloudId: \(AppConfig.shared.jiraSiteUrl.replacingOccurrences(of: "https://", with: ""))
              - projectKey: \(AppConfig.shared.jiraProjectKey)
              - issueTypeName: Task
              - assignee_account_id: \(AppConfig.shared.jiraAccountId)
              - summary: "{feat|fix}: {step title} ({parent_id})"
              - description: include step details in markdown PLUS these references at the top:
                **Implementation Plan:** `{doc_path}` (e.g. .docs/2026/03/30/06-feature/feature-implementation-plan.md)
                **Branch:** `\(newBranch.isEmpty ? baseBranch : newBranch)`
              - contentFormat: markdown
              - additional_fields: customfield_10005 (SP), customfield_10604 (SP estimate), customfield_11543 (appendix)
            - Then use mcp__atlassian__editJiraIssue to set customfield_10005 (Story Points)
            - Show a summary table of all created tickets with links
            - Estimate SP per step: 1=model/import, 2=logic/viewmodel, 3=screen+integration

            Use the MCP tools available (atlassian, figma, jira-attachment, video-to-image) to fetch data.
            Read module README.md files for codebase context.
            """)
        }

        if !conversationHistory.isEmpty {
            parts.append("Previous conversation:\n" + conversationHistory.joined(separator: "\n"))
        }

        if !imagePaths.isEmpty {
            let refs = imagePaths.map { "- \($0)" }.joined(separator: "\n")
            parts.append("User attached these images (read them for visual context):\n\(refs)")
        }

        parts.append("User says: \(userText)")

        return parts.joined(separator: "\n\n")
    }

    // MARK: - Preview & Save

    func requestFullPlan() async {
        currentInput = "Please output the complete final implementation plan as a single markdown document now."
        await send()
        showPreview = true
    }

    func savePlan(featureName: String) async {
        state = .saving
        let kebab = featureName
            .lowercased()
            .replacingOccurrences(of: " ", with: "-")
            .replacingOccurrences(of: "[^a-z0-9-]", with: "", options: .regularExpression)

        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy/MM/dd"
        let datePath = dateFormatter.string(from: Date())
        let remotePath = "\(AppConfig.shared.repoDir)/.docs/\(datePath)/01-\(kebab)/\(kebab)-implementation-plan.md"

        print("[PlanChat] Saving plan to \(remotePath)")

        do {
            let dir = (remotePath as NSString).deletingLastPathComponent
            _ = try await ssh.run("mkdir -p \(dir)")
            let escaped = planContent.replacingOccurrences(of: "'", with: "'\\''")
            _ = try await ssh.run("cat > \(remotePath) << 'PLANEOF'\n\(escaped)\nPLANEOF")
            state = .done(remotePath)
            messages.append(ChatMessage("Plan saved to `\(remotePath)`", role: .system))
            clearSession()
            print("[PlanChat] Plan saved successfully")
        } catch {
            state = .error("Failed to save: \(error.localizedDescription)")
            print("[PlanChat] Save failed: \(error)")
        }
    }

    // MARK: - Session Persistence

    func saveSession() {
        let savedMessages = messages.map { msg in
            let roleStr: String
            switch msg.role {
            case .user: roleStr = "user"
            case .assistant: roleStr = "assistant"
            case .system: roleStr = "system"
            }
            return ChatSession.SavedMessage(
                role: roleStr,
                content: msg.content,
                timestamp: msg.timestamp
            )
        }
        let session = ChatSession(
            mode: "plan",
            baseBranch: baseBranch,
            newBranch: newBranch,
            messages: savedMessages,
            conversationHistory: conversationHistory,
            planContent: planContent,
            savedAt: Date()
        )
        session.save()
    }

    func clearSession() {
        ChatSession.clear(mode: "plan")
    }

    // MARK: - Cleanup

    func cleanup() async {
        _ = try? await ssh.run("rm -rf \(workDir)")
        print("[PlanChat] Cleaned up workDir")
    }

    // MARK: - Helpers

    private func stripAnsiCodes(_ text: String) -> String {
        var result = text
        let patterns = [
            "\u{1B}\\[[0-9;?]*[A-Za-z]",
            "\u{1B}\\][^\u{07}\u{1B}]*(\u{07}|\u{1B}\\\\)",
            "\u{1B}[()][A-Za-z0-9]",
            "\u{1B}[=>]",
            "\r",
        ]
        for pattern in patterns {
            result = result.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        return result
    }
}
