import Foundation

public struct SubtaskHandoff: Sendable {
    public let target: Session
    public let state: WorkbenchState
}

extension WorkspaceService {
    public func receiveSubtask(_ source: Session, state: WorkbenchState, agent: Agent, executable: String, arguments: [String], fingerprint: String, backend: TerminalBackend) throws -> SubtaskHandoff {
        guard state.version == 2, Set(state.sessions.map(\.id)).count == state.sessions.count,
              Set(state.tasks.map(\.id)).count == state.tasks.count,
              let index = state.sessions.firstIndex(where: { $0.id == source.id }), state.sessions[index] == source,
              !source.isArchived, source.isIntegration != true,
              let taskIndex = state.tasks.firstIndex(where: { $0.id == source.taskID }),
              state.tasks[taskIndex].repository == source.repository, state.tasks[taskIndex].baseCommit == source.baseCommit else {
            throw WorkbenchError("来源子任务已变化、已被接手或不属于当前主任务，请重新打开交接。")
        }
        let task = state.tasks[taskIndex]
        let activeIDs = Set(state.sessions.filter { $0.taskID == task.id && !$0.isArchived && $0.isIntegration != true && $0.id != source.id }.map(\.id))
        guard Set(source.dependencyIDs ?? []).isSubset(of: activeIDs) else { throw WorkbenchError("来源依赖不完整，请先检查子任务关系。") }
        if let integrationID = task.integration?.sessionID, let integration = state.sessions.first(where: { $0.id == integrationID }) {
            guard try backend.inspectedState(integration) != .running else { throw WorkbenchError("请先停止主任务的整合终端，再交接子任务。") }
            if let run = task.validation {
                guard try backend.inspectedState(validationSession(run, integration: integration)) != .running else { throw WorkbenchError("请先停止主任务的测试，再交接子任务。") }
            }
        }
        try verifyHandoffPreview(source, fingerprint: fingerprint, backend: backend)
        var target = try receive(source, agent: agent, executable: executable, arguments: arguments, expectedFingerprint: fingerprint)
        target.title = source.title; target.taskID = source.taskID; target.scope = source.scope
        target.dependencyIDs = source.dependencyIDs; target.progress = source.progress; target.handoffFromID = source.id
        var next = state
        next.sessions[index].supersededBy = target.id
        for i in next.sessions.indices where next.sessions[i].taskID == task.id && !next.sessions[i].isArchived {
            next.sessions[i].dependencyIDs = next.sessions[i].dependencyIDs?.map { $0 == source.id ? target.id : $0 }
        }
        next.tasks[taskIndex].accepted = false
        next.tasks[taskIndex].integration = nil; next.tasks[taskIndex].validation = nil
        let context: URL
        do { context = try brief(task: next.tasks[taskIndex], session: target, sessions: next.sessions + [target]) }
        catch { throw WorkbenchError("接手工作区已生成，但分工说明写入失败，来源未替换。新工作区：\(target.worktree)\n\(error.localizedDescription)") }
        target.notes += "\n\n主任务与分工说明：\(context.path)\n接手后请重新检查代码并验证，原整合与测试结果不再有效。"
        next.sessions.append(target)
        return SubtaskHandoff(target: target, state: next)
    }
}
