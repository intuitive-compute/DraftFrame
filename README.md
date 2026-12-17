<p align="center">
  <img src="Sources/DraftFrame/AppIcon.png" width="128" alt="DraftFrame icon">
</p>

<h1 align="center">DraftFrame</h1>

<p align="center">
  <a href="https://github.com/intuitive-compute/draftframe/actions/workflows/ci.yml"><img src="https://github.com/intuitive-compute/draftframe/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue.svg" alt="License: MIT"></a>
</p>

<p align="center">A multi-session terminal for <a href="https://claude.ai/claude-code">Claude Code</a> and <a href="https://developers.openai.com/codex/cli">OpenAI Codex</a>. Run parallel agent sessions with git worktree isolation, live status tracking, and a built-in toolkit.</p>

<p align="center">Built by <a href="https://intuitivecompute.com">Intuitive Compute</a></p>

## Download

Grab the latest DMG from [GitHub Releases](https://github.com/intuitive-compute/draftframe/releases/latest).

## Features

- **Multi-tab terminal** — SwiftTerm-based terminal with full ANSI color support
- **Parallel agent sessions** — Run multiple Claude Code or Codex instances side by side (Session → Agent for New Sessions)
- **Git worktree isolation** — Each session gets its own worktree branch
- **Live session status** — Real-time thinking/generating/idle/needs-attention states. Opt in to Claude Code hooks (Settings) for exact events straight from Claude Code, with status-file and PTY analysis as the fallback
- **Session cards** — Visual dashboard showing each session's status, model, and cost
- **Cost tracking** — Reads the agent's JSONL session files (Claude transcripts, Codex rollouts) for real token/cost data
- **Project management** — Persistent project list with expandable worktree trees
- **Changed files** — Git diff view showing modified/added/deleted files
- **Watchdogs** — Semi-autonomous monitors that auto-respond to session events
- **Code editor** — Built-in file inspector with syntax highlighting (Cmd+E)
- **Configurable toolkit** — One-click commands (test, build, lint) with output popovers
- **Voice transcription** — On-device speech-to-text via Apple Speech (Cmd+Shift+V)
- **Quick terminal** — Floating per-session shell (Cmd+`) with tabs and tmux-style recursive splits
- **Dashboard** — Full-screen session overview (Cmd+D) with Board, Grid, Summary, and Graph modes
- **Graph view** — Live canvas of one session and the sub-agents its harness spawned, grouped by dispatching skill; click an agent to open its transcript (see [docs/graph-engineering.md](docs/graph-engineering.md))
- **Session persistence** — Restore sessions across app restarts
- **Keyboard shortcuts** — Cmd+T/W/1-9/D/N/O/E/` and more

## Requirements

- macOS 14.0+
- Swift 5.9+
- [Claude Code](https://claude.ai/claude-code) and/or [Codex CLI](https://developers.openai.com/codex/cli) installed

## Build & Run

```bash
swift build
.build/debug/DraftFrame
```

## Packaging

See [DEVELOPMENT.md](DEVELOPMENT.md) for DMG packaging, signing, and notarization instructions.

## Keyboard Shortcuts

| Shortcut | Action |
|----------|--------|
| Cmd+T | New session |
| Cmd+W | Close session |
| Cmd+1-9 | Switch to session N |
| Cmd+Shift+[ / Cmd+Shift+] | Switch to the previous / next session |
| Cmd+D | Toggle dashboard |
| Cmd+E | Toggle code editor |
| Cmd+N | New session with worktree |
| Cmd+O | Open project |
| Cmd+Shift+V | Voice input |
| Cmd+F | Find in the focused terminal (Cmd+G / Cmd+Shift+G for next / previous match) |
| Cmd+` | Toggle quick terminal (floating shell in the session's worktree) |

### Quick Terminal

Each session's quick terminal supports multiple terminals: tabs, plus recursive splits within each tab. Tabs are numbered by position and renumber as they close, always matching Option+1-9. Session tabs and cards in the main window show their Cmd+1-9 number the same way.

These shortcuts are active while the quick terminal is focused:

| Shortcut | Action |
|----------|--------|
| Option+T | New tab |
| Option+D | Split focused pane side-by-side |
| Option+Shift+D | Split focused pane stacked |
| Option+W | Close focused pane |
| Option+Shift+W | Close tab |
| Option+1-9 | Jump to tab N |

The focused pane carries a light accent outline when a tab is split; click any pane to move focus.

## Architecture

Clean Swift Package Manager project using [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) for terminal emulation. No Xcode project needed — just `swift build`. See [DEVELOPMENT.md](DEVELOPMENT.md) for project structure and developer docs.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for guidelines.

## License

[MIT](LICENSE)
