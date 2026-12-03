#!/bin/bash
# Starts (optionally) D-Bus + Avahi, then cupsd, and keeps the print queues
# in step with the USB printer.
set -u

QUEUE="${QUEUE_NAME:-Nelko_PL70e-BT}"
DESCRIPTION="${QUEUE_DESCRIPTION:-Nelko PL70e-BT Label Printer}"
LOCATION="${QUEUE_LOCATION:-}"
LABEL_SIZE="${LABEL_SIZE:-}"
QUEUE_DEFAULTS="${QUEUE_DEFAULTS:-}"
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
  lpstat -v "$1" 2>/dev/null | sed -n 's/^device for [^:]*: //p'
}

# ---- queue list -------------------------------------------------------------
# QUEUES holds one entry per queue, separated by ";". Each entry is
#   Name,PageSize[,Option=Choice ...]
# for example  "Nelko_2x1,50x25mm,ShiftX=P0.25;Nelko_4x6,w288h432,ShiftX=P0.25 ShiftY=M0.75".
# All queues print to the same printer; the first one is the default. Without
# QUEUES there is one queue, from QUEUE_NAME, LABEL_SIZE and QUEUE_DEFAULTS.
#
# The size and options are the queue's defaults. They are applied when the
# queue is created and again at every container start, so they win over
# changes made in the web admin. Leave them out to manage defaults there.
if [ -z "${QUEUES:-}" ]; then
  QUEUES="${QUEUE},${LABEL_SIZE},${QUEUE_DEFAULTS}"
  SINGLE_DESCRIPTION="$DESCRIPTION"
fi
IFS=';' read -r -a QUEUE_SPECS <<<"$QUEUES"

# Prints lpadmin's -o arguments for one queue entry, one per line.
default_args() {
  local size opts opt
  IFS=',' read -r _ size opts <<<"$1"
  [ -n "$size" ] && printf -- '-o\nPageSize=%s\n' "$size"
  for opt in $opts; do printf -- '-o\n%s\n' "$opt"; done
}

# Creates each queue the first time the printer is seen, and repoints it if
# the printer later shows up under a different URI.
sync_queues() {
  local uri spec name current first=1
  local -a defaults
  uri="$(find_uri)"
  [ -n "$uri" ] || return 1
  for spec in "${QUEUE_SPECS[@]}"; do
    name="${spec%%,*}"
    [ -n "$name" ] || continue
    current="$(queue_uri "$name")"
    if [ -z "$current" ]; then
      mapfile -t defaults < <(default_args "$spec")
      log "Printer found at $uri: creating queue $name (${defaults[*]:-PPD defaults})."
      lpadmin -p "$name" -E -v "$uri" -P "$PPD" \
        -D "${SINGLE_DESCRIPTION:-${name//_/ }}" -L "$LOCATION" \
        -o printer-is-shared=true -o printer-error-policy=retry-job \
        "${defaults[@]}" || return 1
      [ "$first" = 1 ] && lpadmin -d "$name"
    elif [ "$current" != "$uri" ]; then
      log "Printer moved from $current to $uri: updating queue $name."
      lpadmin -p "$name" -v "$uri"
    fi
    first=0
  done
  return 0
}

all_queues_exist() {
  local spec
  for spec in "${QUEUE_SPECS[@]}"; do
    [ -z "${spec%%,*}" ] || [ -n "$(queue_uri "${spec%%,*}")" ] || return 1
  done
}

# Existing queues (from the volume) get the image's current PPD and the
# defaults from the environment.
for spec in "${QUEUE_SPECS[@]}"; do
  name="${spec%%,*}"
  if [ -n "$name" ] && [ -n "$(queue_uri "$name")" ]; then
    mapfile -t STARTUP_DEFAULTS < <(default_args "$spec")
    log "Queue $name exists: refreshing its PPD (${STARTUP_DEFAULTS[*]:-keeping saved defaults})."
    lpadmin -p "$name" -P "$PPD" "${STARTUP_DEFAULTS[@]}"
  fi
done

watch_printer() {
  local announced=0
  while kill -0 "$CUPSD_PID" 2>/dev/null; do
    if all_queues_exist; then
      sync_queues
      sleep 60
    else
      if ! sync_queues && [ "$announced" = 0 ]; then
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
