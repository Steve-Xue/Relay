import Foundation
import Darwin

public struct DelegationJob: Codable, Equatable, Sendable {
    public let id: UUID
    public let commanderID: UUID
    public let workerID: UUID
    public let title: String
    public let instruction: String
    public let files: [String]
    let before: [String: ArtifactFile]
    let freshSession: Bool?
    let createdAt: Date?
    let requirementsRevision: UUID?
}

public struct DelegationTeam: Codable, Sendable {
    public let task: CollaborationTask
    public let workers: [Worker]

    public struct Worker: Codable, Sendable {
        public let id: UUID
        public let title: String
        public let goal: String
        public let scope: String?
        public let latestJobID: UUID?
    }
}

public enum DelegationResult: Sendable {
    case running
    case delivered(ArtifactDelivery)
}

extension WorkspaceService {
    public func delegationTeam(commanderID: UUID) throws -> DelegationTeam {
        let (task, _, sessions) = try delegationContext(commanderID)
        let workers = sessions.filter { $0.agent == .deepseek }
            .map { worker in
                let pointer = try? String(contentsOf: latestDelegationURL(worker.id), encoding: .utf8)
                let job = pointer.flatMap(UUID.init(uuidString:)).flatMap { try? readDelegation($0) }
                let belongsToPair = job?.workerID == worker.id && job?.commanderID == commanderID
                return DelegationTeam.Worker(id: worker.id, title: worker.title, goal: worker.goal,
                                             scope: worker.scope, latestJobID: belongsToPair ? job?.id : nil)
            }
        return DelegationTeam(task: task, workers: workers)
    }

    public func delegate(commanderID: UUID, workerID: UUID, title: String, instruction: String,
                         files: [String], backend: TerminalBackend, helper: String? = nil,
                         freshSession: Bool = false) throws -> DelegationJob {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let instruction = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.utf8.count <= 256, !instruction.isEmpty, instruction.utf8.count <= 16_000,
              (1...12).contains(files.count), Set(files).count == files.count else {
            throw WorkbenchError("请提供任务名称、明确的指令和 1–12 个不同的输出文件。")
        }
        return try withDelegationLock(workerID) {
            let (task, commander, sessions) = try delegationContext(commanderID)
            let worker = try delegationWorker(workerID, in: sessions)
            try validateWorktree(commander)
            try validateWorktree(worker)
            let urls = try files.map { try delegationFile($0, in: worker) }
            let names = urls.map { $0.lastPathComponent.precomposedStringWithCanonicalMapping.lowercased() }
            guard Set(names).count == names.count else { throw WorkbenchError("输出文件的名称不能重复。") }
            let observation = try backend.observation(worker)
            let previousID = observation.delegationID
            if let previousID, observation.state != .absent {
                let previous = try readDelegation(previousID)
                if previous.commanderID == commanderID && previous.workerID == workerID,
                   previous.requirementsRevision == task.requirementsRevision,
                   previous.title == title && previous.instruction == instruction && previous.files == files,
                   (previous.freshSession ?? false) == freshSession {
                    return previous
                }
                if observation.state == .exited, observation.exitCode == 0,
                   !FileManager.default.fileExists(atPath: rejectionURL(previousID).path),
                   !FileManager.default.fileExists(atPath: artifactRoot(task.id).appendingPathComponent(previousID.uuidString).path) {
                    throw WorkbenchError("上一项 DSH 派工尚未收取。请先收取派工 \(previousID)。")
                }
            }
            guard observation.state != .running, observation.state == .absent || previousID != nil else {
                throw WorkbenchError("DSH 有独立终端会话，请先结束它再派工。")
            }
            try validateDependencies(worker, sessions: sessions)
            var before: [String: ArtifactFile] = [:]
            for (path, url) in zip(files, urls) where FileManager.default.fileExists(atPath: url.path) {
                before[path] = try inspectArtifactFile(url)
            }
            let job = DelegationJob(id: UUID(), commanderID: commanderID, workerID: workerID,
                                    title: title, instruction: instruction, files: files, before: before,
                                    freshSession: freshSession, createdAt: Date(), requirementsRevision: task.requirementsRevision)
            let prompt = """
            Relay 主任务：\(task.title)
            主任务目标：\(task.goal)
            验收要求：\(task.acceptance)
            共同约定：\(task.sharedInstructions)
            当前分工：\(worker.goal)
            负责范围：\(worker.scope ?? "以任务要求为准")
            本次任务：\(title)
            \(instruction)

            只在当前工作区工作。把本次完整结果写入以下相对路径，不要编辑 Codex 的工作区：
            \(files.joined(separator: "\n"))
            完成后检查输出，再结束本轮。Relay 会检查并交付这些文件。不要提交、合并或请求扩大权限。
            """
            var launch = worker
            launch.arguments = ["--profile", "headless", "--", prompt]
            let report = launchReport(launch, backend: backend, sessions: sessions)
            guard report.canLaunch else {
                throw WorkbenchError(report.checks.filter { $0.level == .blocked }.map(\.detail).joined(separator: "\n"))
            }
            if let helper {
                let sessionFile = delegationDirectory.appendingPathComponent("\(workerID)-\(commanderID).session")
                let patch = delegationDirectory.appendingPathComponent(job.id.uuidString + ".json-patch")
                // JSON is accepted by the DSH YAML patch loader.
                let entry: [[String: Any]] = [["insert": [[
                    "id": "mcp-relay", "name": "@deepseek-ai/dsh-mcp-client",
                    "config": ["serverName": "relay", "transport": "stdio", "command": helper,
                        "args": [store.root.path, workerID.uuidString, backend.executable, backend.socket, job.id.uuidString]]
                ]]]]
                try JSONSerialization.data(withJSONObject: entry).write(to: patch, options: .atomic)
                launch.executable = helper
                launch.arguments = ["worker-run", worker.executable, sessionFile.path, patch.path,
                                    freshSession ? "fresh" : "resume", prompt]
            }
            if observation.state == .exited {
                if let previousID, observation.exitCode != 0 || observation.signal != nil {
                    let reason = delegationFailure(worker, observation: observation, backend: backend)
                    try saveDelegationFailure(reason, id: previousID)
                }
                try backend.invoke(["kill-session", "-t", worker.terminalName])
            }
            try JSONEncoder().encode(job).write(to: delegationURL(job.id), options: .atomic)
            try job.id.uuidString.write(to: latestDelegationURL(workerID), atomically: true, encoding: .utf8)
            do {
                try backend.start(launch, delegationID: job.id)
            } catch {
                try saveDelegationFailure("启动 DSH 失败。\(error.localizedDescription)", id: job.id)
                throw error
            }
            return job
        }
    }

    public func collectDelegation(_ id: UUID, commanderID: UUID, backend: TerminalBackend) throws -> DelegationResult {
        let job = try readDelegation(id)
        guard job.commanderID == commanderID else { throw WorkbenchError("此派工不属于当前 Codex 会话。") }
        return try withDelegationLock(job.workerID) {
            let (task, commander, sessions) = try delegationContext(commanderID)
            let worker = try delegationWorker(job.workerID, in: sessions)
            let rejection = rejectionURL(id)
            if FileManager.default.fileExists(atPath: rejection.path) {
                throw WorkbenchError(try String(contentsOf: rejection, encoding: .utf8))
            }
            let artifactDirectory = artifactRoot(task.id).appendingPathComponent(id.uuidString)
            if FileManager.default.fileExists(atPath: artifactDirectory.path) {
                let existing = try readArtifact(taskID: task.id, id: id)
                guard existing.manifest.senderID == worker.id, existing.manifest.recipientID == commander.id else {
                    throw WorkbenchError("已存在的产物与派工接收方不一致。")
                }
                return .delivered(try verifyArtifact(existing.manifest, as: commander))
            }
            let observation = try backend.observation(worker)
            guard observation.delegationID == id else {
                throw WorkbenchError("原派工进程已停止或已替换，未交付任何文件。")
            }
            if observation.state == .running { return .running }
            guard observation.signal == nil, observation.exitCode == 0 else {
                let failure = delegationFailure(worker, observation: observation, backend: backend)
                try saveDelegationFailure(failure, id: id)
                throw WorkbenchError(failure)
            }
            try validateWorktree(worker)
            let files: [URL]
            do {
                files = try job.files.map { try delegationFile($0, in: worker) }
                for (path, url) in zip(job.files, files) {
                    let current = try inspectArtifactFile(url)
                    guard current != job.before[path] else { throw WorkbenchError("DSH 未更新约定产物：\(path)") }
                }
            } catch {
                let reason = "派工未交付。\(error.localizedDescription)"
                try saveDelegationFailure(reason, id: id)
                throw WorkbenchError(reason)
            }
            let delivery = try publishArtifact(task: task, sender: worker, recipient: commander, title: job.title,
                                               summary: "DSH 已退出，Relay 已保存派工产物。请核对数据是否满足任务要求。",
                                               files: files, id: id)
            return .delivered(try verifyArtifact(delivery.manifest, as: commander))
        }
    }

    public func updatedRequirements(for jobID: UUID, commanderID: UUID) throws -> CollaborationTask? {
        let job = try readDelegation(jobID)
        guard job.commanderID == commanderID else { throw WorkbenchError("此派工不属于当前 Codex 会话。") }
        let (task, _, sessions) = try delegationContext(commanderID)
        _ = try delegationWorker(job.workerID, in: sessions)
        return job.requirementsRevision == task.requirementsRevision ? nil : task
    }

    private func delegationContext(_ id: UUID) throws -> (CollaborationTask, Session, [Session]) {
        let state = try store.loadState()
        guard let commander = state.sessions.first(where: { $0.id == id && $0.agent == .codex && !$0.isArchived && $0.isIntegration != true }),
              let task = state.tasks.first(where: { $0.id == commander.taskID }) else {
            throw WorkbenchError("当前指挥会话已归档或不属于主任务。")
        }
        let sessions = state.sessions.filter {
            $0.taskID == task.id && $0.repository == task.repository && $0.baseCommit == task.baseCommit && !$0.isArchived && $0.isIntegration != true
        }
        guard sessions.contains(where: { $0.id == id }) else { throw WorkbenchError("指挥会话的项目或基线已变化。") }
        return (task, commander, sessions)
    }

    private func delegationWorker(_ id: UUID, in sessions: [Session]) throws -> Session {
        guard let worker = sessions.first(where: { $0.id == id && $0.agent == .deepseek }) else {
            throw WorkbenchError("只能指派同一主任务中的有效 DSH 子任务。")
        }
        return worker
    }

    private func delegationFile(_ path: String, in worker: Session) throws -> URL {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard path.utf8.count <= 512, !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              components.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") }) else {
            throw WorkbenchError("输出必须是 DSH 工作区内的普通相对路径。")
        }
        let root = URL(fileURLWithPath: worker.worktree, isDirectory: true).resolvingSymlinksInPath()
        var url = root
        for component in components {
            url.appendPathComponent(String(component))
            let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey])
            guard values?.isSymbolicLink != true else { throw WorkbenchError("输出路径不能包含符号链接。") }
        }
        return url
    }

    var delegationDirectory: URL { store.root.appendingPathComponent("delegations", isDirectory: true) }
    private func delegationURL(_ id: UUID) -> URL { delegationDirectory.appendingPathComponent(id.uuidString + ".json") }
    func rejectionURL(_ id: UUID) -> URL { delegationDirectory.appendingPathComponent(id.uuidString + ".rejected") }
    func latestDelegationURL(_ worker: UUID) -> URL { delegationDirectory.appendingPathComponent(worker.uuidString + ".latest") }
    func readDelegation(_ id: UUID) throws -> DelegationJob {
        let job = try JSONDecoder().decode(DelegationJob.self, from: Data(contentsOf: delegationURL(id)))
        guard job.id == id else { throw WorkbenchError("派工编号与记录不一致。") }
        return job
    }

    func delegationPaneID(_ worker: Session, backend: TerminalBackend) -> UUID? {
        guard let result = try? backend.invoke(["show-options", "-qv", "-t", worker.terminalName, "@relay-delegation"]) else { return nil }
        return UUID(uuidString: result.text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func withDelegationLock<T>(_ workerID: UUID, _ operation: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: delegationDirectory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let url = delegationDirectory.appendingPathComponent(workerID.uuidString + ".lock")
        let fd = open(url.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw WorkbenchError("无法锁定 DSH 派工记录。") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw WorkbenchError("此 DSH 子任务正在处理另一项派工操作。") }
        return try operation()
    }

    public func stopDelegatedTerminal(_ session: Session, backend: TerminalBackend) throws {
        try withDelegationLock(session.id) {
            let observation = try backend.observation(session)
            guard observation.state != .absent else { return }
            if let id = observation.delegationID, let taskID = session.taskID,
               !FileManager.default.fileExists(atPath: artifactRoot(taskID).appendingPathComponent(id.uuidString).path) {
                let failure: String
                if observation.state == .exited, observation.exitCode != 0 || observation.signal != nil {
                    failure = delegationFailure(session, observation: observation, backend: backend)
                } else {
                    let output = try? backend.captureTail(session, lines: 18, includeBlankLines: false)
                    failure = "DSH 终端已由用户停止。此次未交付文件。\n\(output ?? "")"
                }
                try saveDelegationFailure(failure, id: id)
            }
            try backend.invoke(["kill-session", "-t", session.terminalName])
        }
    }

    func delegationFailure(_ worker: Session, observation: TerminalObservation, backend: TerminalBackend) -> String {
        // tmux prints its exit banner below the pane's blank rows.
        let detail = (try? backend.captureTail(worker, lines: 18, includeBlankLines: false)) ?? ""
        let reason = observation.exitCode.map { "退出码 \($0)" } ?? observation.signal ?? "退出原因未知"
        return "DSH 未成功完成（\(reason)）。此次未交付文件。\n\(detail)"
    }

    private func saveDelegationFailure(_ failure: String, id: UUID) throws {
        let url = rejectionURL(id)
        if !FileManager.default.fileExists(atPath: url.path) {
            try failure.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}
