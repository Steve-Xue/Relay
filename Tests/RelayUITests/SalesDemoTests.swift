import AppKit
import RelayCore
import XCTest
@testable import RelayWorkbench

extension WorkbenchUITests {
    func testSalesDemoFromParallelWorkToAcceptance() async throws {
        guard let tmux = ProcessInfo.processInfo.environment["RELAY_TMUX"],
              Runner.find("node") != nil else { throw XCTSkip("Sales demo requires tmux and Node.js") }
        _ = NSApplication.shared
        let demoRoot = ProcessInfo.processInfo.environment["RELAY_SALES_DEMO_ROOT"].map { URL(fileURLWithPath: $0) }
        let showParallel = demoRoot != nil && ProcessInfo.processInfo.environment["RELAY_SALES_DEMO_STAGE"] == "parallel"
        let root = demoRoot ?? FileManager.default.temporaryDirectory.appendingPathComponent("relay-sales-" + UUID().uuidString)
        guard !FileManager.default.fileExists(atPath: root.path) else {
            throw WorkbenchError("The sales demo needs a new directory: " + root.path)
        }
        let repository = root.appendingPathComponent("Sales Demo")
        let state = root.appendingPathComponent("state")
        let socket = "relay-sales-" + UUID().uuidString
        let backend = TerminalBackend(executable: tmux, socket: socket)
        var keepDemo = false
        defer {
            if !keepDemo {
                _ = try? backend.invoke(["kill-server"])
                try? FileManager.default.removeItem(at: root)
            }
        }
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)

        func git(_ args: [String]) throws -> String {
            try Runner.run("/usr/bin/git", args, cwd: repository.path).text
        }
        let starter = "printf 'summary not implemented\\n'\n"
        let expected = "apple=6\npear=3\n"
        try "item,qty\napple,2\npear,3\napple,4\npear,invalid\n"
            .write(to: repository.appendingPathComponent("raw.csv"), atomically: true, encoding: .utf8)
        try starter.write(to: repository.appendingPathComponent("summary.sh"), atomically: true, encoding: .utf8)
        try """
        set -eu
        output=$(/bin/sh summary.sh clean.csv)
        expected=$(printf 'apple=6\\npear=3\\n')
        test "$output" = "$expected"
        printf '%s\\n' "$output"
        """.write(to: repository.appendingPathComponent("test-summary.sh"), atomically: true, encoding: .utf8)
        _ = try git(["init", "-b", "main"])
        _ = try git(["add", "."])
        _ = try git(["-c", "user.name=Relay", "-c", "user.email=relay@example.invalid",
                     "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null",
                     "commit", "-m", "Sales demo baseline"])
        let base = try git(["rev-parse", "HEAD"])

        func waitUntil(_ description: String, _ predicate: () throws -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(12)
            while try !predicate() {
                guard ContinuousClock.now < deadline else { throw WorkbenchError("Timed out: " + description) }
                try await Task.sleep(for: .milliseconds(40))
            }
        }
        func finish(_ model: WorkbenchModel, _ action: String) async throws {
            try await waitUntil(action) { !model.busy }
            if let error = model.creationError ?? model.error { throw WorkbenchError(action + ": " + error) }
        }

        let model = WorkbenchModel(root: state, backendExecutable: tmux, backendSocket: socket)
        model.createTask(repository: repository.path, title: "销售 CSV 小样",
                         goal: "过滤无效销量，并按商品汇总。",
                         instructions: "数据格式为 item,qty。清洗任务负责 clean.csv，汇总任务负责 summary.sh。",
                         acceptance: "无效行已剔除，apple=6，pear=3。")
        try await finish(model, "Create main task")
        let task = try XCTUnwrap(model.tasks.first)
        model.newSession(task: task)
        model.create(repository: repository.path, title: "清洗销售数据", agent: .deepseek,
                     goal: "过滤非法销量", scope: "clean.csv", dependencies: [], executable: "/bin/sh", arguments: ["-ec", """
        awk -F, 'NR == 1 || $2 ~ /^[0-9]+$/' raw.csv > clean.csv
        /usr/bin/git add -- clean.csv
        printf '\\n[1] DeepSeek · 清洗数据（演示脚本）\\n'
        printf '读取 raw.csv，剔除 1 行无效销量。\\n'
        printf '清洗结果 clean.csv：\\n\\n'
        cat clean.csv
        printf '\\n由 Relay 收件箱发布这个文件的副本。\\n\\n'
        echo CLEAN_READY
        exec /bin/cat
        """])
        try await finish(model, "Create DeepSeek fixture")
        model.newSession(task: task)
        model.create(repository: repository.path, title: "实现销售汇总", agent: .codex,
                     goal: "读取清洗数据，按商品求和", scope: "summary.sh", dependencies: [], executable: "/bin/sh", arguments: ["-ec", """
        cat > summary.sh <<'SCRIPT'
        set -eu
        awk -F, 'NR > 1 { totals[$1] += $2 } END { for (item in totals) print item "=" totals[item] }' "$1" | sort
        SCRIPT
        printf '\\n[2] Codex · 生成汇总（演示脚本）\\n'
        printf '在独立工作区写好 summary.sh。\\n'
        printf '等待 Relay 收件箱给出已签收的文件路径。\\n\\n'
        stty -echo
        echo SUMMARY_READY
        IFS= read -r artifact
        stty echo
        printf '\\n[3] 已收到 clean.csv v1，读取签收副本：\\n\\n'
        /bin/sh summary.sh "$artifact"
        printf '\\n两项工作的结果已对上。\\n'
        exec /bin/cat
        """])
        try await finish(model, "Create Codex fixture")
        let cleaner = try XCTUnwrap(model.children(task).first { $0.agent == .deepseek })
        let summary = try XCTUnwrap(model.children(task).first { $0.agent == .codex })
        XCTAssertNotEqual(cleaner.worktree, summary.worktree)
        XCTAssertNotEqual(cleaner.branch, summary.branch)
        XCTAssertEqual(cleaner.baseCommit, summary.baseCommit)

        for session in [cleaner, summary] {
            model.start(session)
            try await finish(model, "Start " + session.title)
        }
        try await waitUntil("Both terminals ready") {
            try backend.capture(cleaner).contains("CLEAN_READY") && backend.capture(summary).contains("SUMMARY_READY")
        }
        let reopened = WorkbenchModel(root: state, backendExecutable: tmux, backendSocket: socket)
        let panePID = try backend.invoke(["display-message", "-p", "-t", summary.terminalName, "#{pane_pid}"]).text
        reopened.start(try XCTUnwrap(reopened.sessions.first { $0.id == summary.id }))
        try await finish(reopened, "Reconnect after reopening")
        XCTAssertEqual(try backend.invoke(["display-message", "-p", "-t", summary.terminalName, "#{pane_pid}"]).text, panePID)
        XCTAssertEqual(try backend.inspectedState(cleaner), .running)
        XCTAssertEqual(try backend.inspectedState(summary), .running)
        XCTAssertEqual(try String(contentsOfFile: cleaner.worktree + "/summary.sh", encoding: .utf8), starter)
        XCTAssertFalse(FileManager.default.fileExists(atPath: summary.worktree + "/clean.csv"))
        let delivery = try model.service.publishArtifact(task: task, sender: cleaner, recipient: summary,
            title: "清洗结果 v1", summary: "保留 3 行有效销量，剔除 1 行。", files: [URL(fileURLWithPath: cleaner.worktree + "/clean.csv")])
        let received = try XCTUnwrap(model.service.artifactInbox(for: summary).first)
        XCTAssertEqual(received.id, delivery.id)
        XCTAssertNotNil(try model.service.verifyArtifact(received.manifest, as: summary).receipt)
        let artifactPath = delivery.directory.appendingPathComponent("files/clean.csv").path
        try backend.invoke(["send-keys", "-t", summary.terminalName, "-l", artifactPath])
        try backend.invoke(["send-keys", "-t", summary.terminalName, "Enter"])
        try await waitUntil("Codex terminal summarized the signed CSV") {
            try backend.capture(summary).replacingOccurrences(of: "\r", with: "").contains(expected)
        }
        try render(TaskWorkspaceView(model: reopened, task: task, tab: 1), name: "sales-parallel")
        reopened.detachTerminals()
        if showParallel {
            model.selected = task.id
            model.remember(TaskLayout(tab: 1, left: cleaner.id, right: summary.id), for: task)
            keepDemo = true
            return
        }

        XCTAssertTrue(model.saveNotes(summary, notes: "汇总脚本已实现，已读取产物 \(delivery.id)。待跑整合测试。\n数据副本：\(artifactPath)"))
        for session in [cleaner, summary] {
            model.stop(session)
            try await finish(model, "Stop " + session.title)
            XCTAssertEqual(try backend.inspectedState(session), .absent)
            model.progress(session, to: .review)
        }
        model.beginHandoff(summary)
        let reviewed = try model.service.handoffPreview(summary)
        model.create(repository: repository.path, title: summary.title, agent: .deepseek, goal: summary.goal,
                     scope: summary.scope ?? "", dependencies: [], executable: "/bin/sh", arguments: [],
                     handoffFingerprint: reviewed.fingerprint)
        try await finish(model, "Transfer Codex subtask")
        let successor = try XCTUnwrap(model.current)
        XCTAssertEqual(successor.handoffFromID, summary.id)
        XCTAssertEqual(successor.agent, .deepseek)
        XCTAssertTrue(successor.notes.contains(delivery.id.uuidString))
        XCTAssertTrue(try XCTUnwrap(model.sessions.first { $0.id == summary.id }).isArchived)
        XCTAssertEqual(try backend.inspectedState(successor), .absent)
        XCTAssertEqual(try Runner.run("/bin/sh", ["summary.sh", artifactPath], cwd: successor.worktree).text, expected)

        model.prepareIntegration(try XCTUnwrap(model.tasks.first))
        try await finish(model, "Integrate active subtasks")
        let integrated = try XCTUnwrap(model.tasks.first)
        XCTAssertEqual(integrated.integration?.allApplied, true)
        model.runValidation(integrated, command: "/bin/sh test-summary.sh")
        try await finish(model, "Launch integration tests")
        let validated = try XCTUnwrap(model.tasks.first)
        let run = try XCTUnwrap(validated.validation)
        let check = try XCTUnwrap(model.checkSession(validated))
        try await waitUntil("Validation exit code persisted") {
            try model.service.validationExitCode(run) != nil && backend.inspectedState(check) == .exited
        }
        XCTAssertEqual(model.service.validationExitCode(run), 0)
        XCTAssertTrue(try backend.capture(check).contains("apple=6"))
        XCTAssertTrue(try backend.capture(check).contains("pear=3"))
        model.accept(validated)
        try await finish(model, "Accept snapshot")
        let accepted = try XCTUnwrap(model.tasks.first)
        XCTAssertTrue(accepted.accepted)
        XCTAssertTrue(try XCTUnwrap(model.service.store.loadState().tasks.first).accepted)
        XCTAssertEqual(try git(["rev-parse", "HEAD"]), base)
        XCTAssertEqual(try git(["status", "--porcelain"]), "")
        try render(TaskWorkspaceView(model: model, task: accepted, tab: 2), name: "sales-accepted")
        model.detachTerminals()
        if demoRoot != nil {
            model.selected = accepted.id
            model.remember(TaskLayout(tab: 2, left: cleaner.id, right: successor.id), for: accepted)
            keepDemo = true
        }
    }
}
