import Foundation
import Darwin

public enum Agent: String, Codable, CaseIterable, Identifiable, Sendable {
    case codex = "Codex", deepseek = "DeepSeek", shell = "Shell"
    public var id: String { rawValue }
}

public struct Session: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var agent: Agent
    public var repository: String
    public var worktree: String
    public var branch: String
    public var baseCommit: String
    public var goal: String
    public var notes: String
    public var executable: String
    public var arguments: [String]
    public var createdAt: Date
    public var taskID: UUID? = nil
    public var scope: String? = nil
    public var progress: TaskProgress? = nil
    public var dependencyIDs: [UUID]? = nil
    public var isIntegration: Bool? = nil
    public var supersededBy: UUID? = nil
    public var handoffFromID: UUID? = nil
    public var lastLaunchAt: Date? = nil
    public var lastStopAt: Date? = nil
    public var usesRelayDeepSeekKey: Bool? = nil
    public var isArchived: Bool { supersededBy != nil }
    public var taskProgress: TaskProgress { progress ?? .pending }
    var relayRoot: URL { URL(fileURLWithPath: worktree).deletingLastPathComponent().deletingLastPathComponent() }
    var deepSeekHome: URL { relayRoot.appendingPathComponent("dsh/" + id.uuidString) }
    public var terminalName: String { "relay-" + id.uuidString.lowercased() }
}

public struct WorkbenchError: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public enum ShellQuote {
    public static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
    public static func command(_ argv: [String]) -> String { argv.map(quote).joined(separator: " ") }
}

public struct StateStore: Sendable {
    public let root: URL
    public init(root: URL) { self.root = root }
    var deepSeekKeyFile: URL {
        root.appendingPathComponent("credentials", isDirectory: true).appendingPathComponent("deepseek-api-key")
    }
    public var hasDeepSeekKey: Bool { FileManager.default.isReadableFile(atPath: deepSeekKeyFile.path) }
    public func saveDeepSeekKey(_ key: String) throws {
        guard !key.isEmpty, key.utf8.count <= 512, key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw WorkbenchError("DeepSeek API Key 的格式无效。")
        }
        let manager = FileManager.default
        let directory = deepSeekKeyFile.deletingLastPathComponent()
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let draft = directory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: draft) }
        guard manager.createFile(atPath: draft.path, contents: Data((key + "\n").utf8), attributes: [.posixPermissions: 0o600]) else {
            throw WorkbenchError("无法保存 DeepSeek API Key。")
        }
        guard rename(draft.path, deepSeekKeyFile.path) == 0 else {
            throw WorkbenchError("无法更新 DeepSeek API Key。")
        }
    }
    public func prepare() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    public func load() throws -> [Session] {
        let file = root.appendingPathComponent("sessions.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        return try JSONDecoder().decode([Session].self, from: Data(contentsOf: file))
    }
    public func save(_ sessions: [Session]) throws {
        try prepare()
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let file = root.appendingPathComponent("sessions.json")
        try encoder.encode(sessions).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
