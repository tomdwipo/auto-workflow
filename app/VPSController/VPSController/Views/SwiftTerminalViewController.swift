import UIKit
import SwiftTerm
import NIOCore

class SwiftTerminalViewController: UIViewController, SwiftTerm.TerminalViewDelegate {
    private let ssh: SSHService
    private var termView: SwiftTerm.TerminalView!
    private var shellTask: Task<Void, Never>?
    private var bottomConstraint: NSLayoutConstraint!

    init(ssh: SSHService) {
        self.ssh = ssh
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()

        termView = SwiftTerm.TerminalView(frame: view.bounds)
        termView.translatesAutoresizingMaskIntoConstraints = false
        termView.terminalDelegate = self
        termView.nativeBackgroundColor = .black
        termView.nativeForegroundColor = .white
        termView.font = UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)

        view.addSubview(termView)
        bottomConstraint = termView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        NSLayoutConstraint.activate([
            termView.topAnchor.constraint(equalTo: view.topAnchor),
            bottomConstraint,
            termView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            termView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])

        view.backgroundColor = .black

        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardWillShow),
            name: UIResponder.keyboardWillShowNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardWillHide),
            name: UIResponder.keyboardWillHideNotification, object: nil
        )

        print("[SwiftTermVC] viewDidLoad")
    }

    @objc private func keyboardWillShow(_ notification: Notification) {
        guard let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
              let duration = notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double else { return }
        let keyboardHeight = frame.height - view.safeAreaInsets.bottom
        UIView.animate(withDuration: duration) {
            self.bottomConstraint.constant = -keyboardHeight
            self.view.layoutIfNeeded()
        }
    }

    @objc private func keyboardWillHide(_ notification: Notification) {
        guard let duration = notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double else { return }
        UIView.animate(withDuration: duration) {
            self.bottomConstraint.constant = 0
            self.view.layoutIfNeeded()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        connectShell()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        disconnectShell()
    }

    // MARK: - SSH Shell Lifecycle

    private func connectShell() {
        guard shellTask == nil else { return }
        guard #available(iOS 18.0, *) else {
            termView.feed(text: "Interactive shell requires iOS 18+\r\n")
            return
        }

        let dims = termView.getTerminal().getDims()
        print("[SwiftTermVC] Connecting shell \(dims.cols)x\(dims.rows)")

        shellTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await ssh.openShellRaw(
                    cols: dims.cols,
                    rows: dims.rows,
                    onOutput: { [weak self] bytes in
                        Task { @MainActor in
                            self?.termView.feed(byteArray: bytes)
                        }
                    },
                    onExit: { [weak self] in
                        Task { @MainActor in
                            self?.termView.feed(text: "\r\n[Session ended. Go back and reopen.]\r\n")
                            self?.shellTask = nil
                            print("[SwiftTermVC] Shell exited")
                        }
                    }
                )
            } catch {
                await MainActor.run {
                    self.termView.feed(text: "\r\n[Error: \(error.localizedDescription)]\r\n")
                    self.shellTask = nil
                    print("[SwiftTermVC] Shell error: \(error)")
                }
            }
        }
    }

    private func disconnectShell() {
        shellTask?.cancel()
        shellTask = nil
        ssh.closeShell()
        print("[SwiftTermVC] Disconnected")
    }

    // MARK: - TerminalViewDelegate

    func send(source: SwiftTerm.TerminalView, data: ArraySlice<UInt8>) {
        guard #available(iOS 18.0, *) else { return }
        Task {
            do {
                try await ssh.sendInputRaw(data)
            } catch {
                print("[SwiftTermVC] Send error: \(error)")
            }
        }
    }

    func sizeChanged(source: SwiftTerm.TerminalView, newCols: Int, newRows: Int) {
        guard #available(iOS 18.0, *) else { return }
        print("[SwiftTermVC] Resize: \(newCols)x\(newRows)")
        Task {
            try? await ssh.resizeShell(cols: newCols, rows: newRows)
        }
    }

    func setTerminalTitle(source: SwiftTerm.TerminalView, title: String) {
        print("[SwiftTermVC] Title: \(title)")
    }

    func hostCurrentDirectoryUpdate(source: SwiftTerm.TerminalView, directory: String?) {}
    func scrolled(source: SwiftTerm.TerminalView, position: Double) {}
    func requestOpenLink(source: SwiftTerm.TerminalView, link: String, params: [String: String]) {}
    func clipboardCopy(source: SwiftTerm.TerminalView, content: Data) {
        UIPasteboard.general.setData(content, forPasteboardType: "public.utf8-plain-text")
    }
    func rangeChanged(source: SwiftTerm.TerminalView, startY: Int, endY: Int) {}
}
