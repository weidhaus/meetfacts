# HoldFn application interaction specification

Design handoff · 21 September 2026 · Concept only; no application code changed. Read alongside the [shared art direction](/Users/cweidhaus/DEV/meetfacts/design/application-art-direction.md).

## Intent and visual reference

HoldFn turns speech into text at the current cursor. Its defining experience is a small, responsive instrument that accompanies another application. Preserve that focus: no dashboard, transcript history, account system, or AI writing workspace.

The [HoldFn concept](/Users/cweidhaus/DEV/meetfacts/design/application-assets/holdfn-concept.png) establishes a graphite settings popover and a floating recording capsule. Treat the image as visual direction, not evidence of implemented controls. The example “Let’s move the review to Thursday afternoon.” belongs in the live preview while recording; the destination editor remains unchanged until the take finishes.

Use `#101315` for the base, `#1D2326` for popover/preview surfaces, `#293237` for elevated controls, `#F4F6F5` for primary text, and `#B5BEC2` for secondary text. HoldFn leads with blue (palette C, "Sister pair"): its Ocean accent is `#8EAAFF` on dark surfaces and `#2F5BFF` on light ones, the fill `#8EAAFF`; a prominent button's label is white on the light ink and `#0D1020` on the dark one. Amber is the caret in the mark only. HoldFn's Branding/brand.md has the values. System SF controls are 13 pt. Live preview is 14 pt with 20 pt line height, limited to two lines. Validate semantic foreground/background pairs in both appearances.

The HoldFn mark, “The line continues”, is two lines of text and an amber caret where the text continues, on a navy tile, built the way Chronato’s and Meetfacts’s marks are; the concept’s bird and P are obsolete. HoldFn’s own Branding/brand.md governs its construction, colours, icon and glyph. The menu-bar glyph is an 18 pt template image, an optical redraw that is never tinted, and its states differ by shape and weight so each reads without colour at 1x and 2x:

| Glyph state | Shape |
|---|---|
| Idle | Two thin lines and a thin caret |
| Listening (the key held) | The thin lines and a heavy caret |
| Hands-free (the take locked open) | Listening, with a small lock badge |
| Transcribing | Heavy lines and the heavy caret |
| Model loading | Idle, with a small down-arrow badge |
| Needs attention | The lines and a tall “!” in the caret’s place; the menu says what is missing |

The caret always stays at least 2 pt below the upper line and never stands alone. A take outranks a problem, and a problem outranks a loading model.

“Cinematic” means precise lighting, quiet depth, and motion driven by actual audio. Keep the working desktop dominant. No idle spectacle or decorative animation should compete with the text being written.

## Existing product and proposed surfaces

The shipped UI consists of a native menu and a bottom-center recording overlay. It supports push-to-talk, Shift-assisted hands-free recording, local transcription, live preview, automatic filler removal, vocabulary correction, configurable models/microphones, and last-transcript recovery.

The concept proposes a custom popover with Ready, Shortcut, Microphone, Speech model, Live preview, Clean up fillers, Last transcript / Copy, Settings…, and Quit. This is new presentation over mostly existing capabilities. Settings… and the transcript preview area are new UI. Live toggles require additional runtime bindings; drawing switches does not make them functional.

Last transcript means one retained result, overwritten by the next nonempty result. Do not present a feed, session count, recent-history list, or retention promise beyond that behavior.

## State contract

| State | Presentation and available action | Current behavior / required change |
|---|---|---|
| Ready | Popover: “Ready”; show shortcut and active mic/model. Overlay hidden. | Existing idle state. Distinguish microphone warmth from active recording. |
| Recording | Blue (Ocean) audio-reactive wave, “Listening,” live words when available; release key to finish. | Existing capture and preview. Proposed label and visual styling. |
| Hands-free | Lock badge, “Hands-free,” “Tap fn to finish” using the selected key. | Capture lock exists; overlay has no distinct lock state. Add state propagation. |
| Transcribing | Freeze last hypothesis, retain readable contrast, show restrained progress indicator and “Transcribing” | Existing processing state. No percentage without measurable progress. |
| Transcript ready | Dismiss the overlay quietly; label the result in the menu “Transcript ready”; “Copied” only after confirmed clipboard write. | New menu completion presentation. Never claim verified insertion. |
| Download / loading | Model name, “Downloading…” only during a known download; otherwise “Loading model…”. | Model swap has a loading label; first startup warms before UI exists. New startup surface and lifecycle events required. |
| Permission blocked | Explicit missing permission and “Open System Settings.” | Existing menu recovery for microphone, Accessibility, Input Monitoring; broader startup visibility needs work. |
| No audio / error | “No audio captured” or “Couldn’t transcribe”; recovery in popover. | Most take failures currently log and dismiss. Add observable failure states. |
| Microphone missing | “Chosen microphone unavailable · using System default.” | Existing fallback and warning; preserve the remembered device choice. |

An active take overrides idle presentation. A model loading in the background must not replace the current recording state: show loading beside the model while the existing engine remains usable. Do not display Ready when prerequisites prevent recording.

## Overlay behavior

Preserve the existing borderless, nonactivating `NSPanel`, `isFloatingPanel = true`, `level = .statusBar`, all-Spaces/fullscreen participation, and `ignoresMouseEvents = true`. It must never steal keyboard focus, accept clicks, or become the text-insertion target. Do not place Copy, Stop, or Settings buttons inside a click-through overlay. Interactive recovery belongs in the menu-bar popover.

Current stage dimensions are 560 × 64 pt; a proposed 560 × 84 pt stage can accommodate the two-line preview and a compact state hint. The visible capsule should fit its content within that stage. Position above the usable screen bottom, clear of the Dock. Monitor changes, fullscreen, and display scaling need explicit verification.

Drive the waveform from measured input amplitude. A held key with silence must produce a quiet baseline, not theatrical simulated speech. Hypotheses may change: keep layout stable and preserve the most recent text with head truncation. No character-by-character animation should imply final recognition.

Use a short settling transition between listening and processing. Reduced Motion should replace scaling and animated flourish with an immediate change or brief fade. Increasing text size must not crop the state label or make the capsule exceed its safe stage.

## Settings and runtime binding

| Group | Controls | Application timing |
|---|---|---|
| Dictation | Shortcut; microphone; microphone open policy | Existing menu bindings apply immediately and persist. Device changes affect capture reopening; safely defer disruptive changes during a take. |
| Speech | Speech model | Existing asynchronous loading/swap. Keep the old engine until success and expose failure. |
| Appearance | Show recording overlay; Live preview | Config resolved at launch. Immediate controls require lifecycle bindings to create/destroy overlay and preview objects. |
| Text | Clean up fillers; vocabulary file | Launch snapshot. “Clean up fillers” is the inverse of `keep_fillers`; vocabulary is constructed once. Live updates need new bindings/reload behavior. |
| Hands-free | Stop phrase and enablement | Launch snapshot; current recognition uses preview callbacks. Do not silently disable spoken stopping when Live preview changes. Separate those dependencies before promising independent controls. |
| Recovery | Copy transcript to clipboard; keep last transcript; clear retained transcript | Copy/retention preferences are launch snapshots. Clearing exists through CLI; a settings action is proposed UI. |

Until live bindings exist, expose affected preferences in Settings with an honest “Applies after restart” indication; the concept’s quick toggles are contingent on implementation. Do not silently restart during a take. Configuration follows flag → file → default at startup; present the effective value and make command-line overrides understandable.

Keep mic policy explicit: “Only during a take,” “30 seconds after,” “2 minutes after,” and “Always on.” The last option keeps the macOS microphone indicator lit. Audio captured between takes is discarded, not transcribed. Preserve that distinction in copy.

## Completion and recovery honesty

The current finish path transcribes, cleans text, optionally saves it, optionally copies it, then posts keyboard events. Insertion cannot confirm receipt; Electron or secure fields may drop text, and hands-free insertion targets the cursor location at completion. Avoid destination-app badges that imply captured or verified targeting.

Use “Transcript ready,” never “Successfully inserted.” Clipboard writes currently return no success result to the caller; add result propagation before a guaranteed “Copied” state. Offer “Paste with ⌘V” only when a usable transcript was actually copied. When clipboard copying is off, do not show that instruction. Secure-input detection should produce an actionable recovery state, with wording conditional on clipboard success.

The popover Copy action should be disabled when no retained transcript is available. Empty or silent takes must not erase the previous nonempty result. Retention failure must not be presented as successful recovery storage.

## Implementation map and acceptance

Implementation entry points are [MenuBarController.swift](/Users/cweidhaus/DEV/holdfn/Sources/holdfn/UI/MenuBarController.swift) for popover/menu controls, [RecordingOverlay.swift](/Users/cweidhaus/DEV/holdfn/Sources/holdfn/UI/RecordingOverlay.swift) for presentation, and [AppIcon.swift](/Users/cweidhaus/DEV/holdfn/Sources/holdfn/UI/AppIcon.swift) for identity output. [HoldFn.swift](/Users/cweidhaus/DEV/holdfn/Sources/holdfn/HoldFn.swift) owns lifecycle and launch snapshots; [Config.swift](/Users/cweidhaus/DEV/holdfn/Sources/holdfn/Config.swift) persists preferences. [HotkeyMonitor.swift](/Users/cweidhaus/DEV/holdfn/Sources/holdfn/Input/HotkeyMonitor.swift) owns lock state. [TranscriptRecall.swift](/Users/cweidhaus/DEV/holdfn/Sources/holdfn/Transcription/TranscriptRecall.swift), [TextInjector.swift](/Users/cweidhaus/DEV/holdfn/Sources/holdfn/Input/TextInjector.swift), and [SecureInput.swift](/Users/cweidhaus/DEV/holdfn/Sources/holdfn/Input/SecureInput.swift) define recovery limits.

Accept the implemented design only after verifying:

1. Hold/release produces preview without changing editor content mid-take; focus survives every overlay transition.
2. Hands-free is visibly distinct, and the displayed finish shortcut matches configuration; Right Shift does not advertise Shift lock.
3. Silence, missing permissions, model failure, and disconnected microphones each show truthful states and recoverable actions.
4. Background model loading preserves working dictation; first-run loading is visible before readiness.
5. Clipboard off, recall off, secure input, and failed storage never produce false recovery confirmations.
6. Every switch either changes runtime behavior as labeled or clearly states its restart requirement.
7. Dark/light appearance, increased text size, Reduced Motion, multiple displays, and fullscreen retain readability and nonactivation.
