#!/usr/bin/env bash
# Make a ready-to-ship folder for ONE TELE station. Run it on YOUR computer (Mac or
# Linux), from this repository, never on the station.
#
#   ./make-station.sh cad4 "Mt Strathcona CAD4"   -> stations/cad4/   (the folder to ship)
#   ./make-station.sh --pack cad4 [--encrypt]      -> stations/cad4.zip (checked, zipped)
#
# Files that stay on your computer and are NOT in Git (see .gitignore):
#   PegasusHarvester-x.y.z.deb   the Nanometrics package, put next to this script
#   tele-defaults.conf           values shared by every unit (Gmail, Dropbox, Tailscale);
#                                created from tele-defaults.example.conf on the first run
#   stations/                    the generated folders (they contain passwords)
#
# Bash 3.2 compatible (macOS).
set -euo pipefail

REPO=$(cd "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
OUT="$REPO/stations"
DEFAULTS="$REPO/tele-defaults.conf"
SETUP_TMP=''

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

usage() {
    cat <<'EOF'
Usage:
  ./make-station.sh STATION [LOCATION] [--start-date YYYY-MM-DD]   make stations/STATION/
  ./make-station.sh --pack STATION [--encrypt]                     zip the finished folder

STATION   a short name for the station (for example cad4; lowercase letters,
          digits and hyphens). It selects the Dropbox folder. The computer is not
          renamed: it keeps its own name, login account and password.
LOCATION  a free label for where the unit stands, shown in every status email and in
          the installation report: put it in quotes, for example "Mt Strathcona CAD4"
          (up to 60 plain characters: letters, digits, space and . , _ - ( ) / only).
--start-date DATE   first UTC day to collect, for example 2026-11-01. Without it a new
          unit collects the last 30 days only.
The folder is built from the committed code of this checkout (git HEAD).
EOF
}

sha256() {
    if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi
}

# set_key FILE KEY VALUE: replace the active KEY= line, or append it. Values are
# passed through the environment so tokens containing / & \ or quotes are safe.
set_key() {
    local file=$1 key=$2 value=$3 tmp
    tmp=$(mktemp)
    K=$key V=$value awk '
        BEGIN { k = ENVIRON["K"]; v = ENVIRON["V"]; n = length(k) + 1 }
        substr($0, 1, n) == k "=" && !done { print k "=" v; done = 1; next }
        { print }
        END { if (!done) print k "=" v }
    ' "$file" >"$tmp"
    cat "$tmp" >"$file"
    rm -f "$tmp"
}

create_defaults() {
    [[ -f $REPO/tele-defaults.example.conf ]] || die 'tele-defaults.example.conf is missing: update this checkout (git pull)'
    cp "$REPO/tele-defaults.example.conf" "$DEFAULTS"
    printf 'Created %s from the example: fill in the shared values (Gmail, Dropbox, Tailscale) there once, then rerun.\n' "$DEFAULTS"
    exit 0
}

check_repo() {
    command -v git >/dev/null || die 'git is required on this computer (macOS: xcode-select --install)'
    git -C "$REPO" rev-parse --git-dir >/dev/null 2>&1 || die 'This script must stay inside the TELE repository checkout'
    [[ -f $REPO/credentials.example.txt && -x $REPO/scripts/make-bundle.sh ]] || die 'The bundle tools are missing: update this checkout (git pull)'
    if [[ -n $(git -C "$REPO" status --porcelain --untracked-files=no) ]]; then
        printf 'NOTE: uncommitted changes in this checkout are NOT in the folder (only committed code is).\n' >&2
    fi
    git -C "$REPO" fetch --quiet origin 2>/dev/null || true
    local behind
    behind=$(git -C "$REPO" rev-list --count HEAD..origin/main 2>/dev/null || echo 0)
    if [[ $behind != 0 ]]; then
        printf 'NOTE: this checkout is %s commit(s) behind GitHub. Run git pull first unless that is intended.\n' "$behind" >&2
    fi
}

find_deb() {
    local found count
    found=$(find "$REPO" -maxdepth 1 -type f -iname '*harvester*.deb' | LC_ALL=C sort)
    [[ -n $found ]] || die "No Nanometrics .deb found next to this script ($REPO); put it there (file name containing 'Harvester')."
    count=$(printf '%s\n' "$found" | wc -l | tr -d ' ')
    [[ $count == 1 ]] || die "More than one Harvester .deb next to this script; keep only the one to ship:
$found"
    printf '%s\n' "$found"
}

generate() {
    local station=$1 ref=$2 location=${3:-} start_date=${4:-} deb setup line key value
    [[ $station =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] ||
        die 'STATION: lowercase letters, digits and hyphens only (for example cad4)'
    [[ -f $DEFAULTS ]] || create_defaults
    deb=$(find_deb)
    check_repo

    setup=$(mktemp)
    SETUP_TMP=$setup
    trap 'rm -f "$SETUP_TMP"' EXIT
    git -C "$REPO" show "${ref}:credentials.example.txt" >"$setup"

    # Shared values first (only KEY=value lines), then the per-station values win.
    while IFS= read -r line || [[ -n $line ]]; do
        line=${line%$'\r'}
        [[ $line =~ ^[A-Za-z_][A-Za-z0-9_]*= ]] || continue
        key=${line%%=*}
        value=${line#*=}
        # Google shows the app password in groups of four; the file needs it joined.
        [[ $key != EMAIL_PASSWORD ]] || value=${value// /}
        # Obsolete keys: the computer keeps its name and account.
        case "$key" in COMPUTER_NAME|OPERATOR_USER|RENAME_FROM|RENAME_FROM_USER) continue ;; esac
        set_key "$setup" "$key" "$value"
    done <"$DEFAULTS"
    set_key "$setup" station "$station"
    set_key "$setup" AUTOLOGIN yes
    if [[ -n $location ]]; then
        local loc_re="^[A-Za-z0-9][-A-Za-z0-9 ._,()/']{0,59}\$"
        [[ $location =~ $loc_re && $location != *' ' ]] ||
            die 'LOCATION: up to 60 plain characters (letters, digits, space and . , _ - ( ) / only), in quotes'
        set_key "$setup" LOCATION "$location"
    fi
    if [[ -n $start_date ]]; then
        [[ $start_date =~ ^20[0-9]{2}-[0-9]{2}-[0-9]{2}$ && $(date -u -d "$start_date" +%F 2>/dev/null || date -u -j -f %F "$start_date" +%F 2>/dev/null) == "$start_date" ]] ||
            die '--start-date must be a real date like 2026-11-01'
        set_key "$setup" START_DATE "$start_date"
    fi
    if grep -qx 'ENABLE_VNC=no' "$setup"; then
        # No VNC means no VNC password to ask for.
        grep -v '^VNC_PASSWORD=' "$setup" >"$setup.tmp" || true
        cat "$setup.tmp" >"$setup"
        rm -f "$setup.tmp"
    fi

    "$REPO/scripts/make-bundle.sh" --dir-only --setup "$setup" --deb "$deb" \
        --name "$station" --out "$OUT" --ref "$ref"
    printf '\nNext: fill in what is listed above, then   ./make-station.sh --pack %s\n' "$station"
    printf 'Shared values (Gmail, Dropbox, Tailscale) belong in %s so you enter them once.\n' "$DEFAULTS"
}

pack() {
    local station=$1 encrypt=$2 dir="$OUT/$1" left deb want have zip
    [[ -d $dir && -f $dir/setup.conf && -f $dir/MANIFEST.sha256 ]] ||
        die "$dir is not a generated station folder (run ./make-station.sh $station first)"
    left=$(grep -nE '^[^#]*REPLACE_WITH' "$dir/setup.conf" | cut -d= -f1 || true)
    if [[ -n $left ]]; then
        printf 'Still to fill in %s/setup.conf (line: key):\n' "$dir" >&2
        printf '  %s\n' $left >&2
        die 'Fill these in (or comment optional lines with #), then pack again'
    fi
    deb=$(find "$dir" -maxdepth 1 -type f -name '*.deb')
    [[ -n $deb && $(printf '%s\n' "$deb" | wc -l | tr -d ' ') == 1 ]] || die 'Expected exactly one .deb in the folder'
    want=$(sed -n 's/^HARVESTER_SHA256=//p' "$dir/setup.conf" | tail -n 1 | tr -d '\r')
    have=$(sha256 "$deb"); have=${have%% *}
    [[ $want == "$have" ]] || die 'HARVESTER_SHA256 in setup.conf does not match the .deb in the folder'
    (cd "$dir" && grep -v ' \./setup.conf$' MANIFEST.sha256 | sha256_check) ||
        die 'The folder was modified after it was generated (code files differ from MANIFEST.sha256)'
    chmod 600 "$dir/setup.conf"
    zip="$OUT/$station.zip"
    rm -f "$zip" "$zip.gpg"
    (cd "$OUT" && zip -qrX "$zip" "$station")
    if [[ $encrypt == yes ]]; then
        command -v gpg >/dev/null || die 'gpg is not installed (macOS: brew install gnupg)'
        gpg --symmetric --cipher-algo AES256 --output "$zip.gpg" "$zip"
        rm -f "$zip"
        printf 'Ready: %s.gpg\nSend the passphrase by a DIFFERENT channel.\n' "$zip"
        printf 'Technician: gpg --decrypt %s.zip.gpg > %s.zip && unzip %s.zip\n' "$station" "$station" "$station"
    else
        printf 'Ready: %s\nIt contains passwords: send it only over a private channel (or use --encrypt).\n' "$zip"
    fi
}

sha256_check() {
    if command -v sha256sum >/dev/null; then sha256sum --check --quiet -
    else shasum -a 256 --check --quiet -; fi
}

main() {
    local station='' ref=HEAD mode=generate encrypt=no location='' start_date=''
    while (($#)); do
        case "$1" in
            --pack) mode=pack; shift ;;
            --encrypt) encrypt=yes; shift ;;
            --ref) [[ $# -ge 2 ]] || die 'Missing value for --ref'; ref=$2; shift 2 ;;
            --start-date) [[ $# -ge 2 ]] || die 'Missing value for --start-date'; start_date=$2; shift 2 ;;
            -h|--help) usage; exit 0 ;;
            -*) usage >&2; die "Unknown option: $1" ;;
            *) if [[ -z $station ]]; then station=$1; elif [[ -z $location ]]; then location=$1
               else die 'Too many arguments. The password argument was removed: ./make-station.sh STATION "Location in quotes"'; fi; shift ;;
        esac
    done
    [[ -n $station ]] || { usage >&2; exit 1; }
    if [[ $mode == pack ]]; then pack "$station" "$encrypt"; else generate "$station" "$ref" "$location" "$start_date"; fi
}

# Allow tests to source the functions without running anything.
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main "$@"; fi
