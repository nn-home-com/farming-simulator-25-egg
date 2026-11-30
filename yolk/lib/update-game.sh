#!/bin/bash
# Keep the installed game current with GIANTS' own auto-updater.
#
# The GIANTS (non-Steam) version of FS25 updates itself: the launcher
# FarmingSimulator2025.exe compares the local files with GIANTS' update server,
# downloads only what changed, and installs it. dedicatedServer.exe starts the
# game binary (FarmingSimulator2025Game.exe) directly and never runs that check,
# so without this step a server stays on the version it was installed with, and
# players on a newer version cannot join.
#
# So on every boot, before the dedicated server starts, we run the launcher once
# and follow its log (updater/updater.NN.log in the game's documents folder):
#
#   "Asking user to proceed with update process"
#       -> an "Update Available" dialog (Install / Later) is shown; click Install
#   "Update process successfully ended"
#       -> the update is installed; a final dialog offers "Launch Game" / "Exit"
#   "starting game"
#       -> nothing to update; the launcher goes on to start the game
#
# The updater updates itself first and restarts several times (a copy under
# updater/<id>/), so the process we started exiting means nothing; only the log
# and "is any updater process still alive" count. When done, all of Wine is
# stopped again (nothing else runs in the prefix yet). This uses the official
# update path and does not touch the portal's download quota.
#
# Expects (exported by start.sh): GAME_DIR, DOCS_DIR, WINEPREFIX, DISPLAY.
set -uo pipefail

log()  { echo -e "\e[36m[fs25/update]\e[0m $*"; }
warn() { echo -e "\e[33m[fs25/update] WARN:\e[0m $*"; }

case "${AUTO_UPDATE:-true}" in
    0|false|no|off) log "Auto-update disabled (AUTO_UPDATE=${AUTO_UPDATE})."; exit 0 ;;
esac

LAUNCHER="${GAME_DIR}/FarmingSimulator2025.exe"
UPD_DIR="${DOCS_DIR}/updater"
UPDATE_TIMEOUT="${UPDATE_TIMEOUT:-3600}"   # seconds; a big patch can take a while
UPDATER_PROC='FarmingSimulator2025\.exe'   # launcher and its copies under updater/

if [ ! -f "$LAUNCHER" ]; then
    warn "Launcher not found, skipping the update check."
    exit 0
fi
if ! ls "${DOCS_DIR}"/*.dat >/dev/null 2>&1; then
    warn "Game not activated yet, skipping the update check."
    exit 0
fi

updater_lines() { cat "$UPD_DIR"/updater.*.log 2>/dev/null; }

# "Update Available" dialog: Install is the left of the two buttons at the bottom
# right of the 755x377 window. Click it relative to the window; Return (Install
# has the focus) is the fallback.
click_install() {
    local win
    win=$(xdotool search --onlyvisible --name '^FarmingSimulator2025' 2>/dev/null | head -n1)
    if [ -n "$win" ]; then
        xdotool mousemove --window "$win" 620 352 click 1 2>/dev/null \
            || xdotool key --window "$win" Return 2>/dev/null || true
    fi
}

version_before="$(cat "${DOCS_DIR}/VERSION" 2>/dev/null || echo unknown)"
before_lines="$(updater_lines | wc -l)"

# data/VERSION is written by the game itself, so it is the last version that ran.
log "Checking for game updates (last version run: ${version_before})..."
wine "$LAUNCHER" >/tmp/fs25-update.log 2>&1 &

result="timeout"
shown="$before_lines"
asked=0
gone=0
elapsed=0
while [ "$elapsed" -lt "$UPDATE_TIMEOUT" ]; do
    sleep 5
    elapsed=$((elapsed + 5))

    # Echo what the updater wrote since the last tick (minus the long per-product
    # activation listing), so progress shows up in the panel console.
    total="$(updater_lines | wc -l)"
    if [ "$total" -gt "$shown" ]; then
        updater_lines | tail -n +"$((shown + 1))" | head -n "$((total - shown))" \
            | sed -E 's/^[0-9-]+ [0-9:]+ [0-9]+:[0-9a-f]+ ?//' \
            | grep -vE '^[[:space:]]*$|^Product [0-9A-F]+ (not )?activated|^=+$' \
            | while IFS= read -r line; do log "  ${line}"; done
        shown="$total"
    fi

    new="$(updater_lines | tail -n +"$((before_lines + 1))")"
    if grep -q 'Update process successfully ended' <<<"$new"; then
        result="updated"; break
    fi
    if grep -q 'starting game' <<<"$new"; then
        result="current"; break
    fi
    asks="$(grep -c 'Asking user to proceed with update process' <<<"$new")"
    if [ "$asks" -gt "$asked" ]; then
        sleep 2   # let the dialog finish drawing
        log "Update available, installing it..."
        click_install
        asked="$asks"
    fi

    # The updater restarts itself, so only give up once no copy of it has been
    # running for a while.
    if pgrep -f "$UPDATER_PROC" >/dev/null 2>&1; then
        gone=0
    else
        gone=$((gone + 1))
        [ "$gone" -ge 6 ] && { result="exited"; break; }
    fi
done

sleep 3   # let the updater finish writing before Wine goes away
wineserver -k >/dev/null 2>&1 || true
sleep 2

case "$result" in
    updated) log "Game updated (last version run was ${version_before})." ;;
    current) log "No game update available." ;;
    exited)
        warn "The updater stopped without finishing. See /tmp/fs25-update.log and"
        warn "${UPD_DIR}/. Continuing with the installed version."
        ;;
    timeout)
        warn "Update did not finish within ${UPDATE_TIMEOUT}s. Continuing with the"
        warn "installed version; it is retried on the next start."
        ;;
esac
exit 0
