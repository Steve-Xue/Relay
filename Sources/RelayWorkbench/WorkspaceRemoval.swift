import Foundation
import RelayCore

enum WorkspaceRemoval: Identifiable {
    case project(String)
    case task(CollaborationTask)
    case standalone(Session)

    var id: String {
        switch self {
        case .project(let path): return path
        case .task(let task): return task.id.uuidString
        case .standalone(let session): return session.id.uuidString
        }
    }

    var title: String {
        switch self {
        case .project(let path): return URL(fileURLWithPath: path).lastPathComponent
        case .task(let task): return task.title
        case .standalone(let session): return session.title
        }
    }

    var standaloneID: UUID? {
        if case .standalone(let session) = self { return session.id }
        return nil
    }

    func includes(_ task: CollaborationTask) -> Bool {
        switch self {
        case .project(let path): return path == task.repository
        case .task(let selected): return selected.id == task.id
        case .standalone: return false
        }
    }
}
