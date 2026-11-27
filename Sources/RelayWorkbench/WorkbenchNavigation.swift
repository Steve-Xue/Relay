import Foundation
import RelayCore

struct TaskLayout: Codable, Equatable {
    var tab = 0
    var left: UUID?
    var right: UUID?
    var zoomed: UUID?

    func reconciled(with children: [Session], history: [Session]) -> TaskLayout {
        let active = Set(children.map(\.id))
        func resolve(_ id: UUID?) -> UUID? {
            var candidate = id
            var visited = Set<UUID>()
            while let id = candidate, visited.insert(id).inserted {
                if active.contains(id) { return id }
                candidate = history.first { $0.id == id }?.supersededBy
            }
            return nil
        }
        let left = resolve(left) ?? children.first?.id
        // A saved empty right pane means the user chose a single pane.
        let right = right.flatMap { saved in
            if let resolved = resolve(saved), resolved != left { return resolved }
            return children.first { $0.id != left }?.id
        }
        let zoomed = resolve(zoomed).flatMap { $0 == left || $0 == right ? $0 : nil }
        return TaskLayout(tab: (0...2).contains(tab) ? tab : 0, left: left, right: right, zoomed: zoomed)
    }
}

struct WorkbenchNavigation: Codable, Equatable {
    var selected: UUID?
    var layouts: [UUID: TaskLayout] = [:]
}

extension StateStore {
    func loadNavigation() throws -> WorkbenchNavigation {
        let file = root.appendingPathComponent("navigation.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return WorkbenchNavigation() }
        return try JSONDecoder().decode(WorkbenchNavigation.self, from: Data(contentsOf: file))
    }

    func saveNavigation(_ navigation: WorkbenchNavigation) throws {
        try prepare()
        let file = root.appendingPathComponent("navigation.json")
        try JSONEncoder().encode(navigation).write(to: file, options: .atomic)
    }
}
