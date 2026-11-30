#!/bin/bash
# Automatic, license-gated download of the FS25 installer (+ DLCs) from the
# OFFICIAL GIANTS download portal, using the operator's own serial.
#
# Expects (exported by start.sh): INSTALLER_DIR, DLC_DIR, GAME_SERIAL.
#
# How it works (it mirrors exactly what a human does in the browser):
#   1. POST the serial to https://eshop.giants-software.com/downloads.php
#      (form field `activationKey`). A VALID serial makes the portal return a
#      page with one download card per product; an invalid/empty serial
#      returns just the "Please enter your key" form.
#   2. For a product we actually need, submit its card (activationKey +
#      downloadId) to /download.php, which redirects to the official CDN file.
#      Older portal pages linked the CDN directly; those links still work.
#   3. Download the files from the GIANTS CDN (resumable) with the Referer.
#
# QUOTA: each serial has a "Downloads left" counter, and every request to
# /download.php uses one of them, even if nothing is downloaded afterwards. So a
# downloadId is resolved only when its file is needed, and the resulting CDN URL
# is cached (.download-urls in installer/ and dlc/) so restarts and resumed
# downloads do not cost another one.
#
# POLICY / COMPLIANCE: This downloads NOTHING without a valid serial. We never
# hardcode a CDN URL and never bypass the serial gate — the serial must be
# accepted by the GIANTS portal or we abort. We host/redistribute nothing; we
# only automate the operator fetching their OWN licensed copy from GIANTS'
# official servers. Keep it that way: do not add fallback URLs that skip the
# portal's serial check.
set -uo pipefail

# --dlc-only: skip the base game entirely and just fetch DLC installers. Used on
# every boot of an already-installed server so newly bought DLCs turn up without
# anyone having to upload an .exe by hand.
DLC_ONLY=0
[ "${1:-}" = "--dlc-only" ] && DLC_ONLY=1

PORTAL="https://eshop.giants-software.com/downloads.php"
DOWNLOAD_ENDPOINT="https://eshop.giants-software.com/download.php"
# The CDN gates downloads on this Referer; it is also the legit portal page.
REFERER="$PORTAL"
UA="Mozilla/5.0 (fs25-egg)"

log()  { echo -e "\e[36m[fs25/download]\e[0m $*"; }
warn() { echo -e "\e[33m[fs25/download] WARN:\e[0m $*"; }
err()  { echo -e "\e[31m[fs25/download] ERROR:\e[0m $*"; }

# Honour an opt-out (default: enabled).
case "${AUTO_DOWNLOAD:-true}" in
    0|false|no|off) log "Auto-download disabled (AUTO_DOWNLOAD=${AUTO_DOWNLOAD}). Skipping."; exit 0 ;;
esac

# If the operator already uploaded an installer, respect it and don't download.
# (Irrelevant in --dlc-only mode: the base game is not the point there.)
if [ "$DLC_ONLY" -eq 0 ] \
   && ls "${INSTALLER_DIR}"/FarmingSimulator2025.exe \
         "${INSTALLER_DIR}"/Setup.exe \
         "${INSTALLER_DIR}"/FarmingSimulator25_*_ESD.img \
         "${INSTALLER_DIR}"/FarmingSimulator25_*.zip >/dev/null 2>&1; then
    log "An installer is already present in ${INSTALLER_DIR}/ — skipping download."
    exit 0
fi

if [ -z "${GAME_SERIAL:-}" ]; then
    warn "GAME_SERIAL is empty — cannot auto-download. Set your CD-key or upload"
    warn "the installer into ${INSTALLER_DIR}/ manually."
    exit 0
fi

# In --dlc-only mode this runs on every boot, so it must never be able to stop a
# server from starting: any problem below is a warning and a clean exit 0.
if [ "$DLC_ONLY" -eq 1 ]; then
    case "${DOWNLOAD_DLC:-true}" in
        0|false|no|off) log "DLC download disabled (DOWNLOAD_DLC=${DOWNLOAD_DLC})."; exit 0 ;;
    esac
fi

mkdir -p "$INSTALLER_DIR" "$DLC_DIR"

# ---- 1. Ask the portal for the download links --------------------------------
# Build the POST body in a private temp file so the serial never appears in the
# process list (`ps`) or in any log. Serials are URL-safe ([A-Z0-9-]).
PORTAL_HTML="$(mktemp)"
BODY="$(mktemp)"
chmod 600 "$BODY" "$PORTAL_HTML"
cleanup() { rm -f "$BODY" "$PORTAL_HTML"; }
trap cleanup EXIT

printf 'activationKey=%s&foobar=DOWNLOAD' "${GAME_SERIAL}" > "$BODY"

log "Requesting download links from the GIANTS portal..."
if ! curl -s -A "$UA" --data "@${BODY}" "$PORTAL" -o "$PORTAL_HTML"; then
    if [ "$DLC_ONLY" -eq 1 ]; then
        warn "Could not reach the GIANTS portal — skipping the DLC check this boot."
        exit 0
    fi
    err "Could not reach the GIANTS download portal (${PORTAL})."
    exit 1
fi

# ---- 2. Find the products the serial entitles to -----------------------------
# Current portal: each product card carries its Windows downloadId and a caption
# in data-default-downloads, e.g. {"windows":{"id":746,"caption":"Windows · IMG
# · 21.76 GB"}}. IMG (or ZIP) is the base game, EXE is a DLC installer. Reading
# this costs nothing; only resolving an id does (see QUOTA above).
BASE_ID=""
DLC_IDS=()
while read -r id caption; do
    case "$caption" in
        *IMG*|*ZIP*) [ -z "$BASE_ID" ] && BASE_ID="$id" ;;
        *EXE*)       DLC_IDS+=("$id") ;;
    esac
done < <(sed 's/&quot;/"/g' "$PORTAL_HTML" \
         | grep -oE '"windows":\{"id":[0-9]+,"caption":"[^"]*"' \
         | sed -E 's/^"windows":\{"id":([0-9]+),"caption":"(.*)"$/\1 \2/' \
         | awk '!seen[$1]++')

# Older portal layout: direct CDN links in the page. (*.dmg is the macOS build.)
LEGACY_IMG=$(grep -ioE 'https://cdn[0-9]*\.giants-software\.com/[^"]+_ESD\.img' "$PORTAL_HTML" | head -n1)
mapfile -t LEGACY_DLC < <(grep -ioE 'https://cdn[0-9]*\.giants-software\.com/[^"]+\.exe' "$PORTAL_HTML" | sort -u)

if [ -z "$BASE_ID" ] && [ -z "$LEGACY_IMG" ]; then
    if [ "$DLC_ONLY" -eq 1 ]; then
        # No products at all means the serial was not accepted. Not fatal here —
        # the game is already installed and running matters more.
        warn "The portal listed no downloads for your serial — skipping DLC check."
        exit 0
    fi
    err "The portal listed no download for your serial."
    err "That usually means the CD-key is invalid/not a GIANTS server license,"
    err "or the portal layout changed. Check GAME_SERIAL, or upload the installer"
    err "manually into ${INSTALLER_DIR}/."
    exit 1
fi

LEFT=$(sed -e 's/<[^>]*>/\n/g' "$PORTAL_HTML" | sed 's/^[[:space:]]*//' | grep -v '^$' \
       | grep -iA1 '^Downloads left' | grep -m1 -E '^[0-9]+$')
log "Serial accepted by the portal${LEFT:+ (downloads left: ${LEFT})}."

# Resolve a downloadId to its CDN URL. Uses one download from the quota.
resolve_download() {
    local url
    printf 'activationKey=%s&downloadId=%s' "${GAME_SERIAL}" "$1" > "$BODY"
    url=$(curl -s -o /dev/null -w '%{redirect_url}' -A "$UA" -e "$PORTAL" \
               --data "@${BODY}" "$DOWNLOAD_ENDPOINT")
    : > "$BODY"
    [[ "$url" =~ ^https://cdn[0-9]*\.giants-software\.com/ ]] || return 1
    printf '%s\n' "$url"
}

# URL for a downloadId: from the cache file, or resolved once and cached.
url_for() {
    local id="$1" cache="$2" url
    url=$(awk -v id="$id" '$1 == id { print $2 }' "$cache" 2>/dev/null | tail -n1)
    if [ -z "$url" ]; then
        url=$(resolve_download "$id") || return 1
        printf '%s %s\n' "$id" "$url" >> "$cache"
    fi
    printf '%s\n' "$url"
}

forget_url() { sed -i "/^$1 /d" "$2" 2>/dev/null || true; }

# ---- helper: resumable download with progress --------------------------------
download() {
    local url="$1" dest="$2" label="$3"
    local total cur pct
    total=$(curl -sI -A "$UA" -e "$REFERER" "$url" \
            | tr -d '\r' | awk -F': ' 'tolower($1)=="content-length"{print $2}' | tail -n1)

    if [ -f "$dest" ] && [ -n "$total" ]; then
        local have; have=$(stat -c%s "$dest" 2>/dev/null || echo 0)
        if [ "$have" = "$total" ]; then
            log "${label}: already fully downloaded (${total} bytes)."
            return 0
        fi
        log "${label}: resuming (${have}/${total} bytes already present)."
    fi

    log "${label}: downloading ${total:-?} bytes -> ${dest##*/}"
    # -C - resumes a partial file; -L follows redirects; --retry rides out drops.
    curl -L -A "$UA" -e "$REFERER" -C - --retry 5 --retry-delay 5 \
         -o "$dest" "$url" >/tmp/fs25-curl.log 2>&1 &
    local pid=$!

    # Print a clean one-line-per-tick progress to the panel console.
    while kill -0 "$pid" 2>/dev/null; do
        cur=$(stat -c%s "$dest" 2>/dev/null || echo 0)
        if [ -n "$total" ] && [ "$total" -gt 0 ] 2>/dev/null; then
            pct=$(( cur * 100 / total ))
            log "${label}: ${pct}% (${cur}/${total} bytes)"
        else
            log "${label}: ${cur} bytes"
        fi
        sleep 20
    done
    wait "$pid"; local rc=$?

    if [ "$rc" -ne 0 ]; then
        err "${label}: download failed (curl rc=${rc}). See /tmp/fs25-curl.log"
        return 1
    fi
    if [ -n "$total" ]; then
        cur=$(stat -c%s "$dest" 2>/dev/null || echo 0)
        if [ "$cur" != "$total" ]; then
            err "${label}: size mismatch (${cur} != ${total}). Will retry on next boot."
            return 1
        fi
    fi
    log "${label}: done."
    return 0
}

# ---- 3. Download the base game -----------------------------------------------
if [ "$DLC_ONLY" -eq 0 ]; then
    IMG_CACHE="${INSTALLER_DIR}/.download-urls"
    IMG_URL="$LEGACY_IMG"
    if [ -z "$IMG_URL" ]; then
        IMG_URL=$(url_for "$BASE_ID" "$IMG_CACHE") || {
            err "The portal did not hand out the base game download (downloadId ${BASE_ID})."
            exit 1
        }
    fi
    IMG_DEST="${INSTALLER_DIR}/${IMG_URL##*/}"
    download "$IMG_URL" "$IMG_DEST" "Base game" || { forget_url "$BASE_ID" "$IMG_CACHE"; exit 1; }
fi

# ---- 4. Download DLCs (optional, on by default) ------------------------------
case "${DOWNLOAD_DLC:-true}" in
    0|false|no|off) log "DLC download disabled (DOWNLOAD_DLC=${DOWNLOAD_DLC})." ;;
    *)
        DLC_CACHE="${DLC_DIR}/.download-urls"
        [ "$(( ${#DLC_IDS[@]} + ${#LEGACY_DLC[@]} ))" -gt 0 ] \
            && log "Serial covers $(( ${#DLC_IDS[@]} + ${#LEGACY_DLC[@]} )) DLC download(s)."
        for id in "${DLC_IDS[@]}"; do
            url=$(url_for "$id" "$DLC_CACHE") || { warn "DLC download ${id} could not be resolved (continuing)."; continue; }
            download "$url" "${DLC_DIR}/${url##*/}" "DLC ${url##*/}" \
                || { warn "DLC ${url##*/} failed (continuing)."; forget_url "$id" "$DLC_CACHE"; }
        done
        for url in "${LEGACY_DLC[@]}"; do
            download "$url" "${DLC_DIR}/${url##*/}" "DLC ${url##*/}" || warn "DLC ${url##*/} failed (continuing)."
        done
        ;;
esac

log "Download step complete."
