#!/usr/bin/env python3
"""Evidence for the VerA digital-bridge change (D1-D5), run through an espice.

usage: bridge.py ESPICE expect DECK...   D1: each deck against its .expected.json
       bridge.py ESPICE metrics          D2-D5: the table in README.md
       bridge.py ESPICE twin             d2_plain.sp against its analog twin d2_twin.sp

Each deck runs from its own directory with a fresh ESPICE_CACHE (the model
cache key does not hash VerA's sources) and ZP_TRAN_STATS=1; the waveform is
read from `-r out.csv --format=csv`. Exit status 1 when any check fails.
"""
import json, math, os, re, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))


def run(espice, deck):
    """(columns, stats) of one deck: columns name -> list of floats."""
    with tempfile.TemporaryDirectory() as cache, tempfile.TemporaryDirectory() as out:
        csv = os.path.join(out, "out.csv")
        env = dict(os.environ, ESPICE_CACHE=cache, ZP_TRAN_STATS="1")
        p = subprocess.run([espice, "-b", "--format=csv", "-r", csv, os.path.basename(deck)],
                           cwd=os.path.dirname(os.path.abspath(deck)), env=env,
                           capture_output=True, text=True)
        if p.returncode != 0:
            raise SystemExit(f"{deck}: espice exit {p.returncode}\n{p.stderr[-2000:]}")
        lines = open(csv).read().split("\n")
    head = lines[0].split(",")
    rows = [list(map(float, l.split(","))) for l in lines[1:] if l.strip()]
    cols = {h: [r[i] for r in rows] for i, h in enumerate(head)}
    stats = {}
    for m in re.finditer(r"tran-stats: (.*)", p.stderr):
        line = m.group(1)
        for k in ("accepted", "attempts", "nr_iters", "bp_landings"):
            stats[k] = int(re.search(rf"\b{k}=(\d+)", line).group(1))
        rej = re.search(r"rej\[newton=(\d+) lte=(\d+) state=(\d+) vpi=(\d+)\]", line)
        stats["rej_newton"], stats["rej_lte"], stats["rej_state"], stats["rej_vpi"] = map(int, rej.groups())
    return cols, stats


def interp(xs, ys, x):
    """Linear interpolation of the samples (xs, ys) at x."""
    for i in range(1, len(xs)):
        if xs[i] >= x:
            if xs[i] == xs[i - 1]:
                return ys[i]
            return ys[i - 1] + (ys[i] - ys[i - 1]) * (x - xs[i - 1]) / (xs[i] - xs[i - 1])
    return ys[-1]


def expect(espice, deck):
    """Failures of `deck` against its .expected.json plots."""
    exp = json.load(open(deck[:-3] + ".expected.json"))["expect"]
    cols, _ = run(espice, deck)
    bad = []
    for plot in exp["plots"]:
        if plot["match"] == "samples":
            xname = plot["axis"]["name"]
            at = plot["axis"]["values"]
            for name, c in plot["columns"].items():
                for x, want in zip(at, c["values"]):
                    got = interp(cols[xname], cols[name], x)
                    if not abs(got - want) <= c["atol"] + c["rtol"] * abs(want):
                        bad.append(f"{name}@{x:g}: {got!r} != {want!r}")
        elif plot["match"] == "exact":
            for name, c in plot["columns"].items():
                if len(cols[name]) != plot["row_count"]:
                    bad.append(f"{name}: {len(cols[name])} rows != {plot['row_count']}")
                for got, want in zip(cols[name], c["values"]):
                    if not abs(got - want) <= c["atol"] + c["rtol"] * abs(want):
                        bad.append(f"{name}: {got!r} != {want!r}")
        else:
            bad.append(f"match {plot['match']} not handled")
    if exp.get("finite_values_required"):
        if any(not math.isfinite(v) for c in cols.values() for v in c):
            bad.append("a non-finite value")
    return bad


def ramp_starts(t, v, lo, hi):
    """The sample times each ramp of v between levels lo and hi starts at:
    the last sample at the old level before one strictly between them."""
    tol = 1e-9 * (hi - lo)
    starts = []
    for i in range(1, len(t)):
        mid = lo + tol < v[i] < hi - tol
        was = abs(v[i - 1] - lo) <= tol or abs(v[i - 1] - hi) <= tol
        if mid and was:
            starts.append(t[i - 1])
    return starts


def metrics(espice):
    ok = True
    rows = []
    # D2: the metamorphic pair.
    pc, ps = run(espice, os.path.join(HERE, "d2_plain.sp"))
    cc, cs = run(espice, os.path.join(HERE, "d2_clock.sp"))
    common = sorted(set(pc["time"]) & set(cc["time"]))
    pv = dict(zip(pc["time"], pc["v(q)"]))
    cv = dict(zip(cc["time"], cc["v(q)"]))
    dv = max(abs(pv[x] - cv[x]) for x in common)
    d2 = dv <= 1e-9 and ps["accepted"] == cs["accepted"]
    ok &= d2
    rows.append(("D2 plain", ps, ""))
    rows.append(("D2 clock", cs, f"common={len(common)} max|dv|={dv:.3g} V {'PASS' if d2 else 'FAIL'}"))
    # D3: ramp starts against the exact crossings; landings against output edges.
    c, s = run(espice, os.path.join(HERE, "d3_div8.sp"))
    hi = 5 * 1000 / 1001
    starts = ramp_starts(c["time"], c["v(q)"], 0.0, hi)
    exact = [5e-9 + 20e-9 * k for k in (3, 7, 11, 15)]
    err = [a - b for a, b in zip(starts, exact)]
    d3 = len(starts) == len(exact) and all(0 <= e <= 20e-12 for e in err)
    ok &= d3
    rows.append(("D3 div8", s, f"edges={len(starts)} start-exact={[f'{e * 1e12:.2f}ps' for e in err]} {'PASS' if d3 else 'FAIL'}"))
    # D4: rejections per waking crossing (rising crossings of 3 V).
    tff = os.path.join(HERE, "../../tests/conformance/tests/netlist/hdl/verilog_tff_hysteresis.sp")
    for name, deck, waking in (("D4 tff_hysteresis", tff, 3), ("D4 tff100", os.path.join(HERE, "d4_tff100.sp"), 100)):
        c, s = run(espice, deck)
        per = s["rej_state"] / waking
        d4 = per <= 1
        ok &= d4
        rows.append((name, s, f"waking={waking} rej_state/waking={per:.2f} {'PASS' if d4 else 'FAIL'}"))
    # D5: one landing per bus update, plus the ramps' common end.
    c, s = run(espice, os.path.join(HERE, "d5_bus.sp"))
    updates = 9  # 10, 20, ..., 90 ns
    d5 = s["bp_landings"] <= 2 * updates
    ok &= d5
    rows.append(("D5 bus", s, f"updates={updates} landings/update={s['bp_landings'] / updates:.2f} {'PASS' if d5 else 'FAIL'}"))
    print("| deck | accepted | attempts | nr_iters | rej[state] | rej[lte] | bp_landings | check |")
    print("|---|---|---|---|---|---|---|---|")
    for name, s, note in rows:
        print(f"| {name} | {s['accepted']} | {s['attempts']} | {s['nr_iters']} | {s['rej_state']} | {s['rej_lte']} | {s['bp_landings']} | {note} |")
    return ok


def twin(espice):
    """The `.v` deck against its analog twin: step counts, and the largest
    difference of v(q) at the twin's sample times (the `.v` run interpolated).
    Run at the default tolerances and again at reltol = 1e-5: a difference
    that shrinks with the tolerance is the solver's, not the twin's."""
    print("| deck | reltol | accepted | attempts | nr_iters | rej[state] | rej[lte] | bp_landings | check |")
    print("|---|---|---|---|---|---|---|---|---|")
    for reltol in (None, "1e-5"):
        made = []
        try:
            decks = []
            for name in ("d2_plain.sp", "d2_twin.sp"):
                path = os.path.join(HERE, name)
                if reltol:
                    text = open(path).read().replace(".tran ", f".options reltol={reltol}\n.tran ")
                    path = os.path.join(HERE, name[:-3] + "_tight.tmp.sp")
                    open(path, "w").write(text)
                    made.append(path)
                decks.append(path)
            dc, ds = run(espice, decks[0])
            tc, ts = run(espice, decks[1])
        finally:
            for path in made:
                os.remove(path)
        dv = max(abs(interp(dc["time"], dc["v(q)"], x) - v) for x, v in zip(tc["time"], tc["v(q)"]))
        for name, s, note in (("D2 plain (.v)", ds, f"max abs dv against the twin = {dv:.3g} V"), ("D2 twin (PULSE)", ts, "")):
            print(f"| {name} | {reltol or 'default'} | {s['accepted']} | {s['attempts']} | {s['nr_iters']} | {s['rej_state']} | {s['rej_lte']} | {s['bp_landings']} | {note} |")
    return True


def main():
    espice, mode = sys.argv[1], sys.argv[2]
    if mode == "expect":
        ok = True
        for deck in sys.argv[3:]:
            bad = expect(espice, deck)
            print(("PASS " if not bad else "FAIL ") + deck)
            for b in bad:
                print("    " + b)
            ok &= not bad
        sys.exit(0 if ok else 1)
    if mode == "metrics":
        sys.exit(0 if metrics(espice) else 1)
    if mode == "twin":
        sys.exit(0 if twin(espice) else 1)
    raise SystemExit(__doc__)


if __name__ == "__main__":
    main()
