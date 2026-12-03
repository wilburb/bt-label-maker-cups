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
USB_ID="${PRINTER_USB_ID:-09c6:0426}"
USB_SYSFS="${USB_SYSFS:-/sys/bus/usb/devices}"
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
# CUPS_ALLOW / CUPS_ADMIN_ALLOW: space separated list of who may print / use
# the admin pages. Each item is @LOCAL (the container's own subnets), an
# address, a network such as 192.168.20.0/24, or "all".
allow_lines() {
  local item out=""
  for item in $1; do out+="  Allow ${item}"$'\n'; done
  printf '%s' "${out%$'\n'}"
}
if [ "${CUPS_KEEP_CONF:-0}" != "1" ] || [ ! -f /etc/cups/cupsd.conf ]; then
  LOGLEVEL="${CUPS_LOGLEVEL:-warn}"
  case "$LOGLEVEL" in debug*) ACCESSLOG=all ;; *) ACCESSLOG=none ;; esac
  CONF="$(cat /opt/nelko/cupsd.conf)"
  CONF="${CONF//@LOGLEVEL@/$LOGLEVEL}"
  CONF="${CONF//@ACCESSLOG@/$ACCESSLOG}"
  CONF="${CONF//  @ALLOW_PRINT@/$(allow_lines "${CUPS_ALLOW:-@LOCAL}")}"
  CONF="${CONF//  @ALLOW_ADMIN@/$(allow_lines "${CUPS_ADMIN_ALLOW:-@LOCAL}")}"
  printf '%s\n' "$CONF" > /etc/cups/cupsd.conf
  log "Printing allowed from: ${CUPS_ALLOW:-@LOCAL}. Admin allowed from: ${CUPS_ADMIN_ALLOW:-@LOCAL}."
fi
chown root:lp /etc/cups/cupsd.conf && chmod 640 /etc/cups/cupsd.conf
mkdir -p /run/cups

# ---- DNS-SD (AirPrint / network discovery) ----------------------------------
# AVAHI=auto      use the host's Avahi if the host's D-Bus directory is mounted
#                 at /run/dbus, otherwise run D-Bus and Avahi in the container
# AVAHI=internal  always run them in the container
# AVAHI=off       no advertising
AVAHI_MODE="${AVAHI:-auto}"

# The host name Avahi currently answers for, e.g. "nelko-cups.local".
avahi_fqdn() {
  dbus-send --system --print-reply --dest=org.freedesktop.Avahi / \
    org.freedesktop.Avahi.Server.GetHostNameFqdn 2>/dev/null | sed -n 's/.*string "\(.*\)"/\1/p'
}
if [ "$AVAHI_MODE" = "auto" ]; then
  # Only a D-Bus directory mounted from the host counts. A socket file alone
  # may be a leftover from this container's own D-Bus before a restart.
  if grep -q ' /run/dbus ' /proc/self/mountinfo && [ -S /run/dbus/system_bus_socket ]; then
    AVAHI_MODE=host
  else
    AVAHI_MODE=internal
  fi
fi
case "$AVAHI_MODE" in
  host)
    log "Advertising through the host's Avahi (D-Bus socket is mounted)." ;;
  internal)
    log "Starting D-Bus and Avahi inside the container."
    mkdir -p /run/dbus
    rm -f /run/dbus/pid /run/dbus/system_bus_socket /run/avahi-daemon/pid
    # IPv6 announcements are off unless AVAHI_IPV6=yes: with both protocols
    # active, a network that echoes mDNS back (an mDNS repeater between
    # VLANs, some switches and access points) makes Avahi believe another
    # host has its name, and it renames itself over and over.
    if [ "${AVAHI_IPV6:-no}" = "yes" ]; then V6=yes; else V6=no; fi
    sed -i -e "s/^#\?use-ipv6=.*/use-ipv6=$V6/" \
           -e "s/^#\?publish-aaaa-on-ipv4=.*/publish-aaaa-on-ipv4=$V6/" \
           -e "s/^#\?publish-a-on-ipv6=.*/publish-a-on-ipv6=no/" /etc/avahi/avahi-daemon.conf
    if [ -n "${AVAHI_HOSTNAME:-}" ]; then
      sed -i "s/^#\?host-name=.*/host-name=${AVAHI_HOSTNAME}/" /etc/avahi/avahi-daemon.conf
    fi
    dbus-daemon --system --fork
    # Not daemonized, so Avahi's own messages (name conflicts included) land
    # in the container log.
    avahi-daemon --no-chroot 2>&1 | sed -u 's/^/[avahi] /' &
    for _ in $(seq 1 20); do
      [ -n "$(avahi_fqdn)" ] && break
      sleep 0.5
    done
    if [ -n "$(avahi_fqdn)" ]; then
      log "Avahi is running as $(avahi_fqdn) (IPv6 announcements: $V6)."
    else
      log "WARNING: avahi-daemon did not start; no network discovery."
    fi ;;
  *)
    log "Network discovery is off (AVAHI=${AVAHI_MODE})." ;;
esac

# ---- cupsd ------------------------------------------------------------------
# iPhones send the language tag "en-US"; current CUPS only accepts lowercase
# and refuses the request. langcase.so makes that one check ignore case (see
# filter/langcase.c). CUPS_STRICT_LANGUAGE=1 turns the workaround off.
if [ "${CUPS_STRICT_LANGUAGE:-0}" = "1" ]; then
  /usr/sbin/cupsd -f &
else
  LD_PRELOAD=/opt/nelko/langcase.so /usr/sbin/cupsd -f &
fi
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

# Writes the PPD for one queue entry and prints its path. A queue with a
# label size from the PPD's list gets a PPD that offers only that size, so
# phones and computers have nothing else to pick (iOS otherwise prefers
# 4 x 6 whenever it is on offer). QUEUE_ALL_SIZES=1 keeps the full list, as
# does an entry without a size or with a Custom.WxH size.
queue_ppd() {
  local name size out
  IFS=',' read -r name size _ <<<"$1"
  if [ "${QUEUE_ALL_SIZES:-0}" = "1" ] || [ -z "$size" ] ||
     ! grep -q "^\*PageSize ${size}/" "$PPD"; then
    echo "$PPD"
    return
  fi
  out="/tmp/${name}.ppd"
  awk -v size="$size" '
    /^\*(PageSize|PageRegion|ImageableArea|PaperDimension) / {
      key = $2; sub(/\/.*/, "", key); sub(/:$/, "", key)
      if (key != size) next
    }
    /^\*Default(PageSize|PageRegion|ImageableArea|PaperDimension):/ { print $1 " " size; next }
    /^\*(VariablePaperSize|MaxMediaWidth|MaxMediaHeight|CustomPageSize|ParamCustomPageSize)/ { next }
    { print }
  ' "$PPD" > "$out"
  echo "$out"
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
      lpadmin -p "$name" -E -v "$uri" -P "$(queue_ppd "$spec")" \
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
    lpadmin -p "$name" -P "$(queue_ppd "$spec")" "${STARTUP_DEFAULTS[@]}"
  fi
done

# Explains why the printer cannot be reached and what to do about it. The
# server's USB devices are listed in /sys even when the container has not
# been given access to them, so the exact device path can be named.
diagnose_usb() {
  local vid="${USB_ID%%:*}" pid="${USB_ID##*:}" d node found=""
  for d in "$USB_SYSFS"/*; do
    [ -r "$d/idVendor" ] && [ -r "$d/idProduct" ] || continue
    [ "$(cat "$d/idVendor")" = "$vid" ] && [ "$(cat "$d/idProduct")" = "$pid" ] || continue
    node="$(printf '/dev/bus/usb/%03d/%03d' "$(cat "$d/busnum")" "$(cat "$d/devnum")")"
    found=1
    if [ -c "$node" ]; then
      echo "PRINTER NOT REACHABLE: it is at $node and the container has that device, but CUPS cannot open it."
      echo "  If the container is given the whole USB bus, Extra Parameters must contain:  --device-cgroup-rule='c 189:* rmw'"
      echo "  Otherwise switch the printer off and on, then check on the server with:  lsusb -d $USB_ID"
    else
      echo "PRINTER NOT REACHABLE: it is on the server at $node, but the container was not given that device."
      echo "  This happens after the printer is re-plugged or power-cycled, or the server is rebooted."
      echo "  Fix: set the container's Extra Parameters to   --device=$node   and apply (the container restarts)."
      echo "  To confirm on the server:  lsusb -d $USB_ID   (\"Bus BBB Device DDD\" means /dev/bus/usb/BBB/DDD)"
    fi
  done
  if [ -z "$found" ]; then
    echo "PRINTER NOT FOUND: no USB device $USB_ID on the server. It is switched off or unplugged."
    echo "  To check on the server:  lsusb -d $USB_ID   (no output means the server does not see it)"
    echo "  Jobs sent meanwhile wait in the queue and print when it is back."
  fi
}

# Checks the printer every 60 seconds while it is reachable and every 10
# seconds while it is not, and logs each change of state once.
watch_printer() {
  local last="" diag
  while kill -0 "$CUPSD_PID" 2>/dev/null; do
    if sync_queues; then
      if [ "$last" != ok ]; then
        log "Printer is connected: $(find_uri)"
        last=ok
      fi
      sleep 60
    else
      diag="$(diagnose_usb)"
      if [ "$diag" != "$last" ]; then
        while IFS= read -r line; do log "$line"; done <<<"$diag"
        last="$diag"
      fi
      sleep 10
    fi
  done
}
watch_printer &

# CUPS points its printers at the host name Avahi had when CUPS started. If
# Avahi renames itself afterwards (a name conflict on the network), those
# printers stop resolving and clients can see them but not use them. Notice
# the rename and make CUPS register them again under the current name.
watch_avahi() {
  local last cur
  last="$(avahi_fqdn)"
  while kill -0 "$CUPSD_PID" 2>/dev/null; do
    sleep 15
    cur="$(avahi_fqdn)"
    if [ -n "$cur" ] && [ "$cur" != "$last" ]; then
      log "Avahi's host name changed from ${last:-unknown} to $cur (something on the network answered for the old name). Registering the printers again."
      kill -HUP "$CUPSD_PID"
      last="$cur"
    fi
  done
}
[ "$AVAHI_MODE" = "off" ] || watch_avahi &

wait "$CUPSD_PID"
STATUS=$?
# A trapped signal interrupts wait; wait again for cupsd to finish.
kill -0 "$CUPSD_PID" 2>/dev/null && wait "$CUPSD_PID"
exit "$STATUS"
