import XCTest
import SwiftUI
import AppKit
import RelayCore
import SwiftTerm
@testable import RelayWorkbench

@MainActor
final class WorkbenchUITests: XCTestCase {
    func fixture() throws -> (URL, WorkbenchModel, CollaborationTask) {
        _ = NSApplication.shared
        NSApp.appearance = NSAppearance(named: .aqua)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("relay-ui-" + UUID().uuidString)
        let repo = root.appendingPathComponent("Example App")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try Runner.run("/usr/bin/git", ["-C", repo.path, "init"])
        try Runner.run("/usr/bin/git", ["-C", repo.path, "-c", "user.name=Relay", "-c", "user.email=relay@example.invalid", "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null", "commit", "--allow-empty", "-m", "UI fixture"])
        let store = StateStore(root: root.appendingPathComponent("state")); let service = WorkspaceService(store: store)
        let task = try service.createTask(repository: repo.path, title: "登录与账号体系", goal: "为应用增加登录入口，让页面、接口和验证在一个任务中协同推进。", instructions: "登录接口：POST /auth/login\n返回 user、token；错误信息使用统一格式。\n接口调整前先确认，再继续实现。", acceptance: "页面状态完整，接口校验清楚。\n合并后的登录流程通过集成测试。")
        var a = try service.createSubtask(task: task, sessions: [], title: "登录页面与交互", agent: .codex, goal: "完成表单、加载状态和错误提示。", scope: "页面与表单，不修改服务端", dependencies: [], executable: "/bin/zsh", arguments: [])
        var b = try service.createSubtask(task: task, sessions: [a], title: "登录接口与数据校验", agent: .deepseek, goal: "实现约定接口，覆盖异常输入。", scope: "接口实现与服务端测试", dependencies: [], executable: "/bin/zsh", arguments: [])
        a.progress = .review; b.progress = .waiting
        try store.saveState(WorkbenchState(sessions: [a, b], tasks: [task]))
        return (root, WorkbenchModel(root: store.root, backendExecutable: "/usr/bin/false"), task)
    }
    func render<V: View>(_ view: V, name: String, size: NSSize = NSSize(width: 1420, height: 900), settlingTime: TimeInterval = 0.4, scheme: ColorScheme = .light) throws {
        let hosting = NSHostingView(rootView: view.frame(width: size.width, height: size.height).background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, scheme))
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(settlingTime))
        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return XCTFail("Unable to render native view") }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        XCTAssertGreaterThan(data.count, 10000, "Snapshot should contain the actual interface")
        if let output = ProcessInfo.processInfo.environment["RELAY_PREVIEW_DIR"] {
            try FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true)
            try data.write(to: URL(fileURLWithPath: output).appendingPathComponent(name + ".png"))
        }
        window.contentView = nil
    }
    func testNativeTaskOverviewAndParallelLayoutRender() throws {
        let (root, model, task) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try XCTUnwrap(model.children(task).first)
        try "Sample UI revision\n".write(
            to: URL(fileURLWithPath: session.worktree).appendingPathComponent("sample.txt"),
            atomically: true, encoding: .utf8
        )
        try Runner.run("/usr/bin/git", ["add", "--", "sample.txt"], cwd: session.worktree)
        try Runner.run("/usr/bin/git", [
            "-c", "user.name=Relay", "-c", "user.email=relay@example.invalid",
            "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null", "commit", "-m", "UI example"
        ], cwd: session.worktree)
        try render(WorkbenchView(model: model), name: "task-overview")
        try render(TaskWorkspaceView(model: model, task: task, tab: 1), name: "parallel-work")
        try render(WorkbenchView(model: model), name: "task-overview-compact", size: NSSize(width: 1100, height: 740))
        try render(TaskWorkspaceView(model: model, task: task, tab: 1), name: "parallel-compact", size: NSSize(width: 856, height: 700))
        try render(WorkbenchView(model: model), name: "task-overview-dark", size: NSSize(width: 1100, height: 740), scheme: .dark)
        try render(TaskWorkspaceView(model: model, task: task, tab: 1), name: "parallel-dark", size: NSSize(width: 856, height: 700), scheme: .dark)
    }
    func testRequirementsEditsPersistAndRejectStaleDraft() throws {
        let (root, model, task) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        var draft = task
        draft.title = "新版目标"
        draft.goal = "增加发音示例"
        draft.acceptance = "逐词提供音标"
        try model.saveRequirements(draft)
        let saved = try XCTUnwrap(model.service.store.loadState().tasks.first)
        XCTAssertEqual(saved.goal, draft.goal)
        XCTAssertEqual(saved.acceptance, draft.acceptance)
        XCTAssertEqual(saved.title, draft.title)
        XCTAssertNotNil(saved.requirementsRevision)
        try model.saveRequirements(saved)
        XCTAssertThrowsError(try model.saveRequirements(task))
        XCTAssertEqual(model.tasks.first, saved)
    }

    func testCreationFormsRenderWithLongDraftAndBusyState() throws {
        let (root, model, task) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        model.saveTaskDraft(TaskCreationDraft(repository: task.repository, title: "登录与账号体系", goal: task.goal,
            instructions: String(repeating: "接口变更前先确认，所有 Agent 按约定协作。\n", count: 20), acceptance: task.acceptance))
        try render(NewTaskView(model: model), name: "new-task", size: NSSize(width: 620, height: 660))
        model.busy = true
        try render(NewTaskView(model: model), name: "new-task-busy", size: NSSize(width: 620, height: 660))
        model.newSessionTaskID = task.id
        try render(NewSessionView(model: model), name: "new-subtask-busy", size: NSSize(width: 620, height: 600))
    }
    func testArtifactInboxRendersPendingAndVerifiedDelivery() throws {
        let (root, model, task) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let participants = model.children(task)
        let source = try XCTUnwrap(participants.first { $0.agent == .deepseek })
        let recipient = try XCTUnwrap(participants.first { $0.agent == .codex })
        let file = URL(fileURLWithPath: source.worktree).appendingPathComponent("results.csv")
        try Data("id,result\n1,ok\n".utf8).write(to: file)
        let delivery = try model.service.publishArtifact(
            task: task, sender: source, recipient: recipient,
            title: "清洗结果 v001", summary: "输入 v3，1 条记录。", files: [file]
        )
        let inbox = ArtifactInboxView(service: model.service, task: task, session: recipient, participants: participants)
        try render(inbox, name: "artifact-inbox-pending", size: NSSize(width: 660, height: 560))
        try model.service.verifyArtifact(delivery.manifest, as: recipient)
        try render(inbox, name: "artifact-inbox-verified", size: NSSize(width: 660, height: 560), scheme: .dark)
    }
    func testEnvironmentInspectionAndHandoffReviewRender() throws {
        let (root, model, _) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try XCTUnwrap(model.sessions.first)
        let report = model.service.launchReport(source, backend: model.backend, sessions: model.sessions)
        XCTAssertFalse(report.canLaunch)
        try render(LaunchInspectionView(report: report), name: "launch-inspection", size: NSSize(width: 580, height: 530))
        try render(HandoffExportView(model: model, source: source), name: "handoff-review", size: NSSize(width: 620, height: 570))
        if let tmux = ProcessInfo.processInfo.environment["RELAY_TMUX"] {
            let ready = WorkbenchModel(root: model.service.store.root, backendExecutable: tmux, backendSocket: "relay-ui-inspection-" + UUID().uuidString)
            try "example change".write(to: URL(fileURLWithPath: source.worktree).appendingPathComponent("new-file.txt"), atomically: true, encoding: .utf8)
            try render(HandoffExportView(model: ready, source: source), name: "handoff-files", size: NSSize(width: 620, height: 570), settlingTime: 1.5)
            ready.transferSource = source
            try render(NewSessionView(model: ready), name: "handoff-target", size: NSSize(width: 620, height: 600), settlingTime: 1.5)
        }
    }
    func testStartDoesNotLaunchWhenBackendInspectionFails() async throws {
        let (root, model, _) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try XCTUnwrap(model.sessions.first)
        model.start(source)
        let deadline = Date().addingTimeInterval(5)
        while model.busy && Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertFalse(model.busy)
        XCTAssertTrue(model.error?.contains("终端后端") == true)
        XCTAssertEqual(model.sessions.first?.taskProgress, .review)
    }
    func testSubtaskHandoffPersistsAndArchivedSourceCannotRestart() async throws {
        let (root, original, task) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        guard let path = ProcessInfo.processInfo.environment["RELAY_TMUX"] else { throw XCTSkip("Set RELAY_TMUX") }
        let model = WorkbenchModel(root: original.service.store.root, backendExecutable: path, backendSocket: "relay-ui-transfer-" + UUID().uuidString)
        let source = try XCTUnwrap(model.sessions.first)
        model.remember(TaskLayout(tab: 1, left: source.id, zoomed: source.id), for: task)
        let preview = try model.service.handoffPreview(source)
        model.beginHandoff(source)
        model.create(repository: source.repository, title: source.title, agent: .deepseek, goal: source.goal, scope: "", dependencies: [], executable: "/bin/zsh", arguments: [], handoffFingerprint: preview.fingerprint)
        let deadline = Date().addingTimeInterval(10)
        while model.busy && Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertFalse(model.busy); XCTAssertNil(model.creationError)
        let target = try XCTUnwrap(model.current)
        XCTAssertEqual(target.handoffFromID, source.id); XCTAssertEqual(target.taskID, task.id)
        XCTAssertEqual(model.children(task).count, 2); XCTAssertEqual(target.scope, source.scope)
        XCTAssertEqual(target.taskProgress, source.taskProgress)
        XCTAssertFalse(try XCTUnwrap(model.backend).exists(target))
        let restored = WorkbenchModel(root: model.service.store.root, backendExecutable: path)
        XCTAssertEqual(restored.children(task).count, 2)
        XCTAssertTrue(restored.sessions.first { $0.id == source.id }?.isArchived == true)
        XCTAssertEqual(restored.layout(for: task), TaskLayout(tab: 1, left: target.id, zoomed: target.id))
        model.start(source)
        XCTAssertTrue(model.error?.contains("归档") == true)
        try render(SessionWorkspaceView(model: model, session: target), name: "subtask-handoff")
        let archived = try XCTUnwrap(model.sessions.first { $0.id == source.id })
        try render(SessionWorkspaceView(model: model, session: archived), name: "archived-source")
    }
    func testRecoveryAfterRelaunchCanRestartExitedSessionAndPreservesEvidenceUntilRequested() async throws {
        let (root, original, task) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        guard let path = ProcessInfo.processInfo.environment["RELAY_TMUX"] else { throw XCTSkip("Set RELAY_TMUX") }
        let socket = "relay-ui-recovery-" + UUID().uuidString
        let backend = TerminalBackend(executable: path, socket: socket)
        defer { _ = try? backend.invoke(["kill-server"]) }
        var source = try XCTUnwrap(original.sessions.first)
        source.agent = .shell; source.arguments = ["-c", "printf RECOVERY_OUTPUT; exit 7"]
        try original.service.store.saveState(WorkbenchState(sessions: [source], tasks: [task]))
        let model = WorkbenchModel(root: original.service.store.root, backendExecutable: path, backendSocket: socket)
        model.start(source)
        let deadline = Date().addingTimeInterval(10)
        while model.busy && Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        while try backend.inspectedState(source) == .running && Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        let restored = WorkbenchModel(root: model.service.store.root, backendExecutable: path, backendSocket: socket)
        let persisted = try XCTUnwrap(restored.sessions.first)
        XCTAssertNotNil(persisted.lastLaunchAt)
        XCTAssertEqual(restored.service.recovery(persisted, backend: backend).kind, .failedExit)
        XCTAssertTrue(try backend.capture(source).contains("RECOVERY_OUTPUT"))
        restored.refresh()
        while restored.details[source.id]?.recovery == nil && Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        try render(SessionWorkspaceView(model: restored, session: persisted), name: "recovery-exited")
        restored.start(persisted, restart: true)
        while restored.busy && Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertFalse(restored.busy); XCTAssertNil(restored.error)
        XCTAssertGreaterThan(try XCTUnwrap(restored.sessions.first?.lastLaunchAt), try XCTUnwrap(persisted.lastLaunchAt))
        restored.stop(try XCTUnwrap(restored.sessions.first))
        while restored.busy && Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertFalse(restored.busy)
        XCTAssertEqual(restored.service.recovery(try XCTUnwrap(restored.sessions.first), backend: backend).kind, .stopped)
    }
    func testFailedTaskCreationKeepsSheetOpenAndShowsInlineErrorWithoutLosingDraft() async throws {
        let (root, model, _) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let draft = TaskCreationDraft(repository: "英语APP__TAEN", title: "我的英语 App", goal: "实现主要功能", instructions: "共同约定", acceptance: "可以运行")
        model.saveTaskDraft(draft)
        model.showingTask = true
        let original = model.tasks
        model.createTask(repository: draft.repository, title: draft.title, goal: draft.goal, instructions: draft.instructions, acceptance: draft.acceptance)
        let deadline = Date().addingTimeInterval(5)
        while model.busy && Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertFalse(model.busy)
        XCTAssertTrue(model.showingTask)
        XCTAssertNil(model.error, "Errors belong inside the sheet, not behind it")
        XCTAssertTrue(model.creationError?.contains("不能只填写项目名称") == true)
        XCTAssertEqual(model.tasks, original)
        let restored = WorkbenchModel(root: model.service.store.root, backendExecutable: "/usr/bin/false")
        XCTAssertEqual(restored.taskDraft, draft)
    }
    func testConnectingRunningSubtaskPreservesConfirmedProgress() async throws {
        let (root, fixtureModel, _) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        guard let path = ProcessInfo.processInfo.environment["RELAY_TMUX"] else { throw XCTSkip("Set RELAY_TMUX") }
        let socket = "relay-ui-progress-" + UUID().uuidString
        let backend = TerminalBackend(executable: path, socket: socket)
        defer { _ = try? backend.invoke(["kill-server"]) }
        let model = WorkbenchModel(root: fixtureModel.service.store.root, backendExecutable: path, backendSocket: socket)
        let session = try XCTUnwrap(model.sessions.first)
        XCTAssertEqual(session.taskProgress, .review)
        try backend.start(session)
        model.start(session)
        let deadline = Date().addingTimeInterval(5)
        while model.busy && Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertFalse(model.busy)
        XCTAssertNil(model.error)
        XCTAssertEqual(model.sessions.first?.taskProgress, .review)
    }
    func testTerminalContainerReplacesCachedViewOnReconnect() throws {
        let (root, model, task) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        guard let backendPath = ProcessInfo.processInfo.environment["RELAY_TMUX"] else { throw XCTSkip("Set RELAY_TMUX") }
        let backend = TerminalBackend(executable: backendPath, socket: "relay-ui-reconnect-" + UUID().uuidString)
        defer { _ = try? backend.invoke(["kill-server"]) }
        let service = model.service
        let session = try service.createSubtask(task: task, sessions: [], title: "terminal test", agent: .shell, goal: "", scope: "", dependencies: [], executable: "/bin/zsh", arguments: ["-l"])
        try backend.start(session)
        // A local PTY client can be hosted and replaced without terminating its tmux-owned shell.
        let first = SwiftTerm.LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 500, height: 300))
        let second = SwiftTerm.LocalProcessTerminalView(frame: first.frame)
        let hosting = NSHostingView(rootView: TerminalSurface(terminal: first).environment(\.colorScheme, .light))
        hosting.frame = first.frame
        let window = NSWindow(contentRect: first.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = hosting; hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        XCTAssertNotNil(first.superview)
        let parent = try XCTUnwrap(first.superview)
        let lightBackground = first.nativeBackgroundColor
        hosting.rootView = TerminalSurface(terminal: first).environment(\.colorScheme, .dark)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        XCTAssertTrue(first.superview === parent)
        XCTAssertNotEqual(first.nativeBackgroundColor, lightBackground)

        hosting.rootView = TerminalSurface(terminal: second).environment(\.colorScheme, .dark)
        hosting.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        XCTAssertNil(first.superview); XCTAssertNotNil(second.superview)
        XCTAssertTrue(backend.isRunning(session))
        window.contentView = nil
    }

    func testRestoresWorkspaceLayoutAndReattachesToOriginalProcess() async throws {
        let (root, fixtureModel, task) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        guard let executable = ProcessInfo.processInfo.environment["RELAY_TMUX"] else { throw XCTSkip("Set RELAY_TMUX") }
        let backend = TerminalBackend(executable: executable, socket: "relay-ui-layout-" + UUID().uuidString)
        defer { _ = try? backend.invoke(["kill-server"]) }
        let store = fixtureModel.service.store
        var children = fixtureModel.children(task)
        children[0].agent = .shell
        children[0].arguments = ["-c", "printf 'RELAY_RESUME_MARKER\\n'; exec /bin/cat"]
        let left = children[0]
        let background = try fixtureModel.service.create(
            repository: task.repository, title: "后台会话", agent: .shell, goal: "",
            executable: "/bin/zsh", arguments: ["-c", "exec /bin/cat"]
        )
        try store.saveState(WorkbenchState(sessions: children + [background], tasks: [task]))
        try backend.start(left)
        try backend.start(background)
        let deadline = Date().addingTimeInterval(8)
        while !(try backend.capture(left)).contains("RELAY_RESUME_MARKER") && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let originalPID = try backend.invoke(["display-message", "-p", "-t", left.terminalName, "#{pane_pid}"]).text
        XCTAssertNotNil(Int(originalPID.trimmingCharacters(in: .whitespacesAndNewlines)))

        let model = WorkbenchModel(root: store.root, backendExecutable: executable, backendSocket: backend.socket)
        let layout = TaskLayout(tab: 1, left: left.id, right: children[1].id, zoomed: children[1].id)
        model.selected = background.id
        model.remember(layout, for: task)
        XCTAssertNotNil(model.terminal(for: left))
        model.detachTerminals()

        let reopened = WorkbenchModel(root: store.root, backendExecutable: executable, backendSocket: backend.socket)
        XCTAssertEqual(reopened.selected, background.id)
        XCTAssertEqual(reopened.layout(for: task), layout)
        reopened.selected = task.id
        reopened.refresh()
        while reopened.details[background.id]?.recovery == nil && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(reopened.details[background.id]?.recovery?.kind, .running)
        let reattached = try XCTUnwrap(reopened.terminal(for: left))
        defer { reattached.terminate() }
        XCTAssertTrue(try backend.capture(left).contains("RELAY_RESUME_MARKER"))
        XCTAssertEqual(try backend.invoke(["display-message", "-p", "-t", left.terminalName, "#{pane_pid}"]).text, originalPID)
    }
}
