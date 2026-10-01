# Meetfacts + HoldFn · Application art direction

## The quiet instrument

**Two distinctive Mac applications, built from the same material language: a conversation becomes a record; a thought becomes text.**

Meetfacts should feel like opening a carefully composed recording notebook. HoldFn should feel like a precise instrument that appears when you speak and gets out of the way when you continue. Their shared identity comes from graphite, satin silver, disciplined typography, and a small amount of warm or sage colour. Their different silhouettes and working surfaces make them immediately distinguishable.

Prepared 21 September 2026. Scope confirmed by the user: **application art direction, logo concepts, and UI concepts**. This package does not implement or install changes to either native app. The four generated images are concept plates, not screenshots of working software, final vector logo masters, or tested accessibility results.

This direction extends [the holdfn website art direction](/Users/cweidhaus/DEV/quill-parrot-website/art-direction-v2.md). The website can take the visitor through a cinematic environment; the applications express that environment through their icons, quiet depth, and purposeful transitions. All measurements below are proposed design values in macOS points unless explicitly labelled pixels.

### The deliverables

- [Shared identity board](/Users/cweidhaus/DEV/meetfacts/design/application-assets/identity-board.png): logo and app-icon concepts for both products.
- [Meetfacts, dark transcript](/Users/cweidhaus/DEV/meetfacts/design/application-assets/meetfacts-dark-concept.png): proposed reading workspace.
- [Meetfacts, light summary](/Users/cweidhaus/DEV/meetfacts/design/application-assets/meetfacts-light-summary-concept.png): corresponding light appearance and summary composition.
- [HoldFn interface board](/Users/cweidhaus/DEV/meetfacts/design/application-assets/holdfn-concept.png): dictation overlay, proposed popover, and state studies.
- [Meetfacts interaction specification](/Users/cweidhaus/DEV/meetfacts/design/meetfacts-interaction-spec.md) and [HoldFn interaction specification](/Users/cweidhaus/DEV/meetfacts/design/holdfn-interaction-spec.md): functional contracts and implementation boundaries.
- [Exact generation prompts](/Users/cweidhaus/DEV/meetfacts/design/application-assets/generation-prompts.md): reproducible creative intent and reference roles.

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

![Meetfacts and HoldFn application identity concepts](/Users/cweidhaus/DEV/meetfacts/design/application-assets/identity-board.png)

| Property | Meetfacts | HoldFn |
|---|---|---|
| Product role | Meeting recording and searchable transcripts | Dictation into the application already in use |
| Emotional character | Composed, attentive, durable | Immediate, expressive, unobtrusive |
| Core mark | A split feather resolving into a writing stem | A holdfn profile resolving into the letter P |
| Brand accent | Warm amber | Pale sage |
| Main surface | A resizable reading window | A small overlay and menu-bar controls |
| Brand line | Keep the conversation. | Speak. Continue. |

These lines belong in onboarding or brand presentations. Do not place a marketing slogan above every working transcript or inside the recording pill.

### Meetfacts logo: the split feather

The silhouette runs from lower left to upper right. Two broad tapered vanes meet around one negative-space slit. The slit continues toward a slender writing stem. The mark communicates writing without relying on a stock pen-nib outline or detailed bird plumage.

Draw a clean vector master on a 64 × 64 unit grid. Keep the core silhouette inside an approximately 46 × 52 unit area, with optical rather than mathematical centring. Aim for a roughly 42-degree diagonal. Use two confident outer curves and one open internal cut; avoid a row of decorative barbs. Preserve a visibly tapered stem, but widen it for the smallest sizes.

For a 16-point menu-bar glyph, use an optical redraw inside a 16 × 16 frame: no bevel, no gradient, no shadow; two broad masses and an open cut of approximately 1.5 points at its narrowest intentional section. The exact curves must be tuned on actual 1× and 2× screens. This small master will necessarily be less delicate than the large icon.

### HoldFn logo: the speaking P

The mark is a compact right-facing profile. A round upper bowl forms the head and the P; a short hooked beak makes the bird recognisable; the left stem terminates in a diagonal tail. An isolated circular eye supplies one clear identifying detail. Omit feet, decorative wings, rainbow plumage, and a cartoon expression.

Use the same 64-unit master grid and comparable visual mass to Meetfacts, not identical bounding-box dimensions. The top bowl should carry about two-thirds of the mark's visual weight. Separate the beak with a simple curved negative-space cut. Keep the eye comfortably open at medium sizes; simplify or omit it if necessary in the 16-point optical version. A dark dot that collapses into noise is worse than a slightly simpler silhouette.

The P association is secondary. Recognition as a compact speaking bird matters more than forcing a typographic puzzle.

### Wordmarks and clear space

Use title case: **Meetfacts** and **HoldFn**. Use the same neutral grotesk family as the website for identity artwork, with medium weight and modest negative tracking. Retain its font licence. Native application labels use the system font; a custom wordmark must not turn every UI label into branded lettering.

Set the mark-to-word gap to roughly half the wordmark cap height. Keep at least one quarter of the symbol's height clear on all sides in standalone applications. Do not add “AI”, a waveform, a microphone, or the holdfn key into either mark. A small “by holdfn” endorsement may appear in About or setup, not in the menu bar.

### Icon family and material recipe

The concept board shows the intended material character: a graphite base and a shallow, sculpted silver symbol. The object feels tangible because of a broad highlight, a dark contact edge, and a restrained bevel. The logo must still work as a completely flat one-colour silhouette.

For a 1024-pixel concept render, use this starting art specification:

| Element | Direction |
|---|---|
| Base | Graphite `#252B2E`, satin finish, gently convex impression |
| Meetfacts symbol | Warm silver `#DCDDD6`, amber restricted to reflected edge colour |
| HoldFn symbol | Sage silver `#C6D3C4`, no luminous green |
| Symbol coverage | About 55–63% of icon width; optically equal weight across the pair |
| Relief | Shallow embossed appearance, roughly 8–12 px in the 1024 px artwork |
| Bevel | Fine 2–4 px equivalent; no chrome outline |
| Main light | Broad upper-left softbox, warm neutral, dominant over fill |
| Fill | Cool neutral, about one-third of the main light's visual strength |
| Camera | Almost front-on; no perspective that makes one edge substantially smaller |
| Grain | Barely visible at large presentation size; absent in small app assets |
| Shadow | Tight under the symbol; avoid a second dramatic baked outer drop shadow |

These are art-production starting points, not renderer-independent physical light values. The generated board overstates the grain and thin feather tip slightly. Reduce grain in final artwork and open the feather cut at small sizes. The board also has a soft halo around some flat marks; remove that from the vector masters. The written construction rules take precedence over generation artefacts.

Use a separate path for the tiny menu-bar glyph and the large app icon. Apple’s current layered-icon workflow uses square, unmasked artwork and system-applied treatments; keep the recognisable silhouette across its appearances. [Apple app-icon guidance](https://developer.apple.com/design/human-interface-guidelines/app-icons)

Both repositories currently generate legacy `.icns` assets at install time. Preserve that working route for their supported systems. Do not replace it with an Icon Composer-only dependency in a visual refresh. A future Xcode packaging workflow can add layered icons and generated fallbacks, with compatibility verified on the apps' minimum systems. [Icon Composer documentation](https://developer.apple.com/documentation/xcode/creating-your-app-icon-using-icon-composer)

## 3. Shared visual system

### Appearance and colour

Default to the user's system appearance. Offer **System / Light / Dark** in the proposed appearance controls. Meetfacts currently has accent selection, not this complete custom appearance system. Preserve existing stored accent preferences. Add a clearly named **Studio** brand-accent option rather than silently rewriting an existing preference.

The concept plates use Studio. Where the user chooses the system accent, use it for focus and selection while preserving the neutral material hierarchy. Semantic recording and error colours remain independent of the brand accent.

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
| `meetfacts-accent-ink` | `#E6BA85` | `#805019` | Active labels and focus |
| `holdfn-accent-ink` | `#B9D8C5` | `#355B47` | Active labels and focus |
| `on-accent-fill` | `#171A1B` | `#171A1B` | Text over amber/sage fills |
| `recording-ink` | `#FFB3AA` | `#9A2D25` | Recording dot plus explicit label |
| `error-ink` | `#FFB3AA` | `#9A2D25` | Error symbol and explanation |

Amber fill stays `#E6BA85`; sage fill stays `#B9D8C5` in both themes. Do not use the pale fill colour as small text on a light background. Decorative separators need not outline every content block. Essential boundaries and focus indicators use the stronger control token.

Selection uses a low-intensity accent-tinted background, a leading 3-point indicator, and a label weight change. At high contrast, add a solid outline. The indicator makes selection legible without depending on tint alone. Test the final composited colour, including hover, selected, disabled, and material states.

Use muted amber, sage, slate blue, and mauve for speaker identities. Maintain the same mapping within a session and supply names or initials alongside colour. Assigning a universal cross-session identity colour would need a stable person identifier; do not promise it from a per-session palette.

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

Use a 4-point base spacing unit: 4, 8, 12, 16, 24, 32, and 40. Native control sizing takes priority where it has platform-defined metrics. Use 8-point rounding for selected rows, 10–12 for small control groups, and 14 for custom popovers. Preserve the system's window rounding and traffic lights.

The transcript is an open reading surface, not a stack of floating cards. Popovers and editors are raised because they perform a different task. Use at most one quiet shadow per floating surface. Material transparency is optional and restricted to secondary chrome; reading and preview text always have a reliable opaque backing.

## 4. Meetfacts: the conversation workspace

![Meetfacts dark transcript concept](/Users/cweidhaus/DEV/meetfacts/design/application-assets/meetfacts-dark-concept.png)

### Composition

Retain a two-column split view. Default window: **1000 × 640**; minimum: **760 × 460**. Sidebar: **260** ideal, **240–320** adjustable. Toolbar: approximately **52** high, with native window controls and sidebar toggle. The title moves into the reading area rather than being duplicated as a competing toolbar headline.

The sidebar begins with a small flat mark and Meetfacts label, followed by search, month groups, and session rows. Rows show the current title plus date/duration, using actual metadata and existing fallback titles. Do not invent polished meeting names if the recording has none. The concept's “Google Chrome call” is an existing title pattern, not a new editable naming feature.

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

Use a graphite capsule with six sage level bars, a hairline separator, and up to two lines of preview text. The waveform occupies about 44 × 22 points; label and preview occupy the flexible area. Start compact before the first preview arrives. Expand smoothly as words become available, up to a visible width near 520 points inside a proposed **560 × 84** transparent panel. The extra height is an explicit change from today's 560 × 64 panel to accommodate a state helper without clipping.

The overlay remains nonactivating and click-through. No copy button, settings button, draggable handle, or close button belongs inside a panel that ignores mouse input. Put recovery and controls in the menu-bar surface. Respect the screen's usable frame and avoid the Dock. If the implementation changes active-display placement, test it as a new behaviour.

During ordinary recording the helper reads **Listening · Release Fn to finish**. During hands-free it reads **Hands-free · Tap Fn to finish**, with a simple lock cue. Both display the user's actual configured shortcut; Fn is the default illustrated in the plate. The existing hands-free workflow needs a new explicit presentation state to support this distinction.

When the key is released, show **Transcribing** while final recognition runs. Retain the latest preview as context, without a premature checkmark. Once text is ready, attempt insertion through the existing workflow and dismiss quietly. The app cannot currently verify insertion into the destination; never present “Inserted successfully.” Only show “Copied” when a clipboard operation has confirmed success; propagating that result requires implementation work.

The mockup's “Project notes” window represents another application. It is not a new HoldFn editor. The dictated sentence remains in the overlay during capture and reaches the destination only after finalisation.

### Proposed menu popover

The right-hand panel is **new presentation over existing functionality**, not the current native menu. Target width 328–360 points and content-driven height. Keep a flat mark, product name, and actual state at the top. Follow with shortcut, microphone, model, preview, and cleanup; then last-transcript recovery and Settings/Quit.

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
| Selected row change | Fill and leading indicator transition | 100 ms |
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

The design was checked against Meetfacts `b4bcd9a` and HoldFn `c877a8b`.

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

Four high-resolution raster concept plates, this shared visual direction, two app-specific interaction specifications, and the exact image prompts. Images were created with the built-in image generation tool and saved into this repository. They are suitable for evaluating the direction and guiding production artwork; their pixels are not to be embedded as application UI.

### Production assets to create after direction selection

| Asset | Required versions |
|---|---|
| Meetfacts mark | Vector master, black, white, warm-silver presentation, optical small-size glyph |
| HoldFn mark | Vector master, black, white, sage-silver presentation, optical small-size glyph |
| Wordmarks | Outlined identity artwork plus font/licence provenance |
| Legacy app icons | Full existing `.iconset` size set and tested `.icns` for both apps |
| Modern app icons | Layered source if packaging adopts the supported Composer workflow |
| Menu-bar glyphs | Template assets, 1×/2×, idle and meaningful state variants where implemented |
| Interface tokens | Native semantic colour assets, spacing/type rules, appearance mappings |
| Final product imagery | Actual screenshots from built apps in both appearances |

Create true vector paths for the marks instead of auto-tracing the soft edges of a rendered concept. Compare black silhouettes at 16, 20, 32, 64, and 128 pixels before approving the sculpted 1024-pixel versions. Confirm both are identifiable in monochrome and at ordinary Dock size.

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
