# Contributing to PiTask

Thank you for your interest in contributing to **PiTask**!

## Development Setup

### Requirements
- macOS 15.0+ (Sequoia)
- Swift 6.0+ / Xcode 16+
- Local [`pi`](https://github.com/earendil-works/pi) CLI installed in `PATH` (`pi --version`)

### Build & Test

```bash
# Build all targets (PiTaskCore, PiTaskDesignSystem, pitask CLI, PiTaskApp)
swift build

# Run the unit & integration test suite
swift test

# Build Release and install locally (~/.local/bin/pitask + ~/Applications/PiTask.app)
./scripts/build-and-install.sh
```

## Architecture & Engineering Guardrails

Before making non-trivial changes, please review [AGENTS.md](AGENTS.md) for the project's core boundaries:
- **Pure Native macOS**: Keep `TaskWorkspaceWindow` and management windows pure SwiftUI (zero `WKWebView`). Offline Monaco is reserved strictly for `CodeWorkspaceWindow`.
- **Shared Core (`PiTaskCore`)**: All storage, task state machines, runtime protocols, Git operations, scheduler, and MCP logic belong in `PiTaskCore` so GUI and CLI share a single source of truth.
- **Bilingual UI**: All user-facing UI strings must use `L10n.t("中文", "English")` from `PiTaskDesignSystem`.
- **Clean Open-Source Scope**: Keep disk paths English-only and avoid hardcoding personal paths or vendor-specific private workflows.

## Reporting Bugs & Suggesting Features

- **Bug reports**: Please include macOS version, `pitask doctor` output, and clear reproduction steps.
- **Feature requests**: Share the engineering workflow or scenario you are trying to solve so we can evaluate how it fits PiTask's task-first design.
- **Pull requests**: Keep PRs focused, ensure `swift build` and `swift test` pass with zero warnings, and include screenshots for UI changes.
