#!/usr/bin/env bash
# Shared primitives. Logs go to stderr, never to command-substitution results.
log() {
    local message
    message="$(date -u +%FT%TZ) $*"
    printf '%s\n' "$message" >&2
    if [[ -n ${LOG_FILE:-} ]]; then
        printf '%s\n' "$message" >>"$LOG_FILE" || true
    fi
}
die() { log "ERROR: $*"; return 1; }
uptime_seconds() { local value rest; read -r value rest </proc/uptime; printf '%s\n' "${value%%.*}"; }

atomic_install() {
    # Source must be complete and on the same filesystem as the destination.
    local src=$1 dst=$2
    sync -f "$src" || return 1
    mv -fT -- "$src" "$dst" || return 1
    sync -f "$(dirname -- "$dst")"
}

check_private_file() {
    local file=$1 mode owner
    [[ -f $file && ! -L $file ]] || return 1
    mode=$(stat -c %a -- "$file") || return 1
    owner=$(stat -c %u -- "$file") || return 1
    [[ $owner == "$EUID" ]] && (( (8#$mode & 077) == 0 ))
}

set_station_paths() {
    valid_station "${STATION_NAME:-}" ||
        { die "Refusing to build paths without a valid station label"; return 1; }
    STATE_ROOT="/var/lib/tele/$STATION_NAME"
    SPOOL="$STATE_ROOT/pending"
    VERIFIED="$STATE_ROOT/verified"
    LOG_ROOT="/var/log/tele/$STATION_NAME"
    local prefix=$DROPBOX_ROOT
    [[ -z $prefix || $prefix == / ]] || prefix="$prefix/"
    REMOTE_BASE="$RCLONE_REMOTE:${prefix}tele/$STATION_NAME"
    REMOTE_DATA="$REMOTE_BASE/Nanometrics"
}

ensure_dirs() {
    # Every local folder is created up front, so a missing directory can never
    # be the reason a run stops. mkdir -p is idempotent.
    mkdir -p -- "$STATE_ROOT" "$SPOOL" "$VERIFIED" "$LOG_ROOT" "$LOCAL_ARCHIVE" || return 1
}

free_mib() {
    local kb
    kb=$(df -Pk "$STATE_ROOT" | awk 'NR==2 {print $4}') || return 1
    [[ $kb =~ ^[0-9]+$ ]] || return 1
    printf '%s\n' $((kb / 1024))
}

check_local_storage() {
    # Warn early. In keep mode, make room by removing the OLDEST verified local
    # copies (they are already in Dropbox) rather than stopping collection.
    local free
    free=$(free_mib) || { log "WARNING: cannot read free local disk space"; return 0; }
    if (( free < MIN_FREE_MIB * 4 )); then
        log "WARNING: local storage is getting low: ${free} MiB free (collection stops below ${MIN_FREE_MIB} MiB)"
    fi
    if [[ ${LOCAL_DATA:-keep} == keep ]] && (( free < MIN_FREE_MIB * 2 )); then
        prune_archive $((MIN_FREE_MIB * 2))
    fi
    return 0
}

init_workspace() {
    set_station_paths || return 1
    ensure_dirs || return 1
    RUN_ID="$(date -u +%Y%m%dT%H%M%SZ)-$$"
    LOG_FILE="$LOG_ROOT/$RUN_ID.log"
    touch "$LOG_FILE" || return 1
}

check_dependencies() {
    local cmd
    for cmd in jq rclone timeout flock lsblk readlink findmnt sha256sum date sync curl ss ps; do
        command -v "$cmd" >/dev/null || { die "Missing dependency: $cmd"; return 1; }
    done
    check_private_file "$RCLONE_CONFIG" || { die "Unsafe/missing rclone config"; return 1; }
    export RCLONE_CONFIG
}

disk_has_reserve() {
    local available
    available=$(df -Pk "$STATE_ROOT" | awk 'NR==2 {print $4}') || return 1
    [[ $available =~ ^[0-9]+$ ]] && (( available >= MIN_FREE_MIB * 1024 ))
}

# All network operations are bounded. Never echo a credential-bearing command.
# The Nanometrics command-line tool does not use 0 for success. Measured on a
# working recorder: version, digitizer-info and volume-info exit 1; a missing
# device or volume exits 255. So 0 and 1 mean "the command ran" and anything else
# (255, timeout 124/137, signals) is a failure. Whether it SUCCEEDED is always
# decided from its report text as well; the exit status alone is never enough.
harvester_exit_ok() { (( $1 == 0 || $1 == 1 )); }

harvester_report_ok() {
    # False if the report contains a known error marker.
    ! grep -Eq "<<<ERROR|status[ =]+(FAILED|ERROR|ABORTED)|is not a PSF library|doesn't exist" "$1"
}

source_timeout() {
    local seconds=$1 remaining
    shift
    if [[ -n ${COLLECTION_DEADLINE:-} ]]; then
        remaining=$((COLLECTION_DEADLINE - $(uptime_seconds)))
        ((remaining > 0)) || return 124
        ((seconds <= remaining)) || seconds=$remaining
    fi
    # Overall limit of a field run (seconds since boot, like the emergency timer):
    # past it every network or harvester call fails at once, so a run on a patchy
    # connection wraps up (log, email, power off) instead of draining the battery.
    if [[ -n ${RUN_DEADLINE:-} ]]; then
        remaining=$((RUN_DEADLINE - $(uptime_seconds)))
        ((remaining > 0)) || return 124
        ((seconds <= remaining)) || seconds=$remaining
    fi
    timeout --signal=TERM --kill-after=10 "$seconds" "$@"
}

cloud() {
    # --disable-http2: with HTTP/2 every transfer shares one TCP connection to Dropbox,
    # which was measured at 0.4 MiB/s on Starlink (24 Mbit/s upload) whatever the number of
    # transfers; separate connections gave 1.6 MiB/s with 8 transfers.
    source_timeout "$NETWORK_TIMEOUT_SECONDS" \
        rclone "$@" --contimeout 15s --timeout 45s --retries 2 \
        --low-level-retries 3 --transfers "${UPLOAD_TRANSFERS:-8}" --checkers 8 \
        --dropbox-batch-mode sync --disable-http2
}
