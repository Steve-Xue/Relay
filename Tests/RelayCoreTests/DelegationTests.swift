import XCTest
@testable import RelayCore

extension CollaborationTests {
    func testDelegationKeepsDeepSeekConversationAndScopesTerminalTools() throws {
        guard let tmux = ProcessInfo.processInfo.environment["RELAY_TMUX"],
              let helper = ProcessInfo.processInfo.environment["RELAY_DELEGATION"], Runner.find("node") != nil else {
            throw XCTSkip("Set RELAY_TMUX and RELAY_DELEGATION, and install Node")
        }
        let backend = TerminalBackend(executable: tmux, socket: "relay-delegation-context-" + UUID().uuidString)
        defer { _ = try? backend.invoke(["kill-server"]) }
        let task = try task()
        var commander = try child(task, "Codex")
        commander.agent = .codex
        commander.executable = "/bin/sh"
        commander.arguments = ["-c", "echo COMMANDER_READY; exec /bin/cat"]
        var worker = try child(task, "DeepSeek", existing: [commander])
        worker.agent = .deepseek
        let otherTask = try self.task()
        let outside = try child(otherTask, "Outside project task")
        let dsh = directory.appendingPathComponent("dsh")
        let providerID = "session-0844d1d2-948a-4463-99a5-c52d1f16a25a"
        try """
        #!/bin/sh
        set -eu
        test "$1" = --profile && test "$2" = headless && test "$3" = --patch
        test "$5" = --json
        if test -f turn.txt; then
          test "$6" = --session-id && test "$7" = \(providerID)
          echo revised > turn.txt
        else
          test "$6" = --
          echo original > turn.txt
          sleep 1
        fi
        printf '%s\\n' '{"type":"session","sessionId":"\(providerID)"}'
        printf '%s\\n' '{"type":"text","text":"Delivery ready"}'
        """.write(to: dsh, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dsh.path)
        worker.executable = dsh.path
        try service.store.saveState(WorkbenchState(sessions: [commander, worker, outside], tasks: [task, otherTask]))
        try backend.start(commander)

        func dispatch(_ prompt: String) throws -> DelegationJob {
            try service.delegate(commanderID: commander.id, workerID: worker.id, title: "Prepare data",
                                 instruction: prompt, files: ["turn.txt"], backend: backend, helper: helper)
        }
        func collect(_ job: DelegationJob) throws -> ArtifactDelivery {
            let deadline = ContinuousClock.now + .seconds(8)
            repeat {
                if case .delivered(let delivery) = try service.collectDelegation(job.id, commanderID: commander.id, backend: backend) {
                    return delivery
                }
                Thread.sleep(forTimeInterval: 0.04)
            } while ContinuousClock.now < deadline
            throw WorkbenchError("DSH fixture did not exit")
        }
        let first = try dispatch("Start")
        XCTAssertEqual(try service.teamTerminals(member: worker.id, jobID: first.id, backend: backend).map(\.id), [commander.id, worker.id])
        XCTAssertTrue(try service.readTeamTerminal(commander.id, member: worker.id, jobID: first.id, backend: backend).contains("COMMANDER_READY"))
        XCTAssertThrowsError(try service.readTeamTerminal(outside.id, member: worker.id, jobID: first.id, backend: backend))
        XCTAssertThrowsError(try service.writeTeamTerminal(commander.id, member: worker.id, jobID: first.id,
                                                          input: "hi", key: nil, backend: backend))
        let original = try collect(first)
        XCTAssertThrowsError(try service.teamTerminals(member: worker.id, jobID: first.id, backend: backend))
        let second = try dispatch("Correct the file")
        let revised = try collect(second)
        XCTAssertNotEqual(original.id, revised.id)
        for (delivery, expected) in [(original, "original\n"), (revised, "revised\n")] {
            let text = try String(contentsOf: delivery.directory.appendingPathComponent("files/turn.txt"), encoding: .utf8)
            XCTAssertEqual(text, expected)
            XCTAssertNotNil(delivery.receipt)
        }
        let output = try service.readTeamTerminal(worker.id, member: commander.id, jobID: nil, backend: backend)
        XCTAssertTrue(output.contains("续接 DeepSeek Harness 对话"))
    }

    func testDelegationDeliversOnceAfterVerifiedWorkerExit() throws {
        guard let tmux = ProcessInfo.processInfo.environment["RELAY_TMUX"], Runner.find("node") != nil else {
            throw XCTSkip("Set RELAY_TMUX and install Node for the DSH fixture")
        }
        let backend = TerminalBackend(executable: tmux, socket: "relay-delegation-" + UUID().uuidString)
        defer { _ = try? backend.invoke(["kill-server"]) }
        let task = try task()
        var commander = try child(task, "Codex")
        commander.agent = .codex
        var worker = try child(task, "DSH")
        worker.agent = .deepseek
        let script = directory.appendingPathComponent("fake-dsh")
        try """
        #!/bin/sh
        set -eu
        test "$1" = --profile && test "$2" = headless && test "$3" = --
        printf '%s' "$4" > seen-prompt.txt
        case "$4" in
          *intentional-failure*)
            printf '%s\\n' 'bad' > output.json
            echo 'fixture worker error' >&2
            # Allow tmux to render stderr before the fixture exits.
            sleep 0.25
            exit 7
            ;;
        esac
        printf '%s\\n' '{"result":42}' > output.json
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        worker.executable = script.path
        var other = try child(task, "Other Codex")
        other.agent = .codex
        try service.store.saveState(WorkbenchState(sessions: [commander, worker, other], tasks: [task]))
        XCTAssertEqual(try service.delegationTeam(commanderID: commander.id).workers.map(\.id), [worker.id])

        func delegate(_ instruction: String, files: [String] = ["output.json"]) throws -> DelegationJob {
            try service.delegate(commanderID: commander.id, workerID: worker.id, title: "Prepare data",
                                 instruction: instruction, files: files, backend: backend)
        }
        func collect(_ job: DelegationJob) throws -> ArtifactDelivery {
            let deadline = ContinuousClock.now + .seconds(8)
            repeat {
                if case .delivered(let delivery) = try service.collectDelegation(job.id, commanderID: commander.id, backend: backend) {
                    return delivery
                }
                Thread.sleep(forTimeInterval: 0.04)
            } while ContinuousClock.now < deadline
            throw WorkbenchError("DSH fixture did not exit")
        }
        XCTAssertThrowsError(try delegate("outside", files: ["../secret.txt"]))
        let job = try delegate("prepare")
        XCTAssertEqual(try delegate("prepare").id, job.id)
        XCTAssertThrowsError(try service.collectDelegation(job.id, commanderID: other.id, backend: backend))
        XCTAssertEqual(try service.delegationTeam(commanderID: commander.id).workers.first?.latestJobID, job.id)
        XCTAssertNil(try service.delegationTeam(commanderID: other.id).workers.first?.latestJobID)
        let delivered = try collect(job)
        XCTAssertNotNil(delivered.receipt)
        XCTAssertEqual(try collect(job).receipt, delivered.receipt)
        XCTAssertEqual(try service.artifactInbox(for: commander).map(\.id), [job.id])
        XCTAssertEqual(try String(contentsOf: delivered.directory.appendingPathComponent("files/output.json"), encoding: .utf8), "{\"result\":42}\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: commander.worktree + "/output.json"))
        XCTAssertNil(try service.updatedRequirements(for: job.id, commanderID: commander.id))
        var revised = task
        revised.goal = "Prepare pronunciation examples"
        revised.acceptance = "Include IPA for each word"
        revised.requirementsRevision = UUID()
        try service.store.saveState(WorkbenchState(sessions: [commander, worker, other], tasks: [revised]))
        XCTAssertEqual(try service.updatedRequirements(for: job.id, commanderID: commander.id), revised)
        XCTAssertThrowsError(try service.updatedRequirements(for: job.id, commanderID: other.id))
        let stale = try delegate("prepare")
        XCTAssertNotEqual(stale.id, job.id)
        XCTAssertThrowsError(try collect(stale)) { XCTAssertTrue($0.localizedDescription.contains("未更新")) }
        let prompt = try String(contentsOfFile: worker.worktree + "/seen-prompt.txt", encoding: .utf8)
        XCTAssertTrue(prompt.contains(revised.goal))
        XCTAssertTrue(prompt.contains(revised.acceptance))
        let failure = try delegate("intentional-failure")
        let deadline = ContinuousClock.now + .seconds(8)
        while try backend.inspectedState(worker) == .running && ContinuousClock.now < deadline {
            Thread.sleep(forTimeInterval: 0.04)
        }
        XCTAssertEqual(service.latestDelegationActivities(for: [worker], backend: backend)[worker.id]?.phase, .failed)
        let retry = try delegate("retry with corrected instructions")
        XCTAssertEqual(try collect(retry).id, retry.id)
        XCTAssertThrowsError(try collect(failure)) {
            XCTAssertTrue($0.localizedDescription.contains("退出码 7"))
            XCTAssertTrue($0.localizedDescription.contains("fixture worker error"))
        }
        let history = try service.delegationHistory(for: worker, backend: backend)
        XCTAssertEqual(history.first?.instruction, retry.instruction)
        XCTAssertEqual(history.last?.deliveryDirectory, delivered.directory)
        XCTAssertNil(history.first { $0.id == failure.id }?.deliveryDirectory)
        XCTAssertEqual(history.map(\.id), [retry.id, failure.id, stale.id, job.id])
        XCTAssertEqual(history.map(\.phase), [.delivered, .failed, .failed, .delivered])
        XCTAssertTrue(history.first { $0.id == failure.id }?.detail?.contains("fixture worker error") == true)
        XCTAssertEqual(service.latestDelegationActivities(for: [worker], backend: backend)[worker.id]?.phase, .delivered)
        XCTAssertEqual(Set(try service.artifactInbox(for: commander).map(\.id)), Set([job.id, retry.id]))
    }
}
