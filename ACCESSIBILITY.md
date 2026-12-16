# Accessibility

This page lists what Meetfacts supports today, as far as the code in this
repository shows. If something here doesn't hold on your Mac, that's a bug:
please [open an issue](https://github.com/weidhaus/meetfacts/issues/new?template=bug.yml).

## What works

- **VoiceOver.** The menu bar item announces when a recording starts, pauses
  and stops, counts down before an automatic stop, and says when something is
  wrong, whichever app is in front. With VoiceOver on, the consent reminder
  announces itself and stays open until you close it instead of closing
  after 10 seconds. Controls have VoiceOver labels; decorative images are
  hidden from VoiceOver.
- **Text size.** In the meeting library, View › Bigger (⌘+), Smaller (⌘−) and
  Actual Size (⌘0) set the transcript and summary text from 14 to 30 points.
- **Increase Contrast.** The app window, settings and transcripts switch to
  stronger colours and edges when Increase Contrast is on in System Settings ›
  Accessibility › Display. Speaker colours and text then aim for at least 7:1
  contrast.
- **Reduce Motion.** Onboarding, the meeting window, the player and the drop
  overlay drop their animations when Reduce Motion is on.
- **Keyboard in dialogs.** Return confirms and Escape cancels in onboarding,
  the consent reminder and the editing sheets; ⌘Return saves an edited
  speaker name.
- **Readable output.** Transcripts and summaries are plain text you can
  export as TXT, Markdown, SRT, VTT or JSON and read in any tool you like.

## Known limits

- **Recognition isn't equal for every voice.** Accents, dialects, speech
  differences, crosstalk and quiet speakers are recognised less well, and
  speaker detection can mix people up. The speech models are other people's
  work; you can choose another in Settings › Models.
- **No full audit yet.** The app is built from standard macOS controls and
  labelled for VoiceOver, but it hasn't had an end-to-end VoiceOver audit.

## Report a barrier

[Open an issue](https://github.com/weidhaus/meetfacts/issues/new?template=bug.yml)
and say which screen or feature, what you use (VoiceOver, Switch Control, a
keyboard only, a display setting) and what got in the way. If you'd rather not
post in public, write to contact@meetfacts.com. Pull requests that fix a
barrier are very welcome.
