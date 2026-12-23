import AppKit
import Testing
@testable import Nextline

@MainActor func exerciseLoad(_ space: Space, seconds: Int) async throws {
    let source = """
    import os, time
    start = time.monotonic()
    for tick in range(\(seconds) * 10):
        lines = ['%08d' % (tick * 100 + i) + '.' * 72 + '\\n' for i in range(100)]
        os.write(1, ''.join(lines).encode())
        time.sleep(max(0, start + (tick + 1) / 10 - time.monotonic()))
    print('STREAM_FINISHED')
    """
    try source.write(to: space.project.directory.appendingPathComponent("stream.py"), atomically: true, encoding: .utf8)
    let first = try #require(space.currentPane)
    space.split(vertical: true)
    try await Task.sleep(for: .milliseconds(120))
    space.split(vertical: false)
    try await Task.sleep(for: .milliseconds(120))
    space.focused(first.terminal)
    space.split(vertical: false)
    try await Task.sleep(for: .milliseconds(120))
    let input = try #require(space.currentPane).terminal
    space.newTab()
    try await Task.sleep(for: .milliseconds(120))
    let hiddenPane = try #require(space.currentPane)
    let hidden = hiddenPane.terminal
    space.split(vertical: true)
    try await Task.sleep(for: .milliseconds(120))
    space.newTab()
    try await Task.sleep(for: .milliseconds(120))
    space.newTab()
    try await Task.sleep(for: .milliseconds(120))
    space.showTab(space.project.tabs[0].id)
    try await Task.sleep(for: .milliseconds(300))
    try #require(space.runningCount == 8)
    try #require(space.project.tabs.map { $0.root.leaves.count } == [4, 2, 1, 1])
    input.send(txt: "cat\r")
    let visible = first.terminal
    print("Renderer Metal=\(visible.isUsingMetalRenderer)")
    #expect(visible.isUsingMetalRenderer == (ProcessInfo.processInfo.environment["NEXTLINE_METAL"] == "1"))
    // SwiftPM's test window can be fully occluded. Only force the two foreground producers to draw.
    visible.suspendsRenderingWhenNotVisible = false
    input.suspendsRenderingWhenNotVisible = false
    for terminal in [visible, hidden] {
        terminal.resetDiagnostics()
        terminal.send(txt: "/usr/bin/python3 -u stream.py\r")
    }
    try await Task.sleep(for: .milliseconds(600))
    let start = ProcessInfo.processInfo.systemUptime
    var echoes = [Double]()
    var draws = [Double]()
    let initial = hidden.diagnostics.renders
    var stable = initial
    for sample in 0..<60 {
        if sample % 6 == 0 {
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            print("Sample \(sample) peak \(usage.ru_maxrss / 1_048_576) MiB, hidden renders=\(hidden.diagnostics.renders)")
        }
        if sample == 15 {
            #expect(space.newOutput.contains(hiddenPane.key))
            #expect(hidden.diagnostics.renders == initial)
            space.showTab(space.project.tabs[1].id)
            try await Task.sleep(for: .milliseconds(120))
            space.showTab(space.project.tabs[0].id)
            try await Task.sleep(for: .milliseconds(120))
        }
        if sample == 16 { stable = hidden.diagnostics.renders }
        if sample == 25 || sample == 45 { space.project.gitVisible.toggle() }
        let mark = input.diagnostics
        let sent = ProcessInfo.processInfo.systemUptime
        input.send(txt: "z")
        while input.diagnostics.bytesFed == mark.bytesFed && ProcessInfo.processInfo.systemUptime - sent < 1 {
            try await Task.sleep(for: .milliseconds(1))
        }
        try #require(input.diagnostics.bytesFed > mark.bytesFed)
        echoes.append((ProcessInfo.processInfo.systemUptime - sent) * 1000)
        while input.diagnostics.renders == mark.renders && ProcessInfo.processInfo.systemUptime - sent < 0.12 {
            try await Task.sleep(for: .milliseconds(1))
        }
        if input.diagnostics.renders > mark.renders { draws.append((ProcessInfo.processInfo.systemUptime - sent) * 1000) }
        let next = start + Double(sample + 1) * Double(seconds) / 60
        let delta = next - ProcessInfo.processInfo.systemUptime
        if delta > 0 { try await Task.sleep(for: .seconds(delta)) }
    }
    #expect(hidden.diagnostics.renders == stable)
    for terminal in [visible, hidden] {
        let stats = terminal.diagnostics
        print("PTY bytes=\(stats.bytesFed) renders=\(stats.renders) batches=\(stats.batches)")
        #expect(stats.bytesFed >= seconds * 1000 * 81)
        let tail = String(decoding: terminal.getBufferAsData(), as: UTF8.self)
        #expect(tail.contains("STREAM_FINISHED"))
        #expect(tail.contains(String(format: "%08d", seconds * 1000 - 1)))
    }
    print("PTY send-to-parse p95=\(echoes.sorted()[56]) ms. Render samples=\(draws.count)")
    if draws.count == 60 { print("PTY send-to-next-draw p95=\(draws.sorted()[56]) ms") }
    if seconds >= 60 {
        input.send(txt: "\u{3}")
        try await Task.sleep(for: .seconds(1))
        let cpu = clock()
        let hiddenStart = hidden.diagnostics.renders
        try await Task.sleep(for: .seconds(60))
        print("Idle CPU: \(100 * Double(clock() - cpu) / Double(CLOCKS_PER_SEC) / 60)%")
        #expect(hidden.diagnostics.renders == hiddenStart)
        var children = [pid_t]()
        for _ in 0..<50 {
            let pane = ShellPane(key: UUID(), directory: space.project.directory, space: space)
            pane.launch()
            try await Task.sleep(for: .milliseconds(90))
            let pid = pane.terminal.process.shellPid
            try #require(pid > 0)
            children.append(pid)
            pane.stop()
        }
        try await Task.sleep(for: .seconds(3))
        let remaining = children.filter { kill($0, 0) == 0 }
        #expect(remaining.isEmpty)
    }
}
