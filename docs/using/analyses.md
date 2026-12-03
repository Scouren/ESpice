# Analyses

One section per analysis. Each gives the card's syntax in the
[legacy dialect](reference.md), what it computes, the result it writes
(plot name and columns) and an example in the
[ESPice language](language.md), whose [Analyses](language.md#analyses)
section gives every signature. Node voltages come out as `v(node)`,
branch currents as `i(source)`. Frequency sweeps on a legacy card take the
same grid everywhere; the language writes it as a
[range](language.md#ranges), `dec(fstart, fstop, n=N)`:

```text
dec N fstart fstop    N points per decade
oct N fstart fstop    N points per octave
lin N fstart fstop    N points in total
poi N f1 f2 ... fN    the listed frequencies (HSPICE; ascending)
```

As in ngspice, an `.ac dec` grid spanning a decade or more stretches its
step so the last point is `fstop` (`.ac dec 3 10 730` is 6 points from 10
to 730); `.noise` and `.sp` grids keep exactly N points per decade and stop
at the last one not past `fstop`. A `lin` grid with `fstart = fstop` is one
point.

ESPice adds the prerequisites an analysis needs (an `.ac` needs an
operating point) and shares them between analyses. `espice --plan deck.esp`
shows the graph.

## DC

### `.op` { #op }

```text
.op
.op [format] t1 t2 ...        HSPICE: operating points at times
```

The DC operating point: capacitors open, inductors shorted. Plot
`Operating Point`, one row: every node voltage and every voltage-source
current. With times, ESPice runs the `.tran` card up to each time and
publishes `Operating Point (time=t)`. `format` (`all`, `brief`, `current`,
`debug`, `none`, `voltage`) is accepted and has no effect.

If Newton's method does not converge directly, ESPice steps gmin and then
the sources down, as ngspice does.

```espice
.op
```

### `.dc` { #dc }

```text
.dc src start stop step [src2 start2 stop2 step2]
.dc src LIN|DEC|OCT N start stop
.dc src POI N v1 v2 ...
.dc param start stop step
.dc DATA=name | MONTE=n
```

Sweeps a source's DC value, a resistor's resistance or `TEMP`, solving
the operating point at each point. A second source and range nest an
outer sweep (the first varies fastest). Plot `DC transfer characteristic`;
the first column, `v(v-sweep)`, is the swept value. Naming a `.param`
instead of a source (HSPICE `.DC`) re-evaluates the netlist at each value;
the first column is then the parameter's name (`.dc wn 1u 4u 1u` writes
`wn`).

```espice
.dc VIN=lin(0, 1.8V, step=0.01V) VDD=lin(1.6V, 2.0V, step=0.2V)
```

A single-axis sweep of 32 points or more runs as segments, up to 64, in
parallel, each from its own cold start two points before its own. The
values sit within twice the Newton tolerance of the sweep run point to
point, and are identical at every `--jobs` and lane count. Where a
segment's cold start finds another solution than the sweep continued to
(a circuit with hysteresis), the whole sweep reruns point to point, and
stderr says so (`note: .dc ... reruns whole: at seam ...`).

### `.tf` { #tf }

```text
.tf v(out[,ref]) src
.tf i(Vmeasure) src
```

The DC small-signal transfer function from a V or I source to an output
voltage or current, plus the input and output resistances. Plot
`Transfer Function`: `transfer_function`, `input_resistance`,
`output_resistance`.

```espice
.tf out=v(out) src=VIN
```

### `.sens` { #sens }

```text
.sens v(out[,ref])
```

DC sensitivity of the output to every device parameter, from one adjoint
solve. Plot `Sensitivity Analysis`, one column per instance parameter,
named like ngspice's (`v(r1)`, `v(vcc)`, `v(d1:is)`, ...). A V or I source
contributes its DC value only, not its waveform parameters. A parameter
whose default 0 means infinite (a BJT's `vaf`, `ikf`) reads 0, as in
ngspice.

```espice
.sens out=v(out)
```

### `.dcmatch` { #dcmatch }

```text
.dcmatch v(out[,ref])
```

The 1-sigma DC output spread from device mismatch, from sensitivities
rather than random trials. Sigmas come from the deck's `.variation` block
when it has one. Without one, every `agauss`/`gauss`/`unif`/`aunif`/`limit`
call in the models and parameters is one group, sized by a one-sigma draw
at that call: this is how a PDK such as sky130 states mismatch, so set its
mismatch switch (`.param mc_mm_switch=1`). With neither, each parameter
takes the model's Pelgrom sigma, or unit variance, and a warning says so.
A `.variation` sigma may be an expression over global `.param`s and the
device's own `w`, `l` and `m`, evaluated per device:
`nmos nch vto='avt*1u/sqrt(w*l)'` is Pelgrom scaling (`'expr' %` makes it
relative). Plot `DC Mismatch`: `total_3sigma` and one `<card>@<param>`
column per contribution.

```espice
.dcmatch out=v(out)
```

### `.dcsens`, `.acmatch` { #acmatch }

```text
.dcsens v(out) [FILE= PERTURBATION= INTERVAL= THRESHOLD= GROUPBYDEVICE=]
.acmatch v(out) [THRESHOLD= FILE= INTERVAL= VIRTUAL_SENSITIVITY= SENS_THRESHOLD=]
```

HSPICE's DC sensitivity to each variation group (`DC Sensitivity`) and
the AC mismatch spread over the deck's `.ac` sweep (`AC Mismatch`:
`acm_mag`, `acm_phase`, `acm_re`, `acm_im` and per-group columns). The
listing keywords are checked and have no effect: every group is
published.

### `.dcxf`, `.acxf`, `.dcinc` { #dcxf }

```text
.dcxf v(out[,ref]) [tf]
.dcxf i(Vmeasure) [tf]
.acxf v(out) dec|oct|lin N fstart fstop [tf]
.dcinc
```

`.dcxf` gives the DC transfer function from *every* independent source to
one output, with each source's input impedance and admittance (plot `DC
Transfer Functions`: `tf(v1)`, `zin(v1)`, `yin(v1)`, ...). `tf` skips the
impedances and needs only one solve. `.acxf` does the same over
frequency (`AC Transfer Functions`). `.dcinc` is the incremental DC
response to every source's `AC` magnitude (`DC Incremental Analysis`).

### `.temp` { #temp }

```text
.temp t
```

Sets the circuit temperature in °C. It is no analysis, and the language
writes it `.option temp=`. As in ngspice
44.2, the last `.temp` card wins over every `.options temp=`, whichever
comes first. A `.temp` card with more than one value prints a warning and
the circuit runs at 27 °C. That includes three values, which older
ESPice read as a sweep. To sweep the temperature, use `.dc temp tstart
tstop tstep` (plot `DC transfer characteristic`, first column
`temp-sweep`). To run every analysis at a list of temperatures, use
`.step temp list t1 t2 ...`. A temperature at or below −273.15 °C is
refused.

```espice
.dc temp=lin(-40C, 125C, step=5C)
```

### `.mc` { #mc }

```text
.mc N [sigma]
```

N Monte Carlo trials of the DC operating point. Each trial draws every
nonzero primary value from a Gaussian with relative sigma `sigma`
(default 0.05). Plot `Monte Carlo`, one row per trial, first column `run`.
For controlled variation, use `agauss` and `MONTE=` instead
([chapter 9](../learn/monte-carlo.md)).

```espice
.mc trials=1000 sigma=0.01
```

## Small signal

### `.ac` { #ac }

```text
.ac dec|oct|lin N fstart fstop
.ac POI N f1 ... fN
```

The circuit linearized at its operating point and driven by the sources'
`AC` values. Plot `AC Analysis`, complex, first column `frequency`.
Frequency points are solved in SIMD batches over one factorization
pattern.

```espice
.ac freq=dec(1Hz, 1GHz, n=20)
```

### `.noise` { #noise }

```text
.noise v(out[,ref]) [src] dec|oct|lin N fstart fstop [pts]
```

Output noise and input-referred noise over frequency. `src` is a V or I
source, the input reference. A nonzero `pts` adds each device's
contribution as a column; a resistor with `noisy=0` (or `noise=0`) is
quiet and gets none, as in ngspice. Two plots: `Noise Spectral Density
Curves` (`onoise_spectrum`, `inoise_spectrum` in V/√Hz, and
`onoise_<inst>_<generator>`, `onoise_<inst>` with contributions) and
`Integrated Noise` (`v(onoise_total)`, `v(inoise_total)` in V rms; with an
I source as the input, `i(inoise_total)` in A rms, as ngspice names it).
`.sample` folds the spectrum for sampled systems. A phase-domain circuit's
phase noise in dBc/Hz is 10·log10(onoise²/2); SpiceRack writes HSPICE's
`.acphasenoise` as this `.noise`.

```espice
.noise out=v(out) src=VIN freq=dec(10Hz, 10MHz, n=10) contributions
```

### `.pz` { #pz }

```text
.pz in+ in- out+ out- vol|cur pol|zer|pz
.pz                           the circuit's natural poles
```

Poles and zeros of the transfer function from the input port to the
output port, in rad/s. `vol` is a voltage transfer (the deck must have a
voltage source across the input port), `cur` a current injection. Plot
`Pole-Zero Analysis`, one row of complex columns `pole(1)`, `pole(2)`,
..., `zero(1)`, ....

Up to 1000 unknowns the result is every finite pole and zero. Above that
a dense eigensolver is too slow, and `.pz` reports only the 20 poles and
20 zeros nearest the origin (21 when the 20th is half of a complex pair),
sorted by magnitude, found by shift-invert Arnoldi on the sparse LU. The
plot name then says so and records the count wanted, the shift and the
counts found, e.g. `Pole-Zero Analysis (partial: the 20 roots of each kind
nearest s = 0 rad/s; found 20 poles, 20 zeros)`. The shift moves slightly
off the origin when the transfer has a zero there. Fewer are found when the
circuit has fewer finite roots, or when a zero is too ill-conditioned to
separate from the transfer's zeros at infinity (the far end of a long
ladder).

```espice
.pz in=v(in, 0) out=v(out, 0) drive=voltage find=both
```

### `.disto` { #disto }

```text
.disto dec|oct|lin N fstart fstop [f2/f1]
```

Small-signal distortion by Volterra series, ngspice style. Mark the drive
with `DISTOF1 mag [phase]` on a V card; for intermodulation give the
`f2/f1` ratio and a `DISTOF2` source. Plots `DISTORTION - 2nd harmonic`
and `DISTORTION - 3rd harmonic`, or with two tones `DISTORTION - IM: f1+f2`,
`IM: f1-f2` and `IM: 2f1-f2`, plus a `Distortion Analysis` summary
(`v1_mag`, `v2_mag`, `hd2`, ...).

```espice
.disto freq=dec(1kHz, 100kHz, n=10)
```

### `.sp`, `.lin`, `.net` { #sp }

```text
.sp dec|oct|lin N fstart fstop [donoise]
.lin [SPARCALC=1] [NOISECALC=] [GDCALC=] [FORMAT=touchstone] [FILENAME=] [MIXEDMODE2PORT=xy]
.net v(out) src [RIN= ROUT=]     .net src [rin]
```

S-parameters between the deck's ports. A port is a V card with
`portnum n z0 Z`, its z0 in series in the circuit as in ngspice. The z0
is inside the card: no `.noise`, `.sens`, `.dcmatch`, `.dcsens` or
`.acmatch` row and no `--emir` entry of its own. Plot
`SP Analysis`, in ngspice's block order: `frequency`, the probes of the
last port's unit drive (the branch currents, then the node voltages with
each port's `v(<card>#res)`, as in every ESPice plot), then complex
`v(S_i_j)`, `v(Y_i_j)` and `v(Z_i_j)` columns. `donoise` = 1 adds the
port noise current correlation `v(Cy_i_j)` (A²/Hz) and, with two ports,
`v(NF)`, `v(SOpt)`, `v(NFmin)` and `v(Rn)`. Y does not exist for a
shorted port, nor Z for an open one: those entries are not finite, or
are the size of rounding, and the run goes on, as in ngspice 44.2
(measured: two ports on one 100 Ω shunt give Y = nan, two ports across a
lone series 100 Ω give Z = −4.5e17). `.lin` and `.net` (HSPICE)
run over the `.ac` sweep; `.lin` publishes `S(i,j)`, `Y(i,j)` and more.
Write Touchstone or CITIfile with `--format`. `.lin FORMAT=touchstone`
also writes `<FILENAME or deck name>.s<N>p` where `.save` and `.stim`
write: beside the `-r` file, else in the working directory.

Two V cards on one port number make one balanced port, ESPice's spelling
of HSPICE's mixed-mode P element; ngspice 44.2 refuses the deck
(`Fatal error: vp1_p: duplicate port Index`). The first card in deck order
is the + leg, and each leg runs against its own n−. The two cards must
have the same z0 and the same n− (`UnbalancedPort`), and a third card on
the number is `DuplicatePortNumber`. A balanced port publishes two modes:
differential, v+ − v− against 2·z0, and common, (v+ + v−)/2 against z0/2.
They are ordered as HSPICE writes Touchstone: each port's first mode
(single-ended or differential) in port order, then the balanced ports'
common modes. The probes come from the last port's drive, its + leg's
when it is balanced. `MIXEDMODE2PORT=xy` picks port 1's and port 2's mode
for `.lin`'s H, stability factors and noise: `s` for a single-ended port,
`d` or `c` for a balanced one. `.hblin` refuses a balanced port.

```espice
.espice 1
// port 1 balanced across a and b, port 2 single-ended at c: modes d1, s2, c1
Vp1_p (a 0) vsource  dc=0 port=1 z0=50Ohm
Vp1_n (b 0) vsource  dc=0 port=1 z0=50Ohm
Vp2   (c 0) vsource  dc=0 port=2 z0=50Ohm
Ra    (a c) resistor 50
Rb    (b c) resistor 50
Rab   (a b) resistor 100
.sp freq=dec(1MHz, 1GHz, n=10)
```

```espice
--8<-- "examples/two_port.esp"
```

```sh
espice two_port.esp --format=touchstone --rawfile lc.s2p
```

### `.stb` { #stb }

```text
.stb Vprobe dec|oct|lin N fstart fstop
```

Loop gain through a 0 V probe source placed in the loop. Plot `Stability
Analysis`, `loop_gain`.

### `.lstb` { #lstb }

```text
.lstb mode=single|diff|comm vsource=Vp[,Vn] [localgnd=n] [dec|oct|lin N f1 f2]
```

Loop stability by double injection at one probe (or a differential pair
for `diff` and `comm`), over the `.ac` sweep unless the card gives its
own. Plots `Loop Stability Analysis` (`loop_gain`, `loop_gain_forward`,
`loop_gain_reverse`, `y11` ... `y22`) and `Loop Stability Margins`
(`gain_margin`, `phase_crossover_freq`, `phase_margin`, `unity_gain_freq`,
`loop_gain_minifreq`), which `.meas lstb pm phase_margin` reads.

```espice
.lstb mode=single vsource=Vprobe
```

## Transient

### `.tran` { #tran }

```text
.tran tstep tstop [tstart [tmax]] [uic]
```

The time-domain response. `tstep` sets the default PULSE edges and, with
`(tstop - tstart)/50`, the default step cap (`tmax`, or `.option delmax`):
`.tran 1u 100u 90u` steps at most 0.2 µs. Points before `tstart` are
computed but not saved, and as in ngspice the first saved row is the first
step past `tstart`, not `tstart` itself. `uic` starts from the `.ic` values instead of the
operating point. Trapezoidal integration by default; `.option method=gear`
selects Gear-2, and `.option maxord=1` backward Euler under either method.
As in ngspice, no method runs above order 2, so `maxord` 3 to 6 is Gear-2.
`.option method=trbdf2` selects TR-BDF2: one step is a trapezoid over the
first 2 - sqrt(2) of it and a Gear-2 solve over the rest, so a step costs two
Newton solves, damps the trapezoid's ringing and needs no order drop or step
cut after a breakpoint. It runs on the CPU, one circuit at a time, and
refuses a circuit it cannot roll back mid-step: one with a Verilog module or
another device that keeps state between points, a delay line, VPI, `--emir`
or tangents (`IntegratorUnsupported`, with the reason logged).
Plot `Transient Analysis`, first column `time`.

```espice
.tran stop=10us step=1ns
```

The explicit `tmax` is independent of `tstep`. For example,
`.tran 2p 2000p 0 200p` permits steps up to 200 ps while retaining the
2 ps `tstep` used for default source edges. The adaptive error controller,
device bounds and breakpoints can still require much smaller steps.
Increasing this ceiling can reduce work when the default cap is binding,
but it can also increase waveform and timing error. Compare against
smaller-step results and choose error tolerances for the signals and
measurements that matter. A measured
ceiling experiment separated the speed gain from its accuracy tradeoff.

ESPice also accepts `.options tran_ceiling=duration`. Without an explicit
TMAX or DELMAX, this requests `(tstop - tstart)/10`; the default
`tran_ceiling=compatibility` keeps `min(tstep, (tstop - tstart)/50)`.
TMAX wins over DELMAX, which wins over the policy. The direct query API
uses `Tran.ceiling_policy = .duration`; an explicit `dt_max` wins there too.
The API's compatibility default remains `(tstop - tstart)/50`, without
the deck's TSTEP cap. Integration still starts at zero, so changing TSTART
can change the implicit ceiling even though TSTART suppresses output.

For example, the measured ring controls can be expressed as:

```espice
.option tran_ceiling=duration
.option reltol=1e-5 abstol=1e-14 vntol=1e-8 chgtol=3e-17 trtol=1
.tran stop=2000ps step=2ps
```

This is equivalent to an explicit 200 ps TMAX with those same tolerances.
The policy does not change tolerances or TSTEP. The effective cap also
affects startup and breakpoint scales, just as explicit TMAX does.
The recorded precise ring candidate was faster than equally tight
2 ps settings, but slower than the default-tolerance control; the faster
candidate with looser charge controls failed the strict pointwise screen.
Neither result establishes a universal accuracy or speed improvement.

### `.four` { #four }

```text
.four f0 v(out) [v(out2) ...] [nharm]
```

Fourier coefficients of the last period of the deck's `.tran` (its stop
time, `uic` and `.ic` included), from DC to `nharm` harmonics (default 9).
A deck without a `.tran` runs five periods of `f0` at 200 points per
period. One plot per output, `Fourier Analysis
(THD = x %)` (`Fourier Analysis v(out) (THD = ...)` for several outputs):
`harmonic`, `frequency`, `magnitude`, `phase_deg`. The phase is against a
sine starting at the window, as ngspice's: `sin(0 1 1k)` reads 0 degrees.
An output `v(a,b)` is the difference of the two nodes.

```espice
.four v(out) f0=1kHz
```

### `.fft` { #fft }

```text
.fft v(out[,ref]) [START= STOP= NP= FORMAT=norm|unorm WINDOW= ALFA= FREQ= FMIN= FMAX=]
```

HSPICE FFT of a `.tran` output, resampled on NP points (rounded up to a
power of two) and windowed (`rect`, `bart`, `hann`, `hamm`, `black`,
`harris`, `gauss`, `kaiser`; ALFA, default 3, shapes the last two, and
`kaiser` is the symmetric Kaiser-Bessel window of Harris 1978). Plot
`FFT Analysis v(out)`: `frequency` and one complex column. `.meas fft`
reads THD, SNR, SNDR, ENOB and SFDR from it.

```espice
.fft v(out) np=1024 window=hann
```

### `.trannoise` { #trannoise }

```text
.trannoise tstep tstop
.trannoise v(out) [METHOD=mc|sde] [SEED=] [SAMPLES=] [FMIN=] [FMAX=] [SCALE=] [TIME=]
```

A transient with every device's noise sources sampled. The HSPICE form
runs on the deck's `.tran` card;
`SAMPLES=n` runs n independent noise transients, and `METHOD=sde`
carries the noise covariance instead of sampling and publishes `onoise`.
Plot `Transient Noise Analysis`.

```espice
.trannoise out=v(out) samples=3 seed=1
```

### `.envelope` { #envelope }

```text
.envelope tcarrier tstop
```

Envelope-following transient: full carrier periods
integrated, the envelope stepped across them. Plot `Envelope Analysis`
with per-output `peak(...)` and `rms(...)` columns. Accepts Verilog `.v`
devices: a rejected outer step restores their state with the rest
([digital devices](#digital)).

```espice
.envelope period=1ms stop=5ms
```

### `.matex` { #matex }

```text
.matex tstep tstop
```

Transient by matrix exponential (R-MATEX, Krylov). Plot `MATEX Transient
Analysis`.

```espice
.matex stop=2ms step=1us
```

On a linear circuit two factorizations serve the whole run and only source
corners and `tstep` bound the step. A circuit with a nonlinear device
(diode, MOSFET, B source) runs the exponential Rosenbrock scheme exprb32
instead: each step evaluates the devices once at the accepted point, once
at a stage point and once for the sources, factors C + γG and G, and needs
no Newton iteration. The step adapts to an embedded error estimate held to
a quarter of `reltol·|v| + vntol` (`abstol` on a branch current) per unknown, and stays
within `tstep` and the source corners. A source between corners is
followed by its secant, so a `SIN` source is accurate to the `tstep` you
give. `ZP_TRAN_STATS=1` prints the run's work counts (`matex-stats:`).

A nonlinear `.matex` refuses what the scheme does not cover:

- a charge that is nonlinear in the voltages (a diode `CJO`, MOSFET
  intrinsic or Meyer capacitances): `MatexNonlinearCharge` at the first
  step whose capacitance matrix moved;
- delay lines, digital (`.v`) models, VPI, devices with Newton-iteration
  history, and devices whose accepted-point state changes their currents
  (event-driven switches): `MatexUnsupportedDevice`.

Run `.tran` for those.

## Periodic steady state

### `.pss` { #pss }

```text
.pss f0 [points]
.pss v(osc) f0guess [points [settle]]      autonomous oscillator
.pss gfreq tstab oscnob points harms sciter steadycoeff [uic]     ngspice
```

Periodic steady state by shooting Newton at fundamental `f0` (default 256
points). With an oscillator node, `f0` is a first guess and the period is
solved for. Plot `Periodic Steady State`: one period of every waveform,
first column `time`.

ngspice's form is always an oscillator. It settles for `tstab` seconds, from
the `.ic` values under `uic`. `oscnob` is the phase node; when it names no
net, the solve picks the net that swings most. The form also publishes
ngspice's `Frequency Domain Periodic Steady State Analysis`: `harms` rows,
first column `frequency`, each the DFT magnitude of that harmonic over the
period (row 0 is the mean). `sciter` caps the shooting at `sciter + 1`
residual tests. `steadycoeff` adds ngspice's test: every unknown's period
residual must be within (swing·reltol + vntol, or abstol for a current)
·trtol·steadycoeff. An oscillator that does not converge within the cap
fails (`NoPeriodicSteadyState`); ngspice instead publishes its best cycle.

A driven `.pss` accepts Verilog `.v` devices ([digital devices](#digital)):
every period starts from the digital state of the operating point, and a
converged solve integrates one more period from its end state, which must
repeat the first. If it does not, the digital state is not periodic at
`f0` (a toggle flip-flop clocked at `f0` repeats only at `f0/2`), and the
run fails with `DigitalStateNotPeriodic`, naming the device type. An
output edge exactly at t = T fails the same way when it drives a
capacitive node: its ramp is under way at the end of the period but not at
the operating point, so keep edges off the period seam. An oscillator
`.pss` refuses `.v` devices.

```espice
.pss f0=1kHz points=256
```

### `.pac`, `.pxf` { #pac }

```text
.pac f0 dec|oct|lin N fstart fstop
.pac f0 POI N f1 ... fN
.pxf [v(out)] f0 dec|oct|lin N fstart fstop
.pxf [v(out)] f0 POI N f1 ... fN
```

Periodic AC: the small-signal response around the PSS orbit, driven by the
sources' `AC` values. Plot `Periodic AC Analysis`, complex columns
`tf_h-3` ... `tf_h3`: the transfer to each sideband f + k·f0. `.pxf` is
the periodic transfer function from every source (`Periodic Transfer
Function Analysis`, `pxf_h<k>(out)`). `.pac` names no output: it uses the
last node the deck names, and so does `.pxf` without `v(out)`. Both read
the grid as `.ac` does, `POI` included.

```espice
.pac f0=1kHz freq=dec(10Hz, 10kHz, n=4)
```

### `.pnoise` { #pnoise }

```text
.pnoise v(out[,ref]) src dec|oct|lin N fstart fstop f0 [sidebands]
.pnoise v(out[,ref]) src POI N f1 ... fN f0 [sidebands]
.ptdnoise v(out) TIME=t|sweep [TDELTA=] dec|oct|lin N f1 f2
```

Noise of a periodically driven circuit, folded from up to `sidebands`
(default 7) sidebands. The grid reads as `.ac` does, `POI` included. Plot
`Periodic Noise Analysis`, `pnoise_density`. `.ptdnoise` is the
time-dependent noise at strobe times (`Periodic Time-Dependent Noise
Analysis (time=t)`, `ptdnoise_density`), at the fundamental of the deck's
first driven `.pss` (`MissingAnalysisCard` without one), as `.hbac` takes
the `.hb` tone.

```espice
.pnoise out=v(out) src=Vin freq=dec(10Hz, 10kHz, n=3) f0=1kHz sidebands=3
```

### `.hb` { #hb }

```text
.hb f0 [harmonics]
.hb v(osc) f0guess [harmonics]                 autonomous
.hb TONES=f1 f2 ... NHARMS=n1 n2 ... [INTMODMAX=m] [SUBHARMS=k] [SS_TONE=i]
```

Harmonic balance (default 8 harmonics). The multitone `TONES=` form gives
quasi-periodic solutions and reports phasors. Plot `Harmonic Balance`, first
column `frequency`, one row per harmonic. Refuses Verilog `.v` devices, as
do `.hbac`, `.hbxf`, `.hbnoise`, `.hblin` and `.phasenoise` ([digital
devices](#digital)).

```espice
.hb f0=1kHz harmonics=8
```

### `.hbac`, `.hbxf`, `.hbnoise` { #hbac }

```text
.hbac dec|oct|lin N f1 f2 [f0 [K]]
.hbxf v(out) dec|oct|lin N f1 f2 [f0 [K]]
.hbnoise v(out[,ref]) [Vsrc] dec|oct|lin N f1 f2 [f0 [K [M]]]
```

The `.pac`, `.pxf` and `.pnoise` sweeps on the harmonic-balance orbit
instead of the shooting one. Without `f0` they take the deck's `.hb`
tone. Plots `Harmonic Balance AC Analysis`, `Harmonic Balance Transfer
Function Analysis`, `Harmonic Balance Noise Analysis` (`hbnoise_density`).

### `.hblin` { #hblin }

```text
.hblin dec|oct|lin N f1 f2 [NOISECALC=0|1] [FILENAME= DATAFORMAT=]
```

S-parameters of the deck's ports around the `.hb` solution. Plot
`Harmonic Balance LIN Analysis`, `S(i,j)` columns. `NOISECALC=1` adds
`NF`, the single-sideband noise figure from port 1 to port 2 at 290 K.

### `.phasenoise` { #phasenoise }

```text
.phasenoise v(out) dec|oct|lin N f1 f2 [f0 [K]] [METHOD=0|1|2] [CARRIERINDEX=k]
```

Oscillator phase noise about the autonomous HB solution of the deck's
`.hb v(osc) f0guess` (or the tone given here). Plot `Phase Noise Analysis`,
`phnoise`.

```espice
.phasenoise out=v(t) freq=dec(1kHz, 1MHz, n=2)
```

### `.qpss` { #qpss }

```text
.qpss f1 f2 [k1 [k2]]
```

Two-tone quasi-periodic steady state, keeping `k1` and `k2` harmonics of
each tone (default 5). Plot `Quasi-Periodic Steady State`. Refuses Verilog
`.v` devices ([digital devices](#digital)).

```espice
.qpss f1=1000 f2=1414.2 nharms=[2, 2]
```

### Digital devices { #digital }

A Verilog `.v` module loaded with `.hdl` (or `.verilog`) runs an event
engine whose committed time only moves forward. Analyses that step time
forward (`.op`, `.dc`, `.tran` and the rest) accept it. Of the analyses
that rewind time:

| Analysis | `.v` devices | Why |
|---|---|---|
| `.pss` (driven) | accepted | every period restarts from saved device state; the solve checks that the digital state repeats |
| `.pac`, `.pxf`, `.pnoise` | accepted, with a warning | they shoot as `.pss` does, with its restart and check; a `.v` device's outputs are linearized as their output conductance, so no small signal passes through its logic |
| `.envelope` | accepted | a rejected outer step restores saved device state |
| `.pss` with an oscillator node | refused | its start-up integrates guess periods each from t = 0 |
| `.hb`, `.hbac`, `.hbxf`, `.hbnoise`, `.hblin`, `.phasenoise` | refused | harmonic balance evaluates every time sample of the period from one device state, and the engine advances only in time order |
| multi-tone `.hb`, `.qpss` | refused | two time axes leave no single time order to advance the engine along |

A refusal fails the query with `DigitalDeviceUnsupported` and a warning
naming the device type and the reason.

Under `.pac`, `.pxf` and `.pnoise` a clock or LO from a `.v` device
reaches the analog circuit through the periodic orbit, but a small signal
that would move one of its edges in time does not: each run logs a warning
naming the device type and saying so.

## Safe operating area { #soa }

`.option soa` (in a legacy deck `.option soa=1`, or ngspice's
`.option warn=1`) holds every accepted
point of each operating point, DC sweep and transient to the limits the
model cards state: `vgs_max`, `vgd_max`, `vgb_max`, `vds_max`, `vbs_max`,
`vbd_max` (MOS), `vbe_max`, `vbc_max`, `vce_max` (BJT) and `bv_max`
(diode, resistor, capacitor). Each limit bounds the
magnitude of its terminal voltage; a diode's `bv_max` bounds its reverse voltage.

```espice
.espice 1
.title "SOA check"
V1 (d 0)     vsource 1V
V2 (g 0)     vsource pwl((0, 0), (1us, 2V), (2us, 0), (3us, 2V), (4us, 0))
M1 (d g 0 0) nm
.model nm mos1 type=n vgs_max=1.8 vds_max=1.95
.option soa maxwarns=20
.tran stop=4us step=10ns
```

Here the gate passes 1.8 V twice. Each excursion prints one line on
stderr, with its peak and window (no window at an operating point, the
sweep value in a DC sweep), then the count:

```text
soa: <instance> <quantity> = <peak> V > <key> <limit> V from <t1> to <t2> s (tran)
soa: <n> excursions on <m> instances
```

A value exactly at the limit passes. An excursion runs from the first
point past the limit to the first point back at or under it. `maxwarns`
(default 5) caps the printed lines; the count includes every excursion. A
limit whose terminal `.save` leaves out is not checked, and the count of
such checks is printed. `.biaschk` stays for expressions a rating table
cannot state.

A kit whose model cards state no limits can name them in a file:

```espice
.option soa soalimits="sky130_soa.json"
```

```json
{"sky130_fd_pr__nfet_01v8": {"vds_max": 1.95, "vgs_max": 1.95}}
```

Each name rates the models it equals or starts with (so a binned model's
`name.1`, `name.2`, ...); the longest such name wins. The file reaches
only a model card that states none of its device's limits, so a card
value is never shadowed. The path is relative to the deck. A file that is
not one such object of finite numbers under the keys above refuses the
deck, naming the file.

The counts are measurable: `.meas tran soa_n = soa_count()` is the
number of excursions in the result the card reads (each `.step` point its
own); it has no value where a limit was not checked. Under
`--measures` ([output](output.md#measurements-as-json)) each excursion is
also an object under `soa`.

## RC reduction { #rcreduce }

`.option rcreduce=<fmax>` (hertz; absent or 0 is off) shrinks the linear RC
networks of a deck, a post-layout netlist's extracted parasitics above all,
before the circuit is built, in the style of TICER (Sheehan, ICCAD 1999):

1. Exact merges first: parallel resistors and parallel capacitors, and every
   node with no capacitance (a resistor chain, a star, a dangling resistor)
   by the star-mesh transform, exact at every frequency.
2. Then quick nodes, whose time constant C/G (its capacitance over its
   conductance) is below 0.1 / (2 pi fmax): star-mesh on the conductances,
   and the node's capacitance shared out to its neighbours in proportion to
   their conductances. DC is exact; with one driver the Elmore delay to every
   kept node is exact; above that the error grows as fmax is approached, so
   keep input edges slower than 0.35 / fmax.

A node is eliminated only when it is not ground, every card on it is a plain
`R` or `C` with a constant value (two nets, one number: no model, no
`key=value`, no expression), no `.print`, `.plot`, `.probe`, `.graph`,
`.save`, `.meas`, `.ic`, `.nodeset` or analysis card names it or a card on
it, no card's expression reads it (`v(n)` in a behavioural source), it has
at most 8 neighbours, and eliminating it adds no element and no matrix
entry. Nodes go in a fixed order, so a deck always reduces the same
way. One line reports the result; for the 1000-section ladder of
`src/tests/rcreduce.zig` (10 ohm, 1 fF per section) it reads:

```
note: rcreduce: fmax 8e10 Hz: nodes 1002 -> 126, elements 2002 -> 252 (1 merged exactly, 875 quick)
```

Only `.op`, `.dc` (of a source), `.ac` and `.tran` see the reduced circuit.
A deck with any other analysis (`.noise`, whose per-resistor contributions
the reduction changes, among them), with `.step`, `.alter`, a `SWEEP`, Monte
Carlo, a live or swept `.param`, a `.save` of every operating point, or a `.dc`
of an R or C card runs unreduced, and the note says why. Eliminated nodes
have no output column, and a reduced resistor or capacitor has no card
name, so `--emir` reports the reduced network's elements. HSPICE's
`.option sim_la`/`la_freq` are not read as this option: they select its PACT
or PI algorithm, and `la_freq=0` drops every capacitor.

```spice
RC ladder, reduced
.option rcreduce=8e10
V1 drv 0 pulse(0 1 0 100p 100p 1u 2u)
Rd drv n0 50
R1 n0 n1 10
C1 n1 0 1f
R2 n1 n2 10
C2 n2 0 1f
R3 n2 n3 10
C3 n3 0 1f
R4 n3 n4 10
C4 n4 0 1f
.save v(n4)
.tran 10p 1n
.end
```

## Runs over variants

These wrap other analyses rather than being analyses themselves; see the
[language reference](language.md#sweeps):

- `.step` reruns every analysis per point; plots are named
  `<plot> (name=value)`.
- `.alter` blocks rerun the deck with changes: `<plot> (alter=n)`. With
  `.step` too, the base run keeps its step points and each `.alter` run
  steps again.
- `sweep data(...)`, `sweep monte(...)` and `sweep optimize(...)` on one
  analysis (legacy `SWEEP DATA=`, `MONTE=`, `OPTIMIZE=`):
  `<plot> (monte=n)`, `(optimize=...)`.
- `.step temp`: `<plot> (temp=t)`.
- `.mosra` adds `MOSRA Degradation` (aging per device) and reruns the
  aged circuit.
- `sweep monte(n, sigma_scale=[...], fail=...)` estimates a failure rate
  too rare to count (below).
- `.wcd` finds each spec's worst-case distance in sigmas (below).

### Scaled-sigma sampling { #scaled-sigma }

Brute-force Monte Carlo resolves a failure tail to about 4σ in 10⁵ trials.
A replicated cell needs more: 32 comparators at a 3σ chip target need 4σ
each, and a bit cell needs 6σ. Scaled-sigma sampling (Sun, Li, Liu, Luo,
Gu, "Fast statistical analysis of rare circuit failure events via
scaled-sigma sampling", IEEE TCAD 34(7), 2015) draws with every sigma
made larger, where failures are common, and extrapolates back:

```espice
--8<-- "examples/monte_sss.esp"
```

- `sigma_scale=[s1, ...]` (legacy `SIGMA_SCALE=s1,...`) runs the
  `monte` trials at each scale: every
  statistical parameter (`agauss`/`gauss` draws, `.variation` local and
  global, `DEV`/`LOT`, a kit's in-model mismatch) is drawn with its sigma
  multiplied by s. A uniform (`unif`, `aunif`) is scaled in its
  standard-normal image, Φ(s·Φ⁻¹(u)), so its mass moves to its edges; a
  `limit` is unchanged. Each scale's trials are numbered after the last
  scale's (`(monte=n)` plots), so the scales draw independently.
- `fail=` (legacy `FAIL='...'`) is a boolean expression over the
  analysis's own `.meas` names. A trial whose measure has no value, or that did not converge,
  counts as a failure.
- ESPice fits ln P_f(s) = α + β·ln s − γ/s² by weighted least squares
  over the scales where some, but not all, trials failed (weights from the
  binomial counts), extrapolates to s = 1, and prints, in place of the
  Monte Carlo statistics of that analysis, the table `scale trials
  failures`, then `P_f(1)`, its 95 % interval and the equivalent sigma
  Φ⁻¹(1 − P_f).
- The interval is statistical only: the model's own error at s = 1 is not
  in it. The extrapolation is long, so the interval is wide. On
  `docs/examples/monte_sss.sp` (1000 trials at each of five scales, true
  P_f = Q(5) = 2.9e-7) it prints P_f(1) = 4.7e-6 in [1.7e-11, 1.0], and
  so does `docs/examples/monte_sss.esp`.
- Fewer than three such scales is refused, naming the scales where none or
  all trials failed: the run's exit status is an error. `--measures`
  writes the same numbers as `{"kind": "sss", ...}`.
- Seeds follow `.option seed`, so a run is reproducible. Refused:
  `sampling_method=lhs` (its counts are not binomial), `.alter`, a second `MONTE` card of the same analysis,
  `MONTE=list(...)`, and a bare `.dc MONTE=n`.

### Worst-case distance { #wcd }

Design centering measures each spec's margin as its worst-case distance
β_w: the distance in sigmas from the nominal point to the nearest failing
point in the space of the statistical parameters, with partial yield
Φ(β_w) (Antreich, Graeb, Wieser, IEEE TCAD 13(1), 1994). It reaches 6σ
statements without 10⁹ samples:

```espice
--8<-- "examples/wcd_ota.esp"
```

- `.wcd (m1 op L1) (m2 op L2) ... [maxiter=20] [tol=0.01] [top=5]`
  (legacy `.wcd m1 'op L1' ... MAXITER= TOL= TOP=`): each named `.meas`
  with its bound is a spec. `op` is `>=`, `>`, `<=` or
  `<` (the same for a continuous measure); `L` is a number or a `.param`
  expression.
- The statistical parameters are the ones `SWEEP MONTE` draws: each
  `.variation` local row per device, each global row and `LOT` per model
  and parameter, each `DEV` per device, and each `agauss`/`gauss`/`unif`/
  `aunif` call that moves a device parameter, a kit's mismatch included.
  Each is one standard-normal coordinate, 0 at its nominal; a uniform
  enters through Φ.
- The search is FORM by iHL-RF (Zhang and Der Kiureghian, 1995): at the
  current point, the gradient of the margin from forward differences of
  0.1σ, a step to the nearest point of the linearized boundary, then a
  line search on the merit ½‖z‖² + c|g| with real simulations. It stops
  when β would change by less than `TOL` and the boundary is nearer than
  `TOL`, both in sigmas.
- A `.dc` or `.tran` spec takes its gradient from tangent rows of one run
  (as `SWEEP OPTIMIZE` does); other analyses, and a `.tran` the tangents
  cannot follow (`uic`, Gear above order 2, a GPU backend), run one
  simulation per coordinate, `--jobs` at a time. `sims` counts the real
  simulations. Every operating point starts cold, so the report is the
  same at any `--jobs`.
- The report, after the `.meas` results, has one line per spec: its
  bound, β_w (positive when the nominal point passes), Φ(β_w), the
  gradient rounds, the simulations and the `TOP` coordinates of the
  worst-case point by size, `name +2.90s`. Under `.step`, one table per
  point. A search that does not converge in `MAXITER` rounds says so and
  prints the β of its last simulated point, never a predicted one; a
  measure no parameter moves has no β. `--measures` writes each as
  `{"kind": "wcd", ...}`.
- β_w is local: a spec that fails on both sides (an offset's magnitude)
  has a design point on each; write one spec per side.
- Refused: `.alter`, `SWEEP OPTIMIZE`, a `limit`
  or a multiplier draw that moves a parameter, a deck with no statistical
  parameter, a point that changes the topology (a parameter a B source
  reads), and a spec whose analysis runs only under a `SWEEP DATA` card.
