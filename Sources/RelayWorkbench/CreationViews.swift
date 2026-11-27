import SwiftUI
import AppKit
import RelayCore

private struct RepositoryField: View {
    @Binding var path: String
    var body: some View {
        HStack {
            TextField("项目文件夹路径", text: $path).textFieldStyle(.roundedBorder)
                .accessibilityLabel("项目文件夹路径")
            Button("选择…") {
                let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
                if panel.runModal() == .OK { path = panel.url?.path ?? "" }
            }.buttonStyle(RelayButtonStyle())
        }
    }
}

struct NewTaskView: View {
    @ObservedObject var model: WorkbenchModel
    @Environment(\.dismiss) private var dismiss
    @State private var repository = ""
    @State private var title = ""
    @State private var goal = ""
    @State private var instructions = ""
    @State private var acceptance = ""
    @State private var autoStart = false
    @State private var deepSeekKey = ""
    @FocusState private var titleFocused: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            RelaySheetHeading(title: "新建主任务")
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 9) {
                        Text("项目文件夹").font(.headline)
                        RepositoryField(path: $repository)
                        Text("项目需已有 Git 提交。子任务只带入已提交的代码。").font(.callout).foregroundStyle(.secondary)
                    }
                    TextField("任务名称，例如：增加登录功能", text: $title).textFieldStyle(.roundedBorder)
                        .focused($titleFocused).accessibilityLabel("任务名称")
                    TextField("整个任务要实现什么？", text: $goal, axis: .vertical).lineLimit(2...4).textFieldStyle(.roundedBorder)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("共同说明").font(.headline)
                        TextEditor(text: $instructions).font(.system(size: 13)).relayEditor(height: 88)
                            .accessibilityLabel("共同说明").accessibilityHint("填写接口约定、数据格式或待确认事项")
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("验收要求").font(.headline)
                        TextEditor(text: $acceptance).font(.system(size: 13)).relayEditor(height: 68).accessibilityLabel("验收要求")
                    }
                    Toggle("创建后自动派工", isOn: $autoStart)
                    if autoStart {
                        SecureField(model.service.store.hasDeepSeekKey ? "更换 DeepSeek API Key（可选）" : "DeepSeek API Key",
                                    text: $deepSeekKey).textFieldStyle(.roundedBorder)
                        Text("创建 Codex 和 DeepSeek 子任务，并用上面的目标启动 Codex 指挥模式。")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }.padding(2)
            }.disabled(model.busy)
            Divider()
            HStack(spacing: 12) {
                if model.busy { ProgressView().controlSize(.small) }
                if let message = model.creationError {
                    Text(message).font(.callout).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("task-creation-error")
                } else {
                    Text(model.busy ? "正在检查项目…" : "草稿自动保存").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(RelayButtonStyle()).disabled(model.busy)
                Button(model.busy ? "创建中…" : (autoStart ? "创建并启动" : "创建主任务")) {
                    model.createTask(repository: repository, title: title, goal: goal, instructions: instructions,
                                     acceptance: acceptance, autoStart: autoStart, deepSeekKey: deepSeekKey)
                }.keyboardShortcut(.return, modifiers: .command).buttonStyle(RelayButtonStyle(prominent: true))
                    .disabled(repository.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busy)
            }
        }.relaySheet(width: 620, height: 660)
        .interactiveDismissDisabled(model.busy)
        .onAppear {
            model.creationError = nil
            let draft = model.taskDraft
            repository = draft.repository; title = draft.title; goal = draft.goal
            instructions = draft.instructions; acceptance = draft.acceptance
            titleFocused = true
        }
        .onChange(of: TaskCreationDraft(repository: repository, title: title, goal: goal, instructions: instructions, acceptance: acceptance)) { _, draft in
            model.saveTaskDraft(draft)
        }
        .onChange(of: repository) { _, _ in model.creationError = nil }
    }
}

struct NewSessionView: View {
    @ObservedObject var model: WorkbenchModel
    @Environment(\.dismiss) private var dismiss
    @State private var repository = ""
    @State private var title = ""
    @State private var goal = ""
    @State private var scope = ""
    @State private var dependencies: [UUID] = []
    @State private var agent = Agent.codex
    @State private var executable = LaunchDefaults.path("codex")
    @State private var args = "[]"
    @State private var formError = ""
    @State private var reviewedHandoff: HandoffPreview?
    @FocusState private var titleFocused: Bool
    private var task: CollaborationTask? { model.newSessionTask }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            RelaySheetHeading(
                title: model.transferSource != nil ? "交接给另一位 Agent" : (task == nil ? "新建独立会话" : "添加子任务"),
                subtitle: task?.title
            )
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if task == nil && model.transferSource == nil { RepositoryField(path: $repository) }
                    if let source = model.transferSource {
                        Text(source.title).font(.headline)
                        if !source.goal.isEmpty { Text(source.goal).font(.callout).foregroundStyle(.secondary) }
                        if source.taskID != nil {
                            Text("保留分工和进度，后续依赖转给接手者。原会话归档，整合和测试需重跑。")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        HandoffChecklist(source: source, service: model.service, backend: model.backend, reviewed: $reviewedHandoff)
                        Divider()
                    }
                    Picker("负责人", selection: $agent) { ForEach(Agent.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                    if model.transferSource == nil {
                        TextField("子任务名称，例如：实现登录页面", text: $title).textFieldStyle(.roundedBorder)
                            .focused($titleFocused).accessibilityLabel("会话或子任务名称")
                        TextField("这位 Agent 需要完成什么？", text: $goal, axis: .vertical).lineLimit(3...5).textFieldStyle(.roundedBorder)
                    }
                    if let task {
                        TextField("负责范围，例如：登录页面与表单，不修改接口", text: $scope, axis: .vertical).lineLimit(2...3).textFieldStyle(.roundedBorder)
                        let siblings = model.children(task)
                        if !siblings.isEmpty {
                            DisclosureGroup("前置任务（可选）") {
                                VStack(alignment: .leading, spacing: 9) {
                                    Text("前置任务完成后才可启动。").font(.callout).foregroundStyle(.secondary)
                                    ForEach(siblings) { child in
                                        Toggle(child.title, isOn: Binding(get: { dependencies.contains(child.id) }, set: { value in if value { dependencies.append(child.id) } else { dependencies.removeAll { $0 == child.id } } }))
                                    }
                                }.padding(.vertical, 9)
                            }
                        }
                    }
                    DisclosureGroup("启动设置") {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                TextField("可执行文件绝对路径", text: $executable).textFieldStyle(.roundedBorder)
                                Button("选择…") {
                                    let panel = NSOpenPanel(); panel.canChooseFiles = true; panel.canChooseDirectories = false
                                    if panel.runModal() == .OK { executable = panel.url?.path ?? "" }
                                }.buttonStyle(RelayButtonStyle())
                            }
                            TextField("参数 JSON 数组", text: $args).textFieldStyle(.roundedBorder).font(.system(.caption, design: .monospaced))
                        }.padding(.vertical, 10)
                    }
                    if executable.isEmpty { Text("未找到启动程序。请在「启动设置」中选择。").font(.callout).foregroundStyle(.orange) }
                    if let message = model.creationError { Text(message).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
                    if !formError.isEmpty { Text(formError).font(.callout).foregroundStyle(.red) }
                }.padding(2)
            }.disabled(model.busy)
            Divider()
            HStack(spacing: 12) {
                if model.busy { ProgressView().controlSize(.small); Text("正在准备独立工作区…").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(RelayButtonStyle()).disabled(model.busy)
                Button(model.busy ? "创建中…" : (model.transferSource != nil ? "创建接手会话" : (task == nil ? "创建会话" : "创建子任务"))) {
                    do {
                        let arguments = try JSONDecoder().decode([String].self, from: Data(args.utf8))
                        model.create(repository: repository, title: title, agent: agent, goal: goal, scope: scope, dependencies: dependencies, executable: executable, arguments: arguments, handoffFingerprint: reviewedHandoff?.fingerprint)
                    } catch { formError = "参数格式需为字符串数组，例如 [\"web\", \"--no-open\"]。" }
                }.keyboardShortcut(.return, modifiers: .command).buttonStyle(RelayButtonStyle(prominent: true)).disabled(repository.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || executable.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busy || (model.transferSource != nil && (reviewedHandoff == nil || reviewedHandoff?.untracked.isEmpty == false)))
            }
        }.relaySheet(width: 620, height: 600)
        .interactiveDismissDisabled(model.busy)
        .onAppear {
            model.creationError = nil
            if let task { repository = task.repository }
            if let source = model.transferSource { repository = source.repository; title = source.title + " · 接手"; goal = source.goal; agent = source.agent == .codex ? .deepseek : .codex }
            titleFocused = true
        }
        .onChange(of: agent) { _, value in
            switch value {
            case .codex: executable = LaunchDefaults.path("codex"); args = "[]"
            case .deepseek: executable = LaunchDefaults.path("dsh"); args = "[\"web\", \"--no-open\", \"--host\", \"127.0.0.1\", \"--port\", \"0\"]"
            case .shell: executable = "/bin/zsh"; args = "[\"-l\"]"
            }
        }
        .onChange(of: args) { _, _ in formError = "" }
        .onChange(of: repository) { _, _ in model.creationError = nil }
    }
}
