#!/bin/bash
# Prints the test label on the queue at its current default label size.
# Usage: print-test.sh ["tag text"] [extra lp options...]
set -eu
QUEUE="${QUEUE_NAME:-Nelko_PL70e-BT}"
TAG="${1:-from container}"
shift || true

SIZE="$(lpoptions -p "$QUEUE" -l | sed -n 's/^PageSize.*\*\([^ ]*\).*/\1/p')"
DIMS="$(sed -n "s/^\*PaperDimension ${SIZE}\/[^:]*: \"\([0-9.]*\) \([0-9.]*\)\"/\1 \2/p" "/etc/cups/ppd/${QUEUE}.ppd")"
if [ -z "$DIMS" ]; then
  echo "Cannot find the dimensions of label size '$SIZE'" >&2
  exit 1
fi
read -r W H <<<"$DIMS"
W="$(printf '%.0f' "$W")"
H="$(printf '%.0f' "$H")"

echo "Printing ${W} x ${H} pt test label ($SIZE) on $QUEUE"
/opt/nelko/test/test-label.sh "$W" "$H" "$TAG" | lp -d "$QUEUE" -t "test label" "$@"
