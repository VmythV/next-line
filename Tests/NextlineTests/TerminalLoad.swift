import AppKit
import os
import Testing
@testable import Nextline

private struct ParsedStream {
    var count = 0
    var mismatches = 0
}

private func processUsage() -> rusage_info_v6 {
    var info = rusage_info_v6()
    let status = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
            proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0)
        }
    }
    #expect(status == 0)
    return info
}

private func residentMiB() -> UInt64 { processUsage().ri_resident_size / 1_048_576 }

private func reportUsage(_ phase: String, since start: rusage_info_v6) {
    let end = processUsage()
    let joules = Double(end.ri_energy_nj - start.ri_energy_nj) / 1_000_000_000
    let wakeups = end.ri_interrupt_wkups - start.ri_interrupt_wkups
    print("\(phase) process CPU energy=\(joules) J, interrupt wakeups=\(wakeups), footprint=\(end.ri_phys_footprint / 1_048_576) MiB")
}

func percentile95(_ values: [Double]) -> Double {
    guard !values.isEmpty else { return .infinity }
    return values.sorted()[Int(ceil(Double(values.count) * 0.95)) - 1]
}

@MainActor func exerciseLoad(_ space: Space, seconds: Int) async throws {
    let source = """
    import os, time
    start = time.monotonic()
    for tick in range(\(seconds) * 10):
        lines = ['%08d' % n + '.' * 72 + '\\x1b]7577;%d\\x07\\n' % n for n in range(tick * 100, tick * 100 + 100)]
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
    // Each 80-character line ends with its own nonprinting sequence number at the parser boundary.
    let checks = [visible, hidden].map { terminal in
        let state = OSAllocatedUnfairLock(initialState: ParsedStream())
        let token = terminal.observeOscEvents(codes: [7577]) { event in
            let n = Int(String(decoding: event.payload, as: UTF8.self))
            state.withLock {
                if n != $0.count { $0.mismatches += 1 }
                $0.count += 1
            }
        }
        return (state, token)
    }
    defer { checks.forEach { $0.1.cancel() } }
    let baseline = processUsage()
    for terminal in [visible, hidden] {
        terminal.resetDiagnostics()
        terminal.send(txt: "/usr/bin/python3 -u stream.py\r")
    }
    try await Task.sleep(for: .milliseconds(600))
    let start = ProcessInfo.processInfo.systemUptime
    var echoes = [Double]()
    var draws = [Double]()
    var missedWhileOccluded = 0
    var focusTimes = [Double]()
    var tabTimes = [Double]()
    let window = try #require(space.deck.window)
    let initial = hidden.diagnostics.renders
    var stable = initial
    for sample in 0..<60 {
        if sample % 6 == 0 {
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            print("Sample \(sample) resident=\(residentMiB()) MiB peak=\(usage.ru_maxrss / 1_048_576) MiB, hidden renders=\(hidden.diagnostics.renders)")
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
        if sample == 26 {
            try "refresh".write(to: space.project.directory.appendingPathComponent("during-load.txt"), atomically: true, encoding: .utf8)
        }
        if sample == 44 {
            #expect(space.git.activeRepo?.changes.contains { $0.path == "during-load.txt" } == true)
        }
        if seconds >= 60 || sample == 12 {
            let switching = ProcessInfo.processInfo.systemUptime
            space.showTab(space.project.tabs[2].id)
            try await waitForCondition(poll: .milliseconds(1)) { window.firstResponder === space.currentPane?.terminal }
            let returning = ProcessInfo.processInfo.systemUptime
            tabTimes.append((returning - switching) * 1000)
            space.showTab(space.project.tabs[0].id)
            try await waitForCondition(poll: .milliseconds(1)) { window.firstResponder === input }
            tabTimes.append((ProcessInfo.processInfo.systemUptime - returning) * 1000)
            for terminal in [visible, input] {
                let moving = ProcessInfo.processInfo.systemUptime
                try #require(window.makeFirstResponder(terminal))
                #expect(window.firstResponder === terminal)
                focusTimes.append((ProcessInfo.processInfo.systemUptime - moving) * 1000)
            }
            // Let the tab switch finish drawing before measuring an echo.
            try await Task.sleep(for: .milliseconds(65))
        }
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
        if input.diagnostics.renders > mark.renders {
            draws.append((ProcessInfo.processInfo.systemUptime - sent) * 1000)
        } else if !window.occlusionState.contains(.visible) {
            missedWhileOccluded += 1
        }
        let next = start + Double(sample + 1) * Double(seconds) / 60
        let delta = next - ProcessInfo.processInfo.systemUptime
        if delta > 0 { try await Task.sleep(for: .seconds(delta)) }
    }
    #expect(hidden.diagnostics.renders == stable)
    let echoed = try #require(input.terminalContentSnapshot(region: .viewport)).rows.map(\.text).joined()
    #expect(echoed.filter { !$0.isWhitespace }.contains(String(repeating: "z", count: 60)))
    reportUsage("Load", since: baseline)
    for (state, _) in checks {
        let parsed = state.withLock { $0 }
        print("Parsed \(parsed.count) rows, mismatches=\(parsed.mismatches)")
        #expect(parsed.count == seconds * 1000)
        #expect(parsed.mismatches == 0)
    }
    for terminal in [visible, hidden] {
        let stats = terminal.diagnostics
        print("PTY bytes=\(stats.bytesFed) renders=\(stats.renders) batches=\(stats.batches)")
        #expect(stats.bytesFed >= seconds * 1000 * 81)
        let tail = String(decoding: terminal.getBufferAsData(), as: UTF8.self)
        #expect(tail.contains("STREAM_FINISHED"))
        #expect(tail.contains(String(format: "%08d", seconds * 1000 - 1)))
    }
    print("PTY send-to-parse p95=\(percentile95(echoes)) ms. Render samples=\(draws.count)")
    if draws.count == 60 {
        print("PTY send-to-next-draw p95=\(percentile95(draws)) ms")
    } else {
        Issue.record("绘制样本不足 \(draws.count)/60，未计算绘制 P95。窗口不可见时缺少 \(missedWhileOccluded) 次，请保持显示器唤醒、窗口可见后复测。")
    }
    print("Focus p95=\(percentile95(focusTimes)) ms, tab p95=\(percentile95(tabTimes)) ms, n=\(tabTimes.count)")
    if seconds >= 60 {
        input.send(txt: "\u{3}")
        try await Task.sleep(for: .seconds(1))
        let idle = processUsage()
        let cpu = clock()
        let hiddenStart = hidden.diagnostics.renders
        try await Task.sleep(for: .seconds(60))
        print("Idle CPU: \(100 * Double(clock() - cpu) / Double(CLOCKS_PER_SEC) / 60)%")
        reportUsage("Idle", since: idle)
        #expect(hidden.diagnostics.renders == hiddenStart)
        print("Before recycle resident=\(residentMiB()) MiB")
        var children = [pid_t]()
        let released = NSHashTable<NSView>.weakObjects()
        for index in 1...50 {
            let pane = ShellPane(key: UUID(), directory: space.project.directory, space: space)
            released.add(pane)
            released.add(pane.terminal)
            pane.launch()
            try await Task.sleep(for: .milliseconds(90))
            let pid = pane.terminal.process.shellPid
            try #require(pid > 0)
            children.append(pid)
            pane.stop()
            if index.isMultiple(of: 10) { print("Recycled \(index), resident=\(residentMiB()) MiB") }
        }
        try await Task.sleep(for: .seconds(3))
        let remaining = children.filter { kill($0, 0) == 0 }
        print("After recycle resident=\(residentMiB()) MiB, active children=\(remaining.count), retained views=\(released.allObjects.count)")
        #expect(remaining.isEmpty)
        #expect(released.allObjects.isEmpty)
    }
}
