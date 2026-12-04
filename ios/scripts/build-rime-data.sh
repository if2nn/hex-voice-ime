#!/usr/bin/env bash
# Builds the Chinese keyboards' Rime data into HEXKeyboard/Rime/data: the compiled
# dictionary and spelling tables (build/) and the grammar file.
#
#   build-rime-data.sh <wanxiang-mini dir> <librime macOS dist dir> <grammar file>
#
# wanxiang-mini (CC BY 4.0): https://github.com/imfuxiao/wanxiang-mini/releases
# librime 1.18.0 macOS build (rime_deployer): https://github.com/rime/librime/releases
# The grammar file comes from build-rime-grammar.sh.
set -euo pipefail
MINI="$1"; RIME="$2"; GRAM="$3"
HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="$HERE/../HEXKeyboard/Rime/data"
WORK="$(mktemp -d)"
mkdir -p "$WORK/shared/dicts" "$WORK/user"
cp "$HERE"/rime/*.yaml "$WORK/shared/"
cp "$MINI/wanxiang.dict.yaml" "$MINI/wanxiang_english.dict.yaml" "$WORK/shared/"
for d in zi cuoyin duoyin diming mingren yiren en; do cp "$MINI/dicts/$d.dict.yaml" "$WORK/shared/dicts/"; done
# The base word list without its rarest long entries: phrases of five characters and more,
# and three- and four-character ones under weight 50. They are a quarter of the file and
# the sentence builder joins shorter words into them anyway.
python3 - "$MINI/dicts/jichu.dict.yaml" "$WORK/shared/dicts/jichu.dict.yaml" <<'PY'
import sys
with open(sys.argv[1], encoding='utf-8') as f, open(sys.argv[2], 'w', encoding='utf-8') as o:
    for line in f:
        p = line.rstrip('\n').split('\t')
        if len(p) == 3 and p[2].isdigit():
            n, w = len(p[0]), int(p[2])
            if n >= 5 or (n >= 3 and w < 50): continue
        o.write(line)
PY
# The sound-alike variants: the same schemas with the fuzzy spellings added.
python3 - "$WORK/shared" <<'PY'
import sys, re
d = sys.argv[1]
for name in ('hex_t9', 'hex_pinyin'):
    s = open(f'{d}/{name}.schema.yaml', encoding='utf-8').read()
    s = s.replace(f'schema_id: {name}', f'schema_id: {name}_fuzzy').replace(f'prism: {name}', f'prism: {name}_fuzzy')
    s = s.replace('__include: hex_algebra:/plain', '__include: hex_algebra:/with_fuzzy')
    open(f'{d}/{name}_fuzzy.schema.yaml', 'w', encoding='utf-8').write(s)
PY
DYLD_LIBRARY_PATH="$RIME/lib" "$RIME/bin/rime_deployer" --build "$WORK/user" "$WORK/shared" "$WORK/user/build" >/dev/null 2>"$WORK/deploy.log" || { tail -20 "$WORK/deploy.log"; exit 1; }
rm -rf "$OUT"; mkdir -p "$OUT/build"
cp "$WORK"/user/build/*.bin "$WORK"/user/build/*.yaml "$OUT/build/"
cp "$GRAM" "$OUT/hex-zh-hans.gram"
du -sh "$OUT"; ls -la "$OUT/build" | awk '{print $5, $9}'
rm -rf "$WORK"
