# PERIL! — Native macOS *Jeopardy!*-Style Couch Trivia Game

**PERIL!** is a native SwiftUI macOS trivia game built as a loving homage to *Jeopardy!* — designed for **Apple TV AirPlay** (and **Chromecast** tab-casting), where couch players join from their **phones or iPads** via QR code as handheld buzzers, live microphones, and voice board pickers.

<p align="center">
  <img src="docs/screenshots/tv-board.png" alt="PERIL! Apple TV 1080p/4K Stage Board" width="100%" />
</p>

---

## Screenshots

| Live Musical & Photo Clues + Streaming Captions (TV Stage) | Mac Broadcast Director Console & Secret Teleprompter |
| :---: | :---: |
| ![TV Stage Live Clue with Streaming Captions](docs/screenshots/tv-clue-live.png) | ![Mac Host Broadcast Dashboard](docs/screenshots/host-dashboard.png) |

| Host Casting Studio & Delivery Speed | Custom Board Generator (Hybrid, Bank, Full AI & Truly Random) |
| :---: | :---: |
| ![Host Casting Studio](docs/screenshots/host-studio.png) | ![Custom Board Generator](docs/screenshots/board-generator.png) |

---

## Quick Install (Build & Self-Sign Locally)

Because Peril is an open-source native macOS app without Apple Developer notarization, it builds cleanly from source and **ad-hoc self-signs locally** on your Mac in ~25 seconds (requires **macOS 14+** and Xcode Command Line Tools).

### One-Command Install
```bash
git clone https://github.com/shawnrushefsky/peril.git
cd peril
./scripts/install.sh --test --open
```

This checks prerequisites, runs the full unit test suite, compiles a release `Peril.app`, ad-hoc signs it (`codesign --force --deep --sign -`), installs it to `/Applications/Peril.app` (or `~/Applications/Peril.app`), and launches it.

### Install with an AI Coding Agent (Claude Desktop, ChatGPT Desktop, Antigravity, Codex, Cursor)
Just tell your agent:
> Install `https://github.com/shawnrushefsky/peril`

If you haven't installed Apple's lightweight Command Line Tools before (no full Xcode needed), the agent and installer will automatically pop up macOS's one-click **Install Command Line Tools** dialog (~2–5 min), wait for you to click **Install**, and then compile, self-sign, test, and install `Peril.app` into `/Applications`.

See [AGENTS.md](AGENTS.md) for sandbox-safe build flags, architecture details, and troubleshooting.

---

## Highlights

- **Cohesive Primetime Broadcast Studio (Mac + TV + Phones & iPads)**
  - **TV Stage (`TVBoardView`)**: Viewport-scaled 1080p/4K cobalt-and-gold 6×5 board, sweeping stage spotlights, glossy board tiles, animated Daily Double sunburst rays, symmetrical 9-segment countdown lights, studio edge buzzer-open lights, prominent custom podium highlight colors, hand-drawn signatures, spoiler-free sequential **Final Peril** reveals, and champion confetti.
  - **Mac Host Console (`HostDashboardView`) & Private Voice-Enabled Host Remote (`/host`)**: Matching dark cobalt-and-gold broadcast control desk with a secret **Host Teleprompter** (canonical answers hidden from the TV), live **Delivery Speed** (`0.85×`–`1.35×`), interactive mini-board with host-only `★` Daily Double indicators, one-click **🎙️ Voice Board** generation right from your Mac mic, `Space` / `⌘⇧A` / `⌘⇧X` director shortcuts, AirPlay audio/video routing, plus a **spoiler-safe `/host` Couch Remote** unlocked via the Mac toolbar's private **Remote** QR code (with a 2-column producer desk on iPad, **🎙️ Speak Custom Board Prompt**, live generation progress, board switcher, and **🎲 Deal Offline** from the couch!).
  - **Jackbox-Style Phone & iPad Podiums (Zero App Install)**: Scan the QR code on iOS/iPadOS Safari or Android Chrome for a 3D handheld plunger buzzer (with sequenced chime-to-mic timing & buzz-mash protection), personal LED lectern, full-spectrum custom highlight color picker, light-pen / Apple Pencil signature pad, **automatic mic activation** with premature-cutoff rescue, and **real-time streaming captions** across devices. On **iPad**, the podium automatically expands into a 2-/3-column board grid (no scrolling!), a side-by-side landscape clue monitor + 344px studio plunger, and supports **Spacebar** buzz-in on Magic Keyboard / external keyboards.
- **Multi-Game Champion of Champions Tournaments & Themed Series**
  - Run **Single Game**, **2-Game**, or **3-Game Champion of Champions** total-point tournaments with cumulative standings across TV, Mac, and player podiums — or generate a cohesive **2-Game (122-clue) or 3-Game (183-clue) Themed Series** with narrative progression and zero repeated categories or answers across episodes.
- **Photo ("Look at the Monitor") & Musical ("Listen to This") Clues**
  - Occasional framed **Photo Clues** (fetched from Wikipedia & permanently cached locally) and **Musical Clues** (playable via ElevenLabs SFX/Music or Peril's built-in offline studio melody synthesizer for public-domain classical themes) — included in both bundled classic boards and AI-generated episodes.
- **Authentic *Jeopardy!* Hosting & Configurable Personas (`Host Studio`)**
  - Cast your host in the side-by-side **Host Casting Studio**: browse & audition **ElevenLabs** voices (free previews for 0 credits!), **OpenAI Audio** voices (`gpt-audio-mini` / `gpt-audio-1.5` with Cedar, Marin, Ballad & 7 more persona-steered voices), **Kokoro Local TTS** (100% local, \$0 — selecting **Kokoro** automatically installs & launches a built-in Kokoro-82M ONNX server with 54 voices & custom voice blends, or connects automatically to an existing Kokoro-FastAPI `:8880` / MLX-Audio `:8000` server), or macOS System Voice — with live **Delivery Speed** (`0.85×`–`1.35×`) and customizable **Name**, **Background**, and **Personality** (**Classic Quizmaster**, **Victorian Studio Ghost**, **Cultured Pirate Captain**, **Always-Rhyming Host**, **1940s Noir Detective**, **Elizabethan Bard**, or **Custom**).
  - **Real *Jeopardy!* Rhythm**: Speaks wordplay category rules during intros (e.g., *"PER"-FECT WORDS — each correct response begins with the letters P, E, R*), auto-introduces the final remaining clue of each round, celebrates players climbing out of negative scores, weaves brief factual trivia tidbits into rulings without spoiling rebounds, and supports authentic **"Be more specific"** 5-second follow-ups.
- **6,106-Clue Pre-Translated Offline Bank, Classic Archetypes & 🎲 Truly Random Boards**
  - Ships ready to play **100% offline with zero API keys**: 2 handcrafted classic boards + **6,106 pre-translated declarative Jeopardy clues** across 24 categories bundled inside `Peril.app`.
  - Click **Deal Offline** for instant non-repeating 61-clue shows, or build **Hybrid**, **Verified Bank**, **Full AI**, or **🎲 Truly Random** boards powered by a 55-card **Classic Category Archetypes** deck with strong theme fidelity, answer-leak guardrails, guaranteed disjoint Single/Double categories, and 61 unique answers.
  - Also supports importing classic Jeopardy JSON (`JEOPARDY_QUESTIONS1.json`), `jwolle1` TSV, OpenTDB JSON, and OpenTriviaQA text files.
- **Sign in with ChatGPT, 100% Local AI & BYO Cloud Keys**
  - **Sign in with ChatGPT (No API Key Needed!)**: Under **Settings → AI Judge & STT → ChatGPT**, click **Sign in with ChatGPT** to connect your existing **ChatGPT Plus, Pro, Go, or Business** plan via official OAuth 2.0 + PKCE (`GPT-6 Luna`, `GPT-6 Sol`, `GPT-6.3 Astra` via the OpenAI Responses API, with auto-refreshing tokens and user-controlled weekly caps in ChatGPT Settings). Pairs cleanly with **Apple On-Device Speech** for STT and **Kokoro Local**, **macOS Speech**, or **ElevenLabs** for host voice.
  - **Native Local LLMs & Zero-Config Local TTS (Zero API Keys, \$0)**: First-class **Ollama** (`:11434`), **LM Studio** (`:1234`), and **automatic Kokoro Local TTS** (Peril auto-installs the isolated Kokoro-82M ONNX runtime + 54 voices on first selection and manages the local server lifecycle automatically — no Docker, Homebrew, or terminal setup needed!). Pair with **Apple On-Device Speech** + the 6,106-clue offline bank for a completely private, zero-cloud setup!
  - **BYO Cloud Keys & Baseten CLI Auth**: Google Gemini (`gemini-helium` / `gemini-4-neon` with **single-shot multimodal audio judging** & `minimal` thinking), OpenAI API keys, Anthropic Claude, or **Baseten / Custom OpenAI-compatible** endpoints — including a one-click **Install via Homebrew** + **Sign in with Baseten CLI** (`baseten auth login --web` + `baseten model-api predict/list` with zero API keys stored), live model auto-discovery, legacy `~/.trussrc` auto-import, and single-shot `audio_url` judging on `meta-models/muse-spark-open`.
  - **ElevenLabs Voice + SFX & Music Pack**: Generate authentic *Jeopardy!*-homage SFX & 30-second thinking/lobby music via ElevenLabs `/v1/sound-generation` & `/v1/music` (plus a built-in multi-instrument procedural synth fallback).
  - **Parallel Audio Pre-Generation & Persistent Lazy Caching**: Round intros, clues, media, Final Peril reveals, and no-winner tidbits are pre-generated in the background and permanently cached under `~/Library/Application Support/Peril/` for near-0ms turnaround.

---

## AirPlay, Chromecast, Phone/iPad Podiums & Host Remote Setup

- **Apple TV (AirPlay)**: Connect your Apple TV in macOS Control Center → **Screen Mirroring → Use as Separate Display**, click **Launch TV → Full-Screen on \<Apple TV\>**, and select your Apple TV in the **AirPlay** audio picker. (Press `Esc` on the TV window to close it.)
- **Chromecast**: Click **Launch TV → Open `/tv` in Browser**, cast the tab in Google Chrome to your Chromecast, and click **Enable TV Audio & SFX**.
- **Phone & iPad Microphones over Wi-Fi**: Peril runs an HTTPS server (`:8443`) using an in-memory self-signed certificate (never touching your macOS login Keychain!). The first time a phone or iPad scans the player QR code, tap **Show Details → Visit This Website** (Safari) or **Advanced → Proceed** (Chrome) once to enable the live mic. On iPad, you can also add it to your Home Screen for full-bleed lectern mode or press `Space` on a Magic Keyboard to buzz in.
- **Couch Host Remote (`/host`)**: Click **Remote** in Peril's Mac toolbar and scan the private host QR code from your phone or iPad to start games, reopen a player's mic ("Try Again"), override rulings, peek at secret answers behind a spoiler shield, pick clues, and adjust host speed from the couch.

---

## Where Your Data Lives (Preserved Across Rebuilds)

All user configuration and caches live in `~/Library/Application Support/Peril/`:
- `settings.json` — ChatGPT OAuth session, API keys & preferences (`0600` owner-only permissions)
- `Boards/` — saved custom, dealt, imported & AI-generated boards (including themed multi-game series)
- `AudioCache/` — lazily cached ElevenLabs, OpenAI Audio & Kokoro host voice audio clips & free voice previews
- `KokoroRuntime/` — automatically provisioned local Kokoro-82M ONNX runtime & 54-voice pack (removable in Host Studio)
- `MediaCache/` — cached Photo Clue images & Musical Clue audio clips
- `Sounds/` — ElevenLabs-generated (or custom drop-in) studio SFX & music tracks
- `Cache/generative_cache.json` — lazily cached LLM rulings, host intros & AI-polished clues
- `question_bank.json` & `played_clue_ids.json` — user-added clues & no-repeat history

---

## License & Attribution

- Code: [MIT License](LICENSE).
- Bundled offline trivia excerpts derive from open-licensed datasets: [OpenTriviaQA](https://github.com/uberspot/OpenTriviaQA) (CC BY-SA 4.0) and [The Trivia API](https://the-trivia-api.com).
