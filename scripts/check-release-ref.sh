#!/usr/bin/env bash
#
# Refuse to release from a ref that is missing a commit the release depends on,
# or that bakes in an update feed no customer can reach.
#
# This is a release-time gate, not a merge-time one: the check has to fail
# closed on the exact ref about to be cut, not on a branch upstream of it.
#
# This is the meetfacts half of holdfn's scripts/check-release-ref.sh. The two
# are deliberately the same shape so one reviewer can read both. What differs is
# the Info.plist path and the required-commit list, because the two apps carry
# different commits.
#
# WEI-202 (deb6dfd) stops the licence seal covering bytes that were never
# actually stored, so a release built without it is unsafe to ship even if
# everything else about the ref looks fine.
#
# WEI-80 (f5e9cc6) is the gate that refuses to bundle a Release build while the
# Polar ids are still placeholders. A ref without it still builds green, but the
# gate is absent from the binary, so "the release gate passes" cannot be checked
# at all on that build (WEI-207).
#
# 7f8931c signs Developer ID builds with the team-pinned designated requirement,
# picking the newest Developer ID rather than stopping at the first two. A build
# without it carries an identifier-only requirement, and Sparkle and TCC then
# trust any code that claims our identifier.
#
# Every SHA above is post-WEI-234. That rewrite changed the SHA of every early
# commit in this repository, so a pin copied out of an older document resolves
# to nothing and the gate then refuses every ref -- which is what this file did
# until WEI-343 re-pinned it. scripts/test-check-release-ref.sh case 1 is there
# to catch the next rewrite.
#
#   RELEASE_REF=origin/main ./scripts/check-release-ref.sh
#   ./scripts/check-release-ref.sh v1.2.0
#
set -euo pipefail

RELEASE_REF="${1:-${RELEASE_REF:-}}"
if [ -z "$RELEASE_REF" ]; then
    echo "usage: RELEASE_REF=<ref> $0, or $0 <ref>" >&2
    exit 1
fi

REQUIRED="deb6dfd WEI-202 licence-seal fix
f5e9cc6 WEI-80 release gate
7f8931c team-pinned designated requirement"

missing=0
while read -r sha label; do
    if git merge-base --is-ancestor "$sha" "$RELEASE_REF"; then
        echo "ok: $RELEASE_REF carries the $label ($sha)"
    else
        echo "refusing: release ref '$RELEASE_REF' is missing the $label ($sha)"
        missing=1
    fi
done <<< "$REQUIRED"

# --- content assertions on the tree at the release ref ---
#
# Commit ancestry is not enough. SUFeedURL is a compile-time string in
# Info.plist, so a ref can carry every required commit above and still bake in
# an update feed URL that no customer can reach. That failure is silent in the
# worst way: the DMG installs, the app runs, and it simply never updates again
# for the life of that install. WEI-232 owns repointing the feed; this check
# deliberately encodes no hostname, only "not GitHub-hosted, and https".
#
# The appcast entry itself is already covered elsewhere: aviary/release.sh
# verifies the written sparkle:edSignature against the SUPublicEDKey embedded
# in the app being shipped. Nothing checked where that app looks for the feed.

PLIST="Sources/meetfacts/Info.plist"

plist_string() {
    # Print the <string> value that follows <key>$1</key>, read from the ref.
    git show "$RELEASE_REF:$PLIST" \
        | awk -v k="<key>$1</key>" '
            index($0, k) { getline; print; exit }
          ' \
        | sed -e 's/.*<string>//' -e 's|</string>.*||' -e 's/^[[:space:]]*//'
}

feed="$(plist_string SUFeedURL || true)"

if [ -z "$feed" ]; then
    echo "refusing: no SUFeedURL in $PLIST at '$RELEASE_REF'"
    missing=1
elif printf '%s' "$feed" | grep -qi 'githubusercontent\.com\|github\.com'; then
    echo "refusing: SUFeedURL still points at the private weidhaus/downloads repo"
    echo "          $feed"
    echo "          Sparkle cannot authenticate, so this build never updates (WEI-232)."
    missing=1
elif ! printf '%s' "$feed" | grep -q '^https://'; then
    echo "refusing: SUFeedURL is not https, so Sparkle will reject the feed"
    echo "          $feed"
    missing=1
else
    echo "ok: SUFeedURL is on a credential-free https host"
    echo "    $feed"
fi

exit "$missing"
