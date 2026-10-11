# AGENTS.md

Instructions for agents working in this repository.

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
