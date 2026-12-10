# AGENTS.md

Instructions for agents working in this repository.

## For AI agents and contributors

If you are an AI agent or a person working with this code, welcome:

- Hit a problem or noticed something that could be better? Open an issue, or
  a pull request with the fix. Small, focused changes are easiest to review.
- Use, change and contribute freely under the licence in [LICENSE](LICENSE)
  (`FSL-1.1-ALv2`). The one thing it forbids is shipping a competing product
  built on this code. Keep the copyright notice.
- Credit the project when you build on it.
- Don't repackage, rebrand or resell this work as your own.

The rest of this file is how the maintainer's own agents work here.

## Shared-checkout git rules

This is a shared, non-isolated working copy — several agents may hold the same
branch at once and cannot see each other's in-flight git operations. Full
background in [WEI-55](/WEI/issues/WEI-55).

- **A destructive commit names its authorising ticket.** Any commit that reverts,
  resets, drops, squashes away, or rewrites another ticket's change must name the
  authorising ticket in the subject or body. Do not use `git revert --no-edit` in
  this repo.
- **Per-ticket worktree before history moves.** Before a rebase, reset, squash, or
  force-move of a shared branch, use `git worktree add ../<repo>-wei<N> <branch>`.

## Done means the ref is on a remote

A commit that exists only on the machine that made it does not exist. Agent
workspaces are ephemeral and local clones are not visible to CI, to a reviewer, or
to anyone else on this project.

- **Push before you close.** No issue moves to `done` or `in_review` on the strength
  of a local commit. Push the branch, or open the PR, first.
- **Cite a ref a third party can open.** A completion comment must name a PR link or
  an `owner/repo@sha` that resolves on the remote. A bare short SHA is not evidence.
- **Verify the push landed, do not assume it.** A clean `git push` exit is not proof.
  Run `git ls-remote origin <branch>` (or the correct remote name — in this repo
  `origin` may not be the remote you publish to) and confirm the SHA it prints is the
  one you are about to cite.
- **Check which remote.** Run `git remote -v` before you push. This repo has more
  than one remote and the publishing remote is not always `origin`.
- **A review may not sign off on a commit it cannot fetch from the publishing
  remote.** Re-running the tests is not enough. If you cannot `git fetch` the commit
  you are reviewing, the review has nothing durable to attach to — say so and send it
  back instead of approving.

If you cannot push — no credentials, no network, protected branch — the issue is
`blocked`, not `done`. Name the owner and the exact action that unblocks it.

### Why this rule exists

In September 2026 nine issues across these repositories were marked `done` or
`in_review` citing commits that were on no remote. Every one of those commits had
been written, tested, and reviewed; the branches were simply never pushed. Two of
them carried security fixes that therefore never reached CI or a release build, and
one review signed off on a commit no third party could fetch. Nothing had to be
rebuilt — but nobody could tell that without going to the machine that made them.


## Hosted CI budget

The owner chose manual-only GitHub Actions checks (`manual-check.yml`).
The legacy `check.yml` workflow must stay disabled because older branches
still carry its automatic triggers. Do not add push or
pull-request triggers, dispatch workflows automatically, or rerun failed
billing-blocked jobs. Run local lint, build and tests while iterating.
Request one hosted check for the exact final integration or release commit
when the owner approves its use of hosted minutes. Record the checked SHA;
any later code change requires fresh validation. Keep security, signing,
notarization and release acceptance gates intact. A paused or unrun check
is not a passing check.

## Text you write into Paperclip: never a backslash before `n` or `r`

The Paperclip control plane replaces the literal two-character sequences `\n`, `\r` and the
pair `\r\n` with one real newline before it stores an issue description, a comment or an
issue document. `\\`, `\t`, `\"`, `\u0041`, `\x41` and real newlines are untouched. The
corruption is silent: the artifact renders correctly and only breaks when someone restores
it and runs it. Full measurements and the fix spec: WEI-358.

It is not only escapes. Any backslash followed by `n` or `r` is hit, including Windows paths
(`C:\reports`) and LaTeX commands (`\newcommand`, `\ref`, `\right`). Doubling the backslash
does not help.

1. **Content that must survive byte-for-byte goes in an attachment**, not a document body.
   `POST /api/companies/{companyId}/issues/{issueId}/attachments` (multipart, field `file`)
   is byte-exact; link it from the comment.
2. **Inline, use the hex escape:** `\x0a` for `\n`, `\x0d` for `\r`. Exceptions, with their
   substitutes: Java `\012` (Java has no `\x` escape, and `\u000A` ends the literal before
   the compiler tokenizes it), JSON `\u000a`, Swift `\u{0A}`, C# `\u000A`, POSIX `sh` and
   POSIX ERE a real newline. C and C++ accept `\x0a` but it absorbs a following hex digit.
3. **Better still, use a real newline** where the language has one — a triple-quoted string,
   a raw string, a template literal, a heredoc.
4. **Verify.** When the bytes matter, `GET` the document back and `cmp` it against the local
   file before citing it as evidence.

This replaces the zero-backslash rule from WEI-354, which was stricter than the defect
requires and forbade correct code.
