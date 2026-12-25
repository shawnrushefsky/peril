# Agent Guide — Building, Installing & Developing PERIL!

This file gives AI coding agents (Antigravity, Claude Code, Codex, Cursor, Gemini CLI, etc.) exact, copy-pasteable commands to build, self-sign, test, and install **PERIL!** on a user's Mac with zero manual guesswork.

## Quick Install (For Agents Helping a User Install Peril)

Because Peril is distributed as open-source Swift without an Apple Developer notarization signature, it is compiled and **ad-hoc self-signed locally** (`codesign --force --deep --sign -`).

### 1. Check Prerequisites (Especially on a Fresh Mac!)
- **macOS 14.0+ (Sonoma or newer)** on Apple Silicon or Intel
- **Xcode Command Line Tools / Swift 6.0+** (only the lightweight CLT — users do **not** need the 15 GB Xcode app from the App Store)
  - **Important**: On macOS, `/usr/bin/git` and `/usr/bin/swift` exist as shims even before Command Line Tools are installed, so `which git` / `which swift` is NOT reliable. Always verify with:
    ```bash
    xcode-select -p && xcrun --find swift
    ```
  - **If `xcode-select -p` fails (fresh Mac without developer tools)**:
    1. Run `xcode-select --install` to pop open Apple's native one-click installer dialog.
    2. Tell the user clearly: *"macOS needs Apple's lightweight Command Line Tools to compile and self-sign Peril locally (you don't need full Xcode). Click **Install** in the popup window (~2–5 minutes), and let me know as soon as it finishes so I can finish installing Peril!"*
    3. Stop and wait for the user to confirm installation finished (the dialog requires a human click), then proceed to Step 2.
  - **If full Xcode is installed and `swift --version` complains about the license**, tell the user to run `sudo xcodebuild -license accept`.
- **OpenSSL** (bundled on macOS at `/usr/bin/openssl` or Homebrew `/opt/homebrew/bin/openssl`) — used at runtime to generate a local self-signed HTTPS cert for Wi-Fi phone microphones

### 2. One-Command Build, Self-Sign, Test & Install
```bash
git clone https://github.com/shawnrushefsky/peril.git
cd peril
./scripts/install.sh --test --open
```

*(If `git` isn't available yet, you can also download the source tarball with built-in macOS tools: `curl -L https://github.com/shawnrushefsky/peril/archive/refs/heads/main.tar.gz | tar -xz && cd peril-main` — though `swift` still requires Step 1.)*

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
2. **Easy Zero-Key AI, Local AI, or BYO Cloud Keys (Persisted Across Rebuilds)**:
   - **Sign in with ChatGPT (No API Key!)**: Open **Settings → AI Judge & STT → ChatGPT** and click **Sign in with ChatGPT** to connect an existing ChatGPT Plus, Pro, Go, or Business plan via OAuth 2.0 + PKCE (`GPT-6 Luna`, `GPT-6 Sol`, `GPT-6.3 Astra` over the OpenAI Responses API). Note: ChatGPT plan OAuth powers LLM judging & board generation only (not audio/TTS), so pair it with **Apple On-Device Speech** for STT and **Kokoro Local**, **macOS Speech**, or **ElevenLabs** for host voice.
   - **100% Local AI & Automatic Local TTS (Zero API Keys)**: Connect **Ollama** or **LM Studio** locally (live server & hardware-aware Qwen 4 / Qwen model auto-detection) plus **Kokoro Local TTS** — selecting **Kokoro** in Host Studio automatically downloads and launches Peril's managed Kokoro-82M ONNX server (54 voices + blends, zero Docker/Homebrew/`espeak-ng` setup; automatically reuses an existing Kokoro-FastAPI `:8880` or MLX-Audio `:8000` server if already running).
   - **BYO Cloud Keys & Baseten CLI**: Also supports **Google Gemini** (`gemini-helium` / `gemini-4-neon` with single-shot multimodal audio judging), **OpenAI API keys** (LLM + `gpt-audio-mini` / `gpt-audio-1.5` persona-steered host voices), **Anthropic Claude**, **Baseten CLI (`baseten`)** (one-click **Install via Homebrew** + `baseten auth login --web` browser login + zero-key `baseten model-api list/predict` inference + single-shot `audio_url` judging on `meta-models/muse-spark-open`, plus legacy `~/.trussrc` auto-import), and **ElevenLabs** (host voice + Jeopardy studio SFX/music generator).
   - Settings, OAuth tokens & keys are stored in `~/Library/Application Support/Peril/settings.json` (`0600` owner-only permissions), so rebuilding or reinstalling `Peril.app` preserves all credentials, caches, custom boards, and audio packs.
3. **macOS Local Network Permission**: On first launch, macOS will ask to allow Peril to find/communicate with devices on the local network. Click **Allow** so phones and iPads can connect over Wi-Fi.
4. **Phone & iPad Microphone HTTPS Trust + Couch Host Remote**: Mobile Safari/Chrome require HTTPS for `getUserMedia` on LAN IPs. Peril generates an in-memory self-signed TLS identity (`kSecImportToMemoryOnly: true` on macOS 15+, so it never prompts for the macOS login keychain!). On each phone or iPad's first scan, tap **Show Details → Visit This Website** (Safari) or **Advanced → Proceed** (Chrome) once. The player podium (`/`) adapts automatically for **iPad portrait & landscape** (2-/3-column board grid, side-by-side clue monitor + buzzer, Apple Pencil signature pad, Spacebar buzz-in on Magic Keyboard), and the Mac toolbar's **Remote** QR code unlocks a private spoiler-safe **Host Remote (`/host`)** on any phone or iPad.
5. **Apple TV AirPlay**: Connect Apple TV via macOS Control Center → **Screen Mirroring → Use as Separate Display**, then in Peril click **Launch TV → Full-Screen on \<Apple TV\>** and select the Apple TV in the top bar's **AirPlay** audio picker. (Press `Esc` on the TV window to exit.)

---

## Codebase Map

| Path | Responsibility |
| --- | --- |
| `Package.swift` | SwiftPM package (`Peril` executable + `PerilAppTests`, bundles `Resources/bundled_trivia_bank.json`) |
| `Sources/PerilApp/Models/` | `GameModels.swift` (boards, clues, wordplay rule detection, `HostProfile`), `GameState.swift`, `SettingsStore.swift` |
| `Sources/PerilApp/Engine/` | `GameEngine.swift` (Single/Double/Final Peril state machine, 250ms lockout, *"Be more specific"* follow-up), `BoardStore.swift`, `SoundEffectsEngine.swift` |
| `Sources/PerilApp/Services/` | `LLMProvider.swift` (Gemini/ChatGPT Responses API/OpenAI/Anthropic/Ollama/LM Studio/Baseten), `ChatGPTOAuthService.swift` (Sign in with ChatGPT OAuth 2.0 + PKCE + Dynamic Client Registration & token refresh), `BasetenCLIService.swift` (Homebrew `baseten` CLI installer, `baseten auth login --web`, and `baseten model-api` discovery/inference wrapper), `VoiceBoardPromptService.swift` (natural-language spoken board prompt parser + native Mac `AVAudioEngine` mic recorder), `JudgeService.swift` (single-shot Gemini/Baseten audio + Jeopardy tidbits), `ElevenLabsService.swift` (ElevenLabs + OpenAI Audio + Kokoro Local TTS + lazy disk cache + voice previews), `KokoroRuntimeManager.swift` (automatic zero-config Kokoro-82M ONNX installer, model downloader & managed local HTTP server), `StudioAudioGenerator.swift` (ElevenLabs SFX & Music pack), `ClueMediaService.swift` (Wikipedia photo clues + musical clues), `STTService.swift`, `VoiceCommandParser.swift`, `OpenTriviaService.swift`, `QuestionBankStore.swift`, `BoardGeneratorService.swift` (single boards + themed multi-game series), `GenerativeCache.swift` |
| `Sources/PerilApp/Server/` | `LocalGameServer.swift`, `WebSocketConnection.swift`, `TLSManager.swift` (in-memory HTTPS), `NetworkUtils.swift`, `WebAssets.swift` (responsive phone/iPad podium web app, `/host` private couch remote + `/tv` Chromecast route) |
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
