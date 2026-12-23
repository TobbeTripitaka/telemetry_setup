# TELE: remote seismic data collection

TELE collects data from seismic stations where power and internet access are
limited. It runs on an Ubuntu edge computer connected to a Nanometrics Pegasus
recorder and uses Starlink to upload data to Dropbox.

The BIOS wakes the computer, it harvests the recorder over USB, uploads the data to
Dropbox, sends a status email and switches off again. The recorder keeps recording
while the computer is off, so neither the computer nor Starlink runs all the time.

In order of importance:

1. **The computer always switches off** after a bounded time, even when the internet
   is poor, so the battery is not drained.
2. **All data reaches Dropbox sooner or later.** A day counts as done only when its
   files are verified in Dropbox; anything unfinished resumes at the next wake.
3. **It runs unattended and is maintainable:** one installer, one status email per
   run, and a settings file in Dropbox that the station reads at every wake.

The system has been running in Australia, and the Antarctic station has been
transmitting data since February 2026. This software version is still being tested
on hardware, so contact the author before using it at an unattended field site.

<img src="img/GRIT%20_Final.png" width="120" alt="GRIT project logo">

## What you get

The same seismic layout locally and in Dropbox. Paths are the ones written by the
Pegasus Harvester application, so network and station codes come from the recorder
and redeployments need no setting:

```text
Dropbox: <dropbox_root>/tele/<station>/            Local: /home/<account>/data/Nanometrics/
  config.txt                  (your instructions to this computer)
  Nanometrics/
    2024/Z9/DMT5/HHE.D/Z9.DMT5..HHE.D.2024.061      waveforms, one file per channel and UTC day
    logs/2024/Z9/DMT5/LOG.D/Z9.DMT5..LOG.D.2024.061 recorder log, one file per day
    soh/2024/Z9/DMT5/VCO.D/Z9.DMT5..VCO.D.2024.061  state of health, one folder per type
    Z9.DMT5_20231229T033647Z.json                    deployment record (see below)
  tele_logfiles/              run logs; harvest/ holds one receipt per day
```

The deployment record is what the recorder stored at deployment (network, station,
channels, sensors, position). The Harvester application turns it into a StationXML
file of the same name; the command line cannot, so the `.json` is kept instead and
can be converted later.

## How a run works

1. Wait (bounded) for the network, read the settings from Dropbox, check Starlink.
2. **Collect** (no network needed): find the recorder, save new deployment records and
   export every new UTC day (oldest first) to local disk with the native Harvester;
   state-of-health is read once and split by day.
3. **Ship**: upload what is waiting on disk, oldest first, and verify the hashes in
   Dropbox. A day is recorded as done only after that. Time left over is not needed:
   what is not shipped in time waits for the next wake.
4. **Report**: upload the run log and `uploaded.csv`, send the status email, optionally
   wait for a maintenance login, then power off through systemd.

Each stage has its own time limit, and the whole run has a hard limit
(`RUN_LIMIT_SECONDS`); an independent emergency timer also powers the computer off.
A new unit starts with the last 30 days only (`FIRST_RUN_DAYS`); older history is
fetched by setting `START_DATE` earlier.

### Adding another instrument

A module in `modules/` (see `modules/example.sh.disabled`) has four small functions;
its `provider_collect` puts finished days on disk. Shipping, logs, the receipt file and
the email are done by the same code for every module.

Facts about the recorder that shaped this (measured, see
[docs/DESIGN.md](docs/DESIGN.md)): state-of-health cannot be selected by time, so it
is read once per run and split by day; files are written without extension
(`-ext=0`) as the Harvester application does; a day window can also write a stub of
the neighbouring day, which is dropped; the same day exported twice has identical
samples but not always identical bytes.

## Quick start

| Who | Does what | Where |
|---|---|---|
| Project lead | Makes one folder per computer with the settings, passwords and the Harvester package | [Prepare a station](INSTALLATION.md#prepare-a-station) |
| Technician | Installs, tests one run, keeps the computer on for upgrades | [TECHNICIAN.md](TECHNICIAN.md) |
| Project lead | Sets the BIOS wake-up, tests the USB relay, switches field mode on | [BIOS wake-up and the USB relay](INSTALLATION.md#bios-wake-up-and-the-usb-relay) |

Field mode is switched on with `sudo tele-maintenance off` and takes effect at the next
start (`sudo systemctl reboot -i`). To keep a computer on for upgrades:
`sudo tele-maintenance on`.

## Repository

- `INSTALL.sh`: the one installer (packages, Harvester, rclone, Tailscale, services).
- `tele.sh` and `lib/`: the collector. `lib/harvest.sh` and `lib/upload.sh` hold the
  harvest and verified upload; `lib/deployments.sh` the deployment records.
- `make-station.sh`: makes the folder for one station (run on your computer, see
  [Prepare a station](INSTALLATION.md#prepare-a-station)); `tele-defaults.example.conf`
  is the template for the shared passwords (the real file is ignored by Git).
- `systemd/`: the service and the independent emergency timer. `scripts/`: bundle
  engine and `tele-maintenance`.
- `tests/`: `bash tests/run.sh` and `bash tests/installer.sh` run the offline suites
  (synthetic Harvester, local rclone); `docs/DESIGN.md` lists what only hardware can
  prove.
- [CHANGELOG.md](CHANGELOG.md), [SHIPPING.md](SHIPPING.md) (preparing Ubuntu
  computers), [docs/STARLINK.md](docs/STARLINK.md).

If you build a station or find something that can be improved, please get in touch
or open an issue. Software: `4.3.2`. Record the Git revision as well.
