import XCTest
@testable import RelayCore

extension RelayCoreTests {
    func testRecoveryDistinguishesMissingStoppedAndUnknownWithoutGuessingCompletion() throws {
        guard let tmux = ProcessInfo.processInfo.environment["RELAY_TMUX"] else { throw XCTSkip("Set RELAY_TMUX") }
        var session = try create()
        let backend = TerminalBackend(executable: tmux, socket: "relay-recovery-" + UUID().uuidString)
        XCTAssertEqual(service.recovery(session, backend: backend).kind, .ready)
        session.lastLaunchAt = Date(timeIntervalSince1970: 10)
        XCTAssertEqual(service.recovery(session, backend: backend).kind, .missing)
        session.lastStopAt = Date(timeIntervalSince1970: 20)
        XCTAssertEqual(service.recovery(session, backend: backend).kind, .stopped)
        XCTAssertEqual(service.recovery(session, backend: TerminalBackend(executable: "/usr/bin/false")).kind, .unknown)
        XCTAssertEqual(service.recovery(session, backend: nil).kind, .unknown)
        try service.store.saveState(WorkbenchState(sessions: [session]))
        XCTAssertEqual(try service.store.loadState().sessions.first, session)
    }
    func testRecoveryUsesRealExitCodesAndDoesNotRestartProcesses() throws {
        guard let tmux = ProcessInfo.processInfo.environment["RELAY_TMUX"] else { throw XCTSkip("Set RELAY_TMUX") }
        let backend = TerminalBackend(executable: tmux, socket: "relay-recovery-" + UUID().uuidString)
        defer { _ = try? backend.invoke(["kill-server"]) }
        for code in [0, 7] {
            let session = try create(.shell, args: ["-c", "exit \(code)"])
            try backend.start(session)
            let deadline = Date().addingTimeInterval(3)
            while try backend.inspectedState(session) == .running && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
            let observation = try backend.observation(session)
            XCTAssertEqual(observation.state, .exited)
            XCTAssertEqual(observation.exitCode, code)
            XCTAssertEqual(service.recovery(session, backend: backend).kind, code == 0 ? .cleanExit : .failedExit)
            XCTAssertTrue(backend.exists(session), "Inspection must retain dead-pane output")
            XCTAssertFalse(service.launchReport(session, backend: backend, forRestart: true).checks.contains { $0.level == .blocked })
        }
        let running = try create(.shell, args: ["-c", "exec /bin/cat"])
        try backend.start(running)
        XCTAssertEqual(service.recovery(running, backend: backend).kind, .running)
        XCTAssertFalse(service.launchReport(running, backend: backend, forRestart: true).canLaunch)
        XCTAssertTrue(backend.isRunning(running))
    }
}
