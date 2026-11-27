# E4 expand: what its spec must settle (no spec exists yet)

The spec author was writing `E4-expand.md` when its session ended. `E4-draft/` holds what it had
staged: `template.diff`, `step1/src/frontend/elab/template.zig`, `step2/src/frontend/elab/expand.zig`.
None of it was compiled and no spec text explains it: read it as notes, not as staged files.

## Scope (plan, part 4, verbatim)

**E4 expand** (280). `expand.zig`: instance the top template; for every `TInst`, each value tape is
evaluated for ALL its instances in one `core.expr_lanes.evalRows(W, ...)` call (expr_lanes.zig:159;
`Columns.slots` = the parent frames' parameter columns), then appended as `param`/`value` rows; a
constant value skips the tape. Writes `Design.node_names node_owner batches`, sorted owner order for
text and list writes (design.zig:127-129). Rows: instance (`resistor capacitor inductor vcvs vccs
tline modelled`). Oracle: bound semantic hash of docs twins `divider`, `rc_lowpass`, `diode_iv`,
`bjt_bias`, `cmos_inverter`, `opamp_subckt`; the lanes path against `W == 1` bitwise on the same
deck. Replaces: net_builder, net_passive (minus K/F/H), reader_devices, reader_nets, netlist_view.
Depends: E3, P4.

## Settle at the top of the spec

A. **Light tools only.** E4 writes `core.design` rows and reads the device table as E3 does: a
   comptime-typed argument, with the fake table in the tests. Its tests must not need P4
   (`device.build`) or the real catalog. Say what stays for integration: the real catalog
   `device.catalog.builtins`, P4, the bound-hash oracle (it needs `prepdump`).
B. **SIMD first.** The lane axis is the instances of one template. State W, the block loop, the
   tail, the scalar oracle (the `W == 1` instantiation), the bitwise differential test including
   block boundaries (counts 0, 1, W-1, W, W+1, 2W+3), and what is measured: `q asm` for the vector
   registers, `q bench` at `x86_64`, `x86_64_v2`, `x86_64_v3`. Not faster at a level means that
   level keeps the scalar path; say how that is chosen at compile time.
C. **Hierarchy without recursion on input depth.** The frame layout (parameter columns per level),
   the order rows are emitted in (so `Design` is deterministic and the same for 1 and N threads),
   the capacities and the diagnostic at each.
D. **Node naming.** The exact flattened names against the old reader's recorded names
   (`tools/flat_name.zig`), by hand for `opamp_subckt`.
E. **The `m` product.** E3 stores a subcircuit instance's `m` as one `Key` row with the reserved key
   `template.multiplier` (no row means 1; a number or a tape; a header that declares its own `m`
   wins and is then an ordinary parameter). E4 multiplies it down the hierarchy into every child's
   `mfactor`. The tree's record of ngspice's behaviour: `src/frontend/tests/cards.zig:381-421`
   (from inpcom.c:4227-4344), corpus decks `tran/behavioural_capacitor.sp:11-12` and
   `dc/behavioural_resistor_gf180.sp:2-3`. The old reader made the same product
   (`src/frontend/Netlist/reader_card.zig:177-193`). Which devices take it is the owner's question
   (README, section 7): until answered, keep the old reader's set (`reader_card.zig:182`).
F. Everything else as in E1 to E3: data shapes with the six questions, public signatures with doc
   comments, assertions, loop bounds, every diagnostic, what E4 must NOT do, numbered steps with
   one commit each and their exact proof lines and totals, the line delta against the 280
   ceiling, plan corrections, decisions taken, facts only a run can settle.

## Follow-up section "E4b conditional bodies" (lands before the swap)

E3 refuses an `.if` chain inside a `.subckt` body (`misplaced`). The old reader chose the arm per
instance (`src/frontend/Netlist/reader_expand.zig:116-127`). The design to specify: E3 keeps every
arm's instance and parameter rows with a guard handle (the condition tape plus the chain position;
a sentinel for "no guard"), and E4 evaluates the guards per instance (a lane axis: one condition
tape over all instances of a template) and skips the rows whose guard is false. Give the data
shape, the E3 lines that change, the tests and the line estimate. No corpus deck needs it (0 of
1,097), so it does not block E5 onward.
