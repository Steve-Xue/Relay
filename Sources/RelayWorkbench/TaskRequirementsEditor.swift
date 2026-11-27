import SwiftUI
import RelayCore

struct TaskRequirementsEditor: View {
    let model: WorkbenchModel
    let task: CollaborationTask
    @State private var draft: CollaborationTask
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    init(model: WorkbenchModel, task: CollaborationTask) {
        self.model = model
        self.task = task
        _draft = State(initialValue: task)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            RelaySheetHeading(title: "编辑任务要求")
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("任务名称").font(.headline)
                    TextField("任务名称", text: $draft.title).textFieldStyle(.roundedBorder)
                    field("任务目标", text: $draft.goal)
                    field("共同说明", text: $draft.sharedInstructions)
                    field("验收要求", text: $draft.acceptance)
                }.padding(2)
            }
            Text("新要求从下一轮派工生效。Codex 收取旧派工时会看到变更提示。")
                .font(.caption).foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    do { try model.saveRequirements(draft); dismiss() }
                    catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
                    .disabled(draft == task || draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.relaySheet(width: 600, height: 560)
        .interactiveDismissDisabled(draft != task)
    }

    private func field(_ title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            TextEditor(text: text).relayEditor(height: 70).accessibilityLabel(title)
        }
    }
}
