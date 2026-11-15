#!/usr/bin/env python3
"""Writes the RC ladder of tests/conformance/tests/netlist/stress/
scaling_rc_ladder_100k.sp in the ESPice language (docs/using/language.md),
line for line: the same title, the same cards in the same order, the same
values. The legacy deck is read, so the two cannot drift apart.

  python3 -I tools/gen_ladder_esp.py LEGACY.sp OUT.esp
  python3 -I tools/gen_ladder_esp.py --self-test

Refuses any legacy line it has no rule for. Prints the line counts.
"""
import re
import sys

PULSE = re.compile(r'^(V\w+) (\w+) (\w+) DC (\S+) PULSE\((\S+) (\S+) (\S+) (\S+) (\S+) (\S+) (\S+)\)$')
RES = re.compile(r'^(R\w+) (\w+) (\w+) (\S+)$')
CAP = re.compile(r'^(C\w+) (\w+) (\w+) (\S+)$')
TRAN = re.compile(r'^\.tran (\S+) (\S+)$')


def unit(value, suffix):
    """A legacy number with the language's unit: 1n -> 1ns, 1p -> 1pF, 1k stays 1k."""
    assert re.fullmatch(r'[0-9.]+[afpnumk]?', value), value
    return value if value in ('0',) else value + suffix


def convert(lines):
    out = ['.espice 1', '.title "%s"' % lines[0]]
    assert '"' not in lines[0]
    for line in lines[1:]:
        if line.startswith('*'):
            out.append('//' + line[1:])
        elif m := PULSE.match(line):
            name, p, n, dc, v1, v2, td, tr, tf, pw, per = m.groups()
            out.append('%s (%s %s) vsource dc=%s pulse(%s, %s, td=%s, tr=%s, tf=%s, pw=%s, per=%s)' % (
                name, p, n, dc, v1, unit(v2, 'V'), unit(td, 's'), unit(tr, 's'), unit(tf, 's'), unit(pw, 's'), unit(per, 's')))
        elif m := RES.match(line):
            out.append('%s (%s %s) resistor %s' % m.groups())
        elif m := CAP.match(line):
            name, p, n, c = m.groups()
            out.append('%s (%s %s) capacitor %s' % (name, p, n, unit(c, 'F')))
        elif m := TRAN.match(line):
            out.append('.tran stop=%s step=%s' % (unit(m.group(2), 's'), unit(m.group(1), 's')))
        elif line == '.end':
            pass  # the language has no .end
        else:
            sys.exit('gen_ladder_esp: no rule for the line: %r' % line)
    return out


def self_test():
    """Oracle: each language line written by hand from the Legacy column of docs/using/language.md."""
    legacy = ['* RC ladder', '* note', 'Vin in 0 DC 0 PULSE(0 1 0 1n 1n 50n 100n)', 'R1 in n1 1k', 'C1 n1 0 1p', '.tran 1n 200n', '.end']
    want = ['.espice 1', '.title "* RC ladder"', '// note', 'Vin (in 0) vsource dc=0 pulse(0, 1V, td=0, tr=1ns, tf=1ns, pw=50ns, per=100ns)',
            'R1 (in n1) resistor 1k', 'C1 (n1 0) capacitor 1pF', '.tran stop=200ns step=1ns']
    assert convert(legacy) == want, convert(legacy)
    try:
        convert(['t', 'L1 a b 1n'])
    except SystemExit as e:
        assert 'no rule' in str(e), e
    else:
        raise AssertionError('a line without a rule was accepted')
    print('ok')


def main(argv):
    if argv[1:] == ['--self-test']:
        return self_test()
    if len(argv) != 3:
        sys.exit(__doc__)
    lines = open(argv[1], encoding='utf-8').read().split('\n')
    if lines[-1] == '':
        lines.pop()
    out = convert(lines)
    open(argv[2], 'w', encoding='utf-8').write('\n'.join(out) + '\n')
    print('%d legacy lines -> %d lines' % (len(lines), len(out)))


if __name__ == '__main__':
    main(sys.argv)
