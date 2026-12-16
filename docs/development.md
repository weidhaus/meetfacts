# Developing Meetfacts

How to build, test and release Meetfacts from this repository. For
contributing in general, see [CONTRIBUTING.md](../CONTRIBUTING.md); for using
the app, the [guide](guide.md).

## Install from source

```sh
git clone https://github.com/weidhaus/meetfacts.git quill
cd quill                              # the checkout directory is still named quill
swift build -c release --arch arm64
sudo cp .build/release/meetfacts /usr/local/bin/meetfacts
meetfacts install --launch-at-login   # optional — runs in the background on login
```

**Requires:** macOS 26+ on Apple Silicon (Core Audio process taps for system
audio — no virtual device, no kernel extension). There is no Intel build.

## Stack

- **Swift** — single SPM executable target
- **Core Audio process tap** (`AudioHardwareCreateProcessTap`, macOS 14.2+) —
  system audio capture via a private aggregate device
- **Core Audio HAL input unit** — mic capture, input only (AVAudioEngine only
  for the opt-in voice processing, which needs an output)
- **AVAudioFile** — streaming AAC encode into CAF
- **FluidAudio / Parakeet** — on-device Core ML transcription
- **NSStatusItem** — the whole UI

## Notifications and the app wrapper

`meetfacts install` places a minimal `LSUIElement` wrapper at
`~/Applications/meetfacts.app` and points the LaunchAgent at it. Two reasons, both
about identity:

- Launch Services ignores the embedded `__TEXT,__info_plist` and reports no
  bundle identifier for a bare executable. Without one, `UserNotifications`
  refuses to post, and notifications fall back to AppleScript — which shows the
  blank osascript badge instead of meetfacts's icon.
- The bundle is signed with its designated requirement pinned to the
  identifier, so a reinstall is not "new code" to macOS and your Privacy grants
  survive it. A Developer ID build also pins Developer ID and the team, so
  code that merely claims the identifier is not accepted as an update.
  Signing picks the team's Developer ID by SHA-1; with more than one in the
  keychain the newest certificate wins, and `DEVELOPER_ID_SHA1` overrides.

The icon is drawn at install time from the same mark as the menu bar
(`BrandMark.swift`, [Branding/brand.md](../Branding/brand.md)), so there is still
no resource bundle to ship next to the binary. A binary built from this
checkout also compiles `Branding/Meetfacts.icon` with Xcode's `actool` into
the bundle's `Assets.car` (`CFBundleIconName`), the layered icon macOS 26 draws
with its glass; `meetfacts.icns` stays as `CFBundleIconFile`. Without the
checkout or `actool`, the wrapper carries the `.icns` alone and says so; a
release `meetfacts bundle` refuses instead.

## Testing the oMLX redirect refusal

The guide's [Summaries](guide.md#summaries) section says what Meetfacts
promises about a remote oMLX server. This is how that promise is checked.

Of those three, the redirect refusal is the one that cannot be established by
reading the code: whether `URLSession` asks before it follows a `3xx` is
Foundation's behaviour, not meetfacts's. So `selftest` stands up two throwaway
HTTP servers on loopback, points the engine at one, has it answer `301`, `302`,
`303`, `307` and `308` naming the other, and requires the second server to have
received nothing at all — no request, no transcript, no `Authorization` header.
One of those is deliberately repeated without clearing Foundation's cache,
because a `301` is cacheable: a redirect that comes back out of the cache is
refused in exactly the same way, and for that request answering from the cache
sends less than asking again would. That is not a general claim in the cache's
favour — a remembered `3xx` can outlive the configuration that produced it and
go on reporting a wrong address after the server has been fixed, which is why
restarting meetfacts is the cure for that one. The permission is still checked
before every load, cache hit or not.
It then drives the identical redirect through `URLSession.shared`, which *does*
follow it, so the check can still fail: go back to the shared session and the
"received nothing" assertions break instead of quietly passing.

What "received nothing" means precisely: the second server records complete
HTTP requests, so the checks establish that none arrived there — not that no
connection was ever attempted. The engine's refusal is unconditional in the
source, and these checks are about whether Foundation honours it.

The engine that sends those requests is built with a key the check made up, so
`selftest` never carries the oMLX key of whoever ran it to a throwaway
listener: the credential source is something the engine is given, the real one
by default and a fixed one only when asked for by name, and a separate section
requires a fixed one to call neither `OMLXKey.typed()` — the keychain query —
nor `OMLXKey.fromSettings()`. Read that for what it measures: it says
meetfacts' own oMLX key source went unconsulted, not that no credential store
was touched by anything in the process. `URLSession`'s own ambient credentials
do not pass through those two calls, and establishing *they* were unused would
take a session carrying no credential storage and refusing every
non-server-trust challenge — a wider transport policy than this claims. The
end-to-end live-key case, like the `OMLXKey` section itself, is behind
`--keychain` and so does not run in CI; what CI runs is the isolation
direction.

```sh
swift run meetfacts selftest --only omlx  # address, transport, redirects, credential source, permission lifetime
```

**The gap in that:** every case is plain HTTP, so a redirect *down* from a TLS
endpoint to `http://` is not exercised live. That needs a certificate the
harness trusts, which can be arranged without weakening the trust the app
relies on, but is more machinery than this buys. What covers it instead is that
the refusal has no scheme branch at all — it refuses every proposed redirect,
including the scheme-changing case the self-check does drive.

**And the platform record:** CI runs this on macOS 27 (27.0.1, Swift 6.4), which
is not the oldest macOS the package supports. The same command has also been run
on the supported minimum — macOS 26.7.1, Swift 6.4, target `arm64-apple-macosx26.0`
— every section passing, with no difference in result from CI. These checks are
partly evidence about Foundation's own redirect and cache behaviour rather than
only about this code, so after a Foundation change the honest answer is to run
them again on both, which is one command on each.

## Shipping a release

`bundle` is the only way to make a release artifact, and in a Release build it
refuses rather than warns. Three things stop it, in this order:

1. **A placeholder Polar id.** `PolarConfig.isConfigured` is false while any of
   the four product ids still starts with `REPLACE-ME-`. The refusal names which
   ones. The production organization and licence-key benefit IDs are configured;
   this guard still rejects a build whose configuration regresses to placeholders.
2. **An identity that cannot be notarized.** Ad-hoc (`-`) and the self-signed
   `meetfacts-dev` certificate both fail `Install.usesTimestamp`; Gatekeeper
   refuses an un-notarized app on a customer's Mac, so exit 0 here would mean
   "built", not "shippable". Pass a real `Developer ID Application` identity.
   The certificate is judged by its SHA-1 and reported by its name.
3. **No `Assets.car`.** Needs `Branding/Meetfacts.icon` and Xcode's `actool`;
   without it the app lands in macOS 26's grey legacy tile. This one also
   deletes the half-made bundle on its way out, so there is nothing to ship by
   mistake.

All three are inside `#if !DEBUG`, so a debug `swift run meetfacts bundle` is
unaffected and still only prints warnings — which is what you want locally and
is also why the gate needs a test that does not go through the command:

```sh
make test                                       # includes the releaseGate section
swift run meetfacts selftest --only releaseGate  # just this gate
```

That covers `BundleCommand.releaseBlocker`, which is the decision itself. It
does **not** prove `run()` still consults it: `releaseGate` never goes through
the command. Note `make test` already builds `-c release`, so the binary it
runs does have the gate compiled in — it just never calls `bundle`. Driving it
is one more command:

```sh
swift build -c release --arch arm64
.build/release/meetfacts bundle --identity - --output /tmp/rel ; echo $?   # must be 1
```

**What breaks first:** the Polar check, for the reason in (1) — so a
`--identity -` run exits 1 for the *other* reason. Read the stderr line to tell
the two refusals apart. WEI-88 shipped this gate with nothing calling it and
closed while `bundle --identity -` still exited 0; if you change
`releaseBlocker`, change `releaseGate` in `SelfTest.swift` with it.

### Before you cut: check the ref

`bundle`'s refusals are about the build. They say nothing about the *ref* you
are building, and two things a release depends on are invisible to them: a
commit that has to be in the ref's history, and `SUFeedURL`, which is a
compile-time string in `Sources/meetfacts/Info.plist`. A ref can carry every required commit and
still ship a build that installs, runs, looks perfect, and silently never
updates again for the life of that install.

```sh
RELEASE_REF=origin/main ./scripts/check-release-ref.sh   # the ref you are about to cut
./scripts/test-check-release-ref.sh                  # prove the gate itself still works
```

The gate asserts that each pinned commit is an ancestor of the ref, then that
`SUFeedURL` is present, is not GitHub-hosted, and is `https` (today:
`https://updates.meetfacts.com/appcast.xml`). It encodes no hostname, so moving the feed again does not mean
editing it.

**What breaks first:** a pinned SHA that no longer resolves. `REQUIRED` pins
abbreviated SHAs, so a history rewrite — WEI-234 did one — turns the gate into
a refusal for every ref, which is worse than no gate because the next person
switches it off. That is what case 1 of `test-check-release-ref.sh` is for: run
it, and re-pin `REQUIRED` against the new history if it fails. Neither script
runs automatically yet (WEI-200).

## Removing a licence

Settings → Licence → **Remove Licence…** deletes the one keychain item that
holds the record: the key, and the name and email Polar returned with it. That
delete can fail — a locked keychain, a declined prompt — and when it does the
pane says so and keeps showing the licence as installed, because it still is.
It never reports a removal it did not perform (WEI-404): `KeychainVault.clear()`
returns `LicenceRemoval`, `errSecItemNotFound` counts as removed, and every
other `SecItemDelete` status reaches the pane as a sentence naming the status.

What local removal does *not* do: the activation stays in the Polar customer
portal, and the confirmation dialog says so. Removing it there is what frees
the seat.

The injected-failure path runs anywhere, with no keychain and no login session.
It replaces only the `SecItemDelete` call inside `KeychainVault` (`deleteItem`)
and leaves the handling of its status as shipped, so a change that swallows a
failed delete fails this section:

```sh
swift run meetfacts selftest --only licenceRemoval
```

The real keychain round trip is opt-in, because `SecItemAdd` blocks forever
where there is no login keychain:

```sh
swift run meetfacts selftest --keychain --only keychainVault
```

Neither is the end of it. The acceptance for a release candidate is done by
hand on the signed build, because entitlements and the signing identity decide
which keychain item the app can reach at all: activate a licence, press Remove
Licence…, confirm the item is gone from Keychain Access
(`com.meetfacts.Meetfacts.licence`, account `record`), then relaunch and
confirm it is still gone and the pane says Free. Record the candidate's source
SHA, its signing identity and the artifact hash — never the key or the
licensee.

## It used to be called quill

Renamed on 2026-09-29. The repository followed on 2026-10-01 and is now
`weidhaus/meetfacts`; only the checkout directory still carries the old name,
because the release tooling looks for it there. Everything the product
identifies itself by changed:

| | Before | Now |
|---|---|---|
| Command | `quill` | `meetfacts` |
| Bundle id, LaunchAgent label | `com.patronum.quill` | `com.meetfacts.Meetfacts` |
| App bundle | `/Applications/quill.app` | `/Applications/meetfacts.app` |
| Settings | `~/.config/quill/` | `~/.config/meetfacts/` |
| Licence, trial, speaker profiles | `~/Library/Application Support/quill/` | `~/Library/Application Support/Meetfacts/` |
| Licence `products` entry | `quill` | `meetfacts` |
| Env overrides | `QUILL_*` | `MEETFACTS_*` |
| Update feed | `downloads/quill/appcast.xml` | `downloads/meetfacts/appcast.xml` |

The first launch of a renamed build moves the two state directories to their new
names (`Rebrand.swift`) and boots out the old LaunchAgent, so settings, licence,
trial and named speakers carry over untouched. It is a move, not a copy: a
pre-rebrand build left on the same Mac comes up on defaults afterwards.
Recordings are not touched — they never carried the product name.

**What breaks first.** The bundle identifier changed, so macOS treats this as a
different app and Microphone / System Audio Recording / Calendar / Reminders
have to be granted again — run `meetfacts doctor` to see what is missing.
`/Applications/quill.app` is left behind inert; drag it to the Trash. A copy
installed before the rename keeps the old `SUFeedURL` baked into its
`Info.plist` and will never be offered a Meetfacts release, so update that one
by hand once.
