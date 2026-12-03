#!/bin/bash
# Writes a PostScript calibration label to stdout: a millimetre ruler across
# the full page width, numbered from the LEFT edge of the print area, and one
# running down the page numbered from the TOP edge.
# Usage: ruler-label.sh WIDTH_PT HEIGHT_PT LETTER
# Read off which millimetre mark sits at each physical edge of the label.
set -eu
W="${1:-144}"
H="${2:-72}"
LETTER="${3:-A}"

cat <<EOF
%!PS-Adobe-3.0
%%BoundingBox: 0 0 $W $H
%%Pages: 1
%%EndComments
<< /PageSize [$W $H] >> setpagedevice
%%Page: 1 1
/mm { 72 mul 25.4 div } def
0 setgray 0.5 setlinewidth
/Helvetica-Bold findfont 7 scalefont setfont
% horizontal ruler, ticks hang from 3 mm below the top edge
/ty $H 3 mm sub def
0 1 $W 72 div 25.4 mul cvi {
  /i exch def
  /len i 10 mod 0 eq { 5 mm } { i 5 mod 0 eq { 3.5 mm } { 2 mm } ifelse } ifelse def
  i mm ty moveto 0 len neg rlineto stroke
  i 10 mod 0 eq { i mm 1 add ty 8 mm sub moveto i 3 string cvs show } if
} for
% vertical ruler in the middle of the page, numbered from the top
/tx $W 2 div def
0 1 $H 72 div 25.4 mul cvi {
  /i exch def
  /len i 10 mod 0 eq { 5 mm } { i 5 mod 0 eq { 3.5 mm } { 2 mm } ifelse } ifelse def
  tx $H i mm sub moveto len 0 rlineto stroke
} for
/Helvetica-Bold findfont 14 scalefont setfont
tx 8 mm add 3 mm moveto ($LETTER) show
showpage
%%EOF
EOF
