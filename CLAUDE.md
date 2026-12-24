# Claude Code / Claude Desktop Guide — PERIL!

See [AGENTS.md](AGENTS.md) for complete build, self-signing, test, and install instructions.

## Before Cloning (Fresh Mac Check)
macOS ships `/usr/bin/git` and `/usr/bin/swift` shims even when Xcode Command Line Tools aren't installed. Always check first:
```bash
xcode-select -p && xcrun --find swift
```
If that fails, run `xcode-select --install` to open Apple's installer popup, ask the user to click **Install** (~2–5 minutes, full Xcode is NOT required), and wait for them to confirm before running the install below.

## One-Command Build, Self-Sign & Install (macOS 14+)
```bash
./scripts/install.sh --test --open
```
