#!/usr/bin/env bash
#
# Build the local source and install it over /usr/local/bin, then restart the
# LaunchAgent if one is loaded.
#
# The whole point is step 3: copying a new binary does nothing to the process
# already running, and a hash check afterwards is the only thing that catches a
# copy that silently didn't land. Both mistakes are easy to make by hand.
#
#   ./scripts/install-local.sh
#
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Stated, not derived from the directory name: the product is Meetfacts but
# the checkout is still `quill`, because renaming the GitHub repository is a
# separate decision. Everything below keys off this, not off the folder.
NAME="meetfacts"
BIN="$REPO/.build/release/$NAME"
# ~/.local/bin, not /usr/local/bin. The CLI is a developer convenience — the
# app bundle is the product, and the daemon runs that. /usr/local/bin is
# root-owned, so putting it there made every install need a password to
# maintain a copy nothing depended on.
DEST="$HOME/.local/bin/$NAME"
STALE="/usr/local/bin/$NAME"
LABEL="com.meetfacts.Meetfacts"
APP="/Applications/$NAME.app"
# Installs before the move put the wrapper here. `install` relocates it
# and deletes this one; the check below has to look in both places so a
# machine mid-move still gets its wrapper refreshed.
LEGACY_APP="$HOME/Applications/$NAME.app"
# Labels this app has shipped under. Both have to be booted out, or an old
# job keeps a stale binary running beside the new one.
FORMER_LABELS=(com.digimata.quill com.patronum.quill)

bold() { printf '\033[1m%s\033[0m\n' "$1"; }
dim()  { printf '\033[2m%s\033[0m\n' "$1"; }
red()  { printf '\033[31m%s\033[0m\n' "$1" >&2; }

bold "→ building $NAME"
(cd "$REPO" && swift build -c release)
[ -x "$BIN" ] || { red "no binary at $BIN"; exit 1; }

# Sign before installing, if an identity exists.
#
# This is the fix for grants resetting on every rebuild. macOS identifies an
# UNsigned binary by its contents, so each build is a different app to TCC and
# Microphone / Accessibility / Input Monitoring start over. A signed binary is
# identified by its signing identity instead, which does not change when the
# code does — so the grants stick.
#
# A Developer ID is preferred (it also satisfies Gatekeeper for distribution).
# Failing that, a self-signed code-signing certificate works just as well for
# this purpose: see the hint below for creating one.
# The same rule as Install.developerIDs / chooseDeveloperID in the app: our
# team's Developer IDs, once per SHA-1 (one certificate in two keychains is
# listed twice), signed by SHA-1 because a name stops being unique the day a
# second certificate is issued. One is used; several stop here unless
# DEVELOPER_ID_SHA1 names one; none falls through to the dev certificate.
# `|| true` is load bearing: with no Developer ID, grep matches nothing and
# exits 1, and under `set -e` with pipefail a failing command substitution in
# an assignment kills the script — silently, right after the build.
TEAM="5SB3S8ESR3"
DEVELOPER_IDS="$(security find-identity -v -p codesigning 2>/dev/null \
    | sed -n "s/^ *[0-9]*) \([0-9A-F]\{40\}\) \"\(Developer ID Application: .* ($TEAM)\)\"\$/\1 \2/p" \
    | sort -u || true)"
if [ -n "${DEVELOPER_ID_SHA1:-}" ]; then
    CHOSEN="$(printf '%s\n' "$DEVELOPER_IDS" | awk -v want="$(printf '%s' "$DEVELOPER_ID_SHA1" | tr a-f A-F)" '$1 == want')"
    [ -n "$CHOSEN" ] || { red "DEVELOPER_ID_SHA1=$DEVELOPER_ID_SHA1 is not a Developer ID of team $TEAM here"; exit 1; }
elif [ "$(printf '%s' "$DEVELOPER_IDS" | grep -c .)" -gt 1 ]; then
    red "several Developer ID identities of team $TEAM; set DEVELOPER_ID_SHA1 to one of:"
    printf '%s\n' "$DEVELOPER_IDS" | sed 's/^/  /' >&2
    exit 1
else
    CHOSEN="$DEVELOPER_IDS"
fi
IDENTITY="${CHOSEN%% *}"
IDENTITY_NAME="${CHOSEN#* }"
if [ -z "$IDENTITY" ]; then
    # Deliberately not `find-identity -v`: a self-signed certificate reports
    # CSSMERR_TP_NOT_TRUSTED and is filtered out by -v, yet codesign signs with
    # it perfectly well. Trust matters for Gatekeeper verification, not for
    # signing — and stable identity is all we need to keep TCC grants.
    if security find-certificate -c "meetfacts-dev" >/dev/null 2>&1; then
        IDENTITY="meetfacts-dev"
        IDENTITY_NAME="$IDENTITY"
    fi
fi

if [ -n "$IDENTITY" ]; then
    bold "→ signing as $IDENTITY_NAME"
    # --timestamp needs Apple's timestamp authority, which a self-signed
    # identity has no business contacting; it matters only for notarization.
    TS="--timestamp"
    # Same requirement as the wrapper (Install.designatedRequirement): the
    # identifier alone for the dev certificate, plus Developer ID and our
    # team for a Developer ID.
    REQUIREMENT="identifier \"$LABEL\" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"$TEAM\""
    case "$IDENTITY" in *-dev) TS="--timestamp=none"; REQUIREMENT="identifier \"$LABEL\"" ;; esac
    # Pin the identifier and the designated requirement to match the .app
    # wrapper exactly. TCC matches on the whole requirement, so a wrapper
    # pinned to the identifier and a bare binary pinned to identifier + cert
    # are two different apps as far as Privacy is concerned — you grant one and
    # the other, the one that actually runs, stays blocked.
    # No --options runtime here, deliberately. The hardened runtime turns on
    # Library Validation, which refuses to load a framework whose Team ID
    # differs from the process's — and the Sparkle.framework SwiftPM leaves in
    # .build is signed by Sparkle, not by us. The shipped bundle does use the
    # hardened runtime: `bundle` re-signs its own copy of the framework, so
    # the Team IDs match there. This binary is only ever run from the build
    # directory, never distributed.
    codesign --force $TS \
        --identifier "$LABEL" \
        --requirements "=designated => $REQUIREMENT" \
        --sign "$IDENTITY" "$BIN" 2>&1 | sed 's/^/  /' || true
    codesign --verify --verbose=1 "$BIN" 2>&1 | sed 's/^/  /' || true
else
    dim "  not signed — Privacy grants will reset on every rebuild."
    dim "  Fix once with a self-signed certificate:"
    dim "    Keychain Access → Certificate Assistant → Create a Certificate…"
    dim "    name it \"meetfacts-dev\", type \"Code Signing\", self-signed"
fi

# A running agent keeps executing the old code from memory until restarted.
# An agent under the old label would keep a stale binary running beside the new.
for FORMER_LABEL in "${FORMER_LABELS[@]}"; do
    if launchctl print "gui/$UID/$FORMER_LABEL" >/dev/null 2>&1; then
        dim "  retiring $FORMER_LABEL"
        launchctl bootout "gui/$UID/$FORMER_LABEL" 2>/dev/null || true
    fi
    # Remove the plist whether or not the job was loaded: an unloaded orphan is
    # still picked up at the next login, quietly resurrecting the old label.
    if [ -f "$HOME/Library/LaunchAgents/$FORMER_LABEL.plist" ]; then
        dim "  removing stale $FORMER_LABEL.plist"
        rm -f "$HOME/Library/LaunchAgents/$FORMER_LABEL.plist"
    fi
done

# The agent runs out of /Applications/$NAME.app, not $DEST. Refreshing the
# binary in /usr/local/bin therefore does NOT change what the daemon executes:
# without rebuilding the wrapper, a restart just relaunches the old code and
# the install silently has no effect on the running app. `install
# --launch-at-login` rebuilds the wrapper from the new binary and reloads.
# The .app is the only binary now: the daemon runs it and $DEST links to it,
# so it is built unconditionally rather than only when one already exists.
# Quit a copy started from Finder before bootstrapping the agent, or both run
# at once: two menu-bar icons, and for meetfacts two CoreAudio process taps the
# moment either records. `osascript ... quit` rather than kill, so a recording
# in progress is finalized instead of truncated.
if pgrep -f "$APP/Contents/MacOS/$NAME" >/dev/null 2>&1; then
    dim "  quitting the running $NAME first"
    osascript -e "tell application \"$NAME\" to quit" >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        pgrep -f "$APP/Contents/MacOS/$NAME" >/dev/null 2>&1 || break
        sleep 0.5
    done
fi

bold "→ building $NAME.app and reloading $LABEL"
"$BIN" install --launch-at-login >/dev/null || {
    red "could not install the agent"
    # macOS 14+ protects an app bundle that was installed from a notarized
    # disk image: modifying or deleting it needs App Management, which this
    # script does not have. Finder does, which is why dragging it to the Trash
    # works when rm does not.
    if [ -d "$APP" ]; then
        red ""
        red "$APP already exists and could not be replaced."
        red "If it was installed from a .dmg, macOS App Management protects it:"
        red "  • drag $APP to the Trash in Finder, then re-run this, or"
        red "  • System Settings → Privacy & Security → App Management → allow your terminal"
        red "Sparkle updates are unaffected — an app is always allowed to update itself."
    fi
    exit 1
}
BUNDLED="$APP/Contents/MacOS/$NAME"
if [ ! -f "$BUNDLED" ]; then
    red "✗ $NAME.app has no executable — the agent has nothing to run"
    exit 1
fi
# Against $BIN, not $DEST: $DEST is a symlink to $BUNDLED, so comparing them
# would be comparing the file to itself. Creating the bundle re-signs its copy,
# so the bytes differ from $BIN by design — what matters is that it was built
# from the binary compiled a moment ago.
if [ "$BUNDLED" -ot "$BIN" ]; then
    red "✗ $NAME.app is older than the build — the daemon would run old code"
    exit 1
fi
codesign --verify "$BUNDLED" 2>/dev/null || {
    red "✗ $NAME.app failed signature verification"
    exit 1
}
echo "✓ $NAME.app built from the new binary"

# A symlink, not a copy: a copy goes stale the moment the wrapper is rebuilt
# and then quietly serves old code from $PATH. No sudo — $HOME is ours.
TARGET="$APP/Contents/MacOS/$NAME"
mkdir -p "$(dirname "$DEST")"
ln -sfn "$TARGET" "$DEST"
echo "✓ $DEST → $TARGET"

case ":$PATH:" in
    *":$(dirname "$DEST"):"*) ;;
    *) dim "  note: $(dirname "$DEST") is not on your PATH" ;;
esac

# An older install put a root-owned copy in /usr/local/bin. Nothing here
# maintains it any more, so it is now a stale binary that may shadow $DEST
# depending on PATH order. Removing it needs a privilege this script
# deliberately no longer asks for, so just say so.
if [ -e "$STALE" ] && [ ! -L "$STALE" ]; then
    dim "  leftover from an older install: $STALE"
    dim "  it is stale and no longer updated — remove it with:"
    dim "    sudo rm $STALE"
fi

echo
bold "→ $NAME doctor"
# Non-fatal: doctor exits non-zero on any warning, which is normal here.
"$DEST" doctor || true

