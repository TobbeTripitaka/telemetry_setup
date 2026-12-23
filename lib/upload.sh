#!/usr/bin/env bash
# No rclone sync/delete/move. Only complete exports enter this upload path.
verify_remote() {
    local features
    features=$(cloud backend features "$REMOTE_DATA") || return 1
    jq -e '(.Hashes | index("dropbox") != null) and .Features.IsLocal != true' <<<"$features" >/dev/null
}

validate_paths() {
    local root=$1 file rel
    local -A names=()
    while IFS= read -r -d '' file; do
        [[ -f $file && ! -L $file ]] || return 1
        rel=${file#"$root/"}
        [[ $rel != *$'\n'* && $rel != *$'\r'* && $rel != *$'\t'* &&
           $rel != *\\* && $rel != -* ]] || return 1
        # Dropbox case-folds paths; never merge distinct native names silently.
        [[ -z ${names[${rel,,}]+yes} ]] || return 1
        names[${rel,,}]=1
    done < <(find "$root" -mindepth 1 ! -type d -print0)
}

validate_batch() {
    local batch=$1
    [[ -f $batch/READY && -d $batch/files && ! -L $batch && ! -L $batch/files ]] || return 1
    [[ ! -L $batch/READY && ! -L $batch/meta.json && ! -L $batch/dropbox.sum ]] || return 1
    # READY is generated locally but still treat corruption as data, not paths.
    [[ $(wc -l <"$batch/READY") == 2 ]] &&
        grep -Eq '^[a-f0-9]{64}  meta.json$' "$batch/READY" &&
        grep -Eq '^[a-f0-9]{64}  dropbox.sum$' "$batch/READY" || return 1
    (cd "$batch" && sha256sum -c READY >/dev/null) || return 1
    jq -e --arg r "$RECORDER_SERIAL" \
        '.schema==1 and .recorder==$r and (.day|test("^20[0-9]{2}-[0-9]{2}-[0-9]{2}$"))' \
        "$batch/meta.json" >/dev/null || return 1
    validate_paths "$batch/files" || return 1
    # Explicit Dropbox hash avoids size-only fallback on unsupported hash types.
    cloud check "$batch/dropbox.sum" "$batch/files" --checkfile Dropbox --one-way \
        >>"$LOG_FILE" 2>&1 || return 1
    # Detect extra local files added after the export was frozen.
    local count expected
    count=$(find "$batch/files" -type f -printf '.\n' | wc -l)
    expected=$(wc -l <"$batch/dropbox.sum")
    [[ $count == "$expected" ]]
}

count_file_kinds() {
    # "data 3, logs 5, soh 0, other 1": waveform files sit under a year folder,
    # logs under logs/, state-of-health under soh/; a 0 for soh is worth a look.
    local root=$1 data logs soh total
    total=$(find "$root" -type f | wc -l)
    data=$(find "$root" -type f -path "$root/[0-9][0-9][0-9][0-9]/*" | wc -l)
    logs=$(find "$root/logs" -type f 2>/dev/null | wc -l)
    soh=$(find "$root/soh" -type f 2>/dev/null | wc -l)
    printf 'data %s, logs %s, soh %s, other %s' "$data" "$logs" "$soh" "$((total - data - logs - soh))"
}

quarantine_batch() {
    local batch=$1 quarantine="$STATE_ROOT/quarantine" old
    mkdir -p -- "$quarantine" || return 0
    mv -T -- "$batch" "$quarantine/$(basename -- "$batch")-$RUN_ID" 2>/dev/null || rm -rf -- "$batch"
    # Keep only the newest few; this is a diagnostic aid, not an archive.
    while IFS= read -r old; do rm -rf -- "$old"; done < <(ls -1dt "$quarantine"/* 2>/dev/null | tail -n +6)
    return 0
}

ledger_add() {
    # One line per verified day in $LOG_ROOT/uploaded.csv (copied to Dropbox
    # tele_logfiles/ with the run logs): the plain record of what has been uploaded.
    local file=$LOG_ROOT/uploaded.csv kinds
    kinds=$(sed 's/, /;/g; s/ /=/g' <<<"$4")
    [[ -s $file ]] || echo 'verified_utc,day,files,mib,kinds,export_s,upload_s,verify_s,run' >"$file" || return 1
    printf '%s,%s,%s,%s,%s,%s,%s,%s,%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "$2" "$3" "$kinds" \
        "$5" "$6" "$7" "${RUN_ID:-}" >>"$file"
}

batch_is_sound() {
    # A damaged batch must never block this recorder for good: set it aside
    # (kept for inspection) so the day is exported again at the next run.
    validate_batch "$1" && return 0
    quarantine_batch "$1"
    die "Pending batch failed its integrity check and was set aside; the day will be exported again: $1"
    return 1
}

upload_batch() {
    # One day on its own (used for forced re-uploads and when a group did not finish).
    local batch=$1 day force t_up t_check
    local -a flags=(--checksum)
    batch_is_sound "$batch" || return 1
    day=$(jq -r .day "$batch/meta.json")
    force=$(jq -r .force "$batch/meta.json")
    [[ $force != yes ]] || flags=(--ignore-times)
    if [[ ! -s $batch/dropbox.sum ]]; then
        acknowledge_batch "$batch" 0 0
        return
    fi
    log "Uploading/verifying $day force=$force"
    t_up=$SECONDS
    cloud copy "$batch/files" "$REMOTE_DATA" --no-traverse "${flags[@]}" \
        >>"$LOG_FILE" 2>&1 || return 1
    t_check=$SECONDS
    cloud check "$batch/dropbox.sum" "$REMOTE_DATA" --checkfile Dropbox --one-way \
        >>"$LOG_FILE" 2>&1 || return 1
    acknowledge_batch "$batch" $((t_check - t_up)) $((SECONDS - t_check))
}

acknowledge_batch() {
    # Only ever called after Dropbox has verified the batch (or the day is empty).
    local batch=$1 upload_s=$2 verify_s=$3 day temp files_count size_bytes export_s kinds
    local receipts=$LOG_ROOT/.receipts-outbox
    day=$(jq -r .day "$batch/meta.json")
    export_s=$(jq -r '.export_s // 0' "$batch/meta.json")
    # An acknowledgment belongs to the destination actually verified, not just a day.
    jq --arg destination "$REMOTE_DATA" '.destination=$destination' \
        "$batch/meta.json" >"$batch/receipt.json" || return 1
    if [[ ! -s $batch/dropbox.sum ]]; then
        log "Nothing to upload for $day (the recorder holds no files for this day)"
    else
        # Receipts wait in a local outbox and are sent once at the end of the run.
        mkdir -p "$receipts" || return 1
        cp -- "$batch/receipt.json" "$receipts/$day.json" || return 1
        cp -- "$batch/dropbox.sum" "$receipts/$day.dropbox.sum" || return 1
        [[ ! -f $batch/harvest.log ]] || cp -- "$batch/harvest.log" "$receipts/$day.harvest.log" || return 1
    fi
    # The acknowledgment is the LAST correctness-changing action.
    temp=$(mktemp "$VERIFIED/.$day.XXXXXX") || return 1
    cp -- "$batch/receipt.json" "$temp" || return 1
    atomic_install "$temp" "$VERIFIED/$day.json" || return 1
    files_count=$(find "$batch/files" -type f | wc -l)
    size_bytes=$(du -sb "$batch/files" | cut -f1)
    kinds=$(count_file_kinds "$batch/files")
    log "Verified in Dropbox: $day ($kinds; $((size_bytes / 1048576)) MiB; export ${export_s} s, upload ${upload_s} s, verify ${verify_s} s)"
    ledger_add "$day" "$files_count" "$((size_bytes / 1048576))" "$kinds" \
        "$export_s" "$upload_s" "$verify_s" || true
    retain_or_remove_batch "$batch" || return 1
}

upload_group() {
    # Several days in ONE transfer and ONE check, so that all parallel streams stay
    # busy (a single day has only about three large files). $1 = time limit in seconds,
    # then the batch folders. Returns 1 if anything is left for the day-by-day path.
    local limit=$1 stage="$SPOOL/.ship" batch rc=0 n bytes t_up t_check up_s check_s
    shift
    local -a group=()
    rm -rf -- "$stage" && mkdir -p "$stage/files" || return 1
    : >"$stage/dropbox.sum"
    for batch in "$@"; do
        batch_is_sound "$batch" || { rc=1; continue; }
        if [[ $(jq -r .force "$batch/meta.json") == yes ]]; then rc=1; continue; fi
        if [[ ! -s $batch/dropbox.sum ]]; then acknowledge_batch "$batch" 0 0 || rc=1; continue; fi
        cp -al -- "$batch/files/." "$stage/files/" || { rc=1; continue; }
        cat "$batch/dropbox.sum" >>"$stage/dropbox.sum" || return 1
        group+=("$batch")
    done
    n=${#group[@]}
    if ((n > 0)); then
        bytes=$(du -sb "$stage/files" | cut -f1)
        log "Uploading $n day(s) in one transfer, $((bytes / 1048576)) MiB"
        t_up=$SECONDS
        # The per-call network timeout is for small operations: a whole group may
        # take as long as the remaining upload time.
        if (NETWORK_TIMEOUT_SECONDS=$limit
            cloud copy "$stage/files" "$REMOTE_DATA" --no-traverse --checksum) >>"$LOG_FILE" 2>&1 &&
           t_check=$SECONDS &&
           cloud check "$stage/dropbox.sum" "$REMOTE_DATA" --checkfile Dropbox --one-way >>"$LOG_FILE" 2>&1; then
            up_s=$((t_check - t_up)) check_s=$((SECONDS - t_check))
            log "Transfer speed: $((bytes / 1048576)) MiB in ${up_s} s = $(awk -v b="$bytes" -v s="$up_s" 'BEGIN { printf "%.2f", b / 1048576 / (s > 0 ? s : 1) }') MiB/s; check ${check_s} s"
            rm -rf -- "$stage"
            for batch in "${group[@]}"; do
                acknowledge_batch "$batch" $((up_s / n)) $((check_s / n)) || rc=1
            done
        else
            log "The group transfer did not finish; continuing day by day (files already there are skipped)"
            rc=1
        fi
    fi
    rm -rf -- "$stage"
    return "$rc"
}

retain_or_remove_batch() {
    # Deletion is limited to exact immediate children of the private spool.
    local batch=$1
    [[ $(dirname -- "$batch") == "$SPOOL" && ! -L $batch &&
       $(basename -- "$batch") =~ ^20[0-9]{2}-[0-9]{2}-[0-9]{2}$ ]] || return 1
    if [[ ${LOCAL_DATA:-keep} == keep ]]; then
        # The local copy has the same seismic layout as Dropbox: LOCAL_ARCHIVE
        # (/home/<user>/data/Nanometrics) holds the merged tree of every day.
        mkdir -p -- "$LOCAL_ARCHIVE" || return 1
        chown -R --reference="$LOCAL_ARCHIVE" -- "$batch/files" 2>/dev/null || true
        cp -a -- "$batch/files/." "$LOCAL_ARCHIVE/" || return 1
        sync -f "$LOCAL_ARCHIVE" || return 1
    fi
    rm -rf -- "$batch"
}

prune_archive() {
    # Remove the oldest local days (already verified in Dropbox) until $1 MiB is free.
    local target=$1 y j day free
    [[ -d $LOCAL_ARCHIVE && ! -L $LOCAL_ARCHIVE ]] || return 0
    while read -r y j; do
        free=$(free_mib) || return 0
        (( free < target )) || return 0
        day=$(date -u -d "$y-01-01 +$((10#$j - 1)) days" +%F 2>/dev/null) || continue
        [[ -f $VERIFIED/$day.json ]] || continue
        log "Local storage low (${free} MiB free): removing the verified local copy of $day (it remains in Dropbox)"
        find "$LOCAL_ARCHIVE" -type f -name "*.$y.$j" -delete
    done < <(find "$LOCAL_ARCHIVE" -type f -printf '%f\n' |
        sed -nE 's/.*\.([0-9]{4})\.([0-9]{3})$/\1 \2/p' | sort -u)
    free=$(free_mib) || return 0
    (( free >= target )) ||
        log "WARNING: local storage still low (${free} MiB free) and no verified local copies remain to remove"
}

wait_for_dropbox() {
    # Wait (bounded) for the connection to come back after a failed transfer.
    local limit=$1 started
    started=$(uptime_seconds)
    while (( $(uptime_seconds) - started < limit )); do
        # The collection and run deadlines still apply: stop at once when spent.
        source_timeout 1 true || return 1
        if verify_remote >/dev/null 2>&1; then return 0; fi
        sleep 15
    done
    return 1
}

upload_with_retry() {
    # A flapping link (Starlink dropping for minutes) must not end the whole run:
    # on a failed transfer, wait for Dropbox to return and try again. Files that
    # already arrived are skipped by their hash, so each attempt only finishes the rest.
    local batch=$1 attempt max=${UPLOAD_ATTEMPTS:-3}
    for ((attempt = 1; attempt <= max; attempt++)); do
        if upload_batch "$batch"; then return 0; fi
        [[ -d $batch ]] || return 1    # set aside as damaged: nothing to retry
        ((attempt < max)) || break
        log "Upload of $(basename -- "$batch") failed (attempt $attempt of $max); waiting for the connection"
        wait_for_dropbox 240 || { log "The connection did not return in time"; return 1; }
        log "Connection is back; retrying $(basename -- "$batch")"
    done
    return 1
}

drain_pending() {
    # The ship stage: oldest day first, in groups of SHIP_GROUP_DAYS days, within
    # UPLOAD_BUDGET_SECONDS. What is left stays on disk and is shipped next run.
    local batch name deadline floor='' held=0 i left
    local -a waiting=() group=()
    [[ -z ${START_DATE:-} || ${HARVEST_MODE:-incremental} == range ]] || floor=$START_DATE
    while IFS= read -r -d '' batch; do
        name=$(basename -- "$batch")
        if [[ -n $floor && $name < $floor ]]; then held=$((held + 1)); continue; fi
        waiting+=("$batch")
    done < <(find "$SPOOL" -mindepth 1 -maxdepth 1 -type d -name '20??-??-??' -print0 | sort -z)
    ((held == 0)) || log "$held collected day(s) before START_DATE=$floor are kept on disk and not uploaded"
    if ((${#waiting[@]} > 0)) && [[ ${CLOUD_READY:-yes} != yes ]]; then
        if verify_remote >>"$LOG_FILE" 2>&1; then CLOUD_READY=yes; else
            log "Dropbox not reachable: ${#waiting[@]} day(s) wait on disk for the next run"
            return 1
        fi
    fi
    deadline=$(( $(uptime_seconds) + ${UPLOAD_BUDGET_SECONDS:-3600} ))
    ((${#waiting[@]} == 0)) || log "Shipping ${#waiting[@]} day(s) to Dropbox (at most ${UPLOAD_BUDGET_SECONDS:-3600} s)"
    for ((i = 0; i < ${#waiting[@]}; i += ${SHIP_GROUP_DAYS:-8})); do
        group=("${waiting[@]:i:${SHIP_GROUP_DAYS:-8}}")
        left=$(( deadline - $(uptime_seconds) ))
        if (( left <= 0 )); then
            log "Upload time used up: $(( ${#waiting[@]} - i )) day(s) wait on disk for the next run"
            return 1
        fi
        upload_group "$left" "${group[@]}" && continue
        for batch in "${group[@]}"; do
            [[ -d $batch ]] || continue
            if (( $(uptime_seconds) >= deadline )); then
                log "Upload time used up: the remaining days wait on disk for the next run"
                return 1
            fi
            upload_with_retry "$batch" || return 1
        done
    done
    rm -rf -- "$SPOOL/.ship"
    # Scratch from an interrupted export is not a recoverable ready batch.
    # Preserve its diagnostic log but reclaim space; no acknowledgment was written.
    # Completed pending batches above are NEVER subject to this cleanup.
    while IFS= read -r -d '' batch; do
        name=$(basename -- "$batch")
        [[ $name =~ ^\.partial-20[0-9]{2}-[0-9]{2}-[0-9]{2}\.[A-Za-z0-9]{6}$ ]] || continue
        if [[ -f $batch/harvest.log && ! -L $batch/harvest.log ]]; then
            cp -- "$batch/harvest.log" "$LOG_ROOT/$RUN_ID-$name.log" || return 1
        fi
        log "Discarding incomplete scratch $name; its day remains unverified and will be re-harvested"
        rm -rf -- "$batch"
    done < <(find "$SPOOL" -mindepth 1 -maxdepth 1 -type d -name '.partial-*' -print0)
}
