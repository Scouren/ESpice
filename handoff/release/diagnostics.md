# Diagnostics the source can print that docs/using/diagnostics.md does not list

Worktree: ESPice-lang at 2c357ec6. Page read: `docs/using/diagnostics.md`.

## How the page writes them

- Error names in backticks in two- or three-column tables per stage (`| Error | Cause |`, or `| Error | Cause | Fix |` under "Reading the deck").
- Language codes `E1001`..`E4201`, `W1008` in `| Code | Means | Fix |`.
- Warnings appear only in `text` blocks (`warning: ...`); no table lists warning tags.

## Language codes: complete

`src/frontend/lang/diag.zig` `Code` has 41 codes and the page lists the same 41 (compared by number). A test holds them together: `src/frontend/tests/lang.zig:203` "diagnostics.md lists exactly the catalogue's codes, in order, with their severities", which reads the page at run time (`build.zig:276` `run_lang_tests.addFileInput(b.path("docs/using/diagnostics.md"))`). Nothing in `tools/` names the page. No test compares the page with error names or warning tags, so everything below is unchecked.

`src/core/diag.zig` (new in c51daeaf) is a second code catalogue that cites the page as "the published list"; it is not on the shipped path (only `src/core` and `src/frontend/esp` import it), so the executable cannot print its codes yet.

## Missing: added in this range (b788538d..2c357ec6)

### `[ac-unmodelled]` (warning tag), f990fbcd

- `src/analysis/ac/acmatch.zig:124` (text), `:142` (`std.log.warn`):
  `<analysis>: [ac-unmodelled] no column for <card>:<param>, ...: the AC sensitivity to a parameter of a frequency-dependent device, or to one with an ac= value, is not modelled`
- `src/analysis/ac/acmatch.zig:338-341` (`std.log.err`, before the error below):
  `.acmatch: [ac-unmodelled] the variation block names <card>:<param>, and the AC sensitivity to it is not modelled: <reason>`
- Draft, under "Analysis cards", after the table:

```text
warning: .sens ac: [ac-unmodelled] no column for t1:td: the AC sensitivity to a parameter of a frequency-dependent device, or to one with an ac= value, is not modelled
```

  (The `warning: ` prefix and the `.sens ac` analysis string are what std.log and the caller would give; confirm by running a deck before pasting.)

### `UnmodelledAcSensitivity`, f990fbcd

- `src/analysis/ac/acmatch.zig:345`
- Draft row, "Analysis cards" table:

`| `UnmodelledAcSensitivity` | an `.acmatch` or `.sens ... ac` variation block names a parameter whose AC derivative is not modelled: one of a device whose small-signal entries depend on frequency (a delay or transmission line), or one with an `ac=` value. The line before it, tagged `[ac-unmodelled]`, names it. A default listing leaves such a parameter out with one warning instead |`

### `MatexNonlinearCircuit`, 3596e653

- `src/analysis/tran/matex.zig:88`
- Draft row, "Simulation" table (beside `MatexDidNotConverge`):

`| `MatexNonlinearCircuit` | `.matex` on a circuit with a device whose stamp moves with x (a diode, a transistor), keeps a delay history or runs a digital engine; MATEX integrates a linear circuit only. Run `.tran` instead |`

- The existing `MatexDidNotConverge` row lacks the case 3596e653 adds: "or the march ended short of the stop time".

### `OpVarTangentUnavailable` (a `--tangents` line, not an error), bdf24258

- `src/espice/report.zig:119`:
  `d(<card>)/d(<param>): OpVarTangentUnavailable (<card> reads a device operating-point variable, whose tangent is not computed)`
- The page has no `--tangents` section. Draft, under "Measurements":

```text
d(gmv)/d(wm): OpVarTangentUnavailable (gmv reads a device operating-point variable, whose tangent is not computed)
```

  "A `.meas` card that reads a device operating-point variable (`@m1[gm]`) has no tangent: `--tangents` prints this line for it, and the optimizer and `.wcd` use finite differences for that analysis."

### `Warning: pac|pxf: shooting did not converge`, 33911e3c

- `src/analysis/pss/pac.zig:136`, `src/analysis/pss/pxf.zig:47`:
  `Warning: <card>: shooting did not converge; the transfer is about its last period`
- Not an error; the plot name gains ` (PSS not converged)`. Draft under "Simulation", after the table: "`.pac` and `.pxf` about a `.pss` that did not converge run on its last period, print `Warning: pac: shooting did not converge; ...` and add ` (PSS not converged)` to the plot name, as `.pnoise` does."

## Missing: older, reached by more cards in this range

| Name | Where | Draft row ("Simulation" or "Analysis cards" table) |
|---|---|---|
| `DigitalDeviceUnsupported` | `src/analysis/circuit_life.zig:174` (warning at `:173`: `<analysis>: device type '<type>' holds digital state, whose time cannot rewind`); 5a906d29 adds `.pac`, `.pxf`, `.pnoise`, `.hbac`, `.hbxf`, `.hbnoise`, `.hblin`, `.phasenoise` | `| `DigitalDeviceUnsupported` | a device type with a digital engine in an analysis that rewinds time or linearizes about an orbit (`.pss`, `.qpss`, `.hb`, `.envelope`, and the periodic small-signal analyses); the warning before it names the type |` |
| `EmirNeedsCpu` | `src/espice/config.zig:152` (`emirOnCpu`) and `:178`; f800cebb applies it to `Options.point.emir` | `| `EmirNeedsCpu` | `--emir` (or `Options.point.emir`) with an explicitly requested GPU backend: terminal currents are read on the CPU |` |
| `InvalidVariation` | `src/analysis/dc/dcmatch.zig:102` (`Groups.init`); 69792705 adds the empty unlabelled group | API-side; a row only if the page covers API errors |
| `InvalidQueryOptions` | `src/core/validate.zig`; cc4e86c0, 511f64f1 add cases | API-side (decks get `InvalidAnalysisArguments`); a row only if the page covers API errors |

Counts measured with `git grep -c` at b788538d and HEAD: `DigitalDeviceUnsupported` 6 -> 10 source lines, `EmirNeedsCpu` 4 -> 10, `InvalidVariation` 11 -> 13, `InvalidQueryOptions` 125 -> 139; each 0 on the docs pages (`docs/using/*.md`).
