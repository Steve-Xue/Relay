import Foundation

private struct ProfileManifest: Decodable {
    struct DSH: Decodable {
        struct Profile: Decodable { let bundles: [String] }
        let profile: Profile
    }
    let dsh: DSH?
    let dependencies: [String: String]?
}

extension WorkspaceService {
    public func deepSeekProfiles(_ session: Session) -> [LaunchCheck] {
        [("headless", "自动派工"), ("web", "网页模式")].map { name, mode in
            let file = session.deepSeekHome.appendingPathComponent("profiles/\(name)/package.json")
            let title = "\(mode) · \(name)"
            do {
                let data = try Data(contentsOf: file)
                let manifest = try JSONDecoder().decode(ProfileManifest.self, from: data)
                let bundles = manifest.dsh?.profile.bundles ?? []
                let dependencies = (manifest.dependencies ?? [:]).keys.sorted()
                let detail = ["配置包：" + (bundles.isEmpty ? "无" : bundles.joined(separator: "、")),
                              "直接依赖：" + (dependencies.isEmpty ? "无" : dependencies.joined(separator: "、")),
                              file.path].joined(separator: "\n")
                return LaunchCheck(title: title, detail: detail, level: .ready)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                return LaunchCheck(title: title, detail: "尚无此配置清单。\n" + file.path, level: .ready)
            } catch {
                return LaunchCheck(title: title, detail: "无法读取配置清单。\n" + file.path, level: .warning)
            }
        }
    }
}
