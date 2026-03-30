import Foundation
import SwiftUI

struct ClaudePlanInfo {
    let subscriptionType: String
    let rateLimitTier: String
    let expiresAt: Date?

    var planLabel: String {
        subscriptionType.capitalized
    }

    var tierLabel: String {
        if rateLimitTier.contains("5x") { return "Max 5x" }
        if rateLimitTier.contains("20x") { return "Max 20x" }
        return rateLimitTier.replacingOccurrences(of: "default_claude_", with: "").capitalized
    }

    var expiryText: String? {
        guard let expiresAt else { return nil }
        let remaining = expiresAt.timeIntervalSinceNow
        if remaining <= 0 { return "Expired" }
        let hours = Int(remaining) / 3600
        let minutes = (Int(remaining) % 3600) / 60
        if hours > 0 { return "Token: \(hours)h \(minutes)m" }
        return "Token: \(minutes)m"
    }
}

@Observable
class DashboardViewModel {
    var status: VPSStatus?
    var logs: String = ""
    var isLoading = false
    var error: String?
    var lastRefresh: Date?
    var showConfirmReset = false
    var reprogressTicketId: String?
    var planInfo: ClaudePlanInfo?

    let ssh: SSHService
    private var refreshTask: Task<Void, Never>?

    init(ssh: SSHService) {
        self.ssh = ssh
    }

    func start() async {
        await ssh.connect()
        if ssh.isConnected {
            await refresh()
            await fetchPlanInfo()
            startAutoRefresh()
        } else {
            error = ssh.connectionError ?? "Failed to connect"
        }
    }

    func refresh() async {
        isLoading = true
        defer { isLoading = false }
        do {
            status = try await ssh.getStatus()
            lastRefresh = Date()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    func startAutoRefresh() {
        refreshTask?.cancel()
        refreshTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { break }
                await refresh()
            }
        }
    }

    func stopAutoRefresh() {
        refreshTask?.cancel()
    }

    func enable() async {
        do {
            _ = try await ssh.enable()
            await refresh()
        } catch { self.error = error.localizedDescription }
    }

    func disable() async {
        do {
            _ = try await ssh.disable()
            await refresh()
        } catch { self.error = error.localizedDescription }
    }

    func trigger() async {
        do {
            _ = try await ssh.trigger()
            try? await Task.sleep(for: .seconds(3))
            await refresh()
        } catch { self.error = error.localizedDescription }
    }

    func fetchLogs() async {
        do {
            logs = try await ssh.getLogs(lines: 50)
        } catch { self.error = error.localizedDescription }
    }

    func rerun(_ ticketId: String) async {
        do {
            _ = try await ssh.rerunTicket(ticketId)
            await refresh()
        } catch { self.error = error.localizedDescription }
    }

    func reprogress(_ ticketId: String) async {
        do {
            _ = try await ssh.reprogressTicket(ticketId)
            try? await Task.sleep(for: .seconds(5))
            await refresh()
        } catch { self.error = error.localizedDescription }
    }

    func review(_ ticketId: String) async {
        do {
            _ = try await ssh.reviewTicket(ticketId)
            try? await Task.sleep(for: .seconds(3))
            await refresh()
        } catch { self.error = error.localizedDescription }
    }

    func resetAll() async {
        do {
            _ = try await ssh.resetAll()
            await refresh()
        } catch { self.error = error.localizedDescription }
    }

    func fetchPlanInfo() async {
        print("[Dashboard] Fetching Claude plan info")
        do {
            let output = try await ssh.run("cat ~/.claude/.credentials.json 2>&1")
            guard let data = output.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let oauth = json["claudeAiOauth"] as? [String: Any] else {
                print("[Dashboard] Failed to parse credentials JSON")
                return
            }

            let subType = oauth["subscriptionType"] as? String ?? "unknown"
            let tier = oauth["rateLimitTier"] as? String ?? "unknown"
            let expiresMs = oauth["expiresAt"] as? Double
            let expiresDate = expiresMs.map { Date(timeIntervalSince1970: $0 / 1000.0) }

            planInfo = ClaudePlanInfo(
                subscriptionType: subType,
                rateLimitTier: tier,
                expiresAt: expiresDate
            )
            print("[Dashboard] Plan info: \(subType), \(tier), expires=\(expiresDate?.description ?? "nil")")
        } catch {
            print("[Dashboard] Failed to fetch plan info: \(error)")
        }
    }
}
