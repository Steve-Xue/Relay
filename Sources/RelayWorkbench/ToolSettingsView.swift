import SwiftUI

struct ToolSettingsView: View {
    @AppStorage("cliPath.codex") private var codex = ""
    @AppStorage("cliPath.dsh") private var dsh = ""

    var body: some View {
        Form {
            Section("命令行工具") {
                pathField("Codex CLI", path: $codex)
                pathField("DeepSeek Harness", path: $dsh)
                Text("留空时自动查找。路径用于新会话。").font(.caption).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped).frame(width: 520)
    }

    private func pathField(_ title: String, path: Binding<String>) -> some View {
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
            if !path.wrappedValue.isEmpty && LaunchDefaults.executablePath(path.wrappedValue) == nil {
                Text("请选择可执行文件，或清空路径以自动查找。").font(.caption).foregroundStyle(.red)
            }
        }
    }
}
