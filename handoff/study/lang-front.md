# The ESPice language read in one pass: design study

Tree read: `ESPice-lang`, branch `dev/netlist-language`, at `b788538d`. Nothing was built or run.
Every size below is an estimate from reading; "code lines" are non-blank, non-comment lines, the
measure that gives `src/frontend/lang.zig` + `lang/` 4,364 today. Zig sketches use the 0.18
reflection names the `zig` skill gives (`field_names`, `field_types`); none was compiled.

## Final position (revision 2)

The owner's final decisions, which this revision follows: ESPice reads strictly its own language;
the legacy dialect leaves the binary; there is no `.espice 1` header and no dialect detection; the
dialects never mix; legacy inputs are converted by an external translator. Only the parser is
new: its rows go to the one elaborator, expressions go to the `core.expr` tape, the device catalog
supplies port and parameter names, directives are read once as typed structs.

Sections 1 to 6 below were written before those decisions. Where they differ, sections 7 to 14
win; the differences are these:

- No `detect`, no header check, no `Role`. The file starts with its first statement.
- The 14 primitive specs and the 60 family rows leave the reader's schema for the device catalog;
  the 45 function rows leave it for `core.expr`. Rule rows 1-4, 23-25 and 44 become catalog rows.
- Nothing in the reader calls the legacy frontend. Section 3(c)'s mention of
  `Parse/expr_ops.zig` is replaced by section 14 (the tape codes asked of `core.expr`).
- Section 3(d)'s last paragraph (rows from the legacy reader) and section 3(e)'s threads verdict
  are replaced by section 7. Section 5 (migration) is replaced by section 8.
- Revised sizes: engine about 1,190 code lines, schema about 365 plus the 85-line catalogue,
  **about 1,650 in all** against 4,364. Rules: 36 rows in the reader, 8 in the catalog, 17 in
  code. The engine still does not fit in 300 lines.
- All 20 defects of section 6 were run on the Debug binary and are confirmed (section 9).
- Revision 3: the delegated decisions on the eleven language changes, the removals, the additions
  and the spec gaps are folded in by section 15, which wins over everything above it. Final
  sizes: **reader about 960 lines, schema about 360, catalogue about 85: about 1,400 in all.**

## Verdict first

- The grammar is regular where the guide says it is. 72 directives, 14 primitives, 7 waves, the
  ranges, the sweep calls, 29 measurement functions and 5 behavioural forms are all "positional
  subjects, then `key=value` and flags". One generic `read(comptime Spec)` reads every one of them.
- **The engine does not fit in 300 lines.** Its honest size is about **1,200 code lines**. The part
  that is generic over the schema (the struct filler, its rule rows and the slot readers) is about
  350 lines; that is the part comptime shrinks. The other 850 are the lexer and numbers (180), the
  expression reader (130), statements, blocks and recovery (145), diagnostics (35 + catalogue), and
  the places where the language is not `key=value` (`.meas`, port lists, `.stim`, `.wcd`, `.data`,
  `.variation`, `.func`): about 280.
- Total after: about **1,700 to 1,750 lines** (engine 1,200, schema and rule rows 510) against
  4,364. The 1,800 lines that print legacy text go to zero, the 775 lines of hand-written checks
  become about 44 rule rows and 130 lines of code.
- Superseded (see "Final position" and section 8): the schedule risk is no longer mixed
  dialects. It is that the 1,097 corpus decks and every PDK are ngspice text and must arrive
  translated before the legacy reader can be deleted.

## 1. Inventory of the language (docs/using/language.md)

| Area | Count | What |
|---|---|---|
| Productions | 6 written | `file`, `statement`, `instance`, `directive`, `setting` (l.50-54), `number` (l.96). Four more signature lines (instance l.187, sources l.280, `.model` l.361, `.meas` l.856) |
| Productions implied by prose | 10 | port list (positional or named), expression, call (positional then keyed), list, pair, statement block, settings block, row (`.data`, `.variation`), sweep clause, range |
| Token kinds | 31 | word, directive, number, string, 6 brackets, comma, `=`, 17 operators, newline, eof (lexer.zig:26-62) |
| Lexical rules | 12 | header; line ends a statement; continuation in `( )` `[ ]`; settings `{ }`; `//`; block brace placement; name characters; numeric node; ground names (3); quoted name; case rule; number form |
| Number tables | 10 prefixes, 12 units, 5 refusals + 1 warning | bare `M`; `meg` `mil` `x`; upper `K U N P`; prefix before `%`; unknown unit; `1F` warns |
| Types | 13 kinds | quantity (12 quantities), real, integer, flag, enum, string, node, probe (7 functions), reference (5 kinds), range, wave, list, pair |
| Directives | 72 (+ the header) | 82 forms, 268 slots; see the groups below |
| Primitives | 14 | 45 slots; 8 distinct port lists |
| Modelled-device port tables | 12 rows | 10 fixed pin lists, subcircuit (declared), positional only (CPL, modules) |
| Modelled-instance keys | 3 | `initial=on\|off`, `probe=`, flag `off` |
| Model families | 60 in 26 rows (+ "a Verilog-A module") | 3 polarity classes: none, `n p`, `npn pnp` |
| Waves | 7 | 46 slots (14 positional, 32 keyed, `pwl` pairs) |
| Ranges | 5 rows | 3 functions and the list; 2 keys (`step`, `n`); 5 use sites with different allowed forms |
| Expression operators | 16 + 2 signs | arithmetic 6, comparison 6, logic 3, `?:` |
| Expression functions | 45 | 29 general, 5 statistics, 11 behavioural; plus probes `v` `i`, words `time` `temper` `hertz` |
| Value forms that stand alone | 7 | `laplace pole table delay poly` (13 slots), `tol(...)` with `lot` `dev` and 3 distributions, `optimize(...)` (6 slots) |
| Measurement functions | 29 | 27 in the table, `at`, `soa_count()`; 8 argument shapes, 32 slots; 15 result kinds; 4 statement keys; 4 signal forms; 6 `lstb()` parts |
| Checks | 11 forms | 8 `.check` kinds in 5 key sets, `.dout`, `.biaschk`, `.stim` (2 forms) |
| Sweep forms | 6 clause rows | axis, `data`, `monte` (3 sub-forms), `optimize`; plus `.step`, `.data`, `.wcd`, `optimize()` |
| Block owners | 8 | `.subckt .lib .if .elseif .else .alter .variation .data`; plus 3 `.variation` parts and the settings block |
| Enum word sets on directive keys | 24 sets, 89 words | method 2, tran_ceiling 2, sampling_method 1, save type 2, save level 4, yes/no 2, drive 2, find 3, lin format 4, mixedmode2port 9, lstb mode 3, fft format 2, window 8, trannoise method 2, dataformat 3, phasenoise method 3, meas kind 15, goal_bound 3, check kind 8, edge 2, stim form 2, simmode 2, relmode 3, appendmodel type 2 |
| Other word sets | 12 | polarity (2 + 2), switch state 2, variation part 3, element kind 26, range function 3, wave 7, sweep call 3, behavioural form 5, probe function 7, lstb part 6, distribution 3, lone words (`last trig all x temp gnd ground`) |
| Retired spellings | 31 dot words | l.1017-1029; lower.zig:134-140 holds 25 of them |
| Diagnostic codes | 41 | 9 lexical, 7 syntax, 20 schema, 5 refusals (one already retired) |

Directives as the guide groups them (72):

| Group | n | Directives |
|---|---|---|
| Models | 1 | `.model` |
| Subcircuits | 1 | `.subckt` |
| Parameters and functions | 2 | `.param .func` |
| Structure | 6 | `.title .global .connect .if .elseif .else` |
| Files | 8 | `.include .lib` (2 forms) `.hdl .verilog .vec .load .save .alter` |
| Options | 1 | `.option` (33 keys) |
| Initial conditions and output | 3 | `.ic .nodeset .probe` |
| DC | 9 | `.op .dc .tf .sens .dcmatch .dcsens .dcxf .dcinc .mc` |
| Small signal | 11 | `.ac .noise .pz .disto .sp .lin .net .stb .lstb` (2 forms) `.acmatch .acxf` |
| Transient | 6 | `.tran .four .fft .trannoise` (2 forms) `.envelope .matex` |
| Periodic steady state | 6 | `.pss` (2 forms) `.pac .pxf .pnoise .ptdnoise .qpss` |
| Harmonic balance | 6 | `.hb` (2 forms) `.hbac .hbxf .hbnoise .hblin .phasenoise` |
| Sweeps and runs | 3 | `.step .data .wcd` |
| Statistics | 1 | `.variation` |
| Measurements | 1 | `.meas` |
| Checks | 4 | `.check` (5 forms) `.dout .biaschk .stim` (2 forms) |
| Reliability | 3 | `.mosra .appendmodel .sample` |

## 2. What `src/frontend/lang/` does today

Stages: `lexer.zig` (tokens) → `parse.zig` (a generic untyped tree, `ast.zig`) → `check.zig`
(`bind` matches items to a `schema.Row` and returns node indices) → one `Lower` function per
directive that prints a legacy card into `Lowerer.out` → the legacy tokenizer, `Parse.zig` and the
reader lex and parse that text again.

Split of the 4,364 code lines, by what each line does (my reading; ±10% per cell):

| File | Code | Lex | Parse | Schema rows | Generic check | Hand checks | Print legacy | Spine, diag |
|---|---|---|---|---|---|---|---|---|
| lang.zig | 48 | | | | | | | 48 |
| lexer.zig | 160 | 160 | | | | | | |
| number.zig | 96 | 82 | | | | | 14 | |
| parse.zig | 335 | | 335 | | | | | |
| ast.zig | 97 | | 97 | | | | | |
| diag.zig | 133 | | | | | | | 133 |
| schema.zig | 158 | | | 158 | | | | |
| check.zig | 128 | | | | 128 | | | |
| lower.zig | 127 | | | | | 27 | 45 | 55 |
| expr.zig | 263 | | | | | 23 | 240 | |
| instance.zig | 264 | | | 30 | | 95 | 139 | |
| behavioural.zig | 179 | | | | | 60 | 119 | |
| wave.zig | 113 | | | 25 | | 35 | 53 | |
| model.zig | 116 | | | 35 | | 35 | 46 | |
| structure.zig | 285 | | | 70 | | 50 | 165 | |
| analyses.zig | 99 | | | 12 | | 25 | 62 | |
| analysis_args.zig | 70 | | | | | 22 | 48 | |
| analyses_dc.zig | 77 | | | 20 | | | 57 | |
| analyses_small.zig | 154 | | | 55 | | 20 | 79 | |
| analyses_time.zig | 102 | | | 42 | | 14 | 46 | |
| analyses_periodic.zig | 227 | | | 62 | | 35 | 130 | |
| sweeps.zig | 305 | | | 30 | | 110 | 165 | |
| stats.zig | 151 | | | 45 | | 35 | 71 | |
| meas.zig | 422 | | | 75 | | 150 | 197 | |
| checks.zig | 255 | | | 70 | | 65 | 120 | |
| **Total** | **4,364** | **242** | **432** | **729** | **128** | **801** | **1,796** | **236** |

So 41% of the folder prints text, 18% is checks written by hand next to the printing, 17% is
table rows, and 24% is the generic machinery (lex, parse, bind, diagnostics, spine).

**What `schema.zig` holds.** `Directive` (72 tags), `Ty` (16 kinds), `Slot {key, ty, q, words,
elem, need}`, `Row {subjects, variadic, keys, open, block, sweeps, lower}`, and `merge`, which
fails the build when a directive has no row or no lowering. That is the right table; it stops one
level too early.

**What the per-area files encode again by hand:**

- Five binders for one shape (positional, then keyed): `check.bind` (check.zig:35), `bindCall`
  (sweeps.zig:112), `split` (behavioural.zig:76), the wave loop (wave.zig:77-92), `keys`/`key`/
  `positional` (meas.zig:322, 510, 517). Four more tables beside the schema, each with its own row
  type: `prims` (instance.zig:42), wave `specs` (wave.zig:42), `sigs` (meas.zig:112), check `forms`
  (checks.zig:69).
- The range is read three times: analyses.zig:46, sweeps.zig:238 (`.step`), sweeps.zig:277 (sweep
  axis). The probe is checked four times: check.zig:109, analysis_args.zig:57, checks.zig:165,
  lower.zig:73.
- 14 slots are typed `.any` because `Ty` cannot say "A or B" and are then checked by hand: `.lib`
  first subject, source value, `distof1/2`, `.lstb vsource`, `.trannoise time`, `.ptdnoise time`,
  `monte runs`, `.data` columns, `.wcd` spec, `.check ref`/`hi_th`/`lo_th`/`nodes`, `.dout`
  nodes/states, `.stim` signal.
- Every "needs", "together" and "refuses" is an `if`: analyses_small.zig:104-107, 150, 177;
  analyses_periodic.zig:116-119, 129-130, 219, 226-227, 254, 279; analyses_time.zig:97-105;
  instance.zig:236, 250, 259; behavioural.zig:30; sweeps.zig:184-185, 196; checks.zig:115-123,
  182-183, 237-238; meas.zig:213-223, 269-273, 288.
- Keys are fetched by position in the slot array (`b.keys[0..5].*` in 15 places) or by a runtime
  string compare (`Bound.get(row, "probe")`, schema.zig:169), and enum words are compared as text
  again (`a.text(bound)[0]`, meas.zig:217; `eql(word, ".hbac")`, analyses_periodic.zig:247).

**What disappears when nothing is printed:**

- All 1,796 printing lines, and with them: `expr.zig`'s re-spelling of each function for three
  legacy parsers (240 lines), every "filler" (`.tran` start 0, `.pss` 256 points, SFFM 90), the
  quoting rules (`'..'`, `{..}`, `par('..')`, with the text patch at meas.zig:311-316), the
  `.option` reordering (structure.zig:298-320), the `.save type=nodeset` default
  (structure.zig:281), the `.dout` `v(n)` rewrite (checks.zig:189).
- The generic tree: `ast.zig` and the node-building half of `parse.zig` (about 330 lines),
  `Bound`, `Lower`, `check.bind`.
- The second lex and parse of every statement, and the hooks the legacy reader grew for lowered
  text: `?@` cards (tokenizer.zig:147-151, Parse.zig:113-114), `letter@name` heads
  (tokenizer.zig:420-423, source_alter.zig:111), and the `?@` resolver in reader_instance.zig
  (about 170 lines outside this folder).
- A class of defects that only a printer can have (section 6, items 2, 5, 11, 12, 13, 20).

## 3. The one-pass design

Stages (compiler-construction step 1): bytes → **token rows** (`lex`) → **typed statement rows**
(`read`), with coded `Diag` rows from both. One grammar read, no tree, no text. The lexer stays a
stage: its rows are 5 B, they are the reader's positions, and statement starts fall out of them.

### (a) The schema as comptime Zig

Slot types. Each is a real type: its decl `slot` describes how to read it, its fields are what is
stored. A field with no default is required; `?T = null` is optional; `Flag = false`.

```zig
pub const Q = enum(u8) { none, voltage, current, time, frequency, resistance, conductance,
                         capacitance, inductance, length, temperature, angle, ratio };
/// A value: nothing, a literal (row of `nums`), a bare name, an expression (row of `exprs`),
/// or a stand-alone call (row of `calls`: optimize, tol, a behavioural form).
pub const Val = packed struct(u32) { tag: enum(u3) { none, num, name, expr, call }, ix: u29 };

pub fn Quantity(comptime q: Q) type { return struct { v: Val, pub const slot: Slot = .{ .value = .{ .q = q } }; }; }
pub const Real = struct { v: Val, pub const slot: Slot = .{ .value = .{ .pct = true } }; };
pub const Int  = struct { v: Val, pub const slot: Slot = .{ .value = .{ .int = true } }; };
pub const Expr = struct { v: Val, pub const slot: Slot = .{ .value = .{} }; };      // no unit check
pub fn Lit(comptime T: type) type { ... }     // T, but a number literal only (`runs`, `.stim`, `tol`)
pub const Flag = bool;
pub const String = struct { at: u32, len: u32, pub const slot: Slot = .string; };   // bytes of `src`
pub const Node = struct { n: Name, pub const slot: Slot = .node; };                 // Name = core.Name, u32
pub fn Ref(comptime kind: RefKind) type { ... }      // { n: Name }; kind is for the elaborator
pub fn Probe(comptime k: enum { v, vi, single, any }) type { ... } // { f: ProbeFn(u8), a: Name, b: Name }
pub fn Range(comptime forms: Forms) type { ... }     // { id: u32 }; Forms = bits lin_step lin_n dec oct list
pub const Wave = struct { id: u32, pub const slot: Slot = .wave; };
pub fn List(comptime T: type) type { ... }           // { start: u32, len: u32 } into `extra`; List1 = at least one
pub fn Pair(comptime A: type, comptime B: type) type { return struct { a: A, b: B }; }
pub fn Either(comptime A: type, comptime B: type) type { return union(enum) { a: A, b: B }; }
pub fn Open(comptime K: type, comptime V: type) type { ... } // the settings no field names: { start, len }
pub fn Call(comptime Args: type) type { ... }        // name(args): Args read by the same `read`, comma-separated
```

Decls a spec may carry: `pos` (the fields filled by position, in order; a `List` there is
variadic), `rules`, `forms`, `body` (`.statements` or `.rows(RowSpec)`), `place`, `sweep = true`,
and for the elaborator `to` (the contract struct) and `map` (key → its field).

Aliases used below: `T F V A R G C L Deg Tc` = `Quantity` of time, frequency, voltage, current,
resistance, conductance, capacitance, inductance, angle, temperature. `Vout = Probe(.v)`,
`Out = Probe(.vi)`, `One = Probe(.single)`. `Grid = Range(dec, oct, lin_n, list)`,
`GridNL` = `Grid` without the list, `Axis = Range(all)`, `StepAxis = Range(lin_step, dec, oct,
list)`, `Times = Range(lin_n, dec, oct, list)`. `Src = Ref(.source)`, `Vsrc = Ref(.vsource)`,
`Mod = Ref(.model)`. To keep the lines short, `?T` stands for `?T = null` and `Flag` for
`Flag = false`.

Fill classes, in the comment after each struct:

- **D** direct: every key maps to one field of the target by a `map` row. After the two things
  no reader can do (fold a `Val` to a number once parameters are known, resolve a name to an MNA
  row once the circuit is built), a generic `plan(comptime Spec)` writes the target with no code
  for that directive. No directive fills a `core.query` struct at read time: those structs hold
  `f64` and MNA rows (query.zig:6-7), and a sweep folds the same row again per point.
- **C** conversion: 3 to 25 lines of the directive's own, for the reason given.
- **E** elaboration: no contract struct; the row is the elaborator's input.

Counts: 28 forms D, 36 C, 18 E.

```zig
// ---- structure, parameters, files ----
pub const Title   = struct { text: String, pub const pos = .{"text"};
                             pub const place: Place = .{ .top_file = true, .top_level = true, .once = true }; };
                    // D → the deck title (core.deck.Deck.title)
pub const Param   = struct { defs: Open(Name, Either(Call(Optimize), Expr)) };            // at least one
                    // E → parameter rows (name, Val), scope = the enclosing block
pub const Func    = struct { def: Open(Call(Formals), Expr) };                             // exactly one
                    // E → function row (name, formals, body)
pub const Model   = struct { name: Name, family: Name, type: ?Polarity, params: Open(Name, Either(Call(Tol), Expr)),
                             pub const pos = .{ "name", "family" }; };
                    // E → Design model row. Rule by the family row (below): type required, its words, level= refused
pub const Subckt  = struct { name: Name, ports: Ports, params: Open(Name, Expr),
                             pub const pos = .{ "name", "ports" }; pub const body = .statements; };   // E → template
pub const Global  = struct { nodes: List1(Node), pub const pos = .{"nodes"}; };                       // E
pub const Connect = struct { a: Node, b: Node, pub const pos = .{ "a", "b" }; };                      // E
pub const If      = struct { cond: Expr, pub const pos = .{"cond"}; pub const body = .statements; };  // E
pub const Elseif  = struct { cond: Expr, pub const pos = .{"cond"}; pub const body = .statements;
                             pub const place: Place = .{ .follows = &.{ .@"if", .elseif } }; };       // E
pub const Else    = struct { pub const body = .statements; pub const place: Place = .{ .follows = &.{ .@"if", .elseif } }; };
pub const Include = struct { file: String, pub const pos = .{"file"}; };   // E; code: a .va/.v extension is refused
pub const Lib     = struct { pub const forms = .{ .first_is_string, LibUse, LibDef }; };
pub const LibUse  = struct { file: String, section: Name, pub const pos = .{ "file", "section" }; };  // E
pub const LibDef  = struct { section: Name, pub const pos = .{"section"}; pub const body = .statements; }; // E
pub const Hdl     = struct { file: String, pub const pos = .{"file"}; };                              // E
pub const Verilog = Hdl;  pub const Vec = Hdl;                                                        // E
pub const Load    = struct { file: ?String };
                    // C → start state rows (Deck.nodeset / ic): the file is read, 1 call
pub const Save    = struct { type: ?enum { ic, nodeset }, file: ?String, level: ?enum { all, top, select, none }, time: ?T };
                    // C → core.deck.SaveOp{file, ic, top_only, time}: two words become two bools (2 lines).
                    //     `select` and `none` have no field: read as `all` today (reader_directives.zig:384-386)
pub const Alter   = struct { pub const body = .statements;
                             pub const place: Place = .{ .top_file = true, .top_level = true, .only_before = &.{.alter} }; };
                    // E → a variant row of kind `alter`
pub const Option  = struct {
    reltol: ?Real, abstol: ?A, vntol: ?V, chgtol: ?Real, gmin: ?G, itl1: ?Int, itl2: ?Int, itl4: ?Int, dv: ?V,
    trtol: ?Real, method: ?enum { trap, gear }, maxord: ?Int, xmu: ?Real, temp: ?Tc, tnom: ?Tc, delmax: ?T,
    tran_ceiling: ?enum { compatibility, duration }, gshunt: ?G, cshunt: ?C, rshunt: ?R, scale: ?Real,
    wnflag: ?Int, seed: ?Int, sampling_method: ?enum { lhs }, runlvl: ?Int, accurate: Flag, fast: Flag,
    em_recovery: ?Real, search: ?String, soa: Flag, maxwarns: ?Int, soalimits: ?String, vpi: ?String,
};                  // C → Plan defaults {tol, temp, method}. 12 keys are D into numerics.Tolerances (reltol abstol
                    //     vntol gmin itl1 itl2 itl4 dv chgtol trtol + temp); the other 21 have 8 different owners
                    //     (Tran defaults, Deck.soa, the source loader, binning, variants, the model card), so the
                    //     `map` row names the owner per key. method + maxord pick one query.Method (3 lines)
pub const Ic      = struct { values: Open(One, V) };       // D → []core.deck.Ic{node, value}
pub const Nodeset = Ic;                                    // D → Deck.nodeset
pub const ProbeD  = struct { probes: List1(Probe(.any)), pub const pos = .{"probes"}; };   // D → Report probes

// ---- DC ----  (every analysis spec also has `pub const sweep = true;`)
pub const Op      = struct { at: ?List1(T) };
                    // C → query.Op{} and one query.Tran{snapshot} per time (fan-out)
pub const Dc      = struct { axes: Open(Ref(.sweepable), Axis) };     // 0 to 2; code rule C1
                    // C → query.Dc: the name becomes SweepTarget (device and parameter, or temp), the range
                    //     start/stop/step or points; second axis the same (dcJob is 20 lines today)
pub const Tf      = struct { out: Out, src: Src };          // D → query.Tf (output_node/neg/branch, input_branch|nodes)
pub const Sens    = struct { out: Vout, freq: ?GridNL };    // D → query.Sens{output_node, output_neg, ac}
pub const Dcmatch = struct { out: Vout };                   // D → query.Dcmatch
pub const Dcsens  = struct { out: Vout, file: ?String, perturbation: ?Real, interval: ?Int, threshold: ?Real,
                             groupbydevice: ?YesNo };
                    // D → query.Dcsens for `out`. The other five have no field: checked and unused
                    //     (Jobs/analysis_small.zig:246-261)
pub const Dcxf    = struct { out: Out, tf: Flag };          // D → query.Dcxf{output_*, tf_only}
pub const Dcinc   = struct {};                              // D → query.Dcinc
pub const Mc      = struct { trials: Int, sigma: ?Real };   // D → query.Mc{n_trials, variation}

// ---- small signal ----
pub const Ac      = struct { freq: Grid };                  // D → query.Ac{sweep}; the row sets land_on_stop
pub const Noise   = struct { out: Vout, src: ?Src, freq: Grid, contributions: Flag };   // D → query.Noise
pub const Pz      = struct { in: ?Vout, out: ?Vout, drive: ?enum { voltage, current }, find: ?query.Pz.Want,
                             pub const rules = .{ together(.{ "in", "out", "drive", "find" }) }; };
                    // C → query.Pz: `drive=voltage` needs the source across `in` for drive_branch (5 lines)
pub const Disto   = struct { freq: GridNL, f2overf1: ?Real };
                    // C → query.Disto, one per plot (3 or 4); drive rows come from the sources' distof keys
pub const Sp      = struct { freq: GridNL, noise: Flag };   // D → query.Sp{sweep, noise}; ports from the sources
pub const Lin     = struct { sparcalc: Flag, noisecalc: Flag, gdcalc: Flag,
                             format: ?enum { touchstone, touchstone2, citi, selem }, filename: ?String,
                             mixedmode2port: ?enum { ss, sd, sc, ds, dd, dc, cs, cd, cc } };
                    // C → query.Sp{lin = Lin{group_delay, noise, touchstone, file, common}} on the deck's .ac grid:
                    //     one word becomes [2]bool and is checked against each port's balance (10 lines)
pub const Net     = struct { out: ?Out, src: Src, rin: ?R, rout: ?R, pub const rules = .{ requires("rout", "out") }; };
                    // C → query.Sp{net = true}: builds the two ports from out and src (analysis_rf.zig:240-287)
pub const Stb     = struct { probe: Vsrc, freq: GridNL };   // D → query.Stb{sweep, probe_p, probe_n, probe_branch}
pub const Lstb    = struct { pub const forms = .{ .value_of = "mode", LstbOne, LstbPair }; };
pub const LstbOne = struct { mode: enum { single }, vsource: Vsrc, localgnd: ?Node, freq: ?GridNL };
pub const LstbPair= struct { mode: enum { diff, comm }, vsource: Pair(Vsrc, Vsrc), localgnd: ?Node, freq: ?GridNL };
                    // C → query.Lstb{mode, probes[2], local_gnd, sweep}: no `freq` takes the deck's .ac grid
pub const Acmatch = struct { out: Vout, threshold: ?Real, file: ?String, interval: ?Int,
                             virtual_sensitivity: ?YesNo, sens_threshold: ?Real };
                    // D → query.Acmatch for `out`; sweep is the deck's .ac; the other five are unused
pub const Acxf    = struct { out: Out, freq: GridNL, tf: Flag };   // D → query.Acxf

// ---- transient ----
pub const Tran    = struct { stop: T, step: T, start: ?T, maxstep: ?T, uic: Flag,
                             pub const map = .{ .stop = "t_stop", .step = "dt_init", .start = "t_start", .maxstep = "dt_max" }; };
                    // D → query.Tran
pub const Four    = struct { outs: List1(Vout), f0: F, nharm: ?Int, pub const pos = .{"outs"}; };
                    // C → one query.Four per output, labelled with the output as written when there are several
pub const Fft     = struct { out: Vout, start: ?T, stop: ?T, np: ?Int, format: ?enum { norm, unorm },
                             window: ?query.Fft.Window, alfa: ?Real, freq: ?F, fmin: ?F, fmax: ?F,
                             pub const pos = .{"out"}; };
                    // C → query.Fft: carries the deck's .tran, np rounds up to a power of two, format is a bool,
                    //     the label is the output as written. `window` is the contract's own enum. freq, fmin, fmax
                    //     are range-checked and unused (analysis_time.zig:158)
pub const Trannoise   = struct { pub const forms = .{ .has = "out", TrannoiseHs, TrannoiseNg }; };
pub const TrannoiseNg = struct { stop: T, step: T };        // D → query.TranNoise{t_stop, dt_init = dt_max = step}
pub const TrannoiseHs = struct { out: Vout, method: ?enum { mc, sde }, seed: ?Int, samples: ?Int, fmin: ?F,
                                 fmax: ?F, scale: ?Real, time: ?Either(T, enum { all }) };
                    // C → query.TranNoise on the deck's .tran: step from fmax, one query per sample (15 lines)
pub const Envelope = struct { period: T, stop: T };         // D → query.Envelope{t_carrier, t_stop}
pub const Matex    = struct { stop: T, step: T };           // D → query.Matex{t_stop, h_output_cap}

// ---- periodic steady state ----
pub const Pss      = struct { pub const forms = .{ .has = "tstab", PssNg, PssShoot }; };
pub const PssShoot = struct { f0: F, points: ?Int, osc: ?One, settle: ?Int,
                              pub const rules = .{ requires("settle", "osc") }; };
                    // C → query.Pss{period = 1/f0, n_samples, osc_node, osc_settle_periods}: one reciprocal
pub const PssNg    = struct { f0: F, tstab: T, osc: One, points: Int, harmonics: Int, sciter: Int,
                              steadycoeff: Real, uic: Flag };
                    // C → query.Pss by ngspice's rules (ngspiceOscillator, analysis_rf.zig:402-426)
pub const Pac      = struct { f0: F, freq: Grid };          // D → query.Pac{f_lo, sweep}; out_node = Deck.output_node
pub const Pxf      = struct { out: ?One, f0: F, freq: Grid };                              // D → query.Pac, tag .pxf
pub const Pnoise   = struct { out: Vout, src: Src, freq: Grid, f0: F, sidebands: ?Int };   // D → query.Pnoise
pub const Ptdnoise = struct { out: Vout, time: Either(T, Times), tdelta: ?T, freq: Grid };
                    // C → one query.Pnoise{strobe} per time
pub const Qpss     = struct { f1: F, f2: F, nharms: ?Either(Int, Pair(Int, Int)) };        // D → query.Qpss{f1, f2, k1, k2}

// ---- harmonic balance ----
pub const Hb       = struct { pub const forms = .{ .has = "tones", HbTones, HbOne }; };
pub const HbOne    = struct { f0: F, harmonics: ?Int, osc: ?One };        // D → query.Hb{f0, n_harmonics, osc_node}
pub const HbTones  = struct { tones: List1(F), nharms: ?List1(Int), intmodmax: ?Int, subharms: ?Int, ss_tone: ?Int,
                              pub const rules = .{ one_of(.at_least, .{ "nharms", "intmodmax" }) }; };
                    // C → query.Hb{f0, extra_tones, extra_harmonics, intmodmax, subharms, phasors}: defaults across
                    //     the lists, ss_tone drops a tone, subharms divides f0 (hbTones, 40 lines today)
pub const Hbac     = struct { freq: GridNL, f0: ?F, harmonics: ?Int, pub const rules = .{ requires("harmonics", "f0") }; };
pub const Hbxf     = struct { out: One, freq: GridNL, f0: ?F, harmonics: ?Int, pub const rules = Hbac.rules; };
pub const Hbnoise  = struct { out: Vout, src: ?Src, freq: GridNL, f0: ?F, harmonics: ?Int, sidebands: ?Int,
                              pub const rules = .{ requires("harmonics", "f0"), requires("sidebands", "harmonics") }; };
                    // C (all three) → query.HbLptv: without f0 the deck's .hb gives the tone and its counts
pub const Hblin    = struct { freq: Grid, noisecalc: Flag, filename: ?String, dataformat: ?enum { ri, ma, db } };
                    // C → query.Hblin: f0 and counts from the deck's .hb, ports from the sources
pub const Phasenoise = struct { out: One, freq: GridNL, f0: ?F, harmonics: ?Int, method: ?query.PhaseNoise.Algorithm,
                                carrierindex: ?Int, pub const rules = .{ requires("harmonics", "f0") }; };
                    // D → query.PhaseNoise{osc_node, sweep, f0, n_harmonics, method, carrier}

// ---- sweeps and runs ----
pub const Step     = struct { axis: Open(Ref(.sweepable), StepAxis) };    // exactly one
                    // C → variant rows of kind `step` (expansion of the range)
pub const Data     = struct { name: Name, columns: List1(Name), pub const pos = .{ "name", "columns" };
                              pub const body = .{ .rows = List1(Expr) }; };   // E; code rule C3 (row width)
pub const Wcd      = struct { specs: List1(WcdSpec), maxiter: ?Int, tol: ?Real, top: ?Int, pub const pos = .{"specs"}; };
                    // C → the worst-case run's rows; WcdSpec is `(name op bound)`, code rule C15
pub const Sweep    = union(enum) { axis: Open(Ref(.sweepable), Axis), data: SweepData, monte: Monte, optimize: SweepOpt };
pub const SweepData= struct { name: Ref(.data), pub const pos = .{"name"}; };
pub const Monte    = struct { n: ?Int, first: ?Int, runs: ?List1(Either(Lit(Int), Pair(Lit(Int), Lit(Int)))),
                              sigma_scale: ?List1(Real), fail: ?Expr, pub const pos = .{"n"};
                              pub const rules = .{ one_of(.exactly, .{ "n", "runs" }), requires("first", "n"),
                                  excludes("runs", .{ "first", "sigma_scale", "fail" }), together(.{ "sigma_scale", "fail" }) }; };
pub const SweepOpt = struct { name: Name, results: List1(Ref(.meas)), model: Mod, pub const pos = .{"name"}; };
pub const Optimize = struct { name: Name, init: Expr, lo: Expr, hi: Expr, step: ?Expr, grid: ?Expr,
                              pub const pos = .{ "name", "init" }; };       // a .param value

// ---- statistics ----
pub const Variation  = struct { pub const body = .{ .parts = .{ .global = ModelSigma, .local = ModelSigma, .element = ElementSigma } }; };
pub const ModelSigma = struct { type: Name, model: Mod, sigmas: Open(Name, Expr), pub const pos = .{ "type", "model" }; };
pub const ElementSigma = struct { kind: ElementKind, sigmas: Open(Name, Expr), pub const pos = .{"kind"}; };
                    // C → query.Variations (labels, starts, params, sigmas) once devices exist. A `%` sigma is the
                    //     literal's unit, kept in `nums`. ElementKind: 14 primitives, 11 kinds, `module`
pub const Tol      = struct { value: Expr, lot: ?Call(Dist), dev: ?Call(Dist), pub const pos = .{"value"}; };
pub const Dist     = struct { x: Lit(Real), pub const pos = .{"x"}; };      // called gauss, unif or limit

// ---- measurements ----
pub const Meas     = struct { kind: MeasKind, def: Open(Name, MeasExpr), goal: ?MeasVal, goal_bound: ?core.GoalBound,
                              weight: ?Real, minval: ?MeasVal, pub const pos = .{"kind"};
                              pub const rules = .{ requires("goal_bound", "goal") }; };
                    // C → core.Measure{analysis, name, func, first, second, expr, cont}: the expression is one of
                    //     three shapes (code rule C4); each of the 8 argument shapes fills MeasureClause in 4 to 8
                    //     lines (about 50 in all, against Parse/measure.zig's 466 for the legacy spelling)
pub const Cross    = struct { sig: Signal, level: Either(MeasVal, Signal), rise: ?Count, fall: ?Count, cross: ?Count,
                              td: ?Either(MeasVal, enum { trig }), from: ?MeasVal, to: ?MeasVal,
                              pub const pos = .{ "sig", "level" };
                              pub const rules = .{ one_of(.at_most, .{ "rise", "fall", "cross" }) }; };
pub const FindAt   = struct { sig: Signal, at: ?MeasVal, when: ?Call(Cross), pub const pos = .{"sig"};
                              pub const rules = .{ excludes("at", .{"when"}) }; };          // find, deriv
pub const Window   = struct { sig: Signal, from: ?MeasVal, to: ?MeasVal, pub const pos = .{"sig"}; };
                    // avg rms integ min max pp min_at max_at em_avg
pub const Err      = struct { a: Column, b: Column, from: ?MeasVal, to: ?MeasVal, ymin: ?MeasVal, ymax: ?MeasVal,
                              pub const pos = .{ "a", "b" }; };                             // err err1 err2 err3
pub const FftFig   = struct { sig: Column, nbharm: ?Int, minfreq: ?MeasVal, maxfreq: ?MeasVal, binsiz: ?Int,
                              pub const pos = .{"sig"}; };                                  // thd snr sndr enob sfdr
pub const Jitter   = struct { sig: Signal, level: MeasVal, rise: ?Count, fall: ?Count, cross: ?Count, td: ?MeasVal,
                              pub const pos = .{ "sig", "level" }; };
pub const Margin   = struct {};                             // the five lstb margins
pub const At       = struct { x: MeasVal, pub const pos = .{"x"}; };
                    // Count = Either(Int, enum { last }). Signal: a probe, lstb(part), a column name, or an
                    // expression of probes. Column: a probe or a name. MeasVal: an expression with no waveform

// ---- checks ----
pub const Check    = struct { pub const forms = .{ .value_of = "kind", CheckSlew, CheckEdgeWin, CheckEdge, CheckDrop, CheckGlobal }; };
pub const Levels   = .{ "hi", "lo", "hi_th", "lo_th" };     // Threshold = Either(Quantity(.ratio), V)
pub const CheckSlew= struct { kind: enum { rise, fall, slew }, min: T, max: T, nodes: List1(NodeOrProbe),
                              hi: ?V, lo: ?V, hi_th: ?Threshold, lo_th: ?Threshold,
                              pub const pos = .{"kind"}; pub const rules = .{ together(Levels) }; };
pub const CheckEdgeWin = struct { kind: enum { setup, hold }, ref: NodeOrProbe, ref_edge: Edge, limit: T, edge: Edge,
                              nodes: List1(NodeOrProbe), hi: ?V, lo: ?V, hi_th: ?Threshold, lo_th: ?Threshold,
                              pub const pos = .{"kind"}; pub const rules = .{ together(Levels) }; };
pub const CheckEdge= struct { kind: enum { edge }, ref: NodeOrProbe, ref_edge: Edge, min: T, max: T, edge: Edge,
                              nodes: List1(NodeOrProbe), hi: ?V, lo: ?V, hi_th: ?Threshold, lo_th: ?Threshold,
                              pub const pos = .{"kind"}; pub const rules = .{ together(Levels) }; };
pub const CheckDrop= struct { kind: enum { irdrop }, level: V, duration: T, nodes: List1(NodeOrProbe), pub const pos = .{"kind"}; };
pub const CheckGlobal = struct { kind: enum { global_level }, hi: V, lo: V, hi_th: Threshold, lo_th: Threshold,
                              pub const pos = .{"kind"}; };
                    // C (all five) → core.Measure{func = check_slew | check_forbid | check_require | check_level,
                    //     check = core.Check{lo, hi, min, max, dur, edge, ref_edge}}, one per node; global_level
                    //     is the default the later checks read
pub const Dout     = struct { nodes: List1(NodeOrProbe), vth: ?V, vlo: ?V, vhi: ?V, states: List1(StateRow),
                              pub const rules = .{ excludes("vth", .{ "vlo", "vhi" }), together(.{ "vlo", "vhi" }) }; };
                    // C → core.Measure{func = dout, check.expect} per node; code rule C3 (row width)
pub const Biaschk  = struct { expr: Signal, max: ?Expr, min: ?Expr, tstart: ?T, tstop: ?T, pub const pos = .{"expr"}; };
                    // C → core.Measure{func = check_level}
pub const Stim     = struct { pub const forms = .{ .value_of = "form", StimPwl, StimData }; };
pub const StimPwl  = struct { form: enum { pwl }, signals: List1(StimSignal), file: ?String, from: ?Lit(T), to: ?Lit(T),
                              npoints: ?Lit(Int), times: ?List1(Lit(T)), indepout: Flag, pub const pos = .{ "form", "signals" };
                              pub const rules = .{ excludes("times", .{ "from", "to", "npoints" }) }; };
pub const StimData = struct { form: enum { data }, table: Name, signals: List1(StimSignal), file: ?String, from: ?Lit(T),
                              to: ?Lit(T), npoints: ?Lit(Int), times: ?List1(Lit(T)), indepout: Flag,
                              pub const pos = .{ "form", "signals" }; pub const rules = StimPwl.rules; };
                    // C → core.deck.Stim{data, file, dataname, signals, nodes, times, from, to, npoints, indepout}:
                    //     each signal is a `find` measure; code rule C14 reads the three signal shapes

// ---- reliability ----
pub const Mosra    = struct { reltotaltime: T, relstarttime: ?T, relstep: ?T, simmode: ?enum { aged, degradation },
                              relmode: ?enum { both, hci, bti }, agingstart: ?T, agingstop: ?T, hcithreshold: ?V,
                              nbtithreshold: ?V, degf: ?V };
                    // C → core.deck.Mosra: three keys become rel_times, two words become three bools; the
                    //     per-device columns come from the circuit
pub const Appendmodel = struct { from: Mod, to: Mod, type: enum { nmos, pmos } };           // E → binding rows
pub const Sample   = struct { fs: F, tol: ?Real, numf: ?Int, maxfld: ?Int, beta: ?Real };
                    // D → query.NoiseSample{fs, max_fold, beta}; tol and numf are unused (reader_directives.zig:253)

// ---- the table: a directive with no spec, or two, does not compile ----
pub const specs = std.EnumArray(Directive, type) ...   // or: `Directive` derived from this struct's decl names
```

Primitives, waves and forms use the same vocabulary and the same reader (never instantiated for
instances: section (d)):

```zig
pub const Resistor  = struct { r: R, tc1: ?Real, tc2: ?Real, m: ?Real, pub const ports = .{ "p", "n" };
                               pub const principal = "r"; pub const open = true; };
pub const Capacitor = struct { c: ?C, ic: ?V, m: ?Real, q: ?Expr, pub const ports = .{ "p", "n" }; pub const principal = "c";
                               pub const open = true; pub const rules = .{ one_of(.exactly, .{ "c", "q" }) }; };
pub const Inductor  = struct { l: L, ic: ?A, m: ?Real, pub const ports = .{ "p", "n" }; pub const principal = "l"; pub const open = true; };
pub const Mutual    = struct { k: Real, inductors: Pair(Ref(.inductor), Ref(.inductor)), pub const ports = .{}; pub const principal = "k"; };
pub const Vsource   = struct { dc: ?V, wave: ?Wave, ac: ?V, acphase: ?Deg, port: ?Int, z0: ?R,
                               distof1: ?Either(Real, Pair(Real, Deg)), distof2: ?Either(Real, Pair(Real, Deg)),
                               pub const ports = .{ "p", "n" }; pub const pos = .{ "dc", "wave" };
                               pub const rules = .{ requires("acphase", "ac"), requires("z0", "port") }; };
pub const Isource   = struct { dc: ?A, wave: ?Wave, ac: ?A, acphase: ?Deg, m: ?Real, distof1: ..., distof2: ...,
                               pub const ports = .{ "p", "n" }; pub const pos = .{ "dc", "wave" };
                               pub const rules = .{ requires("acphase", "ac") }; };
pub const Vcvs      = struct { gain: Real, pub const ports = .{ "p", "n", "cp", "cn" }; pub const principal = "gain"; };
pub const Vccs      = struct { gm: G, m: ?Real, pub const ports = .{ "p", "n", "cp", "cn" }; pub const principal = "gm"; };
pub const Cccs      = struct { gain: Real, probe: Vsrc, pub const ports = .{ "p", "n" }; pub const principal = "gain"; };
pub const Ccvs      = struct { r: R, probe: Vsrc, pub const ports = .{ "p", "n" }; pub const principal = "r"; };
pub const Bsource   = struct { v: ?Either(Form, Behav), i: ?Either(Form, Behav), pub const ports = .{ "p", "n" };
                               pub const open = true; pub const rules = .{ one_of(.exactly, .{ "v", "i" }) }; };
pub const Tline     = struct { z0: R, td: ?T, f: ?F, nl: ?Real, pub const ports = .{ "a1", "b1", "a2", "b2" };
                               pub const rules = .{ one_of(.exactly, .{ "td", "f" }), requires("nl", "f") }; };
pub const Sparam    = struct { pub const ports = .any; pub const open = true; };
pub const Wline     = struct { pub const ports = .any; pub const open = true; };

pub const Pulse = struct { v1: Expr, v2: Expr, td: ?T, tr: ?T, tf: ?T, pw: ?T, per: ?T, phase: ?Deg, pub const pos = .{ "v1", "v2" }; };
pub const Sin   = struct { vo: Expr, va: Expr, freq: ?F, td: ?T, theta: ?Real, phase: ?Deg, pub const pos = .{ "vo", "va" }; };
pub const Exp   = struct { v1: Expr, v2: Expr, td1: ?T, tau1: ?T, td2: ?T, tau2: ?T, pub const pos = .{ "v1", "v2" }; };
pub const Pwl   = struct { points: List1(Pair(T, Expr)), r: ?T, td: ?T, pub const pos = .{"points"}; };
pub const Sffm  = struct { vo: Expr, va: Expr, fm: ?F, mdi: ?Real, fc: ?F, td: ?T, phasem: ?Deg, phasec: ?Deg, pub const pos = .{ "vo", "va" };
                           pub const rules = .{ requires(.{ "mdi", "fc", "td", "phasem", "phasec" }, "fm") }; };
pub const Am    = struct { va: Expr, vo: Real, fm: ?F, fc: ?F, td: ?T, phasec: ?Deg, phasem: ?Deg, off: ?Expr, pub const pos = .{ "va", "vo" }; };
pub const Pat   = struct { vhi: Expr, vlo: Expr, td: T, tr: T, tf: T, tsample: T, data: String, pub const pos = .{ "vhi", "vlo" }; };
                  // the positional values take the source's quantity (V on a vsource, A on an isource): the wave
                  // reader passes it down, which also closes defect 9 of section 6

pub const RangeCall = struct { start: Expr, stop: Expr, step: ?Expr, n: ?Int, pub const pos = .{ "start", "stop" }; };
                  // called lin, dec or oct; the slot's Forms bits say which of step and n the site takes
pub const Laplace = struct { ctl: Vout, num: List1(Expr), den: List1(Expr), pub const pos = .{"ctl"}; };
pub const Pole    = struct { ctl: Vout, gain: Expr, zeros: ?List(Pair(Expr, Expr)), poles: ?List(Pair(Expr, Expr)), pub const pos = .{ "ctl", "gain" }; };
pub const Table   = struct { x: Behav, points: List1(Pair(Expr, Expr)), pub const pos = .{ "x", "points" }; };
pub const Delay   = struct { ctl: Vout, td: T, pub const pos = .{"ctl"}; };
pub const Poly    = struct { controls: Either(List1(Vout), List1(Probe(.i))), coeffs: List1(Expr), pub const pos = .{"controls"}; };
```

The family table belongs to the device module's catalog (family name, polarity, pin names,
parameters). The reader needs two columns of it, name and polarity class, for the one rule it
checks: 60 rows.

Schema size: about 210 lines for the 82 directive forms, 60 for the slot types, 30 for the
primitives, 30 for waves, ranges and sweep calls, 30 for the measurement shapes and their kind
table, 10 for the forms, 12 for variation rows and element kinds, 20 for the family rows (if not
read from the catalog), 15 for the 45 function rows and the precedence rows, 6 for the retired
words: **about 425 lines**, plus the 85-line diagnostic catalogue.

### (b) Rules a struct cannot say

A struct of typed fields says: the key set is closed, which keys are required, each key's type,
unit and word set, list lengths (`List1`, `Pair`), "A or B" (`Either`), and which range forms and
probe forms a slot takes (type parameters). The guide's remaining rules:

**As rows: 44.**

| # | Kind | Where | Rule | Guide |
|---|---|---|---|---|
| 1-2 | requires | vsource, isource | `acphase` needs `ac` | l.292 |
| 3 | requires | vsource | `z0` needs `port` | l.292 |
| 4 | requires | tline | `nl` needs `f` | l.261 |
| 5 | requires | `.net` | `rout` needs `out` | l.652 |
| 6 | requires | `.pss` | `settle` needs `osc` | l.709-710 |
| 7-9 | requires | `.hbac .hbxf .hbnoise` | `harmonics` needs `f0` | l.743 |
| 10 | requires | `.hbnoise` | `sidebands` needs `harmonics` | l.743-744 |
| 11 | requires | `.phasenoise` | `harmonics` needs `f0` | l.743 |
| 12 | requires | `.meas` | `goal_bound` needs `goal` | l.896 |
| 13 | requires | `sffm` | a key after `fm` needs `fm` | l.318 |
| 14 | requires | `monte` | `first` needs the count | l.797 |
| 15 | excludes | `monte` | `runs` refuses the count, `first`, `sigma_scale`, `fail` | l.796-797 |
| 16 | excludes | `.dout` | `vth` or (`vlo`, `vhi`) | l.926 |
| 17 | excludes | `.stim` | `times` or (`from`, `to`, `npoints`) | l.928 |
| 18 | excludes | `find`, `deriv` | `at` or `when` | l.873-875 |
| 19 | together | `.pz` | `in`, `out`, `drive`, `find` | l.649 |
| 20 | together | `monte` | `sigma_scale`, `fail` | l.795 |
| 21 | together | `.dout` | `vlo`, `vhi` | l.926 |
| 22 | together | `.check` (6 kinds) | `hi`, `lo`, `hi_th`, `lo_th` | l.921-923 |
| 23 | one_of | bsource | exactly one of `v`, `i` | l.260 |
| 24 | one_of | capacitor | exactly one of `c`, `q` | l.251 |
| 25 | one_of | tline | exactly one of `td`, `f` | l.261 |
| 26 | one_of | `monte` | exactly one of the count, `runs` | l.768-769 |
| 27 | one_of | `.hb` tones | at least one of `nharms`, `intmodmax` | l.747 |
| 28 | one_of | `cross` | at most one of `rise`, `fall`, `cross` | l.871 |
| 29 | one_of | `deriv` | exactly one of `at`, `when` | l.875 |
| 30 | form | `.lib` | a string first: read a section; a word and a block: define one | l.490-491 |
| 31 | form | `.trannoise` | `out` given: the HSPICE keys; else `stop`, `step` | l.678, 683 |
| 32 | form | `.pss` | `tstab` given: ngspice's keys, all required | l.710-712 |
| 33 | form | `.hb` | `tones` given: multitone keys; refuses `f0`, `harmonics`, `osc` | l.747-748 |
| 34 | form | `.check` | the kind word picks one of 5 key sets | l.921-925 |
| 35 | form | `.stim` | `data` requires `table`, `pwl` refuses it | l.928 |
| 36 | form | `.lstb` | `single`: one source; `diff`, `comm`: two | l.650-651 |
| 37 | form | sweep clause | `key=`: an axis; else the call `data`, `monte`, `optimize` | l.766-771 |
| 38 | place | `.title` | top file, top level, once | l.465 |
| 39 | place | `.alter` | top file, top level, only `.alter` after it | l.497 |
| 40-41 | place | `.elseif`, `.else` | follows `.if` or `.elseif` | l.468 |
| 42 | place | sweep clause | analyses only (`sweep = true` on 38 specs) | l.795 |
| 43 | context | measurement function × result kind | FFT figures: `fft`; `em_avg`: `tran`; `jitter`: `tran`, `trannoise`; margins: `lstb`; bare `find`: `dcmatch`, `lstb`, `op` | l.874-881 |
| 44 | context | family × polarity (60 rows) | `type` required where the family has one, its two words; `level=` refused | l.364-367 |

A form is a separate struct per form (rows 30 to 37 pick among 21 structs), so each form's
required keys are again plain fields. A key of the other form reports the row's code, not
"unknown key". Rows 17, 24 and 25 are in the guide and unchecked today; row 4 too.

**As code: 17 rules, about 130 lines, each because a row cannot hold it.**

| # | Rule | Why code | Lines |
|---|---|---|---|
| C1 | `.dc` takes no axis only when its sweep is `data()` or `monte()`; else 1 or 2 (l.613-615) | relates a count to another clause's variant | 4 |
| C2 | `sigma_scale`, `fail` only on `.tran`, `.ac`, a `.dc` with an axis (l.795-796) | reads the enclosing directive and C1's count | 3 |
| C3 | a `.data` row has one value per column; a `.dout` state row one state per node | equal lengths of two lists of one statement | 6 |
| C4 | `.meas`: one function, a `cross` difference, or arithmetic; a function inside arithmetic is refused; `min`/`max` of one signal is the measurement, of two values the expression function | three grammars in one slot, chosen by lookahead | 30 |
| C5 | a difference: not `at` on both sides; `td=trig` only on the first | a role given by the side of `-` | 5 |
| C6 | `goal`, `weight`, `minval` refused after `find(column)` and the margins (l.896-897) | depends on the form C4 chose | 3 |
| C7 | a level, `at`, `from`, `to`, `td` read no waveform; `err` and FFT signals are probes or columns | a mode of the expression reader, set by the slot | 5 |
| C8 | `v()`, `i()`, `time`, `temper`, `hertz` and the 11 behavioural functions only in a behavioural value | the same mode | 4 |
| C9 | a parameter keeps its literal's unit: `.param vdd = 1.8V`, then `stop=vdd` is an error | state across statements (a byte per name) | 8 |
| C10 | two instances of one block may not share a name | set membership across statements | 8 |
| C11 | a port list is all positional or all named; a primitive's port count | two shapes of one list | 10 |
| C12 | a quoted name's characters | a byte scan | 3 |
| C13 | `.include` of a Verilog or Verilog-A extension | a path test (`source.foreignKindForPath`) | 2 |
| C14 | a `.stim` signal is a probe, `name=signal`, or `(signal, p, n)`; an expression needs a name; a PWL name starts with `v` or `i` | three shapes and a first letter | 12 |
| C15 | a `.wcd` spec is `(measure op bound)` | a relation read as a triple | 8 |
| C16 | a bare value is the principal key; both is a repeat; a wave goes to `wave`, not `dc` | which positional slot accepts the token | 5 |
| C17 | numbers: bare `M`, `meg mil x K U N P`, a prefix before `%`, `1F`, a lone letter is the prefix | lexical, in the number reader | 15 |

Left to the elaborator, as the guide says (l.1040-1042): a master, node or source exists; an
instance parameter is one its device declares; a subcircuit's port names; named ports of a
modelled device against the catalog's pin list; `probe=` and `initial=` only on a switch; a
frequency list ascends; 32 subcircuit levels.

### (c) The engine

```zig
/// One file's rows. Borrows `src`; everything else is in `arena`.
pub const File = struct {
    src: []const u8,
    stmts: std.MultiArrayList(Stmt).Slice,       // pre-order; a block is the rows up to `end`
    insts: std.MultiArrayList(Inst).Slice,
    nets: []const Name, port_names: []const Name,
    settings: std.MultiArrayList(Setting).Slice, // key: Name, val: Val
    nums: std.MultiArrayList(Num).Slice,         // value: f64, unit: u8
    exprs: std.MultiArrayList(ExprRow).Slice,    // start: u32, len: u16, flags: u8
    ops: std.MultiArrayList(expr_ops.Op).Slice,  // the postfix tape the legacy reader already emits
    extra: []const u32,                          // lists, pairs, wave and range rows
    rows: Rows,                                  // one []Spec per directive form, built from `specs`
    diags: []const Diag,
};

pub fn read(gpa: Allocator, arena: Allocator, src: []const u8, names: *core.InternPool) Allocator.Error!File;

const Reader = struct {
    src: []const u8, tags: []const Tag, starts: []const u32, pos: u32 = 0,
    nest: u32 = 0,            // open ( [ and settings {: newlines are blanks
    depth: u32 = 0,           // capped at depth_max = 256
    block: Body = .statements, // how a line of the current block is read
    mode: Mode = .value,      // what an expression may read: .value, .behavioural, .signal, .meas_value
    units: []u8,              // by Name: the unit a same-file .param literal carried (C9)
    out: *Tables, diags: *Diags, names: *core.InternPool,

    fn statements(r: *Reader, open: ?u32) Error!void {
        while (true) {
            r.skipNewlines();
            switch (r.tag()) {
                .eof => { if (open) |o| try r.diag(.unclosed, o); return; },
                .r_brace => { r.pos += 1; if (open == null) try r.diag(.stray_close, r.pos - 1) else return r.lineEnd(); },
                else => r.statement() catch |e| switch (e) {
                    error.Syntax => r.skipLine(),          // nest = 0, to the line's end, go on
                    error.OutOfMemory => return e,
                },
            }
        }
    }

    fn statement(r: *Reader) Error!void {
        const at = r.pos;
        switch (r.block) {                                  // a row is a row because of its block,
            .rows => |Row| return r.row(Row),               // not because of its first token
            .parts => return r.part(),
            .statements => {},
        }
        if (r.tag() != .directive) return r.instance();
        const d = directives.get(r.text()[1..]) orelse
            return r.fail(if (retired.has(r.text()[1..])) .retired else .unknown_directive, at);
        r.pos += 1;
        switch (d) { inline else => |tag| try r.directive(tag, specs.get(tag)) }   // one body per directive
    }

    /// Fills one `S` from positional subjects, `key=value` settings and flags up to `end`.
    fn fill(r: *Reader, comptime S: type, end: End) Error!S {
        const info = comptime Info.of(S);     // StaticStringMap(u8) of keys, `pos` order, required and flag sets
        var row: S = info.empty;
        var seen: info.Set = .empty;
        var subject: u8 = 0;
        while (!r.at(end)) {
            if (end == .paren) _ = r.eat(.comma);
            if (r.tag() == .word and r.tagAt(1) == .equal) {
                const k = info.keys.get(r.text()) orelse { try r.open(S, &row); continue; };
                if (seen.contains(k)) try r.diag(.repeated_key, r.pos);
                r.pos += 2;
                inline for (info.names, info.types, 0..) |name, F, i| if (i == k) { @field(row, name) = try r.slot(F); };
                seen.insert(k);
            } else if (r.tag() == .word and info.flags.get(r.text()) != null) {
                ...set the flag, repeat check...
            } else if (info.sweep and r.isBareWord("sweep")) {
                r.pos += 1; try r.sweep(S);
            } else {
                // the next `pos` field whose type accepts this token: a wave call only a Wave, a string only a String
                subject = try r.subject(S, &row, &seen, subject);
            }
        }
        try r.finish(S, &row, seen);   // each required field unseen: missing_key; then S.rules against `seen`
        return row;
    }

    fn slot(r: *Reader, comptime F: type) Error!F {
        if (@typeInfo(F) == .optional) return try r.slot(@typeInfo(F).optional.child);
        if (@typeInfo(F) == .@"enum") return r.word(F);            // stringToEnum: a comptime map
        return switch (comptime F.slot) {
            .value => |v| .{ .v = try r.value(v) },                 // expression; a literal's unit and fraction checked
            .string => r.string(), .node, .ref => r.name(F), .probe => |k| r.probe(F, k),
            .range => |forms| r.range(F, forms), .wave => r.wave(), .list => r.list(F), .pair => r.pair(F),
            .either => r.either(F), .call => r.call(F),             // name(...) read by fill(F.Args, .paren)
            .open => comptime unreachable,                          // collected by fill
        };
    }
};
```

Functions and honest sizes:

| Part | Functions | Lines |
|---|---|---|
| Lexer | `Tag` 33, byte class tables 20, `lex` 45, `tokenEnd` 25, name helpers 7 | 130 |
| Numbers | `read` 40, prefix, unit and quantity tables 10 | 50 |
| Diagnostics | `Diag`, `add`, `render`, `lineCol`, `hasError` | 35 (+ 85 of catalogue) |
| Statements | cursor (`tag`, `text`, `eat`, `expect`, `fail`, `skipLine`) 30, `header` 8, `statements` 35, `statement` and `directive` 30, block and settings brace 20, placement rows 16, `lineEnd` 6 | 145 |
| Generic fill | `Info.of` 25, `fill` 50, `finish` (required, 4 rule kinds) 30, `form` 20, `open` 15, `subject` 10 | 150 |
| Slots | `slot` 20, `value` (units, fraction, parameter unit) 30, `word` 8, `string` 5, `name` (quoted names, intern, ground) 15, `probe` 20, `list` 12, `pair` 8, `either` 15, `lit` 6, `range` 20, `wave` 15; list encoding into `extra` 25 | 200 |
| Expressions | `expr` (ternary) 10, `binary` 15, `unary` and `**` 15, `primary` 20, `call` (45-row function map, arity, probes, `.func` calls) 30, literal shortcut and tape append 12, mode checks 10, tables 18 | 130 |
| Sweep clause | axis or call, C2 | 20 |
| `.meas` | `measExpr` 20, `isMeasCall` (the `min`/`max` lookahead) 8, difference roles 10, `signal` 15, C6 and the kind table 12 | 65 |
| Instances | head and master 30, port list 15, open settings and flags 12, duplicate names 8 | 65 |
| Other specials | model polarity 20, `.param` and units 20, `.func` 12, `.data` rows 10, `.variation` parts 20, `.wcd` spec 10, `.stim` signal 15, `.dout` states 6, `.include` 3, `.subckt` 5 | 121 |
| Tables and entry | `File`, `Rows` built from `specs`, append, `read`, `detect` | 65 |
| Echoed text | the spelling a report prints (`fail=`, a `.wcd` bound, an output's label), one writer over tokens | 25 |
| **Engine** | | **about 1,200** |

Points the sketch settles:

- **Tokens** stay `{tag: u8, start: u32}`, 5 B, the end re-lexed (rule 1). The reader asks each
  word's text once, so the re-lex is one extra scan per word; widen the row only on a measurement.
- **Statement splitter**: a statement ends at a newline while `nest == 0`. `{` after a block
  owner's items opens a statement block and must end its line; on any other statement it opens a
  settings block (`nest += 1`). The block's `body` says how its lines are read, which removes the
  guess "a line not starting with a directive or `name (` is a row" (section 6, item 19).
- **Positional subjects and principal values** are one mechanism: `pos` fields in order, each
  taking the token only if its type accepts it. That gives `R1 (a b) resistor 1k`, `vsource 1.8V`,
  `vsource dc=0 pulse(...)`, `.four v(a) v(b) f0=`, `.lib "f" tt` with no special case.
- **Lists, pairs, ranges, waves, sweep calls, measurement functions, behavioural forms, `tol`,
  `optimize`** are all `fill(Args, .paren)`: commas between arguments, positional before keyed
  (E2005). A range's `Forms` bits refuse `step=` or `n=` at that site.
- **Expressions** go straight to the existing postfix tape (`Parse/expr_ops.zig` `Op`), with one
  meaning per function: `x**y` and `pow` are `Fn.pow`, `pwr` is `Fn.bpwr`, `idiv` is `Code.idiv`,
  `%` is `Code.mod`. A lone literal or name makes no tape row. The 240 lines that choose a legacy
  spelling per context are gone. What is left open is the behavioural tape: models/bsource.va has
  no opcode for C's `pow`, `int`, `sqr` or `mod` (its header lists 0 to 49), and
  `expr_ops.bsourceFn` maps `pow` to |x|^y. Either the tape gains those four opcodes or the
  B-source compiler emits today's parity select as ops (about 25 lines there). That belongs to the
  elaborator study, and it decides numbers.
- **Diagnostics**: every problem is a row `{code, at, len}`; a statement that fails is skipped to
  its line's end and the next is read; rows come out in source order by construction (two sorted
  runs, lexer and reader, merged once; no sort). `render(src, path, rows)` gives
  `path:line:col: E3006: title: subject`. The 41 codes keep their numbers.

**Does it fit in 300 lines? No.** The honest engine is about 1,200. What comptime buys is that
82 directive forms, 14 primitives, 7 waves, 8 measurement shapes and 5 forms share 350 lines
(`fill`, `finish`, `form`, the slot readers) and add zero lines each. The reasons for the rest:

1. A lexer and a number reader are 180 lines whatever the grammar (tables already).
2. Expressions are a precedence grammar, not a table: 130.
3. "Every problem, not only the first" needs statement recovery, block bookkeeping and placement:
   145.
4. Thirteen slot types at 10 to 30 lines each: 200. Each is real work (a probe is a call with one
   or two names and four accepted shapes).
5. The language is not `key=value` in seven places: `.meas` expressions, port lists, `.stim`
   signals, `.wcd` specs, `.data` rows, `.variation` parts, `.func` heads: about 250.

A 300-line reader exists only for a language without 2 and 5 and with one diagnostic per file.

### (d) The typed statement rows the elaborator receives

All ids are `u32` with `maxInt` as none; all tables are SoA unless noted.

| Table | Row | Width | Notes |
|---|---|---|---|
| `stmts` | `tag: Kind(u8)`, `at: u32`, `row: u32`, `end: u32` | 13 B | `Kind` is `instance` or one tag per directive form. Pre-order: a block owner's body is `stmts[i + 1 .. end]`. An `.if` chain is consecutive `if`, `elseif`, `else` rows of one level |
| `insts` | `name: Name`, `master: Master(u32)`, `ports: u32`, `n_ports: u8`, `named: bool`, `settings: u32`, `n_settings: u16`, `at: u32` | 20 B | `Master` is a primitive tag (top bit set) or the interned master name. One table for every instance: this is the hot table |
| `nets` / `port_names` | `Name` | 4 B | `port_names` rows exist only for a named list; the elaborator orders them by the catalog's pin names with `Name == Name` |
| `settings` | `key: Name`, `val: Val` | 8 B | instance, model and subcircuit parameters, `.param`, flags (`val = .none`). A primitive's keys are checked against its spec at read time and stored here like any other, so the device module reads one shape |
| `models` | `name: Name`, `family: Name`, `polarity: enum(u2) { none, n, p }`, `settings: u32`, `n_settings: u16` | 15 B | `npn`/`pnp` fold to `n`/`p` by the family's class. A `tol(...)` value is a `calls` row |
| `subckts` | `name: Name`, `ports: u32`, `n_ports: u16`, `params: u32`, `n_params: u16`, `stmt: u32` | 20 B | the template's body is the block of `stmts[stmt]` |
| `params` | `name: Name`, `val: Val`, `stmt: u32` | 12 B | scope is the block that holds `stmt`. `optimize(...)` is `Val.call` |
| `funcs` | `name: Name`, `formals: u32`, `n_formals: u8`, `body: Val` | 13 B | |
| `nums` | `value: f64`, `unit: u8` | 9 B | the unit stays: a `%` sigma, threshold and tolerance are relative because of it |
| `exprs` | `start: u32`, `len: u16`, `flags: packed(u8) { reads_circuit, reads_result }` | 7 B | into `ops` |
| `ops` | `code: u8`, `a: u32`, `b: u32` (`expr_ops.Op`) | 9 B | names are `Name`s, not text slices |
| `waves` | `shape: u8`, `args: u32` into `extra` | 5 B | one `Val` per slot in the catalog's order, `.none` where omitted; `pwl` is a pair list |
| `ranges` | `form: u8`, `start: Val`, `stop: Val`, `by: Val`, or a list span | 13 B | |
| `extra` | `u32` | | lists as `{start, len}`; `Pair` two words, `Probe` three |
| Directive rows | the filled spec struct, one `[]Spec` per form, AoS | 4 to 140 B | cold: tens of rows per deck. Analysis forms also carry `sweep: u32` into a `sweeps` table (`union` tag `u8` + row) |
| Conditions | `If`, `Elseif` rows hold `cond: Val`; `Else` holds nothing | 4 B | |
| `diags` | `code: u16`, `at: u32`, `len: u16` | 8 B | |

Comptime asserts pin `@sizeOf(Val) == 4`, `@sizeOf(Kind) == 1`, and each hot row's width.

The same rows must come out of the legacy reader for a legacy file (a letter gives the primitive
or the kind, a positional card gives the same directive struct), because the guide lets either
dialect include the other (l.36-40). That adapter is the other study's; this row set is its target.

### (e) Speed and memory

- **String compares that become comptime maps**: directive word → form (72), one key map per spec
  (built from `field_names`), every enum word (`stringToEnum`), primitives (14), waves (7), range
  functions (3), probes (7), expression functions (45), measurement functions (29), families (60),
  units (12), element kinds (26), retired words (31). Today the same lookups are linear
  `mem.eql` loops per setting (check.zig:147-150), per key fetch (schema.zig:169-172) and per word
  (check.zig:99-101, meas.zig:527-530), and a directive's text is compared again inside its
  lowering (analyses_periodic.zig:247-248, structure.zig:214-216). `std.StaticStringMap` buckets
  by length and compares; for at most 72 keys that is two or three compares. A hand-made perfect
  hash is not worth writing: directive lines are tens per deck.
- **Interned**: instance names, nets, masters, parameter and model names, open keys, measurement
  names, as they are read, case-folded, into `core.InternPool`; ids in insertion order. `0`, `gnd`,
  `ground` intern to net 0. The catalog's pin names and the reserved words are interned first, in
  enum order, so a pin is a constant `Name`. Spec keys, directive words, enum words and function
  names are never interned: they resolve to a field index or a tag at the token. After the reader
  no stage compares text.
- **SoA**: tokens, `stmts`, `insts`, `settings`, `nums`, `ops`, `diags`. Directive rows are AoS:
  each is read whole, once.
- **Memory**: tokens are scratch, about 1.25 B per source byte, freed on return. An instance with
  four ports and three parameters is 20 + 16 + 24 = 60 B, against two generic tree nodes per token
  today plus the lowered text plus the legacy reader's rows.
- **Threads**: the lexer has no state across a newline (a string ends on its line, a comment at the
  line's end), so lexing can split at any newline and the token runs concatenate. Reading can split
  at statement starts once a prefix sum of bracket depth is known, with a sequential fallback when
  any chunk reports an error (recovery resets `nest`), and interned ids must then be remapped in
  order to stay deterministic. **Verdict: not now.** A file in this language is a hand-written
  deck of kilobytes; the megabytes arrive through `.lib` and `.include` of legacy files, which this
  reader does not read. The newline split is the first step if generated `.espice` netlists appear.
- **SIMD byte classification**: not worth it for the same reason. `std.mem.indexOfScalarPos`
  already vectorizes the two long scans (to a quote, to a newline). Revisit when a profile of a
  real deck shows the lexer above a few percent; no speed claim is made here.

## 4. Size table (all figures estimates)

| | Now | After | Reason for what remains |
|---|---|---|---|
| Lexer and numbers | 242 | 180 | kept nearly as is; `writeLegacy` and the legacy-operator text go |
| Generic tree and parser | 432 | 0 | replaced by direct fill |
| Statements, blocks, recovery | (in parse.zig) | 145 | every problem reported, blocks, placement rows |
| Generic check / fill and rules | 128 | 150 | one binder instead of five |
| Slot readers, list encoding | (in area files) | 200 | 13 types |
| Expression reader | (75 parse + 263 print) | 130 | precedence grammar, emits the tape |
| `.meas`, instances, other specials, sweep | 801 of hand checks | 271 | the seven non-regular places and 17 code rules |
| Diagnostics | 133 | 120 | 41 catalogue rows |
| Spine, tables, entry, echoed text | 236 | 90 | |
| Printing legacy text | 1,796 | 0 | |
| **Engine and diagnostics** | | **about 1,285** | (1,200 + 85 of catalogue) |
| Schema rows: 82 directive forms | 571 (+158 machinery) | 210 | one to four lines a form |
| Schema rows: slot types, primitives, waves, calls, shapes, families, functions | | 215 | |
| Rule rows | (as `if`s) | 44 rows, inside the specs | |
| **Schema** | 729 | **about 425** | |
| **Total** | **4,364** | **about 1,700 to 1,750** | |

Outside the folder, also removed: the `?@` and `letter@` hooks in the legacy reader (about 200
lines). Not counted on either side: the typed row → `core.query` / `core.Measure` conversions (28
forms by a `map` row, 36 by 3 to 25 lines), which replace the positional decoding in
`Jobs/analysis_*.zig` (1,245 lines) for this dialect.

## 5. Migration and its oracle

**What defines the meaning.** Today's path: lower, then the legacy reader. So the direct reader
is right when, for every deck, both paths give the same contract tables.

**What is compared, exactly.** One canonical dump of the three tables the frontend hands over,
with rows named back to text:

1. `Design`: each device by name with its type, its pins as net names and its parameter values;
   each model with its family and values.
2. `Plan`: each `core.query.Query` field by field (rows as names), defaults `{tol, temp, method}`,
   start state (`ic`, `nodeset`, `uic_ic`), sources, variants (label, kind, each write as
   parameter name and value), checks.
3. `Report`: probe labels, saves, every `core.Measure` (`expectEqualDeep`, as lang_twin.zig:24 does
   now), stims.
4. For a deck that must fail: the `Diag` rows as `(code, line, column)`.

Both paths run the same elaborator, so a difference is the reader's. This needs the elaborator to
take rows from the legacy reader, which mixed decks need anyway.

**Tests that already give it:**

- `tools/doc_decks.sh` `twin` (l.43-56): each of the 23 `docs/examples/*.esp` prints the same
  stdout and writes the same rawfile bytes as its `.sp`. It runs the binary, so it holds across the
  switch unchanged. This is the end-to-end oracle.
- The twin tests, whose oracle is a legacy deck written by hand from the guide: lang_twin.zig (13
  tests), lang_analyses.zig:317, lang_meas.zig:135 and 180, lang_stats.zig:163, lang_sweeps.zig:153.
  They compare a dump of the legacy `Netlist` (cards, positional arguments). Their decks stay;
  their `dump` is rewritten once over the contract tables.
- lang_spec.zig:86 (every `espice` fence of the guide reads with no row) and :177 (the page's keys
  are the schema's): hold as they are; :177 becomes a compare of struct field names.
- Every `expectRefused(stmt, code)` (lang_lower.zig:292, lang_analyses.zig:273, lang_meas.zig:207,
  lang_stats.zig:132, lang_sweeps.zig:121): the code is pinned, never the text, so they hold. Only
  the helper's last line changes (it checks that `.param ok=1` was printed; it should check the
  next statement's row).
- lang_fuzz.zig: no panic, no leak, only `OutOfMemory`, the same rows twice, every offset inside
  the file. Holds.

**An oracle the reader has before any elaborator exists**: on every input, the direct reader's
`(code, at)` rows equal `lowerRows`' rows. Run it on the fuzz corpus and the 2,000 seeded decks.
It needs each rule row to carry today's code for that site (E3004, E4002 or E4003). The four rules
the guide states and the lowering does not check (rows 4, 17, 24, 25) are held back until after
the switch, then land one at a time, each with its red test.

**Order.**

1. Freeze the oracle while still on two passes: write the contract dump; turn each text golden
   (`expectLowered(body, want)`, `expectCards`, `expectDeck` in lang_lower, lang_analyses,
   lang_meas, lang_sweeps, lang_stats, lang_devices) into a twin (`want` is read by the legacy
   reader and the dumps compared). The hand-written cards stay as oracles; nothing depends on
   printed bytes any more. All green, because both sides still go through the lowering.
2. Land the schema as structs and the direct reader beside the lowering. Gate: spec fences read
   clean; diagnostic parity as above; determinism.
3. The elaborator takes the rows (other study). Run both paths in CI on the twins, the 23 example
   pairs and the fences; compare dumps by deck name.
4. Switch `.espice` files to the direct reader.
5. Delete. The lowering files cannot go one directive at a time: a file is one text, so it is read
   by one path or the other, and `schema.merge` (schema.zig:218-233) refuses a table with a missing
   row. They go in one change, in this order so each step compiles for review: the leaves
   (`analyses_dc`, `analyses_small`, `analyses_time`, `analyses_periodic`, `stats`, `checks`); then
   `meas`, `sweeps`, `analyses`, `analysis_args`; then `wave`, `behavioural`, `model`, `instance`,
   `structure`; then `expr`, `check`, `lower`, `ast`, `parse` and the old `schema`; then the
   callers `lang.lower` in Jobs.zig:156, Netlist.zig:248 and source.zig; last the legacy reader's
   hooks (tokenizer.zig:147-151 and 420-423, Parse.zig:113-114, source_alter.zig:111, the `?@`
   resolver and `probeLetter` in reader_instance.zig).

**The guide afterwards.** language.md l.42-45 now reads: "That card is what the statement means:
ESPice reads a file in this language by writing it as legacy cards, so the two spellings always
simulate to the same result." It should say:

> Each construct below gives its legacy card under **Legacy**. That card is what the statement
> means: ESPice reads both spellings into the same tables, and a test reads every pair on this
> page both ways and compares them, so the two always simulate to the same result.

diagnostics.md l.155-156 ("4 what the lowering to legacy cards refuses") becomes "4 what a
statement's rules refuse". E4002 and E4003 keep their numbers and lose "legacy card" from their
titles ("a key that needs another key", "a form the statement does not take"). E4001 stays retired.

## 6. Defects and spec gaps (as read; each defect was then run: section 9)

Defects in `src/frontend/lang/`:

1. **sweeps.zig:211** A `sigma_scale` that is not a list (`sweep monte(10, sigma_scale=3,
   fail=m > 5)` on a `.tran`) is reported at sweeps.zig:134 and then walked with `a.children`,
   whose assert (ast.zig:141) fails: a panic in Debug and ReleaseSafe. `runs` and `results` are
   guarded (l.186, 161); this one is not.
2. **expr.zig:229-238, 156-167** In a behavioural or `.func` context a `**` with a computed
   exponent writes the exponent four times and the base two to three; `%` writes each operand
   three times. Nesting multiplies: `v=v(a)**2**2**…` sixteen deep (40 bytes) prints about 4^15
   copies. Memory exhaustion from one line; the fuzz oracle accepts `OutOfMemory`.
3. **structure.zig:289** `.alter` followed by an instance is not refused: `l.next` is null for
   anything that is no known directive (lower.zig:124, 158-161). The instance joins the alter's
   run, against language.md:497.
4. **check.zig:47-48** Open settings (`.param`, model, instance and subcircuit parameters) are
   never checked for a repeat, though language.md:1035 promises it. model.zig:96-98 takes the last
   `type=` and model.zig:125 prints the earlier one as a parameter.
5. **expr.zig:224-238** In a `.func` body, a negative base with a non-integer exponent gives
   |x|^y (literal exponent) or sign(x)·|x|^y (computed), where the same expression in a `.param`
   fails the deck (language.md:167-169). A wrong number with no error.
6. **lexer.zig:178; parse.zig:279-284, 299-311, 256-264** Commas in lists, calls and tuples are
   skipped, never required, and `%` right after a number is the ratio unit. So `[1 -2]` is one
   element (-1), `[7%4]` is two (0.07 and 4), `pulse(0 1.8V td=1ns)` reads. Silent.
7. **instance.zig:93-97, 43-57** A primitive with no principal value (`R1 (a b) resistor`), a
   `tline` with neither `td` nor `f`, a capacitor with neither `c` nor `q` lower with no coded
   row. The legacy reader then fails on a card the user did not write (`r@R1 a b`), with no line
   and column. Any check the lowering misses surfaces this way.
8. **wave.zig:103-105, 137-139** A wave's positional values and `pwl` pairs are not unit-checked
   (`pulse(0, 1.8s)`, `pwl((0V, 1ns))` pass), against language.md:128 and 307-310.
9. **behavioural.zig:121** A missing `num=`, `den=` or `coeffs=` is reported at byte 0 (line 1,
   column 1). behavioural.zig:91-98: a repeated key in a form overwrites silently.
10. **analysis_args.zig:102-106** `filename=` and `file=` strings holding a blank, `=` or a
    parenthesis are refused as E3008 because the card cannot carry them. `.include`, `.load`,
    `.save`, `.stim` and `.option search=` print the quoted text and accept the same string.
11. **check.zig:137, instance.zig:304 against tokenizer.zig:237-239** A quoted name may hold `;`
    or start with `$`, which the legacy tokenizer takes for a comment in the lowered card:
    `.global vdd "x;y"` lowers to `.global vdd x;y` and declares `x`.
12. **Name capture, sweeps.zig:264-269, analyses.zig:101-110, behavioural.zig:112-116** A free
    name is printed into a card whose grammar reads keywords by position. `.step dec=[1, 2]`
    lowers to `.step dec list 1 2`; a control node named `table` or `poly` lands where
    diagnostics.md:42-47 says the reader takes a form keyword. Not run; the class is certain, the
    instances are not.
13. **checks.zig:177** (noted in the tree) a `.dout` node after the first that is named as a
    parameter reads as a threshold in the lowered card.
14. **lower.zig:134-140** `retired` lacks `.prot`, `.unprot`, `.pat`, `.parameters`, `.opt`,
    `.opts` of language.md:1021-1024: they report E3001, not E3014.
15. **check.zig:86; structure.zig:123** The fraction check reads only a bare literal
    (`nharm=-1.5` passes), and `.param v = -1.8V` drops the unit that `.param v = 1.8V` keeps;
    `unitOf` (check.zig:127) handles the sign in the other direction.
16. **lower.zig:42, 97-107; structure.zig:147-153** Parameter units are one flat map per file: a
    subcircuit's own `.param` sets the unit for every scope, and a `.subckt` header default sets
    none.
17. **meas.zig:443, 458-473** "An earlier result" is found by scanning this file's `.meas`
    statements per name (quadratic, noted). A measurement defined in an included file is not seen,
    so arithmetic over it is written as a parameter expression (`**` as `pow(...)`), which the
    header (meas.zig:13-15) says the reader refuses for a result.
18. **analyses.zig:48-53** An empty list grid (`.ac freq=[]`) lowers to `poi 0` with no row;
    `.step` and the sweep axis refuse it (sweeps.zig:247, 282).
19. **parse.zig:111-116, 239** A `.data` row that starts with `(`, `+`, `!` or a call
    (`sqrt(2), 1`) is a syntax error or is taken for an instance. `.subckt inv(in out)` and
    `.data t(a, b)` without a blank read as calls and report an arity error.
20. **lang.zig:52, diag.zig:168-177** An insertion sort over the rows and a scan from byte 0 per
    row: quadratic in the number of problems for a large wrong file (a legacy deck given the
    header by mistake).

Gaps in `docs/using/language.md`:

- **G1** No precedence or associativity table (l.150-176). The parser's is parse.zig:390-399 and
  217-233: `||`, `&&`, `== !=`, `< <= > >=`, `+ -`, `* / %`, a sign, then `**`, which binds tighter
  than a sign on its left and nests to the right; `?:` loosest.
- **G2** The grammar (l.52-53) puts the value and subjects before the settings; the guide's own
  examples do not (l.297 a wave after keys, l.946 a signal after `table=`); check.zig:41-57 takes
  any order.
- **G3** Whether a comma is required in a list, pair or call is not said (l.138-139 only show it).
- **G4** `name(` with no blank is a call and `name (` is not (parse.zig:239); the guide does not
  say (l.52, 437, 772).
- **G5** `%` is a unit (l.103-107) and the remainder operator (l.158); `7%4` is not `7 % 4`.
- **G6** `.lin mixedmode2port=ss|sd|...` (l.642) elides its words; the schema has nine.
- **G7** Keys that are read and unused are not marked: `.fft freq fmin fmax`
  (Jobs/analysis_time.zig:158), the five listing keys of `.dcsens` and of `.acmatch`
  (Jobs/analysis_small.zig:246-261), `.sample tol numf` (reader_directives.zig:253), `.lin sparcalc`
  and `format=citi|selem` (Jobs/analysis_rf.zig:288-325), `.save level=select|none`
  (reader_directives.zig:384-386). A typed row makes each visible: a field with no target.
- **G8** `accurate` and `fast` are options named only in `runlvl`'s Meaning cell (l.550).
- **G9** `.pss`, `.trannoise` and `.hb` pick a form by one key's presence, `.check`, `.stim` and
  `.lstb` by a word's value: six statements, each told in its own prose. One sentence in Types
  would cover them.
- **G10** `tline` (l.261) and the capacitor's `q` (l.251) say "or" without "exactly one".
- **G11** A string has no escape for `"` (l.132).
- **G12** `.connect` joins "top-level nets" and `.lib section { }` stands "inside a library file"
  (l.467, 491); neither is checked.
- **G13** `.four` and `.fft` take their output by position; every other analysis takes `out=`
  (l.676-677).
- **G14** `vdb vm vp vr vi` are "of an `ac`, `fft` or `sp` result" (l.884); nothing checks the
  kind.
- **G15** l.42-45, the sentence section 5 replaces.

## 7. The reader under the final position

1. **Entry.** `read(gpa, arena, src, names: *core.InternPool, catalog: *const Catalog)
   Allocator.Error!File`. No `detect`, no header, no `Role`. "Top file" is a fact of the include
   stack: the two top-file conditions (`.title`, `.alter`) are checked where includes are
   expanded. The reader keeps the file-local parts (top level, once, only `.alter` after it).
2. **A file that is not the language** is a parse error like any other: its rows are reported
   under its own path. The include driver adds one row at the `.include` or `.lib` statement
   naming the file (new code E3019), so both files appear.
3. **Cascade.** A SPICE deck errors on every line. `render` prints the first 20 rows of a file
   and a count of the rest.
4. **Expressions** emit the `core.expr` tape (section 14). No context changes a function's
   meaning. The reader holds no function table: `stringToEnum(core.expr.Fn, text)` is the map.
5. **Catalog.** The reader asks: `master(text) ?Master` (the model-less masters),
   `ports(m)`, `param(m, key) ?{ id: u16, kind, q }`, `principal(m) ?u16`, `open(m) bool`,
   `rules(m) []const Rule`, `family(text) ?{ polarity }`. `finish` takes its rules as a runtime
   slice, so one checker serves the comptime specs and the catalog's descriptors. A master that is
   a `.model`, `.subckt` or module name is bound at elaboration (it may be defined later or in
   another file): ports as written, settings read and not checked (l.147-148, 1040-1042). The 7
   wave specs stay in the schema as syntax unless the catalog claims them.
6. **Diagnostics.** E2001 retires in place. E3014 keeps the 30 SPICE dot words and gains `.espice`
   ("no longer written: delete the line"). E1007 becomes "a SPICE operator". E4002 and E4003 lose
   "legacy card". Class 4 is "what a statement's rules refuse".
7. **Sizes.** Lexer 130, numbers 50, diagnostics 35, statements 137, generic fill 150, slots 200,
   expressions 120, sweep 20, `.meas` 65, instances 88, other specials 113, tables and entry 60,
   echoed text 25: **about 1,190**. Schema 425 − 30 (primitives) − 20 (families) − 10 (functions)
   = **about 365**, plus the 85-line catalogue. **About 1,650** against 4,364.
8. **Speed verdict reversed.** PDK libraries and post-layout netlists now pass through this
   reader: instance and model lines are the hot path. Lean rows from the start (SoA, interned
   names, no allocation per instance). Threads: one file per worker first, then the newline split
   (the lexer has no state across a newline). SIMD byte classes: measure. Gate before the legacy
   tokenizer is deleted: throughput on the largest corpus deck, by benchmark.

**Risks, restated.**

1. The 1,097 decks of tests/VERDICTS.tsv and every PDK are ngspice text. SpiceRack's
   `--to espice` must emit this language, and every corpus deck must be routed through it, before
   the legacy reader can go. That work is outside this repository.
2. Meaning is written nowhere but in legacy cards and the text printer (section 10): 60
   families, about 110 analysis keys, the fillers and defaults the printer adds. It must be
   written down, and the two-pass path's results captured as goldens, before the reference
   implementation is deleted. Afterwards nothing can regenerate them.
3. This reader becomes the only path and the hot one, and no measurement of it exists. Three
   legacy-only forms with an effect have no spelling (`temper` in values, `hblin_h`/`hblin_s`,
   `emirfile`), and a local `.model` in a `.subckt` is unstated: a PDK needs each settled.

## 8. Migration and oracle (replaces section 5)

The two-pass path defines the meaning until the day it is deleted. So the oracle is captured
first, not derived afterwards.

1. With the legacy reader present: record, for every deck in the language (the 23 examples and
   their two include files, each whole-deck fence, each twin test's deck), the canonical dump of
   Design, Plan and Report (names and numbers) and the Diag rows, as goldens that carry their
   provenance (commit, command, deck hash). Record stdout and rawfile bytes of each `.sp` twin.
2. The direct reader lands beside the lowering. Oracle available at once: `(code, line, column)`
   rows equal `lowerRows`' on the fuzz corpus and the seeded decks (line − 1 for the dropped
   header). Per-construct tests assert the typed row by hand from the guide's signature
   (`Tran{ stop = 1e-5, step = 1e-9 }`): a spec example, which needs no reader as reference.
3. The elaborator takes the rows; `.esp` decks compare their dumps to the goldens of step 1 and
   their bytes to the recorded twins.
4. The corpus: every deck routed through `sprack project --to espice` (today only `tokenizer`
   decks are, tests/test_correctness.zig:69-70, 684). While both readers exist, per deck:
   dump(legacy reader on the `.sp`) equals dump(direct reader on the translation). Gate: the PASS
   name list of VERDICTS.tsv unchanged; a refused translation is a named XFAIL.
5. Delete together: the old `lang/` files, the `lang.lower` callers (Jobs.zig:156,
   Netlist.zig:248, source.zig), tokenizer.zig, Parse.zig, Ast.zig, Parse/, Netlist/, the
   positional decoding in Jobs/, docs/using/reference.md.

## 9. Confirmation of the 20 defects

Method D throughout: decks under `scratchpad/verify/lang/`, run as `espice --measures=- deck` on
the Debug binary of this branch (`ESPice-verify/zig-out/bin/espice`, 0.20.0). No test request was
needed. 20 confirmed, 0 refuted, 0 not confirmable. Two predictions were wrong in their symptom
(7 and 13), and one sub-claim was not measured (17's rescan cost).

| # | Defect | Verdict | Evidence (deck: observed; control) |
|---|---|---|---|
| 1 | sweeps.zig:211 panic | CONFIRMED | d01: `sweep monte(10, sigma_scale=3, fail=m > 5)` exits 134, "panic: reached unreachable code", ast.zig:141 from sweeps.zig:211. d01_ctl (`sigma_scale=[2.5, 3, 3.5, 4, 4.5]`): read with no panic, 50 monte results, then the run's own refusal `SIGMA_SCALE: TooFewScales`. l.1033-1038 promise a coded row |
| 2 | expr.zig:229-238 text blow-up | CONFIRMED | d02_n*: `bsource v=v(a)**1**1…`. n = 2 to 8: 0.5 to 0.7 s, value 1.5. n = 10: 2.8 s. n = 12 (160 bytes): 20.5 s, then `OutOfMemory` under 4 GB. n = 14: 60 s timeout. n = 16: `OutOfMemory` |
| 3 | `.alter` then an instance | CONFIRMED | d03: exit 0; alter run `vo` = 0.142857, so R3 after the block joined the run (base 0.5). d03_ctl (a `.param` after it): E3011 at 9:1. l.497 |
| 4 | repeated open key | CONFIRMED | d04: `.param a=1k a=2k` runs with a = 2k (i1 = −5e-4); `.model rm resistor r=5k r=7k` runs with r = 5k (i2 = −2e-4): last wins in one, first in the other, no E3005. d04_ctl (`.option reltol` twice): E3005. d04b: a second `type=` gives a legacy error with no line. l.1035 |
| 5 | `.func` power of a negative base | CONFIRMED | d05: `f(x) = x**0.5`, `f(-4)` is 2 (i1 = −0.5); `g(x, y) = x**y`, `g(-4, 0.5)` is −2 (i2 = +0.5). d05_ctl (`.param p = (-4)**0.5`): `NonFiniteParameter`. l.167-169 |
| 6 | commas optional, `%` after a number | CONFIRMED | d06: `.dc V1=[1 -2]` is 1 point at −1; `[7%4]` is 2 points, 0.07 and 4; `[1 2 3]` reads. d06_ctl `[1, -2]`: 2 points, 1 and −2. l.138 |
| 7 | primitive with no value | CONFIRMED, worse than predicted | d07v: `R1 (a 0) resistor` runs, exit 0, i(V1) = −1000 A: the resistor is 1 mΩ. d07c: a capacitor with no value runs. d07b: a `tline` with `z0` only runs. No legacy error appears (that prediction was wrong). d07_ctl (`mutual` without `k`): E3004 at 6:1. l.1035 |
| 8 | wave values not unit-checked | CONFIRMED | d08: `pulse(0, 1.8s, …)` and `pwl((0V, 0), (1V, 1V))` run, max v(a) = 1.8. d08_ctl (`td=1V`): E3006 at 3:36. l.128, 307-310 |
| 9 | behavioural.zig:121 position; repeated key | CONFIRMED | d09 (no `den=`, statement on line 5): `d09.esp:1:1: E3008`. d09_ctl (`num=3`): `5:38`. d09b (`num=` twice): no row |
| 10 | `filename=` with a blank | CONFIRMED | d10: `.lin filename="my amp"`: E3008 at 6:24. d10_ctl (`.option search="my dir"`): accepted, and the lowered card is split at the blank ("ignoring unsupported option 'dir\"'"): a second defect, the directory is wrong with a warning only |
| 11 | quoted name holding `;` | CONFIRMED | d11: `.global vdd "x;y"` gives i1 = −1e-3, the value of d11_ctl2 (`.global vdd x`), not of d11_ctl (`.global vdd`, −5e-4): net `x` became global, silently |
| 12 | name capture | CONFIRMED | d12: a parameter named `dec`, `.step dec=[1k, 2k]`: "ParseError: .step dec list 1k 2k". d12_ctl (`rv`): two steps. d12b: a control node named `table`: "cannot read the card: E1 out 0 table 0 2". d12b_ctl (`ctl`): vo = 2 |
| 13 | `.dout` node named as a parameter | CONFIRMED, as an error | d13 (`.param q`, nodes `[a, q]`): "ParseError: .dout a q 0.5 (10n 1 0)". d13_ctl (`qq`): two results |
| 14 | retired words missing | CONFIRMED | `.prot`, `.opts`, `.pat`: E3001. `.protect`, `.options`: E3014. l.1021-1024 |
| 15 | negated literal | CONFIRMED | d15: `nharm=-1.5`: no E3007, then "analysis: .four 1k v(a) -1.5: InvalidAnalysisArguments". d15_ctl (`1.5`): E3007 at 6:26. d15b: `.param v = -1.8V`, `stop=v`: no E3006. d15b_ctl (`1.8V`): E3006 at 6:12 |
| 16 | units in one flat map | CONFIRMED | d16: a subcircuit's `.param t = 1.8V` makes the top level's `stop=t` (t = 1us there) E3006 at 10:12. d16_ctl (without it): runs to 1e-6. d16b: header default `cc=1.8V`, `capacitor cc`: runs. d16b_ctl (body `.param cc = 1.8V`): E3006 at 5:24. l.456, 141-142 |
| 17 | measurement from an included file | CONFIRMED (the rescan cost not measured) | d17: `m1` in d17_inc.esp, `.meas tran m2 = m1**2`: "a built-in function of a .meas result or vector: .meas tran m2 param='pow(m1,2)'". d17_ctl (same file): m2 = 4 |
| 18 | empty list grid | CONFIRMED | d18: `.ac freq=[]`: "analysis: .ac poi 0: InvalidAnalysisArguments", no code or position. d18_ctl (`.step rv=[]`): E3009 at 6:10 |
| 19 | `.data` rows, `name(` | CONFIRMED | d19_paren (`(1+2), 3`): E2002 at 8:5. d19_call (`sqrt(4), 1`): E2002 at 8:12. d19_ctl (`1+2, 3`): ra = 3, rb = 3. d19b (`.subckt s(a b)`): E3009 and E3008. d19b_ctl (a blank): runs |
| 20 | quadratic diagnostics | CONFIRMED | d20: N lines of `.foo ^`. 5,000: 1.5 s. 10,000: 5.2 s. 20,000: 20.5 s. 40,000 (280 kB): 73.9 s. Four times per doubling |

Seen on the way: five of the errors above quote a card the user never wrote (`.step dec list
1k 2k`, `E1 out 0 table 0 2`, `.four 1k v(a) -1.5`, `.ac poi 0`, `B1 o 0 v={((((…`) with no
line or column. That is the mark of every check the lowering misses.

## 10. docs/using/language.md: what must change

59 lines name the header, a version, the legacy dialect or mixing; 16 statement tables and the
family table carry a Legacy column; 10 paragraphs start **Legacy.**

| Line | Now | Instead |
|---|---|---|
| 3 | "format, version 1" | drop "version 1" |
| 10 | `.espice 1` in the opening deck | delete the line |
| 13 | `// a legacy library, read as before` | `// one section of a library` |
| 36-40 | first line decides; other files are legacy; "The two mix freely"; "A PDK library needs no change" | "ESPice reads this language and no other. A deck or library in another dialect, ngspice's included, is translated first with SpiceRack ([Dialects](dialects.md))." |
| 42-45 | "That card is what the statement means: ESPice reads a file in this language by writing it as legacy cards" | "Each construct also gives, under **SPICE**, the ngspice or HSPICE card it replaces, for readers who know one. This page's text and tables define what a statement means; the card is a pointer." |
| 50 | `file = ".espice" version statement...` | `file = statement...` |
| 57-59 | **Header.** | "A file starts with its first statement. There is no title line and no `.end`. `.title "text"` names the deck." |
| 67-68 | "as they do in the legacy dialect" | drop the clause |
| 119-120 | "the product the legacy suffix gives (`5fF` is `5f`, `1MHz` is `1meg`)" | "the unit does not change it: `5fF` is 5e-15, `1MHz` is 1e6" |
| 171 | "the legacy `\`" | drop |
| 178-182 | **Legacy.** how an expression is re-spelled per legacy parser | delete; put the precedence table of section 14 there |
| 216-217 | a legacy file's master sharing a primitive's name, in quotes | "A primitive's name is reserved: no model or subcircuit may take it." |
| 234 | "every family whose legacy type is a module's name" | "every family the table marks positional" (a new column) |
| 240-242, 302-303, 432, 445-446, 458-459, 558-559, 806-808, 849-851 | **Legacy.** paragraphs | **SPICE.** pointers. 558 loses "`temp` is also what `.temp` set". 806 says "with `grid` and no `step` the optimizer picks the step" |
| 897-899 | **Legacy.** `par('...')`, `PARAM='...'`, `GOAL > g` | delete: printer details |
| 248, 312, 344, 463, 487, 563, 579, 601, 635, 673, 699, 731, 763, 869, 919, 951 | the "Legacy" column of 16 tables | renamed "SPICE", kept as a pointer |
| 352-353 | "With `v=` they are the E card (H for current controls), with `i=` the G card (F)" | "`v=` makes the source a voltage, `i=` a current" |
| 385-388 | polarity "written `type=1` ... `type=-1`" | delete |
| 390-419 | family table: "Legacy `.model` type" is each family's definition | a "Model" column naming the device model with its devices.md anchor; the SPICE type and LEVEL stay as the pointer |
| 489 | "in its own dialect" | drop |
| 588-590 | "As in the legacy dialect, an `.ac` `dec` grid ... stretches" | say it bare, and that no other grid does |
| 801-802 | MER/LAM: "write them in a legacy file and include it" | "are not read: write the rows in a `.data` block" |
| 820-821 | "The names and meanings are the legacy dialect's" | "are HSPICE's" |
| 976-977 | "A legacy deck needs no change to run, and a new deck can `.include` or `.lib` it as it is" | "ESPice does not read an ngspice or HSPICE deck. SpiceRack translates one; to rewrite one by hand:" |
| 979, 981, 1006 | "Legacy \| Here"; "`.espice 1`, then `.title`"; "**Legacy** entry" | "SPICE \| Here"; "`.title "text"`"; "**SPICE** entry" |
| 1010-1013 | "reaches it through a legacy file ... since includes mix the two dialects" | "These SPICE spellings have no statement here. One marked not supported cannot be simulated." |
| 1015-1029 | rows: `.control`, `.store` "skipped with a warning before"; `.print` family "they had no effect"; `.osdi_include` "refused in both"; l.1029 "or the file form in an included legacy file" | "not supported"; "no statement: choose vectors with `.probe`"; "refused"; "write the rows in a `.data` block" |
| 1040-1041 | "as in the legacy dialect" | drop |

**Meaning that exists only as a legacy card, or only in the printer.**

In the guide:

1. The 60 families: the family is defined by a legacy type and LEVEL.
2. The 38 analyses: the five tables give Signature and Legacy; about 110 keys have no meaning or
   default on the page (`.tran start maxstep uic`, `.four nharm`, `.fft` 9 keys, `.trannoise` 8,
   the `.dcsens` and `.acmatch` listing keys, `.pz drive find`, `.disto f2overf1`, `.lin` 6,
   `.net rin rout`, `.lstb localgnd`, `.pss points sciter steadycoeff`, `.pnoise sidebands`,
   `.ptdnoise tdelta`, `.hb intmodmax subharms ss_tone`, `.hblin dataformat`, `.phasenoise
   carrierindex`, `.mc sigma`). Write a key table per analysis: type, default, meaning.
3. Waves: the two positional values of `pulse sin exp sffm`; the `pat` data string.
4. Behavioural forms: `table` (corners smoothed, ends held), `poly` (term order), `pole` (gain,
   unit denominator).
5. Functions named and never defined: `nint sgn u uramp u2 eq0 ne0 gt0 lt0 ge0 le0 pwl ddt`; the
   sign of `%`.
6. `sparam`, `wline` ("the S element's keys", "the W element's nodes").
7. A port's z0 sits in series in every analysis (reference.md:119-123 only).
8. `.wcd maxiter tol top` defaults; the `opt` family's settings; the `.vec` file; what `.save`
   writes.

In the printer only (no page says it; the direct reader or the planner must state each):

1. `.tran maxstep=` without `start=` starts at 0 (analyses.zig:132).
2. `.pss settle=` without `points=` takes 256 points (analyses_periodic.zig:135).
3. `sffm`: an omitted `mdi` before a given key is 90; every other omitted wave key is 0
   (wave.zig:32, 112-119).
4. A bare `.save` is `type=nodeset` (structure.zig:281).
5. `.option`: values in the order written, flags last (structure.zig:298-320).
6. `simmode=aged` is 2 and `degradation` 0; `relmode` 0, 1, 2 (stats.zig:57-58); `method=nlp|pac|
   bpn` is 0, 1, 2 (analyses_periodic.zig:286); `drive`, `find` words (analyses_small.zig:112-113).
7. `pole`'s denominator constant is 1 (behavioural.zig:147).
8. `x**y` per context: C's pow in a parameter, a parity select in a behavioural source or a
   `.func` (expr.zig:218-239); `%`, `int`, `sqr`, `idiv` expansions (expr.zig:156-167, 300-325).
9. A level holding a parenthesis becomes a constant signal (meas.zig:311-316); a bare `find` ends
   the card (meas.zig:250-252, 268-274).
10. An instance's kind letter comes from its master, and its result names follow that letter
    (lower.zig:90-94, reader_instance.zig `probeLetter`).
11. A `.dout` node after the first that is a number is written `v(n)` (checks.zig:189).

## 11. Legacy-only forms, and what happens to each

| Form | Recommendation |
|---|---|
| a legacy PDK or library (l.13, 38-40) | translated once; every statement kind has a spelling (section 12) |
| `.data` from a file, `MER`/`LAM` (l.801-802, 1029) | not supported |
| a master sharing a primitive's name, quoted (l.216-217) | deleted; the name is reserved at the definition too |
| `.control`...`.endc`, `.store` | not supported |
| `.print .plot .graph .width .csparam .pat`, the legacy `.probe` and `.title` cards | not supported; E3014 names `.probe` |
| `.protect .unprotect .prot .unprot` | not supported; a translator drops them |
| `.osdi_include`, `.pre_osdi` | not supported |
| `.temp`, the alias words, B cards, `VALUE=`/`VOL=`/`CUR=`, `LEVEL=`, `.lin noisecalc=2`, `.param f(a,b)=`, the implicit `POLY(1)` after a gain | each has a spelling |
| **a device or model value that reads `temper`** (Netlist/temper_slots.zig; refused here, expr.zig:59, l.163) | **a spelling**: allow `temper` in device and model parameter values |
| **vsource `hblin_h=`, `hblin_s=`** (Circuit/net_cards.zig:133-154) | **a spelling**: two keys in the vsource descriptor |
| **`.options emirfile=`** (output.md:307) | **a spelling**: one row in the option table |
| `.load RUN=`, `.op` format words, the `.lin` listing keys, `.trannoise autocorrelation`, option names outside the table | not supported: none has an effect today |
| a `.model` inside a `.subckt` | the guide is silent: decide and say |

From reference.md and the keys seen in the reader; not an audit of the whole legacy reader.

## 12. A PDK library, and the 25 files

**PDK.** Translated once by SpiceRack with this language as its target, then read with
`.lib "pdk.lib" tt`. Each statement kind a library uses has a spelling: `.lib sec`...`.endl`
(`.lib sec { }`, l.491), a nested `.lib "file" sec` (l.490), `.include`, `.model` with
continuation lines (the settings block, l.73-76), bins `name.N` with `lmin lmax wmin wmax`
(l.421-422), `.subckt` with parameters (l.437-446), `.param` global and local (l.456), `.func`,
`.if` chains (l.468), `.option scale tnom`, `.global`, `LOT`/`DEV` (`tol`, l.427), the
statistics functions, `.variation`, `.hdl`, instances with their parameters. To close first:
`temper` in values; a local `.model`; options outside the 33 (the translator drops them); the
HSPICE LEVEL to family table (the translator's); encrypted sections (cannot be translated).

**The 25 files** (23 `docs/examples/*.esp`, `divider.esp.inc`, `models.esp.lib`): delete line 1.
Nothing else: none reads a legacy file (`include_lib.esp` reads the other two; `hdl_divider.esp`
loads `vres.va`). A file that still has the line gets E3014 at 1:1.

Around them:

- The 25 `.sp` neighbours cannot run afterwards. `tools/doc_decks.sh` l.43-56, 71, 76-78 compare
  each `.esp` to its `.sp`: compare to recorded bytes instead. l.105 tells a whole-deck fence by
  `.espice 1` and needs another mark; l.135 prints a header.
- Fences that start with the header: language.md:10, analyses.md:331 and 661, README.md:21;
  playground.js:376.
- Tests: 54 `.espice 1` literals in 10 files of src/frontend/tests and 3 in
  src/tests/lang_deck.zig; the helpers that prepend it (lang_spec.zig:71-73, lang_analyses.zig,
  lang_lower.zig); each pinned line drops by 1 and each byte offset by 10; lang.zig:180 (the bad
  header test) goes.
- Other pages: reference.md (the whole page), dialects.md:4-10, cli.md:8, index.md:4,
  learn/first-circuit.md:5 and 42, diagnostics.md (E2001, l.147-160 and the legacy reader's
  sections), TESTING.md:15, 37, 39, 107, c-api.md:56 with include/espice.h:42-46 (`dialect`, an
  ABI field).

## 13. Changes to the language that make the reader regular

Reader lines each change removes, largest first. "Cost" is what a user sees.

| # | Irregular today (lines) | Change | Saves | Cost |
|---|---|---|---|---|
| 1 | `.meas`: three shapes in one slot, `cross - cross`, the `min`/`max` lookahead, C4 to C6 (65) | always one call or plain arithmetic: `delay(target, trigger)` replaces the difference, a `gated` flag replaces `td=trig`; inside `.meas`, `min` and `max` are always the measurement; `goal` keys on every form | 55 | `cross(a) - cross(b)` becomes `delay(a, b)`; `max(p, q)` of two parameters is computed in a `.param` |
| 2 | lines that are no statement: `.variation` parts and sigma rows (20), `.data` rows (10), the body kinds (10) | `.variation global model=nch vto=20mV`, `.variation element kind=resistor r=5%` as statements; `.data d (ra, rb) rows=[(1k, 1pF), (2k, 2pF)]`. Every line is an instance or a directive | 40 | a variation block becomes repeated statements (HSPICE's unused type word goes); data rows gain parentheses and commas |
| 3 | instances: a positional value, two port-list forms, C11, C16 (22 of 88) | settings always keyed (`resistor r=1k`, `vsource dc=1.8V wave=pulse(...)`); one port-list form, positional | 22 | `R1 (a b) resistor 1k` becomes `r=1k`; named ports go (kept as the only form instead, every instance line doubles) |
| 4 | forms picked by a word or a token class (20) | `.lib "f" sec` and `.section name { }`; `.check` as `.slew .setup .hold .edge .irdrop .levels`; `.stim` and `.stimdata`; `.lstb vsource=` or `vp= vn=`. `.pss`, `.trannoise`, `.hb` become rule rows on one struct | 20 | seven more directive names |
| 5 | the sweep clause: a bare word, then `key=` or a call (20) | an ordinary key: `sweep=monte(200)`, `sweep=data(d)`, `sweep=axis(rval, lin(...))`; C2 moves to validation | 15 | one `=`; the axis form gains `axis(...)` |
| 6 | `.stim` signals: three shapes, the name's first letter (15) | one source per statement, all keyed: `.stim name=vq signal=v(q) p=vdd n=0`; the source kind follows the probe | 15 | one line per signal; E3018 retires |
| 7 | `.wcd` spec `(m op bound)` (10) | `.wcd gain=above(60) pm=above(45)` | 10 | `>` and `>=` are one bound |
| 8 | parameter units across statements, C9 (10) | drop the rule, or check it in the elaborator, where scopes exist | 10 | `stop=vdd` is not refused at read time; defects 15 and 16 go |
| 9 | brace placement, E2006 (8) | `{` and `}` anywhere | 8 | none |
| 10 | `.dout` state rows (6) | `states=[(10ns, "10"), (20ns, "0x")]` | 6 | a string per row |
| 11 | `.include` extension test, C13 (3) | drop it: the file fails to parse | 3 | a less direct message |

All eleven: 204 lines. Without changing the language, four more go: duplicate names to the
elaborator (8), polarity as a catalog parameter (9), the `.func` head through the generic call
key (9), echoed text from rows and source spans (20): 46. **Reader with everything taken: about
940 lines** (1,190 − 204 − 46); with the top five only, about 1,040. Of the 17 code rules, 6
remain (C1, C3, C7, C8, C12, C17). The floor is lexer, numbers, expressions, statements, the
generic fill and the slot readers: about 800 lines no spelling removes.

**The 36 conversions.** A change to the target struct, or to a key, makes about 26 of them
direct; conversion code falls from about 360 lines to about 120.

| Change | Forms it makes direct | Lines |
|---|---|---|
| `core.Measure` as a union of the language's 9 shapes, not ngspice's two-clause struct | `.meas`, `.check` (5), `.dout`, `.biaschk`, `.stim` (2) | 90 |
| borrowers made whole: `freq=` required on `.lin`, `.net`, `.lstb`, `.acmatch`; `f0=` on the `.hbac` family and `.hblin` | 8 | 30 |
| `Pss{f0}` instead of `period`; one `.pss` form (ngspice's `harmonics`, `sciter`, `steadycoeff` as optional keys) | 2 | 25 |
| a list field in the target, fan-out in the planner: `Four{outs}`, `Op{at}`, `Pnoise{times}`, `Disto` plots | 4 | 25 |
| enum fields for words: `SaveOp{type, level}`, `Fft{format}`, `Mosra{simmode, relmode}`, `Sp.Lin{mode1, mode2}` | 4 | 20 |
| one `Range` row type in the targets (`Dc{axes}`, steps, sweep axes) instead of start, stop, step, points | 3 | 20 |
| one options struct with the language's 34 keys, read by each owner | 1 | 15 |
| `.trannoise` with its own `stop= step=` in both uses | 1 | 15 |
| `.pz src=Vin out= find=`: name the source, not its nodes and kind | 1 | 5 |

What stays is planning, not conversion (about 120 lines): `.hb` tone defaults (25), `.net`'s
two ports (45, or drop `.net` for port sources and `.sp`), `.variation` groups, `.step` and
`.data` expansion, `.load`.

**The 15 spec gaps, each with a resolution.** (O) needs the owner.

- G1 precedence: print the table of section 14.
- G2 order: say subjects and settings come in any order; change l.52-53.
- G3 commas (O): require them in lists, pairs and calls.
- G4 `name(`: say a call has no blank; a name subject followed by `(` reads as name and group
  either way.
- G5 `%` (O): drop the remainder operator and add `mod(a, b)`; `%` is only the ratio unit.
- G6 `mixedmode2port` (O): two keys, `mode1=` and `mode2=`, words `single diff common`.
- G7 unused keys (O): remove the 16 keys that do nothing (`.fft freq fmin fmax`, five of
  `.dcsens`, five of `.acmatch`, `.sample tol numf`, `.lin sparcalc`) and the words `touchstone2
  citi selem`, `level=select|none`.
- G8 `accurate`, `fast`: two rows in the option table.
- G9 forms (O): one sentence in Types, or split them (change 4).
- G10 `tline`, capacitor: say "exactly one of" and check it (rule rows 24, 25).
- G11 strings (O): no escape; say a string cannot hold `"`.
- G12 placement: check `.connect` at top level in the elaborator; drop "inside a library file".
- G13 `.four`, `.fft` (O): `out=`; `.four` takes a list.
- G14 AC probe forms: one more row in the kind table (rule 43).
- G15 l.42-45: replaced (section 10).

Also the owner's: a local `.model` in a `.subckt`; `temper` in parameter values; `hblin_h`/
`hblin_s`; `emirfile`; the type word of a `.variation` row.

## 14. The language's own number and expression grammar

```text
name      = (letter | "_") { letter | digit | "_" | "." | "$" | "#" | "!" }   // "!" not before "="
directive = "." letter { letter | digit | "_" }
string    = '"' { any byte but '"' and newline } '"'
number    = digits [ "." digits ] [ ("e"|"E") ["+"|"-"] digits ] [ suffix ]
suffix    = prefix | unit | prefix unit | "%"
```

- Suffix: a lone prefix letter is the prefix; else the whole run as a unit; else the first letter
  as prefix and the rest as unit; else E1006. E1004 a bare `M`. E1005 `meg`, `mil`, a run starting
  `x K U N P`. E1009 letters before `%`. W1008 a bare `F`. No `.5`, no `1.`, no `1d-3`. A sign is
  the unary operator; for unit checks a literal is signs and a number.
- If `%` stays an operator (G5): after a number it is the ratio unit unless an operand follows it
  directly (a digit, a letter, `_`, `(`).
- Commas between list elements, pair members and call arguments (G3); blanks between ports and
  between settings.

```text
expr    = or [ "?" expr ":" expr ]              // right; every operand is evaluated
or      = and { "||" and }
and     = eq  { "&&" eq }
eq      = rel { ("==" | "!=") rel }
rel     = add { ("<" | "<=" | ">" | ">=") add }
add     = mul { ("+" | "-") mul }
mul     = unary { ("*" | "/" | "%") unary }
unary   = ("-" | "+" | "!") unary | power
power   = primary [ "**" unary ]                // right: a**b**c = a**(b**c); -a**b = -(a**b)
primary = number | name | name "(" [ arg { "," arg } ] ")" | "(" expr ")"
arg     = expr | key "=" value                  // positional first; keys only where the call lists them
```

Comparisons and logic give 1 or 0. Depth is capped at 256 (E2004). An expression ends where the
next token cannot continue it.

Codes the reader emits on the `core.expr` tape: `num`, `param(Name)`, `v(Name, Name)`,
`i(Name)`, `time`, `temper`, `hertz`, `neg`, `not`, `add sub mul div rem pow`, `lt le gt ge eq
ne`, `land lor`, `select`, `call(Fn, argc)`, `ucall(Name, argc)`. `Fn` has the 45 names of the
guide. One meaning each: `**` and `pow` the real power, `pwr` sign(x)·|x|^y, `idiv`
trunc(|a/b|), `int` truncation, `sqr` x·x, `log` = `ln`, `rem` a − b·trunc(a/b). Modes: value
(names, 29 functions, 5 statistics, `.func` calls), behavioural (also `v() i() time temper
hertz` and 11 functions), signal, measurement value.

## 15. Decisions folded in (revision 3)

Policy applied: a change is taken when its only cost to a user is spelling, refused when it
removes a capability.

### The eleven changes

All eleven are taken. None removes a capability once three particulars are fixed:

- **8, parameter units.** Dropping the check would remove it, so it is not dropped: it moves to
  the elaborator, where scopes exist (own, then global; a later top-level `.param` wins). It
  reports E3006 at the statement, with `key=name` as the subject.
- **7, `.wcd`.** One bound for `>` and `>=` would lose the distinction, so the four relations
  stay as four call names: `.wcd gain=ge(60) pm=gt(45) skew=le(1ps) x=lt(2)`.
- **6, `.stim`.** One source per statement would lose "several sources in one file" unless
  statements that name the same `file=` (or none) write to the same file in order. They do.
  The source's kind follows the probe; `kind=voltage|current` says it for an expression.

The four design-only moves are taken too (duplicate names to the elaborator, polarity as a
catalog parameter, `.func` through the generic call key, echoed text from rows and spans).

### The language after the decisions

| Area | Now |
|---|---|
| File | starts with its first statement; every line is an instance or a directive; `{` and `}` stand anywhere; only `.subckt`, `.section`, `.if`, `.elseif`, `.else`, `.alter` own a block (6), plus the settings block |
| Instance | `name (nodes) master key=value... flag...`: nodes by position in the master's port order (the device module's own list), every setting keyed (`resistor r=1k`, `vsource dc=1.8V wave=pulse(...)`) |
| Directives | 79: 72 − `.vec` + `.slew .setup .hold .edge .irdrop .levels` for `.check` + `.stimdata` + `.section` + `.error`. One struct each; no form selector. About 285 slots (the 16 dead keys of G7 gone; `.lin format=` keeps `touchstone`, `.save level=` keeps `all top`, by the same rule: both accepted by the lead) |
| Presence forms (G9) | `.pss`, `.trannoise`, `.hb`, `.lstb` are one struct each with rule rows |
| `.lstb` | `vsource=V` for a single loop, or `vp= vn= mode=diff|comm` |
| `.variation` | `.variation global|local|element target sigma=...`: target is a model name, or an element kind for `element` |
| `.data` | `.data name (p1, p2) rows=[(1k, 1pF), (2k, 2pF)]` |
| `.dout` | `states=[(10ns, "10"), (20ns, "0x")]` |
| `.stim` | `.stim signal=v(q) [name= p= n= kind= file= from= to= npoints= times=]`; `.stimdata table= col=signal... [file= ...]` |
| Sweep | `sweep=monte(...)`, `sweep=data(name)`, `sweep=optimize(...)`, `sweep=axis(target, range)` on every analysis |
| `.meas` | `.meas kind name = call` or arithmetic; `delay(target, trigger, [gated])` replaces the difference; `min`, `max` are the measurement; `goal` keys on every form |
| `.four`, `.fft` | `out=` (G13); one output per `.four` |
| Waves | 6 (`pat` gone), 39 slots |
| Behavioural forms | 4 (`poly` gone), 11 slots; a `resistor`, `capacitor` or `inductor` value is a number or a parameter expression (`q=` gone) |
| Expressions | 15 operators (`%` is only the percent unit, G5); 46 functions (`mod(a, b)` added); `temper` also in parameter, device and model values |
| Lists, calls | commas required (G3) |
| Strings | `\"` and `\\` escape, nothing else (G11) |
| Probes | plus `op(instance, variable)`, the operating-point probe: `op(M1, gm)`, `op(x1.m1, vth)`. A probe like `v()` and `i()`: allowed in `.probe`, `.meas` signals and goals. The reader stores two names (`Probe{ f = .op, a = instance, b = variable }`); the instance is a reference bound when the deck is built, and the variable is checked there against the operating-point variables the device's descriptor lists (an unknown one is an error naming that list) |
| Models | list and string values; `sparam` and `wline` are families; a `.model` in a `.subckt` is local to it; `mesa` has no polarity |
| Options | 34 (`emirfile` added) |
| vsource | `hblin_h`, `hblin_s` (catalog) |
| `.error "text"` | fails the deck only when reached |
| `mixedmode2port` (G6) | the nine words `ss sd sc ds dd dc cs cd cc`, which the engine reads (analysis_rf.zig:304-316); any other is an error |

### Sizes

| Part | Lines |
|---|---|
| Lexer (no `%` operator, string escapes) | 133 |
| Numbers | 50 |
| Diagnostics (code) | 35 |
| Statements and blocks (one body kind, free braces) | 119 |
| Generic fill and rules (no form selector; repeat check on open keys) | 136 |
| Slots (operating-point probe, list and string model values) | 213 |
| Expressions | 120 |
| Sweep key | 5 |
| `.meas` | 10 |
| Instances (catalog-driven) | 56 |
| Other specials (`.param`, `.func`, `.subckt`, model) | 21 |
| Tables and entry | 60 |
| Echoed text | 5 |
| **Reader** | **about 960** |
| Schema rows | about 360 |
| Diagnostic catalogue | about 85 |
| **Total** | **about 1,400** against 4,364 |

Rules: 42 rows in the reader (14 requires, 7 excludes, 8 together, 8 one-of, 4 placement, 1
kind table), 7 in the catalog, 7 in code (C1 the `.dc` axis count, C3 the `.data` tuple width, a
measurement call inside arithmetic, C7 and C8 the expression modes, C12 quoted names, C17
numbers). Codes that retire in place: E2001, E2006, E3015, E3016, E3018. E3017 moves to the
elaborator. E3019 is new (the include site).

### Guide lines that change

A pattern scan of language.md gives about 210 of its 1,042 lines: 59 for the header, the legacy
dialect and mixing; 25 for a positional value on a primitive; 28 for named ports and the port
table; 21 for the sweep clause; 19 for `.vec`, `pat`, `poly`, behavioural passives and the dead
keys; 18 for `.variation` and `.data`; 17 for `.check`, `.dout`, `.stim`; 13 for families and
ports; 8 for `.lib` sections and `.lstb`; 7 grammar productions; the rest `.meas`, `.wcd`, `%`,
braces, strings. New text is on top of that: the precedence table, a key table per analysis, the
additions.

### The first regression tests

Each deck exists today under `scratchpad/verify/lang/` in the old spelling; the new reader's
test uses the new spelling shown.

| # | Deck (new spelling) | Today | The new reader must |
|---|---|---|---|
| 1 | `.tran stop=1us step=10ns sweep=monte(10, sigma_scale=3, fail=m > 5)` | panic, exit 134 | report E3008 at `3` (a list is wanted) and read the next statement; never panic. With `[2.5, 3, 3.5, 4, 4.5]`: read |
| 2 | `B1 (o 0) bsource v=v(a)**1**1…`, n = 2, 16, 200 exponents | 4^n text; `OutOfMemory` at n = 12 | emit 2n + 1 tape rows (linear), value 1.5 at each n, same order of time at n = 200 as at n = 2; n above the depth cap is E2004 |
| 3 | `.alter { .param r = 3k }` then `R3 (out 0) resistor r=1k` | runs; R3 joins the alter run (vo 0.1429) | report E3011 at the instance |
| 4 | `.param a=1k a=2k`; `.model rm resistor r=5k r=7k` | last wins in one, first in the other | report E3005 at the second `a` and the second `r` |
| 5 | `.func f(x) = x**0.5`, `.param p = f(-4)`; `g(x, y) = x**y`, `g(-4, 0.5)` | p = 2, q = −2 | fail the deck as `.param p = (-4)**0.5` does: one meaning of `**` |
| 6 | `.dc V1=[1 2 3]`; `[7%4]`; `[1 -2]`; `[1, -2]` | 3 points; 2 points; 1 point; 2 points | E2002 at `2` (a comma is missing); E2002 at `4`; 1 point at −1 (one expression, now by rule); 2 points |
| 7 | `R1 (a 0) resistor`; `C1 (b 0) capacitor`; `T1 (a 0 b 0) tline z0=50Ohm` | run; the resistor is 1 mΩ | report E3004 naming `r`; naming `c`; naming `td` or `f` |
| 8 | `vsource wave=pulse(0, 1.8s, …)`; `wave=pwl((0V, 0), (1V, 1V))` | run | report E3006 at `1.8s`, at `0V` and at `1V` in the time place |
| 9 | `bsource v=laplace(v(a), num=[1])`; `num=` twice | E3008 at 1:1; no row | report E3004 naming `den` at the call's line and column; E3005 at the second `num` |
| 10 | `.lin filename="my amp"`; `.option search="my dir"` | E3008; the card is split at the blank | read both; the name is `my amp`, the directory `my dir` |
| 11 | `.global vdd "x;y"` | net `x` becomes global | make `x;y` global and leave `x` alone (i1 = −5e-4) |
| 12 | a parameter `dec` in `.step dec=[1k, 2k]`; a control node `table` on a `vcvs` | legacy ParseError, twice | run two steps; give vo = 2 |
| 13 | `.param q = 0.2`, `.dout nodes=[a, q] vth=0.5V states=[(10ns, "10")]` | ParseError | give two results, as with a node named `qq` |
| 14 | `.prot`, `.unprot`, `.pat`, `.parameters`, `.opt`, `.opts` | E3001 | report E3014, as for all 30 SPICE dot words, `.espice` and `.vec` |
| 15 | `nharm=-1.5`; `.param v = -1.8V`, `stop=v` | no E3007; no E3006 | report E3007 at `-1.5`; E3006 (elaborator) |
| 16 | a subcircuit's `.param t = 1.8V`, the top level's `t = 1us` and `stop=t`; header default `cc=1.8V`, `capacitor c=cc` | false E3006; no row | run to 1 µs; report E3006 for `c=cc` |
| 17 | `m1` measured in an included file, `.meas tran m2 = m1**2` | UnsupportedCard | give m2 = 4 |
| 18 | `.ac freq=[]` | "analysis: .ac poi 0", no position | report E3009 at `[` |
| 19 | `.data d (ra, rb) rows=[((1+2), 3), (sqrt(4), 1)]`; `.subckt s(a b) {` | E2002; E3009 | read the rows (3, 3 and 2, 1); read the subcircuit with or without the blank |
| 20 | 40,000 lines of `.foo ^` | 73.9 s, four times per doubling | finish in linear time (twice the lines, at most three times the time), print 20 rows and a count |
