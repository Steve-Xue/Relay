# Relay implementation map

Inspect current code before relying on this map. At creation, the repository is Relay Workbench 0.2.1, SwiftPM tools 6.2, macOS 14 minimum, Swift language mode 5.

- `Sources/RelayCore/Services.swift`: `WorkspaceService.create`, `handoff`, `receive`; `TerminalBackend` manages a dedicated tmux socket. `handoff` writes HANDOFF.md and a binary tracked patch. `receive` checks untracked files and applies changes to a new worktree. These methods do not implement quota detection.
- `Sources/RelayCore/Preflight.swift`: launch diagnostics, worktree identity, handoff file inventory/fingerprint, and `TerminalBackend.inspectedState`, which throws on unknown backend failures. UI handoff paths use this stricter check and revalidate reviewed fingerprints. Older exists/isRunning callers elsewhere still have their original semantics.
- `Sources/RelayCore/SubtaskHandoff.swift`: prepares a replacement subtask state, archives the source, remaps downstream dependencies, carries scope/progress, and invalidates integration/test evidence. The UI saves the resulting state atomically; no target Agent starts.
- `Sources/RelayCore/SessionRecovery.swift`: classifies real terminal observations plus optional launch/stop history; never treats process exit as task completion or automatically restarts.
- `Sources/RelayCore/Models.swift`: Agent/session metadata, original state store, shell argument quoting.
- `Sources/RelayCore/Collaboration.swift`: main tasks/subtasks, dependencies, common baseline, integration snapshots and test receipts. Source changes invalidate integration evidence.
- `Sources/RelayWorkbench/WorkbenchModel.swift`: UI actions and permission-sensitive sequencing. The existing independent-session handoff requires the source to stop, then creates a destination without automatically starting its Agent. UI paths and core service calls have different preconditions; do not assume that calling `receive` alone verifies process state.
- `Sources/RelayWorkbench/WorkbenchViews.swift`: independent-session handoff UI; collaboration tasks have a separate integration workflow.
- `docs/COLLABORATION.md`: task creation, delegation and integration.
- `Tests/RelayCoreTests`: snapshot, Git isolation, conflict and backend tests. `Tests/RelayUITests`: native view and UI-state regressions.

The terminal frontend is SwiftTerm 1.20.0; tmux owns processes. A PTY client's exit, the Agent's exit, and a task's completion are distinct. App relaunch does not prove a provider session or an uncompleted task resumed.

DSH uses a per-session DSH_HOME and a loopback Web server with an OS-selected port. The user must select the destination worktree in DSH. Never export that DSH_HOME with a handoff package.

Runtime metadata, worktrees, handoffs, integrations, and test receipts live under the app's Application Support directory. Read only the specifically requested session data when needed; do not dump the entire store into a prompt or modify live JSON. There is no supported Relay command-line transfer API.

For focused code changes, use the existing native build mode and only the relevant test scope, for example `RELAY_TMUX="$PWD/.tools/bin/tmux" swift test --build-system native --filter CollaborationTests`. Do not install packages or run bootstrap, signing, profiling, or deployment scripts merely to review a handoff.
