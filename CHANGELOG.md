# Changelog

## 1.2.14 — 2026-11-07

### Updates and setup

- When an update cannot install, Meetfacts says so the next time it opens, and the menu offers the download until you take it. After a failed update Meetfacts also comes back by itself, with or without open at login.
- After an update installs, a What’s New window shows what changed.
- An update waiting for a recording to finish says so in the menu: “Meetfacts 1.2.14 installs when this recording stops”.
- Check for Updates… is always in the menu, and Settings › About turns automatic checks and automatic installs on or off. Meetfacts no longer asks about update checks at its second launch.
- An update found by the daily check no longer opens its window behind other windows: a notification and the menu say it is ready.
- The welcome window offers to open Meetfacts when you log in, mentions the 30-day Pro trial and says where recordings are saved. Closed before the end, it opens where you left it, and the menu offers Finish Setting Up Meetfacts….
- Opened straight from its disk image, Meetfacts asks to be moved to Applications first, and does not set itself to open at login from there.
- Settings › General has Uninstall Meetfacts…. It lists what it removes and how much space that frees, and what stays: your recordings, settings, licence and trial always stay. It can also free this Mac’s licence activation.
- A speech model download that fails says why in plain words — offline, not enough space, or a folder Meetfacts cannot write to — with Try Again. Meetfacts checks for space before it starts, and the welcome window’s download tries again by itself once the Mac is back online.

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
