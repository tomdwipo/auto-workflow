import Foundation
import SwiftUI
import PhotosUI

@Observable
class TRDChatViewModel {
    var messages: [TRDMessage] = []
    var currentInput: String = ""
    var state: TRDState = .idle
    var selectedPhotos: [PhotosPickerItem] = []
    var pendingImages: [ImageAttachment] = []
    var trdContent: String = ""
    var showPreview = false

    let ssh: SSHService
    let baseBranch: String
    let newBranch: String
    private let workDir = "/tmp/trd-builder"
    private var conversationHistory: [String] = []

    init(ssh: SSHService, baseBranch: String = "", newBranch: String = "") {
        self.ssh = ssh
        self.baseBranch = baseBranch
        self.newBranch = newBranch

        if let saved = ChatSession.load(mode: "trd") {
            for msg in saved.messages {
                let role: ChatMessage.Role = switch msg.role {
                    case "user": .user
                    case "system": .system
                    default: .assistant
                }
                messages.append(ChatMessage(msg.content, role: role))
            }
            conversationHistory = saved.conversationHistory
            trdContent = saved.planContent
            print("[TRDChat] Restored session with \(messages.count) messages")
        } else {
            let branchLine = newBranch.isEmpty
                ? ""
                : "\n\nBranch: `\(newBranch)` (from `\(baseBranch)`)"
            messages.append(TRDMessage(
                "What feature do you want to create a TRD for?\(branchLine)\n\nYou can provide:\n- Confluence URL (PRD)\n- Figma URL\n- Jira ticket ID\n- Or just describe the feature\n\nAttach screenshots/photos with the camera button.",
                role: .assistant
            ))
        }
        print("[TRDChat] Initialized, workDir=\(workDir), branch=\(newBranch)")
    }

    // MARK: - Photo Handling

    func processSelectedPhotos() async {
        for item in selectedPhotos {
            if let data = try? await item.loadTransferable(type: Data.self),
               let uiImage = UIImage(data: data) {
                let attachment = ImageAttachment(image: uiImage, remotePath: nil)
                await MainActor.run { pendingImages.append(attachment) }
                print("[TRDChat] Photo added to pending, total=\(pendingImages.count)")
            }
        }
        await MainActor.run { selectedPhotos = [] }
    }

    private func uploadPendingImages() async -> [String] {
        var remotePaths: [String] = []
        let count = pendingImages.count
        guard count > 0 else { return [] }

        state = .uploading(count)
        print("[TRDChat] Uploading \(count) images to VPS")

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
                    print("[TRDChat] Uploaded image \(i+1)/\(count): \(remotePath)")
                } catch {
                    print("[TRDChat] Upload failed for image \(i+1): \(error)")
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

        let userMessage = TRDMessage(text, role: .user, images: pendingImages)
        messages.append(userMessage)
        currentInput = ""

        let prompt = buildPrompt(userText: text, imagePaths: uploadedPaths)
        conversationHistory.append("Human: \(text)")

        pendingImages = []

        state = .generating
        var responseText = ""
        let assistantIndex = messages.count
        messages.append(TRDMessage("", role: .assistant))

        print("[TRDChat] Sending prompt to Claude, length=\(prompt.count)")

        do {
            let escaped = prompt.replacingOccurrences(of: "'", with: "'\\''")
            let cmd = "\(AppConfig.shared.claudeCmd) '\(escaped)'"

            try await ssh.runStream(cmd) { [weak self] chunk in
                guard let self else { return }
                let cleaned = self.stripAnsiCodes(chunk)
                responseText += cleaned
                Task { @MainActor in
                    self.messages[assistantIndex] = TRDMessage(
                        responseText, role: .assistant
                    )
                }
            }

            conversationHistory.append("Assistant: \(responseText)")
            state = .idle

            if responseText.contains("## 1. Executive Summary")
                || responseText.contains("# TRD-") {
                trdContent = responseText
                print("[TRDChat] TRD content detected in response")
            }

            saveSession()
            print("[TRDChat] Response complete, length=\(responseText.count)")
        } catch {
            state = .error(error.localizedDescription)
            messages.append(TRDMessage("Error: \(error.localizedDescription)", role: .system))
            print("[TRDChat] Error: \(error)")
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
            You are helping create a TRD (Technical Requirement Document) interactively.\(branchContext)
            Follow the TRD template from .claude/commands/trd.md.
            Work section-by-section. After each section, ask if it looks good or needs changes.
            When the user says the TRD is complete, output the final full TRD markdown.
            Use the MCP tools available (atlassian, figma, jira-attachment) to fetch data.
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

    func requestFullTRD() async {
        currentInput = "Please output the complete final TRD as a single markdown document now."
        await send()
        showPreview = true
    }

    func saveTRD(featureName: String) async {
        state = .saving
        let kebab = featureName
            .lowercased()
            .replacingOccurrences(of: " ", with: "-")
            .replacingOccurrences(of: "[^a-z0-9-]", with: "", options: .regularExpression)
        let remotePath = "\(AppConfig.shared.repoDir)/.docs/trd/TRD-\(kebab).md"

        print("[TRDChat] Saving TRD to \(remotePath)")

        do {
            let escaped = trdContent.replacingOccurrences(of: "'", with: "'\\''")
            _ = try await ssh.run("cat > \(remotePath) << 'TRDEOF'\n\(escaped)\nTRDEOF")
            state = .done(remotePath)
            messages.append(TRDMessage("TRD saved to `\(remotePath)`", role: .system))
            clearSession()
            print("[TRDChat] TRD saved successfully")
        } catch {
            state = .error("Failed to save: \(error.localizedDescription)")
            print("[TRDChat] Save failed: \(error)")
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
            mode: "trd",
            baseBranch: baseBranch,
            newBranch: newBranch,
            messages: savedMessages,
            conversationHistory: conversationHistory,
            planContent: trdContent,
            savedAt: Date()
        )
        session.save()
    }

    func clearSession() {
        ChatSession.clear(mode: "trd")
    }

    // MARK: - Cleanup

    func cleanup() async {
        _ = try? await ssh.run("rm -rf \(workDir)")
        print("[TRDChat] Cleaned up workDir")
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
