# The ESPice netlist language

ESPice's netlist format. It keeps SPICE's vocabulary (`.tran`, `.meas`,
`.param`, `.model`, `pulse`, `v(out)`) and gives it one regular grammar:
every setting has a name and a type, a device's kind comes from the model
it names, and nothing is read by position unless this page says so.

```espice
.title "Inverter delay across process"

.lib "pdk.lib" tt                     // one section of a library
.option reltol=1e-4 temp=27C

.param vdd = 1.8V
.param wn  = agauss(420nm, 5nm, 3)

.subckt inv (in out vdd vss) wn=420nm wp=1um {
    Mn (out in vss vss) nch w=wn l=150nm
    Mp (out in vdd vdd) pch w=wp l=150nm
}

Vdd (vdd 0)        vsource   dc=vdd
Vin (in 0)         vsource   wave=pulse(0, vdd, td=1ns, tr=20ps, tf=20ps, pw=2ns, per=4ns)
X1  (in out vdd 0) inv       wn=wn
Cl  (out 0)        capacitor c=5fF

.tran stop=8ns step=10ps sweep=monte(200)

.meas tran tphl = delay(cross(v(out), vdd/2, fall=1), cross(v(in), vdd/2, rise=1))
.meas tran ipk  = max(i(Vdd), from=1ns)
.probe v(out) i(Vdd)
```

ESPice reads this language and no other. A deck or a library in another
dialect, ngspice's and HSPICE's included, is translated first with
SpiceRack ([Dialects](dialects.md)); [Coming from SPICE](#moving) lists
the main spellings.

This page defines what each statement means. Where a statement replaces a
SPICE card, the card is named under **SPICE** for readers who know it: a
pointer, not the definition.

## Files and statements { #files }

```text
file       = statement...
statement  = instance | directive
instance   = name "(" nodes ")" master setting... [ "{" setting... "}" ]
directive  = "." word item... [ "{" setting... "}" | "{" statement... "}" ]
item       = subject | setting
setting    = key "=" value | flag
```

- **No first line.** A file starts with its first statement. There is no
  title line and no `.end`: the file ends where it ends. `.title "text"`
  names the deck.
- **Lines.** A statement ends at the end of its line. It continues over
  lines inside `( )` and `[ ]`, and its settings may move into a `{ }`,
  where line breaks are free. There is no `+` line.
- **Comments.** `//` to the end of the line.
- **Blocks.** `.subckt`, `.section`, `.if`, `.elseif`, `.else` and
  `.alter` own a block of statements between `{` and `}`. Every line of a
  file is an instance or a directive.
- **Order.** A directive's subjects come in the order its signature
  gives; its settings come in any order, before, between or after them.
- **Case.** Names of nodes, instances, models, subcircuits and parameters
  ignore case. Directives, masters, functions, keys and enum values are
  written in lower case. Prefixes and units of numbers are case-sensitive.

```espice
.model nch bsim4 type=n {
    vth0 = 0.45
    tox  = 4n
}
X1 (in out
    vdd 0) inv wn=1um
```

### Names { #names }

A name is a letter or `_` followed by letters, digits, `_`, `.`, `$`, `#`
and `!`. A node may also be a number (`0`, `12`). `0`, `gnd` and `ground`
are ground. Any other spelling is written in double quotes where a name is
expected: `"net<3>"`. A quoted name may not hold a blank, `(`, `)`, `,`,
`=`, a quote or a brace, and may not be empty.

An instance name is free: `load`, `M1` and `Rbias` are all fine, and the
first letter means nothing. Two instances of one subcircuit, or of the top
level, may not share a name. Inside a subcircuit instance a name is the
instance path joined by dots: `x1.m1`, `x1.out`.

### Numbers and units { #numbers }

```text
number = digits [ "." digits ] [ ("e"|"E") ["+"|"-"] digits ] [ prefix ] [ unit ]
```

| Prefix | `a` | `f` | `p` | `n` | `u` | `m` | `k` | `M` | `G` | `T` |
|---|---|---|---|---|---|---|---|---|---|---|
| Factor | 1e-18 | 1e-15 | 1e-12 | 1e-9 | 1e-6 | 1e-3 | 1e3 | 1e6 | 1e9 | 1e12 |

| Unit | `V` | `A` | `s` | `Hz` | `Ohm` | `S` | `F` | `H` | `m` | `C` | `deg` | `%` |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| Quantity | voltage | current | time | frequency | resistance | conductance | capacitance | inductance | length | temperature, °C | angle | ratio, ×0.01 |

`1.8V`, `10ns`, `5fF`, `1MHz`, `2.2kOhm`, `150nm`, `27C`, `90deg`, `5%`.
A lone letter that is a prefix is the prefix: `1m` is 1e-3, `1mm` is a
millimetre. A number starts with a digit: write `0.5`, not `.5`. A sign is
an operator: `-1.8V` is a literal, the sign and the number.

Three rules keep a SPICE habit from turning into a wrong number:

- `M` is mega and `m` is milli. A bare `M` with no unit is refused: write
  `1MHz`, `1MOhm` or `1e6`.
- `meg`, `mil`, `x` and an upper-case `K`, `U`, `N`, `P` are refused, each
  with the spelling to use. So is a prefix before `%` (`5k%`).
- `1F` is one farad. It reads, with a warning that femto is `1f` or `1fF`.

A number's value is its mantissa times its prefix's factor; the unit does
not change it: `5fF` is 5e-15, `1MHz` is 1e6, `5%` is 0.05. `%` is only
this unit: the remainder of a division is `mod(a, b)`.

### Types { #types }

Every slot on this page has one of these types.

| Type | Written | Checked |
|---|---|---|
| quantity (`voltage`, `current`, `time`, `frequency`, `resistance`, `conductance`, `capacitance`, `inductance`, `length`, `temperature`, `angle`, `ratio`) | a number, with or without its unit, or an expression | a unit that is not the slot's is an error: `c=10pH`, `stop=1.8V` |
| `real`, `integer` | a number or an expression | a unit is an error (a `real` takes `%`); an integer slot also refuses a fraction |
| `flag` | the bare key: `uic` | giving it a value is an error |
| enum | one of the listed words: `method=gear` | any other word is an error |
| `string` | `"text"`; inside it `\"` is a quote and `\\` a backslash | any other `\` is an error; a string is on one line |
| `node` | a name or a number | |
| `probe` | `v(n)`, `v(a, b)`, `i(name)`, `op(instance, variable)`; of an `.ac` result also `vdb`, `vm`, `vp`, `vr`, `vi` | |
| reference | the name of an instance, model, subcircuit, parameter or measurement | resolved when the deck is built |
| `range` | `lin(...)`, `dec(...)`, `oct(...)` or a list ([Ranges](#ranges)) | |
| `wave` | `pulse(...)` and the others ([Waveforms](#waves)) | |
| list | `[a, b, c]` | each element by the slot's element type |
| pair | `(a, b)` | |

Commas are required between the elements of a list, of a pair and between
the arguments of a call; a comma may follow the last one. Blanks separate
nodes and settings. A name directly followed by `(` is a call: `sqrt(x)`.

A parameter keeps the unit of the literal that defines it, so after
`.param vdd = 1.8V` the setting `stop=vdd` is an error. The check is
deliberately shallow: a number without a unit fits every quantity, and so
does anything computed (`vdd/2`, `2*l`). No expression is ever refused for
its units.

A unit on a parameter of a model, of a Verilog-A module or of a
subcircuit instance (`w=1um`) is read and not checked: those parameters
carry no declared quantity.

**Signatures.** A statement's signature on this page reads: `<name>` a
subject, given by position; `key=` a required setting; `[key=]` an
optional one; `[flag]` a flag; `name=value...` settings whose names the
statement does not fix; `{ ... }` a block. A key is given at most once.

## Expressions { #expressions }

A value is an expression. It may contain blanks; it ends where the next
token cannot continue it. Parentheses group, and carry an expression over
lines.

Operators, loosest binding first; all but the first and the last group to
the left:

| | Operators | |
|---|---|---|
| 1 | `cond ? a : b` | groups to the right |
| 2 | `\|\|` | |
| 3 | `&&` | |
| 4 | `==` `!=` | |
| 5 | `<` `<=` `>` `>=` | |
| 6 | `+` `-` | |
| 7 | `*` `/` | |
| 8 | `-x` `+x` `!x` | a sign or a negation |
| 9 | `**` (power) | groups to the right; binds tighter than a sign on its left: `-a**2` is `-(a**2)`, and `a**-b` reads |

A comparison and a logic operator give 1 or 0. Nesting goes 256 levels deep.

| | |
|---|---|
| Functions | `sqrt exp ln log log10 abs floor ceil min max pow pwr sin cos tan atan tanh sinh cosh asin acos asinh acosh atanh sgn nint sqr int idiv mod` |
| Statistics | `agauss gauss aunif unif limit` ([Statistics](#statistics)) |
| In a parameter, or a device or model value, also | `temper`, the circuit temperature in °C |
| In a behavioural source only | `v(n)`, `v(a, b)`, `i(name)`, `time`, and `u uramp u2 eq0 ne0 gt0 lt0 ge0 le0 pwl ddt` |

A function has one meaning wherever it stands:

- `x ** y` and `pow(x, y)` are the real power. A negative base with a
  fractional exponent has no real value: it fails the deck in a parameter
  and is not defined in a behavioural source. There, an exponent that is
  not a constant needs a base known to be 0 or more: `abs(x)`, `sqrt(x)`,
  `exp(x)` or a constant ≥ 0; any other base is refused (E4003).
- `pwr(x, y)` is sign(x)·|x|^y.
- `mod(a, b)` is a − b·trunc(a/b). `idiv(a, b)` is trunc(|a/b|):
  `idiv(-7, 2)` is 3. `int(x)` drops the fraction, `nint(x)` rounds to the
  nearest whole number, `sqr(x)` is x·x and `sgn(x)` is −1, 0 or 1.
- `log` is the natural logarithm, as `ln`; `log10` is base 10.
- `min` and `max` take two arguments.
- `u(x)` is 1 for x > 0, 0.5 at 0 and 0 below; `uramp(x)` is x for x > 0 and 0
  otherwise; `u2(x)` is 0 below 0, x up to 1 and 1 above; `eq0 ne0 gt0 lt0
  ge0 le0` are 1 when x compares so with 0, else 0; `pwl(x, x1, y1, x2,
  y2, ...)` is the piecewise-linear table through the points, its end
  segments extended; `ddt(x)` is the time derivative of x.

`^`, `<>`, `\`, `%` as an operator, `'...'`, `{...}` and `ternary_fcn` are
not in the language: use `**`, `!=`, `idiv`, `mod`, parentheses and `?:`.

## Instances { #instances }

```text
name (nodes) master setting...
```

`nodes` are node names in the master's port order, separated by blanks,
not commas. `master` is a [primitive](#primitives), a `.model`, a
`.subckt` or a Verilog-A module. Every setting is written with its key:
`resistor r=1k`.

```espice
R1  (in out)                resistor r=1k
M1  (out in 0 0)            nch w=1um l=180nm
X1  (in out vdd 0)          inv wn=2um
D1  (a k)                   dmod area=2
N1  (d g s b)               psp103va w=1um
Q1  (c b e)                 q1 area=2
J1  (d g s)                 jm
Z1  (d g s)                 zm area=2
S1  (p n cp cn)             sw1 initial=on
W1  (p n)                   cs1 probe=Vsense initial=off
O1  (a 0 b 0)               lt
Y1  (a 0 b 0)               tx
P1  (i1 i2 0 o1 o2 0)       cp
U1  (a b 0)                 rc l=1mm
```

A primitive's name is reserved: no model or subcircuit may take it.

The ports of a modelled device are its device's own, in the device's
order; [Devices](devices.md) lists each. By the kind of the model:

| Model kind | Ports, in order |
|---|---|
| MOSFET | `d g s b` |
| VDMOS | `d g s` |
| BJT | `c b e`, then `s` when given |
| diode | `a k` |
| JFET, MESFET, HFET | `d g s` |
| voltage-controlled switch | `p n cp cn` |
| current-controlled switch | `p n`, with `probe=` naming the sensing source |
| resistor, capacitor, inductor | `p n` |
| LTRA, TXL line | `a1 b1 a2 b2` |
| URC line | `n1 n2 n3` |
| S-parameter block | 1 to 4 ports and a reference |
| W line | its conductors' near ends, a reference, their far ends, a reference |
| subcircuit | the names it declares, in its order |
| CPL lines, a Verilog-A module | the module's own order |

Settings of a modelled device are its instance parameters (`w=`, `l=`,
`area=`, `m=`, ...). A switch also takes `initial=on|off`, and any device
that has one, the flag `off`.

**SPICE.** The device card of the model's kind: `M1 d g s b nch w=1u
l=180n`, `X1 in out vdd 0 inv wn=2u`, `W1 p n Vsense swmod OFF`.

### Primitives { #primitives }

The masters that need no model.

| Master | Ports | Settings | SPICE |
|---|---|---|---|
| `resistor` | `p n` | `r=` resistance; `tc1` `tc2` `m` and the device's other parameters | `R1 p n r tc1=...` |
| `capacitor` | `p n` | `c=` capacitance; `ic` voltage; `m` | `C1 p n c ic=...` |
| `inductor` | `p n` | `l=` inductance; `ic` current; `m` | `L1 p n l ic=...` |
| `mutual` | none | `k=` coupling; `inductors=[L1, L2]` | `K1 L1 L2 k` |
| `vsource` | `p n` | `dc` `wave` `ac` `acphase` `port` `z0` `distof1` `distof2` `hblin_h` `hblin_s` ([Sources](#sources)) | `V1 p n DC ... AC ...` |
| `isource` | `p n` | `dc` `wave` `ac` `acphase` `m` `distof1` `distof2` | `I1 p n DC ... AC ...` |
| `vcvs` | `p n cp cn` | `gain=` | `E1 p n cp cn gain` |
| `vccs` | `p n cp cn` | `gm=` conductance; `m` | `G1 p n cp cn gm` |
| `cccs` | `p n` | `gain=`; `probe=` a voltage source | `F1 p n Vsense gain` |
| `ccvs` | `p n` | `r=` resistance; `probe=` a voltage source | `H1 p n Vsense r` |
| `bsource` | `p n` | `v=` or `i=` an expression ([Behavioural sources](#behavioural)); `tc1` `tc2`, and `m` with `i=` | `B1 p n V={...}` |
| `tline` | `a1 b1 a2 b2` | `z0=` resistance; `td=` time, or `f=` frequency with `nl` | `T1 a1 b1 a2 b2 Z0= TD=` |

`r`, `c`, `l`, `k`, `gain`, `gm`, `z0` and each `probe` are required. A
`mutual`'s `inductors=` names exactly two inductors. A `tline` takes
exactly one of `td` and `f`; `nl` needs `f`. The value of a
`resistor`, `capacitor` or `inductor` is a number or a parameter
expression; one that reads the circuit is a `bsource`.

```espice
R1  (a b)        resistor  r=1k tc1=1e-3
C1  (a 0)        capacitor c=1pF ic=0.9V
K1  ()           mutual    k=0.99 inductors=[L1, L2]
E1  (out 0 a b)  vcvs      gain=2
F1  (out 0)      cccs      gain=5 probe=Vsense
T1  (a 0 b 0)    tline     z0=50Ohm td=1ns
L1  (a b)        inductor  l=1nH ic=1mA
G1  (out 0 a b)  vccs      gm=1mS
H1  (out 0)      ccvs      r=1kOhm probe=Vsense
```

### Sources { #sources }

```text
name (p n) vsource [dc=] [wave=] [ac=] [acphase=] [port= z0=] [distof1=] [distof2=] [hblin_h= hblin_s=]
```

| Key | Type | Meaning |
|---|---|---|
| `dc` | voltage (current on an `isource`) | the operating-point value; 0 when not given |
| `wave` | wave | the value over time ([Waveforms](#waves)) |
| `ac` | voltage or current | small-signal magnitude |
| `acphase` | angle | small-signal phase, default 0 |
| `port` | integer | makes the source S-parameter port `n` for `.sp`, `.lin`, `.hblin` |
| `z0` | resistance | the port's reference impedance, default 50 Ω; it sits in series with the source in every analysis and adds no noise |
| `distof1`, `distof2` | real, or the pair `(mag, phase)` | marks a `.disto` drive tone |
| `hblin_h`, `hblin_s` | integer | the band `.hblin` reads the port in: sign `hblin_s` (1 or −1, default 1) times the input frequency plus `hblin_h` (default 0) times the fundamental; they need `port` on the same source |

`acphase` needs `ac` and `z0` needs `port`. A `port` is a whole number
from 1 to 1024, and a deck's ports are numbered from 1 with none left out;
`z0` is above 0, `hblin_h` a whole number from −1024 to 1024. The source
drives a node of its own behind `z0`, named `<source>#res` (`v(Vp#res)`);
the port's voltage is `p` against `n`. An `isource` takes neither `port`
nor `z0`, and takes `m`, a multiplier. Two `vsource`s on one port number,
with one `z0` and one `n` node, make one balanced port, the first its +
leg; a third is refused.

```espice
Vdd (vdd 0) vsource dc=1.8V
Vin (in 0)  vsource dc=0 ac=1 wave=pulse(0, 1.8V, td=1ns, tr=20ps, tf=20ps, pw=2ns, per=4ns)
Vp  (a 0)   vsource dc=1 port=1 z0=50Ohm
Ib  (0 n1)  isource dc=10uA
```

**SPICE.** `Vin in 0 DC 0 AC 1 PULSE(0 1.8 1n 20p 20p 2n 4n)`;
`Vp a 0 DC 1 portnum 1 z0 50`.

### Waveforms { #waves }

A wave's first two arguments are positional values (volts on a `vsource`,
amperes on an `isource`); the rest are keyed, and one left out takes the
default shown, else 0. A keyed time is a `time`, a frequency a
`frequency` and a phase an `angle` in degrees. A wave's time or frequency is
never negative; given as 0, it takes its default.

| Wave | Value over time | SPICE |
|---|---|---|
| `pulse(v1, v2, td=, tr=, tf=, pw=, per=, phase=)` | `v1` until `td`, a rise to `v2` in `tr`, `v2` for `pw`, a fall to `v1` in `tf`, repeated every `per`. `tr`, `tf` default to the `.tran` step, `pw` and `per` to its stop time, also when 0; `phase` starts the train that far into its period | `PULSE(v1 v2 td tr tf pw per phase)` |
| `sin(vo, va, freq=, td=, theta=, phase=)` | until `td` its value there, `vo` + `va`·sin(`phase`) (so it is continuous), then `vo` + `va`·e^(−`theta`·(t − `td`))·sin(2π·`freq`·(t − `td`) + `phase`). `theta` is the damping in 1/s, a `real`; `freq` omitted or 0 is 1/stop time | `SIN(vo va freq td theta phase)` |
| `exp(v1, v2, td1=, tau1=, td2=, tau2=)` | `v1` until `td1`, an exponential toward `v2` with time constant `tau1` until `td2`, then one back toward `v1` with `tau2`. Omitted or 0, `td1`, `tau1` and `tau2` are the `.tran` step and `td2` is `td1` plus the step | `EXP(v1 v2 td1 tau1 td2 tau2)` |
| `pwl(points=[(t1, v1), (t2, v2), ...], r=, td=)` | straight lines through the points; `r=` repeats from that time; `td=` delays the whole table | `PWL(t1 v1 t2 v2 ...) r= td=` |
| `sffm(vo, va, fm=, mdi=, fc=, td=, phasem=, phasec=)` | `vo` + `va`·sin(2π·`fc`·t + `phasec` + `mdi`·sin(2π·`fm`·t + `phasem`)) after `td`. `fm` defaults to 5/stop time but must be given when a later key is, `mdi`, a `real`, to 90, `fc` (also when 0) to 500/stop time | `SFFM(vo va fm mdi fc td phasem phasec)` |
| `am(va, vo, fm=, fc=, td=, phasec=, phasem=, off=)` | `off` + `va`·(`vo` + sin(2π`fm`t + `phasem`))·sin(2π`fc`t + `phasec`) after `td`, 0 up to it: `va` the amplitude, `vo` the envelope's offset (a `real`), `off` the output's offset (a value, as `va`) | `AM(va vo fm fc td phasec phasem off)` |

```espice
V1 (a 0) vsource wave=sin(0, 1V, freq=1kHz)
V2 (b 0) vsource wave=pwl(points=[(0, 0), (1ns, 1.8V), (2ns, 0)], r=0)
V4 (d 0) vsource wave=pulse(0, 1V, tr=10ps, tf=10ps, pw=1ns, per=2ns, phase=90deg)
V5 (e 0) vsource wave=am(1V, 0.5, fm=1kHz, fc=1MHz, off=0.1V)
```

### Behavioural sources { #behavioural }

```espice
B1 (out 0) bsource v=v(a)*v(b)
B2 (out 0) bsource i=v(ctl) > 0.5 ? 1mA : 0
B3 (out 0) bsource v=laplace(v(in), num=[1], den=[1, 1ms])
```

`v=` makes the source a voltage, `i=` a current; exactly one is given. The
expression reads the circuit through `v(n)`, `v(a, b)`, `i(source)`,
`time` and `temper`; `hertz` is refused there (E4003). Instance
parameters may follow (`tc1=`, `tc2=`, and with `i=` only `m=`: on `v=`
it is E5003). `v()` of a dotted name such as `v(x1.out)` reads a net the
subcircuit has already named, and is refused otherwise (E5016): bring
the net out through a port of the subcircuit.

These forms stand alone as the whole value:

| Form | Meaning | SPICE |
|---|---|---|
| `laplace(v(a, b), num=[...], den=[...])` | the transfer function num(s)/den(s) of the control voltage, coefficients in rising powers of s | `E1 p n LAPLACE a b num / den` |
| `pole(v(a, b), gain, zeros=[(alpha, f), ...], poles=[...])` | the transfer `gain`·(s − z1)…(s − zn) / ((s − p1)…(s − pm)) of the control voltage, each root s = −α + j2πf; at most 8 poles and no more zeros than poles, each complex root with its conjugate; the roots are multiplied out in the order written. Its gain and roots are constants: they may read top-level parameters that no sweep varies, but not a subcircuit's own parameters nor `temper` | `E1 p n POLE a b a z1 ... / b p1 ...`, `gain` = a/b |
| `table(expr, points=[(x1, y1), (x2, y2), ...])` | the piecewise-linear table of an expression through the points, its corners smoothed over a tenth of the shorter segment and its ends held | `E1 p n TABLE {expr} = (x1,y1) ...` |
| `delay(v(a, b), td=)` | the control voltage `td` earlier | `E1 p n DELAY a b TD=` |

## Models { #models }

```text
.model <name> <family> key=value...
```

`family` names the device model. A family with a polarity requires
`type` (`n` or `p`; `npn` or `pnp`), a bare word or a string; without it
the model is E3004, and a number or any other word there is E3012. A
family without a polarity takes `type` as an ordinary parameter where
its model has one: `mosvar`'s `type` and `typep` and `r3_cmc`'s `type`
are dopings, numbers. The other settings are the model's parameters:
numbers and expressions, and where the model takes one, a list `[a, b]`
or a string. `level=` is not a parameter: the family names the model
(E3014). Two families keep it, where it selects physics within the
model: `diode` (`level=1`, or `3`, which takes the area and periphery
from `w` and `l`) and `mesa` (`level=2`, `3` or `4`). `m` and `mfactor`
belong to the instance (`m=` is m parallel copies) and are refused on a
`.model` (E5003); a diode's `m` is its grading coefficient and is
written. A `.model` inside a `.subckt` is local to that subcircuit.

A model is checked where an instance first uses it: a model no instance
uses is not checked, so a library's unused models never refuse a deck.
The families `ltra`, `cpl`, `urc`, `sparam` and `wline` (the
transmission lines and S-parameter blocks), `opt` ([Sweeps and
runs](#sweeps)) and `mosra` ([Reliability](#reliability)) are not
elaborated yet: their `.model` is E4003, as is a model value that is a
list or a string or reads a live parameter or `temper`.

```espice
.model dmod diode is=1e-14 n=1.05
.model nch  bsim4 type=n vth0=0.45 tox=4n
.model q1   gummel_poon type=npn bf=120
.model sw1  vswitch vt=0.5 vh=0.1 ron=1 roff=1G
.model pn   psp104 type=p
.model hb   hicuml0 type=pnp
.model jm   jfet type=n
.model zm   mesfet type=n
.model cs1  cswitch it=1mA ih=0.1mA ron=1 roff=1G
.model lt   ltra r=0.1 l=1n g=0 c=1p len=1
.model tx   txl r=0.1 l=1n g=0 c=1p length=1
.model cp   cpl length=1
.model rc   urc k=1.2 fmax=1G rperl=1k cperl=1p
```

Every built-in model of [Devices](devices.md) has a family; that page
describes each model.

| Family | Polarity | The model | SPICE `.model` type |
|---|---|---|---|
| `mos1` `mos2` `mos3` `mos6` `mos9` | `n` `p` | the SPICE MOSFET levels 1, 2, 3, 6, 9 | `NMOS`/`PMOS` `LEVEL=1`, `2`, `3`, `6`, `9` |
| `bsim1` `bsim2` `bsim3` `bsim4` | `n` `p` | BSIM1 to BSIM4 | `LEVEL=4`, `5`, `8`, `14` |
| `bsimsoi` `b3soifd` `b3soidd` | `n` `p` | BSIMSOI and BSIM3SOI, fully and dynamically depleted | `LEVEL=10`, `55`, `56` |
| `hisim2` `hisimhv` | `n` `p` | HiSIM2 and HiSIM_HV | `LEVEL=68`, `73` |
| `bsimcmg` `bsimbulk` `bsimimg` `l_utsoi` | `n` `p` | BSIM-CMG, BSIM-BULK, BSIM-IMG, L-UTSOI | `LEVEL=72`, `77`, `78`, `76` |
| `psp103` `psp103_nqs` `psp103_t` | `n` `p` | PSP 103, its non-quasi-static and self-heating variants | `LEVEL=1040`; `pspnqs103va`, `psp103tva` |
| `psp104` `psp104_nqs` `psp104_t` | `n` `p` | PSP 104 and its variants | `psp104va`, `pspnqs104va`, `psp104tva` |
| `hisimsoi` `hisimsotb` | `n` `p` | HiSIM-SOI and HiSIM-SOTB | `hisimsoi_va`, `hisimsotb_va` |
| `mosvar` | | the MOS varactor; its `type` and `typep` are doping, numbers | `mosvar` |
| `vdmos` | `n` `p` | the power MOSFET | `VDMOS`, `VDMOSP` |
| `asmhemt` | | the ASM GaN HEMT | `asmhemt` |
| `mvsg` | `n` `p` | the MVSG GaN HEMT | `mvsg_cmc` |
| `gummel_poon` `vbic` `hicuml2` `mextram` | `npn` `pnp` | Gummel-Poon, VBIC, HICUM level 2, Mextram | `NPN`/`PNP` `LEVEL=1`, `4`, `8`, `6` |
| `mextram_t` `hicuml0` | `npn` `pnp` | Mextram with self-heating, HICUM level 0 | `bjt505t`, `hicuml0va` |
| `asmesd` | `npn` `pnp` | the ASM ESD snapback device | `asmesd` |
| `diode` | | the junction diode | `D` `LEVEL=1` |
| `juncap200` | `n` `p` | JUNCAP 200 | `D` `LEVEL=6` |
| `diode_cmc` `asmesd_dio` | | the CMC diode, the ASM ESD diode | `diode_cmc`, `asmesd_dio` |
| `r2_cmc` `r3_cmc` | | the CMC two- and three-terminal resistors; R3_CMC's `type` is its body doping, a number | `r2_cmc`, `r3_cmc` |
| `jfet` `jfet2` | `n` `p` | the JFET, and the Parker-Skellern JFET | `NJF`/`PJF` `LEVEL=1`, `2` |
| `mesfet` `hfet1` `hfet2` | `n` `p` | the Statz MESFET, the HFET levels 1 and 2 | `NMF`/`PMF` `LEVEL=1`, `5`, `6` |
| `mesa` | | the MESA MESFET | `NMF` `LEVEL=2` |
| `vswitch` `cswitch` | | the voltage- and current-controlled switches | `SW`, `CSW` |
| `ltra` `txl` `cpl` `urc` | | the lossy, the simple lossy and the coupled lines, the distributed RC line | `LTRA`, `TXL`, `CPL`, `URC` |
| `resistor` `capacitor` `inductor` | | the geometry-scaled passives | `R`, `C`, `L` |
| `sparam` `wline` | | an S-parameter block and a frequency-dependent line, their data in list and string values | the `S` and `W` elements |
| `opt` | | the optimizer's settings | `OPT` |
| `mosra` | | the aging model of [Reliability](#reliability) | `MOSRA` `LEVEL=1` |
| a Verilog-A module | | the module, loaded with `.hdl` | the module's name |

Model bins are models named `base.1`, `base.2`, ... with `lmin`, `lmax`,
`wmin`, `wmax`; an instance names `base` and its `l` and `w` pick the bin.
Bins are MOSFET models (the families of the SPICE `M` card, `vdmos`
among them); another family's `x.1` is an ordinary name. A bin needs all
four bounds (E3004), and a binned instance both `l` and `w`. A bin holds
the instance when each of `l` and `w` lies inside its bounds or within
1e-9 of one; of the bins that hold, the last declared wins, and none
holding is E5014. With `.option wnflag=1` the width a bin sees is `w`
per finger, `w/nf`. A subcircuit's own bins come first; when none holds,
the top-level model `base` is used, else the top level's bins. A bound
may read the subcircuit's parameters. A family that declares the bounds
as parameters (`bsim4`, `r2_cmc`, `r3_cmc`) also takes them as its own.

A model value takes a tolerance for Monte Carlo with `tol`:

```espice
.model rmod resistor r=tol(1k, lot=gauss(5%), dev=unif(2%))
```

`lot` draws once per model and `dev` once per device; the distribution is
`gauss(x)`, `unif(x)` or `limit(x)`, `x` a number, relative with `%` and
absolute without. **SPICE.** `r=1k LOT/GAUSS=5% DEV/UNIF=2%`.

## Subcircuits { #subckt }

```text
.subckt <name> (<ports>) key=default... { ... }
```

```espice
.subckt inv (in out vdd vss) wn=420nm wp=1um {
    Mn (out in vss vss) nch w=wn l=150nm
    Mp (out in vdd vdd) pch w=wp l=150nm
}
X1 (a b vdd 0) inv wp=2um
```

The settings after the ports are the subcircuit's parameters and their
defaults. An instance gives its nodes in the order of the ports.
Subcircuits nest 32 levels. **SPICE.** `.subckt inv in out vdd vss
wn=420n wp=1u` ... `.ends`.

## Parameters and functions { #param }

```text
.param name=value...
.func name(a, b) = expression
```

```espice
.param vdd = 1.8V  tr = 20ps
.param half = vdd/2
.func  par(a, b) = a*b/(a + b)
```

A parameter is global at the top level and local inside a subcircuit. A
name is looked up in its own subcircuit first, then at the top level.
When the top level defines a name twice, the later one wins. A function
is expanded where it is called; one `.func` defines one. A value may read
`temper`: it follows the circuit temperature.
**SPICE.** `.param vdd=1.8 tr=20p`, `.func par(a, b) {a*b/(a + b)}`.

## Structure { #structure }

| Statement | Signature | Meaning | SPICE |
|---|---|---|---|
| `.title` | `.title <text>` | the deck's title, a string; once, in the deck's own file | the title line |
| `.global` | `.global <nodes>` | nets shared through every subcircuit level; one or more | `.global` |
| `.connect` | `.connect <a> <b>` | joins two top-level nets | `.connect` |
| `.if` | `.if <cond> { ... }` | keeps its block when the condition is nonzero | `.if` |
| `.elseif` | `.elseif <cond> { ... }` | after an `.if` or `.elseif`: the next condition, tried when none before it held | `.elseif` |
| `.else` | `.else { ... }` | after an `.if` or `.elseif`: kept when no condition held | `.else` ... `.endif` |
| `.error` | `.error <text>` | fails the deck with the text, a string, when it is reached: inside an `.if`, only when that branch is kept | |

```espice
.param corner = 1
.if corner == 1 {
    R1 (a b) resistor r=1k
}
.elseif corner == 2 {
    R1 (a b) resistor r=1.5k
}
.else {
    .error "corner must be 1 or 2"
}
.global vdd vss
.connect a b
```

## Files { #include }

| Statement | Signature | Meaning | SPICE |
|---|---|---|---|
| `.include` | `.include <file>` | reads a netlist file in place | `.include` |
| `.lib` | `.lib <file> <section>` | reads one section of a library file | `.lib 'file' section` |
| `.section` | `.section <name> { ... }` | defines a section of a library | `.lib section` ... `.endl` |
| `.hdl` | `.hdl <file>` | compiles and loads a Verilog-A or Verilog module | `.hdl` |
| `.verilog` | `.verilog <file>` | loads a digital Verilog design | `.verilog` |
| `.load` | `.load [file=]` | reads a saved operating point as its start; without `file`, the deck's own | `.load FILE=` |
| `.save` | `.save [type=] [file=] [level=] [time=]` | writes the operating point, as `.nodeset` (`type=nodeset`, the default) or `.ic` (`type=ic`) statements a later `.load` reads; `level=top` writes top-level nodes only, `all` (the default) every node; `time=` writes the transient state at that time | `.save TYPE=` |
| `.alter` | `.alter { ... }` | one more run with the block's statements applied; blocks are cumulative. It stands at the top level of the deck's own file, and only another `.alter` follows it | `.alter` |

A file name is a string. A relative path is looked for in the working
directory, then beside the file that names it, then beside the top deck.
Every file read is in this language. A Verilog-A file (`.va`, `.vams`,
`.veriloga`) is loaded with `.hdl` and a Verilog file (`.v`, `.sv`) with
`.verilog`.

```espice
.include "cells.esp"
.lib "models.lib" tt
.hdl "model.va"
.verilog "design.v"
.load file="x.ic"
.save type=ic file="x.ic" level=all
.section tt {
    .param corner = 1
}
.alter {
    .param corner = 2
}
```

## Options { #options }

```text
.option [key=]... [flag]...
```

```espice
.option reltol=1e-4 method=gear temp=27C
```

An option this table does not list is an error.

| Option | Type | Default | Meaning |
|---|---|---|---|
| `reltol` | real | 1e-3 | relative convergence tolerance |
| `abstol` | current | 1e-12 | absolute current tolerance |
| `vntol` | voltage | 1e-6 | absolute voltage tolerance |
| `chgtol` | real | 1e-14 | charge tolerance, in coulombs |
| `gmin` | conductance | 1e-12 | conductance across junctions |
| `itl1` `itl2` `itl4` | integer | 100, 50, 10 | Newton limits: operating point, DC sweep point, transient step |
| `dv` | voltage | none | largest Newton change of a node voltage per iteration |
| `trtol` | real | 7 | transient truncation-error factor |
| `method` | `trap` `gear` | `trap` | integration method |
| `maxord` | integer | 2 | integration order cap |
| `xmu` | real | 0.5 | trapezoidal damping, 0 to 0.5 |
| `temp` | temperature | 27 | circuit temperature |
| `tnom` | temperature | 27 | model reference temperature |
| `delmax` | time | | transient step cap when `.tran` gives none |
| `tran_ceiling` | `compatibility` `duration` | `compatibility` | the default step-cap policy |
| `gshunt` `cshunt` `rshunt` | conductance, capacitance, resistance | | from every net to ground |
| `scale` | real | 1 | the factor on a MOSFET's `l`, `w`, `pd`, `ps`, `sa`, `sb`, `sd` (and its square on `ad`, `as`), and so on its bin; a model's own geometry is not scaled |
| `wnflag` | integer | 0 | bin selection by per-finger W |
| `seed` | integer | 1 | Monte Carlo seed |
| `sampling_method` | `lhs` | | Latin hypercube sampling |
| `runlvl` | integer | | accuracy preset |
| `accurate` | flag | off | the accurate preset |
| `fast` | flag | off | the fast preset |
| `em_recovery` | real | 1 | recovery factor of `em_avg` |
| `search` | string | | an include search directory |
| `soa` | flag | off | checks every device against its SOA limits |
| `maxwarns` | integer | 5 | most SOA lines printed |
| `soalimits` | string | | a JSON file of SOA limits |
| `vpi` | string | | a VPI application to load |
| `emirfile` | string | | the file the terminal-current report is written to |

**SPICE.** `.options` with the same names; `temp` replaces `.temp`.

## Initial conditions and output { #state }

| Statement | Signature | Meaning | SPICE |
|---|---|---|---|
| `.ic` | `.ic v(node)=value...` | the start state of a `.tran ... uic`: each named node at its voltage | `.ic` |
| `.nodeset` | `.nodeset v(node)=value...` | a first guess for the operating point | `.nodeset` |
| `.probe` | `.probe <probes>` | write only these vectors, one or more; without a `.probe`, every vector is written | `.save v(out) i(Vdd)` |

A probe is `v(n)`, `v(a, b)`, `i(source)`, or `op(instance, variable)`,
an operating-point variable of a device, such as `op(M1, gm)` or
`op(x1.m1, vth)`; a device's page lists its variables.

```espice
.ic v(out)=0.9V v(x1.q)=0
.nodeset v(out)=0.9V
.probe v(out) i(Vdd) op(M1, gm)
```

## Ranges { #ranges }

One spelling for every sweep and every frequency grid.

| Range | Points | SPICE |
|---|---|---|
| `lin(start, stop, step=s)` | from `start` to `stop` in steps of `s` | `start stop s` |
| `lin(start, stop, n=k)` | `k` points in all; not on `.step` | `lin k start stop` |
| `dec(start, stop, n=k)` | `k` points per decade | `dec k start stop` |
| `oct(start, stop, n=k)` | `k` points per octave | `oct k start stop` |
| `[v1, v2, ...]` | the listed values, at least one, ascending for a frequency | `poi N v1 v2 ...`, `list v1 v2 ...` |

`lin` takes exactly one of `step` and `n`. A frequency grid takes `dec`,
`oct` or `lin` with `n=`, and a list where its analysis says so. An `.ac`
`dec` grid spanning a decade or more stretches its step so the last point
is `stop`; no other grid does.

## Analyses { #analyses }

Each analysis is one directive. [Analyses](analyses.md) describes each
method and the plot it writes; this section says how to write it and what
each key means. `out` is a probe, `src` the name of a V or I source,
`freq` a frequency [range](#ranges). Every analysis also takes `sweep=`
([Sweeps and runs](#sweeps)).

### DC { #dc-analyses }

| Analysis | Signature | Computes | SPICE |
|---|---|---|---|
| `.op` | `.op [at=] [sweep=]` | the operating point; with `at=[t1, t2]`, also the transient state at each time | `.op`, `.op t1 t2` |
| `.dc` | `.dc target=range [target2=range] [sweep=]` | the operating point at each value of the target; with two targets the first varies fastest | `.dc src start stop step [src2 ...]` |
| `.tf` | `.tf out= src= [sweep=]` | the DC gain from `src` to `out`, and the input and output resistance | `.tf v(out) src` |
| `.sens` | `.sens out= [freq=] [sweep=]` | the sensitivity of `out` to every device parameter, at DC or over `freq` | `.sens v(out)`, `.sens v(out) ac dec N f1 f2` |
| `.dcmatch` | `.dcmatch out= [sweep=]` | the 1-sigma spread of `out` from device mismatch | `.dcmatch v(out)` |
| `.dcsens` | `.dcsens out= [sweep=]` | the change of `out` per 1-sigma step of each variation | `.dcsens v(out)` |
| `.dcxf` | `.dcxf out= [tf] [sweep=]` | the DC transfer from every source to `out`, with each source's input resistance; `tf` gives the transfers only | `.dcxf v(out) [tf]` |
| `.dcinc` | `.dcinc [sweep=]` | the DC response to every source's `ac` magnitude | `.dcinc` |
| `.mc` | `.mc trials= [sigma=] [sweep=]` | `trials` operating points with every primary value spread by `sigma`, relative, default 5% | `.mc N [sigma]` |

A `.dc` target is a V or I source, a resistor, a parameter or `temp`;
there are one or two, and none only with `sweep=data(...)` or
`sweep=monte(...)`. The `out` of `.tf` and `.dcxf` may also be `i(Vx)`;
every other `out` here is `v(a)` or `v(a, b)`. `.sens`'s `freq` takes no
list.

```espice
.op
.op at=[1ns, 5ns]
.dc Vin=lin(0, 1.8V, step=10mV) Vdd=[1.6V, 1.8V, 2.0V]
.dc temp=lin(-40C, 125C, step=5C)
.tf out=v(out) src=Vin
.sens out=v(out) freq=dec(1Hz, 1MHz, n=10)
.dcmatch out=v(out)
.dcsens out=v(out)
.dcxf out=i(Vm) tf
.dcinc
.mc trials=1000 sigma=1%
```

### Small signal { #ac-analyses }

| Analysis | Signature | Computes | SPICE |
|---|---|---|---|
| `.ac` | `.ac freq= [sweep=]` | the small-signal response over `freq` | `.ac dec N f1 f2` |
| `.noise` | `.noise out= [src=] freq= [contributions] [sweep=]` | the noise at `out` over `freq`, referred to `src` when given; `contributions` adds each device's share | `.noise v(out) src dec N f1 f2 [1]` |
| `.pz` | `.pz [in=] [out=] [drive=] [find=] [sweep=]` | alone, the circuit's natural poles; with its four keys, the poles, zeros or both (`find=poles\|zeros\|both`) of the transfer from `in` to `out`, driven as a voltage or a current (`drive=voltage\|current`) | `.pz a b c d vol\|cur pol\|zer\|pz` |
| `.disto` | `.disto freq= [f2overf1=] [sweep=]` | small-signal distortion over `freq`; with `f2overf1`, two tones, the second at that ratio of the grid's first frequency | `.disto dec N f1 f2 [ratio]` |
| `.sp` | `.sp freq= [noise] [sweep=]` | S-parameters between the ports over `freq`; `noise` adds the port noise | `.sp dec N f1 f2 [1]` |
| `.lin` | `.lin [noisecalc] [gdcalc] [format=] [filename=] [mixedmode2port=] [sweep=]` | S, Y, Z and H parameters over the deck's `.ac` grid; `noisecalc` adds the two-port noise parameters, `gdcalc` the group delays; `format=touchstone` also writes a Touchstone file named by `filename` | `.lin SPARCALC=1 ...` |
| `.net` | `.net [out=] src= [rin=] [rout=] [sweep=]` | network parameters between `src` and `out` over the deck's `.ac` grid, against `rin` and `rout` | `.net v(out) src RIN= ROUT=` |
| `.stb` | `.stb probe= freq= [sweep=]` | the loop gain through the 0 V source `probe` | `.stb Vprobe dec N f1 f2` |
| `.lstb` | `.lstb [vsource=] [vp=] [vn=] [mode=] [localgnd=] [freq=] [sweep=]` | loop stability by double injection: a single loop through `vsource`, or the differential or common-mode loop (`mode=diff\|comm`) through the pair `vp`, `vn`; `localgnd` is the node the injection returns to; without `freq`, over the deck's `.ac` grid | `.lstb mode= vsource=Vp,Vn ...` |
| `.acmatch` | `.acmatch out= [sweep=]` | the 1-sigma spread of `out` from mismatch over the deck's `.ac` grid | `.acmatch v(out)` |
| `.acxf` | `.acxf out= freq= [tf] [sweep=]` | `.dcxf` over `freq` | `.acxf v(out) dec N f1 f2 [tf]` |

`.pz`'s four keys come together. `.lstb` takes either `vsource`, or `vp`,
`vn` and `mode` together. `.net` takes `rout` only with `out`.
`mixedmode2port` is one of `ss sd sc ds dd dc cs cd cc`: the mode of port
1 then of port 2, single-ended, differential or common. The `out` of
`.net` and `.acxf` may also be `i(Vx)`. `.ac` and `.noise` read a list
grid; `.disto`, `.sp`, `.stb`, `.lstb` and `.acxf` do not.

```espice
.ac freq=dec(1Hz, 1GHz, n=20)
.noise out=v(out) src=Vin freq=dec(10Hz, 10MHz, n=10) contributions
.pz in=v(in, 0) out=v(out, 0) drive=voltage find=both
.disto freq=dec(1kHz, 100kHz, n=10) f2overf1=0.9
.sp freq=dec(1MHz, 1GHz, n=10)
.lin noisecalc format=touchstone filename="amp"
.net out=v(out) src=Vin rin=50Ohm rout=50Ohm
.stb probe=Vprobe freq=dec(1Hz, 1GHz, n=10)
.lstb vsource=Vprobe
.lstb vp=Vp vn=Vn mode=diff
.acmatch out=v(out)
.acxf out=v(out) freq=dec(1Hz, 1MHz, n=5) tf
```

### Transient { #tran-analyses }

| Analysis | Signature | Computes | SPICE |
|---|---|---|---|
| `.tran` | `.tran stop= step= [start=] [maxstep=] [uic] [sweep=]` | the circuit in time from 0 to `stop`. `step` is the first step and the print step; points before `start` are not written; `maxstep` caps the step; `uic` starts from the `.ic` values with no operating point | `.tran step stop [start [maxstep]] [uic]` |
| `.four` | `.four out= f0= [nharm=] [sweep=]` | the Fourier coefficients of `out` over the last period of the deck's `.tran`, `nharm` harmonics of `f0`, default 9 | `.four f0 v(out) [nharm]` |
| `.fft` | `.fft out= [start=] [stop=] [np=] [format=] [window=] [alfa=] [sweep=]` | the spectrum of `out` over `start` to `stop` of the deck's `.tran` (default: all of it), `np` samples (a power of two, default 1024), a window (default `rect`; `alfa`, default 3, shapes `gauss` and `kaiser`), magnitudes relative to the largest (`format=norm`, the default) or absolute (`unorm`) | `.fft v(out) START= ...` |
| `.trannoise` | `.trannoise [stop=] [step=] [out=] [method=] [seed=] [samples=] [fmin=] [fmax=] [scale=] [time=] [sweep=]` | a transient with noise sources: either `stop` and `step` of its own, or, with `out`, on the deck's `.tran`: `samples` runs of sampled noise (`method=mc`, the default) or the noise variance of `out` carried along (`method=sde`); `seed` seeds the generator, `fmin` and `fmax` bound the noise band, `scale` multiplies every source, `time` is a time the run lands on, or `all` | `.trannoise tstep tstop`, `.trannoise v(out) METHOD= ...` |
| `.envelope` | `.envelope period= stop= [sweep=]` | the envelope of a carrier of the given period, to `stop` | `.envelope tcarrier tstop` |
| `.matex` | `.matex stop= step= [sweep=]` | the transient by matrix exponential, written every `step` | `.matex tstep tstop` |

`.fft`'s `window` is `rect`, `bart`, `hann`, `hamm`, `black`, `harris`,
`gauss` or `kaiser`. A `.trannoise` takes `stop` and `step` together, or
`out`; its other keys need `out`.

```espice
.tran stop=10us step=1ns
.tran stop=2ns step=2ps maxstep=200ps uic
.four out=v(out) f0=1kHz nharm=9
.fft out=v(out) np=1024 window=hann
.trannoise out=v(out) samples=3 seed=1
.trannoise stop=1us step=1ns
.envelope period=1ms stop=5ms
.matex stop=2ms step=1us
```

### Periodic steady state { #pss-analyses }

| Analysis | Signature | Computes | SPICE |
|---|---|---|---|
| `.pss` | `.pss f0= [points=] [osc=] [settle=] [tstab=] [harmonics=] [sciter=] [steadycoeff=] [uic] [sweep=]` | the periodic steady state at `f0` by shooting, `points` samples a period, default 256. With `osc=v(node)` the circuit is an oscillator: `f0` is a first guess and `settle` the periods run before the period is measured, default 30. With `tstab`, ngspice's oscillator form: `tstab` the settling time, `harmonics` the spectrum's rows, `sciter` the shooting limit, `steadycoeff` the steady-state test, `uic` a start from the `.ic` values | `.pss f0 [points]`, `.pss v(osc) f0 [points [settle]]`, `.pss gfreq tstab oscnob points harms sciter steadycoeff [uic]` |
| `.pac` | `.pac f0= freq= [sweep=]` | the periodic small-signal response about the orbit at `f0` | `.pac f0 dec N f1 f2` |
| `.pxf` | `.pxf [out=] f0= freq= [sweep=]` | the periodic transfer functions to `out` | `.pxf [v(out)] f0 dec N f1 f2` |
| `.pnoise` | `.pnoise out= src= freq= f0= [sidebands=] [sweep=]` | the periodic noise at `out`, `sidebands` folded on each side, default 7 | `.pnoise v(out) src dec N f1 f2 f0 [sidebands]` |
| `.ptdnoise` | `.ptdnoise out= time= [tdelta=] freq= [sweep=]` | the noise at `out` at a time of the period instead of its average | `.ptdnoise v(out) TIME= [TDELTA=] dec N f1 f2` |
| `.qpss` | `.qpss f1= f2= [nharms=] [sweep=]` | the two-tone quasi-periodic steady state; `nharms=[k1, k2]` harmonics of each tone, 5 each by default | `.qpss f1 f2 [k1 [k2]]` |

`settle` needs `osc`. `tstab` needs `osc`, `points`, `harmonics`,
`sciter` and `steadycoeff`, and refuses `settle`; `harmonics`, `sciter`,
`steadycoeff` and `uic` need `tstab`. `osc`, and the `out` of `.pxf`,
`.hbxf` and `.phasenoise`, is a single-ended `v(node)`. `.pac`, `.pxf`,
`.pnoise` and `.ptdnoise` read a list grid. `.ptdnoise`'s `time` is a time
or a [range](#ranges) of times (`lin` with `n=`, `dec`, `oct` or a list).

```espice
.pss f0=1kHz points=256
.pss f0=1GHz osc=v(osc) settle=20
.pss f0=1MHz tstab=10us osc=v(osc) points=100 harmonics=10 sciter=50 steadycoeff=1e-3
.pac f0=1kHz freq=dec(10Hz, 10kHz, n=4)
.pxf out=v(out) f0=1kHz freq=[10Hz, 100Hz]
.pnoise out=v(out) src=Vin freq=dec(10Hz, 10kHz, n=3) f0=1kHz sidebands=3
.ptdnoise out=v(out) time=1ns freq=dec(1kHz, 1MHz, n=2)
.qpss f1=1kHz f2=1.4142kHz nharms=[2, 2]
```

### Harmonic balance { #hb-analyses }

| Analysis | Signature | Computes | SPICE |
|---|---|---|---|
| `.hb` | `.hb [f0=] [harmonics=] [osc=] [tones=] [nharms=] [intmodmax=] [subharms=] [ss_tone=] [sweep=]` | the steady state by harmonic balance. One tone: `f0` and `harmonics` kept, default 8; with `osc=v(node)` an oscillator, `f0` a first guess. Several tones: `tones=[f1, f2]`, `nharms=[n1, n2]` harmonics of each, `intmodmax` the largest order of an intermodulation product kept, `subharms` a divider of the lowest tone, `ss_tone` the tone left to the small-signal analyses | `.hb f0 [harmonics]`, `.hb v(osc) f0 [harmonics]`, `.hb TONES= NHARMS= ...` |
| `.hbac` | `.hbac freq= [f0=] [harmonics=] [sweep=]` | the small-signal response about the harmonic-balance orbit | `.hbac dec N f1 f2 [f0 [K]]` |
| `.hbxf` | `.hbxf out= freq= [f0=] [harmonics=] [sweep=]` | the transfer functions to `out` about it | `.hbxf v(out) dec N f1 f2 [f0 [K]]` |
| `.hbnoise` | `.hbnoise out= [src=] freq= [f0=] [harmonics=] [sidebands=] [sweep=]` | the noise at `out` about it, `sidebands` folded, default 8 | `.hbnoise v(out) [src] dec N f1 f2 [f0 [K [M]]]` |
| `.hblin` | `.hblin freq= [noisecalc] [filename=] [dataformat=] [sweep=]` | frequency-translating S-parameters between the ports about it; `noisecalc` adds the noise figure; `dataformat=ri\|ma\|db` | `.hblin dec N f1 f2 NOISECALC=1 ...` |
| `.phasenoise` | `.phasenoise out= freq= [f0=] [harmonics=] [method=] [carrierindex=] [sweep=]` | an oscillator's phase noise at `out` over the offset `freq`; `method` is `nlp`, the perturbation projection (the default), `pac`, the periodic noise at the carrier sideband, or `bpn`, `nlp` close in and `pac` beyond; `carrierindex` is the harmonic reported, default 1 | `.phasenoise v(out) dec N f1 f2 [f0 [K]] [METHOD=0\|1\|2] ...` |

An `.hb` takes exactly one of `f0` and `tones`. `tones` needs `nharms` or
`intmodmax`, and refuses `harmonics` and `osc`; `nharms`, `intmodmax`,
`subharms` and `ss_tone` need `tones`. Without `f0` the `.hbac` family
takes the deck's `.hb` tone; `harmonics` needs `f0`, and `sidebands`
needs `harmonics`. Their `freq` takes no list; `.hblin`'s does.

```espice
.hb f0=1kHz harmonics=8
.hb f0=1GHz osc=v(t)
.hb tones=[1kHz, 1.1kHz] nharms=[5, 5]
.hbac freq=dec(1Hz, 1kHz, n=10) f0=1MHz harmonics=4
.hbxf out=v(out) freq=dec(1Hz, 1kHz, n=10)
.hbnoise out=v(out) src=Vin freq=dec(1Hz, 1kHz, n=2) f0=1MHz harmonics=4 sidebands=3
.hblin freq=dec(1MHz, 1GHz, n=10) noisecalc
.phasenoise out=v(t) freq=dec(1kHz, 1MHz, n=2) method=bpn
```

## Sweeps and runs { #sweeps }

| Statement | Signature | Meaning | SPICE |
|---|---|---|---|
| `.step` | `.step target=range` | reruns every analysis per point; the one target is a parameter, `temp`, a source or a resistor | `.step name start stop step`, `.step dec name start stop N`, `.step name list v1 ...` |
| `.data` | `.data <name> (<columns>) rows=` | a table of parameter values: `(p1, p2)` names the columns and `rows=[(v11, v12), (v21, v22)]` gives one tuple per row | `.data name p1 p2` ... `.enddata` |
| `.wcd` | `.wcd measure=bound... [maxiter=] [tol=] [top=]` | each bound's worst-case distance; a bound is `ge(x)`, `gt(x)`, `le(x)` or `lt(x)` on a measurement's name; `maxiter` (default 20) and `tol` (default 0.01) end the search, `top` (default 5) lists that many parameters | `.wcd m1 '>= L1' ...` |

The `sweep=` key of an analysis runs that analysis once per point:

| Value | Runs | SPICE |
|---|---|---|
| `sweep=axis(target, range)` | one per point of the range; the target as `.step`'s | `SWEEP name start stop step`, `SWEEP name lin\|dec\|oct N start stop`, `SWEEP name poi N v1 ...` |
| `sweep=data(name)` | one per row of a `.data` table | `SWEEP DATA=name` |
| `sweep=monte(n, first=k)` | `n` Monte Carlo trials, the first numbered `k` | `SWEEP MONTE=n FIRSTRUN=k` |
| `sweep=monte(runs=[10, (20, 30)])` | the listed trials; a pair is a span | `SWEEP MONTE=list(10 20:30)` |
| `sweep=monte(n, sigma_scale=[...], fail=expr)` | scaled-sigma sampling of a rare failure | `SWEEP MONTE=n SIGMA_SCALE= FAIL=` |
| `sweep=optimize(name, results=[m1, m2], model=optmod)` | optimizes the parameters declared with `optimize(name, ...)` | `SWEEP OPTIMIZE=name RESULTS= MODEL=` |

```espice
.step rval=[1k, 2k, 5k]
.step temp=lin(-40C, 125C, step=55C)
.step vdd=dec(1V, 10V, n=5)
.data corners (rval, cval) rows=[(1k, 1pF), (2k, 2pF)]
.tran stop=10us step=10ns sweep=data(corners)
.ac freq=dec(1Hz, 1GHz, n=10) sweep=axis(rval, lin(1k, 3k, step=1k))
.op sweep=axis(rval, [1k, 2k, 5k])
.ac freq=dec(1Hz, 1GHz, n=10) sweep=monte(100, first=11)
.tran stop=10us step=10ns sweep=monte(runs=[10, (20, 30)])
.dc Vin=lin(0, 1, step=0.1) sweep=monte(1000, sigma_scale=[2.5, 3, 3.5, 4, 4.5], fail=m > 5)
.dc sweep=monte(50)
.param wn = optimize(opt1, 1um, lo=0.5um, hi=5um)
.dc Vin=lin(0, 1.8V, step=0.1V) sweep=optimize(opt1, results=[m], model=optmod)
.wcd gain=ge(60) pm=ge(45) maxiter=20
```

A `monte` takes its count or `runs`, not both. `sigma_scale` and `fail`
come together, on a `.tran`, an `.ac` or a `.dc` with a target; `runs`
takes no `first`, `sigma_scale` or `fail`, and lists literal trial
numbers; `first` needs the count. A `.step` grid is `lin` with `step=`,
`dec` or `oct` with `n=`, or a list: `.step` has no `lin` by count; an
`axis` range may be `lin` with `n=` too. Every row of a `.data` table has
one value per column.

`optimize(name, init, lo=, hi=, [step=], [grid=])` declares an optimized
parameter: `step` is its finite-difference step and `grid` the grid its
values stay on; with `grid` and no `step` the optimizer picks the step.
**SPICE.** `.param wn = opt1(1u, 0.5u, 5u)`.

## Statistics { #statistics }

| Function | Draws |
|---|---|
| `agauss(nom, abs, sigma)` | a Gaussian, `abs` being `sigma` standard deviations |
| `gauss(nom, rel, sigma)` | the same with a relative spread |
| `aunif(nom, abs)` | uniform within ±`abs` |
| `unif(nom, rel)` | uniform within ±`rel`·`nom` |
| `limit(nom, abs)` | one of the two ends |

Each returns `nom` unless a Monte Carlo sweep or `.option seed` is
active. The names and meanings are HSPICE's.

```text
.variation <part> <target> parameter=sigma...
```

```espice
.param avt = 5mV
.variation global nch vto=20mV kp=1%
.variation local  nch vto=avt*1um/sqrt(w*l)
.variation element resistor r=5%
.variation element mosfet w=2%
```

`part` is `global`, `local` or `element`. A `global` sigma draws once per
model, a `local` or `element` one once per device. For `global` and
`local`, `target` is a model's name; for `element` it is a
[primitive](#primitives), a kind of modelled device (`mosfet`, `bjt`,
`diode`, `jfet`, `mesfet`, `vswitch`, `cswitch`, `ltra`, `txl`, `cpl`,
`urc`) or `module`, and reaches every device of that kind. The settings
are the sigmas, one standard deviation each. A sigma written as a number
with `%` is relative to the nominal; any other is absolute, and may be an
expression over global parameters and the device's `w`, `l` and `m`.
**SPICE.** `.variation` with its `.global_variation`,
`.local_variation` and `.element_variation` parts.

## Measurements { #meas }

```text
.meas <kind> name=measurement [goal=] [goal_bound=] [weight=] [minval=]
```

`kind` is the result measured: `tran`, `ac`, `dc`, `op`, `sp`, `fft`,
`trannoise`, `dcmatch`, `acmatch`, `lstb`, `phasenoise` or `ptdnoise`,
and `tran_cont`, `ac_cont` or `dc_cont` for every occurrence instead of
one.

The measurement is one function call, or arithmetic over parameters and
the names of earlier measurements. A measurement function inside
arithmetic is refused: give it its own `.meas` and use its name. In a
`.meas`, `min` and `max` are the measurements.

| Function | Result | SPICE |
|---|---|---|
| `cross(sig, level, rise=\|fall=\|cross=, td=, from=, to=)` | when `sig` crosses `level`, a value or a signal: the `n`th rising, falling or any crossing, or `last`, counted after `td` and within `from` to `to` | `WHEN sig=level RISE=n TD=` |
| `delay(target, trigger, gated)` | the time from `trigger` to `target`; each is a `cross(...)` with a count, or `at(x)`, the point `x`; the flag `gated` counts the target's events only after the trigger | `TRIG ... TARG ...`, `TRIG AT=x` |
| `find(sig, at=x)`, `find(sig, when=cross(...))` | `sig` at `x`, or when another signal crosses | `FIND sig AT=x`, `FIND sig WHEN ...` |
| `find(column)` | a column of a one-row result: `dcmatch`, `lstb`, `op` | `FIND column` |
| `deriv(sig, at=x)`, `deriv(sig, when=cross(...))` | the slope | `DERIV sig AT=x` |
| `avg rms integ min max pp min_at max_at` `(sig, from=, to=)` | over the window: the average, RMS, integral, minimum, maximum, peak-to-peak, and where the minimum and the maximum are | `AVG sig FROM= TO=` |
| `err err1 err2 err3` `(a, b, from=, to=, ymin=, ymax=)` | the error of `a` against `b`, over the points whose magnitude is within `ymin` to `ymax`; `minval` floors the denominator | `ERR1 a b IGNOR= YMAX= MINVAL=` |
| `thd snr sndr enob sfdr` `(sig, nbharm=, minfreq=, maxfreq=, binsiz=)` | of an `fft` result | `THD sig NBHARM= ...` |
| `em_avg(sig, from=, to=)` | of a `tran` result: the electromigration average current | `EM_AVG sig` |
| `jitter(sig, level, rise=\|fall=\|cross=, td=)` | of a `tran` or `trannoise` result: time-interval error of a clock's edges | `JITTER TRIG sig VAL=level` |
| `gain_margin()` `phase_margin()` `phase_crossover_freq()` `unity_gain_freq()` `loop_gain_minifreq()` | of an `lstb` result | `.meas lstb name phase_margin` |
| `soa_count()`, in arithmetic | the result's SOA excursion count | `PARAM='soa_count()'` |

A signal is a probe (`v`, `i`, `op`, and `vdb vm vp vr vi` of an `ac`,
`fft` or `sp` result), `lstb(db)` (also `m`, `mag`, `p`, `r`, `i`) for
the `.lstb` loop gain, a result's column by name (`total_3sigma`,
`ptdnoise_density`), or an expression of `v()`, `i()`, `time`,
parameters and earlier results: `avg(v(out)*i(Vdd))`. The signals of
`err` and of the FFT functions are probes or columns. A level, `at`,
`from`, `to` and `td` are numbers or expressions over parameters and
earlier results; a count is an integer or `last`. A `cross` takes at most
one of `rise`, `fall` and `cross`; a `find` takes `at` or `when`, not
both.

`goal=` is an optimization target: the result's error is `weight` times
its distance from `goal` over `max(|goal|, minval)`, and with
`goal_bound=above` (`below`) it is 0 while the result stays above (below)
`goal`; `goal_bound` needs `goal`. **SPICE.** `GOAL=g`, `GOAL > g`,
`GOAL < g`.

```espice
.meas tran tphl  = delay(cross(v(out), 0.9V, fall=1), cross(v(in), 0.9V, rise=1))
.meas tran tset  = delay(cross(v(out), 1.7V, rise=1), at(1ns), gated)
.meas tran vmax  = max(v(out), from=1ns, to=5ns)
.meas tran vmid  = find(v(out), at=2ns)
.meas tran vx    = find(v(in), when=cross(v(out), v(ref), cross=last))
.meas tran pavg  = avg(v(out)*i(Vdd), from=1ns)
.meas tran e     = err1(v(out), v(ref), ymax=2V) minval=1mV
.meas ac   bw    = cross(vdb(out), -3, fall=1)
.meas fft  dist  = thd(v(out), nbharm=9)
.meas lstb pm    = phase_margin()
.meas dcmatch s  = find(total_3sigma)
.meas tran ratio = vmax/1.8
.meas tran slow  = cross(v(out), 0.9V, rise=last) goal=1ns goal_bound=below weight=2
```

### Checks { #checks }

| Statement | Signature | Reports | SPICE |
|---|---|---|---|
| `.slew` | `.slew edge= min= max= nodes= [hi=] [lo=] [hi_th=] [lo_th=]` | transitions (`edge=rise`, `fall` or `both`) whose duration is outside [`min`, `max`] | `.check rise (min max) nodes [(hi lo hi_th lo_th)]` |
| `.setup` | `.setup ref= ref_edge= limit= edge= nodes= [hi=] [lo=] [hi_th=] [lo_th=]` | transitions within `limit` before an edge of `ref` | `.check setup (ref RISE limit FALL) nodes` |
| `.hold` | `.hold ref= ref_edge= limit= edge= nodes= [hi=] [lo=] [hi_th=] [lo_th=]` | transitions within `limit` after an edge of `ref` | `.check hold (ref RISE limit FALL) nodes` |
| `.edge` | `.edge ref= ref_edge= min= max= edge= nodes= [hi=] [lo=] [hi_th=] [lo_th=]` | edges of `ref` with no transition from `min` to `max` after them | `.check edge (ref RISE min max RISE) nodes` |
| `.irdrop` | `.irdrop level= duration= nodes=` | stretches beyond `level` (below it when negative) longer than `duration` | `.check irdrop (level duration) nodes` |
| `.levels` | `.levels hi= lo= hi_th= lo_th=` | nothing: sets the thresholds of the checks with none of their own | `.check global_level (hi lo hi_th lo_th)` |
| `.dout` | `.dout nodes= [vth=] [vlo=] [vhi=] states=` | states the nodes fail to hold; a row of `states` is a time and a string of one state per node, `0`, `1` or `x` (any); the threshold is 1.65 V unless given | `.dout n1 n2 VTH (t s1 s2 ...)` |
| `.biaschk` | `.biaschk <expr> [max=] [min=] [tstart=] [tstop=]` | stretches of an expression outside its limits | `.biaschk 'expr' max= ...` |
| `.stim` | `.stim signal= [name=] [p=] [n=] [kind=] [file=] [from=] [to=] [npoints=] [times=]` | nothing: writes one transient signal as a PWL source named `name` between `p` and `n`, a voltage or a current source (`kind=voltage\|current`; by default what the probe is, a voltage for an expression) | `.stim tran pwl ...` |
| `.stimdata` | `.stimdata table= column=signal... [file=] [from=] [to=] [npoints=] [times=] [indepout]` | nothing: writes transient signals as the `.data` table `table`, one column each; `indepout` adds a time column | `.stim tran data ...` |

`nodes` is a list; a node is a name or a `v()` or `i()` probe, and
`ref_edge` and `edge` are `rise` or `fall`. `hi`, `lo`, `hi_th` and
`lo_th` come together; a threshold written with `%` is that share of the
swing above `lo`, else a voltage. A `.dout` takes `vth`, or `vlo` and
`vhi` together. A `.stim` or `.stimdata` samples `from` to `to` at
`npoints` points, or at the listed `times`, not both; these are numbers,
not expressions. `.stim` statements that name the same `file` write to
the same file, in order.

```espice
.levels hi=1.8V lo=0 hi_th=80% lo_th=20%
.slew edge=both min=10ps max=200ps nodes=[out, v(x1.q)]
.setup ref=clk ref_edge=rise limit=50ps edge=rise nodes=[d]
.irdrop level=-0.1V duration=1ns nodes=[vdd]
.dout nodes=[q, qb] vth=0.9V states=[(10ns, "10"), (20ns, "0x")]
.biaschk v(d, s) max=1.8V tstart=1ns
.stim signal=v(q) name=vq from=0 to=10ns npoints=101
.stim signal=i(Vdd) name=iload p=vdd n=0
.stimdata table=waves vout=v(out) times=[0, 1ns, 2ns]
```

## Reliability { #reliability }

| Statement | Signature | SPICE |
|---|---|---|
| `.mosra` | `.mosra reltotaltime= [relstarttime=] [relstep=] [simmode=] [relmode=] [agingstart=] [agingstop=] [hcithreshold=] [nbtithreshold=] [degf=]` | `.mosra RelTotalTime= ... SimMode=2\|0 RelMode=0\|1\|2 ...` |
| `.appendmodel` | `.appendmodel from= to= type=` | `.appendmodel src MOSRA dst NMOS` |
| `.sample` | `.sample fs= [maxfld=] [beta=]` | `.sample FS= ...` |

`.mosra` ages the MOSFETs of each model `.appendmodel` binds to a `mosra`
model (`from` the aging model, `to` the device model, `type=nmos|pmos`),
over a stress `.tran`. Its times (`reltotaltime`, `relstarttime`,
`relstep`, the stress window `agingstart` to `agingstop`) are `time`s;
`hcithreshold`, `nbtithreshold` and `degf`, the |ΔVth| that ends a
device's life, are `voltage`s. `simmode=aged`, the default, reruns the
deck at each reliability time; `degradation` only reports it. `relmode`
picks the mechanisms: `both`, `hci` (hot-carrier injection) or `bti`
(bias temperature instability). `.sample` folds sampled `.noise` spectra:
`fs` is the sampling `frequency`, `maxfld` an `integer`, the bands folded
(default 10), `beta` a `real`, the share of a period integrated
(default 1).

```espice
.model nra mosra tit0=1e-4 tn=0.25
.appendmodel from=nra to=nch type=nmos
.mosra reltotaltime=10s relstep=3s simmode=aged relmode=hci
.sample fs=1GHz maxfld=5
```

## Coming from SPICE { #moving }

ESPice does not read an ngspice or HSPICE deck. SpiceRack translates one;
to rewrite one by hand, these are the main spellings:

| SPICE | Here |
|---|---|
| the title line | `.title "text"` |
| `* comment`, `+` continuation, `.end` | `// comment`, brackets or `{ }`, the end of the file |
| `R1 a b 1k` | `R1 (a b) resistor r=1k` |
| `C1 a 0 1p IC=0.9` | `C1 (a 0) capacitor c=1pF ic=0.9V` |
| `V1 in 0 DC 0 AC 1 PULSE(0 1.8 1n 20p 20p 2n 4n)` | `V1 (in 0) vsource dc=0 ac=1 wave=pulse(0, 1.8V, td=1ns, tr=20ps, tf=20ps, pw=2ns, per=4ns)` |
| `E1 p n cp cn 2`, `F1 p n Vsense 5` | `E1 (p n cp cn) vcvs gain=2`, `F1 (p n) cccs gain=5 probe=Vsense` |
| `B1 p n V={v(a)*v(b)}` | `B1 (p n) bsource v=v(a)*v(b)` |
| `M1 d g s b nch W=1u L=180n` | `M1 (d g s b) nch w=1um l=180nm` |
| `X1 in out vdd 0 inv wn=2u` | `X1 (in out vdd 0) inv wn=2um` |
| `.model nch NMOS LEVEL=14 vth0=0.45` | `.model nch bsim4 type=n vth0=0.45` |
| `.subckt inv in out` ... `.ends` | `.subckt inv (in out) {` ... `}` |
| `.lib tt` ... `.endl` | `.section tt {` ... `}` |
| `.param vdd=1.8 r={2*vdd}` | `.param vdd = 1.8V  r = 2*vdd` |
| `10meg`, `x^y`, `a<>b`, `a%b` | `10M` with a unit (`10MHz`), `x**y`, `a != b`, `mod(a, b)` |
| `.options reltol=1e-4`, `.temp 85` | `.option reltol=1e-4 temp=85C` |
| `.save v(out)` | `.probe v(out)` |
| `.include models.inc`, `.lib pdk.lib tt` | `.include "models.inc"`, `.lib "pdk.lib" tt` |
| `.dc V1 0 1.8 0.01` | `.dc V1=lin(0, 1.8V, step=0.01V)` |
| `.ac dec 10 1 1g` | `.ac freq=dec(1Hz, 1GHz, n=10)` |
| `.tran 1n 10u` | `.tran stop=10us step=1ns` |
| `.noise v(out) Vin dec 10 1 1meg` | `.noise out=v(out) src=Vin freq=dec(1Hz, 1MHz, n=10)` |
| `.step param r list 1k 2k` | `.step r=[1k, 2k]` |
| `.tran 1n 1u sweep monte=100` | `.tran stop=1us step=1ns sweep=monte(100)` |
| `.meas tran t TRIG v(a) VAL=0.5 RISE=1 TARG v(b) VAL=0.5 RISE=1` | `.meas tran t = delay(cross(v(b), 0.5V, rise=1), cross(v(a), 0.5V, rise=1))` |
| `.meas tran v FIND v(a) AT=1n`, `.meas tran r PARAM='t/2'` | `.meas tran v = find(v(a), at=1ns)`, `.meas tran r = t/2` |

Each construct's **SPICE** entry above gives the rest.

## Not in the language { #retired }

These SPICE spellings have no statement here. One marked *not supported*
cannot be simulated; the others have the spelling given.

| SPICE | Here |
|---|---|
| the title line, `.end` | `.title`; the end of the file |
| `+` continuation, `*`, `;` and `$` comments | brackets and `{ }`; `//` |
| `'expr'`, `{expr}` | the expression itself |
| `.ends` `.endl` `.endif` `.enddata` | the `}` that closes the block; `.data` has no block |
| `.print` `.plot` `.graph` `.width` `.csparam` `.pat` | not supported: every vector is written; choose with `.probe` |
| `.protect` `.unprotect` `.prot` `.unprot` | not supported |
| `.control` ... `.endc`, `.store` | not supported: ESPice runs analyses, not scripts |
| `.temp t` | `.option temp=` |
| `.macro` `.eom` `.parameter` `.parameters` `.options` `.opt` `.opts` `.measure` `.inc` | `.subckt` `.param` `.option` `.meas` `.include` |
| a B card, an E or G card's `VALUE=`, `VOL=`, `CUR=` | `bsource` |
| an E, F, G or H card's `POLY(n)` | a `bsource` with the polynomial written out |
| a `PAT` source, a `.vec` file | not supported: the translator writes them as `pwl` sources and `.dout` checks |
| a resistor, capacitor or inductor whose value reads the circuit | a `bsource` |
| `LEVEL=` | the model's family |
| `.osdi_include` `.pre_osdi` | not supported: load Verilog-A with `.hdl` |
| `.lin noisecalc=2` | the flag `noisecalc` |
| `.check rise\|fall\|slew\|setup\|hold\|edge\|irdrop\|global_level` | `.slew` `.setup` `.hold` `.edge` `.irdrop` `.levels` |
| `.data` from a file (`MER`, `LAM`) | not supported: write the rows in `rows=` |
| named ports, `M1 (d=out g=in ...)` | nodes in the master's port order |

## What is checked, and when { #checks-when }

A file is checked before anything is simulated, and every problem in it
is reported, not only the first: an unknown directive, key or enum word,
a missing or repeated key, a unit that is not its slot's, a number that
does not read, a rule this page states that a statement breaks. Each
message names the file, line and column and carries a code (`E` an error,
`W` a warning) that [Diagnostics](diagnostics.md) lists. A statement with
a problem is skipped and the next one is read.

What needs the whole deck is checked when the circuit is built: that a
master, a node or a source exists, that an instance parameter is one its
device declares and has its unit, that an instance has its master's
number of nodes, that a parameter used in a quantity slot has that
quantity's unit, and that no two instances share a name.
