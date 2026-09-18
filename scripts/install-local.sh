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
NAME="$(basename "$REPO")"
BIN="$REPO/.build/release/$NAME"
DEST="/usr/local/bin/$NAME"
LABEL="com.patronum.$NAME"
APP="/Applications/$NAME.app"
# Installs before the move put the wrapper here. `install` relocates it
# and deletes this one; the check below has to look in both places so a
# machine mid-move still gets its wrapper refreshed.
LEGACY_APP="$HOME/Applications/$NAME.app"
FORMER_LABEL="com.digimata.$NAME"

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
# `|| true` is load bearing: with no Developer ID, grep matches nothing and
# exits 1, and under `set -e` with pipefail a failing command substitution in
# an assignment kills the script — silently, right after the build.
IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
    | grep 'Developer ID Application' | head -1 | sed 's/.*"\(.*\)"/\1/' || true)"
if [ -z "$IDENTITY" ]; then
    # Deliberately not `find-identity -v`: a self-signed certificate reports
    # CSSMERR_TP_NOT_TRUSTED and is filtered out by -v, yet codesign signs with
    # it perfectly well. Trust matters for Gatekeeper verification, not for
    # signing — and stable identity is all we need to keep TCC grants.
    if security find-certificate -c "quill-dev" >/dev/null 2>&1; then
        IDENTITY="quill-dev"
    fi
fi

if [ -n "$IDENTITY" ]; then
    bold "→ signing as $IDENTITY"
    # --timestamp needs Apple's timestamp authority, which a self-signed
    # identity has no business contacting; it matters only for notarization.
    TS="--timestamp"
    case "$IDENTITY" in *-dev) TS="--timestamp=none" ;; esac
    # Pin the identifier and the designated requirement to match the .app
    # wrapper exactly. TCC matches on the whole requirement, so a wrapper
    # pinned to the identifier and a bare binary pinned to identifier + cert
    # are two different apps as far as Privacy is concerned — you grant one and
    # the other, the one that actually runs, stays blocked.
    codesign --force --options runtime $TS \
        --identifier "$LABEL" \
        --requirements "=designated => identifier \"$LABEL\"" \
        --sign "$IDENTITY" "$BIN" 2>&1 | sed 's/^/  /' || true
    codesign --verify --verbose=1 "$BIN" 2>&1 | sed 's/^/  /' || true
else
    dim "  not signed — Privacy grants will reset on every rebuild."
    dim "  Fix once with a self-signed certificate:"
    dim "    Keychain Access → Certificate Assistant → Create a Certificate…"
    dim "    name it \"quill-dev\", type \"Code Signing\", self-signed"
fi

bold "→ installing to $DEST"
dim "  (sudo: /usr/local/bin is root-owned)"
# Replace atomically rather than overwriting in place. `cp` writes into the
# existing inode, which a running copy of the daemon still has mapped — the
# kernel then invalidates that mapping and SIGKILLs anything exec'ing the
# half-rewritten file. `mv` swaps the directory entry instead, so the old
# process keeps its inode and new launches get the new binary cleanly.
sudo cp "$BIN" "$DEST.new" && sudo mv -f "$DEST.new" "$DEST"

# Verify before restarting. A stale binary looks exactly like a broken feature.
built=$(shasum -a 256 "$BIN" | cut -d' ' -f1)
installed=$(shasum -a 256 "$DEST" | cut -d' ' -f1)
if [ "$built" != "$installed" ]; then
    red "✗ $DEST does not match the build — install did not land"
    exit 1
fi
echo "✓ installed ${built:0:12}"

# A running agent keeps executing the old code from memory until restarted.
# An agent under the old label would keep a stale binary running beside the new.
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

# The agent runs out of /Applications/$NAME.app, not $DEST. Refreshing the
# binary in /usr/local/bin therefore does NOT change what the daemon executes:
# without rebuilding the wrapper, a restart just relaunches the old code and
# the install silently has no effect on the running app. `install
# --launch-at-login` rebuilds the wrapper from the new binary and reloads.
if [ -d "$APP" ] || [ -d "$LEGACY_APP" ] || launchctl print "gui/$UID/$LABEL" >/dev/null 2>&1; then
    bold "→ refreshing $NAME.app and reloading $LABEL"
    "$DEST" install --launch-at-login >/dev/null || {
        red "could not reinstall the agent"
        exit 1
    }
    # Not a hash comparison: creating the bundle re-signs its copy of the
    # binary with an identifier-pinned requirement, so the bundled file never
    # matches $DEST byte for byte. What matters is that it was rebuilt from the
    # binary we just installed, so compare modification times instead.
    BUNDLED="$APP/Contents/MacOS/$NAME"
    if [ ! -f "$BUNDLED" ]; then
        red "✗ $NAME.app has no executable — the agent has nothing to run"
        exit 1
    fi
    if [ "$BUNDLED" -ot "$DEST" ]; then
        red "✗ $NAME.app is older than $DEST — the daemon would run old code"
        exit 1
    fi
    codesign --verify "$BUNDLED" 2>/dev/null || {
        red "✗ $NAME.app failed signature verification"
        exit 1
    }
    echo "✓ $NAME.app rebuilt from the new binary"
else
    dim "  $LABEL is not loaded — \`$NAME install --launch-at-login\` starts it"
fi

echo
bold "→ $NAME doctor"
# Non-fatal: doctor exits non-zero on any warning, which is normal here.
"$DEST" doctor || true

echo
dim "Note: replacing an unsigned binary can reset its Privacy & Security grants."
dim "If recording stops working, re-check Microphone and Screen & System Audio Recording."
