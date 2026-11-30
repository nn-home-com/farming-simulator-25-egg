#!/bin/bash
# Render the two FS25 config XMLs from environment variables and place them where
# the dedicated server expects them. Runs on every boot so panel changes apply.
#
# Expects (exported by start.sh): GAME_DIR, DEDI_DIR, FS25_CONFIG, WEB_*.
set -uo pipefail

log() { echo -e "\e[36m[fs25/config]\e[0m $*"; }

mkdir -p "$DEDI_DIR"

# Defaults (egg variables override via the environment).
: "${SERVER_NAME:=FS25 Server}"
: "${ADMIN_PASSWORD:=}"
: "${GAME_PASSWORD:=}"
: "${SAVEGAME_INDEX:=1}"
: "${MAX_PLAYERS:=12}"
: "${SERVER_PORT:=10823}"
: "${SERVER_LANGUAGE:=en}"
: "${AUTO_SAVE_INTERVAL:=180.000000}"
: "${STATS_INTERVAL:=360.000000}"
: "${CROSSPLAY:=true}"
: "${PAUSE_IF_EMPTY:=2}"
: "${MAP_ID:=MapUS}"

# Older egg versions documented PAUSE_IF_EMPTY=0 as "off" and allowed 1 player,
# but the GIANTS portal only knows 1 (never pause) / 2 (pause when empty) and 2-16
# players. Map old values so existing servers keep working.
[ "$PAUSE_IF_EMPTY" = "0" ] && PAUSE_IF_EMPTY=1
[[ "$MAX_PLAYERS" =~ ^[0-9]+$ ]] && [ "$MAX_PLAYERS" -lt 2 ] && MAX_PLAYERS=2

# Values end up inside XML via sed, so escape them twice: first for XML
# (&, <, >, quotes), then for the sed replacement (\, & and the | delimiter).
# Without this a password like "a&b|c" breaks the config or the server start.
xml_escape() {
    local v="$1"
    # The \& matters: since bash 5.2 an unescaped & in the replacement stands
    # for the matched text (patsub_replacement).
    v="${v//&/\&amp;}"; v="${v//</\&lt;}"; v="${v//>/\&gt;}"
    v="${v//\"/\&quot;}"; v="${v//\'/\&apos;}"
    printf '%s' "$v"
}
sed_escape() { printf '%s' "$1" | sed -e 's/[\\&|]/\\&/g'; }

render() {
    local tmpl="$1" out="$2" args=() key val
    for key in WEB_PORT WEB_USERNAME WEB_PASSWORD SERVER_NAME ADMIN_PASSWORD \
               GAME_PASSWORD SAVEGAME_INDEX MAX_PLAYERS SERVER_PORT AUTO_SAVE_INTERVAL \
               STATS_INTERVAL CROSSPLAY PAUSE_IF_EMPTY MAP_ID; do
        val="$(sed_escape "$(xml_escape "${!key}")")"
        args+=(-e "s|%%${key}%%|${val}|g")
    done
    # The template placeholder is %%LANGUAGE%%, the variable SERVER_LANGUAGE.
    args+=(-e "s|%%LANGUAGE%%|$(sed_escape "$(xml_escape "${SERVER_LANGUAGE}")")|g")
    sed "${args[@]}" "$tmpl" > "$out"
}

render "${FS25_CONFIG}/dedicatedServer.xml.tmpl"       "${GAME_DIR}/dedicatedServer.xml"
render "${FS25_CONFIG}/dedicatedServerConfig.xml.tmpl" "${DEDI_DIR}/dedicatedServerConfig.xml"

log "Configuration written (server='${SERVER_NAME}', port=${SERVER_PORT}, map=${MAP_ID})."
