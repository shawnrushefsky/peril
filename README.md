# PERIL! — Native macOS *Jeopardy!*-Style Trivia Game

**PERIL!** is a native SwiftUI macOS trivia game built as a loving homage to *Jeopardy!* — play solo right on your Mac, host a living-room game on **Apple TV AirPlay** (or **Chromecast**) with phones and tablets as handheld buzzers, mix human players with **AI contestants**, or watch an **All-AI Exhibition** match.

<p align="center">
  <img src="docs/screenshots/tv-board.png" alt="PERIL! Apple TV 4K Stage Board" width="100%" />
</p>

---

## Download & Install

### Direct Download (Recommended — Signed & Notarized)
Download the latest Universal 2 (`Apple Silicon` + `Intel`, **macOS 14+**) disk image from **[whatisperil.tv](https://whatisperil.tv)** or **[GitHub Releases](https://github.com/shawnrushefsky/peril/releases/latest)**:

1. Open `Peril.dmg` and drag **Peril** into **Applications**.
2. Launch **Peril** — Apple Developer ID signed & notarized, with automatic in-app updates (and release changelogs) powered by **Sparkle 2**.

### Build & Self-Sign from Source (Developers)
Requires **macOS 14+** and Xcode Command Line Tools (no full Xcode needed):

```bash
git clone https://github.com/shawnrushefsky/peril.git
cd peril
./scripts/install.sh --test --open
```

This checks prerequisites, runs the unit test suite (`swift test`), compiles a release `Peril.app`, ad-hoc signs it, installs to `/Applications/Peril.app` (or `~/Applications/Peril.app`), and opens the app.

### Install with an AI Coding Agent
Tell your coding agent (Antigravity, Claude Code, Codex, Cursor, Gemini CLI):
> Install `https://github.com/shawnrushefsky/peril`

See [AGENTS.md](AGENTS.md) for sandbox-safe build flags, release pipeline instructions, and the full codebase map.

---

## Screenshots

| Live TV Clue & Buzzer Status | Mac Host Console |
| :---: | :---: |
| ![TV stage with a live clue and the player answering](docs/screenshots/tv-clue-live.png) | ![Mac Host Broadcast Dashboard](docs/screenshots/host-dashboard.png) |

| Host Casting Studio & Smart Prompt Compiler | Custom Board Generator (Hybrid, Bank, Full AI & Truly Random) |
| :---: | :---: |
| ![Host Casting Studio](docs/screenshots/host-studio.png) | ![Custom Board Generator](docs/screenshots/board-generator.png) |

| Phone Podium | Ruling Review | Host Remote |
| :---: | :---: | :---: |
| ![Phone podium and buzzer](docs/screenshots/mobile-buzzer.png) | ![Correcting an answer transcript for review](docs/screenshots/mobile-ruling-review.png) | ![Host remote with a pending review](docs/screenshots/mobile-host-remote.png) |

---

## Highlights

- **Play Solo on Mac, Couch Multiplayer, or All-AI Exhibitions**
  - **Native Desktop Play Mode (`DesktopPlayView`)**: Play directly on your Mac with zero TV or phones needed — spoiler-free full-window 6×5 board with clickable dollar tiles, `Spacebar` buzzer (with authentic 250ms early-buzz lockout), auto-arming Mac microphone with live level meter and typed fallback, plus Daily Double and Final Peril wagering right in the dock.
  - **Real, Uncrippled AI Contestants**: Add AI opponents to solo games, multi-human group games (up to `maxPlayers`, default 6), or launch a 100% autonomous **All-AI Exhibition** (0 humans) and watch different models battle through Single, Double, and Final Peril. Each AI uses a real configured model (Ollama, LM Studio, Claude, OpenAI/ChatGPT, Gemini, or Baseten) with zero answer peeking, distinct spoken voices separate from the host, fair confidence-weighted buzzer timing, and strategy informed by real *Jeopardy!* Daily Double placement and wagering math.
- **Primetime TV Stage, Classic Clue Transitions & Phone/Tablet Podiums**
  - **TV Stage (`TVBoardView` & `/tv`)**: Viewport-scaled 4K/1080p cobalt-and-gold 6×5 board, sweeping stage spotlights, rotating *Jeopardy!*-style clue selection transitions (tile zoom, 3D horizontal/vertical flips, spotlight iris, center curtain split, diagonal sweep, venetian blinds, swirl-zoom, and Daily Double blast), animated Daily Double sunburst rays, symmetrical 9-segment timing lights, studio edge buzzer-open lights, full-stage pause shield, hand-drawn signatures, and spoiler-free sequential Final Peril reveals.
  - **Zero-Cert-Warning Phone & Tablet Join (`play.whatisperil.tv`)**: Players scan a QR code on iOS/iPadOS Safari or Android Chrome to join over trusted HTTPS (`https://play.whatisperil.tv`) — a lightweight Cloudflare Durable Object handles only the initial signaling handshake, then all buzzers, audio, and live captions flow peer-to-peer over your local Wi-Fi via **Direct-LAN WebRTC DataChannels** (with an automatic local HTTPS `:8443` fallback for offline networks).
  - **Play from the podium**: After the host puts the board on TV, joined players start the countdown by tapping **I’m ready**. From their phones or tablets, they can pick clues, buzz in, wager, and challenge rulings while play continues. An overturned ruling gives the credited player the next pick. The game announces the change on TV and phones.
  - **Personalized Podiums**: Saved light-pen / Apple Pencil signatures, custom lectern colors, optional career/hometown bios read in classic announcer style (expanding abbreviations like `TX` → `Texas`), and verbal **Teach & Preview Name Pronunciation** so the host pronounces every player's name accurately.
  - **Mac Host Console & Private Couch Host Remote (`/host`)**: Secret Host Teleprompter, interactive mini-board with host-only `★` Daily Double markers, live **Delivery Speed** (`0.85×`–`1.35×`), per-player **Credit Correct** picker, mid-game **AirPlay** display and audio switcher, **Pause / Resume**, **Save & Quit** named save slots, automatic crash/restart session resume, and a private `/host` remote unlocked via QR code (with voice board building and AI opponent model selection).
- **Host Casting Studio & Smart-Model Broadcast Prompt Compiler**
  - Cast your host across **Kokoro Local TTS** (100% local, \$0, chunked streaming, zero-config Kokoro-82M ONNX auto-installer with 54 voices & blends), **OpenAI Audio** (`gpt-audio-mini` / `gpt-audio-1.5`), **ElevenLabs** (free account voice previews + optional studio SFX & thinking-music generator), or macOS Speech.
  - Customize **Name**, **Background**, and **Personality** (or pick an archetype: Classic, Victorian Ghost, Pirate Captain, Always-Rhyming, 1940s Noir, Elizabethan Bard, or Custom). The **Broadcast Prompt Compiler** uses your smartest configured model to fuse your custom host notes with empirical *Jeopardy!* transcript broadcast craft (razor-crisp rulings, earned banter/tidbits only on genuinely surprising facts or live match beats, no-spoiler rebound misses, and natural phrasing reminders).
- **Smart Clue Writer + Fast Local Judge, Offline Bank & Tournaments**
  - **Split Model Defaults**: Pair a fast local model (**Ollama** or **LM Studio**) for snappy live answer judging with a smart frontier model (**Claude**, **OpenAI / ChatGPT OAuth**, **Gemini**, or **Baseten CLI**) for writing 61-clue boards and 2-/3-game **Champion of Champions** series (with automatic warnings if a `<14B` model is selected for board writing).
  - **6,106 Pre-Translated Offline Clues**: Ships with 2 handcrafted classic boards + 6,106 declarative *Jeopardy!*-style offline clues (`bundled_trivia_bank.json`), a local deterministic judge fallback, and synthesized studio SFX/music — works 100% offline with zero API keys.
  - **Photo & Musical Clues**: Occasional Wikipedia-sourced **Photo Clues** ("Look at the Monitor") and **Musical Clues** ("Listen to This") cached permanently on disk.
- **Built-In Local MCP Server (AI Agent Control)**
  - Opt-in **Streamable HTTP MCP (`2025-03-26`)** endpoint at `http://127.0.0.1:8080/mcp` (strictly `localhost`-only with bearer-token auth; API keys and OAuth tokens are never exposed).
  - Connect **Antigravity, Claude Code, Cursor, Codex**, or any MCP client to design custom 61-clue boards (`create_board`, `edit_clue`, `generate_board`), configure host personas/voices/rules (`update_settings`, `compile_host_prompt`), ad-lib custom spoken host lines (`host_say`), or puppeteer/play entire live games (`start_game`, `select_clue`, `director_action`, `contestant_action`, `judge_override`).

---

## Local MCP Server Setup (Control PERIL! from an AI Agent)

1. Open **PERIL! → Settings → Network & Casting → Local MCP Server**.
2. Toggle **Enable Local MCP Server (localhost only)** on.
3. Click **Copy MCP Config JSON** (or **Copy Claude Code CLI**) and paste it into your agent's MCP config:

```json
{
  "mcpServers": {
    "peril": {
      "type": "http",
      "url": "http://127.0.0.1:8080/mcp",
      "headers": {
        "Authorization": "Bearer <YOUR_LOCAL_MCP_TOKEN>"
      }
    }
  }
}
```

Or with Claude Code CLI:
```bash
claude mcp add --transport http peril http://127.0.0.1:8080/mcp \
  --header "Authorization: Bearer <YOUR_LOCAL_MCP_TOKEN>"
```

See [AGENTS.md](AGENTS.md#local-mcp-server-for-ai-agents) for the complete list of MCP tools and live resources (`peril://state`, `peril://boards`, `peril://settings`).

---

## AirPlay, Chromecast, Phones & Host Remote

- **Apple TV (AirPlay)**: Connect Apple TV via macOS Control Center → **Screen Mirroring → Use as Separate Display**, then pick your Apple TV in Peril's **TV Display** and **AirPlay Audio** menus (accessible before AND during games from the TV window hover bar, Mac toolbar, menu bar, or Host Remote). Press `Esc` on the TV window to close it.
- **Chromecast**: Click **TV Display → Open `/tv` in Browser**, cast the tab in Chrome, and click **Enable TV Audio & SFX**.
- **Phones & Tablets**: Scan the main QR code to join via `play.whatisperil.tv` (Direct-LAN WebRTC with automatic mic activation) or local Wi-Fi HTTPS (`:8443`). On iPad and tablets, the podium expands into a multi-column board grid and side-by-side landscape monitor + buzzer with `Spacebar` support.
- **Couch Host Remote (`/host`)**: Click **Remote** in the Mac toolbar and scan the private host QR code to control games, peek at answers, credit specific players, add AI models, switch AirPlay displays, or generate boards by voice from the couch.

---

## Where Your Data Lives (Preserved Across Updates & Rebuilds)

All user settings, saves, and caches are stored under `~/Library/Application Support/Peril/`:
- `settings.json` — provider settings, OAuth tokens, API keys & compiled host prompt (`0600` permissions)
- `saved_session.json` & `SavedGames/` — auto-saved active session for restart resume + named Save & Quit slots
- `Boards/` — custom, dealt, imported & AI-generated boards and themed multi-game series
- `AudioCache/` — cached ElevenLabs, OpenAI Audio & Kokoro host/AI voice clips
- `KokoroRuntime/` — auto-provisioned local Kokoro-82M ONNX runtime & voice pack
- `MediaCache/` — cached Photo Clue images & Musical Clue audio clips
- `Sounds/` — ElevenLabs-generated or custom drop-in SFX & music tracks
- `Cache/generative_cache.json` — cached LLM rulings, host intros & polished clues
- `question_bank.json` & `played_clue_ids.json` — user-added clues & no-repeat history

---

## License & Attribution

- Code: [MIT License](LICENSE).
- Bundled offline trivia excerpts derive from open-licensed datasets: [OpenTriviaQA](https://github.com/uberspot/OpenTriviaQA) (CC BY-SA 4.0) and [The Trivia API](https://the-trivia-api.com).
