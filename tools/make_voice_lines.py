#!/usr/bin/env python3
"""Records the app's fixed spoken lines once with an ElevenLabs voice.

  ELEVENLABS_API_KEY=... python3 tools/make_voice_lines.py <voice id>

Reads App/Resources/VoiceLines/lines.json and writes one MP3 per line next to it.
The app plays those files and falls back to the device voice for any that are missing.
Run it again after changing a line. Add --only found-one to redo a single line, or --missing
to record only lines that have no MP3 yet.
"""
import json, os, sys, urllib.request
from pathlib import Path

folder = Path(__file__).resolve().parent.parent / "App/Resources/VoiceLines"
lines = json.loads((folder / "lines.json").read_text())
args = [a for a in sys.argv[1:] if not a.startswith("--")]
only = sys.argv[sys.argv.index("--only") + 1] if "--only" in sys.argv else None
if only in args:
    args.remove(only)
key = os.environ.get("ELEVENLABS_API_KEY")
if not key or not args:
    sys.exit(__doc__)
voice = args[0]
total = 0
for name, text in lines.items():
    if only and name != only:
        continue
    if "--missing" in sys.argv and (folder / f"{name}.mp3").exists():
        continue
    body = json.dumps({"text": text, "model_id": os.environ.get("ELEVENLABS_MODEL", "eleven_v3")}).encode()
    request = urllib.request.Request(
        f"https://api.elevenlabs.io/v1/text-to-speech/{voice}?output_format=mp3_44100_128",
        data=body, headers={"xi-api-key": key, "Content-Type": "application/json", "Accept": "audio/mpeg"})
    audio = urllib.request.urlopen(request, timeout=60).read()
    (folder / f"{name}.mp3").write_bytes(audio)
    total += len(text)
    print(f"{name}: {len(text)} characters, {len(audio) // 1024} KB")
print(f"Done. {total} characters used.")
