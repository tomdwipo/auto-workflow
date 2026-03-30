import SwiftUI

struct DashboardView: View {
    @State private var vm: DashboardViewModel
    @State private var showLogs = false
    @State private var showSettings = false

    init() {
        let ssh = SSHService(
            host: KeychainService.getHost() ?? "",
            username: KeychainService.getUser() ?? "",
            privateKey: KeychainService.getSSHKey() ?? ""
        )
        _vm = State(initialValue: DashboardViewModel(ssh: ssh))
    }

    var body: some View {
        NavigationStack {
            List {
                statusSection
                claudePlanSection
                controlsSection
                ticketsSection
                dangerSection
            }
            .navigationTitle("Jira PR Workflow")
            .refreshable { await vm.refresh() }
            .task { await vm.start() }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: {
                        Image(systemName: "gearshape")
                    }
                }
            }
            .sheet(isPresented: $showLogs) {
                NavigationStack {
                    LogView(vm: vm)
                }
            }
            .sheet(isPresented: $showSettings) {
                NavigationStack {
                    SettingsView(onSaved: {
                        showSettings = false
                        Task { await vm.start() }
                    }, ssh: vm.ssh)
                }
            }
            .alert("Error", isPresented: .init(
                get: { vm.error != nil },
                set: { if !$0 { vm.error = nil } }
            )) {
                Button("OK") { vm.error = nil }
            } message: {
                Text(vm.error ?? "")
            }
            .alert("Reset All Tickets?", isPresented: $vm.showConfirmReset) {
                Button("Reset", role: .destructive) { Task { await vm.resetAll() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This removes all ticket state. Cannot be undone.")
            }
            .alert("Re-progress Ticket?", isPresented: .init(
                get: { vm.reprogressTicketId != nil },
                set: { if !$0 { vm.reprogressTicketId = nil } }
            )) {
                Button("Re-progress", role: .destructive) {
                    if let tid = vm.reprogressTicketId {
                        Task { await vm.reprogress(tid) }
                    }
                }
                Button("Cancel", role: .cancel) { vm.reprogressTicketId = nil }
            } message: {
                Text("This will move \(vm.reprogressTicketId ?? "") back to In Progress on Jira and re-implement it.")
            }
        }
    }

    // MARK: - Sections

    private var statusSection: some View {
        Section("Status") {
            HStack {
                Image(systemName: vm.ssh.isConnected ? "wifi" : "wifi.slash")
                    .foregroundStyle(vm.ssh.isConnected ? .green : .red)
                Text(vm.ssh.isConnected ? "Connected" : "Disconnected")
                Spacer()
                if vm.isLoading {
                    ProgressView()
                }
            }

            HStack {
                Circle()
                    .fill(vm.status?.enabled == true ? .green : .red)
                    .frame(width: 12, height: 12)
                Text(vm.status?.enabled == true ? "ENABLED" : "DISABLED")
                    .font(.headline)
            }

            if vm.status?.locked == true {
                HStack {
                    Image(systemName: "gearshape.2.fill")
                        .foregroundStyle(.blue)
                        .symbolEffect(.pulse, isActive: true)
                    Text("Running now")
                        .foregroundStyle(.blue)
                    if let age = vm.status?.lockAge, age > 0 {
                        Spacer()
                        Text("\(age / 60)m ago")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if let lastRefresh = vm.lastRefresh {
                Text("Updated \(lastRefresh.formatted(.relative(presentation: .named)))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var claudePlanSection: some View {
        if let plan = vm.planInfo {
            Section("Claude Code") {
                HStack {
                    Image(systemName: "cpu")
                        .foregroundStyle(.purple)
                        .font(.title3)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(plan.planLabel)
                                .font(.headline)
                            Text(plan.tierLabel)
                                .font(.caption)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.purple.opacity(0.15))
                                .clipShape(Capsule())
                        }
                        if let expiry = plan.expiryText {
                            Text(expiry)
                                .font(.caption)
                                .foregroundStyle(
                                    plan.expiresAt?.timeIntervalSinceNow ?? 0 < 3600
                                        ? .red : .secondary
                                )
                        }
                    }
                    Spacer()
                }
            }
        }
    }

    private var controlsSection: some View {
        Section("Controls") {
            Button { Task { await vm.enable() } } label: {
                Label("Enable Workflow", systemImage: "play.circle.fill")
                    .foregroundStyle(.green)
            }

            Button { Task { await vm.disable() } } label: {
                Label("Disable Workflow", systemImage: "stop.circle.fill")
                    .foregroundStyle(.red)
            }

            Button { Task { await vm.trigger() } } label: {
                Label("Trigger Now", systemImage: "bolt.circle.fill")
                    .foregroundStyle(.blue)
            }

            Button { showLogs = true } label: {
                Label("View Logs", systemImage: "doc.text.magnifyingglass")
            }

            NavigationLink {
                TerminalView(vm: TerminalViewModel(ssh: vm.ssh))
            } label: {
                Label("Terminal", systemImage: "terminal")
                    .foregroundStyle(.green)
            }

            NavigationLink {
                InteractiveTerminalView(ssh: vm.ssh)
            } label: {
                Label("Interactive Terminal", systemImage: "rectangle.on.rectangle")
                    .foregroundStyle(.cyan)
            }

            NavigationLink {
                BranchSetupView(ssh: vm.ssh)
            } label: {
                Label("Create TRD", systemImage: "doc.text.magnifyingglass")
                    .foregroundStyle(.purple)
            }

            NavigationLink {
                BranchSetupView(ssh: vm.ssh, mode: .plan)
            } label: {
                Label("Plan Feature", systemImage: "list.bullet.clipboard")
                    .foregroundStyle(.orange)
            }
        }
    }

    private var ticketsSection: some View {
        Section("Tickets (\(vm.status?.tickets.count ?? 0))") {
            if let tickets = vm.status?.tickets, !tickets.isEmpty {
                ForEach(tickets) { ticket in
                    TicketRow(
                        ticket: ticket,
                        onRerun: { Task { await vm.rerun(ticket.id) } },
                        onReprogress: { vm.reprogressTicketId = ticket.id },
                        onReview: { Task { await vm.review(ticket.id) } }
                    )
                }
            } else {
                ContentUnavailableView(
                    "No Tickets",
                    systemImage: "tray",
                    description: Text("Move a Jira task to In Progress to start")
                )
            }
        }
    }

    private var dangerSection: some View {
        Section {
            Button(role: .destructive) { vm.showConfirmReset = true } label: {
                Label("Reset All Tickets", systemImage: "trash")
            }
        }
    }
}

struct TicketRow: View {
    let ticket: WorkflowTicket
    let onRerun: () -> Void
    let onReprogress: () -> Void
    let onReview: () -> Void

    var body: some View {
        HStack {
            Image(systemName: ticket.stateIcon)
                .foregroundStyle(ticket.stateColor)
                .font(.title3)

            VStack(alignment: .leading, spacing: 2) {
                Text(ticket.id)
                    .font(.headline)
                HStack(spacing: 4) {
                    Text(ticket.stateLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if ticket.retries > 0 {
                        Text("(\(ticket.retries) retries)")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }
            }

            Spacer()

            Menu {
                if ticket.state == "done" {
                    Button { onReview() } label: {
                        Label("Move to Code Review", systemImage: "checkmark.circle")
                    }
                    Button { onReprogress() } label: {
                        Label("Re-progress (re-implement)", systemImage: "arrow.uturn.backward.circle")
                    }
                }
                Button { onRerun() } label: {
                    Label("Re-run (VPS only)", systemImage: "arrow.clockwise")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}
