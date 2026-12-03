[简体中文](README.md)

# Recho

Speaking can be faster than typing when you're explaining a task to an AI, replying to a long message, or capturing an idea before it slips away. Recording separately, transcribing the audio, and pasting the text back can interrupt that flow. If transcription fails and the audio is gone, you have to say it all again.

Recho brings dictation to the Mac menu bar. It saves audio locally as you speak, then copies the transcript to your clipboard so you can paste it with ⌘V. If your connection drops after a long recording, you can retry from your history.

## Download

**[Download Recho (DMG)](https://github.com/liruiying728/recho/releases/download/v0.2.15/Recho_0.2.15_AppleSilicon.dmg)**

For Apple Silicon Macs. Open the DMG and drag `Recho.app` into Applications.

## Quick start

1. Open `Recho.app` and click the Recho icon in the macOS menu bar.
2. Open Settings → General (设置 → 通用). In the ChatGPT section, click Sign in with ChatGPT (使用 ChatGPT 登录). Recho can reuse a readable Codex CLI session on this Mac. You'll find Codex CLI installation instructions in the same section.
3. Click the microphone and allow microphone access when macOS first asks. Click Stop when you're done. Each recording can run for up to five minutes. To discard a recording in progress, click ×.
4. By default, Recho copies the text after saving it. Switch to the destination app and paste with ⌘V. If you copied something else while waiting, you can still copy the transcript from history. Automatic paste requires macOS Accessibility permission. You decide when to send the text.

## How is Recho different from GPT Voice?

Both apps reuse your ChatGPT sign-in from Codex CLI and use the same transcription endpoint. They handle recordings differently.

- [GPT Voice](https://github.com/entropyconquers/gpt-voice/blob/main/docs/PRIVACY.md) clears its temporary audio after successful transcription and keeps the text in local history. It can retry some failures on the spot. The audio from a failed attempt is cleared when you start another recording or quit.
- Recho saves the audio to your Mac from the start and keeps it alongside the transcript in history. If transcription fails, you can use the saved recording to retry even after quitting and reopening the app. You can also reveal recordings in Finder from their history entries.

## Account and privacy

Recho uses the file-backed ChatGPT session that Codex CLI saves on your Mac. You don't need an API key. Sessions stored only in the macOS Keychain are currently unsupported.

For transcription, Recho sends audio directly to ChatGPT's internal dictation endpoint. Recho is a third-party project. Access, limits, and availability can change with OpenAI's service. Recho has no relay server.

The default data folder is `~/Library/Application Support/Echo Dictation/`. You can open or change it in Settings → Storage & Privacy (设置 → 存储与隐私). Recordings and transcripts stay on your Mac until you delete them. Recho does not add its own encryption to these files. Remove audio, transcripts, and credentials before filing an issue.

## Build from source

Recho targets macOS 13 and later. Current builds and tests use Apple Silicon. Intel Mac compatibility has yet to be verified.

To package the app locally, you'll need the Apple Command Line Tools and a local code-signing identity. From the repository root, run the following commands.

```sh
bash scripts/setup-local-signing.sh
bash scripts/build-echo.sh
```

The DMG is written to `dist/`. These scripts produce signed packages for local development and testing. Distribution to other users requires separate distribution signing and notarization.

With the full version of Xcode installed, run the tests from the repository root.

```sh
swift test
```

## License

Recho is based on Vishesh Raheja's [GPT Voice](https://github.com/entropyconquers/gpt-voice) and retains the original copyright notice and MIT license. [LICENSE](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.md)
