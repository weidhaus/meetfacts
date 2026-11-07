# Licensing

30 September 2026 · covers meetfacts and holdfn · supersedes the offline
signed-licence format described here before (WEI-68).

A licence is a **Polar licence key**. The app activates it against Polar's
customer-portal API once per Mac, then re-checks it about once a week. There
is no signed block to paste and no public key in the binary any more.

This is a deliberate reversal of the previous design, which verified an
Ed25519-signed licence entirely offline. The owner's call, 30 September 2026:
the entitlement should be bound to a licence Polar actually issued and can
revoke.

**What did not change:** recordings, transcripts, audio and dictated text
never leave the Mac. The only thing that goes to a server is the licence key,
the organisation id, this Mac's activation id, the app name and version, and
the Mac's visible name. The licence pane shows that list before the first
call.

## The calls

All three endpoints are unauthenticated and documented by Polar as safe for a
public desktop client. **No API secret ships in the app.** If a change here
seems to need one, stop.

### Activate — once per Mac

```
POST https://api.polar.sh/v1/customer-portal/license-keys/activate
{ "key": "…", "organization_id": "…", "label": "<the Mac's name>",
  "meta": { "app": "meetfacts", "version": "1.2.0" } }
```

| Answer | What the app does |
|---|---|
| `200` | Stores `id` as the activation id, then validates immediately to fill in the rest. |
| `403` **with a Polar JSON error body** | Refused. Could be revoked, disabled, expired, unsupported, **or the activation limit**; Polar does not say which, so the message covers the likely case (limit reached) without asserting it. |
| `404` **with a Polar JSON error body** | "Polar does not recognise that key." |
| `403`/`404` with anything else | An outage — see [Who sent that refusal?](#who-sent-that-refusal) |
| anything else / no answer | Treated as an outage. Nothing is stored and nothing changes. |

### Validate — about once a week

```
POST https://api.polar.sh/v1/customer-portal/license-keys/validate
{ "key": "…", "organization_id": "…", "activation_id": "…" }
```

| Answer | What the app does |
|---|---|
| `200` + `status: granted` | Pro, if `benefit_id` is one this build accepts. Refreshes the customer and the licence's `created_at`, and resets the last-good date and the clock anchor to **this Mac's** clock. |
| `404` **with a Polar JSON error body** | Revoked. One code covers revocation, refund, disablement *and* a stale activation, so the message names both. Pro comes off once the refusal is confirmed. Sticky: a later outage does not undo it. |
| `403` **with a Polar JSON error body** | This Mac's activation is not accepted. Same confirmation window. |
| `403`/`404` with anything else | An outage — see [Who sent that refusal?](#who-sent-that-refusal) |
| `400` | Unreachable in principle — we never send `increment_usage`. Reported as our bug and treated as an outage. |
| `5xx`, timeout, DNS failure, unparseable body | An outage. **The entitlement does not change.** |

### Deactivate — Remove Licence

```
POST https://api.polar.sh/v1/customer-portal/license-keys/deactivate
{ "key": "…", "organization_id": "…", "activation_id": "…" }
```

| Answer | What the app does |
|---|---|
| `204` | The activation is freed: the key can go on another Mac. |
| `404` **with a Polar JSON error body** | Nothing left to free — treated as freed. |
| anything else / no answer | The record is removed anyway; the pane says the activation may still count against the key's limit until it is removed in the customer portal. |

Activation also deactivates at once when Polar activates a key whose benefit
this build does not take — a HoldFn key, typically — so trying the wrong key
costs no activation. A key starting `HOLDFN-` is refused before any request.

## Where each old field went

| Old signed field | Now |
|---|---|
| `products` | `benefit_id`, checked against the constants in `PolarConfig`: this app's benefit and the bundle's. |
| `edition: "pro"` | Implied by any granted key with an accepted benefit. |
| `updatesUntil` | Gone (round 6, owner decision): updates never stop, and nothing shows, stores or acts on a cut-off. `created_at` is still stored, only so older builds can open the record. |
| `majorVersion` | The accepted benefit set is per major version. v2 gets new Polar products with new benefits, and the v2 build ships only those. |
| `name`, `email` | `customer.name` / `customer.email` from the validate response. |
| `id` | Gone. The order reference lives in the customer portal. |

**Polar's `expires_at` is never used as the licence end.** The published terms
are "yours to keep", so the benefit must be configured with no expiry. A
non-null value is a misconfigured product on our side: the app surfaces it as
a diagnostic and leaves the entitlement alone. No Polar setting gets to
silently end a perpetual licence somebody paid for.

**Polar's `last_validated_at` is not read at all.** It is an unauthenticated
timestamp and the grace window is a deadline, so believing it let one response
dated far in the future pin the window open forever — offline, surviving any
later revocation. The window is measured against this Mac's own clock instead.

## The rules the gate obeys

1. **Fail soft.** Only a `404` or `403` *that came from Polar* removes Pro,
   and only after it has been seen for `PolarConfig.refusalConfirmationHours`
   (48h). An outage at Polar must never take Pro from somebody who paid.
2. **Offline grace: 30 days** from the last successful validation
   (`PolarConfig.graceDays`, one constant — changing it is a one-line edit,
   pending the owner's answer on WEI-2). Past it, the app degrades to free
   and says so, naming the date of the last successful check. Never silently —
   see **Degrading loudly** below.
   With `PolarConfig.graceWarningDays` (7) or fewer left, the menu bar carries
   `LicenceMessage.offline` so the cliff is visible before it arrives.
3. **Re-check at most once every 7 days** (`PolarConfig.revalidateEveryDays`),
   on launch, on a detached task. Never per feature use. The exception is a
   licence that is out of grace, which is re-checked at the next opportunity so
   that reconnecting fixes it. An outstanding refusal is also re-checked every
   launch, which is what makes the confirmation window cost nothing. A licence
   that only Polar changing its mind can bring back — a confirmed refusal, a
   benefit this build does not take — is re-checked at most daily; Activate
   Again and Check Now ask at once. The keychain is written only when a check
   ran, or when the clock anchor has moved more than a day.
4. **Never block the UI.** 10-second timeout, background task, the pane
   renders the cached entitlement immediately.
5. **No update year.** There is no `lapsed` state and no `mayInstall`: a
   licence of any age is Pro and gets every update.

## Clocks

Both the trial and the grace window are counted by `Elapsed.days`, which
measures **real elapsed time**, not local calendar days. `Calendar
.dateComponents([.day],…)` counts day boundaries in the device's timezone, so
a span across a DST change is off by one. Neither thing being counted starts
at midnight, so calendar days were never the intent. One function, used for
both, so they cannot disagree (WEI-46).

The record carries a **clock anchor**: the latest instant this Mac has ever
observed. Grace is measured against `max(now, anchor)`, so winding the clock
back does not hand out more grace.

While offline the anchor only moves forward. A **successful validation resets
it**, along with the last-good date, to this Mac's clock at that moment. That
reset is load-bearing: without it the anchor only ever rose, so a forward jump
left the gap between the anchor and the last validation stuck at the size of
the jump *forever*, and no number of successful validations brought Pro back. A
dead RTC battery or a restored VM snapshot dropped a paying customer to free
until real time caught up (WEI-71, finding 1).

*Known limit:* a large **forward** clock jump on a Mac that is then
permanently offline still ends the grace window early. One successful
validation repairs it. Accepted rather than solved — the alternative is a
trusted local clock, which does not exist. The trial is still measured against
raw `now`, so winding the clock back does extend the *trial* even though it
cannot extend licence grace; inconsistent, but trial abuse costs a sale that
was probably never coming.

## Who sent that refusal?

A status code is not authenticated and not necessarily Polar's. `api.polar.sh`
sits behind Cloudflare, which answers `403` with an **HTML** page for WAF
rules, rate limiting, IP reputation and error 1020 — routinely, to real people
on a VPN, on Tor, behind shared corporate NAT or on a grubby ISP range. A
TLS-inspecting corporate proxy answers `403` or `404` for "domain not on the
allowlist". None of those is Polar saying anything about a licence.

So `PolarClient.isPolarRefusal` only honours a `403`/`404` when the answer
looks like Polar: a JSON content type **and** a body carrying an `error` or
`detail` object. Anything else becomes `.unreachable`, which fails soft and
spends grace instead of removing Pro (WEI-71, finding 2).

On top of that, a refusal that *does* look like Polar's has to persist for
`PolarConfig.refusalConfirmationHours` before Pro actually goes off, re-checked
on every launch. The costs are lopsided: believing one bad answer takes Pro
from somebody who paid, while waiting two days to believe it costs a refunded
customer two more days of an app they have stopped paying for. During the window
the pane says the last check was not accepted and that Pro is still on, so
nothing happens silently. `LicenceMessage.refusalUnconfirmed` says "a day or
two" rather than "tomorrow" for that reason — the whole job of that sentence is
to stop somebody filing a ticket, so it must not set a deadline the gate does
not honour.

## Degrading loudly

Pro is held per run (`RunPro`): latched at launch, and whenever a licence
turns it on mid-run — a key activated, a re-check that finds the licence good
again — with no restart. It is never turned off mid-run: a trial that ends or a
licence refunded during a meeting leaves Pro on until Meetfacts next starts.
`LicenceStore.allowsPro` is the latch or the licence; processes that are not
the menu-bar app (the CLI, `selftest`) never latch.

So Pro goes off at a launch, and that launch says so:
`LicenceStore.noteProEndedIfNeeded` posts one notification on the first launch
without Pro after a launch with it — the trial over, or the licence no longer
granting it — and remembers it posted (`ProEnded`, one `ran_with_pro` bit in
the defaults, also set when Pro comes on mid-run). It waits for the launch's
re-check first, so a Mac back online is not told Pro is off a second before
the check turns it on, and for macOS's answer on notifications, since a banner
posted before it is dropped. A first launch after an update has nothing
remembered and says nothing; Remove Licence remembers no Pro, so a licence
removed on purpose is not announced. `refreshIfDue` posts nothing.

The menu says it too, for as long as it is true: `LicenceStore.menuRow`
returns "Meetfacts Pro is off" with the reason (`LicenceMessage.whyOff`) once
a licence stops granting Pro, "Pro stays on until Meetfacts restarts" while
the run still has it, and the trial's last days and end.

This is the failure mode most likely to be read as "the app broke", and the one
that produces a refund request instead of a support email. Before WEI-77 the
explanation existed only in Settings → Licence, which nobody has a reason to
open.

## The local cache

One keychain item (`com.meetfacts.Meetfacts.licence`, account `record`), holding
`{"body": "<the record as JSON>", "check": "<HMAC-SHA256 of those exact
bytes>"}`.

**The checksum is over the bytes that were stored, not over the record
re-encoded by the build doing the reading.** That distinction is the whole
point of the shape. Until WEI-90 `open` decoded the record and re-encoded it to
recompute the MAC, which made the seal a seal over *the model as this build
encodes it* — so adding, removing or renaming a field broke every record
already written. `open` returns nil, the record reads as absent, Pro goes off,
the pane says not activated, and re-activating spends another activation
against the key's limit. Sealing the stored bytes instead means **the checksum
no longer breaks on any field change at all**.

It does not make the whole class impossible, and it is worth being exact about
what is left, because the imprecise version of that sentence is what causes the
recurrence. The tripwire moved from the MAC verify to the decode that follows
it. One valid, untampered record, opened by four shapes of this build:

| Change to `LicenceRecord` | Result |
| --- | --- |
| a field removed | opens |
| an **optional** field added | opens |
| a **required** field added | `nil` — breaks |
| a field renamed on the wire | `nil` — breaks |

`KeyedDecodingContainer.decode` throws `.keyNotFound` for an absent required
key, `try?` swallows it, `open` returns nil — and the customer outcome is
byte-for-byte the one above. So two rules hold, and they are written on
`LicenceRecord` itself where somebody adding a field will read them:

1. Every new field is `Optional`, or carries a default through a custom
   `init(from:)`.
2. Renames go through `CodingKeys` keeping the old wire name. Never rename the
   wire key.

The selftest pins all three directions — a removed field opens, an unknown key
opens, an absent required key returns nil — so the boundary is visible rather
than a surprise.

The envelope *shape* is a different matter: `Sealed` carries no version field,
so `open` cannot tell an old envelope from a corrupt one. That is free today
because no record exists anywhere. If a third shape is ever needed after records
are in the wild, a version discriminator has to land **before** it, not with it.

That is **tamper-evident, not tamper-proof**, on purpose. It catches a
truncated write and a hand edit. It would not survive somebody who found the
salt in the binary. Nothing stored on a machine its owner controls is a
defence; the defence is that Polar gets asked again every week. Do not spend
more here.

`write` **updates in place** and only adds when there is nothing to update. It
used to delete and then add, so a failed add — locked keychain, declined
prompt, `errSecInteractionNotAllowed` — destroyed the licence it was replacing
and left the user on the free tier with nothing on screen explaining why. Never
delete a record you have not replaced. `activate` checks the write result
rather than discarding it, because reporting success while storing nothing also
spent one of the key's activations at Polar.

`kSecAttrAccessible` is set for intent only. macOS honours it for
data-protection keychain items, and without `kSecUseDataProtectionKeychain`
(which needs the keychain-access-group entitlement, and hides existing items)
the item lands in the legacy keychain and the attribute is inert. Not worth the
entitlement work for a licence key — so nothing here promises anything about
lock state.

Two fields are worth calling out. `label` is the device label this Mac
**actually sent**, stored rather than recomputed: the activation field is
editable, so somebody who typed "Work laptop" has to be shown "Work laptop" and
not this Mac's real name, which is usually their own. It is an `Optional`
because a record written before the field existed has no value to put there,
and the pane falls back to this Mac's name for those. That optionality is
**still load-bearing** — for the decode now rather than the seal. Make it a
non-optional `String` and every record written before the field existed stops
opening, which is the same customer outcome as a failed seal. Rule 1 above, and
`label` is the reason it is written down.

There is no `lastError`. It held a `URLError.localizedDescription` "for the
diagnostics list", which never read it, so a transport string sat in the
keychain indefinitely one edit away from being put on screen. Removed in WEI-77
— which, under the re-encoding seal WEI-77 shipped with, would have broken
every record that had it set, i.e. every Mac whose last check could not reach
Polar. Nothing shipped, because `PolarConfig.isConfigured` is false and no
record exists anywhere yet; WEI-90 removed the mechanism rather than the one
instance of it.

Storage goes through the `LicenceVault` protocol. The app uses
`KeychainVault`; the selftest uses an in-memory one, because `SecItemAdd`
blocks forever wherever there is no login keychain and a hang is worse than a
missing check.

## Trial

Unchanged, and it must stay that way: **no network, no key, no account**. A
date written on first launch to two places:

- `~/Library/Application Support/<app>/trial`
- a keychain item, which survives dragging the app to the Trash

Whichever is **earlier** wins, so reinstalling does not restart it. A
determined person can clear both. Accepted: the people who would bother were
never going to pay.

## Configuration

Everything that has to change when the Polar products exist is in one file,
`Sources/<app>/PolarConfig.swift`:

- `organizationID`
- `meetfactsBenefitID`, `holdfnBenefitID`, `bundleBenefitID`
- `acceptedBenefitIDs` — this app's own plus the bundle's

They currently hold `REPLACE-ME-…` placeholders. `PolarConfig.isConfigured`
spots them, and activation refuses locally with "this build has no Polar
product ids in it yet" rather than sending a request that can only fail.

**A build must not ship with placeholders in it.** It would refuse every real
key. That is the safe direction to fail, but it is still a broken build.

## Running the checks

```
swift build
.build/debug/meetfacts selftest --only licence
```

The `licence` section covers the whole matrix against a stubbed transport:
granted, `404`, `403`, `500`, timeout, DNS failure, malformed body, the grace
boundary at 29 and 31 days, an unaccepted benefit, the bundle benefit, a clock
wound back 60 days, a non-null `expires_at`, and the exact field set of both
request bodies.

Since WEI-71 it also covers: a Cloudflare HTML `403`/`404` and a `403` with no
content type (all outages, none recorded as a refusal); the 48-hour refusal
confirmation window and a good answer clearing it; a clock three years ahead
repaired by one successful validation; a `last_validated_at` a century out
changing nothing; a keychain write that fails not being reported as an
activation; and a background refresh not overwriting a licence activated while
it was on the network.

Since WEI-90 it also covers the envelope's compatibility boundary, in all three
directions: a record carrying a field this build no longer knows about (an extra
`lastError` key) still opens, and still fails the checksum once edited by hand —
that is the check that would have caught the re-encoding seal; a record missing a
field this build *requires* reads as absent, which pins the limit of the fix; and
bytes that do not survive the round trip through a `String` — a leading BOM, say
— are refused by `seal(body:)` rather than sealed into an envelope whose MAC is
over bytes nobody stored.

Each of those was checked against the unfixed code first — mutate the fix back
and the named check goes red. The one exception is the keychain
delete-before-add: its happy path is identical either way, so it is covered
structurally rather than by a red test.

### The keychain is opt-in, and then probed

There are **two** gates in front of the keychain checks, and they answer
different questions. The flag asks "did a person ask for this"; the probe asks
"can this session actually do it". Either one alone leaves a hole.

**First, the flag.** Every check that reads or writes a real keychain item — the `keychainVault`
section, and the `Trial` storage, `OMLXKey` and `LicenceStore.entitlement`
blocks inside `trial` — runs only with `--keychain`:

```
swift build
.build/debug/meetfacts selftest --keychain --only keychainVault
.build/debug/meetfacts selftest --keychain --only trial
```

`--only` on its own does **not** imply it: naming a section says nothing about
the machine it is running on. Without the flag each block prints a
skipped-with-reason line and the run carries on.

Off by default because where there is no login keychain — a headless runner, a
non-GUI shell, an unsigned `.build` binary — `SecItemAdd` does not fail, it
blocks forever and macOS puts up a **"Keychain Not Found"** modal offering to
reset the keychain to defaults. `selftest` is run unattended by `make test`, so
it must not be able to do that. Run `--keychain` by hand, on a Mac with a real
login keychain, in a session someone is looking at.

**Second, the probe.** `--only keychainVault` covers the real keychain round trip. It needs a Mac
with a login keychain and hangs without one, which is why it is a section of its
own. It now **probes first** (`/usr/bin/security default-keychain`) and prints a
"skipped" line where there is none, the way `trial` already skips itself in a
release build. It used to run unconditionally and report four failures on every
headless `make test`, and a suite that is always red is a suite people stop
reading. The probe goes through the CLI because every framework call that would
answer the same question is either deprecated (`SecKeychainCopyDefault`) or the
very thing that hangs (`SecItemAdd`).

Without the probe the section does not fail — **it hangs**. `SecItemAdd` tries
to raise the login-auth UI and blocks in `AuthorizationCopyRights` waiting for a
GUI that is not there, taking every later section with it; a release binary on
another branch was found wedged there for minutes at 0.2s of CPU. The WEI-77
note that called this "four failures on every headless `make test`" understated
it.

`--only trial` carries the **same probe**, since WEI-90. The trial clock writes
a keychain item too, so it had the identical hang. It is guarded on the probe
rather than on the build configuration — the question is "can this session
write a keychain item without a prompt", not "is this a release build". The
release-build early return is still there for its own separate reason (the
storage overrides that point the section at disposable files are DEBUG-only),
which is exactly why `make test`, running `swift run -c release`, never saw
this. It bit `swift build && swift run meetfacts selftest`, which is what a
person or an agent types by hand.

## What breaks first

- **Placeholder ids in a shipped build** — every activation is refused with
  "this build has no Polar product ids in it yet".
- **A benefit reconfigured in Polar** — a new `benefit_id` is not in
  `acceptedBenefitIDs`, so existing customers validate successfully and are
  told their licence is "not for this app or this major version". Changing a
  product's benefit in Polar is a breaking change for shipped builds.
- **`expires_at` set on the benefit** — surfaced as a diagnostic and otherwise
  ignored, but it means the product is misconfigured and needs fixing in
  Polar.
- **A long Polar outage** — nobody notices for 30 days, then everybody
  degrades to free at once.
- **Polar changing its error-body shape** — `isPolarRefusal` stops recognising
  a genuine refusal, so revocations become outages and a revoked licence keeps
  working for the length of the grace window. Fails in the generous direction,
  but it is a real way for the gate to stop gating.
- **A middlebox that answers `403` with a Polar-shaped JSON error** — would be
  believed. Two launches 48 hours apart are needed, so it has to be persistent.
