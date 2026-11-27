import SwiftUI
import AppKit
import Combine
import RelayCore
import class SwiftTerm.LocalProcessTerminalView

private enum Style {
    static let canvas = RelayTheme.canvas
    static let line = RelayTheme.line
}
private struct SectionRule: View {
    var body: some View {
        Rectangle().fill(RelayTheme.line).frame(height: 1).accessibilityHidden(true)
    }
}

struct WorkbenchView: View {
    @ObservedObject var model: WorkbenchModel
    @State private var query = ""
    @State private var removal: WorkspaceRemoval?
    @State private var attentionOnly = false
    private func matches(_ task: CollaborationTask) -> Bool {
        let children = model.children(task)
        let textMatches = query.isEmpty || ([task.title, URL(fileURLWithPath: task.repository).lastPathComponent] + children.map { $0.title + " " + $0.agent.rawValue }).contains { $0.localizedCaseInsensitiveContains(query) }
        return textMatches && (!attentionOnly || children.contains(where: needsAttention))
    }

    private func needsAttention(_ session: Session) -> Bool {
        let kind = model.details[session.id]?.recovery?.kind
        let phase = model.delegationActivities[session.id]?.phase
        return session.taskProgress == .waiting || session.taskProgress == .review || kind == .failedExit || kind == .missing
            || phase == .failed || phase == .interrupted
    }
    private let timer = Timer.publish(every: 4, on: .main, in: .common).autoconnect()
    private var repositories: [String] { Array(Set(model.tasks.map(\.repository))).sorted() }
    var body: some View {
        NavigationSplitView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Relay").font(.system(size: 19, weight: .semibold)).foregroundStyle(RelayTheme.ink)
                        Text("AGENT WORKSPACE").font(.system(size: 8, weight: .medium, design: .monospaced)).foregroundStyle(RelayTheme.muted)
                    }
                    Spacer()
                }.padding(.horizontal, 18).padding(.top, 20).padding(.bottom, 8)
                VStack(alignment: .leading, spacing: 4) {
                    Button { model.showingTask = true } label: {
                        HStack {
                            Label("新建主任务", systemImage: "square.and.pencil")
                            Spacer()
                            Text("⌘N").font(.caption.monospaced()).foregroundStyle(RelayTheme.muted)
                        }.frame(maxWidth: .infinity)
                    }.buttonStyle(RelayButtonStyle())
                    Button("新建独立会话") { model.newSession() }
                        .buttonStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(RelayTheme.muted)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                }.padding(.horizontal, 15)
                VStack(spacing: 9) {
                    HStack(spacing: 7) { Image(systemName: "magnifyingglass").foregroundStyle(RelayTheme.muted); TextField("查找项目、任务或会话", text: $query).textFieldStyle(.plain).font(.system(size: 12)); if !query.isEmpty { Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(RelayTheme.muted).help("清除搜索") } }
                        .padding(9).background(RelayTheme.field, in: RoundedRectangle(cornerRadius: 6)).overlay(RoundedRectangle(cornerRadius: 6).stroke(RelayTheme.line))
                    HStack { Text("工作空间").font(.caption2.weight(.medium)).foregroundStyle(RelayTheme.muted); Spacer(); Button { attentionOnly.toggle() } label: { Label("需关注", systemImage: attentionOnly ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle").font(.caption2) }.buttonStyle(.plain).foregroundStyle(attentionOnly ? RelayTheme.ink : RelayTheme.muted) }
                }.padding(.horizontal, 15).padding(.bottom, 3)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(repositories.filter { repo in model.tasks.contains { $0.repository == repo && matches($0) } }, id: \.self) { repository in
                            HStack {
                                Image(systemName: "folder")
                                Text(URL(fileURLWithPath: repository).lastPathComponent).lineLimit(1).help(repository)
                                Spacer()
                                Text("\(model.tasks.filter { $0.repository == repository }.count)").monospacedDigit()
                                Menu {
                                    Button("删除项目…", role: .destructive) { removal = .project(repository) }
                                } label: { Image(systemName: "ellipsis") }
                                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("项目操作")
                            }.font(.system(size: 11, weight: .medium)).foregroundStyle(RelayTheme.muted)
                                .padding(.horizontal, 10).padding(.top, 15).padding(.bottom, 3)
                                .contextMenu { Button("删除项目…", role: .destructive) { removal = .project(repository) } }
                            ForEach(model.tasks.filter { $0.repository == repository && matches($0) }) { task in
                                SidebarRow(selected: model.selected == task.id, action: { model.selected = task.id }) {
                                    HStack(spacing: 8) {
                                        Text(task.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                                        Spacer(minLength: 0)
                                    }
                                }
                                .contextMenu { Button("删除主任务…", role: .destructive) { removal = .task(task) } }
                                ForEach(model.children(task)) { session in
                                    SidebarRow(selected: model.selected == session.id, action: { model.selected = session.id }) {
                                        HStack(spacing: 8) {
                                            AgentAvatar(agent: session.agent, presence: AgentPresence(session: session, recovery: model.details[session.id]?.recovery))
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(session.title).font(.system(size: 11, weight: .medium)).lineLimit(1)
                                                HStack(spacing: 6) {
                                                    Text(session.agent.rawValue)
                                                    Text(session.taskProgress == .done ? "已确认" : (model.delegationActivities[session.id]?.phase.title ?? session.taskProgress.rawValue))
                                                }.font(.system(size: 10, design: .monospaced)).foregroundStyle(RelayTheme.muted)
                                            }
                                            Spacer(minLength: 0)
                                        }.padding(.leading, 10)
                                    }
                                }
                            }
                        }
                        let standalone = model.sessions.filter {
                            $0.taskID == nil && (query.isEmpty || ($0.title + " " + $0.agent.rawValue + " " + URL(fileURLWithPath: $0.repository).lastPathComponent).localizedCaseInsensitiveContains(query))
                                && (!attentionOnly || needsAttention($0))
                        }
                        if !standalone.isEmpty {
                            Text("独立会话").font(.caption.weight(.medium)).foregroundStyle(RelayTheme.muted).padding(.horizontal, 12).padding(.top, 15)
                            ForEach(standalone) { session in
                                SidebarRow(selected: model.selected == session.id, action: { model.selected = session.id }) {
                                    HStack(spacing: 8) {
                                        AgentAvatar(agent: session.agent, presence: AgentPresence(session: session, recovery: model.details[session.id]?.recovery))
                                        Text(session.title).font(.system(size: 12)).lineLimit(1)
                                    }
                                }
                                .contextMenu { Button("删除独立会话…", role: .destructive) { removal = .standalone(session) } }
                            }
                        }
                        if (!query.isEmpty || attentionOnly) && standalone.isEmpty && !model.tasks.contains(where: matches) {
                            Text("没有匹配的任务或会话").font(.caption).foregroundStyle(.secondary)
                            Button("清除筛选") { query = ""; attentionOnly = false }.buttonStyle(.link)
                        }
                    }.padding(.horizontal, 12)
                }
                if !model.recentlyRemoved.isEmpty {
                    Menu("最近删除（\(model.recentlyRemoved.count)）") {
                        ForEach(model.recentlyRemoved) { batch in
                            Button("恢复「\(batch.title)」") {
                                model.restoreWorkspace(batch.id)
                                query = ""
                                attentionOnly = false
                            }
                        }
                    }.menuStyle(.borderlessButton).padding(.horizontal, 18).padding(.bottom, 8)
                }
            }.foregroundStyle(RelayTheme.ink).background(RelayTheme.sidebar).navigationSplitViewColumnWidth(min: 220, ideal: 244)
        } detail: {
            VStack(spacing: 0) {
                if let task = model.selectedTask { TaskWorkspaceView(model: model, task: task).id(task.id) }
                else if let session = model.current { SessionWorkspaceView(model: model, session: session).id(session.id) }
                else {
                    VStack(spacing: 16) {
                        Text(model.tasks.isEmpty && model.sessions.isEmpty ? "还没有任务或会话" : "选择任务或会话")
                            .font(.system(size: 23, weight: .semibold))
                        Button("新建主任务") { model.showingTask = true }.buttonStyle(RelayButtonStyle(prominent: true))
                    }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Style.canvas)
                }
                Divider()
                HStack(spacing: 8) {
                    if model.busy { ProgressView().controlSize(.small) }
                    if !model.notice.isEmpty { Text(model.notice).lineLimit(1).help(model.notice) }
                    Spacer()
                    Button { model.refresh() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.plain).help("刷新工作区")
                }.font(.system(size: 10)).foregroundStyle(.secondary).padding(.horizontal, 20).padding(.vertical, 8).background(RelayTheme.surface)
            }.background(Style.canvas)
        }
        .tint(RelayTheme.ink)
        .disabled(model.busy)
        .sheet(isPresented: $model.showingTask) { NewTaskView(model: model) }
        .sheet(isPresented: $model.showingNew) { NewSessionView(model: model) }
        .sheet(item: $model.launchInspection) { LaunchInspectionView(report: $0) }
        .sheet(item: $model.handoffPreviewSession) { HandoffExportView(model: model, source: $0) }
        .confirmationDialog("从 Relay 删除「\(removal?.title ?? "")」？",
                            isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
                            titleVisibility: .visible, presenting: removal) { entry in
            Button("移至最近删除", role: .destructive) { model.removeWorkspace(entry) }
            Button("取消", role: .cancel) {}
        } message: { entry in
            if case .project = entry {
                Text("此项目的 \(model.tasks.filter(entry.includes).count) 个主任务及其会话将一起移除。原仓库和工作文件保留，可在最近删除中恢复。")
            } else {
                Text("原仓库和工作文件保留，可在最近删除中恢复。")
            }
        }
        .alert("操作未完成", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("好") { model.error = nil }
        } message: { Text(model.error ?? "") }
        .onAppear { model.refresh() }
        .onDisappear { model.detachTerminals() }
        .onChange(of: model.selected) { _, _ in model.refresh() }
        .onReceive(timer) { _ in model.refresh() }
    }
}

struct TaskWorkspaceView: View {
    @ObservedObject var model: WorkbenchModel
    var task: CollaborationTask
    @State private var layout: TaskLayout
    @State private var editingBrief = false
    @State private var testCommand = ""
    private var children: [Session] { model.children(task) }

    init(model: WorkbenchModel, task: CollaborationTask, tab: Int? = nil) {
        self.model = model
        self.task = task
        var layout = model.layout(for: task)
        if let tab { layout.tab = tab }
        _layout = State(initialValue: layout)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(URL(fileURLWithPath: task.repository).lastPathComponent).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                    Text("/").foregroundStyle(.tertiary)
                    Text("主任务").font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer()
                    if task.accepted && model.acceptanceValidity[task.id] == true { Text("已验收").font(.caption).foregroundStyle(.secondary) }
                }
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(task.title).font(.system(size: 24, weight: .bold)).foregroundStyle(RelayTheme.ink).lineLimit(2)
                        Text("\(children.count) 个子任务  ·  \(Set(children.map(\.agent)).count) 种 Agent 协作").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 20)
                    Button { model.copyBrief(task) } label: { Text("复制共同说明") }.buttonStyle(RelayButtonStyle()).help("复制共同说明")
                    Button { model.newSession(task: task) } label: { Label("添加子任务", systemImage: "plus") }.buttonStyle(RelayButtonStyle(prominent: true))
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 18)
            .padding(.bottom, 6)
            .frame(maxWidth: layout.tab == 0 ? 960 : .infinity)
            .frame(maxWidth: .infinity)
            HStack {
                WorkspaceTabs(selection: $layout.tab)
                Spacer()
                if layout.tab == 1 && layout.zoomed != nil { Button("退出聚焦") { layout.zoomed = nil }.font(.caption) }
            }
            .padding(.horizontal, 28)
            .frame(maxWidth: layout.tab == 0 ? 960 : .infinity)
            .frame(maxWidth: .infinity)
            SectionRule()
            if layout.tab == 0 { overview }
            else if layout.tab == 1 { parallel }
            else { integration }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(Style.canvas)
        .onAppear { updatePanes() }
        .sheet(isPresented: $editingBrief) { TaskRequirementsEditor(model: model, task: task) }
        .onChange(of: children.map(\.id)) { previous, current in
            if previous.count < 2, current.count >= 2, layout.right == nil {
                layout.right = current.first { $0 != layout.left }
            }
            updatePanes()
        }
        .onChange(of: layout) { _, layout in model.remember(layout, for: task) }
    }
    private func updatePanes() {
        layout = model.reconcile(layout, for: task)
    }
    private var overview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                goalSection.padding(.bottom, 16)
                SectionRule()
                briefSection.padding(.vertical, 15)
                SectionRule()
                assignmentsSection.padding(.vertical, 15)
                SectionRule()
                TaskActivityView(sessions: model.sessions.filter { $0.taskID == task.id && $0.isIntegration != true })
                    .padding(.top, 15)
            }
            .foregroundStyle(RelayTheme.ink)
            .padding(.horizontal, 28)
            .padding(.vertical, 16)
            .frame(maxWidth: 960)
            .frame(maxWidth: .infinity)
        }
    }

    private var goalSection: some View {
        HStack(alignment: .top, spacing: 24) {
            VStack(alignment: .leading, spacing: 7) {
                Text("任务目标").font(.system(size: 13, weight: .semibold))
                Text(task.goal.isEmpty ? "添加子任务，开始推进这个目标。" : task.goal)
                    .font(.system(size: 14))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 14) {
                    Text("\(children.filter { $0.taskProgress == .review }.count) 待审查")
                    Text("\(children.filter { $0.taskProgress == .waiting }.count) 等待确认")
                }.font(.system(size: 11)).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
            let done = children.filter { $0.taskProgress == .done }.count
            VStack(alignment: .trailing, spacing: 5) {
                Text("\(done) / \(children.count)")
                    .font(.system(size: 19, weight: .medium, design: .monospaced))
                ProgressView(value: children.isEmpty ? 0 : Double(done) / Double(children.count))
                    .tint(RelayTheme.ink).frame(width: 96)
                Text("子任务完成").font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
    }

    private var briefSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("共同说明与验收").font(.system(size: 13, weight: .semibold))
                Spacer()
                Button("编辑任务要求") { editingBrief = true }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .underline()
            }
            HStack(alignment: .top, spacing: 20) {
                briefColumn("共同说明", empty: "还没有共同说明", text: task.sharedInstructions)
                Rectangle().fill(RelayTheme.line).frame(width: 1)
                briefColumn("验收要求", empty: "还没有验收要求", text: task.acceptance)
            }.fixedSize(horizontal: false, vertical: true)
        }
    }

    private func briefColumn(_ title: String, empty: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            Text(technicalText(text.isEmpty ? empty : text))
                .font(.system(size: 14))
                .foregroundStyle(text.isEmpty ? Color.secondary : RelayTheme.ink)
                .lineLimit(3).textSelection(.enabled)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var assignmentsSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("任务分工").font(.system(size: 13, weight: .semibold))
                Text("\(children.count)").font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                Spacer()
                Text("进度由你确认").font(.system(size: 11)).foregroundStyle(.secondary)
                    .help("终端退出后，子任务进度仍由你确认。")
            }
            if children.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("先拆分两项可以独立推进的工作").font(.system(size: 14))
                    Text("例如：Codex 负责页面，DeepSeek 负责接口。").font(.caption).foregroundStyle(.secondary)
                    Button("添加第一个子任务") { model.newSession(task: task) }
                        .buttonStyle(RelayButtonStyle(prominent: true))
                }.padding(.vertical, 5)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(children.enumerated()), id: \.element.id) { index, session in
                        if index > 0 { SectionRule().padding(.leading, 36) }
                        assignmentRow(session)
                    }
                }
            }
        }
    }

    private func assignmentRow(_ session: Session) -> some View {
        let details = model.details[session.id]
        let dependencies = (session.dependencyIDs ?? []).compactMap { id in children.first { $0.id == id }?.title }
        return HStack(spacing: 12) {
            AgentAvatar(agent: session.agent, presence: AgentPresence(session: session, recovery: details?.recovery))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(session.title).font(.system(size: 14, weight: .semibold))
                    Text(session.agent.rawValue).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                }
                Text(session.goal).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(2)
                if let scope = session.scope, !scope.isEmpty {
                    Text(scope).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).help(scope)
                }
                if !dependencies.isEmpty {
                    Text("前置：" + dependencies.joined(separator: "、")).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 3) {
                Text(session.taskProgress == .done ? "已确认" : session.taskProgress.rawValue)
                    .font(.system(size: 11, weight: .medium))
                Text(model.delegationActivities[session.id]?.phase.title ?? AgentPresence.label(details?.state))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary).lineLimit(1)
            }.frame(width: 116, alignment: .trailing)
            Button("打开") { model.selected = session.id }.buttonStyle(RelayButtonStyle())
            Menu {
                Button("复制分工") { model.copyBrief(task, session: session) }
                Button("交接给其他 Agent…") { model.beginHandoff(session) }
                Button("打开工作目录") { NSWorkspace.shared.open(URL(fileURLWithPath: session.worktree)) }
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).tint(RelayTheme.ink)
                .frame(width: 18).help("子任务操作").accessibilityLabel("子任务操作")
        }.padding(.vertical, 8)
    }

    private func technicalText(_ value: String) -> AttributedString {
        var text = AttributedString(value)
        for match in value.matches(of: #/\/[A-Za-z0-9_][A-Za-z0-9_\/{}.:?&=%+~-]*/#) {
            if let start = AttributedString.Index(match.range.lowerBound, within: text),
               let end = AttributedString.Index(match.range.upperBound, within: text) {
                text[start..<end].font = .system(size: 13, design: .monospaced)
            }
        }
        return text
    }
    private var parallel: some View {
        VStack(spacing: 14) {
            if children.isEmpty { Text("添加子任务后，可在这里同时查看两个 Agent。").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity) }
            else {
                HStack {
                    Picker("左侧", selection: $layout.left) { ForEach(children.filter { $0.id != layout.right }) { Text($0.agent.rawValue + " · " + $0.title).tag(Optional($0.id)) } }.frame(maxWidth: .infinity)
                    Picker("右侧", selection: $layout.right) { Text("未选择").tag(Optional<UUID>.none); ForEach(children.filter { $0.id != layout.left }) { Text($0.agent.rawValue + " · " + $0.title).tag(Optional($0.id)) } }.frame(maxWidth: .infinity)
                }.padding(.horizontal, 5)
                HSplitView {
                    if let session = children.first(where: { $0.id == layout.left }), layout.zoomed == nil || layout.zoomed == session.id { TerminalPane(model: model, session: session, onZoom: { layout.zoomed = layout.zoomed == session.id ? nil : session.id }).frame(minWidth: 300).padding(.trailing, 4) }
                    if let session = children.first(where: { $0.id == layout.right }), layout.zoomed == nil || layout.zoomed == session.id { TerminalPane(model: model, session: session, onZoom: { layout.zoomed = layout.zoomed == session.id ? nil : session.id }).frame(minWidth: 300).padding(.leading, 4) }
                }
            }
        }.padding(12)
    }
    private var integration: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("整合预览").font(.headline)
                        Spacer()
                        Button(task.integration == nil ? "创建整合预览" : "重新创建预览") { model.prepareIntegration(task) }
                            .buttonStyle(RelayButtonStyle(prominent: task.integration == nil)).disabled(children.isEmpty)
                    }
                    Text("整合前，将子任务设为「待审查」或「已完成」，并停止相关会话。")
                        .font(.callout).foregroundStyle(.secondary)
                    if let snapshot = task.integration {
                        Label(snapshot.allApplied ? "子任务快照已汇入整合分支" : "未完整应用，需要检查冲突", systemImage: snapshot.allApplied ? "checkmark.circle" : "exclamationmark.circle").foregroundStyle(snapshot.allApplied ? AgentPresence.complete.color : .secondary)
                        if !snapshot.conflicts.isEmpty { Text("冲突文件：\n" + snapshot.conflicts.joined(separator: "\n")).font(.caption.monospaced()).textSelection(.enabled) }
                        Button("查看整合报告") { NSWorkspace.shared.open(URL(fileURLWithPath: snapshot.reportPath)) }
                            .buttonStyle(RelayButtonStyle()).controlSize(.small)
                        if !snapshot.allApplied {
                            Text("修正来源子任务后，重新创建整合预览。").font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
                if let integration = model.integration(task) {
                    SectionRule()
                    VStack(alignment: .leading, spacing: 12) {
                        HStack { Text("测试与验收").font(.headline); Spacer(); Text(model.checkStates[task.id] ?? "尚未运行测试").font(.caption).foregroundStyle(.secondary) }
                        TextField("测试命令，例如 npm test 或 swift test", text: $testCommand).textFieldStyle(.roundedBorder).font(.system(.body, design: .monospaced))
                        HStack {
                            Button("运行测试") { model.runValidation(task, command: testCommand) }.buttonStyle(RelayButtonStyle(prominent: true)).disabled(testCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || task.integration?.allApplied != true)
                            Button("验收此快照") { model.accept(task) }.buttonStyle(RelayButtonStyle()).disabled(model.checkStates[task.id] != "测试通过 · 退出码 0")
                            Spacer()
                            Button("打开整合目录") { NSWorkspace.shared.open(URL(fileURLWithPath: integration.worktree)) }.buttonStyle(RelayButtonStyle())
                        }
                        Text("改动后需重新整合或测试。验收只确认快照，分支需另行合并。").font(.callout).foregroundStyle(.secondary)
                    }
                    if let check = model.checkSession(task) { TerminalPane(model: model, session: check, allowStart: false).frame(height: 330) }
                    DisclosureGroup("查看与修正整合工作区") { TerminalPane(model: model, session: integration).frame(height: 300).padding(.top, 10) }
                    Text(integration.worktree).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }.padding(26)
        }.onAppear { testCommand = task.validation?.command ?? "" }
    }
}

struct TerminalSurface: NSViewRepresentable {
    let terminal: LocalProcessTerminalView

    final class Coordinator {
        var scheme: ColorScheme?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ container: NSView, context: Context) {
        let needsMount = container.subviews.first !== terminal
        let scheme = context.environment.colorScheme
        if needsMount || context.coordinator.scheme != scheme {
            let colors = RelayTheme.terminalColors(for: scheme)
            terminal.nativeBackgroundColor = colors.background
            terminal.nativeForegroundColor = colors.foreground
            terminal.caretColor = colors.foreground
            context.coordinator.scheme = scheme
        }

        guard needsMount else { return }
        container.subviews.forEach { $0.removeFromSuperview() }
        terminal.removeFromSuperview()
        terminal.frame = container.bounds
        terminal.autoresizingMask = [.width, .height]
        container.addSubview(terminal)
    }
}

struct TerminalPane: View {
    @ObservedObject var model: WorkbenchModel
    var session: Session
    var allowStart = true
    var onZoom: (() -> Void)? = nil
    @State private var confirmStop = false
    @State private var showingDelegations = false
    private var canControl: Bool { allowStart && !session.isArchived }
    private var delegation: DelegationActivity? { model.delegationActivities[session.id] }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                AgentAvatar(agent: session.agent, presence: AgentPresence(session: session, recovery: model.details[session.id]?.recovery))
                VStack(alignment: .leading, spacing: 3) {
                    Text(session.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Text(session.agent.rawValue + " · " + (session.isArchived ? "已交接归档" : (delegation?.phase.title ?? AgentPresence.label(model.details[session.id]?.state))))
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                if let onZoom { Button(action: onZoom) { Image(systemName: "arrow.up.left.and.arrow.down.right") }.buttonStyle(RelayButtonStyle()).help("聚焦此面板").controlSize(.small) }
                if session.taskID != nil && session.isIntegration != true && canControl {
                    Menu {
                        ForEach(TaskProgress.allCases) { progress in Button(progress.rawValue) { model.progress(session, to: progress) } }
                        SectionRule()
                        if let task = model.tasks.first(where: { $0.id == session.taskID }) { Button("复制分工") { model.copyBrief(task, session: session) } }
                        if session.agent == .deepseek { Button("查看派工记录") { showingDelegations = true } }
                        Button("打开工作目录") { NSWorkspace.shared.open(URL(fileURLWithPath: session.worktree)) }
                    } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 18).accessibilityLabel("会话操作")
                }
                if canControl { Button("连接") { model.start(session) }.buttonStyle(RelayButtonStyle()).controlSize(.small).disabled(model.details[session.id]?.recovery?.kind == .unknown) }
                if canControl { Button { model.inspectLaunch(session) } label: { Image(systemName: "checklist") }.buttonStyle(RelayButtonStyle()).help("检查启动环境").controlSize(.small) }
                if !session.isArchived { Button { confirmStop = true } label: { Image(systemName: "stop") }.buttonStyle(RelayButtonStyle()).help("停止此会话").controlSize(.small) }
            }.padding(.horizontal, 14).padding(.vertical, 11).background(RelayTheme.surface).contentShape(Rectangle()).onTapGesture { model.focusedTerminalID = session.id }
            SectionRule()
            if let delegation {
                HStack {
                    Text(delegation.title).font(.callout).lineLimit(1)
                    Spacer()
                    Button("派工记录") { showingDelegations = true }
                        .buttonStyle(RelayButtonStyle()).controlSize(.small)
                }.padding(.horizontal, 12).padding(.vertical, 6)
                SectionRule()
            } else if let recovery = model.details[session.id]?.recovery, recovery.needsAttention || recovery.canRestart || recovery.kind == .stopped {
                SessionRecoveryBar(model: model, session: session, recovery: recovery, allowRestart: canControl)
                SectionRule()
            }
            if let terminal = model.terminal(for: session) {
                TerminalSurface(terminal: terminal).padding(8).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 14) {
                    Text(session.isArchived ? "来源已归档" : (allowStart ? "与 " + session.agent.rawValue + " 继续工作" : "测试会话已停止")).font(.system(size: 16, weight: .semibold))
                    Text(session.isArchived ? "代码与笔记保留，请打开接手会话继续。" : session.goal).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.center).frame(maxWidth: 320)
                    if canControl {
                        Button { model.start(session) } label: { Label("启动 " + session.agent.rawValue, systemImage: "play.fill") }.buttonStyle(RelayButtonStyle(prominent: true)).disabled(model.details[session.id]?.recovery?.kind == .unknown)
                        if session.agent == .codex {
                            Button("恢复 Codex 历史") { model.start(session, resume: true) }
                                .buttonStyle(RelayButtonStyle()).controlSize(.small).disabled(model.details[session.id]?.recovery?.kind == .unknown)
                            if session.taskID != nil {
                                Menu("指挥模式") {
                                    Button("按主任务目标启动并派工") { model.startDirected(session) }
                                    Button("启动 Codex，可派工给 DeepSeek") { model.start(session, delegateToDSH: true) }
                                    Button("恢复历史，可派工给 DeepSeek") { model.start(session, resume: true, delegateToDSH: true) }
                                }.help("允许这个 Codex 会话调用 Relay，运行同一主任务的 DeepSeek 子任务。")
                            }
                        }
                        if let task = model.tasks.first(where: { $0.id == session.taskID }) { Button("复制我的分工") { model.copyBrief(task, session: session) }.buttonStyle(.plain).font(.caption) }
                    }
                    if session.agent == .deepseek && !session.isArchived && delegation == nil {
                        Text("启动后，在浏览器打开日志中的网址，再选择此任务的工作区。")
                            .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 300)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(20)
            }
        }.background(RelayTheme.terminal, in: RoundedRectangle(cornerRadius: 8)).clipShape(RoundedRectangle(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).stroke(model.focusedTerminalID == session.id ? RelayTheme.focusLine : RelayTheme.line, lineWidth: model.focusedTerminalID == session.id ? 1.2 : 1))
        .sheet(isPresented: $showingDelegations) {
            DelegationHistoryView(model: model, session: session)
        }
        .confirmationDialog("停止此会话？正在执行的工作会被终止，代码保留。", isPresented: $confirmStop) {
            Button("停止会话", role: .destructive) { model.stop(session) }
        }
    }
}

struct SessionWorkspaceView: View {
    @ObservedObject var model: WorkbenchModel
    var session: Session
    @State private var notes = ""
    @State private var showingArtifacts = false
    private var collaborationTask: CollaborationTask? { model.tasks.first { $0.id == session.taskID } }
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        if let task = model.currentTask { Button { model.selected = task.id } label: { Label(task.title, systemImage: "chevron.left") }.buttonStyle(.plain) }
                        else { Label(URL(fileURLWithPath: session.repository).lastPathComponent, systemImage: "folder") }
                        Text("/"); Text(session.agent.rawValue)
                    }.font(.system(size: 11)).foregroundStyle(.secondary)
                    Text(session.title).font(.system(size: 23, weight: .semibold)).lineLimit(2)
                }
                Spacer()
                if session.taskID != nil && !session.isArchived {
                    Picker("进度", selection: Binding(get: { session.taskProgress }, set: { model.progress(session, to: $0) })) { ForEach(TaskProgress.allCases) { Text($0.rawValue).tag($0) } }.frame(width: 150)
                }
                if collaborationTask != nil && session.isIntegration != true {
                    Button("产物收件箱") { showingArtifacts = true }.buttonStyle(RelayButtonStyle())
                }
                if let from = session.handoffFromID { Button { model.selected = from } label: { Label("交接来源", systemImage: "clock.arrow.circlepath") }.buttonStyle(RelayButtonStyle()) }
            }
            if let target = session.supersededBy {
                HStack {
                    Label("此会话已交接归档，原代码和笔记保留。", systemImage: "archivebox").font(.callout).foregroundStyle(.secondary)
                    Spacer(); Button("打开接手会话") { model.selected = target }.buttonStyle(RelayButtonStyle())
                }.padding(14).background(RelayTheme.surface, in: RoundedRectangle(cornerRadius: 9))
            }
            HSplitView {
                TerminalPane(model: model, session: session).frame(minWidth: 390)
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        VStack(alignment: .leading, spacing: 10) {
                            Label("本次任务", systemImage: "scope").font(.system(size: 12, weight: .semibold))
                            if !session.goal.isEmpty { Text(session.goal).font(.system(size: 12)).foregroundStyle(.secondary).textSelection(.enabled) }
                            if let scope = session.scope, !scope.isEmpty {
                                Text("负责范围").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary).padding(.top, 5)
                                Text(scope).font(.system(size: 11)).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                            if let task = model.currentTask, !session.isArchived { Button { model.copyBrief(task, session: session) } label: { Label("复制我的分工", systemImage: "doc.on.doc") }.buttonStyle(RelayButtonStyle()) }
                        }
                        Divider()
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Label("进度笔记", systemImage: "square.and.pencil").font(.system(size: 12, weight: .semibold))
                                Spacer()
                                if !session.isArchived { Text(notes == session.notes ? "已保存" : "未保存").font(.system(size: 10)).foregroundStyle(.secondary) }
                            }
                            if session.isArchived {
                                Text(session.notes.isEmpty ? "没有进度笔记" : session.notes).font(.system(size: 12)).foregroundStyle(.secondary).textSelection(.enabled)
                            } else {
                                TextEditor(text: $notes).font(.system(size: 12)).relayEditor(height: 139)
                                    .overlay(alignment: .topLeading) { if notes.isEmpty { Text("记录已完成、待办与阻塞…").font(.system(size: 11)).foregroundStyle(.tertiary).padding(13).allowsHitTesting(false) } }
                                    .accessibilityLabel("进度笔记")
                                Button("保存笔记") { model.saveNotes(session, notes: notes) }.buttonStyle(RelayButtonStyle()).disabled(notes == session.notes)
                            }
                            if !session.isArchived && session.isIntegration != true {
                                HStack {
                                    Button("导出交接包") { if model.saveNotes(session, notes: notes) { model.handoffPreviewSession = model.current ?? session } }.buttonStyle(RelayButtonStyle())
                                    Button("交接…") { if model.saveNotes(session, notes: notes) { model.beginHandoff(session) } }.buttonStyle(RelayButtonStyle())
                                }
                            }
                        }
                        Divider()
                        VStack(alignment: .leading, spacing: 10) {
                            Label("工作区变化", systemImage: "arrow.triangle.branch").font(.system(size: 12, weight: .semibold))
                            let summary = (model.details[session.id]?.git ?? "") + "\n" + (model.details[session.id]?.diff ?? "")
                            Text(summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "正在检查工作区…" : summary).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                            Button { NSWorkspace.shared.open(URL(fileURLWithPath: session.worktree)) } label: { Label("在访达中打开", systemImage: "folder") }.buttonStyle(RelayButtonStyle())
                            DisclosureGroup("目录路径") { Text(session.worktree).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled).padding(.top, 6) }.font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                    }.padding(18)
                }.frame(minWidth: 270, idealWidth: 300, maxWidth: 340).background(RelayTheme.surface, in: RoundedRectangle(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).stroke(Style.line))
            }
        }.padding(24).background(Style.canvas).onAppear { notes = session.notes }.onChange(of: session.id) { _, _ in notes = session.notes }
        .sheet(isPresented: $showingArtifacts) {
            if let task = collaborationTask {
                ArtifactInboxView(service: model.service, task: task, session: session,
                                  participants: model.sessions.filter { $0.taskID == task.id })
            }
        }
    }
}
