# TELE installation and operation guide

This guide is for the project lead. The technician uses [TECHNICIAN.md](TECHNICIAN.md).
Every command block says where it runs.

## Contents

- [Prepare a station](#prepare-a-station)
- [What the installer does](#what-the-installer-does)
- [Settings in Dropbox](#settings-in-dropbox)
- [Field mode and keeping a computer on](#field-mode-and-keeping-a-computer-on)
- [Checking a station](#checking-a-station)
- [BIOS wake-up and the USB relay](#bios-wake-up-and-the-usb-relay)
- [Troubleshooting](#troubleshooting)

## Prepare a station

One folder per computer, made on your own computer (Mac or Linux), never on the
station. Passwords and the Harvester package stay out of Git (`.gitignore`).

Once:
1. Put the Nanometrics package (`PegasusHarvester-x.y.z.deb`) next to `make-station.sh`.
2. Run `./make-station.sh cad4` once: it creates `tele-defaults.conf` from
   `tele-defaults.example.conf`. Fill in Gmail, Dropbox and Tailscale there (the file
   explains how to get each value).

For every station:

```bash
# Run on: YOUR computer, in the repository checkout (no sudo).
git pull
./make-station.sh cad4 "Mt Strathcona CAD4"
```

`cad4` selects the Dropbox folder `tele/cad4/`; the computer keeps its own name, account
and password. The quoted location is a free label for emails. The folder
`stations/cad4/` is built from the committed code (the script says if you are behind
GitHub). Add `--start-date 2026-11-01` to reach further back than the default 30 days.
Open `stations/cad4/setup.conf` and fill in anything the script lists, then:

```bash
# Run on: YOUR computer.
./make-station.sh --pack cad4 --encrypt
```

Send `stations/cad4.zip.gpg` to the technician and the passphrase by another channel,
or copy the folder `stations/cad4/` by USB stick. `credentials.example.txt` lists every
possible setting.

## What the installer does

`sudo bash INSTALL.sh` runs unattended and can be repeated. In order:

1. Checks the setup file and the internet connection.
2. Installs packages, the Nanometrics Harvester (checksum verified), rclone, mosh
   and Tailscale; turns automatic updates off.
3. Sets automatic login without a password, UTC, backup DNS servers, and creates `/home/<account>/data/Nanometrics`.
4. Installs TELE to `/opt/tele/current` with its settings in `/etc/tele`, the
   systemd service, the emergency timer and the `tele-maintenance` command.
5. Tests the Dropbox upload and the email, writes `INSTALL-REPORT.txt` and restarts
   the computer one minute later. It does not switch on field mode.

Switch field mode on afterwards with `sudo tele-maintenance off`; see
[Field mode and keeping a computer on](#field-mode-and-keeping-a-computer-on).

## Settings in Dropbox

The station reads `tele/<station>/config.txt` at every wake. Useful keys:

| Key | Meaning |
|---|---|
| `EXECUTE` | `ssh` waits for a maintenance login after the run; `auto` powers off at once |
| `MAINTENANCE_IDLE_SECONDS` | how long that wait lasts without a login (default 600) |
| `RUN_LIMIT_SECONDS` | hard limit of one run since boot (default 7200) |
| `HARVEST_BUDGET_SECONDS` | time for collecting (exporting to local disk) (default 1800) |
| `UPLOAD_BUDGET_SECONDS` | time for uploading what is on disk (default 3600) |
| `UPLOAD_TRANSFERS` | parallel uploads to Dropbox, 1 to 32 (default 8) |
| `COLLECT_MAX_DAYS` | most days collected per run (default 60) |
| `FIRST_RUN_DAYS` | a new unit collects only this many recent days (default 30; 0 = all) |
| `NETWORK_WAIT_SECONDS` | how long to wait for Starlink and Dropbox (default 1200) |
| `START_DATE` | first UTC day to collect; overrides `FIRST_RUN_DAYS` and can reach further back |
| `LOCAL_DATA` | `keep` the local copy (oldest verified days are removed only when disk space is low) or `clean` it after upload |
| `HARVEST_MODE` | `incremental` (default), `reconcile` (resumable full scan, needs `REQUEST_ID`), `reupload` (new `REQUEST_ID`), `range` (`FROM_DATE`, `TO_DATE`) |

To fetch days again, for example to add state-of-health to days already uploaded,
change the `HARVEST_MODE` line (keep only one) and add the other three. `TO_DATE` is
the first day NOT fetched. Set it back to `incremental` afterwards.

```text
HARVEST_MODE=range
REQUEST_ID=soh-1
FROM_DATE=2025-01-01
TO_DATE=2025-02-01
```

## Field mode and keeping a computer on

Field mode means: after every run systemd powers the computer off, and an
independent timer does the same four hours after boot (`EMERGENCY_SECONDS`) even if
the collector hangs. Both act only while `/etc/tele/FIELD_ENABLED` exists.

| You want | Run on the station computer |
|---|---|
| Field mode on (from the next start) | `sudo tele-maintenance off` |
| Start a field run now | `sudo systemctl reboot -i` |
| Shut down until the next BIOS wake-up | `sudo systemctl poweroff -i` |
| Stay on; field mode off | `sudo tele-maintenance on` |
| See which mode is set | `sudo tele-maintenance status` |

"maintenance off" means field mode on. You never type `tele.sh --field`: only the
system service runs it. For a first test set `EXECUTE=ssh` in the Dropbox
`config.txt`, which leaves 10 minutes to log in before power-off.

`-i` matters: the automatic desktop login blocks a plain `sudo reboot` or
`sudo poweroff` on Ubuntu 26.04. TELE's own power-off uses `-i` for the same reason.

To run the installer again on a computer in field mode, run
`sudo tele-maintenance on` first. The four-hour limit is a shutdown request, not a
physical power cut: a frozen kernel or firmware is not covered.

## Checking a station

```bash
# Run on: the station computer.
sudo /opt/tele/current/tele.sh --status    # folders, days done, pending, mode
sudo /opt/tele/current/tele.sh --check     # settings and connections, no harvest
sudo /opt/tele/current/tele.sh --once      # one real run, does not power off
```

Per-day line in the run log: `Verified in Dropbox: 2024-03-01 (data 3, logs 1, soh 28, other 0;
40 MiB; export 2 s, upload 25 s, verify 3 s)`. `soh 0` is normal for days before the recorder's SOH volume starts.
Logs are in `/var/log/tele/<station>/` and in Dropbox `tele_logfiles/`; one receipt
per day (`json`, `dropbox.sum`, `harvest.log`) is in `tele_logfiles/harvest/`.
`uploaded.csv` (same two places) has one line per verified day: the record of what has
been uploaded, with files, MiB and the export, upload and verify seconds.

## BIOS wake-up and the USB relay

Starlink is switched by a solid-state relay that follows the computer's USB 5 V; there
is no software relay command, so what the USB port does after shutdown matters.

- **Relay port:** on the Shuttle SPCEL03 the USB 2 port kept supplying power after
  shutdown; a USB 3 port released the relay. Test the actual port on every computer:
  run, shut down fully (not suspend, DC supply connected), wait a minute and confirm
  that the relay released and Starlink lost power. Label the working port.
- **BIOS:** press F2 at start, enable the RTC alarm wake-up (weekly schedule) and
  check the ignition-key setting if a switch is used. Record the firmware version.
  Check whether the RTC alarm is UTC. Restart-after-power-return is a separate
  setting; test both if the station depends on both.
- **Wake test:** set a short interval, shut down normally and watch the next power-on.
  Do not leave a battery-powered unit unattended before the relay release and the
  next scheduled wake have both been seen.
- **Not yet proven on hardware in this version:** BIOS wake in UTC and the physical
  relay cutoff.

## Troubleshooting

- **Typing freezes over SSH on Starlink:** use `mosh <account>@<tailscale address>`.
  Log in as the technician account that ran the installer.
- **Uploads are slow or partial:** read the run log. Complete days stay on the
  computer and resume at the next run; they are never marked done before Dropbox
  verification. Check the Starlink dish view and `docs/STARLINK.md`.
- **No state-of-health for old days:** the recorder's SOH volume starts later than its
  waveform volume (for the test recorder, 5 February 2024).
- **The computer powered off when you wanted it on:** see
  [Field mode and keeping a computer on](#field-mode-and-keeping-a-computer-on); log
  in within four hours of boot and run `sudo tele-maintenance on`.
