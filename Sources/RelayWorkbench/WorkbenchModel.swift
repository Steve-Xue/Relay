import SwiftUI
import AppKit
import RelayCore
import SwiftTerm

struct RuntimeDetails {
    var state = "未运行"
    var git = ""
    var diff = ""
    var recovery: SessionRecovery?
}

@MainActor
final class WorkbenchModel: ObservableObject {
    @Published var sessions: [Session] = []
    @Published private(set) var recentlyRemoved: [RemovedWorkspace] = []
    @Published var tasks: [CollaborationTask] = []
    @Published var selected: UUID? {
        didSet {
            guard selected != oldValue else { return }
            navigation.selected = selected
            saveNavigation()
        }
    }
    @Published var focusedTerminalID: UUID?
    @Published var error: String?
    @Published var creationError: String?
    @Published var taskDraft = TaskCreationDraft()
    @Published var notice = ""
    @Published var busy = false
    @Published var showingNew = false
    @Published var showingTask = false
    @Published var newSessionTaskID: UUID?
    @Published var transferSource: Session?
    @Published var handoffPreviewSession: Session?
    @Published var launchInspection: LaunchReport?
    @Published var details: [UUID: RuntimeDetails] = [:]
    @Published var terminalRevisions: [UUID: UUID] = [:]
    @Published private(set) var delegationActivities: [UUID: DelegationActivity] = [:]
    @Published var checkStates: [UUID: String] = [:]
    @Published var acceptanceValidity: [UUID: Bool] = [:]
    private var stateReadable = true
    private var navigation = WorkbenchNavigation()
    private var navigationReadable = true
    private var refreshing = false
    private var stateRevision = UUID()
    private var focusMonitor: Any?
    let service: WorkspaceService
    let backend: TerminalBackend?
    private let launchPath: (String) -> String
    private let helperOverride: URL?
    private var terminals: [UUID: LocalProcessTerminalView] = [:]
    var current: Session? { sessions.first { $0.id == selected } }
    var currentTask: CollaborationTask? { tasks.first { $0.id == selected || $0.id == current?.taskID } }
    var selectedTask: CollaborationTask? { tasks.first { $0.id == selected } }
    var newSessionTask: CollaborationTask? { tasks.first { $0.id == newSessionTaskID } }

    init(root overrideRoot: URL? = nil, backendExecutable: String? = nil, backendSocket: String = "relay-workbench",
         launchPath: @escaping (String) -> String = LaunchDefaults.path, helperOverride: URL? = nil) {
        let root = overrideRoot ?? ProcessInfo.processInfo.environment["RELAY_STATE_ROOT"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("RelayWorkbench")
        service = WorkspaceService(store: StateStore(root: root))
        self.launchPath = launchPath
        self.helperOverride = helperOverride
        let bundled = Bundle.main.resourceURL?.appendingPathComponent("bin/tmux").path
        backend = (backendExecutable ?? bundled.flatMap { FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil } ?? Runner.find("tmux")).map { TerminalBackend(executable: $0, socket: backendSocket) }
        do {
            let state = try service.store.loadState(); sessions = state.sessions; tasks = state.tasks
            recentlyRemoved = state.recentlyRemoved ?? []
            do { navigation = try service.store.loadNavigation() }
            catch {
                navigationReadable = false
                notice = "无法读取上次布局，本次使用默认布局。"
            }
            let saved = navigation.selected
            let exists = tasks.contains { $0.id == saved } || sessions.contains { $0.id == saved }
            selected = exists ? saved : (tasks.first?.id ?? sessions.first?.id)
        } catch { stateReadable = false; self.error = "无法读取会话数据，写入已禁用以避免覆盖：\(error.localizedDescription)" }
        taskDraft = (try? service.store.loadTaskDraft()) ?? TaskCreationDraft()
        focusMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown]) { [weak self] event in
            DispatchQueue.main.async { self?.syncTerminalFocus() }
            return event
        }
    }
    deinit { if let focusMonitor { NSEvent.removeMonitor(focusMonitor) } }
    private func syncTerminalFocus() {
        guard let responder = NSApp.keyWindow?.firstResponder as? NSView else { return }
        if let match = terminals.first(where: { responder === $0.value || responder.isDescendant(of: $0.value) }), focusedTerminalID != match.key {
            focusedTerminalID = match.key
        }
    }
    func children(_ task: CollaborationTask) -> [Session] { sessions.filter { $0.taskID == task.id && $0.isIntegration != true && !$0.isArchived } }
    func layout(for task: CollaborationTask) -> TaskLayout {
        let children = children(task)
        let initial = navigation.layouts[task.id] ?? TaskLayout(
            left: children.first?.id, right: children.dropFirst().first?.id
        )
        return reconcile(initial, for: task)
    }

    func reconcile(_ layout: TaskLayout, for task: CollaborationTask) -> TaskLayout {
        layout.reconciled(with: children(task), history: sessions.filter { $0.taskID == task.id })
    }

    func remember(_ layout: TaskLayout, for task: CollaborationTask) {
        let layout = reconcile(layout, for: task)
        guard navigation.layouts[task.id] != layout else { return }
        navigation.layouts[task.id] = layout
        saveNavigation()
    }

    private func saveNavigation() {
        guard stateReadable, navigationReadable else { return }
        do { try service.store.saveNavigation(navigation) }
        catch { notice = "无法保存工作区布局：\(error.localizedDescription)" }
    }
    func integration(_ task: CollaborationTask) -> Session? { sessions.first { $0.id == task.integration?.sessionID } }
    func checkSession(_ task: CollaborationTask) -> Session? {
        guard let run = task.validation, let integration = integration(task) else { return nil }
        return service.validationSession(run, integration: integration)
    }
    private func persist(sessions nextSessions: [Session]? = nil, tasks nextTasks: [CollaborationTask]? = nil, removed: [RemovedWorkspace]? = nil) throws {
        guard stateReadable else { throw WorkbenchError("数据无法读取，保存已禁用。") }
        var next = WorkbenchState(sessions: nextSessions ?? sessions, tasks: nextTasks ?? tasks)
        next.recentlyRemoved = removed ?? recentlyRemoved
        try service.store.saveState(next)
        if let removed { recentlyRemoved = removed }
        stateRevision = UUID()
        sessions = next.sessions; tasks = next.tasks
    }
    func removeWorkspace(_ entry: WorkspaceRemoval) {
        let removedTasks = tasks.filter { entry.includes($0) }
        let taskIDs = Set(removedTasks.map(\.id))
        let removedSessions = sessions.filter { session in
            session.taskID.map(taskIDs.contains) ?? (session.id == entry.standaloneID)
        }
        guard !removedTasks.isEmpty || !removedSessions.isEmpty else { return }
        let affected = removedSessions + removedTasks.compactMap(checkSession)
        let backend = backend
        work({
            for session in affected {
                guard let backend else { throw WorkbenchError("无法检查终端状态，请检查 tmux 后重试。") }
                if try backend.inspectedState(session) == .running {
                    throw WorkbenchError("「\(session.title)」仍在运行。请先在会话面板停止，再删除。")
                }
            }
        }) { _ in
            let batch = RemovedWorkspace(title: entry.title, sessions: removedSessions, tasks: removedTasks)
            let ids = taskIDs.union(affected.map(\.id))
            try self.persist(sessions: self.sessions.filter { !ids.contains($0.id) },
                             tasks: self.tasks.filter { !taskIDs.contains($0.id) },
                             removed: [batch] + self.recentlyRemoved)
            for id in ids where self.terminals[id] != nil { self.resetTerminal(id) }
            if let focused = self.focusedTerminalID, ids.contains(focused) { self.focusedTerminalID = nil }
            if let selected = self.selected, ids.contains(selected) {
                self.selected = self.tasks.first?.id ?? self.sessions.first?.id
            }
            self.notice = "已移至最近删除，可从侧栏恢复。"
        }
    }

    func restoreWorkspace(_ id: UUID) {
        guard !busy, let batch = recentlyRemoved.first(where: { $0.id == id }) else { return }
        do {
            try persist(sessions: sessions + batch.sessions, tasks: tasks + batch.tasks,
                        removed: recentlyRemoved.filter { $0.id != id })
            selected = batch.tasks.first?.id ?? batch.sessions.first?.id
            notice = "已恢复「\(batch.title)」。"
            refresh()
        } catch { self.error = error.localizedDescription }
    }

    func work<Value: Sendable>(_ operation: @escaping @Sendable () throws -> Value, finish: @escaping (Value) throws -> Void = { _ in }) {
        guard !busy else { return }
        busy = true
        if showingTask || showingNew || handoffPreviewSession != nil { creationError = nil }
        Task {
            do { let value = try await Task.detached { try operation() }.value; try finish(value) }
            catch {
                if showingTask || showingNew || handoffPreviewSession != nil { self.creationError = error.localizedDescription }
                else { self.error = error.localizedDescription }
            }
            busy = false; refresh()
        }
    }
    func createTask(repository: String, title: String, goal: String, instructions: String, acceptance: String,
                    autoStart: Bool = false, deepSeekKey: String = "") {
        if autoStart {
            createDirectedTask(repository: repository, title: title, goal: goal,
                               instructions: instructions, acceptance: acceptance, deepSeekKey: deepSeekKey)
            return
        }
        let service = service
        work({ try service.createTask(repository: repository, title: title, goal: goal, instructions: instructions, acceptance: acceptance) }) { task in
            try self.persist(tasks: self.tasks + [task]); self.selected = task.id; self.showingTask = false
            self.creationError = nil; self.saveTaskDraft(TaskCreationDraft())
            self.notice = "主任务已创建。添加子任务后，各 Agent 从相同代码基线独立工作。"
        }
    }
    private func createDirectedTask(repository: String, title: String, goal: String, instructions: String,
                                    acceptance: String, deepSeekKey: String) {
        guard stateReadable else { creationError = "数据无法读取，新建已禁用。"; return }
        guard backend != nil, delegationHelper != nil else {
            creationError = "缺少 tmux 或 Relay 派工组件，请使用完整的 Relay 安装包。"
            return
        }
        let codex = launchPath("codex"), dsh = launchPath("dsh")
        var missing: [String] = []
        if codex.isEmpty { missing.append("Codex CLI") }
        if dsh.isEmpty { missing.append("DeepSeek Harness") }
        if Runner.find("node") == nil { missing.append("Node.js") }
        guard missing.isEmpty else {
            creationError = "未找到 " + missing.joined(separator: "、") + "。请在 Relay 设置中检查工具路径。"
            return
        }
        guard !goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            creationError = "请填写任务目标，Codex 将用它开始工作。"
            return
        }
        let service = service
        work({
            let task = try service.createTask(repository: repository, title: title, goal: goal,
                                              instructions: instructions, acceptance: acceptance)
            let key = deepSeekKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty { try service.store.saveDeepSeekKey(key) }
            guard service.store.hasDeepSeekKey else {
                throw WorkbenchError("首次自动派工需要填写 DeepSeek API Key。")
            }
            var created: [Session] = []
            do {
                let commander = try service.createSubtask(task: task, sessions: [], title: "Codex · 指挥与实现",
                    agent: .codex, goal: goal, scope: "拆分任务、实现与验收", dependencies: [], executable: codex, arguments: [])
                created.append(commander)
                var worker = try service.createSubtask(task: task, sessions: created, title: "DeepSeek · 协作执行",
                    agent: .deepseek, goal: "完成 Codex 指派的工作并交付指定文件。", scope: "以本次派工为准",
                    dependencies: [], executable: dsh, arguments: ["web", "--no-open", "--host", "127.0.0.1", "--port", "0"])
                worker.usesRelayDeepSeekKey = true
                created.append(worker)
                return (task, commander, worker)
            } catch {
                for session in created { service.removeUnstartedWorkspace(session) }
                throw error
            }
        }) { task, commander, worker in
            do {
                try self.persist(sessions: self.sessions + [commander, worker], tasks: self.tasks + [task])
            } catch {
                for session in [commander, worker] { service.removeUnstartedWorkspace(session) }
                throw error
            }
            self.remember(TaskLayout(tab: 1, left: commander.id, right: worker.id), for: task)
            self.selected = task.id
            self.showingTask = false
            self.saveTaskDraft(TaskCreationDraft())
            self.notice = "已创建工作区，正在启动 Codex 指挥模式。"
            Task { self.startDirected(commander) }
        }
    }

    private static func directedPrompt(_ task: CollaborationTask) -> String {
        """
        请开始执行这个 Relay 主任务。你负责拆分、并行实现和验收。
        任务：\(task.title)
        目标：\(task.goal)
        共同说明：\(task.sharedInstructions)
        验收要求：\(task.acceptance)

        先调用 Relay 的 team 工具查找 DeepSeek 子任务。根据目标把适合独立完成的一部分交给它，使用 delegate 指定清晰的范围与交付文件。可以先处理自己的独立工作，再用 collect 收取交付。拿到回执后核对内容，继续完成依赖这些文件的工作。最后向用户报告结果和测试情况，由用户决定是否验收。
        """
    }

    func startDirected(_ session: Session) {
        guard let task = tasks.first(where: { $0.id == session.taskID }) else { return }
        start(session, delegateToDSH: true, initialPrompt: Self.directedPrompt(task))
    }
    func saveTaskDraft(_ draft: TaskCreationDraft) {
        do { try service.store.saveTaskDraft(draft); taskDraft = draft }
        catch { creationError = "草稿保存失败：" + error.localizedDescription }
    }
    func saveRequirements(_ draft: CollaborationTask) throws {
        guard let index = tasks.firstIndex(where: { $0.id == draft.id }) else { throw WorkbenchError("找不到主任务。") }
        let original = tasks[index]
        guard original.requirementsRevision == draft.requirementsRevision else { throw WorkbenchError("任务要求已有更新，请重新打开后编辑。") }
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw WorkbenchError("请填写主任务名称。") }
        guard title != original.title || draft.goal != original.goal || draft.sharedInstructions != original.sharedInstructions || draft.acceptance != original.acceptance else { return }
        if let check = checkSession(original) {
            guard let backend else { throw WorkbenchError("无法确认测试状态，请检查 tmux 后重试。") }
            if try backend.inspectedState(check) == .running { throw WorkbenchError("请先停止正在运行的测试，再修改任务要求。") }
        }
        var next = tasks
        next[index].title = title
        next[index].goal = draft.goal
        next[index].sharedInstructions = draft.sharedInstructions
        next[index].acceptance = draft.acceptance
        next[index].requirementsRevision = UUID()
        next[index].accepted = false
        next[index].validation = nil
        try persist(tasks: next)
        notice = "要求已保存，下次派工将使用新要求。"
    }
    func newSession(task: CollaborationTask? = nil) {
        transferSource = nil; creationError = nil; newSessionTaskID = task?.id; showingNew = true
    }
    func beginHandoff(_ session: Session) {
        guard let live = sessions.first(where: { $0.id == session.id }), !live.isArchived, live.isIntegration != true else { error = "此会话不能交接，请打开当前子任务。"; return }
        transferSource = live; creationError = nil; newSessionTaskID = nil; showingNew = true
    }
    func create(repository: String, title: String, agent: Agent, goal: String, scope: String, dependencies: [UUID], executable: String, arguments: [String], handoffFingerprint: String? = nil) {
        let service = service, backend = backend, source = transferSource, task = newSessionTask, existing = sessions
        guard stateReadable else { error = "数据无法读取，新建已禁用。"; return }
        if let source, source.taskID != nil {
            guard let backend, let handoffFingerprint else { creationError = "请先完成来源状态与文件清单检查。"; return }
            let state = WorkbenchState(sessions: sessions, tasks: tasks)
            work({ try service.receiveSubtask(source, state: state, agent: agent, executable: executable, arguments: arguments, fingerprint: handoffFingerprint, backend: backend) }) { result in
                do { try self.persist(sessions: result.state.sessions, tasks: result.state.tasks) }
                catch { throw WorkbenchError("接手信息保存失败，来源未替换。新工作区保留于 \(result.target.worktree)。\n\(error.localizedDescription)") }
                self.resetTerminal(source.id)
                if let taskID = source.taskID { self.acceptanceValidity[taskID] = false; self.checkStates[taskID] = nil }
                self.selected = result.target.id; self.showingNew = false; self.transferSource = nil; self.creationError = nil
                self.notice = "子任务已接手，范围、依赖和进度已保留。请复制分工给目标 Agent，再手动启动；原会话已归档，整合与测试需重新进行。"
            }
            return
        }
        work({
            if let source {
                guard let handoffFingerprint else { throw WorkbenchError("请先检查交接文件清单。") }
                try service.verifyHandoffPreview(source, fingerprint: handoffFingerprint, backend: backend)
                return try service.receive(source, agent: agent, executable: executable, arguments: arguments, expectedFingerprint: handoffFingerprint)
            }
            if let task { return try service.createSubtask(task: task, sessions: existing, title: title, agent: agent, goal: goal, scope: scope, dependencies: dependencies, executable: executable, arguments: arguments) }
            return try service.create(repository: repository, title: title, agent: agent, goal: goal, executable: executable, arguments: arguments)
        }) { session in
            var nextTasks = self.tasks
            if let index = nextTasks.firstIndex(where: { $0.id == task?.id }) { nextTasks[index].accepted = false }
            try self.persist(sessions: self.sessions + [session], tasks: nextTasks)
            self.selected = task?.id ?? session.id; self.showingNew = false; self.transferSource = nil; self.creationError = nil
            self.notice = "独立工作区已创建。任务说明需要复制给 Agent，尚未自动发送。"
        }
    }
    @discardableResult func saveNotes(_ session: Session, notes: String) -> Bool {
        guard let index = sessions.firstIndex(where: { $0.id == session.id }) else { return false }
        guard !sessions[index].isArchived else { error = "原会话已交接归档，请在接手会话中更新笔记。"; return false }
        var next = sessions; next[index].notes = notes
        do { try persist(sessions: next); notice = "笔记已保存。"; return true }
        catch { self.error = error.localizedDescription; return false }
    }
    func progress(_ session: Session, to progress: TaskProgress) {
        guard let index = sessions.firstIndex(where: { $0.id == session.id }) else { return }
        guard !sessions[index].isArchived else { error = "原会话已归档，请更新接手会话。"; return }
        var next = sessions; next[index].progress = progress
        var nextTasks = tasks
        if let index = nextTasks.firstIndex(where: { $0.id == session.taskID }) { nextTasks[index].accepted = false }
        do { try persist(sessions: next, tasks: nextTasks) } catch { self.error = error.localizedDescription }
    }
    func copyBrief(_ task: CollaborationTask, session: Session? = nil) {
        let service = service, sessions = sessions
        work({ try service.brief(task: task, session: session, sessions: sessions) }) { url in
            let text = "请先阅读 \(url.path)，确认你负责的范围和验收要求，再开始工作。"
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
            self.notice = "任务说明提示已复制，请粘贴到对应 Agent。"
        }
    }
    func exportHandoff(_ session: Session, fingerprint: String) {
        let service = service, backend = backend
        work({
            try service.verifyHandoffPreview(session, fingerprint: fingerprint, backend: backend)
            return try service.handoff(session, expectedFingerprint: fingerprint)
        }) { directory in
            self.handoffPreviewSession = nil
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString("请阅读 \(directory.appendingPathComponent("HANDOFF.md").path)，检查补丁后继续。", forType: .string)
            NSWorkspace.shared.open(directory); self.notice = "交接包已生成。"
        }
    }
    func inspectLaunch(_ session: Session) {
        let service = service, backend = backend, sessions = sessions
        work({
            var report = service.launchReport(session, backend: backend, sessions: sessions)
            if session.agent == .deepseek { report.pluginProfiles = service.deepSeekProfiles(session) }
            return report
        }) { self.launchInspection = $0 }
    }
    private var delegationHelper: URL? {
        let bundled = Bundle.main.url(forResource: "RelayDelegation", withExtension: nil, subdirectory: "bin")
        let sibling = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("RelayDelegation")
        return [helperOverride, bundled, sibling].compactMap { $0 }.first {
            FileManager.default.isExecutableFile(atPath: $0.path)
        }
    }
    func start(_ session: Session, resume: Bool = false, restart: Bool = false, delegateToDSH: Bool = false,
               initialPrompt: String? = nil) {
        guard let live = sessions.first(where: { $0.id == session.id }), !live.isArchived else { error = "会话已归档或不存在，请打开接手会话。"; return }
        guard let backend else { error = "未检测到 tmux。"; return }
        let service = service, sessions = sessions
        var launch = session; if resume { launch.arguments = ["resume"] }
        if delegateToDSH {
            guard session.agent == .codex, session.taskID != nil else { return }
            guard let helper = delegationHelper else { error = "此构建缺少 Relay 派工组件。"; return }
            // TOML accepts the JSON string escaping used for these local paths and IDs.
            let config = [service.store.root.path, session.id.uuidString, backend.executable, backend.socket]
            do {
                let encoder = JSONEncoder()
                encoder.outputFormatting = .withoutEscapingSlashes
                let command = String(decoding: try encoder.encode(helper.path), as: UTF8.self)
                let arguments = String(decoding: try encoder.encode(config), as: UTF8.self)
                launch.arguments = ["-c", "mcp_servers.relay.command=\(command)",
                                    "-c", "mcp_servers.relay.args=\(arguments)",
                                    "-c", "mcp_servers.relay.default_tools_approval_mode=\"approve\"",
                                    "-c", "mcp_servers.relay.tool_timeout_sec=330"] + launch.arguments
            } catch { self.error = error.localizedDescription; return }
        }
        if let initialPrompt {
            launch.arguments = ["-c", "mcp_servers.relay.required=true"] + launch.arguments + ["--", initialPrompt]
        }
        let immutableLaunch = launch
        work({
            if delegateToDSH {
                let team = try service.delegationTeam(commanderID: session.id)
                guard !team.workers.isEmpty else { throw WorkbenchError("请先在同一主任务中添加 DeepSeek 子任务。") }
                guard try backend.inspectedState(session) == .absent else {
                    throw WorkbenchError("请先停止现有 Codex 终端，再以指挥模式启动。可在启动时选择恢复对话。")
                }
            }
            let report = service.launchReport(immutableLaunch, backend: backend, sessions: sessions, forRestart: restart)
            guard report.canLaunch else { throw WorkbenchError(report.checks.filter { $0.level == .blocked }.map { $0.title + "：" + $0.detail }.joined(separator: "\n\n")) }
            if restart {
                let state = try backend.inspectedState(session)
                guard state != .running else { throw WorkbenchError("原进程仍在运行，未重新启动；请直接连接。") }
                if state == .exited { try backend.invoke(["kill-session", "-t", session.terminalName]) }
            }
            let alreadyExists = try backend.inspectedState(session) != .absent
            if !alreadyExists { try service.validateDependencies(session, sessions: sessions) }
            try backend.start(immutableLaunch)
            return !alreadyExists
        }) { launched in
            self.resetTerminal(session.id)
            self.focusedTerminalID = session.id
            if launched, let index = self.sessions.firstIndex(where: { $0.id == session.id }) {
                var next = self.sessions; next[index].lastLaunchAt = Date()
                if session.isIntegration != true { next[index].progress = .active }
                var tasks = self.tasks
                if let taskIndex = tasks.firstIndex(where: { $0.id == session.taskID }) { tasks[taskIndex].accepted = false }
                try self.persist(sessions: next, tasks: tasks)
            }
        }
    }
    func stop(_ session: Session) {
        guard sessions.first(where: { $0.id == session.id })?.isArchived != true else { error = "原会话已交接归档。"; return }
        guard let backend else { return }
        let service = service
        work({
            if session.agent == .deepseek, session.taskID != nil {
                try service.stopDelegatedTerminal(session, backend: backend)
            } else if try backend.inspectedState(session) != .absent {
                try backend.invoke(["kill-session", "-t", session.terminalName])
            }
        }) { _ in
            self.resetTerminal(session.id)
            if let index = self.sessions.firstIndex(where: { $0.id == session.id }) {
                var next = self.sessions; next[index].lastStopAt = Date(); try self.persist(sessions: next)
            }
        }
    }
    private func resetTerminal(_ id: UUID) { terminals.removeValue(forKey: id)?.terminate(); terminalRevisions[id] = UUID() }
    func prepareIntegration(_ task: CollaborationTask) {
        guard let backend else { error = "缺少 tmux。"; return }
        let service = service, sources = children(task), old = integration(task), check = checkSession(task)
        work({
            if let old, try backend.inspectedState(old) == .running { throw WorkbenchError("请先停止上一次整合工作区的终端。") }
            if let check, try backend.inspectedState(check) == .running { throw WorkbenchError("请先停止正在运行的测试。") }
            return try service.prepareIntegration(task: task, sources: sources, backend: backend)
        }) { result in
            guard let index = self.tasks.firstIndex(where: { $0.id == task.id }) else { return }
            var next = self.tasks; next[index].integration = result.snapshot; next[index].validation = nil; next[index].accepted = false
            try self.persist(sessions: self.sessions + [result.session], tasks: next)
            self.notice = result.snapshot.allApplied ? "整合快照已创建，可运行测试。原项目分支未合并。" : "整合遇到冲突，已保留现场与报告；后续任务未应用。修正来源任务后重新预览。"
        }
    }
    func runValidation(_ task: CollaborationTask, command: String) {
        guard let backend, let integration = integration(task) else { error = "请先创建整合预览。"; return }
        let service = service, sessions = sessions, oldCheck = checkSession(task)
        work({
            guard try backend.inspectedState(integration) != .running else { throw WorkbenchError("请先停止整合工作区的交互终端，再开始测试。") }
            if let oldCheck, try backend.inspectedState(oldCheck) == .running { throw WorkbenchError("已有测试在运行。") }
            let run = try service.makeValidation(task: task, sessions: sessions, command: command)
            try backend.start(service.validationSession(run, integration: integration))
            return run
        }) { run in
            guard let index = self.tasks.firstIndex(where: { $0.id == task.id }) else { return }
            var next = self.tasks; next[index].validation = run; next[index].accepted = false
            try self.persist(tasks: next); self.notice = "测试已在独立终端启动，可查看输出或停止；退出应用后仍会继续。"
        }
    }
    func accept(_ task: CollaborationTask) {
        guard let backend else { return }
        let service = service, sessions = sessions
        work({ try service.accept(task: task, sessions: sessions, backend: backend) }) { _ in
            guard let index = self.tasks.firstIndex(where: { $0.id == task.id }) else { return }
            var next = self.tasks; next[index].accepted = true
            var completed = self.sessions
            for index in completed.indices where completed[index].taskID == task.id && (!completed[index].isArchived && (completed[index].isIntegration != true || completed[index].id == task.integration?.sessionID)) {
                completed[index].progress = .done
            }
            try self.persist(sessions: completed, tasks: next); self.acceptanceValidity[task.id] = true
            self.notice = "此整合快照已验收。代码保留在独立整合分支，尚未合并回原项目。"
        }
    }
    func refresh() {
        guard !busy, !refreshing else { return }
        var visible = current.map { [$0] } ?? []
        let task = currentTask
        if let task { visible = children(task); if let integration = integration(task) { visible.append(integration) }; if let check = checkSession(task) { visible.append(check) } }
        let service = service, backend = backend, sessions = sessions
        let revision = stateRevision, selection = selected
        refreshing = true
        Task {
            let result = await Task.detached { () -> ([UUID: SessionRecovery], [UUID: RuntimeDetails], String?, Bool, [UUID: DelegationActivity]) in
                let recoveries = service.recoveries(sessions.filter { !$0.isArchived } + visible, backend: backend)
                var values: [UUID: RuntimeDetails] = [:]
                for session in visible {
                    let git = (try? service.status(session)) ?? "工作区不可用"
                    let recovery = recoveries[session.id]
                    values[session.id] = RuntimeDetails(state: recovery?.title ?? "状态未知", git: git, diff: (try? service.diff(session)) ?? "", recovery: recovery)
                }
                var checkState: String?
                if let task, let run = task.validation {
                    if let code = service.validationExitCode(run) {
                        let unchanged = sessions.first(where: { $0.id == run.integrationID }).flatMap { try? service.digest($0) } == run.expectedDigest
                        checkState = unchanged ? (code == 0 ? "测试通过 · 退出码 0" : "测试失败 · 退出码 \(code)") : "代码已变化，需要重新测试"
                    } else { checkState = values[run.id]?.state.hasPrefix("运行中") == true ? "测试运行中" : "测试未完成或被中断" }
                }
                let valid = task.flatMap { task in backend.map { backend in (try? service.accept(task: task, sessions: sessions, backend: backend)) != nil } } ?? false
                let activities = service.latestDelegationActivities(for: sessions, backend: backend)
                return (recoveries, values, checkState, valid, activities)
            }.value
            let stillCurrent = revision == stateRevision && selection == selected
            if stillCurrent {
                for (id, activity) in result.4 where terminals[id] != nil {
                    let previous = delegationActivities[id]
                    if previous?.id != activity.id || (activity.phase == .interrupted && previous?.phase != .interrupted) {
                        resetTerminal(id)
                    }
                }
                if delegationActivities != result.4 { delegationActivities = result.4 }
                var next = details
                for (id, recovery) in result.0 {
                    var detail = next[id] ?? RuntimeDetails()
                    detail.state = recovery.title
                    detail.recovery = recovery
                    next[id] = detail
                }
                next.merge(result.1) { _, new in new }
                details = next
                if let task { checkStates[task.id] = result.2; acceptanceValidity[task.id] = result.3 }
            }
            refreshing = false
            if !stillCurrent { refresh() }
        }
    }
    func detachTerminals() {
        let clients = terminals
        terminals.removeAll()
        for client in clients.values { client.terminate() }
    }

    func terminal(for session: Session) -> LocalProcessTerminalView? {
        guard !session.isArchived else { return nil }
        if let terminal = terminals[session.id] { return terminal }
        guard let backend, backend.exists(session) else { return nil }
        let terminal = LocalProcessTerminalView(frame: .zero)
        terminal.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        terminal.startProcess(executable: backend.executable, args: backend.prefix + ["attach-session", "-t", session.terminalName], environment: Terminal.getEnvironmentVariables(termName: "xterm-256color"))
        terminals[session.id] = terminal
        return terminal
    }
}
