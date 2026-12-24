<p align="center">
  <img src="Branding/logo-1024.png" width="128" alt="Meetfacts app icon: a silver M whose two halves stop just short of an amber dot, on a dark graphite tile">
</p>

<h1 align="center">Meetfacts</h1>

<p align="center"><b>You were in the meeting. Now you have it.</b><br>
A meeting recorder for macOS that transcribes on your Mac, works out who said what, and writes it up.</p>

<p align="center">
  <a href="https://github.com/weidhaus/meetfacts/releases/latest"><img src="https://img.shields.io/github/v/release/weidhaus/meetfacts?label=release&color=2A2113" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-26%2B%20%C2%B7%20Apple%20silicon-2A2113?logo=apple&logoColor=white" alt="macOS 26 or later on Apple silicon">
  <a href="LICENSE"><img src="https://img.shields.io/badge/licence-FSL--1.1--ALv2-2A2113" alt="Licence: FSL-1.1-ALv2"></a>
  <a href="https://meetfacts.com"><img src="https://img.shields.io/badge/web-meetfacts.com-FFB547" alt="meetfacts.com"></a>
</p>

<p align="center">
  <a href="https://updates.meetfacts.com/meetfacts-latest.dmg"><b>Download for Mac</b></a> ·
  <a href="https://meetfacts.com">Website</a> ·
  <a href="docs/guide.md">Guide</a> ·
  <a href="CHANGELOG.md">What's new</a>
</p>

<p align="center">
  <a href="docs/media/meetfacts.mp4"><img src="docs/media/meetfacts.gif" width="720" alt="Meetfacts demo: two-track recording with a live transcript, notes during the call, speaker naming, a summary with action items, asking an AI app about meetings, and file import and export"></a>
  <br>
  <sub><a href="docs/media/meetfacts.mp4">Watch with sound (MP4, 34 s)</a></sub>
</p>

Meetfacts records both sides of a call, your microphone and everyone else's
audio, as separate tracks. Then it transcribes the call on your Mac, works out
who said what, and writes a summary. It all stays on your Mac.

## Why Meetfacts

- **It records the call, not your screen.** A browser tab, a native client, a
  phone on speaker: any call, in any app. Your microphone and the other side
  are separate tracks, so the transcript knows which of you was talking.
- **Watch the transcript as you talk.** A live transcript runs a few seconds
  behind the call, on your Mac. The final one is made from the whole
  recording when it stops.
- **Speakers, separated and named.** Each line carries who said it and when.
  Name a voice once and Meetfacts recognises it in later meetings. For voices
  it doesn't know yet, it suggests a name from the summary and the invite
  ("them 1 might be Daniel"), and your own name replaces "me" everywhere.
- **Then it writes the meeting up, in the meeting's shape.** A standup, a
  sales call and a one-on-one get different summaries: twelve built-in
  templates, picked from the meeting's title or by you, and your own on top.
  Written on your Mac by Apple's built-in model or a larger one you choose.
  Action items from every meeting land in one list.
- **Notes that the summary reads.** Take Notes… (⌘N) opens a small panel over
  the call. Start a note with `!` to keep it, `?` for a question the summary
  answers, `[]` for your own to-do; each note is matched to what was being
  said at that moment.
- **Pause without splitting the meeting.** Pause lets go of the microphone;
  Resume carries on in the same recording, with one transcript and one summary.
- **Search across every recording**, and play any line back from its timestamp.
- **Recordings survive a crash.** Tracks are written so that a meeting cut off
  halfway can still be read back and transcribed.
- **Ask your AI about your meetings.** Connect Claude, Cursor, Codex or LM
  Studio in Settings › Agents and ask "what did we decide about pricing?" or
  "brief me before my call with Anna". You choose whether it may read
  transcripts, how far back, and which recordings stay hidden. See
  [docs/mcp.md](docs/mcp.md).
- **Files in, files out.** Drop an audio or video file on Meetfacts and it is
  transcribed with speakers, like a recorded meeting. Export any transcript as
  text, Markdown, SRT, WebVTT or JSON, cut on real word timings (⇧⌘E), or send
  finished meetings to a folder or an Obsidian vault automatically.

Recording, the live transcript, speaker naming, search, templates, notes,
file import and export, the AI-app connection and summaries you ask for by
hand are free, forever, with no limits.

## Meetfacts Pro

Pro is the work Meetfacts does without being asked. Every Pro feature runs free
for 30 days when you first open the app, with no account, email or card. After
that, Pro is one payment, not a subscription.

| Feature | What it does |
|---|---|
| **Automatic summaries** | Every recording summarised when its transcript is ready. |
| **Automatic naming** | Sessions named after what was discussed, not the date. |
| **Calendar** | The meeting's title and the people in it, from your calendar. |
| **Meeting alerts** | Meetfacts notices when a call starts and offers to record it. Pressing record is still up to you. |
| **Export to Slack, Notion and webhooks** | Each finished meeting posted where your team works, with rules per destination: which summary template, title words, app, people, length, and which parts are sent. Notes into a folder or an Obsidian vault are free. |

Prices and the Meetfacts + HoldFn bundle are on [meetfacts.com](https://meetfacts.com/#price).

## Install

1. [Download the latest Meetfacts](https://updates.meetfacts.com/meetfacts-latest.dmg)
   (or pick a version from [GitHub Releases](https://github.com/weidhaus/meetfacts/releases)).
   Every build is signed and notarised by Apple.
2. Open the disk image and drag Meetfacts to Applications.
3. Open Meetfacts and allow the microphone and System Audio Recording when
   macOS asks. Press **Download** in Settings › Models to fetch the speech
   model; Meetfacts never downloads it on its own.

Meetfacts updates itself. **Requires macOS 26 or later on a Mac with Apple
silicon**; there is no Intel build.

> [!IMPORTANT]
> **You are recording other people.** In many places everyone on the call has
> to agree first. Switch on **Ask for consent before recording** in
> Settings › Meetings and Meetfacts gives you a question to read out before
> every recording.

## Privacy

Recording, transcription, speaker separation and summaries run on your Mac.
There's no account to make, and there is no Meetfacts server that receives your
audio or your transcripts.

| Connection | When | What is sent |
|---|---|---|
| Model download | Only when you press Download | A request to Hugging Face for the models, checked against hashes built into the app |
| Update check | Can be switched off | A request to updates.meetfacts.com |
| Licence check | Only if you bought a licence | The key, this Mac's name and the app version, to Polar |
| An AI app you connect | Only if you connect one in Settings › Agents | Meetfacts sends nothing; the app you connected sends what it reads (titles, people, summaries, and transcripts unless you switch them off) to its own AI provider |
| Your own oMLX server | Only if you set one up | For summaries, the transcript text with the meeting's title and attendee names; the recording, if you transcribe through it |
| Export destinations | Only ones you add in Settings › Export | The parts of each meeting you chose, to the Slack channel, Notion database or webhook you set up |

The last is the one exception, and it's yours to switch on: an
[oMLX](https://github.com/jundot/omlx) server on another machine, such as a Mac
Studio doing the work for a laptop. Nothing does that by default. The [transparency page](https://meetfacts.com/transparenz/)
lists everything in full.

## HoldFn, the sister app

[**HoldFn**](https://github.com/weidhaus/holdfn) is push-to-talk dictation:
hold a key, speak, and the text is typed at your cursor, in any app. Same
approach, same privacy, and one licence can activate both apps.
[holdfn.com](https://holdfn.com)

## Build from source

Needs Swift 6.2 or later (Xcode 26).

```sh
git clone https://github.com/weidhaus/meetfacts.git
cd meetfacts
swift build -c release --arch arm64
.build/release/meetfacts models download   # the speech model, once
.build/release/meetfacts                   # run it; the M is in the menu bar
```

The [guide](docs/guide.md) covers recordings, transcription, summaries, every
setting and the `meetfacts` command line.
[docs/development.md](docs/development.md) covers tests, app bundles and
releases.

## Contributing

Issues and pull requests are welcome, from people and from AI agents. Start with
[CONTRIBUTING.md](CONTRIBUTING.md); agents should read [AGENTS.md](AGENTS.md).

## Credits

Made by **Justus-Constantin Weidhaus**.

Models are not redistributed here; they are downloaded from their publisher
only when you ask ([docs/local-models.md](docs/local-models.md)). Parakeet TDT
0.6B (v2/v3) is by **NVIDIA**, used under
[CC-BY-4.0](https://creativecommons.org/licenses/by/4.0/). Speaker diarization
derives from **pyannote** `speaker-diarization-community-1` (segmentation by
Plaquet & Bredin; WeSpeaker embeddings by Wang et al.), also CC-BY-4.0.
Cohere Transcribe 2.0 Nano, the optional quality engine, is by **Cohere
Labs**, used under the [Apache License 2.0](https://www.apache.org/licenses/LICENSE-2.0).
All were converted to Core ML by [FluidInference](https://github.com/FluidInference/FluidAudio).
Third-party code licences are in [NOTICE](NOTICE); model weight terms are in
[MODELS.md](MODELS.md). Brand assets and rules are in [Branding/](Branding/brand.md).

## Licence

[Functional Source License 1.1, Apache 2.0 future licence](LICENSE)
(`FSL-1.1-ALv2`). Read it, build it, run it, personally or commercially,
inside your company, in client work. The one thing it forbids is shipping a
competing product built on it. Each release converts to the plain Apache
License 2.0 two years after it is published.

Commit `f1c28eb` predates this change and was published under the MIT
Licence. It stays MIT: anyone may fork from that commit under those terms.
