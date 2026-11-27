"""Counts corpus decks by four syntactic facts. Read-only. Usage: python3 -I corpus_counts.py <dir> [suffix...]"""
import os, re, sys
root = sys.argv[1]
suffixes = tuple(sys.argv[2:]) or (".sp",)
def cards(path):
    """Logical cards: the title dropped, comments dropped, `+` continuations joined, lower-cased."""
    out = []
    lines = open(path, errors="replace").read().split("\n")
    for raw in lines[1:]:
        s = raw.strip()
        if not s or s.startswith("*"): continue
        if s.startswith("+") and out: out[-1] += " " + s[1:].strip(); continue
        out.append(s.lower())
    return out
hits = {"if_in_subckt": [], "nested_subckt": [], "x_with_m": [], "param_in_top_if": []}
n = 0
for dp, _, fn in os.walk(root):
    for f in sorted(fn):
        if not f.endswith(suffixes): continue
        n += 1
        p = os.path.join(dp, f)
        depth = 0; ifs = 0; seen = set()
        for c in cards(p):
            w = c.split(None, 1)[0]
            if w in (".subckt", ".macro"):
                if depth > 0: seen.add("nested_subckt")
                depth += 1
            elif w in (".ends", ".eom"): depth = max(0, depth - 1)
            elif w == ".if":
                if depth > 0: seen.add("if_in_subckt")
                else: ifs += 1
            elif w == ".endif":
                if depth == 0: ifs = max(0, ifs - 1)
            elif w in (".param", ".parameter", ".parameters") and depth == 0 and ifs > 0: seen.add("param_in_top_if")
            elif c[0] == "x" and re.search(r"(?<![\w.])m\s*=", c): seen.add("x_with_m")
        for k in seen: hits[k].append(os.path.relpath(p, root))
print("decks:", n, "suffixes:", suffixes)
for k, v in hits.items(): print(f"{k}: {len(v)}", sorted(v)[:3])
