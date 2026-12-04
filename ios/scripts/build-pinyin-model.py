"""Step 2 of the nine-key keyboard's word-order model: merges build-pinyin-counts.py's
counts (every *.pkl in the work directory but merged.pkl), then writes the dictionary with
each word's use mixed from the counts and the AOSP list, and the pairs file.

    scripts/build-pinyin-model.py 0.3 0.8 8 reweighted.txt ../ios/HEXShared/Pinyin/pinyin-pairs.bin
    scripts/build-pinyin-dict.py reweighted.txt

The arguments: the AOSP list's share of a word's weight, the pair's share against the word
alone, and the fewest times a pair must have been seen. Traditional entries are left out.
"""
import pickle, collections, math, struct, sys, glob
beta, lam, mincount = float(sys.argv[1]), float(sys.argv[2]), int(sys.argv[3])
try:
    uni, bi = pickle.load(open('merged.pkl', 'rb'))
except FileNotFoundError:
    uni = collections.Counter(); bi = collections.Counter()
    for f in [f for f in glob.glob('*.pkl') if f != 'merged.pkl']:
        u, b = pickle.load(open(f, 'rb')); uni.update(u); bi.update(b)
    bi = collections.Counter({k: c for k, c in bi.items() if c >= 2 and k[0] != '^'})
    pickle.dump((uni, bi), open('merged.pkl', 'wb'))
N = sum(uni.values())
rows = []
for l in open('rawdict.txt', encoding='utf-8', errors='ignore'):
    p = l.split()
    if len(p) >= 4 and len(p[0]) == len(p) - 3 and p[2] == '0':
        try: rows.append((p[0], float(p[1]), p[2], p[3:]))
        except ValueError: pass
Na = sum(r[1] for r in rows)
per = collections.Counter()
for w, f, _, _ in rows: per[w] += f
P = {}
with open(sys.argv[4], 'w') as o:
    for w, f, flag, ss in rows:
        P[w] = (1 - beta) * uni[w] / N + beta * per[w] / Na
        o.write(f"{w} {P[w] * (f / per[w]) * 1e9:.4f} {flag} {' '.join(ss)}\n")
def fnv(a, b):
    h = 2166136261
    for ch in a: h = ((h ^ ord(ch)) * 16777619) & 0xFFFFFFFF
    h = (h * 16777619) & 0xFFFFFFFF
    for ch in b: h = ((h ^ ord(ch)) * 16777619) & 0xFFFFFFFF
    return h
out = {}
for (a, b), c in bi.items():
    if c < mincount: continue
    # How much likelier b is after a than by itself, in the interpolated model, over the
    # same model's score for a pair never seen (so an unseen pair costs nothing to look up).
    ratio = (c - 0.5) / uni[a] / P[b]
    bonus = math.log(lam * ratio + (1 - lam)) - math.log(1 - lam)
    v = min(255, round(bonus * 20))
    if v < 4: continue
    h = fnv(a, b)
    out[h] = max(out.get(h, 0), v)
keys = sorted(out)
with open(sys.argv[5], 'wb') as f:
    f.write(b'HXBG' + struct.pack('<II', 1, len(keys)))
    f.write(struct.pack(f'<{len(keys)}I', *keys))
    f.write(bytes(out[k] for k in keys))
print(N, 'tokens', len(keys), 'pairs', (12 + 5 * len(keys)) // 1024, 'KB')
