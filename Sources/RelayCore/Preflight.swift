import Foundation
import CryptoKit

public struct LaunchCheck: Sendable, Identifiable {
    public enum Level: Sendable { case ready, warning, blocked }
    public var id: String { title }
    public let title: String
    public let detail: String
    public let level: Level
}

public struct LaunchReport: Sendable, Identifiable {
    public let id = UUID()
    public let title: String
    public let checks: [LaunchCheck]
    public var pluginProfiles: [LaunchCheck] = []
    public var canLaunch: Bool { !checks.contains { $0.level == .blocked } }
}

public enum InspectedTerminalState: Sendable { case absent, running, exited }

public struct TerminalObservation: Sendable {
    public let state: InspectedTerminalState
    public let exitCode: Int?
    public let signal: String?
    let delegationID: UUID?

    static let absent = TerminalObservation(state: .absent, exitCode: nil, signal: nil, delegationID: nil)

    fileprivate var priority: Int {
        if state == .running { return 2 }
        if signal != nil || (exitCode ?? 0) != 0 { return 1 }
        return 0
    }
}

extension TerminalBackend {
    // Unlike exists/isRunning, inspection must not collapse backend errors into "stopped".
    public func inspectedState(_ session: Session) throws -> InspectedTerminalState {
        try observation(session).state
    }
    public func observation(_ session: Session) throws -> TerminalObservation {
        try observations()[session.terminalName] ?? .absent
    }

    func observations() throws -> [String: TerminalObservation] {
        let result = try invoke(["list-panes", "-a", "-F", "#{session_name}|#{pane_dead}|#{pane_dead_status}|#{pane_dead_signal}|#{@relay-delegation}"], check: false)
        let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.status != 0 {
            let missingSocket = text.hasPrefix("error connecting to ") && text.hasSuffix("(No such file or directory)")
            if result.status == 1 && (missingSocket || text.hasPrefix("no server running on ")) { return [:] }
            throw WorkbenchError("无法确认终端状态，请检查 tmux 或重试。\n" + text)
        }
        guard !text.isEmpty else { throw WorkbenchError("终端后端未返回有效状态，未继续操作。") }

        var observations: [String: TerminalObservation] = [:]
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: "|", omittingEmptySubsequences: false)
            guard fields.count == 5, fields[1] == "0" || fields[1] == "1",
                  fields[2].isEmpty || Int(fields[2]) != nil else {
                throw WorkbenchError("终端状态响应无法识别，未继续操作。")
            }
            let name = String(fields[0])
            let pane = TerminalObservation(
                state: fields[1] == "0" ? .running : .exited,
                exitCode: Int(fields[2]),
                signal: fields[3].isEmpty ? nil : String(fields[3]),
                delegationID: UUID(uuidString: String(fields[4]))
            )
            if let previous = observations[name], previous.priority >= pane.priority { continue }
            observations[name] = pane
        }
        return observations
    }
}

public struct HandoffFile: Sendable, Equatable {
    public let change: String
    public let path: String
}

public struct HandoffPreview: Sendable {
    public let head: String
    public let tracked: [HandoffFile]
    public let untracked: [String]
    public let ignored: [String]
    public let fingerprint: String
    public let checkedAt: Date
    let patchDigest: SHA256.Digest
}

extension WorkspaceService {
    private func inspectionGit(_ session: Session, _ args: [String]) throws -> CommandResult {
        try Runner.run("/usr/bin/git", ["-C", session.worktree] + args)
    }
    private func canonicalPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }
    func validateWorktree(_ session: Session) throws {
        let top = try inspectionGit(session, ["rev-parse", "--show-toplevel"]).text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canonicalPath(top) == canonicalPath(session.worktree) else { throw WorkbenchError("工作区位置不匹配，请检查目录是否被移动或替换。") }
        let common = try inspectionGit(session, ["rev-parse", "--path-format=absolute", "--git-common-dir"]).text.trimmingCharacters(in: .whitespacesAndNewlines)
        let origin = try Runner.run("/usr/bin/git", ["-C", session.repository, "rev-parse", "--path-format=absolute", "--git-common-dir"]).text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canonicalPath(common) == canonicalPath(origin) else { throw WorkbenchError("工作区不再属于原项目，请检查项目路径。") }
        let branch = try inspectionGit(session, ["symbolic-ref", "--quiet", "--short", "HEAD"]).text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard branch == session.branch else { throw WorkbenchError("工作区分支已改变，请切回 \(session.branch) 后重试。") }
    }
    func handoffPatch(_ session: Session) throws -> Data {
        try inspectionGit(session, [
            "diff", "--binary", "--full-index", "--no-color", "--no-renames",
            "--no-ext-diff", "--no-textconv", session.baseCommit, "--"
        ]).data
    }
    public func launchReport(_ session: Session, backend: TerminalBackend?, sessions: [Session] = [], forRestart: Bool = false) -> LaunchReport {
        var checks: [LaunchCheck] = []
        if session.isArchived { return LaunchReport(title: session.title, checks: [LaunchCheck(title: "已交接归档", detail: "请到接手会话继续工作，原工作区仅供回看。", level: .blocked)]) }
        guard let backend else {
            return LaunchReport(title: session.title, checks: [LaunchCheck(title: "终端后端", detail: "未找到 tmux，请重新构建带有后端的应用，或安装后重新打开 Relay。", level: .blocked)])
        }
        do {
            let state = try backend.inspectedState(session)
            checks.append(LaunchCheck(title: "终端后端", detail: "tmux 可用", level: .ready))
            if forRestart && state == .running {
                return LaunchReport(title: session.title, checks: [LaunchCheck(title: "原进程仍在运行", detail: "已保留原进程，请直接连接；重新启动前需要先明确停止它。", level: .blocked)])
            }
            if state != .absent && !forRestart {
                checks.append(LaunchCheck(title: "已有终端", detail: state == .running ? "会连接现有进程，不会重复启动 Agent。" : "已有退出终端，可连接查看输出；重新启动前请先停止旧会话。", level: .ready))
                return LaunchReport(title: session.title, checks: checks)
            }
        } catch {
            checks.append(LaunchCheck(title: "终端后端", detail: error.localizedDescription, level: .blocked))
        }
        var directory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: session.executable, isDirectory: &directory)
        let executableOK = session.executable.hasPrefix("/") && exists && !directory.boolValue && FileManager.default.isExecutableFile(atPath: session.executable)
        checks.append(LaunchCheck(title: "Agent 程序", detail: executableOK ? session.executable : "程序不存在或不可执行：\(session.executable)。请检查安装位置；可新建会话选择正确程序，原工作区会保留。", level: executableOK ? .ready : .blocked))
        do {
            try validateWorktree(session)
            checks.append(LaunchCheck(title: "独立工作区", detail: session.worktree, level: .ready))
        } catch { checks.append(LaunchCheck(title: "独立工作区", detail: error.localizedDescription, level: .blocked)) }
        do {
            try validateDependencies(session, sessions: sessions)
            checks.append(LaunchCheck(title: "前置任务", detail: "前置任务要求已满足。", level: .ready))
        } catch { checks.append(LaunchCheck(title: "前置任务", detail: error.localizedDescription, level: .blocked)) }
        if session.agent == .deepseek {
            let node = Runner.find("node")
            checks.append(LaunchCheck(title: "Node.js", detail: node ?? "未找到 Node.js。请安装后重新打开 Relay；此检查不会自动安装软件。", level: node == nil ? .blocked : .ready))
            if session.arguments.first == "web" {
                checks.append(LaunchCheck(title: "网页模式", detail: "手动启动后，在浏览器选择此会话的工作区。Codex 自动派工使用 headless 配置，直接在子任务工作区运行。", level: .ready))
            }
        }
        checks.append(LaunchCheck(title: "登录与额度", detail: "这里只检查本机环境，不读取账号密钥，也不验证登录状态、模型额度或网络连通性。", level: .warning))
        return LaunchReport(title: session.title, checks: checks)
    }
    public func handoffPreview(_ session: Session) throws -> HandoffPreview {
        try validateWorktree(session)
        _ = try inspectionGit(session, ["rev-parse", "--verify", session.baseCommit + "^{commit}"])
        guard try inspectionGit(session, ["ls-files", "--unmerged", "-z"]).data.isEmpty else { throw WorkbenchError("工作区仍有未解决冲突，请先处理后再预览交接。") }
        let head = try inspectionGit(session, ["rev-parse", "HEAD"]).text.trimmingCharacters(in: .whitespacesAndNewlines)
        let changes = try inspectionGit(session, ["diff", "--no-ext-diff", "--no-textconv", "--no-renames", "--name-status", "-z", session.baseCommit, "--"]).data
        let fields = changes.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
        guard fields.count % 2 == 0 else { throw WorkbenchError("无法读取文件清单。") }
        let tracked = stride(from: 0, to: fields.count, by: 2).map { HandoffFile(change: fields[$0], path: fields[$0 + 1]) }
        let untracked = try inspectionGit(session, ["ls-files", "--others", "--exclude-standard", "-z"]).data
        let ignored = try inspectionGit(session, ["ls-files", "--others", "--ignored", "--exclude-standard", "--directory", "-z"]).data
        let patch = try handoffPatch(session)
        var bytes = Data((session.id.uuidString + "\0" + session.baseCommit + "\0" + head + "\0").utf8)
        for data in [changes, untracked, ignored, patch] { bytes.append(Data("\(data.count):".utf8)); bytes.append(data) }
        let fingerprint = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        return HandoffPreview(head: head, tracked: tracked, untracked: untracked.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }, ignored: ignored.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }, fingerprint: fingerprint, checkedAt: Date(), patchDigest: SHA256.hash(data: patch))
    }
    public func verifyHandoffPreview(_ session: Session, fingerprint: String, backend: TerminalBackend?) throws {
        guard let backend else { throw WorkbenchError("缺少 tmux，无法确认来源会话已停止。") }
        guard try backend.inspectedState(session) != .running else { throw WorkbenchError("来源会话仍在运行。请先停止，再刷新交接清单。") }
        guard try handoffPreview(session).fingerprint == fingerprint else { throw WorkbenchError("文件或代码已变化，请刷新并重新检查交接清单。") }
    }
}
