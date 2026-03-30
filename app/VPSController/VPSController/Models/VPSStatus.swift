import Foundation

struct VPSStatus: Codable {
    let enabled: Bool
    let locked: Bool
    let lockAge: Int
    let lastLog: String
    let tickets: [WorkflowTicket]

    enum CodingKeys: String, CodingKey {
        case enabled, locked, tickets
        case lockAge = "lock_age"
        case lastLog = "last_log"
    }
}

struct CommandResponse: Codable {
    let action: String?
    let result: String?
    let error: String?
    let ticket: String?
    let pid: Int?
    let message: String?

    var isOk: Bool { result == "ok" }
}
