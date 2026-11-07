# Changelog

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
