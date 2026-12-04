#!/usr/bin/env python3
"""Builds HEXShared/Pinyin/pinyin.bin, the nine-key pinyin keyboard's dictionary.

Source: the Android Open Source Project's PinyinIME dictionary
(packages/inputmethods/PinyinIME, jni/data/rawdict_utf16_65105_freq.txt, Apache-2.0),
one `word frequency flag syllable...` per line, UTF-16:

    scripts/build-pinyin-dict.py rawdict_utf16_65105_freq.txt

The file (little-endian): "HXPY", version, syllable count, entry count, unit count; the
syllables (8 bytes each, zero-padded); each syllable's fuzzy class (u16); each entry's
first unit (u32, one more than the entries); each entry's ln(frequency + 1) (f32); the
entries in fuzzy order (u32); every entry's syllables (u16) and its characters (UTF-16,
one per syllable). Entries are sorted by their syllables, shorter first, then by
frequency, most used first; the fuzzy order sorts by the syllables' fuzzy classes.
"""
import math
import struct
import sys
from pathlib import Path

FUZZY_INITIALS = (("zh", "z"), ("ch", "c"), ("sh", "s"))
FUZZY_FINALS = (("ang", "an"), ("eng", "en"), ("ing", "in"))


def fuzzy(syllable: str) -> str:
    for long, short in FUZZY_INITIALS:
        if syllable.startswith(long):
            syllable = short + syllable[len(long):]
            break
    for long, short in FUZZY_FINALS:
        if syllable.endswith(long):
            syllable = syllable[: -len(long)] + short
            break
    return syllable


def main() -> None:
    raw = Path(sys.argv[1]).read_bytes()
    text = raw.decode("utf-16") if raw[:2] in (b"\xff\xfe", b"\xfe\xff") else raw.decode("utf-8")
    entries = []
    for line in text.splitlines():
        parts = line.split()
        if len(parts) < 4 or len(parts[0]) != len(parts) - 3:
            continue
        word = parts[0]
        if any(ord(c) > 0xFFFF for c in word):
            continue
        entries.append((word, float(parts[1]), parts[3:]))
    syllables = sorted({s for _, _, ss in entries for s in ss})
    index = {s: i for i, s in enumerate(syllables)}
    classes = sorted({fuzzy(s) for s in syllables})
    class_of = [classes.index(fuzzy(s)) for s in syllables]

    rows = [(tuple(index[s] for s in ss), -freq, word) for word, freq, ss in entries]
    rows.sort()
    order = sorted(range(len(rows)), key=lambda i: (tuple(class_of[s] for s in rows[i][0]), rows[i][1], i))

    starts, units, chars = [0], [], []
    for ids, _, word in rows:
        units.extend(ids)
        chars.extend(ord(c) for c in word)
        starts.append(len(units))
    out = bytearray(b"HXPY")
    out += struct.pack("<IIII", 1, len(syllables), len(rows), len(units))
    for s in syllables:
        out += s.encode("ascii").ljust(8, b"\0")
    out += struct.pack(f"<{len(class_of)}H", *class_of)
    if len(out) % 4:
        out += b"\0" * (4 - len(out) % 4)
    out += struct.pack(f"<{len(starts)}I", *starts)
    out += struct.pack(f"<{len(rows)}f", *(math.log(-f + 1) for _, f, _ in rows))
    out += struct.pack(f"<{len(order)}I", *order)
    out += struct.pack(f"<{len(units)}H", *units)
    out += struct.pack(f"<{len(chars)}H", *chars)
    target = Path(sys.argv[2]) if len(sys.argv) > 2 else Path(__file__).resolve().parent.parent / "HEXShared/Pinyin/pinyin.bin"
    target.write_bytes(out)
    print(f"{len(rows)} entries, {len(syllables)} syllables, {len(out)} bytes -> {target}")


if __name__ == "__main__":
    main()
