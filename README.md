# Nelko PL70e-BT on the network with CUPS in Docker

A Docker image that shares a USB-connected Nelko PL70e-BT thermal label
printer with the whole house: CUPS for the queue, Avahi for AirPrint and
network discovery, and a small TSPL driver that is compiled in the image.

## The printer

| | |
|---|---|
| Model | Nelko PL70e-BT (a rebadged iDPRT "IP-592" class printer) |
| USB ID | `09c6:0426`, USB printer class (07/01/02) |
| CUPS device URI | `usb:///PL70e-BT?serial=<serial>` |
| Language | TSPL, 203 dpi, direct thermal, 108 mm head |
| Driver | `filter/rastertotspl.c` + `ppd/nelko-pl70e-bt.ppd` (in this repo) |

Nelko publishes no Linux driver. The driver here turns each page into one
TSPL `BITMAP` command; no vendor code is in the image.

## Settings (environment variables)

| Variable | Default | Meaning |
|---|---|---|
| `CUPS_ADMIN_PASSWORD` | none, required | Password for the web admin. The container refuses to start without it. |
| `CUPS_ADMIN_USER` | `admin` | Web admin user name. |
| `LABEL_SIZE` | unset (PPD default, 4 x 6 in) | Default label size, a PPD `PageSize` name: `50x25mm` fits Nelko's "2 x 1 in" roll (which measures 50 x 25 mm), `w144h72` is a true 2 x 1 in, `w288h432` is 4 x 6 in. `Custom.WIDTHxHEIGHT` in points also works. |
| `QUEUE_DEFAULTS` | unset | Other default options, space separated, e.g. `ShiftX=P1 Darkness=10`. |
| `QUEUE_NAME` | `Nelko_PL70e-BT` | CUPS queue name. |
| `PRINTER_MATCH` | `PL70` | Text that picks the printer out of the USB devices CUPS finds. |
| `PRINTER_URI` | unset | Fixed device URI; turns off auto-detection. |
| `AVAHI` | `auto` | `auto`, `internal` or `off`; see Discovery below. |
| `CUPS_LOGLEVEL` | `warn` | Use `debug` to see the filter's messages in `docker logs`. |
| `TZ` | `UTC` | Time zone. |

`LABEL_SIZE` and `QUEUE_DEFAULTS` are applied when the queue is created and
again at every container start, so they win over changes made in the web
admin. Leave them unset to manage defaults in the web admin instead.

Driver options (web admin: Printers > the queue > Set Default Options, or
`lp -o Name=Value` for one job):

| Option | Choices |
|---|---|
| `PageSize` | 50x25 mm, 2x1, 2x1.25, 2x2, 2.25x1.25, 3x2, 4x2, 4x3, 4x4, 4x6 in, 100x150 mm, custom |
| `LabelType` | `Gap3` (default), `Gap2`, `Continuous`, `BlackMark` |
| `Darkness` | `Default`, `2` to `15` (default `8`) |
| `PrintSpeed` | `Default`, `2` to `6` in/sec (default `4`) |
| `Halftone` | `Threshold` (default; crisp text and barcodes), `Dither` (photos) |
| `Rotate` | `Off`, `On` (180 degrees) |
| `ShiftX`, `ShiftY` | `M4` to `P4` in 0.5 mm steps: move the image right / down |

## What is stored where

`/etc/cups` is the only volume. It holds the queue (`printers.conf`), its PPD
and default options, and the TLS certificate. `cupsd.conf` in it is rewritten
from the image at every start (set `CUPS_KEEP_CONF=1` to keep your own). Job
history is not kept across container re-creation.

## Unplugging, power-cycling, late power-on

- The container gets the whole `/dev/bus/usb` directory plus a cgroup rule
  for USB character devices (`c 189:* rmw`) instead of one `--device` node.
  A re-plugged printer gets a new device number; with a single `--device`
  mapping the container would lose it, with this it does not.
- The CUPS USB backend looks the printer up by its URI (model and serial)
  for every job, so nothing in the queue depends on the device number.
- The queue's error policy is `retry-job`: a job sent while the printer is
  off waits and is retried every 15 seconds instead of stopping the queue.
- If the printer is absent when the container first starts, the entrypoint
  keeps looking every 5 seconds and creates the queue when it appears.

## Running on Unraid

1. **Get the image onto the server.** Nothing is published to a registry.
   On the build machine: `docker save nelko-cups:latest -o nelko-cups.tar`.
   Copy the file to the server, then `docker load -i nelko-cups.tar`.
   (Or copy this repository to the server and `docker build -t nelko-cups .`)
2. **Plug the printer into the server** and check it is seen:
   `lsusb | grep 09c6` should show `09c6:0426`.
3. **Start it**, either with compose
   (`docker compose -f docker-compose.unraid.yml up -d`, with a `.env` like
   `.env.example` next to it), or with:

   ```sh
   docker run -d --name nelko-cups --restart unless-stopped \
     --network host \
     -e CUPS_ADMIN_PASSWORD='choose-one' \
     -e LABEL_SIZE=w288h432 \
     -e TZ=America/New_York \
     -v /mnt/user/appdata/nelko-cups:/etc/cups \
     -v /dev/bus/usb:/dev/bus/usb \
     -v /var/run/dbus:/run/dbus \
     --device-cgroup-rule='c 189:* rmw' \
     nelko-cups:latest
   ```

   In the Unraid "Add Container" form that is: Network Type `Host`; three
   Path mappings as above; the variables; and
   `--device-cgroup-rule='c 189:* rmw'` in Extra Parameters (Advanced View).

- **Network mode: host.** Discovery (mDNS) only works on the LAN itself.
- **Port:** 631/tcp on the server's address (IPP printing and the web admin).
  mDNS uses 5353/udp.
- **Volume:** `/mnt/user/appdata/nelko-cups` to `/etc/cups`.
- **Discovery:** Unraid runs its own Avahi. Mounting `/var/run/dbus` makes
  CUPS advertise through it. Without that mount the container starts its own
  Avahi, which conflicts with the host's on a host network; use `AVAHI=off`
  if you want no advertising at all.
- **Web admin:** `https://<server>:631/admin`, user `admin`, the password
  you set. The certificate is self-signed, so the browser warns once.
  Printing and the status pages are open to the local networks; everything
  under `/admin` and every change to queues needs the login.

## Adding the printer on clients

Replace `<server>` with the Unraid server's name or IP address. In every
print dialog pick the label size that is loaded and "fit to page".

- **iPhone / iPad:** in any app, Share > Print > Printer. It appears as
  "Nelko PL70e-BT Label Printer @ <server>" (AirPrint); nothing to install.
- **Mac:** System Settings > Printers & Scanners > Add Printer. Pick it in the
  Default tab and leave "Use" on AirPrint. Manually: IP tab, Address
  `<server>:631`, Protocol IPP, Queue `printers/Nelko_PL70e-BT`.
- **Android:** Settings > Connected devices > Connection preferences >
  Printing > Default Print Service; the printer is found on the same Wi-Fi.
  If it is not, install "Mopria Print Service" and add
  `ipp://<server>:631/printers/Nelko_PL70e-BT` by hand.
- **Windows:** Settings > Bluetooth & devices > Printers & scanners > Add
  device. If it is not listed: "Add manually" > "Select a shared printer by
  name" > `http://<server>:631/printers/Nelko_PL70e-BT`.

## Testing on Windows with Docker Desktop

Docker Desktop cannot see USB devices; `usbipd-win` forwards the printer into
the WSL2 VM that Docker runs in.

```powershell
usbipd list                                  # find the printer's BUSID (09c6:0426)
usbipd bind --busid <BUSID>                  # once, from an admin PowerShell
usbipd attach --wsl --busid <BUSID>          # after every plug-in or reboot
docker compose up -d --build                 # .env as in .env.example
```

`usbipd attach --wsl --auto-attach --busid <BUSID>` keeps re-attaching after
a re-plug for as long as it runs. While attached, Windows' own PL70e-BT
printer is offline; `usbipd detach --busid <BUSID>` gives it back.

On Docker Desktop the container is on a private network, so phones will not
discover it from here; the web admin and the queue are at
`http://localhost:631`.

Test labels from inside the container:

```sh
docker exec nelko-cups /opt/nelko/test/print-test.sh "hello"
docker exec nelko-cups sh -c '/opt/nelko/test/ruler-label.sh 144 72 A | lp -o ShiftX=0'
```

`print-test.sh` prints a border 1 mm inside the label edge, three lines of
text starting "TOP-LEFT", a ruler exactly 1 inch long and a solid square
bottom right. `ruler-label.sh` prints millimetre rulers numbered from the
left and top edges of the print area, for working out `ShiftX` / `ShiftY`.
