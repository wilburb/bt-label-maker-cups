#!/bin/bash
# Writes a PostScript test label to stdout.
# Usage: test-label.sh WIDTH_PT HEIGHT_PT "tag text"
# The label has: a border 3 pt in from every edge, "TOP-LEFT" text in the top
# left corner, a ruler exactly 1 inch long, and a solid square bottom right.
set -eu
W="${1:-144}"
H="${2:-72}"
TAG="${3:-test}"
S=$(( W < H ? W : H ))
FS=$(( S / 8 ))
[ "$FS" -gt 16 ] && FS=16
L1=$(( H - 8 - FS ))
L2=$(( L1 - FS - 2 ))
L3=$(( L2 - FS - 2 ))

cat <<EOF
%!PS-Adobe-3.0
%%BoundingBox: 0 0 $W $H
%%Pages: 1
%%EndComments
<< /PageSize [$W $H] >> setpagedevice
%%Page: 1 1
0 setgray 1 setlinewidth
3 3 $(( W - 6 )) $(( H - 6 )) rectstroke
/Helvetica-Bold findfont $FS scalefont setfont
8 $L1 moveto (TOP-LEFT Nelko PL70e-BT) show
/Helvetica findfont $FS scalefont setfont
8 $L2 moveto ($W x $H pt  $TAG) show
8 $L3 moveto ($(date '+%Y-%m-%d %H:%M:%S')) show
% ruler: exactly 1 inch between the two tall end ticks
8 10 moveto 72 0 rlineto stroke
0 1 4 { 18 mul 8 add dup 10 moveto 16 lineto stroke } for
/Helvetica findfont 6 scalefont setfont
84 10 moveto (1 inch) show
% solid square, bottom right
$(( W - 20 )) 8 12 12 rectfill
showpage
%%EOF
EOF
