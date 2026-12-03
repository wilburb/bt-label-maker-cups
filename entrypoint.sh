#!/bin/bash
# Starts (optionally) D-Bus + Avahi, then cupsd, and keeps the print queue
# in step with the USB printer.
set -u

QUEUE="${QUEUE_NAME:-Nelko_PL70e-BT}"
DESCRIPTION="${QUEUE_DESCRIPTION:-Nelko PL70e-BT Label Printer}"
LOCATION="${QUEUE_LOCATION:-}"
LABEL_SIZE="${LABEL_SIZE:-w288h432}"
MATCH="${PRINTER_MATCH:-PL70}"
FIXED_URI="${PRINTER_URI:-}"
ADMIN_USER="${CUPS_ADMIN_USER:-admin}"
PPD=/usr/share/ppd/nelko/nelko-pl70e-bt.ppd

log() { echo "[entrypoint] $*"; }

# ---- admin password ---------------------------------------------------------
if [ -z "${CUPS_ADMIN_PASSWORD:-}" ]; then
  log "ERROR: CUPS_ADMIN_PASSWORD is not set. Set it to the password for the"
  log "       CUPS web admin user '${ADMIN_USER}' and start the container again."
  exit 1
fi
if ! id "$ADMIN_USER" >/dev/null 2>&1; then
  useradd --no-create-home --shell /usr/sbin/nologin --groups lpadmin "$ADMIN_USER"
fi
printf '%s:%s\n' "$ADMIN_USER" "$CUPS_ADMIN_PASSWORD" | chpasswd
unset CUPS_ADMIN_PASSWORD

# ---- configuration volume ---------------------------------------------------
if [ ! -f /etc/cups/cups-files.conf ]; then
  log "Empty /etc/cups: seeding it with the image defaults."
  cp -a /opt/nelko/cups-skel/. /etc/cups/
fi
if [ "${CUPS_KEEP_CONF:-0}" != "1" ] || [ ! -f /etc/cups/cupsd.conf ]; then
  sed "s/@LOGLEVEL@/${CUPS_LOGLEVEL:-warn}/" /opt/nelko/cupsd.conf > /etc/cups/cupsd.conf
fi
chown root:lp /etc/cups/cupsd.conf && chmod 640 /etc/cups/cupsd.conf
mkdir -p /run/cups

# ---- DNS-SD (AirPrint / network discovery) ----------------------------------
# AVAHI=auto      use the host's Avahi if its D-Bus socket is mounted at
#                 /run/dbus, otherwise run D-Bus and Avahi in the container
# AVAHI=internal  always run them in the container
# AVAHI=off       no advertising
AVAHI_MODE="${AVAHI:-auto}"
if [ "$AVAHI_MODE" = "auto" ]; then
  if [ -S /run/dbus/system_bus_socket ]; then AVAHI_MODE=host; else AVAHI_MODE=internal; fi
fi
case "$AVAHI_MODE" in
  host)
    log "Advertising through the host's Avahi (D-Bus socket is mounted)." ;;
  internal)
    log "Starting D-Bus and Avahi inside the container."
    mkdir -p /run/dbus
    rm -f /run/dbus/pid /run/avahi-daemon/pid
    dbus-daemon --system --fork
    avahi-daemon --daemonize --no-chroot || log "WARNING: avahi-daemon did not start; no network discovery." ;;
  *)
    log "Network discovery is off (AVAHI=${AVAHI_MODE})." ;;
esac

# ---- cupsd ------------------------------------------------------------------
/usr/sbin/cupsd -f &
CUPSD_PID=$!
trap 'kill -TERM "$CUPSD_PID" 2>/dev/null' TERM INT

for _ in $(seq 1 30); do
  lpstat -r 2>/dev/null | grep -q "is running" && break
  sleep 1
done

find_uri() {
  if [ -n "$FIXED_URI" ]; then echo "$FIXED_URI"; return; fi
  lpinfo --include-schemes usb -v 2>/dev/null \
    | awk '$1 == "direct" { print $2 }' | grep -i -- "$MATCH" | head -n 1
}

queue_uri() {
  lpstat -v "$QUEUE" 2>/dev/null | sed -n 's/^device for [^:]*: //p'
}

# Creates the queue the first time the printer is seen, and repoints it if the
# printer later shows up under a different URI. Defaults (label size and so
# on) are only set at creation, so changes made in the web admin persist.
sync_queue() {
  local uri current
  uri="$(find_uri)"
  [ -n "$uri" ] || return 1
  current="$(queue_uri)"
  if [ -z "$current" ]; then
    log "Printer found at $uri: creating queue $QUEUE (label size $LABEL_SIZE)."
    lpadmin -p "$QUEUE" -E -v "$uri" -P "$PPD" -D "$DESCRIPTION" -L "$LOCATION" \
      -o printer-is-shared=true -o printer-error-policy=retry-job \
      -o "PageSize=$LABEL_SIZE" || return 1
    lpadmin -d "$QUEUE"
  elif [ "$current" != "$uri" ]; then
    log "Printer moved from $current to $uri: updating queue $QUEUE."
    lpadmin -p "$QUEUE" -v "$uri"
  fi
  return 0
}

watch_printer() {
  local announced=0
  while kill -0 "$CUPSD_PID" 2>/dev/null; do
    if [ -n "$(queue_uri)" ]; then
      sync_queue
      sleep 60
    else
      if ! sync_queue && [ "$announced" = 0 ]; then
        log "No USB printer matching '$MATCH' yet. Waiting for it to be plugged in or switched on."
        announced=1
      fi
      sleep 5
    fi
  done
}
watch_printer &

wait "$CUPSD_PID"
STATUS=$?
# A trapped signal interrupts wait; wait again for cupsd to finish.
kill -0 "$CUPSD_PID" 2>/dev/null && wait "$CUPSD_PID"
exit "$STATUS"
