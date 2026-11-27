import XCTest
@testable import RelayCore

extension CollaborationTests {
    func testSubtaskHandoffPreservesScopeProgressAndRewiresDependenciesAcrossRelaunch() throws {
        guard let tmux = ProcessInfo.processInfo.environment["RELAY_TMUX"] else { throw XCTSkip("Set RELAY_TMUX") }
        let backend = TerminalBackend(executable: tmux, socket: "relay-handoff-" + UUID().uuidString)
        let task = try task()
        var a = try child(task, "前置任务"); a.progress = .done
        var source = try child(task, "页面", existing: [a], dependencies: [a.id]); source.progress = .review; source.notes = "已完成表单，待验证接口"
        let dependent = try child(task, "联调", existing: [a, source], dependencies: [source.id])
        try change(source, name: "page.txt", content: "source work\n")
        let state = WorkbenchState(sessions: [a, source, dependent], tasks: [task])
        let original = try service.handoffPreview(source)
        let result = try service.receiveSubtask(source, state: state, agent: .deepseek, executable: "/bin/zsh", arguments: [], fingerprint: original.fingerprint, backend: backend)
        let target = result.target
        XCTAssertNotEqual(target.id, source.id); XCTAssertNotEqual(target.worktree, source.worktree)
        XCTAssertEqual(target.taskID, source.taskID); XCTAssertEqual(target.title, source.title)
        XCTAssertEqual(target.scope, source.scope); XCTAssertEqual(target.progress, source.progress)
        XCTAssertEqual(target.dependencyIDs, [a.id]); XCTAssertEqual(target.handoffFromID, source.id)
        XCTAssertEqual(result.state.sessions.first { $0.id == source.id }?.supersededBy, target.id)
        XCTAssertEqual(result.state.sessions.first { $0.id == dependent.id }?.dependencyIDs, [target.id])
        XCTAssertEqual(try String(contentsOfFile: target.worktree + "/page.txt", encoding: .utf8), "source work\n")
        XCTAssertEqual(try service.handoffPreview(source).fingerprint, original.fingerprint)
        XCTAssertFalse(backend.exists(target), "Target Agent must not be started")
        XCTAssertTrue(target.notes.contains(source.notes)); XCTAssertTrue(target.notes.contains("主任务与分工说明"))
        try service.store.saveState(result.state)
        XCTAssertEqual(try service.store.loadState(), result.state)
        XCTAssertThrowsError(try service.receiveSubtask(source, state: result.state, agent: .codex, executable: "/bin/zsh", arguments: [], fingerprint: original.fingerprint, backend: backend))
        XCTAssertThrowsError(try service.validateDependencies(dependent, sessions: result.state.sessions), "Stale dependencies must not be satisfied by archived sources")
        var completed = result.state.sessions
        completed[completed.firstIndex { $0.id == target.id }!].progress = .done
        let rewired = try XCTUnwrap(completed.first { $0.id == dependent.id })
        XCTAssertNoThrow(try service.validateDependencies(rewired, sessions: completed))
        let brief = try service.brief(task: task, session: target, sessions: completed)
        let text = try String(contentsOf: brief, encoding: .utf8)
        XCTAssertEqual(text.components(separatedBy: "；范围：页面").count - 1, 1, "Archived source must not appear twice in the active task brief")
    }
    func testSubtaskHandoffInvalidatesIntegrationAndBlocksRunningOrStaleSource() throws {
        guard let tmux = ProcessInfo.processInfo.environment["RELAY_TMUX"] else { throw XCTSkip("Set RELAY_TMUX") }
        let backend = TerminalBackend(executable: tmux, socket: "relay-handoff-" + UUID().uuidString)
        defer { _ = try? backend.invoke(["kill-server"]) }
        var (task, source, other) = try fixture()
        let integration = try service.prepareIntegration(task: task, sources: [source, other], backend: stopped)
        task.integration = integration.snapshot; task.accepted = true
        task.validation = try service.makeValidation(task: task, sessions: [source, other, integration.session], command: "/bin/cat")
        let state = WorkbenchState(sessions: [source, other, integration.session], tasks: [task])
        let preview = try service.handoffPreview(source)
        try backend.start(source)
        XCTAssertThrowsError(try service.receiveSubtask(source, state: state, agent: .deepseek, executable: "/bin/zsh", arguments: [], fingerprint: preview.fingerprint, backend: backend))
        try backend.stop(source)
        try backend.start(integration.session)
        XCTAssertThrowsError(try service.receiveSubtask(source, state: state, agent: .deepseek, executable: "/bin/zsh", arguments: [], fingerprint: preview.fingerprint, backend: backend))
        try backend.stop(integration.session)
        let check = service.validationSession(try XCTUnwrap(task.validation), integration: integration.session)
        try backend.start(check)
        XCTAssertThrowsError(try service.receiveSubtask(source, state: state, agent: .deepseek, executable: "/bin/zsh", arguments: [], fingerprint: preview.fingerprint, backend: backend))
        try backend.stop(check)
        let result = try service.receiveSubtask(source, state: state, agent: .deepseek, executable: "/bin/zsh", arguments: [], fingerprint: preview.fingerprint, backend: backend)
        XCTAssertNil(result.state.tasks[0].integration); XCTAssertNil(result.state.tasks[0].validation)
        XCTAssertFalse(result.state.tasks[0].accepted)
        XCTAssertEqual(result.state.sessions.filter { $0.taskID == task.id && !$0.isArchived && $0.isIntegration != true }.count, 2)
        XCTAssertThrowsError(try service.validateSnapshot(task: task, sessions: result.state.sessions), "Old integration cannot validate new session identities")
    }
}
