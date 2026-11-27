import Foundation
import CryptoKit
import Darwin

public struct ArtifactFile: Codable, Equatable, Sendable {
    public let name: String
    public let bytes: Int64
    public let sha256: String
}

public struct ArtifactManifest: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let taskID: UUID
    public let senderID: UUID
    public let recipientID: UUID
    public let title: String
    public let summary: String
    public let publishedAt: Date
    public let files: [ArtifactFile]
}

public struct ArtifactReceipt: Codable, Equatable, Sendable {
    public let artifactID: UUID
    public let recipientID: UUID
    public let manifestSHA256: String
    public let verifiedAt: Date
}

public struct ArtifactDelivery: Identifiable, Sendable {
    public var id: UUID { manifest.id }
    public let manifest: ArtifactManifest
    public let directory: URL
    public let receipt: ArtifactReceipt?
    let manifestSHA256: String
}

extension WorkspaceService {
    public func publishArtifact(task: CollaborationTask, sender: Session, recipient: Session, title: String, summary: String, files: [URL]) throws -> ArtifactDelivery {
        try publishArtifact(task: task, sender: sender, recipient: recipient, title: title, summary: summary, files: files, id: UUID())
    }

    func publishArtifact(task: CollaborationTask, sender: Session, recipient: Session, title: String, summary: String, files: [URL], id: UUID) throws -> ArtifactDelivery {
        guard sender.id != recipient.id, [sender, recipient].allSatisfy({
            $0.taskID == task.id && $0.repository == task.repository && $0.baseCommit == task.baseCommit
                && !$0.isArchived && $0.isIntegration != true
        }) else {
            throw WorkbenchError("请选择同一主任务中的另一条有效子任务作为接收方。")
        }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !files.isEmpty else { throw WorkbenchError("请填写产物名称并选择文件。") }
        try validateWorktree(sender)

        let worktree = URL(fileURLWithPath: sender.worktree, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
        let sources = try files.map { file -> URL in
            let resolved = file.resolvingSymlinksInPath().standardizedFileURL
            let root = worktree.pathComponents
            let path = resolved.pathComponents
            guard path.count > root.count, Array(path.prefix(root.count)) == root,
                  !path.dropFirst(root.count).contains(where: { $0.lowercased() == ".git" }),
                  try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
                throw WorkbenchError("只能选择来源工作区中的普通文件：\(file.lastPathComponent)")
            }
            return resolved
        }
        guard Set(sources.map { $0.lastPathComponent.precomposedStringWithCanonicalMapping.lowercased() }).count == sources.count else {
            throw WorkbenchError("选择的文件包含同名文件，请分开发布。")
        }

        let root = artifactRoot(task.id)
        let stage = root.appendingPathComponent(".draft-" + id.uuidString, isDirectory: true)
        let payload = stage.appendingPathComponent("files", isDirectory: true)
        let destination = root.appendingPathComponent(id.uuidString, isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: payload, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: stage) }

        var inventory: [ArtifactFile] = []
        for source in sources {
            let copy = payload.appendingPathComponent(source.lastPathComponent)
            guard fm.createFile(atPath: copy.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw WorkbenchError("无法创建产物副本：\(source.lastPathComponent)")
            }
            let output = try FileHandle(forWritingTo: copy)
            let captured: ArtifactFile
            do {
                captured = try inspectArtifactFile(source, copyingTo: output)
                try output.close()
            } catch {
                try? output.close()
                throw error
            }
            try fm.setAttributes([.posixPermissions: 0o400], ofItemAtPath: copy.path)
            inventory.append(captured)
        }
        for (source, captured) in zip(sources, inventory) {
            guard captured == (try inspectArtifactFile(source)) else {
                throw WorkbenchError("发布时文件发生变化，请等写入完成再试：\(source.lastPathComponent)")
            }
        }

        let manifest = ArtifactManifest(
            id: id, taskID: task.id, senderID: sender.id, recipientID: recipient.id,
            title: title, summary: summary, publishedAt: Date(), files: inventory
        )
        let manifestURL = stage.appendingPathComponent("manifest.json")
        let manifestSHA256 = try writeArtifactJSON(manifest, to: manifestURL)
        try fm.setAttributes([.posixPermissions: 0o400], ofItemAtPath: manifestURL.path)
        try fm.moveItem(at: stage, to: destination)
        return ArtifactDelivery(manifest: manifest, directory: destination, receipt: nil, manifestSHA256: manifestSHA256)
    }

    public func artifactInbox(for session: Session) throws -> [ArtifactDelivery] {
        guard let taskID = session.taskID else { return [] }
        let root = artifactRoot(taskID)
        let entries: [URL]
        do {
            entries = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return []
        }
        var deliveries: [ArtifactDelivery] = []
        for entry in entries {
            guard let id = UUID(uuidString: entry.lastPathComponent) else { continue }
            let delivery = try readArtifact(taskID: taskID, id: id)
            if delivery.manifest.senderID == session.id || delivery.manifest.recipientID == session.id {
                deliveries.append(delivery)
            }
        }
        return deliveries.sorted { $0.manifest.publishedAt > $1.manifest.publishedAt }
    }

    public func verifyArtifact(_ artifact: ArtifactManifest, as recipient: Session) throws -> ArtifactDelivery {
        guard recipient.id == artifact.recipientID, recipient.taskID == artifact.taskID,
              !recipient.isArchived, recipient.isIntegration != true else {
            throw WorkbenchError("只有指定的有效接收会话可以签收这份产物。")
        }
        let delivery = try readArtifact(taskID: artifact.taskID, id: artifact.id)
        guard delivery.manifest == artifact else { throw WorkbenchError("产物清单已变化，请重新打开收件箱。") }
        let payload = delivery.directory.appendingPathComponent("files", isDirectory: true)
        try requireArtifactDirectory(payload)
        for expected in artifact.files {
            let file = payload.appendingPathComponent(expected.name)
            guard try inspectArtifactFile(file) == expected else {
                throw WorkbenchError("文件校验失败：\(expected.name)。请让来源发布新版本。")
            }
        }
        if delivery.receipt != nil { return delivery }
        let receipt = ArtifactReceipt(
            artifactID: artifact.id, recipientID: recipient.id,
            manifestSHA256: delivery.manifestSHA256,
            verifiedAt: Date()
        )
        let destination = delivery.directory.appendingPathComponent("receipt.json")
        let draft = delivery.directory.appendingPathComponent(".receipt-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: draft) }
        try writeArtifactJSON(receipt, to: draft)
        // Publish the first receipt atomically, including when two callers verify concurrently.
        if link(draft.path, destination.path) != 0, errno != EEXIST {
            throw WorkbenchError("文件已校验，但签收记录写入失败。请重试。")
        }
        let recorded = try readArtifact(taskID: artifact.taskID, id: artifact.id)
        guard recorded.receipt != nil else { throw WorkbenchError("未找到可读取的签收记录，请检查产物目录。") }
        return recorded
    }

    func artifactRoot(_ taskID: UUID) -> URL {
        store.root.appendingPathComponent("artifacts", isDirectory: true).appendingPathComponent(taskID.uuidString, isDirectory: true)
    }

    func readArtifact(taskID: UUID, id: UUID) throws -> ArtifactDelivery {
        let directory = artifactRoot(taskID).appendingPathComponent(id.uuidString, isDirectory: true)
        try requireArtifactDirectory(directory)
        let manifestURL = directory.appendingPathComponent("manifest.json")
        let manifestData = try readArtifactMetadata(manifestURL)
        let manifestSHA256 = digestString(SHA256.hash(data: manifestData))
        let manifest = try JSONDecoder().decode(ArtifactManifest.self, from: manifestData)
        guard manifest.id == id, manifest.taskID == taskID, !manifest.files.isEmpty,
              manifest.files.allSatisfy({ !$0.name.isEmpty && $0.name != "." && $0.name != ".." && !$0.name.contains("/") && !$0.name.contains("\0") }) else {
            throw WorkbenchError("产物清单无效：\(id.uuidString)")
        }

        let receiptURL = directory.appendingPathComponent("receipt.json")
        let receipt: ArtifactReceipt?
        if FileManager.default.fileExists(atPath: receiptURL.path) {
            let stored = try JSONDecoder().decode(ArtifactReceipt.self, from: readArtifactMetadata(receiptURL))
            guard stored.artifactID == id, stored.recipientID == manifest.recipientID,
                  stored.manifestSHA256 == manifestSHA256 else {
                throw WorkbenchError("产物签收记录与清单不匹配：\(manifest.title)")
            }
            receipt = stored
        } else {
            receipt = nil
        }
        return ArtifactDelivery(manifest: manifest, directory: directory, receipt: receipt, manifestSHA256: manifestSHA256)
    }

    private func requireArtifactDirectory(_ directory: URL) throws {
        let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink == false else {
            throw WorkbenchError("产物目录无效：\(directory.lastPathComponent)")
        }
    }

    @discardableResult
    private func writeArtifactJSON<T: Encodable>(_ value: T, to url: URL) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(value)
        guard data.count <= 1_048_576 else { throw WorkbenchError("产物清单太长，请缩短摘要或分批发布。") }
        try data.write(to: url, options: .atomic)
        return digestString(SHA256.hash(data: data))
    }

    private func readArtifactMetadata(_ url: URL) throws -> Data {
        let (handle, size) = try openArtifactFile(url)
        defer { try? handle.close() }
        guard size <= 1_048_576, let data = try handle.read(upToCount: 1_048_577), data.count == size else {
            throw WorkbenchError("产物元数据无法读取：\(url.lastPathComponent)")
        }
        return data
    }

    func inspectArtifactFile(_ url: URL, copyingTo output: FileHandle? = nil) throws -> ArtifactFile {
        let (handle, size) = try openArtifactFile(url)
        defer { try? handle.close() }
        var hash = SHA256()
        var bytes: Int64 = 0
        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty {
            bytes += Int64(data.count)
            guard bytes <= size else { throw WorkbenchError("读取时文件大小发生变化：\(url.lastPathComponent)") }
            hash.update(data: data)
            try output?.write(contentsOf: data)
        }
        guard bytes == size else { throw WorkbenchError("读取时文件大小发生变化：\(url.lastPathComponent)") }
        return ArtifactFile(name: url.lastPathComponent, bytes: bytes, sha256: digestString(hash.finalize()))
    }

    private func openArtifactFile(_ url: URL) throws -> (FileHandle, Int64) {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw WorkbenchError("无法读取产物文件：\(url.lastPathComponent)") }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            close(descriptor)
            throw WorkbenchError("产物必须是普通文件：\(url.lastPathComponent)")
        }
        return (FileHandle(fileDescriptor: descriptor, closeOnDealloc: true), info.st_size)
    }

    private func digestString(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
