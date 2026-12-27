#!/bin/bash
# Validate and normalise the egg variables before anything uses them.
#
# The panel already checks the values against the egg's rules, but this runs in
# every case (older egg versions, other panels, values set through an API), so a
# typo can never break the server: anything invalid is replaced by its default
# with a clear warning, and harmless variations are normalised (" TRUE " ->
# "true", "abcde fghij ..." -> "ABCDE-FGHIJ-...").
#
# Sourced by start.sh (not executed), so the cleaned values are exported to the
# rest of the start. Only a handful of conflicts that would make the server
# unusable abort the start (see the end of this file).

_vlog()  { echo -e "\e[36m[fs25/check]\e[0m $*"; }
_vwarn() { echo -e "\e[33m[fs25/check] WARN:\e[0m $*"; }
_verr()  { echo -e "\e[31m[fs25/check] ERROR:\e[0m $*"; }

VALIDATION_FAILED=0

# Turn control characters (newlines, tabs, ...) into spaces, trim the ends.
_clean() { printf '%s' "$1" | tr '\000-\037\177' ' ' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//'; }

# _bool NAME DEFAULT
_bool() {
    local name="$1" def="$2" v
    v="$(_clean "${!name:-}" | tr '[:upper:]' '[:lower:]')"
    case "$v" in
        true|1|yes|on)   v=true ;;
        false|0|no|off)  v=false ;;
        "")              v="$def" ;;
        *) _vwarn "${name}='${!name}' is not true/false, using ${def}."; v="$def" ;;
    esac
    printf -v "$name" '%s' "$v"; export "${name?}"
}

# _int NAME DEFAULT MIN MAX
_int() {
    local name="$1" def="$2" min="$3" max="$4" v
    v="$(_clean "${!name:-}")"
    if [ -z "$v" ]; then
        v="$def"
    elif ! [[ "$v" =~ ^[0-9]+$ ]] || [ "$((10#$v))" -lt "$min" ] || [ "$((10#$v))" -gt "$max" ]; then
        _vwarn "${name}='${!name}' must be a whole number from ${min} to ${max}, using ${def}."
        v="$def"
    else
        v="$((10#$v))"
    fi
    printf -v "$name" '%s' "$v"; export "${name?}"
}

# _minutes NAME DEFAULT MIN MAX  (whole or decimal minutes, e.g. 15 or 180.000000)
_minutes() {
    local name="$1" def="$2" min="$3" max="$4" v whole
    v="$(_clean "${!name:-}" | tr ',' '.')"
    if [ -z "$v" ]; then
        v="$def"
    elif ! [[ "$v" =~ ^[0-9]{1,6}(\.[0-9]{1,6})?$ ]]; then
        _vwarn "${name}='${!name}' is not a number of minutes, using ${def}."
        v="$def"
    else
        whole="${v%%.*}"
        if [ "$((10#$whole))" -lt "$min" ] || [ "$((10#$whole))" -gt "$max" ]; then
            _vwarn "${name}='${!name}' must be between ${min} and ${max} minutes, using ${def}."
            v="$def"
        fi
    fi
    printf -v "$name" '%s' "$v"; export "${name?}"
}

# _pattern NAME DEFAULT REGEX DESCRIPTION
_pattern() {
    local name="$1" def="$2" re="$3" what="$4" v
    v="$(_clean "${!name:-}")"
    if [ -z "$v" ]; then
        v="$def"
    elif ! [[ "$v" =~ $re ]]; then
        _vwarn "${name}='${!name}' is not valid (${what}), using '${def}'."
        v="$def"
    fi
    printf -v "$name" '%s' "$v"; export "${name?}"
}

# _text NAME DEFAULT MAXLEN  (free text: control characters removed, length capped)
_text() {
    local name="$1" def="$2" max="$3" v
    v="$(_clean "${!name:-}")"
    [ -z "$v" ] && v="$def"
    if [ "${#v}" -gt "$max" ]; then
        _vwarn "${name} is longer than ${max} characters, shortening it."
        v="${v:0:$max}"
    fi
    printf -v "$name" '%s' "$v"; export "${name?}"
}

# ---- Switches -----------------------------------------------------------------
_bool AUTO_DOWNLOAD  true
_bool DOWNLOAD_DLC   true
_bool AUTO_UPDATE    true
_bool KEEP_INSTALLER false
_bool CROSSPLAY      true

# ---- Serial: 4 groups of 5 letters/digits; dashes and spaces are optional ------
GAME_SERIAL="$(_clean "${GAME_SERIAL:-}")"
if [ -n "$GAME_SERIAL" ]; then
    _serial="$(printf '%s' "$GAME_SERIAL" | tr -d ' -' | tr '[:lower:]' '[:upper:]')"
    if [[ "$_serial" =~ ^[A-Z0-9]{20}$ ]]; then
        GAME_SERIAL="${_serial:0:5}-${_serial:5:5}-${_serial:10:5}-${_serial:15:5}"
    else
        _vwarn "GAME_SERIAL does not look like an FS25 key (XXXXX-XXXXX-XXXXX-XXXXX, ${#_serial} characters"
        _vwarn "without dashes instead of 20). Download and activation will probably fail."
    fi
    unset _serial
fi
export GAME_SERIAL

# ---- Web portal ----------------------------------------------------------------
_pattern WEB_USERNAME admin '^[A-Za-z0-9_.-]{1,32}$' "letters, digits, _ . - and at most 32 characters"
_text    WEB_PASSWORD changeme 64
_int     WEB_PORT     7999 1024 65535

# ---- Game port ------------------------------------------------------------------
# GAME_PORT is optional. Empty means: use the panel's primary allocation
# (SERVER_PORT). The rest of the start only reads SERVER_PORT.
_int     GAME_PORT    "${SERVER_PORT:-10823}" 1024 65535
SERVER_PORT="$GAME_PORT"; export SERVER_PORT

# ---- Game settings -------------------------------------------------------------
_text    SERVER_NAME     "FS25 Server" 60
_text    ADMIN_PASSWORD  "" 64
_text    GAME_PASSWORD   "" 64
_int     MAX_PLAYERS     12 2 16
_pattern MAP_ID          MapUS '^[A-Za-z0-9_.-]{1,64}$' "a map id such as MapUS, MapEU, MapAS"
SERVER_LANGUAGE="$(_clean "${SERVER_LANGUAGE:-}" | tr '[:upper:]' '[:lower:]')"
_pattern SERVER_LANGUAGE en '^[a-z]{2}$' "a two-letter code such as en or de"
# Older egg versions documented 0 as "never pause"; the portal only knows 1 and 2.
[ "$(_clean "${PAUSE_IF_EMPTY:-}")" = "0" ] && PAUSE_IF_EMPTY=1
_int     PAUSE_IF_EMPTY  2 1 2
_int     SAVEGAME_INDEX  1 1 20
_minutes AUTO_SAVE_INTERVAL 180 1 1440
_minutes STATS_INTERVAL     360 1 10080

# ---- Internal tunables ---------------------------------------------------------
_int DLC_TIMEOUT      900  60 86400
_int DLC_STABLE_WAIT  30   5  3600
_int UPDATE_TIMEOUT   3600 60 86400
_int SHUTDOWN_TIMEOUT 60   5  3600

# ---- Conflicts that make the server unusable -----------------------------------
if [ -n "${SERVER_PORT:-}" ] && [ "$WEB_PORT" = "$SERVER_PORT" ]; then
    _verr "WEB_PORT (${WEB_PORT}) is the same as the game port. Give the web portal its own"
    _verr "allocation and set WEB_PORT to that port number, or change GAME_PORT."
    VALIDATION_FAILED=1
fi
if [ -n "$ADMIN_PASSWORD" ] && [ "$ADMIN_PASSWORD" = "$GAME_PASSWORD" ]; then
    _vwarn "ADMIN_PASSWORD equals GAME_PASSWORD: every player who can join can also log in as admin."
fi

[ "$VALIDATION_FAILED" -eq 0 ] && _vlog "Settings checked."
unset -f _bool _int _minutes _pattern _text _clean
