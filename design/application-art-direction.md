# Meetfacts + HoldFn · Application art direction

## The quiet instrument

**Two distinctive Mac applications, built from the same material language: a conversation becomes a record; a thought becomes text.**

Meetfacts should feel like opening a carefully composed recording notebook. HoldFn should feel like a precise instrument that appears when you speak and gets out of the way when you continue. Their shared identity comes from cool slate neutrals, disciplined typography, and two hues they share and lead with in turn (palette C, "Sister pair", November 2026): Meetfacts leads with amber, HoldFn with blue. Their different silhouettes and working surfaces make them immediately distinguishable.

Prepared 21 September 2026. Scope confirmed by the user: **application art direction, logo concepts, and UI concepts**. This package does not implement or install changes to either native app. The generated images are concept plates, not screenshots of working software, final vector logo masters, or tested accessibility results.

This direction extends [the holdfn website art direction](/Users/cweidhaus/DEV/quill-parrot-website/art-direction-v2.md). The website can take the visitor through a cinematic environment; the applications express that environment through their icons, quiet depth, and purposeful transitions. All measurements below are proposed design values in macOS points unless explicitly labelled pixels.

### The deliverables

- [Family board](/Users/cweidhaus/DEV/meetfacts/design/application-assets/identity-board.png): Chronato, HoldFn and Meetfacts with their icons, wordmarks, lines and idle menu-bar glyphs, rendered from the apps' own marks on 9 October 2026. It replaces the generated identity concept board. It predates palette C, so its graphite tiles, silver marks and accents are out of date, and no script regenerates it; each app's `Branding/brand-board.png`, drawn by `make icon`, shows the current icon.
- [Meetfacts, dark transcript](/Users/cweidhaus/DEV/meetfacts/design/application-assets/meetfacts-dark-concept.png): proposed reading workspace.
- [Meetfacts, light summary](/Users/cweidhaus/DEV/meetfacts/design/application-assets/meetfacts-light-summary-concept.png): corresponding light appearance and summary composition.
- [HoldFn interface board](/Users/cweidhaus/DEV/meetfacts/design/application-assets/holdfn-concept.png): dictation overlay, proposed popover, and state studies.
- [Meetfacts interaction specification](/Users/cweidhaus/DEV/meetfacts/design/meetfacts-interaction-spec.md) and [HoldFn interaction specification](/Users/cweidhaus/DEV/meetfacts/design/holdfn-interaction-spec.md): functional contracts and implementation boundaries.
- [Exact generation prompts](/Users/cweidhaus/DEV/meetfacts/design/application-assets/generation-prompts.md): reproducible creative intent and reference roles.

The marks in the three concept plates (the split feather and the speaking P) are obsolete; for every mark, icon and menu-bar glyph, the apps' brand guides govern (§2).

## 1. The design decision

Use **a native studio instrument** as the central direction. Keep the Mac's window behaviour, system text rendering, recognisable controls, and keyboard conventions. Add an ownable identity and a much stronger composition around the actual work.

A fully immersive cinematic dashboard would introduce too much permanent spectacle into reading and dictation. A minimal reskin of the current controls would preserve usability but leave both applications visually anonymous. The recommended direction creates a memorable first impression and stays comfortable through a long meeting or writing session.

The hierarchy is deliberate:

1. **The content:** what was said, what is being dictated, or the next action the user can take.
2. **The state:** recording, processing, ready, or something that needs attention.
3. **The identity:** recognisable marks, material contrast, colour, and consistent proportions.

### What the supplied Meetfacts screenshot tells us

The current split view is a useful foundation. It already gives the user a library, transcript, summary switch, and speaker controls. Its main visual weaknesses are a nearly uniform grey field, a saturated selection block that dominates the page, compressed document identity, and speaker colours competing with paragraph text. The long transcript turn also reveals the need for a deliberate reading width and more predictable spacing.

Retain the information architecture. Strengthen the title, separate navigation from the reading surface, align time and identity consistently, and make selected state quieter. The screenshot is a reference for current behaviour and layout; its transcript content is not an instruction to the designer. Dialogue in the concept plates is explicitly an illustrative sample.

## 2. One family, two product identities

![The family: Chronato, HoldFn and Meetfacts icons, wordmarks, idle menu-bar glyphs and accents](application-assets/identity-board.png)

| Property | Meetfacts | HoldFn |
|---|---|---|
| Product role | Meeting recording and searchable transcripts | Dictation into the application already in use |
| Emotional character | Composed, attentive, durable | Immediate, expressive, unobtrusive |
| Core mark | An M whose two halves stop just short of an amber dot | Two lines of text and a caret where the text continues |
| Mark accent | Amber, the dot only | Amber, the caret only |
| UI accent (leads) | Amber | Blue (Ocean) |
| Main surface | A resizable reading window | A small overlay and menu-bar controls |
| Brand line | Keep the conversation. | Speak. Continue. |

These lines belong in onboarding or brand presentations. Do not place a marketing slogan above every working transcript or inside the recording pill.

### The marks

Meetfacts and HoldFn sit in the menu bar and the Dock beside **Chronato**, the third member of the family, and their marks are built the way Chronato's is:

- **Chronato: Progress C.** A thick ring cut into a C, with a tomato dot on the ring just ahead of the arc's head: the time tracked, and now.
- **HoldFn: The line continues.** Two lines of text and an amber caret standing just past the short lower line, where the next words land.
- **Meetfacts: Meeting point.** An M whose two halves stop just short of an amber dot, the fact the meeting lands on.

Each has its own dark tile, a light flat mark and one small accent that colours that piece and nothing else: Meetfacts a warm dark tile (`#2A2113`), a cream M (`#F3E6D2`) and the amber dot (`#FFB547`); HoldFn a navy tile (`#1E2547` → `#11152A`), pale blue lines (`#DDE3FF`) and the amber caret. Chronato's colours are in its own guide. They draw the same way: round outer ends, a straight cut, and a gap before the accent. Each has an 18 pt template glyph in the menu bar, an optical redraw rather than a scaled copy, whose states differ by shape and weight so they read without colour.

**The accent in the mark** parts from the mark by brightness where it can and by hue where it can't: Meetfacts' amber dot is 1.43:1 against the cream M, HoldFn's amber caret 1.38:1 against its pale blue lines, which the hue carries. `make icon` checks each. The icon accent is used only in the mark; the UI accent is the Studio theme's, below.

Each app's `Branding/brand.md` is the source of truth for construction, sizes, colours, menu-bar states and usage: Meetfacts' is [Branding/brand.md](../Branding/brand.md) in this repository, HoldFn's and Chronato's are `Branding/brand.md` in weidhaus/holdfn and weidhaus/Chronato. Where this document and a brand guide disagree, the brand guide wins.

### Wordmarks and clear space

Use title case: **Meetfacts** and **HoldFn**. The wordmark is the system font, SF Pro Semibold with slight negative tracking, as Chronato's; native application labels use the system font too. The lockup is the icon tile, then the name, never the bare mark directly before the word.

Make the tile about twice the wordmark cap height and set it roughly half the cap height from the word. Keep at least one quarter of the symbol's height clear on all sides in standalone applications. Do not add “AI”, a waveform, a microphone, or an Fn keycap into either mark. A small maker endorsement may appear in About or setup, not in the menu bar.

### Icon family and material recipe

The icons share Chronato's recipe: a dark tile, a light mark and the accent, flat or with a soft top light only, with no bevel, relief or baked shadow. In the Icon Composer documents the fills are flat and the system adds glass, light and shadow. The logo must still work as a completely flat one-colour silhouette. Colours and the light variant for print are in each brand guide.

Use a separate path for the tiny menu-bar glyph and the large app icon. Apple’s current layered-icon workflow uses square, unmasked artwork and system-applied treatments; keep the recognisable silhouette across its appearances. [Apple app-icon guidance](https://developer.apple.com/design/human-interface-guidelines/app-icons)

Meetfacts ships both. The .app always carries the `.icns` it draws at install time. Built from a checkout with Xcode, it also carries `Assets.car`, compiled by actool from the Icon Composer document `Branding/Meetfacts.icon`. A release bundle refuses to build without it. HoldFn bundles its own `HoldFn.icon` the same way. [Icon Composer documentation](https://developer.apple.com/documentation/xcode/creating-your-app-icon-using-icon-composer)

## 3. Shared visual system

### Appearance and colour

Default to the user's system appearance, with **System / Light / Dark** in Settings. A theme changes only the accent: Meetfacts offers Amber (the brand and the default), Graphite, Ocean, Moss and Plum; HoldFn the same five, Ocean first. The surfaces stay the cool slate neutrals below in every theme. Semantic recording and error colours remain independent of the brand accent.

The accent reaches two kinds of control. What SwiftUI tints (`.tint` at the window's root: prominent buttons, switches, sliders, links) follows the theme. What AppKit draws from the app's accent colour (sidebar selection, checkboxes, radio buttons, focus rings, default buttons) follows Meetfacts' `AccentColor` asset, amber in every theme, and only while the accent in System Settings is Multicolor: a colour chosen there replaces it ([Apple color guidance](https://developer.apple.com/design/human-interface-guidelines/color), App accent colors).

| Token | Dark | Light | Use |
|---|---|---|---|
| `canvas` | `#101315` | `#F3F5F5` | Surrounding background, presentation |
| `sidebar` | `#151A1D` | `#E9EDEF` | Navigation and quiet structure |
| `surface` | `#1D2326` | `#F7F8F7` | Reading, popover, and preview backgrounds |
| `raised` | `#293237` | `#FFFFFF` | Editing fields and elevated controls |
| `text-primary` | `#F4F6F5` | `#1C2427` | Body and strong labels |
| `text-secondary` | `#B5BEC2` | `#53636B` | Metadata, timestamps, helper text |
| `line-subtle` | `#3C484E` | `#CFD7DA` | Decorative separators |
| `control-border` | `#80929B` | `#687A84` | Essential control boundaries |
| `meetfacts-accent-ink` | `#FFB547` | `#8A4B00` | Active labels, tint, the fill of prominent buttons |
| `meetfacts-accent-fill` | `#FFB547` | `#B85A00` | Drawn fills, such as the welcome window's button |
| `on-accent-fill` | `#14100A` | `#FFFFFF` | Text over the Meetfacts amber fill |
| `on-accent-ink` | the theme's dark ink (`#14100A` for amber) | `#FFFFFF` | The label of a prominent button, which macOS fills with the accent ink (`onAccentLabel`) |
| `holdfn-accent-ink` | `#8EAAFF` | `#2F5BFF` | HoldFn's Ocean: active labels, tint, selection |
| `track-you` / ink | `#FFB547` / `#FFC977` | `#E08A00` / `#8A4B00` | Your microphone: meter bars, the Me chip, "me" in a transcript |
| `track-them` / ink | `#7FA2FF` / `#ADC2FF` | `#2F5BFF` / `#1F3FB8` | Everyone else: meter bars, the Them chip, the first remote voice |
| `recording-dot` | system red | system red | The dot that says "recording", as the menu-bar glyph |
| `recording-ink` | `#FFB3AA` | `#9A2D25` | Text that says "recording" |
| `error-ink` | `#FFB3AA` | `#9A2D25` | Error symbol and explanation |

Do not use a pale fill colour as small text on a light background: `#FFB547` is 1.8:1 on white, so light-mode amber text is `#8A4B00`. Decorative separators need not outline every content block. Essential boundaries and focus indicators use the stronger control token. With Increase Contrast, the secondary text, lines, control border and the four track tokens have values of their own, and every ink reaches 7:1 on its ground.

Selection is the system's sidebar selection in the app's accent, with a label weight change; it carries no custom indicator. Test the final composited colour, including hover, selected, disabled, and material states.

Speaker identities are the two sides of the call first: you ("me") always in the amber track ink, the first remote voice in the blue track ink, then mauve, sea and slate for further voices, in the order they first speak. Maintain the same mapping within a session and supply names or initials alongside colour. Assigning a universal cross-session identity colour would need a stable person identifier; do not promise it from a per-session palette.

### Typography

Use native system typography for all interactive UI. Apple identifies the system font as the platform default and recommends readable weights and appropriate line spacing; the larger transcript sizes below are this application's own reading choice. [Apple typography guidance](https://developer.apple.com/design/human-interface-guidelines/typography)

| Role | Size / line height | Weight |
|---|---|---|
| Meetfacts session title | 24 / 30; 28 / 34 on wide windows | Semibold |
| Popover product title | 17 / 22 | Semibold |
| Transcript | 15 / 23 | Regular |
| Summary body | 15 / 23 | Regular |
| Summary section heading | 17 / 23 | Semibold |
| Sidebar title | 13 / 18 | Medium; semibold when selected |
| Controls / menu content | 13 / 18 | Regular or medium |
| Secondary metadata | 12 / 17 | Regular |
| Timestamp | 11 / 16, monospaced digits | Regular |
| HoldFn preview | 14 / 20 | Medium |
| Small state helper | 12 / 16 | Regular |

Do not use uppercase microtext for essential information. Month group labels can be uppercase at 11 points, but dates, durations, and state helpers remain ordinary readable text. Proposed reading-size controls should offer 14, 15, 17, and 19 points without enlarging toolbar controls or destroying the sidebar layout. This is an app preference, not a claim that macOS supplies automatic Dynamic Type behaviour.

### Surfaces, spacing, and depth

Use a 4-point base spacing unit: 4, 8, 12, 16, 24, 32, and 40. Native control sizing takes priority where it has platform-defined metrics. Corner radii are three tokens, nested with the padding between them (`Studio.Radius`): 6 for inline marks, chips and fields, 10 for cards in a page, 12 for surfaces floating over it. Preserve the system's window rounding and traffic lights.

The transcript is an open reading surface, not a stack of floating cards. Popovers and editors are raised because they perform a different task. A floating surface has one recipe (`floatingSurface`): one quiet shadow in light mode, a hairline of light along the top edge in dark mode, where a shadow on graphite barely shows, and a control-border edge with Increase Contrast. Material transparency is optional and restricted to secondary chrome; reading and preview text always have a reliable opaque backing.

## 4. Meetfacts: the conversation workspace

![Meetfacts dark transcript concept](/Users/cweidhaus/DEV/meetfacts/design/application-assets/meetfacts-dark-concept.png)

### Composition

Retain a two-column split view. Default window: **1000 × 640**; minimum: **760 × 460**. Sidebar: **260** ideal, **240–320** adjustable. Toolbar: approximately **52** high, with native window controls and sidebar toggle. The title moves into the reading area rather than being duplicated as a competing toolbar headline.

The sidebar begins with the compact lockup (the icon tile and the Meetfacts label), followed by search, month groups, and session rows. Rows show the current title plus date/duration, using actual metadata and existing fallback titles. Do not invent polished meeting names if the recording has none. The concept's “Google Chrome call” is an existing title pattern, not a new editable naming feature.

Use 56–60-point rows at normal density with a minimum 8-point gap between month groups. The selected row is warm but quiet. A footer may say “Stored on this Mac” as a modest file-location reminder; it must not imply encryption, a security certification, or a no-network guarantee.

Main content begins with 24–32-point padding, the title, and one readable metadata line. The speaker strip wraps where necessary. Below it, transcript turns share a timestamp gutter, a small identity cue, and one text column. Limit prose to **680 points** where space permits; at 1000 points the available width will naturally be narrower. Paragraphs reflow; long names never push body text beyond the viewport.

Timestamps identify moments in the transcript and, now that playback exists, seek to them. A speaker label opens speaker actions. Text editing remains available through the existing double-click workflow, with a discoverable contextual Edit action proposed as an accessibility improvement.

At the minimum window size, reduce main padding to 16, keep title at 22–24, wrap the speaker strip, and move secondary toolbar labels into native overflow. Never reduce transcript text to fit a fixed composition. The generated plate is a roomy presentation view; its large avatars, tall rows, and generous title are to be scaled to these working dimensions.

### Search and transcript interaction

Search is literal transcript search, not a chatbot. Results replace the library list with matching sessions and visible match counts. Within a session, use restrained highlights, an explicit current-result outline, and existing previous/next navigation. Empty query restores the normal list; a short query and a query with zero matches have different messages.

Speaker renaming and merging need clear scopes and a visible confirmation of which labels will change. Keep a named speaker distinguishable from an unlabelled “them 2” identity. Do not use photographs or pretend the app knows a person's face.

The current library reloads when opened and after local edits; it is not yet a live session-status dashboard. Keep recording in the menu bar for the initial visual refresh. A live recording row, waveform, pause control, or in-window record button would be new product work and is outside these concept plates. The editable meeting title and the playback transport were built afterwards.

### The summary as a composed page

![Meetfacts light appearance and summary concept](/Users/cweidhaus/DEV/meetfacts/design/application-assets/meetfacts-light-summary-concept.png)

The Summary tab has the same session identity and reading width. Present overview, key points, decisions, and action items as an editorial document with clear headings and selective rules. Omit empty sections. An action item is readable prose with an optional owner; it is not a checkbox or a synchronised task.

Expose actual engine provenance in a quiet footer. “Local summary” describes the available local path; it is not proof that every detail was captured. Summary generation is optional and needs an available local engine. Show a useful empty state, generation state, unavailable-engine explanation, or error instead of an empty sheet.

The current Apple engine path can truncate long input at its character budget. The future UI should disclose a partial-input summary when that path is used; that disclosure requires new metadata from the summariser, not a styling-only change. The sample plate uses a short transcript and makes no completeness claim. See the [Meetfacts interaction contract](/Users/cweidhaus/DEV/meetfacts/design/meetfacts-interaction-spec.md) for precise states.

## 5. HoldFn: the dictation instrument

![HoldFn recording overlay, proposed popover, and state concepts](/Users/cweidhaus/DEV/meetfacts/design/application-assets/holdfn-concept.png)

HoldFn remains a menu-bar utility. It does not acquire a permanent dashboard simply to give the identity more screen space. Its signature experience is a readable sentence appearing beside a small, responsive waveform while focus remains in the application receiving the words.

### The overlay

Use a graphite capsule with six level bars in HoldFn's blue accent, a hairline separator, and up to two lines of preview text. The waveform occupies about 44 × 22 points; label and preview occupy the flexible area. Start compact before the first preview arrives. Expand smoothly as words become available, up to a visible width near 520 points inside a proposed **560 × 84** transparent panel. The extra height is an explicit change from today's 560 × 64 panel to accommodate a state helper without clipping.

The overlay remains nonactivating and click-through. No copy button, settings button, draggable handle, or close button belongs inside a panel that ignores mouse input. Put recovery and controls in the menu-bar surface. Respect the screen's usable frame and avoid the Dock. If the implementation changes active-display placement, test it as a new behaviour.

During ordinary recording the helper reads **Listening · Release Fn to finish**. During hands-free it reads **Hands-free · Tap Fn to finish**, with a simple lock cue. Both display the user's actual configured shortcut; Fn is the default illustrated in the plate. The existing hands-free workflow needs a new explicit presentation state to support this distinction.

When the key is released, show **Transcribing** while final recognition runs. Retain the latest preview as context, without a premature checkmark. Once text is ready, attempt insertion through the existing workflow and dismiss quietly. The app cannot currently verify insertion into the destination; never present “Inserted successfully.” Only show “Copied” when a clipboard operation has confirmed success; propagating that result requires implementation work.

The mockup's “Project notes” window represents another application. It is not a new HoldFn editor. The dictated sentence remains in the overlay during capture and reaches the destination only after finalisation.

### Proposed menu popover

The right-hand panel is **new presentation over existing functionality**, not the current native menu. Target width 328–360 points and content-driven height. Keep the icon tile, product name, and actual state at the top. Follow with shortcut, microphone, model, preview, and cleanup; then last-transcript recovery and Settings/Quit.

A current model's display name should come from the model catalogue. The concept's abbreviated “Parakeet” is presentation shorthand, not a complete technical model label. A selected replacement model needs separate loading and active states; keep the old usable engine available as the code already does.

The Live preview and Clean up fillers toggles are proposed convenience controls. Those settings are currently captured when the app starts, so drawing toggles does not make them apply live. The implementation must either add safe runtime bindings or explicitly state and perform the necessary restart outside an active take. The [HoldFn interaction contract](/Users/cweidhaus/DEV/meetfacts/design/holdfn-interaction-spec.md) defines the distinction.

The Last transcript area is singular. HoldFn currently stores the latest result; it has no chronological history library. Long results should use a small scrollable or expandable text preview, not force an unbounded menu. Copy must remain available without accidentally starting another recording.

### Settings and first use

Use grouped native settings for Dictation, Audio, Models, Vocabulary, and Appearance. Each group should expose real existing options before adding speculative features. Explain microphone idle policy clearly: an open warm microphone and an active recorded take are different states. Do not label every warm-mic state “Recording.”

First use is a short operational checklist: permissions, model readiness, chosen shortcut, and a test in the user's chosen text field. Do not add accounts, subscription prompts, a synthetic writing assistant, or a full-screen animated brand intro. The mark can be large once; the next screen should help the user dictate.

## 6. Cinematic motion that serves the state

Cinema comes from controlled lighting, a coherent sense of depth, and a legible change of state. The working UI has **zero fog, zero moving grain, and zero ambient camera motion**. Keep photographic atmosphere in app-icon and campaign presentation artwork.

| Event | Proposed treatment | Duration / condition |
|---|---|---|
| Meetfacts session change | Content opacity transition, stable outer layout | 100–140 ms; no staggered paragraph reveal |
| Transcript / Summary switch | Brief crossfade, retain title and controls | 120 ms |
| Selected row change | Fill transition | 100 ms |
| Editor/popover appearance | Native behaviour; restrained opacity if custom | 120–160 ms |
| HoldFn overlay appears | Opacity plus 4-point vertical settle | 160 ms |
| First preview expands capsule | Animate width, keep baseline stable | 180–220 ms |
| Microphone levels | Six bars follow actual captured amplitude | About 12–20 visible updates per second |
| Final transcription begins | Meter swaps to progress indicator; text remains | 100 ms |
| Overlay finishes | Short opacity fade after actual completion | 120 ms |
| Persistent failure | Stable labelled error in menu, no pulsing alarm | Until resolved or dismissed |

Use a gentle ease-out equivalent to `(0.16, 1, 0.3, 1)` for custom entrances. No elastic overshoot, full scale-from-zero animation, bounce on every word, or arbitrary minimum spinner time. Completion timing must come from application events; animation must not extend the recorded take or delay insertion.

The level bars are an amplitude indicator, not a frequency spectrum. The visual must settle near silence and stop when capture stops. Do not generate random activity to make a silent microphone seem alive. Processing indicators may remain indeterminate when there is no real completion estimate; never fabricate a percentage or countdown.

With Reduce Motion, remove movement and width interpolation; update states immediately or through a short opacity change. Reduce Transparency supplies opaque surfaces. Increase Contrast strengthens outlines and selection. Every state retains a text label or distinct shape. Test these settings in the actual application. [Apple system-accessibility testing](https://developer.apple.com/documentation/accessibility/testing-system-accessibility-features-in-your-app)

## 7. Native implementation boundaries

### What is already real

The design was checked against Meetfacts `c38fa8c` and HoldFn `22579f5`.

| Product | Existing capability | Primary evidence |
|---|---|---|
| Meetfacts | Resizable sessions window, literal search, transcript and summary tabs | [SessionsWindow.swift](/Users/cweidhaus/DEV/meetfacts/Sources/meetfacts/UI/SessionsWindow.swift) |
| Meetfacts | Transcript correction, session data, speaker ordering | [SessionStore.swift](/Users/cweidhaus/DEV/meetfacts/Sources/meetfacts/SessionStore.swift) |
| Meetfacts | Recording controls, device/app selection, recording time and transcription status | [MenuBarController.swift](/Users/cweidhaus/DEV/meetfacts/Sources/meetfacts/UI/MenuBarController.swift) |
| Meetfacts | Optional local summaries, automatic engine resolution, and long-input handling | [Summarizer.swift](/Users/cweidhaus/DEV/meetfacts/Sources/meetfacts/Summary/Summarizer.swift) |
| HoldFn | Nonactivating click-through preview panel and amplitude display | [RecordingOverlay.swift](/Users/cweidhaus/DEV/holdfn/Sources/holdfn/UI/RecordingOverlay.swift) |
| HoldFn | Dictation lifecycle, startup settings, clipboard and insertion | [HoldFn.swift](/Users/cweidhaus/DEV/holdfn/Sources/holdfn/HoldFn.swift) |
| HoldFn | Hotkey, mic, model selection, permission guidance, copy last result | [MenuBarController.swift](/Users/cweidhaus/DEV/holdfn/Sources/holdfn/UI/MenuBarController.swift) |
| Both | Install-time application icon generation | [Meetfacts AppIcon.swift](/Users/cweidhaus/DEV/meetfacts/Sources/meetfacts/UI/AppIcon.swift), [HoldFn AppIcon.swift](/Users/cweidhaus/DEV/holdfn/Sources/holdfn/UI/AppIcon.swift) |

Speech recognition runs locally after model setup. Required downloads can use the network. Meetfacts saves recordings and transcripts locally; HoldFn has clipboard and latest-transcript behaviour. Avoid absolute “nothing stored”, “works in every field”, “never uses the network”, or “perfect transcript” messages.

### Proposed changes that need behaviour work

These are explicitly beyond swapping colours and images: HoldFn's rich popover/settings window; runtime settings bindings; hands-free and failure overlay states; clearer microphone/permission status; Meetfacts appearance and reading-size preferences; summary coverage metadata; accessible contextual editing; and any continuous library refresh. Implement them as individual functional changes with state tests.

Keep Meetfacts's `NavigationSplitView`/SwiftUI and AppKit window integration. Keep HoldFn's `NSStatusItem` and nonactivating `NSPanel` unless a concrete migration benefit is demonstrated. SwiftUI can host rich menu content, but adopting a new scene structure is not required to achieve this design. Apple's `MenuBarExtra` is one supported rich menu-bar surface; it is a reference, not a migration instruction. [MenuBarExtra](https://developer.apple.com/documentation/swiftui/menubarextra)

Nonactivating panels preserve the app-activation distinction, but the flag alone does not prove insertion focus remains correct. Test actual focus and keyboard behaviour during capture, processing, model changes, and returning from settings. [Nonactivating panel style](https://developer.apple.com/documentation/appkit/nswindow/stylemask-swift.struct/nonactivatingpanel)

For this scope, leave the transcription engines, recording pipeline, local storage format, and hotkey contract intact. New playback, recording pause, shared accounts, cloud sync, transcript chat, and task management need separate product decisions. None is required to make these applications feel finished.

## 8. Asset handoff and build order

### Delivered now

Four high-resolution raster concept plates (the identity board among them, since replaced by the rendered family board), this shared visual direction, two app-specific interaction specifications, and the exact image prompts. Images were created with the built-in image generation tool and saved into this repository. They are suitable for evaluating the direction and guiding production artwork; their pixels are not to be embedded as application UI.

### Production assets to create after direction selection

| Asset | Required versions |
|---|---|
| Meetfacts mark | Vector master, black, white, on-tile presentation, optical small-size glyph |
| HoldFn mark | Vector master, black, white, on-tile presentation, optical small-size glyph |
| Wordmarks | The system font (SF Pro Semibold) in the lockup; no outlined artwork |
| Legacy app icons | Full existing `.iconset` size set and tested `.icns` for both apps |
| Modern app icons | Layered source if packaging adopts the supported Composer workflow |
| Menu-bar glyphs | Template assets, 1×/2×, idle and meaningful state variants where implemented |
| Interface tokens | Native semantic colour assets, spacing/type rules, appearance mappings |
| Final product imagery | Actual screenshots from built apps in both appearances |

Create true vector paths for the marks instead of auto-tracing the soft edges of a rendered concept. Compare black silhouettes at 16, 20, 32, 64, and 128 pixels before approving the 1024-pixel versions. Confirm both are identifiable in monochrome and at ordinary Dock size.

### Recommended sequence

1. Finalise both logo silhouettes together; test them small before finishing large icon materials.
2. Establish the shared visual tokens in each app, preserving system preferences and native controls.
3. Restyle Meetfacts's library, transcript, speaker actions, and summary without adding recording features.
4. Refine HoldFn's current overlay, including focus behaviour, compact sizing, and reduced motion.
5. Add the proposed state presentation and settings surfaces with explicit runtime contracts.
6. Validate both themes and accessibility settings; capture actual product screenshots for the website.

Do not introduce a shared UI package merely to share a handful of colour tokens across two small applications. Document identical names and values first; share code only if it solves an observed maintenance problem.

## 9. Acceptance criteria

### Visual acceptance

- The marks are distinguishable without colour and remain legible at menu-bar and notification size.
- Meetfacts's content is the strongest visual element; the selected library row supports orientation without dominating.
- Both appearances have equally deliberate hierarchy. Light mode is a complete silver-and-paper environment.
- HoldFn looks like a small dictation instrument in the user's current workspace, not a second writing application.
- Actual rendered body text meets a 4.5:1 contrast target; essential non-text controls meet 3:1. Check composited surfaces and real focus states.
- No working text is obscured by textures, fog, glare, or transparency.

### Functional acceptance for a future implementation

- Meetfacts remains usable at 760 × 460, 1000 × 640, and 1440 × 900, including long titles, long paragraphs, mixed German/English text, and many speakers.
- Text selection, copying, corrections, speaker rename/merge, search navigation, and summary states still work by keyboard.
- HoldFn keeps destination focus through hold/release and hands-free recording; long previews do not clip or resize the screen-level panel unpredictably.
- Permission denial, unavailable model, disconnected microphone, no speech, and transcription failure each have an honest, recoverable state.
- Clipboard recovery follows the user's preference, and success messaging never claims verified insertion without evidence.
- Recording and processing UI follow actual lifecycle events; local inference is not slowed by decorative animation.
- Idle custom animation stops. With recording/processing inactive, the redesigned UI starts no perpetual drawing loop.
- Reduce Motion, Reduce Transparency, Increase Contrast, VoiceOver, and Full Keyboard Access are checked on native builds.

The interaction specifications supply the detailed app-specific cases. These are acceptance targets for the future build, not test results for these static concept images.

## 10. Review notes for the concept plates

The images establish identity, material, hierarchy, and composition. They intentionally use a short readable sample rather than reproducing a private long meeting. Generated text and geometry are illustrative; native controls, source-backed labels, and the numeric specifications in this package govern implementation.

For Meetfacts, reduce the large presentation avatars to 20-point working identity cues; preserve the existing sort and sidebar-toggle actions even where the illustration omits them. For HoldFn, distinguish the independent Ready popover study from the Listening overlay study: they are separate states shown together on a board, not a claim that the running app should report both simultaneously. The left editor is a destination-app illustration. Production typography must use real text and real control labels.

The shared design principle is practical: **a memorable object at the moment of recognition, and a calm, precise tool at the moment of work.**

### Handoff verification

The three specifications received an independent review for capability accuracy, consistency, and native implementation practicality. Local artifact/source links were checked. Every specified primary, secondary, accent, and semantic text token was checked against the listed surfaces: the lowest calculated text contrast was 5.30:1; the lowest essential-border contrast was 3.79:1. These arithmetic checks do not validate the generated image pixels or a future native rendering. All four concept plates were visually inspected; production adjustments are recorded above. No native build or interaction test is claimed for this design-only task.
