# Licence format

Draft · 22 September 2026 · covers holdfn and meetfacts.

A licence is a short JSON document and a signature over it. The app verifies
the signature with a public key compiled into the binary. **No network call is
involved at any point**, which is what lets the apps keep promising that
nothing leaves the Mac — including the thing that decides whether you paid.

## The document

```json
{
  "v": 1,
  "id": "PQ-7F3A-91C4-2E08",
  "name": "Justus-Constantin Weidhaus",
  "email": "someone@example.com",
  "products": ["holdfn", "meetfacts"],
  "edition": "pro",
  "issued": "2026-09-22",
  "updatesUntil": "2027-09-22",
  "majorVersion": 1
}
```

| Field | Why it exists |
|---|---|
| `v` | Format version. A future field that changes meaning needs a new number, not a guess. |
| `id` | Human-readable order reference, for support. Not a secret — it is printed in the app. |
| `name`, `email` | Shown in the app. A licence with the buyer's name on it is [social pressure not to share](https://en.wikipedia.org/wiki/Watermark), and costs nothing to implement. |
| `products` | `["holdfn"]`, `["meetfacts"]`, or both for the bundle. One licence file covers whatever was bought, and **each app ignores entries it does not recognise** — so installing only one app is never a reason to need the other. |
| `edition` | `pro` today. Room for a future tier without a format change. |
| `issued` | Purchase date. |
| `updatesUntil` | The last date whose releases this licence entitles. Twelve months from purchase; renewal moves it forward. |
| `majorVersion` | The major version bought. `2.0` will be a paid upgrade, and this is what says whether the holder has it. |

Dates are `YYYY-MM-DD`, interpreted at **23:59:59 UTC** on that day. No times,
no zones: a licence must not expire an hour early because the buyer flew
somewhere.

## The file

```
----- BEGIN PATRONUM LICENCE -----
eyJ2IjoxLCJpZCI6IlBRLTdGM0EtOTFDNC0yRTA4Iiwi...
.
3n8Kq2r5tYw9vB1cX4fG7hJ0kL6mN8pQ2sT5uV8wY1z...
----- END PATRONUM LICENCE -----
```

Base64url of the canonical JSON, a `.`, then base64url of the Ed25519
signature. The armoured wrapper exists so the whole thing survives being
pasted out of an email, and so a support request can quote it without a
screenshot.

The app also accepts a bare `payload.signature` string, because that is what
someone will paste when the header lines get mangled.

## Canonicalisation

The signature covers the **exact bytes** that were signed, carried in the file
— not a re-serialisation of the parsed object. Re-encoding JSON is how
signature checks quietly start failing: key order, spacing and unicode escapes
all differ between encoders, and the first time it bites is on a customer's
machine, not ours.

So: decode base64 → verify the signature over those bytes → *then* parse the
JSON. Never parse first.

## Keys

Ed25519, and a **different keypair from the Sparkle appcast key**. Same
primitive, same handling, separate blast radius: leaking the licence key must
not let anyone ship a signed update, and vice versa.

- Private half: offline, backed up, never on a build machine.
- Public half: `LicencePublicKey` in both apps.

Signing happens by hand at issuance. There is no licence server to compromise
because there is no licence server.

## What the app does with it

Verification answers exactly one question — *is this a genuine licence, and
what does it entitle?* Everything else is policy, kept separate and testable:

```
entitled(to: .summaries, on: today)     → free · trial · pro · lapsed
mayInstall(update: publishedOn)         → yes if ≤ updatesUntil, or security fix
```

`lapsed` still permits **everything the free tier permits**. A licence that
ran out is not a licence that was revoked: recording and transcripts keep
working forever, the paid features stop. Nothing recorded ever becomes
unreadable because of a date.

## Revocation, honestly

There is none. An offline licence cannot be recalled, and a refunded licence
keeps working.

That is a deliberate trade, not an oversight. Revocation requires the app to
ask a server whether it is still allowed to run, which is precisely the
behaviour the product promises not to have. The exposure is bounded by the
refund window and the price; the cost of the alternative is the product's core
claim.

If abuse ever becomes real, the lever is the **next major version** — a new
`majorVersion`, issued only to licences in good standing — not a phone-home
added to this one.

## Trial

The trial is not a licence and is not signed. It is a date written on first
launch to two places:

- `~/Library/Application Support/<app>/trial`
- a keychain item, which survives dragging the app to the Trash

Whichever is **earlier** wins, so reinstalling does not restart it. A
determined person can still clear both. That is accepted: every offline scheme
has this property, the alternative is a server, and the people who would
bother were never going to pay.

No email, no account, no sign-up. The trial starts because the app opened.

## Test vectors

Committed alongside the verifier, because a signature check that has only ever
been run against valid input has not been tested:

| Case | Must be |
|---|---|
| Known-good licence | valid, fields parsed |
| One byte flipped in the payload | rejected |
| One byte flipped in the signature | rejected |
| Signed with the wrong key | rejected |
| Truncated / empty / not base64 | rejected, no crash |
| `updatesUntil` in the past | valid licence, updates declined |
| Unknown product in `products` | ignored, other products still honoured |
| Unknown `v` | rejected with a message that says to update the app |
