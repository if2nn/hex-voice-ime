"""pmi.py <min count> <min pmi> <offset> <counts file>: prints "ngram value" where log(value) = offset + the weakest split's pointwise mutual information."""
import sys, math
T, P, OFF = int(sys.argv[1]), float(sys.argv[2]), float(sys.argv[3])
c = {}
for l in open(sys.argv[4], encoding='utf-8'):
    k, v = l.split(); c[k] = int(v)
N = sum(v for k, v in c.items() if len(k) == 1)
out = sys.stdout
for k, v in c.items():
    if len(k) < 2 or v < T: continue
    worst = 1e9
    for i in range(1, len(k)):
        a, b = c.get(k[:i]), c.get(k[i:])
        if a and b: worst = min(worst, math.log(v * N / (a * b)))
    if worst < P or worst > 1e8: continue
    out.write(f"{k} {math.exp(min(worst, 14) + OFF):.3f}\n")
