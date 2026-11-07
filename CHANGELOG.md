# Changelog

## 1.2.14 — 2026-11-07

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
