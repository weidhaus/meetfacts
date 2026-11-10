# Meetfacts application interaction specification

**Status:** design handoff and concept direction; no application implementation. Read alongside the [shared art direction](/Users/cweidhaus/DEV/meetfacts/design/application-art-direction.md). The accompanying [dark transcript concept](/Users/cweidhaus/DEV/meetfacts/design/application-assets/meetfacts-dark-concept.png) and [light summary concept](/Users/cweidhaus/DEV/meetfacts/design/application-assets/meetfacts-light-summary-concept.png) illustrate the intended finish of the window; their feather mark is superseded concept imagery, and the shipped mark is in [Branding/brand.md](../Branding/brand.md). Written behavior below governs where concept imagery is ambiguous.

## 1. Product boundary

**Existing:** Meetfacts records microphone and system audio from its menu bar, transcribes after recording ends, and exposes saved sessions in a separate native macOS window. Recording and queued transcription can run concurrently. Transcripts, summaries, audio, and meeting metadata remain local. Calendar context is optional.

**Proposed:** make that reading workspace feel like a private editorial studio through composition, typography, a proprietary identity, and restrained material contrast. Preserve its actual job: find a conversation, understand it, correct its record, name its voices, and inspect its summary.

These concepts do not introduce live transcription, a waveform, input meters, recording controls in the window, cloud collaboration, or task management.

**Since implemented, beyond these concepts:** playback of the session's two tracks from a transport under the document title, with per-track muting; transcript timestamps are seek controls; action items are checkboxes that can be pushed to Apple Reminders; Pause and Resume Recording; live input meters for both tracks in the menu while recording, and Sound Check.

## 2. Window, layout, and identity

**Existing retained:** resizable native window, traffic lights, sidebar toggle, frame restoration, default size **1000 × 640pt**, minimum **760 × 460pt**. Opening the window makes Meetfacts a regular foreground application; closing it restores menu-bar behavior without stopping the recorder.

**Proposed:** sidebar width **240–320pt**, ideally **260pt**. Target a **52pt titlebar** while respecting AppKit control placement and OS rendering; never simulate window controls. The transcript text measure is at most **680pt**, with 24–32pt outer padding, reducing to 16pt at minimum window size. Reduce flexible whitespace before reducing text sizes; collapse the sidebar through its native control when necessary.

Place the document title once, in the content header: **24pt** at the default size, **28pt** for windows at least 1280pt wide. Suppress its duplicate visible toolbar title while retaining the native window’s accessible identity. Keep date, duration, and optional organizer below it. Use **15pt text / 23pt line height** for transcripts, **13pt** controls, and **11pt monospaced numerals** for timestamps. Native system typography provides predictable rendering and selection.

Use the compact lockup, the icon tile and the name, in the library header ([Branding/brand.md](../Branding/brand.md)). The menu-bar glyph is a static 18 pt template image, an optical redraw of the Meeting point mark: idle is a thin M with a small dot whose cuts close at 1x; recording is the M at full weight with open cuts and a big dot, in the app’s systemRed but readable without it; paused is the recording's heavy M with a pause sign in the dot's place, never red; transcribing is the thin M round a hollow ring. Recording (paused or not) takes precedence over transcribing, and transcribing over idle. A problem adds a badge in the top-right corner: a filled disc when you are not being recorded, a ring for a warning. The app icon follows Chronato’s flat recipe; [Branding/brand.md](../Branding/brand.md) governs both. Do not place large logo artwork behind conversation text.

## 3. Appearance and movement

**Studio Dark:** canvas `#101315`, sidebar `#151A1D`, reading surface `#1D2326`, primary text `#F4F6F5`, muted text `#B5BEC2`, amber accent `#FFB547`.

**Studio Light:** reading surface `#F7F8F7`, sidebar `#E9EDEF`, primary text `#1C2427`, muted text `#53636B`, amber ink `#8A4B00`, amber fill `#B85A00` under white.

Use amber sparingly for identity, selection, and relevant focus details (palette C; the art direction §3 has every token). Recording keeps its distinct red state: the system red for the recording dot, `recording-ink` for text. Speaker colors remain subordinate to the text and must never provide the only speaker identification. Avoid translucent text containers, decorative glow, or low-contrast timestamps.

**Preferences:** a System / Light / Dark appearance, defaulting to System, and five themes that change only the accent: Amber (the default), Graphite, Ocean, Moss and Plum. Sidebar selection, checkboxes and focus rings are drawn by macOS in the app's amber `AccentColor` whatever the theme, and in the accent chosen in System Settings unless that is Multicolor.

Session changes use a 100–140ms content crossfade with stable layout; pane switches use 120ms. Follow the shared motion table for other controls. Reduce Motion removes displacement and unnecessary animation. Processing uses an honest indeterminate indicator unless real progress is available; decorative activity must never imply measured audio or transcription progress.

## 4. Library and search

**Existing:** sessions are grouped by month and sorted newest, oldest, or longest. Titles use available meeting information, then readable dates. Rows show duration and whether a transcript is missing. Selecting a session opens its Transcript or Summary pane; Show in Finder reveals its directory.

**Proposed presentation:** quiet section labels, clearly separated title and metadata, a restrained selected-row fill, and enough row height for comfortable scanning. Optional transcript/summary status marks may use existing availability fields; do not invent processing certainty from a missing file.

**Existing search:** searches transcript content across saved sessions, starts at two characters, debounces for 200ms, filters the sidebar, and shows per-session occurrence counts. Within the transcript, highlighted text and a match bar navigate matching blocks with wraparound. The match bar counts blocks, whereas sidebar badges count occurrences; preserve that distinction in accessible labels.

Include empty library, no selection, short-query, searching, and no-results treatments. Keep the query visible during all search states. **Proposed:** add a clearly labeled clear-search action and ensure focus and selection stay intelligible when results change. Do not suggest semantic search or searching audio directly.

## 5. Reading and correction

**Existing:** adjacent segments from one speaker are merged into a paragraph block. Each block shows its speaker and starting timestamp. Text supports native selection and copying. Double-click enters correction; Save and Cancel replace the paragraph controls while editing. Empty corrections are not saved.

**Proposed presentation:** organize the timestamp into a narrow, aligned gutter and keep speaker identity immediately above or beside its text. Separate turns with spacing rather than boxed cards. Mark the current search result with a subtle surface change and a visible focus cue.

Preserve double-click correction, but add an accessible contextual **Edit paragraph** action so editing does not depend on a pointer gesture. Keep ordinary text selection reliable. Save must persist the correction before indicating success; show a local error and retain the draft if writing fails. This error handling is proposed: the current correction callback suppresses write failures. Never replace a failed edit with apparently saved text.

## 6. Speaker identity

**Existing:** speaker chips open a naming popover with a name field, Save, optional calendar-name suggestions, and merge destinations. Renaming updates the transcript and can remember the voice for later recordings. Merging joins duplicate speaker identities. Existing failures appear within the popover.

**Proposed:** keep naming close to the transcript, with the relevant speaker clearly identified. Explain that renaming may affect future recognition. Label merges explicitly, for example **Merge “them 2” into John Schneider**, rather than using an ambiguous standalone name. Preserve typed input after a failure and keep errors associated with the action.

Speaker color stays stable after renaming: colours go by the order voices first speak, not by their label (`SpeakerPalette.slots`). You ("me") are always amber, the Me track's colour; the first remote voice is the Them track's blue, then mauve, sea and slate. A "me" renamed by hand is coloured as a remote voice, since the transcript does not record which label was the microphone's. Do not imply that chips filter the transcript; they currently open identity controls.

## 7. Summary states

**Existing:** an available summary contains an overview, key points, decisions, action items, and engine provenance. Empty sections are omitted. When a transcript exists but no summary does, Generate Summary invokes the local summarizer. During generation, show “Summarizing…” and explain that processing happens on this Mac. Failures show the engine’s explanatory message. Without a transcript, explain that there is nothing to summarize yet.

**Proposed presentation:** an editorial page with strong section hierarchy and comfortable spacing. Decisions receive clear emphasis; action owners use small textual labels. Sample content must remain consistent: the decision moves the review to Thursday; **me** sends the deck before the Thursday review. Action items have the completion checkboxes and the Reminders push described in §1; do not add deadlines unsupported by the transcript or assignment controls.

Differentiate initial loading, no summary, unavailable engine, active generation, failed generation, and ready content. Keep retry available after failure. Model unavailability should explain the existing local setup route; never start a model download merely because the user opens Summary. Label generated content as a summary and retain visible engine provenance.

## 8. Recording and refresh integration

**Existing menu:** start/stop and pause/resume recording, microphone selection, audio-source scope, Sound Check, optional calendar access, Voice Notes, Open Meetfacts, Settings, and Quit. Recording turns the M heavy and red, pausing puts a pause sign in the dot's place, and transcription swaps the dot for a hollow ring. The first row states the recording, "Recording · 12:34" or "Paused · 12:34", at full contrast with monospaced figures, and opens the window; it says "Starting…", "Resuming…" or "Stopping…" while the devices open or close. Transcription status is independent of recording status. Preserve these distinctions.

**Opt-in, off by default:** the consent panel before every recording (`Sources/meetfacts/UI/ConsentPanel.swift`) runs only when Settings › Meetings › "Ask for consent before recording" is on (config `consent_enabled`, read at every start). Off, Start recording begins capture directly, as it has since 2026-10-10.

**Existing limitation:** the sessions list reloads when the window is reopened or local edits trigger refresh. Selected transcripts and summaries are read into view state; the workspace does not continuously follow background processing.

**Proposed integration:** add a deliberate refresh action and later observe session-file changes or daemon events. Preserve selection, query, scroll position, and unsaved edits during refresh. A processing badge requires authoritative job state; absent transcript data alone is insufficient. No animated “live transcript” treatment belongs in the current handoff.

## 9. Acceptance and source map

Keyboard acceptance: native copying, selection, undo/redo, and **⌘W** remain usable; **⌘G / ⇧⌘G** move through transcript matches. Proposed **⌘F** focuses search, **⌘R** refreshes, and Escape cancels an open editor or popover without saving. Verify shortcuts in context before adding them.

Accessibility acceptance: every icon-only control has a name; focus is visible in both appearances; all identity and state information has text; VoiceOver announces pane, selection, speaker, timestamp, search counts, progress, and errors meaningfully. Verify text contrast, keyboard-only correction/rename/merge, minimum-window layout, long titles, many speakers, enlarged text, Reduce Motion, and error recovery. Native traffic lights and menus must remain operable.

Implementation references, relative to the Meetfacts repository root:

- `Sources/meetfacts/UI/SessionsWindow.swift`: window lifecycle, library, search, transcript editing, speaker popovers, summary views.
- `Sources/meetfacts/UI/Appearance.swift`: the appearance preference and the speaker palette.
- `Sources/meetfacts/UI/Studio.swift`, `Studio+R8.swift`: colour tokens, themes, radii, `onAccentLabel`, `floatingSurface`.
- `Sources/meetfacts/UI/MenuBarController.swift`: recording controls and menu state.
- `Sources/meetfacts/UI/AppIcon.swift`: generated application icon.
- `Sources/meetfacts/SessionStore.swift`: session metadata, grouping, transcript blocks, correction writes.
- `Sources/meetfacts/TranscriptSearch.swift`: cross-session search.
- `Sources/meetfacts/Transcription/SpeakerNaming.swift`: rename and merge behavior.
- `Sources/meetfacts/Summary/MeetingSummary.swift` and `Sources/meetfacts/Summary/Summarizer.swift`: summary model and generation.
- `Sources/meetfacts/Config.swift` and `Sources/meetfacts/RecordingSession.swift`: persisted preferences and capture lifecycle.
