import XCTest
@testable import RelayCore

final class RelayCoreTests: XCTestCase {
    var directory: URL!
    var repo: URL!
    var service: WorkspaceService!
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("relay tests ' 中文 " + UUID().uuidString)
        repo = directory.appendingPathComponent("repository")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        service = WorkspaceService(store: StateStore(root: directory.appendingPathComponent("state")))
        try git(["init"])
        try git(["config", "user.name", "Relay Test"])
        try git(["config", "user.email", "relay@example.invalid"])
        try git(["config", "commit.gpgsign", "false"])
        try git(["config", "core.hooksPath", "/dev/null"])
        try write("initial\n", "tracked.txt", in: repo)
        try git(["add", "."])
        try git(["commit", "-m", "fixture"])
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }
    @discardableResult func git(_ args: [String], in path: URL? = nil) throws -> String {
        try Runner.run("/usr/bin/git", ["-C", (path ?? repo).path] + args).text
    }
    func write(_ text: String, _ name: String, in path: URL) throws {
        try text.write(to: path.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }
    func create(_ agent: Agent = .shell, args: [String] = ["-l"]) throws -> Session {
        try service.create(repository: repo.path, title: "任务", agent: agent, goal: "验证隔离", executable: "/bin/zsh", arguments: args)
    }
    func testIndependentWorktreesDoNotInheritDirtyMain() throws {
        try write("dirty main\n", "tracked.txt", in: repo)
        let a = try create(.codex), b = try create(.deepseek)
        XCTAssertNotEqual(a.branch, b.branch)
        XCTAssertNotEqual(a.worktree, b.worktree)
        try write("agent A\n", "tracked.txt", in: URL(fileURLWithPath: a.worktree))
        XCTAssertEqual(try String(contentsOf: URL(fileURLWithPath: b.worktree).appendingPathComponent("tracked.txt"), encoding: .utf8), "initial\n")
        XCTAssertEqual(try String(contentsOf: repo.appendingPathComponent("tracked.txt"), encoding: .utf8), "dirty main\n")
    }
    func testPersistenceRoundTripAndCorruptionIsReported() throws {
        let session = try create()
        try service.store.save([session])
        XCTAssertEqual(try service.store.load(), [session])
        try Data("invalid json".utf8).write(to: service.store.root.appendingPathComponent("sessions.json"))
        XCTAssertThrowsError(try service.store.load())
    }
    func testReceiveIncludesCommittedStagedAndUnstagedChanges() throws {
        var source = try create(.codex)
        source.notes = "已运行本地检查；接下来测试 UI"
        let tree = URL(fileURLWithPath: source.worktree)
        try write("committed\n", "committed.txt", in: tree)
        try git(["add", "."], in: tree); try git(["commit", "-m", "agent work"], in: tree)
        try write("staged\n", "staged.txt", in: tree); try git(["add", "."], in: tree)
        try write("unstaged\n", "tracked.txt", in: tree)
        let target = try service.receive(source, agent: .deepseek, executable: "/bin/zsh", arguments: ["-l"])
        let result = URL(fileURLWithPath: target.worktree)
        for name in ["committed.txt", "staged.txt", "tracked.txt"] {
            XCTAssertEqual(try Data(contentsOf: result.appendingPathComponent(name)), try Data(contentsOf: tree.appendingPathComponent(name)))
        }
        XCTAssertNotEqual(source.branch, target.branch)
        XCTAssertTrue(target.notes.contains(source.notes))
        XCTAssertTrue(try service.handoffPreview(target).untracked.isEmpty)
        let second = try service.receive(target, agent: .codex, executable: "/bin/zsh", arguments: [])
        XCTAssertEqual(try service.handoffPatch(second), try service.handoffPatch(source))
        XCTAssertEqual(try git(["status", "--porcelain"]), "")
    }
    func testUntrackedFilesBlockReceivingAndAreNotExported() throws {
        let source = try create()
        try write("secret-value", "local-secret.txt", in: URL(fileURLWithPath: source.worktree))
        XCTAssertThrowsError(try service.receive(source, agent: .deepseek, executable: "/bin/zsh", arguments: []))
        let bundle = try service.handoff(source)
        let text = try String(contentsOf: bundle.appendingPathComponent("HANDOFF.md"), encoding: .utf8)
        XCTAssertTrue(text.contains("local-secret.txt"))
        XCTAssertFalse(text.contains("secret-value"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: bundle.path).sorted(), ["HANDOFF.md", "changes.patch"])
    }
    func testShellQuotingPreservesMetacharacters() throws {
        let malicious = "hello ' ; $(touch \(directory.path)/unexpected) `id` 中文\nnext"
        let result = try Runner.run("/bin/zsh", ["-c", ShellQuote.command(["/usr/bin/printf", "%s", malicious])])
        XCTAssertEqual(result.text, malicious)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("unexpected").path))
    }
    func testInvalidExecutableDoesNotCreateWorktree() throws {
        XCTAssertThrowsError(try service.create(repository: repo.path, title: "", agent: .shell, goal: "", executable: "/not/installed", arguments: []))
        XCTAssertFalse(FileManager.default.fileExists(atPath: service.store.root.appendingPathComponent("worktrees").path))
    }
    func testTmuxPersistsAndCanReconnectAndStop() throws {
        guard let tmux = ProcessInfo.processInfo.environment["RELAY_TMUX"] ?? Runner.find("tmux") else { throw XCTSkip("Set RELAY_TMUX to run real backend integration") }
        let backend = TerminalBackend(executable: tmux, socket: "relay-test-" + UUID().uuidString)
        defer { _ = try? backend.invoke(["kill-server"]) }
        let session = try create(args: ["-c", "printf 'RELAY_READY\\n'; exec /bin/cat"])
        try backend.start(session)
        XCTAssertTrue(backend.exists(session))
        try backend.invoke(["send-keys", "-t", session.terminalName, "RECONNECTED", "Enter"])
        let deadline = Date().addingTimeInterval(3)
        var captured = ""
        repeat { captured = try backend.capture(session) } while !captured.contains("RECONNECTED") && Date() < deadline
        XCTAssertTrue(captured.contains("RELAY_READY"))
        XCTAssertTrue(captured.contains("RECONNECTED"))
        let reconnected = TerminalBackend(executable: tmux, socket: backend.socket)
        try reconnected.start(session) // idempotent: must preserve existing process and output
        XCTAssertTrue(try reconnected.capture(session).contains("RECONNECTED"))
        try reconnected.stop(session)
        XCTAssertFalse(backend.exists(session))
    }
}
