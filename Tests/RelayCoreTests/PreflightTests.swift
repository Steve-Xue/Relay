import XCTest
@testable import RelayCore

extension RelayCoreTests {
    func testDeepSeekProfileInspectionSeparatesWebFromDelegation() throws {
        let session = try create(.deepseek)
        let web = session.deepSeekHome.appendingPathComponent("profiles/web")
        try FileManager.default.createDirectory(at: web, withIntermediateDirectories: true)
        try write(#"{"dependencies":{"example-plugin":"private-version"},"dsh":{"profile":{"bundles":["web-bundle"]}}}"#, "package.json", in: web)
        let profiles = service.deepSeekProfiles(session)
        let headless = try XCTUnwrap(profiles.first { $0.title.contains("headless") })
        let browser = try XCTUnwrap(profiles.first { $0.title.contains("web") })
        XCTAssertTrue(headless.detail.contains("尚无"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: session.deepSeekHome.appendingPathComponent("profiles/headless").path))
        XCTAssertTrue(browser.detail.contains("web-bundle"))
        XCTAssertTrue(browser.detail.contains("example-plugin"))
        XCTAssertFalse(browser.detail.contains("private-version"))
    }

    func testHandoffPreviewIncludesCommittedStagedAndUnstagedAndListsExclusions() throws {
        let source = try create()
        let tree = URL(fileURLWithPath: source.worktree)
        try write("committed", "committed.txt", in: tree)
        try git(["add", "committed.txt"], in: tree); try git(["commit", "-m", "source work"], in: tree)
        let unusual = "暂存\t换行\n.txt"
        try write("staged", unusual, in: tree); try git(["add", unusual], in: tree)
        try write("unstaged", "tracked.txt", in: tree)
        try write("not copied", "new-file.txt", in: tree)
        try write(".env\nnode_modules/\n", ".gitignore", in: tree)
        try write("SECRET_SENTINEL", ".env", in: tree)
        try FileManager.default.createDirectory(at: tree.appendingPathComponent("node_modules"), withIntermediateDirectories: true)
        try write("ignored dependency", "node_modules/library.js", in: tree)
        let preview = try service.handoffPreview(source)
        XCTAssertEqual(Set(preview.tracked.map(\.path)), ["committed.txt", unusual, "tracked.txt"])
        XCTAssertEqual(Set(preview.untracked), [".gitignore", "new-file.txt"])
        XCTAssertEqual(Set(preview.ignored), [".env", "node_modules/"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: service.store.root.appendingPathComponent("handoffs").path), "A preview must not export or create worktrees")
        XCTAssertEqual(try service.handoffPreview(source).fingerprint, preview.fingerprint)
        let bundle = try service.handoff(source, expectedFingerprint: preview.fingerprint)
        let patch = try String(contentsOf: bundle.appendingPathComponent("changes.patch"), encoding: .utf8)
        XCTAssertFalse(patch.contains("SECRET_SENTINEL"))
        XCTAssertFalse(patch.contains("new-file.txt"))
        let notes = try String(contentsOf: bundle.appendingPathComponent("HANDOFF.md"), encoding: .utf8)
        XCTAssertTrue(notes.contains("node_modules/"))
        XCTAssertFalse(notes.contains("SECRET_SENTINEL"))
    }
    func testStalePreviewRejectsTransferBeforeCreatingDestination() throws {
        let source = try create()
        let preview = try service.handoffPreview(source)
        try write("changed after review", "tracked.txt", in: URL(fileURLWithPath: source.worktree))
        XCTAssertThrowsError(try service.receive(source, agent: .shell, executable: "/bin/zsh", arguments: [], expectedFingerprint: preview.fingerprint))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: service.store.root.appendingPathComponent("worktrees").path).count, 1)
    }
    func testInspectionRejectsBackendErrorsAndEmptyResponses() throws {
        let source = try create()
        for path in ["/usr/bin/false", "/usr/bin/true", "/missing/backend"] {
            let backend = TerminalBackend(executable: path, socket: "relay-test-unused")
            XCTAssertThrowsError(try backend.inspectedState(source))
            let report = service.launchReport(source, backend: backend)
            XCTAssertFalse(report.canLaunch)
            let preview = try service.handoffPreview(source)
            XCTAssertThrowsError(try service.verifyHandoffPreview(source, fingerprint: preview.fingerprint, backend: backend))
        }
    }
    func testLaunchInspectionReportsMissingProgramWithoutExecutingIt() throws {
        guard let tmux = ProcessInfo.processInfo.environment["RELAY_TMUX"] else { throw XCTSkip("Set RELAY_TMUX") }
        let source = try create()
        let backend = TerminalBackend(executable: tmux, socket: "relay-preflight-" + UUID().uuidString)
        var missing = source; missing.executable = "/missing/codex"
        XCTAssertFalse(service.launchReport(missing, backend: backend).canLaunch)
        XCTAssertTrue(service.launchReport(source, backend: backend).canLaunch)
        XCTAssertEqual(try backend.inspectedState(source), .absent)
        XCTAssertFalse(backend.exists(source), "Read-only checks must not start a session")
        let preview = try service.handoffPreview(source)
        XCTAssertNoThrow(try service.verifyHandoffPreview(source, fingerprint: preview.fingerprint, backend: backend))
    }
    func testHandoffInspectionChecksBranchAndRunningSource() throws {
        guard let tmux = ProcessInfo.processInfo.environment["RELAY_TMUX"] else { throw XCTSkip("Set RELAY_TMUX") }
        let source = try create(.shell, args: ["-c", "exec /bin/cat"])
        let backend = TerminalBackend(executable: tmux, socket: "relay-preflight-" + UUID().uuidString)
        defer { _ = try? backend.invoke(["kill-server"]) }
        let preview = try service.handoffPreview(source)
        try backend.start(source)
        XCTAssertEqual(try backend.inspectedState(source), .running)
        XCTAssertThrowsError(try service.verifyHandoffPreview(source, fingerprint: preview.fingerprint, backend: backend))
        try backend.stop(source)
        XCTAssertNoThrow(try service.verifyHandoffPreview(source, fingerprint: preview.fingerprint, backend: backend))
        try git(["checkout", "-b", "different-branch"], in: URL(fileURLWithPath: source.worktree))
        XCTAssertThrowsError(try service.handoffPreview(source))
        XCTAssertFalse(service.launchReport(source, backend: backend).canLaunch)
    }
}
