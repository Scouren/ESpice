# Typed rows and the elaborator, for the ESPice language alone

Revision 2. It replaces the first version, which designed a legacy front and mixed decks. The position it is written for:

1. ESPice reads only its own language (`docs/using/language.md`). The legacy ngspice dialect leaves the binary. No `.espice 1` header, no dialect detection, no mixing, no legacy front, no legacy-only rows.
2. Fixed and not redesigned here: the output tables `Design`, `Plan`, `Report`, `Diag`; `core.expr` (one postfix tape, one evaluator, in core); the device catalog, one binder over its vtable, `Circuit` and parameter ordinals owned by the device module; provenance (live values are tapes with parameter targets); subcircuits compiled once into templates; directive rows read once as typed structs; `core.Variants` built through one builder.
3. Only the parser is new. Another study designs it (a lexer and a schema-driven reader that emits the rows below).

Read-only study of `ESPice-lang` (branch `dev/netlist-language`); nothing was built or run. "Measured" means counted on the tree: non-blank, non-comment lines, in-file tests included, by `grep -v` and an `awk` pass per top-level function. "est." means an estimate.

## (a) The rows the reader emits

### a.1 Which of the 24 tables remain

| # | Table | Fate | Change |
|---|---|---|---|
| 1 | `files` | stays, shrinks | no `dialect`; `role` is top, include, lib section, saved operating point |
| 2 | `stmts` | stays, shrinks | `kind` is the schema's directive enum plus `instance`; no `unread`, no `pattern` |
| 3 | `blocks` | stays | subckt, lib_section, if_arm, alter, data, variation_part |
| 4 | `scopes` | stays, shrinks | no `dialect` |
| 5 | `instances` | stays, shrinks | no `split`; `prim` is a catalog descriptor id for a primitive, else `by_master` |
| 6 | `port_refs` | stays | |
| 7 | `settings` | stays | |
| 8 | `values` | stays | a `name` value is only ever a reference slot; the legacy bare-word ambiguity is gone |
| 9 | `exprs` | stays, shrinks | no lazy `bad` flag: every file is checked when read |
| 10 | `ops` | leaves the frontend | it is `core.expr`'s tape; the reader appends to it and the rows hold spans |
| 11 | `params` | stays | |
| 12 | `funcs` | stays, shrinks | no `dialect`; the prelude rows (`u`, `uramp`, `u2`, `eq0` ... `le0`) stay |
| 13 | `models` | stays, shrinks | no `legacy_type`, no `by_level` |
| 14 | directive args | stays | typed structs over `ValueId` spans; the option rows lose `from_temp_card` |
| 15 | `ranges` | stays | |
| 16 | `waves` | stays | `pat` holds its data string; no `.pat` names |
| 17 | `forms` | stays | |
| 18 | `probes` | stays | no `opvar` kind, unless the owner adds the operating-point probe of (d.3) |
| 19 | `sweeps` | stays | |
| 20 | `variations` | stays | |
| 21 | `data` | stays | |
| 22 | `measures` + `clauses` | stays | |
| 23 | `diags` | stays | |
| 24 | `patterns` | deleted | |

22 row tables remain; 7 shrink; one is deleted; the tape is core's.

### a.2 The tables

Ids are u32 with a max sentinel, except `FileId` u16, `ScopeId` u16 (0 is the top level) and `FuncId` u16. `NameId` is the case-folded intern (`core.InternPool`); `StrId` spans `strings`, where case is kept (paths, the title, `pat` data). Bytes are per row in SoA layout.

| Table | A row is | Fields (width) | B | Readers |
|---|---|---|---|---|
| `files` | one file, or one `.lib` section of it, read once | `path StrId`, `role u2`, `parent StmtId`, `section NameId`, `first, end StmtId`, `bytes []const u8` | 37 | declare walk, diag renderer |
| `stmts` | one statement, in file order | `kind u8`, `at u32` (byte offset in its file), `row u32` (payload row in the kind's table), `end StmtId` (one past its block; self+1 for a leaf) | 13 | declare, compile, diag |
| `blocks` | a statement range that is one unit | `kind u8`, `name NameId`, `head u32` (subckt: `ScopeId`; if_arm: condition `ExprId`), `next_arm BlockId`, `first, end StmtId` | 21 | declare, compile |
| `scopes` | a subcircuit as written | `name NameId`, `ports` (start u32, len u16), `defaults` (start u32, len u16 into `params`), `block BlockId`, `parent ScopeId` | 22 | declare, compile |
| `instances` | one instance statement | `name NameId`, `master NameId`, `prim u8`, `ports` (start u32, len u16 into `port_refs`), `args` (start u32, len u16 into `settings`), `flags u8` (named_ports) | 22 | compile |
| `port_refs` | one connection | `port NameId` (max = by position), `node NameId` | 8 | compile |
| `settings` | one `key=value` or flag of an instance, a model, a subcircuit header | `key NameId`, `value ValueId` | 8 | compile, declare (models) |
| `values` | one typed value | `tag u8` (num, expr, name, string, list, pair, probe, range, wave, form, tol, flag, word), `a u32` | 5 | every stage |
| `exprs` | one expression | `start u32`, `len u32` into the `core.expr` tape, `site u1` (value, behavioural) | 9 | compile, plan, report |
| `params` | one `name = expr` | `name NameId`, `value ValueId`, `stmt StmtId` | 12 | declare, compile |
| `funcs` | one user function | `name NameId`, `formals` (start u32, len u8), `body ExprId`, `flags u8` (behavioural_only) | 14 | compile (inlining) |
| `models` | one `.model` | `name NameId`, `family u16` (catalog descriptor), `polarity u2`, `settings` (start u32, len u16), `scope ScopeId`, `base NameId`, `bin u16` (for `base.N`), `flags u8` (inside a body `.if`) | 22 | declare, expand |
| directive args | one directive's typed struct | `[]ValueId`, fixed width per kind; read through `extern struct` views (`Tran { stop, step, start, maxstep, uic }`) whose field names are asserted equal to the schema row's keys | 4 × slots | plan, report |
| `ranges` | one grid | `kind u8` (lin_step, lin_n, dec, oct, list), `start, stop, n ValueId`, `list ListId` | 17 | plan |
| `waves` | one source waveform | `kind u8` (pulse, sin, exp, pwl, sffm, am, pat), `args` start u32 (fixed slots per kind, max = left out), `points ListId`, `data StrId` | 13 | expand |
| `forms` | one stand-alone behavioural form | `kind u8` (laplace, pole, table, delay, poly), `controls ListId`, `a, b ListId`, `scalar ValueId` | 17 | expand |
| `probes` | one `v(a[,b])`, `i(x)`, `vdb(..)`, or result column | `kind u8`, `a NameId`, `b NameId` | 9 | plan, report, compile |
| `sweeps` | the `sweep` clause of one analysis | `kind u8` (target, data, monte, optimize), `target NameId`, `range u32`, `n, first ValueId`, `runs, scales ListId`, `fail ExprId`, `results ListId`, `model NameId` | 37 | plan |
| `variations` | one sigma or tolerance | `where u8` (lot, dev, global, local, element), `target NameId` or family class, `param NameId`, `dist u2`, `value ValueId`, `relative u1` | 15 | plan |
| `data` | one `.data` table | `name NameId`, `columns` (start u32, len u16), `values ListId` | 14 | plan |
| `measures`, `clauses` | one `.meas`, `.check`, `.dout`, `.biaschk`, and its one or two clauses | measure: `on Kind u8`, `cont u1`, `name NameId`, `func u8`, `first, second`, `expr ExprId`, `goal, weight, minval ValueId`, `goal_bound u2`. clause: `sig, level` (tagged: probe, column, expression, value), `rise, fall, cross i32`, `td, from, to, at, ymin, ymax ValueId`, `td_trig u1`, `nbharm, binsiz ValueId` | 32, 55 | report |
| `diags` | one coded message | `code u16`, `severity u2`, `file FileId`, `at u32`, `subject u32` | 13 | renderer |

Ownership: the reader writes every table for the file it is reading; the driver writes `files` and the include links; the elaborator reads and never writes. `Rows` is immutable after the read, so `.alter` runs, variants and appended analysis statements re-elaborate without reading text again.

### a.3 What the rows make explicit, because the spelling is gone after the read

| Subject | Rule in language.md | In the rows |
|---|---|---|
| Power | `**` and `pow` real; `pwr` sign(x)·\|x\|^y; the same in every place | two tape codes. \|x\|^y has no code: it is `abs(x)**y` |
| `%`, `idiv`, `int`, `sqr` | valid everywhere, a behavioural source included | tape codes. The B tape has no opcode for them today (`Circuit/bsrc_tape.zig:289`), and none for a real power with a computed exponent: the binder's tape compiler desugars or the device gains opcodes (h) |
| `log` | natural, as `ln` | one function code |
| Numbers | prefix × unit, case-sensitive; `%` is ×0.01 | an f64 in SI. The unit is checked by the reader (a literal, or a same-file parameter defined from one) and dropped |
| `%` meaning "relative" | `tol(1k, lot=gauss(5%))`, `.variation r=5%`, `hi_th=80%` | `variations.relative`, and a relative bit on check thresholds: after the read, `80%` and `0.8` are the same number |
| Names | nodes, instances, models, subcircuits, parameters ignore case | `NameId`; ground (`0`, `gnd`, `ground`) is one id |
| Kind of an instance | the master decides: primitive, subcircuit, model, module | `prim` for a primitive; else `master`, resolved in compile in that order |
| Ports | all by position or all named; optional trailing ports | `port_refs.port`; put in order once per statement from the template's ports or the descriptor's pins |
| Principal value | bare, or keyed; both is a repeated key | one `settings` row under the principal key |
| Wave arguments | a keyed argument left out takes its default | a slot holding max, in any position; the defaults that need the `.tran` step and stop are applied where that is known |
| Stand-alone forms | `laplace`, `pole`, `table`, `delay`, `poly` are the whole value of `v=` or `i=` | a `forms` row; no `laplace=`/`pole=<count>` settings carrying the form |
| `.probe`, `.save` | write only these; save the operating point | two statement kinds |
| A level that is a signal | `cross(v(a), v(ref), ...)` | `clauses.level` is tagged value or signal |
| `fail=`, `.wcd` specs | an expression over measure names; `(measure op bound)` | `sweeps.fail` is an `ExprId` compiled in the report stage; a spec is (measure, operator, limit) |
| Enum words | `simmode=aged`, `method=nlp`, `drive=voltage` | `word` values |

Rules language.md does not state and today inherits from the lowering; each needs a sentence in the guide (picks in (f)): the scope a subcircuit body reads names from; what a second `.param` of a name does and what a top-level `.if` reads; `m=` on a subcircuit instance multiplying the devices inside; that `gauss(x)` inside `tol` is a 3-sigma spread while a `.variation` sigma is one sigma (`reader_sweeps.devLot` divides by 3); what an `.alter` block replaces (the instance, model or subcircuit of the same name, the `.lib` of the same file) and what it appends; that `.func` is global; how an instance inside a subcircuit is named in `i(...)` and in results.

### a.4 Templates

Unchanged from the first version, minus the legacy features. Compile writes, once per subcircuit, `Template { n_local, locals, nets, insts, models, conds, flat_devices }` and `TInst { callee, kind, nets: []NetRef, values: []{ ordinal, ExprId }, model, stmt }`. `NetRef` is a u32 with its tag in the top two bits: ground, port k, local k, global k. A frame is `[n_local]` values. Instantiating is: evaluate overrides in the parent frame and defaults in the new one, evaluate conditions, map net refs through the port actuals, evaluate each value, pick the model variant, append the `Design` row or recurse. A body-local `.model` records the slots its settings read; its variant key is the tuple of those slot values.

Under the scope rule recommended in (f), a name is the subcircuit's own parameter or a global one, and no import list exists. If the owner keeps today's rule (a body reads the instantiating subcircuit's parameters), the binding of a free name is still static per call site: `free(P) ⊇ free(C) - locals(P)` over the call graph, and `TInst` gains an `imports` span.

## (b) The elaborator, for the language alone

### b.1 Stages

| # | Stage | Reads | Writes | Attaches to |
|---|---|---|---|---|
| 0 | read (the driver calls the reader per file) | bytes; the catalog's code-free descriptor table (primitive and family names, pins, parameter names and quantities) | that file's rows, `diags`; `files` and the include links | the new parser |
| 1 | declare | top-level `stmts` in include order, `blocks`, `params`, `funcs`, `models`, `scopes`, option rows, sweep and step rows | symbol maps (subcircuits, models and bin groups, functions, global parameters), global nets, the option fold, the kept top-level statement list, the live-name set, the list of `.hdl` and `.verilog` files | |
| | the driver loads the HDL modules into the catalog | that list | run-time descriptors | the device catalog |
| 2 | compile | `scopes`, body `stmts`, `instances`, `port_refs`, `settings`, `exprs`, descriptors | `Template`, `TInst`, compiled tapes; each key as a parameter ordinal; each named port list in order; each user function inlined | templates; parameter ordinals |
| 3 | evaluate globals | global `params`, the live-name set | the global frame: a number, or a tape when it reads a swept name, a distribution or the temperature | `core.expr` |
| 4 | expand | the kept instances, templates, frames | `Design`: node names, per-descriptor instance rows with pins and values by ordinal, model rows and variants. For each value that is not a constant: a tape and its target (row, ordinal), appended as a request | `Design`; provenance |
| 5 | plan | analysis, sweep, step, data, variation, ic, nodeset, mosra, wcd rows; `Design`'s name tables; the live requests | `Plan`: queries, defaults, start state, sources, `Plan.live`, variants through the one builder, checks, live conditions | `Plan`; `core.Variants` |
| 6 | report | probe, save, measure, check, stim rows; `Design`'s name tables | `Report`: probes, saves, `core.Measure` rows, stims, the save request | `Report` |

Every stage appends `Diag` rows. Sequential by nature: include discovery, the declare walk, global evaluation, measure numbering, id assignment. Independent: reading a file, compiling a template, expanding an instance, planning an analysis row.

Where the language makes a fixed piece easier or harder, one line each:

- Output tables: easier. No statement's destination depends on its text (today `.save` is a vector list or an operating-point save by the keys on its line).
- `core.expr`: easier, one meaning per operator. Harder for the B tape (row 2 of a.3).
- Catalog and binder: easier. Family and primitive names are catalog keys, so three hand tables (`lang/instance.zig` `prims`, `lang/model.zig` `families`, `reader_instance.zig` `modelPorts`) and `Circuit/spice.zig`'s letter and LEVEL tables become descriptor fields. Harder: a descriptor must carry port names, the optional-port prefix, the principal parameter, each parameter's quantity and how the family takes its polarity; a loaded module's descriptor exists only after `.hdl`, so compile must follow the load (today the netlist is elaborated before `loadModels`).
- Provenance: easier, every value is keyed, so its ordinal is known in compile. Blocked on one point: the language refuses `temper` outside a behavioural source (`lang/expr.zig`, `reads_circuit`), so no parameter or device value can follow temperature (d.3).
- Templates: easier with the scope rule of (f).
- Typed directive rows: easier, the schema's slots are the struct's fields.
- Variants: neutral. `.alter` becomes an overlay over statement rows instead of one re-read source text per run.

### b.2 Size

The first version's 4,800 lines included legacy handling. For the language alone, est. **3,500**:

| Part | First version | Now | Why |
|---|---|---|---|
| declare, compile, globals, expand | 1,900 | 1,600 | no model-word split, no call-site power, no optimize-call recognition, no `unread` rows, no letter-restricted master lookup, no import lists |
| expression evaluation | 450 | 0 | it is `core.expr`, in core |
| live values, sites, bins, shunts | 550 | 300 | provenance replaces slot tables, pool rows, site rows and the temper slot table; bins and shunts stay |
| forms, the R/C/L network, PAT, POLY | 600 | 500 | no letter-preserving E/G/F/H encodings, no `.pat` names |
| plan | 850 | 700 | no `.temp` precedence, no positional `.pss` shape test, no legacy sweep tails |
| report, `.alter` overlay, diags | 450 | 400 | no ngspice `.probe`, no context-dependent `^` in measures |
| **All** | **4,800** | **3,500** | 450 moved to core, 250 replaced by provenance, 600 legacy handling |

Frontend after, est.: rows and schema 700, the reader 1,900 (the other study's figure), elaborator 3,500, include driver 250, `.vec` reader 400: about **6,800**, against 13,015 measured today for reading and elaborating.

## (c) The deletion list

### c.1 `src/frontend`: files that go whole (measured)

| Files | Lines | Exists because |
|---|---|---|
| `tokenizer.zig` 381, `Ast.zig` 138, `Parse.zig` 327 | 846 | the legacy lexer, logical lines and card store |
| `Parse/spice_number.zig` 158, `Parse/expr_compile.zig` 212 | 370 | legacy numbers and expression text. `fit/wfit.zig` and `fit/sparam_touchstone.zig` import the number reader for data files and need a plain float reader in its place |
| `Parse/measure.zig` 379, `measure_check.zig` 178, `measure_words.zig` 82 | 639 | the legacy `.meas`, `.check`, `.dout`, `.biaschk` grammar |
| `Parse/pattern.zig` | 298 | PAT rewritten as text before tokenizing, and `.pat` names. The bit-to-PWL arithmetic (est. 150) is re-homed in expand |
| `Netlist.zig` and `Netlist/` (28 files) | 5,050 | the legacy reader and elaborator and its `Netlist` output types |
| `lang/lower.zig` 127, `structure` 285, `instance` 264, `model` 116, `expr` 263, `wave` 113, `behavioural` 179, `analyses` 99, `analyses_dc` 77, `analyses_periodic` 227, `analyses_small` 154, `analyses_time` 102, `analysis_args` 70, `meas` 422, `checks` 255, `sweeps` 305, `stats` 151 | 3,207 | the text round trip: each statement printed as a legacy card. Their slot tables (est. 450) are kept as the schema |
| `lang.zig` | 50 | `detect`, `Role`, `lower`: header detection and the lowering's entry |
| `source.zig` 239, `source/source_alter.zig` 135, `source/source_data.zig` 127 | 501 | includes pasted into one text, `.alter` as one source text per run, `.data` MER and LAM files |
| **Deleted** | **10,961** | |
| `Parse/expr.zig` 375, `expr_ops.zig` 98 | 473 | moved: `core.expr` |
| `lang/lexer` 160, `parse` 335, `ast` 97, `check` 128, `number` 96, `diag` 133, `schema` 158; `source/source_search.zig` 73; `source/vec.zig` 401 | 1,581 | kept. The parser study reshapes the first seven; `number.writeLegacy` goes; `vec.zig`'s `emit` writes rows instead of legacy text (est. 120 of its lines) |

10,961 + 473 + 1,581 = 13,015, the whole of today's reading and elaborating.

Responsibilities inside those files that exist only for the dialect or the round trip, for the record: the `?@name` and `<letter>@name` head forms (`tokenizer` `internal`, `headName`, `reader_instance.legacyCard`); the five text caches (`Eval.compiled_texts`, `compiled_at`, `unbraced_at`, `param_memo`, `LocalModels.memo` with `variants`, `reads`, `key`); the pre-walk for last `.param` texts (`reader_walk.lastParams`); conditions compiled twice (`reader_live.liveConds`); raw-line searches (`card_table.setsKey`, `seedOption`, `reader_directives.cutFail`, `isSaveOp`, `ngspiceProbe`); cards rewritten and read again (`reader_devices.readDevice` on `F.initLine`, `reader_behavioural.wrapped`, `polyText`, `controlText`); the model-word split (`reader_card.splitTerminals`, `namesModel`); brace stripping (`reader_behavioural.unbraced`, `numparamGroups`).

### c.2 Binder (`Circuit.zig`, `Circuit/`, 3,748 measured)

Legacy is an input shape here, not a set of files. Two measured figures:

- **669 lines** are whole tables and functions that only decode that shape (chosen by name and header; the bodies of the `polarity*` functions and `renamedKey` were not read line by line):

| File | Tables and functions (lines) | Sum |
|---|---|---|
| `spice.zig` | `letter_map` 20, `module_map` 31, `Family`, `families` and the LEVEL tables 60, `familyOfKind` 4, `levelDeviceId` 4, `levelId` 14 | 133 |
| `net_card.zig` | `addByLetter` | 12 |
| `net_cards.zig` | `sourceDc` 18, `sourcePort` 23, `sourceAc` 36, `sourceDisto` 11 (keywords found among positional values); `kvName` 7, `numericParameter` 8, `applyKv` 5, `bindKv` 9, `kvNumber` 4 (parameters found by key string); `refuse` 4 | 125 |
| `net_devices.zig` | `resolveDeviceId` 10, `inferDeviceFromModel` 12, `modelLevel` 6, `deviceIdOf` 13, `ngspiceKind` 3, `kindSetsPolarity` 3, `cardPolarity` 15, `polarityFree` 15, `polarityField` 6, `setPolarity` 8, `renamedKey` 18, `switchFlag` 11, `thermalWord` 6, `refuseDroppedTerminals` 12, `isVdmos` 3, `vdmosP` 8 | 149 |
| `net_waves.zig` | `waveKind` 9, `waveAt` 12, `pwlArgs` 4, `fieldPairs` 10, `applyWaveArgs` 25, `applyGroupArgs` 11, `refuseUnknownKey` 23, `refuseKey` 16 | 110 |
| `net_sources.zig` | `ngspiceWaveform` 19, `amArgs` 12 | 31 |
| `net_branches.zig` | `branchRow` 10, `vRow` 4, `lRow` 6, `indexBranches` 10, `indexBranchNames` 13, `resolveDeferred` 20 (branches found by flattened name, `v.<path>.<name>`) | 63 |
| `net_builder.zig` | `loadedType` 4, `subject` 33, `printValue` 9 | 46 |

- **516 lines** across the binder read the shape directly (`positional`, `kv`, a card letter, `netlist.Value`, `level`, a case-insensitive word compare), counted by pattern; they sit both in the functions above and in the mixed ones (`net_card.addDevice` 121, `net_passive.addPassive` 74, `net_filters.addLaplace` 30 and `addPole` 33, the `net_lines` builders).

What remains, est. 2,500: node rows and the BBD permutation, model binding and `derive`, `$simparam`, the B tape compiler (`bsrc_tape.zig` 390, `net_tape.zig` 115), PWL tails, the port's series z0 node, sensor chains, pulse defaults from the `.tran` statement, topology marks, line and filter physics, HDL devices. The fixed decision on one binder over the vtable reshapes that remainder; this list only says what is gone before it starts.

Stays, as catalog data: `ngspice_model_keys.tsv` (6,112 rows) with `checkModelKeys` 31, `ignoredKeys` 22, `ngspiceKey` 15, `versionPicksModel` 4. It records which ngspice model keys are inert for each ESPice model; a translated PDK card carries the same keys.

### c.3 Planner (`Jobs.zig`, `Jobs/`, 4,539 measured)

- Whole files that only decode: `analysis_args.zig` 190 (argument readers over `[]Value`), `analysis_card.zig` 52 (the dispatch): **242**. `opvar_ngspice.zig` 115 (ngspice's names for operating-point variables) goes too unless (d.3) keeps those names.
- Card-to-query files: `analysis_time.zig` 327, `analysis_small.zig` 276, `analysis_rf.zig` 340 = 943. Their validation and defaults stay; 307 of their lines read argument positions directly (measured); est. 420 go.
- `analysis_options.foldOptions` 138: option names scanned from `Config.args` and the `.temp` precedence; est. 80 go.
- `analyses.queries` 161 (`cardIs` on the card's text, `.line`), `prepared_deck.keepSaved` 19 (saves matched as label strings), `prepared_opvars.opVars` 63 (`@dev[param]` labels parsed): est. 100 go.
- **623 lines** across the planner read the shape directly, counted by the same pattern.

What remains, est. 3,500, before the fixed decisions on provenance and `core.Variants` take their own share (`prepared_temper.zig` 150 and the `setLive` probing in `variant_*.zig` are theirs, not this list's).

### c.4 Outside the frontend

- `Netlist.parseAnalyses`, `Jobs.resolveQueries(directive_text)`, `espice_append_directives` (`c_api.zig:173`, `include/espice.h:210`): appended analyses arrive as text. The text becomes the language (`.ac freq=dec(1Hz, 10Hz, n=1)`, where the C API tests pass `.ac dec 1 1 10`). An API change for embedders.
- `espice/deck_files.zig` `writeStim` writes `+` continuation lines and `.enddata`; it must write the language. `writeSave` writes `.nodeset name=value` lines, which already read.
- Card text kept "as written" for messages and echoes: `Analysis.line`, `Config.line`, `Wcd.line`, `Mosra.line`, `WcdSpec.bound`, `Fail.text`. A `StmtId` gives the file and the byte range.

### c.5 Tests, tools, documents (measured)

| What | Lines | Fate |
|---|---|---|
| `src/frontend/tests/`: `cards` 522, `lines` 67, `lines_oracle` 92, `fuzz` 796, `measure` 105, `expr` 328, `source` 88, `lang_lower` 324, `lang_twin` 449 | 2,771 | tests of legacy text and of the lowering: deleted, or moved to the translator's repository |
| `src/frontend/tests/`: `netlist` 1,499, `builder` 1,020, `prepared` 890, `variants` 415, `models` 51, `seeded` 10 | 3,885 | tests of elaboration, binding and planning written as legacy decks: re-spelled in the language through the translator, under the oracle of (e) |
| `src/frontend/tests/`: `lang` 193, `lang_spec` 189, `lang_fuzz` 78, `lang_analyses` 293, `lang_devices` 303, `lang_meas` 230, `lang_stats` 197, `lang_sweeps` 180, `vec` 80 | 1,743 | kept; the expected value changes from a legacy card to rows or to the bound dump |
| `src/tests/` (whole-pipeline tests with inline legacy decks) | 8,829 | re-spelled; the ones that pin ngspice's reading of legacy syntax (`unknown_functions`, `switch_flag`, parts of `expressions`) move to the translator |
| `tools/nldump.zig` 193, `tools/reader_refactor.py` 142 | 335 | replaced by the dumps of (e) |
| `docs/using/reference.md` 382, `dialects.md` 179; language.md's Legacy columns, "Moving a deck", "Not in the language" | | the translator's documentation |

## (d) What the external translator must cover

Today's inputs are all legacy: the corpus is 1,114 deck files (1,113 `.sp`, 1 `.spice`), 3 `.inc` and 2 `.lib` beside them, and the PDK libraries. The translator (`sprack`, another repository) writes one language file per legacy file, keeps the tree's shape (each `.lib` section as a `.lib name { }` block, each `.include` path pointing at the translated file) and keeps every name.

### d.1 The work list: the 135 legacy forms

The classification of the first version stands, read now as "legacy card to language statement":

| | Renaming | Rule | Code | Dropped | Refused | Total |
|---|---|---|---|---|---|---|
| Element letters | 7 (K T O Y U J Z) | 13 (R C L V I S W P D Q M X N) | 5 (E G F H B) | | | 25 |
| Dot cards outside the analyses | 27 | 26 | 2 (`.meas`, `.vec`) | 14 | 2 | 71 |
| Analysis cards | 28 | 10 | | | | 38 |
| The `SWEEP` tail | | 1 | | | | 1 |
| **All** | **62** | **50** | **7** | **14** | **2** | **135** |

A renaming is one table row from positions to `key=value`: `.tran step stop [start [maxstep]] [uic]` to `.tran stop= step= start= maxstep= uic`; `.noise out src grid [1]` to `.noise out= src= freq= contributions`; `K1 L1 L2 k` to `K1 () mutual k inductors=[L1, L2]`. A rule is a pattern over the card's own tokens (`.pss` in three shapes by count and first token; V and I keyword groups; `S` as a switch or an S element by whether the line holds `=`). Sub-forms: 7 waves (5 renamings, 2 rules), 7 controlled-source forms (1 renaming, 6 rules), 8 sweep-tail forms, about 24 `.meas` function words.

`.vec` is not the translator's: the language has `.vec "file"` and ESPice keeps its vector-file reader.

Because a translator writes text, the work that the shared-rows design left to the elaborator is now its own. Each needs the whole include tree, not one card:

| Pass | Why it cannot be done per card |
|---|---|
| Which word is the model on D, Q, M, R, C, L cards | needs every `.model` name, across includes (`J1 d g s 2SK170`, `Q1 c b e [s] mod [area]`) |
| `pow` and `pwr` inside a `.func` | ngspice gives them the meaning of the calling site; the translator writes one function per kind of site |
| `^`, and `pow` or `pwr` on a card | written as `abs(x)**y`, `x**y` or `pwr(x, y)` by the place the card stands in |
| An optimized parameter, `.param p = opt1(...)` | `opt1` is the name of the deck's `SWEEP OPTIMIZE=` |
| `.temp` | outranks every `.options temp=` in the deck |
| ngspice `.probe v(n)` | saves only when the deck has a `.save` |
| `.pat` names, `.data` MER and LAM | definitions and files inlined into `data=` and `.data { }` |
| `.meas` with no analysis type | the type comes from the deck's analyses |
| E, G, F, H shapes; brace stripping in B expressions | ngspice's text-level reading (`reader_devices.linearTail`, `polyTail`; `reader_behavioural.unbraced`), reproduced or refused as ESPice does today |
| Lexing | `+`, `*` `;` `$` `//`, `.end`, a line starting with `@`, suffixes in any case, `meg`, `mil`, `1d-3`, `10%3` reading 10, `1F` as femto; a bare mega is written `1e6` |

### d.2 Legacy constructs with a spelling, to be re-spelled only

Everything in the Legacy columns of language.md. Also: `<>` as `!=`, `\` as `idiv`, `ternary_fcn` as `?:`, a one-argument `min` or `max` with its second operand 1, a lone `=` in an `.if` as `==`, `arctan` as `atan`, `params:` dropped, `.include` of a `.va` file as `.hdl`, a name the language's name rule does not take (a leading digit, a reserved primitive name) in quotes, `DEV=5%` with its default distribution written out, `LOT/n/GAUSS` with the group index dropped.

### d.3 Legacy constructs with no spelling today

| # | Construct | Where it is read today | Recommendation |
|---|---|---|---|
| 1 | `temper` in a `.param`, or in an instance or model value | `Netlist/temper_slots.zig`; refused by `lang/expr.zig` outside a behavioural source | **Add**: allow `temper` in parameters and values. PDK cards use it, and temperature-live values depend on it |
| 2 | Device operating-point outputs, `.save @m1[gm]`, and their use in measures | `reader_directives.saveItem`, `Jobs/prepared_opvars.zig` (#236) | **Add** a probe form (for example `op(M1, gm)`), in `.probe` and as a `.meas` signal, with the catalog's variable names |
| 3 | Model values that are lists or strings: CPL `r l g c` matrices, the W model's `lo co ro go rs gd`, `rlgcfile=`, `tstonefile=`, `citifile=` | `reader_models.readModel`; `lang/model.zig` `value` refuses a list or a string | **Add**: `[..]` and `"text"` as model values |
| 4 | The W-element RLGC model and the S-parameter model, `.model m W ...`, `.model m S ...` | `reader_models.readModel` (`wline`); no row in `lang/model.zig` `families` | **Add** two family names |
| 5 | A card that fails only when reached: a legacy library holds cards inside subcircuits nobody instantiates and `.if` arms nobody takes, never parsed today | the legacy reader's laziness | **Add** `.error "text"`, which fails the deck when its block is kept or instantiated. Without it a translator must either refuse the whole library or drop the card silently |
| 6 | `.option emirfile=` | `reader_directives.readFileOptions` (#237) | **Add** one option row |
| 7 | `thermal` on a diode instance | passes as a bare flag in `lang/instance.zig` `generic`; not in the guide | **Document** it with `off` |
| 8 | `.temp` with its precedence; several values | `Jobs/analysis_options.zig` | **Drop**: the translator writes one `.option temp=` |
| 9 | `LEVEL=` as an expression | `net_devices.modelLevel` | **Drop**: the translator folds a constant or refuses |
| 10 | `.pat` definitions | `Parse/pattern.zig` | **Drop**: inlined |
| 11 | `.data` MER and LAM | `source/source_data.zig` | **Drop**: inlined |
| 12 | ngspice `.probe` | `reader_directives.ngspiceProbe` | **Drop**: resolved by the translator |
| 13 | `.del lib` inside `.alter` | `source_alter.keyOf` | **Drop** |
| 14 | `.nodeset all=`, unknown `.options` names, `RUN=` on `.load`, `TOL=` and `NUMF=` on `.sample` | accepted and unused | **Drop**, with the translator's warning |
| 15 | `.osdi_include`, `.pre_osdi`, `.control` ... `.endc`, `.store`, `.print`, `.plot`, `.graph`, `.width`, `.protect`, `.unprotect`, `.prot`, `.unprot`, `.csparam`, the `.title` card | refused or ignored | **Drop**, as today |
| 16 | The refused element forms (`FREQ`, `OPAMP`, `PWL(1)`, `VCR`, `VCCAP`, gates, `TRANSFORMER`), HSPICE modifiers on VALUE, PSPICE functions | refused | **Drop**: the translator refuses them |
| 17 | `.save all` or `allv` together with operating-point outputs | `reader_directives.saveItem` | settled by 2: an `op()` probe adds a column and never narrows the output |
| 18 | A saved operating-point file written by HSPICE (`.nodeset` with `+` lines) | `source.appendLoad` | **Drop**: translated like any file; ESPice's own files already read |

Five additions to the language (1 to 5), one option row, one sentence in the guide.

## (e) Migration order, with the oracle at each step

Two paths may sit in the tree; a deck never passes through both. While both exist, the `.espice 1` header is the per-deck switch; it is deleted with the legacy path.

**Step 0. Goldens from the legacy pipeline.** For each of the 1,114 decks: the other agent's spelling-independent dumps of the bound `Circuit` and of the plan, the result files, and for a deck that fails, its name and error class.

Do those dumps suffice? As the migration oracle, yes, on two conditions. They must cover what goes to `Report` (probes, saves, `core.Measure` rows, stims, the save request); if the plan dump leaves those out, add them. And "spelling-independent" must hold for the names a translation changes by design: a behavioural E or G card becomes a `bsource`, so its flattened name's letter changes inside a subcircuit; that list is short and must be written down. A row-level content dump is not needed for this comparison: no second producer of rows exists to compare against once there is no legacy front.

A row dump is needed for another reason, and it is small (generic reflection over the tables, as `nldump`'s `dumpValue`, est. 100 lines): rows that elaboration never reaches (a subcircuit nobody instantiates, a dropped `.if` arm, an unselected library section) are invisible in any bound dump, and after `nldump` is gone a reader refactor needs a golden at the reader's own boundary. It lands with the reader in step 2.

**Step 1. The language closes its gaps, in the guide first.** The additions of d.3 and the unstated rules of a.3. Oracle: `tests/lang_spec.zig` (every `espice` fence parses; each statement's keys are its schema row's), and one test per addition with a derived expectation.

**Step 2. The new path beside the old: reader, rows, elaborator, into the fixed tables.** First change, enforcing the non-mixing decision: an include of a file of the other kind is refused (`source.appendContents` stops calling `lang.lower`). Then coverage grows by statement kind; a language deck takes the new path when every kind it uses is covered, and the lowering otherwise:

- 2a: `resistor`, `capacitor`, `inductor`, `mutual`, sources, linear controlled sources, `.param`, `.func`, `.model`, `.subckt`, `.if`, `.global`, `.connect`, `.option`, `.ic`, `.nodeset`, `.probe`, `.op`, `.dc`, `.ac`, `.tran`.
- 2b: modelled devices, bins, body-local models, modules. A speed claim cites a benchmark: read and elaborate time on the PDK decks (the comment at `reader_models.localRow` measured local-model re-reads at 78% of `Problem.init` on c7552_ihp).
- 2c: `bsource` and the forms, the R/C/L network, waves.
- 2d: `.step`, `.data`, the `sweep` clause, `.variation`, `tol`, `optimize`, `.wcd`, live values.
- 2e: `.meas`, checks, `.stim`, the other analyses, `.mosra`, `.alter`, `.load`, `.vec`.

Oracle for every slice: the legacy path on the legacy twin is the reference implementation. `dump(new(L)) == dump(legacy(D))` on the bound circuit, the plan and the report, for the 9 pairs of `tests/lang_twin.zig`, for each fixture of `tests/lang_lower.zig` and its siblings (the hand-written legacy card is the twin), and for each corpus deck once its translation exists. The intended differences are listed by name (`**`, `pow`, `%`, `idiv`, `int`, `sqr` in a behavioural source; a wave argument left out before a given one) and checked by evaluating both tapes at sampled operands where the old form is exact. The list of decks on the new path is a checked-in name list that may only grow.

**End of step 2: delete the text lowering.** Once every language deck in the tree takes the new path, the 17 lowering files of `src/frontend/lang` (3,207 lines), `number.writeLegacy`, `reader_instance.legacyCard` and the `?@` and `<letter>@` head forms go. This does not wait for the corpus.

**Step 3. The corpus is translated.** `sprack translate`, pinned by commit and hash, over the 1,114 decks, their includes and the PDK libraries. A harness compares, deck by deck, the dumps and the result bytes of the new path on the translation with the legacy path on the original; name lists are compared, and a deck that cannot be translated carries a named marker and a decision from d.3. When the lists agree, the `.esp` twins are committed beside the `.sp` files, `tests/VERDICTS.tsv` is re-keyed by a name map, and the dump hashes are recorded as goldens whose provenance is "equal to the legacy reader at commit X". The `.sp` files stay as ngspice's input for the `.expected.json` files; ESPice no longer reads them.

How the legacy reader serves one last time:

- As the **oracle**: in steps 2 and 3, as above. It checks the new path and the translator at once, and neither can hide the other's error, because the reference comes from neither.
- As a **converter**: only a flat one. Its card reading is fused with expansion and substitution (`readDevice` runs under a frame and folds values as it reads); it has no unexpanded typed form to print, so it cannot produce a deck with its subcircuits, parameters and includes. It could print the elaborated netlist as a flat language deck: est. 1,900 lines, thrown away (letters to masters and keys, postfix to infix, 38 analyses from positions to keys, `core.Measure` to `.meas`). That would give every deck a runnable twin without waiting for `sprack`, and the flat twins would stay useful afterwards: `dump(new(hierarchical)) == dump(new(flat))` needs no legacy reader. It would not exercise templates, parameters or includes, cannot keep Monte Carlo draws (site keys follow the instance path), loses live conditions and live bins, and does not convert a library. Recommended: `sprack` is the converter, since it must exist for users in any case; build the flat converter only if `sprack`'s target slips.

**Step 4. Delete the legacy reader and the header.** `tokenizer.zig`, `Ast.zig`, `Parse.zig`, `Parse/` (with `expr` moved to core), `Netlist.zig`, `Netlist/`, the text paths of `source/`, `lang.detect`, the decode-only code of binder and planner (c.2, c.3), `tools/nldump.zig`, `tools/reader_refactor.py`; `reference.md` moves to the translator. Exit criteria a script checks: every corpus name has a committed twin whose dumps equalled the legacy path's, or a named marker with its decision; the PDK-using decks are among them; the C API tests pass in the language; the changelog line and the version change for the API.

After step 4 the oracles are: ngspice's `.expected.json` by name; the dump hashes; the reader's row-dump golden; determinism; and a downstream-contract job that runs the pinned `sprack` over a sample of `.sp` files and compares its output's dump hashes with the committed twins'.

In one line: goldens, language gaps, new path beside the old with the legacy path as oracle, lowering deleted, corpus translated and stamped, legacy reader deleted.

## (f) Open questions, with a pick

Questions 1, 2, 3, 5 and 6 of the first reply are settled by the decisions.

- **4 still stands, and matters more: what scope does a subcircuit body read names from?** Today's lowering gives ngspice's rule: its own parameters, then the instantiating subcircuit's, and so on up, then the globals. Pick: its own, then the globals, as the guide's sentence already reads; measure first. One counter in `reader_subst.subst` (a hit at a level that is neither the innermost nor 0) over the corpus and the PDK decks says how many decks rely on a caller's parameter. If none, take the simple rule; if some, either keep ngspice's rule (static import lists, est. 80 lines) or have the translator pass the parameters explicitly, which it cannot do for a library translated without its callers.
- **A second `.param` of a name; what a top-level `.if` reads.** Today the last definition outside an `.if` wins everywhere, and a condition reads it even from above. Pick: keep it and write it into the guide; the translator's output is then the identity.
- **How an instance inside a subcircuit is named** in `i(...)`, in `.meas` signals and in results: today ngspice's `<letter>.<path>.<name>`. Pick: the language takes `x1.vsense`, resolved through the instance tree; result labels keep ngspice's form from a letter in the descriptor until the expected files are regenerated. The output study's call.
- **The five additions of d.3.** Pick: all five, and the option row.
- **`%`, `idiv`, `int`, `sqr` and a real power with a computed exponent on the B tape.** Pick: desugar in the tape compiler (subtree copies, a parity select), no change to `models/bsource.va` until a deck needs it.
- **What a `.lib "file" section` read checks.** Pick: the selected section only; a library is otherwise read and checked for every corner.
- **Where the reader finds primitive and family names, pins and parameter quantities.** Pick: a code-free descriptor table the catalog exports, imported by the reader; a loaded module's keys are checked in compile.
- **A leading `.espice 1` after step 4.** Pick: an error with a code that says to delete the line.
- **`tol`'s `gauss(x)` as a 3-sigma spread, `m=` on a subcircuit instance, `.func` global, the `.alter` replacement keys.** Pick: keep each as it behaves today and state it in the guide.
- **`sffm`: "`fm` must be given when a later key is".** A leftover of positional arguments. Pick: remove the restriction once slots can be left out anywhere.

## Disagreements between the guide and the code

- `.pat`: "they had no effect" in language.md; `Parse/pattern.zig` reads the definitions.
- Legacy `.probe`: "accepted and ignored" in reference.md; `ngspiceProbe` saves `v(node)` when the deck has a `.save` and refuses `i()`, `vd()`, `p()`, `alli`.
- `.option search`: listed in reference.md's options table, and said there not to be read.
- A negative base with a fractional exponent in a behavioural source: "not defined" in language.md; today's lowering gives \|x\|^y for a fractional literal exponent (`lang/expr.zig` `power`).
- A family the table does not list "passes as written" as a module name (`lang/model.zig`), so `.model m w ...` is accepted without a documented family.
