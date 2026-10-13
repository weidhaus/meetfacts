#!/usr/bin/env bash
#
# Exercise scripts/check-release-ref.sh. Run it before trusting the gate:
#
#   ./scripts/test-check-release-ref.sh
#
# Case 1 is the one that earns this file. The gate pins the commits a release
# depends on by abbreviated SHA, and WEI-234's history rewrite gave every early
# commit a new SHA. A pin that no longer resolves to an ancestor makes the gate
# refuse every ref, and a gate that always says no gets switched off by the next
# person trying to cut a release. Asserting that HEAD passes catches a stale pin
# and a feed URL that drifted back behind a login, in one run.
#
# Cases 2-4 are the refusals. Each mutates SUFeedURL in a throwaway worktree, so
# nothing here touches the checkout you ran it from.
#
set -euo pipefail

cd "$(dirname "$0")/.."
REPO="$PWD"
PLIST="Sources/meetfacts/Info.plist"

work="$(mktemp -d)"
cleanup() {
    git -C "$REPO" worktree remove --force "$work/wt" >/dev/null 2>&1 || true
    rm -rf "$work"
}
trap cleanup EXIT

git -C "$REPO" worktree add -q --detach "$work/wt" HEAD
cd "$work/wt"

fail=0

expect() { # expect <description> <wanted exit> [<substring the output must contain>]
    local desc="$1" want="$2" needle="${3:-}" got=0
    RELEASE_REF=HEAD bash ./scripts/check-release-ref.sh >"$work/out" 2>&1 || got=$?
    if [ "$got" != "$want" ]; then
        echo "FAIL: $desc -- expected exit $want, got $got"
        sed 's/^/      /' "$work/out"
        fail=1
        return
    fi
    if [ -n "$needle" ] && ! grep -qF -- "$needle" "$work/out"; then
        echo "FAIL: $desc -- exit $got was right, but the output never said '$needle'"
        sed 's/^/      /' "$work/out"
        fail=1
        return
    fi
    echo "ok: $desc (exit $got)"
}

commit_plist() { # commit_plist <sed program>
    sed -i "$1" "$PLIST"
    git commit -q --no-verify -am "test fixture: mutate SUFeedURL"
}

set_feed() { # set_feed <url>
    commit_plist "\|<key>SUFeedURL</key>|{n;s|<string>.*</string>|<string>$1</string>|;}"
}

expect "HEAD passes: every pinned commit resolves, and the feed is reachable" 0 \
    "ok: SUFeedURL is on a credential-free https host"

set_feed "https://raw.githubusercontent.com/weidhaus/downloads/main/meetfacts/appcast.xml"
expect "a GitHub-hosted feed is refused" 1 \
    "refusing: SUFeedURL still points at the private weidhaus/downloads repo"

set_feed "http://updates.meetfacts.com/appcast.xml"
expect "a plain-HTTP feed is refused" 1 \
    "refusing: SUFeedURL is not https"

commit_plist "\|<key>SUFeedURL</key>|,+1d"
expect "a missing SUFeedURL is refused, not treated as absent-and-fine" 1 \
    "refusing: no SUFeedURL in $PLIST"

if [ "$fail" = 0 ]; then
    echo "all release-ref gate cases pass"
else
    echo "release-ref gate has failing cases" >&2
fi
exit "$fail"
