import SwiftUI
import RelayCore

struct LaunchInspectionView: View {
    let report: LaunchReport
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            RelaySheetHeading(title: "启动环境检查", subtitle: report.title)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if !report.pluginProfiles.isEmpty {
                        DisclosureGroup("DSH 插件配置") {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(report.pluginProfiles) { profile in
                                    Text(profile.title).font(.headline)
                                    Text(profile.detail).font(.callout).textSelection(.enabled)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    ForEach(report.checks) { check in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: check.level == .blocked ? "xmark.circle.fill" : check.level == .warning ? "info.circle" : "checkmark.circle.fill")
                                .foregroundStyle(check.level == .blocked ? Color.red : check.level == .warning ? .secondary : .green)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(check.title).font(.headline)
                                Text(check.detail).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(2)
            }
            Divider()
            HStack {
                Text(report.canLaunch ? "检查通过" : "修复上述问题后再启动").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(RelayButtonStyle())
            }
        }.relaySheet(width: 580, height: 530)
    }
}

struct HandoffChecklist: View {
    let source: Session
    let service: WorkspaceService
    let backend: TerminalBackend?
    @Binding var reviewed: HandoffPreview?
    @State private var snapshot: HandoffPreview?
    @State private var loading = true
    @State private var message: String?
    @State private var revision = UUID()

    private func fileList(_ title: String, paths: [String], explanation: String) -> some View {
        DisclosureGroup("\(title) · \(paths.count)") {
            VStack(alignment: .leading, spacing: 6) {
                Text(explanation).font(.caption).foregroundStyle(.secondary)
                if paths.isEmpty { Text("无").font(.caption).foregroundStyle(.secondary) }
                ForEach(Array(paths.prefix(200).enumerated()), id: \.offset) { _, path in
                    Text(path).font(.caption.monospaced()).textSelection(.enabled)
                }
                if paths.count > 200 { Text("仅展示前 200 项；请打开来源工作区检查完整内容。").font(.caption).foregroundStyle(.secondary) }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("交接文件清单").font(.headline)
                Spacer()
                Button("刷新检查") { revision = UUID() }.buttonStyle(RelayButtonStyle()).controlSize(.small).disabled(loading)
            }
            Text(source.worktree).font(.caption.monospaced()).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle).help(source.worktree).textSelection(.enabled)
            if loading { ProgressView("正在检查来源和文件…").controlSize(.small) }
            if let message { Text(message).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            if let snapshot {
                Text("基线 \(source.baseCommit.prefix(10)) → HEAD \(snapshot.head.prefix(10)) · \(snapshot.checkedAt.formatted(date: .omitted, time: .standard))")
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
                fileList("纳入交接的改动", paths: snapshot.tracked.map { $0.change + "  " + $0.path }, explanation: "包含基线后的提交和未提交改动。重命名按删除与新增展示。")
                fileList("未跟踪 · 不会带入", paths: snapshot.untracked, explanation: "如需带入，先审查文件，再暂存并刷新。请排除密钥。")
                if !snapshot.untracked.isEmpty {
                    Text("未跟踪文件需先处理，当前仅可导出交接包。").font(.callout).foregroundStyle(.orange)
                }
                fileList("Git 忽略 · 不会带入", paths: snapshot.ignored, explanation: "忽略目录合并为一项，仅显示路径。")
                Text("交接前请检查改动中是否有敏感信息。").font(.callout).foregroundStyle(.secondary)
            }
        }
        .task(id: revision) {
            loading = true; reviewed = nil; snapshot = nil; message = nil
            let source = source, service = service, backend = backend
            do {
                let result = try await Task.detached {
                    guard let backend else { throw WorkbenchError("缺少 tmux，无法确认来源会话状态。") }
                    let state = try backend.inspectedState(source)
                    return (state, try service.handoffPreview(source))
                }.value
                guard !Task.isCancelled else { return }
                snapshot = result.1
                if result.0 == .running { message = "来源会话仍在运行。停止后再打开此窗口检查。" }
                else { reviewed = result.1 }
            } catch {
                guard !Task.isCancelled else { return }
                message = error.localizedDescription
            }
            loading = false
        }
    }
}

struct HandoffExportView: View {
    @ObservedObject var model: WorkbenchModel
    let source: Session
    @Environment(\.dismiss) private var dismiss
    @State private var reviewed: HandoffPreview?
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            RelaySheetHeading(title: "导出交接包", subtitle: source.title)
            Divider()
            ScrollView { HandoffChecklist(source: source, service: model.service, backend: model.backend, reviewed: $reviewed).padding(2) }.disabled(model.busy)
            if let error = model.creationError { Text(error).font(.callout).foregroundStyle(.red) }
            Divider()
            HStack {
                if model.busy { ProgressView().controlSize(.small) }
                Text("仅导出任务说明与代码补丁。").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(RelayButtonStyle()).disabled(model.busy)
                Button("导出交接包") { if let reviewed { model.exportHandoff(source, fingerprint: reviewed.fingerprint) } }
                    .buttonStyle(RelayButtonStyle(prominent: true)).disabled(reviewed == nil || model.busy)
            }
        }.relaySheet(width: 620, height: 570).interactiveDismissDisabled(model.busy)
        .onAppear { model.creationError = nil }
    }
}
