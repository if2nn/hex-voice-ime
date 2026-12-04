#!/bin/bash
# Builds the Chinese keyboard's grammar file (hex-zh-hans.gram, Rime::Grammar/1.0, read by
# librime-octagram) from plain-text Chinese sentence files, one sentence a line.
#
#   build-rime-grammar.sh <darts.h dir> <out.gram> <sentences.txt>...
#
# Character n-grams (2 to 4 Han characters) seen at least MIN_COUNT times are kept when their
# weakest split has a pointwise mutual information of MIN_PMI or more; the value stored is
# that information plus OFFSET. The shipped file used sentences from OpenSubtitles (OPUS)
# and the Leipzig Corpora. darts.h is Darts-clone's header (in librime: include/darts.h).
set -euo pipefail
DARTS=$1; OUT=$2; shift 2
HERE=$(cd "$(dirname "$0")" && pwd)/rime/grammar
WORK=$(mktemp -d)
MIN_COUNT=${MIN_COUNT:-20}; MIN_PMI=${MIN_PMI:-1}; OFFSET=${OFFSET:-10}; LENGTH=${LENGTH:-4}

c++ -O2 -std=c++17 -o "$WORK/count" "$HERE/count.cc"
c++ -O2 -std=c++17 -I"$DARTS" -o "$WORK/pack" "$HERE/pack.cc"
"$WORK/count" "${COUNT_FLOOR:-3}" "$LENGTH" "$@" > "$WORK/counts.txt"
python3 "$HERE/pmi.py" "$MIN_COUNT" "$MIN_PMI" "$OFFSET" "$WORK/counts.txt" | "$WORK/pack" "$OUT"
rm -rf "$WORK"
