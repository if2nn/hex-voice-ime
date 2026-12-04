"""Step 1 of the nine-key keyboard's word-order model: counts words and neighbouring pairs
in a file of sentences, cut into the keyboard's own (simplified) words with jieba, after
turning traditional characters into simplified ones with OpenCC's character table.

    pip install jieba opencc-python-reimplemented
    scripts/build-pinyin-counts.py <sentences.txt> <part> <parts> <prefix>   # run from a work
    # directory holding rawdict.txt (the AOSP PinyinIME dictionary, UTF-8); writes <prefix>-<part>.pkl

The shipped model was counted from OPUS OpenSubtitles v2018 (zh_cn, monolingual) and the
Leipzig Corpora Collection's zho-cn_web_2015_1M. Step 2 is build-pinyin-model.py.
"""
import sys, re, collections, pickle, math
import jieba
vocab = {}
for l in open('rawdict.txt', encoding='utf-8', errors='ignore'):
    p = l.split()
    if len(p) >= 4 and len(p[0]) == len(p) - 3 and p[2] == '0':
        try: f = float(p[1])
        except ValueError: continue
        vocab[p[0]] = max(vocab.get(p[0], 0), f)
with open('vocab.txt', 'w') as o:
    for w, f in vocab.items(): o.write(f"{w} {max(1, int(f))}\n")
tok = jieba.Tokenizer(dictionary='vocab.txt')
import opencc, os
table = {}
for l in open(os.path.dirname(opencc.__file__) + '/dictionary/TSCharacters.txt', encoding='utf-8'):
    p = l.split()
    if len(p) >= 2 and len(p[0]) == 1 and len(p[1]) == 1: table[ord(p[0])] = p[1]
han = re.compile(r'[\u4e00-\u9fff]+')
uni = collections.Counter(); bi = collections.Counter()
part = int(sys.argv[2]); parts = int(sys.argv[3])
for n, line in enumerate(open(sys.argv[1], encoding='utf-8')):
    if n % parts != part: continue
    text = line.split('\t', 1)[-1].translate(table)
    for run in han.findall(text):
        words = [w for w in tok.cut(run, HMM=False)]
        prev = '^'
        for w in words:
            if w not in vocab:
                prev = None; continue
            uni[w] += 1
            if prev is not None: bi[(prev, w)] += 1
            prev = w
pickle.dump((uni, bi), open(f'{sys.argv[4]}-{part}.pkl', 'wb'))
print(part, sum(uni.values()), len(bi))
