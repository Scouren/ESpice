//! The language path against the legacy path, one circuit through both:
//! a deck in the ESPice language through `prepareLanguage` (the reader,
//! the elaborator, `device.build`, `publish`) and its legacy twin through
//! `prepare` and `build` (the front end that ships) give the same
//! `Prepared`: the frozen circuit in every field the bound golden prints
//! and more (build_agree.zig `expectSameCircuit`), and the deck in every
//! field, part by part, numbers by their bits. A name compares as the
//! legacy reader flattens it (`<letter>.<path>`, ngspice's) against the
//! language's `<path>` (tools/flat_name.zig's rule). The docs twins divider
//! and sources are copied byte for byte from docs/examples/*.sp and
//! tests/lang/examples/*.esp, but for one `DC 0` (below); the other decks
//! are written here,
//! each from statements the elaborator reads, every number one both
//! readers read exactly (a small whole mantissa times a power of ten).
//! Oracle: the legacy path (a differential test); a refusal's row and
//! place, and a statement nothing reads yet, by hand.

const std = @import("std");
const testing = std.testing;
const core = @import("core");
const device = @import("device");
const input = @import("../Jobs.zig");
const same = @import("build_agree.zig");

/// docs/examples/divider.sp and tests/lang/examples/divider.esp.
const divider_sp = "Voltage divider\n* A 10 V source across 1k over 3k.\nV1 in 0 DC 10\nR1 in out 1k\nR2 out 0 3k\n.op\n.end\n";
const divider_esp = ".title \"Voltage divider\"\n// A 10 V source across 1k over 3k.\nV1 (in 0)  vsource  dc=10V\nR1 (in out) resistor r=1k\nR2 (out 0)  resistor r=3k\n.op\n";

/// A hierarchy: docs/examples/opamp_subckt without its AC drive and its
/// `.tf` and `.ac`, with R1 a number.
const amp_sp =
    \\hierarchy
    \\.subckt amp inp inn out a0=100k rout=10
    \\E1 int 0 inp inn {a0}
    \\R1 int p1 15.9k
    \\C1 p1 0 1u
    \\E2 drv 0 p1 0 1
    \\Ro drv out {rout}
    \\.ends amp
    \\VIN in 0 DC 0.1
    \\R1 in inv 1k
    \\R2 inv out 10k
    \\X1 0 inv out amp a0=200k
    \\RL out 0 10k
    \\.op
    \\.end
    \\
;
const amp_esp =
    \\.title "hierarchy"
    \\.subckt amp (inp inn out) a0=100k rout=10 {
    \\    E1 (int 0 inp inn) vcvs gain=a0
    \\    R1 (int p1) resistor r=15.9k
    \\    C1 (p1 0) capacitor c=1uF
    \\    E2 (drv 0 p1 0) vcvs gain=1
    \\    Ro (drv out) resistor r=rout
    \\}
    \\VIN (in 0) vsource dc=0.1V
    \\R1 (in inv) resistor r=1k
    \\R2 (inv out) resistor r=10k
    \\X1 (0 inv out) amp a0=200k
    \\RL (out 0) resistor r=10k
    \\.op
    \\
;

/// Every source and controlled source the elaborator reads, a current
/// source with `m=`, an inductor and a capacitor, each node with a DC path.
const flat_sp =
    \\flat
    \\V1 a 0 DC 2
    \\I1 0 b 1m m=2
    \\R1 a b 1k
    \\R2 b 0 2k
    \\L1 b c 1u
    \\R3 c 0 1k
    \\C1 c 0 1n
    \\E1 e 0 b 0 3
    \\RE e 0 1k
    \\G1 0 g b 0 1m
    \\RG g 0 1k
    \\.op
    \\.end
    \\
;
const flat_esp =
    \\.title "flat"
    \\V1 (a 0) vsource dc=2V
    \\I1 (0 b) isource dc=1mA m=2
    \\R1 (a b) resistor r=1k
    \\R2 (b 0) resistor r=2k
    \\L1 (b c) inductor l=1uH
    \\R3 (c 0) resistor r=1k
    \\C1 (c 0) capacitor c=1nF
    \\E1 (e 0 b 0) vcvs gain=3
    \\RE (e 0) resistor r=1k
    \\G1 (0 g b 0) vccs gm=1mS
    \\RG (g 0) resistor r=1k
    \\.op
    \\
;

/// docs/examples/sources.sp and tests/lang/examples/sources.esp. A source
/// with a wave and no DC value has `dc` 0 in the language (language.md
/// "Sources"), where the old pass wrote the wave's value at t = 0 (0.5 for
/// VS, 0 for the other three): the legacy twin spells `DC 0`, the rewrite
/// a translator makes. A transient starts from the wave either way.
const sources_sp = "Independent source waveforms\n* Each source drives its own 1k load, so every node shows its waveform.\nVP p 0 PULSE(0 1 1m 0.1m 0.1m 2m 5m)\nVS s 0 DC 0 SIN(0.5 0.5 1k)\nVW w 0 PWL(0 0 1m 1 3m 1 4m 0)\nVE e 0 EXP(0 1 1m 0.5m 3m 0.5m)\nIC 0 c DC 1m\nRP p 0 1k\nRS s 0 1k\nRW w 0 1k\nRE e 0 1k\nRC c 0 1k\n.tran 10u 5m\n.end\n";
const sources_esp = ".title \"Independent source waveforms\"\n// Each source drives its own 1k load, so every node shows its waveform.\nVP (p 0) vsource wave=pulse(0, 1V, td=1ms, tr=0.1ms, tf=0.1ms, pw=2ms, per=5ms)\nVS (s 0) vsource wave=sin(0.5V, 0.5V, freq=1kHz)\nVW (w 0) vsource wave=pwl(points=[(0, 0), (1ms, 1V), (3ms, 1V), (4ms, 0)])\nVE (e 0) vsource wave=exp(0, 1V, td1=1ms, tau1=0.5ms, td2=3ms, tau2=0.5ms)\nIC (0 c) isource dc=1mA\nRP (p 0) resistor r=1k\nRS (s 0) resistor r=1k\nRW (w 0) resistor r=1k\nRE (e 0) resistor r=1k\nRC (c 0) resistor r=1k\n.tran stop=5ms step=10us\n";

/// Every wave with what it leaves to the `.tran` defaults, an AC drive
/// with a phase and both distortion tones, a
/// pwl's `r=` and `td=`, a current sffm with `m=` and both phases, and a
/// current AC drive. The legacy AM is ngspice's `AM(VO VMO VMA FM FC)`,
/// which the old pass maps onto the model's order (net_sources.zig
/// `amArgs`): VA = VMA, VO = VMO/VMA, OFF = VO. Every legacy card with a
/// wave whose value at t = 0 is not 0 spells `DC 0`, the language's `dc`
/// when not given. No deck here leans on an old-pass rule the guide
/// overrules (E6a-sources.md 2.6): each such case has its own test in
/// sources_test.zig.
const waves_sp =
    \\waves
    \\V1 a 0 PULSE(0 1 0 0 0 100u)
    \\V2 b 0 DC 0 SIN(500m 1 0 0 0 90)
    \\V3 c 0 DC 0 EXP(1 0 0 0 100u)
    \\V4 d 0 SFFM(0 1)
    \\V5 e 0 AM(500m 1 1 1k 1meg)
    \\V6 f 0 DC 1 AC 2 30 DISTOF1 500m 30 DISTOF2 250m
    \\V7 g 0 DC 0 PWL(0 2 250u 1 500u 0) r=250u td=125u
    \\I1 0 a DC 0 SFFM(0 1 4k 2 8k 90 30) m=3
    \\I2 0 b DC 1m AC 1
    \\R1 a 0 1k
    \\R2 b 0 1k
    \\R3 c 0 1k
    \\R4 d 0 1k
    \\R5 e 0 1k
    \\R6 f 0 1k
    \\R7 g 0 1k
    \\.tran 1u 1m
    \\.end
    \\
;
const waves_esp =
    \\.title "waves"
    \\V1 (a 0) vsource wave=pulse(0, 1V, pw=100us)
    \\V2 (b 0) vsource wave=sin(500mV, 1V, phase=90deg)
    \\V3 (c 0) vsource wave=exp(1V, 0, td2=100us)
    \\V4 (d 0) vsource wave=sffm(0, 1V)
    \\V5 (e 0) vsource wave=am(1V, 1, fm=1kHz, fc=1MHz, off=500mV)
    \\V6 (f 0) vsource dc=1V ac=2V acphase=30deg distof1=(500m, 30) distof2=250m
    \\V7 (g 0) vsource wave=pwl(points=[(0, 2V), (250us, 1V), (500us, 0)], r=250us, td=125us)
    \\I1 (0 a) isource m=3 wave=sffm(0, 1A, fm=4kHz, mdi=2, fc=8kHz, phasem=90, phasec=30)
    \\I2 (0 b) isource dc=1mA ac=1A
    \\R1 (a 0) resistor r=1k
    \\R2 (b 0) resistor r=1k
    \\R3 (c 0) resistor r=1k
    \\R4 (d 0) resistor r=1k
    \\R5 (e 0) resistor r=1k
    \\R6 (f 0) resistor r=1k
    \\R7 (g 0) resistor r=1k
    \\.tran stop=1ms step=1us
    \\
;

/// A current-controlled source of each kind on one voltage source (a
/// chain of two 0 V sense branches), a mutual inductance, a laplace and a
/// delay filter: written here in both languages (the language guide's
/// SPICE column: `F1 p n Vsense gain`, `H1 p n Vsense r`, `K1 L1 L2 k`,
/// `E1 p n LAPLACE a b num / den`, `E1 p n DELAY a b TD=`).
const refs_sp =
    \\refs
    \\V1 a 0 DC 1
    \\R1 a b 1k
    \\R2 b 0 1k
    \\F1 c 0 V1 2
    \\R3 c 0 1k
    \\H1 d 0 V1 500
    \\R4 d 0 1k
    \\L1 b e 1m
    \\R5 e 0 1k
    \\L2 f 0 4m
    \\R6 f 0 1k
    \\K1 L1 L2 0.5
    \\E1 g 0 LAPLACE b 0 1 / 1 1m
    \\R7 g 0 1k
    \\G1 h 0 DELAY b 0 TD=1n
    \\R8 h 0 1
    \\.op
    \\.end
    \\
;
const refs_esp =
    \\.title "refs"
    \\V1 (a 0) vsource dc=1V
    \\R1 (a b) resistor r=1k
    \\R2 (b 0) resistor r=1k
    \\F1 (c 0) cccs gain=2 probe=V1
    \\R3 (c 0) resistor r=1k
    \\H1 (d 0) ccvs r=500Ohm probe=V1
    \\R4 (d 0) resistor r=1k
    \\L1 (b e) inductor l=1mH
    \\R5 (e 0) resistor r=1k
    \\L2 (f 0) inductor l=4mH
    \\R6 (f 0) resistor r=1k
    \\K1 () mutual k=0.5 inductors=[L1, L2]
    \\E1 (g 0) bsource v=laplace(v(b), num=[1], den=[1, 1ms])
    \\R7 (g 0) resistor r=1k
    \\G1 (h 0) bsource i=delay(v(b), td=1ns)
    \\R8 (h 0) resistor r=1Ohm
    \\.op
    \\
;

/// A current-controlled source inside a subcircuit, twice: each instance
/// senses its own source.
const sensed_sp =
    \\sensed
    \\.subckt s p
    \\Vs p q DC 0
    \\Rs q 0 1k
    \\Fs r 0 Vs 1
    \\Rr r 0 1k
    \\.ends s
    \\V1 a 0 DC 1
    \\X1 a s
    \\X2 a s
    \\.op
    \\.end
    \\
;

const sensed_esp =
    \\.title "sensed"
    \\.subckt s (p) {
    \\    Vs (p q) vsource dc=0V
    \\    Rs (q 0) resistor r=1k
    \\    Fs (r 0) cccs gain=1 probe=Vs
    \\    Rr (r 0) resistor r=1k
    \\}
    \\V1 (a 0) vsource dc=1V
    \\X1 (a) s
    \\X2 (a) s
    \\.op
    \\
;

/// Ports (language.md "Sources"; the legacy `portnum`, net_card.zig:
/// 107-120): a plain source first, then a port with an AC drive, one with
/// a band, and a balanced port, each port's z0 in series into its load.
const ports_sp =
    \\ports
    \\V0 x 0 DC 1
    \\R0 x 0 1k
    \\V1 a 0 DC 1 AC 1 portnum 1 z0 50
    \\R1 a 0 50
    \\V2 b 0 DC 2 portnum 2 z0 75 hblin_h=1 hblin_s=-1
    \\R2 b 0 1k
    \\VP d 0 DC 0 portnum 3 z0 50
    \\VN e 0 DC 0 portnum 3 z0 50
    \\R3 d e 100
    \\R4 d 0 1k
    \\R5 e 0 1k
    \\.op
    \\.end
    \\
;
const ports_esp =
    \\.title "ports"
    \\V0 (x 0) vsource dc=1V
    \\R0 (x 0) resistor r=1k
    \\V1 (a 0) vsource dc=1V ac=1V port=1 z0=50Ohm
    \\R1 (a 0) resistor r=50Ohm
    \\V2 (b 0) vsource dc=2V port=2 z0=75Ohm hblin_h=1 hblin_s=-1
    \\R2 (b 0) resistor r=1k
    \\VP (d 0) vsource dc=0 port=3 z0=50Ohm
    \\VN (e 0) vsource dc=0 port=3 z0=50Ohm
    \\R3 (d e) resistor r=100Ohm
    \\R4 (d 0) resistor r=1k
    \\R5 (e 0) resistor r=1k
    \\.op
    \\
;

/// A port first, and a capacitor, whose bucket (c) the legacy pass binds
/// between the sources' (v) and the resistors' (r): its protos come
/// resistor, source, capacitor, its cards source, capacitor, resistor
/// (net_builder.zig `build`, Builder.zig `countCard`).
const port_first_sp =
    \\port first
    \\V1 a 0 DC 1 portnum 1 z0 50
    \\R1 a b 50
    \\C1 b 0 1n
    \\R2 b 0 1k
    \\.op
    \\.end
    \\
;
const port_first_esp =
    \\.title "port first"
    \\V1 (a 0) vsource dc=1V port=1 z0=50Ohm
    \\R1 (a b) resistor r=50Ohm
    \\C1 (b 0) capacitor c=1nF
    \\R2 (b 0) resistor r=1k
    \\.op
    \\
;

/// docs/examples/controlled.sp and tests/lang/examples/controlled.esp,
/// byte for byte: the four controlled sources and a B source.
const controlled_sp =
    \\The four controlled sources and a B source
    \\V1 in 0 DC 2
    \\R1 in 0 1k
    \\* VCVS: v(e) = 3 * v(in)
    \\E1 e 0 in 0 3
    \\RE e 0 1k
    \\* VCCS: 1 mA/V from in, pushed into node g
    \\G1 0 g in 0 1m
    \\RG g 0 1k
    \\* Current through Vsense sets F (CCCS) and H (CCVS)
    \\Vsense in sense DC 0
    \\RS sense 0 2k
    \\F1 0 f Vsense 2
    \\RF f 0 1k
    \\H1 h 0 Vsense 500
    \\RH h 0 1k
    \\* Behavioural source: any expression of node voltages
    \\B1 b 0 V={v(in)*v(in)/4}
    \\RB b 0 1k
    \\.op
    \\.end
    \\
;

const controlled_esp =
    \\.title "The four controlled sources and a B source"
    \\V1 (in 0) vsource  dc=2V
    \\R1 (in 0) resistor r=1k
    \\// vcvs: v(e) = 3 * v(in)
    \\E1 (e 0 in 0) vcvs gain=3
    \\RE (e 0)      resistor r=1k
    \\// vccs: 1 mA/V from in, pushed into node g
    \\G1 (0 g in 0) vccs gm=1mS
    \\RG (g 0)      resistor r=1k
    \\// The current through Vsense sets F1 (cccs) and H1 (ccvs)
    \\Vsense (in sense) vsource dc=0
    \\RS (sense 0) resistor r=2k
    \\F1 (0 f)     cccs gain=2 probe=Vsense
    \\RF (f 0)     resistor r=1k
    \\H1 (h 0)     ccvs r=500Ohm probe=Vsense
    \\RH (h 0)     resistor r=1k
    \\// Behavioural source: any expression of node voltages
    \\B1 (b 0) bsource v=v(in)*v(in)/4
    \\RB (b 0) resistor r=1k
    \\.op
    \\
;

/// The four behavioural devices in batch order (`bsource`, `bsource_d`,
/// `bsource_di`, `bsource_i`; spec decision 11), a `pwl`, a subcircuit
/// parameter in an expression and a `table` form.
const variants_sp =
    \\variants
    \\V1 a 0 DC 2
    \\R1 a 0 1k
    \\B1 b 0 V={v(a)*3}
    \\RB b 0 1k
    \\B5 p 0 V={pwl(v(a), 0, 0, 1, 2, 4, 3)}
    \\RP p 0 1k
    \\.subckt sc o i k=2
    \\B1 o 0 V={k*v(i)}
    \\R1 o 0 1k
    \\.ends sc
    \\X1 s a sc k=3
    \\E1 t 0 TABLE {v(a)} = (0,0) (4,8)
    \\RT t 0 1k
    \\B3 d 0 V={ddt(v(a))+v(a)}
    \\RD d 0 1k
    \\B4 e 0 I={ddt(v(a))+v(a)}
    \\RE e 0 1k
    \\B2 c 0 I={v(a)*2}
    \\RC c 0 1k
    \\.op
    \\.end
    \\
;

const variants_esp =
    \\.title "variants"
    \\V1 (a 0) vsource dc=2V
    \\R1 (a 0) resistor r=1k
    \\B1 (b 0) bsource v=v(a)*3
    \\RB (b 0) resistor r=1k
    \\B5 (p 0) bsource v=pwl(v(a), 0, 0, 1, 2, 4, 3)
    \\RP (p 0) resistor r=1k
    \\.subckt sc (o i) k=2 {
    \\    B1 (o 0) bsource v=k*v(i)
    \\    R1 (o 0) resistor r=1k
    \\}
    \\X1 (s a) sc k=3
    \\E1 (t 0) bsource v=table(v(a), points=[(0, 0), (4, 8)])
    \\RT (t 0) resistor r=1k
    \\B3 (d 0) bsource v=ddt(v(a))+v(a)
    \\RD (d 0) resistor r=1k
    \\B4 (e 0) bsource i=ddt(v(a))+v(a)
    \\RE (e 0) resistor r=1k
    \\B2 (c 0) bsource i=v(a)*2
    \\RC (c 0) resistor r=1k
    \\.op
    \\
;

/// A sum of nine node voltages: more controls than one `bsource` has
/// (eight), so the lowering cuts a piece off (net_tape.zig:65-72).
const pieces_sp =
    \\pieces
    \\V1 n1 0 DC 9
    \\R1 n1 n2 1k
    \\R2 n2 n3 1k
    \\R3 n3 n4 1k
    \\R4 n4 n5 1k
    \\R5 n5 n6 1k
    \\R6 n6 n7 1k
    \\R7 n7 n8 1k
    \\R8 n8 n9 1k
    \\R9 n9 0 1k
    \\B1 o 0 V={v(n1)+v(n2)+v(n3)+v(n4)+v(n5)+v(n6)+v(n7)+v(n8)+v(n9)}
    \\RO o 0 1k
    \\.op
    \\.end
    \\
;

const pieces_esp =
    \\.title "pieces"
    \\V1 (n1 0) vsource dc=9V
    \\R1 (n1 n2) resistor r=1k
    \\R2 (n2 n3) resistor r=1k
    \\R3 (n3 n4) resistor r=1k
    \\R4 (n4 n5) resistor r=1k
    \\R5 (n5 n6) resistor r=1k
    \\R6 (n6 n7) resistor r=1k
    \\R7 (n7 n8) resistor r=1k
    \\R8 (n8 n9) resistor r=1k
    \\R9 (n9 0) resistor r=1k
    \\B1 (o 0) bsource v=v(n1)+v(n2)+v(n3)+v(n4)+v(n5)+v(n6)+v(n7)+v(n8)+v(n9)
    \\RO (o 0) resistor r=1k
    \\.op
    \\
;

/// A tape that reads a ccvs's and a voltage source's branch: bound after
/// every batch, its card and its probe last (net_branches.zig:110-131).
const late_sp =
    \\late
    \\Vs a 0 DC 2
    \\R1 a o2 1k
    \\R2 o2 0 1k
    \\B1 o 0 V={i(H1)*2+i(Vs)}
    \\R3 o 0 1k
    \\H1 p 0 Vs 500
    \\R4 p 0 1k
    \\.op
    \\.end
    \\
;

const late_esp =
    \\.title "late"
    \\Vs (a 0) vsource dc=2V
    \\R1 (a o2) resistor r=1k
    \\R2 (o2 0) resistor r=1k
    \\B1 (o 0) bsource v=i(H1)*2+i(Vs)
    \\R3 (o 0) resistor r=1k
    \\H1 (p 0) ccvs r=500Ohm probe=Vs
    \\R4 (p 0) resistor r=1k
    \\.op
    \\
;

// ---- private ----

/// The corpus deck tests/conformance/tests/netlist/tran/pwl_long.sp in
/// both languages (`legacy` picks): a 151-point triangle on a voltage and
/// a current source, past the source models' 64 points.
fn pwlLong(a: std.mem.Allocator, legacy: bool) ![]const u8 {
    var v: std.ArrayList(u8) = .empty;
    var i: std.ArrayList(u8) = .empty;
    for (0..151) |k| {
        if (legacy) {
            try v.print(a, " {d}n {d}", .{ k, k % 2 });
            try i.print(a, " {d}n {d}m", .{ k, k % 2 });
        } else {
            try v.print(a, "{s}({d}ns, {d}V)", .{ if (k == 0) "" else ", ", k, k % 2 });
            try i.print(a, "{s}({d}ns, {d}mA)", .{ if (k == 0) "" else ", ", k, k % 2 });
        }
    }
    if (legacy) return std.fmt.allocPrint(a, "pwl long\nV1 a 0 PWL({s})\nR1 a 0 1k\nI1 0 b PWL({s})\nR2 b 0 1k\n.tran 100p 150n\n.end\n", .{ v.items[1..], i.items[1..] });
    return std.fmt.allocPrint(a, ".title \"pwl long\"\nV1 (a 0) vsource wave=pwl(points=[{s}])\nR1 (a 0) resistor r=1k\nI1 (0 b) isource wave=pwl(points=[{s}])\nR2 (b 0) resistor r=1k\n.tran stop=150ns step=100ps\n", .{ v.items, i.items });
}

/// A port on a 65-point pwl, one past the source models' 64, whose n- is
/// no ground, in both languages (`legacy` picks): its tail's source runs
/// from the first joint to c, so n- is the tail's end pin, not the
/// source's own second pin (legacy topoMark: n+, n-, `#res`, joint).
fn portPwl(a: std.mem.Allocator, legacy: bool) ![]const u8 {
    var v: std.ArrayList(u8) = .empty;
    for (0..65) |k| {
        if (legacy) {
            try v.print(a, " {d}n {d}", .{ k, k % 2 });
        } else {
            try v.print(a, "{s}({d}ns, {d}V)", .{ if (k == 0) "" else ", ", k, k % 2 });
        }
    }
    if (legacy) return std.fmt.allocPrint(a, "port pwl\nV1 a c PWL({s}) portnum 1 z0 50\nR1 a 0 50\nR2 c 0 1k\n.tran 100p 64n\n.end\n", .{v.items[1..]});
    return std.fmt.allocPrint(a, ".title \"port pwl\"\nV1 (a c) vsource wave=pwl(points=[{s}]) port=1 z0=50Ohm\nR1 (a 0) resistor r=50Ohm\nR2 (c 0) resistor r=1k\n.tran stop=64ns step=100ps\n", .{v.items});
}

/// Fails unless `new` is `old` or `old` is the legacy reader's flattened
/// form of it: the first byte where they differ starts a name piece
/// (the text's start or after `(`) that `old` spells `<letter>.` and
/// `new` does not, and the rest agrees.
fn expectName(old: []const u8, new: []const u8) !void {
    const at = std.mem.findDiff(u8, old, new) orelse return;
    const flat = at + 2 < old.len and old[at + 1] == '.' and std.ascii.isAlphabetic(old[at]) and (at == 0 or old[at - 1] == '(');
    if (!flat) return testing.expectEqualStrings(old, new);
    try testing.expectEqualStrings(old[at + 2 ..], new[at..]);
}

/// Fails at the first part of `old` that `new` does not have: a number
/// by its bits; a slice, an array, a struct, an optional and a union part
/// by part; a string as a name (`expectName`); anything else by
/// `expectEqual`.
fn expectSame(comptime T: type, old: T, new: T) !void {
    switch (@typeInfo(T)) {
        .pointer => |p| if (p.size != .slice) {
            try testing.expectEqual(old, new);
        } else if (p.child == u8) {
            try expectName(old, new);
        } else {
            try testing.expectEqual(old.len, new.len);
            for (old, new) |o, n| try expectSame(p.child, o, n);
        },
        .array => |r| for (old, new) |o, n| try expectSame(r.child, o, n),
        .@"struct" => |s| inline for (s.field_names, s.field_types) |name, F| try expectSame(F, @field(old, name), @field(new, name)),
        .optional => |o| {
            try testing.expectEqual(old == null, new == null);
            if (old) |x| try expectSame(o.child, x, new.?);
        },
        .@"union" => {
            try testing.expectEqual(std.meta.activeTag(old), std.meta.activeTag(new));
            switch (old) {
                inline else => |x, tag| try expectSame(@TypeOf(x), x, @field(new, @tagName(tag))),
            }
        },
        .float => try testing.expectEqualSlices(u8, std.mem.asBytes(&old), std.mem.asBytes(&new)),
        else => try testing.expectEqual(old, new),
    }
}

/// Prepares `legacy` through the shipped front end and `lang` through
/// `prepareLanguage`, and compares the two.
fn agree(legacy: []const u8, lang: []const u8) !void {
    return agreeSources(.{ .bytes = .{ .data = legacy, .origin = "legacy.sp" } }, .{ .bytes = .{ .data = lang, .origin = "lang.esp" } });
}

/// `agree` over two sources, a file's or bytes.
fn agreeSources(legacy: input.Source, lang: input.Source) !void {
    var lib = try device.Library.init(testing.allocator);
    defer lib.deinit();
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const nl = try input.prepare(testing.io, a, legacy, &.{});
    var old = try input.build(&lib, a, a, nl);
    defer old.deinit();
    var diags: []const core.Diag = &.{};
    var new = try input.prepareLanguage(testing.io, &lib, a, a, lang, &diags);
    defer new.deinit();
    try testing.expectEqual(0, diags.len);
    try same.expectSameCircuit(&old.circuit, &new.circuit);
    try expectSame(core.Deck, old.deck, new.deck);
    try testing.expectEqual(0, old.runs.len + new.runs.len + old.sss.len + new.sss.len);
    try testing.expect(old.tuner == null and new.tuner == null and old.tuning == null and new.tuning == null);
}

test "the docs twin divider prepares through the reader and the elaborator as through the legacy path" {
    try agree(divider_sp, divider_esp);
}

test "a hierarchy prepares as its legacy twin: subcircuit rows, two vcvs branches, names by path" {
    try agree(amp_sp, amp_esp);
}

test "every source the elaborator reads, an inductor and both voltage-controlled sources prepare as their legacy twin" {
    try agree(flat_sp, flat_esp);
}

test "the docs twin sources prepares as its legacy twin: four waves, a current source, a plain .tran" {
    try agree(sources_sp, sources_esp);
}

test "every wave and its .tran defaults, an AC drive with tones and a pwl's r and td prepare as their legacy twin" {
    try agree(waves_sp, waves_esp);
}

test "a pwl past 64 points prepares as its legacy twin: its tail's sources in series and in parallel" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try agree(try pwlLong(a, true), try pwlLong(a, false));
}

test "two current-controlled sources on one source, a mutual inductance, a laplace and a delay filter prepare as their legacy twin" {
    try agree(refs_sp, refs_esp);
}

test "a current-controlled source in each of two subcircuit instances senses its own instance's source, as its legacy twin" {
    try agree(sensed_sp, sensed_esp);
}

test "three ports, one balanced and one with a band, prepare as their legacy twin: each z0 in series, its node, the port list" {
    try agree(ports_sp, ports_esp);
}

test "a port first in the deck and a capacitor prepare as their legacy twin: the resistors' proto first, the cards in staging order" {
    try agree(port_first_sp, port_first_esp);
}

test "a port on a pwl past 64 points, its n- no ground, prepares as its legacy twin: n- numbered past the tail, before the node behind z0" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try agree(try portPwl(a, true), try portPwl(a, false));
}

test "the docs twin controlled prepares as its legacy twin: four controlled sources and a B source's tape" {
    try agree(controlled_sp, controlled_esp);
}

test "the four behavioural devices, a pwl, a table form and a subcircuit parameter prepare as their legacy twin" {
    try agree(variants_sp, variants_esp);
}

test "a tape past one bsource's controls prepares as its legacy twin: its piece a bsource no card names" {
    try agree(pieces_sp, pieces_esp);
}

test "a tape that reads branch currents prepares as its legacy twin: bound after every batch, its card and probe last" {
    try agree(late_sp, late_esp);
}

test "diode_op: the docs twin diode_iv at its operating point prepares as its legacy twin, card_models included" {
    // diode_iv cut to its operating point (the `.dc` sweep is E9's), its
    // source at 0.7 V.
    const diode_sp = "Diode I-V curve with a DC sweep\nV1 a 0 DC 0.7\nD1 a 0 dmod\n.model dmod D(IS=1e-14 N=1)\n.op\n.end\n";
    const diode_esp = ".title \"Diode I-V curve with a DC sweep\"\nV1 (a 0) vsource dc=0.7\nD1 (a 0) dmod\n.model dmod diode is=1e-14 n=1\n.op\n";
    try agree(diode_sp, diode_esp);
}

test "bjt_bias_op: the docs twin bjt_bias at its operating point prepares as its legacy twin, card_models included" {
    // bjt_bias with its `.dc` sweep (E9's) cut.
    const bjt_sp = "BJT bias point and output curves\nVCC vcc 0 5\nVB b 0 DC 0.7\nQ1 c b 0 qnpn\nRC vcc c 1k\n.model qnpn NPN(IS=1e-15 BF=150 VAF=80)\n.op\n.end\n";
    const bjt_esp = ".title \"BJT bias point and output curves\"\nVCC (vcc 0)   vsource  dc=5V\nVB  (b 0)     vsource  dc=0.7V\nQ1  (c b 0)   qnpn\nRC  (vcc c)   resistor r=1k\n.model qnpn gummel_poon type=npn is=1e-15 bf=150 vaf=80\n.op\n";
    try agree(bjt_sp, bjt_esp);
}

test "cmos_op: the docs twin cmos_inverter prepares as its legacy twin, both polarities' type bytes and card_models" {
    // cmos_inverter with its `.dc` (E9's), its `.meas` (E10's) and its
    // pulse cut; the `.tran` kept.
    const cmos_sp =
        \\CMOS inverter
        \\.param vdd=1.8 wn=1u wp={2*wn}
        \\VDD vdd 0 {vdd}
        \\VIN in 0 DC 0
        \\M1 out in 0 0 nch W={wn} L=180n
        \\M2 out in vdd vdd pch W={wp} L=180n
        \\CL out 0 10f
        \\.model nch NMOS(LEVEL=1 VTO=0.45 KP=200u LAMBDA=0.05 GAMMA=0.4 PHI=0.8)
        \\.model pch PMOS(LEVEL=1 VTO=-0.45 KP=80u LAMBDA=0.05 GAMMA=0.4 PHI=0.8)
        \\.tran 10p 20n
        \\.end
        \\
    ;
    const cmos_esp =
        \\.title "CMOS inverter"
        \\.param vdd = 1.8V  wn = 1u  wp = 2*wn
        \\VDD (vdd 0)         vsource   dc=vdd
        \\VIN (in 0)          vsource   dc=0
        \\M1  (out in 0 0)    nch       w=wn l=180n
        \\M2  (out in vdd vdd) pch      w=wp l=180n
        \\CL  (out 0)         capacitor c=10fF
        \\.model nch mos1 type=n vto=0.45 kp=200u lambda=0.05 gamma=0.4 phi=0.8
        \\.model pch mos1 type=p vto=-0.45 kp=80u lambda=0.05 gamma=0.4 phi=0.8
        \\.tran stop=20ns step=10ps
        \\
    ;
    try agree(cmos_sp, cmos_esp);
}

test "include_lib: the docs twin prepares as its legacy twin, the section's model and the included subcircuit" {
    try agreeSources(.{ .file = "docs/examples/include_lib.sp" }, .{ .file = "tests/lang/examples/include_lib.esp" });
}

test "local_model: a subcircuit's own model prepares as its legacy twin, one model per value set named as the .model" {
    // Two value sets over three instances, each fed 1 mA
    // (reader_models.zig `localRow`: one card per distinct set, named as
    // the `.model`).
    const local_sp =
        \\local model
        \\.subckt cell a is_p=1e-14
        \\.model dl D(IS={is_p})
        \\D1 a 0 dl
        \\.ends cell
        \\I1 0 p 1m
        \\I2 0 q 1m
        \\I3 0 r 1m
        \\X1 p cell
        \\X2 q cell is_p=1e-15
        \\X3 r cell is_p=1e-14
        \\.op
        \\.end
        \\
    ;
    const local_esp =
        \\.title "local model"
        \\.subckt cell (a) is_p=1e-14 {
        \\    .model dl diode is=is_p
        \\    D1 (a 0) dl
        \\}
        \\I1 (0 p) isource dc=1mA
        \\I2 (0 q) isource dc=1mA
        \\I3 (0 r) isource dc=1mA
        \\X1 (p) cell
        \\X2 (q) cell is_p=1e-15
        \\X3 (r) cell is_p=1e-14
        \\.op
        \\
    ;
    try agree(local_sp, local_esp);
}

test "bins: the last declared bin that holds l and w, with the legacy's slack, prepares as its legacy twin" {
    // models_test's two bins under `.op`: M1 in nch.1, M2 on both
    // bounds (nch.2, the last declared), M3 0.5n past nch.2's lmax.
    const bins_sp =
        \\bins
        \\.model nch.1 nmos level=1 lmin=0 lmax=1u wmin=0 wmax=10u kp=1e-4
        \\.model nch.2 nmos level=1 lmin=1u lmax=10u wmin=0 wmax=10u kp=2e-4
        \\V1 d 0 1
        \\V2 g 0 1
        \\M1 d g 0 0 nch w=1u l=0.5u
        \\M2 d g 0 0 nch w=1u l=1u
        \\M3 d g 0 0 nch w=1u l=10.0005u
        \\.op
        \\.end
        \\
    ;
    const bins_esp =
        \\.title "bins"
        \\.model nch.1 mos1 type=n lmin=0 lmax=1u wmin=0 wmax=10u kp=1e-4
        \\.model nch.2 mos1 type=n lmin=1u lmax=10u wmin=0 wmax=10u kp=2e-4
        \\V1 (d 0) vsource dc=1
        \\V2 (g 0) vsource dc=1
        \\M1 (d g 0 0) nch w=1u l=0.5u
        \\M2 (d g 0 0) nch w=1u l=1u
        \\M3 (d g 0 0) nch w=1u l=10.0005u
        \\.op
        \\
    ;
    try agree(bins_sp, bins_esp);
}

test "scale_wnflag: .option scale scales a MOSFET's geometry and its bin reads w per finger, as the legacy path" {
    // models_test's scale deck: l, w by 1e-6, ad, as by 1e-12; W = 6u
    // per finger picks nch.1. On BSIM4, whose instances take `nf`
    // (mos1's do not, so the legacy refuses it there).
    const scale_sp =
        \\scale
        \\.option scale=1e-6 wnflag=1
        \\.model nch.1 nmos level=14 lmin=0 lmax=1u wmin=0 wmax=10u u0=0.04
        \\.model nch.2 nmos level=14 lmin=1u lmax=10u wmin=0 wmax=10u u0=0.05
        \\V1 d 0 1
        \\V2 g 0 1
        \\M1 d g 0 0 nch l=0.5 w=12 nf=2 ad=4 as=4
        \\.op
        \\.end
        \\
    ;
    const scale_esp =
        \\.title "scale"
        \\.option scale=1e-6 wnflag=1
        \\.model nch.1 bsim4 type=n lmin=0 lmax=1u wmin=0 wmax=10u u0=0.04
        \\.model nch.2 bsim4 type=n lmin=1u lmax=10u wmin=0 wmax=10u u0=0.05
        \\V1 (d 0) vsource dc=1
        \\V2 (g 0) vsource dc=1
        \\M1 (d g 0 0) nch l=0.5 w=12 nf=2 ad=4 as=4
        \\.op
        \\
    ;
    try agree(scale_sp, scale_esp);
}

test "a value a device refuses is a row at its statement; a statement no stage reads yet is NotElaborated" {
    // Oracle: by hand. R1's r = 1e308*10 overflows to infinity, which no
    // stage before binding refuses (the elaborator refuses NaN alone) and
    // the binder refuses as not finite: one row `not_a_number` (5005) at
    // R1's statement, after the reader's and the elaborator's none. A
    // `.tran` with `uic` is read by no stage yet.
    var lib = try device.Library.init(testing.allocator);
    defer lib.deinit();
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "V1 (a 0) vsource dc=1V\nR1 (a 0) resistor r=1e308*10\n.op\n";
    var diags: []const core.Diag = &.{};
    try testing.expectError(error.ParseError, input.prepareLanguage(testing.io, &lib, a, a, .{ .bytes = .{ .data = src, .origin = "bad.esp" } }, &diags));
    try testing.expectEqual(1, diags.len);
    try testing.expectEqual(core.diag.Code.not_a_number, diags[0].code);
    try testing.expectEqual(std.mem.find(u8, src, "R1").?, diags[0].at);
    const tran = "R1 (a 0) resistor r=1k\n.tran stop=1ms step=1us uic\n";
    try testing.expectError(error.NotElaborated, input.prepareLanguage(testing.io, &lib, a, a, .{ .bytes = .{ .data = tran, .origin = "tran.esp" } }, &diags));
}
