import Foundation

public struct TaskCreationDraft: Codable, Equatable, Sendable {
    public var repository: String
    public var title: String
    public var goal: String
    public var instructions: String
    public var acceptance: String
    public init(repository: String = "", title: String = "", goal: String = "", instructions: String = "", acceptance: String = "") {
        self.repository = repository; self.title = title; self.goal = goal; self.instructions = instructions; self.acceptance = acceptance
    }
}

extension StateStore {
    public func loadTaskDraft() throws -> TaskCreationDraft {
        let file = root.appendingPathComponent("task-draft.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return TaskCreationDraft() }
        return try JSONDecoder().decode(TaskCreationDraft.self, from: Data(contentsOf: file))
    }
    public func saveTaskDraft(_ draft: TaskCreationDraft) throws {
        try prepare()
        let file = root.appendingPathComponent("task-draft.json")
        try JSONEncoder().encode(draft).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
