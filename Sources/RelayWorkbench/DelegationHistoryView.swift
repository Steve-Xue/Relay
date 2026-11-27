import RelayCore
import SwiftUI

extension DelegationActivity.Phase {
    var title: String {
        switch self {
        case .running: return "派工执行中"
        case .waitingForCollection: return "等待校验交付"
        case .delivered: return "已校验交付"
        case .failed: return "派工失败"
        case .interrupted: return "派工已中断"
        case .unknown: return "派工状态待确认"
        }
    }
}

struct DelegationHistoryView: View {
    @ObservedObject var model: WorkbenchModel
    let session: Session

    @Environment(\.dismiss) private var dismiss
    @State private var history: [DelegationActivity] = []
    @State private var error: String?
    @State private var loading = true

    private var task: CollaborationTask? { model.tasks.first { $0.id == session.taskID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            RelaySheetHeading(title: "派工记录", subtitle: session.title)
            if loading {
                ProgressView()
            } else if let error {
                Text(error).foregroundStyle(.red)
            } else if history.isEmpty {
                Text("暂无派工记录").foregroundStyle(.secondary)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(history) { run in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(run.title).font(.headline)
                                Spacer()
                                Text(run.phase.title)
                                    .foregroundStyle(run.phase == .failed ? Color.red : Color.secondary)
                            }
                            if let task, task.requirementsRevision != run.requirementsRevision {
                                Text("此轮派工使用了先前的任务要求").font(.caption).foregroundStyle(.secondary)
                            }
                            if let date = run.createdAt {
                                Text(date.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Text(run.files.joined(separator: "、")).font(.system(.caption, design: .monospaced))
                            DisclosureGroup("派工指令") {
                                Text(run.instruction).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                            }
                            if let directory = run.deliveryDirectory {
                                Button("在访达中查看此轮交付") { NSWorkspace.shared.open(directory) }
                                    .buttonStyle(RelayButtonStyle()).controlSize(.small)
                            }
                            if let detail = run.detail {
                                DisclosureGroup("查看失败详情") {
                                    Text(detail).font(.system(.caption, design: .monospaced))
                                        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                                }
                            }
                        }
                        Divider()
                    }
                }
            }
            HStack {
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(RelayButtonStyle())
            }
        }
        .relaySheet(width: 610, height: 480)
        .task(id: model.delegationActivities[session.id]) {
            let service = model.service, backend = model.backend
            do {
                let updated = try await Task.detached(priority: .utility) {
                    try service.delegationHistory(for: session, backend: backend)
                }.value
                guard !Task.isCancelled else { return }
                history = updated
                error = nil
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
            loading = false
        }
    }
}
