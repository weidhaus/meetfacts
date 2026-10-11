# Meetfacts legal-content handoff — 10 October 2026

Five German Markdown drafts are supplied: Impressum, Datenschutzerklärung, Nutzungsbedingungen, Transparenz and Barrierefreiheit. This is a content deliverable, not a deployment or release approval. All pages visibly say draft. Existing relative links expect `/impressum/`, `/datenschutz/`, `/nutzungsbedingungen/`, `/transparenz/` and `/barrierefreiheit/`.

## Settled facts reused

- The owner answered the business-address question on [WEI-72](/WEI/issues/WEI-72), interaction `7114229f-cf9d-4be4-a07f-576f400b5a87`, on 9 October: **Schloßleite 10, 96191 Viereth-Trunstadt**. Legal name and contact **info@weidhaus.com** came from its earlier human answer. No further address question is needed.
- [WEI-146 decision record](/WEI/issues/WEI-146#document-decision-record): no VAT ID, so no VAT section; consumer Gmail gap disclosed without publishing the private mailbox address; 14-day contractual refund promise, no statutory withdrawal boilerplate; Polar MoR and DPA accepted. The accepted mailbox and lawyer-review risks remain accepted, not remedied.
- [WEI-72 transfer assessment](/WEI/issues/WEI-72#document-transfer-impact-assessment): Polar licence-management flow uses SCC Module 2; content is not in scope. Low residual risk applies to that limited transfer, never to remote oMLX meeting content.
- [WEI-72 annex review](/WEI/issues/WEI-72#document-polar-scc-annex-review): blank SCC party annex, wrong supervisory authority and mismatched data categories remain known paperwork defects. Retention is the Agreement plus three years **with exceptions**, not an absolute ceiling. Deactivation is a soft delete; erasure must be requested.

## Corrections to the original brief

The historical checkout was `a918a23b1f43f720bb2220889ec25eba31d27dd9`. The dated operator-provided GitHub bundle instead contains **weidhaus/meetfacts@d730db78d15c0fb58606c5fac7f2f0e872e6c1ad**, captured 10 October 07:40 UTC. An isolated scratch clone of that bundle was inspected; the manifest was reused as provenance, not as proof that this run can fetch the commit from origin.

At that newer snapshot:

- `Sources/meetfacts/Summary/OMLXEngine.swift:130–158` and `Summary/SummaryPrompt.swift:5–17`: oMLX summarizes transcript text and can receive meeting title and attendee names in JSON at `/v1/chat/completions`; it does **not** send WAV audio for transcription. Non-loopback addresses without a scheme still become HTTP; a configured API key is also sent to that host. **Class: Cryptographic Failures / insecure transport defaults. Severity high for confidential meetings; exploitability conditional on selecting a remote HTTP host and a network attacker.** Secure Defaults remediation is an HTTPS default outside loopback, explicit insecure opt-in/warning, and regression coverage. No live exploit was attempted.
- `Meeting/MeetingContext.swift` and `Meeting/RemindersExport.swift`: permission-gated local EventKit access; meeting metadata persists, reminder list titles are read, tasks are written and exported reminders can be completed. OS-account synchronization and oMLX prompts cross separate trust boundaries. **Class: incomplete data-flow disclosure (STRIDE Information Disclosure).** Drafts disclose both, rather than promising “no network” globally.
- `Polar.swift:130–175`, `PolarConfig.swift:17–24`: online activation/validation is implemented but identifiers remain placeholders; activation refuses locally. The brief's “not in checkout yet” is stale. Activation sends key/org/label/app/version; validation sends key/org/activation ID. `LicenceStore.swift:269–270` calls vault clear; `KeychainVault.clear` calls `SecItemDelete`, but does not check its result. Deletion is described as a request to local Keychain deletion, not a verified end-to-end erasure guarantee.
- `Package.swift:6`: the newer snapshot requires **macOS 26**, rather than the older README's macOS 15.

## Source limitations and remaining release checks

A fresh `git fetch origin` failed: no managed GitHub identity and HTTPS authentication unavailable. Verdict on remote reviewability: **cannot review: commit not fetchable from origin in this run**. No fetched remote reachability, pushed content branch or `ls-remote` verification is claimed. A GitHub connection card is pending on [WEI-332](/WEI/issues/WEI-332); after access is restored Iris must verify the actual current remote, reconcile these drafts and push the content to the confirmed publishing repository before closure under AGENTS.md.

The five published HoldFn pages were retrieved directly with curl on 10 October. They are **not a clean corrected precedent**: Impressum still has the old address/VAT placeholder, privacy still has a mailbox placeholder and terms lack the recorded refund promise. [WEI-145](/WEI/issues/WEI-145)'s correction comments and the authenticated owner records were used instead of blindly copying published HTML. No unrelated HoldFn task was modified.

meetfacts.com could not be resolved from this environment. The actual website's hosting, AVV/transfer guarantees, log retention, scripts/cookies and mail routing need confirmation by Mara. The website paragraph labels its Cloudflare assumption explicitly; it must be replaced with verified configuration before publication. The Google mailbox gap is the settled decision, not an invented new transfer basis.

[GitHub's privacy notice](https://docs.github.com/en/site-policy/privacy-policies/github-general-privacy-statement) states SCCs and DPF; check their applicability to the update service. [Hugging Face's public notice](https://huggingface.co/privacy) says US processing but does not establish a specific adequate transfer mechanism for our model-download path. This must be resolved by Iris before release; absence of a developer AVV does not itself exempt an app-initiated transfer from GDPR. Do not borrow Polar's SCCs for either recipient.

Bookkeeping retention in the published precedent is stale: [§147 AO](https://www.gesetze-im-internet.de/ao_1977/__147.html) and [§257 HGB](https://www.gesetze-im-internet.de/hgb/__257.html) now distinguish eight-year vouchers, six-year business letters and ten-year books. Drafts state the categories and exceptions, not a uniform ten-year rule.

Accessibility is an honest untested declaration; no WCAG conformance or statutory exemption is certified. Consumer terms inherit the accepted lack of lawyer review. No new pricing or product promises were made; the draft deliberately avoids an unlimited-Mac claim and a renewal-price promise.

## Validation and next owners

Targeted source reads, owner-answer checks, draft cross-link and sensitive-string checks, and primary legal-source checks were completed. No executable code changed, so no Swift regression suite was run and no security-fix test is claimed. Future code remediation must include a regression test that fails against the previous HTTP behavior. Mara should render the Markdown with the site's existing pipeline, verify links and obtain Iris's final content reconciliation before publication. The public draft markers and conditional configuration paragraphs must remain until their checks are resolved.

Nothing was deployed, no credentials were exposed, and shared checkouts were not mutated. A ZIP plus a combined Markdown copy and five issue documents are the durable handoff. They do not substitute for the required verified remote ref.


## Scheduled follow-ups and continuation

- [WEI-333](/WEI/issues/WEI-333), Mara: verify actual site facts, integrate and prepare publishing; blocked by this content task.
- [WEI-334](/WEI/issues/WEI-334), Ravi: reverify and remediate remote oMLX HTTP defaults with regression tests. This changes no code in the legal-content task.
- [WEI-332](/WEI/issues/WEI-332) has pending human-only GitHub connection interaction `49633900-479a-4137-b126-d954c671b961`, continuation `wake_assignee`. The owner must enable scoped GitHub access. Iris then verifies current origin and the publishing remote, reconciles the legal notice and places its content on a verified remote ref. Until then no release sign-off and no `done` claim under repository AGENTS.md.


## 11 October 2026 — current reconciliation (supersedes access/HTTP blockers above)

Managed native git/gh access is restored as `weidhaus`. A fresh isolated clone and `git fetch origin` succeeded. `git branch -r --contains f98fea0dafa162fae9866fdadb1fc17a0e23212e` prints `origin/main` (and origin/HEAD); `git ls-remote` confirms that exact current main SHA. Current open PRs were checked before editing: none supplies these legal pages.

Datenschutz and Transparenz now describe loopback defaults, remote HTTPS defaults and address-specific explicit HTTP opt-in. The refusal statement is scoped to remote HTTP without permission, so it cannot imply that HTTPS needs an HTTP grant. Both `fetch` and `chat` guard `mayTransmit()` before authorization/body assembly; live configuration is read per request. HTTPS protects transit only: the chosen server sees transcript/title/attendees and remains the user's responsibility for access, retention and lawful transfers. Secure Defaults / Fail Securely / Complete Mediation support this wording. [WEI-334](/WEI/issues/WEI-334)'s former insecure-default observation is historical; deliberate remote HTTP still carries conditional high confidentiality risk.

The source remains implemented-but-unconfigured for Polar; current main still has placeholder identifiers. EventKit/account synchronization, website assumptions and recipient transfer checks remain as stated above. No executable code changed and no new security regression test is needed for this content-only update; existing code acceptance belongs to [WEI-362](/WEI/issues/WEI-362) and [WEI-364](/WEI/issues/WEI-364). Targeted Markdown checks cover five-page completeness, relative legal links, draft markers, stale HTTP wording and absence of credential material.

The content source handoff is `docs/legal/` on a dedicated branch in weidhaus/meetfacts. This is an app repository content handoff, not a claim to have identified or changed the website publishing repository. Mara's existing [WEI-333](/WEI/issues/WEI-333) owns that identification, renderer integration and hosting/transfer verification; no new courier or deploy is authorized. Draft markers remain. Earlier ZIP/combined copies are historical; the updated issue documents and remote branch govern.
