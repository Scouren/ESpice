#!/usr/bin/env python3
"""Writes a PDK-style library in the ESPice language (docs/using/language.md)
and a deck that reads it, megabytes in size: the shape of a foundry kit,
which is what a one-pass reader spends its time on. No such file exists in
the tree, so this one is synthetic; its numbers are the two BSIM4 cards of
the corpus's sky130 subset (the seed), one per polarity, so every parameter
name is one ESPice binds.

  python3 -I tools/gen_pdk_esp.py SEED.spice OUT_DIR [--bins 8] [--flavors 4] [--cells 200]
  python3 -I tools/gen_pdk_esp.py --self-test

SEED is tests/conformance/tests/netlist/regression/
ota_buffer_large_step.assets/sky130_fet01v8_tt.spice. Writes
OUT_DIR/pdk_synth.esp.lib and OUT_DIR/pdk_synth.esp:

  pdk_synth.esp.lib  two `.lib` sections (tt, ss); in each, per transistor
      flavour a `.subckt` with BINS x BINS subcircuit-local `.model` cards
      (`name.0`, `name.1`, ...; lmin/lmax/wmin/wmax pick one), each of ~345
      parameters, three of them expressions of the instance's l, w and mult;
      then cells nested four deep (fet < inv, tgate < latch < dff) and one
      `.subckt` defined inside another.
  pdk_synth.esp      `.lib "pdk_synth.esp.lib" tt`, a supply, CELLS cells in
      a chain, `.op`.

Prints the sizes and the counts. The same arguments give the same bytes.
"""
import re
import sys

NUMBER = re.compile(r'[-+]?(?:[0-9]+\.?[0-9]*|\.[0-9]+)(?:[eE][-+]?[0-9]+)?')
SKIP = {'lmin', 'lmax', 'wmin', 'wmax', 'level'}
# Bin edges in metres; each of BINS intervals is [edge k, edge k+1).
L_EDGES = [1.0e-7, 1.5e-7, 1.8e-7, 2.5e-7, 3.5e-7, 5.0e-7, 1.0e-6, 2.0e-6, 8.01e-6]
W_EDGES = [3.0e-7, 4.2e-7, 5.5e-7, 8.4e-7, 1.0e-6, 2.0e-6, 5.0e-6, 1.0e-5, 1.0001e-4]


def seed_card(lines, start):
    """(name, number) pairs of the `.model` card that starts at `lines[start]`; an expression keeps its leading number."""
    pairs = []
    for line in lines[start + 1:]:
        if not line.startswith('+'):
            break
        for key, val in re.findall(r'([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(\{[^}]*\}|\S+)', line[1:]):
            m = NUMBER.match(val.lstrip('{'))
            assert m, (key, val)
            if key.lower() not in SKIP:
                # The language's numbers start with a digit: `.5` is `0.5`.
                pairs.append((key.lower(), re.sub(r'^([-+]?)\.', r'\g<1>0.', m.group(0))))
    return pairs


def model_card(out, name, polarity, k, lo_l, hi_l, lo_w, hi_w, pairs, shift):
    out.append('    .model %s.%d bsim4 type=%s {' % (name, k, polarity))
    out.append('        lmin=%.4e lmax=%.4e wmin=%.4e wmax=%.4e' % (lo_l, hi_l, lo_w, hi_w))
    row = []
    for key, val in pairs:
        if key in ('vth0', 'toxe', 'voff'):
            # As a kit writes mismatch: the card reads the instance's geometry.
            out.append('        %s=(%s+%s+mm_switch*%s__%s_slope/sqrt(l*w*mult))' % (key, val, shift.get(key, '0'), name, key))
            continue
        row.append('%s=%s' % (key, val))
        if len(row) == 6:
            out.append('        ' + ' '.join(row))
            row = []
    if row:
        out.append('        ' + ' '.join(row))
    out.append('    }')


def section(corner, shift, flavors, bins, cards):
    out = ['.lib %s {' % corner, '.param mm_switch = 0']
    fets = []
    for polarity, pairs in (('n', cards['n']), ('p', cards['p'])):
        for f in range(flavors):
            fet = '%sfet_%s' % (polarity, chr(ord('a') + f))
            fets.append(fet)
            for key in ('vth0', 'toxe', 'voff'):
                out.append('.param %s__model__%s_slope = %de-3' % (fet, key, 3 + f))
            out.append('.subckt %s (d g s b) w=1um l=150nm mult=1 {' % fet)
            out.append('    M1 (d g s b) %s__model w=w l=l' % fet)
            k = 0
            for i in range(bins):
                for j in range(bins):
                    model_card(out, fet + '__model', polarity, k, L_EDGES[i], L_EDGES[i + 1], W_EDGES[j], W_EDGES[j + 1], pairs, shift)
                    k += 1
            out.append('}')
    n, p = fets[0], fets[flavors]
    out += [
        '.subckt inv (a y vdd vss) wn=1um wp=2um ln=150nm {',
        '    Xn (y a vss vss) %s w=wn l=ln' % n,
        '    Xp (y a vdd vdd) %s w=wp l=ln' % p,
        '}',
        '.subckt tgate (a y c cb vdd vss) wn=1um wp=2um {',
        '    Xn (a c y vss) %s w=wn l=150nm' % n,
        '    Xp (a cb y vdd) %s w=wp l=150nm' % p,
        '}',
        '.subckt latch (d q c cb vdd vss) {',
        '    Xt  (d m c cb vdd vss) tgate',
        '    Xi1 (m q vdd vss) inv',
        '    Xi2 (q fb vdd vss) inv wn=420nm wp=840nm',
        '    Xf  (fb m cb c vdd vss) tgate wn=420nm wp=840nm',
        '}',
        '.subckt dff (d q clk vdd vss) {',
        '    Xc1 (clk cb vdd vss) inv',
        '    Xc2 (cb c vdd vss) inv',
        '    Xm  (d mq cb c vdd vss) latch',
        '    Xs  (mq q c cb vdd vss) latch',
        '}',
        '.subckt ring3 (y vdd vss) {',
        '    .subckt stage (a y vdd vss) wn=1um {',
        '        Xi (a y vdd vss) inv wn=wn wp=2*wn',
        '    }',
        '    X1 (y n1 vdd vss) stage',
        '    X2 (n1 n2 vdd vss) stage wn=2um',
        '    X3 (n2 y vdd vss) stage wn=5um',
        '}',
        '}',
    ]
    return out


def self_test():
    """Oracle: by hand, on a two-card seed: the card counts, the rewritten numbers, the block structure, and two runs agreeing."""
    import os
    import tempfile
    seed = ['* seed', '.model n.1 nmos', '+ lmin = 1e-7 level = 54.0 vth0 = {0.5+x} k1 = .5', '+ toxe = 4e-9 voff = -.1', '.model p.1 pmos', '+ vth0 = -0.6 toxe = 4e-9 voff = -0.1 k1 = 0.4']
    assert seed_card(seed, 1) == [('vth0', '0.5'), ('k1', '0.5'), ('toxe', '4e-9'), ('voff', '-0.1')], seed_card(seed, 1)
    with tempfile.TemporaryDirectory() as d:
        open(os.path.join(d, 'seed'), 'w').write('\n'.join(seed) + '\n')
        texts = []
        for _ in range(2):
            main(['gen', os.path.join(d, 'seed'), d, '--bins', '2', '--flavors', '1', '--cells', '4'])
            texts.append((open(os.path.join(d, 'pdk_synth.esp.lib')).read(), open(os.path.join(d, 'pdk_synth.esp')).read()))
        assert texts[0] == texts[1], 'two runs differ'
        lib, top = texts[0]
    lines = lib.split('\n')
    assert lines[0] == '.espice 1' and top.startswith('.espice 1\n.title "'), lines[0]
    # 2 polarities x 1 flavour x 2x2 bins, in each of the two sections.
    assert sum(1 for line in lines if line.startswith('    .model ')) == 16
    assert sum(1 for line in lines if line.startswith('.lib ')) == 2
    assert '    .model nfet_a__model.3 bsim4 type=n {' in lines and '    .model pfet_a__model.0 bsim4 type=p {' in lines
    assert '        vth0=(0.5+0+mm_switch*nfet_a__model__vth0_slope/sqrt(l*w*mult))' in lines
    assert '        vth0=(-0.6+0.03+mm_switch*pfet_a__model__vth0_slope/sqrt(l*w*mult))' in lines
    assert '        k1=0.5' in lines and not any(' .' in line or '=.' in line for line in lines if not line.startswith(('.', '    .', '        .')))
    assert lib.count('{') == lib.count('}')
    assert top.count('\nX') == 6 and top.endswith('.op\n'), top
    print('ok')


def main(argv):
    if argv[1:] == ['--self-test']:
        return self_test()
    opts = {'--bins': 8, '--flavors': 4, '--cells': 200}
    args = []
    it = iter(argv[1:])
    for a in it:
        if a in opts:
            opts[a] = int(next(it))
        else:
            args.append(a)
    if len(args) != 2 or not 1 <= opts['--bins'] <= 8 or not 1 <= opts['--flavors'] <= 26:
        sys.exit(__doc__)
    lines = open(args[0], encoding='utf-8').read().split('\n')
    starts = [i for i, line in enumerate(lines) if line.lower().startswith('.model ')]
    cards = {'n': seed_card(lines, next(i for i in starts if lines[i].lower().endswith(' nmos'))),
             'p': seed_card(lines, next(i for i in starts if lines[i].lower().endswith(' pmos')))}
    lib = ['.espice 1', '// Synthetic PDK-style library: gen_pdk_esp.py --bins %d --flavors %d' % (opts['--bins'], opts['--flavors'])]
    lib += section('tt', {}, opts['--flavors'], opts['--bins'], cards)
    lib += section('ss', {'vth0': '0.03', 'toxe': '1e-10'}, opts['--flavors'], opts['--bins'], cards)
    top = ['.espice 1', '.title "Synthetic PDK-style deck: %d cells over pdk_synth.esp.lib"' % opts['--cells'],
           '.lib "pdk_synth.esp.lib" tt', 'Vdd (vdd 0) vsource 1.8V', 'Vclk (clk 0) vsource 0.9V', 'Vin (n0 0) vsource 0.9V']
    for i in range(opts['--cells']):
        kind = i % 4
        if kind == 0:
            top.append('Xd%d (n%d n%d clk vdd 0) dff' % (i, i, i + 1))
        elif kind == 1:
            top.append('Xi%d (n%d n%d vdd 0) inv wn=%s wp=%s' % (i, i, i + 1, ('420nm', '1um', '2um', '5um')[i // 4 % 4], ('840nm', '2um', '5um', '10um')[i // 4 % 4]))
        elif kind == 2:
            top.append('Xr%d (r%d vdd 0) ring3' % (i, i))
            top.append('Xj%d (n%d n%d vdd 0) inv' % (i, i, i + 1))
        else:
            top.append('Xl%d (n%d n%d clk cb%d vdd 0) latch' % (i, i, i + 1, i))
            top.append('Xk%d (clk cb%d vdd 0) inv' % (i, i))
    top.append('.op')
    out_dir = args[1].rstrip('/')
    for name, text in (('pdk_synth.esp.lib', lib), ('pdk_synth.esp', top)):
        data = '\n'.join(text) + '\n'
        open('%s/%s' % (out_dir, name), 'w', encoding='utf-8').write(data)
        print('%s: %d bytes, %d lines' % (name, len(data.encode()), len(text)))
    print('%d parameters per n card, %d per p card; %d model cards per section' % (
        len(cards['n']), len(cards['p']), 2 * opts['--flavors'] * opts['--bins'] ** 2))


if __name__ == '__main__':
    main(sys.argv)
