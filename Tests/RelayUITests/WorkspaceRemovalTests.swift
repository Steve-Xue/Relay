import XCTest
import RelayCore
@testable import RelayWorkbench

extension WorkbenchUITests {
    func testProjectRemovalBlocksRunningAgentAndRestoresAfterRelaunch() async throws {
        guard let tmux = ProcessInfo.processInfo.environment["RELAY_TMUX"] else { throw XCTSkip("Set RELAY_TMUX") }
        let (root, fixtureModel, task) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = fixtureModel.service.store
        let socket = "relay-remove-" + UUID().uuidString
        let model = WorkbenchModel(root: store.root, backendExecutable: tmux, backendSocket: socket)
        let backend = try XCTUnwrap(model.backend)
        defer { _ = try? backend.invoke(["kill-server"]) }
        let worker = try XCTUnwrap(model.children(task).first)
        let note = URL(fileURLWithPath: worker.worktree).appendingPathComponent("local-note.txt")
        try "retain".write(to: note, atomically: true, encoding: .utf8)
        try backend.start(worker)
        model.removeWorkspace(.project(task.repository))
        try await waitForRemoval(model)
        XCTAssertTrue(model.error?.contains(worker.title) == true)
        XCTAssertEqual(model.tasks, [task])
        XCTAssertTrue(model.recentlyRemoved.isEmpty)
        XCTAssertEqual(try backend.inspectedState(worker), .running)
        try backend.stop(worker)
        model.removeWorkspace(.project(task.repository))
        try await waitForRemoval(model)
        XCTAssertTrue(model.tasks.isEmpty)
        XCTAssertTrue(model.sessions.isEmpty)
        XCTAssertNil(model.selected)
        let restored = WorkbenchModel(root: store.root, backendExecutable: tmux, backendSocket: socket)
        let batch = try XCTUnwrap(restored.recentlyRemoved.first)
        restored.restoreWorkspace(batch.id)
        XCTAssertEqual(restored.selected, task.id)
        XCTAssertEqual(try store.loadState().sessions, fixtureModel.sessions)
        XCTAssertEqual(try String(contentsOf: note, encoding: .utf8), "retain")
        XCTAssertTrue(restored.recentlyRemoved.isEmpty)
    }

    private func waitForRemoval(_ model: WorkbenchModel) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while model.busy && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(model.busy)
    }
}
