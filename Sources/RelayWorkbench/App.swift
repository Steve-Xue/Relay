import SwiftUI
import Combine
import AppKit
import RelayCore
import SwiftTerm

enum LaunchDefaults {
    static func executablePath(_ input: String) -> String? {
        let path = (input as NSString).expandingTildeInPath
        var directory: ObjCBool = false
        guard path.hasPrefix("/"), FileManager.default.fileExists(atPath: path, isDirectory: &directory),
              !directory.boolValue, FileManager.default.isExecutableFile(atPath: path) else { return nil }
        return path
    }

    static func path(_ name: String) -> String {
        resolve(name, configuredPath: UserDefaults.standard.string(forKey: "cliPath." + name) ?? "")
    }

    static func resolve(_ name: String, configuredPath: String) -> String {
        if !configuredPath.isEmpty { return executablePath(configuredPath) ?? "" }
        if let found = Runner.find(name) { return found }
        if name == "codex" {
            let path = "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return ""
    }
}

@main
struct RelayApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = WorkbenchModel()
    var body: some Scene {
        Window("Relay", id: "main") {
            WorkbenchView(model: model)
                .frame(minWidth: 1100, minHeight: 740)
        }
        .defaultSize(width: 1420, height: 900)
        .windowToolbarStyle(.unifiedCompact)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新建主任务") { model.showingTask = true }.keyboardShortcut("n", modifiers: .command)
                    .disabled(model.busy || model.showingTask || model.showingNew || model.launchInspection != nil || model.handoffPreviewSession != nil)
                Button("新建独立会话") { model.newSession() }.keyboardShortcut("n", modifiers: [.command, .shift])
                    .disabled(model.busy || model.showingTask || model.showingNew || model.launchInspection != nil || model.handoffPreviewSession != nil)
            }
        }
        Settings { ToolSettingsView() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
}
