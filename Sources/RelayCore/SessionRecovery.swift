import Foundation

public struct SessionRecovery: Sendable {
    public enum Kind: Sendable { case ready, running, cleanExit, failedExit, stopped, missing, unknown, archived }
    public let kind: Kind
    public let title: String
    public let detail: String
    public var needsAttention: Bool { kind == .failedExit || kind == .missing || kind == .unknown }
    public var canStart: Bool { kind == .ready || kind == .stopped || kind == .missing }
    public var canRestart: Bool { kind == .cleanExit || kind == .failedExit }
}

extension WorkspaceService {
    public func recovery(_ session: Session, backend: TerminalBackend?) -> SessionRecovery {
        let observation = Result { try backendSnapshot(backend)[session.terminalName] ?? .absent }
        return recovery(session, observation: observation)
    }

    public func recoveries(_ sessions: [Session], backend: TerminalBackend?) -> [UUID: SessionRecovery] {
        guard !sessions.isEmpty else { return [:] }
        let snapshot = Result { try backendSnapshot(backend) }
        return sessions.reduce(into: [:]) { result, session in
            result[session.id] = recovery(session, observation: snapshot.map { $0[session.terminalName] ?? .absent })
        }
    }

    private func backendSnapshot(_ backend: TerminalBackend?) throws -> [String: TerminalObservation] {
        guard let backend else { throw WorkbenchError("缺少终端后端，请检查启动环境。") }
        return try backend.observations()
    }

    private func recovery(_ session: Session, observation: Result<TerminalObservation, Error>) -> SessionRecovery {
        if session.isArchived { return SessionRecovery(kind: .archived, title: "已交接归档", detail: "原工作区保留供回看，请到接手会话继续工作。") }
        do {
            let observation = try observation.get()
            switch observation.state {
            case .running: return SessionRecovery(kind: .running, title: "运行中", detail: "可以重新连接原进程；不会重复启动。")
            case .exited:
                if let signal = observation.signal { return SessionRecovery(kind: .failedExit, title: "异常退出 · 信号 \(signal)", detail: "终端输出仍保留。先检查输出，再决定重新启动或交接。") }
                if let code = observation.exitCode {
                    return SessionRecovery(kind: code == 0 ? .cleanExit : .failedExit, title: code == 0 ? "正常退出 · 退出码 0" : "异常退出 · 退出码 \(code)", detail: "可以查看保留的终端输出。进程退出不代表任务已经完成。")
                }
                return SessionRecovery(kind: .unknown, title: "已退出 · 原因未知", detail: "没有可确认的退出码。请先查看保留的终端输出。")
            case .absent:
                if let stopped = session.lastStopAt, stopped >= (session.lastLaunchAt ?? .distantPast) {
                    return SessionRecovery(kind: .stopped, title: "已停止", detail: "代码和笔记保留，可以重新启动或选择其他 Agent 接手。")
                }
                if session.lastLaunchAt != nil {
                    return SessionRecovery(kind: .missing, title: "未找到原进程", detail: "可能发生后端重启、系统重启或外部停止。代码保留，但无法恢复原进程；可手动重新启动。")
                }
                return SessionRecovery(kind: .ready, title: "未运行", detail: "可以手动启动。旧版本会话可能没有历史启动记录，不能据此判断是否发生过异常。")
            }
        } catch { return SessionRecovery(kind: .unknown, title: "状态未知", detail: error.localizedDescription) }
    }
}
