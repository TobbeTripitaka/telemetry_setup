# Technician guide

One page. Everything here is typed on the station computer, in a terminal.
The folder you were given contains passwords (`setup.conf`). Do not email or share it.

## 1. Install

1. Copy the whole folder to the Desktop of the computer (unzip it first if needed).
2. Plug in the Pegasus recorder (USB) and a network cable with internet.
3. Open a terminal in the folder (right-click, Open in Terminal) and run:

```bash
# Run on: the station computer, in the unzipped folder.
sudo bash INSTALL.sh
```

It takes 10 to 30 minutes and prints what it does. It does not switch on field
operation and does not power the computer off. If it stops with an ERROR, fix what
it says and run the same command again; repeating is safe. Send the ERROR line to
the project lead if you cannot fix it.

When it says `Installed TELE revision`, the computer restarts by itself after one
minute (cancel with `sudo systemctl stop tele-install-reboot.timer`). A short
report, `INSTALL-REPORT.txt`, is left in the folder: send it to the project lead.

## 2. Test one run

After the restart, with the recorder and the internet connected:

```bash
# Run on: the station computer. Takes a few minutes; does not power off.
sudo /opt/tele/current/tele.sh --once
```

It collects what the recorder holds, uploads and verifies it in Dropbox, and sends
the status email. Check that the email arrived and that Dropbox has a `Nanometrics`
folder for this computer. `sudo /opt/tele/current/tele.sh --status` shows the
folders and the days done.

## 3. Switch on field mode

Only when the project lead says so. In field mode the computer runs once after each
start and then powers off. No reinstall is needed:

```bash
# Run on: the station computer.
sudo tele-maintenance off       # "maintenance off" = field mode ON
sudo tele-maintenance status    # must say ARMED
```

Nothing happens yet: field mode starts at the next start of the computer.

## 4. Test field mode once

1. In Dropbox, open `tele/<station>/config.txt` and set the existing line to
   `EXECUTE=ssh`. After the run the computer then waits 10 minutes for a login before
   it powers off.
2. Restart:

```bash
# Run on: the station computer.
sudo systemctl reboot -i
```

3. Watch: the computer starts, runs, sends the email and powers off by itself. To keep
   it on, run `sudo tele-maintenance on` before it powers off.

## 5. Deploy

Set the BIOS wake-up and test the USB relay as described in
[INSTALLATION.md](INSTALLATION.md#bios-wake-up-and-the-usb-relay). Set `EXECUTE` in
`config.txt` back to `auto` (or keep `ssh` if you want a maintenance login after each
run). Then:

```bash
# Run on: the station computer.
sudo tele-maintenance off
sudo systemctl poweroff -i
```

## 6. Get back in (upgrades, checks)

Start the computer with the power button, open a terminal (or log in with
`ssh <account>@<tailscale address>`) and run at once:

```bash
# Run on: the station computer.
sudo tele-maintenance on
```

It then stays on until you shut it down, also if a run is in progress. When you are
done, go back to step 5.

Use `sudo systemctl reboot -i` and `sudo systemctl poweroff -i`. A plain `sudo reboot`
or `sudo poweroff` is refused while the desktop is logged in.

## 7. Afterwards

When the installation has been accepted, delete the folder (it holds passwords):

```bash
# Run on: the station computer.
sudo rm -rf ~/Desktop/FOLDER_NAME
```
