import XCTest
@testable import RelayCore

final class CollaborationTests: XCTestCase {
    var directory: URL!
    var repository: URL!
    var service: WorkspaceService!
    var stopped: TerminalBackend!
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("collaboration ' 中文 " + UUID().uuidString)
        repository = directory.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
        let fixtureBackend = directory.appendingPathComponent("no-tmux-server")
        try "#!/bin/sh\nprintf '%s\\n' 'no server running on test socket' >&2\nexit 1\n"
            .write(to: fixtureBackend, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixtureBackend.path)
        stopped = TerminalBackend(executable: fixtureBackend.path)
        service = WorkspaceService(store: StateStore(root: directory.appendingPathComponent("state")))
        try git(["init"]); try git(["config", "user.name", "Relay Test"]); try git(["config", "user.email", "test@example.invalid"])
        try git(["config", "commit.gpgsign", "false"]); try git(["config", "core.hooksPath", "/dev/null"])
        try "base\n".write(to: repository.appendingPathComponent("shared.txt"), atomically: true, encoding: .utf8)
        try git(["add", "."]); try git(["commit", "-m", "fixture"])
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }
    @discardableResult func git(_ args: [String], cwd: String? = nil) throws -> String { try Runner.run("/usr/bin/git", ["-C", cwd ?? repository.path] + args).text }
    func task() throws -> CollaborationTask { try service.createTask(repository: repository.path, title: "登录功能", goal: "页面与接口", instructions: "返回 JSON", acceptance: "集成测试通过") }
    func child(_ task: CollaborationTask, _ title: String, existing: [Session] = [], dependencies: [UUID] = []) throws -> Session {
        try service.createSubtask(task: task, sessions: existing, title: title, agent: .shell, goal: title, scope: title, dependencies: dependencies, executable: "/bin/zsh", arguments: ["-l"])
    }
    func change(_ session: Session, name: String, content: String) throws {
        try content.write(toFile: session.worktree + "/" + name, atomically: true, encoding: .utf8)
        try git(["add", "--", name], cwd: session.worktree)
    }
    func fixture() throws -> (CollaborationTask, Session, Session) {
        let task = try task(); var a = try child(task, "页面"); var b = try child(task, "接口")
        try change(a, name: "page.txt", content: "page\n"); try change(b, name: "api.txt", content: "api\n")
        a.progress = .review; b.progress = .done
        return (task, a, b)
    }
    func testProjectSelectionExplainsNamesMissingFoldersAndUncommittedRepositories() throws {
        for (path, expected) in [("英语APP__TAEN", "不能只填写项目名称"), (directory.appendingPathComponent("missing").path, "找不到"), (directory.path, "还不是 Git 项目")] {
            XCTAssertThrowsError(try service.createTask(repository: path, title: "英语 App", goal: "", instructions: "", acceptance: "")) { error in
                XCTAssertTrue(error.localizedDescription.contains(expected), error.localizedDescription)
            }
        }
        let empty = directory.appendingPathComponent("New Project")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        try Runner.run("/usr/bin/git", ["-C", empty.path, "init"])
        XCTAssertThrowsError(try service.createTask(repository: empty.path, title: "英语 App", goal: "", instructions: "", acceptance: "")) { error in
            XCTAssertTrue(error.localizedDescription.contains("第一次提交"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: service.store.root.appendingPathComponent("workbench.json").path))
    }
    func testCreationDraftPreservesChineseTextAndDoesNotChangeSavedTasks() throws {
        let draft = TaskCreationDraft(repository: "英语APP__TAEN", title: "实现英语能力突破", goal: "完整运行", instructions: "参考英语应用", acceptance: "实现主要功能")
        try service.store.saveTaskDraft(draft)
        XCTAssertEqual(try service.store.loadTaskDraft(), draft)
        XCTAssertTrue(try service.store.loadState().tasks.isEmpty)
        try service.store.saveTaskDraft(TaskCreationDraft())
        XCTAssertEqual(try service.store.loadTaskDraft(), TaskCreationDraft())
    }
    func testLegacyMigrationAndAtomicStatePreserveStandaloneSessions() throws {
        let standalone = try service.create(repository: repository.path, title: "旧会话", agent: .shell, goal: "", executable: "/bin/zsh", arguments: [])
        try service.store.save([standalone])
        let legacyBytes = try Data(contentsOf: service.store.root.appendingPathComponent("sessions.json"))
        var state = try service.store.loadState()
        XCTAssertEqual(state.sessions, [standalone]); XCTAssertTrue(state.tasks.isEmpty)
        let task = try task(); state.tasks.append(task); state.sessions.append(try child(task, "页面"))
        try service.store.saveState(state)
        XCTAssertEqual(try service.store.loadState(), state)
        XCTAssertEqual(try Data(contentsOf: service.store.root.appendingPathComponent("sessions.json")), legacyBytes)
        try Data("corrupt".utf8).write(to: service.store.root.appendingPathComponent("workbench.json"))
        XCTAssertThrowsError(try service.store.loadState())
    }
    func testSubtasksShareFrozenBaseEvenWhenOriginalBranchAdvances() throws {
        let task = try task()
        try "later".write(to: repository.appendingPathComponent("later.txt"), atomically: true, encoding: .utf8)
        try git(["add", "."]); try git(["commit", "-m", "main advances"])
        let a = try child(task, "页面"), b = try child(task, "接口")
        XCTAssertEqual(a.baseCommit, task.baseCommit); XCTAssertEqual(b.baseCommit, task.baseCommit)
        XCTAssertFalse(FileManager.default.fileExists(atPath: a.worktree + "/later.txt")); XCTAssertNotEqual(a.branch, b.branch)
    }
    func testDependenciesAreEnforcedAndForeignDependenciesAreRejected() throws {
        let task = try task(); var a = try child(task, "接口定义")
        let b = try child(task, "页面", existing: [a], dependencies: [a.id])
        XCTAssertThrowsError(try service.validateDependencies(b, sessions: [a, b]))
        a.progress = .done
        XCTAssertNoThrow(try service.validateDependencies(b, sessions: [a, b]))
        XCTAssertThrowsError(try child(task, "错误依赖", existing: [a], dependencies: [UUID()]))
        let brief = try service.brief(task: task, session: b, sessions: [a, b])
        XCTAssertTrue(try String(contentsOf: brief, encoding: .utf8).contains("接口定义"))
    }
    func testIntegrationCombinesIndependentChangesAndKeepsMainAndSourcesUntouched() throws {
        let (original, a, b) = try fixture()
        let beforeA = try service.digest(a), beforeB = try service.digest(b)
        let result = try service.prepareIntegration(task: original, sources: [a, b], backend: stopped)
        XCTAssertTrue(result.snapshot.allApplied); XCTAssertTrue(result.snapshot.conflicts.isEmpty)
        XCTAssertEqual(try String(contentsOfFile: result.session.worktree + "/page.txt", encoding: .utf8), "page\n")
        XCTAssertEqual(try String(contentsOfFile: result.session.worktree + "/api.txt", encoding: .utf8), "api\n")
        XCTAssertEqual(try service.digest(a), beforeA); XCTAssertEqual(try service.digest(b), beforeB)
        XCTAssertEqual(try git(["status", "--porcelain"]), "")
        var task = original; task.integration = result.snapshot
        XCTAssertNoThrow(try service.validateSnapshot(task: task, sessions: [a, b, result.session]))
        try change(a, name: "page.txt", content: "changed later")
        XCTAssertThrowsError(try service.validateSnapshot(task: task, sessions: [a, b, result.session]))
    }
    func testConflictsArePreservedAndDoNotClaimCompleteIntegration() throws {
        let task = try task(); var a = try child(task, "A"); var b = try child(task, "B")
        try change(a, name: "shared.txt", content: "one\n"); try change(b, name: "shared.txt", content: "two\n")
        a.progress = .done; b.progress = .review
        let result = try service.prepareIntegration(task: task, sources: [a, b], backend: stopped)
        XCTAssertFalse(result.snapshot.allApplied); XCTAssertTrue(result.snapshot.conflicts.contains("shared.txt"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.snapshot.reportPath))
        XCTAssertEqual(try String(contentsOfFile: a.worktree + "/shared.txt", encoding: .utf8), "one\n")
        var blocked = task; blocked.integration = result.snapshot
        XCTAssertThrowsError(try service.makeValidation(task: blocked, sessions: [a, b, result.session], command: "true"))
    }
    func testIncompleteAndUntrackedSubtasksCannotBeIntegrated() throws {
        let task = try task(); var a = try child(task, "A")
        XCTAssertThrowsError(try service.prepareIntegration(task: task, sources: [a], backend: stopped))
        a.progress = .review
        try "local".write(toFile: a.worktree + "/local.txt", atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try service.prepareIntegration(task: task, sources: [a], backend: stopped))
    }
    func testIntegrationRejectsUnconfirmedBackendState() throws {
        let (task, a, b) = try fixture()
        let unavailable = TerminalBackend(executable: "/usr/bin/false")
        XCTAssertThrowsError(try service.prepareIntegration(task: task, sources: [a, b], backend: unavailable)) { error in
            XCTAssertTrue(error.localizedDescription.contains("无法确认终端状态"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: service.store.root.appendingPathComponent("integrations").path))
    }
    func testRealValidationPreservesExitCodeAndRejectsStaleAcceptance() throws {
        guard let tmux = ProcessInfo.processInfo.environment["RELAY_TMUX"] ?? Runner.find("tmux") else { throw XCTSkip("Set RELAY_TMUX") }
        let backend = TerminalBackend(executable: tmux, socket: "relay-collaboration-" + UUID().uuidString)
        defer { _ = try? backend.invoke(["kill-server"]) }
        let (original, a, b) = try fixture()
        let result = try service.prepareIntegration(task: original, sources: [a, b], backend: backend)
        var task = original; task.integration = result.snapshot
        let sessions = [a, b, result.session]
        for (command, expected) in [("printf 'test output\\n'; exit 7", 7), ("test -f page.txt && test -f api.txt", 0)] {
            let run = try service.makeValidation(task: task, sessions: sessions, command: command)
            let runtime = service.validationSession(run, integration: result.session)
            try backend.start(runtime)
            let deadline = Date().addingTimeInterval(5)
            while (service.validationExitCode(run) == nil || backend.isRunning(runtime)) && Date() < deadline { Thread.sleep(forTimeInterval: 0.03) }
            XCTAssertEqual(service.validationExitCode(run), expected)
            XCTAssertTrue(backend.exists(runtime), "Instant command exit must retain its terminal")
            task.validation = run
            if expected != 0 { XCTAssertThrowsError(try service.accept(task: task, sessions: sessions, backend: backend)) }
            else { XCTAssertNoThrow(try service.accept(task: task, sessions: sessions, backend: backend)) }
        }
        try change(result.session, name: "page.txt", content: "modified after passing test")
        XCTAssertThrowsError(try service.accept(task: task, sessions: sessions, backend: backend))
    }
}
