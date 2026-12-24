# PERIL! — Native macOS *Jeopardy!*-Style Couch Trivia Game

**PERIL!** is a native SwiftUI macOS trivia game built as a loving homage to *Jeopardy!* — designed for **Apple TV AirPlay** (and **Chromecast** tab-casting), where couch players join from their phones via QR code as handheld buzzers, live microphones, and voice board pickers.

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

- **Cohesive Primetime Broadcast Studio (Mac + TV + Phones)**
  - **TV Stage (`TVBoardView`)**: Viewport-scaled 1080p/4K cobalt-and-gold 6×5 board, sweeping stage spotlights, glossy board tiles, animated Daily Double sunburst rays, symmetrical 9-segment countdown lights, studio edge buzzer-open lights, hand-drawn podium signatures, spoiler-free sequential **Final Peril** reveals, and champion confetti.
  - **Mac Host Console (`HostDashboardView`)**: Matching dark cobalt-and-gold broadcast control desk with a secret **Host Teleprompter** (canonical answers hidden from the TV), live **Delivery Speed** (`0.85×`–`1.35×`) menu, interactive mini-board with host-only `★` Daily Double indicators, live contestant mini-podiums, `Space` / `⌘⇧A` / `⌘⇧X` director shortcuts, and AirPlay audio/video routing.
  - **Jackbox-Style Phone Podiums (Zero App Install)**: Scan the QR code on iOS Safari or Android Chrome for a 3D handheld plunger buzzer (with a 920ms buzz-mash guard against accidental empty submits), personal LED lectern, light-pen signature pad, live couch rank, **hands-free Auto-Mic**, and **real-time streaming captions** across phones, TV, and Mac as you speak.
- **Photo ("Look at the Monitor") & Musical ("Listen to This") Clues**
  - Occasional framed **Photo Clues** (fetched from Wikipedia & permanently cached locally) and **Musical Clues** (playable via ElevenLabs SFX/Music or Peril's built-in offline studio melody synthesizer for public-domain classical themes) — included in both bundled classic boards and AI-generated episodes.
- **Authentic *Jeopardy!* Hosting & Configurable Personas (`Host Studio`)**
  - Cast your host in the side-by-side **Host Casting Studio**: browse & audition ElevenLabs voices (using free built-in voice previews for 0 credits!), adjust live **Delivery Speed** (`0.85×`–`1.35×` with zero extra TTS credits), and customize your host's **Name**, **Background**, and **Personality**—choose from **Classic Quizmaster**, **Victorian Studio Ghost**, **Cultured Pirate Captain**, **Always-Rhyming Host**, **1940s Noir Detective**, **Elizabethan Bard**, or **Custom**.
  - **Real *Jeopardy!* Rhythm**: Speaks wordplay category rules during intros (e.g., *"PER"-FECT WORDS — each correct response begins with the letters P, E, R*), weaves brief factual trivia tidbits into rulings without spoiling rebounds, and supports authentic **"Be more specific"** 5-second follow-ups.
- **6,106-Clue Pre-Translated Offline Bank, Classic Archetypes & 🎲 Truly Random Boards**
  - Ships ready to play **100% offline with zero API keys**: 2 handcrafted classic boards + **6,106 pre-translated declarative Jeopardy clues** across 24 categories bundled inside `Peril.app`.
  - Click **Deal Offline** for instant non-repeating 61-clue shows, or build **Hybrid**, **Verified Bank**, **Full AI**, or **🎲 Truly Random** boards powered by a 55-card **Classic Category Archetypes** deck (wordplay formats like *Before & After*, *Rhyme Time*, *Common Bonds*, *Palindromes*, and *Quoted-Letter Words*, plus guaranteed disjoint Single/Double categories and 61 unique answers).
  - Also supports importing classic Jeopardy JSON (`JEOPARDY_QUESTIONS1.json`), `jwolle1` TSV, OpenTDB JSON, and OpenTriviaQA text files.
- **Fast Cloud & 100% Local AI + Parallel Audio Pre-Generation**
  - **Native Local LLMs (Zero API Keys, \$0)**: First-class **Ollama** (`:11434`) and **LM Studio** (`:1234`) support with live server detection and hardware-aware **Qwen 4 / Qwen** defaults in Settings. Pair with **Apple On-Device Speech** + the 6,106-clue offline bank for a completely private, zero-cloud setup!
  - **BYO Cloud LLM Keys**: Google Gemini (`gemini-helium` / `gemini-4-neon` with **single-shot multimodal audio judging** & `minimal` thinking), OpenAI, Anthropic Claude, or any OpenAI-compatible endpoint (Baseten, Groq).
  - **ElevenLabs Voice + SFX & Music Pack**: Generate authentic *Jeopardy!*-homage SFX & 30-second thinking/lobby music via ElevenLabs `/v1/sound-generation` & `/v1/music` (plus a built-in multi-instrument procedural synth fallback).
  - **Parallel Audio Pre-Generation & Persistent Lazy Caching**: Round intros, clues, media, Final Peril reveals, and no-winner tidbits are pre-generated in the background and permanently cached under `~/Library/Application Support/Peril/` for near-0ms turnaround.

---

## AirPlay, Chromecast & Phone Mic Setup

- **Apple TV (AirPlay)**: Connect your Apple TV in macOS Control Center → **Screen Mirroring → Use as Separate Display**, click **Launch TV → Full-Screen on \<Apple TV\>**, and select your Apple TV in the **AirPlay** audio picker. (Press `Esc` on the TV window to close it.)
- **Chromecast**: Click **Launch TV → Open `/tv` in Browser**, cast the tab in Google Chrome to your Chromecast, and click **Enable TV Audio & SFX**.
- **Mobile Microphones over Wi-Fi**: Peril runs an HTTPS server (`:8443`) using an in-memory self-signed certificate (never touching your macOS login Keychain!). The first time a phone scans the QR code, tap **Show Details → Visit This Website** (Safari) or **Advanced → Proceed** (Chrome) once to enable the live mic.

---

## Where Your Data Lives (Preserved Across Rebuilds)

All user configuration and caches live in `~/Library/Application Support/Peril/`:
- `settings.json` — API keys & preferences (`0600` owner-only permissions)
- `Boards/` — saved custom, dealt, imported & AI-generated boards
- `AudioCache/` — lazily cached ElevenLabs host voice MP3s & free voice previews
- `MediaCache/` — cached Photo Clue images & Musical Clue audio clips
- `Sounds/` — ElevenLabs-generated (or custom drop-in) studio SFX & music tracks
- `Cache/generative_cache.json` — lazily cached LLM rulings, host intros & AI-polished clues
- `question_bank.json` & `played_clue_ids.json` — user-added clues & no-repeat history

---

## License & Attribution

- Code: [MIT License](LICENSE).
- Bundled offline trivia excerpts derive from open-licensed datasets: [OpenTriviaQA](https://github.com/uberspot/OpenTriviaQA) (CC BY-SA 4.0) and [The Trivia API](https://the-trivia-api.com).
