import Foundation
import Citadel
import NIOCore

@Observable
class SSHService {
    private var client: SSHClient?
    private(set) var isConnected = false
    private(set) var connectionError: String?

    var host: String
    var port: Int
    var username: String
    var privateKey: String

    init(
        host: String = "",
        port: Int = 22,
        username: String = "",
        privateKey: String = ""
    ) {
        self.host = host
        self.port = port
        self.username = username
        self.privateKey = privateKey
    }

    func connect() async {
        do {
            client = try await SSHClient.connect(
                host: host,
                port: port,
                authenticationMethod: .passwordBased(
                    username: username,
                    password: privateKey
                ),
                hostKeyValidator: .acceptAnything(),
                reconnect: .never
            )
            isConnected = true
            connectionError = nil
        } catch let firstError {
            isConnected = false
            connectionError = firstError.localizedDescription
        }
    }

    func run(_ command: String) async throws -> String {
        guard let client else { throw VPSError.notConnected }
        let response = try await client.executeCommand(command)
        return String(buffer: response)
    }

    func runStream(_ command: String, onOutput: @escaping (String) -> Void) async throws {
        guard let client else { throw VPSError.notConnected }
        print("[SSHService] Starting stream for: \(command)")

        let stream = try await client.executeCommandStream(command, inShell: true)

        for try await chunk in stream {
            switch chunk {
            case .stdout(let buffer):
                if let text = String(buffer: buffer) as String? {
                    print("[SSHService] stdout chunk: \(text.prefix(80))...")
                    onOutput(text)
                }
            case .stderr(let buffer):
                if let text = String(buffer: buffer) as String? {
                    print("[SSHService] stderr chunk: \(text.prefix(80))...")
                    onOutput(text)
                }
            }
        }
        print("[SSHService] Stream ended for: \(command)")
    }

    private var stdinWriter: (any Sendable)?
    private(set) var isShellActive = false

    @available(iOS 18.0, *)
    func openShell(
        cols: Int = 80,
        rows: Int = 24,
        onOutput: @escaping @Sendable (String) -> Void,
        onExit: @escaping @Sendable () -> Void
    ) async throws {
        guard let client else { throw VPSError.notConnected }
        print("[SSHService] Opening PTY shell (\(cols)x\(rows))")

        isShellActive = true

        do {
            try await client.withPTY(
                .init(
                    wantReply: true,
                    term: "xterm-256color",
                    terminalCharacterWidth: cols,
                    terminalRowHeight: rows,
                    terminalPixelWidth: 0,
                    terminalPixelHeight: 0,
                    terminalModes: .init([:])
                )
            ) { inbound, outbound in
                await self.setStdinWriter(outbound)
                print("[SSHService] Shell opened, stdin writer ready")

                do {
                    for try await chunk in inbound {
                        switch chunk {
                        case .stdout(let buffer):
                            if let text = String(buffer: buffer) as String? {
                                onOutput(text)
                            }
                        case .stderr(let buffer):
                            if let text = String(buffer: buffer) as String? {
                                onOutput(text)
                            }
                        }
                    }
                } catch {
                    print("[SSHService] Shell read error: \(error)")
                }

                await self.clearShellState()
                print("[SSHService] Shell closed")
                onExit()
            }
        } catch {
            isShellActive = false
            stdinWriter = nil
            print("[SSHService] Failed to open shell: \(error)")
            throw error
        }
    }

    @available(iOS 18.0, *)
    func sendInput(_ text: String) async throws {
        guard let writer = stdinWriter as? TTYStdinWriter else {
            throw VPSError.shellNotActive
        }
        let buffer = ByteBuffer(string: text)
        try await writer.write(buffer)
        print("[SSHService] Sent input: \(text.prefix(40))...")
    }

    @MainActor
    private func setStdinWriter(_ writer: any Sendable) {
        stdinWriter = writer
    }

    @MainActor
    private func clearShellState() {
        stdinWriter = nil
        isShellActive = false
    }

    @available(iOS 18.0, *)
    func openShellRaw(
        cols: Int = 80,
        rows: Int = 24,
        onOutput: @escaping @Sendable (ArraySlice<UInt8>) -> Void,
        onExit: @escaping @Sendable () -> Void
    ) async throws {
        guard let client else { throw VPSError.notConnected }
        print("[SSHService] Opening raw PTY shell (\(cols)x\(rows))")

        isShellActive = true

        do {
            try await client.withPTY(
                .init(
                    wantReply: true,
                    term: "xterm-256color",
                    terminalCharacterWidth: cols,
                    terminalRowHeight: rows,
                    terminalPixelWidth: 0,
                    terminalPixelHeight: 0,
                    terminalModes: .init([:])
                )
            ) { inbound, outbound in
                await self.setStdinWriter(outbound)
                print("[SSHService] Raw shell opened, stdin writer ready")

                do {
                    for try await chunk in inbound {
                        switch chunk {
                        case .stdout(let buffer), .stderr(let buffer):
                            let bytes = Array(buffer.readableBytesView)
                            onOutput(bytes[...])
                        }
                    }
                } catch {
                    print("[SSHService] Shell read error: \(error)")
                }

                await self.clearShellState()
                print("[SSHService] Raw shell closed")
                onExit()
            }
        } catch {
            isShellActive = false
            stdinWriter = nil
            print("[SSHService] Failed to open raw shell: \(error)")
            throw error
        }
    }

    @available(iOS 18.0, *)
    func sendInputRaw(_ data: ArraySlice<UInt8>) async throws {
        guard let writer = stdinWriter as? TTYStdinWriter else {
            throw VPSError.shellNotActive
        }
        var buffer = ByteBufferAllocator().buffer(capacity: data.count)
        buffer.writeBytes(data)
        try await writer.write(buffer)
    }

    @available(iOS 18.0, *)
    func resizeShell(cols: Int, rows: Int) async throws {
        guard let writer = stdinWriter as? TTYStdinWriter else {
            throw VPSError.shellNotActive
        }
        try await writer.changeSize(cols: cols, rows: rows, pixelWidth: 0, pixelHeight: 0)
        print("[SSHService] Resized PTY to \(cols)x\(rows)")
    }

    func closeShell() {
        stdinWriter = nil
        isShellActive = false
        print("[SSHService] Shell force-closed")
    }

    func disconnect() async {
        try? await client?.close()
        client = nil
        isConnected = false
    }

    // MARK: - File Upload

    func uploadFile(data: Data, remotePath: String) async throws {
        guard client != nil else { throw VPSError.notConnected }
        print("[SSHService] Uploading \(data.count) bytes to \(remotePath)")

        let dir = (remotePath as NSString).deletingLastPathComponent
        _ = try? await run("mkdir -p \(dir)")

        let base64 = data.base64EncodedString()
        let chunkSize = 50_000
        let chunks = stride(from: 0, to: base64.count, by: chunkSize).map {
            let start = base64.index(base64.startIndex, offsetBy: $0)
            let end = base64.index(start, offsetBy: min(chunkSize, base64.count - $0))
            return String(base64[start..<end])
        }

        for (i, chunk) in chunks.enumerated() {
            let op = i == 0 ? ">" : ">>"
            _ = try await run("echo '\(chunk)' \(op) \(remotePath).b64")
            print("[SSHService] Uploaded chunk \(i+1)/\(chunks.count)")
        }

        _ = try await run("base64 -d \(remotePath).b64 > \(remotePath) && rm \(remotePath).b64")
        print("[SSHService] Upload complete: \(remotePath)")
    }

    // MARK: - Typed Commands

    func getStatus() async throws -> VPSStatus {
        let output = try await run("bash ~/w s")
        return try JSONDecoder().decode(VPSStatus.self, from: Data(output.utf8))
    }

    func enable() async throws -> CommandResponse {
        let output = try await run("bash ~/w on")
        return try JSONDecoder().decode(CommandResponse.self, from: Data(output.utf8))
    }

    func disable() async throws -> CommandResponse {
        let output = try await run("bash ~/w off")
        return try JSONDecoder().decode(CommandResponse.self, from: Data(output.utf8))
    }

    func trigger() async throws -> CommandResponse {
        let output = try await run("bash ~/w run")
        return try JSONDecoder().decode(CommandResponse.self, from: Data(output.utf8))
    }

    func getLogs(lines: Int = 30) async throws -> String {
        try await run("bash ~/w log \(lines)")
    }

    func getTickets() async throws -> String {
        try await run("bash ~/w tickets")
    }

    func rerunTicket(_ ticketId: String) async throws -> CommandResponse {
        let output = try await run("bash ~/w rerun \(ticketId)")
        return try JSONDecoder().decode(CommandResponse.self, from: Data(output.utf8))
    }

    func reprogressTicket(_ ticketId: String) async throws -> CommandResponse {
        let output = try await run("bash ~/w reprogress \(ticketId)")
        return try JSONDecoder().decode(CommandResponse.self, from: Data(output.utf8))
    }

    func reviewTicket(_ ticketId: String, comment: String = "Reviewed. Moving back to Code Review.") async throws -> CommandResponse {
        let output = try await run("bash ~/w review \(ticketId) \(comment)")
        return try JSONDecoder().decode(CommandResponse.self, from: Data(output.utf8))
    }

    func resetAll() async throws -> CommandResponse {
        let output = try await run("bash ~/w reset")
        return try JSONDecoder().decode(CommandResponse.self, from: Data(output.utf8))
    }
}

enum VPSError: Error, LocalizedError {
    case notConnected
    case shellNotActive

    var errorDescription: String? {
        switch self {
        case .notConnected: "Not connected to VPS"
        case .shellNotActive: "Interactive shell is not active"
        }
    }
}
