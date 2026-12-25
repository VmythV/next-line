import AppKit
import SwiftTerm

@MainActor
final class ShellPane: NSView, LocalProcessTerminalViewDelegate {
    let key: UUID
    let directory: URL
    let terminal: LocalProcessTerminalView
    private let ended = NSTextField(labelWithString: "")
    private var launched = false
    private let input = TerminalInput()
    weak var space: Space?
    var running: Bool { terminal.process.running }
    var exited: Bool { launched && !ended.isHidden }
    private var dark: Bool?
    private(set) var scrollback = 10_000

    init(key: UUID, directory: URL, space: Space) {
        self.key = key
        self.directory = directory
        self.space = space
        let font = NSFont.monospacedSystemFont(ofSize: 13.5, weight: .regular)
        terminal = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 420),
                                            font: font, options: TerminalOptions(scrollback: scrollback))
        super.init(frame: terminal.frame)
        wantsLayer = true
        terminal.minimumContrastRatio = 4.5
        terminal.caretColor = .sea
        terminal.caretTextColor = .textBackgroundColor
        terminal.selectedTextForegroundColor = .textColor
        terminal.processDelegate = self
        // Keep OSC 52 clipboard access disabled. Explicit AppKit copy and paste still work.
        terminal.terminalDelegate = input
        terminal.setAccessibilityLabel("终端 \(directory.lastPathComponent)")
        addSubview(terminal)
        ended.isHidden = true
        ended.font = .systemFont(ofSize: 12, weight: .medium)
        ended.textColor = .labelColor
        ended.backgroundColor = .windowBackgroundColor
        ended.drawsBackground = true
        ended.alignment = .center
        addSubview(ended)
        applyAppearance()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    private func applyAppearance() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
            layer?.borderColor = NSColor.sea.cgColor
            guard dark != isDark else { return }
            dark = isDark
            terminal.nativeBackgroundColor = .textBackgroundColor
            terminal.nativeForegroundColor = .textColor
            terminal.selectedTextBackgroundColor = isDark
                ? NSColor(srgbRed: 0.11, green: 0.33, blue: 0.30, alpha: 1)
                : NSColor(srgbRed: 0.73, green: 0.90, blue: 0.87, alpha: 1)
            let ansi = isDark ? [
                "#202326", "#ff827f", "#76d4a3", "#e6bc74", "#84b4ff", "#c5a1f6", "#6ad5d1", "#dce2e6",
                "#8c969e", "#ffa39e", "#99e5ba", "#ffda90", "#a6cbff", "#ddbcff", "#94e7e2", "#ffffff"
            ] : [
                "#22272d", "#b82b35", "#177249", "#8a5b08", "#245dbc", "#8543aa", "#006b78", "#dce2e6",
                "#67727b", "#ce3844", "#168052", "#996500", "#3269d2", "#9950b8", "#007886", "#ffffff"
            ]
            terminal.installColors(ansi.compactMap(SwiftTerm.Color.parse))
            terminal.updateColorScheme(isDark ? .dark : .light)
        }
    }

    override func layout() {
        super.layout()
        let inner = bounds.insetBy(dx: 12, dy: 10)
        guard inner.width > 16, inner.height > 24 else { return }
        if terminal.frame != inner { terminal.frame = inner }
        ended.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 23)
    }

    func setActive(_ selected: Bool) {
        layer?.borderWidth = selected ? 1.5 : 0
    }

    func limitScrollback(to rows: Int) {
        guard scrollback != rows else { return }
        scrollback = rows
        terminal.changeScrollback(rows)
    }

    func launch() {
        guard !launched else { return }
        layoutSubtreeIfNeeded()
        launched = true
        guard Project.accessible(directory.path) else {
            showExit("目录不可用，请重新定位")
            return
        }
        if UserDefaults.standard.bool(forKey: "useMetal") {
            do { try terminal.setUseMetal(true) }
            catch { space?.message = "Metal 暂不可用，已使用默认绘制。" }
        }
        var env = ProcessInfo.processInfo.environment
        for key in ["PWD", "OLDPWD", "SHLVL", "TERM_SESSION_ID", "GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE"] {
            env.removeValue(forKey: key)
        }
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "Nextline"
        env["SHELL"] = "/bin/zsh"
        env["LANG"] = env["LANG"] ?? "en_US.UTF-8"
        let environment = env.map { "\($0.key)=\($0.value)" }
        // SwiftTerm 1.99.6 ignores a failed chdir. The launcher must abort before exec.
        if #available(macOS 26, *) {
            terminal.startProcess(executable: "/usr/bin/env", args: ["-C", directory.path, "/bin/zsh", "-il"],
                                  environment: environment)
        } else if let binary = Bundle.main.executableURL {
            terminal.startProcess(executable: binary.path, args: ["--launch-shell", directory.path],
                                  environment: environment)
        } else {
            showExit("无法启动终端")
        }
    }

    var currentDirectory: URL? {
        let pid = terminal.process.shellPid
        guard running, pid > 0, case let .success(.some(fd)) = terminal.process.duplicatePrimaryDescriptor() else { return nil }
        defer { close(fd) }
        guard tcgetpgrp(fd) == pid else { return nil }
        let directory = workingDirectory(pid)
        guard terminal.process.shellPid == pid, tcgetpgrp(fd) == pid else { return nil }
        return directory
    }

    func usesDirectory(_ root: URL) -> Bool {
        let pid = terminal.process.shellPid
        guard running, pid > 0 else { return false }
        if directory.inside(root) || workingDirectory(pid)?.inside(root) == true { return true }
        guard case let .success(.some(fd)) = terminal.process.duplicatePrimaryDescriptor() else { return false }
        defer { close(fd) }
        let foreground = tcgetpgrp(fd)
        return foreground > 0 && foreground != pid && workingDirectory(foreground)?.inside(root) == true
    }

    private func workingDirectory(_ pid: pid_t) -> URL? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
        guard Project.accessible(path) else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
    }

    func stop() {
        terminal.processDelegate = nil
        terminal.setProcessOutputHandler(nil)
        if running { terminal.terminate() }
        removeFromSuperview()
    }

    private func showExit(_ text: String) {
        ended.stringValue = text + "    ·    按回车重新打开"
        ended.isHidden = false
        space?.ended.insert(key)
    }

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        showExit("会话已结束" + (exitCode.map { "（\($0)）" } ?? ""))
    }

    func processFailedToStart(source: TerminalView, error: LocalProcessError) {
        showExit("启动失败 · \(error.localizedDescription)")
    }

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
}

@MainActor
private final class TerminalInput: TerminalViewDelegate {
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        (source as? LocalProcessTerminalView)?.sizeChanged(source: source, newCols: newCols, newRows: newRows)
    }
    func send(source: TerminalView, data: ArraySlice<UInt8>) { (source as? LocalProcessTerminalView)?.send(source: source, data: data) }
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}
