# Changelog

## 1.3.8 — 2026-12-16

### Changed

- Summary templates are free, as meetfacts.com says: pick a template for any summary by hand, and set up, edit or add templates in Settings › Templates, without Pro. Summaries written on their own after every recording stay Pro.

## 1.3.7 — 2026-12-16

### Fixed

- AI apps connected through Meetfacts' MCP server now list meetings by when they happened, not when they were added. An imported recording no longer shows up as the latest meeting, so asking for the latest meeting reads today's call ([#118](https://github.com/weidhaus/meetfacts/pull/118)).

## 1.3.6 — 2026-12-16

### Fixed

- A recording's microphone and system audio no longer stop and restart when HoldFn, or any other app, opens a Bluetooth headset's microphone. Meetfacts now records the microphone without opening an output device, so a headset switching to its call profile and back leaves the recording alone ([#76](https://github.com/weidhaus/meetfacts/issues/76)).

## 1.3.5 — 2026-12-16

### Added

- A Tailscale row in Settings › iPhone: Get Tailscale or Open Tailscale, and Check Again once it is set up.
- One pairing code connects Meetfacts and HoldFn on this Mac together, so the iPhone shows this Mac once.

### Fixed

- The sidebar shows each meeting's real title, from its summary, instead of "WhatsApp call" or "Google Chrome call".
- Turning on iPhone mode no longer freezes the Mac for several seconds before the pairing code appears.

## 1.3.4 — 2026-12-16

### Added

- Name suggestions for unnamed voices, from the voices Meetfacts remembers, the summary and the invite: "them 1 might be Daniel" above the transcript, with Approve or Dismiss.
- Settings › Meetings › Speakers: approve suggestions automatically when two signals agree. A name given that way waits for Keep (remember the voice) or Undo.
- Your name instead of "me" in every recording, old and new: set it in Settings › Meetings › Speakers, or by renaming "me" with "Use in every recording".
- About: report an issue, contribute, or join the HoldFn for iPhone beta, straight from the app.
- From 1.3.3, which was not released on its own: HoldFn on your iPhone can use this Mac for transcription, speakers and summaries (Settings › iPhone), and Sync my meetings with my iPhone (off by default), straight from this Mac with no cloud in between.

## 1.3.3 — 2026-12-16

### Added

- HoldFn on your iPhone can use this Mac for transcription, speakers and summaries (Settings › iPhone). Pair by scanning the code shown there; the iPhone talks to this Mac directly, also over Tailscale.
- Sync my meetings with my iPhone (Settings › iPhone, off by default): HoldFn on the iPhone lists this Mac's meetings and keeps them up to date, straight from this Mac, with no cloud in between.

## 1.3.2 — 2026-12-15

### Changed

- Settings is now a wide window with a sidebar and a Home page: Meetings and Models under Recording; Summaries, Templates, Export and Agents under After the Meeting; General, Licence and About under Meetfacts. Pages use two columns where they fit, short labels, and explanations behind ⓘ.
- Summaries asked for by hand are free. Summaries written automatically after every recording stay Pro.
- The export destination editor opens in place: where it goes, which meetings (rules as chips, added only when you need them) and what it sends, with a live preview.
- The library's top bar is calmer: the Transcript/Summary switch, Send, and a ••• menu for Copy Transcript, Show in Finder, Action Items and Speakers. It fits narrow windows.
- Calmer light colours with clearer card edges, the same as HoldFn; every text colour reads at 4.5:1 or more in light and dark.

- Transcription through oMLX now keeps timestamps and tells the voices apart, as the local Parakeet does: oMLX passes on the model's timed sentences (and, for Parakeet, timed words), and Meetfacts labels them 1, them 2, … on this Mac with the speaker models under Settings › Models › Speakers. With oMLX 0.8.6 or later, Parakeet's word timings come through and subtitle exports use them. An older oMLX sends no timings: Meetfacts then sends each stretch of speech on its own, so every stretch is timed and gets a speaker. That is coarser than Parakeet on this Mac (two people talking with no pause share a label, word timing is estimated), and Settings › Models says so.

## 1.3.1 — 2026-12-15

### Fixed

- No more “Meetfacts wants to use your confidential information” keychain prompts. The licence, trial and other saved keys move to the newer macOS keychain, which trusts every signed Meetfacts release, on the first launch after this update. Nothing to do; your licence and trial carry over.

## 1.3.0 — 2026-12-15

### Added

- A live transcript while recording: the recording's page shows what you and the other side are saying, a few seconds behind, in Settings › Meetings › While recording (on by default). On-device only; with oMLX transcription nothing is sent live. The final transcript is still made from the whole recording when it stops.
- Drop an audio or video file on Meetfacts to transcribe it, with speakers told apart. It becomes a session in the library like a recorded meeting. Also Transcribe File… in the menu bar, File › Import Audio or Video… (⌘O), Finder's Open With, and `meetfacts transcribe FILE --format txt|md|srt|vtt|json`.
- Export transcripts as text, Markdown, SRT, WebVTT or JSON, cut on real word timings: File › Export Transcript… (⇧⌘E).
- Export: send finished meetings to a folder or Obsidian vault (free), Slack, Notion or a signed webhook (Pro), each with its own rules and choice of fields.
- Ask Claude, Claude Code, Cursor, Codex, ChatGPT or LM Studio about your meetings: Meetfacts is now an MCP server (`meetfacts mcp`). Switch an app on in the new Settings › Agents. Tools search what was said and answer with the matching passages, read summaries and transcripts by time range, list action items across meetings and the people you meet; four ready-made prompts brief you before a conversation, list what you promised, trace decisions and digest the week. Free.
- Settings › Agents decides what agents may read: transcripts or only summaries, all meetings or only recent ones, and whether they may tick off action items and rename meetings (off by default). Hide from AI Agents in the library's menu keeps one recording away from all of them.
- Summary templates: a summary now takes the shape of the meeting. Twelve built-ins (General, One-on-One, Standup, Project Status, Sales Call, Customer Interview, Job Interview, Kickoff, Brainstorm, Retrospective, Formal Minutes, Lecture or Talk), picked from words in the meeting’s title or chosen per meeting; “Use for every …” remembers a recurring meeting. The summary says which template it used and why. Edit any template, or make your own, in Settings › Summaries: sections, what goes in each, order, instructions and title words. Templates are files you can share. `meetfacts summarize --templates` / `--template <id>`.
- Notes during a meeting: Take Notes… in the menu bar (⌘N) opens a small panel over the call. Each note is saved as you press Return, with the moment you started typing it. Start a note with `!` to keep it in the summary, `?` for a question the summary answers (or says it wasn’t), `[]` for your own to-do. The summary reads your notes against what was being said at the time, and shows them under Your Notes.

### Changed

- The voice-note Inbox toggle is now Watch Inbox Folder; dropping on the menu-bar icon always imports the file as a session.
- Settings fits the screen its window is on, and shows when a pane scrolls.

## 1.2.27 — 2026-12-10

### Fixed

- Naming, merging or relabelling speakers from the `meetfacts` command line while the app is running no longer overwrites changes made in the other: the two take turns.
- On quit, Meetfacts waits for its own update installer, not HoldFn's.

## 1.2.26 — 2026-12-10

### Added

- Transcription through oMLX, in Settings › Models › Speech beside the local Parakeet models: Automatic or a named `audio_stt` model. oMLX sends no timings, so a track transcribed this way is one segment and speakers are not told apart.

### Changed

- The microphone and system-audio permission prompts no longer say audio never leaves this Mac: with oMLX transcription on a server elsewhere, it goes there.

## 1.2.25 — 2026-12-10

### Fixed

- Recorded audio cleanup keeps both tracks when one of them failed to transcribe, since that side of the meeting exists only as audio.
- Audio cleanup only deletes the recording's own tracks inside the session folder.
- A consent panel left open after consent was switched off can no longer start a second recording over a running one.
- Quitting while the audio devices are still opening waits for the recording to start, then stops it cleanly, instead of leaving a session with only a header.
- Voice-note drops tell you when the file could not be added, and a new file under a name that was just freed is picked up.
- Ticking an action item updates the Summary pane straight away.

## 1.2.24 — 2026-12-10

### Fixed

- Meetfacts follows HoldFn's oMLX address only when that server runs on this Mac. An address on another machine no longer receives your transcripts and calendar names without Meetfacts asking, and "Use This Mac" stays chosen instead of snapping back.
- Recorded audio cleanup keeps a recording's audio when its transcript came out empty, so Retry still has something to transcribe.

## 1.2.23 — 2026-12-09

### Fixed

- Summaries through oMLX work again. The model list only offered models named `llm`, but oMLX reports most local MLX conversions as vision models, so a server full of working chat models read as "serving no text model". Both spellings are offered now, loaded ones first.
- Automatic no longer asks oMLX for an empty model name: with exactly one model served it uses that one, and with several it says to choose.

### Added

- Meetfacts follows HoldFn's oMLX address when it has none of its own — the two apps point at the same server, typed once.
- Recorded audio cleanup, in Settings › General: delete a recording's audio right after its transcript exists, or after a number of days. A session whose transcript does not read keeps its audio, always.

## 1.2.22 — 2026-11-10

### Fixed

- A tall pane no longer pushes the Settings window below the Dock.

## 1.2.21 — 2026-11-10

### Fixed

- A full disk no longer makes Meetfacts quit in the middle of a recording, or again at every start.
- Forgetting a voice no longer removes other people's voices from the older copy of your saved voices.
- When you correct a speaker's name, the next meetings use the corrected name.
- Renaming a speaker whose voice was split in two renames both parts.
- Two saves of your voices at the same moment no longer lose a Forget or a new name.
- Notifications left from before a restart are cleared when Meetfacts starts again. "Meetfacts is still paused" and "Speech model needed" go away once they no longer apply.
- The level bars in the welcome window's Sound Check stay inside their card.
- The log no longer writes speakers' names when an older copy of your voices is set aside.

## 1.2.20 — 2026-11-10

### Changed

- Fewer notifications. A flaky microphone no longer sends a banner every minute or so, low disk space no longer flickers on and off around 2 GB, and a meeting reminder comes once per call. Banners disappear from Notification Center once they no longer apply.
- "Transcript ready" has its own switch in Settings, under After a meeting, and disappears when you open that session.
- If Meetfacts keeps stopping, it says so once instead of at every restart.
- A transcription that fails twice waits for you to press Retry instead of trying again, with a notification, at every launch.
- A meeting that starts while a recording is paused gets a notification with Resume and Stop and Record This. A recording left paused for 12 hours ends where you paused it.
- What's New no longer takes focus after an update, and shows the notes of every version you skipped.
- Speaker names: two voices in one call no longer both get the same name, and one wrong naming no longer spoils a saved voice. The Speakers sheet has a search field.
- Long recordings, sleep and clock changes no longer upset recording lengths.
- Searching a large library uses less memory, and the library window lets go of the recordings' files when you close it.

### Fixed

- Saved voices are no longer deleted when an older copy of them differs from the current one. The older copy is kept beside the voices, and Forget removes a voice from every copy.
- Open at login keeps working after you move Meetfacts, and opening another copy no longer takes it over. Settings shows when it points at another copy.
- Setting the Mac's clock back no longer extends the trial, and a clock that jumps forward for a moment no longer ends it.
- A keychain that can't be read for a moment no longer switches Pro off.
- Leftovers from interrupted model downloads are cleaned up. Copying HoldFn's speech model takes no extra space where the disk allows it.
- Opening a transcript in an older version of Meetfacts no longer drops what this version added to it.

## 1.2.19 — 2026-11-10

### Changed

- In a wide library window the title, player, speakers, transcript and summary now share one centred column.
- In the transcript you are always amber and the other side of the call is blue. Further voices get mauve, sea and slate. If you rename yourself, you stay amber and nobody else's colour changes.
- The main buttons are readable in dark mode in every theme, and when the window isn't in front.
- Checkboxes and the selected row in the sidebar are amber instead of the system's blue.
- The consent panel's small text is easier to read, and the panel keeps one height while it changes.
- The library window keeps one background when you select a session, and the sidebar rows share one left edge.
- The player opens with the session instead of a moment after it, and its position moves smoothly while playing.
- The menu-bar pause sign is sharper on non-Retina displays.
- The window's Controls menu says Resuming… and Stopping… as the menu bar does.
- A recording that was paused for its whole length shows its pauses instead of advice to test the microphone.
- The length of a pause reads the same on screen and to VoiceOver.
- Settings left over from the removed ntfy alerts, including the server's token, are taken out of the settings file.

## 1.2.18 — 2026-11-08

### Changed

- If HoldFn already downloaded the speech model, Download in Settings › Models copies HoldFn's files instead of fetching them. Every file is checked the same way as a download.

## 1.2.17 — 2026-11-07

### Changed

- Clearer wording in Settings, the library window, the welcome window, the menu's alerts, the Shortcuts actions and the command-line help.
- New colours: amber leads, and the two sides of a call are amber and blue.

## 1.2.16 — 2026-11-07

### New

- Pause Recording and Resume Recording, in the menu, under Controls in the library window (⇧⌘P) and in Shortcuts. While paused nothing is recorded and the microphone indicator goes off; it stays one recording, with one transcript and summary, and the transcript marks each pause.

### Changed

- Meetfacts no longer suggests recording when WhatsApp plays sound or uses the microphone: its voice messages looked like calls. A WhatsApp call you record yourself is still named after it and still stops when the call ends.
- After Meetfacts stops unexpectedly mid-recording, the notification's button says Start New Recording: it never carried on the old one.
- Controls › Play in the library window no longer has ⌥⌘P. That shortcut sat beside ⇧⌘P, Pause Recording, so replaying an old recording could pause the one being made. Space still plays.
- Removed: pushing alerts to an ntfy server. Alerts stay on the Mac.

## 1.2.15 — 2026-11-07

### Your recordings are safer

- Compressing a recording on a nearly full disk can no longer replace it with an unreadable file: the compressed copy is checked before it replaces the original, and the original stays otherwise.
- An old "Retry" no longer transcribes a session again over a transcript you have since edited.
- A settings file or voice-profile file that can't be read is set aside and reported in the menu instead of being overwritten. While the settings can't be read, the consent question is asked rather than skipped.
- A track that crashes transcription no longer crashes Meetfacts at every launch: that session is marked failed, with Retry.
- A recording on a disconnected NAS or an iCloud folder is retried later instead of being marked as untranscribable.
- A meeting that stops unexpectedly offers Resume Recording.

### Summaries

- A summary model that spent its whole reply thinking used to fail after minutes with "the reply could not be read". Summaries now ask for a reply of at most 8,192 tokens with thinking off, and if a model still runs out of room, Meetfacts says so and suggests another model.

### Privacy

- Alerts sent to your ntfy server no longer contain meeting titles or microphone names, and go only over HTTPS or to this Mac, your local network or Tailscale.
- Forgetting a voice now also removes the old copy of your voice profiles from before the move to the app's own folder.
- Meeting titles no longer appear in Meetfacts' log, attendee email addresses are no longer stored, and older recording folders are made private to your user.
- The consent question and the calendar permission text say so when summaries are written on another computer.
- Meetfacts now carries Apple's privacy manifest.

### Updates

- After an update that didn't install, Meetfacts is back within seconds instead of a minute.

## 1.2.14 — 2026-11-07

### Updates and setup

- When an update cannot install, Meetfacts says so the next time it opens, and the menu offers the download until you take it. After a failed update Meetfacts also comes back by itself, with or without open at login.
- After an update installs, a What’s New window shows what changed.
- An update waiting for a recording to finish says so in the menu: “Meetfacts 1.2.14 installs when this recording stops”.
- Check for Updates… is always in the menu, and Settings › About turns automatic checks and automatic installs on or off. Meetfacts no longer asks about update checks at its second launch.
- An update found by the daily check no longer opens its window behind other windows: a notification and the menu say it is ready.
- The welcome window offers to open Meetfacts when you log in, mentions the 30-day Pro trial and says where recordings are saved. Closed before the end, it opens where you left it, and the menu offers Finish Setting Up Meetfacts….
- Opened straight from its disk image, Meetfacts asks to be moved to Applications first, and does not set itself to open at login from there.
- Settings › General has Uninstall Meetfacts…. It lists what it removes and how much space that frees, and what stays: your recordings, settings and trial always stay. Your licence stays too, unless you also free this Mac’s licence activation, which removes it from this Mac.
- A speech model download that fails says why in plain words — offline, Hugging Face not answering, not enough space, or a folder Meetfacts cannot write to — with Try Again. Meetfacts checks for space before it starts, and the welcome window’s download tries again by itself once the Mac is back online.

### Licence and Pro

- A licence of any age gets every update: there is no update year any more.
- When the trial ends or a licence stops working while Meetfacts is open, Pro stays on until Meetfacts next starts, so nothing switches off in the middle of a meeting. That launch says once that Pro is off, and why.
- The menu says when Pro is off and why: refunded or revoked, not activated on this Mac, offline too long, or a HoldFn key. It also says when the trial has ended, for a week.
- The Licence pane no longer leaves you stuck when Pro is off: it says how to get Pro back, keeps Buy and a field for another key, and offers Activate Again for a licence Polar turned down.
- A key you activate turns Pro on straight away, without restarting Meetfacts.
- Remove Licence frees this Mac's activation at Polar, so the key can go on another Mac, and says whether that worked.
- The key field takes the key out of a pasted email, activates on Return and shows what a key looks like. After buying, the Licence pane offers the key you copy from the email.
- A HoldFn key is recognised as such before anything is sent, and a key for another app no longer uses up one of its activations.
- "Could not reach Polar" no longer ends in a doubled full stop.

## 1.2.13 — 2026-11-07

### Faster

- The library window opens at once and reads your recordings in the background, even with thousands of them or a recordings folder on a NAS.
- Search reads transcripts faster and stops as soon as you type the next letter.
- Calendar lookups, startup checks and free-space checks run less often and off the main thread.
- Hashing a downloaded model no longer holds on to memory while it works.

### Fixed

- In an empty library, Start Recording now reads "Starting…" while the microphone gets ready, so a second click can no longer stop the meeting it just started.
- The sidebar's search counts now match the matches highlighted in the transcript.
- Ticking an action item after its summary was rewritten no longer ticks a different item.
- Audio whose header gives an impossible sample rate is marked as unreadable instead of being retried at every launch, and no longer upsets the player.
- Reopening the library with a search or Needs Attention on selects a recording the list actually shows.
- Changing the speech engine in Settings updates the library's marks straight away.
- The speaker popover, chips, closing note and onboarding titles are tidier, and the menu's alerts sit in a section of their own.
