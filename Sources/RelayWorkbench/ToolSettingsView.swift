import SwiftUI
import RelayCore

struct ToolSettingsView: View {
    @AppStorage("cliPath.codex") private var codex = ""
    @AppStorage("cliPath.dsh") private var dsh = ""

    var body: some View {
        Form {
            Section("命令行工具") {
                pathField("Codex CLI", executable: "codex", path: $codex)
                pathField("DeepSeek Harness", executable: "dsh", path: $dsh)
                LabeledContent("Node.js") {
                    resolvedPath(Runner.find("node") ?? "", missing: "未找到，请安装或检查 PATH")
                }
                Text("留空时自动查找。路径用于新会话。").font(.caption).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped).frame(width: 520)
    }

    private func pathField(_ title: String, executable: String, path: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                TextField(title, text: path, prompt: Text("自动查找"))
                Button("选择…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = false
                    panel.showsHiddenFiles = true
                    if panel.runModal() == .OK, let url = panel.url { path.wrappedValue = url.path }
                }
            }
            resolvedPath(LaunchDefaults.resolve(executable, configuredPath: path.wrappedValue),
                         missing: path.wrappedValue.isEmpty ? "未找到，请选择可执行文件。" : "路径无效，请重新选择。")
        }
    }

    private func resolvedPath(_ path: String, missing: String) -> some View {
        Text(path.isEmpty ? missing : path)
            .font(.caption).foregroundStyle(path.isEmpty ? Color.red : Color.secondary)
            .textSelection(.enabled)
    }
}
