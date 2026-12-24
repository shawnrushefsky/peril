# PERIL! — Native macOS *Jeopardy!*-Style Couch Trivia Game

**PERIL!** is a native SwiftUI macOS trivia game built as a loving homage to *Jeopardy!* — designed for **Apple TV AirPlay** (and **Chromecast** tab-casting), where couch players join from their phones via QR code as handheld buzzers, live microphones, and voice board pickers.

---

## Quick Install (Build & Self-Sign Locally)

Because Peril is an open-source native macOS app without Apple Developer notarization, it builds cleanly from source and **ad-hoc self-signs locally** on your Mac in ~25 seconds (requires **macOS 14+** and Xcode Command Line Tools).

### One-Command Install
```bash
git clone https://github.com/shawnrushefsky/peril.git
cd peril
./scripts/install.sh --test --open
```

This checks prerequisites, runs all 20 unit tests, compiles a release `Peril.app`, ad-hoc signs it (`codesign --force --deep --sign -`), installs it to `/Applications/Peril.app` (or `~/Applications/Peril.app`), and launches it.

### Install with an AI Coding Agent (Claude Desktop, ChatGPT Desktop, Antigravity, Codex, Cursor)
Just tell your agent:
> Install `https://github.com/shawnrushefsky/peril`

If you haven't installed Apple's lightweight Command Line Tools before (no full Xcode needed), the agent and installer will automatically pop up macOS's one-click **Install Command Line Tools** dialog (~2–5 min), wait for you to click **Install**, and then compile, self-sign, test, and install `Peril.app` into `/Applications`.

See [AGENTS.md](AGENTS.md) for sandbox-safe build flags, architecture details, and troubleshooting.

---

## Highlights

- **Cohesive Primetime Broadcast Studio (Mac + TV + Phones)**
  - **TV Stage (`TVBoardView`)**: Viewport-scaled 1080p/4K cobalt-and-gold 6×5 board, sweeping stage spotlights, glossy board tiles, animated Daily Double sunburst rays, symmetrical 9-segment countdown lights, studio edge buzzer-open lights, hand-drawn podium signatures, and champion confetti.
  - **Mac Host Console (`HostDashboardView`)**: Matching dark cobalt-and-gold broadcast control desk with a secret **Host Teleprompter** (canonical answers hidden from the TV), interactive mini-board with host-only `★` Daily Double indicators, live contestant mini-podiums, `Space` / `⌘⇧A` / `⌘⇧X` director shortcuts, and AirPlay audio/video routing.
  - **Jackbox-Style Phone Podiums (Zero App Install)**: Scan the QR code on iOS Safari or Android Chrome for a 3D handheld plunger buzzer, personal LED lectern, light-pen signature pad, live couch rank, and **hands-free Auto-Mic** that turns live automatically on your turn (stays open for the full answer countdown!).
- **Authentic *Jeopardy!* Hosting & Configurable Personas (`Host Studio`)**
  - Cast your host in the side-by-side **Host Casting Studio**: browse & audition ElevenLabs voices (using free built-in voice previews for 0 credits!), set your host's **Name**, **Background**, and **Personality**—choose from **Classic Quizmaster**, **Victorian Studio Ghost**, **Cultured Pirate Captain**, **Always-Rhyming Host**, **1940s Noir Detective**, **Elizabethan Bard**, or **Custom**.
  - **Real *Jeopardy!* Rhythm**: Speaks wordplay category rules during intros (e.g., *"PER"-FECT WORDS — each correct response begins with the letters P, E, R*), weaves brief factual trivia tidbits into rulings without spoiling rebounds, and supports authentic **"Be more specific"** 5-second follow-ups.
- **6,106-Clue Pre-Translated Offline Jeopardy Bank**
  - Ships ready to play **100% offline with zero API keys**: 2 handcrafted classic boards + **6,106 pre-translated declarative Jeopardy clues** across 24 categories bundled inside `Peril.app`.
  - Click **Deal Offline** to deal fresh, non-repeating 61-clue shows instantaneously, or generate **Hybrid** / **Full AI** custom themed boards.
  - Also supports importing classic Jeopardy JSON (`JEOPARDY_QUESTIONS1.json`), `jwolle1` TSV, OpenTDB JSON, and OpenTriviaQA text files.
- **Fast Cloud & 100% Local AI + ElevenLabs Studio Audio & Lazy Caching**
  - **Native Local LLMs (Zero API Keys, \$0)**: First-class **Ollama** (`:11434`, `/v1/models` + `/api/tags`) and **LM Studio** (`:1234`, auto-detects loaded GGUF/MLX models & skips incompatible `response_format`) support with live server detection in Settings. Pair with **Apple On-Device Speech** + the 6,106-clue offline bank for a completely private, zero-cloud setup!
  - **BYO Cloud LLM Keys**: Google Gemini (`gemini-helium` / `gemini-4-neon` with **single-shot multimodal audio judging** & `minimal` thinking), OpenAI, Anthropic Claude, or any OpenAI-compatible endpoint (Baseten, Groq).
  - **ElevenLabs Voice + SFX & Music Pack**: Generate authentic *Jeopardy!*-homage SFX & 30-second thinking/lobby music via ElevenLabs `/v1/sound-generation` & `/v1/music` (plus a built-in multi-instrument procedural synth fallback).
  - **Persistent Lazy Caching**: Host voice clips, LLM judgments, AI-polished clues, and ElevenLabs studio SFX are cached permanently under `~/Library/Application Support/Peril/` so repeat lines replay instantaneously at \$0 cost.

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
- `Sounds/` — ElevenLabs-generated (or custom drop-in) studio SFX & music tracks
- `Cache/generative_cache.json` — lazily cached LLM rulings, host intros & AI-polished clues
- `question_bank.json` & `played_clue_ids.json` — user-added clues & no-repeat history

---

## License & Attribution

- Code: [MIT License](LICENSE).
- Bundled offline trivia excerpts derive from open-licensed datasets: [OpenTriviaQA](https://github.com/uberspot/OpenTriviaQA) (CC BY-SA 4.0) and [The Trivia API](https://the-trivia-api.com).
