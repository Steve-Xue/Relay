import SwiftUI
import RelayCore

struct TaskActivityView: View {
    let sessions: [Session]
    @State private var commits: [Entry] = []

    private struct Entry: Identifiable, Sendable {
        let session: Session
        let date: Date
        let action: String
        var commit: String? = nil
        var id: String { session.id.uuidString + (commit ?? action) }
    }

    private var entries: [Entry] {
        let lifecycle = sessions.flatMap { session -> [Entry] in
            var events = [Entry(
                session: session,
                date: session.createdAt,
                action: session.handoffFromID == nil ? "子任务已创建" : "子任务已接手"
            )]
            if let date = session.lastLaunchAt {
                events.append(Entry(session: session, date: date, action: "会话已启动"))
            }
            if let date = session.lastStopAt {
                events.append(Entry(session: session, date: date, action: "会话已停止"))
            }
            return events
        }
        let visibleIDs = Set(sessions.map(\.id))
        return (lifecycle + commits.filter { visibleIDs.contains($0.session.id) }).sorted { first, second in
            first.date == second.date ? first.id < second.id : first.date > second.date
        }
    }

    nonisolated private static func recentCommits(in sessions: [Session]) -> [Entry] {
        sessions.flatMap { session -> [Entry] in
            guard !Task.isCancelled, !session.baseCommit.isEmpty,
                  session.baseCommit.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  let result = try? Runner.run("/usr/bin/git", [
                    "--no-pager", "log", "--no-show-signature", "--no-notes", "-n", "5",
                    "--format=%h%x09%ct", session.baseCommit + "..HEAD", "--"
                  ], cwd: session.worktree) else { return [] }
            return result.text.split(separator: "\n").compactMap { line in
                let fields = line.split(separator: "\t")
                guard fields.count == 2, let timestamp = Int64(fields[1]) else { return nil }
                return Entry(
                    session: session,
                    date: Date(timeIntervalSince1970: TimeInterval(timestamp)),
                    action: "工作区提交",
                    commit: String(fields[0])
                )
            }
        }
    }

    var body: some View {
        let entries = entries
        VStack(alignment: .leading, spacing: 8) {
            Text("动态").font(.system(size: 13, weight: .semibold))
            if entries.isEmpty {
                Text("添加子任务后，活动会显示在这里。")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
            } else {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(entries) { entry in
                        HStack(spacing: 12) {
                            AgentAvatar(agent: entry.session.agent)
                            HStack(spacing: 7) {
                                Text(entry.session.agent.rawValue)
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                Text(entry.action).foregroundStyle(.secondary)
                                if let commit = entry.commit {
                                    Text(commit).font(.system(size: 11, design: .monospaced))
                                }
                                Text(entry.session.title).lineLimit(1)
                            }.font(.system(size: 13))
                            Spacer(minLength: 8)
                            Text(entry.date, format: .dateTime.month(.twoDigits).day(.twoDigits).hour().minute())
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .fixedSize()
                        }
                        .help(entry.date.formatted(date: .complete, time: .standard))
                    }
                }
            }
        }.task(id: sessions.map(\.id)) {
            guard !sessions.isEmpty else { return }
            let sessions = sessions
            while !Task.isCancelled {
                let query = Task.detached(priority: .utility) { Self.recentCommits(in: sessions) }
                let result = await withTaskCancellationHandler {
                    await query.value
                } onCancel: {
                    query.cancel()
                }
                guard !Task.isCancelled else { return }
                commits = result
                try? await Task.sleep(for: .seconds(20))
            }
        }
    }
}
