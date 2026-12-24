# Meetfacts guide

The [README](../README.md) says what Meetfacts is. This is the reference:
where recordings go, how transcription and summaries work, every setting, and
the `meetfacts` command line. The app's menu bar and Settings cover the
everyday parts; the config file and the command line are for when you want
more.

## How to use

1. **Open Meetfacts.** It lives in the menu bar. From a source build, run
   `meetfacts` in a terminal, or install the LaunchAgent.
2. **Click the M in the menu bar → Start recording.** First use prompts
   for microphone and System Audio Recording permissions. While recording, the
   M turns heavy and red, the menu shows a running elapsed counter, and macOS
   shows the purple recording indicator.
3. **Click → Stop recording** when the meeting ends. Transcription starts
   automatically (the menu shows progress); a notification fires when the
   transcript is ready.

4. **Play it back** from the sessions window. A transport sits under the
   session title; the two tracks are mixed live, each can be muted on its own,
   and clicking any timestamp in the transcript plays from there.

Each session lands in `~/Recordings/<yyyy.MM.dd-HHmm>/`:

| File | Contents |
|---|---|
| `mic.caf` | your side (LPCM while recording, AAC once stopped) |
| `system.caf` | everything the Mac played — the other side of the call (same) |
| `meta.json` | start/end timestamps, duration, per-track start offsets, pauses |
| `pauses.json` | where a paused recording was paused, kept while it records so a crash keeps them |
| `transcript.json` | canonical transcript — engine provenance + timed, speaker-tagged segments |
| `transcript.md` | the same transcript rendered for reading |
| `meeting.json` | title, platform, organiser and attendees, when known |
| `summary.md` / `summary.json` | decisions, action items and notes, when enabled |
| `transcribe.log` | transcription progress/errors for this session |

Two tracks on purpose: speech models do better on clean single-source audio,
and mic-vs-system is free two-party diarization — `me` vs `them` with no
speaker-identification model.

CAF on purpose, and **LPCM while recording**: AAC keeps its packet boundaries
in a chunk written only when the file is closed, so a recording interrupted
mid-meeting is undecodable — the audio sits on disk and no tool can read it.
LPCM has a fixed frame size, so any prefix of the file reads back fine. On a
clean stop the tracks are compressed to AAC (roughly 50x smaller) *after*
meta.json is written, so a failure there costs disk space rather than the
recording. A session interrupted before meta.json exists is rebuilt from the
tracks on next launch, marked `"recovered": true` with unknown track offsets.

## Transcription

Built in and on-device. The default engine is **Parakeet TDT 0.6B v3**
(25 European languages) via [FluidAudio](https://github.com/FluidInference/FluidAudio)'s
Core ML port — roughly 20 seconds per hour of audio on Apple Silicon. Set
`"engine": "parakeet-v2"` in config for the English-only v2 model.

For a more accurate transcript, choose **Quality** under Settings › Models,
or set `"engine": "cohere-nano"`: Cohere Transcribe 2.0 Nano, 14 languages,
recognised as it goes, so a meeting that switches between German and
English is written in both. It is slower than Parakeet and its download is
about 943 MB. While you record, the live transcript still comes from
Parakeet v3 if that is installed, and there is none if it is not; the
transcript after you stop is Nano's.

**Meetfacts does not include the models, and downloads them only when you ask.**
Settings › Models in the app downloads each one at the revision Meetfacts
recognises, checks it and installs it. If [HoldFn](https://github.com/weidhaus/holdfn)
already downloaded the speech model, Download copies HoldFn's files instead,
after the same check, and nothing is fetched. The same from Terminal:

```sh
meetfacts models download              # what Download in Settings › Models does
meetfacts models guide                 # the steps for downloading them yourself instead
meetfacts models import <folder>       # check a folder you downloaded and copy it in
meetfacts models status                # what is installed
meetfacts models check                 # transcribe a spoken test sentence, network off
```

[docs/local-models.md](local-models.md) is the same guide at more length.
Until the speech model is installed, recordings are still made and kept; they
are transcribed as soon as it is installed from Settings › Models, or the next
time meetfacts starts after an import in Terminal. A missing,
incomplete or altered model is reported with what to do about it — meetfacts
never fetches a replacement. `meetfacts doctor` says whether the models are
installed, so you find out before an important meeting rather than after.

The system track is also speaker-diarized (FluidAudio's offline pipeline; its
models are installed the same way and are optional), so multi-party calls come
out as `them 1`,
`them 2`, … instead of one undifferentiated `them`. Name a voice once —
`meetfacts speakers name "them 2" "Andres"` — and the transcript is rewritten
*and* the voice is remembered in `~/.config/meetfacts/speakers.json`, so future
meetings label that person by name automatically. `meetfacts speakers list`
shows the detected voices with sample lines. Disable with
`"transcription": { "diarization": false }`.

Each track is transcribed separately, shifted by its start offset so both
share one clock, and merged by timestamp. Jobs run in a serial queue — you can
start a new recording while the last one transcribes. Unfinished jobs resume
on next launch (the filesystem is the queue: a session with `meta.json` but no
`transcript.json` is pending). Failures append to the session's
`transcribe.log` and never block later jobs.

The engine sits behind a small protocol; a Whisper engine (WhisperKit
large-v3-turbo) is planned as the fallback / re-transcription option.

## Voice notes

A drop folder for audio that was not recorded by Meetfacts — WhatsApp voice
notes, mostly. Off until you switch it on, from the menu bar under
**Voice notes › Transcribe dropped audio** — the same submenu sets Markdown
output, shows the folder and moves it — or from Terminal:

```sh
meetfacts config --voice-notes on
launchctl kickstart -k gui/$UID/com.meetfacts.Meetfacts
```

Then drop `.opus`, `.ogg`, `.m4a`, `.mp3` or `.wav` files into
`~/Transcribe/Inbox` — or onto the M in the menu bar, which copies them there
and leaves the originals where they were. While audio is over the M, a card
under it says what letting go will do: how many notes, how long, where the
text goes, what will be skipped. The card takes drops too:

| Folder | What lands there |
|---|---|
| `Inbox` | where you drop audio |
| `Output` | `<name>.txt`, named like the audio — or `<name>.error.txt` when it failed |
| `Done` | audio that was transcribed |
| `Done/failed` | audio that was not; move it back into `Inbox` to retry |

Same engine as meetings (the one chosen under Settings › Models, on-device,
language detected automatically), same serial queue — a note dropped during a meeting's
transcription waits its turn. A file is picked up once two looks two seconds
apart see the same size, so a note still being copied in is not transcribed
with its end missing. A notification says when each one is done.

Ogg Opus, which is what a WhatsApp voice note is, is read by macOS itself
(seen on 26.7.1; `meetfacts selftest --only voiceNoteOgg` says whether this
Mac can). No ffmpeg. `~/Transcribe` rather than a folder in `~/Documents` on purpose:
Documents, Desktop and Downloads ask for permission per app, and a folder
outside them never does.

```json
"voice_notes": { "enabled": true, "folder": "~/Transcribe", "markdown": false }
```

`markdown: true` writes `<name>.md` with a date header instead of `.txt`; the
date comes from the file name when it carries one
(`WhatsApp Audio 2026-10-26 at 13.16.42`, `PTT-20261026-WA0001`), otherwise
from the file.

## Summaries

```sh
meetfacts summarize                      # summarize the most recent session
meetfacts summarize --enable             # and do it automatically from now on
meetfacts summarize --models             # list what oMLX is serving
meetfacts summarize --model <name>       # choose one of them
```

Produces `summary.md` and `summary.json` beside the transcript: an overview,
decisions actually made, action items with owners where the transcript makes
them clear, and notes.

Two engines, in preference order, because no single one is available to
everybody:

| Engine | Cost |
|---|---|
| **Apple on-device model** | Nothing to install, no download, no network — but needs Apple Intelligence switched on |
| **A model served by oMLX** | Reads more of a long meeting at once, at the price of installing [oMLX](https://github.com/jundot/omlx) and a model download in its dashboard |

By default both run entirely on this Mac. oMLX can also transcribe, if you
choose one of its speech models in Settings › Models; it never labels
speakers — that uses the speech models you import (see Transcription), with
or without oMLX.

oMLX is normally on this Mac, but it does not have to be — `omlx_host` points
meetfacts at a server on your own network, for the case where a Mac Studio does the
work for a laptop. That is the one setting that moves a transcript off this
machine, and the Model settings say so plainly whenever it is set.

When it is set, the connection is HTTPS unless you deliberately make it
otherwise. A typed address with no scheme becomes `https://`; plain `http://`
is kept only for oMLX on this Mac. An `http://` address on another machine is
allowed to be configured — a Mac Studio under the desk has no certificate —
but nothing is sent to it until you say so once, in Settings → Model, under a
warning that names what would cross the network unencrypted: the transcript,
the meeting title, the attendees' names and your oMLX API key. The permission
is recorded against that exact address and withdrawn when it changes.

Three things follow from that permission being for one address. It is re-read
from the config file before every request, so withdrawing it in Settings →
Model stops the next one — not the next summary, which on an hour of
transcript is a dozen requests several minutes apart. A redirect is never
followed: a server that answers `302` or `307` is naming an address nobody
agreed to, so the request ends there and is reported as the wrong address it
is. And a request already sent cannot be recalled — withdrawing the permission
stops what has not gone yet, and nothing more.

Weights are **gigabytes and never download on their own** — meetfacts has no model
download of its own at all; models are added in oMLX's dashboard. Summaries are
off by default for the same reason.

Transcripts longer than a model's context are condensed section by section
first, splitting on speaker boundaries so a turn is never cut in half, then
summarized from those notes. Truncating would be simpler and would silently
throw away the end of the meeting.

A summary is a guess; `transcript.md` is the record. `summary.json` names the
engine that produced it, and a summary that fails never costs you the
transcript — it is generated after, never instead.

## Export

Settings › Export sends finished meetings on: a **folder** (an Obsidian vault,
say), a **Slack channel** (incoming webhook), a **Notion database** (internal
integration token) or any **webhook** (Zapier, Make, n8n, your own script).
Nothing is sent anywhere until you add a destination. Folders are free; the
rest are Pro.

Each destination has its own:

- **When.** Automatically, after the summary (or after the transcript when
  summaries aren't automatic), each meeting once; or only from the **Send**
  button above a recording.
- **Which meetings.** Summary template, words the title has or must not have,
  the app (Zoom, Google Meet…), people in the meeting, a minimum length, only
  meetings with action items. Empty rules take every meeting.
- **What.** Details, people, overview, decisions, action items (optionally
  only open ones), key points, template sections, your notes, the transcript.
  A part you leave out is not sent at all.

The editor previews exactly what the most recent meeting would look like, and
says which rule would stop it.

**Folders** get one Markdown note per meeting with front matter Obsidian and
Dataview read (`title`, `date`, `duration_minutes`, `app`, `people` as
`[[links]]`, `template`, `tags`, `meetfacts_id`). Subfolder and file name take
`{date} {time} {year} {month} {day} {title} {app} {template}`. A note you edit
is never overwritten; a new summary updates one you haven't touched.

**Webhooks** receive `POST` JSON with `"schema": "meetfacts.meeting/1"`. With a
signing secret, check `X-Meetfacts-Signature: sha256=<hex>`, the HMAC-SHA256
of `<X-Meetfacts-Timestamp>.<raw body>`. Plain `http://` is allowed only to
this Mac. Server errors and rate limits are retried twice; a `4xx` is not.

URLs, tokens and secrets are kept in the keychain, not in config.json. What
went where is recorded in the recording's `exports.json`.

## Meeting context

meetfacts can work out what meeting a recording belongs to, and nudge you when one
starts without a recording running — the failure that costs you a transcript.

```sh
meetfacts meeting                     # what meetfacts can tell right now
meetfacts meeting --enable-calendar   # grant calendar access and turn it on
```

Three signals, none requiring Accessibility:

- **An app capturing your microphone.** The strongest one, and the only thing
  that catches Google Meet in a browser without a calendar — no amount of
  app-versus-browser reasoning separates a call from a video, but a call holds
  your microphone and a video does not. It asks *which* app is capturing rather
  than whether the device is busy, because holdfn holds the microphone open for
  its whole idle window and would otherwise look like a permanent meeting.


- **Apps playing audio** — Zoom, Teams, Webex, FaceTime, Slack, Discord. A
  browser is deliberately *not* enough on its own here, since Chrome plays
  audio for a video just as readily as for a call.
- **The calendar**, when enabled — title, organiser, and **attendee names**,
  which exist nowhere else. Not in the audio, not in a window title, only in
  the invite.

Calendar access is **off by default** and never requested until you run
`--enable-calendar`. Without it you still get recording, transcription,
diarization and the nudge; what you lose is attendee names.

A reminder needs the signal to hold across several checks before firing.
Slack and Discord play audio for notification dings, not just calls — the
difference between a ding and a meeting is that a meeting keeps making noise.
meetfacts nudges once per meeting, never while already recording, and
`"meeting_reminders": false` turns it off.

```sh
meetfacts notify --test    # check notifications appear and carry meetfacts's icon
```

When anything is known, it lands beside the transcript as `meeting.json`, with
a `sources` field recording whether it came from the calendar, the audio, or
both — so a transcript never implies more certainty than it has.

## Choosing what to record

```sh
meetfacts devices        # microphones, and the apps currently playing audio
```

Both are also in the menu bar, rebuilt each time you open it, since devices and
audio processes come and go.

**Microphone.** Follows the system input by default; pick another with
`"input_device": "<uid>"` in config or from the menu. The uid is resolved when
recording starts, not when you choose it, so a Bluetooth headset that happens to
be off falls back to the system default and a meeting still records.

**System audio.** A global tap records notification chimes, music, and whatever
is playing in another tab — all of it into the transcript. Scope it instead:

```json
{ "system_audio": { "mode": "only", "apps": ["com.google.Chrome", "com.discordapp.Discord"] } }
```

`mode` is `all` (default), `only`, or `exclude`; `apps` are bundle ids from
`meetfacts devices`.

Electron apps play audio through a *helper* process — Chrome's audio comes from
`com.google.Chrome.helper`, and `com.google.Chrome` never appears in the process
list at all — so meetfacts matches an app and every helper it owns. You choose
"Google Chrome" and get Chrome.

> **Scoped taps are bound at record start.** An app that begins playing *after*
> you hit record is not captured in `only` mode, and meetfacts falls back to
> recording everything if none of the chosen apps are playing yet, rather than
> silently recording an empty meeting. Start the call before you start
> recording. `exclude` mode has no such caveat and is the better choice for
> simply keeping Spotify out.

## Config

Optional, at `~/.config/meetfacts/config.json`:

```json
{
  "recordings_dir": "~/Recordings",
  "transcription": { "enabled": true, "engine": "parakeet" },
  "on_stop": "my-hook"
}
```

- `recordings_dir` — where sessions land. Resolution order: `--out` flag >
  config > `~/Recordings`. Set it without editing JSON:

  ```sh
  meetfacts config                                    # show current settings
  meetfacts config --recordings-dir ~/Meetings        # change where sessions save
  meetfacts install --launch-at-login --out ~/Meetings
  ```

  The directory is created and checked for writability when you set it, rather
  than failing at the start of a meeting. `install --out` writes to the config
  file rather than baking a path into the LaunchAgent, so changing it later is
  one command plus a restart.
- `transcription.enabled` — set `false` to just record.
- `omlx_host` — where oMLX is listening, if not `http://127.0.0.1:8000`. A
  bare `mac-studio.local:8000` works; the scheme is filled in, and for
  anything that is not this machine it is filled in with `https`. Only
  loopback — `localhost`, `127.0.0.0/8`, `::1` — keeps plain `http`, because
  that is what oMLX serves and there is no network to listen to. Only `http`
  and `https` are accepted at all. Set it from Settings → Model rather than by
  hand.
- `omlx_insecure_ok` — the one address you have agreed to use over plain
  `http://` even though it is not this machine. Until it names the same
  address as `omlx_host`, nothing is sent there at all: no transcript, no
  meeting title, no attendee names, no `Authorization` header. Settings →
  Model writes it when you press **Send Over Plain HTTP Anyway**, and clears
  it as soon as the address changes — a yes for one server is never a yes for
  the next.
- `mic_voice_processing` — Apple's echo cancellation on the mic (default off).
  Set `true` when recording meetings through the speakers, so playback doesn't
  bleed into the mic track and get transcribed twice as "me". The trade: while
  the voice unit is live, macOS ducks other playback slightly (`.min` ducking
  is configured, but it can't be zeroed). On headphones there's no echo to
  cancel, so raw capture is the better default.
- `on_stop` — shell command spawned with the session directory as its
  argument, **after the transcript is written** (or right after recording if
  transcription is disabled). Wire it to whatever comes next: summarization,
  filing, indexing.

## CLI

```sh
meetfacts                        # run the menu-bar daemon (^C to quit)
meetfacts run --out <dir>        # custom recordings root (default ~/Recordings)
meetfacts doctor                 # check permissions, recordings folder, models
meetfacts speakers list          # detected voices in the latest session
meetfacts speakers name "them 2" "Andres"   # rename + remember the voice
meetfacts mcp connect claude-desktop   # let an AI app read your meetings (docs/mcp.md)
meetfacts mcp access --transcripts off # what agents may read
meetfacts install --launch-at-login
meetfacts install --uninstall
```

## Disk while recording

Tracks are uncompressed until you stop, so a meeting needs roughly **15 MB per
minute** transiently — about 1.3 GB for 90 minutes — dropping to ~25 MB once
compressed. That is the price of a recording that survives a crash, and it is
the right trade for the one artifact you cannot re-create.

## Gotchas

- A global tap records *everything* the Mac plays. Scope it per app — see
  **Choosing what to record** above.
- If recordings come out silent, check System Settings → Privacy & Security →
  Screen & System Audio Recording.
- Words you dictate during a recording (with HoldFn, say) are in that meeting's
  transcript too, even while you're muted in the call: Meetfacts records the
  microphone directly.
- The default Parakeet v3 covers 25 European languages; `"engine":
  "parakeet-v2"` pins the English-only v2 model, and `"engine":
  "cohere-nano"` the slower, more accurate Cohere Transcribe 2.0 Nano.
- The binary embeds its Info.plist (`__TEXT,__info_plist`) so TCC can
  attribute permissions to meetfacts itself when running as a LaunchAgent.
- Start, Stop, Pause and Resume Recording (Shortcuts, Siri, Spotlight) act only on a
  running Meetfacts. With the LaunchAgent installed and Meetfacts not running,
  the copy macOS launches hands over to the agent and exits first: the shortcut
  fails, the agent starts, and running it again works.
