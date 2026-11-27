import XCTest
import RelayCore
@testable import RelayWorkbench

extension WorkbenchUITests {
    func testMissingWorkerIdentifiesTheToolBeforeCreatingWorkspaces() throws {
        let (root, _, existing) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = WorkbenchModel(root: root.appendingPathComponent("missing-worker"),
                                   backendExecutable: "/bin/sh",
                                   launchPath: { $0 == "codex" ? "/bin/sh" : "" },
                                   helperOverride: URL(fileURLWithPath: "/bin/sh"))
        model.createTask(repository: existing.repository, title: "Demo", goal: "Summarize",
                         instructions: "", acceptance: "", autoStart: true)
        let error = try XCTUnwrap(model.creationError)
        XCTAssertTrue(error.contains("DeepSeek Harness"))
        XCTAssertFalse(error.contains("Codex"))
        XCTAssertTrue(model.tasks.isEmpty)
        XCTAssertTrue(model.sessions.isEmpty)
    }

    func testDirectedCreationStartsCodexWithSavedTaskAndConfiguresDeepSeek() async throws {
        guard let tmux = ProcessInfo.processInfo.environment["RELAY_TMUX"], Runner.find("node") != nil else {
            throw XCTSkip("Set RELAY_TMUX and install Node")
        }
        let (root, _, existing) = try fixture()
        let socket = "relay-ui-directed-" + UUID().uuidString
        let backend = TerminalBackend(executable: tmux, socket: socket)
        defer {
            _ = try? backend.invoke(["kill-server"])
            try? FileManager.default.removeItem(at: root)
        }
        let agent = root.appendingPathComponent("fixture-agent")
        try """
        #!/bin/sh
        set -eu
        test -f ../../workbench.json
        if [ "$1" = web ]; then
          test "$DEEPSEEK_API_KEY" = relay-fixture-key
          printf 'KEY_READY\\n'
        else
          test "${DEEPSEEK_API_KEY:-}" != relay-fixture-key
          printf '%s\\n' "$@"
        fi
        """.write(to: agent, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: agent.path)
        let model = WorkbenchModel(root: root.appendingPathComponent("directed"), backendExecutable: tmux,
                                   backendSocket: socket, launchPath: { _ in agent.path }, helperOverride: agent)
        model.showingTask = true
        model.createTask(repository: existing.repository, title: "Directed project", goal: "Goal from form",
                         instructions: "Output from DSH", acceptance: "Validate each file",
                         autoStart: true, deepSeekKey: "relay-fixture-key")
        let deadline = ContinuousClock.now + .seconds(15)
        while !model.sessions.contains(where: { $0.agent == .codex && $0.lastLaunchAt != nil }),
              model.creationError == nil, model.error == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertNil(model.creationError)
        XCTAssertNil(model.error)
        let task = try XCTUnwrap(model.tasks.first)
        let commander = try XCTUnwrap(model.sessions.first(where: { $0.agent == .codex }))
        let worker = try XCTUnwrap(model.sessions.first(where: { $0.agent == .deepseek }))
        XCTAssertNotNil(commander.lastLaunchAt)
        XCTAssertEqual(model.layout(for: task), TaskLayout(tab: 1, left: commander.id, right: worker.id))
        XCTAssertEqual(try model.service.store.loadState().sessions.map(\.id), [commander.id, worker.id])
        let storedState = try Data(contentsOf: model.service.store.root.appendingPathComponent("workbench.json"))
        XCTAssertFalse(String(decoding: storedState, as: UTF8.self).contains("relay-fixture-key"))
        while try backend.inspectedState(commander) == .running, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertEqual(try backend.observation(commander).exitCode, 0)
        let commands = try backend.capture(commander)
        for value in ["mcp_servers.relay.command", "Goal from form", "Output from DSH", "Validate each file"] {
            XCTAssertTrue(commands.contains(value), "Missing Codex startup argument: \(value)")
        }
        try backend.start(worker)
        while try backend.inspectedState(worker) == .running, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertEqual(try backend.observation(worker).exitCode, 0)
        XCTAssertTrue(try backend.capture(worker).contains("KEY_READY"))
    }
}
