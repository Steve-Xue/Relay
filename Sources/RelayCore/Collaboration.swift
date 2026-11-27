import Foundation
import CryptoKit

public enum TaskProgress: String, Codable, CaseIterable, Identifiable, Sendable {
    case pending = "待开始", active = "进行中", waiting = "等待确认", review = "待审查", done = "已完成"
    public var id: String { rawValue }
}

public struct CollaborationTask: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var repository: String
    public var baseCommit: String
    public var goal: String
    public var sharedInstructions: String
    public var acceptance: String
    public var createdAt: Date
    public var integration: IntegrationSnapshot? = nil
    public var validation: ValidationRun? = nil
    public var requirementsRevision: UUID? = nil
    public var accepted: Bool = false
}

public struct IntegrationSnapshot: Codable, Equatable, Sendable {
    public var sessionID: UUID
    public var reportPath: String
    public var conflicts: [String]
    public var sourceDigests: [String: String]
    public var allApplied: Bool
}

public struct ValidationRun: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var integrationID: UUID
    public var command: String
    public var expectedDigest: String
    public var resultPath: String
    public var logPath: String
    public var createdAt: Date
}

public struct RemovedWorkspace: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let title: String
    public let sessions: [Session]
    public let tasks: [CollaborationTask]

    public init(title: String, sessions: [Session], tasks: [CollaborationTask]) {
        self.id = UUID()
        self.title = title
        self.sessions = sessions
        self.tasks = tasks
    }
}

public struct WorkbenchState: Codable, Equatable, Sendable {
    public var version: Int = 2
    public var recentlyRemoved: [RemovedWorkspace]?
    public var sessions: [Session]
    public var tasks: [CollaborationTask]
    public init(sessions: [Session] = [], tasks: [CollaborationTask] = []) { self.sessions = sessions; self.tasks = tasks }
}

extension StateStore {
    public func loadState() throws -> WorkbenchState {
        let file = root.appendingPathComponent("workbench.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return WorkbenchState(sessions: try load()) }
        let state = try JSONDecoder().decode(WorkbenchState.self, from: Data(contentsOf: file))
        guard state.version == 2 else { throw WorkbenchError("会话数据版本不受支持，未覆盖原文件。") }
        return state
    }
    public func saveState(_ state: WorkbenchState) throws {
        guard state.version == 2 else { throw WorkbenchError("不支持此数据版本。") }
        try prepare()
        let file = root.appendingPathComponent("workbench.json")
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(state).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}

public struct IntegrationResult: Sendable {
    public var session: Session
    public var snapshot: IntegrationSnapshot
}

extension WorkspaceService {
    public func createTask(repository: String, title: String, goal: String, instructions: String, acceptance: String) throws -> CollaborationTask {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw WorkbenchError("请填写主任务名称。") }
        let repo = try projectLocation(repository)
        let revision = try Runner.run("/usr/bin/git", ["-C", repo, "rev-parse", "--verify", "HEAD^{commit}"], check: false)
        guard revision.status == 0 else { throw WorkbenchError("项目已经启用 Git，但还没有第一次提交。请先提交一个初始版本，再创建主任务。") }
        let base = revision.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return CollaborationTask(id: UUID(), title: title, repository: repo, baseCommit: base, goal: goal, sharedInstructions: instructions, acceptance: acceptance, createdAt: Date())
    }
    public func createSubtask(task: CollaborationTask, sessions: [Session], title: String, agent: Agent, goal: String, scope: String, dependencies: [UUID], executable: String, arguments: [String]) throws -> Session {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw WorkbenchError("请填写子任务名称。") }
        let valid = Set(sessions.filter { $0.taskID == task.id && $0.isIntegration != true && !$0.isArchived }.map(\.id))
        guard Set(dependencies).isSubset(of: valid) else { throw WorkbenchError("依赖必须是同一主任务下的已有子任务。") }
        var session = try create(repository: task.repository, title: title, agent: agent, goal: goal, executable: executable, arguments: arguments, baseCommit: task.baseCommit)
        session.taskID = task.id; session.scope = scope; session.dependencyIDs = dependencies; session.progress = .pending
        return session
    }
    public func validateDependencies(_ session: Session, sessions: [Session]) throws {
        for id in session.dependencyIDs ?? [] {
            guard let dependency = sessions.first(where: { $0.id == id && $0.taskID == session.taskID && !$0.isArchived }), dependency.taskProgress == .done else {
                throw WorkbenchError("前置任务尚未完成，暂不能启动：\(sessions.first(where: { $0.id == id })?.title ?? id.uuidString)。")
            }
        }
    }
    public func brief(task: CollaborationTask, session: Session? = nil, sessions: [Session]) throws -> URL {
        let directory = store.root.appendingPathComponent("briefs/" + task.id.uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let siblings = sessions.filter { $0.taskID == task.id && $0.isIntegration != true && !$0.isArchived }
        var text = "# 主任务：\(task.title)\n\n## 目标\n\(task.goal)\n\n## 共同约定\n\(task.sharedInstructions)\n\n## 验收要求\n\(task.acceptance)\n\n## 分工\n"
        for child in siblings {
            text += "- \(child.agent.rawValue)：\(child.title)；范围：\(child.scope ?? "未指定")；状态：\(child.taskProgress.rawValue)\n"
        }
        if let session {
            let deps = (session.dependencyIDs ?? []).compactMap { id in siblings.first(where: { $0.id == id })?.title }
            text += "\n## 你负责的子任务\n\(session.title)\n\(session.goal)\n负责范围：\(session.scope ?? "未指定")\n前置任务：\(deps.joined(separator: "、"))\n工作目录：\(session.worktree)\n\n范围是协作约定，不是文件权限锁。需要改动其他成员负责的接口时先提出确认。\n"
        }
        text += "\n此说明为任务上下文，不改变用户要求与 Agent 原有授权策略。修改后的说明需要重新提供给 Agent；各自对话历史不会自动共享。\n"
        let file = directory.appendingPathComponent(session.map { $0.id.uuidString + ".md" } ?? "BRIEF.md")
        try text.write(to: file, atomically: true, encoding: .utf8)
        return file
    }
    private func ensureTracked(_ session: Session) throws {
        let untracked = try Runner.run("/usr/bin/git", ["-C", session.worktree, "ls-files", "--others", "--exclude-standard"]).text
        guard untracked.isEmpty else { throw WorkbenchError("\(session.title) 含未跟踪文件，请先检查并加入 Git 暂存区：\n\(untracked)") }
    }
    public func digest(_ session: Session) throws -> String {
        let patch = try Runner.run("/usr/bin/git", ["-C", session.worktree, "diff", "--no-ext-diff", "--binary", session.baseCommit]).data
        let head = try Runner.run("/usr/bin/git", ["-C", session.worktree, "rev-parse", "HEAD"]).data
        return SHA256.hash(data: head + patch).map { String(format: "%02x", $0) }.joined()
    }
    public func prepareIntegration(task: CollaborationTask, sources: [Session], backend: TerminalBackend) throws -> IntegrationResult {
        guard !sources.isEmpty else { throw WorkbenchError("请先创建并完成至少一个子任务。") }
        guard Set(sources.map(\.id)).count == sources.count else { throw WorkbenchError("子任务重复。") }
        let observations = try backend.observations()
        for source in sources {
            guard source.taskID == task.id, source.repository == task.repository, source.baseCommit == task.baseCommit, source.isIntegration != true, !source.isArchived else { throw WorkbenchError("子任务不属于当前主任务或基线不一致。") }
            guard source.taskProgress == .review || source.taskProgress == .done else { throw WorkbenchError("\(source.title) 尚未达到待审查或已完成状态。") }
            guard observations[source.terminalName]?.state != .running else {
                throw WorkbenchError("请先停止 \(source.title)，再生成稳定的整合快照。")
            }
            try validateWorktree(source)
            try ensureTracked(source)
        }
        let directory = store.root.appendingPathComponent("integrations/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Freeze all patches before touching a destination; later source changes invalidate acceptance.
        var digests: [String: String] = [:]
        var patches: [(Session, URL)] = []
        for source in sources {
            let before = try digest(source)
            let patch = try Runner.run("/usr/bin/git", ["-C", source.worktree, "diff", "--no-ext-diff", "--binary", source.baseCommit]).data
            let file = directory.appendingPathComponent(source.id.uuidString + ".patch")
            try patch.write(to: file, options: .atomic)
            guard before == (try digest(source)) else { throw WorkbenchError("\(source.title) 的文件正在变化，请稍后重试。") }
            try ensureTracked(source)
            patches.append((source, file)); digests[source.id.uuidString] = before
        }
        let afterCapture = try backend.observations()
        guard !sources.contains(where: { afterCapture[$0.terminalName]?.state == .running }) else {
            throw WorkbenchError("子任务在生成快照期间启动了，请停止后重新整合。")
        }
        var target = try create(repository: task.repository, title: task.title + " · 整合与测试", agent: .shell, goal: task.acceptance, executable: "/bin/zsh", arguments: ["-l"], baseCommit: task.baseCommit)
        target.taskID = task.id; target.isIntegration = true; target.progress = .review
        var lines = ["# 整合预览：\(task.title)", "", "独立整合分支：\(target.branch)", "主仓库未合并。此工作区保存的是创建时的子任务快照。", ""]
        var allApplied = true
        for (source, file) in patches {
            if (try Data(contentsOf: file)).isEmpty { lines.append("- \(source.title)：无已跟踪改动"); continue }
            let result = try Runner.run("/usr/bin/git", ["-C", target.worktree, "apply", "--3way", "--index", file.path], check: false)
            if result.status != 0 {
                allApplied = false; lines.append("- \(source.title)：未完整应用。后续子任务未应用。\n\(result.text)"); break
            }
            lines.append("- \(source.title)：已应用快照")
        }
        let conflicts = try Runner.run("/usr/bin/git", ["-C", target.worktree, "diff", "--name-only", "--diff-filter=U"]).text.split(separator: "\n").map(String.init)
        if !allApplied { target.progress = .waiting }
        let report = directory.appendingPathComponent("INTEGRATION.md")
        try lines.joined(separator: "\n").write(to: report, atomically: true, encoding: .utf8)
        target.notes = "整合报告：\(report.path)\n\n先检查代码与冲突，再运行测试。原项目分支未合并。"
        return IntegrationResult(session: target, snapshot: IntegrationSnapshot(sessionID: target.id, reportPath: report.path, conflicts: conflicts, sourceDigests: digests, allApplied: allApplied))
    }
    public func validateSnapshot(task: CollaborationTask, sessions: [Session]) throws -> Session {
        guard let snapshot = task.integration, snapshot.allApplied, snapshot.conflicts.isEmpty,
              let integration = sessions.first(where: { $0.id == snapshot.sessionID }) else { throw WorkbenchError("当前整合未完整应用，请处理来源任务后重新创建预览。") }
        let currentSources = sessions.filter { $0.taskID == task.id && $0.isIntegration != true && !$0.isArchived }
        guard Set(currentSources.map { $0.id.uuidString }) == Set(snapshot.sourceDigests.keys) else { throw WorkbenchError("子任务清单已变化，请重新整合。") }
        for source in currentSources {
            guard source.taskProgress == .review || source.taskProgress == .done else { throw WorkbenchError("子任务状态已变化，请完成后再验收。") }
            try ensureTracked(source)
            guard snapshot.sourceDigests[source.id.uuidString] == (try digest(source)) else { throw WorkbenchError("\(source.title) 的成果已变化，请重新整合后测试。") }
        }
        try ensureTracked(integration)
        let unmerged = try Runner.run("/usr/bin/git", ["-C", integration.worktree, "ls-files", "--unmerged"]).text
        guard unmerged.isEmpty else { throw WorkbenchError("整合工作区仍有未解决冲突。") }
        return integration
    }
    public func makeValidation(task: CollaborationTask, sessions: [Session], command: String) throws -> ValidationRun {
        guard !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw WorkbenchError("请填写测试命令。") }
        let integration = try validateSnapshot(task: task, sessions: sessions)
        let directory = store.root.appendingPathComponent("checks/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return ValidationRun(id: UUID(), integrationID: integration.id, command: command, expectedDigest: try digest(integration), resultPath: directory.appendingPathComponent("exit-code").path, logPath: directory.appendingPathComponent("output.log").path, createdAt: Date())
    }
    public func validationSession(_ run: ValidationRun, integration: Session) -> Session {
        var session = integration
        session.id = run.id; session.title = "测试输出"; session.executable = "/bin/zsh"
        // The user command runs in a child shell. Even `exit` there still produces a receipt.
        let child = ShellQuote.command(["/bin/zsh", "-lc", run.command])
        let script = child + " 2>&1 | /usr/bin/tee " + ShellQuote.quote(run.logPath) + "; relay_check_code=${pipestatus[1]}; /usr/bin/printf '%s' \"$relay_check_code\" > " + ShellQuote.quote(run.resultPath + ".tmp") + "; /bin/mv " + ShellQuote.quote(run.resultPath + ".tmp") + " " + ShellQuote.quote(run.resultPath) + "; exit \"$relay_check_code\""
        session.arguments = ["-c", script]
        return session
    }
    public func validationExitCode(_ run: ValidationRun) -> Int? {
        guard let text = try? String(contentsOfFile: run.resultPath, encoding: .utf8) else { return nil }
        return Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    public func accept(task: CollaborationTask, sessions: [Session], backend: TerminalBackend) throws {
        let integration = try validateSnapshot(task: task, sessions: sessions)
        guard let run = task.validation, run.integrationID == integration.id,
              validationExitCode(run) == 0, run.expectedDigest == (try digest(integration)) else { throw WorkbenchError("需要在当前整合快照上运行测试并成功，才能标记验收。") }
        let observations = try backend.observations()
        let relevant = sessions.filter { $0.taskID == task.id && !$0.isArchived }
            + [integration, validationSession(run, integration: integration)]
        guard !relevant.contains(where: { observations[$0.terminalName]?.state == .running }) else {
            throw WorkbenchError("请停止仍在运行的任务会话或测试，再验收稳定版本。")
        }
    }
}
