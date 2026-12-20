<div align="center">

<img src="./app-icon.png" width="88" alt="MiniPepper">

# MiniPepper

A minimal, local-only voice-to-text menu bar app for macOS.

Hold a shortcut, speak, release. Everything runs on your Mac with no cloud APIs or accounts.

macOS 14.0+ · Apple Silicon (M1+) · MIT License

[Download latest release](https://github.com/LaganYT/mini-pepper/releases/latest)

</div>

## What it does

- **Push-to-talk & toggle-to-talk** — hold (or toggle) your shortcut to transcribe and paste straight into the active text field.
- **Minimal waveform pill** — frosted bottom-center pill with live blue-fire audio bars and an elapsed timer while recording.
- **Quick menu bar popover** — switch microphones, toggle smart cleanup or media auto-pause, and check active shortcuts right from the menu bar.
- **Local LLM cleanup** — optional Qwen cleanup pass removes filler words and self-corrections, with an editable prompt.
- **Screen context & post-paste learning** — optional frontmost-window OCR via Apple Vision helps spell names and terms, and quick edits after paste teach local replacements.
- **Speaker filtering & History** — optional "ignore other speakers" filtering, reusable voice prints, and saved recordings you can rerun and compare.
- **All on-device** — models download once from Hugging Face and stay cached locally.

## Stripped down from the original

This fork removes everything outside core dictation:

- Meeting recording, auto-detection, and the IDE window
- Local wiki, indexing, importers (Granola/Airtable), and calendar integration
- AI chat, Claude API, Zo, Trello, Context Bundler, and Reader capture
- Model Experiment tab, debug log window, usage stats, and sound effects
- Extra themes, mascot sprites, and the `CleanupModelProbe` CLI tool

## Models

### Speech

| Model | Size | Notes |
|---|---|---|
| Whisper `tiny.en` | ~75 MB | Fastest, English |
| Whisper `small.en` (default) | ~466 MB | Balanced accuracy, English |
| Whisper `small` | ~466 MB | Multilingual |
| Parakeet v3 | ~1.4 GB | 25 languages via FluidAudio |
| Qwen3-ASR 0.6B int8 | ~900 MB | 50+ languages, macOS 15+ |
| Nemotron Speech Streaming 0.6B | ~633 MB | Low-latency English streaming via MLX Audio |
| Nemotron 3.5 ASR Streaming 0.6B | ~721 MB | Low-latency multilingual streaming via MLX Audio |
| Apple SpeechAnalyzer | System | Managed by macOS 26+ |

### Cleanup

| Model | Size | Speed |
|---|---|---|
| Qwen 3.5 0.8B (default) | ~535 MB | Very fast |
| Qwen 3.5 2B | ~1.3 GB | Fast |
| Qwen 3.5 4B | ~2.8 GB | Full quality |

## Build from source

Requires macOS with full **Xcode** (Command Line Tools alone cannot compile Metal shaders used by MLX/LLM dependencies).

1. Clone this repository.
2. Open `GhostPepper.xcodeproj` in Xcode.
3. Build and run (`Cmd+R`), or archive and drag `MiniPepper` to `/Applications`.

## Permissions

| Permission | Why |
|---|---|
| Microphone | Record your voice |
| Accessibility | Global shortcuts and paste via simulated keystrokes |
| Screen Recording (optional) | Frontmost-window OCR context for cleanup |

## License

MIT
