import Foundation

struct TerminalEntry: Identifiable {
    let id = UUID()
    let type: EntryType
    let text: String
    let timestamp: Date

    enum EntryType {
        case command
        case output
        case error
        case system
    }

    init(_ text: String, type: EntryType = .output) {
        self.text = text
        self.type = type
        self.timestamp = Date()
    }
}

enum TerminalMode: String {
    case exec
    case stream
    case shell
}
