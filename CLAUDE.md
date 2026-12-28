# Claude Code / Claude Desktop Guide — PERIL!

See [AGENTS.md](AGENTS.md) for signed downloads, local builds, packaged-app testing, and releases. To control a running game from Claude, follow the [Local MCP setup](README.md#local-mcp-server-setup-control-peril-from-an-ai-agent).

## Before Cloning (Fresh Mac Check)
macOS ships `/usr/bin/git` and `/usr/bin/swift` shims even when Xcode Command Line Tools aren't installed. Always check first:
```bash
xcode-select -p && xcrun --find swift
```
If that fails, run `xcode-select --install` to open Apple's installer popup, ask the user to click **Install** (~2–5 minutes, full Xcode is NOT required), and wait for them to confirm before running the install below.

## One-command build and install

Requires macOS 14 or newer and Swift 6.0 or newer.

```bash
./scripts/install.sh --test --open
```
