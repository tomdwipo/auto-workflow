import SwiftUI

struct WorkflowTicket: Codable, Identifiable {
    let id: String
    let state: String
    let retries: Int

    var stateIcon: String {
        switch state {
        case "done": "checkmark.circle.fill"
        case "skip": "exclamationmark.triangle.fill"
        default: "arrow.clockwise.circle.fill"
        }
    }

    var stateColor: Color {
        switch state {
        case "done": .green
        case "skip": .orange
        default: .blue
        }
    }

    var stateLabel: String {
        switch state {
        case "done": "DONE"
        case "skip": "NEEDS HUMAN"
        case "in_progress": "IN PROGRESS"
        default: state.uppercased()
        }
    }
}
