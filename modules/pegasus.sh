#!/usr/bin/env bash
# A provider has four small functions; the main workflow is device-independent.
provider_validate() {
    local key
    for key in "${!SOURCE_SETTINGS[@]}"; do
        case "$key" in TYPE|RECORDER_DEVICE|RECORDER_SERIAL) ;; *) die "Unknown Pegasus setting: $key"; return 1 ;; esac
    done
    RECORDER_DEVICE=${SOURCE_SETTINGS[RECORDER_DEVICE]:-}
    RECORDER_SERIAL=${SOURCE_SETTINGS[RECORDER_SERIAL]:-}
    [[ $RECORDER_DEVICE == /dev/disk/by-id/* && $RECORDER_DEVICE != *-part[0-9]* &&
       $RECORDER_SERIAL =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] ||
        { die "Pegasus needs a whole-disk by-id path and expected serial"; return 1; }
}
provider_target() { printf '%s\n' pegasus_harvester; }
provider_check() { identify_recorder && inspect_volumes; }
provider_collect() {
    local rc=0
    # Stage 1, collect: recorder -> local disk (needs no network).
    if provider_check; then
        # The deployment records (what the XML files are made from) are small and
        # independent of the waveform days: a problem there is reported, not fatal.
        [[ ${CLOUD_READY:-yes} != yes ]] || export_deployments || { log "WARNING: deployment records incomplete; retried next run"; rc=1; }
        harvest_cycle || rc=1
        rm -rf -- "$STATE_ROOT/soh-work"
    else
        rc=1
    fi
    # Stage 2, ship: everything waiting on disk -> Dropbox, also when the recorder
    # is missing or collection failed. It has its own time limit.
    unset COLLECTION_DEADLINE
    drain_pending || rc=1
    return "$rc"
}
