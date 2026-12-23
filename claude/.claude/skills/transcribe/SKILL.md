---
name: transcribe
description: Turn a voice message / audio file into text locally (Hebrew + English, free, offline) with ~/personal/bin/transcribe. Use whenever a task involves a voice note, voice message, audio clip or recording — WhatsApp voice notes from tenants, candidates, family, Messenger voice messages, any .ogg/.opus/.m4a/.mp3/.wav — instead of saying you can't listen to audio.
allowed-tools: Bash, mcp__whatsapp__download_media
---

# transcribe — voice message to text

`~/personal/bin/transcribe [-l auto|he|en] [-t] <audio-file> [more files...]`
- Prints the transcript to stdout; `[lang=he p=0.99 model=...]` goes to stderr.
- Language auto-detected: stock Whisper large-v3-turbo detects it; Hebrew → ivrit.ai Hebrew fine-tune, anything else → stock model. Force with `-l he` / `-l en` if detection is wrong (e.g. a very short or mixed note). `-t` keeps timestamps.
- Any format ffmpeg reads. Runs fully local (whisper.cpp, Metal). ~3–8 s per minute of audio, ~0.9 GB RAM only while running; nothing stays resident. Fine to run several files in one call.
- Not on PATH — always call it by full path.

## WhatsApp voice note
1. Find it: `mcp__whatsapp__list_messages` (or read-only sqlite on `~/personal/repos/whatsapp-mcp/whatsapp-bridge/store/messages.db`: `media_type='audio'`, columns `id, chat_jid, timestamp, is_from_me`).
2. `mcp__whatsapp__download_media(message_id, chat_jid)` → returns `file_path` (.ogg).
3. `~/personal/bin/transcribe "<file_path>"` (quote it — paths contain `@`).

Tip: the ivrit model can't detect language itself (always says Hebrew and would "translate" English into Hebrew) — that's why the script detects with the stock model first. Don't call whisper-cli with the ivrit model and `-l auto`.

## Facebook Messenger voice message (via Playwright MCP in Tomer's Chrome)
Chats are end-to-end encrypted; the audio exists only as a decrypted `blob:` in the page after pressing Play. Facebook's CSP blocks sending it to localhost.
1. Open the chat in your own tab (`mcp__playwright__browser_tabs` new, `https://www.facebook.com/messages/...`).
2. In `mcp__playwright__browser_evaluate` (wrap it as `async () => { ... }`): mute + capture the player, click Play, fetch the blob:
   ```js
   const op=HTMLMediaElement.prototype.play; HTMLMediaElement.prototype.play=function(){this.muted=true; window.__media=this; return op.call(this);};
   document.querySelectorAll('[aria-label="Play"]')[N].click();   // N = which voice message
   await new Promise(r=>setTimeout(r,2000)); window.__media.pause();
   window.__vb = await (await fetch(window.__media.currentSrc)).blob();  // audio/ogg
   ```
3. Saving it = a browser download (`a.download='fb-voice.ogg'` + click) — **ask Tomer first**. Chrome has "Ask where to save each file" ON, so a Save dialog appears and nothing lands in ~/Downloads unless he clicks Save or turns that setting off. Then `~/personal/bin/transcribe ~/Downloads/fb-voice.ogg`.

## Files
- Models: `~/personal/models/whisper/` (`ivrit-large-v3-turbo-q5_0.bin`, `large-v3-turbo-q5_0.bin`; override dir with `WHISPER_MODELS`).
- Binary: `whisper-cli` from `brew install whisper-cpp`.
