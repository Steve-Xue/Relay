# Relay

Relay 把 Codex 和 DeepSeek Harness 的终端放在同一个 Mac 窗口里。比如做一份销售报表，你可以让 DeepSeek 清理 CSV，Codex 写汇总脚本。数据准备好后，Codex 就能取回文件继续跑测试。

**[下载 Mac 版](https://github.com/Steve-Xue/Relay/releases/download/v0.0.2/RelayWorkbench-0.0.2-macOS-arm64.zip)** · [第一次使用](#第一次使用) · [发布记录](https://github.com/Steve-Xue/Relay/releases) · [反馈问题](https://github.com/Steve-Xue/Relay/issues)

第一次打开 Relay，会看到一个空工作区。点「新建主任务」开始。

![Relay 0.0.2 首次启动的 macOS 窗口，中央显示「还没有任务或会话」和「新建主任务」按钮。](docs/guide/first-launch.png)

## 安装

需要 **Apple 芯片的 Mac，macOS 14 或更高版本**。解压下载的 ZIP，把 `RelayWorkbench.app` 拖到「应用程序」。下载版使用本地签名，尚未经过 Apple 公证。也可以[从源码构建](#从源码构建)。

## 第一次使用

下面用四行销售数据跑通一次派工。完成后，你会得到一份干净的 CSV 和一个汇总脚本。

### 1. 连接 Codex 和 DeepSeek

先在终端运行 `codex`，用自己的账号登录。还没安装的话，见 [Codex CLI 安装说明](https://developers.openai.com/codex/cli)。

DeepSeek Harness 需要 Node.js 和 npm。下面的命令安装 Relay 使用的 DSH 版本，并显示它的位置。

```sh
npm install -g @deepseek-ai/dsh@0.2.1-rc.5
command -v dsh
```

打开 Relay 的「设置」（⌘,）。能自动找到两个工具就留空；找不到时，点「选择…」，分别选中 `command -v codex` 和 `command -v dsh` 显示的文件。

从 0.0.2 起，设置会列出 Codex、DeepSeek Harness 和 Node.js 的实际路径。创建失败时，按钮旁会显示原因和缺少的工具。下图为 0.0.1 的设置窗口。

![设置中的 Codex CLI 和 DeepSeek Harness 路径](docs/guide/settings.png)

### 2. 准备示例数据

两个 Agent 各用一个 Git 工作目录，从同一次提交开始。可直接复制下面的命令创建示例项目。若个人目录里已有 `RelaySalesDemo`，先换个名字。

```sh
(
  set -e
  mkdir "$HOME/RelaySalesDemo"
  cd "$HOME/RelaySalesDemo"
  git init -b main
  printf 'item,qty\napple,2\npear,3\napple,4\npear,invalid\n' > raw.csv
  git add raw.csv
  git -c user.name="Relay Demo" -c user.email="demo@example.invalid" commit -m "Add sample sales data"
)
```

### 3. 新建主任务

点「新建主任务」→「选择…」，选中 `RelaySalesDemo` 文件夹。可以直接用这份分工。

| 字段 | 填写内容 |
| --- | --- |
| 任务名称 | 销售 CSV 小样 |
| 目标 | DeepSeek 清理 raw.csv，交付 clean.csv。Codex 用 summary.sh 按商品汇总销量。 |
| 共同说明 | CSV 表头为 item,qty。DeepSeek 跳过销量不是整数的行，把 clean.csv 加入 Git 跟踪。Codex 的脚本接收一个 CSV 文件路径。 |
| 验收要求 | 运行 sh summary.sh clean.csv，依次输出 apple=6 和 pear=3。 |

![新建主任务，填写目标和验收要求](docs/guide/create.png)

勾选「创建后自动派工」。第一次使用时，把自己的 [DeepSeek API Key](https://platform.deepseek.com/) 填进出现的密钥框，然后点「创建并启动」。

Codex 沿用本机登录，DeepSeek 的调用计入你的 DeepSeek 账户。Relay 把密钥保存在本机应用数据目录的文件中，之后可以在同一表单更换。请把密钥留在专用输入框里。

### 4. 看交付，补要求

打开「并排工作」，选中两个子任务。DeepSeek 面板的「派工记录」里能看到 Codex 要了哪些文件，以及文件是否已经收取。下图用本地脚本演示清洗和汇总，实际运行时会显示你自己的 Agent 输出。

![Relay 的并排工作窗口。左边清洗销售数据，右边读取结果并计算销量。](docs/guide/parallel.png)

发现数据有问题，可以直接告诉 Codex：“请让 DeepSeek 检查含有 invalid 的那一行，重新交付后再算一次。” Codex 可以在同一任务里再次派工。指挥模式允许它调用派工和收取工具，每轮调用都可能产生模型费用。各 Agent 能执行哪些命令、向模型发送哪些文件，取决于你给 CLI 的权限。

### 5. 测试结果

确认 `clean.csv` 和 `summary.sh` 都已纳入 Git 跟踪。把子任务设为「待审查」或「已完成」，停止相关会话，再打开「整合与测试」→「创建整合预览」。预览没有冲突后，输入这条测试命令。

```sh
actual=$(sh summary.sh clean.csv) && test "$actual" = "$(printf 'apple=6\npear=3')"
```

看到「测试通过 · 退出码 0」，就可以点「验收此快照」。改动保存在整合分支，你可以先检查差异，再决定何时合并回自己的项目。

![销售汇总脚本通过测试后的验收界面](docs/guide/accepted.png)

手动分工、交接和冲突处理见[协作说明](docs/COLLABORATION.md)。

## 从源码构建

需要 macOS 14 或以上、Git 和 Swift 6.2 或以上的工具链。在仓库目录运行以下命令，生成的应用 ZIP 位于 `dist/`。

```sh
./scripts/bootstrap-backend.sh
./scripts/build-app.sh
```

如果希望把 DSH 安装在项目目录，运行 `./scripts/install-deepseek.sh`，然后在 Relay 设置里选择 `realpath .tools/node_modules/.bin/dsh` 显示的文件。

运行测试：

```sh
RELAY_TMUX="$PWD/.tools/bin/tmux" RELAY_DELEGATION="$PWD/.build/debug/RelayDelegation" swift test --build-system native
```

## 许可证

Relay 采用 [MIT 许可证](LICENSE)。[第三方依赖许可](docs/licenses/) · [项目开发工具来源](docs/SKILLS-LOCK.json)
