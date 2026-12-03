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

iPhone workaround: current CUPS (2.4.20, and Debian's security updates that
backport it) refuses any request whose language tag contains capital
letters, and iOS sends `en-US`, so an iPhone can see the printer but not
select it. `filter/langcase.c` is loaded into cupsd and makes that single
check ignore case; the check itself still runs.

## Settings (environment variables)

| Variable | Default | Meaning |
|---|---|---|
| `CUPS_ADMIN_PASSWORD` | none, required | Password for the web admin. The container refuses to start without it. |
| `CUPS_ADMIN_USER` | `admin` | Web admin user name. |
| `QUEUES` | unset | One queue per label roll, all on the same printer: `Name,PageSize[,Option=Choice ...]` entries separated by `;`. Example: `Nelko_2x1,50x25mm,ShiftX=P0.25;Nelko_4x6,w288h432,ShiftX=P0.25 ShiftY=M0.75`. The first is the default queue. |
| `QUEUE_ALL_SIZES` | `0` | A queue that names a label size offers only that size to clients, so a phone cannot pick another (iOS prefers 4 x 6 whenever it is offered). `1` makes every queue offer the full list again. |
| `QUEUE_NAME`, `LABEL_SIZE`, `QUEUE_DEFAULTS` | `Nelko_PL70e-BT`, unset, unset | Used only without `QUEUES`: a single queue, its default label size and its other default options. |
| `PRINTER_MATCH` | `PL70` | Text that picks the printer out of the USB devices CUPS finds. |
| `PRINTER_USB_ID` | `09c6:0426` | USB vendor:product ID, used only for the "printer not found" messages in the log. |
| `PRINTER_URI` | unset | Fixed device URI; turns off auto-detection. |
| `AVAHI_HOSTNAME` | the container's host name | Name the printers are announced under (`<name>.local`, and "Nelko 2x1 @ <name>" on clients). Only when Avahi runs in the container. |
| `AVAHI_IPV6` | `no` | `yes` also announces over IPv6. Off by default because it can send Avahi into a renaming loop on networks that echo mDNS, after which clients see the printers but cannot select them. |
| `CUPS_ALLOW` | `@LOCAL` | Who may print: space separated list of `@LOCAL` (the container's own subnets), addresses, networks such as `192.168.20.0/24`, or `all`. Add the other network here when phones or computers are on a different VLAN from the container. |
| `CUPS_ADMIN_ALLOW` | `@LOCAL` | Who may reach the web admin pages (the login is still required). Same format. |
| `AVAHI` | `auto` | `auto`, `internal` or `off`; see Discovery below. |
| `CUPS_STRICT_LANGUAGE` | `0` | `1` turns off the iPhone workaround described under "The printer". |
| `CUPS_LOGLEVEL` | `warn` | Use `debug` to see the filter's messages and every request (with the client address and result) in `docker logs`. |
| `TZ` | `UTC` | Time zone. |

Label sizes are PPD `PageSize` names: `50x25mm` fits Nelko's "2 x 1 in" roll
(which measures 50 x 25 mm), `w144h72` is a true 2 x 1 in, `w288h432` is
4 x 6 in, and `Custom.WIDTHxHEIGHT` in points also works.

Why one queue per roll: the label size and the image shift are defaults of a
queue, and phones offer no way to change them. With a queue per roll, every
device prints to "Nelko 2x1" or "Nelko 4x6" to match what is loaded. The
printer cannot tell CUPS which roll is in it.

The size and options in `QUEUES` are applied when a queue is created and
again at every container start, so they win over changes made in the web
admin. Leave them out of an entry to manage that queue's defaults in the web
admin instead. Queues removed from `QUEUES` are not deleted; delete them in
the web admin.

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
| `ShiftX`, `ShiftY` | `M3` to `P3` in 0.25 mm steps: move the image right / down |

## What is stored where

`/etc/cups` is the only volume. It holds the queue (`printers.conf`), its PPD
and default options, and the TLS certificate. `cupsd.conf` in it is rewritten
from the image at every start (set `CUPS_KEEP_CONF=1` to keep your own). Job
history is not kept across container re-creation.

## USB access: two ways

| | Whole USB bus | Printer only |
|---|---|---|
| Path | `/dev/bus/usb` to `/dev/bus/usb` | none |
| Extra Parameters | `--device-cgroup-rule='c 189:* rmw'` | `--device=/dev/bus/usb/BBB/DDD` |
| Container can open | every USB device on the server | only the printer |
| Printer re-plugged or power-cycled | keeps working | stops until `DDD` is updated |
| Server rebooted | keeps working | may need `DDD` updated |

`BBB` and `DDD` come from `lsusb -d 09c6:0426` on the server:
`Bus 001 Device 005` means `/dev/bus/usb/001/005`. A USB device gets a new
device number each time it is plugged in or powered on, which is why the
printer-only route needs updating then.

In both modes:

- A job sent while the printer is unreachable waits in the queue and is
  retried every 15 seconds (error policy `retry-job`); the queue is not
  stopped.
- If the printer is absent when the container first starts, the queues are
  created as soon as it appears.
- The container checks the printer every minute and writes to its log when
  it cannot reach it, once per change, with what to do:

  ```
  [entrypoint] PRINTER NOT REACHABLE: it is on the server at /dev/bus/usb/001/007, but the container was not given that device.
  [entrypoint]   Fix: set the container's Extra Parameters to   --device=/dev/bus/usb/001/007   and apply (the container restarts).
  [entrypoint]   To confirm on the server:  lsusb -d 09c6:0426   ("Bus BBB Device DDD" means /dev/bus/usb/BBB/DDD)
  ```

  or `PRINTER NOT FOUND` when the server does not see the printer at all
  (switched off or unplugged). `Printer is connected` is logged when it is
  back. The path in the message is read from the server's device list, so
  it can be pasted as it is.

## Running on Unraid

1. **Get the image.** It is on Docker Hub as `wilburb/nelko-cups`; Unraid
   pulls it when the container is created. To build it yourself instead,
   copy this repository to the server and run
   `docker build -t wilburb/nelko-cups .`
2. **Plug the printer into the server** and check it is seen:
   `lsusb | grep 09c6` should show `09c6:0426`.
3. **Start it**, either with compose
   (`docker compose -f docker-compose.unraid.yml up -d`, with a `.env` like
   `.env.example` next to it), or with:

   ```sh
   docker run -d --name nelko-cups --restart unless-stopped \
     --network host \
     -e CUPS_ADMIN_PASSWORD='choose-one' \
     -e QUEUES='Nelko_2x1,50x25mm,ShiftX=P0.25;Nelko_4x6,w288h432,ShiftX=P0.25 ShiftY=M0.75' \
     -e TZ=America/New_York \
     -v /mnt/user/appdata/nelko-cups:/etc/cups \
     -v /dev/bus/usb:/dev/bus/usb \
     -v /var/run/dbus:/run/dbus \
     --device-cgroup-rule='c 189:* rmw' \
     wilburb/nelko-cups:latest
   ```

   In the Unraid "Add Container" form that is: Repository
   `wilburb/nelko-cups:latest`; Network Type `Host`; three
   Path mappings as above; the variables; and
   `--device-cgroup-rule='c 189:* rmw'` in Extra Parameters (Advanced View).
   For printer-only access see "USB access" above.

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

## Clients on another VLAN

Three things are needed when a phone or computer is not on the container's
own subnet:

1. mDNS has to be relayed between the networks (an mDNS reflector or
   repeater on the router), or the printer is not discovered at all.
2. The firewall has to allow the client network to reach the container's
   address on TCP port 631.
3. `CUPS_ALLOW` has to include the client network, for example
   `@LOCAL 192.168.20.0/24`. Without it CUPS answers "forbidden"; on an
   iPhone the printer then un-selects itself a moment after it is picked.

## Adding the printer on clients

Replace `<server>` with the Unraid server's name or IP address. Add both
queues, print to the one that matches the loaded roll, and choose "fit to
page" where the dialog offers it.

- **iPhone / iPad:** in any app, Share > Print > Printer. It appears as
  "Nelko 2x1 @ <server>" and "Nelko 4x6 @ <server>" (AirPrint); nothing to
  install. Pick the one that matches the roll in the printer.
- **Mac:** System Settings > Printers & Scanners > Add Printer. Pick it in the
  Default tab and leave "Use" on AirPrint. Manually: IP tab, Address
  `<server>:631`, Protocol IPP, Queue `printers/Nelko_2x1` (or `Nelko_4x6`).
- **Android:** Settings > Connected devices > Connection preferences >
  Printing > Default Print Service; the printer is found on the same Wi-Fi.
  If it is not, install "Mopria Print Service" and add
  `ipp://<server>:631/printers/Nelko_2x1` (or `Nelko_4x6`) by hand.
- **Windows:** Settings > Bluetooth & devices > Printers & scanners > Add
  device. If it is not listed: "Add manually" > "Select a shared printer by
  name" > `http://<server>:631/printers/Nelko_2x1` (or `Nelko_4x6`).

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
docker exec -e QUEUE_NAME=Nelko_4x6 nelko-cups /opt/nelko/test/print-test.sh "hello"
docker exec nelko-cups sh -c '/opt/nelko/test/ruler-label.sh 288 432 A | lp -d Nelko_4x6 -o ShiftX=0'
```

`print-test.sh` prints a border 1 mm inside the label edge, three lines of
text starting "TOP-LEFT", a ruler exactly 1 inch long and a solid square
bottom right. `ruler-label.sh` prints millimetre rulers numbered from the
left and top edges of the print area, for working out `ShiftX` / `ShiftY`.
