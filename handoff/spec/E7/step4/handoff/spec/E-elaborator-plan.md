# E: the elaborator plan (reader rows -> Design / Plan / Report over the catalog)

Author `elab`, 2026-11-26. A plan, no code. Trees read: reader `ESPice-fe-driver` (dev/fe-driver, 4b3ec719), contract and catalog
and old frontend `ESPice-md-int` (dev/int-1, f1564484), goldens `ESPice-verify/zig-out/session-keep/golden-dumps/` (the
`ESPice-fe-goldens` worktree that made them is gone; this copy is the only one found, risk 6). Line counts are `$S/bin/loc`
production lines; "est." marks an estimate. The lead's directory figures (lang 4,316, Netlist 4,902, Parse 1,780, Circuit 3,409,
Jobs 4,245, fit 1,531) are production + test: `loc` gives 4,310+6, 4,706+196, 1,308+472, 3,385+24, 3,923+322, 1,024+507.

Decisions relied on (quoted from the "AGENT WAS TOLD" blocks):
- D1 (owner, lead session 21:23): "dont let them mix." and "we strictly only use espice format, we dont need .espice 1 to specify version either".
- D2 (lead to design-canonical-rows 21:45): "option C. ESPice reads STRICTLY ONLY its own format; the legacy ngspice dialect leaves the binary".
- D3 (lead, 21:45): fixed: "the four output tables `Design`, `Plan`, `Report`, `Diag`"; "`core.expr`"; "ONE binder over its vtable";
  "provenance ... no rebuild-and-diff probing"; "subcircuits are compiled once into template rows"; "directive rows are read once as typed structs"; "`core.Variants` rows are built through one builder".
- D4 (lead, 22:19): "(1) taken: `.vec`, the `pat` wave, the `poly` form and circuit-reading values on resistor/capacitor/inductor leave the
  language ... refused: dropping `.variation`, `tol`, `.alter`, `.data`, in-deck optimisation, or sweeps that flip an `.if` or cross a bin edge:
  all of those stay, with the elaborator at about 2,700 lines. (2) Parameter scope is own, then global; a later top-level `.param` of the same
  name wins; names inside subcircuits are the instance path joined by dots ... (3) ... `temper` in parameter and device or model values; an
  operating-point probe spelled `op(instance, variable)`; list and string model values; `sparam` and `wline` model families; `.error "text"` ...
  (6) The behavioural tape keeps its lowering, with its opcode table generated from `core.expr`'s enum."
- D5 (lead to spec-goldens 22:21): "Dump equality between a legacy deck and its translation is REQUIRED for every deck except those that use
  `.vec`, a `PAT` source, a `POLY` form, or an R, C or L whose value reads the circuit".
- D6 (lead to A3, 23:49): the elaborator evaluates "ONE template tape for MANY instances"; "the catalog's ListWrite follow-up must precede the elaborator step that writes lists" (landed: `src/device/catalog/test_lists.zig`, `descriptor.Prepare.lists` at descriptor.zig:75).

## 1. INPUT -> OUTPUT

Row kinds are `rows.Kind` (esp/rows.zig:36-54): the 79 `schema.Directive`s (schema.zig:266-346) and `instance`, whose `prim` is one of 13
`devices.Primitive`s (schema_devices.zig:47). Columns: `core.design.Design` (design.zig:130-150), `core.plan.Plan` (plan.zig:296-308),
`core.report.Report` (report.zig:323-348).

| Row kind (typed struct) | Fills | Section |
|---|---|---|
| instance `resistor capacitor inductor vcvs vccs tline` | `Batch.names owners model pins first`, `param`/`value`; `ic=` -> `Plan.start.uic_ic` | E4 |
| instance `vsource isource` (`dc wave ac acphase port z0 distof1/2 hblin_h/s`) | `param`/`value`; `pwl` points -> `list_writes`/`list_values`; `ac` -> `Plan.sources.ac_drive`; `distof*`, `port`, `hblin_*` -> `Plan.sources.bindings` | E6, E5 |
| instance `bsource` (`v=`/`i=` Behav or `Form`) | `Design.tapes`, `ops`, `consts`; a `laplace/pole/table/delay` form -> `list_writes` | E6 |
| instance `mutual` (`inductors=[L1, L2]`), `cccs`/`ccvs` (`probe=`) | **NO DESTINATION** for the instance references: `Design` stores no id as a number (design.zig:6-7, A2 rule 3) | risk 3 |
| instance `modelled` (`off`, `params` Open of String or Expr) | `Batch.*`, `param`/`value`; a String -> `text_writes` (the key via `Descriptor.resolve`, descriptor.zig:166) | E4, E7 |
| `.title` | `Report.title` | E10 |
| `.param` (Open of `optimize(...)` or Expr) | the global frame; swept names -> `Plan.live.names nominal`; `optimize(...)` **NO DESTINATION** (A2 "Not in this spec": the optimizer rows are later) | E2, E11, E14 |
| `.func` | inlined into each tape (no column) | E2 |
| `.model` (Open of `tol(...)`, list, String, Expr) | `Design.models`, model-owned `param`/`value`, `text_writes`, `list_writes`; `tol(...)` -> `Plan.live.site_ops site_keys` | E7, E12 |
| `.subckt`, `.global`, `.connect` | templates (internal); `Design.node_names node_owner`, `Batch.owners` | E3, E4 |
| `.if` `.elseif` `.else` | kept blocks; a condition that reads a swept name -> a nested run: **NO COLUMN** (Plan has no runs) | E1, E13 |
| `.include` `.lib` `.section` | the reader links files (root.zig:102-134); the elaborator picks the section | E1 |
| `.hdl` `.verilog` | the device library (runtime descriptors, `vpi`): no Design column | E7 |
| `.load` / `.save` | `Plan.start.nodeset` from the file / `Report.save_op` | E13 |
| `.alter` | one more run with the block applied: **NO COLUMN** (old code: nested `Prepared.runs`, tools/prepdump.zig A.2) | E13 |
| `.option` (34 keys, schema_structure.zig:162-197) | `Plan.defaults.tol temp_c method`, `Design.tnom_c`, `Report.em_recovery emir_file soa`; shunts -> extra instances; `itl* xmu maxord delmax tran_ceiling runlvl accurate fast` -> each `Query`; `seed sampling_method scale wnflag maxwarns search vpi`: **NO PLAN COLUMN** | E1, E8 |
| `.ic` `.nodeset` | `Plan.start.ic nodeset` (`deck.Ic.node` is a row: after binding) | E9, E5 |
| `.probe` (`v i op vdb vm vp vr vi lstb`) | `Plan.record.probes probe_labels opvars`; `Report.probe_labels` | E10, E5 |
| `.error` | a `Diag` when its block is kept | E13 |
| 38 analyses `.op` ... `.phasenoise` | `Plan.queries` (36 `core.query.Kind`s, query.zig:100: `.lin`/`.net` -> `sp`, `.ptdnoise` -> `pnoise`, as Jobs/analysis_rf.zig:43,224-225) | E9 |
| `.step` `.data` `.variation` `.mc` and the `sweep=` key | `Plan.live`, `Plan.variants` (through `core.variants`), `Report.variants` | E11, E12 |
| `.wcd` | **NO DESTINATION** (A2 "Not in this spec": `Wcd`, `WcdSpec` are frontend types) | E14 |
| `.meas` `.slew` `.setup` `.hold` `.edge` `.irdrop` `.levels` `.dout` `.biaschk` | `Report.measures` (`core.Measure`, `Check`) | E10 |
| `.stim` `.stimdata` | `Report.stims` | E10 |
| `.mosra` `.appendmodel` | `Plan.mosra` | E14 |
| `.sample` | `noise.sample` of every noise query (Jobs/analyses.zig:323-327) | E9 |

Columns no row kind fills (derived after expansion or binding): `Plan.admission.topology noise_gaps` (E8, E5), `Plan.sources.source_node
source_branch output_node` (E5), `Plan.record.opvar_probes opvar_labels` (E5), `Report.card_names card_models` (E5), `Report.variants`
and `temp_c` (views). Fields the goldens dump from `core.Deck` that have **no Plan or Report column**: `n_devices`, `op_guess`, `warm_op`,
`cards`, `emir_ports`, `temper` (core/deck.zig:351-428; plan and report field order in G-goldens.md A.2), and `Prepared`'s `tuning sss tuner wcd`.

## 2. WHAT THE OLD CODE DOES THAT THE NEW PATH MUST STILL DO

115 files under `ESPice-md-int/src/frontend` (its older `esp/` copy, 2,372 lines, and `tests/` excluded). Section names are part 4's.

| File | Job | Lines | Verdict |
|---|---|---|---|
| Ast.zig | legacy card store (rows of a `Parse` deck) | 116 | DELETED: legacy text only |
| Circuit.zig | `bind` spine + `Builder` (MNA rows, BBD, freeze) | 322 | MOVES: device: `device.build(Design)` (D-catalog 2.1); `builder` is imported by analysis tests (src/analysis/frame_tests.zig:14) |
| Jobs.zig | `prepare`/`loadModels`/`build` spine, `Prepared` | 275 | REPLACED: E1 root + E5 publish; keep `Prepared` as the output shape |
| lang.zig | `detect`, `lower` entry | 34 | DELETED: no header, no lowering |
| Netlist.zig | `Netlist` module root | 104 | DELETED: `Design` replaces the netlist |
| Parse.zig | legacy card parser | 273 | DELETED: legacy text only |
| source.zig | include pasting into one text, `.alter` split | 177 | REPLACED: esp/root.zig `parse` (includes); E13 (`.alter`) |
| tokenizer.zig | legacy lexer | 322 | DELETED: legacy text only |
| Circuit/bsrc_tape.zig | B-source tape compiler | 390 | MOVES: device: binds `Design.tapes`; decision (6) keeps the lowering |
| Circuit/net_branches.zig | branch rows by flattened card name | 91 | REPLACED: E5 publish (names to rows) + catalog `pins_hidden` |
| Circuit/net_builder.zig | Netlist-to-Builder card pass | 287 | REPLACED: E4 expand + `device.build` |
| Circuit/net_cards.zig | positional and `kv` value readers | 274 | DELETED: rows are typed |
| Circuit/net_card.zig | dispatch over the card letter | 167 | DELETED: no letters |
| Circuit/net_devices.zig | letter/LEVEL selection, polarity | 382 | REPLACED: catalog `Select` rows (polarity) + E7 |
| Circuit/net_dyn.zig | `.hdl` devices | 96 | REPLACED: E7 + runtime descriptors; OPEN: a loaded module's parameter table (D-catalog 2.2 item 3) |
| Circuit/net_filters.zig | LAPLACE/POLE/DELAY | 125 | REPLACED: E6 (forms as `ListWrite`); physics to device `prepare` |
| Circuit/net_lines.zig | T,O,Y,U,P,W,S lines | 403 | MOVES: device `prepare` steps (line physics is the device's) |
| Circuit/net_passive.zig | R,C,L,K,E,F,G,H, switches | 198 | REPLACED: E4 (primitive rows); K and F/H references: risk 3 |
| Circuit/net_publish.zig | deck tables the queries read | 92 | REPLACED: E5 publish |
| Circuit/net_sources.zig | V and I cards | 128 | REPLACED: E6 |
| Circuit/net_tape.zig | B sources as tapes | 115 | REPLACED: E6 (`Design.tapes`) |
| Circuit/net_topology.zig | DC topology check | 134 | REPLACED: E8 |
| Circuit/net_waves.zig | PULSE..AM waveforms | 244 | REPLACED: E6 |
| Circuit/spice.zig | letter and LEVEL tables | 259 | DELETED: catalog family names |
| Jobs/analyses.zig | analysis cards to queries | 240 | REPLACED: E9 |
| Jobs/analysis_args.zig | argument readers over `[]Value` | 149 | DELETED: typed rows |
| Jobs/analysis_card.zig | card-kind dispatch | 52 | DELETED: typed rows |
| Jobs/analysis_options.zig | `.options`/`.temp` fold | 196 | REPLACED: E1 (`.temp` is retired: statements.zig:64) |
| Jobs/analysis_rf.zig | periodic/RF cards to queries | 314 | REPLACED: E9 |
| Jobs/analysis_small.zig | small-signal cards to queries | 276 | REPLACED: E9 |
| Jobs/analysis_time.zig | time/DC cards to queries | 289 | REPLACED: E9 |
| Jobs/mosra.zig | MOSRA plan, aged runs | 221 | REPLACED: E14 (+ E5 for the stressed columns) |
| Jobs/opvar_ngspice.zig | ngspice op-variable spellings | 99 | DELETED: `op(inst, var)` uses `Descriptor.op_vars` (decision 3) |
| Jobs/prepared_deck.zig | deck tables copied to session | 132 | REPLACED: E5 |
| Jobs/prepared_opvars.zig | `@m1[gm]` resolution | 236 | REPLACED: E5 (`op()` probes) |
| Jobs/prepared_soa.zig | SOA limits | 80 | REPLACED: E5 (+ E1 `soalimits`) |
| Jobs/prepared_temper.zig | `temper` table by rebuild probing | 150 | REPLACED: E11 (`Live.reads`); analysis reads `Plan.live`, not `Deck.temper` |
| Jobs/variant_circuit.zig | can writes alone reach a variant | 79 | REPLACED: E13 (static rebuild rule) |
| Jobs/variant_draws.zig | Monte Carlo sampler | 151 | OPEN: draws in the elaborator (rows) or in the analysis (`site_keys`)? only frontend files use it today |
| Jobs/variant_mismatch.zig | mismatch groups | 148 | REPLACED: E12 |
| Jobs/variant_params.zig | frozen circuit params by ordinal | 120 | MOVES: device: the write-row-to-ordinal table (A2 2.4) |
| Jobs/variant_planner.zig | variant rows by probing | 382 | REPLACED: provenance + E11 (decision 4: no probing) |
| Jobs/variants.zig | variants spine | 140 | REPLACED: E11 (`core.variants` builder) |
| Jobs/variant_tuning.zig | `Tuner`/`Tuning` after build | 383 | MOVES: src/espice (caller: src/espice/optimizer.zig:179) |
| Jobs/variant_wcd.zig | `.wcd` fixed-z trials | 86 | OPEN: E14 or src/espice; its row types are frontend (A2 "not in this spec") |
| Netlist/card_rows.zig | parsed-deck row types | 225 | MOVES: core: `Monte`, `Fail`, `Wcd`, `WcdSpec`, `Optimize` (A2 "not in this spec") |
| Netlist/card_table.zig | element-form tables, line predicates | 126 | DELETED: legacy text only |
| Netlist/hypergraph.zig | nets-by-devices graph | 119 | REPLACED: E8 (only Netlist files import it) |
| Netlist/netlist_view.zig | flattened netlist read side | 195 | REPLACED: `Design` |
| Netlist/reader_behavioural.zig | E/F/G/H VALUE/POLY text | 285 | DELETED: forms are typed (E6); POLY left |
| Netlist/reader_branch.zig | `.if` chains | 52 | REPLACED: E1 + E13 |
| Netlist/reader_card.zig | a card's parts | 165 | DELETED: legacy text only |
| Netlist/reader_devices.zig | element line to hyperedge | 154 | REPLACED: E4 |
| Netlist/reader_diag.zig | diagnostics as rows | 75 | REPLACED: `core.Diag` (Deck.diags) |
| Netlist/reader_directives.zig | analyses, options, ic, save, probe | 300 | REPLACED: E1, E9, E10 |
| Netlist/reader_expand.zig | subcircuit expansion | 123 | REPLACED: E3 + E4 |
| Netlist/reader_finish.zig | shunts after the walk | 118 | REPLACED: E8 |
| Netlist/reader_frame.zig | frame an expanded card reads | 115 | REPLACED: E3 |
| Netlist/reader_instance.zig | the lowering's `?@` card | 171 | DELETED: lowering only |
| Netlist/reader_live.zig | live values | 123 | REPLACED: E11 |
| Netlist/reader_measures.zig | `.meas`/`.check`/`.stim` | 301 | REPLACED: E10 |
| Netlist/reader_models.zig | models, bins, local models | 279 | REPLACED: E7 |
| Netlist/reader_nets.zig | interned and flattened names | 57 | REPLACED: E4 |
| Netlist/reader_params.zig | global `.param` folding | 68 | REPLACED: E2 |
| Netlist/reader_rcl.zig | behavioural R, C, L | 173 | DELETED: left the language (decision 1) |
| Netlist/reader_run.zig | reader spine | 203 | REPLACED: E1 root |
| Netlist/reader_subst.zig | text substitution | 202 | DELETED: tapes, no text |
| Netlist/reader_sweeps.zig | SWEEP, `.data`, `.variation` | 348 | REPLACED: E11 + E12 |
| Netlist/reader_values.zig | field as number/name/postfix | 151 | REPLACED: E2 |
| Netlist/reader_walk.zig | walk 1 declarations | 241 | REPLACED: E1 |
| Netlist/reader.zig | reader state | 153 | REPLACED: E1 root |
| Netlist/sweep_points.zig | lin/dec/oct/poi grids | 76 | OPEN: overlaps `core/freq_sweep.zig` (`SweepKind`); check before E11 |
| Netlist/temper_slots.zig | values reading `temper` | 108 | REPLACED: E11 |
| Parse/expr_compile.zig | ngspice expression text | 212 | DELETED: legacy text only |
| Parse/expr_ops.zig | legacy tape rows | 83 | DELETED: `core.expr` is the tape |
| Parse/expr.zig | legacy postfix | 200 | DELETED: `core.expr` |
| Parse/measure_check.zig | `.check`/`.dout`/`.biaschk` grammar | 178 | DELETED: typed rows (E10) |
| Parse/measure_words.zig | `.meas` word list | 66 | DELETED: typed rows |
| Parse/measure.zig | `.meas` grammar | 242 | DELETED: typed rows |
| Parse/pattern.zig | PAT sources | 203 | DELETED: `pat` left the language (decision 1) |
| Parse/spice_number.zig | SPICE numbers | 124 | DELETED: esp/number.zig; fit/ data files need a float reader |
| lang/analyses_dc.zig | lowering | 77 | DELETED: lowering |
| lang/analyses_periodic.zig | lowering | 227 | DELETED: lowering |
| lang/analyses_small.zig | lowering | 154 | DELETED: lowering |
| lang/analyses_time.zig | lowering | 102 | DELETED: lowering |
| lang/analyses.zig | lowering | 99 | DELETED: lowering |
| lang/analysis_args.zig | lowering | 70 | DELETED: lowering |
| lang/ast.zig | syntax tree | 97 | REPLACED: esp/rows.zig |
| lang/behavioural.zig | lowering | 179 | DELETED: lowering |
| lang/checks.zig | lowering | 255 | DELETED: lowering |
| lang/check.zig | item checks | 128 | REPLACED: esp/fill.zig |
| lang/diag.zig | diag catalogue | 127 | REPLACED: `core.diag` |
| lang/expr.zig | expressions as legacy text | 263 | DELETED: lowering |
| lang/instance.zig | lowering | 264 | DELETED: lowering |
| lang/lexer.zig | lexer | 160 | REPLACED: esp/lexer.zig |
| lang/lower.zig | lowering spine | 127 | DELETED: lowering |
| lang/meas.zig | lowering | 422 | DELETED: lowering |
| lang/model.zig | lowering | 116 | DELETED: lowering |
| lang/number.zig | numbers | 96 | REPLACED: esp/number.zig |
| lang/parse.zig | parser | 335 | REPLACED: esp/statements.zig |
| lang/schema.zig | directive table | 158 | REPLACED: esp/schema*.zig |
| lang/stats.zig | lowering | 151 | DELETED: lowering |
| lang/structure.zig | lowering | 285 | DELETED: lowering |
| lang/sweeps.zig | lowering | 305 | DELETED: lowering |
| lang/wave.zig | lowering | 113 | DELETED: lowering |
| fit/sparam_fit.zig | vector fitting | 279 | MOVES: device `prepare` of `sparam` (owner: "these are known models") |
| fit/sparam_lsq.zig | least squares | 46 | MOVES: core numerics (D-catalog 2.1: math kernels to core) |
| fit/sparam_passivity.zig | passivity enforcement | 230 | MOVES: device `prepare` of `sparam` |
| fit/sparam_touchstone.zig | Touchstone reader | 186 | MOVES: device `prepare` (a data file, trust boundary) |
| fit/sparam.zig | S-element data | 19 | MOVES: device `prepare` |
| fit/wfit.zig | W-element RLGC | 264 | MOVES: device `prepare` of `wline` |
| source/source_alter.zig | `.alter` as text per run | 123 | REPLACED: E13 (overlay over rows) |
| source/source_data.zig | `.data` MER/LAM files | 127 | DELETED: dropped (canonical-rows d.3 row 11) |
| source/source_search.zig | include search | 66 | REPLACED: esp/root.zig `link` (root.zig:102-134) |
| source/vec.zig | `.vec` files | 327 | DELETED: `.vec` left the language (decision 1) |

Totals (computed by one `loc` call per file over the table): **REPLACED 56 files, 9,800 lines; DELETED 44, 7,942; MOVES 12, 2,867;
OPEN 3, 313; all 115, 20,922** (= 23,294 for `src/frontend` less 2,372 for its `esp/`).

## 3. THE LEGACY DECK QUESTION

Decided: legacy decks reach the language **through an external translator**, never through ESPice. The lead, relaying the owner:
"Final position: ... legacy inputs are converted by an external translator" (to design-lang-front, 21:58), and "(2) what an EXTERNAL
translator (SpiceRack's `sprack`, a separate repository) must produce so today's inputs keep working" (to design-canonical-rows, 21:45).
The oracle is decided too: D5 above, and "The dumps of `Prepared` ... become the oracle that compares TWO DIFFERENT INPUT TEXTS for one
circuit: a legacy deck through today's path against its translation in the language through the new reader" (to spec-goldens, 22:21).

**Not decided by anyone: when the translation runs and where its output lives.** No owner or lead message says "converted once and
committed" or "converted at test time". Two agents only recommended: design-canonical-rows (study/canonical-rows.md, step 3: "the `.esp`
twins are committed beside the `.sp` files, `tests/VERDICTS.tsv` is re-keyed by a name map") and design-lang-front (study/lang-front.md:1115:
"every deck routed through `sprack project --to espice`"). Facts that bear on it: every one of the 1,097 golden rows names a `.sp` file
(`golden-bound.tsv`, column 1); the corpus is the `tests/conformance` repository, which agents may not touch (SUCCESSOR.md "Never"); the
owner's uncommitted tree shows `src/spicerack.zig` and `tests/spicerack/*` deleted (session git status), the in-tree SpiceRack hook;
and SPRack's `espice` target writes the OLD dialect (`SPRack/grammars/espice.spgrammar:4-6`: "ESPice reads the ngspice dialect ..."),
so no translator to the language exists yet.
**This is the first question for the owner** (risk 1).

## 4. THE SECTIONS

Each section: one engineer, a ceiling of new production lines (est.), files under `src/frontend/elab/` unless named. "Oracle decks" means
the language twin's semantic hashes (bound, plan, report) equal the legacy twin's, `tools/golden.sh pairs` (G-goldens.md A.4-A.6); the
docs twins are the 23 pairs of `docs/examples/*.{sp,esp}` once P2 re-spells them. The `rows` golden is no oracle for any section: it dumps
legacy cards (tools/prepdump_rows.zig:31-39). Order is the dependency order.

**P1 reader into the integration tree** (no new lines). Merge dev/fe-driver: md-int's `esp/` lacks rows.zig, statements.zig, root.zig
(2,372 against 3,509 lines). Oracle: `frontend-esp-tests` 91 of 91 (B6c report). Depends: nothing.

**P2 language twins** (test data, no production lines). Re-spell the 25 `docs/examples/*.esp*` files in the final language: today each opens
with `.espice 1` (docs/examples/divider.esp:1), which the reader refuses as `retired` (statements.zig:67), and uses positional values
(`resistor 1k`) that decision (4) of D4's message removed. Record the legacy twins' four hashes with `tools/golden.sh run`. Oracle: each file
reads with no `Diag` error. Depends: P1.

**P3 the real catalog** (device-owned). The 88 `Select` rows and getters in `src/device/catalog.zig` (D-catalog.md 2.2 item 4); today
`Catalog(...)` is instantiated only by `fakes.zig`/`fakes2.zig` (grep). Depends: nothing. Blocks E4 onward.

**P4 `device.build(Design) -> Circuit`** (device-owned). `Circuit.zig`'s `Builder` (MNA rows, BBD, freeze) and `bsrc_tape.zig` move to
device; the binder walks batches (D-catalog.md 2.2 items 1, 2, 6). Depends: P3. Deletable after: nothing yet (old path still builds).

**E1 root and declare** (180). `root.zig` (the spine: declare, expand, plan, report, publish), `declare.zig`: top-level statements in
include order, the selected `.lib` section, symbol maps (subcircuits, models, functions, globals), the `.if` arms kept at top level, the
`.option` fold. Rows: `title include lib section if elseif else option global connect hdl verilog`. Oracle: plan semantic fields
`deck_tol deck_temp deck_method` on docs twins `divider`, `rc_ic`, `include_lib`; spec examples of the guide's `.option` table by hand.
Replaces: reader_walk, reader_run, reader, reader_branch (top), analysis_options. Depends: P1.

**E2 globals and functions** (120). `globals.zig`: each `.param` once in statement order, last top-level definition wins (D4 (2)); `.func`
bodies spliced into the caller's tape. A name that reads a swept parameter, a distribution or `temper` keeps its tape. Oracle: bound
semantic hash of `expressions`, `step_param` (nominal run); analytic values of the guide's `.param` examples. Replaces: reader_params,
reader_values. Depends: E1.

**E3 templates** (220). `template.zig`: each `.subckt` compiled once: locals, `NetRef` (ground, port k, local k, global k), `TInst` with
each key resolved to its ordinal once (`Descriptor.resolve`), ports in the descriptor's pin order (`Descriptor.pins`, descriptor.zig:157).
Scope: own, then global (D4 (2)). Oracle: bound semantic node lines and card names of `opamp_subckt` (G-goldens A.5's hierarchical test).
Replaces: reader_frame, reader_expand (with E4). Depends: E2, P3.

**E4 expand** (280). `expand.zig`: instance the top template; for every `TInst`, each value tape is evaluated for ALL its instances in one
`core.expr_lanes.evalRows(W, ...)` call (expr_lanes.zig:159; `Columns.slots` = the parent frames' parameter columns), then appended as
`param`/`value` rows; a constant value skips the tape. Writes `Design.node_names node_owner batches`, sorted owner order for text and list
writes (design.zig:127-129). Rows: instance (`resistor capacitor inductor vcvs vccs tline modelled`). Oracle: bound semantic hash of docs
twins `divider`, `rc_lowpass`, `diode_iv`, `bjt_bias`, `cmos_inverter`, `opamp_subckt`; the lanes path against `W == 1` bitwise on the same
deck. Replaces: net_builder, net_passive (minus K/F/H), reader_devices, reader_nets, netlist_view. Depends: E3, P4.

**E5 publish and the `Prepared` adapter** (200). `publish.zig`: after `device.build`, names to rows: `Plan.sources`, `record.probes`,
`opvars` (`op()` against `Descriptor.op_vars`), `start.ic` rows, `card_names`, `noise_gaps`; then the output is today's
`frontend.Prepared` (core.Deck plus circuit) so `src/espice/Problem.zig:418-421` and `tools/prepdump.zig:203-206` change one call each.
Oracle: plan and report semantic hashes of every docs twin E4 covers. Replaces: prepared_deck, prepared_opvars, prepared_soa, net_publish,
net_branches, Jobs.zig. Depends: E4. First section whose decks run end to end.

**E6 sources, waves, behavioural** (220). `sources.zig`: `dc ac acphase port z0 distof* hblin_*`; waves `pulse sin exp sffm am` as number
writes with the `.tran` step and stop defaults; `pwl` points and the `laplace pole table delay` forms as `ListWrite` rows (`Descriptor.spanOf`,
descriptor.zig:181: an array takes `param + i`, a host setting goes to `prepare`); `bsource` -> `Design.tapes`. Oracle: bound semantic
hash of `sources`, `controlled`, `diode_rectifier`; corpus decks marked by D5 are judged by their numeric expectation, not dumps. Replaces:
net_sources, net_waves, net_tape, net_filters. Depends: E5.

**E7 models, bins, modules** (180; split E7a-1, E7a-2, E7b (E7-models.md)). `models.zig`: `.model` rows (family by `byFamily`, polarity by `polarityWrite`, binder.zig:125), bins
(`base.N` chosen by instance geometry), a body-local model's variant key, list and string model values (`ListWrite`, `TextWrite`), the
`.hdl` file list handed to the driver before E3 resolves keys. Oracle: bound semantic hash of `cmos_inverter`, `hdl_divider`; corpus decks
`hdl/*` (35), `reference/*` once translated. Replaces: reader_models, net_devices, net_dyn, spice.zig. Depends: E4.

**E8 topology and shunts** (100). `topology.zig`: `.option gshunt cshunt rshunt` as extra instances; the DC topology check over
`Batch.pins` into `Plan.admission.topology`. Oracle: plan semantic field `topology` on the corpus `invalid/*` decks with a `VoltageSourceLoop`
status (2 in golden-bound.tsv) and every docs twin. Replaces: net_topology, hypergraph, reader_finish. Depends: E4.

**E9 queries and start state** (380). `queries.zig`: the 38 analysis rows to `core.query.Query` with today's validation and defaults;
`.ic`, `.nodeset`, `uic`; `.sample`. Oracle: plan semantic field `queries` on every docs twin, then corpus directories `op dc ac tran noise
tf sp pz pss hb` as translated, and the twin hashes moved from E7a. Replaces: analyses, analysis_rf, analysis_small, analysis_time; deletes
analysis_args, analysis_card. Depends: E5. May split at its ceiling into DC/small-signal and time/periodic halves.

**E10 report** (280). `report.zig`: `.probe`, `.save`, the nine measurement directives to `core.Measure`/`Check`, `.stim`/`.stimdata`,
`.title`. Oracle: report semantic hash of `measure`, `noise`, `periodic`, and the twin hashes moved from E7a. Replaces: reader_measures, reader_directives (probe/save part).
Depends: E5.

**E11 live values and variants** (240). `live.zig`: the tapes that read a swept name or `temper` become `Plan.live` rows with their write
rows (provenance, D3); `.step`, `.data`, `sweep=` axes into `Plan.variants` through `core.variants`; the variant points evaluated as lanes
(`evalRows` with `Columns.live`). Oracle: plan semantic fields `variants temper` (via `temper.eval[k]` lines) on `step_param`; corpus
`variants/*` (27), `temp/*` (13). Replaces: reader_live, temper_slots, prepared_temper, variants, variant_planner, reader_sweeps (part).
Depends: E9.

**E12 statistics** (200). `stats.zig`: `tol(...)`, `.variation`, `.mc`, Monte Carlo sites (`site_ops site_keys`), mismatch groups for
`.dcmatch .acmatch .dcsens`. Oracle: plan semantic `variants` and `queries` of `monte_carlo`, `monte_agauss`, `monte_sss`, `monte_tran`;
corpus `mc/*` (11), `dcmatch/*` (9). Replaces: variant_mismatch, reader_sweeps (rest). Depends: E11, and the draws decision (risk 8).

**E13 runs** (150). `runs.zig`: `.alter` as an overlay over statement rows, one run each; a sweep that flips an `.if` or crosses a bin edge
as its own run (D4 (1)); `.load`, `.save`, `.error`. Oracle: the nested `run main.<k>` dumps of corpus `variants/alter_cumulative`, `alter_if_block`, `step_alter_keeps_steps`; `rc_ic` for
`.save`. Replaces: source_alter, source.zig, variant_circuit. Depends: E11, and a runs column (risk 3).

**E14 MOSRA, worst case, optimisation** (150). `extras.zig`: `.mosra`, `.appendmodel` -> `Plan.mosra`; `.wcd` and `optimize(...)` rows once
their types move to core (card_rows.zig). Oracle: `wcd_ota`; corpus `mosra/*` (6), `optimize/*` (20). Replaces: mosra, card_rows (moved).
Depends: E11.

**A4 lane width** (about 2 lines). `core/expr_lanes.zig:30` is the literal `default_width = 32`, against SPEC-FORMAT.md:116-118 ("never a
literal chosen on this host"). Make it `8 * (std.simd.suggestVectorLength(f64) orelse 1)` (32 on AVX2, the measured best, A3-lanes.md:251-256);
`Q_CPU=x86_64|x86_64_v2|x86_64_v3 $Q bench src/core/expr_bench.zig`, medians per level, v4 "derived, not measured". Oracle: the A3
differential tests (bitwise at every width). Depends: nothing; lands before E4 uses `evalRows`.

**E15 the swap** (deletions only). `Problem.zig`, `calibrate.zig` (it builds a legacy deck as text, src/espice/calibrate.zig:251), `c_api`
appended directives (`resolveQueries`, Problem.zig:596) and prepdump take the new path. Oracle: `zig build test` corpus name lists against
`tests/VERDICTS.tsv` on the translated corpus. Depends: E1-E14 and part 3's answer.

## 5. THE DELETION ORDER

| After | Goes | Lines (loc) |
|---|---|---|
| E15 for the language decks (only the 25 docs files and tests use `lang.lower`: Jobs.zig, Netlist.zig, source.zig callers) | `lang/`, `lang.zig` | 4,344 |
| P4 + E4-E8 | `Circuit/` (bsrc_tape and net_lines moved), `Circuit.zig` (Builder moved) | 3,707 |
| E9-E14 + E15 | `Jobs/` (variant_tuning to src/espice, variant_params to device), `Jobs.zig` | 4,198 |
| the sparam/wline `prepare` steps in device | `fit/` | 1,024 |
| E15 on the translated corpus, golden pairs equal | `tokenizer.zig`, `Ast.zig`, `Parse.zig`, `Parse/`, `Netlist.zig`, `Netlist/`, `source.zig`, `source/` | 7,649 |

Sum 20,922: every old file. `src/frontend` at the end = the reader 3,509 (measured, `loc` on ESPice-fe-driver `src/frontend/esp`) + the
section ceilings E1-E14 2,900 (est., the sum of part 4's numbers) + 0 old lines = **about 6,400**, against 23,294 measured today. The
2,900 exceeds the 2,700 decided (D4) by 200 est.; E5 (200) does work the old `Jobs/prepared_*` did in 598 measured lines.

## 6. RISKS AND OPEN QUESTIONS

1. **The corpus route (owner).** Translated once and committed (where, given `tests/conformance` is a separate repository), or by a pinned
   `sprack` at test time? Until answered, the only twins are the 23 docs pairs, and E15's gate and the legacy reader's deletion cannot run.
2. **Who reads `Plan`/`Report`.** Nothing outside `src/core` uses `core.Design`, `core.Plan` or `core.Report` (grep); the analysis, the
   output and prepdump read `frontend.Prepared`/`core.Deck` (Problem.zig:418-421, prepdump.zig:203-262). Pick: E5's adapter writes
   `Prepared` (analysis untouched, goldens comparable); moving `core.Deck` into Plan/Report is a later section (A2 "Not in this spec").
3. **Contract holes.** No column for instance references (`mutual` inductors, `cccs`/`ccvs` probe), for nested runs (`.alter`, `.if`
   flips, bin crossings: D4 keeps them), for `.wcd`/optimizer rows, for `seed`/`sampling_method`; and `Deck.op_guess warm_op cards
   emir_ports n_devices` have no Plan/Report home. Each needs a contract line before its section (E4, E13, E14, E12, E5).
4. **Rows only binding can give.** `Plan.sources`, `record.probes`, `deck.Ic.node` are MNA rows, yet plan.zig:5-6 says the elaborator
   writes `Plan` once. Pick: E5 fills them after `device.build`, still one write.
5. **No real catalog, no `device.build`.** P3 and P4 are device work with no owner yet; every bound oracle waits on them.
6. **Goldens and error decks.** The one surviving golden copy is under `ESPice-verify/zig-out/session-keep/`: commit or mirror it before
   that tree goes too. 86 of its 1,097 rows are an `error.Name` status (39 `UnsupportedCard`); the new path reports a `Diag` code, so the
   comparison needs a status map, or those decks are judged by their `Diag` name list.
7. **Rows golden.** golden-rows.tsv dumps legacy cards; a new row dump with its own golden is owed (G-goldens.md part 2) before a
   reader refactor has a boundary oracle.
8. **Where Monte Carlo draws happen** (`variant_draws` OPEN): in the elaborator as variant rows (today) or in the analysis from
   `Plan.live.site_keys` (the contract). The MC goldens hold the old draws; bitwise equality needs the same counter keys.
9. **Runtime-loaded modules.** A `.hdl` module's descriptor needs its parameter rows exported by the vtable (D-catalog 2.2 item 3);
   without it E7 cannot resolve their keys (35 `hdl/*` corpus decks).
10. **OPEN files.** `sweep_points.zig` against `core/freq_sweep.zig`; `variant_wcd.zig` owner (E14 or src/espice).
