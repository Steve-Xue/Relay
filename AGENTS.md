# Relay Workbench project guidance

- This is a SwiftPM macOS app, minimum macOS 14, tools version 6.2 and Swift language mode 5. Check Package.swift before applying modern API or concurrency advice; do not change these settings merely to satisfy a Skill.
- UI: Sources/RelayWorkbench. Git, persistence, lifecycle and handoff services: Sources/RelayCore. Preserve existing SwiftTerm/tmux and provider boundaries unless the requested change calls for altering them.
- Project Skills belong in .agents/skills. A Skill supplies development guidance; it does not add provider APIs, permission grants, quota detection or runtime orchestration.
- Use relay-safe-handoff for reviewing/preparing Codex-to-DeepSeek transfers. Do not interpret terminal strings alone as proof of exhausted quota. Source identity, stable snapshots, exclusions and existing authorization must be explicit.
- Preserve existing XCTest and native AppKit tests. Use focused native-mode checks when code changes warrant them: RELAY_TMUX="$PWD/.tools/bin/tmux" swift test --build-system native --filter <relevant-scope>. A full suite is appropriate after broader code changes; documentation-only Skill edits do not require rebuilding the app.
- For profiling, use only the requested application/process and a bounded output path. Broad system recording, installation, signing, and deployment require their own task scope. Do not run third-party Skill scripts merely because the Skill was loaded.
