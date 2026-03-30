import Foundation
import UIKit

struct ChatMessage: Identifiable {
    let id = UUID()
    let role: Role
    let content: String
    let images: [ImageAttachment]
    let timestamp: Date

    enum Role {
        case user
        case assistant
        case system
    }

    init(_ content: String, role: Role, images: [ImageAttachment] = []) {
        self.content = content
        self.role = role
        self.images = images
        self.timestamp = Date()
    }
}

struct ImageAttachment: Identifiable {
    let id = UUID()
    let image: UIImage
    let remotePath: String?
    var isUploading: Bool = false

    var isUploaded: Bool { remotePath != nil }
}

enum ChatState: Equatable {
    case idle
    case uploading(Int)
    case generating
    case previewReady
    case saving
    case creatingTasks
    case done(String)
    case error(String)
}

typealias TRDMessage = ChatMessage
typealias TRDState = ChatState

struct ChatSession: Codable {
    let mode: String
    let baseBranch: String
    let newBranch: String
    let messages: [SavedMessage]
    let conversationHistory: [String]
    let planContent: String
    let savedAt: Date

    struct SavedMessage: Codable {
        let role: String
        let content: String
        let timestamp: Date
    }

    static func key(for mode: String) -> String {
        "chat_session_\(mode)"
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: ChatSession.key(for: mode))
            print("[ChatSession] Saved \(mode) session, \(messages.count) messages")
        }
    }

    static func load(mode: String) -> ChatSession? {
        guard let data = UserDefaults.standard.data(forKey: key(for: mode)),
              let session = try? JSONDecoder().decode(ChatSession.self, from: data) else {
            return nil
        }
        print("[ChatSession] Loaded \(mode) session, \(session.messages.count) messages")
        return session
    }

    static func clear(mode: String) {
        UserDefaults.standard.removeObject(forKey: key(for: mode))
        print("[ChatSession] Cleared \(mode) session")
    }
}
