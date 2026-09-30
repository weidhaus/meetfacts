# Licensing

30 September 2026 · covers holdfn and meetfacts · supersedes the offline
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

## The two calls

Both endpoints are unauthenticated and documented by Polar as safe for a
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
| `403` | Refused. Could be revoked, disabled, expired, unsupported, **or the activation limit**; Polar does not say which, so the message covers the likely case (limit reached) without asserting it. |
| `404` | "Polar does not recognise that key." |
| anything else / no answer | Treated as an outage. Nothing is stored and nothing changes. |

### Validate — about once a week

```
POST https://api.polar.sh/v1/customer-portal/license-keys/validate
{ "key": "…", "organization_id": "…", "activation_id": "…" }
```

| Answer | What the app does |
|---|---|
| `200` + `status: granted` | Pro, if `benefit_id` is one this build accepts. Refreshes the customer, the licence's `created_at` and the last-good date from Polar's clock. |
| `404` | Revoked. One code covers revocation, refund, disablement *and* a stale activation, so the message names both. Pro comes off. Sticky: a later outage does not undo it. |
| `403` | This Mac's activation is not accepted. Pro comes off. |
| `400` | Unreachable in principle — we never send `increment_usage`. Reported as our bug and treated as an outage. |
| `5xx`, timeout, DNS failure, unparseable body | An outage. **The entitlement does not change.** |

## Where each old field went

| Old signed field | Now |
|---|---|
| `products` | `benefit_id`, checked against the constants in `PolarConfig`: this app's benefit and the bundle's. |
| `edition: "pro"` | Implied by any granted key with an accepted benefit. |
| `updatesUntil` | The licence key's `created_at` + 365 days, computed on this Mac. |
| `majorVersion` | The accepted benefit set is per major version. v2 gets new Polar products with new benefits, and the v2 build ships only those. |
| `name`, `email` | `customer.name` / `customer.email` from the validate response. |
| `id` | Gone. The order reference lives in the customer portal. |

**Polar's `expires_at` is never used as the licence end.** The published terms
are "yours to keep", so the benefit must be configured with no expiry. A
non-null value is a misconfigured product on our side: the app surfaces it as
a diagnostic and leaves the entitlement alone. No Polar setting gets to
silently end a perpetual licence somebody paid for.

## The rules the gate obeys

1. **Fail soft.** Only an explicit `404` or `403` removes Pro. An outage at
   Polar must never take Pro from somebody who paid.
2. **Offline grace: 30 days** from the last successful validation
   (`PolarConfig.graceDays`, one constant — changing it is a one-line edit,
   pending the owner's answer on WEI-2). Past it, the app degrades to free
   and says so, naming the date of the last successful check. Never silently.
3. **Re-check at most once every 7 days** (`PolarConfig.revalidateEveryDays`),
   on launch, on a detached task. Never per feature use. The exception is a
   licence that is already not granting Pro — revoked, or out of grace — which
   is re-checked at the next opportunity so that reconnecting fixes it.
4. **Never block the UI.** 10-second timeout, background task, the pane
   renders the cached entitlement immediately.
5. **`lapsed` still permits everything.** A licence past its update year keeps
   every Pro feature; only new releases stop, and security fixes always
   install.

## Clocks

Both the trial and the grace window are counted by `Elapsed.days`, which
measures **real elapsed time**, not local calendar days. `Calendar
.dateComponents([.day],…)` counts day boundaries in the device's timezone, so
a span across a DST change is off by one. Neither thing being counted starts
at midnight, so calendar days were never the intent. One function, used for
both, so they cannot disagree (WEI-46).

The record carries a **clock anchor**: the latest instant this Mac has ever
observed, never decreasing. Grace is measured against `max(now, anchor)`, so
winding the clock back does not hand out more grace. A successful validation
resets the anchor to Polar's clock, which is how a Mac whose own clock was
badly wrong recovers.

*Known limit:* a large **forward** clock jump on a Mac that is then
permanently offline can end the grace window early. One successful validation
repairs it. Accepted rather than solved — the alternative is a trusted local
clock, which does not exist.

## The local cache

One keychain item (`com.meetfacts.Meetfacts.licence`, account `record`), holding the
record as JSON with an HMAC-SHA256 checksum over it.

That is **tamper-evident, not tamper-proof**, on purpose. It catches a
truncated write and a hand edit. It would not survive somebody who found the
salt in the binary. Nothing stored on a machine its owner controls is a
defence; the defence is that Polar gets asked again every week. Do not spend
more here.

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
- `holdfnBenefitID`, `meetfactsBenefitID`, `bundleBenefitID`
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

`--only keychainVault` covers the real keychain round trip. It needs a Mac
with a login keychain and hangs without one, which is why it is a section of
its own.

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
