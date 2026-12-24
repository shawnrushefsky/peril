# Agent Guide — Building, Installing & Developing PERIL!

This file gives AI coding agents (Antigravity, Claude Code, Codex, Cursor, Gemini CLI, etc.) exact, copy-pasteable commands to build, self-sign, test, and install **PERIL!** on a user's Mac with zero manual guesswork.

## Quick Install (For Agents Helping a User Install Peril)

Because Peril is distributed as open-source Swift without an Apple Developer notarization signature, it is compiled and **ad-hoc self-signed locally** (`codesign --force --deep --sign -`).

### 1. Check Prerequisites
- **macOS 14.0+ (Sonoma or newer)** on Apple Silicon or Intel
- **Xcode Command Line Tools / Swift 6.0+**: check with `swift --version` (if missing, instruct the user to run `xcode-select --install`)
- **OpenSSL** (bundled on macOS at `/usr/bin/openssl` or Homebrew `/opt/homebrew/bin/openssl`) — used at runtime to generate a local self-signed HTTPS cert for Wi-Fi phone microphones

### 2. One-Command Build, Self-Sign, Test & Install
```bash
git clone https://github.com/shawnrushefsky/peril.git
cd peril
chmod +x scripts/install.sh scripts/build-app.sh
./scripts/install.sh --test --open
```

This script:
1. Verifies macOS 14+ and Swift toolchain availability.
2. Runs the full unit test suite (`swift test`).
3. Builds a release binary (`swift build -c release`), packages `dist/Peril.app` (including `bundled_trivia_bank.json`), and ad-hoc signs it with `codesign --force --deep --sign -`.
4. Verifies the bundle signature (`codesign --verify --deep --strict`).
5. Installs to `/Applications/Peril.app` (automatically falling back to `~/Applications/Peril.app` if `/Applications` is not writable), clears quarantine xattrs (`xattr -cr`), and opens the app.

### 3. Running Inside a Restricted/Sandboxed Agent Terminal
If your agent terminal sandbox blocks writing to `/var/folders/.../C/clang/ModuleCache` or `~/Library/org.swift.swiftpm`, redirect SwiftPM and Clang caches into `/tmp`:

```bash
CLANG_MODULE_CACHE_PATH=/tmp/peril-clang-cache \
  swift test --disable-sandbox --cache-path /tmp/peril-spm-cache

CLANG_MODULE_CACHE_PATH=/tmp/peril-clang-cache \
  SWIFT_BUILD_FLAGS="--disable-sandbox --cache-path /tmp/peril-spm-cache" \
  ./scripts/install.sh --no-install
```

Then copy `dist/Peril.app` to `/Applications/Peril.app` (or `~/Applications/Peril.app`) and run `open /Applications/Peril.app`.

---

## First-Launch Notes to Share with the User

1. **No API Keys Required to Start**: Peril ships with 2 classic 61-clue boards + **6,106 pre-translated Jeopardy-style offline clues** (`Sources/PerilApp/Resources/bundled_trivia_bank.json`), a local answer judge fallback, macOS speech fallback, and synthesized studio SFX/music.
2. **Optional BYO API Keys (Persisted Across Rebuilds)**:
   - Open **Settings** (or **Host Studio**) inside Peril to add keys for **Google Gemini** (`gemini-helium` / `gemini-4-neon`), **OpenAI**, **Anthropic**, **Baseten / Custom OpenAI-compatible**, and **ElevenLabs** (host voice + Jeopardy studio SFX/music generator).
   - Settings & keys are stored in `~/Library/Application Support/Peril/settings.json` (`0600` owner-only permissions), so rebuilding or reinstalling `Peril.app` preserves all credentials, caches, custom boards, and audio packs.
3. **macOS Local Network Permission**: On first launch, macOS will ask to allow Peril to find/communicate with devices on the local network. Click **Allow** so phones can connect over Wi-Fi.
4. **Phone Microphone HTTPS Trust**: Mobile Safari/Chrome require HTTPS for `getUserMedia` on LAN IPs. Peril generates an in-memory self-signed TLS identity (`kSecImportToMemoryOnly: true` on macOS 15+, so it never prompts for the macOS login keychain!). On each phone's first scan, tap **Show Details → Visit This Website** (Safari) or **Advanced → Proceed** (Chrome) once.
5. **Apple TV AirPlay**: Connect Apple TV via macOS Control Center → **Screen Mirroring → Use as Separate Display**, then in Peril click **Launch TV → Full-Screen on \<Apple TV\>** and select the Apple TV in the top bar's **AirPlay** audio picker. (Press `Esc` on the TV window to exit.)

---

## Codebase Map

| Path | Responsibility |
| --- | --- |
| `Package.swift` | SwiftPM package (`Peril` executable + `PerilAppTests`, bundles `Resources/bundled_trivia_bank.json`) |
| `Sources/PerilApp/Models/` | `GameModels.swift` (boards, clues, wordplay rule detection, `HostProfile`), `GameState.swift`, `SettingsStore.swift` |
| `Sources/PerilApp/Engine/` | `GameEngine.swift` (Single/Double/Final Peril state machine, 250ms lockout, *"Be more specific"* follow-up), `BoardStore.swift`, `SoundEffectsEngine.swift` |
| `Sources/PerilApp/Services/` | `LLMProvider.swift` (Gemini/OpenAI/Anthropic/Baseten), `JudgeService.swift` (single-shot Gemini audio + Jeopardy tidbits), `ElevenLabsService.swift` (TTS + lazy disk cache + voice previews), `StudioAudioGenerator.swift` (ElevenLabs SFX & Music pack), `STTService.swift`, `VoiceCommandParser.swift`, `OpenTriviaService.swift`, `QuestionBankStore.swift`, `BoardGeneratorService.swift`, `GenerativeCache.swift` |
| `Sources/PerilApp/Server/` | `LocalGameServer.swift`, `WebSocketConnection.swift`, `TLSManager.swift` (in-memory HTTPS), `NetworkUtils.swift`, `WebAssets.swift` (phone buzzer/podium web app + `/tv` Chromecast route) |
| `Sources/PerilApp/Views/` | `StudioTheme.swift`, `HostDashboardView.swift`, `TVBoardView.swift`, `HostStudioView.swift`, `SettingsView.swift`, `AirPlayPicker.swift`, `OpenTriviaSheet.swift`, `BoardGeneratorSheet.swift`, `QRCodeView.swift` |
| `Sources/PerilApp/Content/` | `BundledBoards.swift` (2 handcrafted 61-clue classic boards) |
| `Sources/PerilApp/Resources/` | `bundled_trivia_bank.json` (6,106 pre-translated offline Jeopardy clues) |
| `scripts/build-app.sh` | Builds release binary, assembles `dist/Peril.app`, copies bundled resources, and ad-hoc signs |
| `scripts/install.sh` | End-to-end check, optional test, build, verify signature, and install to `/Applications/Peril.app` |
| `scripts/build-trivia-bank.py` | Rebuilds `bundled_trivia_bank.json` from OpenTriviaQA (CC BY-SA 4.0) & The Trivia API |
| `Tests/PerilAppTests/` | Unit tests covering boards, voice parsers, Jeopardy clue conversion, judging, offline bank, caches, TLS, and 1080p TV layout |

## Rebuilding the Bundled Offline Trivia Bank (Optional)

`bundled_trivia_bank.json` is already committed and bundled. To regenerate or refresh it from open trivia sources:

```bash
python3 scripts/build-trivia-bank.py
```
