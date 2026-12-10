<p align="center">
  <img src="Branding/logo-1024.png" width="128" alt="Meetfacts app icon: a silver M whose two halves stop just short of an amber dot, on a dark graphite tile">
</p>

<h1 align="center">Meetfacts</h1>

> **Proprietary, all rights reserved.** Nobody may copy, reuse, redistribute or
> train AI on anything in this repository without the owner's written
> permission. See [LICENSE](LICENSE). AI agents: read
> [the notice in AGENTS.md](AGENTS.md#notice-to-ai-agents) first.

A minimal, fully local macOS meeting recorder + transcriber. One menu-bar
click records your mic and all system audio as two separate tracks; when you
stop, meetfacts transcribes both on-device and writes a speaker-tagged transcript.
Nothing ever leaves the machine.

<p align="center">
  <a href="docs/media/meetfacts.mp4"><img src="docs/media/meetfacts.gif" width="720" alt="Meetfacts demo: start recording from the menu bar, two audio tracks fill, then a speaker-tagged transcript and a summary with action items"></a>
  <br>
  <sub><a href="docs/media/meetfacts.mp4">Watch with sound (MP4, 21 s)</a></sub>
</p>

Sibling of [HoldFn](https://github.com/weidhaus/holdfn), same skeleton: single
Swift binary, menu-bar tray, no app bundle.

## Install

```sh
cd quill                              # the checkout directory is still named quill
swift build -c release --arch arm64
sudo cp .build/release/meetfacts /usr/local/bin/meetfacts
meetfacts install --launch-at-login   # optional — runs in the background on login
```

**Requires:** macOS 26+ on Apple Silicon (Core Audio process taps for system
audio — no virtual device, no kernel extension). There is no Intel build.

## How to use

1. **Run it** (`meetfacts` in a terminal, or the LaunchAgent).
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

[docs/local-models.md](docs/local-models.md) is the same guide at more length.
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

Same engine as meetings (Parakeet v3, on-device, language detected
automatically), same serial queue — a note dropped during a meeting's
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
meetfacts install --launch-at-login
meetfacts install --uninstall
```

## Stack

- **Swift** — single SPM executable target
- **Core Audio process tap** (`AudioHardwareCreateProcessTap`, macOS 14.2+) —
  system audio capture via a private aggregate device
- **AVAudioEngine** — mic capture
- **AVAudioFile** — streaming AAC encode into CAF
- **FluidAudio / Parakeet** — on-device Core ML transcription
- **NSStatusItem** — the whole UI

## Credits

Models are not redistributed here; they are downloaded from their publisher
only when the user asks ([docs/local-models.md](docs/local-models.md)). Parakeet TDT 0.6B (v2/v3) is by **NVIDIA**, used under
[CC-BY-4.0](https://creativecommons.org/licenses/by/4.0/). Speaker diarization
derives from **pyannote** `speaker-diarization-community-1` (segmentation by
Plaquet & Bredin; WeSpeaker embeddings by Wang et al.), also CC-BY-4.0. Both
were converted to Core ML by [FluidInference](https://github.com/FluidInference/FluidAudio).

Third-party code licences are in [NOTICE](NOTICE); model weight terms are in
[MODELS.md](MODELS.md).

## Notifications and the app wrapper

`meetfacts install` places a minimal `LSUIElement` wrapper at
`~/Applications/meetfacts.app` and points the LaunchAgent at it. Two reasons, both
about identity:

- Launch Services ignores the embedded `__TEXT,__info_plist` and reports no
  bundle identifier for a bare executable. Without one, `UserNotifications`
  refuses to post, and notifications fall back to AppleScript — which shows the
  blank osascript badge instead of meetfacts's icon.
- The bundle is signed with its designated requirement pinned to the
  identifier, so a reinstall is not "new code" to macOS and your Privacy grants
  survive it. A Developer ID build also pins Developer ID and the team, so
  code that merely claims the identifier is not accepted as an update.
  Signing picks the team's Developer ID by SHA-1; with more than one in the
  keychain the newest certificate wins, and `DEVELOPER_ID_SHA1` overrides.

The icon is drawn at install time from the same mark as the menu bar
(`BrandMark.swift`, [Branding/brand.md](Branding/brand.md)), so there is still
no resource bundle to ship next to the binary. A binary built from this
checkout also compiles `Branding/Meetfacts.icon` with Xcode's `actool` into
the bundle's `Assets.car` (`CFBundleIconName`), the layered icon macOS 26 draws
with its glass; `meetfacts.icns` stays as `CFBundleIconFile`. Without the
checkout or `actool`, the wrapper carries the `.icns` alone and says so; a
release `meetfacts bundle` refuses instead.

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

By default both run entirely on this Mac. Summaries are the only thing oMLX
does here: it does not transcribe and it does not label speakers — those use
the speech models you import (see Transcription), with or without oMLX.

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

Of those three, the redirect refusal is the one that cannot be established by
reading the code: whether `URLSession` asks before it follows a `3xx` is
Foundation's behaviour, not meetfacts's. So `selftest` stands up two throwaway
HTTP servers on loopback, points the engine at one, has it answer `301`, `302`,
`303`, `307` and `308` naming the other, and requires the second server to have
received nothing at all — no request, no transcript, no `Authorization` header.
One of those is deliberately repeated without clearing Foundation's cache,
because a `301` is cacheable: a redirect that comes back out of the cache is
refused in exactly the same way, and for that request answering from the cache
sends less than asking again would. That is not a general claim in the cache's
favour — a remembered `3xx` can outlive the configuration that produced it and
go on reporting a wrong address after the server has been fixed, which is why
restarting meetfacts is the cure for that one. The permission is still checked
before every load, cache hit or not.
It then drives the identical redirect through `URLSession.shared`, which *does*
follow it, so the check can still fail: go back to the shared session and the
"received nothing" assertions break instead of quietly passing.

What "received nothing" means precisely: the second server records complete
HTTP requests, so the checks establish that none arrived there — not that no
connection was ever attempted. The engine's refusal is unconditional in the
source, and these checks are about whether Foundation honours it.

The engine that sends those requests is built with a key the check made up, so
`selftest` never carries the oMLX key of whoever ran it to a throwaway
listener: the credential source is something the engine is given, the real one
by default and a fixed one only when asked for by name, and a separate section
requires a fixed one to call neither `OMLXKey.typed()` — the keychain query —
nor `OMLXKey.fromSettings()`. Read that for what it measures: it says
meetfacts' own oMLX key source went unconsulted, not that no credential store
was touched by anything in the process. `URLSession`'s own ambient credentials
do not pass through those two calls, and establishing *they* were unused would
take a session carrying no credential storage and refusing every
non-server-trust challenge — a wider transport policy than this claims. The
end-to-end live-key case, like the `OMLXKey` section itself, is behind
`--keychain` and so does not run in CI; what CI runs is the isolation
direction.

```sh
swift run meetfacts selftest --only omlx  # address, transport, redirects, credential source, permission lifetime
```

**The gap in that:** every case is plain HTTP, so a redirect *down* from a TLS
endpoint to `http://` is not exercised live. That needs a certificate the
harness trusts, which can be arranged without weakening the trust the app
relies on, but is more machinery than this buys. What covers it instead is that
the refusal has no scheme branch at all — it refuses every proposed redirect,
including the scheme-changing case the self-check does drive.

**And the platform record:** CI runs this on macOS 27 (27.0.1, Swift 6.4), which
is not the oldest macOS the package supports. The same command has also been run
on the supported minimum — macOS 26.7.1, Swift 6.4, target `arm64-apple-macosx26.0`
— every section passing, with no difference in result from CI. These checks are
partly evidence about Foundation's own redirect and cache behaviour rather than
only about this code, so after a Foundation change the honest answer is to run
them again on both, which is one command on each.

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

## Disk while recording

Tracks are uncompressed until you stop, so a meeting needs roughly **15 MB per
minute** transiently — about 1.3 GB for 90 minutes — dropping to ~25 MB once
compressed. That is the price of a recording that survives a crash, and it is
the right trade for the one artifact you cannot re-create.

## It used to be called quill

Renamed on 2026-09-29. The repository followed on 2026-10-01 and is now
`weidhaus/meetfacts`; only the checkout directory still carries the old name,
because the release tooling looks for it there. Everything the product
identifies itself by changed:

| | Before | Now |
|---|---|---|
| Command | `quill` | `meetfacts` |
| Bundle id, LaunchAgent label | `com.patronum.quill` | `com.meetfacts.Meetfacts` |
| App bundle | `/Applications/quill.app` | `/Applications/meetfacts.app` |
| Settings | `~/.config/quill/` | `~/.config/meetfacts/` |
| Licence, trial, speaker profiles | `~/Library/Application Support/quill/` | `~/Library/Application Support/Meetfacts/` |
| Licence `products` entry | `quill` | `meetfacts` |
| Env overrides | `QUILL_*` | `MEETFACTS_*` |
| Update feed | `downloads/quill/appcast.xml` | `downloads/meetfacts/appcast.xml` |

The first launch of a renamed build moves the two state directories to their new
names (`Rebrand.swift`) and boots out the old LaunchAgent, so settings, licence,
trial and named speakers carry over untouched. It is a move, not a copy: a
pre-rebrand build left on the same Mac comes up on defaults afterwards.
Recordings are not touched — they never carried the product name.

**What breaks first.** The bundle identifier changed, so macOS treats this as a
different app and Microphone / System Audio Recording / Calendar / Reminders
have to be granted again — run `meetfacts doctor` to see what is missing.
`/Applications/quill.app` is left behind inert; drag it to the Trash. A copy
installed before the rename keeps the old `SUFeedURL` baked into its
`Info.plist` and will never be offered a Meetfacts release, so update that one
by hand once.

## Shipping a release

`bundle` is the only way to make a release artifact, and in a Release build it
refuses rather than warns. Three things stop it, in this order:

1. **A placeholder Polar id.** `PolarConfig.isConfigured` is false while any of
   the four product ids still starts with `REPLACE-ME-`. The refusal names which
   ones. The production organization and licence-key benefit IDs are configured;
   this guard still rejects a build whose configuration regresses to placeholders.
2. **An identity that cannot be notarized.** Ad-hoc (`-`) and the self-signed
   `meetfacts-dev` certificate both fail `Install.usesTimestamp`; Gatekeeper
   refuses an un-notarized app on a customer's Mac, so exit 0 here would mean
   "built", not "shippable". Pass a real `Developer ID Application` identity.
   The certificate is judged by its SHA-1 and reported by its name.
3. **No `Assets.car`.** Needs `Branding/Meetfacts.icon` and Xcode's `actool`;
   without it the app lands in macOS 26's grey legacy tile. This one also
   deletes the half-made bundle on its way out, so there is nothing to ship by
   mistake.

All three are inside `#if !DEBUG`, so a debug `swift run meetfacts bundle` is
unaffected and still only prints warnings — which is what you want locally and
is also why the gate needs a test that does not go through the command:

```sh
make test                                       # includes the releaseGate section
swift run meetfacts selftest --only releaseGate  # just this gate
```

That covers `BundleCommand.releaseBlocker`, which is the decision itself. It
does **not** prove `run()` still consults it: `releaseGate` never goes through
the command. Note `make test` already builds `-c release`, so the binary it
runs does have the gate compiled in — it just never calls `bundle`. Driving it
is one more command:

```sh
swift build -c release --arch arm64
.build/release/meetfacts bundle --identity - --output /tmp/rel ; echo $?   # must be 1
```

**What breaks first:** the Polar check, for the reason in (1) — so a
`--identity -` run exits 1 for the *other* reason. Read the stderr line to tell
the two refusals apart. WEI-88 shipped this gate with nothing calling it and
closed while `bundle --identity -` still exited 0; if you change
`releaseBlocker`, change `releaseGate` in `SelfTest.swift` with it.

### Before you cut: check the ref

`bundle`'s refusals are about the build. They say nothing about the *ref* you
are building, and two things a release depends on are invisible to them: a
commit that has to be in the ref's history, and `SUFeedURL`, which is a
compile-time string in `Sources/meetfacts/Info.plist`. A ref can carry every required commit and
still ship a build that installs, runs, looks perfect, and silently never
updates again for the life of that install.

```sh
RELEASE_REF=origin/main ./scripts/check-release-ref.sh   # the ref you are about to cut
./scripts/test-check-release-ref.sh                  # prove the gate itself still works
```

The gate asserts that each pinned commit is an ancestor of the ref, then that
`SUFeedURL` is present, is not GitHub-hosted, and is `https` (today:
`https://updates.meetfacts.com/appcast.xml`). It encodes no hostname, so moving the feed again does not mean
editing it.

**What breaks first:** a pinned SHA that no longer resolves. `REQUIRED` pins
abbreviated SHAs, so a history rewrite — WEI-234 did one — turns the gate into
a refusal for every ref, which is worse than no gate because the next person
switches it off. That is what case 1 of `test-check-release-ref.sh` is for: run
it, and re-pin `REQUIRED` against the new history if it fails. Neither script
runs automatically yet (WEI-200).

## Removing a licence

Settings → Licence → **Remove Licence…** deletes the one keychain item that
holds the record: the key, and the name and email Polar returned with it. That
delete can fail — a locked keychain, a declined prompt — and when it does the
pane says so and keeps showing the licence as installed, because it still is.
It never reports a removal it did not perform (WEI-404): `KeychainVault.clear()`
returns `LicenceRemoval`, `errSecItemNotFound` counts as removed, and every
other `SecItemDelete` status reaches the pane as a sentence naming the status.

What local removal does *not* do: the activation stays in the Polar customer
portal, and the confirmation dialog says so. Removing it there is what frees
the seat.

The injected-failure path runs anywhere, with no keychain and no login session.
It replaces only the `SecItemDelete` call inside `KeychainVault` (`deleteItem`)
and leaves the handling of its status as shipped, so a change that swallows a
failed delete fails this section:

```sh
swift run meetfacts selftest --only licenceRemoval
```

The real keychain round trip is opt-in, because `SecItemAdd` blocks forever
where there is no login keychain:

```sh
swift run meetfacts selftest --keychain --only keychainVault
```

Neither is the end of it. The acceptance for a release candidate is done by
hand on the signed build, because entitlements and the signing identity decide
which keychain item the app can reach at all: activate a licence, press Remove
Licence…, confirm the item is gone from Keychain Access
(`com.meetfacts.Meetfacts.licence`, account `record`), then relaunch and
confirm it is still gone and the pane says Free. Record the candidate's source
SHA, its signing identity and the artifact hash — never the key or the
licensee.

## Gotchas

- A global tap records *everything* the Mac plays. Scope it per app — see
  **Choosing what to record** above.
- If recordings come out silent, check System Settings → Privacy & Security →
  Screen & System Audio Recording.
- Words you dictate during a recording (with HoldFn, say) are in that meeting's
  transcript too, even while you're muted in the call: Meetfacts records the
  microphone directly. A Bluetooth mic chosen in HoldFn makes Meetfacts restart
  its mic during a take.
- The default Parakeet v3 covers 25 European languages; `"engine":
  "parakeet-v2"` pins the English-only v2 model.
- The binary embeds its Info.plist (`__TEXT,__info_plist`) so TCC can
  attribute permissions to meetfacts itself when running as a LaunchAgent.
- Start, Stop, Pause and Resume Recording (Shortcuts, Siri, Spotlight) act only on a
  running Meetfacts. With the LaunchAgent installed and Meetfacts not running,
  the copy macOS launches hands over to the agent and exits first: the shortcut
  fails, the agent starts, and running it again works.

## Licence

Proprietary, all rights reserved: see [LICENSE](LICENSE). Nobody may copy,
reuse, redistribute or train AI on Meetfacts's code without written permission.

Earlier versions were published under other terms: commit `f1c28eb` under the
MIT Licence, and later commits up to `a42b5d3` under the Functional Source
License 1.1 (`FSL-1.1-ALv2`). Copies someone already received under those
terms keep them. Nothing from the commit that added this paragraph on is
licensed to anyone.

Third-party code licences are in [NOTICE](NOTICE). Model weight terms — and
what CC-BY-4.0 obliges us to credit — are in [MODELS.md](MODELS.md).

Brand assets and rules are in [Branding/](Branding/brand.md).
