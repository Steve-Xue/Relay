import Foundation
import RelayCore

func runWorker(_ arguments: [String]) throws -> Int32 {
    guard arguments.count == 5 else { throw WorkbenchError("Invalid DSH launcher arguments.") }
    let sessionFile = URL(fileURLWithPath: arguments[1])
    var flags = ["--profile", "headless", "--patch", arguments[2], "--json"]
    if arguments[3] == "resume", FileManager.default.fileExists(atPath: sessionFile.path) {
        let id = try String(contentsOf: sessionFile, encoding: .utf8)
        guard validSessionID(id) else { throw WorkbenchError("保存的 DSH 会话 ID 无效。可使用 fresh_session 开始新对话。") }
        flags += ["--session-id", id]
        print("续接 DeepSeek Harness 对话")
    } else {
        print("启动 DeepSeek Harness 对话")
    }
    fflush(stdout)

    let stream = Pipe()
    let child = Process()
    child.executableURL = URL(fileURLWithPath: arguments[0])
    child.arguments = flags + ["--", arguments[4]]
    child.standardInput = FileHandle.nullDevice
    child.standardOutput = stream
    child.standardError = FileHandle.standardError
    try child.run()
    try stream.fileHandleForWriting.close()
    var pending = Data()
    var sessionID: String?
    while true {
        let bytes = stream.fileHandleForReading.availableData
        if bytes.isEmpty { break }
        pending.append(bytes)
        while let newline = pending.firstIndex(of: 10) {
            let line = pending.prefix(upTo: newline)
            if let event = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] {
                switch event["type"] as? String {
                case "session":
                    if let id = event["sessionId"] as? String, validSessionID(id) { sessionID = id }
                case "tool_call":
                    if let tool = event["tool"] as? String { print("DSH · \(tool)") }
                case "text", "error":
                    if let message = (event["text"] ?? event["message"]) as? String { print(message) }
                default: break
                }
                fflush(stdout)
            }
            pending.removeSubrange(...newline)
        }
    }
    child.waitUntilExit()
    if child.terminationStatus == 0 {
        guard let sessionID else { throw WorkbenchError("DSH 未返回可用于续接的会话 ID。") }
        try sessionID.write(to: sessionFile, atomically: true, encoding: .utf8)
    }
    return child.terminationReason == .uncaughtSignal ? 128 + child.terminationStatus : child.terminationStatus
}

private func validSessionID(_ id: String) -> Bool {
    id.hasPrefix("session-") && UUID(uuidString: String(id.dropFirst(8))) != nil
}
