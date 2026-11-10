# Meetfacts brand

**Name:** Meetfacts. One word, capital M, lower-case f: never MeetFacts, and
not all caps in running text. The command, the bundle file and paths stay
lower-case `meetfacts` ([naming](../docs/naming.md)). Native UI labels use the
system font.

![Brand board](brand-board.png)

Meetfacts is one of three apps that sit together in the menu bar and the Dock:
Chronato, HoldFn and Meetfacts. They draw the same way, with round outer ends,
a straight cut, and a gap before one small accent: Chronato's tomato dot,
HoldFn's caret, Meetfacts' amber dot. Since palette C ("Sister pair", November
2026) HoldFn and Meetfacts share two hues and swap which one leads: HoldFn leads
with blue, Meetfacts with amber, and Meetfacts draws the two sides of a call as
amber (your microphone) and blue (everyone else).

## The mark: Meeting point

An M whose two halves stop just short of the middle. Each diagonal ends in a
straight cut before it reaches the other, and the **dot** sits where they would
have met: the fact the meeting lands on. Read as a letter it is an M. Read as a
picture, two sides come together and leave one thing between them.

What makes it Meetfacts' own, and not just "an M with a dot":

- **The M is open.** The diagonals stop in straight cuts before they meet, so the vertex is a gap. Gmail's M, like nearly every M, is one continuous stroke.
- **The dot sits on V**, the point both diagonals aim at, centred on the axis. It is never above the M like an i's dot, and never down between the feet.
- **Round outside, straight inside.** The feet and apexes are round; the two cuts facing the dot are straight. This matches Chronato's round tail and straight cut.

Construction on a 64-unit grid, y up. The master is `BrandMark.master` in
`Sources/meetfacts/UI/BrandMark.swift`. The generated `mark.svg` repeats the
numbers in a comment (y down there).

| Part | Value |
|---|---|
| Stems | Centre lines x 17 and 47, weight 7.2, round ends: feet centred at y 17.6, apexes at y 46.4 |
| Diagonals | Weight 6.4 (89 % of the stems, so the shoulders stay light). Each centre line aims at V and is tangent to a circle of radius 0.4 round its apex's centre, so the upper edge grows out of the apex's round |
| Cuts | Straight, at right angles to the stroke, 8.0 from V (the dot's radius plus 3.6), 5.5 clear between the two cuts |
| Dot | Diameter 8.8, centred on V (32, 29.5), 3.6 clear of each cut. Larger than the stems, because it is the point of the mark |
| Size | 37.2 × 36 units, 58 % of the grid like Chronato's C. The bounding box is centred, and the ink covers 16.7 % of the tile, as Chronato's does |

At 16 px the icon uses a redraw on the pixel grid (`BrandMark.small`, in the 16
px canvas's own pixels): 2 px stems on x 3–5 and 11–13, flat feet on y 4, a
round top reaching y 13, 1.4 px diagonals, and a 2.2 px dot at (8, 7). That
leaves one dark row between each diagonal and the dot, so the gap survives.

## Colours

| Name | Hex | Use |
|---|---|---|
| Amber | `#FFB547` | The dot, flat. Also the app's accent in dark mode, under `#14100A` text |
| Studio amber | `#B85A00`, text `#8A4B00` | The app's light-mode accent (`Studio.Theme.amber`): `#B85A00` fills under white; text and controls on the app's light surfaces use `#8A4B00`, since `#B85A00` is under 4.5:1 there |
| Tracks | `#E08A00` / `#FFB547`, `#2F5BFF` / `#7FA2FF` | Your microphone and everyone else, light / dark (`Studio.Tokens.trackYou`, `trackThem`). Their inks, for text, are `#8A4B00` / `#FFC977` and `#1F3FB8` / `#ADC2FF`; each token has an Increase Contrast value |
| Speakers | amber, then blue, mauve, sea, slate | In a transcript, "me" is always the amber track ink; the other voices take the blue track ink first, then the rest in the order they speak (`SpeakerPalette`) |
| App accent | `#B85A00`, `#8A4B00` with Increase Contrast | `AccentColor` in `Branding/Assets.xcassets`: what AppKit draws selection, checkboxes, focus rings and default buttons in, while the accent in System Settings is Multicolor |
| Tile | `#2A2113` | The app icon's tile, flat |
| Mark | `#F3E6D2` | The M on the tile, flat |
| Graphite | `#1E1F22` | The flat mark on light backgrounds |
| Silver | `#C9CCD1` | The flat mark on dark backgrounds |
| Paper | `#FBFAF7` → `#E9E7E2` | The light variant's tile. Its M is graphite `#2C2F35` → `#1C1E22` |

- **The app icon is the warm dark tile** with the cream M and the amber dot, in both appearances. The light variant (paper tile, graphite M) is for print and light documents. It is not shipped as an icon.
- **In the mark, amber is the dot only.** Never the M or the tile. As text on white it needs the deeper `#8A4B00` (`#FFB547` is 1.8:1 on white).
- **The user's theme never recolours the mark.** Amber is the default theme and the brand; Graphite, Ocean, Moss and Plum change only the app's accent, and only where SwiftUI tints: the system-drawn selection, checkboxes and focus rings stay the amber `AccentColor`.
- **The accent rule:** the dot is about 1.4:1 against the mark (`#FFB547` on `#F3E6D2`, 1.43:1), so it separates from the M by brightness, not only by hue, at 16 to 32 px. `make icon` checks it.
- The tile, mark and dot are flat, with no bevel and no baked shadow; the icon keeps a hairline of light along its top edge. In the Icon Composer icon the system adds glass, light and shadow.

## Usage

- **The mark alone**, or the **app icon with the wordmark**, never the bare mark directly before the word "Meetfacts", which reads as "M Meetfacts". In the lockup, the icon tile comes first, then "Meetfacts" in SF Pro Semibold with slight negative tracking. The tile is about twice the cap height and sits about half the cap height from the word, measured from the tile's edge, not the icon canvas's transparent margin. The app follows this in Settings → About (a 32 pt tile beside 22 pt text), and at a smaller size in the library header (22 pt beside 20 pt). `AppIcon.image(points:)` draws the tile alone, so it lines up with the text below it, with a hairline of white at 22 % round its edge: the tile is 1.11:1 on the dark sidebar, and the system's glass edges the shipped icon the same way.
- In a one-colour version (black, white, graphite or silver), the M and the dot take the same colour (`mark.svg`, `currentColor`).
- Don't rotate, mirror, outline or stretch the mark. Don't join the diagonals, round their cuts, or close the gap onto the dot. Don't move the dot off V, recolour it with the UI accent, or put text inside the mark.
- Leave clear space of at least a quarter of the mark's height on all sides.
- The smallest sizes are 16 px for the app icon and the dedicated 18 pt glyph in the menu bar. The flat mark needs at least a 32 px box (the M itself about 19 px wide). Smaller than that, its cuts close onto the dot, so use the icon.

## Menu-bar glyph

`MenuBarController.glyph(_:)` in `Sources/meetfacts/UI/MenuBarController.swift`
draws `BrandMark.glyph(_:)`. It is an 18 pt template image, an optical redraw
rather than a scaled copy. It is static, and the only tint is the app's own
systemRed while recording. The axis is x 9. The stems' edges sit on half points,
so they are whole pixels at 2x.

- **Idle: a thin M.** 1.5 pt stems on x 3.25 and 14.75, a 3.2 pt dot on V at y 8, and 0.45 pt cuts that close up at 1x. It reads as a plain M at rest.
- **Recording: the M at full weight.** 2.5 pt stems on x 2.75 and 15.25, the cuts open (1 pt), and a 4.6 pt dot. Shape and weight both change, so the state reads without the red, at 1x and 2x. The red is systemRed (`contentTintColor`), as before.
- **Paused: the recording's M with a pause sign for the dot.** The heavy M and its cuts stay; in the dot's place, two 1 pt bars, 4 pt tall (y 5 to 9) and 2 pt apart (x 7–8 and 10–11), on whole points so they are whole pixels at 1x. Never red: you are not being recorded.
- **Transcribing: the thin M round a ring.** The idle M, with a 5 pt ring (1.2 pt wall) on V at y 7.8 and 0.8 pt cuts. Loading the speech model counts as transcribing. A failed transcription goes back to idle and says so in the menu.
- **Precedence:** recording (paused or not), then transcribing, then idle, because a new recording can start while the last one is still transcribing.
- Each image carries its state for VoiceOver: "Meetfacts", "Meetfacts, recording", "Meetfacts, recording paused", "Meetfacts, transcribing".
- **Problem badge:** while Health has a problem, a 4 pt badge sits top right on any state, centred on (16, 16) so it is whole pixels at 1x, inside the 18 pt square with a 0.75 pt clear gap, so the item never changes width. A filled disc means critical ("you are not being recorded"); a ring means a warning (low disk). The description and tooltip name the first problem.

## Files

- `mark.svg`: the flat mark in one colour (`currentColor`).
- `logo.svg`: the two-colour flat mark for web pages, on its own. The M is graphite in light mode and silver in dark mode; the dot is amber.
- `Assets.xcassets`: the app's `AccentColor`, compiled into the same `Assets.car` as the icon (actool's `--accent-color AccentColor`, and `NSAccentColorName` in the bundle's Info.plist).
- `Meetfacts.icon`: the Icon Composer document. `icon.json` holds the tile's fill and two glass layers, `Assets/m.svg` and `Assets/dot.svg`, so the glass treats the dot as its own piece. It compiles with `xcrun actool "$PWD/Branding/Meetfacts.icon" --compile <dir> --platform macosx --minimum-deployment-target 26.0 --app-icon Meetfacts --output-partial-info-plist <dir>/partial.plist`. Give actool absolute paths, the output ones too: its ibtoold daemon resolves relative paths against its own working directory. `meetfacts install` and `meetfacts bundle` do this (`AppIcon.bundle`) when the binary was built in this checkout and Xcode is installed, and put the result in the .app as `Contents/Resources/Assets.car` (`CFBundleIconName` Meetfacts), with `LSMinimumSystemVersion` as the deployment target. Otherwise the .app carries the .icns alone and the command says so, and a release `meetfacts bundle` refuses to build. Icon Composer also draws one vector at every size, so the 16 px redraw exists only in the .icns.
- `AppIcon.icns`: every macOS size. These are the same pixels `AppIcon.swift` writes into `meetfacts.app` as `meetfacts.icns` (`CFBundleIconFile`), the fallback beside `Assets.car`.
- `logo-1024.png`: the macOS icon at 1024 px, for presentations and the README.
- `brand-board.png`: this page's board.

`make icon` writes all of them except `Meetfacts.icon/icon.json`, which is
edited by hand or in Icon Composer. It compiles `scripts/make-icon.swift`
together with `Sources/meetfacts/UI/BrandMark.swift`, the one copy of the
geometry. The app draws from that same file: the icon at install
(`AppIcon.swift`), the menu-bar glyph and the lockups. The script stops if a
glyph leaves its 18 pt box, the cuts close, the master moves off centre, the
ink drifts from 16.7 %, or the accent rule breaks. `make test` checks the
glyphs as well.
