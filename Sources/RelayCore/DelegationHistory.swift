import Foundation

public struct DelegationActivity: Identifiable, Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        case running, waitingForCollection, delivered, failed, interrupted, unknown
    }

    public let id: UUID
    public let title: String
    public let createdAt: Date?
    public let phase: Phase
    public let detail: String?
    public let files: [String]
    public let instruction: String
    public let requirementsRevision: UUID?
    public let deliveryDirectory: URL?
}

extension WorkspaceService {
    public func latestDelegationActivities(for sessions: [Session], backend: TerminalBackend?) -> [UUID: DelegationActivity] {
        let workers = sessions.filter { $0.agent == .deepseek && $0.taskID != nil && !$0.isArchived }
        guard !workers.isEmpty else { return [:] }
        let observations = try? backend?.observations()
        var activities: [UUID: DelegationActivity] = [:]
        for worker in workers {
            let observation = observations?[worker.terminalName] ?? (observations == nil ? nil : .absent)
            if let observation, observation.state == .running, observation.delegationID == nil { continue }
            let latest = try? String(contentsOf: latestDelegationURL(worker.id), encoding: .utf8)
            guard let id = observation?.delegationID ?? latest.flatMap(UUID.init(uuidString:)),
                  let job = try? readDelegation(id), job.workerID == worker.id else { continue }
            activities[worker.id] = activity(job, worker: worker, observation: observation, backend: nil)
        }
        return activities
    }

    public func delegationHistory(for worker: Session, backend: TerminalBackend?) throws -> [DelegationActivity] {
        let manager = FileManager.default
        guard manager.fileExists(atPath: delegationDirectory.path) else { return [] }
        let observation = try? backend?.observation(worker)
        let files = try manager.contentsOfDirectory(at: delegationDirectory, includingPropertiesForKeys: [.creationDateKey])
        let jobs = files.compactMap { file -> (DelegationJob, Date?)? in
            guard file.pathExtension == "json", let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                  let job = try? readDelegation(id), job.workerID == worker.id else { return nil }
            let date = job.createdAt ?? (try? file.resourceValues(forKeys: [.creationDateKey]))?.creationDate
            return (job, date)
        }
        return jobs.sorted {
            ($0.1 ?? .distantPast, $0.0.id.uuidString) > ($1.1 ?? .distantPast, $1.0.id.uuidString)
        }.prefix(40).map { job, date in
            activity(job, worker: worker, observation: observation, backend: backend, date: date)
        }
    }

    private func activity(_ job: DelegationJob, worker: Session, observation: TerminalObservation?,
                          backend: TerminalBackend?, date: Date? = nil) -> DelegationActivity {
        let phase: DelegationActivity.Phase
        var detail: String?
        var directory: URL?
        if let recorded = try? String(contentsOf: rejectionURL(job.id), encoding: .utf8) {
            phase = .failed
            detail = recorded
        } else if let taskID = worker.taskID, let delivery = try? readArtifact(taskID: taskID, id: job.id),
                  delivery.receipt != nil, delivery.manifest.senderID == job.workerID,
                  delivery.manifest.recipientID == job.commanderID {
            directory = delivery.directory
            phase = .delivered
        } else if let observation {
            if observation.delegationID != job.id {
                phase = .interrupted
            } else if observation.state == .running {
                phase = .running
            } else if observation.exitCode == 0 && observation.signal == nil {
                phase = .waitingForCollection
            } else {
                phase = .failed
                if let backend { detail = delegationFailure(worker, observation: observation, backend: backend) }
            }
        } else {
            phase = .unknown
        }
        return DelegationActivity(id: job.id, title: job.title, createdAt: date ?? job.createdAt,
                                  phase: phase, detail: detail, files: job.files,
                                  instruction: job.instruction, requirementsRevision: job.requirementsRevision, deliveryDirectory: directory)
    }
}
