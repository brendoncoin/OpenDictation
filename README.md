<div align="center">
  <h1>Open Dictation</h1>
  <p><strong>A lightweight, notch-integrated dictation utility for macOS.</strong></p>

  <p>
    <a href="https://github.com/kdcokenny/OpenDictation/releases/latest"><img src="https://img.shields.io/badge/download-latest-brightgreen?style=for-the-badge" alt="Download"></a>
    <img src="https://img.shields.io/badge/platform-macOS-blue?style=for-the-badge" alt="Platform">
    <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-yellow?style=for-the-badge" alt="License"></a>
  </p>

  <img src="https://github.com/user-attachments/assets/ff4c6660-6265-40e1-b9be-91d36d7a69d7" width="450" alt="Open Dictation Demo showing Notch UI and instant text insertion">
</div>

---

## Why Open Dictation?

Native macOS dictation is unreliable—it frequently times out, fails to start, and struggles with technical jargon. Existing AI alternatives often demand $10+/month subscriptions just to use your own Mac's hardware.

Open Dictation is a **headless utility** designed to fix this.

- **Zero Subscriptions:** Run Whisper or TinyASR locally, or use your own API keys for cloud processing.
- **Notch Integration:** Visual feedback lives in the "Dynamic Island" area. No floating windows blocking your code.
- **Developer Ready:** Doesn't time out while you're thinking. Handles camelCase, file paths, and technical terms natively.
- **No Bloat:** 100% focused on getting text to your cursor. No sidebars, no proprietary "clouds," no nonsense.

---

## Installation

### Requirements
- macOS 14+ (Sonoma or later)
- Apple Silicon Mac (M1, M2, M3, M4)
- **MacBook with notch** for the integrated UI (Dictation still works on non-notch Macs via audio cues).

### Quick Start
1. **[Download the latest DMG](https://github.com/kdcokenny/OpenDictation/releases/latest/download/OpenDictation.dmg)**
2. Drag to Applications.
3. Open Terminal and run this to bypass the quarantine flag (required for non-signed builds):
   ```bash
   xattr -rd com.apple.quarantine /Applications/OpenDictation.app
   ```

4. Open the installed copy. Review its shortcut and text insertion permissions in **System Settings → Privacy & Security**. On macOS 27.3 or later, look under [System & App Protection Override](https://support.apple.com/en-us/149699). On earlier versions, look under **Accessibility**. Allow **Microphone** when you first record.

If you use **Launch at Login**, check that the login item points to the copy you installed. A different build can share the same preferences but need separate approval. This fork never resets access on startup.

---

## Usage

* **Option + Space**: Start recording.
* **Hold 🌐 Fn** (optional, enable in Settings): push-to-talk — hold to record, release to insert. Set System Settings › Keyboard › “Press 🌐 key to” → “Do Nothing” so the key does not also trigger Emoji/macOS Dictation.
* **Speak**: The Notch will provide visual feedback while you talk.
* **Option + Space**: Stop recording. The transcribed text is inserted at your cursor instantly.
* **Escape**: Cancel the current recording.

---

## Configuration

| Feature | Description |
| --- | --- |
| **Local Mode** | Whisper and TinyASR transcribe audio on your Mac. |
| **Cloud Mode** | Connect to OpenAI, Groq, or any OpenAI-compatible API. |
| **BYOK** | "Bring Your Own Key"—pay the raw API cost ($0.003) instead of a platform markup. |
| **Auto-Paste** | Directly inserts text into the active field (IDE, Slack, Browser). |

---

## Model Support

### TinyASR (English)

In this fork, open **Settings → On This Mac → Advanced → Model** and choose **TinyASR (English)**. Confirm the 33 MB download once. Dictation then works offline. The keyboard shortcut and hold-Fn mode both use the selected model.

TinyASR always uses English. It has no regional English selector. Switching back to Whisper or Online restores the language you chose for those modes. **Reset to Automatic** returns to the recommended Whisper model.

The app stores models in `~/Library/Application Support/com.opendictation/Models/`. It checks the [TinyASR download](https://huggingface.co/TelegramMessenger/TinyASR) against its published SHA-256 before installing it.

### Building this fork

With Xcode, XcodeGen and stable [Rust](https://rustup.rs/) installed on Apple Silicon, run `make setup` and then `make release`. Setup builds the pinned [TinyASR library](https://github.com/dkaraush/tinyasr) with Cargo, prepares its speech detector and generates the Xcode project. The English model downloads from Settings.

`make test` runs the unit tests. To include the optional download and speech test, set `TEST_RUNNER_TINYASR_TEST_AUDIO` to the absolute path of a 16 kHz mono WAV containing “blue umbrella”.

---

## License

[MIT](LICENSE)

TinyASR and its model are distributed under [Apache 2.0](https://github.com/dkaraush/tinyasr/blob/c2e03f26442ab2e4b9e14c3919a85eede2f86d84/LICENSE). The app includes this license and the [Silero VAD license](Scripts/Silero-LICENSE.txt).
