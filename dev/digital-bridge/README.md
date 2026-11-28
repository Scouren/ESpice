# VerA digital bridge: evidence

The change is in VerA, not in ESpice: `lib/sim/rt/device.zig` (the `.v`
contract device) and `lib/sim/rt/State.zig`. It is two commits on top of
VerA 0bc0092b (v0.23.0, the commit ESpice pins), kept here as patches until
they land in VerA and `build.zig.zon` pins the result:

```sh
cd <VerA checkout at 0bc0092b>
git am <ESpice>/dev/digital-bridge/vera/*.patch
zig build check test-vdev test-sim test-unit      # the four new tests are in tests/host/vdev_host.zig
```

ESpice itself is unchanged. The files below re-run the comparison against an
ESpice install whose `share/espice/vera/lib` points at the patched VerA
(`/home/user/vera-dev` in the session that measured this; substitute your
checkout).

## How to re-run

```sh
cp -al /home/user/ESpice/zig-out zig-out-dev          # hard links: no extra disk
rm -rf zig-out-dev/share/espice/vera/lib
ln -s /home/user/vera-dev/lib zig-out-dev/share/espice/vera/lib
cd dev/digital-bridge
erun python3 bridge.py ../../zig-out-dev/bin/espice metrics          # D2-D5, after
erun python3 bridge.py /home/user/ESpice/zig-out/bin/espice metrics  # D2-D5, before (pinned VerA)
erun python3 bridge.py ../../zig-out-dev/bin/espice expect ../../tests/conformance/tests/netlist/hdl/verilog_*.sp  # D1
erun python3 bridge.py ../../zig-out-dev/bin/espice twin             # the .v deck against its analog twin
```

`bridge.py` runs each deck from its own directory with a fresh
`ESPICE_CACHE` (the model cache key does not hash VerA's sources) and
`ZP_TRAN_STATS=1`, reads `-r out.csv --format=csv`, and exits 1 when a check
fails. `expect` compares each `.expected.json` plot: `samples` by linear
interpolation at the axis values, `exact` row by row, each within the
column's `atol + rtol*|want|`.

## Decks

| deck | what | oracle |
|---|---|---|
| `d2_plain.sp` / `d2_clock.sp` | a toggle flip-flop on a PULSE into an RC; `d2_clock.v` adds a 1 ns internal clock and a counter no pin reads | metamorphic: v(q) within 1e-9 V at common times, equal accepted steps |
| `d3_div8.sp` | divide-by-8 on a 50 MHz sine (no source breakpoints), MSB the only output | analytic: rising crossings at 5 + 20k ns, q toggles at k = 3, 7, 11, 15; each ramp starts within ttol = 20 ps after its crossing; landings = output edges |
| `d4_tff100.sp` (+ `verilog_tff_hysteresis.sp`) | ESpice's flip-flop on 100 rising edges | rej[state] per waking crossing <= 1 (the hysteresis deck has 3 rising crossings of 3 V: 6 ns, the in-band re-rise near 18 ns, 28 ns) |
| `d5_bus.sp` | 8 bits flipping 1 ps apart every 10 ns, ttol = 20 ps | one event landing per update (plus the ramps' common end) |
| `v4_ff2000.sp` | a 2000-bit register (2000 flip-flops) on an analog clock | V4's cost split (`profile` in device.zig) |
| `v4_dff_procs.sp` | 2000 one-flip-flop processes | reproducer: stack overflow in `initState`, before and after |

## Results (D2-D5)

Measured 2026-11-27 with the lead's Debug `espice` (`ZP_TRAN_STATS=1`).

Before (VerA 0bc0092b):

| deck | accepted | attempts | nr_iters | rej[state] | rej[lte] | bp_landings | check |
|---|---|---|---|---|---|---|---|
| D2 plain | 427 | 487 | 974 | 40 | 20 | 50 |  |
| D2 clock | 999 | 1036 | 2072 | 33 | 4 | 210 | common=31 max abs dv=0.0211 V FAIL |
| D3 div8 | 3543 | 3562 | 7124 | 19 | 0 | 4 | edges=4, ramp start - exact = 3.00, 3.00, 15.50, 3.00 ps PASS |
| D4 tff_hysteresis | 527 | 547 | 1094 | 20 | 0 | 8 | rej_state/waking = 6.67 FAIL |
| D4 tff100 | 13047 | 13747 | 27494 | 700 | 0 | 500 | rej_state/waking = 7.00 FAIL |
| D5 bus | 1744 | 1744 | 3488 | 0 | 0 | 144 | landings/update = 16.00 FAIL |

After (branch `digital-bridge`):

| deck | accepted | attempts | nr_iters | rej[state] | rej[lte] | bp_landings | check |
|---|---|---|---|---|---|---|---|
| D2 plain | 357 | 387 | 774 | 10 | 20 | 50 |  |
| D2 clock | 357 | 387 | 774 | 10 | 20 | 50 | common=358 max abs dv=0 V PASS |
| D3 div8 | 3516 | 3520 | 7040 | 4 | 0 | 4 | edges=4, ramp start - exact = 10.00 ps each PASS |
| D4 tff_hysteresis | 481 | 484 | 968 | 3 | 0 | 8 | rej_state/waking = 1.00 PASS |
| D4 tff100 | 11547 | 11647 | 23294 | 100 | 0 | 500 | rej_state/waking = 1.00 PASS |
| D5 bus | 1060 | 1060 | 2120 | 0 | 0 | 18 | landings/update = 2.00 PASS |

D3's landings are the 4 ramp ends of the 4 output edges, before and after:
the 17 input ticks land nowhere. Its ramps now start exactly ttol/2 = 10 ps
after the secant crossing (the one retry `request_reject_at` asks for).

## Against an analog twin (`bridge.py ESPICE twin`)

The question the bridge exists to answer: does a Verilog module cost more
than the behavioural source a designer would write in its place? `d2_twin.sp`
is `d2_plain.sp` with the flip-flop replaced by what its D2A bridge is: a
40 ns PULSE (1 ns edges, starting ttol/2 = 10 ps after each rising clock
crossing) behind 1 ohm. Measured 2026-11-28, Debug `espice`,
`ZP_TRAN_STATS=1`; `max abs dv` is v(q) of the `.v` run, interpolated, against
the twin's samples (5 V swing).

| deck | VerA | reltol | accepted | attempts | nr_iters | rej[state] | rej[lte] | bp_landings | max abs dv |
|---|---|---|---|---|---|---|---|---|---|
| D2 plain (.v) | 0bc0092b | default | 427 | 487 | 974 | 40 | 20 | 50 | 0.0564 V |
| D2 plain (.v) | patched | default | 357 | 387 | 774 | 10 | 20 | 50 | 0.0668 V |
| D2 twin (PULSE) | | default | 407 | 422 | 844 | 0 | 15 | 60 | |
| D2 plain (.v) | 0bc0092b | 1e-5 | 747 | 827 | 1654 | 40 | 40 | 50 | 0.00794 V |
| D2 plain (.v) | patched | 1e-5 | 697 | 762 | 1524 | 10 | 55 | 50 | 0.00954 V |
| D2 twin (PULSE) | | 1e-5 | 747 | 782 | 1564 | 0 | 35 | 60 | |

With the pinned VerA the module costs 15 % more Newton iterations than its
twin at the default tolerances (974 against 844); with the patches it costs
8 % fewer (774), because it lands on 50 breakpoints where the twin's second
source adds 10 more. The waveforms differ by 67 mV at the default tolerances
(the two runs' own bound is 2 trtol reltol vdd = 70 mV) and by 9.5 mV at
reltol = 1e-5: the difference shrinks with the tolerance, so it is the
solver's and the interpolation's, not the twin's. One deck, counts only: the
digital engine's own time per step is not in them (see V4 below).

## D1

`bridge.py expect` on `hdl/verilog_{adder_op,d2a_rc,inverter,tff_hysteresis}.sp`:
all four PASS with the pinned VerA and with the branch.

## V4: the snapshot cost (`v4_ff2000.sp`)

Measured with `const profile = true;` in `lib/sim/rt/device.zig` (flip it,
use a fresh `ESPICE_CACHE`): each transient step that runs the engine prints
`vera-device-profile:` with the nanoseconds in `quietState` (rebuild),
`restore`, the run, `keep`'s save and `look`, and the bytes restored, saved
and allocated by the step's arena. Means over the 29 active steps of the
same run (1121 accepted steps, identical before and after); Debug build,
monotonic clock, so the times are indicative and the bytes are exact.

| | rebuild ns | restore ns | run ns | save ns | look ns | restored B | saved B | arena B | (rebuild+restore+save)/run |
|---|---|---|---|---|---|---|---|---|---|
| look added, before the fix | 35504 | 3532 | 10542 | 2414 | 268 | 826 | 826 | 105912 | 3.93 |
| after the fix | 7690 | 3031 | 9834 | 2100 | 240 | 826 | 826 | 9358 | 1.30 |

The boundary is 826 bytes; copying it is not the cost. `quietState` built a
64 KiB stdout buffer a quiet engine never writes, so every step's arena
outgrew the general allocator's size classes and mapped fresh pages. The fix
(`State.initTo`): a quiet state prints into its memory sink from the start
and allocates no stdout buffer. A probe that backed the arena with a 256 KiB
stack buffer instead gave rebuild 12772 ns, confirming page mapping as the
cost; it was not kept (stack use).

`v4_dff_procs.sp` (2000 processes of one flip-flop each) overflows the stack
in `initState` with the pinned VerA and with this branch: `State` holds two
`snapshot.bound` buffers (256 bytes per process) and `initState` returns it
by value. Not changed here: `State` must stay a plain value.

## D6: VerA's own tests

In `/home/user/vera-dev` (`ezig` = the pinned Zig), with the conformance
submodule checked out at its pinned a763eee:

- Red on the old device (0bc0092's `lib/sim/rt/{device,State,transcript}.zig`,
  new tests and fixtures): `ezig build test-vdev` fails exactly the four new
  tests, every existing one passes:
  `expected 0.000001024, found 0.000000001` (v_edge_clock lands on the first
  internal tick), `expected 30, found 47` (solves: v_edge_clock vs v_edge),
  `TestUnexpectedResult` (no `request_reject_at`), `expected
  0.000000010007, found 0.00000001` (v_skew lands on its first bit).
- Green on `digital-bridge`: `ezig build check test-vdev test-sim test-unit`
  exits 0 (`test-sim` holds `lib/sim/rt`, the snapshot round trips and
  `lib/sim/mixed`; `test-unit` the portability guard and allocation-failure
  sweeps).

## Not done / limits

- An in-band re-rise (the hysteresis deck's 2.2 V -> 5 V near 18 ns) still
  counts as a rising crossing of vth + vhys/2 though the A2D bit is already 1;
  it costs one retry. Tracking the A2D bit would remove it.
- A host that ends a step inside a merge window (between the first and the
  last visible change) runs the engine there; that is correct for a host that
  steps anywhere, and costs ESpice nothing since it lands on `land`.
- `v4_dff_procs.sp`: see V4.

## Changelog lines for the pin bump

ESpice's behaviour changes only when `build.zig.zon` pins a VerA that carries
the two patches. These are the lines for that commit (every number from the
tables above):

- `.v` devices synchronize only on visible output changes: a design with an internal 1 ns clock that no pin reads took 999 accepted steps against 357 without the clock, and its waveform differed by 21 mV; both now take 357 steps and agree exactly (`d2_clock` / `d2_plain`).
- A late A2D crossing that wakes a process asks for one retry at the crossing + ttol/2: rejections per waking crossing fell from 7.00 to 1.00 on a 100-edge flip-flop deck (700 to 100), and accepted steps from 13047 to 11547.
- Visible output changes less than `ttol` apart land once: an 8-bit bus skewed 1 ps per bit went from 144 to 18 breakpoint landings over 9 updates, and from 1744 to 1060 accepted steps.
- A quiet digital engine no longer allocates a 64 KiB stdout buffer on every step that runs it: the per-step arena of a 2000-flip-flop device fell from 105912 to 9358 bytes.
