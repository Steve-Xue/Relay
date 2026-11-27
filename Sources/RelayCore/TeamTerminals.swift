import Foundation

public struct TeamTerminal: Codable, Sendable {
    public let id: UUID
    public let name: String
    public let agent: Agent
    public let state: String
}

extension WorkspaceService {
    private func terminalTeam(member: UUID, jobID: UUID?, backend: TerminalBackend) throws -> [Session] {
        let state = try store.loadState()
        guard let source = state.sessions.first(where: { $0.id == member && !$0.isArchived && $0.isIntegration != true }),
              let task = state.tasks.first(where: { $0.id == source.taskID }),
              source.repository == task.repository, source.baseCommit == task.baseCommit else {
            throw WorkbenchError("当前会话不属于有效的 Relay 主任务。")
        }
        if let jobID {
            let job = try readDelegation(jobID)
            guard source.agent == .deepseek, job.workerID == member, delegationPaneID(source, backend: backend) == jobID,
                  try backend.inspectedState(source) == .running else {
                throw WorkbenchError("此 DSH 派工的终端访问已结束。")
            }
        } else if source.agent != .codex {
            throw WorkbenchError("此会话未启用团队终端工具。")
        }
        return state.sessions.filter {
            $0.taskID == task.id && $0.repository == task.repository && $0.baseCommit == task.baseCommit
                && !$0.isArchived && $0.isIntegration != true
        }
    }

    public func teamTerminals(member: UUID, jobID: UUID?, backend: TerminalBackend) throws -> [TeamTerminal] {
        let sessions = try terminalTeam(member: member, jobID: jobID, backend: backend)
        let observations = try backend.observations()
        return sessions.map {
            let status: String
            switch observations[$0.terminalName]?.state {
            case .running: status = "running"
            case .exited: status = "exited"
            default: status = "not started"
            }
            return TeamTerminal(id: $0.id, name: $0.title, agent: $0.agent, state: status)
        }
    }

    private func terminalTarget(_ id: UUID, member: UUID, jobID: UUID?, backend: TerminalBackend) throws -> Session {
        guard let target = try terminalTeam(member: member, jobID: jobID, backend: backend).first(where: { $0.id == id }) else {
            throw WorkbenchError("只能操作当前主任务的终端。")
        }
        return target
    }

    public func readTeamTerminal(_ id: UUID, member: UUID, jobID: UUID?, backend: TerminalBackend) throws -> String {
        let target = try terminalTarget(id, member: member, jobID: jobID, backend: backend)
        guard try backend.inspectedState(target) != .absent else { throw WorkbenchError("目标终端还未启动。") }
        return try backend.captureTail(target, lines: 60)
    }

    public func writeTeamTerminal(_ id: UUID, member: UUID, jobID: UUID?, input: String?, key: String?,
                                  backend: TerminalBackend) throws {
        let target = try terminalTarget(id, member: member, jobID: jobID, backend: backend)
        guard target.id != member, target.agent == .codex else {
            throw WorkbenchError("当前仅支持向另一位 Agent 的交互式 Codex 面板输入；请使用 delegate 继续 DSH 任务。")
        }
        let result = try backend.invoke(["display-message", "-p", "-t", target.terminalName,
                                         "#{pane_id}|#{pane_dead}|#{pane_in_mode}|#{pane_current_command}"])
        let pane = result.text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "|")
        guard pane.count == 4, pane[0].first == "%", pane[1] == "0", pane[2] == "0",
              pane[3].lowercased() == "codex" else {
            throw WorkbenchError("目标未运行可接收输入的 Codex 终端。")
        }
        if let input, key == nil {
            guard !input.isEmpty, input.utf8.count <= 2000,
                  !input.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
                throw WorkbenchError("终端输入须为单行文字，最多 2000 字节。")
            }
            try backend.invoke(["send-keys", "-t", String(pane[0]), "-l", "[Relay Agent] " + input])
        } else if let key, input == nil, ["Left", "Right", "Up", "Down"].contains(key) {
            try backend.invoke(["send-keys", "-t", String(pane[0]), key])
        } else {
            throw WorkbenchError("请选择单行输入或一个方向键。")
        }
    }
}
