# Relay Workbench 0.0.1

Relay 是一个原生 macOS 工作台。在主任务里写一次目标，Codex 就能把数据整理等子任务交给 DeepSeek Harness（DSH），收取交付文件，再继续开发。两个 Agent 各用自己的终端和 Git 工作目录。你可以查看每次派工、补充要求，最后决定是否合并代码。

**账号与费用**　Codex 使用你在本机登录的账号，DeepSeek 使用你自己的 API Key。模型用量分别计入对应账户。Agent 会根据任务和各自权限把提示词和文件内容发往模型服务。

## 第一次使用

这个例子要把几行销售记录整理成一份汇总。你给 Codex 一个目标，DeepSeek 清理数据，Codex 收到文件后编写汇总脚本。示例刻意放入一行无效销量，便于最后自己验证结果。

### 1. 安装 Relay 和两位 Agent

在 Apple 芯片 Mac 上，从仓库首页的 Releases 打开 v0.0.1，下载 RelayWorkbench-0.0.1-macOS-arm64.zip。解压应用包，将 RelayWorkbench.app 拖到“应用程序”，再打开。需要 macOS 14 或以上。这个版本尚未经过 Apple 公证。如果你更愿意自己构建，仓库内有[构建步骤](#从源码构建)。

在 Mac 的“终端”里启动一次 `codex`，按提示登录你自己的账号，确认能打开对话。安装方法见 [Codex CLI 官方说明](https://developers.openai.com/codex/cli)。

DeepSeek Harness 需要 Node.js 和 npm。若从源码目录配置，在目录内执行以下命令安装项目锁定的 DSH，再记下打印的路径。已有兼容的 DSH 可以直接使用，自动派工需要它支持 headless 模式。

```sh
./scripts/install-deepseek.sh
realpath .tools/node_modules/.bin/dsh
```

只下载了应用的用户也可以安装对应版本的 DSH，然后用 `command -v dsh` 查看位置。请先安装 Node.js 和 npm。

```sh
npm install -g @deepseek-ai/dsh@0.2.1-rc.5
command -v dsh
```

打开 Relay 的“设置”（⌘,）。如果应用自动找到了 CLI，可以保留空白。如果启动时报告找不到程序，在对应行点“选择…”，选中 `command -v codex` 或上述 DSH 路径指向的可执行文件。

![Relay 设置中 Codex CLI 与 DeepSeek Harness 的路径选择](docs/guide/settings.png)

### 2. 准备一个有初始提交的示例项目

在终端运行下面的命令。它会在个人目录新建一个示例项目。如果同名目录已存在，改用一个新名字。Relay 从已提交的代码创建两个工作目录，记得把输入数据也提交进去。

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

### 3. 填一次目标，启动自动派工

点侧栏的“新建主任务”，点“选择…”选中刚创建的 RelaySalesDemo 文件夹。可以照下面填写。

| 字段 | 示例内容 |
| --- | --- |
| 任务名称 | 销售 CSV 小样 |
| 目标 | 让 DeepSeek 清理 raw.csv 并交付 clean.csv。Codex 收到文件后编写 summary.sh，按商品汇总销量。 |
| 共同说明 | CSV 表头为 item,qty。DeepSeek 负责 clean.csv，排除销量不是整数的行，并将 clean.csv 加入 Git 跟踪。Codex 负责 summary.sh，以文件路径为参数。 |
| 验收要求 | 交付可运行的脚本和清理后的文件。运行 sh summary.sh clean.csv 时分别输出 apple=6 和 pear=3。 |

![新建主任务的位置与表单字段](docs/guide/create.png)

勾选表单下方的**创建后自动派工**，首次使用时，在出现的密钥框中填写**你自己的 DeepSeek API Key**，然后点**创建并启动**。窗口较小时向下滚动表单。以后同一 Relay 数据目录会复用这把密钥，也可以在这里更换。请勿把密钥填进目标、终端聊天或共同说明。[DeepSeek 开放平台](https://platform.deepseek.com/)

Codex 使用你的本机登录，DSH 的模型调用从你自己的 DeepSeek 账户计费。密钥以当前用户可读写的文件保存在 Relay 本机数据目录，不在钥匙串中。提交问题或分享工作区时，请勿附上整个应用数据目录。

### 4. 看 Codex 派工和收取结果

开启指挥模式即授权 Codex 在本任务内调用 Relay 派工和收取工具，后续派工可以产生模型费用。Git 工作目录隔离的是文件变更，Agent 实际能运行哪些命令、访问哪些文件，仍取决于本机和各 CLI 的权限。

在主任务打开“并排工作”，选中两个子任务。Codex 根据上一步的目标发起派工，DSH 一侧显示本轮执行输出。打开 DSH 面板的“派工记录”可以检查派了什么、输出文件和收取状态。Codex 收到经过校验的文件路径后，就能读取 clean.csv 并继续实现汇总。自动派工时无需你在两个终端间复制提示词或文件。

![原生并排终端演示清洗与汇总；此图用本地演示脚本驱动](docs/guide/parallel.png)

截图里的终端使用本地演示脚本，便于对照相同的输入和输出。使用自己的账号运行时，回复和耗时会变化。若 DeepSeek 面板显示进程已退出，先看“派工记录”区分正常交付和失败。数据有误时，在仍打开的 Codex 指挥会话里说明哪一行需要更正，让它再次派工、收取新版并复核。

### 5. 验证并验收

让 Codex 确认脚本和输入文件已纳入 Git 跟踪。将已完成的子任务设为“待审查”或“已完成”，停止相关会话。在“整合与测试”中点“创建整合预览”，检查是否有冲突。在“运行测试”处输入以下命令，它会检查实际汇总值，结果错误时返回失败。

```sh
actual=$(sh summary.sh clean.csv) && test "$actual" = "$(printf 'apple=6\npear=3')"
```

看到“测试通过 · 退出码 0”后，点“验收此快照”。结果留在独立的整合分支，由你决定何时合并回原项目。下图是同一销售示例通过测试并验收后的界面。

![销售示例在整合与测试页面通过测试并已验收](docs/guide/accepted.png)

## 从源码构建

需要 macOS 14 或以上、Git 和 Swift 6.2 或以上工具链。首次构建需要联网获取依赖。在仓库目录运行以下命令，生成的应用压缩包位于 `dist/`。

```sh
./scripts/bootstrap-backend.sh
./scripts/build-app.sh
```

## 测试与进一步使用

```sh
RELAY_TMUX="$PWD/.tools/bin/tmux" RELAY_DELEGATION="$PWD/.build/debug/RelayDelegation" swift test --build-system native
```

手动划分负责范围、修改已有任务、处理冲突或交接给另一个 Agent，请看[协作说明](docs/COLLABORATION.md)。

## 许可证

Relay 原创部分采用 [MIT 许可证](LICENSE)。第三方依赖和随源码附带的开发工具保留各自的许可声明，见[依赖许可证](docs/licenses/)和[开发工具来源](docs/SKILLS-LOCK.json)。
