import SwiftUI
import RelayCore

struct SessionRecoveryBar: View {
    @ObservedObject var model: WorkbenchModel
    let session: Session
    let recovery: SessionRecovery
    var allowRestart = true
    @State private var confirmRestart = false
    @State private var resumeHistory = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(AgentPresence.label(recovery.title))
                .font(.callout.weight(.medium)).foregroundStyle(recovery.kind == .failedExit || recovery.kind == .missing ? AgentPresence.failed.color : Color.secondary)
            Text(recovery.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                if recovery.canRestart && allowRestart {
                    Button("重新启动") { resumeHistory = false; confirmRestart = true }
                    if session.agent == .codex { Button("恢复 Codex 历史") { resumeHistory = true; confirmRestart = true } }
                }
                if recovery.kind == .unknown {
                    Button("重新检查") { model.refresh() }
                    Button("检查启动环境") { model.inspectLaunch(session) }
                }
            }.buttonStyle(RelayButtonStyle()).controlSize(.small)
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .confirmationDialog("重启会替换旧终端输出。代码与笔记会保留。", isPresented: $confirmRestart) {
            Button(resumeHistory ? "打开 Codex 历史选择器" : "重新启动") { model.start(session, resume: resumeHistory, restart: true) }
        }
    }
}
