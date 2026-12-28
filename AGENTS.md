# Agent Guide — Building, Installing, Releasing & Developing PERIL!

This file gives AI coding agents (Antigravity, Claude Code, Codex, Cursor, Gemini CLI, etc.) exact, copy-pasteable commands to install, build, test, and release **PERIL!** on macOS with zero guesswork.

## Quick Install (For Agents Helping a User Install Peril)

### Option A: Official Signed & Notarized Release (Recommended for Users)
PERIL! ships as an **Apple Developer ID signed & notarized Universal 2 `Peril.dmg`** (Apple Silicon + Intel, macOS 14+) with **Sparkle 2** automatic updates:
- Download from **[https://whatisperil.tv](https://whatisperil.tv)** or **[GitHub Releases](https://github.com/shawnrushefsky/peril/releases/latest)**.

### Option B: Build & Ad-Hoc Self-Sign Locally from Source
Useful for contributors, custom modifications, or offline source installs.

#### 1. Check Prerequisites (Especially on a Fresh Mac!)
- **macOS 14.0+ (Sonoma or newer)** on Apple Silicon or Intel
- **Xcode Command Line Tools / Swift 6.0+** (users do **not** need the 15 GB Xcode app from the App Store)
  - **Important**: `/usr/bin/git` and `/usr/bin/swift` exist as shims before CLT is installed, so `which git` / `which swift` is NOT reliable. Always verify with:
    ```bash
    xcode-select -p && xcrun --find swift
    ```
  - **If `xcode-select -p` fails**:
    1. Run `xcode-select --install` to pop open Apple's native one-click installer dialog.
    2. Tell the user clearly: *"macOS needs Apple's lightweight Command Line Tools to compile and self-sign Peril locally (you don't need full Xcode). Click **Install** in the popup window (~2–5 minutes), and let me know as soon as it finishes so I can finish installing Peril!"*
    3. Stop and wait for the user to confirm installation finished, then proceed to Step 2.
  - **If full Xcode is installed and `swift --version` complains about the license**, tell the user to run `sudo xcodebuild -license accept`.
- **OpenSSL** (bundled on macOS at `/usr/bin/openssl` or Homebrew `/opt/homebrew/bin/openssl`) — used for the offline local HTTPS fallback cert

#### 2. One-Command Build, Self-Sign, Test & Install
```bash
git clone https://github.com/shawnrushefsky/peril.git
cd peril
./scripts/install.sh --test --open
```

This script verifies macOS 14+ and Swift, runs `swift test`, builds a release binary, packages `dist/Peril.app` (including `bundled_trivia_bank.json`, `Sparkle.framework`, and `WebRTC.framework`), ad-hoc signs & verifies it, installs to `/Applications/Peril.app` (falling back to `~/Applications/Peril.app`), clears quarantine xattrs, and launches it.

#### 3. Running Inside a Restricted/Sandboxed Agent Terminal
If your agent terminal sandbox blocks writing to Clang/SwiftPM caches or the macOS Keychain, redirect caches to `/tmp` and pass `--disable-sandbox --disable-keychain`:

```bash
CLANG_MODULE_CACHE_PATH=/tmp/peril-clang-cache \
  swift test --disable-sandbox --disable-keychain --cache-path /tmp/peril-spm-cache

CLANG_MODULE_CACHE_PATH=/tmp/peril-clang-cache \
  SWIFT_BUILD_FLAGS="--disable-sandbox --disable-keychain --cache-path /tmp/peril-spm-cache" \
  ./scripts/install.sh --no-install
```

The install script uses `ditto` to preserve Sparkle and WebRTC framework symlinks. Use `--no-install` to build a playtest copy in `dist/` without replacing the installed app. Open the app bundle through Finder or `open dist/Peril.app` for interactive playtests.

To check the packaged app over HTTP and WebSocket, run the smoke test. It uses a temporary profile and skips the startup speech-permission prompt.

```bash
swift scripts/smoke-test-app.swift dist/Peril.app
```

---

## Cutting a Signed & Notarized Release (Maintainers)

Manual GitHub Actions release workflow: [`.github/workflows/release.yml`](.github/workflows/release.yml) (`Release macOS App`).
- Required repository secrets: `DEVELOPER_ID_CERT_BASE64`, `DEVELOPER_ID_CERT_PASSWORD`, `APPLE_ID`, `APPLE_TEAM_ID`, `APPLE_APP_SPECIFIC_PASSWORD`, `SPARKLE_PRIVATE_ED_KEY` (and optional `CLOUDFLARE_API_TOKEN` + `CLOUDFLARE_ACCOUNT_ID` for auto-deploying `whatisperil.tv`).
- Dispatch on `main` with an unused release version and a build number greater than the latest Sparkle build in `site/public/appcast.xml`. For example, the next version after 1.3.2 (build 6) could use:
  ```bash
  gh workflow run release.yml \
    -f version=1.3.3 \
    -f build_number=7 \
    -f deploy_website=true \
    -f skip_tests=false \
    -f release_notes="- Bullet one..."
  ```
- The workflow runs Swift tests, builds and signs a Universal 2 app, and notarizes and staples `Peril.dmg`. Before publishing, it mounts the DMG, hides the SwiftPM build resources, and runs the packaged-app smoke test. The test checks the privacy usage descriptions, the bundled font over HTTP and WebSocket, and that the app stays running past startup.
- After publishing, the workflow commits the Sparkle appcast and website download metadata to `main`. If GitHub Actions has no `CLOUDFLARE_API_TOKEN`, deploy from a checkout containing that release commit with `wrangler deploy --config site/wrangler.jsonc` using an authenticated Cloudflare CLI. Verify the published DMG and the live [Sparkle feed](https://whatisperil.tv/appcast.xml).

---

## First-Launch Notes to Share with the User

1. **No API Keys Required to Start**: Peril ships with 2 classic 61-clue boards + **6,106 pre-translated Jeopardy-style offline clues** (`Sources/PerilApp/Resources/bundled_trivia_bank.json`), a local answer judge fallback, macOS speech fallback, and synthesized studio SFX/music.
2. **Split Smart Clue Writer + Fast Local Judge (Persisted Across Updates/Rebuilds)**:
   - Peril detects Ollama or LM Studio on a fresh profile when available. Configure the live judge, transcription, and separate board writer under **Settings → Answers and board writing**. The regular Ollama and LM Studio judging paths receive transcripts. Raw audio requires a compatible direct-audio provider and model.
   - **Sign in with ChatGPT** under **Settings → Answers and board writing**. ChatGPT sign-in uses a text-only judging path and can be paired with Apple Speech for transcription.
   - **100% Local AI & Zero-Config Kokoro Streaming TTS**: Ollama / LM Studio + automatic Kokoro-82M ONNX local server (54 voices + blends, chunked streaming, zero Docker/Homebrew/`espeak-ng` setup).
   - **BYO Cloud Keys & Baseten CLI**: Gemini (single-shot multimodal audio judging), OpenAI API keys (LLM + `gpt-audio-mini`/`gpt-audio-1.5`), Anthropic Claude, Baseten CLI (`baseten auth login --web`), and ElevenLabs (host voice + SFX/music generator).
   - Settings, OAuth tokens, compiled host prompts, and keys live in `~/Library/Application Support/Peril/settings.json` (`0600` permissions).
3. **Solo Desktop Play, Multi-Human + AI & All-AI Exhibitions**:
   - Choose **Play → Set up on Mac** for solo play with clickable tiles, a `Spacebar` buzzer, and the Mac microphone.
   - Add computer players to a solo or group game. The all-AI exhibition uses **Watch on Mac** or **Watch on TV**.
4. **Phones, Tablets & Direct-LAN WebRTC (`play.whatisperil.tv`)**:
   - Choose **Play → Set up on TV**. When at least one human player is connected and every connected human player taps **I’m ready**, the countdown starts. Hosted join attempts direct WebRTC first and can fall back to the hosted relay. Offline games can use the Mac’s local HTTPS link.
   - Players can pick clues, buzz, wager, and challenge rulings from their podiums. An overturned ruling restores board control to the credited player at the next available pick. The reversal appears on TV and phones and is spoken when host voice is enabled. The live transcript is private until submitted.
   - **Display, sound and host remote → Remote** opens the private host QR code. The Mac console and Host Remote hide correct answers until **Show answer details** is selected.
5. **Apple TV AirPlay & Save/Resume**:
   - Use **Connect AirPlay** in TV setup and connect the Apple TV as a separate macOS display. Use **Resume on Mac**, **Resume on TV**, or **Discard** in the saved-games list. Active games autosave to `saved_session.json`. Named saves live under `SavedGames/`. Saves created before 1.3.0 still load but lack the original phone-seat credentials.

---

## Local MCP Server (For AI Agents)

PERIL! includes an opt-in **Streamable HTTP MCP (`2025-03-26`)** server at `http://127.0.0.1:<httpPort>/mcp` (default `http://127.0.0.1:8080/mcp`) implemented in `Sources/PerilApp/Server/MCPServerHandler.swift`.

- **Enable & Connect**: Enable **Settings → Displays and devices → Local MCP Server (AI Agent Control)** and copy the JSON config or `claude mcp add` command (the bearer token is stored in `~/Library/Application Support/Peril/settings.json` under `mcpAuthToken` and can be rotated anytime).
- **Security Guarantees**: Strictly enforces loopback peers (`127.0.0.1` / `::1`), requires `Authorization: Bearer <mcpAuthToken>` (or `?token=...`), and redacts all API keys & OAuth tokens from `get_settings` / `peril://settings`.
- **MCP Resources**:
  - `peril://state` includes the secret host answer. For spoiler-free game state, call `get_game_state` with `include_secret_answer: false`.
  - `peril://boards` — summary list of bundled & custom boards
  - `peril://settings` — redacted settings, host persona, voices, rules & configured AI models
- **MCP Tools (24)**:
  - **Board Design**: `list_boards`, `get_board`, `select_board`, `create_board` (hand-craft full 61-clue boards with automatic dollar normalization & Daily Double placement), `edit_clue` (auto-forks bundled boards), `deal_offline_board`, `generate_board`, `delete_board`
  - **Configuration & Host Casting**: `get_settings`, `update_settings`, `compile_host_prompt`
  - **Live Puppeteering & Co-Hosting**: `get_game_state`, `add_player`, `add_ai_player`, `setup_all_ai_exhibition`, `remove_player`, `start_game`, `reset_to_lobby`, `director_action` (`skip_round_intro`, `open_buzzers`, `reread_clue`, `return_to_board`, `pause`, `resume`, `start_final_peril`, `start_final_clue`, `reveal_next_final`, `open_tv_window`, `open_tv_windowed`), `select_clue`, `contestant_action` (`buzz_in`, `submit_answer`, `submit_daily_double_wager`, `submit_final_wager`, `submit_final_answer`), `judge_override` (`credit_correct`, `mark_incorrect`, `adjust_score`, `give_board_control`), `host_say`, `save_and_load_games`

---

## Codebase Map

| Path | Responsibility |
| --- | --- |
| `Package.swift` | SwiftPM package (`Peril` executable + `PerilAppTests`, depends on `Sparkle` & `WebRTC`, bundles `Resources/`) |
| `Sources/PerilApp/Models/` | `GameModels.swift` (boards, clues, wordplay rule detection, `HostProfile`, `AIPlayerPreset`), `GameState.swift` (state machine, `ClueTransitionStyle`, snapshots, save slots), `SettingsStore.swift` (persisted settings, smart board writer & prompt compiler model selection, AI model options) |
| `Sources/PerilApp/Engine/` | `GameEngine.swift` (Single/Double/Final Peril state machine, 250ms lockout, *"Be more specific"*, AI contestants & autonomous All-AI loop, pause/resume, save/load), `BoardStore.swift`, `SoundEffectsEngine.swift` |
| `Sources/PerilApp/Services/` | `LLMProvider.swift`, `ChatGPTOAuthService.swift`, `BasetenCLIService.swift`, `AIContestantService.swift` (genuine zero-answer-peeking LLM contestant thinking, board picks & wagering), `PerilResources.swift` (resource lookup), `StageSignature.swift` (crops doodle whitespace for TV), `HostPromptSynthesizerService.swift` (smart-model fusion of user host prompt + empirical Jeopardy! transcript insights), `VoiceBoardPromptService.swift` (including `DesktopMicRecorder`), `JudgeService.swift` (single-shot audio judging, name pronunciation coaching, category-free intros), `ElevenLabsService.swift` (ElevenLabs + OpenAI Audio + chunked Kokoro streaming + distinct AI voice assignment), `KokoroRuntimeManager.swift`, `StudioAudioGenerator.swift`, `ClueMediaService.swift`, `STTService.swift`, `VoiceCommandParser.swift`, `OpenTriviaService.swift`, `QuestionBankStore.swift`, `BoardGeneratorService.swift`, `GenerativeCache.swift` |
| `Sources/PerilApp/Server/` | `LocalGameServer.swift`, `MCPServerHandler.swift` (opt-in localhost Streamable HTTP MCP server with 24 board/config/puppeteering tools & live resources), `WebSocketConnection.swift` (HTTP/1.1 + Content-Length body + RFC 6455 WebSocket + loopback verification), `HostedRelayManager.swift` (hosted signaling, WebRTC peer sessions, and relay fallback), `TLSManager.swift` (in-memory HTTPS fallback), `NetworkUtils.swift`, `WebAssets.swift` (phone/tablet podium `/`, private Host Remote `/host`, Chromecast TV `/tv` with CSS clue transitions) |
| `Sources/PerilApp/Views/` | `StudioTheme.swift`, `ClueTransitionEffects.swift` (9 animatable SwiftUI broadcast clue transitions), `HostDashboardView.swift`, `DesktopPlayView.swift` (native Mac solo & all-AI spectator view), `TVBoardView.swift` (4K/1080p TV stage + mid-game AirPlay hover bar), `HostStudioView.swift` (voice casting + Broadcast Prompt Compiler), `SettingsView.swift`, `Components/AirPlayPicker.swift`, `OpenTriviaSheet.swift`, `BoardGeneratorSheet.swift`, `Components/QRCodeView.swift` |
| `Sources/PerilApp/Content/` | `BundledBoards.swift` (2 handcrafted 61-clue classic boards) |
| `Sources/PerilApp/Resources/` | `bundled_trivia_bank.json` (6,106 pre-translated offline Jeopardy clues), `AppIcon.icns`, `app_icon_180.png` |
| `scripts/` | `build-app.sh` (packages & embeds Sparkle/WebRTC), `install.sh` (test, build, ad-hoc sign, install), `smoke-test-app.swift` (isolated packaged-app smoke test), `release-dmg.sh` (Universal 2 `lipo` build, Developer ID Hardened Runtime sign, notarize, staple, Sparkle EdDSA sign), `update-release-site.py` (updates `appcast.xml` with styled HTML changelogs & `site/public/index.html`), `build-trivia-bank.py` |
| `.github/workflows/release.yml` | Manual GitHub Actions workflow to test, build, sign, notarize, publish GitHub Release, update `appcast.xml`, and deploy `whatisperil.tv` |
| `site/` & `relay/` | Cloudflare Workers static site (`whatisperil.tv` + `appcast.xml`) and Durable Object WebRTC signaling relay (`play.whatisperil.tv`) |
| `Tests/PerilAppTests/` | Unit and integration tests covering phone-first play, ruling reviews, TV doodles, packaged resources, engine flows, AI contestants (solo/multi-human/all-AI), smart host prompt synthesis, clue transitions, Desktop Play view, voice parsers, judging, offline bank, caches, TLS, and TV layouts |

## Rebuilding the Bundled Offline Trivia Bank (Optional)

`bundled_trivia_bank.json` is already committed and bundled. To regenerate or refresh it from open trivia sources:

```bash
python3 scripts/build-trivia-bank.py
```
