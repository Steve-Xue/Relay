import XCTest
@testable import RelayCore

extension CollaborationTests {
    func testArtifactInboxDeliversFrozenVersionAndRecordsRecipientReceipt() throws {
        let task = try task()
        let source = try child(task, "生产数据")
        let recipient = try child(task, "使用数据")
        let other = try child(task, "其他任务")
        let output = URL(fileURLWithPath: source.worktree).appendingPathComponent("结果.csv")
        let report = URL(fileURLWithPath: source.worktree).appendingPathComponent("报告.md")
        let original = Data(repeating: 42, count: 2_100_000)
        try original.write(to: output)
        try Data("验证通过".utf8).write(to: report)

        let delivery = try service.publishArtifact(task: task, sender: source, recipient: recipient,
                                                   title: "v001", summary: "本批输入 v3", files: [output, report])
        try Data("新一批".utf8).write(to: output)
        let payload = delivery.directory.appendingPathComponent("files/结果.csv")
        XCTAssertEqual(try Data(contentsOf: payload), original)
        XCTAssertEqual(try service.artifactInbox(for: source).map(\.id), [delivery.id])
        XCTAssertEqual(try service.artifactInbox(for: recipient).map(\.id), [delivery.id])
        XCTAssertTrue(try service.artifactInbox(for: other).isEmpty)
        XCTAssertThrowsError(try service.verifyArtifact(delivery.manifest, as: other))
        XCTAssertNil(try service.artifactInbox(for: recipient).first?.receipt)

        let reopened = WorkspaceService(store: service.store)
        let verified = try reopened.verifyArtifact(delivery.manifest, as: recipient)
        let receipt = try XCTUnwrap(verified.receipt)
        XCTAssertEqual(receipt.artifactID, delivery.id)
        XCTAssertEqual(receipt.recipientID, recipient.id)
        XCTAssertEqual(try reopened.verifyArtifact(delivery.manifest, as: recipient).receipt, receipt)
        XCTAssertEqual(try reopened.artifactInbox(for: source).first?.receipt, receipt)
        XCTAssertFalse(FileManager.default.fileExists(atPath: recipient.worktree + "/结果.csv"))
    }

    func testArtifactInboxRejectsTamperingAndOutOfScopeInputs() throws {
        let task = try task()
        let source = try child(task, "生产数据")
        let recipient = try child(task, "使用数据")
        let output = URL(fileURLWithPath: source.worktree).appendingPathComponent("result.csv")
        let outside = directory.appendingPathComponent("outside.csv")
        try Data("abc".utf8).write(to: output)
        try Data("outside".utf8).write(to: outside)
        let link = URL(fileURLWithPath: source.worktree).appendingPathComponent("link.csv")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        XCTAssertTrue(try service.artifactInbox(for: recipient).isEmpty)
        for file in [outside, link, URL(fileURLWithPath: source.worktree).appendingPathComponent(".git")] {
            XCTAssertThrowsError(try service.publishArtifact(task: task, sender: source, recipient: recipient,
                                                              title: "无效", summary: "", files: [file]))
        }
        XCTAssertTrue(try service.artifactInbox(for: recipient).isEmpty)

        let delivery = try service.publishArtifact(task: task, sender: source, recipient: recipient,
                                                   title: "v001", summary: "", files: [output])
        let payload = delivery.directory.appendingPathComponent("files/result.csv")
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: payload.path)
        try Data("xyz".utf8).write(to: payload)
        XCTAssertThrowsError(try service.verifyArtifact(delivery.manifest, as: recipient)) { error in
            XCTAssertTrue(error.localizedDescription.contains("文件校验失败"))
        }
        XCTAssertNil(try service.artifactInbox(for: recipient).first?.receipt)
    }
}
